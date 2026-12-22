import InhoBotCore
import SwiftUI
import UIKit

/// Chat bubble text the owner can select part of, like Notes or Safari: a read-only UITextView with the system's handles and
/// its Copy / Look Up / Share menu. SwiftUI's `.textSelection(.enabled)` only copies the whole text.
///
/// Inline Markdown (bold, italic, code, strikethrough, links) keeps the look the bubble had with `Text`, and the view
/// sizes itself like `Text`: as narrow as a short message, wrapping at the bubble's width. Headings,
/// lists, quotes and code blocks are laid out too (tables and rules are their own views, `BubbleMarkdown`).
struct SelectableBubbleText: UIViewRepresentable {
    let blocks: [MarkdownBlock]
    let isUser: Bool
    /// Extra items for the selection menu (Reply and the quick replies on an agent's message).
    var menuActions: [BubbleMenuAction] = []
    /// Tells the chat when this bubble has a selection, so a drag on its handles isn't taken as swipe-to-reply.
    var onSelecting: ((Bool) -> Void)? = nil

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView(usingTextLayoutManager: false)   // TextKit 1: exact sizing through the layout manager
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.textContainer.widthTracksTextView = true
        view.adjustsFontForContentSizeCategory = true
        view.dataDetectorTypes = []
        view.delegate = context.coordinator
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.defaultHigh, for: .vertical)
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        let key = BubbleTextKey(blocks: blocks, isUser: isUser, size: view.traitCollection.preferredContentSizeCategory)
        if context.coordinator.key != key {
            context.coordinator.key = key
            view.attributedText = Self.attributed(blocks, isUser: isUser)
            view.linkTextAttributes = isUser
                ? [.foregroundColor: UIColor.white, .underlineStyle: NSUnderlineStyle.single.rawValue]
                : [.foregroundColor: UIColor.link]
            view.invalidateIntrinsicContentSize()
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let width = proposal.width.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 10_000
        let container = uiView.textContainer
        let saved = container.size
        container.size = CGSize(width: width, height: .greatestFiniteMagnitude)
        uiView.layoutManager.ensureLayout(for: container)
        let used = uiView.layoutManager.usedRect(for: container)
        container.size = saved
        // A point of slack so the same lines fit again at the width we answer.
        // maxX, not width: an indented quote or list starts right of zero, and its indent takes room too.
        return CGSize(width: min(width, ceil(used.maxX) + 1), height: ceil(used.maxY))
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: SelectableBubbleText
        var key: BubbleTextKey?
        private var selecting = false

        init(parent: SelectableBubbleText) { self.parent = parent }

        func textViewDidChangeSelection(_ textView: UITextView) {
            let now = textView.selectedRange.length > 0
            guard now != selecting else { return }
            selecting = now
            parent.onSelecting?(now)
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            if selecting {
                selecting = false
                parent.onSelecting?(false)
            }
        }

        func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
            guard !parent.menuActions.isEmpty else { return nil }
            let extra = parent.menuActions.map { item in
                UIAction(title: item.title, image: UIImage(systemName: item.symbol)) { _ in
                    textView.selectedRange = NSRange(location: 0, length: 0)
                    item.run()
                }
            }
            // Copy and the other system items first (selecting is mostly for copying), then Reply.
            return UIMenu(children: suggestedActions + [UIMenu(options: .displayInline, children: extra)])
        }
    }

    /// The blocks as one text: each block its own paragraph, with space before it (less between list items).
    static func attributed(_ blocks: [MarkdownBlock], isUser: Bool) -> NSAttributedString {
        let body = UIFont.preferredFont(forTextStyle: .body)
        let color: UIColor = isUser ? .white : .label
        let quiet: UIColor = isUser ? UIColor.white.withAlphaComponent(0.8) : .secondaryLabel
        let out = NSMutableAttributedString()
        var previous: MarkdownBlock?
        for block in blocks {
            let text: NSMutableAttributedString
            let style = NSMutableParagraphStyle()
            switch block {
            case .heading(let level, let words):
                let textStyle: UIFont.TextStyle = level <= 2 ? .title3 : level == 3 ? .headline : .subheadline
                let font = UIFont.preferredFont(forTextStyle: textStyle)
                text = inline(render(words), base: bold(font), color: color)
            case .paragraph(let words):
                text = inline(render(words), base: body, color: color)
            case .listItem(let marker, let indent, let words):
                let start = CGFloat(min(indent, 4)) * 18
                let markerWidth = max(18, (marker as NSString).size(withAttributes: [.font: body]).width + 8)
                style.firstLineHeadIndent = start
                style.headIndent = start + markerWidth
                style.tabStops = [NSTextTab(textAlignment: .left, location: start + markerWidth)]
                text = NSMutableAttributedString(string: marker + "\t", attributes: [.font: body, .foregroundColor: quiet])
                text.append(inline(render(words), base: body, color: color))
            case .quote(let words):
                style.firstLineHeadIndent = 12
                style.headIndent = 12
                text = inline(render(words), base: body, color: quiet)
            case .code(let code):
                let font = UIFont.monospacedSystemFont(ofSize: body.pointSize * 0.85, weight: .regular)
                let shade: UIColor = isUser ? UIColor.white.withAlphaComponent(0.18) : .tertiarySystemFill
                text = NSMutableAttributedString(string: code, attributes: [.font: font, .foregroundColor: color, .backgroundColor: shade])
            case .table, .rule:
                continue   // laid out by BubbleMarkdown
            }
            let rest = style.mutableCopy() as! NSMutableParagraphStyle
            if previous != nil {
                if case .listItem = block, case .listItem? = previous {
                    style.paragraphSpacingBefore = 3
                } else if case .heading = block {
                    style.paragraphSpacingBefore = 12
                } else {
                    style.paragraphSpacingBefore = 8
                }
                out.append(NSAttributedString(string: "\n", attributes: [.font: body]))
            }
            // Only a block's first line gets the space before it; its own line breaks stay tight.
            text.addAttribute(.paragraphStyle, value: rest, range: NSRange(location: 0, length: text.length))
            let firstBreak = (text.string as NSString).range(of: "\n").location
            text.addAttribute(.paragraphStyle, value: style,
                              range: NSRange(location: 0, length: firstBreak == NSNotFound ? text.length : firstBreak))
            out.append(text)
            previous = block
        }
        return out
    }

    /// Inline Markdown (bold, links, code) with line breaks kept; plain text on failure.
    static func render(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }

    static func bold(_ font: UIFont) -> UIFont {
        guard let descriptor = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.traitBold)) else { return font }
        return UIFont(descriptor: descriptor, size: font.pointSize)
    }

    /// One block's inline Markdown runs as UIKit attributes on the block's font.
    static func inline(_ text: AttributedString, base: UIFont, color: UIColor) -> NSMutableAttributedString {
        let out = NSMutableAttributedString()
        for run in text.runs {
            var font = base
            var attributes: [NSAttributedString.Key: Any] = [.foregroundColor: color]
            if let intent = run.inlinePresentationIntent {
                if intent.contains(.code) {
                    font = UIFont.monospacedSystemFont(ofSize: base.pointSize * 0.94, weight: .regular)
                }
                var traits: UIFontDescriptor.SymbolicTraits = []
                if intent.contains(.stronglyEmphasized) { traits.insert(.traitBold) }
                if intent.contains(.emphasized) { traits.insert(.traitItalic) }
                if !traits.isEmpty,
                   let descriptor = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(traits)) {
                    font = UIFont(descriptor: descriptor, size: font.pointSize)
                }
                if intent.contains(.strikethrough) {
                    attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                }
            }
            attributes[.font] = font
            if let link = run.link { attributes[.link] = link }
            out.append(NSAttributedString(string: String(text[run.range].characters), attributes: attributes))
        }
        return out
    }
}

struct BubbleTextKey: Equatable {
    let blocks: [MarkdownBlock]
    let isUser: Bool
    let size: UIContentSizeCategory
}

/// One item added to the selection menu.
struct BubbleMenuAction {
    let title: String
    let symbol: String
    let run: () -> Void
}

/// Which bubble has a selection right now (one at a time), so its swipe-to-reply stays still while the owner drags handles.
@Observable
final class BubbleSelection {
    var activeId: String?

    func update(_ id: String, selecting: Bool) {
        if selecting {
            activeId = id
        } else if activeId == id {
            activeId = nil
        }
    }
}

/// A chat message laid out from its Markdown: selectable text for headings, paragraphs, lists, quotes and code; a grid
/// for each table; a line for each rule.
struct BubbleMarkdown: View {
    let text: String
    let isUser: Bool
    var menuActions: [BubbleMenuAction] = []
    var onSelecting: ((Bool) -> Void)? = nil

    var body: some View {
        let segments = BubbleSegment.of(text)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(segments.indices, id: \.self) { index in
                switch segments[index] {
                case .text(let blocks):
                    SelectableBubbleText(blocks: blocks, isUser: isUser, menuActions: menuActions, onSelecting: onSelecting)
                case .table(let rows):
                    BubbleTable(rows: rows)
                case .rule:
                    Divider().overlay(isUser ? Color.white.opacity(0.4) : Color.clear)
                }
            }
        }
    }
}

/// A Markdown table in a bubble: the first row bold, a line under each row. Up to three columns wrap to the bubble's
/// width; wider tables scroll sideways.
struct BubbleTable: View {
    let rows: [[String]]

    var body: some View {
        let columns = rows.map(\.count).max() ?? 0
        if columns <= 3 {
            grid(columns: columns, cellWidth: nil)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                grid(columns: columns, cellWidth: 150)
            }
        }
    }

    private func grid(columns: Int, cellWidth: CGFloat?) -> some View {
        Grid(alignment: .topLeading, horizontalSpacing: 12, verticalSpacing: 7) {
            ForEach(rows.indices, id: \.self) { row in
                GridRow {
                    ForEach(0..<columns, id: \.self) { column in
                        Text(SelectableBubbleText.render(column < rows[row].count ? rows[row][column] : ""))
                            .font(row == 0 && rows.count > 1 ? .subheadline.weight(.semibold) : .subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(width: cellWidth, alignment: .leading)
                            .frame(maxWidth: cellWidth == nil ? .infinity : nil, alignment: .leading)
                    }
                }
                if row < rows.count - 1 { Divider() }
            }
        }
        .textSelection(.enabled)
    }
}
