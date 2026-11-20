# Synaptics Tudor Fingerprint System Extension for Fedora Silverblue

This system extension provides support for the **Synaptics "Tudor" match-in-sensor fingerprint reader** (USB `06cb:00ff`, HP Spectre x360 16) on **Fedora Silverblue 44 & 45 (`x86_64`)**, completely avoiding `rpm-ostree` layering or overrides.

## Architecture

This extension bundles two components into a single sysext:
1. **Replacement `libfprint-2`**: `synaTudorMiS` (from [vojtapl/synaTudorMiS](https://github.com/vojtapl/synaTudorMiS), a full `libfprint` fork with native Match-in-Sensor support for the Synaptics Tudor sensor built directly into `libfprint-2.so`).
2. **Patched `fprintd`**: `fprintd` patched with `fprintd-load-store-persistent-data-from-device.patch` so that Match-in-Sensor persistent pairing data is saved to and loaded from `/var/lib/fprint` across restarts.

---

## Option 1: Install Online via `sysexts-manager`

```bash
sudo sysexts-manager add fingerprint https://github.com/tronchacadenas/sysexts/releases/download
sudo sysexts-manager update
sudo sysexts-manager enable fingerprint
sudo sysexts-manager refresh
```

Then reload udev/D-Bus/polkit and restart `fprintd`:

```bash
sudo bash fingerprint/install.sh
```

## Option 2: Build Locally

Build inside a privileged builder container so `setfiles` writes accurate SELinux contexts (`build-synatudor.sh` automatically compiles against `registry.fedoraproject.org/fedora:44` or `fedora:45` matching the target base image):

```bash
cd fingerprint
just build "quay.io/fedora-ostree-desktops/base-atomic:44"
# or for Fedora 45:
just build "quay.io/fedora-ostree-desktops/base-atomic:45"
```

This produces `fingerprint-<version>-<release>-x86-64.raw` (both 44 and 45 images can coexist cleanly).

---

## Install / Host Activation (`install.sh`)

```bash
sudo bash fingerprint/install.sh
```

The script is **idempotent**:
- Copies a matching local `.raw` image (for your current Fedora release) into `/var/lib/extensions.d/` and prunes superseded local images for that release
- Registers and enables `fingerprint` via `sysexts-manager` (or falls back to `/var/lib/extensions/fingerprint.raw` if `sysexts-manager` is absent)
- Reloads systemd, `systemd-hwdb`, `udevadm`, D-Bus, and polkit, then restarts `fprintd.service`

---

## Standalone Verification & Enrollment

Test the driver standalone before enabling PAM:

```bash
fprintd-list "$USER"
fprintd-enroll "$USER"
fprintd-verify "$USER"
```

Once enrollment and verification succeed, enable fingerprint authentication in PAM:

```bash
sudo authselect enable-feature with-fingerprint
sudo authselect apply-changes
```

> [!NOTE]
> `authselect` maintains password fallback alongside fingerprint authentication, ensuring you are never locked out.

---

## Uninstallation

```bash
sudo bash fingerprint/uninstall.sh
# To also disable the PAM 'with-fingerprint' feature in authselect:
sudo bash fingerprint/uninstall.sh --purge
```

---

## Troubleshooting

- **SELinux denials**: `sudo ausearch -m avc -ts recent` and verify `ls -Z /usr/libexec/fprintd /usr/lib64/libfprint-2.so*` (`/usr/libexec/fprintd` should be `fprintd_exec_t`).
- **Service logs**: `systemctl status fprintd.service` and `journalctl -b -u fprintd.service`.
