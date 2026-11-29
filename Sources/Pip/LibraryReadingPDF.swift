import AppKit
import CoreText

/// Readable, selectable text on pages sized for a phone screen.
enum LibraryReadingPDF {
    static let version = 2
    private static let keepWithNext = NSAttributedString.Key("DoggoKeepWithNext")
    private static let linkDestination = NSAttributedString.Key("DoggoPDFLinkDestination")

    enum RenderError: LocalizedError {
        case layout

        var errorDescription: String? { "Doggo couldn’t lay out a Library PDF." }
    }

    static func render(_ record: TranscriptRecord, rawText: String, highlights: [String]) throws -> Data {
        let document = NSMutableAttributedString(string: "")
        let ink = NSColor(srgbRed: 0.13, green: 0.17, blue: 0.16, alpha: 1)
        let accent = NSColor(srgbRed: 0.17, green: 0.36, blue: 0.31, alpha: 1)
        let muted = NSColor(srgbRed: 0.34, green: 0.39, blue: 0.38, alpha: 1)

        let body = style("HelveticaNeue", 17, color: ink, spacing: 11, lineSpacing: 5)
        let heading = style("HelveticaNeue-Bold", 20, color: accent, before: 14, spacing: 7, keep: true)
        let subheading = style("HelveticaNeue-Bold", 16, color: ink, before: 7, spacing: 5, keep: true)
        let timecode = style("HelveticaNeue-Medium", 13, color: muted, before: 5, spacing: 4, keep: true)
        let metadata = style("HelveticaNeue", 12, color: muted, spacing: 7)
        let title = style("HelveticaNeue-Bold", 25, color: ink, spacing: 12)
        let link = style("HelveticaNeue-Medium", 16, color: accent, spacing: 10)
        let hasTranscript = !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        func append(_ text: String, _ attributes: [NSAttributedString.Key: Any]) {
            let trimmed = text.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }.joined(separator: "\n")
            guard !trimmed.isEmpty else { return }
            document.append(NSAttributedString(string: trimmed + "\n", attributes: attributes))
        }

        func appendLink(_ label: String, to destination: String) {
            var attributes = link
            attributes[linkDestination] = destination
            attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
            append(label, attributes)
        }

        func appendProse(_ text: String) {
            for paragraph in readingParagraphs(text) { append(paragraph, body) }
        }

        append(record.path, metadata)
        append(record.title.isEmpty ? "Untitled transcript" : record.title, title)
        if hasTranscript { appendLink("Read transcript", to: "transcript") }
        if !record.source.isEmpty { append(record.source, metadata) }
        if !record.summary.isEmpty {
            append("Overview", heading)
            appendProse(record.summary)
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
                appendProse(chapter.summary)
            }
        }
        if !record.todos.isEmpty {
            append("To-dos", heading)
            for todo in record.todos {
                let marker = record.doneTodos.contains(todo) ? "Done - " : "•  "
                append(marker + todo, body)
            }
        }
        let transcriptStart = document.length
        if hasTranscript {
            append("Full transcript", heading)
            appendLink("Back to overview", to: "overview")
            var prose = ""
            for block in TranscriptParagraphs(source: rawText, chapters: record.chapters).blocks {
                switch block.style {
                case .prose:
                    prose += block.text
                case .heading, .timecode:
                    appendProse(prose)
                    prose = ""
                    append(block.text, block.style == .heading ? subheading : timecode)
                }
            }
            appendProse(prose)
        }

        let output = NSMutableData()
        var page = CGRect(x: 0, y: 0, width: 360, height: 650)
        guard let consumer = CGDataConsumer(data: output),
              let context = CGContext(consumer: consumer, mediaBox: &page,
                                      [kCGPDFContextTitle as String: record.title] as CFDictionary) else {
            throw RenderError.layout
        }
        let margins = CGRect(x: 22, y: 39, width: 316, height: 584)
        let area = CGPath(rect: margins, transform: nil)
        let framesetter = CTFramesetterCreateWithAttributedString(document)
        var offset = 0
        var number = 1
        do {
            defer { context.closePDF() }
            while offset < document.length {
                try Task.checkCancellation()
                let sectionEnd = offset < transcriptStart ? transcriptStart : document.length
                let frame = pageFrame(framesetter, document: document, offset: offset, end: sectionEnd, area: area)
                let count = CTFrameGetVisibleStringRange(frame).length
                guard count > 0 else { throw RenderError.layout }

                context.beginPDFPage(nil)
                context.textMatrix = .identity
                let top = CGPoint(x: margins.minX, y: page.maxY)
                if offset == 0 { context.addDestination("overview" as CFString, at: top) }
                if offset == transcriptStart { context.addDestination("transcript" as CFString, at: top) }
                CTFrameDraw(frame, context)
                addLinks(from: frame, document: document, origin: margins.origin, to: context)
                context.textPosition = CGPoint(x: margins.minX, y: 20)
                CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "\(number)", attributes: metadata)), context)
                context.endPDFPage()
                offset += count
                number += 1
            }
        }
        return output as Data
    }

    /// Split long caption runs at sentence breaks or word boundaries while keeping the spoken text.
    private static func readingParagraphs(_ text: String) -> [String] {
        var result: [String] = []
        for line in text.split(whereSeparator: \.isNewline) {
            var remainder = line.drop(while: \.isWhitespace)
            while let limit = remainder.index(remainder.startIndex, offsetBy: 300, limitedBy: remainder.endIndex),
                  limit < remainder.endIndex {
                let preferredStart = remainder.index(remainder.startIndex, offsetBy: 135)
                let endOfSentence = remainder[preferredStart..<limit].lastIndex { character in
                    "。！？".contains(character)
                } ?? remainder[preferredStart..<limit].indices.last { index in
                    ".!?".contains(remainder[index]) && remainder[remainder.index(after: index)].isWhitespace
                }
                let end = endOfSentence.map { remainder.index(after: $0) }
                    ?? remainder[..<limit].lastIndex(where: \.isWhitespace)
                    ?? remainder[limit...].firstIndex(where: \.isWhitespace)
                    ?? remainder.endIndex
                result.append(String(remainder[..<end]))
                remainder = remainder[end...].drop(while: \.isWhitespace)
            }
            if !remainder.isEmpty { result.append(String(remainder)) }
        }
        return result
    }

    private static func addLinks(from frame: CTFrame, document: NSAttributedString, origin: CGPoint, to context: CGContext) {
        guard let lines = CTFrameGetLines(frame) as? [CTLine], !lines.isEmpty else { return }
        var origins = Array(repeating: CGPoint.zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: lines.count), &origins)
        for (line, position) in zip(lines, origins) {
            let location = CTLineGetStringRange(line).location
            guard location >= 0, location < document.length,
                  let destination = document.attribute(linkDestination, at: location, effectiveRange: nil) as? String else { continue }
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            let width = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
            let bounds = CGRect(x: origin.x + position.x, y: origin.y + position.y - descent,
                                width: width, height: ascent + descent).insetBy(dx: -4, dy: -5)
            context.setDestination(destination as CFString, for: bounds)
        }
    }

    private static func pageFrame(_ framesetter: CTFramesetter, document: NSAttributedString,
                                  offset: Int, end: Int, area: CGPath) -> CTFrame {
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: offset, length: end - offset), area, nil)
        let visible = CTFrameGetVisibleStringRange(frame)
        guard visible.location + visible.length < end,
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
                              spacing: CGFloat, lineSpacing: CGFloat = 3, keep: Bool = false) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.paragraphSpacingBefore = before
        paragraph.paragraphSpacing = spacing
        paragraph.lineSpacing = lineSpacing
        var result: [NSAttributedString.Key: Any] = [
            .font: NSFont(name: font, size: size) ?? .systemFont(ofSize: size),
            .foregroundColor: color, .paragraphStyle: paragraph
        ]
        if keep { result[keepWithNext] = true }
        return result
    }
}
