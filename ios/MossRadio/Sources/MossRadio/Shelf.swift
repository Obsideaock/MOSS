import Combine
import Foundation
import SwiftUI

/// How articles are shown: text size and typeface.
struct ReadingStyle: Equatable, Codable {
    var scale: Double = 1.0
    var serif = false
}

enum LinkState {
    case saved      // on the phone: opens straight away
    case later      // on the Read later list
    case missing    // not on the phone yet
}

/// Everything about reading that isn't one article: what's being fetched,
/// what's waiting, the Read later list, recent searches, and searching what's
/// already on the phone. One thing goes over the radio at a time; the rest
/// waits its turn here.
@MainActor
final class Shelf: ObservableObject {
    struct Transfer {
        var ref: LinkRef
        var progress = TransferProgress()
        var refresh = false
    }

    @Published private(set) var later: [LinkRef] = []
    @Published private(set) var recents: [String] = []
    @Published private(set) var queue: [LinkRef] = []
    @Published private(set) var current: Transfer? = nil
    @Published private(set) var failures: [String: String] = [:]       // LinkRef.id → what went wrong
    @Published private(set) var searchWaiting = false                   // a search is waiting for a transfer
    @Published var style: ReadingStyle {
        didSet { Files.save(style, to: Shelf.styleFile) }
    }
    @Published var propertiesOpen: Bool {
        didSet { UserDefaults.standard.set(propertiesOpen, forKey: "propertiesOpen") }
    }

    static let laterFile = "read-later.json"
    static let recentsFile = "recent-searches.json"
    static let styleFile = "reading-style.json"

    let client: MossClient
    let library: Library
    let pages: PageStore
    let link: RadioLink
    private var runner: Task<Void, Never>?
    private var work: Task<Void, Never>?
    private var refreshing: Set<String> = []
    private var searching = false
    private var bag: Set<AnyCancellable> = []

    init(client: MossClient, library: Library, pages: PageStore, link: RadioLink) {
        self.client = client
        self.library = library
        self.pages = pages
        self.link = link
        later = Files.load([LinkRef].self, from: Shelf.laterFile) ?? []
        recents = Files.load([String].self, from: Shelf.recentsFile) ?? []
        style = Files.load(ReadingStyle.self, from: Shelf.styleFile) ?? ReadingStyle()
        propertiesOpen = UserDefaults.standard.object(forKey: "propertiesOpen") as? Bool ?? false
        // Anything waiting for the radio starts once it's connected.
        link.$phase
            .receive(on: RunLoop.main)
            .sink { [weak self] phase in
                guard phase == .ready else { return }
                Task { @MainActor in self?.pump() }
            }
            .store(in: &bag)
    }

    // ------------------------------------------------------------ what's what

    func isSaved(_ r: LinkRef) -> Bool {
        switch r.kind {
        case .article: return library.find(r.target) != nil
        case .page: return pages.find(r.target) != nil
        }
    }

    func isLater(_ r: LinkRef) -> Bool { later.contains { $0.id == r.id } }
    func isQueued(_ r: LinkRef) -> Bool { queue.contains { $0.id == r.id } }
    func isCurrent(_ r: LinkRef) -> Bool { current?.ref.id == r.id }
    func failure(_ r: LinkRef) -> String? { failures[r.id] }

    func linkState(_ r: LinkRef) -> LinkState {
        if isSaved(r) { return .saved }
        if isLater(r) { return .later }
        return .missing
    }

    /// Where an article stands in line: 0 = next.
    func place(_ r: LinkRef) -> Int? { queue.firstIndex { $0.id == r.id } }

    // ------------------------------------------------------------ fetching

    /// Fetch it next (after whatever is on the radio now).
    func getNow(_ r: LinkRef, refresh: Bool = false) {
        if !refresh && isSaved(r) { return }
        if isCurrent(r) { return }
        failures[r.id] = nil
        queue.removeAll { $0.id == r.id }
        queue.insert(r, at: 0)
        if refresh { refreshing.insert(r.id) }
        pump()
    }

    /// Fetch these, one after another, after anything already waiting.
    func getAll(_ refs: [LinkRef]) {
        for r in refs where !isSaved(r) && !isCurrent(r) && !isQueued(r) {
            failures[r.id] = nil
            queue.append(r)
        }
        pump()
    }

    func cancel(_ r: LinkRef) {
        if isCurrent(r) {
            work?.cancel()
        } else {
            queue.removeAll { $0.id == r.id }
            refreshing.remove(r.id)
        }
    }

    func cancelQueue() {
        queue.removeAll()
        refreshing.removeAll()
    }

    func forgetFailure(_ r: LinkRef) {
        failures[r.id] = nil
    }

    private func pump() {
        guard runner == nil else { return }
        runner = Task { @MainActor [weak self] in
            while let self = self, !self.searching, self.link.isReady, !self.queue.isEmpty {
                let next = self.queue.removeFirst()
                await self.fetch(next)
            }
            self?.runner = nil
        }
    }

    private func fetch(_ r: LinkRef) async {
        let refresh = refreshing.remove(r.id) != nil
        if !refresh && isSaved(r) { return }
        current = Transfer(ref: r, refresh: refresh)
        let t = Task { @MainActor [weak self] in
            guard let self = self else { return }
            do {
                switch r.kind {
                case .article:
                    let got = try await self.client.article(r.target) { [weak self] p in
                        self?.current?.progress = p
                    }
                    self.library.save(title: got.title, text: got.text, asked: r.target,
                                      spores: got.spores, seconds: got.seconds)
                    self.dropLater(r)
                    self.dropLater(LinkRef(kind: .article, target: got.title))
                case .page:
                    let got = try await self.client.page(r.target) { [weak self] p in
                        self?.current?.progress = p
                    }
                    try self.pages.accept(got.content, asked: r.target, spores: got.spores, seconds: got.elapsed)
                    self.dropLater(r)
                }
                self.failures[r.id] = nil
            } catch {
                if error is CancellationError || Task.isCancelled {
                    self.failures[r.id] = nil
                } else {
                    self.failures[r.id] = "\(error)"
                }
            }
        }
        work = t
        await t.value
        work = nil
        current = nil
    }

    /// A search over the radio. If an article is on the radio, it waits for it.
    func search(_ query: String, offset: Int,
                report: @escaping @MainActor (TransferProgress) -> Void) async throws -> Moss.SearchAnswer {
        searching = true
        defer {
            searching = false
            searchWaiting = false
            pump()
        }
        while current != nil {
            searchWaiting = true
            try Task.checkCancellation()
            await snooze(0.3)
        }
        searchWaiting = false
        try Task.checkCancellation()
        return try await client.search(query, offset: offset, report: report)
    }

    // ------------------------------------------------------------ read later

    func toggleLater(_ r: LinkRef) {
        if isLater(r) {
            dropLater(r)
        } else {
            later.append(r)
            Files.save(later, to: Shelf.laterFile)
        }
    }

    func dropLater(_ r: LinkRef) {
        let before = later.count
        later.removeAll { $0.id == r.id }
        if later.count != before { Files.save(later, to: Shelf.laterFile) }
    }

    /// What's on the Read later list and not on the phone yet.
    var laterMissing: [LinkRef] { later.filter { !isSaved($0) } }

    // ------------------------------------------------------------ recent searches

    func remember(_ query: String) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        recents.removeAll { $0.lowercased() == q.lowercased() }
        recents.insert(q, at: 0)
        if recents.count > 8 { recents.removeLast(recents.count - 8) }
        Files.save(recents, to: Shelf.recentsFile)
    }

    func clearRecents() {
        recents = []
        Files.save(recents, to: Shelf.recentsFile)
    }

    // ------------------------------------------------------------ searching the phone

    struct LocalHit: Identifiable {
        let ref: LinkRef
        let title: String
        let snippet: AttributedString
        let score: Int
        var id: String { ref.id }
    }

    /// Saved articles and pages matching `query`, best first. No radio.
    func localSearch(_ query: String) -> [LocalHit] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 2 else { return [] }
        var hits: [LocalHit] = []
        func consider(_ ref: LinkRef, _ title: String, _ plain: String) {
            let t = title.range(of: q, options: [.caseInsensitive, .diacriticInsensitive])
            let body = plain.range(of: q, options: [.caseInsensitive, .diacriticInsensitive])
            guard t != nil || body != nil else { return }
            var score = 0
            if let t = t { score += t.lowerBound == title.startIndex ? 100 : 60 }
            if body != nil { score += 10 }
            let snippet = body.map { Shelf.snippet(plain, around: $0) } ?? AttributedString(Shelf.opening(plain))
            hits.append(LocalHit(ref: ref, title: title, snippet: snippet, score: score))
        }
        for a in library.articles {
            consider(LinkRef(kind: .article, target: a.title), a.title, library.plain(of: a))
        }
        for p in pages.saved {
            consider(LinkRef(kind: .page, target: p.address), p.title, pages.plain(of: p))
        }
        return Array(hits.sorted { $0.score > $1.score }.prefix(20))
    }

    /// "…a deep bed of fine **sand**. Within a few weeks…", the match marked.
    static func snippet(_ text: String, around r: Range<String.Index>) -> AttributedString {
        let before = text[..<r.lowerBound].suffix(60)
        let after = text[r.upperBound...].prefix(80)
        let lead = before.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
        let start: String = before.count >= 60 && lead.count > 1 ? "…" + String(lead[1]) : String(before)
        let tail = after.count >= 80 ? String(after.prefix(upTo: after.lastIndex(of: " ") ?? after.endIndex)) + "…" : String(after)
        var a = AttributedString(start.replacingOccurrences(of: "\n", with: " "))
        var hit = AttributedString(String(text[r]))
        hit[SUI.BackgroundColorAttribute.self] = Theme.mark
        a.append(hit)
        a.append(AttributedString(tail.replacingOccurrences(of: "\n", with: " ")))
        return a
    }

    /// The first line or so of an article, for a title-only match.
    static func opening(_ text: String) -> String {
        let lines = text.split(separator: "\n").dropFirst()       // the first line is the title
        let first = lines.first(where: { $0.count > 30 }).map(String.init) ?? ""
        return first.count > 140 ? String(first.prefix(140)) + "…" : first
    }
}
