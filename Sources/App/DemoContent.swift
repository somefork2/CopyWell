#if DEBUG
import AppKit
import SwiftData

/// Sample history used for App Store screenshots.
///
/// Screenshots must never show a real person's clipboard, so demo mode runs
/// against a separate in-memory store and the clipboard monitor stays off. The
/// content below is invented, and chosen to look like an ordinary working day.
enum DemoContent {
    static var isActive: Bool { CommandLine.arguments.contains("--demo-content") }

    struct Sample {
        let type: ContentType
        let text: String
        let app: String
        let minutesAgo: Int
        var url: String? = nil
        var favourite: Bool = false
        var category: String = "uncategorized"
        var tags: [String] = []
    }

    static let samples: [Sample] = [
        Sample(type: .code,
               text: "let total = items.reduce(0) { $0 + $1.amount }",
               app: "Xcode", minutesAgo: 1, category: "code", tags: ["Swift"]),
        Sample(type: .url,
               text: "https://developer.apple.com/documentation/swiftui/imagerenderer",
               app: "Safari", minutesAgo: 4,
               url: "https://developer.apple.com/documentation/swiftui/imagerenderer",
               category: "links"),
        Sample(type: .email,
               text: "dana.whitfield@northstarlabs.com",
               app: "Mail", minutesAgo: 9, category: "contacts", tags: ["Email"]),
        Sample(type: .text,
               text: "Thanks for the quick turnaround — the revised figures are attached, and I have signed off on the Q3 numbers.",
               app: "Slack", minutesAgo: 14),
        Sample(type: .text,
               text: "Northstar Labs\n144 Bridge Street, Suite 12\nEdinburgh EH1 2QN",
               app: "Notes", minutesAgo: 22, favourite: true, category: "addresses"),
        Sample(type: .color,
               text: "#2F6FED",
               app: "Figma", minutesAgo: 31, category: "code"),
        Sample(type: .text,
               text: "Invoice 2026-0418 · Due 30 September · £4,250.00",
               app: "Numbers", minutesAgo: 47, tags: ["Money", "Date"]),
        Sample(type: .url,
               text: "https://github.com/northstar/ledger/pull/318",
               app: "Safari", minutesAgo: 58,
               url: "https://github.com/northstar/ledger/pull/318",
               category: "links"),
        Sample(type: .code,
               text: "docker compose up --build -d",
               app: "Terminal", minutesAgo: 71, category: "code"),
        Sample(type: .phoneNumber,
               text: "+44 131 496 0912",
               app: "Contacts", minutesAgo: 96, category: "contacts", tags: ["Phone"]),
        Sample(type: .text,
               text: "Kind regards,\nAlex Everett\nHead of Product, Northstar Labs",
               app: "Mail", minutesAgo: 120, favourite: true),
        Sample(type: .text,
               text: "The meeting moved to Thursday at 15:00. Same room.",
               app: "Messages", minutesAgo: 155),
    ]

    /// Two invented pictures, one larger than most screens and one small, both
    /// with text in them.
    @MainActor
    private static func seedPictures(into context: ModelContext) {
        let pictures: [(size: CGSize, title: String, lines: [String], minutes: Double)] = [
            (CGSize(width: 1600, height: 1000), "Release plan", ["Design review — Tuesday", "Beta to 200 testers", "Launch on the 18th"], 2.5),
            (CGSize(width: 300, height: 180), "Table 12", ["19:30, two guests"], 12),
        ]
        for picture in pictures {
            let image = NSImage(size: picture.size, flipped: true) { rect in
                NSGradient(colors: [NSColor(srgbRed: 0.98, green: 0.72, blue: 0.42, alpha: 1),
                                    NSColor(srgbRed: 0.55, green: 0.36, blue: 0.68, alpha: 1)])?.draw(in: rect, angle: 60)
                let unit = rect.height / 10
                let card = rect.insetBy(dx: unit * 1.2, dy: unit * 1.2)
                NSColor.white.setFill()
                NSBezierPath(roundedRect: card, xRadius: unit * 0.4, yRadius: unit * 0.4).fill()
                (picture.title as NSString).draw(at: CGPoint(x: card.minX + unit, y: card.minY + unit * 0.8), withAttributes: [
                    .font: NSFont.systemFont(ofSize: unit * 1.1, weight: .bold), .foregroundColor: NSColor.black])
                for (index, line) in picture.lines.enumerated() {
                    (line as NSString).draw(at: CGPoint(x: card.minX + unit, y: card.minY + unit * (2.9 + CGFloat(index) * 1.2)), withAttributes: [
                        .font: NSFont.systemFont(ofSize: unit * 0.66), .foregroundColor: NSColor.darkGray])
                }
                return true
            }
            guard let data = ImageStore.png(from: image, maxSize: nil), let decoded = NSImage(data: data) else { continue }
            let hash = ContentHasher.hash(text: nil, url: nil, imageData: data)
            let name = "\(hash.prefix(32)).png"
            ImageStore.write(data: data, fileName: name)
            let item = ClipboardItem(contentType: .image, contentHash: hash, imageFileName: name, sourceApp: "Keynote")
            item.createdAt = Date().addingTimeInterval(-picture.minutes * 60)
            item.imageThumbnail = ImageStore.thumbnail(from: decoded)
            let pixels = ImageStore.pixelSize(of: decoded)
            item.pixelWidth = Int(pixels.width)
            item.pixelHeight = Int(pixels.height)
            item.imageByteSize = data.count
            item.extractedText = ([picture.title] + picture.lines).joined(separator: "\n")
            context.insert(item)
        }
    }

    /// Fills a fresh context with the sample history and two pinboards.
    @MainActor
    static func seed(into context: ModelContext) {
        let snippets = Pinboard(name: "Snippets", icon: "chevron.left.forwardslash.chevron.right", color: "purple")
        snippets.sortOrder = 0
        let replies = Pinboard(name: "Replies", icon: "text.bubble", color: "teal")
        replies.sortOrder = 1
        context.insert(snippets)
        context.insert(replies)

        for (index, sample) in samples.enumerated() {
            let item = ClipboardItem(
                contentType: sample.type,
                contentHash: ContentHasher.hash(text: sample.text, url: sample.url, imageData: nil),
                text: sample.text,
                url: sample.url,
                sourceApp: sample.app,
                sourceAppBundleId: nil
            )
            let moment = Date().addingTimeInterval(-Double(sample.minutesAgo) * 60)
            item.createdAt = moment
            item.updatedAt = moment
            item.isFavorite = sample.favourite
            item.category = sample.category
            item.tags = sample.tags
            item.useCount = max(0, 9 - index)
            if sample.app == "Xcode" || sample.app == "Terminal" { item.pinboard = snippets }
            if index == 10 { item.pinboard = replies }
            context.insert(item)
        }
        seedPictures(into: context)
        try? context.save()
    }
}
#endif
