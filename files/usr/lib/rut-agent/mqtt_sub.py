#!/usr/local/usr/bin/python3
# mqtt_sub.py - minimaler MQTT-3.1.1-Subscriber (QoS 0), reine Standard-
# bibliothek. Ersatz fuer 'mosquitto_sub -v' - gleicher Hintergrund wie
# mqtt_pub.py (siehe dort): kein mosquitto-client-Paket in den aktiven
# opkg-Feeds auf diesem Geraet, Python3 aber schon vorinstalliert.
#
# Deckt nur den von rut-agent.sh/common.sh gebrauchten Fall ab:
# EIN Topic-Filter, gibt "topic payload" zeilenweise auf stdout aus (wie
# 'mosquitto_sub -v'), haelt die Verbindung per PINGREQ am Leben, beendet
# sich bei Verbindungsabbruch - der Aufrufer (command_listener_loop in
# rut-agent.sh) haengt selbst schon in einer Neustart-Schleife.
#
# --will-topic/--will-message/--will-retain (optional): MQTT Last Will -
# der Broker published diese Nachricht selbst, sobald diese TCP-Verbindung
# ungeplant abreisst (Absturz, kill, Netzausfall), OHNE dass hierfuer
# eigener Code noetig waere. command_listener_loop nutzt das fuer
# service/router/agent_status ("offline" als Will, "online" wird vor
# jedem (Wieder-)Verbindungsversuch separat per mqtt_pub() gesetzt) - das
# ist die einzige dauerhafte MQTT-Verbindung des Daemons, daher der
# natuerliche Ort fuer den Will.

import os
import select
import socket
import struct
import sys
import time

KEEPALIVE_S = 30


def encode_remaining_length(n):
    out = bytearray()
    while True:
        b = n % 128
        n //= 128
        if n > 0:
            b |= 0x80
        out.append(b)
        if n == 0:
            break
    return bytes(out)


def encode_str(s):
    b = s.encode("utf-8")
    return struct.pack("!H", len(b)) + b


def build_connect(client_id, username=None, password=None, keepalive=KEEPALIVE_S,
                   will_topic=None, will_message=None, will_retain=False):
    # Payload-Reihenfolge ist laut MQTT-3.1.1-Spec fest: Client-ID, dann
    # (falls Will-Flag gesetzt) Will-Topic + Will-Message, dann (falls
    # gesetzt) User Name, dann Password - NICHT die Reihenfolge, in der
    # hier die Funktionsargumente stehen.
    flags = 0x02
    payload = encode_str(client_id)
    if will_topic is not None:
        flags |= 0x04  # Will Flag
        if will_retain:
            flags |= 0x20  # Will Retain (Will QoS bleibt 0)
        payload += encode_str(will_topic) + encode_str(will_message or "")
    if username:
        flags |= 0x80
        payload += encode_str(username)
    if password:
        flags |= 0x40
        payload += encode_str(password)
    var_header = encode_str("MQTT") + bytes([4, flags]) + struct.pack("!H", keepalive)
    body = var_header + payload
    return bytes([0x10]) + encode_remaining_length(len(body)) + body


def build_subscribe(topic, packet_id=1):
    body = struct.pack("!H", packet_id) + encode_str(topic) + bytes([0])
    return bytes([0x82]) + encode_remaining_length(len(body)) + body


def build_pingreq():
    return bytes([0xC0, 0x00])


def recv_exact(sock, n):
    buf = b""
    while len(buf) < n:
        chunk = sock.recv(n - len(buf))
        if not chunk:
            raise ConnectionError("Verbindung waehrend recv geschlossen")
        buf += chunk
    return buf


def read_remaining_length(sock):
    multiplier = 1
    length = 0
    while True:
        b = recv_exact(sock, 1)[0]
        length += (b & 0x7F) * multiplier
        if not (b & 0x80):
            break
        multiplier *= 128
    return length


def parse_args(argv):
    host, port, topic = "127.0.0.1", 1883, None
    user = os.environ.get("RUT_MQTT_USER") or None
    password = os.environ.get("RUT_MQTT_PASS") or None
    will_topic, will_message, will_retain = None, None, False
    i = 0
    while i < len(argv):
        a = argv[i]
        if a == "-h":
            host = argv[i + 1]; i += 2
        elif a == "-p":
            port = int(argv[i + 1]); i += 2
        elif a == "-u":
            user = argv[i + 1]; i += 2
        elif a == "-P":
            password = argv[i + 1]; i += 2
        elif a == "-t":
            topic = argv[i + 1]; i += 2
        elif a == "-v":
            i += 1
        elif a == "--will-topic":
            will_topic = argv[i + 1]; i += 2
        elif a == "--will-message":
            will_message = argv[i + 1]; i += 2
        elif a == "--will-retain":
            will_retain = True; i += 1
        else:
            i += 1
    return host, port, user, password, topic, will_topic, will_message, will_retain


def main():
    host, port, user, password, topic, will_topic, will_message, will_retain = parse_args(sys.argv[1:])
    if not topic:
        sys.stderr.write("mqtt_sub.py: -t TOPIC fehlt\n")
        sys.exit(1)

    try:
        listen(host, port, user, password, topic, will_topic, will_message, will_retain)
    except (ConnectionError, OSError) as exc:
        sys.stderr.write("mqtt_sub.py: Verbindung verloren: %s\n" % exc)
        sys.exit(1)


def listen(host, port, user, password, topic, will_topic, will_message, will_retain):
    # Das Timeout bleibt gesetzt: auch CONNACK und halbe Pakete duerfen
    # nicht ewig haengen.
    sock = socket.create_connection((host, port), timeout=10)
    client_id = "rut-agent-sub-%d" % os.getpid()
    sock.sendall(build_connect(client_id, user, password,
                                will_topic=will_topic, will_message=will_message, will_retain=will_retain))

    ptype = recv_exact(sock, 1)[0]
    length = read_remaining_length(sock)
    body = recv_exact(sock, length) if length else b""
    if ptype != 0x20 or len(body) < 2 or body[1] != 0:
        sys.stderr.write("mqtt_sub.py: CONNACK fehlgeschlagen (ptype=%s body=%r)\n" % (hex(ptype), body))
        sys.exit(1)

    sock.sendall(build_subscribe(topic))

    last_ping = last_rx = time.monotonic()
    while True:
        r, _, _ = select.select([sock], [], [], 5)
        now = time.monotonic()
        if now - last_ping > KEEPALIVE_S / 2:
            sock.sendall(build_pingreq())
            last_ping = now
        if not r:
            # Jedes PINGREQ muss beantwortet werden - sonst ist die
            # Verbindung tot, auch wenn TCP das noch nicht gemerkt hat.
            if now - last_rx > KEEPALIVE_S * 1.5:
                raise ConnectionError("keine Antwort vom Broker")
            continue

        ptype = recv_exact(sock, 1)[0]
        length = read_remaining_length(sock)
        body = recv_exact(sock, length) if length else b""
        last_rx = time.monotonic()

        if ptype == 0x90 and body[-1:] == b"\x80":  # SUBACK: abgelehnt
            raise ConnectionError("Broker lehnt das Abo von %s ab (Rechte/ACL?)" % topic)

        if (ptype & 0xF0) == 0x30:  # PUBLISH
            topic_len = struct.unpack("!H", body[:2])[0]
            pub_topic = body[2:2 + topic_len].decode("utf-8", "replace")
            pub_payload = body[2 + topic_len:]
            qos = (ptype >> 1) & 0x03
            if qos > 0:
                pub_payload = pub_payload[2:]  # Packet-Identifier ueberspringen (hier nicht erwartet, nur QoS0)
            if ptype & 0x01:
                # Retained: ein alter, beim Broker gespeicherter Befehl, den
                # er nach jedem (Wieder-)Verbinden erneut liefert. Bei
                # "reboot" waere das eine Neustart-Schleife.
                sys.stderr.write("mqtt_sub.py: retained Befehl auf %s ignoriert\n" % pub_topic)
                continue
            text = pub_payload.decode("utf-8", "replace").replace("\n", " ").replace("\r", "")
            sys.stdout.write("%s %s\n" % (pub_topic, text))
            sys.stdout.flush()


if __name__ == "__main__":
    main()
