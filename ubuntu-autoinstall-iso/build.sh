#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
HELPERS="$SCRIPT_DIR/lib/helpers.py"

ISO_PATH=""
UBUNTU_VERSION=""
ISO_URL=""
EXPECTED_SHA256=""
SKIP_VERIFY=false
USER_DATA="./user-data.yaml"
META_DATA=""
OUTPUT_PATH=""
CACHE_DIR="./cache"
GRUB_TIMEOUT="5"
FORCE=false
VALIDATE_ONLY=false

TMP_DIR=""
TMP_OUT=""

cleanup() {
  if [[ -n "$TMP_DIR" && -d "$TMP_DIR" ]]; then
    rm -rf "$TMP_DIR"
  fi
  if [[ -n "$TMP_OUT" && -f "$TMP_OUT" ]]; then
    rm -f "$TMP_OUT"
  fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

die() {
  echo "ERROR: $*" >&2
  exit 1
}

usage() {
  cat <<'EOF'
Usage: build.sh [OPTIONS]

Build a bootable, unattended Ubuntu Server installer ISO (hybrid BIOS + UEFI)
by injecting a Subiquity autoinstall config and patched grub.cfg into an
official Ubuntu Server ISO using `xorriso -boot_image any replay`.

ISO Source (pick exactly one, unless --validate-only is set):
  --iso <path>            Path to an existing local Ubuntu Server ISO.
  --version <ver>         Ubuntu Server release version (e.g. 24.04.4); downloads
                          from releases.ubuntu.com into --cache-dir and verifies
                          against official SHA256SUMS.
  --iso-url <url>         Custom/mirror ISO URL (requires --sha256 or --skip-verify).

Options:
  --sha256 <hash>         Expected 64-char SHA256 digest (for --iso or --iso-url).
  --skip-verify           Skip SHA256 verification (only allowed with --iso-url).
  --user-data <path>      Autoinstall YAML file (default: ./user-data.yaml).
  --meta-data <path>      Optional cloud-init meta-data file (empty if omitted).
  --output <path>         Output ISO path (default: ./out/<base>-autoinstall.iso).
  --cache-dir <dir>       Cache directory for downloaded ISOs (default: ./cache).
  --grub-timeout <sec>    GRUB menu countdown in seconds (default: 5).
  --force                 Overwrite --output if it already exists.
  --validate-only         Validate --user-data and exit without building an ISO.
  -h, --help              Show this help message and exit.
EOF
}

require_cmd() {
  local cmd="$1"
  local pkg="$2"
  command -v "$cmd" >/dev/null 2>&1 || die "Required command '$cmd' not found. On Ubuntu/Debian install: sudo apt install -y $pkg"
}

verify_sha256() {
  local file_path="$1"
  local expected="$2"
  local actual
  actual="$(sha256sum "$file_path" | awk '{print tolower($1)}')"
  if [[ "$actual" != "${expected,,}" ]]; then
    die "SHA256 mismatch for '$file_path' (expected ${expected,,}, got $actual). Delete the cached file and retry."
  fi
}

download_file() {
  local url="$1"
  local dest="$2"
  local part="${dest}.part"
  mkdir -p "$(dirname "$dest")"
  echo "Downloading $url ..."
  curl -fSL --retry 3 --retry-delay 2 -o "$part" "$url"
  mv -f "$part" "$dest"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --iso)
      [[ $# -ge 2 ]] || die "Option $1 requires a value"
      ISO_PATH="$2"
      shift 2
      ;;
    --version)
      [[ $# -ge 2 ]] || die "Option $1 requires a value"
      UBUNTU_VERSION="$2"
      shift 2
      ;;
    --iso-url)
      [[ $# -ge 2 ]] || die "Option $1 requires a value"
      ISO_URL="$2"
      shift 2
      ;;
    --sha256)
      [[ $# -ge 2 ]] || die "Option $1 requires a value"
      EXPECTED_SHA256="$2"
      shift 2
      ;;
    --skip-verify)
      SKIP_VERIFY=true
      shift
      ;;
    --user-data)
      [[ $# -ge 2 ]] || die "Option $1 requires a value"
      USER_DATA="$2"
      shift 2
      ;;
    --meta-data)
      [[ $# -ge 2 ]] || die "Option $1 requires a value"
      META_DATA="$2"
      shift 2
      ;;
    --output)
      [[ $# -ge 2 ]] || die "Option $1 requires a value"
      OUTPUT_PATH="$2"
      shift 2
      ;;
    --cache-dir)
      [[ $# -ge 2 ]] || die "Option $1 requires a value"
      CACHE_DIR="$2"
      shift 2
      ;;
    --grub-timeout)
      [[ $# -ge 2 ]] || die "Option $1 requires a value"
      GRUB_TIMEOUT="$2"
      shift 2
      ;;
    --force)
      FORCE=true
      shift
      ;;
    --validate-only)
      VALIDATE_ONLY=true
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die "Unknown option: $1 (run with --help for usage)"
      ;;
  esac
done

# Validate numeric timeout early
if [[ ! "$GRUB_TIMEOUT" =~ ^[0-9]+$ ]]; then
  die "--grub-timeout must be a non-negative integer (got '$GRUB_TIMEOUT')"
fi

if [[ -n "$EXPECTED_SHA256" && ! "$EXPECTED_SHA256" =~ ^[0-9a-fA-F]{64}$ ]]; then
  die "--sha256 must be a 64-character hex digest (got '$EXPECTED_SHA256')"
fi

require_cmd python3 "python3 python3-yaml"
[[ -f "$HELPERS" ]] || die "Helper module not found at $HELPERS"

# Always validate user-data first so errors fail fast
python3 "$HELPERS" validate "$USER_DATA"
echo "Validated $USER_DATA"

if [[ "$VALIDATE_ONLY" == true ]]; then
  exit 0
fi

# Ensure exactly one ISO source was provided
SOURCE_COUNT=0
[[ -n "$ISO_PATH" ]] && SOURCE_COUNT=$((SOURCE_COUNT + 1))
[[ -n "$UBUNTU_VERSION" ]] && SOURCE_COUNT=$((SOURCE_COUNT + 1))
[[ -n "$ISO_URL" ]] && SOURCE_COUNT=$((SOURCE_COUNT + 1))

if [[ "$SOURCE_COUNT" -eq 0 ]]; then
  die "Specify one ISO source: --iso, --version, or --iso-url (or pass --validate-only)"
elif [[ "$SOURCE_COUNT" -gt 1 ]]; then
  die "Specify only one of --iso, --version, or --iso-url"
fi

if [[ "$SKIP_VERIFY" == true && -z "$ISO_URL" ]]; then
  die "--skip-verify is only allowed with --iso-url"
fi

if [[ -n "$EXPECTED_SHA256" && -n "$UBUNTU_VERSION" ]]; then
  die "--sha256 cannot be combined with --version (official SHA256SUMS is always verified)"
fi

if [[ -n "$ISO_URL" && -z "$EXPECTED_SHA256" && "$SKIP_VERIFY" != true ]]; then
  die "--iso-url requires either --sha256 <hash> or --skip-verify"
fi

if [[ -n "$UBUNTU_VERSION" && ! "$UBUNTU_VERSION" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]; then
  die "Invalid --version format '$UBUNTU_VERSION' (expected e.g. 24.04.4 or 26.04)"
fi

if [[ -n "$META_DATA" && ! -f "$META_DATA" ]]; then
  die "meta-data file not found: $META_DATA"
fi

# Determine expected source filename and output path BEFORE any downloads so
# output-file collisions fail fast.
ISO_FILENAME=""
if [[ -n "$ISO_PATH" ]]; then
  [[ -f "$ISO_PATH" ]] || die "Source ISO not found: $ISO_PATH"
  ISO_FILENAME="$(basename "$ISO_PATH")"
elif [[ -n "$UBUNTU_VERSION" ]]; then
  ISO_FILENAME="ubuntu-${UBUNTU_VERSION}-live-server-amd64.iso"
else
  ISO_FILENAME="$(basename "${ISO_URL%%\?*}")"
  [[ -n "$ISO_FILENAME" && "$ISO_FILENAME" != "/" ]] || die "Could not determine filename from --iso-url '$ISO_URL'"
fi

if [[ -z "$OUTPUT_PATH" ]]; then
  BASE_NAME="${ISO_FILENAME%.iso}"
  OUTPUT_PATH="./out/${BASE_NAME}-autoinstall.iso"
fi

if [[ -e "$OUTPUT_PATH" && "$FORCE" != true ]]; then
  die "Output file already exists: '$OUTPUT_PATH' (pass --force to overwrite)"
fi

require_cmd xorriso "xorriso"

SRC_ISO=""
if [[ -n "$ISO_PATH" ]]; then
  if [[ -n "$EXPECTED_SHA256" ]]; then
    require_cmd sha256sum "coreutils"
    verify_sha256 "$ISO_PATH" "$EXPECTED_SHA256"
    echo "Verified SHA256 for $ISO_PATH"
  fi
  SRC_ISO="$ISO_PATH"
elif [[ -n "$UBUNTU_VERSION" ]]; then
  require_cmd curl "curl ca-certificates"
  require_cmd sha256sum "coreutils"

  MAJOR_MINOR="$(echo "$UBUNTU_VERSION" | cut -d. -f1,2)"
  BASE_URL="https://releases.ubuntu.com/${MAJOR_MINOR}"
  CACHED_ISO="${CACHE_DIR}/${ISO_FILENAME}"
  CACHED_SUMS="${CACHE_DIR}/SHA256SUMS-${MAJOR_MINOR}"

  download_file "${BASE_URL}/SHA256SUMS" "$CACHED_SUMS"
  EXPECTED_DIGEST="$(python3 "$HELPERS" sha256-lookup "$CACHED_SUMS" "$ISO_FILENAME")"

  if [[ ! -f "$CACHED_ISO" ]]; then
    download_file "${BASE_URL}/${ISO_FILENAME}" "$CACHED_ISO"
  else
    echo "Using cached ISO: $CACHED_ISO"
  fi
  verify_sha256 "$CACHED_ISO" "$EXPECTED_DIGEST"
  echo "Verified SHA256 for $CACHED_ISO"
  SRC_ISO="$CACHED_ISO"
else
  require_cmd curl "curl ca-certificates"
  CACHED_ISO="${CACHE_DIR}/${ISO_FILENAME}"
  if [[ ! -f "$CACHED_ISO" ]]; then
    download_file "$ISO_URL" "$CACHED_ISO"
  else
    echo "Using cached ISO: $CACHED_ISO"
  fi
  if [[ -n "$EXPECTED_SHA256" ]]; then
    require_cmd sha256sum "coreutils"
    verify_sha256 "$CACHED_ISO" "$EXPECTED_SHA256"
    echo "Verified SHA256 for $CACHED_ISO"
  fi
  SRC_ISO="$CACHED_ISO"
fi

mkdir -p "$(dirname "$OUTPUT_PATH")"

TMP_DIR="$(mktemp -d)"
mkdir -p "$TMP_DIR/nocloud"

# Stage LF-normalized cloud-init seed files (protects against CRLF edits on Windows)
python3 "$HELPERS" normalize-lf "$USER_DATA" "$TMP_DIR/nocloud/user-data"
if [[ -n "$META_DATA" ]]; then
  python3 "$HELPERS" normalize-lf "$META_DATA" "$TMP_DIR/nocloud/meta-data"
else
  : > "$TMP_DIR/nocloud/meta-data"
fi

# Extract and patch grub.cfg from the source ISO
xorriso -osirrox on -indev "$SRC_ISO" -extract /boot/grub/grub.cfg "$TMP_DIR/grub.orig.cfg" >/dev/null
python3 "$HELPERS" patch-grub "$TMP_DIR/grub.orig.cfg" "$TMP_DIR/grub.patched.cfg" "$GRUB_TIMEOUT"

# Build the repacked ISO atomically into the target directory
TMP_OUT="${OUTPUT_PATH}.tmp.$$"
rm -f "$TMP_OUT"

xorriso \
  -indev "$SRC_ISO" \
  -outdev "$TMP_OUT" \
  -overwrite on \
  -map "$TMP_DIR/nocloud" /nocloud \
  -map "$TMP_DIR/grub.patched.cfg" /boot/grub/grub.cfg \
  -boot_image any replay

mv -f "$TMP_OUT" "$OUTPUT_PATH"
TMP_OUT=""

echo "Built unattended Ubuntu Server ISO: $OUTPUT_PATH"
