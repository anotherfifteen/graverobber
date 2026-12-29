/* graverobber, stage 1: 2.4 GHz signal strength of one access point, served
 * to an iPhone over a USB-C cable. */
#include "esp_event.h"
#include "esp_netif.h"
#include "nvs_flash.h"

#include "graverobber_http.h"
#include "graverobber_radio.h"
#include "graverobber_usbnet.h"

void app_main(void)
{
    /* NVS holds the radio's calibration data. */
    esp_err_t err = nvs_flash_init();
    if (err == ESP_ERR_NVS_NO_FREE_PAGES || err == ESP_ERR_NVS_NEW_VERSION_FOUND) {
        ESP_ERROR_CHECK(nvs_flash_erase());
        err = nvs_flash_init();
    }
    ESP_ERROR_CHECK(err);
    ESP_ERROR_CHECK(esp_netif_init());
    ESP_ERROR_CHECK(esp_event_loop_create_default());

    ESP_ERROR_CHECK(gr_usbnet_start());
    ESP_ERROR_CHECK(gr_http_start());
    ESP_ERROR_CHECK(gr_radio_start());
}
