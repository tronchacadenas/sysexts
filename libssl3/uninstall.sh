#!/bin/bash
# libssl3/uninstall.sh
# Uninstalls the libssl3 sysext from the host.
# Safe to re-run: all steps are idempotent.
#
# Usage:
#   sudo bash libssl3/uninstall.sh
set -euo pipefail

NAME="libssl3"
EXTENSIONS_D="/var/lib/extensions.d"

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
info()    { echo "  ✅ $*"; }
skip()    { echo "  ⏭️  $* — skipping (not present)"; }
warn()    { echo "  ⚠️  $*"; }
section() { echo; echo "▶ $*"; }

require_root() {
    if [[ "$EUID" -ne 0 ]]; then
        echo "❌ This script must be run with sudo: sudo bash ${NAME}/uninstall.sh"
        exit 1
    fi
}

sysexts_manager_runnable() {
    command -v sysexts-manager >/dev/null 2>&1 && sysexts-manager --version >/dev/null 2>&1
}

# ---------------------------------------------------------------------------
# Pre-flight
# ---------------------------------------------------------------------------
require_root

echo "🗑️  Uninstalling ${NAME} sysext from host"

# ---------------------------------------------------------------------------
# Step 1: Remove sysext links, sysexts-manager registration, and images
# ---------------------------------------------------------------------------
section "Removing sysext registration, symlinks, and images"

for link in "/var/lib/extensions/${NAME}.raw" "/etc/extensions/${NAME}.raw"; do
    if [[ -L "$link" || -e "$link" ]]; then
        rm -f "$link"
        info "Removed symlink $link"
    fi
done

if sysexts_manager_runnable; then
    if [[ -f "/etc/sysexts-manager/${NAME}.conf" || -f "/run/sysexts-manager/${NAME}.conf" ]]; then
        sysexts-manager disable "${NAME}" || true
        sysexts-manager remove "${NAME}" || true
        info "Disabled and removed ${NAME} via sysexts-manager"
    fi
else
    for conf in "/etc/sysexts-manager/${NAME}.conf" "/run/sysexts-manager/${NAME}.conf"; do
        if [[ -e "$conf" ]]; then
            rm -f "$conf"
            info "Removed $conf"
        fi
    done
fi

REMOVED=0
while IFS= read -r -d '' img; do
    rm -f "$img"
    info "Removed $img"
    (( REMOVED++ )) || true
done < <(find "$EXTENSIONS_D" -maxdepth 1 -name "${NAME}-*.raw" -print0 2>/dev/null)

[[ "$REMOVED" -eq 0 ]] && skip "No remaining ${NAME}-*.raw found in $EXTENSIONS_D"

# ---------------------------------------------------------------------------
# Step 2: Refresh sysext hierarchy
# ---------------------------------------------------------------------------
section "Refreshing systemd-sysext hierarchy"

if sysexts_manager_runnable; then
    sysexts-manager refresh
else
    systemd-sysext refresh
fi
info "sysext hierarchy refreshed (overlayfs unmerged)"

ldconfig 2>/dev/null || true

# ---------------------------------------------------------------------------
# Step 3: Verification
# ---------------------------------------------------------------------------
section "Verifying extension unmerge"

if systemd-sysext status 2>/dev/null | grep -q "$NAME"; then
    warn "${NAME} extension still reported in 'systemd-sysext status'"
else
    info "Extension unmerged successfully"
fi

echo
echo "🎉 ${NAME} sysext uninstalled successfully."
