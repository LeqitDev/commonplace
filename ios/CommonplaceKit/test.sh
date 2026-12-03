#!/bin/sh
# `swift test` for CommonplaceKit, also from a Nix shell (which points SDKROOT at its own older SDK).
# With Xcode it is plain `swift test`; with only the Command Line Tools, Swift Testing needs its
# framework paths spelled out.
cd "$(dirname "$0")" || exit 1
unset SDKROOT MACOSX_DEPLOYMENT_TARGET
if [ -d /Applications/Xcode.app ]; then
	DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer exec swift test "$@"
fi
CLT=/Library/Developer/CommandLineTools
F=$CLT/Library/Developer/Frameworks
DEVELOPER_DIR=$CLT SDKROOT=$CLT/SDKs/MacOSX.sdk exec swift test \
	-Xswiftc -F -Xswiftc "$F" -Xlinker -rpath -Xlinker "$F" \
	-Xlinker -rpath -Xlinker "$CLT/Library/Developer/usr/lib" "$@"
