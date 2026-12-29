#pragma once
#include <stdbool.h>
#include <stdint.h>
#include "esp_err.h"

typedef struct {
    bool fox_set;           /* a network name has been chosen */
    bool locked;            /* the fox has been found */
    int channel;
    uint32_t seq;           /* goes up once per window that heard the fox */
    float mean_dbm;
    int peak_dbm;
    uint32_t frames;        /* frames averaged in that window */
    int64_t measured_us;    /* end of that window, since boot */
} gr_reading_t;

/* Longest network name, without the terminator. */
#define GR_SSID_MAX 32

esp_err_t gr_radio_start(void);

/* Chooses the access point to measure and remembers it across restarts. */
esp_err_t gr_radio_set_fox(const char *ssid);

gr_reading_t gr_radio_latest(void);
