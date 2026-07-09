import Foundation

/// Parses the user's raw custom-vocabulary text into clean terms. Terms bias
/// the speech recognizer (contextual strings) and inform cleanup. Pure so it
/// is trivially testable.
enum Vocabulary {
    static func terms(from raw: String) -> [String] {
        // Split on Unicode-scalar-level newlines (not the Character/grapheme
        // view): Swift merges "\r\n" into a single extended grapheme cluster
        // that is `!=` to either "\r" or "\n" alone, so a Character-based
        // `split(whereSeparator:)` predicate would miss Windows line endings.
        // CharacterSet.newlines matches CR and LF as independent scalars, so
        // "\r\n" yields two adjacent separators (an empty term between them,
        // dropped below) rather than a stray "\r" glued to the prior term.
        let separators = CharacterSet.newlines.union(CharacterSet(charactersIn: ","))
        var seen = Set<String>()
        var result: [String] = []
        for chunk in raw.components(separatedBy: separators) {
            let term = chunk.trimmingCharacters(in: .whitespaces)
            guard !term.isEmpty else { continue }
            let key = term.lowercased()
            if seen.insert(key).inserted { result.append(term) }
        }
        return result
    }
}
