#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

# Standalone Command Line Tools 6.3.3 ship Swift Testing as a framework.
# SwiftPM supplies -I for this directory but omits -F and the interop library.
# Use the packager's toolchain. Some standalone SDKs lack SwiftUI macros.
developer="${DEVELOPER_DIR:-$(xcode-select -p)}/Library/Developer"
if [ -d "$developer/Frameworks/Testing.framework" ]; then
    set -- -Xswiftc "-F$developer/Frameworks" \
        -Xlinker -rpath -Xlinker "$developer/Frameworks" \
        -Xlinker -rpath -Xlinker "$developer/usr/lib" "$@"
fi

exec swift test --disable-xctest "$@"
