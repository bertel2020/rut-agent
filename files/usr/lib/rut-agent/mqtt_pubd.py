#!/usr/local/usr/bin/python3
# mqtt_pubd.py - dauerhafter MQTT-Publisher fuer rut-agent (QoS 0, reine
# Standardbibliothek, gleiche Paket-Bausteine wie mqtt_pub.py).
#
# Warum: mqtt_pub() in common.sh startete fuer JEDE Nachricht einen neuen
# mqtt_pub.py-Prozess (Python-Start + TCP-Verbindung + CONNECT/DISCONNECT).
# Pro 30-s-Takt sind das rund 25 Nachrichten, also ~50 Verbindungen pro
# Minute zum Broker - das fuellt dessen Log binnen Minuten, und jede
# Nachricht kostete auf dem Router einen Python-Start.
#
# Wie: mqtt_pub() legt jede Nachricht als Datei in einer Warteschlange ab
# (SPOOL_DIR, nur root, 0700: keine fremd beschreibbaren Ablagen). Dieser Dienst haelt EINE Verbindung offen,
# liest die Warteschlange alle POLL_S Sekunden in Schreibreihenfolge
# (mtime in ns) und published jede Datei, erst danach wird sie geloescht.
# Bricht die Verbindung ab, bleibt die Datei liegen und geht nach dem
# Wiederverbinden raus. Laeuft der Dienst nicht, faellt mqtt_pub() selbst
# auf den alten Einzelversand mit mqtt_pub.py zurueck.
#
# Dateiformat: erste Zeile "<retain 0|1> <topic>", danach die Nutzlast
# unveraendert (beliebige Bytes, auch Zeilenumbrueche).
#
# Der Last Will (service/router/agent_status) bleibt bewusst auf der
# Listener-Verbindung (mqtt_sub.py): faellt dieser Dienst aus, gehen
# Nachrichten weiter per Einzelversand raus, der Agent ist nicht "offline".

import os
import select
import signal
import socket
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from mqtt_pub import build_connect, build_publish, build_disconnect, recv_exact, read_remaining_length  # noqa: E402

CLIENT_ID = "rut-agent-pubd"
KEEPALIVE_S = 60
PING_EVERY_S = 15
DEAD_AFTER_S = 40  # so lange ohne PINGRESP: Verbindung gilt als tot
POLL_S = 0.3
BACKOFF_MIN_S = 2
BACKOFF_MAX_S = 30
# Wie viele Dateien hoechstens in der Warteschlange liegen duerfen, bevor
# aeltere Werte desselben Topics verworfen werden (Broker lange weg).
# Fast alle Topics sind Zustaende (retained), da zaehlt nur der neueste.
SPOOL_MAX_FILES = 300


def log(msg):
    sys.stderr.write("mqtt_pubd: %s\n" % msg)
    sys.stderr.flush()


def parse_args(argv):
    opts = {"host": "127.0.0.1", "port": 1883,
            "user": os.environ.get("RUT_MQTT_USER") or None,
            "password": os.environ.get("RUT_MQTT_PASS") or None,
            "spool": None, "pidfile": None}
    i = 0
    while i < len(argv):
        a = argv[i]
        if a == "-h":
            opts["host"] = argv[i + 1]; i += 2
        elif a == "-p":
            opts["port"] = int(argv[i + 1]); i += 2
        elif a == "-u":
            opts["user"] = argv[i + 1]; i += 2
        elif a == "-P":
            opts["password"] = argv[i + 1]; i += 2
        elif a == "--spool":
            opts["spool"] = argv[i + 1]; i += 2
        elif a == "--pidfile":
            opts["pidfile"] = argv[i + 1]; i += 2
        else:
            i += 1
    return opts


def prepare_spool(path):
    """Warteschlange anlegen und absichern. Gehoert sie nicht uns oder ist
    sie fuer andere beschreibbar, wird sie NICHT benutzt."""
    os.makedirs(path, mode=0o700, exist_ok=True)
    st = os.lstat(path)
    if not os.path.isdir(path) or os.path.islink(path):
        raise RuntimeError("%s ist kein echtes Verzeichnis" % path)
    if st.st_uid != os.getuid():
        raise RuntimeError("%s gehoert UID %d, nicht uns (%d)" % (path, st.st_uid, os.getuid()))
    os.chmod(path, 0o700)


def list_spool(path):
    entries = []
    for name in os.listdir(path):
        if name.startswith("."):
            continue  # halbfertige Dateien (mktemp-Namen beginnen mit ".")
        full = os.path.join(path, name)
        try:
            st = os.lstat(full)
        except FileNotFoundError:
            continue
        if not os.path.isfile(full) or os.path.islink(full):
            continue
        entries.append((st.st_mtime_ns, name, full))
    entries.sort()
    return entries


def read_message(full):
    with open(full, "rb") as f:
        data = f.read()
    head, sep, payload = data.partition(b"\n")
    if not sep:
        raise ValueError("keine Kopfzeile")
    retain_s, _, topic_b = head.partition(b" ")
    topic = topic_b.decode("utf-8")
    if not topic or retain_s not in (b"0", b"1"):
        raise ValueError("Kopfzeile ungueltig: %r" % head[:80])
    return topic, payload, retain_s == b"1"


def coalesce(entries):
    """Bei Rueckstau nur den neuesten Wert pro Topic behalten."""
    newest = {}
    for e in entries:
        try:
            topic, _, _ = read_message(e[2])
        except (OSError, ValueError):
            continue
        newest[topic] = e
    keep = set(id(e) for e in newest.values())
    dropped = 0
    for e in entries:
        if id(e) not in keep:
            try:
                os.unlink(e[2])
                dropped += 1
            except FileNotFoundError:
                pass
    return dropped


def connect(opts):
    sock = socket.create_connection((opts["host"], opts["port"]), timeout=10)
    sock.sendall(build_connect(CLIENT_ID, opts["user"], opts["password"], keepalive=KEEPALIVE_S))
    ptype = recv_exact(sock, 1)[0]
    length = read_remaining_length(sock)
    body = recv_exact(sock, length) if length else b""
    if ptype != 0x20 or len(body) < 2 or body[1] != 0:
        sock.close()
        raise ConnectionError("CONNACK fehlgeschlagen (ptype=%s body=%r)" % (hex(ptype), body))
    sock.settimeout(10)
    return sock


def drain_incoming(sock):
    """Eingehende Pakete (nur PINGRESP erwartet) lesen und verwerfen.
    Ein leeres recv() heisst: Broker hat die Verbindung geschlossen.
    Gibt True zurueck, wenn etwas empfangen wurde."""
    received = False
    while True:
        r, _, _ = select.select([sock], [], [], 0)
        if not r:
            return received
        received = True
        ptype = recv_exact(sock, 1)[0]
        length = read_remaining_length(sock)
        if length:
            recv_exact(sock, length)
        if ptype not in (0xD0,):  # PINGRESP
            log("unerwartetes Paket vom Broker: %s" % hex(ptype))


def run(opts):
    spool = opts["spool"]
    prepare_spool(spool)
    backoff = BACKOFF_MIN_S
    sock = None
    last_ping = last_rx = 0.0
    parent = os.getppid()
    sent_since_log = 0
    last_stat_log = time.time()

    while True:
        # Verwaist (rut-agent.sh beendet, wir haengen an PID 1)? Dann auch
        # beenden - siehe init.d/rut-agent zu verwaisten Prozessen.
        if os.getppid() != parent:
            log("Elternprozess weg, beende mich.")
            break

        if sock is None:
            try:
                sock = connect(opts)
                log("verbunden mit %s:%s" % (opts["host"], opts["port"]))
                backoff = BACKOFF_MIN_S
                last_ping = last_rx = time.monotonic()
            except (OSError, ConnectionError) as exc:
                log("Verbindung fehlgeschlagen (%s), neuer Versuch in %ss" % (exc, backoff))
                entries = list_spool(spool)
                if len(entries) > SPOOL_MAX_FILES:
                    log("Rueckstau %d Dateien, %d aeltere Werte verworfen" % (len(entries), coalesce(entries)))
                time.sleep(backoff)
                backoff = min(backoff * 2, BACKOFF_MAX_S)
                continue

        try:
            if drain_incoming(sock):
                last_rx = time.monotonic()
            elif time.monotonic() - last_rx > DEAD_AFTER_S:
                raise ConnectionError("keine Antwort vom Broker")
            for _, name, full in list_spool(spool):
                try:
                    topic, payload, retain = read_message(full)
                except FileNotFoundError:
                    continue
                except (OSError, ValueError, UnicodeDecodeError) as exc:
                    log("verwerfe %s: %s" % (name, exc))
                    os.unlink(full)
                    continue
                sock.sendall(build_publish(topic, payload, retain))
                os.unlink(full)
                sent_since_log += 1
            # Auch bei laufendem Versand pingen: nur die Antwort zeigt,
            # dass am anderen Ende noch jemand liest.
            if time.monotonic() - last_ping >= PING_EVERY_S:
                sock.sendall(bytes([0xC0, 0x00]))  # PINGREQ
                last_ping = time.monotonic()
        except (OSError, ConnectionError) as exc:
            log("Verbindung verloren (%s)" % exc)
            try:
                sock.close()
            except OSError:
                pass
            sock = None
            continue

        if time.time() - last_stat_log >= 3600:
            log("%d Nachrichten in der letzten Stunde ueber eine Verbindung" % sent_since_log)
            sent_since_log = 0
            last_stat_log = time.time()
        time.sleep(POLL_S)

    if sock is not None:
        try:
            sock.sendall(build_disconnect())
            sock.close()
        except OSError:
            pass


def _on_term(signum, frame):
    # TERM/INT (rut-agent.sh cleanup() beendet die ganze Prozessgruppe):
    # ueber SystemExit sauber raus, damit finally die PID-Datei entfernt.
    raise SystemExit(0)


def main():
    signal.signal(signal.SIGTERM, _on_term)
    signal.signal(signal.SIGINT, _on_term)
    opts = parse_args(sys.argv[1:])
    if not opts["spool"]:
        sys.stderr.write("mqtt_pubd.py: --spool DIR fehlt\n")
        sys.exit(1)
    if opts["pidfile"]:
        with open(opts["pidfile"], "w") as f:
            f.write("%d\n" % os.getpid())
    try:
        run(opts)
    except RuntimeError as exc:
        log("Warteschlange unbrauchbar: %s - mqtt_pub() nutzt weiter den Einzelversand" % exc)
        sys.exit(1)
    finally:
        if opts["pidfile"]:
            try:
                os.unlink(opts["pidfile"])
            except OSError:
                pass


if __name__ == "__main__":
    main()
