/* Measures how strongly one chosen access point is received.
 *
 * The Wi-Fi radio is used as a receiver only: the scan is passive and the
 * board never joins a network. Only the transmitter address of each frame is
 * compared; nothing else in the frame is read, kept or sent on.
 *
 * Only beacons are measured. An access point sends them at a steady power and
 * rate, while the power of its data frames can change with the client. */
#include "graverobber_radio.h"
#include "graverobber_window.h"

#include <string.h>
#include "esp_check.h"
#include "esp_log.h"
#include "esp_timer.h"
#include "esp_wifi.h"
#include "nvs.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"

static const char *TAG = "gr_radio";

#define LOST_AFTER_US   (5 * 1000 * 1000)
#define TX_ADDR_OFFSET  10      /* second address field of the 802.11 header */
#define TX_ADDR_END     16
#define BEACON          0x80    /* first byte of a beacon frame */

static portMUX_TYPE s_lock = portMUX_INITIALIZER_UNLOCKED;
static uint32_t s_hist[129];    /* frames seen at -128..0 dBm in this window */
static uint8_t s_fox[6];           /* its radio address */
static char s_ssid[GR_SSID_MAX + 1];
static uint32_t s_ssid_version;     /* goes up when a new fox is chosen */
static gr_reading_t s_latest;

static void on_frame(void *buf, wifi_promiscuous_pkt_type_t type)
{
    const wifi_promiscuous_pkt_t *p = buf;
    if (type != WIFI_PKT_MGMT || p->rx_ctrl.sig_len < TX_ADDR_END || p->payload[0] != BEACON) {
        return;
    }
    if (memcmp(p->payload + TX_ADDR_OFFSET, s_fox, sizeof(s_fox)) != 0) {
        return;
    }
    int dbm = p->rx_ctrl.rssi;
    if (dbm > 0) {
        dbm = 0;
    }
    portENTER_CRITICAL(&s_lock);
    s_hist[dbm + 128]++;
    portEXIT_CRITICAL(&s_lock);
}

static uint32_t current_fox(char ssid[GR_SSID_MAX + 1])
{
    portENTER_CRITICAL(&s_lock);
    memcpy(ssid, s_ssid, GR_SSID_MAX + 1);
    uint32_t version = s_ssid_version;
    portEXIT_CRITICAL(&s_lock);
    return version;
}

/* Finds the strongest access point with the chosen name. */
static bool find_fox(char *ssid, int *channel)
{
    wifi_scan_config_t scan = {
        .ssid = (uint8_t *)ssid,
        .show_hidden = false,
        .scan_type = WIFI_SCAN_TYPE_PASSIVE,
        .scan_time.passive = 250,
    };
    if (esp_wifi_scan_start(&scan, true) != ESP_OK) {
        return false;
    }
    wifi_ap_record_t ap;
    uint16_t n = 1;     /* results are sorted, strongest first */
    if (esp_wifi_scan_get_ap_records(&n, &ap) != ESP_OK || n == 0) {
        return false;
    }
    memcpy(s_fox, ap.bssid, sizeof(s_fox));
    *channel = ap.primary;
    return true;
}

static void publish_window(uint32_t version)
{
    uint32_t hist[129];
    portENTER_CRITICAL(&s_lock);
    memcpy(hist, s_hist, sizeof(hist));
    memset(s_hist, 0, sizeof(s_hist));
    portEXIT_CRITICAL(&s_lock);

    gr_window_t w;
    gr_window_reset(&w);
    for (int i = 0; i < 129; i++) {
        for (uint32_t k = 0; k < hist[i]; k++) {
            gr_window_add(&w, i - 128);
        }
    }
    gr_result_t r = gr_window_result(&w);
    if (r.count == 0) {
        return;     /* keep the last reading; its age shows that it is old */
    }
    portENTER_CRITICAL(&s_lock);
    if (version != s_ssid_version) {
        portEXIT_CRITICAL(&s_lock);
        return;     /* the fox was changed meanwhile */
    }
    s_latest.seq++;
    s_latest.mean_dbm = r.mean_dbm;
    s_latest.peak_dbm = r.peak_dbm;
    s_latest.frames = r.count;
    s_latest.measured_us = esp_timer_get_time();
    portEXIT_CRITICAL(&s_lock);
}

static void set_locked(bool locked, int channel)
{
    portENTER_CRITICAL(&s_lock);
    s_latest.locked = locked;
    s_latest.channel = channel;
    portEXIT_CRITICAL(&s_lock);
}

static void radio_task(void *arg)
{
    while (true) {
        int channel = 0;
        set_locked(false, 0);
        char ssid[GR_SSID_MAX + 1];
        uint32_t version = current_fox(ssid);
        if (ssid[0] == '\0' || !find_fox(ssid, &channel)) {
            vTaskDelay(pdMS_TO_TICKS(500));
            continue;
        }
        ESP_LOGI(TAG, "fox found on channel %d", channel);

        portENTER_CRITICAL(&s_lock);
        memset(s_hist, 0, sizeof(s_hist));
        portEXIT_CRITICAL(&s_lock);
        ESP_ERROR_CHECK(esp_wifi_set_promiscuous(true));
        ESP_ERROR_CHECK(esp_wifi_set_channel(channel, WIFI_SECOND_CHAN_NONE));
        set_locked(true, channel);

        int64_t locked_at = esp_timer_get_time();
        TickType_t wake = xTaskGetTickCount();
        while (current_fox(ssid) == version) {
            vTaskDelayUntil(&wake, pdMS_TO_TICKS(CONFIG_GRAVEROBBER_WINDOW_MS));
            publish_window(version);
            int64_t heard = gr_radio_latest().measured_us;
            if (heard < locked_at) {
                heard = locked_at;
            }
            if (esp_timer_get_time() - heard > LOST_AFTER_US) {
                ESP_LOGW(TAG, "fox lost, searching again");
                break;  /* switched off, out of range or moved channel */
            }
        }
        ESP_ERROR_CHECK(esp_wifi_set_promiscuous(false));
    }
}

gr_reading_t gr_radio_latest(void)
{
    portENTER_CRITICAL(&s_lock);
    gr_reading_t r = s_latest;
    portEXIT_CRITICAL(&s_lock);
    return r;
}

esp_err_t gr_radio_set_fox(const char *ssid)
{
    size_t len = strlen(ssid);
    ESP_RETURN_ON_FALSE(len > 0 && len <= GR_SSID_MAX, ESP_ERR_INVALID_ARG, TAG, "bad name length");

    nvs_handle_t nvs;
    ESP_RETURN_ON_ERROR(nvs_open("graverobber", NVS_READWRITE, &nvs), TAG, "open settings");
    esp_err_t err = nvs_set_str(nvs, "fox", ssid);
    if (err == ESP_OK) {
        err = nvs_commit(nvs);
    }
    nvs_close(nvs);
    ESP_RETURN_ON_ERROR(err, TAG, "save fox");

    portENTER_CRITICAL(&s_lock);
    memset(s_ssid, 0, sizeof(s_ssid));
    memcpy(s_ssid, ssid, len);
    s_ssid_version++;
    /* Readings of the old fox must not be mistaken for the new one. */
    uint32_t seq = s_latest.seq;
    memset(&s_latest, 0, sizeof(s_latest));
    s_latest.seq = seq;
    s_latest.fox_set = true;
    portEXIT_CRITICAL(&s_lock);
    return ESP_OK;
}

esp_err_t gr_radio_start(void)
{
    wifi_init_config_t cfg = WIFI_INIT_CONFIG_DEFAULT();
    cfg.nvs_enable = 0;
    ESP_RETURN_ON_ERROR(esp_wifi_init(&cfg), TAG, "Wi-Fi init");
    ESP_RETURN_ON_ERROR(esp_wifi_set_mode(WIFI_MODE_STA), TAG, "Wi-Fi mode");
    /* Channels 1-13, as used in the UK and Europe. */
    ESP_RETURN_ON_ERROR(esp_wifi_set_country_code("GB", false), TAG, "country");
    ESP_RETURN_ON_ERROR(esp_wifi_start(), TAG, "Wi-Fi start");
    ESP_RETURN_ON_ERROR(esp_wifi_set_ps(WIFI_PS_NONE), TAG, "power save off");

    const wifi_promiscuous_filter_t filter = {
        .filter_mask = WIFI_PROMIS_FILTER_MASK_MGMT,
    };
    ESP_RETURN_ON_ERROR(esp_wifi_set_promiscuous_filter(&filter), TAG, "filter");
    ESP_RETURN_ON_ERROR(esp_wifi_set_promiscuous_rx_cb(on_frame), TAG, "callback");

    nvs_handle_t nvs;
    if (nvs_open("graverobber", NVS_READONLY, &nvs) == ESP_OK) {
        size_t len = sizeof(s_ssid);
        if (nvs_get_str(nvs, "fox", s_ssid, &len) != ESP_OK) {
            s_ssid[0] = '\0';
        }
        nvs_close(nvs);
    }
    s_latest.fox_set = s_ssid[0] != '\0';
    return xTaskCreate(radio_task, "gr_radio", 6144, NULL, 4, NULL) == pdPASS ? ESP_OK : ESP_ERR_NO_MEM;
}
