// swift-tools-version: 6.0

// Vendored copy of ChimeHQ/Neon at 38cf4a6a05a6aa1e038b65a16f773c77d4145efc
// (Sources + LICENSE only, unmodified). Upstream's manifest asks for
// SwiftTreeSitter `branch: "main"`, which SwiftPM can't pin from the root;
// this manifest pins every dependency to an exact commit instead.
// See docs/adr/0010-tree-sitter-file-viewer.md.

import PackageDescription

let package = Package(
	name: "Neon",
	platforms: [.macOS(.v10_15)],
	products: [
		.library(name: "Neon", targets: ["Neon"]),
	],
	dependencies: [
		.package(url: "https://github.com/ChimeHQ/SwiftTreeSitter", revision: "cbe31cb3601aa29c1f64b6e4328733511126d6d5"),
		.package(url: "https://github.com/ChimeHQ/Rearrange", exact: "2.1.1"),
	],
	targets: [
		.target(name: "RangeState", dependencies: ["Rearrange"]),
		.target(
			name: "Neon",
			dependencies: [
				"RangeState",
				"Rearrange",
				"TreeSitterClient",
				.product(name: "SwiftTreeSitterLayer", package: "SwiftTreeSitter"),
			]
		),
		.target(
			name: "TreeSitterClient",
			dependencies: [
				"RangeState",
				"Rearrange",
				.product(name: "SwiftTreeSitter", package: "SwiftTreeSitter"),
				.product(name: "SwiftTreeSitterLayer", package: "SwiftTreeSitter"),
			]
		),
	]
)
