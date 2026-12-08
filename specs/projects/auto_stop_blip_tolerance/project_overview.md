---
status: draft
---

# Auto-Stop Blip Tolerance

Biscotti has a bug.

Any short blip in audio triggers the "recording will stop in 10s" countdown. And it does NOT stop the countdown if the audio connection re-establishes.

Examples include:

- In Google Meet I switch account (Gmail to work): this causes a blip as the tab reloads. The meeting recording stops.
- Changing audio devices: causes a blip in audio. The meeting recording stops even though audio re-establishes itself.

I want something more like:

- 5s before the notification appears. If the audio pipeline comes back up, no notification is seen. Blips are transparent.
- Fix the audio coming back up not stopping the countdown.
