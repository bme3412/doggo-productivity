import AppKit
import CoreText

/// Readable, selectable text on pages sized for a phone screen.
enum LibraryReadingPDF {
    static let version = 3
    private static let keepWithNext = NSAttributedString.Key("DoggoKeepWithNext")
    private static let linkDestination = NSAttributedString.Key("DoggoPDFLinkDestination")
    private static let destinationAnchor = NSAttributedString.Key("DoggoPDFDestinationAnchor")
    private static let codePanel = NSAttributedString.Key("DoggoPDFCodePanel")

    enum RenderError: LocalizedError {
        case layout

        var errorDescription: String? { "Doggo couldn’t lay out a Library PDF." }
    }

    static func render(_ record: TranscriptRecord, rawText: String, highlights: [String],
                       edition: LibraryReadingEdition? = nil) throws -> Data {
        let document = NSMutableAttributedString(string: "")
        let margins = CGRect(x: 22, y: 39, width: 316, height: 584)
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
        let transcript = TranscriptParagraphs(source: rawText, chapters: record.chapters, alignChapterStarts: true)
        let times = transcript.cues.map(\.seconds).sorted()
        let visibleTimes = Set(transcript.blocks.compactMap { block in
            block.style == .timecode ? seconds(in: block.text) : nil
        })
        // The nth chapter with a given title links to the nth visible heading that names it.
        var editionHeadingCounts: [String: Int] = [:]
        for case .heading(let text, let chapter?) in edition?.blocks ?? []
        where !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            editionHeadingCounts[chapter, default: 0] += 1
        }
        var chapterOccurrences: [String: Int] = [:]
        let chapterLinks = record.chapters.map { chapter -> String? in
            if edition != nil {
                let occurrence = chapterOccurrences[chapter.title, default: 0]
                chapterOccurrences[chapter.title] = occurrence + 1
                guard occurrence < editionHeadingCounts[chapter.title, default: 0] else { return nil }
                return editionDestination(chapter.title, occurrence)
            }
            guard let requested = seconds(in: chapter.start),
                  let caption = TranscriptParagraphs.captionStart(for: requested, in: times) else { return nil }
            if visibleTimes.contains(caption) { return chapterDestination(at: caption) }
            return times.count == 1 ? "transcript" : nil
        }
        var chapterAnchors = Set(chapterLinks.compactMap { $0 })

        func append(_ text: String, _ attributes: [NSAttributedString.Key: Any]) {
            let trimmed = text.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }.joined(separator: "\n")
            guard !trimmed.isEmpty else { return }
            document.append(NSAttributedString(string: trimmed + "\n", attributes: attributes))
        }

        func appendLink(_ label: String, to destination: String, as style: [NSAttributedString.Key: Any]) {
            var attributes = style
            attributes[linkDestination] = destination
            attributes[.foregroundColor] = accent
            attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
            append(label, attributes)
        }

        func appendProse(_ text: String) {
            for paragraph in readingParagraphs(text) { append(paragraph, body) }
        }

        func appendGraphic(_ graphic: LibraryReadingGraphic) -> Bool {
            guard graphic.height < margins.height - 24, let paragraph = graphic.paragraph() else { return false }
            document.append(paragraph)
            return true
        }

        func appendEdition(_ edition: LibraryReadingEdition) {
            let codeLabel = style("HelveticaNeue-Bold", 12, color: accent, before: 8, spacing: 4, keep: true)
            let figureSource = style("HelveticaNeue", 12, color: muted, spacing: 7, keep: true)
            let graphicWidth = margins.width - 1
            var headingOccurrences: [String: Int] = [:]
            for block in edition.blocks {
                switch block {
                case .paragraph(let text):
                    append(text, body)
                case .heading(let text, let chapter):
                    var attributes = chapter == nil ? subheading : heading
                    if let chapter, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        let occurrence = headingOccurrences[chapter, default: 0]
                        headingOccurrences[chapter] = occurrence + 1
                        let destination = editionDestination(chapter, occurrence)
                        if chapterAnchors.remove(destination) != nil {
                            attributes[destinationAnchor] = destination
                        }
                    }
                    append(text, attributes)
                case .code(let label, let text):
                    append(label, codeLabel)
                    if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        appendCode(text, color: ink, to: document)
                    }
                case .table(let caption, let headers, let rows):
                    append(caption, subheading)
                    for row in rows {
                        // Pad the shorter side so no header or value is dropped.
                        let count = max(headers.count, row.count)
                        let labels = headers + Array(repeating: "", count: count - headers.count)
                        let values = row + Array(repeating: "", count: count - row.count)
                        let graphic = LibraryReadingGraphic.tableRow(headers: labels, values: values, width: graphicWidth)
                        if !appendGraphic(graphic) {
                            for (label, value) in zip(labels, values) {
                                append(label.isEmpty ? value : "\(label): \(value)", body)
                            }
                        }
                    }
                case .figure(let caption, let flows):
                    append(caption, subheading)
                    append("Reconstructed from the chapter text", figureSource)
                    if flows.count == 2,
                       appendGraphic(LibraryReadingGraphic.compare(flows[0], flows[1], width: graphicWidth)) {
                        continue
                    }
                    for flow in flows {
                        if !appendGraphic(LibraryReadingGraphic.flow(flow, width: graphicWidth)) {
                            if let label = flow.label { append(label, subheading) }
                            for step in flow.steps {
                                append(step.title, subheading)
                                if let detail = step.detail { append(detail, body) }
                            }
                            if let note = flow.loopNote { append(note, body) }
                        }
                    }
                }
            }
        }

        append(record.path, metadata)
        append(record.title.isEmpty ? "Untitled transcript" : record.title, title)
        if hasTranscript { appendLink("Read transcript", to: "transcript", as: link) }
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
            for (chapter, destination) in zip(record.chapters, chapterLinks) {
                if let destination {
                    appendLink(chapter.title, to: destination, as: subheading)
                } else {
                    append(chapter.title, subheading)
                }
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
            appendLink("Back to overview", to: "overview", as: link)
            if let edition {
                appendEdition(edition)
            } else {
                var prose = ""
                for block in transcript.blocks {
                    switch block.style {
                    case .prose:
                        prose += block.text
                    case .heading, .timecode:
                        appendProse(TranscriptReadingCleanup.removeFillers(from: prose))
                        prose = ""
                        var attributes = block.style == .heading ? subheading : timecode
                        if block.style == .timecode, let time = seconds(in: block.text) {
                            let destination = chapterDestination(at: time)
                            if chapterAnchors.remove(destination) != nil {
                                attributes[destinationAnchor] = destination
                            }
                        }
                        append(block.text, attributes)
                    }
                }
                appendProse(TranscriptReadingCleanup.removeFillers(from: prose))
            }
        }

        let output = NSMutableData()
        var page = CGRect(x: 0, y: 0, width: 360, height: 650)
        guard let consumer = CGDataConsumer(data: output),
              let context = CGContext(consumer: consumer, mediaBox: &page,
                                      [kCGPDFContextTitle as String: record.title] as CFDictionary) else {
            throw RenderError.layout
        }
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
                drawFrame(frame, document: document, textArea: margins, hasGraphics: edition != nil, in: context)
                context.textPosition = CGPoint(x: margins.minX, y: 20)
                CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "\(number)", attributes: metadata)), context)
                context.endPDFPage()
                offset += count
                number += 1
            }
        }
        return output as Data
    }

    private static func seconds(in timecode: String) -> Int? {
        TranscriptTimecode.seconds(from: timecode.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func chapterDestination(at seconds: Int) -> String { "chapter-\(seconds)" }

    private static func editionDestination(_ chapter: String, _ occurrence: Int) -> String {
        "reading-\(occurrence)-\(chapter)"
    }

    private static func appendCode(_ text: String, color: NSColor, to document: NSMutableAttributedString) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.firstLineHeadIndent = 10
        paragraph.headIndent = 17
        paragraph.tailIndent = -10
        paragraph.lineSpacing = 2
        paragraph.lineBreakMode = .byWordWrapping
        let font = NSFont(name: "Menlo-Regular", size: 12) ?? .monospacedSystemFont(ofSize: 12, weight: .regular)
        document.append(NSAttributedString(string: text + "\n", attributes: [
            .font: font, .foregroundColor: color, .paragraphStyle: paragraph, codePanel: document.length
        ]))
        document.append(NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: 5)]))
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

    private static func drawFrame(_ frame: CTFrame, document: NSAttributedString, textArea: CGRect,
                                  hasGraphics: Bool, in context: CGContext) {
        guard let frameLines = CTFrameGetLines(frame) as? [CTLine], !frameLines.isEmpty else { return }
        var origins = Array(repeating: CGPoint.zero, count: frameLines.count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: frameLines.count), &origins)
        let lines = zip(frameLines, origins).map { line, position in
            (line, CGPoint(x: textArea.minX + position.x, y: textArea.minY + position.y))
        }
        if hasGraphics {
            drawCodePanels(lines, document: document, textArea: textArea, in: context)
        } else {
            CTFrameDraw(frame, context)
        }
        for (line, position) in lines {
            let location = CTLineGetStringRange(line).location
            guard location >= 0, location < document.length else { continue }
            if hasGraphics {
                if let graphic = document.attribute(LibraryReadingGraphic.attribute, at: location, effectiveRange: nil)
                    as? LibraryReadingGraphic {
                    graphic.draw(in: context, at: position)
                } else {
                    context.textMatrix = .identity
                    context.textPosition = position
                    CTLineDraw(line, context)
                }
            }
            var anchorRange = NSRange()
            if let anchor = document.attribute(destinationAnchor, at: location, effectiveRange: &anchorRange) as? String,
               location == anchorRange.location {
                context.addDestination(anchor as CFString, at: CGPoint(x: position.x, y: min(textArea.maxY, position.y + 34)))
            }
            guard let destination = document.attribute(linkDestination, at: location, effectiveRange: nil) as? String else { continue }
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            let width = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
            let bounds = CGRect(x: position.x, y: position.y - descent,
                                width: width, height: ascent + descent).insetBy(dx: -4, dy: -5)
            context.setDestination(destination as CFString, for: bounds)
        }
    }

    private static func drawCodePanels(_ lines: [(CTLine, CGPoint)], document: NSAttributedString,
                                       textArea: CGRect, in context: CGContext) {
        var panel: (id: Int, bounds: CGRect)?
        func drawPanel() {
            guard let panel else { return }
            let path = CGPath(roundedRect: panel.bounds, cornerWidth: 5, cornerHeight: 5, transform: nil)
            context.setFillColor(NSColor(srgbRed: 0.93, green: 0.96, blue: 0.97, alpha: 1).cgColor)
            context.addPath(path)
            context.fillPath()
        }
        for (line, position) in lines {
            let location = CTLineGetStringRange(line).location
            guard location >= 0, location < document.length,
                  let id = document.attribute(codePanel, at: location, effectiveRange: nil) as? Int else {
                drawPanel()
                panel = nil
                continue
            }
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            CTLineGetTypographicBounds(line, &ascent, &descent, nil)
            let bounds = CGRect(x: textArea.minX, y: position.y - descent - 2,
                                width: textArea.width, height: ascent + descent + 4)
            if let current = panel, current.id == id {
                panel = (id, current.bounds.union(bounds))
            } else {
                drawPanel()
                panel = (id, bounds)
            }
        }
        drawPanel()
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

private enum TranscriptReadingCleanup {
    // Keep quoted words, expressions such as "uh-huh" or "uh oh", and units such as "4 um".
    private static let attachedCharacters = #"\p{L}\p{M}\p{N}\p{Pd}'‘’"“”"#
    private static let fillerWord = "(?<![\(attachedCharacters)])"
        + #"(?<!\d )(?:[Uu]m+|[Uu]h+m*(?! +(?i:huh|oh)\b)|[Ee]rm+)"#
        + "(?![\(attachedCharacters)])"
    private static let filler = try! NSRegularExpression(pattern: #", *"# + fillerWord + #" *,|"# + fillerWord + #" *,?"#)
    private static let strayPunctuation = try! NSRegularExpression(pattern: #", *(?=[.!?])| +(?=[,.;!?])"#)

    static func removeFillers(from text: String) -> String {
        text.split(whereSeparator: \.isNewline).map { line in
            let normalized = line.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let withoutFillers = filler.stringByReplacingMatches(
                in: normalized, range: NSRange(normalized.startIndex..., in: normalized), withTemplate: " "
            )
            guard withoutFillers != normalized else { return String(line) }
            let joined = withoutFillers.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let cleaned = strayPunctuation.stringByReplacingMatches(
                in: joined, range: NSRange(joined.startIndex..., in: joined), withTemplate: ""
            )
            return cleaned.trimmingCharacters(in: .punctuationCharacters).isEmpty ? "" : cleaned
        }.joined(separator: "\n")
    }
}
