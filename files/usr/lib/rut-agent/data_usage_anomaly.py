#!/usr/local/usr/bin/python3
# data_usage_anomaly.py <state_path> <sim1_today_bytes|null> <sim2_today_bytes|null>
#
# Vergleicht den bisherigen Tagesverbrauch (rx+tx seit Mitternacht, aus
# rut-agent.sh's today_total_bytes()) gegen den Durchschnitt der letzten
# HISTORY_DAYS abgeschlossenen Tage - andere Qualitaet als der
# bestehende quota_alert (der nur bei einem in RutOS KONFIGURIERTEN
# Limit greift, 80%/95% davon). Viele SIM-Vertraege haben gar kein
# Limit hinterlegt - ohne dieses Skript gaebe es dann ueberhaupt kein
# Signal fuer "heute laeuft ungewoehnlich viel Datenverbrauch".
#
# Haelt selbst eine kleine Tages-Historie (State-Datei unter $CACHE_DIR,
# tmpfs, kein Flash-Verschleiss) - bei einem Datumswechsel (Vergleich
# gegen die Router-Systemzeit, wie an anderen Stellen in diesem Projekt
# schon vorausgesetzt, z.B. reset_time_str/start_time_str aus RutOS'
# eigenem quota_limit-ubus-Objekt) wird der zuletzt bekannte Tageswert
# als abgeschlossener Tag uebernommen - NICHT der gerade erst
# angefangene neue Tag. Alert wird published, sobald der laufende
# Tageswert das ANOMALY_MULTIPLIER-fache des Durchschnitts uebersteigt -
# danach hoechstens einmal pro Tag (State-Flag pro SIM), nicht bei jedem
# Poll erneut.
import json
import os
import sys
from datetime import datetime

HISTORY_DAYS = 7
MAX_HISTORY = 14
ANOMALY_MULTIPLIER = 2.0
MIN_HISTORY_FOR_BASELINE = 3


def write_json_atomic(path, data):
    try:
        d = os.path.dirname(path) or "."
        tmp = os.path.join(d, f".tmp.{os.getpid()}.{os.path.basename(path)}")
        with open(tmp, "w") as f:
            json.dump(data, f)
        os.replace(tmp, path)
    except OSError:
        pass


def check_sim(state, key, today_bytes, today_date):
    sim_state = state.setdefault(key, {"history": [], "last_date": None, "last_value": None, "alerted_date": None})

    # Datumswechsel seit dem letzten Poll: den zuletzt bekannten
    # Tageswert (vom VORHERIGEN Tag) als abgeschlossen in die Historie
    # uebernehmen.
    if sim_state["last_date"] and sim_state["last_date"] != today_date and sim_state["last_value"] is not None:
        sim_state["history"].append({"date": sim_state["last_date"], "total_bytes": sim_state["last_value"]})
        sim_state["history"] = sim_state["history"][-MAX_HISTORY:]

    sim_state["last_date"] = today_date
    if today_bytes is not None:
        sim_state["last_value"] = today_bytes

    if today_bytes is None:
        return None

    recent = [h["total_bytes"] for h in sim_state["history"][-HISTORY_DAYS:]]
    if len(recent) < MIN_HISTORY_FOR_BASELINE:
        return None

    baseline = sum(recent) / len(recent)
    is_anomaly = baseline > 0 and today_bytes > baseline * ANOMALY_MULTIPLIER

    result = None
    if is_anomaly and sim_state.get("alerted_date") != today_date:
        sim_state["alerted_date"] = today_date
        result = {"today_bytes": today_bytes, "baseline_bytes": round(baseline)}
    elif not is_anomaly:
        sim_state["alerted_date"] = None

    return result


def main():
    if len(sys.argv) < 4:
        return
    state_path = sys.argv[1]
    today_date = datetime.now().strftime("%Y-%m-%d")

    def parse_bytes(s):
        try:
            return int(s)
        except (TypeError, ValueError):
            return None

    sim1_bytes = parse_bytes(sys.argv[2])
    sim2_bytes = parse_bytes(sys.argv[3])

    try:
        with open(state_path) as f:
            state = json.load(f)
        if not isinstance(state, dict):
            state = {}
    except Exception:
        state = {}

    result = {
        "sim1": check_sim(state, "sim1", sim1_bytes, today_date),
        "sim2": check_sim(state, "sim2", sim2_bytes, today_date),
    }

    write_json_atomic(state_path, state)
    print(json.dumps(result, separators=(",", ":")))


if __name__ == "__main__":
    main()
