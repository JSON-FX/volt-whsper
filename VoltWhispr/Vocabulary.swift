import Foundation

/// Parses the user's raw custom-vocabulary text into clean terms. Terms bias
/// the speech recognizer (contextual strings) and inform cleanup. Pure so it
/// is trivially testable.
enum Vocabulary {
    static func terms(from raw: String) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for chunk in raw.split(whereSeparator: { $0 == "\n" || $0 == "," }) {
            let term = chunk.trimmingCharacters(in: .whitespaces)
            guard !term.isEmpty else { continue }
            let key = term.lowercased()
            if seen.insert(key).inserted { result.append(term) }
        }
        return result
    }
}
