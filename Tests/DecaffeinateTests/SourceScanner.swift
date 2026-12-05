import Foundation

/// Reads the app's own source as text so the conformance gates can assert on it.
///
/// The Harf design system is a set of rules about values that appear *in source*
/// — a radius literal, a duration, a font size, a `style: .continuous`. Those
/// rules cannot be checked by running the app, so they are checked by reading it.
///
/// The repo root is derived from `#filePath`, which the compiler resolves to this
/// file's absolute path on the machine that built the test bundle — the same
/// machine that runs it. That keeps the scanner working under `swift test` with
/// no bundled resources and no environment variables.
enum SourceScanner {

    /// `<repo>/Sources/Decaffeinate` — the only tree the gates govern.
    /// `Tests/DecaffeinateTests/SourceScanner.swift` → up three → repo root.
    static let sourcesRoot: URL = {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // DecaffeinateTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // <repo>
            .appendingPathComponent("Sources/Decaffeinate")
    }()

    /// One Swift file, already read, with a stable name for failure messages.
    struct SourceFile {
        /// Path relative to `Sources/Decaffeinate`, e.g. `Views/MenuRedesign.swift`.
        let relativePath: String
        let lines: [String]

        var name: String { (relativePath as NSString).lastPathComponent }

        /// `Views/MenuRedesign.swift:423` — clickable in a terminal.
        func anchor(_ oneBasedLine: Int) -> String { "\(relativePath):\(oneBasedLine)" }
    }

    /// Every `.swift` file under `Sources/Decaffeinate`, sorted for stable output.
    static func allFiles() throws -> [SourceFile] { try files(under: "") }

    /// Every `.swift` file under `Sources/Decaffeinate/<subpath>` (`""` = all).
    static func files(under subpath: String) throws -> [SourceFile] {
        let root = subpath.isEmpty ? sourcesRoot : sourcesRoot.appendingPathComponent(subpath)
        guard let walker = FileManager.default.enumerator(atPath: root.path) else {
            throw ScannerError.unreadableTree(root.path)
        }
        var found: [SourceFile] = []
        for case let entry as String in walker where entry.hasSuffix(".swift") {
            let url = root.appendingPathComponent(entry)
            let text = normalizeLineEndings(try String(contentsOf: url, encoding: .utf8))
            let relative = subpath.isEmpty ? entry : "\(subpath)/\(entry)"
            let lines = text.components(separatedBy: "\n")
            found.append(SourceFile(relativePath: relative, lines: lines))
        }
        return found.sorted { $0.relativePath < $1.relativePath }
    }

    /// A single rule hit: where it is, and the line that tripped it.
    struct Hit {
        let anchor: String
        let line: String

        var report: String { "\(anchor)  \(line.trimmingCharacters(in: .whitespaces))" }
    }

    /// Every line under `subpath` matching `predicate`, skipping comment-only lines.
    ///
    /// Comments are skipped because the gates govern what the app *renders*, not
    /// what its documentation discusses — several files legitimately name a banned
    /// value while explaining why it is banned.
    static func scan(
        under subpath: String,
        skippingFiles skipped: Set<String> = [],
        matching predicate: (String) -> Bool
    ) throws -> [Hit] {
        var hits: [Hit] = []
        for file in try files(under: subpath) where !skipped.contains(file.name) {
            hits.append(contentsOf: scan(in: file, matching: predicate))
        }
        return hits
    }

    /// Line-level scan over an in-memory `SourceFile`, skipping comment-only lines.
    static func scan(in file: SourceFile, matching predicate: (String) -> Bool) -> [Hit] {
        var hits: [Hit] = []
        for (index, line) in file.lines.enumerated() {
            if isCommentOnlyLine(line) { continue }
            if predicate(line) { hits.append(Hit(anchor: file.anchor(index + 1), line: line)) }
        }
        return hits
    }

    /// Every balanced call span under `subpath` starting with one of `prefixes`
    /// (for example `"scaledFont("`, `"system(size:"`, `"font("`) whose collapsed
    /// text matches `predicate`.
    ///
    /// Unlike `scan`, this follows parenthesized arguments across line breaks so
    /// wrapped calls such as `.scaledFont(\n    compact ? 12 : 14, ...)` are
    /// inspected as a single call rather than slipping between lines.
    static func scanCallSpans(
        under subpath: String,
        skippingFiles skipped: Set<String> = [],
        matching prefixes: [String],
        where predicate: (String) -> Bool = { _ in true }
    ) throws -> [Hit] {
        var hits: [Hit] = []
        for file in try files(under: subpath) where !skipped.contains(file.name) {
            hits.append(contentsOf: callSpans(in: file, matching: prefixes, where: predicate))
        }
        return hits
    }

    /// Balanced call spans in a single `SourceFile` whose collapsed text matches `predicate`.
    static func callSpans(
        in file: SourceFile,
        matching prefixes: [String],
        where predicate: (String) -> Bool = { _ in true }
    ) -> [Hit] {
        let sanitized = file.lines.map(stripLineComment(from:)).joined(separator: "\n")
        var hits: [Hit] = []
        var cursor = sanitized.startIndex

        while cursor < sanitized.endIndex {
            guard let match = nextPrefixMatch(in: sanitized, from: cursor, prefixes: prefixes)
            else { break }
            cursor = match.upperBound

            guard let openParen = sanitized[match].firstIndex(of: "(") else { continue }
            let spanEnd = balancedParenEnd(in: sanitized, openParen: openParen)
            let rawSpan = String(sanitized[match.lowerBound..<spanEnd])
            let collapsed = collapseWhitespace(rawSpan)
            if predicate(collapsed) {
                let lineNumber =
                    sanitized[sanitized.startIndex..<match.lowerBound].filter { $0 == "\n" }.count
                    + 1
                hits.append(Hit(anchor: file.anchor(lineNumber), line: collapsed))
            }
        }
        return hits
    }

    /// Scans `subpath` for indirect font-size property definitions or assignments
    /// (such as `headlineSize: 17` or `var titleFontSize: CGFloat = 15`) whose
    /// integer literals satisfy `predicate`.
    static func scanIndirectFontSizes(
        under subpath: String,
        skippingFiles skipped: Set<String> = [],
        where predicate: ([Int]) -> Bool
    ) throws -> [Hit] {
        var hits: [Hit] = []
        for file in try files(under: subpath) where !skipped.contains(file.name) {
            hits.append(contentsOf: indirectFontSizeHits(in: file, where: predicate))
        }
        return hits
    }

    /// Indirect font-size property hits in a single `SourceFile`, including
    /// multiline assignments such as `static let titleFontSize: CGFloat =\n 15`.
    static func indirectFontSizeHits(
        in file: SourceFile,
        where predicate: ([Int]) -> Bool
    ) -> [Hit] {
        let normalized = normalizedLines(of: file)
        let sanitized = stripComments(from: normalized.joined(separator: "\n"))
        var valuesByLine: [Int: [Int]] = [:]
        var lineOrder: [Int] = []
        for match in propertyAssignmentSlices(in: sanitized, matching: isFontSizeIdentifier) {
            let ints = integerLiterals(in: match.slice)
            guard !ints.isEmpty else { continue }
            if valuesByLine[match.lineNumber] == nil {
                lineOrder.append(match.lineNumber)
            }
            valuesByLine[match.lineNumber, default: []].append(contentsOf: ints)
        }
        var hits: [Hit] = []
        for lineNumber in lineOrder {
            if let values = valuesByLine[lineNumber], predicate(values) {
                hits.append(Hit(anchor: file.anchor(lineNumber), line: normalized[lineNumber - 1]))
            }
        }
        return hits
    }

    /// Integer literals assigned to an indirect font-size property on `line`
    /// (for example `headlineSize: 17`, `headlineSize = 17`, `var bodyFontSize: CGFloat = 15`).
    static func indirectFontSizeLiterals(in line: String) -> [Int] {
        let code = stripLineComment(from: line)
        var values: [Int] = []
        for match in propertyAssignmentSlices(in: code, matching: isFontSizeIdentifier) {
            values.append(contentsOf: integerLiterals(in: match.slice))
        }
        return values
    }

    /// Scans `subpath` for raw non-zero numeric literals in `.padding(...)`
    /// calls or `spacing:` / `rowGap` / `contentInset` assignments that bypass
    /// `Space.*` tokens.
    static func scanRawSpacingLiterals(
        under subpath: String,
        skippingFiles skipped: Set<String> = []
    ) throws -> [Hit] {
        var hits: [Hit] = []
        for file in try files(under: subpath) where !skipped.contains(file.name) {
            hits.append(contentsOf: rawSpacingLiteralHits(in: file))
        }
        return hits
    }

    /// Raw non-zero spacing/padding literal hits in a single `SourceFile`,
    /// including multiline `spacing:` / `rowGap` / `contentInset` assignments.
    static func rawSpacingLiteralHits(in file: SourceFile) -> [Hit] {
        let paddingHits = callSpans(in: file, matching: ["padding("]) { span in
            numberLiterals(in: span).contains { $0 != 0 }
        }
        let normalized = normalizedLines(of: file)
        let sanitized = stripComments(from: normalized.joined(separator: "\n"))
        var seenLines: Set<Int> = []
        var propertyHits: [Hit] = []
        for match in propertyAssignmentSlices(
            in: sanitized, matching: { spacingPropertyNames.contains($0.lowercased()) })
        {
            guard numberLiterals(in: match.slice).contains(where: { $0 != 0 }),
                seenLines.insert(match.lineNumber).inserted
            else { continue }
            propertyHits.append(
                Hit(anchor: file.anchor(match.lineNumber), line: normalized[match.lineNumber - 1]))
        }
        return paddingHits + propertyHits
    }

    /// Numeric literals assigned to a spacing/inset property or parameter on `line`
    /// (for example `spacing: 4`, `rowGap: 6`, `contentInset: 14`).
    static func indirectSpacingLiterals(in line: String) -> [Double] {
        let code = stripLineComment(from: line)
        var values: [Double] = []
        for match in propertyAssignmentSlices(
            in: code, matching: { spacingPropertyNames.contains($0.lowercased()) })
        {
            values.append(contentsOf: numberLiterals(in: match.slice))
        }
        return values
    }

    private static func propertyAssignmentSlices(
        in code: String,
        matching identifierMatches: (String) -> Bool
    ) -> [(lineNumber: Int, slice: String)] {
        var matches: [(lineNumber: Int, slice: String)] = []
        var index = code.startIndex

        while index < code.endIndex {
            let character = code[index]
            if character == "\"" {
                index = skipStringLiteral(in: code, from: index)
                continue
            }
            guard character.isLetter || character == "_" else {
                index = code.index(after: index)
                continue
            }
            let identStart = index
            while index < code.endIndex,
                code[index].isLetter || code[index].isNumber || code[index] == "_"
            {
                index = code.index(after: index)
            }
            let identifier = String(code[identStart..<index])
            guard identifierMatches(identifier) else { continue }

            var afterIdent = index
            while afterIdent < code.endIndex,
                code[afterIdent] == " " || code[afterIdent] == "\t"
            {
                afterIdent = code.index(after: afterIdent)
            }
            guard afterIdent < code.endIndex,
                code[afterIdent] == ":" || code[afterIdent] == "="
            else { continue }
            if code[afterIdent] == "=" {
                let next = code.index(after: afterIdent)
                if next < code.endIndex, code[next] == "=" { continue }
            }

            let valueStart = code.index(after: afterIdent)
            let valueEnd = expressionEnd(in: code, from: valueStart)
            let lineNumber =
                code[code.startIndex..<identStart].filter { $0 == "\n" }.count + 1
            matches.append((lineNumber, String(code[valueStart..<valueEnd])))
            index = valueEnd
        }
        return matches
    }

    /// True when a `font(...)` call span names a raw SwiftUI semantic text style
    /// (`.caption`, `Font.caption`, `SwiftUI.Font.headline`, etc.) rather than a
    /// `HarfFont` token or `.system(size: ...)`.
    static func isSemanticFontCall(_ span: String) -> Bool {
        guard var argument = callArgument(of: span, prefix: "font(") else { return false }
        if argument.hasPrefix("SwiftUI.") {
            argument = String(argument.dropFirst("SwiftUI.".count))
        }
        if argument.hasPrefix("Font.") {
            argument = String(argument.dropFirst("Font".count))
        }
        for style in semanticFontStyles {
            guard argument.hasPrefix(style) else { continue }
            let nextIndex = argument.index(argument.startIndex, offsetBy: style.count)
            if nextIndex == argument.endIndex { return true }
            let next = argument[nextIndex]
            if !next.isLetter, !next.isNumber, next != "_" { return true }
        }
        return false
    }

    /// True when a `foregroundStyle(...)` call span passes SwiftUI's system
    /// `.secondary` / `Color.secondary` / `HierarchicalShapeStyle.secondary`
    /// style rather than a `Color.ink*` token.
    static func usesSecondaryForegroundStyle(_ span: String) -> Bool {
        guard let argument = callArgument(of: span, prefix: "foregroundStyle(") else {
            return false
        }
        return topLevelArguments(in: argument).contains { secondaryStyleTokens.contains($0) }
    }

    private static func topLevelArguments(in text: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var depth = 0
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            if character == "(" || character == "[" { depth += 1 }
            if character == ")" || character == "]" { depth = max(0, depth - 1) }
            if character == ",", depth == 0 {
                parts.append(current.trimmingCharacters(in: .whitespacesAndNewlines))
                current = ""
            } else {
                current.append(character)
            }
            index = text.index(after: index)
        }
        parts.append(current.trimmingCharacters(in: .whitespacesAndNewlines))
        return parts
    }

    private static let semanticFontStyles: [String] = [
        ".largeTitle", ".title", ".title2", ".title3", ".headline", ".subheadline",
        ".body", ".callout", ".footnote", ".caption", ".caption2",
    ]

    private static let secondaryStyleTokens: Set<String> = [
        ".secondary",
        "Color.secondary",
        "SwiftUI.Color.secondary",
        "HierarchicalShapeStyle.secondary",
        "SwiftUI.HierarchicalShapeStyle.secondary",
    ]

    private static let spacingPropertyNames: Set<String> = [
        "spacing", "rowgap", "contentinset",
    ]

    private static let fontSizePropertyNames: Set<String> = [
        "headlinesize", "subheadlinesize", "titlesize", "bodysize", "captionsize",
        "footnotesize", "calloutsize", "displaysize", "ledesize", "microsize",
        "eyebrowsize", "textsize", "labelsize",
    ]

    private static func isFontSizeIdentifier(_ identifier: String) -> Bool {
        let lower = identifier.lowercased()
        return lower.hasSuffix("fontsize") || fontSizePropertyNames.contains(lower)
    }

    private static func isCommentOnlyLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.hasPrefix("//") || trimmed.hasPrefix("///") || trimmed.hasPrefix("*")
    }

    private static func normalizeLineEndings(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    private static func normalizedLines(of file: SourceFile) -> [String] {
        normalizeLineEndings(file.lines.joined(separator: "\n")).components(separatedBy: "\n")
    }

    private struct StringContext {
        let hashCount: Int
        let isMultiline: Bool
        var interpolationParenDepth: Int
    }

    private static func matchHashes(
        in text: String, from start: String.Index, count: Int
    ) -> String.Index? {
        var cursor = start
        for _ in 0..<count {
            guard cursor < text.endIndex, text[cursor] == "#" else { return nil }
            cursor = text.index(after: cursor)
        }
        return cursor
    }

    private static func matchTripleQuote(in text: String, from start: String.Index) -> String.Index?
    {
        var cursor = start
        for _ in 0..<3 {
            guard cursor < text.endIndex, text[cursor] == "\"" else { return nil }
            cursor = text.index(after: cursor)
        }
        return cursor
    }

    /// Strips `//` line comments and nested `/* ... */` block comments across a
    /// normalized Swift source string, preserving newline characters so 1-based
    /// line anchors remain exact, preserving a separating space for each block
    /// comment so adjacent tokens never merge, and tracking nested string
    /// interpolations so comment markers inside embedded strings never hide
    /// following code.
    private static func stripComments(from rawText: String) -> String {
        let text = normalizeLineEndings(rawText)
        var output = ""
        output.reserveCapacity(text.count)
        var index = text.startIndex
        var blockDepth = 0
        var inLineComment = false
        var stringStack: [StringContext] = []

        while index < text.endIndex {
            let character = text[index]
            let next = text.index(after: index)

            if inLineComment {
                if character == "\n" {
                    inLineComment = false
                    output.append("\n")
                }
                index = next
                continue
            }

            if blockDepth > 0 {
                if character == "\n" {
                    output.append("\n")
                    index = next
                    continue
                }
                if character == "/", next < text.endIndex, text[next] == "*" {
                    blockDepth += 1
                    index = text.index(after: next)
                    continue
                }
                if character == "*", next < text.endIndex, text[next] == "/" {
                    blockDepth -= 1
                    if blockDepth == 0 {
                        output.append(" ")
                    }
                    index = text.index(after: next)
                    continue
                }
                index = next
                continue
            }

            if let top = stringStack.last, top.interpolationParenDepth == 0 {
                if character == "\\",
                    let afterHashes = matchHashes(in: text, from: next, count: top.hashCount),
                    afterHashes < text.endIndex
                {
                    if text[afterHashes] == "(" {
                        let afterOpen = text.index(after: afterHashes)
                        output.append(contentsOf: text[index..<afterOpen])
                        stringStack[stringStack.count - 1].interpolationParenDepth = 1
                        index = afterOpen
                        continue
                    }
                    let afterEscaped = text.index(after: afterHashes)
                    output.append(contentsOf: text[index..<afterEscaped])
                    index = afterEscaped
                    continue
                }

                if top.isMultiline,
                    let afterQuotes = matchTripleQuote(in: text, from: index),
                    let afterClosing = matchHashes(
                        in: text, from: afterQuotes, count: top.hashCount)
                {
                    output.append(contentsOf: text[index..<afterClosing])
                    stringStack.removeLast()
                    index = afterClosing
                    continue
                }

                if !top.isMultiline {
                    if character == "\"",
                        let afterClosing = matchHashes(in: text, from: next, count: top.hashCount)
                    {
                        output.append(contentsOf: text[index..<afterClosing])
                        stringStack.removeLast()
                        index = afterClosing
                        continue
                    }
                    if character == "\n" {
                        output.append(character)
                        stringStack.removeLast()
                        index = next
                        continue
                    }
                }

                output.append(character)
                index = next
                continue
            }

            // Code mode (top-level or inside a string interpolation).
            if !stringStack.isEmpty {
                if character == "(" {
                    stringStack[stringStack.count - 1].interpolationParenDepth += 1
                    output.append(character)
                    index = next
                    continue
                }
                if character == ")" {
                    stringStack[stringStack.count - 1].interpolationParenDepth -= 1
                    output.append(character)
                    index = next
                    continue
                }
            }

            // Check for string literal start (plain, multiline, or `#`-delimited).
            if character == "#" || character == "\"" {
                var hashScan = index
                var hashCount = 0
                while hashScan < text.endIndex, text[hashScan] == "#" {
                    hashCount += 1
                    hashScan = text.index(after: hashScan)
                }
                if hashScan < text.endIndex, text[hashScan] == "\"" {
                    if let afterTriple = matchTripleQuote(in: text, from: hashScan) {
                        output.append(contentsOf: text[index..<afterTriple])
                        stringStack.append(
                            StringContext(
                                hashCount: hashCount, isMultiline: true,
                                interpolationParenDepth: 0))
                        index = afterTriple
                        continue
                    }
                    let afterQuote = text.index(after: hashScan)
                    output.append(contentsOf: text[index..<afterQuote])
                    stringStack.append(
                        StringContext(
                            hashCount: hashCount, isMultiline: false,
                            interpolationParenDepth: 0))
                    index = afterQuote
                    continue
                }
            }

            if character == "/", next < text.endIndex {
                if text[next] == "/" {
                    inLineComment = true
                    index = text.index(after: next)
                    continue
                }
                if text[next] == "*" {
                    blockDepth = 1
                    index = text.index(after: next)
                    continue
                }
            }

            output.append(character)
            index = next
        }
        return output
    }

    private static func stripLineComment(from line: String) -> String {
        if isCommentOnlyLine(line) { return "" }
        var index = line.startIndex
        var inString = false
        while index < line.endIndex {
            let character = line[index]
            if inString {
                if character == "\\" {
                    let next = line.index(after: index)
                    index = next < line.endIndex ? line.index(after: next) : line.endIndex
                    continue
                }
                if character == "\"" { inString = false }
                index = line.index(after: index)
                continue
            }
            if character == "\"" {
                inString = true
                index = line.index(after: index)
                continue
            }
            if character == "/" {
                let next = line.index(after: index)
                if next < line.endIndex, line[next] == "/" {
                    return String(line[line.startIndex..<index])
                }
            }
            index = line.index(after: index)
        }
        return line
    }

    private static func nextPrefixMatch(
        in text: String, from start: String.Index, prefixes: [String]
    ) -> Range<String.Index>? {
        var best: Range<String.Index>?
        for prefix in prefixes {
            var search = start
            while let range = text.range(of: prefix, range: search..<text.endIndex) {
                let boundaryOK: Bool
                if range.lowerBound == text.startIndex {
                    boundaryOK = true
                } else {
                    let prev = text[text.index(before: range.lowerBound)]
                    boundaryOK = !prev.isLetter && !prev.isNumber && prev != "_"
                }
                if boundaryOK, !isInsideStringLiteral(at: range.lowerBound, in: text) {
                    if best == nil || range.lowerBound < best!.lowerBound { best = range }
                    break
                }
                search = range.upperBound
            }
        }
        return best
    }

    private static func isInsideStringLiteral(at target: String.Index, in text: String) -> Bool {
        let lineStart =
            text[text.startIndex..<target].lastIndex(of: "\n").map { text.index(after: $0) }
            ?? text.startIndex
        var index = lineStart
        var inString = false
        while index < target {
            let character = text[index]
            if inString && character == "\\" {
                let next = text.index(after: index)
                index = next < target ? text.index(after: next) : target
                continue
            }
            if character == "\"" { inString.toggle() }
            index = text.index(after: index)
        }
        return inString
    }

    private static func balancedParenEnd(
        in text: String, openParen: String.Index
    ) -> String.Index {
        var index = text.index(after: openParen)
        var depth = 1
        while index < text.endIndex, depth > 0 {
            let character = text[index]
            if character == "\"" {
                index = skipStringLiteral(in: text, from: index)
                continue
            }
            if character == "(" { depth += 1 }
            if character == ")" { depth -= 1 }
            index = text.index(after: index)
        }
        return index
    }

    private static func skipStringLiteral(in text: String, from quote: String.Index) -> String.Index
    {
        var index: String.Index
        var stringStack: [StringContext]
        if let afterTriple = matchTripleQuote(in: text, from: quote) {
            index = afterTriple
            stringStack = [
                StringContext(hashCount: 0, isMultiline: true, interpolationParenDepth: 0)
            ]
        } else {
            index = text.index(after: quote)
            stringStack = [
                StringContext(hashCount: 0, isMultiline: false, interpolationParenDepth: 0)
            ]
        }

        while index < text.endIndex, let top = stringStack.last {
            let character = text[index]
            let next = text.index(after: index)

            if top.interpolationParenDepth == 0 {
                if character == "\\",
                    let afterHashes = matchHashes(in: text, from: next, count: top.hashCount),
                    afterHashes < text.endIndex
                {
                    if text[afterHashes] == "(" {
                        stringStack[stringStack.count - 1].interpolationParenDepth = 1
                        index = text.index(after: afterHashes)
                        continue
                    }
                    index = text.index(after: afterHashes)
                    continue
                }
                if top.isMultiline,
                    let afterQuotes = matchTripleQuote(in: text, from: index),
                    let afterClosing = matchHashes(
                        in: text, from: afterQuotes, count: top.hashCount)
                {
                    stringStack.removeLast()
                    index = afterClosing
                    continue
                }
                if !top.isMultiline {
                    if character == "\"",
                        let afterClosing = matchHashes(in: text, from: next, count: top.hashCount)
                    {
                        stringStack.removeLast()
                        index = afterClosing
                        continue
                    }
                    if character == "\n" {
                        stringStack.removeLast()
                        index = next
                        continue
                    }
                }
                index = next
                continue
            }

            // Inside an interpolation expression.
            if character == "(" {
                stringStack[stringStack.count - 1].interpolationParenDepth += 1
                index = next
                continue
            }
            if character == ")" {
                stringStack[stringStack.count - 1].interpolationParenDepth -= 1
                index = next
                continue
            }
            if character == "#" || character == "\"" {
                var hashScan = index
                var hashCount = 0
                while hashScan < text.endIndex, text[hashScan] == "#" {
                    hashCount += 1
                    hashScan = text.index(after: hashScan)
                }
                if hashScan < text.endIndex, text[hashScan] == "\"" {
                    if let afterTriple = matchTripleQuote(in: text, from: hashScan) {
                        stringStack.append(
                            StringContext(
                                hashCount: hashCount, isMultiline: true,
                                interpolationParenDepth: 0))
                        index = afterTriple
                        continue
                    }
                    stringStack.append(
                        StringContext(
                            hashCount: hashCount, isMultiline: false,
                            interpolationParenDepth: 0))
                    index = text.index(after: hashScan)
                    continue
                }
            }
            index = next
        }
        return index
    }

    private static func expressionEnd(in text: String, from start: String.Index) -> String.Index {
        var index = start
        var parenDepth = 0
        var lastNonWhitespace: Character?
        while index < text.endIndex {
            let character = text[index]
            if character == "\"" {
                index = skipStringLiteral(in: text, from: index)
                lastNonWhitespace = "\""
                continue
            }
            if character == "(" { parenDepth += 1 }
            if character == ")" {
                if parenDepth == 0 { break }
                parenDepth -= 1
            }
            if parenDepth == 0, character == "," || character == "}" || character == ";" { break }
            if parenDepth == 0, character == "\n" {
                let continues =
                    lastNonWhitespace == nil
                    || lastNonWhitespace == "="
                    || lastNonWhitespace == ":"
                    || lastNonWhitespace == "?"
                    || lastNonWhitespace == "+"
                    || lastNonWhitespace == "-"
                    || lastNonWhitespace == "*"
                    || lastNonWhitespace == "/"
                if !continues { break }
            } else if !character.isWhitespace {
                lastNonWhitespace = character
            }
            index = text.index(after: index)
        }
        return index
    }

    private static func callArgument(of span: String, prefix: String) -> String? {
        guard span.hasPrefix(prefix), span.hasSuffix(")") else { return nil }
        let start = span.index(span.startIndex, offsetBy: prefix.count)
        let end = span.index(before: span.endIndex)
        guard start <= end else { return nil }
        return span[start..<end].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func collapseWhitespace(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// Every *number* in `line` that is a real literal rather than part of an
    /// identifier — `12`, `0.15`, `1.5`. `s1`, `paper2` and `green900` are names,
    /// not numbers, so their digits are skipped.
    ///
    /// The whole line is scanned, not just a leading argument: the app's compact
    /// button writes its size as `compact ? 12 : 14`, so a gate that read only
    /// the first token would score that illegal 14 as compliant.
    static func numberLiterals(in line: String) -> [Double] {
        var found: [Double] = []
        var index = line.startIndex
        var previous: Character?
        while index < line.endIndex {
            guard line[index].isNumber else {
                previous = line[index]
                index = line.index(after: index)
                continue
            }
            // Digits glued to an identifier belong to it: `s1`, `paper2`.
            let attached = previous.map { $0.isLetter || $0 == "_" } ?? false
            var token = ""
            var seenPoint = false
            var scan = index
            while scan < line.endIndex {
                let character = line[scan]
                if character.isNumber {
                    token.append(character)
                    scan = line.index(after: scan)
                    continue
                }
                // A single decimal point, and only with a digit behind it, so
                // `0.15` stays one number and `view.frame` ends the token.
                let next = line.index(after: scan)
                let followedByDigit = next < line.endIndex && line[next].isNumber
                guard character == ".", !seenPoint, followedByDigit else { break }
                seenPoint = true
                token.append(character)
                scan = next
            }
            if !attached, let value = Double(token) { found.append(value) }
            previous = line[line.index(before: scan)]
            index = scan
        }
        return found
    }

    /// Every whole number in `line`, for the gates that speak in points.
    static func integerLiterals(in line: String) -> [Int] {
        numberLiterals(in: line).filter { $0 == $0.rounded() }.map { Int($0) }
    }

    // MARK: - Localization keys

    /// One `L10n.localized("…")` call whose key is a plain literal.
    struct LocalizedKey: Hashable {
        let key: String
        let anchor: String
    }

    /// Every literal key passed to `L10n.localized(…)` anywhere in the app.
    ///
    /// Two details make this trustworthy rather than a grep:
    ///
    /// * **Adjacent literals are joined.** Several long strings are written as
    ///   `"one " + "two"` to stay inside the line limit; the key Swift actually
    ///   looks up is the concatenation, so a per-literal scan would report three
    ///   phantom missing keys that are really one present one.
    /// * **Computed keys are skipped.** `L10n.localized(policy?.shortLabel ?? "")`
    ///   has no literal key to check, and reading its `""` fallback as a key would
    ///   report an empty string as permanently missing from the table.
    static func localizedKeys() throws -> [LocalizedKey] {
        var found: [LocalizedKey] = []
        for file in try allFiles() {
            let text = file.lines.joined(separator: "\n")
            var cursor = text.startIndex
            while let call = text.range(of: "L10n.localized(", range: cursor..<text.endIndex) {
                cursor = call.upperBound
                guard let key = literalArgument(in: text, from: call.upperBound) else { continue }
                let preceding = text[text.startIndex..<call.lowerBound]
                let line = preceding.filter { $0 == "\n" }.count + 1
                found.append(LocalizedKey(key: key, anchor: file.anchor(line)))
            }
        }
        return found
    }

    /// The first argument at `start`, if it is built only from string literals.
    /// Returns nil for a computed key, or for a call with no literal at all.
    private static func literalArgument(in text: String, from start: String.Index) -> String? {
        var index = start
        var depth = 1
        var literal = ""
        var sawLiteral = false
        var sawIdentifier = false
        while index < text.endIndex, depth > 0 {
            let character = text[index]
            if character == "\"" {
                index = text.index(after: index)
                while index < text.endIndex, text[index] != "\"" {
                    if text[index] == "\\" {
                        literal.append(text[index])
                        index = text.index(after: index)
                        if index == text.endIndex { break }
                    }
                    literal.append(text[index])
                    index = text.index(after: index)
                }
                sawLiteral = true
                if index < text.endIndex { index = text.index(after: index) }
                continue
            }
            if character == "(" { depth += 1 }
            if character == ")" {
                depth -= 1
                if depth == 0 { break }
            }
            // A top-level comma ends the key argument; the rest are format values.
            if character == ",", depth == 1 { break }
            if character.isLetter { sawIdentifier = true }
            index = text.index(after: index)
        }
        guard sawLiteral, !sawIdentifier else { return nil }
        return unescape(literal)
    }

    /// Resolves the escapes Swift source uses into the characters a `.strings`
    /// table stores literally — the two sides of the compiler must agree, or every
    /// curly apostrophe in the app reads as a missing key.
    static func unescape(_ source: String) -> String {
        var output = ""
        var index = source.startIndex
        while index < source.endIndex {
            guard source[index] == "\\", source.index(after: index) < source.endIndex else {
                output.append(source[index])
                index = source.index(after: index)
                continue
            }
            let escape = source[source.index(after: index)]
            var next = source.index(index, offsetBy: 2)
            switch escape {
            case "u":
                guard next < source.endIndex, source[next] == "{",
                    let close = source[next...].firstIndex(of: "}"),
                    let value = UInt32(source[source.index(after: next)..<close], radix: 16),
                    let unicode = Unicode.Scalar(value)
                else {
                    output.append(escape)
                    break
                }
                output.append(Character(unicode))
                next = source.index(after: close)
            case "n": output.append("\n")
            case "t": output.append("\t")
            default: output.append(escape)
            }
            index = next
        }
        return output
    }

    enum ScannerError: Error, CustomStringConvertible {
        case unreadableTree(String)

        var description: String {
            switch self {
            case .unreadableTree(let path): return "SourceScanner could not read \(path)"
            }
        }
    }
}
