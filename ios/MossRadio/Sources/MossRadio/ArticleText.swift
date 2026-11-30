import Foundation

// MOSS articles are Markdown with a few extras, read the same way as the PC
// reader (moss/index.html):
//
//   [[Title]], [[Title|text]]      a link to a Wikipedia article
//   moss:<author>/<name>           a link to a community page, bare or as [[moss:...|text]]
//   :::facts caption ... :::       a key facts box; tab-separated rows, "!" starts a
//   :::table caption ... :::       header row, "^" merges with the cell above, "<" with
//                                  the cell to the left
//   $x$, $$x$$                     formulas (TeX)
//   *Source: Wikipedia, URL — text under LICENCE. ...*
//                                  the source line, which the app shows in Properties
//
// A paragraph that is all italics ("For other uses, see ...") is a hatnote.

/// Where a link goes: a Wikipedia article (by title) or a community page (by moss: address).
struct LinkRef: Hashable, Identifiable, Codable {
    enum Kind: String, Codable { case article, page }
    var kind: Kind
    var target: String

    var id: String { (kind == .page ? "p:" : "a:") + titleKey(target) }

    var url: URL? {
        let scheme = kind == .page ? ArticleText.pageScheme : ArticleText.linkScheme
        let encoded = target.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        return URL(string: "\(scheme):\(encoded)")
    }

    static func from(_ url: URL) -> LinkRef? {
        guard let scheme = url.scheme else { return nil }
        let kind: Kind
        if scheme == ArticleText.linkScheme {
            kind = .article
        } else if scheme == ArticleText.pageScheme {
            kind = .page
        } else {
            return nil
        }
        let raw = String(url.absoluteString.dropFirst(scheme.count + 1))
        guard let target = raw.removingPercentEncoding, !target.isEmpty else { return nil }
        return LinkRef(kind: kind, target: target)
    }

    var route: ReadRoute { kind == .page ? .page(target) : .article(target) }

    /// How it reads in a sentence: the title, or "a community page".
    var label: String { kind == .page ? "Community page" : target }
}

enum ReadRoute: Hashable {
    case article(String)
    case page(String)

    var ref: LinkRef {
        switch self {
        case .article(let t): return LinkRef(kind: .article, target: t)
        case .page(let a): return LinkRef(kind: .page, target: a)
        }
    }
}

/// How titles are compared: "Slow_sand filter " and "slow sand filter" are the same article.
func titleKey(_ title: String) -> String {
    return title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        .replacingOccurrences(of: "_", with: " ")
}

/// A piece of inline text.
enum Inline {
    case text(String)
    case bold([Inline])
    case italic([Inline])
    case link(LinkRef, text: String)
    case math(String)
}

/// One table or key-facts cell.
struct Cell {
    var text: String
    var head: Bool
    var span = 1            // columns it covers ("<" merges)
    var hidden = false      // merged into another cell
    var up = false          // ...the one above ("^"): drawn as an empty cell
}

struct ArticleBlock: Identifiable {
    enum Kind {
        case heading(level: Int, text: String)
        case paragraph(String)
        case hatnote(String)
        case bullet(String, depth: Int)
        case numbered(Int, String)
        case quote(String)
        case facts(rows: [[Cell]])
        case table(caption: String, rows: [[Cell]])
        case math(String)
    }
    let id: Int
    let kind: Kind
}

struct ArticleDoc {
    var title: String? = nil
    var source: String? = nil       // the original article's web address
    var licence: String? = nil
    var blocks: [ArticleBlock] = []
}

enum ArticleText {
    static let linkScheme = "mossarticle"
    static let pageScheme = "mosspage"

    private static let sourceRegex = try? NSRegularExpression(
        pattern: #"^\*Source:\s*Wikipedia,\s*(\S+?)\s*[—–-]+\s*text under (.+?)\.(?=\s|\*)"#)

    // [[link]] | moss: address | $math$ | **bold** | *italic*  (\$ and \* are literal)
    private static let inlineRegex = try? NSRegularExpression(
        pattern: #"(moss:[a-z2-7]{26}/~?[a-z0-9-]{1,48})|(\[\[[^\[\]]+\]\])|((?<!\\)\$(?!\s)(?:\\.|[^\\$])+?(?<!\s)\$)|((?<!\\)\*\*(?![\s*])(?:\\.|[^\\*])+?(?<![\s\\])\*\*)|((?<![\\*])\*(?![\s*])(?:\\.|\[\[[^\]]*\]\]|[^\\*])+?(?<![\s\\])\*)"#)

    // ------------------------------------------------------------ blocks

    static func parse(_ markdown: String) -> ArticleDoc {
        var doc = ArticleDoc()
        var kinds: [ArticleBlock.Kind] = []
        var paragraph: [String] = []
        var quote: [String] = []

        func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            let text = paragraph.joined(separator: " ")
            paragraph = []
            if let m = matchSource(text) {
                doc.source = m.url
                doc.licence = m.licence
                return
            }
            if text.hasPrefix("$$") && text.hasSuffix("$$") && text.count > 4 {
                kinds.append(.math(String(text.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespaces)))
                return
            }
            if isHatnote(text) {
                kinds.append(.hatnote(text))
            } else {
                kinds.append(.paragraph(text))
            }
        }
        func flushQuote() {
            guard !quote.isEmpty else { return }
            kinds.append(.quote(quote.joined(separator: " ")))
            quote = []
        }
        func flush() {
            flushParagraph()
            flushQuote()
        }

        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var i = 0
        var sawContent = false
        while i < lines.count {
            let line = lines[i]
            let t = line.trimmingCharacters(in: .whitespaces)

            // The article's own title: its first line, "# Title".
            if !sawContent && doc.title == nil && t.hasPrefix("# ") {
                doc.title = String(t.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                sawContent = true
                i += 1
                continue
            }
            if !t.isEmpty { sawContent = true }

            if t.hasPrefix(":::") && t != ":::" {
                flush()
                let head = String(t.dropFirst(3))
                let parts = head.split(separator: " ", maxSplits: 1)
                let kind = parts.first.map(String.init) ?? ""
                let caption = parts.count > 1 ? String(parts[1]) : ""
                var body: [String] = []
                i += 1
                while i < lines.count && lines[i].trimmingCharacters(in: .whitespaces) != ":::" {
                    body.append(lines[i])
                    i += 1
                }
                i += 1                                       // the closing :::
                let rows = parseTable(body.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty })
                if kind == "facts" {
                    kinds.append(.facts(rows: rows))
                } else if kind == "table" {
                    kinds.append(.table(caption: caption, rows: rows))
                } else {
                    kinds.append(.paragraph(body.joined(separator: " ")))
                }
                continue
            }
            if t.isEmpty {
                flush()
                i += 1
                continue
            }
            if t.hasPrefix("$$") {
                flush()
                var formula = String(t.dropFirst(2))
                if formula.hasSuffix("$$") && !formula.isEmpty {
                    formula = String(formula.dropLast(2))
                } else {
                    i += 1
                    while i < lines.count {
                        let more = lines[i].trimmingCharacters(in: .whitespaces)
                        if more.hasSuffix("$$") {
                            formula += " " + String(more.dropLast(2))
                            break
                        }
                        formula += " " + more
                        i += 1
                    }
                }
                kinds.append(.math(formula.trimmingCharacters(in: .whitespaces)))
                i += 1
                continue
            }
            if t.hasPrefix("#") {
                let level = t.prefix(while: { $0 == "#" }).count
                let rest = t.dropFirst(level)
                if rest.hasPrefix(" ") && level <= 6 {
                    flush()
                    kinds.append(.heading(level: level, text: rest.trimmingCharacters(in: .whitespaces)))
                    i += 1
                    continue
                }
            }
            if t.hasPrefix("- ") || t.hasPrefix("* ") || t.hasPrefix("+ ") {
                flush()
                let indent = line.prefix(while: { $0 == " " || $0 == "\t" }).count
                kinds.append(.bullet(String(t.dropFirst(2)), depth: min(indent / 2, 4)))
                i += 1
                continue
            }
            if let n = numberedItem(t) {
                flush()
                kinds.append(.numbered(n.0, n.1))
                i += 1
                continue
            }
            if t.hasPrefix(">") {
                flushParagraph()
                quote.append(String(t.dropFirst()).trimmingCharacters(in: .whitespaces))
                i += 1
                continue
            }
            flushQuote()
            paragraph.append(t)
            i += 1
        }
        flush()
        doc.blocks = kinds.enumerated().map { ArticleBlock(id: $0.offset, kind: $0.element) }
        return doc
    }

    private static func matchSource(_ text: String) -> (url: String, licence: String)? {
        guard text.hasPrefix("*Source:"), let re = sourceRegex else { return nil }
        let ns = text as NSString
        guard let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges >= 3 else { return nil }
        return (ns.substring(with: m.range(at: 1)), ns.substring(with: m.range(at: 2)))
    }

    /// "For other uses, see ..." : a paragraph that is one italic run.
    private static func isHatnote(_ text: String) -> Bool {
        let parts = inline(text)
        guard parts.count == 1, case .italic = parts[0] else { return false }
        return true
    }

    private static func numberedItem(_ t: String) -> (Int, String)? {
        let digits = t.prefix(while: { $0.isNumber })
        guard !digits.isEmpty, digits.count <= 3 else { return nil }
        let rest = t.dropFirst(digits.count)
        guard rest.hasPrefix(". ") else { return nil }
        return (Int(digits) ?? 0, String(rest.dropFirst(2)))
    }

    /// Tables are sent "disassembled" (moss/tables.py): one row per line,
    /// cells split by tabs; ^ = merged with the cell above, < = merged with
    /// the cell to the left, a leading ! = a header row.
    static func parseTable(_ lines: [String]) -> [[Cell]] {
        var rows: [[Cell]] = []
        for raw in lines {
            var line = raw
            let head = line.hasPrefix("!")
            if head || line.hasPrefix("\\!") { line.removeFirst() }
            var row: [Cell] = []
            for (c, text) in line.components(separatedBy: "\t").enumerated() {
                if text == "^", let above = rows.last, c < above.count {
                    row.append(Cell(text: "", head: head, hidden: true, up: true))
                } else if text == "<", let prev = row.last {
                    // Widen the cell this one merges into, unless that's the one above.
                    if !prev.up, let origin = row.lastIndex(where: { !$0.hidden }) {
                        row[origin].span += 1
                    }
                    row.append(Cell(text: "", head: head, hidden: true, up: prev.up))
                } else {
                    let shown = (text == "\\^" || text == "\\<") ? String(text.dropFirst()) : text
                    row.append(Cell(text: shown, head: head))
                }
            }
            rows.append(row)
        }
        // A short row (one cell in a two-column box) stretches to the full width.
        let width = rows.map { $0.count }.max() ?? 0
        for r in rows.indices where rows[r].count < width {
            if let last = rows[r].lastIndex(where: { !$0.hidden }) {
                rows[r][last].span += width - rows[r].count
            }
        }
        return rows
    }

    // ------------------------------------------------------------ inline text

    static func inline(_ text: String) -> [Inline] {
        guard let re = inlineRegex else { return [.text(text)] }
        let ns = text as NSString
        var out: [Inline] = []
        var last = 0
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            if m.range.location > last {
                out.append(.text(unescape(ns.substring(with: NSRange(location: last, length: m.range.location - last)))))
            }
            let whole = ns.substring(with: m.range)
            if m.range(at: 1).location != NSNotFound {
                out.append(.link(LinkRef(kind: .page, target: whole), text: whole))
            } else if m.range(at: 2).location != NSNotFound {
                out.append(wikiLink(String(whole.dropFirst(2).dropLast(2))))
            } else if m.range(at: 3).location != NSNotFound {
                out.append(.math(String(whole.dropFirst().dropLast())))
            } else if m.range(at: 4).location != NSNotFound {
                out.append(.bold(inline(String(whole.dropFirst(2).dropLast(2)))))
            } else {
                out.append(.italic(inline(String(whole.dropFirst().dropLast()))))
            }
            last = m.range.location + m.range.length
        }
        if last < ns.length {
            out.append(.text(unescape(ns.substring(from: last))))
        }
        return out
    }

    private static func wikiLink(_ inner: String) -> Inline {
        let target: String
        let text: String
        if let bar = inner.firstIndex(of: "|") {
            target = String(inner[..<bar]).trimmingCharacters(in: .whitespaces)
            text = String(inner[inner.index(after: bar)...])
        } else {
            target = inner.trimmingCharacters(in: .whitespaces)
            text = inner
        }
        if target.hasPrefix("moss:") {
            return .link(LinkRef(kind: .page, target: target), text: text)
        }
        return .link(LinkRef(kind: .article, target: target), text: text)
    }

    private static func unescape(_ s: String) -> String {
        return s.replacingOccurrences(of: "\\$", with: "$").replacingOccurrences(of: "\\*", with: "*")
    }

    /// The words of some inline text, without its markup.
    static func plain(_ parts: [Inline]) -> String {
        var out = ""
        for p in parts {
            switch p {
            case .text(let s): out += s
            case .bold(let k), .italic(let k): out += plain(k)
            case .link(_, let text): out += text
            case .math(let tex): out += TeX.unicode(tex) ?? tex
            }
        }
        return out
    }

    /// An article's text without markup, for searching what's saved.
    static func plainText(_ markdown: String) -> String {
        let doc = parse(markdown)
        var out: [String] = []
        if let t = doc.title { out.append(t) }
        for b in doc.blocks {
            switch b.kind {
            case .heading(_, let t), .paragraph(let t), .hatnote(let t), .bullet(let t, _),
                 .numbered(_, let t), .quote(let t):
                out.append(plain(inline(t)))
            case .facts(let rows), .table(_, let rows):
                for row in rows {
                    out.append(row.filter { !$0.hidden }.map { plain(inline($0.text)) }.joined(separator: " "))
                }
            case .math(let tex):
                out.append(TeX.unicode(tex) ?? tex)
            }
        }
        return out.joined(separator: "\n")
    }

    /// Every link in the article, each once, in reading order.
    static func links(_ doc: ArticleDoc) -> [LinkRef] {
        var seen = Set<String>()
        var out: [LinkRef] = []
        func walk(_ parts: [Inline]) {
            for p in parts {
                switch p {
                case .link(let r, _):
                    if seen.insert(r.id).inserted { out.append(r) }
                case .bold(let k), .italic(let k):
                    walk(k)
                default:
                    break
                }
            }
        }
        for b in doc.blocks {
            switch b.kind {
            case .heading(_, let t), .paragraph(let t), .hatnote(let t), .bullet(let t, _),
                 .numbered(_, let t), .quote(let t):
                walk(inline(t))
            case .facts(let rows), .table(_, let rows):
                for row in rows { for c in row where !c.hidden { walk(inline(c.text)) } }
            case .math:
                break
            }
        }
        return out
    }
}

/// Simple TeX as plain Unicode: "Q = A \cdot v \cdot 24" → "Q = A · v · 24",
/// "x^2" → "x²", "\frac{a}{b}" → "a/b". nil when it uses something this
/// doesn't know (environments, matrices...): the app then shows the TeX.
enum TeX {
    static let symbols: [String: String] = [
        "cdot": "·", "times": "×", "div": "÷", "pm": "±", "mp": "∓",
        "le": "≤", "leq": "≤", "ge": "≥", "geq": "≥", "ne": "≠", "neq": "≠",
        "approx": "≈", "sim": "∼", "simeq": "≃", "equiv": "≡", "propto": "∝",
        "ll": "≪", "gg": "≫", "infty": "∞", "to": "→", "rightarrow": "→",
        "leftarrow": "←", "Rightarrow": "⇒", "Leftrightarrow": "⇔", "leftrightarrow": "↔",
        "rightleftharpoons": "⇌", "longrightarrow": "⟶", "mapsto": "↦",
        "sum": "∑", "prod": "∏", "int": "∫", "oint": "∮", "partial": "∂", "nabla": "∇",
        "degree": "°", "circ": "∘", "ldots": "…", "cdots": "⋯", "dots": "…",
        "in": "∈", "notin": "∉", "subset": "⊂", "subseteq": "⊆", "cup": "∪", "cap": "∩",
        "emptyset": "∅", "forall": "∀", "exists": "∃", "neg": "¬", "land": "∧", "lor": "∨",
        "langle": "⟨", "rangle": "⟩", "hbar": "ħ", "ell": "ℓ", "prime": "′", "perp": "⊥",
        "parallel": "∥", "angle": "∠", "triangle": "△", "star": "⋆", "ast": "∗",
        "%": "%", "$": "$", "{": "{", "}": "}", "_": "_", "&": "&", "#": "#", "|": "‖",
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ϵ", "varepsilon": "ε",
        "zeta": "ζ", "eta": "η", "theta": "θ", "vartheta": "ϑ", "iota": "ι", "kappa": "κ",
        "lambda": "λ", "mu": "μ", "nu": "ν", "xi": "ξ", "pi": "π", "varpi": "ϖ", "rho": "ρ",
        "sigma": "σ", "varsigma": "ς", "tau": "τ", "upsilon": "υ", "phi": "ϕ", "varphi": "φ",
        "chi": "χ", "psi": "ψ", "omega": "ω",
        "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ", "Xi": "Ξ", "Pi": "Π",
        "Sigma": "Σ", "Upsilon": "Υ", "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω",
    ]
    static let spaces: Set<String> = [",", ";", ":", "!", " ", "quad", "qquad", "thinspace", "enspace"]
    static let wrappers: Set<String> = ["mathrm", "text", "textrm", "textit", "mathit", "mathbf", "textbf",
                                        "mathsf", "mathcal", "boldsymbol", "operatorname", "mbox", "vec",
                                        "hat", "bar", "overline", "tilde", "dot", "underline", "displaystyle"]
    static let functions: Set<String> = ["sin", "cos", "tan", "cot", "sec", "csc", "arcsin", "arccos",
                                         "arctan", "sinh", "cosh", "tanh", "log", "ln", "lg", "exp",
                                         "lim", "max", "min", "sup", "inf", "det", "deg", "gcd", "mod"]
    static let up: [Character: Character] = [
        "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴", "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹",
        "+": "⁺", "-": "⁻", "−": "⁻", "=": "⁼", "(": "⁽", ")": "⁾", "n": "ⁿ", "i": "ⁱ",
    ]
    static let down: [Character: Character] = [
        "0": "₀", "1": "₁", "2": "₂", "3": "₃", "4": "₄", "5": "₅", "6": "₆", "7": "₇", "8": "₈", "9": "₉",
        "+": "₊", "-": "₋", "−": "₋", "=": "₌", "(": "₍", ")": "₎", "a": "ₐ", "e": "ₑ", "o": "ₒ",
        "x": "ₓ", "h": "ₕ", "k": "ₖ", "l": "ₗ", "m": "ₘ", "n": "ₙ", "p": "ₚ", "s": "ₛ", "t": "ₜ",
    ]

    static func unicode(_ tex: String) -> String? {
        var p = Parser(chars: Array(tex))
        let out = p.expression(until: nil)
        if p.failed { return nil }
        return out.replacingOccurrences(of: "  ", with: " ").trimmingCharacters(in: .whitespaces)
    }

    private struct Parser {
        let chars: [Character]
        var i = 0
        var failed = false

        mutating func expression(until end: Character?) -> String {
            var out = ""
            while i < chars.count && !failed {
                let ch = chars[i]
                if let e = end, ch == e {
                    i += 1
                    return out
                }
                i += 1
                switch ch {
                case "\\": out += command()
                case "{": out += expression(until: "}")
                case "}": break
                case "^": out += script(raised: true)
                case "_": out += script(raised: false)
                case "~": out += " "
                case "&": out += " "
                case "-": out += "−"
                default: out.append(ch)
                }
            }
            return out
        }

        mutating func argument() -> String {
            while i < chars.count && chars[i] == " " { i += 1 }
            guard i < chars.count else {
                failed = true
                return ""
            }
            let ch = chars[i]
            i += 1
            if ch == "{" { return expression(until: "}") }
            if ch == "\\" { return command() }
            return String(ch)
        }

        mutating func command() -> String {
            guard i < chars.count else {
                failed = true
                return ""
            }
            var name = ""
            if chars[i].isLetter {
                while i < chars.count && chars[i].isLetter {
                    name.append(chars[i])
                    i += 1
                }
            } else {
                name = String(chars[i])
                i += 1
            }
            if TeX.spaces.contains(name) { return " " }
            if let s = TeX.symbols[name] { return s }
            if TeX.functions.contains(name) { return name }
            if TeX.wrappers.contains(name) { return argument() }
            switch name {
            case "frac", "dfrac", "tfrac":
                let a = argument()
                let b = argument()
                return wrap(a) + "/" + wrap(b)
            case "sqrt":
                if i < chars.count && chars[i] == "[" {
                    while i < chars.count && chars[i] != "]" { i += 1 }
                    i += 1
                }
                return "√" + wrap(argument())
            case "left", "right", "big", "Big", "bigg", "Bigg", "bigl", "bigr", "Bigl", "Bigr":
                if i < chars.count && chars[i] == "." { i += 1 }
                return ""
            default:
                failed = true
                return ""
            }
        }

        mutating func script(raised: Bool) -> String {
            let g = argument()
            let table = raised ? TeX.up : TeX.down
            var mapped = ""
            for ch in g {
                guard let m = table[ch] else {
                    return (raised ? "^" : "_") + wrap(g)
                }
                mapped.append(m)
            }
            return mapped
        }

        func wrap(_ s: String) -> String {
            let t = s.trimmingCharacters(in: .whitespaces)
            if t.count <= 1 || t.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." }) { return t }
            return "(" + t + ")"
        }
    }
}
