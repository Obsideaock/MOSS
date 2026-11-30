import Combine
import CryptoKit
import Foundation

// Community pages (moss/pages.py in the Python project): pages people write
// and sign with their own key, kept on the Seed Vault.
//
//   MAGIC "MOSSPG1\n" | record length (4) | record | signature (64) | body
//
//   record     canonical JSON (sorted keys, no spaces), signed as is
//   signature  Ed25519 over "MOSS page v1\0" + record
//   body       zlib-compressed Markdown (empty for a deletion)
//
// A page is only shown if the signature checks, the key owns the address,
// the record is exactly canonical, and the body matches its signed size and
// hash. An older version than one already seen is refused, so nobody can
// replay an old copy to undo an author's fix.

struct PageError: Error, CustomStringConvertible {
    var description: String
    init(_ d: String) { description = d }
}

struct CommunityPage {
    let address: String
    let key: Data
    let author: String
    let title: String
    let about: String
    let version: Int
    let time: Int
    let visibility: String
    let deleted: Bool
    let file: Data              // the exact bytes, as sent and stored
    let text: String

    var fingerprint: String { CommunityPage.authorFingerprint(key) }
    var signed: Date { Date(timeIntervalSince1970: TimeInterval(time)) }
    var digest: String { Data(SHA256.hash(data: file)).hex }

    static let magic = Data("MOSSPG1\n".utf8)
    static let context = Data("MOSS page v1\u{0}".utf8)
    static let maxRecord = 2048
    static let maxText = 2_000_000
    static let recordKeys: Set<String> = ["moss", "address", "key", "author", "title", "about", "version",
                                          "time", "visibility", "deleted", "lock", "format", "size", "hash"]
    static let limits: [String: Int] = ["author": 40, "title": 120, "about": 200]

    private static let addressRule = try? NSRegularExpression(pattern: #"^moss:([a-z2-7]{26})/(~?[a-z0-9-]{1,48})$"#)
    private static let nameRule = try? NSRegularExpression(pattern: #"^[a-z0-9][a-z0-9-]{0,47}$"#)
    private static let randomRule = try? NSRegularExpression(pattern: #"^~[a-z2-7]{16}$"#)
    private static let hexRule = try? NSRegularExpression(pattern: #"^[0-9a-f]{64}$"#)

    static func matches(_ re: NSRegularExpression?, _ s: String) -> Bool {
        guard let re = re else { return false }
        return re.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil
    }

    /// (author id, name) of a moss: address, or nil if it isn't one.
    static func parseAddress(_ address: String) -> (author: String, name: String)? {
        let a = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let re = addressRule,
              let m = re.firstMatch(in: a, range: NSRange(location: 0, length: (a as NSString).length)) else { return nil }
        let ns = a as NSString
        return (ns.substring(with: m.range(at: 1)), ns.substring(with: m.range(at: 2)))
    }

    static func isAddress(_ s: String) -> Bool { parseAddress(s) != nil }

    static func keyHash(_ pub: Data) -> Data {
        var d = Data("MOSS author".utf8)
        d.append(pub)
        return Data(SHA256.hash(data: d))
    }

    /// 26 characters: the part of an address that names its author.
    static func authorID(_ pub: Data) -> String {
        return base32(keyHash(pub).slice(0, 16))
    }

    static func authorFingerprint(_ pub: Data) -> String {
        let h = keyHash(pub).slice(0, 8).hex.uppercased()
        var groups: [String] = []
        var i = h.startIndex
        while i < h.endIndex {
            let j = h.index(i, offsetBy: 4)
            groups.append(String(h[i..<j]))
            i = j
        }
        return groups.joined(separator: "-")
    }

    /// RFC 4648 base32, lowercase, no padding (Python: b32encode().lower().rstrip("=")).
    static func base32(_ data: Data) -> String {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz234567")
        var out = ""
        var buffer: UInt32 = 0
        var bits = 0
        for b in data {
            buffer = (buffer << 8) | UInt32(b)
            bits += 8
            while bits >= 5 {
                out.append(alphabet[Int((buffer >> UInt32(bits - 5)) & 31)])
                bits -= 5
            }
        }
        if bits > 0 {
            out.append(alphabet[Int((buffer << UInt32(5 - bits)) & 31)])
        }
        return out
    }

    // ------------------------------------------------------------ canonical JSON

    /// json.dumps(record, sort_keys=True, separators=(",", ":"), ensure_ascii=False)
    static func canonical(_ record: [String: Any]) -> Data? {
        var out = "{"
        for (n, key) in record.keys.sorted(by: { Array($0.unicodeScalars.map { $0.value }).lexicographicallyPrecedes(Array($1.unicodeScalars.map { $0.value })) }).enumerated() {
            if n > 0 { out += "," }
            out += quote(key) + ":"
            guard let value = record[key] else { return nil }
            if value is NSNull {
                out += "null"
            } else if let s = value as? String {
                out += quote(s)
            } else if let num = value as? NSNumber {
                if isBool(num) {
                    out += num.boolValue ? "true" : "false"
                } else if CFNumberIsFloatType(num as CFNumber) {
                    return nil
                } else {
                    out += String(num.int64Value)
                }
            } else {
                return nil
            }
        }
        out += "}"
        return Data(out.utf8)
    }

    static func quote(_ s: String) -> String {
        var o = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": o += "\\\""
            case "\\": o += "\\\\"
            case "\n": o += "\\n"
            case "\r": o += "\\r"
            case "\t": o += "\\t"
            case "\u{08}": o += "\\b"
            case "\u{0C}": o += "\\f"
            default:
                if u.value < 0x20 {
                    o += String(format: "\\u%04x", u.value)
                } else {
                    o.unicodeScalars.append(u)
                }
            }
        }
        return o + "\""
    }

    static func isBool(_ n: NSNumber) -> Bool {
        return CFGetTypeID(n as CFTypeRef) == CFBooleanGetTypeID()
    }

    // ------------------------------------------------------------ loading

    /// Parse and fully verify a page file.
    static func load(_ data: Data) throws -> CommunityPage {
        guard data.count >= magic.count + 4, data.slice(0, magic.count) == magic else {
            throw PageError("not a MOSS page file")
        }
        var pos = magic.count
        let n = Int(data.u32(pos))
        pos += 4
        guard n <= maxRecord else { throw PageError("page record too long") }
        guard data.count >= pos + n + 64 else { throw PageError("page file cut short") }
        let recordBytes = data.slice(pos, pos + n)
        let signature = data.slice(pos + n, pos + n + 64)
        let body = data.slice(pos + n + 64)

        guard let obj = try? JSONSerialization.jsonObject(with: recordBytes),
              let rec = obj as? [String: Any] else {
            throw PageError("page record isn't valid")
        }
        guard Set(rec.keys) == recordKeys else { throw PageError("record fields wrong") }

        func text(_ k: String) throws -> String {
            guard let s = rec[k] as? String else { throw PageError("record field \(k) must be text") }
            return s
        }
        func whole(_ k: String) throws -> Int {
            guard let num = rec[k] as? NSNumber, !isBool(num), !CFNumberIsFloatType(num as CFNumber),
                  num.int64Value >= 0 else {
                throw PageError("record field \(k) must be a whole number")
            }
            return Int(num.int64Value)
        }

        guard let format = rec["moss"] as? NSNumber, !isBool(format), format.intValue == 1 else {
            throw PageError("this page's format isn't supported by this version of the app")
        }
        let address = try text("address"), keyHex = try text("key"), author = try text("author")
        let title = try text("title"), about = try text("about"), visibility = try text("visibility")
        let hashHex = try text("hash")
        for (k, limit) in limits {
            let v = try text(k)
            if v.unicodeScalars.count > limit || v.contains("\n") {
                throw PageError("record field \(k) is too long or has a line break")
            }
        }
        let version = try whole("version"), time = try whole("time"), size = try whole("size")
        guard version >= 1 && version < (1 << 31) else { throw PageError("version out of range") }
        guard let deletedNum = rec["deleted"] as? NSNumber, isBool(deletedNum) else {
            throw PageError("record field deleted must be true or false")
        }
        let deleted = deletedNum.boolValue
        guard rec["lock"] is NSNull else { throw PageError("locked pages arrive in a later version of MOSS") }
        guard (rec["format"] as? String) == "zlib-markdown" else { throw PageError("unknown page body format") }
        guard visibility == "public" || visibility == "unlisted" else { throw PageError("unknown visibility") }
        guard matches(hexRule, keyHex), matches(hexRule, hashHex) else { throw PageError("key and hash must be 64 hex digits") }
        guard let parts = parseAddress(address) else { throw PageError("not a MOSS page address") }
        if parts.name.hasPrefix("~") {
            guard matches(randomRule, parts.name), visibility == "unlisted" else { throw PageError("bad page name") }
        } else {
            guard matches(nameRule, parts.name) else { throw PageError("bad page name") }
        }
        let key = Data(hex: keyHex)
        guard parts.author == authorID(key) else {
            throw PageError("the signing key doesn't own this address (someone else's page, re-signed?)")
        }
        if deleted && size != 0 { throw PageError("a deletion carries no body") }
        guard canonical(rec) == recordBytes else { throw PageError("page record isn't in canonical form") }

        guard let pub = try? Curve25519.Signing.PublicKey(rawRepresentation: key) else {
            throw PageError("bad signing key")
        }
        var signed = context
        signed.append(recordBytes)
        guard pub.isValidSignature(signature, for: signed) else {
            throw PageError("signature doesn't match: this page was altered or forged")
        }
        guard body.count == size, Data(SHA256.hash(data: body)).hex == hashHex else {
            throw PageError("page body doesn't match its signed record: altered after signing")
        }
        var markdown = ""
        if !deleted {
            guard let raw = Moss.inflate(body), raw.count <= maxText else {
                throw PageError("page body isn't valid compressed text")
            }
            guard let s = String(data: raw, encoding: .utf8) else { throw PageError("page text isn't valid UTF-8") }
            markdown = s
        }
        return CommunityPage(address: address, key: key, author: author, title: title, about: about,
                             version: version, time: time, visibility: visibility, deleted: deleted,
                             file: data, text: markdown)
    }
}

/// A community page kept on the phone.
struct SavedPage: Codable, Identifiable, Hashable {
    var address: String
    var title: String
    var author: String
    var fingerprint: String
    var version: Int
    var signed: Date
    var savedAt: Date
    var spores: Int
    var seconds: Double
    var file: String
    var bytes: Int

    var id: String { address }
}

@MainActor
final class PageStore: ObservableObject {
    @Published private(set) var saved: [SavedPage] = []

    static let index = "pages.json"
    static let folder = "pages"
    static let seenFile = "seen-pages.json"

    struct Seen: Codable {
        var v: Int
        var h: String
    }
    private var seen: [String: Seen]
    private var plainCache: [String: String] = [:]

    init() {
        saved = Files.load([SavedPage].self, from: PageStore.index) ?? []
        seen = Files.load([String: Seen].self, from: PageStore.seenFile) ?? [:]
        try? FileManager.default.createDirectory(at: Files.url(PageStore.folder), withIntermediateDirectories: true)
    }

    func find(_ address: String) -> SavedPage? {
        let a = address.trimmingCharacters(in: .whitespacesAndNewlines)
        return saved.first { $0.address == a }
    }

    /// The saved copy, checked again (it's cheap, and files can be damaged).
    func open(_ s: SavedPage) -> CommunityPage? {
        guard let data = try? Data(contentsOf: Files.url(PageStore.folder).appendingPathComponent(s.file)) else { return nil }
        return try? CommunityPage.load(data)
    }

    func plain(of s: SavedPage) -> String {
        if let p = plainCache[s.address] { return p }
        let p = open(s).map { ArticleText.plainText($0.text) } ?? ""
        plainCache[s.address] = p
        return p
    }

    var totalBytes: Int { saved.reduce(0) { $0 + $1.bytes } }

    /// Check a page that just came over the radio, and keep it.
    @discardableResult
    func accept(_ data: Data, asked: String, spores: Int, seconds: Double) throws -> SavedPage {
        let page = try CommunityPage.load(data)
        guard page.address == asked.trimmingCharacters(in: .whitespacesAndNewlines) else {
            throw PageError("the Seed Vault sent a different page than the one asked for")
        }
        if let s = seen[page.address] {
            if page.version < s.v {
                throw PageError("the Seed Vault sent v\(page.version) of a page you've already seen at v\(s.v): refused (an old copy, replayed?)")
            }
            if page.version == s.v && page.digest != s.h {
                throw PageError("two different pages both signed as v\(page.version): refused")
            }
        }
        seen[page.address] = Seen(v: page.version, h: page.digest)
        Files.save(seen, to: PageStore.seenFile)

        let name = String(Data(SHA256.hash(data: Data(page.address.utf8))).hex.prefix(20)) + ".mosspage"
        try data.write(to: Files.url(PageStore.folder).appendingPathComponent(name), options: .atomic)
        let s = SavedPage(address: page.address, title: page.deleted ? "(deleted page)" : page.title,
                          author: page.author, fingerprint: page.fingerprint, version: page.version,
                          signed: page.signed, savedAt: Date(), spores: spores, seconds: seconds,
                          file: name, bytes: data.count)
        saved.removeAll { $0.address == page.address }
        saved.insert(s, at: 0)
        plainCache[page.address] = nil
        Files.save(saved, to: PageStore.index)
        return s
    }

    func delete(_ s: SavedPage) {
        try? FileManager.default.removeItem(at: Files.url(PageStore.folder).appendingPathComponent(s.file))
        saved.removeAll { $0.address == s.address }
        plainCache[s.address] = nil
        Files.save(saved, to: PageStore.index)
    }
}
