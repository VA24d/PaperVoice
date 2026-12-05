# PaperVoice

An iPhone and iPad app that turns scientific-paper PDFs into a reflowed reading view and reads them aloud with an on-device neural voice (Kokoro-82M).

Listen to [docs/kokoro-sample-r2vul.m4a](docs/kokoro-sample-r2vul.m4a) for 50 seconds of the voice reading a heading, a sentence, Equation 2 and a table row from the R2Vul paper.

## What it does

- If the PDF is an arXiv paper, the app downloads arXiv's HTML version. Tables keep their real cells and header rows, and every formula keeps its LaTeX.
- Other PDFs are converted on the device with PDFKit and Apple's Vision document reader. Page headers, footers, page numbers and the arXiv margin stamp are removed, and two-column pages are read left column first.
- Formulas are rendered with SwiftMath and spoken in words: `\mathcal{L}_{\text{SFT}}=-\frac{1}{n}\sum_{i=1}^{n}\log P(r_i^+ \mid x_i;\theta)` is read as "L sub S F T equals minus 1 over n the sum from i equals 1 to n of log P of r sub i superscript plus given x sub i, theta".
- Tables are read caption-only or row by row ("Qwen2.5-0.5 billion / R2Vul: C sharp 82.80, JavaScript 74.60, …"), set in Settings.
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
