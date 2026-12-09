import Foundation

// MARK: - Layout for the screen

/// Math laid out for drawing: text, stacked fractions, raised exponents and root signs.
struct MathRow: Equatable {
    var items: [MathItem]

    init(_ items: [MathItem] = []) {
        self.items = items
    }

    static func text(_ string: String) -> MathRow {
        MathRow([.text(string)])
    }

    static func + (lhs: MathRow, rhs: MathRow) -> MathRow {
        MathRow(lhs.items + rhs.items)
    }

    /// One-line text version, e.g. "x² − 5x + 6 = 0" or "1/2 + 1/3".
    var plainText: String {
        items.map(\.plainText).joined()
    }
}

indirect enum MathItem: Equatable {
    case text(String)
    case fraction(MathRow, MathRow)
    case power(MathRow)            // raised; belongs to whatever comes before it
    case lowered(MathRow)        // lowered, like the 2 in log₂
    case root(MathRow)
    case nthRoot(MathRow, MathRow)   // a root with a small number: the 3 in ∛8, then the inside
    case placeholder(active: Bool) // an empty box while typing
    case cursor

    var plainText: String {
        switch self {
        case .text(let string):
            return string
        case .fraction(let top, let bottom):
            return MathItem.wrapped(top) + "/" + MathItem.wrappedBottom(bottom)
        case .power(let exponent):
            return superscriptText(exponent.plainText) ?? "^" + MathItem.wrapped(exponent)
        case .lowered(let lowered):
            return subscriptText(lowered.plainText) ?? "_" + MathItem.wrapped(lowered)
        case .root(let inner):
            return "√" + MathItem.wrapped(inner)
        case .nthRoot(let index, let inner):
            let n = index.plainText
            let sign = n == "3" ? "∛" : n == "4" ? "∜" : (superscriptText(n) ?? n) + "√"
            return sign + MathItem.wrapped(inner)
        case .placeholder:
            return "□"
        case .cursor:
            return ""
        }
    }

    private static func wrapped(_ row: MathRow) -> String {
        let text = row.plainText.trimmingCharacters(in: .whitespaces)
        return isOneUnit(text) ? text : "(\(text))"
    }

    /// A bottom needs brackets unless it's one number, one letter or one bracket: 1/(2n²), not 1/2n².
    private static func wrappedBottom(_ row: MathRow) -> String {
        let text = row.plainText.trimmingCharacters(in: .whitespaces)
        var core = text[...]
        while let c = core.last, "⁰¹²³⁴⁵⁶⁷⁸⁹⁻".contains(c) { core = core.dropLast() }
        let number = !core.isEmpty && core.allSatisfy { $0.isNumber || $0 == "." }
        let letter = core.count == 1 && core.first?.isLetter == true
        var rest = text[...]
        while let c = rest.first, "⁰¹²³⁴⁵⁶⁷⁸⁹".contains(c) { rest = rest.dropFirst() }
        let root = rest.first.map { "√∛∜".contains($0) } == true && isOneUnit(String(rest))
        return number || letter || root || (text.first == "(" && isOneUnit(text)) ? text : "(\(text))"
    }

    /// x, 12, x², √5x, ⁵√a, (3k) or (∜5x)⁵: one thing that needs no more brackets around it.
    private static func isOneUnit(_ text: String) -> Bool {
        func simple(_ s: Substring) -> Bool { !s.isEmpty && s.allSatisfy { $0.isNumber || $0.isLetter || $0 == "." } }
        if simple(text[...]) { return true }
        // A root sign over something simple: √5x, ∛2, ⁵√a.
        var rest = text[...]
        while let c = rest.first, "⁰¹²³⁴⁵⁶⁷⁸⁹".contains(c) { rest = rest.dropFirst() }
        if let c = rest.first, "√∛∜".contains(c), simple(rest.dropFirst()) { return true }
        // One bracket around all of it, maybe with a raised power after: (∜5x)⁵.
        guard text.first == "(" else { return false }
        var depth = 0
        for (offset, c) in text.enumerated() {
            if c == "(" { depth += 1 }
            if c == ")" {
                depth -= 1
                if depth == 0 {
                    return text.dropFirst(offset + 1).allSatisfy { "⁰¹²³⁴⁵⁶⁷⁸⁹⁻".contains($0) }
                }
            }
        }
        return false
    }
}

/// "2" → "₂", "10" → "₁₀". Nil if the text has anything else in it.
func subscriptText(_ text: String) -> String? {
    let map: [Character: Character] = [
        "0": "₀", "1": "₁", "2": "₂", "3": "₃", "4": "₄",
        "5": "₅", "6": "₆", "7": "₇", "8": "₈", "9": "₉",
    ]
    guard !text.isEmpty else { return nil }
    var result = ""
    for character in text {
        guard let mapped = map[character] else { return nil }
        result.append(mapped)
    }
    return result
}

/// "2" → "²", "−1" → "⁻¹". Nil if the text has anything else in it.
func superscriptText(_ text: String) -> String? {
    let map: [Character: Character] = [
        "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴",
        "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹", "−": "⁻", "-": "⁻",
    ]
    guard !text.isEmpty else { return nil }
    var result = ""
    for character in text {
        guard let mapped = map[character] else { return nil }
        result.append(mapped)
    }
    return result
}

// MARK: - Expression tree

/// A math problem as a tree. Fractions written with a bar stay `.fraction`, so they
/// are drawn stacked; `.group` keeps the user's own brackets.
indirect enum MathExpr: Equatable {
    case number(Num)
    case variable(String)
    case constant(String)                     // "π" or "e"
    case add(MathExpr, MathExpr)
    case subtract(MathExpr, MathExpr)
    case multiply(MathExpr, MathExpr, implicit: Bool)
    case divide(MathExpr, MathExpr)           // written with ÷
    case fraction(MathExpr, MathExpr)         // written stacked
    case scaledFraction(Int, Int)             // a fraction kept unsimplified on purpose, like 3/6 while adding
    case power(MathExpr, MathExpr)
    case root(MathExpr)
    case negate(MathExpr)
    case group(MathExpr)                      // brackets
    case plusMinus(MathExpr, MathExpr)        // a ± b, only for showing the quadratic formula
    case function(String, MathExpr)           // abs, ln, log, log_2 (log base 2), sin, cos, tan, root_3 (cube root)

    var children: [MathExpr] {
        switch self {
        case .number, .variable, .constant, .scaledFraction:
            return []
        case .add(let a, let b), .subtract(let a, let b), .divide(let a, let b),
             .fraction(let a, let b), .power(let a, let b), .plusMinus(let a, let b):
            return [a, b]
        case .multiply(let a, let b, _):
            return [a, b]
        case .root(let a), .negate(let a), .group(let a), .function(_, let a):
            return [a]
        }
    }

    func withChildren(_ c: [MathExpr]) -> MathExpr {
        switch self {
        case .number, .variable, .constant, .scaledFraction: return self
        case .add: return .add(c[0], c[1])
        case .subtract: return .subtract(c[0], c[1])
        case .multiply(_, _, let implicit): return .multiply(c[0], c[1], implicit: implicit)
        case .divide: return .divide(c[0], c[1])
        case .fraction: return .fraction(c[0], c[1])
        case .power: return .power(c[0], c[1])
        case .plusMinus: return .plusMinus(c[0], c[1])
        case .root: return .root(c[0])
        case .negate: return .negate(c[0])
        case .group: return .group(c[0])
        case .function(let name, _): return .function(name, c[0])
        }
    }

    func subexpression(at path: ArraySlice<Int>) -> MathExpr {
        guard let first = path.first else { return self }
        return children[first].subexpression(at: path.dropFirst())
    }

    func replacing(at path: ArraySlice<Int>, with replacement: MathExpr) -> MathExpr {
        guard let first = path.first else { return replacement }
        var newChildren = children
        newChildren[first] = newChildren[first].replacing(at: path.dropFirst(), with: replacement)
        return withChildren(newChildren)
    }

    var variables: Set<String> {
        if case .variable(let name) = self { return [name] }
        return children.reduce(into: Set<String>()) { $0.formUnion($1.variables) }
    }

    /// A plain value that needs no more working out.
    var isValue: Bool {
        switch self {
        case .number, .scaledFraction, .constant: return true
        default: return false
        }
    }
}

// MARK: - Drawing an expression

extension MathExpr {
    /// How tightly this binds, for deciding where brackets are needed.
    var precedence: Int {
        switch self {
        case .add, .subtract, .plusMinus: return 1
        case .multiply, .divide: return 2
        case .negate: return 3
        case .number(let n):
            if n.isNegative { return 3 }
            return n.isExactNonInteger ? 4 : 6
        case .scaledFraction(let top, _): return top < 0 ? 3 : 4
        case .fraction: return 4
        case .power: return 5
        case .variable, .constant, .group, .root, .function: return 6
        }
    }

    var startsWithMinus: Bool {
        switch self {
        case .number(let n): return n.isNegative
        case .scaledFraction(let top, _): return top < 0
        case .negate: return true
        case .add(let a, _), .subtract(let a, _), .plusMinus(let a, _), .divide(let a, _): return a.startsWithMinus
        case .multiply(let a, _, _): return a.startsWithMinus
        default: return false
        }
    }

    /// For showing `a + (−b)` as `a − b`.
    var withoutLeadingMinus: MathExpr? {
        switch self {
        case .number(let n) where n.isNegative: return .number(n.negated)
        case .scaledFraction(let top, let bottom) where top < 0: return .scaledFraction(-top, bottom)
        case .negate(let inner): return inner
        default: return nil
        }
    }

    /// 3 for "root_3" (a cube root), 5 for "root_5"; nil for other functions.
    static func rootIndex(_ name: String) -> Int? {
        name.hasPrefix("root_") ? Int(name.dropFirst(5)) : nil
    }

    /// Whether this can sit right after a number with no × sign: 2x, 3(x + 1), 4π, 5√2.
    var startsWithWord: Bool {
        switch self {
        case .function(let name, _): return name != "abs" && MathExpr.rootIndex(name) == nil
        case .power(let base, _): return base.startsWithWord
        case .constant(let name): return name == "e"
        default: return false
        }
    }

    var canFollowImplicitly: Bool {
        switch self {
        case .variable, .constant, .group, .root, .function: return true
        case .power(let base, _): return base.canFollowImplicitly
        default: return false
        }
    }

    var row: MathRow {
        switch self {
        case .number(let n):
            return MathExpr.row(for: n)
        case .variable(let name), .constant(let name):
            return MathRow.text(name)
        case .scaledFraction(let top, let bottom):
            let bar = MathItem.fraction(MathRow.text(String(abs(top))), MathRow.text(String(bottom)))
            let items: [MathItem] = top < 0 ? [.text("−"), bar] : [bar]
            return MathRow(items)
        case .add(let a, let b):
            if let positive = b.withoutLeadingMinus {
                return a.child(1) + MathRow.text(" − ") + positive.child(2)
            }
            return a.child(1) + MathRow.text(" + ") + b.child(2)
        case .subtract(let a, let b):
            let right = b.startsWithMinus ? MathExpr.parenthesized(b.row) : b.child(2)
            return a.child(1) + MathRow.text(" − ") + right
        case .plusMinus(let a, let b):
            return a.child(1) + MathRow.text(" ± ") + b.child(2)
        case .multiply(let a, let b, let implicit):
            if implicit && b.canFollowImplicitly {
                // x sin(x), x e^x: a space keeps the letters from running into the function's name.
                if b.startsWithWord, !a.isValue { return a.child(2) + MathRow.text(" ") + b.row }
                return a.child(2) + b.row
            }
            let right = b.startsWithMinus ? MathExpr.parenthesized(b.row) : b.child(3)
            return a.child(2) + MathRow.text(" × ") + right
        case .divide(let a, let b):
            let right = b.startsWithMinus ? MathExpr.parenthesized(b.row) : b.child(3)
            return a.child(2) + MathRow.text(" ÷ ") + right
        case .fraction(let a, let b):
            return MathRow([.fraction(a.row, b.row)])
        case .power(let base, let exponent):
            return base.child(6) + MathRow([.power(exponent.row)])
        case .root(let inner):
            return MathRow([.root(inner.row)])
        case .negate(let inner):
            // −(2x) is just −2x.
            if inner.precedence == 2 && !inner.startsWithMinus { return MathRow.text("−") + inner.row }
            return MathRow.text("−") + inner.child(4)
        case .group(let inner):
            return MathExpr.parenthesized(inner.row)
        case .function(let name, let inner):
            if let n = MathExpr.rootIndex(name) {
                // ∛8, ⁴√(x + 1): the sign covers the inside, so no brackets.
                let body: MathExpr
                if case .group(let contents) = inner { body = contents } else { body = inner }
                return MathRow([.nthRoot(MathRow.text("\(n)"), body.row)])
            }
            if name == "abs" { return MathRow.text("|") + inner.row + MathRow.text("|") }
            // log(−2), not log((−2)).
            let argument: MathRow
            if case .group = inner { argument = inner.row }
            else if case .function("abs", _) = inner { argument = inner.row }
            else { argument = MathExpr.parenthesized(inner.row) }
            if name.hasPrefix("log_") {
                return MathRow([.text("log"), .lowered(MathRow.text(String(name.dropFirst(4))))]) + argument
            }
            return MathRow.text(name) + argument
        }
    }

    func child(_ minimumPrecedence: Int) -> MathRow {
        precedence < minimumPrecedence ? MathExpr.parenthesized(row) : row
    }

    static func parenthesized(_ row: MathRow) -> MathRow {
        MathRow.text("(") + row + MathRow.text(")")
    }

    static func row(for number: Num) -> MathRow {
        switch number {
        case .exact(let r):
            if r.isInteger { return MathRow.text(r.plainText) }
            let bar = MathItem.fraction(MathRow.text(String(abs(r.numerator))), MathRow.text(String(r.denominator)))
            let items: [MathItem] = r.isNegative ? [.text("−"), bar] : [bar]
            return MathRow(items)
        case .approx(let d):
            return MathRow.text(NumberFormat.display(d))
        }
    }

    static func equationRow(_ left: MathExpr, _ right: MathExpr) -> MathRow {
        left.row + MathRow.text(" = ") + right.row
    }
}

// MARK: - Reading problems

/// Reads problems typed, written or built on the keypad, such as "3(x − 2) = 2x + 5",
/// "x² − 5x + 6", "1/2 + 1/3" or the keypad's "⟦1⟧⁄⟦2⟧ + 2^⟦3⟧".
///
/// `a/b` becomes a stacked fraction and binds tighter than × and ÷, so 3/4 ÷ 1/2 means (3/4) ÷ (1/2).
enum MathParser {
    enum Token: Equatable {
        case number(String)
        case variable(String)
        case constant(String)
        case plus, minus, times, divide, slash, fractionBar, caret, root
        case nthRoot(Int)       // ∛, ∜, or √ with a small number: √_⟦5⟧
        case leftParen, rightParen, boxOpen, boxClose
        case squared, cubed
        case function(String)   // sin, cos, tan, ln, log, log_2, abs
        case bar                // | for absolute value
    }

    /// Typed powers other than ² and ³: x⁴ → x^⟦4⟧, x¹² → x^⟦12⟧, x⁻¹ → x^⟦-1⟧.
    /// A small number in front of a root is its index: ⁴√16 → √_⟦4⟧16. And ½x → ⟦1⟧⁄⟦2⟧x.
    static func expandedSuperscripts(_ text: String) -> String {
        let raised: [Character: Character] = [
            "⁰": "0", "¹": "1", "²": "2", "³": "3", "⁴": "4", "⁵": "5", "⁶": "6", "⁷": "7", "⁸": "8", "⁹": "9", "⁻": "-",
        ]
        let vulgar: [Character: String] = [
            "½": "⟦1⟧⁄⟦2⟧", "⅓": "⟦1⟧⁄⟦3⟧", "⅔": "⟦2⟧⁄⟦3⟧", "¼": "⟦1⟧⁄⟦4⟧", "¾": "⟦3⟧⁄⟦4⟧",
            "⅕": "⟦1⟧⁄⟦5⟧", "⅙": "⟦1⟧⁄⟦6⟧", "⅛": "⟦1⟧⁄⟦8⟧",
        ]
        let chars = Array(text)
        var result = ""
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if let fraction = vulgar[c] {
                // 3½ is three and a half.
                var whole = ""
                while let last = result.last, last.isASCII, last.isNumber {
                    whole.insert(last, at: whole.startIndex)
                    result.removeLast()
                }
                result += whole.isEmpty ? fraction : "(" + whole + "+" + fraction + ")"
                i += 1
                continue
            }
            guard raised[c] != nil else {
                result.append(c)
                i += 1
                continue
            }
            var j = i
            var run = ""
            while j < chars.count, let digit = raised[chars[j]] {
                run.append(digit)
                j += 1
            }
            // ³√8 is a cube root; x³√2 is x³ times √2, and so is 5²√2. But 2⁴√176 is 2 times ⁴√176, the way radicals are written.
            let before: Character? = i > 0 ? chars[i - 1] : nil
            let n = Int(run) ?? 0
            let attached = before.map { $0.isLetter || ($0.isASCII && $0.isNumber && n <= 3) || ")]⟧|".contains($0) } ?? false
            if j < chars.count, chars[j] == "√", !attached, n >= 2 {
                result += n == 2 ? "√" : "√_⟦\(n)⟧"
                i = j + 1
                continue
            }
            if run == "2" || run == "3" {
                result += String(chars[i..<j])
            } else {
                result += "^⟦" + run + "⟧"
            }
            i = j
        }
        return result
    }

    static func parse(_ text: String) throws -> MathExpr {
        let tokens = try tokenize(ExpressionEvaluator.autoClosed(expandedSuperscripts(text)))
        guard !tokens.isEmpty else { throw CalcError.syntax("Nothing to solve") }
        var parser = Parser(tokens: tokens)
        let expression = try parser.expression()
        guard parser.isAtEnd else { throw CalcError.syntax("Check the problem") }
        return expression
    }

    static func tokenize(_ text: String) throws -> [Token] {
        func isDigit(_ c: Character) -> Bool { c.isASCII && c.isNumber }

        let chars = Array(text)
        var tokens: [Token] = []
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c.isWhitespace {
                i += 1
                continue
            }
            if isDigit(c) || c == "." {
                var j = i
                while j < chars.count && (isDigit(chars[j]) || chars[j] == ".") { j += 1 }
                tokens.append(.number(String(chars[i..<j])))
                i = j
                continue
            }
            if c.isLetter && c != "π" {
                var j = i
                while j < chars.count && chars[j].isLetter && chars[j] != "π" { j += 1 }
                let word = String(chars[i..<j]).lowercased()
                switch word {
                case "pi": tokens.append(.constant("π"))
                case "e": tokens.append(.constant("e"))
                case "sqrt", "root": tokens.append(.root)
                case "cbrt": tokens.append(.nthRoot(3))
                default:
                    if let found = MathParser.functionPrefix(word) {
                        // sin, cos, tan, ln, log (log₂, log_2, log2(…)) and abs, maybe run into a letter: sinx.
                        var name = found.name
                        if name == "log" && found.rest.isEmpty, let base = MathParser.logBase(chars, from: j) {
                            name = "log_\(base.value)"
                            j = base.end
                        }
                        tokens.append(.function(name))
                        for letter in found.rest { tokens.append(.variable(String(letter))) }
                    } else {
                        // Letters side by side multiply, like mx or lwh. Longer words are probably a typo.
                        guard word.count <= 4 else { throw CalcError.syntax("I don't know “\(word)”") }
                        for letter in word { tokens.append(.variable(String(letter))) }
                    }
                }
                i = j
                continue
            }
            if c == "√", i + 1 < chars.count, chars[i + 1] == "_" {
                let small = try MathParser.smallRootNumber(chars, from: i + 2)
                tokens.append(small.value == 2 ? .root : .nthRoot(small.value))
                i = small.end
                continue
            }
            switch c {
            case "+": tokens.append(.plus)
            case "-", "−", "–": tokens.append(.minus)
            case "*", "×", "·": tokens.append(.times)
            case "÷": tokens.append(.divide)
            case "/": tokens.append(.slash)
            case "⁄": tokens.append(.fractionBar)
            case "^": tokens.append(.caret)
            case "√": tokens.append(.root)
            case "∛": tokens.append(.nthRoot(3))
            case "∜": tokens.append(.nthRoot(4))
            case "±": throw CalcError.syntax("Put ± at the very start, like ±√49")
            case "(", "[": tokens.append(.leftParen)
            case ")", "]": tokens.append(.rightParen)
            case "⟦": tokens.append(.boxOpen)
            case "⟧": tokens.append(.boxClose)
            case "²": tokens.append(.squared)
            case "³": tokens.append(.cubed)
            case "π": tokens.append(.constant("π"))
            case "|": tokens.append(.bar)
            default: throw CalcError.syntax("Unexpected “\(c)”")
            }
            i += 1
        }
        return tokens
    }

    /// The small number on a root: √_⟦3⟧ from the keypad, or √_3. The "√_" has been read.
    static func smallRootNumber(_ chars: [Character], from start: Int) throws -> (value: Int, end: Int) {
        let problem = CalcError.syntax("The small number on a root must be a whole number, 2 or more")
        var j = start
        let boxed = j < chars.count && chars[j] == "⟦"
        if boxed { j += 1 }
        var digits = ""
        while j < chars.count && chars[j].isASCII && chars[j].isNumber {
            digits.append(chars[j])
            j += 1
        }
        if boxed {
            guard j < chars.count && chars[j] == "⟧" else { throw problem }
            j += 1
        }
        guard digits.count <= 2, let value = Int(digits), value >= 2 else { throw problem }
        return (value, j)
    }

    /// A function name at the start of a word, with up to two letters after it: "sinx" → sin, "x".
    static func functionPrefix(_ word: String) -> (name: String, rest: String)? {
        for name in ["sin", "cos", "tan", "log", "abs", "ln"] where word.hasPrefix(name) {
            let rest = String(word.dropFirst(name.count))
            if rest.count <= 2 { return (name, rest) }
        }
        return nil
    }

    /// The base written right after log: log_2, log_⟦2⟧ (the keypad), log₂, or log2(…).
    static func logBase(_ chars: [Character], from start: Int) -> (value: Int, end: Int)? {
        let lowered: [Character: Character] = [
            "₀": "0", "₁": "1", "₂": "2", "₃": "3", "₄": "4",
            "₅": "5", "₆": "6", "₇": "7", "₈": "8", "₉": "9",
        ]
        var j = start
        var digits = ""
        if j < chars.count && chars[j] == "_" {
            j += 1
            let boxed = j < chars.count && chars[j] == "⟦"
            if boxed { j += 1 }
            while j < chars.count && chars[j].isASCII && chars[j].isNumber {
                digits.append(chars[j])
                j += 1
            }
            if boxed {
                guard j < chars.count && chars[j] == "⟧" else { return nil }
                j += 1
            }
        } else if j < chars.count && lowered[chars[j]] != nil {
            while j < chars.count, let digit = lowered[chars[j]] {
                digits.append(digit)
                j += 1
            }
        } else {
            // log2(8) is base 2; log 100 or log100 is the log of 100.
            while j < chars.count && chars[j].isASCII && chars[j].isNumber {
                digits.append(chars[j])
                j += 1
            }
            guard j < chars.count && chars[j] == "(" else { return nil }
        }
        guard let value = Int(digits), value >= 2 else { return nil }
        return (value, j)
    }

    private struct Parser {
        let tokens: [Token]
        var position = 0
        /// How many |…| are open, so a closing | isn't read as the start of a new one.
        var absDepth = 0

        var isAtEnd: Bool { position >= tokens.count }
        var current: Token? { isAtEnd ? nil : tokens[position] }

        // expression := term (('+' | '−') term)*
        mutating func expression() throws -> MathExpr {
            var left = try term()
            while let token = current, token == .plus || token == .minus {
                position += 1
                let right = try term()
                left = token == .plus ? .add(left, right) : .subtract(left, right)
            }
            return left
        }

        // term := signed (('×' | '÷') signed | implicit fraction)*
        mutating func term() throws -> MathExpr {
            var left = try signed()
            while let token = current {
                switch token {
                case .times:
                    position += 1
                    let right = try signed()
                    left = .multiply(left, right, implicit: false)
                case .divide:
                    position += 1
                    let right = try signed()
                    left = .divide(left, right)
                case .variable, .constant, .leftParen, .boxOpen, .root, .nthRoot, .function:
                    let right = try fraction()
                    left = .multiply(left, right, implicit: true)
                case .bar where absDepth == 0:
                    // 2|x − 1|
                    let right = try fraction()
                    left = .multiply(left, right, implicit: true)
                default:
                    return left
                }
            }
            return left
        }

        mutating func signed() throws -> MathExpr {
            if current == .minus {
                position += 1
                let inner = try signed()
                return .negate(inner)
            }
            if current == .plus {
                position += 1
                return try signed()
            }
            return try fraction()
        }

        // fraction := power ('/' power)*
        mutating func fraction() throws -> MathExpr {
            // Brackets around a top or bottom aren't needed once it's stacked: (x + 2)/(x − 3).
            func bare(_ e: MathExpr) -> MathExpr {
                if case .group(let inner) = e { return inner }
                return e
            }
            var top = try power()
            while current == .slash {
                position += 1
                let bottom = try power()
                top = .fraction(bare(top), bare(bottom))
            }
            return top
        }

        // power := postfix ('^' exponent)?
        mutating func power() throws -> MathExpr {
            let base = try postfix()
            guard current == .caret else { return base }
            position += 1
            let exponent = try exponentOperand()
            return .power(base, exponent)
        }

        mutating func exponentOperand() throws -> MathExpr {
            if current == .minus {
                position += 1
                let inner = try exponentOperand()
                return .negate(inner)
            }
            return try power()
        }

        // postfix := primary ('²' | '³')*
        mutating func postfix() throws -> MathExpr {
            var operand = try primary()
            while let token = current, token == .squared || token == .cubed {
                position += 1
                operand = .power(operand, .number(.integer(token == .squared ? 2 : 3)))
            }
            return operand
        }

        mutating func primary() throws -> MathExpr {
            guard let token = current else { throw CalcError.syntax("Finish the problem") }
            position += 1
            switch token {
            case .number(let text):
                guard let value = Rational(decimal: text) else { throw CalcError.syntax("Bad number \(text)") }
                return .number(.exact(value))
            case .variable(let name):
                return .variable(name)
            case .constant(let name):
                return .constant(name)
            case .leftParen:
                let saved = absDepth
                absDepth = 0
                let inner = try expression()
                absDepth = saved
                guard current == .rightParen else { throw CalcError.syntax("Missing )") }
                position += 1
                return .group(inner)
            case .function(let name):
                let argument: MathExpr
                if current == .leftParen {
                    position += 1
                    let saved = absDepth
                    absDepth = 0
                    argument = try expression()
                    absDepth = saved
                    guard current == .rightParen else { throw CalcError.syntax("Missing )") }
                    position += 1
                } else {
                    argument = try functionArgument()
                }
                return .function(name, argument)
            case .bar:
                absDepth += 1
                let inner = try expression()
                absDepth -= 1
                guard current == .bar else { throw CalcError.syntax("Missing |") }
                position += 1
                return .function("abs", inner)
            case .boxOpen:
                let top = try boxContents()
                guard current == .fractionBar else { return top }
                position += 1
                guard current == .boxOpen else { throw CalcError.syntax("Fill in the fraction") }
                position += 1
                let bottom = try boxContents()
                return .fraction(top, bottom)
            case .root:
                return .root(try rootArgument())
            case .nthRoot(let n):
                return .function("root_\(n)", try rootArgument())
            default:
                throw CalcError.syntax("Check the problem")
            }
        }

        /// What a function applies to without brackets: sin 2x → sin(2x), ln x + 1 → ln(x) + 1.
        mutating func functionArgument() throws -> MathExpr {
            if current == .minus {
                position += 1
                let inner = try functionArgument()
                return .negate(inner)
            }
            var argument = try power()
            while let token = current {
                switch token {
                case .variable, .constant:
                    let next = try power()
                    argument = .multiply(argument, next, implicit: true)
                default:
                    return argument
                }
            }
            return argument
        }

        /// What a root sign covers: √16, √(x + 1), √⟦x + 1⟧ from the keypad, √x², √−16.
        mutating func rootArgument() throws -> MathExpr {
            if current == .minus {
                position += 1
                return .negate(try rootArgument())
            }
            let inner = try (current == .boxOpen || current == .leftParen ? primary() : postfix())
            if case .group(let contents) = inner { return contents }
            return inner
        }

        /// Reads up to the closing ⟧. The opening ⟦ has already been read.
        mutating func boxContents() throws -> MathExpr {
            let inner = try expression()
            guard current == .boxClose else { throw CalcError.syntax("Check the problem") }
            position += 1
            return inner
        }
    }
}
