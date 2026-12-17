package source

import "base:runtime"
import "core:strings"
import "core:sync"
import "sfft:audio_types"

Source_Asset :: struct {
	// Nonzero only for heap assets owned by a live engine. Retain/release off callback.
	references:    u32,
	channels:      [audio_types.MAX_CHANNELS][]f32,
	channel_count: int,
	frame_count:   i64,
	sample_rate:   f64,
	path:          string,
	allocator:     runtime.Allocator,
}

asset_retain :: proc(a: ^Source_Asset) {
	if a != nil { sync.atomic_add_explicit(&a.references, 1, .Relaxed) }
}

asset_release :: proc(a: ^Source_Asset) {
	if a != nil && sync.atomic_sub_explicit(&a.references, 1, .Acq_Rel) == 1 {
		allocator := a.allocator
		asset_destroy(a)
		free(a, allocator)
	}
}

Region_Reader :: struct {
	asset:               ^Source_Asset,
	region:              audio_types.Frame_Range,
	loop_enabled:        bool,
	loop_crossfade_frames: i64,
}

asset_destroy :: proc(a: ^Source_Asset) {
	if a == nil {
		return
	}
	for ch := 0; ch < audio_types.MAX_CHANNELS; ch += 1 {
		if a.channels[ch] != nil {
			delete(a.channels[ch], a.allocator)
		}
	}
	if len(a.path) > 0 {
		delete(a.path, a.allocator)
	}
	a^ = {}
}

asset_from_planar :: proc(
	ch_ptrs: [audio_types.MAX_CHANNELS][^]f32,
	channel_count: int,
	frame_count: i64,
	sample_rate: f64,
	label := "",
	allocator := context.allocator,
) -> (Source_Asset, bool) {
	if channel_count < 1 || channel_count > audio_types.MAX_CHANNELS || frame_count <= 0 || !audio_types.is_finite_f64(sample_rate) || sample_rate < 8000 || sample_rate > 384000 {
		return {}, false
	}
	if frame_count > MAX_DECODE_BYTES / (i64(channel_count) * size_of(f32)) { return {}, false }
	asset := Source_Asset{
		channel_count = channel_count,
		frame_count   = frame_count,
		sample_rate   = sample_rate,
		path          = strings.clone(label, allocator),
		allocator     = allocator,
	}
	for ch := 0; ch < channel_count; ch += 1 {
		if ch_ptrs[ch] == nil {
			asset_destroy(&asset)
			return {}, false
		}
		buf := make([]f32, int(frame_count), allocator)
		for f := 0; f < int(frame_count); f += 1 {
			buf[f] = audio_types.sanitize_f32(ch_ptrs[ch][f])
		}
		asset.channels[ch] = buf
	}
	return asset, true
}

compute_region_frames :: proc "contextless" (asset: ^Source_Asset, norm_start, norm_end: f32) -> audio_types.Frame_Range {
	if asset == nil || asset.frame_count <= 0 {
		return {0, 0}
	}
	ns := audio_types.clamp_f32(norm_start, 0.0, 1.0)
	ne := audio_types.clamp_f32(norm_end, 0.0, 1.0)
	if ne < ns {
		ns, ne = ne, ns
	}
	s := i64(f64(ns) * f64(asset.frame_count))
	e := i64(f64(ne) * f64(asset.frame_count))
	if s < 0 {
		s = 0
	}
	if e > asset.frame_count {
		e = asset.frame_count
	}
	if e <= s {
		if s < asset.frame_count {
			e = s + 1
		} else {
			s = max(0, asset.frame_count - 1)
			e = asset.frame_count
		}
	}
	return {s, e}
}

read_window :: proc "contextless" (r: ^Region_Reader, start_frame: i64, channel: int, dst: []f32) -> (eof: bool) {
	if r == nil || r.asset == nil || len(dst) == 0 {
		for i := 0; i < len(dst); i += 1 {
			dst[i] = 0.0
		}
		return true
	}

	ch := channel
	if ch >= r.asset.channel_count {
		ch = r.asset.channel_count - 1
	}
	src := r.asset.channels[ch]
	reg_start := r.region.start
	reg_end := r.region.end
	if reg_end <= reg_start {
		reg_start = 0
		reg_end = r.asset.frame_count
	}
	reg_len := reg_end - reg_start
	if reg_len <= 0 {
		for i := 0; i < len(dst); i += 1 {
			dst[i] = 0.0
		}
		return true
	}

	xfade := r.loop_crossfade_frames
	if xfade > reg_len/2 {
		xfade = reg_len / 2
	}
	if xfade < 0 {
		xfade = 0
	}

	if !r.loop_enabled {
		any_valid := false
		for i := 0; i < len(dst); i += 1 {
			pos := start_frame + i64(i)
			if pos >= reg_start && pos < reg_end {
				dst[i] = src[pos]
				any_valid = true
			} else {
				dst[i] = 0.0
			}
		}
		return !any_valid || start_frame >= reg_end
	}

	// Looping enabled: wrap within [reg_start, reg_end) with optional tail-to-head crossfade
	for i := 0; i < len(dst); i += 1 {
		rel := (start_frame + i64(i) - reg_start) % reg_len
		if rel < 0 {
			rel += reg_len
		}
		s_primary := src[reg_start + rel]

		if xfade > 0 && rel >= reg_len-xfade {
			t := f32(rel-(reg_len-xfade)) / f32(xfade)
			head_idx := reg_start + (rel - (reg_len - xfade))
			s_head := src[head_idx]
			dst[i] = s_primary*(1.0-t) + s_head*t
		} else {
			dst[i] = s_primary
		}
	}
	return false
}
