package fx_chain

import "core:math"
import "sfft:audio_types"
import "sfft:effects/delay"
import "sfft:effects/filter"
import "sfft:effects/reverb"
import "sfft:effects/saturation"
import "sfft:parameters"

TAIL_THRESHOLD_LINEAR :: 0.0001 // -80 dBFS
MAX_TAIL_SECONDS :: 30.0

FX_Chain :: struct {
	filter:     filter.Filter_State,
	saturation: saturation.Saturation_State,
	delay:      delay.Delay_State,
	reverb:     reverb.Reverb_State,
}

chain_prepare :: proc(c: ^FX_Chain, sample_rate: f64, channels: int, allocator := context.allocator) {
	filter.filter_prepare(&c.filter, sample_rate, channels)
	saturation.saturation_prepare(&c.saturation, sample_rate, channels)
	delay.delay_prepare(&c.delay, sample_rate, channels, allocator)
	reverb.reverb_prepare(&c.reverb, sample_rate, channels, allocator)
}

chain_destroy :: proc(c: ^FX_Chain) {
	if c == nil {
		return
	}
	delay.delay_destroy(&c.delay)
	reverb.reverb_destroy(&c.reverb)
	c^ = {}
}

chain_reset :: proc "contextless" (c: ^FX_Chain) {
	if c == nil {
		return
	}
	filter.filter_reset(&c.filter)
	saturation.saturation_reset(&c.saturation)
	delay.delay_reset(&c.delay)
	reverb.reverb_reset(&c.reverb)
}

chain_apply_params :: proc "contextless" (c: ^FX_Chain, pv: ^parameters.Param_Values) {
	bypass_all := parameters.param_get(pv, .FX_Bypass_All) >= 0.5

	f_byp := bypass_all || parameters.param_get(pv, .Filter_Bypass) >= 0.5
	f_mode := parameters.param_get(pv, .Filter_Mode) >= 0.5 ? filter.Filter_Mode.Highpass : filter.Filter_Mode.Lowpass
	filter.filter_set_params(&c.filter, f_byp, f_mode, parameters.param_get(pv, .Filter_Cutoff_Hz), parameters.param_get(pv, .Filter_Resonance))

	s_byp := bypass_all || parameters.param_get(pv, .Sat_Bypass) >= 0.5
	saturation.saturation_set_params(&c.saturation, s_byp, parameters.param_get(pv, .Sat_Drive_DB), parameters.param_get(pv, .Sat_Mix))

	d_byp := bypass_all || parameters.param_get(pv, .Delay_Bypass) >= 0.5
	delay.delay_set_params(&c.delay, d_byp, parameters.param_get(pv, .Delay_Time_MS), parameters.param_get(pv, .Delay_Feedback), parameters.param_get(pv, .Delay_Mix))

	r_byp := bypass_all || parameters.param_get(pv, .Reverb_Bypass) >= 0.5
	reverb.reverb_set_params(&c.reverb, r_byp, parameters.param_get(pv, .Reverb_Size), parameters.param_get(pv, .Reverb_Decay_S), parameters.param_get(pv, .Reverb_Damping), parameters.param_get(pv, .Reverb_Mix))
}

// Fixed signal flow: Filter -> Saturation -> Delay -> Reverb
chain_process :: proc "contextless" (c: ^FX_Chain, view: audio_types.Planar_View) {
	filter.filter_process(&c.filter, view)
	saturation.saturation_process(&c.saturation, view)
	delay.delay_process(&c.delay, view)
	reverb.reverb_process(&c.reverb, view)
}

chain_fixed_latency_samples :: proc "contextless" () -> int {
	return saturation.FIXED_LATENCY_SAMPLES
}

chain_is_silent :: proc "contextless" (view: audio_types.Planar_View, threshold := f32(TAIL_THRESHOLD_LINEAR)) -> bool {
	for ch := 0; ch < view.channel_count; ch += 1 {
		for i := 0; i < view.frame_count; i += 1 {
			if math.abs(view.channels[ch][i]) > threshold {
				return false
			}
		}
	}
	return true
}

// Output can be silent while energy is still travelling through delay lines.
chain_silence_hold_frames :: proc "contextless" (c: ^FX_Chain) -> int {
	hold: f32 = 3
	if c.delay.target_active > 0 || c.delay.current_active > 1e-5 {
		hold += max(c.delay.current_delay_s, c.delay.old_delay_s) + 4
	}
	if c.reverb.target_active > 0 || c.reverb.current_active > 1e-5 {
		longest := 0
		for n in c.reverb.buf_lens { longest = max(longest, n) }
		hold += f32(longest + 4)
	}
	return int(math.ceil(hold))
}
