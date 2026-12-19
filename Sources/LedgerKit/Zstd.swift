import Foundation

/// A Zstandard decoder (RFC 8878), enough to read Codex's `.jsonl.zst` session files: macOS ships no zstd,
/// and Perch shouldn't need Homebrew. Decodes whole frames (several in a row too), skips skippable frames,
/// and refuses dictionaries, which those files never use. Checked byte for byte against the `zstd` tool.
public enum Zstd {
    public struct Failure: Error, CustomStringConvertible {
        public let description: String
        init(_ d: String) { description = d }
    }

    /// The decompressed bytes. `limit` caps the output, so a hostile or broken file can't take all memory.
    public static func decompress(_ data: Data, limit: Int = 512 << 20) throws -> Data {
        let src = [UInt8](data)
        var out: [UInt8] = []
        var pos = 0
        while pos < src.count {
            guard src.count - pos >= 4 else { throw Failure("truncated frame magic") }
            let magic = UInt32(src[pos]) | UInt32(src[pos + 1]) << 8 | UInt32(src[pos + 2]) << 16 | UInt32(src[pos + 3]) << 24
            if magic & 0xFFFF_FFF0 == 0x184D_2A50 {
                guard src.count - pos >= 8 else { throw Failure("truncated skippable frame") }
                let size = Int(src[pos + 4]) | Int(src[pos + 5]) << 8 | Int(src[pos + 6]) << 16 | Int(src[pos + 7]) << 24
                pos += 8 + size
                continue
            }
            guard magic == 0xFD2F_B528 else { throw Failure("not a zstd frame") }
            var frame = FrameDecoder(src: src, pos: pos + 4, limit: limit)
            try frame.decode(into: &out)
            pos = frame.pos
        }
        return Data(out)
    }
}

// MARK: - Bit readers

/// Reads bits forward, least significant first (FSE table descriptions).
private struct ForwardBits {
    let src: [UInt8]
    let start: Int
    let end: Int
    var bit = 0   // bits consumed since `start`

    init(_ src: [UInt8], _ start: Int, _ end: Int) { self.src = src; self.start = start; self.end = end }

    mutating func read(_ n: Int) throws -> Int {
        var v = 0
        for i in 0..<n {
            let b = bit + i
            let byte = start + b >> 3
            guard byte < end else { throw Zstd.Failure("table description runs past its block") }
            v |= Int(src[byte] >> UInt8(b & 7) & 1) << i
        }
        bit += n
        return v
    }

    var bytesUsed: Int { (bit + 7) >> 3 }
}

/// Reads a backward bitstream (FSE and Huffman streams): it starts at the last byte's highest set bit and
/// runs toward the first byte. Bits before the start read as zero, as zstd's own decoder does.
private struct BackwardBits {
    let src: [UInt8]
    let start: Int
    /// Bits left; goes negative when a reader asks past the start.
    private(set) var pos: Int

    init(_ src: [UInt8], _ start: Int, _ end: Int) throws {
        guard end > start, src[end - 1] != 0 else { throw Zstd.Failure("bitstream has no end marker") }
        self.src = src
        self.start = start
        pos = (end - start) * 8 - 8 + (7 - src[end - 1].leadingZeroBitCount)
    }

    /// The `n` bits just below `pos`, without consuming them.
    func peek(_ n: Int) -> Int {
        guard n > 0 else { return 0 }
        let lo = pos - n
        var v = 0
        var i = 0
        while i < n {
            let b = lo + i
            if b >= 0 {
                let byteBit = b & 7
                let take = min(8 - byteBit, n - i)
                let bits = Int(src[start + b >> 3] >> UInt8(byteBit)) & ((1 << take) - 1)
                v |= bits << i
                i += take
            } else {
                i += min(-b, n - i)   // zeros
            }
        }
        return v
    }

    mutating func read(_ n: Int) -> Int { let v = peek(n); pos -= n; return v }
    mutating func skip(_ n: Int) { pos -= n }
    var overflowed: Bool { pos < 0 }
    var finished: Bool { pos == 0 }
}

// MARK: - FSE

private struct FSETable {
    var symbol: [UInt8] = []
    var bits: [UInt8] = []
    var base: [UInt16] = []
    var log = 0

    /// A table from normalised counts (-1 is "less than one").
    init(counts: [Int], log: Int) throws {
        self.log = log
        let size = 1 << log
        symbol = [UInt8](repeating: 0, count: size)
        bits = [UInt8](repeating: 0, count: size)
        base = [UInt16](repeating: 0, count: size)
        var next = [Int](repeating: 0, count: counts.count)
        var high = size - 1
        for (s, c) in counts.enumerated() where c == -1 {
            symbol[high] = UInt8(s); high -= 1; next[s] = 1
        }
        let step = (size >> 1) + (size >> 3) + 3
        var p = 0
        for (s, c) in counts.enumerated() where c > 0 {
            next[s] = c
            for _ in 0..<c {
                symbol[p] = UInt8(s)
                repeat { p = (p + step) & (size - 1) } while p > high
            }
        }
        guard p == 0 else { throw Zstd.Failure("bad FSE distribution") }
        for u in 0..<size {
            let s = Int(symbol[u])
            let n = next[s]; next[s] += 1
            let nb = log - (Int.bitWidth - 1 - n.leadingZeroBitCount)
            bits[u] = UInt8(nb)
            base[u] = UInt16((n << nb) - size)
        }
    }

    /// One symbol repeated (RLE mode): no bits are ever read.
    init(rle s: UInt8) { symbol = [s]; bits = [0]; base = [0]; log = 0 }

    /// Reads a table description at `pos`; returns the table and the bytes it took.
    static func read(_ src: [UInt8], _ pos: Int, _ end: Int, maxLog: Int, maxSymbol: Int) throws -> (FSETable, Int) {
        var r = ForwardBits(src, pos, end)
        let log = try r.read(4) + 5
        guard log <= maxLog else { throw Zstd.Failure("FSE accuracy too high") }
        var remaining = (1 << log) + 1
        var threshold = 1 << log
        var nb = log + 1
        var counts: [Int] = []
        while remaining > 1 {
            guard counts.count <= maxSymbol else { throw Zstd.Failure("too many FSE symbols") }
            let maxV = 2 * threshold - 1 - remaining
            var v = try r.read(nb - 1)
            if v >= maxV {
                v |= try r.read(1) << (nb - 1)
                if v >= threshold { v -= maxV }
            }
            let c = v - 1
            remaining -= abs(c)
            counts.append(c)
            if c == 0 {
                // Runs of zero probability are counted in 2-bit groups; 3 means "and more".
                while true {
                    let rep = try r.read(2)
                    counts.append(contentsOf: repeatElement(0, count: rep))
                    if rep != 3 { break }
                }
            }
            while remaining < threshold && threshold > 1 { nb -= 1; threshold >>= 1 }
        }
        guard remaining == 1, counts.count <= maxSymbol + 1 else { throw Zstd.Failure("bad FSE description") }
        return (try FSETable(counts: counts, log: log), r.bytesUsed)
    }
}

private struct FSEState {
    var state = 0
    mutating func start(_ t: FSETable, _ b: inout BackwardBits) { state = b.read(t.log) }
    func symbol(_ t: FSETable) -> Int { Int(t.symbol[state]) }
    mutating func update(_ t: FSETable, _ b: inout BackwardBits) { state = Int(t.base[state]) + b.read(Int(t.bits[state])) }
}

// MARK: - Huffman

private struct HuffmanTable {
    var symbol: [UInt8] = []
    var bits: [UInt8] = []
    var log = 0

    static func read(_ src: [UInt8], _ pos: Int, _ end: Int) throws -> (HuffmanTable, Int) {
        guard pos < end else { throw Zstd.Failure("missing Huffman description") }
        let header = Int(src[pos])
        var weights: [Int] = []
        var used: Int
        if header < 128 {
            // FSE-compressed weights, two interleaved states.
            used = 1 + header
            guard pos + used <= end else { throw Zstd.Failure("Huffman weights run past the block") }
            let (table, n) = try FSETable.read(src, pos + 1, pos + used, maxLog: 6, maxSymbol: 255)
            var b = try BackwardBits(src, pos + 1 + n, pos + used)
            var s1 = FSEState(), s2 = FSEState()
            s1.start(table, &b); s2.start(table, &b)
            while true {
                weights.append(s1.symbol(table)); s1.update(table, &b)
                if b.overflowed { weights.append(s2.symbol(table)); break }
                weights.append(s2.symbol(table)); s2.update(table, &b)
                if b.overflowed { weights.append(s1.symbol(table)); break }
                guard weights.count < 255 else { throw Zstd.Failure("too many Huffman weights") }
            }
        } else {
            let count = header - 127
            used = 1 + (count + 1) / 2
            guard pos + used <= end else { throw Zstd.Failure("Huffman weights run past the block") }
            for i in 0..<count {
                let byte = src[pos + 1 + i / 2]
                weights.append(Int(i % 2 == 0 ? byte >> 4 : byte & 15))
            }
        }
        return (try HuffmanTable(weights: weights), used)
    }

    init(weights given: [Int]) throws {
        var total = 0
        for w in given where w > 0 {
            guard w <= 12 else { throw Zstd.Failure("Huffman weight too large") }
            total += 1 << (w - 1)
        }
        guard total > 0 else { throw Zstd.Failure("empty Huffman tree") }
        let maxBits = Int.bitWidth - total.leadingZeroBitCount   // highest bit + 1
        let rest = (1 << maxBits) - total
        guard rest > 0, rest & (rest - 1) == 0, maxBits <= 11 else { throw Zstd.Failure("Huffman tree doesn't add up") }
        let weights = given + [Int.bitWidth - rest.leadingZeroBitCount]   // the last weight is implied
        log = maxBits
        let size = 1 << maxBits
        symbol = [UInt8](repeating: 0, count: size)
        bits = [UInt8](repeating: 0, count: size)
        var rankCount = [Int](repeating: 0, count: maxBits + 2)
        for w in weights where w > 0 { rankCount[w] += 1 }
        var rankStart = [Int](repeating: 0, count: maxBits + 2)
        var next = 0
        for w in 1...maxBits { rankStart[w] = next; next += rankCount[w] << (w - 1) }
        for (s, w) in weights.enumerated() where w > 0 {
            let len = 1 << (w - 1)
            for i in rankStart[w]..<(rankStart[w] + len) {
                symbol[i] = UInt8(s); bits[i] = UInt8(maxBits + 1 - w)
            }
            rankStart[w] += len
        }
    }

    func decode(_ src: [UInt8], _ start: Int, _ end: Int, count: Int, into out: inout [UInt8]) throws {
        var b = try BackwardBits(src, start, end)
        for _ in 0..<count {
            let i = b.peek(log)
            out.append(symbol[i])
            b.skip(Int(bits[i]))
        }
        guard b.finished else { throw Zstd.Failure("Huffman stream didn't end cleanly") }
    }
}

// MARK: - Frames and blocks

private let llBase: [Int] = Array(0...15) + [16, 18, 20, 22, 24, 28, 32, 40, 48, 64, 128, 256, 512, 1024, 2048, 4096, 8192, 16384, 32768, 65536]
private let llBits: [Int] = Array(repeating: 0, count: 16) + [1, 1, 1, 1, 2, 2, 3, 3, 4, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16]
private let mlBase: [Int] = Array(3...34) + [35, 37, 39, 41, 43, 47, 51, 59, 67, 83, 99, 131, 259, 515, 1027, 2051, 4099, 8195, 16387, 32771, 65539]
private let mlBits: [Int] = Array(repeating: 0, count: 32) + [1, 1, 1, 1, 2, 2, 3, 3, 4, 4, 5, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16]
private let llDefault = [4, 3, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 1, 1, 1, 2, 2, 2, 2, 2, 2, 2, 2, 2, 3, 2, 1, 1, 1, 1, 1, -1, -1, -1, -1]
private let mlDefault = [1, 4, 3, 2, 2, 2, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
                         1, 1, 1, 1, 1, 1, -1, -1, -1, -1, -1, -1, -1]
private let ofDefault = [1, 1, 1, 1, 1, 1, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, -1, -1, -1, -1, -1]

private struct FrameDecoder {
    let src: [UInt8]
    var pos: Int
    let limit: Int
    var frameStart = 0
    var huffman: HuffmanTable?
    var ll: FSETable?
    var of: FSETable?
    var ml: FSETable?
    var reps = [1, 4, 8]

    init(src: [UInt8], pos: Int, limit: Int) { self.src = src; self.pos = pos; self.limit = limit }

    mutating func byte() throws -> Int {
        guard pos < src.count else { throw Zstd.Failure("truncated frame") }
        defer { pos += 1 }
        return Int(src[pos])
    }

    mutating func decode(into out: inout [UInt8]) throws {
        frameStart = out.count
        let d = try byte()
        let fcsFlag = d >> 6, single = d >> 5 & 1, checksum = d >> 2 & 1, dictFlag = d & 3
        guard d & 8 == 0 else { throw Zstd.Failure("reserved bit set") }
        if single == 0 { _ = try byte() }   // window size: the whole output is kept, so it isn't needed
        let dictBytes = [0, 1, 2, 4][dictFlag]
        var dictID = 0
        for i in 0..<dictBytes { dictID |= try byte() << (8 * i) }
        guard dictID == 0 else { throw Zstd.Failure("dictionaries aren't supported") }
        let fcsBytes = [single == 1 ? 1 : 0, 2, 4, 8][fcsFlag]
        pos += fcsBytes
        while true {
            guard pos + 3 <= src.count else { throw Zstd.Failure("truncated block header") }
            let h = Int(src[pos]) | Int(src[pos + 1]) << 8 | Int(src[pos + 2]) << 16
            pos += 3
            let last = h & 1 == 1, type = h >> 1 & 3, size = h >> 3
            switch type {
            case 0:
                guard pos + size <= src.count else { throw Zstd.Failure("truncated raw block") }
                try room(out, size)
                out.append(contentsOf: src[pos..<(pos + size)]); pos += size
            case 1:
                guard pos < src.count else { throw Zstd.Failure("truncated RLE block") }
                try room(out, size)
                out.append(contentsOf: repeatElement(src[pos], count: size)); pos += 1
            case 2:
                guard pos + size <= src.count else { throw Zstd.Failure("truncated block") }
                try block(pos, pos + size, &out); pos += size
            default:
                throw Zstd.Failure("reserved block type")
            }
            if last { break }
        }
        if checksum == 1 { pos += 4 }
    }

    func room(_ out: [UInt8], _ n: Int) throws {
        guard out.count + n <= limit else { throw Zstd.Failure("output larger than allowed") }
    }

    mutating func block(_ start: Int, _ end: Int, _ out: inout [UInt8]) throws {
        var p = start
        let literals = try readLiterals(&p, end)
        // Sequences.
        guard p < end else { throw Zstd.Failure("missing sequences header") }
        var nbSeq = Int(src[p]); p += 1
        if nbSeq >= 128 {
            guard p < end else { throw Zstd.Failure("truncated sequences header") }
            if nbSeq < 255 { nbSeq = (nbSeq - 128) << 8 + Int(src[p]); p += 1 } else {
                guard p + 1 < end else { throw Zstd.Failure("truncated sequences header") }
                nbSeq = Int(src[p]) + Int(src[p + 1]) << 8 + 0x7F00; p += 2
            }
        }
        if nbSeq == 0 {
            try room(out, literals.count)
            out.append(contentsOf: literals)
            return
        }
        guard p < end else { throw Zstd.Failure("missing compression modes") }
        let modes = Int(src[p]); p += 1
        ll = try table(modes >> 6, &p, end, previous: ll, defaults: llDefault, log: 6, maxLog: 9, maxSymbol: 35)
        of = try table(modes >> 4 & 3, &p, end, previous: of, defaults: ofDefault, log: 5, maxLog: 8, maxSymbol: 31)
        ml = try table(modes >> 2 & 3, &p, end, previous: ml, defaults: mlDefault, log: 6, maxLog: 9, maxSymbol: 52)
        guard let ll, let of, let ml else { throw Zstd.Failure("missing table") }

        var b = try BackwardBits(src, p, end)
        var sl = FSEState(), so = FSEState(), sm = FSEState()
        sl.start(ll, &b); so.start(of, &b); sm.start(ml, &b)
        var lit = 0
        for i in 0..<nbSeq {
            let ofCode = so.symbol(of), mlCode = sm.symbol(ml), llCode = sl.symbol(ll)
            guard ofCode <= 31, mlCode < mlBase.count, llCode < llBase.count else { throw Zstd.Failure("bad sequence code") }
            let ofValue = (1 << ofCode) + b.read(ofCode)
            let matchLen = mlBase[mlCode] + b.read(mlBits[mlCode])
            let litLen = llBase[llCode] + b.read(llBits[llCode])
            var offset: Int
            if ofValue > 3 {
                offset = ofValue - 3
                reps = [offset, reps[0], reps[1]]
            } else {
                let idx = ofValue - 1 + (litLen == 0 ? 1 : 0)
                if idx == 0 {
                    offset = reps[0]
                } else {
                    offset = idx == 3 ? reps[0] - 1 : reps[idx]
                    if idx == 1 { reps = [offset, reps[0], reps[2]] } else { reps = [offset, reps[0], reps[1]] }
                }
            }
            if i < nbSeq - 1 { sl.update(ll, &b); sm.update(ml, &b); so.update(of, &b) }

            guard lit + litLen <= literals.count else { throw Zstd.Failure("sequence wants more literals than there are") }
            try room(out, litLen + matchLen)
            out.append(contentsOf: literals[lit..<(lit + litLen)]); lit += litLen
            guard offset > 0, offset <= out.count else { throw Zstd.Failure("match offset out of range") }
            // Byte by byte: overlapping copies need it, and appending a slice of `out` to itself would copy the
            // whole array every time.
            let from = out.count - offset
            for k in 0..<matchLen { out.append(out[from + k]) }
        }
        guard !b.overflowed else { throw Zstd.Failure("sequence bitstream overrun") }
        try room(out, literals.count - lit)
        out.append(contentsOf: literals[lit...])
    }

    mutating func table(_ mode: Int, _ p: inout Int, _ end: Int, previous: FSETable?, defaults: [Int], log: Int,
                        maxLog: Int, maxSymbol: Int) throws -> FSETable {
        switch mode {
        case 0: return try FSETable(counts: defaults, log: log)
        case 1:
            guard p < end else { throw Zstd.Failure("missing RLE symbol") }
            defer { p += 1 }
            guard Int(src[p]) <= maxSymbol else { throw Zstd.Failure("bad RLE symbol") }
            return FSETable(rle: src[p])
        case 2:
            let (t, n) = try FSETable.read(src, p, end, maxLog: maxLog, maxSymbol: maxSymbol)
            p += n
            return t
        default:
            guard let previous else { throw Zstd.Failure("repeat table with none before") }
            return previous
        }
    }

    mutating func readLiterals(_ p: inout Int, _ end: Int) throws -> [UInt8] {
        guard p < end else { throw Zstd.Failure("missing literals header") }
        let b0 = Int(src[p])
        let type = b0 & 3, format = b0 >> 2 & 3
        func at(_ i: Int) throws -> Int {
            guard p + i < end else { throw Zstd.Failure("truncated literals header") }
            return Int(src[p + i])
        }
        if type < 2 {
            var regen: Int
            switch format {
            case 0, 2: regen = b0 >> 3; p += 1
            case 1: regen = b0 >> 4 + (try at(1)) << 4; p += 2
            default: regen = b0 >> 4 + (try at(1)) << 4 + (try at(2)) << 12; p += 3
            }
            guard regen <= 128 << 10 else { throw Zstd.Failure("too many literals") }
            if type == 0 {
                guard p + regen <= end else { throw Zstd.Failure("truncated raw literals") }
                defer { p += regen }
                return Array(src[p..<(p + regen)])
            }
            guard p < end else { throw Zstd.Failure("truncated RLE literals") }
            defer { p += 1 }
            return [UInt8](repeating: src[p], count: regen)
        }
        var regen: Int, comp: Int, streams: Int
        switch format {
        case 0, 1:
            let c = b0 | (try at(1)) << 8 | (try at(2)) << 16
            regen = c >> 4 & 0x3FF; comp = c >> 14 & 0x3FF; streams = format == 0 ? 1 : 4; p += 3
        case 2:
            let c = b0 | (try at(1)) << 8 | (try at(2)) << 16 | (try at(3)) << 24
            regen = c >> 4 & 0x3FFF; comp = c >> 18 & 0x3FFF; streams = 4; p += 4
        default:
            let c = b0 | (try at(1)) << 8 | (try at(2)) << 16 | (try at(3)) << 24 | (try at(4)) << 32
            regen = c >> 4 & 0x3FFFF; comp = c >> 22 & 0x3FFFF; streams = 4; p += 5
        }
        guard p + comp <= end else { throw Zstd.Failure("truncated compressed literals") }
        var q = p
        let stop = p + comp
        p = stop
        if type == 2 {
            let (t, n) = try HuffmanTable.read(src, q, stop)
            huffman = t; q += n
        }
        guard let huffman else { throw Zstd.Failure("treeless literals with no tree before") }
        var out: [UInt8] = []
        out.reserveCapacity(regen)
        if streams == 1 {
            try huffman.decode(src, q, stop, count: regen, into: &out)
        } else {
            guard q + 6 <= stop else { throw Zstd.Failure("truncated jump table") }
            let s1 = Int(src[q]) | Int(src[q + 1]) << 8, s2 = Int(src[q + 2]) | Int(src[q + 3]) << 8, s3 = Int(src[q + 4]) | Int(src[q + 5]) << 8
            q += 6
            let per = (regen + 3) / 4
            let starts = [q, q + s1, q + s1 + s2, q + s1 + s2 + s3, stop]
            guard starts[3] <= stop, regen >= 3 * per else { throw Zstd.Failure("bad jump table") }
            for k in 0..<4 {
                try huffman.decode(src, starts[k], starts[k + 1], count: k < 3 ? per : regen - 3 * per, into: &out)
            }
        }
        return out
    }
}
