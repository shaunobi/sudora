import AppKit
import CoreText
import SwiftUI
import SudoraCore

@MainActor final class ThreadPictures: ObservableObject {
    @Published private(set) var images: [String: CGImage] = [:]

    func set(_ id: String, _ image: CGImage) { images[id] = image }

    func draw(_ messages: [MailMessage], _ contents: [String: MessageContent]) async {
        if images.count > 300 { images = [:] }
        for message in messages where images[message.id] == nil {
            guard let text = contents[message.id]?.text, !text.isEmpty else { continue }
            let image = await Task.detached { Self.picture(of: text) }.value
            guard !Task.isCancelled else { return }
            if let image, images[message.id] == nil { images[message.id] = image }
        }
    }

    nonisolated private static func picture(of text: String) -> CGImage? {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 4
        let string = NSAttributedString(string: String(text.prefix(30_000)), attributes: [
            .font: NSFont.systemFont(ofSize: 16, weight: .medium), .paragraphStyle: style,
            .foregroundColor: NSColor(srgbRed: 0.125, green: 0.23, blue: 0.24, alpha: 1)
        ])
        let page: CGFloat = 675
        let setter = CTFramesetterCreateWithAttributedString(string)
        let size = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(), nil, CGSize(width: page, height: 20_000), nil)
        let scale = Minimap.content * 2 / page
        let height = min(ceil(size.height), 20_000)
        guard let context = CGContext(data: nil, width: Int(Minimap.content * 2), height: max(1, Int(height * scale)), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: scale, y: scale)
        let path = CGPath(rect: CGRect(x: 0, y: 0, width: page, height: height), transform: nil)
        CTFrameDraw(CTFramesetterCreateFrame(setter, CFRange(), path, nil), context)
        return context.makeImage()
    }
}

@MainActor
struct Minimap: View {
    nonisolated static let content: CGFloat = 70
    static let width: CGFloat = 86
    private static let heading: CGFloat = 13
    private static let gap: CGFloat = 6

    let inbox: Inbox
    let mail: MailStore
    @ObservedObject var pictures: ThreadPictures
    @ObservedObject var place: ReaderPlace
    @State private var grabbed: (offset: CGFloat, id: String)?

    private struct Block {
        let message: MailMessage
        let image: CGImage?
        let frame: CGRect
    }

    private var blocks: [Block] {
        var y = Self.gap
        return inbox.thread.messages.map { message in
            let image = pictures.images[message.id]
            let picture = image.map { CGFloat($0.height) / CGFloat($0.width) * Self.content } ?? 6
            defer { y += Self.heading + picture + Self.gap * 2 }
            return Block(message: message, image: image, frame: CGRect(x: 0, y: y, width: Self.width, height: Self.heading + picture + Self.gap))
        }
    }

    private func window(_ blocks: [Block]) -> CGRect? {
        guard let block = blocks.first(where: { $0.message.id == inbox.message.id }), place.id == block.message.id else { return nil }
        let height = block.frame.height
        return CGRect(x: 0, y: block.frame.minY + place.top * height, width: Self.width, height: max(8, (place.bottom - place.top) * height))
    }

    private func offset(_ blocks: [Block], _ window: CGRect?, height: CGFloat) -> CGFloat {
        let total = (blocks.last?.frame.maxY ?? 0) + Self.gap
        guard total > height, let window, total > window.height else { return 0 }
        return (total - height) * min(1, max(0, window.minY / (total - window.height)))
    }

    var body: some View {
        GeometryReader { bounds in
            let blocks = blocks
            let window = window(blocks)
            let offset = offset(blocks, window, height: bounds.size.height)
            Canvas { context, size in
                context.translateBy(x: 0, y: -offset)
                let visible = CGRect(x: 0, y: offset, width: size.width, height: size.height)
                for block in blocks where block.frame.intersects(visible) { draw(block, in: context) }
                if let window {
                    context.fill(Path(window), with: .color(.turquoise.opacity(0.2)))
                    context.fill(Path(CGRect(x: 0, y: window.minY, width: 2, height: window.height)), with: .color(.turquoise))
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { drag in go(to: drag.location.y, blocks, offset) }
                .onEnded { _ in grabbed = nil })
        }
        .frame(width: Self.width)
        .background(Color(white: 0.975))
        .overlay(alignment: .leading) { Divider() }
        .task(id: Loaded(thread: inbox.thread.id, messages: inbox.thread.messages.map(\.id),
                         ready: inbox.thread.messages.count { mail.contents[$0.id] != nil })) {
            await pictures.draw(inbox.thread.messages, mail.contents)
        }
        .accessibilityHidden(true)
    }

    private struct Loaded: Equatable {
        let thread: String
        let messages: [String]
        let ready: Int
    }

    private func draw(_ block: Block, in context: GraphicsContext) {
        let dot = Path(ellipseIn: CGRect(x: 8, y: block.frame.minY + 4, width: 5, height: 5))
        if block.message.unread { context.fill(dot, with: .color(.deepTurquoise)) }
        else { context.stroke(dot, with: .color(.deepTurquoise), lineWidth: 1) }
        let name = context.resolve(Text(block.message.sent ? "Me" : block.message.name).font(.system(size: 8, weight: .medium))
            .foregroundStyle(Color.secondary))
        context.drawLayer { layer in
            layer.clip(to: Path(CGRect(x: 16, y: block.frame.minY, width: Self.width - 22, height: Self.heading)))
            layer.draw(name, at: CGPoint(x: 17, y: block.frame.minY + 6.5), anchor: .leading)
        }
        if let image = block.image {
            let height = CGFloat(image.height) / CGFloat(image.width) * Self.content
            context.draw(Image(decorative: image, scale: 2), in: CGRect(x: 8, y: block.frame.minY + Self.heading, width: Self.content, height: height))
        }
    }

    private func go(to y: CGFloat, _ blocks: [Block], _ offset: CGFloat) {
        if let grabbed {
            guard grabbed.id == inbox.message.id, let block = blocks.first(where: { $0.message.id == grabbed.id }) else { return }
            mail.reader.scroll(toFraction: (y + grabbed.offset - block.frame.minY) / block.frame.height)
        } else {
            let point = y + offset
            guard let block = blocks.first(where: { point < $0.frame.maxY + Self.gap }) ?? blocks.last else { return }
            grabbed = (offset, block.message.id)
            if block.message.id == inbox.message.id {
                mail.reader.scroll(toFraction: (point - block.frame.minY) / block.frame.height)
            } else {
                mail.selectMessage(block.message.id)
            }
        }
    }
}
