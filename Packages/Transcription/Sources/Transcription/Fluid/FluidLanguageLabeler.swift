import Foundation
import NaturalLanguage

/// Detects the language of transcribed text using `NLLanguageRecognizer`,
/// constrained to the model's known languages.
///
/// Pure (the recogniser is injected via a closure for testing).
/// Specified in `fluid_engine.md` §8, implemented in phase 2.
public enum FluidLanguageLabeler {
    /// Minimum confidence to accept a language detection result.
    public static let minimumConfidence = 0.6

    /// Type for the injected guesser: returns ranked (code, probability) pairs.
    public typealias Guesser = (String, [String]) -> [(code: String, p: Double)]

    /// Detect the language of `text`, constrained to `allowed` codes.
    ///
    /// Returns a BCP-47 language code (e.g. "en") and optional confidence,
    /// or `("unknown", nil)` when detection is not confident.
    public static func label(
        text: String,
        allowed: [String],
        guesser: Guesser = nlGuess
    ) -> (code: String, confidence: Double?) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ("unknown", nil) }

        let hypotheses = guesser(trimmed, allowed)
        guard let top = hypotheses.first, top.p >= minimumConfidence else {
            return ("unknown", nil)
        }
        return (normalize(top.code), top.p)
    }

    // MARK: - Default guesser (NLLanguageRecognizer)

    /// Production guesser using `NLLanguageRecognizer`.
    public static func nlGuess(
        _ text: String, _ allowed: [String]
    ) -> [(code: String, p: Double)] {
        let recognizer = NLLanguageRecognizer()
        let constraints = allowed.compactMap { NLLanguage(rawValue: $0) }
        if !constraints.isEmpty {
            recognizer.languageConstraints = constraints
        }
        // Use the first 20,000 characters (long texts don't improve accuracy).
        let prefix = String(text.prefix(20000))
        recognizer.processString(prefix)

        return recognizer.languageHypotheses(withMaximum: 2).map { lang, prob in
            (code: lang.rawValue, p: prob)
        }.sorted { $0.p > $1.p }
    }

    // MARK: - Private

    /// Normalize NLLanguage codes to plain ISO 639-1 (e.g. "zh-Hans" → "zh").
    private static func normalize(_ code: String) -> String {
        if code.hasPrefix("zh") { return "zh" }
        // NLLanguage codes are typically already ISO 639-1, but strip
        // any subtag (e.g. region) for consistency.
        return String(code.prefix(while: { $0 != "-" }))
    }
}
