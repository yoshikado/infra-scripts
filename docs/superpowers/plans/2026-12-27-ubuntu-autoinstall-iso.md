# Repo Foundations & Unattended Ubuntu Server ISO Builder Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Establish repository-wide environment-agnostic conventions (`AGENTS.md`, `.gitignore`, `.gitattributes`, root `README.md`) and build a containerized, reusable `xorriso`-based tool (`ubuntu-autoinstall-iso/`) that creates a bootable unattended Ubuntu Server installer ISO.

**Architecture:** The repo organizes each standalone infrastructure tool in its own top-level directory, committing `*.example.*` templates while gitignoring local configs and build outputs. `ubuntu-autoinstall-iso/build.sh` orchestrates ISO acquisition/SHA256 verification and hybrid BIOS+UEFI ISO repacking via `xorriso -boot_image any replay`, delegating YAML/placeholder validation, `SHA256SUMS` parsing, and `grub.cfg` patching to a focused Python helper (`lib/helpers.py`) packaged together inside a lightweight Debian/Ubuntu `Dockerfile`.

**Tech Stack:** Bash (`set -euo pipefail`), `xorriso`, `curl`, Python 3 + PyYAML (`python3-yaml`, `unittest`), Docker/Podman, Ubuntu Subiquity `autoinstall` v1.

**Spec:** [2026-12-27-ubuntu-autoinstall-iso-design.md](../../specs/2026-12-27-ubuntu-autoinstall-iso-design.md)

## Global Constraints

- Zero hardcoded environment-specific data (site IPs, host-specific hostnames, real SSH keys, password hashes, machine-specific paths) committed to git.
- Commit `*.example.*` templates; gitignore `*.iso`, `cache/`, `out/`, `user-data.yaml`, `meta-data`, `.env`, and `*.local.*`.
- Enforce LF line endings via `.gitattributes` for `*.sh`, `Dockerfile`, `*.yaml`, `*.yml`, and `*.py` so builds work smoothly from Windows hosts.
- Target hardware baseline (`1x 128 GB NVMe + 1x 256 GB NVMe`, no RAID, no encryption): default example targets `storage.layout` `name: lvm`, `sizing-policy: all`, `match: { size: smallest }`, leaving non-matched drives untouched.
- Output ISO must preserve upstream hybrid Legacy BIOS + UEFI boot structure via `xorriso -boot_image any replay` (no hardcoded sector offsets or pinned single Ubuntu point release).
- GRUB defaults to `Autoinstall Ubuntu Server` after a configurable countdown (default `5` seconds), keeping upstream interactive entries below it as fallback.
- Fail fast on invalid YAML, missing `#cloud-config` / `autoinstall.version`, or unedited `REPLACE_ME` placeholders.
- Container image (`Dockerfile`) includes `bash`, `xorriso`, `curl`, `ca-certificates`, `python3`, `python3-yaml`, `coreutils`, and `openssl`, with `WORKDIR /work` and `ENTRYPOINT ["/usr/local/bin/build.sh"]`.

## Review Focus

1. **CRLF line endings in user-edited `user-data.yaml` (Windows host):** Editing `user-data.yaml` on Windows can introduce `\r\n`, breaking `#cloud-config` detection or commands inside the ISO. Validator must accept CRLF input without false errors, and `build.sh` must stage LF-normalized copies of `user-data` and `meta-data` before `xorriso -map`. *(Pinned in Task 2 & Task 3.)*
2. **Existing `--output` file collision with `xorriso`:** `xorriso -outdev` fails or appends a multisession track if the target file already exists. `build.sh` must refuse to overwrite an existing `--output` file with a clear error unless `--force` is passed, and write via a temp file + atomic `mv` so failed builds never leave a corrupt ISO. *(Pinned in Task 3.)*
3. **Upstream `grub.cfg` format variations & semicolon escaping:** Ubuntu 24.04 / 26.04 `grub.cfg` files may differ in `set timeout=` / `set default=` placement, and an unescaped `;` in `ds=nocloud;s=/cdrom/nocloud/` breaks GRUB parsing. `patch_grub_cfg` must handle existing or missing `set timeout=` / `set default=`, insert `Autoinstall Ubuntu Server` as the first `menuentry` with `ds=nocloud\;s=/cdrom/nocloud/`, preserve all original entries, and fail if no `menuentry` exists. *(Pinned in Task 2.)*
4. **Placeholder `REPLACE_ME` leakage vs. instructional comments & invalid CLI timeout:** Active YAML fields containing `REPLACE_ME` must fail validation even if only one placeholder was left unedited, while instructional comments mentioning `REPLACE_ME` must not trigger false positives; `--grub-timeout` must reject non-integer or negative values. *(Pinned in Task 2 & Task 3.)*
5. **Truncated cached downloads or multi-entry `SHA256SUMS`:** Interrupted downloads must never masquerade as valid cached ISOs, and `SHA256SUMS` contains multiple architectures/flavors. Downloads must write to `<file>.part` before renaming, and `parse_sha256sums` must match the exact target filename (handling both `  ` and ` *` sha256sum formats) and fail clearly on missing/mismatched checksums. *(Pinned in Task 2 & Task 3.)*

---

## File Structure

- `AGENTS.md` — Repo-wide rules for humans and AI agents (module layout, environment-agnostic policy, example-vs-local config convention, portability, validation bar).
- `.gitignore` — Excludes ISOs, caches, build outputs, local configs, and secrets.
- `.gitattributes` — Enforces LF line endings for scripts, YAML, Python, and Dockerfiles across Windows/Linux/macOS.
- `README.md` — Root overview and index of available tools.
- `ubuntu-autoinstall-iso/user-data.example.yaml` — Documented Ubuntu Subiquity `autoinstall` v1 template for a minimal, Ansible-ready server targeting the smallest disk.
- `ubuntu-autoinstall-iso/lib/helpers.py` — Focused Python module + CLI (`validate`, `patch-grub`, `sha256-lookup`, `normalize-lf`) used by `build.sh`.
- `ubuntu-autoinstall-iso/tests/test_helpers.py` — `unittest` suite testing `lib/helpers.py` and validating `user-data.example.yaml`.
- `ubuntu-autoinstall-iso/build.sh` — Bash CLI orchestrating downloads, checksums, validation, GRUB extraction/patching, and `xorriso` ISO repacking.
- `ubuntu-autoinstall-iso/tests/test_build.sh` — End-to-end test suite exercising `build.sh` CLI behavior, error guards, and a synthetic `xorriso` ISO repack round-trip.
- `ubuntu-autoinstall-iso/Dockerfile` — Portable container wrapper running `build.sh` with all required dependencies.
- `ubuntu-autoinstall-iso/README.md` — Cross-platform usage guide (Docker/Podman, Linux/WSL2, USB flashing, Intel AMT IDER notes, customization, Ubuntu upgrades).

---

### Task 1: Repository Foundations (`AGENTS.md`, `.gitignore`, `.gitattributes`, `README.md`)

**Files:**
- Create: `AGENTS.md`
- Create: `.gitignore`
- Create: `.gitattributes`
- Modify: `README.md`

**Interfaces:**
- Consumes: none
- Produces: Repo-wide conventions (`AGENTS.md`), ignore rules (`.gitignore` ignoring `*.iso`, `cache/`, `out/`, `user-data.yaml`, `meta-data`, `.env`, `*.local.*`), LF enforcement (`.gitattributes`).

- [ ] **Step 1: Verify `.gitignore` does not yet ignore target local files**

Run: `git check-ignore ubuntu-autoinstall-iso/user-data.yaml out/test.iso cache/base.iso .env`
Expected: Exits non-zero with no matched paths.

- [ ] **Step 2: Create `.gitignore` and `.gitattributes`**

In `.gitignore`, ignore:
- `*.iso`, `*.iso.part`
- `cache/`, `out/`
- `user-data.yaml`, `meta-data`
- `.env`, `.env.*`, `*.local.*`
- `__pycache__/`, `*.pyc`, `.DS_Store`, `Thumbs.db`

Ensure `*.example.*` (including `user-data.example.yaml`) is NOT ignored.

In `.gitattributes`, set `* text=auto` and force `text eol=lf` for `*.sh`, `*.py`, `*.yaml`, `*.yml`, `Dockerfile`, and `*.cfg`.

- [ ] **Step 3: Verify `.gitignore` rules match every secret/artifact path and allow examples**

Run:
```bash
git check-ignore -v ubuntu-autoinstall-iso/user-data.yaml ubuntu-autoinstall-iso/meta-data ubuntu-autoinstall-iso/out/x.iso ubuntu-autoinstall-iso/cache/x.iso .env foo.local.yaml
git check-ignore ubuntu-autoinstall-iso/user-data.example.yaml
```
Expected: First command exits `0` listing all 6 paths; second command exits `1` (not ignored).

- [ ] **Step 4: Write `AGENTS.md` and update root `README.md`**

In `AGENTS.md`, codify the spec's repo conventions concisely:
- One top-level directory per standalone tool/module, each with its own `README.md`.
- Strictly environment-agnostic code: never commit site IPs, host-specific hostnames, real SSH keys, password hashes, or host-specific paths.
- Config convention: commit well-documented `*.example.*` templates; keep local overrides (`user-data.yaml`, `.env`, `*.local.*`) and artifacts (`out/`, `cache/`, `*.iso`) gitignored.
- Portability: prefer containerized wrappers (`Dockerfile`) or standard POSIX/Linux tooling with LF line endings so tools run across Windows, macOS, and Linux.
- Quality bar: `set -euo pipefail` in Bash scripts, ShellCheck-clean, fail-fast input validation, and reproducible verification commands.

In `README.md`, describe the repo's purpose, key conventions (linking to `AGENTS.md`), and add a module table linking to `ubuntu-autoinstall-iso/`.

- [ ] **Step 5: Commit**

```bash
git add AGENTS.md .gitignore .gitattributes README.md
git commit -m "chore: add repo conventions, AGENTS.md, and git hygiene config"
```

---

### Task 2: Autoinstall Template & Python Helper Module

**Files:**
- Create: `ubuntu-autoinstall-iso/user-data.example.yaml`
- Create: `ubuntu-autoinstall-iso/lib/helpers.py`
- Test: `ubuntu-autoinstall-iso/tests/test_helpers.py`

**Interfaces:**
- Consumes: Python 3 stdlib + `yaml` (`PyYAML`).
- Produces:
  - Python functions in `ubuntu-autoinstall-iso/lib/helpers.py`:
    - `validate_user_data(path: str) -> None` (raises `ValueError` with actionable message on failure)
    - `patch_grub_cfg(content: str, timeout: int) -> str` (raises `ValueError` if `timeout < 0` or no `menuentry` found)
    - `parse_sha256sums(content: str, filename: str) -> str` (returns 64-char hex digest or raises `ValueError`)
    - `normalize_lf(src_path: str, dst_path: str) -> None` (writes LF-only copy)
  - CLI entrypoint `python3 lib/helpers.py <subcommand>`:
    - `validate <user-data-path>` (exits 0 on valid, non-zero with error on stderr on invalid)
    - `patch-grub <input-grub-cfg> <output-grub-cfg> <timeout>`
    - `sha256-lookup <sha256sums-path> <filename>` (prints 64-char hex hash to stdout)
    - `normalize-lf <src-path> <dst-path>`
  - Template file `ubuntu-autoinstall-iso/user-data.example.yaml` containing `#cloud-config`, `autoinstall.version: 1`, `REPLACE_ME` placeholders for password hash and SSH authorized key, `storage.layout` (`lvm`, `sizing-policy: all`, `match: { size: smallest }`), DHCP Ethernet networking, SSH (`install-server: true`, `allow-pw: false`), commented passwordless `sudo` `late-commands`, and `shutdown: reboot` (with `poweroff` comment).

- [ ] **Step 1: Write failing tests in `ubuntu-autoinstall-iso/tests/test_helpers.py`**

Create `unittest.TestCase` classes covering:
- `test_validate_valid_lf_and_crlf`: Valid `#cloud-config` YAML with `autoinstall: { version: 1 }` passes with both `\n` and `\r\n` line endings (Review Focus #1).
- `test_validate_missing_cloud_config_header`: Raises `ValueError` mentioning `#cloud-config`.
- `test_validate_invalid_yaml`: Raises `ValueError` on malformed YAML.
- `test_validate_missing_or_wrong_autoinstall_version`: Raises `ValueError` if `autoinstall` key missing or `version != 1`.
- `test_validate_rejects_active_placeholder_but_allows_comment`: Active value containing `REPLACE_ME` (including nested list/dict values like `ssh.authorized-keys`) raises `ValueError` mentioning `REPLACE_ME`; a comment line mentioning `REPLACE_ME` passes (Review Focus #4).
- `test_example_template_fails_unedited_and_passes_when_filled`: Reads `ubuntu-autoinstall-iso/user-data.example.yaml`; verifies unmodified file fails `validate_user_data` due to `REPLACE_ME`, and replacing `REPLACE_ME` values passes `validate_user_data` and parses `storage.layout` as `{"name": "lvm", "sizing-policy": "all", "match": {"size": "smallest"}}`, `ssh.install-server is True`, `ssh.allow-pw is False`, `shutdown == "reboot"`.
- `test_patch_grub_with_existing_timeout_and_without`: Given Ubuntu-style `grub.cfg` both with and without `set timeout=30` / `set default=0`, `patch_grub_cfg(cfg, 5)` sets `set timeout=5` and `set default=0`, places `menuentry "Autoinstall Ubuntu Server"` *before* the original `menuentry`, includes exact kernel line `linux /casper/vmlinuz quiet autoinstall ds=nocloud\;s=/cdrom/nocloud/ ---` and `initrd /casper/initrd`, and preserves original menu entries verbatim below it (Review Focus #3).
- `test_patch_grub_rejects_missing_menuentry_or_negative_timeout`: Raises `ValueError` when no `menuentry` is present or `timeout < 0`.
- `test_parse_sha256sums_handles_standard_and_binary_marker`: Matches exact filename in both `<hash>  file.iso` and `<hash> *file.iso` lines across multi-entry `SHA256SUMS`, ignores partial filename matches, and raises `ValueError` when missing (Review Focus #5).
- `test_normalize_lf_strips_cr`: Converts `\r\n` file to `\n`-only output preserving content (Review Focus #1).

- [ ] **Step 2: Run unit tests to verify they fail**

Run: `python3 -m unittest discover -s ubuntu-autoinstall-iso/tests -v`
Expected: FAIL (`ModuleNotFoundError` for `helpers` and missing `user-data.example.yaml`).

- [ ] **Step 3: Create `ubuntu-autoinstall-iso/user-data.example.yaml`**

Write a clean, well-commented Ubuntu Subiquity `#cloud-config` file with:
- `autoinstall.version: 1`
- `locale: en_US.UTF-8` and `keyboard: { layout: us }` (commented note on changing)
- `identity`: `hostname: ubuntu-server`, `username: admin` (or `ubuntu`), `password: "REPLACE_ME_PASSWORD_HASH"` with comment showing `openssl passwd -6`
- `ssh`: `install-server: true`, `allow-pw: false`, `authorized-keys: ["REPLACE_ME_SSH_PUBLIC_KEY"]`
- `storage.layout`: `name: lvm`, `sizing-policy: all`, `match: { size: smallest }` with comments documenting `largest`, `direct`, and `serial`/`model` overrides and noting that Subiquity ignores install media and leaves other disks untouched
- `network`: Netplan v2 matching Ethernet interfaces (`match: { name: "en*" }` and `"eth*"`) with `dhcp4: true`
- `packages`: minimal list (`python3`, `ca-certificates`, `curl`) with comment on adding more
- Commented `late-commands` snippet granting passwordless `sudo` for Ansible
- `shutdown: reboot` with comment explaining `poweroff` for physical USB installs

- [ ] **Step 4: Implement `ubuntu-autoinstall-iso/lib/helpers.py`**

Implement `validate_user_data`, `patch_grub_cfg`, `parse_sha256sums`, `normalize_lf`, and the `argparse` CLI (`validate`, `patch-grub`, `sha256-lookup`, `normalize-lf`).
- In `validate_user_data`: read text stripping `\r\n` for first-line `#cloud-config` check; parse with `yaml.safe_load`; walk parsed YAML values recursively to detect any string containing `REPLACE_ME` (so comments never cause false positives).
- In `patch_grub_cfg`: verify `timeout >= 0` and presence of `menuentry`; replace any existing `set timeout=...` / `set default=...` or prepend them if absent; insert the `Autoinstall Ubuntu Server` `menuentry` immediately before the first existing `menuentry`.

- [ ] **Step 5: Run unit tests to verify they pass**

Run: `python3 -m unittest discover -s ubuntu-autoinstall-iso/tests -v`
Expected: All tests PASS.

- [ ] **Step 6: Commit**

```bash
git add ubuntu-autoinstall-iso/user-data.example.yaml ubuntu-autoinstall-iso/lib/helpers.py ubuntu-autoinstall-iso/tests/test_helpers.py
git commit -m "feat(ubuntu-autoinstall-iso): add autoinstall template and helper module"
```

---

### Task 3: ISO Builder Script (`ubuntu-autoinstall-iso/build.sh` & Tests)

**Files:**
- Create: `ubuntu-autoinstall-iso/build.sh`
- Test: `ubuntu-autoinstall-iso/tests/test_build.sh`

**Interfaces:**
- Consumes: `ubuntu-autoinstall-iso/lib/helpers.py` CLI (`validate`, `patch-grub`, `sha256-lookup`, `normalize-lf`), `xorriso`, `curl`, `sha256sum`, `python3`.
- Produces: Executable `ubuntu-autoinstall-iso/build.sh` CLI supporting:
  - `--iso <path>` | `--version <ver>` | `--iso-url <url>`
  - `--sha256 <hash>` | `--skip-verify`
  - `--user-data <path>` (default `./user-data.yaml`)
  - `--meta-data <path>` (optional; empty file auto-generated if omitted)
  - `--output <path>` (default `./out/<base-name>-autoinstall.iso`)
  - `--cache-dir <dir>` (default `./cache`)
  - `--grub-timeout <seconds>` (default `5`; non-negative integer)
  - `--force` (allow overwriting existing `--output`)
  - `--validate-only` (validate `user-data` and exit without requiring an ISO)
  - `-h` / `--help`

- [ ] **Step 1: Write failing end-to-end tests in `ubuntu-autoinstall-iso/tests/test_build.sh`**

Write a `set -euo pipefail` Bash test script covering:
- `test_help_flag`: `build.sh --help` exits 0 and prints usage with key flags.
- `test_validate_only_pass_and_fail`: `--validate-only --user-data <valid>` exits 0; `--validate-only --user-data user-data.example.yaml` exits non-zero mentioning `REPLACE_ME`.
- `test_invalid_grub_timeout`: `--grub-timeout -1` and `--grub-timeout abc` exit non-zero with clear error (Review Focus #4).
- `test_mutually_exclusive_or_missing_iso_source`: Running without `--iso`, `--version`, or `--iso-url` (when not `--validate-only`) exits non-zero; passing both `--iso` and `--version` exits non-zero.
- `test_output_collision_requires_force`: Pre-creating `--output` causes `build.sh` to exit non-zero mentioning `--force` without modifying the existing file; re-running with `--force` succeeds and replaces it (Review Focus #2).
- `test_synthetic_iso_repack_and_crlf_normalization`: Creates a tiny synthetic source ISO via `xorriso -as mkisofs` containing `/boot/grub/grub.cfg` (with a dummy `menuentry "Try or Install Ubuntu Server"`), runs `build.sh --iso <src.iso> --user-data <crlf-valid.yaml> --output <out.iso> --grub-timeout 3`, then inspects `<out.iso>` via `xorriso -osirrox on` to assert:
  1. `/nocloud/user-data` exists and has zero `\r` bytes (Review Focus #1).
  2. `/nocloud/meta-data` exists.
  3. `/boot/grub/grub.cfg` contains `set timeout=3`, `menuentry "Autoinstall Ubuntu Server"`, `ds=nocloud\;s=/cdrom/nocloud/`, and still contains `Try or Install Ubuntu Server`.
- `test_iso_url_local_file_with_sha256_verify_and_mismatch`: Uses a `file://` URL pointing to the synthetic ISO to test `--iso-url` + `--sha256 <good>` (passes, leaves no `.part` file in cache) and `--sha256 <bad>` (fails cleanly with checksum mismatch) (Review Focus #5).

- [ ] **Step 2: Run `test_build.sh` to verify it fails**

Run: `bash ubuntu-autoinstall-iso/tests/test_build.sh`
Expected: FAIL (`build.sh: No such file or directory`).

- [ ] **Step 3: Implement `ubuntu-autoinstall-iso/build.sh`**

Implement `ubuntu-autoinstall-iso/build.sh` with `#!/usr/bin/env bash` and `set -euo pipefail`:
- Resolve script dir safely (`SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"`) so symlinks (e.g., `/usr/local/bin/build.sh` inside Docker) still locate `lib/helpers.py`.
- Parse and validate all CLI flags (including integer check on `--grub-timeout` and mutually-exclusive source checks).
- Run `python3 "$HELPERS" validate "$USER_DATA"` first; if `--validate-only`, exit 0.
- Enforce existing `--output` guard before work (`--force` required to overwrite); create output parent directory (`mkdir -p`).
- Acquire source ISO:
  - `--iso`: verify file exists.
  - `--version`: compute `major.minor` (e.g., `24.04` from `24.04.4`), target `ubuntu-<ver>-live-server-amd64.iso` and `https://releases.ubuntu.com/<major.minor>/SHA256SUMS`; download into `<cache-dir>/<file>.part` via `curl -fSL --retry 3`, atomically rename on success, look up expected digest via `helpers.py sha256-lookup`, and verify `sha256sum` every run (so corrupted cache files fail fast).
  - `--iso-url`: download into `<cache-dir>/<basename>.part`, verify `--sha256` unless `--skip-verify` is explicitly set (fail if neither `--sha256` nor `--skip-verify` is provided so unverified downloads are never silent).
- Create `TMP_DIR` with `trap 'rm -rf "$TMP_DIR"' EXIT`:
  - Stage LF-normalized `user-data` and `meta-data` via `helpers.py normalize-lf` (creating empty `meta-data` if `--meta-data` omitted).
  - Extract `/boot/grub/grub.cfg` via `xorriso -osirrox on -indev "$SRC_ISO" -extract /boot/grub/grub.cfg "$TMP_DIR/grub.orig.cfg"`.
  - Patch via `helpers.py patch-grub "$TMP_DIR/grub.orig.cfg" "$TMP_DIR/grub.patched.cfg" "$GRUB_TIMEOUT"`.
  - Repack to `TMP_OUT="${OUTPUT}.tmp.$$"` (same directory as `$OUTPUT` for same-filesystem atomic `mv`, cleaned up in the `EXIT` trap) via:
    `xorriso -indev "$SRC_ISO" -outdev "$TMP_OUT" -boot_image any replay -map "$TMP_DIR/user-data" /nocloud/user-data -map "$TMP_DIR/meta-data" /nocloud/meta-data -map "$TMP_DIR/grub.patched.cfg" /boot/grub/grub.cfg`
  - Atomically `mv -f "$TMP_OUT" "$OUTPUT"`.

- [ ] **Step 4: Run syntax check, ShellCheck (if available), and `test_build.sh`**

Run:
```bash
bash -n ubuntu-autoinstall-iso/build.sh
bash ubuntu-autoinstall-iso/tests/test_build.sh
```
Expected: All syntax checks and tests PASS. *(Note: On Windows hosts without native `xorriso`/`bash`, execute Step 4 inside the Task 4 Docker container right after creating `Dockerfile` so every command runs cleanly against real `xorriso`.)*

- [ ] **Step 5: Commit**

```bash
git add ubuntu-autoinstall-iso/build.sh ubuntu-autoinstall-iso/tests/test_build.sh
git commit -m "feat(ubuntu-autoinstall-iso): implement xorriso ISO builder and tests"
```

---

### Task 4: Container Wrapper (`Dockerfile`) & Documentation (`ubuntu-autoinstall-iso/README.md`)

**Files:**
- Create: `ubuntu-autoinstall-iso/Dockerfile`
- Create: `ubuntu-autoinstall-iso/README.md`

**Interfaces:**
- Consumes: `ubuntu-autoinstall-iso/build.sh`, `ubuntu-autoinstall-iso/lib/helpers.py`, `ubuntu-autoinstall-iso/user-data.example.yaml`.
- Produces: Portable container image `ubuntu-autoinstall-iso` with `ENTRYPOINT ["/usr/local/bin/build.sh"]` and `WORKDIR /work`, plus complete end-user documentation.

- [ ] **Step 1: Create `ubuntu-autoinstall-iso/Dockerfile`**

Base on `debian:bookworm-slim` (or `ubuntu:24.04`), install `bash`, `xorriso`, `curl`, `ca-certificates`, `python3`, `python3-yaml`, `coreutils`, `openssl` (cleaning apt lists), copy `build.sh` and `lib/helpers.py` into `/usr/local/lib/ubuntu-autoinstall-iso/`, `chmod +x` `build.sh`, symlink `/usr/local/bin/build.sh -> /usr/local/lib/ubuntu-autoinstall-iso/build.sh`, set `WORKDIR /work`, and set `ENTRYPOINT ["/usr/local/bin/build.sh"]`.

- [ ] **Step 2: Build container image and run full verification suite inside it**

Run:
```bash
docker build -t ubuntu-autoinstall-iso ubuntu-autoinstall-iso/
docker run --rm --entrypoint bash -v "$PWD/ubuntu-autoinstall-iso:/src:ro" ubuntu-autoinstall-iso -c "python3 -m unittest discover -s /src/tests -v && bash /src/tests/test_build.sh"
docker run --rm ubuntu-autoinstall-iso --help
```
Expected: Docker build succeeds, all Python unit tests and `test_build.sh` synthetic `xorriso` repack tests PASS, and `--help` prints usage. *(Also run `shellcheck ubuntu-autoinstall-iso/build.sh ubuntu-autoinstall-iso/tests/test_build.sh` if `shellcheck` is available or via `koalaman/shellcheck` container.)*

- [ ] **Step 3: Write `ubuntu-autoinstall-iso/README.md`**

Document concisely:
- Overview & prerequisites (Docker/Podman on Windows/macOS/Linux, or native Linux/WSL2 packages).
- Quickstart:
  1. Copy `user-data.example.yaml` to `user-data.yaml` (gitignored).
  2. Generate a SHA-512 password hash (`openssl passwd -6`, including a `docker run` one-liner for Windows users without local `openssl`).
  3. Paste SSH public key and password hash into `user-data.yaml`.
  4. Validate (`--validate-only`) and build with `--version <ubuntu-version>` or `--iso <path>` (examples for both PowerShell and Bash).
- Customizing storage matching (128 GB + 256 GB NVMe default `size: smallest` / `sizing-policy: all`, and switching to `largest`, `direct`, or `serial`/`model`).
- Deploying the ISO:
  - Flashing to USB (Rufus/dd/Ventoy) and note on switching `shutdown: reboot` to `poweroff` if desired.
  - Intel AMT IDER remote mount notes (hybrid ISO compatibility, expected 20–40 min transfer time over LAN due to AMT bandwidth limits, short GRUB countdown for zero-touch boot).
- Upgrading Ubuntu versions or evolving `user-data.yaml` over time.
- Running the automated tests.

- [ ] **Step 4: Commit**

```bash
git add ubuntu-autoinstall-iso/Dockerfile ubuntu-autoinstall-iso/README.md
git commit -m "feat(ubuntu-autoinstall-iso): add Dockerfile wrapper and documentation"
```
