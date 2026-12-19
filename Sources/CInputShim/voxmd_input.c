#include "voxmd_input.h"

#include <errno.h>

#if defined(__linux__)

#include <linux/input.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

#define BITS_PER_LONG (sizeof(unsigned long) * 8)

int voxmd_evdev_has_key(int fd, int code) {
    if (code < 0 || code > KEY_MAX) {
        errno = EINVAL;
        return -1;
    }
    unsigned long bits[KEY_MAX / BITS_PER_LONG + 1];
    memset(bits, 0, sizeof(bits));
    if (ioctl(fd, EVIOCGBIT(EV_KEY, sizeof(bits)), bits) < 0) return -1;
    return (bits[code / BITS_PER_LONG] >> (code % BITS_PER_LONG)) & 1UL ? 1 : 0;
}

int voxmd_evdev_name(int fd, char *buffer, size_t length) {
    if (length == 0) {
        errno = EINVAL;
        return -1;
    }
    buffer[0] = '\0';
    int result = ioctl(fd, EVIOCGNAME(length), buffer);
    if (result < 0) return -1;
    buffer[length - 1] = '\0';
    return (int)strlen(buffer);
}

int voxmd_evdev_next_key_event(int fd, int *code, int *value) {
    struct input_event event;
    for (;;) {
        ssize_t count = read(fd, &event, sizeof(event));
        if (count == (ssize_t)sizeof(event)) {
            if (event.type != EV_KEY) continue;
            *code = event.code;
            *value = event.value;
            return 1;
        }
        if (count < 0) {
            if (errno == EINTR) continue;
            if (errno == EAGAIN || errno == EWOULDBLOCK) return 0;
            return -1;
        }
        // A short read or end of file: the device is gone.
        errno = ENODEV;
        return -1;
    }
}

#else

int voxmd_evdev_has_key(int fd, int code) {
    (void)fd; (void)code;
    errno = ENOSYS;
    return -1;
}

int voxmd_evdev_name(int fd, char *buffer, size_t length) {
    (void)fd; (void)buffer; (void)length;
    errno = ENOSYS;
    return -1;
}

int voxmd_evdev_next_key_event(int fd, int *code, int *value) {
    (void)fd; (void)code; (void)value;
    errno = ENOSYS;
    return -1;
}

#endif
