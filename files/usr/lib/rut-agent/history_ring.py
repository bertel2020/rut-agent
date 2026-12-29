#!/usr/local/usr/bin/python3
# history_ring.py <path> <max_entries> <json-object> - haengt ein
# JSON-Objekt (+ "t": Unix-Timestamp) an einen Ringpuffer (JSON-Array)
# unter <path> an, kappt auf die letzten <max_entries> Eintraege.
#
# Generischer Baustein fuer Verlaufsdaten, die (anders als
# service/router/resources, siehe resources_status.py) nicht schon in
# Python berechnet werden - z.B. Signal aus rut-agent.sh selbst
# (gsmctl, kein ubus/Python-Aufruf). Liegt unter $CACHE_DIR, also
# tmpfs/RAM (kein Flash-Verschleiss, siehe docs/technik.md). Atomarer Write wie
# andernorts im Projekt ueblich (Temp-Datei mit fuehrendem Punkt, damit
# rut-agent-api's do_status() sie beim Cache-Scan ignoriert + os.replace).
import json
import os
import sys
import time


def main():
	if len(sys.argv) < 4:
		return
	path, max_entries_s, raw_obj = sys.argv[1], sys.argv[2], sys.argv[3]
	try:
		max_entries = int(max_entries_s)
		sample = json.loads(raw_obj)
	except ValueError:
		return

	sample["t"] = int(time.time())

	try:
		with open(path) as f:
			hist = json.load(f)
		if not isinstance(hist, list):
			hist = []
	except Exception:
		hist = []

	hist.append(sample)
	hist = hist[-max_entries:]

	try:
		d = os.path.dirname(path) or "."
		tmp = os.path.join(d, f".tmp.{os.getpid()}.{os.path.basename(path)}")
		with open(tmp, "w") as f:
			json.dump(hist, f)
		os.replace(tmp, path)
	except OSError:
		pass


if __name__ == "__main__":
	main()
