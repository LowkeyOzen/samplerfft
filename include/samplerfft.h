#ifndef SAMPLERFFT_H
#define SAMPLERFFT_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define SFFT_ABI_VERSION 1u

typedef struct sfft_engine sfft_engine_t;

typedef enum sfft_status {
    SFFT_OK = 0,
    SFFT_ERR_INVALID_ARG = 1,
    SFFT_ERR_NOT_PREPARED = 2,
    SFFT_ERR_IO = 3,
    SFFT_ERR_FORMAT = 4,
    SFFT_ERR_BUFFER_TOO_SMALL = 5,
    SFFT_ERR_STATE = 6
} sfft_status_t;

typedef enum sfft_transport_cmd {
    SFFT_CMD_PLAY = 1,
    SFFT_CMD_PAUSE = 2,
    SFFT_CMD_REWIND = 3,
    SFFT_CMD_SEEK_NORM = 4
} sfft_transport_cmd_t;

typedef struct sfft_param_info {
    uint64_t id;
    float min_value;
    float max_value;
    float default_value;
    int32_t mapping;
    int32_t update_class;
    char key[48];
    char name[48];
    char unit[16];
} sfft_param_info_t;

typedef struct sfft_param_event {
    int32_t sample_offset;
    uint64_t param_id;
    float value;
} sfft_param_event_t;

typedef struct sfft_telemetry {
    int64_t source_frame;
    int64_t source_total_frames;
    double source_sample_rate;
    int32_t transport_state;
    uint64_t underrun_count;
    float peak_left;
    float peak_right;
    uint8_t has_source;
    uint8_t freeze;
    uint8_t loop_enabled;
    uint8_t _pad;
} sfft_telemetry_t;

uint32_t sfft_abi_version(void);

sfft_engine_t *sfft_create(uint64_t seed);
void sfft_destroy(sfft_engine_t *engine);

sfft_status_t sfft_prepare(sfft_engine_t *engine, double sample_rate, int32_t channel_count, int32_t max_frames);
void sfft_unprepare(sfft_engine_t *engine);
void sfft_reset(sfft_engine_t *engine);

int32_t sfft_fixed_latency_samples(const sfft_engine_t *engine);
double sfft_tail_time_seconds(const sfft_engine_t *engine);

int32_t sfft_param_count(void);
sfft_status_t sfft_get_param_info(int32_t index, sfft_param_info_t *out_info);
sfft_status_t sfft_set_param(sfft_engine_t *engine, uint64_t param_id, float value);
float sfft_get_param(const sfft_engine_t *engine, uint64_t param_id);

sfft_status_t sfft_transport_command(sfft_engine_t *engine, sfft_transport_cmd_t cmd, double arg);
/* SEEK_NORM is normalized across the complete source and clamped to its selected region. */

sfft_status_t sfft_load_wav_file(sfft_engine_t *engine, const char *path_utf8);
sfft_status_t sfft_load_pcm_planar(
    sfft_engine_t *engine,
    const float *const *channels,
    int32_t channel_count,
    int64_t frame_count,
    double sample_rate,
    const char *label_utf8
);

void sfft_render(
    sfft_engine_t *engine,
    const float *const *in_channels,
    int32_t in_channel_count,
    float *const *out_channels,
    int32_t out_channel_count,
    int32_t frame_count,
    const sfft_param_event_t *events,
    int32_t event_count,
    bool is_offline
);
/* Render requires a quiescent prepare/unprepare lifecycle, matching prepared output
 * channels and at most max_frames frames. Invalid prepared layouts are silenced.
 * All non-null output buffers must hold frame_count samples. Event values persist.
 * FFT/window configuration changes during an offline bounce remain unsupported. */

sfft_status_t sfft_copy_telemetry(const sfft_engine_t *engine, sfft_telemetry_t *out_telemetry);
sfft_status_t sfft_copy_waveform_peaks(
    const sfft_engine_t *engine,
    float *out_min,
    float *out_max,
    int32_t bucket_count,
    int32_t *out_actual_buckets
);

sfft_status_t sfft_copy_state_json(const sfft_engine_t *engine, char *out_buf, size_t buf_capacity, size_t *out_len);
sfft_status_t sfft_restore_state_json(sfft_engine_t *engine, const char *json_buf, size_t json_len);

sfft_status_t sfft_export_wav(
    sfft_engine_t *engine,
    const char *out_path_utf8,
    double duration_seconds,
    double out_sample_rate,
    bool include_tail
);

#ifdef __cplusplus
}
#endif

#endif /* SAMPLERFFT_H */
