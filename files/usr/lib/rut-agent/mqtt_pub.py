#!/usr/local/usr/bin/python3
# mqtt_pub.py - minimaler MQTT-3.1.1-Publisher (QoS 0), reine Standard-
# bibliothek. Ersatz fuer 'mosquitto_pub': auf diesem RUTX50 (Firmware
# RUTX_R_00.07.25.2) ist das Paket 'mosquitto-client' in KEINEM der
# aktiven opkg-Feeds ('tlt_packages'/'3rd_party_packages') verfuegbar -
# live geprueft, siehe docs/technik.md Abschnitt "opkg-Feed".
# Python3 (3.12) samt socket/ssl/select ist dagegen bereits vorinstalliert
# (/usr/local/usr/bin/python3) - deshalb dieser Weg statt eines weiteren
# opkg-Installationsversuchs.
#
# Deckt nur ab, was common.sh's mqtt_pub() tatsaechlich braucht: -h -p
# -u -P -t -m -r. Kein QoS1/2, kein TLS, keine externen Abhaengigkeiten
# (kein pip auf diesem Geraet verfuegbar).

import os
import socket
import struct
import sys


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


def build_connect(client_id, username=None, password=None, keepalive=30):
    flags = 0x02  # Clean Session
    payload = encode_str(client_id)
    if username:
        flags |= 0x80
        payload += encode_str(username)
    if password:
        flags |= 0x40
        payload += encode_str(password)
    var_header = encode_str("MQTT") + bytes([4, flags]) + struct.pack("!H", keepalive)
    body = var_header + payload
    return bytes([0x10]) + encode_remaining_length(len(body)) + body


def build_publish(topic, payload_bytes, retain=False):
    flags = 0x30
    if retain:
        flags |= 0x01
    body = encode_str(topic) + payload_bytes
    return bytes([flags]) + encode_remaining_length(len(body)) + body


def build_disconnect():
    return bytes([0xE0, 0x00])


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
    host, port, topic, payload, retain = "127.0.0.1", 1883, None, "", False
    user = os.environ.get("RUT_MQTT_USER") or None
    password = os.environ.get("RUT_MQTT_PASS") or None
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
        elif a == "-m":
            payload = argv[i + 1]; i += 2
        elif a == "-r":
            retain = True; i += 1
        else:
            i += 1
    return host, port, user, password, topic, payload, retain


def main():
    host, port, user, password, topic, payload, retain = parse_args(sys.argv[1:])
    if not topic:
        sys.stderr.write("mqtt_pub.py: -t TOPIC fehlt\n")
        sys.exit(1)

    sock = socket.create_connection((host, port), timeout=10)
    try:
        client_id = "rut-agent-pub-%d" % os.getpid()
        sock.sendall(build_connect(client_id, user, password))

        ptype = recv_exact(sock, 1)[0]
        length = read_remaining_length(sock)
        body = recv_exact(sock, length) if length else b""
        if ptype != 0x20 or len(body) < 2 or body[1] != 0:
            sys.stderr.write("mqtt_pub.py: CONNACK fehlgeschlagen (ptype=%s body=%r)\n" % (hex(ptype), body))
            sys.exit(1)

        sock.sendall(build_publish(topic, payload.encode("utf-8"), retain))
        sock.sendall(build_disconnect())
    finally:
        sock.close()


if __name__ == "__main__":
    main()
