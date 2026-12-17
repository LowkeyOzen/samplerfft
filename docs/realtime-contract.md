# SamplerFFT Realtime Contract

## Thread Ownership

| Thread / Domain | Allowed Operations | Forbidden Operations |
| --- | --- | --- |
| Main / AppKit Thread | UI rendering, gestures, 30 Hz telemetry polling, file dialogs | Direct DSP buffer mutation, audio-thread locks |
| Control / Lifecycle | `sfft_create`, `sfft_prepare`, `sfft_load_*`, `sfft_restore_state_json`, `sfft_destroy` | Calling while `sfft_render` is active during `prepare`/`destroy` |
| Synthesis Worker | FFT forward/inverse, phase randomization, rate adaptation, pushing blocks to `Audio_Block_Queue` | Calling AppKit/Objective-C, modifying FX chain state |
| Realtime Audio Callback (`sfft_render`) | Reading from `Audio_Block_Queue`, running preallocated FX chain, event splitting, gain/mute ramps, updating atomic telemetry | Heap allocation/free, mutexes, file I/O, logging, Objective-C/ARC, blocking waits |
| Offline Render / Export | Synchronous `Offline_Session` processing with independent state | Sharing mutable state with `Live_Session` |

## SPSC Queue & Memory Ordering

- `Audio_Block_Queue` is a fixed-capacity power-of-two ring (`32` blocks x `1024` frames = `32768` frames lookahead).
- Producer (synthesis worker) writes block data, then publishes `write_idx` with `.Release`.
- Consumer (realtime callback) reads `write_idx` with `.Acquire`, consumes partial/full blocks, then publishes `read_idx` with `.Release`.
- On queue underrun, `sfft_render` outputs silence without blocking and increments `underrun_count`. The planned click-free transition ramp remains incomplete.

## Generation & Asset Retirement

- Source loads, seeks, and structural FFT preset changes bump `active_generation` atomically. A separate configuration generation distinguishes resource changes from reset/seek timeline changes.
- Blocks tagged with an older `generation` are discarded by the realtime consumer.
- Engine-managed sources use retained ownership. Worker, prepared offline sessions, and exports retain the asset independently; last release and destruction occur off callback.
- Prepared offline sessions transfer through atomic pending/retired mailboxes. Control never mutates the callback's current session. Retired sessions are destroyed by worker/lifecycle code.
- FX reset invalidates delay/reverb storage in constant time. Pause suspends sample FX history; natural EOF continues the existing FX tail.
- Prepare/unprepare/destroy require host rendering to be quiescent. Structural automation during fast offline bounce remains unsupported; see `implementation-review.md`.

## Latency & Tail Policy

- **Fixed reported latency:** `1` sample (from the 2x oversampled saturation anti-aliasing filter's aligned dry/wet path, constant across bypass states).
- **Tail policy:** Offline export and host tail reporting use a `-80 dBFS` silence threshold with a `30.0 s` hard cap.
