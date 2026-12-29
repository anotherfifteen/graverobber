/* Runs on a computer:
 * cc -Wall -Werror -I../main test_window.c ../main/graverobber_window.c -lm -o test_window && ./test_window */
#include "graverobber_window.h"
#include <assert.h>
#include <math.h>
#include <stdio.h>

int main(void)
{
    gr_window_t w;
    gr_window_reset(&w);
    assert(gr_window_result(&w).count == 0);

    for (int i = 0; i < 50; i++) gr_window_add(&w, -60);
    gr_result_t r = gr_window_result(&w);
    assert(r.count == 50 && r.peak_dbm == -60 && fabsf(r.mean_dbm + 60) < 0.01f);

    /* -40 and -60 dBm average to -42.97 dBm in power, not -50. */
    gr_window_reset(&w);
    gr_window_add(&w, -40);
    gr_window_add(&w, -60);
    r = gr_window_result(&w);
    assert(r.peak_dbm == -40 && fabsf(r.mean_dbm + 42.967f) < 0.01f);

    puts("window tests passed");
    return 0;
}
