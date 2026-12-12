/// Fixed language-code lists for each speech engine. Used by the UI
/// to build language traits and help tags.
///
/// Each list is an ordered array of ISO 639-1 codes taken from the
/// model source (WhisperKit, FluidModelCatalog).
public enum SpeechEngineLanguages {
    /// WhisperKit's 99 unique ISO 639-1 language codes (from Constants.languageCodes,
    /// minus yue/Cantonese which is not a distinct ISO 639-1 code and the model card
    /// lists 99 languages). Sorted alphabetically for deterministic output.
    public static let whisper: [String] = [
        "af", "am", "ar", "as", "az",
        "ba", "be", "bg", "bn", "bo", "br", "bs",
        "ca", "cs", "cy",
        "da", "de",
        "el", "en", "es", "et", "eu",
        "fa", "fi", "fo", "fr",
        "gl", "gu",
        "ha", "haw", "he", "hi", "hr", "ht", "hu", "hy",
        "id", "is", "it",
        "ja", "jw",
        "ka", "kk", "km", "kn", "ko",
        "la", "lb", "ln", "lo", "lt", "lv",
        "mg", "mi", "mk", "ml", "mn", "mr", "ms", "mt", "my",
        "ne", "nl", "nn", "no",
        "oc",
        "pa", "pl", "ps", "pt",
        "ro", "ru",
        "sa", "sd", "si", "sk", "sl", "sn", "so", "sq", "sr", "su", "sv", "sw",
        "ta", "te", "tg", "th", "tk", "tl", "tr", "tt",
        "uk", "ur", "uz",
        "vi",
        "yi", "yo",
        "zh"
    ]

    /// Cohere Transcribe 2.0 Nano: 14 languages (from FluidModelCatalog.cohereLanguages).
    public static let cohere: [String] = FluidModelCatalog.cohereLanguages

    /// Parakeet TDT Ultra: 25 languages (from FluidModelCatalog.parakeetLanguages).
    public static let parakeet: [String] = FluidModelCatalog.parakeetLanguages
}
