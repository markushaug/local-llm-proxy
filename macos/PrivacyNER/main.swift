import Foundation
import NaturalLanguage

// MARK: - Built-in Zero-Download Apple NaturalLanguage + NSDataDetector Engine

let addressDetector = try? NSDataDetector(
    types: NSTextCheckingResult.CheckingType([.address]).rawValue
)

let ignoredTokens: Set<String> = [
    "Bearer", "Basic", "OpenAI", "Claude", "Anthropic", "Gemini", "Google",
    "Swift", "Python", "Node", "React", "Docker", "GitHub", "JSON", "YAML",
    "Mac", "macOS", "Apple", "Linux", "Windows", "True", "False", "Null",
    "Admin", "User", "System", "Assistant", "Select", "Where", "From",
    "Array", "String", "Number", "Boolean", "Object", "Promise", "Record",
    "Buffer", "Stream", "Error", "Headers", "Request", "Response", "State",
    "Token", "Markdown", "OpenCode", "Paradev", "Keychain", "CoreML",
    "Homebrew", "Vitest", "Glassgate", "Tavily", "Linear", "Notion",
    "PostHog", "Cloudflare", "Local", "Proxy", "LocalLLMProxy"
]

func runAppleNaturalLanguage(text: String, includeQuasi: Bool = false) -> [EntitySpan] {
    var spans: [EntitySpan] = []
    guard text.count >= 3 && text.count <= 32_768 else { return spans }

    let delimiterChars: Set<Character> = ["<", ">", "\"", "=", "|", "{", "}", "[", "]"]
    let taggerText = String(text.map { delimiterChars.contains($0) ? " " : $0 })
    let tagger = NLTagger(tagSchemes: [.nameType])
    tagger.string = taggerText
    let options: NLTagger.Options = [.omitPunctuation, .omitWhitespace, .joinNames]

    tagger.enumerateTags(
        in: taggerText.startIndex..<taggerText.endIndex,
        unit: .word,
        scheme: .nameType,
        options: options
    ) { tag, range in
        guard let tag else { return true }
        let nsRange = NSRange(range, in: taggerText)
        let origText = (text as NSString).substring(with: nsRange)
        let matched = origText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard matched.count >= 3, !ignoredTokens.contains(matched) else { return true }
        if matched.contains("_") || matched.contains(".") { return true }
        if matched.range(of: "[a-z][A-Z]", options: .regularExpression) != nil { return true }

        let category: String?
        switch tag {
        case .personalName:
            category = (matched.contains(" ") || matched.count >= 4) ? "person" : nil
        case .organizationName:
            category = (includeQuasi && matched.count >= 4) ? "organization" : nil
        default:
            category = nil
        }

        if let cat = category {
            spans.append(EntitySpan(
                category: cat,
                start: nsRange.location,
                end: nsRange.location + nsRange.length,
                text: matched,
                score: 0.75
            ))
        }
        return true
    }

    if let detector = addressDetector {
        let full = NSRange(text.startIndex..., in: text)
        detector.enumerateMatches(in: text, options: [], range: full) { result, _, _ in
            guard let result, result.resultType == .address,
                  let range = Range(result.range, in: text) else { return }
            let matched = String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard matched.count >= 6 else { return }
            spans.append(EntitySpan(
                category: "address",
                start: result.range.location,
                end: result.range.location + result.range.length,
                text: matched,
                score: 0.85
            ))
        }
    }

    return spans
}

// MARK: - Main Persistent JSON-Lines Worker Loop

let encoder = JSONEncoder()
let decoder = JSONDecoder()

func resolveNeuralModelDir() -> URL {
    if let custom = ProcessInfo.processInfo.environment["LLMP_NEURAL_MODEL_DIR"], !custom.isEmpty {
        return URL(fileURLWithPath: custom)
    }
    return FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".local-llm-proxy/models/pii-ane-256")
}

var cachedNeuralEngine: NeuralPIIEngine? = nil
var attemptedNeuralLoad = false

func getNeuralEngine() -> NeuralPIIEngine? {
    if let engine = cachedNeuralEngine { return engine }
    let dir = resolveNeuralModelDir()
    if !attemptedNeuralLoad || FileManager.default.fileExists(atPath: dir.appendingPathComponent("tokenizer.json").path) {
        attemptedNeuralLoad = true
        cachedNeuralEngine = NeuralPIIEngine(modelDir: dir)
    }
    return cachedNeuralEngine
}

while let rawLine = readLine(strippingNewline: true) {
    guard let data = rawLine.data(using: .utf8),
          let req = try? decoder.decode(RequestLine.self, from: data) else {
        continue
    }

    let requestedEngine = (req.engine ?? "apple").lowercased()
    let includeQuasi = req.includeQuasi ?? true

    let usedEngine: String
    let spans: [EntitySpan]

    if requestedEngine == "neural" || requestedEngine == "auto" {
        if let neural = getNeuralEngine() {
            usedEngine = "neural"
            spans = neural.detect(text: req.text, includeQuasi: includeQuasi)
        } else {
            usedEngine = "apple"
            spans = runAppleNaturalLanguage(text: req.text, includeQuasi: includeQuasi)
        }
    } else {
        usedEngine = "apple"
        spans = runAppleNaturalLanguage(text: req.text, includeQuasi: includeQuasi)
    }

    let resp = ResponseLine(id: req.id, engine: usedEngine, spans: spans)
    if let out = try? encoder.encode(resp), let str = String(data: out, encoding: .utf8) {
        print(str)
        fflush(stdout)
    }
}
