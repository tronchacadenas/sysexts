#!/bin/bash
# nautilus-python/install.sh
# Deploys the nautilus-python sysext (locally or via sysexts-manager).
# Safe to re-run: all steps are idempotent.
set -euo pipefail

NAME="nautilus-python"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SYSEXT_URL="${SYSEXT_URL:-https://github.com/tronchacadenas/sysexts/releases/download}"
EXTENSIONS_D="/var/lib/extensions.d"
TARGET_USER="${SUDO_USER:-$(logname 2>/dev/null || echo "${USER}")}"

EXTENSION_DIR="/usr/lib64/nautilus/extensions-4"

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
# Step 2: Verify merge
# ---------------------------------------------------------------------------
section "Verifying extension merge"

if ! systemd-sysext status 2>/dev/null | grep -q "$NAME"; then
    echo "❌ ${NAME} extension did not merge — check 'systemd-sysext status'"
    exit 1
fi
info "Extension merged successfully"

if [[ ! -e "${EXTENSION_DIR}/libnautilus-python.so" ]]; then
    echo "⚠️  Extension merged but ${EXTENSION_DIR}/libnautilus-python.so was not found."
    echo "    Double-check the package still installs there on this Fedora release."
fi

# ---------------------------------------------------------------------------
# Step 3: Restore SELinux contexts
# ---------------------------------------------------------------------------
section "Restoring SELinux labels on the extension directory"

restorecon -Rv "${EXTENSION_DIR}" 2>/dev/null || true
info "SELinux contexts restored on ${EXTENSION_DIR}"

# ---------------------------------------------------------------------------
# Step 4: Restart Nautilus so it picks up the extension
# ---------------------------------------------------------------------------
section "Restarting Nautilus for ${TARGET_USER}"

TARGET_UID="$(id -u "$TARGET_USER" 2>/dev/null || true)"
if [[ -n "$TARGET_UID" ]] && runuser -u "$TARGET_USER" -- pgrep -x nautilus &>/dev/null; then
    XDG_RUNTIME_DIR="/run/user/${TARGET_UID}" runuser -u "$TARGET_USER" -- nautilus -q || true
    info "Nautilus quit — the extension loads on next launch"
else
    skip "Nautilus not currently running for ${TARGET_USER}"
fi

# ---------------------------------------------------------------------------
# Done
# ---------------------------------------------------------------------------
echo
echo "🎉 ${NAME} sysext installed successfully."
echo "   Open Nautilus as your regular user — the extension is active on next launch."
echo "   If a specific Python extension script doesn't show up, confirm it's dropped in"
echo "   ~/.local/share/nautilus-python/extensions/ (or /usr/share/nautilus-python/extensions/"
echo "   if it ships as its own package/sysext) — ${NAME} only provides the loader."
echo
echo "   (Invoking user resolved as: ${TARGET_USER})"
