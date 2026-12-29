idf_component_register(
    SRCS "graverobber_main.c" "graverobber_radio.c" "graverobber_usbnet.c"
         "graverobber_http.c" "graverobber_window.c"
    INCLUDE_DIRS "."
    REQUIRES esp_wifi esp_netif esp_event esp_http_server nvs_flash esp_timer
    EMBED_TXTFILES "graverobber.html")
