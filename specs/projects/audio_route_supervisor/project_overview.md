---
status: complete
---

# Audio Route Supervisor

## Why

Recent audio PRs share a pattern: we weren't listening for some event Apple sends (or doesn't send) — Core Audio coming back up, a sample-rate change on the same device, a config change during startup, a mic user that starts without an `IsRunning` notification. Each was fixed one at a time (#94, #129, #145/#151, #147, #109/#157), and each fix added its own listener, lifecycle, retry loop and race with `stop()` (#123, #130). It feels like whack-a-mole, which points to a design issue, not a list of bugs.

## What

Replace event-triggered reconnects with one level-triggered supervisor:

- **Anyone can poke it.** Any code — Core Audio listeners, a periodic tick, sleep/wake, an engine noticing something odd, the UI, tests — can dispatch "audio may have changed". The poke carries no meaning beyond a reason for logging. The supervisor debounces, reads the current state, and decides whether to reconnect.
- **Compare state, don't interpret events.** The supervisor reads a route snapshot (default devices, rates, formats, liveness, tap format, coreaudiod generation) and compares it with what each engine was built for, plus each engine's health (buffer flow). It reconnects only what's out of date or stalled.
- **One owner** for listener registration (self-healing across coreaudiod restarts and device changes), debounce, serialized reconnects with backoff, and `stop()` coordination.
- **Engines keep the "how"** (mic restart-in-place vs. rebuild, tap rebuild, format conversion, gap fill). The supervisor owns the "whether" and "when".
- **Users finally see failures.** The core exposes a clean, observable per-track health status (e.g. system track stalled and not recovering). The UI that consumes it is its own phase.
- Meeting detection's `AudioActivityMonitor` moves onto the same self-healing listener primitive. **Its coreaudiod-restart recovery must not be lost:** meeting detection runs whenever the app runs, including when nothing is recording, so the self-healing listener lives independently of the (per-recording) supervisor. Everything #145/#151 added keeps working: the `ServiceRestarted` listener, re-registration with backoff, launch-at-login recovery, and `md_coreaudiod_restart`.
- **No fewer reconnects than today, at first.** The event-driven code reconnected on every event, and some of those reconnects may have been fixing breakage the state comparison can't see (e.g. a HAL object recreated under the same device UID, a tap tied to the old output's IO). So events that today cause a reconnect stay structural: they mark the affected engine out of date (an epoch bump, or a forced reconnect) rather than relying on the state comparison alone. The only reduction at first comes from debouncing flaps. Dropping any structural reconnect later needs hardware evidence. Decisions are logged, so we can see what the supervisor would have skipped.
- **Health covers 'flowing but wrong', not just 'stopped'.** Beyond no-callbacks, check that delivered frames match elapsed host time at the declared rate (catches a stretched or choppy track). The all-zeros check starts as diagnostic only until hardware shows meeting apps' silence isn't exact zeros.

## Phasing (as requested)

1. Stand up the new system.
2. Port over the existing triggers and recovery paths.
3. Bring over all existing test cases (adapt as needed) so nothing is lost.
4. Improve the Manual Test App where needed.
5. UI phase consuming the health status.

## Testing requirements

- A testing plan for anything that might break (e.g. gap fill on silence, track alignment, stop during reconnect, format conversion).
- Unit tests as much as possible; good Manual Test App coverage for what needs hardware.
- If we overhaul the `ac_*` manual tests, do it in two steps: first a combined set with both new and old tests (so we don't delete a test we need), then delete the old ones. Extending the existing tests is fine if that's better. A Manual Test App rewrite is not a goal, but may be cleaner long term.

## Context

- Analysis that led here: the "list of everything that can break capture" (18 signals across the system object, default devices, our own tap/aggregate, AVAudioEngine, OS lifecycle, and no-notification failures) from the design discussion. To be carried into the functional spec.
- #157 (output-format watcher) and #109 (buffer-flow watchdog) are open and not merged; this project supersedes both.
