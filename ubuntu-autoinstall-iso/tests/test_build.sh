#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MODULE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
BUILD_SH="$MODULE_DIR/build.sh"

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

PASS_COUNT=0

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

pass() {
  PASS_COUNT=$((PASS_COUNT + 1))
  echo "PASS: $1"
}

assert_contains() {
  local haystack="$1"
  local needle="$2"
  local msg="$3"
  if [[ "$haystack" != *"$needle"* ]]; then
    fail "$msg (expected to contain: $needle; got: $haystack)"
  fi
}

# Create a valid LF user-data file and a CRLF copy
VALID_LF="$TMP_ROOT/user-data-lf.yaml"
cat > "$VALID_LF" <<'EOF'
#cloud-config
# Reminder: replace REPLACE_ME tokens in your own config.
autoinstall:
  version: 1
  identity:
    hostname: ubuntu-server
    username: admin
    password: "$6$salt$hashedpasswordvalue"
  ssh:
    install-server: true
    allow-pw: false
    authorized-keys:
      - "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITestKey user@host"
  storage:
    layout:
      name: lvm
      sizing-policy: all
      match:
        size: smallest
  shutdown: reboot
EOF

VALID_CRLF="$TMP_ROOT/user-data-crlf.yaml"
python3 -c '
import pathlib, sys
data = pathlib.Path(sys.argv[1]).read_bytes().replace(b"\n", b"\r\n")
pathlib.Path(sys.argv[2]).write_bytes(data)
' "$VALID_LF" "$VALID_CRLF"

# 1. --help exits 0 and prints usage
HELP_OUT="$("$BUILD_SH" --help)"
assert_contains "$HELP_OUT" "--iso" "help should mention --iso"
assert_contains "$HELP_OUT" "--version" "help should mention --version"
assert_contains "$HELP_OUT" "--validate-only" "help should mention --validate-only"
pass "test_help_flag"

# 2. --validate-only passes on valid YAML and fails on unedited example template
"$BUILD_SH" --validate-only --user-data "$VALID_LF" >/dev/null
set +e
EXAMPLE_ERR="$("$BUILD_SH" --validate-only --user-data "$MODULE_DIR/user-data.example.yaml" 2>&1)"
EXAMPLE_RC=$?
set -e
[[ "$EXAMPLE_RC" -ne 0 ]] || fail "unedited example template should fail validation"
assert_contains "$EXAMPLE_ERR" "REPLACE_ME" "validation error should mention REPLACE_ME"
pass "test_validate_only_pass_and_fail"

# 3. Invalid --grub-timeout values are rejected
for bad_timeout in -1 abc ""; do
  set +e
  "$BUILD_SH" --validate-only --user-data "$VALID_LF" --grub-timeout "$bad_timeout" >/dev/null 2>&1
  rc=$?
  set -e
  [[ "$rc" -ne 0 ]] || fail "grub-timeout '$bad_timeout' should fail"
done
pass "test_invalid_grub_timeout"

# 4. Missing or mutually exclusive ISO sources fail cleanly
set +e
"$BUILD_SH" --user-data "$VALID_LF" >/dev/null 2>&1
rc_missing=$?
"$BUILD_SH" --iso "$TMP_ROOT/a.iso" --version 24.04.4 --user-data "$VALID_LF" >/dev/null 2>&1
rc_both=$?
set -e
[[ "$rc_missing" -ne 0 ]] || fail "missing ISO source should fail"
[[ "$rc_both" -ne 0 ]] || fail "multiple ISO sources should fail"
pass "test_mutually_exclusive_or_missing_iso_source"

# Build a tiny synthetic source ISO containing /boot/grub/grub.cfg
SYNTH_TREE="$TMP_ROOT/synth-tree"
mkdir -p "$SYNTH_TREE/boot/grub"
cat > "$SYNTH_TREE/boot/grub/grub.cfg" <<'EOF'
set timeout=30
menuentry "Try or Install Ubuntu Server" {
	set gfxpayload=keep
	linux	/casper/vmlinuz  ---
	initrd	/casper/initrd
}
EOF

SYNTH_ISO="$TMP_ROOT/ubuntu-24.04.4-live-server-amd64.iso"
xorriso -as mkisofs -r -V "SYNTH_UBUNTU" -o "$SYNTH_ISO" "$SYNTH_TREE" >/dev/null 2>&1

# 5. Synthetic ISO repack + CRLF normalization + GRUB patching verification
OUT_ISO="$TMP_ROOT/out/custom.iso"
"$BUILD_SH" \
  --iso "$SYNTH_ISO" \
  --user-data "$VALID_CRLF" \
  --output "$OUT_ISO" \
  --grub-timeout 3 >/dev/null

[[ -f "$OUT_ISO" ]] || fail "output ISO was not created"

EXTRACT_DIR="$TMP_ROOT/extracted"
mkdir -p "$EXTRACT_DIR"
xorriso -osirrox on -indev "$OUT_ISO" \
  -extract /nocloud/user-data "$EXTRACT_DIR/user-data" \
  -extract /nocloud/meta-data "$EXTRACT_DIR/meta-data" \
  -extract /boot/grub/grub.cfg "$EXTRACT_DIR/grub.cfg" >/dev/null 2>&1

[[ -f "$EXTRACT_DIR/user-data" ]] || fail "/nocloud/user-data missing from ISO"
[[ -f "$EXTRACT_DIR/meta-data" ]] || fail "/nocloud/meta-data missing from ISO"

python3 -c '
import pathlib, sys
data = pathlib.Path(sys.argv[1]).read_bytes()
assert b"\r" not in data, "CR byte found in /nocloud/user-data"
' "$EXTRACT_DIR/user-data"

EXTRACTED_GRUB="$(cat "$EXTRACT_DIR/grub.cfg")"
assert_contains "$EXTRACTED_GRUB" "set timeout=3" "grub.cfg should have timeout=3"
assert_contains "$EXTRACTED_GRUB" 'menuentry "Autoinstall Ubuntu Server"' "grub.cfg should have autoinstall menuentry"
assert_contains "$EXTRACTED_GRUB" 'ds=nocloud\;s=/cdrom/nocloud/' "grub.cfg should escape semicolon in ds=nocloud"
assert_contains "$EXTRACTED_GRUB" 'menuentry "Try or Install Ubuntu Server"' "grub.cfg should preserve upstream menuentry"
pass "test_synthetic_iso_repack_and_crlf_normalization"

# 6. Existing --output collision requires --force
SENTINEL_ISO="$TMP_ROOT/existing.iso"
printf 'KEEP_ME' > "$SENTINEL_ISO"
set +e
COLLIDE_ERR="$("$BUILD_SH" --iso "$SYNTH_ISO" --user-data "$VALID_LF" --output "$SENTINEL_ISO" 2>&1)"
COLLIDE_RC=$?
set -e
[[ "$COLLIDE_RC" -ne 0 ]] || fail "existing output without --force should fail"
assert_contains "$COLLIDE_ERR" "--force" "collision error should mention --force"
[[ "$(cat "$SENTINEL_ISO")" == "KEEP_ME" ]] || fail "existing output was modified without --force"

"$BUILD_SH" --iso "$SYNTH_ISO" --user-data "$VALID_LF" --output "$SENTINEL_ISO" --force >/dev/null
[[ "$(head -c 7 "$SENTINEL_ISO")" != "KEEP_ME" ]] || fail "--force did not replace existing output"
pass "test_output_collision_requires_force"

# 7. --iso-url with file:// URL: missing verification fails, bad sha256 fails, good sha256 succeeds
CACHE_DIR="$TMP_ROOT/cache"
GOOD_SHA="$(sha256sum "$SYNTH_ISO" | awk '{print $1}')"
BAD_SHA="0000000000000000000000000000000000000000000000000000000000000000"

set +e
"$BUILD_SH" --iso-url "file://$SYNTH_ISO" --user-data "$VALID_LF" --cache-dir "$CACHE_DIR" --output "$TMP_ROOT/url-noverify.iso" >/dev/null 2>&1
rc_noverify=$?
"$BUILD_SH" --iso-url "file://$SYNTH_ISO" --sha256 "$BAD_SHA" --user-data "$VALID_LF" --cache-dir "$CACHE_DIR" --output "$TMP_ROOT/url-bad.iso" >/dev/null 2>&1
rc_badsha=$?
set -e
[[ "$rc_noverify" -ne 0 ]] || fail "--iso-url without --sha256 or --skip-verify should fail"
[[ "$rc_badsha" -ne 0 ]] || fail "--iso-url with mismatched --sha256 should fail"

"$BUILD_SH" \
  --iso-url "file://$SYNTH_ISO" \
  --sha256 "$GOOD_SHA" \
  --user-data "$VALID_LF" \
  --cache-dir "$CACHE_DIR" \
  --output "$TMP_ROOT/url-good.iso" >/dev/null

[[ -f "$TMP_ROOT/url-good.iso" ]] || fail "URL-sourced ISO build did not produce output"
if find "$CACHE_DIR" -name '*.part' | grep -q .; then
  fail "leftover .part file found in cache directory"
fi
pass "test_iso_url_local_file_with_sha256_verify_and_mismatch"

echo "All $PASS_COUNT build.sh tests passed."
