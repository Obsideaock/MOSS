import SwiftUI
import UIKit

// One article or community page, laid out like the PC reader: the title,
// fold-out Properties (where the source and licence live), a key facts
// card, the text with links that show whether they're saved, and a
// floating toolbar for contents, find in page and text size. While an
// article is on its way it shows the receiving card and the text so far.

struct LinkTap: Identifiable {
    let ref: LinkRef
    let words: String
    var id: String { ref.id }
}

/// Holds the last preview render, so it's only redone when more text arrives.
final class PreviewCache {
    var length = -1
    var value = RenderedArticle()
}

struct ArticleScreen: View {
    let ref: LinkRef
    let open: (ReadRoute) -> Void

    @EnvironmentObject var shelf: Shelf
    @EnvironmentObject var library: Library
    @EnvironmentObject var pages: PageStore
    @EnvironmentObject var link: RadioLink
    @Environment(\.dismiss) private var dismiss
    @StateObject private var find = FindModel()

    enum Content {
        case article(SavedArticle, ArticleDoc)
        case page(SavedPage, CommunityPage, ArticleDoc)
    }

    @State private var content: Content? = nil
    @State private var rendered = RenderedArticle()
    @State private var topID: Int? = nil
    @State private var jump: Int? = nil
    @State private var linkTap: LinkTap? = nil
    @State private var afterSheet: (() -> Void)? = nil
    @State private var showContents = false
    @State private var showSize = false
    @State private var confirmRefresh = false
    @State private var confirmDelete = false
    @State private var preview = PreviewCache()
    @FocusState private var findFocused: Bool

    var body: some View {
        Group {
            if let c = content {
                reader(c)
            } else if let t = shelf.current, t.ref.id == ref.id {
                arriving(t.progress)
            } else {
                waiting
            }
        }
        .background(Theme.bg.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                crumb
            }
        }
        .toolbar(.hidden, for: .tabBar)
        .environment(\.openURL, OpenURLAction { url in
            if let r = LinkRef.from(url) {
                tapped(r, r.target)
                return .handled
            }
            return .systemAction
        })
        .onAppear {
            load()
            start()
        }
        .onChange(of: library.articles) { load() }
        .onChange(of: pages.saved) { load() }
        .onChange(of: shelf.style) { rerender() }
        .onChange(of: shelf.later) { rerender() }
        .sheet(item: $linkTap, onDismiss: runAfterSheet) { t in
            LinkSheet(tap: t) {
                afterSheet = {
                    shelf.getNow(t.ref)
                    open(t.ref.route)
                }
                linkTap = nil
            }
            .environmentObject(shelf)
            .environmentObject(link)
        }
        .sheet(isPresented: $showContents, onDismiss: runAfterSheet) {
            ContentsSheet(title: displayTitle, outline: rendered.outline, factsID: rendered.factsID,
                          currentID: currentSection, links: rendered.links) { choice in
                switch choice {
                case .jump(let id):
                    afterSheet = { jump = id }
                case .open(let r):
                    afterSheet = {
                        if shelf.isSaved(r) {
                            open(r.route)
                        } else {
                            linkTap = LinkTap(ref: r, words: r.target)
                        }
                    }
                case .getAll(let refs):
                    shelf.getAll(refs)
                }
            }
            .environmentObject(shelf)
        }
        .sheet(isPresented: $showSize) {
            TextSizeSheet()
                .environmentObject(shelf)
        }
        .confirmationDialog("Get a fresh copy over the radio?", isPresented: $confirmRefresh, titleVisibility: .visible) {
            Button("Get a fresh copy") {
                shelf.getNow(ref, refresh: true)
            }
        } message: {
            Text("This copy stays until the new one has arrived and checked out.")
        }
        .confirmationDialog("Delete this from your phone?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                delete()
            }
        } message: {
            Text("You can get it again over the radio.")
        }
    }

    // ------------------------------------------------------------ loading

    private func load() {
        switch ref.kind {
        case .article:
            if let a = library.find(ref.target), let text = library.text(of: a) {
                content = .article(a, ArticleText.parse(text))
            } else {
                content = nil
            }
        case .page:
            if let s = pages.find(ref.target), let p = pages.open(s) {
                content = .page(s, p, ArticleText.parse(p.text))
            } else {
                content = nil
            }
        }
        rerender()
    }

    /// Not on the phone yet: ask for it (unless it's already on its way, or just failed).
    private func start() {
        guard content == nil, !shelf.isCurrent(ref), !shelf.isQueued(ref), shelf.failure(ref) == nil else { return }
        shelf.getNow(ref)
    }

    private func rerender() {
        guard let c = content else { return }
        let me = titleKey(displayTitle)
        let others = library.articles.map { $0.title }.filter { titleKey($0) != me }
        var r = Renderer(style: shelf.style, state: { shelf.linkState($0) }, autoLink: others)
        rendered = r.render(doc(c), linkify: true)
        if find.active { find.update(rendered.blocks) }
    }

    private func previewRendered(_ text: String) -> RenderedArticle {
        let n = text.utf8.count
        if preview.length == n { return preview.value }
        var r = Renderer(style: shelf.style, state: { shelf.linkState($0) })
        preview.value = r.render(ArticleText.parse(text), linkify: false)
        preview.length = n
        return preview.value
    }

    private func doc(_ c: Content) -> ArticleDoc {
        switch c {
        case .article(_, let d): return d
        case .page(_, _, let d): return d
        }
    }

    private var displayTitle: String {
        switch content {
        case .article(let a, let d)?: return d.title ?? a.title
        case .page(_, let p, _)?: return p.deleted ? "Deleted page" : p.title
        case nil: return ref.kind == .page ? pageName(ref.target) : ref.target
        }
    }

    /// The section being read: the last heading at or above the top of the screen.
    private var currentSection: Int? {
        guard let top = topID else { return nil }
        return rendered.outline.last(where: { $0.id <= top })?.id
    }

    private func tapped(_ r: LinkRef, _ words: String) {
        if shelf.isSaved(r) {
            open(r.route)
        } else {
            linkTap = LinkTap(ref: r, words: words)
        }
    }

    private func runAfterSheet() {
        let next = afterSheet
        afterSheet = nil
        next?()
    }

    private func delete() {
        switch content {
        case .article(let a, _)?: library.delete(a)
        case .page(let s, _, _)?: pages.delete(s)
        case nil: break
        }
        dismiss()
    }

    private var plainText: String {
        switch content {
        case .article(let a, _)?: return library.plain(of: a)
        case .page(let s, _, _)?: return pages.plain(of: s)
        case nil: return ""
        }
    }

    private var scaled: (CGFloat) -> CGFloat {
        let scale = shelf.style.scale
        return { UIFontMetrics(forTextStyle: .body).scaledValue(for: $0 * CGFloat(scale)) }
    }

    private var titleFont: Font {
        .system(size: scaled(30), weight: .bold, design: shelf.style.serif ? .serif : .default)
    }

    private var crumb: some View {
        HStack(spacing: 0) {
            Text((content == nil ? "Radio" : (ref.kind == .page ? "Community" : "Wikipedia")) + " / ")
                .foregroundStyle(Theme.faint)
            Text(displayTitle)
                .foregroundStyle(Theme.muted)
                .fontWeight(.medium)
        }
        .font(.system(size: 13))
        .lineLimit(1)
        .frame(maxWidth: 220)
    }

    // ------------------------------------------------------------ the article

    @ViewBuilder
    private func reader(_ c: Content) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if let t = shelf.current, t.ref.id == ref.id {
                        ReceivingCard(progress: t.progress, title: "Getting a fresh copy",
                                      onCancel: { shelf.cancel(ref) })
                            .padding(.top, 6)
                            .padding(.bottom, 16)
                            .id(-3)
                    }
                    if let f = shelf.failure(ref) {
                        Notice(icon: "exclamationmark.triangle", color: Theme.orange,
                               text: "A fresh copy didn't arrive: \(f)")
                            .padding(.bottom, 16)
                            .onTapGesture { shelf.forgetFailure(ref) }
                            .id(-4)
                    }
                    Text(displayTitle)
                        .font(titleFont)
                        .foregroundStyle(Theme.text)
                        .padding(.top, 6)
                        .padding(.bottom, 12)
                        .id(-1)
                    PropertiesBox(rows: properties(c), summary: summary(c), open: $shelf.propertiesOpen)
                        .padding(.bottom, 16)
                        .id(-2)
                    if deletedPage(c) {
                        Text("Its author deleted this page.")
                            .foregroundStyle(Theme.muted)
                    }
                    ForEach(rendered.blocks) { b in
                        BlockView(block: b, find: find, scale: shelf.style.scale, onLink: tapped)
                            .id(b.id)
                    }
                    footer(c)
                }
                .scrollTargetLayout()
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
            .scrollPosition(id: $topID, anchor: .top)
            .onChange(of: jump) {
                guard let j = jump else { return }
                withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(j, anchor: .top) }
                jump = nil
            }
            .onChange(of: find.index) { toMatch(proxy) }
            .onChange(of: find.matches.count) { toMatch(proxy) }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if find.active {
                FindBar(find: find, focused: $findFocused, blocks: rendered.blocks)
            } else {
                readingBar
            }
        }
    }

    private func deletedPage(_ c: Content) -> Bool {
        if case .page(_, let p, _) = c { return p.deleted }
        return false
    }

    private func toMatch(_ proxy: ScrollViewProxy) {
        guard find.active, let b = find.currentBlock else { return }
        withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(b, anchor: UnitPoint(x: 0.5, y: 0.3)) }
    }

    private func properties(_ c: Content) -> [PropRow] {
        var rows: [PropRow] = []
        switch c {
        case .article(let a, let d):
            if let s = d.source, let url = URL(string: s), url.scheme == "https" || url.scheme == "http" {
                rows.append(PropRow(icon: "link", key: "source", value: .link("Original article on Wikipedia ↗", url)))
            }
            if let l = d.licence {
                rows.append(PropRow(icon: "building.columns", key: "licence", value: .text(l)))
            }
            rows.append(PropRow(icon: "calendar", key: "fetched",
                                value: .text("\(a.savedAt.formatted(date: .abbreviated, time: .omitted)), by radio in \(Int(a.seconds.rounded())) s · \(a.spores) spores")))
            rows.append(PropRow(icon: "text.alignleft", key: "length", value: .text("\(rendered.words) words")))
            rows.append(PropRow(icon: "tag", key: "tags", value: .tags(["#wikipedia", "#moss"])))
        case .page(let s, let p, _):
            rows.append(PropRow(icon: "person", key: "author", value: .text(p.author.isEmpty ? "anonymous" : p.author)))
            rows.append(PropRow(icon: "key", key: "key", value: .mono(p.fingerprint)))
            rows.append(PropRow(icon: "checkmark.seal", key: "signed",
                                value: .text("v\(p.version), \(p.signed.formatted(date: .abbreviated, time: .omitted)) · signature checked")))
            rows.append(PropRow(icon: "link", key: "address", value: .mono(p.address)))
            rows.append(PropRow(icon: "calendar", key: "fetched",
                                value: .text("\(s.savedAt.formatted(date: .abbreviated, time: .omitted)), by radio in \(Int(s.seconds.rounded())) s · \(s.spores) spores")))
            rows.append(PropRow(icon: "tag", key: "tags", value: .tags(["#community", "#moss"])))
        }
        return rows
    }

    private func summary(_ c: Content) -> String {
        switch c {
        case .article(let a, _): return "\(shortDate(a.savedAt)) · \(a.spores) spores"
        case .page(_, let p, _): return "by \(p.author.isEmpty ? "anonymous" : p.author) · v\(p.version)"
        }
    }

    @ViewBuilder
    private func footer(_ c: Content) -> some View {
        let text: String = {
            switch c {
            case .article(let a, let d):
                let licence = d.licence.map { ", text under \($0)" } ?? ""
                return "From Wikipedia\(licence). Saved on this phone \(a.savedAt.formatted(date: .abbreviated, time: .shortened))."
            case .page(let s, let p, _):
                return "Signed by \(p.fingerprint). Saved on this phone \(s.savedAt.formatted(date: .abbreviated, time: .shortened))."
            }
        }()
        Text(text)
            .font(.system(size: 12.5))
            .foregroundStyle(Theme.faint)
            .padding(.top, 18)
    }

    private var readingBar: some View {
        HStack(spacing: 2) {
            toolButton("list.bullet.indent", "Contents") { showContents = true }
            toolButton("magnifyingglass", "Find in page") {
                find.active = true
                findFocused = true
            }
            toolButton("textformat.size", "Text size") { showSize = true }
            toolButton("arrow.clockwise", "Get a fresh copy") { confirmRefresh = true }
                .disabled(shelf.isCurrent(ref))
            Menu {
                ShareLink(item: plainText, subject: Text(displayTitle)) {
                    Label("Share the text", systemImage: "square.and.arrow.up")
                }
                Button {
                    UIPasteboard.general.string = ref.kind == .page ? ref.target : displayTitle
                } label: {
                    Label(ref.kind == .page ? "Copy the address" : "Copy the title", systemImage: "doc.on.doc")
                }
                Button(role: .destructive) {
                    confirmDelete = true
                } label: {
                    Label("Delete from this phone", systemImage: "trash")
                }
            } label: {
                toolIcon("ellipsis")
            }
            .accessibilityLabel("More")
        }
        .padding(5)
        .background(.ultraThinMaterial, in: Capsule())
        .background(Theme.bg2.opacity(0.6), in: Capsule())
        .overlay(Capsule().stroke(Theme.border2, lineWidth: 1))
        .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
        .padding(.bottom, 8)
    }

    private func toolButton(_ icon: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            toolIcon(icon)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func toolIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 19))
            .foregroundStyle(Theme.muted)
            .frame(width: 54, height: 42)
            .contentShape(Rectangle())
    }

    // ------------------------------------------------------------ on its way

    private func arriving(_ p: TransferProgress) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ReceivingCard(progress: p, onCancel: { shelf.cancel(ref) })
                    .padding(.top, 6)
                    .padding(.bottom, 22)
                Text(displayTitle)
                    .font(titleFont)
                    .foregroundStyle(Theme.text)
                    .padding(.bottom, 12)
                let r = previewRendered(p.preview)
                ForEach(r.blocks) { b in
                    BlockView(block: b, find: find, scale: shelf.style.scale, onLink: tapped)
                }
                if p.preview.isEmpty || p.firstMissing != nil || p.have.count < p.total || p.total == 0 {
                    Ghost()
                        .padding(.top, 4)
                }
                if let m = p.firstMissing {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "clock")
                            .foregroundStyle(Theme.orange)
                        Text("The rest appears when spore \(m + 1) arrives. " +
                             (p.laterHere == 1 ? "1 later spore is already here." : "\(p.laterHere) later spores are already here."))
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.muted)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.border2, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                    .padding(.top, 14)
                }
                if ref.kind == .page {
                    Text("Community pages appear once they've arrived and their signature checks out.")
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.faint)
                        .padding(.top, 12)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 30)
        }
    }

    private var waiting: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(displayTitle)
                    .font(titleFont)
                    .foregroundStyle(Theme.text)
                    .padding(.top, 8)
                if let f = shelf.failure(ref) {
                    Notice(icon: "exclamationmark.triangle", color: Theme.orange, text: f)
                    WideButton(title: "Try again", icon: "arrow.clockwise", primary: true) {
                        shelf.getNow(ref)
                    }
                } else if shelf.isQueued(ref) {
                    if !link.isReady {
                        Notice(icon: "antenna.radiowaves.left.and.right", text: "Waiting for your radio. Connect it in the Radio tab and this starts by itself.")
                    } else if let c = shelf.current {
                        Notice(icon: "clock", text: "Waiting its turn: after \(c.ref.label)" +
                               ((shelf.place(ref) ?? 0) > 0 ? " and \(shelf.place(ref) ?? 0) more." : "."))
                    } else {
                        Notice(icon: "clock", text: "Waiting its turn on the radio.")
                    }
                    Button("Cancel") { shelf.cancel(ref) }
                        .foregroundStyle(Theme.accent)
                } else {
                    Notice(icon: "doc.text", text: "This isn't on your phone yet.")
                    WideButton(title: "Get it now", detail: "About a minute over radio, encrypted",
                               icon: "dot.radiowaves.left.and.right", primary: true) {
                        shelf.getNow(ref)
                    }
                }
                Ghost()
                    .padding(.top, 8)
            }
            .padding(.horizontal, 20)
        }
    }
}

/// Grey bars where text will be.
struct Ghost: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach([0.94, 0.88, 0.7], id: \.self) { w in
                GeometryReader { g in
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Theme.bgAlt)
                        .frame(width: g.size.width * w, height: 12)
                }
                .frame(height: 12)
            }
        }
        .accessibilityHidden(true)
    }
}

// ------------------------------------------------------------ blocks

struct BlockView: View {
    let block: RBlock
    @ObservedObject var find: FindModel
    let scale: Double
    let onLink: (LinkRef, String) -> Void

    private var marking: Bool { find.active && !find.query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        switch block.kind {
        case .text(let s, let role):
            textBlock(marking ? Finder.mark(s, find.query.trimmingCharacters(in: .whitespaces),
                                            current: find.current(in: block.id)) : s, role)
        case .facts(let rows):
            FactsCard(rows: rows, marks: cellMarks(rows))
                .padding(.top, 4)
                .padding(.bottom, 18)
        case .table(let caption, let rows):
            TableBlock(caption: caption, rows: rows, marks: cellMarks(rows), scale: scale)
                .padding(.bottom, 18)
        case .math(let s, let readable):
            MathBlock(text: s, readable: readable, scale: scale)
                .padding(.bottom, 16)
        }
    }

    private func size(_ s: CGFloat) -> CGFloat {
        UIFontMetrics(forTextStyle: .body).scaledValue(for: s * CGFloat(scale))
    }

    @ViewBuilder
    private func textBlock(_ s: NSAttributedString, _ role: RBlock.Role) -> some View {
        switch role {
        case .heading(let level):
            RichText(text: s, onLink: onLink)
                .padding(.top, level <= 2 ? 22 : 16)
                .padding(.bottom, 8)
                .accessibilityAddTraits(.isHeader)
        case .paragraph:
            RichText(text: s, onLink: onLink)
                .padding(.bottom, 16)
        case .hatnote:
            RichText(text: s, onLink: onLink)
                .padding(.leading, 16)
                .padding(.bottom, 12)
        case .quote:
            RichText(text: s, onLink: onLink)
                .padding(.leading, 14)
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(Theme.accent.opacity(0.6))
                        .frame(width: 3)
                }
                .padding(.bottom, 16)
        case .bullet(let depth):
            HStack(alignment: .top, spacing: 9) {
                Text(depth == 0 ? "•" : "◦")
                    .font(.system(size: size(17)))
                    .foregroundStyle(Theme.muted)
                RichText(text: s, onLink: onLink)
            }
            .padding(.leading, CGFloat(depth) * 18 + 4)
            .padding(.bottom, 7)
        case .numbered(let n):
            HStack(alignment: .top, spacing: 8) {
                Text("\(n).")
                    .font(.system(size: size(17)))
                    .monospacedDigit()
                    .foregroundStyle(Theme.muted)
                    .frame(minWidth: size(22), alignment: .trailing)
                RichText(text: s, onLink: onLink)
            }
            .padding(.bottom, 7)
        }
    }

    /// For each cell: 0 no match, 1 a match, 2 the current match.
    private func cellMarks(_ rows: [[RCell]]) -> [[Int]] {
        guard marking else { return [] }
        let q = find.query.trimmingCharacters(in: .whitespaces)
        let current = find.current(in: block.id)
        var seen = 0
        var out: [[Int]] = []
        for row in rows {
            var marks: [Int] = []
            for c in row {
                let k = Finder.count(c.plain, q)
                if k == 0 {
                    marks.append(0)
                } else if let cur = current, cur >= seen && cur < seen + k {
                    marks.append(2)
                } else {
                    marks.append(1)
                }
                seen += k
            }
            out.append(marks)
        }
        return out
    }
}

private func markColor(_ m: Int) -> Color {
    switch m {
    case 2: return Theme.orange.opacity(0.5)
    case 1: return Theme.mark
    default: return Color.clear
    }
}

/// The key facts box: collapsible, label and value rows, header rows as a tinted band.
struct FactsCard: View {
    let rows: [[RCell]]
    let marks: [[Int]]
    @State private var open = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.snappy(duration: 0.2)) { open.toggle() }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.faint)
                        .rotationEffect(.degrees(open ? 0 : -90))
                    Text("Key facts")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                ForEach(Array(rows.enumerated()), id: \.offset) { item in
                    Rectangle()
                        .fill(Theme.border)
                        .frame(height: 1)
                    row(item.element, item.offset < marks.count ? marks[item.offset] : [])
                }
            }
        }
        .background(Theme.bgAlt, in: RoundedRectangle(cornerRadius: 9))
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.border, lineWidth: 1))
    }

    private func mark(_ marks: [Int], _ i: Int) -> Int {
        i < marks.count ? marks[i] : 0
    }

    @ViewBuilder
    private func row(_ cells: [RCell], _ marks: [Int]) -> some View {
        let visible = cells.filter { !$0.up }
        if !visible.isEmpty && visible.allSatisfy({ $0.head }) {
            Text(visible.map { $0.plain }.joined(separator: " "))
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(Theme.text)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Theme.tint)
                .background(markColor(marks.max() ?? 0))
        } else if visible.count == 1 {
            Text(visible[0].text)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(markColor(mark(marks, 0)))
        } else if visible.count > 1 {
            HStack(alignment: .top, spacing: 10) {
                Text(visible[0].plain)
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.muted)
                    .padding(.horizontal, 2)
                    .background(markColor(mark(marks, 0)), in: RoundedRectangle(cornerRadius: 3))
                    .containerRelativeFrame(.horizontal, alignment: .leading) { w, _ in w * 0.32 }
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(1..<visible.count, id: \.self) { i in
                        Text(visible[i].text)
                            .padding(.horizontal, 2)
                            .background(markColor(mark(marks, i)), in: RoundedRectangle(cornerRadius: 3))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
    }
}

/// A table: scrolls sideways when it's wider than the screen.
struct TableBlock: View {
    let caption: String
    let rows: [[RCell]]
    let marks: [[Int]]
    let scale: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !caption.isEmpty {
                Text(caption)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.muted)
            }
            ScrollView(.horizontal, showsIndicators: true) {
                Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { item in
                        GridRow {
                            ForEach(Array(item.element.enumerated()), id: \.offset) { cell in
                                Text(cell.element.up ? AttributedString("") : cell.element.text)
                                    .frame(width: width(cell.element), alignment: .topLeading)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(.vertical, 6)
                                    .background(markColor(mark(item.offset, cell.offset)))
                                    .gridCellColumns(max(cell.element.span, 1))
                            }
                        }
                        if item.offset < rows.count - 1 {
                            Rectangle()
                                .fill(item.element.allSatisfy({ $0.head }) ? Theme.border2 : Theme.border)
                                .frame(height: 1)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            }
            .background(Theme.bgAlt, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.border, lineWidth: 1))
        }
    }

    private func mark(_ r: Int, _ c: Int) -> Int {
        guard r < marks.count, c < marks[r].count else { return 0 }
        return marks[r][c]
    }

    /// Wide enough for short cells on one line; long ones wrap at about 240 points.
    private func width(_ c: RCell) -> CGFloat {
        let perChar = UIFontMetrics(forTextStyle: .body).scaledValue(for: 7.6 * CGFloat(scale))
        let span = CGFloat(max(c.span, 1))
        return min(240 * span, max(24, CGFloat(c.plain.count) * perChar + 6))
    }
}

struct MathBlock: View {
    let text: String
    let readable: Bool
    let scale: Double

    var body: some View {
        ViewThatFits(in: .horizontal) {
            formula
                .frame(maxWidth: .infinity)
            ScrollView(.horizontal, showsIndicators: false) {
                formula
            }
        }
    }

    @ViewBuilder
    private var formula: some View {
        if readable {
            Text(text)
                .font(.system(size: UIFontMetrics(forTextStyle: .body).scaledValue(for: 20 * CGFloat(scale)), design: .serif).italic())
                .foregroundStyle(Theme.text)
                .padding(.vertical, 4)
                .textSelection(.enabled)
        } else {
            Text(text)
                .font(.system(size: UIFontMetrics(forTextStyle: .body).scaledValue(for: 14 * CGFloat(scale)), design: .monospaced))
                .foregroundStyle(Theme.muted)
                .padding(10)
                .background(Theme.field, in: RoundedRectangle(cornerRadius: 8))
                .textSelection(.enabled)
        }
    }
}

// ------------------------------------------------------------ properties

struct PropRow: Identifiable {
    enum Value {
        case text(String)
        case mono(String)
        case link(String, URL)
        case tags([String])
    }
    let icon: String
    let key: String
    let value: Value
    var id: String { key }
}

/// Like Obsidian's Properties: folds shut to one line, and remembers.
struct PropertiesBox: View {
    let rows: [PropRow]
    let summary: String
    @Binding var open: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.snappy(duration: 0.2)) { open.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .rotationEffect(.degrees(open ? 0 : -90))
                    Text("Properties")
                        .font(.system(size: 13, weight: .semibold))
                    if !open {
                        Text(summary)
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.faint)
                            .lineLimit(1)
                            .padding(.leading, 4)
                    }
                    Spacer()
                }
                .foregroundStyle(Theme.muted)
                .padding(.bottom, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                ForEach(rows) { r in
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        HStack(spacing: 8) {
                            Image(systemName: r.icon)
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.faint)
                                .frame(width: 16)
                            Text(r.key)
                                .font(.system(size: 14.5))
                                .foregroundStyle(Theme.muted)
                        }
                        .frame(width: 104, alignment: .leading)
                        value(r.value)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.vertical, 5)
                }
            }
            Rectangle()
                .fill(Theme.border)
                .frame(height: 1)
                .padding(.top, open ? 8 : 2)
        }
    }

    @ViewBuilder
    private func value(_ v: PropRow.Value) -> some View {
        switch v {
        case .text(let s):
            Text(s)
                .font(.system(size: 14.5))
                .foregroundStyle(Theme.text)
        case .mono(let s):
            Text(s)
                .font(.system(size: 13, design: .monospaced))
                .foregroundStyle(Theme.text)
                .textSelection(.enabled)
        case .link(let s, let url):
            Link(s, destination: url)
                .font(.system(size: 14.5))
                .foregroundStyle(Theme.accent)
        case .tags(let tags):
            HStack(spacing: 6) {
                ForEach(tags, id: \.self) { t in
                    Text(t)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 1)
                        .background(Theme.tint, in: Capsule())
                        .overlay(Capsule().stroke(Theme.accent.opacity(0.3), lineWidth: 1))
                }
            }
        }
    }
}

// ------------------------------------------------------------ find in page

struct FindBar: View {
    @ObservedObject var find: FindModel
    var focused: FocusState<Bool>.Binding
    let blocks: [RBlock]

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(Theme.faint)
                TextField("", text: $find.query, prompt: Text("Find in page").foregroundStyle(Theme.faint))
                    .focused(focused)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .foregroundStyle(Theme.text)
                    .onSubmit { find.step(1) }
                if !find.query.isEmpty {
                    Text(find.matches.isEmpty ? "none" : "\(find.index + 1) of \(find.matches.count)")
                        .font(.system(size: 13.5))
                        .monospacedDigit()
                        .foregroundStyle(Theme.muted)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 38)
            .background(Theme.field, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.accent, lineWidth: 1))
            arrow("chevron.up", "Previous match") { find.step(-1) }
            arrow("chevron.down", "Next match") { find.step(1) }
            Button("Done") {
                focused.wrappedValue = false
                find.close()
            }
            .foregroundStyle(Theme.accent)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Theme.bg2)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Theme.border)
                .frame(height: 1)
        }
        .onChange(of: find.query) { find.update(blocks) }
    }

    private func arrow(_ icon: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.text)
                .frame(width: 34, height: 34)
                .background(Theme.field, in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(find.matches.isEmpty)
        .accessibilityLabel(label)
    }
}

// ------------------------------------------------------------ sheets

/// Tapping a link to something that isn't on the phone yet.
struct LinkSheet: View {
    let tap: LinkTap
    let getNow: () -> Void

    @EnvironmentObject var shelf: Shelf
    @EnvironmentObject var link: RadioLink
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let later = shelf.isLater(tap.ref)
        let page = tap.ref.kind == .page
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(page ? pageName(tap.ref.target) : tap.ref.target)
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text(subtitle)
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.muted)
                    .padding(.top, 4)
                    .padding(.bottom, 16)
                WideButton(title: "Get it now",
                           detail: link.isReady ? "About a minute over radio, encrypted" : "It starts when your radio connects",
                           icon: "dot.radiowaves.left.and.right", primary: true, action: getNow)
                WideButton(title: later ? "Remove from Read later" : "Read later",
                           detail: later ? nil : "Add it to your list and get it when you’re ready",
                           icon: later ? "minus.circle" : "text.badge.plus") {
                    shelf.toggleLater(tap.ref)
                    dismiss()
                }
                .padding(.top, 8)
                WideButton(title: page ? "Copy the address" : "Copy the title", icon: "doc.on.doc") {
                    UIPasteboard.general.string = tap.ref.target
                    dismiss()
                }
                .padding(.top, 8)
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "link")
                    Text("Solid links are saved and open straight away. Dotted ones aren’t on the phone yet. Orange ones are on your Read later list.")
                }
                .font(.system(size: 13))
                .foregroundStyle(Theme.faint)
                .padding(.top, 14)
            }
            .padding(.horizontal, 16)
            .padding(.top, 24)
            .padding(.bottom, 20)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.bg2)
    }

    private var subtitle: String {
        var s = ""
        if titleKey(tap.words) != titleKey(tap.ref.target) && !tap.words.isEmpty {
            s = "You tapped “\(tap.words)”. "
        }
        if tap.ref.kind == .page {
            s += "A community page: \(tap.ref.target). "
        }
        if shelf.isQueued(tap.ref) {
            s += "It’s waiting its turn on the radio."
        } else {
            s += "It isn’t on this phone yet."
        }
        return s
    }
}

struct ContentsSheet: View {
    enum Choice {
        case jump(Int)
        case open(LinkRef)
        case getAll([LinkRef])
    }

    let title: String
    let outline: [OutlineItem]
    let factsID: Int?
    let currentID: Int?
    let links: [LinkRef]
    let choose: (Choice) -> Void

    @EnvironmentObject var shelf: Shelf
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let missing = links.filter { !shelf.isSaved($0) && !shelf.isCurrent($0) && !shelf.isQueued($0) }
        NavigationStack {
            List {
                Section {
                    heading(title, level: 0, id: -1, icon: "doc.text", current: currentID == nil)
                    if let f = factsID {
                        heading("Key facts", level: 2, id: f, icon: nil, current: false)
                    }
                    ForEach(outline) { o in
                        heading(o.title, level: o.level, id: o.id, icon: nil, current: o.id == currentID)
                    }
                }
                if !links.isEmpty {
                    Section {
                        ForEach(links) { l in
                            linkRow(l)
                        }
                        if !missing.isEmpty {
                            Button {
                                choose(.getAll(missing))
                                dismiss()
                            } label: {
                                Label(missing.count == 1 ? "Get the one not saved · about a minute"
                                          : "Get the \(missing.count) not saved · about a minute each",
                                      systemImage: "arrow.down.circle")
                                    .foregroundStyle(Theme.accent)
                            }
                            .listRowBackground(Theme.bg2)
                        }
                    } header: {
                        Text("Links in this article · \(links.count)")
                            .foregroundStyle(Theme.muted)
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Theme.bg2)
            .navigationTitle("Contents")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(Theme.accent)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Theme.bg2)
    }

    private func heading(_ text: String, level: Int, id: Int, icon: String?, current: Bool) -> some View {
        Button {
            choose(.jump(id))
            dismiss()
        } label: {
            HStack(spacing: 10) {
                if let i = icon {
                    Image(systemName: i)
                        .foregroundStyle(Theme.faint)
                }
                Text(text)
                    .font(.system(size: 16, weight: current ? .semibold : .regular))
                    .foregroundStyle(current ? Theme.accent : (level <= 1 ? Theme.text : Theme.muted))
                    .lineLimit(2)
                Spacer()
            }
            .padding(.leading, CGFloat(max(level - 1, 0)) * 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(current ? Theme.tint : Theme.bg2)
        .listRowSeparator(.hidden)
    }

    private func linkLook(_ l: LinkRef, _ state: LinkState) -> (icon: String, color: Color, status: String) {
        if shelf.isCurrent(l) { return ("dot.radiowaves.left.and.right", Theme.accent, "receiving") }
        if shelf.isQueued(l) { return ("clock", Theme.muted, "up next") }
        switch state {
        case .saved: return ("checkmark.circle", Theme.accent, "saved")
        case .later: return ("clock", Theme.orange, "read later")
        case .missing: return ("doc.text", Theme.faint, "not saved")
        }
    }

    private func linkRow(_ l: LinkRef) -> some View {
        let state = shelf.linkState(l)
        let look = linkLook(l, state)
        let icon = look.icon, color = look.color, status = look.status
        return Button {
            choose(.open(l))
            dismiss()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .foregroundStyle(color)
                    .frame(width: 22)
                Text(l.kind == .page ? pageName(l.target) : l.target)
                    .font(.system(size: 16))
                    .foregroundStyle(state == .saved ? Theme.text : Theme.muted)
                    .lineLimit(1)
                Spacer()
                Text(status)
                    .font(.system(size: 12.5))
                    .foregroundStyle(color)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(Theme.bg2)
        .listRowSeparator(.hidden)
    }
}

struct TextSizeSheet: View {
    @EnvironmentObject var shelf: Shelf

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Text")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.text)
            HStack(spacing: 14) {
                Button {
                    shelf.style.scale = max(0.8, ((shelf.style.scale - 0.1) * 10).rounded() / 10)
                } label: {
                    Image(systemName: "textformat.size.smaller")
                }
                .accessibilityLabel("Smaller")
                Slider(value: $shelf.style.scale, in: 0.8...1.6, step: 0.1)
                    .tint(Theme.accent)
                Button {
                    shelf.style.scale = min(1.6, ((shelf.style.scale + 0.1) * 10).rounded() / 10)
                } label: {
                    Image(systemName: "textformat.size.larger")
                }
                .accessibilityLabel("Larger")
            }
            .foregroundStyle(Theme.text)
            Text("\(Int((shelf.style.scale * 100).rounded())) %")
                .font(.system(size: 14))
                .monospacedDigit()
                .foregroundStyle(Theme.muted)
            Picker("Typeface", selection: $shelf.style.serif) {
                Text("Sans serif").tag(false)
                Text("Serif").tag(true)
            }
            .pickerStyle(.segmented)
            Spacer(minLength: 0)
        }
        .padding(20)
        .presentationDetents([.height(260)])
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.bg2)
    }
}
