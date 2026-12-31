import CoreML
import Foundation

// MARK: - Native Apple Neural Engine CoreML Token Classifier

final class NeuralPIIEngine {
    private let tokenizer: UnigramTokenizer
    private let model: MLModel
    private let id2label: [Int: String]
    private let inputIdsArray: MLMultiArray
    private let attentionMaskArray: MLMultiArray
    private let windowTokens = 256
    private let contentTokens = 254
    private let windowOverlap = 64

    // Small LRU cache for repeated 256-token windows (coding agents resend conversation history every turn!)
    private var windowCache: [Int: ([Int], [Float], [Float])] = [:]
    private var windowCacheOrder: [Int] = []
    private let maxCachedWindows = 1024

    private static let nonPersonStopwords: Set<String> = [
        "Court", "Government", "State", "States", "Republic", "Kingdom", "Union",
        "Council", "Committee", "Commission", "Ministry", "Department", "Office",
        "Police", "Prison", "Hospital", "University", "Bank", "Company", "Group",
        "Judge", "President", "Minister", "Director", "Officer", "Doctor", "Lawyer",
        "Applicant", "Applicants", "Respondent", "Defendant", "Plaintiff", "Witness",
        "Article", "Section", "Chapter", "Paragraph", "Convention", "Protocol",
        "January", "February", "March", "April", "June", "July", "August",
        "September", "October", "November", "December", "Monday", "Tuesday",
        "Wednesday", "Thursday", "Friday", "Saturday", "Sunday", "Street", "Avenue",
        "Road", "Square", "North", "South", "East", "West", "Central", "National",
        "European", "International", "District", "Regional", "Supreme", "General"
    ]

    static let directTypes: Set<String> = [
        "PERSON", "CONTACT", "ADDRESS", "GOV_ID", "FINANCIAL",
        "SECRET", "NETWORK_ID", "RECORD_ID", "DATE_OF_BIRTH"
    ]

    private static let categoryMap: [String: String] = [
        "PERSON": "person",
        "CONTACT": "contact",
        "ADDRESS": "address",
        "GOV_ID": "gov_id",
        "FINANCIAL": "financial",
        "SECRET": "neural_secret",
        "NETWORK_ID": "network_id",
        "RECORD_ID": "record_id",
        "DATE_OF_BIRTH": "dob",
        "DATE": "date",
        "LOCATION": "location",
        "ORGANIZATION": "organization",
        "AGE": "age",
        "DEMOGRAPHIC": "demographic",
        "OTHER": "other"
    ]

    init?(modelDir: URL) {
        let pkgURL = modelDir.appendingPathComponent("pilot_ane_256.mlpackage")
        let compiledURL = modelDir.appendingPathComponent("pilot_ane_256.mlmodelc")
        let cfgJsonURL = modelDir.appendingPathComponent("config.json")

        if !FileManager.default.fileExists(atPath: compiledURL.path) {
            guard FileManager.default.fileExists(atPath: pkgURL.path),
                  let tmpCompiled = try? MLModel.compileModel(at: pkgURL) else {
                return nil
            }
            try? FileManager.default.removeItem(at: compiledURL)
            try? FileManager.default.moveItem(at: tmpCompiled, to: compiledURL)
        }

        guard let cfgData = try? Data(contentsOf: cfgJsonURL),
              let cfgObj = try? JSONSerialization.jsonObject(with: cfgData) as? [String: Any],
              let rawLabels = cfgObj["id2label"] as? [String: String],
              let tok = UnigramTokenizer(modelDir: modelDir) else {
            return nil
        }

        var map: [Int: String] = [:]
        for (k, v) in rawLabels {
            if let ik = Int(k) { map[ik] = v }
        }

        let mlCfg = MLModelConfiguration()
        mlCfg.computeUnits = .cpuAndNeuralEngine
        guard let loadedModel = try? MLModel(contentsOf: compiledURL, configuration: mlCfg),
              let idsArr = try? MLMultiArray(shape: [1, 256], dataType: .int32),
              let maskArr = try? MLMultiArray(shape: [1, 256], dataType: .int32) else {
            return nil
        }

        self.tokenizer = tok
        self.model = loadedModel
        self.id2label = map
        self.inputIdsArray = idsArr
        self.attentionMaskArray = maskArr

        // Warm up Neural Engine once at initialization
        _ = predictWindow(contentIds: [35378])
    }

    private func predictWindow(contentIds: ArraySlice<Int32>) -> (predIds: [Int], predScores: [Float], personProbs: [Float]) {
        var hasher = Hasher()
        for v in contentIds { hasher.combine(v) }
        let cacheKey = hasher.finalize()
        if let hit = windowCache[cacheKey] {
            return hit
        }

        let framedCount = min(windowTokens, contentIds.count + 2)
        let idsPtr = inputIdsArray.dataPointer.assumingMemoryBound(to: Int32.self)
        let maskPtr = attentionMaskArray.dataPointer.assumingMemoryBound(to: Int32.self)

        idsPtr[0] = tokenizer.clsId
        maskPtr[0] = 1
        var pos = 1
        for tokId in contentIds {
            if pos >= windowTokens - 1 { break }
            idsPtr[pos] = tokId
            maskPtr[pos] = 1
            pos += 1
        }
        idsPtr[pos] = tokenizer.sepId
        maskPtr[pos] = 1
        pos += 1

        while pos < windowTokens {
            idsPtr[pos] = tokenizer.padId
            maskPtr[pos] = 0
            pos += 1
        }

        guard let provider = try? MLDictionaryFeatureProvider(dictionary: [
            "input_ids": inputIdsArray,
            "attention_mask": attentionMaskArray
        ]),
        let outFeatures = try? model.prediction(from: provider),
        let logits = outFeatures.featureValue(for: "logits")?.multiArrayValue else {
            let z = contentIds.count
            return ([Int](repeating: 0, count: z), [Float](repeating: 1.0, count: z), [Float](repeating: 0.0, count: z))
        }

        let numClasses = logits.shape[2].intValue // 31 (0 = O, then 15 (B, I) pairs)
        let strideToken = logits.strides[1].intValue
        let strideClass = logits.strides[2].intValue
        let innerLen = framedCount - 2

        var predIds = [Int](repeating: 0, count: innerLen)
        var predScores = [Float](repeating: 0, count: innerLen)
        var personProbs = [Float](repeating: 0, count: innerLen)
        var probs = [Float](repeating: 0, count: numClasses)

        let isFp16 = (logits.dataType == .float16)
        let ptr16 = isFp16 ? logits.dataPointer.assumingMemoryBound(to: Float16.self) : nil
        let ptr32 = isFp16 ? nil : logits.dataPointer.assumingMemoryBound(to: Float.self)

        for t in 0..<innerLen {
            let base = (t + 1) * strideToken
            var maxLogit = -Float.greatestFiniteMagnitude
            if let p16 = ptr16 {
                for c in 0..<numClasses {
                    let v = Float(p16[base + c * strideClass])
                    probs[c] = v
                    if v > maxLogit { maxLogit = v }
                }
            } else if let p32 = ptr32 {
                for c in 0..<numClasses {
                    let v = p32[base + c * strideClass]
                    probs[c] = v
                    if v > maxLogit { maxLogit = v }
                }
            }

            var sumExp: Float = 0.0
            for c in 0..<numClasses {
                let e = exp(probs[c] - maxLogit)
                probs[c] = e
                sumExp += e
            }
            let invSum: Float = sumExp > 0 ? (1.0 / sumExp) : 1.0
            for c in 0..<numClasses {
                probs[c] *= invSum
            }

            let pO = probs[0]
            personProbs[t] = (numClasses > 2) ? (probs[1] + probs[2]) : 0.0

            // Marginalized BIO Bayes Decoding:
            // Each entity type `e` splits its probability across `B-type` (2*e+1) and `I-type` (2*e+2).
            // Comparing `P(B-e) + P(I-e)` against `P(O)` (and `1 - P(O) >= 0.56` when mass splits across related ID types)
            // recovers boundary tokens where raw 31-way argmax loses to `O` solely due to B/I mass splitting.
            let numEntities = (numClasses - 1) / 2
            var bestEntity = -1
            var bestEntityMass: Float = 0.0
            for e in 0..<numEntities {
                let mass = probs[2 * e + 1] + probs[2 * e + 2]
                if mass > bestEntityMass {
                    bestEntityMass = mass
                    bestEntity = e
                }
            }

            let pAnyPII = 1.0 - pO
            // Direct identifiers are entities 0..<9 (PERSON, CONTACT, ADDRESS, GOV_ID, FINANCIAL, SECRET, NETWORK_ID, RECORD_ID, DATE_OF_BIRTH).
            // Under asymmetric privacy loss (F2 weights recall 4x precision, and reversible rehydration restores masked spans),
            // direct identifiers use a 0.34 Bayes threshold while quasi-identifiers (DATE, LOCATION, ORG, AGE, DEMO, OTHER) keep > pO.
            let isDirectEntity = (bestEntity >= 0 && bestEntity < 9)
            let triggersMask = bestEntity >= 0 && (
                bestEntityMass > pO ||
                (isDirectEntity && bestEntityMass >= 0.34 && pAnyPII >= 0.38) ||
                (pAnyPII >= 0.54 && bestEntityMass >= 0.22)
            )
            if triggersMask {
                let bIdx = 2 * bestEntity + 1
                let iIdx = 2 * bestEntity + 2
                let chosen = (probs[bIdx] >= probs[iIdx]) ? bIdx : iIdx
                predIds[t] = chosen
                predScores[t] = bestEntityMass
            } else {
                predIds[t] = 0
                predScores[t] = pO
            }
        }

        if windowCache.count >= maxCachedWindows, let oldest = windowCacheOrder.first {
            windowCache.removeValue(forKey: oldest)
            windowCacheOrder.removeFirst()
        }
        windowCache[cacheKey] = (predIds, predScores, personProbs)
        windowCacheOrder.append(cacheKey)
        return (predIds, predScores, personProbs)
    }

    func detect(text: String, includeQuasi: Bool = true) -> [EntitySpan] {
        let enc = tokenizer.encode(text)
        let totalTokens = enc.ids.count
        if totalTokens == 0 { return [] }

        // Build 254-token windows with 64-token overlap
        var ranges: [(Int, Int)] = []
        var start = 0
        while start < totalTokens {
            let end = min(start + contentTokens, totalTokens)
            ranges.append((start, end))
            if end == totalTokens { break }
            start += contentTokens - windowOverlap
        }

        struct WindowPred {
            var labels: [String]
            var scores: [Float]
            var personProbs: [Float]
            var starts: [Int]
            var ends: [Int]
        }

        var winPreds: [WindowPred] = []
        winPreds.reserveCapacity(ranges.count)

        for (wStart, wEnd) in ranges {
            let (pIds, pScores, pPers) = predictWindow(contentIds: enc.ids[wStart..<wEnd])
            var wLabels: [String] = []
            var wScores: [Float] = []
            var wPersonProbs: [Float] = []
            var wStarts: [Int] = []
            var wEnds: [Int] = []
            let count = pIds.count
            wLabels.reserveCapacity(count)
            wScores.reserveCapacity(count)
            wPersonProbs.reserveCapacity(count)
            wStarts.reserveCapacity(count)
            wEnds.reserveCapacity(count)

            for i in 0..<count {
                let s = enc.starts[wStart + i]
                let e = enc.ends[wStart + i]
                if s == e { continue } // skip zero-width standalone `▁`
                wLabels.append(id2label[pIds[i]] ?? "O")
                wScores.append(pScores[i])
                wPersonProbs.append(pPers[i])
                wStarts.append(s)
                wEnds.append(e)
            }
            winPreds.append(WindowPred(labels: wLabels, scores: wScores, personProbs: wPersonProbs, starts: wStarts, ends: wEnds))
        }

        // Stitch overlapping windows at overlap midpoints so every token keeps max bidirectional context
        var stitchedLabels: [String] = []
        var stitchedScores: [Float] = []
        var stitchedPersonProbs: [Float] = []
        var stitchedStarts: [Int] = []
        var stitchedEnds: [Int] = []

        if winPreds.count == 1 {
            stitchedLabels = winPreds[0].labels
            stitchedScores = winPreds[0].scores
            stitchedPersonProbs = winPreds[0].personProbs
            stitchedStarts = winPreds[0].starts
            stitchedEnds = winPreds[0].ends
        } else {
            var sharedRuns = [Int](repeating: 0, count: winPreds.count - 1)
            for r in 0..<(winPreds.count - 1) {
                let aStarts = winPreds[r].starts
                let aEnds = winPreds[r].ends
                let bStarts = winPreds[r + 1].starts
                let bEnds = winPreds[r + 1].ends
                let limit = min(aStarts.count, bStarts.count)
                var bestRun = 0
                for run in stride(from: min(windowOverlap + 8, limit), through: 1, by: -1) {
                    var match = true
                    let aOffset = aStarts.count - run
                    for k in 0..<run {
                        if aStarts[aOffset + k] != bStarts[k] || aEnds[aOffset + k] != bEnds[k] {
                            match = false
                            break
                        }
                    }
                    if match {
                        bestRun = run
                        break
                    }
                }
                sharedRuns[r] = bestRun
            }

            for r in 0..<winPreds.count {
                let head = r > 0 ? (sharedRuns[r - 1] / 2) : 0
                var tail = winPreds[r].starts.count
                if r < winPreds.count - 1 {
                    tail -= (sharedRuns[r] - sharedRuns[r] / 2)
                }
                if head < tail {
                    stitchedLabels.append(contentsOf: winPreds[r].labels[head..<tail])
                    stitchedScores.append(contentsOf: winPreds[r].scores[head..<tail])
                    stitchedPersonProbs.append(contentsOf: winPreds[r].personProbs[head..<tail])
                    stitchedStarts.append(contentsOf: winPreds[r].starts[head..<tail])
                    stitchedEnds.append(contentsOf: winPreds[r].ends[head..<tail])
                }
            }
        }

        // Decode BIO spans
        let nsText = text as NSString
        let u16Len = nsText.length
        let u16Units = Array(text.utf16)

        @inline(__always)
        func isSpaceU16(_ u: UInt16) -> Bool {
            return u == 0x20 || u == 0x09 || u == 0x0A || u == 0x0D || u == 0xA0
        }

        @inline(__always)
        func isWordCharU16(_ u: UInt16) -> Bool {
            // Alphanumeric + accented Latin / Unicode letters & combining marks (excluding `_` so snake_case stays clean)
            if (u >= 0x30 && u <= 0x39) || (u >= 0x41 && u <= 0x5A) || (u >= 0x61 && u <= 0x7A) {
                return true
            }
            if u < 0x80 || u == 0x5F { return false }
            guard let sc = Unicode.Scalar(u) else { return true }
            return sc.properties.isAlphabetic || sc.properties.generalCategory == .nonspacingMark || sc.properties.generalCategory == .enclosingMark
        }

        @inline(__always)
        func isCombiningMarkU16(_ u: UInt16) -> Bool {
            guard u >= 0x0300, let sc = Unicode.Scalar(u) else { return false }
            let cat = sc.properties.generalCategory
            return cat == .nonspacingMark || cat == .enclosingMark
        }

        struct RawSpan {
            var rawType: String
            var start: Int
            var end: Int
            var score: Float
        }

        var rawSpans: [RawSpan] = []
        var curType: String? = nil
        var curFirst = 0
        var curLast = 0
        var curScoreSum: Float = 0
        var curCount = 0

        func flushSpan() {
            guard let etype = curType, curCount > 0 else {
                curType = nil; curCount = 0; curScoreSum = 0
                return
            }
            defer { curType = nil; curCount = 0; curScoreSum = 0 }

            if !includeQuasi && !Self.directTypes.contains(etype) {
                return
            }

            var s = stitchedStarts[curFirst]
            var e = stitchedEnds[curLast]
            while s < e && isSpaceU16(u16Units[s]) { s += 1 }
            while e > s && isSpaceU16(u16Units[e - 1]) { e -= 1 }
            if s >= e { return }

            let sepBearing = (etype == "CONTACT" || etype == "SECRET")
            if !sepBearing {
                var trimmed = s
                while trimmed < e && (u16Units[trimmed] == 0x2F || u16Units[trimmed] == 0x5C) {
                    trimmed += 1
                }
                if trimmed < e { s = trimmed }
            }

            // Extend trailing combining marks
            while e < u16Len && isCombiningMarkU16(u16Units[e]) {
                e += 1
            }

            // Extend partial sub-word boundaries to whole words (up to 64 chars, never across `_`)
            if s > 0 && s < u16Len && isWordCharU16(u16Units[s - 1]) && isWordCharU16(u16Units[s]) {
                var ws = s
                while ws > 0 && isWordCharU16(u16Units[ws - 1]) { ws -= 1 }
                if s - ws <= 64 { s = ws }
            }
            if e > 0 && e < u16Len && isWordCharU16(u16Units[e - 1]) && isWordCharU16(u16Units[e]) {
                var we = e
                while we < u16Len && isWordCharU16(u16Units[we]) { we += 1 }
                if we - e <= 64 { e = we }
            }

            // Strip surrounding quotes / angle brackets on CONTACT (emails/phones/URLs)
            if etype == "CONTACT" {
                while e - 1 > s && (u16Units[e - 1] == 0x2C || u16Units[e - 1] == 0x3B || u16Units[e - 1] == 0x2E) {
                    e -= 1
                }
                if e - s >= 3 {
                    let firstU = u16Units[s]
                    let lastU = u16Units[e - 1]
                    if (firstU == 0x22 && lastU == 0x22) || (firstU == 0x27 && lastU == 0x27) || (firstU == 0x3C && lastU == 0x3E) {
                        s += 1
                        e -= 1
                    }
                }
            }

            // If a SECRET or CONTACT span swallowed an uppercase `.env` variable assignment (`KEY=val`), trim to `val`
            if etype == "SECRET" || etype == "CONTACT" {
                var lineStart = s
                while lineStart > 0 && u16Units[lineStart - 1] != 0x0A && (s - lineStart) < 256 {
                    lineStart -= 1
                }
                let linePrefix = nsText.substring(with: NSRange(location: lineStart, length: min(u16Len - lineStart, (e - lineStart))))
                if let eqRange = linePrefix.range(of: "^[ \\t]*(?:export[ \\t]+)?[A-Z][A-Z0-9_]{1,48}[ \\t]*=[ \\t]*", options: .regularExpression) {
                    let valOffset = lineStart + NSRange(eqRange, in: linePrefix).length
                    if valOffset > s && valOffset < e {
                        s = valOffset
                    }
                }
            }

            if s < e {
                rawSpans.append(RawSpan(rawType: etype, start: s, end: e, score: curScoreSum / Float(curCount)))
            }
        }

        for idx in 0..<stitchedLabels.count {
            let lbl = stitchedLabels[idx]
            if lbl == "O" {
                flushSpan()
                continue
            }
            let dashIdx = lbl.firstIndex(of: "-")
            let prefix = dashIdx != nil ? String(lbl[..<dashIdx!]) : "B"
            let etype = dashIdx != nil ? String(lbl[lbl.index(after: dashIdx!)...]) : lbl

            if prefix == "B" {
                flushSpan()
                curType = etype
                curFirst = idx
                curLast = idx
                curScoreSum = stitchedScores[idx]
                curCount = 1
            } else if prefix == "I" {
                if curType == etype {
                    curLast = idx
                    curScoreSum += stitchedScores[idx]
                    curCount += 1
                } else {
                    flushSpan()
                    curType = etype
                    curFirst = idx
                    curLast = idx
                    curScoreSum = stitchedScores[idx]
                    curCount = 1
                }
            } else {
                flushSpan()
            }
        }
        flushSpan()

        // Merge adjacent PERSON spans separated only by a single space (first name + last name tagged as two B-PERSON spans)
        var merged: [RawSpan] = []
        merged.reserveCapacity(rawSpans.count)
        for sp in rawSpans {
            if let last = merged.last,
               last.rawType == "PERSON" && sp.rawType == "PERSON",
               sp.start == last.end + 1 && u16Units[last.end] == 0x20 {
                merged[merged.count - 1].end = sp.end
                merged[merged.count - 1].score = (last.score + sp.score) * 0.5
            } else {
                merged.append(sp)
            }
        }

        // Document-Level Coreference Propagation (Neural-Prior Guarded):
        // In multi-window documents (e.g., multi-page legal/HR/medical records), a person introduced in paragraph 1
        // is often referred to by surname alone 2,000+ chars later where local 256-token window probability dips below 0.50.
        if winPreds.count > 1 {
            var knownNames = Set<String>()
            for sp in merged where sp.rawType == "PERSON" && sp.score >= 0.78 {
                let full = nsText.substring(with: NSRange(location: sp.start, length: sp.end - sp.start))
                for part in full.split(whereSeparator: { !$0.isLetter }) {
                    let word = String(part)
                    guard word.utf16.count >= 4,
                          let first = word.first, first.isUppercase,
                          !Self.nonPersonStopwords.contains(word) else { continue }
                    knownNames.insert(word)
                }
            }

            if !knownNames.isEmpty {
                // Build quick word-level PERSON probability lookup from stitched tokens
                var covered = [Bool](repeating: false, count: u16Len + 1)
                for sp in merged {
                    for p in sp.start..<min(u16Len, sp.end) { covered[p] = true }
                }

                var i = 0
                while i < stitchedStarts.count {
                    let ws = stitchedStarts[i]
                    var we = stitchedEnds[i]
                    var maxPersProb = stitchedPersonProbs[i]
                    // Group subwords belonging to the same contiguous word
                    var j = i + 1
                    while j < stitchedStarts.count && stitchedStarts[j] == we && we < u16Len && isWordCharU16(u16Units[we]) {
                        we = stitchedEnds[j]
                        if stitchedPersonProbs[j] > maxPersProb { maxPersProb = stitchedPersonProbs[j] }
                        j += 1
                    }
                    if we - ws >= 4 && ws < u16Len && !covered[ws] && maxPersProb >= 0.04 {
                        let word = nsText.substring(with: NSRange(location: ws, length: we - ws))
                        if knownNames.contains(word) {
                            merged.append(RawSpan(rawType: "PERSON", start: ws, end: we, score: max(0.55, maxPersProb)))
                            for p in ws..<min(u16Len, we) { covered[p] = true }
                        }
                    }
                    i = j
                }
                merged.sort { $0.start < $1.start }
            }
        }

        var out: [EntitySpan] = []
        out.reserveCapacity(merged.count)
        for sp in merged {
            guard let cat = Self.categoryMap[sp.rawType] else { continue }
            let sub = nsText.substring(with: NSRange(location: sp.start, length: sp.end - sp.start))
            if sp.rawType == "PERSON" {
                if ignoredTokens.contains(sub) { continue }
                // Skip TypeScript/Swift generics & function calls like `Array<string>` or `Headers()`
                if sp.end < u16Len {
                    let nextU = u16Units[sp.end]
                    if nextU == 0x3C || nextU == 0x28 || nextU == 0x5B { continue }
                }
            }
            out.append(EntitySpan(category: cat, start: sp.start, end: sp.end, text: sub, score: sp.score))
        }
        return out
    }
}
