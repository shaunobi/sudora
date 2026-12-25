// swift-tools-version: 6.2
import PackageDescription

let stage = Context.environment["SUDORA_STAGE"] ?? "reading"
let settings: [SwiftSetting] = switch stage {
case "reading": []
case "testing": [.define("CHANGES")]
case "full": [.define("CHANGES"), .define("ANYONE")]
default: fatalError("SUDORA_STAGE must be reading, testing or full.")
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
package.targets.append(.executableTarget(name: "Sudora", dependencies: ["SudoraCore"], swiftSettings: settings))
#endif
