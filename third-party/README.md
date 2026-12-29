# Third-party software

The source in this repository is under the [MIT license](../LICENSE).

`graverobber-firmware.bin` also contains the libraries below, under their own
licenses. Keep this folder with the file if you pass it on or ship it on a board.

- ESP-IDF 5.5, including Espressif's Wi-Fi and radio libraries (Apache-2.0),
  with FreeRTOS (MIT), lwIP (BSD), Mbed TLS (Apache-2.0), wpa_supplicant (BSD),
  http_parser (MIT) and newlib (mostly BSD)
- esp_tinyusb (Apache-2.0) and TinyUSB (MIT)

ESP-SDR (GPL-3.0-or-later) is not included. `signals/` only talks to a board that
runs it. Copying ESP-SDR code into this project would bring its license along.
