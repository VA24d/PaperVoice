# NeuralTTS

On-device text-to-speech engines for PaperVoice (`KokoroEngine` and `AppleSpeechEngine`), conforming to `SpeechEngine` from `PaperModel`.

## Package Selection: FluidAudio (`0.18.4`)

`NeuralTTS` uses [`FluidInference/FluidAudio`](https://github.com/FluidInference/FluidAudio) pinned to release `0.18.4` (published 2026-11-19).

### Why FluidAudio
- **CoreML + Apple Neural Engine (A14+ / iOS 26+)**: `KokoroAneManager` runs the Kokoro-82M 7-stage CoreML chain with RNN stages on ANE and fp32 stages (`Noise`, `Tail` iSTFT) routed to GPU on OS 26 (`aneTailGpu`) or CPU on OS 27+ (`aneTailCpu`).
- **SwiftPM & Xcode compatibility**: Builds cleanly with both `swift build` on CLI and Xcode iOS SwiftPM without requiring Metal shader compilation steps that block `mlx-swift` (`kokoro-ios`) under SwiftPM CLI.
- **Permissive licensing, no GPL eSpeak**: `FluidAudio` and its `NemoTextProcessing.xcframework` are Apache-2.0. English G2P uses a cached Misaki lexicon (`us_lexicon_cache.json`) with a CoreML BART `G2PModel` fallback instead of GPL-licensed eSpeak-ng.
- **Active maintenance**: Actively released through late 2026 (whereas `mlalma/kokoro-ios` 1.0.11 has had no commits since Jan 2026 and ships as a `.dynamic` MLX library).

### Model Artifacts (Hugging Face: `FluidInference/kokoro-82m-coreml`)
Downloaded into the app-supplied `modelDirectory` on `prepare(progress:)`:
- `kokoro-82m-coreml/ANE/`: 7 `.mlmodelc` CoreML bundles, `vocab.json`, `af_heart.bin` (~281.5 MB)
- `kokoro/`: `G2PEncoder.mlmodelc`, `G2PDecoder.mlmodelc`, `g2p_vocab.json` (~1.6 MB), plus `us_lexicon_cache.json` (~10.4 MB)
- Additional English voices (`voices/<id>.json` converted on demand, ~0.5 MB each)
- Total initial download: ~294 MB (compared to ~1.22 GB for the `ANE-v3` bucketed variant).
