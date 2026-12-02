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
LINK="/var/lib/extensions/${NAME}.raw"

activate_static_symlink() {
    local image="$1"
    mkdir -p /var/lib/extensions
    ln -snf "$image" "$LINK"
    restorecon -v "$LINK" "$image" 2>/dev/null || true
    info "Symlink: $LINK → $image"
    systemd-sysext refresh
    info "systemd-sysext refreshed"
}

# Always keep /var/lib/extensions/libssl3.raw active so systemd-sysext merges
# libssl3 natively at boot (sysexts-manager itself depends on libssl.so.3 and
# cannot run at boot until libssl3 is merged).
if [[ -n "$DEPLOYED_IMAGE" ]]; then
    activate_static_symlink "$DEPLOYED_IMAGE"
fi

if sysexts_manager_runnable; then
    if [[ ! -f "/etc/sysexts-manager/${NAME}.conf" ]]; then
        sysexts-manager add "${NAME}" "${SYSEXT_URL}"
        info "Registered ${NAME} with sysexts-manager (${SYSEXT_URL})"
    else
        skip "sysexts-manager config /etc/sysexts-manager/${NAME}.conf"
    fi

    if [[ -z "$DEPLOYED_IMAGE" ]]; then
        echo "  ⬇️  No local ${NAME} image for Fedora ${HOST_VERSION_ID}; fetching via sysexts-manager..."
        sysexts-manager update
        DEPLOYED_IMAGE="$(find "$EXTENSIONS_D" -maxdepth 1 -name "${NAME}-*-${HOST_VERSION_ID}-*.raw" 2>/dev/null | sort -V | tail -1 || true)"
        if [[ -z "$DEPLOYED_IMAGE" ]]; then
            echo "❌ Failed to fetch ${NAME}-*-${HOST_VERSION_ID}-*.raw via sysexts-manager."
            exit 1
        fi
        activate_static_symlink "$DEPLOYED_IMAGE"
    fi

    sysexts-manager enable "${NAME}"
    sysexts-manager refresh
    info "sysexts-manager enabled and refreshed ${NAME}"
elif [[ -z "$DEPLOYED_IMAGE" ]]; then
    echo "❌ No ${NAME}-*-${HOST_VERSION_ID}-*.raw found in $SCRIPT_DIR or $EXTENSIONS_D, and sysexts-manager cannot run."
    echo "   Build it first from the repo root:"
    echo "     ./manage.sh build ${NAME} ${HOST_VERSION_ID}"
    exit 1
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
