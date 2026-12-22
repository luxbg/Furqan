# Furqan

A macOS and iOS app for practising Quran recitation against the Madinah mushaf.

Furqan shows the mushaf with its words hidden. As you recite, it listens through the microphone, reveals each word you read correctly and marks mistakes in place. Speech recognition runs on your device.

<p align="center">
  <a href="https://cdn.jsdelivr.net/gh/luxbg/Furqan@main/docs/media/furqan.mp4"><img src="docs/media/furqan.gif" width="320" alt="Furqan film: Quran words float in space, turn to gold dust and form Al-Hajj 22:73 as it is recited, shake when the reciter stumbles, then land on the app's mushaf page"></a>
  <br>
  <a href="https://cdn.jsdelivr.net/gh/luxbg/Furqan@main/docs/media/furqan.mp4">Watch with sound</a> (54 s)
</p>

**Speech model:** [Luxbg/quran-turbo-streaming-lora](https://huggingface.co/Luxbg/quran-turbo-streaming-lora) on Hugging Face, a streaming Whisper large-v3-turbo for Quran recitation.

## Features

- **Live recitation tracking:** it finds where you started, then follows word by word, including tashkeel, pauses and repeats.
- **Strictness levels:** wait on a wrong word, or mark it and move on.
- **Mistake feedback:** sounds and haptics, reveal hints, and "I said it right" corrections.
- **Mushaf pages:** all 604, with surah headers and page frames.
- **Session history:** replay recordings, review mistakes word by word and by verse, see your progress.
- **English and Arabic** interface with full right-to-left layout, independent of the system language.

## Requirements

- macOS 14 or later, or iOS 17 or later
- Xcode, CMake and [Git LFS](https://git-lfs.com) (for the test recordings)

## Building

**The speech model is not included in this repository.** Without it the app opens, but you can't start a recitation session. Download [`ggml-quran-stream-24900-q5_1.bin`](https://huggingface.co/Luxbg/quran-turbo-streaming-lora/blob/main/ggml/ggml-quran-stream-24900-q5_1.bin) (624 MB, CC BY-NC 4.0) from Hugging Face and save it as `Quran/Resources/ggml-quran-ep3-q5_1.bin`. It is an earlier checkpoint than the one the app is developed with, so results can differ.

Build the native library (a patched [whisper.cpp](https://github.com/ggml-org/whisper.cpp)):

```bash
scripts/build_whisper.sh
```

Then build the app:

```bash
xcodebuild -project Quran.xcodeproj -scheme Quran -configuration Debug -destination 'platform=macOS' -derivedDataPath build build
```

For iOS, run `scripts/build_whisper_ios.sh` and pick an iOS destination in Xcode. `scripts/build_coreml_encoder.sh` optionally builds a Core ML encoder for iPhone (needs [uv](https://docs.astral.sh/uv/)).

To sign the app yourself, set your own development team and bundle identifier in Xcode.

## Tests

```bash
xcodebuild test -project Quran.xcodeproj -scheme Quran -destination 'platform=macOS'
```

See [docs/testing.md](docs/testing.md).

## How it works

Audio goes through a streaming speech recogniser, and a deterministic tracker matches its words against the Quran text. The matching rules and design reasoning are in [docs/tracking-engine.md](docs/tracking-engine.md).

## Layout

```
Quran/          App source
  ASR/          Streaming speech recognition
  Audio/        Microphone capture and recording
  Tracking/     Word tracker and silence detection
  Recitation/   Session orchestration
  Reading/      Mushaf page rendering
  History/      Saved sessions, playback, statistics
  Settings/     Preferences
  Data/         SQLite access and Arabic normalisation
QuranTests/     Unit and end-to-end tests
MushafPages/    Page SVGs (word text and positions)
scripts/        Library builds, database and page-art generators, ASR research tools
```

## Credits

- Quran text: [Tanzil Project](https://tanzil.net), CC BY 3.0
- Surah and juz data: [Quranic Universal Library](https://qul.tarteel.ai) by Tarteel
- Font: Uthmanic Hafs, King Fahd Glorious Quran Printing Complex
- Recognition runtime: [whisper.cpp](https://github.com/ggml-org/whisper.cpp), MIT
- Film recitation: Al-Hajj 22:73-74, [Masjid al-Haram Taraweeh 1446](https://www.youtube.com/watch?v=PWtqVSvKcG4); opening voices from [EveryAyah](https://everyayah.com)
- Film sounds, cut and mixed, [CC BY](https://creativecommons.org/licenses/by/3.0/): [whooshes](https://www.youtube.com/watch?v=wGtVregUEQQ) by Your Photography Playlist, [wind](https://www.youtube.com/watch?v=iwdK6MtwXGk) and [thud](https://www.youtube.com/watch?v=FIcf2GJakRs) by Free Sounds Library, [gust](https://www.youtube.com/watch?v=OUc91WSh-_w) by Stock Media

## License

No license has been selected yet, so all rights are reserved. Third-party material above keeps its own terms.
