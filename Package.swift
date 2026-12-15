// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SideStoreRefreshDylib",
    platforms: [
        .iOS(.v15),
    ],
    products: [
        .library(
            name: "SideStoreRefreshDylib",
            type: .dynamic,
            targets: ["SideStoreRefreshDylib"]
        ),
    ],
    dependencies: [
        .package(
            url: "https://github.com/SideStore/SideSign.git",
            revision: "752d1ef602aa792a432ffa1e71646dc1ecf7363c"
        ),
        .package(
            url: "https://github.com/SideStore/minimuxer.git",
            revision: "f7799c48a95a09ec4c94a8df58b0a55e0d8bb2bb"
        ),
    ],
    targets: [
        .target(
            name: "SideStoreRefreshLoader",
            path: "Sources/SideStoreRefreshLoader",
            publicHeadersPath: "include"
        ),
        .target(
            name: "SideStoreRefreshDylib",
            dependencies: [
                "SideStoreRefreshLoader",
                .product(name: "SideSign", package: "SideSign"),
                .product(name: "Minimuxer", package: "minimuxer"),
            ],
            path: "Sources/SideStoreRefreshDylib"
        ),
    ]
)
