<p align="center">
  <img src="files/www/rut-agent/logo.svg" alt="RUT-Agent Logo" width="128" height="128">
</p>

<h1 align="center">RUT-Agent</h1>

<p align="center">Dein Teltonika RUTX50 per MQTT und im eigenen Web-GUI: Status sehen, WLAN und Mobilfunk schalten, alles lokal auf dem Router.</p>

<p align="center">
  <img src="https://img.shields.io/badge/Teltonika-RUTX50-0A4FB0" alt="Teltonika RUTX50">
  <img src="https://img.shields.io/badge/RutOS-00.07.26-2F8FFF" alt="RutOS 00.07.26">
  <img src="https://img.shields.io/badge/MQTT-3.1.1-660066?logo=mqtt&logoColor=white" alt="MQTT">
  <img src="https://img.shields.io/badge/Version-1.1.0-informational" alt="Version 1.1.0">
  <a href="LICENSE"><img src="https://img.shields.io/badge/Lizenz-MIT-green" alt="Lizenz"></a>
</p>

<p align="center">
  <a href="https://buymeacoffee.com/bertel2020"><img src="https://img.shields.io/badge/Buy%20Me%20a%20Coffee-support-FFDD00?logo=buy-me-a-coffee&logoColor=black" alt="Buy Me a Coffee"></a>
  <a href="https://ko-fi.com/bertel2020"><img src="https://img.shields.io/badge/Ko--fi-support-FF5E5B?logo=ko-fi&logoColor=white" alt="Ko-fi"></a>
  <a href="https://paypal.me/RobertoMartins"><img src="https://img.shields.io/badge/PayPal-donate-00457C?logo=paypal&logoColor=white" alt="PayPal"></a>
</p>

<p align="center"><em><a href="README.en.md">English version</a></em></p>

**RUT-Agent** ist ein kleiner Dienst, der **direkt auf dem Router** läuft. Er liest Mobilfunk, Datenverbrauch, GPS, WLAN, WireGuard und Systemwerte lokal aus, meldet sie an deinen MQTT-Broker und nimmt von dort Befehle entgegen. Dazu bringt er eine eigene Weboberfläche fürs Handy mit. Es braucht keine Cloud und keinen zweiten Rechner, der den Router per SSH oder Modbus abfragt.

Entstanden ist er für ein Wohnmobil. Er passt überall, wo ein RUTX50 in Home Assistant, Node-RED oder ein eigenes Dashboard eingebunden werden soll.

## Screenshots

Alle Bilder zeigen Beispieldaten.

<table>
  <tr>
    <td width="33%" valign="top">
      <p align="center"><b>Status</b></p>
      <img src="screenshots/handy-status.png" alt="Status" width="100%">
    </td>
    <td width="33%" valign="top">
      <p align="center"><b>Steuerung</b></p>
      <img src="screenshots/handy-steuerung.png" alt="Steuerung" width="100%">
    </td>
    <td width="33%" valign="top">
      <p align="center"><b>Admin</b></p>
      <img src="screenshots/handy-admin.png" alt="Admin" width="100%">
    </td>
  </tr>
</table>

<details>
<summary><b>Die Karten im Detail</b></summary>

<table>
  <tr>
    <td width="50%" valign="top">
      <p align="center"><b>Mobilfunk</b></p>
      <img src="screenshots/karte-mobilfunk.png" alt="Mobilfunk" width="100%">
    </td>
    <td width="50%" valign="top">
      <p align="center"><b>Datenverbrauch</b></p>
      <img src="screenshots/karte-verbrauch.png" alt="Datenverbrauch" width="100%">
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <p align="center"><b>Auslastung</b></p>
      <img src="screenshots/karte-auslastung.png" alt="Auslastung" width="100%">
    </td>
    <td width="50%" valign="top">
      <p align="center"><b>WireGuard</b></p>
      <img src="screenshots/karte-wireguard.png" alt="WireGuard" width="100%">
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <p align="center"><b>Multi-WAN</b></p>
      <img src="screenshots/karte-multiwan.png" alt="Multi-WAN" width="100%">
    </td>
    <td width="50%" valign="top">
      <p align="center"><b>Standort</b></p>
      <img src="screenshots/karte-standort.png" alt="Standort" width="100%">
    </td>
  </tr>
</table>

<p align="center"><b>WLAN-Clients</b></p>
<p align="center">
  <img src="screenshots/karte-wlan.png" alt="WLAN-Clients" width="70%">
</p>

</details>

## Highlights

- **Mobilfunk im Blick:** Signal und Temperatur mit Verlauf, Band, RSRP/RSRQ/SINR, Zelle, aktive SIM
- **Datenverbrauch:** je SIM nach Tag, Woche, Monat und insgesamt, Kontingent aus RutOS, Hinweis bei ungewöhnlich hohem Verbrauch
- **Netz:** Multi-WAN mit Failover-Verlauf, WLAN-Clients mit Namen, WireGuard-Peers mit Verbindungsdauer
- **Gerät:** GPS-Position, Load, RAM, Flash, Firmware-Stand, Erkennung ungeplanter Neustarts
- **Steuern:** WLAN (gesamt, 2,4 GHz, 5 GHz), Mobildaten, SIM-Wahl, Verbindungsneustart, Reboot, Speedtest
- **Für Automationen:** eigene Alarm-Topics, `agent_status` als MQTT Last Will
- **Schonend:** eine dauerhafte MQTT-Verbindung, Zwischenspeicher im RAM, keine Zusatzpakete für MQTT

## Voraussetzungen

| Was | Anforderung |
|---|---|
| Router | Teltonika RUTX50 |
| Firmware | getestet mit RutOS 00.07.25.2 bis 00.07.26 |
| Software auf dem Router | Python 3 (auf dem Testgerät vorhanden) |
| Zugang | SSH als `root` |
| Zum Paketbau | macOS oder Linux |
| Broker | beliebiger MQTT-Broker im Netz; für das GUI allein nicht nötig |

Andere Modelle und Firmware-Stände sind ungetestet. `probe.sh` prüft auf dem Router, ob die erwarteten Schnittstellen vorhanden sind, ohne Einstellungen zu ändern.

## Schnellstart

`192.168.1.1` steht für die Adresse deines Routers.

1. **Paket bauen**

   ```sh
   git clone https://github.com/bertel2020/rut-agent.git
   cd rut-agent
   ./build-ipk.sh
   ```

2. **Auf den Router spielen**

   ```sh
   scp rut-agent_1.1.0_all.ipk root@192.168.1.1:/tmp/
   ssh root@192.168.1.1 opkg install /tmp/rut-agent_1.1.0_all.ipk
   ```

   Ohne Paket geht auch `ROUTER_HOST=192.168.1.1 ./install.sh`.

3. **GUI öffnen:** `http://192.168.1.1:8080/rut-agent/`, per HTTPS auf Port 8443 (selbstsigniertes Zertifikat des Routers). Anmeldung mit deinem RutOS-Benutzer.
4. **Broker eintragen:** im Reiter *Admin* Adresse und Zugangsdaten speichern, dann *Dienst neu starten*.

Tipp: Auf dem Handy über *Zum Home-Bildschirm* ablegen, dann startet das GUI wie eine App.

## Konfiguration

Im GUI unter *Admin* oder in `/etc/rut-agent.conf` ([Vorlage](files/etc/rut-agent.conf)). Änderungen wirken nach einem Neustart des Dienstes.

| Einstellung | Vorgabe | Bedeutung |
|---|---|---|
| `MQTT_ENABLED` | `1` | `0`: nur GUI, kein Broker |
| `MQTT_HOST`, `MQTT_PORT` | `192.168.1.10`, `1883` | Adresse des Brokers |
| `MQTT_USER`, `MQTT_PASS` | leer | Zugangsdaten |
| `MAC_IFACE` | `br-lan` | Interface für die gemeldete MAC-Adresse |
| `POLL_INTERVAL_SYSTEM` | `60` | Abruf der Systemwerte in Sekunden |
| `POLL_INTERVAL_DATAUSAGE` | `900` | Abruf des Datenverbrauchs |
| `WG_ENABLED`, `WG_INTERVAL` | `1`, `15` | WireGuard überwachen |
| `HANDSHAKE_TIMEOUT` | `180` | ab wann ein Peer als getrennt gilt |

## MQTT

Alle Topics liegen unter `service/router/`, Befehle unter `service/router/cmd/`. Die vollständige Liste steht in der **[Topic-Referenz](docs/topics.md)**.

```sh
# mitlesen
mosquitto_sub -h 192.168.1.10 -t 'service/router/#' -v
# WLAN ausschalten (nie retained senden)
mosquitto_pub -h 192.168.1.10 -t service/router/cmd/wifi -m 0
```

Beispiel für Home Assistant (`configuration.yaml`):

```yaml
mqtt:
  sensor:
    - name: "Router Signal"
      state_topic: "service/router/system"
      value_template: "{{ value_json.signal_dbm }}"
      unit_of_measurement: "dBm"
      device_class: signal_strength
      availability_topic: "service/router/agent_status"
  switch:
    - name: "Router WLAN"
      command_topic: "service/router/cmd/wifi"
      state_topic: "service/router/wifi_state"
      payload_on: "1"
      payload_off: "0"
```

## Sicherheit und Datenschutz

Für das **eigene, vertrauenswürdige LAN** gedacht. Die Ports 8080/8443 und den Broker nicht ins Internet stellen.

- Wer auf dem Broker in `service/router/cmd/#` schreiben darf, kann den Router schalten und neu starten. Den Broker mit Passwort und ACL absichern.
- MQTT läuft unverschlüsselt (kein TLS); das Broker-Passwort ist auf dem Router in der Prozessliste sichtbar.
- Das GUI ist auch per HTTP erreichbar; zum Anmelden HTTPS nutzen.
- Schreibende GUI-Aktionen verlangen die RutOS-Gruppe `root` oder `admin`.
- Die MQTT-Daten enthalten Standort, IMEI und Namen der WLAN-Geräte.
- Nichts geht an Dritte. Nur der Speedtest (auf Knopfdruck) und der Link zu OpenStreetMap führen ins Internet.

## Firmware-Updates

Die Installation trägt ihre Dateien in `/etc/sysupgrade.conf` ein. Ein Update mit *Keep Settings* übersteht der Agent damit; per Paket installiert, stellt RutOS auch den opkg-Eintrag wieder her. Ohne *Keep Settings* das Paket neu installieren.

## Fehlerbehebung

| Problem | Was hilft |
|---|---|
| Badge „Dienst reagiert nicht“ | `ssh root@192.168.1.1 /etc/init.d/rut-agent restart`, Meldungen unter *Admin → Logs* oder mit `logread` ansehen |
| Nichts kommt am Broker an | `MQTT_ENABLED`, Adresse und Zugangsdaten prüfen, Dienst neu starten |
| Kein Kontingent sichtbar | In RutOS ist für die SIM kein Datenlimit eingerichtet |
| Verbrauch zeigt „keine Daten“ | Ersten Abruf abwarten (bis 15 Minuten) |
| Zertifikatswarnung bei HTTPS | Normal: selbstsigniertes Zertifikat des Routers |
| WireGuard-Werte springen | RutOS meldet WireGuard zusätzlich selbst; eine Quelle abschalten |

## Deinstallieren

```sh
ssh root@192.168.1.1 opkg remove rut-agent
```

Nach Installation per Skript: `./uninstall.sh` (mit `--purge` samt Konfiguration).

## Mitwirken

Fehler und Ideen gern als [Issue](https://github.com/bertel2020/rut-agent/issues), am besten mit Router-Modell, Firmware-Stand und den Log-Zeilen. Seriennummern, IMEI, MAC-Adressen und Standort vorher schwärzen. Berichte von anderen Teltonika-Modellen sind besonders willkommen.

## Mehr

- [Topic-Referenz](docs/topics.md)
- [Technische Notizen](docs/technik.md)
- [Änderungsverlauf](CHANGELOG.md)

## Haftungsausschluss

Ein privates, kostenloses Hobbyprojekt ohne Gewähr; Benutzung auf eigene Gefahr. Der Agent ändert Einstellungen am Router (etwa WLAN und Mobildaten). Er ist inoffiziell und steht in keiner Verbindung zu Teltonika; Teltonika, RUTX und RutOS sind Marken ihrer Inhaber.

## Lizenz

[MIT](LICENSE) · Copyright 2026 bertel2020
