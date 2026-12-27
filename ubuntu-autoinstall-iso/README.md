# ubuntu-autoinstall-iso

Builds a single bootable, unattended **Ubuntu Server** installer ISO (hybrid Legacy BIOS + UEFI) by injecting your Subiquity `autoinstall` configuration and a patched `grub.cfg` into an official Ubuntu Server ISO using `xorriso -boot_image any replay`.

Designed for bare-metal fleets (USB on-site or Intel AMT IDER remote mount) where the ISO lays down a clean, minimal, SSH-ready Ubuntu base and post-install configuration (hostnames, static IPs, services) is handled afterward with Ansible.

## Prerequisites (Linux)

Supported on Debian/Ubuntu Linux (native host or GitHub Actions `ubuntu-latest` runner):

```bash
sudo apt update
sudo apt install -y bash xorriso curl ca-certificates python3 python3-yaml coreutils openssl
```

## Quickstart

1. **Create your local `user-data.yaml`** (gitignored—never commit secrets):

   ```bash
   cd ubuntu-autoinstall-iso
   cp user-data.example.yaml user-data.yaml
   ```

2. **Generate a SHA-512 password hash** (for local console / Intel AMT emergency login):

   ```bash
   openssl passwd -6
   ```

3. **Edit `user-data.yaml`** and replace both placeholders:
   - `REPLACE_ME_PASSWORD_HASH` → output from `openssl passwd -6`
   - `REPLACE_ME_SSH_PUBLIC_KEY` → your SSH public key (e.g., `~/.ssh/id_ed25519.pub`)

4. **Validate your config** (fast, no ISO required):

   ```bash
   ./build.sh --validate-only
   ```

5. **Build the unattended ISO:**

   Download & verify an official Ubuntu Server release automatically (cached in `./cache/`):

   ```bash
   ./build.sh --version 24.04.4
   ```

   Or reuse an ISO you already downloaded:

   ```bash
   ./build.sh --iso /path/to/ubuntu-24.04.4-live-server-amd64.iso
   ```

   The repacked ISO is written to `./out/<base-name>-autoinstall.iso`. Pass `--force` to overwrite an existing output file, or `--grub-timeout <seconds>` to change the default 5-second GRUB countdown.

## Customizing Disk Selection

By default, `user-data.example.yaml` targets the **smallest** non-installer disk with full-disk LVM (`sizing-policy: all`), no RAID, and no disk encryption:

```yaml
storage:
  layout:
    name: lvm
    sizing-policy: all
    match:
      size: smallest
```

On a machine with `1x 128 GB NVMe + 1x 256 GB NVMe`, Ubuntu installs onto the 128 GB drive and leaves the 256 GB drive completely untouched (and Subiquity automatically ignores the USB/ISO boot media). To adapt to different hardware, edit `storage.layout` in your local `user-data.yaml` (for example, `size: largest`, `name: direct`, or `model: "..."` / `serial: "..."`).

## Deploying the ISO

- **USB (on-site):** Write the `.iso` directly to a USB stick using `dd`, Rufus (DD mode), or Ventoy. After the 5-second GRUB countdown, installation runs unattended. *(Tip: if you prefer unplugging the USB stick before first boot, change `shutdown: reboot` to `shutdown: poweroff` in `user-data.yaml`.)*
- **Intel AMT IDER (remote):** Mount the `.iso` via your AMT tool (such as MeshCommander / MeshCentral) and boot to CD/DVD. Keep in mind that Intel AMT IDER transfers data slowly (~1–3 MB/s), so installing from a ~2.5–3 GB ISO remotely can take 20–40 minutes over LAN. The default `shutdown: reboot` and 5-second GRUB countdown keep remote boots zero-touch.

## Upgrading Ubuntu Versions

Because `build.sh` uses `xorriso -boot_image any replay`, it preserves upstream BIOS/UEFI boot metadata automatically without hardcoded sector offsets. To move to a newer point release or LTS (e.g., `24.04.x` → `26.04`), pass the new `--version` (or `--iso`) and rebuild.

## Running Tests

On Linux (with `xorriso`, `python3`, `python3-yaml`, and `shellcheck` installed):

```bash
python3 -m unittest discover -s ubuntu-autoinstall-iso/tests -v
bash ubuntu-autoinstall-iso/tests/test_build.sh
shellcheck ubuntu-autoinstall-iso/build.sh ubuntu-autoinstall-iso/tests/test_build.sh
```
