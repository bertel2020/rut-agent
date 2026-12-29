<p align="center">
  <img src="files/www/rut-agent/logo.svg" alt="RUT-Agent Logo" width="128" height="128">
</p>

<h1 align="center">RUT-Agent</h1>

[English](README.en.md)

MQTT-Telemetrie, Steuerung und ein eigenes Web-GUI für den Teltonika RUTX50.
Der Dienst läuft **direkt auf dem Router**: kein Cloud-Dienst, kein zweiter
Rechner, der den Router per SSH oder Modbus abfragt. Entstanden für ein
Wohnmobil, nutzbar überall, wo ein RUTX50 seine Werte an einen lokalen
MQTT-Broker liefern soll.

> Privates Hobbyprojekt, nicht von Teltonika und nicht mit Teltonika
> verbunden. Benutzung auf eigene Gefahr.

## Funktionen

- **Status:** Signal, Mobilfunkzellen, Temperatur, SIM, Datenverbrauch und
  Kontingent, GPS-Position, Multi-WAN, WLAN-Clients, WireGuard, Auslastung,
  Firmware-Stand
- **Alarme:** eigene Topics bei Wechsel von Signalstufe, GPS-Fix, WAN-Quelle,
  WireGuard und Auslastung
- **Steuerung:** WLAN (gesamt, 2,4 GHz, 5 GHz), Mobildaten, SIM-Wahl,
  Verbindungsneustart, Reboot, Speedtest
- **Web-GUI:** Status, Steuerung und Admin, Anmeldung mit dem RutOS-Login,
  funktioniert ohne Internet (nur auf Deutsch)

## Voraussetzungen

- Teltonika RUTX50; getestet mit RutOS 00.07.25.2 bis 00.07.26
- Python 3 auf dem Router (auf dem Testgerät vorhanden)
- Ein MQTT-Broker im Netz (für das GUI allein nicht nötig)
- SSH-Zugang als `root`; zum Paketbau ein Rechner mit macOS oder Linux

Andere Modelle und Firmware-Stände sind ungetestet. `probe.sh` prüft auf dem
Router, rein lesend, ob die erwarteten Schnittstellen vorhanden sind.

## Installation

Paket bauen und auf den Router spielen (`192.168.1.1` ggf. ersetzen):

```sh
./build-ipk.sh
scp rut-agent_1.1.0_all.ipk root@192.168.1.1:/tmp/
ssh root@192.168.1.1 opkg install /tmp/rut-agent_1.1.0_all.ipk
```

Alternativ ohne Paket: `ROUTER_HOST=192.168.1.1 ./install.sh`

## Einrichtung

1. `http://192.168.1.1:8080/rut-agent/` öffnen (oder per HTTPS auf Port 8443,
   mit dem selbstsignierten Zertifikat des Routers).
2. Mit dem RutOS-Benutzer anmelden.
3. Im Reiter *Admin* Adresse und Zugangsdaten des Brokers eintragen und den
   Dienst neu starten.

Alle Einstellungen stehen in `/etc/rut-agent.conf`, kommentiert in der
[Vorlage](files/etc/rut-agent.conf).

## MQTT

Alle Topics liegen unter `service/router/`, Befehle unter
`service/router/cmd/`. Siehe [Topic-Referenz](docs/topics.md).

## Sicherheit

Für das **eigene, vertrauenswürdige LAN** gedacht. Den Router-Port 8080/8443
und den Broker nicht ins Internet stellen.

- Wer auf dem Broker in `service/router/cmd/#` schreiben darf, kann den Router
  schalten und neu starten. Broker mit Passwort und ACL absichern.
- MQTT läuft unverschlüsselt (kein TLS); das Broker-Passwort ist auf dem
  Router in der Prozessliste sichtbar.
- Das GUI ist auch per HTTP erreichbar; für die Anmeldung HTTPS nutzen.
- Schreibende GUI-Aktionen verlangen die RutOS-Gruppe `root` oder `admin`.
- MQTT-Daten enthalten Standort, IMEI und Namen der WLAN-Geräte.

## Firmware-Updates

Die Installation trägt ihre Dateien in `/etc/sysupgrade.conf` ein. Ein Update
mit *Keep Settings* übersteht der Agent damit; per Paket installiert, stellt
RutOS auch den opkg-Eintrag wieder her. Ohne *Keep Settings* das Paket neu
installieren.

## Deinstallieren

```sh
ssh root@192.168.1.1 opkg remove rut-agent
```

Nach Installation per Skript: `./uninstall.sh` (mit `--purge` samt
Konfiguration).

## Mehr

- [Technische Notizen](docs/technik.md) – Eigenheiten von RutOS und Aufbau
- [Änderungsverlauf](CHANGELOG.md)

## Unterstützen

Ein kostenloses Hobbyprojekt. Wer mag:

[Buy Me a Coffee](https://buymeacoffee.com/bertel2020) ·
[Ko-fi](https://ko-fi.com/bertel2020) ·
[PayPal](https://paypal.me/RobertoMartins)

## Lizenz

[MIT](LICENSE)
