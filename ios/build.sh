#!/bin/sh
# xcodebuild for the Simulator, in a clean environment: a Nix shell exports CC, LD=ld, SDKROOT …,
# which xcodebuild takes as build settings (the link step then fails). Extra arguments are passed on.
# The app lands in ios/build/Build/Products/Debug-iphonesimulator/Commonplace.app.
cd "$(dirname "$0")" || exit 1
exec env -i HOME="$HOME" USER="$USER" PATH=/usr/bin:/bin:/usr/sbin:/sbin \
	DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
	xcodebuild -project Commonplace.xcodeproj -scheme Commonplace \
	-destination 'generic/platform=iOS Simulator' -derivedDataPath build "$@" build
