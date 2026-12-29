#!/bin/sh
# install.sh - kopiert rut-agent (Daemon + GUI) auf den RUTX50
# und aktiviert den procd-Dienst. Laeuft auf dem Rechner, der SSH-Zugriff
# auf den Router hat (Passwort oder bereits eingerichteter Key).
#
# ACHTUNG: kopiert Dateien auf den laufenden Router, legt eine eigene
# uhttpd-Instanz an und startet einen Dienst. Auf anderem Geraet oder
# anderer Firmware zuerst probe.sh laufen lassen.
#
# ZIELPFADE (live gepruefte Mount-Tabelle, siehe docs/technik.md): auf diesem Geraet ist NUR /etc und /usr/local beschreibbar
# (overlay-gemountet) - / und damit auch /usr/bin, /usr/lib, /www sind
# read-only squashfs. Der Daemon + common.sh + die MQTT-Skripte landen
# daher unter /usr/local/usr/..., die GUI unter /usr/local/www/... mit
# einer EIGENEN uhttpd-Instanz auf Port 8080 (analog zu Teltonikas
# eigener "hotspot"-Instanz auf Port 81, die denselben Mechanismus
# nutzt) - /www selbst ist nicht beschreibbar, kann also nicht als
# Docroot fuer eigene Dateien dienen.
#
# Braucht KEIN opkg-Paket mehr fuer MQTT: 'mosquitto-client' ist auf
# diesem Geraet (RUTX_R_00.07.25.2) in keinem aktiven Feed verfuegbar
# (live geprueft) - stattdessen mqtt_pub.py/mqtt_sub.py fuer das schon
# vorinstallierte Python3. Siehe docs/technik.md "opkg-Feed".
set -e

ROUTER_HOST="${ROUTER_HOST:-192.168.1.1}"
ROUTER_USER="${ROUTER_USER:-root}"
GUI_PORT="${GUI_PORT:-8080}"
GUI_PORT_HTTPS="${GUI_PORT_HTTPS:-8443}"
DIR="$(cd "$(dirname "$0")" && pwd)"
DEST="${ROUTER_USER}@${ROUTER_HOST}"

echo "--> Kopiere Daemon-Dateien nach ${DEST} (/usr/local/usr/...) ..."
ssh "$DEST" 'mkdir -p /usr/local/usr/bin /usr/local/usr/lib/rut-agent'
scp "$DIR/files/usr/bin/rut-agent.sh" "${DEST}:/usr/local/usr/bin/rut-agent.sh"
scp "$DIR/files/etc/init.d/rut-agent" "${DEST}:/etc/init.d/rut-agent"
scp "$DIR/files/usr/lib/rut-agent/common.sh" "${DEST}:/usr/local/usr/lib/rut-agent/common.sh"
scp "$DIR/files/usr/lib/rut-agent/VERSION" "${DEST}:/usr/local/usr/lib/rut-agent/VERSION"
# Alle Python-Helfer explizit aufgezaehlt (kein Glob wie unten bei den
# GUI-Dateien) - bei einer neuen .py-Datei hier MIT ERGAENZEN, sonst
# fehlt sie nur bei install.sh (build-ipk.sh packt files/ automatisch
# komplett, ist davon nicht betroffen).
scp "$DIR/files/usr/lib/rut-agent/mqtt_pub.py" "$DIR/files/usr/lib/rut-agent/mqtt_sub.py" "$DIR/files/usr/lib/rut-agent/mqtt_pubd.py" "$DIR/files/usr/lib/rut-agent/mobile_status.py" "$DIR/files/usr/lib/rut-agent/multiwan_status.py" "$DIR/files/usr/lib/rut-agent/wifi_clients.py" "$DIR/files/usr/lib/rut-agent/resources_status.py" "$DIR/files/usr/lib/rut-agent/history_ring.py" "$DIR/files/usr/lib/rut-agent/wg_connected_since.py" "$DIR/files/usr/lib/rut-agent/data_usage_anomaly.py" "${DEST}:/usr/local/usr/lib/rut-agent/"

echo "--> Kopiere GUI-Dateien nach ${DEST} (/usr/local/www/...) ..."
ssh "$DEST" 'mkdir -p /usr/local/www/rut-agent /usr/local/www/cgi-bin'
scp "$DIR/files/www/rut-agent/"* "${DEST}:/usr/local/www/rut-agent/"
scp "$DIR/files/www/cgi-bin/rut-agent-api" "${DEST}:/usr/local/www/cgi-bin/rut-agent-api"

if ssh "$DEST" 'test -f /etc/rut-agent.conf'; then
	echo "--> /etc/rut-agent.conf existiert schon auf dem Router, wird NICHT ueberschrieben."
else
	scp "$DIR/files/etc/rut-agent.conf" "${DEST}:/etc/rut-agent.conf"
fi

echo "--> Pruefe Python3 (fuer mqtt_pub.py/mqtt_sub.py) ..."
ssh "$DEST" '
	PY=/usr/local/usr/bin/python3
	if [ -x "$PY" ] || command -v python3 >/dev/null 2>&1; then
		echo "    vorhanden: $($PY --version 2>&1 || python3 --version 2>&1)"
		exit 0
	fi
	echo "    WARNUNG: python3 nicht gefunden - mqtt_pub.py/mqtt_sub.py koennen"
	echo "    nicht laufen. Auf diesem Geraet war es vorinstalliert; falls hier"
	echo "    nicht, siehe docs/technik.md Abschnitt \"opkg-Feed\" fuer den Versuch,"
	echo "    das python3-package-group-Paket nachzuinstallieren."
	exit 1
'

echo "--> Eigene uhttpd-Instanz fuer das GUI (Port ${GUI_PORT}, Docroot /usr/local/www) ..."
ssh "$DEST" "
	if uci get uhttpd.rut_agent >/dev/null 2>&1; then
		echo '    Instanz uhttpd.rut_agent existiert schon, unveraendert gelassen.'
	else
		uci set uhttpd.rut_agent=uhttpd
		uci set uhttpd.rut_agent.listen_http='${GUI_PORT}'
		uci set uhttpd.rut_agent.home='/usr/local/www'
		uci set uhttpd.rut_agent.cgi_prefix='/cgi-bin'
		uci set uhttpd.rut_agent.no_dirlists='1'
		uci commit uhttpd
		echo '    Instanz angelegt.'
	fi
"

# HTTPS zusaetzlich zu HTTP (ersetzt es NICHT - siehe docs/technik.md 'GUI'),
# damit der RutOS-Login nicht im Klartext ueber WLAN/LAN geht. Kein
# eigenes Zertifikat generiert, sondern dasselbe wiederverwendet, das
# Teltonikas eigene Weboberflaeche unter https://<router-ip>/ nutzt
# (/etc/certificates/uhttpd.crt/.key, live per 'uci show uhttpd' + 'getfacl'
# gefunden - von UID 575 'uhttpd' lesbar, derselbe User, unter dem auch
# unsere Instanz laeuft). Eigener Block AUSSERHALB des if/else oben,
# damit ein bereits vorhandenes uhttpd.rut_agent (z.B. von einer
# frueheren Installation) die Option beim naechsten install.sh-Lauf auch
# nachtraeglich bekommt. Browser warnen beim ersten Aufruf ueber
# https://...:${GUI_PORT_HTTPS}/ wegen der selbstsignierten CA - das ist
# erwartet, exakt dieselbe Warnung wie bei Teltonikas eigenem
# https://<router-ip>/ (keine eigene, schwaechere CA).
#
# UNSICHER/live gefunden: 'listen_https'/'cert'/'key' allein reichen
# NICHT - /etc/init.d/uhttpd's start_instance() liest 'cert'/'key'/
# 'listen_https' nur innerhalb eines "enable_https=1"-Blocks, sonst
# bleiben sie komplett ignoriert (kein Fehler, einfach stillschweigend
# kein -s-Flag in der uhttpd-Kommandozeile). Erst live per 'ps'/'netstat'
# entdeckt, als https trotz augenscheinlich korrektem uci-Stand nicht
# erreichbar war.
echo "--> HTTPS zusaetzlich zu HTTP aktivieren (Port ${GUI_PORT_HTTPS}, Teltonikas eigenes Zertifikat) ..."
ssh "$DEST" "
	CERT=/etc/certificates/uhttpd.crt
	KEY=/etc/certificates/uhttpd.key
	if [ -r \"\$CERT\" ] && [ -r \"\$KEY\" ]; then
		uci set uhttpd.rut_agent.enable_https='1'
		uci set uhttpd.rut_agent.listen_https='${GUI_PORT_HTTPS}'
		uci set uhttpd.rut_agent.cert=\"\$CERT\"
		uci set uhttpd.rut_agent.key=\"\$KEY\"
		uci commit uhttpd
		echo '    HTTPS aktiv.'
	else
		echo '    WARNUNG: /etc/certificates/uhttpd.crt|.key nicht gefunden/lesbar -'
		echo '    HTTPS uebersprungen, GUI bleibt nur per HTTP erreichbar.'
	fi
"

# Firmware-Update-Sicherheitsnetz (siehe docs/technik.md "Firmware-Updates"):
# RutOS' "Keep Settings" bei einem Firmware-Update ist eine Whitelist
# (/lib/upgrade/keep.d/* + /etc/sysupgrade.conf) - rut-agent steht in
# keiner der beiden, da kein Teltonika-eigenes Paket. Ohne diesen
# Eintrag wuerde ein Firmware-Update rut-agent ersatzlos loeschen.
# BEGIN/END-Marker (statt Zeilen einzeln zu matchen) machen das
# idempotent (kein Duplikat bei erneutem install.sh-Lauf) UND leicht
# wartbar (neue Pfade spaeter einfach im Block ergaenzen, ohne die
# Entfernungslogik in uninstall.sh/ipk/prerm anfassen zu muessen - die
# loescht ohnehin nur "alles zwischen den Markern").
echo "--> Firmware-Update-Sicherheitsnetz in /etc/sysupgrade.conf eintragen ..."
ssh "$DEST" '
	touch /etc/sysupgrade.conf
	sed -i "/# BEGIN rut-agent/,/# END rut-agent/d" /etc/sysupgrade.conf
	if true; then
		{
			echo "# BEGIN rut-agent (siehe docs/technik.md, Abschnitt Firmware-Updates)"
			echo "/etc/rut-agent.conf"
			echo "/etc/init.d/rut-agent"
			echo "/usr/local/usr/bin/rut-agent.sh"
			echo "/usr/local/usr/lib/rut-agent/"
			echo "/usr/local/www/rut-agent/"
			echo "/usr/local/www/cgi-bin/rut-agent-api"
			echo "/etc/rc.d/S95rut-agent"
			echo "/etc/rc.d/K05rut-agent"
			echo "# END rut-agent"
		} >> /etc/sysupgrade.conf
		echo "    Eintrag (neu) geschrieben."
	fi
'

echo "--> Rechte setzen, Dienste aktivieren und (neu)starten ..."
ssh "$DEST" '
	chmod 700 /usr/local/usr/bin/rut-agent.sh
	chmod 755 /etc/init.d/rut-agent
	chmod 600 /etc/rut-agent.conf
	chmod 644 /usr/local/usr/lib/rut-agent/common.sh /usr/local/usr/lib/rut-agent/VERSION
	chmod 755 /usr/local/usr/lib/rut-agent/mqtt_pub.py /usr/local/usr/lib/rut-agent/mqtt_sub.py /usr/local/usr/lib/rut-agent/mqtt_pubd.py /usr/local/usr/lib/rut-agent/mobile_status.py /usr/local/usr/lib/rut-agent/multiwan_status.py /usr/local/usr/lib/rut-agent/wifi_clients.py /usr/local/usr/lib/rut-agent/resources_status.py /usr/local/usr/lib/rut-agent/history_ring.py /usr/local/usr/lib/rut-agent/wg_connected_since.py /usr/local/usr/lib/rut-agent/data_usage_anomaly.py
	chmod 755 /usr/local/www/cgi-bin/rut-agent-api
	/etc/init.d/rut-agent enable
	/etc/init.d/rut-agent restart
	/etc/init.d/uhttpd restart
'

echo "--> Fertig. Log verfolgen mit:"
echo "    ssh ${DEST} logread -f | grep rut-agent"

GUI_URL="http://${ROUTER_HOST}:${GUI_PORT}/rut-agent/"
GUI_URL_HTTPS="https://${ROUTER_HOST}:${GUI_PORT_HTTPS}/rut-agent/"
echo
echo "--> GUI: ${GUI_URL}"
echo "    Per HTTPS (falls oben aktiviert, Zertifikatswarnung im Browser ist"
echo "    normal - Teltonikas eigenes selbstsigniertes Zertifikat): ${GUI_URL_HTTPS}"
echo "    Anmeldung mit dem normalen RutOS-Login (root oder ein anderer"
echo "    RutOS-Benutzer) - siehe docs/technik.md 'GUI'. Kein separates Token mehr."

echo
echo "--> Pruefe, ob das GUI-Backend erreichbar ist ..."
sleep 1
if command -v curl >/dev/null 2>&1; then
	HTTP_BODY="$(curl -s "http://${ROUTER_HOST}:${GUI_PORT}/cgi-bin/rut-agent-api?action=status" || true)"
	case "$HTTP_BODY" in
	'{"error":"Sitzung'*)
		echo "    OK - CGI antwortet (erwartete Login-Aufforderung ohne Sitzung)."
		;;
	*)
		echo "    WARNUNG: unerwartete/keine Antwort von http://${ROUTER_HOST}:${GUI_PORT}/cgi-bin/rut-agent-api"
		echo "    Antwort war: ${HTTP_BODY:-<leer>}"
		echo "    Moeglich: die neue uhttpd-Instanz ist nicht aktiv - pruefen mit"
		echo "    'ssh ${DEST} /etc/init.d/uhttpd restart' und 'uci show uhttpd'."
		;;
	esac
else
	echo "    (curl nicht gefunden, ueberspringe automatischen Check - manuell im Browser pruefen)"
fi
