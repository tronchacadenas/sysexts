#!/bin/bash
# snapper/uninstall.sh
# Uninstalls the snapper sysext from the host.
# Safe to re-run: all steps are idempotent.
#
# Usage:
#   sudo bash snapper/uninstall.sh [--purge]
#
# Options:
#   --purge    Also remove /etc/snapper configuration files and /etc/sysconfig/snapper.
#              Existing snapshots on disk are NEVER deleted by this script.
set -euo pipefail

NAME="snapper"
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
[[ "$PURGE" == true ]] && echo "   Purge mode: Snapper host configs in /etc/snapper will be removed"

# ---------------------------------------------------------------------------
# Step 1: Stop and disable systemd timers & units
# ---------------------------------------------------------------------------
section "Stopping timers and removing any legacy /etc systemd units"

for unit in snapper-timeline.timer snapper-cleanup.timer snapper-timeline.service snapper-cleanup.service; do
    if systemctl is-active --quiet "$unit" 2>/dev/null; then
        systemctl stop "$unit" 2>/dev/null || true
        info "Stopped $unit"
    fi
    if [[ -e "/etc/systemd/system/$unit" ]]; then
        systemctl disable "$unit" 2>/dev/null || true
        rm -f "/etc/systemd/system/$unit"
        info "Removed /etc/systemd/system/$unit"
    fi
done

rm -rf /etc/systemd/system/snapper-timeline.timer.d /etc/systemd/system/snapper-cleanup.timer.d

if systemctl is-active --quiet snapperd.service 2>/dev/null; then
    systemctl stop snapperd.service 2>/dev/null || true
    info "Stopped snapperd.service"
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

systemctl reload dbus-broker.service 2>/dev/null || systemctl reload dbus 2>/dev/null || true
info "D-Bus reloaded"

# ---------------------------------------------------------------------------
# Step 4: Configuration handling
# ---------------------------------------------------------------------------
section "Host configuration status"

if [[ "$PURGE" == true ]]; then
    if [[ -d /etc/snapper ]]; then
        rm -rf /etc/snapper
        info "Removed /etc/snapper"
    fi
    if [[ -f /etc/sysconfig/snapper ]]; then
        rm -f /etc/sysconfig/snapper
        info "Removed /etc/sysconfig/snapper"
    fi
else
    echo "  ℹ️  Preserved /etc/snapper and /etc/sysconfig/snapper (use --purge to delete)"
    echo "  ℹ️  Existing snapshots on subvolumes (.snapshots) were untouched."
fi

# ---------------------------------------------------------------------------
# Step 5: Verification
# ---------------------------------------------------------------------------
section "Verifying extension unmerge"

if systemd-sysext status 2>/dev/null | grep -q "$NAME"; then
    warn "${NAME} extension still reported in 'systemd-sysext status'"
else
    info "Extension unmerged successfully"
fi

echo
echo "🎉 ${NAME} sysext uninstalled successfully."
