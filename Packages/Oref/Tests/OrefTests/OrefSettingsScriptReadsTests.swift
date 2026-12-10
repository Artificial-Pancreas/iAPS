import Foundation
import OrefModels
import Testing

// MARK: - What the JavaScript reads through `profile.iaps`

/// Finds the settings keys a JavaScript source reads through an `iaps` object.
///
/// Found: `….iaps.key`, `iaps?.key`, `iaps["key"]`, destructuring (`const { a, b: c } = profile.iaps`) and
/// reads through an alias (`let x = ….iaps`) to the end of its block. A plain assignment is a write.
/// Reported as `unfollowed`, which fails the guard: a computed key, the object passed on, an alias of an alias.
/// Not seen: reads through a mangled copy (the `iaps` variable of `prepare/profile.js` in the bundle; its
/// reads are found in the source). Strings and comments are scanned too: a stale mention can only make the
/// guard fail, never hide a read.
enum IapsReadExtractor {
    struct Result: Equatable {
        var keys: Set<String> = []
        /// uses of the object the extraction cannot follow: an excerpt of each
        var unfollowed: [String] = []
    }

    static func extract(from source: String) -> Result {
        let text = source as NSString
        var result = Result()
        for match in regex(#"(?<![\w$])iaps(?![\w$])"#).matches(in: source, range: NSRange(location: 0, length: text.length)) {
            classify(text: text, token: match.range, isAlias: false, into: &result)
        }
        return result
    }

    /// Keys read but not in `known`, by file, in file order then key order.
    static func missing(_ reads: [(file: String, keys: Set<String>)], known: Set<String>) -> [(file: String, key: String)] {
        reads.flatMap { read in read.keys.subtracting(known).sorted().map { (read.file, $0) } }
    }

    // MARK: Classification of one use of the object (`iaps`, or an alias of it)

    private static let identifier = #"[A-Za-z_$][\w$]*"#
    /// a member chain written before the token: `profile.`, `a.b?.`
    private static let chainPrefix = #"(?:[A-Za-z_$][\w$]*\s*(?:\?\.|\.)\s*)*"#

    private static func classify(text: NSString, token: NSRange, isAlias: Bool, into result: inout Result) {
        let before = text.substring(with: NSRange(
            location: max(0, token.location - 300),
            length: min(token.location, 300)
        ))
        let afterStart = NSMaxRange(token)
        let after = text.substring(with: NSRange(location: afterStart, length: min(text.length - afterStart, 300)))
        let isMember = before.range(of: #"(?:\?\.|\.)\s*$"#, options: .regularExpression) != nil

        func excerpt() -> String {
            let start = max(0, token.location - 40)
            let end = min(text.length, NSMaxRange(token) + 40)
            return text.substring(with: NSRange(location: start, length: end - start))
                .replacingOccurrences(of: "\n", with: " ")
        }

        // a key accessed on the object
        switch access(after) {
        case let .key(key, isWrite):
            if !isWrite { result.keys.insert(key) }
            return
        case let .computed(isWrite):
            if !isWrite { result.unfollowed.append("computed key read: …\(excerpt())…") }
            return
        case .none:
            break
        }

        // the object itself assigned (`x.iaps = …`, an alias reassigned)
        if after.range(of: #"^\s*=(?![=>])"#, options: .regularExpression) != nil { return }
        // stored as `.iaps` of another object: its reads are `….iaps.key` again
        if before.range(of: #"\.\s*iaps\s*=\s*"# + chainPrefix + "$", options: .regularExpression) != nil { return }

        if !isAlias {
            if !isMember {
                // `const iaps = …`: its reads are `iaps.key`
                if before.range(of: #"(?:^|[^\w$.])(?:const|let|var)\s+$"#, options: .regularExpression) != nil { return }
                // `{ …, iaps: false }`
                if before.range(of: #"[{,]\s*$"#, options: .regularExpression) != nil,
                   after.range(of: #"^\s*:"#, options: .regularExpression) != nil { return }
            }

            // `const { a, b: c } = profile.iaps`
            if let match = regex(#"(?:^|[^\w$.])(?:const|let|var)\s*\{([^{}]*)\}\s*=\s*"# + chainPrefix + "$")
                .firstMatch(in: before, range: NSRange(location: 0, length: (before as NSString).length)),
                after.range(of: #"^\s*(?:[;,)}\n]|$)"#, options: .regularExpression) != nil
            {
                let names = (before as NSString).substring(with: match.range(at: 1))
                for part in names.components(separatedBy: ",") {
                    let name = part.trimmingCharacters(in: .whitespacesAndNewlines)
                    if name.hasPrefix("...") {
                        result.unfollowed.append("rest destructuring: …\(excerpt())…")
                    } else if let key = name.range(of: "^" + identifier, options: .regularExpression) {
                        result.keys.insert(String(name[key]))
                    }
                }
                return
            }

            // `const x = profile.iaps;`: follow `x` to the end of its block
            if let match = regex(#"(?:^|[^\w$.])(?:const|let|var)\s+("# + identifier + #")\s*=\s*"# + chainPrefix + "$")
                .firstMatch(in: before, range: NSRange(location: 0, length: (before as NSString).length)),
                after.range(of: #"^\s*(?:[;,)}\n]|$)"#, options: .regularExpression) != nil
            {
                let alias = (before as NSString).substring(with: match.range(at: 1))
                let scope = NSRange(location: afterStart, length: blockEnd(in: text, from: afterStart) - afterStart)
                let uses = regex(#"(?<![\w$.])"# + NSRegularExpression.escapedPattern(for: alias) + #"(?![\w$])"#)
                for use in uses.matches(in: text as String, range: scope) {
                    classify(text: text, token: use.range, isAlias: true, into: &result)
                }
                return
            }
        }

        result.unfollowed.append("\(isAlias ? "alias" : "object") used as a value: …\(excerpt())…")
    }

    private enum Access {
        case key(String, isWrite: Bool)
        case computed(isWrite: Bool)
        case none
    }

    private static func access(_ after: String) -> Access {
        let after = after as NSString
        let all = NSRange(location: 0, length: after.length)
        func isWrite(from index: Int) -> Bool {
            after.substring(from: index).range(of: #"^\s*=(?![=>])"#, options: .regularExpression) != nil
        }
        if let match = regex(#"^\s*(?:\?\.|\.)\s*("# + identifier + ")").firstMatch(in: after as String, range: all) {
            return .key(after.substring(with: match.range(at: 1)), isWrite: isWrite(from: NSMaxRange(match.range)))
        }
        if let match = regex(#"^\s*(?:\?\.)?\[\s*(["'`])("# + identifier + #")\1\s*\]"#)
            .firstMatch(in: after as String, range: all)
        {
            return .key(after.substring(with: match.range(at: 2)), isWrite: isWrite(from: NSMaxRange(match.range)))
        }
        if let match = regex(#"^\s*(?:\?\.)?\["#).firstMatch(in: after as String, range: all) {
            var depth = 1
            var index = NSMaxRange(match.range)
            while index < after.length, depth > 0 {
                switch after.character(at: index) {
                case 0x5B: depth += 1 // [
                case 0x5D: depth -= 1 // ]
                default: break
                }
                index += 1
            }
            return .computed(isWrite: depth == 0 && isWrite(from: index))
        }
        return .none
    }

    /// The end of the block `start` is in: the `}` closing it, skipping strings and comments (the end of the text
    /// when it is not closed).
    private static func blockEnd(in text: NSString, from start: Int) -> Int {
        var depth = 0
        var index = start
        var quote: unichar?
        while index < text.length {
            let char = text.character(at: index)
            let next = index + 1 < text.length ? text.character(at: index + 1) : 0
            if let open = quote {
                if char == 0x5C { index += 2
                    continue } // backslash escape
                if char == open { quote = nil }
            } else if char == 0x2F, next == 0x2F { // line comment
                while index < text.length, text.character(at: index) != 0x0A { index += 1 }
            } else if char == 0x2F, next == 0x2A { // block comment
                let close = text.range(of: "*/", range: NSRange(location: index + 2, length: text.length - index - 2))
                index = close.location == NSNotFound ? text.length : NSMaxRange(close)
                continue
            } else if char == 0x22 || char == 0x27 || char == 0x60 { // " ' `
                quote = char
            } else if char == 0x7B { // {
                depth += 1
            } else if char == 0x7D { // }
                if depth == 0 { return index }
                depth -= 1
            }
            index += 1
        }
        return text.length
    }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: pattern)
    }
}

@Suite struct OrefSettingsScriptReads {
    static let javascriptRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // OrefTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // Oref
        .deletingLastPathComponent() // Packages
        .deletingLastPathComponent() // repository root
        .appendingPathComponent("FreeAPS/Resources/javascript")

    /// The sources (every `.js` of the folders the bundle is built from that read the profile) and the shipped bundle.
    static func scripts() throws -> [(file: String, source: String)] {
        var files: [String] = []
        for folder in ["prepare", "common", "autoisf", "middleware"] {
            let names = try FileManager.default.contentsOfDirectory(
                atPath: javascriptRoot.appendingPathComponent(folder).path
            ).filter { $0.hasSuffix(".js") }.sorted()
            #expect(!names.isEmpty, "no .js in \(folder)")
            files += names.map { "\(folder)/\($0)" }
        }
        files.append("bundle/oref0-bridge.js")
        return try files.map { file in
            (file, try String(contentsOf: javascriptRoot.appendingPathComponent(file), encoding: .utf8))
        }
    }

    /// The keys `OrefSettings` encodes, read from its JSON.
    static func encodedKeys() throws -> Set<String> {
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(OrefSettings()))
        return try Set(#require((object as? [String: Any])?.keys))
    }

    /// A key `OrefSettings` does not encode would reach the JavaScript as `undefined`.
    @Test func everyKeyTheScriptsReadIsEncoded() throws {
        let known = try Self.encodedKeys()
        #expect(!known.isEmpty)

        var reads: [(file: String, keys: Set<String>)] = []
        for (file, source) in try Self.scripts() {
            let result = IapsReadExtractor.extract(from: source)
            for use in result.unfollowed {
                Issue.record("\(file): a use of profile.iaps the guard cannot follow, \(use)")
            }
            reads.append((file, result.keys))
        }

        for (file, key) in IapsReadExtractor.missing(reads, known: known) {
            Issue.record("\(file) reads profile.iaps.\(key), which OrefSettings does not encode")
        }

        // the extraction found the reads: in the sources and in the bundle
        let sourceKeys = reads.filter { !$0.file.hasPrefix("bundle/") }.reduce(into: Set<String>()) { $0.formUnion($1.keys) }
        let bundleKeys = try #require(reads.first { $0.file.hasPrefix("bundle/") }).keys
        #expect(sourceKeys.isSuperset(of: ["autoisf", "noCarbs", "nightTime", "b30factor"]))
        #expect(bundleKeys.isSuperset(of: ["autoisf", "noCarbs", "nightTime", "b30factor"]))
    }
}

@Suite struct IapsReadExtractorTests {
    private func keys(_ source: String) -> Set<String> { IapsReadExtractor.extract(from: source).keys }
    private func unfollowed(_ source: String) -> [String] { IapsReadExtractor.extract(from: source).unfollowed }

    @Test func directReads() {
        #expect(keys("if (profile.iaps.autoisf && !isNighttime(profile.iaps.nightTime)) {}") == ["autoisf", "nightTime"])
        #expect(keys("if (!profile_data.iaps.noCarbs) {}") == ["noCarbs"])
        #expect(keys("x = t.iaps.autoisf_min+e.iaps.autoisf_max") == ["autoisf_min", "autoisf_max"])
        #expect(keys("const iaps = settings ?? {}; if (iaps.closedLoop) {}") == ["closedLoop"])
        #expect(keys("a = profile.iaps?.opt; b = profile . iaps . spaced") == ["opt", "spaced"])
        #expect(keys(#"a = profile.iaps["quoted"] + profile.iaps['single']"#) == ["quoted", "single"])
        #expect(keys("profile.iaps.nightTime.enabled = true") == ["nightTime"])
    }

    @Test func writesAreNotReads() {
        #expect(keys("profile.iaps.autoisf = false") == [])
        #expect(keys("if (profile.iaps.autoisf == false) {}") == ["autoisf"])
        #expect(keys("profile.iaps.count += 1") == ["count"])
        #expect(keys("inputs.iaps = iaps; profile.iaps = overrides") == [])
        #expect(unfollowed("inputs.iaps = iaps; profile.iaps = overrides; x = { iaps: false }") == [])
    }

    @Test func otherNamesAreNotTheObject() {
        #expect(keys("const clock = iaps_input.clock; x.myiaps.key; x.iapsSettings.key") == [])
    }

    @Test func destructuring() {
        #expect(
            keys("const { autoisf, b30factor: factor, use_B30 = false } = profile.iaps;") ==
                ["autoisf", "b30factor", "use_B30"]
        )
    }

    /// `autoisf.js` (`let overrides = profile.iaps;`) and its minified form (`let e=a.iaps;`)
    @Test func aliasesAreFollowedToTheEndOfTheirBlock() {
        #expect(keys("""
        if (x) {
            let overrides = profile.iaps;
            if (overrides.aliased) { overrides[setting] = 1; }
            profile.iaps = overrides;
        }
        overrides.outside;
        """) == ["aliased"])
        #expect(keys(#"if(h){let e=a.iaps;for(let t in h.o)"}"!==t&&(e[t]=h.o[t]);e.minified;a.iaps=e}e.other"#) == ["minified"])
        #expect(unfollowed(#"if(h){let e=a.iaps;for(let t in h.o)(e[t]=h.o[t]);a.iaps=e}"#) == [])
    }

    @Test func usesItCannotFollowAreReported() {
        #expect(unfollowed("f(profile.iaps)").count == 1)
        #expect(unfollowed("x = profile.iaps[key] + 1").count == 1)
        #expect(unfollowed("profile.iaps[key] = 1") == [])
        #expect(unfollowed("{ const s = profile.iaps; g(s); }").count == 1)
        #expect(unfollowed("const { a, ...rest } = profile.iaps;").count == 1)
    }

    /// the guard names the file and the key a script reads that the settings do not encode
    @Test func aMadeUpReadIsReported() throws {
        let read = IapsReadExtractor.extract(from: "if (profile.iaps.madeUpKey) { return profile.iaps.autoisf }")
        #expect(read.keys == ["madeUpKey", "autoisf"])
        let missing = IapsReadExtractor.missing([("prepare/x.js", read.keys)], known: try OrefSettingsScriptReads.encodedKeys())
        #expect(missing.map(\.file) == ["prepare/x.js"])
        #expect(missing.map(\.key) == ["madeUpKey"])
    }
}
