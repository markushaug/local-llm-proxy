import Foundation
import NaturalLanguage

// Fast persistent on-device Apple NaturalLanguage + NSDataDetector stdio worker.
// Reads one JSON line `{"id":1,"text":"..."}` on stdin and writes detected
// personalName, organizationName, and street address spans on stdout in ~0.6ms.

struct RequestLine: Codable {
    let id: Int
    let text: String
}

struct EntitySpan: Codable {
    let category: String
    let start: Int
    let end: Int
    let text: String
}

struct ResponseLine: Codable {
    let id: Int
    let spans: [EntitySpan]
}

let addressDetector = try? NSDataDetector(
    types: NSTextCheckingResult.CheckingType([.address]).rawValue
)

let encoder = JSONEncoder()
let decoder = JSONDecoder()

// Common code / tech tokens that NLTagger can occasionally capitalize as names
let ignoredTokens: Set<String> = [
    "Bearer", "Basic", "OpenAI", "Claude", "Anthropic", "Gemini", "Google",
    "Swift", "Python", "Node", "React", "Docker", "GitHub", "JSON", "YAML",
    "Mac", "macOS", "Apple", "Linux", "Windows", "True", "False", "Null",
    "Admin", "User", "System", "Assistant", "Select", "Where", "From"
]

while let rawLine = readLine(strippingNewline: true) {
    guard let data = rawLine.data(using: .utf8),
          let req = try? decoder.decode(RequestLine.self, from: data) else {
        continue
    }

    let text = req.text
    var spans: [EntitySpan] = []

    if text.count >= 3 && text.count <= 32_768 {
        // Replace `<` and `>` 1:1 with spaces so NLTagger doesn't treat `Name <email@domain>` as an HTML tag
        let taggerText = text
            .replacingOccurrences(of: "<", with: " ")
            .replacingOccurrences(of: ">", with: " ")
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
            // Skip code identifiers (`camelCase`, `snake_case`, `foo.bar`)
            if matched.contains("_") || matched.contains(".") { return true }
            if matched.range(of: "[a-z][A-Z]", options: .regularExpression) != nil { return true }

            let category: String?
            switch tag {
            case .personalName:
                category = (matched.contains(" ") || matched.count >= 4) ? "person" : nil
            case .organizationName:
                category = matched.count >= 4 ? "organization" : nil
            default:
                category = nil
            }

            if let cat = category {
                spans.append(EntitySpan(
                    category: cat,
                    start: nsRange.location,
                    end: nsRange.location + nsRange.length,
                    text: matched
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
                    text: matched
                ))
            }
        }
    }

    let resp = ResponseLine(id: req.id, spans: spans)
    if let out = try? encoder.encode(resp), let str = String(data: out, encoding: .utf8) {
        print(str)
        fflush(stdout)
    }
}
