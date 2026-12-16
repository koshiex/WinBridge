#!/bin/bash
# Run the pinned projects' own graphics tests against the installed dylibs.
set -euo pipefail
umask 077
SCRIPT="$(cd "$(dirname "$0")" && pwd -P)"
ROOT="${WINBRIDGE_BUILD_DIR:-$HOME/Library/Caches/WinBridge/metal-v1}"
RUNTIME="${WINBRIDGE_RUNTIME:-$HOME/Library/Application Support/WinBridge/Runtime}"
ROOT="$(cd "$ROOT" && pwd -P)"
LIB="$(cd "$RUNTIME/lib" && pwd -P)"
SRC="$ROOT/src/virglrenderer/src"
BUILD="$ROOT/build-virglrenderer"
DXMT="$ROOT/src/dxmt"
WORK="$(mktemp -d "$ROOT/graphics-test.XXXXXX")"
printf 'Test outputs in %s\n' "$WORK"
cd "$WORK"

clang -std=gnu11 -O1 -DHAVE_CONFIG_H=1 -I"$BUILD" -I"$BUILD/src" -I"$SRC" \
    -I"$SRC/neptune" -I"$SRC/mesa" -I"$SRC/mesa/compat" \
    -I"$SRC/gallium/include" -I"$SRC/gallium/auxiliary" \
    -I"$ROOT/src/virglrenderer/subprojects/directx-native/include" \
    "$ROOT/src/virglrenderer/tests/test_neptune_init.c" -o neptune_test \
    "$LIB/libvirglrenderer.1.dylib" "$BUILD/src/mesa/libmesa.a" -Xlinker -rpath -Xlinker "$LIB"
clang++ -std=c++20 -O1 -I"$DXMT/include/native/windows" -I"$DXMT/include/native/directx" \
    "$DXMT/tests/native/d3d11_test.cpp" -o d3d11_test "$LIB/libdxmt-native.dylib" \
    -Xlinker -rpath -Xlinker "$LIB"
clang++ -std=c++20 -O1 -I"$DXMT/include/native/windows" -I"$DXMT/include/native/directx" \
    "$SCRIPT/test-shared-texture.cpp" -o shared_texture_test "$LIB/libdxmt-native.dylib" \
    -Xlinker -rpath -Xlinker "$LIB"

# The Neptune suite checks the default capset first, then sets DXMT itself.
unset NPT_BACKEND NPT_CAPSET_CAPS
export RENDER_SERVER_EXEC_PATH="$LIB/../libexec/virgl_render_server"
export NPT_D3D11_LIBRARY_PATH="$LIB/libdxmt-native.dylib"
export NPT_DXGI_LIBRARY_PATH="$LIB/libdxmt-native.dylib"
export NPT_D3D12_LIBRARY_PATH="$LIB/libdxmt-native.dylib"
./neptune_test
./shared_texture_test
# Always pass a results path. With no arguments DXMT writes to Documents.
if ! ./d3d11_test "$WORK/results.txt" >dxmt.log 2>&1; then
    tail -30 dxmt.log >&2
    exit 1
fi
grep -E '^\[SUMMARY\]|^\[INFO\] feature_level' results.txt
