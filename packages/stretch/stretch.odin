package stretch

import "base:runtime"
import "core:math"
import "sfft:audio_types"
import "sfft:fft"
import "sfft:source"

Window_Type :: enum u8 {
	Hann     = 0,
	Hamming  = 1,
	Blackman = 2,
}

Stereo_Phase_Policy :: enum u8 {
	Independent = 0,
	Linked      = 1,
}

RNG_State :: struct {
	s: [4]u32,
}

@(private)
splitmix64 :: proc "contextless" (x: ^u64) -> u64 {
	x^ += 0x9e3779b97f4a7c15
	z := x^
	z = (z ~ (z >> 30)) * 0xbf58476d1ce4e5b9
	z = (z ~ (z >> 27)) * 0x94d049bb133111eb
	return z ~ (z >> 31)
}

@(private)
rotl32 :: #force_inline proc "contextless" (x: u32, k: u32) -> u32 {
	return (x << k) | (x >> (32 - k))
}

rng_init :: proc "contextless" (seed: u64) -> RNG_State {
	st := seed == 0 ? 0x123456789abcdef0 : seed
	a := splitmix64(&st)
	b := splitmix64(&st)
	r := RNG_State{
		s = {u32(a), u32(a >> 32), u32(b), u32(b >> 32)},
	}
	if r.s[0] == 0 && r.s[1] == 0 && r.s[2] == 0 && r.s[3] == 0 {
		r.s[0] = 1
	}
	return r
}

rng_next_u32 :: proc "contextless" (r: ^RNG_State) -> u32 {
	res := rotl32(r.s[0]+r.s[3], 7) + r.s[0]
	t := r.s[1] << 9
	r.s[2] ~= r.s[0]
	r.s[3] ~= r.s[1]
	r.s[1] ~= r.s[2]
	r.s[0] ~= r.s[3]
	r.s[2] ~= t
	r.s[3] = rotl32(r.s[3], 11)
	return res
}

rng_next_phase :: proc "contextless" (r: ^RNG_State) -> f32 {
	u := f32(rng_next_u32(r) >> 8) / f32(1 << 24)
	return (u*2.0 - 1.0) * math.PI
}

Channel_Voice :: struct {
	in_buf:      []f32,
	re_buf:      []f32,
	im_buf:      []f32,
	mag_buf:     []f32,
	time_buf:    []f32,
	overlap_buf: []f32,
	rng:         RNG_State,
}

Stretch_Engine :: struct {
	fft_size:         int,
	hop_size:         int,
	bin_count:        int,
	channel_count:    int,
	window_type:      Window_Type,
	phase_policy:     Stereo_Phase_Policy,
	base_seed:        u64,
	plan:             fft.FFT_Plan,
	analysis_win:     []f32,
	synth_win:        []f32,
	norm_gain:        f32,
	voices:           [audio_types.MAX_CHANNELS]Channel_Voice,
	shared_phase:     []f32,
	source_frame:     i64,
	source_frac:      f64,
	stretch_ratio:    f64,
	freeze:           bool,
	ended:            bool,
	non_finite_count: u64,
	allocator:        runtime.Allocator,
}

@(private)
build_windows :: proc(s: ^Stretch_Engine) {
	n := s.fft_size
	sum_sq: f64 = 0.0
	for i := 0; i < n; i += 1 {
		phase := 2.0 * math.PI * f64(i) / f64(n)
		w: f64
		switch s.window_type {
		case .Hann:
			w = 0.5 * (1.0 - math.cos(phase))
		case .Hamming:
			w = 0.54 - 0.46*math.cos(phase)
		case .Blackman:
			w = 0.42 - 0.5*math.cos(phase) + 0.08*math.cos(2.0*phase)
		}
		s.analysis_win[i] = f32(w)
		sum_sq += w * w

		// Princen-Bradley sine synthesis window: w[i]^2 + w[i+H]^2 == 1.0
		s.synth_win[i] = f32(math.sin(math.PI * (f64(i) + 0.5) / f64(n)))
	}
	if sum_sq > 1e-12 {
		s.norm_gain = f32(math.sqrt(f64(n) / sum_sq))
	} else {
		s.norm_gain = 1.0
	}
}

stretch_init :: proc(
	fft_size: int,
	channels: int,
	win_type: Window_Type,
	phase_policy: Stereo_Phase_Policy,
	seed: u64,
	allocator := context.allocator,
) -> (Stretch_Engine, bool) {
	if channels < 1 || channels > audio_types.MAX_CHANNELS {
		return {}, false
	}
	plan, ok := fft.plan_create(fft_size, allocator)
	if !ok {
		return {}, false
	}

	s := Stretch_Engine{
		fft_size      = fft_size,
		hop_size      = fft_size / 2,
		bin_count     = fft_size/2 + 1,
		channel_count = channels,
		window_type   = win_type,
		phase_policy  = phase_policy,
		base_seed     = seed,
		plan          = plan,
		analysis_win  = make([]f32, fft_size, allocator),
		synth_win     = make([]f32, fft_size, allocator),
		shared_phase  = make([]f32, fft_size/2+1, allocator),
		stretch_ratio = 8.0,
		allocator     = allocator,
	}

	build_windows(&s)

	for ch := 0; ch < channels; ch += 1 {
		s.voices[ch] = Channel_Voice{
			in_buf      = make([]f32, fft_size, allocator),
			re_buf      = make([]f32, s.bin_count, allocator),
			im_buf      = make([]f32, s.bin_count, allocator),
			mag_buf     = make([]f32, s.bin_count, allocator),
			time_buf    = make([]f32, fft_size, allocator),
			overlap_buf = make([]f32, s.hop_size, allocator),
			rng         = rng_init(seed ~ (u64(ch+1) * 0x9e3779b97f4a7c15)),
		}
	}

	return s, true
}

stretch_destroy :: proc(s: ^Stretch_Engine) {
	if s == nil || s.fft_size == 0 {
		return
	}
	fft.plan_destroy(&s.plan)
	delete(s.analysis_win, s.allocator)
	delete(s.synth_win, s.allocator)
	delete(s.shared_phase, s.allocator)
	for ch := 0; ch < s.channel_count; ch += 1 {
		v := &s.voices[ch]
		delete(v.in_buf, s.allocator)
		delete(v.re_buf, s.allocator)
		delete(v.im_buf, s.allocator)
		delete(v.mag_buf, s.allocator)
		delete(v.time_buf, s.allocator)
		delete(v.overlap_buf, s.allocator)
	}
	s^ = {}
}

stretch_reset :: proc "contextless" (s: ^Stretch_Engine, start_frame: i64, reset_rng := true) {
	if s == nil || s.fft_size == 0 {
		return
	}
	s.source_frame = start_frame
	s.source_frac = 0.0
	s.ended = false
	for ch := 0; ch < s.channel_count; ch += 1 {
		v := &s.voices[ch]
		for i := 0; i < s.hop_size; i += 1 {
			v.overlap_buf[i] = 0.0
		}
		if reset_rng {
			v.rng = rng_init(s.base_seed ~ (u64(ch+1) * 0x9e3779b97f4a7c15))
		}
	}
}

stretch_process_hop :: proc "contextless" (
	s: ^Stretch_Engine,
	reader: ^source.Region_Reader,
	out_hop: [audio_types.MAX_CHANNELS][]f32,
) -> (frames_written: int, block_source_frame: i64, reached_eof: bool) {
	if s == nil || s.fft_size == 0 || reader == nil || reader.asset == nil {
		return 0, 0, true
	}

	n := s.fft_size
	h := s.hop_size
	bins := s.bin_count
	block_source_frame = s.source_frame

	if s.ended {
		for ch := 0; ch < s.channel_count; ch += 1 {
			for i := 0; i < h; i += 1 {
				out_hop[ch][i] = 0.0
			}
		}
		return h, block_source_frame, true
	}

	// Generate shared phases if Linked stereo phase policy is active
	if s.phase_policy == .Linked {
		s.shared_phase[0] = 0.0
		s.shared_phase[bins-1] = 0.0
		for k := 1; k < bins-1; k += 1 {
			s.shared_phase[k] = rng_next_phase(&s.voices[0].rng)
		}
	}

	all_eof := true
	for ch := 0; ch < s.channel_count; ch += 1 {
		v := &s.voices[ch]
		ch_eof := source.read_window(reader, s.source_frame, ch, v.in_buf)
		if !ch_eof {
			all_eof = false
		}

		for i := 0; i < n; i += 1 {
			v.in_buf[i] *= s.analysis_win[i]
		}

		fft.forward_real(&s.plan, v.in_buf, v.re_buf, v.im_buf)

		for k := 0; k < bins; k += 1 {
			re := v.re_buf[k]
			im := v.im_buf[k]
			mag := math.sqrt(re*re + im*im)
			if k == 0 || k == bins-1 {
				v.re_buf[k] = mag
				v.im_buf[k] = 0.0
			} else {
				phi := s.phase_policy == .Linked ? s.shared_phase[k] : rng_next_phase(&v.rng)
				v.re_buf[k] = mag * math.cos(phi)
				v.im_buf[k] = mag * math.sin(phi)
			}
		}

		fft.inverse_real(&s.plan, v.re_buf, v.im_buf, v.time_buf)

		gain := s.norm_gain
		for i := 0; i < h; i += 1 {
			sample := v.overlap_buf[i] + v.time_buf[i]*s.synth_win[i]*gain
			out_hop[ch][i] = audio_types.sanitize_f32(sample, &s.non_finite_count)
			v.overlap_buf[i] = v.time_buf[i+h] * s.synth_win[i+h] * gain
		}
	}

	// Advance source position using integer frame + fractional accumulator
	if !s.freeze {
		ratio := audio_types.clamp_f64(s.stretch_ratio, 1.0, 1024.0)
		adv := f64(h) / ratio
		total_frac := s.source_frac + adv
		whole := i64(math.floor(total_frac))
		s.source_frac = total_frac - f64(whole)
		s.source_frame += whole

		reg_start := reader.region.start
		reg_end := reader.region.end
		reg_len := reg_end - reg_start
		if reg_len > 0 {
			if reader.loop_enabled {
				rel := (s.source_frame - reg_start) % reg_len
				if rel < 0 {
					rel += reg_len
				}
				s.source_frame = reg_start + rel
			} else if s.source_frame >= reg_end && all_eof {
				s.ended = true
			}
		}
	}

	return h, block_source_frame, s.ended
}
