import Foundation

// MARK: - Stored model

/// Where a paper's topics came from. User edits are never overwritten by automatic runs.
public enum TopicSource: String, Codable, Sendable, Hashable {
    /// Chosen by the on-device language model.
    case auto
    /// Chosen by Gemini, for a user who set an API key. Titles and abstracts were sent to Google for this.
    case autoGemini = "auto-gemini"
    /// Chosen by the keyword fallback because Apple Intelligence was unavailable. A later model run may upgrade it.
    case autoBasic = "auto-basic"
    /// Set or edited by the user.
    case user
}

/// A paper's topics as paths through a tree, broad to specific: ["Software Engineering", "Agentic Testing & Verification"].
/// One primary path and up to two secondary paths, each 1 to 3 levels deep.
public struct TopicAssignment: Codable, Sendable, Hashable {
    public var primary: [String]
    public var secondary: [[String]]
    public var source: TopicSource

    public static let maxSecondary = 2

    public init(primary: [String], secondary: [[String]] = [], source: TopicSource) {
        self.primary = primary
        self.secondary = Array(secondary.prefix(Self.maxSecondary))
        self.source = source
    }

    /// Primary first, then secondary.
    public var paths: [[String]] { [primary] + secondary }

    /// True when any path of this item lies at or below `node`.
    public func belongs(to node: [String]) -> Bool {
        paths.contains { TopicNormalizer.hasPrefix($0, node) }
    }

    /// Builds an assignment from raw paths: normalises, reuses existing spellings, dedupes, drops generic names.
    /// Nil when nothing usable remains.
    public static func make(paths raw: [[String]], source: TopicSource, reusing existing: [[String]] = []) -> TopicAssignment? {
        var out: [[String]] = []
        var seen = Set<String>()
        for candidate in raw {
            guard let clean = TopicNormalizer.normalizePath(candidate) else { continue }
            let path = TopicNormalizer.reusePath(clean, existing: existing + out)
            if seen.insert(TopicNormalizer.pathKey(path)).inserted { out.append(path) }
        }
        guard let first = out.first else { return nil }
        // A secondary path that is an ancestor or descendant of the primary adds nothing.
        let rest = out.dropFirst().filter {
            !TopicNormalizer.hasPrefix($0, first) && !TopicNormalizer.hasPrefix(first, $0)
        }
        return TopicAssignment(primary: first, secondary: Array(rest.prefix(maxSecondary)), source: source)
    }

    /// Moves a node: every path at or under `old` is re-rooted at `new`. Covers rename (same parent, new last
    /// segment), merge (new equals another node) and move to a different parent. Result is user-owned.
    public func replacingNode(_ old: [String], with new: [String]) -> TopicAssignment? {
        let moved = paths.map { path -> [String] in
            guard TopicNormalizer.hasPrefix(path, old) else { return path }
            return new + path.dropFirst(old.count)
        }
        return Self.make(paths: moved, source: .user)
    }

    /// Drops the paths at or under `node`. Nil when nothing is left.
    public func removing(node: [String]) -> TopicAssignment? {
        Self.make(paths: paths.filter { !TopicNormalizer.hasPrefix($0, node) }, source: .user)
    }
}

// MARK: - Normalisation and matching

public enum TopicNormalizer {
    /// Names too vague to group anything.
    public static let genericKeys: Set<String> = [
        "research", "science", "sciences", "paper", "book", "document", "article", "study", "general",
        "misc", "miscellaneous", "other", "others", "unknown", "untitled", "technology", "computer science",
        "computing", "academic", "scientific research", "information", "topic", "topics", "uncategorized",
        "nonfiction", "fiction", "text", "content", "reading", "engineering", "education", "analysis",
        "overview", "introduction", "methods", "applications",
    ].reduce(into: Set<String>()) { $0.insert(key($1)) }

    private static let smallWords: Set<String> = ["of", "the", "for", "in", "on", "to", "with", "a", "an", "vs"]
    private static let joiners: Set<String> = ["and", "&"]
    private static let stopWords: Set<String> = ["and", "of", "the", "for", "in", "on", "to", "with", "a", "an"]

    /// Words per level, not counting "&".
    public static let maxWords = 4
    public static let maxLength = 40
    public static let maxDepth = 3

    /// One level of a path: Title Case, 1-4 words, "and" written as "&". Nil when empty, too long or too generic.
    public static func normalize(_ raw: String) -> String? {
        var text = ""
        for scalar in raw.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) || "-+#&".unicodeScalars.contains(scalar) {
                text.unicodeScalars.append(scalar)
            } else {
                text.append(" ")
            }
        }
        text = text.replacingOccurrences(of: "&", with: " & ")
        var words = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        func isEdge(_ w: String) -> Bool { joiners.contains(w.lowercased()) || smallWords.contains(w.lowercased()) }
        while let f = words.first, isEdge(f) { words.removeFirst() }
        while let l = words.last, isEdge(l) { words.removeLast() }
        guard !words.isEmpty else { return nil }
        let content = words.filter { !joiners.contains($0.lowercased()) }
        guard content.count <= maxWords else { return nil }
        let cased = words.enumerated().map { idx, word -> String in
            if joiners.contains(word.lowercased()) { return "&" }
            return titleCase(word, isFirst: idx == 0)
        }
        let name = cased.joined(separator: " ")
        guard name.count <= maxLength, name.contains(where: \.isLetter) else { return nil }
        guard !genericKeys.contains(key(name)) else { return nil }
        return name
    }

    /// A whole path. Stops at the first unusable level, so a bad subtopic keeps the field. Nil when the field is unusable.
    public static func normalizePath(_ raw: [String]) -> [String]? {
        var out: [String] = []
        var keys = Set<String>()
        for segment in raw.prefix(maxDepth) {
            guard let name = normalize(segment) else { break }
            // "Security > Security" repeats itself.
            guard keys.insert(key(name)).inserted else { continue }
            out.append(name)
        }
        return out.isEmpty ? nil : out
    }

    private static func titleCase(_ word: String, isFirst: Bool) -> String {
        if word.contains("-") {
            return word.split(separator: "-", omittingEmptySubsequences: false)
                .map { titleCase(String($0), isFirst: true) }.joined(separator: "-")
        }
        let lower = word.lowercased()
        if !isFirst, smallWords.contains(lower) { return lower }
        let letters = word.filter(\.isLetter)
        // Short all-caps words are acronyms: LLM, AI, RL.
        if letters.count >= 2, letters.count <= 5, word == word.uppercased() { return word }
        // Mixed case such as "PyTorch" or "iOS" is deliberate.
        if word != lower, word != word.uppercased() { return word }
        return word.prefix(1).uppercased() + word.dropFirst().lowercased()
    }

    /// Case-, plural- and joiner-insensitive identity: "LLM agents" == "LLM Agent"; "A and B" == "A & B".
    public static func key(_ name: String) -> String {
        tokens(name).joined()
    }

    public static func pathKey(_ path: [String]) -> String {
        path.map(key).joined(separator: "/")
    }

    /// True when `path` starts with all of `prefix` (by key). An empty prefix matches everything.
    public static func hasPrefix(_ path: [String], _ prefix: [String]) -> Bool {
        guard path.count >= prefix.count else { return false }
        return zip(path, prefix).allSatisfy { key($0) == key($1) }
    }

    private static func tokens(_ name: String) -> [String] {
        let parts = name.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "+" || $0 == "#") })
        return parts.map(String.init).filter { !stopWords.contains($0) }.map(stem)
    }

    private static func stem(_ token: String) -> String {
        if token.count > 4, token.hasSuffix("ies") { return String(token.dropLast(3)) + "y" }
        if token.count > 3, token.hasSuffix("s"), !token.hasSuffix("ss"), !token.hasSuffix("us"), !token.hasSuffix("is") {
            return String(token.dropLast())
        }
        return token
    }

    /// Returns the spelling already in use when `candidate` is the same name, otherwise `candidate`.
    public static func reuse(_ candidate: String, existing: [String]) -> String {
        let k = key(candidate)
        if let hit = existing.first(where: { key($0) == k }) { return hit }
        let set = Set(tokens(candidate))
        if set.count > 1, let hit = existing.first(where: { Set(tokens($0)) == set }) { return hit }
        return candidate
    }

    /// Matches each level against the existing tree: a level reuses a sibling under the same parent.
    /// A path whose field is unknown but whose first level is a known subtopic ("Rocketry" when the tree has
    /// "Aerospace > Rocketry") is filed under that field.
    public static func reusePath(_ path: [String], existing: [[String]]) -> [String] {
        var path = path
        if let first = path.first,
           !existing.contains(where: { $0.first.map { key($0) == key(first) } ?? false }),
           let parent = existing.first(where: { $0.count >= 2 && key($0[1]) == key(first) })?.first {
            path.insert(parent, at: 0)
        }
        var out: [String] = []
        for segment in path.prefix(maxDepth) {
            var siblings: [String] = []
            for e in existing where e.count > out.count && hasPrefix(e, out) {
                if !siblings.contains(e[out.count]) { siblings.append(e[out.count]) }
            }
            out.append(reuse(segment, existing: siblings))
        }
        return out
    }

    /// Keeps new branches shallow: a third level is allowed only where the tree already has it.
    /// Splitting a big node deeper is a "Re-sort topics" step.
    public static func limitingNewDepth(_ path: [String], existing: [[String]], maxNewDepth: Int = 2) -> [String] {
        guard path.count > maxNewDepth else { return path }
        let known = existing.contains { $0.count >= path.count && hasPrefix($0, path) }
        return known ? path : Array(path.prefix(maxNewDepth))
    }
}

// MARK: - Library-wide tree

public struct TopicNode: Sendable, Hashable, Identifiable {
    public var id: String { TopicNormalizer.pathKey(path) }
    public let name: String
    /// Names from the field down to this node.
    public let path: [String]
    /// Items at or below this node (primary or secondary), counted once. This is the rolled-up count.
    public let paperIDs: [UUID]
    /// Items with a path ending exactly here.
    public let directIDs: [UUID]
    public let children: [TopicNode]

    public var count: Int { paperIDs.count }
    public var depth: Int { path.count }
    /// For `List(_:children:)` and `OutlineGroup`.
    public var childrenOrNil: [TopicNode]? { children.isEmpty ? nil : children }
}

public enum TopicIndex {
    /// The topic tree, biggest branches first. Spelling variants merge under the most common spelling.
    public static func tree(for papers: [Paper]) -> [TopicNode] {
        var entries: [(UUID, [String])] = []
        for paper in papers {
            guard let topics = paper.topics else { continue }
            for path in topics.paths { entries.append((paper.id, path)) }
        }
        return build(entries, depth: 0, parent: [])
    }

    private static func build(_ entries: [(UUID, [String])], depth: Int, parent: [String]) -> [TopicNode] {
        var groups: [String: [(UUID, [String])]] = [:]
        var order: [String] = []
        for e in entries where e.1.count > depth {
            let k = TopicNormalizer.key(e.1[depth])
            if groups[k] == nil { order.append(k) }
            groups[k, default: []].append(e)
        }
        let nodes = order.map { k -> TopicNode in
            let group = groups[k]!
            var spelling: [String: Int] = [:]
            for e in group { spelling[e.1[depth], default: 0] += 1 }
            let name = spelling.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.first!.key
            let path = parent + [name]
            var seen = Set<UUID>()
            let ids = group.map(\.0).filter { seen.insert($0).inserted }
            var seenDirect = Set<UUID>()
            let direct = group.filter { $0.1.count == depth + 1 }.map(\.0).filter { seenDirect.insert($0).inserted }
            return TopicNode(name: name, path: path, paperIDs: ids, directIDs: direct,
                             children: build(group, depth: depth + 1, parent: path))
        }
        return nodes.sorted { a, b in
            if a.count != b.count { return a.count > b.count }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    /// Finds a node by path (case- and plural-insensitive).
    public static func node(at path: [String], in tree: [TopicNode]) -> TopicNode? {
        var level = tree
        var found: TopicNode?
        for segment in path {
            guard let hit = level.first(where: { TopicNormalizer.key($0.name) == TopicNormalizer.key(segment) }) else { return nil }
            found = hit
            level = hit.children
        }
        return found
    }

    /// Every node, parents before children.
    public static func flatten(_ tree: [TopicNode]) -> [TopicNode] {
        tree.flatMap { [$0] + flatten($0.children) }
    }

    /// Paths already in use (leaves and nodes that hold items directly), biggest first. Fed to the model so it reuses them.
    public static func existingPaths(in papers: [Paper], limit: Int = 40) -> [[String]] {
        let nodes = flatten(tree(for: papers)).filter { $0.children.isEmpty || !$0.directIDs.isEmpty }
        return Array(nodes.sorted { $0.count > $1.count }.prefix(limit).map(\.path))
    }

    /// Nodes with more than `threshold` items filed directly on them and room for a deeper level.
    /// "Re-sort topics" offers to split these; nothing splits on its own.
    public static func oversizedNodes(in papers: [Paper], threshold: Int = 8) -> [TopicNode] {
        flatten(tree(for: papers)).filter { $0.directIDs.count > threshold && $0.depth < TopicNormalizer.maxDepth }
    }

    public static func label(_ path: [String]) -> String { path.joined(separator: " \u{203A} ") }
}

// MARK: - Classifier input and prompt

public struct TopicInput: Sendable, Hashable {
    public var title: String
    public var authors: [String]
    public var excerpt: String
    public var shelf: Shelf
    public var arxivID: String?
    /// arXiv primary category such as "cs.CR", when known.
    public var arxivCategory: String?

    public static let excerptLimit = 1_500

    public init(title: String, authors: [String] = [], excerpt: String = "", shelf: Shelf = .paper,
                arxivID: String? = nil, arxivCategory: String? = nil) {
        self.title = title; self.authors = authors; self.excerpt = excerpt; self.shelf = shelf
        self.arxivID = arxivID; self.arxivCategory = arxivCategory
    }

    /// Abstract when the paper has one, otherwise the first ~1,500 characters of body text.
    /// Books, and papers with little text, also get their first headings (usually chapter titles).
    public init(paper: Paper, arxivCategory: String? = nil) {
        var text = ""
        let limit = Self.excerptLimit
        func append(_ piece: String) {
            guard text.count < limit else { return }
            let clean = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { return }
            text += (text.isEmpty ? "" : " ") + clean
        }
        for block in paper.blocks where block.role == .abstract {
            if case .paragraph(let inlines) = block.kind { append(inlines.displayText) }
        }
        if text.isEmpty {
            for block in paper.blocks where block.role == .body || block.role == .front {
                if case .paragraph(let inlines) = block.kind {
                    let s = inlines.displayText
                    if s.count >= 60 { append(s) }
                }
                if text.count >= limit { break }
            }
        }
        if text.count < limit / 2 || paper.shelf == .book {
            var headings: [String] = []
            for block in paper.blocks {
                if case .heading(_, _, let h) = block.kind, !h.isEmpty { headings.append(h) }
                if headings.count >= 12 { break }
            }
            if !headings.isEmpty { text += (text.isEmpty ? "" : " ") + "Headings: " + headings.joined(separator: "; ") }
        }
        self.init(title: paper.title, authors: paper.authors, excerpt: String(text.prefix(limit)),
                  shelf: paper.shelf, arxivID: paper.arxivID, arxivCategory: arxivCategory)
    }
}

public enum TopicPrompt {
    public static let instructions = """
    You file documents in a personal reading library, in a topic tree. Give each document one primary path and up to two secondary paths.
    A path goes from a broad field to a subtopic, for example:
    - Medicine > Cardiology
    - Economics > Monetary Policy
    - Physics > Optics
    - Linguistics > Syntax
    Rules:
    - Give a field and a subtopic. The subtopic is a distinct, narrower name, never a repeat of the field or a piece of the title.
    - The field is an academic or professional discipline (for example Computer Security, Artificial Intelligence, Aerospace, Biology, History). The subtopic is a specific area inside it, so documents about different areas get different subtopics.
    - Each name is Title Case, 1 to 4 words. Fields are broad (several subtopics fit under one). Subtopics are specific enough to separate documents, but not the exact method or dataset.
    - Never use generic names such as "Research", "Science", "Paper", "Book", "Technology" or "Computer Science".
    - When an existing path or field fits, copy its names exactly instead of inventing new ones. Keep the number of fields small.
    - Secondary paths are optional. Give none unless the document clearly spans another area.
    - The existing tree is the library's current structure. Prefer one of its fields and subtopics. Add a new subtopic only when none fits, and keep each field to 3 to 6 subtopics that split its documents evenly, so no single subtopic becomes a catch-all.
    - Judge by the main contribution, not by a word in the title: a paper that uses an LLM to test software is Software Engineering, not a field named after the technique.
    """

    /// Instructions for splitting a crowded node one level deeper.
    public static func splitInstructions(node: [String]) -> String {
        """
        You file documents in a personal reading library. The topic "\(node.joined(separator: " > "))" holds too many documents. \
        Give the document a subtopic under it: Title Case, 1 to 4 words, narrower than the topic but broad enough that 2 or 3 other documents share it. \
        Use only a few subtopics in total. When an existing subtopic fits, copy it exactly instead of inventing a new one.
        """
    }

    public static func prompt(for input: TopicInput, existing: [[String]]) -> String {
        var lines: [String] = []
        lines.append("Shelf: \(input.shelf == .book ? "book" : "paper")")
        lines.append("Title: \(input.title)")
        if !input.authors.isEmpty { lines.append("Authors: \(input.authors.prefix(4).joined(separator: ", "))") }
        if let cat = input.arxivCategory { lines.append("arXiv category: \(cat)") }
        if !input.excerpt.isEmpty { lines.append("Text: \(input.excerpt.prefix(TopicInput.excerptLimit))") }
        if existing.isEmpty {
            lines.append("Existing topics: none yet.")
        } else {
            lines.append("Existing topics (field: subtopics):")
            lines.append(contentsOf: outline(existing.prefix(40).map { $0 }))
        }
        return lines.joined(separator: "\n")
    }

    /// Paths grouped by field, one line per field: "- Aerospace: Rocketry, Astrodynamics".
    public static func outline(_ paths: [[String]]) -> [String] {
        var order: [String] = []
        var subs: [String: [String]] = [:]
        for path in paths {
            guard let field = path.first else { continue }
            let k = TopicNormalizer.key(field)
            if subs[k] == nil { order.append(field); subs[k] = [] }
            let rest = path.dropFirst().joined(separator: " > ")
            if !rest.isEmpty, !(subs[k]!.contains(rest)) { subs[k]!.append(rest) }
        }
        return order.map { field in
            let list = subs[TopicNormalizer.key(field)] ?? []
            return list.isEmpty ? "- \(field)" : "- \(field): " + list.joined(separator: ", ")
        }
    }
}

// MARK: - Gemini batch classifier

/// Prompt, JSON schema, parsing and merging for sorting many documents in one Gemini request. No network here.
public enum GeminiTopicBatch {
    /// Documents per request. About 400 tokens each, so a batch stays far below the model's context.
    public static let batchSize = 40

    public static let instructions = """
    You organise a personal reading library of papers and books into a topic tree of field > subtopic. You get the whole batch at once, so make the tree consistent across it.
    Rules:
    - Every document gets one primary path (a field and a subtopic) and optionally up to two secondary paths.
    - Fields are broad disciplines (Software Engineering, Computer Security, Aerospace, Biology). Use few fields: documents from the same discipline share one field.
    - Under each field use 3 to 6 subtopics that split its documents as evenly as the content allows. Do not let one subtopic hold most of a field, and do not make a subtopic for a single document unless it truly stands apart. Subtopics separate by theme (for example Rocketry vs Astrodynamics inside Aerospace), not by method or dataset.
    - Name by the main contribution of the document, not by a technique it merely uses.
    - Names are Title Case, 1 to 4 words. Never use generic names such as Research, Science, Paper, Book, Technology or Computer Science.
    - Reuse the names in the existing tree exactly when they fit. Create a name only when none fits, and then use the same new name for every document that needs it.
    - Return one entry per document, with the number it was given as "id".
    """

    /// Response schema in Gemini's OpenAPI subset.
    public static var schema: [String: Any] {
        let path: [String: Any] = [
            "type": "OBJECT",
            "properties": ["field": ["type": "STRING"], "subtopic": ["type": "STRING"]],
            "required": ["field", "subtopic"],
        ]
        return [
            "type": "ARRAY",
            "items": [
                "type": "OBJECT",
                "properties": [
                    "id": ["type": "INTEGER"],
                    "primary": path,
                    "secondary": ["type": "ARRAY", "items": path],
                ],
                "required": ["id", "primary"],
            ] as [String: Any],
        ]
    }

    /// Titles, authors and the abstract or first ~1,500 characters. Documents are numbered from 1.
    public static func prompt(items: [TopicInput], existing: [[String]]) -> String {
        var lines: [String] = []
        if existing.isEmpty {
            lines.append("Existing tree: none yet. Design it from this batch.")
        } else {
            lines.append("Existing tree (field: subtopics). Reuse these names:")
            lines.append(contentsOf: TopicPrompt.outline(existing))
        }
        lines.append("")
        for (i, input) in items.enumerated() {
            lines.append("Document \(i + 1) (\(input.shelf == .book ? "book" : "paper"))")
            lines.append("Title: \(input.title)")
            if !input.authors.isEmpty { lines.append("Authors: \(input.authors.prefix(4).joined(separator: ", "))") }
            if let cat = input.arxivCategory { lines.append("arXiv category: \(cat)") }
            if !input.excerpt.isEmpty { lines.append("Text: \(input.excerpt.prefix(TopicInput.excerptLimit))") }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    /// Raw paths per zero-based document index. Tolerates code fences, prose around the JSON, a wrapping object,
    /// string or integer ids, and paths written as {field, subtopic}, ["A", "B"] or "A > B". Out-of-range ids are dropped.
    public static func parse(_ text: String, count: Int) -> [Int: (primary: [String], secondary: [[String]])] {
        guard let root = jsonValue(in: text) else { return [:] }
        var entries: [[String: Any]] = []
        if let array = root as? [[String: Any]] {
            entries = array
        } else if let object = root as? [String: Any] {
            if let array = object.values.compactMap({ $0 as? [[String: Any]] }).first {
                entries = array
            } else if object["primary"] != nil {
                entries = [object]
            }
        }
        var out: [Int: (primary: [String], secondary: [[String]])] = [:]
        for entry in entries {
            let id: Int?
            if let n = entry["id"] as? Int { id = n }
            else if let s = entry["id"] as? String { id = Int(s.trimmingCharacters(in: .whitespaces)) }
            else if let d = entry["id"] as? Double { id = Int(d) }
            else { id = nil }
            guard let id, (1...max(count, 1)).contains(id), count > 0,
                  let primary = path(from: entry["primary"]), !primary.isEmpty else { continue }
            let secondary = ((entry["secondary"] as? [Any]) ?? []).compactMap { path(from: $0) }.filter { !$0.isEmpty }
            out[id - 1] = (primary, secondary)
        }
        return out
    }

    /// Normalises the parsed paths and reuses spellings: first against `existing`, then against what earlier
    /// documents of this batch produced, so "LLM Agents" and "LLM agent" end up as one node.
    public static func merge(_ parsed: [Int: (primary: [String], secondary: [[String]])], existing: [[String]]) -> [Int: TopicAssignment] {
        var vocab = existing
        var out: [Int: TopicAssignment] = [:]
        for index in parsed.keys.sorted() {
            guard let entry = parsed[index],
                  let made = TopicAssignment.make(paths: [entry.primary] + entry.secondary, source: .autoGemini, reusing: vocab)
            else { continue }
            out[index] = made
            vocab.append(contentsOf: made.paths)
        }
        return out
    }

    private static func path(from value: Any?) -> [String]? {
        if let dict = value as? [String: Any] {
            let keys = ["field", "subtopic", "subSubtopic", "detail"]
            let parts = keys.compactMap { (dict[$0] as? String)?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            return parts.isEmpty ? nil : parts
        }
        if let array = value as? [Any] {
            let parts = array.compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            return parts.isEmpty ? nil : parts
        }
        if let string = value as? String {
            let parts = string.components(separatedBy: CharacterSet(charactersIn: ">/\u{203A}"))
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            return parts.isEmpty ? nil : parts
        }
        return nil
    }

    private static func jsonValue(in text: String) -> Any? {
        func decode(_ s: String) -> Any? { s.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) } }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let v = decode(trimmed) { return v }
        // Fenced or surrounded by prose: take from the first bracket to the last matching closer.
        for (open, close) in [("[", "]"), ("{", "}")] {
            if let a = trimmed.firstIndex(of: Character(open)), let b = trimmed.lastIndex(of: Character(close)), a < b,
               let v = decode(String(trimmed[a...b])) { return v }
        }
        return nil
    }
}

// MARK: - Keyword fallback

/// Used when Apple Intelligence is unavailable. Coarse on purpose; results are marked `.autoBasic`.
public enum TopicHeuristic {
    struct Entry { let path: [String]; let keywords: [String] }

    static let table: [Entry] = [
        .init(path: ["Computer Security", "Software Security"], keywords: ["vulnerabilit", "exploit", "fuzz", "malware", "memory safety", "sanitizer", "penetration test", "cve-", "attack surface", "secure coding", "buffer overflow"]),
        .init(path: ["Computer Security"], keywords: ["security", "adversar", "privacy", "threat model", "authentication", "intrusion"]),
        .init(path: ["Computer Security", "Cryptography"], keywords: ["cryptograph", "encryption", "zero-knowledge", "cipher", "public-key", "hash function"]),
        .init(path: ["Artificial Intelligence", "LLM Agents"], keywords: ["llm agent", "language model agent", "agentic", "tool use", "tool-use", "autonomous agent", "multi-agent", "ai agent", "agents"]),
        .init(path: ["Artificial Intelligence", "Large Language Models"], keywords: ["large language model", "llm", "gpt", "chatgpt", "prompting", "in-context learning", "instruction tuning"]),
        .init(path: ["Artificial Intelligence", "Machine Learning"], keywords: ["machine learning", "neural network", "deep learning", "gradient descent", "classifier", "training data"]),
        .init(path: ["Artificial Intelligence", "Reinforcement Learning"], keywords: ["reinforcement learning", "policy gradient", "reward function", "q-learning"]),
        .init(path: ["Artificial Intelligence", "Computer Vision"], keywords: ["computer vision", "image classification", "object detection", "segmentation", "convolutional"]),
        .init(path: ["Artificial Intelligence", "Natural Language Processing"], keywords: ["natural language processing", "machine translation", "named entity", "sentiment", "corpus"]),
        .init(path: ["Artificial Intelligence", "Robotics"], keywords: ["robot", "manipulator", "slam", "motion planning"]),
        .init(path: ["Software Engineering"], keywords: ["software engineering", "program repair", "code review", "refactoring", "test generation", "software testing", "code generation", "pull request", "benchmark"]),
        .init(path: ["Software Engineering", "Programming Languages"], keywords: ["type system", "compiler", "programming language", "semantics", "static analysis"]),
        .init(path: ["Systems", "Distributed Systems"], keywords: ["distributed system", "consensus", "replication", "fault toleran"]),
        .init(path: ["Systems", "Databases"], keywords: ["database", "sql ", "query optimi", "transaction"]),
        .init(path: ["Systems", "Networking"], keywords: ["network protocol", "tcp", "routing", "wireless"]),
        .init(path: ["Quantum Computing"], keywords: ["quantum"]),
        .init(path: ["Aerospace", "Rocketry"], keywords: ["rocket", "propellant", "thrust", "nozzle", "launch vehicle", "combustion chamber", "solid motor", "specific impulse"]),
        .init(path: ["Aerospace", "Astrodynamics"], keywords: ["astrodynamic", "orbital mechanics", "orbit determination", "kepler", "perigee", "apogee", "delta-v", "ephemeris", "lambert", "two-body", "orbital elements", "trajectory"]),
        .init(path: ["Aerospace", "Spaceflight"], keywords: ["spacecraft", "satellite", "space mission", "spaceflight", "space station", "payload"]),
        .init(path: ["Aerospace", "Aerodynamics"], keywords: ["aerodynamic", "airfoil", "wind tunnel", "boundary layer", "supersonic"]),
        .init(path: ["Science", "Astronomy"], keywords: ["galaxy", "telescope", "stellar", "exoplanet", "cosmolog"]),
        .init(path: ["Science", "Physics"], keywords: ["quantum field", "particle physics", "thermodynamic", "relativity"]),
        .init(path: ["Science", "Mathematics"], keywords: ["theorem", "lemma", "topology", "algebra", "calculus"]),
        .init(path: ["Science", "Biology"], keywords: ["protein", "genome", "cell ", "species", "gene "]),
        .init(path: ["Science", "Medicine"], keywords: ["patient", "clinical", "disease", "therapy"]),
        .init(path: ["Humanities", "Economics"], keywords: ["economic", "market", "monetary", "inflation"]),
        .init(path: ["Humanities", "History"], keywords: ["empire", "century", "dynasty", "revolution"]),
        .init(path: ["Humanities", "Philosophy"], keywords: ["philosoph", "ethics", "metaphysic", "epistemolog"]),
    ]

    /// arXiv primary category to topic path. ("Science" is generic as a stored name, so it is not used as a field.)
    static let categories: [String: [String]] = [
        "cs.CR": ["Computer Security"], "cs.AI": ["Artificial Intelligence"], "cs.LG": ["Artificial Intelligence", "Machine Learning"],
        "cs.CL": ["Artificial Intelligence", "Natural Language Processing"], "cs.CV": ["Artificial Intelligence", "Computer Vision"],
        "cs.SE": ["Software Engineering"], "cs.RO": ["Artificial Intelligence", "Robotics"],
        "cs.PL": ["Software Engineering", "Programming Languages"], "cs.DC": ["Systems", "Distributed Systems"],
        "cs.DB": ["Systems", "Databases"], "cs.NI": ["Systems", "Networking"], "cs.MA": ["Artificial Intelligence", "LLM Agents"],
        "cs.HC": ["Human-Computer Interaction"], "cs.IR": ["Information Retrieval"], "cs.OS": ["Systems", "Operating Systems"],
        "cs.AR": ["Systems", "Computer Architecture"], "stat.ML": ["Artificial Intelligence", "Machine Learning"],
        "quant-ph": ["Quantum Computing"], "astro-ph": ["Science", "Astronomy"],
        "physics.space-ph": ["Aerospace", "Spaceflight"], "physics.flu-dyn": ["Aerospace", "Aerodynamics"],
        "physics.class-ph": ["Science", "Physics"], "math": ["Science", "Mathematics"], "q-bio": ["Science", "Biology"],
        "econ": ["Humanities", "Economics"], "gr-qc": ["Science", "Physics"], "hep": ["Science", "Physics"],
    ]

    /// "cs.CR" from an old-style ID ("cs.CR/0501001") or from a "[cs.CR]" stamp in text.
    public static func arxivCategory(id: String?, text: String = "") -> String? {
        if let id, let slash = id.firstIndex(of: "/") {
            let prefix = String(id[..<slash])
            if !prefix.isEmpty { return prefix }
        }
        if let range = text.range(of: #"\[([a-z\-]+(?:\.[A-Za-z\-]+)?)\]"#, options: .regularExpression) {
            let inner = String(text[range].dropFirst().dropLast())
            if categoryPath(inner) != nil { return inner }
        }
        return nil
    }

    static func categoryPath(_ category: String) -> [String]? {
        if let hit = categories[category] { return hit }
        let root = category.split(separator: ".").first.map(String.init) ?? category
        return categories[root]
    }

    public static func classify(_ input: TopicInput, existing: [[String]] = []) -> TopicAssignment? {
        let title = input.title.lowercased()
        let body = " " + input.excerpt.lowercased() + " "
        var scores: [String: (path: [String], score: Int)] = [:]
        func add(_ path: [String], _ score: Int) {
            let k = TopicNormalizer.pathKey(path)
            scores[k] = (path, (scores[k]?.score ?? 0) + score)
        }
        for entry in table {
            var score = 0
            for kw in entry.keywords {
                if title.contains(kw) { score += 4 }
                score += min(body.components(separatedBy: kw).count - 1, 3)
            }
            if score > 0 { add(entry.path, score) }
        }
        let category = input.arxivCategory ?? arxivCategory(id: input.arxivID, text: input.excerpt)
        if let category, let path = categoryPath(category) { add(path, 6) }

        let ranked = scores.values.filter { $0.score >= 4 }
            .sorted { ($0.score, TopicNormalizer.pathKey($1.path)) > ($1.score, TopicNormalizer.pathKey($0.path)) }
        guard let top = ranked.first else { return nil }
        var paths = [top.path]
        // A second path only when nearly as strong as the first.
        if ranked.count > 1, ranked[1].score * 2 >= top.score { paths.append(ranked[1].path) }
        return TopicAssignment.make(paths: paths, source: .autoBasic, reusing: existing)
    }
}
