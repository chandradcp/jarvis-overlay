import AppKit

@MainActor
final class Autocorrect {
    static let shared = Autocorrect()
    private let checker = NSSpellChecker.shared
    private static let candidateLanguages = ["id", "id_ID", "en", "en_US"]
    private static let indonesianClosedClass: Set<String> = [
        "yang", "dan", "untuk", "dengan", "ini", "itu", "tidak", "bisa", "dari", "pada",
        "atau", "juga", "sudah", "akan", "saya", "kamu", "kami", "kita", "mereka", "ada",
        "adalah", "kalau", "karena", "tetapi", "tapi", "hanya", "lebih", "sangat", "harus",
        "mau", "ingin", "seperti", "sedang", "masih", "belum", "bukan", "setelah", "sebelum",
        "kepada", "sebagai", "antara", "dalam", "oleh", "saat", "waktu", "orang", "boleh",
        "jadi", "kalo", "udah", "nggak", "gak", "aja", "dong", "sih", "nih",
    ]

    private lazy var availableSpellLanguages: [String] = {
        let installed = Set(checker.availableLanguages)
        return Self.candidateLanguages.filter { installed.contains($0) }
    }()

    private var hasIndonesianDictionary: Bool {
        availableSpellLanguages.contains { $0.hasPrefix("id") }
    }

    private init() {}

    func correctDraft(_ draft: inout String) {
        guard AppSettings.shared.autocorrectEnabled else { return }
        guard draft.last?.isWhitespace == true else { return }
        guard let last = draft.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).last else { return }
        let word = String(last)
        guard word.count >= 4 else { return }

        let languages = availableSpellLanguages
        guard !languages.isEmpty else { return }
        if languages.contains(where: { isSpelledCorrectly(word, language: $0) }) { return }

        var replacement: String?
        if hasIndonesianDictionary {
            for language in languages {
                if let guess = distance1Guess(word, language: language) {
                    replacement = guess
                    break
                }
            }
        } else {
            guard looksClearlyEnglish(word), !looksIndonesian(word) else { return }
            for language in englishLanguages {
                if let guess = distance1Guess(word, language: language) {
                    replacement = guess
                    break
                }
            }
        }
        guard let first = replacement else { return }

        let trailing = draft.reversed().prefix(while: { $0.isWhitespace || $0.isNewline }).count
        draft = String(draft.dropLast(trailing + word.count)) + first + String(draft.suffix(trailing))
    }

    /// Suffix that completes the last in-progress word. Empty if the last token is already whole.
    func completeWord(_ draft: String) -> String {
        guard let lastChar = draft.last, !lastChar.isWhitespace, !lastChar.isNewline else { return "" }
        guard let last = draft.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).last else { return "" }
        let word = String(last)
        guard word.count >= 3, word.count <= 24, word.allSatisfy(\.isLetter) else { return "" }
        let range = NSRange(location: 0, length: (word as NSString).length)
        let needle = word.lowercased()
        for language in availableSpellLanguages {
            if let completions = checker.completions(
                forPartialWordRange: range,
                in: word,
                language: language,
                inSpellDocumentWithTag: 0
            ) {
                if let match = completions.first(where: {
                    $0.lowercased().hasPrefix(needle) && $0.count > word.count && $0.split(separator: " ").count == 1
                }) {
                    return String(match.dropFirst(word.count))
                }
            }
        }
        return ""
    }

    func record(_ text: String) {
        let languages = availableSpellLanguages
        guard !languages.isEmpty else { return }
        for token in text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }) {
            let word = String(token).trimmingCharacters(in: .punctuationCharacters)
            guard word.count >= 4 else { continue }
            guard languages.allSatisfy({ !isSpelledCorrectly(word, language: $0) }) else { continue }
            checker.learnWord(word)
        }
    }

    private var englishLanguages: [String] {
        availableSpellLanguages.filter { $0.hasPrefix("en") }
    }

    private func isSpelledCorrectly(_ word: String, language: String) -> Bool {
        let misspelled = checker.checkSpelling(
            of: word,
            startingAt: 0,
            language: language,
            wrap: false,
            inSpellDocumentWithTag: 0,
            wordCount: nil
        )
        return misspelled.location == NSNotFound
    }

    private func distance1Guess(_ word: String, language: String) -> String? {
        let range = NSRange(location: 0, length: (word as NSString).length)
        guard let guesses = checker.guesses(
            forWordRange: range,
            in: word,
            language: language,
            inSpellDocumentWithTag: 0
        ),
              let first = guesses.first,
              first.lowercased() != word.lowercased(),
              GhostText.levenshtein(word.lowercased(), first.lowercased()) == 1
        else { return nil }
        return first
    }

    private func looksClearlyEnglish(_ word: String) -> Bool {
        word.allSatisfy { $0.isASCII && $0.isLetter }
    }

    private func looksIndonesian(_ word: String) -> Bool {
        let lower = word.lowercased()
        if Self.indonesianClosedClass.contains(lower) { return true }
        if word.contains(where: { !$0.isASCII && $0.isLetter }) { return true }
        let suffixes = ["nya", "kan", "lah", "kah", "pun"]
        return suffixes.contains { suffix in
            lower.count >= suffix.count + 2 && lower.hasSuffix(suffix)
        }
    }
}
