#define MA_NO_DECODING
#define MA_NO_ENCODING
#define MA_NO_GENERATION
#define MA_NO_ENGINE
#define MA_NO_NODE_GRAPH
#define MA_NO_RESOURCE_MANAGER
#define MINIAUDIO_IMPLEMENTATION
#include "miniaudio.h"

#include "voxmd_capture.h"

#include <stdlib.h>
#include <string.h>
#include <strings.h>

struct vx_capture {
    ma_context context;
    ma_device device;
    int has_context;
    int has_device;
    float *samples;
    size_t capacity;
    // Written by the audio thread only; read by others only after the device has been uninitialised.
    size_t frames;
    int overflowed;
};

static void vx_data_callback(ma_device *device, void *output, const void *input, ma_uint32 frame_count) {
    (void)output;
    vx_capture *capture = (vx_capture *)device->pUserData;
    if (input == NULL) return;
    size_t room = capture->capacity - capture->frames;
    size_t take = frame_count < room ? frame_count : room;
    if (take < frame_count) capture->overflowed = 1;
    memcpy(capture->samples + capture->frames, input, take * sizeof(float));
    capture->frames += take;
}

static int vx_find_device(vx_capture *capture, const char *name, ma_device_id *id_out, int *found) {
    ma_device_info *infos = NULL;
    ma_uint32 count = 0;
    *found = 0;
    if (ma_context_get_devices(&capture->context, NULL, NULL, &infos, &count) != MA_SUCCESS) return 0;
    for (ma_uint32 i = 0; i < count; i++) {
        if (strcasecmp(infos[i].name, name) == 0) {
            *id_out = infos[i].id;
            *found = 1;
            break;
        }
    }
    return 1;
}

vx_capture *vx_capture_start(const char *device_name, uint32_t sample_rate, size_t max_frames, int *error) {
    int ignored;
    if (error == NULL) error = &ignored;
    *error = VX_OK;

    vx_capture *capture = calloc(1, sizeof(vx_capture));
    if (capture == NULL) { *error = VX_ERROR_OUT_OF_MEMORY; return NULL; }
    capture->samples = malloc(max_frames * sizeof(float));
    if (capture->samples == NULL) { *error = VX_ERROR_OUT_OF_MEMORY; free(capture); return NULL; }
    capture->capacity = max_frames;

    if (ma_context_init(NULL, 0, NULL, &capture->context) != MA_SUCCESS) {
        *error = VX_ERROR_OPEN_FAILED;
        vx_capture_destroy(capture);
        return NULL;
    }
    capture->has_context = 1;

    ma_device_config config = ma_device_config_init(ma_device_type_capture);
    config.capture.format = ma_format_f32;
    config.capture.channels = 1;
    config.sampleRate = sample_rate;
    config.dataCallback = vx_data_callback;
    config.pUserData = capture;

    ma_device_id selected;
    if (device_name != NULL && device_name[0] != '\0' && strcasecmp(device_name, "default") != 0) {
        int found = 0;
        vx_find_device(capture, device_name, &selected, &found);
        if (!found) {
            *error = VX_ERROR_NO_DEVICE;
            vx_capture_destroy(capture);
            return NULL;
        }
        config.capture.pDeviceID = &selected;
    }

    if (ma_device_init(&capture->context, &config, &capture->device) != MA_SUCCESS) {
        *error = VX_ERROR_OPEN_FAILED;
        vx_capture_destroy(capture);
        return NULL;
    }
    capture->has_device = 1;

    if (ma_device_start(&capture->device) != MA_SUCCESS) {
        *error = VX_ERROR_START_FAILED;
        vx_capture_destroy(capture);
        return NULL;
    }
    return capture;
}

void vx_capture_stop(vx_capture *capture) {
    if (capture == NULL || !capture->has_device) return;
    // Uninitialising stops the device and waits for a running callback, so the buffer is quiescent afterwards.
    ma_device_uninit(&capture->device);
    capture->has_device = 0;
}

size_t vx_capture_frame_count(const vx_capture *capture) { return capture->frames; }
const float *vx_capture_samples(const vx_capture *capture) { return capture->samples; }
int vx_capture_overflowed(const vx_capture *capture) { return capture->overflowed; }

void vx_capture_destroy(vx_capture *capture) {
    if (capture == NULL) return;
    vx_capture_stop(capture);
    if (capture->has_context) ma_context_uninit(&capture->context);
    free(capture->samples);
    free(capture);
}

int vx_capture_device_name(uint32_t index, char *name, size_t name_size) {
    ma_context context;
    if (ma_context_init(NULL, 0, NULL, &context) != MA_SUCCESS) return 0;
    ma_device_info *infos = NULL;
    ma_uint32 count = 0;
    int result = 0;
    if (ma_context_get_devices(&context, NULL, NULL, &infos, &count) == MA_SUCCESS && index < count) {
        strncpy(name, infos[index].name, name_size - 1);
        name[name_size - 1] = '\0';
        result = 1;
    }
    ma_context_uninit(&context);
    return result;
}
