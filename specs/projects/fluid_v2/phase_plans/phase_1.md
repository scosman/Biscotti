---
status: complete
---

# Phase 1: Package, Types and Model Files

## Overview

Add the FluidAudio dependency, introduce the `fluid` engine and model component cases, replace `.all` with `required(for:)` at every call site, build the model catalog and store, wire download/presence/delete/disk-check into the engine, add CLI support, and verify the build on this Mac.

## Steps

1. **Bump `Packages/Transcription/Package.swift` to tools 6.2**, add `FluidAudio exact: "0.18.6" traits: []` dependency and product, verify `make build` / `make build-app` green (architecture 2.3).
2. **Add `SpeechEngine.fluid`** case.
3. **Add `ModelComponent.fluid`** case; delete `.all`, add `required(for:)` per architecture 3.3.
4. **Update every `.all` call site** in Transcription, BiscottiKit, XPC service, CLI, and tests to use `required(for:)` or explicit sets.
5. **Add `TranscriptionMethod` ids** (`.parakeetUltraV1`, `.parakeetV3V1`, `.fluidCurrent`), update `engine` property to route Fluid ids through `FluidModelCatalog`.
6. **Add `TranscriptionConfig.fluid()` factory**.
7. **Create `Sources/Transcription/Fluid/` directory** with:
   - `FluidModel.swift` — `FluidModel`, `FluidModelFamily`, `FluidModelCatalog` with recorded revision SHAs.
   - `FluidModelStore.swift` — directory layout, presence (with revision marker), download, delete.
   - `FluidToken.swift` — `FluidToken`, `FluidWord`, `FluidTranscript` types (pure, for later phases).
8. **Add `ModelStorage` test seam** (`overrideBase` task-local) for `FluidModelStoreTests`.
9. **Wire `.fluid` into `InProcessTranscriptionEngine`**: `ensureModelsDownloaded` (download + warm-up), `checkDiskSpace`, `componentPresent`, `deleteModels`.
10. **Wire `.fluid` into `MethodResolver`** to resolve Fluid method ids.
11. **Add CLI `--engine fluid`** with optional `--method <id>`.
12. **Update XPC decode fallback** from `.all` to `.required(for: .whisper)`.
13. **Write tests**: `FluidModelCatalogTests`, `FluidModelStoreTests`, extended `SpeechEngineTests` / `XPCProcessRequestTests`, `CLITests` for fluid engine, `MethodResolutionTests` for fluid methods.
14. **Mark `tx_*` manual tests `not-run`** per staleness rule.

## Tests

- `FluidModelCatalogTests`: ids unique, engine derivation, `fluidCurrent` in catalog, revision table populated, language lists non-empty.
- `FluidModelStoreTests`: directory layout matches expected path, presence true/false with/without revision file, delete removes directory (temp `downloadBase`).
- `SpeechEngineTests` (extended): `required(for:)` returns correct sets for all three engines; `.fluid` Codable round-trip; `FluidModelCatalog` method ids resolve to `.fluid`.
- `XPCProcessRequestTests` (extended): `XPCDownloadRequest` empty-components decode fallback uses `required(for: .whisper)`.
- `CLITests`: `--engine fluid` parses; `--engine fluid --method parakeet-ultra-v1` parses; unknown method rejects.
- `MethodResolutionTests`: Fluid method ids resolve with engine `.fluid` and sequential loading on low RAM.
