import XCTest

final class SourceScannerTests: XCTestCase {

    private static let typeLadder: Set<Int> = [
        10, 12, 13, 16, 20, 25, 31, 39, 49, 61, 76, 95, 119, 149, 186, 233,
    ]

    func testCallSpansCatchesMultilineScaledFont() {
        let file = SourceScanner.SourceFile(
            relativePath: "Views/Sample.swift",
            lines: [
                "struct Sample: View {",
                "    var body: some View {",
                "        Text(\"Sleep Now\")",
                "            .scaledFont(",
                "                compact ? 12 : 14, weight: .medium, relativeTo: .callout",
                "            )",
                "            .scaledFont(",
                "                16, weight: .semibold",
                "            )",
                "    }",
                "}",
            ]
        )

        let offLadder = SourceScanner.callSpans(
            in: file, matching: ["scaledFont(", "system("]
        ) { span in
            guard span.hasPrefix("scaledFont(") || span.contains("size:") else { return false }
            return SourceScanner.integerLiterals(in: span).contains {
                !Self.typeLadder.contains($0)
            }
        }

        XCTAssertEqual(offLadder.count, 1)
        XCTAssertEqual(offLadder.first?.anchor, "Views/Sample.swift:4")
        XCTAssertTrue(offLadder.first?.line.contains("compact ? 12 : 14") == true)
    }

    func testCallSpansCatchesMultilineSystemSizeAndIgnoresComments() {
        let file = SourceScanner.SourceFile(
            relativePath: "Views/Sample.swift",
            lines: [
                "// .scaledFont(14) in a comment must be ignored",
                "let ok = Font.system(size: 16, weight: .regular) // was 15",
                "let bad = Font.system(",
                "    size: 15,",
                "    weight: .semibold",
                ")",
            ]
        )

        let offLadder = SourceScanner.callSpans(
            in: file, matching: ["scaledFont(", "system("]
        ) { span in
            guard span.hasPrefix("scaledFont(") || span.contains("size:") else { return false }
            return SourceScanner.integerLiterals(in: span).contains {
                !Self.typeLadder.contains($0)
            }
        }

        XCTAssertEqual(offLadder.count, 1)
        XCTAssertEqual(offLadder.first?.anchor, "Views/Sample.swift:3")
    }

    func testIndirectFontSizeCatchesHeadlineSizeAndFontSizeProperties() {
        let file = SourceScanner.SourceFile(
            relativePath: "Views/ThemeSample.swift",
            lines: [
                "struct ThemeSample {",
                "    var headlineSize: CGFloat",
                "    var popoverWidth: CGFloat = 372",
                "    var cardRadius: CGFloat = 10",
                "    static let custom = ThemeSample(",
                "        headlineSize: 17",
                "    )",
                "    static let compliant = ThemeSample(",
                "        headlineSize: 16",
                "    )",
                "    static let titleFontSize: CGFloat = 15",
                "    func mutate() {",
                "        theme.headlineSize = 17",
                "    }",
                "}",
            ]
        )

        let offLadder = SourceScanner.indirectFontSizeHits(in: file) { sizes in
            sizes.contains { !Self.typeLadder.contains($0) }
        }

        XCTAssertEqual(
            offLadder.map(\.anchor),
            [
                "Views/ThemeSample.swift:6",
                "Views/ThemeSample.swift:11",
                "Views/ThemeSample.swift:13",
            ]
        )
    }

    func testSemanticFontScanCatchesDottedBareAndMultilineCaptionCalls() {
        let file = SourceScanner.SourceFile(
            relativePath: "Views/FontSample.swift",
            lines: [
                "extension View {",
                "    func captionHelper() -> some View {",
                "        font(.caption)",
                "    }",
                "}",
                "struct FontSample: View {",
                "    var body: some View {",
                "        VStack {",
                "            Text(\"a\").font(.caption2)",
                "            Text(\"b\").font(",
                "                .headline",
                "            )",
                "            Text(\"ok1\").font(HarfFont.caption)",
                "            Text(\"ok2\").font(.system(size: 12))",
                "            Text(\"ok3\").scaledFont(12, relativeTo: .caption)",
                "        }",
                "    }",
                "}",
            ]
        )

        let hits = SourceScanner.callSpans(in: file, matching: ["font("]) {
            SourceScanner.isSemanticFontCall($0)
        }

        XCTAssertEqual(
            hits.map(\.anchor),
            [
                "Views/FontSample.swift:3",
                "Views/FontSample.swift:9",
                "Views/FontSample.swift:10",
            ]
        )
    }

    func testSecondaryForegroundStyleScanCatchesDottedBareAndMultilineCalls() {
        let file = SourceScanner.SourceFile(
            relativePath: "Views/StyleSample.swift",
            lines: [
                "extension View {",
                "    func mutedHelper() -> some View {",
                "        font(.caption).foregroundStyle(.secondary)",
                "    }",
                "    func bareMuted() -> some View {",
                "        foregroundStyle(.secondary)",
                "    }",
                "}",
                "struct StyleSample: View {",
                "    var body: some View {",
                "        VStack {",
                "            Text(\"a\").foregroundStyle(",
                "                .secondary",
                "            )",
                "            Text(\"ok1\").foregroundStyle(Color.ink3)",
                "            Text(\"ok2\").foregroundStyle(Rank.secondary == .secondary ? Color.ink1 : Color.ink2)",
                "        }",
                "    }",
                "}",
            ]
        )

        let hits = SourceScanner.callSpans(in: file, matching: ["foregroundStyle("]) {
            SourceScanner.usesSecondaryForegroundStyle($0)
        }

        XCTAssertEqual(
            hits.map(\.anchor),
            [
                "Views/StyleSample.swift:3",
                "Views/StyleSample.swift:6",
                "Views/StyleSample.swift:12",
            ]
        )
    }

    func testRawSpacingLiteralScanCatchesPaddingAndSpacingLiterals() {
        let file = SourceScanner.SourceFile(
            relativePath: "Views/SpacingSample.swift",
            lines: [
                "// .padding(8) and spacing: 6 in comments must be ignored",
                "struct SpacingSample: View {",
                "    var body: some View {",
                "        VStack(alignment: .leading, spacing: 3) {",
                "            HStack(spacing: 0) { EmptyView() }",
                "            HStack(spacing: Space.s2) { EmptyView() }",
                "            Text(\"a\").padding(8)",
                "            Text(\"b\").padding(",
                "                .vertical, compact ? 6 : 9",
                "            )",
                "            Text(\"c\").padding(.horizontal)",
                "            Text(\"d\").padding(.top, theme.usesCards ? 0 : Space.s2)",
                "        }",
                "    }",
                "    static let config = (rowGap: 6, contentInset: 14)",
                "    static let compliant = (rowGap: Space.s2, contentInset: Space.s4)",
                "}",
            ]
        )

        let hits = SourceScanner.rawSpacingLiteralHits(in: file)

        XCTAssertEqual(
            hits.map(\.anchor),
            [
                "Views/SpacingSample.swift:7",
                "Views/SpacingSample.swift:8",
                "Views/SpacingSample.swift:4",
                "Views/SpacingSample.swift:15",
            ]
        )
    }

    func testSemanticFontScanCatchesQualifiedFontSpellings() {
        let file = SourceScanner.SourceFile(
            relativePath: "Views/QualifiedFontSample.swift",
            lines: [
                "struct QualifiedFontSample: View {",
                "    var body: some View {",
                "        VStack {",
                "            Text(\"a\").font(Font.caption)",
                "            Text(\"b\").font(SwiftUI.Font.headline)",
                "            Text(\"c\").font(Font.body.weight(.medium))",
                "            Text(\"ok1\").font(HarfFont.caption)",
                "            Text(\"ok2\").font(Font.system(size: 12))",
                "        }",
                "    }",
                "}",
            ]
        )

        let hits = SourceScanner.callSpans(in: file, matching: ["font("]) {
            SourceScanner.isSemanticFontCall($0)
        }

        XCTAssertEqual(
            hits.map(\.anchor),
            [
                "Views/QualifiedFontSample.swift:4",
                "Views/QualifiedFontSample.swift:5",
                "Views/QualifiedFontSample.swift:6",
            ]
        )
    }

    func testSecondaryForegroundStyleScanCatchesQualifiedSecondarySpellings() {
        let file = SourceScanner.SourceFile(
            relativePath: "Views/QualifiedStyleSample.swift",
            lines: [
                "struct QualifiedStyleSample: View {",
                "    var body: some View {",
                "        VStack {",
                "            Text(\"a\").foregroundStyle(Color.secondary)",
                "            Text(\"b\").foregroundStyle(SwiftUI.Color.secondary)",
                "            Text(\"c\").foregroundStyle(HierarchicalShapeStyle.secondary)",
                "            Text(\"ok1\").foregroundStyle(Color.ink3)",
                "            Text(\"ok2\").foregroundStyle(Rank.secondary == .secondary ? Color.ink1 : Color.ink2)",
                "        }",
                "    }",
                "}",
            ]
        )

        let hits = SourceScanner.callSpans(in: file, matching: ["foregroundStyle("]) {
            SourceScanner.usesSecondaryForegroundStyle($0)
        }

        XCTAssertEqual(
            hits.map(\.anchor),
            [
                "Views/QualifiedStyleSample.swift:4",
                "Views/QualifiedStyleSample.swift:5",
                "Views/QualifiedStyleSample.swift:6",
            ]
        )
    }

    func testIndirectFontSizeAndSpacingScansCatchMultilineAssignments() {
        let fontFile = SourceScanner.SourceFile(
            relativePath: "Views/MultilineFontSample.swift",
            lines: [
                "struct MultilineFontSample {",
                "    static let titleFontSize: CGFloat =",
                "        15",
                "    static let custom = ThemeSample(",
                "        headlineSize:",
                "            17",
                "    )",
                "    static let compliant: CGFloat =",
                "        16",
                "    /* static let bodyFontSize: CGFloat =",
                "        15 */",
                "    func check(_ titleFontSize: CGFloat) -> Bool {",
                "        if titleFontSize ==",
                "            15 { return true }",
                "        return false",
                "    }",
                "}",
            ]
        )

        let fontHits = SourceScanner.indirectFontSizeHits(in: fontFile) { sizes in
            sizes.contains { !Self.typeLadder.contains($0) }
        }
        XCTAssertEqual(
            fontHits.map(\.anchor),
            [
                "Views/MultilineFontSample.swift:2",
                "Views/MultilineFontSample.swift:5",
            ]
        )

        let spacingFile = SourceScanner.SourceFile(
            relativePath: "Views/MultilineSpacingSample.swift",
            lines: [
                "struct MultilineSpacingSample: View {",
                "    var body: some View {",
                "        VStack(",
                "            spacing:",
                "                6",
                "        ) {",
                "            EmptyView()",
                "        }",
                "    }",
                "    static let rowGap: CGFloat =",
                "        14",
                "    /* let spacing =",
                "        6 */",
                "    func check(_ spacing: CGFloat) -> Bool {",
                "        if spacing ==",
                "            2 { return true }",
                "        return false",
                "    }",
                "}",
            ]
        )

        let spacingHits = SourceScanner.rawSpacingLiteralHits(in: spacingFile)
        XCTAssertEqual(
            spacingHits.map(\.anchor),
            [
                "Views/MultilineSpacingSample.swift:4",
                "Views/MultilineSpacingSample.swift:10",
            ]
        )
    }

    func testCommentStripperPreservesSpaceBetweenBlockCommentSeparatedTokens() {
        let file = SourceScanner.SourceFile(
            relativePath: "Views/BlockCommentTokenBoundary.swift",
            lines: [
                "struct BlockCommentTokenBoundary {",
                "    let/* note */spacing = 6",
                "    let/* outer /* inner */ */titleFontSize = 15",
                "}",
            ]
        )

        let spacingHits = SourceScanner.rawSpacingLiteralHits(in: file)
        XCTAssertEqual(spacingHits.map(\.anchor), ["Views/BlockCommentTokenBoundary.swift:2"])

        let fontHits = SourceScanner.indirectFontSizeHits(in: file) { sizes in
            sizes.contains { !Self.typeLadder.contains($0) }
        }
        XCTAssertEqual(fontHits.map(\.anchor), ["Views/BlockCommentTokenBoundary.swift:3"])
    }

    func testCommentStripperHandlesCRLFLineEndings() {
        let crlfSource = "// header\r\nlet rowGap = 14\r\nlet titleFontSize = 15"
        let fileFromSplit = SourceScanner.SourceFile(
            relativePath: "Views/CRLFSample.swift",
            lines: crlfSource.components(separatedBy: "\n")
        )
        let fileRaw = SourceScanner.SourceFile(
            relativePath: "Views/CRLFSample.swift",
            lines: [crlfSource]
        )

        for file in [fileFromSplit, fileRaw] {
            let spacingHits = SourceScanner.rawSpacingLiteralHits(in: file)
            XCTAssertEqual(spacingHits.map(\.anchor), ["Views/CRLFSample.swift:2"])

            let fontHits = SourceScanner.indirectFontSizeHits(in: file) { sizes in
                sizes.contains { !Self.typeLadder.contains($0) }
            }
            XCTAssertEqual(fontHits.map(\.anchor), ["Views/CRLFSample.swift:3"])
        }
    }

    func testCommentStripperHandlesCommentMarkersInsideNestedStringInterpolation() {
        let file = SourceScanner.SourceFile(
            relativePath: "Views/NestedInterpolationSample.swift",
            lines: [
                "struct NestedInterpolationSample {",
                "    let a = \"prefix \\(label(\"x /* y\")) suffix\"",
                "    let b = \"outer \\(\"mid \\(label(\"inner // z /* w\"))\") tail\"",
                "    let c = \"with real comment \\(/* spacing = 9 */ ok)\"",
                "    let rowGap = 14",
                "    let titleFontSize = 15",
                "}",
            ]
        )

        let spacingHits = SourceScanner.rawSpacingLiteralHits(in: file)
        XCTAssertEqual(spacingHits.map(\.anchor), ["Views/NestedInterpolationSample.swift:5"])

        let fontHits = SourceScanner.indirectFontSizeHits(in: file) { sizes in
            sizes.contains { !Self.typeLadder.contains($0) }
        }
        XCTAssertEqual(fontHits.map(\.anchor), ["Views/NestedInterpolationSample.swift:6"])
    }

    func testRawStringWithQuoteAndFakeAssignmentDoesNotTriggerOrSwallowNextLine() {
        let file = SourceScanner.SourceFile(
            relativePath: "Views/RawStringSample.swift",
            lines: [
                ##"let sample = #"literal " // spacing = 6"#"##,
                "let rowGap = 14",
                "let titleFontSize = 15",
            ]
        )

        let spacingHits = SourceScanner.rawSpacingLiteralHits(in: file)
        XCTAssertEqual(spacingHits.map(\.anchor), ["Views/RawStringSample.swift:2"])

        let fontHits = SourceScanner.indirectFontSizeHits(in: file) { sizes in
            sizes.contains { !Self.typeLadder.contains($0) }
        }
        XCTAssertEqual(fontHits.map(\.anchor), ["Views/RawStringSample.swift:3"])
    }

    func testNestedRawInterpolationWithInnerQuoteDoesNotHideSameLineDeclaration() {
        let file = SourceScanner.SourceFile(
            relativePath: "Views/NestedRawInterpolationSample.swift",
            lines: [
                ##"let sample = #"outer \#(String(#"inner " spacing = 6"#)) tail"#; let rowGap = 14; let titleFontSize = 15"##
            ]
        )

        let spacingHits = SourceScanner.rawSpacingLiteralHits(in: file)
        XCTAssertEqual(
            spacingHits.map(\.anchor), ["Views/NestedRawInterpolationSample.swift:1"])

        let fontHits = SourceScanner.indirectFontSizeHits(in: file) { sizes in
            sizes.contains { !Self.typeLadder.contains($0) }
        }
        XCTAssertEqual(
            fontHits.map(\.anchor), ["Views/NestedRawInterpolationSample.swift:1"])
    }

    func testNestedStringInterpolationWithLineCommentDoesNotHideSameLinePaddingCall() {
        let file = SourceScanner.SourceFile(
            relativePath: "Views/NestedInterpolationPaddingSample.swift",
            lines: [
                "let sample = \"outer \\(String(\"embedded // x\")) tail\"; view.padding(6)"
            ]
        )

        let spacingHits = SourceScanner.rawSpacingLiteralHits(in: file)
        XCTAssertEqual(
            spacingHits.map(\.anchor), ["Views/NestedInterpolationPaddingSample.swift:1"])
    }
}
