#!/bin/bash
# Build an arm64-only QEMU/HVF + Direct3D 11 runtime. No UTM application bundle.
set -euo pipefail
umask 077
SCRIPT="$(cd "$(dirname "$0")" && pwd -P)"
ROOT="${WINBRIDGE_BUILD_DIR:-$HOME/Library/Caches/WinBridge/metal-v1}"
DEST="${WINBRIDGE_RUNTIME:-$HOME/Library/Application Support/WinBridge/Runtime}"
JOBS="${WINBRIDGE_JOBS:-6}"

die() { printf '%s\n' "$*" >&2; exit 1; }
[[ $(uname -sm) == 'Darwin arm64' ]] || die "Native Apple Silicon shell required"
[[ $JOBS =~ ^[1-9][0-9]*$ ]] || die "Invalid WINBRIDGE_JOBS"
[[ $DEST == /* ]] || die "WINBRIDGE_RUNTIME must be absolute."
[[ ! -e $DEST && ! -L $DEST ]] || die "Runtime exists. Choose a fresh WINBRIDGE_RUNTIME."
for tool in python3.13 xcodebuild clang cmake ninja pkg-config git patch swtpm; do
    command -v "$tool" >/dev/null || die "Missing $tool. See Runtime/README.md."
done
xcrun -sdk macosx metal --version || die "Install the Xcode Metal Toolchain first."
[[ ! -L "$ROOT" ]] || die "Choose a trusted build directory, not a symlink."
mkdir -p "$ROOT"
cd "$ROOT"
mode=$(stat -f '%Lp' .)
[[ -O . ]] && (( (8#$mode & 0022) == 0 )) || die "Use a private, owner-controlled build directory."
ROOT="$(pwd -P)"
[[ ! $ROOT =~ [[:space:]:] ]] || die "QEMU requires a build path without spaces or colons."
if [[ ! -f .winbridge-metal-v1 ]]; then
    [[ -z $(ls -A) ]] || die "Choose an empty WINBRIDGE_BUILD_DIR."
    touch .winbridge-metal-v1
fi
SRC="$ROOT/src"
PREFIX="$ROOT/stage"
ANGLE_DIR="$SRC/WebKit/Source/ThirdParty/ANGLE"
mkdir -p "$SRC" "$PREFIX/lib"
export PKG_CONFIG_PATH="$PREFIX/lib/pkgconfig"
export GIT_CONFIG_GLOBAL=/dev/null GIT_TERMINAL_PROMPT=0

# Fetch only the specified commit. The WebKit tree is restricted to ANGLE and its build files.
checkout() {
    local dir="$SRC/$1" repo="$2" commit="$3"
    if [[ ! -d "$dir/.git" ]]; then
        git init -q "$dir"
        git -C "$dir" remote add origin "https://github.com/$repo.git"
    fi
    if [[ $(git -C "$dir" rev-parse --verify HEAD 2>/dev/null || :) != "$commit" ]]; then
        if [[ "$1" == WebKit ]]; then
            git -C "$dir" config remote.origin.promisor true
            git -C "$dir" config remote.origin.partialclonefilter tree:0
            git -C "$dir" sparse-checkout set --cone Source/ThirdParty/ANGLE Configurations Tools/ccache
            git -C "$dir" fetch --depth=1 --filter=tree:0 origin "$commit"
        else
            git -C "$dir" fetch --depth=1 origin "$commit"
        fi
        git -C "$dir" checkout --detach "$commit"
    fi
    [[ $(git -C "$dir" rev-parse HEAD) == "$commit" ]] || die "Revision mismatch for $repo"
}

archive() {
    local file="$1" url="$2" sha="$3" dir="$SRC/$4"
    shift 4
    if [[ ! -f "$file" ]]; then
        curl --fail --location --retry 4 --continue-at - --output "$file.part" "$url"
        printf '%s  %s\n' "$sha" "$file.part" | shasum -a 256 --check
        mv "$file.part" "$file"
    fi
    printf '%s  %s\n' "$sha" "$file" | shasum -a 256 --check
    if [[ ! -f "$dir/.extracted" ]]; then
        mkdir -p "$dir"
        tar -xf "$file" -C "$dir" --strip-components=1 "$@"
        touch "$dir/.extracted"
    fi
}

archive qemu-10.0.12-utm.tar.xz \
    https://github.com/utmapp/qemu/releases/download/v10.0.12-utm/qemu-10.0.12-utm.tar.xz \
    7c9605290b34152debb842e965a55d2e4fbba4793e536ab677b4027e5dc0ba1a qemu

# Core Animation may still be reading the previous frame when QEMU replaces
# its framebuffer. Keep a snapshot alive until Core Graphics releases it.
COCOA="$SRC/qemu/ui/cocoa.m"
cp "$SCRIPT/CocoaSnapshot.h" "$SRC/qemu/ui/"
if ! grep -Fq '#include "CocoaSnapshot.h"' "$COCOA"; then
    patch -s -d "$SRC/qemu" -p1 < "$SCRIPT/cocoa-snapshot.patch"
fi
if ! grep -Fq '· WinBridge' "$COCOA"; then
    patch -s -d "$SRC/qemu" -p1 < "$SCRIPT/cocoa-window.patch"
fi
cp "$SCRIPT/MetalSnapshot.h" "$SRC/qemu/ui/"
QMP="$SRC/qemu/ui/ui-qmp-cmds.c"
if ! grep -Fq '#include "MetalSnapshot.h"' "$COCOA"; then
    patch -s -d "$SRC/qemu" -p1 < "$SCRIPT/cocoa-metal.patch"
fi
if ! grep -Fq 'wb_metal_snapshot(' "$QMP"; then
    patch -s -d "$SRC/qemu" -p1 < "$SCRIPT/qmp-metal.patch"
fi
if grep -Fq 'pixman_image_get_stride(linebuf)' "$QMP"; then
    patch -s -d "$SRC/qemu" -p1 < "$SCRIPT/qmp-ppm.patch"
fi
printf '%s  %s\n' 14f0882e65c24b6dc2f23ab2476f2b709fac0b8baba0dc63a590536846e3a15a "$COCOA" \
    34076e3a88dca134d5ce9fc96dc5466f7d6c732a2b117cb00672778420784f71 "$QMP" \
    | shasum -a 256 --check
clang -Wall -Wextra -Werror $(pkg-config --cflags pixman-1) "$SCRIPT/test-metal.m" \
    -framework Metal -framework Foundation $(pkg-config --libs pixman-1) -o "$ROOT/test-metal"
"$ROOT/test-metal"
clang -Wall -Wextra -Werror "$SCRIPT/test-snapshot.c" -framework CoreGraphics \
    -framework CoreFoundation -o "$ROOT/test-snapshot"
"$ROOT/test-snapshot"

archive llvm-project-15.0.7.src.tar.xz \
    https://github.com/llvm/llvm-project/releases/download/llvmorg-15.0.7/llvm-project-15.0.7.src.tar.xz \
    8b5fcb24b4128cf04df1b0b9410ce8b1a729cb3c544e6da885d234280dedeac6 llvm \
    llvm-project-15.0.7.src/llvm llvm-project-15.0.7.src/cmake
checkout WebKit utmapp/WebKit ed78ab6e1a37f4f11583a0bd038f22ec91f3ff10
checkout libepoxy utmapp/libepoxy bf98587477fe68d07b93319ece7b40a7d0e2eabe
checkout virglrenderer utmapp/virglrenderer dd0652b13e589c4c124ea79123a3adcd85173f4f
checkout dxmt utmapp/dxmt 1fe2e752c98207518a99c9322482f63ebb9f0232
checkout virglrenderer/subprojects/directx-native osy/directx-native 942bd55dc51c06ec6b905bbf64ebab8e913aed43
checkout dxmt/subprojects/directx-native osy/directx-native 7258be1c56cdbf1e55c56b1bc4a866169c8ca0da
git -C "$SRC/dxmt" submodule update --init --depth 1 include/native/directx

# A peer can update a shared glyph atlas before the creator's first GPU submit.
# Publish fully initialized shared memory so that first submit cannot clear it.
DXMT_TEXTURE="$SRC/dxmt/src/d3d11/d3d11_texture_device.cpp"
if git -C "$SRC/dxmt" apply --check "$SCRIPT/dxmt-shared-texture.patch" 2>/dev/null; then
    git -C "$SRC/dxmt" apply "$SCRIPT/dxmt-shared-texture.patch"
fi
printf '%s  %s\n' d8f8defeba06696d84b3e1081c9b82b17aeaaebcb336efb870789bd1d5184feb "$DXMT_TEXTURE" \
    | shasum -a 256 --check

python3.13 -m venv "$ROOT/deps-venv"
export PATH="$ROOT/deps-venv/bin:$PATH"
python3 -m pip --isolated install --disable-pip-version-check \
    meson==1.12.1 PyYAML==6.0.3 packaging==26.4 Mako==1.3.10 MarkupSafe==3.0.4

# Upstream loads ANGLE from UTM's Frameworks. Our dylibs live next to each other.
python3 - <<'PY'
from pathlib import Path
def replace(file, old, new):
    path = Path(file)
    text = path.read_text()
    if text.count(new) == 1:
        return
    if text.count(old) != 1:
        raise SystemExit(f"Unexpected ANGLE loader in {path}")
    path.write_text(text.replace(old, new))

replace("src/WebKit/Source/ThirdParty/ANGLE/src/common/system_utils.cpp",
        'std::string(libraryName) + ".framework/Versions/Current/" + std::string(libraryName)',
        'std::string("@loader_path/lib") + libraryName + ".dylib"')
for name in ("EGL", "GLESv1_CM", "GLESv2"):
    replace("src/libepoxy/src/dispatch_common.c", f"{name}.framework/Versions/Current/{name}",
            f"@loader_path/lib{name}.dylib")
PY

(
    cd "$ANGLE_DIR"
    xcodebuild -quiet archive -scheme ANGLE -configuration Release -arch arm64 -jobs "$JOBS" \
        -sdk macosx -archivePath "$ROOT/ANGLE" -derivedDataPath "$ROOT/derived-angle" \
        WEBCORE_LIBRARY_DIR=/usr/local/lib NORMAL_UMBRELLA_FRAMEWORKS_DIR= \
        CODE_SIGNING_ALLOWED=NO GCC_TREAT_WARNINGS_AS_ERRORS=NO MACOSX_DEPLOYMENT_TARGET=13.0
)
cp "$ROOT"/ANGLE.xcarchive/Products/usr/local/lib/lib{EGL,GLESv2}.dylib "$PREFIX/lib"

meson_build() {
    local target="$1"
    shift
    meson setup "$ROOT/build-$target" "$SRC/$target" --prefix="$PREFIX" --buildtype=release \
        --wrap-mode=nodownload "$@"
    meson compile -C "$ROOT/build-$target" -j "$JOBS"
    meson install -C "$ROOT/build-$target" --no-rebuild
}

meson_build libepoxy -Dtests=false -Dglx=no -Degl=yes -Dx11=false "-Dc_args=-I$ANGLE_DIR/include"
meson_build virglrenderer "-Dc_args=-I$ANGLE_DIR/include" -Dplatforms=egl -Dvenus=false \
    -Dneptune=true -Drender-server-mode=process -Drender-server-worker=process \
    -Dcheck-gl-errors=false -Dtests=false -Dvtest=false

# DXMT links the LLVM 15 libraries statically. No system-wide LLVM is required.
cmake -S "$SRC/llvm/llvm" -B build-llvm -G Ninja -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$ROOT/llvm15" \
    -DLLVM_ENABLE_ZSTD=OFF -DLLVM_TARGETS_TO_BUILD="" -DLLVM_BUILD_TOOLS=OFF \
    -DLLVM_VERSION_PRINTER_SHOW_HOST_TARGET_INFO=OFF -DLLVM_ENABLE_TERMINFO=OFF \
    -DLLVM_INCLUDE_TESTS=OFF -DLLVM_INCLUDE_EXAMPLES=OFF -DLLVM_INCLUDE_BENCHMARKS=OFF \
    -DLLVM_ENABLE_BINDINGS=OFF
cmake --build build-llvm --target install -j "$JOBS"
meson_build dxmt "-Dnative_llvm_path=$ROOT/llvm15" -Denable_d3d12=false

# This branch gates the emulated GICv3 controller on CONFIG_TCG. At runtime
# WinBridge always sets -accel hvf and never falls back to software emulation.
mkdir -p build-qemu-tcg
(
    cd build-qemu-tcg
    "$SRC/qemu/configure" "--extra-cflags=-I$ANGLE_DIR/include -I/opt/homebrew/opt/dtc/include" \
        "--extra-ldflags=-L$PREFIX/lib -L/opt/homebrew/opt/dtc/lib" --prefix="$PREFIX" \
        --target-list=aarch64-softmmu --enable-hvf --enable-tcg --enable-tpm --enable-cocoa \
        --enable-slirp --enable-opengl --enable-virglrenderer --disable-docs --disable-werror \
        --disable-download --disable-vnc --disable-guest-agent --disable-sdl --disable-fuse \
        --disable-vde --disable-libssh --disable-curl --disable-gnutls --disable-pvg
    ninja -j "$JOBS" qemu-system-aarch64 qemu-img
)
python3 "$SCRIPT/install.py" "$ROOT" "$DEST"
