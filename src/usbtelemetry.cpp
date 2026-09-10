// Basic Config
#include "usbtelemetry.h"
#include <esp_system.h>

#ifndef PAXDYNAMICS_USB_TELEMETRY
#define PAXDYNAMICS_USB_TELEMETRY 1
#endif

#if (PAXDYNAMICS_USB_TELEMETRY)
static char bootId[9] = "";
static uint32_t sequenceNumber = 0;

void init_usbtelemetry(void) {
  Serial.begin(115200);
  snprintf(bootId, sizeof(bootId), "%08lx", (unsigned long)esp_random());
  const struct count_payload_t count = {};
  usbtelemetry_send_count(count);
}

void usbtelemetry_send_count(const struct count_payload_t &count) {
  sequenceNumber++;
  Serial.printf(
      "{\"v\":1,"
      "\"type\":\"measurement\","
      "\"device_id\":\"%s\","
      "\"boot_id\":\"%s\","
      "\"seq\":%lu,"
      "\"uptime_ms\":%lu,"
      "\"pax\":%d,"
      "\"wifi\":%d,"
      "\"ble\":%d,"
      "\"fw\":\"%s\"}\r\n",
      clientId, bootId, (unsigned long)sequenceNumber, (unsigned long)millis(),
      count.pax, count.wifi_count, count.ble_count, PROGVERSION);
}
#else
void init_usbtelemetry(void) {}
void usbtelemetry_send_count(const struct count_payload_t &count) {
  (void)count;
}
#endif
