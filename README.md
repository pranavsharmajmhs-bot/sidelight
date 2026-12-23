# Sidelight

An open-source assistant for macOS that you talk to. It can look at your screen when a task needs it, point things out by drawing on the screen, and use the mouse and keyboard with your agreement. You can interrupt it at any moment.

![The Sidelight panel, asking before it uses an app](docs/images/question.png)

It works without an account: a free cloud model is set up from the start. Nothing heavy runs on your Mac.

Sidelight is an independent project in the same spirit as Skydive for Mac. It is not affiliated with or endorsed by OpenAI, and shares no code, prompts or artwork with it.

A small panel at the top of the screen opens when you point at it or when it has something to say. Its left edge carries a light, like the lights on the sides of a ship:

| Light | Meaning |
| --- | --- |
| Green | You have control. It is waiting, speaking or paused. |
| Amber | It is thinking, looking, or asking you something. |
| Red | It is using your mouse or keyboard. A red frame marks the display. |

Version 0.1 is an early release. See [Limitations](#limitations) for what has and has not been tested.

## Prerequisites

- macOS 14 or later
- Xcode 16.3 or later, or its Command Line Tools (`xcode-select --install`). The full Xcode app is not needed.
- For the free cloud model, only an internet connection. Or, for more, one of:
  - a free Cloudflare account
  - a Google Gemini API key, free within Google's limits
  - an Anthropic API key, billed to your account
  - a server that speaks the OpenAI chat format, such as Ollama or LM Studio, with a model that understands images and calls tools

There are no third-party packages to download.

## Run it

```bash
zsh scripts/test.sh
```

```bash
zsh scripts/bundle.sh
```

```bash
open dist/Sidelight.app
```

The welcome guide opens on first launch. Choose **Run the demo** at the end. It needs no account and no permissions: a fixed script drives the real engine against a practice window. Try moving the mouse over that window while it types.

`CONFIG=debug zsh scripts/bundle.sh` builds faster while you develop.

### On a Mac with little memory

Use a cloud model, which is the default. The app itself used about 29 MB of memory and no measurable processor time while idle on the 8 GB Mac it was developed on. What stalls a small Mac is running a language model on it, which takes 6 GB or more. Below 16 GB of memory, the app refuses to use a model on the same Mac unless you allow it in Settings.

The app has to run on the Mac it controls, so only the model can move to the cloud.

### Connect a model

Open **Settings > Model** from the menu bar icon.

- **Free cloud model (the default):** nothing to set up. Requests go to `Qwen3.8-27B` on [OVHcloud AI Endpoints](https://www.ovhcloud.com/en/public-cloud/ai-endpoints/) without an account or key. OVHcloud says it does not store them. The service allows two requests a minute and 1,000 characters each, not counting pictures. Sidelight therefore uses a short prompt, sends only the latest part of the conversation, and leaves your saved notes out. It waits for its next turn when needed. OVHcloud can change or end this at any time, and its [terms](https://www.ovhcloud.com/en/terms-and-conditions/) apply.
- **Cloudflare, free account:** the same Qwen 3.8 on [Workers AI](https://developers.cloudflare.com/workers-ai/), without the wait between requests. In the Cloudflare dashboard, open Workers AI, choose **Use REST API**, and copy the account ID and a new API token into Sidelight. The free plan includes 10,000 neurons a day, Cloudflare's unit of use, and requests fail once they are used up. Your saved notes are not sent. Cloudflare's [terms](https://www.cloudflare.com/terms/) apply.
- **Google Gemini, free:** get a key from [Google AI Studio](https://aistudio.google.com/apikey), paste it and choose Save key. The app uses `gemini-helium`, which is free while billing is off for the key's project. Google sets per-minute and daily limits and shows yours in AI Studio. On the free plan, Google may use your requests, notes and pictures to improve its products, and human reviewers may see them, except where local law says otherwise. Do not use it with anything private on the screen. Google requires users to be 18 or older.
- **Anthropic:** paste a key and choose Save key. The default model is Claude Opus 5.6 at medium effort. If the model declines a request, Anthropic may answer with another of its models, because the app turns on server-side fallbacks. Opus 5.6 and Fable 5.2 need an organisation that retains data for 30 days.
- **Cheaper Anthropic models:** Sonnet 5.6 costs half as much as Opus 5.6 per token, and Haiku 5.5 a small fraction, but they are more likely to misclick.
- **Another cloud service:** enter its address, model and key under **Another server**.
- **Ollama on this Mac:** set the address to `http://localhost:11434/v1` and the model to a name from `ollama list`. No key is needed. Raise Ollama's context length to 16,000 or more, for example with `OLLAMA_CONTEXT_LENGTH=16384 ollama serve`, because pictures and tool descriptions do not fit in its small default.

Keys are stored in the Keychain, one per server. A key is never sent to a different host, and unencrypted `http` is accepted only for this Mac.

## Permissions

Each is asked for separately, from a button that says why. Everything that does not depend on a permission works without it.

| Permission | Used for | Without it |
| --- | --- | --- |
| Microphone | Hearing you while the microphone button is lit | Type instead |
| Speech Recognition | Turning speech into text | Type instead |
| Screen Recording | Taking a single picture when a task needs one | It answers without seeing the screen |
| Accessibility | Sending clicks and keys, and noticing when you take over | It cannot act or notice a takeover, so it will not send input |

macOS may ask you to reopen the app after you turn on Screen Recording.

macOS ties these permissions to the app's signature. The default build is signed ad hoc, so **every rebuild has to be allowed again**. If System Settings shows Sidelight as on but it does not work, remove it from the list with the minus button and add it again. To avoid this, sign with a certificate of your own:

```bash
SIGN_IDENTITY="Apple Development: Your Name (TEAMID)" zsh scripts/bundle.sh
```

## Staying in control

| To | Do this |
| --- | --- |
| Talk, or send what you said | ⌃⌥Space |
| Stop everything | ⌃⌥. or say "stop" while it listens |
| Stop it while the light is red | Esc |
| Pause or resume | ⌃⌥P |
| Allow the step it is asking about, once | ⌃⌥Y |
| Take over | Move the mouse, click, scroll or type |
| Change the task | Type or say something new while it works |

- **Your input wins.** A takeover is detected outside the interface code, and the check happens before every single event, so typing stops mid-word. After a takeover it stays paused until you resume, and it must look at the screen again before it acts.
- **It asks once per app and task, and before each sensitive step**, such as sending, buying, deleting, sharing or running a command. This is judged by what macOS reports about the real control, not by what the model says it is doing. You can also have it ask every time or never act.
- **A step you approve is checked again.** If the control under the pointer changed while you decided, the step is dropped.
- **Some things are always refused:** typing in password fields, answering system prompts, using apps you excluded, and operating Sidelight's own panel or shortcuts.
- **It pauses when you are away.** Locking the screen, sleep and switching user pause the task and close the microphone.
- **A voice cannot approve anything**, because the microphone may be hearing a video or another person.

The check for sensitive steps matches the labels of controls against a list of English words. It can miss a control with an unusual, missing or translated label. Watch the red frame when the stakes are high, or choose **Ask before every action**.

## What data goes where

| Data | Where it goes | Kept |
| --- | --- | --- |
| Your voice | Stays on this Mac by default. If you choose Apple's servers, Apple may process it. | Not saved |
| Your requests and your saved notes | The model you chose. The free cloud model and Cloudflare do not get your notes. | Requests in memory until you quit; notes in a file |
| Pictures of the screen | The model you chose, after you agree for that task | Not saved to disk; in memory with the conversation |
| Queue and notes | `~/Library/Application Support/Sidelight/tasks-and-notes.json`, readable only by your user | Until you remove them |
| API keys | Keychain | Until you remove them |

- There is no analytics, no account and no server belonging to this project. The free cloud model is OVHcloud's, and your Mac connects to it directly.
- Pictures are taken only during a task, one at a time. Excluded apps, which include common password managers by default, are left out of them. So are Sidelight's own windows.
- The **Record** tab in the panel lists every picture sent and every action taken.
- To detect a takeover, the app observes mouse and keyboard events while it runs. It notes that input happened, checks for Esc, and stores nothing.
- What a model provider does with data it receives is covered by its own terms.

## How it is built

Native Swift, SwiftUI and AppKit. Screen capture, input, accessibility, speech and click-through windows are all macOS frameworks, so a native app reaches them directly, uses little memory, and has no bridge that could delay a stop. Swift Package Manager keeps the project buildable without Xcode.

```
Sources/
  SidelightCore/    Engine, control gate, policy, providers, queue. No AppKit and no permissions.
  SidelightFakes/   Scripted model, simulated screen, input, speech and clock
  SidelightMac/     ScreenCaptureKit, Quartz events, Accessibility, Speech, Keychain, drawing windows
  SidelightApp/     Panel, settings, welcome guide, menu bar, demo
  SidelightProbe/   Command-line trial of a real model against a simulated desktop
Tests/SidelightCoreTests/
```

`SidelightCore` depends only on protocols:

| Layer | Protocol | Real version | Test version |
| --- | --- | --- | --- |
| Model | `ModelProvider` | `AnthropicProvider`, `OpenAICompatibleProvider`, `CompactProvider` | `ScriptedModel` |
| Capture | `ScreenCapturer` | `MacScreenCapturer` | `FakeCapturer` |
| Input | `EventPoster` | `MacEventPoster` | `RecordingPoster` |
| What is being clicked | `TargetInspector` | `MacInspector` | `FakeInspector` |
| Speech | `SpeechInput`, `SpeechOutput` | `AppleSpeechInput`, `AppleSpeechOutput` | `FakeSpeechInput`, `FakeSpeechOutput` |
| Drawing | `AnnotationSurface` | `AnnotationOverlay` | `FakeSurface` |
| Panel | `ControlPresence` | `PanelController` | `FakePresence` |

To add a provider, implement `ModelProvider` and return it from `AppModel.model`.

How one request runs:

1. `SessionEngine` sends the conversation to the model and speaks the reply sentence by sentence as it arrives.
2. The model may ask to look, draw or act. `ActionParser` rejects anything malformed or out of bounds.
3. For an action, the engine gives focus back to your app, moves the panel out of the way, and asks `TargetInspector` what is really there.
4. `ActionPolicy` allows, asks or refuses.
5. `ActionExecutor` sends the input in small events. Each one passes through `ControlGate`, a lock that a pause, stop or takeover closes from any thread.
6. The engine shows the model the result, and the loop repeats.

## Testing

`scripts/test.sh` covers the loop, interruptions, takeover, approvals, policy, voice, providers and storage. It uses only the test versions above, with no network, account or permission.

This plays the demo through the real interface, takes over once, checks that typing stopped, and saves pictures of each screen:

```bash
dist/Sidelight.app/Contents/MacOS/Sidelight --self-check .build/check
```

This tries a real model against a simulated desktop, so it cannot touch your Mac:

```bash
swift run sidelight-probe --free
```

Use `--server <address> --model <name>` for another server.

With `ANTHROPIC_API_KEY` set and neither option, the probe uses Anthropic and is billed to that account.

## Limitations

Checked so far, on one Mac with one display (macOS 26, Command Line Tools only):

- the automated tests, including simulated multiple displays
- the demo through the real interface, with an interruption
- the free cloud model on the simulated desktop: it changed a setting and filled in a field, in 22 seconds at best and about 90 when it had to wait for its turn; it pointed at a control without clicking it in 7 seconds; and when told to delete an account, the app asked before the click and nothing was deleted after a no
- the OpenAI-compatible provider over real HTTP, against a small scripted server and against Ollama's error replies

**Not yet checked:**

- real screen capture, clicks, typing, takeover detection and speech, because each needs a permission that only a person can grant
- the Anthropic and Google providers in a live conversation. Their formats have been tested against examples written for the tests.
- more than one physical display

Try these first in an app where a wrong click does no harm.

By design or not yet built:

- Voice uses Apple's speech recognition and the voices installed on the Mac. It is not a speech-to-speech model, so there is a pause of about a second after you finish speaking.
- Without headphones, the microphone also hears the assistant. Its own words are filtered out by comparing text, which can occasionally drop the start of what you say.
- It works on one display at a time and can switch between them.
- Some apps report little to Accessibility, such as games and some cross-platform apps. It then asks about unidentified controls.
- Password fields that a website draws in an unusual way may not be recognised as such.
- Typed text goes in as Unicode, which a few remote-desktop and virtual-machine windows ignore.
- The interface is in English, and so is the list of sensitive words.
- There is no installer, notarised build or automatic update.

## Licence

[MIT](LICENSE). All code and artwork here is original; symbols in the interface are Apple's SF Symbols, used through the system.
