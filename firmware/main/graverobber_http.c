#include "graverobber_http.h"
#include "graverobber_radio.h"

#include <inttypes.h>
#include <stdio.h>
#include "esp_http_server.h"
#include "esp_timer.h"

extern const char page_start[] asm("_binary_graverobber_html_start");

static esp_err_t get_page(httpd_req_t *req)
{
    httpd_resp_set_type(req, "text/html; charset=utf-8");
    return httpd_resp_send(req, page_start, HTTPD_RESP_USE_STRLEN);
}

static esp_err_t get_rssi(httpd_req_t *req)
{
    gr_reading_t r = gr_radio_latest();
    char out[224];
    int n;
    if (r.frames == 0) {
        n = snprintf(out, sizeof(out),
                     "{\"v\":1,\"fox_set\":%s,\"locked\":%s,\"channel\":%d,\"seq\":%" PRIu32 ",\"mean_dbm\":null,"
                     "\"peak_dbm\":null,\"frames\":0,\"age_ms\":null}",
                     r.fox_set ? "true" : "false", r.locked ? "true" : "false", r.channel, r.seq);
    } else {
        int64_t age_ms = (esp_timer_get_time() - r.measured_us) / 1000;
        n = snprintf(out, sizeof(out),
                     "{\"v\":1,\"fox_set\":%s,\"locked\":%s,\"channel\":%d,\"seq\":%" PRIu32 ",\"mean_dbm\":%.1f,"
                     "\"peak_dbm\":%d,\"frames\":%" PRIu32 ",\"age_ms\":%" PRId64 "}",
                     r.fox_set ? "true" : "false", r.locked ? "true" : "false", r.channel, r.seq, (double)r.mean_dbm,
                     r.peak_dbm, r.frames, age_ms);
    }
    httpd_resp_set_type(req, "application/json");
    httpd_resp_set_hdr(req, "Cache-Control", "no-store");
    return httpd_resp_send(req, out, n);
}

static esp_err_t post_fox(httpd_req_t *req)
{
    char ssid[GR_SSID_MAX + 1] = { 0 };
    if (req->content_len == 0 || req->content_len > GR_SSID_MAX) {
        return httpd_resp_send_err(req, HTTPD_400_BAD_REQUEST, "The name must be 1 to 32 bytes long");
    }
    size_t got = 0;
    while (got < req->content_len) {
        int n = httpd_req_recv(req, ssid + got, req->content_len - got);
        if (n <= 0) {
            return ESP_FAIL;
        }
        got += n;
    }
    if (gr_radio_set_fox(ssid) != ESP_OK) {
        return httpd_resp_send_err(req, HTTPD_500_INTERNAL_SERVER_ERROR, "Could not save the name");
    }
    return httpd_resp_sendstr(req, "ok");
}

esp_err_t gr_http_start(void)
{
    httpd_config_t cfg = HTTPD_DEFAULT_CONFIG();
    cfg.lru_purge_enable = true;
    httpd_handle_t server = NULL;
    esp_err_t err = httpd_start(&server, &cfg);
    if (err != ESP_OK) {
        return err;
    }
    const httpd_uri_t page = { .uri = "/", .method = HTTP_GET, .handler = get_page };
    const httpd_uri_t rssi = { .uri = "/rssi", .method = HTTP_GET, .handler = get_rssi };
    const httpd_uri_t fox = { .uri = "/fox", .method = HTTP_POST, .handler = post_fox };
    err = httpd_register_uri_handler(server, &page);
    if (err == ESP_OK) {
        err = httpd_register_uri_handler(server, &rssi);
    }
    if (err == ESP_OK) {
        err = httpd_register_uri_handler(server, &fox);
    }
    return err;
}
