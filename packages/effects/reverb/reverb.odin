package fx_reverb

import "base:runtime"
import "core:math"
import "sfft:audio_types"

FDN_LINES :: 4
BASE_DELAY_MS :: [FDN_LINES]f32{29.3, 37.1, 43.7, 53.3}
MAX_SIZE_SCALE :: 1.5

Reverb_State :: struct {
	sample_rate:     f32,
	channel_count:   int,
	buf_lens:        [FDN_LINES]int,
	buffers:         [FDN_LINES][]f32,
	write_pos:       [FDN_LINES]int,
	valid_frames:    [FDN_LINES]int,
	damp_state:      [FDN_LINES]f32,
	target_size:     f32,
	current_size:    f32,
	target_decay:    f32,
	current_decay:   f32,
	target_damp:     f32,
	current_damp:    f32,
	target_mix:      f32,
	current_mix:     f32,
	target_active:   f32,
	current_active:  f32,
	smooth_coeff:    f32,
	allocator:       runtime.Allocator,
}

reverb_prepare :: proc(r: ^Reverb_State, sample_rate: f64, channels: int, allocator := context.allocator) {
	reverb_destroy(r)
	sr := f32(sample_rate > 0 ? sample_rate : 44100.0)
	r.sample_rate = sr
	r.channel_count = clamp(channels, 1, audio_types.MAX_CHANNELS)
	r.allocator = allocator
	base := BASE_DELAY_MS
	for k := 0; k < FDN_LINES; k += 1 {
		len_samples := int(math.ceil(f64(base[k] * 0.001 * MAX_SIZE_SCALE * sr))) + 16
		r.buf_lens[k] = len_samples
		r.buffers[k] = make([]f32, len_samples, allocator)
	}
	r.target_size = 0.5
	r.current_size = 0.5
	r.target_decay = 3.0
	r.current_decay = 3.0
	r.target_damp = 0.4
	r.current_damp = 0.4
	r.target_mix = 0.25
	r.current_mix = 0.25
	r.target_active = 0.0
	r.current_active = 0.0
	r.smooth_coeff = 1.0 - math.exp(-1.0 / (0.008 * sr))
}

reverb_destroy :: proc(r: ^Reverb_State) {
	if r == nil || r.buf_lens[0] == 0 {
		return
	}
	for k := 0; k < FDN_LINES; k += 1 {
		if r.buffers[k] != nil {
			delete(r.buffers[k], r.allocator)
		}
	}
	r^ = {}
}

reverb_reset :: proc "contextless" (r: ^Reverb_State) {
	if r == nil || r.buf_lens[0] == 0 {
		return
	}
	for k := 0; k < FDN_LINES; k += 1 {
		r.write_pos[k] = 0
		r.valid_frames[k] = 0
		r.damp_state[k] = 0.0
	}
}

reverb_set_params :: proc "contextless" (r: ^Reverb_State, bypass: bool, size, decay_s, damping, mix: f32) {
	r.target_size = audio_types.clamp_f32(size, 0.0, 1.0)
	r.target_decay = audio_types.clamp_f32(decay_s, 0.2, 20.0)
	r.target_damp = audio_types.clamp_f32(damping, 0.0, 1.0)
	r.target_mix = audio_types.clamp_f32(mix, 0.0, 1.0)
	r.target_active = bypass ? 0.0 : 1.0
}

reverb_process :: proc "contextless" (r: ^Reverb_State, view: audio_types.Planar_View) {
	if r.buf_lens[0] == 0 || view.frame_count <= 0 {
		return
	}
	ch_n := min(r.channel_count, view.channel_count)
	alpha := r.smooth_coeff
	base := BASE_DELAY_MS

	if r.target_active == 0.0 && r.current_active < 1e-5 {
		r.current_active = 0.0
		reverb_reset(r)
		return
	}

	for i := 0; i < view.frame_count; i += 1 {
		r.current_size += alpha * (r.target_size - r.current_size)
		r.current_decay += alpha * (r.target_decay - r.current_decay)
		r.current_damp += alpha * (r.target_damp - r.current_damp)
		r.current_active += alpha * (r.target_active - r.current_active)
		r.current_mix += alpha * (r.target_mix - r.current_mix)

		in_l := view.channels[0][i]
		in_r := ch_n > 1 ? view.channels[1][i] : in_l
		scale_size := 0.35 + 1.15*r.current_size
		damp := 0.05 + 0.75*r.current_damp

		taps: [FDN_LINES]f32
		gains: [FDN_LINES]f32
		for k := 0; k < FDN_LINES; k += 1 {
			delay_s := base[k] * 0.001 * scale_size * r.sample_rate
			d_int := int(delay_s)
			if d_int >= r.buf_lens[k]-1 {
				d_int = r.buf_lens[k] - 2
			}
			if d_int < 1 {
				d_int = 1
			}
			r_pos := r.write_pos[k] - d_int
			if r_pos < 0 {
				r_pos += r.buf_lens[k]
			}
			raw := d_int <= r.valid_frames[k] ? r.buffers[k][r_pos] : 0
			// One-pole LP damping
			r.damp_state[k] = raw*(1.0-damp) + r.damp_state[k]*damp
			taps[k] = r.damp_state[k]

			// RT60 gain per line, strictly clamped below unity for unconditional stability
			rt_samples := r.current_decay * r.sample_rate
			g := math.pow(0.001, f32(d_int)/max(1.0, rt_samples))
			if g > 0.992 {
				g = 0.992
			}
			gains[k] = g
		}

		// 4x4 orthogonal Hadamard feedback matrix (scale 0.5)
		s0 := 0.5 * (taps[0] + taps[1] + taps[2] + taps[3])
		s1 := 0.5 * (taps[0] - taps[1] + taps[2] - taps[3])
		s2 := 0.5 * (taps[0] + taps[1] - taps[2] - taps[3])
		s3 := 0.5 * (taps[0] - taps[1] - taps[2] + taps[3])

		inj := [FDN_LINES]f32{in_l * 0.5, in_r * 0.5, (in_l + in_r) * 0.35, (in_l - in_r) * 0.35}
		fb_vals := [FDN_LINES]f32{s0, s1, s2, s3}

		for k := 0; k < FDN_LINES; k += 1 {
			w := r.write_pos[k]
			r.buffers[k][w] = audio_types.sanitize_f32(inj[k] + fb_vals[k]*gains[k])
			w += 1
			if w >= r.buf_lens[k] {
				w = 0
			}
			r.write_pos[k] = w
			r.valid_frames[k] = min(r.valid_frames[k] + 1, r.buf_lens[k] - 1)
		}

		wet_l := 0.5 * (taps[0] + taps[2])
		wet_r := 0.5 * (taps[1] + taps[3])
		wet_amt := r.current_mix * r.current_active

		view.channels[0][i] = audio_types.sanitize_f32(in_l*(1.0-wet_amt) + wet_l*wet_amt)
		if ch_n > 1 {
			view.channels[1][i] = audio_types.sanitize_f32(in_r*(1.0-wet_amt) + wet_r*wet_amt)
		}
	}
}
