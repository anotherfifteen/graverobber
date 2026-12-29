#include "graverobber_usbnet.h"

#include <stdlib.h>
#include <string.h>
#include "esp_check.h"
#include "esp_log.h"
#include "esp_mac.h"
#include "esp_netif.h"
#include "tinyusb.h"
#include "tinyusb_default_config.h"
#include "tinyusb_net.h"

static const char *TAG = "gr_usbnet";
static esp_netif_t *s_netif;

/* USB to network stack. The USB buffer is reused on return, so copy it. */
static esp_err_t on_usb_frame(void *buffer, uint16_t len, void *ctx)
{
    void *copy = malloc(len);
    if (copy == NULL) {
        return ESP_ERR_NO_MEM;
    }
    memcpy(copy, buffer, len);
    return esp_netif_receive(s_netif, copy, len, copy);
}

static void free_rx(void *handle, void *buffer)
{
    free(buffer);
}

/* Network stack to USB. */
static esp_err_t transmit(void *handle, void *buffer, size_t len)
{
    return tinyusb_net_send_sync(buffer, len, NULL, pdMS_TO_TICKS(100));
}

esp_err_t gr_usbnet_start(void)
{
    static const esp_netif_ip_info_t ip = {
        .ip      = { .addr = ESP_IP4TOADDR(192, 168, 77, 1) },
        .gw      = { .addr = 0 },
        .netmask = { .addr = ESP_IP4TOADDR(255, 255, 255, 0) },
    };
    const esp_netif_inherent_config_t base = {
        .flags = ESP_NETIF_DHCP_SERVER | ESP_NETIF_FLAG_AUTOUP,
        .ip_info = &ip,
        .if_key = "GR_USB",
        .if_desc = "graverobber usb",
        .route_prio = 10,
    };
    /* A dummy handle: the callbacks above do not need one. */
    const esp_netif_driver_ifconfig_t driver = {
        .handle = (void *)1,
        .transmit = transmit,
        .driver_free_rx_buffer = free_rx,
    };
    const esp_netif_config_t cfg = {
        .base = &base,
        .driver = &driver,
        .stack = ESP_NETIF_NETSTACK_DEFAULT_ETH,
    };
    s_netif = esp_netif_new(&cfg);
    ESP_RETURN_ON_FALSE(s_netif, ESP_ERR_NO_MEM, TAG, "netif");

    /* The two ends of the cable need different addresses. */
    uint8_t board_mac[6], phone_mac[6];
    ESP_RETURN_ON_ERROR(esp_read_mac(board_mac, ESP_MAC_ETH), TAG, "mac");
    board_mac[0] = (board_mac[0] | 0x02) & 0xFE;    /* locally administered */
    memcpy(phone_mac, board_mac, 6);
    phone_mac[5] ^= 0x01;
    ESP_RETURN_ON_ERROR(esp_netif_set_mac(s_netif, board_mac), TAG, "set mac");

    /* Do not offer a gateway or DNS server: there is no internet here. */
    uint8_t off = 0;
    ESP_RETURN_ON_ERROR(esp_netif_dhcps_option(s_netif, ESP_NETIF_OP_SET,
                        ESP_NETIF_ROUTER_SOLICITATION_ADDRESS, &off, sizeof(off)), TAG, "no router");
    ESP_RETURN_ON_ERROR(esp_netif_dhcps_option(s_netif, ESP_NETIF_OP_SET,
                        ESP_NETIF_DOMAIN_NAME_SERVER, &off, sizeof(off)), TAG, "no dns");

    /* Bring the server up first, so it is ready when the phone asks. */
    esp_netif_action_start(s_netif, NULL, 0, NULL);

    const tinyusb_config_t usb = TINYUSB_DEFAULT_CONFIG();
    ESP_RETURN_ON_ERROR(tinyusb_driver_install(&usb), TAG, "USB driver");

    tinyusb_net_config_t net = { .on_recv_callback = on_usb_frame };
    memcpy(net.mac_addr, phone_mac, 6);
    ESP_RETURN_ON_ERROR(tinyusb_net_init(&net), TAG, "USB network");
    ESP_LOGI(TAG, "USB network ready at http://192.168.77.1");
    return ESP_OK;
}
