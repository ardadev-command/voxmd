#ifndef VOXMD_INPUT_H
#define VOXMD_INPUT_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

// Thin wrappers over the evdev ioctls, which Swift cannot call because they are macros. All of them need an
// open /dev/input/event* descriptor. On platforms without evdev they fail with -1 (errno ENOSYS).

/// 1 if the device can report `code` as a key (EV_KEY), 0 if not, -1 on error.
int voxmd_evdev_has_key(int fd, int code);

/// Copies the device name into `buffer` (always NUL-terminated). Returns the name length, or -1 on error.
int voxmd_evdev_name(int fd, char *buffer, size_t length);

/// Reads the next key event. Returns 1 and fills `code` and `value` (0 release, 1 press, 2 auto-repeat),
/// 0 when nothing is waiting on a non-blocking descriptor, or -1 on error (errno ENODEV once unplugged).
/// Events that are not key events are skipped.
int voxmd_evdev_next_key_event(int fd, int *code, int *value);

#ifdef __cplusplus
}
#endif

#endif
