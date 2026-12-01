import AppKit
import CoreText

/// Reserves one line in the PDF's text flow for a selectable vector figure or table row.
final class LibraryReadingGraphic {
    static let attribute = NSAttributedString.Key("DoggoPDFGraphic")

    private static let ink = NSColor(srgbRed: 0.13, green: 0.20, blue: 0.18, alpha: 1)
    private static let accent = NSColor(srgbRed: 0.17, green: 0.36, blue: 0.31, alpha: 1)
    private static let surface = NSColor(srgbRed: 0.95, green: 0.97, blue: 0.95, alpha: 1).cgColor
    private static let rule = NSColor(srgbRed: 0.78, green: 0.84, blue: 0.81, alpha: 1).cgColor

    private let width: CGFloat
    let height: CGFloat
    private let drawContents: (CGContext, CGPoint) -> Void

    private init(width: CGFloat, height: CGFloat, draw: @escaping (CGContext, CGPoint) -> Void) {
        self.width = width
        self.height = height
        drawContents = draw
    }

    func paragraph() -> NSAttributedString? {
        var callbacks = CTRunDelegateCallbacks(
            version: kCTRunDelegateVersion1,
            dealloc: { Unmanaged<LibraryReadingGraphic>.fromOpaque($0).release() },
            getAscent: { Unmanaged<LibraryReadingGraphic>.fromOpaque($0).takeUnretainedValue().height },
            getDescent: { _ in 0 },
            getWidth: { Unmanaged<LibraryReadingGraphic>.fromOpaque($0).takeUnretainedValue().width }
        )
        let reference = Unmanaged.passRetained(self)
        guard let delegate = CTRunDelegateCreate(&callbacks, reference.toOpaque()) else {
            reference.release()
            return nil
        }
        let paragraph = NSMutableAttributedString(string: "\u{fffc}", attributes: [
            Self.attribute: self,
            NSAttributedString.Key(kCTRunDelegateAttributeName as String): delegate,
            .foregroundColor: NSColor.clear
        ])
        paragraph.append(NSAttributedString(string: "\n"))
        return paragraph
    }

    func draw(in context: CGContext, at origin: CGPoint) {
        context.saveGState()
        drawContents(context, origin)
        context.restoreGState()
    }

    static func tableRow(headers: [String], values: [String], width: CGFloat) -> LibraryReadingGraphic {
        let padding: CGFloat = 10
        let labelWidth: CGFloat = 92
        let valueWidth = width - labelWidth - padding * 3
        let gap: CGFloat = 6
        let cells = zip(headers, values).enumerated().map { index, pair in
            let label = TextLayout(pair.0, width: labelWidth, size: 11, font: "HelveticaNeue-Medium", color: accent)
            let value = TextLayout(pair.1, width: valueWidth, size: 13, font: index == 0 ? "HelveticaNeue-Bold" : "HelveticaNeue")
            return (label, value)
        }
        let height = cells.reduce(2 * padding + gap) { total, cell in
            total + max(cell.0.height, cell.1.height) + gap
        }
        return LibraryReadingGraphic(width: width, height: height) { context, origin in
            let background = CGRect(x: origin.x, y: origin.y + gap, width: width, height: height - gap)
            drawBox(background, in: context)
            var top = origin.y + height - padding
            for (label, value) in cells {
                label.draw(in: context, topLeft: CGPoint(x: origin.x + padding, y: top))
                value.draw(in: context, topLeft: CGPoint(x: origin.x + labelWidth + 2 * padding, y: top))
                top -= max(label.height, value.height) + gap
            }
        }
    }

    static func flow(_ flow: LibraryReadingEdition.Flow, width: CGFloat) -> LibraryReadingGraphic {
        let padding: CGFloat = 9
        let gap: CGFloat = 17
        let boxWidth = width < 180 ? width : width - 24
        let textWidth = boxWidth - 2 * padding
        let label = flow.label.map { TextLayout($0, width: textWidth, size: 13, font: "HelveticaNeue-Bold", color: accent) }
        let note = flow.loopNote.map { TextLayout("↺  " + $0, width: textWidth, size: 12, font: "HelveticaNeue-Medium", color: accent) }
        let nodes = flow.steps.map { step in
            let title = TextLayout(step.title, width: textWidth, size: 14, font: "HelveticaNeue-Bold")
            let detail = step.detail.map { TextLayout($0, width: textWidth, size: 12) }
            return (title: title, detail: detail, height: 2 * padding + title.height + (detail?.height ?? 0))
        }
        let nodesHeight = nodes.reduce(CGFloat.zero) { $0 + $1.height }
        let spacing = CGFloat(max(0, nodes.count - 1)) * gap + padding
        let labelHeight = label.map { $0.height + padding } ?? 0
        let noteHeight = note.map { $0.height + padding } ?? 0
        let height = nodesHeight + spacing + labelHeight + noteHeight
        return LibraryReadingGraphic(width: width, height: height) { context, origin in
            let left = origin.x + (width - boxWidth) / 2
            var top = origin.y + height
            if let label {
                label.draw(in: context, topLeft: CGPoint(x: left + padding, y: top))
                top -= label.height + padding
            }
            for (index, node) in nodes.enumerated() {
                if index > 0 {
                    let centerX = origin.x + width / 2
                    context.setStrokeColor(accent.cgColor)
                    context.setLineWidth(1.2)
                    context.move(to: CGPoint(x: centerX, y: top - 2))
                    context.addLine(to: CGPoint(x: centerX, y: top - gap + 4))
                    context.move(to: CGPoint(x: centerX - 3.5, y: top - gap + 7))
                    context.addLine(to: CGPoint(x: centerX, y: top - gap + 3))
                    context.addLine(to: CGPoint(x: centerX + 3.5, y: top - gap + 7))
                    context.strokePath()
                    top -= gap
                }
                let box = CGRect(x: left, y: top - node.height, width: boxWidth, height: node.height)
                drawBox(box, in: context)
                let textLeft = left + padding
                let textTop = top - padding
                node.title.draw(in: context, topLeft: CGPoint(x: textLeft, y: textTop))
                node.detail?.draw(in: context, topLeft: CGPoint(x: textLeft, y: textTop - node.title.height))
                top -= node.height
            }
            note?.draw(in: context, topLeft: CGPoint(x: left + padding, y: top - padding))
        }
    }

    static func compare(_ left: LibraryReadingEdition.Flow, _ right: LibraryReadingEdition.Flow,
                        width: CGFloat) -> LibraryReadingGraphic {
        let gap: CGFloat = 10
        let column = (width - gap) / 2
        let first = flow(left, width: column)
        let second = flow(right, width: column)
        let height = max(first.height, second.height)
        return LibraryReadingGraphic(width: width, height: height) { context, origin in
            first.draw(in: context, at: CGPoint(x: origin.x, y: origin.y + height - first.height))
            second.draw(in: context, at: CGPoint(x: origin.x + column + gap, y: origin.y + height - second.height))
        }
    }

    private static func drawBox(_ bounds: CGRect, in context: CGContext) {
        context.addPath(CGPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 6, cornerHeight: 6,
                               transform: nil))
        context.setFillColor(surface)
        context.setStrokeColor(rule)
        context.setLineWidth(1)
        context.drawPath(using: .fillStroke)
    }

    private struct TextLayout {
        let height: CGFloat
        private let width: CGFloat
        private let framesetter: CTFramesetter

        init(_ text: String, width: CGFloat, size: CGFloat, font: String = "HelveticaNeue", color: NSColor = ink) {
            self.width = width
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 1
            let string = NSAttributedString(string: text, attributes: [
                .font: NSFont(name: font, size: size) ?? .systemFont(ofSize: size), .foregroundColor: color,
                .paragraphStyle: paragraph
            ])
            framesetter = CTFramesetterCreateWithAttributedString(string)
            let size = CTFramesetterSuggestFrameSizeWithConstraints(
                framesetter, CFRange(location: 0, length: 0), nil,
                CGSize(width: width, height: CGFloat.greatestFiniteMagnitude), nil
            )
            height = ceil(size.height) + 2
        }

        func draw(in context: CGContext, topLeft: CGPoint) {
            let rect = CGRect(x: topLeft.x, y: topLeft.y - height, width: width, height: height)
            let path = CGPath(rect: rect, transform: nil)
            let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
            context.textMatrix = .identity
            CTFrameDraw(frame, context)
        }
    }
}
