package realtime

import "base:runtime"
import "core:sync"
import "sfft:audio_types"

QUEUE_CAPACITY_BLOCKS :: 32 // Must be power of two
BLOCK_FRAMES :: 1024

Audio_Block :: struct {
	generation:   u64,
	source_frame: i64,
	valid_frames: int,
	eof:          bool,
	samples:      [audio_types.MAX_CHANNELS][]f32,
}

Audio_Block_Queue :: struct {
	blocks:      [QUEUE_CAPACITY_BLOCKS]Audio_Block,
	write_idx:   u64,
	read_idx:    u64,
	read_offset: int, // Consumer-only intra-block frame offset
	channels:    int,
	allocator:   runtime.Allocator,
}

Telemetry_Snapshot :: struct {
	source_frame:        i64,
	source_total_frames: i64,
	source_sample_rate:  f64,
	transport_state:     i32,
	underrun_count:      u64,
	peak_left:           f32,
	peak_right:          f32,
	has_source:          bool,
	freeze:              bool,
	loop_enabled:        bool,
}

queue_init :: proc(q: ^Audio_Block_Queue, channels: int, allocator := context.allocator) {
	queue_destroy(q)
	ch_n := clamp(channels, 1, audio_types.MAX_CHANNELS)
	q.channels = ch_n
	q.allocator = allocator
	for b := 0; b < QUEUE_CAPACITY_BLOCKS; b += 1 {
		for ch := 0; ch < ch_n; ch += 1 {
			q.blocks[b].samples[ch] = make([]f32, BLOCK_FRAMES, allocator)
		}
	}
	sync.atomic_store_explicit(&q.write_idx, 0, .Release)
	sync.atomic_store_explicit(&q.read_idx, 0, .Release)
	q.read_offset = 0
}

queue_destroy :: proc(q: ^Audio_Block_Queue) {
	if q == nil || q.channels == 0 {
		return
	}
	for b := 0; b < QUEUE_CAPACITY_BLOCKS; b += 1 {
		for ch := 0; ch < audio_types.MAX_CHANNELS; ch += 1 {
			if q.blocks[b].samples[ch] != nil {
				delete(q.blocks[b].samples[ch], q.allocator)
			}
		}
	}
	q^ = {}
}

queue_available_read :: proc "contextless" (q: ^Audio_Block_Queue) -> int {
	w := sync.atomic_load_explicit(&q.write_idx, .Acquire)
	r := sync.atomic_load_explicit(&q.read_idx, .Acquire)
	return int(w - r)
}

queue_available_write :: proc "contextless" (q: ^Audio_Block_Queue) -> int {
	return QUEUE_CAPACITY_BLOCKS - queue_available_read(q)
}

// Producer-only: returns pointer to next writable block slot, or nil if full
queue_acquire_write_block :: proc "contextless" (q: ^Audio_Block_Queue) -> ^Audio_Block {
	w := sync.atomic_load_explicit(&q.write_idx, .Relaxed)
	r := sync.atomic_load_explicit(&q.read_idx, .Acquire)
	if int(w-r) >= QUEUE_CAPACITY_BLOCKS {
		return nil
	}
	slot := w & (QUEUE_CAPACITY_BLOCKS - 1)
	return &q.blocks[slot]
}

// Producer-only: publish filled block
queue_commit_write_block :: proc "contextless" (q: ^Audio_Block_Queue) {
	w := sync.atomic_load_explicit(&q.write_idx, .Relaxed)
	sync.atomic_store_explicit(&q.write_idx, w+1, .Release)
}

// Consumer-only: returns pointer to next readable block, discarding stale generations automatically
queue_peek_read_block :: proc "contextless" (q: ^Audio_Block_Queue, active_generation: u64) -> ^Audio_Block {
	// A producer can publish while stale blocks are discarded. Bound callback work.
	for discarded := 0; discarded < QUEUE_CAPACITY_BLOCKS; discarded += 1 {
		r := sync.atomic_load_explicit(&q.read_idx, .Relaxed)
		w := sync.atomic_load_explicit(&q.write_idx, .Acquire)
		if r == w {
			return nil
		}
		slot := r & (QUEUE_CAPACITY_BLOCKS - 1)
		blk := &q.blocks[slot]
		if blk.generation != active_generation || blk.valid_frames <= q.read_offset {
			q.read_offset = 0
			sync.atomic_store_explicit(&q.read_idx, r+1, .Release)
			continue
		}
		return blk
	}
	return nil
}

// Consumer-only: advance read_offset and pop block when exhausted
queue_consume_frames :: proc "contextless" (q: ^Audio_Block_Queue, frames: int) {
	r := sync.atomic_load_explicit(&q.read_idx, .Relaxed)
	slot := r & (QUEUE_CAPACITY_BLOCKS - 1)
	blk := &q.blocks[slot]
	q.read_offset += frames
	if q.read_offset >= blk.valid_frames {
		q.read_offset = 0
		sync.atomic_store_explicit(&q.read_idx, r+1, .Release)
	}
}
