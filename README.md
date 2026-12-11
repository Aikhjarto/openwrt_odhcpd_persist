# Keep DHCPv6 hostnames across reboots on OpenWrt (odhcpd)

On OpenWrt, IPv4 leases survive a reboot if dnsmasq's `leasefile` is on persistent storage
(for example a USB stick). IPv6 is different: odhcpd hands out the DHCPv6 addresses and keeps
its leases only in memory. Its `leasefile` is written, but never read back at startup (tested
with odhcpd 2026.06.29). After a reboot, or an odhcpd restart, every IPv6 name
(`laptop.lan` → AAAA) is gone until that client renews its lease.

`odhcpd-persist.sh` runs as odhcpd's `leasetrigger`. It remembers every hostname/address pair
from the lease file, with the time it was last seen, in a file on persistent storage. The pairs
that odhcpd does not hold at the moment (because it just restarted) go into
`/tmp/hosts/odhcpd-persist`, which dnsmasq reads like odhcpd's own hosts file. Then it calls
odhcpd's default trigger `/usr/sbin/odhcpd-update`, which makes dnsmasq reread the hosts files.
At boot, `/etc/init.d/odhcpd-persist` runs the script once so the names are back right away.

Details:

* Only addresses (`/128`, IA_NA) with a valid hostname are kept, not delegated prefixes.
* When odhcpd knows a name again, its remembered entries are dropped, so a changed address
  replaces the old one instead of adding a second AAAA record.
* A name not seen for `persist_maxage` seconds (default 7 days) is forgotten.
* Routers without a real-time clock boot with an old time until NTP syncs. While the clock is
  behind the file's modification time, the script serves the stored names but does not write
  the file, so the pre-NTP times can't age everything out later.
* The file is only rewritten when a pair changed, or at most once an hour to refresh the times,
  to spare the flash.
* If the directory of `persist_file` is missing (stick not mounted), nothing is written, so the
  file never lands on the router's overlay by accident.

## Install

Copy `etc/` and `usr/` to the router, keeping the executable flags:

```sh
scp -O -r etc usr root@router:/
```

Set the trigger and, if needed, the storage path (default `/mnt/sda1/persistent/odhcpd-hosts`;
the directory must exist on the mounted storage). odhcpd ignores the two `persist_*` options.

```sh
uci set dhcp.odhcpd.leasetrigger='/usr/local/bin/odhcpd-persist.sh'
uci set dhcp.odhcpd.persist_file='/mnt/sda1/persistent/odhcpd-hosts'
uci set dhcp.odhcpd.persist_maxage='604800'
uci commit dhcp
/etc/init.d/odhcpd-persist enable
/etc/init.d/odhcpd restart
```

The init script starts at 36: after fstab (11) has mounted the storage, dnsmasq (19) and
odhcpd (35). Keep everything across `sysupgrade` by adding these lines to
`/etc/sysupgrade.conf`:

```
/usr/local/
/etc/init.d/odhcpd-persist
/etc/rc.d/S36odhcpd-persist
```

## Uninstall

```sh
uci set dhcp.odhcpd.leasetrigger='/usr/sbin/odhcpd-update'
uci delete dhcp.odhcpd.persist_file; uci delete dhcp.odhcpd.persist_maxage
uci commit dhcp
/etc/init.d/odhcpd-persist stop; /etc/init.d/odhcpd-persist disable
rm /etc/init.d/odhcpd-persist /usr/local/bin/odhcpd-persist.sh
/etc/init.d/odhcpd restart
```
