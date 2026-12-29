// swift-tools-version: 6.2
import PackageDescription

let stage = Context.environment["SUDORA_STAGE"] ?? "reading"
let settings: [SwiftSetting] = switch stage {
case "reading": []
case "full": [.define("CHANGES")]
default: fatalError("SUDORA_STAGE must be reading or full.")
}

let package = Package(
    name: "Sudora",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "SudoraCore", resources: [.embedInCode("Resources/inbox.json")], swiftSettings: settings),
        .testTarget(name: "SudoraCoreTests", dependencies: ["SudoraCore"],
                    exclude: ["practice_server.py"], swiftSettings: settings)
    ]
)

#if os(macOS)
package.dependencies.append(.package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.1"))
package.targets.append(.executableTarget(name: "Sudora",
                                         dependencies: ["SudoraCore", .product(name: "Sparkle", package: "Sparkle")],
                                         swiftSettings: settings,
                                         linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]))
#endif
