# Implementation review — 2026-12-17

Reviewed this workspace against `architecture.md`, including the waveform, Liquid Glass sliders, and filter/reverb/delay/saturation requirement. This is a source review with executable Linux checks, not a macOS visual inspection or DAW certification.

## Liquid Glass: present

`macos/Editor/SFFTEditorView.m` constructs native `NSGlassEffectView` cards for transport, primary sliders, and all four FX. It assigns child views through `contentView` and groups them in `NSGlassEffectContainerView`. The sliders are native `NSSlider` controls inside those glass surfaces. The background gradient is additional decoration.

This follows Apple's [glass content placement](https://developer.apple.com/documentation/appkit/nsglasseffectview/contentview) and [container model](https://developer.apple.com/documentation/appkit/nsglasseffectcontainerview/contentview). Each slider thumb does not have a separately implemented custom glass material. The macOS 26 deployment requirement makes an older-OS fallback unnecessary for the currently supported target.

Appearance in a DAW, contrast, reduced transparency/motion, and resize behavior still require a Mac. No screenshots or macOS SDK were available here.

## Architecture assessment

| Area | Finding |
| --- | --- |
| Product interface | Waveform, region, transport, stretch/window/output sliders, and four requested FX are present |
| Engine language | DSP, parameters, source processing, queue, state, and CLI are Odin |
| UI language | Entire editor/controller is Objective-C; the plan proposed Odin UI/model logic with smaller Objective-C hooks |
| Packaging | AUv3 extension and standalone targets are specified in XcodeGen; actual discovery remains a Mac check |
| Engine reuse | Standalone/AU and CLI share the Odin engine |
| FX routing | Filter -> saturation -> delay -> reverb matches the plan |
| Scheduling | Worker/SPSC playback and direct offline processing exist; structural offline automation is incomplete |
| FFT | Portable Odin FFT replaces the proposed Accelerate/vDSP backend; this is an implementation choice, not inherently a bug |
| Packages | Most planned boundaries exist; transport/export remain combined in `engine` |
| Export UI | WAV action exists, fixed to 15 seconds plus tail; settings/progress/cancellation are missing |
| Deferred features | Capture, waveform zoom, advanced spectral editing, and fuller host integration remain incomplete |

The main DSP/product boundaries are respected, but the implementation is not fully compliant with the plan. The original architecture remains the baseline rather than being rewritten to make alternate choices or missing features look verified.

## Corrections made

| Defect | Correction |
| --- | --- |
| Host events reverted next callback and offline bounce ignored updated values | Sanitized events persist in atomic slots, state/export use those values, and offline processing receives current FX/hop controls |
| Source load rebuilt offline DSP while the callback could use it | Complete prepared sessions move through atomic pending/retired mailboxes; destruction occurs off callback |
| Export borrowed source memory across replacement | Explicit retained ownership for worker, offline session, and export |
| State snapshot borrowed a path that could be freed | Clone path under control lock and release after serialization |
| Restore ignored seed/playing state | Restore values, seed, and transport together and prepare an independent bounce session |
| Offline reset continued from old position or needed worker progress | Reset compatible resources directly, without allocation |
| Paused sample continued FX or passed host input | Pause silences sample output and suspends its FX histories |
| Nonlooping playback never reached ended state | Final queue block marks EOF; consumer ends playback and Play can restart |
| Final hop could be discarded at EOF | Drain pending hop samples before tail processing |
| Waveform seek applied region normalization twice | Interpret seek across the complete source, clamp to the region, reset resampler history |
| FX reset cleared large delay storage in the callback | Constant-time history invalidation with validity counters |
| Bypassed filter/reverb resurrected stale history | Invalidate muted histories before re-enabling |
| Saturation used incompatible decimator tap phases | Correct midpoint-phase taps align the wet impulse center with one-sample dry delay |
| Delay retargeting jumped a read head during crossfade | Finish the existing crossfade before starting another |
| First silent tail block truncated future echoes | Wait a delay-network-aware silence interval, with the existing 30-second cap |
| Export retained the complete output plus encoded copy in RAM | Stream 512-frame chunks to a unique temporary file and patch RIFF lengths at completion |
| WAV length overflow / unsafe rename fallback | Reject oversized classic RIFF requests; failed replacement preserves the destination |
| Smaller waveform peak requests covered only the beginning | Aggregate peak buckets over the entire source |
| Non-finite rates/seek positions, unknown commands, oversized state lengths, invalid render layouts | Validate arguments and silence invalid prepared output layouts |
| AU assumed matching planar Float32 buses | Validate negotiated formats, layouts, output capacity, and allocation failures |
| AU ignored buffers returned by input pull | Honor replacement pointers and silence flags; propagate real pull errors |
| AU inferred offline mode from unrelated action bits | Use explicit rendering-offline state |
| Event traversal was unbounded for non-parameter lists | Bound traversal as well as parameter-event count |
| Native loader silently truncated oversized/multichannel files | Reject explicitly and handle allocation/decode failures |
| Source state stored only a display filename | Store full path, reopen system-decoded formats natively, and persist a security-scoped bookmark |
| Import/export blocked AppKit | Serial background file work with main-thread presentation updates |
| Host region changes did not move waveform handles | Update waveform region from parameter observations |
| Glass labels assumed a dark material and sliders lacked explicit accessible labels | Use semantic AppKit label color and name sliders for accessibility |
| Standalone minimum size conflicted with required layout | Increase minimum content size and prepare matching standalone input/output formats |

Native changes were checked against Apple's [format validation API](https://developer.apple.com/documentation/audiotoolbox/auaudiounit/shouldchange%28to%3Afor%3A%29?language=objc) and [sandbox file-access model](https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox). They still need a Mac build and runtime checks, particularly bookmark access from an extension process.

## Remaining issues

1. **Structural offline automation — high priority.** FFT/window/dry-path changes require resources prepared off callback. An incompatible offline session currently produces silence until a replacement is available. This depends on worker scheduling and is unsuitable for deterministic fast bounce. Define a preparation-time restriction or implement fully prepared switching before supporting it. The C ABI documentation now calls out this limitation.
2. **Host transport — high priority.** The AU does not read host transport/musical-context blocks. The planned host-follow default, discontinuity handling, and DAW seek synchronization are missing. Test actual host start/stop/seek/bounce behavior.
3. **Rate conversion quality and latency.** Cubic interpolation has no downsampling antialias filter. Higher-rate sources can alias at a lower host rate. Measure its history/phase delay and source scheduling before treating the reported one saturation sample as a complete source-to-host latency contract.
4. **Transitions and automation.** Pause/underrun silence has no planned click-free fade. AU ramp durations are not implemented as actual ramps. Excess events are dropped rather than fully coalesced. Live gain smoothing differs from direct offline gain application. These are remaining audible/timing gaps.
5. **Export UX.** Add configurable duration/rate/tail options, progress, and cancellation. Streaming bounds memory, but RF64 and a user-facing size explanation are absent.
6. **State/relink UX.** Paths/bookmarks now persist, but missing-file relinking needs a visible flow. Verify bookmarks across target hosts and moved/stale files. The standalone still lacks full project save/open UI.
7. **Evidence still needed.** Measured callback budgets, spectral antialias tests, concurrency sanitizers, host compatibility matrix, native editor lifecycle stress, accessibility checks, and a Mac build were not available here. Source review and short tests do not establish those guarantees.
8. **Reproducibility.** Pin compiler, SDK, and reference revision; CI currently installs moving Odin versions.

## Verification

- `make test`: 6 DSP and 9 engine tests pass with Odin test memory tracking enabled.
- Added regressions cover persistent automation, offline mute/reset, paused isolation, retained asset lifetime, delayed tail echoes, live EOF, saturation impulse alignment, and stale reverb history.
- `make test-c-abi`: passes with `-Wall -Wextra -Werror`; extended checks cover persistence, invalid arguments/state length, whole-source reduced waveform peaks, and unprepared-output silence.
- `make smoke-render`: CLI build, generated audio render, Float32 WAV header/frame-count validation pass.
- Long export check: 120 seconds of stereo Float32 audio produced a 42,336,044-byte WAV with child peak RSS of 15,168 KiB on this Linux machine. A request exceeding classic RIFF capacity was rejected without changing an existing destination file. This supports bounded export storage; it is not a realtime performance measurement.

Additional static checks passed: Odin FFI/CLI type checking for `darwin_arm64`, shell script syntax, native plist/entitlement parsing, and Markdown fence checks. These do not compile or execute the Objective-C/AppKit code.

No Xcode/AppKit execution, `auval`, DAW run, deployment, installation, or publication was performed.
