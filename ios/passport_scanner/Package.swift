// swift-tools-version: 5.9
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "passport_scanner",
    platforms: [
        .iOS("13.0")
    ],
    products: [
        .library(name: "passport-scanner", targets: ["passport_scanner"])
    ],
    dependencies: [
        .package(name: "FlutterFramework", path: "../FlutterFramework")
    ],
    targets: [
        // Tesseract and Leptonica as one static library; built by
        // tool/build_ios_tesseract.sh.
        .binaryTarget(
            name: "Tesseract",
            path: "Frameworks/Tesseract.xcframework"
        ),
        .target(
            name: "passport_scanner",
            dependencies: [
                .product(name: "FlutterFramework", package: "FlutterFramework"),
                "Tesseract",
            ],
            cSettings: [
                .headerSearchPath("include/passport_scanner")
            ],
            linkerSettings: [
                .linkedLibrary("c++")
            ]
        ),
    ]
)
