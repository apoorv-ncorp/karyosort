#!/usr/bin/env bash
# Build the native KaryoSort ports.
#   native/c     -> bin/karyosort-c   (C11 + OpenMP, static libdeflate)
#   native/rust  -> bin/karyosort-rs  (Rust, std threads, libdeflater crate = the same libdeflate source)
# libdeflate: system copy if pkg-config finds one, else the source bundled with the libdeflate-sys crate
# (fetched by `cargo fetch`), so both ports use an identical decompressor.
# Usage: native/build.sh [BUILD_DIR]      (BUILD_DIR defaults to native/build; use a Linux path on WSL)
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
B="${1:-$HERE/build}"; mkdir -p "$B/bin"
export PATH="$HOME/.cargo/bin:$PATH"
CFLAGS="-O3 -march=native -fno-plt"

# ---- Rust (also fetches libdeflate-sys, whose bundled libdeflate source the C build reuses)
rm -rf "$B/rust"; cp -r "$HERE/rust" "$B/rust"
( cd "$B/rust" && RUSTFLAGS="-C target-cpu=native" cargo build --release --quiet )
cp "$B/rust/target/release/karyosort-rs" "$B/bin/"

# ---- libdeflate for C
if pkg-config --exists libdeflate 2>/dev/null; then
  LD_CFLAGS="$(pkg-config --cflags libdeflate)"; LD_LIBS="$(pkg-config --libs libdeflate)"
else
  SRC=$(ls -d "$HOME"/.cargo/registry/src/*/libdeflate-sys-*/libdeflate 2>/dev/null | sort -V | tail -1)
  [[ -n "$SRC" ]] || { echo "libdeflate source not found (run cargo fetch in native/rust)"; exit 1; }
  mkdir -p "$B/libdeflate"; rm -f "$B/libdeflate"/*.o
  case "$(uname -m)" in aarch64|arm64) ARCH_DIR=arm ;; *) ARCH_DIR=x86 ;; esac   # CPU-feature code
  for f in "$SRC"/lib/*.c "$SRC"/lib/"$ARCH_DIR"/*.c; do
    gcc $CFLAGS -fPIC -I"$SRC" -c "$f" -o "$B/libdeflate/$(basename "${f%.c}")_$(basename "$(dirname "$f")").o"
  done
  ar rcs "$B/libdeflate/libdeflate.a" "$B/libdeflate"/*.o
  LD_CFLAGS="-I$SRC"; LD_LIBS="$B/libdeflate/libdeflate.a"
  echo "libdeflate: $(basename "$(dirname "$SRC")") (bundled source)"
fi

# ---- C
gcc $CFLAGS -std=gnu11 -fopenmp -Wall -Wextra -Wno-unused-parameter $LD_CFLAGS \
    "$HERE/c/karyosort.c" $LD_LIBS -lm -o "$B/bin/karyosort-c"
ls -la "$B/bin"
