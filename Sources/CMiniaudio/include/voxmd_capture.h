#ifndef VOXMD_CAPTURE_H
#define VOXMD_CAPTURE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Records from one capture device into a fixed buffer. The audio callback only copies samples into that
/// buffer (no allocation, no locks, no calls into Swift); the buffer is read after the device has stopped.
typedef struct vx_capture vx_capture;

enum {
    VX_OK = 0,
    VX_ERROR_NO_DEVICE = 1,       // no capture device matches the requested name
    VX_ERROR_OPEN_FAILED = 2,     // the device exists but could not be opened (often: microphone permission)
    VX_ERROR_START_FAILED = 3,
    VX_ERROR_OUT_OF_MEMORY = 4,
};

/// Opens `device_name` ("default" or NULL: the system default, otherwise a case-insensitive match on the
/// device name) as `sample_rate` Hz, mono, 32-bit float, and begins capturing at most `max_frames` frames.
/// Returns NULL on failure and stores a `VX_ERROR_*` code in `*error`.
vx_capture *vx_capture_start(const char *device_name, uint32_t sample_rate, size_t max_frames, int *error);

/// Stops capturing and blocks until the audio callback can no longer run.
void vx_capture_stop(vx_capture *capture);

/// Frames captured so far; only meaningful after `vx_capture_stop`.
size_t vx_capture_frame_count(const vx_capture *capture);

/// Captured samples; valid until `vx_capture_destroy`.
const float *vx_capture_samples(const vx_capture *capture);

/// Whether the buffer filled up and later audio was dropped.
int vx_capture_overflowed(const vx_capture *capture);

void vx_capture_destroy(vx_capture *capture);

/// Copies the name of the `index`-th capture device into `name`. Returns 1 on success and 0 once `index`
/// is past the last device (or the audio backend is unavailable).
int vx_capture_device_name(uint32_t index, char *name, size_t name_size);

#ifdef __cplusplus
}
#endif

#endif
