#!/usr/local/usr/bin/python3
# resources_status.py - liest 'ubus call system info' (Load/RAM) + die
# beschreibbare Overlay-Partition (os.statvfs, gleiche UBI-Volume wie
# /etc und /usr/local - hier liegt auch rut-agent selbst drauf) und gibt
# eine flache JSON-Zusammenfassung auf stdout aus.
#
# Python statt sed: 'ubus call system info' verschachtelt "total"/"free"
# gleich ZWEIMAL (einmal in "memory", einmal in "swap") - ein simpler
# 'sed s/.*"total":\([0-9]*\).*/'-Ansatz (Greedy-Match) wuerde durch die
# Verschachtelung versehentlich swap.total statt memory.total liefern,
# live vor dem Einbau als Fallstrick erkannt. Dieselbe Begruendung wie
# mobile_status.py fuer verschachteltes ubus-JSON.
#
# "load" sind die drei Linux-Load-Averages, aber um 65536 skaliert
# (Kernel-Konvention) - live anhand plausibler Werte bestaetigt
# (28288/65536 ~ 0.43 passte zu einem ruhigen System).
#
# "cpu_cores" kommt aus /proc/cpuinfo (auf dem RUTX50 live 4 Kerne
# bestaetigt) und dient nur dazu, die Load-Werte im GUI als Balken
# (Prozent der Gesamt-Rechenleistung) darstellen zu koennen.
#
# Optionales argv[1]: Pfad zu einer Ringpuffer-Verlaufsdatei (JSON-Array
# der letzten HIST_MAX Snapshots). Wird vom laufenden Daemon gepflegt -
# also UNABHAENGIG davon, ob gerade ein Browser offen ist - damit das
# GUI beim Oeffnen sofort einen Verlauf fuer die Sparklines hat, statt
# bei Null anzufangen. Bewusst NICHT ueber MQTT gebroadcastet (nur lokale
# Cache-Datei, siehe rut-agent.sh's publish_resources()) - waere unnoetiger
# Broker-Traffic fuer einen Wert, den nur die eigene GUI braucht.
import json
import os
import subprocess
import sys
import time

# 60 Samples * POLL_INTERVAL_SYSTEM (Default jetzt 60s, siehe
# /etc/rut-agent.conf) = 1 Stunde sichtbarer Verlauf im GUI. Haengt
# bewusst nicht dynamisch von POLL_INTERVAL_SYSTEM ab (waere ein
# weiterer Parameter durchzureichen) - bei einem geaenderten Intervall
# hier den Wert einfach mit anpassen.
HIST_MAX = 60


def update_history(path, sample):
	try:
		with open(path) as f:
			hist = json.load(f)
		if not isinstance(hist, list):
			hist = []
	except Exception:
		hist = []
	hist.append(sample)
	hist = hist[-HIST_MAX:]
	try:
		# Fuehrender Punkt: passt zum ".tmp.*"-Ausschlussmuster, das
		# rut-agent-api's do_status() beim Cache-Verzeichnis-Scan schon
		# fuer die eigenen Temp-Dateien nutzt (dasselbe Muster, damit
		# dieser kurzlebige Temp-Name nicht versehentlich als eigener
		# Status-Topic im GUI auftaucht).
		d = os.path.dirname(path) or "."
		tmp = os.path.join(d, f".tmp.{os.getpid()}.{os.path.basename(path)}")
		with open(tmp, "w") as f:
			json.dump(hist, f)
		os.replace(tmp, path)
	except OSError:
		pass


def main():
	try:
		raw = subprocess.run(
			["ubus", "-S", "call", "system", "info"],
			capture_output=True, text=True, timeout=5,
		).stdout
		info = json.loads(raw) if raw else {}
	except Exception:
		info = {}

	load = info.get("load") or []
	mem = info.get("memory") or {}

	def load_at(i):
		return round(load[i] / 65536, 2) if len(load) > i and load[i] is not None else None

	try:
		with open("/proc/cpuinfo") as f:
			cpu_cores = sum(1 for line in f if line.startswith("processor")) or None
	except OSError:
		cpu_cores = None

	out = {
		"load_1m": load_at(0),
		"load_5m": load_at(1),
		"load_15m": load_at(2),
		"cpu_cores": cpu_cores,
		"mem_total_bytes": mem.get("total"),
		"mem_free_bytes": mem.get("free"),
		"mem_available_bytes": mem.get("available"),
		"mem_cached_bytes": mem.get("cached"),
	}

	try:
		st = os.statvfs("/overlay")
		total = st.f_blocks * st.f_frsize
		free = st.f_bfree * st.f_frsize
		used = total - free
		out["storage_total_bytes"] = total
		out["storage_used_bytes"] = used
		out["storage_percent"] = round(used * 100 / total, 1) if total else None
	except OSError:
		out["storage_total_bytes"] = None
		out["storage_used_bytes"] = None
		out["storage_percent"] = None

	if len(sys.argv) > 1 and sys.argv[1]:
		update_history(sys.argv[1], {**out, "t": int(time.time())})

	print(json.dumps(out, separators=(",", ":")))


if __name__ == "__main__":
	main()
