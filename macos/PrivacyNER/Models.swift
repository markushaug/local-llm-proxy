import Foundation

struct RequestLine: Codable {
    let id: Int
    let text: String
    let engine: String?
    let includeQuasi: Bool?
}

struct EntitySpan: Codable {
    let category: String
    let start: Int
    let end: Int
    let text: String
    let score: Float?
}

struct ResponseLine: Codable {
    let id: Int
    let engine: String
    let spans: [EntitySpan]
}
