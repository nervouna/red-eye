import AppKit
import SwiftUI

enum CodeSyntaxLanguage: Equatable, Sendable {
    case swift
    case typeScript
    case python
    case bash
    case json
    case rust
    case go
    case yaml
    case diff

    init?(rawLanguage: String) {
        let normalized = rawLanguage
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .first
            .map(String.init) ?? ""

        switch normalized {
        case "swift":
            self = .swift
        case "ts", "typescript", "tsx", "js", "javascript", "jsx", "mjs", "cjs":
            self = .typeScript
        case "python", "py":
            self = .python
        case "bash", "sh", "zsh", "shell":
            self = .bash
        case "json", "jsonc":
            self = .json
        case "rust", "rs":
            self = .rust
        case "go", "golang":
            self = .go
        case "yaml", "yml":
            self = .yaml
        case "diff", "patch":
            self = .diff
        default:
            return nil
        }
    }
}

enum CodeTokenKind: Equatable, Sendable {
    case plain
    case keyword
    case string
    case comment
    case number
    case type
    case punctuation
    case diffAdded
    case diffRemoved
    case diffHeader
}

struct CodeToken: Equatable, Sendable {
    let range: Range<String.Index>
    let kind: CodeTokenKind
}

enum CodeSyntaxHighlighter {
    static let maxHighlightBytes = 65_536

    static func isSupported(_ language: String) -> Bool {
        CodeSyntaxLanguage(rawLanguage: language) != nil
    }

    static func languageForPath(_ path: String) -> String {
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        switch ext {
        case "swift": return "swift"
        case "ts", "tsx": return "ts"
        case "js", "jsx", "mjs", "cjs": return "js"
        case "py": return "python"
        case "sh", "bash", "zsh": return "bash"
        case "json": return "json"
        case "rs": return "rust"
        case "go": return "go"
        case "yml", "yaml": return "yaml"
        case "diff", "patch": return "diff"
        default: return ""
        }
    }

    static func tokenize(_ code: String, language: String) -> [CodeToken] {
        guard !code.isEmpty,
              code.utf8.count <= maxHighlightBytes,
              let resolved = CodeSyntaxLanguage(rawLanguage: language) else {
            return []
        }

        switch resolved {
        case .diff:
            return tokenizeDiff(code)
        case .json:
            return tokenizeJSON(code)
        case .yaml:
            return tokenizeYAML(code)
        case .swift, .typeScript, .python, .bash, .rust, .go:
            return tokenizeCode(code, language: resolved)
        }
    }

    static func highlight(_ code: String, language: String) -> AttributedString {
        let tokens = tokenize(code, language: language)
        guard !tokens.isEmpty else {
            return AttributedString(code)
        }

        var result = AttributedString()
        var cursor = code.startIndex

        for token in tokens {
            if cursor < token.range.lowerBound {
                result += AttributedString(String(code[cursor..<token.range.lowerBound]))
            }
            var segment = AttributedString(String(code[token.range]))
            if let color = color(for: token.kind) {
                segment.foregroundColor = color
            }
            result += segment
            cursor = token.range.upperBound
        }

        if cursor < code.endIndex {
            result += AttributedString(String(code[cursor..<code.endIndex]))
        }
        return result
    }

    private static func tokenizeDiff(_ code: String) -> [CodeToken] {
        var tokens: [CodeToken] = []
        var lineStart = code.startIndex

        while lineStart < code.endIndex {
            let lineEnd = code[lineStart...].firstIndex(of: "\n") ?? code.endIndex
            let line = code[lineStart..<lineEnd]
            if lineStart < lineEnd {
                let kind: CodeTokenKind?
                if line.hasPrefix("@@") || line.hasPrefix("diff ") || line.hasPrefix("index ")
                    || line.hasPrefix("--- ") || line.hasPrefix("+++ ")
                    || line == "---" || line == "+++" {
                    kind = .diffHeader
                } else if line.hasPrefix("+") {
                    kind = .diffAdded
                } else if line.hasPrefix("-") {
                    kind = .diffRemoved
                } else {
                    kind = nil
                }
                if let kind {
                    tokens.append(CodeToken(range: lineStart..<lineEnd, kind: kind))
                }
            }
            lineStart = lineEnd < code.endIndex ? code.index(after: lineEnd) : code.endIndex
        }
        return tokens
    }

    private static func tokenizeJSON(_ code: String) -> [CodeToken] {
        var tokens: [CodeToken] = []
        var index = code.startIndex

        while index < code.endIndex {
            let ch = code[index]
            if ch.isWhitespace {
                index = code.index(after: index)
                continue
            }
            if ch == "\"" {
                let end = scanQuotedString(in: code, from: index, quote: "\"", allowNewline: false)
                var lookahead = end
                while lookahead < code.endIndex, code[lookahead].isWhitespace {
                    lookahead = code.index(after: lookahead)
                }
                let isKey = lookahead < code.endIndex && code[lookahead] == ":"
                tokens.append(CodeToken(range: index..<end, kind: isKey ? .type : .string))
                index = end
                continue
            }
            if ch == "-" || ch.isASCII && ch.isNumber {
                if let end = scanNumber(in: code, from: index) {
                    tokens.append(CodeToken(range: index..<end, kind: .number))
                    index = end
                    continue
                }
            }
            if isIdentifierStart(ch) {
                let end = scanIdentifier(in: code, from: index)
                let word = code[index..<end]
                if word == "true" || word == "false" || word == "null" {
                    tokens.append(CodeToken(range: index..<end, kind: .keyword))
                }
                index = end
                continue
            }
            if isPunctuation(ch) {
                let next = code.index(after: index)
                tokens.append(CodeToken(range: index..<next, kind: .punctuation))
                index = next
                continue
            }
            index = code.index(after: index)
        }
        return tokens
    }

    private static func tokenizeYAML(_ code: String) -> [CodeToken] {
        var tokens: [CodeToken] = []
        var index = code.startIndex

        while index < code.endIndex {
            let ch = code[index]
            if ch.isWhitespace {
                index = code.index(after: index)
                continue
            }
            if ch == "#" {
                let atLineStart = index == code.startIndex || code[code.index(before: index)].isWhitespace
                if atLineStart {
                    let end = code[index...].firstIndex(of: "\n") ?? code.endIndex
                    tokens.append(CodeToken(range: index..<end, kind: .comment))
                    index = end
                    continue
                }
            }
            if ch == "\"" || ch == "'" {
                let end = scanQuotedString(in: code, from: index, quote: ch, allowNewline: false)
                tokens.append(CodeToken(range: index..<end, kind: .string))
                index = end
                continue
            }
            if (ch == "-" || (ch.isASCII && ch.isNumber)), let end = scanNumber(in: code, from: index) {
                let nextIsDelimiter = end == code.endIndex || code[end].isWhitespace || isPunctuation(code[end])
                if nextIsDelimiter {
                    tokens.append(CodeToken(range: index..<end, kind: .number))
                    index = end
                    continue
                }
            }
            if isIdentifierStart(ch) {
                let end = scanYAMLKeyOrWord(in: code, from: index)
                if end < code.endIndex, code[end] == ":" {
                    let afterColon = code.index(after: end)
                    if afterColon == code.endIndex || code[afterColon].isWhitespace {
                        tokens.append(CodeToken(range: index..<end, kind: .type))
                        tokens.append(CodeToken(range: end..<afterColon, kind: .punctuation))
                        index = afterColon
                        continue
                    }
                }
                let word = String(code[index..<end])
                if yamlKeywords.contains(word) {
                    tokens.append(CodeToken(range: index..<end, kind: .keyword))
                }
                index = end
                continue
            }
            if isPunctuation(ch) {
                let next = code.index(after: index)
                tokens.append(CodeToken(range: index..<next, kind: .punctuation))
                index = next
                continue
            }
            index = code.index(after: index)
        }
        return tokens
    }

    private static func tokenizeCode(_ code: String, language: CodeSyntaxLanguage) -> [CodeToken] {
        var tokens: [CodeToken] = []
        var index = code.startIndex
        let keywords = keywordSet(for: language)
        let types = typeSet(for: language)

        while index < code.endIndex {
            let ch = code[index]
            if ch.isWhitespace {
                index = code.index(after: index)
                continue
            }

            if usesHashComments(language), ch == "#" {
                let end = code[index...].firstIndex(of: "\n") ?? code.endIndex
                tokens.append(CodeToken(range: index..<end, kind: .comment))
                index = end
                continue
            }

            if usesSlashComments(language), ch == "/" {
                let next = code.index(after: index)
                if next < code.endIndex, code[next] == "/" {
                    let end = code[index...].firstIndex(of: "\n") ?? code.endIndex
                    tokens.append(CodeToken(range: index..<end, kind: .comment))
                    index = end
                    continue
                }
                if next < code.endIndex, code[next] == "*" {
                    let end = scanBlockComment(
                        in: code,
                        from: index,
                        allowNesting: language == .swift || language == .rust
                    )
                    tokens.append(CodeToken(range: index..<end, kind: .comment))
                    index = end
                    continue
                }
            }

            if (language == .swift || language == .python),
               code[index...].hasPrefix("\"\"\"") {
                let end = scanTripleQuotedString(in: code, from: index, delimiter: "\"\"\"")
                tokens.append(CodeToken(range: index..<end, kind: .string))
                index = end
                continue
            }

            if language == .python, code[index...].hasPrefix("'''") {
                let end = scanTripleQuotedString(in: code, from: index, delimiter: "'''")
                tokens.append(CodeToken(range: index..<end, kind: .string))
                index = end
                continue
            }

            if ch == "\"" {
                let end = scanQuotedString(in: code, from: index, quote: "\"", allowNewline: false)
                tokens.append(CodeToken(range: index..<end, kind: .string))
                index = end
                continue
            }

            if ch == "'" {
                if language == .rust {
                    let afterQuote = code.index(after: index)
                    if afterQuote < code.endIndex, isIdentifierStart(code[afterQuote]) {
                        let identEnd = scanIdentifier(in: code, from: afterQuote)
                        if identEnd < code.endIndex, code[identEnd] == "'" {
                            let end = code.index(after: identEnd)
                            tokens.append(CodeToken(range: index..<end, kind: .string))
                            index = end
                            continue
                        }
                        tokens.append(CodeToken(range: index..<identEnd, kind: .type))
                        index = identEnd
                        continue
                    }
                    let end = scanQuotedString(in: code, from: index, quote: "'", allowNewline: false)
                    tokens.append(CodeToken(range: index..<end, kind: .string))
                    index = end
                    continue
                } else if language != .swift {
                    let end = scanQuotedString(in: code, from: index, quote: "'", allowNewline: false)
                    tokens.append(CodeToken(range: index..<end, kind: .string))
                    index = end
                    continue
                }
            }

            if ch == "`", (language == .typeScript || language == .go || language == .bash) {
                let end = scanQuotedString(in: code, from: index, quote: "`", allowNewline: true)
                tokens.append(CodeToken(range: index..<end, kind: .string))
                index = end
                continue
            }

            if ch.isASCII && ch.isNumber, let end = scanNumber(in: code, from: index) {
                tokens.append(CodeToken(range: index..<end, kind: .number))
                index = end
                continue
            }

            if language == .swift, ch == "@" || ch == "#" {
                let afterPrefix = code.index(after: index)
                if afterPrefix < code.endIndex, isIdentifierStart(code[afterPrefix]) {
                    let end = scanIdentifier(in: code, from: afterPrefix)
                    tokens.append(CodeToken(range: index..<end, kind: .keyword))
                    index = end
                    continue
                }
            }

            if language == .python, ch == "@" {
                let afterAt = code.index(after: index)
                if afterAt < code.endIndex, isIdentifierStart(code[afterAt]) {
                    let end = scanIdentifier(in: code, from: afterAt)
                    tokens.append(CodeToken(range: index..<end, kind: .type))
                    index = end
                    continue
                }
            }

            if isIdentifierStart(ch) {
                let end = scanIdentifier(in: code, from: index)
                let word = String(code[index..<end])
                if keywords.contains(word) {
                    tokens.append(CodeToken(range: index..<end, kind: .keyword))
                } else if types.contains(word) || isPascalCaseType(word) {
                    tokens.append(CodeToken(range: index..<end, kind: .type))
                }
                index = end
                continue
            }

            if isPunctuation(ch) {
                let next = code.index(after: index)
                tokens.append(CodeToken(range: index..<next, kind: .punctuation))
                index = next
                continue
            }

            index = code.index(after: index)
        }
        return tokens
    }

    private static func scanBlockComment(in code: String, from start: String.Index, allowNesting: Bool) -> String.Index {
        var index = code.index(start, offsetBy: 2)
        var depth = 1
        while index < code.endIndex, depth > 0 {
            if allowNesting, code[index...].hasPrefix("/*") {
                depth += 1
                index = code.index(index, offsetBy: 2)
            } else if code[index...].hasPrefix("*/") {
                depth -= 1
                index = code.index(index, offsetBy: 2)
            } else {
                index = code.index(after: index)
            }
        }
        return index
    }

    private static func scanTripleQuotedString(in code: String, from start: String.Index, delimiter: String) -> String.Index {
        var index = code.index(start, offsetBy: 3)
        while index < code.endIndex {
            if code[index] == "\\" {
                let next = code.index(after: index)
                index = next < code.endIndex ? code.index(after: next) : code.endIndex
                continue
            }
            if code[index...].hasPrefix(delimiter) {
                return code.index(index, offsetBy: 3)
            }
            index = code.index(after: index)
        }
        return code.endIndex
    }

    private static func scanQuotedString(
        in code: String,
        from start: String.Index,
        quote: Character,
        allowNewline: Bool
    ) -> String.Index {
        var index = code.index(after: start)
        while index < code.endIndex {
            let ch = code[index]
            if ch == "\\" {
                let next = code.index(after: index)
                index = next < code.endIndex ? code.index(after: next) : code.endIndex
                continue
            }
            if ch == quote {
                return code.index(after: index)
            }
            if !allowNewline, ch == "\n" {
                return index
            }
            index = code.index(after: index)
        }
        return code.endIndex
    }

    private static func scanNumber(in code: String, from start: String.Index) -> String.Index? {
        var index = start
        if code[index] == "-" {
            let next = code.index(after: index)
            guard next < code.endIndex, code[next].isASCII, code[next].isNumber else { return nil }
            index = next
        }
        guard index < code.endIndex, code[index].isASCII, code[index].isNumber else { return nil }

        let next = code.index(after: index)
        if code[index] == "0", next < code.endIndex {
            let prefix = code[next]
            if prefix == "x" || prefix == "X" {
                return scanDigits(in: code, from: code.index(after: next), matching: { $0.isHexDigit || $0 == "_" })
            }
            if prefix == "b" || prefix == "B" {
                return scanDigits(in: code, from: code.index(after: next), matching: { $0 == "0" || $0 == "1" || $0 == "_" })
            }
            if prefix == "o" || prefix == "O" {
                return scanDigits(in: code, from: code.index(after: next), matching: { ("0"..."7").contains($0) || $0 == "_" })
            }
        }

        index = scanDigits(in: code, from: index, matching: { ($0.isASCII && $0.isNumber) || $0 == "_" })
        if index < code.endIndex, code[index] == "." {
            let afterDot = code.index(after: index)
            if afterDot < code.endIndex, code[afterDot].isASCII, code[afterDot].isNumber {
                index = scanDigits(in: code, from: afterDot, matching: { ($0.isASCII && $0.isNumber) || $0 == "_" })
            }
        }
        if index < code.endIndex, code[index] == "e" || code[index] == "E" {
            var expIndex = code.index(after: index)
            if expIndex < code.endIndex, code[expIndex] == "+" || code[expIndex] == "-" {
                expIndex = code.index(after: expIndex)
            }
            if expIndex < code.endIndex, code[expIndex].isASCII, code[expIndex].isNumber {
                index = scanDigits(in: code, from: expIndex, matching: { ($0.isASCII && $0.isNumber) || $0 == "_" })
            }
        }
        return index
    }

    private static func scanDigits(
        in code: String,
        from start: String.Index,
        matching predicate: (Character) -> Bool
    ) -> String.Index {
        var index = start
        while index < code.endIndex, predicate(code[index]) {
            index = code.index(after: index)
        }
        return index
    }

    private static func scanIdentifier(in code: String, from start: String.Index) -> String.Index {
        var index = code.index(after: start)
        while index < code.endIndex, isIdentifierContinue(code[index]) {
            index = code.index(after: index)
        }
        return index
    }

    private static func scanYAMLKeyOrWord(in code: String, from start: String.Index) -> String.Index {
        var index = code.index(after: start)
        while index < code.endIndex, isIdentifierContinue(code[index]) || code[index] == "-" {
            index = code.index(after: index)
        }
        return index
    }

    private static func isIdentifierStart(_ ch: Character) -> Bool {
        ch.isASCII && (ch.isLetter || ch == "_")
    }

    private static func isIdentifierContinue(_ ch: Character) -> Bool {
        ch.isASCII && (ch.isLetter || ch.isNumber || ch == "_")
    }

    private static func isPascalCaseType(_ word: String) -> Bool {
        guard let first = word.first, first.isASCII, first.isUppercase else { return false }
        return word.dropFirst().contains { $0.isASCII && $0.isLowercase }
    }

    private static func isPunctuation(_ ch: Character) -> Bool {
        "{}[]().,:;+-*/=<>!&|?~^%".contains(ch)
    }

    private static func usesHashComments(_ language: CodeSyntaxLanguage) -> Bool {
        language == .python || language == .bash || language == .yaml
    }

    private static func usesSlashComments(_ language: CodeSyntaxLanguage) -> Bool {
        language == .swift || language == .typeScript || language == .rust || language == .go
    }

    private static func keywordSet(for language: CodeSyntaxLanguage) -> Set<String> {
        switch language {
        case .swift: swiftKeywords
        case .typeScript: tsKeywords
        case .python: pythonKeywords
        case .bash: bashKeywords
        case .rust: rustKeywords
        case .go: goKeywords
        case .json, .yaml, .diff: []
        }
    }

    private static func typeSet(for language: CodeSyntaxLanguage) -> Set<String> {
        switch language {
        case .swift: swiftTypes
        case .typeScript: tsTypes
        case .python: pythonTypes
        case .rust: rustTypes
        case .go: goTypes
        case .bash, .json, .yaml, .diff: []
        }
    }

    private static func color(for kind: CodeTokenKind) -> Color? {
        switch kind {
        case .plain: nil
        case .keyword: keywordColor
        case .string: stringColor
        case .comment: commentColor
        case .number: numberColor
        case .type: typeColor
        case .punctuation: punctuationColor
        case .diffAdded: diffAddedColor
        case .diffRemoved: diffRemovedColor
        case .diffHeader: diffHeaderColor
        }
    }

    private static let keywordColor = adaptiveColor(light: 0x9B2393, dark: 0xFC5FA3)
    private static let stringColor = adaptiveColor(light: 0xC41A16, dark: 0xFC6A5D)
    private static let commentColor = adaptiveColor(light: 0x5D6C79, dark: 0x7F8C98)
    private static let numberColor = adaptiveColor(light: 0x1C00CF, dark: 0xD0BF69)
    private static let typeColor = adaptiveColor(light: 0x0F68A0, dark: 0x5DD8FF)
    private static let punctuationColor = adaptiveColor(light: 0x6E7781, dark: 0x8B949E)
    private static let diffAddedColor = adaptiveColor(light: 0x1A7F37, dark: 0x3FB950)
    private static let diffRemovedColor = adaptiveColor(light: 0xCF222E, dark: 0xF85149)
    private static let diffHeaderColor = adaptiveColor(light: 0x0969DA, dark: 0x79C0FF)

    private static func adaptiveColor(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(
                srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: 1
            )
        })
    }

    private static let swiftKeywords: Set<String> = [
        "actor", "as", "async", "await", "break", "case", "catch", "class", "continue",
        "default", "defer", "do", "else", "enum", "extension", "fallthrough", "false",
        "fileprivate", "for", "func", "guard", "if", "import", "in", "init", "inout",
        "internal", "is", "let", "mutating", "nil", "nonisolated", "open", "operator",
        "override", "private", "protocol", "public", "repeat", "rethrows", "return",
        "self", "Self", "some", "any", "static", "struct", "subscript", "super",
        "switch", "throw", "throws", "true", "try", "typealias", "var", "where", "while"
    ]

    private static let swiftTypes: Set<String> = [
        "Any", "AnyObject", "Bool", "Character", "Data", "Date", "Double", "Float",
        "Int", "Int8", "Int16", "Int32", "Int64", "Never", "Result", "Set", "String",
        "Substring", "Task", "UInt", "UInt8", "UInt16", "UInt32", "UInt64", "URL",
        "UUID", "Void", "AttributedString", "CGFloat", "View"
    ]

    private static let tsKeywords: Set<String> = [
        "as", "async", "await", "break", "case", "catch", "class", "const", "continue",
        "debugger", "default", "delete", "do", "else", "enum", "export", "extends",
        "false", "finally", "for", "from", "function", "if", "implements", "import",
        "in", "instanceof", "interface", "let", "new", "null", "of", "package",
        "private", "protected", "public", "readonly", "return", "static", "super",
        "switch", "this", "throw", "true", "try", "type", "typeof", "undefined",
        "var", "void", "while", "with", "yield"
    ]

    private static let tsTypes: Set<String> = [
        "any", "bigint", "boolean", "never", "number", "object", "string", "symbol",
        "unknown", "void", "Array", "Map", "Promise", "Record", "Set"
    ]

    private static let pythonKeywords: Set<String> = [
        "and", "as", "assert", "async", "await", "break", "class", "continue", "def",
        "del", "elif", "else", "except", "False", "finally", "for", "from", "global",
        "if", "import", "in", "is", "lambda", "None", "nonlocal", "not", "or", "pass",
        "raise", "return", "True", "try", "while", "with", "yield", "match", "case"
    ]

    private static let pythonTypes: Set<String> = [
        "bool", "bytes", "dict", "float", "frozenset", "int", "list", "object", "set",
        "str", "tuple", "type", "Any", "Dict", "List", "Optional", "Tuple", "Union"
    ]

    private static let bashKeywords: Set<String> = [
        "break", "case", "continue", "do", "done", "elif", "else", "esac", "export",
        "false", "fi", "for", "function", "if", "in", "local", "readonly", "return",
        "select", "set", "shift", "then", "time", "true", "unset", "until", "while"
    ]

    private static let rustKeywords: Set<String> = [
        "as", "async", "await", "break", "const", "continue", "crate", "dyn", "else",
        "enum", "extern", "false", "fn", "for", "if", "impl", "in", "let", "loop",
        "match", "mod", "move", "mut", "pub", "ref", "return", "self", "Self",
        "static", "struct", "super", "trait", "true", "type", "unsafe", "use",
        "where", "while"
    ]

    private static let rustTypes: Set<String> = [
        "bool", "char", "f32", "f64", "i8", "i16", "i32", "i64", "i128", "isize",
        "str", "u8", "u16", "u32", "u64", "u128", "usize", "Box", "Option", "Result",
        "String", "Vec"
    ]

    private static let goKeywords: Set<String> = [
        "break", "case", "chan", "const", "continue", "default", "defer", "else",
        "fallthrough", "false", "for", "func", "go", "goto", "if", "import",
        "interface", "map", "nil", "package", "range", "return", "select", "struct",
        "switch", "true", "type", "var"
    ]

    private static let goTypes: Set<String> = [
        "any", "bool", "byte", "comparable", "complex64", "complex128", "error",
        "float32", "float64", "int", "int8", "int16", "int32", "int64", "rune",
        "string", "uint", "uint8", "uint16", "uint32", "uint64", "uintptr"
    ]

    private static let yamlKeywords: Set<String> = [
        "true", "false", "null", "yes", "no", "on", "off"
    ]
}
