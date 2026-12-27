# Design: Repo Foundations (`AGENTS.md`) & Unattended Ubuntu Server ISO Builder

**Date:** 2026-12-27
**Status:** Approved

## Intent & Why

`infra-scripts` is starting from a blank slate and will grow into a personal, reusable collection of infrastructure automation scripts and code. The core requirement is **reusability**: nothing committed to the repository should depend on a specific site, network, host, or secret.

The first deliverable bootstraps that foundation and solves an immediate bare-metal provisioning need:
1. Add a root `AGENTS.md` (and `.gitignore`) so future scripts—and AI agents working in this repo—consistently follow environment-agnostic conventions.
2. Add a self-contained tool (`ubuntu-autoinstall-iso/`) that produces a **single bootable, unattended Ubuntu Server installer ISO** usable across 3–6 (or more) bare-metal Intel vPro machines, whether booted locally from USB or mounted remotely via Intel AMT IDER.

Post-install host configuration (hostnames, static IPs, virtualization platforms, services) will be handled later by Ansible, so the installer ISO only needs to lay down a clean, minimal, SSH-ready Ubuntu Server base.

## Goals, Non-Goals, and Anti-Goals

### Goals
- **One reusable ISO for all target machines** that performs a fully unattended Ubuntu Server installation (DHCP, SSH user + authorized key, OpenSSH server, minimal base ready for Ansible).
- **Safe, configurable multi-disk targeting:** Default example configuration installs Ubuntu onto the smallest non-installer disk (`size: smallest`) using full disk space (`sizing-policy: all`) with no RAID and no disk encryption—so machines with `1x 128 GB NVMe + 1x 256 GB NVMe` install onto the 128 GB drive and leave the 256 GB drive completely untouched, while remaining easy to reconfigure for different hardware.
- **Easy to update and optimize over time:** Users edit Ubuntu's native `autoinstall` YAML directly (starting from a well-commented committed example) and can bump the Ubuntu Server LTS version or base ISO via CLI flags/config without modifying builder logic.
- **Cross-platform, environment-agnostic builds:** Runs identically on Windows, macOS, and Linux via a `Dockerfile` (Docker/Podman), and also runs directly on Linux/WSL2.
- **Safe unattended boot behavior:** GRUB defaults to `Autoinstall Ubuntu Server` after a short configurable countdown (default 5 seconds) so remote AMT boots stay zero-touch, while keeping the upstream interactive installer entries available as a fallback if a USB drive is left plugged in on-site.
- **Clear repo conventions from day one:** Root `AGENTS.md` and `.gitignore` prevent site-specific configs, secrets, and build artifacts from leaking into git.

### Non-Goals
- Per-machine customization during OS install (unique hostnames, static IPs, role-specific packages)—deferred to Ansible.
- PXE / iPXE / HTTP network boot servers.
- VM or cloud disk image generation (e.g., HashiCorp Packer).
- Automating Intel AMT management / IDER mounting itself (usage notes only).

### Anti-Goals
- Committing real SSH keys, password hashes, site IPs, or environment-specific paths into git.
- Touching or wiping the secondary 256 GB NVMe drive on the target hardware.
- Hardcoding a single Ubuntu point release or brittle sector-offset `xorriso` commands that break when upgrading Ubuntu LTS versions.
- Requiring users on Windows to manually install Linux ISO tooling on the host OS.

## Constraints

- **Target hardware (initial fleet of 3–6 identical machines):** Intel Core i5-8500T, 32 GB RAM, 1x 128 GB NVMe + 1x 256 GB NVMe, 1x 1GbE with Intel vPro/AMT.
- **Boot compatibility:** Output ISO must preserve hybrid Legacy BIOS + UEFI boot capability (MBR, El Torito, appended EFI partition) so it works both when written to a USB drive and when mounted via Intel AMT IDER.
- **Upstream ISO handling:** Must support both a pre-downloaded local ISO path and downloading an official Ubuntu Server ISO with SHA256 verification against Ubuntu's `SHA256SUMS` file (with local caching to avoid repeated 2.5+ GB downloads).
- **Fail-fast config validation:** Before building an ISO, validate YAML syntax, basic `autoinstall` structure, and reject unedited placeholder secrets/keys from the example template.
- **Cross-platform line endings & mounts:** Scripts and container invocations must work smoothly from Windows hosts (avoiding CRLF breakage in shell scripts and container mounts).

## Approaches Considered

*(Packer was ruled out because it produces pre-installed VM/cloud images rather than bare-metal installer ISOs; PXE boot servers were ruled out because they add always-on network infrastructure dependencies.)*

1. **Approach A — Native `autoinstall` YAML + Bash/`xorriso` Builder + Dockerfile *(Selected)***
   - Small bash script (`build.sh`) + `Dockerfile` + well-documented `user-data.example.yaml`. Uses `xorriso -boot_image any replay` to inject `/nocloud/user-data`, `/nocloud/meta-data`, and a patched `/boot/grub/grub.cfg` directly from the official Ubuntu ISO without extracting the entire ISO to disk.
   - *Trade-offs:* Full, unconstrained access to Ubuntu's native `autoinstall` schema as needs evolve, minimal code to maintain, fast rebuilds. Output ISO is full-size (~2.5–3 GB: fast on USB, slower over Intel AMT IDER due to AMT bandwidth limits).
2. **Approach B — Simplified `config.yaml` + Python Template Builder + Dockerfile**
   - Users edit a compact custom `config.yaml`; a Python CLI validates and renders `user-data` and `grub.cfg` templates before calling `xorriso`.
   - *Trade-offs:* Simpler initial UX for common knobs, but adds an abstraction layer that must be extended whenever an unexposed `autoinstall` feature is needed.
3. **Approach C — Thin Netboot ISO (AMT IDER-First)**
   - Builds a small (~50–100 MB) boot ISO that mounts quickly over Intel AMT IDER and fetches Ubuntu + `autoinstall` over HTTP.
   - *Trade-offs:* Faster remote AMT transfers, but requires a reachable HTTP server at install time (not self-contained offline on USB) and is more brittle across Ubuntu LTS releases.

**Decision:** Approach A was chosen because keeping full native `autoinstall` power with minimal wrapper code best supports iterative ISO optimization and long-term reusability.

## Decided Design

### 1. Repository Root Structure & `AGENTS.md`

```text
infra-scripts/
├── AGENTS.md
├── .gitignore
├── .gitattributes          # enforce LF for *.sh, Dockerfile, *.yaml
├── README.md               # updated with repo overview & module index
└── ubuntu-autoinstall-iso/
    ├── Dockerfile
    ├── README.md
    ├── build.sh
    └── user-data.example.yaml
```

- **`AGENTS.md`** defines repository-wide standards:
  - One top-level directory per self-contained infrastructure tool/module, each with its own `README.md`.
  - Strictly environment-agnostic code: no hardcoded IPs, hostnames tied to a specific site, SSH keys, passwords, or machine-specific paths.
  - Configuration pattern: commit documented `*.example.*` templates; gitignore local overrides (`user-data.yaml`, `*.local.*`, `.env`) and build/cache outputs (`out/`, `cache/`, `*.iso`).
  - Portability: prefer containerized execution (`Dockerfile`) or POSIX/standard tooling so tools run across Windows, macOS, and Linux.
  - Quality bar: `set -euo pipefail` in bash scripts, ShellCheck-clean, fail-fast input validation, and verification instructions.
- **`.gitignore`** ignores `*.iso`, `cache/`, `out/`, `user-data.yaml`, `meta-data`, `.env`, and `*.local.*`.

### 2. ISO Builder (`ubuntu-autoinstall-iso/build.sh`)

- **Inputs (CLI flags, with sensible defaults and env-var fallbacks where helpful):**
  - Source ISO (one of):
    - `--iso <path>` — path to an existing local Ubuntu Server ISO.
    - `--version <ver>` (e.g., `24.04.4`) — downloads `ubuntu-<ver>-live-server-amd64.iso` and `SHA256SUMS` from `https://releases.ubuntu.com/<major.minor>/` into a reusable cache directory (`--cache-dir`, default `./cache`) and verifies the SHA256 checksum.
    - `--iso-url <url>` — download from a custom/mirror ISO URL (with optional `--sha256 <hash>` or `--skip-verify`).
  - `--user-data <path>` — path to local autoinstall YAML (default `./user-data.yaml`).
  - `--meta-data <path>` — optional path to `meta-data` (auto-generates an empty file if omitted).
  - `--output <path>` — output ISO path (default `./out/<base-name>-autoinstall.iso`).
  - `--grub-timeout <seconds>` — GRUB menu countdown before auto-booting unattended install (default `5`).
  - `--validate-only` — validate `user-data` (YAML syntax, `#cloud-config` header, `autoinstall.version`, no leftover placeholder tokens) and exit without needing a source ISO.
- **Validation step:**
  - Confirm `user-data` exists, starts with `#cloud-config`, parses cleanly as YAML, contains `autoinstall.version`, and does not contain untouched placeholder markers (such as `REPLACE_ME`).
- **GRUB patching:**
  - Extract `/boot/grub/grub.cfg` from the source ISO using `xorriso -osirrox on`.
  - Set `set timeout=<grub-timeout>` and prepend a default `menuentry "Autoinstall Ubuntu Server"` with:
    ```grub
    linux /casper/vmlinuz quiet autoinstall ds=nocloud\;s=/cdrom/nocloud/ ---
    initrd /casper/initrd
    ```
  - Preserve all original upstream GRUB menu entries below it so interactive install/recovery remains accessible if someone interrupts the countdown.
- **ISO repacking:**
  - Build the output ISO in one pass using `xorriso`:
    - `-indev <source-iso>`
    - `-outdev <output-iso>`
    - `-boot_image any replay`
    - `-map <user-data> /nocloud/user-data`
    - `-map <meta-data> /nocloud/meta-data`
    - `-map <patched-grub-cfg> /boot/grub/grub.cfg`
  - Clean up temporary working files via `trap ... EXIT` and ensure an existing output file is handled cleanly (overwrite or fail clearly—builder can decide and document).

### 3. Example Autoinstall Template (`ubuntu-autoinstall-iso/user-data.example.yaml`)

- Valid Ubuntu Subiquity `#cloud-config` / `autoinstall: version: 1` template configured for a minimal, Ansible-ready base:
  - `locale` and `keyboard` with sensible defaults and comments.
  - `identity`: generic placeholder `hostname` (e.g., `ubuntu-server`), `username`, and clearly marked `REPLACE_ME` password hash (with inline comment showing `openssl passwd -6`).
  - `ssh`: `install-server: true`, `allow-pw: false`, and `authorized-keys` with a clearly marked `REPLACE_ME` SSH public key placeholder.
  - `storage`:
    ```yaml
    storage:
      layout:
        name: lvm
        sizing-policy: all
        match:
          size: smallest
    ```
    With comments showing how to switch to `largest`, `direct`, or explicit `serial`/`model` matching. (Subiquity automatically excludes the boot/install media from `smallest` matching, and leaves all non-matched disks untouched.)
  - `network`: DHCP on Ethernet interfaces (works across arbitrary NIC names without hardcoding interface names or IPs).
  - `packages`: minimal base (`openssh-server` via `ssh`, plus any minimal Ansible prerequisite if not already in Ubuntu Server base, with a commented section for adding extra packages).
  - `late-commands` (commented optional snippet for passwordless `sudo` for the admin user to make Ansible onboarding seamless).
  - `shutdown`: `reboot` by default, with a comment explaining `poweroff` as an alternative when installing from a physical USB stick so the stick can be unplugged before first boot.

### 4. Container Wrapper (`ubuntu-autoinstall-iso/Dockerfile`)

- Lightweight Debian/Ubuntu image containing `bash`, `xorriso`, `curl`, `ca-certificates`, `python3`, `python3-yaml`, `coreutils`, and `openssl`.
- Entrypoint set to `/usr/local/bin/build.sh` with `WORKDIR /work`, so users on Windows/macOS/Linux can mount the directory (containing `user-data.yaml`, `cache/`, and `out/`) and pass the exact same flags as native Linux/WSL2 execution.

### 5. Documentation (`ubuntu-autoinstall-iso/README.md`)

- Covers both Docker/Podman and native Linux/WSL2 usage, generating password hashes, copying and editing `user-data.example.yaml`, customizing disk matching, flashing to USB, practical notes for Intel AMT IDER (expect slower transfer speeds over AMT; `shutdown: reboot` works well since AMT detaches or can switch boot device), and bumping Ubuntu versions.

## Left to the Builder

- Exact CLI option parsing details, help output, and whether existing `--output` files are overwritten by default or via `--force`.
- Exact implementation of `grub.cfg` patching (e.g., small inline Python or awk script) so it handles variations across Ubuntu 24.04 / 26.04+ `grub.cfg` layouts reliably.
- Exact `SHA256SUMS` parsing/verification implementation and curl retry/progress flags.
- Exact automated verification/test suite (e.g., ShellCheck linting, `--validate-only` tests against valid/invalid/placeholder configs, and a fast synthetic `xorriso` ISO repack test that doesn't require downloading a 2.5 GB Ubuntu ISO).
- Exact copy and structure of root `AGENTS.md`, root `README.md`, and `ubuntu-autoinstall-iso/README.md`.
