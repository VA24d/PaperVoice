# PaperVoice

<img src="App/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png" width="88" align="right" alt="PaperVoice app icon">

An iPhone and iPad app that turns scientific-paper PDFs into a reflowed reading view and reads them aloud with an on-device neural voice (Kokoro-82M).

Listen to [docs/kokoro-sample-r2vul.m4a](docs/kokoro-sample-r2vul.m4a) for 41 seconds of the voice reading a heading, a sentence, Equation 2 and a table row from the R2Vul paper.

## What it does

- If the PDF is an arXiv paper, the app downloads arXiv's HTML version. Tables keep their real cells and header rows, and every formula keeps its LaTeX.
- Other PDFs are converted on the device with PDFKit and Apple's Vision document reader. Page headers, footers, page numbers and the arXiv margin stamp are removed, and two-column pages are read left column first.
- Formulas are rendered with SwiftMath. By default the voice says what a formula means, in a sentence written by Apple's on-device model (Apple Intelligence). Settings can switch to reading the symbols: `\mathcal{L}_{\text{SFT}}=-\frac{1}{n}\sum_{i=1}^{n}\log P(r_i^+ \mid x_i;\theta)` becomes "L sub S F T equals minus 1 over n the sum from i equals 1 to n of log P of r sub i superscript plus given x sub i, theta". The app also reads the symbols when Apple Intelligence is off or takes longer than 4 seconds.
- Tables get a one- or two-sentence spoken summary of what they show, from the same on-device model. Settings also offer the caption only, or every row ("Qwen 2.5, 0.5 billion, R 2 Vul: C sharp 82.80, JavaScript 74.60, …"). Explanations for the next five formulas and tables are prepared while you listen.
- The reader uses 19 pt type on iPhone and 21 pt on iPad, in a centered column. Figures and tables move to just after the paragraph that first mentions them, and the voice reaches them at the same point. Each top-level section opens with a short "In short" card, and the paper with "Paper in short" (Apple Intelligence only). Tap a section heading to fold it; References and the appendix start folded. Focus mode dims everything except the paragraph being read.
- Abbreviations a paper defines are read as words: after "vulnerability detection (VD)", "VD" is read "vulnerability detection", and "RQ1" is read "research question 1". Familiar ones (LLM, GPT, API) keep their letters. Settings can turn this off.
- Speech skips citations, footnote marks, references and the appendix by default. The sentence being read is highlighted, and the app saves your position in each paper.
- Audio keeps playing in the background, with lock-screen and AirPods controls and speed from 0.75x to 2.5x.
- The library holds any number of papers, with search, sort and collections. To sync between iPhone and iPad, pick a folder in Files (an iCloud Drive folder works).

## Install on your own device

You need Xcode and a free Apple ID; no paid developer account. Steps are in [docs/deploy.md](docs/deploy.md). In short:

```bash
brew install xcodegen
DEVELOPMENT_TEAM=YOURTEAMID make device
```

A free account signs the app for 7 days. Run `make device` again to renew, or install the IPA from `make ipa` with SideStore.

## Layout

| Path | Contents |
|---|---|
| `Sources/PaperModel` | Document model and the interfaces the other modules implement |
| `Sources/ArxivImport` | arXiv HTML (LaTeXML) to `Paper` |
| `Sources/PDFImport` | On-device PDF to `Paper` |
| `Sources/SpeechScript` | `Paper` to sentences for speech, LaTeX to words |
| `Sources/NeuralTTS` | Kokoro (FluidAudio, CoreML) and Apple voice engines |
| `App/` | SwiftUI app, XcodeGen project, deploy scripts |
| `docs/spec.md` | Design spec |

## Tests

```bash
swift test --parallel
```

The PDF tests read the sample papers from `~/Downloads/david_lo_top10_papers` and skip if that folder is missing. The Kokoro model download test runs only with `PAPERVOICE_KOKORO_IT=1`.
