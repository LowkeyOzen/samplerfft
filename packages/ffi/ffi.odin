package ffi

import "base:runtime"
import "core:c"
import "core:sync"
import "core:strings"
import "sfft:audio_types"
import "sfft:effects/chain"
import "sfft:engine"
import "sfft:parameters"
import "sfft:source"
import "sfft:state"

SFFT_ABI_VERSION :: u32(1)

C_Status :: enum c.int32_t {
	OK               = 0,
	ERR_INVALID_ARG  = 1,
	ERR_NOT_PREPARED = 2,
	ERR_IO           = 3,
	ERR_FORMAT       = 4,
	ERR_BUF_SMALL    = 5,
	ERR_STATE        = 6,
}

C_Param_Info :: struct {
	id:           u64,
	min_value:    f32,
	max_value:    f32,
	default_val:  f32,
	mapping:      c.int32_t,
	update_class: c.int32_t,
	key:          [48]u8,
	name:         [48]u8,
	unit:         [16]u8,
}

C_Param_Event :: struct {
	sample_offset: c.int32_t,
	param_id:      u64,
	value:         f32,
}

C_Telemetry :: struct {
	source_frame:        i64,
	source_total_frames: i64,
	source_sample_rate:  f64,
	transport_state:     c.int32_t,
	underrun_count:      u64,
	peak_left:           f32,
	peak_right:          f32,
	has_source:          u8,
	freeze:              u8,
	loop_enabled:        u8,
	_pad:                u8,
}

@(private)
copy_cstr :: proc "contextless" (dst: []u8, src: string) {
	for i := 0; i < len(dst); i += 1 {
		dst[i] = 0
	}
	n := min(len(src), len(dst)-1)
	for i := 0; i < n; i += 1 {
		dst[i] = src[i]
	}
}

@(export, link_name="sfft_abi_version")
sfft_abi_version :: proc "c" () -> u32 {
	return SFFT_ABI_VERSION
}

@(export, link_name="sfft_create")
sfft_create :: proc "c" (seed: u64) -> rawptr {
	context = runtime.default_context()
	return engine.live_create(seed)
}

@(export, link_name="sfft_destroy")
sfft_destroy :: proc "c" (handle: rawptr) {
	context = runtime.default_context()
	if handle == nil {
		return
	}
	engine.live_destroy((^engine.Live_Session)(handle))
}

@(export, link_name="sfft_prepare")
sfft_prepare :: proc "c" (handle: rawptr, sample_rate: f64, channel_count, max_frames: c.int32_t) -> C_Status {
	context = runtime.default_context()
	if handle == nil || !audio_types.is_finite_f64(sample_rate) || sample_rate < 8000 || sample_rate > 384000 || channel_count < 1 || max_frames < 1 {
		return .ERR_INVALID_ARG
	}
	s := (^engine.Live_Session)(handle)
	if !engine.live_prepare(s, sample_rate, int(channel_count), int(max_frames)) {
		return .ERR_INVALID_ARG
	}
	return .OK
}

@(export, link_name="sfft_unprepare")
sfft_unprepare :: proc "c" (handle: rawptr) {
	context = runtime.default_context()
	if handle == nil {
		return
	}
	engine.live_unprepare((^engine.Live_Session)(handle))
}

@(export, link_name="sfft_reset")
sfft_reset :: proc "c" (handle: rawptr) {
	context = runtime.default_context()
	if handle == nil {
		return
	}
	engine.live_reset((^engine.Live_Session)(handle))
}

@(export, link_name="sfft_fixed_latency_samples")
sfft_fixed_latency_samples :: proc "c" (handle: rawptr) -> c.int32_t {
	_ = handle
	return c.int32_t(chain.chain_fixed_latency_samples())
}

@(export, link_name="sfft_tail_time_seconds")
sfft_tail_time_seconds :: proc "c" (handle: rawptr) -> f64 {
	_ = handle
	return chain.MAX_TAIL_SECONDS
}

@(export, link_name="sfft_param_count")
sfft_param_count :: proc "c" () -> c.int32_t {
	return c.int32_t(parameters.PARAM_COUNT)
}

@(export, link_name="sfft_get_param_info")
sfft_get_param_info :: proc "c" (index: c.int32_t, out_info: ^C_Param_Info) -> C_Status {
	if out_info == nil || index < 0 || int(index) >= parameters.PARAM_COUNT {
		return .ERR_INVALID_ARG
	}
	descs := parameters.PARAM_DESCRIPTORS
	d := descs[index]
	out_info^ = C_Param_Info{
		id           = u64(d.id),
		min_value    = d.min_value,
		max_value    = d.max_value,
		default_val  = d.default_val,
		mapping      = c.int32_t(d.mapping),
		update_class = c.int32_t(d.update_class),
	}
	copy_cstr(out_info.key[:], d.key)
	copy_cstr(out_info.name[:], d.name)
	copy_cstr(out_info.unit[:], d.unit)
	return .OK
}

@(export, link_name="sfft_set_param")
sfft_set_param :: proc "c" (handle: rawptr, param_id: u64, value: f32) -> C_Status {
	context = runtime.default_context()
	if handle == nil {
		return .ERR_INVALID_ARG
	}
	s := (^engine.Live_Session)(handle)
	if !engine.live_set_param(s, parameters.Param_ID(param_id), value) {
		return .ERR_INVALID_ARG
	}
	return .OK
}

@(export, link_name="sfft_get_param")
sfft_get_param :: proc "c" (handle: rawptr, param_id: u64) -> f32 {
	context = runtime.default_context()
	if handle == nil {
		return 0.0
	}
	s := (^engine.Live_Session)(handle)
	return engine.live_get_param(s, parameters.Param_ID(param_id))
}

@(export, link_name="sfft_transport_command")
sfft_transport_command :: proc "c" (handle: rawptr, cmd: c.int32_t, arg: f64) -> C_Status {
	context = runtime.default_context()
	if handle == nil {
		return .ERR_INVALID_ARG
	}
	s := (^engine.Live_Session)(handle)
	if !engine.live_transport_command(s, engine.Transport_Command(cmd), arg) {
		return .ERR_STATE
	}
	return .OK
}

@(export, link_name="sfft_load_wav_file")
sfft_load_wav_file :: proc "c" (handle: rawptr, path_utf8: cstring) -> C_Status {
	context = runtime.default_context()
	if handle == nil || path_utf8 == nil {
		return .ERR_INVALID_ARG
	}
	s := (^engine.Live_Session)(handle)
	path := string(path_utf8)
	asset, err := source.load_wav_file(path, s.allocator)
	if err != .None {
		return err == .IO_Error ? .ERR_IO : .ERR_FORMAT
	}
	if !engine.live_set_asset(s, asset) {
		source.asset_destroy(&asset)
		return .ERR_FORMAT
	}
	return .OK
}

@(export, link_name="sfft_load_pcm_planar")
sfft_load_pcm_planar :: proc "c" (
	handle: rawptr,
	channels: [^][^]f32,
	channel_count: c.int32_t,
	frame_count: i64,
	sample_rate: f64,
	label_utf8: cstring,
) -> C_Status {
	context = runtime.default_context()
	if handle == nil || channels == nil || channel_count < 1 || channel_count > audio_types.MAX_CHANNELS || frame_count <= 0 || !audio_types.is_finite_f64(sample_rate) || sample_rate < 8000 || sample_rate > 384000 {
		return .ERR_INVALID_ARG
	}
	s := (^engine.Live_Session)(handle)
	ch_ptrs: [audio_types.MAX_CHANNELS][^]f32
	for ch := 0; ch < int(channel_count); ch += 1 {
		ch_ptrs[ch] = channels[ch]
	}
	label := label_utf8 != nil ? string(label_utf8) : ""
	asset, ok := source.asset_from_planar(ch_ptrs, int(channel_count), frame_count, sample_rate, label, s.allocator)
	if !ok {
		return .ERR_FORMAT
	}
	if !engine.live_set_asset(s, asset) {
		source.asset_destroy(&asset)
		return .ERR_FORMAT
	}
	return .OK
}

// Realtime audio render callback: NO allocations, NO locks, NO Odin context usage
@(export, link_name="sfft_render")
sfft_render :: proc "c" (
	handle: rawptr,
	in_channels: [^][^]f32,
	in_channel_count: c.int32_t,
	out_channels: [^][^]f32,
	out_channel_count: c.int32_t,
	frame_count: c.int32_t,
	events: [^]C_Param_Event,
	event_count: c.int32_t,
	is_offline: bool,
) {
	if handle == nil || out_channels == nil || out_channel_count < 1 || frame_count <= 0 {
		return
	}
	s := (^engine.Live_Session)(handle)
	valid := s.prepared && frame_count <= c.int32_t(s.max_frames) && out_channel_count == c.int32_t(s.channels)
	for ch := 0; ch < min(int(out_channel_count), audio_types.MAX_CHANNELS); ch += 1 {
		if out_channels[ch] == nil { valid = false }
	}
	if !valid {
		for ch := 0; ch < min(int(out_channel_count), audio_types.MAX_CHANNELS); ch += 1 {
			if out_channels[ch] != nil {
				for i := 0; i < int(frame_count); i += 1 { out_channels[ch][i] = 0 }
			}
		}
		return
	}

	in_view := audio_types.Planar_View{
		channel_count = clamp(int(in_channel_count), 0, audio_types.MAX_CHANNELS),
		frame_count   = int(frame_count),
	}
	if in_channels != nil {
		for ch := 0; ch < in_view.channel_count; ch += 1 {
			in_view.channels[ch] = in_channels[ch]
		}
	}

	out_view := audio_types.Planar_View{
		channel_count = clamp(int(out_channel_count), 1, audio_types.MAX_CHANNELS),
		frame_count   = int(frame_count),
	}
	for ch := 0; ch < out_view.channel_count; ch += 1 {
		out_view.channels[ch] = out_channels[ch]
	}

	ev_buf: [64]parameters.Timed_Event
	ev_n := 0
	if events != nil && event_count > 0 {
		ev_n = min(int(event_count), 64)
		for i := 0; i < ev_n; i += 1 {
			ev_buf[i] = parameters.Timed_Event{
				sample_offset = events[i].sample_offset,
				id            = parameters.Param_ID(events[i].param_id),
				value         = events[i].value,
			}
		}
	}

	engine.live_render_realtime(s, in_view, out_view, ev_buf[:ev_n], is_offline)
}

@(export, link_name="sfft_copy_telemetry")
sfft_copy_telemetry :: proc "c" (handle: rawptr, out_telemetry: ^C_Telemetry) -> C_Status {
	context = runtime.default_context()
	if handle == nil || out_telemetry == nil {
		return .ERR_INVALID_ARG
	}
	s := (^engine.Live_Session)(handle)
	t := engine.live_copy_telemetry(s)
	out_telemetry^ = C_Telemetry{
		source_frame        = t.source_frame,
		source_total_frames = t.source_total_frames,
		source_sample_rate  = t.source_sample_rate,
		transport_state     = c.int32_t(t.transport_state),
		underrun_count      = t.underrun_count,
		peak_left           = t.peak_left,
		peak_right          = t.peak_right,
		has_source          = t.has_source ? 1 : 0,
		freeze              = t.freeze ? 1 : 0,
		loop_enabled        = t.loop_enabled ? 1 : 0,
	}
	return .OK
}

@(export, link_name="sfft_copy_waveform_peaks")
sfft_copy_waveform_peaks :: proc "c" (
	handle: rawptr,
	out_min: [^]f32,
	out_max: [^]f32,
	bucket_count: c.int32_t,
	out_actual_buckets: ^c.int32_t,
) -> C_Status {
	context = runtime.default_context()
	if handle == nil || out_min == nil || out_max == nil || bucket_count <= 0 {
		return .ERR_INVALID_ARG
	}
	s := (^engine.Live_Session)(handle)
	sync.mutex_lock(&s.ctrl_mutex)
	defer sync.mutex_unlock(&s.ctrl_mutex)

	if s.peaks.bucket_count == 0 {
		if out_actual_buckets != nil {
			out_actual_buckets^ = 0
		}
		return .ERR_STATE
	}

	n := min(int(bucket_count), s.peaks.bucket_count)
	for i := 0; i < n; i += 1 {
		// Cover the entire source when the caller requests a smaller peak array.
		first := i * s.peaks.bucket_count / n
		last := (i+1) * s.peaks.bucket_count / n
		lo, hi := s.peaks.min_vals[first], s.peaks.max_vals[first]
		for j := first+1; j < last; j += 1 {
			lo = min(lo, s.peaks.min_vals[j])
			hi = max(hi, s.peaks.max_vals[j])
		}
		out_min[i], out_max[i] = lo, hi
	}
	if out_actual_buckets != nil {
		out_actual_buckets^ = c.int32_t(n)
	}
	return .OK
}

@(export, link_name="sfft_copy_state_json")
sfft_copy_state_json :: proc "c" (handle: rawptr, out_buf: [^]u8, buf_capacity: c.size_t, out_len: ^c.size_t) -> C_Status {
	context = runtime.default_context()
	if handle == nil || out_len == nil {
		return .ERR_INVALID_ARG
	}
	s := (^engine.Live_Session)(handle)
	st := engine.live_snapshot_state(s)
	defer if len(st.source_path) > 0 { delete(st.source_path) }
	bytes, ok := state.serialize_json(&st, context.temp_allocator)
	if !ok {
		return .ERR_STATE
	}
	defer delete(bytes, context.temp_allocator)

	out_len^ = c.size_t(len(bytes))
	if out_buf == nil || int(buf_capacity) < len(bytes) {
		return .ERR_BUF_SMALL
	}
	for i := 0; i < len(bytes); i += 1 {
		out_buf[i] = bytes[i]
	}
	return .OK
}

@(export, link_name="sfft_restore_state_json")
sfft_restore_state_json :: proc "c" (handle: rawptr, json_buf: [^]u8, json_len: c.size_t) -> C_Status {
	context = runtime.default_context()
	if handle == nil || json_buf == nil || json_len == 0 {
		return .ERR_INVALID_ARG
	}
	if json_len > state.MAX_STATE_JSON_BYTES { return .ERR_STATE }
	s := (^engine.Live_Session)(handle)
	st, ok := state.deserialize_json(json_buf[:int(json_len)], context.temp_allocator)
	if !ok {
		return .ERR_STATE
	}
	defer if len(st.source_path) > 0 { delete(st.source_path, context.temp_allocator) }

	sync.mutex_lock(&s.ctrl_mutex)
	already_loaded := s.active_asset != nil && s.active_asset.path == st.source_path
	sync.mutex_unlock(&s.ctrl_mutex)
	if !already_loaded && len(st.source_path) > 0 && (strings.has_suffix(st.source_path, ".wav") || strings.has_suffix(st.source_path, ".WAV")) {
		asset, err := source.load_wav_file(st.source_path, s.allocator)
		if err != .None { return .ERR_IO }
		if !engine.live_set_asset(s, asset) {
			source.asset_destroy(&asset)
			return .ERR_STATE
		}
	}
	engine.live_restore_values(s, st.params, st.seed, st.playing)
	return .OK
}

@(export, link_name="sfft_export_wav")
sfft_export_wav :: proc "c" (
	handle: rawptr,
	out_path_utf8: cstring,
	duration_seconds: f64,
	out_sample_rate: f64,
	include_tail: bool,
) -> C_Status {
	context = runtime.default_context()
	if handle == nil || out_path_utf8 == nil || duration_seconds <= 0 {
		return .ERR_INVALID_ARG
	}
	s := (^engine.Live_Session)(handle)
	sync.mutex_lock(&s.ctrl_mutex)
	asset := s.active_asset
	source.asset_retain(asset)
	params := engine.live_param_snapshot(s)
	seed := sync.atomic_load_explicit(&s.seed, .Acquire)
	sync.mutex_unlock(&s.ctrl_mutex)

	if asset == nil {
		return .ERR_STATE
	}
	defer source.asset_release(asset)
	if !audio_types.is_finite_f64(duration_seconds) || !audio_types.is_finite_f64(out_sample_rate) { return .ERR_INVALID_ARG }
	sr := out_sample_rate > 0 ? out_sample_rate : asset.sample_rate
	if sr < 8000 || sr > 384000 { return .ERR_INVALID_ARG }
	if !engine.export_to_wav(asset, params, seed, sr, duration_seconds, include_tail, string(out_path_utf8)) {
		return .ERR_IO
	}
	return .OK
}
