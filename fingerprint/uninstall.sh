#!/bin/bash
# fingerprint/uninstall.sh
# Uninstalls the Synaptics Tudor fingerprint sysext from the host.
# Safe to re-run: all steps are idempotent.
#
# Usage:
#   sudo bash fingerprint/uninstall.sh [--purge]
#
# Options:
#   --purge    Also disable the with-fingerprint feature in authselect PAM configuration
#              (if currently enabled). Default behavior preserves PAM config or warns.
set -euo pipefail

NAME="fingerprint"
EXTENSIONS_D="/var/lib/extensions.d"
PURGE=false

if [[ "${1:-}" == "--purge" ]]; then
    PURGE=true
fi

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
info()    { echo "  ✅ $*"; }
skip()    { echo "  ⏭️  $* — skipping (not present)"; }
warn()    { echo "  ⚠️  $*"; }
section() { echo; echo "▶ $*"; }

require_root() {
    if [[ "$EUID" -ne 0 ]]; then
        echo "❌ This script must be run with sudo: sudo bash ${NAME}/uninstall.sh [--purge]"
        exit 1
    fi
}

# ---------------------------------------------------------------------------
# Pre-flight
# ---------------------------------------------------------------------------
require_root

echo "🗑️  Uninstalling ${NAME} sysext from host"
[[ "$PURGE" == true ]] && echo "   Purge mode: PAM fingerprint auth will be disabled if active"

# ---------------------------------------------------------------------------
# Step 1: Services and PAM
# ---------------------------------------------------------------------------
section "Stopping services"

if systemctl is-active --quiet fprintd.service 2>/dev/null; then
    systemctl stop fprintd.service 2>/dev/null || true
    info "Stopped fprintd.service"
else
    skip "fprintd.service not running"
fi

if command -v authselect >/dev/null 2>&1; then
    if authselect current 2>/dev/null | grep -q "with-fingerprint"; then
        if [[ "$PURGE" == true ]]; then
            section "Disabling PAM fingerprint auth (authselect)"
            authselect disable-feature with-fingerprint
            authselect apply-changes
            info "Disabled with-fingerprint in authselect"
        else
            warn "PAM has 'with-fingerprint' enabled."
            warn "Run with --purge or manually disable it if you do not have another fingerprint reader:"
            warn "  sudo authselect disable-feature with-fingerprint && sudo authselect apply-changes"
        fi
    fi
fi

# ---------------------------------------------------------------------------
# Step 2: Remove sysext links, sysexts-manager registration, and images
# ---------------------------------------------------------------------------
section "Removing sysext registration, symlinks, and images"

for link in "/var/lib/extensions/${NAME}.raw" "/etc/extensions/${NAME}.raw"; do
    if [[ -L "$link" || -e "$link" ]]; then
        rm -f "$link"
        info "Removed symlink $link"
    fi
done

if command -v sysexts-manager >/dev/null 2>&1; then
    if [[ -f "/etc/sysexts-manager/${NAME}.conf" || -f "/run/sysexts-manager/${NAME}.conf" ]]; then
        sysexts-manager disable "${NAME}" || true
        sysexts-manager remove "${NAME}" || true
        info "Disabled and removed ${NAME} via sysexts-manager"
    fi
fi

REMOVED=0
while IFS= read -r -d '' img; do
    rm -f "$img"
    info "Removed $img"
    (( REMOVED++ )) || true
done < <(find "$EXTENSIONS_D" -maxdepth 1 -name "${NAME}-*.raw" -print0 2>/dev/null)

[[ "$REMOVED" -eq 0 ]] && skip "No remaining ${NAME}-*.raw found in $EXTENSIONS_D"

# ---------------------------------------------------------------------------
# Step 3: Refresh sysext hierarchy
# ---------------------------------------------------------------------------
section "Refreshing systemd-sysext hierarchy"

if command -v sysexts-manager >/dev/null 2>&1; then
    sysexts-manager refresh
else
    systemd-sysext refresh
fi
info "sysext hierarchy refreshed (overlayfs unmerged)"

systemctl daemon-reload
info "systemd daemon-reload done"

systemd-hwdb update 2>/dev/null || true
udevadm control --reload-rules 2>/dev/null || true
udevadm trigger --subsystem-match=usb 2>/dev/null || true
systemctl reload dbus-broker.service 2>/dev/null || systemctl reload dbus 2>/dev/null || true
systemctl try-restart polkit.service 2>/dev/null || systemctl restart polkit.service 2>/dev/null || true
info "udev, D-Bus, and polkit reloaded"

if [[ -x /usr/libexec/fprintd || -x /usr/lib/fprintd ]]; then
    systemctl restart fprintd.service 2>/dev/null || true
    info "Restarted base system fprintd.service"
fi

# ---------------------------------------------------------------------------
# Step 4: Verification
# ---------------------------------------------------------------------------
section "Verifying extension unmerge"

if systemd-sysext status 2>/dev/null | grep -q "$NAME"; then
    warn "${NAME} extension still reported in 'systemd-sysext status'"
else
    info "Extension unmerged successfully"
fi

echo
echo "🎉 ${NAME} sysext uninstalled successfully."
