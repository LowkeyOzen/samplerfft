# SamplerFFT

An extreme time-stretching sampler and Audio Unit v3 (`aufx`) plugin inspired by [PaulXStretch](https://github.com/essej/paulxstretch), written in **Odin** with a native **macOS 26 AppKit Liquid Glass** (`NSGlassEffectView`) interface.

Develop and test the portable Odin DSP core, FX rack, C ABI, and offline CLI on Linux; build, validate (`auval`), and package `SamplerFFT.app` + `SamplerFFTAU.appex` for macOS 26 (`arm64`) via GitHub Actions.

## Features

- **Extreme Time-Stretching:** Windowed real FFT analysis + randomized phase synthesis + Princen-Bradley power-complementary overlap-add (`2048`–`131072` FFT presets, `1x`–`1024x` stretch, freeze, loop crossfade, stereo linked/independent phase).
- **Sample-Domain FX Rack (Filter → Saturation → Delay → Reverb):**
  - **Filter:** Cytomic TPT 2-pole SVF (LP/HP, smoothed cutoff & resonance, bypass).
  - **Saturation:** 2x oversampled soft-clipping `tanh` with aligned 1-sample dry/bypass delay.
  - **Delay:** Stereo fractional cubic delay (up to 4s) with dual-read crossfade on time changes.
  - **Reverb:** 4x4 Hadamard Feedback Delay Network with damping and bounded RT60 decay.
- **Zero-Allocation Realtime Audio Callback:** Lock-free SPSC block queue between background synthesis worker and `sfft_render`, plus direct synchronous offline bounce for DAWs.
- **Native macOS 26 UI:** `NSGlassEffectContainerView` + `NSGlassEffectView` floating transport, sliders, waveform region selector with live playhead, and 4 compact FX cards.

## Linux Development & Testing

```bash
# Run Odin DSP and engine unit tests
make test

# Build static C ABI library (libsamplerfft.a) and offline CLI (samplerfft-render)
make build-lib build-cli

# Compile and run C ABI interoperability test
make test-c-abi

# Run offline CLI smoke test
make smoke-render
```

### Offline CLI Usage

```bash
./build/linux-x86_64/samplerfft-render \
  --in input.wav \
  --out stretched.wav \
  --stretch 8 \
  --fft 8192 \
  --duration 15 \
  --reverb-mix 0.3
```

## macOS 26 Build & AUv3 Packaging (GitHub Actions CI)

The workflow in [`.github/workflows/ci.yml`](.github/workflows/ci.yml) runs on both `ubuntu-latest` (Odin DSP/engine/C ABI tests + CLI smoke test) and `macos-26` (`arm64` static lib, `xcodegen` + `xcodebuild`, `auval -v aufx sfft SFFT`, and `SamplerFFT-macos-arm64.zip` artifact upload / GitHub Release on `v*` tags).

To build locally on macOS 26+:

```bash
brew install odin xcodegen
./scripts/build-macos.sh
./scripts/validate-au.sh
```

Launch `SamplerFFT.app` once so macOS registers the embedded `Contents/PlugIns/SamplerFFTAU.appex` Audio Unit v3 extension with CoreAudio.

## License

MIT License — see [LICENSE](LICENSE).
