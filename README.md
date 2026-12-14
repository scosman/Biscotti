<div align="center">
<img width="84" height="84" alt="biscotti icon" src="https://github.com/user-attachments/assets/0739cc89-7ddf-4bc7-8c26-4b8cef881c5b" />

### Biscotti: Private Meeting Transcripts for MacOS

<a href="https://github.com/scosman/Biscotti/releases/latest/download/Biscotti.dmg">
  <img width="165" height="38" alt="Download for macOS" src="https://github.com/user-attachments/assets/a0ff77ed-d9cd-49df-9ba5-b866098d8d67" />
</a>
</div>

---

**Biscotti** is a private and free meeting recorder for macOS. It records your meetings and turns them into accurate, speaker‑labeled transcripts and summaries. No cloud. No bot joining your call. No subscription.

<div align="center">
🔒 <strong>Private</strong> runs locally on your Mac  •  🆓 <strong>Free</strong> no account, no subscription
</div>
&nbsp;
<video src="https://github.com/user-attachments/assets/959fa32c-fb33-4ee1-ac75-23682130bca5" width="400" controls></video>

## Features

- 🔒 **Private by design** — recording, transcription, and AI all run on your Mac. Your data stays local.
- 🆓 **Totally free** — no account, no subscription, no upsell.
- 🧠 **Powerful AI summaries** - automatic summaries, action items, meeting titles, and real speaker names.
- 🎯 **State-of-the-art transcription** — choose from four on-device speech models, including Cohere Transcribe (46% fewer errors than Whisper) and Parakeet (up to 16× faster). Biscotti recommends the best one for your Mac.
- 🤖 **No bots, any app** — records Zoom, Teams, Meet, FaceTime, or Slack huddles — even an in‑person conversation — without joining your call.
- 🗣️ **Speaker identification** — accurate transcripts, automatically split by speaker and tagged with speaker name. 
- 📅 **Calendar‑aware** — sees your upcoming meetings, offers to start recording.
- 📤 **Send to your notes app** — one click sends a meeting's summary and notes to Obsidian, Bear, or Apple Notes.
- 📥 **Import recordings** — drag in any audio or video file to transcribe and summarize it like a meeting.
- 🧩 **MCP** - chat with your meeting notes in apps like Claude Desktop or LM Studio.
- ⏹️ **Auto‑stop** — detects when your call ends and stops recording.
- 📖 **Custom vocabulary** — transcribe uncommon words you use, like names or jargon (Whisper and Parakeet).
- ⚡ **Fast, small, native** — launches instantly, native design, built by an ex‑Apple engineer.
- 🎤 **Voice isolation** — captures your mic and everyone else as separate, clean channels. No echo.
- 🎧 **Reliable recording** — keeps recording when you switch AirPods, headsets, mics, or speakers mid‑meeting, and warns you if a track goes silent.
- 📝 **Markdown notes** — jot notes in markdown, linked to the moment they happened.

## Biscotti vs. other notetaking apps

| | Biscotti | Other notetaking apps |
|---|:---:|:---:|
| Audio never leaves your Mac | ✅ | ❌ |
| Meeting notes stay private and local | ✅ | ❌ |
| No bot joins your meeting | ✅ | ❌ |
| Works with any app — even in person | ✅ | ❌ |
| Keeps full audio, not just summaries | ✅ | ❌ |
| Native Mac app, not Electron/web | ✅ | ❌ |
| Free, no subscription, no account | ✅ | ❌ |
| Never have to pay to read old meetings | ✅ | ❌ |
| Where your data lives | **Your Mac** | **Their Cloud** |

## How it works

1. **Record** — Biscotti captures your mic and your Mac's system audio from any meeting app (or import an existing recording).
2. **Transcribe** — on‑device speech recognition produces a speaker‑labeled transcript, powered by Apple Silicon.
3. **Understand** — local AI writes a summary, pulls out action items, and figures out who's who.

Every step happens on your Mac. Your audio and transcripts never leave your Mac.

## Requirements

- A Mac with Apple Silicon (M1 or later)
- macOS 15 (Sequoia) or later
- 16GB of RAM recommended

## Install

### Direct Download

1. Download [`Biscotti.dmg`](https://github.com/scosman/Biscotti/releases/latest/download/Biscotti.dmg).
2. Open the dmg, then copy **Biscotti.app** to your Applications folder.
3. Open Biscotti and follow the quick setup to grant permissions for microphone, system‑audio, and calendar access.

### Homebrew

If you use Homebrew, installation is easy:

1. Run `brew install biscotti`
2. Now, open Biscotti and follow the above instructions as you normally would.

## FAQ

**Is it really private?**
Yes. Recording, transcription, and AI all run locally on your Mac. There's no account, and your audio and transcripts are never uploaded. It works completely offline (after downloading models).

**Does it join my meeting as a bot?**
No. Biscotti records your Mac's audio directly, so nothing appears in the call and other participants aren't notified.

**What apps does it work with?**
Anything that plays or records audio — Zoom, Microsoft Teams, Google Meet, FaceTime, Slack, Webex — plus in‑person conversations through your microphone.

**Does it cost anything?**
No. Biscotti is free, with no subscription and no account.

**Where is my data stored?**
Locally, on your Mac.

**Which AI does it use?**
All AI runs locally on your Mac.
 - Transcription: choose from four engines. Biscotti recommends one based on your Mac, and you can change it anytime in Settings.
   - Cohere Transcribe 2.0 Nano via [FluidAudio](https://github.com/FluidInference/FluidAudio): our most accurate, with 46% fewer word errors than Whisper in our tests.
   - NVIDIA Parakeet TDT Ultra via [FluidAudio](https://github.com/FluidInference/FluidAudio): up to 16× faster than Whisper with 25% fewer errors. Supports custom vocabulary.
   - Apple Speech: built into macOS 26.
   - Whisper V3 Turbo via [WhisperKit](https://github.com/argmaxinc/argmax-oss-swift): the widest language support (99 languages). Supports custom vocabulary.
 - Speaker identification by Pyannote, run by [SpeakerKit](https://github.com/argmaxinc/argmax-oss-swift)
 - Language models by Google Gemma 4 (12B, E4B or E2B, depending on your Mac), run on [llama.cpp](https://github.com/ggml-org/llama.cpp)

**How does it know when to suggest starting/stopping recording?**
Biscotti monitors active audio apps, without listening to their audio streams. Nothing is recorded unless you click record. You can add apps to Ignored Apps in Settings to stop them triggering meeting notifications.

**Can I transcribe a recording I already have?**
Yes. Drag an audio or video file into Biscotti (or use File → Import Audio File…), and it's transcribed and summarized like any other meeting.

**Can I get my notes into other apps?**
Yes. One click sends a meeting's summary and notes to Obsidian, Bear, or Apple Notes. You can also export meetings to CSV, or connect AI apps via MCP.

**Can I connect my calendars?**
Yes. Biscotti can sync any calendars you connect to the Apple Calendar app on your Mac. Event data enables meeting start notifications, speaker identity matching, and enhances meeting summaries.

**How does speaker idenitification work?**
Four steps: 1) an AI model transcribes what you say, 2) a second AI model separates speakers by voice + generates voiceprint vectors, 3) we search for voiceprints closely matching these voiceprints in your past meetings which have speaker labels, and 4) a third model figures out who's who balancing evidence (voiceprints, user said "Hi, I'm Steve", etc). Enhanced by calendar metadata when available.

**Which languages does it support?**
It depends on the speech model: [Whisper](https://huggingface.co/openai/whisper-large-v3-turbo) supports 99 languages, Parakeet 25, and Cohere 14, all with automatic language detection. Apple Speech supports the major languages available in macOS 26. If you speak a less common language, choose Whisper. The [summary model](https://huggingface.co/google/gemma-4-12B-it) supports 35+ languages.

## Built with

On‑device speech recognition and speaker identification powered by [WhisperKit and SpeakerKit](https://github.com/argmaxinc/argmax-oss-swift) from Argmax, and [FluidAudio](https://github.com/FluidInference/FluidAudio) from Fluid Inference. Local language models run on [llama.cpp](https://github.com/ggml-org/llama.cpp).

## License

[PolyForm Perimeter License 1.0.1](/LICENSE.md)
