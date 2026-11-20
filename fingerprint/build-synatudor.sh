#!/bin/bash
# fingerprint/build-synatudor.sh
# Self-contained build script: compiles vojtapl/synaTudorMiS (a full libfprint
# fork with the Synaptics Tudor Match-in-Sensor driver built in) AND a patched
# fprintd (so persistent pairing data actually gets saved/loaded to/from the
# device), then stages both into rootfs/ for the sysext to overlay onto the
# base image.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOTFS_DIR="${1:-${SCRIPT_DIR}/rootfs}"

FPRINTD_REPO="https://gitlab.freedesktop.org/libfprint/fprintd.git"
FPRINTD_REF="${FPRINTD_REF:-v1.94.3}"
FPRINTD_PATCH_RELPATH="libfprint/fprintd-load-store-persistent-data-from-device.patch"

info()    { echo "  ✅ $*"; }
warn()    { echo "  ⚠️  $*"; }
section() { echo; echo "▶ $*"; }
fail()    { echo "  ❌ $*"; exit 1; }

if [[ ! -d "$ROOTFS_DIR" ]]; then
    echo "❌ Target rootfs directory not found: $ROOTFS_DIR"
    exit 1
fi

# Clones a repo on first run, or checks out a specific tag/branch/ref.
sync_git_repo() {
    local repo_url="$1" dest_dir="$2" ref="${3:-}"
    if [ ! -d "$dest_dir/.git" ]; then
        rm -rf "$dest_dir"
        git clone "$repo_url" "$dest_dir"
    else
        git -C "$dest_dir" reset --hard HEAD
        git -C "$dest_dir" clean -fd
        git -C "$dest_dir" fetch origin --tags
    fi

    if [ -n "$ref" ]; then
        git -C "$dest_dir" checkout "$ref"
    else
        local default_branch
        default_branch="$(git -C "$dest_dir" symbolic-ref refs/remotes/origin/HEAD 2>/dev/null | sed "s@^refs/remotes/origin/@@" || true)"
        if [ -z "$default_branch" ]; then
            default_branch="$(git -C "$dest_dir" remote show origin | sed -n "s/.*HEAD branch: //p")"
        fi
        git -C "$dest_dir" checkout "$default_branch"
        git -C "$dest_dir" pull --ff-only || git -C "$dest_dir" reset --hard "origin/${default_branch}"
    fi

    if [[ -f "$dest_dir/.gitmodules" ]]; then
        git -C "$dest_dir" -c url."https://github.com/".insteadOf="git@github.com:" submodule sync --recursive
        git -C "$dest_dir" -c url."https://github.com/".insteadOf="git@github.com:" submodule update --init --recursive
    fi
}

apply_and_fix_fprintd_patch() {
    local fprintd_src_dir="$1" patch_file="$2"

    [[ -f "$patch_file" ]] || fail "Expected patch not found at $patch_file (synaTudorMiS repo layout changed?)"

    section "Applying synaTudorMiS persistent-data patch to fprintd"
    if ! git -C "$fprintd_src_dir" apply --check "$patch_file" 2>/dev/null; then
        warn "Clean git apply failed, retrying with 3-way merge..."
        git -C "$fprintd_src_dir" apply --3way "$patch_file" \
            || fail "Patch did not apply to current fprintd HEAD. Upstream fprintd has likely diverged from what vojtapl/synaTudorMiS's patch targets."
    else
        git -C "$fprintd_src_dir" apply "$patch_file"
    fi
    info "Patch applied"

    local storage_file="$fprintd_src_dir/src/file_storage.c"
    [[ -f "$storage_file" ]] || fail "Patch applied but expected $storage_file is missing"

    if grep -q '/home/vojtapl/test' "$storage_file"; then
        section "Fixing up dev-only leftovers in the patch"
        sed -i '/#define FILE_STORAGE_PATH "\/home\/vojtapl\/test"/d' "$storage_file"
        sed -i 's|^// #define FILE_STORAGE_PATH "/var/lib/fprint"|#define FILE_STORAGE_PATH "/var/lib/fprint"|' "$storage_file"
        info "Storage path restored to /var/lib/fprint"
    fi
    grep -q '^#define FILE_STORAGE_PATH "/var/lib/fprint"$' "$storage_file" \
        || fail "Expected FILE_STORAGE_PATH \"/var/lib/fprint\" not found in $storage_file"

    local debug_count
    debug_count="$(grep -c 'g_critical("\(Save\|Load\|Init\|Deinit\) called!");' "$storage_file" || true)"
    if [[ "$debug_count" -gt 0 ]]; then
        sed -i '/g_critical("\(Save\|Load\|Init\|Deinit\) called!");/d' "$storage_file"
        local after_count
        after_count="$(grep -c 'g_critical("\(Save\|Load\|Init\|Deinit\) called!");' "$storage_file" || true)"
        [[ "$after_count" -eq 0 ]] || fail "Failed to strip all debug g_critical() calls from $storage_file"
        info "Stripped $debug_count debug g_critical() call(s)"
    fi
}

build_fprintd() {
    local synatudor_src_dir="$1"
    section "Building patched fprintd"

    local patch_file="${synatudor_src_dir}/${FPRINTD_PATCH_RELPATH}"
    local fprintd_src_dir="${SCRIPT_DIR}/_fprintd"

    sync_git_repo "$FPRINTD_REPO" "$fprintd_src_dir" "$FPRINTD_REF"
    apply_and_fix_fprintd_patch "$fprintd_src_dir" "$patch_file"

    for pc in dbus-1 polkit-gobject-1 libfprint-2; do
        if ! pkg-config --exists "$pc" 2>/dev/null; then
            fail "Missing pkg-config module required to build fprintd: $pc"
        fi
    done

    local build_dir="${fprintd_src_dir}/build"
    rm -rf "$build_dir"
    CFLAGS="-I${ROOTFS_DIR}/usr/include -I${ROOTFS_DIR}/usr/include/libfprint-2 ${CFLAGS:-}" \
    LDFLAGS="-L${ROOTFS_DIR}/usr/lib64 ${LDFLAGS:-}" \
    meson setup "$build_dir" "$fprintd_src_dir" \
        --prefix=/usr --libdir=lib64 --libexecdir=libexec --buildtype=release \
        -Dgtk_doc=false -Dman=false
    ninja -C "$build_dir"
    DESTDIR="$ROOTFS_DIR" ninja -C "$build_dir" install
    info "fprintd build and install complete"
}

compile_in_container() {
    section "Compiling synaTudorMiS + fprintd in a transient build container"
    local fedora_release="44"
    if [[ -f "${SCRIPT_DIR}/version_id" ]]; then
        fedora_release="$(tr -d '[:space:]' < "${SCRIPT_DIR}/version_id")"
    fi
    local build_image="${BUILD_IMAGE:-registry.fedoraproject.org/fedora:${fedora_release}}"
    local cache_dir="${SCRIPT_DIR}/../.dnf-cache"
    local script_name
    script_name="$(basename "${BASH_SOURCE[0]}")"
    mkdir -p "$cache_dir"

    info "Launching transient compiler container ($build_image)..."
    podman run --rm \
        --security-opt label=disable \
        --volume "${SCRIPT_DIR}:/workspace" \
        --volume "${cache_dir}:/var/cache/libdnf5" \
        --workdir "/workspace" \
        "$build_image" \
        bash -euo pipefail -c "
            dnf_install_retry() {
                if ! dnf install -y --setopt=install_weak_deps=False --setopt=keepcache=True \"\$@\"; then
                    echo '⚠️  dnf install failed (possible corrupt cache) — clearing /var/cache/libdnf5 and retrying...'
                    rm -rf /var/cache/libdnf5/*
                    dnf install -y --setopt=install_weak_deps=False --setopt=keepcache=True \"\$@\"
                fi
            }

            echo '📦 Installing compilation toolchain...'
            dnf_install_retry \
                gcc gcc-c++ git meson ninja-build patch \
                openssl-devel libusb1-devel libgusb-devel glib2-devel \
                cairo-devel gobject-introspection-devel pixman-devel \
                nss-devel libgudev-devel diffutils perl-Digest-SHA \
                dbus-devel polkit-devel systemd-devel pam-devel gettext \
                systemd udev

            IN_COMPILER_CONTAINER=1 bash \"/workspace/${script_name}\" \"/workspace/rootfs\"
        "
    info "Transient container finished and disposed"
}

compile_locally() {
    section "Compiling synaTudorMiS in local environment"
    SRC_DIR="${SCRIPT_DIR}/_synaTudor"
    sync_git_repo "https://github.com/vojtapl/synaTudorMiS.git" "$SRC_DIR"

    unset PKG_CONFIG_SYSROOT_DIR
    export PKG_CONFIG_PATH="${ROOTFS_DIR}/usr/lib64/pkgconfig:${ROOTFS_DIR}/usr/share/pkgconfig:${PKG_CONFIG_PATH:-}"

    for tool in git patch; do
        if ! command -v "$tool" >/dev/null 2>&1; then
            echo "❌ $tool not found — required for build."
            echo "   Install it (e.g. 'sudo dnf install $tool') and re-run."
            exit 1
        fi
    done

    for pc in glib-2.0 libusb-1.0 gusb gudev-1.0 openssl; do
        if ! pkg-config --exists "$pc" 2>/dev/null; then
            echo "❌ Missing pkg-config module: $pc"
            echo "   Install the matching -devel package (e.g. 'sudo dnf install glib2-devel libusb1-devel libgusb-devel libgudev-devel openssl-devel') and re-run."
            exit 1
        fi
    done

    MESON_BUILD_FILE="$(find "$SRC_DIR" -maxdepth 4 -iname meson.build -printf "%d %p\n" | sort -n | head -1 | cut -d" " -f2-)"
    if [[ -z "$MESON_BUILD_FILE" ]]; then
        echo "❌ No meson.build found anywhere under $SRC_DIR"
        exit 1
    fi
    MESON_SRC_DIR="$(dirname "$MESON_BUILD_FILE")"
    info "Using meson source dir: $MESON_SRC_DIR"

    BUILD_DIR="${SRC_DIR}/build"
    rm -rf "$BUILD_DIR"
    meson setup "$BUILD_DIR" "${MESON_SRC_DIR}" --prefix=/usr --libdir=lib64 --bindir=bin --sbindir=bin --buildtype=release -Ddoc=false
    ninja -C "$BUILD_DIR"
    DESTDIR="$ROOTFS_DIR" ninja -C "$BUILD_DIR" install

    for pc in dbus-1 polkit-gobject-1; do
        if ! pkg-config --exists "$pc" 2>/dev/null; then
            echo "❌ Missing pkg-config module: $pc"
            echo "   Install the matching -devel package (e.g. 'sudo dnf install dbus-devel polkit-devel systemd-devel pam-devel') and re-run."
            exit 1
        fi
    done
    build_fprintd "$SRC_DIR"

    rm -rf "${ROOTFS_DIR}/usr/include"
    rm -rf "${ROOTFS_DIR}/usr/lib64/pkgconfig"
    rm -rf "${ROOTFS_DIR}/usr/share/pkgconfig"
}

can_compile_locally() {
    for tool in meson ninja gcc g++ git patch pkg-config; do
        command -v "$tool" >/dev/null 2>&1 || return 1
    done
    for pc in glib-2.0 libusb-1.0 gusb gudev-1.0 openssl dbus-1 polkit-gobject-1; do
        pkg-config --exists "$pc" 2>/dev/null || return 1
    done
    return 0
}

if [[ "${IN_COMPILER_CONTAINER:-0}" == "1" ]] || can_compile_locally; then
    compile_locally
else
    compile_in_container
    exit 0
fi

LIBFPRINT_SO="$(find "${ROOTFS_DIR}/usr/lib64" -maxdepth 1 -name "libfprint-2.so*" 2>/dev/null | sort | head -1)"
if [[ -n "$LIBFPRINT_SO" ]]; then
    info "Replacement libfprint built and staged: $(basename "$LIBFPRINT_SO")"
else
    fail "No libfprint-2.so found in ${ROOTFS_DIR}/usr/lib64 — build did not install correctly"
fi

FPRINTD_BIN="$(find "${ROOTFS_DIR}/usr" -maxdepth 3 -type f -name "fprintd" 2>/dev/null | head -1)"
if [[ -n "$FPRINTD_BIN" ]]; then
    info "Patched fprintd built and staged: ${FPRINTD_BIN#"${ROOTFS_DIR}"}"
else
    fail "No fprintd binary found under ${ROOTFS_DIR}/usr — fprintd build did not install correctly"
fi

info "synaTudorMiS + fprintd build and staging complete!"