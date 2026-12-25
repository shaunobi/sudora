// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Sudora",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "SudoraCore", resources: [.process("Resources")]),
        .testTarget(name: "SudoraCoreTests", dependencies: ["SudoraCore"])
    ]
)

#if os(macOS)
package.targets.append(.executableTarget(name: "Sudora", dependencies: ["SudoraCore"]))
#endif
