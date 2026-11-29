import AppKit
import CoreText

/// Readable, selectable text on pages sized for a phone screen.
enum LibraryReadingPDF {
    private static let keepWithNext = NSAttributedString.Key("DoggoKeepWithNext")

    enum RenderError: LocalizedError {
        case layout

        var errorDescription: String? { "Doggo couldn’t lay out a Library PDF." }
    }

    static func render(_ record: TranscriptRecord, rawText: String, highlights: [String]) throws -> Data {
        let document = NSMutableAttributedString(string: "")
        let ink = NSColor(srgbRed: 0.13, green: 0.17, blue: 0.16, alpha: 1)
        let accent = NSColor(srgbRed: 0.17, green: 0.36, blue: 0.31, alpha: 1)
        let muted = NSColor(srgbRed: 0.34, green: 0.39, blue: 0.38, alpha: 1)

        let body = style("Georgia", 12, color: ink, spacing: 8)
        let heading = style("HelveticaNeue-Bold", 16, color: accent, before: 12, spacing: 5, keep: true)
        let subheading = style("HelveticaNeue-Bold", 12, color: ink, before: 4, spacing: 4, keep: true)
        let timecode = style("HelveticaNeue-Medium", 10, color: muted, before: 5, spacing: 2, keep: true)
        let metadata = style("HelveticaNeue", 10, color: muted, spacing: 7)
        let title = style("HelveticaNeue-Bold", 23, color: ink, spacing: 11)

        func append(_ text: String, _ attributes: [NSAttributedString.Key: Any]) {
            let trimmed = text.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }.joined(separator: "\n")
            guard !trimmed.isEmpty else { return }
            document.append(NSAttributedString(string: trimmed + "\n", attributes: attributes))
        }

        append(record.path, metadata)
        append(record.title.isEmpty ? "Untitled transcript" : record.title, title)
        if !record.source.isEmpty { append(record.source, metadata) }
        if !record.summary.isEmpty {
            append("Overview", heading)
            append(record.summary, body)
        }
        if !record.keyIdeas.isEmpty {
            append("Key takeaways", heading)
            for idea in record.keyIdeas { append("•  \(idea)", body) }
        }
        if !highlights.isEmpty {
            append("Saved highlights", heading)
            for highlight in highlights { append("“\(highlight)”", body) }
        }
        if !record.chapters.isEmpty {
            append("Chapters", heading)
            for chapter in record.chapters {
                append(chapter.title, subheading)
                append(chapter.start, timecode)
                append(chapter.summary, body)
            }
        }
        if !record.todos.isEmpty {
            append("To-dos", heading)
            for todo in record.todos {
                let marker = record.doneTodos.contains(todo) ? "Done - " : "•  "
                append(marker + todo, body)
            }
        }
        if !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            append("Full transcript", heading)
            for block in TranscriptParagraphs(source: rawText, chapters: record.chapters).blocks {
                let attributes: [NSAttributedString.Key: Any]
                switch block.style {
                case .prose: attributes = body
                case .heading: attributes = subheading
                case .timecode: attributes = timecode
                }
                document.append(NSAttributedString(string: block.text, attributes: attributes))
            }
        }

        let output = NSMutableData()
        var page = CGRect(x: 0, y: 0, width: 390, height: 650)
        guard let consumer = CGDataConsumer(data: output),
              let context = CGContext(consumer: consumer, mediaBox: &page,
                                      [kCGPDFContextTitle as String: record.title] as CFDictionary) else {
            throw RenderError.layout
        }
        let area = CGPath(rect: CGRect(x: 28, y: 39, width: 334, height: 577), transform: nil)
        let framesetter = CTFramesetterCreateWithAttributedString(document)
        var offset = 0
        var number = 1
        do {
            defer { context.closePDF() }
            while offset < document.length {
                try Task.checkCancellation()
                let frame = pageFrame(framesetter, document: document, offset: offset, area: area)
                let count = CTFrameGetVisibleStringRange(frame).length
                guard count > 0 else { throw RenderError.layout }

                context.beginPDFPage(nil)
                context.textMatrix = .identity
                CTFrameDraw(frame, context)
                context.textPosition = CGPoint(x: 28, y: 20)
                CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "\(number)", attributes: metadata)), context)
                context.endPDFPage()
                offset += count
                number += 1
            }
        }
        return output as Data
    }

    private static func pageFrame(_ framesetter: CTFramesetter, document: NSAttributedString,
                                  offset: Int, area: CGPath) -> CTFrame {
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: offset, length: 0), area, nil)
        let visible = CTFrameGetVisibleStringRange(frame)
        guard visible.location + visible.length < document.length,
              let lines = CTFrameGetLines(frame) as? [CTLine] else { return frame }
        let trailingHeadings = lines.reversed().prefix { line in
            let location = CTLineGetStringRange(line).location
            return location >= offset && location < document.length
                && document.attribute(keepWithNext, at: location, effectiveRange: nil) != nil
        }
        guard let first = trailingHeadings.last else { return frame }
        let cutoff = CTLineGetStringRange(first).location
        guard cutoff > offset else { return frame }
        return CTFramesetterCreateFrame(framesetter, CFRange(location: offset, length: cutoff - offset), area, nil)
    }

    private static func style(_ font: String, _ size: CGFloat, color: NSColor, before: CGFloat = 0,
                              spacing: CGFloat, keep: Bool = false) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.paragraphSpacingBefore = before
        paragraph.paragraphSpacing = spacing
        paragraph.lineSpacing = 3
        var result: [NSAttributedString.Key: Any] = [
            .font: NSFont(name: font, size: size) ?? .systemFont(ofSize: size),
            .foregroundColor: color, .paragraphStyle: paragraph
        ]
        if keep { result[keepWithNext] = true }
        return result
    }
}
