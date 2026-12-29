#!/bin/sh
# uninstall.sh - stoppt/deaktiviert den Dienst und entfernt die Dateien
# wieder vom RUTX50. Laesst /etc/rut-agent.conf standardmaessig
# stehen (enthaelt ggf. angepasste Werte) - mit --purge auch die entfernen.
# Entfernt auch den in install.sh/ipk/postinst gesetzten
# Firmware-Update-Sicherheitsnetz-Eintrag in /etc/sysupgrade.conf (siehe
# docs/technik.md "Firmware-Updates") - sonst blieben dort Pfade stehen, die
# nach diesem Uninstall gar nicht mehr existieren.
set -e

ROUTER_HOST="${ROUTER_HOST:-192.168.1.1}"
ROUTER_USER="${ROUTER_USER:-root}"
DEST="${ROUTER_USER}@${ROUTER_HOST}"
PURGE="${1:-}"

ssh "$DEST" '
	/etc/init.d/rut-agent stop 2>/dev/null
	/etc/init.d/rut-agent disable 2>/dev/null
	rm -f /etc/init.d/rut-agent
	rm -rf /usr/local/usr/bin/rut-agent.sh
	rm -rf /usr/local/usr/lib/rut-agent
	rm -rf /usr/local/www/rut-agent
	rm -f /usr/local/www/cgi-bin/rut-agent-api
	rm -rf /tmp/rut-agent-cache
	if uci get uhttpd.rut_agent >/dev/null 2>&1; then
		uci delete uhttpd.rut_agent
		uci commit uhttpd
		/etc/init.d/uhttpd restart
	fi
	[ -f /etc/sysupgrade.conf ] && sed -i "/# BEGIN rut-agent/,/# END rut-agent/d" /etc/sysupgrade.conf
	rm -f /etc/backup_packages/rut-agent.ipk
	rm -rf /usr/local/usr/share/rut-agent
'

if [ "$PURGE" = "--purge" ]; then
	ssh "$DEST" 'rm -f /etc/rut-agent.conf'
	echo "--> Entfernt (inkl. Config)."
else
	echo "--> Entfernt (Config /etc/rut-agent.conf blieb erhalten, --purge zum Loeschen)."
fi
