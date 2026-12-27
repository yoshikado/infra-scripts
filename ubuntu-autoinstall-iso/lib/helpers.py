#!/usr/bin/env python3
"""Helper utilities for ubuntu-autoinstall-iso/build.sh.

Provides validation of Subiquity autoinstall user-data YAML, GRUB config
patching, SHA256SUMS lookup, and LF line-ending normalization.
"""

from __future__ import annotations

import argparse
import pathlib
import re
import sys
from typing import Any

import yaml

PLACEHOLDER_TOKEN = "REPLACE_ME"

AUTOINSTALL_MENUENTRY = (
    'menuentry "Autoinstall Ubuntu Server" {\n'
    "\tset gfxpayload=keep\n"
    "\tlinux /casper/vmlinuz quiet autoinstall ds=nocloud\\;s=/cdrom/nocloud/ ---\n"
    "\tinitrd /casper/initrd\n"
    "}\n"
)


def _find_placeholders(node: Any, path: str = "") -> list[str]:
    """Return dotted paths for any string values containing PLACEHOLDER_TOKEN."""
    hits: list[str] = []
    if isinstance(node, dict):
        for key, value in node.items():
            child_path = f"{path}.{key}" if path else str(key)
            if isinstance(key, str) and PLACEHOLDER_TOKEN in key:
                hits.append(child_path)
            hits.extend(_find_placeholders(value, child_path))
    elif isinstance(node, list):
        for idx, item in enumerate(node):
            hits.extend(_find_placeholders(item, f"{path}[{idx}]"))
    elif isinstance(node, str):
        if PLACEHOLDER_TOKEN in node:
            hits.append(path or "<root>")
    return hits


def validate_user_data(path: str) -> None:
    """Validate an Ubuntu Subiquity autoinstall user-data YAML file."""
    file_path = pathlib.Path(path)
    if not file_path.is_file():
        raise ValueError(f"user-data file not found: {path}")

    raw_text = file_path.read_text(encoding="utf-8-sig")
    lines = raw_text.splitlines()
    if not lines or lines[0].strip() != "#cloud-config":
        raise ValueError(
            f"{path}: first line must be '#cloud-config' for cloud-init/Subiquity"
        )

    try:
        parsed = yaml.safe_load(raw_text)
    except yaml.YAMLError as exc:
        raise ValueError(f"{path}: invalid YAML syntax: {exc}") from exc

    if not isinstance(parsed, dict):
        raise ValueError(f"{path}: top-level YAML document must be a mapping")

    autoinstall = parsed.get("autoinstall")
    if not isinstance(autoinstall, dict):
        raise ValueError(f"{path}: missing required 'autoinstall' mapping")

    version = autoinstall.get("version")
    if type(version) is not int or version != 1:
        raise ValueError(
            f"{path}: 'autoinstall.version' must be integer 1 (got {version!r})"
        )

    placeholders = _find_placeholders(parsed)
    if placeholders:
        joined = ", ".join(placeholders)
        raise ValueError(
            f"{path}: unedited {PLACEHOLDER_TOKEN} placeholder(s) found at: {joined}"
        )


def patch_grub_cfg(content: str, timeout: int) -> str:
    """Inject the default Autoinstall menuentry and timeout into grub.cfg."""
    if type(timeout) is not int or timeout < 0:
        raise ValueError(f"grub timeout must be a non-negative integer (got {timeout!r})")

    text = content.replace("\r\n", "\n")

    menu_match = re.search(r"(?m)^[ \t]*menuentry\b", text)
    if not menu_match:
        raise ValueError("No 'menuentry' found in grub.cfg; cannot safely patch")

    timeout_re = re.compile(r"(?m)^[ \t]*set[ \t]+timeout=.*$")
    if timeout_re.search(text):
        text = timeout_re.sub(f"set timeout={timeout}", text)
    else:
        text = f"set timeout={timeout}\n{text}"

    default_re = re.compile(r"(?m)^[ \t]*set[ \t]+default=.*$")
    if default_re.search(text):
        text = default_re.sub("set default=0", text)
    else:
        text = f"set default=0\n{text}"

    # Re-locate first menuentry after any prepended set lines
    menu_match = re.search(r"(?m)^[ \t]*menuentry\b", text)
    assert menu_match is not None
    insert_at = menu_match.start()
    return f"{text[:insert_at]}{AUTOINSTALL_MENUENTRY}\n{text[insert_at:]}"


def parse_sha256sums(content: str, filename: str) -> str:
    """Extract the 64-char SHA256 hex digest for an exact filename."""
    line_re = re.compile(r"^([0-9a-fA-F]{64})[ \t]+[*]?(.+)$")
    for raw_line in content.splitlines():
        match = line_re.match(raw_line.strip())
        if not match:
            continue
        digest, name = match.group(1), match.group(2)
        if name == filename:
            return digest.lower()
    raise ValueError(f"Checksum for '{filename}' not found in SHA256SUMS")


def normalize_lf(src_path: str, dst_path: str) -> None:
    """Copy src_path to dst_path stripping optional UTF-8 BOM and converting CRLF to LF."""
    data = pathlib.Path(src_path).read_bytes()
    if data.startswith(b"\xef\xbb\xbf"):
        data = data[3:]
    normalized = data.replace(b"\r\n", b"\n")
    pathlib.Path(dst_path).write_bytes(normalized)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Helpers for ubuntu-autoinstall-iso")
    sub = parser.add_subparsers(dest="command", required=True)

    p_val = sub.add_parser("validate", help="Validate autoinstall user-data YAML")
    p_val.add_argument("user_data")

    p_grub = sub.add_parser("patch-grub", help="Patch grub.cfg for unattended install")
    p_grub.add_argument("input_cfg")
    p_grub.add_argument("output_cfg")
    p_grub.add_argument("timeout", type=int)

    p_sha = sub.add_parser("sha256-lookup", help="Look up filename digest in SHA256SUMS")
    p_sha.add_argument("sha256sums")
    p_sha.add_argument("filename")

    p_lf = sub.add_parser("normalize-lf", help="Copy file converting CRLF to LF")
    p_lf.add_argument("src")
    p_lf.add_argument("dst")

    args = parser.parse_args(argv)
    try:
        if args.command == "validate":
            validate_user_data(args.user_data)
        elif args.command == "patch-grub":
            src_text = pathlib.Path(args.input_cfg).read_text(encoding="utf-8")
            patched = patch_grub_cfg(src_text, args.timeout)
            pathlib.Path(args.output_cfg).write_text(
                patched, encoding="utf-8", newline="\n"
            )
        elif args.command == "sha256-lookup":
            sums_text = pathlib.Path(args.sha256sums).read_text(encoding="utf-8")
            print(parse_sha256sums(sums_text, args.filename))
        elif args.command == "normalize-lf":
            normalize_lf(args.src, args.dst)
    except (ValueError, OSError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
