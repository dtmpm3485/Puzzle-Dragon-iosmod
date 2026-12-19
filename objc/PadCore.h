#pragma once
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Verify the one-hit site exists exactly once in the given __text range.
int pad_core_verify(const uint8_t *base, size_t len, uint32_t share_b);

#ifdef __cplusplus
}
#endif
