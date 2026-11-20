# Snapper System Extension for Fedora

This system extension provides `snapper` for **Fedora 44 and Fedora 45 (`x86_64`)**, including baked-in persistent systemd timer overrides (`snapper-timeline.timer` at 01:00 daily with `Persistent=true`, and `snapper-cleanup.timer` hourly with `Persistent=true`).

## Option 1: Install Online via `sysexts-manager`

```bash
sudo sysexts-manager add snapper https://github.com/tronchacadenas/sysexts/releases/download
sudo sysexts-manager update
sudo sysexts-manager enable snapper
sudo sysexts-manager refresh
```

Then run `install.sh` once to create `/etc/snapper` configuration templates and subvolume configs (`development` and `documents`):

```bash
sudo bash snapper/install.sh
```

## Option 2: Build Locally

Build inside a privileged builder container (`sysext.just` at the repository root handles packaging and SELinux labeling for both Fedora 44 and Fedora 45):

```bash
cd snapper
just build "quay.io/fedora-ostree-desktops/base-atomic:44"
# or for Fedora 45:
just build "quay.io/fedora-ostree-desktops/base-atomic:45"
```

This produces `snapper-<version>-<release>-x86-64.raw` (both 44 and 45 images can coexist in the directory).

## Install / Host Setup (`install.sh`)

```bash
sudo bash snapper/install.sh
```

The script is **idempotent** and safe to re-run:
- Copies a matching local `.raw` image (for your current Fedora release) into `/var/lib/extensions.d/` and prunes superseded images for that release
- Registers and enables `snapper` via `sysexts-manager` (or falls back to `/var/lib/extensions/snapper.raw` if `sysexts-manager` is not installed)
- Cleans up any legacy `/etc/systemd/system/snapper-*` timer overrides so the baked-in persistent timers inside the sysext run cleanly after `sysexts-manager.service`
- Initializes `/etc/sysconfig/snapper` and `/etc/snapper/config-templates/default` **only if missing**
- Creates snapper configs for `Development` and `Documents` subvolumes with `SYNC_ACL=yes` **only if missing**
- Starts `snapper-timeline.timer` and `snapper-cleanup.timer`

## Uninstall

```bash
sudo bash snapper/uninstall.sh
# To also delete /etc/snapper and /etc/sysconfig/snapper (snapshots on disk are never deleted):
sudo bash snapper/uninstall.sh --purge
```

## Technical Notes

- **Missed 01:00 AM Runs (`Persistent=true`):** Both timers are baked into `/usr/lib/systemd/system/` inside the `.raw` image and upheld via `multi-user.target.d` (`EXTENSION_RELOAD_MANAGER=1`). Once `sysexts-manager` merges `snapper.raw` on boot, systemd checks `/var/lib/systemd/timers/stamp-snapper-timeline.timer` and immediately triggers missed runs.
- **D-Bus Communication:** If `snapperd` fails to communicate on D-Bus right after activation, run `sudo systemctl reload dbus-broker.service`.
- **SELinux:** If needed, verify contexts with `ls -Z /usr/bin/snapper /usr/bin/snapperd`.
