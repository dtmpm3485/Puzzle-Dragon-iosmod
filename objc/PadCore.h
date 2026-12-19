#pragma once
#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Apply (enable=1) or restore (enable=0) the one-hit patch inside the
/// given __text range. Returns 1 when the requested state is active.
int pad_core_set_onehit(const uint8_t *base, size_t len, uint32_t share_b, int enable);
int pad_core_is_applied(void);

#ifdef __cplusplus
}
#endif
