#!/usr/local/usr/bin/python3
# multiwan_status.py - fasst 'ubus call mwan3 status' (WAN-Failover/
# Balancing, live gefunden per 'ubus -v list mwan3') zu einer flachen
# Liste zusammen. Dieselbe Begruendung wie mobile_status.py: das
# Original ist ein Objekt mit dynamischen Interface-Namen als Schluessel
# plus verschachtelten policies[]/track_ip[] - in POSIX-sh/sed nicht mehr
# robust genug auslesbar.
#
# "type" (wireless/mobile/ethernet) steht nicht direkt in mwan3 status -
# hier aus 'network.interface.<name> status' (device-Name/proto)
# abgeleitet, dieselbe Heuristik wie an anderer Stelle im Projekt
# (wlan*-Geraet = wireless, proto=wwan/Name startet mit "mob" = mobile,
# sonst ethernet).
#
# "traffic_percent" kommt aus der 'mwan_default'-Policy (die Policy, die
# mwan3.default_rule.use_policy in uci referenziert - live geprueft,
# siehe docs/technik.md) - RutOS' eigene "Network traffic distribution"-Spalte
# zeigt vermutlich denselben Wert.
#
# "primary" (zusaetzliches Top-Level-Feld, fuer rut-agent.sh's
# Failover-Alert/-Verlauf, siehe dort): das "up"-Interface mit dem
# hoechsten traffic_percent, ersatzweise (falls kein Interface
# traffic_percent kennt) einfach das erste "up"-Interface - mwan3 selbst
# liefert kein explizites "das hier ist gerade die aktive Quelle"-Feld,
# das ist die beste verfuegbare Naeherung daraus. null, wenn KEIN
# Interface up ist (totaler WAN-Ausfall).
import json
import subprocess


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


def iface_type(name):
    status = ubus_call(f"network.interface.{name}", "status") or {}
    device = status.get("l3_device") or status.get("device") or ""
    proto = status.get("proto") or ""
    if proto == "wwan" or name.startswith("mob"):
        return "mobile"
    if device.startswith("wlan"):
        return "wireless"
    if device:
        return "ethernet"
    return "unknown"


def main():
    status = ubus_call("mwan3", "status") or {}
    ifaces = status.get("interfaces") or {}
    policy_pct = {}
    mwan_default = (((status.get("policies") or {}).get("ipv4") or {})
                     .get("mwan_default") or [])
    for m in mwan_default:
        if m.get("interface"):
            policy_pct[m["interface"]] = m.get("percent")

    result = []
    for name, info in ifaces.items():
        result.append({
            "name": name,
            "type": iface_type(name),
            "status": info.get("status"),
            "up": bool(info.get("up")),
            "enabled": bool(info.get("enabled")),
            "uptime_s": info.get("uptime"),
            "traffic_percent": policy_pct.get(name),
            "track_ip": [
                {"ip": t.get("ip"), "status": t.get("status")}
                for t in (info.get("track_ip") or [])
            ],
        })
    primary = None
    best_pct = -1
    for entry in result:
        if not entry["up"]:
            continue
        pct = entry["traffic_percent"] or 0
        if pct > best_pct:
            best_pct = pct
            primary = entry["name"]

    print(json.dumps({"interfaces": result, "primary": primary}, separators=(",", ":")))


if __name__ == "__main__":
    main()
