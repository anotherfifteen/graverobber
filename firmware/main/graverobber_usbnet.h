#pragma once
#include "esp_err.h"

/* Makes the board a USB Ethernet adapter at 192.168.77.1 that gives the
 * phone an address but no internet route, so 5G data keeps working. */
esp_err_t gr_usbnet_start(void);
