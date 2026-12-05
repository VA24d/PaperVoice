# PaperVoice — design spec (2026-12-05)

Native iPhone/iPad app (iOS/iPadOS 26+, A14 or newer) that turns scientific-paper PDFs into a clean,
reflowed reading view and reads them aloud with an on-device neural voice. Personal use, sideloaded with a
free Apple ID (no paid developer account).

Sample papers: `/Users/va/Downloads/david_lo_top10_papers/**.pdf` (10 arXiv papers, 2-column, numbered
equations, booktabs tables, footnotes, arXiv margin stamp). arXiv IDs are in the filenames, e.g.
`10_R2Vul_RLAIF_Distillation_2504.04699.pdf` → `2504.04699`.

## Must-haves
- Tables kept as real tables (cells, header rows, spans, notes), formulas kept as formulas (LaTeX), both in
  the reader and in speech.
- Never show or speak page headers/footers, page numbers, running titles, arXiv margin stamp, line numbers.
- Footnotes pulled out of the text flow (tap to show; optional speech).
- Speech: skip `[12]` / `(Smith et al., 2021)` citations, skip references/appendix by default, verbalize
  formulas ("L sub ORPO equals ..."), tables = caption or row by row, sentence highlight + auto-scroll,
  background audio, lock-screen/AirPods controls, speed 0.75–2.5x, resume position per paper.
- Offline after import.

## Layout
```
Package.swift                 SwiftPM package "PaperCore" (logic, testable with `swift test`)
Sources/PaperModel/           shared model + contracts (Paper.swift, Contracts.swift)  — owned by lead
Sources/ArxivImport/          arXiv HTML (LaTeXML) → Paper
Sources/PDFImport/            on-device PDF → Paper (PDFKit + Vision)
Sources/SpeechScript/         Paper → [Utterance]; LaTeX → speech; text normalization
Sources/NeuralTTS/            SpeechEngine implementations: Kokoro (neural) + Apple voices
Tests/<Target>Tests/          swift-testing tests per target
App/                          iOS app (XcodeGen project.yml, SwiftUI), deploy scripts
docs/                         this spec, deploy guide
```

## Public API contract (all parallel work codes against this)
Types in `Sources/PaperModel/*.swift` are the contract. Do not change them without the lead; if you need a
change, write it in your final report instead.

- `ArxivImport`:
  - `public struct ArxivImporter: PaperImporter { public init(session: URLSession = .shared) }`
  - `public static func detectArxivID(pdfURL: URL) -> String?` — from filename, PDF metadata, or page-1 text
    (`arXiv:2504.04699v2`). Returns bare id without version.
  - `public func importPaper(arxivID: String, assetsDir: URL) async throws -> Paper`
  - `importPaper(pdfURL:assetsDir:)` = detect id, else throw `ImportError.notArxiv`.
  - `public static func parse(html: String, baseURL: URL, arxivID: String) throws -> Paper` (pure, no network;
    image paths left as absolute URLs in this function). `importPaper` then downloads images into
    `assetsDir/img/` and rewrites paths to relative.
- `PDFImport`:
  - `public struct PDFImporter: PaperImporter { public init() }`
- `SpeechScript`:
  - `public struct SpeechScriptBuilder { public init(settings: SpeechSettings, verbalizer: MathVerbalizer? = nil) }`
  - `public func build(paper: Paper) async -> [Utterance]`
  - `public enum LatexSpeech { public static func verbalize(_ latex: String) -> String }`
  - `public enum TextNormalizer { public static func normalize(_ text: String) -> String }`
- `NeuralTTS`:
  - `public final class KokoroEngine: SpeechEngine { public init(modelDirectory: URL) }`
  - `public final class AppleSpeechEngine: SpeechEngine { public init() }`
- App (`App/Sources/`): `LibraryStore`, `PlaybackController`, `FoundationModelsMathVerbalizer: MathVerbalizer`,
  SwiftUI views. Import order: ArxivImporter, fall back to PDFImporter on any error.

## Library (multiple documents)
- Any number of papers stored on device; each in its own folder (below).
- Import several PDFs at once (multi-select in Files picker, or repeated share-sheet "Open in"); imports run as
  a queue with per-item status; one failure does not stop the rest.
- Library list/grid: title, authors, arXiv id, reading progress bar, last opened. Search (title/author/text),
  sort (recently opened / added / title), swipe to delete, re-import.
- Collections (simple tags, e.g. "Testing", "Security"); a paper can be in several. Stored in
  `Documents/Papers/library.json` (`{collections: [{id, name, paperIDs}]}`).
- Continue-listening row: last paper + resume position.

## Sync between iPhone and iPad (via Files, no iCloud entitlement)
- Settings → "Sync folder": user picks a folder once with the Files folder picker (any location, e.g. a folder
  in their iCloud Drive, or On My iPhone). App keeps a security-scoped bookmark to it.
- Each paper is mirrored there as a folder `<sanitized title> — <uuid8>.papervoice/` containing `paper.json`,
  `original.pdf`, `img/`, `progress.json`. Collections mirrored as `library.json`.
- Sync runs on app launch, on return to foreground, after import/delete, and on pull-to-refresh in the library:
  - paper in folder, not local → copy in (no re-conversion needed);
  - local, not in folder → copy out;
  - both → keep newer `paper.json` (by modification date); `progress.json` newer `updatedAt` wins;
  - deletes: tombstone list in `library.json` (`deleted: [{id, at}]`) so a delete on one device removes it on the other.
- Use NSFileCoordinator for reads/writes; call `startDownloadingUbiquitousItem` if items are iCloud placeholders.
- Manual alternative: share one paper as a `.papervoice` zip via share sheet / AirDrop; app opens that type too.

## Storage
`Documents/Papers/<uuid>/paper.json` (JSONEncoder, ISO-8601 dates), `original.pdf`, `img/*.png`,
`progress.json` (`{utteranceID, updatedAt}`).

## Deploy (no paid account)
Xcode + free Apple ID Personal Team. `App/scripts/deploy-device.sh` (XcodeGen → xcodebuild → devicectl install).
7-day expiry: rerun, or SideStore with IPA from `App/scripts/build-ipa.sh`. Max 3 sideloaded apps.
No app extensions (free accounts have tight App ID limits); "Open in" via document types instead.

## Testing
swift-testing. Golden tests on sample papers (skip with a message if the folder is missing). Network tests
use saved fixtures in `Tests/ArxivImportTests/Fixtures/`, never live network in `swift test`.
