#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

# Standalone Command Line Tools 6.3.3 ship Swift Testing as a framework.
# SwiftPM supplies -I for this directory but omits -F and the interop library.
clt=/Library/Developer/CommandLineTools
if [ -z "${DEVELOPER_DIR:-}" ] && [ -d "$clt/Library/Developer/Frameworks/Testing.framework" ]; then
    export DEVELOPER_DIR="$clt"
fi
developer="${DEVELOPER_DIR:-}/Library/Developer"
if [ -d "$developer/Frameworks/Testing.framework" ]; then
    set -- -Xswiftc "-F$developer/Frameworks" \
        -Xlinker -rpath -Xlinker "$developer/Frameworks" \
        -Xlinker -rpath -Xlinker "$developer/usr/lib" "$@"
fi

exec swift test --disable-xctest "$@"
