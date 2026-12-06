<p align="center">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/icon-dark.png">
  <img height="192" src="docs/images/icon-light.png" alt="PaperVoice app icon">
</picture>
</p>

<h1 align="center">PaperVoice</h1>

<p align="center">Research papers and books, read aloud on your iPhone and iPad.</p>

<p align="center">
<a href="docs/install.md">Install</a> ·
<a href="https://github.com/VA24d/PaperVoice/releases">Releases</a> ·
<a href="docs/kokoro-sample-r2vul.m4a">Voice sample</a> ·
<a href="docs/spec.md">Design spec</a>
</p>

---

## Features

* Opens PDFs, arXiv papers and EPUB books, and rebuilds them into a clean reading view
* Reads them with an on-device neural voice (Kokoro-82M). The text never leaves the phone
* Speaks formulas as sentences, or symbol by symbol if you prefer
* Summarises tables in a sentence or two, or reads every row
* Expands abbreviations the paper defines: after "vulnerability detection (VD)", "VD" is read as the words
* Skips citations, footnote marks, references and the appendix while reading
* Ask about this paper: answers from the paper's own text, with sources you can tap
* Highlights the sentence being read, with a focus mode and section folding
* Background audio, lock-screen and AirPods controls, speed from 0.75x to 2.5x
* A library modelled on Apple Books: covers, Continue shelf, collections, full-text search
* iPad layout with a sidebar, split view, multiple windows, drag and drop and keyboard shortcuts
* Syncs between devices through any folder in Files, such as iCloud Drive

Listen to [41 seconds of the voice](docs/kokoro-sample-r2vul.m4a) reading a heading, a sentence, an equation and a table row from the R2Vul paper.

## Installing

PaperVoice is not on the App Store. The easiest way to get it is SideStore or AltStore. Add this source:

```
https://github.com/VA24d/PaperVoice/releases/latest/download/altstore-source.json
```

Then tap **Get**. SideStore signs the app with your own Apple ID and refreshes it over Wi-Fi.

With a Mac, you can also build it yourself with a free Apple ID and keep it signed automatically:

```console
brew install xcodegen
DEVELOPMENT_TEAM=YOURTEAMID make device               # build and install over USB or Wi-Fi
DEVELOPMENT_TEAM=YOURTEAMID make auto-deploy-install  # renew the 7-day signature over Wi-Fi
```

> [!NOTE]
> A free Apple ID signs apps for 7 days. `make auto-deploy-install` adds a LaunchAgent that renews the signature, and installs new commits from `main`, whenever the phone is on the same Wi-Fi. [docs/install.md](docs/install.md) has the full steps and troubleshooting.

Requires iOS or iPadOS 26. Formula explanations, table summaries and questions use Apple Intelligence; without it the app reads formulas symbol by symbol and table rows in full.

## How it reads a paper

**arXiv papers.** If a PDF is on arXiv, the app downloads arXiv's HTML version, so tables keep their real cells and every formula keeps its LaTeX.

**Other PDFs.** PDFKit and Apple's Vision document reader convert them on the device. Page headers, footers, page numbers and the arXiv margin stamp are removed, two-column pages are read left column first, and paragraphs split by a column or page break are joined again.

**Formulas.** By default the voice says what a formula means, in a sentence from Apple's on-device model. In symbol mode, `\mathcal{L}_{\text{SFT}}=-\frac{1}{n}\sum_{i=1}^{n}\log P(r_i^+ \mid x_i;\theta)` becomes "L sub S F T equals minus 1 over n the sum from i equals 1 to n of log P of r sub i plus given x sub i, theta".

**Books.** EPUB 2 and 3 books import with cover, chapters, footnotes, tables, images and MathML; DRM-protected books are refused with a message. Long PDFs such as textbooks read in full, even when a table of contents or an "Appendixes" entry appears in the first pages.

## Building

1. Install [XcodeGen](https://github.com/yonaskolb/XcodeGen) and Xcode 26 or later.

   ```console
   brew install xcodegen
   ```

2. Generate the project and build for the simulator.

   ```console
   make project
   make sim
   ```

3. Run the package tests.

   ```console
   swift test --parallel
   ```

> [!TIP]
> The PDF tests read sample papers from `~/Downloads/david_lo_top10_papers` and skip if it is missing. Set `PAPERVOICE_KOKORO_IT=1` to run the Kokoro model download test, and `PAPERVOICE_BOOKS_DIR=/path/to/books` to run the EPUB corpus test on your own books.

| Command | What it does |
|---|---|
| `make project` | Generate `App/PaperVoice.xcodeproj` |
| `make sim` | Build for the iOS Simulator |
| `make device` | Build and install on a connected or Wi-Fi-paired device |
| `make ipa` | Build an IPA, unsigned unless `DEVELOPMENT_TEAM` is set |
| `make icon` | Regenerate the app icon from `App/scripts/render-icon.py` |

Releases are built by GitHub Actions: push a `v*` tag and `.github/workflows/release.yml` publishes `PaperVoice.ipa` and the SideStore source.

### Project layout

| Path | Contents |
|---|---|
| `Sources/PaperModel` | Document model and shared interfaces |
| `Sources/ArxivImport` | arXiv HTML (LaTeXML) to `Paper` |
| `Sources/PDFImport` | On-device PDF to `Paper`: columns, headers and footers, equations, tables, figures |
| `Sources/EPUBImport` | EPUB 2/3 to `Paper`: ZIP reader, OPF, table of contents, covers |
| `Sources/SpeechScript` | `Paper` to spoken sentences, LaTeX to words, abbreviations |
| `Sources/NeuralTTS` | Kokoro (FluidAudio, Core ML) and Apple voices |
| `Sources/PaperQA` | Chunking, BM25 retrieval, prompts and citations for questions |
| `Sources/Annotations` | Highlight anchors, search index (SQLite FTS5), Markdown export |
| `App/` | SwiftUI app, XcodeGen project, deploy, IPA, icon and release scripts |

The app icon is an Icon Composer file, `App/Resources/AppIcon.icon`, with three Liquid Glass layers. Open it in Icon Composer (Xcode > Open Developer Tool) to adjust the glass.

## License

PaperVoice is released under the [Apache License 2.0](LICENSE) with one added condition: the code, docs and other files may not be used to train or fine-tune AI models, or to build datasets for that purpose. Redistributions and derivative works must keep the [NOTICE](NOTICE) file and credit "PaperVoice by Vijay A" with a link to this repository.
