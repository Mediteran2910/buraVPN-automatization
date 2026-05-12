# buraVPN networking rules (Beryl)

Configures a GL.iNet Beryl router as a **travel router** that pushes LAN traffic through the NetBird tunnel. **Exit-node** mode is a no-op on Beryl — the stock firewall + NetBird routing handle it out of the box, so the heartbeat client can still call `buravpn_networking exit-node` safely without anything to undo.

## Requirements

- OpenWrt / GL.iNet Beryl
- NetBird installed and connected (`wt0` is up, the `netbird` routing table exists)
- Root shell

## Install

### One-liner

```bash
wget -O - https://raw.githubusercontent.com/mediteran2910/buraVPN-automatization/main/install.sh | sh
```

### Manual

```bash
wget https://raw.githubusercontent.com/mediteran2910/buraVPN-automatization/main/buravpn_networking.sh -O /usr/bin/buravpn_networking
chmod +x /usr/bin/buravpn_networking
```

## Usage

```bash
buravpn_networking travel       # apply travel-router rules
buravpn_networking exit-node    # no-op on Beryl, logs and exits 0
```

The heartbeat client invokes this script automatically whenever the tunnel role changes (see `client-beryl/heartbeat/tunnel.go`). The script is idempotent — re-runs check each rule with `iptables -C` / `ip rule show` before adding, so duplicate rules won't stack.

## What travel mode does

Five commands, each guarded against duplicate insertion:

```sh
iptables -t mangle -A FORWARD -i br-lan -j MARK --set-mark 0x1
ip rule add fwmark 0x1 lookup netbird priority 100
iptables -t nat -A POSTROUTING -o wt0 -j MASQUERADE
iptables -I FORWARD -i br-lan -o wt0 -j ACCEPT
iptables -I FORWARD -i wt0 -o br-lan -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
```

In plain English:

1. Mark every packet forwarded from LAN with `0x1`.
2. Route marked packets through NetBird's routing table.
3. NAT packets leaving `wt0` so the exit node sees a single source IP.
4. Permit LAN → `wt0` in the filter table.
5. Permit return traffic `wt0` → LAN for established / related flows.

## Verify

```bash
ip rule show | grep netbird
iptables -t mangle -S FORWARD
iptables -t nat   -S POSTROUTING
iptables          -S FORWARD
netbird status
```

You should see the four iptables rules and an `ip rule` at priority 100 pointing at the `netbird` table.

## Troubleshooting

**`ip rule add` fails with "table netbird does not exist"** — NetBird hasn't created its routing table yet. Bring the tunnel up first (`netbird up`), confirm `wt0` exists, then re-run the script.

**No internet on LAN clients** — confirm `wt0` is up, the `netbird` table has a default route, and the exit-node side is reachable. The five rules above only do their job if NetBird's own routing is healthy.

**Heartbeat keeps re-applying** — the script is idempotent; repeated invocations should be cheap. If you see duplicate rules, check whether `iptables -C` failed (e.g., because the syntax shifted) and adjust.

## Uninstall

```bash
rm /usr/bin/buravpn_networking

# Remove travel-mode rules (safe to ignore "no chain/target/match" warnings)
iptables -t mangle -D FORWARD -i br-lan -j MARK --set-mark 0x1
ip rule del fwmark 0x1 lookup netbird priority 100
iptables -t nat   -D POSTROUTING -o wt0 -j MASQUERADE
iptables          -D FORWARD -i br-lan -o wt0 -j ACCEPT
iptables          -D FORWARD -i wt0 -o br-lan -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
```

## ⚠️ Disclaimer

This script edits firewall and routing state. Test in a safe environment before deploying to production routers.
