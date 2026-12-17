#include "samplerfft.h"

#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int main(void) {
    assert(sfft_abi_version() == SFFT_ABI_VERSION);

    int32_t pcount = sfft_param_count();
    assert(pcount >= 29);

    sfft_param_info_t info;
    assert(sfft_get_param_info(0, &info) == SFFT_OK);
    assert(strcmp(info.key, "output_gain_db") == 0);

    sfft_engine_t *eng = sfft_create(12345);
    assert(eng != NULL);
    assert(sfft_fixed_latency_samples(eng) == 1);
    assert(sfft_tail_time_seconds(eng) >= 1.0);

    assert(sfft_prepare(eng, 48000.0, 2, 512) == SFFT_OK);
    assert(sfft_prepare(eng, NAN, 2, 512) == SFFT_ERR_INVALID_ARG);
    assert(sfft_transport_command(eng, (sfft_transport_cmd_t)999, 0) != SFFT_OK);
    assert(sfft_transport_command(eng, SFFT_CMD_SEEK_NORM, NAN) != SFFT_OK);

    // Load a 1-second 440 Hz stereo sine wave
    const int64_t frames = 48000;
    float *in_l = (float *)calloc((size_t)frames, sizeof(float));
    float *in_r = (float *)calloc((size_t)frames, sizeof(float));
    assert(in_l && in_r);
    for (int64_t i = 0; i < frames; i++) {
        float s = 0.4f * ((float)i / (float)frames) * sinf(2.0f * 3.14159265f * 440.0f * (float)i / 48000.0f);
        in_l[i] = s;
        in_r[i] = s;
    }
    const float *in_ptrs[2] = {in_l, in_r};
    assert(sfft_load_pcm_planar(eng, in_ptrs, 2, frames, 48000.0, "c_test_sine") == SFFT_OK);

    // Verify waveform peaks
    float pmin[128], pmax[128];
    int32_t actual_buckets = 0;
    assert(sfft_copy_waveform_peaks(eng, pmin, pmax, 128, &actual_buckets) == SFFT_OK);
    assert(actual_buckets == 128);
    assert(pmax[127] > 0.35f); // reduced-resolution peaks must include the end of the sample

    // Start playback and test offline render + sample-accurate events
    assert(sfft_transport_command(eng, SFFT_CMD_PLAY, 0.0) == SFFT_OK);

    float out_l[512] = {0};
    float out_r[512] = {0};
    float *out_ptrs[2] = {out_l, out_r};
    sfft_param_event_t ev = { .sample_offset = 128, .param_id = 0, .value = -6.0f };

    // Render multiple blocks offline
    for (int b = 0; b < 10; b++) {
        sfft_render(eng, NULL, 0, out_ptrs, 2, 512, b == 0 ? &ev : NULL, b == 0 ? 1 : 0, true);
    }
    assert(sfft_get_param(eng, 0) == -6.0f); // automation survives subsequent buffers

    for (int i = 0; i < 512; i++) {
        assert(isfinite(out_l[i]) && isfinite(out_r[i]));
    }

    // Telemetry check
    sfft_telemetry_t tel;
    assert(sfft_copy_telemetry(eng, &tel) == SFFT_OK);
    assert(tel.has_source == 1);
    assert(tel.source_total_frames == frames);

    // State JSON roundtrip
    char json_buf[8192];
    size_t json_len = 0;
    assert(sfft_copy_state_json(eng, json_buf, sizeof(json_buf), &json_len) == SFFT_OK);
    assert(json_len > 10 && json_len < sizeof(json_buf));
    assert(sfft_restore_state_json(eng, json_buf, json_len) == SFFT_OK);
    assert(sfft_restore_state_json(eng, json_buf, SIZE_MAX) == SFFT_ERR_STATE);

    // Export WAV
    const char *tmp_wav = "/tmp/sfft_c_abi_out.wav";
    assert(sfft_export_wav(eng, tmp_wav, 1.0, 48000.0, false) == SFFT_OK);
    remove(tmp_wav);

    free(in_l);
    free(in_r);
    sfft_unprepare(eng);
    for (int i = 0; i < 512; i++) out_l[i] = out_r[i] = 123.0f;
    sfft_render(eng, NULL, 0, out_ptrs, 2, 512, NULL, 0, false);
    for (int i = 0; i < 512; i++) assert(out_l[i] == 0 && out_r[i] == 0);
    sfft_destroy(eng);

    printf("C ABI interoperability test PASSED (ABI v%u, %d params)\n", sfft_abi_version(), pcount);
    return 0;
}
