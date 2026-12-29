#!/bin/sh
# common.sh - gemeinsame Funktionen fuer rut-agent.sh (Daemon)
# UND www/cgi-bin/rut-agent-api (GUI-Backend). Wird von beiden per
# '.' eingebunden, NACH der jeweiligen Config-Datei.
#
# Zentraler Punkt: alle Steuerbefehle (WLAN/Mobildaten/SIM/Reboot) leben
# nur hier, einmal - aufgerufen wird das ausschliesslich vom Daemon
# (rut-agent.sh, root), egal ob das Kommando per MQTT
# (service/router/cmd/#) oder per GUI-Klick (ueber die Kommando-Dropbox
# in $CACHE_DIR, siehe process_gui_commands() dort) ankam - beide Wege
# landen bei genau demselben Code, keine zwei Implementierungen, die
# auseinanderlaufen koennten.
#
# WICHTIG (Sicherheit/Architektur): das CGI-Skript
# (www/cgi-bin/rut-agent-api) laeuft unter uhttpd als unprivilegierter
# User (UID 575) - es kann diese Funktionen NICHT direkt aufrufen
# (uci/reboot/etc. brauchen root). Deshalb zwei getrennte Wege:
#   1. Auth: das CGI ruft ubus_login()/ubus_session_valid() unten auf -
#      ein Aufruf an rpcd (ueber den Socket /var/run/ubus/ubus.sock,
#      weltweit rw). rpcd hat die noetigen Capabilities
#      (cap_dac_override/cap_setuid/... trotz eigenem UID 542), um das
#      Passwort gegen /etc/shadow zu pruefen. Das GUI nutzt damit den
#      echten RutOS-Login (root oder ein anderer RutOS-Benutzer).
#   2. Ausfuehrung: die Funktionen hier (dispatch_command etc.) laufen
#      NUR im Daemon (rut-agent.sh, per procd als root gestartet). Das CGI
#      legt fuer Steuer-/Config-/Restart-Aktionen nur eine kleine
#      Kommandodatei in $CMD_DIR ab (nur fuer uhttpd beschreibbar, siehe
#      unten) - der Daemon liest sie in seiner Poll-Schleife
#      (process_gui_commands(), alle ~5s) und ruft dieselben Funktionen
#      wie fuer MQTT-Kommandos auf.
# common.sh selbst kennt darueber hinaus kein eigenes Auth - jede Funktion
# hier ist "trusted caller"-Code, erreichbar nur ueber den Daemon.

: "${MQTT_HOST:=127.0.0.1}"
: "${MQTT_PORT:=1883}"
: "${MQTT_USER:=}"
: "${MQTT_PASS:=}"
: "${MQTT_ENABLED:=1}"
: "${MAC_IFACE:=br-lan}"
: "${CACHE_DIR:=/tmp/rut-agent-cache}"

# mqtt_pub.py/mqtt_sub.py statt mosquitto_pub/mosquitto_sub: auf dem
# RUTX50 (RUTX_R_00.07.25.2) ist 'mosquitto-client' in keinem der aktiven
# opkg-Feeds verfuegbar (siehe docs/technik.md, "MQTT ohne
# mosquitto-client"). Python3 ist vorinstalliert
# (/usr/local/usr/bin/python3) - die beiden Skripte sind ein minimaler
# MQTT-3.1.1-Client (QoS 0, reine Standardbibliothek).
# $LIB_DIR ist zu diesem Zeitpunkt schon vom Aufrufer (Daemon oder
# CGI-Skript) korrekt aufgeloest - siehe deren eigene LIB_DIR-Berechnung
# (dirname-relativ, faellt sonst auf /usr/local/usr/lib/rut-agent
# zurueck). Eigener Default hier nur als letztes Netz, falls common.sh
# je aus einem anderen Kontext heraus eingebunden wird.
MQTT_PUB_BIN="${LIB_DIR:-/usr/local/usr/lib/rut-agent}/mqtt_pub.py"
MQTT_SUB_BIN="${LIB_DIR:-/usr/local/usr/lib/rut-agent}/mqtt_sub.py"
# Dauerhafter Publisher: eine offene Verbindung statt eines neuen
# mqtt_pub.py-Prozesses pro Nachricht - siehe mqtt_pubd.py
# Kopfkommentar. PUB_SPOOL_DIR gehoert root (0700, legt der Dienst selbst
# an), PUBD_PID_FILE zeigt mqtt_pub(), ob der Dienst gerade laeuft.
MQTT_PUBD_BIN="${LIB_DIR:-/usr/local/usr/lib/rut-agent}/mqtt_pubd.py"
PUB_SPOOL_DIR="${CACHE_DIR}/pubq"
PUBD_PID_FILE="${CACHE_DIR}/.pubd.pid"
# Liest 'ubus call gsm.modem<N> info' aus und reicht eine schlanke JSON-
# Zusammenfassung durch - dieselbe Begruendung (Python3 statt sed) wie
# oben, siehe mobile_status.py Kopfkommentar.
MOBILE_STATUS_BIN="${LIB_DIR:-/usr/local/usr/lib/rut-agent}/mobile_status.py"
MULTIWAN_STATUS_BIN="${LIB_DIR:-/usr/local/usr/lib/rut-agent}/multiwan_status.py"
WIFI_CLIENTS_BIN="${LIB_DIR:-/usr/local/usr/lib/rut-agent}/wifi_clients.py"
RESOURCES_STATUS_BIN="${LIB_DIR:-/usr/local/usr/lib/rut-agent}/resources_status.py"
HISTORY_RING_BIN="${LIB_DIR:-/usr/local/usr/lib/rut-agent}/history_ring.py"
WG_CONNECTED_SINCE_BIN="${LIB_DIR:-/usr/local/usr/lib/rut-agent}/wg_connected_since.py"
DATA_USAGE_ANOMALY_BIN="${LIB_DIR:-/usr/local/usr/lib/rut-agent}/data_usage_anomaly.py"
VERSION_FILE="${LIB_DIR:-/usr/local/usr/lib/rut-agent}/VERSION"

# Gemeinsamer Ereignis-Ringpuffer fuer die GUI-Kachel "Ereignisse" -
# buendelt die edge-getriggerten Alerts, die per MQTT nur als
# "aktuellster Stand" (retained Topic), aber nicht als Verlauf vorliegen
# (signal_alert/gps_alert/resources_alert/wireguard_alert, siehe
# log_event() unten). multiwan_alert/wifi_clients/last_reboot haben
# bereits eigene History-Dateien (multiwan_history/
# wifi_clients_history/reboot_history) - die bleiben unangetastet
# bestehen, das GUI fuehrt beim Anzeigen alle zusammen. quota_alert
# bewusst NICHT hier drin - das wird anders als die anderen *_alert-
# Topics bei JEDEM Poll published, nicht edge-getriggert, waere also
# kein "Ereignis" sondern Rauschen. NICHT ueber MQTT (wie die anderen
# *_history-Dateien), nur lokaler Cache.
EVENTS_LOG="${CACHE_DIR}/service_router_events_log"
EVENTS_LOG_MAX=40

# Broker-Zugangsdaten fuer die MQTT-Skripte per Umgebung statt als
# Argumente: so bleiben Leerzeichen/Sonderzeichen erhalten, und das
# Passwort steht nicht in der Prozessliste.
export RUT_MQTT_USER="$MQTT_USER" RUT_MQTT_PASS="$MQTT_PASS"

# CMD_DIR: eigene Kommando-Dropbox, getrennt vom Status-Cache - in einem
# gemeinsamen, fuer alle beschreibbaren Ordner koennte jeder lokale
# Prozess auf dem Router Kommando-/Config-Dateien unterschieben, ohne sich
# am GUI anzumelden. CMD_DIR gehoert exklusiv uhttpd:uhttpd (0700); root
# (der Daemon) umgeht Dateirechte ohnehin.
CMD_DIR="${CACHE_DIR}/cmd"

# Beide Ordner legt nur der Daemon (root) an. Das CGI (UID uhttpd) darf das
# nicht: ihm gehoerte sonst CACHE_DIR, und root wuerde darin Symlinks folgen.
# Ein Ordner, der root nicht gehoert, oder ein Symlink wird entfernt.
#
# Status-Cache: nur root schreibt, alle duerfen lesen (755). CMD_DIR gehoert
# exklusiv uhttpd (0700).
if [ "$(id -u)" = "0" ]; then
	if [ -L "$CACHE_DIR" ] || { [ -e "$CACHE_DIR" ] && [ ! -O "$CACHE_DIR" ]; }; then
		rm -rf "$CACHE_DIR"
	fi
	mkdir -p "$CACHE_DIR" 2>/dev/null
	chmod 755 "$CACHE_DIR" 2>/dev/null
	if [ -L "$CMD_DIR" ] || { [ -e "$CMD_DIR" ] && [ ! -d "$CMD_DIR" ]; }; then
		rm -f "$CMD_DIR"
	fi
	mkdir -p "$CMD_DIR" 2>/dev/null
	chown uhttpd:uhttpd "$CMD_DIR" 2>/dev/null
	chmod 0700 "$CMD_DIR" 2>/dev/null
fi

log() {
	logger -t rut-agent "$*"
}

# Gueltige Werte je Zahlen-/Schalterfeld: ganze Zahl ohne fuehrende Null in
# den Grenzen. Alles andere bricht Shell-Arithmetik oder das JSON von
# agent_config. Gilt fuer CGI (beim Speichern) und Daemon (beim Start).
conf_value_ok() {
	# $1=VARNAME $2=Wert
	case "$1" in
	MQTT_ENABLED | WG_ENABLED) case "$2" in 0 | 1) return 0 ;; *) return 1 ;; esac ;;
	MQTT_PORT) _min=1 _max=65535 ;;
	POLL_INTERVAL_SYSTEM | POLL_INTERVAL_DATAUSAGE | WG_INTERVAL) _min=5 _max=86400 ;;
	HANDSHAKE_TIMEOUT) _min=1 _max=86400 ;;
	*) return 0 ;;
	esac
	case "$2" in '' | 0* | *[!0-9]* | ???????*) return 1 ;; esac
	[ "$2" -ge "$_min" ] && [ "$2" -le "$_max" ]
}

# $1=Kategorie (z.B. "signal","gps","resources","wireguard") $2=fertig
# formatiertes, menschenlesbares Label -> Eintrag an EVENTS_LOG anhaengen
# (siehe dortigen Kommentar). Label wird hier fertig uebergeben statt aus
# Rohwerten zusammengebaut - jeder Aufrufer kennt seinen eigenen Kontext
# (Schwellwerte, Einheiten) schon selbst, ein generischer Formatierer
# waere hier nur unnoetige Indirektion.
log_event() {
	category="$1"
	label="$2"
	"$HISTORY_RING_BIN" "$EVENTS_LOG" "$EVENTS_LOG_MAX" "{\"category\":\"$(json_esc "$category")\",\"label\":\"$(json_esc "$label")\"}" 2>/dev/null
}

# Minimalste JSON-String-Escapes (Backslash, Anfuehrungszeichen) - reicht
# fuer Betreibername/Hostname/etc., keine vollstaendige JSON-Bibliothek.
json_esc() {
	printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'
}

# Fuehrende/nachgestellte Leerzeichen entfernen - RutOS liefert Textfelder
# nicht immer sauber leer, sondern gelegentlich als einzelnes Leerzeichen
# (z.B. "operator": " " statt "").
trim() {
	printf '%s' "$1" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//'
}

# Published UND cached lokal unter $CACHE_DIR/<topic-mit-_-statt-/> - das
# GUI-Backend liest bei "status" nur aus diesem Cache (kein erneutes
# gsmctl/ubus/wg beim Seitenaufruf noetig, bleibt auch nutzbar wenn der
# MQTT-Broker gerade nicht erreichbar ist).
# Laeuft der dauerhafte Publisher? Nur dann lohnt die Warteschlange.
# Als UID 575 (CGI) schlaegt kill -0 auf den root-Prozess fehl - das CGI
# versendet dann selbst, ohne Zugriff auf die root-Ablage.
pubd_alive() {
	[ -r "$PUBD_PID_FILE" ] || return 1
	read -r _pubd_pid <"$PUBD_PID_FILE" 2>/dev/null || return 1
	case "$_pubd_pid" in '' | *[!0-9]*) return 1 ;; esac
	kill -0 "$_pubd_pid" 2>/dev/null
}

# Nachricht in die Warteschlange von mqtt_pubd.py legen. Erst unter
# verstecktem Namen schreiben (".m.XXXXXX", ignoriert der Dienst), dann
# per mv atomar freigeben - so liest der Dienst nie eine halbe Datei,
# auch wenn Hauptschleife und Listener-Subshell gleichzeitig senden.
# mktemp liefert eindeutige Namen, die Reihenfolge ergibt sich aus der
# mtime (ns). Rueckgabe != 0: Aufrufer versendet selbst (Einzelversand).
mqtt_pub_spool() {
	# $1=topic $2=payload $3=retain(0/1)
	pubd_alive || return 1
	[ -d "$PUB_SPOOL_DIR" ] || return 1
	_sp_retain=0
	[ "$3" = "1" ] && _sp_retain=1
	_sp_tmp="$(mktemp "${PUB_SPOOL_DIR}/.m.XXXXXX" 2>/dev/null)" || return 1
	if printf '%s %s\n%s' "$_sp_retain" "$1" "$2" >"$_sp_tmp" 2>/dev/null &&
		mv "$_sp_tmp" "${PUB_SPOOL_DIR}/${_sp_tmp##*/.m.}" 2>/dev/null; then
		return 0
	fi
	rm -f "$_sp_tmp" 2>/dev/null
	return 1
}

# Startet mqtt_pubd.py im Hintergrund, falls er nicht schon laeuft. Der
# Dienst ist Kind dieses Shell-Prozesses (gleiche Prozessgruppe), wird
# also von cleanup() in rut-agent.sh mit beendet und beendet sich selbst,
# wenn er verwaist.
start_pubd() {
	[ "$MQTT_ENABLED" = "1" ] || return 0
	pubd_alive && return 0
	"$MQTT_PUBD_BIN" -h "$MQTT_HOST" -p "$MQTT_PORT" \
		--spool "$PUB_SPOOL_DIR" --pidfile "$PUBD_PID_FILE" &
}

mqtt_pub() {
	# $1=topic $2=payload $3=retain(0/1, Default 1)
	topic="$1"
	payload="$2"
	retain="${3:-1}"
	# MQTT_ENABLED=0: kein Broker-Verkehr, aber weiterhin lokal cachen -
	# GUI/Status bleiben so unabhaengig vom Broker nutzbar (dieselbe
	# Cache-Datei, die z.B. die CGI-status-Aktion liest).
	if [ "$MQTT_ENABLED" = "1" ]; then
		# Erst die Warteschlange des dauerhaften Publishers (mqtt_pubd.py),
		# nur wenn das nicht geht der Einzelversand.
		mqtt_pub_spool "$topic" "$payload" "$retain" || {
			flag=""
			[ "$retain" = "1" ] && flag="-r"
			# shellcheck disable=SC2086
			"$MQTT_PUB_BIN" -h "$MQTT_HOST" -p "$MQTT_PORT" $flag -t "$topic" -m "$payload" \
				|| log "publish auf $topic fehlgeschlagen"
		}
	fi
	safe="$(printf '%s' "$topic" | tr '/' '_')"
	printf '%s' "$payload" >"${CACHE_DIR}/${safe}" 2>/dev/null
}

# ---------------------------------------------------------------------------
# ubus-Session-Login (echter RUT-Benutzer statt GUI_TOKEN) - siehe
# Kopfkommentar. 'session login' ist laut
# /usr/share/rpcd/acl.d/unauthenticated.json auch ohne vorherige Session
# offen; rpcd prueft das Passwort selbst gegen /etc/shadow. Falsches
# Passwort: "(Permission denied)" und Exit-Code != 0; richtiges: JSON mit
# "ubus_rpc_session".
ubus_login() {
	# $1=Benutzername $2=Passwort $3=Timeout in s (Default 1800) -> Session-ID
	# auf stdout bei Erfolg (Exit 0), nichts bei falschen Zugangsdaten/Fehler
	# (Exit 1).
	user="$(json_esc "$1")"
	pass="$(json_esc "$2")"
	to="${3:-1800}"
	out="$(ubus call session login "{\"username\":\"$user\",\"password\":\"$pass\",\"timeout\":$to}" 2>/dev/null)" || return 1
	sid="$(printf '%s' "$out" | sed -n 's/.*"ubus_rpc_session"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')"
	[ -n "$sid" ] || return 1
	printf '%s' "$sid"
}

# $1=Session-ID -> Exit 0 wenn die Session (noch) existiert und nicht
# abgelaufen ist, sonst 1.
#
# Reicht NUR fuer lesende Aktionen (status/config/logs) - fuer
# schreibende/steuernde Aktionen zusaetzlich ubus_session_group() pruefen
# (siehe rut-agent-api). Die ubus-ACL schuetzt diesen Ausfuehrungspfad
# nicht: rut-agent-api legt Steuer-/Config-Kommandos nur als Datei in der
# Kommando-Dropbox ab, die der Daemon (root) ohne weitere Rechtepruefung
# abarbeitet.
ubus_session_valid() {
	sid="$1"
	[ -n "$sid" ] || return 1
	ubus call session get "{\"ubus_rpc_session\":\"$(json_esc "$sid")\"}" >/dev/null 2>&1
}

# $1=Session-ID -> die rpcd-Gruppe dieser Session ("root"/"admin"/"user",
# je nach RutOS-Benutzerkonto, siehe 'uci show rpcd' auf dem Router) auf
# stdout, oder leer bei ungueltiger/unbekannter Session. rpcd speichert
# Benutzername und Gruppe in den Session-Daten
# ('ubus call session get {...,"keys":["group"]}' ->
# {"values":{"group":"root"}}) - Grundlage der Rollenpruefung. RutOS'
# eigene "user"-Gruppe ist per ACL u.a. von "network*" ausgeschlossen
# (uci show rpcd); relevant nur, wenn ein so eingeschraenktes Konto
# angelegt ist.
ubus_session_group() {
	sid="$1"
	[ -n "$sid" ] || return 1
	ubus -S call session get "{\"ubus_rpc_session\":\"$(json_esc "$sid")\",\"keys\":[\"group\"]}" 2>/dev/null |
		sed -n 's/.*"group":"\([^"]*\)".*/\1/p'
}

iface_up() {
	ubus -S call "network.interface.$1" status 2>/dev/null | grep -q '"up":[[:space:]]*true'
}

# Genau eines von mob1s1a1/mob1s2a1 ist "up", wenn die zugehoerige SIM
# aktiv ist.
get_active_sim() {
	if iface_up mob1s1a1; then
		echo 1
	elif iface_up mob1s2a1; then
		echo 2
	fi
}

# ---------------------------------------------------------------------------
# Steuerbefehle
# ---------------------------------------------------------------------------
# Erkennt das Band eines wifi-device-Radios (radio0/radio1/...) ueber das
# 'band'-Feld ('2g'/'5g', OpenWrt ~21.02+) mit Fallback auf das aeltere
# 'hwmode'-Feld. Auf dem RUTX50 (RUTX_R_00.07.25.2) gibt es kein
# 'band'-Feld, dort greift der Fallback.
radio_band() {
	radio="$1"
	b="$(uci get "${radio}.band" 2>/dev/null)"
	case "$b" in
	2g) echo 24; return ;;
	5g) echo 5; return ;;
	esac
	hw="$(uci get "${radio}.hwmode" 2>/dev/null)"
	case "$hw" in
	11g | 11b | 11bg | 11ng | 11bgn) echo 24; return ;;
	11a | 11na | 11ac | 11an | 11ax) echo 5; return ;;
	esac
	echo ""
}

# Schaltet die Radios (wifi-device, ganzer Funk aus/an - nicht nur eine
# einzelne SSID) passend zu $1: "all" (beide Baender) oder "24"/"5" fuer
# ein einzelnes Band. $2 = "1"=an "0"=aus.
set_wifi_radios() {
	filter="$1"
	val="$2"
	disabled=1
	[ "$val" = "1" ] && disabled=0
	found=0
	for radio in $(uci show wireless 2>/dev/null | grep '=wifi-device$' | cut -d= -f1); do
		if [ "$filter" != "all" ]; then
			[ "$(radio_band "$radio")" = "$filter" ] || continue
		fi
		uci set "${radio}.disabled=${disabled}"
		found=1
	done
	if [ "$found" = "0" ]; then
		log "set_wifi_radios($filter): kein passendes Radio in 'uci show wireless' gefunden"
		return 1
	fi
	uci commit wireless
	wifi reload >/dev/null 2>&1 || /etc/init.d/network reload >/dev/null 2>&1
	return 0
}

# Globaler Hauptschalter fuer WLAN: schreibt beide Baender gemeinsam
# (passend zur ODER-Anzeige in radios_enabled() unten).
set_wifi() {
	val="$1" # "1"=an "0"=aus, beide Baender
	set_wifi_radios all "$val" && mqtt_pub "service/router/wifi_state" "$val"
}

# $1 = "all"/"24"/"5" - Exit 0 sobald MINDESTENS EIN passendes Radio
# aktiv ist (disabled != 1), sonst Exit 1. Reine Leseabfrage (kein uci
# set), fuer publish_switch_states() unten.
#
# Bewusst ODER, nicht UND: "WLAN (beide Baender)" ist ein Hauptschalter,
# der beim Schreiben (set_wifi(), oben) beide Baender gemeinsam an/aus
# schaltet - als ANZEIGE soll er aber "an" zeigen, sobald irgendein Band
# sendet, nicht nur wenn beide gleichzeitig an sind.
radios_enabled() {
	filter="$1"
	for radio in $(uci show wireless 2>/dev/null | grep '=wifi-device$' | cut -d= -f1); do
		if [ "$filter" != "all" ]; then
			[ "$(radio_band "$radio")" = "$filter" ] || continue
		fi
		[ "$(uci get "${radio}.disabled" 2>/dev/null)" != "1" ] && return 0
	done
	return 1
}

# 2.4GHz und 5GHz sind zusaetzlich einzeln schaltbar, als eigene
# Kommandos neben dem kombinierten "wifi" oben.
set_wifi_24() {
	val="$1"
	set_wifi_radios 24 "$val" && mqtt_pub "service/router/wifi24_state" "$val"
}

set_wifi_5() {
	val="$1"
	set_wifi_radios 5 "$val" && mqtt_pub "service/router/wifi5_state" "$val"
}

# network.mob1sXa1.disabled ist ein Analogieschluss aus dem WLAN-Pfad.
# Nicht am Geraet bestaetigt (kein Schreibtest), dass 'uci commit
# network' + ifup/ifdown dafuer ausreicht.
#
# Bewusst unabhaengig vom aktiven SIM-Slot: nach dem Abschalten ist kein
# Interface mehr "up", der Slot liesse sich beim Einschalten nicht mehr
# bestimmen. Deshalb schaltet AUS beide Slots ab und merkt sich in der
# uci-Option "rut_agent_off", welche Interfaces wir selbst abgeschaltet
# haben. EIN gibt genau diese wieder frei; ohne Merker (z.B. von Hand
# abgeschaltet) alle abgeschalteten.
set_mobile_data() {
	val="$1" # "1"=an "0"=aus
	marked=0
	for iface in mob1s1a1 mob1s2a1; do
		[ "$(uci get "network.${iface}.rut_agent_off" 2>/dev/null)" = "1" ] && marked=1
	done
	for iface in mob1s1a1 mob1s2a1; do
		[ -n "$(uci get "network.${iface}" 2>/dev/null)" ] || continue
		disabled="$(uci get "network.${iface}.disabled" 2>/dev/null)"
		if [ "$val" = "1" ]; then
			if [ "$marked" = "1" ]; then
				[ "$(uci get "network.${iface}.rut_agent_off" 2>/dev/null)" = "1" ] || continue
			else
				[ "$disabled" = "1" ] || continue
			fi
			uci set "network.${iface}.disabled=0"
			uci delete "network.${iface}.rut_agent_off" 2>/dev/null
		else
			[ "$disabled" = "1" ] && continue
			uci set "network.${iface}.disabled=1"
			uci set "network.${iface}.rut_agent_off=1"
		fi
	done
	uci commit network
	for iface in mob1s1a1 mob1s2a1; do
		if [ "$val" != "1" ]; then
			ifdown "$iface" >/dev/null 2>&1
		elif [ "$(uci get "network.${iface}.disabled" 2>/dev/null)" = "0" ]; then
			ifup "$iface" >/dev/null 2>&1
		fi
	done
	mqtt_pub "service/router/mobile_data_state" "$val"
}

# "1" wenn Mobildaten an sind: ein Slot ist verbunden, oder keiner der
# beiden ist abgeschaltet.
mobile_data_state() {
	if [ -z "$(get_active_sim)" ]; then
		for iface in mob1s1a1 mob1s2a1; do
			[ "$(uci get "network.${iface}.disabled" 2>/dev/null)" = "1" ] && { echo 0; return; }
		done
	fi
	echo 1
}

# Startet die Mobilfunk-Verbindung neu (Modem-Ebene, nicht nur ifdown/
# ifup wie set_mobile_data) - dasselbe ubus-Kommando, das RutOS' eigene
# Seite "Network > Mobile > Connection Status" hinter ihrem "Restart
# connection"-Button aufruft ('ubus -v list mobifd.modem0':
# "reset_conn":{} - kein Parameter noetig).
restart_mobile_connection() {
	ubus call mobifd.modem0 reset_conn >/dev/null 2>&1
	log "Mobilfunk-Verbindung neu gestartet (mobifd.modem0 reset_conn)."
}

# Published den TATSAECHLICHEN aktuellen Schalterzustand (aus uci
# gelesen), nicht nur den zuletzt per Kommando gesetzten Wert: sonst
# fehlten die Cache-Dateien nach einem Dienst-Neustart, solange nie
# geschaltet wurde, und das GUI zeigte faelschlich "aus". Der Daemon ruft
# dies bei jedem System-Poll auf, damit auch Aenderungen ueber die
# RutOS-Oberflaeche sichtbar werden.
publish_switch_states() {
	v=0; radios_enabled all && v=1
	mqtt_pub "service/router/wifi_state" "$v"
	v=0; radios_enabled 24 && v=1
	mqtt_pub "service/router/wifi24_state" "$v"
	v=0; radios_enabled 5 && v=1
	mqtt_pub "service/router/wifi5_state" "$v"

	mqtt_pub "service/router/mobile_data_state" "$(mobile_data_state)"
}

# /usr/bin/sim_switch ist auf dem RUTX50 vorhanden.
switch_sim() {
	slot="$1"
	if [ -x /usr/bin/sim_switch ]; then
		/usr/bin/sim_switch "sim${slot}"
	else
		log "switch_sim: /usr/bin/sim_switch nicht gefunden - siehe docs/technik.md"
	fi
}

do_reboot() {
	log "Reboot ausgeloest (MQTT-Kommando oder GUI)."
	reboot
}

# ---------------------------------------------------------------------------
# Speedtest (RutOS-eigenes Binary /usr/bin/speedtest, getriggert ueber
# das ubus-Objekt "speedtest"). 'ubus call speedtest run' liefert SOFORT
# nur {"code":"0"} und startet den Test als eigenen Hintergrundprozess -
# Fortschritt/Ergebnis stehen AUSSCHLIESSLICH in /tmp/speedtest.json (kein
# passendes ubus-Event). state-Werte:
# FINDING_SERVER -> TESTING_DOWNLOAD -> TESTING_UPLOAD -> COOLDOWN ->
# FINISHED. avgDownloadSpeed/avgUploadSpeed sind Bytes/s, nicht Bit/s -
# hier nach Mbit/s umgerechnet. Kein Ping/Latenz-Feld vorhanden.
# ---------------------------------------------------------------------------
SPEEDTEST_RESULT_FILE="/tmp/speedtest.json"

speedtest_state_json() {
	[ -r "$SPEEDTEST_RESULT_FILE" ] || { printf '{"state":"idle"}'; return; }
	raw="$(cat "$SPEEDTEST_RESULT_FILE" 2>/dev/null)"
	[ -n "$raw" ] || { printf '{"state":"idle"}'; return; }
	state="$(printf '%s' "$raw" | sed -n 's/.*"state"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')"
	server="$(printf '%s' "$raw" | sed -n 's/.*"serverURL"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')"
	dl_bps="$(printf '%s' "$raw" | sed -n 's/.*"avgDownloadSpeed"[[:space:]]*:[[:space:]]*\([0-9]*\).*/\1/p')"
	ul_bps="$(printf '%s' "$raw" | sed -n 's/.*"avgUploadSpeed"[[:space:]]*:[[:space:]]*\([0-9]*\).*/\1/p')"
	dl_mbps="null"
	ul_mbps="null"
	[ -n "$dl_bps" ] && dl_mbps="$(awk "BEGIN{printf \"%.2f\", $dl_bps*8/1000000}")"
	[ -n "$ul_bps" ] && ul_mbps="$(awk "BEGIN{printf \"%.2f\", $ul_bps*8/1000000}")"
	printf '{"state":"%s","server":"%s","download_mbps":%s,"upload_mbps":%s}' \
		"$(json_esc "${state:-unknown}")" "$(json_esc "$server")" "$dl_mbps" "$ul_mbps"
}

# Laeuft als eigener Hintergrundprozess (Aufrufstelle in dispatch_command
# unten haengt "&" an) - blockiert damit NICHT die Hauptschleife bzw. den
# Kommando-Listener, ein voller Testlauf (Server-Suche+Down+Up+Cooldown)
# dauert insgesamt ca. 20-40s. Pollt alle 2s, Sicherheitsnetz bei 90s
# falls das Binary haengt.
run_speedtest_async() {
	mqtt_pub "service/router/speedtest" '{"state":"starting"}' 0
	rm -f "$SPEEDTEST_RESULT_FILE" 2>/dev/null
	ubus call speedtest run '{"time":10}' >/dev/null 2>&1
	i=0
	while [ "$i" -lt 45 ]; do
		sleep 2
		i=$((i + 1))
		payload="$(speedtest_state_json)"
		case "$payload" in
		*'"state":"FINISHED"'*)
			mqtt_pub "service/router/speedtest" "$payload" 1
			return
			;;
		*'"state":"idle"'*) ;;
		*)
			mqtt_pub "service/router/speedtest" "$payload" 0
			;;
		esac
	done
	mqtt_pub "service/router/speedtest" '{"state":"timeout"}' 0
	log "Speedtest: kein Ergebnis nach 90s, abgebrochen."
}

# Setzt/ersetzt VARNAME="wert" in $CONF - eine vorhandene (auch
# auskommentierte) Zeile wird entfernt und die neue ans Ende angehaengt
# (kein sed-Ersetzen mit eingebettetem Wert). Laeuft nur im Daemon (root,
# per process_gui_commands()), das CGI kann $CONF nicht schreiben.
#
# SICHERHEIT: $CONF wird beim Dienst-Start per '. "$CONF"' als root
# ausgefuehrt - ein Wert mit eingebettetem " koennte die Zuweisung
# vorzeitig beenden und Text als Shell-Befehl ausfuehren. Deshalb:
#   1. Kontrollzeichen (Zeilenumbrueche) aus dem Wert entfernen - kein
#      Feld braucht einen Zeilenumbruch, der die einzeilige
#      VARNAME="..."-Zuweisung aufbrechen und eine eigene, separat
#      ausgefuehrte Zeile einschleusen koennte.
#   2. Fuer eine doppelt gequotete sh-Zuweisung escapen: genau die vier
#      Zeichen mit Sonderbedeutung dort (\, $, `, "). Reihenfolge
#      wichtig - Backslash zuerst, sonst werden die eigenen Escapes
#      nochmal escaped.
# varname selbst kommt ausschliesslich aus process_gui_commands()'
# fester Feldnamen-Allowlist (nur [A-Za-z0-9_]) - trotzdem hier
# zusaetzlich geprueft, falls conf_set() je von anderswo aufgerufen wird.
conf_set() {
	varname="$1"
	value="$2"
	case "$varname" in
	*[!A-Za-z0-9_]* | "")
		log "conf_set(): ungueltiger Variablenname '$varname' ignoriert."
		return 1
		;;
	esac
	value="$(printf '%s' "$value" | tr -d '\n\r')"
	esc_value="$(printf '%s' "$value" | sed -e 's/\\/\\\\/g' -e 's/\$/\\$/g' -e 's/`/\\`/g' -e 's/"/\\"/g')"
	tmp="${CONF}.tmp.$$"
	{ grep -v "^${varname}=" "$CONF" 2>/dev/null | grep -v "^# ${varname}="; } >"$tmp" 2>/dev/null
	printf '%s="%s"\n' "$varname" "$esc_value" >>"$tmp"
	# $CONF traegt MQTT_PASS im Klartext, daher chmod 600 (siehe
	# install.sh/ipk/postinst) - 'mv' wuerde sonst die umask-Rechte der
	# frisch angelegten $tmp uebernehmen (typischerweise 644, also
	# weltlesbar) statt die des ersetzten Originals beizubehalten.
	chmod 600 "$tmp" 2>/dev/null
	mv -f "$tmp" "$CONF"
}

# Ein Dispatcher fuer beide Aufrufer: der Daemon reicht hier ankommende
# MQTT-Kommandos (service/router/cmd/<control> -> value) rein, das
# GUI-Backend (rut-agent-api) reicht hier Klicks rein - exakt derselbe
# Code, damit "per MQTT geschaltet" und "per GUI geschaltet" nie
# auseinanderlaufen koennen. Gibt 0 bei bekanntem Kommando+Wert zurueck,
# 1 bei unbekanntem Kommando/Wert (fuer die HTTP-Antwort des GUI-Backends).
dispatch_command() {
	control="$1"
	value="$2"
	case "$control" in
	wifi)
		case "$value" in
		1 | 0) set_wifi "$value" ;;
		*) log "unbekannter wifi-Wert: $value"; return 1 ;;
		esac
		;;
	wifi24)
		case "$value" in
		1 | 0) set_wifi_24 "$value" ;;
		*) log "unbekannter wifi24-Wert: $value"; return 1 ;;
		esac
		;;
	wifi5)
		case "$value" in
		1 | 0) set_wifi_5 "$value" ;;
		*) log "unbekannter wifi5-Wert: $value"; return 1 ;;
		esac
		;;
	mobile-data)
		case "$value" in
		1 | 0) set_mobile_data "$value" ;;
		*) log "unbekannter mobile-data-Wert: $value"; return 1 ;;
		esac
		;;
	sim)
		case "$value" in
		1 | 2) switch_sim "$value" ;;
		*) log "unbekannter sim-Wert: $value"; return 1 ;;
		esac
		;;
	reboot)
		do_reboot
		;;
	speedtest)
		case "$value" in
		1) run_speedtest_async & ;;
		*) log "unbekannter speedtest-Wert: $value"; return 1 ;;
		esac
		;;
	mobile-restart)
		restart_mobile_connection
		;;
	*)
		log "unbekanntes Kommando: $control"
		return 1
		;;
	esac
	return 0
}
