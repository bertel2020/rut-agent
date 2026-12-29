#!/usr/local/usr/bin/python3
# wifi_clients.py - listet aktuell verbundene WLAN-Clients ueber ALLE
# gerade aktiven hostapd-ubus-Objekte (live gefunden: pro tatsaechlich
# sendender SSID/Radio-Kombination existiert ein eigenes 'hostapd.<if>'-
# Objekt, z.B. nur 'hostapd.wlan0-1' solange nur eine der drei
# konfigurierten SSIDs aktiv ist - dynamisch per 'ubus list' ermittelt,
# nicht hartkodiert).
#
# SSID je Client kommt aus 'ubus call network.wireless status' (radio ->
# interfaces[] -> ifname/config.ssid), gegen den ifname aus dem
# hostapd-Objektnamen gemappt.
#
# Bewusst NUR die gut dokumentierten, ueber OpenWrt-hostapd-Implemen-
# tierungen hinweg stabilen Felder ("signal", "connected_time") - andere
# Felder wie rx_rate/tx_rate haben je nach hostapd-Version unklare
# Einheiten und wurden hier nicht ungeprueft uebernommen (am Geraet
# aktuell kein verbundener Client zum Gegenpruefen vorhanden).
#
# Optionale argv[1]/argv[2]: State- bzw. Verlaufsdatei fuers Erkennen
# von Verbindungs-/Trennungs-Events (Diff gegen die zuletzt gesehene
# MAC-Menge) - gleiches Prinzip wie wg_connected_since.py (State-Datei)
# bzw. resources_status.py (Ringpuffer-Verlauf), hier aber beides in
# EINEM Skript, weil die Client-Liste ohnehin schon strukturiert in
# Python vorliegt (ein sed/awk-Diff auf dem JSON-Array waere unnoetig
# fehleranfaellig). NICHT ueber MQTT (wie die anderen *_history-Dateien),
# nur lokaler Cache, ein Eintrag PRO EVENT (nicht pro Poll).
#
# Zusaetzlich im Output: "static_hosts" - ALLE festen DHCP-Reservierungen
# (uci dhcp.@host[]), nicht nur die gerade verbundenen, je mit "connected"
# (Abgleich gegen die aktuell gesehenen hostapd-Clients). Fuer die separate
# "bekannte Geraete"-Kachel im GUI (Gegenstueck zur reinen "wer ist gerade
# da"-Liste in "clients").
import json
import os
import subprocess
import sys
import time

HIST_MAX = 30


def ubus_call(obj, method, params=None):
    cmd = ["ubus", "-S", "call", obj, method]
    if params is not None:
        cmd.append(json.dumps(params))
    try:
        out = subprocess.run(cmd, capture_output=True, text=True, timeout=10)
    except (OSError, subprocess.SubprocessError):
        return None
    if out.returncode != 0 or not out.stdout.strip():
        return None
    try:
        return json.loads(out.stdout)
    except ValueError:
        return None


def find_hostapd_objects():
    try:
        out = subprocess.run(["ubus", "list"], capture_output=True, text=True, timeout=10)
    except (OSError, subprocess.SubprocessError):
        return []
    if out.returncode != 0:
        return []
    return sorted(
        line.strip() for line in out.stdout.splitlines()
        if line.strip().startswith("hostapd.")
    )


def build_ssid_map():
    data = ubus_call("network.wireless", "status") or {}
    mapping = {}
    for radio in data.values():
        for iface in (radio.get("interfaces") or []):
            ifname = (iface.get("ifname") or "").strip()
            ssid = ((iface.get("config") or {}).get("ssid") or "").strip()
            if ifname:
                mapping[ifname] = ssid
    return mapping


# Namensaufloesung MAC -> Geraetename, zwei Quellen (statisch bevorzugt):
# 1. UCI dhcp.@host[]-Eintraege (feste DHCP-Reservierungen, "ubus call
#    uci get" statt 'uci show dhcp' geparst - liefert strukturiertes
#    JSON, kein sed/awk auf UCI-Text-Export noetig). Live am Geraet
#    bestaetigt: genau hier stehen sinnvolle Namen fuer Geraete,
#    die sonst nur als MAC auftauchen wuerden.
# 2. /tmp/dhcp.leases (dnsmasq, vom Client selbst beim DHCP-Request
#    gemeldeter Hostname) als Fallback fuer Geraete ohne feste
#    Reservierung - am Geraet aktuell leer (0 Bytes), aber schadet nicht
#    als Fallback fuer z.B. spaeter angeschlossene Laptops/Handys.
# uci_dhcp wird vom Aufrufer (main()) einmal geholt und hier sowie in
# build_static_hosts() wiederverwendet, statt zweimal per ubus abzufragen.
def build_host_name_map(uci_dhcp):
    names = {}
    try:
        with open("/tmp/dhcp.leases") as f:
            for line in f:
                fields = line.split()
                if len(fields) >= 4 and fields[1] and fields[3] not in ("", "*"):
                    names[fields[1].lower()] = fields[3]
    except OSError:
        pass

    for entry in (uci_dhcp.get("values") or {}).values():
        if entry.get(".type") != "host":
            continue
        mac = (entry.get("mac") or "").lower()
        name = (entry.get("name") or "").strip()
        if mac and name:
            names[mac] = name  # feste Reservierung ueberschreibt Lease-Hostname

    return names


# Alle festen DHCP-Reservierungen (nicht nur die gerade verbundenen) fuer
# die separate "bekannte Geraete"-Kachel im GUI - "connected" wird von
# main() nachgetragen (Abgleich gegen die aktuell gesehenen hostapd-
# Clients), hier nur die reinen UCI-Stammdaten.
def build_static_hosts(uci_dhcp):
    hosts = []
    for entry in (uci_dhcp.get("values") or {}).values():
        if entry.get(".type") != "host":
            continue
        mac = (entry.get("mac") or "").strip()
        name = (entry.get("name") or "").strip()
        ip = (entry.get("ip") or "").strip()
        if mac and name:
            hosts.append({"mac": mac, "name": name, "ip": ip or None})
    return hosts


def write_json_atomic(path, data):
    try:
        d = os.path.dirname(path) or "."
        tmp = os.path.join(d, f".tmp.{os.getpid()}.{os.path.basename(path)}")
        with open(tmp, "w") as f:
            json.dump(data, f)
        os.replace(tmp, path)
    except OSError:
        pass


# $1=state_path (MAC -> {ssid,ifname} der zuletzt gesehenen Clients)
# $2=history_path (Ringpuffer der letzten HIST_MAX Verbindungs-/
# Trennungs-Events). UNSICHER/bewusst in Kauf genommen: der allererste
# Poll nach einem Dienst-/Router-Start hat noch keinen State - meldet
# dann einmalig alle GERADE verbundenen Clients als "joined" (kein
# Dauerzustand, dasselbe Verhalten wie beim Multi-WAN-Failover-Verlauf).
def update_client_history(state_path, history_path, current):
    try:
        with open(state_path) as f:
            prev = json.load(f)
        if not isinstance(prev, dict):
            prev = {}
    except Exception:
        prev = {}

    events = []
    for mac, info in current.items():
        if mac not in prev:
            events.append({"event": "joined", "mac": mac, "ssid": info["ssid"], "ifname": info["ifname"], "name": info.get("name")})
    for mac, info in prev.items():
        if mac not in current:
            events.append({"event": "left", "mac": mac, "ssid": info.get("ssid", ""), "ifname": info.get("ifname", ""), "name": info.get("name")})

    write_json_atomic(state_path, current)

    if not events or not history_path:
        return
    now = int(time.time())
    try:
        with open(history_path) as f:
            hist = json.load(f)
        if not isinstance(hist, list):
            hist = []
    except Exception:
        hist = []
    for e in events:
        e["t"] = now
        hist.append(e)
    write_json_atomic(history_path, hist[-HIST_MAX:])


def main():
    ssid_map = build_ssid_map()
    uci_dhcp = ubus_call("uci", "get", {"config": "dhcp"}) or {}
    name_map = build_host_name_map(uci_dhcp)
    static_hosts = build_static_hosts(uci_dhcp)
    clients = []
    current = {}
    for obj in find_hostapd_objects():
        ifname = obj.split(".", 1)[1] if "." in obj else obj
        data = ubus_call(obj, "get_clients") or {}
        ssid = ssid_map.get(ifname, "")
        for mac, info in (data.get("clients") or {}).items():
            name = name_map.get(mac.lower())
            clients.append({
                "mac": mac,
                "name": name,
                "ssid": ssid,
                "ifname": ifname,
                "signal_dbm": info.get("signal"),
                "connected_time_s": info.get("connected_time"),
            })
            current[mac] = {"ssid": ssid, "ifname": ifname, "name": name}

    connected_macs = {mac.lower() for mac in current}
    for host in static_hosts:
        host["connected"] = host["mac"].lower() in connected_macs
    static_hosts.sort(key=lambda h: h["name"].lower())

    state_path = sys.argv[1] if len(sys.argv) > 1 and sys.argv[1] else None
    history_path = sys.argv[2] if len(sys.argv) > 2 and sys.argv[2] else None
    if state_path:
        update_client_history(state_path, history_path, current)

    print(json.dumps(
        {"count": len(clients), "clients": clients, "static_hosts": static_hosts},
        separators=(",", ":"),
    ))


if __name__ == "__main__":
    main()
