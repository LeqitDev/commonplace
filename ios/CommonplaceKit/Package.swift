// swift-tools-version: 6.0
// Foundation only, so `swift test` runs with the Command Line Tools and on Linux.
import PackageDescription

let package = Package(
	name: "CommonplaceKit",
	platforms: [.iOS("26.0"), .macOS(.v15)],
	products: [.library(name: "CommonplaceKit", targets: ["CommonplaceKit"])],
	targets: [
		.target(name: "CommonplaceKit"),
		.testTarget(name: "CommonplaceKitTests", dependencies: ["CommonplaceKit"]),
	]
)
