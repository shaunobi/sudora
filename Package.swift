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
        .target(name: "SudoraCore", resources: [.embedInCode("Resources/inbox.json"), .embedInCode("Resources/whats-new.json")], swiftSettings: settings),
        .testTarget(name: "SudoraCoreTests", dependencies: ["SudoraCore"],
                    exclude: ["practice_server.py"], swiftSettings: settings)
    ]
)

#if os(macOS)
package.targets.append(.executableTarget(name: "Sudora", dependencies: ["SudoraCore"], swiftSettings: settings))
#endif
