package analysis

import "sfft:source"

Waveform_Peaks :: struct {
	bucket_count: int,
	min_vals:     []f32,
	max_vals:     []f32,
}

peaks_destroy :: proc(p: ^Waveform_Peaks, allocator := context.allocator) {
	if p == nil {
		return
	}
	if p.min_vals != nil {
		delete(p.min_vals, allocator)
	}
	if p.max_vals != nil {
		delete(p.max_vals, allocator)
	}
	p^ = {}
}

compute_peaks :: proc(asset: ^source.Source_Asset, bucket_count: int, allocator := context.allocator) -> Waveform_Peaks {
	if asset == nil || asset.frame_count <= 0 || asset.channel_count <= 0 || bucket_count <= 0 {
		return {}
	}

	buckets := bucket_count
	if i64(buckets) > asset.frame_count {
		buckets = int(asset.frame_count)
	}

	peaks := Waveform_Peaks{
		bucket_count = buckets,
		min_vals     = make([]f32, buckets, allocator),
		max_vals     = make([]f32, buckets, allocator),
	}

	inv_ch := 1.0 / f32(asset.channel_count)
	total := asset.frame_count

	for b := 0; b < buckets; b += 1 {
		start := (i64(b) * total) / i64(buckets)
		end := (i64(b + 1) * total) / i64(buckets)
		if end <= start {
			end = start + 1
		}
		if end > total {
			end = total
		}

		lo: f32 = 1.0
		hi: f32 = -1.0
		for f := start; f < end; f += 1 {
			mix: f32 = 0.0
			for ch := 0; ch < asset.channel_count; ch += 1 {
				mix += asset.channels[ch][f]
			}
			mix *= inv_ch
			if mix < lo {
				lo = mix
			}
			if mix > hi {
				hi = mix
			}
		}
		peaks.min_vals[b] = lo
		peaks.max_vals[b] = hi
	}

	return peaks
}
