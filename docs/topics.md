# 📡 MQTT-Topics

Alles, was RUT-Agent sendet und empfängt. [← Zurück zur README](../README.md)

| Was | Wo |
|---|---|
| **Zustände und Alarme** | `service/router/…` |
| **Befehle** | `service/router/cmd/…` |
| **Retained** | alle Zustände und Alarme (Ausnahme: Zwischenstände von `speedtest`) |

**Inhalt:** [Zustände](#-zustände) · [Alarme und Ereignisse](#-alarme-und-ereignisse) · [Befehle](#-befehle) · [Nicht über MQTT](#-nicht-über-mqtt)

Zum Mitlesen:

```bash
mosquitto_sub -h 192.168.1.10 -t 'service/router/#' -v
```

---

## 📊 Zustände

Alle Topic-Namen sind relativ zu `service/router/`. Die genannten Intervalle
sind die Voreinstellungen und in `/etc/rut-agent.conf` änderbar.

### Agent und Router

| Topic | Inhalt | Gesendet |
|---|---|---|
| `agent_status` | `online` / `offline` (MQTT Last Will) | beim Verbinden und Abbruch |
| `agent_config` | Konfiguration ohne Passwörter, `version`, `start_count` | beim Start und nach Änderungen |
| `system` | `uptime_s`, `signal_dbm`, `temperature_c`, `hostname` | alle 60 s |
| `resources` | Load, Speicher, Flash | alle 60 s |
| `firmware_update` | Stand aus dem RutOS-Update-Check | alle 15 min |

### Mobilfunk

| Topic | Inhalt | Gesendet |
|---|---|---|
| `identity` | Anbieter, Modem-Seriennummer, IMEI, MAC, Routername, aktiver SIM-Slot, Netztyp | alle 60 s |
| `active_sim` | `1` oder `2` | alle 60 s |
| `mobile_connection` | Verbindung, Netzmodus, Band, RSRP / RSRQ / SINR / RSSI, Zelle, Carrier-Aggregation | alle 60 s |
| `gps` | `{"fix":false}` oder Position, Höhe, Tempo, Richtung, Satelliten, `fix_mode` | alle 60 s |
| `speedtest` | `state`, `server`, `download_mbps`, `upload_mbps` | während eines Speedtests |

### Datenverbrauch

| Topic | Inhalt | Gesendet |
|---|---|---|
| `data_usage` | je SIM `rx_bytes` / `tx_bytes` pro Zeitraum (siehe unten) | alle 15 min |
| `data_quota` | je SIM Verbrauch, Rest, Prozent, Stufe; `null` ohne Limit in RutOS | alle 15 min |

Zeiträume in `data_usage`: `today`, `24h` (wie `today`), `week`, `month`,
`last_week`, `last_month`, `lifetime`.

### Netzwerk

| Topic | Inhalt | Gesendet |
|---|---|---|
| `internet_status` | `ipv4_status`, `ipv6_status`, `dns_status` | alle 60 s |
| `multiwan` | alle WAN-Quellen mit Status und Anteil, `primary` | alle 60 s |
| `wifi_clients` | verbundene Geräte und feste DHCP-Reservierungen | alle 60 s |
| `wireguard/status` | `connected`, Handshake, Transfer, alle `peers[]` | alle 15 s |

### Schalter

| Topic | Inhalt | Gesendet |
|---|---|---|
| `wifi_state` | WLAN gesamt: `1` an, `0` aus | alle 60 s und nach dem Schalten |
| `wifi24_state` | WLAN 2,4 GHz | alle 60 s und nach dem Schalten |
| `wifi5_state` | WLAN 5 GHz | alle 60 s und nach dem Schalten |
| `mobile_data_state` | mobile Daten | alle 60 s und nach dem Schalten |

---

## 🔔 Alarme und Ereignisse

| Topic | Wird gesendet, wenn … | Stufen |
|---|---|---|
| `signal_alert` | die Signalstufe wechselt | `excellent` ≥ −70 dBm · `good` ≥ −80 · `fair` ≥ −90 · `poor` ≥ −100 · `none` darunter |
| `resources_alert` | die Load- oder Speicherstufe wechselt | `ok` · `warn` ab 80 % · `danger` ab 100 % (Load) bzw. 95 % (Speicher) |
| `gps_alert` | der GPS-Fix kommt oder geht | |
| `multiwan_alert` | die aktive WAN-Quelle wechselt | |
| `wireguard_alert` | der Tunnel verbindet oder trennt | |
| `quota_alert` | **jedes Mal** beim Abruf des Kontingents (alle 15 min) | `ok` · `warn` ab 80 % · `critical` ab 95 % |
| `data_usage_anomaly` | heute mehr als doppelt so viel verbraucht wurde wie im Schnitt der letzten 7 Tage (höchstens einmal täglich, frühestens nach 3 Tagen Verlauf) | |
| `last_reboot` | der Router neu gestartet wurde | |

> [!NOTE]
> Auch Alarme sind retained: Ein neu verbundener Empfänger bekommt sofort den
> letzten Stand, selbst wenn das Ereignis schon länger zurückliegt.

---

## 🎛️ Befehle

Alle Befehle gehen an `service/router/cmd/<Name>`.

> [!WARNING]
> **Befehle nicht retained senden.** Einen beim Broker gespeicherten Befehl
> ignoriert der Agent beim (Wieder-)Verbinden und vermerkt das im Log, damit
> z. B. `reboot` keine Neustart-Schleife auslöst.

| Name | Wert | Wirkung |
|---|---|---|
| `wifi` | `1` / `0` | WLAN ein / aus |
| `wifi24` | `1` / `0` | WLAN 2,4 GHz ein / aus |
| `wifi5` | `1` / `0` | WLAN 5 GHz ein / aus |
| `mobile-data` | `1` / `0` | mobile Daten ein / aus |
| `sim` | `1` / `2` | SIM-Slot wählen |
| `speedtest` | `1` | Speedtest starten |
| `mobile-restart` | beliebig, nicht leer | Mobilfunkverbindung neu aufbauen |
| `reboot` | beliebig, nicht leer | Router neu starten |

Beispiel (ohne `-r`):

```bash
mosquitto_pub -h 192.168.1.10 -t service/router/cmd/wifi -m 0
```

---

## 💾 Nicht über MQTT

Verläufe (`*_history`, `events_log`) und der Konfigurations-Export liegen nur im
Zwischenspeicher des Routers und sind für das GUI gedacht.

---

<p align="center">
  <sub>RUT-Agent 1.1.0 · <a href="../CHANGELOG.md">Changelog</a> · <a href="../README.md">README</a> · <a href="../LICENSE">MIT-Lizenz</a></sub>
</p>
