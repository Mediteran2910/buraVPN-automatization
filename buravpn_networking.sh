#!/bin/sh

MODE="$1"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

log_info() {
    echo -e "${GREEN}[INFO]${NC} $1"
}

log_warn() {
    echo -e "${YELLOW}[WARN]${NC} $1"
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

if [ -z "$MODE" ]; then
    log_error "Usage: $0 [exit-node|travel]"
    exit 1
fi

if [ "$MODE" != "exit-node" ] && [ "$MODE" != "travel" ]; then
    log_error "Invalid mode: $MODE"
    log_error "Use 'exit-node' or 'travel'"
    exit 1
fi

log_info "============================================"
log_info "Configuring buraVPN in mode: $MODE"
log_info "============================================"

echo ""
log_info "Step 0: Enabling IP forwarding..."

# Check current state
CURRENT_FORWARD=$(cat /proc/sys/net/ipv4/ip_forward)

if [ "$CURRENT_FORWARD" = "1" ]; then
    log_info "IP forwarding already enabled"
else
    log_warn "IP forwarding was disabled, enabling now..."
    echo 1 > /proc/sys/net/ipv4/ip_forward
fi

# Ensure it persists across reboots
if ! grep -q "^net.ipv4.ip_forward=1" /etc/sysctl.conf 2>/dev/null; then
    log_info "Adding IP forwarding to sysctl.conf for persistence..."
    echo "net.ipv4.ip_forward=1" >> /etc/sysctl.conf
else
    log_info "IP forwarding already in sysctl.conf"
fi

echo ""
log_info "Step 1: Configuring VPN zone..."

ZONE_EXISTS=$(uci show firewall.bura_vpn_zone 2>/dev/null)

if [ -z "$ZONE_EXISTS" ]; then
    log_info "Creating buraVPN zone..."
    uci set firewall.bura_vpn_zone=zone
    uci set firewall.bura_vpn_zone.name='buraVPN'
    uci set firewall.bura_vpn_zone.input='ACCEPT'
    uci set firewall.bura_vpn_zone.output='ACCEPT'
    uci set firewall.bura_vpn_zone.forward='ACCEPT'
    uci set firewall.bura_vpn_zone.masq='1'
    uci set firewall.bura_vpn_zone.device='wt0'
else
    log_warn "buraVPN zone already exists, updating..."
    uci set firewall.bura_vpn_zone.name='buraVPN'
    uci set firewall.bura_vpn_zone.input='ACCEPT'
    uci set firewall.bura_vpn_zone.output='ACCEPT'
    uci set firewall.bura_vpn_zone.forward='ACCEPT'
    uci set firewall.bura_vpn_zone.masq='1'
    uci set firewall.bura_vpn_zone.device='wt0'
fi

echo ""
log_info "Step 2: Configuring forwarding rules..."

if [ "$MODE" = "travel" ]; then
    log_info "Configuring TRAVEL ROUTER mode (LAN -> VPN)..."

    FWD_EXISTS=$(uci show firewall.bura_lan_to_vpn 2>/dev/null)

    if [ -z "$FWD_EXISTS" ]; then
        log_info "Creating LAN->VPN forwarding..."
        uci set firewall.bura_lan_to_vpn=forwarding
    fi

    uci set firewall.bura_lan_to_vpn.src='lan'
    uci set firewall.bura_lan_to_vpn.dest='buraVPN'
    uci set firewall.bura_lan_to_vpn.enabled='1'

    # Disable LAN->WAN forwarding (killswitch - force VPN only)
    log_warn "Disabling LAN->WAN forwarding to enforce VPN-only traffic (killswitch)..."

    # Find the LAN->WAN forwarding rule
    LAN_WAN_FWD=$(uci show firewall | grep "forwarding\[" | grep "\.src='lan'" | grep "\.dest='wan'" | cut -d'.' -f1-2 | head -n1)

    if [ -n "$LAN_WAN_FWD" ]; then
        log_info "Found LAN->WAN forwarding rule: $LAN_WAN_FWD"
        uci set ${LAN_WAN_FWD}.enabled='0'
        log_info "Disabled LAN->WAN forwarding - traffic MUST go through VPN"
    else
        log_warn "LAN->WAN forwarding rule not found (may already be disabled)"
    fi

    # Disable exit-node forwarding if it exists
    uci set firewall.bura_vpn_to_wan.enabled='0' 2>/dev/null

elif [ "$MODE" = "exit-node" ]; then
    log_info "Configuring EXIT NODE mode (VPN -> WAN)..."

    FWD_EXISTS=$(uci show firewall.bura_vpn_to_wan 2>/dev/null)

    if [ -z "$FWD_EXISTS" ]; then
        log_info "Creating VPN->WAN forwarding..."
        uci set firewall.bura_vpn_to_wan=forwarding
    fi

    uci set firewall.bura_vpn_to_wan.src='buraVPN'
    uci set firewall.bura_vpn_to_wan.dest='wan'
    uci set firewall.bura_vpn_to_wan.enabled='1'

    # Re-enable LAN->WAN for exit node (it needs normal internet access)
    log_info "Re-enabling LAN->WAN forwarding for exit node..."

    LAN_WAN_FWD=$(uci show firewall | grep "forwarding\[" | grep "\.src='lan'" | grep "\.dest='wan'" | cut -d'.' -f1-2 | head -n1)

    if [ -n "$LAN_WAN_FWD" ]; then
        uci set ${LAN_WAN_FWD}.enabled='1'
        log_info "Enabled LAN->WAN forwarding"
    fi

    # Disable travel-router forwarding if it exists
    uci set firewall.bura_lan_to_vpn.enabled='0' 2>/dev/null
fi

echo ""
log_info "Step 3: Ensuring global forward policy is ACCEPT..."
uci set firewall.@defaults[0].forward='ACCEPT'

log_info "Committing firewall changes..."
uci commit firewall

echo ""
log_info "Step 4: Configuring IP rules..."

RULE_EXISTS=$(ip rule show | grep "from 100.77.0.0/16 lookup main")

if [ -z "$RULE_EXISTS" ]; then
    log_info "Adding IP rule: from 100.77.0.0/16 lookup main priority 1050"
    ip rule add from 100.77.0.0/16 lookup main priority 1050
else
    log_warn "IP rule already exists, skipping..."
fi

echo ""
log_info "Step 5: Configuring routes..."

if ! ip link show wt0 >/dev/null 2>&1; then
    log_warn "Netbird interface (wt0) is not up!"
    log_warn "Routes will be configured, but may not work until Netbird is started."
fi

if [ "$MODE" = "exit-node" ]; then
    log_info "EXIT NODE: Removing split default routes (if they exist)..."

    ip route del 0.0.0.0/1 dev wt0 2>/dev/null && log_info "Removed 0.0.0.0/1" || log_warn "Route 0.0.0.0/1 not found"
    ip route del 128.0.0.0/1 dev wt0 2>/dev/null && log_info "Removed 128.0.0.0/1" || log_warn "Route 128.0.0.0/1 not found"

elif [ "$MODE" = "travel" ]; then
    log_info "TRAVEL ROUTER: Configuring VPN killswitch routes..."

    # Remove any existing default routes that could leak traffic
    log_warn "Removing default routes to prevent leaks (killswitch)..."

    # Get all default routes
    DEFAULT_ROUTES=$(ip route show | grep "^default" | grep -v "wt0")

    if [ -n "$DEFAULT_ROUTES" ]; then
        while IFS= read -r route; do
            log_info "Removing: $route"
            ip route del $route 2>/dev/null
        done << EOF
$DEFAULT_ROUTES
EOF
    else
        log_info "No non-VPN default routes found"
    fi

    # Add split default routes through VPN
    log_info "Adding split default routes through VPN..."

    ROUTE1=$(ip route show | grep "0.0.0.0/1 dev wt0")
    ROUTE2=$(ip route show | grep "128.0.0.0/1 dev wt0")

    if [ -z "$ROUTE1" ]; then
        ip route add 0.0.0.0/1 dev wt0 && log_info "Added 0.0.0.0/1 dev wt0" || log_error "Failed to add 0.0.0.0/1"
    else
        log_warn "Route 0.0.0.0/1 already exists"
    fi

    if [ -z "$ROUTE2" ]; then
        ip route add 128.0.0.0/1 dev wt0 && log_info "Added 128.0.0.0/1 dev wt0" || log_error "Failed to add 128.0.0.0/1"
    else
        log_warn "Route 128.0.0.0/1 already exists"
    fi

    log_warn "KILLSWITCH ACTIVE: If VPN goes down, internet will be blocked!"
fi

echo ""
log_info "Step 6: Configuring DNS..."

# Remove existing DNS entries to avoid duplicates
uci del_list dhcp.lan.dhcp_option='6,8.8.8.8' 2>/dev/null
uci del_list dhcp.lan.dhcp_option='6,8.8.4.4' 2>/dev/null
uci del_list dhcp.@dnsmasq[0].server='8.8.8.8' 2>/dev/null
uci del_list dhcp.@dnsmasq[0].server='8.8.4.4' 2>/dev/null

# Add DNS configuration
log_info "Setting Google DNS for DHCP clients and dnsmasq..."
uci add_list dhcp.lan.dhcp_option='6,8.8.8.8'
uci add_list dhcp.lan.dhcp_option='6,8.8.4.4'
uci add_list dhcp.@dnsmasq[0].server='8.8.8.8'
uci add_list dhcp.@dnsmasq[0].server='8.8.4.4'
uci commit dhcp
/etc/init.d/dnsmasq restart

echo ""
log_info "Step 7: Restarting firewall..."
/etc/init.d/firewall restart

echo ""
log_info "============================================"
log_info "buraVPN Configuration Complete!"
log_info "============================================"
log_info "Mode: $MODE"
log_info "Zone: buraVPN (wt0)"

if [ "$MODE" = "travel" ]; then
    log_info "Forwarding: LAN -> buraVPN ONLY"
    log_info "Routes: VPN-only (0.0.0.0/1, 128.0.0.0/1 via wt0)"
    log_warn "KILLSWITCH ENABLED: LAN->WAN disabled, default routes removed"
    log_warn "If VPN goes down, internet access will be BLOCKED (no leaks)"
else
    log_info "Forwarding: buraVPN -> WAN, LAN -> WAN"
    log_info "Routes: Normal default (exit node mode)"
fi

log_info "IP Rule: 100.77.0.0/16 -> main table"
log_info "IP Forwarding: Enabled"
log_info "DNS: Google DNS (8.8.8.8, 8.8.4.4)"
log_info "Global Forward Policy: ACCEPT"
log_info "============================================"

echo ""
log_info "To verify configuration:"
log_info "  - Firewall zones: uci show firewall | grep bura"
log_info "  - Firewall fwd:   uci show firewall | grep forwarding"
log_info "  - IP forwarding:  cat /proc/sys/net/ipv4/ip_forward"
log_info "  - IP rules:       ip rule show"
log_info "  - Routes:         ip route show"
log_info "  - DNS config:     uci show dhcp | grep -E '(dhcp_option|server)'"
log_info ""

if command -v netbird >/dev/null 2>&1; then
    log_info "Netbird status:"
    netbird status 2>/dev/null || log_warn "Netbird is not running"
else
    log_warn "Netbird command not found. Make sure Netbird is installed."
fi

exit 0