// swift-tools-version: 6.2
// Локальный пакет приложения: Core и по одной цели на модуль.
// Модули зависят только от Core и не знают друг о друге.

import PackageDescription

let isolation: [SwiftSetting] = [
    .defaultIsolation(MainActor.self),
]

let package = Package(
    name: "MMPKit",
    defaultLocalization: "ru",
    platforms: [.macOS("15.0")],
    products: [
        .library(name: "Core", targets: ["Core"]),
        .library(name: "TestModules", targets: ["TestModules"]),
        .library(name: "MacFixes", targets: ["MacFixes"]),
        .library(name: "Input", targets: ["Input"]),
        .library(name: "Clipboard", targets: ["Clipboard"]),
        .library(name: "Notch", targets: ["Notch"]),
        .library(name: "Windows", targets: ["Windows"]),
        .library(name: "Capture", targets: ["Capture"]),
        .library(name: "Cleaner", targets: ["Cleaner"]),
        .library(name: "Launcher", targets: ["Launcher"]),
        .library(name: "MacSystem", targets: ["MacSystem"]),
        .library(name: "Dock", targets: ["Dock"]),
        .library(name: "FaceUnlock", targets: ["FaceUnlock"]),
    ],
    dependencies: [
        .package(url: "https://github.com/sindresorhus/KeyboardShortcuts", from: "2.3.0"),
        .package(url: "https://github.com/groue/GRDB.swift", from: "7.0.0"),
    ],
    targets: [
        .target(
            name: "Core",
            dependencies: ["KeyboardShortcuts"],
            swiftSettings: isolation
        ),
        .target(
            name: "MacFixes",
            dependencies: ["Core"],
            swiftSettings: isolation
        ),
        .target(
            name: "Input",
            dependencies: ["Core", "KeyboardShortcuts"],
            swiftSettings: isolation
        ),
        .target(
            name: "Clipboard",
            dependencies: ["Core", "KeyboardShortcuts", .product(name: "GRDB", package: "GRDB.swift")],
            swiftSettings: isolation
        ),
        .target(
            name: "Notch",
            dependencies: ["Core"],
            swiftSettings: isolation
        ),
        .target(
            name: "Windows",
            dependencies: ["Core", "KeyboardShortcuts"],
            swiftSettings: isolation
        ),
        .target(
            name: "Capture",
            dependencies: ["Core", "KeyboardShortcuts"],
            // Сшивка снимка с прокруткой перебирает миллионы пикселей на кадр: без оптимизации (отладочная
            // сборка) кадр сшивается 300 мс вместо ~10, и прокрутка «обгоняет» снимки.
            swiftSettings: isolation + [.unsafeFlags(["-O"])]
        ),
        .target(
            name: "Cleaner",
            dependencies: ["Core"],
            // Подсчёт размеров обходит сотни тысяч файлов.
            swiftSettings: isolation + [.unsafeFlags(["-O"])]
        ),
        .target(
            name: "Launcher",
            dependencies: ["Core", "KeyboardShortcuts"],
            swiftSettings: isolation
        ),
        .target(
            name: "MacSystem",
            dependencies: ["Core"],
            swiftSettings: isolation
        ),
        .target(
            name: "Dock",
            dependencies: ["Core"],
            swiftSettings: isolation
        ),
        .target(
            name: "FaceUnlock",
            dependencies: ["Core"],
            swiftSettings: isolation
        ),
        .target(
            name: "TestModules",
            dependencies: ["Core"],
            swiftSettings: isolation
        ),
        .testTarget(
            name: "MMPKitTests",
            dependencies: [
                "Core",
                "Cleaner",
                "Clipboard",
                "Windows",
                "Input",
                "Dock",
                "Capture",
                "Notch",
                "MacFixes",
                "FaceUnlock",
                .product(name: "GRDB", package: "GRDB.swift"),
            ],
            swiftSettings: isolation
        ),
    ],
    swiftLanguageModes: [.v6]
)
