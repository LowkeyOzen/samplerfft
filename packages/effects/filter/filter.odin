package fx_filter

import "core:math"
import "sfft:audio_types"

Filter_Mode :: enum i32 {
	Lowpass  = 0,
	Highpass = 1,
}

Filter_Channel :: struct {
	ic1eq: f32,
	ic2eq: f32,
}

Filter_State :: struct {
	sample_rate:      f32,
	channel_count:    int,
	mode:             Filter_Mode,
	target_cutoff:    f32,
	current_cutoff:   f32,
	target_res:       f32,
	current_res:      f32,
	target_active:    f32,
	current_active:   f32,
	smooth_coeff:     f32,
	channels:         [audio_types.MAX_CHANNELS]Filter_Channel,
}

filter_prepare :: proc "contextless" (f: ^Filter_State, sample_rate: f64, channels: int) {
	sr := f32(sample_rate > 0 ? sample_rate : 44100.0)
	f.sample_rate = sr
	f.channel_count = clamp(channels, 1, audio_types.MAX_CHANNELS)
	f.mode = .Lowpass
	f.target_cutoff = 12000.0
	f.current_cutoff = 12000.0
	f.target_res = 0.707
	f.current_res = 0.707
	f.target_active = 0.0
	f.current_active = 0.0
	// ~5 ms smoothing time constant
	f.smooth_coeff = 1.0 - math.exp(-1.0 / (0.005 * sr))
	filter_reset(f)
}

filter_reset :: proc "contextless" (f: ^Filter_State) {
	for ch := 0; ch < audio_types.MAX_CHANNELS; ch += 1 {
		f.channels[ch] = {}
	}
}

filter_set_params :: proc "contextless" (f: ^Filter_State, bypass: bool, mode: Filter_Mode, cutoff_hz, resonance: f32) {
	f.mode = mode
	max_cut := f.sample_rate * 0.45
	if max_cut < 100.0 {
		max_cut = 100.0
	}
	f.target_cutoff = audio_types.clamp_f32(cutoff_hz, 20.0, max_cut)
	f.target_res = audio_types.clamp_f32(resonance, 0.5, 10.0)
	f.target_active = bypass ? 0.0 : 1.0
}

filter_process :: proc "contextless" (f: ^Filter_State, view: audio_types.Planar_View) {
	if f.sample_rate <= 0 || view.frame_count <= 0 {
		return
	}
	ch_n := min(f.channel_count, view.channel_count)
	alpha := f.smooth_coeff

	// Fast-path when fully bypassed and ramped down
	if f.target_active == 0.0 && f.current_active < 1e-5 {
		f.current_active = 0.0
		filter_reset(f)
		return
	}

	for i := 0; i < view.frame_count; i += 1 {
		f.current_cutoff += alpha * (f.target_cutoff - f.current_cutoff)
		f.current_res += alpha * (f.target_res - f.current_res)
		f.current_active += alpha * (f.target_active - f.current_active)

		g := math.tan(math.PI * f.current_cutoff / f.sample_rate)
		k := 1.0 / f.current_res
		a1 := 1.0 / (1.0 + g*(g+k))
		a2 := g * a1
		a3 := g * a2
		wet := f.current_active

		for ch := 0; ch < ch_n; ch += 1 {
			v0 := view.channels[ch][i]
			c := &f.channels[ch]
			v3 := v0 - c.ic2eq
			v1 := a1*c.ic1eq + a2*v3
			v2 := c.ic2eq + a2*c.ic1eq + a3*v3
			c.ic1eq = 2.0*v1 - c.ic1eq
			c.ic2eq = 2.0*v2 - c.ic2eq

			filtered := f.mode == .Lowpass ? v2 : (v0 - k*v1 - v2)
			out := v0*(1.0-wet) + filtered*wet
			view.channels[ch][i] = audio_types.sanitize_f32(out)
		}
	}
}
