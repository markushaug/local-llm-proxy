import Foundation

// MARK: - Pure-Swift SentencePiece Unigram Viterbi Tokenizer (XLM-RoBERTa compatible)

final class UnigramTokenizer {
    // Open-addressed flat hash table mapping `(parentNode << 8) | byte -> childNode` (1-based)
    private var edgeKeys: [UInt64]
    private var edgeVals: [Int32]
    private let edgeMask: Int
    private var nodeTokenId: [Int32]
    private var nodeScore: [Float]

    let clsId: Int32 = 0   // <s>
    let padId: Int32 = 1   // <pad>
    let sepId: Int32 = 2   // </s>
    let unkId: Int32
    let unkScore: Float

    private static let cacheMagic: UInt32 = 0x554E4933 // "UNI3"

    init?(modelDir: URL) {
        let binCacheURL = modelDir.appendingPathComponent("unigram_trie_v2.bin")
        let tokJsonURL = modelDir.appendingPathComponent("tokenizer.json")

        if let cached = Self.loadBinaryCache(at: binCacheURL, newerThan: tokJsonURL) {
            self.edgeKeys = cached.edgeKeys
            self.edgeVals = cached.edgeVals
            self.edgeMask = cached.edgeKeys.count - 1
            self.nodeTokenId = cached.nodeTokenId
            self.nodeScore = cached.nodeScore
            self.unkId = cached.unkId
            self.unkScore = cached.unkScore
            return
        }

        guard let raw = try? Data(contentsOf: tokJsonURL),
              let root = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
              let modelObj = root["model"] as? [String: Any],
              let vocab = modelObj["vocab"] as? [[Any]] else {
            return nil
        }

        let parsedUnk = Int32((modelObj["unk_id"] as? Int) ?? 3)
        // Estimate ~750k trie nodes for 250k pieces -> 2^21 (2,097,152) hash slots (< 40% load factor)
        let cap = 1 << 21
        let mask = cap - 1
        var eKeys = [UInt64](repeating: 0, count: cap)
        var eVals = [Int32](repeating: 0, count: cap)
        var tIds: [Int32] = [-1, -1] // index 0 unused, index 1 = root
        var tScores: [Float] = [0, 0]
        tIds.reserveCapacity(800_000)
        tScores.reserveCapacity(800_000)

        var minScore: Float = 0.0
        let specialSet: Set<Int> = [0, 1, 2, Int(parsedUnk), 250_001]

        @inline(__always)
        func mixHash(_ key: UInt64) -> Int {
            var h = key &* 0x9E3779B97F4A7C15
            h ^= h >> 30
            h &*= 0xBF58476D1CE4E5B9
            h ^= h >> 27
            return Int(truncatingIfNeeded: h) & mask
        }

        for (idx, entry) in vocab.enumerated() {
            if specialSet.contains(idx) { continue }
            guard entry.count >= 2,
                  let piece = entry[0] as? String,
                  !piece.isEmpty else { continue }
            let sc: Float
            if let d = entry[1] as? Double {
                sc = Float(d)
            } else if let n = entry[1] as? NSNumber {
                sc = n.floatValue
            } else {
                continue
            }
            if sc < minScore { minScore = sc }

            var cur: Int32 = 1
            for b in piece.utf8 {
                let k = (UInt64(UInt32(bitPattern: cur)) << 8) | UInt64(b)
                var slot = mixHash(k)
                while true {
                    let existing = eKeys[slot]
                    if existing == 0 {
                        let nextNode = Int32(tIds.count)
                        tIds.append(-1)
                        tScores.append(0)
                        eKeys[slot] = k
                        eVals[slot] = nextNode
                        cur = nextNode
                        break
                    } else if existing == k {
                        cur = eVals[slot]
                        break
                    }
                    slot = (slot + 1) & mask
                }
            }
            tIds[Int(cur)] = Int32(idx)
            tScores[Int(cur)] = sc
        }

        self.edgeKeys = eKeys
        self.edgeVals = eVals
        self.edgeMask = mask
        self.nodeTokenId = tIds
        self.nodeScore = tScores
        self.unkId = parsedUnk
        self.unkScore = minScore - 10.0

        Self.saveBinaryCache(
            at: binCacheURL,
            edgeKeys: eKeys,
            edgeVals: eVals,
            nodeTokenId: tIds,
            nodeScore: tScores,
            unkId: parsedUnk,
            unkScore: self.unkScore
        )
    }

    @inline(__always)
    private func stepTrie(node: Int32, byte: UInt8) -> Int32 {
        let k = (UInt64(UInt32(bitPattern: node)) << 8) | UInt64(byte)
        var h = k &* 0x9E3779B97F4A7C15
        h ^= h >> 30
        h &*= 0xBF58476D1CE4E5B9
        h ^= h >> 27
        var slot = Int(truncatingIfNeeded: h) & edgeMask
        while true {
            let existing = edgeKeys[slot]
            if existing == k { return edgeVals[slot] }
            if existing == 0 { return 0 }
            slot = (slot + 1) & edgeMask
        }
    }

    struct EncodedTokens {
        var ids: [Int32]
        var starts: [Int] // UTF-16 offset in original text
        var ends: [Int]   // UTF-16 offset in original text
    }

    func encode(_ text: String) -> EncodedTokens {
        var outIds: [Int32] = []
        var outStarts: [Int] = []
        var outEnds: [Int] = []
        let approxTokens = max(16, text.utf16.count / 3)
        outIds.reserveCapacity(approxTokens)
        outStarts.reserveCapacity(approxTokens)
        outEnds.reserveCapacity(approxTokens)

        // Reusable per-word buffers
        var normBytes: [UInt8] = []
        var byteStartU16: [Int] = []
        var byteEndU16: [Int] = []
        var isCharBoundary: [Bool] = []

        var dpScore: [Float] = []
        var dpPrev: [Int] = []
        var dpTok: [Int32] = []

        let scalars = text.unicodeScalars
        var idx = scalars.startIndex
        var u16Pos = 0

        @inline(__always)
        func isCleanableControl(_ v: UInt32) -> Bool {
            if v == 0x09 || v == 0x0A || v == 0x0D { return false }
            return v < 0x20 || (v >= 0x7F && v < 0xA0)
        }

        @inline(__always)
        func isZeroWidthFormat(_ s: Unicode.Scalar) -> Bool {
            let v = s.value
            return v == 0x200B || v == 0x200C || v == 0x200D || v == 0xFEFF || v == 0x00AD
        }

        while idx < scalars.endIndex {
            let sc = scalars[idx]
            let scLen = sc.utf16.count
            if sc.properties.isWhitespace || isCleanableControl(sc.value) {
                u16Pos += scLen
                idx = scalars.index(after: idx)
                continue
            }

            // Start of a non-whitespace word chunk
            let wordStartU16 = u16Pos
            normBytes.removeAll(keepingCapacity: true)
            byteStartU16.removeAll(keepingCapacity: true)
            byteEndU16.removeAll(keepingCapacity: true)
            isCharBoundary.removeAll(keepingCapacity: true)

            // Prepend Metaspace `▁` (0xE2, 0x96, 0x81) mapped to `(wordStartU16, wordStartU16)`
            normBytes.append(0xE2); normBytes.append(0x96); normBytes.append(0x81)
            byteStartU16.append(wordStartU16); byteStartU16.append(wordStartU16); byteStartU16.append(wordStartU16)
            byteEndU16.append(wordStartU16); byteEndU16.append(wordStartU16); byteEndU16.append(wordStartU16)
            isCharBoundary.append(true); isCharBoundary.append(false); isCharBoundary.append(false)

            while idx < scalars.endIndex {
                let c = scalars[idx]
                if c.properties.isWhitespace || isCleanableControl(c.value) { break }
                let cLen = c.utf16.count
                let cStart = u16Pos
                let cEnd = u16Pos + cLen

                if !isZeroWidthFormat(c) {
                    let normStr: String
                    if c.isASCII {
                        normStr = String(c)
                    } else {
                        let mapped = String(c).precomposedStringWithCompatibilityMapping
                        normStr = mapped.isEmpty ? String(c) : mapped
                    }
                    for subScalar in normStr.unicodeScalars {
                        if subScalar.properties.isWhitespace { continue }
                        var first = true
                        for b in String(subScalar).utf8 {
                            normBytes.append(b)
                            byteStartU16.append(cStart)
                            byteEndU16.append(cEnd)
                            isCharBoundary.append(first)
                            first = false
                        }
                    }
                }

                u16Pos = cEnd
                idx = scalars.index(after: idx)
            }

            let n = normBytes.count
            if n <= 3 { continue } // only `▁`

            isCharBoundary.append(true) // sentinel at index `n`

            let negInf: Float = -1e30
            if dpScore.count < n + 1 {
                dpScore = [Float](repeating: negInf, count: n + 1)
                dpPrev = [Int](repeating: -1, count: n + 1)
                dpTok = [Int32](repeating: unkId, count: n + 1)
            } else {
                for k in 0...n {
                    dpScore[k] = negInf
                    dpPrev[k] = -1
                    dpTok[k] = unkId
                }
            }
            dpScore[0] = 0.0

            for i in 0..<n {
                if !isCharBoundary[i] || dpScore[i] <= negInf / 2 { continue }
                let baseScore = dpScore[i]
                var curNode: Int32 = 1
                var matchedSingleScalar = false

                // Find next UTF-8 character boundary after `i`
                var nextCharEnd = i + 1
                while nextCharEnd < n && !isCharBoundary[nextCharEnd] {
                    nextCharEnd += 1
                }

                let maxJ = min(n, i + 48)
                var j = i
                while j < maxJ {
                    curNode = stepTrie(node: curNode, byte: normBytes[j])
                    if curNode == 0 { break }
                    let endPos = j + 1
                    if isCharBoundary[endPos] {
                        let tid = nodeTokenId[Int(curNode)]
                        if tid >= 0 {
                            if endPos == nextCharEnd { matchedSingleScalar = true }
                            let cand = baseScore + nodeScore[Int(curNode)]
                            if cand > dpScore[endPos] {
                                dpScore[endPos] = cand
                                dpPrev[endPos] = i
                                dpTok[endPos] = tid
                            }
                        }
                    }
                    j += 1
                }

                if !matchedSingleScalar {
                    let cand = baseScore + unkScore
                    if cand > dpScore[nextCharEnd] {
                        dpScore[nextCharEnd] = cand
                        dpPrev[nextCharEnd] = i
                        dpTok[nextCharEnd] = unkId
                    }
                }
            }

            // Backtrack Viterbi path
            var segments: [(startByte: Int, endByte: Int, tok: Int32)] = []
            var cur = n
            while cur > 0 {
                let prev = dpPrev[cur]
                if prev < 0 { break }
                segments.append((prev, cur, dpTok[cur]))
                cur = prev
            }
            segments.reverse()

            // Fuse consecutive `<unk>` segments (matches HuggingFace `tokenizers` Unigram behavior)
            var sIdx = 0
            while sIdx < segments.count {
                var seg = segments[sIdx]
                if seg.tok == unkId {
                    while sIdx + 1 < segments.count && segments[sIdx + 1].tok == unkId {
                        sIdx += 1
                        seg.endByte = segments[sIdx].endByte
                    }
                }
                let origStart: Int
                let origEnd: Int
                if seg.startByte == 0 && seg.endByte == 3 {
                    // Standalone `▁` token -> zero-width `(wordStartU16, wordStartU16)`
                    origStart = wordStartU16
                    origEnd = wordStartU16
                } else {
                    let effectiveStartByte = (seg.startByte == 0 && seg.endByte > 3) ? 3 : seg.startByte
                    origStart = byteStartU16[effectiveStartByte]
                    origEnd = byteEndU16[seg.endByte - 1]
                }
                outIds.append(seg.tok)
                outStarts.append(origStart)
                outEnds.append(origEnd)
                sIdx += 1
            }
        }

        return EncodedTokens(ids: outIds, starts: outStarts, ends: outEnds)
    }

    // Binary cache persistence so restarts load 250k Unigram Trie in ~4ms
    private struct CachedTrie {
        let edgeKeys: [UInt64]
        let edgeVals: [Int32]
        let nodeTokenId: [Int32]
        let nodeScore: [Float]
        let unkId: Int32
        let unkScore: Float
    }

    private static func saveBinaryCache(
        at url: URL,
        edgeKeys: [UInt64],
        edgeVals: [Int32],
        nodeTokenId: [Int32],
        nodeScore: [Float],
        unkId: Int32,
        unkScore: Float
    ) {
        var data = Data()
        var magic = cacheMagic
        var edgeCount = UInt32(edgeKeys.count)
        var nodeCount = UInt32(nodeTokenId.count)
        var uId = unkId
        var uSc = unkScore
        withUnsafeBytes(of: &magic) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: &edgeCount) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: &nodeCount) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: &uId) { data.append(contentsOf: $0) }
        var pad: UInt32 = 0
        withUnsafeBytes(of: &uSc) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: &pad) { data.append(contentsOf: $0) }
        edgeKeys.withUnsafeBufferPointer { data.append(UnsafeBufferPointer(start: UnsafeRawPointer($0.baseAddress)?.assumingMemoryBound(to: UInt8.self), count: $0.count * 8)) }
        edgeVals.withUnsafeBufferPointer { data.append(UnsafeBufferPointer(start: UnsafeRawPointer($0.baseAddress)?.assumingMemoryBound(to: UInt8.self), count: $0.count * 4)) }
        nodeTokenId.withUnsafeBufferPointer { data.append(UnsafeBufferPointer(start: UnsafeRawPointer($0.baseAddress)?.assumingMemoryBound(to: UInt8.self), count: $0.count * 4)) }
        nodeScore.withUnsafeBufferPointer { data.append(UnsafeBufferPointer(start: UnsafeRawPointer($0.baseAddress)?.assumingMemoryBound(to: UInt8.self), count: $0.count * 4)) }
        try? data.write(to: url, options: .atomic)
    }

    private static func loadBinaryCache(at url: URL, newerThan srcURL: URL) -> CachedTrie? {
        guard let binAttr = try? FileManager.default.attributesOfItem(atPath: url.path),
              let srcAttr = try? FileManager.default.attributesOfItem(atPath: srcURL.path),
              let binDate = binAttr[.modificationDate] as? Date,
              let srcDate = srcAttr[.modificationDate] as? Date,
              binDate >= srcDate,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              data.count > 24 else {
            return nil
        }

        return data.withUnsafeBytes { raw -> CachedTrie? in
            guard let base = raw.baseAddress else { return nil }
            let magic = base.load(fromByteOffset: 0, as: UInt32.self)
            guard magic == cacheMagic else { return nil }
            let edgeCount = Int(base.load(fromByteOffset: 4, as: UInt32.self))
            let nodeCount = Int(base.load(fromByteOffset: 8, as: UInt32.self))
            let uId = base.load(fromByteOffset: 12, as: Int32.self)
            let uSc = base.load(fromByteOffset: 16, as: Float.self)
            let expected = 24 + edgeCount * 12 + nodeCount * 8
            guard data.count == expected else { return nil }

            var offset = 24
            let eKeys = Array(UnsafeBufferPointer(start: base.advanced(by: offset).assumingMemoryBound(to: UInt64.self), count: edgeCount))
            offset += edgeCount * 8
            let eVals = Array(UnsafeBufferPointer(start: base.advanced(by: offset).assumingMemoryBound(to: Int32.self), count: edgeCount))
            offset += edgeCount * 4
            let nIds = Array(UnsafeBufferPointer(start: base.advanced(by: offset).assumingMemoryBound(to: Int32.self), count: nodeCount))
            offset += nodeCount * 4
            let nScores = Array(UnsafeBufferPointer(start: base.advanced(by: offset).assumingMemoryBound(to: Float.self), count: nodeCount))

            return CachedTrie(edgeKeys: eKeys, edgeVals: eVals, nodeTokenId: nIds, nodeScore: nScores, unkId: uId, unkScore: uSc)
        }
    }
}
