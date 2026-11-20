# nautilus-python System Extension for Fedora

This system extension provides `nautilus-python` (`libnautilus-python.so`) for **Fedora 44 and Fedora 45 (`x86_64`)**.

Note: On Debian/Ubuntu this package is named `python3-nautilus`. On Fedora it is `nautilus-python`.

## Option 1: Install Online via `sysexts-manager`

```bash
sudo sysexts-manager add nautilus-python https://github.com/tronchacadenas/sysexts/releases/download
sudo sysexts-manager update
sudo sysexts-manager enable nautilus-python
sudo sysexts-manager refresh
```

## Option 2: Build Locally

Build inside a privileged builder container for Fedora 44 or Fedora 45:

```bash
cd nautilus-python
just build "quay.io/fedora-ostree-desktops/base-atomic:44"
# or for Fedora 45:
just build "quay.io/fedora-ostree-desktops/base-atomic:45"
```

This produces `nautilus-python-<version>-<release>-x86-64.raw` (both 44 and 45 images can coexist in the directory).

## Install on Host (`install.sh`)

```bash
sudo bash nautilus-python/install.sh
```

The script is **idempotent**:
- Copies a matching local `.raw` image (for your current Fedora release) into `/var/lib/extensions.d/` and prunes superseded images for that release
- Registers and enables `nautilus-python` via `sysexts-manager` (or falls back to `/var/lib/extensions/nautilus-python.raw`)
- Verifies `/usr/lib64/nautilus/extensions-4/libnautilus-python.so` and restores SELinux labels
- Quits Nautilus (`nautilus -q`) for your user so it loads the extension on next launch

## Uninstall

```bash
sudo bash nautilus-python/uninstall.sh
```

## Technical Notes

- **Loader only:** `nautilus-python` provides `libnautilus-python.so` so Nautilus can execute Python extensions. Drop `.py` extension scripts in `~/.local/share/nautilus-python/extensions/` or `/usr/share/nautilus-python/extensions/`.
- **ABI coupling:** `nautilus-python` links against the host's installed `libnautilus-extension` ABI. Always use the image matching your booted Fedora release (44 vs 45)—`sysexts-manager` handles this automatically on reboot.
