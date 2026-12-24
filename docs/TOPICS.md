# What this project covers

Story Studio turns a story or a set of pictures into localized videos on a Mac, in Swift. These are the topics
I covered in it, with links to the code.

```
story / pictures
  → scenes: a subtitle and a picture description for each
  → pictures: your own, or drawn on the Mac
  → video: camera moves, layers, transitions, subtitles, emoji, sounds
  → localization: translated text and narration
  → export: a video per language, 16:9 and 9:16
```

| Topic | What is done here | Code |
|---|---|---|
| **Video** | A renderer of its own: the camera moves to the main subject, transitions, subtitles, 1080p H.264. The preview and the export draw the same frames. | [FrameComposer], [CameraPlanner], [Timeline], [VideoExporter] |
| **Motion from a still picture** | The subject is cut out and moves a little in front of its background, without generated frames. | [SubjectMasker], [LivingPicture] |
| **Understanding pictures** | Where the eye goes (saliency), what stands in front (instance masks), what it is (classification). | [SceneAnalysis], [ObjectFinder] |
| **Generated pictures** | Image Playground, and Stable Diffusion on Core ML. | [SceneImageGenerator] |
| **Generated clips** | A picture becomes a clip with Wan 2.2 or LTX-2 on the Mac (MLX), or with Veo or Grok in the cloud. Wan takes LoRA fine-tunes. | [WanVideo], [SceneAnimator], [GeminiVideo] |
| **Language models on the device** | Gemma 4 (MLX) splits a story into scenes and turns spoken requests into edits. | [StoryWriter], [StoryScript] |
| **Quantization and memory** | 4-bit Gemma and 8-bit Wan fit a 16 GB Mac: Wan's text encoder is loaded in bfloat16, 11 GB instead of 22, the video is decoded in tiles, and a generation stops when the Mac runs critically low on memory. | [WanVideo], [MemoryGuard] |
| **Audio** | Narration with system voices, sounds and music from open libraries, sound effects made on the Mac (Stable Audio 3, MLX), one mix in which the music steps back under the voice, credits for every sound. | [Localization], [SoundSearch], [SoundGenerator], [SoundtrackMixer] |
| **Localization** | Translation on the device, then a video, subtitles and narration for every language. | [Localization], [LanguagesView] |
| **Editing by voice** | On-device dictation, a pointer on the preview, a fixed list of commands with undo. The agent can be local or in the cloud; a live conversation is an option. | [Dictation], [EditCommand], [StoryEditor], [EditAgents], [LiveVoice] |
| **Storage** | A story is a plain folder: pictures, clips, sounds and one readable `scenes.json`. | [StoryLoader], [StoryProject] |

Fine-tuning and quantizing a language model is the subject of my other project, an offline Russian–Tuvan translator:
[tyv-translation-mlx](https://github.com/Agisight/tyv-translation-mlx).

[CameraPlanner]: ../Packages/StoryEngine/Sources/StoryEngine/CameraPlanner.swift
[Dictation]: ../App/Dictation.swift
[EditAgents]: ../Packages/StoryEngine/Sources/StoryEngine/EditAgents.swift
[EditCommand]: ../Packages/StoryEngine/Sources/StoryEngine/EditCommand.swift
[FrameComposer]: ../Packages/StoryEngine/Sources/StoryEngine/FrameComposer.swift
[GeminiVideo]: ../Packages/StoryEngine/Sources/StoryEngine/GeminiVideo.swift
[LanguagesView]: ../App/LanguagesView.swift
[LiveVoice]: ../Packages/StoryEngine/Sources/StoryEngine/LiveVoice.swift
[LivingPicture]: ../Packages/StoryEngine/Sources/StoryEngine/LivingPicture.swift
[Localization]: ../Packages/StoryEngine/Sources/StoryEngine/Localization.swift
[MemoryGuard]: ../App/MemoryGuard.swift
[ObjectFinder]: ../Packages/StoryEngine/Sources/StoryEngine/ObjectFinder.swift
[SceneAnalysis]: ../Packages/StoryEngine/Sources/StoryEngine/SceneAnalysis.swift
[SceneAnimator]: ../Packages/StoryEngine/Sources/StoryEngine/SceneAnimator.swift
[SceneImageGenerator]: ../Packages/StoryEngine/Sources/StoryEngine/SceneImageGenerator.swift
[SoundSearch]: ../Packages/StoryEngine/Sources/StoryEngine/SoundSearch.swift
[SoundGenerator]: ../App/SoundGenerator.swift
[SoundtrackMixer]: ../Packages/StoryEngine/Sources/StoryEngine/SoundtrackMixer.swift
[StoryEditor]: ../Packages/StoryEngine/Sources/StoryEngine/StoryEditor.swift
[StoryLoader]: ../Packages/StoryEngine/Sources/StoryEngine/StoryLoader.swift
[StoryProject]: ../Packages/StoryEngine/Sources/StoryEngine/StoryProject.swift
[StoryScript]: ../Packages/StoryEngine/Sources/StoryEngine/StoryScript.swift
[StoryWriter]: ../App/StoryWriter.swift
[SubjectMasker]: ../Packages/StoryEngine/Sources/StoryEngine/SubjectMasker.swift
[Timeline]: ../Packages/StoryEngine/Sources/StoryEngine/Timeline.swift
[VideoExporter]: ../Packages/StoryEngine/Sources/StoryEngine/VideoExporter.swift
[WanVideo]: ../Packages/StoryEngine/Sources/StoryEngine/WanVideo.swift
