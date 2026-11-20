#!/bin/bash
# fingerprint/install.sh
# Deploys the Synaptics Tudor fingerprint sysext (locally or via sysexts-manager) and restarts fprintd.
# Safe to re-run: all steps are idempotent.
set -euo pipefail

NAME="fingerprint"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SYSEXT_URL="${SYSEXT_URL:-https://github.com/tronchacadenas/sysexts/releases/download}"
EXTENSIONS_D="/var/lib/extensions.d"
TARGET_USER="${SUDO_USER:-$(logname 2>/dev/null || echo "${USER}")}"

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
info()    { echo "  ✅ $*"; }
skip()    { echo "  ⏭️  $* — skipping (already in place)"; }
section() { echo; echo "▶ $*"; }

require_root() {
    if [[ "$EUID" -ne 0 ]]; then
        echo "❌ This script must be run with sudo: sudo bash ${NAME}/install.sh"
        exit 1
    fi
}

get_host_version_id() {
    # shellcheck disable=SC1091
    (source /etc/os-release && printf '%s' "${VERSION_ID}")
}

prune_superseded_local_images() {
    local keep_basename="$1"
    local version_id="$2"
    while IFS= read -r -d '' candidate; do
        if [[ "$(basename "$candidate")" != "$keep_basename" ]]; then
            rm -f "$candidate"
            info "Pruned superseded image: $(basename "$candidate")"
        fi
    done < <(find "$EXTENSIONS_D" -maxdepth 1 -name "${NAME}-*-${version_id}-*.raw" -print0 2>/dev/null)
}

# ---------------------------------------------------------------------------
# Pre-flight
# ---------------------------------------------------------------------------
require_root

HOST_VERSION_ID="$(get_host_version_id)"
RAW_IMAGE="$(find "$SCRIPT_DIR" -maxdepth 1 -name "${NAME}-*-${HOST_VERSION_ID}-*.raw" 2>/dev/null | sort -V | tail -1 || true)"

echo "🚀 Installing ${NAME} sysext (Fedora ${HOST_VERSION_ID})"

# Check for target hardware
if command -v lsusb >/dev/null 2>&1; then
    if lsusb -d 06cb:00ff >/dev/null 2>&1; then
        info "Found target device: Synaptics Tudor (06cb:00ff)"
    else
        echo "  ℹ️  Target USB device 06cb:00ff not detected right now (proceeding anyway)"
    fi
fi

# ---------------------------------------------------------------------------
# Step 1: Deploy and activate the .raw image
# ---------------------------------------------------------------------------
section "Deploying sysext image"

mkdir -p "$EXTENSIONS_D"

if [[ -n "$RAW_IMAGE" ]]; then
    RAW_BASENAME="$(basename "$RAW_IMAGE")"
    cp -f "$RAW_IMAGE" "$EXTENSIONS_D/"
    info "Copied ${RAW_BASENAME} → ${EXTENSIONS_D}/"
    prune_superseded_local_images "$RAW_BASENAME" "$HOST_VERSION_ID"
fi

if command -v sysexts-manager >/dev/null 2>&1; then
    if [[ -L "/var/lib/extensions/${NAME}.raw" || -e "/var/lib/extensions/${NAME}.raw" ]]; then
        rm -f "/var/lib/extensions/${NAME}.raw"
        info "Removed legacy static symlink /var/lib/extensions/${NAME}.raw"
    fi

    if [[ ! -f "/etc/sysexts-manager/${NAME}.conf" ]]; then
        sysexts-manager add "${NAME}" "${SYSEXT_URL}"
        info "Registered ${NAME} with sysexts-manager (${SYSEXT_URL})"
    else
        skip "sysexts-manager config /etc/sysexts-manager/${NAME}.conf"
    fi

    if ! find "$EXTENSIONS_D" -maxdepth 1 -name "${NAME}-*-${HOST_VERSION_ID}-*.raw" | grep -q .; then
        echo "  ⬇️  No local ${NAME} image for Fedora ${HOST_VERSION_ID}; fetching via sysexts-manager..."
        sysexts-manager update
    fi

    sysexts-manager enable "${NAME}"
    sysexts-manager refresh
    info "sysexts-manager enabled and refreshed ${NAME}"
else
    if [[ -z "$RAW_IMAGE" ]]; then
        echo "❌ No ${NAME}-*-${HOST_VERSION_ID}-*.raw found in $SCRIPT_DIR and sysexts-manager is not installed."
        echo "   Build it first from the repo root:"
        echo "     ./manage.sh build ${NAME} ${HOST_VERSION_ID}"
        exit 1
    fi

    mkdir -p /var/lib/extensions
    DEST="${EXTENSIONS_D}/$(basename "$RAW_IMAGE")"
    LINK="/var/lib/extensions/${NAME}.raw"
    ln -sf "$DEST" "$LINK"
    info "Symlink: $LINK → $DEST"

    systemd-sysext refresh
    info "systemd-sysext refreshed"
fi

# ---------------------------------------------------------------------------
# Step 2: Verify extension merge
# ---------------------------------------------------------------------------
section "Verifying extension merge"

if ! systemd-sysext status 2>/dev/null | grep -q "$NAME"; then
    echo "❌ ${NAME} extension did not merge — check 'systemd-sysext status'"
    exit 1
fi
info "Extension merged successfully"

# ---------------------------------------------------------------------------
# Step 3: Reload services and activate fingerprint daemon
# ---------------------------------------------------------------------------
section "Reloading services and activating fingerprint daemon"

systemctl daemon-reload
info "systemd daemon-reload done"

systemd-hwdb update 2>/dev/null || true
udevadm control --reload-rules 2>/dev/null || true
udevadm trigger --subsystem-match=usb 2>/dev/null || true
info "udev rules and hwdb reloaded"

systemctl reload dbus-broker.service 2>/dev/null || systemctl reload dbus 2>/dev/null || true
systemctl try-restart polkit.service 2>/dev/null || systemctl restart polkit.service 2>/dev/null || true
info "D-Bus and polkit reloaded"

systemctl restart fprintd.service
info "Restarted fprintd.service"

# ---------------------------------------------------------------------------
# Step 4: Next Steps & Testing
# ---------------------------------------------------------------------------
section "Deployment complete!"
echo
echo "To test the driver standalone:"
echo "  1. Check device detection:  fprintd-list \"$TARGET_USER\""
echo "  2. Enroll a fingerprint:    fprintd-enroll \"$TARGET_USER\""
echo "  3. Verify enrollment:       fprintd-verify \"$TARGET_USER\""
echo "If enrollment succeeds and you want to enable PAM auth:"
echo "  sudo authselect enable-feature with-fingerprint"
echo "  sudo authselect apply-changes"
echo "  (Password fallback remains active by default in authselect)"
echo
