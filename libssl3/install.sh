#!/bin/bash
# libssl3/install.sh
# Deploys the libssl3 sysext (locally or via sysexts-manager).
# Safe to re-run: all steps are idempotent.
set -euo pipefail

NAME="libssl3"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SYSEXT_URL="${SYSEXT_URL:-https://github.com/tronchacadenas/sysexts/releases/download}"
EXTENSIONS_D="/var/lib/extensions.d"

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

sysexts_manager_runnable() {
    command -v sysexts-manager >/dev/null 2>&1 && sysexts-manager --version >/dev/null 2>&1
}

# ---------------------------------------------------------------------------
# Pre-flight
# ---------------------------------------------------------------------------
require_root

HOST_VERSION_ID="$(get_host_version_id)"
if [[ "$HOST_VERSION_ID" != "45" ]]; then
    echo "⚠️  ${NAME} is intended for Fedora 45 (host reports VERSION_ID=${HOST_VERSION_ID})."
fi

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

DEPLOYED_IMAGE="$(find "$EXTENSIONS_D" -maxdepth 1 -name "${NAME}-*-${HOST_VERSION_ID}-*.raw" 2>/dev/null | sort -V | tail -1 || true)"

# Bootstrap via systemd-sysext if sysexts-manager is installed but cannot run yet
# (e.g., because sysexts-manager itself is missing libssl.so.3 on Fedora 45).
if command -v sysexts-manager >/dev/null 2>&1 && ! sysexts_manager_runnable; then
    if [[ -z "$DEPLOYED_IMAGE" ]]; then
        echo "❌ sysexts-manager cannot run (likely missing libssl.so.3) and no local ${NAME}-*-${HOST_VERSION_ID}-*.raw was found."
        echo "   Build it first from the repo root:"
        echo "     ./manage.sh build ${NAME} ${HOST_VERSION_ID}"
        exit 1
    fi
    mkdir -p /var/lib/extensions
    ln -sf "$DEPLOYED_IMAGE" "/var/lib/extensions/${NAME}.raw"
    systemd-sysext refresh
    info "Bootstrapped ${NAME} via systemd-sysext so sysexts-manager can execute"
fi

if sysexts_manager_runnable; then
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
    if [[ -z "$DEPLOYED_IMAGE" ]]; then
        echo "❌ No ${NAME}-*-${HOST_VERSION_ID}-*.raw found in $SCRIPT_DIR and sysexts-manager is not installed."
        echo "   Build it first from the repo root:"
        echo "     ./manage.sh build ${NAME} ${HOST_VERSION_ID}"
        exit 1
    fi

    mkdir -p /var/lib/extensions
    LINK="/var/lib/extensions/${NAME}.raw"
    ln -sf "$DEPLOYED_IMAGE" "$LINK"
    info "Symlink: $LINK → $DEPLOYED_IMAGE"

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

for lib in /usr/lib64/libssl.so.3 /usr/lib64/libcrypto.so.3; do
    if [[ ! -e "$lib" ]]; then
        echo "⚠️  Extension merged but ${lib} was not found."
    else
        info "Verified ${lib}"
    fi
done

# ---------------------------------------------------------------------------
# Step 3: Restore SELinux contexts & update ldconfig cache
# ---------------------------------------------------------------------------
section "Restoring SELinux labels and refreshing dynamic linker cache"

restorecon -Rv /usr/lib64/libssl.so.3* /usr/lib64/libcrypto.so.3* /usr/lib64/engines-3 /usr/lib64/ossl-modules-3 2>/dev/null || true
ldconfig 2>/dev/null || true
info "SELinux contexts restored and ldconfig updated"

echo
echo "🎉 ${NAME} sysext installed successfully."
