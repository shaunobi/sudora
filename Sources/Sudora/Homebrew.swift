import Foundation

enum Homebrew {
    private static let brew = URL(fileURLWithPath: "/opt/homebrew/bin/brew")
    private static let versions = URL(fileURLWithPath: "/opt/homebrew/Caskroom/sudora")

    private static var installedThisCopy: Bool {
        let app = Bundle.main.bundleURL.resolvingSymlinksInPath().path
        let found = (try? FileManager.default.contentsOfDirectory(at: versions, includingPropertiesForKeys: nil)) ?? []
        return found.contains { $0.appendingPathComponent("Sudora.app").resolvingSymlinksInPath().path == app }
    }

    static func update(log: URL) async {
        try? await Task.sleep(for: .seconds(10))
        guard !Task.isCancelled, installedThisCopy else { return }
        FileManager.default.createFile(atPath: log.path, contents: nil, attributes: [.posixPermissions: 0o600])
        guard let output = try? FileHandle(forWritingTo: log) else { return }
        defer { try? output.close() }
        for arguments in [["update"], ["upgrade", "--cask", "shaunobi/sudora/sudora"]] {
            guard await run(arguments, output) else { return }
        }
    }

    private static func run(_ arguments: [String], _ output: FileHandle) async -> Bool {
        let process = Process()
        process.executableURL = brew
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = output
        process.qualityOfService = .background
        return await withCheckedContinuation { finished in
            process.terminationHandler = { finished.resume(returning: $0.terminationStatus == 0) }
            do { try process.run() } catch {
                process.terminationHandler = nil
                finished.resume(returning: false)
            }
        }
    }
}
