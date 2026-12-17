package fx_delay

import "base:runtime"
import "core:math"
import "sfft:audio_types"

MAX_DELAY_SECONDS :: 4.0

Delay_State :: struct {
	sample_rate:     f32,
	channel_count:   int,
	buf_len:         int,
	write_pos:       int,
	valid_frames:    int,
	buffers:         [audio_types.MAX_CHANNELS][]f32,
	target_delay_s:  f32,
	current_delay_s: f32,
	old_delay_s:     f32,
	xfade_pos:       f32,
	xfading:         bool,
	target_fb:       f32,
	current_fb:      f32,
	target_mix:      f32,
	current_mix:     f32,
	target_active:   f32,
	current_active:  f32,
	smooth_coeff:    f32,
	allocator:       runtime.Allocator,
}

delay_prepare :: proc(d: ^Delay_State, sample_rate: f64, channels: int, allocator := context.allocator) {
	delay_destroy(d)
	sr := f32(sample_rate > 0 ? sample_rate : 44100.0)
	buf_len := int(math.ceil(f64(sr)*MAX_DELAY_SECONDS)) + 16
	d.sample_rate = sr
	d.channel_count = clamp(channels, 1, audio_types.MAX_CHANNELS)
	d.buf_len = buf_len
	d.allocator = allocator
	for ch := 0; ch < d.channel_count; ch += 1 {
		d.buffers[ch] = make([]f32, buf_len, allocator)
	}
	d.target_delay_s = 0.35 * sr
	d.current_delay_s = d.target_delay_s
	d.old_delay_s = d.target_delay_s
	d.target_fb = 0.25
	d.current_fb = 0.25
	d.target_mix = 0.20
	d.current_mix = 0.20
	d.target_active = 0.0
	d.current_active = 0.0
	d.smooth_coeff = 1.0 - math.exp(-1.0 / (0.005 * sr))
}

delay_destroy :: proc(d: ^Delay_State) {
	if d == nil || d.buf_len == 0 {
		return
	}
	for ch := 0; ch < audio_types.MAX_CHANNELS; ch += 1 {
		if d.buffers[ch] != nil {
			delete(d.buffers[ch], d.allocator)
		}
	}
	d^ = {}
}

delay_reset :: proc "contextless" (d: ^Delay_State) {
	if d == nil || d.buf_len == 0 {
		return
	}
	d.write_pos = 0
	d.valid_frames = 0 // Invalidate history in O(1); unread old storage is never exposed.
}

delay_set_params :: proc "contextless" (d: ^Delay_State, bypass: bool, time_ms, feedback, mix: f32) {
	if d.buf_len == 0 {
		return
	}
	ms := audio_types.clamp_f32(time_ms, 1.0, MAX_DELAY_SECONDS*1000.0)
	new_samples := (ms * 0.001) * d.sample_rate
	max_samples := f32(d.buf_len - 8)
	if new_samples > max_samples {
		new_samples = max_samples
	}
	if !d.xfading && math.abs(new_samples - d.current_delay_s) > 0.5 {
		d.old_delay_s = d.current_delay_s
		d.target_delay_s = new_samples
		d.current_delay_s = new_samples
		d.xfade_pos = 0.0
		d.xfading = true
	} else if d.xfading {
		// Finish the current pair of read heads; start another crossfade on the
		// next parameter application rather than jumping the active read head.
		d.target_delay_s = new_samples
	}
	d.target_fb = audio_types.clamp_f32(feedback, 0.0, 0.95)
	d.target_mix = audio_types.clamp_f32(mix, 0.0, 1.0)
	d.target_active = bypass ? 0.0 : 1.0
}

@(private)
read_cubic :: #force_inline proc "contextless" (buf: []f32, buf_len, write_pos, valid_frames: int, delay_samples: f32) -> f32 {
	d_int := int(math.floor(delay_samples))
	frac := delay_samples - f32(d_int)
	idx1 := write_pos - d_int
	for idx1 < 0 {
		idx1 += buf_len
	}
	idx0 := idx1 + 1
	if idx0 >= buf_len {
		idx0 -= buf_len
	}
	idx2 := idx1 - 1
	if idx2 < 0 {
		idx2 += buf_len
	}
	idx3 := idx2 - 1
	if idx3 < 0 {
		idx3 += buf_len
	}

	y0 := d_int-1 > 0 && d_int-1 <= valid_frames ? buf[idx0] : 0
	y1 := d_int <= valid_frames ? buf[idx1] : 0
	y2 := d_int+1 <= valid_frames ? buf[idx2] : 0
	y3 := d_int+2 <= valid_frames ? buf[idx3] : 0
	c0 := y1
	c1 := 0.5 * (y2 - y0)
	c2 := y0 - 2.5*y1 + 2.0*y2 - 0.5*y3
	c3 := 0.5*(y3-y0) + 1.5*(y1-y2)
	return ((c3*frac+c2)*frac+c1)*frac + c0
}

delay_process :: proc "contextless" (d: ^Delay_State, view: audio_types.Planar_View) {
	if d.buf_len == 0 || view.frame_count <= 0 {
		return
	}
	ch_n := min(d.channel_count, view.channel_count)
	alpha := d.smooth_coeff
	xfade_step := 1.0 / max(1.0, 0.020*d.sample_rate)

	if d.target_active == 0.0 && d.current_active < 1e-5 {
		d.current_active = 0.0
		delay_reset(d)
		return
	}

	for i := 0; i < view.frame_count; i += 1 {
		d.current_fb += alpha * (d.target_fb - d.current_fb)
		d.current_mix += alpha * (d.target_mix - d.current_mix)
		d.current_active += alpha * (d.target_active - d.current_active)

		xf_t: f32 = 1.0
		if d.xfading {
			d.xfade_pos += xfade_step
			if d.xfade_pos >= 1.0 {
				d.xfade_pos = 1.0
				d.xfading = false
			}
			xf_t = d.xfade_pos
		}

		wet_amt := d.current_mix * d.current_active
		fb := d.current_fb * d.current_active

		for ch := 0; ch < ch_n; ch += 1 {
			buf := d.buffers[ch]
			x := view.channels[ch][i]
			delayed := read_cubic(buf, d.buf_len, d.write_pos, d.valid_frames, d.current_delay_s)
			if xf_t < 1.0 {
				old_del := read_cubic(buf, d.buf_len, d.write_pos, d.valid_frames, d.old_delay_s)
				delayed = old_del*(1.0-xf_t) + delayed*xf_t
			}

			buf[d.write_pos] = audio_types.sanitize_f32(x + delayed*fb)
			out := x*(1.0-wet_amt) + delayed*wet_amt
			view.channels[ch][i] = audio_types.sanitize_f32(out)
		}

		d.write_pos += 1
		d.valid_frames = min(d.valid_frames + 1, d.buf_len - 1)
		if d.write_pos >= d.buf_len {
			d.write_pos = 0
		}
	}
}
