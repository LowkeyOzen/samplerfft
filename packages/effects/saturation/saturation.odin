package fx_saturation

import "core:math"
import "sfft:audio_types"

FIXED_LATENCY_SAMPLES :: 1

Sat_Channel :: struct {
	prev_in:  f32,
	aa_z1:    f32,
	aa_z2:    f32,
	dry_z1:   f32,
}

Saturation_State :: struct {
	sample_rate:   f32,
	channel_count: int,
	target_drive:  f32,
	current_drive: f32,
	target_mix:    f32,
	current_mix:   f32,
	target_active: f32,
	current_active: f32,
	smooth_coeff:  f32,
	channels:      [audio_types.MAX_CHANNELS]Sat_Channel,
}

saturation_prepare :: proc "contextless" (s: ^Saturation_State, sample_rate: f64, channels: int) {
	sr := f32(sample_rate > 0 ? sample_rate : 44100.0)
	s.sample_rate = sr
	s.channel_count = clamp(channels, 1, audio_types.MAX_CHANNELS)
	s.target_drive = 1.0
	s.current_drive = 1.0
	s.target_mix = 1.0
	s.current_mix = 1.0
	s.target_active = 0.0
	s.current_active = 0.0
	s.smooth_coeff = 1.0 - math.exp(-1.0 / (0.005 * sr))
	saturation_reset(s)
}

saturation_reset :: proc "contextless" (s: ^Saturation_State) {
	for ch := 0; ch < audio_types.MAX_CHANNELS; ch += 1 {
		s.channels[ch] = {}
	}
}

saturation_set_params :: proc "contextless" (s: ^Saturation_State, bypass: bool, drive_db, mix: f32) {
	db := audio_types.clamp_f32(drive_db, 0.0, 36.0)
	s.target_drive = audio_types.db_to_linear(db)
	s.target_mix = audio_types.clamp_f32(mix, 0.0, 1.0)
	s.target_active = bypass ? 0.0 : 1.0
}

// 2x oversampled tanh saturation with 3-tap [0.25, 0.5, 0.25] AA filter (1-sample group delay)
// Dry path is delayed by 1 sample (dry_z1) so bypass and wet/dry mix are phase-aligned.
saturation_process :: proc "contextless" (s: ^Saturation_State, view: audio_types.Planar_View) {
	if s.sample_rate <= 0 || view.frame_count <= 0 {
		return
	}
	ch_n := min(s.channel_count, view.channel_count)
	alpha := s.smooth_coeff

	for i := 0; i < view.frame_count; i += 1 {
		s.current_drive += alpha * (s.target_drive - s.current_drive)
		s.current_mix += alpha * (s.target_mix - s.current_mix)
		s.current_active += alpha * (s.target_active - s.current_active)

		drive := s.current_drive
		norm := 1.0 / math.tanh(drive)
		wet_amt := s.current_mix * s.current_active

		for ch := 0; ch < ch_n; ch += 1 {
			x := view.channels[ch][i]
			c := &s.channels[ch]

			// Upsample 2x (linear interpolation between prev_in and x)
			mid := 0.5 * (c.prev_in + x)
			c.prev_in = x

			y_mid := math.tanh(mid*drive) * norm
			y_cur := math.tanh(x*drive) * norm

			// 3-tap half-band AA filter at 2x rate, decimated by 2 -> exact 1-sample delay at 1x rate
			// Output = 0.25 * y[n-2] + 0.5 * y[n-1] + 0.25 * y[n]
			// Decimate at the midpoint phase. In the linear limit the combined
			// response is [1/8, 3/4, 1/8], centered on the delayed dry sample.
			wet := 0.25*c.aa_z2 + 0.5*c.aa_z1 + 0.25*y_mid
			c.aa_z2 = y_mid
			c.aa_z1 = y_cur

			dry := c.dry_z1
			c.dry_z1 = x

			out := dry*(1.0-wet_amt) + wet*wet_amt
			view.channels[ch][i] = audio_types.sanitize_f32(out)
		}
	}
}
