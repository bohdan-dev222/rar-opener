// Small C interface over the UnRAR library, so that Swift never touches its C++ types.
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
  RX_OK = 0,
  RX_NEED_PASSWORD,
  RX_WRONG_PASSWORD,
  RX_MISSING_VOLUME,  // detail = expected volume path
  RX_CORRUPT,
  RX_NOT_RAR,
  RX_CANNOT_READ,
  RX_CANNOT_WRITE,    // detail = path inside the archive
  RX_NO_MEMORY,
  RX_CANCELLED,
  RX_UNKNOWN,
} rx_status;

/// Called with the number of unpacked bytes so far and the expected total. Return false to cancel.
typedef bool (*rx_progress)(uint64_t done, uint64_t total, void *ctx);

/// Unpacks the whole archive into `dest`, an existing directory. `password` may be NULL.
/// Not reentrant: the UnRAR library keeps global state, so call it from one thread at a time.
rx_status rx_extract(const char *archive, const char *dest, const char *password,
                     rx_progress progress, void *ctx, char *detail, size_t detail_size);

#ifdef __cplusplus
}
#endif
