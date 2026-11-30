import Compression
import Foundation

// Showing an article while its spores are still arriving, like the PC
// reader (Exchange.feed_preview in moss/client.py). The in-order prefix of
// spores is decrypted early with the ChaCha20 keystream and unpacked as far
// as it goes. None of it is checked yet: the page is only kept once every
// spore is in and the whole thing passes ChaCha20-Poly1305 and its SHA-256.
// If that fails, this preview is thrown away with it.
//
// The page is compressed, so it can only be read in order: a lost spore
// holds back everything after it until its repair arrives.

enum ChaCha20 {
    private static func rotl(_ v: UInt32, _ n: UInt32) -> UInt32 {
        return (v << n) | (v >> (32 - n))
    }

    /// One 64-byte keystream block (RFC 8439, section 2.3).
    static func block(key: [UInt32], counter: UInt32, nonce: [UInt32]) -> [UInt8] {
        var s: [UInt32] = [0x6170_7865, 0x3320_646E, 0x7962_2D32, 0x6B20_6574]
        s.append(contentsOf: key)
        s.append(counter)
        s.append(contentsOf: nonce)
        var x = s
        func quarter(_ a: Int, _ b: Int, _ c: Int, _ d: Int) {
            x[a] = x[a] &+ x[b]; x[d] ^= x[a]; x[d] = rotl(x[d], 16)
            x[c] = x[c] &+ x[d]; x[b] ^= x[c]; x[b] = rotl(x[b], 12)
            x[a] = x[a] &+ x[b]; x[d] ^= x[a]; x[d] = rotl(x[d], 8)
            x[c] = x[c] &+ x[d]; x[b] ^= x[c]; x[b] = rotl(x[b], 7)
        }
        for _ in 0..<10 {
            quarter(0, 4, 8, 12); quarter(1, 5, 9, 13); quarter(2, 6, 10, 14); quarter(3, 7, 11, 15)
            quarter(0, 5, 10, 15); quarter(1, 6, 11, 12); quarter(2, 7, 8, 13); quarter(3, 4, 9, 14)
        }
        var out = [UInt8]()
        out.reserveCapacity(64)
        for i in 0..<16 {
            let v = x[i] &+ s[i]
            out.append(UInt8(truncatingIfNeeded: v))
            out.append(UInt8(truncatingIfNeeded: v >> 8))
            out.append(UInt8(truncatingIfNeeded: v >> 16))
            out.append(UInt8(truncatingIfNeeded: v >> 24))
        }
        return out
    }

    private static func words(_ d: Data) -> [UInt32] {
        return (0..<(d.count / 4)).map { d.u32($0 * 4) }
    }

    /// `data` XORed with the keystream, starting `offset` bytes into the stream
    /// at block `firstBlock` (ChaCha20-Poly1305 encrypts from block 1).
    static func xor(_ data: Data, key: Data, nonce: Data, offset: Int, firstBlock: UInt32 = 1) -> Data {
        guard key.count == 32, nonce.count == 12, !data.isEmpty else { return Data() }
        let k = words(key)
        let n = words(nonce)
        var out = [UInt8](repeating: 0, count: data.count)
        var blockIndex = UInt32(offset / 64) &+ firstBlock
        var skip = offset % 64
        var stream = block(key: k, counter: blockIndex, nonce: n)
        var i = 0
        for byte in data {
            if skip == 64 {
                blockIndex = blockIndex &+ 1
                stream = block(key: k, counter: blockIndex, nonce: n)
                skip = 0
            }
            out[i] = byte ^ stream[skip]
            skip += 1
            i += 1
        }
        return Data(out)
    }
}

enum Inflate {
    /// As much of a zlib stream as can be unpacked so far (it may be cut
    /// short). nil if what's there is corrupt.
    static func prefix(_ data: Data) -> Data? {
        guard data.count > 2 else { return Data() }
        let raw = data.slice(2)                              // skip zlib's 2-byte header
        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { stream.deallocate() }
        guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            return nil
        }
        defer { compression_stream_destroy(stream) }
        let size = 64 * 1024
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
        defer { buffer.deallocate() }
        var out = Data()
        var corrupt = false
        raw.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
            guard let base = src.bindMemory(to: UInt8.self).baseAddress else { return }
            stream.pointee.src_ptr = base
            stream.pointee.src_size = raw.count
            while true {
                stream.pointee.dst_ptr = buffer
                stream.pointee.dst_size = size
                let status = compression_stream_process(stream, 0)
                let made = size - stream.pointee.dst_size
                if made > 0 { out.append(buffer, count: made) }
                if status == COMPRESSION_STATUS_ERROR {
                    corrupt = true
                    return
                }
                if status == COMPRESSION_STATUS_END { return }
                if made < size && stream.pointee.src_size == 0 { return }    // used everything we have
                if made == 0 { return }
            }
        }
        return corrupt ? nil : out
    }
}

/// Decodes the in-order prefix of a page's spores into readable text.
final class PreviewDecoder {
    private let key: Data
    private let bodyLength: Int
    private let compressed: Bool
    private(set) var next = 0              // the next spore it needs
    private var plain = Data()             // the decrypted page so far
    private(set) var text = ""
    private(set) var broken = false

    init(key: Data, bodyLength: Int, compressed: Bool) {
        self.key = key
        self.bodyLength = bodyLength
        self.compressed = compressed
    }

    /// Take any spores that continue the prefix.
    func feed(_ chunks: [Int: Data]) {
        guard !broken else { return }
        var grew = false
        while let piece = chunks[next] {
            let offset = next * Moss.chunkBytes
            next += 1
            if offset >= bodyLength { continue }             // padding and the tag
            let room = bodyLength - offset
            let part = piece.count > room ? piece.slice(0, room) : piece
            plain.append(ChaCha20.xor(part, key: key, nonce: Seal.nonceBody, offset: offset))
            grew = true
        }
        if grew { decode() }
    }

    private func decode() {
        // The body: name length (2) | name | the page (zlib).
        guard plain.count >= 2 else { return }
        let start = 2 + Int(plain.u16(0))
        guard plain.count > start else { return }
        let page = plain.slice(start)
        var bytes = page
        if compressed {
            guard let unpacked = Inflate.prefix(page) else {
                broken = true
                return
            }
            bytes = unpacked
        }
        text = PreviewDecoder.utf8Prefix(bytes)
    }

    /// The text of `bytes`, leaving off a character cut in half at the end.
    static func utf8Prefix(_ bytes: Data) -> String {
        var end = bytes.count
        var back = 0
        while end > 0 && back < 4 {
            let b = bytes.at(end - 1)
            if b & 0xC0 == 0x80 {                    // a continuation byte: step back to its lead
                end -= 1
                back += 1
                continue
            }
            if b & 0x80 != 0 {                       // a lead byte: is its character complete?
                let need = b >= 0xF0 ? 4 : (b >= 0xE0 ? 3 : 2)
                if back + 1 < need { end -= 1 } else { end += back }
            } else {
                end += back
            }
            break
        }
        return String(decoding: bytes.slice(0, min(end, bytes.count)), as: UTF8.self)
    }
}
