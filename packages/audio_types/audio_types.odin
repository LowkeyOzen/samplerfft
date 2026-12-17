package audio_types

import "core:math"

MAX_CHANNELS :: 2
FFT_PRESET_COUNT :: 7
FFT_PRESETS :: [FFT_PRESET_COUNT]int{2048, 4096, 8192, 16384, 32768, 65536, 131072}

Frame_Range :: struct {
	start: i64,
	end:   i64,
}

Stream_Format :: struct {
	sample_rate:   f64,
	channel_count: int,
}

Planar_View :: struct {
	channels:      [MAX_CHANNELS][^]f32,
	channel_count: int,
	frame_count:   int,
}

is_finite_f32 :: #force_inline proc "contextless" (v: f32) -> bool {
	return !math.is_nan(v) && !math.is_inf(v)
}

is_finite_f64 :: #force_inline proc "contextless" (v: f64) -> bool {
	return !math.is_nan(v) && !math.is_inf(v)
}

sanitize_f32 :: #force_inline proc "contextless" (v: f32, non_finite_counter: ^u64 = nil) -> f32 {
	if is_finite_f32(v) {
		return v
	}
	if non_finite_counter != nil {
		non_finite_counter^ += 1
	}
	return 0.0
}

clamp_f32 :: #force_inline proc "contextless" (v, lo, hi: f32) -> f32 {
	if v < lo {
		return lo
	}
	if v > hi {
		return hi
	}
	return v
}

clamp_f64 :: #force_inline proc "contextless" (v, lo, hi: f64) -> f64 {
	if v < lo {
		return lo
	}
	if v > hi {
		return hi
	}
	return v
}

db_to_linear :: #force_inline proc "contextless" (db: f32) -> f32 {
	return math.pow(10.0, db / 20.0)
}

linear_to_db :: #force_inline proc "contextless" (lin: f32) -> f32 {
	if lin <= 1e-12 {
		return -240.0
	}
	return 20.0 * math.log10(lin)
}

fft_size_for_preset :: proc "contextless" (preset_index: int) -> int {
	idx := preset_index
	if idx < 0 {
		idx = 0
	} else if idx >= FFT_PRESET_COUNT {
		idx = FFT_PRESET_COUNT - 1
	}
	presets := FFT_PRESETS
	return presets[idx]
}
