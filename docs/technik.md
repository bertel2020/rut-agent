# Technische Notizen

Am RUTX50 ermittelt (RutOS 00.07.25.2 bis 00.07.26).

## Aufbau

| Datei unter `files/` | Aufgabe |
|---|---|
| `etc/init.d/rut-agent` | procd-Dienst |
| `etc/rut-agent.conf` | Konfigurationsvorlage |
| `usr/bin/rut-agent.sh` | Daemon: Abrufschleife und Befehlsempfang |
| `usr/lib/rut-agent/common.sh` | gemeinsame Funktionen für Daemon und GUI-Backend |
| `usr/lib/rut-agent/mqtt_*.py` | MQTT-Client (nur Standardbibliothek) |
| `www/rut-agent/` | GUI (HTML/CSS/JS ohne Build-Schritt) |
| `www/cgi-bin/rut-agent-api` | GUI-Backend (CGI) |

## Beschreibbare Pfade

`/` ist ein schreibgeschütztes squashfs; dauerhaft beschreibbar sind nur `/etc`
und `/usr/local`. Programme liegen deshalb unter `/usr/local/usr/…`, das GUI
unter `/usr/local/www` mit eigener `uhttpd`-Instanz (Ports 8080 und 8443). Die
Weboberfläche des Routers bleibt unberührt. Der Zwischenspeicher liegt im RAM
(`/tmp/rut-agent-cache`), das schont den Flash.

## Datenquellen

`gsmctl`, `ubus` (u. a. `gsm.modem0`, `mdcollect`, `quota_limit.*`, `gpsd`,
`mwan3`, `hostapd.*`, `connchecker`, `rut_fota`), `uci`, `wg`, `/proc`.

## MQTT ohne mosquitto-client

RutOS bietet `mosquitto_pub`/`mosquitto_sub` in keinem Paket-Feed an. Deshalb
bringt der Agent einen kleinen MQTT-3.1.1-Client mit (QoS 0, ohne TLS).
`mqtt_pubd.py` hält eine dauerhafte Verbindung; Nachrichten warten als Dateien
in `pubq/`, bis der Broker erreichbar ist.

## Rechte im GUI

`uhttpd` führt das CGI unprivilegiert aus. Die Anmeldung läuft über
`ubus call session login`, also mit den RutOS-Konten. Root-Aktionen führt das
CGI nicht selbst aus: Es legt eine Kommandodatei in `cmd/` ab (nur für
`uhttpd` beschreibbar), die der Daemon innerhalb weniger Sekunden abholt und
gegen eine feste Liste prüft. Die Sitzungs-ID steht nie in einer URL; eigene
HTTP-Header reicht dieses `uhttpd` nicht an CGI-Skripte durch, daher POST.

Einen Menüpunkt in der RutOS-Oberfläche gibt es nicht: Er bräuchte eine
kompilierte Komponente in Teltonikas internem Frontend-Format.

## procd beendet den Dienst nicht zuverlässig

Auf diesem Gerät liefert `ubus call service delete` Erfolg, lässt die Prozesse
aber laufen. Das Init-Skript beendet sie deshalb selbst (`stop_service`).

## WireGuard

Der Agent liest `wg show all dump`. Ist zusätzlich die RutOS-eigene
WireGuard-Meldung unter *Data to Server* aktiv, schreiben zwei Quellen dasselbe
Topic; dann eine davon abschalten (`WG_ENABLED=0`).

## Paket bauen

`build-ipk.sh [version]` braucht `ar`, `tar` und `gzip`, läuft also auf macOS
oder Linux, nicht auf dem Router. `/etc/rut-agent.conf` ist als `conffile`
markiert. `postinst` legt eine Kopie des Pakets in `/etc/backup_packages/` ab,
damit RutOS es nach einem Firmware-Update selbst wieder installiert; dafür muss
die `.ipk` aus `/tmp` installiert werden.
