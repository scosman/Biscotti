---
status: complete
---

# Implementation Plan: Parakeet Custom Vocabulary

## Phases

- [x] Phase 1: Word builder: bare-boundary fix, documented differences, conformance test against FluidAudio `buildWordTimings` (functional spec §2; architecture §6).
- [x] Phase 2: Production booster and model store: `FluidVocabularyBooster` rewrite (windows, one token per word, gate, overlaps, `(a/b)` text rules), `FluidSTT` wiring, CTC model catalog/presence/download/progress/delete, unit tests (functional spec §3–§6; architecture §2–§4).
- [ ] Phase 3: App re-enable: `supportsCustomVocabulary`, `vocabularyEngine` fallback, model-sheet trait, alert copy, `IntelligencePrompts` sentence + local-LLM check, manual-test steps, doc/comment updates (functional spec §7, §8, §11).
- [ ] Phase 4: STTLab and eval tooling: `fluid run`/`fluid boost` on the production pipeline with diagnostics, `--gate off`, `vocab export`, eval scripts from the explore branch with production-tier scoring; parity check on 2 meetings (functional spec §9, §10.3).
- [ ] Phase 5: Validation on all 16 meetings: export real vocabularies + jargon list, run, judge, score, apply the decision rules, write `validation.md`; stop and decide with the user if a rule fails (functional spec §10).
- [ ] Phase 6: Backlog: decide each open item in `backlog.md` with the user (includes the items carried forward from fluid_v2), then close or dismiss them all.
