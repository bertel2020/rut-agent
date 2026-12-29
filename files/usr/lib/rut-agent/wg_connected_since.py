#!/usr/local/usr/bin/python3
# wg_connected_since.py <state_path> <peers_json_array>
#
# WireGuard ist UDP/verbindungslos - "wg show ... dump" kennt nur den
# letzten Handshake, keinen Verbindungsbeginn. Um trotzdem ein "seit
# wann verbunden" im GUI anzeigen zu koennen, merkt sich dieses Skript
# selbst pro Peer (Public Key) den Zeitpunkt, an dem "connected" zuerst
# true wurde, und haelt das, solange der Peer verbunden bleibt (State-
# Datei unter $CACHE_DIR, also tmpfs/RAM - kein Flash-Verschleiss).
# Genauigkeit ist auf WG_INTERVAL (Poll-Abstand) beschraenkt, das reicht
# fuer eine GUI-Anzeige.
#
# Nimmt das von rut-agent.sh (awk) gebaute Peers-Array entgegen, gibt
# dasselbe Array mit zusaetzlichem Feld "connected_since_ts" pro Peer
# zurueck (null wenn nicht verbunden oder kein public_key vorhanden).
import json
import os
import sys
import time


def main():
	if len(sys.argv) < 3:
		return
	state_path, raw_peers = sys.argv[1], sys.argv[2]
	try:
		peers = json.loads(raw_peers)
	except ValueError:
		return
	if not isinstance(peers, list):
		return

	now = int(time.time())
	try:
		with open(state_path) as f:
			state = json.load(f)
		if not isinstance(state, dict):
			state = {}
	except Exception:
		state = {}

	seen_keys = set()
	for p in peers:
		pk = p.get("public_key")
		if not pk:
			p["connected_since_ts"] = None
			continue
		seen_keys.add(pk)
		if p.get("connected"):
			if pk not in state:
				state[pk] = now
			p["connected_since_ts"] = state[pk]
		else:
			state.pop(pk, None)
			p["connected_since_ts"] = None

	# Peers, die nicht mehr in der aktuellen Liste sind (z.B. entfernt),
	# auch aus dem State aufraeumen statt sie ewig mitzuschleppen.
	for pk in list(state):
		if pk not in seen_keys:
			state.pop(pk, None)

	try:
		d = os.path.dirname(state_path) or "."
		tmp = os.path.join(d, f".tmp.{os.getpid()}.{os.path.basename(state_path)}")
		with open(tmp, "w") as f:
			json.dump(state, f)
		os.replace(tmp, state_path)
	except OSError:
		pass

	print(json.dumps(peers))


if __name__ == "__main__":
	main()
