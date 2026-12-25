// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "MailTests",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(
            name: "t_mail",
            targets: ["MailTests"]
        ),
        .executable(
            name: "t_mail_live",
            targets: ["MailLiveTests"]
        ),
    ],
    dependencies: [
        .package(url: "https://github.com/swift-lco/Errors.git", branch: "master"),
        .package(url: "https://github.com/swift-lco/Writers.git", branch: "master"),
        .package(url: "https://github.com/swift-lco/Milieu.git", branch: "master"),
        .package(url: "https://github.com/lco-langs/Frame.git", branch: "master"),
        .package(url: "https://github.com/swift-lco/IO.git", branch: "master"),
        .package(url: "https://github.com/swift-lco/Primitives.git", branch: "master"),
        .package(url: "https://github.com/swift-tooling/TestFlows.git", branch: "master"),
        .package(url: "https://github.com/swift-dsl/SQLite.git", branch: "master"),
        .package(path: ".."),
    ],
    targets: [

        .executableTarget(
            name: "MailTests",
            dependencies: [
                .product(name: "Mail", package: "Mail"),
                .product(name: "Errors", package: "Errors"),
                .product(name: "MailConnection", package: "Mail"),
                .product(name: "SMTP", package: "Mail"),
                .product(name: "IMAP", package: "Mail"),
                .product(name: "MailIndex", package: "Mail"),
                .product(name: "MailFrame", package: "Mail"),
                .product(name: "Milieu", package: "Milieu"),
                .product(name: "Roots", package: "Frame"),
                .product(name: "Writers", package: "Writers"),
                .product(name: "IO", package: "IO"),
                .product(name: "Primitives", package: "Primitives"),
                .product(name: "TestFlows", package: "TestFlows"),
                .product(name: "SQLite", package: "SQLite"),
            ]
        ),

        // probes real servers without credentials; needs network
        .executableTarget(
            name: "MailLiveTests",
            dependencies: [
                .product(name: "MailConnection", package: "Mail"),
                .product(name: "SMTP", package: "Mail"),
                .product(name: "IMAP", package: "Mail"),
                .product(name: "TestFlows", package: "TestFlows"),
            ]
        ),
    ]
)
