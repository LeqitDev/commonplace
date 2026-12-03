#!/bin/sh
# Type-checks the app sources without Xcode: as Mac Catalyst against the Command Line Tools'
# macOS SDK, which carries UIKit, PencilKit, SwiftUI, WebKit and PDFKit for Catalyst. Not a build
# (no iOS SDK, no signing), but it catches type and concurrency errors.
cd "$(dirname "$0")" || exit 1
unset SDKROOT MACOSX_DEPLOYMENT_TARGET DEVELOPER_DIR
CLT=/Library/Developer/CommandLineTools
SDK=$(ls -d $CLT/SDKs/MacOSX2*.sdk | sort -V | tail -1)
IOS=$SDK/System/iOSSupport
OUT=$(mktemp -d)
set -- -swift-version 6 -target arm64-apple-ios26.0-macabi -sdk "$SDK" \
	-Fsystem "$IOS/System/Library/Frameworks" -I "$IOS/usr/lib/swift"
"$CLT/usr/bin/swiftc" "$@" -parse-as-library -emit-module -module-name CommonplaceKit \
	-emit-module-path "$OUT/CommonplaceKit.swiftmodule" CommonplaceKit/Sources/CommonplaceKit/*.swift &&
	"$CLT/usr/bin/swiftc" "$@" -default-isolation MainActor -I "$OUT" -typecheck -parse-as-library \
		$(find App -name '*.swift') && echo "App type-checks."
