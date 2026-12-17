package parameters

import "core:math"
import "sfft:audio_types"

Param_ID :: enum u64 {
	Output_Gain_DB      = 0,
	Output_Mute         = 1,
	Stretch_Ratio       = 2,
	Freeze              = 3,
	FFT_Preset          = 4,
	Window_Type         = 5,
	Stereo_Phase_Linked = 6,
	Region_Start        = 7,
	Region_End          = 8,
	Loop_Enabled        = 9,
	Loop_Crossfade_MS   = 10,
	Dry_Preview         = 11,
	FX_Bypass_All       = 12,
	Filter_Bypass       = 20,
	Filter_Mode         = 21,
	Filter_Cutoff_Hz    = 22,
	Filter_Resonance    = 23,
	Sat_Bypass          = 30,
	Sat_Drive_DB        = 31,
	Sat_Mix             = 32,
	Delay_Bypass        = 40,
	Delay_Time_MS       = 41,
	Delay_Feedback      = 42,
	Delay_Mix           = 43,
	Reverb_Bypass       = 50,
	Reverb_Size         = 51,
	Reverb_Decay_S      = 52,
	Reverb_Damping      = 53,
	Reverb_Mix          = 54,
}

Mapping_Kind :: enum i32 {
	Linear      = 0,
	Logarithmic = 1,
	Boolean     = 2,
	Indexed     = 3,
}

Update_Class :: enum i32 {
	Callback_Ramp     = 0,
	Callback_Smoothed = 1,
	Hop_Boundary      = 2,
	Structural        = 3,
	Source_Transition = 4,
}

Param_Descriptor :: struct {
	id:           Param_ID,
	key:          string,
	name:         string,
	unit:         string,
	min_value:    f32,
	max_value:    f32,
	default_val:  f32,
	mapping:      Mapping_Kind,
	update_class: Update_Class,
}

PARAM_COUNT :: 29

PARAM_DESCRIPTORS :: [PARAM_COUNT]Param_Descriptor{
	{id = .Output_Gain_DB, key = "output_gain_db", name = "Output Gain", unit = "dB", min_value = -60.0, max_value = 12.0, default_val = 0.0, mapping = .Linear, update_class = .Callback_Ramp},
	{id = .Output_Mute, key = "output_mute", name = "Mute", unit = "", min_value = 0.0, max_value = 1.0, default_val = 0.0, mapping = .Boolean, update_class = .Callback_Ramp},
	{id = .Stretch_Ratio, key = "stretch_ratio", name = "Stretch", unit = "x", min_value = 1.0, max_value = 1024.0, default_val = 8.0, mapping = .Logarithmic, update_class = .Hop_Boundary},
	{id = .Freeze, key = "freeze", name = "Freeze", unit = "", min_value = 0.0, max_value = 1.0, default_val = 0.0, mapping = .Boolean, update_class = .Hop_Boundary},
	{id = .FFT_Preset, key = "fft_preset", name = "Window Size", unit = "", min_value = 0.0, max_value = 6.0, default_val = 2.0, mapping = .Indexed, update_class = .Structural},
	{id = .Window_Type, key = "window_type", name = "Window Shape", unit = "", min_value = 0.0, max_value = 2.0, default_val = 0.0, mapping = .Indexed, update_class = .Structural},
	{id = .Stereo_Phase_Linked, key = "stereo_phase_linked", name = "Link Phase", unit = "", min_value = 0.0, max_value = 1.0, default_val = 0.0, mapping = .Boolean, update_class = .Hop_Boundary},
	{id = .Region_Start, key = "region_start", name = "Region Start", unit = "", min_value = 0.0, max_value = 1.0, default_val = 0.0, mapping = .Linear, update_class = .Source_Transition},
	{id = .Region_End, key = "region_end", name = "Region End", unit = "", min_value = 0.0, max_value = 1.0, default_val = 1.0, mapping = .Linear, update_class = .Source_Transition},
	{id = .Loop_Enabled, key = "loop_enabled", name = "Loop", unit = "", min_value = 0.0, max_value = 1.0, default_val = 1.0, mapping = .Boolean, update_class = .Source_Transition},
	{id = .Loop_Crossfade_MS, key = "loop_crossfade_ms", name = "Loop Fade", unit = "ms", min_value = 0.0, max_value = 2000.0, default_val = 50.0, mapping = .Linear, update_class = .Source_Transition},
	{id = .Dry_Preview, key = "dry_preview", name = "Dry Preview", unit = "", min_value = 0.0, max_value = 1.0, default_val = 0.0, mapping = .Boolean, update_class = .Source_Transition},
	{id = .FX_Bypass_All, key = "fx_bypass_all", name = "Bypass FX", unit = "", min_value = 0.0, max_value = 1.0, default_val = 0.0, mapping = .Boolean, update_class = .Callback_Smoothed},
	{id = .Filter_Bypass, key = "filter_bypass", name = "Filter Bypass", unit = "", min_value = 0.0, max_value = 1.0, default_val = 1.0, mapping = .Boolean, update_class = .Callback_Smoothed},
	{id = .Filter_Mode, key = "filter_mode", name = "Filter Mode", unit = "", min_value = 0.0, max_value = 1.0, default_val = 0.0, mapping = .Indexed, update_class = .Callback_Smoothed},
	{id = .Filter_Cutoff_Hz, key = "filter_cutoff_hz", name = "Cutoff", unit = "Hz", min_value = 20.0, max_value = 20000.0, default_val = 12000.0, mapping = .Logarithmic, update_class = .Callback_Smoothed},
	{id = .Filter_Resonance, key = "filter_resonance", name = "Resonance", unit = "Q", min_value = 0.5, max_value = 10.0, default_val = 0.707, mapping = .Linear, update_class = .Callback_Smoothed},
	{id = .Sat_Bypass, key = "sat_bypass", name = "Sat Bypass", unit = "", min_value = 0.0, max_value = 1.0, default_val = 1.0, mapping = .Boolean, update_class = .Callback_Smoothed},
	{id = .Sat_Drive_DB, key = "sat_drive_db", name = "Drive", unit = "dB", min_value = 0.0, max_value = 36.0, default_val = 0.0, mapping = .Linear, update_class = .Callback_Smoothed},
	{id = .Sat_Mix, key = "sat_mix", name = "Sat Mix", unit = "%", min_value = 0.0, max_value = 1.0, default_val = 1.0, mapping = .Linear, update_class = .Callback_Smoothed},
	{id = .Delay_Bypass, key = "delay_bypass", name = "Delay Bypass", unit = "", min_value = 0.0, max_value = 1.0, default_val = 1.0, mapping = .Boolean, update_class = .Callback_Smoothed},
	{id = .Delay_Time_MS, key = "delay_time_ms", name = "Delay Time", unit = "ms", min_value = 1.0, max_value = 4000.0, default_val = 350.0, mapping = .Logarithmic, update_class = .Callback_Smoothed},
	{id = .Delay_Feedback, key = "delay_feedback", name = "Feedback", unit = "%", min_value = 0.0, max_value = 0.95, default_val = 0.25, mapping = .Linear, update_class = .Callback_Smoothed},
	{id = .Delay_Mix, key = "delay_mix", name = "Delay Mix", unit = "%", min_value = 0.0, max_value = 1.0, default_val = 0.20, mapping = .Linear, update_class = .Callback_Smoothed},
	{id = .Reverb_Bypass, key = "reverb_bypass", name = "Reverb Bypass", unit = "", min_value = 0.0, max_value = 1.0, default_val = 1.0, mapping = .Boolean, update_class = .Callback_Smoothed},
	{id = .Reverb_Size, key = "reverb_size", name = "Size", unit = "%", min_value = 0.0, max_value = 1.0, default_val = 0.5, mapping = .Linear, update_class = .Callback_Smoothed},
	{id = .Reverb_Decay_S, key = "reverb_decay_s", name = "Decay", unit = "s", min_value = 0.2, max_value = 20.0, default_val = 3.0, mapping = .Logarithmic, update_class = .Callback_Smoothed},
	{id = .Reverb_Damping, key = "reverb_damping", name = "Damping", unit = "%", min_value = 0.0, max_value = 1.0, default_val = 0.4, mapping = .Linear, update_class = .Callback_Smoothed},
	{id = .Reverb_Mix, key = "reverb_mix", name = "Reverb Mix", unit = "%", min_value = 0.0, max_value = 1.0, default_val = 0.25, mapping = .Linear, update_class = .Callback_Smoothed},
}

Param_Values :: struct {
	values: [PARAM_COUNT]f32,
}

Timed_Event :: struct {
	sample_offset: i32,
	id:            Param_ID,
	value:         f32,
}

param_index_for_id :: proc "contextless" (id: Param_ID) -> (int, bool) {
	switch id {
	case .Output_Gain_DB:      return 0, true
	case .Output_Mute:         return 1, true
	case .Stretch_Ratio:       return 2, true
	case .Freeze:              return 3, true
	case .FFT_Preset:          return 4, true
	case .Window_Type:         return 5, true
	case .Stereo_Phase_Linked: return 6, true
	case .Region_Start:        return 7, true
	case .Region_End:          return 8, true
	case .Loop_Enabled:        return 9, true
	case .Loop_Crossfade_MS:   return 10, true
	case .Dry_Preview:         return 11, true
	case .FX_Bypass_All:       return 12, true
	case .Filter_Bypass:       return 13, true
	case .Filter_Mode:         return 14, true
	case .Filter_Cutoff_Hz:    return 15, true
	case .Filter_Resonance:    return 16, true
	case .Sat_Bypass:          return 17, true
	case .Sat_Drive_DB:        return 18, true
	case .Sat_Mix:             return 19, true
	case .Delay_Bypass:        return 20, true
	case .Delay_Time_MS:       return 21, true
	case .Delay_Feedback:      return 22, true
	case .Delay_Mix:           return 23, true
	case .Reverb_Bypass:       return 24, true
	case .Reverb_Size:         return 25, true
	case .Reverb_Decay_S:      return 26, true
	case .Reverb_Damping:      return 27, true
	case .Reverb_Mix:          return 28, true
	}
	return -1, false
}

param_index_for_key :: proc "contextless" (key: string) -> (int, bool) {
	descs := PARAM_DESCRIPTORS
	for i := 0; i < PARAM_COUNT; i += 1 {
		if descs[i].key == key {
			return i, true
		}
	}
	return -1, false
}

param_defaults :: proc "contextless" () -> Param_Values {
	pv: Param_Values
	descs := PARAM_DESCRIPTORS
	for i := 0; i < PARAM_COUNT; i += 1 {
		pv.values[i] = descs[i].default_val
	}
	return pv
}

param_sanitize_slot :: proc "contextless" (slot: int, val: f32) -> f32 {
	descs := PARAM_DESCRIPTORS
	d := descs[slot]
	if !audio_types.is_finite_f32(val) {
		return d.default_val
	}
	v := audio_types.clamp_f32(val, d.min_value, d.max_value)
	switch d.mapping {
	case .Boolean:
		return v >= 0.5 ? 1.0 : 0.0
	case .Indexed:
		return math.round(v)
	case .Linear, .Logarithmic:
		return v
	}
	return v
}

param_get :: proc "contextless" (pv: ^Param_Values, id: Param_ID) -> f32 {
	idx, ok := param_index_for_id(id)
	if !ok {
		return 0.0
	}
	return pv.values[idx]
}

param_set :: proc "contextless" (pv: ^Param_Values, id: Param_ID, val: f32) -> bool {
	idx, ok := param_index_for_id(id)
	if !ok {
		return false
	}
	pv.values[idx] = param_sanitize_slot(idx, val)
	return true
}

param_normalize :: proc "contextless" (id: Param_ID, physical: f32) -> f32 {
	idx, ok := param_index_for_id(id)
	if !ok {
		return 0.0
	}
	descs := PARAM_DESCRIPTORS
	d := descs[idx]
	v := audio_types.clamp_f32(physical, d.min_value, d.max_value)
	switch d.mapping {
	case .Logarithmic:
		if d.min_value > 0 && d.max_value > d.min_value {
			return math.ln(v / d.min_value) / math.ln(d.max_value / d.min_value)
		}
		return 0.0
	case .Linear, .Boolean, .Indexed:
		span := d.max_value - d.min_value
		if span <= 0.0 {
			return 0.0
		}
		return (v - d.min_value) / span
	}
	return 0.0
}

param_denormalize :: proc "contextless" (id: Param_ID, norm: f32) -> f32 {
	idx, ok := param_index_for_id(id)
	if !ok {
		return 0.0
	}
	descs := PARAM_DESCRIPTORS
	d := descs[idx]
	n := audio_types.clamp_f32(norm, 0.0, 1.0)
	raw: f32
	switch d.mapping {
	case .Logarithmic:
		raw = d.min_value * math.pow(d.max_value / d.min_value, n)
	case .Linear, .Boolean, .Indexed:
		raw = d.min_value + n * (d.max_value - d.min_value)
	}
	return param_sanitize_slot(idx, raw)
}
