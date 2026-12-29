#!/bin/sh
# probe.sh - EIN LESENDER Check, ausgefuehrt AUF dem RUTX50 (per SSH).
# Sammelt die Fakten, die rut-agent.sh (noch) nicht sicher
# annehmen kann - sinnvoll vor der ersten Installation auf einem anderen
# Geraet oder einer anderen Firmware. Aendert keine Einstellungen; nur der
# Schreibtest legt kurz leere Testdateien an und loescht sie wieder.
#
# Nutzung: per scp auf den Router kopieren und dort ausfuehren, oder den
# Inhalt direkt in eine SSH-Sitzung einfuegen. Schluessel, Passwoerter und
# PINs werden als *** ausgegeben. Die Ausgabe enthaelt trotzdem MAC-Adressen,
# Seriennummern, IMEI, IP-Adressen und WLAN-Namen: vor dem Teilen (z.B. in
# einem Issue) durchsehen und schwaerzen.

# Werte geheimer uci-Optionen ersetzen.
redact() {
	awk -F= 'tolower($1) ~ /\.[^.]*(key|psk|passw|pass|secret|token|pin|private|user|auth|cert)[^.]*$/ { print $1 "=***"; next } { print }'
}

echo "===== Firmware/Version ====="
cat /etc/version 2>&1
ubus call system board 2>&1

echo
echo "===== Netzwerk-Interfaces (MAC) ====="
for i in /sys/class/net/*; do
	name="$(basename "$i")"
	echo "$name: $(cat "$i/address" 2>/dev/null)"
done

echo
echo "===== gsmctl -E (Info-JSON) ====="
gsmctl -E 2>&1

echo
echo "===== gsmctl Einzelwerte (signal/temp/operator/seriennr/regstate/typ/simstate) ====="
gsmctl -qcoagtz 2>&1

echo
echo "===== uci simcard ====="
uci show simcard 2>&1 | redact

echo
echo "===== uci network (mob*-Interfaces) ====="
uci show network 2>&1 | grep -i mob | redact

echo
echo "===== ubus network.interface.mob1s1a1 / mob1s2a1 status ====="
for i in mob1s1a1 mob1s2a1; do
	echo "-- $i --"
	ubus -S call "network.interface.$i" status 2>&1
done

echo
echo "===== uci wireless (fuer radio_band()-Bandererkennung 2.4/5GHz) ====="
uci show wireless 2>&1 | redact

echo
echo "===== sim_switch Binary ====="
ls -l /usr/bin/sim_switch 2>&1

echo
echo "===== mdcollect-Hinweise (Mobildaten-Verbrauch) ====="
ubus list 2>&1 | grep -i mdcol
find / -iname "*mdcollect*" 2>/dev/null
find / -iname "*data_limit*" -o -iname "*datalimit*" 2>/dev/null

echo
echo "===== opkg-Feed ====="
cat /etc/version 2>&1
cat /etc/opkg/distfeeds.conf 2>&1
echo "-- openwrt-Feed-Datei (fuer 'opkg -e ... update/install') --"
ls -la /etc/opkg/openwrt/distfeeds.conf 2>&1
echo "-- arch.conf (nur fuer den NICHT verifizierten 07.25+-Workaround relevant) --"
cat /etc/opkg/arch.conf 2>&1
opkg print-architecture 2>&1
opkg list-installed 2>&1 | grep -i mosquitto
which mosquitto_pub mosquitto_sub 2>&1

echo
echo "===== Speicher ====="
free -h 2>&1
df -h 2>&1

echo
echo "===== WireGuard (nativer MQTT-Status?) ====="
# Felder wie im Dump, ohne privaten Schluessel (Interface-Zeile) und
# Preshared Key (Peer-Zeile).
wg show all dump 2>&1 | awk -F'\t' -v OFS='\t' 'NF==5 { $2="***" } NF>=9 { $3="***" } { print }'
uci show wireguard 2>&1 | head -20 | redact

echo
echo "===== Data to Server (native MQTT-Publisher, falls schon konfiguriert) ====="
uci show data_sender 2>&1 | redact

echo
echo "===== Beschreibbare Pfade (WICHTIG fuer install.sh's Zielverzeichnisse) ====="
mount | grep -E "on / |on /etc |on /usr/local |overlay"
echo "-- Testschreibzugriff --"
for p in /usr/bin /usr/local/bin /usr/local/usr/bin /www /www/cgi-bin /usr/lib /usr/local/lib /usr/local/usr/lib /usr/local/www; do
	if touch "$p/.writetest" 2>/dev/null; then
		echo "$p: beschreibbar"
		rm -f "$p/.writetest"
	else
		echo "$p: NICHT beschreibbar"
	fi
done
echo "(Auf RUTX_R_00.07.25.2 sind nur /etc und /usr/local beschreibbar - siehe"
echo " docs/technik.md. install.sh zielt entsprechend auf"
echo " /usr/local/usr/... bzw. /usr/local/www/..., NICHT /usr/bin oder /www.)"

echo
echo "===== uhttpd / cgi-bin (fuer das GUI auf einer eigenen Instanz noetig) ====="
uci show uhttpd 2>&1 | redact
ls -la /www/cgi-bin 2>&1
echo "(Teltonikas eigene uhttpd.main hat cgi_prefix='/cgi-bin' unter /www -"
echo " install.sh legt dafuer eine EIGENE Instanz an, siehe docs/technik.md,"
echo " weil /www selbst nicht beschreibbar ist.)"
