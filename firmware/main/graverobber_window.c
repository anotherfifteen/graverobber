#include "graverobber_window.h"
#include <math.h>

void gr_window_reset(gr_window_t *w)
{
    w->sum_mw = 0;
    w->peak_dbm = -128;
    w->count = 0;
}

void gr_window_add(gr_window_t *w, int dbm)
{
    w->sum_mw += pow(10.0, dbm / 10.0);
    if (dbm > w->peak_dbm) {
        w->peak_dbm = dbm;
    }
    w->count++;
}

gr_result_t gr_window_result(const gr_window_t *w)
{
    gr_result_t r = { .mean_dbm = 0, .peak_dbm = w->peak_dbm, .count = w->count };
    if (w->count > 0) {
        r.mean_dbm = (float)(10.0 * log10(w->sum_mw / w->count));
    }
    return r;
}
