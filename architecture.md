# SamplerFFT architecture and implementation plan

Status: original design baseline. An implementation now exists; see [implementation-review.md](docs/implementation-review.md) for verified alignment, corrections, and remaining gaps. The stages below describe the intended plan, not a claim that each stage is complete.

Prepared 2026-12-17 for a macOS learning project inspired by PaulXStretch, using Odin for the audio engine and AppKit for native Liquid Glass controls.

## 1. Scope and decisions

Build an extreme time-stretching sampler with a prominent sample waveform, Liquid Glass sliders and controls, and a simple FX section: **filter, reverb, delay, and saturation**. File import, region selection, playback, freeze, looping, and offline export support that workflow. Deliver a command-line renderer first, a standalone macOS application second, and an Audio Unit plugin third. The same Odin engine must power all three.

Product direction supplied after the initial plan: “En gros une zone wevforme en sample avec des composants liquides glass sliders et tout, une section fx simple genre filtre rev del et sat”. Interpret `rev`, `del`, and `sat` as reverb, delay, and saturation. The waveform and four straightforward effects are the initial product scope; advanced PaulXStretch spectral editing remains an optional learning extension. The stretch engine remains part of the original objective. Effect order, algorithms, and numeric defaults below are proposed design choices.

The proposed first Apple plugin format is **AUv3**, packaged inside the standalone application. This is a design choice, not a requirement implied by targeting macOS. Add **AUv2** if testing in the user's DAWs establishes that it is needed. AUv2 and AUv3 have different packaging and lifecycle requirements; an AUv3 extension is not a `.component` bundle. Do not promise compatibility with a DAW until it has been tested.

| Decision | Proposed baseline | Reason |
| --- | --- | --- |
| Platform | macOS, Apple Silicon first | Keeps the first native build manageable |
| UI toolkit | AppKit | Native macOS views work in standalone windows and AU editors |
| Glass | `NSGlassEffectView` on macOS 26+ | UIKit is unnecessary for the requested Mac interface |
| Older OS support | Optional macOS 14+ with ordinary AppKit materials | Adds a fallback without changing DSP; only commit after the binding/build spike |
| DSP and application model | Odin | Main learning goal |
| Apple lifecycle adapter | Small Objective-C adapter, C ABI into Odin | Handles AU classes, blocks, extension registration, and native entry points |
| UI implementation | Odin AppKit controller/view logic, with narrow Objective-C adapters where needed | Keeps project logic in Odin while making difficult runtime boundaries explicit |
| FFT | Accelerate/vDSP through a small local binding | Native macOS backend, no FFTW dependency in the initial product |
| Internal audio | Planar `f32`, integer frame counters, fractional position tracked in `f64` | Clear buffer ABI and stable long-duration accounting |
| First channel layouts | Mono and stereo | Multichannel belongs to the later parity phase |
| Build owner | Xcode for Apple bundles; Odin compiler for static engine/UI libraries | Xcode owns Apple metadata, resources, embedding, and signing |
| Product identity | SamplerFFT, provisional | Use distinct component IDs and branding from the reference |

The adapter is infrastructure, not a second DSP implementation. Swift is optional and is not required by this plan. A fully Odin AU implementation is a later interoperability exercise, not a prerequisite for learning the stretch algorithm.

Apple documents AppKit Liquid Glass and native AUv3 view controllers on macOS: [Liquid Glass adoption](https://developer.apple.com/documentation/technologyoverviews/adopting-liquid-glass), [NSGlassEffectView](https://developer.apple.com/documentation/appkit/nsglasseffectview), [AUViewController](https://developer.apple.com/documentation/coreaudiokit/auviewcontroller).

## 2. Reference inspection and its limits

Reference repository: [essej/paulxstretch](https://github.com/essej/paulxstretch), branch `main`. Source was inspected through GitHub/raw file views. A local clone was attempted but unavailable because shell networking could not resolve GitHub. No reference executable was built or listened to here. Browser views can reflect different crawl dates; this document is not a commit-pinned audit.

Before implementation, fetch a local checkout and record its exact commit in `docs/reference-revision.md`. Recheck every ported algorithm against that revision. The entries below identify inspected files/sections; they do not imply a line-by-line audit of the entire repository or bundled dependencies.

### Observed source structure

| Reference source | Observed responsibility | Proposed home |
| --- | --- | --- |
| [CMakeLists.txt](https://github.com/essej/paulxstretch/blob/main/CMakeLists.txt) | JUCE targets, plugin formats, FFT backend selection, platform sources | `macos/`, `scripts/`, `packages/fft/` |
| [PluginProcessor.h](https://github.com/essej/paulxstretch/blob/main/Source/PluginProcessor.h) | Parameter indices and processor-facing declarations | `packages/parameters/`, `packages/engine/` |
| [PluginProcessor.cpp](https://github.com/essej/paulxstretch/blob/main/Source/PluginProcessor.cpp) | Host processing, input capture, background/direct rendering selection, parameter and state wiring | `packages/engine/`, `packages/capture/`, `macos/AudioUnit/` |
| [Stretch.h](https://github.com/essej/paulxstretch/blob/main/Source/PS_Source/Stretch.h) | FFT and stretching interfaces, buffers, window types | `packages/fft/`, `packages/stretch/` |
| [Stretch.cpp](https://github.com/essej/paulxstretch/blob/main/Source/PS_Source/Stretch.cpp) | Magnitude analysis, randomized phase synthesis, overlap correction, source advancement, onset handling | `packages/stretch/` |
| [ProcessedStretch.h](https://github.com/essej/paulxstretch/blob/main/Source/PS_Source/ProcessedStretch.h) | Spectral settings and processing helpers | `packages/spectral/` |
| [ProcessedStretch.cpp](https://github.com/essej/paulxstretch/blob/main/Source/PS_Source/ProcessedStretch.cpp) | Ordered dispatch of enabled spectral stages | `packages/spectral/` |
| [StretchSource.h](https://github.com/essej/paulxstretch/blob/main/Source/PS_Source/StretchSource.h) | Playback/source API and orchestration state | `packages/source/`, `packages/transport/`, `packages/engine/` |
| [StretchSource.cpp](https://github.com/essej/paulxstretch/blob/main/Source/PS_Source/StretchSource.cpp) | Channel coordination, effect order, resampling, loop behavior, output buffering | `packages/engine/`, `packages/resample/` |
| [Input/AInputS.h](https://github.com/essej/paulxstretch/blob/main/Source/PS_Source/Input/AInputS.h) | File/memory input, read cache, selected region, loop crossfades | `packages/source/` |
| [BinauralBeats.cpp](https://github.com/essej/paulxstretch/blob/main/Source/PS_Source/BinauralBeats.cpp) | Additional stereo processing using Hilbert filters | `packages/stereo/`, later |
| [PluginEditor.h](https://github.com/essej/paulxstretch/blob/main/Source/PluginEditor.h) | Parameter widgets, zoom/selection, spectral visualization | `packages/ui/` |
| [RenderSettingsComponent.h](https://github.com/essej/paulxstretch/blob/main/Source/RenderSettingsComponent.h) | Export settings and render UI state | `packages/export/`, `packages/ui/` |
| [PaulStretchControl.h](https://github.com/essej/paulxstretch/blob/main/Source/PS_Source/PaulStretchControl.h) | Legacy control declarations, some conditional on `USEPSCONTROL` | Reference only; do not reproduce the legacy controller hierarchy |

`ps3_BufferingAudioSource` is referenced by the processor, but its implementation was not successfully retrieved during this inspection. The proposed concurrency model below is an original design, not a verified translation of that class.

### Lessons retained from the source

The core uses a full transform size twice its output block size. Analysis discards phase; synthesis generates new phases. Output blending includes explicit amplitude correction. Freeze holds source progression while synthesis continues. Onset handling can adjust progression, so exact duration is not always simply region duration multiplied by stretch. These details are concentrated in [Stretch.cpp](https://github.com/essej/paulxstretch/blob/main/Source/PS_Source/Stretch.cpp).

The reference's playback layer coordinates channels, supplies selected input, and adapts output to a different device rate. Spectral stage order is editable. Those responsibilities should stay outside an individual stretch voice. See [StretchSource.cpp](https://github.com/essej/paulxstretch/blob/main/Source/PS_Source/StretchSource.cpp).

The processor distinguishes background playback from direct non-realtime processing. Its callback also contains locking and conditional resizing. Preserve the useful separation of modes; establish stricter realtime boundaries for the new engine. See [PluginProcessor.cpp](https://github.com/essej/paulxstretch/blob/main/Source/PluginProcessor.cpp).

## 3. Feature coverage

These are delivery stages, not claims that the first version matches every PaulXStretch behavior.

| Feature family | First working version | Later coverage |
| --- | --- | --- |
| Input | WAV/AIFF import, mono/stereo | Additional system-supported formats, bounded streaming cache |
| Stretch | Extreme stretching, selectable FFT size | More windows, onset-aware progression, larger transforms |
| Playback | Play/pause, rewind, seek, region, loop crossfade | Host-follow policies and additional routing |
| Freeze | Hold source position, keep generating sound | Automated transitions with documented timing |
| Simple FX | Filter, saturation, delay, reverb with individual bypass and controls | Additional algorithms or routing if requested |
| Spectral effects | No advanced spectral editor required | Pitch/frequency shift, harmonics, ratio mixing, spread, tonal/noise, free filter, spectral compression |
| Order | Fixed audio FX chain | Optional spectral stage reorder in an advanced mode |
| Recording | None in first renderer | DAW input capture, then standalone input/output recording |
| Export | Bounded WAV render | AIFF, integer PCM/dither, loop count, cancellation, progress |
| Visualization | Cached waveform and playhead | Spectrum preview and editable spectral envelope |
| Presets/state | Versioned engine state | AU presets, portable assets, migrations |
| Plugin | AUv3 after standalone | AUv2 if DAW compatibility requires it |
| Extended parity | None promised initially | MIDI note control, multichannel, binaural processing |

The optional spectral feature inventory comes from [ProcessedStretch.h](https://github.com/essej/paulxstretch/blob/main/Source/PS_Source/ProcessedStretch.h) and [ProcessedStretch.cpp](https://github.com/essej/paulxstretch/blob/main/Source/PS_Source/ProcessedStretch.cpp). The four audio effects are a new product requirement, not a claim about effects found in those source files. The scheduling and parameter design below is proposed for SamplerFFT.

## 4. System boundaries

```mermaid
flowchart TD
    CLI[Offline CLI] --> EX[Export session]
    APP[macOS standalone] --> UI[AppKit UI / Odin view model]
    DAW[DAW] --> AU[AUv3 Objective-C lifecycle adapter]
    AU --> UI
    UI --> CTL[Control service / parameter model]
    CTL --> PREP[Source and configuration preparation]
    PREP --> WORK[Odin synthesis worker]
    WORK --> RING[Bounded audio block queue]
    RING --> RT[Odin realtime consumer]
    AU --> RT
    RT --> FX[Odin audio FX: filter / saturation / delay / reverb]
    FX --> OUT[Output gain / host output]
    APP --> RT
    EX --> DSP[Shared stretch and spectral kernels]
    EX --> OFX[Independent instance of shared audio FX kernels]
    WORK --> DSP
```

The diagram describes logical ownership. An AU extension may run in another process. The containing app and extension must not share raw pointers or assume a shared singleton. Each plugin instance has its own engine, asset access, parameters, random generators, queues, workers, and editor session. Any sharing of large immutable assets is an explicit later optimization.

The standalone app can instantiate the same AU class in process for playback, reusing the adapter and editor. The first CLI bypasses Apple plugin packaging and calls the Odin export engine directly.

## 5. Proposed repository and package layout

Each Odin package is one directory. Files below describe intended responsibilities; they are not files to create during this planning task.

```text
samplerfft/
  architecture.md
  README.md
  LICENSE
  THIRD_PARTY_NOTICES.md
  docs/
    reference-revision.md       # pinned upstream + port notes
    parameter-catalog.md        # stable identifiers, units, timing
    realtime-contract.md        # callback and ownership rules
    host-compatibility.md       # actual tested DAWs/OS/builds
  cmd/
    render/main.odin            # offline renderer executable
    inspect/main.odin           # optional file/state diagnostics
  packages/
    audio_types/                # frame ranges, planar views, formats
    parameters/                 # registry, values, mappings, events
    state/                      # schema, validation, migrations
    source/                     # immutable assets, region reader, cache
    fft/                        # plans, normalized spectrum interface
    stretch/                    # stretch voice and source progression
    spectral/                   # stage registry, chain, scratch buffers
    effects/
      filter/                   # sample-domain filter and smoothing
      saturation/               # drive, waveshaping, antialiasing
      delay/                    # stereo delay lines and feedback
      reverb/                   # stereo algorithmic reverb network
      chain/                    # fixed order, bypass, tail policy
    resample/                   # rate adapter and resampler state
    transport/                  # playback state machine and timelines
    realtime/                   # SPSC queues, buffer pools, telemetry
    engine/                     # sessions, worker, render consumer
    capture/                    # preallocated recording and handoff
    export/                     # independent render sessions and writers
    analysis/                   # waveform peaks, spectrum summaries
    stereo/                     # optional stereo/binaural processing
    ui/
      model/                    # presentation state and actions
      appkit/                   # Odin native view/controller logic
    ffi/                        # exported C ABI and validation
  platform/
    apple/
      accelerate/               # minimal local vDSP binding
      audiofiles/               # ExtAudioFile/AudioFile adapter
      appkit_extra/             # missing selectors/types only
  include/
    samplerfft.h                # versioned public C ABI
  macos/
    SamplerFFT.xcodeproj/        # app, extension, shared native target
    Standalone/                 # main, app delegate, audio graph
    AudioUnit/                  # AUAudioUnit subclass, factory, buses
    Editor/                     # AUViewController and small ObjC hooks
    Resources/                  # icons, assets, localizations
    Config/                     # plists, entitlements, xcconfigs
  scripts/
    build-engine.sh             # Odin compilation per architecture
    build-macos.sh              # xcodebuild orchestration
    validate-au.sh              # discovery + supported AU checks
  tests/
    dsp/                        # numeric/behavioral verification
    engine/                     # queue, transitions, lifetime tests
    state/                      # compatibility and malformed inputs
    interop/                    # C ABI and native lifecycle harness
    fixtures/                   # small generated/licensed signals
  benchmarks/                   # FFT sizes, worker throughput, latency
  build/                        # generated; ignored
```

### Dependency direction

`audio_types` is the shared leaf. `parameters` defines metadata without importing UI or AU classes. `state` depends on parameter and chain descriptions, not a live engine. `stretch` depends on `fft` and numeric utilities; optional `spectral` transforms buffers through a narrow interface. `effects/chain` composes the four sample-domain effects without importing the engine or UI. `engine` composes DSP, transport, source access, FX, and scheduling. `ffi` wraps the engine. UI consumes a control facade and telemetry snapshots.

Avoid import cycles between `engine`, `export`, and `ui`: export constructs its own engine session; engine never calls export or UI. Apple types stay in platform adapters/native shell and `ui/appkit`, outside portable DSP. An internal package import collection may be added to build scripts; relative imports are sufficient initially.

## 6. Package contracts and memory ownership

| Package | Main concepts | Ownership and important boundary |
| --- | --- | --- |
| `audio_types` | AudioBufferView, FrameRange, StreamFormat | Views borrow planar channel memory for one call; ranges are half-open |
| `parameters` | ParameterDescriptor, ParameterValues, TimedEvent | Stable IDs and plain values; no view objects or host pointers |
| `state` | ProjectState, AssetReference, ChainDescription | Serializable data; validated before engine publication |
| `source` | SourceAsset, RegionReader, SourceCache | Control/loader owns assets; worker owns its reader cursor |
| `fft` | FFTPlan, SpectrumView | Plans and scratch allocated off callback; backend packing hidden |
| `stretch` | StretchVoice, SynthesisConfig | One mutable voice per channel; no source files or UI references |
| `spectral` | StageKind, StageConfig, StageChain | Fixed-capacity stage list; scratch allocated for maximum active bins |
| `effects/filter` | FilterConfig, FilterState | Per-channel history; smooth coefficient/control changes |
| `effects/saturation` | SaturationConfig, SaturationState | Preallocated antialiasing state and compensated dry path |
| `effects/delay` | DelayConfig, DelayState | Reserved stereo lines; no resizing during playback |
| `effects/reverb` | ReverbConfig, ReverbState | Reserved delay network and damping state per instance |
| `effects/chain` | FXConfig, FXChainState | Audio callback owns live state; export owns a separate instance |
| `resample` | RateAdapter | Persistent history; contributes explicit delay |
| `transport` | PlaybackState, TimelineAnchor | Commands and state transitions; source and output clocks remain distinct |
| `realtime` | AudioBlockQueue, EventQueue, Telemetry | Bounded storage, declared producer/consumer and overflow policy |
| `engine` | PreparedConfig, LiveSession, OfflineSession | Coordinates lifetime; exclusive owner of mutable processing state |
| `capture` | CapturePool, CaptureState | Callback writes only into reserved memory; loader commits immutable asset |
| `export` | ExportJob, RenderLimit, Progress | Separate engine instance; owns writer, cancellation, and temporary output |
| `analysis` | PeakPyramid, SpectrumSummary | Background computation; immutable UI-facing snapshots |
| `ui/model` | EditorModel, UserAction | Main-thread state; sends commands, never edits active DSP buffers |
| `ui/appkit` | EditorController, WaveformView | Main thread only; obeys native object lifetime rules |
| `ffi` | Opaque engine handle, C structs, status codes | No Odin strings, dynamic arrays, context pointers, or exceptions in public ABI |

Use explicit allocators for sessions, source assets, FFT plans, and analysis caches. A worker may allocate during preparation, but steady-state synthesis should reuse buffers. The render callback cannot allocate, free, perform file I/O, take a mutex, log synchronously, or invoke UI/Objective-C operations. Apple gives the same realtime restrictions in its [custom audio effect sample](https://developer.apple.com/documentation/avfaudio/creating-custom-audio-effects).

## 7. DSP specification

### 7.1 Canonical dimensions

Use `N` exclusively for full FFT length, `H = N/2` for output hop, and `B = N/2 + 1` for canonical real-spectrum bins. Do not overload FFT size, output hop, and host callback size. The callback can request any supported frame count independent of `H`.

The initial kernel uses windowed real FFT analysis, editable magnitudes, fresh per-bin phases, inverse FFT, and overlap synthesis. Keep source progression independent of output production. The first offline milestone may use a simplified kernel; claim reference parity only after amplitude, window, onset, and boundary behavior have been compared with a pinned reference. [Reference kernel](https://github.com/essej/paulxstretch/blob/main/Source/PS_Source/Stretch.cpp)

### 7.2 Initial proposed numeric contract

These are project choices, not copied upstream defaults:

- FFT presets: powers of two, initially 2,048 through 131,072. Enable larger sizes only after profiling and memory budgeting.
- Audio samples and spectral magnitudes: `f32`; time/rate calculations: `f64`; absolute positions: `i64` frames.
- Stretch ratio: initially 1 through 1,024, default 8. Compression below 1 is a later mode with separately tested advancement.
- Use integer source frames plus a fractional accumulator. Do not repeatedly add tiny increments to a large floating-point absolute timestamp.
- Use one explicit, serializable PRNG state per channel; reproducible tests supply a seed. Never use a process-global random generator.
- Supply a stereo phase policy: independent phases for width, linked phases for correlated/mono sources. Default and persistence must be explicit.
- Distinguish a stretch ratio of 1 from dry preview: randomized-phase output at 1 still changes the sound.
- Reject non-finite parameters; clamp valid ranges before processing. Suppress non-finite output and increment a diagnostic counter.

At engine rate `Fs`, a hop represents `H/Fs` seconds and a transform spans `N/Fs`. With stretch `S`, the nominal source advance per output hop is `H/S` source frames when processing at the source rate. If rate conversion happens elsewhere, convert units explicitly. Freeze sets advancement to zero; pause stops audible playback. Neither should silently become the other.

### 7.3 FFT backend

Wrap [Accelerate/vDSP](https://developer.apple.com/documentation/accelerate/vdsp) behind plan creation, forward transform, and inverse transform operations. Define a canonical scaling convention and test it independently of stretching. Packed real transforms need special treatment for DC and Nyquist; expose neither packing nor backend scale factors to spectral stages.

A minimal local C binding is planned because complete Accelerate coverage was not established in the inspected Odin package catalog. A tiny C shim is acceptable if SDK types are awkward. Do not assume an existing `vendor:darwin/Accelerate` import. Keep a simple reference DFT for tiny test signals if useful; it is a test oracle, not a production backend.

### 7.4 Optional spectral stages

This section preserves the reference-study roadmap. It is not a dependency of the initial waveform-and-FX interface. The basic filter requested for that interface is the sample-domain filter in section 7.5, independent of the optional spectral band filter below.

Each stage receives magnitudes, bin count, bin-to-Hz conversion, immutable settings, and reserved scratch. Stage input/output aliasing must be documented. Disabled stages preserve input. Above-Nyquist energy is discarded; no wraparound indexing.

| Stage | Planned operation | Verification focus |
| --- | --- | --- |
| Pitch | Remap bin frequencies by a musical ratio | Octave placement, interpolation, energy behavior |
| Frequency shift | Offset frequencies by Hz | Negative shifts and boundaries |
| Band filter | Attenuate outside/inside a selected band | Cutoff ordering, Nyquist |
| Harmonics | Apply a harmonic magnitude mask | Bandwidth and center-frequency behavior |
| Ratio mix | Sum weighted frequency-scaled copies | Neutral configuration, gain control |
| Spread | Redistribute magnitude around frequencies | Width, edge behavior, finite output |
| Tonal/noise | Separate emphasis using local spectral structure | Stable response to sine and noise |
| Free filter | Apply a user envelope over frequency | Log frequency mapping and interpolation |
| Spectral compression | Reshape magnitude distribution | Silence and extreme values |

If advanced spectral processing is pursued, implement the first three, then introduce the rest one at a time. The complete stage list corresponds to the reference's [processed stretch dispatch](https://github.com/essej/paulxstretch/blob/main/Source/PS_Source/ProcessedStretch.cpp). Exact helper formulas and their audible response must be reviewed individually during their implementation.

### 7.5 Simple audio FX rack

Proposed fixed signal flow:

```text
Sample -> stretch -> optional spectral stages -> output-rate conversion
       -> playback queue -> filter -> saturation -> delay -> reverb -> gain -> output
```

Dry sample preview also enters the same FX rack, allowing the effects to be heard without stretching. An explicit FX bypass auditions the source without those effects. The waveform continues to show the imported sample and region; it is not destructively rewritten by FX.

Process the four effects at the host/device output rate, after the playback queue. This allows their controls to respond to host sample-offset events without waiting for synthesis lookahead. The callback runs only fixed-cost, preallocated DSP: no FFT reverb, locks, file access, plan creation, or native UI calls. Offline export uses identical kernels in the same order with independent histories. Profile the complete chain before enabling every effect in the supported realtime configuration.

| Module | Proposed first algorithm | Visible controls | Initial state |
| --- | --- | --- | --- |
| Filter | Two-pole state-variable low-pass/high-pass | Mode, cutoff, resonance, bypass | Bypassed; LP, 12 kHz cutoff, moderate resonance |
| Saturation | Smooth soft clipping with fixed 2x oversampling | Drive, mix, bypass | Bypassed; 0 dB drive, 100% mix |
| Delay | Stereo fractional delay, initially free-running | Time, feedback, mix, bypass | Bypassed; 350 ms, 25% feedback, 20% mix |
| Reverb | Small algorithmic feedback delay network | Size, decay, damping, mix, bypass | Bypassed; medium size, 3 s decay, 25% mix |

These are provisional defaults. Keep controls compact and label physical units. Hide oversampling implementation settings from the main panel; they are preparation-time choices. Reserve delay storage for a proposed maximum of 4 seconds at the negotiated sample rate. Cap delay feedback below unity and constrain the reverb network to stable decay settings. Delay/reverb output is not allowed to create unbounded feedback even with maximum settings.

Smooth continuous changes and bypass/mix transitions. Changes in delay time use interpolation and a controlled dual-read crossfade; do not jump read indices or resize storage. Size changes in the reverb similarly need a bounded transition. Test the saturation antialiasing filter and align its dry/mix and bypass paths with its wet-path delay. Keep that delay constant across bypass states and include it in latency reporting. A different oversampling factor requires prepared state and host latency renegotiation.

Each effect has independent wet history. Bypass fades to dry and clears/retire-resets the muted effect's history under audio-thread ownership, with bounded per-block clearing for large buffers. Re-enabling begins from a known state. At a natural sample end, feed zeros through the chain until tails reach a threshold or the explicit tail cap. Pause fades the output to silence and suspends playback/FX advancement; resume continues from retained history. Rewind, new source, and seek clear old FX history through an acknowledged bounded reset to avoid playing the previous region's echoes. Freeze keeps feeding synthesized audio into the FX.

Export separates musical output duration from an optional tail allowance. Proposed defaults are a -80 dBFS tail threshold and a 30-second cap, both subject to testing; an explicit hard duration always wins. Host tail reporting must follow the configured bounded delay/reverb behavior and be verified in actual bounce tests.

## 8. Source assets, rate conversion, and transport

### Source loading

Start with full decode into immutable planar memory, with a configurable byte limit and clear failure when exceeded. Validate channel count, frames, sample rate, integer overflow, and estimated allocation before decoding. Use Apple's audio-file APIs through `platform/apple/audiofiles`; no bundled codec stack is needed for the first WAV/AIFF milestone.

A loader job creates the asset and waveform cache. A request generation prevents an old load from replacing a newer selection. The engine keeps the previous asset alive until both worker and callback have acknowledged the replacement. Loading failure leaves the previous source usable.

Later, add a block cache and disk reader. Missing cache data must not trigger disk access in the audio callback. Long-source support needs its own seeking, loop-boundary, cache-pressure, and offline tests.

### Rate conversion

Keep the stretch kernel at source sample rate and adapt synthesized output to the device/host rate. This preserves source-frequency semantics while allowing the host to change rates. The resampler owns persistent history and reports its delay. Dry preview uses a separate prepared reader/rate path. A reference-quality offline resampler and a bounded streaming path may share coefficients but cannot share mutable state.

Evaluate the Apple AudioConverter path or a small dedicated resampler during the platform spike; select based on support for reserved buffers, deterministic offline use, delay reporting, and measured quality. This dependency is deliberately unresolved rather than assuming that the upstream WDL class can be used directly from Odin.

### Transport

Model at least `empty`, `loading`, `ready`, `priming`, `playing`, `paused`, `seeking`, `reconfiguring`, `ended`, and `error`. Capture has a separate state machine.

Store source frame, generated output frame, consumed output frame, and host sample time separately. Queue blocks carry source-position metadata so the UI playhead follows audible playback rather than the worker's future position.

Use half-open selected regions `[start, end)`, validate non-empty selections, and clamp crossfade length to the available region. Precompute loop boundaries off callback. A seek or new region starts a new generation, discards stale queued audio through the queue protocol, resets overlap/resampler history, primes output, and fades in. Rapid seeks coalesce to the newest request.

Default standalone playback follows its own transport. Default plugin playback is gated by the host's running state, with an explicit free-running preview option. Detect host discontinuities rather than deriving source position from DAW beats. Tempo sync is a later feature. A frozen or looping source can be indefinite, so every export needs an explicit frame/duration/loop limit.

## 9. Realtime scheduling and queue protocol

### Threads and work domains

| Domain | Allowed work |
| --- | --- |
| Main/AppKit thread | Native views, gestures, dialogs, presentation |
| Serialized control service | Validate commands, prepare configurations, initiate loads, publish state |
| Loader/analysis jobs | File access, decode, peaks, optional cache filling |
| Synthesis worker per live engine | FFT, spectral stages, resampling, produce timestamped output blocks |
| Host/device audio callback | Consume prepared blocks, bounded event translation, four preallocated audio FX, gain/mute ramps, input capture copies |
| Offline render caller | Synchronous DSP in its own session; no live output queue |

Use one producer and one consumer for each SPSC queue. UI/control and callback are different producers and require different command paths; do not accidentally treat a shared command queue as SPSC. A control mutex is acceptable outside the callback. Atomic scalar parameter slots can coalesce latest values where event history is unnecessary.

### Audio queue

Preallocate a fixed block pool. Each block carries generation ID, output frame start, valid frame count, source position metadata, and channel samples. The consumer supports partial blocks and retains an offset across callbacks. Producer and consumer own separate indices with release/acquire publication.

The worker fills to a configured high-water mark, then yields outside realtime. A full queue never overwrites unread samples. The callback consumes available data; on underrun it ramps to silence, increments telemetry, and never waits for the worker. For file playback, resume the remaining valid content after re-priming; define and display the resulting delay. Host discontinuities instead invalidate the old generation.

The control thread must not reset indices while another thread is accessing them. Generation changes are requested, acknowledged by producer/consumer, and old storage is reclaimed only after quiescence. A retired-resource list is drained off callback. Reserve capacity for critical lifecycle acknowledgments; ordinary UI values coalesce and visualization data may be dropped.

### Buffer size and latency

Initial candidate queue lookahead is 50–200 ms, measured in frames at the output rate. It is not a promise: large transforms and concurrent plugin instances may require different budgets. Distinguish capacity, target fill, startup priming, fixed resampler delay, and actual callback latency.

Define host latency from the engine's scheduling contract plus any fixed FX processing delay, and verify it by measuring an observable test signal. Do not report FFT duration or instantaneous queue occupancy as a guessed latency. Creative delay/reverb times are effect behavior, distinct from fixed processing latency. Live input capture has a capture-then-play model initially; it is not a zero-latency live stretch effect.

### Automation semantics

Already synthesized audio cannot be changed by a newly received parameter event. The first plugin supports sample-offset gain/mute and audio FX control events in the realtime consumer, with smoothing where needed. Stretch and optional spectral changes take effect at a synthesis-hop boundary after queued material. Expose this distinction in parameter metadata and technical documentation. Split FX processing at incoming event offsets without allocating temporary event lists; define a finite event budget and coalescing policy for excessive automation.

Events use the host output timeline. Workers apply events against block output timestamps. Early versions can maintain latest-value mailboxes for hop-based controls; do not advertise sample-accurate spectral automation. FFT size, source, chain reorder, and channel layout are structural changes prepared off callback. Reconfiguration uses a generation transition and short fade; rate/channel negotiation occurs outside active rendering.

An optional later scheduled-automation mode can use known future events while pre-rendering. It must reconcile queue lookahead, host latency, and discontinuities before claiming timing accuracy. Offline bounce must implement the same documented event timing, independent of CPU speed or callback block size.

## 10. Native Audio Unit integration and Odin ABI

Odin currently documents [`vendor:darwin/AudioToolbox`](https://pkg.odin-lang.org/vendor/darwin/AudioToolbox/) with `AUAudioUnit`, buses, render blocks, and parameters. Its [vendor catalog](https://pkg.odin-lang.org/vendor/) also lists AppKit and AVFoundation. This establishes available bindings, not a tested complete AU authoring toolchain. CoreAudioKit view-controller coverage and Liquid Glass selectors must be checked against the pinned compiler.

### Adapter responsibilities

The Objective-C AU class owns bus negotiation, `AUParameterTree`, render resource allocation/deallocation, render-block lifetime, reset, state/presets, and host contexts. The `AUViewController` factory constructs the AU and attaches the shared Odin editor. The render block captures only stable processing pointers established before rendering; its body calls C ABI functions without ARC traffic, message sends, object creation, or block construction.

Start with a stereo effect component (`aufx`) for captured/file playback without MIDI. Verify generation of file-based audio in target hosts. If MIDI note control becomes a requirement, evaluate a separate music-effect (`aumf`) identity before release. Component type changes affect discovery and compatibility. Assign original manufacturer/subtype codes and persistent parameter addresses.

Define one input and one output bus initially; negotiate supported mono/stereo pairs and reject unsupported layouts/formats cleanly. Default to non-interleaved Float32 and adapt only formats actually supported. Respect maximum render frames, null output data conventions, input pull errors, zero-frame requests, reset, and resource reallocation. Do not dereference bus buffers beyond their valid frame count.

### Public C ABI, conceptual functions

| Operation | Call domain | Contract |
| --- | --- | --- |
| `sfft_create` / `sfft_destroy` | Lifecycle/control | Create isolated instance; destroy only after rendering and workers stop |
| `sfft_prepare` / `sfft_unprepare` | Lifecycle | Reserve resources for rate, channels, max frames; return status |
| `sfft_submit_command` | Control | Copy validated fixed-size command or return queue-full |
| `sfft_render` | Realtime | Borrow channel pointers and event array for this call; bounded work |
| `sfft_reset` | Documented host lifecycle | Invalidate timeline using prepared state; never perform file loading |
| `sfft_copy_telemetry` | Main/control | Copy a coherent bounded snapshot |
| `sfft_copy_state` / `sfft_restore_state` | Non-realtime | Serialize or validate a versioned snapshot |
| `sfft_render_offline` | Offline caller | Direct DSP with separate state and explicit end limit |
| `sfft_editor_create` / `sfft_editor_destroy` | Main | Attach/detach editor independently of engine lifetime |

Use opaque handles, fixed-width integers, pointer/count pairs, size/version fields, explicit status codes, and caller-provided output buffers. No language-specific collections cross the boundary. Make ownership of every returned buffer explicit. Verify C/Odin size, alignment, enum width, booleans, and symbol names with an interoperability harness.

Every foreign callback uses the C calling convention and an explicitly initialized Odin context when entering context-dependent code. Do not rely on context inherited from an Odin `main`, because the host starts the thread. Audit initialization/finalization of Odin static libraries, including multiple live instances and unload/reload. See [Odin foreign calling conventions and context](https://odin-lang.org/docs/overview/) and [binding to C](https://odin-lang.org/news/binding-to-c/).

Apple's [custom effects sample](https://developer.apple.com/documentation/avfaudio/creating-custom-audio-effects) and [AUAudioUnit documentation](https://developer.apple.com/documentation/audiotoolbox/auaudiounit) are the baseline for extension lifecycle. Reuse their architectural pattern while replacing the DSP backend with Odin.

## 11. Parameters, state, and presets

Create a single Odin parameter registry with permanent numeric addresses, stable string keys, names, units, range/default, mapping, stepping, automation policy, and change class. The AU tree and UI are derived from exported registry metadata. Use physical values internally; the UI can use normalized sliders. Append new IDs instead of reordering existing ones.

Proposed initial registry:

| Group | Controls | Update class |
| --- | --- | --- |
| Output | Gain dB, mute | Callback ramp |
| Stretch | Ratio, freeze | Hop-boundary |
| Analysis | FFT preset, window | Structural preparation |
| Source | Region start/end, loop, loop fade | Source-timeline transition |
| Filter | LP/HP mode, cutoff Hz, resonance, bypass | Callback events with smoothed transitions |
| Saturation | Drive dB, mix, bypass | Callback events with smoothing; oversampling fixed during prepare |
| Delay | Time ms, feedback, mix, bypass | Callback events with smoothing/read-head crossfade |
| Reverb | Size, decay seconds, damping, mix, bypass | Callback events with stable bounded transitions |
| Spectral, optional | Pitch semitones, shift Hz, spectral cutoff Hz, enable flags | Hop-boundary |
| Transport | Play/pause, seek, rewind | Commands, with host mapping only where useful |
| Preview | Dry/stretched selection, dry rate | Prepared path transition |

Module order and free-filter curves are structured state, not hundreds of independent host parameters. Capture length and export options are settings unless host automation serves a concrete use. Native gestures emit begin/change/end notifications without feedback loops when host automation updates a control.

Use a versioned state schema containing parameter values, all four FX settings and bypass flags, optional spectral stage order/settings, region, source reference, phase policy/seed, transport policy, and editor preferences. Presets save FX configuration, not delay/reverb sample histories; recalled sessions start those histories clean. Separate current transport position from a saved preset's intended start position. Store immutable snapshots for serialization; do not read worker-mutated structs concurrently.

The first on-disk state can be JSON; the native adapter converts state bytes to AU-compatible dictionary/data properties. Migrations must define behavior for missing fields and unknown stage IDs. Reject malformed sizes, duplicate stages where unsupported, out-of-range values, and excessive payloads before publication.

Store external source references with identity metadata and macOS bookmarks where applicable. A valid path does not guarantee permission in a plugin process. Provide relink behavior for missing assets. Captured material must be persisted or embedded with an explicit size limit; otherwise a restored DAW session could silently lose its sound. File access/bookmark handling belongs to the process actually decoding the source.

## 12. AppKit and Liquid Glass interface

The initial editor centers on a large sample waveform, with region handles, zoom, and audible playhead. A compact transport bar provides import, play/pause, rewind, loop, and freeze. Glass sliders expose stretch, FFT/window size, and output level. A single simple FX section shows **Filter, Reverb, Delay, and Saturation** in four compact cards, each with a bypass toggle and a small set of labeled controls. Visual card order may follow that requested list; actual audio order is fixed and documented as filter -> saturation -> delay -> reverb. Export and settings open in sheets. The standalone adds device controls; the plugin delegates devices to the host.

Proposed layout, subject to visual review during implementation:

```text
+-------------------------------------------------------------------+
| Import    Play/Pause    Rewind    Loop    Freeze         Preset      |
|                                                                   |
|                  SAMPLE WAVEFORM / REGION / PLAYHEAD               |
|                                                                   |
| Stretch [slider]        Window [slider]        Output [slider]      |
|                                                                   |
| Filter          Reverb           Delay            Saturation       |
| Cutoff          Size             Time             Drive            |
| Resonance       Decay            Feedback         Mix              |
| LP/HP           Damping          Mix              Bypass           |
| Bypass          Mix / Bypass     Bypass                             |
|                                                        Export      |
+-------------------------------------------------------------------+
```

The window slider selects discrete prepared FFT presets and displays the corresponding duration; it does not trigger a new allocation on every drag event. Advanced spectral module lists, spectrum inspectors, and free-filter envelope editing are deferred to an optional advanced view. They must not be required to use the main waveform/FX workflow.

Implement layout, user actions, and presentation state in Odin. Use AppKit bindings for standard controls and custom drawing. Keep native Objective-C subclasses only where runtime subclassing, extension entry points, or unavailable selectors make a small adapter simpler. Phase 1 determines the exact split; do not silently move the engine or application model into Swift/C++.

Use glass for floating transport, slider groups, and the FX control surfaces, with consistent grouping and restrained layering. Keep waveform and numeric editing areas visually stable. A glass container supplies the material behind native sliders; their tracks and thumbs still need clear contrast and usable hit areas. On macOS 26+, embed content through `NSGlassEffectView.contentView`, grouping nearby glass through the container view where appropriate. Older systems use a material fallback guarded by runtime availability. Follow [Apple's AppKit glass guidance](https://developer.apple.com/videos/play/wwdc2025/310/).

Poll bounded telemetry around 30 Hz. Cache waveform peak levels for zooming; do not scan audio or run full-size FFTs during drawing. Spectrum summaries are produced off main and may be dropped when UI falls behind. Opening/closing an editor must not stop audio or leak observers. Support host resize proposals, minimum size, backing scale changes, keyboard navigation, labels, and reduced motion/transparency.

## 13. Capture, export, and offline host bounce

### Input capture

First implement bounded capture-then-play. Reserve a capture pool off callback from duration, rate, and channel count. The callback copies input to that pool with a documented stop-at-capacity policy. Stop acknowledgment freezes the written range; a worker can then persist it and publish an immutable source. Never let decoding, waveform generation, or an export writer read a buffer that capture is still overwriting.

Standalone microphone input additionally requires device permission, input routing, and format preparation. Output recording uses a preallocated callback-to-writer queue. A full recording queue stops with an explicit incomplete-recording status rather than blocking audio.

### Application export

Export snapshots the source/configuration, including every FX value and bypass state, and constructs an independent offline session. It can render faster than realtime with no synthesis queue. Set sample rate, channels, output format, seed, duration/frame limit or loop count, and FX tail policy before starting. Process the same post-stretch FX chain as live playback. Render in chunks; keep memory bounded even for hours-long output.

Write to a temporary file, finalize headers, then atomically replace/rename on success. Cancellation cleans up or preserves an explicitly marked partial file. Choose a container supporting the requested file size; reject an oversized classic WAV request or select a supported large-file format. Dither only when quantizing to integer PCM, with a specified policy. Progress uses output frame counts, not source position when frozen or looping.

### DAW offline bounce

The AU detects offline rendering through host-provided lifecycle/mode information prepared outside the hot path. Direct processing is necessary: a realtime worker queue must not starve when the host renders faster than wall time. Source data and plans must be ready before the bounce; no dialog or asynchronous asset wait is allowed inside rendering.

Keep offline processing state isolated from an active live session. Reset seed and timeline through a documented render-start protocol; do not assume that reading the offline-mode flag proves a new bounce has started. Test sequential callback continuity, seeks, state restore, and repeated bounces. For deterministic mode, fixed source/configuration/seed/events must give equivalent output independent of callback segmentation.

## 14. Build, packaging, and dependencies

### Required inputs

| Dependency | Purpose | Policy |
| --- | --- | --- |
| Odin compiler plus bundled core/vendor packages | Engine and UI compilation | Pin exact commit/version after macOS spike |
| Xcode with macOS 26 SDK or newer | Native frameworks, Liquid Glass, extension build | Record exact version in build documentation |
| AppKit/Foundation | UI and platform services | System frameworks |
| AudioToolbox/AVFoundation/CoreAudioKit | Audio formats, device graph, AU lifecycle/editor | System frameworks; bridge missing bindings narrowly |
| Accelerate | FFT/vector routines | System framework through local binding |
| Selected resampler | Output rate adaptation | Resolve in Phase 1; pin source/license if external |
| Reference checkout | Study and comparison | Pin commit; excluded from shipped binary unless deliberately ported |

No JUCE, FFTW, UIKit, Metal renderer, VST SDK, or CLAP SDK is required for the baseline architecture. The upstream build uses JUCE and selectable FFT backends; this project replaces those integration layers. [Upstream build](https://github.com/essej/paulxstretch/blob/main/CMakeLists.txt)

Build Odin static archives per architecture and link them into native targets. Start with arm64. If Intel support is added, compile every native/Odin dependency for x86_64 and combine compatible artifacts into universal builds. Validate deployment targets, SDK search paths, exported symbols, library initialization, and optimizer behavior rather than relying on hypothetical command-line flags.

Produce `SamplerFFT.app` containing `Contents/PlugIns/SamplerFFTAU.appex`. Shared code may be linked statically into each target; never assume the containing app's engine memory is available to the extension. Keep development install/discovery scripts separate from building, so builds do not overwrite installed plugins unexpectedly. AUv2, if added, produces its own `.component` target and adapter.

Use per-target entitlements, local development signing, and explicit sandbox/file-access choices tested in the extension process. Distribution later adds release signing/notarization and an installer only if needed. No deployment or installation is authorized by this architecture-writing task.

### Reference license handling

The repository-level license includes GPLv3 with a section 7 exception; several legacy DSP files retain GPLv2 headers. Preserve attribution and record provenance for translated sections. Treat a direct source translation as a derivative port and resolve the applicable file-level license before distributing it; do not assume that changing languages removes obligations. An independent learning implementation should document its own algorithms and tests without representing itself as a legally verified clean-room project. Sources: [LICENSE](https://github.com/essej/paulxstretch/blob/main/LICENSE), [legacy Stretch.h header](https://github.com/essej/paulxstretch/blob/main/Source/PS_Source/Stretch.h).

## 15. Implementation stages and completion criteria

All stages below are future work. None should begin automatically as part of writing this document.

### Phase 0 — Freeze reference and project contracts

1. Fetch reference source, pin the commit, and inventory required behaviors, parameter names, licenses, and formulas.
2. Confirm the intended DAWs and AUv3 support; record whether AUv2 is required.
3. Record macOS minimum, arm64/Intel scope, compiler/SDK versions, and derivative-port licensing choice.
4. Write a parameter catalog and frame/timeline conventions before assigning public identifiers.

Completion: reproducible reference notes and a compatibility target. No claim of byte-for-byte or preset compatibility with PaulXStretch.

### Phase 1 — Prove Apple/Odin interoperability

1. Build a tiny Odin static library and invoke it from a native test harness on macOS.
2. Verify C ABI layouts, initialization, contexts on host-created threads, instance isolation, and teardown.
3. Open an AppKit view controlled from Odin; check native object ownership and runtime subclass hooks.
4. Display a guarded glass control and an older-OS fallback if older systems remain in scope.
5. Exercise vDSP forward/inverse transforms and measure packing/scaling.
6. Select the rate-conversion implementation using an offline/streaming spike.
7. Create a minimal AUv3 packaging/lifecycle spike and confirm discovery in at least one intended DAW. The temporary audio behavior can be passthrough; this is integration validation, not the final engine.

Completion: documented build recipe, a working native/FFI seam, and evidence that the chosen format/UI can load. Resolve missing bindings now.

### Phase 2 — Offline stretch kernel

1. Implement audio types, source loading, FFT wrapper, explicit PRNG state, and one mono stretch voice.
2. Add overlap synthesis, normalization checks, bounded source progression, region boundaries, and finite-output handling.
3. Add stereo channel policy and a deterministic seed.
4. Build `cmd/render` with input/output, ratio, FFT preset, seed, and maximum output duration.
5. Compare generated signals and representative recordings against the pinned reference, recording expected differences.

Completion: a short file becomes a longer playable file with bounded memory, expected duration accounting, and repeatable output. No UI/plugin dependency is required.

### Phase 3 — Playback engine and transport

1. Implement fixed audio pools, SPSC queues, block metadata, and the synthesis worker.
2. Add partial-block consumption, underrun policy, generation handshakes, and safe asset retirement.
3. Add play/pause, seek/rewind, regions, looping, freeze, dry preview, and rate conversion.
4. Profile representative FFT sizes with varying callback frame counts and multiple instances.

Completion: long-running playback works without callback locks, allocations, file access, or stale audio after transitions. Measured limits are documented.

### Phase 4 — Standalone macOS editor

1. Add app entry, audio graph/device lifecycle, and shared engine controller.
2. Implement waveform peaks, selection, primary parameter controls, playhead telemetry, and missing-file/error states.
3. Add AppKit Liquid Glass to the transport/slider surfaces and lay out the four compact FX cards, binding controls as the kernels become available in Phase 5.
4. Add project save/load and a cancellable export sheet backed by independent render sessions.
5. Verify resize, display scale, accessibility settings, and repeated open/close behavior.

Completion: import, manipulate, audition, save, reload, and export from the standalone app.

### Phase 5 — Simple FX rack

1. Implement the sample-domain LP/HP filter and smoothed cutoff/resonance controls.
2. Add saturation with fixed prepared oversampling and aligned dry/wet paths.
3. Add reserved stereo delay lines, bounded feedback, and delay-time transitions.
4. Add a small stereo algorithmic reverb with bounded decay and damping.
5. Integrate the fixed chain after output-rate conversion and queue consumption; use identical kernels for offline export.
6. Connect every FX card, parameter, bypass flag, and preset entry. Implement end tails, transport resets, and export tail limits.
7. Profile the whole callback and verify automation, stability, clipping behavior, and latency across bypass states.

Completion: the waveform-based standalone can stretch a sample, apply filter/reverb/delay/saturation, recall the settings, and export the same sound including the selected tail policy. This is the first complete requested product workflow.

### Phase 6 — Production AUv3 adapter

1. Replace spike behavior with the shared Odin engine and persistent parameter tree.
2. Implement format negotiation, lifecycle/reset, input pulls, rendering, state restore, preset support, and editor attachment.
3. Wire host event timestamps, gain ramps, hop-based controls, transport policy, and measured latency reporting.
4. Implement direct offline bounce without wall-time worker dependence.
5. Verify source access and relinking inside the extension process.
6. Validate discovery, audio, automation, UI, project recall, bounce, and teardown in intended DAWs.

Completion: a saved DAW project reopens with the correct asset/settings, plays reliably, and bounces correctly. Opening an editor is not necessary for audio.

### Phase 7 — Capture and extended parity

1. Add preallocated input capture and commit-to-source behavior.
2. Add standalone input/output recording and persistence of captured assets.
3. Add MIDI, more channels, extra windows, and optional binaural processing according to priority.
4. Add bounded disk caching for large sources and expand supported file formats.
5. Implement AUv2 only if compatibility evidence justifies the additional adapter.
6. If advanced spectral study is requested, add pitch/frequency shifting and spectral filtering, then the remaining reference stages, editable order, envelope UI, and onset-aware progression. This work is optional after the simple FX product is functional.

Completion: each newly enabled feature is covered by its own routing, lifetime, state, and host tests. Do not make unsupported parity claims.

### Phase 8 — Release preparation

1. Finish performance budgets, state migrations, provenance/attributions, and user-facing help.
2. Add reproducible release builds and universal binaries if required.
3. Complete host matrix and long-session/multi-instance stress testing.
4. Prepare signing/notarization and distribution artifacts when release work is requested.

Completion: the release's supported platforms, hosts, formats, performance limits, and known behavior are explicit.

## 16. Verification strategy

These are future checks appropriate to DSP and plugin behavior, not tests added by this document-only change.

| Layer | Meaningful checks |
| --- | --- |
| FFT | Small known transforms, inverse scaling, real-spectrum endpoints, multiple supported lengths |
| Stretch | Silence, sine, noise, impulse, short files, boundaries, duration, freeze, repeatable seed |
| Audio FX | Filter stability/smoothing; saturation aliasing and dry/wet latency; delay feedback/time transitions; reverb decay/damping; bypass/reset/tails; preset recall |
| Spectral | Bin placement, neutral stage, stage order, Nyquist edges, zero-input stability |
| Resample | Rate ratios, pitch preservation, continuity, alias rejection, delay |
| Transport | Pause vs freeze, seek during playback, short loops, EOF/tail, host discontinuities |
| Queues/lifetime | Wraparound, starvation, generation changes, repeated loads, shutdown under activity |
| Realtime | Allocation/lock instrumentation and callback timing at supported buffer sizes |
| Offline | Chunk-size invariance, repeatable bounce, bounded cancellation, long-file sizing |
| State | Round trips, migrations, malformed payloads, missing files, captures, multiple instances |
| AU/native | Discovery, bus negotiation, state-before-prepare, editor-before/after-AU, teardown/reload |
| UI | Host resize, scale, keyboard access, glass fallback, reduced transparency/motion |

Use fixed seeds for exact same-backend regression checks and numeric/statistical tolerances for cross-backend/reference comparisons. Randomized-phase audio should not be judged by a naive sample equality test against a different random sequence. Supplement measurements with listening on speech, sustained tones, percussion, stereo recordings, and silence.

Candidate benchmark rates: 44.1, 48, and 96 kHz; callback sizes: 32, 64, 128, 256, 512, and 1,024 frames, plus irregular segmentation in a harness. Report median and worst observed callback time, underruns, worker throughput, memory, and multi-instance cost on named hardware. A passing benchmark on one machine does not establish support for every FFT preset.

Use available Audio Unit validation tools where they exercise the chosen format, and verify actual host loading; do not treat a single `auval` command as complete AUv3 validation. Keep manual host evidence alongside automated numeric tests.

## 17. Open decisions and principal risks

| Item | Current proposal | Evidence needed before committing |
| --- | --- | --- |
| User's DAWs | AUv3 first | Actual DAW names and discovery/editor/bounce results |
| Minimum macOS | 26 for guaranteed glass; optional fallback to 14 | Pinned bindings and deployment tests |
| Odin/AppKit boundary | Odin UI logic, small ObjC lifecycle hooks | Subclassing, ownership, blocks, static-library runtime spike |
| Resampler | Native or small dedicated implementation | Quality, reserved-memory behavior, delay, licensing |
| Automation/lookahead | Callback gain; delayed hop-based spectral changes | Audible timing tests and host event traces |
| Large FFT performance | Enable only measured presets | Worst-case worker/queue behavior with multiple instances |
| Asset permissions | Bookmarks/relink in decoding process | Real extension-process file access and saved project recall |
| Reference parity | Incremental behavior comparison | Pinned code and executable/listening comparisons |
| Licensing of translated files | Preserve provenance; resolve file headers | Exact code chosen for translation and distribution intent |
| Intel support | Deferred | Complete x86_64 dependency/build/host test coverage |

The implementation order should make these uncertainties visible early. The immediate next authorized deliverable is this architecture document; implementation remains paused until requested.
