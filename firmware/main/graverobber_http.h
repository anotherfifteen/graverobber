#pragma once
#include "esp_err.h"

/* GET /      live page for a browser
 * GET /rssi  latest reading as JSON
 * POST /fox  body is the network name (SSID) to measure */
esp_err_t gr_http_start(void);
