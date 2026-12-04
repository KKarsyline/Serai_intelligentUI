// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CardScript",
    products: [.library(name: "CardScript", targets: ["CQuickJS"])],
    targets: [
        .target(name: "CQuickJS", exclude: ["LICENSE"], publicHeadersPath: "include",
                cSettings: [.define("CONFIG_VERSION", to: "\"2026-06-04\"")])
    ]
)
