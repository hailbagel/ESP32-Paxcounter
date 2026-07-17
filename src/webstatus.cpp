#include <WiFi.h>
#include <WebServer.h>

#include "webstatus.h"
#include "globals.h"

extern int8_t batt_level;
extern uint16_t macs_wifi;
extern uint16_t macs_ble;

static WebServer server(80);

static void webServerTask(void *parameter) {
  while (true) {
    server.handleClient();
    vTaskDelay(pdMS_TO_TICKS(50));
  }
}

void startWebStatus() {
  WiFi.mode(WIFI_AP);
  WiFi.softAP("PaxCounter", "paxcounter");

  ESP_LOGI(TAG, "softAP result=%d", WiFi.softAP("PaxCounter", "paxcounter"));

  Serial.println("=== WEBSERVER START ===");
  Serial.println(WiFi.softAPIP());

  server.on("/", []() {
    String html;

    html += "<html><body>";
    html += "<h1>PaxCounter</h1>";

    html += "<p>Battery: ";
    html += String(batt_level);
    html += "%</p>";

    html += "<p>WiFi: ";
    html += String(macs_wifi);
    html += "</p>";

    html += "<p>BLE: ";
    html += String(macs_ble);
    html += "</p>";

    html += "</body></html>";

    server.send(200, "text/html", html);
  });

  server.begin();

  xTaskCreate(webServerTask, "webserver", 4096, nullptr, 1, nullptr);

  ESP_LOGI(TAG, "Webserver gestartet");
  ESP_LOGI(TAG, "AP IP: %s", WiFi.softAPIP().toString().c_str());
  ESP_LOGI(TAG, "AP SSID: PaxCounter");
}