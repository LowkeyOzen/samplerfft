package engine_tests

import "core:math"
import "core:testing"
import "core:time"
import "sfft:audio_types"
import "sfft:engine"
import "sfft:parameters"
import "sfft:realtime"
import "sfft:source"
import "sfft:state"

@(test)
test_spsc_queue_wraparound :: proc(t: ^testing.T) {
	q: realtime.Audio_Block_Queue
	realtime.queue_init(&q, 2)
	defer realtime.queue_destroy(&q)

	// Push and pop 64 blocks (> capacity 32) to exercise wraparound
	for iter := 0; iter < 64; iter += 1 {
		blk := realtime.queue_acquire_write_block(&q)
		testing.expect(t, blk != nil, "queue should have space")
		blk.generation = 1
		blk.source_frame = i64(iter * 100)
		blk.valid_frames = realtime.BLOCK_FRAMES
		blk.samples[0][0] = f32(iter)
		realtime.queue_commit_write_block(&q)

		rblk := realtime.queue_peek_read_block(&q, 1)
		testing.expect(t, rblk != nil, "queue should have readable block")
		testing.expect(t, rblk.samples[0][0] == f32(iter), "block payload match")
		realtime.queue_consume_frames(&q, realtime.BLOCK_FRAMES)
	}

	testing.expect(t, realtime.queue_peek_read_block(&q, 1) == nil, "queue should be empty")
}

@(test)
test_offline_chunk_invariance :: proc(t: ^testing.T) {
	sr := 44100.0
	n := 4096
	in_buf := make([]f32, n)
	defer delete(in_buf)
	for i := 0; i < n; i += 1 {
		in_buf[i] = 0.5 * math.sin(2.0*math.PI*330.0*f32(i)/f32(sr))
	}
	ptrs: [audio_types.MAX_CHANNELS][^]f32
	ptrs[0] = raw_data(in_buf)
	asset, ok := source.asset_from_planar(ptrs, 1, i64(n), sr, "test")
	testing.expect(t, ok, "asset")
	defer source.asset_destroy(&asset)

	pv := parameters.param_defaults()
	parameters.param_set(&pv, .FFT_Preset, 0.0) // 2048
	parameters.param_set(&pv, .Stretch_Ratio, 4.0)

	total := 4096
	out_a := make([]f32, total)
	out_b := make([]f32, total)
	defer {
		delete(out_a)
		delete(out_b)
	}

	sess_a, sess_b: engine.Offline_Session
	testing.expect(t, engine.offline_init(&sess_a, &asset, pv, sr, 1, 777), "init a")
	defer engine.offline_destroy(&sess_a)
	testing.expect(t, engine.offline_init(&sess_b, &asset, pv, sr, 1, 777), "init b")
	defer engine.offline_destroy(&sess_b)

	// Render in 64-frame chunks vs 512-frame chunks
	for off := 0; off < total; off += 64 {
		v := audio_types.Planar_View{channel_count = 1, frame_count = 64}
		v.channels[0] = &out_a[off]
		engine.offline_render_block(&sess_a, v, false)
	}
	for off := 0; off < total; off += 512 {
		v := audio_types.Planar_View{channel_count = 1, frame_count = 512}
		v.channels[0] = &out_b[off]
		engine.offline_render_block(&sess_b, v, false)
	}

	for i := 0; i < total; i += 1 {
		testing.expect(t, math.abs(out_a[i] - out_b[i]) < 1e-6, "offline render must be chunk-size invariant")
	}
}

@(test)
test_state_json_roundtrip_and_sanitization :: proc(t: ^testing.T) {
	st := state.state_default()
	st.seed = 4242
	st.source_path = "/tmp/sample.wav"
	parameters.param_set(&st.params, .Stretch_Ratio, 32.0)
	parameters.param_set(&st.params, .Filter_Bypass, 0.0)
	parameters.param_set(&st.params, .Filter_Cutoff_Hz, 1500.0)

	json_bytes, ok_ser := state.serialize_json(&st)
	testing.expect(t, ok_ser, "serialize json")
	defer delete(json_bytes)

	restored, ok_de := state.deserialize_json(json_bytes)
	testing.expect(t, ok_de, "deserialize json")
	defer if len(restored.source_path) > 0 { delete(restored.source_path) }

	testing.expect(t, restored.seed == 4242, "seed restored")
	testing.expect(t, restored.source_path == "/tmp/sample.wav", "source path restored")
	testing.expect(t, math.abs(parameters.param_get(&restored.params, .Stretch_Ratio) - 32.0) < 1e-4, "stretch restored")
	testing.expect(t, math.abs(parameters.param_get(&restored.params, .Filter_Cutoff_Hz) - 1500.0) < 1e-2, "cutoff restored")

	// Reject malformed JSON
	bad := transmute([]u8)string("{not valid json")
	_, ok_bad := state.deserialize_json(bad)
	testing.expect(t, !ok_bad, "malformed json must be rejected")
}

@(test)
test_live_session_isolation :: proc(t: ^testing.T) {
	e1 := engine.live_create(100)
	e2 := engine.live_create(200)
	defer engine.live_destroy(e1)
	defer engine.live_destroy(e2)

	testing.expect(t, engine.live_prepare(e1, 44100.0, 2, 512), "prepare e1")
	testing.expect(t, engine.live_prepare(e2, 48000.0, 2, 512), "prepare e2")

	engine.live_set_param(e1, .Stretch_Ratio, 16.0)
	engine.live_set_param(e2, .Stretch_Ratio, 64.0)

	testing.expect(t, math.abs(engine.live_get_param(e1, .Stretch_Ratio) - 16.0) < 1e-4, "e1 isolated")
	testing.expect(t, math.abs(engine.live_get_param(e2, .Stretch_Ratio) - 64.0) < 1e-4, "e2 isolated")
}

// Regressions found during the architecture/realtime audit.
@(test)
test_host_automation_persists_between_buffers :: proc(t: ^testing.T) {
	s := engine.live_create(12)
	defer engine.live_destroy(s)
	testing.expect(t, engine.live_prepare(s, 48000, 1, 512), "prepare")
	input, output: [512]f32
	for i in 0..<512 { input[i] = 0.25 }
	iv := audio_types.Planar_View{channel_count = 1, frame_count = 512}
	ov := iv
	iv.channels[0] = raw_data(input[:])
	ov.channels[0] = raw_data(output[:])
	events := [1]parameters.Timed_Event{{sample_offset = 64, id = .Output_Mute, value = 1}}
	engine.live_render_realtime(s, iv, ov, events[:], false)
	testing.expect(t, engine.live_get_param(s, .Output_Mute) == 1, "render events must publish persistent parameter values")
	for _ in 0..<8 { engine.live_render_realtime(s, iv, ov, nil, false) }
	testing.expect(t, math.abs(output[511]) < 1e-5, "next buffers must retain automated mute")
}

@(test)
test_offline_reset_pause_and_automation :: proc(t: ^testing.T) {
	input: [4096]f32
	for i in 0..<len(input) { input[i] = 0.2 }
	ptrs: [audio_types.MAX_CHANNELS][^]f32
	ptrs[0] = raw_data(input[:])
	asset, ok := source.asset_from_planar(ptrs, 1, len(input), 48000, "memory")
	testing.expect(t, ok, "asset")
	s := engine.live_create(123)
	defer engine.live_destroy(s)
	engine.live_set_param(s, .Dry_Preview, 1)
	engine.live_set_param(s, .FFT_Preset, 0)
	testing.expect(t, engine.live_set_asset(s, asset), "load")
	testing.expect(t, engine.live_prepare(s, 48000, 1, 256), "prepare")
	out_a, out_b: [256]f32
	view := audio_types.Planar_View{channel_count = 1, frame_count = 256}
	view.channels[0] = raw_data(out_a[:])
	iv := view
	iv.channels[0] = raw_data(input[:])
	pos := s.fx_chain.delay.write_pos
	engine.live_render_realtime(s, iv, view, nil, false)
	for x in out_a { testing.expect(t, x == 0, "paused sample must not pass host input or FX tails") }
	testing.expect(t, s.fx_chain.delay.write_pos == pos, "pause must suspend FX history")
	engine.live_transport_command(s, .Play, 0)
	engine.live_render_realtime(s, {}, view, nil, true)
	engine.live_reset(s)
	view.channels[0] = raw_data(out_b[:])
	engine.live_render_realtime(s, {}, view, nil, true)
	for i in 0..<len(out_a) { testing.expect(t, out_a[i] == out_b[i], "offline reset must restart immediately without waiting for worker") }
	events := [1]parameters.Timed_Event{{id = .Output_Mute, value = 1}}
	engine.live_render_realtime(s, {}, view, events[:], true)
	for x in out_b { testing.expect(t, x == 0, "offline host events must affect rendered audio") }
}

@(test)
test_retained_asset_survives_replacement_and_teardown :: proc(t: ^testing.T) {
	input := [4]f32{0.1, 0.2, 0.3, 0.4}
	ptrs: [audio_types.MAX_CHANNELS][^]f32
	ptrs[0] = raw_data(input[:])
	s := engine.live_create(10)
	asset, _ := source.asset_from_planar(ptrs, 1, 4, 48000, "old")
	engine.live_set_asset(s, asset)
	retained := s.active_asset
	source.asset_retain(retained)
	for _ in 0..<4 {
		next, _ := source.asset_from_planar(ptrs, 1, 4, 48000, "new")
		engine.live_set_asset(s, next)
	}
	engine.live_destroy(s)
	testing.expect(t, retained.path == "old" && retained.channels[0][3] == 0.4, "export/reference must outlive active-source replacement")
	source.asset_release(retained)
}

@(test)
test_offline_tail_keeps_delayed_echo_after_silence :: proc(t: ^testing.T) {
	input: [1024]f32
	input[0] = 1
	ptrs: [audio_types.MAX_CHANNELS][^]f32
	ptrs[0] = raw_data(input[:])
	asset, _ := source.asset_from_planar(ptrs, 1, len(input), 48000, "impulse")
	defer source.asset_destroy(&asset)
	pv := parameters.param_defaults()
	parameters.param_set(&pv, .Dry_Preview, 1)
	parameters.param_set(&pv, .FFT_Preset, 0)
	parameters.param_set(&pv, .Loop_Enabled, 0)
	parameters.param_set(&pv, .Delay_Bypass, 0)
	parameters.param_set(&pv, .Delay_Time_MS, 100)
	parameters.param_set(&pv, .Delay_Feedback, 0)
	parameters.param_set(&pv, .Delay_Mix, 1)
	b: engine.Offline_Session
	testing.expect(t, engine.offline_init(&b, &asset, pv, 48000, 1, 22), "init")
	defer engine.offline_destroy(&b)
	b.fx_chain.delay.current_active = 1
	b.fx_chain.delay.current_mix = 1
	output: [64]f32
	view := audio_types.Planar_View{channel_count = 1, frame_count = 64}
	view.channels[0] = raw_data(output[:])
	found_echo := false
	for n in 0..<500 {
		_, done := engine.offline_render_block(&b, view, true)
		if n > 30 {
			for x in output { if math.abs(x) > 1e-4 { found_echo = true } }
		}
		if done { break }
	}
	testing.expect(t, found_echo, "silent tail blocks must not truncate a future delayed echo")
}

@(test)
test_nonlooping_live_playback_reaches_end :: proc(t: ^testing.T) {
	input: [1024]f32
	ptrs: [audio_types.MAX_CHANNELS][^]f32
	ptrs[0] = raw_data(input[:])
	asset, _ := source.asset_from_planar(ptrs, 1, len(input), 48000, "short")
	s := engine.live_create(1)
	defer engine.live_destroy(s)
	engine.live_set_param(s, .Dry_Preview, 1)
	engine.live_set_param(s, .FFT_Preset, 0)
	engine.live_set_param(s, .Loop_Enabled, 0)
	engine.live_set_asset(s, asset)
	testing.expect(t, engine.live_prepare(s, 48000, 1, 256), "prepare")
	engine.live_transport_command(s, .Play, 0)
	output: [256]f32
	view := audio_types.Planar_View{channel_count = 1, frame_count = len(output)}
	view.channels[0] = raw_data(output[:])
	ended := false
	for _ in 0..<200 {
		engine.live_render_realtime(s, {}, view, nil, false)
		if engine.live_copy_telemetry(s).transport_state == i32(engine.Transport_State.Ended) {
			ended = true
			break
		}
		time.sleep(time.Millisecond)
	}
	testing.expect(t, ended, "EOF must finish playback instead of producing endless underruns")
}
