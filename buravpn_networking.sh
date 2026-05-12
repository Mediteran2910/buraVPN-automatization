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

log_info "Configuring buraVPN in mode: $MODE"

if [ "$MODE" = "exit-node" ]; then
    log_info "Exit-node mode: nothing to configure on Beryl (handled out of the box)."
    exit 0
fi

# travel mode

# Each rule is added only if a matching one isn't already present, so this
# script is safe to re-run when the heartbeat re-applies the config.

apply_iptables() {
    table="$1"
    chain="$2"
    shift 2
    if iptables -t "$table" -C "$chain" "$@" 2>/dev/null; then
        log_warn "iptables -t $table $chain $* already present, skipping"
    else
        iptables -t "$table" -A "$chain" "$@" && \
            log_info "Added iptables -t $table -A $chain $*" || \
            log_error "Failed: iptables -t $table -A $chain $*"
    fi
}

insert_iptables() {
    chain="$1"
    shift
    if iptables -C "$chain" "$@" 2>/dev/null; then
        log_warn "iptables $chain $* already present, skipping"
    else
        iptables -I "$chain" "$@" && \
            log_info "Inserted iptables -I $chain $*" || \
            log_error "Failed: iptables -I $chain $*"
    fi
}

log_info "Step 1: Mark LAN forward traffic (mangle FORWARD, mark 0x1)"
apply_iptables mangle FORWARD -i br-lan -j MARK --set-mark 0x1

log_info "Step 2: Route marked traffic via the netbird table"
if ip rule show | grep -q "fwmark 0x1 lookup netbird"; then
    log_warn "ip rule for fwmark 0x1 already present, skipping"
else
    ip rule add fwmark 0x1 lookup netbird priority 100 && \
        log_info "Added ip rule: fwmark 0x1 lookup netbird priority 100" || \
        log_error "Failed to add ip rule (is the 'netbird' table defined? netbird usually creates it when wt0 comes up)"
fi

log_info "Step 3: Masquerade traffic leaving wt0"
apply_iptables nat POSTROUTING -o wt0 -j MASQUERADE

log_info "Step 4: Allow LAN -> wt0 forwarding"
insert_iptables FORWARD -i br-lan -o wt0 -j ACCEPT

log_info "Step 5: Allow return traffic wt0 -> LAN (established/related)"
insert_iptables FORWARD -i wt0 -o br-lan -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT

if ! ip link show wt0 >/dev/null 2>&1; then
    log_warn "Netbird interface (wt0) is not up — rules are in place but won't pass traffic until netbird connects."
fi

echo ""
log_info "============================================"
log_info "buraVPN travel-router configuration applied"
log_info "============================================"
log_info "Mode: travel"
log_info "Mark:  br-lan FORWARD -> 0x1"
log_info "Rule:  fwmark 0x1 lookup netbird (priority 100)"
log_info "NAT:   POSTROUTING -o wt0 MASQUERADE"
log_info "FWD:   br-lan <-> wt0 (return: RELATED,ESTABLISHED)"
log_info "============================================"
log_info "Verify:"
log_info "  ip rule show | grep netbird"
log_info "  iptables -t mangle -S FORWARD"
log_info "  iptables -t nat -S POSTROUTING"
log_info "  iptables -S FORWARD"

if command -v netbird >/dev/null 2>&1; then
    echo ""
    log_info "Netbird status:"
    netbird status 2>/dev/null || log_warn "Netbird is not running"
fi

exit 0
