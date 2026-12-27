# AGENTS.md

Guidelines for humans and AI agents contributing to `infra-scripts`.

## Core Principle: Environment-Agnostic Reusability

Everything committed to this repository must be reusable across environments:

- **Never commit environment-specific data:** no real site IPs, host-specific hostnames, SSH keys, password hashes, credentials, or machine-specific filesystem paths.
- **Separate templates from local config:** commit well-documented `*.example.*` templates (with obvious `REPLACE_ME` placeholders) and keep local overrides (`user-data.yaml`, `meta-data`, `.env`, `*.local.*`) and build artifacts (`out/`, `cache/`, `*.iso`) gitignored.
- **Parameterize everything that varies:** accept CLI flags, config files, or environment variables with safe defaults rather than hardcoding versions, URLs, or hardware device paths (for example, prefer Subiquity `match: { size: smallest }` over `/dev/nvme0n1`).

## Repository Layout

- Put each standalone infrastructure tool or automation module in its own top-level directory (for example, `ubuntu-autoinstall-iso/`, future `ansible/`).
- Every module directory must include a `README.md` explaining prerequisites, configuration, usage, and verification.
- Keep `README.md` at the repository root updated with the module index when adding a new tool.

## Platform & Coding Standards

- **Target platform:** Linux first (extend to macOS/Windows later where needed). Enforce LF line endings via `.gitattributes` so files edited on Windows run cleanly on Linux.
- **Shell scripts:** Use `#!/usr/bin/env bash` and `set -euo pipefail`. Keep scripts ShellCheck-clean and clean up temporary files with `trap`.
- **Fail fast:** Validate inputs, config syntax, required fields, placeholder leakage (`REPLACE_ME`), and download checksums before performing destructive or expensive work.
- **Avoid silent overwrites:** Require an explicit flag (such as `--force`) before overwriting existing build outputs, and write via temporary files + atomic rename where practical.

## Verification

- Every module should include automated tests (for example, Python `unittest` and shell integration tests) that run cleanly on Linux (`ubuntu-latest` in GitHub Actions) without requiring secrets or multi-gigabyte downloads.
- Verify changes with tests and linters before committing.
