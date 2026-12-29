#!/usr/local/usr/bin/python3
# mobile_status.py - liest 'ubus call gsm.modem<N> info' aus und gibt eine
# schlanke, fuers MQTT-Topic service/router/mobile_connection geeignete
# JSON-Zusammenfassung auf stdout aus (ein Aufruf, kompakt). Das
# Original ist stark verschachtelt (cell_info[]/ca_info[]/
# sim_config_list[]/...) - in POSIX-sh/sed laesst sich das nicht robust
# genug auslesen, daher hier Python3 (schon vorinstalliert, siehe
# common.sh/mqtt_pub.py) statt weiterer sed-Kaskaden.
#
# Live am RUTX50 gefunden (2026-09-20): dieselbe Quelle, die auch RutOS'
# eigene Seite "Network > Mobile > Connection Status" anzeigt. Das
# ubus-Objekt heisst 'gsm.modem0' (ein physisches Modem mit zwei
# SIM-Slots ueber sim_switch, nicht zwei ubus-Objekte) - hier trotzdem
# per 'ubus list' ermittelt statt hartkodiert, falls ein anderes
# Geraetemodell mehrere physische Modems hat.
#
# Bewusst NICHT mit ausgegeben: IMEI/IMSI/ICCID/PIN-Status/
# SIM-Slot-Konfiguration - das sind Identitaets-/Sicherheitsdaten, keine
# "Verbindungsstatus"-Werte, und gehoeren nicht auf den MQTT-Bus.
import json
import subprocess
import sys


def ubus_call(obj, method):
    try:
        out = subprocess.run(
            ["ubus", "-S", "call", obj, method],
            capture_output=True, text=True, timeout=10,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    if out.returncode != 0 or not out.stdout.strip():
        return None
    try:
        return json.loads(out.stdout)
    except ValueError:
        return None


def find_modem_objects():
    try:
        out = subprocess.run(["ubus", "list"], capture_output=True, text=True, timeout=10)
    except (OSError, subprocess.SubprocessError):
        return []
    if out.returncode != 0:
        return []
    return sorted(
        line.strip() for line in out.stdout.splitlines()
        if line.strip().startswith("gsm.modem")
    )


def summarize(info):
    cache = info.get("cache") or {}
    cells = []
    for c in cache.get("cell_info") or []:
        cells.append({
            "mcc": c.get("mcc"),
            "mnc": c.get("mnc"),
            "cell_id": c.get("cellid"),
            "tac": c.get("tac"),
            "band": c.get("band_str"),
            "rsrp": c.get("rsrp"),
            "rsrq": c.get("rsrq"),
            "sinr": c.get("sinr"),
        })
    temp = cache.get("temperature")
    return {
        "modem_name": info.get("name"),
        "modem_state": info.get("state"),
        "provider_name": cache.get("provider_name"),
        "operator": (cache.get("operator") or "").strip(),
        "reg_status": cache.get("reg_stat_str"),
        "net_mode": cache.get("net_mode_str"),
        "service_mode": cache.get("service_mode_str"),
        "band": cache.get("band_str"),
        "rsrp": cache.get("rsrp_value"),
        "rsrq": cache.get("rsrq_value"),
        "sinr": cache.get("sinr_value"),
        "rssi": cache.get("rssi_value"),
        "signal_quality_pct": cache.get("signal_quality_value"),
        "temperature_c": (temp / 10.0) if isinstance(temp, (int, float)) else None,
        "tac": cache.get("reg_tac"),
        "cell_id": cache.get("reg_ci"),
        "volte_ready": cache.get("volte_ready"),
        "cells": cells,
    }


def main():
    modems = find_modem_objects()
    if not modems:
        print("{}")
        return 1
    info = ubus_call(modems[0], "info")
    if not info:
        print("{}")
        return 1
    print(json.dumps(summarize(info), separators=(",", ":")))
    return 0


if __name__ == "__main__":
    sys.exit(main())
