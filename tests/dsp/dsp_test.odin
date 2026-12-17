package dsp_tests

import "core:math"
import "core:testing"
import "sfft:audio_types"
import "sfft:effects/delay"
import "sfft:effects/filter"
import "sfft:effects/reverb"
import "sfft:effects/saturation"
import "sfft:fft"
import "sfft:resample"
import "sfft:source"
import "sfft:stretch"

@(test)
test_fft_roundtrip :: proc(t: ^testing.T) {
	sizes := [3]int{256, 2048, 8192}
	for n in sizes {
		plan, ok := fft.plan_create(n)
		testing.expect(t, ok, "FFT plan creation failed")
		defer fft.plan_destroy(&plan)

		input := make([]f32, n)
		output := make([]f32, n)
		re := make([]f32, plan.bins)
		im := make([]f32, plan.bins)
		defer {
			delete(input)
			delete(output)
			delete(re)
			delete(im)
		}

		for i := 0; i < n; i += 1 {
			input[i] = math.sin(2.0*math.PI*17.0*f32(i)/f32(n)) + 0.5*math.cos(2.0*math.PI*53.0*f32(i)/f32(n))
		}

		fft.forward_real(&plan, input, re, im)
		fft.inverse_real(&plan, re, im, output)

		max_err: f32 = 0.0
		for i := 0; i < n; i += 1 {
			err := math.abs(input[i] - output[i])
			if err > max_err {
				max_err = err
			}
		}
		testing.expect(t, max_err < 1e-4, "FFT roundtrip error exceeded tolerance")
	}
}

@(test)
test_stretch_silence_and_determinism :: proc(t: ^testing.T) {
	sr := 44100.0
	frames := 4096
	silence_buf := make([]f32, frames)
	sine_buf := make([]f32, frames)
	defer {
		delete(silence_buf)
		delete(sine_buf)
	}
	for i := 0; i < frames; i += 1 {
		sine_buf[i] = math.sin(2.0 * math.PI * 220.0 * f32(i) / f32(sr))
	}

	// Silence -> silence
	sil_ptrs: [audio_types.MAX_CHANNELS][^]f32
	sil_ptrs[0] = raw_data(silence_buf)
	sil_asset, ok_sil := source.asset_from_planar(sil_ptrs, 1, i64(frames), sr, "silence")
	testing.expect(t, ok_sil, "silence asset")
	defer source.asset_destroy(&sil_asset)

	st_sil, ok_s1 := stretch.stretch_init(2048, 1, .Hann, .Independent, 42)
	testing.expect(t, ok_s1, "stretch init")
	defer stretch.stretch_destroy(&st_sil)

	reader_sil := source.Region_Reader{asset = &sil_asset, region = {0, i64(frames)}, loop_enabled = true}
	hop_sil: [audio_types.MAX_CHANNELS][]f32
	hop_sil[0] = make([]f32, st_sil.hop_size)
	defer delete(hop_sil[0])

	stretch.stretch_process_hop(&st_sil, &reader_sil, hop_sil)
	for x in hop_sil[0] {
		testing.expect(t, math.abs(x) < 1e-7, "silence should produce silence")
	}

	// Determinism with fixed seed
	sin_ptrs: [audio_types.MAX_CHANNELS][^]f32
	sin_ptrs[0] = raw_data(sine_buf)
	sin_asset, ok_sin := source.asset_from_planar(sin_ptrs, 1, i64(frames), sr, "sine")
	testing.expect(t, ok_sin, "sine asset")
	defer source.asset_destroy(&sin_asset)

	st_a, _ := stretch.stretch_init(2048, 1, .Hann, .Independent, 999)
	st_b, _ := stretch.stretch_init(2048, 1, .Hann, .Independent, 999)
	defer stretch.stretch_destroy(&st_a)
	defer stretch.stretch_destroy(&st_b)

	r_a := source.Region_Reader{asset = &sin_asset, region = {0, i64(frames)}, loop_enabled = true}
	r_b := source.Region_Reader{asset = &sin_asset, region = {0, i64(frames)}, loop_enabled = true}
	out_a: [audio_types.MAX_CHANNELS][]f32
	out_b: [audio_types.MAX_CHANNELS][]f32
	out_a[0] = make([]f32, st_a.hop_size)
	out_b[0] = make([]f32, st_b.hop_size)
	defer delete(out_a[0])
	defer delete(out_b[0])

	stretch.stretch_process_hop(&st_a, &r_a, out_a)
	stretch.stretch_process_hop(&st_b, &r_b, out_b)
	for i := 0; i < st_a.hop_size; i += 1 {
		testing.expect(t, math.abs(out_a[0][i] - out_b[0][i]) < 1e-6, "same seed must be deterministic")
	}

	// Freeze holds source_frame while continuing audio output
	st_a.freeze = true
	frozen_pos := st_a.source_frame
	stretch.stretch_process_hop(&st_a, &r_a, out_a)
	testing.expect(t, st_a.source_frame == frozen_pos, "freeze must hold source frame")
}

@(test)
test_effects_stability_and_latency :: proc(t: ^testing.T) {
	sr := 48000.0
	n := 2048
	buf := make([]f32, n)
	defer delete(buf)

	// Impulse + high freq sine
	buf[0] = 1.0
	for i := 1; i < n; i += 1 {
		buf[i] = 0.25 * math.sin(2.0*math.PI*10000.0*f32(i)/f32(sr))
	}

	view := audio_types.Planar_View{channel_count = 1, frame_count = n}
	view.channels[0] = raw_data(buf)

	// Filter LP
	flt: filter.Filter_State
	filter.filter_prepare(&flt, sr, 1)
	filter.filter_set_params(&flt, false, .Lowpass, 500.0, 0.707)
	filter.filter_process(&flt, view)
	tail_rms: f32 = 0.0
	for i := n/2; i < n; i += 1 {
		tail_rms += buf[i] * buf[i]
	}
	testing.expect(t, tail_rms < 0.5, "LP filter should attenuate 10 kHz tone")

	// Saturation constant latency & finite output
	sat: saturation.Saturation_State
	saturation.saturation_prepare(&sat, sr, 1)
	saturation.saturation_set_params(&sat, false, 18.0, 1.0)
	saturation.saturation_process(&sat, view)
	for x in buf {
		testing.expect(t, audio_types.is_finite_f32(x), "saturation output must be finite")
	}

	// Delay
	del: delay.Delay_State
	delay.delay_prepare(&del, sr, 1)
	defer delay.delay_destroy(&del)
	delay.delay_set_params(&del, false, 10.0, 0.95, 0.5)
	delay.delay_process(&del, view)
	for x in buf {
		testing.expect(t, audio_types.is_finite_f32(x), "delay output must be finite")
	}

	// Reverb
	rev: reverb.Reverb_State
	reverb.reverb_prepare(&rev, sr, 1)
	defer reverb.reverb_destroy(&rev)
	reverb.reverb_set_params(&rev, false, 0.8, 20.0, 0.5, 0.5)
	reverb.reverb_process(&rev, view)
	for x in buf {
		testing.expect(t, audio_types.is_finite_f32(x), "reverb output must be finite")
	}
}

@(test)
test_wav_and_resampler :: proc(t: ^testing.T) {
	n := 1024
	ch0 := make([]f32, n)
	defer delete(ch0)
	for i := 0; i < n; i += 1 {
		ch0[i] = 0.5 * math.sin(2.0*math.PI*440.0*f32(i)/44100.0)
	}
	ch_slices := [1][]f32{ch0}
	bytes, ok_enc := source.encode_wav_bytes(ch_slices[:], n, 44100, false)
	testing.expect(t, ok_enc, "encode wav")
	defer delete(bytes)

	asset, err := source.decode_wav_bytes(bytes, "mem.wav")
	testing.expect(t, err == .None, "decode wav")
	defer source.asset_destroy(&asset)
	testing.expect(t, asset.frame_count == i64(n), "frame count match")

	ra := resample.adapter_init(44100.0, 48000.0, 1)
	in_ch: [audio_types.MAX_CHANNELS][]f32
	out_ch: [audio_types.MAX_CHANNELS][]f32
	in_ch[0] = ch0
	out_buf := make([]f32, 2048)
	defer delete(out_buf)
	out_ch[0] = out_buf

	used, made := resample.adapter_process(&ra, in_ch, 0, n, out_ch, 0, 2048)
	testing.expect(t, used == n, "resampler consumed input")
	testing.expect(t, made > n, "upsampling 44.1->48k produces more frames")
}

@(test)
test_saturation_wet_impulse_is_centered_on_dry_latency :: proc(t: ^testing.T) {
	s: saturation.Saturation_State
	saturation.saturation_prepare(&s, 48000, 1)
	saturation.saturation_set_params(&s, false, 0, 1)
	s.current_active = 1
	data := [3]f32{0.1, 0, 0}
	view := audio_types.Planar_View{channel_count = 1, frame_count = len(data)}
	view.channels[0] = raw_data(data[:])
	saturation.saturation_process(&s, view)
	testing.expect(t, math.abs(data[0] - data[2]) < 1e-7, "wet impulse must be symmetric about one-sample dry delay")
	testing.expect(t, data[1] > data[0], "impulse center must be sample one")
}

@(test)
test_reverb_bypass_discards_old_history :: proc(t: ^testing.T) {
	r: reverb.Reverb_State
	reverb.reverb_prepare(&r, 48000, 1)
	defer reverb.reverb_destroy(&r)
	for k in 0..<reverb.FDN_LINES {
		for i in 0..<r.buf_lens[k] { r.buffers[k][i] = 1 }
		r.valid_frames[k] = r.buf_lens[k] - 1
		r.damp_state[k] = 1
	}
	data: [8192]f32
	view := audio_types.Planar_View{channel_count = 1, frame_count = len(data)}
	view.channels[0] = raw_data(data[:])
	reverb.reverb_process(&r, view) // fully bypassed, invalidate history
	reverb.reverb_set_params(&r, false, 0.5, 3, 0.4, 1)
	r.current_active = 1
	r.current_mix = 1
	reverb.reverb_process(&r, view)
	for x in data { testing.expect(t, x == 0, "re-enable must not resurrect stale reverb") }
}
