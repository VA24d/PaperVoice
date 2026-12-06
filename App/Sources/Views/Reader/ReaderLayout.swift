import Foundation
import PaperModel

enum ReaderLayout {
    struct Hierarchy: Sendable {
        let displayBlocks: [Block]
        let parentHeadingIDsByBlockID: [String: [String]]
        let collapsibleHeadingIDs: [String]
        let defaultCollapsedHeadingIDs: Set<String>
        let blocksByLevel1HeadingID: [String: [Block]]
    }

    /// Pure display order of block IDs after relocating figures/tables next to their first mention
    /// within the same section. Speech script builders should iterate blocks in this order.
    static func displayOrder(for paper: Paper) -> [String] {
        displayBlocks(for: paper).map(\.id)
    }

    /// Returns `paper.blocks` reordered for display (without mutating `Paper`), placing each
    /// figure/table immediately after the first paragraph/list in the same section that references it.
    static func displayBlocks(for paper: Paper) -> [Block] {
        FloatPlacement.displayBlocks(paper.blocks)
    }

    static func analyze(paper: Paper) -> Hierarchy {
        let ordered = displayBlocks(for: paper)
        var parentMap: [String: [String]] = [:]
        var collapsibleIDs: [String] = []
        var defaultCollapsed: Set<String> = []
        var blocksByLevel1: [String: [Block]] = [:]

        var activeLevel1: Block?
        var activeLevel2: Block?

        for block in ordered {
            if case .heading(let level, _, let text) = block.kind {
                if level <= 1 {
                    activeLevel1 = block
                    activeLevel2 = nil
                    parentMap[block.id] = []
                    collapsibleIDs.append(block.id)
                    blocksByLevel1[block.id] = []
                    if shouldCollapseByDefault(block: block, level: level, text: text, parentLevel1: nil) {
                        defaultCollapsed.insert(block.id)
                    }
                } else if level == 2 {
                    let parents = activeLevel1.map { [$0.id] } ?? []
                    parentMap[block.id] = parents
                    activeLevel2 = block
                    collapsibleIDs.append(block.id)
                    if let l1 = activeLevel1 {
                        blocksByLevel1[l1.id, default: []].append(block)
                    }
                    if shouldCollapseByDefault(block: block, level: level, text: text, parentLevel1: activeLevel1) {
                        defaultCollapsed.insert(block.id)
                    }
                } else {
                    parentMap[block.id] = [activeLevel1?.id, activeLevel2?.id].compactMap { $0 }
                    if let l1 = activeLevel1 {
                        blocksByLevel1[l1.id, default: []].append(block)
                    }
                }
            } else {
                parentMap[block.id] = [activeLevel1?.id, activeLevel2?.id].compactMap { $0 }
                if let l1 = activeLevel1 {
                    blocksByLevel1[l1.id, default: []].append(block)
                }
            }
        }

        return Hierarchy(
            displayBlocks: ordered,
            parentHeadingIDsByBlockID: parentMap,
            collapsibleHeadingIDs: collapsibleIDs,
            defaultCollapsedHeadingIDs: defaultCollapsed,
            blocksByLevel1HeadingID: blocksByLevel1
        )
    }


    private static func shouldCollapseByDefault(
        block: Block,
        level: Int,
        text: String,
        parentLevel1: Block?
    ) -> Bool {
        if level <= 1 {
            if block.role == .references || block.role == .appendix || block.role == .acknowledgements {
                return true
            }
            return isDefaultCollapsedTitle(text)
        }
        if level == 2 {
            // Only collapse a level-2 heading by default if its parent level-1 is not already handling it.
            let parentCollapsedRole = parentLevel1.map {
                $0.role == .references || $0.role == .appendix || $0.role == .acknowledgements || isDefaultCollapsedTitle(headingText($0))
            } ?? false
            if !parentCollapsedRole && (block.role == .references || block.role == .appendix || block.role == .acknowledgements) {
                return true
            }
        }
        return false
    }

    private static func headingText(_ block: Block) -> String {
        if case .heading(_, _, let text) = block.kind {
            return text
        }
        return ""
    }

    private static func isDefaultCollapsedTitle(_ text: String) -> Bool {
        let normalized = text
            .lowercased()
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.init(charactersIn: ".:")))
        if normalized == "references" || normalized == "bibliography" || normalized == "appendix" {
            return true
        }
        if normalized.hasPrefix("appendix ") || normalized.hasPrefix("acknowledg") {
            return true
        }
        return false
    }
}

#if DEBUG
extension ReaderLayout {
    private static let selfCheckCompleted: Bool = {
        runSelfCheck()
        return true
    }()

    static func verifySelfCheckOnce() {
        _ = selfCheckCompleted
    }

    static func runSelfCheck() {
        let pIntro = Block(id: "h1", kind: .heading(level: 1, number: "1", text: "Introduction"))
        let p1 = Block(id: "p1", kind: .paragraph([
            .text("See "),
            .crossRef(display: "Figure 1", targetBlockID: "fig1"),
            .text(" and "),
            .crossRef(display: "Table 1", targetBlockID: nil),
            .text(" and Figure 10.")
        ]))
        let p2 = Block(id: "p2", kind: .paragraph([.text("Second paragraph.")]))
        let fig1 = Block(id: "fig1", kind: .figure(Figure(label: "Figure 1", caption: [.text("Overview")])))
        let tbl1 = Block(id: "tbl1", kind: .table(Table(label: "Table 1", caption: [.text("Results")])))
        let unrefFig = Block(id: "fig2", kind: .figure(Figure(label: "Figure 2", caption: [.text("Extra")])))

        let h2 = Block(id: "h2", kind: .heading(level: 1, number: "2", text: "Method"))
        let p3 = Block(id: "p3", kind: .paragraph([.text("Also mentions Figure 2 from section 1.")]))
        let fig3 = Block(id: "fig3", kind: .figure(Figure(label: "Figure 3", caption: [.text("Pipeline")])))
        let hRefs = Block(id: "hRefs", kind: .heading(level: 1, number: nil, text: "References"), role: .references)

        let paper = Paper(
            title: "Test",
            source: .arxivHTML,
            blocks: [pIntro, p1, p2, fig1, tbl1, unrefFig, h2, p3, fig3, hRefs]
        )

        let order = displayOrder(for: paper)
        // fig1 and tbl1 move right after p1; fig2 stays after p2; fig2 is NOT pulled into section 2;
        // fig3 stays at original position because never referenced.
        assert(order == ["h1", "p1", "fig1", "tbl1", "p2", "fig2", "h2", "p3", "fig3", "hRefs"], "Unexpected order: \(order)")

        let hierarchy = analyze(paper: paper)
        assert(hierarchy.defaultCollapsedHeadingIDs.contains("hRefs"), "References must default to collapsed")
        assert(!hierarchy.defaultCollapsedHeadingIDs.contains("h1"), "Introduction must default to expanded")
    }
}
#endif
