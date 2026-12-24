# Story Studio

Story or images to localized video, fully on Apple devices: SwiftUI, AVFoundation, Vision, MLX.
What it covers, topic by topic, with links to the code: [docs/TOPICS.md](docs/TOPICS.md).

**Stage 1 — video engine.** A folder of pictures plus the text of each scene becomes a 1080p MP4 in
16:9 and 9:16: the camera moves towards the main subject (Vision attention saliency), scenes are joined
with transitions, and the text is burned in as subtitles (plus an `.srt` file).

## Run

```sh
brew install xcodegen
xcodegen generate
open StoryStudio.xcodeproj
```

Then ⌘R. Open a story folder (⌘O) or drop it onto the window, scrub the preview, press **Export MP4**.
Videos go to `<story folder>/Export/`.

The app is signed to run on this Mac only, so macOS asks for the microphone and the Keychain again after every
build. To make it remember, create `Local.xcconfig` next to `project.yml` with your team and run `xcodegen generate`:

```
DEVELOPMENT_TEAM = ABCDE12345
CODE_SIGN_IDENTITY = Apple Development
```

From the terminal, without the app:

```sh
cd Packages/StoryEngine
swift run storyrender ~/Stories/MyStory
swift test
```

## In the app

- **Framing** (right panel, toolbar ✂︎): pick a scene, choose 16:9 or 9:16, drag the *Start* and *End*
  frames of the camera move over the picture. Everything that will be cut off is dimmed.
  *Automatic* returns to the Vision framing.
- **Timeline** under the preview: scenes on two lanes (overlaps are the transitions), subtitle cues,
  a draggable playhead, play/pause, zoom. Drag the right edge of a scene to change its length.
- **Animate a picture** (under each picture in the list): write what should happen, optionally
  *End on next picture*, press **Generate**. The clip appears right under the picture and, with
  *Use in video*, replaces the still in the preview and the export (framing still applies).
  Clips are saved to `<story folder>/Clips/` and remembered in `scenes.json`.

- **Draw pictures** (under each scene): **Draw** makes several variants from the scene text; they
  appear one by one in a strip, click one to use it. The original picture stays first in the strip.
  The ✦ button opens the Image Playground sheet to try ideas by hand.
  **Add Scene** (toolbar or right-click) adds a scene with only text and a stand-in card;
  **Draw Missing Pictures** draws all of them in one go. Pictures go to `<story folder>/Generated/`.

- **New Story from Text** (⌘N): paste a story in any language. Gemma 4 E4B (4-bit) runs on the Mac
  through MLX ([mlx-swift-lm](https://github.com/ml-explore/mlx-swift-lm)) and splits it into scenes:
  a subtitle in the story's language and an English picture description for each. A new story folder
  is written to `~/Documents/Story Studio/` with stand-in pictures; **Draw Missing Pictures** draws them.
  The model (about 4 GB) downloads once into `~/.cache/huggingface`. On the first build Xcode asks to
  *Trust & Enable* the `MLXHuggingFace` macros.
- **Each scene** has two tabs: **Picture** (draw, pick, describe what to draw) and **Motion**
  (Living picture or an animated clip). A scene's problems show inside the scene.
- **Languages…** (above the preview): tick the languages to export. Apple Translate fills the
  translations on the Mac (macOS 26; the language pair must be downloaded in System Settings →
  General → Language & Region → Translation Languages); every line can be corrected by hand.
  The preview can show any language. **Narration** reads each scene with the best installed system
  voice; scenes stretch to fit it. Export writes `<title>_16x9_de.mp4` (and `.srt`) per language.

- **Sounds** (🔈 next to *Scene N*): a popover with the scene's sounds and a search over
  [Freesound](https://freesound.org/docs/api/) and [Openverse](https://api.openverse.org/v1/) (Jamendo,
  Wikimedia Commons and others). The search starts from the scene's picture description, waits until you
  stop typing, remembers answers, backs off when a library says "too many requests", and when a phrase
  finds nothing tries shorter ones ("heavy rain on the old window" → "rain window" → "rain").
  Listen with ▶, **Add** downloads the sound into `<story folder>/Sounds/`. Each sound has a volume,
  *repeat until the scene ends* and a start delay. **Music…** (above the preview) does the same for one
  music track under the whole story: it loops, fades in and out and gets quieter while the narrator speaks.
  Only CC0, Public Domain and CC BY sounds are shown. Export mixes everything with AVFoundation and writes
  `<title>_credits.txt` with every author, link and licence (CC BY needs the credit: put it in the video
  description). Freesound needs a free API key: Settings → Sounds → *Apply for API key*.
  **Make this sound** (Effects tab) and **Make this music** (Music tab) turn the words in the search field
  into a new sound effect (3–20 s) or music (15–60 s) on this Mac with Stable Audio 3 Small
  ([SFX](https://huggingface.co/mlx-community/stable-audio-3-small-sfx),
  [Music](https://huggingface.co/mlx-community/stable-audio-3-small-music)) through MLX
  ([mlx-audio-swift](https://github.com/Blaizzy/mlx-audio-swift)). Each model (3.5 GB) downloads once,
  after you confirm; Settings → Sounds can remove them. Music can also come from Google's
  [Lyria](https://ai.google.dev/gemini-api/docs/music-generation) with your Gemini API key
  ($0.04 for a 30 s clip, $0.08 for a full song): it is off until turned on in Settings → Sounds, and the
  app asks before every paid track. Stable Audio's
  [Community License](https://stability.ai/community-license-agreement) is free under 1 million dollars of
  yearly revenue, and the sounds belong to you.

- **Emoji** (**Emoji…** above the preview): click an emoji to put it in the middle of the scene under the
  playhead, or drag it onto the preview. *All Emoji…* opens the Mac's Character Viewer (⌃⌘Space): every
  Apple Color Emoji can be dragged onto the preview. On the preview drag an emoji to move it, drag its corner
  (or pinch on the trackpad) to resize, rotate with two fingers; ⌥-drag moves its whole path. Every change
  goes to the **point at the playhead**, or adds a point there: move the playhead, drag, and the emoji
  travels from point to point. The right panel lists the scene's emoji, the selected one's position, size,
  rotation and opacity at the playhead, its points (*Start*, the points between, *End*, each with its time)
  and how it moves between them (*Smooth path*, *Stop at points*, *Linear*). *Ready-made Motion* has Pop in,
  Bounce, Float across, Spin and Fade in and out. Emoji are drawn by the same `FrameComposer` into the
  preview and every exported frame, and belong to their scene: they leave with it in a transition.

- **Voice** (**Voice** above the preview, or ⌘K to speak at once): a floating bar with a microphone, and a pointer
  over the preview. Click an object or an emoji, or draw a frame around something, then say what to change:
  "make this bigger", "камеру сюда", "add rain here", "translate to German". A pause ends the phrase; the same
  request can be typed. What the agent can do is a fixed list (`EditCommand`): scene text, camera, living picture,
  scene length, transitions, emoji, sounds and music, translation, moving around the story. Every request is one
  step of its own undo (the ↶ button, ⌥⌘Z, or just say "undo" / "отмени"), and what you changed by hand since stays.
  Drag the bar aside when it covers something; **Point** off gives the preview back to dragging emoji.

### Voice agents (Settings → Voice)

Speech is recognized on the Mac by Apple's dictation model (macOS 26; Russian and many other languages, each
downloads once). The text, not the sound, then goes to the chosen agent:

| Agent | Where | Cost | Notes |
|---|---|---|---|
| Gemma 4 E4B (MLX), the default | this Mac | free | offline; the model of *New Story from Text*, about 4 GB once |
| ChatGPT | cloud | your ChatGPT plan | **Continue with ChatGPT** in Settings ([Sign in with ChatGPT](https://developers.openai.com/siwc)); tokens stay in the Keychain |
| OpenAI API | cloud | API key, far below a cent per edit | |
| Gemini API | cloud | API key, has a free tier | a Gemini subscription doesn't cover other apps |

Cloud agents get the request, the scene texts and the names of emoji and sounds, never the pictures.

**Live conversation** is off until you switch it on there: a **Live** button appears next to the microphone, you talk
freely, the agent answers aloud and edits meanwhile. It works through OpenAI Realtime or Gemini Live with your API key;
the sound of your voice goes to the provider, every minute costs money, and a minute of silence ends the conversation.

### Picture generators (Settings → Pictures)

| Generator | Where | Cost | Notes |
|---|---|---|---|
| Image Playground (`ImageCreator`) | this Mac, Apple Intelligence | free | animation / illustration / sketch styles; app must be in front; English text works best |
| Stable Diffusion on Core ML ([apple/ml-stable-diffusion](https://github.com/apple/ml-stable-diffusion)) | this Mac | free | any style; model loads once per scene, all variants in one run |

*Style for the whole story* (e.g. `watercolor, soft morning light`) is added to every scene so the
pictures look like one book.

Set up Core ML Stable Diffusion once (about 2.5 GB):

```sh
cd ~
git clone https://github.com/apple/ml-stable-diffusion
cd ml-stable-diffusion
swift build -c release --product StableDiffusionSample
mkdir -p ~/models
git lfs install
git clone https://huggingface.co/apple/coreml-stable-diffusion-2-1-base-palettized ~/models/coreml-stable-diffusion-2-1-base-palettized
cd ~/models/coreml-stable-diffusion-2-1-base-palettized
ls *.zip 2>/dev/null && unzip -o "$(ls *original*compiled*.zip | head -1)"
find ~/models/coreml-stable-diffusion-2-1-base-palettized -name TextEncoder.mlmodelc
```

The folder that `find` prints (without `TextEncoder.mlmodelc`) is the **Model folder** in Settings;
the app's default is `~/models/coreml-stable-diffusion-2-1-base-palettized/original/compiled`.
Check it works:

```sh
~/ml-stable-diffusion/.build/release/StableDiffusionSample "a red fox on a frozen river, watercolor" --resource-path <model folder> --output-path /tmp --compute-units cpuAndGPU
```

### Image-to-video generators (Settings → Animation)

- **On this Mac, light (Wan2.2 5B)** — recommended for 16 GB Macs. **Install…** downloads
  Anes1032/Wan2.2-TI2V-5B-mlx-q8, a copy already converted with mlx-video (8-bit transformer, ~18 GB,
  11 GB of it the UMT5 text encoder), so nothing is converted locally and no original is downloaded.
  `WanModelInstaller(useReady: false)` keeps the old route (original + 4-bit conversion, ~1.6× disk). Window → Models (⇧⌘M) lists every downloaded model with its size.
- **On this Mac, heavy (LTX-2 19B)** — the Lightricks/LTX-2 repo is ~314 GB; only for big Macs.
- **Grok Imagine** — cloud, paid. Key from console.x.ai; the key's "team" (your API account) needs
  credits under Billing. A SuperGrok / X Premium subscription does not pay for the API.
- **Veo 3.1 (Gemini)** — cloud, paid from ~$0.05/s (Lite). Key from aistudio.google.com/apikey with
  billing on; no free tier for video. 4/6/8 s clips, start and end frame.

| Generator | Where | Start frame | End frame |
|---|---|---|---|
| [mlx-video](https://github.com/Blaizzy/mlx-video), LTX-2 | this Mac, MLX | ✓ | ✓ |
| [Grok Imagine](https://docs.x.ai/docs/guides/video-generations) (xAI API) | cloud | ✓ | — |
| [Veo 3.1](https://ai.google.dev/gemini-api/docs/veo) (Gemini API) | cloud | ✓ | ✓ |

Easiest: **Settings → Animation → Install…** (or just press **Generate**: the app offers to set it up,
explains each step and shows progress). It finds Python 3.10–3.13 (or installs 3.12 with Homebrew),
makes a private environment in `~/Library/Application Support/StoryStudio/mlx-video` and installs
mlx-video there. Delete that folder to remove it.

Or install it by hand (Python 3.12):

```sh
cd ~/story-studio
python3.12 -m venv .venv
.venv/bin/pip install git+https://github.com/Blaizzy/mlx-video.git
.venv/bin/mlx_video.ltx_2.generate --prompt "the cat slowly turns its head" --image ~/Stories/MyStory/01.jpg --num-frames 33 --width 512 --height 320 --output-path /tmp/test.mp4
```

The app's default script path is `~/story-studio/.venv/bin/mlx_video.ltx_2.generate`. LTX-2 is heavy:
on a 16 GB Mac use 512–768 px and short clips, or switch to Grok Imagine.

## Story folder

Simplest: pictures and texts with matching names.

```
MyStory/
  01.jpg   01.txt
  02.jpg   02.txt
  03.png   03.txt
```

Or pictures plus one `story.txt`, one paragraph per picture (paragraphs separated by an empty line).

Or `scenes.json` with full control (the app's **Save scenes.json** writes this file):

```json
{
  "title": "The Fallen Star",
  "scenes": [
    { "image": "01.jpg", "text": "Once upon a time there was a cat who loved the stars." },
    { "image": "02.jpg", "text": "One night a star fell into the garden.", "duration": 6, "transition": "fade-black", "camera": "out" }
  ]
}
```

- `duration` — seconds; by default it follows the text length (15 characters per second, at least 3.5 s).
- `transition` into the scene — `crossfade`, `fade-black`, `push`, `cut`.
- `camera` — `in` (push in to the subject) or `out` (pull out); by default scenes alternate.
- `framing` — per format (`"16x9"`, `"9x16"`): `start` and `end` crops as `[x, y, width, height]`,
  0…1 of the picture, origin bottom-left. Written by the framing editor.
- `prompt`, `endImage`, `clip`, `clipDuration`, `useClip` — the picture's animation.
- `variants` — drawn pictures to choose from; `placeholder` — the scene still has a stand-in card.
- `stickers` — emoji over the scene: `{ "emoji": "🦊", "curve": "ease", "keys": [{ "t": 0, "x": 0.2, "y": 0.3,
  "size": 0.25 }, { "t": 1, "x": 0.8, "y": 0.6, "size": 0.4, "rotation": 30, "opacity": 0.5 }] }`. `t` is 0…1 of
  the scene (so the motion stretches with the scene), `x`/`y` 0…1 of the frame from the bottom-left, `size` a
  fraction of the frame's shorter side, `rotation` degrees clockwise; `curve` is `smooth` (default), `ease` or `linear`.

## How it works

```
folder ──StoryLoader──▶ StoryProject
       ──StoryRenderer.prepare──▶ PreparedScene (decoded image + Vision focus rect)
       ──Timeline──▶ scene start/end with overlaps for transitions, subtitle cues
       ──FrameComposer──▶ CIImage for any time t (Ken Burns crop, transition, subtitle)
       ──VideoExporter──▶ AVAssetWriter, H.264 High, Rec. 709, 1920×1080 / 1080×1920
```

| Layer | File |
|---|---|
| Folder / `scenes.json` | `Packages/StoryEngine/Sources/StoryEngine/StoryLoader.swift` |
| Vision saliency | `SceneAnalysis.swift` (`VNGenerateAttentionBasedSaliencyImageRequest`) |
| Camera move | `CameraPlanner.swift` |
| Timing and subtitle cues | `Timeline.swift`, `Subtitles.swift` (`NLTokenizer`, Core Text) |
| Frame composition | `FrameComposer.swift` (Core Image, `CIDissolveTransition`) |
| Emoji and their points | `Stickers.swift` (Core Text with Apple Color Emoji, keyframes) |
| Voice edits | `EditCommand.swift` (what an agent may do), `EditContext.swift` (what it's told), `StoryEditor.swift` (makes the edits, undo), `ObjectFinder.swift` (Vision: the object under a click) |
| Voice agents | `EditAgents.swift` (OpenAI, Gemini), `ChatGPTSignIn.swift`, `LiveVoice.swift`; Gemma in `App/StoryWriter.swift` |
| MP4 writing | `VideoExporter.swift` (`AVAssetWriterInputPixelBufferAdaptor`) |
| Generated clips | `ClipFrames.swift` (`AVAssetReader`), `SceneAnimator.swift` (mlx-video, xAI) |
| App | `App/` (SwiftUI, macOS 15.4+) |

The same `FrameComposer` draws the preview in the app and every exported frame, so what you see is
what you get.

## Roadmap

Done: story → scenes (MLX), localization (Translation framework,
speech). Next: asset extraction (Vision instance masks per character), richer voices (mlx-audio),
MLX image generation.
