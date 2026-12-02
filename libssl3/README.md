# libssl3 System Extension for Fedora 45

This system extension provides OpenSSL 3 runtime libraries (`libssl.so.3` and `libcrypto.so.3` via Fedora's `openssl3-libs` package) for **Fedora 45 (`x86_64`)**.

## Why?

Fedora 45 ships OpenSSL 4 (`openssl-libs` providing `libssl.so.4` / `libcrypto.so.4`). Upstream [`travier/sysexts-manager`](https://github.com/travier/sysexts-manager/issues/108) binaries compiled against Fedora 44's OpenSSL 3 fail to start on Fedora 45 due to missing `libssl.so.3` / `libcrypto.so.3`.

This sysext overlays `openssl3-libs` onto `/usr/lib64/` without `rpm-ostree` package layering.

## Option 1: Install via `systemd-sysext` / `sysexts-manager`

If `sysexts-manager` is unable to run yet on Fedora 45 because `libssl.so.3` is missing, download the `.raw` image from the [releases](https://github.com/tronchacadenas/sysexts/releases) (or build locally) and bootstrap it with `install.sh`:

```bash
sudo bash libssl3/install.sh
```

Once `libssl3` is active, `sysexts-manager` can run normally and manage `libssl3` alongside your other extensions:

```bash
sudo sysexts-manager add libssl3 https://github.com/tronchacadenas/sysexts/releases/download
sudo sysexts-manager update
sudo sysexts-manager enable libssl3
sudo sysexts-manager refresh
```

## Option 2: Build Locally

Build inside a privileged builder container for Fedora 45:

```bash
./manage.sh build libssl3 45
# or directly:
cd libssl3
just build "quay.io/fedora-ostree-desktops/base-atomic:45"
```

This produces `libssl3-<version>-45-x86-64.raw`.

## Install on Host (`install.sh`)

```bash
sudo bash libssl3/install.sh
```

The script is **idempotent**:
- Copies a matching local `.raw` image (for Fedora 45) into `/var/lib/extensions.d/` and prunes superseded images
- Bootstraps via `/var/lib/extensions/libssl3.raw` and `systemd-sysext refresh` if `sysexts-manager` cannot execute yet due to the missing `libssl.so.3`
- Registers and enables `libssl3` via `sysexts-manager` (or keeps `/var/lib/extensions/libssl3.raw` if `sysexts-manager` is not installed)
- Verifies `/usr/lib64/libssl.so.3` and `/usr/lib64/libcrypto.so.3`, restores SELinux labels, and runs `ldconfig`

## Uninstall

```bash
sudo bash libssl3/uninstall.sh
```
