import Foundation

/// Reading order shared by the reader and the speech script: each figure and table moves to just
/// after the first paragraph or list in its section that mentions it ("as shown in Table 1"), so the
/// screen and the voice reach a float at the same point. Floats nobody mentions stay where they were.
public enum FloatPlacement {
    public static func displayBlocks(_ blocks: [Block]) -> [Block] {
        var result: [Block] = []
        result.reserveCapacity(blocks.count)
        for section in partitionIntoSections(blocks) {
            result.append(contentsOf: reorderFloats(in: section))
        }
        return result
    }

    private static func partitionIntoSections(_ blocks: [Block]) -> [[Block]] {
        guard !blocks.isEmpty else { return [] }
        let topHeadingLevel = blocks.compactMap { block -> Int? in
            guard case .heading(let level, _, _) = block.kind else { return nil }
            return level
        }.min() ?? 1
        let splitLevel = max(1, min(topHeadingLevel, 2))

        var sections: [[Block]] = []
        var current: [Block] = []

        for block in blocks {
            if case .heading(let level, _, _) = block.kind, level <= splitLevel, !current.isEmpty {
                sections.append(current)
                current = [block]
            } else {
                current.append(block)
            }
        }
        if !current.isEmpty {
            sections.append(current)
        }
        return sections
    }

    private enum FloatKind: Equatable {
        case figure
        case table
    }

    private struct FloatDescriptor {
        let block: Block
        let originalIndex: Int
        let kind: FloatKind
        let normalizedID: String?
    }

    private struct AnchorPlacement {
        let floatIndex: Int
        let mentionOrder: Int
    }

    private static func reorderFloats(in section: [Block]) -> [Block] {
        var floats: [FloatDescriptor] = []
        for (idx, block) in section.enumerated() {
            switch block.kind {
            case .figure(let figure):
                floats.append(FloatDescriptor(
                    block: block,
                    originalIndex: idx,
                    kind: .figure,
                    normalizedID: normalizeFloatLabel(figure.label, expectedKind: .figure)
                ))
            case .table(let table):
                floats.append(FloatDescriptor(
                    block: block,
                    originalIndex: idx,
                    kind: .table,
                    normalizedID: normalizeFloatLabel(table.label, expectedKind: .table)
                ))
            default:
                break
            }
        }

        guard !floats.isEmpty else { return section }

        var placementsByAnchorID: [String: [AnchorPlacement]] = [:]
        var movedFloatIndices: Set<Int> = []

        for float in floats {
            if let match = firstMention(of: float, in: section) {
                movedFloatIndices.insert(float.originalIndex)
                placementsByAnchorID[match.anchorBlockID, default: []].append(
                    AnchorPlacement(floatIndex: float.originalIndex, mentionOrder: match.charOffset)
                )
            }
        }

        guard !movedFloatIndices.isEmpty else { return section }

        var output: [Block] = []
        output.reserveCapacity(section.count)

        for (idx, block) in section.enumerated() {
            if movedFloatIndices.contains(idx) {
                continue
            }
            output.append(block)
            if let attached = placementsByAnchorID[block.id] {
                let sorted = attached.sorted { lhs, rhs in
                    if lhs.mentionOrder != rhs.mentionOrder {
                        return lhs.mentionOrder < rhs.mentionOrder
                    }
                    return lhs.floatIndex < rhs.floatIndex
                }
                for item in sorted {
                    output.append(section[item.floatIndex])
                }
            }
        }

        return output
    }

    private static func firstMention(
        of float: FloatDescriptor,
        in section: [Block]
    ) -> (anchorBlockID: String, charOffset: Int)? {
        for block in section {
            guard block.role != .references else { continue }
            let inlineLists: [[Inline]]
            switch block.kind {
            case .paragraph(let inlines):
                inlineLists = [inlines]
            case .list(_, let items):
                inlineLists = items
            default:
                continue
            }

            for inlines in inlineLists {
                if let offset = mentionOffset(of: float, in: inlines) {
                    return (block.id, offset)
                }
            }
        }
        return nil
    }

    private static func mentionOffset(of float: FloatDescriptor, in inlines: [Inline]) -> Int? {
        var charCursor = 0
        var fallbackCrossRefOffset: Int?

        for inline in inlines {
            let display = inline.displayText
            if case .crossRef(let text, let targetBlockID) = inline {
                if targetBlockID == float.block.id {
                    return charCursor
                }
                if targetBlockID == nil,
                   fallbackCrossRefOffset == nil,
                   let targetID = float.normalizedID,
                   normalizeCrossRef(text, expectedKind: float.kind) == targetID {
                    fallbackCrossRefOffset = charCursor
                }
            }
            charCursor += display.count
        }

        if let fallbackCrossRefOffset {
            return fallbackCrossRefOffset
        }

        guard let targetID = float.normalizedID else { return nil }
        let fullText = inlines.displayText
        return plainTextMentionOffset(kind: float.kind, identifier: targetID, in: fullText)
    }

    private static func normalizeFloatLabel(_ label: String?, expectedKind: FloatKind) -> String? {
        guard let label else { return nil }
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let parsed = normalizeCrossRef(trimmed, expectedKind: expectedKind) {
            return parsed
        }
        // Handle bare number/identifier labels such as "1" or "A.1" if a parser stored only the number.
        let cleaned = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: ".:()[] "))
        return cleaned.isEmpty ? nil : cleaned.lowercased()
    }

    private static func normalizeCrossRef(_ text: String, expectedKind: FloatKind) -> String? {
        let collapsed = text
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".:")))
        let pattern: String
        switch expectedKind {
        case .figure:
            pattern = #"^(?:figures?|figs?\.?)\s*\(?([A-Za-z0-9]+(?:\.[A-Za-z0-9]+)*)\)?$"#
        case .table:
            pattern = #"^(?:tables?|tabs?\.?)\s*\(?([A-Za-z0-9]+(?:\.[A-Za-z0-9]+)*)\)?$"#
        }
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(
                in: collapsed,
                range: NSRange(collapsed.startIndex..<collapsed.endIndex, in: collapsed)
              ),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: collapsed) else {
            return nil
        }
        return collapsed[range].lowercased()
    }

    private static func plainTextMentionOffset(kind: FloatKind, identifier: String, in text: String) -> Int? {
        let escaped = NSRegularExpression.escapedPattern(for: identifier)
        let prefix: String
        switch kind {
        case .figure:
            prefix = #"(?:figures?|figs?\.?)"#
        case .table:
            prefix = #"(?:tables?|tabs?\.?)"#
        }
        // Allow subfigure suffixes like "Figure 1a" when identifier ends in a digit,
        // while preventing "Figure 1" from matching "Figure 10" or "Figure 1.2".
        let boundary = identifier.last?.isNumber == true ? #"(?![0-9.])"# : #"(?![A-Za-z0-9.])"#
        let pattern = "\\b\(prefix)\\s+\\(?\(escaped)\\)?\(boundary)"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)),
              let range = Range(match.range, in: text) else {
            return nil
        }
        return text.distance(from: text.startIndex, to: range.lowerBound)
    }
}

extension Paper {
    /// A copy whose blocks are in reading order (see `FloatPlacement`).
    public func inReadingOrder() -> Paper {
        var copy = self
        copy.blocks = FloatPlacement.displayBlocks(blocks)
        return copy
    }
}
