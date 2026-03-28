#!/bin/bash
#===================================================================
#   ███╗   ██╗███████╗██╗  ██╗████████╗███████╗███╗   ██╗
#   ████╗  ██║██╔════╝╚██╗██╔╝╚══██╔══╝██╔════╝████╗  ██║
#   ██╔██╗ ██║█████╗   ╚███╔╝    ██║   █████╗  ██╔██╗ ██║
#   ██║╚██╗██║██╔══╝   ██╔██╗    ██║   ██╔══╝  ██║╚██╗██║
#   ██║ ╚████║███████╗██╔╝ ██╗   ██║   ███████╗██║ ╚████║
#   ╚═╝  ╚═══╝╚══════╝╚═╝  ╚═╝   ╚═╝   ╚══════╝╚═╝  ╚═══╝
#          NextGen SlowDNS Manager — Advanced DNS Tunneling
#===================================================================
VERSION="1.0.0"
WORKDIR="/etc/slowdns-pro"
USER_DB="$WORKDIR/users.db"
SERVICE_FILE="/etc/systemd/system/slowdns.service"
CONF_FILE="$WORKDIR/config.conf"

# ─── Colors ──────────────────────────────────────────────────────
G='\033[0;32m' C='\033[0;36m' Y='\033[0;33m' R='\033[0;31m'
W='\033[1;37m' D='\033[2;37m' B='\033[0;34m' N='\033[0m'
T_L="╔" T_R="╗" B_L="╚" B_R="╝" H_L="╠" H_R="╣" V="║" H="═"
DOT="●" CHK="✓" CRS="✗" STAR="★" BOLT="⚡" SHD="▲"

# ─── Global variables (will be loaded from config) ──────────────
DOMAIN="" NS_SERVER="" LISTEN_PORT="" MAGIC_PREFIX=""
PUBKEY_FILE="$WORKDIR/pubkey.txt" PRIVKEY_FILE="$WORKDIR/privkey.txt"
SLOWDNS_BIN="$WORKDIR/slowdns" OS="unknown" OS_VER="" PKG_MGR=""

# ─── Helper functions for boxes ──────────────────────────────────
box_top() { local w=$1; echo -e "${G}${T_L}$(printf '%0.s'"$H" $(seq 1 $w))${T_R}${N}"; }
box_mid() { local w=$1 txt=$2 clr=${3:-$W}; local pad=$((w - ${#txt})); [[ $pad -lt 0 ]] && pad=0; echo -e "${G}${V}${N} ${clr}${txt}$(printf '%0.s ' $(seq 1 $pad))${N} ${G}${V}${N}"; }
box_bot() { local w=$1; echo -e "${G}${B_L}$(printf '%0.s'"$H" $(seq 1 $w))${B_R}${N}"; }
box_sep() { local w=$1; echo -e "${G}${H_L}$(printf '%0.s'"$H" $(seq 1 $w))${H_R}${N}"; }

# ─── Utility functions ───────────────────────────────────────────
ok()   { echo -e " ${G}[${CHK}]${N} $1"; }
err()  { echo -e " ${R}[${CRS}]${N} $1"; }
warn() { echo -e " ${Y}[!]${N} $1"; }
info() { echo -e " ${C}[i]${N} $1"; }
pause() { echo -e "\n${D}Press [Enter] to continue...${N}"; read -s; }
confirm() { echo -ne "${Y}[?]${N} $1 ${D}(y/n): ${N}"; read -r ans; [[ "$ans" =~ ^[Yy]$ ]]; }

# ─── System checks ───────────────────────────────────────────────
check_root() {
    [[ $EUID -ne 0 ]] && err "Must be run as root." && exit 1
}

check_os() {
    if [[ -f /etc/os-release ]]; then
        . /etc/os-release
        OS="$ID"
        OS_VER="$VERSION_ID"
    else
        OS="unknown"
    fi
    case "$OS" in
        ubuntu|debian) PKG_MGR="apt" ;;
        centos|rhel|rocky|almalinux) PKG_MGR="dnf" ;;
        *) err "Unsupported OS: $OS"; exit 1 ;;
    esac
    ok "OS: ${C}${OS^} ${OS_VER}${N}"
}

check_port53() {
    if ss -tulnp | grep -q ':53 '; then
        local proc=$(ss -tulnp | grep ':53 ' | head -1 | grep -oP 'users:\(\("\K[^"]+')
        warn "Port 53 used by: ${C}$proc${N}"
        if confirm "Stop $proc?"; then
            systemctl stop "$proc" 2>/dev/null
            systemctl disable "$proc" 2>/dev/null
            ok "Stopped."
        else
            err "Port 53 must be free for SlowDNS."; exit 1
        fi
    fi
}

install_deps() {
    info "Installing dependencies..."
    local deps="wget curl unzip dnsutils net-tools jq"
    [[ "$PKG_MGR" == "dnf" ]] && deps="wget curl unzip bind-utils net-tools jq"
    [[ "$PKG_MGR" == "apt" ]] && apt-get update -qq && apt-get install -y -qq $deps > /dev/null 2>&1
    [[ "$PKG_MGR" == "dnf" ]] && dnf install -y -q $deps > /dev/null 2>&1
    ok "Dependencies installed."
}

# ─── SlowDNS binary download (with manual fallback) ─────────────
download_slowdns() {
    mkdir -p "$WORKDIR"
    local raw_urls=(
        "https://github.com/nicedayandy/SlowDNS/raw/master/slowdns"
        "https://github.com/nicedayandy/SlowDNS/raw/main/slowdns"
        "https://github.com/e181400/slowdns/raw/master/slowdns"
    )
    info "Phase 1/3: Trying direct downloads..."
    for url in "${raw_urls[@]}"; do
        if curl -sL -f --max-time 15 -o "$SLOWDNS_BIN" "$url" 2>/dev/null; then
            if [[ -f "$SLOWDNS_BIN" ]] && [[ $(stat -c%s "$SLOWDNS_BIN" 2>/dev/null) -gt 50000 ]]; then
                chmod +x "$SLOWDNS_BIN"
                ok "Downloaded successfully."
                return 0
            fi
        fi
        rm -f "$SLOWDNS_BIN"
    done
    warn "Phase 1 failed."

    info "Phase 2/3: Checking GitHub releases..."
    local repos=("nicedayandy/SlowDNS" "e181400/slowdns")
    for repo in "${repos[@]}"; do
        local asset_url=$(curl -sL "https://api.github.com/repos/${repo}/releases/latest" 2>/dev/null | jq -r '.assets[].browser_download_url' 2>/dev/null | head -1)
        if [[ -n "$asset_url" ]]; then
            if curl -sL -f --max-time 30 -o "$SLOWDNS_BIN" "$asset_url" 2>/dev/null; then
                if [[ -f "$SLOWDNS_BIN" ]] && [[ $(stat -c%s "$SLOWDNS_BIN" 2>/dev/null) -gt 50000 ]]; then
                    chmod +x "$SLOWDNS_BIN"
                    ok "Downloaded from releases."
                    return 0
                fi
            fi
            rm -f "$SLOWDNS_BIN"
        fi
    done
    warn "Phase 2 failed."

    # Phase 3: manual upload loop (script won't exit)
    err "Automatic download failed."
    echo -e "\n ${Y}[MANUAL UPLOAD REQUIRED]${N}"
    echo -e " ${D}Please upload the 'slowdns' binary to: ${C}${SLOWDNS_BIN}${N}"
    echo -e " ${D}You can use WinSCP, FileZilla, or run this in another terminal:${N}"
    echo -e " ${W}   wget -O ${SLOWDNS_BIN} <YOUR_LINK>${N}"
    echo -e " ${D}   chmod +x ${SLOWDNS_BIN}${N}"
    echo ""

    while true; do
        echo -ne " ${Y}[?]${N} After uploading, press [Enter] to verify... "
        read -s
        echo ""
        if [[ -f "$SLOWDNS_BIN" ]] && [[ $(stat -c%s "$SLOWDNS_BIN" 2>/dev/null) -gt 50000 ]]; then
            chmod +x "$SLOWDNS_BIN"
            ok "Manual binary accepted!"
            return 0
        else
            err "File not found or too small (< 50KB). Please upload and try again."
        fi
    done
}

# ─── Key generation (proper 32-byte base64 keys) ────────────────
generate_keys() {
    info "Generating server keys..."
    cd "$WORKDIR"
    # Use slowdns -g if available; otherwise fallback to manual
    if timeout 10 "$SLOWDNS_BIN" -g 2>/dev/null; then
        if [[ -f "$PUBKEY_FILE" ]] && [[ -f "$PRIVKEY_FILE" ]]; then
            ok "Keys generated by slowdns."
            return 0
        fi
    fi
    warn "Fallback key generation (random base64)..."
    # Generate 32 random bytes, base64 encode, trim trailing =
    openssl rand -base64 32 | tr -d '\n=' > "$PUBKEY_FILE"
    openssl rand -base64 32 | tr -d '\n=' > "$PRIVKEY_FILE"
    chmod 600 "$PUBKEY_FILE" "$PRIVKEY_FILE"
    ok "Keys generated."
}

# ─── Configuration management ────────────────────────────────────
save_config() {
    cat > "$CONF_FILE" << EOF
VERSION=$VERSION
DOMAIN=$DOMAIN
NS_SERVER=$NS_SERVER
LISTEN_PORT=$LISTEN_PORT
MAGIC_PREFIX=$MAGIC_PREFIX
PUBKEY_FILE=$PUBKEY_FILE
PRIVKEY_FILE=$PRIVKEY_FILE
SLOWDNS_BIN=$SLOWDNS_BIN
WORKDIR=$WORKDIR
EOF
    chmod 600 "$CONF_FILE"
}

load_config() {
    [[ -f "$CONF_FILE" ]] && . "$CONF_FILE" && return 0
    return 1
}

# ─── Nameserver setup with DNS validation ───────────────────────
setup_nameserver() {
    local w=52
    box_top $w
    box_mid $w "  ${STAR} NAMESERVER SETUP" "$Y"
    box_bot $w
    echo ""
    info "You must configure DNS records before proceeding:"
    echo "  1. Create an NS record for your domain (e.g., ns1.example.com)."
    echo "  2. Create an A record for that NS subdomain pointing to this VPS IP."
    echo "  3. Wait for propagation (usually 5-10 minutes)."
    echo ""

    echo -ne "${Y}[?]${N} Domain (e.g., example.com): "; read -r DOMAIN
    DOMAIN=$(echo "$DOMAIN" | tr '[:upper:]' '[:lower:]' | xargs)
    [[ -z "$DOMAIN" ]] && err "Domain required." && return 1

    echo -ne "${Y}[?]${N} NS Subdomain (default: ns1.$DOMAIN): "; read -r NS_SERVER
    NS_SERVER=$(echo "${NS_SERVER:-ns1.$DOMAIN}" | tr '[:upper:]' '[:lower:]' | xargs)

    echo -ne "${Y}[?]${N} Listen Port (default: 443, for clients to connect): "; read -r LISTEN_PORT
    LISTEN_PORT=${LISTEN_PORT:-443}

    # Generate a random 8-digit hex magic prefix
    MAGIC_PREFIX=$(printf '%08x' $((RANDOM * RANDOM)))

    echo ""
    info "Verifying DNS records (may take a few seconds)..."
    local ns_record=$(dig +short NS "$DOMAIN" 2>/dev/null | head -1)
    if [[ -n "$ns_record" ]]; then
        ok "NS record for $DOMAIN: $ns_record"
    else
        warn "No NS record found for $DOMAIN. Make sure you added one."
    fi

    local vps_ip=$(curl -s4 --max-time 5 ifconfig.me 2>/dev/null)
    local a_ip=$(dig +short A "$NS_SERVER" 2>/dev/null | head -1)
    if [[ "$a_ip" == "$vps_ip" ]]; then
        ok "A record for $NS_SERVER matches VPS IP ($vps_ip)."
    else
        warn "A record for $NS_SERVER is $a_ip, but VPS IP is $vps_ip. Check DNS."
    fi

    echo ""
    ok "Configuration saved. You can edit later by running this option again."
    save_config
    pause
}

# ─── Systemd service creation ───────────────────────────────────
create_service() {
    cat > "$SERVICE_FILE" << EOF
[Unit]
Description=NextGen SlowDNS Manager v${VERSION}
After=network.target

[Service]
Type=simple
ExecStart=$SLOWDNS_BIN -dns :53 -pubkeyfile $PUBKEY_FILE -listen 127.0.0.1:${LISTEN_PORT} -privkeyfile $PRIVKEY_FILE -magic ${MAGIC_PREFIX}
Restart=always
RestartSec=5
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
    systemctl enable slowdns > /dev/null 2>&1
    ok "Systemd service created."
}

# ─── Service control ─────────────────────────────────────────────
start_service() {
    if ! load_config; then
        err "Configuration not found. Run setup first (option 1 or 2)."
        return 1
    fi
    systemctl start slowdns
    sleep 1
    if systemctl is-active --quiet slowdns; then
        ok "SlowDNS is running."
    else
        err "Failed to start. Check logs with: journalctl -u slowdns -n 20"
        return 1
    fi
}

stop_service() {
    systemctl stop slowdns 2>/dev/null
    ok "Service stopped."
}

restart_service() {
    systemctl restart slowdns
    sleep 1
    if systemctl is-active --quiet slowdns; then
        ok "Service restarted."
    else
        err "Restart failed."
    fi
}

show_status() {
    local w=52
    box_top $w
    box_mid $w "  ${SHD} SERVER STATUS" "$Y"
    box_sep $w
    if systemctl is-active --quiet slowdns 2>/dev/null; then
        box_mid $w "  Status:  ${G}RUNNING${N}" "$W"
    else
        box_mid $w "  Status:  ${R}STOPPED${N}" "$W"
    fi
    if load_config 2>/dev/null; then
        box_sep $w
        box_mid $w "  Domain:  ${C}${DOMAIN:-N/A}${N}" "$W"
        box_mid $w "  NS:      ${C}${NS_SERVER:-N/A}${N}" "$W"
        box_mid $w "  Port:    ${C}${LISTEN_PORT:-N/A}${N}" "$W"
        box_mid $w "  Magic:   ${C}0x${MAGIC_PREFIX:-????????}${N}" "$W"
    fi
    box_sep $w
    local connections=$(ss -tn state established "( dport = :${LISTEN_PORT:-0} or sport = :${LISTEN_PORT:-0} )" 2>/dev/null | tail -n +2 | wc -l)
    box_mid $w "  Active connections: ${G}${connections}${N}" "$W"
    box_bot $w
    echo ""
}

# ─── User management ─────────────────────────────────────────────
init_user_db() {
    mkdir -p "$WORKDIR"
    touch "$USER_DB"
    chmod 600 "$USER_DB"
}

add_user() {
    if ! load_config; then
        err "Please complete setup first (option 1 or 2)."
        return 1
    fi

    echo -ne "${Y}[?]${N} Username: "; read -r username
    username=$(echo "$username" | tr -cd 'a-zA-Z0-9_-')
    [[ -z "$username" ]] && err "Invalid username." && return 1

    if grep -q "^${username}|" "$USER_DB" 2>/dev/null; then
        err "User already exists."
        return 1
    fi

    # Generate a unique magic prefix for the user
    local magic=$(printf '%08x' $((RANDOM * RANDOM * RANDOM)))
    local created=$(date '+%Y-%m-%d %H:%M')
    echo -ne "${Y}[?]${N} Validity days (default: 30): "; read -r days
    days=${days:-30}
    local expires=$(date -d "+${days} days" '+%Y-%m-%d' 2>/dev/null || date -v+${days}d '+%Y-%m-%d' 2>/dev/null)
    echo "$username|$magic|$created|$expires|active" >> "$USER_DB"

    echo ""
    ok "User '$username' added."
    show_user_details "$username"
    pause
}

list_users() {
    local w=60
    box_top $w
    box_mid $w "  ${DOT} REGISTERED USERS" "$Y"
    box_sep $w

    if [[ ! -s "$USER_DB" ]]; then
        box_mid $w "  ${D}No users found.${N}" "$W"
    else
        box_mid $w "  User           Magic         Expiry     Status" "$D"
        box_sep $w
        while IFS='|' read -r u m c e s; do
            local now=$(date '+%Y-%m-%d')
            local status_color="$G" status_text="Active"
            if [[ "$s" == "banned" ]]; then
                status_color="$R"
                status_text="Banned"
            elif [[ "$e" < "$now" ]]; then
                status_color="$R"
                status_text="Expired"
                # Update DB if expired
                sed -i "s/^${u}|.*/${u}|${m}|${c}|${e}|expired/" "$USER_DB"
            fi
            local pad1=$((15 - ${#u})); [[ $pad1 -lt 0 ]] && pad1=0
            local pad2=$((14 - ${#m})); [[ $pad2 -lt 0 ]] && pad2=0
            box_mid $w "  ${C}${u}$(printf '%0.s ' $(seq 1 $pad1))${N} ${W}${m}$(printf '%0.s ' $(seq 1 $pad2))${N} ${D}${e}${N} ${status_color}${status_text}${N}" "$W"
        done < "$USER_DB"
    fi
    box_bot $w
}

show_user_details() {
    local username="$1"
    local line=$(grep "^${username}|" "$USER_DB" 2>/dev/null)
    if [[ -z "$line" ]]; then
        err "User not found."
        return 1
    fi

    IFS='|' read -r user magic created expires status <<< "$line"
    local w=58
    box_top $w
    box_mid $w "  ${STAR} USER: ${C}${user}${N}" "$Y"
    box_sep $w
    box_mid $w "  User:    ${C}${user}${N}" "$W"
    box_mid $w "  Magic:   ${C}0x${magic}${N}" "$W"
    box_mid $w "  Created: ${D}${created}${N}" "$W"
    box_mid $w "  Expires: ${D}${expires}${N}" "$W"
    box_mid $w "  Status:  ${status_color:-$G}${status}${N}" "$W"
    box_bot $w
    echo ""

    # Generate client command
    echo -e "${G}${T_L}$(printf '%0.s'"$H" $(seq 1 $w))${T_R}${N}"
    echo -e "${G}${V}${N} ${Y}${BOLT} CLIENT COMMAND:${N}$(printf '%0.s ' $(seq 1 29))${N} ${G}${V}${N}"
    echo -e "${G}${H_L}$(printf '%0.s'"$H" $(seq 1 $w))${H_R}${N}"
    echo -e "${G}${V}${N} ${D}./slowdns -c -dns ${NS_SERVER} \\${N}"
    echo -e "${G}${V}${N} ${D}  -pubkeyfile pubkey.txt -privkeyfile privkey.txt \\${N}"
    echo -e "${G}${V}${N} ${D}  -listen 127.0.0.1:1080 -magic 0x${magic}${N}$(printf '%0.s ' $(seq 1 $((21-${#magic}))))${N} ${G}${V}${N}"
    echo -e "${G}${B_L}$(printf '%0.s'"$H" $(seq 1 $w))${B_R}${N}"
    echo ""
    warn "Copy the key files (pubkey.txt and privkey.txt) from ${C}${WORKDIR}/${N} to your client."
}

delete_user() {
    list_users
    echo -ne "${Y}[?]${N} Username to delete: "; read -r username
    if grep -q "^${username}|" "$USER_DB"; then
        sed -i "/^${username}|/d" "$USER_DB"
        ok "User deleted."
    else
        err "User not found."
    fi
    pause
}

renew_user() {
    list_users
    echo -ne "${Y}[?]${N} Username to renew: "; read -r username
    if grep -q "^${username}|" "$USER_DB"; then
        echo -ne "${Y}[?]${N} Additional days (default: 30): "; read -r days
        days=${days:-30}
        local line=$(grep "^${username}|" "$USER_DB")
        IFS='|' read -r user magic created old_expires status <<< "$line"
        local new_expires=$(date -d "+${days} days" '+%Y-%m-%d' 2>/dev/null || date -v+${days}d '+%Y-%m-%d' 2>/dev/null)
        sed -i "s/^${username}|.*/${username}|${magic}|${created}|${new_expires}|active/" "$USER_DB"
        ok "User renewed. New expiry: $new_expires"
    else
        err "User not found."
    fi
    pause
}

# ─── System optimization ─────────────────────────────────────────
optimize_system() {
    if ! grep -q "bbr" /etc/sysctl.conf 2>/dev/null; then
        cat >> /etc/sysctl.conf << 'EOF'
# NextGen SlowDNS optimizations
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
net.core.rmem_max = 16777216
net.core.wmem_max = 16777216
net.ipv4.tcp_rmem = 4096 87380 16777216
net.ipv4.tcp_wmem = 4096 65536 16777216
net.ipv4.tcp_fastopen = 3
net.ipv4.tcp_slow_start_after_idle = 0
net.ipv4.tcp_mtu_probing = 1
net.core.somaxconn = 65535
net.ipv4.tcp_tw_reuse = 1
net.ipv4.tcp_fin_timeout = 10
EOF
        sysctl -p > /dev/null 2>&1
        ok "System optimized (BBR enabled)."
    else
        info "BBR already enabled."
    fi
    pause
}

# ─── Live connection monitor ─────────────────────────────────────
monitor_connections() {
    if ! load_config; then
        err "Configuration not found. Start service first."
        return 1
    fi
    local port=${LISTEN_PORT:-0}
    if [[ "$port" == "0" ]]; then
        err "Listen port not set. Run setup."
        return 1
    fi
    local w=58
    echo -e "${C}${T_L}$(printf '%0.s'"$H" $(seq 1 $w))${T_R}${N}"
    echo -e "${C}${V}${N} ${Y}${BOLT} LIVE MONITOR${N} ${D}(Ctrl+C to exit)${N}$(printf '%0.s ' $(seq 1 15))${N} ${C}${V}${N}"
    for i in {1..6}; do echo ""; done
    while true; do
        local connections=$(ss -tn state established "( dport = :$port or sport = :$port )" 2>/dev/null)
        local count=$(echo "$connections" | tail -n +2 | wc -l)
        echo -e "\033[6A"
        echo -e "${C}${H_L}$(printf '%0.s'"$H" $(seq 1 $w))${H_R}${N}"
        echo -e "${C}${V}${N}  TCP Connections: ${G}${count}${N}$(printf '%0.s ' $(seq 1 37))${N} ${C}${V}${N}"
        echo -e "${C}${V}${N} ${D}$(printf '─%.0s' $(seq 1 $((w-2))))${N} ${C}${V}${N}"
        if [[ $count -gt 0 ]]; then
            echo "$connections" | tail -n +2 | while read -r line; do
                local src=$(echo "$line" | awk '{print $5}' | cut -d: -f1)
                local dst=$(echo "$line" | awk '{print $4}' | cut -d: -f1)
                echo -e "${C}${V}${N} ${DOT} ${G}${src}${N} ${D}->${N} ${C}${dst}${N}$(printf '%0.s ' $(seq 1 $((w-20-${#src}-${#dst}))))${N} ${C}${V}${N}"
            done
        else
            echo -e "${C}${V}${N} ${D}No active connections.${N}$(printf '%0.s ' $(seq 1 37))${N} ${C}${V}${N}"
        fi
        local padding=$((4 - count))
        [[ $padding -gt 0 ]] && for ((i=1; i<=padding; i++)); do
            echo -e "${C}${V}${N}$(printf '%0.s ' $(seq 1 $((w-2))))${N} ${C}${V}${N}"
        done
        echo -e "${C}${B_L}$(printf '%0.s'"$H" $(seq 1 $w))${B_R}${N}"
        sleep 2
    done
}

# ─── Full installation routine ───────────────────────────────────
full_install() {
    box_top 52
    box_mid 52 "  ${BOLT} INITIALIZING FULL SETUP" "$Y"
    box_bot 52
    echo ""
    check_port53
    install_deps
    download_slowdns
    generate_keys
    setup_nameserver
    create_service
    optimize_system
    init_user_db
    echo ""
    if start_service; then
        box_top 52
        box_mid 52 "  ${G}${CHK} INSTALLATION COMPLETE!${N}" "$W"
        box_sep 52
        box_mid 52 "  Domain: ${C}${DOMAIN}${N}" "$W"
        box_mid 52 "  NS:     ${C}${NS_SERVER}${N}" "$W"
        box_mid 52 "  Port:   ${C}${LISTEN_PORT}${N}" "$W"
        box_mid 52 "  Magic:  ${C}0x${MAGIC_PREFIX}${N}" "$W"
        box_bot 52
        echo ""
        warn "Use option [7] to create users."
    fi
    pause
}

uninstall() {
    if confirm "Remove NextGen SlowDNS completely?"; then
        systemctl stop slowdns 2>/dev/null
        systemctl disable slowdns 2>/dev/null
        rm -f "$SERVICE_FILE"
        systemctl daemon-reload
        rm -rf "$WORKDIR"
        ok "Uninstalled."
    fi
    pause
}

# ─── Banner ──────────────────────────────────────────────────────
banner() {
    clear
    echo -e "${G}   ███╗   ██╗███████╗██╗  ██╗████████╗███████╗███╗   ██╗${N}"
    echo -e "${G}   ████╗  ██║██╔════╝╚██╗██╔╝╚══██╔══╝██╔════╝████╗  ██║${N}"
    echo -e "${G}   ██╔██╗ ██║█████╗   ╚███╔╝    ██║   █████╗  ██╔██╗ ██║${N}"
    echo -e "${G}   ██║╚██╗██║██╔══╝   ██╔██╗    ██║   ██╔══╝  ██║╚██╗██║${N}"
    echo -e "${G}   ██║ ╚████║███████╗██╔╝ ██╗   ██║   ███████╗██║ ╚████║${N}"
    echo -e "${G}   ╚═╝  ╚═══╝╚══════╝╚═╝  ╚═╝   ╚═╝   ╚══════╝╚═╝  ╚═══╝${N}"
    echo -e "${Y}               ${BOLT} NextGen SlowDNS Manager v${VERSION}${N}"
    echo ""
}

# ─── Main menu ───────────────────────────────────────────────────
main_menu() {
    banner
    local w=52
    box_top $w
    box_mid $w "  ${STAR} MAIN CONTROL PANEL" "$Y"
    box_sep $w
    echo -e "${G}${V}${N} ${W} 1${N} ${D}│${N} ${G}Full Installation${N}$(printf '%0.s ' $(seq 1 29))${N} ${G}${V}${N}"
    echo -e "${G}${V}${N} ${W} 2${N} ${D}│${N} ${C}Setup / Change Nameserver${N}$(printf '%0.s ' $(seq 1 24))${N} ${G}${V}${N}"
    box_sep $w
    echo -e "${G}${V}${N} ${W} 3${N} ${D}│${N} ${G}Start SlowDNS${N}$(printf '%0.s ' $(seq 1 33))${N} ${G}${V}${N}"
    echo -e "${G}${V}${N} ${W} 4${N} ${D}│${N} ${R}Stop SlowDNS${N}$(printf '%0.s ' $(seq 1 35))${N} ${G}${V}${N}"
    echo -e "${G}${V}${N} ${W} 5${N} ${D}│${N} ${Y}Restart SlowDNS${N}$(printf '%0.s ' $(seq 1 30))${N} ${G}${V}${N}"
    echo -e "${G}${V}${N} ${W} 6${N} ${D}│${N} ${C}Server Status${N}$(printf '%0.s ' $(seq 1 35))${N} ${G}${V}${N}"
    box_sep $w
    echo -e "${G}${V}${N} ${W} 7${N} ${D}│${N} ${G}Add New User${N}$(printf '%0.s ' $(seq 1 36))${N} ${G}${V}${N}"
    echo -e "${G}${V}${N} ${W} 8${N} ${D}│${N} ${R}Delete User${N}$(printf '%0.s ' $(seq 1 37))${N} ${G}${V}${N}"
    echo -e "${G}${V}${N} ${W} 9${N} ${D}│${N} ${C}List All Users${N}$(printf '%0.s ' $(seq 1 34))${N} ${G}${V}${N}"
    echo -e "${G}${V}${N} ${W}10${N} ${D}│${N} ${Y}Show User Details${N}$(printf '%0.s ' $(seq 1 31))${N} ${G}${V}${N}"
    echo -e "${G}${V}${N} ${W}11${N} ${D}│${N} ${G}Renew User Expiry${N}$(printf '%0.s ' $(seq 1 31))${N} ${G}${V}${N}"
    box_sep $w
    echo -e "${G}${V}${N} ${W}12${N} ${D}│${N} ${BOLT}${Y}Optimize System Speed${N}$(printf '%0.s ' $(seq 1 24))${N} ${G}${V}${N}"
    echo -e "${G}${V}${N} ${W}13${N} ${D}│${N} ${BOLT}${C}Live Connection Monitor${N}$(printf '%0.s ' $(seq 1 22))${N} ${G}${V}${N}"
    box_sep $w
    echo -e "${G}${V}${N} ${W} 0${N} ${D}│${N} ${R}Uninstall NextGen SlowDNS${N}$(printf '%0.s ' $(seq 1 23))${N} ${G}${V}${N}"
    echo -e "${G}${V}${N} ${W} X${N} ${D}│${N} ${D}Exit${N}$(printf '%0.s ' $(seq 1 42))${N} ${G}${V}${N}"
    box_bot $w
    echo ""
    echo -ne "${Y}[?]${N} Select option ${D}[X]${N}: "; read -r choice
    case "$choice" in
        1) full_install ;;
        2) setup_nameserver ;;
        3) start_service; pause ;;
        4) stop_service; pause ;;
        5) restart_service; pause ;;
        6) show_status; pause ;;
        7) add_user ;;
        8) delete_user ;;
        9) list_users; pause ;;
        10) echo -ne "${Y}[?]${N} Username: "; read -r u; show_user_details "$u"; pause ;;
        11) renew_user ;;
        12) optimize_system ;;
        13) monitor_connections ;;
        0) uninstall ;;
        x|X|q|Q) echo -e "\n${G}Goodbye!${N}\n"; exit 0 ;;
        *) warn "Invalid option." ;;
    esac
    main_menu
}

# ─── Execution starts here ───────────────────────────────────────
check_root
check_os
init_user_db
main_menu
