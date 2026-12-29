# MQTT-Topics

Alle Namen relativ zu `service/router/`. Zustände sind retained.

## Status

| Topic | Inhalt |
|---|---|
| `system` | `uptime_s`, `signal_dbm`, `temperature_c`, `hostname` |
| `identity` | Anbieter, Seriennummer des Modems, IMEI, MAC, Routername, aktiver SIM-Slot, Netztyp |
| `active_sim` | `1` oder `2` |
| `mobile_connection` | Verbindung, Netzmodus, Band, RSRP/RSRQ/SINR/RSSI, Zelle, Carrier-Aggregation |
| `internet_status` | `ipv4_status`, `ipv6_status`, `dns_status` |
| `data_usage` | je SIM `today`, `week`, `month`, `24h` (wie `today`), `last_week`, `last_month`, `lifetime` mit `rx_bytes`/`tx_bytes` |
| `data_quota` | je SIM Verbrauch, Rest, Prozent, Stufe; `null` ohne Limit in RutOS |
| `gps` | `{"fix":false}` oder Position, Höhe, Tempo, Richtung, Satelliten, `fix_mode` |
| `multiwan` | alle WAN-Quellen mit Status und Anteil, `primary` |
| `wifi_clients` | verbundene Geräte und feste DHCP-Reservierungen |
| `wireguard/status` | `connected`, Handshake, Transfer, alle `peers[]` |
| `resources` | Load, Speicher, Flash |
| `firmware_update` | Stand aus dem RutOS-Update-Check |
| `speedtest` | `state`, `server`, `download_mbps`, `upload_mbps` |
| `wifi_state`, `wifi24_state`, `wifi5_state`, `mobile_data_state` | aktueller Schalterzustand |
| `agent_config` | Konfiguration ohne Passwörter, `version`, `start_count` |
| `agent_status` | `online`/`offline` (MQTT Last Will) |

## Alarme und Ereignisse

| Topic | Wann |
|---|---|
| `signal_alert` | Signalstufe wechselt (`excellent` … `none`) |
| `gps_alert` | GPS-Fix kommt oder geht |
| `multiwan_alert` | aktive WAN-Quelle wechselt |
| `wireguard_alert` | Tunnel verbindet oder trennt |
| `resources_alert` | Load- oder Speicherstufe wechselt (`ok`/`warn`/`danger`) |
| `quota_alert` | bei **jedem** Abruf: Prozent und Stufe (`warn` ab 80 %, `critical` ab 95 %) |
| `data_usage_anomaly` | höchstens einmal täglich: doppelter Schnitt der letzten 7 Tage |
| `last_reboot` | nach einem Router-Neustart |

Verläufe (`*_history`, `events_log`) liegen nur im Zwischenspeicher des Routers
für das GUI und gehen nicht über MQTT.

## Befehle

Unter `service/router/cmd/`. **Nie retained senden**, sonst wird der Befehl bei
jeder Neuverbindung wiederholt (bei `reboot` eine Neustart-Schleife).

| Topic | Wert |
|---|---|
| `wifi`, `wifi24`, `wifi5`, `mobile-data` | `1` an, `0` aus |
| `sim` | `1` oder `2` |
| `speedtest` | `1` |
| `reboot`, `mobile-restart` | beliebiger nicht leerer Wert |
