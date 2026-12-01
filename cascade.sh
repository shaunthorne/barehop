#!/bin/bash
# Local entry-node setup. Routing logic is extracted from pinned upstream CASCADE.md.
set -euo pipefail
umask 077
cd /root/barehop
endpoint="$1"
gateway="$2"
conf=/etc/amnezia/amneziawg/awg1.conf
test -s peer.conf
test -s awg-routing.sh
bash -n awg-routing.sh
trap 'rm -f peer.conf peer.normalized' EXIT

# Do not overwrite a foreign tunnel.
awk '
  /^[[:space:]]*(DNS|Table)[[:space:]]*=/ {next}
  /^\[Interface\]/ {print; print "Table = off"; next}
  /^[[:space:]]*Endpoint[[:space:]]*=/ {
    split($0,a,"="); gsub(/[[:space:]]/,"",a[2]);
    n=split(a[2],b,":"); if(n!=2 || b[2] !~ /^[0-9]+$/) exit 1;
    print "Endpoint = " ep ":" b[2]; next
  }
  {print}
' ep="$endpoint" peer.conf > peer.normalized
grep -q '^Table = off$' peer.normalized
grep -q '^PrivateKey[[:space:]]*=' peer.normalized
grep -q '^PublicKey[[:space:]]*=' peer.normalized
grep -q '^Endpoint[[:space:]]*=' peer.normalized
grep -q '^AllowedIPs[[:space:]]*=.*0\.0\.0\.0/0' peer.normalized
if [ -e "$conf" ] && ! cmp -s "$conf" peer.normalized; then
    echo "Existing awg1.conf differs; refusing to overwrite" >&2
    exit 1
fi

apt-get update
apt-get install -y ipset curl
install -m 600 peer.normalized "$conf"
install -m 700 awg-routing.sh /root/awg/awg-routing.sh

# Independent guard before awg0 comes up, including boot when awg1 fails.
# mangle/FORWARD runs before the upstream filter/FORWARD accept.
cat > /root/barehop/guard.sh <<'EOF'
#!/bin/bash
set -euo pipefail
ipset create ru hash:net -exist
iptables -w -t mangle -C FORWARD -i awg0 ! -o awg1 -m set ! --match-set ru dst -j DROP 2>/dev/null ||
iptables -w -t mangle -I FORWARD 1 -i awg0 ! -o awg1 -m set ! --match-set ru dst -j DROP
EOF
chmod 700 /root/barehop/guard.sh
install -d -m 755 /etc/systemd/system/awg-quick@awg0.service.d
cat > /etc/systemd/system/awg-quick@awg0.service.d/barehop.conf <<'EOF'
[Service]
ExecStartPre=/root/barehop/guard.sh
EOF
/root/barehop/guard.sh

cat > /etc/systemd/system/barehop-routing.service <<'EOF'
[Unit]
Description=Barehop cascade routing
Wants=network-online.target
Requires=awg-quick@awg0.service awg-quick@awg1.service
After=network-online.target awg-quick@awg0.service awg-quick@awg1.service

[Service]
Type=oneshot
ExecStart=/root/awg/awg-routing.sh

[Install]
WantedBy=multi-user.target awg-quick@awg0.service awg-quick@awg1.service
EOF
cat > /etc/systemd/system/barehop-routing.timer <<'EOF'
[Unit]
Description=Refresh Russian networks for Barehop

[Timer]
OnCalendar=daily
Persistent=true

[Install]
WantedBy=timers.target
EOF

systemctl daemon-reload
systemctl enable --now awg-quick@awg1.service
# An actual handshake and inner peer reachability, not just interface existence.
ok=0
for i in $(seq 1 12); do
    if ping -I awg1 -c 1 -W 2 "$gateway" >/dev/null 2>&1 &&
       awg show awg1 latest-handshakes | awk '$2>0 {ok=1} END{exit !ok}'; then
        ok=1
        break
    fi
    sleep 3
done
if [ "$ok" -ne 1 ]; then
    echo "Exit tunnel reachability failed; inspect awg1 and exit firewall" >&2
    exit 1
fi
systemctl enable barehop-routing.service
systemctl start barehop-routing.service
systemctl enable --now barehop-routing.timer
ip -4 route show table 100 | grep -q '^default dev awg1'
ip -4 route show table 100 | grep -q '^unreachable default'
ip -4 rule show | grep -q 'fwmark 0x1 lookup 100'
echo "Tunnel reachable; routing and boot guard installed."
