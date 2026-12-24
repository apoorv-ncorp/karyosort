#!/bin/sh
# KaryoSort installer for Linux and macOS.
#
#   curl -fsSL https://raw.githubusercontent.com/apoorv-ncorp/karyosort/main/install.sh | sh
#   curl -fsSL https://raw.githubusercontent.com/apoorv-ncorp/karyosort/main/install.sh | sh -s -- --native-only
#
# Installs two commands into ~/.local/bin (change with --bin-dir):
#   karyosort      the full tool (Python + Numba); private virtual environment in ~/.karyosort/venv
#   karyosort-rs   the native binary (Rust; no Python needed), downloaded from the GitHub release
# plus karyosort-verify, the independent output checker.
#
# Options:
#   --version TAG     release to install, e.g. v1.1.0 (default: the latest release)
#   --bin-dir DIR     where the commands are linked (default: ~/.local/bin)
#   --home DIR        where KaryoSort is installed (default: ~/.karyosort)
#   --python-only     install only karyosort (Python)
#   --native-only     install only karyosort-rs (no Python needed)
#   --source DIR      install from a local checkout instead of GitHub (karyosort-rs is built with cargo)
#   --uninstall       remove KaryoSort
# Environment: KARYOSORT_REPO (owner/name on GitHub), KARYOSORT_VERSION, KARYOSORT_HOME, KARYOSORT_BIN_DIR,
#              KARYOSORT_DOWNLOAD_BASE (mirror of https://github.com/apoorv-ncorp/karyosort/releases/download).
set -eu

REPO="${KARYOSORT_REPO:-apoorv-ncorp/karyosort}"
VERSION="${KARYOSORT_VERSION:-latest}"
KS_HOME="${KARYOSORT_HOME:-$HOME/.karyosort}"
BIN_DIR="${KARYOSORT_BIN_DIR:-$HOME/.local/bin}"
WANT_PY=1
WANT_NATIVE=1
SOURCE=""
UNINSTALL=0

say() { printf '%s\n' "karyosort-install: $*"; }
die() { printf '%s\n' "karyosort-install: error: $*" >&2; exit 1; }
usage() {
  cat <<'USAGE'
KaryoSort installer for Linux and macOS
usage: install.sh [--version TAG] [--bin-dir DIR] [--home DIR] [--python-only | --native-only]
                  [--source DIR] [--uninstall]
  --version TAG   release to install, e.g. v1.1.0 (default: the latest release)
  --bin-dir DIR   where the commands are linked (default: ~/.local/bin)
  --home DIR      where KaryoSort is installed (default: ~/.karyosort)
  --python-only   install only karyosort (Python)
  --native-only   install only karyosort-rs (no Python needed)
  --source DIR    install from a local checkout (karyosort-rs is built with cargo)
  --uninstall     remove KaryoSort
USAGE
  exit 0
}

while [ $# -gt 0 ]; do
  case "$1" in
    --version) VERSION="${2:?--version needs a tag}"; shift ;;
    --bin-dir) BIN_DIR="${2:?--bin-dir needs a directory}"; shift ;;
    --home) KS_HOME="${2:?--home needs a directory}"; shift ;;
    --python-only) WANT_NATIVE=0 ;;
    --native-only) WANT_PY=0 ;;
    --source) SOURCE="${2:?--source needs a directory}"; shift ;;
    --uninstall) UNINSTALL=1 ;;
    -h|--help) usage ;;
    *) die "unknown option: $1 (see --help)" ;;
  esac
  shift
done

# ---------------------------------------------------------------- uninstall
if [ "$UNINSTALL" = 1 ]; then
  for c in karyosort karyosort-verify karyosort-rs; do
    l="$BIN_DIR/$c"
    if [ -L "$l" ]; then
      case "$(readlink "$l")" in "$KS_HOME"/*) rm -f "$l"; say "removed $l" ;; esac
    fi
  done
  rm -rf "$KS_HOME"
  say "removed $KS_HOME"
  exit 0
fi

# ---------------------------------------------------------------- helpers
PROTO='=https'
case "${KARYOSORT_DOWNLOAD_BASE:-}" in http://*) PROTO='=http,https' ;; esac   # local mirror for testing
if command -v curl >/dev/null 2>&1; then
  fetch() { curl --proto "$PROTO" --tlsv1.2 -fsSL --retry 3 -o "$2" "$1"; }
  final_url() { curl --proto '=https' --tlsv1.2 -fsSLI -o /dev/null -w '%{url_effective}' "$1"; }
elif command -v wget >/dev/null 2>&1; then
  fetch() { wget -q -O "$2" "$1"; }
  final_url() { wget -q -S --spider "$1" 2>&1 | awk '/^  Location: /{u=$2} END{print u}'; }
else
  die "curl or wget is required"
fi
case "$KS_HOME" in /*) ;; *) KS_HOME="$PWD/$KS_HOME" ;; esac
case "$BIN_DIR" in /*) ;; *) BIN_DIR="$PWD/$BIN_DIR" ;; esac

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1
  else shasum -a 256 "$1" | cut -d' ' -f1; fi
}
# check_sum FILE NAME SUMSFILE: FILE must match the line for NAME in SUMSFILE
check_sum() {
  want="$(awk -v n="$2" '$2 == n || $2 == "*" n {print $1}' "$3")"
  [ -n "$want" ] || die "no checksum for $2 in SHA256SUMS"
  [ "$(sha256_of "$1")" = "$want" ] || die "checksum mismatch for $2"
}

TMP="$(mktemp -d 2>/dev/null || mktemp -d -t karyosort)"
trap 'rm -rf "$TMP"' EXIT INT TERM

# ---------------------------------------------------------------- platform
OS="$(uname -s)"
ARCH="$(uname -m)"
case "$ARCH" in
  x86_64|amd64) ARCH=x86_64 ;;
  aarch64|arm64) ARCH=aarch64 ;;
  *) ARCH="unsupported-$ARCH" ;;
esac
case "$OS" in
  Linux) TARGET="$ARCH-unknown-linux-gnu" ;;
  Darwin) TARGET="$ARCH-apple-darwin" ;;
  MINGW*|MSYS*|CYGWIN*) die "on Windows use install.ps1 (PowerShell), see the README" ;;
  *) die "unsupported operating system: $OS" ;;
esac

# ---------------------------------------------------------------- release tag
TAG=""
BASE="${KARYOSORT_DOWNLOAD_BASE:-https://github.com/$REPO/releases/download}"
if [ -z "$SOURCE" ]; then
  if [ "$VERSION" = latest ]; then
    [ -z "${KARYOSORT_DOWNLOAD_BASE:-}" ] || die "set --version when KARYOSORT_DOWNLOAD_BASE is used"
    u="$(final_url "https://github.com/$REPO/releases/latest" 2>/dev/null || true)"
    case "$u" in */releases/tag/*) TAG="${u##*/}" ;; esac
    [ -n "$TAG" ] || die "no release found at https://github.com/$REPO/releases (set KARYOSORT_REPO, or use --source)"
  else
    TAG="$VERSION"
  fi
  say "installing KaryoSort $TAG for $TARGET into $KS_HOME"
  fetch "$BASE/$TAG/SHA256SUMS" "$TMP/SHA256SUMS" || die "cannot download $BASE/$TAG/SHA256SUMS"
else
  [ -f "$SOURCE/pyproject.toml" ] || die "--source must be a KaryoSort checkout: $SOURCE"
  SOURCE="$(cd "$SOURCE" && pwd)"
  say "installing KaryoSort from $SOURCE into $KS_HOME"
fi
mkdir -p "$KS_HOME/bin" "$BIN_DIR"

link() { ln -sf "$1" "$BIN_DIR/$2"; }

# ---------------------------------------------------------------- native binary
NATIVE_OK=0
if [ "$WANT_NATIVE" = 1 ]; then
  if [ -n "$SOURCE" ]; then
    if command -v cargo >/dev/null 2>&1; then
      say "building karyosort-rs with cargo"
      CARGO_TARGET_DIR="$TMP/target" cargo build --release --quiet --manifest-path "$SOURCE/native/rust/Cargo.toml"
      cp "$TMP/target/release/karyosort-rs" "$KS_HOME/bin/karyosort-rs"
      NATIVE_OK=1
    else
      say "cargo not found: skipping karyosort-rs (install Rust from https://rustup.rs to build it)"
    fi
  else
    case "$TARGET" in unsupported-*)
      say "no prebuilt karyosort-rs for $(uname -m): skipping it" ;;
    *)
      a="karyosort-rs-$TARGET.tar.gz"
      if fetch "$BASE/$TAG/$a" "$TMP/$a"; then
        check_sum "$TMP/$a" "$a" "$TMP/SHA256SUMS"
        tar -xzf "$TMP/$a" -C "$TMP"
        cp "$TMP/karyosort-rs-$TARGET/karyosort-rs" "$KS_HOME/bin/karyosort-rs"
        NATIVE_OK=1
      else
        say "no prebuilt karyosort-rs for $TARGET in $TAG: skipping it"
      fi ;;
    esac
  fi
  if [ "$NATIVE_OK" = 1 ]; then
    chmod 755 "$KS_HOME/bin/karyosort-rs"
    [ "$OS" = Darwin ] && xattr -d com.apple.quarantine "$KS_HOME/bin/karyosort-rs" 2>/dev/null || true
    link "$KS_HOME/bin/karyosort-rs" karyosort-rs
    say "installed $("$KS_HOME/bin/karyosort-rs" --version)"
  fi
fi

# ---------------------------------------------------------------- Python tool
PY_OK=0
if [ "$WANT_PY" = 1 ]; then
  if [ -n "$SOURCE" ]; then
    PKG="$SOURCE"
  else
    PKG=""
    w="karyosort-${TAG#v}-py3-none-any.whl"
    if fetch "$BASE/$TAG/$w" "$TMP/$w" 2>/dev/null; then
      check_sum "$TMP/$w" "$w" "$TMP/SHA256SUMS"
      PKG="$TMP/$w"
    else
      PKG="https://github.com/$REPO/archive/refs/tags/$TAG.tar.gz"
    fi
  fi
  VENV="$KS_HOME/venv"
  rm -rf "$VENV"
  PYTHON=""
  for p in python3.13 python3.12 python3.11 python3.10 python3 python; do
    if command -v "$p" >/dev/null 2>&1 && "$p" -c 'import sys, venv, ensurepip; sys.exit(sys.version_info < (3, 10))' 2>/dev/null; then
      PYTHON="$p"; break
    fi
  done
  if command -v uv >/dev/null 2>&1; then
    say "creating the Python environment with uv"
    uv venv -q "$VENV" --python ">=3.10" && uv pip install -q --python "$VENV/bin/python" "$PKG" && PY_OK=1
  elif [ -n "$PYTHON" ]; then
    say "creating the Python environment with $PYTHON ($("$PYTHON" -V 2>&1))"
    "$PYTHON" -m venv "$VENV" && "$VENV/bin/python" -m pip install -q --upgrade pip \
      && "$VENV/bin/python" -m pip install -q "$PKG" && PY_OK=1
  else
    say "Python >= 3.10 (with venv) or uv not found: skipping karyosort (Python)."
    say "  install Python 3.10+ (on Debian/Ubuntu also: sudo apt install python3-venv)"
    say "  or uv (https://docs.astral.sh/uv/), then run this installer again"
  fi
  if [ "$PY_OK" = 0 ] && { [ -n "$PYTHON" ] || command -v uv >/dev/null 2>&1; }; then
    say "installing the Python package failed (see the messages above)"
  fi
  if [ "$PY_OK" = 1 ]; then
    link "$VENV/bin/karyosort" karyosort
    link "$VENV/bin/karyosort-verify" karyosort-verify
    # compile and cache the Numba kernels once, so the first real run is fast
    printf 'chr1\t5\t9\nchr2\t1\t3\nchr1\t1\t2\n' > "$TMP/t.bed"; printf 'chr1\nchr2\n' > "$TMP/sel.tsv"
    say "compiling the Numba kernels (about 10-30 s, once)"
    "$VENV/bin/karyosort" -c "$TMP/sel.tsv" --output "$TMP/o.bed" "$TMP/t.bed" >/dev/null
    "$VENV/bin/karyosort" -c "$TMP/sel.tsv" --output "$TMP/o.bed" --mode external --mem 16M "$TMP/t.bed" >/dev/null
    say "installed $("$VENV/bin/karyosort" --version)"
  elif [ -d "$VENV" ]; then
    rm -rf "$VENV"
  fi
fi

[ "$PY_OK" = 1 ] || [ "$NATIVE_OK" = 1 ] || die "nothing was installed"

# ---------------------------------------------------------------- PATH
case ":$PATH:" in
  *":$BIN_DIR:"*) say "done. Try: karyosort --help" ;;
  *)
    say "done. $BIN_DIR is not on your PATH; add it with:"
    case "$(basename "${SHELL:-sh}")" in
      zsh) echo "  echo 'export PATH=\"$BIN_DIR:\$PATH\"' >> ~/.zshrc && source ~/.zshrc" ;;
      fish) echo "  fish_add_path $BIN_DIR" ;;
      *) echo "  echo 'export PATH=\"$BIN_DIR:\$PATH\"' >> ~/.bashrc && source ~/.bashrc" ;;
    esac ;;
esac
