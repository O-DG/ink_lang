#!/bin/sh
# Builds the release archives of the Ink toolchain.
#
#   ./build.sh && tools/dist.sh                  all default targets
#   tools/dist.sh x86_64-linux x86_64-windows    only these
#
# Default targets: x86_64-linux x86_64-windows aarch64-linux aarch64-windows.
#
# The x86-64 compilers are written by the compiler itself (its native back end:
# `--target=native --os=...`), so they never pass through a C compiler. The ARM64
# ones are compiled from build/ink.c with zig (ZIG=/path/to/zig if it is not on
# PATH); without zig those targets are skipped. build/ink.c must equal
# bootstrap/ink.c: a release is always the compiler the committed sources make.
#
# Output in dist/:
#   ink-<version>-<target>.tar.gz   (Linux)   or  .zip  (Windows)
#     ink[.exe]      the compiler: standard library, runtimes, reference and
#                    guide are built in, so this one file is the whole toolchain
#     LICENSE  README.md  CHANGELOG.md  SECURITY.md  docs/  examples/
#   SHA256SUMS
#
# Linux builds are static: they run on any distribution.
set -e
cd "$(dirname "$0")/.."
ZIG="${ZIG:-zig}"
HOST_INK=./build/ink
[ -x "$HOST_INK" ] || HOST_INK=./build/ink.exe
if [ ! -x "$HOST_INK" ] || [ ! -f build/ink.c ]; then
  echo "error: run ./build.sh first" >&2; exit 2
fi
if ! cmp -s build/ink.c bootstrap/ink.c; then
  echo "error: build/ink.c differs from bootstrap/ink.c; run ./build.sh --update-bootstrap and commit it" >&2
  exit 2
fi
VERSION=$("$HOST_INK" version | tr -d '\r')
TARGETS="$*"
[ -n "$TARGETS" ] || TARGETS="x86_64-linux x86_64-windows aarch64-linux aarch64-windows"

make_zip() { # make_zip <dir> <name>: dist/<name>.zip from dist/<name>/
  if command -v zip >/dev/null 2>&1; then
    (cd dist && zip -qr "$2.zip" "$2")
  elif [ -n "$SYSTEMROOT" ] && [ -x "$SYSTEMROOT/System32/tar.exe" ]; then
    (cd dist && "$SYSTEMROOT/System32/tar.exe" -a -cf "$2.zip" "$2")
  else
    (cd dist && python3 -m zipfile -c "$2.zip" "$2")
  fi
}

mkdir -p dist
for target in $TARGETS; do
  exe=""; kind=tar
  case "$target" in
    *-windows) exe=".exe"; kind=zip ;;
  esac
  name="ink-$VERSION-$target"
  out="dist/$name"
  rm -rf "$out" "dist/$name.tar.gz" "dist/$name.zip"
  mkdir -p "$out/docs" "$out/examples"
  case "$target" in
    x86_64-linux|x86_64-windows)
      os=${target#x86_64-}
      echo "[$target] written by the compiler itself (native back end)"
      "$HOST_INK" build compiler/main.ink --target=native --os="$os" --no-sandbox -o "$out/ink$exe" > /dev/null
      chmod +x "$out/ink$exe" 2>/dev/null || true ;;
    aarch64-linux|aarch64-windows)
      if ! command -v "$ZIG" >/dev/null 2>&1; then
        echo "[$target] skipped: zig not found (set ZIG=/path/to/zig)"
        rm -rf "$out"
        continue
      fi
      echo "[$target] compiling build/ink.c with zig"
      if [ "$target" = aarch64-linux ]; then
        "$ZIG" cc -target aarch64-linux-musl -O2 -s -ffp-contract=off -DINK_NO_SANDBOX -DINK_STACK_LIMIT=6291456 \
          -o "$out/ink" build/ink.c -lm
      else
        "$ZIG" cc -target aarch64-windows-gnu -O2 -s -ffp-contract=off -DINK_NO_SANDBOX -DINK_STACK_LIMIT=12582912 \
          -o "$out/ink.exe" build/ink.c -Wl,--stack,16777216
        rm -f "$out"/*.pdb "$out"/*.lib
      fi ;;
    *) echo "error: unknown target '$target'" >&2; exit 2 ;;
  esac
  cp LICENSE README.md CHANGELOG.md SECURITY.md "$out/"
  cp docs/SPEC.md docs/GUIDE.md "$out/docs/"
  cp examples/*.ink "$out/examples/"
  # a build for this machine is tried at once
  if v=$("$out/ink$exe" version 2>/dev/null | tr -d '\r') && [ "$v" = "$VERSION" ]; then
    echo "[$target] runs here: ink $v"
  fi
  if [ "$kind" = tar ]; then
    tar -C dist -czf "dist/$name.tar.gz" "$name"
  else
    make_zip dist "$name"
  fi
  rm -rf "$out"
done
(cd dist && rm -f SHA256SUMS && sha256sum ink-"$VERSION"-*.tar.gz ink-"$VERSION"-*.zip 2>/dev/null > SHA256SUMS) || true
echo "ok: dist/ for Ink $VERSION"
cat dist/SHA256SUMS
