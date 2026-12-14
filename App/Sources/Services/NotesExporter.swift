import AppKit
import UniformTypeIdentifiers
import LessonNotesCore

/// Turns notes (title + Markdown) into a designed A4 PDF or a Word document.
@MainActor
enum NotesExporter {
    struct Document {
        var title: String
        /// Small line above the title, e.g. "Parents' meeting · 15 November 2026".
        var eyebrow: String
        var markdown: String
    }

    enum Target { case pdf, word }

    /// Marks headings so a page never ends with one.
    static let keepWithNext = NSAttributedString.Key("LessonNotesKeepWithNext")

    // MARK: Palette (fixed: documents are always light)

    static let forest = NSColor(hex: 0x2F4135)
    static let sage = NSColor(hex: 0x9FB096)
    static let sageInk = NSColor(hex: 0x4D6B4A)
    static let sand = NSColor(hex: 0xEFE4D3)
    static let ink = NSColor(hex: 0x23302A)
    static let ink2 = NSColor(hex: 0x5F6B64)
    static let ink3 = NSColor(hex: 0x9BA39D)
    static let line = NSColor(hex: 0xE5DFD3)
    static let paper = NSColor(hex: 0xFBF9F5)

    // MARK: Fonts

    static func serif(_ size: CGFloat, for target: Target) -> NSFont {
        if target == .pdf, let f = FontLoader.serif(size) { return f }
        return NSFont(name: "Georgia", size: size) ?? NSFont.systemFont(ofSize: size)
    }

    static func body(_ size: CGFloat, for target: Target, bold: Bool = false, italic: Bool = false) -> NSFont {
        var f: NSFont = target == .pdf ? NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
                                       : (NSFont(name: bold ? "HelveticaNeue-Medium" : "HelveticaNeue", size: size) ?? NSFont.systemFont(ofSize: size))
        if italic { f = NSFontManager.shared.convert(f, toHaveTrait: .italicFontMask) }
        if bold && target == .word { f = NSFontManager.shared.convert(f, toHaveTrait: .boldFontMask) }
        return f
    }

    // MARK: Building the text

    static func paragraph(spacingBefore: CGFloat = 0, after: CGFloat = 6, indent: CGFloat = 0, firstIndent: CGFloat? = nil,
                          lineHeight: CGFloat = 1.32, tab: CGFloat? = nil) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.paragraphSpacingBefore = spacingBefore
        p.paragraphSpacing = after
        p.headIndent = indent
        p.firstLineHeadIndent = firstIndent ?? indent
        p.lineHeightMultiple = lineHeight
        if let tab { p.tabStops = [NSTextTab(textAlignment: .left, location: tab)]; p.defaultTabInterval = tab }
        return p
    }

    /// Inline Markdown (bold, italic, code, links) on a base style.
    static func inline(_ s: String, font: NSFont, color: NSColor, target: Target) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let parsed = (try? AttributedString(markdown: s, options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(s)
        for run in parsed.runs {
            let text = String(parsed[run.range].characters)
            var f = font
            var c = color
            if let intent = run.inlinePresentationIntent {
                if intent.contains(.stronglyEmphasized) { f = NSFontManager.shared.convert(f, toHaveTrait: .boldFontMask) }
                if intent.contains(.emphasized) { f = NSFontManager.shared.convert(f, toHaveTrait: .italicFontMask) }
                if intent.contains(.code) { f = NSFont.monospacedSystemFont(ofSize: font.pointSize * 0.92, weight: .regular) }
            }
            var attrs: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: c]
            if let link = run.link { c = sageInk; attrs[.foregroundColor] = c; attrs[.link] = link }
            out.append(NSAttributedString(string: text, attributes: attrs))
        }
        return out
    }

    static func body(_ doc: Document, target: Target) -> NSAttributedString {
        let s = NSMutableAttributedString()
        let bodyFont = body(target == .pdf ? 10.5 : 11, for: target)
        func add(_ text: NSAttributedString, _ style: NSParagraphStyle) {
            let m = NSMutableAttributedString(attributedString: text)
            m.append(NSAttributedString(string: "\n"))
            m.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: m.length))
            s.append(m)
        }
        if target == .word {
            // Word has no header band: title and eyebrow open the document.
            add(NSAttributedString(string: doc.eyebrow.uppercased(), attributes: [.font: body(9, for: target, bold: true), .foregroundColor: sageInk, .kern: 1.2]),
                paragraph(after: 2))
            add(NSAttributedString(string: doc.title, attributes: [.font: serif(26, for: target), .foregroundColor: forest]), paragraph(after: 14, lineHeight: 1.1))
        }
        let blocks = MarkdownBlocks.parse(doc.markdown)
        for (i, b) in blocks.enumerated() {
            switch b {
            case .heading(let level, let t):
                let size: CGFloat = level <= 2 ? (target == .pdf ? 17 : 16) : 13
                let font = level <= 2 ? serif(size, for: target) : body(11.5, for: target, bold: true)
                let heading = NSMutableAttributedString(attributedString: inline(t, font: font, color: level <= 2 ? forest : ink, target: target))
                heading.addAttribute(keepWithNext, value: true, range: NSRange(location: 0, length: heading.length))
                add(heading, paragraph(spacingBefore: i == 0 ? 0 : (level <= 2 ? 14 : 8), after: level <= 2 ? 5 : 3, lineHeight: 1.15))
            case .paragraph(let t):
                add(inline(t, font: bodyFont, color: ink, target: target), paragraph(after: 7))
            case .list(let items):
                for (n, it) in items.enumerated() {
                    var text = it.text
                    var marker = it.ordered ? "\(it.number ?? n + 1)." : "•"
                    var markerColor = sageInk
                    if text.hasPrefix("[ ] ") { marker = "☐"; text.removeFirst(4) }
                    else if text.lowercased().hasPrefix("[x] ") { marker = "☑"; text.removeFirst(4); markerColor = sage }
                    let indent = 18 + CGFloat(it.level) * 16
                    let line = NSMutableAttributedString(string: marker + "\t", attributes: [.font: bodyFont, .foregroundColor: markerColor])
                    line.append(inline(text, font: bodyFont, color: ink, target: target))
                    add(line, paragraph(after: n == items.count - 1 ? 8 : 3, indent: indent, firstIndent: indent - 16, tab: indent))
                }
            case .quote(let t):
                add(inline(t, font: body(10.5, for: target, italic: true), color: ink2, target: target), paragraph(after: 8, indent: 18))
            case .code(let t):
                add(NSAttributedString(string: t, attributes: [.font: NSFont.monospacedSystemFont(ofSize: 9.5, weight: .regular), .foregroundColor: ink]),
                    paragraph(after: 8, indent: 12))
            case .table(let header, let rows):
                if target == .word {
                    // Word drops Cocoa text tables, so rows are laid out with tab stops instead.
                    let cols = max(header.count, rows.map(\.count).max() ?? 0)
                    let width: CGFloat = 450
                    let p = NSMutableParagraphStyle()
                    p.tabStops = (1..<max(cols, 1)).map { NSTextTab(textAlignment: .left, location: width / CGFloat(max(cols, 1)) * CGFloat($0)) }
                    p.paragraphSpacing = 3
                    for (r, row) in ([header] + rows).enumerated() {
                        let line = NSMutableAttributedString()
                        for (c, cell) in row.enumerated() {
                            if c > 0 { line.append(NSAttributedString(string: "\t", attributes: [.font: bodyFont])) }
                            line.append(inline(cell, font: r == 0 ? body(11, for: target, bold: true) : bodyFont, color: r == 0 ? forest : ink, target: target))
                        }
                        let style = (p.mutableCopy() as! NSMutableParagraphStyle)
                        if r == rows.count { style.paragraphSpacing = 10 }
                        add(line, style)
                    }
                } else {
                    s.append(table(header: header, rows: rows, font: bodyFont, target: target))
                }
            case .rule:
                add(NSAttributedString(string: "                                        ", attributes: [.font: bodyFont, .strikethroughStyle: NSUnderlineStyle.single.rawValue, .strikethroughColor: line]),
                    paragraph(spacingBefore: 4, after: 8))
            }
        }
        return s
    }

    static func table(header: [String], rows: [[String]], font: NSFont, target: Target) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let cols = max(header.count, rows.map(\.count).max() ?? 0)
        guard cols > 0 else { return out }
        let t = NSTextTable()
        t.numberOfColumns = cols
        t.collapsesBorders = true
        t.setContentWidth(100, type: .percentageValueType)
        let all = [header] + rows
        for (r, row) in all.enumerated() {
            for c in 0..<cols {
                let block = NSTextTableBlock(table: t, startingRow: r, rowSpan: 1, startingColumn: c, columnSpan: 1)
                block.setWidth(5, type: .absoluteValueType, for: .padding)
                block.setWidth(0.5, type: .absoluteValueType, for: .border)
                block.setBorderColor(line)
                if r == 0 { block.backgroundColor = sand }
                let p = NSMutableParagraphStyle()
                p.textBlocks = [block]
                p.lineHeightMultiple = 1.2
                let cell = c < row.count ? row[c] : ""
                let text = NSMutableAttributedString(attributedString: inline(cell, font: r == 0 ? body(font.pointSize, for: target, bold: true) : font,
                                                                             color: ink, target: target))
                text.append(NSAttributedString(string: "\n"))
                text.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: text.length))
                out.append(text)
            }
        }
        let gap = NSMutableAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: 4)])
        out.append(gap)
        return out
    }

    // MARK: Word

    static func wordData(_ doc: Document) throws -> Data {
        let text = body(doc, target: .word)
        return try text.data(from: NSRange(location: 0, length: text.length),
                             documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML,
                                                  .title: doc.title, .author: "Lesson Notes"])
    }

    // MARK: PDF

    static let page = CGSize(width: 595.28, height: 841.89)   // A4
    static let margin: CGFloat = 56
    static let bandHeight: CGFloat = 150
    static let footerHeight: CGFloat = 40

    static func pdfData(_ doc: Document) -> Data {
        let storage = NSTextStorage(attributedString: body(doc, target: .pdf))
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let width = page.width - margin * 2
        let firstTop = bandHeight + 30
        let otherTop = margin + 22
        let bottom = page.height - margin - footerHeight + 18
        var containers: [NSTextContainer] = []
        while containers.count < 300 {
            let top = containers.isEmpty ? firstTop : otherTop
            let c = NSTextContainer(size: CGSize(width: width, height: bottom - top))
            c.lineFragmentPadding = 0
            layout.addTextContainer(c)
            containers.append(c)
            var range = layout.glyphRange(for: c)
            if NSMaxRange(range) >= layout.numberOfGlyphs { break }
            // A heading at the foot of a page moves to the next page with its text.
            repeat {
                let chars = layout.characterRange(forGlyphRange: range, actualGlyphRange: nil)
                guard chars.length > 0 else { break }
                let text = storage.string as NSString
                let last = text.paragraphRange(for: NSRange(location: NSMaxRange(chars) - 1, length: 0))
                guard last.location > chars.location, storage.attribute(keepWithNext, at: last.location, effectiveRange: nil) != nil,
                      text.character(at: last.location) != 0x0C else { break }
                // A form feed is a container break: the heading starts the next page.
                let attrs = storage.attributes(at: last.location, effectiveRange: nil)
                storage.insert(NSAttributedString(string: "\u{000C}", attributes: attrs), at: last.location)
                range = layout.glyphRange(for: c)
            } while false
            if NSMaxRange(range) >= layout.numberOfGlyphs { break }
        }

        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: page)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &box,
                                  [kCGPDFContextTitle as String: doc.title, kCGPDFContextCreator as String: "Lesson Notes"] as CFDictionary) else { return Data() }
        for (i, c) in containers.enumerated() {
            ctx.beginPDFPage(nil)
            ctx.saveGState()
            ctx.translateBy(x: 0, y: page.height)
            ctx.scaleBy(x: 1, y: -1)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
            paper.setFill()
            NSRect(origin: .zero, size: page).fill()
            if i == 0 { drawBand(doc) } else { drawRunningHead(doc) }
            drawFooter(page: i + 1, of: containers.count)
            let range = layout.glyphRange(for: c)
            let origin = CGPoint(x: margin, y: i == 0 ? firstTop : otherTop)
            layout.drawBackground(forGlyphRange: range, at: origin)
            layout.drawGlyphs(forGlyphRange: range, at: origin)
            NSGraphicsContext.restoreGraphicsState()
            ctx.restoreGState()
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return data as Data
    }

    /// Forest-green band with hills and a low sun, eyebrow and title (first page).
    static func drawBand(_ doc: Document) {
        let band = NSRect(x: 0, y: 0, width: page.width, height: bandHeight)
        forest.setFill()
        band.fill()
        // Hills on the right, drawn in a 400 x 260 space (y down).
        let s: CGFloat = 0.62
        let dx = page.width - 400 * s + 10, dy = bandHeight - 260 * s + 20
        func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: dx + x * s, y: dy + y * s) }
        NSColor(hex: 0xE9DFC8, alpha: 0.85).setFill()
        let sunC = p(285, 92), r = 30 * s
        NSBezierPath(ovalIn: NSRect(x: sunC.x - r, y: sunC.y - r, width: r * 2, height: r * 2)).fill()
        let hills: [(CGFloat, [(NSPoint, NSPoint, NSPoint)], UInt32)] = [
            (150, [(NSPoint(x: 60, y: 120), NSPoint(x: 110, y: 128), NSPoint(x: 160, y: 140)),
                   (NSPoint(x: 210, y: 152), NSPoint(x: 260, y: 112), NSPoint(x: 320, y: 124)),
                   (NSPoint(x: 380, y: 136), NSPoint(x: 380, y: 140), NSPoint(x: 400, y: 132))], 0x56705C),
            (182, [(NSPoint(x: 70, y: 156), NSPoint(x: 120, y: 170), NSPoint(x: 190, y: 166)),
                   (NSPoint(x: 260, y: 162), NSPoint(x: 300, y: 140), NSPoint(x: 400, y: 160))], 0x6E8873),
            (212, [(NSPoint(x: 80, y: 190), NSPoint(x: 150, y: 204), NSPoint(x: 220, y: 196)),
                   (NSPoint(x: 290, y: 188), NSPoint(x: 330, y: 184), NSPoint(x: 400, y: 198))], 0x89A08B),
        ]
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: band).addClip()
        for (startY, segs, color) in hills {
            let path = NSBezierPath()
            path.move(to: p(0, startY))
            for sg in segs { path.curve(to: p(sg.2.x, sg.2.y), controlPoint1: p(sg.0.x, sg.0.y), controlPoint2: p(sg.1.x, sg.1.y)) }
            path.line(to: p(400, 400))
            path.line(to: p(0, 400))
            path.close()
            NSColor(hex: color).setFill()
            path.fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        // Text
        let eyebrow = NSAttributedString(string: doc.eyebrow.uppercased(), attributes: [
            .font: NSFont.systemFont(ofSize: 8.5, weight: .semibold), .foregroundColor: NSColor(hex: 0xCFE0C6), .kern: 1.4])
        eyebrow.draw(at: NSPoint(x: margin, y: 42))
        let titleStyle = NSMutableParagraphStyle()
        titleStyle.lineHeightMultiple = 1.05
        let title = NSAttributedString(string: doc.title, attributes: [
            .font: serif(26, for: .pdf), .foregroundColor: NSColor(hex: 0xF7F4EC), .paragraphStyle: titleStyle])
        title.draw(with: NSRect(x: margin, y: 58, width: page.width - margin * 2 - 150, height: 80),
                   options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    static func drawRunningHead(_ doc: Document) {
        let head = NSAttributedString(string: doc.title, attributes: [.font: serif(10.5, for: .pdf), .foregroundColor: ink2])
        head.draw(with: NSRect(x: margin, y: margin - 18, width: page.width - margin * 2, height: 14), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        line.setFill()
        NSRect(x: margin, y: margin, width: page.width - margin * 2, height: 0.6).fill()
    }

    static func drawFooter(page n: Int, of total: Int) {
        let y = page.height - margin + 6
        line.setFill()
        NSRect(x: margin, y: y - 10, width: page.width - margin * 2, height: 0.6).fill()
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 8), .foregroundColor: ink3]
        NSAttributedString(string: "Lesson Notes · George Hall Tuition", attributes: attrs).draw(at: NSPoint(x: margin, y: y))
        let right = NSAttributedString(string: "Page \(n) of \(total)", attributes: attrs)
        right.draw(at: NSPoint(x: page.width - margin - right.size().width, y: y))
    }

    // MARK: Saving

    static let wordType = UTType("org.openxmlformats.wordprocessingml.document") ?? .data

    /// Asks where to save, then writes the file. Returns the saved URL.
    @discardableResult
    static func export(_ doc: Document, as target: Target) throws -> URL? {
        let panel = NSSavePanel()
        panel.title = target == .pdf ? "Export as PDF" : "Export as Word document"
        panel.allowedContentTypes = [target == .pdf ? .pdf : wordType]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = fileName(doc.title) + (target == .pdf ? ".pdf" : ".docx")
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        let data = target == .pdf ? pdfData(doc) : try wordData(doc)
        try data.write(to: url, options: .atomic)
        return url
    }

    static func fileName(_ title: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\?%*|\"<>:")
        let cleaned = title.components(separatedBy: bad).joined(separator: "-").trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "Notes" : String(cleaned.prefix(120))
    }
}
