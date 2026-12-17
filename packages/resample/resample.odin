package resample

import "core:math"
import "sfft:audio_types"

FIXED_LATENCY_SAMPLES :: 1

Channel_History :: struct {
	hist: [4]f32,
}

Rate_Adapter :: struct {
	src_rate:      f64,
	dst_rate:      f64,
	channel_count: int,
	frac_pos:      f64,
	ch_state:      [audio_types.MAX_CHANNELS]Channel_History,
}

adapter_init :: proc "contextless" (src_rate, dst_rate: f64, channels: int) -> Rate_Adapter {
	a := Rate_Adapter{
		src_rate      = src_rate > 0 ? src_rate : 44100.0,
		dst_rate      = dst_rate > 0 ? dst_rate : 44100.0,
		channel_count = clamp(channels, 1, audio_types.MAX_CHANNELS),
	}
	return a
}

adapter_reset :: proc "contextless" (a: ^Rate_Adapter) {
	if a == nil {
		return
	}
	a.frac_pos = 0.0
	for ch := 0; ch < audio_types.MAX_CHANNELS; ch += 1 {
		a.ch_state[ch] = {}
	}
}

adapter_set_rates :: proc "contextless" (a: ^Rate_Adapter, src_rate, dst_rate: f64) {
	if a == nil {
		return
	}
	if src_rate > 0 {
		a.src_rate = src_rate
	}
	if dst_rate > 0 {
		a.dst_rate = dst_rate
	}
}

@(private)
hermite4 :: #force_inline proc "contextless" (y0, y1, y2, y3, mu: f32) -> f32 {
	c0 := y1
	c1 := 0.5 * (y2 - y0)
	c2 := y0 - 2.5*y1 + 2.0*y2 - 0.5*y3
	c3 := 0.5*(y3-y0) + 1.5*(y1-y2)
	return ((c3*mu+c2)*mu+c1)*mu + c0
}

adapter_process :: proc "contextless" (
	a: ^Rate_Adapter,
	in_ch: [audio_types.MAX_CHANNELS][]f32,
	in_start: int,
	in_avail: int,
	out_ch: [audio_types.MAX_CHANNELS][]f32,
	out_start: int,
	max_out: int,
) -> (in_consumed: int, out_produced: int) {
	if a == nil || in_avail <= 0 || max_out <= 0 {
		return 0, 0
	}

	// Fast-path when rates match
	if math.abs(a.src_rate - a.dst_rate) < 1e-6 {
		n := min(in_avail, max_out)
		for ch := 0; ch < a.channel_count; ch += 1 {
			for i := 0; i < n; i += 1 {
				out_ch[ch][out_start+i] = in_ch[ch][in_start+i]
			}
		}
		if n >= 4 {
			for ch := 0; ch < a.channel_count; ch += 1 {
				for k := 0; k < 4; k += 1 {
					a.ch_state[ch].hist[k] = in_ch[ch][in_start+n-4+k]
				}
			}
		}
		return n, n
	}

	step := a.src_rate / a.dst_rate
	in_pos := 0
	out_pos := 0

	for out_pos < max_out {
		for a.frac_pos >= 1.0 {
			if in_pos >= in_avail {
				return in_pos, out_pos
			}
			for ch := 0; ch < a.channel_count; ch += 1 {
				h := &a.ch_state[ch].hist
				h[0] = h[1]
				h[1] = h[2]
				h[2] = h[3]
				h[3] = in_ch[ch][in_start+in_pos]
			}
			in_pos += 1
			a.frac_pos -= 1.0
		}

		mu := f32(a.frac_pos)
		for ch := 0; ch < a.channel_count; ch += 1 {
			h := &a.ch_state[ch].hist
			out_ch[ch][out_start+out_pos] = hermite4(h[0], h[1], h[2], h[3], mu)
		}
		out_pos += 1
		a.frac_pos += step
	}

	return in_pos, out_pos
}
