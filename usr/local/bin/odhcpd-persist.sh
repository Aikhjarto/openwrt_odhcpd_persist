#!/bin/sh
# odhcpd-persist.sh: keep DHCPv6 hostnames (odhcpd) across reboots.
#
# odhcpd keeps its leases only in memory and writes them to a file in /tmp, so all IPv6
# names are gone after a reboot until each client renews. This script runs as odhcpd's
# leasetrigger. It records every name/address pair it sees, with a "last seen" time, in a
# file on persistent storage, and serves the pairs odhcpd does not currently know as a hosts
# file for dnsmasq. At boot /etc/init.d/odhcpd-persist runs it once to restore the names.
#
# Settings (optional, in the odhcpd section of /etc/config/dhcp; odhcpd ignores them):
#   option persist_file   '/mnt/sda1/persistent/odhcpd-hosts'   (default)
#   option persist_maxage '604800'   forget a name not seen for this many seconds (7 days)

PERSIST=$(uci -q get dhcp.odhcpd.persist_file); PERSIST=${PERSIST:-/mnt/sda1/persistent/odhcpd-hosts}
MAXAGE=$(uci -q get dhcp.odhcpd.persist_maxage); MAXAGE=${MAXAGE:-604800}
LEASES=$(uci -q get dhcp.odhcpd.leasefile)
HOSTSDIR=$(uci -q get dhcp.odhcpd.hostsdir); HOSTSDIR=${HOSTSDIR:-/tmp/hosts}
OUT=$HOSTSDIR/odhcpd-persist

run() {
	# Storage not mounted (e.g. USB stick missing): change nothing, never write to the overlay.
	[ -d "${PERSIST%/*}" ] || return 0
	[ -n "$LEASES" ] && [ -f "$LEASES" ] || LEASES=/dev/null
	[ -f "$PERSIST" ] || : > "$PERSIST"
	now=$(date +%s)
	# Routers without RTC boot with an old clock until NTP syncs: do not age entries then.
	age=1; [ "$now" -lt "$(date -r "$PERSIST" +%s)" ] && age=0

	new=/tmp/odhcpd-persist.new	# compare in RAM; the storage is written only on changes
	# Lease file lines: # iface duid iaid hostname expiry hostid prefixlen addr/len ...
	# Only IA_NA addresses (/128) with a usable hostname; delegated prefixes are skipped.
	awk -v now="$now" -v maxage="$MAXAGE" -v age="$age" -v lf="$LEASES" '
		FILENAME == lf {
			if ($1 != "#" || $5 !~ /^[A-Za-z0-9][A-Za-z0-9-]*$/) next
			for (i = 9; i <= NF; i++) if ($i ~ /\/128$/) {
				a = $i; sub(/\/128$/, "", a); cur[a] = $5; curname[$5] = 1
			}
			next
		}
		NF == 3 && !($2 in cur) && !($3 in curname) && (!age || now - $1 <= maxage) { print }
		END { for (a in cur) print now, a, cur[a] }
	' "$LEASES" "$PERSIST" | sort -k3,3 -k2,2 > "$new"

	# Store only with a plausible clock (times from before NTP would age everything out later),
	# and limit USB/flash writes: only if a pair changed or the stored times are > 1 h old.
	if [ "$age" = 1 ] && { [ "$(cut -d' ' -f2- "$new")" != "$(cut -d' ' -f2- "$PERSIST")" ] ||
	   [ $((now - $(date -r "$PERSIST" +%s))) -ge 3600 ]; }; then
		cp "$new" "$PERSIST.tmp" && mv "$PERSIST.tmp" "$PERSIST"
		rm -f "$new"
	else
		rm -f "$new"
	fi

	# Serve the remembered pairs that odhcpd does not hold right now (before the first store
	# after boot, $PERSIST still holds the pairs from before the reboot).
	awk -v lf="$LEASES" '
		FILENAME == lf { if ($1 == "#") { n[$5] = 1; for (i = 9; i <= NF; i++) { a = $i; sub(/\/.*/, "", a); c[a] = 1 } } next }
		!($2 in c) && !($3 in n) { print $2, $3 }
	' "$LEASES" "$PERSIST" > "$OUT.tmp"
	if cmp -s "$OUT.tmp" "$OUT"; then rm -f "$OUT.tmp"; else mv "$OUT.tmp" "$OUT"; fi
}

run
# odhcpd's default trigger: make dnsmasq reread the hosts files (SIGHUP through procd).
exec /usr/sbin/odhcpd-update
