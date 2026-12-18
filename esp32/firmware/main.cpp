#include <Arduino.h>
#include <ESPmDNS.h>
#include <WebServer.h>
#include <WiFi.h>
#include "secrets.h"

namespace {
constexpr uint8_t LED_PIN = 2;
constexpr uint8_t BOOT_BTN_PIN = 0;
constexpr unsigned long RECONNECT_INTERVAL_MS = 5000;
constexpr unsigned long DEFAULT_PULSE_SEC = 8;

enum class LedMode {
  NORMAL,
  ALERT,
  PULSE,
  OFF,
};

WebServer server(80);
LedMode ledMode = LedMode::NORMAL;
unsigned long modeExpiresAtMs = 0;
unsigned long lastReconnectAttemptMs = 0;
bool wasConnected = false;
bool mdnsStarted = false;
bool lastBtnState = HIGH;
unsigned long lastBtnChangeMs = 0;
String serialBuf;

const char* modeName(LedMode m) {
  switch (m) {
    case LedMode::NORMAL:
      return "normal";
    case LedMode::ALERT:
      return "alert";
    case LedMode::PULSE:
      return "pulse";
    case LedMode::OFF:
      return "off";
  }
  return "unknown";
}

String statusJson() {
  String out = "{";
  out += "\"mode\":\"";
  out += modeName(ledMode);
  out += "\",\"wifi\":";
  out += (WiFi.status() == WL_CONNECTED) ? "true" : "false";
  out += ",\"ssid\":\"";
  out += (WiFi.status() == WL_CONNECTED) ? WiFi.SSID() : String("");
  out += "\",\"ip\":\"";
  out += (WiFi.status() == WL_CONNECTED) ? WiFi.localIP().toString() : String("0.0.0.0");
  out += "\",\"rssi\":";
  out += (WiFi.status() == WL_CONNECTED) ? String(WiFi.RSSI()) : String("0");
  out += ",\"uptime_ms\":";
  out += String(millis());
  out += "}";
  return out;
}

void setMode(LedMode newMode, unsigned long durationSec = 0) {
  ledMode = newMode;
  if (durationSec > 0) {
    modeExpiresAtMs = millis() + (durationSec * 1000UL);
  } else {
    modeExpiresAtMs = 0;
  }
}

void handleSerialCommand(String cmd) {
  cmd.trim();
  if (cmd.isEmpty()) return;

  String upper = cmd;
  upper.toUpperCase();

  if (upper == "STATUS" || upper == "PING") {
    Serial.println(statusJson());
    return;
  }
  if (upper == "ALERT" || upper == "ON" || upper.startsWith("ALERT ")) {
    unsigned long sec = 0;
    int sp = upper.indexOf(' ');
    if (sp > 0) {
      sec = static_cast<unsigned long>(upper.substring(sp + 1).toInt());
    }
    setMode(LedMode::ALERT, sec);
    Serial.println(statusJson());
    return;
  }
  if (upper == "PULSE" || upper.startsWith("PULSE ")) {
    unsigned long sec = DEFAULT_PULSE_SEC;
    int sp = upper.indexOf(' ');
    if (sp > 0) {
      long parsed = upper.substring(sp + 1).toInt();
      if (parsed > 0) sec = static_cast<unsigned long>(parsed);
    }
    setMode(LedMode::PULSE, sec);
    Serial.println(statusJson());
    return;
  }
  if (upper == "STOP" || upper == "NORMAL" || upper == "OK") {
    setMode(LedMode::NORMAL);
    Serial.println(statusJson());
    return;
  }
  if (upper == "RATE" || upper.startsWith("RATE ")) {
    // Rate display removed: treat as a plain solid attention light.
    setMode(LedMode::ALERT);
    Serial.println(statusJson());
    return;
  }
  if (upper == "OFF") {
    setMode(LedMode::OFF);
    Serial.println(statusJson());
    return;
  }
  Serial.print("{\"error\":\"unknown command\",\"cmd\":\"");
  Serial.print(cmd);
  Serial.println("\"}");
}

void setupHttpRoutes() {
  server.on("/", HTTP_GET, []() {
    server.send(200, "application/json", statusJson());
  });
  server.on("/status", HTTP_GET, []() {
    server.send(200, "application/json", statusJson());
  });
  server.on("/alert", HTTP_ANY, []() {
    unsigned long sec = 0;
    if (server.hasArg("seconds")) {
      long parsed = server.arg("seconds").toInt();
      if (parsed > 0) sec = static_cast<unsigned long>(parsed);
    }
    setMode(LedMode::ALERT, sec);
    server.send(200, "application/json", statusJson());
  });
  server.on("/pulse", HTTP_ANY, []() {
    unsigned long sec = DEFAULT_PULSE_SEC;
    if (server.hasArg("seconds")) {
      long parsed = server.arg("seconds").toInt();
      if (parsed > 0) sec = static_cast<unsigned long>(parsed);
    }
    setMode(LedMode::PULSE, sec);
    server.send(200, "application/json", statusJson());
  });
  server.on("/stop", HTTP_ANY, []() {
    setMode(LedMode::NORMAL);
    server.send(200, "application/json", statusJson());
  });
  server.on("/off", HTTP_ANY, []() {
    setMode(LedMode::OFF);
    server.send(200, "application/json", statusJson());
  });
  server.on("/rate", HTTP_ANY, []() {
    setMode(LedMode::ALERT);
    server.send(200, "application/json", statusJson());
  });
  server.begin();
}

void updateLed(unsigned long now) {
  if (modeExpiresAtMs > 0 && static_cast<long>(now - modeExpiresAtMs) >= 0) {
    setMode(LedMode::NORMAL);
  }

  switch (ledMode) {
    case LedMode::OFF:
      digitalWrite(LED_PIN, LOW);
      break;
    case LedMode::ALERT:
    case LedMode::PULSE:
      // Full, steady light (no blinking).
      digitalWrite(LED_PIN, HIGH);
      break;
    case LedMode::NORMAL:
      // Idle: light off, no blinking.
      digitalWrite(LED_PIN, LOW);
      break;
  }
}

void pollBootButton(unsigned long now) {
  const bool btn = digitalRead(BOOT_BTN_PIN);
  if (btn != lastBtnState && (now - lastBtnChangeMs) > 50) {
    lastBtnChangeMs = now;
    lastBtnState = btn;
    if (btn == LOW && (ledMode == LedMode::ALERT || ledMode == LedMode::PULSE)) {
      setMode(LedMode::NORMAL);
      Serial.println(statusJson());
    }
  }
}
}  // namespace

void setup() {
  pinMode(LED_PIN, OUTPUT);
  pinMode(BOOT_BTN_PIN, INPUT_PULLUP);
  digitalWrite(LED_PIN, LOW);

  Serial.begin(115200);
  delay(150);
  Serial.println();
  Serial.println("Booting ESP32 Alert Light (Flip Wi-Fi + USB Serial)...");

  WiFi.mode(WIFI_STA);
  WiFi.setHostname("esp32-alert");
  WiFi.setAutoReconnect(true);
  WiFi.persistent(false);
  WiFi.begin(WIFI_SSID, WIFI_PASS);
  lastReconnectAttemptMs = millis();

  setupHttpRoutes();
}

void loop() {
  const unsigned long now = millis();
  const wl_status_t status = WiFi.status();

  if (status == WL_CONNECTED) {
    if (!wasConnected) {
      wasConnected = true;
      if (!mdnsStarted) {
        mdnsStarted = MDNS.begin("esp32-alert");
        if (mdnsStarted) {
          MDNS.addService("http", "tcp", 80);
        }
      }
      Serial.println(statusJson());
    }
    server.handleClient();
  } else {
    if (wasConnected) {
      wasConnected = false;
      Serial.println("{\"event\":\"wifi_disconnected\"}");
    }
    if (now - lastReconnectAttemptMs >= RECONNECT_INTERVAL_MS) {
      lastReconnectAttemptMs = now;
      if (status == WL_CONNECT_FAILED || status == WL_NO_SSID_AVAIL ||
          status == WL_CONNECTION_LOST) {
        WiFi.disconnect(false, false);
        WiFi.begin(WIFI_SSID, WIFI_PASS);
      }
    }
  }

  while (Serial.available() > 0) {
    char c = static_cast<char>(Serial.read());
    if (c == '\r') continue;
    if (c == '\n') {
      handleSerialCommand(serialBuf);
      serialBuf = "";
    } else if (serialBuf.length() < 128) {
      serialBuf += c;
    }
  }

  pollBootButton(now);
  updateLed(now);
  delay(10);
}
