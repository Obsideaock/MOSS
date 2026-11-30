import SwiftUI
import UIKit

// Turning a parsed article into styled text. Paragraphs are drawn by UIKit
// (UITextView), so each link can show its own state, words can be selected
// and copied, and find-in-page can mark matches. Table cells use SwiftUI.

/// SwiftUI's text attributes, named in full so they can't be mixed up with UIKit's.
typealias SUI = AttributeScopes.SwiftUIAttributes

struct OutlineItem: Identifiable {
    let id: Int             // the heading's block
    let level: Int
    let title: String
}

struct RCell {
    var text: AttributedString
    var plain: String
    var head: Bool
    var span: Int
    var up: Bool            // a placeholder for a cell merged from above
}

struct RBlock: Identifiable {
    enum Role {
        case heading(Int)
        case paragraph
        case hatnote
        case quote
        case bullet(Int)
        case numbered(Int)
    }
    enum Kind {
        case text(NSAttributedString, Role)
        case facts([[RCell]])
        case table(caption: String, rows: [[RCell]])
        case math(String, readable: Bool)
    }
    let id: Int
    let kind: Kind
    let parts: [String]     // the text find-in-page searches, cell by cell

    var isHeading: Bool {
        if case .text(_, .heading(_)) = kind { return true }
        return false
    }
}

struct RenderedArticle {
    var blocks: [RBlock] = []
    var outline: [OutlineItem] = []
    var factsID: Int? = nil
    var links: [LinkRef] = []
    var words = 0
}

@MainActor
struct Renderer {
    let style: ReadingStyle
    let state: @MainActor (LinkRef) -> LinkState
    /// Saved titles to link on their first mention (like Obsidian's unlinked
    /// mentions); the PC reader does the same.
    var autoLink: [String] = []
    private var linked = Set<String>()
    private var fonts: [String: UIFont] = [:]

    init(style: ReadingStyle, state: @escaping @MainActor (LinkRef) -> LinkState, autoLink: [String] = []) {
        self.style = style
        self.state = state
        self.autoLink = autoLink
    }

    var bodySize: CGFloat { CGFloat(17 * style.scale) }

    // ------------------------------------------------------------ fonts

    mutating func font(_ size: CGFloat, _ weight: UIFont.Weight = .regular, italic: Bool = false) -> UIFont {
        let key = "\(size)-\(weight.rawValue)-\(italic)-\(style.serif)"
        if let f = fonts[key] { return f }
        var d = UIFont.systemFont(ofSize: size, weight: weight).fontDescriptor
        if style.serif, let s = d.withDesign(.serif) { d = s }
        if italic, let i = d.withSymbolicTraits(d.symbolicTraits.union(.traitItalic)) { d = i }
        let f = UIFontMetrics(forTextStyle: .body).scaledFont(for: UIFont(descriptor: d, size: size))
        fonts[key] = f
        return f
    }

    // ------------------------------------------------------------ the article

    mutating func render(_ doc: ArticleDoc, linkify: Bool) -> RenderedArticle {
        var out = RenderedArticle()
        out.links = ArticleText.links(doc)
        linked = []
        var candidates: [(title: String, re: NSRegularExpression)] = []
        if linkify && !autoLink.isEmpty {
            // Only titles that appear at all; most don't, and this keeps it quick.
            let whole = ArticleText.plainText(blockSource(doc))
            for t in autoLink where t.count >= 3 && whole.contains(t) {
                let pattern = "(?<![\\w])" + NSRegularExpression.escapedPattern(for: t) + "(?![\\w])"
                if let re = try? NSRegularExpression(pattern: pattern) { candidates.append((t, re)) }
            }
        }
        var words = 0
        for b in doc.blocks {
            switch b.kind {
            case .heading(let level, let text):
                let runs = flatten(ArticleText.inline(text))
                let size: CGFloat = level <= 1 ? bodySize * 1.65 : (level == 2 ? bodySize * 1.42 : (level == 3 ? bodySize * 1.24 : bodySize * 1.1))
                let ns = attributed(runs, size: size, weight: level <= 1 ? .bold : .semibold, color: Theme.uiText, spacing: 2)
                out.blocks.append(RBlock(id: b.id, kind: .text(ns, .heading(level)), parts: [ns.string]))
                if level <= 4 { out.outline.append(OutlineItem(id: b.id, level: level, title: ns.string)) }
            case .paragraph(let text):
                var runs = flatten(ArticleText.inline(text))
                if !candidates.isEmpty { runs = autoLinked(runs, candidates) }
                let ns = attributed(runs, size: bodySize, color: Theme.uiText)
                words += ns.string.split(whereSeparator: { $0 == " " || $0 == "\n" }).count
                out.blocks.append(RBlock(id: b.id, kind: .text(ns, .paragraph), parts: [ns.string]))
            case .hatnote(let text):
                let runs = flatten(ArticleText.inline(text))
                let ns = attributed(runs, size: bodySize * 0.88, italic: true, color: Theme.uiMuted, spacing: 2)
                out.blocks.append(RBlock(id: b.id, kind: .text(ns, .hatnote), parts: [ns.string]))
            case .quote(let text):
                var runs = flatten(ArticleText.inline(text))
                if !candidates.isEmpty { runs = autoLinked(runs, candidates) }
                let ns = attributed(runs, size: bodySize, color: Theme.uiMuted)
                out.blocks.append(RBlock(id: b.id, kind: .text(ns, .quote), parts: [ns.string]))
            case .bullet(let text, let depth):
                var runs = flatten(ArticleText.inline(text))
                if !candidates.isEmpty { runs = autoLinked(runs, candidates) }
                let ns = attributed(runs, size: bodySize, color: Theme.uiText)
                words += ns.string.split(separator: " ").count
                out.blocks.append(RBlock(id: b.id, kind: .text(ns, .bullet(depth)), parts: [ns.string]))
            case .numbered(let n, let text):
                var runs = flatten(ArticleText.inline(text))
                if !candidates.isEmpty { runs = autoLinked(runs, candidates) }
                let ns = attributed(runs, size: bodySize, color: Theme.uiText)
                words += ns.string.split(separator: " ").count
                out.blocks.append(RBlock(id: b.id, kind: .text(ns, .numbered(n)), parts: [ns.string]))
            case .facts(let rows):
                let cells = cellRows(rows, size: bodySize * 0.86)
                if out.factsID == nil { out.factsID = b.id }
                out.blocks.append(RBlock(id: b.id, kind: .facts(cells), parts: cells.flatMap { $0.map { $0.plain } }))
            case .table(let caption, let rows):
                let cells = cellRows(rows, size: bodySize * 0.82)
                let cap = ArticleText.plain(ArticleText.inline(caption))
                out.blocks.append(RBlock(id: b.id, kind: .table(caption: cap, rows: cells),
                                         parts: cells.flatMap { $0.map { $0.plain } }))
            case .math(let tex):
                if let u = TeX.unicode(tex) {
                    out.blocks.append(RBlock(id: b.id, kind: .math(u, readable: true), parts: [u]))
                } else {
                    out.blocks.append(RBlock(id: b.id, kind: .math(tex, readable: false), parts: [tex]))
                }
            }
        }
        out.words = words
        return out
    }

    /// The article's markdown again, for the quick "does this title appear?" test.
    private func blockSource(_ doc: ArticleDoc) -> String {
        var lines: [String] = []
        for b in doc.blocks {
            switch b.kind {
            case .paragraph(let t), .quote(let t), .bullet(let t, _), .numbered(_, let t):
                lines.append(t)
            default:
                break
            }
        }
        return lines.joined(separator: "\n\n")
    }

    // ------------------------------------------------------------ inline runs

    struct Run {
        var text: String
        var bold = false
        var italic = false
        var link: LinkRef? = nil
    }

    func flatten(_ parts: [Inline], bold: Bool = false, italic: Bool = false) -> [Run] {
        var out: [Run] = []
        for p in parts {
            switch p {
            case .text(let s):
                out.append(Run(text: s, bold: bold, italic: italic))
            case .bold(let k):
                out.append(contentsOf: flatten(k, bold: true, italic: italic))
            case .italic(let k):
                out.append(contentsOf: flatten(k, bold: bold, italic: true))
            case .link(let r, let text):
                out.append(Run(text: text, bold: bold, italic: italic, link: r))
            case .math(let tex):
                out.append(Run(text: TeX.unicode(tex) ?? tex, bold: bold, italic: true))
            }
        }
        return out
    }

    /// Link the first mention of each saved title, in reading order.
    private mutating func autoLinked(_ runs: [Run], _ candidates: [(title: String, re: NSRegularExpression)]) -> [Run] {
        // Explicit links to saved articles count as mentions.
        for r in runs {
            if let l = r.link, l.kind == .article, state(l) == .saved { linked.insert(titleKey(l.target)) }
        }
        var out = runs
        for c in candidates where !linked.contains(titleKey(c.title)) {
            var i = 0
            while i < out.count {
                let r = out[i]
                if r.link == nil {
                    let ns = r.text as NSString
                    if let m = c.re.firstMatch(in: r.text, range: NSRange(location: 0, length: ns.length)) {
                        var before = r
                        before.text = ns.substring(to: m.range.location)
                        var hit = r
                        hit.text = ns.substring(with: m.range)
                        hit.link = LinkRef(kind: .article, target: c.title)
                        var after = r
                        after.text = ns.substring(from: m.range.location + m.range.length)
                        out.replaceSubrange(i...i, with: [before, hit, after].filter { !$0.text.isEmpty })
                        linked.insert(titleKey(c.title))
                        break
                    }
                }
                i += 1
            }
        }
        return out
    }

    /// Runs as UIKit text, each link styled by its state.
    mutating func attributed(_ runs: [Run], size: CGFloat, weight: UIFont.Weight = .regular, italic: Bool = false,
                             color: UIColor, spacing: CGFloat? = nil) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = spacing ?? size * 0.3
        let out = NSMutableAttributedString()
        for r in runs {
            let w: UIFont.Weight = r.bold ? (weight == .regular ? .semibold : .bold) : weight
            var a: [NSAttributedString.Key: Any] = [
                .font: font(size, w, italic: italic || r.italic),
                .foregroundColor: color,
                .paragraphStyle: paragraph,
            ]
            if let l = r.link, let url = l.url {
                a[.link] = url
                switch state(l) {
                case .saved:
                    a[.foregroundColor] = Theme.uiAccent
                case .later:
                    a[.foregroundColor] = Theme.uiAccent
                    a[.underlineStyle] = NSUnderlineStyle.single.rawValue
                    a[.underlineColor] = Theme.uiOrange
                case .missing:
                    a[.foregroundColor] = Theme.uiAccentDim
                    a[.underlineStyle] = NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDot.rawValue
                    a[.underlineColor] = Theme.uiAccentDim
                }
            }
            out.append(NSAttributedString(string: r.text, attributes: a))
        }
        return out
    }

    /// Runs as SwiftUI text (for table cells).
    mutating func swiftUI(_ runs: [Run], size: CGFloat, bold: Bool, color: Color) -> AttributedString {
        var out = AttributedString()
        for r in runs {
            var a = AttributedString(r.text)
            let f = self.font(size, (bold || r.bold) ? .semibold : .regular, italic: r.italic)
            a[SUI.FontAttribute.self] = Font(f as CTFont)
            a[SUI.ForegroundColorAttribute.self] = color
            if let l = r.link, let url = l.url {
                a[AttributeScopes.FoundationAttributes.LinkAttribute.self] = url
                switch state(l) {
                case .saved:
                    a[SUI.ForegroundColorAttribute.self] = Theme.accent
                case .later:
                    a[SUI.ForegroundColorAttribute.self] = Theme.accent
                    a[SUI.UnderlineStyleAttribute.self] = Text.LineStyle(pattern: .solid, color: Theme.orange)
                case .missing:
                    a[SUI.ForegroundColorAttribute.self] = Theme.accentDim
                    a[SUI.UnderlineStyleAttribute.self] = Text.LineStyle(pattern: .dot, color: Theme.accentDim)
                }
            }
            out.append(a)
        }
        return out
    }

    private mutating func cellRows(_ rows: [[Cell]], size: CGFloat) -> [[RCell]] {
        var out: [[RCell]] = []
        for row in rows {
            var cells: [RCell] = []
            for c in row where !c.hidden || c.up {
                let runs = flatten(ArticleText.inline(c.text))
                let plain = runs.map { $0.text }.joined()
                cells.append(RCell(text: swiftUI(runs, size: size, bold: c.head, color: Theme.text),
                                   plain: plain, head: c.head, span: c.span, up: c.up))
            }
            out.append(cells)
        }
        return out
    }
}

// ------------------------------------------------------------ find in page

enum Finder {
    static let options: NSString.CompareOptions = [.caseInsensitive, .diacriticInsensitive]

    static func count(_ text: String, _ query: String) -> Int {
        guard !query.isEmpty else { return 0 }
        let ns = text as NSString
        var n = 0
        var range = NSRange(location: 0, length: ns.length)
        while range.length > 0 {
            let r = ns.range(of: query, options: options, range: range)
            if r.location == NSNotFound { break }
            n += 1
            let next = r.location + max(r.length, 1)
            range = NSRange(location: next, length: ns.length - next)
        }
        return n
    }

    /// The text with every match marked, and match number `current` (if it's in here) in orange.
    static func mark(_ s: NSAttributedString, _ query: String, current: Int?) -> NSAttributedString {
        guard !query.isEmpty else { return s }
        let m = NSMutableAttributedString(attributedString: s)
        let ns = s.string as NSString
        var range = NSRange(location: 0, length: ns.length)
        var n = 0
        while range.length > 0 {
            let r = ns.range(of: query, options: options, range: range)
            if r.location == NSNotFound { break }
            if n == current {
                m.addAttribute(.backgroundColor, value: Theme.uiOrange, range: r)
                m.addAttribute(.foregroundColor, value: UIColor(rgb: 0x1C1C1C), range: r)
            } else {
                m.addAttribute(.backgroundColor, value: Theme.uiMark, range: r)
            }
            n += 1
            let next = r.location + max(r.length, 1)
            range = NSRange(location: next, length: ns.length - next)
        }
        return m
    }
}

/// Find-in-page: the query, every match (block, number within the block), and which one is current.
@MainActor
final class FindModel: ObservableObject {
    @Published var active = false
    @Published var query = ""
    @Published private(set) var index = 0
    @Published private(set) var matches: [(block: Int, n: Int)] = []

    func update(_ blocks: [RBlock]) {
        var found: [(block: Int, n: Int)] = []
        let q = query.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty {
            for b in blocks {
                let total = b.parts.reduce(0) { $0 + Finder.count($1, q) }
                for k in 0..<total { found.append((b.id, k)) }
            }
        }
        matches = found
        index = 0
    }

    var currentBlock: Int? { index < matches.count ? matches[index].block : nil }

    func current(in block: Int) -> Int? {
        guard index < matches.count, matches[index].block == block else { return nil }
        return matches[index].n
    }

    func step(_ by: Int) {
        guard !matches.isEmpty else { return }
        index = (index + by + matches.count) % matches.count
    }

    func close() {
        active = false
        query = ""
        matches = []
        index = 0
    }
}

// ------------------------------------------------------------ UIKit text in SwiftUI

/// A paragraph of article text: selectable, with tappable links that keep their own colours.
struct RichText: UIViewRepresentable {
    let text: NSAttributedString
    let onLink: (LinkRef, String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onLink: onLink)
    }

    func makeUIView(context: Context) -> UITextView {
        let v = UITextView()
        v.isEditable = false
        v.isSelectable = true
        v.isScrollEnabled = false
        v.backgroundColor = .clear
        v.textContainerInset = .zero
        v.textContainer.lineFragmentPadding = 0
        v.linkTextAttributes = [:]                  // each link keeps the colours it was given
        v.tintColor = Theme.uiAccent
        v.adjustsFontForContentSizeCategory = false
        v.delegate = context.coordinator
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        v.setContentHuggingPriority(.defaultHigh, for: .vertical)
        return v
    }

    func updateUIView(_ v: UITextView, context: Context) {
        context.coordinator.onLink = onLink
        if !(v.attributedText?.isEqual(to: text) ?? false) {
            v.attributedText = text
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let w = proposal.width, w.isFinite, w > 0 else { return nil }
        let fit = uiView.sizeThatFits(CGSize(width: w, height: .greatestFiniteMagnitude))
        return CGSize(width: w, height: ceil(fit.height))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var onLink: (LinkRef, String) -> Void

        init(onLink: @escaping (LinkRef, String) -> Void) {
            self.onLink = onLink
        }

        func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem,
                      defaultAction: UIAction) -> UIAction? {
            if case .link(let url) = textItem.content, let ref = LinkRef.from(url) {
                let words = (textView.attributedText.string as NSString).substring(with: textItem.range)
                return UIAction { [weak self] _ in
                    self?.onLink(ref, words)
                }
            }
            return defaultAction
        }

        func textView(_ textView: UITextView, menuConfigurationFor textItem: UITextItem,
                      defaultMenu: UIMenu) -> UITextItem.MenuConfiguration? {
            if case .link(let url) = textItem.content, LinkRef.from(url) != nil {
                return nil                      // a long press on an article link does nothing special
            }
            return UITextItem.MenuConfiguration(menu: defaultMenu)
        }
    }
}
