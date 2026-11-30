import SwiftUI

// The Read tab: a pocket version of the PC reader's left sidebar (what's
// saved, Read later, community pages), with search on top. Typing searches
// what's already on the phone straight away; asking the Seed Vault goes
// over the radio.

struct ReadView: View {
    let showRadio: () -> Void

    @EnvironmentObject var shelf: Shelf
    @EnvironmentObject var link: RadioLink
    @StateObject private var search = RadioSearch()
    @State private var path: [ReadRoute] = []
    @State private var query = ""
    @FocusState private var focused: Bool

    private var searching: Bool { focused || !query.isEmpty }

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                if !searching {
                    header
                }
                searchBar
                if searching {
                    SearchPanel(query: query, search: search, open: open, ask: ask, pick: pick)
                } else {
                    LibraryTree(open: open, pick: pick)
                }
            }
            .background(Theme.bg.ignoresSafeArea())
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !searching {
                    StatusStrip()
                }
            }
            .animation(.snappy(duration: 0.2), value: searching)
            .navigationTitle("Library")
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: ReadRoute.self) { route in
                ArticleScreen(ref: route.ref, open: open)
            }
        }
    }

    private func open(_ route: ReadRoute) {
        path.append(route)
    }

    /// A recent search, tapped.
    private func pick(_ q: String) {
        query = q
        ask()
    }

    private func ask() {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        if CommunityPage.isAddress(q) {
            open(.page(q))
            return
        }
        shelf.remember(q)
        search.run(q, shelf: shelf)
    }

    private var header: some View {
        HStack {
            HStack(spacing: 8) {
                Image(systemName: "leaf.fill")
                    .font(.system(size: 19))
                    .foregroundStyle(Theme.accent)
                Text("MOSS")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(Theme.text)
            }
            Spacer()
            Button(action: showRadio) {
                RadioPill()
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 12)
    }

    private var searchBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(Theme.faint)
                TextField("", text: $query,
                          prompt: Text("Search Wikipedia and pages").foregroundStyle(Theme.faint))
                    .focused($focused)
                    .submitLabel(.search)
                    .onSubmit(ask)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .foregroundStyle(Theme.text)
                if !query.isEmpty {
                    Button {
                        query = ""
                        search.reset()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(Theme.faint)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear")
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 40)
            .background(Theme.field, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(focused ? Theme.accent : Theme.border, lineWidth: 1))
            if searching {
                Button("Cancel") {
                    query = ""
                    focused = false
                    search.reset()
                }
                .foregroundStyle(Theme.accent)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, searching ? 8 : 0)
        .padding(.bottom, 6)
    }
}

/// The radio's state, top right: tap it to go to the Radio tab.
struct RadioPill: View {
    @EnvironmentObject var link: RadioLink

    var body: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(Theme.muted)
                .lineLimit(1)
        }
        .padding(.leading, 9)
        .padding(.trailing, 11)
        .padding(.vertical, 5)
        .background(Theme.bg2, in: Capsule())
        .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
    }

    private var text: String {
        switch link.phase {
        case .ready: return "\(link.radioName) · \(link.channelName)"
        case .connecting, .preparing: return "Connecting…"
        case .scanning: return "Looking for radios"
        case .bluetoothOff: return "Bluetooth off"
        case .idle: return "No radio · connect"
        }
    }

    private var color: Color {
        switch link.phase {
        case .ready: return Theme.green
        case .connecting, .preparing, .scanning: return Theme.orange
        default: return Theme.faint
        }
    }
}

// ------------------------------------------------------------ the library

extension View {
    /// A row of the library tree: edge to edge, no separators, on the background.
    func treeRow() -> some View {
        self.listRowInsets(EdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 16))
            .listRowSeparator(.hidden)
            .listRowBackground(Theme.bg)
    }
}

struct FolderRow: View {
    let title: String
    let icon: String
    let count: Int
    @Binding var folded: Bool

    var body: some View {
        Button {
            withAnimation(.snappy(duration: 0.2)) { folded.toggle() }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.faint)
                    .rotationEffect(.degrees(folded ? -90 : 0))
                    .frame(width: 16)
                Image(systemName: icon)
                    .font(.system(size: 15))
                    .foregroundStyle(Theme.faint)
                    .frame(width: 20)
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.muted)
                Spacer()
                if count > 0 {
                    Text("\(count)")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.faint)
                }
            }
            .frame(minHeight: 42)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .treeRow()
    }
}

/// A file in the tree, with Obsidian's indent guide down its left.
struct ChildRow: View {
    let icon: String
    let title: String
    var trailing: String? = nil
    var dot: Color? = nil
    var muted = false
    var accent = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 15))
                .foregroundStyle(accent ? Theme.accent : Theme.faint)
                .frame(width: 20)
            Text(title)
                .font(.system(size: accent ? 15 : 16))
                .foregroundStyle(accent ? Theme.accent : (muted ? Theme.muted : Theme.text))
                .lineLimit(1)
            Spacer(minLength: 8)
            if let d = dot {
                Circle()
                    .fill(d)
                    .frame(width: 7, height: 7)
            }
            if let t = trailing {
                Text(t)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.faint)
                    .lineLimit(1)
            }
        }
        .padding(.leading, 26)
        .frame(minHeight: 40)
        .contentShape(Rectangle())
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(Theme.border)
                .frame(width: 1)
                .padding(.leading, 7)
        }
    }
}

struct HintRow: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(Theme.faint)
            .padding(.leading, 26)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(Theme.border)
                    .frame(width: 1)
                    .padding(.leading, 7)
            }
            .treeRow()
    }
}

func shortDate(_ d: Date) -> String {
    if Calendar.current.isDateInToday(d) { return "Today" }
    if Calendar.current.isDateInYesterday(d) { return "Yesterday" }
    return d.formatted(.dateTime.day().month(.abbreviated))
}

func byteText(_ n: Int) -> String {
    return ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file)
}

/// The name part of a moss: address, for showing a page we don't have yet.
func pageName(_ address: String) -> String {
    if let p = CommunityPage.parseAddress(address) {
        return p.name.replacingOccurrences(of: "-", with: " ").capitalizedFirst
    }
    return address
}

struct LibraryTree: View {
    let open: (ReadRoute) -> Void
    let pick: (String) -> Void

    @EnvironmentObject var shelf: Shelf
    @EnvironmentObject var library: Library
    @EnvironmentObject var pages: PageStore
    @AppStorage("fold.wikipedia") private var foldWiki = false
    @AppStorage("fold.later") private var foldLater = false
    @AppStorage("fold.queue") private var foldQueue = false
    @AppStorage("fold.community") private var foldCommunity = false

    var body: some View {
        List {
            if !shelf.recents.isEmpty {
                RecentChips(recents: shelf.recents, pick: pick)
                    .treeRow()
            }
            if let t = shelf.current {
                Button {
                    open(t.ref.route)
                } label: {
                    ReceivingRow(transfer: t)
                }
                .buttonStyle(.plain)
                .treeRow()
            }

            FolderRow(title: "Wikipedia", icon: "folder", count: library.articles.count, folded: $foldWiki)
            if !foldWiki {
                if library.articles.isEmpty {
                    HintRow(text: "Articles you read are kept here, and open with no radio.")
                }
                ForEach(library.articles) { a in
                    Button {
                        open(.article(a.title))
                    } label: {
                        ChildRow(icon: "doc.text", title: a.title, trailing: shortDate(a.savedAt))
                    }
                    .buttonStyle(.plain)
                    .treeRow()
                    .swipeActions {
                        Button(role: .destructive) {
                            library.delete(a)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                    .contextMenu {
                        Button {
                            shelf.getNow(LinkRef(kind: .article, target: a.title), refresh: true)
                        } label: {
                            Label("Get a fresh copy", systemImage: "arrow.clockwise")
                        }
                        Button(role: .destructive) {
                            library.delete(a)
                        } label: {
                            Label("Delete from this phone", systemImage: "trash")
                        }
                    }
                }
            }

            FolderRow(title: "Read later", icon: "list.bullet", count: shelf.later.count, folded: $foldLater)
            if !foldLater {
                if shelf.later.isEmpty {
                    HintRow(text: "Tap a link that isn't saved yet and choose Read later: it waits here.")
                }
                ForEach(shelf.later) { r in
                    Button {
                        open(r.route)
                    } label: {
                        ChildRow(icon: "doc.text", title: laterTitle(r), trailing: status(r),
                                 dot: shelf.isSaved(r) ? nil : Theme.orange, muted: !shelf.isSaved(r))
                    }
                    .buttonStyle(.plain)
                    .treeRow()
                    .swipeActions {
                        Button(role: .destructive) {
                            shelf.dropLater(r)
                        } label: {
                            Label("Remove", systemImage: "minus.circle")
                        }
                        if !shelf.isSaved(r) {
                            Button {
                                shelf.getAll([r])
                            } label: {
                                Label("Get it", systemImage: "arrow.down.circle")
                            }
                            .tint(Theme.accent)
                        }
                    }
                }
                let waiting = shelf.laterMissing.filter { !shelf.isQueued($0) && !shelf.isCurrent($0) }
                if !waiting.isEmpty {
                    Button {
                        shelf.getAll(waiting)
                    } label: {
                        ChildRow(icon: "arrow.down.circle",
                                 title: waiting.count == 1 ? "Get it · about a minute over radio"
                                     : "Get all \(waiting.count) · about a minute each over radio",
                                 accent: true)
                    }
                    .buttonStyle(.plain)
                    .treeRow()
                }
            }

            if !shelf.queue.isEmpty {
                FolderRow(title: "Up next", icon: "arrow.down.circle", count: shelf.queue.count, folded: $foldQueue)
                if !foldQueue {
                    ForEach(shelf.queue) { r in
                        ChildRow(icon: "clock", title: laterTitle(r), trailing: "waiting", muted: true)
                            .treeRow()
                            .swipeActions {
                                Button(role: .destructive) {
                                    shelf.cancel(r)
                                } label: {
                                    Label("Cancel", systemImage: "xmark")
                                }
                            }
                    }
                    Button {
                        shelf.cancelQueue()
                    } label: {
                        ChildRow(icon: "xmark.circle", title: "Cancel all waiting", muted: true)
                    }
                    .buttonStyle(.plain)
                    .treeRow()
                }
            }

            FolderRow(title: "Community", icon: "person", count: pages.saved.count, folded: $foldCommunity)
            if !foldCommunity {
                if pages.saved.isEmpty {
                    HintRow(text: "Community pages you open are kept here. Search for them, or paste a moss: address.")
                }
                ForEach(pages.saved) { p in
                    Button {
                        open(.page(p.address))
                    } label: {
                        ChildRow(icon: "person.crop.square", title: p.title,
                                 trailing: p.author.isEmpty ? "anonymous" : p.author)
                    }
                    .buttonStyle(.plain)
                    .treeRow()
                    .swipeActions {
                        Button(role: .destructive) {
                            pages.delete(p)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                    .contextMenu {
                        Button {
                            shelf.getNow(LinkRef(kind: .page, target: p.address), refresh: true)
                        } label: {
                            Label("Get a fresh copy", systemImage: "arrow.clockwise")
                        }
                        Button(role: .destructive) {
                            pages.delete(p)
                        } label: {
                            Label("Delete from this phone", systemImage: "trash")
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .environment(\.defaultMinListRowHeight, 34)
    }

    private func laterTitle(_ r: LinkRef) -> String {
        if r.kind == .page {
            return pages.find(r.target)?.title ?? pageName(r.target)
        }
        return r.target
    }

    private func status(_ r: LinkRef) -> String? {
        if shelf.isCurrent(r) { return "receiving" }
        if shelf.isQueued(r) { return "up next" }
        if shelf.failure(r) != nil { return "didn't arrive" }
        return nil
    }
}

struct RecentChips: View {
    let recents: [String]
    let pick: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Image(systemName: "clock")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.faint)
                ForEach(recents, id: \.self) { q in
                    Button {
                        pick(q)
                    } label: {
                        Text(q)
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.text)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 4)
                            .background(Theme.bgAlt, in: Capsule())
                            .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 2)
        }
    }
}

/// "Receiving Bacteria · 5 of 9 spores": what's on the radio, at the top of the library.
struct ReceivingRow: View {
    let transfer: Shelf.Transfer

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "dot.radiowaves.left.and.right")
                .foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 4) {
                Text("Receiving " + (transfer.ref.kind == .page ? "a community page" : transfer.ref.target))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Text(TransferText.headline(transfer.progress) + " · " + TransferText.timing(transfer.progress))
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
                if transfer.progress.total > 0 {
                    ProgressView(value: transfer.progress.fraction)
                        .tint(Theme.accent)
                }
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.faint)
        }
        .padding(12)
        .background(Theme.receiving, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.receivingEdge, lineWidth: 1))
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }
}

/// Along the bottom, like the PC's status bar: what's saved, when the vault was last heard.
struct StatusStrip: View {
    @EnvironmentObject var library: Library
    @EnvironmentObject var pages: PageStore
    @EnvironmentObject var client: MossClient

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            HStack(spacing: 6) {
                Text("\(library.articles.count + pages.saved.count) saved · \(byteText(library.totalBytes + pages.totalBytes))")
                Spacer(minLength: 8)
                Circle()
                    .fill(client.lastHeardVault == nil ? Theme.faint : Theme.green)
                    .frame(width: 7, height: 7)
                Text(heard)
                    .lineLimit(1)
                Image(systemName: "lock.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.green)
                    .accessibilityLabel("encrypted")
            }
            .font(.system(size: 12))
            .foregroundStyle(Theme.muted)
            .padding(.horizontal, 14)
            .frame(height: 28)
            .background(Theme.bg2)
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(Theme.border)
                    .frame(height: 1)
            }
        }
    }

    private var heard: String {
        if let d = client.lastHeardVault { return "Seed Vault heard \(ago(d))" }
        return client.vault == nil ? "No Seed Vault yet" : "Seed Vault not heard yet"
    }
}

// ------------------------------------------------------------ search

/// One search over the radio, and its results (kept while you read one).
@MainActor
final class RadioSearch: ObservableObject {
    @Published private(set) var query = ""
    @Published private(set) var answer: Moss.SearchAnswer? = nil
    @Published private(set) var busy = false
    @Published private(set) var progress = TransferProgress()
    @Published private(set) var failure: String? = nil
    @Published private(set) var seconds: Double = 0
    private var task: Task<Void, Never>?

    func run(_ q: String, shelf: Shelf) {
        cancel()
        query = q
        answer = nil
        failure = nil
        busy = true
        progress = TransferProgress()
        task = Task { @MainActor [weak self] in
            let started = uptime()
            do {
                let a = try await shelf.search(q, offset: 0) { p in
                    self?.progress = p
                }
                self?.answer = a
                self?.seconds = uptime() - started
            } catch is CancellationError {
            } catch {
                self?.failure = "\(error)"
            }
            self?.busy = false
        }
    }

    func more(shelf: Shelf) {
        guard let a = answer, !busy else { return }
        let q = query
        busy = true
        failure = nil
        progress = TransferProgress()
        task = Task { @MainActor [weak self] in
            do {
                let next = try await shelf.search(q, offset: a.community.count) { p in
                    self?.progress = p
                }
                self?.answer?.community.append(contentsOf: next.community)
                self?.answer?.more = next.more
            } catch is CancellationError {
            } catch {
                self?.failure = "\(error)"
            }
            self?.busy = false
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        busy = false
    }

    func reset() {
        cancel()
        query = ""
        answer = nil
        failure = nil
    }
}

struct ResultCard: View {
    let icon: String
    let title: String
    var byline: String? = nil
    var blurb: AttributedString? = nil
    var badge: (text: String, color: Color)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.faint)
                    .frame(width: 16)
                Text(title)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Theme.text)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 6)
                if let b = badge {
                    Badge(text: b.text, color: b.color)
                }
            }
            if let by = byline {
                Text(by)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.muted)
                    .padding(.leading, 25)
            }
            if let b = blurb, !b.characters.isEmpty {
                Text(b)
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                    .padding(.leading, 10)
                    .overlay(alignment: .leading) {
                        Rectangle()
                            .fill(Theme.border)
                            .frame(width: 2)
                    }
                    .padding(.leading, 25)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
        .contentShape(Rectangle())
    }
}

struct SearchPanel: View {
    let query: String
    @ObservedObject var search: RadioSearch
    let open: (ReadRoute) -> Void
    let ask: () -> Void
    let pick: (String) -> Void

    @EnvironmentObject var shelf: Shelf
    @EnvironmentObject var link: RadioLink

    private var q: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                if q.isEmpty {
                    recentsPart
                } else {
                    localPart
                    radioPart
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 30)
        }
        .scrollDismissesKeyboard(.immediately)
        .background(Theme.bg)
    }

    @ViewBuilder
    private var recentsPart: some View {
        if shelf.recents.isEmpty {
            Text("Search Wikipedia and community pages on the Seed Vault. Articles already on this phone show up as you type, with no radio. Paste a moss: address to open a community page.")
                .font(.system(size: 14))
                .foregroundStyle(Theme.faint)
                .padding(.top, 18)
        } else {
            GroupTitle(text: "Recent searches", icon: "clock")
            ForEach(shelf.recents, id: \.self) { r in
                Button {
                    pick(r)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(Theme.faint)
                        Text(r)
                            .foregroundStyle(Theme.text)
                        Spacer()
                        Image(systemName: "arrow.up.left")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.faint)
                    }
                    .font(.system(size: 16))
                    .padding(.vertical, 9)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Button("Clear recent searches") {
                shelf.clearRecents()
            }
            .font(.system(size: 14))
            .foregroundStyle(Theme.accent)
            .padding(.top, 6)
        }
    }

    @ViewBuilder
    private var localPart: some View {
        let hits = shelf.localSearch(q)
        GroupTitle(text: "On this phone", icon: "iphone", trailing: "no radio needed")
        if hits.isEmpty {
            Text(q.count < 2 ? "Keep typing…" : "Nothing saved matches.")
                .font(.system(size: 14))
                .foregroundStyle(Theme.faint)
                .padding(.vertical, 4)
        }
        ForEach(hits) { h in
            Button {
                open(h.ref.route)
            } label: {
                ResultCard(icon: h.ref.kind == .page ? "person" : "doc.text", title: h.title,
                           blurb: h.snippet, badge: (text: "saved", color: Theme.accent))
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private var radioPart: some View {
        if CommunityPage.isAddress(q) {
            WideButton(title: "Open this community page", detail: q, icon: "person.crop.square", primary: true) {
                open(.page(q))
            }
            .padding(.top, 16)
        } else if search.query == q, let a = search.answer {
            results(a)
        } else if search.query == q && search.busy {
            GroupTitle(text: "From the Seed Vault", icon: "dot.radiowaves.left.and.right")
            ReceivingCard(progress: search.progress, title: "Asking the Seed Vault",
                          waitingFor: shelf.searchWaiting ? shelf.current?.ref.label : nil,
                          compact: true, onCancel: { search.cancel() })
        } else {
            if search.query == q, let f = search.failure {
                Notice(icon: "exclamationmark.triangle", color: Theme.orange, text: f)
                    .padding(.top, 16)
            }
            WideButton(title: "Ask the Seed Vault",
                       detail: link.isReady ? "for “\(q)”, over radio, encrypted" : "Connect your radio first (Radio tab)",
                       icon: "dot.radiowaves.left.and.right", primary: true, action: ask)
                .disabled(!link.isReady)
                .opacity(link.isReady ? 1 : 0.5)
                .padding(.top, 16)
        }
    }

    @ViewBuilder
    private func results(_ a: Moss.SearchAnswer) -> some View {
        GroupTitle(text: "From the Seed Vault", icon: "dot.radiowaves.left.and.right",
                   trailing: "\(Int(search.seconds.rounded())) s over radio")
        if a.wiki.isEmpty && a.community.isEmpty {
            Text("Nothing found on the Seed Vault.")
                .font(.system(size: 14))
                .foregroundStyle(Theme.faint)
        }
        ForEach(a.wiki) { r in
            let ref = LinkRef(kind: .article, target: r.title)
            Button {
                open(.article(r.title))
            } label: {
                ResultCard(icon: "doc.text", title: r.title, blurb: AttributedString(r.blurb), badge: badge(ref))
            }
            .buttonStyle(.plain)
            .contextMenu {
                if !shelf.isSaved(ref) {
                    Button {
                        shelf.getAll([ref])
                    } label: {
                        Label("Get it in the background", systemImage: "arrow.down.circle")
                    }
                    Button {
                        shelf.toggleLater(ref)
                    } label: {
                        Label(shelf.isLater(ref) ? "Remove from Read later" : "Read later", systemImage: "text.badge.plus")
                    }
                }
            }
        }
        if !a.community.isEmpty {
            GroupTitle(text: "Community", icon: "person")
            ForEach(a.community) { c in
                Button {
                    open(.page(c.address))
                } label: {
                    ResultCard(icon: "person", title: c.title,
                               byline: "by \(c.author.isEmpty ? "anonymous" : c.author) · \(c.fingerprint)",
                               blurb: AttributedString(c.about),
                               badge: badge(LinkRef(kind: .page, target: c.address)))
                }
                .buttonStyle(.plain)
            }
        }
        if search.busy {
            ReceivingCard(progress: search.progress, title: "Asking for more", compact: true,
                          onCancel: { search.cancel() })
                .padding(.top, 8)
        } else if a.more {
            Button {
                search.more(shelf: shelf)
            } label: {
                Label("More from the Seed Vault", systemImage: "dot.radiowaves.left.and.right")
                    .font(.system(size: 15))
                    .foregroundStyle(Theme.text)
                    .frame(maxWidth: .infinity)
                    .frame(height: 40)
                    .background(Theme.field, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .padding(.top, 8)
        }
        if let f = search.failure {
            Notice(icon: "exclamationmark.triangle", color: Theme.orange, text: f)
                .padding(.top, 8)
        }
    }

    private func badge(_ r: LinkRef) -> (text: String, color: Color)? {
        if shelf.isSaved(r) { return ("saved", Theme.accent) }
        if shelf.isCurrent(r) { return ("receiving", Theme.accent) }
        if shelf.isQueued(r) { return ("up next", Theme.muted) }
        if shelf.isLater(r) { return ("read later", Theme.orange) }
        return nil
    }
}

/// A short message with an icon: a problem, or what's happening.
struct Notice: View {
    let icon: String
    var color: Color = Theme.muted
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(color)
            Text(text)
                .font(.system(size: 14.5))
                .foregroundStyle(Theme.text)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .card()
    }
}

// ------------------------------------------------------------ a transfer in progress

enum TransferText {
    static func headline(_ p: TransferProgress) -> String {
        switch p.stage {
        case "requesting":
            if p.attempt > 1 { return "Asking again (try \(p.attempt))…" }
            return p.message.isEmpty ? "Asking the Seed Vault…" : p.message.capitalizedFirst + "…"
        case "queued":
            return "In line at the Seed Vault (position \(max(p.queuePosition, 1)))"
        case "fetching":
            return "The Seed Vault is finding it…"
        case "verifying":
            return "Checking it arrived whole…"
        default:
            return p.total > 0 ? "\(p.have.count) of \(p.total) spores received" : "Spores on their way…"
        }
    }

    static func timing(_ p: TransferProgress) -> String {
        var s = "\(Int(p.elapsed)) s so far"
        if let e = p.eta, e >= 1 {
            s += " · about \(Int(e.rounded())) s left"
        }
        return s
    }

    /// "Spore 4 got lost on the way; asked for it again."
    static func lost(_ p: TransferProgress) -> String? {
        guard p.total > 0, let top = p.have.max() else { return nil }
        let gaps = (0..<top).filter { !p.have.contains($0) }
        if gaps.isEmpty { return nil }
        let asked = p.stage == "repairing"
        if gaps.count == 1 {
            return "Spore \(gaps[0] + 1) got lost on the way; " + (asked ? "asked for it again." : "it'll be asked for again.")
        }
        return "\(gaps.count) spores got lost on the way; " + (asked ? "asked for them again." : "they'll be asked for again.")
    }

    /// Which of Asked, Found, Arriving, Checked is happening now.
    static func step(_ p: TransferProgress) -> Int {
        switch p.stage {
        case "requesting": return 0
        case "queued", "fetching": return 1
        case "verifying": return 3
        default: return 2
        }
    }
}

extension String {
    var capitalizedFirst: String {
        guard let f = first else { return self }
        return f.uppercased() + dropFirst()
    }
}

/// The PC reader's "Receiving over radio" card: where it's at, the steps, and a spore strip.
struct ReceivingCard: View {
    let progress: TransferProgress
    var title = "Receiving over radio"
    var waitingFor: String? = nil
    var compact = false
    var onCancel: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: 15, weight: .semibold))
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 8)
                if let cancel = onCancel {
                    Button("Cancel", action: cancel)
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.muted)
                        .buttonStyle(.plain)
                }
            }
            .foregroundStyle(Theme.accent)
            if let w = waitingFor {
                Text("Waiting for \(w) to finish first")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(Theme.text)
                    .padding(.top, 6)
            } else {
                Text(TransferText.headline(progress))
                    .font(.system(size: compact ? 17 : 20, weight: .medium))
                    .foregroundStyle(Theme.text)
                    .padding(.top, 6)
                Text(TransferText.timing(progress))
                    .font(.system(size: 14))
                    .monospacedDigit()
                    .foregroundStyle(Theme.muted)
                    .padding(.top, 1)
                if !compact {
                    StepDots(current: TransferText.step(progress))
                        .padding(.top, 12)
                    if progress.total > 0 {
                        SporeStrip(progress: progress)
                            .padding(.top, 12)
                    }
                }
                if let lost = TransferText.lost(progress) {
                    HStack(spacing: 7) {
                        Circle()
                            .fill(Theme.orange)
                            .frame(width: 7, height: 7)
                        Text(lost)
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.muted)
                    .padding(.top, 10)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.receiving, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.receivingEdge, lineWidth: 1))
    }
}

struct StepDots: View {
    let current: Int
    private let names = ["Asked", "Found", "Arriving", "Checked"]

    var body: some View {
        HStack(spacing: 14) {
            ForEach(0..<names.count, id: \.self) { i in
                HStack(spacing: 6) {
                    Circle()
                        .fill(i < current ? Theme.accent : (i == current ? Theme.orange : Color.clear))
                        .overlay(Circle().stroke(i < current ? Theme.accent : (i == current ? Theme.orange : Theme.border2), lineWidth: 1.5))
                        .frame(width: 8, height: 8)
                    Text(names[i])
                        .font(.system(size: 13, weight: i == current ? .semibold : .regular))
                        .foregroundStyle(i == current ? Theme.text : (i < current ? Theme.muted : Theme.faint))
                }
            }
        }
    }
}

struct SporeStrip: View {
    let progress: TransferProgress

    var body: some View {
        if progress.total > 160 {
            ProgressView(value: progress.fraction)
                .tint(Theme.accent)
        } else {
            let top = progress.have.max() ?? -1
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 15, maximum: 15), spacing: 5)], alignment: .leading, spacing: 5) {
                ForEach(0..<progress.total, id: \.self) { i in
                    let got = progress.have.contains(i)
                    let lost = !got && i < top
                    RoundedRectangle(cornerRadius: 3.5)
                        .fill(got ? Theme.accent : (lost ? Theme.orange.opacity(0.35) : Color.clear))
                        .overlay(RoundedRectangle(cornerRadius: 3.5)
                            .stroke(got ? Theme.accent : (lost ? Theme.orange : Theme.border2), lineWidth: 1.5))
                        .frame(width: 15, height: 15)
                }
            }
            .accessibilityElement()
            .accessibilityLabel("\(progress.have.count) of \(progress.total) spores")
        }
    }
}
