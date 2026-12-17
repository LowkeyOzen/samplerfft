package engine

import "base:runtime"
import "core:math"
import "core:os"
import "core:sync"
import "core:strings"
import "core:thread"
import "core:time"
import "sfft:analysis"
import "sfft:audio_types"
import "sfft:effects/chain"
import "sfft:parameters"
import "sfft:realtime"
import "sfft:resample"
import "sfft:source"
import "sfft:state"
import "sfft:stretch"

Transport_State :: enum i32 {
	Empty   = 0,
	Ready   = 1,
	Playing = 2,
	Paused  = 3,
	Ended   = 4,
}

Transport_Command :: enum i32 {
	Play      = 1,
	Pause     = 2,
	Rewind    = 3,
	Seek_Norm = 4,
}

// ============================================================================
// Offline Session (deterministic, synchronous, zero worker threads)
// ============================================================================

Offline_Session :: struct {
	generation:   u64,
	asset:        ^source.Source_Asset,
	reader:       source.Region_Reader,
	stretcher:    stretch.Stretch_Engine,
	resampler:    resample.Rate_Adapter,
	fx_chain:     chain.FX_Chain,
	params:       parameters.Param_Values,
	out_rate:     f64,
	channels:     int,
	hop_buf:      [audio_types.MAX_CHANNELS][]f32,
	hop_avail:    int,
	hop_offset:   int,
	source_eof:   bool,
	dry_pos:      i64,
	tail_frames:  int,
	silent_tail_frames: int,
	max_tail:     int,
	allocator:    runtime.Allocator,
}

offline_init :: proc(
	sess: ^Offline_Session,
	asset: ^source.Source_Asset,
	params: parameters.Param_Values,
	out_rate: f64,
	channels: int,
	seed: u64,
	allocator := context.allocator,
) -> bool {
	if sess == nil || asset == nil || asset.frame_count <= 0 {
		return false
	}
	ch_n := clamp(channels, 1, audio_types.MAX_CHANNELS)
	sr := out_rate > 0 ? out_rate : asset.sample_rate
	if !audio_types.is_finite_f64(sr) || sr < 8000 || sr > 384000 { return false }
	p := params

	preset_idx := int(math.round(parameters.param_get(&p, .FFT_Preset)))
	fft_size := audio_types.fft_size_for_preset(preset_idx)
	win_type := stretch.Window_Type(clamp(int(math.round(parameters.param_get(&p, .Window_Type))), 0, 2))
	phase_pol := parameters.param_get(&p, .Stereo_Phase_Linked) >= 0.5 ? stretch.Stereo_Phase_Policy.Linked : stretch.Stereo_Phase_Policy.Independent

	st, ok := stretch.stretch_init(fft_size, ch_n, win_type, phase_pol, seed, allocator)
	if !ok {
		return false
	}

	reg := source.compute_region_frames(asset, parameters.param_get(&p, .Region_Start), parameters.param_get(&p, .Region_End))
	xfade_ms := parameters.param_get(&p, .Loop_Crossfade_MS)
	xfade_frames := i64(f64(xfade_ms) * 0.001 * asset.sample_rate)

	sess^ = Offline_Session{
		asset     = asset,
		stretcher = st,
		resampler = resample.adapter_init(asset.sample_rate, sr, ch_n),
		params    = p,
		out_rate  = sr,
		channels  = ch_n,
		dry_pos   = reg.start,
		max_tail  = int(chain.MAX_TAIL_SECONDS * sr),
		allocator = allocator,
	}
	sess.reader = source.Region_Reader{
		asset                 = asset,
		region                = reg,
		loop_enabled          = parameters.param_get(&p, .Loop_Enabled) >= 0.5,
		loop_crossfade_frames = xfade_frames,
	}
	sess.stretcher.stretch_ratio = f64(parameters.param_get(&p, .Stretch_Ratio))
	sess.stretcher.freeze = parameters.param_get(&p, .Freeze) >= 0.5
	stretch.stretch_reset(&sess.stretcher, reg.start, true)

	for ch := 0; ch < ch_n; ch += 1 {
		sess.hop_buf[ch] = make([]f32, sess.stretcher.hop_size, allocator)
	}

	chain.chain_prepare(&sess.fx_chain, sr, ch_n, allocator)
	chain.chain_apply_params(&sess.fx_chain, &sess.params)
	return true
}

offline_destroy :: proc(sess: ^Offline_Session) {
	if sess == nil {
		return
	}
	stretch.stretch_destroy(&sess.stretcher)
	chain.chain_destroy(&sess.fx_chain)
	for ch := 0; ch < audio_types.MAX_CHANNELS; ch += 1 {
		if sess.hop_buf[ch] != nil {
			delete(sess.hop_buf[ch], sess.allocator)
		}
	}
	sess^ = {}
}

offline_render_block :: proc "contextless" (sess: ^Offline_Session, out_view: audio_types.Planar_View, render_tail: bool) -> (frames_written: int, finished: bool) {
	if sess == nil || out_view.frame_count <= 0 {
		return 0, true
	}

	ch_n := min(sess.channels, out_view.channel_count)
	produced := 0
	dry_mode := parameters.param_get(&sess.params, .Dry_Preview) >= 0.5

	for produced < out_view.frame_count {
		if sess.source_eof && sess.hop_offset >= sess.hop_avail {
			// Fill remaining with zero for FX tail
			for i := produced; i < out_view.frame_count; i += 1 {
				for ch := 0; ch < ch_n; ch += 1 {
					out_view.channels[ch][i] = 0.0
				}
			}
			produced = out_view.frame_count
			break
		}

		if sess.hop_offset >= sess.hop_avail {
			if dry_mode {
				hop_n := len(sess.hop_buf[0])
				for ch := 0; ch < ch_n; ch += 1 {
					eof := source.read_window(&sess.reader, sess.dry_pos, ch, sess.hop_buf[ch])
					if ch == 0 && eof {
						sess.source_eof = true
					}
				}
				if !sess.reader.loop_enabled && sess.dry_pos >= sess.reader.region.end {
					sess.source_eof = true
				}
				sess.dry_pos += i64(hop_n)
				if sess.reader.loop_enabled && sess.reader.region.end > sess.reader.region.start {
					reg_len := sess.reader.region.end - sess.reader.region.start
					rel := (sess.dry_pos - sess.reader.region.start) % reg_len
					if rel < 0 {
						rel += reg_len
					}
					sess.dry_pos = sess.reader.region.start + rel
				}
				sess.hop_avail = hop_n
				sess.hop_offset = 0
			} else {
				n_hop, _, eof := stretch.stretch_process_hop(&sess.stretcher, &sess.reader, sess.hop_buf)
				sess.hop_avail = n_hop
				sess.hop_offset = 0
				if eof {
					sess.source_eof = true
				}
			}
		}

		out_slices: [audio_types.MAX_CHANNELS][]f32
		for ch := 0; ch < ch_n; ch += 1 {
			out_slices[ch] = out_view.channels[ch][:out_view.frame_count]
		}
		in_used, out_made := resample.adapter_process(
			&sess.resampler,
			sess.hop_buf,
			sess.hop_offset,
			sess.hop_avail - sess.hop_offset,
			out_slices,
			produced,
			out_view.frame_count - produced,
		)
		sess.hop_offset += in_used
		produced += out_made
		if in_used == 0 && out_made == 0 {
			break
		}
	}

	chain.chain_process(&sess.fx_chain, out_view)

	mute := parameters.param_get(&sess.params, .Output_Mute) >= 0.5
	gain := mute ? f32(0.0) : audio_types.db_to_linear(parameters.param_get(&sess.params, .Output_Gain_DB))
	for ch := 0; ch < ch_n; ch += 1 {
		for i := 0; i < out_view.frame_count; i += 1 {
			out_view.channels[ch][i] = audio_types.sanitize_f32(out_view.channels[ch][i] * gain)
		}
	}

	if sess.source_eof {
		if !render_tail {
			return produced, true
		}
		sess.tail_frames += produced
		// A silent gap can precede a delayed echo. Wait a full maximum delay period.
		if chain.chain_is_silent(out_view) {
			sess.silent_tail_frames += produced
		} else {
			sess.silent_tail_frames = 0
		}
		if sess.silent_tail_frames >= chain.chain_silence_hold_frames(&sess.fx_chain) || sess.tail_frames >= sess.max_tail {
			return produced, true
		}
	}
	return produced, false
}

@(private)
write_all :: proc(file: ^os.File, bytes: []u8) -> bool {
	offset := 0
	for offset < len(bytes) {
		n, err := os.write(file, bytes[offset:])
		if err != nil || n <= 0 { return false }
		offset += n
	}
	return true
}

export_to_wav :: proc(
	asset: ^source.Source_Asset,
	params: parameters.Param_Values,
	seed: u64,
	out_rate: f64,
	duration_seconds: f64,
	include_tail: bool,
	out_path: string,
) -> bool {
	if asset == nil || !audio_types.is_finite_f64(duration_seconds) || duration_seconds <= 0 || len(out_path) == 0 {
		return false
	}
	sr := out_rate > 0 ? out_rate : asset.sample_rate
	if !audio_types.is_finite_f64(sr) || sr < 8000 || sr > 384000 { return false }
	ch_n := asset.channel_count

	sess: Offline_Session
	if !offline_init(&sess, asset, params, sr, ch_n, seed) {
		return false
	}
	defer offline_destroy(&sess)

	// Classic RIFF has a 32-bit size. Reject oversized requests before writing,
	// and stream fixed-size chunks instead of retaining hours of output in RAM.
	max_riff_frames := i64((u64(0xffffffff) - 36) / u64(ch_n * size_of(f32)))
	extra := include_tail ? i64(chain.MAX_TAIL_SECONDS * sr) : 0
	if duration_seconds * sr > f64(max_riff_frames - extra) { return false }
	target_frames := i64(math.ceil(duration_seconds * sr))
	max_total := target_frames + extra

	CHUNK :: 512
	out_bufs := make([][]f32, ch_n)
	for ch := 0; ch < ch_n; ch += 1 { out_bufs[ch] = make([]f32, CHUNK) }
	defer {
		for ch := 0; ch < ch_n; ch += 1 { delete(out_bufs[ch]) }
		delete(out_bufs)
	}
	tmp, err := os.create_temp_file(os.dir(out_path), ".samplerfft-*.wav")
	if err != nil { return false }
	tmp_path := strings.clone(os.name(tmp))
	defer delete(tmp_path)
	committed := false
	defer {
		if tmp != nil { os.close(tmp) }
		if !committed { os.remove(tmp_path) }
	}
	header, header_ok := source.encode_wav_bytes(out_bufs, 0, u32(sr), true)
	if !header_ok { return false }
	defer delete(header)
	if !write_all(tmp, header) { return false }

	written: i64 = 0
	for written < max_total {
		in_tail := written >= target_frames
		if in_tail { sess.source_eof = true; sess.hop_offset = sess.hop_avail }
		limit := in_tail ? max_total : target_frames
		n := int(min(i64(CHUNK), limit - written))
		view := audio_types.Planar_View{channel_count = ch_n, frame_count = n}
		for ch := 0; ch < ch_n; ch += 1 { view.channels[ch] = raw_data(out_bufs[ch]) }
		made, done := offline_render_block(&sess, view, in_tail)
		if made == 0 { break }
		bytes, ok := source.encode_wav_bytes(out_bufs, made, u32(sr), true)
		if !ok { return false }
		wrote := write_all(tmp, bytes[44:])
		delete(bytes)
		if !wrote { return false }
		written += i64(made)
		if in_tail && done { break }
	}
	// Patch just the RIFF/data lengths after the exact rendered length is known.
	data_size := u32(written * i64(ch_n * size_of(f32)))
	riff_size := data_size + 36
	for i := 0; i < 4; i += 1 {
		header[4+i] = u8(riff_size >> (u32(i)*8))
		header[40+i] = u8(data_size >> (u32(i)*8))
	}
	n_header, patch_err := os.write_at(tmp, header, 0)
	if patch_err != nil || n_header != len(header) { return false }
	close_err := os.close(tmp)
	tmp = nil
	if close_err != nil || os.rename(tmp_path, out_path) != nil { return false }
	committed = true
	return true
}

// ============================================================================
// Live Session (worker thread + SPSC queue + zero-alloc realtime callback)
// ============================================================================

Live_Session :: struct {
	seed:                u64,
	prepared:            bool,
	sample_rate:         f64,
	channels:            int,
	max_frames:          int,

	// Control-protected state
	ctrl_mutex:          sync.Mutex,
	active_asset:        ^source.Source_Asset,
	has_source:          u32,
	peaks:               analysis.Waveform_Peaks,

	// Atomic parameter slots for lock-free worker/callback reads
	atomic_params:       [parameters.PARAM_COUNT]f32,
	active_generation:   u64,
	configuration_generation: u64,
	worker_ack_gen:      u64,
	callback_ack_gen:    u64,
	seek_norm_bits:      u64,
	seek_pending:        u64, // Monotonic request revision; worker never clears a newer request.
	transport_state:     i32,
	playing_flag:        u32,

	// Worker & queue
	queue:               realtime.Audio_Block_Queue,
	worker_thread:       ^thread.Thread,
	worker_stop:         u32,

	// Callback-only state (NEVER touched off-callback while prepared)
	fx_chain:            chain.FX_Chain,
	cb_params:           parameters.Param_Values,
	current_gain:        f32,
	underrun_gain:       f32,
	gain_smooth_coeff:   f32,
	last_source_frame:   i64,
	last_peak_l:         f32,
	last_peak_r:         f32,
	underrun_count:      u64,

	// Offline bounce state (used when host sets is_offline=true)
	offline_bounce:      ^Offline_Session, // Callback-owned after atomic handoff
	pending_bounce:      ^Offline_Session, // Control/worker -> callback mailbox
	retired_bounce:      ^Offline_Session, // Callback -> worker reclamation mailbox
	prepared_bounce_gen: u64,             // Protected by ctrl_mutex
	callback_generation: u64,
	bounce_timeline_generation: u64,

	allocator:           runtime.Allocator,
}

live_create :: proc(seed: u64, allocator := context.allocator) -> ^Live_Session {
	s := new(Live_Session, allocator)
	sync.atomic_store_explicit(&s.seed, seed == 0 ? 1337 : seed, .Release)
	s.allocator = allocator
	defaults := parameters.param_defaults()
	for i := 0; i < parameters.PARAM_COUNT; i += 1 {
		sync.atomic_store_explicit(&s.atomic_params[i], defaults.values[i], .Release)
	}
	sync.atomic_store_explicit(&s.active_generation, 1, .Release)
	sync.atomic_store_explicit(&s.configuration_generation, 1, .Release)
	sync.atomic_store_explicit(&s.transport_state, i32(Transport_State.Empty), .Release)
	return s
}

live_destroy :: proc(s: ^Live_Session) {
	if s == nil {
		return
	}
	live_unprepare(s)

	sync.mutex_lock(&s.ctrl_mutex)
	if s.active_asset != nil {
		source.asset_release(s.active_asset)
		s.active_asset = nil
	}
	analysis.peaks_destroy(&s.peaks, s.allocator)
	sync.mutex_unlock(&s.ctrl_mutex)

	free(s, s.allocator)
}

// Lock-free parameter slots are the source of truth, including host render events.
live_param_snapshot :: proc "contextless" (s: ^Live_Session) -> parameters.Param_Values {
	p: parameters.Param_Values
	for i := 0; i < parameters.PARAM_COUNT; i += 1 {
		p.values[i] = sync.atomic_load_explicit(&s.atomic_params[i], .Acquire)
	}
	return p
}

@(private)
destroy_bounce :: proc(b: ^Offline_Session) {
	if b == nil { return }
	asset := b.asset
	allocator := b.allocator
	offline_destroy(b)
	source.asset_release(asset)
	free(b, allocator)
}

@(private)
worker_proc :: proc(t: ^thread.Thread) {
	context = runtime.default_context()
	s := (^Live_Session)(t.data)

	local_gen: u64 = 0
	has_stretcher := false
	stretcher: stretch.Stretch_Engine
	resampler: resample.Rate_Adapter
	reader: source.Region_Reader
	hop_buf: [audio_types.MAX_CHANNELS][]f32
	hop_avail := 0
	hop_offset := 0
	dry_pos: i64 = 0
	current_fft_preset := -1
	current_win_type := -1
	last_source_frame: i64 = 0
	worker_asset: ^source.Source_Asset
	reached_end := false
	last_seek_revision: u64 = 0

	defer {
		source.asset_release(worker_asset)
		if has_stretcher {
			stretch.stretch_destroy(&stretcher)
		}
		for ch := 0; ch < audio_types.MAX_CHANNELS; ch += 1 {
			if hop_buf[ch] != nil {
				delete(hop_buf[ch], s.allocator)
			}
		}
	}

	for sync.atomic_load_explicit(&s.worker_stop, .Acquire) == 0 {
		destroy_bounce(sync.atomic_exchange_explicit(&s.retired_bounce, nil, .Acq_Rel))
		cur_gen := sync.atomic_load_explicit(&s.active_generation, .Acquire)
		playing := sync.atomic_load_explicit(&s.playing_flag, .Acquire) != 0

		// Snapshot atomic parameters
		lp: parameters.Param_Values
		for i := 0; i < parameters.PARAM_COUNT; i += 1 {
			lp.values[i] = sync.atomic_load_explicit(&s.atomic_params[i], .Relaxed)
		}

		fft_preset := int(math.round(parameters.param_get(&lp, .FFT_Preset)))
		win_type := clamp(int(math.round(parameters.param_get(&lp, .Window_Type))), 0, 2)
		need_rebuild := (cur_gen != local_gen) || (fft_preset != current_fft_preset) || (win_type != current_win_type)

		if need_rebuild {
			reached_end = false
			sync.mutex_lock(&s.ctrl_mutex)
			asset := s.active_asset
			source.asset_retain(asset)
			// Snapshot source + generation together; old assets stay retained until replaced.
			cur_gen = sync.atomic_load_explicit(&s.active_generation, .Acquire)
			prepare_offline_bounce_locked(s)
			sync.mutex_unlock(&s.ctrl_mutex)
			source.asset_release(worker_asset)
			worker_asset = asset

			if has_stretcher {
				stretch.stretch_destroy(&stretcher)
				has_stretcher = false
			}
			for ch := 0; ch < audio_types.MAX_CHANNELS; ch += 1 {
				if hop_buf[ch] != nil {
					delete(hop_buf[ch], s.allocator)
					hop_buf[ch] = nil
				}
			}

			if asset != nil && asset.frame_count > 0 {
				fft_size := audio_types.fft_size_for_preset(fft_preset)
				phase_pol := parameters.param_get(&lp, .Stereo_Phase_Linked) >= 0.5 ? stretch.Stereo_Phase_Policy.Linked : stretch.Stereo_Phase_Policy.Independent
				st, ok := stretch.stretch_init(fft_size, s.channels, stretch.Window_Type(win_type), phase_pol, sync.atomic_load_explicit(&s.seed, .Acquire), s.allocator)
				if ok {
					stretcher = st
					has_stretcher = true
					for ch := 0; ch < s.channels; ch += 1 {
						hop_buf[ch] = make([]f32, stretcher.hop_size, s.allocator)
					}
					reg := source.compute_region_frames(asset, parameters.param_get(&lp, .Region_Start), parameters.param_get(&lp, .Region_End))
					reader = source.Region_Reader{
						asset                 = asset,
						region                = reg,
						loop_enabled          = parameters.param_get(&lp, .Loop_Enabled) >= 0.5,
						loop_crossfade_frames = i64(f64(parameters.param_get(&lp, .Loop_Crossfade_MS)) * 0.001 * asset.sample_rate),
					}
					resampler = resample.adapter_init(asset.sample_rate, s.sample_rate, s.channels)
					stretch.stretch_reset(&stretcher, reg.start, true)
					dry_pos = reg.start
					last_source_frame = reg.start
					hop_avail = 0
					hop_offset = 0
				}
			}
			current_fft_preset = fft_preset
			current_win_type = win_type
			local_gen = cur_gen
			sync.atomic_store_explicit(&s.worker_ack_gen, local_gen, .Release)
		}

		// Handle seek
		seek_revision := sync.atomic_load_explicit(&s.seek_pending, .Acquire)
		if seek_revision != last_seek_revision && has_stretcher {
			bits := sync.atomic_load_explicit(&s.seek_norm_bits, .Acquire)
			norm := audio_types.clamp_f64(transmute(f64)bits, 0.0, 1.0)
			target := clamp(i64(norm * f64(reader.asset.frame_count)), reader.region.start, reader.region.end - 1)
			stretch.stretch_reset(&stretcher, target, false)
			resample.adapter_reset(&resampler)
			last_source_frame = target
			reached_end = false
			dry_pos = target
			hop_avail = 0
			hop_offset = 0
			last_seek_revision = seek_revision
		}

		if !has_stretcher || !playing {
			time.sleep(4 * time.Millisecond)
			continue
		}

		// Update dynamic hop parameters
		reg := source.compute_region_frames(reader.asset, parameters.param_get(&lp, .Region_Start), parameters.param_get(&lp, .Region_End))
		reader.region = reg
		reader.loop_enabled = parameters.param_get(&lp, .Loop_Enabled) >= 0.5
		reader.loop_crossfade_frames = i64(f64(parameters.param_get(&lp, .Loop_Crossfade_MS)) * 0.001 * reader.asset.sample_rate)
		stretcher.stretch_ratio = f64(parameters.param_get(&lp, .Stretch_Ratio))
		stretcher.freeze = parameters.param_get(&lp, .Freeze) >= 0.5
		stretcher.phase_policy = parameters.param_get(&lp, .Stereo_Phase_Linked) >= 0.5 ? .Linked : .Independent
		dry_mode := parameters.param_get(&lp, .Dry_Preview) >= 0.5

		if reached_end && hop_offset >= hop_avail {
			time.sleep(4 * time.Millisecond)
			continue
		}

		// Fill queue up to high-water mark
		if realtime.queue_available_write(&s.queue) <= 4 {
			time.sleep(2 * time.Millisecond)
			continue
		}

		blk := realtime.queue_acquire_write_block(&s.queue)
		if blk == nil {
			time.sleep(2 * time.Millisecond)
			continue
		}

		blk.generation = local_gen
		blk.source_frame = last_source_frame
		blk.eof = false
		produced := 0

		for produced < realtime.BLOCK_FRAMES {
			if hop_offset >= hop_avail {
				if reached_end { break }
				if dry_mode {
					hop_n := len(hop_buf[0])
					for ch := 0; ch < s.channels; ch += 1 {
						eof := source.read_window(&reader, dry_pos, ch, hop_buf[ch])
						if ch == 0 && eof {
							reached_end = true
						}
					}
					last_source_frame = dry_pos
					dry_pos += i64(hop_n)
					if reader.loop_enabled && reader.region.end > reader.region.start {
						rl := reader.region.end - reader.region.start
						rel := (dry_pos - reader.region.start) % rl
						if rel < 0 { rel += rl }
						dry_pos = reader.region.start + rel
					}
					hop_avail = hop_n
					hop_offset = 0
				} else {
					n_hop, sf, eof := stretch.stretch_process_hop(&stretcher, &reader, hop_buf)
					last_source_frame = sf
					hop_avail = n_hop
					hop_offset = 0
					if eof { reached_end = true }
				}
			}

			in_used, out_made := resample.adapter_process(
				&resampler,
				hop_buf,
				hop_offset,
				hop_avail - hop_offset,
				blk.samples,
				produced,
				realtime.BLOCK_FRAMES - produced,
			)
			hop_offset += in_used
			produced += out_made
			if in_used == 0 && out_made == 0 {
				break
			}
		}

		blk.eof = reached_end && hop_offset >= hop_avail
		blk.valid_frames = produced
		if produced > 0 {
			realtime.queue_commit_write_block(&s.queue)
		} else {
			time.sleep(2 * time.Millisecond)
		}
	}
}

@(private)
prepare_offline_bounce_locked :: proc(s: ^Live_Session) {
	gen := sync.atomic_load_explicit(&s.configuration_generation, .Acquire)
	if s.prepared_bounce_gen == gen { return }
	if s.prepared && s.active_asset != nil && s.sample_rate > 0 {
		b := new(Offline_Session, s.allocator)
		if offline_init(b, s.active_asset, live_param_snapshot(s), s.sample_rate, s.channels, sync.atomic_load_explicit(&s.seed, .Acquire), s.allocator) {
			b.generation = gen
			source.asset_retain(s.active_asset)
			// Atomic exchange transfers ownership; callback never observes a partial rebuild.
			destroy_bounce(sync.atomic_exchange_explicit(&s.pending_bounce, b, .Acq_Rel))
		} else {
			free(b, s.allocator)
		}
	}
	s.prepared_bounce_gen = gen
}

live_prepare :: proc(s: ^Live_Session, sample_rate: f64, channels, max_frames: int) -> bool {
	if s == nil || !audio_types.is_finite_f64(sample_rate) || sample_rate < 8000 || sample_rate > 384000 || channels < 1 || channels > audio_types.MAX_CHANNELS || max_frames <= 0 {
		return false
	}
	live_unprepare(s)

	s.sample_rate = sample_rate
	s.channels = channels
	s.max_frames = max_frames
	s.gain_smooth_coeff = 1.0 - math.exp(-1.0 / (0.005 * f32(sample_rate)))
	s.current_gain = 1.0
	s.underrun_gain = 1.0

	s.cb_params = live_param_snapshot(s)
	chain.chain_prepare(&s.fx_chain, sample_rate, channels, s.allocator)
	chain.chain_apply_params(&s.fx_chain, &s.cb_params)

	realtime.queue_init(&s.queue, channels, s.allocator)
	sync.atomic_store_explicit(&s.worker_stop, 0, .Release)

	t := thread.create(worker_proc)
	if t == nil {
		chain.chain_destroy(&s.fx_chain)
		realtime.queue_destroy(&s.queue)
		return false
	}
	t.data = s
	s.worker_thread = t
	s.prepared = true
	thread.start(t)

	sync.mutex_lock(&s.ctrl_mutex)
	prepare_offline_bounce_locked(s)
	sync.mutex_unlock(&s.ctrl_mutex)
	return true
}

live_unprepare :: proc(s: ^Live_Session) {
	if s == nil || !s.prepared {
		return
	}
	sync.atomic_store_explicit(&s.worker_stop, 1, .Release)
	if s.worker_thread != nil {
		thread.join(s.worker_thread)
		thread.destroy(s.worker_thread)
		s.worker_thread = nil
	}
	destroy_bounce(s.offline_bounce)
	s.offline_bounce = nil
	destroy_bounce(sync.atomic_exchange_explicit(&s.pending_bounce, nil, .Acq_Rel))
	destroy_bounce(sync.atomic_exchange_explicit(&s.retired_bounce, nil, .Acq_Rel))
	s.prepared_bounce_gen = 0
	s.callback_generation = 0
	s.bounce_timeline_generation = 0
	chain.chain_destroy(&s.fx_chain)
	realtime.queue_destroy(&s.queue)
	s.prepared = false
}

live_reset :: proc(s: ^Live_Session) {
	if s == nil {
		return
	}
	sync.atomic_store_explicit(&s.seek_norm_bits, transmute(u64)f64(0), .Release)
	sync.atomic_add_explicit(&s.active_generation, 1, .Acq_Rel)
}

live_set_param :: proc "contextless" (s: ^Live_Session, id: parameters.Param_ID, value: f32) -> bool {
	if s == nil {
		return false
	}
	idx, ok := parameters.param_index_for_id(id)
	if !ok {
		return false
	}
	sanitized := parameters.param_sanitize_slot(idx, value)
	sync.atomic_store_explicit(&s.atomic_params[idx], sanitized, .Release)
	if id == .FFT_Preset || id == .Window_Type || id == .Dry_Preview {
		sync.atomic_add_explicit(&s.configuration_generation, 1, .Acq_Rel)
	}
	if id == .FFT_Preset || id == .Window_Type || id == .Region_Start || id == .Region_End || id == .Dry_Preview {
		sync.atomic_add_explicit(&s.active_generation, 1, .Acq_Rel)
	}
	return true
}

// Control-only batch restore: prepare a replacement bounce before returning to host.
live_restore_values :: proc(s: ^Live_Session, p: parameters.Param_Values, seed: u64, playing: bool) {
	sync.mutex_lock(&s.ctrl_mutex)
	defer sync.mutex_unlock(&s.ctrl_mutex)
	for i in 0..<parameters.PARAM_COUNT {
		sync.atomic_store_explicit(&s.atomic_params[i], parameters.param_sanitize_slot(i, p.values[i]), .Release)
	}
	sync.atomic_store_explicit(&s.seed, seed, .Release)
	sync.atomic_store_explicit(&s.playing_flag, playing ? 1 : 0, .Release)
	sync.atomic_store_explicit(&s.transport_state, i32(playing ? Transport_State.Playing : Transport_State.Paused), .Release)
	sync.atomic_store_explicit(&s.seek_norm_bits, transmute(u64)f64(0), .Release)
	sync.atomic_add_explicit(&s.configuration_generation, 1, .Acq_Rel)
	sync.atomic_add_explicit(&s.active_generation, 1, .Acq_Rel)
	prepare_offline_bounce_locked(s)
}

live_get_param :: proc(s: ^Live_Session, id: parameters.Param_ID) -> f32 {
	if s == nil {
		return 0.0
	}
	idx, ok := parameters.param_index_for_id(id)
	if !ok {
		return 0.0
	}
	return sync.atomic_load_explicit(&s.atomic_params[idx], .Acquire)
}

live_transport_command :: proc(s: ^Live_Session, cmd: Transport_Command, arg: f64) -> bool {
	if s == nil {
		return false
	}
	switch cmd {
	case .Play:
		sync.mutex_lock(&s.ctrl_mutex)
		has_src := s.active_asset != nil
		sync.mutex_unlock(&s.ctrl_mutex)
		if !has_src {
			return false
		}
		if sync.atomic_load_explicit(&s.transport_state, .Acquire) == i32(Transport_State.Ended) {
			sync.atomic_store_explicit(&s.seek_norm_bits, transmute(u64)f64(0), .Release)
			sync.atomic_add_explicit(&s.seek_pending, 1, .Acq_Rel)
			sync.atomic_add_explicit(&s.active_generation, 1, .Acq_Rel)
		}
		sync.atomic_store_explicit(&s.playing_flag, 1, .Release)
		sync.atomic_store_explicit(&s.transport_state, i32(Transport_State.Playing), .Release)
	case .Pause:
		sync.atomic_store_explicit(&s.playing_flag, 0, .Release)
		sync.atomic_store_explicit(&s.transport_state, i32(Transport_State.Paused), .Release)
	case .Rewind:
		sync.atomic_store_explicit(&s.seek_norm_bits, transmute(u64)f64(0.0), .Release)
		sync.atomic_add_explicit(&s.seek_pending, 1, .Acq_Rel)
		sync.atomic_add_explicit(&s.active_generation, 1, .Acq_Rel)
	case .Seek_Norm:
		if !audio_types.is_finite_f64(arg) { return false }
		clamped := audio_types.clamp_f64(arg, 0.0, 1.0)
		sync.atomic_store_explicit(&s.seek_norm_bits, transmute(u64)clamped, .Release)
		sync.atomic_add_explicit(&s.seek_pending, 1, .Acq_Rel)
		sync.atomic_add_explicit(&s.active_generation, 1, .Acq_Rel)
	case:
		return false
	}
	return true
}

live_set_asset :: proc(s: ^Live_Session, asset: source.Source_Asset) -> bool {
	if s == nil || asset.frame_count <= 0 {
		return false
	}
	new_ptr := new(source.Source_Asset, s.allocator)
	new_ptr^ = asset
	new_ptr.references = 1

	new_peaks := analysis.compute_peaks(new_ptr, 512, s.allocator)

	sync.mutex_lock(&s.ctrl_mutex)
	old_asset := s.active_asset
	s.active_asset = new_ptr
	sync.atomic_store_explicit(&s.has_source, 1, .Release)
	sync.atomic_store_explicit(&s.seek_norm_bits, transmute(u64)f64(0), .Release)
	sync.atomic_add_explicit(&s.configuration_generation, 1, .Acq_Rel)
	sync.atomic_add_explicit(&s.active_generation, 1, .Acq_Rel)
	analysis.peaks_destroy(&s.peaks, s.allocator)
	s.peaks = new_peaks
	prepare_offline_bounce_locked(s)
	sync.mutex_unlock(&s.ctrl_mutex)
	source.asset_release(old_asset)

	sync.atomic_store_explicit(&s.last_source_frame, 0, .Relaxed)
	if sync.atomic_load_explicit(&s.playing_flag, .Acquire) == 0 {
		sync.atomic_store_explicit(&s.transport_state, i32(Transport_State.Ready), .Release)
	}
	return true
}

// ============================================================================
// Realtime Render Callback (ZERO allocations, ZERO locks, ZERO file I/O)
// ============================================================================

@(private)
render_subslice :: proc "contextless" (
	s: ^Live_Session,
	in_view: audio_types.Planar_View,
	out_view: audio_types.Planar_View,
	start: int,
	count: int,
	is_offline: bool,
) {
	ch_n := min(s.channels, out_view.channel_count)
	gen := sync.atomic_load_explicit(&s.active_generation, .Acquire)
	sync.atomic_store_explicit(&s.callback_ack_gen, gen, .Release)
	playing := sync.atomic_load_explicit(&s.playing_flag, .Acquire) != 0

	if s.callback_generation != gen {
		chain.chain_reset(&s.fx_chain)
		s.callback_generation = gen
	}
	// A single retired slot provides backpressure; reclamation is never on callback.
	if sync.atomic_load_explicit(&s.retired_bounce, .Acquire) == nil {
		if b := sync.atomic_exchange_explicit(&s.pending_bounce, nil, .Acq_Rel); b != nil {
			old := s.offline_bounce
			s.offline_bounce = b
			sync.atomic_store_explicit(&s.retired_bounce, old, .Release)
		}
	}
	ended := sync.atomic_load_explicit(&s.transport_state, .Acquire) == i32(Transport_State.Ended)
	if !playing && !ended && sync.atomic_load_explicit(&s.has_source, .Acquire) != 0 {
		// Pausing a sample suspends its FX histories instead of leaking reverb/input audio.
		for ch := 0; ch < ch_n; ch += 1 {
			for i := 0; i < count; i += 1 { out_view.channels[ch][start+i] = 0 }
		}
		return
	}

	if is_offline && playing {
		sub_out := audio_types.Planar_View{channel_count = ch_n, frame_count = count}
		for ch := 0; ch < ch_n; ch += 1 {
			sub_out.channels[ch] = &out_view.channels[ch][start]
		}
		b := s.offline_bounce
		if b == nil || b.generation != sync.atomic_load_explicit(&s.configuration_generation, .Acquire) {
			for ch := 0; ch < ch_n; ch += 1 {
				for i := 0; i < count; i += 1 { sub_out.channels[ch][i] = 0 }
			}
			return
		}
		if s.bounce_timeline_generation != gen {
			b.reader.region = source.compute_region_frames(b.asset, parameters.param_get(&s.cb_params, .Region_Start), parameters.param_get(&s.cb_params, .Region_End))
			norm := transmute(f64)sync.atomic_load_explicit(&s.seek_norm_bits, .Acquire)
			target := clamp(i64(norm * f64(b.asset.frame_count)), b.reader.region.start, b.reader.region.end - 1)
			stretch.stretch_reset(&b.stretcher, target, true)
			resample.adapter_reset(&b.resampler)
			chain.chain_reset(&b.fx_chain)
			b.hop_avail = 0
			b.hop_offset = 0
			b.source_eof = false
			b.dry_pos = target
			b.tail_frames = 0
			b.silent_tail_frames = 0
			s.bounce_timeline_generation = gen
		}
		b.params = s.cb_params
		b.stretcher.stretch_ratio = f64(parameters.param_get(&b.params, .Stretch_Ratio))
		b.stretcher.freeze = parameters.param_get(&b.params, .Freeze) >= 0.5
		b.stretcher.phase_policy = parameters.param_get(&b.params, .Stereo_Phase_Linked) >= 0.5 ? .Linked : .Independent
		b.reader.loop_enabled = parameters.param_get(&b.params, .Loop_Enabled) >= 0.5
		b.reader.loop_crossfade_frames = i64(f64(parameters.param_get(&b.params, .Loop_Crossfade_MS)) * 0.001 * b.asset.sample_rate)
		chain.chain_apply_params(&b.fx_chain, &b.params)
		offline_render_block(b, sub_out, true)
		return
	}

	filled := 0
	natural_end := false
	if playing {
		for filled < count {
			blk := realtime.queue_peek_read_block(&s.queue, gen)
			if blk == nil {
				break
			}
			sync.atomic_store_explicit(&s.last_source_frame, blk.source_frame, .Relaxed)
			avail := blk.valid_frames - s.queue.read_offset
			take := min(avail, count - filled)
			for ch := 0; ch < ch_n; ch += 1 {
				src_ch := min(ch, s.queue.channels - 1)
				for i := 0; i < take; i += 1 {
					out_view.channels[ch][start+filled+i] = blk.samples[src_ch][s.queue.read_offset+i]
				}
			}
			natural_end = blk.eof && take == avail
			realtime.queue_consume_frames(&s.queue, take)
			filled += take
			if natural_end {
				sync.atomic_store_explicit(&s.playing_flag, 0, .Release)
				sync.atomic_store_explicit(&s.transport_state, i32(Transport_State.Ended), .Release)
				break
			}
		}

		if filled < count {
			// Underrun: zero remaining and ramp smoothly
			if !natural_end { sync.atomic_add_explicit(&s.underrun_count, 1, .Relaxed) }
			for ch := 0; ch < ch_n; ch += 1 {
				for i := filled; i < count; i += 1 {
					out_view.channels[ch][start+i] = 0.0
				}
			}
		}
	} else {
		// Pass input bus audio through FX chain when not playing a sample (enables AUv3 live FX / auval)
		for ch := 0; ch < ch_n; ch += 1 {
			has_in := !ended && ch < in_view.channel_count && in_view.channels[ch] != nil
			for i := 0; i < count; i += 1 {
				out_view.channels[ch][start+i] = has_in ? in_view.channels[ch][start+i] : 0.0
			}
		}
	}

	sub_view := audio_types.Planar_View{channel_count = ch_n, frame_count = count}
	for ch := 0; ch < ch_n; ch += 1 {
		sub_view.channels[ch] = &out_view.channels[ch][start]
	}

	chain.chain_apply_params(&s.fx_chain, &s.cb_params)
	chain.chain_process(&s.fx_chain, sub_view)

	mute := parameters.param_get(&s.cb_params, .Output_Mute) >= 0.5
	target_gain := mute ? f32(0.0) : audio_types.db_to_linear(parameters.param_get(&s.cb_params, .Output_Gain_DB))
	alpha := s.gain_smooth_coeff

	peak_l: f32 = 0.0
	peak_r: f32 = 0.0
	for i := 0; i < count; i += 1 {
		s.current_gain += alpha * (target_gain - s.current_gain)
		g := s.current_gain
		l := audio_types.sanitize_f32(sub_view.channels[0][i] * g)
		sub_view.channels[0][i] = l
		if math.abs(l) > peak_l { peak_l = math.abs(l) }
		if ch_n > 1 {
			r := audio_types.sanitize_f32(sub_view.channels[1][i] * g)
			sub_view.channels[1][i] = r
			if math.abs(r) > peak_r { peak_r = math.abs(r) }
		} else {
			peak_r = peak_l
		}
	}
	sync.atomic_store_explicit(&s.last_peak_l, peak_l, .Relaxed)
	sync.atomic_store_explicit(&s.last_peak_r, peak_r, .Relaxed)
}

live_render_realtime :: proc "contextless" (
	s: ^Live_Session,
	in_view: audio_types.Planar_View,
	out_view: audio_types.Planar_View,
	events: []parameters.Timed_Event,
	is_offline: bool,
) {
	if s == nil || !s.prepared || out_view.frame_count <= 0 {
		return
	}

	// Sync latest atomic parameter values into callback-local snapshot
	for i := 0; i < parameters.PARAM_COUNT; i += 1 {
		s.cb_params.values[i] = sync.atomic_load_explicit(&s.atomic_params[i], .Relaxed)
	}

	if len(events) == 0 {
		render_subslice(s, in_view, out_view, 0, out_view.frame_count, is_offline)
		return
	}

	// Split block at sample-accurate parameter event offsets (bounded to 64 events)
	cur := 0
	max_ev := min(len(events), 64)
	for ev_idx := 0; ev_idx < max_ev; ev_idx += 1 {
		ev := events[ev_idx]
		off := int(ev.sample_offset)
		if off < cur {
			off = cur
		}
		if off > out_view.frame_count {
			off = out_view.frame_count
		}
		if off > cur {
			render_subslice(s, in_view, out_view, cur, off-cur, is_offline)
			cur = off
		}
		if live_set_param(s, ev.id, ev.value) {
			parameters.param_set(&s.cb_params, ev.id, ev.value)
		}
	}

	if cur < out_view.frame_count {
		render_subslice(s, in_view, out_view, cur, out_view.frame_count-cur, is_offline)
	}
}

live_copy_telemetry :: proc(s: ^Live_Session) -> realtime.Telemetry_Snapshot {
	if s == nil {
		return {}
	}
	sync.mutex_lock(&s.ctrl_mutex)
	has_src := s.active_asset != nil
	total_frames := has_src ? s.active_asset.frame_count : 0
	src_rate := has_src ? s.active_asset.sample_rate : 0.0
	sync.mutex_unlock(&s.ctrl_mutex)

	return realtime.Telemetry_Snapshot{
		source_frame        = sync.atomic_load_explicit(&s.last_source_frame, .Relaxed),
		source_total_frames = total_frames,
		source_sample_rate  = src_rate,
		transport_state     = sync.atomic_load_explicit(&s.transport_state, .Acquire),
		underrun_count      = sync.atomic_load_explicit(&s.underrun_count, .Relaxed),
		peak_left           = sync.atomic_load_explicit(&s.last_peak_l, .Relaxed),
		peak_right          = sync.atomic_load_explicit(&s.last_peak_r, .Relaxed),
		has_source          = has_src,
		freeze              = live_get_param(s, .Freeze) >= 0.5,
		loop_enabled        = live_get_param(s, .Loop_Enabled) >= 0.5,
	}
}

live_snapshot_state :: proc(s: ^Live_Session) -> state.Project_State {
	st := state.state_default()
	if s == nil {
		return st
	}
	sync.mutex_lock(&s.ctrl_mutex)
	st.params = live_param_snapshot(s)
	st.seed = sync.atomic_load_explicit(&s.seed, .Acquire)
	st.playing = sync.atomic_load_explicit(&s.playing_flag, .Acquire) != 0
	if s.active_asset != nil {
		st.source_path = strings.clone(s.active_asset.path)
	}
	sync.mutex_unlock(&s.ctrl_mutex)
	return st
}
