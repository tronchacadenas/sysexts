# System Extensions (`systemd-sysext`) for Fedora Silverblue

> [!WARNING]
> **AI-Assisted Development Disclaimer:** The recipes, host setup/uninstall scripts, and automation in this repository were developed with the assistance of AI. While tested on Fedora Silverblue, **review all scripts, sysext contents, and system changes before running them with `sudo` on your machine**—use at your own risk.

This repository contains recipes, host setup scripts, and automated CI builds for [systemd system extensions](https://www.freedesktop.org/software/systemd/man/latest/systemd-sysext.html) (`systemd-sysext`) targeting **Fedora Silverblue / Atomic Desktops** (**Fedora 44 & 45**, `x86_64`).

System extensions overlay packages, drivers, and systemd units onto `/usr` cleanly—**without `rpm-ostree` package layering or modifying the base OS deployment**.

---

## Quick Start with `sysexts-manager`

These extensions are built automatically via GitHub Actions for Fedora 44 and Fedora 45 (`x86_64`) on every update and weekly for upstream RPM updates, and are formatted natively for [`travier/sysexts-manager`](https://github.com/travier/sysexts-manager).

### 1. Add and Enable an Extension

```bash
# Example: snapper
sudo sysexts-manager add snapper https://github.com/tronchacadenas/sysexts/releases/download
sudo sysexts-manager update
sudo sysexts-manager enable snapper
sudo sysexts-manager refresh
```

Available extension names:
- `fingerprint`
- `libssl3`
- `nautilus-python`
- `snapper`

### 2. Run Extension Host Setup (When Required)

While `sysexts-manager` handles downloading, updating, and switching between Fedora 44 and Fedora 45 `.raw` images on reboot, some extensions also provide an idempotent `install.sh` (and `uninstall.sh`) script for one-time host setup (such as creating Snapper subvolume configs or reloading udev/fprintd):

```bash
sudo bash <extension>/install.sh
```

See each extension's `README.md` for details.

### 3. Updating

```bash
sudo sysexts-manager update
sudo sysexts-manager refresh
```

---

## Extension Catalog

| Extension | Supported Releases | Purpose | Highlights |
| :--- | :--- | :--- | :--- |
| [**fingerprint**](fingerprint/README.md) | Fedora 44, 45 (`x86_64`) | Synaptics Tudor Driver | Bundles `synaTudorMiS` (`libfprint-2` fork) and patched `fprintd` with persistent pairing for USB `06cb:00ff`. |
| [**libssl3**](libssl3/README.md) | Fedora 45 (`x86_64`) | OpenSSL 3 Compatibility | Provides `libssl.so.3` / `libcrypto.so.3` (`openssl3-libs`) on Fedora 45 for `sysexts-manager` and other F44-linked binaries. |
| [**nautilus-python**](nautilus-python/README.md) | Fedora 44, 45 (`x86_64`) | Nautilus Python Loader | Enables Python scripts (e.g. `nautilus-admin`, `nautilus-copy-path`) in GNOME Files. |
| [**snapper**](snapper/README.md) | Fedora 44, 45 (`x86_64`) | Automated Btrfs Snapshots | Sets up non-root snapshots for user subvolumes with baked-in persistent daily (`01:00`) and hourly cleanup timers. |

---

## Building Locally

All extensions use [Just](https://github.com/casey/just) and the shared [`sysext.just`](sysext.just) engine. Build inside a privileged Fedora container with Podman and SELinux policy access so `setfiles` applies accurate SELinux contexts:

```bash
cd <extension>
just build "quay.io/fedora-ostree-desktops/base-atomic:44"
# or for Fedora 45:
just build "quay.io/fedora-ostree-desktops/base-atomic:45"
```

After building, copy the `.raw` image to `/var/lib/extensions.d/` (or run `sudo bash <extension>/install.sh`) and refresh `sysexts-manager`.

---

## Uninstalling

Each extension provides an idempotent `uninstall.sh` script that cleans up host configuration, unregisters from `sysexts-manager`, and refreshes the sysext hierarchy:

```bash
sudo bash <extension>/uninstall.sh [--purge]
```
