import Foundation
import Testing
@testable import PaperModel

private func paper(_ title: String, _ topics: TopicAssignment?) -> Paper {
    var p = Paper(title: title, source: .pdfOnDevice)
    p.topics = topics
    return p
}

@Suite("Topic normalisation")
struct TopicNormalizationTests {
    @Test func titleCasesAndKeepsAcronyms() {
        #expect(TopicNormalizer.normalize("software security") == "Software Security")
        #expect(TopicNormalizer.normalize("LLM agents") == "LLM Agents")
        #expect(TopicNormalizer.normalize("Search and rescue") == "Search & Rescue")
        #expect(TopicNormalizer.normalize("benchmarks&roadmaps") == "Benchmarks & Roadmaps")
        #expect(TopicNormalizer.normalize("\"Rocketry.\"") == "Rocketry")
        #expect(TopicNormalizer.normalize("iOS development") == "iOS Development")
        #expect(TopicNormalizer.normalize("Multi-agent & RL security") == "Multi-Agent & RL Security")
    }

    @Test func rejectsGenericEmptyAndLong() {
        for bad in ["Research", "science", "Paper", "Computer Science", "General", "", "  ", "...", "One two three four five", "Technology", "& and"] {
            #expect(TopicNormalizer.normalize(bad) == nil, "\(bad)")
        }
    }

    @Test func keyIgnoresCasePluralAndJoiners() {
        #expect(TopicNormalizer.key("LLM Agents") == TopicNormalizer.key("llm agent"))
        #expect(TopicNormalizer.key("Search and Rescue") == TopicNormalizer.key("Search & Rescue"))
        #expect(TopicNormalizer.key("Software Security") != TopicNormalizer.key("Security"))
    }

    @Test func pathNormalisation() {
        #expect(TopicNormalizer.normalizePath(["software engineering", "agentic testing and verification"])
                == ["Software Engineering", "Agentic Testing & Verification"])
        // A bad subtopic keeps the field.
        #expect(TopicNormalizer.normalizePath(["Aerospace", "Research"]) == ["Aerospace"])
        // A bad field drops the path.
        #expect(TopicNormalizer.normalizePath(["Science", "Rocketry"]) == nil)
        // Repeats collapse; depth is capped at 3.
        #expect(TopicNormalizer.normalizePath(["Security", "security", "Fuzzing"]) == ["Security", "Fuzzing"])
        #expect(TopicNormalizer.normalizePath(["A1", "B1", "C1", "D1"])?.count == 3)
    }

    @Test func reuseMatchesPerLevel() {
        let existing = [["Software Engineering", "Agentic Testing & Verification"], ["Aerospace", "Rocketry"]]
        #expect(TopicNormalizer.reusePath(["software engineering", "Agentic Testing and Verification"], existing: existing)
                == ["Software Engineering", "Agentic Testing & Verification"])
        // New subtopic under an existing field keeps the field's spelling.
        #expect(TopicNormalizer.reusePath(["aerospace", "Astrodynamics"], existing: existing) == ["Aerospace", "Astrodynamics"])
        // A subtopic given as a field is re-parented.
        #expect(TopicNormalizer.reusePath(["rocketry"], existing: existing) == ["Aerospace", "Rocketry"])
        // Unknown names stay.
        #expect(TopicNormalizer.reusePath(["Biology"], existing: existing) == ["Biology"])
    }

    @Test func newDepthIsLimitedUnlessTreeHasIt() {
        let deep = [["Aerospace", "Rocketry", "Solid Motors"]]
        #expect(TopicNormalizer.limitingNewDepth(["Aerospace", "Rocketry", "Liquid Engines"], existing: deep) == ["Aerospace", "Rocketry"])
        #expect(TopicNormalizer.limitingNewDepth(["Aerospace", "Rocketry", "Solid Motors"], existing: deep) == ["Aerospace", "Rocketry", "Solid Motors"])
    }
}

@Suite("Topic assignment")
struct TopicAssignmentTests {
    @Test func dedupesAndCapsSecondary() {
        let a = TopicAssignment.make(
            paths: [["Computer Security", "Software Security"], ["computer security", "software securities"], ["Research"],
                    ["Artificial Intelligence", "LLM agents"], ["Software Engineering"], ["Aerospace", "Rocketry"]],
            source: .auto
        )
        #expect(a?.primary == ["Computer Security", "Software Security"])
        #expect(a?.secondary == [["Artificial Intelligence", "LLM Agents"], ["Software Engineering"]])
    }

    @Test func secondaryRelatedToPrimaryIsDropped() {
        let a = TopicAssignment.make(paths: [["Aerospace", "Rocketry"], ["Aerospace"], ["Aerospace", "Rocketry", "Solid Motors"]], source: .auto)
        #expect(a?.secondary.isEmpty == true)
    }

    @Test func nilWhenNothingUsable() {
        #expect(TopicAssignment.make(paths: [["Research"], ["Science"]], source: .auto) == nil)
    }

    @Test func makeReusesExistingTree() {
        let a = TopicAssignment.make(paths: [["software engineering", "benchmarks and roadmaps"]], source: .auto,
                                     reusing: [["Software Engineering", "Benchmarks & Roadmaps"]])
        #expect(a?.primary == ["Software Engineering", "Benchmarks & Roadmaps"])
    }

    @Test func renameMoveAndMergeMarkUser() {
        let a = TopicAssignment(primary: ["Software Engineering", "Testing"], secondary: [["Computer Security"]], source: .auto)
        let renamed = a.replacingNode(["Software Engineering", "Testing"], with: ["Software Engineering", "Agentic Testing & Verification"])
        #expect(renamed?.primary == ["Software Engineering", "Agentic Testing & Verification"])
        #expect(renamed?.source == .user)
        // Renaming a field carries its subtopics.
        let field = a.replacingNode(["software engineering"], with: ["Engineering Practice"])
        #expect(field?.primary == ["Engineering Practice", "Testing"])
        // Moving a subtopic under another field.
        let moved = a.replacingNode(["Software Engineering", "Testing"], with: ["Computer Security", "Testing"])
        #expect(moved?.primary == ["Computer Security", "Testing"])
        #expect(moved?.secondary.isEmpty == true) // ["Computer Security"] is an ancestor of the primary
        // Merging two nodes leaves one path.
        let merged = TopicAssignment(primary: ["A1", "X1"], secondary: [["A1", "Y1"]], source: .auto)
            .replacingNode(["A1", "Y1"], with: ["A1", "X1"])
        #expect(merged?.paths == [["A1", "X1"]])
    }

    @Test func removingNode() {
        let a = TopicAssignment(primary: ["Aerospace", "Rocketry"], secondary: [["Aerospace", "Astrodynamics"]], source: .auto)
        #expect(a.removing(node: ["Aerospace", "Rocketry"])?.primary == ["Aerospace", "Astrodynamics"])
        #expect(a.removing(node: ["Aerospace"]) == nil)
    }

    @Test func belongsToNode() {
        let a = TopicAssignment(primary: ["Aerospace", "Rocketry"], secondary: [["Computer Security"]], source: .user)
        #expect(a.belongs(to: ["aerospace"]))
        #expect(a.belongs(to: ["Aerospace", "Rocketry"]))
        #expect(!a.belongs(to: ["Aerospace", "Astrodynamics"]))
        #expect(a.belongs(to: ["Computer Security"]))
    }
}

@Suite("Topic tree and prompt")
struct TopicTreeTests {
    private var library: [Paper] {
        let se = "Software Engineering"
        return [
            paper("a", TopicAssignment(primary: [se, "Agentic Testing & Verification"], secondary: [["Computer Security"]], source: .auto)),
            paper("b", TopicAssignment(primary: ["software engineering", "agentic testing and verification"], source: .auto)),
            paper("c", TopicAssignment(primary: [se, "Benchmarks & Roadmaps"], source: .auto)),
            paper("d", TopicAssignment(primary: [se], source: .user)),
            paper("e", TopicAssignment(primary: ["Aerospace", "Rocketry"], source: .user)),
            paper("f", nil),
        ]
    }

    @Test func rolledUpCountsAndOrder() {
        let tree = TopicIndex.tree(for: library)
        #expect(tree.map(\.name) == ["Software Engineering", "Aerospace", "Computer Security"])
        let se = tree[0]
        #expect(se.count == 4)          // a, b, c, d counted once each
        #expect(se.directIDs.count == 1) // only d ends at the field
        #expect(se.children.map(\.count) == [2, 1])
        #expect(se.children.first?.name == "Agentic Testing & Verification")
        #expect(tree[1].children.first?.count == 1)
        #expect(tree[2].count == 1)
    }

    @Test func itemWithTwoPathsUnderOneFieldCountsOnce() {
        let p = paper("x", TopicAssignment(primary: ["Aerospace", "Rocketry"], secondary: [["Aerospace", "Astrodynamics"]], source: .auto))
        let tree = TopicIndex.tree(for: [p])
        #expect(tree[0].count == 1)
        #expect(tree[0].children.map(\.count) == [1, 1])
    }

    @Test func findsNodesAndFlattens() {
        let tree = TopicIndex.tree(for: library)
        #expect(TopicIndex.node(at: ["software engineering", "Benchmarks and Roadmaps"], in: tree)?.count == 1)
        #expect(TopicIndex.node(at: ["Nope"], in: tree) == nil)
        #expect(TopicIndex.flatten(tree).count == 6)
    }

    @Test func existingPathsAndOversize() {
        let paths = TopicIndex.existingPaths(in: library)
        #expect(paths.contains(["Software Engineering", "Agentic Testing & Verification"]))
        #expect(paths.contains(["Software Engineering"])) // holds item d directly
        var many: [Paper] = []
        for i in 0..<9 { many.append(paper("p\(i)", TopicAssignment(primary: ["Aerospace", "Rocketry"], source: .auto))) }
        #expect(TopicIndex.oversizedNodes(in: many).map(\.path) == [["Aerospace", "Rocketry"]])
        #expect(TopicIndex.oversizedNodes(in: Array(many.prefix(8))).isEmpty)
    }

    @Test func promptListsTreeAndTruncatesText() {
        let input = TopicInput(title: "T", authors: ["A"], excerpt: String(repeating: "x", count: 5_000), shelf: .book)
        let p = TopicPrompt.prompt(for: input, existing: [["Aerospace", "Rocketry"]])
        #expect(p.contains("Shelf: book"))
        #expect(p.contains("- Aerospace: Rocketry"))
        #expect(p.count < 1_800)
        #expect(TopicPrompt.prompt(for: input, existing: []).contains("none yet"))
    }

    @Test func inputUsesAbstractElseBody() {
        var p = Paper(title: "T", source: .pdfOnDevice, blocks: [
            Block(id: "b1", kind: .paragraph([.text("An abstract about fuzzing.")]), role: .abstract),
            Block(id: "b2", kind: .paragraph([.text(String(repeating: "body ", count: 40))]), role: .body),
        ])
        #expect(TopicInput(paper: p).excerpt == "An abstract about fuzzing.")
        p.blocks.removeFirst()
        #expect(TopicInput(paper: p).excerpt.hasPrefix("body body"))
    }
}

@Suite("Topic keyword fallback")
struct TopicHeuristicTests {
    @Test func securityPaper() {
        let input = TopicInput(title: "Fuzzing Memory Vulnerabilities in Kernel Drivers",
                               excerpt: "We find exploitable buffer overflow bugs with a fuzzer.")
        let a = TopicHeuristic.classify(input)
        #expect(a?.primary == ["Computer Security", "Software Security"])
        #expect(a?.source == .autoBasic)
    }

    @Test func rocketBook() {
        let input = TopicInput(title: "Rocket Propulsion Elements",
                               excerpt: "Chapter 1 nozzle thrust propellant combustion chamber specific impulse", shelf: .book)
        #expect(TopicHeuristic.classify(input)?.primary == ["Aerospace", "Rocketry"])
    }

    @Test func arxivCategoryBoostsAndReusesExistingSpelling() {
        let input = TopicInput(title: "Planning with tools", excerpt: "", arxivCategory: "cs.SE")
        let a = TopicHeuristic.classify(input, existing: [["software engineering", "Testing"]])
        #expect(a?.primary == ["software engineering"])
    }

    @Test func categoryParsing() {
        #expect(TopicHeuristic.arxivCategory(id: "cs.CR/0501001") == "cs.CR")
        #expect(TopicHeuristic.arxivCategory(id: "2401.12345", text: "arXiv:2401.12345v1 [cs.CR] 3 Jan 2024") == "cs.CR")
        #expect(TopicHeuristic.arxivCategory(id: "2401.12345", text: "see [12] and [foo]") == nil)
        #expect(TopicHeuristic.categoryPath("astro-ph.IM") == ["Science", "Astronomy"])
    }

    @Test func nothingForUnrelatedText() {
        #expect(TopicHeuristic.classify(TopicInput(title: "Notes", excerpt: "hello world")) == nil)
    }
}

@Suite("Paper decoding compatibility")
struct TopicCodableTests {
    @Test func oldPaperJSONDecodesWithoutTopics() throws {
        let old = Paper(title: "Old", source: .epub)
        var data = try JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as! [String: Any]
        data.removeValue(forKey: "topics")
        let decoded = try JSONDecoder().decode(Paper.self, from: JSONSerialization.data(withJSONObject: data))
        #expect(decoded.topics == nil)
    }

    @Test func roundTripsAssignment() throws {
        var p = Paper(title: "X", source: .pdfOnDevice)
        p.topics = TopicAssignment(primary: ["Aerospace", "Rocketry"], secondary: [["Aerospace", "Astrodynamics"]], source: .autoBasic)
        let back = try JSONDecoder().decode(Paper.self, from: JSONEncoder().encode(p))
        #expect(back.topics == p.topics)
        let json = String(data: try JSONEncoder().encode(p.topics), encoding: .utf8)!
        #expect(json.contains("auto-basic"))
    }
}

@Suite("Gemini topic batch")
struct GeminiTopicBatchTests {
    @Test func parsesSchemaShapedArray() {
        let json = #"[{"id":1,"primary":{"field":"software engineering","subtopic":"Roadmap and Benchmarks"},"secondary":[{"field":"Artificial Intelligence","subtopic":"LLM Agents"}]},{"id":"2","primary":{"field":"Aerospace","subtopic":"Rocketry"}},{"id":9,"primary":{"field":"X Y","subtopic":"Z"}}]"#
        let parsed = GeminiTopicBatch.parse(json, count: 2)
        #expect(parsed.count == 2)
        #expect(parsed[0]?.primary == ["software engineering", "Roadmap and Benchmarks"])
        #expect(parsed[0]?.secondary.count == 1)
        #expect(parsed[1]?.primary == ["Aerospace", "Rocketry"])
    }

    @Test func toleratesFencesWrappersAndStringPaths() {
        let text = "Here you go:\n```json\n{\"documents\":[{\"id\":1,\"primary\":\"Aerospace > Astrodynamics\"}]}\n```"
        let parsed = GeminiTopicBatch.parse(text, count: 1)
        #expect(parsed[0]?.primary == ["Aerospace", "Astrodynamics"])
        #expect(GeminiTopicBatch.parse("not json", count: 3).isEmpty)
    }

    @Test func mergeReusesExistingAndBatchSpellings() {
        let parsed: [Int: (primary: [String], secondary: [[String]])] = [
            0: (["software engineering", "LLM agent testing"], []),
            1: (["Software Engineering", "LLM Agents Testing"], [["Aerospace"]]),
        ]
        let merged = GeminiTopicBatch.merge(parsed, existing: [["Software Engineering", "Roadmap & Benchmarks"]])
        #expect(merged[0]?.primary == ["Software Engineering", "LLM Agent Testing"])
        #expect(merged[1]?.primary == merged[0]?.primary)
        #expect(merged[0]?.source == .autoGemini)
        #expect(merged[1]?.secondary == [["Aerospace"]])
    }

    @Test func sourceCodableAndOldValuesDecode() throws {
        let a = TopicAssignment(primary: ["A Field", "Sub"], source: .autoGemini)
        let json = String(data: try JSONEncoder().encode(a), encoding: .utf8)!
        #expect(json.contains("auto-gemini"))
        let old = #"{"primary":["Aerospace","Rocketry"],"secondary":[],"source":"auto-basic"}"#.data(using: .utf8)!
        #expect(try JSONDecoder().decode(TopicAssignment.self, from: old).source == .autoBasic)
    }

    @Test func promptListsTreeAndDocuments() {
        let p = GeminiTopicBatch.prompt(
            items: [TopicInput(title: "Rocket Propulsion", excerpt: "thrust")],
            existing: [["Aerospace", "Rocketry"], ["Aerospace", "Astrodynamics"]])
        #expect(p.contains("- Aerospace: Rocketry, Astrodynamics"))
        #expect(p.contains("Document 1"))
    }
}
