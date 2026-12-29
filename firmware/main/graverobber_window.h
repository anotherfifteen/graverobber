#pragma once
#include <stdint.h>

/* Collects signal strengths over one time window.
 * Averages power in milliwatts, not dBm: averaging dBm directly reads low
 * when the level is fluctuating. */
typedef struct {
    double sum_mw;
    int peak_dbm;
    uint32_t count;
} gr_window_t;

typedef struct {
    float mean_dbm;     /* only valid when count > 0 */
    int peak_dbm;       /* only valid when count > 0 */
    uint32_t count;
} gr_result_t;

void gr_window_reset(gr_window_t *w);
void gr_window_add(gr_window_t *w, int dbm);
gr_result_t gr_window_result(const gr_window_t *w);
