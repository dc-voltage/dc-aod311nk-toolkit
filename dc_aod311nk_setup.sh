#!/bin/sh
# ==============================================================================
#  ____   ____  __     __    _ _                     _   _      _                      _
# |  _ \ / ___| \ \   / /__ | | |_ __ _  __ _  ___  | \ | | ___| |_ _      _____  _ __| | __
# | | | | |      \ \ / / _ \| | __/ _` |/ _` |/ _ \ |  \| |/ _ \ __\ \ /\ / / _ \| '__| |/ /
# | |_| | |___    \ V / (_) | | || (_| | (_| |  __/ | |\  |  __/ |_ \ V  V / (_) | |  |   <
# |____/ \____|    \_/ \___/|_|\__\__,_|\__, |\___| |_| \_|\___|\__| \_/\_/ \___/|_|  |_|\_\
#                                       |___/
#  DC Voltage Network - Nokia AOD311NK (SDXLEMUR) Toolkit
#  Version: 1.0.0 | Brand: DC Voltage Network (github.com/dc-voltage)
#  Notice : For authorized research, educational, and personal hardware use only.
# ==============================================================================

set -u

SCRIPT_NAME="dc_aod311nk_setup.sh"
VERSION="1.0.0"

# Default options (override via CLI flags)
MODE="apply"
SET_FWAG=1
UNHIDE_WEBUI=1
KEEP_VOICE_HIDDEN=1
SET_CPU_PERF=1
SWITCH_PSIM=1
APN_NAME="jionet"
SUPERADMIN_PASS=""
SSH_PUBKEY_FILE=""

info() { printf '[INFO] %s\n' "$*"; }
ok()   { printf '[OK]   %s\n' "$*"; }
warn() { printf '[WARN] %s\n' "$*"; }
err()  { printf '[ERROR] %s\n' "$*" >&2; }

usage() {
  cat << EOF
Usage: sh $SCRIPT_NAME [OPTIONS]

Options:
  --check                  Read-only diagnostics (no files modified)
  --no-opid                Skip switching OperatorID to FWAG
  --no-unhide              Skip unhiding FWAG WebUI capabilities
  --apn <name>             Set QCMAP & Cellular APN (default: jionet)
  --superadmin-pass <pw>   Set WebUI superadmin password (computed as SHA-256)
  --ssh-pubkey <path>      Install SSH public key to /configs/cert/authorized_key.root
  -h, --help               Show this help message
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --check) MODE="check" ;;
    --no-opid) SET_FWAG=0 ;;
    --no-unhide) UNHIDE_WEBUI=0 ;;
    --apn) shift; APN_NAME="${1:-jionet}" ;;
    --superadmin-pass) shift; SUPERADMIN_PASS="${1:-}" ;;
    --ssh-pubkey) shift; SSH_PUBKEY_FILE="${1:-}" ;;
    -h|--help) usage; exit 0 ;;
    *) err "Unknown option: $1"; usage; exit 1 ;;
  esac
  shift
done

# ------------------------------------------------------------------------------
# 0. Pre-flight Checks (Must run as root on Nokia AOD311NK / SDXLEMUR)
# ------------------------------------------------------------------------------
if [ "$(id -u)" -ne 0 ]; then
  err "Must run as root on the Nokia AOD311NK ODU."
  exit 1
fi

if [ ! -d /configs ] || ! command -v cfgcli >/dev/null 2>&1; then
  err "Nokia AOD311NK environment (/configs, cfgcli) not detected."
  exit 1
fi

info "DC Voltage Network - AOD311NK Setup v$VERSION (mode=$MODE)"
info "Kernel: $(uname -r) | Arch: $(uname -m)"

BR_IP=$(ip -4 addr show bridge0 2>/dev/null | awk '/inet /{sub(/\/.*/,"",$2); print $2; exit}')
[ -z "$BR_IP" ] && BR_IP="192.168.1.1"
info "Detected bridge0 IP: $BR_IP"

if [ "$MODE" = "check" ]; then
  info "Running read-only diagnostics..."
  command -v ri_host >/dev/null 2>&1 && info "OperatorID: $(ri_host get OperatorID 2>/dev/null | awk -F: '{gsub(/[[:space:]]/,"",$2); print $2}')"
  info "SSH :22 listener: $(netstat -ltn 2>/dev/null | grep ':22 ' || echo 'none')"
  info "SSH :2227 listener: $(netstat -ltn 2>/dev/null | grep ':2227 ' || echo 'none')"
  info "CPU governor: $(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null || echo 'unknown')"
  info "QCMAP AutoConnect: $(grep -o '<AutoConnect>[01]</AutoConnect>' /etc/data/mobileap_cfg.xml 2>/dev/null || echo 'unknown')"
  exit 0
fi

# ------------------------------------------------------------------------------
# 1. OperatorID -> FWAG (Safe RI Update via ri_host with CRC-32 Verification)
# ------------------------------------------------------------------------------
if [ "$SET_FWAG" -eq 1 ] && command -v ri_host >/dev/null 2>&1; then
  CUR_OPID=$(ri_host get OperatorID 2>/dev/null | awk -F: '{gsub(/[[:space:]]/,"",$2); print $2}')
  if [ "$CUR_OPID" != "FWAG" ]; then
    info "Switching OperatorID ($CUR_OPID -> FWAG) via ri_host..."
    ri_host set OperatorID FWAG || { err "ri_host set OperatorID FWAG failed"; exit 1; }
    ri_host checkintegrity || { err "ri_host CRC-32 integrity check failed!"; exit 1; }
    ok "OperatorID set to FWAG (CRC-32 verified). A factory reset/reboot may be needed for default 192.168.1.1."
  else
    ok "OperatorID already FWAG."
  fi
fi

# ------------------------------------------------------------------------------
# 2. Remove Carrier WebUI Branding (Fallback to Built-in Nokia Theme)
# ------------------------------------------------------------------------------
mkdir -p /configs/airtel_branding_bak
for brand_file in /configs/colors.css /configs/logo_login.svg /configs/logo_side.svg; do
  if [ -f "$brand_file" ]; then
    mv -f "$brand_file" /configs/airtel_branding_bak/ 2>/dev/null && \
      ok "Moved $brand_file -> /configs/airtel_branding_bak/"
  fi
done

# ------------------------------------------------------------------------------
# 3. Install SSH Public Key (Optional)
# ------------------------------------------------------------------------------
mkdir -p /configs/cert /home/root/.ssh
if [ -n "$SSH_PUBKEY_FILE" ] && [ -f "$SSH_PUBKEY_FILE" ]; then
  cp -f "$SSH_PUBKEY_FILE" /configs/cert/authorized_key.root
  chmod 640 /configs/cert/authorized_key.root
  ok "Installed SSH public key to /configs/cert/authorized_key.root"
fi

# ------------------------------------------------------------------------------
# 4. Superadmin WebAccount Enable & Password Hash
# ------------------------------------------------------------------------------
SUPERADMIN_HASH=""
if [ -n "$SUPERADMIN_PASS" ]; then
  if command -v sha256sum >/dev/null 2>&1; then
    SUPERADMIN_HASH=$(printf '%s' "$SUPERADMIN_PASS" | sha256sum | awk '{print $1}')
  else
    warn "sha256sum not found; skipping password hash computation."
  fi
fi

rm -f /tmp/login_err
cfgcli -s InternetGatewayDevice.X_Authentication.WebAccount.Enable true >/dev/null 2>&1 && \
  ok "WebAccount (superadmin) enabled" || warn "Failed to enable WebAccount"

if [ -n "$SUPERADMIN_HASH" ]; then
  cfgcli -s InternetGatewayDevice.X_Authentication.WebAccount.Salt "" >/dev/null 2>&1
  cfgcli -s InternetGatewayDevice.X_Authentication.WebAccount.Password "$SUPERADMIN_HASH" >/dev/null 2>&1 && \
    ok "superadmin password hash updated"
fi

# ------------------------------------------------------------------------------
# 5. Unhide FWAG WebUI Capabilities (Keep Voice Hidden for ODU Hardware)
# ------------------------------------------------------------------------------
RBAC_SRC="/rom/etc/configs/rbac/AdminUser/FWAG/Adminuser.json"
[ ! -f "$RBAC_SRC" ] && RBAC_SRC="/etc/configs/rbac/AdminUser/FWAG/Adminuser.json"
RBAC_DST="/configs/fwag_admin_unhide.json"

if [ "$UNHIDE_WEBUI" -eq 1 ] && [ -f "$RBAC_SRC" ]; then
  cp -f "$RBAC_SRC" "${RBAC_DST}.tmp"
  # Flip -1 and 0 capability values to 1
  sed -i 's/: -1/: 1/g; s/: 0/: 1/g' "${RBAC_DST}.tmp"
  if [ "$KEEP_VOICE_HIDDEN" -eq 1 ]; then
    # Restore voiceInformation to -1 so Overview does not show "Voice: Not connected"
    sed -i 's/"voiceInformation": 1/"voiceInformation": -1/g' "${RBAC_DST}.tmp"
  fi
  mv -f "${RBAC_DST}.tmp" "$RBAC_DST"
  chmod 644 "$RBAC_DST"
  mount | grep -q "/etc/configs/rbac/AdminUser/FWAG/Adminuser.json" || \
    mount --bind "$RBAC_DST" /etc/configs/rbac/AdminUser/FWAG/Adminuser.json 2>/dev/null
  ok "FWAG WebUI capabilities unhidden ($RBAC_DST)"
fi

# ------------------------------------------------------------------------------
# 6. Patch QCMAP Persistent Configuration (AutoConnect + WWAN + APN)
# ------------------------------------------------------------------------------
QCMAP_CFG="/etc/data/mobileap_cfg.xml"
if [ -f "$QCMAP_CFG" ]; then
  [ ! -f /systemrw/mobileap_cfg.xml.bak_dc ] && cp -f "$QCMAP_CFG" /systemrw/mobileap_cfg.xml.bak_dc
  cp -f "$QCMAP_CFG" /tmp/qcmap_edit.xml
  sed -i 's/<AutoConnect>0<\/AutoConnect>/<AutoConnect>1<\/AutoConnect>/g' /tmp/qcmap_edit.xml
  sed -i 's/<FirstPreferredBackhaul>.*<\/FirstPreferredBackhaul>/<FirstPreferredBackhaul>wwan<\/FirstPreferredBackhaul>/g' /tmp/qcmap_edit.xml
  sed -i "s/<APN_Name>.*<\/APN_Name>/<APN_Name>${APN_NAME}<\/APN_Name>/g" /tmp/qcmap_edit.xml
  cat /tmp/qcmap_edit.xml > "$QCMAP_CFG"
  rm -f /tmp/qcmap_edit.xml
  ok "Patched $QCMAP_CFG (AutoConnect=1, Backhaul=wwan, APN=$APN_NAME)"
fi

# ------------------------------------------------------------------------------
# 7. Auxiliary SSHD (:2227) Security Check (Bind to LAN IP instead of 0.0.0.0)
# ------------------------------------------------------------------------------
if [ -f /run/offload/sshd-2227.conf ] && grep -q '^ListenAddress 0\.0\.0\.0' /run/offload/sshd-2227.conf; then
  warn "Auxiliary SSHD (:2227) is bound to 0.0.0.0; ensure WAN firewall drops external :2227"
fi

# ------------------------------------------------------------------------------
# 8. Install Persistent Boot Daemon (/configs/perm_ssh.sh) & Hook into aic_conf.json
# ------------------------------------------------------------------------------
cat << EOF > /configs/perm_ssh.sh
#!/bin/sh
# DC Voltage Network - Persistent SSH, superadmin, WebUI, pSIM & CPU Daemon
PIDFILE="/tmp/perm_ssh.pid"

if [ "\$1" != "--daemon" ]; then
  if [ -f "\$PIDFILE" ]; then
    CURR_PID=\$(cat "\$PIDFILE" 2>/dev/null)
    if [ -n "\$CURR_PID" ] && kill -0 "\$CURR_PID" 2>/dev/null; then
      exit 0
    fi
  fi
  setsid /bin/sh /configs/perm_ssh.sh --daemon >/tmp/perm_ssh.log 2>&1 < /dev/null &
  exit 0
fi

echo \$\$ > "\$PIDFILE"
trap '[ "\$(cat "\$PIDFILE" 2>/dev/null)" = "\$\$" ] && rm -f "\$PIDFILE"' INT TERM

if [ -f /configs/fwag_admin_unhide.json ] && ! mount | grep -q "/etc/configs/rbac/AdminUser/FWAG/Adminuser.json"; then
  mount --bind /configs/fwag_admin_unhide.json /etc/configs/rbac/AdminUser/FWAG/Adminuser.json 2>/dev/null
fi

if [ "$SET_CPU_PERF" -eq 1 ]; then
  for g in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do
    [ -w "\$g" ] && echo performance > "\$g" 2>/dev/null
  done
fi

if [ "$SWITCH_PSIM" -eq 1 ]; then
  (sleep 5; exec 3<>/dev/smd11 2>/dev/null && printf "AT+QUIMSLOT=1\r" >&3 && sleep 1 && printf "AT+CFUN=1\r" >&3 && exec 3>&-) &
fi

ensure_perm_ssh() {
  mkdir -p /home/root/.ssh /var/run/sshd
  if [ -f /configs/cert/authorized_key.root ]; then
    cmp -s /configs/cert/authorized_key.root /home/root/.ssh/authorized_keys 2>/dev/null || \
      cp -f /configs/cert/authorized_key.root /home/root/.ssh/authorized_keys
  fi
  chmod 700 /home/root/.ssh 2>/dev/null
  chmod 600 /home/root/.ssh/authorized_keys 2>/dev/null

  if [ -f /etc/ssh/sshd_config_ext ]; then
    sed -i 's/^PermitRootLogin.*/PermitRootLogin yes/' /etc/ssh/sshd_config_ext 2>/dev/null
    sed -i 's/^AllowUsers.*/AllowUsers AOD311NK root/' /etc/ssh/sshd_config_ext 2>/dev/null
    grep -q '^PasswordAuthentication yes' /etc/ssh/sshd_config_ext 2>/dev/null || echo 'PasswordAuthentication yes' >> /etc/ssh/sshd_config_ext
    grep -q '^PermitRootLogin yes' /etc/ssh/sshd_config_ext 2>/dev/null || echo 'PermitRootLogin yes' >> /etc/ssh/sshd_config_ext
  fi

  local br_ip
  br_ip=\$(ip -4 addr show bridge0 2>/dev/null | awk '/inet /{sub(/\/.*/,"",\$2); print \$2; exit}')
  if [ -n "\$br_ip" ]; then
    if ! netstat -ltn 2>/dev/null | grep -q "\${br_ip}:22 "; then
      killall sshd 2>/dev/null
      /usr/sbin/sshd -p 22 -f /etc/ssh/sshd_config_ext 2>/dev/null
    fi
  fi

  iptables -C INPUT -p tcp --dport 22 -j ACCEPT 2>/dev/null || iptables -I INPUT 1 -p tcp --dport 22 -j ACCEPT 2>/dev/null
  ip6tables -C INPUT -p tcp --dport 22 -j ACCEPT 2>/dev/null || ip6tables -I INPUT 1 -p tcp --dport 22 -j ACCEPT 2>/dev/null
}

ensure_modem_cfun() {
  [ "$SWITCH_PSIM" -eq 1 ] || return 0
  if ! ip addr show 2>/dev/null | grep -A2 "rmnet_data" | grep -q "inet"; then
    exec 3<>/dev/smd11 2>/dev/null || return
    cat <&3 > /tmp/cfun_chk 2>/dev/null &
    local p=\$!
    printf "AT+CFUN?\r" >&3
    sleep 0.5
    kill -9 \$p 2>/dev/null
    exec 3>&-
    if grep -q "+CFUN: 0" /tmp/cfun_chk 2>/dev/null; then
      exec 3<>/dev/smd11 2>/dev/null
      printf "AT+QUIMSLOT=1\r" >&3
      sleep 1
      printf "AT+CFUN=1\r" >&3
      exec 3>&-
    fi
    rm -f /tmp/cfun_chk
  fi
}

ensure_superadmin() {
  local en
  en=\$(cfgcli -g InternetGatewayDevice.X_Authentication.WebAccount.Enable 2>/dev/null | awk -F= '{gsub(/[[:space:]]/,"",\$2); print \$2}')
  if [ "\$en" = "false" ]; then
    rm -f /tmp/login_err
    cfgcli -s InternetGatewayDevice.X_Authentication.WebAccount.Enable true >/dev/null 2>&1
    if [ -n "$SUPERADMIN_HASH" ]; then
      cfgcli -s InternetGatewayDevice.X_Authentication.WebAccount.Salt '' >/dev/null 2>&1
      cfgcli -s InternetGatewayDevice.X_Authentication.WebAccount.Password '$SUPERADMIN_HASH' >/dev/null 2>&1
    fi
  fi
}

while true; do
  ensure_perm_ssh
  ensure_modem_cfun
  ensure_superadmin
  sleep 10
done
EOF

chmod 755 /configs/perm_ssh.sh
sh -n /configs/perm_ssh.sh || { err "Syntax error in /configs/perm_ssh.sh"; exit 1; }
ok "Generated /configs/perm_ssh.sh (syntax verified)"

# Idempotently hook /configs/perm_ssh.sh into /configs/aic_conf.json
AIC_CFG="/configs/aic_conf.json"
[ ! -f "$AIC_CFG" ] && [ -f /etc/hb/aic_conf.json ] && cp -f /etc/hb/aic_conf.json "$AIC_CFG"
if [ -f "$AIC_CFG" ]; then
  [ ! -f "${AIC_CFG}.bak_dc" ] && cp -f "$AIC_CFG" "${AIC_CFG}.bak_dc"
  if ! grep -q '/bin/sh /configs/perm_ssh.sh' "$AIC_CFG"; then
    sed -i '/"DetectorList": \[/a \          "\/bin\/sh \/configs\/perm_ssh.sh",' "$AIC_CFG"
    sed -i '/"DetectorList":\[/a \          "\/bin\/sh \/configs\/perm_ssh.sh",' "$AIC_CFG"
    ok "Hooked /configs/perm_ssh.sh into $AIC_CFG"
  else
    ok "$AIC_CFG already contains /configs/perm_ssh.sh hook"
  fi
fi

# Save cfgcli changes to flash and start/restart daemon
cfgcli --save-flash-now >/dev/null 2>&1 || true
kill "$(cat /tmp/perm_ssh.pid 2>/dev/null)" 2>/dev/null || true
/bin/sh /configs/perm_ssh.sh
ok "Setup complete! Access WebUI at https://${BR_IP}/ and SSH at root@${BR_IP}"
