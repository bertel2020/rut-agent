#!/bin/sh
# rut-agent.sh - laeuft direkt auf dem RUTX50 (RutOS/BusyBox ash).
#
# Sammelt die Werte des Routers LOKAL ueber gsmctl/ubus/uci/proc und
# published sie per MQTT unter service/router/... Abonniert die
# Kommando-Topics service/router/cmd/<wifi|mobile-data|sim|...>.
#
# Laeuft als procd-Dienst, siehe /etc/init.d/rut-agent. Steuerbefehle
# und MQTT-Grundfunktionen liegen in ../lib/rut-agent/common.sh -
# dieselben Funktionen nutzt auch www/cgi-bin/rut-agent-api (das
# GUI-Backend), damit "Schalter per MQTT-Kommando" und "Schalter per GUI"
# nicht zwei getrennte Implementierungen sind.
#
# STAND 2026-09-20: per probe.sh auf einem echten RUTX50 (Firmware
# RUTX_R_00.07.25.2) gegengeprueft. Bestaetigt, nicht mehr UNSICHER:
# get_serial_number (gsmctl -a == cache.serial_num), get_active_sim/
# iface_up (ubus call network.interface.mob1sXa1 status liefert "up"
# exakt wie angenommen), radio_band (hwmode='11g'/'11a', kein 'band'-Feld
# vorhanden - der Fallback-Pfad ist der tatsaechlich genutzte), sim_switch
# (/usr/bin/sim_switch existiert auf RUTX50, nicht nur RUTX11), uhttpds
# cgi-bin (cgi_prefix='/cgi-bin', aktiv). publish_data_usage nutzt jetzt
# das live gefundene ubus-Objekt "mdcollect" (siehe dort).
#
# WEITERHIN UNSICHER (nur strukturell plausibel, nicht per Schreibtest
# bestaetigt - probe.sh ist bewusst rein lesend):
#   - set_mobile_data (in common.sh) - uci-Pfad network.mob1sXa1.disabled
#     existiert als Feld, aber ob der Toggle tatsaechlich greift, ist
#     nur per echtem Schreibtest zu klaeren.

set -u

CONF="${1:-/etc/rut-agent.conf}"
if [ ! -r "$CONF" ]; then
	echo "Config nicht gefunden oder nicht lesbar: $CONF" >&2
	exit 1
fi
. "$CONF"

LIB_DIR="$(dirname "$0")/../lib/rut-agent"
[ -r "${LIB_DIR}/common.sh" ] || LIB_DIR="/usr/local/usr/lib/rut-agent"
. "${LIB_DIR}/common.sh"

: "${POLL_INTERVAL_SYSTEM:=30}"
: "${POLL_INTERVAL_DATAUSAGE:=900}"
: "${WG_ENABLED:=1}"
: "${WG_INTERVAL:=60}"
: "${HANDSHAKE_TIMEOUT:=180}"

# Von Hand oder von aelteren Versionen gespeicherte ungueltige Werte durch
# die Vorgaben ersetzen, statt an ihnen abzustuerzen.
sanitize_config() {
	for _def in MQTT_ENABLED:1 MQTT_PORT:1883 POLL_INTERVAL_SYSTEM:30 \
		POLL_INTERVAL_DATAUSAGE:900 WG_ENABLED:1 WG_INTERVAL:60 HANDSHAKE_TIMEOUT:180; do
		_name="${_def%%:*}"
		eval "_value=\$$_name"
		conf_value_ok "$_name" "$_value" && continue
		log "Ungueltiger Wert fuer ${_name}: '${_value}' - nutze ${_def#*:}"
		eval "$_name=${_def#*:}"
	done
}
sanitize_config

CMD_TOPIC_PREFIX="service/router/cmd/"
AGENT_STATUS_TOPIC="service/router/agent_status"

# ---------------------------------------------------------------------------
# Datenquellen (nur hier gebraucht, daher nicht in common.sh)
# ---------------------------------------------------------------------------
get_uptime_s() {
	awk '{print int($1)}' /proc/uptime 2>/dev/null
}

get_signal_dbm() {
	# 'gsmctl -q' liefert VIER Zeilen (RSSI/RSRP/SINR/RSRQ), nicht einen
	# bloßen Wert - live am Geraet gefunden (2026-09-20): das alte
	# 'tr -dc' allein verklebte alle vier Zahlen zu Datenmuell
	# ("signal_dbm":-69-9910-10). Nur die RSSI-Zeile herausgreifen.
	gsmctl -q 2>/dev/null | sed -n 's/^RSSI:[[:space:]]*//p' | tr -dc '0-9-'
}

get_temperature_c() {
	# gsmctl -c liefert 0.1-Grad-Einheiten - bestaetigt durch live am Geraet
	# beobachtete Werte (Services > Data to Server, GSM-Eingabetyp: "temp":
	# 350 bei 35.0 C), nicht nur aus der Doku abgeleitet.
	raw="$(gsmctl -c 2>/dev/null | tr -dc '0-9-')"
	[ -n "$raw" ] && awk "BEGIN{printf \"%.1f\", $raw/10}"
}

get_hostname() {
	trim "$(uci get system.@system[0].hostname 2>/dev/null)"
}

get_operator() {
	trim "$(gsmctl -o 2>/dev/null)"
}

# gsmctl -o ("operator") liefert live beobachtet manchmal nur Leerzeichen/
# leer, obwohl das Modem den Provider sehr wohl kennt - 'ubus call
# gsm.modem0 get_service_provider' liefert dann trotzdem "provider_name"
# (live: "congstar"). Eigenes ubus-Objekt statt gsmctl, weil gsmctl dafuer
# keinen Schalter hat.
get_provider() {
	raw="$(ubus -S call gsm.modem0 get_service_provider 2>/dev/null)"
	[ -z "$raw" ] && return
	trim "$(printf '%s' "$raw" | sed -n 's/.*"provider_name":"\([^"]*\)".*/\1/p')"
}

# UNSICHER: gsmctl -a liefert die Modem-Seriennummer, nicht zwingend die
# Router-Seriennummer (Aufdruck auf dem Geraet) - im alten Modbus-Feld
# war das nicht zweifelsfrei getrennt. Mit probe.sh pruefen.
get_serial_number() {
	trim "$(gsmctl -a 2>/dev/null)"
}

# gsmctl -i liefert die Modem-IMEI - live bestaetigt (2026-09-21), passt
# zum "imei"-Feld aus 'ubus call gsm.modem0 info' (info.cache.imei).
get_imei() {
	trim "$(gsmctl -i 2>/dev/null)"
}

get_mac_address() {
	trim "$(cat "/sys/class/net/${MAC_IFACE}/address" 2>/dev/null)"
}

get_network_reg_info() {
	trim "$(gsmctl -g 2>/dev/null)"
}

get_network_type() {
	trim "$(gsmctl -t 2>/dev/null)"
}

# ---------------------------------------------------------------------------
# Publish
# ---------------------------------------------------------------------------
# Ersetzt do_config()'s frueheren direkten Lesezugriff auf $CONF im
# CGI-Skript (das $CONF als UID 575 nicht mehr lesen kann - siehe
# common.sh Kopfkommentar). Der Daemon (der $CONF ja schon eingelesen
# hat) published den aktuellen, secret-bereinigten Stand hierher; das
# GUI liest ihn wie jeden anderen Status-Wert aus dem Cache. Wird beim
# Start UND nach jeder per GUI geaenderten Config-Zeile neu aufgerufen
# (siehe process_gui_commands).
publish_agent_config() {
	pw_set="false"
	[ -n "${MQTT_PASS:-}" ] && pw_set="true"
	wg="false"
	[ "$WG_ENABLED" = "1" ] && wg="true"
	mqtt_on="false"
	[ "$MQTT_ENABLED" = "1" ] && mqtt_on="true"
	version_v="$(trim "$(cat "$VERSION_FILE" 2>/dev/null)")"
	payload="{\"version\":\"$(json_esc "${version_v:-unbekannt}")\",\"mqtt_enabled\":${mqtt_on},\"mqtt_host\":\"$(json_esc "${MQTT_HOST:-}")\",\"mqtt_port\":${MQTT_PORT:-1883},\"mqtt_user\":\"$(json_esc "${MQTT_USER:-}")\",\"mqtt_pass_set\":${pw_set},\"mac_iface\":\"$(json_esc "${MAC_IFACE:-}")\",\"poll_interval_system\":${POLL_INTERVAL_SYSTEM},\"poll_interval_datausage\":${POLL_INTERVAL_DATAUSAGE},\"wg_enabled\":${wg},\"wg_interval\":${WG_INTERVAL},\"handshake_timeout\":${HANDSHAKE_TIMEOUT},\"start_count\":${start_count:-1}}"
	mqtt_pub "service/router/agent_config" "$payload"
}

# Druckfertige, secret-bereinigte Kopie der aktuellen Config fuers GUI
# (Admin-Tab, Button "Config exportieren") - rein lokal wie
# resources_history, NICHT ueber MQTT. MQTT_PASS erscheint nie im
# Klartext (nur ob gesetzt), damit ein Export nicht versehentlich das
# Broker-Passwort preisgibt. Dateiname mit fuehrendem Punkt, damit
# do_status()'s generischer Cache-Scan sie NICHT als eigenen Status-Topic
# auffasst (siehe rut-agent-api's do_status()-Kommentar) - Zugriff nur
# gezielt ueber action=config_export.
publish_config_export() {
	pass_line="MQTT_PASS=\"\""
	[ -n "${MQTT_PASS:-}" ] && pass_line="MQTT_PASS=\"***gesetzt, siehe Router***\""
	{
		printf '# rut-agent - Konfiguration (Export, automatisch erzeugt)\n'
		printf '# Erzeugt: %s   Version: %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$(trim "$(cat "$VERSION_FILE" 2>/dev/null)")"
		printf '# Quelle: /etc/rut-agent.conf auf diesem Router - MQTT_PASS bewusst nicht im Klartext enthalten.\n\n'
		printf 'MQTT_HOST="%s"\n' "${MQTT_HOST:-}"
		printf 'MQTT_PORT="%s"\n' "${MQTT_PORT:-1883}"
		printf 'MQTT_USER="%s"\n' "${MQTT_USER:-}"
		printf '%s\n' "$pass_line"
		printf 'MQTT_ENABLED=%s\n' "${MQTT_ENABLED:-1}"
		printf 'MAC_IFACE="%s"\n' "${MAC_IFACE:-}"
		printf 'POLL_INTERVAL_SYSTEM=%s\n' "$POLL_INTERVAL_SYSTEM"
		printf 'POLL_INTERVAL_DATAUSAGE=%s\n' "$POLL_INTERVAL_DATAUSAGE"
		printf 'WG_ENABLED=%s\n' "$WG_ENABLED"
		printf 'WG_INTERVAL=%s\n' "$WG_INTERVAL"
		printf 'HANDSHAKE_TIMEOUT=%s\n' "$HANDSHAKE_TIMEOUT"
	} >"${CACHE_DIR}/.config_export" 2>/dev/null
}

# Nach dem Speichern den Stand aus der DATEI veroeffentlichen, nicht die beim
# Start eingelesenen Werte - sonst zeigt das GUI die alten an und schreibt sie
# beim naechsten Speichern zurueck. Subshell: der laufende Dienst arbeitet bis
# zum Neustart mit seinen bisherigen Werten weiter.
publish_saved_config() {
	(
		. "$CONF"
		sanitize_config
		publish_agent_config
		publish_config_export
	)
}

# Dropbox-Konsument fuers GUI (rut-agent-api schreibt hier hinein,
# siehe common.sh Kopfkommentar "Ausfuehrung") - laeuft im Daemon (root),
# einmal pro Hauptschleifen-Tick (~5s). Eine Kommandodatei pro Aktion,
# Dateiname traegt Art+Ziel, Inhalt ist der Wert:
#   _cmd_control_<control>   Inhalt=value  -> dispatch_command (gemeinsam
#                             mit dem MQTT-Kommandopfad service/router/cmd/#)
#   _cmd_control_restart-self               -> Dienst sauber beenden,
#                             procd startet ihn neu (respawn, siehe
#                             /etc/init.d/rut-agent)
#   _cmd_config_<VARNAME>    Inhalt=value  -> conf_set() in $CONF
process_gui_commands() {
	for f in "${CMD_DIR}"/_cmd_*; do
		# Nur echte Dateien: ein Symlink wuerde root fremde Dateien lesen
		# lassen, ein FIFO die Schleife blockieren.
		if [ -L "$f" ] || [ ! -f "$f" ]; then
			[ -e "$f" ] || [ -L "$f" ] && rm -rf "$f"
			continue
		fi
		base="$(basename "$f")"
		value="$(cat "$f" 2>/dev/null)"
		rm -f "$f"
		case "$base" in
		_cmd_control_restart-self)
			log "Neustart des Dienstes angefordert (GUI) - beende fuer procd-Respawn."
			kill -TERM "$$"
			;;
		_cmd_control_*)
			control="${base#_cmd_control_}"
			dispatch_command "$control" "$value"
			;;
		_cmd_config_*)
			varname="${base#_cmd_config_}"
			# Feldnamen-Allowlist, dieselbe wie rut-agent-api's
			# do_save_config() (Verteidigung in der Tiefe, siehe
			# falls CMD_DIRs
			# Zugriffsbeschraenkung je durch eine Fehlkonfiguration
			# aufginge, bleibt diese zweite Huerde im Root-Prozess
			# selbst bestehen - nicht nur im unprivilegierten CGI).
			case "$varname" in
			MQTT_ENABLED | MQTT_HOST | MQTT_PORT | MQTT_USER | MQTT_PASS | MAC_IFACE | \
				POLL_INTERVAL_SYSTEM | POLL_INTERVAL_DATAUSAGE | WG_ENABLED | WG_INTERVAL | HANDSHAKE_TIMEOUT)
				if ! conf_value_ok "$varname" "$value"; then
					log "Ungueltiger Wert fuer $varname verworfen."
				elif conf_set "$varname" "$value"; then
					log "Konfigurationsfeld $varname per GUI aktualisiert."
					publish_saved_config
				fi
				;;
			*)
				log "process_gui_commands(): unbekanntes/nicht erlaubtes Config-Feld '$varname' ignoriert."
				;;
			esac
			;;
		esac
	done
}

# $1=RSSI in dBm (Ganzzahl, kann leer sein) -> Signalstufe. Dieselbe
# 5-Stufen-Skala wie app.js' signalLevel() (dort fuer die farbige
# Live-Anzeige) - bewusst identische Schwellwerte, damit eine hier
# published "poor"-Stufe mit dem entspricht, was das GUI im selben
# Moment auch rot/orange einfaerben wuerde.
signal_level() {
	dbm="$1"
	[ -n "$dbm" ] || return
	if [ "$dbm" -ge -70 ]; then
		printf 'excellent'
	elif [ "$dbm" -ge -80 ]; then
		printf 'good'
	elif [ "$dbm" -ge -90 ]; then
		printf 'fair'
	elif [ "$dbm" -ge -100 ]; then
		printf 'poor'
	else
		printf 'none'
	fi
}

# Signal-Schwellwert-Alert - analog zu quota_alert/multiwan_alert: ein
# schlankes, edge-getriggertes Topic (nur bei einem tatsaechlichen
# Stufenwechsel published, nicht bei jedem Poll wie service/router/
# system selbst), gedacht fuer Automationen, die z.B. bei "poor"/"none"
# reagieren wollen, ohne selbst staendig signal_dbm gegen eigene
# Schwellwerte zu vergleichen. Wie beim Multi-WAN-Failover-Verlauf: der
# allererste Poll nach einem Dienst-/Router-Start hat noch keinen
# gespeicherten Vergleichswert - fuehrt hoechstens einmalig zu einem
# harmlosen "Wechsel von (unbekannt)"-Alert, kein Dauerzustand.
publish_signal_alert() {
	level="$(signal_level "$1")"
	[ -n "$level" ] || return
	prev_file="${CACHE_DIR}/.signal_level"
	prev="$(cat "$prev_file" 2>/dev/null)"
	[ "$level" = "$prev" ] && return
	mqtt_pub "service/router/signal_alert" "{\"level\":\"$(json_esc "$level")\",\"signal_dbm\":${1},\"previous_level\":\"$(json_esc "$prev")\"}"
	log "Signalstufe gewechselt von '${prev:-(unbekannt)}' zu '$level' (${1} dBm)."
	log_event "signal" "Signal: ${prev:-unbekannt} → ${level} (${1} dBm)"
	printf '%s' "$level" >"$prev_file" 2>/dev/null
}

publish_system() {
	uptime_s="$(get_uptime_s)"
	signal_dbm="$(get_signal_dbm)"
	temperature_c="$(get_temperature_c)"
	hostname_v="$(get_hostname)"
	payload="{\"uptime_s\":${uptime_s:-null},\"signal_dbm\":${signal_dbm:-null},\"temperature_c\":${temperature_c:-null},\"hostname\":\"$(json_esc "$hostname_v")\"}"
	mqtt_pub "service/router/system" "$payload"

	# Signal-Verlauf fuer die GUI-Sparkline - gleiches Prinzip wie
	# service/router/resources_history (siehe dort), nur lokaler Cache,
	# NICHT ueber MQTT. 60 Samples * POLL_INTERVAL_SYSTEM (Default 60s)
	# = 1 Stunde, wie beim Resources-Verlauf.
	if [ -n "${signal_dbm:-}" ]; then
		"$HISTORY_RING_BIN" "${CACHE_DIR}/service_router_signal_history" 60 "{\"signal_dbm\":${signal_dbm}}" 2>/dev/null
		publish_signal_alert "$signal_dbm"
	fi

	# Modem-Temperatur-Verlauf - eigene Ringpuffer-Datei statt in
	# signal_history mit reingepackt, damit beide Topics unabhaengig
	# voneinander dokumentiert/konsumiert werden koennen (gleiches Prinzip
	# wie oben).
	if [ -n "${temperature_c:-}" ]; then
		"$HISTORY_RING_BIN" "${CACHE_DIR}/service_router_temperature_history" 60 "{\"temperature_c\":${temperature_c}}" 2>/dev/null
	fi
}

# Internet-Status (IPv4/IPv6/DNS erreichbar?) - dieselbe Quelle, die auch
# RutOS' eigene Seite "Network > Internet Status" anzeigt: das ubus-Objekt
# "connchecker" (live per 'ubus -v list connchecker' gefunden), das
# periodisch (uci connchecker.globals.interval, Standard 60s) konfigurierte
# Ziele prueft (uci connchecker.globals.track_ipv4/track_ipv6/track_domain).
# Wir lesen hier nur den zuletzt berechneten Status aus, loesen keine
# eigene Pruefung aus.
publish_internet_status() {
	raw="$(ubus -S call connchecker status 2>/dev/null)"
	[ -z "$raw" ] && return
	ipv4="$(printf '%s' "$raw" | sed -n 's/.*"IPv4 status":"\([^"]*\)".*/\1/p')"
	ipv6="$(printf '%s' "$raw" | sed -n 's/.*"IPv6 status":"\([^"]*\)".*/\1/p')"
	dns="$(printf '%s' "$raw" | sed -n 's/.*"DNS status":"\([^"]*\)".*/\1/p')"
	payload="{\"ipv4_status\":\"$(json_esc "$ipv4")\",\"ipv6_status\":\"$(json_esc "$ipv6")\",\"dns_status\":\"$(json_esc "$dns")\"}"
	mqtt_pub "service/router/internet_status" "$payload"
}

# Mobilfunk-Verbindungsstatus (Netzmodus/Band/Signal je Metrik/Zellen) -
# dieselbe Quelle, die auch RutOS' eigene Seite "Network > Mobile >
# Connection Status" anzeigt (ubus-Objekt gsm.modem0). Die eigentliche
# Aufbereitung des stark verschachtelten ubus-JSON macht mobile_status.py
# (Python3), hier nur "connected" (aus derselben iface_up()-Logik wie
# get_active_sim) reingespleisst, ohne das JSON-Objekt neu zu bauen.
publish_mobile_connection() {
	[ -x "$MOBILE_STATUS_BIN" ] || return
	payload="$("$MOBILE_STATUS_BIN" 2>/dev/null)"
	case "$payload" in '{'*'}') ;; *) return ;; esac
	[ "$payload" = "{}" ] && return
	sim="$(get_active_sim)"
	connected="false"
	[ -n "$sim" ] && iface_up "mob1s${sim}a1" && connected="true"
	payload="{\"connected\":${connected},${payload#\{}"
	mqtt_pub "service/router/mobile_connection" "$payload"
}

publish_identity() {
	operator_v="$(get_operator)"
	provider_v="$(get_provider)"
	# gsmctl -o liefert live beobachtet manchmal leer/nur Leerzeichen,
	# obwohl der Provider bekannt ist - dann fuer "operator" auf den
	# Provider-Namen zurueckfallen statt einen leeren Wert zu senden.
	[ -z "$operator_v" ] && operator_v="$provider_v"
	serial_v="$(get_serial_number)"
	imei_v="$(get_imei)"
	mac_v="$(get_mac_address)"
	router_name_v="$(get_hostname)"
	active_sim_v="$(get_active_sim)"
	sim_text=""
	[ -n "$active_sim_v" ] && sim_text="SIM $active_sim_v"
	reg_info_v="$(get_network_reg_info)"
	net_type_v="$(get_network_type)"

	payload="{\"operator\":\"$(json_esc "$operator_v")\",\"provider\":\"$(json_esc "$provider_v")\",\"serial_number\":\"$(json_esc "$serial_v")\",\"imei\":\"$(json_esc "$imei_v")\",\"mac_address\":\"$(json_esc "$mac_v")\",\"router_name\":\"$(json_esc "$router_name_v")\",\"active_sim_slot_text\":\"$(json_esc "$sim_text")\",\"network_reg_info\":\"$(json_esc "$reg_info_v")\",\"network_type\":\"$(json_esc "$net_type_v")\"}"
	mqtt_pub "service/router/identity" "$payload"

	[ -n "$active_sim_v" ] && mqtt_pub "service/router/active_sim" "$active_sim_v"
}

# Mobildaten-Verbrauch ueber das ubus-Objekt "mdcollect" (live am Geraet
# gefunden per 'ubus -v list mdcollect', siehe probe.sh/docs/technik.md):
#   "get":{"period":"String","sim":"Integer","current":"Boolean",...}
#   -> Antwort {"tx":<bytes>,"rx":<bytes>}
# "period" ist "day"/"week"/"month", "current"=true die laufende (noch
# nicht abgeschlossene) Periode, false die zuletzt abgeschlossene. Live
# getestet (sim=1/2, alle drei Perioden, mit und ohne "modem"-Parameter -
# optional, hier weggelassen statt das geraetespezifische "2-1"
# hartzukodieren).
#
# "24h" aus dem alten Modbus-Schema hat keine direkte Entsprechung hier
# (mdcollect kennt nur Kalendertag/-woche/-monat, kein rollierendes
# 24h-Fenster) - wird als Naeherung auf denselben Wert wie "today"
# gesetzt (Tagesverbrauch seit Mitternacht), nicht als eigene Messung.
mdcollect_get() {
	# $1=period(day|week|month) $2=sim(1|2) $3=current(true|false)
	ubus -S call mdcollect get "{\"period\":\"$1\",\"sim\":$2,\"current\":$3}" 2>/dev/null
}

usage_period_json() {
	raw="$(mdcollect_get "$1" "$2" "$3")"
	[ -z "$raw" ] && return 1
	rx="$(printf '%s' "$raw" | sed -n 's/.*"rx":\([0-9]*\).*/\1/p')"
	tx="$(printf '%s' "$raw" | sed -n 's/.*"tx":\([0-9]*\).*/\1/p')"
	[ -n "$rx" ] && [ -n "$tx" ] || return 1
	printf '{"rx_bytes":%s,"tx_bytes":%s}' "$rx" "$tx"
}

# Gesamtverbrauch seit Aktivierung/letztem 'clean_db' (nicht auf einen
# Zeitraum begrenzt) - zweite mdcollect-Methode, live gefunden per
# 'ubus -v list mdcollect': "get_raw_total":{"from":...,"to":...,"sim":...}
# ("from"/"to" hier bewusst weggelassen, liefert dann die volle Historie -
# live am Geraet getestet, deckt mehrere Monate ab). Dieselbe Antwortform
# wie 'get' ({"rx":...,"tx":...}), daher dieselbe Auswertung wie
# usage_period_json() oben, nur ueber get_raw_total statt get.
lifetime_usage_json() {
	sim="$1"
	raw="$(ubus -S call mdcollect get_raw_total "{\"sim\":$sim}" 2>/dev/null)"
	[ -z "$raw" ] && return 1
	rx="$(printf '%s' "$raw" | sed -n 's/.*"rx":\([0-9]*\).*/\1/p')"
	tx="$(printf '%s' "$raw" | sed -n 's/.*"tx":\([0-9]*\).*/\1/p')"
	[ -n "$rx" ] && [ -n "$tx" ] || return 1
	printf '{"rx_bytes":%s,"tx_bytes":%s}' "$rx" "$tx"
}

sim_usage_json() {
	sim="$1"
	today="$(usage_period_json day "$sim" true)" || today="null"
	week="$(usage_period_json week "$sim" true)" || week="null"
	month="$(usage_period_json month "$sim" true)" || month="null"
	last_week="$(usage_period_json week "$sim" false)" || last_week="null"
	last_month="$(usage_period_json month "$sim" false)" || last_month="null"
	lifetime="$(lifetime_usage_json "$sim")" || lifetime="null"
	printf '{"today":%s,"24h":%s,"week":%s,"month":%s,"last_week":%s,"last_month":%s,"lifetime":%s}' \
		"$today" "$today" "$week" "$month" "$last_week" "$last_month" "$lifetime"
}

publish_data_usage() {
	if ! command -v ubus >/dev/null 2>&1; then
		log "data_usage: ubus nicht gefunden"
		return
	fi
	payload="{\"sim1\":$(sim_usage_json 1),\"sim2\":$(sim_usage_json 2)}"
	mqtt_pub "service/router/data_usage" "$payload"
	publish_data_usage_anomaly
}

# $1=SIM-Slot (1|2) -> heutiger Gesamtverbrauch (rx+tx) in Bytes auf
# stdout, leer bei Fehler. Eigener, separater mdcollect-Aufruf statt den
# schon in sim_usage_json() berechneten "today"-Wert wiederzuverwenden -
# der laesst sich von hier aus nicht einsammeln, weil sim_usage_json()
# oben per $(...) in einer eigenen Subshell laeuft (Variablenaenderungen
# darin kommen im Aufrufer nie an).
today_total_bytes() {
	json="$(usage_period_json day "$1" true)" || return
	rx="$(printf '%s' "$json" | sed -n 's/.*"rx_bytes":\([0-9]*\).*/\1/p')"
	tx="$(printf '%s' "$json" | sed -n 's/.*"tx_bytes":\([0-9]*\).*/\1/p')"
	[ -n "$rx" ] && [ -n "$tx" ] || return
	echo $((rx + tx))
}

# Anomalie-Alert: siehe data_usage_anomaly.py Kopfkommentar - andere
# Qualitaet als quota_alert (der nur bei einem in RutOS KONFIGURIERTEN
# Limit greift; viele SIM-Vertraege haben gar keins hinterlegt). Das
# Python-Skript haelt selbst eine kleine Tages-Historie + published nur
# einmal pro Tag und SIM (State-Datei unter $CACHE_DIR, tmpfs).
publish_data_usage_anomaly() {
	t1="$(today_total_bytes 1)"
	t2="$(today_total_bytes 2)"
	result="$("$DATA_USAGE_ANOMALY_BIN" "${CACHE_DIR}/.data_usage_daily" "${t1:-null}" "${t2:-null}" 2>/dev/null)"
	case "$result" in
	'{"sim1":null,"sim2":null}' | '') ;;
	*)
		mqtt_pub "service/router/data_usage_anomaly" "$result"
		log "Ungewoehnlich hoher Datenverbrauch erkannt: $result"
		;;
	esac
}

# Mobildaten-Kontingent - eigenes ubus-Objekt pro SIM (live gefunden:
# 'quota_limit.mob1s1a1'), existiert nur wenn in RutOS (Mobile Utilities
# > Data Limit) tatsaechlich ein Limit fuer diese SIM eingerichtet ist -
# 'ubus list' geprueft statt blind aufgerufen. Kein eigenes "Limit"-Feld
# in der Antwort, daher hier selbst aus used+left berechnet.
#
# UNSICHER: "data_used" kam live als JSON-STRING ("25536398525"),
# "data_left" als Zahl (71100365635) - offenbar eine Inkonsistenz in
# Teltonikas eigener API, nicht unser Parsing-Fehler. sed-Muster deckt
# beide Formen ab (Anfuehrungszeichen optional).
quota_json() {
	sim="$1"
	obj="quota_limit.mob1s${sim}a1"
	ubus list 2>/dev/null | grep -qx "$obj" || return 1
	raw="$(ubus -S call "$obj" status 2>/dev/null)"
	[ -z "$raw" ] && return 1
	used="$(printf '%s' "$raw" | sed -n 's/.*"data_used":"\{0,1\}\([0-9]*\)"\{0,1\}.*/\1/p')"
	left="$(printf '%s' "$raw" | sed -n 's/.*"data_left":\([0-9]*\).*/\1/p')"
	reset_str="$(printf '%s' "$raw" | sed -n 's/.*"reset_time_str":"\([^"]*\)".*/\1/p')"
	start_str="$(printf '%s' "$raw" | sed -n 's/.*"start_time_str":"\([^"]*\)".*/\1/p')"
	[ -n "$used" ] && [ -n "$left" ] || return 1
	total=$((used + left))
	pct=0
	[ "$total" -gt 0 ] && pct=$((used * 100 / total))
	level="ok"
	[ "$pct" -ge 80 ] && level="warn"
	[ "$pct" -ge 95 ] && level="critical"
	printf '{"used_bytes":%s,"left_bytes":%s,"total_bytes":%s,"percent_used":%s,"level":"%s","reset_at":"%s","period_start":"%s"}' \
		"$used" "$left" "$total" "$pct" "$level" "$(json_esc "$reset_str")" "$(json_esc "$start_str")"
}

# Kompaktes {"percent":N,"level":"ok|warn|critical"} aus dem von
# quota_json() selbst erzeugten JSON herausgeloest - eigenes, bekanntes
# Format (keine Verschachtelungs-Mehrdeutigkeit wie bei rohem ubus-JSON),
# daher hier bewusst per sed statt Python.
quota_alert_json() {
	q="$1"
	[ "$q" = "null" ] && { printf 'null'; return; }
	pct="$(printf '%s' "$q" | sed -n 's/.*"percent_used":\([0-9]*\).*/\1/p')"
	level="$(printf '%s' "$q" | sed -n 's/.*"level":"\([a-z]*\)".*/\1/p')"
	printf '{"percent":%s,"level":"%s"}' "${pct:-0}" "${level:-ok}"
}

publish_data_quota() {
	q1="$(quota_json 1)" || q1="null"
	q2="$(quota_json 2)" || q2="null"
	mqtt_pub "service/router/data_quota" "{\"sim1\":${q1},\"sim2\":${q2}}"
	# Eigener, schlanker Topic fuer Automationen (z.B. Node-RED, Home Assistant) - so
	# muss dort nicht das komplette data_quota-JSON geparst werden, nur
	# um auf einen Schwellwert zu reagieren.
	mqtt_pub "service/router/quota_alert" "{\"sim1\":$(quota_alert_json "$q1"),\"sim2\":$(quota_alert_json "$q2")}"
}

# Firmware-Update-Verfuegbarkeit - liest NUR den von RutOS' eigenem
# rut_fota-Dienst selbst gepflegten Cache aus (ubus-Objekt "rut_fota",
# Methode "get_info", live per 'ubus -v list rut_fota' gefunden), loest
# selbst KEINE eigene Pruefung/Download aus (kein 'download_fw'/
# 'reset_info'/'notify_server' - reine Leseabfrage, wie der Rest dieses
# Daemons). Dieselbe Quelle, die auch RutOS' eigene Seite "System >
# Firmware" fuer die Update-Benachrichtigung nutzt.
#
# UNSICHER/live beobachtet: "fw" enthaelt bei KEINEM verfuegbaren Update
# das Sentinel "Fw_newest" (dabei "fw_size":0, "fw_date":"" - live
# gesehen), ein ECHTES verfuegbares Update haette dort stattdessen einen
# Firmware-Dateinamen/Versionsstring - so direkt von Teltonika nirgends
# dokumentiert gefunden, nur aus dem Live-Verhalten abgeleitet.
# "timestamp":0 (nach 'ubus call rut_fota reset_info' oder vor dem
# allerersten Check von RutOS' eigenem periodischen rut_fota-Dienst, z.B.
# kurz nach einem Neustart) bedeutet "noch nie geprueft" - dieses Skript
# wartet NICHT aktiv auf einen Check, sondern zeigt diesen Zustand nur
# ehrlich an.
publish_firmware_update() {
	command -v ubus >/dev/null 2>&1 || return
	raw="$(ubus -S call rut_fota get_info 2>/dev/null)"
	[ -z "$raw" ] && return

	fw="$(printf '%s' "$raw" | sed -n 's/.*"fw":"\([^"]*\)".*/\1/p')"
	fw_stable="$(printf '%s' "$raw" | sed -n 's/.*"fw_stable":"\([^"]*\)".*/\1/p')"
	ts="$(printf '%s' "$raw" | sed -n 's/.*"timestamp":\([0-9]*\).*/\1/p')"
	[ -n "$ts" ] || ts=0

	checked="false"
	[ "$ts" -gt 0 ] && checked="true"

	update_available="false"
	case "$fw" in '' | 'Fw_newest') ;; *) update_available="true" ;; esac
	stable_update_available="false"
	case "$fw_stable" in '' | 'Fw_newest') ;; *) stable_update_available="true" ;; esac

	current_v="$(trim "$(cat /etc/version 2>/dev/null)")"

	payload="{\"checked\":${checked},\"checked_at\":${ts},\"current_version\":\"$(json_esc "$current_v")\",\"update_available\":${update_available},\"latest_version\":\"$(json_esc "$fw")\",\"stable_update_available\":${stable_update_available},\"latest_stable_version\":\"$(json_esc "$fw_stable")\"}"
	mqtt_pub "service/router/firmware_update" "$payload"
}

# $1=aktueller Fix-Status ("true"/"false") - edge-getriggerter Alert,
# published nur bei einem tatsaechlichen Wechsel (Fix verloren/wieder-
# gewonnen), analog zu publish_wireguard_alert(). Unterscheidet damit
# einen echten Standort-Ausfall (z.B. Tiefgarage/Tunnel) von normalen,
# unveraenderten Folge-Polls.
publish_gps_alert() {
	fix_now="$1"
	prev_file="${CACHE_DIR}/.gps_fix_state"
	prev="$(cat "$prev_file" 2>/dev/null)"
	[ "$fix_now" = "$prev" ] && return
	prev_json="null"
	case "$prev" in true | false) prev_json="$prev" ;; esac
	mqtt_pub "service/router/gps_alert" "{\"fix\":${fix_now},\"previous_fix\":${prev_json},\"changed_at\":$(date +%s)}"
	fix_label="verloren"
	[ "$fix_now" = "true" ] && fix_label="vorhanden"
	log "GPS-Fix: Statuswechsel zu '${fix_label}'."
	log_event "gps" "GPS-Fix ${fix_label}"
	printf '%s' "$fix_now" >"$prev_file" 2>/dev/null
}

# GPS-Position - ubus-Objekt 'gpsd' (live gefunden per 'ubus -v list
# gpsd'). Published NUR bei vorhandenem Fix (fix_status>0) - sonst
# stattdessen nur {"fix":false}, damit das GUI keine veralteten/
# ungueltigen Koordinaten (z.B. 0,0) als aktuelle Position anzeigt.
#
# Bewusst optional/bewusst erwaehnt (siehe docs/technik.md "GPS"): echte
# Standortdaten des Fahrzeugs, auch wenn alles nur lokal auf dem eigenen
# Broker bleibt (kein Cloud-Relay, wie beim Rest des Projekts).
publish_gps() {
	raw="$(ubus -S call gpsd position 2>/dev/null)"
	[ -z "$raw" ] && return
	fix="$(printf '%s' "$raw" | sed -n 's/.*"fix_status":\([0-9]*\).*/\1/p')"
	if [ -z "$fix" ] || [ "$fix" -eq 0 ] 2>/dev/null; then
		mqtt_pub "service/router/gps" '{"fix":false}'
		publish_gps_alert "false"
		return
	fi
	lat="$(printf '%s' "$raw" | sed -n 's/.*"latitude":\(-\{0,1\}[0-9.]*\).*/\1/p')"
	lon="$(printf '%s' "$raw" | sed -n 's/.*"longitude":\(-\{0,1\}[0-9.]*\).*/\1/p')"
	alt="$(printf '%s' "$raw" | sed -n 's/.*"altitude":\(-\{0,1\}[0-9.]*\).*/\1/p')"
	speed_ms="$(printf '%s' "$raw" | sed -n 's/.*"speed":\([0-9.]*\).*/\1/p')"
	sats="$(printf '%s' "$raw" | sed -n 's/.*"satellites":\([0-9]*\).*/\1/p')"
	angle="$(printf '%s' "$raw" | sed -n 's/.*"angle":\([0-9.]*\).*/\1/p')"
	# fix_curr_mode: NMEA-GSA-Konvention (1=kein Fix/2=2D/3=3D) - vom
	# GUI genutzt, um statt des bisherigen generischen "aktiv" die
	# tatsaechliche Fix-Praezision ("2D-Fix"/"3D-Fix") anzuzeigen.
	fix_mode="$(printf '%s' "$raw" | sed -n 's/.*"fix_curr_mode":\([0-9]*\).*/\1/p')"
	speed_kmh=""
	[ -n "$speed_ms" ] && speed_kmh="$(awk "BEGIN{printf \"%.1f\", $speed_ms*3.6}")"
	payload="{\"fix\":true,\"fix_mode\":${fix_mode:-null},\"latitude\":${lat:-null},\"longitude\":${lon:-null},\"altitude_m\":${alt:-null},\"speed_kmh\":${speed_kmh:-null},\"heading\":${angle:-null},\"satellites\":${sats:-null}}"
	mqtt_pub "service/router/gps" "$payload"
	publish_gps_alert "true"
}

# $1=Interface-Name (kann leer sein) $2=multiwan_status.py-JSON-Payload
# -> "type" fuer dieses Interface daraus, oder "unknown" falls leer/nicht
# gefunden. Nutzt die feste Feldreihenfolge (name,type,...), in der
# multiwan_status.py jedes Interface-Objekt erzeugt - kein voller
# JSON-Parser noetig, wie beim uebrigen sed-basierten Auslesen in dieser
# Datei. Eigene Variablennamen (mwit_*) statt der sonst ueblichen
# generischen ($payload/$name/$v) - dieses Skript kennt kein 'local',
# jede globale Variable hier wuerde sonst die des Aufrufers (der
# denselben $payload noch weiterbraucht) ueberschreiben.
multiwan_iface_type() {
	mwit_name="$1"
	mwit_payload="$2"
	[ -n "$mwit_name" ] || { printf 'unknown'; return; }
	mwit_v="$(printf '%s' "$mwit_payload" | sed -n "s/.*\"name\":\"${mwit_name}\",\"type\":\"\([^\"]*\)\".*/\1/p")"
	printf '%s' "${mwit_v:-unknown}"
}

# Multi-WAN/Failover-Status (WAN/Mobilfunk/WLAN-als-WAN, "Network >
# Failover > Multiwan" in RutOS) - siehe multiwan_status.py Kopfkommentar
# fuer die Begruendung (verschachteltes ubus-JSON mit dynamischen
# Interface-Namen als Schluessel, kein Fall fuer sed).
#
# Zusaetzlich Failover-Alert + -Verlauf, analog zu quota_alert (eigener,
# schlanker Topic fuer Automationen wie Node-RED) - hier aber NUR bei
# einem tatsaechlichen Wechsel der "primaeren" WAN-Quelle published
# (edge-triggered, per Vergleich mit dem zuletzt gesehenen Wert aus
# $CACHE_DIR/.multiwan_primary), nicht bei jedem Poll wie
# service/router/multiwan selbst. "primary"/"" (leer = kein Interface up,
# totaler WAN-Ausfall - bewusst NICHT uebersprungen, das ist der
# wichtigste Failover-Fall ueberhaupt) kommt direkt aus
# multiwan_status.py, siehe dessen Kopfkommentar zur Heuristik.
#
# UNSICHER/bewusst in Kauf genommen: der allererste Poll nach einem
# Dienst-/Router-Start hat noch keinen gespeicherten Vergleichswert (leere
# Datei) - fuehrt hoechstens einmalig zu einem harmlosen "Wechsel von
# (keine)"-Alert/Verlaufseintrag beim Start, kein Dauerzustand.
publish_multiwan() {
	[ -x "$MULTIWAN_STATUS_BIN" ] || return
	payload="$("$MULTIWAN_STATUS_BIN" 2>/dev/null)"
	case "$payload" in '{'*'}') ;; *) return ;; esac
	mqtt_pub "service/router/multiwan" "$payload"

	case "$payload" in
	*'"primary":null'*) primary="" ;;
	*) primary="$(printf '%s' "$payload" | sed -n 's/.*"primary":"\([^"]*\)".*/\1/p')" ;;
	esac

	prev_file="${CACHE_DIR}/.multiwan_primary"
	prev="$(cat "$prev_file" 2>/dev/null)"
	[ "$primary" = "$prev" ] && return

	primary_type="$(multiwan_iface_type "$primary" "$payload")"
	prev_type="$(multiwan_iface_type "$prev" "$payload")"
	now="$(date +%s)"

	# Retained (wie quota_alert): ein neu verbindender Konsument soll den
	# letzten bekannten Wechsel sofort sehen, nicht erst den naechsten
	# abwarten muessen.
	mqtt_pub "service/router/multiwan_alert" "{\"primary\":\"$(json_esc "$primary")\",\"primary_type\":\"$(json_esc "$primary_type")\",\"previous\":\"$(json_esc "$prev")\",\"previous_type\":\"$(json_esc "$prev_type")\",\"changed_at\":${now}}"
	log "Multi-WAN-Failover: aktive Quelle gewechselt von '${prev:-(keine)}' (${prev_type}) zu '${primary:-(keine)}' (${primary_type})."

	# Lokaler Verlauf der letzten Wechsel (wie resources_history/
	# signal_history: NICHT ueber MQTT, nur $CACHE_DIR/tmpfs, per
	# history_ring.py) - ein Eintrag PRO WECHSEL (Event-Log), nicht pro
	# Poll wie die anderen History-Topics, daher ein kleineres Limit (20)
	# als deren 60 Zeitreihen-Samples.
	"$HISTORY_RING_BIN" "${CACHE_DIR}/service_router_multiwan_history" 20 \
		"{\"from\":\"$(json_esc "$prev")\",\"from_type\":\"$(json_esc "$prev_type")\",\"to\":\"$(json_esc "$primary")\",\"to_type\":\"$(json_esc "$primary_type")\"}" 2>/dev/null

	printf '%s' "$primary" >"$prev_file" 2>/dev/null
}

# Verbundene WLAN-Clients ueber alle aktuell aktiven SSIDs/Radios, plus
# lokaler Verbindungs-/Trennungs-Verlauf (wifi_clients.py haelt State +
# Ringpuffer selbst, siehe dessen Kopfkommentar) - service_router_
# wifi_clients_history ist wie multiwan_history NICHT ueber MQTT, nur
# lokaler Cache, ein Eintrag pro Event statt pro Poll.
publish_wifi_clients() {
	[ -x "$WIFI_CLIENTS_BIN" ] || return
	payload="$("$WIFI_CLIENTS_BIN" "${CACHE_DIR}/.wifi_clients_known" "${CACHE_DIR}/service_router_wifi_clients_history" 2>/dev/null)"
	case "$payload" in '{'*'}') mqtt_pub "service/router/wifi_clients" "$payload" ;; esac
}

# $1=Prozentwert (Ganzzahl, kann leer sein) $2=danger-Schwelle ->
# "ok"/"warn"/"danger". "warn" beginnt immer bei 80 (wie im GUI), $2 ist
# die danger-Schwelle - unterschiedlich fuer Load (100, darueber waere
# die CPU rechnerisch ueberlastet) und Memory (95) - siehe app.js'
# renderLoadBar()/renderResources(), dieselben Schwellwerte wie die
# Fortschrittsbalken dort, damit ein hier published "danger" mit dem
# entspricht, was das GUI im selben Moment auch rot einfaerben wuerde.
resource_level() {
	pct="$1"
	danger_at="$2"
	[ -n "$pct" ] || return
	if [ "$pct" -ge "$danger_at" ]; then
		printf 'danger'
	elif [ "$pct" -ge 80 ]; then
		printf 'warn'
	else
		printf 'ok'
	fi
}

# Resources-Schwellwert-Alert - analog zu quota_alert/multiwan_alert/
# signal_alert: ein schlankes, edge-getriggertes Topic (nur bei einem
# tatsaechlichen Stufenwechsel bei Load ODER Memory published, nicht bei
# jedem Poll wie service/router/resources selbst).
publish_resources_alert() {
	payload="$1"
	load_1m="$(printf '%s' "$payload" | sed -n 's/.*"load_1m":\([0-9.]*\).*/\1/p')"
	cores="$(printf '%s' "$payload" | sed -n 's/.*"cpu_cores":\([0-9]*\).*/\1/p')"
	mem_total="$(printf '%s' "$payload" | sed -n 's/.*"mem_total_bytes":\([0-9]*\).*/\1/p')"
	mem_avail="$(printf '%s' "$payload" | sed -n 's/.*"mem_available_bytes":\([0-9]*\).*/\1/p')"

	load_pct=""
	if [ -n "$load_1m" ] && [ -n "$cores" ] && [ "$cores" -gt 0 ] 2>/dev/null; then
		load_pct="$(awk "BEGIN{printf \"%d\", (${load_1m}*100)/${cores}}")"
	fi
	mem_pct=""
	if [ -n "$mem_total" ] && [ -n "$mem_avail" ] && [ "$mem_total" -gt 0 ] 2>/dev/null; then
		mem_pct="$(awk "BEGIN{printf \"%d\", ((${mem_total}-${mem_avail})*100)/${mem_total}}")"
	fi

	load_level="$(resource_level "$load_pct" 100)"
	mem_level="$(resource_level "$mem_pct" 95)"
	[ -n "$load_level" ] || load_level="unknown"
	[ -n "$mem_level" ] || mem_level="unknown"

	prev_file="${CACHE_DIR}/.resources_levels"
	prev="$(cat "$prev_file" 2>/dev/null)"
	current="${load_level} ${mem_level}"
	[ "$current" = "$prev" ] && return

	mqtt_pub "service/router/resources_alert" "{\"load\":{\"level\":\"$(json_esc "$load_level")\",\"percent\":${load_pct:-null}},\"memory\":{\"level\":\"$(json_esc "$mem_level")\",\"percent\":${mem_pct:-null}}}"
	log "Resources-Alert: Load=${load_level} (${load_pct:-?}%), Memory=${mem_level} (${mem_pct:-?}%)."
	log_event "resources" "Auslastung: Load=${load_level} (${load_pct:-?}%), Memory=${mem_level} (${mem_pct:-?}%)"
	printf '%s' "$current" >"$prev_file" 2>/dev/null
}

# System-Auslastung (CPU-Load/RAM/Speicherbelegung der beschreibbaren
# Overlay-Partition) - siehe resources_status.py Kopfkommentar.
publish_resources() {
	[ -x "$RESOURCES_STATUS_BIN" ] || return
	# Verlaufsdatei wird von resources_status.py selbst als Ringpuffer
	# gepflegt (siehe dort) - laeuft mit dem Daemon durch, unabhaengig
	# davon ob gerade ein Browser offen ist. Nicht ueber mqtt_pub()
	# geschrieben, damit sie nicht auch an den Broker geht.
	payload="$("$RESOURCES_STATUS_BIN" "${CACHE_DIR}/service_router_resources_history" 2>/dev/null)"
	case "$payload" in '{'*'}') mqtt_pub "service/router/resources" "$payload"; publish_resources_alert "$payload" ;; esac
}

# Vollstaendiges WireGuard-Monitoring, lokal (kein SSH mehr noetig, der
# Dienst laeuft ja schon auf dem Router). Standard AN (WG_ENABLED=1) -
# siehe docs/technik.md zum moeglichen Konflikt mit RutOS' eigener nativer
# WireGuard-MQTT-Meldung (ggf. dort deaktivieren, um nicht zwei Quellen
# gegeneinander auf dasselbe retained Topic schreiben zu lassen).
#
# Erfasst ALLE Peers/Interfaces aus 'wg show all dump' (nicht nur den
# ersten): jeder Peer im "peers"-Array bekommt sein eigenes berechnetes
# "connected"/"seconds_since_handshake" (nicht nur Rohdaten). Die
# Top-Level-Felder (connected/interface/endpoint/...) bleiben zur
# Abwaertskompatibilitaet mit WireguardCard.jsx der erste/primaere Peer.
WG_BIN_CHECKED=0
WG_BIN_OK=0

check_wg_binary() {
	[ "$WG_BIN_CHECKED" = "1" ] && return
	WG_BIN_CHECKED=1
	if command -v wg >/dev/null 2>&1; then
		WG_BIN_OK=1
	else
		log "WireGuard-Monitoring: 'wg'-Kommando nicht gefunden (opkg install wireguard-tools?) - Topic service/router/wireguard/status bleibt leer."
	fi
}

# $1=aktueller rx-Zaehlerstand (kumulativ, Bytes) $2=tx-Zaehlerstand -
# haelt fest, wieviel seit dem LETZTEN Poll dazukam (Delta), nicht die
# kumulativen Zaehlerstaende selbst - ein reiner Zaehlerstand waere im
# Sparkline nur eine gerade ansteigende Linie, keine "Traffic ueber
# Zeit". State-Datei (tmpfs) haelt den letzten bekannten Zaehlerstand;
# bei einem Rueckgang (Interface neu aufgebaut, z.B. nach einem
# Neustart) wird die Differenz auf 0 geklemmt statt einen unsinnigen
# negativen Wert zu speichern. Erster Poll ohne Vergleichswert: noch
# kein Delta bekannt, wird ausgelassen statt eine falsche Zahl zu raten.
wg_traffic_history() {
	rx="$1"
	tx="$2"
	state_file="${CACHE_DIR}/.wg_traffic_prev"
	prev="$(cat "$state_file" 2>/dev/null)"
	printf '%s %s' "$rx" "$tx" >"$state_file" 2>/dev/null
	[ -n "$prev" ] || return
	prev_rx="${prev%% *}"
	prev_tx="${prev##* }"
	case "$prev_rx" in '' | *[!0-9]*) return ;; esac
	case "$prev_tx" in '' | *[!0-9]*) return ;; esac
	d_rx=$((rx - prev_rx))
	d_tx=$((tx - prev_tx))
	[ "$d_rx" -lt 0 ] && d_rx=0
	[ "$d_tx" -lt 0 ] && d_tx=0
	"$HISTORY_RING_BIN" "${CACHE_DIR}/service_router_wireguard_history" 60 "{\"rx_delta_bytes\":${d_rx},\"tx_delta_bytes\":${d_tx}}" 2>/dev/null
}

# $1=aktueller Verbindungsstatus ("true"/"false", Top-Level "connected"
# aus publish_wireguard()) - analog zu quota_alert/multiwan_alert/
# signal_alert/resources_alert: published nur bei einem tatsaechlichen
# Wechsel (edge-getriggert), nicht bei jedem Poll. Die "connected"-
# Definition (HANDSHAKE_TIMEOUT) ist dieselbe, die auch das GUI/das
# Haupt-Topic schon nutzen - kein zweiter, unabhaengiger Schwellwert.
publish_wireguard_alert() {
	connected="$1"
	prev_file="${CACHE_DIR}/.wg_connected_state"
	prev="$(cat "$prev_file" 2>/dev/null)"
	[ "$connected" = "$prev" ] && return
	prev_json="null"
	case "$prev" in true | false) prev_json="$prev" ;; esac
	mqtt_pub "service/router/wireguard_alert" "{\"connected\":${connected},\"previous_connected\":${prev_json},\"changed_at\":$(date +%s)}"
	wg_label="getrennt"
	[ "$connected" = "true" ] && wg_label="verbunden"
	log "WireGuard-Verbindung: Statuswechsel zu '${wg_label}'."
	log_event "wireguard" "WireGuard ${wg_label}"
	printf '%s' "$connected" >"$prev_file" 2>/dev/null
}

publish_wireguard() {
	check_wg_binary
	[ "$WG_BIN_OK" = "1" ] || return

	raw="$(wg show all dump 2>/dev/null)"
	now="$(date +%s)"

	peer_count="$(printf '%s\n' "$raw" | awk -F'\t' 'NF>=9{n++} END{print n+0}')"

	if [ -z "$peer_count" ] || [ "$peer_count" -eq 0 ]; then
		mqtt_pub "service/router/wireguard/status" "{\"connected\":false,\"connection_status\":\"down\",\"peer_count\":0,\"peers\":[],\"router_time\":$now}"
		publish_wireguard_alert "false"
		return
	fi

	# Jeder Peer einzeln mit berechnetem connected/seconds_since_handshake -
	# nicht nur Rohwerte wie zuvor, damit eine spaetere Mehr-Peer-Ansicht
	# ohne weitere Backend-Aenderung moeglich waere.
	peers_json="$(printf '%s\n' "$raw" | awk -F'\t' -v now="$now" -v to="$HANDSHAKE_TIMEOUT" '
		NF>=9 {
			pk=$2; gsub(/\\/,"\\\\",pk); gsub(/"/,"\\\"",pk)
			ep=$4; gsub(/\\/,"\\\\",ep); gsub(/"/,"\\\"",ep)
			hs=$6+0
			connected="false"; since="null"
			if (hs>0) {
				s=now-hs
				since=s
				if (s<to) connected="true"
			}
			printf "%s{\"interface\":\"%s\",\"public_key\":\"%s\",\"endpoint\":\"%s\",\"latest_handshake_ts\":%s,\"seconds_since_handshake\":%s,\"connected\":%s,\"transfer_rx\":%s,\"transfer_tx\":%s,\"keepalive\":\"%s\"}", (n>0?",":""), $1, pk, ep, hs, since, connected, $7, $8, $9
			n++
		}')"

	# "connected_since_ts" pro Peer: WireGuard selbst kennt (als
	# verbindungsloses UDP-Protokoll) nur den letzten Handshake, keinen
	# Verbindungsbeginn - wg_connected_since.py merkt sich daher selbst
	# (State-Datei, tmpfs) den ersten Poll, an dem ein Peer "connected"
	# wurde. Bei Fehler faellt es auf das Array ohne dieses Feld zurueck,
	# damit publish_wireguard() nie an diesem Zusatz scheitert.
	peers_array="$("$WG_CONNECTED_SINCE_BIN" "${CACHE_DIR}/.wg_connected_since" "[$peers_json]" 2>/dev/null)"
	case "$peers_array" in '['*']') ;; *) peers_array="[$peers_json]" ;; esac

	primary_line="$(printf '%s\n' "$raw" | awk -F'\t' 'NF>=9{print; exit}')"
	iface="$(printf '%s' "$primary_line" | awk -F'\t' '{print $1}')"
	endpoint="$(printf '%s' "$primary_line" | awk -F'\t' '{print $4}')"
	hs="$(printf '%s' "$primary_line" | awk -F'\t' '{print $6}')"
	rx="$(printf '%s' "$primary_line" | awk -F'\t' '{print $7}')"
	tx="$(printf '%s' "$primary_line" | awk -F'\t' '{print $8}')"

	connected="false"
	status="down"
	since="null"
	if [ -n "$hs" ] && [ "$hs" != "0" ]; then
		since=$((now - hs))
		if [ "$since" -lt "$HANDSHAKE_TIMEOUT" ]; then
			connected="true"
			status="ok"
		fi
	fi

	payload="{\"connected\":$connected,\"connection_status\":\"$status\",\"interface\":\"$(json_esc "$iface")\",\"endpoint\":\"$(json_esc "$endpoint")\",\"latest_handshake_ts\":${hs:-0},\"seconds_since_handshake\":$since,\"transfer_rx\":${rx:-0},\"transfer_tx\":${tx:-0},\"peer_count\":$peer_count,\"router_time\":$now,\"peers\":${peers_array}}"
	mqtt_pub "service/router/wireguard/status" "$payload"
	wg_traffic_history "${rx:-0}" "${tx:-0}"
	publish_wireguard_alert "$connected"
}

# ---------------------------------------------------------------------------
# Kommando-Listener (mqtt_sub.py -v, ein Kommando pro Zeile "topic payload")
# - dispatch_command() (in common.sh) macht die eigentliche Arbeit, geteilt
# mit dem GUI-Backend (www/cgi-bin/rut-agent-api).
#
# Traegt zusaetzlich den MQTT Last Will fuer service/router/agent_status:
# das ist die einzige dauerhafte MQTT-Verbindung des Daemons, daher der
# natuerliche Ort dafuer. "online" (retained) wird hier vor jedem
# (Wieder-)Verbindungsversuch per mqtt_pub() gesetzt (eigene, kurzlebige
# Verbindung ueber mqtt_pub.py) - "offline" (retained) published der
# Broker SELBST, sobald diese Verbindung unsauber abreisst (Absturz, kill,
# Netzausfall, Dienst-Neustart), ganz ohne eigenen Code dafuer. So merkt
# ein Konsument einen toten Agent sofort, statt nur
# indirekt daran, dass andere Topics nicht mehr aktualisiert werden.
# ---------------------------------------------------------------------------
command_listener_loop() {
	while :; do
		mqtt_pub "$AGENT_STATUS_TOPIC" "online" 1
		"$MQTT_SUB_BIN" -h "$MQTT_HOST" -p "$MQTT_PORT" \
			--will-topic "$AGENT_STATUS_TOPIC" --will-message offline --will-retain \
			-t "${CMD_TOPIC_PREFIX}#" -v |
			while read -r topic value; do
				value="$(printf '%s' "$value" | tr -d '\r\n')"
				[ -z "$value" ] && continue
				control="${topic#"$CMD_TOPIC_PREFIX"}"
				dispatch_command "$control" "$value"
			done
		log "Kommando-Listener beendet (MQTT-Verbindung verloren?), Neustart in 5s"
		sleep 5
	done
}

# ---------------------------------------------------------------------------
# Hauptprogramm
# ---------------------------------------------------------------------------
# Dauerhafter Publisher zuerst (siehe mqtt_pubd.py), damit schon das
# "online" des Listeners ueber ihn laeuft. Eine PID-Datei von vorher ist
# hier immer veraltet (cleanup() beendet die ganze Prozessgruppe), also
# weg damit - sonst koennte eine inzwischen neu vergebene PID einen
# laufenden Dienst vortaeuschen.
rm -f "$PUBD_PID_FILE"
start_pubd
# Kurz warten, bis die PID-Datei steht. Falls nicht: die ersten
# Nachrichten gehen per Einzelversand raus, das ist harmlos.
pubd_wait=0
while [ "$MQTT_ENABLED" = "1" ] && [ "$pubd_wait" -lt 10 ] && ! pubd_alive; do
	sleep 1
	pubd_wait=$((pubd_wait + 1))
done

if [ "$MQTT_ENABLED" = "1" ]; then
	command_listener_loop &
fi

cleanup() {
	log "beendet."
	rm -f "${CACHE_DIR}/_heartbeat"
	# NICHT nur "kill $listener_pid" (frueherer Ansatz): command_listener_loop()
	# haengt eine Pipeline ("$MQTT_SUB_BIN" ... | while read ...) an einen
	# Hintergrund-Prozess - dessen PID ist nur die AEUSSERE Subshell, ein
	# Kill nur dieser Subshell toetet die Pipeline-Kinder NICHT mit,
	# die werden verwaist (PPID 1) und laufen fuer immer weiter (haelt
	# je eine offene TCP-Verbindung zum Broker). Live als Leak gefunden
	# (2026-09-20): nach vielen Dienst-Neustarts in dieser Session liefen
	# ~19 verwaiste mqtt_sub.py-Prozesse. Stattdessen die GESAMTE
	# Prozessgruppe dieses Skripts beenden (procd startet die Instanz als
	# eigene Gruppe, $$ ist deren Leader) - trifft main loop, Listener-
	# Subshell UND alle Pipeline-Kinder in einem Schritt.
	trap - INT TERM
	kill -TERM -$$ 2>/dev/null
	exit 0
}
trap cleanup INT TERM

# Zaehlt Prozess-Starts dieses Diensts seit dem letzten Router-Neustart
# (Datei liegt unter $CACHE_DIR, also tmpfs/RAM - kein Flash-Verschleiss,
# Reset bei Reboot ist hier auch inhaltlich richtig: "seit letztem
# Neustart" ist der relevante Zeitraum). Steigt bei jedem normalen
# 'restart' (GUI-Button/procd) ebenso wie bei einem procd-Respawn nach
# einem Absturz - beides zusammen macht Instabilitaet sichtbar (siehe
# start_count im agent_config-Topic und "Starts seit Reboot" im GUI),
# ohne zwischen den beiden Ursachen zu unterscheiden (dafuer muesste
# procd selbst einen Crash-vs-Restart-Grund mitgeben, was es nicht tut).
START_COUNT_FILE="${CACHE_DIR}/.start_count"
start_count="$(cat "$START_COUNT_FILE" 2>/dev/null)"
case "$start_count" in '' | *[!0-9]*) start_count=0 ;; esac
start_count=$((start_count + 1))
echo "$start_count" >"$START_COUNT_FILE" 2>/dev/null
[ "$start_count" -gt 1 ] && log "Dienst-Start Nr. ${start_count} seit letztem Router-Neustart (Neustart oder Absturz+Respawn)."

# Router-Neustart-Erkennung: $CACHE_DIR (tmpfs) wird NUR bei einem
# echten Router-Reboot geleert (ein blosser Dienst-Neustart per
# GUI-Button/procd-Respawn laesst tmpfs unangetastet) - start_count==1
# bedeutet also "tmpfs wurde seit dem letzten Dienst-Start geleert".
# Allein reicht das nicht (trifft auch auf die allererste Installation
# zu, der Router laeuft da meist schon laenger) - erst kombiniert mit
# einer kleinen boot_uptime_s (Router selbst gerade erst hochgefahren)
# ist es ein echter Reboot. uptime_s ist ein reiner Kernel-Zaehler
# (/proc/uptime), von Dienst-Neustarts unberuehrt - kann waehrend eines
# laufenden Daemon-Prozesses gar nicht zurueckspringen (ein echter
# Reboot wuerde den Daemon-Prozess selbst ja mit beenden, siehe oben).
REBOOT_DETECT_UPTIME_THRESHOLD_S=300
boot_uptime_s="$(get_uptime_s)"
if [ "$start_count" -eq 1 ] && [ -n "$boot_uptime_s" ] && [ "$boot_uptime_s" -lt "$REBOOT_DETECT_UPTIME_THRESHOLD_S" ]; then
	now_ts="$(date +%s)"
	mqtt_pub "service/router/last_reboot" "{\"detected_at\":${now_ts},\"uptime_s_at_detection\":${boot_uptime_s}}"
	"$HISTORY_RING_BIN" "${CACHE_DIR}/service_router_reboot_history" 10 "{\"uptime_s_at_detection\":${boot_uptime_s}}" 2>/dev/null
	log "Router-Neustart erkannt (uptime beim Dienst-Start: ${boot_uptime_s}s)."
fi

log "Start: System alle ${POLL_INTERVAL_SYSTEM}s, Datenverbrauch alle ${POLL_INTERVAL_DATAUSAGE}s, WireGuard $( [ "$WG_ENABLED" = "1" ] && echo "alle ${WG_INTERVAL}s" || echo "deaktiviert" ), MQTT $( [ "$MQTT_ENABLED" = "1" ] && echo "aktiv" || echo "deaktiviert (nur lokaler Cache/GUI)" )."
publish_agent_config
publish_config_export

next_system=0
next_datausage=0
next_wg=0
next_pubd_try=0

while :; do
	now="$(date +%s)"

	if [ "$now" -ge "$next_system" ]; then
		publish_system
		publish_identity
		publish_internet_status
		publish_mobile_connection
		publish_switch_states
		publish_gps
		publish_multiwan
		publish_wifi_clients
		publish_resources
		next_system=$((now + POLL_INTERVAL_SYSTEM))
	fi

	if [ "$now" -ge "$next_datausage" ]; then
		publish_data_usage
		publish_data_quota
		publish_firmware_update
		next_datausage=$((now + POLL_INTERVAL_DATAUSAGE))
	fi

	if [ "$WG_ENABLED" = "1" ] && [ "$now" -ge "$next_wg" ]; then
		publish_wireguard
		next_wg=$((now + WG_INTERVAL))
	fi

	process_gui_commands

	# Publisher ausgefallen? Neu starten, bis dahin versendet mqtt_pub()
	# einzeln (Rueckfall).
	# Hoechstens ein Versuch pro Minute, falls er sofort wieder abbricht.
	if [ "$MQTT_ENABLED" = "1" ] && [ "$now" -ge "$next_pubd_try" ] && ! pubd_alive; then
		log "mqtt_pubd laeuft nicht, starte neu"
		start_pubd
		next_pubd_try=$((now + 60))
	fi

	# Heartbeat fuers GUI-Backend (rut-agent-api "status"): laesst sich
	# ohne pgrep/procd-Abfrage erkennen, ob der Daemon noch lebt UND wie
	# frisch die zuletzt gecachten Werte sind.
	echo "$now" >"${CACHE_DIR}/_heartbeat" 2>/dev/null

	sleep 5
done
