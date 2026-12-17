package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "sfft:audio_types"
import "sfft:engine"
import "sfft:parameters"
import "sfft:source"

print_usage :: proc() {
	fmt.println("SamplerFFT Offline Renderer")
	fmt.println("Usage: samplerfft-render --in <input.wav> --out <output.wav> [options]")
	fmt.println("Options:")
	fmt.println("  --stretch <ratio>       Stretch ratio (1..1024, default 8)")
	fmt.println("  --fft <size>            FFT size (2048..131072, default 8192)")
	fmt.println("  --seed <u64>            PRNG seed (default 1337)")
	fmt.println("  --duration <sec>        Output duration in seconds (default 10)")
	fmt.println("  --freeze                Enable freeze")
	fmt.println("  --filter-cutoff <hz>    Enable LP filter at cutoff Hz")
	fmt.println("  --sat-drive <db>        Enable saturation with drive dB")
	fmt.println("  --delay-ms <ms>         Enable delay at time ms")
	fmt.println("  --reverb-mix <0..1>     Enable reverb at wet mix")
	fmt.println("  --no-tail               Do not append FX tail")
}

main :: proc() {
	args := os.args
	if len(args) < 2 {
		print_usage()
		os.exit(1)
	}

	in_path := ""
	out_path := ""
	params := parameters.param_defaults()
	seed: u64 = 1337
	duration := 10.0
	include_tail := true

	for i := 1; i < len(args); i += 1 {
		a := args[i]
		if a == "--help" || a == "-h" {
			print_usage()
			return
		} else if a == "--freeze" {
			parameters.param_set(&params, .Freeze, 1.0)
		} else if a == "--no-tail" {
			include_tail = false
		} else if i+1 < len(args) {
			val := args[i+1]
			i += 1
			switch a {
			case "--in":
				in_path = val
			case "--out":
				out_path = val
			case "--stretch":
				if f, ok := strconv.parse_f64(val); ok {
					parameters.param_set(&params, .Stretch_Ratio, f32(f))
				}
			case "--fft":
				if n, ok := strconv.parse_int(val); ok {
					presets := audio_types.FFT_PRESETS
					for idx := 0; idx < audio_types.FFT_PRESET_COUNT; idx += 1 {
						if presets[idx] == n {
							parameters.param_set(&params, .FFT_Preset, f32(idx))
							break
						}
					}
				}
			case "--seed":
				if u, ok := strconv.parse_u64(val); ok {
					seed = u
				}
			case "--duration":
				if f, ok := strconv.parse_f64(val); ok && f > 0 {
					duration = f
				}
			case "--filter-cutoff":
				if f, ok := strconv.parse_f64(val); ok {
					parameters.param_set(&params, .Filter_Bypass, 0.0)
					parameters.param_set(&params, .Filter_Cutoff_Hz, f32(f))
				}
			case "--sat-drive":
				if f, ok := strconv.parse_f64(val); ok {
					parameters.param_set(&params, .Sat_Bypass, 0.0)
					parameters.param_set(&params, .Sat_Drive_DB, f32(f))
				}
			case "--delay-ms":
				if f, ok := strconv.parse_f64(val); ok {
					parameters.param_set(&params, .Delay_Bypass, 0.0)
					parameters.param_set(&params, .Delay_Time_MS, f32(f))
				}
			case "--reverb-mix":
				if f, ok := strconv.parse_f64(val); ok {
					parameters.param_set(&params, .Reverb_Bypass, 0.0)
					parameters.param_set(&params, .Reverb_Mix, f32(f))
				}
			}
		}
	}

	if len(in_path) == 0 || len(out_path) == 0 {
		fmt.eprintln("Error: --in and --out are required.")
		os.exit(1)
	}

	asset, err := source.load_wav_file(in_path)
	if err != .None {
		fmt.eprintfln("Failed to load WAV '%s': %v", in_path, err)
		os.exit(1)
	}
	defer source.asset_destroy(&asset)

	if !engine.export_to_wav(&asset, params, seed, asset.sample_rate, duration, include_tail, out_path) {
		fmt.eprintfln("Failed to export WAV '%s'", out_path)
		os.exit(1)
	}

	fmt.printfln("Rendered %s -> %s (%.2fs, stretch=%.1fx)", in_path, out_path, duration, parameters.param_get(&params, .Stretch_Ratio))
}
