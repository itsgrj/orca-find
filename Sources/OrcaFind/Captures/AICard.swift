import AppKit

/// The picture "Copy with details" puts on the clipboard: the capture, with a strip underneath holding the title,
/// what you said, the links and tags.
///
/// Chat apps (Claude, ChatGPT, Slack…) keep only the picture when one paste carries a picture and text together,
/// and they take only the first file, so the words travel inside the picture. The strip is always light, in plain
/// system type, because it's made to be read (by people and by AI), whatever the app's theme.
enum AICard {
    /// Card width in pixels: the picture's own width, kept between these. Small pictures sit centred at their
    /// real size (never blown up); big ones are scaled down so the words stay large once a chat app shrinks it.
    static let minWidth: CGFloat = 1000
    static let maxWidth: CGFloat = 1500
    /// Very tall pictures are scaled down to this height so the words underneath don't get tiny.
    static let maxPictureHeight: CGFloat = 1400
    /// Longer notes are cut short with "…" (the full words still go along as plain text).
    static let maxNoteLength = 3000

    static func png(for c: Capture) -> Data? {
        guard let src = CGImageSourceCreateWithURL(c.imageURL as CFURL, nil),
              let picture = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        return render(c, picture: picture)?.representation(using: .png, properties: [:])
    }

    static func render(_ c: Capture, picture: CGImage) -> NSBitmapImageRep? {
        let pw = CGFloat(picture.width), ph = CGFloat(picture.height)
        let width = min(max(pw, minWidth), maxWidth).rounded()

        // Picture band: edge to edge when the picture is wide enough, otherwise centred on a soft grey with room around it.
        let inset: CGFloat = pw >= width ? 0 : 32
        let scale = min(1, (width - inset * 2) / pw, maxPictureHeight / ph)
        let drawn = CGSize(width: max(1, (pw * scale).rounded()), height: max(1, (ph * scale).rounded()))
        let bandHeight = max(drawn.height + inset * 2, 120)

        // Words.
        let pad: CGFloat = 48
        let textWidth = width - pad * 2
        var blocks: [(NSAttributedString, CGFloat)] = []   // (text, space above)
        let title = c.title.trimmingCharacters(in: .whitespacesAndNewlines)
        blocks.append((text(title.isEmpty ? "Capture" : title, size: 34, weight: .semibold, color: 0x111827), 0))

        let note = c.note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !note.isEmpty {
            let shown = note.count > maxNoteLength ? String(note.prefix(maxNoteLength)) + "…" : note
            blocks.append((label(c.noteTyped ? "MY NOTE" : "WHAT I SAID"), 28))
            blocks.append((text("“\(shown)”", size: 28, color: 0x1F2937, lineHeight: 1.35), 8))
        }

        let links = c.linkItems
        if !links.isEmpty {
            blocks.append((label(links.count == 1 ? "LINK" : "LINKS"), 28))
            for (i, l) in links.enumerated() {
                let s = NSMutableAttributedString(attributedString: text(l.url, size: 24, color: 0x1D4ED8, wrapAnywhere: true))
                s.append(text("\n\(l.label)", size: 20, color: 0x6B7280))
                blocks.append((s, i == 0 ? 8 : 16))
            }
        }

        if !c.tagList.isEmpty {
            blocks.append((text(c.tagList.map { "#" + $0 }.joined(separator: "   "), size: 24, color: 0x374151, lineHeight: 1.3), 24))
        }

        var footer = ["From \(c.sourceLabel)"]
        if let app = c.sourceApp, app != c.sourceLabel { footer[0] += " (\(app))" }
        let df = DateFormatter(); df.dateStyle = .medium; df.timeStyle = .short
        footer.append("Saved \(df.string(from: c.created))")
        if let col = c.collection, !col.isEmpty { footer.append("Collection: \(col)") }
        if let r = c.reminderDate { footer.append("Reminder: \(df.string(from: r))") }
        blocks.append((text(footer.joined(separator: "  ·  "), size: 20, color: 0x6B7280, lineHeight: 1.3), 28))

        // Laid out once with TextKit and drawn from the same layout, so the measured height is exactly what's drawn.
        let measured = blocks.map { b -> Laid in
            let storage = NSTextStorage(attributedString: b.0)
            let container = NSTextContainer(size: NSSize(width: textWidth, height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            let lm = NSLayoutManager()
            lm.addTextContainer(container)
            storage.addLayoutManager(lm)
            lm.ensureLayout(for: container)
            return Laid(storage: storage, manager: lm, container: container, above: b.1,
                        height: lm.usedRect(for: container).height.rounded(.up))
        }
        let stripHeight = pad * 0.85 + measured.reduce(0) { $0 + $1.above + $1.height } + pad * 0.85
        let height = bandHeight + 1 + stripHeight

        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width), pixelsHigh: Int(height),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        rep.size = NSSize(width: width, height: height)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = ctx
        ctx.imageInterpolation = .high
        let cg = ctx.cgContext
        // Top-down positions, drawn in AppKit's bottom-up space.
        func flip(_ top: CGFloat, _ h: CGFloat) -> CGFloat { height - top - h }

        cg.setFillColor(NSColor.white.cgColor)
        cg.fill(CGRect(x: 0, y: 0, width: width, height: height))
        cg.setFillColor(NSColor(hex: 0xF1F2F4).cgColor)
        cg.fill(CGRect(x: 0, y: flip(0, bandHeight), width: width, height: bandHeight))
        let px = ((width - drawn.width) / 2).rounded(), py = ((bandHeight - drawn.height) / 2).rounded()
        cg.draw(picture, in: CGRect(x: px, y: flip(py, drawn.height), width: drawn.width, height: drawn.height))
        cg.setFillColor(NSColor(hex: 0xE5E7EB).cgColor)
        cg.fill(CGRect(x: 0, y: flip(bandHeight, 1), width: width, height: 1))

        // Text in a top-down (flipped) context.
        cg.saveGState()
        cg.translateBy(x: 0, y: height); cg.scaleBy(x: 1, y: -1)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
        var y = bandHeight + 1 + pad * 0.85
        for b in measured {
            y += b.above
            b.manager.drawGlyphs(forGlyphRange: b.manager.glyphRange(for: b.container), at: NSPoint(x: pad, y: y))
            y += b.height
        }
        cg.restoreGState()
        return rep
    }

    private struct Laid {
        let storage: NSTextStorage   // keeps the layout alive
        let manager: NSLayoutManager
        let container: NSTextContainer
        let above: CGFloat
        let height: CGFloat
    }

    private static func label(_ s: String) -> NSAttributedString {
        NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: 18, weight: .semibold),
                                                   .foregroundColor: NSColor(hex: 0x6B7280), .kern: 1.2])
    }

    private static func text(_ s: String, size: CGFloat, weight: NSFont.Weight = .regular, color: UInt32,
                             lineHeight: CGFloat = 1.25, wrapAnywhere: Bool = false) -> NSAttributedString {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = wrapAnywhere ? .byCharWrapping : .byWordWrapping
        p.lineHeightMultiple = lineHeight
        p.baseWritingDirection = .natural
        return NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight),
                                                          .foregroundColor: NSColor(hex: color), .paragraphStyle: p])
    }
}
