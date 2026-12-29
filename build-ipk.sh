#!/bin/sh
# build-ipk.sh - baut rut-agent_<version>_all.ipk aus files/ + ipk/.
#
# Muss auf einem Rechner mit 'ar' laufen, NICHT auf dem Router selbst -
# live geprueft: 'ar' fehlt dort (nur tar/gzip/opkg vorhanden). macOS/
# Linux mit den ueblichen Bordmitteln (ar, tar, gzip) reicht.
#
# Architecture "all": das Paket enthaelt ausschliesslich Shell-/Python3-
# Skripte + statisches HTML/JS/CSS, keine kompilierten Binaries - keine
# Ziel-CPU-Architektur noetig.
#
# Zielpfade: files/etc/... landet dank Teltonikas opkg-Aufbau WIRKLICH
# unter /etc/... (live per Test-Paket bestaetigt, siehe docs/technik.md
# "IPK-Paket"), files/usr/... und files/www/... landen unter
# /usr/local/usr/... bzw. /usr/local/www/... (opkg.conf: "dest root
# /usr/local") - exakt dieselben Pfade, die install.sh bisher manuell
# benutzt hat.
set -e

# Verhindert macOS' AppleDouble-Sidecar-Dateien (._foo) in den tar-Archiven -
# live als Bug gefunden: ohne das landeten ._foo-Muellddateien fuer jede
# einzelne Datei/jedes Verzeichnis mit im .ipk und wurden von opkg brav
# mitinstalliert.
COPYFILE_DISABLE=1
export COPYFILE_DISABLE

DIR="$(cd "$(dirname "$0")" && pwd)"
VERSION_FILE="$DIR/files/usr/lib/rut-agent/VERSION"

# files/usr/lib/rut-agent/VERSION ist die Quelle der Wahrheit (wird vom
# Daemon zur Laufzeit gelesen und im GUI/Admin-Tab angezeigt, siehe
# publish_agent_config()) - ein Versions-Argument hier aktualisiert sie,
# damit Paket-Version und angezeigte Version nie auseinanderlaufen.
if [ -n "${1:-}" ]; then
	echo "$1" > "$VERSION_FILE"
fi
VERSION="$(cat "$VERSION_FILE")"

PKG="rut-agent"
OUT="$DIR/${PKG}_${VERSION}_all.ipk"
BUILD="$(mktemp -d)"
trap 'rm -rf "$BUILD"' EXIT

echo "--> Baue ${PKG} ${VERSION} ..."

mkdir -p "$BUILD/data" "$BUILD/control"
cp -R "$DIR/files/"etc "$DIR/files/"usr "$DIR/files/"www "$BUILD/data/"
find "$BUILD/data" -name "__pycache__" -type d -prune -exec rm -rf {} +

chmod 700 "$BUILD/data/usr/bin/rut-agent.sh"
chmod 755 "$BUILD/data/etc/init.d/rut-agent"
chmod 600 "$BUILD/data/etc/rut-agent.conf"
chmod 644 "$BUILD/data/usr/lib/rut-agent/common.sh" "$BUILD/data/usr/lib/rut-agent/VERSION"
chmod 755 "$BUILD/data/usr/lib/rut-agent/"*.py
chmod 755 "$BUILD/data/www/cgi-bin/rut-agent-api"

cat > "$BUILD/control/control" <<EOF
Package: ${PKG}
Version: ${VERSION}
Architecture: all
Maintainer: rut-agent
Section: net
Priority: optional
Description: MQTT-Telemetrie/Steuerungs-Agent + GUI fuer Teltonika RUTX50 (RutOS)
EOF

cp "$DIR/ipk/postinst" "$BUILD/control/postinst"
cp "$DIR/ipk/prerm" "$BUILD/control/prerm"
chmod 755 "$BUILD/control/postinst" "$BUILD/control/prerm"
echo "/etc/rut-agent.conf" > "$BUILD/control/conffiles"

# Alles gehoert root: sonst landen UID und Name des bauenden Benutzers im
# Paket. bsdtar (macOS) und GNU-tar brauchen dafuer verschiedene Optionen.
if tar --version 2>/dev/null | grep -q bsdtar; then
	OWNER="--uid 0 --gid 0 --uname root --gname root"
else
	OWNER="--owner=0 --group=0 --numeric-owner"
fi

# shellcheck disable=SC2086
( cd "$BUILD/control" && tar $OWNER -czf ../control.tar.gz ./control ./postinst ./prerm ./conffiles )
# shellcheck disable=SC2086
( cd "$BUILD/data" && tar $OWNER -czf ../data.tar.gz ./etc ./usr ./www )
echo "2.0" > "$BUILD/debian-binary"

rm -f "$OUT"
# "S": keine Symboltabelle. Das ar neuerer macOS-Versionen (2026-11-18,
# Darwin 27) legt sonst nur "__.SYMDEF" an und verwirft die Mitglieder -
# das Paket war dann 96 Bytes gross und leer. GNU-ar versteht "S" ebenso.
( cd "$BUILD" && ar rcS "$OUT" debian-binary control.tar.gz data.tar.gz )

echo "--> Fertig: $OUT"
