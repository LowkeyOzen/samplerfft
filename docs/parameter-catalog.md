# SamplerFFT Parameter Catalog

All parameter IDs are permanent `uint64_t` AU parameter addresses. Never reorder or reuse an existing ID; append new IDs only.

| ID | Key | Name | Unit | Min | Max | Default | Mapping | Update Class |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 0 | `output_gain_db` | Output Gain | dB | -60.0 | 12.0 | 0.0 | Linear | Callback Ramp |
| 1 | `output_mute` | Mute | bool | 0.0 | 1.0 | 0.0 | Boolean | Callback Ramp |
| 2 | `stretch_ratio` | Stretch | x | 1.0 | 1024.0 | 8.0 | Logarithmic | Hop Boundary |
| 3 | `freeze` | Freeze | bool | 0.0 | 1.0 | 0.0 | Boolean | Hop Boundary |
| 4 | `fft_preset` | Window Size | preset | 0.0 | 6.0 | 2.0 | Indexed | Structural |
| 5 | `window_type` | Window Shape | preset | 0.0 | 2.0 | 0.0 | Indexed | Structural |
| 6 | `stereo_phase_linked` | Link Stereo Phase | bool | 0.0 | 1.0 | 0.0 | Boolean | Hop Boundary |
| 7 | `region_start` | Region Start | norm | 0.0 | 1.0 | 0.0 | Linear | Source Transition |
| 8 | `region_end` | Region End | norm | 0.0 | 1.0 | 1.0 | Linear | Source Transition |
| 9 | `loop_enabled` | Loop | bool | 0.0 | 1.0 | 1.0 | Boolean | Source Transition |
| 10 | `loop_crossfade_ms` | Loop Crossfade | ms | 0.0 | 2000.0 | 50.0 | Linear | Source Transition |
| 11 | `dry_preview` | Dry Preview | bool | 0.0 | 1.0 | 0.0 | Boolean | Source Transition |
| 12 | `fx_bypass_all` | Bypass FX | bool | 0.0 | 1.0 | 0.0 | Boolean | Callback Smoothed |
| 20 | `filter_bypass` | Filter Bypass | bool | 0.0 | 1.0 | 1.0 | Boolean | Callback Smoothed |
| 21 | `filter_mode` | Filter Mode | mode | 0.0 | 1.0 | 0.0 | Indexed (0=LP, 1=HP) | Callback Smoothed |
| 22 | `filter_cutoff_hz` | Filter Cutoff | Hz | 20.0 | 20000.0 | 12000.0 | Logarithmic | Callback Smoothed |
| 23 | `filter_resonance` | Filter Resonance | Q | 0.5 | 10.0 | 0.707 | Linear | Callback Smoothed |
| 30 | `sat_bypass` | Saturation Bypass | bool | 0.0 | 1.0 | 1.0 | Boolean | Callback Smoothed |
| 31 | `sat_drive_db` | Drive | dB | 0.0 | 36.0 | 0.0 | Linear | Callback Smoothed |
| 32 | `sat_mix` | Saturation Mix | % | 0.0 | 1.0 | 1.0 | Linear | Callback Smoothed |
| 40 | `delay_bypass` | Delay Bypass | bool | 0.0 | 1.0 | 1.0 | Boolean | Callback Smoothed |
| 41 | `delay_time_ms` | Delay Time | ms | 1.0 | 4000.0 | 350.0 | Logarithmic | Callback Smoothed |
| 42 | `delay_feedback` | Feedback | % | 0.0 | 0.95 | 0.25 | Linear | Callback Smoothed |
| 43 | `delay_mix` | Delay Mix | % | 0.0 | 1.0 | 0.20 | Linear | Callback Smoothed |
| 50 | `reverb_bypass` | Reverb Bypass | bool | 0.0 | 1.0 | 1.0 | Boolean | Callback Smoothed |
| 51 | `reverb_size` | Size | % | 0.0 | 1.0 | 0.5 | Linear | Callback Smoothed |
| 52 | `reverb_decay_s` | Decay | s | 0.2 | 20.0 | 3.0 | Logarithmic | Callback Smoothed |
| 53 | `reverb_damping` | Damping | % | 0.0 | 1.0 | 0.4 | Linear | Callback Smoothed |
| 54 | `reverb_mix` | Reverb Mix | % | 0.0 | 1.0 | 0.25 | Linear | Callback Smoothed |

## FFT Presets (`fft_preset`)

| Index | FFT Size (`N`) | Hop Size (`H = N/2`) | Duration @ 44.1 kHz |
| --- | --- | --- | --- |
| 0 | 2048 | 1024 | 46.4 ms |
| 1 | 4096 | 2048 | 92.9 ms |
| 2 | 8192 | 4096 | 185.8 ms |
| 3 | 16384 | 8192 | 371.5 ms |
| 4 | 32768 | 16384 | 743.0 ms |
| 5 | 65536 | 32768 | 1486.1 ms |
| 6 | 131072 | 65536 | 2972.2 ms |
