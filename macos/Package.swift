// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "novrin-journal",
    platforms: [.macOS(.v14)],
    dependencies: [.package(path: "../../novrin-kit")],
    targets: [
        // Fast also in a debug build: the tests change every byte of a file and open 20,000 entries
        .target(name: "JournalCore", swiftSettings: [.unsafeFlags(["-O"], .when(configuration: .debug))]),
        // Only for the tests: saves without end until it is killed. It is not in the app
        .executableTarget(name: "JournalHammer", dependencies: ["JournalCore"]),
        .executableTarget(name: "NovrinJournal", dependencies: [
            "JournalCore", .product(name: "NovrinKit", package: "novrin-kit"), .product(name: "NovrinUI", package: "novrin-kit"),
        ]),
        .testTarget(name: "JournalCoreTests", dependencies: ["JournalCore", "JournalHammer", "NovrinJournal"]),
        .testTarget(name: "NovrinJournalTests", dependencies: ["NovrinJournal", "JournalCore"]),
    ],
    swiftLanguageModes: [.v6]
)
