# Änderungsverlauf

[English](CHANGELOG.en.md)

## 1.1.0

- **Erste öffentliche Version**
  - Funktionsumfang wie 1.0.46
  - Neutrale Vorgaben: Router `192.168.1.1` in den Skripten, Broker
    `192.168.1.10` in der Konfigurationsvorlage
  - Neue Doku, MIT-Lizenz
- **MQTT**
  - Retained Befehle werden ignoriert (keine Neustart-Schleife durch ein
    gespeichertes `reboot`)
  - Benutzer und Passwort mit Leerzeichen funktionieren und stehen nicht mehr
    in der Prozessliste
  - Eine stumme Broker-Verbindung wird erkannt und neu aufgebaut; ein
    abgelehntes Abo erscheint im Log
- **Mobildaten**
  - Lassen sich auch mit SIM 2 wieder einschalten; AUS schaltet jetzt beide
    SIM-Slots ab
- **Einstellungen und GUI**
  - Gespeicherte Werte werden sofort richtig angezeigt und nicht mehr beim
    nächsten Speichern zurückgesetzt
  - Ungültige Zahlen werden abgelehnt bzw. beim Start durch Vorgaben ersetzt
  - „Abmelden“ beendet die Sitzung auf dem Router, auch für die
    RutOS-Oberfläche
  - Mehrfaches „Dienst neu starten“ stoppt den Dienst nicht mehr dauerhaft
- **Sicherheit und Paket**
  - `probe.sh` gibt Schlüssel, Passwörter und PINs nur noch als `***` aus
  - Der Cache-Ordner wird nur vom Dienst angelegt, Symlinks darin werden nicht
    befolgt
  - Dateien im `.ipk` gehören root
