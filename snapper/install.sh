#!/bin/bash
# snapper/install.sh
# Deploys the snapper sysext (locally or via sysexts-manager) and sets up host configuration.
# Safe to re-run: all steps are idempotent and will not overwrite
# existing configuration files or snapper configs already in place.
set -euo pipefail

NAME="snapper"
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
    # Ensure static /var/lib/extensions symlink does not conflict with /run/extensions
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
# Step 2: Verify merge and migrate away from legacy /etc timer copies
# ---------------------------------------------------------------------------
section "Verifying extension merge and systemd units"

if ! systemd-sysext status 2>/dev/null | grep -q "$NAME"; then
    echo "❌ ${NAME} extension did not merge — check 'systemd-sysext status'"
    exit 1
fi
info "Extension merged successfully"

# Clean up any legacy /etc/systemd/system unit overrides only if the merged
# sysext provides the baked-in persistent timer drop-ins.
if [[ -f /usr/lib/systemd/system/snapper-timeline.timer.d/10-schedule.conf && -f /usr/lib/systemd/system/snapper-cleanup.timer.d/10-schedule.conf ]]; then
    for unit in snapper-timeline.timer snapper-cleanup.timer snapper-timeline.service snapper-cleanup.service; do
        if [[ -e "/etc/systemd/system/$unit" ]]; then
            systemctl disable "$unit" 2>/dev/null || true
            rm -f "/etc/systemd/system/$unit"
            info "Removed legacy override /etc/systemd/system/$unit"
        fi
    done
    rm -rf /etc/systemd/system/snapper-timeline.timer.d /etc/systemd/system/snapper-cleanup.timer.d
else
    echo "  ⚠️  Baked-in timer drop-ins not found in merged /usr — keeping existing /etc/systemd/system/snapper-* overrides."
    echo "      Rebuild snapper ('./manage.sh build snapper ${HOST_VERSION_ID}') and re-run install.sh to migrate."
fi

systemctl daemon-reload
info "systemd daemon-reload done"

# ---------------------------------------------------------------------------
# Step 3: Reload D-Bus and restore SELinux contexts
# ---------------------------------------------------------------------------
section "Reloading D-Bus and restoring SELinux labels"

systemctl reload dbus-broker.service 2>/dev/null || systemctl reload dbus 2>/dev/null || true
restorecon -v /usr/bin/snapper /usr/bin/snapperd /usr/sbin/snapperd 2>/dev/null || true
info "D-Bus reloaded and SELinux contexts restored"

# ---------------------------------------------------------------------------
# Step 4: Initialize host configuration directories (skip if present)
# ---------------------------------------------------------------------------
section "Initializing host configuration directories"

mkdir -p /etc/snapper/configs /etc/snapper/config-templates /etc/sysconfig
chmod 755 /etc/snapper/configs /etc/snapper/config-templates /etc/sysconfig

SNAPPER_INDEX="/etc/sysconfig/snapper"
if [[ -f "$SNAPPER_INDEX" ]]; then
    skip "$SNAPPER_INDEX"
else
    cat > "$SNAPPER_INDEX" << 'EOF'
SNAPPER_CONFIGS=""
EOF
    chmod 644 "$SNAPPER_INDEX"
    restorecon -v "$SNAPPER_INDEX" 2>/dev/null || true
    info "Created $SNAPPER_INDEX"
fi

# ---------------------------------------------------------------------------
# Step 5: Create the default configuration template (skip if present)
# ---------------------------------------------------------------------------
section "Creating default configuration template"

DEFAULT_TEMPLATE="/etc/snapper/config-templates/default"
if [[ -f "$DEFAULT_TEMPLATE" ]]; then
    skip "$DEFAULT_TEMPLATE"
else
    cat > "$DEFAULT_TEMPLATE" << 'EOF'
SUBVOLUME_GROUP="root"
ALLOW_USERS=""
ALLOW_GROUPS=""
SYNC_USERS=""
SYNC_ACL="yes"
TIMELINE_CREATE="no"
TIMELINE_CLEANUP="no"
TIMELINE_MIN_AGE="1800"
TIMELINE_LIMIT_HOURLY="0"
TIMELINE_LIMIT_DAILY="5"
TIMELINE_LIMIT_WEEKLY="2"
TIMELINE_LIMIT_MONTHLY="1"
TIMELINE_LIMIT_YEARLY="0"
EMPTY_PRE_POST_CLEANUP="yes"
EMPTY_PRE_POST_MIN_AGE="1800"
EOF
    chmod 644 "$DEFAULT_TEMPLATE"
    restorecon -Rv /etc/snapper 2>/dev/null || true
    info "Created $DEFAULT_TEMPLATE"
fi

# ---------------------------------------------------------------------------
# Step 6: Create snapper configs for target subvolumes (skip if present)
# ---------------------------------------------------------------------------
section "Creating snapper subvolume configurations"

for cfg_name in development documents; do
    if [[ "$cfg_name" == "development" ]]; then
        subvol="/var/home/${TARGET_USER}/Development"
    else
        subvol="/var/home/${TARGET_USER}/Documents"
    fi

    if snapper -c "$cfg_name" get-config &>/dev/null; then
        skip "snapper config '$cfg_name' ($subvol)"
    else
        if [[ ! -d "$subvol" ]]; then
            echo "  ⚠️  Subvolume $subvol does not exist — skipping config '$cfg_name'"
            continue
        fi
        snapper -c "$cfg_name" create-config "$subvol"
        info "Created snapper config '$cfg_name' for $subvol"

        sed -i 's/^TIMELINE_CREATE=.*/TIMELINE_CREATE="yes"/' /etc/snapper/configs/"$cfg_name"
        sed -i 's/^TIMELINE_CLEANUP=.*/TIMELINE_CLEANUP="yes"/'  /etc/snapper/configs/"$cfg_name"
        info "Timeline snapshots enabled for '$cfg_name'"

        sed -i "s/ALLOW_USERS=\"\"/ALLOW_USERS=\"${TARGET_USER}\"/" /etc/snapper/configs/"$cfg_name"
        info "Non-sudo access granted to '${TARGET_USER}' for '$cfg_name'"
    fi

    if snapper -c "$cfg_name" get-config &>/dev/null; then
        snapper -c "$cfg_name" set-config "SYNC_ACL=yes"
        info "SYNC_ACL=yes configured for '$cfg_name' (allows browsing .snapshots)"
    fi
done

# ---------------------------------------------------------------------------
# Step 7: Activate baked-in persistent timers (upheld automatically on boot)
# ---------------------------------------------------------------------------
section "Activating snapper timers"

systemctl start snapper-timeline.timer snapper-cleanup.timer
info "Started snapper-timeline.timer (01:00 daily, Persistent=true) and snapper-cleanup.timer (hourly, Persistent=true)"
systemctl list-timers snapper-* --no-pager || true

# ---------------------------------------------------------------------------
# Done
# ---------------------------------------------------------------------------
echo
echo "🎉 snapper sysext installed successfully."
echo "   Test it (as your regular user, no sudo):"
echo "     snapper -c development create --description \"Initial manual snapshot\""
echo "     snapper -c development list"
echo
echo "   (Invoking user resolved as: ${TARGET_USER})"
