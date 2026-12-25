import Foundation

public actor DecisionJournal {
    private let directory: URL
    private var file: URL { directory.appendingPathComponent("sample-decisions-v1.jsonl") }

    public init(directory: URL) {
        self.directory = directory
    }

    public func open(navigation: Inbox.Navigation, reset: Bool = false) throws -> Inbox {
        if reset {
            do { try FileManager.default.removeItem(at: file) }
            catch CocoaError.fileNoSuchFile {}
        }
        return try Inbox(events: read(), navigation: navigation)
    }

    public func read() throws -> [Decision] {
        let data: Data
        do { data = try Data(contentsOf: file) }
        catch CocoaError.fileReadNoSuchFile { return [] }

        let end = data.lastIndex(of: 10).map { $0 + 1 } ?? 0
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        let events = try data[..<end].split(separator: 10).map {
            try decoder.decode(Decision.self, from: $0)
        }
        if end < data.count {
            let writer = try FileHandle(forWritingTo: file)
            defer { try? writer.close() }
            try writer.truncate(atOffset: UInt64(end))
        }
        return events
    }

    public func append(_ event: Decision) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        var line = try encoder.encode(event)
        line.append(10)

        let files = FileManager.default
        if !files.fileExists(atPath: file.path) {
            try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                      attributes: [.posixPermissions: 0o700])
            try Data().write(to: file, options: .withoutOverwriting)
            try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
        let writer = try FileHandle(forWritingTo: file)
        defer { try? writer.close() }
        try writer.seekToEnd()
        try writer.write(contentsOf: line)
        try writer.synchronize()
    }
}
