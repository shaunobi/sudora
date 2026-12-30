import AppKit
import SudoraCore
import UniformTypeIdentifiers

struct PastedPicture {
    let data: Data
    let name: String
    let type: String
    let width: Int

    init?(_ data: Data, type: UTType, name: String = "Picture") {
        guard let bitmap = NSBitmapImageRep(data: data), bitmap.size.width >= 1 else { return nil }
        let kept = [UTType.png, .jpeg, .gif].first(where: type.conforms) ?? .png
        guard let data = type.conforms(to: kept) ? data : bitmap.representation(using: .png, properties: [:]) else { return nil }
        self.data = data
        self.name = "\(name).\(kept.preferredFilenameExtension!)"
        self.type = kept.preferredMIMEType!
        width = min(Int(bitmap.size.width), 800)
    }

    static let dragged: [NSPasteboard.PasteboardType] = [.fileURL, .png, .tiff]

    @MainActor static func read(_ board: NSPasteboard) -> (pictures: [PastedPicture], files: [URL]) {
        let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        var (pictures, files): ([PastedPicture], [URL]) = ([], [])
        for url in urls {
            if let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image), let data = try? Data(contentsOf: url),
               let picture = PastedPicture(data, type: type, name: url.deletingPathExtension().lastPathComponent) { pictures.append(picture) }
            else { files.append(url) }
        }
        if !urls.isEmpty { return (pictures, files) }
        if let text = board.string(forType: .string), board.data(forType: .rtf) != nil || Writing.link(text) == nil { return ([], []) }
        for type in [UTType.png, .jpeg, .gif, .tiff] {
            if let data = board.data(forType: .init(type.identifier)), let picture = PastedPicture(data, type: type) { return ([picture], []) }
        }
        return ([], [])
    }
}

final class PictureAttachment: NSTextAttachment {
    let picture: Quote.Picture

    init(_ picture: Quote.Picture) {
        self.picture = picture
        super.init(data: nil, ofType: nil)
        image = NSImage(contentsOf: picture.file.url) ?? NSImage(systemSymbolName: "photo", accessibilityDescription: nil)
        image?.accessibilityDescription = picture.file.name
    }

    required init?(coder: NSCoder) { nil }

    override func attachmentBounds(for attributes: [NSAttributedString.Key: Any], location: any NSTextLocation, textContainer: NSTextContainer?,
                                   proposedLineFragment line: CGRect, position: CGPoint) -> CGRect {
        guard let size = image?.size, size.width > 0 else { return .zero }
        let width = min(size.width, CGFloat(picture.width ?? 800), max(40, line.width - position.x))
        return CGRect(x: 0, y: 0, width: width, height: width * size.height / size.width)
    }
}
