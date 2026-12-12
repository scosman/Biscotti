/// Catalogue of all third-party licences for components that ship in
/// or are downloaded by the Biscotti app. Each entry references a
/// verbatim licence resource file copied from the upstream checkout or
/// fetched from the licence steward.
///
/// **Code dependencies** are covered by their `LICENSE` (and `NOTICE`,
/// when present) from the resolved SwiftPM checkouts at the pinned
/// revisions listed in `Package.resolved`.
///
/// **Models** reference the official licence text from the licence
/// steward (creativecommons.org, apache.org) when the model card
/// names a standard licence without bundling its full text.
///
/// **Excluded** (not linked into the app binary):
/// - `swift-argument-parser` — only used by `ArgmaxCLI`
///   (executable target in argmax-oss-swift), not linked by any
///   library target that ships in the app.
/// - `HighlighterSwift` — resolved as a transitive of
///   `swift-markdown-engine`'s `MarkdownEngineCodeBlocks` product,
///   but the app links only the core `MarkdownEngine` product.
/// - `SwiftMath` — resolved as a transitive of
///   `MarkdownEngineLatex`, not linked by the app.
public enum LicenceCatalog {
    // MARK: - All entries

    /// All licence entries, in display order. Code libraries first,
    /// then bundled binary dependencies, then downloaded models.
    public static let entries: [LicenceEntry] = [
        // --- Code libraries (SwiftPM checkouts) ---

        LicenceEntry(
            name: "argmax-oss-swift (WhisperKit + SpeakerKit)",
            licence: "MIT",
            copyright: "Copyright (c) 2024 argmax, inc.",
            url: "https://github.com/argmaxinc/argmax-oss-swift",
            resourceFile: "argmax-oss-swift-LICENSE.txt"
        ),
        LicenceEntry(
            name: "argmax-oss-swift \u{2014} vendored swift-transformers",
            licence: "Apache-2.0",
            copyright: "Copyright 2022 Hugging Face SAS.",
            url: "https://github.com/huggingface/swift-transformers",
            resourceFile: "argmax-oss-swift-NOTICES.txt"
        ),
        LicenceEntry(
            name: "FluidAudio",
            licence: "Apache-2.0",
            copyright: "Fluid Inference",
            url: "https://github.com/FluidInference/FluidAudio",
            resourceFile: "fluidaudio-LICENSE.txt"
        ),
        LicenceEntry(
            name: "llama.swift",
            licence: "MIT",
            copyright: "Copyright 2025 Mattt (https://mat.tt)",
            url: "https://github.com/mattt/llama.swift",
            resourceFile: "llama-swift-LICENSE.txt"
        ),
        LicenceEntry(
            name: "swift-sdk (Model Context Protocol)",
            licence: "MIT / Apache-2.0",
            copyright: "Copyright (c) 2024-2025 Model Context Protocol a Series of LF Projects, LLC.",
            url: "https://github.com/modelcontextprotocol/swift-sdk",
            resourceFile: "mcp-swift-sdk-LICENSE.txt"
        ),
        LicenceEntry(
            name: "EventSource",
            licence: "MIT",
            copyright: "Copyright 2025 Mattt (https://mat.tt)",
            url: "https://github.com/mattt/eventsource",
            resourceFile: "eventsource-LICENSE.txt"
        ),
        LicenceEntry(
            name: "swift-markdown-engine",
            licence: "Apache-2.0",
            copyright: "Copyright [2026] [Luca Chen]",
            url: "https://github.com/nodes-app/swift-markdown-engine",
            resourceFile: "swift-markdown-engine-LICENSE.txt"
        ),
        LicenceEntry(
            name: "SwiftNIO",
            licence: "Apache-2.0",
            copyright: "Copyright 2017, 2018 The SwiftNIO Project",
            url: "https://github.com/apple/swift-nio",
            resourceFile: "swift-nio-LICENSE.txt"
        ),
        LicenceEntry(
            name: "SwiftNIO \u{2014} NOTICE (bundled third-party)",
            licence: "Apache-2.0 / MIT / BSD-3-Clause",
            copyright: "Various (see NOTICE)",
            url: "https://github.com/apple/swift-nio",
            resourceFile: "swift-nio-NOTICE.txt"
        ),
        LicenceEntry(
            name: "SwiftNIO \u{2014} llhttp",
            licence: "MIT",
            copyright: "Copyright Fedor Indutny, 2018.",
            url: "https://github.com/nodejs/llhttp",
            resourceFile: "swift-nio-llhttp-LICENSE.txt"
        ),
        LicenceEntry(
            name: "SwiftLog",
            licence: "Apache-2.0",
            copyright: "Copyright 2018, 2019 The SwiftLog Project",
            url: "https://github.com/apple/swift-log",
            resourceFile: "swift-log-LICENSE.txt"
        ),
        LicenceEntry(
            name: "SwiftLog \u{2014} NOTICE",
            licence: "Apache-2.0",
            copyright: "The SwiftLog Project",
            url: "https://github.com/apple/swift-log",
            resourceFile: "swift-log-NOTICE.txt"
        ),
        LicenceEntry(
            name: "swift-atomics",
            licence: "Apache-2.0",
            copyright: "Apple Inc.",
            url: "https://github.com/apple/swift-atomics",
            resourceFile: "swift-atomics-LICENSE.txt"
        ),
        LicenceEntry(
            name: "swift-collections",
            licence: "Apache-2.0",
            copyright: "Apple Inc.",
            url: "https://github.com/apple/swift-collections",
            resourceFile: "swift-collections-LICENSE.txt"
        ),
        LicenceEntry(
            name: "swift-system",
            licence: "Apache-2.0",
            copyright: "Apple Inc.",
            url: "https://github.com/apple/swift-system",
            resourceFile: "swift-system-LICENSE.txt"
        ),

        // --- Bundled binary dependency ---

        LicenceEntry(
            name: "llama.cpp (via llama.swift xcframework)",
            licence: "MIT",
            copyright: "Copyright (c) 2023\u{2013}2026 The ggml authors",
            url: "https://github.com/ggml-org/llama.cpp",
            resourceFile: "llama-cpp-LICENSE.txt"
        ),

        // --- Models (downloaded at runtime) ---
        // Resource files are the official licence texts from the
        // licence stewards (creativecommons.org, apache.org).

        LicenceEntry(
            name: "Whisper large-v3 (OpenAI, CoreML conversion by Argmax)",
            licence: "MIT",
            copyright: "Copyright (c) 2022 OpenAI",
            url: "https://huggingface.co/argmaxinc/whisperkit-coreml",
            resourceFile: "openai-whisper-LICENSE.txt"
        ),
        LicenceEntry(
            name: "SpeakerKit Community-1 (diarization model)",
            licence: "CC-BY-4.0",
            copyright: "argmax, inc. / pyannote",
            url: "https://huggingface.co/argmaxinc/speakerkit-coreml",
            resourceFile: "CC-BY-4.0.txt"
        ),
        LicenceEntry(
            name: "Parakeet TDT Ultra (NVIDIA, via FluidAudio)",
            licence: "CC-BY-4.0",
            copyright: "NVIDIA Corporation",
            url: "https://huggingface.co/FluidInference/parakeet-ultra-coreml",
            resourceFile: "CC-BY-4.0.txt"
        ),
        LicenceEntry(
            name: "Cohere Transcribe 2.0 Nano (via FluidAudio)",
            licence: "Apache-2.0",
            copyright: "Cohere Inc.",
            url: "https://huggingface.co/FluidInference/cohere-transcribe-2.0-nano-coreml",
            resourceFile: "Apache-2.0.txt"
        ),
        LicenceEntry(
            name: "Gemma 4 (Google, via Unsloth GGUF)",
            licence: "Apache-2.0",
            copyright: "Google LLC",
            url: "https://huggingface.co/unsloth/gemma-4-12b-it-GGUF",
            resourceFile: "Apache-2.0.txt"
        )
    ]
}
