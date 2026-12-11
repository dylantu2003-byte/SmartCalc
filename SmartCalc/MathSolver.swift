import Foundation

struct MathStep: Identifiable, Equatable {
    let id: Int
    let explanation: String
    let math: MathRow
}

struct MathSolution: Equatable {
    let problem: MathRow
    let steps: [MathStep]
    let answer: MathRow
    /// The answer as one line of text, e.g. "5/6" or "x = 2 or x = 3".
    let answerText: String
    /// Other forms of the answer, e.g. "≈ 0.8333333333" or "Mixed number: 2 1/3".
    var notes: [String] = []
    /// A number that can be sent to the calculator, if there is one.
    var value: Double? = nil
    /// The exact answer, so the calculator can keep working with fractions.
    var number: Num? = nil
    /// A graph to draw, with its key points marked.
    var plot: Plot? = nil
}

/// Points along a curve and the points to mark on it.
struct Plot: Equatable {
    struct Mark: Equatable {
        let x: Double
        let y: Double
        let label: String
    }
    var xs: [Double]
    var ys: [Double]
    var marks: [Mark]
}

private struct StepList {
    private(set) var steps: [MathStep] = []

    mutating func add(_ explanation: String, _ math: MathRow) {
        steps.append(MathStep(id: steps.count, explanation: explanation, math: math))
    }
}

/// A polynomial: c[0] + c[1]·x + c[2]·x² + … up to x¹². `c` always has at least 3 entries.
struct Poly: Equatable {
    var c: [Num]

    static let maxDegree = 12

    init(_ c0: Num = .zero, _ c1: Num = .zero, _ c2: Num = .zero) {
        c = [c0, c1, c2]
    }

    init(coefficients: [Num]) {
        var list = coefficients
        while list.count > 3, list.last?.isZero == true { list.removeLast() }
        while list.count < 3 { list.append(.zero) }
        c = list
    }

    var degree: Int { c.lastIndex(where: { !$0.isZero }) ?? 0 }
    var isZero: Bool { c.allSatisfy(\.isZero) }
    var leading: Num { c[degree] }
    var negated: Poly { Poly(coefficients: c.map(\.negated)) }

    func coefficient(_ power: Int) -> Num {
        power < c.count ? c[power] : .zero
    }

    func plus(_ other: Poly) -> Poly {
        let count = max(c.count, other.c.count)
        return Poly(coefficients: (0..<count).map { coefficient($0).plus(other.coefficient($0)) })
    }

    func minus(_ other: Poly) -> Poly {
        plus(other.negated)
    }

    func scaled(by k: Num) -> Poly {
        Poly(coefficients: c.map { $0.times(k) })
    }

    func times(_ other: Poly) throws -> Poly {
        guard degree + other.degree <= Poly.maxDegree else {
            throw CalcError.syntax("Powers up to x¹² are supported")
        }
        var result = [Num](repeating: .zero, count: degree + other.degree + 1)
        for i in 0...degree where !c[i].isZero {
            for j in 0...other.degree where !other.c[j].isZero {
                result[i + j] = result[i + j].plus(c[i].times(other.c[j]))
            }
        }
        return Poly(coefficients: result)
    }

    func value(at x: Num) -> Num {
        var result = Num.zero
        for power in stride(from: degree, through: 0, by: -1) {
            result = result.times(x).plus(c[power])
        }
        return result
    }

    /// d/dx: each a·xⁿ becomes n·a·xⁿ⁻¹.
    var derivative: Poly {
        guard degree > 0 else { return Poly() }
        return Poly(coefficients: (1...degree).map { c[$0].times(.integer($0)) })
    }

    /// ∫ dx without the + C: each a·xⁿ becomes a·xⁿ⁺¹/(n + 1).
    func antiderivative() throws -> Poly {
        var list: [Num] = [.zero]
        for power in 0...degree {
            list.append(try c[power].divided(by: .integer(power + 1)))
        }
        return Poly(coefficients: list)
    }

    /// Just the a·xⁿ term.
    func term(_ power: Int) -> Poly {
        var list = [Num](repeating: .zero, count: power + 1)
        list[power] = coefficient(power)
        return Poly(coefficients: list)
    }

    /// Written the usual way, highest power first: 3x² − x/4 + 2.
    func expression(_ variable: String) -> MathExpr {
        var result: MathExpr?
        for power in stride(from: degree, through: 0, by: -1) {
            let coefficient = c[power]
            guard !coefficient.isZero else { continue }
            let term = Poly.term(coefficient.isNegative ? coefficient.negated : coefficient, power: power, variable: variable)
            if let soFar = result {
                result = coefficient.isNegative ? .subtract(soFar, term) : .add(soFar, term)
            } else {
                result = coefficient.isNegative ? .negate(term) : term
            }
        }
        return result ?? .number(.zero)
    }

    /// A positive coefficient times x^power, written the way people do: 3x², x, x/4, 3x/4.
    static func term(_ k: Num, power: Int, variable: String) -> MathExpr {
        guard power > 0 else { return .number(k) }
        let unknown: MathExpr = power == 1 ? .variable(variable) : .power(.variable(variable), .number(.integer(power)))
        if k.isOne { return unknown }
        if case .exact(let r) = k, !r.isInteger {
            let top: MathExpr = r.numerator == 1 ? unknown : .multiply(.number(.integer(r.numerator)), unknown, implicit: true)
            return .fraction(top, .number(.integer(r.denominator)))
        }
        return .multiply(.number(k), unknown, implicit: true)
    }
}

/// Solves problems step by step, Photomath style:
/// - arithmetic with fractions and powers: 1/2 + 1/3, (2/3)² + 2³
/// - equations: 2x + 3 = 11, 3(x − 2) = 2x + 5, x² − 5x + 6 = 0
/// - simplifying: (x + 1)(x − 1)
enum MathSolver {

    // MARK: Entry points

    /// Solves typed, written or dictated text.
    static func solve(_ text: String) throws -> MathSolution {
        // "What is the range of this quadratic? f(x) = x² − 4" → "range of f(x) = x² − 4".
        let text = quizWording(text)
        // "y = mx + b for x", "solve for r: A = πr²", "find x if …": the letter to solve for.
        let lowered = text.lowercased()
        let target = groups(#"\s+for\s+([a-z])\s*[.?]?\s*$"#, lowered)?.first
            ?? groups(#"^\s*(?:solve\s+)?for\s+([a-z])\s*[:,]"#, lowered)?.first
            ?? groups(#"^\s*(?:find|solve\s+for|what\s+is)\s+([a-z])\s+(?:if|when|given|where)\b"#, lowered)?.first
        if let topic = try topicRequest(text, target: target) { return topic }
        return try solvePrepared(prepare(text), target: target)
    }

    /// Solves what was built on the calculator keypad.
    static func solve(editor row: EditRow) throws -> MathSolution {
        // d/dx, ∫, min and max keys start the problem; those go through the text solver.
        let text = row.linearText
        if ["d/d", "∫", "min ", "max "].contains(where: { text.hasPrefix($0) }) {
            return try solve(text)
        }
        if text.contains("="), text.contains("x"), text.contains("y"), let conic = try? conicRequest(topicText(text)) {
            return conic
        }
        return try solvePrepared(text, target: nil)
    }

    private static func solvePrepared(_ prepared: String, target: String?) throws -> MathSolution {
        // ±√49 → ±7: work out the rest, then put ± in front.
        let trimmed = prepared.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("±"), !trimmed.contains("=") {
            return withPlusOrMinus(try solvePrepared(String(trimmed.dropFirst()), target: target))
        }
        if let rounded = try roundingRequest(prepared, target: target) { return rounded }
        // "7^(1/2) in radical form", "(√10)³ in exponential form".
        if let written = try powerFormRequest(prepared) { return written }
        if let calculusSolution = try calculus(prepared) { return calculusSolution }
        if let requested = try request(prepared) { return requested }
        if let systemSolution = try system(prepared) { return systemSolution }
        if let absolute = try absoluteInequality(prepared) { return absolute }
        if let between = try compoundInequality(prepared) { return between }
        if let inequalitySolution = try inequality(prepared) { return inequalitySolution }
        if let trigSolution = try trig(prepared) { return trigSolution }
        // "y = x² − x − 6" on its own: y is already by itself, so give where the curve crosses the x-axis.
        if target == nil, has(#"^\s*y\s*=[^=]+$"#, prepared), let curve = polynomialToSolve(prepared), curve.p.degree >= 2,
           var crossings = try interceptPoints(prepared) {
            let p = curve.p
            if p.degree == 2 {
                let h = try p.coefficient(1).negated.divided(by: p.coefficient(2).times(.integer(2)))
                crossings.notes.append("Vertex: " + pointRow(h, p.value(at: h)).plainText)
            }
            crossings.notes.append("y-intercept: " + pointRow(.zero, p.coefficient(0)).plainText)
            return crossings
        }
        let sides = prepared.split(separator: "=", omittingEmptySubsequences: false).map(String.init)
        switch sides.count {
        case 1:
            return try solveExpression(MathParser.parse(sides[0]))
        case 2:
            let leftText = sides[0].trimmingCharacters(in: .whitespaces)
            let rightText = sides[1].trimmingCharacters(in: .whitespaces)
            guard !leftText.isEmpty, !rightText.isEmpty else {
                throw CalcError.syntax("Write something on both sides of =")
            }
            return try solveEquation(MathParser.parse(leftText), MathParser.parse(rightText), solvingFor: target)
        default:
            throw CalcError.syntax("Use just one = sign, or a comma between equations")
        }
    }

    static func solveExpression(_ expression: MathExpr) throws -> MathSolution {
        if let complex = try complexArithmetic(expression) { return complex }
        if let division = try longDivisionExpression(expression) { return division }
        // 7^(1/2) = √7, 343^(−4/3) = 1/2401, (9n⁴)^(1/2) = 3n².
        if let powers = fractionPowers(expression) { return powers }
        if let radical = try simplifiedRadical(expression) { return withExponentNote(radical, expression) }
        if let likeRoots = radicalSum(expression) { return likeRoots }
        let names = expression.variables
        do {
            if names.count > 1 || (names.count == 1 && mentionsPi(expression)) {
                return try multiLetterExpression(expression)
            }
            if let name = names.first {
                if hasLetterBelow(expression, variable: name), let found = try rationalExpression(expression, variable: name) {
                    return found
                }
                return try simplify(expression, variable: name)
            }
            return withExponentNote(try calculate(expression), expression)
        } catch {
            // 1/(√(3k))⁵ doesn't simplify, but it can be written as one power: (3k)^(−5/2).
            if hasRootSign(expression), let written = powerFormSolution(expression, form: .exponent) { return written }
            throw error
        }
    }

    /// Turns dictated or loosely written problems into math: "two x plus three equals eleven" → "2 x + 3 = 11".
    static func prepare(_ text: String) -> String {
        var s = SmartParser.numbersFromWords(text.lowercased())
        let rules: [(String, String)] = [
            // Typed the textbook/LaTeX way: x^{3} → x^3, other {…} → (…).
            (#"\^\{\s*(\d+)\s*\}"#, "^$1"),
            // Mixed numbers: 2 1/2 → (2 + 1/2).
            (#"(?<![\d.,/)])(\d+)\s+(\d+)\s*/\s*(\d+)(?![\d.])"#, "($1 + $2/$3)"),
            (#"\{"#, "("),
            (#"\}"#, ")"),
            // Questions: "what is 2 + 2?", "find x if 2x + 3 = 11.", "solve for x: 2x + 3 = 11".
            (#"\?"#, " "),
            (#"\.\s*$"#, ""),
            (#"^\s*(?:find|solve\s+for|what\s+is)\s+[a-z]\s+(?:if|when|given(?:\s+that)?|where)\s+"#, ""),
            (#"^\s*(?:solve\s+)?for\s+[a-z]\s*[:,]\s*"#, ""),
            (#"^\s*(?:solve|simplify|factorise|factorize|factor|expand|calculate|work out|what is|what's|whats|find|evaluate|compute)\s*:?\s*"#, ""),
            (#"^\s*the\s+"#, ""),
            (#"\s+for\s+[a-z]\s*$"#, ""),
            (#"\b(?:is\s+)?less\s+than\s+or\s+equal\s+to\b"#, " ≤ "),
            (#"\b(?:is\s+)?(?:greater|more)\s+than\s+or\s+equal\s+to\b"#, " ≥ "),
            (#"\b(?:is\s+)?less\s+than\b"#, " < "),
            (#"\b(?:is\s+)?(?:greater|more)\s+than\b"#, " > "),
            (#"\b(?:is\s+)?at\s+least\b"#, " ≥ "),
            (#"\b(?:is\s+)?at\s+most\b"#, " ≤ "),
            (#"<="#, " ≤ "),
            (#">="#, " ≥ "),
            (#"\bis equal to\b"#, " = "),
            (#"\bequals?\b"#, " = "),
            (#"\bwhat\s+is\b|\bwhat's\b|\bwhats\b"#, " "),
            (#"\bis\b"#, " = "),
            // ±, and roots other than square roots: "cube root of 8", "4th root of 16".
            (#"\+\s*/\s*[−-]"#, "±"),
            (#"\bplus\s+or\s+minus\b"#, "±"),
            (#"\bcube\s+root(?:\s+of)?\b"#, " ∛"),
            (#"\b(?:fourth|4th)\s+root(?:\s+of)?\b"#, " ∜"),
            (#"\bfifth\s+root(?:\s+of)?\b"#, " √_⟦5⟧"),
            (#"\bsixth\s+root(?:\s+of)?\b"#, " √_⟦6⟧"),
            (#"\b(\d+)(?:st|nd|rd|th)\s+root(?:\s+of)?\b"#, " √_⟦$1⟧"),
            (#"\bsquare root of\b"#, " √"),
            // Functions in words: "the absolute value of x − 3", "log base 2 of 8", "natural log of x", "sine of 30".
            (#"\b(?:the\s+)?absolute\s+value\s+of\s+(.+?)(?=\s*(?:=|<|>|≤|≥|$))"#, "|$1|"),
            (#"\bsine\b"#, "sin"),
            (#"\bcosine\b"#, "cos"),
            (#"\btangent\b"#, "tan"),
            (#"\b(sin|cos|tan)\s+of\b"#, " $1 "),
            (#"\b(?:the\s+)?natural\s+log(?:arithm)?\s+of\b"#, " ln "),
            (#"\bln\s+of\b"#, " ln "),
            (#"\blog(?:arithm)?\s+base\s+(\d+)(?:\s+of)?\b"#, " log_$1 "),
            (#"\blog(?:arithm)?\s+of\b"#, " log "),
            (#"\bto the power of\b"#, " ^ "),
            // "2 to the x", "3 to the 4th power".
            (#"(?<=[0-9a-z)])\s+to\s+the\s+(?!line\b|lines\b|power\b|points?\b|left\b|right\b|nearest\b|graph\b|curve\b|parabola\b|equation\b|origin\b|[xy]\s*-?\s*axis\b|axis\b)"#, " ^ "),
            (#"(?<=\d)(?:st|nd|rd|th)(?:\s+power)?\b"#, ""),
            (#"\bsquared\b"#, "²"),
            (#"\bcubed\b"#, "³"),
            (#"\b(?:multiplied by|times)\b"#, " × "),
            (#"\b(?:divided by|over)\b"#, " / "),
            (#"\bplus\b"#, " + "),
            (#"\bminus\b"#, " − "),
            // Said out loud: "open bracket", "close bracket", "comma".
            (#"\b(?:open(?:ing)?|left)\s+(?:bracket|parenthesis|paren)\b"#, " ( "),
            (#"\b(?:close|closing|right)\s+(?:bracket|parenthesis|paren)\b"#, " ) "),
            (#"\bcomma\b"#, " , "),
        ]
        for (pattern, replacement) in rules {
            s = replacingMatches(of: pattern, in: s, with: replacement)
        }
        // With no = sign, "3 x 4" means 3 × 4.
        if !s.contains("=") && s.range(of: #"\d\s*x\s*\d"#, options: .regularExpression) != nil {
            s = replacingMatches(of: #"(?<=\d)\s*x\s*(?=\d)"#, in: s, with: " × ")
        }
        return s
    }

    // MARK: Arithmetic, one operation at a time

    static func calculate(_ expression: MathExpr) throws -> MathSolution {
        var steps = StepList()
        var current = normalize(expression)
        var count = 0
        while !current.isValue {
            guard count < 40, let path = nextStep(in: current) else {
                let rest = try evaluate(current)
                current = .number(rest)
                steps.add("Work out the rest", current.row)
                break
            }
            let (replacement, explanation) = try reduce(current.subexpression(at: path[...]))
            current = normalize(current.replacing(at: path[...], with: replacement))
            steps.add(explanation, current.row)
            count += 1
        }
        let value = try evaluate(current)
        return MathSolution(
            problem: expression.row,
            steps: steps.steps,
            answer: MathExpr.number(value).row,
            answerText: value.plainText,
            notes: notes(for: value) + (hasRootSign(expression) ? hundredthNote(value) : []),
            value: value.double,
            number: value
        )
    }

    /// Quiet tidying that doesn't deserve its own step: (5) → 5, −(3) → −3, and 3/4 → the number 3/4.
    static func normalize(_ expression: MathExpr) -> MathExpr {
        let node = expression.withChildren(expression.children.map { normalize($0) })
        switch node {
        case .group(let inner):
            if inner.isValue { return inner }
            if case .group = inner { return inner }
            return node
        case .negate(let inner):
            if case .number(let n) = inner { return .number(n.negated) }
            if case .scaledFraction(let top, let bottom) = inner { return .scaledFraction(-top, bottom) }
            return node
        case .fraction(.number(let top), .number(let bottom)):
            if let a = top.integer, let b = bottom.integer, let r = Rational(a, b),
               r.numerator == a, r.denominator == b {
                return .number(.exact(r))
            }
            return node
        default:
            return node
        }
    }

    private struct Candidate {
        let path: [Int]
        let depth: Int
        let rank: Int
        let order: Int
    }

    /// Picks the next operation in the usual order: brackets (and the insides of fractions,
    /// powers and roots) first, then powers and roots, then × and ÷, then + and −, left to right.
    static func nextStep(in expression: MathExpr) -> [Int]? {
        var candidates: [Candidate] = []
        var order = 0

        func visit(_ node: MathExpr, path: [Int], depth: Int) {
            let children = node.children
            if !node.isValue && !children.isEmpty && children.allSatisfy(\.isValue) {
                candidates.append(Candidate(path: path, depth: depth, rank: rank(of: node), order: order))
                order += 1
            }
            for (index, child) in children.enumerated() {
                var deeper = depth
                switch node {
                case .group, .root, .fraction, .function: deeper += 1
                case .power: if index == 1 { deeper += 1 }
                default: break
                }
                visit(child, path: path + [index], depth: deeper)
            }
        }

        visit(expression, path: [], depth: 0)
        let best = candidates.max { a, b in
            (a.depth, a.rank, -a.order) < (b.depth, b.rank, -b.order)
        }
        return best?.path
    }

    private static func rank(of node: MathExpr) -> Int {
        switch node {
        case .group, .negate: return 5
        case .power, .root, .fraction, .function: return 4
        case .multiply, .divide: return 2
        default: return 1
        }
    }

    /// Does one operation and says what was done.
    private static func reduce(_ node: MathExpr) throws -> (MathExpr, String) {
        switch node {
        case .add(let a, let b):
            return try addOrSubtract(a, b, adding: true)
        case .subtract(let a, let b):
            return try addOrSubtract(a, b, adding: false)
        case .multiply(let a, let b, _):
            return try multiply(a, b)
        case .divide(let a, let b):
            return try divide(a, b, isFractionBar: false)
        case .fraction(let a, let b):
            return try divide(a, b, isFractionBar: true)
        case .power(let a, let b):
            return try power(a, b)
        case .root(let a):
            return try squareRoot(a)
        case .negate(let a):
            let value = try require(a)
            return (.number(value.negated), "Apply the minus sign")
        case .group(let a):
            return (a, "Remove the brackets")
        case .function(let name, let a):
            return try applyFunction(name, a)
        default:
            throw CalcError.syntax("Can't work that out")
        }
    }

    private static func addOrSubtract(_ a: MathExpr, _ b: MathExpr, adding: Bool) throws -> (MathExpr, String) {
        let verb = adding ? "Add" : "Subtract"
        let sign = adding ? "+" : "−"
        if let left = fractionParts(a), let right = fractionParts(b), left.bottom != 1 || right.bottom != 1 {
            // Same bottom number: combine the tops.
            if left.bottom == right.bottom,
               let top = Rational.checkedAdd(left.top, adding ? right.top : -right.top) {
                return (.fraction(.number(.integer(top)), .number(.integer(left.bottom))),
                        "\(verb) the top numbers: \(signed(left.top)) \(sign) \(shown(right.top)) = \(signed(top))")
            }
            // Different bottom numbers: rewrite both over a common one.
            if let common = Rational.lcm(left.bottom, right.bottom),
               let leftTop = Rational.checkedMultiply(left.top, common / left.bottom),
               let rightTop = Rational.checkedMultiply(right.top, common / right.bottom) {
                let first = MathExpr.scaledFraction(leftTop, common)
                let second = MathExpr.scaledFraction(rightTop, common)
                return (adding ? .add(first, second) : .subtract(first, second),
                        "Give both the same bottom number, \(common)")
            }
        }
        let x = try require(a)
        let y = try require(b)
        let result = adding ? x.plus(y) : x.minus(y)
        return (.number(result), "\(verb): \(x.plainText) \(sign) \(shown(y)) = \(result.plainText)")
    }

    private static func multiply(_ a: MathExpr, _ b: MathExpr) throws -> (MathExpr, String) {
        if let left = fractionParts(a), let right = fractionParts(b), left.bottom != 1 || right.bottom != 1,
           let top = Rational.checkedMultiply(left.top, right.top),
           let bottom = Rational.checkedMultiply(left.bottom, right.bottom) {
            return (.fraction(.number(.integer(top)), .number(.integer(bottom))),
                    "Multiply the tops and the bottoms: \(signed(left.top)) × \(shown(right.top)) = \(signed(top)), \(left.bottom) × \(right.bottom) = \(bottom)")
        }
        let x = try require(a)
        let y = try require(b)
        let result = x.times(y)
        return (.number(result), "Multiply: \(x.plainText) × \(shown(y)) = \(result.plainText)")
    }

    private static func divide(_ a: MathExpr, _ b: MathExpr, isFractionBar: Bool) throws -> (MathExpr, String) {
        let x = try require(a)
        let y = try require(b)
        guard !y.isZero else { throw CalcError.divisionByZero }

        // A fraction of whole numbers that isn't in lowest terms yet.
        if isFractionBar, let top = x.integer, let bottom = y.integer, let simplified = Rational(top, bottom) {
            let divisor = Rational.gcd(abs(top), abs(bottom))
            let explanation = divisor > 1
                ? "Simplify: divide the top and bottom by \(divisor)"
                : "Simplify the fraction"
            return (.number(.exact(simplified)), explanation)
        }

        // Dividing by a fraction: multiply by its flip.
        if let flip = fractionParts(b), flip.bottom != 1, x.rational != nil {
            let flipped: MathExpr = flip.top < 0
                ? .scaledFraction(-flip.bottom, -flip.top)
                : .scaledFraction(flip.bottom, flip.top)
            return (.multiply(a, flipped, implicit: false),
                    "Dividing by a fraction is the same as multiplying by its flip")
        }

        let result = try x.divided(by: y)
        return (.number(result), "Divide: \(x.plainText) ÷ \(shown(y)) = \(result.plainText)")
    }

    private static func power(_ a: MathExpr, _ b: MathExpr) throws -> (MathExpr, String) {
        let base = try require(a)
        let exponent = try require(b)
        let result = try base.raised(to: exponent)
        let baseText = base.isNegative || base.isExactNonInteger ? "(\(base.plainText))" : base.plainText
        let written = baseText + (superscriptText(exponent.plainText)
            ?? (exponent.integer != nil ? "^\(exponent.plainText)" : "^(\(exponent.plainText))"))
        let explanation: String
        if let shownRoot = rootedPowerText(base, exponent, result) {
            explanation = "The bottom of the power is the root: \(written) = \(shownRoot)"
        } else if let k = exponent.integer, (2...5).contains(k), base.integer != nil || base.isExactNonInteger {
            let repeated = Array(repeating: baseText, count: k).joined(separator: " × ")
            explanation = "\(written) means \(repeated) = \(result.plainText)"
        } else if let k = exponent.integer, k < 0 {
            explanation = "A negative power means 1 over: \(written) = \(result.plainText)"
        } else if exponent.integer == 0 {
            explanation = "Anything to the power 0 is 1"
        } else {
            explanation = "Work out the power: \(written) = \(result.plainText)"
        }
        return (.number(result), explanation)
    }

    /// 27^(2/3) → "(∛27)² = 3² = 9" when the root comes out whole.
    private static func rootedPowerText(_ base: Num, _ exponent: Num, _ result: Num) -> String? {
        guard let b = base.integer, b > 1, let r = exponent.rational, !r.isInteger, r.numerator > 0,
              r.denominator <= 8 else { return nil }
        let q = r.denominator
        let guess = Int(pow(Double(b), 1 / Double(q)).rounded())
        guard guess > 1, integerPower(guess, q) == b else { return nil }
        let rootText = rootExpression(.number(.integer(b)), index: q).row.plainText
        let p = r.numerator
        if p == 1 { return "\(rootText) = \(guess)" }
        let raised = superscriptText(String(p)) ?? "^\(p)"
        return "(\(rootText))\(raised) = \(guess)\(raised) = \(result.plainText)"
    }

    private static func squareRoot(_ a: MathExpr) throws -> (MathExpr, String) {
        let x = try require(a)
        let result = try x.squareRoot()
        if case .exact = result {
            return (.number(result), "√\(x.plainText) = \(result.plainText), because \(shown(result)) × \(shown(result)) = \(x.plainText)")
        }
        return (.number(result), "√\(x.plainText) ≈ \(result.plainText)")
    }

    // MARK: Values

    static func value(of expression: MathExpr) -> Num? {
        switch expression {
        case .number(let n): return n
        case .scaledFraction(let top, let bottom): return Rational(top, bottom).map(Num.exact)
        case .constant(let name): return name == "π" ? .approx(.pi) : .approx(exp(1.0))
        default: return nil
        }
    }

    private static func require(_ expression: MathExpr) throws -> Num {
        guard let value = value(of: expression) else { throw CalcError.syntax("Can't work that out") }
        return value
    }

    private static func fractionParts(_ expression: MathExpr) -> (top: Int, bottom: Int)? {
        switch expression {
        case .scaledFraction(let top, let bottom): return (top, bottom)
        case .number(.exact(let r)): return (r.numerator, r.denominator)
        default: return nil
        }
    }

    /// Works out an expression directly, with an optional value for the unknown.
    static func evaluate(_ expression: MathExpr, x: Num? = nil) throws -> Num {
        switch expression {
        case .number(let n):
            return n
        case .scaledFraction(let top, let bottom):
            guard let r = Rational(top, bottom) else { throw CalcError.divisionByZero }
            return .exact(r)
        case .constant(let name):
            return name == "π" ? .approx(.pi) : .approx(exp(1.0))
        case .variable:
            guard let x else { throw CalcError.syntax("There's an unknown letter") }
            return x
        case .add(let a, let b):
            return try evaluate(a, x: x).plus(evaluate(b, x: x))
        case .subtract(let a, let b):
            return try evaluate(a, x: x).minus(evaluate(b, x: x))
        case .multiply(let a, let b, _):
            return try evaluate(a, x: x).times(evaluate(b, x: x))
        case .divide(let a, let b), .fraction(let a, let b):
            return try evaluate(a, x: x).divided(by: evaluate(b, x: x))
        case .power(let a, let b):
            return try evaluate(a, x: x).raised(to: evaluate(b, x: x))
        case .root(let a):
            return try evaluate(a, x: x).squareRoot()
        case .negate(let a):
            return try evaluate(a, x: x).negated
        case .group(let a):
            return try evaluate(a, x: x)
        case .plusMinus:
            throw CalcError.syntax("Can't work out ±")
        case .function(let name, let a):
            return try functionValue(name, evaluate(a, x: x))
        }
    }

    static func notes(for value: Num) -> [String] {
        guard case .exact(let r) = value, !r.isInteger else { return [] }
        var notes = ["≈ " + NumberFormat.approximate(r.doubleValue)]
        if let mixed = r.mixedNumberText { notes.append("Mixed number: " + mixed) }
        return notes
    }

    // MARK: Equations

    static func solveEquation(_ left: MathExpr, _ right: MathExpr, solvingFor target: String? = nil) throws -> MathSolution {
        let names = left.variables.union(right.variables)
        if names.count > 1 {
            // A formula: 2x + 3y = 6, y = mx + b for x, A = πr² for r.
            do {
                return try literalEquation(left, right, target: target)
            } catch {
                // a = p(1 + r)ⁿ for n: the letter is in one place, so undo what's around it.
                if let t = target, let undone = literalByUndoing(left, right, target: t) { return undone }
                throw error
            }
        }
        let problem = MathExpr.equationRow(left, right)
        guard let v = names.first else {
            return try checkEquality(left, right, problem: problem)
        }
        // |x|, logs, x in a power, √ of x, x in a bottom.
        if let special = try specialEquation(left, right, variable: v, problem: problem) {
            return special
        }
        // (x + 8)² = 36 or 3(x − 15)² = 6: take square roots rather than multiplying out.
        if let squared = try squareRootMethod(left, right, variable: v, problem: problem) {
            return squared
        }

        let leftPoly = try polynomial(left, variable: v)
        let rightPoly = try polynomial(right, variable: v)
        var steps = StepList()
        let tidy = MathExpr.equationRow(leftPoly.expression(v), rightPoly.expression(v))
        if tidy.plainText != problem.plainText {
            steps.add("Expand brackets and combine like terms", tidy)
        }
        let difference = leftPoly.minus(rightPoly).degree
        if difference >= 3 {
            return try solveHigher(leftPoly, rightPoly, variable: v, problem: problem, steps: steps)
        }
        if difference == 2 {
            return try solveQuadratic(leftPoly, rightPoly, variable: v, problem: problem, steps: steps)
        }
        return try solveLinear(left, right, leftPoly, rightPoly, variable: v, problem: problem, steps: steps)
    }

    private static func solveLinear(_ originalLeft: MathExpr, _ originalRight: MathExpr,
                                    _ leftPoly: Poly, _ rightPoly: Poly,
                                    variable v: String, problem: MathRow, steps: StepList) throws -> MathSolution {
        var steps = steps
        var l = leftPoly
        var r = rightPoly

        func show(_ explanation: String) {
            steps.add(explanation, MathExpr.equationRow(l.expression(v), r.expression(v)))
        }

        func moveToLeft(power: Int) {
            let k = r.coefficient(power)
            guard !k.isZero else { return }
            let move = r.term(power)
            l = l.minus(move)
            r = r.minus(move)
            let term = Poly.term(k.isNegative ? k.negated : k, power: power, variable: v).row.plainText
            show(k.isNegative ? "Add \(term) to both sides" : "Subtract \(term) from both sides")
        }

        // Unknown only on the right: swap the sides.
        if l.degree == 0 && !r.c[1].isZero {
            swap(&l, &r)
            show("Swap the two sides")
        }
        // Equal x², x³… on both sides cancel; then move the x terms across.
        for power in stride(from: max(r.degree, 2), through: 1, by: -1) {
            moveToLeft(power: power)
        }

        let a = l.c[1]
        if a.isZero {
            let always = l.c[0].minus(r.c[0]).isZero
            steps.add(always ? "Both sides are always the same" : "The two sides can never be equal",
                      MathExpr.equationRow(.number(l.c[0]), .number(r.c[0])))
            return noSolution(always ? "Every number works" : "No solution", problem: problem, steps: steps)
        }

        let constant = l.c[0]
        if !constant.isZero {
            l = l.minus(Poly(constant))
            r = r.minus(Poly(constant))
            show(constant.isNegative
                 ? "Add \(constant.negated.plainText) to both sides"
                 : "Subtract \(constant.plainText) from both sides")
        }

        if !a.isOne {
            let solved = try r.c[0].divided(by: a)
            let explanation: String
            if let fraction = a.rational, !fraction.isInteger, let flip = fraction.reciprocal {
                explanation = "Multiply both sides by \(Num.exact(flip).plainText)"
            } else if a.integer == -1 {
                explanation = "Multiply both sides by −1"
            } else {
                explanation = "Divide both sides by \(a.plainText)"
            }
            l = Poly(.zero, .one)
            r = Poly(solved)
            show(explanation)
        }

        let x = r.c[0]
        let leftValue = try evaluate(originalLeft, x: x)
        let check = MathExpr.equationRow(substitute(originalLeft, variable: v, with: x),
                                         substitute(originalRight, variable: v, with: x))
        steps.add("Check: put \(v) = \(x.plainText) back in. Both sides come to \(leftValue.plainText) ✓", check)

        let answer = MathExpr.equationRow(.variable(v), .number(x))
        var notes: [String] = []
        if x.isExactNonInteger { notes.append("\(v) ≈ \(NumberFormat.approximate(x.double))") }
        return MathSolution(problem: problem, steps: steps.steps, answer: answer, answerText: answer.plainText,
                            notes: notes, value: x.double, number: x)
    }

    private static func solveQuadratic(_ leftPoly: Poly, _ rightPoly: Poly, variable v: String,
                                       problem: MathRow, steps: StepList) throws -> MathSolution {
        var steps = steps
        var p = leftPoly.minus(rightPoly)
        let zero = MathExpr.number(.zero)
        let unknown = MathExpr.variable(v)

        if !rightPoly.isZero {
            steps.add("Move everything to one side", MathExpr.equationRow(p.expression(v), zero))
        }
        if p.c[2].isNegative {
            p = p.negated
            steps.add("Multiply both sides by −1", MathExpr.equationRow(p.expression(v), zero))
        }
        let a = p.c[2]
        let b = p.c[1]
        let c = p.c[0]

        // ax² + bx = 0 → x(ax + b) = 0
        if c.isZero {
            let inner = Poly(b, a).expression(v)
            steps.add("Factor out \(v)", MathExpr.equationRow(.multiply(unknown, .group(inner), implicit: true), zero))
            steps.add("A product is 0 when one of its parts is 0",
                      MathExpr.equationRow(unknown, zero) + MathRow.text(" or ") + MathExpr.equationRow(inner, zero))
            let other = try b.negated.divided(by: a)
            return rootsSolution(problem: problem, steps: steps, variable: v, roots: [.zero, other])
        }

        // ax² + c = 0 → x² = −c/a
        if b.isZero {
            let square = try c.negated.divided(by: a)
            steps.add("Get \(v)² by itself", MathExpr.equationRow(.power(unknown, .number(.integer(2))), .number(square)))
            guard !square.isNegative else {
                steps.add("A square can't be negative", MathRow.text("No real number works"))
                var none = noSolution("No real solution", problem: problem, steps: steps)
                if let note = complexNote(a: a, b: b, c: c, variable: v) { none.notes = [note] }
                return none
            }
            let root = try square.squareRoot()
            if case .approx = root, let exactSquare = square.rational,
               let f = factorization(of: p), let bigA = f.primitive.c[2].integer, let bigC = f.primitive.c[0].integer,
               let radical = radicalRoots(a: bigA, b: 0, c: bigC) {
                // Not a perfect square: keep it exact, in simplest radical form.
                steps.add("Take the square root of both sides",
                          unknown.row + MathRow.text(" = ±") + MathRow([.root(MathExpr.number(.exact(exactSquare)).row)]))
                let simplified = unknown.row + MathRow.text(" = ") + radicalRow(radical)
                if steps.steps.last?.math != simplified {
                    steps.add("Simplify the square root", simplified)
                }
                return radicalSolution(problem: problem, steps: steps, variable: v, radical: radical)
            }
            steps.add("Take the square root of both sides", unknown.row + MathRow.text(" = ±") + MathExpr.number(root).row)
            return rootsSolution(problem: problem, steps: steps, variable: v, roots: [root.negated, root])
        }

        // Factor it when it splits into brackets with whole numbers: (x + 2)(x + 3), (2x − 1)(x + 2), (x − 2)².
        if let factored = factoredQuadratic(p, variable: v, problem: problem, steps: steps) {
            return factored
        }

        // Otherwise the quadratic formula. With exact numbers the answer stays in simplest radical form.
        if let f = factorization(of: p), let bigA = f.primitive.c[2].integer, let bigB = f.primitive.c[1].integer,
           let bigC = f.primitive.c[0].integer, let radical = radicalRoots(a: bigA, b: bigB, c: bigC) {
            return formulaWithRadicals(f, a: bigA, b: bigB, c: bigC, radical: radical,
                                       variable: v, problem: problem, steps: steps)
        }

        // The discriminant b² − 4ac:
        let four = Num.integer(4)
        let discriminant = b.times(b).minus(four.times(a).times(c))
        let working = MathExpr.subtract(
            .power(.number(b), .number(.integer(2))),
            .multiply(.multiply(.number(four), .number(a), implicit: false), .number(c), implicit: false)
        )
        steps.add("Work out the discriminant, b² − 4ac", working.row + MathRow.text(" = ") + MathExpr.number(discriminant).row)
        guard !discriminant.isNegative else {
            steps.add("The discriminant is negative, so no real number works", MathRow.text("b² − 4ac < 0"))
            var none = noSolution("No real solution", problem: problem, steps: steps)
            if let note = complexNote(a: a, b: b, c: c, variable: v) { none.notes = [note] }
            return none
        }

        let rootOfD = try discriminant.squareRoot()
        let twoA = Num.integer(2).times(a)
        let low = try b.negated.minus(rootOfD).divided(by: twoA)
        let high = try b.negated.plus(rootOfD).divided(by: twoA)

        let formula = MathExpr.fraction(.plusMinus(.number(b.negated), .root(.number(discriminant))), .number(twoA))
        steps.add("Use the quadratic formula", MathExpr.equationRow(unknown, formula))
        if discriminant.isZero {
            steps.add("The discriminant is 0, so there's one answer", MathExpr.equationRow(unknown, .number(low)))
            return rootsSolution(problem: problem, steps: steps, variable: v, roots: [low])
        }
        if case .exact = rootOfD {
            steps.add("√\(discriminant.plainText) = \(rootOfD.plainText)",
                      MathExpr.equationRow(unknown, .fraction(.plusMinus(.number(b.negated), .number(rootOfD)), .number(twoA))))
        }
        return rootsSolution(problem: problem, steps: steps, variable: v, roots: [low, high])
    }

    private static func rootsSolution(problem: MathRow, steps: StepList, variable v: String, roots: [Num],
                                      radicals: [Radical] = []) -> MathSolution {
        let radicalValues = radicals.flatMap { [$0.low, $0.high] }
        var unique: [Num] = []
        for root in roots.sorted(by: { $0.double < $1.double })
        where !unique.contains(where: { abs($0.double - root.double) < 1e-12 })
            && !radicalValues.contains(where: { abs($0 - root.double) < 1e-9 * max(1, abs($0)) }) {
            unique.append(root)
        }
        var answer = MathRow()
        for (index, root) in unique.enumerated() {
            if index > 0 { answer = answer + MathRow.text(" or ") }
            answer = answer + MathExpr.equationRow(.variable(v), .number(root))
        }
        for r in radicals {
            if !answer.items.isEmpty { answer = answer + MathRow.text(" or ") }
            answer = answer + MathRow.text("\(v) = ") + radicalRow(r)
        }
        var approximations = unique.compactMap { root -> String? in
            guard root.isExactNonInteger else { return nil }
            return "\(v) ≈ \(NumberFormat.approximate(root.double))"
        }
        approximations += radicals.map {
            "\(v) ≈ \(NumberFormat.approximate($0.low)) or \(v) ≈ \(NumberFormat.approximate($0.high))"
        }
        return MathSolution(problem: problem, steps: steps.steps, answer: answer, answerText: answer.plainText,
                            notes: approximations, value: unique.first?.double ?? radicals.first?.low, number: unique.first)
    }

    private static func noSolution(_ text: String, problem: MathRow, steps: StepList) -> MathSolution {
        MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(text), answerText: text)
    }

    private static func checkEquality(_ left: MathExpr, _ right: MathExpr, problem: MathRow) throws -> MathSolution {
        let a = try evaluate(left)
        let b = try evaluate(right)
        let equal = abs(a.double - b.double) <= 1e-9 * max(1, abs(a.double))
        var steps = StepList()
        steps.add("Work out each side", MathExpr.equationRow(.number(a), .number(b)))
        return MathSolution(problem: problem, steps: steps.steps,
                            answer: MathRow.text(equal ? "True ✓" : "False ✗"),
                            answerText: equal ? "True" : "False")
    }

    // MARK: Simplifying expressions with x

    private static func simplify(_ expression: MathExpr, variable v: String) throws -> MathSolution {
        let p = try polynomial(expression, variable: v)
        // Typed multiplied out (x² + 5x + 6): factor it. Typed with brackets ((x + 2)(x + 3)): multiply it out.
        if let factored = factorExpression(expression, p, variable: v) {
            return factored
        }
        var steps = StepList()
        let tidy = p.expression(v)
        if tidy.row != expression.row {
            steps.add(isExpandedForm(expression) ? "Combine like terms" : "Expand brackets and combine like terms", tidy.row)
        }
        return MathSolution(problem: expression.row, steps: steps.steps, answer: tidy.row, answerText: tidy.row.plainText)
    }

    private static func polynomial(_ expression: MathExpr, variable v: String) throws -> Poly {
        switch expression {
        case .number(let n):
            return Poly(n)
        case .scaledFraction, .constant:
            let value = try evaluate(expression)
            return Poly(value)
        case .variable:
            return Poly(.zero, .one)
        case .add(let a, let b):
            return try polynomial(a, variable: v).plus(polynomial(b, variable: v))
        case .subtract(let a, let b):
            return try polynomial(a, variable: v).minus(polynomial(b, variable: v))
        case .multiply(let a, let b, _):
            return try polynomial(a, variable: v).times(polynomial(b, variable: v))
        case .divide(let a, let b), .fraction(let a, let b):
            let bottom = try polynomial(b, variable: v)
            guard bottom.degree == 0 else { throw CalcError.syntax("Dividing by \(v) isn't supported yet") }
            let scale = try Num.one.divided(by: bottom.c[0])
            return try polynomial(a, variable: v).scaled(by: scale)
        case .power(let a, let b):
            let exponent = try polynomial(b, variable: v)
            guard exponent.degree == 0 else { throw CalcError.syntax("\(v) in a power isn't supported yet") }
            let base = try polynomial(a, variable: v)
            if base.degree == 0 {
                let value = try base.c[0].raised(to: exponent.c[0])
                return Poly(value)
            }
            guard let k = exponent.c[0].integer, (0...Poly.maxDegree).contains(k) else {
                throw CalcError.syntax("Powers of \(v) must be whole numbers up to 12")
            }
            var result = Poly(.one)
            for _ in 0..<k { result = try result.times(base) }
            return result
        case .root(let a):
            let inner = try polynomial(a, variable: v)
            guard inner.degree == 0 else { throw CalcError.syntax("√ of \(v) isn't supported yet") }
            let value = try inner.c[0].squareRoot()
            return Poly(value)
        case .negate(let a):
            return try polynomial(a, variable: v).negated
        case .group(let a):
            return try polynomial(a, variable: v)
        case .plusMinus:
            throw CalcError.syntax("Check the problem")
        case .function(let name, let a):
            guard a.variables.isEmpty else { throw CalcError.syntax("Write it as an equation, like log(x) = 2") }
            return try Poly(functionValue(name, evaluate(a)))
        }
    }

    /// Puts a number in place of the unknown, for the "check" step: 2x + 3 → 2 × 4 + 3.
    private static func substitute(_ expression: MathExpr, variable v: String, with value: Num) -> MathExpr {
        if case .variable(let name) = expression, name == v {
            return value.isNegative || value.isExactNonInteger ? .group(.number(value)) : .number(value)
        }
        return expression.withChildren(expression.children.map { substitute($0, variable: v, with: value) })
    }

    // MARK: Text helpers

    private static func signed(_ i: Int) -> String { i < 0 ? "−\(-i)" : "\(i)" }
    private static func shown(_ i: Int) -> String { i < 0 ? "(−\(-i))" : "\(i)" }
    private static func shown(_ n: Num) -> String { n.isNegative ? "(\(n.plainText))" : n.plainText }

    private static func replacingMatches(of pattern: String, in text: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
    }
}

// MARK: - Higher powers and calculus

extension MathSolver {

    // MARK: Equations with x³ and up

    private static func solveHigher(_ leftPoly: Poly, _ rightPoly: Poly, variable v: String,
                                    problem: MathRow, steps: StepList) throws -> MathSolution {
        var steps = steps
        var p = leftPoly.minus(rightPoly)
        let zero = MathExpr.number(.zero)
        if !rightPoly.isZero {
            steps.add("Move everything to one side", MathExpr.equationRow(p.expression(v), zero))
        }
        if p.leading.isNegative {
            p = p.negated
            steps.add("Multiply both sides by −1", MathExpr.equationRow(p.expression(v), zero))
        }
        var radicals: [Radical] = []
        let roots = findRoots(p, variable: v, steps: &steps, radicals: &radicals)
        guard !roots.isEmpty else {
            steps.add("No real number makes it 0", MathRow.text("No real solution"))
            return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text("No real solution"),
                                answerText: "No real solution")
        }
        return rootsSolution(problem: problem, steps: steps, variable: v, roots: roots, radicals: radicals)
    }

    private static func findRoots(_ p: Poly, variable v: String, steps: inout StepList) -> [Num] {
        var radicals: [Radical] = []
        return findRoots(p, variable: v, steps: &steps, radicals: &radicals)
    }

    /// ax² + bx + c with fraction coefficients as whole numbers in simplest radical form, when b² − 4ac isn't a square.
    private static func integerRadical(_ q: Poly) -> Radical? {
        guard q.degree == 2, var w = wholeNumbers([q.c[0], q.c[1], q.c[2]]) else { return nil }
        if w[2] < 0 { w = w.map { -$0 } }
        return radicalRoots(a: w[2], b: w[1], c: w[0])
    }

    /// ±√u in simplest radical form: √(2/3) = √6/3. Nil when u is a perfect square or not positive.
    private static func squareRootRadical(_ u: Rational) -> Radical? {
        guard u.numerator > 0, let n = Rational.checkedMultiply(u.numerator, u.denominator),
              let root = simplifiedRoot(n), root.inside > 1 else { return nil }
        let g = Rational.gcd(root.outside, u.denominator)
        return Radical(whole: 0, coefficient: root.outside / g, radicand: root.inside, denominator: u.denominator / g,
                       discriminant: n, outside: root.outside, divisor: 1)
    }

    /// x⁴ + bx² + c = 0: a quadratic in u = x². Nil when the u answers aren't fractions (then it's solved numerically).
    private static func biquadraticRoots(_ p: Poly, variable v: String, steps: inout StepList,
                                         radicals: inout [Radical]) -> [Num]? {
        guard p.degree == 4, p.c[1].isZero, p.c[3].isZero else { return nil }
        let a = p.c[4], b = p.c[2], c = p.c[0]
        let d = b.times(b).minus(Num.integer(4).times(a).times(c))
        let u = MathExpr.variable("u")
        let zero = MathExpr.number(.zero)
        let inU = Poly(c, b, a)
        steps.add("Only even powers of \(v): let u = \(v)², so it's a quadratic in u", MathExpr.equationRow(inU.expression("u"), zero))
        if d.isNegative {
            steps.add("The quadratic in u has no real answers, so neither does \(v)", MathRow.text("No real solution"))
            return []
        }
        guard let rootOfD = try? d.squareRoot(), case .exact = rootOfD,
              let twoA = Optional(Num.integer(2).times(a)),
              let u1 = try? b.negated.minus(rootOfD).divided(by: twoA),
              let u2 = try? b.negated.plus(rootOfD).divided(by: twoA) else { return nil }
        let values = u1 == u2 ? [u1] : [u1, u2]
        steps.add("Solve for u", values.map { MathExpr.equationRow(u, .number($0)) }.reduce(MathRow()) { row, next in
            row.items.isEmpty ? next : row + MathRow.text(" or ") + next })
        var roots: [Num] = []
        for value in values {
            guard let r = value.rational else { return nil }
            let square = MathExpr.power(.variable(v), .number(.integer(2)))
            if r.isNegative {
                steps.add("\(v)² can't be negative, so \(v)² = \(value.plainText) gives nothing", MathExpr.equationRow(square, .number(value)))
            } else if r.numerator == 0 {
                roots.append(.zero)
                steps.add("\(v)² = 0 gives \(v) = 0", MathExpr.equationRow(.variable(v), zero))
            } else if let exact = r.squareRoot {
                roots += [.exact(exact.negated), .exact(exact)]
                steps.add("Take the square root of \(v)² = \(value.plainText)",
                          MathRow.text("\(v) = ±") + MathExpr.number(.exact(exact)).row)
            } else if let radical = squareRootRadical(r) {
                radicals.append(radical)
                roots += [.approx(radical.low), .approx(radical.high)]
                steps.add("Take the square root of \(v)² = \(value.plainText)", MathRow.text("\(v) = ") + radicalRow(radical))
            } else {
                return nil
            }
        }
        return roots
    }

    /// The real roots of p, exact where possible: factor out x, then try fraction roots
    /// (the rational root test), then the quadratic formula, then narrow in numerically.
    /// Roots like ±√2 also go in `radicals`, so the answer can show them exactly.
    private static func findRoots(_ p: Poly, variable v: String, steps: inout StepList, radicals: inout [Radical]) -> [Num] {
        let zero = MathExpr.number(.zero)
        let unknown = MathExpr.variable(v)
        var roots: [Num] = []
        var rest = p

        // x is a factor when there's no plain number.
        var zeroPower = 0
        while rest.degree > 0 && rest.c[0].isZero {
            rest = Poly(coefficients: Array(rest.c.dropFirst()))
            zeroPower += 1
        }
        if zeroPower > 0 {
            roots.append(.zero)
            let factor: MathExpr = zeroPower == 1 ? unknown : .power(unknown, .number(.integer(zeroPower)))
            let row = rest.degree == 0
                ? MathExpr.equationRow(factor, zero)
                : MathExpr.equationRow(.multiply(factor, .group(rest.expression(v)), implicit: true), zero)
            steps.add("Factor out \(factor.row.plainText), so \(v) = 0 is one answer", row)
        }

        // Fraction roots: each one splits off a factor (x − r).
        while rest.degree >= 3, let r = rationalRoot(of: rest) {
            rest = dividedByRoot(rest, r)
            roots.append(r)
            let factorText = Poly(r.negated, .one).expression(v)
            steps.add("Try \(v) = \(r.plainText): it makes it 0, so (\(factorText.row.plainText)) is a factor",
                      MathExpr.equationRow(.multiply(.group(factorText), .group(rest.expression(v)), implicit: true), zero))
        }

        switch rest.degree {
        case 0:
            break
        case 1:
            if let root = try? rest.c[0].negated.divided(by: rest.c[1]) {
                roots.append(root)
                steps.add("Solve the last part", MathExpr.equationRow(unknown, .number(root)))
            }
        case 2:
            let a = rest.c[2]
            let b = rest.c[1]
            let c = rest.c[0]
            let discriminant = b.times(b).minus(Num.integer(4).times(a).times(c))
            if let f = factorization(of: rest), f.splitsIntoBrackets, f.linear.count == 2 {
                // It splits into brackets: factor rather than use the formula.
                let found = f.linear.compactMap { try? $0.c[0].negated.divided(by: $0.c[1]) }
                roots.append(contentsOf: found)
                steps.add("Factor the \(v)² part", MathExpr.equationRow(factoredExpression(f, variable: v), zero))
            } else if discriminant.isNegative {
                steps.add("The \(v)² part has no real answers (its discriminant is negative)",
                          MathExpr.equationRow(rest.expression(v), zero))
            } else if let rootOfD = try? discriminant.squareRoot() {
                let twoA = Num.integer(2).times(a)
                let found = [b.negated.minus(rootOfD), b.negated.plus(rootOfD)].compactMap { try? $0.divided(by: twoA) }
                roots.append(contentsOf: found)
                steps.add("Solve the \(v)² part with the quadratic formula",
                          MathExpr.equationRow(unknown, .fraction(.plusMinus(.number(b.negated), .root(.number(discriminant))), .number(twoA))))
                if case .approx = rootOfD, let radical = integerRadical(rest) {
                    radicals.append(radical)
                    let simplest = MathRow.text("\(v) = ") + radicalRow(radical)
                    if steps.steps.last?.math != simplest { steps.add("Simplify", simplest) }
                }
            }
        default:
            if let found = biquadraticRoots(rest, variable: v, steps: &steps, radicals: &radicals) {
                roots.append(contentsOf: found)
                break
            }
            let numeric = numericRoots(rest).map { Num.approx($0) }
            roots.append(contentsOf: numeric)
            steps.add("No whole-number or fraction answers are left, so narrow in on the rest numerically",
                      MathExpr.equationRow(rest.expression(v), zero))
        }
        return roots
    }

    /// A root p/q where p divides the constant and q divides the leading coefficient, if there is one.
    private static func rationalRoot(of poly: Poly) -> Num? {
        // Clear fractions so every coefficient is a whole number.
        var scale = 1
        for coefficient in poly.c {
            guard let r = coefficient.rational, let next = Rational.lcm(scale, r.denominator) else { return nil }
            scale = next
        }
        var whole: [Int] = []
        for coefficient in poly.c {
            guard let r = coefficient.rational,
                  let value = Rational.checkedMultiply(r.numerator, scale / r.denominator) else { return nil }
            whole.append(value)
        }
        let constant = abs(whole[0])
        let leading = abs(whole[poly.degree])
        guard constant > 0, constant <= 1_000_000_000, leading <= 1_000_000_000 else { return nil }

        var candidates: [Rational] = []
        for top in divisors(of: constant) {
            for bottom in divisors(of: leading) {
                for sign in [1, -1] {
                    if let r = Rational(sign * top, bottom), !candidates.contains(r) { candidates.append(r) }
                }
            }
            if candidates.count > 4000 { break }
        }
        candidates.sort { first, second in
            let a = abs(first.doubleValue)
            let b = abs(second.doubleValue)
            return a == b ? first.doubleValue > second.doubleValue : a < b
        }
        for candidate in candidates where poly.value(at: .exact(candidate)).isZero {
            return .exact(candidate)
        }
        return nil
    }

    private static func divisors(of n: Int) -> [Int] {
        guard n > 0 else { return [] }
        var small: [Int] = []
        var large: [Int] = []
        var i = 1
        while i * i <= n {
            if n % i == 0 {
                small.append(i)
                if i != n / i { large.append(n / i) }
            }
            i += 1
        }
        return small + large.reversed()
    }

    /// Synthetic division by (x − r).
    private static func dividedByRoot(_ p: Poly, _ r: Num) -> Poly {
        let n = p.degree
        var quotient = [Num](repeating: .zero, count: n)
        quotient[n - 1] = p.c[n]
        if n >= 2 {
            for k in stride(from: n - 1, through: 1, by: -1) {
                quotient[k - 1] = p.c[k].plus(r.times(quotient[k]))
            }
        }
        return Poly(coefficients: quotient)
    }

    /// Real roots found by scanning for sign changes and narrowing in (bisection).
    private static func numericRoots(_ p: Poly) -> [Double] {
        let n = p.degree
        guard n >= 1 else { return [] }
        let a = p.c.map(\.double)
        func f(_ x: Double) -> Double {
            var result = 0.0
            for power in stride(from: n, through: 0, by: -1) { result = result * x + a[power] }
            return result
        }
        var bound = 1.0
        for power in 0..<n { bound = max(bound, 1 + abs(a[power] / a[n])) }
        var roots: [Double] = []
        let samples = 4000
        var previousX = -bound
        var previousY = f(previousX)
        for k in 1...samples {
            let x = -bound + 2 * bound * Double(k) / Double(samples)
            let y = f(x)
            if previousY == 0 {
                roots.append(previousX)
            } else if previousY * y < 0 {
                var low = previousX
                var high = x
                var fLow = previousY
                for _ in 0..<200 {
                    let middle = (low + high) / 2
                    let fMiddle = f(middle)
                    if fMiddle == 0 {
                        low = middle
                        high = middle
                        break
                    }
                    if fLow * fMiddle < 0 {
                        high = middle
                    } else {
                        low = middle
                        fLow = fMiddle
                    }
                }
                roots.append((low + high) / 2)
            }
            previousX = x
            previousY = y
        }
        if previousY == 0 { roots.append(previousX) }
        // Roots where the curve only touches zero show up as turning points.
        if n >= 2 {
            for turning in numericRoots(p.derivative) where abs(f(turning)) < 1e-9 * max(1, abs(a[n])) {
                roots.append(turning)
            }
        }
        var unique: [Double] = []
        for root in roots.sorted() where !unique.contains(where: { abs($0 - root) < 1e-7 }) {
            unique.append(abs(root) < 1e-12 ? 0 : root)
        }
        return unique
    }

    // MARK: Calculus commands

    /// "d/dx x³ − 3x", "derivative of …", "∫ 2x dx", "integral of x² from 0 to 3", "minimum of x² − 4x + 1".
    fileprivate static func calculus(_ text: String) throws -> MathSolution? {
        var s = text.trimmingCharacters(in: .whitespaces)
        s = replacingMatches(of: #"^(?:find|work out)\s+(?:the\s+)?"#, in: s, with: "")
        s = replacingMatches(of: #"\s+with respect to\s+[a-z]\s*$"#, in: s, with: "")

        if let g = groups(#"^(?:d/d([a-z])\s*|(?:the\s+)?derivative\s+of\s+|differentiate\s+)(.+)$"#, s) {
            return try derivative(of: stripFunctionName(g[1]), variable: g[0].isEmpty ? nil : g[0])
        }
        if let g = groups(#"^(?:∫|(?:the\s+)?integral\s+of\s+|integrate\s+)\s*(.+?)(?:\s*d([a-z]))?(?:\s+from\s+(.+?)\s+to\s+(.+))?$"#, s) {
            return try integral(of: stripFunctionName(g[0]), variable: g[1].isEmpty ? nil : g[1],
                                from: g[2].isEmpty ? nil : g[2], to: g[3].isEmpty ? nil : g[3])
        }
        if let g = groups(#"^(?:the\s+)?(minimum|minimize|minimise|min|maximum|maximize|maximise|max)\b(?:\s+(?:value\s+)?of)?\s*(.+)$"#, s) {
            return try extreme(of: stripFunctionName(g[1]), findingMinimum: g[0].lowercased().hasPrefix("min"))
        }
        return nil
    }

    /// "f(x) = x²" or "y = x²" → "x²"
    private static func stripFunctionName(_ text: String) -> String {
        replacingMatches(of: #"^\s*(?:[a-z]\s*\(\s*[a-z]\s*\)|y)\s*=\s*"#, in: text, with: "")
    }

    private static func calculusPolynomial(_ text: String, variable given: String?, what: String) throws -> (MathExpr, Poly, String) {
        let expression = try MathParser.parse(text)
        let names = expression.variables
        guard names.count <= 1 else { throw CalcError.syntax("Use just one letter, like x") }
        let v = given ?? names.first ?? "x"
        do {
            let p = try polynomial(expression, variable: v)
            return (expression, p, v)
        } catch {
            throw CalcError.syntax("\(what) works for polynomials so far, like 3x² + 2x − 5")
        }
    }

    private static func derivative(of text: String, variable given: String?) throws -> MathSolution {
        let (expression, p, v) = try calculusPolynomial(text, variable: given, what: "Differentiating")
        var steps = StepList()
        let tidy = p.expression(v)
        if tidy.row != expression.row { steps.add("Expand and combine like terms", tidy.row) }
        let d = p.derivative
        var changes: [String] = []
        for power in stride(from: p.degree, through: 0, by: -1) where !p.coefficient(power).isZero {
            let before = p.term(power).expression(v).row.plainText
            let after = power == 0 ? "0" : p.term(power).derivative.expression(v).row.plainText
            changes.append("\(before) → \(after)")
        }
        steps.add("Power rule: bring the power down and lower it by 1; a plain number becomes 0. "
                  + changes.joined(separator: ", "),
                  MathRow.text("d/d\(v) = ") + d.expression(v).row)
        let problem = MathRow.text("d/d\(v) ") + MathExpr.parenthesized(expression.row)
        let answer = d.expression(v).row
        return MathSolution(problem: problem, steps: steps.steps, answer: answer, answerText: answer.plainText)
    }

    private static func integral(of text: String, variable given: String?, from lower: String?, to upper: String?) throws -> MathSolution {
        let (expression, p, v) = try calculusPolynomial(text, variable: given, what: "Integrating")
        var steps = StepList()
        let tidy = p.expression(v)
        if tidy.row != expression.row { steps.add("Expand and combine like terms", tidy.row) }
        let antiderivative = try p.antiderivative()
        steps.add("Power rule for integrals: raise each power by 1, then divide by the new power",
                  antiderivative.expression(v).row + MathRow.text(" + C"))
        var problem = MathRow.text("∫ ") + MathExpr.parenthesized(expression.row) + MathRow.text(" d\(v)")

        guard let lower, let upper else {
            let answer = antiderivative.expression(v).row + MathRow.text(" + C")
            return MathSolution(problem: problem, steps: steps.steps, answer: answer, answerText: answer.plainText)
        }
        let a = try evaluate(MathParser.parse(lower))
        let b = try evaluate(MathParser.parse(upper))
        problem = problem + MathRow.text(" from \(a.plainText) to \(b.plainText)")
        let atUpper = antiderivative.value(at: b)
        let atLower = antiderivative.value(at: a)
        let result = atUpper.minus(atLower)
        steps.add("Put in the limits: F(\(b.plainText)) − F(\(a.plainText))",
                  MathExpr.subtract(.number(atUpper), .number(atLower)).row + MathRow.text(" = ") + MathExpr.number(result).row)
        return MathSolution(problem: problem, steps: steps.steps, answer: MathExpr.number(result).row,
                            answerText: result.plainText, notes: notes(for: result), value: result.double, number: result)
    }

    private static func extreme(of text: String, findingMinimum: Bool) throws -> MathSolution {
        let (expression, p, v) = try calculusPolynomial(text, variable: nil, what: "Finding a minimum or maximum")
        let word = findingMinimum ? "minimum" : "maximum"
        let problem = MathRow.text(findingMinimum ? "Minimum of " : "Maximum of ") + expression.row
        guard p.degree >= 2 else {
            throw CalcError.syntax("A straight line has no \(word)")
        }
        var steps = StepList()
        let d = p.derivative
        let dd = d.derivative
        steps.add("Take the derivative (the slope)", MathRow.text("f′(\(v)) = ") + d.expression(v).row)
        steps.add("The \(word) is where the slope is 0", MathExpr.equationRow(d.expression(v), .number(.zero)))
        let critical = findRoots(d, variable: v, steps: &steps)
        steps.add("Second derivative: it says which way the curve bends", MathRow.text("f″(\(v)) = ") + dd.expression(v).row)

        var bestX: Num? = nil
        var bestY: Num? = nil
        for x in critical {
            let bend = dd.value(at: x).double
            let y = p.value(at: x)
            let kind: String
            if bend > 1e-12 {
                kind = "it curves up, so it's a minimum"
            } else if bend < -1e-12 {
                kind = "it curves down, so it's a maximum"
            } else {
                kind = "it's flat, so neither"
            }
            steps.add("At \(v) = \(x.plainText), f″ = \(NumberFormat.approximate(bend)): \(kind)",
                      MathRow.text("f(\(x.plainText)) = ") + MathExpr.number(y).row)
            let wanted = findingMinimum ? bend > 1e-12 : bend < -1e-12
            guard wanted else { continue }
            if let current = bestY {
                let better = findingMinimum ? y.double < current.double : y.double > current.double
                if !better { continue }
            }
            bestX = x
            bestY = y
        }
        guard let x = bestX, let y = bestY else {
            let text = "No \(word)"
            return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(text), answerText: text)
        }
        // An even power with the right sign means this is the lowest (or highest) point overall.
        let global = p.degree % 2 == 0 && (findingMinimum ? !p.leading.isNegative : p.leading.isNegative)
        let label = global ? "\(word.capitalized) value " : "Local \(word) value "
        let answer = MathRow.text(label) + MathExpr.number(y).row + MathRow.text(" at \(v) = ") + MathExpr.number(x).row
        var notes: [String] = []
        if !global {
            notes.append("The graph keeps going \(findingMinimum ? "down" : "up") forever, so this is only a local \(word)")
        }
        return MathSolution(problem: problem, steps: steps.steps, answer: answer, answerText: answer.plainText,
                            notes: notes, value: y.double, number: y)
    }

    private static func groups(_ pattern: String, _ text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, options: [], range: NSRange(text.startIndex..., in: text))
        else { return nil }
        return (1..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
        }
    }
}

// MARK: - Systems, inequalities and trig equations

extension MathSolver {

    // MARK: Two equations, two unknowns

    /// A linear expression: Σ terms[name]·name + constant.
    private struct Linear {
        var terms: [String: Num] = [:]
        var constant: Num = .zero

        var isConstant: Bool { terms.values.allSatisfy(\.isZero) }

        func plus(_ other: Linear) -> Linear {
            var result = self
            for (name, k) in other.terms { result.terms[name] = (result.terms[name] ?? .zero).plus(k) }
            result.constant = constant.plus(other.constant)
            return result
        }

        func scaled(by k: Num) -> Linear {
            Linear(terms: terms.mapValues { $0.times(k) }, constant: constant.times(k))
        }

        func coefficient(_ name: String) -> Num { terms[name] ?? .zero }
    }

    private static func linear(_ expression: MathExpr) throws -> Linear {
        switch expression {
        case .number(let n):
            return Linear(constant: n)
        case .scaledFraction, .constant:
            return Linear(constant: try evaluate(expression))
        case .variable(let name):
            return Linear(terms: [name: .one])
        case .add(let a, let b):
            return try linear(a).plus(linear(b))
        case .subtract(let a, let b):
            return try linear(a).plus(linear(b).scaled(by: Num.integer(-1)))
        case .negate(let a):
            return try linear(a).scaled(by: Num.integer(-1))
        case .group(let a):
            return try linear(a)
        case .multiply(let a, let b, _):
            let left = try linear(a)
            let right = try linear(b)
            if left.isConstant { return right.scaled(by: left.constant) }
            if right.isConstant { return left.scaled(by: right.constant) }
            throw CalcError.syntax("Two-equation problems need straight-line equations, like 2x + y = 5")
        case .divide(let a, let b), .fraction(let a, let b):
            let bottom = try linear(b)
            guard bottom.isConstant else { throw CalcError.syntax("Dividing by a letter isn't supported yet") }
            return try linear(a).scaled(by: Num.one.divided(by: bottom.constant))
        case .power(let a, let b):
            let base = try linear(a)
            let exponent = try linear(b)
            guard exponent.isConstant else { throw CalcError.syntax("Letters in powers aren't supported yet") }
            if base.isConstant { return Linear(constant: try base.constant.raised(to: exponent.constant)) }
            if exponent.constant.isOne { return base }
            throw CalcError.syntax("Two-equation problems need straight-line equations, like 2x + y = 5")
        case .root(let a):
            let inner = try linear(a)
            guard inner.isConstant else { throw CalcError.syntax("√ of a letter isn't supported here") }
            return Linear(constant: try inner.constant.squareRoot())
        case .plusMinus:
            throw CalcError.syntax("Check the problem")
        case .function(let name, let a):
            guard a.variables.isEmpty else {
                throw CalcError.syntax("Two-equation problems need straight-line equations, like 2x + y = 5")
            }
            return Linear(constant: try functionValue(name, evaluate(a)))
        }
    }

    /// k₁·a + k₂·b + c written the usual way.
    private static func linearExpression(_ parts: [(Num, String?)]) -> MathExpr {
        var result: MathExpr?
        for (k, name) in parts where !k.isZero {
            let size = k.isNegative ? k.negated : k
            let term: MathExpr = name.map { Poly.term(size, power: 1, variable: $0) } ?? .number(size)
            if let soFar = result {
                result = k.isNegative ? .subtract(soFar, term) : .add(soFar, term)
            } else {
                result = k.isNegative ? .negate(term) : term
            }
        }
        return result ?? .number(.zero)
    }

    fileprivate static func system(_ text: String) throws -> MathSolution? {
        let count = text.filter({ $0 == "=" }).count
        guard count == 2 || count == 3 else { return nil }
        let parts = replacingMatches(of: #"\s*(?:,|;|\band\b)\s*"#, in: text, with: "\u{1}")
            .split(separator: "\u{1}").map { String($0) }.filter { $0.contains("=") }
        guard parts.count == count else { return nil }

        var sidesList: [(left: MathExpr, right: MathExpr)] = []
        for part in parts {
            let sides = part.split(separator: "=", omittingEmptySubsequences: false).map(String.init)
            guard sides.count == 2, !sides[0].trimmingCharacters(in: .whitespaces).isEmpty,
                  !sides[1].trimmingCharacters(in: .whitespaces).isEmpty
            else { throw CalcError.syntax("Write each equation like 2x + y = 5") }
            let left = try MathParser.parse(sides[0])
            let right = try MathParser.parse(sides[1])
            sidesList.append((left, right))
        }
        let forms: [Linear?] = sidesList.map { pair in
            try? linear(pair.left).plus(linear(pair.right).scaled(by: Num.integer(-1)))
        }
        if count == 3 {
            let found = forms.compactMap { $0 }
            guard found.count == 3 else {
                throw CalcError.syntax("Three equations need to be straight-line, like x + y + z = 6")
            }
            return try system3(sidesList, forms: found)
        }
        // A curve, like y = x² with y = x + 2: put one into the other.
        if forms.contains(where: { $0 == nil }) { return try substitutionSystem(sidesList) }

        var equations: [(left: MathExpr, right: MathExpr, form: Linear)] = []
        for (index, pair) in sidesList.enumerated() {
            guard let form = forms[index] else { continue }
            equations.append((pair.left, pair.right, form))
        }

        let names = Set(equations.flatMap { $0.form.terms.filter { !$0.value.isZero }.map(\.key) }).sorted()
        guard names.count == 2 else {
            throw CalcError.syntax(names.count < 2 ? "Two equations need two letters, like x and y" : "Use just two letters, like x and y")
        }
        let (p, q) = (names[0], names[1])
        let a1 = equations[0].form.coefficient(p), b1 = equations[0].form.coefficient(q), c1 = equations[0].form.constant.negated
        let a2 = equations[1].form.coefficient(p), b2 = equations[1].form.coefficient(q), c2 = equations[1].form.constant.negated

        func standard(_ a: Num, _ b: Num, _ c: Num) -> MathRow {
            MathExpr.equationRow(linearExpression([(a, p), (b, q)]), .number(c))
        }
        let both = { (first: MathRow, second: MathRow) in first + MathRow.text("   and   ") + second }

        let problem = both(MathExpr.equationRow(equations[0].left, equations[0].right),
                           MathExpr.equationRow(equations[1].left, equations[1].right))
        var steps = StepList()
        let tidy = both(standard(a1, b1, c1), standard(a2, b2, c2))
        if tidy != problem { steps.add("Write both in the form a\(p) + b\(q) = c", tidy) }

        let determinant = a1.times(b2).minus(a2.times(b1))
        if determinant.isZero {
            let sameLine = a1.times(c2).minus(a2.times(c1)).isZero && b1.times(c2).minus(b2.times(c1)).isZero
            let text = sameLine ? "Infinitely many solutions" : "No solution"
            steps.add(sameLine ? "Both equations describe the same line, so every point on it works"
                               : "The lines are parallel, so they never meet",
                      MathRow.text(text))
            return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(text), answerText: text)
        }

        // Eliminate q: multiply so the q terms match, then subtract.
        let x: Num
        if b1.isZero || b2.isZero {
            let (a, c) = b1.isZero ? (a1, c1) : (a2, c2)
            x = try c.divided(by: a)
            steps.add("One equation has only \(p), so solve it", MathExpr.equationRow(.variable(p), .number(x)))
        } else {
            if !b2.isOne || !b1.isOne {
                steps.add("Multiply the first equation by \(b2.plainText) and the second by \(b1.plainText) so the \(q) terms match",
                          both(standard(a1.times(b2), b1.times(b2), c1.times(b2)), standard(a2.times(b1), b2.times(b1), c2.times(b1))))
            }
            let left = a1.times(b2).minus(a2.times(b1))
            let right = c1.times(b2).minus(c2.times(b1))
            steps.add("Subtract the second from the first: the \(q) terms cancel",
                      MathExpr.equationRow(linearExpression([(left, p)]), .number(right)))
            x = try right.divided(by: left)
            if !left.isOne {
                steps.add("Divide both sides by \(left.plainText)", MathExpr.equationRow(.variable(p), .number(x)))
            }
        }

        // Put x back into an equation that has q.
        let (a, b, c) = b1.isZero ? (a2, b2, c2) : (a1, b1, c1)
        let rest = c.minus(a.times(x))
        let y = try rest.divided(by: b)
        steps.add("Put \(p) = \(x.plainText) into \(b1.isZero ? "the second" : "the first") equation",
                  MathExpr.equationRow(linearExpression([(b, q)]), .number(rest)))
        if !b.isOne {
            steps.add("Divide both sides by \(b.plainText)", MathExpr.equationRow(.variable(q), .number(y)))
        }
        let check = a2.times(x).plus(b2.times(y))
        steps.add("Check in the second equation: \(a2.plainText)·\(x.plainText) + \(b2.plainText)·\(y.plainText) = \(check.plainText) ✓",
                  standard(a2, b2, c2))

        let answer = MathExpr.equationRow(.variable(p), .number(x)) + MathRow.text(", ") + MathExpr.equationRow(.variable(q), .number(y))
        return MathSolution(problem: problem, steps: steps.steps, answer: answer, answerText: answer.plainText,
                            value: x.double, number: x)
    }

    // MARK: Inequalities

    private enum Relation: String {
        case less = "<", lessOrEqual = "≤", greater = ">", greaterOrEqual = "≥"

        var flipped: Relation {
            switch self {
            case .less: return .greater
            case .lessOrEqual: return .greaterOrEqual
            case .greater: return .less
            case .greaterOrEqual: return .lessOrEqual
            }
        }
        var includesEqual: Bool { self == .lessOrEqual || self == .greaterOrEqual }

        /// Whether `value` (relation) 0 holds.
        func holds(_ value: Double) -> Bool {
            let tolerance = 1e-12
            switch self {
            case .less: return value < -tolerance
            case .lessOrEqual: return value <= tolerance
            case .greater: return value > tolerance
            case .greaterOrEqual: return value >= -tolerance
            }
        }
    }

    fileprivate static func inequality(_ text: String) throws -> MathSolution? {
        let symbols = text.filter { "<>≤≥".contains($0) }
        guard !symbols.isEmpty else { return nil }
        guard symbols.count == 1, let symbol = symbols.first, let relation = Relation(rawValue: String(symbol)),
              !text.contains("=")
        else { throw CalcError.syntax("Use one <, >, ≤ or ≥") }
        let sides = text.split(separator: symbol, omittingEmptySubsequences: false).map(String.init)
        guard sides.count == 2, !sides[0].trimmingCharacters(in: .whitespaces).isEmpty,
              !sides[1].trimmingCharacters(in: .whitespaces).isEmpty
        else { throw CalcError.syntax("Write something on both sides of \(symbol)") }

        let left = try MathParser.parse(sides[0])
        let right = try MathParser.parse(sides[1])
        let names = left.variables.union(right.variables)
        guard names.count <= 1 else { throw CalcError.syntax("Use just one letter, like x") }
        let v = names.first ?? "x"
        let problem = left.row + MathRow.text(" \(relation.rawValue) ") + right.row
        if hasLetterBelow(left, variable: v) || hasLetterBelow(right, variable: v) {
            return try rationalInequality(left, right, relation: relation, variable: v, problem: problem)
        }
        let leftPoly = try polynomial(left, variable: v)
        let rightPoly = try polynomial(right, variable: v)
        var steps = StepList()

        func row(_ l: MathExpr, _ r: Relation, _ rightSide: MathExpr) -> MathRow {
            l.row + MathRow.text(" \(r.rawValue) ") + rightSide.row
        }
        func finish(_ text: String, value: Num? = nil) -> MathSolution {
            MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(text), answerText: text,
                         notes: intervalNotes(text, variable: v), value: value?.double, number: value)
        }

        let tidy = row(leftPoly.expression(v), relation, rightPoly.expression(v))
        if tidy != problem { steps.add("Expand brackets and combine like terms", tidy) }

        let difference = leftPoly.minus(rightPoly)
        if difference.degree == 0 {
            let holds = relation.holds(difference.c[0].double)
            steps.add(holds ? "That's always true" : "That's never true",
                      row(.number(leftPoly.c[0]), relation, .number(rightPoly.c[0])))
            return finish(holds ? "Every number works" : "No solution")
        }

        // Straight-line inequalities: solve like an equation, flipping the sign when dividing by a negative.
        if difference.degree == 1 && leftPoly.degree <= 1 && rightPoly.degree <= 1 {
            var l = leftPoly
            var r = rightPoly
            var currentRelation = relation
            if !r.c[1].isZero {
                let k = r.c[1]
                let term = Poly.term(k.isNegative ? k.negated : k, power: 1, variable: v).row.plainText
                l = l.minus(r.term(1))
                r = r.minus(r.term(1))
                steps.add(k.isNegative ? "Add \(term) to both sides" : "Subtract \(term) from both sides",
                          row(l.expression(v), currentRelation, r.expression(v)))
            }
            if !l.c[0].isZero {
                let k = l.c[0]
                l = l.minus(Poly(k))
                r = r.minus(Poly(k))
                steps.add(k.isNegative ? "Add \(k.negated.plainText) to both sides" : "Subtract \(k.plainText) from both sides",
                          row(l.expression(v), currentRelation, r.expression(v)))
            }
            let a = l.c[1]
            let bound = try r.c[0].divided(by: a)
            if !a.isOne {
                if a.isNegative {
                    currentRelation = currentRelation.flipped
                    steps.add("Divide both sides by \(a.plainText). Dividing by a negative flips the sign",
                              row(.variable(v), currentRelation, .number(bound)))
                } else {
                    steps.add("Divide both sides by \(a.plainText)", row(.variable(v), currentRelation, .number(bound)))
                }
            }
            return finish("\(v) \(currentRelation.rawValue) \(bound.plainText)", value: bound)
        }

        // Curves: find where it equals 0, then test a number in each section.
        var p = difference
        var currentRelation = relation
        if p.leading.isNegative {
            p = p.negated
            currentRelation = currentRelation.flipped
        }
        steps.add("Move everything to one side", row(p.expression(v), currentRelation, .number(.zero)))
        steps.add("Find where it equals 0", MathExpr.equationRow(p.expression(v), .number(.zero)))
        var roots = findRoots(p, variable: v, steps: &steps)
        roots.sort { $0.double < $1.double }
        var unique: [Num] = []
        for root in roots where !unique.contains(where: { abs($0.double - root.double) < 1e-9 }) { unique.append(root) }

        func f(_ x: Double) -> Double { p.value(at: .approx(x)).double }
        // Sections between the roots, and the roots themselves: does each one work?
        var pieces: [(ok: Bool, isRoot: Bool, index: Int)] = []
        var summary: [String] = []
        for i in 0...unique.count {
            let low = i == 0 ? nil : unique[i - 1].double
            let high = i == unique.count ? nil : unique[i].double
            let test: Double
            switch (low, high) {
            case (nil, nil): test = 0
            case (nil, let h?): test = h - 1
            case (let l?, nil): test = l + 1
            case (let l?, let h?): test = (l + h) / 2
            }
            let ok = currentRelation.holds(f(test))
            pieces.append((ok, false, i))
            summary.append("\(v) = \(NumberFormat.approximate(test)) gives \(ok ? "yes" : "no")")
            if i < unique.count { pieces.append((currentRelation.includesEqual, true, i)) }
        }
        steps.add("Test a number in each section: " + summary.joined(separator: "; "),
                  row(p.expression(v), currentRelation, .number(.zero)))

        // Join the sections that work into ranges.
        var answers: [String] = []
        var start: Int? = nil
        for (position, piece) in pieces.enumerated() {
            if piece.ok && start == nil { start = position }
            let endsHere = piece.ok && (position == pieces.count - 1 || !pieces[position + 1].ok)
            guard endsHere, let first = start else { continue }
            let firstPiece = pieces[first]
            // Lower bound
            let lowText: String?
            let lowInclusive: Bool
            if firstPiece.isRoot {
                lowText = unique[firstPiece.index].plainText
                lowInclusive = true
            } else if firstPiece.index == 0 {
                lowText = nil
                lowInclusive = false
            } else {
                lowText = unique[firstPiece.index - 1].plainText
                lowInclusive = false
            }
            // Upper bound
            let highText: String?
            let highInclusive: Bool
            if piece.isRoot {
                highText = unique[piece.index].plainText
                highInclusive = true
            } else if piece.index == unique.count {
                highText = nil
                highInclusive = false
            } else {
                highText = unique[piece.index].plainText
                highInclusive = false
            }
            switch (lowText, highText) {
            case (nil, nil):
                answers.append("Every number works")
            case (nil, let h?):
                answers.append("\(v) \(highInclusive ? "≤" : "<") \(h)")
            case (let l?, nil):
                answers.append("\(v) \(lowInclusive ? "≥" : ">") \(l)")
            case (let l?, let h?):
                answers.append(l == h && first == position ? "\(v) = \(l)"
                               : "\(l) \(lowInclusive ? "≤" : "<") \(v) \(highInclusive ? "≤" : "<") \(h)")
            }
            start = nil
        }
        return finish(answers.isEmpty ? "No solution" : answers.joined(separator: " or "))
    }

    /// (x − 1)/(x + 2) ≤ 0: one fraction on one side, then a sign chart. Where the bottom is 0 is never allowed.
    private static func rationalInequality(_ left: MathExpr, _ right: MathExpr, relation: Relation, variable v: String,
                                           problem: MathRow) throws -> MathSolution {
        var steps = StepList()
        let f = try polyFraction(.subtract(left, right), variable: v)
        let top = f.top
        let bottom = f.bottom
        let combined = MathExpr.fraction(top.expression(v), bottom.expression(v))
        steps.add("Move everything to one side and write it as one fraction",
                  combined.row + MathRow.text(" \(relation.rawValue) 0"))
        var topSteps = StepList()
        var bottomSteps = StepList()
        let zeros = top.degree >= 1 ? findRoots(top, variable: v, steps: &topSteps) : []
        let poles = bottom.degree >= 1 ? findRoots(bottom, variable: v, steps: &bottomSteps) : []
        func list(_ values: [Num]) -> String {
            values.sorted { $0.double < $1.double }.map { "\(v) = \($0.plainText)" }.joined(separator: ", ")
        }
        if !zeros.isEmpty { steps.add("The top is 0 at \(list(zeros))", MathExpr.equationRow(top.expression(v), .number(.zero))) }
        if !poles.isEmpty {
            steps.add("The bottom is 0 at \(list(poles)), which is never allowed",
                      MathExpr.equationRow(bottom.expression(v), .number(.zero)))
        }
        var points: [(value: Num, pole: Bool)] = []
        for (value, pole) in poles.map({ ($0, true) }) + zeros.map({ ($0, false) })
        where !points.contains(where: { abs($0.value.double - value.double) < 1e-9 }) {
            points.append((value, pole))
        }
        points.sort { $0.value.double < $1.value.double }
        func sign(_ x: Double) -> Double? {
            let b = bottom.value(at: .approx(x)).double
            guard abs(b) > 1e-12 else { return nil }
            return top.value(at: .approx(x)).double / b
        }
        var pieces: [(ok: Bool, isRoot: Bool, index: Int)] = []
        var summary: [String] = []
        for i in 0...points.count {
            let low = i == 0 ? nil : points[i - 1].value.double
            let high = i == points.count ? nil : points[i].value.double
            let test: Double
            switch (low, high) {
            case (nil, nil): test = 0
            case (nil, let h?): test = h - 1
            case (let l?, nil): test = l + 1
            case (let l?, let h?): test = (l + h) / 2
            }
            let ok = sign(test).map { relation.holds($0) } ?? false
            pieces.append((ok, false, i))
            summary.append("\(v) = \(NumberFormat.approximate(test)) gives \(ok ? "yes" : "no")")
            if i < points.count { pieces.append((!points[i].pole && relation.includesEqual, true, i)) }
        }
        steps.add("Test a number in each section: " + summary.joined(separator: "; "),
                  combined.row + MathRow.text(" \(relation.rawValue) 0"))
        let text = joinedSections(pieces, points.map(\.value), variable: v)
        return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(text), answerText: text,
                            notes: intervalNotes(text, variable: v))
    }

    /// Joins the sections that work into ranges: x < −2 or 1 ≤ x < 3.
    private static func joinedSections(_ pieces: [(ok: Bool, isRoot: Bool, index: Int)], _ points: [Num], variable v: String) -> String {
        var answers: [String] = []
        var start: Int? = nil
        for (position, piece) in pieces.enumerated() {
            if piece.ok && start == nil { start = position }
            let endsHere = piece.ok && (position == pieces.count - 1 || !pieces[position + 1].ok)
            guard endsHere, let first = start else { continue }
            let firstPiece = pieces[first]
            var lowText: String? = nil
            var lowInclusive = false
            if firstPiece.isRoot {
                lowText = points[firstPiece.index].plainText
                lowInclusive = true
            } else if firstPiece.index > 0 {
                lowText = points[firstPiece.index - 1].plainText
            }
            var highText: String? = nil
            var highInclusive = false
            if piece.isRoot {
                highText = points[piece.index].plainText
                highInclusive = true
            } else if piece.index < points.count {
                highText = points[piece.index].plainText
            }
            switch (lowText, highText) {
            case (nil, nil):
                answers.append("Every number works")
            case (nil, let h?):
                answers.append("\(v) \(highInclusive ? "≤" : "<") \(h)")
            case (let l?, nil):
                answers.append("\(v) \(lowInclusive ? "≥" : ">") \(l)")
            case (let l?, let h?):
                answers.append(l == h && first == position ? "\(v) = \(l)"
                               : "\(l) \(lowInclusive ? "≤" : "<") \(v) \(highInclusive ? "≤" : "<") \(h)")
            }
            start = nil
        }
        // Every number except where the bottom is 0: x < 2 or x > 2 reads better as x ≠ 2.
        if answers.count >= 2, pieces.allSatisfy({ $0.ok || $0.isRoot }) {
            let missing = pieces.filter { !$0.ok }.map { points[$0.index].plainText }
            return missing.map { "\(v) ≠ \($0)" }.joined(separator: " and ")
        }
        return answers.isEmpty ? "No solution" : answers.joined(separator: " or ")
    }

    // MARK: Trig equations (degrees)

    fileprivate static func trig(_ text: String) throws -> MathSolution? {
        let callPattern = #"(sin|cos|tan)\s*\(?\s*([a-z])\s*\)?"#
        guard let first = groups(callPattern, text) else { return nil }
        let function = first[0].lowercased()
        let v = first[1].lowercased()
        guard text.contains("=") else { throw CalcError.syntax("Write a trig equation like sin(x) = 0.5") }
        let regex = try NSRegularExpression(pattern: callPattern, options: [.caseInsensitive])
        let calls = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        for call in calls {
            guard let range = Range(call.range, in: text) else { continue }
            let found = String(text[range]).lowercased().trimmingCharacters(in: .whitespaces)
            guard found.hasPrefix(function), found.hasSuffix(v) || found.hasSuffix(")") else {
                throw CalcError.syntax("Use one of sin, cos or tan at a time")
            }
        }
        // Solve for sin(x) as if it were a letter, then undo the sin.
        let placeholder = ["u", "w", "q", "j", "k", "v"].first { !text.lowercased().contains($0) } ?? "u"
        let replaced = replacingMatches(of: callPattern, in: text, with: placeholder)
        if replaced.lowercased().contains(v) {
            throw CalcError.syntax("Put \(function) on its own, like 2\(function)(\(v)) − 1 = 0")
        }
        let call = "\(function)(\(v))"
        let inner = try solve(replaced)

        var steps = StepList()
        for step in inner.steps {
            steps.add(replacingMatches(of: "\\b\(placeholder)\\b", in: step.explanation, with: call),
                      renamed(step.math, from: placeholder, to: call))
        }
        let problem = renamed(inner.problem, from: placeholder, to: call)

        var values: [Double] = []
        for part in inner.answerText.components(separatedBy: " or ") where part.hasPrefix("\(placeholder) = ") {
            let valueText = String(part.dropFirst(placeholder.count + 3))
            values.append(try evaluate(MathParser.parse(valueText)).double)
        }
        guard !values.isEmpty else {
            return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text("No solution"), answerText: "No solution")
        }

        func normalized(_ angle: Double) -> Double {
            var a = angle.truncatingRemainder(dividingBy: 360)
            if a < 0 { a += 360 }
            a = (a * 1e9).rounded() / 1e9
            return a >= 360 ? 0 : a
        }
        func degrees(_ angle: Double) -> String { NumberFormat.display(angle) + "°" }

        var angles: [Double] = []
        for value in values {
            if function != "tan" && abs(value) > 1 + 1e-12 {
                steps.add("\(function) is always between −1 and 1, so \(call) = \(NumberFormat.display(value)) has no answer",
                          MathRow.text("No angle works"))
                continue
            }
            let clamped = max(-1, min(1, value))
            let base: Double
            let other: Double
            let explanation: String
            switch function {
            case "sin":
                base = asin(clamped) * 180 / .pi
                other = 180 - base
                explanation = "sin is also \(NumberFormat.display(value)) at 180° − \(degrees(base)) = \(degrees(normalized(other)))"
            case "cos":
                base = acos(clamped) * 180 / .pi
                other = 360 - base
                explanation = "cos is also \(NumberFormat.display(value)) at 360° − \(degrees(base)) = \(degrees(normalized(other)))"
            default:
                base = atan(value) * 180 / .pi
                other = base + 180
                explanation = "tan repeats every 180°, so \(degrees(normalized(base))) + 180° = \(degrees(normalized(other)))"
            }
            steps.add("Undo \(function): \(function)⁻¹(\(NumberFormat.display(value))) = \(degrees(base))",
                      MathRow.text("\(v) = \(degrees(normalized(base)))"))
            steps.add(explanation, MathRow.text("\(v) = \(degrees(normalized(other)))"))
            for angle in [normalized(base), normalized(other)] where !angles.contains(where: { abs($0 - angle) < 1e-7 }) {
                angles.append(angle)
            }
        }
        angles.sort()
        guard !angles.isEmpty else {
            return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text("No solution"), answerText: "No solution")
        }
        let text = angles.map { "\(v) = \(degrees($0))" }.joined(separator: " or ")
        let period = function == "tan" ? "180°" : "360°"
        return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(text), answerText: text,
                            notes: ["Between 0° and 360°. Add any multiple of \(period) for more answers"],
                            value: angles[0])
    }

    /// Swaps a placeholder letter for text like "sin(x)" in a drawn row.
    private static func renamed(_ row: MathRow, from placeholder: String, to text: String) -> MathRow {
        MathRow(row.items.map { item in
            switch item {
            case .text(let string):
                return string == placeholder ? .text(text) : item
            case .fraction(let top, let bottom):
                return .fraction(renamed(top, from: placeholder, to: text), renamed(bottom, from: placeholder, to: text))
            case .power(let exponent):
                return .power(renamed(exponent, from: placeholder, to: text))
            case .root(let inner):
                return .root(renamed(inner, from: placeholder, to: text))
            default:
                return item
            }
        })
    }
}

// MARK: - Factoring: when to factor, and how

/// A polynomial written as a product: content × xᵏ × (ax + b)… × (what can't be split further).
struct Factorization {
    /// The number in front, sign included, e.g. 2 in 2(x + 1)(x − 3).
    var content: Num
    /// The polynomial after taking the content out: whole numbers, positive leading term.
    var primitive: Poly
    var xPower: Int
    /// Factors ax + b with whole numbers and a > 0, ordered by their roots.
    var linear: [Poly]
    /// What's left, which has no fraction roots. Degree 0 means nothing is left.
    var rest: Poly

    /// How many non-number factors there are, counting repeats: x²(x + 1) has 3.
    var factorCount: Int { xPower + linear.count + (rest.degree > 0 ? 1 : 0) }
    var splitsIntoBrackets: Bool { rest.degree == 0 && xPower == 0 }
}

extension MathSolver {

    /// Splits p into as many factors as whole-number and fraction roots allow.
    /// Returns nil for decimals that aren't exact or numbers too big to handle.
    static func factorization(of p: Poly) -> Factorization? {
        guard p.degree >= 1 else { return nil }
        var scale = 1
        for k in p.c {
            guard let r = k.rational, let next = Rational.lcm(scale, r.denominator) else { return nil }
            scale = next
        }
        var whole: [Int] = []
        for k in p.c {
            guard let r = k.rational, let w = Rational.checkedMultiply(r.numerator, scale / r.denominator) else { return nil }
            whole.append(w)
        }
        var common = 0
        for w in whole where w != 0 { common = Rational.gcd(common, abs(w)) }
        if p.leading.isNegative { common = -common }
        guard common != 0, let contentValue = Rational(common, scale) else { return nil }

        let primitive = Poly(coefficients: whole.map { .integer($0 / common) })
        var rest = primitive
        var xPower = 0
        while rest.degree > 0 && rest.c[0].isZero {
            rest = Poly(coefficients: Array(rest.c.dropFirst()))
            xPower += 1
        }
        var linear: [Poly] = []
        while rest.degree >= 2, let root = rationalRoot(of: rest), let r = root.rational {
            // (x − n/d) becomes (dx − n); dividing it out leaves whole numbers.
            let factor = Poly(.integer(-r.numerator), .integer(r.denominator))
            guard let shrunk = try? dividedByRoot(rest, root).scaled(by: Num.one.divided(by: .integer(r.denominator))) else { return nil }
            rest = shrunk
            linear.append(factor)
        }
        if rest.degree == 1 {
            linear.append(rest)
            rest = Poly(.one)
        }
        guard rest.c.allSatisfy({ $0.rational != nil }) else { return nil }
        // Smallest roots first, positive before negative: (x + 2)(x + 3), (x − 3)(x + 3).
        linear.sort { first, second in
            let a = first.c[0].negated.double / first.c[1].double
            let b = second.c[0].negated.double / second.c[1].double
            return abs(a) == abs(b) ? a > b : abs(a) < abs(b)
        }
        return Factorization(content: .exact(contentValue), primitive: primitive, xPower: xPower, linear: linear, rest: rest)
    }

    /// The factored form written out: 2x(x + 1)², −(x − 3)(2x + 1)…
    static func factoredExpression(_ f: Factorization, variable v: String, includingContent: Bool = true) -> MathExpr {
        var parts: [MathExpr] = []
        if f.xPower == 1 {
            parts.append(.variable(v))
        } else if f.xPower > 1 {
            parts.append(.power(.variable(v), .number(.integer(f.xPower))))
        }
        var grouped: [(factor: Poly, count: Int)] = []
        for factor in f.linear {
            if let index = grouped.firstIndex(where: { $0.factor == factor }) {
                grouped[index].count += 1
            } else {
                grouped.append((factor, 1))
            }
        }
        for (factor, count) in grouped {
            let bracket = MathExpr.group(factor.expression(v))
            parts.append(count == 1 ? bracket : .power(bracket, .number(.integer(count))))
        }
        if f.rest.degree > 0 {
            parts.append(.group(f.rest.expression(v)))
        }
        let content = includingContent ? f.content : .one
        guard var result = parts.first else { return .number(content) }
        if content.integer == -1 {
            result = .negate(result)
        } else if !content.isOne {
            result = .multiply(.number(content), result, implicit: true)
        }
        for part in parts.dropFirst() {
            result = .multiply(result, part, implicit: true)
        }
        return result
    }

    /// Typed already multiplied out, like 3x² + 2x − 1 (as opposed to (x + 1)(x − 1) or 3(x + 2)).
    static func isExpandedForm(_ e: MathExpr) -> Bool {
        switch e {
        case .add(let a, let b), .subtract(let a, let b):
            return isExpandedForm(a) && isExpandedForm(b)
        default:
            return isMonomial(e)
        }
    }

    private static func isMonomial(_ e: MathExpr) -> Bool {
        switch e {
        case .number, .variable, .constant, .scaledFraction:
            return true
        case .multiply(let a, let b, _):
            return isMonomial(a) && isMonomial(b)
        case .power(let base, let exponent):
            switch base {
            case .variable, .number, .constant: return exponent.variables.isEmpty
            default: return false
            }
        case .fraction(let a, let b), .divide(let a, let b):
            return isMonomial(a) && b.variables.isEmpty && isMonomial(b)
        case .negate(let a), .group(let a):
            return isMonomial(a)
        default:
            return false
        }
    }

    /// Worth showing factored: two or more factors, like x(x + 2) or (x + 1)(x + 3),
    /// or a common number out of something with x², like 2(x² + 3).
    static func worthFactoring(_ f: Factorization, degree: Int) -> Bool {
        if f.factorCount >= 2 { return true }
        if let k = f.content.integer, abs(k) > 1, degree >= 2 { return true }
        return false
    }

    /// The x² + bx + c rule, the a·c rule, perfect squares or difference of two squares,
    /// explained for one quadratic with whole numbers. Each step says whether its row is a sum
    /// (so it needs brackets when a common factor sits in front).
    fileprivate static func quadraticFactorSteps(_ q: Poly, factors: [Poly], variable v: String,
                                                 trailing: MathRow) -> [(String, MathRow, Bool)] {
        let a = q.c[2]
        let b = q.c[1]
        let c = q.c[0]
        let product = MathExpr.multiply(.group(factors[0].expression(v)), .group(factors[1].expression(v)), implicit: true)
        if factors[0] == factors[1] {
            let square = MathExpr.power(.group(factors[0].expression(v)), .number(.integer(2)))
            return [("It's a perfect square: (\(factors[0].expression(v).row.plainText))² multiplies out to \(q.expression(v).row.plainText)",
                     square.row + trailing, false)]
        }
        if b.isZero {
            return [("Difference of two squares: a² − b² = (a − b)(a + b)", product.row + trailing, false)]
        }
        if a.isOne {
            let m = factors[0].c[0]
            let n = factors[1].c[0]
            return [("Factor: \(m.plainText) and \(n.plainText) multiply to \(c.plainText) and add to \(b.plainText)",
                     product.row + trailing, false)]
        }
        // a·c rule: split bx into two parts, then group in pairs.
        // (d1·x + n1)(d2·x + n2): the parts are d1·n2 and n1·d2.
        let d1 = factors[0].c[1], n1 = factors[0].c[0]
        let d2 = factors[1].c[1], n2 = factors[1].c[0]
        let p = d1.times(n2)
        let r = n1.times(d2)
        let split = signedSum([(a, 2), (p, 1), (r, 1), (c, 0)], variable: v)
        let second = MathExpr.group(factors[1].expression(v))
        let firstPair = MathExpr.multiply(Poly.term(d1, power: 1, variable: v), second, implicit: true)
        let size = n1.isNegative ? n1.negated : n1
        let secondPair: MathExpr = size.isOne ? second : .multiply(.number(size), second, implicit: true)
        let grouped: MathExpr = n1.isNegative ? .subtract(firstPair, secondPair) : .add(firstPair, secondPair)
        return [
            ("Look for two numbers that multiply to a·c = \(a.times(c).plainText) and add to \(b.plainText): \(p.plainText) and \(r.plainText). Split the middle term",
             split.row + trailing, true),
            ("Group in pairs and take out what each pair shares", grouped.row + trailing, true),
            ("Take out the shared bracket", product.row + trailing, false),
        ]
    }

    /// Terms with signs, highest power first as given: 2x² + 4x − x − 2.
    private static func signedSum(_ terms: [(Num, Int)], variable v: String) -> MathExpr {
        var result: MathExpr?
        for (k, power) in terms where !k.isZero {
            let term = Poly.term(k.isNegative ? k.negated : k, power: power, variable: v)
            if let soFar = result {
                result = k.isNegative ? .subtract(soFar, term) : .add(soFar, term)
            } else {
                result = k.isNegative ? .negate(term) : term
            }
        }
        return result ?? .number(.zero)
    }

    /// Rewrites an expression with x as a product when that's the useful answer: x² + 5x + 6 → (x + 2)(x + 3).
    static func factorExpression(_ expression: MathExpr, _ p: Poly, variable v: String) -> MathSolution? {
        guard isExpandedForm(expression), let f = factorization(of: p), worthFactoring(f, degree: p.degree) else { return nil }
        let answer = factoredExpression(f, variable: v)
        let tidy = p.expression(v)
        guard answer.row != tidy.row else { return nil }

        var steps = StepList()
        if tidy.row != expression.row {
            steps.add("Combine like terms", tidy.row)
        }
        // Take out what every term shares first: a number, x, or both.
        let inside = Poly(coefficients: Array(f.primitive.c.dropFirst(f.xPower)))
        let front = Factorization(content: f.content, primitive: f.primitive, xPower: f.xPower, linear: [], rest: Poly(.one))
        let sharesSomething = !f.content.isOne || f.xPower > 0
        if sharesSomething && inside.degree >= 1 {
            var shared = front
            shared.rest = inside
            let sharedText = factoredExpression(front, variable: v).row.plainText
            steps.add("Take out the common factor \(sharedText)", factoredExpression(shared, variable: v).row)
        }
        // Then split what's inside the bracket.
        let frontRow: MathRow
        if !sharesSomething {
            frontRow = MathRow()
        } else if f.content.integer == -1 && f.xPower == 0 {
            frontRow = MathRow.text("−")
        } else {
            frontRow = factoredExpression(front, variable: v).row
        }
        if inside.degree == 2 && f.linear.count == 2 {
            for (explanation, row, isSum) in quadraticFactorSteps(inside, factors: f.linear, variable: v, trailing: MathRow()) {
                let shown = sharesSomething && isSum ? MathExpr.parenthesized(row) : row
                steps.add(explanation, frontRow + shown)
            }
            // A perfect square or a common factor needs the tidy final form.
            if steps.steps.last?.math != answer.row { steps.add("Put it together", answer.row) }
        } else if let (explanation, row) = cubesStep(inside, variable: v) {
            steps.add(explanation, frontRow + (sharesSomething ? MathExpr.parenthesized(row) : row))
            steps.add("Use the pattern", answer.row)
        } else if !f.linear.isEmpty {
            steps.add("Try values of \(v) that make it 0. Each one, r, gives a factor (\(v) − r)", answer.row)
        }
        return MathSolution(problem: expression.row, steps: steps.steps, answer: answer.row, answerText: answer.row.plainText,
                            notes: ["Multiplied out: \(tidy.row.plainText)"])
    }

    /// Solves ax² + bx + c = 0 by factoring when it splits into brackets with whole numbers.
    /// Returns nil when it doesn't, so the quadratic formula is used instead.
    fileprivate static func factoredQuadratic(_ p: Poly, variable v: String, problem: MathRow, steps: StepList) -> MathSolution? {
        guard let f = factorization(of: p), f.splitsIntoBrackets, f.linear.count == 2 else { return nil }
        var steps = steps
        let zero = MathExpr.number(.zero)
        let equalsZero = MathRow.text(" = 0")
        if !f.content.isOne {
            steps.add(scaleExplanation(f.content), MathExpr.equationRow(f.primitive.expression(v), zero))
        }
        for (explanation, row, _) in quadraticFactorSteps(f.primitive, factors: f.linear, variable: v, trailing: equalsZero) {
            steps.add(explanation, row)
        }
        let roots = f.linear.compactMap { try? $0.c[0].negated.divided(by: $0.c[1]) }
        if f.linear[0] == f.linear[1] {
            steps.add("Set the bracket to 0", MathExpr.equationRow(f.linear[0].expression(v), zero))
        } else {
            steps.add("Set each bracket to 0",
                      MathExpr.equationRow(f.linear[0].expression(v), zero) + MathRow.text(" or ")
                        + MathExpr.equationRow(f.linear[1].expression(v), zero))
        }
        return rootsSolution(problem: problem, steps: steps, variable: v, roots: roots)
    }

    /// Sum or difference of two cubes, like 125x³ + 8 = (5x)³ + 2³.
    private static func cubesStep(_ q: Poly, variable v: String) -> (String, MathRow)? {
        guard q.degree == 3, q.c[1].isZero, q.c[2].isZero,
              let a3 = q.c[3].integer, let b3 = q.c[0].integer, b3 != 0,
              let a = cubeRoot(a3), let b = cubeRoot(abs(b3)) else { return nil }
        let three = MathExpr.number(.integer(3))
        let aTerm = Poly.term(.integer(a), power: 1, variable: v)
        let aCubed: MathExpr = a == 1 ? .power(.variable(v), three) : .power(.group(aTerm), three)
        let bCubed = MathExpr.power(.number(.integer(b)), three)
        let names = "a = \(aTerm.row.plainText) and b = \(b)"
        if b3 > 0 {
            return ("Sum of two cubes: a³ + b³ = (a + b)(a² − ab + b²), with \(names)", MathExpr.add(aCubed, bCubed).row)
        }
        return ("Difference of two cubes: a³ − b³ = (a − b)(a² + ab + b²), with \(names)", MathExpr.subtract(aCubed, bCubed).row)
    }

    private static func cubeRoot(_ n: Int) -> Int? {
        guard n > 0 else { return nil }
        let guess = Int(cbrt(Double(n)).rounded())
        for r in [guess - 1, guess, guess + 1] where r > 0 {
            if let square = Rational.checkedMultiply(r, r), Rational.checkedMultiply(square, r) == n { return r }
        }
        return nil
    }

    /// "Divide both sides by 2" or "Multiply both sides by 6" to take out a common number or clear fractions.
    private static func scaleExplanation(_ content: Num) -> String {
        if let k = content.integer { return "Divide both sides by \(k)" }
        if let flip = content.rational?.reciprocal { return "Multiply both sides by \(Num.exact(flip).plainText)" }
        return "Divide both sides by \(content.plainText)"
    }
}

// MARK: - Simplest radical form and the square-root method

/// Two answers (whole ± coefficient·√radicand) / denominator, already simplified: −3 ± √6, (1 ± √3)/2, ±√2.
struct Radical: Equatable {
    var whole: Int
    var coefficient: Int
    var radicand: Int
    var denominator: Int
    /// The working that led here, for the steps: b² − 4ac, the number pulled out of the root, the common divisor.
    var discriminant: Int
    var outside: Int
    var divisor: Int

    var low: Double { (Double(whole) - Double(coefficient) * Double(radicand).squareRoot()) / Double(denominator) }
    var high: Double { (Double(whole) + Double(coefficient) * Double(radicand).squareRoot()) / Double(denominator) }
}

extension MathSolver {

    /// √n = outside·√inside with inside as small as possible: √24 = 2√6.
    static func simplifiedRoot(_ n: Int) -> (outside: Int, inside: Int)? {
        // The watch uses 32-bit whole numbers, so keep the limit within what Int holds there.
        let limit = Int.bitWidth == 64 ? Int(truncatingIfNeeded: Int64(1_000_000_000_000)) : Int.max
        guard n > 0, n <= limit else { return nil }
        var outside = 1
        var inside = n
        var f = 2
        while f <= inside / f {
            while inside % (f * f) == 0 {
                inside /= f * f
                outside *= f
            }
            f += 1
        }
        return (outside, inside)
    }

    /// The roots of ax² + bx + c = 0 (whole numbers, a > 0) when they're irrational, in simplest radical form.
    static func radicalRoots(a: Int, b: Int, c: Int) -> Radical? {
        guard a > 0,
              let bSquared = Rational.checkedMultiply(b, b),
              let ac = Rational.checkedMultiply(a, c),
              let fourAC = Rational.checkedMultiply(4, ac), fourAC != .min,
              let d = Rational.checkedAdd(bSquared, -fourAC), d > 0,
              let root = simplifiedRoot(d), root.inside > 1,
              let twoA = Rational.checkedMultiply(2, a) else { return nil }
        let g = Rational.gcd(Rational.gcd(abs(b), root.outside), twoA)
        return Radical(whole: -b / g, coefficient: root.outside / g, radicand: root.inside, denominator: twoA / g,
                       discriminant: d, outside: root.outside, divisor: g)
    }

    /// Draws (whole ± k√n) / d with the root sign and a stacked fraction.
    static func radicalRow(_ r: Radical) -> MathRow {
        let surd = (r.coefficient == 1 ? MathRow() : MathRow.text("\(r.coefficient)"))
            + MathRow([.root(MathRow.text("\(r.radicand)"))])
        if r.whole == 0 {
            return MathRow.text("±") + (r.denominator == 1 ? surd : MathRow([.fraction(surd, MathRow.text("\(r.denominator)"))]))
        }
        let top = MathExpr.number(.integer(r.whole)).row + MathRow.text(" ± ") + surd
        return r.denominator == 1 ? top : MathRow([.fraction(top, MathRow.text("\(r.denominator)"))])
    }

    fileprivate static func radicalSolution(problem: MathRow, steps: StepList, variable v: String, radical r: Radical) -> MathSolution {
        let answer = MathRow.text("\(v) = ") + radicalRow(r)
        let notes = ["\(v) ≈ \(NumberFormat.approximate(r.low)) or \(v) ≈ \(NumberFormat.approximate(r.high))"]
        return MathSolution(problem: problem, steps: steps.steps, answer: answer, answerText: answer.plainText,
                            notes: notes, value: r.low)
    }

    /// The quadratic formula, worked through to simplest radical form.
    fileprivate static func formulaWithRadicals(_ f: Factorization, a: Int, b: Int, c: Int, radical r: Radical,
                                                variable v: String, problem: MathRow, steps: StepList) -> MathSolution {
        var steps = steps
        let lhs = MathRow.text("\(v) = ")
        func number(_ n: Int) -> MathExpr { .number(.integer(n)) }
        func over(_ top: MathRow, _ bottom: Int) -> MathRow {
            bottom == 1 ? top : MathRow([.fraction(top, MathRow.text("\(bottom)"))])
        }
        if !f.content.isOne {
            steps.add(scaleExplanation(f.content), MathExpr.equationRow(f.primitive.expression(v), .number(.zero)))
        }
        let minusB = number(-b).row + MathRow.text(" ± ")
        let working = MathExpr.subtract(.power(number(b), number(2)),
                                        .multiply(.multiply(number(4), number(a), implicit: false), number(c), implicit: false))
        steps.add("Use the quadratic formula with a = \(Num.integer(a).plainText), b = \(Num.integer(b).plainText), c = \(Num.integer(c).plainText)",
                  lhs + over(minusB + MathRow([.root(working.row)]), 2 * a))
        steps.add("Work out b² − 4ac = \(r.discriminant)",
                  lhs + over(minusB + MathRow([.root(MathRow.text("\(r.discriminant)"))]), 2 * a))
        if r.outside > 1 {
            steps.add("Simplify the square root: √\(r.discriminant) = \(r.outside)√\(r.radicand)",
                      lhs + over(minusB + MathRow.text("\(r.outside)") + MathRow([.root(MathRow.text("\(r.radicand)"))]), 2 * a))
        }
        if r.divisor > 1 {
            steps.add("Divide every part by \(r.divisor)", lhs + radicalRow(r))
        }
        return radicalSolution(problem: problem, steps: steps, variable: v, radical: r)
    }

    /// k(ax + b)² = c: solve by taking square roots instead of multiplying out.
    fileprivate static func squareRootMethod(_ left: MathExpr, _ right: MathExpr, variable v: String,
                                             problem: MathRow) throws -> MathSolution? {
        var found = right.variables.isEmpty ? squaredBracket(left, variable: v) : nil
        var other = right
        if found == nil, left.variables.isEmpty {
            found = squaredBracket(right, variable: v)
            other = left
        }
        guard let match = found, let otherValue = try? evaluate(other), otherValue.rational != nil else { return nil }
        let k = match.0
        let inner = match.1
        let linear = try polynomial(inner, variable: v)
        let alpha = linear.c[1]
        let beta = linear.c[0]
        var steps = StepList()
        let square = MathExpr.power(.group(inner), .number(.integer(2)))
        let s = try otherValue.divided(by: k)
        if !k.isOne {
            steps.add(k.integer == -1 ? "Multiply both sides by −1" : "Divide both sides by \(k.plainText)",
                      MathExpr.equationRow(square, .number(s)))
        }
        if s.isNegative {
            steps.add("A square can't be negative", MathRow.text("No real number works"))
            var none = noSolution("No real solution", problem: problem, steps: steps)
            // (αx + β)² = s is α²x² + 2αβx + β² − s = 0.
            if let note = complexNote(a: alpha.times(alpha), b: Num.integer(2).times(alpha).times(beta),
                                      c: beta.times(beta).minus(s), variable: v) {
                none.notes = [note]
            }
            return none
        }
        if s.isZero {
            steps.add("Only 0 squares to 0", MathExpr.equationRow(inner, .number(.zero)))
            let root = try beta.negated.divided(by: alpha)
            return rootsSolution(problem: problem, steps: steps, variable: v, roots: [root])
        }
        let t = try s.squareRoot()
        if case .exact = t {
            steps.add("Take the square root of both sides", inner.row + MathRow.text(" = ±") + MathExpr.number(t).row)
            steps.add("Split into two equations",
                      MathExpr.equationRow(inner, .number(t)) + MathRow.text(" or ") + MathExpr.equationRow(inner, .number(t.negated)))
            let roots = [try t.minus(beta).divided(by: alpha), try t.negated.minus(beta).divided(by: alpha)]
            return rootsSolution(problem: problem, steps: steps, variable: v, roots: roots)
        }
        steps.add("Take the square root of both sides",
                  inner.row + MathRow.text(" = ±") + MathRow([.root(MathExpr.number(s).row)]))
        let expanded = try linear.times(linear).minus(Poly(s))
        guard let f = factorization(of: expanded), let bigA = f.primitive.c[2].integer, let bigB = f.primitive.c[1].integer,
              let bigC = f.primitive.c[0].integer, let radical = radicalRoots(a: bigA, b: bigB, c: bigC) else { return nil }
        let explanation: String
        if alpha.isOne && !beta.isZero {
            explanation = beta.isNegative ? "Add \(beta.negated.plainText) to both sides" : "Subtract \(beta.plainText) from both sides"
        } else {
            explanation = "Get \(v) by itself and simplify"
        }
        steps.add(explanation, MathRow.text("\(v) = ") + radicalRow(radical))
        return radicalSolution(problem: problem, steps: steps, variable: v, radical: radical)
    }

    /// Recognises k(ax + b)², (ax + b)² and the like. Returns k and the inside of the bracket.
    private static func squaredBracket(_ e: MathExpr, variable v: String) -> (Num, MathExpr)? {
        switch e {
        case .power(let base, let exponent):
            guard case .group(let inner) = base, exponent.variables.isEmpty,
                  (try? evaluate(exponent))?.integer == 2,
                  let p = try? polynomial(inner, variable: v), p.degree == 1 else { return nil }
            return (.one, inner)
        case .multiply(let a, let b, _):
            guard a.variables.isEmpty, let k = try? evaluate(a), !k.isZero, k.rational != nil,
                  let rest = squaredBracket(b, variable: v) else { return nil }
            return (k.times(rest.0), rest.1)
        case .group(let x):
            return squaredBracket(x, variable: v)
        default:
            return nil
        }
    }
}

// MARK: - Functions: |x|, log, ln, sin, cos, tan

extension MathSolver {

    /// 10 for log, 2 for log_2. Nil for ln (base e) and for other names.
    static func logBase(_ name: String) -> Int? {
        if name == "log" { return 10 }
        if name.hasPrefix("log_") { return Int(name.dropFirst(4)) }
        return nil
    }

    static func isLog(_ name: String) -> Bool {
        name == "ln" || name == "log" || name.hasPrefix("log_")
    }

    /// The base as a number: 10 for log, 2 for log_2, e for ln.
    static func logBaseValue(_ name: String) -> Num {
        if let base = logBase(name) { return .integer(base) }
        return .approx(exp(1.0))
    }

    /// The smallest whole number c with c^p = n, p as big as possible: 8 → (2, 3), 9 → (3, 2), 6 → (6, 1).
    static func perfectPowerBase(_ n: Int) -> (base: Int, power: Int) {
        guard n > 1 else { return (n, 1) }
        for p in stride(from: 30, through: 2, by: -1) {
            let c = Int(pow(Double(n), 1.0 / Double(p)).rounded())
            guard c > 1 else { continue }
            if let check = Rational(c).power(p), check == Rational(n) { return (c, p) }
        }
        return (n, 1)
    }

    /// The exact power: log₂(8) = 3, log(0.01) = −2, log₄(8) = 3/2. Nil when it isn't a simple fraction.
    static func exactLog(_ value: Num, base: Num) -> Num? {
        guard let v = value.rational, let b = base.integer, b > 1, v.numerator > 0 else { return nil }
        let root = perfectPowerBase(b)
        for q in -31...31 {
            if let power = Rational(root.base).power(q), power == v {
                return Rational(q, root.power).map(Num.exact)
            }
        }
        return nil
    }

    /// sin, cos and tan (in degrees), log, ln and |x| of a number.
    static func functionValue(_ name: String, _ x: Num) throws -> Num {
        if let n = MathExpr.rootIndex(name) { return try nthRootValue(x, n) }
        switch name {
        case "abs":
            return x.isNegative ? x.negated : x
        case "sin", "cos", "tan":
            let radians = x.double * .pi / 180
            if name == "sin" { return tidyDecimal(sin(radians)) }
            if name == "cos" { return tidyDecimal(cos(radians)) }
            guard abs(cos(radians)) > 1e-12 else { throw CalcError.domain("tan isn't defined at \(x.plainText)°") }
            return tidyDecimal(tan(radians))
        default:
            guard isLog(name) else { throw CalcError.syntax("I don't know \(name)") }
            guard !x.isNegative, !x.isZero else {
                throw CalcError.domain("\(name == "ln" ? "ln" : "log") of 0 or a negative number isn't defined")
            }
            if name == "ln" { return x.isOne ? .zero : tidyDecimal(log(x.double)) }
            let base = logBaseValue(name)
            guard base.double > 0, !base.isOne else { throw CalcError.domain("A log base must be positive and not 1") }
            if let exact = exactLog(x, base: base) { return exact }
            return tidyDecimal(log(x.double) / log(base.double))
        }
    }

    /// 0.49999999999999994 → 1/2 and 1e-17 → 0, for sin, cos and tan of nice angles.
    private static func tidyDecimal(_ d: Double) -> Num {
        guard abs(d) < 1e6 else { return .approx(d) }
        for denominator in [1, 2, 4] {
            let scaled = d * Double(denominator)
            let whole = scaled.rounded()
            if abs(scaled - whole) < 1e-9, let r = Rational(Int(whole), denominator) { return .exact(r) }
        }
        return .approx(d)
    }

    /// One step of working out: log(100) = 2, because 10² = 100.
    fileprivate static func applyFunction(_ name: String, _ a: MathExpr) throws -> (MathExpr, String) {
        if name == "ln", case .constant("e") = a { return (.number(.one), "ln(e) = 1, because e¹ = e") }
        guard let x = value(of: a) else { throw CalcError.syntax("Can't work that out") }
        let result = try functionValue(name, x)
        let written = MathExpr.function(name, .number(x)).row.plainText
        let sign = result.rational != nil ? "=" : "≈"
        if let n = MathExpr.rootIndex(name) {
            guard result.rational != nil else { return (.number(result), "\(written) ≈ \(result.plainText)") }
            let check = n <= 5 ? Array(repeating: shown(result), count: n).joined(separator: " × ")
                : shown(result) + (superscriptText("\(n)") ?? "^\(n)")
            return (.number(result), "\(written) = \(result.plainText), because \(check) = \(x.plainText)")
        }
        switch name {
        case "abs":
            return (.number(result), "\(written) = \(result.plainText): the distance from 0")
        case "sin", "cos", "tan":
            return (.number(result), "\(name)(\(x.plainText)°) \(sign) \(result.plainText)")
        default:
            if let k = result.rational, let base = logBase(name) {
                let power = Num.exact(k).plainText
                return (.number(result), "\(written) = \(result.plainText), because \(base)\(superscriptText(power) ?? "^" + power) = \(x.plainText)")
            }
            return (.number(result), "\(written) \(sign) \(result.plainText)")
        }
    }
}

// MARK: - Equations with |x|, logs, x in a power, roots, and x in a bottom

extension MathSolver {

    /// Parts that hold the unknown inside a function, an exponent or a root.
    private static func specialParts(_ e: MathExpr, variable v: String) -> [MathExpr] {
        switch e {
        case .function(_, let inside) where inside.variables.contains(v):
            return [e]
        case .power(_, let exponent) where exponent.variables.contains(v):
            return [e]
        case .root(let inside) where inside.variables.contains(v):
            return [e]
        default:
            return e.children.flatMap { specialParts($0, variable: v) }
        }
    }

    /// True when the unknown is in a bottom: 1/x, 3/(x − 2), 6 ÷ x.
    static func hasLetterBelow(_ e: MathExpr, variable v: String) -> Bool {
        switch e {
        case .fraction(_, let bottom), .divide(_, let bottom):
            if bottom.variables.contains(v) { return true }
        case .power(let base, let exponent):
            if base.variables.contains(v), exponent.variables.isEmpty, let k = try? evaluate(exponent), k.isNegative {
                return true
            }
        default:
            break
        }
        return e.children.contains { hasLetterBelow($0, variable: v) }
    }

    /// A letter that isn't in the problem, to stand in for a part of it.
    private static func standIn(avoiding names: Set<String>) -> String {
        ["u", "w", "q", "j", "k", "s", "v", "r"].first { !names.contains($0) } ?? "u"
    }

    /// The expression with every copy of `part` swapped for `replacement`.
    static func replacing(_ e: MathExpr, part: MathExpr, with replacement: MathExpr) -> MathExpr {
        if e == part { return replacement }
        return e.withChildren(e.children.map { replacing($0, part: part, with: replacement) })
    }

    static func stripped(_ e: MathExpr) -> MathExpr {
        if case .group(let inner) = e { return stripped(inner) }
        return e
    }

    static func groupIfNeeded(_ e: MathExpr) -> MathExpr {
        e.precedence < 6 ? .group(e) : e
    }

    private static func logCount(_ e: MathExpr) -> Int {
        var count = 0
        if case .function(let name, _) = e, isLog(name) { count = 1 }
        return count + e.children.reduce(0) { $0 + logCount($1) }
    }

    private static func containsFunction(_ e: MathExpr) -> Bool {
        if case .function = e { return true }
        return e.children.contains { containsFunction($0) }
    }

    /// Draws `replacement` where the stand-in letter was: u = 3 → |x − 1| = 3.
    private static func swapped(_ row: MathRow, _ letter: String, with replacement: MathRow, bracketed: Bool) -> MathRow {
        var items: [MathItem] = []
        for (index, item) in row.items.enumerated() {
            switch item {
            case .text(let text) where text == letter:
                // Raised to a power, a part like 2ˣ needs brackets: (2ˣ)².
                let raised: Bool
                if index + 1 < row.items.count, case .power = row.items[index + 1] { raised = true } else { raised = false }
                // 5u with u = 2ˣ is 5 × 2ˣ, not 52ˣ.
                if case .text(let before)? = items.last, before.last?.isNumber == true,
                   case .text(let first)? = replacement.items.first, first.first?.isNumber == true {
                    items.append(.text(" × "))
                }
                if raised && bracketed {
                    items.append(.text("("))
                    items.append(contentsOf: replacement.items)
                    items.append(.text(")"))
                } else {
                    items.append(contentsOf: replacement.items)
                }
            case .fraction(let top, let bottom):
                items.append(.fraction(swapped(top, letter, with: replacement, bracketed: bracketed),
                                       swapped(bottom, letter, with: replacement, bracketed: bracketed)))
            case .power(let inner):
                items.append(.power(swapped(inner, letter, with: replacement, bracketed: bracketed)))
            case .lowered(let inner):
                items.append(.lowered(swapped(inner, letter, with: replacement, bracketed: bracketed)))
            case .root(let inner):
                items.append(.root(swapped(inner, letter, with: replacement, bracketed: bracketed)))
            default:
                items.append(item)
            }
        }
        return MathRow(items)
    }

    /// The values in an answer like "x = 2 or x = −3" or "x = (1 ± √3)/2". Empty for "No solution"; nil otherwise.
    static func rootValues(_ solution: MathSolution, variable v: String) -> [Num]? {
        let text = solution.answerText
        if text.hasPrefix("No") { return [] }
        var values: [Num] = []
        for part in text.components(separatedBy: " or ") {
            let piece = part.trimmingCharacters(in: .whitespaces)
            guard piece.hasPrefix("\(v) = ") else { return nil }
            let valueText = String(piece.dropFirst(v.count + 3))
            let options = valueText.contains("±")
                ? [valueText.replacingOccurrences(of: "±", with: "−"), valueText.replacingOccurrences(of: "±", with: "+")]
                : [valueText]
            for option in options {
                guard let expression = try? MathParser.parse(option), let value = try? evaluate(expression) else { return nil }
                // A rounded decimal like 2.321928095 stays a decimal, not a big fraction.
                values.append(option.contains(".") ? .approx(value.double) : value)
            }
        }
        return values
    }

    /// The terms of a sum with their signs and number multipliers: 2log(x) − 3 → (2, log(x)), (−3, 1).
    static func additiveTerms(_ e: MathExpr, sign: Num) -> [(Num, MathExpr)] {
        switch e {
        case .add(let a, let b):
            return additiveTerms(a, sign: sign) + additiveTerms(b, sign: sign)
        case .subtract(let a, let b):
            return additiveTerms(a, sign: sign) + additiveTerms(b, sign: sign.negated)
        case .negate(let a):
            return additiveTerms(a, sign: sign.negated)
        case .group(let a):
            return additiveTerms(a, sign: sign)
        case .multiply(let a, let b, _):
            if a.variables.isEmpty, !containsFunction(a), let k = try? evaluate(a) {
                return additiveTerms(b, sign: sign.times(k))
            }
            if b.variables.isEmpty, !containsFunction(b), let k = try? evaluate(b) {
                return additiveTerms(a, sign: sign.times(k))
            }
            return [(sign, e)]
        default:
            return [(sign, e)]
        }
    }

    /// Sends the problem to the right method when x is inside |…|, a log, a power, a root or a bottom.
    fileprivate static func specialEquation(_ left: MathExpr, _ right: MathExpr, variable v: String,
                                            problem: MathRow) throws -> MathSolution? {
        let parts = specialParts(left, variable: v) + specialParts(right, variable: v)
        guard let first = parts.first else {
            if hasLetterBelow(left, variable: v) || hasLetterBelow(right, variable: v) {
                return try rationalEquation(left, right, variable: v, problem: problem)
            }
            return nil
        }
        // Several logs, like log(x) + log(x − 3) = 1 or log(x) − log(2) = 1: combine them into one first.
        let onlyLogs = parts.allSatisfy { part in
            if case .function(let name, _) = part { return isLog(name) }
            return false
        }
        if onlyLogs, logCount(left) + logCount(right) > 1,
           let solved = try logEquation(left, right, variable: v, problem: problem) {
            return solved
        }
        // The same part each time, like 2|x − 1| + 3 = 11 or (ln x)² − 3ln x + 2 = 0: solve for it, then undo it.
        if parts.allSatisfy({ $0 == first }) {
            let u = standIn(avoiding: left.variables.union(right.variables))
            let newLeft = replacing(left, part: first, with: .variable(u))
            let newRight = replacing(right, part: first, with: .variable(u))
            if !newLeft.variables.contains(v) && !newRight.variables.contains(v) {
                return try isolateAndUndo(first, letter: u, newLeft, newRight, variable: v, problem: problem,
                                          original: (left, right))
            }
        }
        let kinds = Set(parts.map { part -> String in
            switch part {
            case .function(let name, _): return isLog(name) ? "log" : name
            case .power: return "power"
            default: return "root"
            }
        })
        if kinds == ["log"], let solved = try logEquation(left, right, variable: v, problem: problem) { return solved }
        if kinds == ["power"], let solved = try exponentialSubstitution(left, right, parts: parts, variable: v, problem: problem) {
            return solved
        }
        if kinds == ["power"], let solved = try exponentialEquation(left, right, variable: v, problem: problem) { return solved }
        if kinds == ["root"], let solved = try radicalEquation(left, right, variable: v, problem: problem) { return solved }
        if kinds == ["abs"], let solved = try absoluteBothSides(left, right, variable: v, problem: problem) { return solved }
        if kinds == ["abs"], let solved = try absoluteCases(left, right, parts: parts, variable: v, problem: problem) { return solved }
        if kinds.contains("sin") || kinds.contains("cos") || kinds.contains("tan") {
            throw CalcError.syntax("Use sin, cos or tan of just a letter, like sin(x) = 0.5")
        }
        return try numericSolve(left, right, variable: v, problem: problem)
    }

    /// 2|x − 1| + 3 = 11, 5·2ˣ = 40, (ln x)² = 4: get the part by itself (solving as if it were one letter), then undo it.
    private static func isolateAndUndo(_ part: MathExpr, letter u: String, _ left: MathExpr, _ right: MathExpr,
                                       variable v: String, problem: MathRow,
                                       original: (MathExpr, MathExpr)) throws -> MathSolution {
        var steps = StepList()
        let partRow = part.row
        let inner = try solveEquation(left, right)
        for step in inner.steps where !step.explanation.hasPrefix("Check") {
            let math = swapped(step.math, u, with: partRow, bracketed: part.precedence < 6)
            // Swapping back can make a step look the same as the one before it: skip those.
            if math.plainText == (steps.steps.last?.math ?? problem).plainText { continue }
            steps.add(replacingMatches(of: "\\b\(u)\\b", in: step.explanation, with: partRow.plainText), math)
        }
        guard let values = rootValues(inner, variable: u) else {
            if inner.answerText == "Every number works" {
                return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text("Every number works"),
                                    answerText: "Every number works")
            }
            throw CalcError.syntax("That's too tricky for me")
        }
        var equations: [(MathExpr, MathExpr)] = []
        for k in values {
            equations += try undo(part, equals: k, variable: v, steps: &steps)
        }
        var candidates: [Num] = []
        var exact: [(Double, MathExpr)] = []
        var lastSub: MathSolution? = nil
        for (index, equation) in equations.enumerated() {
            if equations.count > 1 {
                steps.add(index == 0 ? "First equation" : index == 1 ? "Second equation" : "Next equation",
                          MathExpr.equationRow(equation.0, equation.1))
            }
            // 2x = ln(7) → x = ln(7)/2, keeping the exact form.
            if let solved = linearExact(equation.0, equation.1, variable: v) {
                let row = MathExpr.equationRow(.variable(v), solved.expr)
                if row != MathExpr.equationRow(equation.0, equation.1) { steps.add("Solve for \(v)", row) }
                steps.add("Work it out", MathRow.text("\(v) ≈ ") + MathExpr.number(.approx(solved.value.double)).row)
                candidates.append(solved.value)
                exact.append((solved.value.double, solved.expr))
                lastSub = nil
                continue
            }
            var right = equation.1
            if right.variables.isEmpty, let value = try? evaluate(right), value.rational == nil { right = .number(value) }
            let sub = try solveEquation(equation.0, right)
            lastSub = sub
            for step in sub.steps where !step.explanation.hasPrefix("Check") {
                steps.add(step.explanation, step.math)
            }
            candidates += rootValues(sub, variable: v) ?? []
            exact += exactForms(sub, variable: v)
        }
        return finishSpecial(original: original, variable: v, problem: problem, steps: steps, candidates: candidates,
                             whole: equations.count == 1 ? lastSub : nil, exact: exact)
    }

    /// ax + b = (a number like ln 7 or e³) → x = (ln 7 − b)/a, written exactly.
    private static func linearExact(_ left: MathExpr, _ right: MathExpr, variable v: String) -> (expr: MathExpr, value: Num)? {
        guard right.variables.isEmpty, let k = try? evaluate(right), k.rational == nil,
              let p = try? polynomial(left, variable: v), p.degree == 1,
              let a = p.c[1].rational, let b = p.c[0].rational else { return nil }
        var e = right
        if b.numerator != 0 {
            e = b.isNegative ? .add(right, .number(.exact(b.negated))) : .subtract(right, .number(.exact(b)))
        }
        if a != Rational(1) {
            if a == Rational(-1) {
                e = .negate(groupIfNeeded(e))
            } else if let flip = a.reciprocal, flip.isInteger {
                e = .multiply(.number(.exact(flip)), groupIfNeeded(e), implicit: true)
            } else {
                e = .fraction(e, .number(.exact(a)))
            }
        }
        guard let value = try? evaluate(e) else { return nil }
        return (e, value)
    }

    /// The exact values in an answer like "x = ±√7" or "x = (3 ± √17)/2", for keeping them exact later.
    private static func exactForms(_ solution: MathSolution, variable v: String) -> [(Double, MathExpr)] {
        var found: [(Double, MathExpr)] = []
        for part in solution.answerText.components(separatedBy: " or ") {
            let piece = part.trimmingCharacters(in: .whitespaces)
            guard piece.hasPrefix("\(v) = ") else { continue }
            let valueText = String(piece.dropFirst(v.count + 3))
            guard !valueText.contains("."), !valueText.contains("≈") else { continue }
            let options = valueText.contains("±")
                ? [valueText.replacingOccurrences(of: "±", with: "−"), valueText.replacingOccurrences(of: "±", with: "+")]
                : [valueText]
            for option in options {
                var text = option.trimmingCharacters(in: .whitespaces)
                if text.hasPrefix("+") { text.removeFirst() }
                guard let e = try? MathParser.parse(text), let value = try? evaluate(e) else { continue }
                found.append((value.double, e))
            }
        }
        return found
    }

    /// Undoes |…|, log, ln, b^… or √ so the inside equals a number. Adds the step that does it.
    private static func undo(_ part: MathExpr, equals k: Num, variable v: String,
                             steps: inout StepList) throws -> [(MathExpr, MathExpr)] {
        let partRow = part.row
        switch part {
        case .function("abs", let inside):
            if k.isNegative {
                steps.add("An absolute value is never negative, so this has no answer",
                          partRow + MathRow.text(" = ") + MathExpr.number(k).row)
                return []
            }
            if k.isZero {
                steps.add("Only 0 is 0 away from 0", MathExpr.equationRow(inside, .number(.zero)))
                return [(inside, .number(.zero))]
            }
            steps.add("Split into two equations: the inside is \(k.plainText) or −\(k.plainText)",
                      MathExpr.equationRow(inside, .number(k)) + MathRow.text(" or ")
                        + MathExpr.equationRow(inside, .number(k.negated)))
            return [(inside, .number(k)), (inside, .number(k.negated))]
        case .function(let name, let inside) where isLog(name):
            let base = logBaseValue(name)
            let baseExpr: MathExpr = name == "ln" ? .constant("e") : .number(base)
            let value = try name == "ln" && k.isZero ? Num.one : base.raised(to: k)
            let explanation = name == "ln"
                ? "Rewrite as a power of e: ln(a) = c means a = eᶜ"
                : "Rewrite as a power of \(base.plainText): log(a) = c means a = \(base.plainText)ᶜ"
            steps.add(explanation, MathExpr.equationRow(inside, .power(baseExpr, .number(k))))
            // e³ stays e³ rather than 20.08553692.
            guard value.rational != nil else { return [(inside, .power(baseExpr, .number(k)))] }
            if MathExpr.number(value).row != MathExpr.power(baseExpr, .number(k)).row {
                steps.add("Work out the power", MathExpr.equationRow(inside, .number(value)))
            }
            return [(inside, .number(value))]
        case .power(let baseExpr, let raisedTo):
            let exponent = stripped(raisedTo)
            guard baseExpr.variables.isEmpty else { throw CalcError.syntax("x in both the base and the power is too tricky for me") }
            let b = try evaluate(baseExpr)
            guard b.double > 0, !b.isOne else { throw CalcError.syntax("The base of the power must be positive and not 1") }
            if k.double <= 0 {
                steps.add("\(b.plainText) to any power is positive, so it can't be \(k.plainText)", MathRow.text("No real number works"))
                return []
            }
            // Both sides as powers of the same number: 9ˣ = 27 → 3²ˣ = 3³.
            if let whole = b.integer {
                let root = perfectPowerBase(whole)
                if root.power > 1, let q = exactLog(k, base: .integer(root.base)) {
                    let c = MathExpr.number(.integer(root.base))
                    let scaled = MathExpr.multiply(.number(.integer(root.power)), groupIfNeeded(exponent), implicit: true)
                    steps.add("Write both sides as powers of \(root.base)",
                              MathExpr.equationRow(.power(c, scaled), .power(c, .number(q))))
                    steps.add("The bases are the same, so the powers are equal", MathExpr.equationRow(scaled, .number(q)))
                    return [(scaled, .number(q))]
                }
            }
            if let n = exactLog(k, base: b) {
                steps.add("Write \(k.plainText) as a power of \(b.plainText)", MathExpr.equationRow(part, .power(baseExpr, .number(n))))
                steps.add("The bases are the same, so the powers are equal", MathExpr.equationRow(exponent, .number(n)))
                return [(exponent, .number(n))]
            }
            let logged: MathExpr
            let explanation: String
            if baseExpr == .constant("e") {
                logged = .function("ln", .number(k))
                explanation = "Take ln of both sides: ln(eᵃ) = a"
            } else if let whole = b.integer {
                logged = .function(whole == 10 ? "log" : "log_\(whole)", .number(k))
                explanation = "Take log base \(whole) of both sides"
            } else {
                logged = .fraction(.function("ln", .number(k)), .function("ln", baseExpr))
                explanation = "Take ln of both sides and divide by ln(\(b.plainText))"
            }
            steps.add(explanation, MathExpr.equationRow(exponent, logged))
            return [(exponent, logged)]
        case .function(let name, let inside) where MathExpr.rootIndex(name) != nil:
            let n = MathExpr.rootIndex(name) ?? 3
            if n % 2 == 0 && k.isNegative {
                steps.add("An even root is never negative", MathRow.text("No real number works"))
                return []
            }
            let value = try k.raised(to: .integer(n))
            steps.add(n == 3 ? "Cube both sides" : "Raise both sides to the power \(n)",
                      MathExpr.equationRow(inside, .number(value)))
            return [(inside, .number(value))]
        case .root(let inside):
            if k.isNegative {
                steps.add("A square root is never negative", MathRow.text("No real number works"))
                return []
            }
            steps.add("Square both sides", MathExpr.equationRow(inside, .number(k.times(k))))
            return [(inside, .number(k.times(k)))]
        default:
            throw CalcError.syntax("Use sin, cos or tan of just a letter, like sin(x) = 0.5")
        }
    }

    /// Keeps the answers that work in the original equation and says which ones don't.
    private static func finishSpecial(original: (MathExpr, MathExpr), variable v: String, problem: MathRow,
                                      steps: StepList, candidates: [Num], excluded: [Num] = [],
                                      whole: MathSolution? = nil, exact: [(Double, MathExpr)] = []) -> MathSolution {
        var steps = steps
        var good: [Num] = []
        var seen: [Num] = []
        for root in candidates {
            guard !seen.contains(where: { abs($0.double - root.double) < 1e-9 }) else { continue }
            seen.append(root)
            let shown = MathExpr.equationRow(substitute(original.0, variable: v, with: root),
                                             substitute(original.1, variable: v, with: root))
            if excluded.contains(where: { abs($0.double - root.double) < 1e-9 }) {
                steps.add("\(v) = \(root.plainText) would make a bottom 0, so it isn't an answer", shown)
            } else if works(original, variable: v, at: root) {
                good.append(root)
                steps.add("Check \(v) = \(root.plainText) in the original: both sides match ✓", shown)
            } else {
                steps.add("Check \(v) = \(root.plainText): it doesn't work in the original, so drop it ✗", shown)
            }
        }
        guard !good.isEmpty else { return noSolution("No solution", problem: problem, steps: steps) }
        // Every answer works: keep the exact form, like x = (3 ± √17)/2.
        if let whole, good.count == seen.count, !whole.answerText.hasPrefix("No"), !whole.answerText.hasPrefix("Every"),
           !whole.answerText.contains(".") {
            return MathSolution(problem: problem, steps: steps.steps, answer: whole.answer, answerText: whole.answerText,
                                notes: whole.notes, value: whole.value, number: whole.number)
        }
        // Answers with an exact form keep it: x = ln(7)/2, x = ±√7, with the decimals as notes.
        if good.contains(where: { $0.rational == nil }) {
            let sorted = good.sorted { $0.double < $1.double }
            let forms = sorted.map { root -> MathExpr? in
                if root.rational != nil { return .number(root) }
                return exact.first(where: { abs($0.0 - root.double) <= 1e-9 * max(1, abs(root.double)) })?.1
            }
            if forms.allSatisfy({ $0 != nil }) {
                var answer = MathRow()
                for form in forms.compactMap({ $0 }) {
                    if !answer.items.isEmpty { answer = answer + MathRow.text(" or ") }
                    answer = answer + MathExpr.equationRow(.variable(v), form)
                }
                let notes = sorted.filter { $0.rational == nil }.map { "\(v) ≈ \(NumberFormat.approximate($0.double))" }
                return MathSolution(problem: problem, steps: steps.steps, answer: answer, answerText: answer.plainText,
                                    notes: notes, value: sorted[0].double)
            }
        }
        // Rounded answers say ≈: x + ln(x) = 3 → x ≈ 2.2079.
        if good.contains(where: { $0.rational == nil }) {
            let sorted = good.sorted { $0.double < $1.double }
            let text = sorted.map { "\(v) \($0.rational == nil ? "≈" : "=") \($0.plainText)" }.joined(separator: " or ")
            return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(text), answerText: text,
                                value: sorted[0].double)
        }
        return rootsSolution(problem: problem, steps: steps, variable: v, roots: good)
    }

    private static func works(_ equation: (MathExpr, MathExpr), variable v: String, at x: Num) -> Bool {
        guard let a = try? evaluate(equation.0, x: x), let b = try? evaluate(equation.1, x: x) else { return false }
        let scale = max(1, abs(a.double), abs(b.double))
        return abs(a.double - b.double) <= 1e-7 * scale
    }

    /// |x| = 2x − 3: when the inside is 0 or more, |x| is x; when it's negative, |x| is −x. Solve both, then check.
    private static func absoluteCases(_ left: MathExpr, _ right: MathExpr, parts: [MathExpr], variable v: String,
                                      problem: MathRow) throws -> MathSolution? {
        guard let first = parts.first, parts.allSatisfy({ $0 == first }), case .function("abs", let inside) = first
        else { return nil }
        var steps = StepList()
        var candidates: [Num] = []
        var exact: [(Double, MathExpr)] = []
        let cases: [(String, MathExpr)] = [
            ("If \(inside.row.plainText) ≥ 0, \(first.row.plainText) is \(inside.row.plainText)", groupIfNeeded(inside)),
            ("If \(inside.row.plainText) < 0, \(first.row.plainText) is −(\(inside.row.plainText))", .negate(.group(inside))),
        ]
        for (explanation, replacement) in cases {
            let l = replacing(left, part: first, with: replacement)
            let r = replacing(right, part: first, with: replacement)
            steps.add(explanation, MathExpr.equationRow(l, r))
            guard let sub = try? solveEquation(l, r) else { continue }
            for step in sub.steps where !step.explanation.hasPrefix("Check") { steps.add(step.explanation, step.math) }
            let wantPositive = replacement == groupIfNeeded(inside)
            for value in rootValues(sub, variable: v) ?? [] {
                guard let insideValue = try? evaluate(inside, x: value) else { continue }
                if (insideValue.double >= -1e-12) == wantPositive { candidates.append(value) }
            }
            exact += exactForms(sub, variable: v)
        }
        return finishSpecial(original: (left, right), variable: v, problem: problem, steps: steps, candidates: candidates,
                             exact: exact)
    }

    /// |x − 1| = |2x + 3|: the insides are equal or opposite.
    private static func absoluteBothSides(_ left: MathExpr, _ right: MathExpr, variable v: String,
                                          problem: MathRow) throws -> MathSolution? {
        guard case .function("abs", let a) = stripped(left), case .function("abs", let b) = stripped(right) else { return nil }
        var steps = StepList()
        let opposite = MathExpr.negate(.group(b))
        steps.add("Two absolute values are equal when the insides are equal or opposite",
                  MathExpr.equationRow(a, b) + MathRow.text(" or ") + MathExpr.equationRow(a, opposite))
        var candidates: [Num] = []
        for (index, equation) in [(a, b), (a, opposite)].enumerated() {
            let sub = try solveEquation(equation.0, equation.1)
            steps.add(index == 0 ? "First equation" : "Second equation", MathExpr.equationRow(equation.0, equation.1))
            for step in sub.steps where !step.explanation.hasPrefix("Check") { steps.add(step.explanation, step.math) }
            candidates += rootValues(sub, variable: v) ?? []
        }
        return finishSpecial(original: (left, right), variable: v, problem: problem, steps: steps, candidates: candidates)
    }

    /// a·b·c written the usual way, with powers: x(x − 3), 10x, (x + 1)². Numbers are multiplied together first.
    private static func product(_ factors: [(Int, MathExpr)]) -> MathExpr? {
        guard !factors.isEmpty else { return nil }
        var number = Num.one
        var parts: [MathExpr] = []
        for (k, e) in factors {
            if e.variables.isEmpty, let value = try? evaluate(e), let raised = try? value.raised(to: .integer(k)) {
                number = number.times(raised)
            } else if k == 1 {
                parts.append(stripped(e))
            } else {
                parts.append(.power(groupIfNeeded(stripped(e)), .number(.integer(k))))
            }
        }
        guard !parts.isEmpty else { return .number(number) }
        // One part alone needs no brackets: log(x + 1) gives x + 1. Several multiply: x(x − 3).
        if parts.count == 1 && number.isOne { return parts[0] }
        func factor(_ e: MathExpr) -> MathExpr { e.precedence >= 5 ? e : .group(e) }
        var result: MathExpr = number.isOne ? factor(parts[0]) : .multiply(.number(number), factor(parts[0]), implicit: true)
        for part in parts.dropFirst() {
            result = .multiply(result, factor(part), implicit: true)
        }
        return result
    }

    /// log(x) + log(x − 3) = 1: combine the logs into one, rewrite it as a power, then solve and check.
    private static func logEquation(_ left: MathExpr, _ right: MathExpr, variable v: String,
                                    problem: MathRow) throws -> MathSolution? {
        var logs: [(k: Int, inside: MathExpr)] = []
        var constant = Num.zero
        var name: String? = nil
        for (k, term) in additiveTerms(left, sign: .one) + additiveTerms(right, sign: Num.integer(-1)) {
            if case .function(let f, let inside) = term, isLog(f) {
                guard name == nil || name == f, let whole = k.integer else { return nil }
                name = f
                logs.append((whole, inside))
            } else if term.variables.isEmpty {
                let value = try evaluate(term)
                constant = constant.plus(k.times(value))
            } else {
                return nil
            }
        }
        guard let f = name else { return nil }
        let base = logBaseValue(f)
        let target = constant.negated
        var steps = StepList()

        // One log on each side and nothing else: the insides are equal.
        if logs.count == 2, target.isZero, logs[0].k == -logs[1].k, abs(logs[0].k) == 1 {
            let a = logs[0].k == 1 ? logs[0].inside : logs[1].inside
            let b = logs[0].k == 1 ? logs[1].inside : logs[0].inside
            steps.add("Both sides are logs with the same base, so the insides are equal", MathExpr.equationRow(a, b))
            let sub = try solveEquation(a, b)
            for step in sub.steps where !step.explanation.hasPrefix("Check") { steps.add(step.explanation, step.math) }
            return finishSpecial(original: (left, right), variable: v, problem: problem, steps: steps,
                                 candidates: rootValues(sub, variable: v) ?? [], whole: sub)
        }

        // Combine: k·log(a) = log(aᵏ), log(a) + log(b) = log(ab), log(a) − log(b) = log(a/b).
        let tops = logs.filter { $0.k > 0 }
        let bottoms = logs.filter { $0.k < 0 }
        let top = product(tops.map { ($0.k, $0.inside) }) ?? .number(.one)
        let bottom = product(bottoms.map { (-$0.k, $0.inside) })
        let combined: MathExpr = bottom.map { MathExpr.fraction(top, $0) } ?? top
        var rules: [String] = []
        if logs.contains(where: { abs($0.k) > 1 }) { rules.append("k·log(a) = log(aᵏ)") }
        if tops.count > 1 || bottoms.count > 1 { rules.append("log(a) + log(b) = log(ab)") }
        if !bottoms.isEmpty && !tops.isEmpty { rules.append("log(a) − log(b) = log(a/b)") }
        let combinedRow = MathExpr.equationRow(.function(f, combined), .number(target))
        if combinedRow != problem {
            steps.add(rules.isEmpty ? "Get the log by itself" : "Combine the logs: " + rules.joined(separator: ", "), combinedRow)
        }
        let power = try target.isZero ? Num.one : base.raised(to: target)
        let baseExpr: MathExpr = f == "ln" ? .constant("e") : .number(base)
        steps.add("Rewrite as a power of \(f == "ln" ? "e" : base.plainText)",
                  MathExpr.equationRow(combined, .power(baseExpr, .number(target))))
        let newLeft = top
        let newRight: MathExpr = bottom.map { power.isOne ? $0 : MathExpr.multiply(.number(power), .group($0), implicit: true) } ?? .number(power)
        steps.add(bottom == nil ? "Work out the power" : "Multiply both sides by the bottom", MathExpr.equationRow(newLeft, newRight))
        let sub = try solveEquation(newLeft, newRight)
        for step in sub.steps where !step.explanation.hasPrefix("Check") { steps.add(step.explanation, step.math) }
        return finishSpecial(original: (left, right), variable: v, problem: problem, steps: steps,
                             candidates: rootValues(sub, variable: v) ?? [], whole: sub)
    }

    /// One side that is b^(…) with x in the power, or a plain positive number (as b¹).
    private static func powerSide(_ e: MathExpr, variable v: String) -> (base: Num, baseExpr: MathExpr, exponent: MathExpr)? {
        let side = stripped(e)
        if case .power(let baseExpr, let exponent) = side, baseExpr.variables.isEmpty, exponent.variables.contains(v),
           let b = try? evaluate(baseExpr), b.double > 0, !b.isOne {
            return (b, baseExpr, exponent)
        }
        if side.variables.isEmpty, let k = try? evaluate(side), k.double > 0 {
            return (k, .number(k), .number(.one))
        }
        return nil
    }

    /// 2^(x + 1) = 8ˣ: write both sides as powers of the same number (then the powers are equal); otherwise take logs.
    private static func exponentialEquation(_ left: MathExpr, _ right: MathExpr, variable v: String,
                                            problem: MathRow) throws -> MathSolution? {
        guard let l = powerSide(left, variable: v), let r = powerSide(right, variable: v) else { return nil }
        var steps = StepList()
        if let lb = l.base.integer, let rb = r.base.integer, lb > 1, rb > 1 {
            let lp = perfectPowerBase(lb)
            let rp = perfectPowerBase(rb)
            if lp.base == rp.base {
                func rewritten(_ exponent: MathExpr, _ p: Int) -> MathExpr {
                    if exponent == .number(.one) { return .number(.integer(p)) }
                    return p == 1 ? stripped(exponent) : .multiply(.number(.integer(p)), groupIfNeeded(exponent), implicit: true)
                }
                let le = rewritten(l.exponent, lp.power)
                let re = rewritten(r.exponent, rp.power)
                let c = MathExpr.number(.integer(lp.base))
                if lp.power != 1 || rp.power != 1 {
                    steps.add("Write both sides as powers of \(lp.base)", MathExpr.equationRow(.power(c, le), .power(c, re)))
                }
                steps.add("The bases are the same, so the powers are equal", MathExpr.equationRow(le, re))
                let sub = try solveEquation(le, re)
                for step in sub.steps where !step.explanation.hasPrefix("Check") { steps.add(step.explanation, step.math) }
                return finishSpecial(original: (left, right), variable: v, problem: problem, steps: steps,
                                     candidates: rootValues(sub, variable: v) ?? [], whole: sub)
            }
        }
        // Different bases: take ln of both sides and bring the powers down.
        guard let lp = try? polynomial(l.exponent, variable: v), let rp = try? polynomial(r.exponent, variable: v),
              lp.degree <= 1, rp.degree <= 1 else { return nil }
        steps.add("Take ln of both sides and bring the powers down",
                  MathExpr.equationRow(.multiply(.function("ln", l.baseExpr), groupIfNeeded(l.exponent), implicit: true),
                                       .multiply(.function("ln", r.baseExpr), groupIfNeeded(r.exponent), implicit: true)))
        let lnL = log(l.base.double)
        let lnR = log(r.base.double)
        let a = lp.c[1].double * lnL - rp.c[1].double * lnR
        let c = rp.c[0].double * lnR - lp.c[0].double * lnL
        guard abs(a) > 1e-12 else { return noSolution("No solution", problem: problem, steps: steps) }
        let x = Num.approx(c / a)
        // Exactly: x = (q·ln R − p·ln L)/(m·ln L − n·ln R), like ln(3)/(ln(3) − ln(2)).
        var top: [(Num, MathExpr)] = [(rp.c[0], r.baseExpr), (lp.c[0].negated, l.baseExpr)].filter { !$0.0.isZero }
        var bottom: [(Num, MathExpr)] = [(lp.c[1], l.baseExpr), (rp.c[1].negated, r.baseExpr)].filter { !$0.0.isZero }
        if !top.isEmpty, top.allSatisfy({ $0.0.isNegative }) {
            top = top.map { ($0.0.negated, $0.1) }
            bottom = bottom.map { ($0.0.negated, $0.1) }
        }
        if let b = lnCombination(bottom) {
            let exactX: MathExpr = top.isEmpty ? .number(.zero) : .fraction(lnCombination(top) ?? .number(.zero), b)
            steps.add("Solve for \(v)", MathExpr.equationRow(.variable(v), exactX))
            steps.add("Work it out", MathRow.text("\(v) ≈ ") + MathExpr.number(x).row)
            return finishSpecial(original: (left, right), variable: v, problem: problem, steps: steps, candidates: [x],
                                 exact: [(x.double, exactX)])
        }
        steps.add("Solve for \(v)", MathRow.text("\(v) ≈ ") + MathExpr.number(x).row)
        return finishSpecial(original: (left, right), variable: v, problem: problem, steps: steps, candidates: [x])
    }

    /// k₁·ln(a) + k₂·ln(b), positive terms first; ln(e) is 1.
    private static func lnCombination(_ pairs: [(Num, MathExpr)]) -> MathExpr? {
        var result: MathExpr? = nil
        for (k, base) in pairs.filter({ !$0.0.isNegative }) + pairs.filter({ $0.0.isNegative }) {
            let size = k.isNegative ? k.negated : k
            let term: MathExpr = base == .constant("e") ? .number(size)
                : size.isOne ? .function("ln", base) : .multiply(.number(size), .function("ln", base), implicit: true)
            if let sum = result {
                result = k.isNegative ? .subtract(sum, term) : .add(sum, term)
            } else {
                result = k.isNegative ? .negate(term) : term
            }
        }
        return result
    }

    /// e^(2x) − 3eˣ + 2 = 0, 4ˣ − 2^(x + 1) − 8 = 0: every power is a power of u = bˣ, so solve for u, then undo it.
    private static func exponentialSubstitution(_ left: MathExpr, _ right: MathExpr, parts: [MathExpr], variable v: String,
                                                problem: MathRow) throws -> MathSolution? {
        var distinct: [MathExpr] = []
        for part in parts where !distinct.contains(part) { distinct.append(part) }
        guard distinct.count > 1 else { return nil }
        var commonBase: MathExpr? = nil
        var replacements: [(MathExpr, MathExpr)] = []
        let u = standIn(avoiding: left.variables.union(right.variables))
        for part in distinct {
            guard case .power(let baseExpr, let exponent) = part, baseExpr.variables.isEmpty,
                  let p = try? polynomial(exponent, variable: v), p.degree == 1,
                  let slope = p.c[1].rational, slope.isInteger, slope.numerator > 0,
                  let shift = p.c[0].rational, shift.isInteger else { return nil }
            var root: MathExpr
            var power = 1
            if stripped(baseExpr) == .constant("e") {
                guard shift.numerator == 0 else { return nil }
                root = .constant("e")
            } else {
                guard let b = (try? evaluate(baseExpr))?.integer, b > 1 else { return nil }
                let pp = perfectPowerBase(b)
                root = .number(.integer(pp.base))
                power = pp.power
            }
            // 4ˣ and 2ˣ share the base 2 (4 is 2²); 3ˣ and 2ˣ don't share one.
            if let common = commonBase, common != root { return nil }
            commonBase = root
            guard let n = Rational.checkedMultiply(power, slope.numerator), n <= 12,
                  let shiftPower = Rational.checkedMultiply(power, shift.numerator) else { return nil }
            var replacement: MathExpr = n == 1 ? .variable(u) : .power(.variable(u), .number(.integer(n)))
            if shiftPower != 0, case .number(let rb) = root, let factor = rb.rational?.power(shiftPower) {
                replacement = .multiply(.number(.exact(factor)), replacement, implicit: true)
            }
            replacements.append((part, replacement))
        }
        guard let base = commonBase else { return nil }
        var newLeft = left
        var newRight = right
        for (part, replacement) in replacements {
            newLeft = replacing(newLeft, part: part, with: replacement)
            newRight = replacing(newRight, part: part, with: replacement)
        }
        guard !newLeft.variables.contains(v), !newRight.variables.contains(v) else { return nil }
        return try isolateAndUndo(.power(base, .variable(v)), letter: u, newLeft, newRight, variable: v, problem: problem,
                                  original: (left, right))
    }

    /// √(2x + 1) = x − 1: get the root by itself, square both sides, solve, and check
    /// (squaring can bring in answers that don't work). Also √a = √b.
    private static func radicalEquation(_ left: MathExpr, _ right: MathExpr, variable v: String,
                                        problem: MathRow) throws -> MathSolution? {
        var roots: [(k: Num, inside: MathExpr)] = []
        var rest = Poly()
        for (k, term) in additiveTerms(left, sign: .one) + additiveTerms(right, sign: Num.integer(-1)) {
            if case .root(let inside) = term, inside.variables.contains(v) {
                roots.append((k, inside))
            } else {
                rest = try rest.plus(polynomial(term, variable: v).scaled(by: k))
            }
        }
        var steps = StepList()
        let newLeft: MathExpr
        let newRight: MathExpr
        if roots.count == 2, rest.isZero, roots[0].k.double == -roots[1].k.double {
            // √a = √b → a = b
            newLeft = roots[0].inside
            newRight = roots[1].inside
            steps.add("Square both sides", MathExpr.equationRow(newLeft, newRight))
        } else if roots.count == 2, rest.degree == 0 {
            // k₁√A + k₂√B + c = 0 → k₁√A = −k₂√B − c → k₁²A = k₂²B + 2k₂c√B + c²: one square root is left.
            let (k1, a) = roots[0]
            let (k2, b) = roots[1]
            let c = rest.c[0]
            let pa = try polynomial(a, variable: v), pb = try polynomial(b, variable: v)
            let moved = MathExpr.equationRow(.multiply(.number(k1), .root(a), implicit: true),
                                             plusNumber(.multiply(.number(k2.negated), .root(b), implicit: true), c.negated))
            steps.add("Get one square root by itself", moved)
            let leftPoly = pa.scaled(by: k1.times(k1)).minus(pb.scaled(by: k2.times(k2))).minus(Poly(c.times(c)))
            let factor = Num.integer(2).times(k2).times(c)
            newLeft = leftPoly.expression(v)
            newRight = .multiply(.number(factor), .root(b), implicit: true)
            steps.add("Square both sides and tidy up: one square root is left", MathExpr.equationRow(newLeft, newRight))
            if factor.isZero { return nil }
            guard let inner = try radicalEquation(newLeft, newRight, variable: v, problem: MathExpr.equationRow(newLeft, newRight))
            else { return nil }
            for step in inner.steps where !step.explanation.hasPrefix("Check") { steps.add(step.explanation, step.math) }
            return finishSpecial(original: (left, right), variable: v, problem: problem, steps: steps,
                                 candidates: rootValues(inner, variable: v) ?? [], whole: inner, exact: exactForms(inner, variable: v))
        } else if roots.count == 1 {
            let root = roots[0]
            let other = try rest.negated.scaled(by: Num.one.divided(by: root.k))
            let isolated = MathExpr.equationRow(.root(root.inside), other.expression(v))
            if isolated != problem { steps.add("Get the square root by itself", isolated) }
            newLeft = root.inside
            newRight = other.degree == 0
                ? .number(other.c[0].times(other.c[0]))
                : .power(.group(other.expression(v)), .number(.integer(2)))
            steps.add("Square both sides", MathExpr.equationRow(newLeft, newRight))
        } else {
            return nil
        }
        let sub = try solveEquation(newLeft, newRight)
        for step in sub.steps where !step.explanation.hasPrefix("Check") { steps.add(step.explanation, step.math) }
        return finishSpecial(original: (left, right), variable: v, problem: problem, steps: steps,
                             candidates: rootValues(sub, variable: v) ?? [], whole: sub)
    }

    /// When no algebra steps fit (x + ln(x) = 3, 2ˣ = x + 2), find where the two sides meet by zooming in.
    private static func numericSolve(_ left: MathExpr, _ right: MathExpr, variable v: String,
                                     problem: MathRow) throws -> MathSolution {
        func f(_ x: Double) -> Double? {
            guard let a = try? evaluate(left, x: .approx(x)), let b = try? evaluate(right, x: .approx(x)) else { return nil }
            let d = a.double - b.double
            return d.isFinite ? d : nil
        }
        var roots: [Double] = []
        let step = 0.01
        var x = -100.0
        var previous = f(x)
        while x < 100 && roots.count < 8 {
            let next = x + step
            let current = f(next)
            if let p = previous, let q = current, p != 0, (p < 0) != (q < 0) || q == 0 {
                var low = x
                var high = next
                var lowValue = p
                for _ in 0..<60 {
                    let middle = (low + high) / 2
                    guard let m = f(middle) else { break }
                    if (m < 0) == (lowValue < 0) { low = middle; lowValue = m } else { high = middle }
                }
                let middle = (low + high) / 2
                let root = abs(middle - middle.rounded()) < 1e-9 ? middle.rounded() : middle
                // A jump across a gap (like 1/x at 0) isn't a root.
                if let value = f(root), abs(value) < 1e-6, !roots.contains(where: { abs($0 - root) < 1e-6 }) {
                    roots.append(root)
                }
            }
            previous = current
            x = next
        }
        var steps = StepList()
        steps.add("No algebra rule gets \(v) by itself here, so zoom in on where both sides are equal", problem)
        guard !roots.isEmpty else {
            let text = "No solution between −100 and 100"
            return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(text), answerText: text)
        }
        for root in roots {
            steps.add("Both sides match at about \(v) = \(NumberFormat.display(root))",
                      MathRow.text("\(v) ≈ \(NumberFormat.display(root))"))
        }
        let text = roots.map { "\(v) ≈ \(NumberFormat.display($0))" }.joined(separator: " or ")
        return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(text), answerText: text,
                            notes: ["Found by zooming in, between −100 and 100"], value: roots[0])
    }
}

// MARK: - Fractions with x in the bottom

/// A fraction with polynomials on top and bottom, like (x + 2)/(x − 3).
struct PolyFraction {
    var top: Poly
    var bottom: Poly
}

extension MathSolver {

    /// Long division of polynomials: a = quotient × b + remainder.
    static func polyDivide(_ a: Poly, by b: Poly) throws -> (quotient: Poly, remainder: Poly) {
        guard !b.isZero else { throw CalcError.divisionByZero }
        let n = b.degree
        var r = a.c
        var q = [Num](repeating: .zero, count: max(a.degree - n + 1, 1))
        if a.degree >= n {
            for power in stride(from: a.degree, through: n, by: -1) {
                let k = try r[power].divided(by: b.leading)
                guard !k.isZero else { continue }
                q[power - n] = k
                for i in 0...n {
                    r[power - n + i] = r[power - n + i].minus(b.c[i].times(k))
                }
                r[power] = .zero
            }
        }
        return (Poly(coefficients: q), Poly(coefficients: Array(r.prefix(n))))
    }

    /// The biggest polynomial that divides both, with leading number 1. Exact numbers only.
    static func polyGCD(_ a: Poly, _ b: Poly) -> Poly {
        guard (a.c + b.c).allSatisfy({ $0.rational != nil }) else { return Poly(.one) }
        var x = a
        var y = b
        var count = 0
        while !y.isZero && count < 40 {
            guard y.c.allSatisfy({ $0.rational != nil }), let division = try? polyDivide(x, by: y) else { return Poly(.one) }
            x = y
            y = division.remainder
            count += 1
        }
        guard !x.isZero, x.degree >= 1 else { return Poly(.one) }
        return monic(x)
    }

    private static func monic(_ p: Poly) -> Poly {
        guard let k = try? Num.one.divided(by: p.leading) else { return p }
        return p.scaled(by: k)
    }

    private static func polyLCM(_ a: Poly, _ b: Poly) throws -> Poly {
        if a.degree == 0 { return monic(b) }
        if b.degree == 0 { return monic(a) }
        let division = try polyDivide(b, by: polyGCD(a, b))
        return monic(try a.times(division.quotient))
    }

    /// The real roots of p, without steps: exact where possible.
    private static func realRoots(of p: Poly) -> [Num] {
        var rest = p
        var roots: [Num] = []
        var count = 0
        while rest.degree >= 1 && count < 12 {
            count += 1
            if rest.c[0].isZero {
                roots.append(.zero)
                rest = Poly(coefficients: Array(rest.c.dropFirst()))
                continue
            }
            if rest.degree == 1 {
                if let r = try? rest.c[0].negated.divided(by: rest.c[1]) { roots.append(r) }
                break
            }
            if let r = rationalRoot(of: rest) {
                roots.append(r)
                rest = dividedByRoot(rest, r)
                continue
            }
            roots += numericRoots(rest).map { Num.approx($0) }
            break
        }
        return roots
    }

    /// The written form: x(x + 1), 2(x − 3) or x² + 1 when it doesn't split.
    static func factoredForm(_ p: Poly, variable v: String) -> MathExpr {
        guard p.degree >= 1, let f = factorization(of: p), f.factorCount >= 2 || !f.content.isOne else {
            return p.expression(v)
        }
        return factoredExpression(f, variable: v)
    }

    private static func polyFraction(_ e: MathExpr, variable v: String) throws -> PolyFraction {
        switch e {
        case .add(let a, let b), .subtract(let a, let b):
            let x = try polyFraction(a, variable: v)
            var y = try polyFraction(b, variable: v)
            if case .subtract = e { y.top = y.top.negated }
            if x.bottom == y.bottom { return reduced(PolyFraction(top: x.top.plus(y.top), bottom: x.bottom)) }
            return reduced(PolyFraction(top: try x.top.times(y.bottom).plus(y.top.times(x.bottom)),
                                        bottom: try x.bottom.times(y.bottom)))
        case .multiply(let a, let b, _):
            let x = try polyFraction(a, variable: v)
            let y = try polyFraction(b, variable: v)
            return reduced(PolyFraction(top: try x.top.times(y.top), bottom: try x.bottom.times(y.bottom)))
        case .divide(let a, let b), .fraction(let a, let b):
            let x = try polyFraction(a, variable: v)
            let y = try polyFraction(b, variable: v)
            guard !y.top.isZero else { throw CalcError.divisionByZero }
            return reduced(PolyFraction(top: try x.top.times(y.bottom), bottom: try x.bottom.times(y.top)))
        case .negate(let a):
            let x = try polyFraction(a, variable: v)
            return PolyFraction(top: x.top.negated, bottom: x.bottom)
        case .group(let a):
            return try polyFraction(a, variable: v)
        case .power(let a, let b) where b.variables.isEmpty && a.variables.contains(v):
            guard let k = try evaluate(b).integer, abs(k) <= Poly.maxDegree else {
                throw CalcError.syntax("Powers of \(v) must be whole numbers up to 12")
            }
            let x = try polyFraction(a, variable: v)
            var top = Poly(.one)
            var bottom = Poly(.one)
            for _ in 0..<abs(k) {
                top = try top.times(x.top)
                bottom = try bottom.times(x.bottom)
            }
            return k >= 0 ? PolyFraction(top: top, bottom: bottom) : PolyFraction(top: bottom, bottom: top)
        default:
            return PolyFraction(top: try polynomial(e, variable: v), bottom: Poly(.one))
        }
    }

    /// Cancels common factors; a number bottom is divided into the top.
    private static func reduced(_ f: PolyFraction) -> PolyFraction {
        var top = f.top
        var bottom = f.bottom
        let common = polyGCD(top, bottom)
        if common.degree >= 1, let t = try? polyDivide(top, by: common), let b = try? polyDivide(bottom, by: common) {
            top = t.quotient
            bottom = b.quotient
        }
        if bottom.degree == 0, let k = try? Num.one.divided(by: bottom.c[0]) {
            return PolyFraction(top: top.scaled(by: k), bottom: Poly(.one))
        }
        return PolyFraction(top: top, bottom: bottom)
    }

    /// Whole numbers on top and bottom with nothing left to divide out, and a positive bottom.
    private static func tidied(_ f: PolyFraction) -> PolyFraction {
        guard f.bottom.degree >= 1 else { return f }
        var scale = 1
        for k in f.top.c + f.bottom.c {
            guard let r = k.rational, let next = Rational.lcm(scale, r.denominator) else { return f }
            scale = next
        }
        var top = f.top.scaled(by: .integer(scale))
        var bottom = f.bottom.scaled(by: .integer(scale))
        var common = 0
        for k in top.c + bottom.c {
            if let w = k.integer, w != 0 { common = Rational.gcd(common, abs(w)) }
        }
        if bottom.leading.isNegative { common = -common }
        if common != 0 && common != 1, let k = Rational(1, common) {
            top = top.scaled(by: .exact(k))
            bottom = bottom.scaled(by: .exact(k))
        }
        return PolyFraction(top: top, bottom: bottom)
    }

    private static func fractionExpression(_ f: PolyFraction, variable v: String) -> MathExpr {
        if f.bottom.degree == 0 { return factoredForm(f.top, variable: v) }
        return .fraction(factoredForm(f.top, variable: v), factoredForm(f.bottom, variable: v))
    }

    /// The bottoms that have the letter in them.
    private static func letterBottoms(_ e: MathExpr, variable v: String) throws -> [Poly] {
        var found: [Poly] = []
        switch e {
        case .fraction(_, let bottom), .divide(_, let bottom):
            if bottom.variables.contains(v) { found.append(try polynomial(bottom, variable: v)) }
        default:
            break
        }
        for child in e.children { found += try letterBottoms(child, variable: v) }
        return found
    }

    private static func excludedValues(_ bottoms: [Poly]) -> [Num] {
        var excluded: [Num] = []
        for bottom in bottoms {
            for root in realRoots(of: bottom) where !excluded.contains(where: { abs($0.double - root.double) < 1e-9 }) {
                excluded.append(root)
            }
        }
        return excluded.sorted { $0.double < $1.double }
    }

    private static func signedTerms(_ p: Poly, variable v: String) -> [(negative: Bool, expr: MathExpr)] {
        var result: [(negative: Bool, expr: MathExpr)] = []
        for power in stride(from: p.degree, through: 0, by: -1) where !p.c[power].isZero {
            let k = p.c[power]
            result.append((k.isNegative, Poly.term(k.isNegative ? k.negated : k, power: power, variable: v)))
        }
        return result
    }

    private static func joined(_ pieces: [(negative: Bool, expr: MathExpr)]) -> MathExpr {
        var result: MathExpr? = nil
        for piece in pieces {
            if let soFar = result {
                result = piece.negative ? .subtract(soFar, piece.expr) : .add(soFar, piece.expr)
            } else {
                result = piece.negative ? .negate(piece.expr) : piece.expr
            }
        }
        return result ?? .number(.zero)
    }

    /// One side multiplied by the common bottom, term by term: 2/x × x(x + 1) = 2(x + 1), and x × x = x².
    private static func cleared(_ side: MathExpr, lcd: Poly, variable v: String) throws -> MathExpr {
        var pieces: [(negative: Bool, expr: MathExpr)] = []
        for (k, term) in additiveTerms(side, sign: .one) {
            let f = try polyFraction(term, variable: v)
            let division = try polyDivide(lcd, by: f.bottom)
            guard division.remainder.isZero else { throw CalcError.syntax("Those fractions are too tricky for me") }
            let multiplier = division.quotient.scaled(by: k)
            let total = try multiplier.times(f.top)
            if total.isZero { continue }
            guard f.bottom.degree >= 1 && multiplier.degree >= 1 else {
                pieces += signedTerms(total, variable: v)
                continue
            }
            // What's left of the bottom stays factored: (x + 1)(x + 2), 2(x + 1).
            if f.top.c.filter({ !$0.isZero }).count == 1 {
                let negative = total.leading.isNegative
                let size = negative ? total.negated : total
                if let split = factorization(of: size), split.factorCount >= 2 || !split.content.isOne {
                    pieces.append((negative, factoredExpression(split, variable: v)))
                } else {
                    pieces += signedTerms(total, variable: v)
                }
            } else {
                let negative = multiplier.leading.isNegative
                let front = factoredForm(negative ? multiplier.negated : multiplier, variable: v)
                pieces.append((negative, .multiply(front.precedence <= 1 ? .group(front) : front,
                                                   .group(f.top.expression(v)), implicit: true)))
            }
        }
        return joined(pieces)
    }

    /// (x + 2)/(x − 3) = 4 or 1/x + 1/(x + 1) = 1/2: multiply by the bottoms, solve, and leave out numbers that make a bottom 0.
    private static func rationalEquation(_ left: MathExpr, _ right: MathExpr, variable v: String,
                                         problem: MathRow) throws -> MathSolution? {
        let bottoms = try letterBottoms(left, variable: v) + letterBottoms(right, variable: v)
        guard !bottoms.isEmpty else { return nil }
        let excluded = excludedValues(bottoms)
        var lcd = Poly(.one)
        for bottom in bottoms { lcd = try polyLCM(lcd, bottom) }
        // Number bottoms too, so everything comes out whole: 1/2 → × 2.
        var scale = 1
        for side in [left, right] {
            for (k, term) in additiveTerms(side, sign: .one) {
                let f = try polyFraction(term, variable: v)
                let product = try f.top.times(polyDivide(lcd, by: f.bottom).quotient).scaled(by: k)
                for c in product.c {
                    if let r = c.rational, let next = Rational.lcm(scale, r.denominator) { scale = next }
                }
            }
        }
        if scale > 1 { lcd = lcd.scaled(by: .integer(scale)) }

        var steps = StepList()
        if !excluded.isEmpty {
            steps.add("\(v) can't be \(excluded.map(\.plainText).joined(separator: " or ")), because that makes a bottom 0",
                      MathRow.text(excluded.map { "\(v) ≠ \($0.plainText)" }.joined(separator: ",  ")))
        }
        let newLeft = try cleared(left, lcd: lcd, variable: v)
        let newRight = try cleared(right, lcd: lcd, variable: v)
        steps.add("Multiply both sides by \(factoredForm(lcd, variable: v).row.plainText) to clear the fractions",
                  MathExpr.equationRow(newLeft, newRight))
        let sub = try solveEquation(newLeft, newRight)
        for step in sub.steps where !step.explanation.hasPrefix("Check") { steps.add(step.explanation, step.math) }
        if sub.answerText == "Every number works" {
            let text = excluded.isEmpty ? "Every number works"
                : "Every number except " + excluded.map { "\(v) = \($0.plainText)" }.joined(separator: " and ")
            return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(text), answerText: text)
        }
        return finishSpecial(original: (left, right), variable: v, problem: problem, steps: steps,
                             candidates: rootValues(sub, variable: v) ?? [], excluded: excluded, whole: sub)
    }

    /// (x² − 9)/(x − 3) → x + 3, noting x ≠ 3.
    fileprivate static func rationalExpression(_ e: MathExpr, variable v: String) throws -> MathSolution? {
        let bottoms = try letterBottoms(e, variable: v)
        guard !bottoms.isEmpty else { return nil }
        let excluded = excludedValues(bottoms)
        let result = tidied(try polyFraction(e, variable: v))
        let resultExpr = fractionExpression(result, variable: v)
        var steps = StepList()
        var single: (MathExpr, MathExpr)? = nil
        switch stripped(e) {
        case .fraction(let a, let b), .divide(let a, let b): single = (a, b)
        default: break
        }
        if let pair = single,
           let top = try? polynomial(pair.0, variable: v), let bottom = try? polynomial(pair.1, variable: v) {
            let common = polyGCD(top, bottom)
            let factoredRow = MathRow([.fraction(factoredForm(top, variable: v).row, factoredForm(bottom, variable: v).row)])
            if common.degree >= 1 {
                if factoredRow != e.row { steps.add("Factor the top and the bottom", factoredRow) }
                steps.add("Cancel the common factor \(factoredForm(common, variable: v).row.plainText)", resultExpr.row)
            } else if factoredRow != e.row {
                steps.add("Factor the top and the bottom: nothing cancels", factoredRow)
            }
        } else if resultExpr.row != e.row {
            steps.add("Put it all over one bottom", resultExpr.row)
        }
        let notes = excluded.isEmpty ? [] : [excluded.map { "\(v) ≠ \($0.plainText)" }.joined(separator: ", ")]
        return MathSolution(problem: e.row, steps: steps.steps, answer: resultExpr.row,
                            answerText: resultExpr.row.plainText, notes: notes)
    }
}

// MARK: - Several letters: formulas, simplifying, and bigger systems

/// A polynomial in several letters, like 3x²y − 2xy + 5. Each key maps a letter to its power.
struct MPoly: Equatable {
    var terms: [[String: Int]: Num] = [:]

    static func constant(_ k: Num) -> MPoly { k.isZero ? MPoly() : MPoly(terms: [[:]: k]) }
    static func letter(_ name: String) -> MPoly { MPoly(terms: [[name: 1]: .one]) }

    private static func cleaned(_ terms: [[String: Int]: Num]) -> MPoly {
        MPoly(terms: terms.filter { !$0.value.isZero })
    }

    var isZero: Bool { terms.values.allSatisfy(\.isZero) }
    var termCount: Int { terms.values.filter { !$0.isZero }.count }

    var letters: Set<String> {
        var names = Set<String>()
        for (key, k) in terms where !k.isZero { names.formUnion(key.keys) }
        return names
    }

    /// The number, when there are no letters.
    var constantValue: Num? { letters.isEmpty ? (terms[[:]] ?? .zero) : nil }

    func plus(_ other: MPoly) -> MPoly {
        var result = terms
        for (key, k) in other.terms { result[key] = (result[key] ?? .zero).plus(k) }
        return MPoly.cleaned(result)
    }

    func scaled(by k: Num) -> MPoly { MPoly.cleaned(terms.mapValues { $0.times(k) }) }
    var negated: MPoly { scaled(by: .integer(-1)) }
    func minus(_ other: MPoly) -> MPoly { plus(other.negated) }

    func times(_ other: MPoly) throws -> MPoly {
        var result: [[String: Int]: Num] = [:]
        for (a, x) in terms {
            for (b, y) in other.terms {
                let key = a.merging(b, uniquingKeysWith: +)
                guard key.values.reduce(0, +) <= 24 else { throw CalcError.syntax("That's too big to multiply out") }
                result[key] = (result[key] ?? .zero).plus(x.times(y))
            }
        }
        return MPoly.cleaned(result)
    }

    func power(_ n: Int) throws -> MPoly {
        var result = MPoly.constant(.one)
        for _ in 0..<max(n, 0) { result = try result.times(self) }
        return result
    }

    func degree(in letter: String) -> Int {
        terms.filter { !$0.value.isZero }.keys.map { $0[letter] ?? 0 }.max() ?? 0
    }

    var totalDegree: Int {
        terms.filter { !$0.value.isZero }.keys.map { $0.values.reduce(0, +) }.max() ?? 0
    }

    /// What multiplies letterᵖᵒʷᵉʳ: in 3x²y + x², the x² part is 3y + 1.
    func coefficient(of letter: String, power: Int) -> MPoly {
        var result: [[String: Int]: Num] = [:]
        for (key, k) in terms where (key[letter] ?? 0) == power {
            var rest = key
            rest[letter] = nil
            result[rest] = (result[rest] ?? .zero).plus(k)
        }
        return MPoly.cleaned(result)
    }

    /// The value with numbers for the letters (π is known). Nil if a letter has no value.
    func value(_ values: [String: Num]) -> Num? {
        var total = Num.zero
        for (key, k) in terms {
            var term = k
            for (name, power) in key {
                guard let x = name == "π" ? Num.approx(.pi) : values[name],
                      let raised = try? x.raised(to: .integer(power)) else { return nil }
                term = term.times(raised)
            }
            total = total.plus(term)
        }
        return total
    }
}

/// A fraction of polynomials in several letters.
struct MFraction {
    var top: MPoly
    var bottom: MPoly
}

extension MathSolver {

    private static func mentionsPi(_ e: MathExpr) -> Bool {
        if case .constant("π") = e { return true }
        return e.children.contains { mentionsPi($0) }
    }

    /// Several letters with no letters in a bottom: 3a + 2b − a, (x + y)², πr².
    static func mpoly(_ e: MathExpr) throws -> MPoly {
        if e.variables.isEmpty && !mentionsPi(e) {
            let value = try evaluate(e)
            return .constant(value)
        }
        switch e {
        case .constant:
            return .letter("π")
        case .variable(let name):
            return .letter(name)
        case .add(let a, let b):
            return try mpoly(a).plus(mpoly(b))
        case .subtract(let a, let b):
            return try mpoly(a).minus(mpoly(b))
        case .multiply(let a, let b, _):
            return try mpoly(a).times(mpoly(b))
        case .divide(let a, let b), .fraction(let a, let b):
            guard let k = try mpoly(b).constantValue, !k.isZero else {
                throw CalcError.syntax("Dividing by a letter isn't supported here")
            }
            let scale = try Num.one.divided(by: k)
            return try mpoly(a).scaled(by: scale)
        case .power(let a, let b):
            guard b.variables.isEmpty, let n = try evaluate(b).integer, (0...12).contains(n) else {
                throw CalcError.syntax("Powers must be whole numbers up to 12")
            }
            return try mpoly(a).power(n)
        case .negate(let a):
            return try mpoly(a).negated
        case .group(let a):
            return try mpoly(a)
        default:
            throw CalcError.syntax("√, logs and |…| of letters work with one letter at a time")
        }
    }

    /// Like `mpoly`, but letters may be in bottoms: 1/a + 1/b = (a + b)/(ab).
    static func mfraction(_ e: MathExpr) throws -> MFraction {
        func tidy(_ f: MFraction) throws -> MFraction {
            guard let k = f.bottom.constantValue else { return f }
            guard !k.isZero else { throw CalcError.divisionByZero }
            let scale = try Num.one.divided(by: k)
            return MFraction(top: f.top.scaled(by: scale), bottom: .constant(.one))
        }
        switch e {
        case .add(let a, let b), .subtract(let a, let b):
            let x = try mfraction(a)
            var y = try mfraction(b)
            if case .subtract = e { y.top = y.top.negated }
            if x.bottom == y.bottom { return MFraction(top: x.top.plus(y.top), bottom: x.bottom) }
            let top = try x.top.times(y.bottom).plus(y.top.times(x.bottom))
            let bottom = try x.bottom.times(y.bottom)
            return try tidy(MFraction(top: top, bottom: bottom))
        case .multiply(let a, let b, _):
            let x = try mfraction(a)
            let y = try mfraction(b)
            let top = try x.top.times(y.top)
            let bottom = try x.bottom.times(y.bottom)
            return try tidy(MFraction(top: top, bottom: bottom))
        case .divide(let a, let b), .fraction(let a, let b):
            let x = try mfraction(a)
            let y = try mfraction(b)
            guard !y.top.isZero else { throw CalcError.divisionByZero }
            let top = try x.top.times(y.bottom)
            let bottom = try x.bottom.times(y.top)
            return try tidy(MFraction(top: top, bottom: bottom))
        case .negate(let a):
            let x = try mfraction(a)
            return MFraction(top: x.top.negated, bottom: x.bottom)
        case .group(let a):
            return try mfraction(a)
        case .power(let a, let b) where b.variables.isEmpty:
            guard let n = try evaluate(b).integer, abs(n) <= 12 else {
                throw CalcError.syntax("Powers must be whole numbers up to 12")
            }
            let x = try mfraction(a)
            let top = try x.top.power(abs(n))
            let bottom = try x.bottom.power(abs(n))
            return try tidy(n >= 0 ? MFraction(top: top, bottom: bottom) : MFraction(top: bottom, bottom: top))
        default:
            let p = try mpoly(e)
            return MFraction(top: p, bottom: .constant(.one))
        }
    }

    /// Letters in the order they first appear, with π first: y = mx + b → y, m, x, b.
    static func letterOrder(_ expressions: [MathExpr]) -> [String] {
        var order: [String] = []
        var hasPi = false
        func visit(_ e: MathExpr) {
            if case .variable(let name) = e, !order.contains(name) { order.append(name) }
            if case .constant("π") = e { hasPi = true }
            for child in e.children { visit(child) }
        }
        for e in expressions { visit(e) }
        return hasPi ? ["π"] + order : order
    }

    /// Terms in the usual order: highest total power first, then higher powers of earlier letters.
    private static func sortedKeys(_ p: MPoly, order: [String]) -> [[String: Int]] {
        func position(_ name: String) -> Int { order.firstIndex(of: name) ?? order.count }
        return p.terms.filter { !$0.value.isZero }.keys.sorted { a, b in
            let da = a.values.reduce(0, +)
            let db = b.values.reduce(0, +)
            if da != db { return da > db }
            let names = Set(a.keys).union(b.keys).sorted { (position($0), $0) < (position($1), $1) }
            for name in names {
                let pa = a[name] ?? 0
                let pb = b[name] ?? 0
                if pa != pb { return pa > pb }
            }
            return false
        }
    }

    private static func firstCoefficient(_ p: MPoly, order: [String]) -> Num? {
        sortedKeys(p, order: order).first.flatMap { p.terms[$0] }
    }

    /// Written the usual way: 3x²y − 2xy + 5, −2x/3 + 2.
    static func mpolyExpression(_ p: MPoly, order: [String]) -> MathExpr {
        var result: MathExpr? = nil
        for key in sortedKeys(p, order: order) {
            guard let k = p.terms[key] else { continue }
            let term = monomialTerm(k.isNegative ? k.negated : k, key, order: order)
            if let soFar = result {
                result = k.isNegative ? .subtract(soFar, term) : .add(soFar, term)
            } else {
                result = k.isNegative ? .negate(term) : term
            }
        }
        return result ?? .number(.zero)
    }

    /// One term with a positive number: 3xy², x/2, 2πr.
    private static func monomialTerm(_ k: Num, _ key: [String: Int], order: [String]) -> MathExpr {
        func position(_ name: String) -> Int { order.firstIndex(of: name) ?? order.count }
        let names = key.keys.sorted { (position($0), $0) < (position($1), $1) }
        let factors: [MathExpr] = names.map { name in
            let base: MathExpr = name == "π" ? .constant("π") : .variable(name)
            let power = key[name] ?? 1
            return power == 1 ? base : .power(base, .number(.integer(power)))
        }
        func product(_ number: Num?) -> MathExpr {
            var result: MathExpr? = number.map { MathExpr.number($0) }
            for factor in factors {
                result = result.map { MathExpr.multiply($0, factor, implicit: true) } ?? factor
            }
            return result ?? .number(.one)
        }
        if factors.isEmpty { return .number(k) }
        if k.isOne { return product(nil) }
        if case .exact(let r) = k, !r.isInteger {
            let top = product(r.numerator == 1 ? nil : .integer(r.numerator))
            return .fraction(top, .number(.integer(r.denominator)))
        }
        return product(k)
    }

    /// Divides by a single term when it goes into every term exactly: (ab + a) ÷ a = b + 1.
    private static func dividedExactly(_ p: MPoly, by m: MPoly) -> MPoly? {
        guard m.termCount == 1, let entry = m.terms.first(where: { !$0.value.isZero }) else { return nil }
        var result: [[String: Int]: Num] = [:]
        for (key, k) in p.terms where !k.isZero {
            var rest = key
            for (name, power) in entry.key {
                let have = rest[name] ?? 0
                guard have >= power else { return nil }
                rest[name] = have == power ? nil : have - power
            }
            guard let q = try? k.divided(by: entry.value) else { return nil }
            result[rest] = q
        }
        return MPoly(terms: result)
    }

    // MARK: Formulas: solve for one letter

    /// 2x + 3y = 6 → y = −2x/3 + 2;  y = mx + b for x → x = (y − b)/m;  A = πr² for r → r = ±√(a/π).
    fileprivate static func literalEquation(_ left: MathExpr, _ right: MathExpr, target: String?) throws -> MathSolution {
        let problem = MathExpr.equationRow(left, right)
        let names = left.variables.union(right.variables)
        let order = letterOrder([left, right])
        let t: String
        if let target, names.contains(target) {
            t = target
        } else if let target {
            throw CalcError.syntax("There's no \(target) in that problem")
        } else if names.contains("y") {
            t = "y"
        } else if names.contains("x") {
            t = "x"
        } else if let first = order.first(where: { $0 != "π" }) {
            t = first
        } else {
            throw CalcError.syntax("Use a letter, like x")
        }
        let unknown = MathExpr.variable(t)
        var steps = StepList()
        let l = try mfraction(left)
        let r = try mfraction(right)
        var leftSide = l.top
        var rightSide = r.top
        if l.bottom.constantValue == nil || r.bottom.constantValue == nil {
            leftSide = try l.top.times(r.bottom)
            rightSide = try r.top.times(l.bottom)
            steps.add("Multiply both sides by the bottoms to clear the fractions",
                      MathExpr.equationRow(mpolyExpression(leftSide, order: order), mpolyExpression(rightSide, order: order)))
        }
        let all = leftSide.minus(rightSide)
        let degree = all.degree(in: t)
        guard degree >= 1 else { throw CalcError.syntax("\(t) cancels out, so it can't be solved for") }

        func written(_ p: MPoly) -> MathExpr { mpolyExpression(p, order: order) }

        if degree == 1 {
            // a·t = rest, with the first term of a positive.
            var a = all.coefficient(of: t, power: 1)
            var rest = all.coefficient(of: t, power: 0).negated
            if firstCoefficient(a, order: order)?.isNegative == true {
                a = a.negated
                rest = rest.negated
            }
            if case .variable(let name) = stripped(left), name == t, !right.variables.contains(t), a.constantValue?.isOne == true {
                steps.add("\(t) is already by itself", problem)
            } else if case .variable(let name) = stripped(right), name == t, !left.variables.contains(t), a.constantValue?.isOne == true {
                steps.add("Swap the two sides", MathExpr.equationRow(unknown, written(rest)))
            } else {
                let tTerms = try a.times(.letter(t))
                let moved = MathExpr.equationRow(written(tTerms), written(rest))
                if moved != problem && steps.steps.last?.math != moved {
                    steps.add("Move the \(t) terms to one side and everything else to the other", moved)
                }
                if a.termCount > 1 {
                    steps.add("Take out \(t)", MathExpr.equationRow(.multiply(.group(written(a)), unknown, implicit: true), written(rest)))
                }
            }
            let answerExpr: MathExpr
            var notes: [String] = []
            if let k = a.constantValue {
                let scale = try Num.one.divided(by: k)
                let result = rest.scaled(by: scale)
                answerExpr = written(result)
                if !k.isOne {
                    steps.add(dividingExplanation(k), MathExpr.equationRow(unknown, answerExpr))
                }
                // y = mx + b: say the slope and where it crosses the y-axis.
                if t == "y", result.letters == ["x"], result.degree(in: "x") == 1,
                   let m = result.coefficient(of: "x", power: 1).constantValue {
                    let b = result.coefficient(of: "x", power: 0).constantValue ?? .zero
                    notes.append("Slope \(m.plainText), y-intercept \(b.plainText)")
                }
            } else if let exact = dividedExactly(rest, by: a) {
                answerExpr = written(exact)
                steps.add("Divide both sides by \(written(a).row.plainText)", MathExpr.equationRow(unknown, answerExpr))
            } else {
                answerExpr = rest.isZero ? .number(.zero) : .fraction(written(rest), written(a))
                steps.add("Divide both sides by \(written(a).row.plainText)", MathExpr.equationRow(unknown, answerExpr))
            }
            let answer = MathExpr.equationRow(unknown, answerExpr)
            return MathSolution(problem: problem, steps: steps.steps, answer: answer, answerText: answer.plainText, notes: notes)
        }

        // at² + bt + c = 0 with letters in a, b and c: the quadratic formula.
        if degree == 2, !all.coefficient(of: t, power: 1).isZero {
            var a = all.coefficient(of: t, power: 2)
            var b = all.coefficient(of: t, power: 1)
            var c = all.coefficient(of: t, power: 0)
            var signed = all
            if firstCoefficient(a, order: order)?.isNegative == true {
                a = a.negated
                b = b.negated
                c = c.negated
                signed = signed.negated
            }
            let zero = MathExpr.number(.zero)
            let standard = MathExpr.equationRow(written(signed), zero)
            if standard != problem { steps.add("Move everything to one side", standard) }
            let discriminant = try b.times(b).minus(try a.times(c).scaled(by: .integer(4)))
            let twoA = a.scaled(by: .integer(2))
            steps.add("It's a quadratic in \(t): use the formula with a = \(written(a).row.plainText), b = \(written(b).row.plainText), c = \(written(c).row.plainText)",
                      MathExpr.equationRow(unknown, .fraction(.plusMinus(written(b.negated), .root(written(discriminant))), written(twoA))))
            let answerExpr: MathExpr
            if discriminant.isZero {
                if let k = twoA.constantValue {
                    answerExpr = written(b.negated.scaled(by: try Num.one.divided(by: k)))
                } else if let exact = dividedExactly(b.negated, by: twoA) {
                    answerExpr = written(exact)
                } else {
                    answerExpr = .fraction(written(b.negated), written(twoA))
                }
                steps.add("b² − 4ac = 0, so there's one answer", MathExpr.equationRow(unknown, answerExpr))
                let answer = MathExpr.equationRow(unknown, answerExpr)
                return MathSolution(problem: problem, steps: steps.steps, answer: answer, answerText: answer.plainText)
            }
            answerExpr = .fraction(.plusMinus(written(b.negated), .root(written(discriminant))), written(twoA))
            steps.add("Work out b² − 4ac = \(written(discriminant).row.plainText)", MathExpr.equationRow(unknown, answerExpr))
            let answer = MathExpr.equationRow(unknown, answerExpr)
            return MathSolution(problem: problem, steps: steps.steps, answer: answer, answerText: answer.plainText)
        }

        // a·t² = rest with no plain t: t = ±√(rest/a).
        guard degree == 2, all.coefficient(of: t, power: 1).isZero else {
            throw CalcError.syntax("To solve for \(t) here, give numbers for the other letters")
        }
        var a = all.coefficient(of: t, power: 2)
        var rest = all.coefficient(of: t, power: 0).negated
        if firstCoefficient(a, order: order)?.isNegative == true {
            a = a.negated
            rest = rest.negated
        }
        let square = MathExpr.power(unknown, .number(.integer(2)))
        let tTerms = try a.times(MPoly(terms: [[t: 2]: .one]))
        let moved = MathExpr.equationRow(written(tTerms), written(rest))
        if moved != problem && steps.steps.last?.math != moved {
            steps.add("Get the \(t)² term by itself", moved)
        }
        let inside: MathExpr
        if let k = a.constantValue {
            let scale = try Num.one.divided(by: k)
            inside = written(rest.scaled(by: scale))
        } else if let exact = dividedExactly(rest, by: a) {
            inside = written(exact)
        } else {
            inside = .fraction(written(rest), written(a))
        }
        if a.constantValue?.isOne != true {
            steps.add(a.constantValue.map { dividingExplanation($0) } ?? "Divide both sides by \(written(a).row.plainText)",
                      MathExpr.equationRow(square, inside))
        }
        let answer = unknown.row + MathRow.text(" = ±") + MathRow([.root(inside.row)])
        steps.add("Take the square root of both sides", answer)
        return MathSolution(problem: problem, steps: steps.steps, answer: answer, answerText: answer.plainText)
    }

    // MARK: Simplifying with several letters

    /// 3a + 2b − a + 4b → 2a + 6b; (a + b)² → a² + 2ab + b²; 6xy + 9x → 3x(2y + 3); x² − y² → (x − y)(x + y).
    fileprivate static func multiLetterExpression(_ e: MathExpr) throws -> MathSolution {
        let order = letterOrder([e])
        let p: MPoly
        do {
            p = try mpoly(e)
        } catch {
            // Letters in a bottom: 1/a + 1/b → (a + b)/(ab).
            let f = try cancelled(mfraction(e))
            let result: MathExpr
            if let k = f.bottom.constantValue, !k.isZero {
                let scale = try Num.one.divided(by: k)
                result = mpolyExpression(f.top.scaled(by: scale), order: order)
            } else {
                result = .fraction(mpolyExpression(f.top, order: order), mpolyExpression(f.bottom, order: order))
            }
            var steps = StepList()
            if result.row != e.row {
                steps.add("Put it over one bottom and cancel what the top and bottom share", result.row)
            }
            return MathSolution(problem: e.row, steps: steps.steps, answer: result.row, answerText: result.row.plainText)
        }
        let tidy = mpolyExpression(p, order: order)
        var steps = StepList()
        if isExpandedForm(e), let factored = factoredLetters(p, order: order) {
            if tidy.row != e.row { steps.add("Combine like terms", tidy.row) }
            for (explanation, row) in factored.steps { steps.add(explanation, row) }
            return MathSolution(problem: e.row, steps: steps.steps, answer: factored.result.row,
                                answerText: factored.result.row.plainText, notes: ["Multiplied out: \(tidy.row.plainText)"])
        }
        if tidy.row != e.row {
            steps.add(isExpandedForm(e) ? "Combine like terms" : "Expand brackets and combine like terms", tidy.row)
        }
        return MathSolution(problem: e.row, steps: steps.steps, answer: tidy.row, answerText: tidy.row.plainText)
    }

    /// Cancels the letters and whole number that every term on the top and bottom shares: 2ab/(4a) → b/2.
    private static func cancelled(_ f: MFraction) -> MFraction {
        let keys = f.top.terms.filter { !$0.value.isZero }.map(\.key) + f.bottom.terms.filter { !$0.value.isZero }.map(\.key)
        guard !keys.isEmpty else { return f }
        var shared: [String: Int] = [:]
        for name in f.top.letters.union(f.bottom.letters) {
            let least = keys.map { $0[name] ?? 0 }.min() ?? 0
            if least > 0 { shared[name] = least }
        }
        var common = 0
        for k in Array(f.top.terms.values) + Array(f.bottom.terms.values) where !k.isZero {
            guard let w = k.integer else {
                common = 1
                break
            }
            common = Rational.gcd(common, abs(w))
        }
        var divisor = max(common, 1)
        // A bottom that is one negative term: move the minus to the top.
        if f.bottom.termCount == 1, f.bottom.terms.values.first(where: { !$0.isZero })?.isNegative == true {
            divisor = -divisor
        }
        guard divisor != 1 || !shared.isEmpty else { return f }
        let m = MPoly(terms: [shared: .integer(divisor)])
        guard let top = dividedExactly(f.top, by: m), let bottom = dividedExactly(f.bottom, by: m) else { return f }
        return MFraction(top: top, bottom: bottom)
    }

    /// n as a whole number squared, if it is one.
    private static func wholeSquareRoot(_ n: Int) -> Int? {
        guard n >= 0 else { return nil }
        let r = Int(Double(n).squareRoot().rounded())
        for c in [r - 1, r, r + 1] where c >= 0 {
            if Rational.checkedMultiply(c, c) == n { return c }
        }
        return nil
    }

    /// A term that is something squared: 9x²y⁴ → 3xy².
    private static func squareRootTerm(_ k: Num, _ key: [String: Int]) -> (Num, [String: Int])? {
        guard let w = k.integer, w > 0, let root = wholeSquareRoot(w) else { return nil }
        var half: [String: Int] = [:]
        for (name, power) in key {
            guard power % 2 == 0 else { return nil }
            half[name] = power / 2
        }
        return (.integer(root), half)
    }

    /// Takes out what every term shares, then splits a difference of two squares.
    private static func factoredLetters(_ p: MPoly, order: [String]) -> (steps: [(String, MathRow)], result: MathExpr)? {
        guard p.termCount >= 2 else { return nil }
        var steps: [(String, MathRow)] = []
        var front: MathExpr? = nil
        var inside = p
        var common = 0
        for k in p.terms.values where !k.isZero {
            guard let w = k.integer else {
                common = 1
                break
            }
            common = Rational.gcd(common, abs(w))
        }
        let keys = p.terms.filter { !$0.value.isZero }.map(\.key)
        var shared: [String: Int] = [:]
        for name in p.letters {
            let least = keys.map { $0[name] ?? 0 }.min() ?? 0
            if least > 0 { shared[name] = least }
        }
        let takesNumber = common > 1 && p.totalDegree >= 2
        if takesNumber || !shared.isEmpty {
            var n = takesNumber ? common : 1
            if firstCoefficient(p, order: order)?.isNegative == true { n = -n }
            if let quotient = dividedExactly(p, by: MPoly(terms: [shared: .integer(n)])) {
                inside = quotient
                let positive = monomialTerm(.integer(abs(n)), shared, order: order)
                let taken: MathExpr = n < 0 ? .negate(positive) : positive
                front = taken
                let row = MathExpr.multiply(taken, .group(mpolyExpression(inside, order: order)), implicit: true).row
                steps.append(("Take out the common factor \(taken.row.plainText)", row))
            }
        }
        var brackets: [MathExpr] = [.group(mpolyExpression(inside, order: order))]
        let entries = inside.terms.filter { !$0.value.isZero }
        if entries.count == 2,
           let positive = entries.first(where: { !$0.value.isNegative }),
           let negative = entries.first(where: { $0.value.isNegative }),
           let a = squareRootTerm(positive.value, positive.key),
           let b = squareRootTerm(negative.value.negated, negative.key) {
            let aExpr = monomialTerm(a.0, a.1, order: order)
            let bExpr = monomialTerm(b.0, b.1, order: order)
            brackets = [.group(.subtract(aExpr, bExpr)), .group(.add(aExpr, bExpr))]
            var display: MathExpr? = front
            for bracket in brackets { display = display.map { MathExpr.multiply($0, bracket, implicit: true) } ?? bracket }
            if let display {
                steps.append(("Difference of two squares: a² − b² = (a − b)(a + b)", display.row))
            }
        }
        guard !steps.isEmpty else { return nil }
        var result: MathExpr? = front
        for bracket in brackets { result = result.map { MathExpr.multiply($0, bracket, implicit: true) } ?? bracket }
        guard let result else { return nil }
        return (steps, result)
    }

    // MARK: Three equations, three unknowns

    private static func matrixRank(_ matrix: [[Double]]) -> Int {
        var a = matrix
        var rank = 0
        let columns = a.first?.count ?? 0
        for column in 0..<columns where rank < a.count {
            let candidates = Array(rank..<a.count)
            guard let pivot = candidates.max(by: { abs(a[$0][column]) < abs(a[$1][column]) }),
                  abs(a[pivot][column]) > 1e-9 else { continue }
            a.swapAt(rank, pivot)
            for i in 0..<a.count where i != rank {
                let factor = a[i][column] / a[rank][column]
                for j in 0..<columns { a[i][j] -= factor * a[rank][j] }
            }
            rank += 1
        }
        return rank
    }

    private static func system3(_ equations: [(left: MathExpr, right: MathExpr)], forms: [Linear]) throws -> MathSolution {
        let names = Set(forms.flatMap { $0.terms.filter { !$0.value.isZero }.map(\.key) }).sorted()
        guard names.count == 3 else {
            throw CalcError.syntax(names.count < 3 ? "Three equations need three letters, like x, y and z"
                                                   : "Use just three letters, like x, y and z")
        }
        func written(_ row: [Num]) -> MathRow {
            let parts: [(Num, String?)] = [(row[0], names[0]), (row[1], names[1]), (row[2], names[2])]
            return MathExpr.equationRow(linearExpression(parts), .number(row[3]))
        }
        func listed(_ rows: [MathRow]) -> MathRow {
            rows.dropFirst().reduce(rows[0]) { $0 + MathRow.text(",   ") + $1 }
        }
        let problem = listed(equations.map { MathExpr.equationRow($0.left, $0.right) })
        let rows: [[Num]] = forms.map { f in
            [f.coefficient(names[0]), f.coefficient(names[1]), f.coefficient(names[2]), f.constant.negated]
        }
        var steps = StepList()
        let tidy = listed(rows.map(written))
        if tidy != problem { steps.add("Write each in the form a\(names[0]) + b\(names[1]) + c\(names[2]) = d", tidy) }

        let m = rows.map { $0.map(\.double) }
        let minor0 = m[1][1] * m[2][2] - m[1][2] * m[2][1]
        let minor1 = m[1][0] * m[2][2] - m[1][2] * m[2][0]
        let minor2 = m[1][0] * m[2][1] - m[1][1] * m[2][0]
        let determinant = m[0][0] * minor0 - m[0][1] * minor1 + m[0][2] * minor2
        if abs(determinant) < 1e-9 {
            let none = matrixRank(m.map { Array($0.prefix(3)) }) < matrixRank(m)
            let text = none ? "No solution" : "Infinitely many solutions"
            steps.add(none ? "The equations contradict each other, so nothing works"
                           : "The equations overlap, so there are endless answers", MathRow.text(text))
            return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(text), answerText: text)
        }

        // Whole numbers with nothing left to divide out, first number positive.
        func tidyRow(_ row: [Num]) -> [Num] {
            var common = 0
            for k in row {
                guard let w = k.integer else { return row }
                common = Rational.gcd(common, abs(w))
            }
            if row.first(where: { !$0.isZero })?.isNegative == true { common = -common }
            guard common != 0, common != 1, let scale = Rational(1, common) else { return row }
            return row.map { $0.times(.exact(scale)) }
        }
        // a·(this row) − b·(the pivot row) cancels the column.
        func eliminate(_ row: [Num], with pivot: [Num], column: Int) -> [Num] {
            let a = pivot[column]
            let b = row[column]
            return tidyRow((0..<4).map { row[$0].times(a).minus(pivot[$0].times(b)) })
        }
        func combination(_ i: Int, _ a: Num, _ p: Int, _ b: Num) -> String {
            let first = a.isOne ? "equation \(i + 1)" : "\(a.plainText) × equation \(i + 1)"
            let size = b.isNegative ? b.negated : b
            let second = size.isOne ? "equation \(p + 1)" : "\(size.plainText) × equation \(p + 1)"
            return "\(first) \(b.isNegative ? "plus" : "minus") \(second)"
        }
        func smallest(_ list: [[Num]], _ indices: [Int], column: Int) -> Int? {
            indices.filter { !list[$0][column].isZero }.min { abs(list[$0][column].double) < abs(list[$1][column].double) }
        }

        // 1. Cancel the first letter, using the equation with the simplest number in front of it.
        guard let p1 = smallest(rows, [0, 1, 2], column: 0) else { throw CalcError.syntax("Those equations are too tricky for me") }
        var pair: [[Num]] = []
        for i in [0, 1, 2] where i != p1 {
            if rows[i][0].isZero {
                pair.append(rows[i])
                continue
            }
            let new = eliminate(rows[i], with: rows[p1], column: 0)
            pair.append(new)
            steps.add("Cancel \(names[0]): take \(combination(i, rows[p1][0], p1, rows[i][0]))", written(new))
        }
        // 2. Cancel the second letter from those two.
        guard let q = smallest(pair, [0, 1], column: 1) else { throw CalcError.syntax("Those equations are too tricky for me") }
        let other = 1 - q
        var last = pair[other]
        if !pair[other][1].isZero {
            last = eliminate(pair[other], with: pair[q], column: 1)
            steps.add("Cancel \(names[1]) from those two the same way", written(last))
        }
        guard !last[2].isZero else { throw CalcError.syntax("Those equations are too tricky for me") }
        let z = try last[3].divided(by: last[2])
        if !last[2].isOne {
            steps.add("Divide both sides by \(last[2].plainText)", MathExpr.equationRow(.variable(names[2]), .number(z)))
        }
        // 3. Work back up.
        let rowQ = pair[q]
        let restQ = rowQ[3].minus(rowQ[2].times(z))
        let y = try restQ.divided(by: rowQ[1])
        steps.add("Put \(names[2]) = \(z.plainText) into \(written(rowQ).plainText)",
                  MathExpr.equationRow(linearExpression([(rowQ[1], names[1])]), .number(restQ)))
        if !rowQ[1].isOne {
            steps.add("Divide both sides by \(rowQ[1].plainText)", MathExpr.equationRow(.variable(names[1]), .number(y)))
        }
        let rowP = rows[p1]
        let restP = rowP[3].minus(rowP[1].times(y)).minus(rowP[2].times(z))
        let x = try restP.divided(by: rowP[0])
        steps.add("Put \(names[1]) = \(y.plainText) and \(names[2]) = \(z.plainText) into equation \(p1 + 1)",
                  MathExpr.equationRow(linearExpression([(rowP[0], names[0])]), .number(restP)))
        if !rowP[0].isOne {
            steps.add("Divide both sides by \(rowP[0].plainText)", MathExpr.equationRow(.variable(names[0]), .number(x)))
        }
        let answer = MathExpr.equationRow(.variable(names[0]), .number(x)) + MathRow.text(", ")
            + MathExpr.equationRow(.variable(names[1]), .number(y)) + MathRow.text(", ")
            + MathExpr.equationRow(.variable(names[2]), .number(z))
        steps.add("Check: these work in all three equations ✓", answer)
        return MathSolution(problem: problem, steps: steps.steps, answer: answer, answerText: answer.plainText,
                            value: x.double, number: x)
    }

    // MARK: Two equations with curves: substitute one into the other

    /// y = x² and y = x + 2 → x = −1, y = 1 or x = 2, y = 4.
    fileprivate static func substitutionSystem(_ equations: [(left: MathExpr, right: MathExpr)]) throws -> MathSolution {
        let names = equations.reduce(Set<String>()) { $0.union($1.left.variables).union($1.right.variables) }.sorted()
        guard names.count == 2 else {
            throw CalcError.syntax(names.count < 2 ? "Two equations need two letters, like x and y" : "Use just two letters, like x and y")
        }
        let problem = MathExpr.equationRow(equations[0].left, equations[0].right) + MathRow.text("   and   ")
            + MathExpr.equationRow(equations[1].left, equations[1].right)

        // Pick an equation that already gives one letter (y = x + 2), simplest first;
        // otherwise one where a letter can be got by itself (x + y = 7 → y = 7 − x).
        var best: (index: Int, letter: String, value: MathExpr, size: Int)? = nil
        for (i, equation) in equations.enumerated() {
            for (side, other) in [(equation.left, equation.right), (equation.right, equation.left)] {
                guard case .variable(let letter) = stripped(side), !other.variables.contains(letter) else { continue }
                let size = (try? mpoly(other))?.totalDegree ?? 99
                if best == nil || size < best!.size { best = (i, letter, stripped(other), size) }
            }
        }
        if best == nil {
            search: for (i, equation) in equations.enumerated() {
                guard let all = try? mpoly(equation.left).minus(mpoly(equation.right)) else { continue }
                for letter in names.reversed() where all.degree(in: letter) == 1 {
                    guard let k = all.coefficient(of: letter, power: 1).constantValue, !k.isZero,
                          let scale = try? Num.integer(-1).divided(by: k) else { continue }
                    let value = all.coefficient(of: letter, power: 0).scaled(by: scale)
                    best = (i, letter, mpolyExpression(value, order: names), 0)
                    break search
                }
            }
        }
        guard let pick = best else { throw CalcError.syntax("Get one letter by itself first, like y = x + 2") }
        guard let remaining = names.first(where: { $0 != pick.letter }) else { throw CalcError.syntax("Use two letters, like x and y") }

        var steps = StepList()
        let chosen = equations[pick.index]
        let solvedRow = MathExpr.equationRow(.variable(pick.letter), pick.value)
        if solvedRow != MathExpr.equationRow(chosen.left, chosen.right) {
            steps.add("Get \(pick.letter) by itself in equation \(pick.index + 1)", solvedRow)
        }
        let other = equations[1 - pick.index]
        let replacement = pick.value.precedence <= 3 ? MathExpr.group(pick.value) : pick.value
        let newLeft = stripped(replacing(other.left, part: .variable(pick.letter), with: replacement))
        let newRight = stripped(replacing(other.right, part: .variable(pick.letter), with: replacement))
        steps.add("Put that in place of \(pick.letter) in the other equation", MathExpr.equationRow(newLeft, newRight))
        let sub = try solveEquation(newLeft, newRight)
        for step in sub.steps where !step.explanation.hasPrefix("Check") { steps.add(step.explanation, step.math) }
        if sub.answerText == "Every number works" {
            let text = "Infinitely many solutions"
            return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(text), answerText: text)
        }
        guard let values = rootValues(sub, variable: remaining) else { throw CalcError.syntax("That's too tricky for me") }
        guard !values.isEmpty else {
            return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text("No solution"), answerText: "No solution")
        }
        var answer = MathRow()
        for (index, value) in values.sorted(by: { $0.double < $1.double }).enumerated() {
            let found = try evaluate(pick.value, x: value)
            steps.add("When \(remaining) = \(value.plainText): \(pick.letter) = \(found.plainText)",
                      MathExpr.equationRow(.variable(pick.letter), .number(found)))
            let pairs = remaining == names[0] ? [(remaining, value), (pick.letter, found)] : [(pick.letter, found), (remaining, value)]
            if index > 0 { answer = answer + MathRow.text(" or ") }
            answer = answer + MathExpr.equationRow(.variable(pairs[0].0), .number(pairs[0].1)) + MathRow.text(", ")
                + MathExpr.equationRow(.variable(pairs[1].0), .number(pairs[1].1))
        }
        return MathSolution(problem: problem, steps: steps.steps, answer: answer, answerText: answer.plainText)
    }
}

// MARK: - Problems in words: points and lines, f(x), "when x = 4", the vertex, completing the square

extension MathSolver {

    /// Problems that say what they want: the line through two points, the midpoint, f(4),
    /// "2x + 3 when x = 4", the vertex, completing the square, the zeros, the slope of a line.
    fileprivate static func request(_ text: String) throws -> MathSolution? {
        // Quiz questions: smallest root, x-intercepts as points, axis of symmetry from a vertex, y-intercept of a curve.
        if let found = try quizRequest(text) { return found }
        if let found = try piecewiseRequest(text) { return found }
        // {(1, 2), (3, 4)}: the inverse, domain or range. f(x) and g(x): inverses and f(g(x)).
        if let found = try relationRequest(text) { return found }
        if let found = try functionsRequest(text) { return found }
        if let found = try pointsRequest(text) { return found }
        // "zeros of f(x) = …" and "slope of f(x) = …" before f(x) on its own.
        if let found = try quadraticRequest(text) { return found }
        if let found = try lineFeatureRequest(text) { return found }
        if let found = try functionNotation(text) { return found }
        if let found = try evaluateWhen(text) { return found }
        return nil
    }

    private static func has(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// A plain number written in the problem: 3, −2, 1/2, 0.5.
    private static func plainNumber(_ text: String) -> Num? {
        guard let e = try? MathParser.parse(text), e.variables.isEmpty, let value = try? evaluate(e) else { return nil }
        return value
    }

    /// Points written like (1, 2) or (−3, 1/2). Nil when something in brackets with a comma isn't a point.
    private static func points(in text: String) -> [(x: Num, y: Num)]? {
        guard let regex = try? NSRegularExpression(pattern: #"\(\s*([^(),]+?)\s*,\s*([^(),]+?)\s*\)"#) else { return nil }
        var found: [(x: Num, y: Num)] = []
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let xRange = Range(match.range(at: 1), in: text), let yRange = Range(match.range(at: 2), in: text),
                  let x = plainNumber(String(text[xRange])), let y = plainNumber(String(text[yRange])) else { return nil }
            found.append((x, y))
        }
        return found
    }

    static func pointRow(_ x: Num, _ y: Num) -> MathRow {
        MathRow.text("(") + MathExpr.number(x).row + MathRow.text(", ") + MathExpr.number(y).row + MathRow.text(")")
    }

    /// e + k, written e − 3 for a negative k, and just e for 0.
    private static func plusNumber(_ e: MathExpr, _ k: Num) -> MathExpr {
        k.isZero ? e : .add(e, .number(k))
    }

    // MARK: Points and lines

    private static func pointsRequest(_ text: String) throws -> MathSolution? {
        if let line = slopeAndIntercept(text) { return line }
        guard let found = points(in: text), !found.isEmpty else { return nil }
        let words = replacingMatches(of: #"\([^()]*\)"#, in: text, with: " ")
        if found.count == 2 {
            let p = found[0]
            let q = found[1]
            if has(#"\b(?:mid\s*-?\s*point|middle|halfway)\b"#, words) { return try midpoint(p, q) }
            if has(#"\b(?:distance|length|how\s+far|far\s+apart|how\s+long)\b"#, words) { return try distance(p, q) }
            if has(#"\b(?:slope|gradient|rate\s+of\s+change)\b"#, words) && !has(#"\b(?:line|equation)\b"#, words) {
                return try slope(p, q)
            }
            return try lineThrough(p, q)
        }
        guard found.count == 1 else { return nil }
        let p = found[0]
        if has(#"\b(?:parallel|perpendicular)\b"#, words) { return try parallelLine(text, through: p) }
        if let g = groups(#"(?:\bslope|\bgradient|\bm)\s*(?:of|=|:)?\s*([−-]?\s*\d+(?:\.\d+)?(?:\s*/\s*\d+)?)"#, words),
           let m = plainNumber(g[0]) {
            return try pointSlope(m, through: p)
        }
        return nil
    }

    /// "slope 2 and y-intercept −3" → y = 2x − 3.
    private static func slopeAndIntercept(_ text: String) -> MathSolution? {
        let number = #"([−-]?\s*\d+(?:\.\d+)?(?:\s*/\s*\d+)?)"#
        guard let s = groups(#"(?:\bslope|\bgradient)\s*(?:of|=|:)?\s*"# + number, text),
              let i = groups(#"\by\s*-?\s*intercept\s*(?:of|=|:|at)?\s*"# + number, text),
              let m = plainNumber(s[0]), let b = plainNumber(i[0]) else { return nil }
        var steps = StepList()
        let line = MathExpr.equationRow(.variable("y"), Poly(b, m).expression("x"))
        steps.add("Put m = \(m.plainText) and b = \(b.plainText) into y = mx + b", line)
        return MathSolution(problem: MathRow.text("Slope \(m.plainText), y-intercept \(b.plainText)"), steps: steps.steps,
                            answer: line, answerText: line.plainText)
    }

    private static func midpoint(_ p: (x: Num, y: Num), _ q: (x: Num, y: Num)) throws -> MathSolution {
        let problem = MathRow.text("Midpoint of ") + pointRow(p.x, p.y) + MathRow.text(" and ") + pointRow(q.x, q.y)
        let two = MathExpr.number(.integer(2))
        let mx = try p.x.plus(q.x).divided(by: .integer(2))
        let my = try p.y.plus(q.y).divided(by: .integer(2))
        var steps = StepList()
        steps.add("Average the x's and average the y's",
                  MathRow.text("(") + MathExpr.fraction(.add(.number(p.x), .number(q.x)), two).row + MathRow.text(", ")
                    + MathExpr.fraction(.add(.number(p.y), .number(q.y)), two).row + MathRow.text(")"))
        let answer = pointRow(mx, my)
        steps.add("Work it out", answer)
        return MathSolution(problem: problem, steps: steps.steps, answer: answer, answerText: answer.plainText)
    }

    private static func distance(_ p: (x: Num, y: Num), _ q: (x: Num, y: Num)) throws -> MathSolution {
        let problem = MathRow.text("Distance from ") + pointRow(p.x, p.y) + MathRow.text(" to ") + pointRow(q.x, q.y)
        let two = MathExpr.number(.integer(2))
        let d = MathRow.text("d = ")
        let dx = q.x.minus(p.x)
        let dy = q.y.minus(p.y)
        var steps = StepList()
        let formula = MathExpr.root(.add(.power(.group(.subtract(.number(q.x), .number(p.x))), two),
                                         .power(.group(.subtract(.number(q.y), .number(p.y))), two)))
        steps.add("Distance formula: d = √((x₂ − x₁)² + (y₂ − y₁)²)", d + formula.row)
        steps.add("Subtract", d + MathExpr.root(.add(.power(.number(dx), two), .power(.number(dy), two))).row)
        let total = dx.times(dx).plus(dy.times(dy))
        steps.add("Square and add", d + MathExpr.root(.number(total)).row)
        let value = try total.squareRoot()
        var answer = d + MathExpr.number(value).row
        var extra: [String] = []
        if value.rational == nil {
            if let n = total.integer, let simple = simplifiedRoot(n), simple.inside > 1 {
                answer = d + (simple.outside == 1 ? MathRow() : MathRow.text("\(simple.outside)"))
                    + MathRow([.root(MathRow.text("\(simple.inside)"))])
                if simple.outside > 1 {
                    steps.add("Simplify the square root: √\(n) = \(simple.outside)√\(simple.inside)", answer)
                }
                extra.append("d ≈ \(NumberFormat.approximate(value.double))")
            } else {
                answer = MathRow.text("d ≈ ") + MathExpr.number(value).row
            }
        }
        if steps.steps.last?.math != answer { steps.add("Take the square root", answer) }
        return MathSolution(problem: problem, steps: steps.steps, answer: answer, answerText: answer.plainText,
                            notes: extra, value: value.double, number: value.rational != nil ? value : nil)
    }

    private static func slope(_ p: (x: Num, y: Num), _ q: (x: Num, y: Num)) throws -> MathSolution {
        let problem = MathRow.text("Slope through ") + pointRow(p.x, p.y) + MathRow.text(" and ") + pointRow(q.x, q.y)
        let m = MathRow.text("m = ")
        var steps = StepList()
        let rise = q.y.minus(p.y)
        let run = q.x.minus(p.x)
        steps.add("Slope = rise over run: m = (y₂ − y₁)/(x₂ − x₁)",
                  m + MathExpr.fraction(.subtract(.number(q.y), .number(p.y)), .subtract(.number(q.x), .number(p.x))).row)
        guard !run.isZero else {
            steps.add("The bottom is 0: the line goes straight up and down", MathRow.text("x = \(p.x.plainText)"))
            let text = "Undefined (vertical line)"
            return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(text), answerText: text,
                                notes: ["The line is x = \(p.x.plainText)"])
        }
        let value = try rise.divided(by: run)
        let fractionRow = m + MathExpr.fraction(.number(rise), .number(run)).row
        steps.add("Work out the top and the bottom", fractionRow)
        let answer = m + MathExpr.number(value).row
        if answer != fractionRow { steps.add("Simplify", answer) }
        return MathSolution(problem: problem, steps: steps.steps, answer: answer, answerText: answer.plainText,
                            notes: notes(for: value), value: value.double, number: value)
    }

    private static func lineThrough(_ p: (x: Num, y: Num), _ q: (x: Num, y: Num)) throws -> MathSolution {
        let problem = MathRow.text("Line through ") + pointRow(p.x, p.y) + MathRow.text(" and ") + pointRow(q.x, q.y)
        var steps = StepList()
        let run = q.x.minus(p.x)
        guard !run.isZero else {
            let answer = MathExpr.equationRow(.variable("x"), .number(p.x))
            steps.add("Both points have x = \(p.x.plainText), so the line goes straight up and down", answer)
            return MathSolution(problem: problem, steps: steps.steps, answer: answer, answerText: answer.plainText,
                                notes: ["The slope is undefined"])
        }
        let m = try q.y.minus(p.y).divided(by: run)
        steps.add("Find the slope: m = (y₂ − y₁)/(x₂ − x₁)",
                  MathRow.text("m = ")
                    + MathExpr.fraction(.subtract(.number(q.y), .number(p.y)), .subtract(.number(q.x), .number(p.x))).row
                    + MathRow.text(" = ") + MathExpr.number(m).row)
        return finishLine(slope: m, through: p, problem: problem, steps: steps)
    }

    /// With the slope and one point: find b in y = mx + b, then write the line.
    private static func finishLine(slope m: Num, through p: (x: Num, y: Num), problem: MathRow,
                                   steps: StepList) -> MathSolution {
        var steps = steps
        let b = p.y.minus(m.times(p.x))
        steps.add("Put the point \(pointRow(p.x, p.y).plainText) into y = mx + b",
                  MathExpr.equationRow(.number(p.y), .add(.multiply(.number(m), .number(p.x), implicit: false), .variable("b"))))
        steps.add("Solve for b", MathExpr.equationRow(.variable("b"), .number(b)))
        let answer = MathExpr.equationRow(.variable("y"), Poly(b, m).expression("x"))
        steps.add("Write the line: y = mx + b", answer)
        // Point-slope form: y − y₁ = m(x − x₁)
        let left = Poly(p.y.negated, .one).expression("y")
        let inside = Poly(p.x.negated, .one).expression("x")
        let right: MathExpr
        if m.isZero {
            right = .number(.zero)
        } else if p.x.isZero {
            right = Poly(.zero, m).expression("x")
        } else if m.isOne {
            right = inside
        } else if m.integer == -1 {
            right = .negate(.group(inside))
        } else {
            right = .multiply(.number(m), .group(inside), implicit: true)
        }
        let pointSlopeForm = MathExpr.equationRow(left, right).plainText
        return MathSolution(problem: problem, steps: steps.steps, answer: answer, answerText: answer.plainText,
                            notes: ["Slope \(m.plainText), y-intercept \(b.plainText)", "Point-slope form: \(pointSlopeForm)"])
    }

    private static func pointSlope(_ m: Num, through p: (x: Num, y: Num)) throws -> MathSolution {
        let problem = MathRow.text("Line with slope \(m.plainText) through ") + pointRow(p.x, p.y)
        return finishLine(slope: m, through: p, problem: problem, steps: StepList())
    }

    /// "line parallel to y = 2x + 1 through (2, 3)", "perpendicular to 2x + 3y = 6 through (1, 1)".
    private static func parallelLine(_ text: String, through p: (x: Num, y: Num)) throws -> MathSolution? {
        let pattern = #"(parallel|perpendicular)\s+to\s+(?:the\s+line\s+)?([^()]*?=[^()]*?)\s*(?:,|\bthrough\b|\bpassing\b|\bpasses\b|\bthat\b|\bwhich\b|\bat\b|\band\b|\bcontaining\b|\bgoing\b|$)"#
        guard let g = groups(pattern, text) else { return nil }
        let perpendicular = g[0].lowercased() == "perpendicular"
        let sides = g[1].split(separator: "=", omittingEmptySubsequences: false).map(String.init)
        guard sides.count == 2 else { return nil }
        let left = try MathParser.parse(sides[0])
        let right = try MathParser.parse(sides[1])
        let all = try mpoly(left).minus(mpoly(right))
        guard all.letters.isSubset(of: ["x", "y"]), all.totalDegree == 1,
              let a = all.coefficient(of: "y", power: 1).constantValue,
              let bx = all.coefficient(of: "x", power: 1).constantValue else {
            throw CalcError.syntax("Give the line like y = 2x + 1")
        }
        let given = MathExpr.equationRow(left, right)
        let problem = MathRow.text(perpendicular ? "Line perpendicular to " : "Line parallel to ") + given
            + MathRow.text(" through ") + pointRow(p.x, p.y)
        var steps = StepList()
        if a.isZero {
            // The given line is x = c, straight up and down.
            let answer: MathRow
            if perpendicular {
                answer = MathExpr.equationRow(.variable("y"), .number(p.y))
                steps.add("\(given.plainText) goes straight up and down, so a perpendicular line is flat", answer)
            } else {
                answer = MathExpr.equationRow(.variable("x"), .number(p.x))
                steps.add("\(given.plainText) goes straight up and down, so the parallel line does too", answer)
            }
            return MathSolution(problem: problem, steps: steps.steps, answer: answer, answerText: answer.plainText)
        }
        let m = try bx.negated.divided(by: a)
        let c = try (all.terms[[:]] ?? .zero).negated.divided(by: a)
        let slopeForm = MathExpr.equationRow(.variable("y"), Poly(c, m).expression("x"))
        if slopeForm != given { steps.add("Get y by itself: the slope is the number in front of x", slopeForm) }
        steps.add("The slope of that line", MathRow.text("m = ") + MathExpr.number(m).row)
        let newSlope: Num
        if perpendicular {
            guard !m.isZero else {
                let answer = MathExpr.equationRow(.variable("x"), .number(p.x))
                steps.add("That line is flat, so a perpendicular line goes straight up and down", answer)
                return MathSolution(problem: problem, steps: steps.steps, answer: answer, answerText: answer.plainText)
            }
            newSlope = try Num.integer(-1).divided(by: m)
            steps.add("Perpendicular slopes multiply to −1: flip it and change the sign",
                      MathRow.text("m = ") + MathExpr.number(newSlope).row)
        } else {
            newSlope = m
            steps.add("Parallel lines have the same slope", MathRow.text("m = ") + MathExpr.number(newSlope).row)
        }
        return finishLine(slope: newSlope, through: p, problem: problem, steps: steps)
    }

    /// "slope of 2x + 3y = 6", "y-intercept of y = 2x − 4", "x-intercept of …", "intercepts of …".
    private static func lineFeatureRequest(_ text: String) throws -> MathSolution? {
        let pattern = #"^(?:the\s+)?(slope|gradient|y\s*-?\s*intercepts?|x\s*-?\s*intercepts?|intercepts)\s+(?:of\s+)?(?:the\s+line\s+|the\s+graph\s+(?:of\s+)?)?(.+=.+)$"#
        guard let g = groups(pattern, text) else { return nil }
        let what = g[0].lowercased().replacingOccurrences(of: " ", with: "")
        // f(x) = 2x + 3 is the line y = 2x + 3.
        let line = replacingMatches(of: #"^\s*[a-z]\s*\(\s*x\s*\)\s*="#, in: g[1], with: "y =")
        let sides = line.split(separator: "=", omittingEmptySubsequences: false).map(String.init)
        guard sides.count == 2 else { return nil }
        let left = try MathParser.parse(sides[0])
        let right = try MathParser.parse(sides[1])
        let all = try mpoly(left).minus(mpoly(right))
        guard all.letters.isSubset(of: ["x", "y"]), all.totalDegree == 1,
              let a = all.coefficient(of: "y", power: 1).constantValue,
              let bx = all.coefficient(of: "x", power: 1).constantValue else {
            throw CalcError.syntax("That needs a straight line, like y = 2x + 1")
        }
        let constant = all.terms[[:]] ?? .zero
        let given = MathExpr.equationRow(left, right)
        var steps = StepList()
        if what.hasPrefix("slope") || what.hasPrefix("gradient") {
            let problem = MathRow.text("Slope of ") + given
            guard !a.isZero else {
                let text = "Undefined (vertical line)"
                steps.add("There's no y, so the line goes straight up and down", given)
                return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(text), answerText: text)
            }
            let m = try bx.negated.divided(by: a)
            let c = try constant.negated.divided(by: a)
            let slopeForm = MathExpr.equationRow(.variable("y"), Poly(c, m).expression("x"))
            if slopeForm != given { steps.add("Get y by itself", slopeForm) }
            let answer = MathRow.text("m = ") + MathExpr.number(m).row
            steps.add("The slope is the number in front of x", answer)
            return MathSolution(problem: problem, steps: steps.steps, answer: answer, answerText: answer.plainText,
                                notes: ["y-intercept \(c.plainText)"], value: m.double, number: m)
        }
        var found: [(String, MathRow)] = []
        if what.hasPrefix("x") || what.hasPrefix("intercepts") {
            if bx.isZero {
                steps.add("There's no x, so the line is flat and doesn't cross the x-axis (unless it is the x-axis)", given)
                found.append(("x-intercept", MathRow.text("none")))
            } else {
                let xi = try constant.negated.divided(by: bx)
                steps.add("The x-intercept is where y = 0: put y = 0 and solve for x",
                          MathExpr.equationRow(.variable("x"), .number(xi)))
                found.append(("x-intercept", pointRow(xi, .zero)))
            }
        }
        if what.hasPrefix("y") || what.hasPrefix("intercepts") {
            if a.isZero {
                steps.add("There's no y, so the line goes straight up and down and doesn't cross the y-axis (unless it is the y-axis)", given)
                found.append(("y-intercept", MathRow.text("none")))
            } else {
                let yi = try constant.negated.divided(by: a)
                steps.add("The y-intercept is where x = 0: put x = 0 and solve for y",
                          MathExpr.equationRow(.variable("y"), .number(yi)))
                found.append(("y-intercept", pointRow(.zero, yi)))
            }
        }
        var answer = MathRow()
        for (index, item) in found.enumerated() {
            if index > 0 { answer = answer + MathRow.text(",  ") }
            answer = answer + (found.count > 1 ? MathRow.text(item.0 + " ") : MathRow()) + item.1
        }
        let label = found.count > 1 ? "Intercepts of " : (found.first?.0 ?? "Intercept") + " of "
        return MathSolution(problem: MathRow.text(label) + given, steps: steps.steps, answer: answer,
                            answerText: answer.plainText)
    }

    // MARK: f(x) and "when x = 4"

    /// f(x) = 2x + 3 with f(4) → f(4) = 11; with f(x) = 11 → x = 4; on its own → f(x) tidied or factored.
    private static func functionNotation(_ text: String) throws -> MathSolution? {
        let pattern = #"\b([fgh])\s*\(\s*([a-z])\s*\)\s*=\s*([^,;=]+?)\s*(?=[,;]|\.\s|\band\b|\bfind\b|\bwhen\b|\bif\b|\bat\b|$)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, options: [], range: NSRange(text.startIndex..., in: text)),
              let whole = Range(match.range, in: text), let nameRange = Range(match.range(at: 1), in: text),
              let letterRange = Range(match.range(at: 2), in: text), let bodyRange = Range(match.range(at: 3), in: text)
        else { return nil }
        let name = String(text[nameRange]).lowercased()
        let v = String(text[letterRange]).lowercased()
        let body = try MathParser.parse(String(text[bodyRange]))
        let others = text.replacingCharacters(in: whole, with: " ")
        let defined = MathRow.text("\(name)(\(v)) = ") + body.row
        var steps = StepList()

        // f(x) = 11 or f(a) = 11: solve for the letter.
        if let g = groups(#"\b\#(name)\s*\(\s*([a-z])\s*\)\s*=\s*([^,;=]+?)\s*$"#, others) {
            let letter = g[0].lowercased()
            let target = try MathParser.parse(g[1])
            let left = letter == v ? body : replacing(body, part: .variable(v), with: .variable(letter))
            steps.add("Set \(name)(\(letter)) equal to \(target.row.plainText)", MathExpr.equationRow(left, target))
            let sub = try solveEquation(left, target)
            for step in sub.steps { steps.add(step.explanation, step.math) }
            return MathSolution(problem: defined + MathRow.text(",  \(name)(\(letter)) = ") + target.row, steps: steps.steps,
                                answer: sub.answer, answerText: sub.answerText, notes: sub.notes,
                                value: sub.value, number: sub.number)
        }
        // f(4), f(−1), f(a + 1), or "when x = 4".
        var argumentText = groups(#"\b\#(name)\s*\(\s*([^()]+?)\s*\)"#, others)?.first
        if argumentText == nil { argumentText = groups(#"\b\#(v)\s*=\s*([^,;=]+?)\s*$"#, others)?.first }
        if let argumentText {
            let argument = try MathParser.parse(argumentText)
            let call = MathRow.text("\(name)(") + argument.row + MathRow.text(")")
            let filled: MathExpr
            if argument.variables.isEmpty {
                let value = try evaluate(argument)
                filled = substitute(body, variable: v, with: value)
                steps.add("Put \(value.plainText) in place of \(v)", call + MathRow.text(" = ") + filled.row)
            } else {
                filled = replacing(body, part: .variable(v), with: argument.precedence <= 5 ? .group(argument) : argument)
                steps.add("Put \(argument.row.plainText) in place of \(v)", call + MathRow.text(" = ") + filled.row)
            }
            let result = try (filled.variables.isEmpty ? calculate(filled) : solveExpression(filled))
            for step in result.steps { steps.add(step.explanation, call + MathRow.text(" = ") + step.math) }
            let answer = call + MathRow.text(" = ") + result.answer
            return MathSolution(problem: defined + MathRow.text(",  ") + call, steps: steps.steps, answer: answer,
                                answerText: answer.plainText, notes: result.notes, value: result.value, number: result.number)
        }
        // Just the function: tidy it up.
        let result = try solveExpression(body)
        let front = MathRow.text("\(name)(\(v)) = ")
        for step in result.steps { steps.add(step.explanation, front + step.math) }
        let answer = front + result.answer
        var notes = result.notes
        if let inverse = try? inverseFunction(name: name, letter: v, body: body), !inverse.answerText.contains("±") {
            notes.append("Inverse: " + inverse.answerText)
        }
        return MathSolution(problem: defined, steps: steps.steps, answer: answer, answerText: answer.plainText,
                            notes: notes)
    }

    /// "2x + 3 when x = 4", "x² + y² where x = 3 and y = 4", "2x + 3, x = 4", "x + y = 10 where y = 2x".
    private static func evaluateWhen(_ text: String) throws -> MathSolution? {
        let keyword = #"^(.+?)\s*(?:\bwhen\b|\bif\b|\bwhere\b|\bat\b|\bwith\b|\bfor\b|\bgiven(?:\s+that)?\b|\bsubstituting\b|\bsubstitute\b|\bputting\b|\bletting\b|\blet\b)\s*([a-z]\s*=.+)$"#
        let comma = #"^([^=]+?)\s*[,;]\s*([a-z]\s*=[^=]+(?:[,;]\s*[a-z]\s*=[^=]+)*)$"#
        guard let g = groups(keyword, text) ?? groups(comma, text) else { return nil }
        // "r = ∛(V/π), find r when V = 500": drop the question in the middle.
        let head = groups(#"^(.+?)\s*[,;.]?\s*(?:and\s+)?(?:find|what\s+is|what's|calculate|work\s+out|evaluate|solve\s+for|get)\s+(?:the\s+value\s+of\s+)?[a-z]\s*$"#, g[0])?.first ?? g[0]
        var assignments: [(letter: String, value: MathExpr)] = []
        for piece in replacingMatches(of: #"\s*(?:,|;|\band\b)\s*"#, in: g[1], with: "\u{1}").split(separator: "\u{1}") {
            let parts = piece.split(separator: "=", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, parts[0].count == 1, let letter = parts[0].first, letter.isLetter,
                  let value = try? MathParser.parse(parts[1]) else { return nil }
            assignments.append((String(letter).lowercased(), value))
        }
        let sides = head.split(separator: "=", omittingEmptySubsequences: false).map(String.init)
        guard !assignments.isEmpty, sides.count <= 2, let first = try? MathParser.parse(sides[0]) else { return nil }
        var second: MathExpr? = nil
        if sides.count == 2 {
            guard let parsed = try? MathParser.parse(sides[1]) else { return nil }
            second = parsed
        }
        let letters = first.variables.union(second?.variables ?? [])
        guard assignments.contains(where: { letters.contains($0.letter) }) else { return nil }

        func filled(_ e: MathExpr) throws -> MathExpr {
            var result = e
            for (letter, value) in assignments {
                if value.variables.isEmpty {
                    let number = try evaluate(value)
                    result = substitute(result, variable: letter, with: number)
                } else {
                    result = replacing(result, part: .variable(letter), with: value.precedence <= 5 ? .group(value) : value)
                }
            }
            return result
        }
        let given = assignments.map { "\($0.letter) = \($0.value.row.plainText)" }.joined(separator: " and ")
        var steps = StepList()
        let problem: MathRow
        let result: MathSolution
        if let second {
            problem = MathExpr.equationRow(first, second) + MathRow.text(" when \(given)")
            if case .variable(let letter) = first, !second.variables.contains(letter),
               !assignments.contains(where: { $0.letter == letter }), (try? filled(second))?.variables.isEmpty == true {
                // A formula already solved for its letter: put the numbers in and work it out.
                let e = try filled(second)
                let front = MathRow.text("\(letter) = ")
                steps.add("Put in \(given)", front + e.row)
                let worked = try solveExpression(e)
                for step in worked.steps { steps.add(step.explanation, front + step.math) }
                let answer = front + worked.answer
                return MathSolution(problem: problem, steps: steps.steps, answer: answer, answerText: answer.plainText,
                                    notes: worked.notes, value: worked.value, number: worked.number)
            }
            let l = try filled(first)
            let r = try filled(second)
            steps.add("Put in \(given)", MathExpr.equationRow(l, r))
            result = try solveEquation(l, r)
        } else {
            problem = first.row + MathRow.text(" when \(given)")
            let e = try filled(first)
            steps.add("Put in \(given)", e.row)
            result = try (e.variables.isEmpty ? calculate(e) : solveExpression(e))
        }
        for step in result.steps { steps.add(step.explanation, step.math) }
        return MathSolution(problem: problem, steps: steps.steps, answer: result.answer, answerText: result.answerText,
                            notes: result.notes, value: result.value, number: result.number)
    }

    // MARK: Parabolas

    private static func quadraticRequest(_ text: String) throws -> MathSolution? {
        let vertexPattern = #"^(?:the\s+)?(vertex|turning\s+point|axis\s+of\s+symmetry)\s+(?:of\s+)?(?:the\s+)?(?:parabola\s+|graph\s+(?:of\s+)?|function\s+|curve\s+)?(.+)$"#
        // "vertex form of y = 2x² − 8x + 3" is completing the square.
        if let g = groups(#"^(?:the\s+)?vertex\s+form\s+(?:of\s+)?(.+)$"#, text)
            ?? groups(#"^(?:write\s+|put\s+|rewrite\s+|convert\s+)?(.+?)\s+in(?:to)?\s+vertex\s+form$"#, text) {
            return try completeTheSquare(g[0])
        }
        if let g = groups(vertexPattern, text) {
            return try vertex(of: stripFunctionName(g[1]), axisOnly: g[0].lowercased().hasPrefix("axis"))
        }
        if has(#"\bcomplet(?:e|ing)\s+the\s+square\b"#, text) {
            var rest = replacingMatches(of: #"\s*\b(?:by|using|with)?\s*(?:the\s+method\s+of\s+)?complet(?:e|ing)\s+the\s+square\b\s*(?:on|for|of|in|to)?\s*:?"#,
                                        in: text, with: " ")
            rest = replacingMatches(of: #"^\s*(?:solve|write|rewrite|express)\s+"#, in: rest, with: "")
            return try completeTheSquare(rest.trimmingCharacters(in: CharacterSet(charactersIn: " ,:;")))
        }
        let zerosPattern = #"^(?:the\s+)?(?:zeros?|zeroes|roots?|x\s*-?\s*intercepts?|solutions?)\s+(?:of\s+)?(?:the\s+)?(?:function\s+|graph\s+(?:of\s+)?|equation\s+|polynomial\s+)?(.+)$"#
        if let g = groups(zerosPattern, text) {
            let body = stripFunctionName(g[0])
            guard !body.contains("=") else { return nil }
            return try solveEquation(MathParser.parse(body), .number(.zero))
        }
        return nil
    }

    /// The vertex (h, k) of ax² + bx + c: h = −b/(2a), k = the value there.
    private static func vertex(of text: String, axisOnly: Bool) throws -> MathSolution {
        let e = try MathParser.parse(text)
        let names = e.variables
        guard names.count <= 1 else { throw CalcError.syntax("Use just one letter, like x") }
        let v = names.first ?? "x"
        let p = try polynomial(e, variable: v)
        guard p.degree == 2 else { throw CalcError.syntax("A vertex needs an \(v)² term, like \(v)² − 4\(v) + 1") }
        let a = p.c[2]
        let b = p.c[1]
        let two = MathExpr.number(.integer(2))
        let h = try b.negated.divided(by: Num.integer(2).times(a))
        let k = p.value(at: h)
        var steps = StepList()
        let fraction = MathExpr.fraction(.negate(.number(b)), .multiply(two, .number(a), implicit: false))
        steps.add("The middle of the parabola is at \(v) = −b/(2a), with a = \(a.plainText) and b = \(b.plainText)",
                  MathRow.text("\(v) = ") + fraction.row + MathRow.text(" = ") + MathExpr.number(h).row)
        steps.add("Put \(v) = \(h.plainText) in to get the height",
                  MathRow.text("y = ") + substitute(e, variable: v, with: h).row + MathRow.text(" = ") + MathExpr.number(k).row)
        let square: MathExpr = h.isZero ? .power(.variable(v), two) : .power(.group(Poly(h.negated, .one).expression(v)), two)
        let scaled: MathExpr
        if a.isOne {
            scaled = square
        } else if a.integer == -1 {
            scaled = .negate(square)
        } else {
            scaled = .multiply(.number(a), square, implicit: true)
        }
        let vertexForm = plusNumber(scaled, k)
        let point = pointRow(h, k)
        let answer = axisOnly ? MathExpr.equationRow(.variable(v), .number(h)) : point
        let extra = [
            axisOnly ? "Vertex: \(point.plainText)" : "Axis of symmetry: \(v) = \(h.plainText)",
            a.isNegative ? "Opens down, so the vertex is the highest point" : "Opens up, so the vertex is the lowest point",
            "Vertex form: y = \(vertexForm.row.plainText)",
        ]
        let problem = MathRow.text(axisOnly ? "Axis of symmetry of y = " : "Vertex of y = ") + e.row
        return MathSolution(problem: problem, steps: steps.steps, answer: answer, answerText: answer.plainText,
                            notes: extra, value: h.double, number: h)
    }

    /// x² − 4x + 1 → (x − 2)² − 3, and x² + 6x + 5 = 0 solved by completing the square.
    private static func completeTheSquare(_ text: String) throws -> MathSolution {
        let body = stripFunctionName(text)
        let sides = body.split(separator: "=", omittingEmptySubsequences: false).map(String.init)
        guard sides.count <= 2, !sides[0].trimmingCharacters(in: .whitespaces).isEmpty else {
            throw CalcError.syntax("Write it like x² + 6x + 5 = 0")
        }
        let left = try MathParser.parse(sides[0])
        var right: MathExpr? = nil
        if sides.count == 2 { right = try MathParser.parse(sides[1]) }
        let names = left.variables.union(right?.variables ?? [])
        guard names.count <= 1 else { throw CalcError.syntax("Use just one letter, like x") }
        let v = names.first ?? "x"
        var p = try polynomial(left, variable: v)
        if let right { p = try p.minus(polynomial(right, variable: v)) }
        guard p.degree == 2 else {
            throw CalcError.syntax("Completing the square needs an \(v)² term, like \(v)² + 6\(v) + 5")
        }
        let two = MathExpr.number(.integer(2))
        var steps = StepList()

        if let right {
            // An equation: x² + bx = k, add (b/2)² to both sides, then take square roots.
            let problem = MathExpr.equationRow(left, right)
            let zero = MathExpr.number(.zero)
            var q = p
            if MathExpr.equationRow(q.expression(v), zero) != problem {
                steps.add("Move everything to one side", MathExpr.equationRow(q.expression(v), zero))
            }
            let a = q.c[2]
            if !a.isOne {
                let flip = try Num.one.divided(by: a)
                q = q.scaled(by: flip)
                steps.add(a.integer == -1 ? "Multiply both sides by −1" : "Divide both sides by \(a.plainText)",
                          MathExpr.equationRow(q.expression(v), zero))
            }
            let b = q.c[1]
            let k = q.c[0].negated
            let xTerms = Poly(.zero, b, .one).expression(v)
            if !k.isZero { steps.add("Move the number to the other side", MathExpr.equationRow(xTerms, .number(k))) }
            let half = try b.divided(by: .integer(2))
            let total = k.plus(half.times(half))
            let square: MathExpr = half.isZero ? .power(.variable(v), two) : .power(.group(Poly(half, .one).expression(v)), two)
            if !half.isZero {
                let halfSquare = MathExpr.power(.number(half), two)
                steps.add("Half of \(b.plainText) is \(half.plainText). Add \(shown(half))² = \(half.times(half).plainText) to both sides",
                          MathExpr.equationRow(.add(xTerms, halfSquare), .add(.number(k), halfSquare)))
                steps.add("The left side is a perfect square", MathExpr.equationRow(square, .number(total)))
            }
            let sub = try solveEquation(square, .number(total))
            for step in sub.steps where !step.explanation.hasPrefix("Check") { steps.add(step.explanation, step.math) }
            return MathSolution(problem: problem, steps: steps.steps, answer: sub.answer, answerText: sub.answerText,
                                notes: sub.notes, value: sub.value, number: sub.number)
        }

        // An expression: a(x + d)² + e.
        let a = p.c[2]
        let b = p.c[1]
        let c = p.c[0]
        let tidy = p.expression(v)
        if tidy.row != left.row { steps.add("Expand brackets and combine like terms", tidy.row) }
        let inner = try b.divided(by: a)
        let half = try inner.divided(by: .integer(2))
        let halfSquared = half.times(half)
        let constant = c.minus(a.times(halfSquared))
        func scaled(_ e: MathExpr) -> MathExpr {
            if a.isOne { return e }
            if a.integer == -1 { return .negate(e) }
            return .multiply(.number(a), e, implicit: true)
        }
        let square: MathExpr = half.isZero ? .power(.variable(v), two) : .power(.group(Poly(half, .one).expression(v)), two)
        let result = plusNumber(scaled(square), constant)
        if half.isZero {
            steps.add("There's no \(v) term, so it's already a square plus a number", result.row)
        } else {
            let xTerms = Poly(.zero, inner, .one).expression(v)
            let halfSquare = MathExpr.power(.number(half), two)
            if !a.isOne {
                steps.add("Take out \(a.plainText) from the \(v) terms", plusNumber(scaled(.group(xTerms)), c).row)
            }
            let added = MathExpr.subtract(.add(xTerms, halfSquare), halfSquare)
            steps.add("Half of \(inner.plainText) is \(half.plainText). Add and take away \(shown(half))² = \(halfSquared.plainText)"
                        + (a.isOne ? "" : " inside the bracket"),
                      plusNumber(a.isOne ? added : scaled(.group(added)), c).row)
            let made = MathExpr.subtract(square, .number(halfSquared))
            steps.add("The first three terms make a perfect square", plusNumber(a.isOne ? made : scaled(.group(made)), c).row)
            steps.add(a.isOne ? "Combine the numbers" : "Multiply out the outer bracket and combine the numbers", result.row)
        }
        return MathSolution(problem: MathRow.text("Complete the square: ") + left.row, steps: steps.steps,
                            answer: result.row, answerText: result.row.plainText,
                            notes: ["Vertex: \(pointRow(half.negated, constant).plainText)"])
    }

    // MARK: Inequalities with two signs, and with |…|

    private static func relationParts(_ text: String) -> (parts: [String], symbols: [Character]) {
        var parts: [String] = []
        var symbols: [Character] = []
        var current = ""
        for c in text {
            if "<>≤≥".contains(c) {
                parts.append(current)
                symbols.append(c)
                current = ""
            } else {
                current.append(c)
            }
        }
        parts.append(current)
        return (parts, symbols)
    }

    /// −3 < 2x + 1 < 7 → −2 < x < 3.
    private static func compoundInequality(_ text: String) throws -> MathSolution? {
        let split = relationParts(text)
        guard split.symbols.count == 2, !text.contains("="),
              let r1 = Relation(rawValue: String(split.symbols[0])),
              let r2 = Relation(rawValue: String(split.symbols[1])) else { return nil }
        let pointsUp = { (r: Relation) -> Bool in r == .less || r == .lessOrEqual }
        guard pointsUp(r1) == pointsUp(r2) else {
            throw CalcError.syntax("Both signs should point the same way, like −3 < 2x + 1 < 7")
        }
        let texts = split.parts.map { $0.trimmingCharacters(in: .whitespaces) }
        guard !texts.contains(where: \.isEmpty) else { throw CalcError.syntax("Write something between the signs") }
        let first = try MathParser.parse(texts[0])
        let middle = try MathParser.parse(texts[1])
        let last = try MathParser.parse(texts[2])
        let problem = first.row + MathRow.text(" \(r1.rawValue) ") + middle.row + MathRow.text(" \(r2.rawValue) ") + last.row
        guard first.variables.isEmpty, last.variables.isEmpty else {
            throw CalcError.syntax("Put numbers on the outside, like −3 < 2x + 1 < 7")
        }
        let names = middle.variables
        guard names.count == 1, let v = names.first else {
            throw CalcError.syntax("Put one letter in the middle, like −3 < 2x + 1 < 7")
        }
        let p = try polynomial(middle, variable: v)
        guard p.degree == 1 else { throw CalcError.syntax("The middle needs to be a straight-line expression, like 2x + 1") }
        var low = try evaluate(first)
        var high = try evaluate(last)
        var lowRelation = r1
        var highRelation = r2
        if !pointsUp(r1) {
            // 7 > 2x + 1 > −3 is −3 < 2x + 1 < 7.
            swap(&low, &high)
            lowRelation = r2.flipped
            highRelation = r1.flipped
        }
        var steps = StepList()
        let answer = try solveBetween(p, variable: v, low: low, lowRelation, high: high, highRelation, steps: &steps)
        return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(answer), answerText: answer,
                            notes: intervalNotes(answer, variable: v))
    }

    /// low < a·x + c < high: undo + c and × a on all three parts.
    private static func solveBetween(_ p: Poly, variable v: String, low: Num, _ lowRelation: Relation,
                                     high: Num, _ highRelation: Relation, steps: inout StepList) throws -> String {
        let a = p.c[1]
        let c = p.c[0]
        var lo = low
        var hi = high
        var lr = lowRelation
        var hr = highRelation
        func line(_ middle: MathExpr) -> MathRow {
            MathExpr.number(lo).row + MathRow.text(" \(lr.rawValue) ") + middle.row + MathRow.text(" \(hr.rawValue) ")
                + MathExpr.number(hi).row
        }
        if !c.isZero {
            lo = lo.minus(c)
            hi = hi.minus(c)
            steps.add(c.isNegative ? "Add \(c.negated.plainText) to all three parts" : "Subtract \(c.plainText) from all three parts",
                      line(Poly(.zero, a).expression(v)))
        }
        if !a.isOne {
            lo = try lo.divided(by: a)
            hi = try hi.divided(by: a)
            if a.isNegative {
                swap(&lo, &hi)
                swap(&lr, &hr)
                steps.add("Divide all three parts by \(a.plainText). Dividing by a negative flips the signs", line(.variable(v)))
            } else {
                steps.add("Divide all three parts by \(a.plainText)", line(.variable(v)))
            }
        }
        let gap = hi.double - lo.double
        if gap < 0 || (gap == 0 && !(lr == .lessOrEqual && hr == .lessOrEqual)) {
            steps.add("The low end isn't below the high end, so nothing fits", MathRow.text("No solution"))
            return "No solution"
        }
        if gap == 0 { return "\(v) = \(lo.plainText)" }
        return "\(lo.plainText) \(lr.rawValue) \(v) \(hr.rawValue) \(hi.plainText)"
    }

    /// |x − 1| < 4 → −3 < x < 5;  |2x − 3| > 5 → x < −1 or x > 4.
    private static func absoluteInequality(_ text: String) throws -> MathSolution? {
        guard text.contains("|") || text.contains("abs") else { return nil }
        let split = relationParts(text)
        guard split.symbols.count == 1, !text.contains("="),
              let typed = Relation(rawValue: String(split.symbols[0])) else { return nil }
        let leftText = split.parts[0].trimmingCharacters(in: .whitespaces)
        let rightText = split.parts[1].trimmingCharacters(in: .whitespaces)
        guard !leftText.isEmpty, !rightText.isEmpty else { return nil }
        let left = try MathParser.parse(leftText)
        let right = try MathParser.parse(rightText)
        let names = left.variables.union(right.variables)
        guard names.count == 1, let v = names.first else { return nil }
        let found = specialParts(left, variable: v) + specialParts(right, variable: v)
        guard let part = found.first, found.allSatisfy({ $0 == part }), case .function("abs", let inside) = part else {
            return nil
        }
        // Treat |…| as one letter: k·u + m (sign) 0, so |…| (sign) −m/k.
        let u = standIn(avoiding: names)
        let newLeft = replacing(left, part: part, with: .variable(u))
        let newRight = replacing(right, part: part, with: .variable(u))
        guard !newLeft.variables.contains(v), !newRight.variables.contains(v) else {
            throw CalcError.syntax("Put the absolute value by itself on one side, like |x − 1| < 4")
        }
        let form = try polynomial(newLeft, variable: u).minus(polynomial(newRight, variable: u))
        guard form.degree == 1 else { throw CalcError.syntax("That's too tricky for me") }
        let k = form.c[1]
        let c = try form.c[0].negated.divided(by: k)
        let relation = k.isNegative ? typed.flipped : typed
        let problem = left.row + MathRow.text(" \(typed.rawValue) ") + right.row
        var steps = StepList()
        let absRow = part.row
        let isolated = absRow + MathRow.text(" \(relation.rawValue) ") + MathExpr.number(c).row
        if isolated != problem { steps.add("Get the absolute value by itself", isolated) }
        let p = try polynomial(inside, variable: v)
        guard p.degree == 1 else {
            throw CalcError.syntax("Use a straight-line expression inside | |, like |2x − 3| < 7")
        }
        func finish(_ answer: String) -> MathSolution {
            MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(answer), answerText: answer,
                         notes: intervalNotes(answer, variable: v))
        }
        let root = try p.c[0].negated.divided(by: p.c[1])
        if relation == .less || relation == .lessOrEqual {
            if c.isNegative || (c.isZero && relation == .less) {
                steps.add("An absolute value is never below \(c.plainText)", MathRow.text("No solution"))
                return finish("No solution")
            }
            if c.isZero {
                steps.add("Only 0 is 0 away from 0, so the inside is 0", MathExpr.equationRow(inside, .number(.zero)))
                return finish("\(v) = \(root.plainText)")
            }
            steps.add("\(absRow.plainText) \(relation.rawValue) \(c.plainText) means the inside is between \(c.negated.plainText) and \(c.plainText)",
                      MathExpr.number(c.negated).row + MathRow.text(" \(relation.rawValue) ") + inside.row
                        + MathRow.text(" \(relation.rawValue) ") + MathExpr.number(c).row)
            let answer = try solveBetween(p, variable: v, low: c.negated, relation, high: c, relation, steps: &steps)
            return finish(answer)
        }
        if c.isNegative || (c.isZero && relation == .greaterOrEqual) {
            steps.add("An absolute value is never negative, so it's always \(relation.rawValue) \(c.plainText)",
                      MathRow.text("Every number works"))
            return finish("Every number works")
        }
        if c.isZero {
            steps.add("An absolute value is above 0 except where the inside is 0", MathExpr.equationRow(inside, .number(.zero)))
            return finish("Every number except \(v) = \(root.plainText)")
        }
        steps.add("\(absRow.plainText) \(relation.rawValue) \(c.plainText) means the inside is below \(c.negated.plainText) or above \(c.plainText)",
                  inside.row + MathRow.text(" \(relation.flipped.rawValue) ") + MathExpr.number(c.negated).row
                    + MathRow.text("  or  ") + inside.row + MathRow.text(" \(relation.rawValue) ") + MathExpr.number(c).row)
        let toMinus = try c.negated.minus(p.c[0]).divided(by: p.c[1])
        let toPlus = try c.minus(p.c[0]).divided(by: p.c[1])
        let lowEnd = toMinus.double < toPlus.double ? toMinus : toPlus
        let highEnd = toMinus.double < toPlus.double ? toPlus : toMinus
        let strict = relation == .greater
        let answer = "\(v) \(strict ? "<" : "≤") \(lowEnd.plainText) or \(v) \(strict ? ">" : "≥") \(highEnd.plainText)"
        steps.add("Solve each part" + (p.c[1].isNegative ? ". Dividing by a negative flips the sign" : ""), MathRow.text(answer))
        return finish(answer)
    }

    /// "x < 3" → "Interval: (−∞, 3)", "−2 ≤ x < 3" → "[−2, 3)", "x < −1 or x > 4" → "(−∞, −1) ∪ (4, ∞)".
    static func intervalNotes(_ answer: String, variable v: String) -> [String] {
        if answer == "Every number works" { return ["Interval: (−∞, ∞)"] }
        let except = "Every number except "
        if answer.hasPrefix(except) {
            let values = answer.dropFirst(except.count).components(separatedBy: " and ")
                .map { $0.replacingOccurrences(of: "\(v) = ", with: "") }
            var pieces: [String] = []
            var previous = "−∞"
            for value in values {
                pieces.append("(\(previous), \(value))")
                previous = value
            }
            pieces.append("(\(previous), ∞)")
            return ["Interval: " + pieces.joined(separator: " ∪ ")]
        }
        var pieces: [String] = []
        for part in answer.components(separatedBy: " or ") {
            let piece = part.trimmingCharacters(in: .whitespaces)
            if let g = groups(#"^\#(v) (<|≤|>|≥) (.+)$"#, piece) {
                switch g[0] {
                case "<": pieces.append("(−∞, \(g[1]))")
                case "≤": pieces.append("(−∞, \(g[1])]")
                case ">": pieces.append("(\(g[1]), ∞)")
                default: pieces.append("[\(g[1]), ∞)")
                }
            } else if let g = groups(#"^(.+) (<|≤) \#(v) (<|≤) (.+)$"#, piece) {
                pieces.append((g[1] == "<" ? "(" : "[") + g[0] + ", " + g[3] + (g[2] == "<" ? ")" : "]"))
            } else if let g = groups(#"^\#(v) = (.+)$"#, piece) {
                pieces.append("{\(g[0])}")
            } else {
                return []
            }
        }
        return pieces.isEmpty ? [] : ["Interval: " + pieces.joined(separator: " ∪ ")]
    }

    // MARK: Complex answers

    /// Whole numbers in the same ratio, with nothing left to divide out: 1/2, 1, 3/4 → 2, 4, 3.
    private static func wholeNumbers(_ values: [Num]) -> [Int]? {
        var scale = 1
        for k in values {
            guard let r = k.rational, let next = Rational.lcm(scale, r.denominator) else { return nil }
            scale = next
        }
        var whole: [Int] = []
        for k in values {
            guard let r = k.rational, let w = Rational.checkedMultiply(r.numerator, scale / r.denominator) else { return nil }
            whole.append(w)
        }
        var common = 0
        for w in whole where w != 0 { common = Rational.gcd(common, abs(w)) }
        guard common > 0 else { return nil }
        return whole.map { $0 / common }
    }

    /// When ax² + bx + c = 0 has no real answer: "Complex answers: x = −1 ± 2i".
    static func complexNote(a: Num, b: Num, c: Num, variable v: String) -> String? {
        let d = b.times(b).minus(Num.integer(4).times(a).times(c))
        guard d.isNegative, !a.isZero else { return nil }
        if let w = wholeNumbers([a, b, c]), w[0] != 0 {
            let sign = w[0] < 0 ? -1 : 1
            let qa = w[0] * sign
            let qb = w[1] * sign
            let qc = w[2] * sign
            if let bb = Rational.checkedMultiply(qb, qb), let ac = Rational.checkedMultiply(qa, qc),
               let fourAC = Rational.checkedMultiply(4, ac), let n = Rational.checkedAdd(fourAC, -bb), n > 0,
               let root = simplifiedRoot(n), let twoA = Rational.checkedMultiply(2, qa) {
                let g = Rational.gcd(Rational.gcd(abs(qb), root.outside), twoA)
                let whole = -qb / g
                let k = root.outside / g
                let bottom = twoA / g
                let surd = (k == 1 ? "" : "\(k)") + "i" + (root.inside == 1 ? "" : "√\(root.inside)")
                let value: String
                if whole == 0 {
                    value = "±" + surd + (bottom == 1 ? "" : "/\(bottom)")
                } else if bottom == 1 {
                    value = "\(Num.integer(whole).plainText) ± \(surd)"
                } else {
                    value = "(\(Num.integer(whole).plainText) ± \(surd))/\(bottom)"
                }
                return "Complex answers: \(v) = \(value)"
            }
        }
        let re = -b.double / (2 * a.double)
        let im = (-d.double).squareRoot() / abs(2 * a.double)
        return "Complex answers: \(v) ≈ \(NumberFormat.approximate(re)) ± \(NumberFormat.approximate(im))i"
    }
}

// MARK: - Simplest radical form: √27 = 3√3, √45cd³ = 3d√5cd, ∛16 = 2∛2, ⁸√(x¹⁶y²⁴) = x²y³

/// A root's inside taken apart: its sign, the prime factors of its number, and letters or brackets with powers.
private struct RootParts {
    var negative = false
    var primes: [Int: Int] = [:]
    var bases: [RootBase] = []

    mutating func add(_ base: RootBase) {
        if let i = bases.firstIndex(where: { $0.key == base.key }) {
            bases[i].power += base.power
        } else {
            bases.append(base)
        }
    }
}

/// A letter (x) or a bracket ((x + 15)) to a whole power inside a root.
private struct RootBase {
    let key: String
    let expr: MathExpr
    var power: Int
    let isLetter: Bool
}

extension MathSolver {

    /// "√" for a square root, "∛" for a cube root, "⁵√" for a 5th root.
    static func rootSign(_ n: Int) -> String {
        switch n {
        case 2: return "√"
        case 3: return "∛"
        case 4: return "∜"
        default: return (superscriptText("\(n)") ?? "\(n)") + "√"
        }
    }

    /// 4th, 5th, 21st, 22nd.
    static func ordinal(_ n: Int) -> String {
        let tens = (n / 10) % 10
        switch n % 10 {
        case 1 where tens != 1: return "\(n)st"
        case 2 where tens != 1: return "\(n)nd"
        case 3 where tens != 1: return "\(n)rd"
        default: return "\(n)th"
        }
    }

    private static func powerWord(_ n: Int) -> String {
        n == 2 ? "square" : n == 3 ? "cube" : "\(ordinal(n)) power"
    }

    private static func rootWord(_ n: Int) -> String {
        n == 2 ? "square root" : n == 3 ? "cube root" : "\(ordinal(n)) root"
    }

    /// A root sign over a row: √(…) or ∛(…).
    private static func rootRow(_ n: Int, _ inside: MathRow) -> MathRow {
        n == 2 ? MathRow([.root(inside)]) : MathRow([.nthRoot(MathRow.text("\(n)"), inside)])
    }

    /// √ or ⁿ√: its small number and what's inside.
    static func splitRoot(_ e: MathExpr) -> (index: Int, inside: MathExpr)? {
        if case .root(let inside) = e { return (2, inside) }
        if case .function(let name, let inside) = e, let n = MathExpr.rootIndex(name) { return (n, inside) }
        return nil
    }

    static func rootExpression(_ inside: MathExpr, index n: Int) -> MathExpr {
        n == 2 ? .root(inside) : .function("root_\(n)", inside)
    }

    static func hasRootSign(_ e: MathExpr) -> Bool {
        if splitRoot(e) != nil { return true }
        return e.children.contains { hasRootSign($0) }
    }

    /// For roots worked out as decimals: "Nearest hundredth: 9.59".
    static func hundredthNote(_ value: Num) -> [String] {
        guard value.rational == nil else { return [] }
        return ["Nearest hundredth: " + hundredthText(value.double)]
    }

    static func hundredthText(_ d: Double) -> String {
        let text = String(format: "%.2f", abs(d))
        return (d < 0 && text != "0.00" ? "−" : "") + text
    }

    /// The real nth root: ∛8 = 2, ∛(−8) = −2, ⁴√5 ≈ 1.495. Even roots of negatives aren't real numbers.
    static func nthRootValue(_ x: Num, _ n: Int) throws -> Num {
        if x.isNegative {
            guard n % 2 == 1 else { throw CalcError.domain("An even root of a negative number isn't a real number") }
            return try nthRootValue(x.negated, n).negated
        }
        if let r = x.rational, let top = exactIntegerRoot(r.numerator, n), let bottom = exactIntegerRoot(r.denominator, n),
           let result = Rational(top, bottom) {
            return .exact(result)
        }
        return .approx(pow(x.double, 1.0 / Double(n)))
    }

    /// The whole number c with cⁿ = m, if there is one.
    static func exactIntegerRoot(_ m: Int, _ n: Int) -> Int? {
        guard m >= 0, n >= 1 else { return nil }
        if m < 2 { return m }
        let guess = Int(pow(Double(m), 1.0 / Double(n)).rounded())
        for c in [guess - 1, guess, guess + 1] where c >= 0 {
            if let p = Rational(c).power(n), p == Rational(m) { return c }
        }
        return nil
    }

    /// 72 → [2: 3, 3: 2].
    private static func primeFactors(_ n: Int) -> [Int: Int] {
        var result: [Int: Int] = [:]
        var m = n
        var p = 2
        while p <= m / p {
            while m % p == 0 {
                result[p, default: 0] += 1
                m /= p
            }
            p += 1
        }
        if m > 1 { result[m, default: 0] += 1 }
        return result
    }

    /// [2: 4, 3: 1] → "2⁴ × 3". Primes with power 0 are left out.
    private static func primePowersText(_ factors: [Int: Int]) -> String {
        factors.keys.sorted().compactMap { p -> String? in
            guard let count = factors[p], count > 0 else { return nil }
            return count == 1 ? "\(p)" : "\(p)" + (superscriptText("\(count)") ?? "^\(count)")
        }.joined(separator: " × ")
    }

    private static func integerPower(_ base: Int, _ exponent: Int) -> Int? {
        guard let r = Rational(base).power(exponent), r.isInteger else { return nil }
        return r.numerator
    }

    private static var radicalLimit: Int {
        // The watch uses 32-bit whole numbers, so keep the limit within what Int holds there.
        Int.bitWidth == 64 ? Int(truncatingIfNeeded: Int64(1_000_000_000_000)) : Int.max
    }

    /// Takes a root's inside apart. False when it isn't one term: √(x + 1), √(2x + 3y), √π.
    private static func collectRoot(_ e: MathExpr, power: Int, into parts: inout RootParts) -> Bool {
        guard power >= 1, power <= 400 else { return false }
        switch e {
        case .number(let n):
            guard let k = n.integer, k != 0, k >= -radicalLimit, k <= radicalLimit else { return false }
            if k < 0 && power % 2 == 1 { parts.negative.toggle() }
            for (p, count) in primeFactors(abs(k)) {
                guard let total = Rational.checkedMultiply(count, power) else { return false }
                parts.primes[p, default: 0] += total
            }
            return true
        case .variable(let name):
            parts.add(RootBase(key: name, expr: e, power: power, isLetter: true))
            return true
        case .group(let inner):
            switch inner {
            case .add, .subtract:
                parts.add(RootBase(key: inner.row.plainText, expr: .group(inner), power: power, isLetter: false))
                return true
            default:
                return collectRoot(inner, power: power, into: &parts)
            }
        case .negate(let inner):
            if power % 2 == 1 { parts.negative.toggle() }
            return collectRoot(inner, power: power, into: &parts)
        case .multiply(let a, let b, _):
            return collectRoot(a, power: power, into: &parts) && collectRoot(b, power: power, into: &parts)
        case .power(let base, let exponent):
            guard exponent.variables.isEmpty, let k = (try? evaluate(exponent))?.integer, k >= 1,
                  let total = Rational.checkedMultiply(power, k) else { return false }
            return collectRoot(base, power: total, into: &parts)
        default:
            return false
        }
    }

    /// A root of one term, maybe with a whole number in front (3√12) or a minus (−√81a¹⁶), in simplest form:
    /// √27 = 3√3, ∛16 = 2∛2, √x⁴ = x², √((x + 15)⁴) = (x + 15)², ∛(−(y − 9)⁹) = −(y − 9)³, √−16 = 4i.
    /// Letters are taken as positive, the way worksheets do it; a note gives the |…| form.
    fileprivate static func simplifiedRadical(_ e: MathExpr) throws -> MathSolution? {
        var node = stripped(e)
        var negativeOutside = false
        if case .negate(let inner) = node {
            negativeOutside = true
            node = stripped(inner)
        }
        var front = 1
        if case .multiply(let a, let b, _) = node, case .number(let k) = stripped(a), let whole = k.integer, whole > 0,
           splitRoot(stripped(b)) != nil {
            front = whole
            node = stripped(b)
        }
        // (√x)⁴ is √(x⁴).
        if case .power(let base, let exponent) = node, let outer = splitRoot(stripped(base)), exponent.variables.isEmpty,
           let p = (try? evaluate(exponent))?.integer, p >= 1, p <= 400 {
            let raisedBase: MathExpr = outer.inside.precedence < 6 ? .group(outer.inside) : outer.inside
            node = rootExpression(.power(raisedBase, .number(.integer(p))), index: outer.index)
        }
        guard let split = splitRoot(node) else { return nil }
        let n = split.index
        var parts = RootParts()
        guard collectRoot(split.inside, power: 1, into: &parts),
              !parts.primes.isEmpty || !parts.bases.isEmpty || parts.negative else { return nil }
        let hasLetters = !parts.bases.isEmpty

        var imaginary = false
        var signStep: String? = nil
        if parts.negative {
            if n % 2 == 1 {
                negativeOutside.toggle()
                signStep = n == 3 ? "The cube root of a negative is negative: ∛(−a) = −∛a"
                    : "An odd root of a negative is negative: \(rootSign(n))(−a) = −\(rootSign(n))a"
            } else if hasLetters {
                return nil
            } else if n == 2 {
                imaginary = true
                signStep = "√−1 = i, so take out i"
            } else {
                throw CalcError.domain("An even root of a negative number isn't a real number")
            }
        }

        // Letters first, then brackets. g divides the index and every power: ⁶√(8912²) = ∛8912.
        let bases = parts.bases.filter { $0.isLetter } + parts.bases.filter { !$0.isLetter }
        var g = n
        for count in parts.primes.values { g = Rational.gcd(g, count) }
        for base in bases { g = Rational.gcd(g, base.power) }
        let m = n / g
        let k = m == 1 ? n : m
        func work(_ count: Int) -> Int { m == 1 ? count : count / g }

        var outNumber = 1, inNumber = 1, perfectNumber = 1, fullNumber = 1, reducedNumber = 1
        for p in parts.primes.keys.sorted() {
            let count = parts.primes[p] ?? 0
            let c = work(count)
            guard let out = integerPower(p, c / k), let left = integerPower(p, c % k),
                  let perfect = integerPower(p, (c / k) * k), let full = integerPower(p, count),
                  let reduced = integerPower(p, c),
                  let o = Rational.checkedMultiply(outNumber, out), let i = Rational.checkedMultiply(inNumber, left),
                  let pf = Rational.checkedMultiply(perfectNumber, perfect), let f = Rational.checkedMultiply(fullNumber, full),
                  let r = Rational.checkedMultiply(reducedNumber, reduced) else { return nil }
            outNumber = o
            inNumber = i
            perfectNumber = pf
            fullNumber = f
            reducedNumber = r
        }

        func raised(_ base: RootBase, _ p: Int) -> MathExpr {
            p == 1 ? base.expr : .power(base.expr, .number(.integer(p)))
        }
        var outFactors: [MathExpr] = []
        var absFactors: [MathExpr] = []
        var inFactors: [MathExpr] = []
        var perfectFactors: [MathExpr] = []
        var fullFactors: [MathExpr] = []
        var reducedFactors: [MathExpr] = []
        var pieces: [String] = []
        var needsAbs = false
        if outNumber > 1 { pieces.append(rootRow(k, MathRow.text("\(perfectNumber)")).plainText + " = \(outNumber)") }
        for base in bases {
            let c = work(base.power)
            let out = c / k
            let left = c % k
            fullFactors.append(raised(base, base.power))
            reducedFactors.append(raised(base, c))
            if left > 0 { inFactors.append(raised(base, left)) }
            guard out > 0 else { continue }
            outFactors.append(raised(base, out))
            perfectFactors.append(raised(base, out * k))
            pieces.append(rootExpression(raised(base, out * k), index: k).row.plainText + " = " + raised(base, out).row.plainText)
            // ⁸√(y²⁴) is |y³| when y can be negative.
            if n % 2 == 0 && out % 2 == 1 && left == 0 {
                needsAbs = true
                absFactors.append(.function("abs", raised(base, out)))
            } else {
                absFactors.append(raised(base, out))
            }
        }

        guard let total = Rational.checkedMultiply(front, outNumber) else { return nil }
        let leftInside = inNumber != 1 || !inFactors.isEmpty
        let takesOut = outNumber > 1 || !outFactors.isEmpty
        // Plain numbers that come out whole (√16, ∛8) or don't simplify (√2) are worked out by the calculator.
        if !hasLetters && !imaginary && (!leftInside || (outNumber == 1 && g == 1)) { return nil }

        func product(_ factors: [MathExpr]) -> MathExpr? {
            guard var result = factors.first else { return nil }
            for factor in factors.dropFirst() { result = .multiply(result, factor, implicit: true) }
            return result
        }
        func numbered(_ number: Int, _ factors: [MathExpr]) -> MathExpr? {
            product((number != 1 ? [MathExpr.number(.integer(number))] : []) + factors)
        }
        let i: [MathExpr] = imaginary ? [.variable("i")] : []
        let rootPart: [MathExpr] = leftInside ? [rootExpression(numbered(inNumber, inFactors) ?? .number(.one), index: k)] : []
        func finished(_ outside: [MathExpr]) -> MathExpr {
            var core = numbered(total, i + outside + rootPart) ?? .number(.one)
            if case .group(let inner) = core, !negativeOutside { core = inner }
            return negativeOutside ? .negate(core) : core
        }
        let answer = finished(outFactors)

        var steps = StepList()
        let sign = negativeOutside ? MathRow.text("−") : MathRow()
        let lead = sign + (front > 1 ? MathRow.text("\(front)") : MathRow()) + (imaginary ? MathRow.text("i") : MathRow())
        if let signStep, let full = numbered(fullNumber, fullFactors) {
            steps.add(signStep, lead + rootRow(n, full.row))
        }
        // ∛168: 168 = 2³ × 3 × 7 shows where the perfect cube comes from.
        let primeText = primePowersText(parts.primes)
        if !hasLetters && (takesOut || g > 1) && primeText != "\(fullNumber)" {
            steps.add("Factor \(fullNumber) into primes: \(fullNumber) = \(primeText)", lead + rootRow(n, MathRow.text(primeText)))
        }
        if g > 1 && m > 1, let reduced = numbered(reducedNumber, reducedFactors) {
            steps.add("Divide the index and every power by \(g): \(rootSign(n)) becomes \(rootSign(m))", lead + rootRow(m, reduced.row))
        }
        if takesOut {
            if leftInside, let perfect = numbered(perfectNumber, perfectFactors), let rest = numbered(inNumber, inFactors) {
                steps.add("Split it into perfect \(powerWord(k))s and what's left: \(perfect.row.plainText) × \(rest.row.plainText)",
                          lead + rootRow(k, perfect.row + MathRow.text(" × ") + rest.row))
            }
            let explanation = (leftInside ? "Take the \(rootWord(k)) of each perfect \(powerWord(k)): " : "Take the \(rootWord(k)) of each part: ")
                + pieces.joined(separator: ", ")
            if front > 1 && outNumber > 1 {
                let pulled = numbered(outNumber, i + outFactors + rootPart) ?? .number(.one)
                steps.add(explanation, sign + MathRow.text("\(front) × ") + pulled.row)
                steps.add("Multiply the numbers in front: \(front) × \(outNumber) = \(total)", answer.row)
            } else {
                steps.add(explanation, answer.row)
            }
        }

        var notes: [String] = []
        if !takesOut && g == 1 && signStep == nil {
            notes.append("Already in simplest form: nothing inside the \(rootSign(n)) is a perfect \(powerWord(n))")
        }
        if imaginary { notes.append("i = √−1, an imaginary number") }
        var value: Double? = nil
        if !hasLetters && !imaginary {
            let rooted = k == 2 ? Double(inNumber).squareRoot() : pow(Double(inNumber), 1.0 / Double(k))
            var decimal = Double(total) * (leftInside ? rooted : 1)
            if negativeOutside { decimal = -decimal }
            value = decimal
            notes.append("≈ \(Num.approx(decimal).plainText)")
            notes.append("Nearest hundredth: " + hundredthText(decimal))
        }
        if needsAbs {
            notes.append("If letters can be negative: " + finished(absFactors).row.plainText)
        }
        return MathSolution(problem: e.row, steps: steps.steps, answer: answer.row, answerText: answer.row.plainText,
                            notes: notes, value: value, number: value.map { Num.approx($0) })
    }

    /// Like roots added and subtracted: ∛6 + ∛48 = ∛6 + 2∛6 = 3∛6, 2∜176 − 5∜11 = 4∜11 − 5∜11 = −∜11.
    /// Whole numbers in front and inside only. Nil when nothing simplifies or combines, like √2 + √3, so the calculator does it.
    fileprivate static func radicalSum(_ e: MathExpr) -> MathSolution? {
        // A term is the number in front, the index and the whole number inside; a plain number has inside 1.
        typealias Term = (front: Int, index: Int, inside: Int)
        var leaves: [(sign: Int, node: MathExpr)] = []
        func flatten(_ node: MathExpr, _ sign: Int) {
            switch stripped(node) {
            case .add(let a, let b): flatten(a, sign); flatten(b, sign)
            case .subtract(let a, let b): flatten(a, sign); flatten(b, -sign)
            case .negate(let a): flatten(a, -sign)
            default: leaves.append((sign, stripped(node)))
            }
        }
        func whole(_ node: MathExpr) -> Int? {
            switch stripped(node) {
            case .number(let k): return k.integer.flatMap { abs($0) <= radicalLimit ? $0 : nil }
            case .negate(let inner): return whole(inner).map { -$0 }
            default: return nil
            }
        }
        flatten(e, 1)
        guard leaves.count >= 2 else { return nil }
        var terms: [Term] = []
        for leaf in leaves {
            if let k = whole(leaf.node) {
                terms.append((leaf.sign * k, 1, 1))
                continue
            }
            var front = leaf.sign
            var rootNode = leaf.node
            if case .multiply(let a, let b, _) = leaf.node, let k = whole(a) {
                front *= k
                rootNode = stripped(b)
            }
            guard let split = splitRoot(rootNode), var inside = whole(split.inside), inside != 0 else { return nil }
            if inside < 0 {
                guard split.index % 2 == 1 else { return nil }
                inside = -inside
                front = -front
            }
            terms.append((front, split.index, inside))
        }
        guard terms.contains(where: { $0.inside != 1 }) else { return nil }

        func termExpr(_ front: Int, _ index: Int, _ inside: Int) -> MathExpr {
            if inside == 1 { return .number(.integer(front)) }
            let root = rootExpression(.number(.integer(inside)), index: index)
            return front == 1 ? root : .multiply(.number(.integer(front)), root, implicit: true)
        }
        func sum(_ list: [Term]) -> MathExpr {
            var result: MathExpr? = nil
            for t in list where t.front != 0 {
                let piece = termExpr(abs(t.front), t.index, t.inside)
                if let so = result {
                    result = t.front < 0 ? .subtract(so, piece) : .add(so, piece)
                } else {
                    result = t.front < 0 ? .negate(piece) : piece
                }
            }
            return result ?? .number(.zero)
        }

        // Every step shows the whole problem as it stands, so each change is easy to follow.
        var display: [(negative: Bool, row: MathRow)] = terms.map {
            (negative: $0.front < 0, row: termExpr(abs($0.front), $0.index, $0.inside).row)
        }
        func shown() -> MathRow {
            var row = MathRow()
            for (i, item) in display.enumerated() {
                let sign = i == 0 ? (item.negative ? "−" : "") : (item.negative ? " − " : " + ")
                if !sign.isEmpty { row = row + MathRow.text(sign) }
                row = row + item.row
            }
            return row
        }
        func rootText(_ index: Int, _ inside: Int) -> String {
            rootExpression(.number(.integer(inside)), index: index).row.plainText
        }
        func signed(_ n: Int) -> String { n < 0 ? "−\(-n)" : "\(n)" }
        func approx(_ d: Double) -> String { (d < 0 ? "−" : "") + String(format: "%.3f", abs(d)) }

        // Simplify each root: factor into primes, group into perfect powers, split the root, take the perfect part out.
        var steps = StepList()
        var simple: [Term] = []
        var changed = false
        for (i, t) in terms.enumerated() {
            guard t.inside != 1 else { simple.append(t); continue }
            let k = t.index
            let factors = primeFactors(t.inside)
            var perfectFactors: [Int: Int] = [:]
            var leftFactors: [Int: Int] = [:]
            var out = 1, left = 1, g = k
            for (p, count) in factors {
                guard let o = integerPower(p, count / k), let l = integerPower(p, count % k),
                      let newOut = Rational.checkedMultiply(out, o), let newLeft = Rational.checkedMultiply(left, l) else { return nil }
                out = newOut
                left = newLeft
                perfectFactors[p] = (count / k) * k
                leftFactors[p] = count % k
                if count % k > 0 { g = Rational.gcd(g, count % k) }
            }
            var inside = 1
            for (p, count) in leftFactors where count > 0 {
                guard let part = integerPower(p, count / g), let next = Rational.checkedMultiply(inside, part) else { return nil }
                inside = next
            }
            guard let front = Rational.checkedMultiply(t.front, out) else { return nil }
            let s: Term = left == 1 ? (front, 1, 1) : (front, k / g, inside)
            simple.append(s)
            guard s.index != k || s.inside != t.inside else { continue }
            if !changed {
                steps.add("Only like roots, with the same index and the same number inside, can be added or subtracted. "
                          + "Simplify each root first to see which ones are alike", shown())
            }
            changed = true
            let lead = abs(t.front) == 1 ? MathRow() : MathRow.text("\(abs(t.front))")
            let sign = rootSign(k)
            let primeText = primePowersText(factors)
            if primeText != "\(t.inside)" {
                display[i].row = lead + rootRow(k, MathRow.text(primeText))
                steps.add("Factor \(t.inside) into primes: \(t.inside) = \(primeText)", shown())
            }
            if out > 1 {
                let perfect = t.inside / left
                display[i].row = lead + rootRow(k, MathRow.text(left > 1 ? "\(perfect) × \(left)" : "\(perfect)"))
                steps.add("A \(rootWord(k)) takes out factors in groups of \(k): \(primePowersText(perfectFactors)) = \(perfect) "
                          + "is a perfect \(powerWord(k))" + (left > 1 ? ", and \(left) is left inside" : ""), shown())
                if left > 1 {
                    display[i].row = lead + rootRow(k, MathRow.text("\(perfect)")) + MathRow.text(" × ") + rootRow(k, MathRow.text("\(left)"))
                    steps.add("Split the root in two: \(sign)(\(perfect) × \(left)) = \(sign)\(perfect) × \(sign)\(left)", shown())
                }
                let pulled = termExpr(out, k, left).row
                display[i].row = abs(t.front) == 1 ? pulled : MathRow.text("\(abs(t.front)) × ") + pulled
                steps.add("\(sign)\(perfect) = \(out), because \(out)" + (superscriptText("\(k)") ?? "^\(k)") + " = \(perfect)", shown())
                if abs(t.front) != 1 {
                    display[i].row = termExpr(abs(front), k, left).row
                    steps.add("Multiply the numbers in front: \(abs(t.front)) × \(out) = \(abs(front))", shown())
                }
            }
            if left > 1 && g > 1 {
                display[i].row = termExpr(abs(front), s.index, s.inside).row
                steps.add("Divide the index \(k) and every power inside by \(g): \(sign)(\(primePowersText(leftFactors))) = "
                          + rootText(s.index, s.inside), shown())
            }
        }

        // Like roots have the same index and the same number inside; add the numbers in front of each.
        var groups: [(key: Term, members: [Int])] = []
        for (i, t) in simple.enumerated() {
            if let j = groups.firstIndex(where: { $0.key.index == t.index && $0.key.inside == t.inside }) {
                groups[j].members.append(i)
            } else {
                groups.append(((1, t.index, t.inside), [i]))
            }
        }
        var answerTerms: [Term] = []
        var adding: [String] = []
        var ones: [String] = []
        var combined = false
        for group in groups {
            var total = 0
            for m in group.members {
                guard let next = Rational.checkedAdd(total, simple[m].front) else { return nil }
                total = next
            }
            answerTerms.append((total, group.key.index, group.key.inside))
            guard group.members.count > 1 else { continue }
            var list = signed(simple[group.members[0]].front)
            for m in group.members.dropFirst() { list += simple[m].front < 0 ? " − \(-simple[m].front)" : " + \(simple[m].front)" }
            guard group.key.inside != 1 else {
                adding.append("Add the plain numbers: \(list) = \(signed(total))")
                continue
            }
            combined = true
            let root = rootText(group.key.index, group.key.inside)
            for m in group.members where abs(simple[m].front) == 1 {
                display[m].row = MathRow.text("1") + termExpr(1, group.key.index, group.key.inside).row
                if !ones.contains("\(root) = 1\(root)") { ones.append("\(root) = 1\(root)") }
            }
            adding.append("The \(root) terms are like roots. Add the numbers in front and keep \(root), the way x + 2x = 3x: "
                          + "\(list) = \(signed(total))" + (total == 0 ? ", so they cancel out" : ""))
        }
        let rootsLeft = answerTerms.filter { $0.inside != 1 && $0.front != 0 }
        guard combined || (changed && !rootsLeft.isEmpty) else { return nil }

        let answer = sum(answerTerms)
        if !ones.isEmpty {
            steps.add("A root with no number in front has a 1 there: " + ones.joined(separator: ", "), shown())
        }
        if !adding.isEmpty {
            display = answerTerms.filter { $0.front != 0 }.map { (t: Term) -> (negative: Bool, row: MathRow) in
                let row = abs(t.front) == 1 && t.inside != 1 ? MathRow.text("1") + termExpr(1, t.index, t.inside).row
                    : termExpr(abs(t.front), t.index, t.inside).row
                return (negative: t.front < 0, row: row)
            }
            steps.add(adding.joined(separator: ". "), display.isEmpty ? answer.row : shown())
            let unit = answerTerms.filter { abs($0.front) == 1 && $0.inside != 1 }.map { rootText($0.index, $0.inside) }
            if !unit.isEmpty {
                steps.add("A 1 in front of a root isn't written: " + unit.map { "1\($0) = \($0)" }.joined(separator: ", "), answer.row)
            }
        }
        if rootsLeft.count > 1 {
            let names = rootsLeft.map { rootText($0.index, $0.inside) }
            steps.add(names.dropLast().joined(separator: ", ") + " and " + names.last!
                      + " aren't like roots (the index or the number inside is different), so they stay as they are", answer.row)
        }
        var notes: [String] = []
        var value = 0.0
        for t in answerTerms { value += Double(t.front) * pow(Double(t.inside), 1.0 / Double(t.index)) }
        if !rootsLeft.isEmpty {
            var before = 0.0
            for t in terms { before += Double(t.front) * pow(Double(t.inside), 1.0 / Double(t.index)) }
            steps.add("Check with decimals: \(e.row.plainText) ≈ \(approx(before)) and \(answer.row.plainText) ≈ \(approx(value)), so they match ✓",
                      answer.row + MathRow.text(" ≈ \(approx(value))"))
            notes.append("≈ \(Num.approx(value).plainText)")
            notes.append("Nearest hundredth: " + hundredthText(value))
        }
        if rootsLeft.count > 1 {
            notes.append("Only like roots combine: the same index and the same number inside")
        }
        let number: Num = rootsLeft.isEmpty ? .integer(answerTerms.first { $0.inside == 1 }?.front ?? 0) : .approx(value)
        return MathSolution(problem: e.row, steps: steps.steps, answer: answer.row, answerText: answer.row.plainText,
                            notes: notes, value: value, number: number)
    }

    /// ±√49 = ±7: the same working with ± in front.
    fileprivate static func withPlusOrMinus(_ s: MathSolution) -> MathSolution {
        let sign = MathRow.text("±")
        var steps = StepList()
        for step in s.steps { steps.add(step.explanation, sign + step.math) }
        let answer = sign + s.answer
        let notes = s.notes.map { note -> String in
            for prefix in ["≈ ", "Nearest hundredth: ", "If letters can be negative: "] where note.hasPrefix(prefix) {
                return prefix + "±" + String(note.dropFirst(prefix.count))
            }
            return note
        }
        return MathSolution(problem: sign + s.problem, steps: steps.steps, answer: answer, answerText: answer.plainText,
                            notes: notes)
    }

    /// "Divide both sides by 3", "Multiply both sides by −1", and for 1/2 "Multiply both sides by 2".
    fileprivate static func dividingExplanation(_ k: Num) -> String {
        if k.integer == -1 { return "Multiply both sides by −1" }
        if let r = k.rational, !r.isInteger, let flipped = r.reciprocal {
            return "Multiply both sides by \(Num.exact(flipped).plainText)"
        }
        return "Divide both sides by \(k.plainText)"
    }
}

// MARK: - Inverses, combining functions, and sets of points

/// f(x) = … written in a problem.
private struct FunctionDefinition {
    let name: String
    let letter: String
    let body: MathExpr
    let bodyText: String

    var row: MathRow { MathRow.text("\(name)(\(letter)) = ") + body.row }
}

extension MathSolver {

    // MARK: Sets of points: {(1, 2), (3, 4)}

    private static func setRow(_ items: [MathRow]) -> MathRow {
        var row = MathRow.text("{")
        for (index, item) in items.enumerated() {
            if index > 0 { row = row + MathRow.text(", ") }
            row = row + item
        }
        return row + MathRow.text("}")
    }

    /// A set of points: its inverse (swap x and y), its domain and range, or whether it's a function.
    fileprivate static func relationRequest(_ text: String) throws -> MathSolution? {
        guard !has(#"\b[fgh]\s*\(\s*[a-z]\s*\)\s*="#, text),
              let found = points(in: text), !found.isEmpty else { return nil }
        let words = replacingMatches(of: #"\([^()]*\)"#, in: text, with: " ")
        let asksInverse = has(#"\binverse\b|⁻¹"#, words)
        let asksDomain = has(#"\bdomain\b"#, words)
        let asksRange = has(#"\brange\b"#, words)
        let asksFunction = has(#"\bfunction\b|\bone\s*-?\s*to\s*-?\s*one\b"#, words)
        let looksLikeSet = has(#"^\s*[(\[]\s*\("#, text) || has(#"\brelation\b"#, words)
            || (found.count >= 3 && !words.contains(where: { $0.isLetter }))
        guard asksInverse || asksDomain || asksRange || asksFunction || looksLikeSet else { return nil }

        func same(_ a: Num, _ b: Num) -> Bool { abs(a.double - b.double) < 1e-12 }
        func repeated(_ pairs: [(x: Num, y: Num)]) -> Num? {
            for (index, p) in pairs.enumerated() where pairs[..<index].contains(where: { same($0.x, p.x) && !same($0.y, p.y) }) {
                return p.x
            }
            return nil
        }
        func numberSet(_ values: [Num]) -> MathRow {
            var unique: [Num] = []
            for v in values.sorted(by: { $0.double < $1.double }) where !unique.contains(where: { same($0, v) }) {
                unique.append(v)
            }
            return setRow(unique.map { MathExpr.number($0).row })
        }
        let given = setRow(found.map { pointRow($0.x, $0.y) })
        let swapped: [(x: Num, y: Num)] = found.map { (x: $0.y, y: $0.x) }
        let domain = numberSet(found.map { $0.x })
        let range = numberSet(found.map { $0.y })
        let repeatedX = repeated(found)
        let functionNote = repeatedX.map { "Not a function: x = \($0.plainText) has two y-values" }
            ?? "It's a function: each x has just one y"

        if asksFunction && !asksInverse {
            var steps = StepList()
            steps.add("A function never pairs one x with two different y-values", given)
            let answer = repeatedX == nil ? "Yes, it's a function" : "No, it's not a function"
            return MathSolution(problem: given, steps: steps.steps, answer: MathRow.text(answer), answerText: answer,
                                notes: [functionNote, "Domain: " + domain.plainText, "Range: " + range.plainText])
        }
        if (asksDomain || asksRange) && !asksInverse {
            var steps = StepList()
            let domainRow = MathRow.text("Domain: ") + domain
            let rangeRow = MathRow.text("Range: ") + range
            if asksDomain { steps.add("The domain is every x-value", domainRow) }
            if asksRange { steps.add("The range is every y-value", rangeRow) }
            let answer = asksDomain && asksRange ? MathRow.text("Domain ") + domain + MathRow.text(", range ") + range
                : asksDomain ? domainRow : rangeRow
            return MathSolution(problem: given, steps: steps.steps, answer: answer, answerText: answer.plainText,
                                notes: [functionNote])
        }
        let inverse = setRow(swapped.map { pointRow($0.x, $0.y) })
        var steps = StepList()
        steps.add("Swap x and y in every pair", inverse)
        steps.add("The domain and range trade places", MathRow.text("Domain ") + range + MathRow.text(", range ") + domain)
        let inverseNote = repeated(swapped).map { "The inverse isn't a function: x = \($0.plainText) has two y-values" }
            ?? "The inverse is a function"
        return MathSolution(problem: MathRow.text("Inverse of ") + given, steps: steps.steps, answer: inverse,
                            answerText: inverse.plainText,
                            notes: ["Domain " + range.plainText + ", range " + domain.plainText, inverseNote])
    }

    // MARK: f(x), g(x): inverses and combining

    /// Every f(x) = …, g(x) = … and h(x) = … in the problem, and the rest of the text without them.
    private static func functionDefinitions(_ text: String) -> (definitions: [FunctionDefinition], rest: String) {
        let pattern = #"\b([fgh])\s*\(\s*([a-z])\s*\)\s*=\s*([^,;=?]+?)\s*(?=[,;?]|\.\s|\band\b|\bfind\b|\bwhen\b|\bif\b|\bat\b|\bare\b|\binverses?\b|\bshow\b|\bverify\b|\bprove\b|$)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return ([], text) }
        var definitions: [FunctionDefinition] = []
        var rest = ""
        var cursor = text.startIndex
        for match in regex.matches(in: text, options: [], range: NSRange(text.startIndex..., in: text)) {
            guard let whole = Range(match.range, in: text), let nameRange = Range(match.range(at: 1), in: text),
                  let letterRange = Range(match.range(at: 2), in: text), let bodyRange = Range(match.range(at: 3), in: text),
                  whole.lowerBound >= cursor
            else { continue }
            let bodyText = String(text[bodyRange])
            guard let body = try? MathParser.parse(bodyText) else { continue }
            definitions.append(FunctionDefinition(name: String(text[nameRange]).lowercased(),
                                                  letter: String(text[letterRange]).lowercased(),
                                                  body: body, bodyText: bodyText))
            rest.append(contentsOf: text[cursor..<whole.lowerBound])
            rest.append(" ")
            cursor = whole.upperBound
        }
        rest.append(contentsOf: text[cursor...])
        return (definitions, rest)
    }

    private static func definitionsRow(_ definitions: [FunctionDefinition]) -> MathRow {
        var row = MathRow()
        var seen: Set<String> = []
        for d in definitions where !seen.contains(d.name) {
            seen.insert(d.name)
            if !row.items.isEmpty { row = row + MathRow.text(",  ") }
            row = row + d.row
        }
        return row
    }

    /// f(x) = 3x + 1 with f⁻¹(x) or "inverse"; f and g: are they inverses?; f(g(x)), (f∘g)(x), (f + g)(x), g(2).
    fileprivate static func functionsRequest(_ text: String) throws -> MathSolution? {
        let (definitions, rest) = functionDefinitions(text)
        let names = definitions.map { $0.name }
        guard Set(names).count == names.count else { return nil }
        let mark = #"(?:⁻¹|\^\s*\(?\s*[−-]\s*1\s*\)?)"#
        guard !definitions.isEmpty else { return try inverseWithoutName(text, mark: mark) }
        var byName: [String: FunctionDefinition] = [:]
        for d in definitions { byName[d.name] = d }
        if has(#"\binverses?\b|\b[fgh]\s*"# + mark, rest) {
            if let g = groups(#"\b([fgh])\s*"# + mark, rest) ?? groups(#"\binverse\s+of\s+([fgh])\b"#, rest),
               let d = byName[g[0].lowercased()] {
                return try inverseFunction(name: d.name, letter: d.letter, body: d.body)
            }
            if definitions.count == 1 {
                let d = definitions[0]
                return try inverseFunction(name: d.name, letter: d.letter, body: d.body)
            }
            return try inverseCheck(definitions[0], definitions[1])
        }
        // "show (f∘g)(x) = x and (g∘f)(x) = x", "verify f(g(x)) = x": that's checking they're inverses.
        let undoes = #"\(\s*[fgh]\s*(?:∘|°|o)\s*[fgh]\s*\)\s*\(\s*[a-z]\s*\)\s*=\s*[a-z]\b|\b[fgh]\s*\(\s*[fgh]\s*\(\s*[a-z]\s*\)\s*\)\s*=\s*[a-z]\b"#
        if definitions.count >= 2, has(undoes, rest) || has(#"\b(?:show|verify|prove|check|confirm)\b.*(?:∘|°|\b[fgh]\s*\(\s*[fgh]\s*\()"#, rest) {
            return try inverseCheck(definitions[0], definitions[1])
        }
        if let found = try combination(rest, byName) { return found }
        guard definitions.count >= 2 else { return nil }
        // f and g given, then g(2): work out that one.
        for d in definitions where has(#"\b\#(d.name)\s*\(\s*[^()]+?\s*\)"#, rest) {
            return try functionNotation("\(d.name)(\(d.letter)) = \(d.bodyText), " + rest)
        }
        return try inverseCheck(definitions[0], definitions[1])
    }

    /// "inverse of y = 2x + 3", "inverse of 2x + 3", "y = 2x + 3, f⁻¹(x)".
    private static func inverseWithoutName(_ text: String, mark: String) throws -> MathSolution? {
        let explicit = groups(#"\b([fgh])\s*"# + mark, text)
        guard explicit != nil || has(#"\binverse\b"#, text) else { return nil }
        var body = replacingMatches(of: #"\b[fgh]\s*"# + mark + #"\s*(?:\(\s*[a-z]\s*\))?"#, in: text, with: " ")
        body = replacingMatches(of: #"\b(?:find|the|what|is|an|inverse|of|function|for|and)\b|[,;:]"#, in: body, with: " ")
        body = replacingMatches(of: #"^\s*y\s*=\s*"#, in: body, with: "")
        body = body.trimmingCharacters(in: .whitespaces)
        guard !body.isEmpty else {
            if explicit != nil { throw CalcError.syntax("Type a function first, like f(x) = 2x + 3") }
            return nil
        }
        guard !body.contains("="), let expr = try? MathParser.parse(body) else { return nil }
        let letters = expr.variables
        guard letters.count == 1, let letter = letters.first else { return nil }
        return try inverseFunction(name: explicit.map { $0[0].lowercased() }, letter: letter, body: expr)
    }

    /// f(x) = 3x + 1 → f⁻¹(x) = (x − 1)/3: write y for f(x), swap x and y, then get y by itself.
    fileprivate static func inverseFunction(name: String?, letter v: String, body: MathExpr) throws -> MathSolution {
        guard v != "y", !body.variables.contains("y") else {
            throw CalcError.syntax("Write it with x, like f(x) = 2x + 3")
        }
        guard body.variables.contains(v) else { throw CalcError.syntax("A constant function has no inverse") }
        guard body.variables.count == 1 else { throw CalcError.syntax("Use just one letter, like f(x) = 2x + 3") }
        let y = MathExpr.variable("y")
        let x = MathExpr.variable(v)
        let defined = name.map { MathRow.text("\($0)(\(v)) = ") + body.row } ?? MathExpr.equationRow(y, body)
        var steps = StepList()
        if let name { steps.add("Write y for \(name)(\(v))", MathExpr.equationRow(y, body)) }
        let swappedBody = plugIn(body, letter: v, with: y)
        let swappedRow = MathExpr.equationRow(x, swappedBody)
        steps.add("Swap \(v) and y", swappedRow)

        var answerRow: MathRow
        var answerExpr: MathExpr? = nil
        var plusMinus = false
        var work = steps
        // Undo one operation at a time when y is in one place; otherwise solve it as a formula.
        if let found = isolated("y", in: swappedBody, equals: x, steps: &work) {
            steps = work
            plusMinus = found.plusMinus
            answerExpr = plusMinus ? nil : found.value
            answerRow = y.row + MathRow.text(plusMinus ? " = ±" : " = ") + found.value.row
        } else if let solved = try? literalEquation(x, swappedBody, target: "y") {
            for step in solved.steps where step.math != swappedRow { steps.add(step.explanation, step.math) }
            answerRow = solved.answer
            plusMinus = solved.answerText.contains("±")
            // y = x/3 − 1/3 reads better as y = (x − 1)/3.
            if !plusMinus, let p = try? mpoly(swappedBody), p.degree(in: "y") == 1,
               let a = p.coefficient(of: "y", power: 1).constantValue, !a.isZero, let scale = try? Num.one.divided(by: a) {
                let result = MPoly.letter(v).minus(p.coefficient(of: "y", power: 0)).scaled(by: scale)
                if let nice = niceForm(result, order: [v]) {
                    answerExpr = nice
                    answerRow = MathExpr.equationRow(y, nice)
                    steps.add("Write it over one bottom", answerRow)
                } else {
                    answerExpr = mpolyExpression(result, order: [v])
                }
            }
        } else {
            throw CalcError.syntax("I can't find the inverse of that one")
        }
        if let name, case .text("y")? = answerRow.items.first {
            let inverseName = "\(name)⁻¹(\(v))"
            answerRow.items[0] = .text(inverseName)
            steps.add("y is the inverse, so write \(inverseName) for it", answerRow)
        }
        var notes: [String] = []
        if plusMinus {
            notes.append("With ±, the inverse isn't a function; keep one sign by limiting the domain, like x ≥ 0")
        }
        if let answerExpr, let name, sameAsLetter(plugIn(body, letter: v, with: answerExpr), v) {
            notes.append("\(name)(\(name)⁻¹(\(v))) = \(v) ✓")
        }
        return MathSolution(problem: MathRow.text("Inverse of ") + defined, steps: steps.steps, answer: answerRow,
                            answerText: answerRow.plainText, notes: notes)
    }

    /// Gets t by itself when it's in just one place, undoing what's around it from the outside in:
    /// x = y³ + 2 → y = ∛(x − 2);  x = 2ʸ → y = log₂(x);  x = √(y − 3) → y = x² + 3.
    private static func isolated(_ t: String, in side: MathExpr, equals other: MathExpr, steps: inout StepList)
        -> (value: MathExpr, plusMinus: Bool)? {
        func occurrences(_ e: MathExpr) -> Int {
            if case .variable(let name) = e { return name == t ? 1 : 0 }
            return e.children.reduce(0) { $0 + occurrences($1) }
        }
        func holds(_ e: MathExpr) -> Bool { e.variables.contains(t) }
        func asBase(_ e: MathExpr) -> MathExpr { e.precedence < 6 || splitRoot(e) != nil ? .group(e) : e }
        guard occurrences(side) == 1 else { return nil }
        var current = stripped(side)
        var value = other
        var plusMinus = false
        var work = steps
        for _ in 0..<30 {
            if case .variable(let name) = current, name == t {
                steps = work
                return (value, plusMinus)
            }
            let explanation: String
            switch current {
            case .group(let inner):
                current = inner
                continue
            case .add(let a, let b):
                let (inner, part) = holds(a) ? (a, b) : (b, a)
                if let positive = part.withoutLeadingMinus {
                    value = plusMinus ? .plusMinus(positive, value) : .add(value, positive)
                    explanation = "Add \(positive.row.plainText) to both sides"
                } else {
                    value = plusMinus ? .plusMinus(.negate(part), value) : .subtract(value, part)
                    explanation = "Subtract \(part.row.plainText) from both sides"
                }
                plusMinus = false
                current = inner
            case .subtract(let a, let b):
                if holds(a) {
                    value = plusMinus ? .plusMinus(b, value) : .add(value, b)
                    explanation = "Add \(b.row.plainText) to both sides"
                    current = a
                } else {
                    value = plusMinus ? .plusMinus(a, value) : .subtract(a, value)
                    explanation = "Rearrange so it's on its own: take the other side from \(a.row.plainText)"
                    current = b
                }
                plusMinus = false
            case .negate(let a):
                value = .negate(value)
                explanation = "Multiply both sides by −1"
                current = a
            case .multiply(let a, let b, _):
                let (inner, k) = holds(a) ? (a, b) : (b, a)
                guard !holds(k) else { return nil }
                let number: Num? = k.variables.isEmpty ? (try? evaluate(k)) : nil
                if let r = number?.rational, !r.isInteger, let flipped = r.reciprocal {
                    value = .multiply(.number(.exact(flipped)), value, implicit: true)
                    explanation = "Multiply both sides by \(Num.exact(flipped).plainText)"
                } else {
                    value = .fraction(value, k)
                    explanation = "Divide both sides by \(k.row.plainText)"
                }
                current = inner
            case .fraction(let a, let b), .divide(let a, let b):
                if holds(a) {
                    guard !holds(b) else { return nil }
                    value = .multiply(value, b, implicit: false)
                    explanation = "Multiply both sides by \(b.row.plainText)"
                    current = a
                } else {
                    explanation = "Multiply both sides by \(b.row.plainText), then divide by \(value.row.plainText)"
                    value = .fraction(a, value)
                    current = b
                }
            case .power(let base, let exponent):
                if holds(base) {
                    guard !plusMinus, exponent.variables.isEmpty, let r = (try? evaluate(exponent))?.rational else { return nil }
                    if r.isInteger {
                        let k = r.numerator
                        guard k >= 2 else { return nil }
                        value = rootExpression(value, index: k)
                        if k % 2 == 0 { plusMinus = true }
                        explanation = "Take the \(rootWord(k)) of both sides"
                    } else {
                        // y^(2/3) = x − 1 → y = ±(x − 1)^(3/2): raise both sides to the flipped power.
                        guard r.denominator <= 8, abs(r.numerator) <= 8, let flipped = r.reciprocal else { return nil }
                        value = .power(asBase(value), .number(.exact(flipped)))
                        if r.numerator % 2 == 0 { plusMinus = true }
                        explanation = "Raise both sides to the power \(flipped.plainText), the flip of \(r.plainText)"
                    }
                    current = base
                } else if !base.variables.isEmpty {
                    // (1 + r)ⁿ = a/p → n = ln(a/p)/ln(1 + r)
                    value = .fraction(.function("ln", value), .function("ln", stripped(base)))
                    explanation = "Take ln of both sides and divide by ln(\(stripped(base).row.plainText))"
                    current = exponent
                } else {
                    guard let b = try? evaluate(base), b.double > 0, !b.isOne else { return nil }
                    if base == .constant("e") {
                        value = .function("ln", value)
                        explanation = "Take ln of both sides"
                    } else if let whole = b.integer {
                        value = .function(whole == 10 ? "log" : "log_\(whole)", value)
                        explanation = whole == 10 ? "Take log of both sides" : "Take log base \(whole) of both sides"
                    } else {
                        value = .fraction(.function("ln", value), .function("ln", base))
                        explanation = "Take ln of both sides and divide by ln(\(b.plainText))"
                    }
                    current = exponent
                }
            case .root(let inside):
                guard !plusMinus else { return nil }
                value = .power(asBase(value), .number(.integer(2)))
                explanation = "Square both sides"
                current = inside
            case .function(let name, let inside):
                guard !plusMinus else { return nil }
                if let n = MathExpr.rootIndex(name) {
                    value = .power(asBase(value), .number(.integer(n)))
                    explanation = n == 3 ? "Cube both sides" : "Raise both sides to the power \(n)"
                } else if isLog(name) {
                    let base: MathExpr = name == "ln" ? .constant("e") : .number(logBaseValue(name))
                    value = .power(base, value)
                    explanation = "Rewrite as a power of \(base.row.plainText)"
                } else {
                    return nil
                }
                current = inside
            default:
                return nil
            }
            value = neat(value)
            current = stripped(current)
            work.add(explanation, current.row + MathRow.text(plusMinus ? " = ±" : " = ") + value.row)
        }
        return nil
    }

    /// A formula with the letter in one place, like a = p(1 + r)ⁿ for n: undo each operation around it.
    fileprivate static func literalByUndoing(_ left: MathExpr, _ right: MathExpr, target t: String) -> MathSolution? {
        let problem = MathExpr.equationRow(left, right)
        let leftHas = left.variables.contains(t)
        guard leftHas != right.variables.contains(t) else { return nil }
        var steps = StepList()
        guard let found = isolated(t, in: leftHas ? left : right, equals: leftHas ? right : left, steps: &steps) else { return nil }
        let answer = MathExpr.variable(t).row + MathRow.text(found.plusMinus ? " = ±" : " = ") + found.value.row
        return MathSolution(problem: problem, steps: steps.steps, answer: answer, answerText: answer.plainText)
    }

    private static func hasConstant(_ e: MathExpr) -> Bool {
        if case .constant = e { return true }
        return e.children.contains { hasConstant($0) }
    }

    private static func hasPowerOfSum(_ e: MathExpr) -> Bool {
        if case .power(let base, _) = e {
            switch stripped(base) {
            case .add, .subtract: return true
            default: break
            }
        }
        return e.children.contains { hasPowerOfSum($0) }
    }

    /// Several terms over one bottom: x/3 − 1/3 → (x − 1)/3. Nil when there's no shared bottom.
    private static func niceForm(_ p: MPoly, order: [String]) -> MathExpr? {
        guard p.termCount >= 2 else { return nil }
        var d = 1
        for k in p.terms.values where !k.isZero {
            guard let r = k.rational, let next = Rational.lcm(d, r.denominator) else { return nil }
            d = next
        }
        guard d > 1 else { return nil }
        return .fraction(mpolyExpression(p.scaled(by: .integer(d)), order: order), .number(.integer(d)))
    }

    /// Tidies one side while undoing: 3 × (x − 2) → 3x − 6 and x/3 − 1/3 → (x − 1)/3; (x − 3)² and roots stay.
    private static func neat(_ e: MathExpr) -> MathExpr {
        if !hasPowerOfSum(e), !hasConstant(e), let p = try? mpoly(e) {
            let order = letterOrder([e])
            return niceForm(p, order: order) ?? mpolyExpression(p, order: order)
        }
        return e.withChildren(e.children.map { neat($0) })
    }

    /// (∛u)³ = u and ∛(u³) = u, so a function and its inverse cancel.
    private static func undoneRoots(_ e: MathExpr) -> MathExpr {
        let node = e.withChildren(e.children.map { undoneRoots($0) })
        if case .power(let base, let exponent) = node, exponent.variables.isEmpty,
           let k = (try? evaluate(exponent))?.integer, let split = splitRoot(stripped(base)), split.index == k {
            return split.inside
        }
        if let split = splitRoot(node), case .power(let base, let exponent) = stripped(split.inside),
           exponent.variables.isEmpty, let k = (try? evaluate(exponent))?.integer, k == split.index {
            return base
        }
        return node
    }

    /// Simplifies a filled-in function: 3((x − 1)/3) + 1 → x, (2x + 1)² → 4x² + 4x + 1. Nil when nothing changes.
    private static func tidiedExpression(_ e: MathExpr) -> MathExpr? {
        let result = tidiedParts(undoneRoots(e))
        return result.row.plainText == e.row.plainText ? nil : result
    }

    private static func tidiedParts(_ e: MathExpr) -> MathExpr {
        guard !hasConstant(e) else { return undoneRoots(e.withChildren(e.children.map { tidiedParts($0) })) }
        if e.variables.isEmpty, let n = try? evaluate(e) { return .number(n) }
        let order = letterOrder([e])
        if let p = try? mpoly(e) { return niceForm(p, order: order) ?? mpolyExpression(p, order: order) }
        if let f = try? mfraction(e) {
            let c = cancelled(f)
            if let k = c.bottom.constantValue, !k.isZero, let scale = try? Num.one.divided(by: k) {
                return mpolyExpression(c.top.scaled(by: scale), order: order)
            }
            return .fraction(mpolyExpression(c.top, order: order), mpolyExpression(c.bottom, order: order))
        }
        let rebuilt = undoneRoots(e.withChildren(e.children.map { tidiedParts($0) }))
        // (8x³)^(2/3) = 4x²
        if let whole = wholePowerTerm(rebuilt) { return whole }
        // (8x³)^(2/3) + 1 became 4x² + 1, which can now be tidied as a whole.
        if rebuilt.row.plainText != e.row.plainText, !hasConstant(rebuilt), let p = try? mpoly(rebuilt) {
            return niceForm(p, order: order) ?? mpolyExpression(p, order: order)
        }
        return rebuilt
    }

    /// The body with `value` in place of the letter, bracketed the way it's written by hand: 3((x − 1)/3) + 1.
    private static func plugIn(_ body: MathExpr, letter v: String, with value: MathExpr) -> MathExpr {
        func isLetter(_ e: MathExpr) -> Bool {
            if case .variable(let name) = e { return name == v }
            return false
        }
        if isLetter(body) { return value }
        let children = body.children.enumerated().map { pair -> MathExpr in
            guard isLetter(pair.element) else { return plugIn(pair.element, letter: v, with: value) }
            switch body {
            case .add, .subtract:
                return value.precedence == 1 ? .group(value) : value
            case .multiply(_, _, let implicit):
                return implicit && !value.canFollowImplicitly ? .group(value) : value
            case .power:
                return pair.offset == 0 && (value.precedence < 6 || splitRoot(value) != nil) ? .group(value) : value
            default:
                return value
            }
        }
        return body.withChildren(children)
    }

    /// True when e works out to the letter itself at a few test values: 3((x − 1)/3) + 1 is x.
    private static func sameAsLetter(_ e: MathExpr, _ v: String) -> Bool {
        guard e.variables == [v] else { return false }
        var tested = 0
        for t in [0.37, 1.3, 2.9, 5.1] {
            guard let value = try? evaluate(e, x: .approx(t)) else { continue }
            guard abs(value.double - t) < 1e-9 * max(1, abs(t)) else { return false }
            tested += 1
        }
        return tested >= 2
    }

    /// f(x) = 3x + 1 and g(x) = (x − 1)/3: f(g(x)) and g(f(x)) both give x, so they're inverses.
    private static func inverseCheck(_ f: FunctionDefinition, _ g: FunctionDefinition) throws -> MathSolution {
        var steps = StepList()
        var results: [(label: String, expr: MathExpr, isX: Bool)] = []
        let x = MathExpr.variable("x")
        for (outer, inner) in [(f, g), (g, f)] {
            let label = "\(outer.name)(\(inner.name)(x))"
            let innerExpr = plugIn(inner.body, letter: inner.letter, with: x)
            let filled = plugIn(outer.body, letter: outer.letter, with: innerExpr)
            steps.add("Put \(inner.name)(x) into \(outer.name): replace \(outer.letter) with \(innerExpr.row.plainText)",
                      MathRow.text(label + " = ") + filled.row)
            let tidied = tidiedExpression(filled) ?? filled
            let isX = stripped(tidied) == x || sameAsLetter(tidied, "x")
            // When it comes back to x, say so even if it doesn't tidy up on its own: 2((4 + ∛4x)/2 − 2)³ = x.
            let result = isX ? x : tidied
            if result.row != filled.row { steps.add("Simplify", MathRow.text(label + " = ") + result.row) }
            results.append((label, result, isX))
        }
        let both = results.allSatisfy { $0.isX }
        let answer = both ? "Yes, they're inverses" : "No, they're not inverses"
        var notes = results.map { "\($0.label) = \($0.expr.row.plainText)" + ($0.isX ? " ✓" : "") }
        notes.append(both ? "Each one undoes the other"
                     : "Inverses need \(f.name)(\(g.name)(x)) = x and \(g.name)(\(f.name)(x)) = x")
        return MathSolution(problem: definitionsRow([f, g]), steps: steps.steps, answer: MathRow.text(answer),
                            answerText: answer, notes: notes)
    }

    /// f(g(x)): put g into f. With a number, f(g(3)), work out g(3) first.
    private static func composition(_ outer: FunctionDefinition, _ inner: FunctionDefinition, argumentText: String,
                                    label written: String? = nil) throws -> MathSolution {
        let argument = try MathParser.parse(argumentText)
        let label = written ?? "\(outer.name)(\(inner.name)(\(argument.row.plainText)))"
        let problem = definitionsRow([outer, inner]) + MathRow.text(",  " + label)
        var steps = StepList()
        if argument.variables.isEmpty {
            let a = try evaluate(argument)
            let innerFilled = substitute(inner.body, variable: inner.letter, with: a)
            let innerResult = try calculate(innerFilled)
            guard let innerValue = innerResult.number else { throw CalcError.syntax("Can't work that out") }
            steps.add("Work out the inside first: \(inner.name)(\(a.plainText))",
                      MathRow.text("\(inner.name)(\(a.plainText)) = ") + innerFilled.row + MathRow.text(" = ") + innerResult.answer)
            let outerFilled = substitute(outer.body, variable: outer.letter, with: innerValue)
            let outerResult = try calculate(outerFilled)
            steps.add("Put \(innerValue.plainText) into \(outer.name)",
                      MathRow.text("\(outer.name)(\(innerValue.plainText)) = ") + outerFilled.row + MathRow.text(" = ") + outerResult.answer)
            let answer = MathRow.text(label + " = ") + outerResult.answer
            return MathSolution(problem: problem, steps: steps.steps, answer: answer, answerText: answer.plainText,
                                notes: outerResult.notes, value: outerResult.value, number: outerResult.number)
        }
        let innerExpr = plugIn(inner.body, letter: inner.letter, with: argument)
        let filled = plugIn(outer.body, letter: outer.letter, with: innerExpr)
        steps.add("Put \(inner.name)(\(argument.row.plainText)) into \(outer.name): replace \(outer.letter) with \(innerExpr.row.plainText)",
                  MathRow.text(label + " = ") + filled.row)
        let result = tidiedExpression(filled) ?? filled
        if result.row != filled.row { steps.add("Simplify", MathRow.text(label + " = ") + result.row) }
        let answer = MathRow.text(label + " = ") + result.row
        return MathSolution(problem: problem, steps: steps.steps, answer: answer, answerText: answer.plainText)
    }

    /// (f + g)(x), (f − g)(x), (f × g)(x), (f/g)(x), or f(2) + g(2).
    private static func combined(_ f: FunctionDefinition, _ symbol: String, _ g: FunctionDefinition, argumentText: String,
                                 label: String) throws -> MathSolution {
        let op: String
        switch symbol {
        case "-", "−": op = "−"
        case "*", "·", "×": op = "×"
        case "/", "÷": op = "/"
        default: op = "+"
        }
        func join(_ a: MathExpr, _ b: MathExpr) -> MathExpr {
            switch op {
            case "−": return .subtract(a, b)
            case "×": return .multiply(a, b, implicit: false)
            case "/": return .fraction(a, b)
            default: return .add(a, b)
            }
        }
        let argument = try MathParser.parse(argumentText)
        let shownArgument = argument.row.plainText
        let problem = definitionsRow([f, g]) + MathRow.text(",  " + label)
        var steps = StepList()
        if argument.variables.isEmpty {
            let a = try evaluate(argument)
            let fa = try calculate(substitute(f.body, variable: f.letter, with: a))
            let ga = try calculate(substitute(g.body, variable: g.letter, with: a))
            guard let fv = fa.number, let gv = ga.number else { throw CalcError.syntax("Can't work that out") }
            let joined = join(.number(fv), .number(gv))
            steps.add("Work out \(f.name)(\(shownArgument)) = \(fv.plainText) and \(g.name)(\(shownArgument)) = \(gv.plainText)",
                      MathRow.text(label + " = ") + joined.row)
            let result = try calculate(joined)
            let answer = MathRow.text(label + " = ") + result.answer
            return MathSolution(problem: problem, steps: steps.steps, answer: answer, answerText: answer.plainText,
                                notes: result.notes, value: result.value, number: result.number)
        }
        let joined = join(plugIn(f.body, letter: f.letter, with: argument), plugIn(g.body, letter: g.letter, with: argument))
        steps.add("Put the two together: \(f.name)(\(shownArgument)) \(op) \(g.name)(\(shownArgument))",
                  MathRow.text(label + " = ") + joined.row)
        let result = tidiedExpression(joined) ?? joined
        if result.row != joined.row { steps.add("Simplify", MathRow.text(label + " = ") + result.row) }
        let answer = MathRow.text(label + " = ") + result.row
        return MathSolution(problem: problem, steps: steps.steps, answer: answer, answerText: answer.plainText)
    }

    /// f(g(x)), (f∘g)(x), (f + g)(x) and f(x) + g(x) in what's left after the definitions.
    private static func combination(_ rest: String, _ byName: [String: FunctionDefinition]) throws -> MathSolution? {
        if let g = groups(#"\b([fgh])\s*\(\s*([fgh])\s*\(\s*([^()]+?)\s*\)\s*\)"#, rest),
           let outer = byName[g[0].lowercased()], let inner = byName[g[1].lowercased()] {
            return try composition(outer, inner, argumentText: g[2])
        }
        if let g = groups(#"\(\s*([fgh])\s*(?:∘|°|o)\s*([fgh])\s*\)\s*\(\s*([^()]+?)\s*\)"#, rest),
           let outer = byName[g[0].lowercased()], let inner = byName[g[1].lowercased()] {
            return try composition(outer, inner, argumentText: g[2], label: "(\(outer.name)∘\(inner.name))(\(g[2]))")
        }
        // (gh)(1) is g times h.
        if let g = groups(#"\(\s*([fgh])\s*([fgh])\s*\)\s*\(\s*([^()]+?)\s*\)"#, rest),
           let f = byName[g[0].lowercased()], let h = byName[g[1].lowercased()] {
            return try combined(f, "×", h, argumentText: g[2], label: "(\(f.name) × \(h.name))(\(g[2]))")
        }
        if let g = groups(#"\(\s*([fgh])\s*([+−\-×*·/÷])\s*([fgh])\s*\)\s*\(\s*([^()]+?)\s*\)"#, rest),
           let f = byName[g[0].lowercased()], let h = byName[g[2].lowercased()] {
            let shown = g[1] == "-" ? "−" : g[1] == "*" || g[1] == "·" ? "×" : g[1] == "÷" ? "/" : g[1]
            let label = shown == "/" ? "(\(f.name)/\(h.name))(\(g[3]))" : "(\(f.name) \(shown) \(h.name))(\(g[3]))"
            return try combined(f, g[1], h, argumentText: g[3], label: label)
        }
        if let g = groups(#"\b([fgh])\s*\(\s*([^()]+?)\s*\)\s*([+−\-×*·/÷])\s*([fgh])\s*\(\s*([^()]+?)\s*\)"#, rest),
           g[1] == g[4], let f = byName[g[0].lowercased()], let h = byName[g[3].lowercased()] {
            let shown = g[2] == "-" ? "−" : g[2] == "*" || g[2] == "·" ? "×" : g[2] == "÷" ? "/" : g[2]
            return try combined(f, g[2], h, argumentText: g[1], label: "\(f.name)(\(g[1])) \(shown) \(h.name)(\(g[1]))")
        }
        let call = #"(?:\d+(?:\.\d+)?\s*)?[fgh]\s*\(\s*[^()]+?\s*\)"#
        if let written = groups(#"((?:[−-]\s*)?"# + call + #"(?:\s*[+−\-]\s*"# + call + #")*)"#, rest)?.first,
           has(#"\d\s*[fgh]\s*\(|[+−\-]\s*\d*\s*[fgh]\s*\("#, written) {
            return try linearCombination(written, byName)
        }
        return nil
    }

    /// 3f(x) − 4g(x): put each function in, then multiply out. With a number, 3f(2) − 4g(2), work each one out first.
    private static func linearCombination(_ written: String, _ byName: [String: FunctionDefinition]) throws -> MathSolution? {
        guard let regex = try? NSRegularExpression(pattern: #"([fgh])\s*\(\s*([^()]+?)\s*\)"#, options: [.caseInsensitive]) else { return nil }
        let ns = written as NSString
        let matches = regex.matches(in: written, range: NSRange(location: 0, length: ns.length))
        var argumentText: String? = nil
        var used: [FunctionDefinition] = []
        for match in matches {
            let name = ns.substring(with: match.range(at: 1)).lowercased()
            let arg = ns.substring(with: match.range(at: 2))
            guard let d = byName[name], argumentText == nil || argumentText == arg else { return nil }
            argumentText = arg
            if !used.contains(where: { $0.name == name }) { used.append(d) }
        }
        guard let argumentText, !matches.isEmpty else { return nil }
        let argument = try MathParser.parse(argumentText)
        let shownArgument = argument.row.plainText
        var pieces: [String: String] = [:]
        var worked: [String] = []
        for d in used {
            let piece = plugIn(d.body, letter: d.letter, with: argument).row.plainText
            pieces[d.name] = piece
            worked.append("\(d.name)(\(shownArgument)) = \(piece)")
        }
        var text = written
        for match in matches.reversed() {
            let name = ns.substring(with: match.range(at: 1)).lowercased()
            guard let piece = pieces[name], let range = Range(match.range, in: text) else { return nil }
            text.replaceSubrange(range, with: "(" + piece + ")")
        }
        var label = replacingMatches(of: #"\s*([+−\-])\s*"#, in: written.replacingOccurrences(of: "-", with: "−"), with: " $1 ")
        label = replacingMatches(of: #"\s+"#, in: label, with: " ").trimmingCharacters(in: .whitespaces)
        if label.hasPrefix("− ") { label = "−" + label.dropFirst(2) }
        let joined = try MathParser.parse(text)
        let front = MathRow.text(label + " = ")
        let problem = definitionsRow(used) + MathRow.text(",  " + label)
        var steps = StepList()
        steps.add("Put in " + worked.joined(separator: " and "), front + joined.row)
        let result = tidiedExpression(joined) ?? joined
        if result.row != joined.row { steps.add("Multiply out and collect like terms", front + result.row) }
        let answer = front + result.row
        return MathSolution(problem: problem, steps: steps.steps, answer: answer, answerText: answer.plainText)
    }
}

// MARK: - Fraction powers: 7^(1/2) = √7, 343^(−4/3) = 1/2401, (9n⁴)^(1/2) = 3n², (√10)³ = 10^(3/2)

/// A number, letter or bracket to a power that may be a fraction: the (5x) and −5/4 in (5x)^(−5/4).
private struct PowerPiece {
    let base: MathExpr
    var exponent: Rational
}

/// One term as bases and powers, each base kept as written: 3x^(1/2), and 1/(√(3k))⁵ is (3k)^(−5/2).
private struct PowerTerm {
    var negative = false
    var pieces: [PowerPiece] = []
    var hasRoot = false
    var hasFractionPower = false

    mutating func add(_ base: MathExpr, _ exponent: Rational) -> Bool {
        let key = base.row.plainText
        if let i = pieces.firstIndex(where: { $0.base.row.plainText == key }) {
            guard let total = pieces[i].exponent.adding(exponent) else { return false }
            pieces[i].exponent = total
        } else {
            pieces.append(PowerPiece(base: base, exponent: exponent))
        }
        return true
    }

    /// Plain numbers to whole powers go first, the way a term is written: 3√x.
    var ordered: [PowerPiece] {
        func leads(_ piece: PowerPiece) -> Bool {
            if case .number = piece.base { return piece.exponent.isInteger }
            return false
        }
        return pieces.filter(leads) + pieces.filter { !leads($0) }
    }
}

/// Every prime, letter and bracket in a term with its total power: (9n⁴)^(1/2) has 3¹ and n².
private struct PowerAtoms {
    var primes: [Int: Rational] = [:]
    var others: [(base: MathExpr, power: Rational)] = []

    mutating func addOther(_ base: MathExpr, _ power: Rational) -> Bool {
        let key = base.row.plainText
        if let i = others.firstIndex(where: { $0.base.row.plainText == key }) {
            guard let total = others[i].power.adding(power) else { return false }
            others[i].power = total
        } else {
            others.append((base: base, power: power))
        }
        return true
    }

    var isWhole: Bool {
        primes.values.allSatisfy(\.isInteger) && others.allSatisfy { $0.power.isInteger }
    }
}

/// Which way to write a term: with roots (√7) or with fraction powers (7^(1/2)).
private enum PowerForm {
    case radical, exponent
}

extension MathSolver {

    /// The power as an exact fraction when it's a plain number: 1/2, −5/4, 1.5.
    private static func exactExponent(_ e: MathExpr) -> Rational? {
        guard e.variables.isEmpty, let value = try? evaluate(e) else { return nil }
        return value.rational
    }

    /// x, 7 or (5x): a base, with brackets when it needs them.
    private static func powerBase(_ e: MathExpr) -> MathExpr {
        let s = stripped(e)
        return s.precedence < 6 ? .group(s) : s
    }

    /// A power that's a fraction with a small bottom: 1/2, −4/3, 1.5. (2^0.3 stays a decimal.)
    private static func hasFractionPower(_ e: MathExpr) -> Bool {
        if case .power(_, let exponent) = e, let k = exactExponent(exponent), !k.isInteger, k.denominator <= 8 {
            return true
        }
        return e.children.contains { hasFractionPower($0) }
    }

    /// Takes one term apart into bases and powers. False when it isn't one term: √x + 1, (x + 1)/x.
    private static func collectPowers(_ e: MathExpr, scale: Rational, into term: inout PowerTerm) -> Bool {
        switch e {
        case .group(let inner):
            return collectPowers(inner, scale: scale, into: &term)
        case .negate(let inner):
            term.negative.toggle()
            return collectPowers(inner, scale: scale, into: &term)
        case .number:
            return addPowerBase(e, scale, into: &term)
        case .variable:
            return term.add(e, scale)
        case .multiply(let a, let b, _):
            return collectPowers(a, scale: scale, into: &term) && collectPowers(b, scale: scale, into: &term)
        case .fraction(let a, let b), .divide(let a, let b):
            return collectPowers(a, scale: scale, into: &term) && collectPowers(b, scale: scale.negated, into: &term)
        case .power(let base, let exponent):
            guard let k = exactExponent(exponent), let total = scale.multiplied(by: k) else { return false }
            if !k.isInteger { term.hasFractionPower = true }
            if let root = splitRoot(stripped(base)) {
                // (∛(6x))⁴ is (6x)^(4/3).
                term.hasRoot = true
                guard let share = Rational(1, root.index), let t = total.multiplied(by: share) else { return false }
                return addPowerBase(root.inside, t, into: &term)
            }
            return addPowerBase(base, total, into: &term)
        default:
            guard let root = splitRoot(e), let share = Rational(1, root.index),
                  let t = scale.multiplied(by: share) else { return false }
            term.hasRoot = true
            return addPowerBase(root.inside, t, into: &term)
        }
    }

    /// The base of a power or root: a positive number, a letter, or a bracket. No minus signs: (−8)^(1/3) isn't handled here.
    private static func addPowerBase(_ base: MathExpr, _ exponent: Rational, into term: inout PowerTerm) -> Bool {
        let s = stripped(base)
        guard !s.startsWithMinus else { return false }
        if case .number(let n) = s {
            guard let r = n.rational, r.numerator > 0 else { return false }
            if r.numerator > 1, !term.add(.number(.integer(r.numerator)), exponent) { return false }
            if r.denominator > 1, !term.add(.number(.integer(r.denominator)), exponent.negated) { return false }
            return true
        }
        if case .variable = s { return term.add(s, exponent) }
        return term.add(powerBase(s), exponent)
    }

    /// Every prime, letter and bracket with its total power. False when something can't be split up.
    private static func collectAtoms(_ e: MathExpr, _ scale: Rational, into atoms: inout PowerAtoms) -> Bool {
        switch e {
        case .group(let inner):
            switch inner {
            case .add, .subtract: return atoms.addOther(e, scale)
            default: return collectAtoms(inner, scale, into: &atoms)
            }
        case .number(let n):
            guard let r = n.rational, r.numerator > 0 else { return false }
            return addPrimes(r.numerator, scale, into: &atoms) && addPrimes(r.denominator, scale.negated, into: &atoms)
        case .variable:
            return atoms.addOther(e, scale)
        case .multiply(let a, let b, _):
            return collectAtoms(a, scale, into: &atoms) && collectAtoms(b, scale, into: &atoms)
        case .fraction(let a, let b), .divide(let a, let b):
            return collectAtoms(a, scale, into: &atoms) && collectAtoms(b, scale.negated, into: &atoms)
        case .power(let base, let exponent):
            guard let k = exactExponent(exponent), let total = scale.multiplied(by: k) else { return false }
            return collectAtoms(base, total, into: &atoms)
        default:
            guard let root = splitRoot(e), let share = Rational(1, root.index),
                  let t = scale.multiplied(by: share) else { return false }
            return collectAtoms(root.inside, t, into: &atoms)
        }
    }

    private static func addPrimes(_ k: Int, _ scale: Rational, into atoms: inout PowerAtoms) -> Bool {
        guard k >= 1, k <= radicalLimit else { return false }
        for (p, count) in primeFactors(k) {
            guard let more = scale.multiplied(by: Rational(count)) else { return false }
            if let now = atoms.primes[p] {
                guard let total = now.adding(more) else { return false }
                atoms.primes[p] = total
            } else {
                atoms.primes[p] = more
            }
        }
        return true
    }

    /// Factors on top, factors underneath, and a minus in front.
    private static func assembled(_ top: [MathExpr], _ bottom: [MathExpr], negative: Bool) -> MathExpr {
        func product(_ factors: [MathExpr]) -> MathExpr? {
            guard var result = factors.first else { return nil }
            for factor in factors.dropFirst() { result = .multiply(result, factor, implicit: true) }
            return result
        }
        var result = product(top) ?? .number(.one)
        if let down = product(bottom) { result = .fraction(result, down) }
        return negative ? .negate(result) : result
    }

    /// The term built back from whole powers: 2⁻¹n⁻² is 1/(2n²). Nil when a power isn't whole.
    private static func wholeExpression(_ atoms: PowerAtoms, negative: Bool) -> (expr: MathExpr, number: Num?)? {
        guard atoms.isWhole else { return nil }
        var top = 1
        var bottom = 1
        for (p, power) in atoms.primes {
            let k = power.numerator
            guard k != 0 else { continue }
            guard let v = integerPower(p, abs(k)) else { return nil }
            if k > 0 {
                guard let t = Rational.checkedMultiply(top, v) else { return nil }
                top = t
            } else {
                guard let b = Rational.checkedMultiply(bottom, v) else { return nil }
                bottom = b
            }
        }
        var up: [MathExpr] = []
        var down: [MathExpr] = []
        for other in atoms.others {
            let k = other.power.numerator
            guard k != 0 else { continue }
            let factor: MathExpr = abs(k) == 1 ? other.base : .power(other.base, .number(.integer(abs(k))))
            if k > 0 { up.append(factor) } else { down.append(factor) }
        }
        if up.isEmpty && down.isEmpty {
            guard let r = Rational(top, bottom) else { return nil }
            let value = Num.exact(negative ? r.negated : r)
            return (.number(value), value)
        }
        let topFactors = (top != 1 ? [MathExpr.number(.integer(top))] : []) + up
        let bottomFactors = (bottom != 1 ? [MathExpr.number(.integer(bottom))] : []) + down
        return (assembled(topFactors, bottomFactors, negative: negative), nil)
    }

    private static func wholeForm(_ term: PowerTerm) -> (expr: MathExpr, number: Num?)? {
        var atoms = PowerAtoms()
        for piece in term.pieces {
            guard collectAtoms(piece.base, piece.exponent, into: &atoms) else { return nil }
        }
        return wholeExpression(atoms, negative: term.negative)
    }

    /// a^(m/n) written with a root, (ⁿ√a)ᵐ, and a negative power put under 1: (5x)^(−5/4) = 1/(∜5x)⁵.
    private static func radicalForm(_ term: PowerTerm) -> MathExpr {
        var top: [MathExpr] = []
        var bottom: [MathExpr] = []
        for piece in term.ordered {
            let p = piece.exponent.numerator
            let q = piece.exponent.denominator
            guard p != 0 else { continue }
            let m = abs(p)
            let core: MathExpr
            if q == 1 {
                core = m == 1 ? piece.base : .power(piece.base, .number(.integer(m)))
            } else {
                let root = rootExpression(stripped(piece.base), index: q)
                core = m == 1 ? root : .power(.group(root), .number(.integer(m)))
            }
            if p > 0 { top.append(core) } else { bottom.append(core) }
        }
        return assembled(top, bottom, negative: term.negative)
    }

    /// The same term with fraction powers instead of roots: 1/(√(3k))⁵ = (3k)^(−5/2).
    private static func exponentForm(_ term: PowerTerm) -> MathExpr {
        let factors: [MathExpr] = term.ordered.compactMap { piece in
            let r = piece.exponent
            if r.numerator == 0 { return nil }
            if r == Rational(1) { return piece.base }
            return .power(powerBase(piece.base), .number(.exact(r)))
        }
        return assembled(factors, [], negative: term.negative)
    }

    /// The term as a decimal, when it has no letters.
    private static func powerValue(_ term: PowerTerm) -> Double? {
        var result = 1.0
        for piece in term.pieces {
            guard piece.base.variables.isEmpty, let b = try? evaluate(piece.base) else { return nil }
            result *= pow(b.double, piece.exponent.doubleValue)
        }
        guard result.isFinite else { return nil }
        return term.negative ? -result : result
    }

    private static func decimalNotes(_ d: Double) -> [String] {
        ["≈ " + Num.approx(d).plainText, "Nearest hundredth: " + hundredthText(d)]
    }

    private static func rootWording(_ term: PowerTerm) -> String {
        let fraction = term.pieces.contains { !$0.exponent.isInteger }
        let negative = term.pieces.contains { $0.exponent.isNegative }
        let raised = term.pieces.contains { !$0.exponent.isInteger && abs($0.exponent.numerator) > 1 }
        switch (fraction, negative) {
        case (true, true): return "A negative power goes under 1, and the bottom of the power is the root"
        case (true, false): return raised ? "The bottom of the power is the root, the top is the power" : "The bottom of the power is the root"
        case (false, true): return "A negative power goes under 1"
        default: return "Write it with roots"
        }
    }

    /// With one piece the step shows that piece, like (∛6x)⁴ = (6x)^(4/3); otherwise the rule itself.
    private static func exponentWording(_ term: PowerTerm) -> String {
        let raised = term.pieces.contains { !$0.exponent.isInteger && abs($0.exponent.numerator) > 1 }
        var text = raised ? "The root's small number goes on the bottom of the power, the power on top"
            : "A root is a power with its small number on the bottom"
        if term.pieces.contains(where: { $0.exponent.isNegative }) { text += ", and 1 over it makes the power negative" }
        if term.pieces.count != 1 { text += raised ? ": (ⁿ√a)^m = a^(m/n)" : ": ⁿ√a = a^(1/n)" }
        return text
    }

    /// 343^(−4/3): write it with a root, take the root, then work out the power.
    private static func wholeSteps(_ term: PowerTerm, answer: MathExpr) -> StepList {
        var steps = StepList()
        let written = radicalForm(term)
        let detail = term.pieces.count == 1 ? ": " + exponentForm(term).row.plainText + " = " + written.row.plainText : ""
        steps.add(rootWording(term) + detail, written.row)
        var rootParts: [String] = []
        var powerParts: [String] = []
        var indices = Set<Int>()
        var top: [MathExpr] = []
        var bottom: [MathExpr] = []
        var worked = true
        for piece in term.ordered {
            let p = piece.exponent.numerator
            let q = piece.exponent.denominator
            guard p != 0 else { continue }
            let m = abs(p)
            var rootedAtoms = PowerAtoms()
            var poweredAtoms = PowerAtoms()
            guard let rootShare = Rational(1, q), let powerShare = Rational(m, q),
                  collectAtoms(piece.base, rootShare, into: &rootedAtoms),
                  collectAtoms(piece.base, powerShare, into: &poweredAtoms),
                  let rooted = wholeExpression(rootedAtoms, negative: false)?.expr,
                  let powered = wholeExpression(poweredAtoms, negative: false)?.expr else {
                worked = false
                break
            }
            if q > 1 {
                indices.insert(q)
                rootParts.append(rootExpression(stripped(piece.base), index: q).row.plainText + " = " + rooted.row.plainText)
            }
            var core = rooted
            if m > 1 {
                core = .power(powerBase(rooted), .number(.integer(m)))
                if core.row != powered.row { powerParts.append(core.row.plainText + " = " + powered.row.plainText) }
            }
            if p > 0 { top.append(core) } else { bottom.append(core) }
        }
        if worked && !rootParts.isEmpty {
            let middle = assembled(top, bottom, negative: term.negative)
            var what = "Take the roots"
            if indices.count == 1, let only = indices.first { what = "Take the \(rootWord(only))" }
            steps.add(what + ": " + rootParts.joined(separator: ", "), middle.row)
            if !powerParts.isEmpty {
                steps.add("Work out the power" + (powerParts.count > 1 ? "s" : "") + ": " + powerParts.joined(separator: ", "),
                          answer.row)
            } else if middle.row != answer.row {
                steps.add("Multiply", answer.row)
            }
        } else if written.row != answer.row {
            steps.add("Work it out", answer.row)
        }
        return steps
    }

    /// One term with fraction powers or roots that all come out whole: (8x³)^(2/3) = 4x², √(16x⁴) = 4x². Nil otherwise.
    fileprivate static func wholePowerTerm(_ e: MathExpr) -> MathExpr? {
        guard hasFractionPower(e) || hasRootSign(e) else { return nil }
        var term = PowerTerm()
        guard collectPowers(e, scale: Rational(1), into: &term), !term.pieces.isEmpty else { return nil }
        return wholeForm(term)?.expr
    }

    /// 7^(1/2) = √7, 36^(3/2) = 216, 343^(−4/3) = 1/2401, (9n⁴)^(1/2) = 3n², a^(6/5) = (⁵√a)⁶.
    fileprivate static func fractionPowers(_ e: MathExpr) -> MathSolution? {
        guard hasFractionPower(e) else { return nil }
        var term = PowerTerm()
        guard collectPowers(e, scale: Rational(1), into: &term), !term.pieces.isEmpty else { return nil }
        if let whole = wholeForm(term) {
            let steps = wholeSteps(term, answer: whole.expr)
            let extra = whole.number.map { notes(for: $0) } ?? []
            return MathSolution(problem: e.row, steps: steps.steps, answer: whole.expr.row, answerText: whole.expr.row.plainText,
                                notes: extra, value: whole.number?.double, number: whole.number)
        }
        return radicalSolution(e, term)
    }

    /// Written with roots: 4^(4/3) = (∛4)⁴, with its simplest form and decimal as notes.
    private static func radicalSolution(_ e: MathExpr, _ term: PowerTerm) -> MathSolution {
        let answer = radicalForm(term)
        var steps = StepList()
        if answer.row != e.row {
            let detail = term.pieces.count == 1 ? ": " + exponentForm(term).row.plainText + " = " + answer.row.plainText : ""
            steps.add(rootWording(term) + detail, answer.row)
        }
        var extra: [String] = []
        let whole = wholeForm(term)
        if let whole {
            if whole.expr.row != answer.row { extra.append("Simplified: " + whole.expr.row.plainText) }
        } else if term.pieces.count == 1, let piece = term.pieces.first, piece.exponent.numerator > 0, !piece.exponent.isInteger,
                  let simplest = try? simplifiedRadical(answer), simplest.answerText != answer.row.plainText {
            extra.append("Simplest form: " + simplest.answerText)
        }
        let value = powerValue(term)
        if let value, whole == nil { extra += decimalNotes(value) }
        return MathSolution(problem: e.row, steps: steps.steps, answer: answer.row, answerText: answer.row.plainText,
                            notes: extra, value: value, number: value.map { Num.approx($0) })
    }

    /// Written with fraction powers: (√10)³ = 10^(3/2), 1/(√(3k))⁵ = (3k)^(−5/2).
    private static func exponentSolution(_ e: MathExpr, _ term: PowerTerm) -> MathSolution {
        let answer = exponentForm(term)
        var steps = StepList()
        if answer.row != e.row {
            let detail = term.pieces.count == 1 ? ": " + e.row.plainText + " = " + answer.row.plainText : ""
            steps.add(exponentWording(term) + detail, answer.row)
        }
        var extra: [String] = []
        let value = powerValue(term)
        if let whole = wholeForm(term) {
            if whole.expr.row != answer.row { extra.append("Simplified: " + whole.expr.row.plainText) }
        } else if let value {
            extra += decimalNotes(value)
        }
        return MathSolution(problem: e.row, steps: steps.steps, answer: answer.row, answerText: answer.row.plainText,
                            notes: extra, value: value, number: value.map { Num.approx($0) })
    }

    private static func powerFormSolution(_ e: MathExpr, form: PowerForm) -> MathSolution? {
        var term = PowerTerm()
        guard collectPowers(e, scale: Rational(1), into: &term), !term.pieces.isEmpty,
              term.hasRoot || term.hasFractionPower else { return nil }
        return form == .radical ? radicalSolution(e, term) : exponentSolution(e, term)
    }

    /// "7^(1/2) in radical form", "write (√10)³ in exponential form", "(5x)^(−1/2) as a radical".
    fileprivate static func powerFormRequest(_ text: String) throws -> MathSolution? {
        let radicalWords = #"\b(?:radical|root)\s+form\b|\bas\s+(?:a\s+)?(?:radical|root)s?\b|\busing\s+(?:radicals?|roots?)\b"#
        let exponentWords = #"\b(?:exponential|exponent|index|power)\s+form\b|\b(?:rational|fraction(?:al)?)\s+(?:exponents?|powers?)\b|\bas\s+(?:a\s+)?(?:single\s+)?power\b|\busing\s+(?:exponents?|powers?)\b"#
        let form: PowerForm
        if has(radicalWords, text) {
            form = .radical
        } else if has(exponentWords, text) {
            form = .exponent
        } else {
            return nil
        }
        var body = replacingMatches(of: radicalWords + "|" + exponentWords, in: text, with: " ")
        body = replacingMatches(of: #"\b(?:write|rewrite|convert|change|put|express|each|the|this|expression|it|in|into|to|form|with|using)\b|[,;:]"#,
                                in: body, with: " ")
        body = body.trimmingCharacters(in: .whitespaces)
        guard !body.isEmpty else {
            throw CalcError.syntax(form == .radical ? "Type the expression too, like 7^(1/2) in radical form"
                                   : "Type the expression too, like (√10)³ in exponential form")
        }
        guard !body.contains("="), let e = try? MathParser.parse(body) else { return nil }
        if let found = powerFormSolution(e, form: form) { return found }
        throw CalcError.syntax(form == .radical ? "Type one term with a fraction power, like 7^(1/2)"
                               : "Type one term with a root, like ∛(6x)")
    }

    /// Adds "Exponent form: 10^(3/2)" to roots that aren't plain square roots of numbers.
    fileprivate static func withExponentNote(_ s: MathSolution, _ e: MathExpr) -> MathSolution {
        guard hasRootSign(e), !hasFractionPower(e) else { return s }
        var term = PowerTerm()
        guard collectPowers(e, scale: Rational(1), into: &term), term.hasRoot else { return s }
        let worth = !e.variables.isEmpty
            || term.pieces.contains { $0.exponent.denominator > 2 || abs($0.exponent.numerator) > 1 }
        guard worth else { return s }
        let note = "Exponent form: " + exponentForm(term).row.plainText
        var result = s
        if !result.notes.contains(note) { result.notes.append(note) }
        return result
    }
}

// MARK: - Advanced topics

/// A grid of numbers, for matrix problems.
struct NumMatrix: Equatable {
    var rows: [[Num]]

    var rowCount: Int { rows.count }
    var columnCount: Int { rows.first?.count ?? 0 }
    var isSquare: Bool { rowCount == columnCount }
    var sizeText: String { "\(rowCount) × \(columnCount)" }

    static func identity(_ n: Int) -> NumMatrix {
        var rows: [[Num]] = []
        for i in 0..<n {
            var row: [Num] = []
            for j in 0..<n { row.append(i == j ? Num.one : Num.zero) }
            rows.append(row)
        }
        return NumMatrix(rows: rows)
    }

    /// [[1, 2], [3, 4]]
    var text: String {
        let lines = rows.map { "[" + $0.map(\.plainText).joined(separator: ", ") + "]" }
        return "[" + lines.joined(separator: ", ") + "]"
    }

    var transposed: NumMatrix {
        var result: [[Num]] = []
        for j in 0..<columnCount { result.append(rows.map { $0[j] }) }
        return NumMatrix(rows: result)
    }

    /// What's left after crossing out one row and one column.
    func minor(_ row: Int, _ column: Int) -> NumMatrix {
        var result: [[Num]] = []
        for (i, line) in rows.enumerated() where i != row {
            var kept: [Num] = []
            for (j, entry) in line.enumerated() where j != column { kept.append(entry) }
            result.append(kept)
        }
        return NumMatrix(rows: result)
    }

    func scaled(by k: Num) -> NumMatrix {
        NumMatrix(rows: rows.map { line in line.map { $0.times(k) } })
    }
}

/// A complex number a + bi, exact where possible.
struct Gaussian: Equatable {
    var re: Num
    var im: Num

    static let i = Gaussian(re: .zero, im: .one)
    static func real(_ n: Num) -> Gaussian { Gaussian(re: n, im: .zero) }

    var isReal: Bool { im.isZero }
    var conjugate: Gaussian { Gaussian(re: re, im: im.negated) }
    var negated: Gaussian { Gaussian(re: re.negated, im: im.negated) }
    var normSquared: Num { re.times(re).plus(im.times(im)) }

    func plus(_ o: Gaussian) -> Gaussian { Gaussian(re: re.plus(o.re), im: im.plus(o.im)) }
    func minus(_ o: Gaussian) -> Gaussian { Gaussian(re: re.minus(o.re), im: im.minus(o.im)) }

    func times(_ o: Gaussian) -> Gaussian {
        let real = re.times(o.re).minus(im.times(o.im))
        let imaginary = re.times(o.im).plus(im.times(o.re))
        return Gaussian(re: real, im: imaginary)
    }

    func divided(by o: Gaussian) throws -> Gaussian {
        let n = o.normSquared
        guard !n.isZero else { throw CalcError.divisionByZero }
        let top = times(o.conjugate)
        return Gaussian(re: try top.re.divided(by: n), im: try top.im.divided(by: n))
    }

    /// Written a + bi: 3 − 2i, 4i, −i, 1/2 + 3i/2.
    var expression: MathExpr {
        guard !im.isZero else { return .number(re) }
        let part = Poly.term(im.isNegative ? im.negated : im, power: 1, variable: "i")
        if re.isZero { return im.isNegative ? .negate(part) : part }
        return im.isNegative ? .subtract(.number(re), part) : .add(.number(re), part)
    }
}

/// Stops a matrix problem when there's no inverse, keeping the working so far.
private struct NoInverseFound: Error {
    let steps: StepList
}

extension MathSolver {

    // MARK: Topics asked for in words

    /// Matrices, complex conjugates, long division, partial fractions, sequences and series,
    /// log rules, domain and range, and conic sections. Nil when the problem is none of these.
    fileprivate static func topicRequest(_ original: String, target: String?) throws -> MathSolution? {
        let text = topicText(original)
        if let found = try linearAlgebraRequest(text) { return found }
        if let found = try discreteRequest(text, original: original) { return found }
        if let found = try statisticsRequest(text) { return found }
        if let found = try wordProblemRequest(text) { return found }
        if let found = try preAlgebraRequest(text) { return found }
        if let found = try moreAlgebraRequest(text) { return found }
        if let found = try graphingRequest(text) { return found }
        if let found = try trigRequest(text) { return found }
        if let found = try precalcRequest(text) { return found }
        if let found = try calculusRequest(text) { return found }
        if let found = try matrixRequest(text) { return found }
        if let found = try complexRequest(text) { return found }
        if let found = try divisionRequest(text) { return found }
        if let found = try partialFractionsRequest(text) { return found }
        if let found = try sequenceRequest(text) { return found }
        if let found = try logRulesRequest(text) { return found }
        if let found = try domainRangeRequest(text) { return found }
        if target == nil, let found = try conicRequest(text) { return found }
        return nil
    }

    /// Lower case, without "find the" or a question mark in front.
    private static func topicText(_ text: String) -> String {
        var s = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        s = s.replacingOccurrences(of: "?", with: " ").replacingOccurrences(of: "…", with: "...")
        s = replacingMatches(of: #"(?<!\.)\.\s*$"#, in: s, with: "")
        s = replacingMatches(of: #"^\s*(?:please\s+)?(?:can\s+you\s+)?(?:find|what\s+is|what's|whats|calculate|compute|work\s+out|evaluate|determine|give|state|get)\s+(?:me\s+)?"#,
                             in: s, with: "")
        s = replacingMatches(of: #"^\s*the\s+"#, in: s, with: "")
        return s.trimmingCharacters(in: .whitespaces)
    }

    /// A number in brackets when it's negative, for writing sums out: 3 × (−2).
    private static func factorText(_ n: Num) -> String {
        n.isNegative ? "(\(n.plainText))" : n.plainText
    }

    /// √q in simplest form: 5, 2√3, √6/3. Nil for negatives.
    static func squareRootExpression(_ q: Rational) -> MathExpr? {
        guard q.numerator >= 0 else { return nil }
        if let r = q.squareRoot { return .number(.exact(r)) }
        guard let radical = squareRootRadical(q) else { return nil }
        let inside = MathExpr.root(.number(.integer(radical.radicand)))
        let surd: MathExpr = radical.coefficient == 1 ? inside
            : .multiply(.number(.integer(radical.coefficient)), inside, implicit: true)
        return radical.denominator == 1 ? surd : .fraction(surd, .number(.integer(radical.denominator)))
    }

    /// √n exactly when it can be: 4, 2√2; otherwise a decimal.
    private static func rootForm(_ n: Num) -> MathExpr {
        if let q = n.rational, let exact = squareRootExpression(q) { return exact }
        return .number(.approx(n.double.squareRoot()))
    }

    /// Terms added or taken away in order: a − b + c.
    private static func joinedTerms(_ terms: [(Bool, MathExpr)]) -> MathExpr {
        guard let first = terms.first else { return .number(.zero) }
        var result = first.0 ? MathExpr.negate(first.1) : first.1
        for term in terms.dropFirst() {
            result = term.0 ? .subtract(result, term.1) : .add(result, term.1)
        }
        return result
    }

    // MARK: Matrices

    private enum MatrixValue {
        case scalar(Num)
        case matrix(NumMatrix)
    }

    private struct MatrixCursor {
        var tokens: [String]
        var index = 0

        var peek: String? { index < tokens.count ? tokens[index] : nil }

        mutating func next() -> String? {
            let token = peek
            index += 1
            return token
        }
    }

    fileprivate static func matrixRequest(_ text: String) throws -> MathSolution? {
        guard text.contains("["), let found = matrixLiterals(text) else { return nil }
        var template = found.template
        let words: [(String, String)] = [
            (#"\beigen\s*values?\s+and\s+(?:the\s+)?eigen\s*vectors?\b"#, " eigenvectors "),
            (#"\beigen\s*values?\b"#, " eigenvalues "),
            (#"\beigen\s*vectors?\b"#, " eigenvectors "),
            (#"\bcharacteristic\s+(?:polynomial|equation)\b"#, " charpoly "),
            (#"\b(?:reduced\s+row[\s-]+echelon(?:\s+form)?|row[\s-]+echelon(?:\s+form)?|row[\s-]+reduced?(?:\s+form)?|rref)\b"#, " rref "),
            (#"\brank\b"#, " rank "),
            (#"\b(?:the|matrix|matrices|of|find|what|are|for)\b"#, " "),
            (#"\b(?:determinant|det)\b"#, " det "),
            (#"\b(?:inverse|inv)\b"#, " inv "),
            (#"\btranspose\b"#, " transpose "),
            (#"\btrace\b"#, " trace "),
            (#"\b(?:times|multiplied\s+by)\b"#, " × "),
            (#"\bplus\b"#, " + "),
            (#"\bminus\b"#, " − "),
            (#"\^\s*\(?\s*[−-]\s*1\s*\)?"#, " ⁻¹ "),
            (#"\^\s*\(?\s*t\s*\)?(?![a-z])"#, " ᵀ "),
            (#"[-–]"#, "−"),
        ]
        for (pattern, replacement) in words {
            template = replacingMatches(of: pattern, in: template, with: replacement)
        }
        if let g = groups(#"^\s*(?:eigenvalues\s+and\s+)?(eigenvalues|eigenvectors|charpoly)(?:\s+and\s+eigenvalues)?\s+@0\s*$"#, template),
           found.matrices.count == 1 {
            return try eigenSolution(found.matrices[0], mode: g[0].lowercased(), problem: MathRow.text(text))
        }
        guard let tokens = matrixTokens(template) else { return nil }
        let problem = MathRow.text(text)
        var cursor = MatrixCursor(tokens: tokens)
        var steps = StepList()
        let value: MatrixValue
        do {
            value = try matrixSum(&cursor, found.matrices, &steps)
            guard cursor.peek == nil else { throw CalcError.syntax("Check the problem") }
        } catch let stop as NoInverseFound {
            return MathSolution(problem: problem, steps: stop.steps.steps, answer: MathRow.text("No inverse"), answerText: "No inverse",
                                notes: ["The determinant is 0, so the matrix can't be undone"])
        }
        switch value {
        case .scalar(let n):
            let label = tokens.first == "det" ? "det = " : tokens.first == "trace" ? "trace = " : tokens.first == "rank" ? "rank = " : ""
            let answer = MathRow.text(label) + MathExpr.number(n).row
            return MathSolution(problem: problem, steps: steps.steps, answer: answer, answerText: answer.plainText,
                                notes: notes(for: n), value: n.double, number: n)
        case .matrix(let m):
            if steps.steps.isEmpty { steps.add("Nothing to work out", MathRow.text(m.text)) }
            return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(m.text), answerText: m.text,
                                notes: ["Size: \(m.sizeText)"])
        }
    }

    /// Each [[1, 2], [3, 4]] or [1, 2; 3, 4] swapped for a marker @0, @1, … Nil unless each is a grid of numbers.
    private static func matrixLiterals(_ text: String) -> (template: String, matrices: [NumMatrix])? {
        let chars = Array(text)
        var template = ""
        var matrices: [NumMatrix] = []
        var i = 0
        while i < chars.count {
            guard chars[i] == "[" else {
                template.append(chars[i])
                i += 1
                continue
            }
            var depth = 0
            var j = i
            while j < chars.count {
                if chars[j] == "[" { depth += 1 }
                if chars[j] == "]" {
                    depth -= 1
                    if depth == 0 { break }
                }
                j += 1
            }
            guard j < chars.count, let m = numberGrid(String(chars[(i + 1)..<j])) else { return nil }
            matrices.append(m)
            template += " @\(matrices.count - 1) "
            i = j + 1
        }
        return matrices.isEmpty ? nil : (template, matrices)
    }

    private static func numberGrid(_ inside: String) -> NumMatrix? {
        guard inside.contains(",") || inside.contains(";") || inside.contains("[") else { return nil }
        let rowTexts: [String]
        if inside.contains("[") {
            guard let regex = try? NSRegularExpression(pattern: #"\[([^\[\]]*)\]"#) else { return nil }
            rowTexts = regex.matches(in: inside, range: NSRange(inside.startIndex..., in: inside)).compactMap { match in
                Range(match.range(at: 1), in: inside).map { String(inside[$0]) }
            }
        } else {
            rowTexts = inside.components(separatedBy: ";")
        }
        var rows: [[Num]] = []
        for rowText in rowTexts {
            let pieces = rowText.contains(",") ? rowText.components(separatedBy: ",") : rowText.split(separator: " ").map(String.init)
            let entries = pieces.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard !entries.isEmpty else { continue }
            var row: [Num] = []
            for entry in entries {
                guard let value = plainNumber(entry) else { return nil }
                row.append(value)
            }
            rows.append(row)
        }
        guard let width = rows.first?.count, rows.allSatisfy({ $0.count == width }), rows.count * width >= 2 else { return nil }
        return NumMatrix(rows: rows)
    }

    private static func matrixTokens(_ text: String) -> [String]? {
        var tokens: [String] = []
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c.isWhitespace {
                i += 1
                continue
            }
            if c == "@" || (c.isASCII && c.isNumber) || c == "." {
                var j = i + 1
                while j < chars.count, (chars[j].isASCII && chars[j].isNumber) || chars[j] == "." { j += 1 }
                tokens.append(String(chars[i..<j]))
                i = j
                continue
            }
            if c.isLetter && c != "ᵀ" {
                var j = i + 1
                while j < chars.count, chars[j].isLetter, chars[j] != "ᵀ" { j += 1 }
                let word = String(chars[i..<j])
                guard ["det", "inv", "transpose", "trace", "rank", "rref"].contains(word) else { return nil }
                tokens.append(word)
                i = j
                continue
            }
            if c == "⁻", i + 1 < chars.count, chars[i + 1] == "¹" {
                tokens.append("⁻¹")
                i += 2
                continue
            }
            guard "+−×*·/^()²³ᵀ".contains(c) else { return nil }
            tokens.append(c == "*" || c == "·" ? "×" : String(c))
            i += 1
        }
        return tokens
    }

    private static func startsMatrixAtom(_ token: String) -> Bool {
        token == "(" || token.hasPrefix("@") || ["det", "inv", "transpose", "trace", "rank", "rref"].contains(token) || plainNumber(token) != nil
    }

    private static func matrixSum(_ c: inout MatrixCursor, _ m: [NumMatrix], _ steps: inout StepList) throws -> MatrixValue {
        var value = try matrixProduct(&c, m, &steps)
        while let op = c.peek, op == "+" || op == "−" {
            _ = c.next()
            let right = try matrixProduct(&c, m, &steps)
            value = try matrixAdd(value, right, subtracting: op == "−", &steps)
        }
        return value
    }

    private static func matrixProduct(_ c: inout MatrixCursor, _ m: [NumMatrix], _ steps: inout StepList) throws -> MatrixValue {
        var value = try matrixSigned(&c, m, &steps)
        while let op = c.peek {
            if op == "×" {
                _ = c.next()
                let right = try matrixSigned(&c, m, &steps)
                value = try matrixMultiply(value, right, &steps)
            } else if op == "/" {
                _ = c.next()
                let right = try matrixSigned(&c, m, &steps)
                guard case .scalar(let k) = right else {
                    throw CalcError.syntax("Dividing by a matrix means multiplying by its inverse")
                }
                value = try matrixMultiply(value, .scalar(try Num.one.divided(by: k)), &steps)
            } else if startsMatrixAtom(op) {
                let right = try matrixSigned(&c, m, &steps)
                value = try matrixMultiply(value, right, &steps)
            } else {
                break
            }
        }
        return value
    }

    private static func matrixSigned(_ c: inout MatrixCursor, _ m: [NumMatrix], _ steps: inout StepList) throws -> MatrixValue {
        if c.peek == "−" {
            _ = c.next()
            let inner = try matrixSigned(&c, m, &steps)
            return try matrixMultiply(.scalar(.integer(-1)), inner, &steps)
        }
        if c.peek == "+" { _ = c.next() }
        return try matrixPostfix(&c, m, &steps)
    }

    private static func matrixPostfix(_ c: inout MatrixCursor, _ m: [NumMatrix], _ steps: inout StepList) throws -> MatrixValue {
        var value = try matrixAtom(&c, m, &steps)
        while let op = c.peek {
            switch op {
            case "^":
                _ = c.next()
                let bracketed = c.peek == "("
                if bracketed { _ = c.next() }
                var sign = 1
                if c.peek == "−" {
                    sign = -1
                    _ = c.next()
                }
                guard let text = c.next(), let k = Int(text) else { throw CalcError.syntax("Matrix powers must be whole numbers") }
                if bracketed {
                    guard c.next() == ")" else { throw CalcError.syntax("A bracket isn't closed") }
                }
                value = try matrixPower(value, sign * k, &steps)
            case "²":
                _ = c.next()
                value = try matrixPower(value, 2, &steps)
            case "³":
                _ = c.next()
                value = try matrixPower(value, 3, &steps)
            case "⁻¹":
                _ = c.next()
                value = try matrixInverse(value, &steps)
            case "ᵀ":
                _ = c.next()
                value = matrixTranspose(value, &steps)
            default:
                return value
            }
        }
        return value
    }

    private static func matrixAtom(_ c: inout MatrixCursor, _ m: [NumMatrix], _ steps: inout StepList) throws -> MatrixValue {
        guard let token = c.next() else { throw CalcError.syntax("Check the problem") }
        if token.hasPrefix("@"), let k = Int(token.dropFirst()), k < m.count { return .matrix(m[k]) }
        if token == "(" {
            let inner = try matrixSum(&c, m, &steps)
            guard c.next() == ")" else { throw CalcError.syntax("A bracket isn't closed") }
            return inner
        }
        switch token {
        case "det":
            let inner = try matrixPostfix(&c, m, &steps)
            return try matrixDeterminant(inner, &steps)
        case "inv":
            let inner = try matrixPostfix(&c, m, &steps)
            return try matrixInverse(inner, &steps)
        case "transpose":
            let inner = try matrixPostfix(&c, m, &steps)
            return matrixTranspose(inner, &steps)
        case "trace":
            let inner = try matrixPostfix(&c, m, &steps)
            return try matrixTrace(inner, &steps)
        case "rank":
            guard case .matrix(let a) = try matrixPostfix(&c, m, &steps) else { throw CalcError.syntax("The rank needs a matrix") }
            return .scalar(.integer(rankSteps(a, &steps)))
        case "rref":
            guard case .matrix(let a) = try matrixPostfix(&c, m, &steps) else { throw CalcError.syntax("Row reduction needs a matrix") }
            return .matrix(rrefSteps(a, &steps))
        default:
            if let n = plainNumber(token) { return .scalar(n) }
            throw CalcError.syntax("Check the problem")
        }
    }

    private static func gridText(_ rows: [[String]]) -> String {
        "[" + rows.map { "[" + $0.joined(separator: ", ") + "]" }.joined(separator: ", ") + "]"
    }

    private static func matrixAdd(_ a: MatrixValue, _ b: MatrixValue, subtracting: Bool, _ steps: inout StepList) throws -> MatrixValue {
        switch (a, b) {
        case (.scalar(let x), .scalar(let y)):
            return .scalar(subtracting ? x.minus(y) : x.plus(y))
        case (.matrix(let x), .matrix(let y)):
            guard x.rowCount == y.rowCount, x.columnCount == y.columnCount else {
                throw CalcError.syntax("Only matrices of the same size can be \(subtracting ? "subtracted" : "added"): these are \(x.sizeText) and \(y.sizeText)")
            }
            let sign = subtracting ? " − " : " + "
            var shown: [[String]] = []
            var result: [[Num]] = []
            for i in 0..<x.rowCount {
                var shownRow: [String] = []
                var row: [Num] = []
                for j in 0..<x.columnCount {
                    shownRow.append(x.rows[i][j].plainText + sign + factorText(y.rows[i][j]))
                    row.append(subtracting ? x.rows[i][j].minus(y.rows[i][j]) : x.rows[i][j].plus(y.rows[i][j]))
                }
                shown.append(shownRow)
                result.append(row)
            }
            steps.add(subtracting ? "Subtract the entries in matching places" : "Add the entries in matching places", MathRow.text(gridText(shown)))
            let sum = NumMatrix(rows: result)
            steps.add("Work out each entry", MathRow.text(sum.text))
            return .matrix(sum)
        default:
            throw CalcError.syntax("A number can't be added to a matrix: only matrices of the same size add")
        }
    }

    private static func matrixMultiply(_ a: MatrixValue, _ b: MatrixValue, _ steps: inout StepList) throws -> MatrixValue {
        switch (a, b) {
        case (.scalar(let x), .scalar(let y)):
            return .scalar(x.times(y))
        case (.scalar(let k), .matrix(let x)), (.matrix(let x), .scalar(let k)):
            let result = x.scaled(by: k)
            steps.add(k.integer == -1 ? "Change the sign of every entry" : "Multiply every entry by \(k.plainText)", MathRow.text(result.text))
            return .matrix(result)
        case (.matrix(let x), .matrix(let y)):
            guard x.columnCount == y.rowCount else {
                throw CalcError.syntax("A \(x.sizeText) matrix can't multiply a \(y.sizeText) one: the first needs as many columns as the second has rows")
            }
            let n = x.columnCount
            var shown: [[String]] = []
            var result: [[Num]] = []
            for i in 0..<x.rowCount {
                var shownRow: [String] = []
                var row: [Num] = []
                for j in 0..<y.columnCount {
                    var total = Num.zero
                    var parts: [String] = []
                    for k in 0..<n {
                        total = total.plus(x.rows[i][k].times(y.rows[k][j]))
                        parts.append(factorText(x.rows[i][k]) + " × " + factorText(y.rows[k][j]))
                    }
                    shownRow.append(parts.joined(separator: " + "))
                    row.append(total)
                }
                shown.append(shownRow)
                result.append(row)
            }
            let explanation = "Row times column: each entry is a row of the first matrix times a column of the second, added up"
            if x.rowCount * y.columnCount <= 9 && n <= 3 {
                steps.add(explanation, MathRow.text(gridText(shown)))
            } else {
                steps.add(explanation, MathRow.text("\(x.sizeText) times \(y.sizeText) gives \(x.rowCount) × \(y.columnCount)"))
            }
            let product = NumMatrix(rows: result)
            steps.add("Work out each entry", MathRow.text(product.text))
            return .matrix(product)
        }
    }

    private static func det2(_ a: NumMatrix) -> Num {
        a.rows[0][0].times(a.rows[1][1]).minus(a.rows[0][1].times(a.rows[1][0]))
    }

    /// ad − bc written out: 1 × 4 − 2 × 3.
    private static func det2Text(_ a: NumMatrix) -> String {
        let r = a.rows
        return "\(factorText(r[0][0])) × \(factorText(r[1][1])) − \(factorText(r[0][1])) × \(factorText(r[1][0]))"
    }

    static func matrixDeterminantValue(_ a: NumMatrix) -> Num {
        let n = a.rowCount
        guard n > 1 else { return n == 1 ? a.rows[0][0] : .one }
        var rows = a.rows
        var result = Num.one
        for col in 0..<n {
            guard let pivot = (col..<n).first(where: { !rows[$0][col].isZero }) else { return .zero }
            if pivot != col {
                rows.swapAt(pivot, col)
                result = result.negated
            }
            let p = rows[col][col]
            result = result.times(p)
            for r in (col + 1)..<n {
                guard let factor = try? rows[r][col].divided(by: p), !factor.isZero else { continue }
                for k in col..<n { rows[r][k] = rows[r][k].minus(factor.times(rows[col][k])) }
            }
        }
        return result
    }

    private static func matrixDeterminant(_ value: MatrixValue, _ steps: inout StepList) throws -> MatrixValue {
        guard case .matrix(let a) = value else { throw CalcError.syntax("det needs a matrix") }
        guard a.isSquare else { throw CalcError.syntax("Only square matrices have a determinant; this one is \(a.sizeText)") }
        return .scalar(determinantSteps(a, &steps))
    }

    private static func determinantSteps(_ a: NumMatrix, _ steps: inout StepList) -> Num {
        let n = a.rowCount
        let d = matrixDeterminantValue(a)
        switch n {
        case 1:
            steps.add("The determinant of a 1 × 1 matrix is its one entry", MathRow.text("det = \(d.plainText)"))
        case 2:
            let r = a.rows
            steps.add("For [[a, b], [c, d]] the determinant is ad − bc", MathRow.text(det2Text(a)))
            let first = r[0][0].times(r[1][1]).plainText
            let second = factorText(r[0][1].times(r[1][0]))
            steps.add("Multiply, then subtract", MathRow.text("\(first) − \(second) = \(d.plainText)"))
        case 3:
            var expansion = ""
            var worked = ""
            var products = ""
            for j in 0..<3 {
                let minor = a.minor(0, j)
                let lead = j == 0 ? "" : (j == 1 ? " − " : " + ")
                let entry = factorText(a.rows[0][j])
                expansion += "\(lead)\(entry) × det\(minor.text)"
                worked += "\(lead)\(entry) × (\(det2Text(minor)))"
                products += "\(lead)\(entry) × \(factorText(det2(minor)))"
            }
            steps.add("Expand along the first row: each entry times the 2 × 2 determinant left when you cross out its row and column, with signs +, −, +",
                      MathRow.text(expansion))
            steps.add("Each 2 × 2 determinant is ad − bc", MathRow.text(worked))
            steps.add("Work out the 2 × 2 determinants", MathRow.text(products))
            steps.add("Multiply and add", MathRow.text("det = \(d.plainText)"))
        default:
            var rows = a.rows
            var swaps = 0
            for col in 0..<n {
                guard let pivot = (col..<n).first(where: { !rows[$0][col].isZero }) else { break }
                if pivot != col {
                    rows.swapAt(pivot, col)
                    swaps += 1
                }
                for r in (col + 1)..<n {
                    guard let factor = try? rows[r][col].divided(by: rows[col][col]), !factor.isZero else { continue }
                    for k in col..<n { rows[r][k] = rows[r][k].minus(factor.times(rows[col][k])) }
                }
            }
            steps.add("Use row operations to get zeros below the diagonal (adding a multiple of one row to another keeps the determinant; a swap changes its sign)",
                      MathRow.text(NumMatrix(rows: rows).text))
            let diagonal = (0..<n).map { factorText(rows[$0][$0]) }.joined(separator: " × ")
            let product = swaps % 2 == 1 ? "−(" + diagonal + ")" : diagonal
            steps.add(swaps % 2 == 1 ? "Multiply the diagonal, and change the sign for the odd number of swaps" : "Multiply the diagonal",
                      MathRow.text("det = \(product) = \(d.plainText)"))
        }
        return d
    }

    private static func matrixInverse(_ value: MatrixValue, _ steps: inout StepList) throws -> MatrixValue {
        guard case .matrix(let a) = value else {
            if case .scalar(let k) = value { return .scalar(try Num.one.divided(by: k)) }
            throw CalcError.syntax("Check the problem")
        }
        guard a.isSquare else { throw CalcError.syntax("Only square matrices can have an inverse; this one is \(a.sizeText)") }
        let d = matrixDeterminantValue(a)
        if d.isZero {
            var working = steps
            _ = determinantSteps(a, &working)
            working.add("The determinant is 0, so there's no inverse", MathRow.text("No inverse"))
            throw NoInverseFound(steps: working)
        }
        let n = a.rowCount
        if n == 1 {
            let inverse = NumMatrix(rows: [[try Num.one.divided(by: d)]])
            steps.add("Take 1 over the entry", MathRow.text(inverse.text))
            return .matrix(inverse)
        }
        if n == 2 {
            let r = a.rows
            steps.add("Find the determinant ad − bc", MathRow.text("\(det2Text(a)) = \(d.plainText)"))
            let swapped = NumMatrix(rows: [[r[1][1], r[0][1].negated], [r[1][0].negated, r[0][0]]])
            steps.add("Swap a and d, and change the signs of b and c", MathRow.text(swapped.text))
            let inverse = swapped.scaled(by: try Num.one.divided(by: d))
            steps.add("Multiply every entry by 1/det = 1/\(factorText(d))", MathRow.text(inverse.text))
            return .matrix(inverse)
        }
        var left = a.rows
        var right = NumMatrix.identity(n).rows
        func augmented() -> String {
            var lines: [String] = []
            for i in 0..<n {
                lines.append("[" + left[i].map(\.plainText).joined(separator: ", ") + " | " + right[i].map(\.plainText).joined(separator: ", ") + "]")
            }
            return "[" + lines.joined(separator: ", ") + "]"
        }
        steps.add("The determinant is \(d.plainText), not 0, so there is an inverse. Write the identity matrix beside it", MathRow.text(augmented()))
        for col in 0..<n {
            var moves: [String] = []
            guard let pivot = (col..<n).first(where: { !left[$0][col].isZero }) else { continue }
            if pivot != col {
                left.swapAt(pivot, col)
                right.swapAt(pivot, col)
                moves.append("swap R\(col + 1) and R\(pivot + 1)")
            }
            let p = left[col][col]
            if !p.isOne {
                let k = try Num.one.divided(by: p)
                left[col] = left[col].map { $0.times(k) }
                right[col] = right[col].map { $0.times(k) }
                moves.append("R\(col + 1) ÷ " + (p.isNegative || p.isExactNonInteger ? "(\(p.plainText))" : p.plainText))
            }
            for r in 0..<n where r != col {
                let f = left[r][col]
                guard !f.isZero else { continue }
                for k in 0..<n {
                    left[r][k] = left[r][k].minus(f.times(left[col][k]))
                    right[r][k] = right[r][k].minus(f.times(right[col][k]))
                }
                let size = f.isNegative ? f.negated : f
                let multiple = size.isOne ? "" : (size.isExactNonInteger ? "(\(size.plainText))" : size.plainText)
                moves.append("R\(r + 1) \(f.isNegative ? "+" : "−") \(multiple)R\(col + 1)")
            }
            if !moves.isEmpty { steps.add("Column \(col + 1): " + moves.joined(separator: ", "), MathRow.text(augmented())) }
        }
        let inverse = NumMatrix(rows: right)
        steps.add("The left side is now the identity matrix, so the right side is the inverse", MathRow.text(inverse.text))
        return .matrix(inverse)
    }

    private static func matrixTranspose(_ value: MatrixValue, _ steps: inout StepList) -> MatrixValue {
        guard case .matrix(let a) = value else { return value }
        let t = a.transposed
        steps.add("Swap rows and columns: row 1 becomes column 1, row 2 becomes column 2, and so on", MathRow.text(t.text))
        return .matrix(t)
    }

    private static func matrixTrace(_ value: MatrixValue, _ steps: inout StepList) throws -> MatrixValue {
        guard case .matrix(let a) = value, a.isSquare else { throw CalcError.syntax("The trace needs a square matrix") }
        var total = Num.zero
        var shown: [String] = []
        for i in 0..<a.rowCount {
            total = total.plus(a.rows[i][i])
            shown.append(factorText(a.rows[i][i]))
        }
        steps.add("Add the entries on the diagonal", MathRow.text(shown.joined(separator: " + ") + " = " + total.plainText))
        return .scalar(total)
    }

    private static func matrixPower(_ value: MatrixValue, _ k: Int, _ steps: inout StepList) throws -> MatrixValue {
        guard case .matrix(let a) = value else {
            if case .scalar(let n) = value { return .scalar(try n.raised(to: .integer(k))) }
            return value
        }
        guard a.isSquare else { throw CalcError.syntax("Only square matrices have powers") }
        if k < 0 {
            let inverse = try matrixInverse(value, &steps)
            return try matrixPower(inverse, -k, &steps)
        }
        guard k <= 64 else { throw CalcError.syntax("Matrix powers up to 64 are supported") }
        if k > 3 { return .matrix(matrixPowerBySquaring(a, k, &steps)) }
        if k == 0 {
            let identity = NumMatrix.identity(a.rowCount)
            steps.add("Any square matrix to the power 0 is the identity matrix", MathRow.text(identity.text))
            return .matrix(identity)
        }
        var result = value
        for _ in 1..<k { result = try matrixMultiply(result, value, &steps) }
        return result
    }

    // MARK: Complex numbers

    /// Arithmetic where the only letter is i: (2 + 3i)(1 − i) = 5 + i.
    fileprivate static func complexArithmetic(_ e: MathExpr) throws -> MathSolution? {
        guard e.variables == ["i"] || (e.variables.isEmpty && hasNegativeRoot(e)), !mentionsPi(e) else { return nil }
        var steps = StepList()
        if case .function("abs", let inner) = e {
            guard let z = try? gaussian(inner, &steps), !z.isReal else { return nil }
            return modulusSolution(z, problem: e.row, steps: steps)
        }
        guard let z = try? gaussian(e, &steps) else { return nil }
        return complexSolution(z, problem: e.row, steps: steps)
    }

    /// √ of a negative number somewhere, like √(−16).
    private static func hasNegativeRoot(_ e: MathExpr) -> Bool {
        if case .root(let a) = e, a.variables.isEmpty, (try? evaluate(a))?.isNegative == true { return true }
        return e.children.contains { hasNegativeRoot($0) }
    }

    /// "conjugate of 2 − 5i", "modulus of 3 + 4i".
    fileprivate static func complexRequest(_ text: String) throws -> MathSolution? {
        if let found = try complexTopicRequest(text) { return found }
        guard let g = groups(#"^(?:complex\s+)?(conjugate|modulus|absolute\s+value|magnitude)\s+of\s+(.+)$"#, text),
              let e = try? MathParser.parse(prepare(g[1])), e.variables == ["i"] else { return nil }
        var steps = StepList()
        let z = try gaussian(e, &steps)
        if g[0] == "conjugate" {
            let c = z.conjugate
            steps.add("Change the sign of the i part: \(z.expression.row.plainText) becomes \(c.expression.row.plainText)", c.expression.row)
            return complexSolution(c, problem: MathRow.text("Conjugate of ") + e.row, steps: steps)
        }
        return modulusSolution(z, problem: MathRow.text("|") + e.row + MathRow.text("|"), steps: steps)
    }

    private static func complexSolution(_ z: Gaussian, problem: MathRow, steps: StepList) -> MathSolution {
        var steps = steps
        let answer = z.expression.row
        let shown = steps.steps.last?.math
        if shown != answer && shown?.plainText.hasSuffix("= " + answer.plainText) != true { steps.add("Write it as a + bi", answer) }
        var notes: [String] = []
        if !z.im.isZero && !z.re.isZero { notes.append("Real part \(z.re.plainText), imaginary part \(z.im.plainText)") }
        return MathSolution(problem: problem, steps: steps.steps, answer: answer, answerText: answer.plainText, notes: notes,
                            value: z.isReal ? z.re.double : nil, number: z.isReal ? z.re : nil)
    }

    private static func modulusSolution(_ z: Gaussian, problem: MathRow, steps: StepList) -> MathSolution {
        var steps = steps
        let n = z.normSquared
        steps.add("|a + bi| = √(a² + b²), the distance from 0", MathRow.text("√(\(factorText(z.re))² + \(factorText(z.im))²)"))
        let unsimplified = MathExpr.root(.number(n))
        steps.add("Square and add", unsimplified.row)
        let result = rootForm(n)
        if result != unsimplified { steps.add("Simplify the root", result.row) }
        var number: Num? = nil
        var notes: [String] = []
        if case .number(let k) = result { number = k } else { notes.append("≈ " + NumberFormat.approximate(n.double.squareRoot())) }
        return MathSolution(problem: problem, steps: steps.steps, answer: result.row, answerText: result.row.plainText,
                            notes: notes, value: n.double.squareRoot(), number: number)
    }

    /// A number written straight down, with nothing to work out: 3, i, 4i, −2i, 3i/2.
    private static func isPlainComplexTerm(_ e: MathExpr) -> Bool {
        switch e {
        case .number, .scaledFraction, .variable, .constant:
            return true
        case .negate(let a):
            return isPlainComplexTerm(a)
        case .multiply(let a, let b, _):
            return (a.variables.isEmpty && b == .variable("i")) || (b.variables.isEmpty && a == .variable("i"))
        case .fraction(let a, let b), .divide(let a, let b):
            return isPlainComplexTerm(a) && b.variables.isEmpty
        default:
            return false
        }
    }

    /// a + bi + ci + di² written out in order, for the FOIL step.
    private static func complexTerms(_ terms: [(Num, Int)]) -> MathExpr {
        var parts: [(Bool, MathExpr)] = []
        for (k, power) in terms where !k.isZero {
            parts.append((k.isNegative, Poly.term(k.isNegative ? k.negated : k, power: power, variable: "i")))
        }
        return joinedTerms(parts)
    }

    private static func gaussian(_ e: MathExpr, _ steps: inout StepList) throws -> Gaussian {
        switch e {
        case .number(let n):
            return .real(n)
        case .scaledFraction, .constant:
            return .real(try evaluate(e))
        case .variable(let name):
            guard name == "i" else { throw CalcError.syntax("Only i can be a letter here") }
            return .i
        case .group(let a):
            return try gaussian(a, &steps)
        case .negate(let a):
            return try gaussian(a, &steps).negated
        case .add(let a, let b), .subtract(let a, let b):
            let x = try gaussian(a, &steps)
            let y = try gaussian(b, &steps)
            var adding = true
            if case .subtract = e { adding = false }
            let result = adding ? x.plus(y) : x.minus(y)
            if !(isPlainComplexTerm(a) && isPlainComplexTerm(b)) && !(x.isReal && y.isReal) {
                let op = adding ? "+" : "−"
                let shown = MathRow.text("(\(x.re.plainText) \(op) \(factorText(y.re))) + (\(x.im.plainText) \(op) \(factorText(y.im)))i = ")
                    + result.expression.row
                steps.add(adding ? "Add the real parts, then the i parts" : "Subtract the real parts, then the i parts", shown)
            }
            return result
        case .multiply(let a, let b, _):
            let x = try gaussian(a, &steps)
            let y = try gaussian(b, &steps)
            let result = x.times(y)
            if !x.isReal && !y.isReal {
                let terms: [(Num, Int)] = [(x.re.times(y.re), 0), (x.re.times(y.im), 1), (x.im.times(y.re), 1), (x.im.times(y.im), 2)]
                let product = MathExpr.multiply(.group(x.expression), .group(y.expression), implicit: true)
                steps.add("Multiply out the brackets (first, outside, inside, last)", MathExpr.equationRow(product, complexTerms(terms)))
                steps.add("i² = −1, so collect the plain numbers and the i terms", result.expression.row)
            } else if !(x.isReal && y.isReal) && !(isPlainComplexTerm(a) && isPlainComplexTerm(b)) {
                let k = x.isReal ? x.re : y.re
                steps.add("Multiply both parts by \(k.plainText)", MathExpr.equationRow(e, result.expression))
            }
            return result
        case .divide(let a, let b), .fraction(let a, let b):
            let x = try gaussian(a, &steps)
            let y = try gaussian(b, &steps)
            if y.isReal {
                let result = try x.divided(by: y)
                if !x.isReal && !isPlainComplexTerm(e) {
                    steps.add("Divide both parts by \(y.re.plainText)",
                              MathExpr.equationRow(.fraction(x.expression, y.expression), result.expression))
                }
                return result
            }
            let c = y.conjugate
            let top = MathExpr.multiply(.group(x.expression), .group(c.expression), implicit: true)
            let bottom = MathExpr.multiply(.group(y.expression), .group(c.expression), implicit: true)
            steps.add("Multiply the top and bottom by \(c.expression.row.plainText), the conjugate of the bottom",
                      MathRow([.fraction(top.row, bottom.row)]))
            let newTop = x.times(c)
            let newBottom = y.normSquared
            steps.add("Multiply out. The bottom is \(factorText(y.re))² + \(factorText(y.im))² = \(newBottom.plainText), with no i left",
                      MathRow([.fraction(newTop.expression.row, MathExpr.number(newBottom).row)]))
            let result = try x.divided(by: y)
            steps.add("Divide each part by \(newBottom.plainText)", result.expression.row)
            return result
        case .power(let a, let b):
            guard b.variables.isEmpty, let k = try evaluate(b).integer, abs(k) <= 64 else {
                throw CalcError.syntax("Powers of complex numbers must be whole numbers")
            }
            let x = try gaussian(a, &steps)
            if x.isReal { return .real(try x.re.raised(to: .integer(k))) }
            if x.re.isZero {
                let remainder = ((k % 4) + 4) % 4
                let cycle: [Gaussian] = [.real(.one), .i, .real(.integer(-1)), Gaussian(re: .zero, im: .integer(-1))]
                let scale = try x.im.raised(to: .integer(k))
                let result = Gaussian(re: cycle[remainder].re.times(scale), im: cycle[remainder].im.times(scale))
                let reduced = ["1", "i", "i²", "i³"][remainder]
                let raised = superscriptText(String(k)) ?? "^\(k)"
                steps.add("Powers of i repeat every 4 (i, −1, −i, 1). \(k) leaves \(remainder) after taking out 4s, so i\(raised) = \(reduced)",
                          MathExpr.equationRow(e, result.expression))
                return result
            }
            if k == 2 {
                let terms: [(Num, Int)] = [(x.re.times(x.re), 0), (Num.integer(2).times(x.re).times(x.im), 1), (x.im.times(x.im), 2)]
                steps.add("Square it: (a + bi)² = a² + 2abi + b²i²",
                          MathExpr.equationRow(.power(.group(x.expression), .number(.integer(2))), complexTerms(terms)))
                let result = x.times(x)
                steps.add("i² = −1, so collect the parts", result.expression.row)
                return result
            }
            var result = Gaussian.real(.one)
            for _ in 0..<abs(k) { result = result.times(x) }
            if k < 0 { result = try Gaussian.real(.one).divided(by: result) }
            let size = max(abs(result.re.double), abs(result.im.double))
            result = Gaussian(re: tidyPart(result.re, size: size), im: tidyPart(result.im, size: size))
            let angle = atan2(x.im.double, x.re.double) * 180 / .pi
            if abs(angle - angle.rounded()) < 1e-7 {
                var r = rootForm(tidyPart(x.normSquared, size: 1)).row.plainText
                if r.contains("√") { r = "(\(r))" }
                let turned = angleText(angle * Double(k))
                steps.add("De Moivre: \(a.row.plainText) has size r = \(r) and angle θ = \(angleText(angle)), so raise r to the power \(k) and multiply θ by \(k)",
                          MathRow.text("\(r)\(superscriptText(String(k)) ?? "^\(k)")(cos \(turned) + i sin \(turned)) = ") + result.expression.row)
            } else {
                steps.add("Multiply \(x.expression.row.plainText) by itself \(abs(k)) times\(k < 0 ? ", then take 1 over it" : ""), using i² = −1",
                          MathExpr.equationRow(.power(.group(x.expression), .number(.integer(k))), result.expression))
            }
            return result
        case .root(let a):
            let x = try gaussian(a, &steps)
            if !x.isReal {
                guard let root = exactComplexRoot(x, &steps) else {
                    throw CalcError.syntax("That square root of a complex number doesn't come out exactly")
                }
                return root
            }
            if !x.re.isNegative { return .real(try x.re.squareRoot()) }
            guard let r = x.re.negated.rational?.squareRoot else { throw CalcError.syntax("That root doesn't come out exactly") }
            let result = Gaussian(re: .zero, im: .exact(r))
            steps.add("√(−a) = i√a", MathExpr.equationRow(e, result.expression))
            return result
        case .function(let name, let a):
            guard name == "abs" else { throw CalcError.syntax("That function isn't supported with i") }
            let n = try gaussian(a, &steps).normSquared
            if let q = n.rational?.squareRoot { return .real(.exact(q)) }
            return .real(.approx(n.double.squareRoot()))
        case .plusMinus:
            throw CalcError.syntax("Check the problem")
        }
    }

    // MARK: Polynomial long division

    /// "divide x⁴ − 1 by x² + 1", "remainder when x³ + 2 is divided by x − 1".
    fileprivate static func divisionRequest(_ text: String) throws -> MathSolution? {
        var parts: [String]? = nil
        var remainderOnly = false
        if let g = groups(#"^remainder\s+(?:when|if|of|after)\s+(.+?)\s+(?:is\s+)?divided\s+by\s+(.+)$"#, text) {
            parts = g
            remainderOnly = true
        } else if let g = groups(#"^(?:use\s+)?(?:long\s+|synthetic\s+|polynomial\s+)?divi(?:de|sion)\s+(?:of\s+)?(.+?)\s+by\s+(.+)$"#, text) {
            parts = g
        } else if let g = groups(#"^(?:quotient(?:\s+and\s+(?:the\s+)?remainder)?\s+(?:when|if|of)\s+)?(.+?)\s+(?:is\s+)?divided\s+by\s+(.+)$"#, text) {
            parts = g
        } else if let g = groups(#"^(?:use\s+)?(?:long|synthetic|polynomial)\s+division\s*(?:to\s+divide|on|for|:)?\s*(.+?)\s*[÷/]\s*(.+)$"#, text) {
            parts = g
        }
        guard let p = parts,
              let a = try? MathParser.parse(prepare(p[0])), let b = try? MathParser.parse(prepare(p[1])) else { return nil }
        let letters = a.variables.union(b.variables)
        guard letters.count == 1, let v = letters.first,
              let top = try? polynomial(a, variable: v), let bottom = try? polynomial(b, variable: v), bottom.degree >= 1 else { return nil }
        let problem = MathExpr.divide(.group(top.expression(v)), .group(bottom.expression(v))).row
        return try longDivision(top, by: bottom, variable: v, problem: problem, remainderOnly: remainderOnly)
    }

    /// (2x³ + 3x² − x + 5) ÷ (x + 2) typed with ÷.
    fileprivate static func longDivisionExpression(_ e: MathExpr) throws -> MathSolution? {
        guard case .divide(let a, let b) = e, e.variables.count == 1, let v = e.variables.first,
              let top = try? polynomial(a, variable: v), let bottom = try? polynomial(b, variable: v),
              bottom.degree >= 1 else { return nil }
        return try longDivision(top, by: bottom, variable: v, problem: e.row, remainderOnly: false)
    }

    private static func longDivision(_ top: Poly, by bottom: Poly, variable v: String, problem: MathRow,
                                     remainderOnly: Bool) throws -> MathSolution {
        var steps = StepList()
        let divisor = bottom.expression(v)
        let divisorText = divisor.row.plainText
        var rest = top
        var quotient = Poly()
        var count = 0
        if top.degree < bottom.degree {
            steps.add("The top's highest power is already lower than the bottom's, so nothing divides in",
                      MathExpr.fraction(top.expression(v), divisor).row)
        }
        while !rest.isZero && rest.degree >= bottom.degree && count <= Poly.maxDegree {
            count += 1
            let power = rest.degree - bottom.degree
            let k = try rest.leading.divided(by: bottom.leading)
            var list = [Num](repeating: .zero, count: power + 1)
            list[power] = k
            let term = Poly(coefficients: list)
            let taken = try term.times(bottom)
            let before = rest
            rest = rest.minus(taken)
            quotient = quotient.plus(term)
            let leadText = before.term(before.degree).expression(v).row.plainText
            let divisorLead = bottom.term(bottom.degree).expression(v).row.plainText
            let termText = term.expression(v).row.plainText
            steps.add("\(leadText) ÷ \(divisorLead) = \(termText). Multiply \(divisorText) by \(termText) and take it away",
                      MathExpr.equationRow(.subtract(.group(before.expression(v)), .group(taken.expression(v))), rest.expression(v)))
        }
        let q = quotient.expression(v)
        let r = rest.expression(v)
        var notes = ["Quotient: \(q.row.plainText)", "Remainder: \(r.row.plainText)"]
        if bottom.degree == 1, let root = try? bottom.c[0].negated.divided(by: bottom.c[1]) {
            notes.append("Remainder theorem: the top at \(v) = \(root.plainText) is \(top.value(at: root).plainText)")
        }
        if remainderOnly {
            let answer = MathRow.text("Remainder = ") + r.row
            let constant: Num? = rest.degree == 0 ? rest.c[0] : nil
            return MathSolution(problem: problem, steps: steps.steps, answer: answer, answerText: answer.plainText,
                                notes: notes, value: constant?.double, number: constant)
        }
        let answer: MathExpr
        if rest.isZero {
            answer = q
            steps.add("Nothing is left over, so it divides exactly", answer.row)
        } else {
            let negative = rest.leading.isNegative
            let piece = MathExpr.fraction(negative ? rest.negated.expression(v) : r, divisor)
            if quotient.isZero {
                answer = negative ? .negate(piece) : piece
            } else {
                answer = negative ? .subtract(q, piece) : .add(q, piece)
            }
            steps.add("Write it as quotient + remainder/divisor", answer.row)
        }
        return MathSolution(problem: problem, steps: steps.steps, answer: answer.row, answerText: answer.row.plainText, notes: notes)
    }

    // MARK: Partial fractions

    fileprivate static func partialFractionsRequest(_ text: String) throws -> MathSolution? {
        let patterns = [
            #"^(?:write\s+|express\s+)?(?:the\s+)?partial[\s-]+fractions?(?:\s+decomposition)?\s*(?:of|for|:)?\s*(.+)$"#,
            #"^(?:decompose|split|write|express|rewrite)\s+(.+?)\s+(?:into|in|as|using)\s+partial[\s-]+fractions?$"#,
            #"^decompose\s+(.+)$"#,
        ]
        var body: String? = nil
        for pattern in patterns {
            if let g = groups(pattern, text) {
                body = g[0]
                break
            }
        }
        guard let found = body, let e = try? MathParser.parse(prepare(found)), e.variables.count == 1,
              let v = e.variables.first else { return nil }
        return try partialFractions(e, variable: v)
    }

    private struct FractionPiece {
        let base: Poly
        let power: Int
        var quadratic: Bool { base.degree == 2 }
    }

    private static func partialFractions(_ e: MathExpr, variable v: String) throws -> MathSolution {
        var steps = StepList()
        let original = try polyFraction(e, variable: v)
        guard original.bottom.degree >= 1 else { throw CalcError.syntax("There's no \(v) in the bottom, so there's nothing to split") }
        var top = original.top
        let bottom = original.bottom
        var whole = Poly()
        if top.degree >= bottom.degree {
            let division = try polyDivide(top, by: bottom)
            whole = division.quotient
            top = division.remainder
            steps.add("The top's power isn't lower than the bottom's, so divide first",
                      MathExpr.equationRow(.fraction(original.top.expression(v), bottom.expression(v)),
                                           .add(whole.expression(v), .fraction(top.expression(v), bottom.expression(v)))))
        }
        guard !top.isZero else {
            let answer = whole.expression(v)
            return MathSolution(problem: e.row, steps: steps.steps, answer: answer.row, answerText: answer.row.plainText)
        }
        guard let factored = factorization(of: bottom) else { throw CalcError.syntax("I couldn't factor the bottom") }
        let unknownX = Poly(.zero, .one)
        var factors: [(Poly, Int)] = []
        func addFactor(_ p: Poly) {
            if let index = factors.firstIndex(where: { $0.0 == p }) {
                factors[index].1 += 1
            } else {
                factors.append((p, 1))
            }
        }
        for _ in 0..<factored.xPower { addFactor(unknownX) }
        for linear in factored.linear { addFactor(linear) }
        if factored.rest.degree == 2 {
            addFactor(factored.rest)
        } else if factored.rest.degree > 2 {
            guard let pieces = quadraticPieces(factored.rest) else {
                throw CalcError.syntax("The bottom doesn't split into pieces small enough to work with")
            }
            for piece in pieces { addFactor(piece) }
        }
        func factorShown(_ base: Poly) -> MathExpr { base == unknownX ? .variable(v) : .group(base.expression(v)) }
        func raised(_ base: Poly, _ k: Int) -> MathExpr { k == 1 ? factorShown(base) : .power(factorShown(base), .number(.integer(k))) }

        var pieces: [FractionPiece] = []
        var full = Poly(.one)
        for (base, count) in factors {
            for j in 1...count { pieces.append(FractionPiece(base: base, power: j)) }
            for _ in 0..<count { full = try full.times(base) }
        }
        let content = try bottom.leading.divided(by: full.leading)
        let target = top.scaled(by: try Num.one.divided(by: content))
        let letters = ["A", "B", "C", "D", "E", "F", "G", "H", "J", "K", "L", "M"]

        // What each unknown is multiplied by once the bottom is cleared.
        var columns: [Poly] = []
        var multipliers: [MathExpr] = []
        for piece in pieces {
            var power = Poly(.one)
            for _ in 0..<piece.power { power = try power.times(piece.base) }
            let multiplier = try polyDivide(full, by: power).quotient
            if piece.quadratic { columns.append(try multiplier.times(unknownX)) }
            columns.append(multiplier)
            var parts: [MathExpr] = []
            for (base, count) in factors {
                let left = base == piece.base ? count - piece.power : count
                if left > 0 { parts.append(raised(base, left)) }
            }
            var product: MathExpr? = nil
            for part in parts { product = product.map { MathExpr.multiply($0, part, implicit: true) } ?? part }
            multipliers.append(product ?? .number(.one))
        }
        let n = columns.count
        guard n == full.degree, n <= letters.count else { throw CalcError.syntax("That bottom is too big to split") }
        var system: [[Num]] = []
        var rhs: [Num] = []
        for p in 0..<n {
            system.append(columns.map { $0.coefficient(p) })
            rhs.append(target.coefficient(p))
        }
        guard let values = solvedSystem(system, rhs) else { throw CalcError.syntax("Couldn't find the numbers on top") }

        var bottomShown: MathExpr? = nil
        for (base, count) in factors {
            let part = raised(base, count)
            bottomShown = bottomShown.map { MathExpr.multiply($0, part, implicit: true) } ?? part
        }
        var factoredBottom = bottomShown ?? .number(.one)
        if !content.isOne {
            factoredBottom = content.integer == -1 ? .negate(factoredBottom) : .multiply(.number(content), factoredBottom, implicit: true)
        }
        if factors.count > 1 || factors.contains(where: { $0.1 > 1 }) {
            steps.add("Factor the bottom", MathExpr.equationRow(bottom.expression(v), factoredBottom))
        }

        var generic: [(Bool, MathExpr)] = []
        var cleared: [(Bool, MathExpr)] = []
        var index = 0
        for (number, piece) in pieces.enumerated() {
            let numerator: MathExpr
            if piece.quadratic {
                numerator = .add(.multiply(.variable(letters[index]), .variable(v), implicit: true), .variable(letters[index + 1]))
                index += 2
            } else {
                numerator = .variable(letters[index])
                index += 1
            }
            generic.append((false, .fraction(numerator, raised(piece.base, piece.power))))
            let multiplier = multipliers[number]
            if case .number = multiplier {
                cleared.append((false, numerator))
            } else {
                let front: MathExpr = piece.quadratic ? .group(numerator) : numerator
                cleared.append((false, .multiply(front, multiplier, implicit: true)))
            }
        }
        var setupExplanation = "Give each factor of the bottom its own fraction"
        if pieces.contains(where: { $0.power > 1 }) { setupExplanation += ", with one for each power of a repeated factor" }
        if pieces.contains(where: { $0.quadratic }) { setupExplanation += ", and \(letters[0])x + \(letters[1]) over a factor with x²" }
        steps.add(setupExplanation, MathExpr.equationRow(.fraction(top.expression(v), factoredBottom), joinedTerms(generic)))
        steps.add(content.isOne ? "Multiply both sides by the bottom" : "Multiply both sides by the bottom and divide by \(content.plainText)",
                  MathExpr.equationRow(target.expression(v), joinedTerms(cleared)))

        let simple = factors.allSatisfy { $0.1 == 1 && $0.0.degree == 1 }
        if simple {
            for (k, piece) in pieces.enumerated() {
                guard let root = try? piece.base.c[0].negated.divided(by: piece.base.c[1]) else { continue }
                let left = target.value(at: root)
                let multiplier = columns[k].value(at: root)
                let name = letters[k]
                let scaledName = multiplier.isOne ? name : multiplier.integer == -1 ? "−" + name
                    : (multiplier.isExactNonInteger ? "(\(multiplier.plainText))" : multiplier.plainText) + name
                steps.add("Put \(v) = \(root.plainText) to make the other parts 0: \(left.plainText) = \(scaledName), so \(name) = \(values[k].plainText)",
                          MathExpr.equationRow(.variable(name), .number(values[k])))
            }
        } else {
            var equations: [String] = []
            for p in stride(from: n - 1, through: 0, by: -1) {
                var terms: [(Bool, MathExpr)] = []
                for (k, column) in columns.enumerated() {
                    let c = column.coefficient(p)
                    guard !c.isZero else { continue }
                    terms.append((c.isNegative, Poly.term(c.isNegative ? c.negated : c, power: 1, variable: letters[k])))
                }
                let label = p == 0 ? "numbers" : (p == 1 ? v : v + (superscriptText(String(p)) ?? "^\(p)"))
                equations.append("\(label): \(joinedTerms(terms).row.plainText) = \(target.coefficient(p).plainText)")
            }
            steps.add("Multiply out and match the amount of each power of \(v) on both sides", MathRow.text(equations.joined(separator: "; ")))
            steps.add("Solve these together", MathRow.text((0..<n).map { "\(letters[$0]) = \(values[$0].plainText)" }.joined(separator: ", ")))
        }

        var terms: [(Bool, MathExpr)] = []
        if !whole.isZero { terms.append((false, whole.expression(v))) }
        index = 0
        for piece in pieces {
            let denominator = raised(piece.base, piece.power)
            if piece.quadratic {
                let b = values[index]
                let c = values[index + 1]
                index += 2
                guard !(b.isZero && c.isZero) else { continue }
                var scale = 1
                for k in [b, c] {
                    if let r = k.rational, let next = Rational.lcm(scale, r.denominator) { scale = next }
                }
                var numerator = Poly(c.times(.integer(scale)), b.times(.integer(scale)))
                let negative = numerator.leading.isNegative
                if negative { numerator = numerator.negated }
                let below: MathExpr = scale == 1 ? denominator : .multiply(.number(.integer(scale)), denominator, implicit: true)
                terms.append((negative, .fraction(numerator.expression(v), below)))
            } else {
                let a = values[index]
                index += 1
                guard !a.isZero else { continue }
                terms.append(fractionTerm(a, over: denominator))
            }
        }
        let answer = joinedTerms(terms)
        steps.add("Put the numbers back into the fractions", answer.row)
        return MathSolution(problem: e.row, steps: steps.steps, answer: answer.row, answerText: answer.row.plainText)
    }

    /// k over a bottom, with a fraction's bottom number moved down: 1/(2(x − 1)).
    private static func fractionTerm(_ k: Num, over d: MathExpr) -> (Bool, MathExpr) {
        let size = k.isNegative ? k.negated : k
        if let r = size.rational, !r.isInteger {
            return (k.isNegative, .fraction(.number(.integer(r.numerator)), .multiply(.number(.integer(r.denominator)), d, implicit: true)))
        }
        return (k.isNegative, .fraction(.number(size), d))
    }

    /// A quartic as two whole-number x² factors: x⁴ + x³ + 2x² + x + 1 = (x² + 1)(x² + x + 1).
    /// (ax² + bx + c)(dx² + ex + f): try a·d = the x⁴ number and c·f = the plain number, then solve for b and e.
    private static func quadraticPieces(_ p: Poly) -> [Poly]? {
        guard p.degree == 4, var w = wholeNumbers(p.c) else { return nil }
        if w[4] < 0 { w = w.map { -$0 } }
        guard w.allSatisfy({ abs($0) <= 10_000 }), w[0] != 0 else { return nil }
        let a4 = w[4], a3 = w[3], a2 = w[2], a1 = w[1], a0 = w[0]
        for a in divisors(of: a4) {
            let d = a4 / a
            for size in divisors(of: abs(a0)) {
                for c in [size, -size] {
                    let f = a0 / c
                    var candidates: [(Int, Int)] = []
                    let det = d * c - a * f
                    if det != 0 {
                        let bTop = a3 * c - a * a1
                        let eTop = d * a1 - f * a3
                        if bTop % det == 0 && eTop % det == 0 { candidates.append((bTop / det, eTop / det)) }
                    } else {
                        for b in -60...60 where (a3 - b * d) % a == 0 { candidates.append((b, (a3 - b * d) / a)) }
                    }
                    for (b, e) in candidates where a * e + b * d == a3 && b * f + c * e == a1 && a * f + b * e + c * d == a2 {
                        return [Poly(.integer(c), .integer(b), .integer(a)), Poly(.integer(f), .integer(e), .integer(d))]
                    }
                }
            }
        }
        return nil
    }

    /// Solves a square system of equations exactly. Nil when there isn't exactly one answer.
    private static func solvedSystem(_ a: [[Num]], _ b: [Num]) -> [Num]? {
        let n = b.count
        var m: [[Num]] = []
        for (row, value) in zip(a, b) { m.append(row + [value]) }
        for col in 0..<n {
            guard let pivot = (col..<n).first(where: { !m[$0][col].isZero }) else { return nil }
            m.swapAt(pivot, col)
            guard let k = try? Num.one.divided(by: m[col][col]) else { return nil }
            m[col] = m[col].map { $0.times(k) }
            for r in 0..<n where r != col {
                let f = m[r][col]
                guard !f.isZero else { continue }
                for c in col...n { m[r][c] = m[r][c].minus(f.times(m[col][c])) }
            }
        }
        return m.map { $0[n] }
    }

    // MARK: Sequences and series

    private enum SequenceRule {
        case arithmetic(first: Num, difference: Num)
        case geometric(first: Num, ratio: Num)
        case quadratic(a: Num, b: Num, c: Num)
        case polynomial(Poly)
        case recurrence(p: Num, q: Num, start: [Num])
    }

    fileprivate static func sequenceRequest(_ text: String) throws -> MathSolution? {
        let small: [Character: Character] = [
            "₀": "0", "₁": "1", "₂": "2", "₃": "3", "₄": "4", "₅": "5", "₆": "6", "₇": "7", "₈": "8", "₉": "9", "ₙ": "n", "₋": "-", "₊": "+",
        ]
        let s = String(text.map { small[$0] ?? $0 })
        if let found = try infiniteSigma(s) { return found }
        if let found = try sigmaSum(s) { return found }
        if let found = try recursiveSequence(s) { return found }
        if let found = try givenSequence(s) { return found }
        guard s.contains(",") else { return nil }
        let start = #"^(?:the\s+)?"#
        let listTail = #"\s+(?:of|for|in)\s+(?:the\s+)?(?:sequence|series|pattern|list)?\s*:?\s*(.+)$"#
        if let g = groups(start + #"sum\s+of\s+(?:the\s+)?first\s+n\s+terms"# + listTail, s), let list = numberList(g[0]) {
            var steps = StepList()
            let rule = try sequenceRule(list.values, &steps)
            return try sumFormulaSolution(rule, problem: MathRow.text(list.text), steps: steps)
        }
        if let g = groups(start + #"is\s+([−-]?\d+(?:\.\d+)?(?:/\d+)?)\s+(?:a\s+)?(?:term\s+)?(?:of|in)\s+(?:the\s+)?(?:sequence|series|list)?\s*:?\s*(.+)$"#, s),
           let x = plainNumber(g[0]), let list = numberList(g[1]) {
            return try memberSolution(x, list.values, text: list.text)
        }
        if let g = groups(start + #"(?:nth|n-th|n\s*th|general|explicit)\s+(?:term|formula|rule)"# + listTail, s)
            ?? groups(start + #"(?:formula|rule|equation)"# + listTail, s),
           let list = numberList(g[0]) {
            var steps = StepList()
            let rule = try sequenceRule(list.values, &steps)
            return nthTermSolution(rule, problem: MathRow.text(list.text), steps: steps)
        }
        if let g = groups(start + #"(\d+)(?:st|nd|rd|th)?\s+term"# + listTail, s), let k = Int(g[0]), let list = numberList(g[1]) {
            var steps = StepList()
            let rule = try sequenceRule(list.values, &steps)
            return try kthTermSolution(rule, k, problem: MathRow.text(list.text), steps: steps)
        }
        if let g = groups(start + #"sum\s+of\s+(?:the\s+)?first\s+(\d+)\s+terms"# + listTail, s), let k = Int(g[0]),
           let list = numberList(g[1]) {
            var steps = StepList()
            let rule = try sequenceRule(list.values, &steps)
            return try partialSumSolution(rule, k, problem: MathRow.text(list.text), steps: steps)
        }
        if let g = groups(start + #"next\s+(?:(\d+|two|three|four|five)\s+)?(?:terms?|numbers?)"# + listTail, s), let list = numberList(g[1]) {
            let words = ["two": 2, "three": 3, "four": 4, "five": 5]
            let count = min(Int(g[0]) ?? words[g[0]] ?? 1, 20)
            var steps = StepList()
            let rule = try sequenceRule(list.values, &steps)
            var next: [Num] = []
            for k in (list.values.count + 1)...(list.values.count + count) { next.append(try termValue(rule, k)) }
            let text = next.map(\.plainText).joined(separator: ", ")
            steps.add("Keep the pattern going", MathRow.text(text))
            return MathSolution(problem: MathRow.text(list.text), steps: steps.steps, answer: MathRow.text(text), answerText: text,
                                notes: [ruleNote(rule)], value: next.first?.double, number: count == 1 ? next.first : nil)
        }
        if let g = groups(start + #"(?:sum|total)\s+(?:to\s+infinity\s+)?of\s+(?:the\s+)?(?:infinite\s+)?(?:geometric\s+|arithmetic\s+)?(?:series|sequence)?\s*:?\s*(.+)$"#, s),
           let list = numberList(g[0]) {
            var steps = StepList()
            if list.endless || has(#"\b(?:infinity|infinite)\b"#, s) {
                let rule = try sequenceRule(list.values, &steps)
                return try infiniteSumSolution(rule, problem: MathRow.text(list.text), steps: steps)
            }
            var total = Num.zero
            for value in list.values { total = total.plus(value) }
            steps.add("Add them up", MathRow.text(list.values.map(\.plainText).joined(separator: " + ") + " = " + total.plainText))
            return MathSolution(problem: MathRow.text(list.text), steps: steps.steps, answer: MathExpr.number(total).row,
                                answerText: total.plainText, notes: notes(for: total), value: total.double, number: total)
        }
        return nil
    }

    /// Numbers with commas between them, maybe ending in "...".
    private static func numberList(_ text: String) -> (values: [Num], endless: Bool, text: String)? {
        var body = text.trimmingCharacters(in: .whitespaces)
        var endless = false
        if body.hasSuffix("...") {
            endless = true
            body = String(body.dropLast(3))
        }
        let pieces = body.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && $0 != "..." }
        guard pieces.count >= 2 else { return nil }
        var values: [Num] = []
        for piece in pieces {
            guard let value = plainNumber(piece) else { return nil }
            values.append(value)
        }
        let shown = values.map(\.plainText).joined(separator: ", ") + (endless ? ", …" : "")
        return (values, endless, shown)
    }

    private static func sequenceRule(_ values: [Num], _ steps: inout StepList) throws -> SequenceRule {
        guard values.count >= 3 else { throw CalcError.syntax("Give at least 3 terms so the pattern is clear") }
        var differences: [Num] = []
        for i in 1..<values.count { differences.append(values[i].minus(values[i - 1])) }
        let shownCount = min(3, differences.count)
        if differences.allSatisfy({ $0 == differences[0] }) {
            let d = differences[0]
            let shown = (0..<shownCount).map { "\(values[$0 + 1].plainText) − \(factorText(values[$0])) = \(d.plainText)" }
            let size = d.isNegative ? d.negated.plainText + " less" : d.plainText + " more"
            let how = d.isZero ? "Every term is the same" : "Each term is \(size) than the one before"
            steps.add("\(how), so it's arithmetic with d = \(d.plainText)", MathRow.text(shown.joined(separator: ", ")))
            return .arithmetic(first: values[0], difference: d)
        }
        if values.allSatisfy({ !$0.isZero }) {
            var ratios: [Num] = []
            for i in 1..<values.count {
                if let r = try? values[i].divided(by: values[i - 1]) { ratios.append(r) }
            }
            if ratios.count == values.count - 1, ratios.allSatisfy({ $0 == ratios[0] }) {
                let r = ratios[0]
                let shown = (0..<shownCount).map { "\(values[$0 + 1].plainText) ÷ \(factorText(values[$0])) = \(r.plainText)" }
                steps.add("Each term is \(r.plainText) times the one before, so it's geometric with r = \(r.plainText)",
                          MathRow.text(shown.joined(separator: ", ")))
                return .geometric(first: values[0], ratio: r)
            }
        }
        if values.count >= 4 {
            var second: [Num] = []
            for i in 1..<differences.count { second.append(differences[i].minus(differences[i - 1])) }
            if second.allSatisfy({ $0 == second[0] }), !second[0].isZero {
                let a = try second[0].divided(by: .integer(2))
                let b = differences[0].minus(Num.integer(3).times(a))
                let c = values[0].minus(a).minus(b)
                let listed = differences.prefix(3).map(\.plainText).joined(separator: ", ")
                steps.add("The differences \(listed) change, but their differences are all \(second[0].plainText), so the rule is an² + bn + c",
                          MathRow.text("2a = \(second[0].plainText), 3a + b = \(differences[0].plainText), a + b + c = \(values[0].plainText)"))
                steps.add("Solve for a, b and c", MathRow.text("a = \(a.plainText), b = \(b.plainText), c = \(c.plainText)"))
                return .quadratic(a: a, b: b, c: c)
            }
        }
        if values.count >= 5, let found = try polynomialRule(values, &steps) { return found }
        if let found = recurrenceRule(values, &steps) { return found }
        throw CalcError.syntax("I can't find the pattern: the differences and the ratios both change")
    }

    private static func ruleNote(_ rule: SequenceRule) -> String {
        switch rule {
        case .arithmetic(let first, let d): return "Arithmetic: a₁ = \(first.plainText), d = \(d.plainText)"
        case .geometric(let first, let r): return "Geometric: a₁ = \(first.plainText), r = \(r.plainText)"
        case .quadratic(let a, let b, let c): return "Quadratic: a = \(a.plainText), b = \(b.plainText), c = \(c.plainText)"
        case .polynomial(let p): return "Polynomial: aₙ = " + p.expression("n").row.plainText
        case .recurrence(let p, let q, _): return "Each term from the two before: " + recurrenceText(p, q)
        }
    }

    /// aₙ as a formula in n.
    private static func nthExpression(_ rule: SequenceRule) -> MathExpr {
        let n = MathExpr.variable("n")
        switch rule {
        case .arithmetic(let first, let d):
            return Poly(first.minus(d), d).expression("n")
        case .geometric(let first, let r):
            if r.isOne { return .number(first) }
            if first == r { return .power(.number(r), n) }
            let power = MathExpr.power(.number(r), .subtract(n, .number(.one)))
            if first.isOne { return power }
            if first.integer == -1 { return .negate(power) }
            return .multiply(.number(first), power, implicit: false)
        case .quadratic(let a, let b, let c):
            return Poly(c, b, a).expression("n")
        case .polynomial(let p):
            return p.expression("n")
        case .recurrence(let p, let q, _):
            return .variable(String(recurrenceText(p, q).dropFirst(5)))
        }
    }

    private static func termValue(_ rule: SequenceRule, _ k: Int) throws -> Num {
        switch rule {
        case .arithmetic(let first, let d):
            return first.plus(Num.integer(k - 1).times(d))
        case .geometric(let first, let r):
            return first.times(try r.raised(to: .integer(k - 1)))
        case .quadratic(let a, let b, let c):
            let n = Num.integer(k)
            return a.times(n).times(n).plus(b.times(n)).plus(c)
        case .polynomial(let p):
            return p.value(at: .integer(k))
        case .recurrence(let p, let q, let start):
            if k <= start.count { return start[max(k - 1, 0)] }
            var before = start[0]
            var previous = start[1]
            for _ in 3...k { (before, previous) = (previous, p.times(previous).plus(q.times(before))) }
            return previous
        }
    }

    /// a with a small n or number underneath: aₙ, a₂₀.
    private static func subscriptLabel(_ letter: String, _ sub: String) -> (row: MathRow, text: String) {
        let small = sub == "n" ? "ₙ" : (subscriptText(sub) ?? "_" + sub)
        return (MathRow([.text(letter), .lowered(MathRow.text(sub))]), letter + small)
    }

    private static func nthTermSolution(_ rule: SequenceRule, problem: MathRow, steps: StepList) -> MathSolution {
        var steps = steps
        let label = subscriptLabel("a", "n")
        let formula = nthExpression(rule)
        let equals = MathRow.text(" = ")
        switch rule {
        case .arithmetic(let first, let d):
            let bracket = MathExpr.group(.subtract(.variable("n"), .number(.one)))
            let size = d.isNegative ? d.negated : d
            let scaled: MathExpr = size.isOne ? bracket : .multiply(.number(size), bracket, implicit: true)
            let general: MathExpr = d.isNegative ? .subtract(.number(first), scaled) : .add(.number(first), scaled)
            steps.add("Use aₙ = a₁ + (n − 1)d with a₁ = \(first.plainText) and d = \(d.plainText)", label.row + equals + general.row)
            steps.add("Multiply out and simplify", label.row + equals + formula.row)
        case .geometric(let first, let r):
            let extra = first == r && !r.isOne ? ". Here a₁ = r, so it's rⁿ" : ""
            steps.add("Use aₙ = a₁ · rⁿ⁻¹ with a₁ = \(first.plainText) and r = \(r.plainText)\(extra)", label.row + equals + formula.row)
        case .quadratic:
            steps.add("Put a, b and c into an² + bn + c", label.row + equals + formula.row)
        case .polynomial:
            break
        case .recurrence(let p, let q, _):
            let text = recurrenceText(p, q)
            steps.add("There's no simple formula in n: each term is built from the two before", MathRow.text(text))
            return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(text), answerText: text,
                                notes: ["It starts from the first two terms"])
        }
        return MathSolution(problem: problem, steps: steps.steps, answer: label.row + equals + formula.row,
                            answerText: label.text + " = " + formula.row.plainText, notes: [ruleNote(rule)])
    }

    private static func kthTermSolution(_ rule: SequenceRule, _ k: Int, problem: MathRow, steps: StepList) throws -> MathSolution {
        guard k >= 1, k <= 100_000 else { throw CalcError.syntax("Pick a term from 1 to 100,000") }
        var steps = steps
        let label = subscriptLabel("a", String(k))
        let value = try termValue(rule, k)
        let working: String
        let explanation: String
        switch rule {
        case .arithmetic(let first, let d):
            explanation = "Put n = \(k) into aₙ = a₁ + (n − 1)d"
            working = "\(first.plainText) + \(k - 1) × \(factorText(d))"
        case .geometric(let first, let r):
            explanation = "Put n = \(k) into aₙ = a₁ · rⁿ⁻¹"
            working = "\(factorText(first)) × \(factorText(r))\(superscriptText(String(k - 1)) ?? "^\(k - 1)")"
        case .quadratic(let a, let b, let c):
            explanation = "Put n = \(k) into an² + bn + c"
            working = "\(factorText(a)) × \(k)² + \(factorText(b)) × \(k) + \(factorText(c))"
        case .polynomial(let p):
            explanation = "Put n = \(k) into aₙ = \(p.expression("n").row.plainText)"
            working = substitute(p.expression("n"), variable: "n", with: .integer(k)).row.plainText
        case .recurrence(let p, let q, _):
            explanation = "Keep using \(recurrenceText(p, q)) up to n = \(k)"
            if k >= 3 {
                let previous = try termValue(rule, k - 1)
                let before = try termValue(rule, k - 2)
                working = recurrenceWorking(p, q, previous, before)
            } else {
                working = value.plainText
            }
        }
        steps.add(explanation, label.row + MathRow.text(" = \(working) = ") + MathExpr.number(value).row)
        let answer = label.row + MathRow.text(" = ") + MathExpr.number(value).row
        return MathSolution(problem: problem, steps: steps.steps, answer: answer, answerText: label.text + " = " + value.plainText,
                            notes: [ruleNote(rule)] + notes(for: value), value: value.double, number: value)
    }

    private static func partialSumSolution(_ rule: SequenceRule, _ k: Int, problem: MathRow, steps: StepList) throws -> MathSolution {
        guard k >= 1, k <= 100_000 else { throw CalcError.syntax("Pick from 1 to 100,000 terms") }
        var steps = steps
        let label = subscriptLabel("S", String(k))
        let total: Num
        switch rule {
        case .arithmetic(let first, let d):
            let last = first.plus(Num.integer(k - 1).times(d))
            total = try Num.integer(k).times(first.plus(last)).divided(by: .integer(2))
            steps.add("Use Sₙ = n/2 × (2a₁ + (n − 1)d)",
                      label.row + MathRow.text(" = \(k)/2 × (2 × \(factorText(first)) + \(k - 1) × \(factorText(d))) = ") + MathExpr.number(total).row)
        case .geometric(let first, let r):
            if r.isOne {
                total = Num.integer(k).times(first)
                steps.add("Every term is the same, so Sₙ = n × a₁", label.row + MathRow.text(" = \(k) × \(factorText(first)) = ") + MathExpr.number(total).row)
            } else {
                total = try first.times(try r.raised(to: .integer(k)).minus(.one)).divided(by: r.minus(.one))
                let raised = superscriptText(String(k)) ?? "^\(k)"
                steps.add("Use Sₙ = a₁(rⁿ − 1)/(r − 1)",
                          label.row + MathRow.text(" = \(factorText(first)) × (\(factorText(r))\(raised) − 1)/(\(factorText(r)) − 1) = ") + MathExpr.number(total).row)
            }
        case .quadratic, .polynomial, .recurrence:
            var sum = Num.zero
            var shown: [String] = []
            for n in 1...k {
                let value = try termValue(rule, n)
                sum = sum.plus(value)
                if n <= 4 || n == k { shown.append(value.plainText) } else if n == 5 { shown.append("…") }
            }
            total = sum
            steps.add("Add the first \(k) terms", label.row + MathRow.text(" = " + shown.joined(separator: " + ") + " = ") + MathExpr.number(total).row)
        }
        let answer = label.row + MathRow.text(" = ") + MathExpr.number(total).row
        return MathSolution(problem: problem, steps: steps.steps, answer: answer, answerText: label.text + " = " + total.plainText,
                            notes: [ruleNote(rule)] + notes(for: total), value: total.double, number: total)
    }

    private static func infiniteSumSolution(_ rule: SequenceRule, problem: MathRow, steps: StepList) throws -> MathSolution {
        var steps = steps
        if case .geometric(let first, let r) = rule, abs(r.double) < 1 {
            let total = try first.divided(by: Num.one.minus(r))
            let size = r.isNegative ? r.negated : r
            steps.add("|r| = \(size.plainText) is less than 1, so the terms shrink and the sum settles: S = a₁/(1 − r)",
                      MathRow.text("S = ") + MathExpr.fraction(.number(first), .subtract(.number(.one), .number(r))).row
                        + MathRow.text(" = ") + MathExpr.number(total).row)
            let answer = MathRow.text("S = ") + MathExpr.number(total).row
            return MathSolution(problem: problem, steps: steps.steps, answer: answer, answerText: answer.plainText,
                                notes: [ruleNote(rule)] + notes(for: total), value: total.double, number: total)
        }
        if case .arithmetic(let first, let d) = rule, first.isZero, d.isZero {
            let answer = MathRow.text("S = 0")
            steps.add("Every term is 0", answer)
            return MathSolution(problem: problem, steps: steps.steps, answer: answer, answerText: "S = 0", value: 0, number: .zero)
        }
        let text = "No sum: the series diverges"
        steps.add("The terms don't shrink toward 0, so adding them forever never settles", MathRow.text(text))
        return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(text), answerText: text, notes: [ruleNote(rule)])
    }

    /// "sum of 2k + 1 for k = 1 to 10", "sum from k = 1 to 5 of k²".
    private static func sigmaSum(_ s: String) throws -> MathSolution? {
        let number = #"([−-]?\d+)"#
        var parts: [String]? = nil
        if let g = groups(#"^(?:the\s+)?(?:sum|summation|σ|∑)\s*(?:of\s+)?(.+?)\s*,?\s+(?:for|from|where|with)\s+([a-z])\s*=\s*"# + number
                          + #"\s*(?:to|through|until|up\s+to)\s*"# + number + "$", s) {
            parts = g
        } else if let g = groups(#"^(?:the\s+)?(?:sum|summation|σ|∑)\s*(?:from\s+)?([a-z])\s*=\s*"# + number + #"\s*(?:to|through)\s*"# + number
                                 + #"\s*(?:of\s+)?(.+)$"#, s) {
            parts = [g[3], g[0], g[1], g[2]]
        }
        guard let p = parts,
              let low = Int(p[2].replacingOccurrences(of: "−", with: "-")),
              let high = Int(p[3].replacingOccurrences(of: "−", with: "-")),
              let e = try? MathParser.parse(prepare(p[0])), e.variables.isSubset(of: [p[1]]) else { return nil }
        let letter = p[1]
        guard high >= low, high - low < 10_000 else { throw CalcError.syntax("Sums can have up to 10,000 terms") }
        var steps = StepList()
        var total = Num.zero
        var shown: [String] = []
        let count = high - low + 1
        for k in low...high {
            let value = try evaluate(e, x: .integer(k))
            total = total.plus(value)
            if count <= 8 || k - low < 4 || k == high {
                shown.append(factorText(value))
            } else if k - low == 4 {
                shown.append("…")
            }
        }
        let problem = MathRow.text("Sum of ") + e.row + MathRow.text(" for \(letter) = \(low) to \(high)")
        steps.add("Put \(letter) = \(low), \(low + 1), … up to \(high) into \(e.row.plainText) and write out the \(count) terms",
                  MathRow.text(shown.joined(separator: " + ")))
        if let p1 = try? polynomial(e, variable: letter), p1.degree == 1, count > 2 {
            let first = p1.value(at: .integer(low))
            let last = p1.value(at: .integer(high))
            steps.add("The terms go up evenly, so the sum is (number of terms)/2 × (first + last)",
                      MathRow.text("\(count)/2 × (\(first.plainText) + \(factorText(last))) = ") + MathExpr.number(total).row)
        } else {
            steps.add("Add them up", MathExpr.number(total).row)
        }
        return MathSolution(problem: problem, steps: steps.steps, answer: MathExpr.number(total).row, answerText: total.plainText,
                            notes: notes(for: total), value: total.double, number: total)
    }

    /// "12th term of the arithmetic sequence a₁ = 5, d = 3", "sum of the first 6 terms of a geometric series with a₁ = 3, r = 2".
    private static func givenSequence(_ s: String) throws -> MathSolution? {
        guard let kind = groups(#"\b(arithmetic|geometric)\b"#, s)?.first else { return nil }
        let number = #"([−-]?\s*\d+(?:\.\d+)?(?:\s*/\s*\d+)?)"#
        if let found = try twoGivenTerms(kind, s, number) { return try givenSequenceAnswer(found.rule, s, steps: found.steps) }
        guard let firstText = (groups(#"\b[au]_?1\s*=\s*"# + number, s) ?? groups(#"\bfirst\s+term\s*(?:of|is|=|:)?\s*"# + number, s))?.first,
              let first = plainNumber(firstText) else { return nil }
        let rule: SequenceRule
        var steps = StepList()
        if kind == "arithmetic" {
            guard let dText = (groups(#"\bd\s*=\s*"# + number, s) ?? groups(#"\bcommon\s+difference\s*(?:of|is|=|:)?\s*"# + number, s))?.first,
                  let d = plainNumber(dText) else { return nil }
            rule = .arithmetic(first: first, difference: d)
            steps.add("It's arithmetic: start at a₁ = \(first.plainText) and add d = \(d.plainText) each time", MathRow.text(ruleNote(rule)))
        } else {
            guard let rText = (groups(#"\br\s*=\s*"# + number, s) ?? groups(#"\b(?:common\s+)?ratio\s*(?:of|is|=|:)?\s*"# + number, s))?.first,
                  let r = plainNumber(rText) else { return nil }
            rule = .geometric(first: first, ratio: r)
            steps.add("It's geometric: start at a₁ = \(first.plainText) and multiply by r = \(r.plainText) each time", MathRow.text(ruleNote(rule)))
        }
        return try givenSequenceAnswer(rule, s, steps: steps)
    }

    // MARK: Log rules

    fileprivate static func logRulesRequest(_ text: String) throws -> MathSolution? {
        let rules = #"(?:use\s+(?:the\s+)?(?:log(?:arithm)?\s+)?(?:rules|laws|properties)\s+(?:of\s+logs?\s+)?to\s+)?"#
        if let g = groups("^" + rules + #"expand\s*(?:the\s+(?:log(?:arithm)?|expression)\s*)?:?\s*(.+)$"#, text) {
            guard let e = try? MathParser.parse(prepare(g[0])), logCount(e) > 0 else { return nil }
            return try expandedLog(e)
        }
        let condensing = [
            "^" + rules + #"(?:condense|combine|contract)\s*(?:the\s+(?:logs?|logarithms?|expression)\s*)?:?\s*(.+?)(?:\s+(?:into|as)\s+(?:a\s+|one\s+)?single\s+log(?:arithm)?)?$"#,
            #"^(?:write|express|rewrite)\s+(.+?)\s+as\s+(?:a\s+|one\s+)?single\s+log(?:arithm)?$"#,
        ]
        for pattern in condensing {
            if let g = groups(pattern, text) {
                guard let e = try? MathParser.parse(prepare(g[0])), logCount(e) > 0 else { return nil }
                return try condensedLog(e)
            }
        }
        return nil
    }

    /// x, x², √x, ∛x, x^(2/3): an atom raised to a positive fraction.
    private static func raisedForm(_ atom: MathExpr, _ power: Rational) -> MathExpr {
        if power == Rational(1) { return atom }
        let base = groupIfNeeded(atom)
        if power.numerator == 1 && power.denominator == 2 { return .root(atom) }
        if power.numerator == 1 && power.denominator > 2 { return .function("root_\(power.denominator)", base) }
        if power.isInteger { return .power(base, .number(.integer(power.numerator))) }
        return .power(base, .number(.exact(power)))
    }

    /// Several atoms multiplied: numbers first, then letters, then roots: 8x, x²y, y√x.
    private static func productForm(_ parts: [(MathExpr, Rational)]) -> MathExpr {
        func partRank(_ part: (MathExpr, Rational)) -> Int {
            if part.0.variables.isEmpty { return 0 }
            return part.1.isInteger ? 1 : 2
        }
        var ordered: [(MathExpr, Rational)] = []
        for level in 0...2 { ordered += parts.filter { partRank($0) == level } }
        var result: MathExpr? = nil
        for part in ordered {
            var piece = raisedForm(part.0, part.1)
            switch piece {
            case .add, .subtract, .negate: piece = .group(piece)
            default: break
            }
            result = result.map { MathExpr.multiply($0, piece, implicit: true) } ?? piece
        }
        return result ?? .number(.one)
    }

    /// k·log(a) with k a positive fraction: 2log(x), ln(y)/2, 3log(x)/4.
    private static func coefficientTimes(_ k: Rational, _ e: MathExpr) -> MathExpr {
        if k == Rational(1) { return e }
        if k.isInteger { return .multiply(.number(.integer(k.numerator)), e, implicit: true) }
        let top: MathExpr = k.numerator == 1 ? e : .multiply(.number(.integer(k.numerator)), e, implicit: true)
        return .fraction(top, .number(.integer(k.denominator)))
    }

    /// log₂(8) = 3, ln(e) = 1. Nil when it isn't a neat number.
    private static func numericLog(_ name: String, _ atom: MathExpr) -> Num? {
        if name == "ln", atom == .constant("e") { return .one }
        guard atom.variables.isEmpty, !mentionsPi(atom), let value = try? evaluate(atom) else { return nil }
        if value.isOne { return .zero }
        guard let base = logBase(name) else { return nil }
        return exactLog(value, base: .integer(base))
    }

    /// The pieces multiplied inside a log, each with its power: x²y/z → x (2), y (1), z (−1).
    private static func logFactors(_ e: MathExpr, power: Rational, into list: inout [(MathExpr, Rational)]) throws {
        switch e {
        case .group(let a):
            try logFactors(a, power: power, into: &list)
        case .multiply(let a, let b, _):
            try logFactors(a, power: power, into: &list)
            try logFactors(b, power: power, into: &list)
        case .fraction(let a, let b), .divide(let a, let b):
            try logFactors(a, power: power, into: &list)
            try logFactors(b, power: power.negated, into: &list)
        case .power(let a, let b):
            if b.variables.isEmpty, let k = (try? evaluate(b))?.rational, let p = power.multiplied(by: k) {
                try logFactors(a, power: p, into: &list)
            } else {
                list.append((e, power))
            }
        case .root(let a):
            guard let half = Rational(1, 2), let p = power.multiplied(by: half) else { throw CalcError.overflow }
            try logFactors(a, power: p, into: &list)
        case .function(let name, let a) where MathExpr.rootIndex(name) != nil:
            guard let n = MathExpr.rootIndex(name), let p = power.divided(by: Rational(n)) else { throw CalcError.overflow }
            try logFactors(a, power: p, into: &list)
        case .number(let n) where n.isOne:
            break
        default:
            list.append((e, power))
        }
    }

    private static func expandedLog(_ e: MathExpr) throws -> MathSolution {
        guard case .function(let name, let argument) = stripped(e), isLog(name) else {
            throw CalcError.syntax("Give one log to expand, like log(x²y/z)")
        }
        var factors: [(MathExpr, Rational)] = []
        try logFactors(argument, power: Rational(1), into: &factors)
        var merged: [(MathExpr, Rational)] = []
        for f in factors {
            if let index = merged.firstIndex(where: { $0.0 == f.0 }) {
                guard let sum = merged[index].1.adding(f.1) else { throw CalcError.overflow }
                merged[index].1 = sum
            } else {
                merged.append(f)
            }
        }
        merged = merged.filter { $0.1.numerator != 0 }
        guard !merged.isEmpty else { throw CalcError.syntax("That log is 0") }
        func logOf(_ atom: MathExpr) -> MathExpr { .function(name, atom) }
        var steps = StepList()
        let ups = merged.filter { $0.1.numerator > 0 }
        let downs = merged.filter { $0.1.numerator < 0 }.map { ($0.0, $0.1.negated) }
        if !ups.isEmpty && !downs.isEmpty {
            steps.add("Quotient rule: log(a/b) = log(a) − log(b)",
                      MathExpr.subtract(logOf(productForm(ups)), logOf(productForm(downs))).row)
        }
        let signed: [(MathExpr, Rational, Bool)] = ups.map { ($0.0, $0.1, false) } + downs.map { ($0.0, $0.1, true) }
        if ups.count > 1 || downs.count > 1 {
            steps.add("Product rule: log(ab) = log(a) + log(b)", joinedTerms(signed.map { ($0.2, logOf(raisedForm($0.0, $0.1))) }).row)
        }
        if signed.contains(where: { $0.1 != Rational(1) }) {
            steps.add("Power rule: log(aᵏ) = k·log(a)", joinedTerms(signed.map { ($0.2, coefficientTimes($0.1, logOf($0.0))) }).row)
        }
        var constant = Num.zero
        var worked: [String] = []
        var terms: [(Bool, MathExpr)] = []
        for (atom, power, negative) in signed {
            if let value = numericLog(name, atom) {
                let k = Num.exact(power).times(value)
                constant = negative ? constant.minus(k) : constant.plus(k)
                worked.append("\(logOf(atom).row.plainText) = \(value.plainText)")
                continue
            }
            terms.append((negative, coefficientTimes(power, logOf(atom))))
        }
        if !constant.isZero { terms.insert((constant.isNegative, .number(constant.isNegative ? constant.negated : constant)), at: 0) }
        let answer = joinedTerms(terms)
        if !worked.isEmpty { steps.add("Work out the log of the number: " + worked.joined(separator: ", "), answer.row) }
        if steps.steps.isEmpty { steps.add("There's nothing inside to split up", answer.row) }
        return MathSolution(problem: e.row, steps: steps.steps, answer: answer.row, answerText: answer.row.plainText)
    }

    private static func condensedLog(_ e: MathExpr) throws -> MathSolution {
        var name: String? = nil
        var parts: [(MathExpr, Rational)] = []
        var leftover = Num.zero
        for (k, term) in additiveTerms(e, sign: .one) {
            var coefficient = k
            var core = stripped(term)
            if case .fraction(let top, let bottom) = core, bottom.variables.isEmpty, !containsFunction(bottom), let q = try? evaluate(bottom) {
                coefficient = try coefficient.divided(by: q)
                core = stripped(top)
            }
            if case .fraction(let top, let bottom) = core, top.variables.isEmpty, !containsFunction(top), let p = try? evaluate(top),
               case .multiply(let a, let b, _) = stripped(bottom), a.variables.isEmpty, !containsFunction(a), let q = try? evaluate(a) {
                // 1/2log(x) read as ½·log(x).
                coefficient = coefficient.times(try p.divided(by: q))
                core = stripped(b)
            }
            if case .multiply(let a, let b, _) = core, a.variables.isEmpty, !containsFunction(a), let m = try? evaluate(a) {
                coefficient = coefficient.times(m)
                core = stripped(b)
            }
            if case .function(let n, let argument) = core, isLog(n) {
                if let existing = name, existing != n { throw CalcError.syntax("Only logs with the same base combine into one") }
                name = n
                guard let r = coefficient.rational else { throw CalcError.syntax("The numbers in front need to be exact") }
                parts.append((stripped(argument), r))
            } else if core.variables.isEmpty, !containsFunction(core), let value = try? evaluate(core) {
                leftover = leftover.plus(coefficient.times(value))
            } else {
                throw CalcError.syntax("Only logs combine into one log")
            }
        }
        guard let base = name, !parts.isEmpty else { throw CalcError.syntax("There's no log to combine") }
        func logOf(_ atom: MathExpr) -> MathExpr { .function(base, atom) }
        var steps = StepList()
        if !leftover.isZero {
            guard let c = leftover.integer, abs(c) <= 6 else { throw CalcError.syntax("Only whole numbers can join the logs") }
            let atom: MathExpr
            if let b = logBase(base) {
                guard let value = Rational(b).power(abs(c)) else { throw CalcError.overflow }
                atom = .number(.exact(value))
            } else {
                atom = abs(c) == 1 ? .constant("e") : .power(.constant("e"), .number(.integer(abs(c))))
            }
            parts.append((atom, Rational(c < 0 ? -1 : 1)))
            steps.add("Write the plain number \(leftover.plainText) as a log", MathExpr.equationRow(.number(.integer(abs(c))), logOf(atom)))
        }
        let ups = parts.filter { $0.1.numerator > 0 }
        let downs = parts.filter { $0.1.numerator < 0 }.map { ($0.0, $0.1.negated) }
        if parts.contains(where: { $0.1 != Rational(1) && $0.1 != Rational(-1) }) {
            let terms: [(Bool, MathExpr)] = ups.map { (false, logOf(raisedForm($0.0, $0.1))) } + downs.map { (true, logOf(raisedForm($0.0, $0.1))) }
            steps.add("Power rule: k·log(a) = log(aᵏ)", joinedTerms(terms).row)
        }
        if ups.count > 1 || downs.count > 1 {
            var terms: [(Bool, MathExpr)] = []
            if !ups.isEmpty { terms.append((false, logOf(productForm(ups)))) }
            if !downs.isEmpty { terms.append((true, logOf(productForm(downs)))) }
            steps.add("Product rule: log(a) + log(b) = log(ab)", joinedTerms(terms).row)
        }
        let combined: MathExpr
        if downs.isEmpty {
            combined = logOf(productForm(ups))
        } else {
            combined = logOf(.fraction(ups.isEmpty ? .number(.one) : productForm(ups), productForm(downs)))
            steps.add("Quotient rule: log(a) − log(b) = log(a/b)", combined.row)
        }
        if steps.steps.last?.math != combined.row { steps.add("It's one log already", combined.row) }
        return MathSolution(problem: e.row, steps: steps.steps, answer: combined.row, answerText: combined.row.plainText)
    }

    // MARK: Conic sections

    fileprivate static func conicRequest(_ text: String) throws -> MathSolution? {
        if has(#"^(?:vertex|turning\s+point|axis\s+of\s+symmetry|zeros?|roots?|intercepts?)\b"#, text) { return nil }
        let named = has(#"\b(?:conic|circle|ellipse|hyperbola|parabola|cent(?:er|re)|radius|vertex|vertices|foci|focus|directrix|asymptotes?|identify|classify)\b"#, text)
        var body = text
        if named {
            body = replacingMatches(of: #"\b[a-z]{2,}\b"#, in: body, with: " ")
            body = replacingMatches(of: #"^[\s,:;]+"#, in: body, with: "")
        }
        guard !body.contains(","), !body.contains(";"), body.filter({ $0 == "=" }).count == 1,
              !body.contains(where: { "<>≤≥".contains($0) }),
              body.allSatisfy({ !$0.isLetter || $0 == "x" || $0 == "y" }) else { return nil }
        let sides = prepare(body).split(separator: "=", omittingEmptySubsequences: false).map(String.init)
        guard sides.count == 2,
              let left = try? MathParser.parse(sides[0]), let right = try? MathParser.parse(sides[1]),
              left.variables.union(right.variables) == ["x", "y"],
              let p = try? mpoly(.subtract(left, right)) else { return nil }
        let allowed: Set<[String: Int]> = [["x": 2], ["y": 2], ["x": 1], ["y": 1], ["x": 1, "y": 1], [:]]
        let used = p.terms.filter { !$0.value.isZero }
        guard used.keys.allSatisfy({ allowed.contains($0) }) else { return nil }
        func coefficient(_ key: [String: Int]) -> Num { used[key] ?? .zero }
        let a = coefficient(["x": 2])
        let c = coefficient(["y": 2])
        let d = coefficient(["x": 1])
        let e = coefficient(["y": 1])
        let f = coefficient([:])
        let problem = MathExpr.equationRow(left, right)
        let b = coefficient(["x": 1, "y": 1])
        if !b.isZero { return try rotatedConic(a: a, b: b, c: c, d: d, e: e, f: f, problem: problem, named: named) }
        if !a.isZero && !c.isZero {
            return try centralConic(a: a, c: c, d: d, e: e, f: f, problem: problem, named: named)
        }
        if !a.isZero {
            // y = x² + … is usually a function problem, so only treat it as a conic when asked.
            guard !e.isZero, has(#"\b(?:conic|parabola|identify|classify|focus|directrix)\b"#, text) else { return nil }
            return try parabola(squared: "x", other: "y", a: a, linear: d, otherLinear: e, constant: f, problem: problem)
        }
        guard !c.isZero, !d.isZero else { return nil }
        return try parabola(squared: "y", other: "x", a: c, linear: e, otherLinear: d, constant: f, problem: problem)
    }

    /// (x − h)², or x² when h is 0.
    private static func squareOf(_ v: String, _ h: Num) -> MathExpr {
        let two = MathExpr.number(.integer(2))
        return h.isZero ? .power(.variable(v), two) : .power(.group(Poly(h.negated, .one).expression(v)), two)
    }

    /// k times something, written 4(x − 2)², −(x − 2)² or (x − 2)².
    private static func timesSquare(_ k: Num, _ s: MathExpr) -> MathExpr {
        if k.isOne { return s }
        if k.integer == -1 { return .negate(s) }
        return .multiply(.number(k), s, implicit: true)
    }

    /// Two points h ± offset along one direction: "(−1, 2) and (5, 2)", or "(2 ± √5, −1)".
    private static func offsetPoints(_ h: Num, _ k: Num, _ offset: MathExpr, alongX: Bool) -> String {
        if case .number(let n) = offset {
            let low = alongX ? "(\(h.minus(n).plainText), \(k.plainText))" : "(\(h.plainText), \(k.minus(n).plainText))"
            let high = alongX ? "(\(h.plus(n).plainText), \(k.plainText))" : "(\(h.plainText), \(k.plus(n).plainText))"
            return "\(low) and \(high)"
        }
        let middle = alongX ? h : k
        let shifted = middle.isZero ? "±\(offset.row.plainText)" : "\(middle.plainText) ± \(offset.row.plainText)"
        return alongX ? "(\(shifted), \(k.plainText))" : "(\(h.plainText), \(shifted))"
    }

    /// Circles, ellipses and hyperbolas: ax² + cy² + dx + ey + f = 0.
    private static func centralConic(a: Num, c: Num, d: Num, e: Num, f: Num, problem: MathRow, named: Bool) throws -> MathSolution? {
        var steps = StepList()
        let two = Num.integer(2)
        let h = try d.negated.divided(by: two.times(a))
        let k = try e.negated.divided(by: two.times(c))
        let r = a.times(h).times(h).plus(c.times(k).times(k)).minus(f)
        let xs = squareOf("x", h)
        let ys = squareOf("y", k)
        let shiftedLeft: MathExpr = c.isNegative ? .subtract(timesSquare(a, xs), timesSquare(c.negated, ys)) : .add(timesSquare(a, xs), timesSquare(c, ys))
        if !d.isZero || !e.isZero {
            let xPart = Poly(.zero, d, a).expression("x")
            let yPart = Poly(.zero, e, c).expression("y")
            steps.add("Put the x terms together and the y terms together, with the plain number on the other side",
                      MathExpr.equationRow(.add(.group(xPart), .group(yPart)), .number(f.negated)))
            steps.add("Complete the square for x and for y, adding the same amounts to both sides", MathExpr.equationRow(shiftedLeft, .number(r)))
        } else if !f.isZero {
            steps.add("Move the plain number to the other side", MathExpr.equationRow(shiftedLeft, .number(r)))
        }
        let point = "(\(h.plainText), \(k.plainText))"
        let underX = try r.divided(by: a)
        let underY = try r.divided(by: c)

        if abs(a.double - c.double) < 1e-12 {
            guard underX.double > 0 else {
                guard named else { return nil }
                let text = underX.isZero ? "A single point: \(point)" : "No points: a sum of squares can't be negative"
                steps.add("The right side is \(underX.isZero ? "0" : "negative")", MathRow.text(text))
                return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(text), answerText: text)
            }
            let standard = MathExpr.equationRow(.add(xs, ys), .number(underX))
            if !a.isOne { steps.add("Divide both sides by \(a.plainText)", standard) }
            let radius = rootForm(underX)
            steps.add("Compare with (x − h)² + (y − k)² = r²: the center is \(point) and r = √\(underX.plainText)", MathRow.text("r = ") + radius.row)
            let answer = "Circle: center \(point), radius \(radius.row.plainText)"
            return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(answer), answerText: answer,
                                notes: ["Standard form: " + standard.plainText])
        }

        if a.double * c.double > 0 {
            guard underX.double > 0 && underY.double > 0 else {
                guard named else { return nil }
                let text = r.isZero ? "A single point: \(point)" : "No points: the left side can't be negative"
                return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(text), answerText: text)
            }
            let standardLeft = MathExpr.add(.fraction(xs, .number(underX)), .fraction(ys, .number(underY)))
            let standard = MathExpr.equationRow(standardLeft, .number(.one))
            steps.add("Divide both sides by \(r.plainText) to get 1 on the right", standard)
            let wide = underX.double >= underY.double
            let major = wide ? underX : underY
            let minor = wide ? underY : underX
            let semiMajor = rootForm(major)
            let semiMinor = rootForm(minor)
            let focal = rootForm(major.minus(minor))
            steps.add("The bigger number, \(major.plainText), is under \(wide ? "x" : "y"), so the long axis runs \(wide ? "across" : "up and down"): a = √\(major.plainText), b = √\(minor.plainText)",
                      MathRow.text("a = ") + semiMajor.row + MathRow.text(", b = ") + semiMinor.row)
            let answer = "Ellipse: center \(point), a = \(semiMajor.row.plainText), b = \(semiMinor.row.plainText)"
            let notes = [
                "Standard form: " + standard.plainText,
                "Vertices: " + offsetPoints(h, k, semiMajor, alongX: wide),
                "Foci: " + offsetPoints(h, k, focal, alongX: wide) + " (c = \(focal.row.plainText))",
            ]
            return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(answer), answerText: answer, notes: notes)
        }

        guard !r.isZero else {
            guard named else { return nil }
            let text = "Two crossing lines through \(point)"
            return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(text), answerText: text)
        }
        let sideways = underX.double > 0
        let a2 = sideways ? underX : underY
        let b2 = sideways ? underY.negated : underX.negated
        let first = sideways ? xs : ys
        let second = sideways ? ys : xs
        let standard = MathExpr.equationRow(.subtract(.fraction(first, .number(a2)), .fraction(second, .number(b2))), .number(.one))
        steps.add("Divide both sides by \(r.plainText) to get 1 on the right", standard)
        let semiA = rootForm(a2)
        let semiB = rootForm(b2)
        let focal = rootForm(a2.plus(b2))
        let opens = sideways ? "left and right" : "up and down"
        steps.add("The minus sign makes it a hyperbola. The positive part has \(sideways ? "x" : "y"), so it opens \(opens): a = √\(a2.plainText), b = √\(b2.plainText)",
                  MathRow.text("a = ") + semiA.row + MathRow.text(", b = ") + semiB.row)
        let slope = rootForm(try (sideways ? b2 : a2).divided(by: sideways ? a2 : b2))
        let slopeRaw = slope.row.plainText
        let slopeText = slopeRaw == "1" ? "" : (slopeRaw.contains("/") ? "(\(slopeRaw))" : slopeRaw)
        let across = h.isZero ? "x" : "(" + Poly(h.negated, .one).expression("x").row.plainText + ")"
        let asymptotes = k.isZero ? "y = ±\(slopeText)\(across)" : "y = \(k.plainText) ± \(slopeText)\(across)"
        let answer = "Hyperbola: center \(point), opens \(opens), a = \(semiA.row.plainText), b = \(semiB.row.plainText)"
        let notes = [
            "Standard form: " + standard.plainText,
            "Vertices: " + offsetPoints(h, k, semiA, alongX: sideways),
            "Foci: " + offsetPoints(h, k, focal, alongX: sideways) + " (c = \(focal.row.plainText))",
            "Asymptotes: " + asymptotes,
        ]
        return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(answer), answerText: answer, notes: notes)
    }

    /// a·s² + linear·s + otherLinear·o + constant = 0, where s is the squared letter.
    private static func parabola(squared s: String, other o: String, a: Num, linear: Num, otherLinear: Num, constant: Num,
                                 problem: MathRow) throws -> MathSolution {
        var steps = StepList()
        let p2 = try a.negated.divided(by: otherLinear)
        let p1 = try linear.negated.divided(by: otherLinear)
        let p0 = try constant.negated.divided(by: otherLinear)
        let quadratic = Poly(p0, p1, p2)
        steps.add("Get \(o) on its own", MathExpr.equationRow(.variable(o), quadratic.expression(s)))
        let h = try p1.negated.divided(by: Num.integer(2).times(p2))
        let k = quadratic.value(at: h)
        let scaled = timesSquare(p2, squareOf(s, h))
        let vertexForm: MathExpr = k.isZero ? scaled : (k.isNegative ? .subtract(scaled, .number(k.negated)) : .add(scaled, .number(k)))
        steps.add("Complete the square: the turning point is at \(s) = −b/(2a) = \(h.plainText)", MathExpr.equationRow(.variable(o), vertexForm))
        let point = s == "x" ? "(\(h.plainText), \(k.plainText))" : "(\(k.plainText), \(h.plainText))"
        let opens = s == "x" ? (p2.isNegative ? "down" : "up") : (p2.isNegative ? "left" : "right")
        steps.add("The vertex is \(point). The number in front, \(p2.plainText), is \(p2.isNegative ? "negative" : "positive"), so it opens \(opens)",
                  MathRow.text("Vertex: \(point)"))
        let p = try Num.one.divided(by: Num.integer(4).times(p2))
        let focus = s == "x" ? "(\(h.plainText), \(k.plus(p).plainText))" : "(\(k.plus(p).plainText), \(h.plainText))"
        let answer = "Parabola: vertex \(point), opens \(opens)"
        let notes = [
            "Axis of symmetry: \(s) = \(h.plainText)",
            "Focus: \(focus)",
            "Directrix: \(o) = \(k.minus(p).plainText)",
        ]
        return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(answer), answerText: answer, notes: notes)
    }

    // MARK: Domain and range

    private enum DomainRule {
        case nonzero, nonnegative, positive

        var symbol: String {
            switch self {
            case .nonzero: return "≠"
            case .nonnegative: return "≥"
            case .positive: return ">"
            }
        }
    }

    fileprivate static func domainRangeRequest(_ text: String) throws -> MathSolution? {
        guard let g = groups(#"^(domain|range)(?:\s+and\s+(?:the\s+)?(domain|range))?\s+(?:of|for)\s+(?:the\s+)?(?:function\s+)?(.+)$"#, text),
              !text.contains("{"), !has(#"\(\s*[−-]?\d+(?:\.\d+)?\s*,"#, text) else { return nil }
        var body = g[2]
        var v = "x"
        if let definition = groups(#"^[a-z]\s*\(\s*([a-z])\s*\)\s*=\s*(.+)$"#, body) {
            v = definition[0]
            body = definition[1]
        } else if let definition = groups(#"^y\s*=\s*(.+)$"#, body) {
            body = definition[0]
        }
        guard let e = try? MathParser.parse(prepare(body)), e.variables.count <= 1 else { return nil }
        if let only = e.variables.first { v = only }
        var steps = StepList()
        var answers: [String] = []
        var notes: [String] = []
        if g[0] == "domain" || g[1] == "domain" {
            let found = try domainOf(e, variable: v, steps: &steps)
            answers.append("Domain: " + found.text)
            notes.append("Domain in interval notation: " + found.interval)
        }
        if g[0] == "range" || g[1] == "range" {
            let found: (text: String, interval: String)
            var attempt = steps
            if let withHoles = try rationalRange(e, variable: v, steps: &steps, onlyWithHoles: true) {
                found = withHoles
            } else if let set = try? rangeOf(e, variable: v, steps: &attempt) {
                steps = attempt
                found = valueSetText(set, variable: "y")
            } else if let rational = try rationalRange(e, variable: v, steps: &steps, onlyWithHoles: false) {
                found = rational
            } else {
                _ = try rangeOf(e, variable: v, steps: &steps)
                return nil
            }
            steps.add("So the outputs are", MathRow.text(found.text))
            answers.append("Range: " + found.text)
            notes.append("Range in interval notation: " + found.interval)
        }
        let answer = answers.joined(separator: "; ")
        return MathSolution(problem: e.row, steps: steps.steps, answer: MathRow.text(answer), answerText: answer, notes: notes)
    }

    private static func domainConditions(_ e: MathExpr, variable v: String, into list: inout [(MathExpr, DomainRule, String)]) throws {
        switch e {
        case .fraction(_, let b), .divide(_, let b):
            if b.variables.contains(v) { list.append((b, .nonzero, "The bottom can't be 0")) }
        case .root(let a):
            if a.variables.contains(v) { list.append((a, .nonnegative, "The inside of a square root can't be negative")) }
        case .function(let name, let a):
            if let n = MathExpr.rootIndex(name) {
                if n % 2 == 0, a.variables.contains(v) { list.append((a, .nonnegative, "The inside of an even root can't be negative")) }
            } else if isLog(name) {
                if a.variables.contains(v) { list.append((a, .positive, "A log needs a positive inside")) }
            }
        case .power(let a, let b):
            if b.variables.contains(v) {
                if a.variables.contains(v) { throw CalcError.syntax("That domain is too complicated for me") }
            } else if a.variables.contains(v), let k = (try? evaluate(b))?.rational {
                if k.denominator % 2 == 0 {
                    list.append((a, k.isNegative ? .positive : .nonnegative, "A power with an even number on the bottom is an even root, so its base can't be negative"))
                } else if k.isNegative {
                    list.append((a, .nonzero, "A negative power means dividing, so the base can't be 0"))
                }
            }
        default:
            break
        }
        for child in e.children { try domainConditions(child, variable: v, into: &list) }
    }

    /// The real roots of p with exact labels: 3, −1/2, √2, (1 − √5)/2.
    private static func labeledRoots(_ p: Poly, variable v: String) -> [(value: Double, label: String)] {
        guard p.degree >= 1 else { return [] }
        var ignored = StepList()
        var radicals: [Radical] = []
        let roots = findRoots(p, variable: v, steps: &ignored, radicals: &radicals)
        var result: [(value: Double, label: String)] = []
        for r in radicals {
            result.append((value: r.low, label: radicalText(r, plus: false)))
            result.append((value: r.high, label: radicalText(r, plus: true)))
        }
        for root in roots where !result.contains(where: { abs($0.value - root.double) < 1e-9 * max(1, abs(root.double)) }) {
            result.append((value: root.double, label: root.plainText))
        }
        return result
    }

    private static func radicalText(_ r: Radical, plus: Bool) -> String {
        let inside = MathExpr.root(.number(.integer(r.radicand)))
        let surd: MathExpr = r.coefficient == 1 ? inside : .multiply(.number(.integer(r.coefficient)), inside, implicit: true)
        let top: MathExpr
        if r.whole == 0 {
            top = plus ? surd : .negate(surd)
        } else {
            top = plus ? .add(.number(.integer(r.whole)), surd) : .subtract(.number(.integer(r.whole)), surd)
        }
        let value: MathExpr = r.denominator == 1 ? top : .fraction(top, .number(.integer(r.denominator)))
        return value.row.plainText
    }

    private static func domainOf(_ e: MathExpr, variable v: String, steps: inout StepList) throws -> (text: String, interval: String) {
        var conditions: [(MathExpr, DomainRule, String)] = []
        try domainConditions(e, variable: v, into: &conditions)
        var gaps: [TrigGap] = []
        try trigGaps(e, variable: v, into: &gaps)
        if !gaps.isEmpty {
            conditions.removeAll(where: { isSinOrCos(stripped($0.0)) })
            guard conditions.isEmpty else { throw CalcError.syntax("That domain is too complicated for me") }
            return try trigDomain(gaps, variable: v, steps: &steps)
        }
        var unique: [(MathExpr, DomainRule, String)] = []
        for condition in conditions where !unique.contains(where: { $0.0 == condition.0 && $0.1 == condition.1 }) {
            unique.append(condition)
        }
        guard !unique.isEmpty else {
            steps.add("Nothing can go wrong: no \(v) in a bottom, under an even root or inside a log, so every number works",
                      MathRow.text("All real numbers"))
            return ("All real numbers", "(−∞, ∞)")
        }
        var points: [(value: Double, label: String)] = []
        for (expr, rule, why) in unique {
            steps.add(why, expr.row + MathRow.text(" \(rule.symbol) 0"))
            guard let f = try? polyFraction(expr, variable: v) else { throw CalcError.syntax("That domain is too complicated for me") }
            points += labeledRoots(f.top, variable: v)
            points += labeledRoots(f.bottom, variable: v)
        }
        points.sort { $0.value < $1.value }
        var distinct: [(value: Double, label: String)] = []
        for point in points where !distinct.contains(where: { abs($0.value - point.value) < 1e-9 * max(1, abs(point.value)) }) {
            distinct.append(point)
        }
        func passes(_ t: Double, _ atPoint: Bool) -> Bool {
            for (expr, rule, _) in unique {
                guard let value = try? evaluate(expr, x: .approx(t)) else { return false }
                var d = value.double
                if d.isNaN { return false }
                if atPoint && abs(d) < 1e-9 { d = 0 }
                switch rule {
                case .nonzero: if d == 0 { return false }
                case .nonnegative: if d < 0 { return false }
                case .positive: if d <= 0 { return false }
                }
            }
            return true
        }
        let found = sectionsText(distinct, variable: v, allowed: passes)
        steps.add("Keep the numbers that pass every test", MathRow.text(found.text))
        return found
    }

    /// Joins the sections of the number line that work: x ≥ 3, −3 ≤ x ≤ 3, x ≠ −2 and x ≠ 2, x ≥ −4 and x ≠ 1.
    private static func sectionsText(_ points: [(value: Double, label: String)], variable v: String,
                                     allowed: (Double, Bool) -> Bool) -> (text: String, interval: String) {
        let n = points.count
        var sectionOK: [Bool] = []
        for i in 0...n {
            let test: Double
            if n == 0 {
                test = 0
            } else if i == 0 {
                test = points[0].value - 1
            } else if i == n {
                test = points[n - 1].value + 1
            } else {
                test = (points[i - 1].value + points[i].value) / 2
            }
            sectionOK.append(allowed(test, false))
        }
        let pointOK = points.map { allowed($0.value, true) }
        var texts: [String] = []
        var intervals: [String] = []
        var runStart: (index: Int?, closed: Bool)? = nil
        var holes: [Int] = []
        func closeRun(high: Int?, closed: Bool) {
            guard let start = runStart else { return }
            let lowLabel = start.index.map { points[$0].label }
            let highLabel = high.map { points[$0].label }
            var text: String
            switch (lowLabel, highLabel) {
            case (nil, nil): text = holes.isEmpty ? "All real numbers" : ""
            case (let l?, nil): text = "\(v) \(start.closed ? "≥" : ">") \(l)"
            case (nil, let h?): text = "\(v) \(closed ? "≤" : "<") \(h)"
            case (let l?, let h?): text = "\(l) \(start.closed ? "≤" : "<") \(v) \(closed ? "≤" : "<") \(h)"
            }
            let excluded = holes.map { "\(v) ≠ \(points[$0].label)" }
            texts.append(([text] + excluded).filter { !$0.isEmpty }.joined(separator: " and "))
            var edges: [(String, Bool)] = [(lowLabel ?? "−∞", start.closed && lowLabel != nil)]
            for hole in holes {
                edges.append((points[hole].label, false))
                edges.append((points[hole].label, false))
            }
            edges.append((highLabel ?? "∞", closed && highLabel != nil))
            var pieces: [String] = []
            var index = 0
            while index + 1 < edges.count {
                pieces.append((edges[index].1 ? "[" : "(") + edges[index].0 + ", " + edges[index + 1].0 + (edges[index + 1].1 ? "]" : ")"))
                index += 2
            }
            intervals.append(pieces.joined(separator: " ∪ "))
            runStart = nil
            holes = []
        }
        for i in 0...n {
            if sectionOK[i] {
                if runStart == nil { runStart = (index: i == 0 ? nil : i - 1, closed: i > 0 && pointOK[i - 1]) }
                if i == n {
                    closeRun(high: nil, closed: false)
                } else if sectionOK[i + 1] {
                    if !pointOK[i] { holes.append(i) }
                } else {
                    closeRun(high: i, closed: pointOK[i])
                }
            } else if i < n, pointOK[i], !sectionOK[i + 1] {
                texts.append("\(v) = \(points[i].label)")
                intervals.append("{\(points[i].label)}")
            }
        }
        if texts.isEmpty { return ("No real numbers", "∅") }
        return (texts.joined(separator: " or "), intervals.joined(separator: " ∪ "))
    }

    /// One end of a set of outputs.
    private struct Bound {
        var value: Double
        var label: MathExpr
        var exact: Num?
        var closed: Bool

        static func number(_ n: Num, closed: Bool) -> Bound {
            Bound(value: n.double, label: .number(n), exact: n, closed: closed)
        }
    }

    /// The outputs of a function: from low to high (nil for no end), minus some single values.
    private struct ValueSet {
        var low: Bound?
        var high: Bound?
        var excluded: [Bound] = []
    }

    private static func valueSetText(_ s: ValueSet, variable v: String) -> (text: String, interval: String) {
        func boundText(_ b: Bound) -> String { b.label.row.plainText }
        var text: String
        var interval: String
        switch (s.low, s.high) {
        case (nil, nil):
            text = s.excluded.isEmpty ? "All real numbers" : ""
            interval = "(−∞, ∞)"
        case (let l?, nil):
            text = "\(v) \(l.closed ? "≥" : ">") \(boundText(l))"
            interval = "\(l.closed ? "[" : "(")\(boundText(l)), ∞)"
        case (nil, let h?):
            text = "\(v) \(h.closed ? "≤" : "<") \(boundText(h))"
            interval = "(−∞, \(boundText(h))\(h.closed ? "]" : ")")"
        case (let l?, let h?):
            if abs(l.value - h.value) < 1e-12 {
                text = "\(v) = \(boundText(l))"
                interval = "{\(boundText(l))}"
            } else {
                text = "\(boundText(l)) \(l.closed ? "≤" : "<") \(v) \(h.closed ? "≤" : "<") \(boundText(h))"
                interval = "\(l.closed ? "[" : "(")\(boundText(l)), \(boundText(h))\(h.closed ? "]" : ")")"
            }
        }
        if !s.excluded.isEmpty {
            text = ([text] + s.excluded.map { "\(v) ≠ \(boundText($0))" }).filter { !$0.isEmpty }.joined(separator: " and ")
            if s.low == nil && s.high == nil {
                var pieces: [String] = []
                var previous = "−∞"
                for b in s.excluded.sorted(by: { $0.value < $1.value }) {
                    pieces.append("(\(previous), \(boundText(b)))")
                    previous = boundText(b)
                }
                pieces.append("(\(previous), ∞)")
                interval = pieces.joined(separator: " ∪ ")
            }
        }
        return (text, interval)
    }

    private static func rangeOf(_ e: MathExpr, variable v: String, steps: inout StepList) throws -> ValueSet {
        if e == .variable(v) { return ValueSet(low: nil, high: nil) }
        if let p = try? polynomial(e, variable: v) { return try polynomialRange(p, variable: v, steps: &steps) }
        if let f = try? polyFraction(e, variable: v), f.top.degree <= 1, f.bottom.degree == 1 {
            let a = f.top.coefficient(1)
            let b = f.top.coefficient(0)
            let c = f.bottom.coefficient(1)
            let d = f.bottom.coefficient(0)
            let excluded = try a.divided(by: c)
            let solved = MathExpr.fraction(Poly(b, d.negated).expression("y"), Poly(a.negated, c).expression("y"))
            steps.add("Solve y = \(e.row.plainText) for \(v) to see which outputs can happen", MathExpr.equationRow(.variable(v), solved))
            steps.add("That works for every y except where its bottom is 0", MathRow.text("y ≠ " + excluded.plainText))
            return ValueSet(low: nil, high: nil, excluded: [.number(excluded, closed: false)])
        }
        guard let parts = affineParts(e, variable: v) else { throw CalcError.syntax("Ranges of functions like this aren't supported yet") }
        let core = try coreRange(parts.core, variable: v, steps: &steps)
        if parts.scale.isOne && parts.shift.isZero { return core }
        let moved = shifted(core, scale: parts.scale, shift: parts.shift)
        var how: [String] = []
        if !parts.scale.isOne {
            how.append(parts.scale.integer == -1 ? "change the sign, which flips the order"
                       : "multiply by \(parts.scale.plainText)\(parts.scale.isNegative ? ", which flips the order" : "")")
        }
        if !parts.shift.isZero { how.append(parts.shift.isNegative ? "take away \(parts.shift.negated.plainText)" : "add \(parts.shift.plainText)") }
        steps.add("Then " + how.joined(separator: " and "), MathRow.text(valueSetText(moved, variable: "y").text))
        return moved
    }

    private static func polynomialRange(_ p: Poly, variable v: String, steps: inout StepList) throws -> ValueSet {
        let shown = p.expression(v).row.plainText
        switch p.degree {
        case 0:
            steps.add("It's always \(p.c[0].plainText)", MathRow.text("y = \(p.c[0].plainText)"))
            return ValueSet(low: .number(p.c[0], closed: true), high: .number(p.c[0], closed: true))
        case 1:
            steps.add("\(shown) is a sloping straight line, so it reaches every value", MathRow.text("All real numbers"))
            return ValueSet(low: nil, high: nil)
        case 2:
            let a = p.c[2]
            let h = try p.c[1].negated.divided(by: Num.integer(2).times(a))
            let k = p.value(at: h)
            steps.add("\(shown) is a parabola opening \(a.isNegative ? "down" : "up"), so the vertex is its \(a.isNegative ? "highest" : "lowest") point",
                      MathRow.text("\(v) = −b/(2a) = \(h.plainText)"))
            steps.add("Put \(v) = \(h.plainText) in to get the \(a.isNegative ? "biggest" : "smallest") output", MathRow.text("y = \(k.plainText)"))
            return a.isNegative ? ValueSet(low: nil, high: .number(k, closed: true)) : ValueSet(low: .number(k, closed: true), high: nil)
        default:
            if p.degree % 2 == 1 {
                steps.add("The highest power of \(shown) is odd, so it runs from −∞ to ∞ and reaches every value", MathRow.text("All real numbers"))
                return ValueSet(low: nil, high: nil)
            }
            let critical = realRoots(of: p.derivative)
            let values = critical.map { p.value(at: $0) }
            let up = !p.leading.isNegative
            guard let best = up ? values.min(by: { $0.double < $1.double }) : values.max(by: { $0.double < $1.double }) else {
                throw CalcError.syntax("Ranges of functions like this aren't supported yet")
            }
            steps.add("The highest power is even, so the \(up ? "lowest" : "highest") point is where the slope \(p.derivative.expression(v).row.plainText) is 0",
                      MathRow.text("\(v) = " + critical.map(\.plainText).joined(separator: ", ")))
            steps.add("The \(up ? "smallest" : "biggest") output there is \(best.plainText)", MathRow.text("y = \(best.plainText)"))
            return up ? ValueSet(low: .number(best, closed: true), high: nil) : ValueSet(low: nil, high: .number(best, closed: true))
        }
    }

    /// e = scale × core + shift, with the core the one part that has the letter: 3√(x − 2) + 1 → 3, √(x − 2), 1.
    private static func affineParts(_ e: MathExpr, variable v: String) -> (scale: Num, core: MathExpr, shift: Num)? {
        var shift = Num.zero
        var found: (Num, MathExpr)? = nil
        for (k, term) in additiveTerms(e, sign: .one) {
            if !term.variables.contains(v) {
                guard let value = try? evaluate(term) else { return nil }
                shift = shift.plus(k.times(value))
                continue
            }
            guard found == nil else { return nil }
            found = (k, term)
        }
        guard let pair = found else { return nil }
        var scale = pair.0
        var core = pair.1
        for _ in 0..<8 {
            switch core {
            case .group(let a):
                core = a
            case .negate(let a):
                scale = scale.negated
                core = a
            case .multiply(let a, let b, _):
                if !a.variables.contains(v), let k = try? evaluate(a) {
                    scale = scale.times(k)
                    core = b
                } else if !b.variables.contains(v), let k = try? evaluate(b) {
                    scale = scale.times(k)
                    core = a
                } else {
                    return (scale, core, shift)
                }
            case .fraction(let a, let b), .divide(let a, let b):
                if !b.variables.contains(v), let q = try? evaluate(b), let k = try? scale.divided(by: q) {
                    scale = k
                    core = a
                } else if !a.variables.contains(v), let p = try? evaluate(a) {
                    scale = scale.times(p)
                    return (scale, .power(b, .number(.integer(-1))), shift)
                } else {
                    return (scale, core, shift)
                }
            default:
                return (scale, core, shift)
            }
        }
        return (scale, core, shift)
    }

    private static func insideRange(_ u: MathExpr, variable v: String, steps: inout StepList) throws -> ValueSet {
        if stripped(u) == .variable(v) { return ValueSet(low: nil, high: nil) }
        return try rangeOf(stripped(u), variable: v, steps: &steps)
    }

    private static func coreRange(_ core: MathExpr, variable v: String, steps: inout StepList) throws -> ValueSet {
        let unsupported = CalcError.syntax("Ranges of functions like this aren't supported yet")
        let shown = core.row.plainText
        let result: ValueSet
        let why: String
        switch core {
        case .root(let u):
            result = try rootRange(try insideRange(u, variable: v, steps: &steps), 2)
            why = "A square root is never negative and grows as its inside grows, so \(shown) gives"
        case .function(let name, let u):
            let inner = try insideRange(u, variable: v, steps: &steps)
            if let n = MathExpr.rootIndex(name) {
                if n % 2 == 0 {
                    result = try rootRange(inner, n)
                } else {
                    result = increasing(inner, { rootBound($0, n) }, low: nil, high: nil)
                }
                why = n % 2 == 0 ? "An even root is never negative and grows with its inside, so \(shown) gives" : "An odd root grows with its inside, so \(shown) gives"
            } else if name == "abs" {
                result = absoluteRange(inner)
                why = "|…| is never negative, so \(shown) gives"
            } else if isLog(name) {
                result = try logRange(inner, name)
                why = "A log only takes positive insides and grows with them, so \(shown) gives"
            } else if name == "sin" || name == "cos" {
                guard inner.low == nil || inner.high == nil else { throw unsupported }
                result = ValueSet(low: .number(.integer(-1), closed: true), high: .number(.one, closed: true))
                why = "\(name) goes up and down between −1 and 1, so \(shown) gives"
            } else {
                throw unsupported
            }
        case .power(let base, let exponent):
            if !base.variables.contains(v) && exponent.variables.contains(v) {
                guard let b = try? evaluate(base), b.double > 0, b.double != 1 else { throw unsupported }
                let inner = try insideRange(exponent, variable: v, steps: &steps)
                let f = { (x: Bound) -> Bound in powerBound(base, b, x) }
                let zero = Bound.number(.zero, closed: false)
                result = b.double > 1 ? increasing(inner, f, low: zero, high: nil)
                    : ValueSet(low: inner.high.map(f) ?? zero, high: inner.low.map(f), excluded: [])
                why = "\(base.row.plainText) to any power is positive, so \(shown) gives"
            } else if base.variables.contains(v), !exponent.variables.contains(v), let k = (try? evaluate(exponent))?.integer, k < 0 {
                let inner = try insideRange(base, variable: v, steps: &steps)
                let positive = k == -1 ? inner : wholePowerRange(inner, -k)
                result = try reciprocalRange(positive)
                why = "1 over something is never 0, so \(shown) gives"
            } else {
                throw unsupported
            }
        default:
            throw unsupported
        }
        steps.add(why, MathRow.text(valueSetText(result, variable: "y").text))
        return result
    }

    private static func negatedBound(_ b: Bound) -> Bound {
        if let x = b.exact { return .number(x.negated, closed: b.closed) }
        return Bound(value: -b.value, label: .negate(b.label), exact: nil, closed: b.closed)
    }

    /// An increasing function applied to both ends; an end at infinity goes to the limit given.
    private static func increasing(_ s: ValueSet, _ f: (Bound) -> Bound, low: Bound?, high: Bound?) -> ValueSet {
        ValueSet(low: s.low.map(f) ?? low, high: s.high.map(f) ?? high, excluded: s.excluded.map(f))
    }

    private static func rootBound(_ b: Bound, _ n: Int) -> Bound {
        if n == 2, let q = b.exact?.rational, let root = squareRootExpression(q) {
            if case .number(let k) = root { return .number(k, closed: b.closed) }
            return Bound(value: q.doubleValue.squareRoot(), label: root, exact: nil, closed: b.closed)
        }
        let value = b.value < 0 ? -pow(-b.value, 1 / Double(n)) : pow(b.value, 1 / Double(n))
        let rounded = value.rounded()
        if b.exact != nil, abs(rounded - value) < 1e-9, abs(rounded) < 1e6, pow(abs(rounded), Double(n)) == abs(b.value) {
            return .number(.integer(Int(rounded)), closed: b.closed)
        }
        let label: MathExpr = n == 2 ? .root(b.label) : .function("root_\(n)", groupIfNeeded(b.label))
        return Bound(value: value, label: label, exact: nil, closed: b.closed)
    }

    private static func rootRange(_ inner: ValueSet, _ n: Int) throws -> ValueSet {
        if let h = inner.high, h.value < 0 { throw CalcError.syntax("The inside is never positive, so there are no outputs") }
        var low = inner.low ?? .number(.zero, closed: true)
        if low.value < 0 { low = .number(.zero, closed: true) }
        return ValueSet(low: rootBound(low, n), high: inner.high.map { rootBound($0, n) }, excluded: [])
    }

    private static func absoluteRange(_ inner: ValueSet) -> ValueSet {
        let lowValue = inner.low?.value ?? -Double.infinity
        let highValue = inner.high?.value ?? Double.infinity
        if lowValue <= 0 && highValue >= 0 {
            var top: Bound? = nil
            if let l = inner.low, let h = inner.high { top = abs(l.value) >= abs(h.value) ? negatedBound(l) : h }
            return ValueSet(low: .number(.zero, closed: true), high: top)
        }
        if lowValue > 0 { return ValueSet(low: inner.low, high: inner.high) }
        return ValueSet(low: inner.high.map(negatedBound), high: inner.low.map(negatedBound))
    }

    private static func powerBound(_ baseExpr: MathExpr, _ base: Num, _ x: Bound) -> Bound {
        if x.exact?.isZero == true { return .number(.one, closed: x.closed) }
        if let k = x.exact?.integer, abs(k) <= 30, let value = try? base.raised(to: .integer(k)), value.rational != nil {
            return .number(value, closed: x.closed)
        }
        return Bound(value: pow(base.double, x.value), label: .power(groupIfNeeded(baseExpr), x.label), exact: nil, closed: x.closed)
    }

    private static func logRange(_ inner: ValueSet, _ name: String) throws -> ValueSet {
        if let h = inner.high, h.value <= 0 { throw CalcError.syntax("The inside is never positive, so there are no outputs") }
        let base = logBaseValue(name).double
        func f(_ x: Bound) -> Bound {
            if let n = x.exact, let k = numericLog(name, .number(n)) { return .number(k, closed: x.closed) }
            return Bound(value: log(x.value) / log(base), label: .function(name, x.label), exact: nil, closed: x.closed)
        }
        var low: Bound? = nil
        if let l = inner.low, l.value > 0 { low = f(l) }
        return ValueSet(low: low, high: inner.high.map(f), excluded: [])
    }

    private static func reciprocalBound(_ b: Bound) -> Bound {
        if let x = b.exact, let r = try? Num.one.divided(by: x) { return .number(r, closed: b.closed) }
        return Bound(value: 1 / b.value, label: .fraction(.number(.one), b.label), exact: nil, closed: b.closed)
    }

    private static func reciprocalRange(_ inner: ValueSet) throws -> ValueSet {
        let zero = Bound.number(.zero, closed: false)
        switch (inner.low, inner.high) {
        case (nil, nil):
            return ValueSet(low: nil, high: nil, excluded: [zero])
        case (let l?, nil):
            if l.value > 0 { return ValueSet(low: zero, high: reciprocalBound(l)) }
            if l.value == 0 { return ValueSet(low: zero, high: nil) }
        case (nil, let h?):
            if h.value < 0 { return ValueSet(low: reciprocalBound(h), high: zero) }
            if h.value == 0 { return ValueSet(low: nil, high: zero) }
        case (let l?, let h?):
            if l.value > 0 || h.value < 0 { return ValueSet(low: reciprocalBound(h), high: reciprocalBound(l)) }
        }
        throw CalcError.syntax("Ranges of functions like this aren't supported yet")
    }

    /// The outputs of uⁿ for a whole number n, given the outputs of u.
    private static func wholePowerRange(_ inner: ValueSet, _ n: Int) -> ValueSet {
        func f(_ b: Bound) -> Bound {
            if let x = b.exact, let value = try? x.raised(to: .integer(n)) { return .number(value, closed: b.closed) }
            return Bound(value: pow(b.value, Double(n)), label: .power(groupIfNeeded(b.label), .number(.integer(n))), exact: nil, closed: b.closed)
        }
        if n % 2 == 1 { return increasing(inner, f, low: nil, high: nil) }
        let sizes = absoluteRange(inner)
        return increasing(sizes, f, low: nil, high: nil)
    }

    private static func shifted(_ s: ValueSet, scale: Num, shift: Num) -> ValueSet {
        func moveBound(_ b: Bound) -> Bound {
            if let x = b.exact { return .number(x.times(scale).plus(shift), closed: b.closed) }
            var label = b.label
            if !scale.isOne { label = scale.integer == -1 ? .negate(label) : .multiply(.number(scale), label, implicit: true) }
            if !shift.isZero { label = shift.isNegative ? .subtract(label, .number(shift.negated)) : .add(label, .number(shift)) }
            return Bound(value: b.value * scale.double + shift.double, label: label, exact: nil, closed: b.closed)
        }
        if scale.isNegative {
            return ValueSet(low: s.high.map(moveBound), high: s.low.map(moveBound), excluded: s.excluded.map(moveBound))
        }
        return ValueSet(low: s.low.map(moveBound), high: s.high.map(moveBound), excluded: s.excluded.map(moveBound))
    }

    // MARK: Rank, row reduction, eigenvalues and eigenvectors

    /// A product of two matrices, without steps.
    static func matrixProductValue(_ x: NumMatrix, _ y: NumMatrix) -> NumMatrix {
        var rows: [[Num]] = []
        for i in 0..<x.rowCount {
            var row: [Num] = []
            for j in 0..<y.columnCount {
                var total = Num.zero
                for k in 0..<x.columnCount { total = total.plus(x.rows[i][k].times(y.rows[k][j])) }
                row.append(total)
            }
            rows.append(row)
        }
        return NumMatrix(rows: rows)
    }

    /// Rounding leftovers that should be 0.
    private static func cleaned(_ n: Num) -> Num {
        if case .approx(let d) = n, abs(d) < 1e-10 { return .zero }
        return n
    }

    /// The number in front of a row in a row operation: R2 − 3R1, R3 + (1/2)R1.
    private static func rowMultiple(_ f: Num) -> String {
        let size = f.isNegative ? f.negated : f
        if size.isOne { return "" }
        return size.isExactNonInteger ? "(\(size.plainText))" : size.plainText
    }

    /// Gauss–Jordan: a leading 1 in each pivot column, with zeros above and below it. One step per column when shown.
    private static func reducedRows(_ a: NumMatrix, _ steps: inout StepList, show: Bool) -> (matrix: NumMatrix, pivots: [Int]) {
        var rows = a.rows
        let m = a.rowCount
        let n = a.columnCount
        var pivots: [Int] = []
        var top = 0
        for col in 0..<n {
            guard top < m else { break }
            guard let p = (top..<m).first(where: { !rows[$0][col].isZero }) else { continue }
            var moves: [String] = []
            if p != top {
                rows.swapAt(p, top)
                moves.append("swap R\(top + 1) and R\(p + 1)")
            }
            let pivot = rows[top][col]
            if !pivot.isOne, let k = try? Num.one.divided(by: pivot) {
                rows[top] = rows[top].map { cleaned($0.times(k)) }
                moves.append("R\(top + 1) ÷ " + (pivot.isNegative || pivot.isExactNonInteger ? "(\(pivot.plainText))" : pivot.plainText))
            }
            for r in 0..<m where r != top {
                let f = rows[r][col]
                guard !f.isZero else { continue }
                for k in 0..<n { rows[r][k] = cleaned(rows[r][k].minus(f.times(rows[top][k]))) }
                moves.append("R\(r + 1) \(f.isNegative ? "+" : "−") \(rowMultiple(f))R\(top + 1)")
            }
            pivots.append(col)
            top += 1
            if show && !moves.isEmpty {
                steps.add("Column \(col + 1): " + moves.joined(separator: ", "), MathRow.text(NumMatrix(rows: rows).text))
            }
        }
        return (NumMatrix(rows: rows), pivots)
    }

    private static func rankSteps(_ a: NumMatrix, _ steps: inout StepList) -> Int {
        steps.add("Row reduce. The rank is the number of rows that don't end up all zeros", MathRow.text(a.text))
        let reduced = reducedRows(a, &steps, show: true)
        let rank = reduced.pivots.count
        let zeroRows = a.rowCount - rank
        let explanation = zeroRows == 0 ? "Every row has a leading 1"
            : "\(rank) row\(rank == 1 ? " has" : "s have") a leading 1, and \(zeroRows) \(zeroRows == 1 ? "is" : "are") all zeros"
        steps.add(explanation, MathRow.text("rank = \(rank)"))
        return rank
    }

    private static func rrefSteps(_ a: NumMatrix, _ steps: inout StepList) -> NumMatrix {
        steps.add("Work column by column: make a leading 1, then clear the rest of its column", MathRow.text(a.text))
        let reduced = reducedRows(a, &steps, show: true)
        let columns = reduced.pivots.map { String($0 + 1) }.joined(separator: ", ")
        steps.add("Reduced row echelon form, with leading 1s in column\(reduced.pivots.count == 1 ? "" : "s") \(columns)",
                  MathRow.text(reduced.matrix.text))
        return reduced.matrix
    }

    /// Aᵏ by squaring again and again (A², A⁴, A⁸, …), then multiplying the powers that add up to k.
    private static func matrixPowerBySquaring(_ a: NumMatrix, _ k: Int, _ steps: inout StepList) -> NumMatrix {
        func label(_ p: Int) -> String { "A" + (superscriptText(String(p)) ?? "^\(p)") }
        steps.add("Call the matrix A. Instead of multiplying \(k) times, square again and again", MathRow.text("A = \(a.text)"))
        var squares: [(power: Int, matrix: NumMatrix)] = [(1, a)]
        while let last = squares.last, last.power * 2 <= k {
            let next = matrixProductValue(last.matrix, last.matrix)
            squares.append((last.power * 2, next))
            steps.add("\(label(last.power * 2)) = \(label(last.power)) × \(label(last.power))", MathRow.text(next.text))
        }
        var remaining = k
        var used: [Int] = []
        var result: NumMatrix? = nil
        for entry in squares.reversed() where entry.power <= remaining {
            remaining -= entry.power
            used.append(entry.power)
            result = result.map { matrixProductValue($0, entry.matrix) } ?? entry.matrix
        }
        let answer = result ?? NumMatrix.identity(a.rowCount)
        if used.count > 1 {
            steps.add("\(k) = " + used.map { String($0) }.joined(separator: " + ") + ", so multiply those powers",
                      MathRow.text("\(label(k)) = " + used.map { label($0) }.joined(separator: " × ") + " = " + answer.text))
        }
        return answer
    }

    /// det(λI − A) as a polynomial in λ with leading number 1 (the Faddeev–LeVerrier method).
    private static func characteristicPolynomial(_ a: NumMatrix) throws -> Poly {
        let n = a.rowCount
        var c = [Num](repeating: .zero, count: n + 1)
        c[n] = .one
        var m = NumMatrix(rows: Array(repeating: Array(repeating: Num.zero, count: n), count: n))
        for k in 1...n {
            var next = matrixProductValue(a, m)
            for i in 0..<n { next.rows[i][i] = next.rows[i][i].plus(c[n - k + 1]) }
            m = next
            let am = matrixProductValue(a, m)
            var trace = Num.zero
            for i in 0..<n { trace = trace.plus(am.rows[i][i]) }
            c[n - k] = try trace.negated.divided(by: .integer(k))
        }
        return Poly(coefficients: c)
    }

    private static func diagonalMinusLambda(_ x: Num) -> String {
        x.isZero ? "−λ" : "\(x.plainText) − λ"
    }

    /// [[4 − λ, 1], [2, 3 − λ]]
    private static func minusLambdaText(_ a: NumMatrix) -> String {
        var lines: [String] = []
        for i in 0..<a.rowCount {
            var entries: [String] = []
            for j in 0..<a.columnCount { entries.append(i == j ? diagonalMinusLambda(a.rows[i][j]) : a.rows[i][j].plainText) }
            lines.append("[" + entries.joined(separator: ", ") + "]")
        }
        return "[" + lines.joined(separator: ", ") + "]"
    }

    /// One of (whole ± coefficient·i√radicand)/denominator: 1 + 2i, −i, (1 − i√3)/2.
    private static func complexPairText(whole: Int, coefficient: Int, radicand: Int, denominator: Int, plus: Bool) -> String {
        let imaginary = (coefficient == 1 ? "" : "\(coefficient)") + "i" + (radicand == 1 ? "" : "√\(radicand)")
        let top: String
        if whole == 0 {
            top = (plus ? "" : "−") + imaginary
        } else {
            top = (whole < 0 ? "−\(-whole)" : "\(whole)") + (plus ? " + " : " − ") + imaginary
        }
        if denominator == 1 { return top }
        return whole == 0 ? top + "/\(denominator)" : "(\(top))/\(denominator)"
    }

    /// "eigenvalues of A", "eigenvectors of A", "characteristic polynomial of A".
    private static func eigenSolution(_ a: NumMatrix, mode: String, problem: MathRow) throws -> MathSolution {
        guard a.isSquare else { throw CalcError.syntax("Only square matrices have eigenvalues; this one is \(a.sizeText)") }
        let n = a.rowCount
        guard (2...4).contains(n) else { throw CalcError.syntax("Eigenvalues are worked out for 2 × 2 up to 4 × 4 matrices") }
        guard a.rows.allSatisfy({ row in row.allSatisfy { $0.rational != nil } }) else {
            throw CalcError.syntax("Use whole numbers or fractions in the matrix")
        }
        var steps = StepList()
        let p = try characteristicPolynomial(a)
        let lam = MathExpr.variable("λ")
        let zero = MathExpr.number(.zero)
        var trace = Num.zero
        for i in 0..<n { trace = trace.plus(a.rows[i][i]) }
        let determinant = matrixDeterminantValue(a)
        steps.add("Eigenvalues λ make det(A − λI) = 0. Take λ away from each number on the diagonal",
                  MathRow.text("A − λI = " + minusLambdaText(a)))
        switch n {
        case 2:
            let r = a.rows
            steps.add("For a 2 × 2 matrix the determinant is ad − bc",
                      MathRow.text("(\(diagonalMinusLambda(r[0][0])))(\(diagonalMinusLambda(r[1][1]))) − \(factorText(r[0][1])) × \(factorText(r[1][0])) = 0"))
            steps.add("Multiply out. It's λ² − (trace)λ + det, with trace = \(trace.plainText) and det = \(determinant.plainText)",
                      MathExpr.equationRow(p.expression("λ"), zero))
        case 3:
            var minors = Num.zero
            var shown: [String] = []
            for i in 0..<3 {
                let m = det2(a.minor(i, i))
                minors = minors.plus(m)
                shown.append(factorText(m))
            }
            steps.add("For a 3 × 3 matrix it's λ³ − (trace)λ² + (sum of the 2 × 2 diagonal minors)λ − det",
                      MathRow.text("trace = \(trace.plainText), minors: \(shown.joined(separator: " + ")) = \(minors.plainText), det = \(determinant.plainText)"))
            steps.add("So the eigenvalues solve", MathExpr.equationRow(p.expression("λ"), zero))
        default:
            steps.add("Expand det(λI − A) to get the equation for the eigenvalues", MathExpr.equationRow(p.expression("λ"), zero))
        }
        if mode == "charpoly" {
            let text = MathExpr.equationRow(p.expression("λ"), zero).plainText
            return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(text), answerText: text,
                                notes: ["Characteristic polynomial: " + p.expression("λ").row.plainText])
        }

        // Solve it: λ = 0 and fraction roots first, then the quadratic formula (complex when b² − 4ac < 0).
        var rest = p
        var found: [Num] = []
        var radicals: [Radical] = []
        var complexTexts: [String] = []
        var decimals: [Double] = []
        var zeros = 0
        while rest.degree > 0 && rest.c[0].isZero {
            rest = Poly(coefficients: Array(rest.c.dropFirst()))
            zeros += 1
        }
        if zeros > 0 {
            found += Array(repeating: Num.zero, count: zeros)
            let factor: MathExpr = zeros == 1 ? lam : .power(lam, .number(.integer(zeros)))
            let shown: MathExpr = rest.degree == 0 ? factor : .multiply(factor, .group(rest.expression("λ")), implicit: true)
            steps.add("Take out \(factor.row.plainText), so λ = 0 is an eigenvalue", MathExpr.equationRow(shown, zero))
        }
        while rest.degree >= 2 {
            if rest.degree == 2, let f = factorization(of: rest), f.splitsIntoBrackets, f.linear.count == 2 {
                found += f.linear.compactMap { try? $0.c[0].negated.divided(by: $0.c[1]) }
                steps.add("Factor", MathExpr.equationRow(factoredExpression(f, variable: "λ"), zero))
                rest = Poly(rest.leading)
                break
            }
            guard rest.degree >= 3, let root = rationalRoot(of: rest) else { break }
            rest = dividedByRoot(rest, root)
            found.append(root)
            let bracket = Poly(root.negated, .one).expression("λ")
            steps.add("Try λ = \(root.plainText): it gives 0, so (\(bracket.row.plainText)) is a factor",
                      MathExpr.equationRow(.multiply(.group(bracket), .group(rest.expression("λ")), implicit: true), zero))
        }
        switch rest.degree {
        case 0:
            break
        case 1:
            let root = try rest.c[0].negated.divided(by: rest.c[1])
            found.append(root)
            steps.add("Solve the last part", MathExpr.equationRow(lam, .number(root)))
        case 2:
            let qa = rest.c[2]
            let qb = rest.c[1]
            let qc = rest.c[0]
            let d = qb.times(qb).minus(Num.integer(4).times(qa).times(qc))
            if !d.isNegative {
                if let radical = integerRadical(rest) {
                    radicals.append(radical)
                    steps.add("Use the quadratic formula on \(rest.expression("λ").row.plainText) = 0", MathRow.text("λ = ") + radicalRow(radical))
                } else {
                    let s = d.double.squareRoot()
                    let pair = [(-qb.double - s) / (2 * qa.double), (-qb.double + s) / (2 * qa.double)]
                    decimals += pair
                    steps.add("Use the quadratic formula", MathRow.text("λ ≈ " + pair.map { NumberFormat.approximate($0) }.joined(separator: " or λ ≈ ")))
                }
            } else if var w = wholeNumbers([qc, qb, qa]) {
                if w[2] < 0 { w = w.map { -$0 } }
                let wa = w[2]
                let wb = w[1]
                let wc = w[0]
                if let bb = Rational.checkedMultiply(wb, wb), let ac = Rational.checkedMultiply(wa, wc),
                   let fourAC = Rational.checkedMultiply(4, ac), let size = Rational.checkedAdd(fourAC, -bb), size > 0,
                   let root = simplifiedRoot(size) {
                    let g = Rational.gcd(Rational.gcd(abs(wb), root.outside), 2 * wa)
                    let texts = [false, true].map {
                        complexPairText(whole: -wb / g, coefficient: root.outside / g, radicand: root.inside, denominator: 2 * wa / g, plus: $0)
                    }
                    complexTexts += texts
                    let rootText = (root.outside == 1 ? "" : "\(root.outside)") + "i" + (root.inside == 1 ? "" : "√\(root.inside)")
                    steps.add("Use the quadratic formula on \(rest.expression("λ").row.plainText) = 0. b² − 4ac = −\(size) is negative, and √(−\(size)) = \(rootText), so these eigenvalues are complex",
                              MathRow.text("λ = " + texts.joined(separator: " or λ = ")))
                }
            }
        default:
            let numeric = numericRoots(rest)
            decimals += numeric
            steps.add("No more whole-number or fraction roots, so narrow in on the rest numerically",
                      MathRow.text(numeric.isEmpty ? "No more real roots" : "λ ≈ " + numeric.map { NumberFormat.approximate($0) }.joined(separator: " or λ ≈ ")))
        }

        var counts: [Num: Int] = [:]
        for root in found { counts[root, default: 0] += 1 }
        let exact = counts.keys.sorted { $0.double < $1.double }
        var answers = exact.map { "λ = \($0.plainText)" }
        for r in radicals { answers += ["λ = " + radicalText(r, plus: false), "λ = " + radicalText(r, plus: true)] }
        answers += complexTexts.map { "λ = " + $0 }
        answers += decimals.map { "λ ≈ " + NumberFormat.approximate($0) }
        guard !answers.isEmpty else { throw CalcError.syntax("I couldn't solve for the eigenvalues") }
        var notes: [String] = []
        for root in exact {
            let count = counts[root] ?? 1
            if count > 1 { notes.append("λ = \(root.plainText) is a \(count == 2 ? "double" : "repeated") root, so it counts \(count == 2 ? "twice" : "\(count) times")") }
        }
        for r in radicals { notes.append("λ ≈ \(NumberFormat.approximate(r.low)) or λ ≈ \(NumberFormat.approximate(r.high))") }
        notes.append("Check: the eigenvalues add up to the trace, \(trace.plainText), and multiply to the determinant, \(determinant.plainText)")

        if mode != "eigenvectors" {
            let text = answers.joined(separator: " or ")
            return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(text), answerText: text, notes: notes)
        }

        let names = ["x", "y", "z", "w"]
        var pieces: [String] = []
        for value in exact {
            var shifted = a
            for i in 0..<n { shifted.rows[i][i] = shifted.rows[i][i].minus(value) }
            var quiet = StepList()
            let reduced = reducedRows(shifted, &quiet, show: false)
            let free = (0..<n).filter { !reduced.pivots.contains($0) }
            guard !free.isEmpty else { continue }
            var equations: [String] = []
            for (row, column) in reduced.pivots.enumerated() {
                var terms: [(Bool, MathExpr)] = [(false, .variable(names[column]))]
                for j in free where !reduced.matrix.rows[row][j].isZero {
                    let k = reduced.matrix.rows[row][j]
                    terms.append((k.isNegative, Poly.term(k.isNegative ? k.negated : k, power: 1, variable: names[j])))
                }
                equations.append(joinedTerms(terms).row.plainText + " = 0")
            }
            var vectors: [String] = []
            var scaled = false
            for f in free {
                var v = [Num](repeating: .zero, count: n)
                v[f] = .one
                for (row, column) in reduced.pivots.enumerated() { v[column] = reduced.matrix.rows[row][f].negated }
                let whole = wholeNumbers(v).map { $0.map { Num.integer($0) } } ?? v
                if whole != v { scaled = true }
                vectors.append("[" + whole.map(\.plainText).joined(separator: ", ") + "]")
            }
            let freeNames = free.map { names[$0] }.joined(separator: " and ")
            steps.add("For λ = \(value.plainText), row reduce A − λI to solve (A − λI)v = 0", MathRow.text(reduced.matrix.text))
            let lead = equations.isEmpty ? "" : equations.joined(separator: ", ") + ". "
            steps.add(lead + "\(freeNames) can be anything: set \(free.count == 1 ? "it" : "each in turn") to 1"
                      + (scaled ? ", then scale to whole numbers" : ""),
                      MathRow.text("v = " + vectors.joined(separator: ", ")))
            pieces.append("λ = \(value.plainText): " + vectors.joined(separator: ", "))
        }
        if n == 2, let a00 = a.rows[0][0].integer, let a01 = a.rows[0][1].integer,
           let a10 = a.rows[1][0].integer, let a11 = a.rows[1][1].integer {
            for radical in radicals {
                for plus in [false, true] {
                    let label = radicalText(radical, plus: plus)
                    let den = radical.denominator
                    let vector: String
                    let why: String
                    if a01 != 0 {
                        let shifted = Radical(whole: radical.whole - a00 * den, coefficient: radical.coefficient, radicand: radical.radicand,
                                              denominator: 1, discriminant: 0, outside: 0, divisor: 1)
                        vector = "[\(Num.integer(a01 * den).plainText), \(radicalText(shifted, plus: plus))]"
                        why = "The first row of (A − λI)v = 0 is (a − λ)x + by = 0, so v = [b, λ − a] works"
                    } else {
                        let shifted = Radical(whole: radical.whole - a11 * den, coefficient: radical.coefficient, radicand: radical.radicand,
                                              denominator: 1, discriminant: 0, outside: 0, divisor: 1)
                        vector = "[\(radicalText(shifted, plus: plus)), \(Num.integer(a10 * den).plainText)]"
                        why = "The second row of (A − λI)v = 0 is cx + (d − λ)y = 0, so v = [λ − d, c] works"
                    }
                    steps.add("For λ = \(label): " + why + (den == 1 ? "" : " (times \(den) to clear the fraction)"), MathRow.text("v = " + vector))
                    pieces.append("λ = \(label): " + vector)
                }
            }
        }
        if !complexTexts.isEmpty { notes.append("Complex eigenvalues have complex eigenvectors, which aren't worked out here") }
        guard !pieces.isEmpty else { throw CalcError.syntax("I couldn't find the eigenvectors exactly") }
        notes.insert("Eigenvalues: " + answers.joined(separator: " or "), at: 0)
        let text = pieces.joined(separator: "; ")
        return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(text), answerText: text, notes: notes)
    }

    // MARK: Polar form, argument and roots of complex numbers

    /// "polar form of 1 + i", "argument of −1 + i", "cube roots of 8i", "solve z³ = 8i".
    fileprivate static func complexTopicRequest(_ text: String) throws -> MathSolution? {
        let polar = #"(?:polar|trigonometric|trig|modulus[\s-]+argument|mod[\s-]+arg)"#
        if let g = groups(#"^(?:write\s+|convert\s+|express\s+|put\s+)?(.+?)\s+(?:in|to|into|as)\s+(?:the\s+)?"# + polar + #"(?:\s+form)?$"#, text)
            ?? groups(#"^(?:the\s+)?"# + polar + #"\s+form\s+(?:of\s+)?(.+)$"#, text) {
            return try polarSolution(g[0], argumentOnly: false)
        }
        if let g = groups(#"^(?:the\s+)?(?:argument|arg)\s*(?:of\s+)?(.+)$"#, text) {
            return try polarSolution(g[0], argumentOnly: true)
        }
        if let g = groups(#"^(?:all\s+)?(?:the\s+)?(square|cube|fourth|fifth|sixth|\d+(?:st|nd|rd|th))\s+roots\s+of\s+(.+)$"#, text) {
            let words = ["square": 2, "cube": 3, "fourth": 4, "fifth": 5, "sixth": 6]
            let n = words[g[0]] ?? Int(g[0].filter(\.isNumber)) ?? 0
            return try complexRootsSolution(n, g[1])
        }
        if let g = groups(#"^(?:solve\s+)?z\s*(?:\^\s*\(?(\d+)\)?|([²³⁴⁵⁶]))\s*=\s*(.+)$"#, text), g[2].contains("i") {
            let small: [String: Int] = ["²": 2, "³": 3, "⁴": 4, "⁵": 5, "⁶": 6]
            let n = Int(g[0]) ?? small[g[1]] ?? 0
            return try complexRootsSolution(n, g[2])
        }
        return nil
    }

    /// A complex number typed as text, allowing surds like 2i√3. Nil when it isn't one.
    private static func complexValue(_ text: String) -> (re: Num, im: Num, shown: MathRow)? {
        var s = text.trimmingCharacters(in: .whitespaces)
        if s == "unity" { s = "1" }
        guard let e = try? MathParser.parse(prepare(s)), e.variables.isSubset(of: ["i"]) else { return nil }
        var quiet = StepList()
        guard let z = try? gaussian(e, &quiet) else { return nil }
        return (z.re, z.im, e.row)
    }

    /// p/q close to d with q up to 1000, or nil.
    private static func snappedRational(_ d: Double) -> Rational? {
        guard d.isFinite, abs(d) < 1e7 else { return nil }
        for q in 1...1000 {
            let scaled = d * Double(q)
            let p = scaled.rounded()
            if abs(scaled - p) < 1e-9 * Double(q) * max(1, abs(d)) { return Rational(Int(p), q) }
        }
        return nil
    }

    /// A real number that may be a surd: 3, −1/2, 2√3, −√2/2; otherwise a decimal.
    private static func surdText(_ n: Num) -> String {
        if n.rational != nil { return n.plainText }
        if let exact = snappedRational(n.double) { return Num.exact(exact).plainText }
        guard let square = snappedRational(n.double * n.double), let root = squareRootExpression(square) else {
            return NumberFormat.approximate(n.double)
        }
        return (n.isNegative ? "−" : "") + root.row.plainText
    }

    private static func numberText(_ n: Num) -> String {
        n.rational != nil ? n.plainText : surdText(n)
    }

    private static func bracketedPart(_ t: String) -> String {
        t.hasPrefix("−") || t.contains("/") || t.contains("√") ? "(\(t))" : t
    }

    /// 45°, −90°, or 53.13° when it isn't a whole number of degrees.
    private static func angleText(_ degrees: Double) -> String {
        let r = degrees.rounded()
        if abs(degrees - r) < 1e-7 { return Num.integer(Int(r)).plainText + "°" }
        return String(format: "%.2f", degrees).replacingOccurrences(of: "-", with: "−") + "°"
    }

    /// 45 → π/4, −90 → −π/2.
    private static func radianText(_ degrees: Int) -> String {
        guard degrees != 0, let r = Rational(degrees, 180) else { return "0" }
        let top = abs(r.numerator) == 1 ? "π" : "\(abs(r.numerator))π"
        return (r.numerator < 0 ? "−" : "") + top + (r.denominator == 1 ? "" : "/\(r.denominator)")
    }

    /// r(cos θ + i sin θ), with brackets around a negative angle.
    private static func polarText(_ front: String, _ degrees: Double) -> String {
        let angle = angleText(degrees)
        let inside = angle.hasPrefix("−") ? "cos(\(angle)) + i sin(\(angle))" : "cos \(angle) + i sin \(angle)"
        return front.isEmpty ? inside : "\(front)(\(inside))"
    }

    private static func polarSolution(_ text: String, argumentOnly: Bool) throws -> MathSolution? {
        guard let z = complexValue(text) else { return nil }
        let re = z.re.double
        let im = z.im.double
        guard re != 0 || im != 0 else { throw CalcError.syntax("0 has no angle, so it has no polar form") }
        var steps = StepList()
        let reText = surdText(z.re)
        let imText = surdText(z.im)
        let sizeSquared = re * re + im * im
        let rText: String
        if let q = snappedRational(sizeSquared), let root = squareRootExpression(q) {
            rText = root.row.plainText
            let qText = Num.exact(q).plainText
            let inside = qText.contains("/") ? "(\(qText))" : qText
            var working = "r = √(\(bracketedPart(reText))² + \(bracketedPart(imText))²) = √\(inside)"
            if rText != "√\(inside)" { working += " = \(rText)" }
            if !argumentOnly { steps.add("The size: r = |z| = √(a² + b²), with a = \(reText) and b = \(imText)", MathRow.text(working)) }
        } else {
            rText = NumberFormat.approximate(sizeSquared.squareRoot())
            if !argumentOnly { steps.add("The size: r = |z| = √(a² + b²)", MathRow.text("r ≈ \(rText)")) }
        }
        let theta = atan2(im, re) * 180 / .pi
        let angle = angleText(theta)
        let nice = abs(theta - theta.rounded()) < 1e-7
        if im == 0 {
            steps.add("z is on the real axis, \(re > 0 ? "right" : "left") of 0", MathRow.text("θ = \(angle)"))
        } else if re == 0 {
            steps.add("z is on the imaginary axis, \(im > 0 ? "above" : "below") 0", MathRow.text("θ = \(angle)"))
        } else {
            let ratio = abs(im / re)
            let alpha = atan(ratio) * 180 / .pi
            let quadrant: String
            let rule: String
            switch (re > 0, im > 0) {
            case (true, true):
                quadrant = "first"
                rule = "θ = α"
            case (false, true):
                quadrant = "second"
                rule = "θ = 180° − α"
            case (false, false):
                quadrant = "third"
                rule = "θ = −(180° − α)"
            case (true, false):
                quadrant = "fourth"
                rule = "θ = −α"
            }
            steps.add("The angle: tan α = |b/a| = \(surdText(.approx(ratio))), so α = \(angleText(alpha)). z is in the \(quadrant) quadrant, so \(rule)",
                      MathRow.text("θ = \(angle)"))
        }
        var notes: [String] = []
        let front = rText == "1" ? "" : (rText.contains("/") || rText.contains(" ") ? "(\(rText))" : rText)
        if nice {
            let radians = radianText(Int(theta.rounded()))
            notes.append("In radians: θ = \(radians)")
            if !argumentOnly {
                let power = radians.hasPrefix("−") ? "−i·" + radians.dropFirst() : "i·" + radians
                notes.append("Exponential form: \(front)e^(\(power))")
            }
        } else {
            notes.append("θ isn't a whole number of degrees, so it's rounded to 2 decimal places")
        }
        let answer: String
        let problem: MathRow
        if argumentOnly {
            answer = (nice ? "θ = " : "θ ≈ ") + angle
            problem = MathRow.text("arg(") + z.shown + MathRow.text(")")
        } else {
            answer = polarText(front, theta)
            problem = MathRow.text("Polar form of ") + z.shown
            notes.insert("r = \(rText), θ = \(angle)", at: 0)
            steps.add("Put them into r(cos θ + i sin θ)", MathRow.text(answer))
        }
        return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(answer), answerText: answer, notes: notes)
    }

    /// The exact kth root of a fraction, when there is one: (8/27)^(1/3) = 2/3.
    private static func exactRoot(_ q: Rational, _ k: Int) -> Rational? {
        guard q.numerator >= 0, k >= 1 else { return nil }
        func whole(_ n: Int) -> Int? {
            let guess = Int(pow(Double(n), 1 / Double(k)).rounded())
            for c in max(0, guess - 1)...(guess + 1) {
                var p = 1
                var fits = true
                for _ in 0..<k {
                    guard let next = Rational.checkedMultiply(p, c) else {
                        fits = false
                        break
                    }
                    p = next
                }
                if fits && p == n { return c }
            }
            return nil
        }
        guard let top = whole(q.numerator), let bottom = whole(q.denominator) else { return nil }
        return Rational(top, bottom)
    }

    /// √(a + bi) = p + qi with p ≥ 0, when p and q are fractions.
    private static func exactComplexRoot(_ x: Gaussian, _ steps: inout StepList) -> Gaussian? {
        guard x.re.rational != nil, x.im.rational != nil, let m = x.normSquared.rational?.squareRoot else { return nil }
        let size = Num.exact(m)
        guard let pSquared = try? size.plus(x.re).divided(by: .integer(2)),
              let qSquared = try? size.minus(x.re).divided(by: .integer(2)),
              let p = pSquared.rational?.squareRoot, var q = qSquared.rational?.squareRoot else { return nil }
        if x.im.isNegative { q = q.negated }
        let result = Gaussian(re: .exact(p), im: .exact(q))
        steps.add("Look for p + qi with (p + qi)² = \(x.expression.row.plainText). Multiplying out gives two equations",
                  MathRow.text("p² − q² = \(x.re.plainText) and 2pq = \(x.im.plainText)"))
        steps.add("The sizes match too: p² + q² = |z| = √(\(factorText(x.re))² + \(factorText(x.im))²)", MathRow.text("p² + q² = \(size.plainText)"))
        steps.add("Add and subtract the equations, then halve", MathRow.text("p² = \(pSquared.plainText), q² = \(qSquared.plainText)"))
        let sign = x.im.isZero ? "Take the root with p ≥ 0"
            : "2pq = \(x.im.plainText) is \(x.im.isNegative ? "negative, so p and q have opposite signs" : "positive, so p and q have the same sign")"
        steps.add(sign, result.expression.row)
        return result
    }

    /// cos and sin of a multiple of 30° or 45°, each as (fraction, surd) meaning fraction × √surd.
    private static func exactCosSin(_ degrees: Int) -> (cos: (Rational, Int), sin: (Rational, Int))? {
        let d = ((degrees % 360) + 360) % 360
        guard d % 30 == 0 || d % 45 == 0, let half = Rational(1, 2) else { return nil }
        let table: [Int: ((Rational, Int), (Rational, Int))] = [
            0: ((Rational(1), 1), (Rational(0), 1)),
            30: ((half, 3), (half, 1)),
            45: ((half, 2), (half, 2)),
            60: ((half, 1), (half, 3)),
            90: ((Rational(0), 1), (Rational(1), 1)),
        ]
        let reference: Int
        var cosSign = 1
        var sinSign = 1
        switch d {
        case 0...90:
            reference = d
        case 91...180:
            reference = 180 - d
            cosSign = -1
        case 181...270:
            reference = d - 180
            cosSign = -1
            sinSign = -1
        default:
            reference = 360 - d
            sinSign = -1
        }
        guard let entry = table[reference] else { return nil }
        let c = cosSign < 0 ? entry.0.0.negated : entry.0.0
        let s = sinSign < 0 ? entry.1.0.negated : entry.1.0
        return ((c, entry.0.1), (s, entry.1.1))
    }

    /// k√s written out: 2, −1/2, √3, −√3/2, 3√2/2; with i: 2i, −i, i/2, i√3, −i√3/2.
    private static func surdTermText(_ k: Rational, _ s: Int, imaginary: Bool) -> String {
        let sign = k.isNegative ? "−" : ""
        let top = abs(k.numerator)
        let unit = (imaginary ? "i" : "") + (s == 1 ? "" : "√\(s)")
        let front = top == 1 && !unit.isEmpty ? "" : "\(top)"
        return sign + front + unit + (k.denominator == 1 ? "" : "/\(k.denominator)")
    }

    private static func complexText(re: (Rational, Int), im: (Rational, Int)) -> String {
        if im.0.numerator == 0 { return surdTermText(re.0, re.1, imaginary: false) }
        if re.0.numerator == 0 { return surdTermText(im.0, im.1, imaginary: true) }
        let imaginary = surdTermText(im.0.isNegative ? im.0.negated : im.0, im.1, imaginary: true)
        return surdTermText(re.0, re.1, imaginary: false) + (im.0.isNegative ? " − " : " + ") + imaginary
    }

    private static func decimalComplexText(_ x: Double, _ y: Double) -> String {
        let re: Num = abs(x) < 1e-12 ? .zero : .approx(x)
        let im: Num = abs(y) < 1e-12 ? .zero : .approx(y)
        return Gaussian(re: re, im: im).expression.row.plainText
    }

    private static func complexRootsSolution(_ n: Int, _ text: String) throws -> MathSolution? {
        guard let z = complexValue(text) else { return nil }
        guard (2...12).contains(n) else { throw CalcError.syntax("Roots from square up to 12th are supported") }
        let names = [2: "Square", 3: "Cube", 4: "Fourth", 5: "Fifth", 6: "Sixth"]
        let problem = MathRow.text("\(names[n] ?? "\(n)th") roots of ") + z.shown
        var steps = StepList()
        let re = z.re.double
        let im = z.im.double
        if re == 0 && im == 0 {
            steps.add("Every root of 0 is 0", MathRow.text("z = 0"))
            return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text("z = 0"), answerText: "z = 0")
        }
        if n == 2, let root = exactComplexRoot(Gaussian(re: z.re, im: z.im), &steps) {
            let answer = "z = \(root.expression.row.plainText) or z = \(root.negated.expression.row.plainText)"
            steps.add("The other square root is the negative of this one", MathRow.text(answer))
            return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(answer), answerText: answer)
        }
        let sizeSquared = re * re + im * im
        let theta = atan2(im, re) * 180 / .pi
        var rText = NumberFormat.approximate(sizeSquared.squareRoot())
        var rootSize: Rational? = nil
        if let q = snappedRational(sizeSquared) {
            if let exact = squareRootExpression(q) { rText = exact.row.plainText }
            rootSize = exactRoot(q, 2 * n)
        }
        let size = pow(sizeSquared, 1 / Double(2 * n))
        let sizeText = rootSize.map { Num.exact($0).plainText } ?? NumberFormat.approximate(size)
        steps.add("Write it in polar form: r = \(rText), θ = \(angleText(theta))",
                  MathRow.text(z.shown.plainText + " = " + polarText(rText == "1" ? "" : rText, theta)))
        var angles: [Double] = []
        for k in 0..<n { angles.append((theta + 360 * Double(k)) / Double(n)) }
        steps.add("De Moivre: the \(n) roots all have size r^(1/\(n)) = \(sizeText), with angles (θ + 360°k)/\(n) for k = 0 to \(n - 1)",
                  MathRow.text("Angles: " + angles.map { angleText($0) }.joined(separator: ", ")))
        var values: [String] = []
        for (k, phi) in angles.enumerated() {
            let rounded = phi.rounded()
            var value: String? = nil
            if let s = rootSize, abs(phi - rounded) < 1e-7, let trig = exactCosSin(Int(rounded)),
               let reCoefficient = s.multiplied(by: trig.cos.0), let imCoefficient = s.multiplied(by: trig.sin.0) {
                value = complexText(re: (reCoefficient, trig.cos.1), im: (imCoefficient, trig.sin.1))
            }
            let shown = value ?? decimalComplexText(size * cos(phi * .pi / 180), size * sin(phi * .pi / 180))
            values.append(shown)
            steps.add("k = \(k)", MathRow.text("z = " + polarText(sizeText == "1" ? "" : sizeText, phi) + " = " + shown))
        }
        let answer = values.map { "z = " + $0 }.joined(separator: " or ")
        let notes = ["The \(n) roots are evenly spaced, \(angleText(360 / Double(n))) apart, on a circle of radius \(sizeText)"]
        return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(answer), answerText: answer, notes: notes)
    }

    // MARK: Harder sequences

    /// Every match of a pattern, each as its capture groups.
    private static func allGroups(_ pattern: String, _ text: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        return regex.matches(in: text, options: [], range: NSRange(text.startIndex..., in: text)).map { match in
            (1..<match.numberOfRanges).map { index in Range(match.range(at: index), in: text).map { String(text[$0]) } ?? "" }
        }
    }

    /// A polynomial in n through a₁, a₂, … from forward differences: aₙ = Σ Δᵏa₁ · C(n − 1, k).
    private static func newtonPolynomial(_ values: [Num], degree: Int) throws -> Poly {
        var table: [[Num]] = [values]
        for _ in 0..<degree {
            guard let last = table.last, last.count >= 2 else { break }
            var next: [Num] = []
            for i in 1..<last.count { next.append(last[i].minus(last[i - 1])) }
            table.append(next)
        }
        var result = Poly()
        var binomial = Poly(.one)
        for k in 0...degree {
            if k > 0 {
                binomial = try binomial.times(Poly(Num.integer(-k), .one)).scaled(by: try Num.one.divided(by: .integer(k)))
            }
            guard k < table.count, let first = table[k].first else { break }
            result = result.plus(binomial.scaled(by: first))
        }
        return result
    }

    /// 1, 8, 27, 64, 125: differences of differences settle at some level, so the rule is a polynomial.
    private static func polynomialRule(_ values: [Num], _ steps: inout StepList) throws -> SequenceRule? {
        var rows: [[Num]] = [values]
        var level = 0
        while let last = rows.last, last.count >= 3 {
            var next: [Num] = []
            for i in 1..<last.count { next.append(last[i].minus(last[i - 1])) }
            rows.append(next)
            level += 1
            if level >= 3, next.allSatisfy({ $0 == next[0] }), !next[0].isZero { break }
        }
        guard level >= 3, let constant = rows.last, constant.count >= 2,
              constant.allSatisfy({ $0 == constant[0] }), !constant[0].isZero else { return nil }
        let formula = try newtonPolynomial(values, degree: level)
        for (index, value) in values.enumerated() where formula.value(at: .integer(index + 1)) != value { return nil }
        let ordinals = [3: "third", 4: "fourth", 5: "fifth", 6: "sixth", 7: "seventh", 8: "eighth"]
        let listed = rows.dropFirst().enumerated().map { entry in
            "Δ" + (superscriptText(String(entry.offset + 1)) ?? "") + ": " + entry.element.map(\.plainText).joined(separator: ", ")
        }
        steps.add("The differences keep changing, so take differences of the differences until they settle", MathRow.text(listed.joined(separator: "; ")))
        steps.add("The \(ordinals[level] ?? "level \(level)") differences are all \(constant[0].plainText), so aₙ is a degree-\(level) polynomial in n. Fit it to the terms",
                  MathRow.text("aₙ = " + formula.expression("n").row.plainText))
        return .polynomial(formula)
    }

    /// aₙ = aₙ₋₁ + aₙ₋₂, aₙ = 2aₙ₋₁ − aₙ₋₂, …
    private static func recurrenceText(_ p: Num, _ q: Num) -> String {
        var terms: [(Bool, MathExpr)] = []
        for (k, name) in [(p, "aₙ₋₁"), (q, "aₙ₋₂")] where !k.isZero {
            terms.append((k.isNegative, Poly.term(k.isNegative ? k.negated : k, power: 1, variable: name)))
        }
        return "aₙ = " + joinedTerms(terms).row.plainText
    }

    /// 5 + 3, or 2 × 5 + (−1) × 3.
    private static func recurrenceWorking(_ p: Num, _ q: Num, _ previous: Num, _ before: Num) -> String {
        func part(_ k: Num, _ value: Num) -> String { k.isOne ? factorText(value) : "\(factorText(k)) × \(factorText(value))" }
        return part(p, previous) + " + " + part(q, before)
    }

    /// 1, 1, 2, 3, 5, 8: each term from the two before, aₙ = p·aₙ₋₁ + q·aₙ₋₂.
    private static func recurrenceRule(_ values: [Num], _ steps: inout StepList) -> SequenceRule? {
        guard values.count >= 5 else { return nil }
        let det = values[1].times(values[1]).minus(values[0].times(values[2]))
        guard !det.isZero,
              let p = try? values[2].times(values[1]).minus(values[0].times(values[3])).divided(by: det),
              let q = try? values[1].times(values[3]).minus(values[2].times(values[2])).divided(by: det),
              !q.isZero else { return nil }
        for i in 2..<values.count where p.times(values[i - 1]).plus(q.times(values[i - 2])) != values[i] { return nil }
        let shown = (2..<min(values.count, 5)).map { i in recurrenceWorking(p, q, values[i - 1], values[i - 2]) + " = " + values[i].plainText }
        steps.add("The differences and ratios keep changing, but each term comes from the two before it: \(recurrenceText(p, q))",
                  MathRow.text(shown.joined(separator: ", ")))
        return .recurrence(p: p, q: q, start: [values[0], values[1]])
    }

    /// Sₙ as a formula in n.
    private static func sumFormulaSolution(_ rule: SequenceRule, problem: MathRow, steps: StepList) throws -> MathSolution {
        var steps = steps
        let label = subscriptLabel("S", "n")
        let equals = MathRow.text(" = ")
        let n = MathExpr.variable("n")
        let formula: MathExpr
        switch rule {
        case .arithmetic(let first, let d):
            let half = try d.divided(by: .integer(2))
            formula = Poly(.zero, first.minus(half), half).expression("n")
            steps.add("Use Sₙ = n/2 × (2a₁ + (n − 1)d) with a₁ = \(first.plainText) and d = \(d.plainText)",
                      label.row + MathRow.text(" = n/2 × (\(Num.integer(2).times(first).plainText) + (n − 1) × \(factorText(d)))"))
            steps.add("Multiply out and simplify", label.row + equals + formula.row)
        case .geometric(let first, let r):
            if r.isOne {
                formula = Poly(.zero, first).expression("n")
                steps.add("Every term is \(first.plainText), so Sₙ = n × a₁", label.row + equals + formula.row)
            } else {
                let k = try first.divided(by: r.minus(.one))
                let base: MathExpr = r.isNegative || r.isExactNonInteger ? .group(.number(r)) : .number(r)
                let power = MathExpr.power(base, n)
                let one = MathExpr.number(.one)
                if k.isOne {
                    formula = .subtract(power, one)
                } else if k.integer == -1 {
                    formula = .subtract(one, power)
                } else if k.isNegative {
                    formula = .multiply(.number(k.negated), .group(.subtract(one, power)), implicit: true)
                } else {
                    formula = .multiply(.number(k), .group(.subtract(power, one)), implicit: true)
                }
                steps.add("Use Sₙ = a₁(rⁿ − 1)/(r − 1) with a₁ = \(first.plainText) and r = \(r.plainText)",
                          label.row + MathRow.text(" = \(factorText(first))(\(factorText(r))ⁿ − 1)/(\(factorText(r)) − 1)"))
                steps.add("Simplify: \(first.plainText)/(\(factorText(r)) − 1) = \(k.plainText)", label.row + equals + formula.row)
            }
        case .quadratic, .polynomial:
            var degree = 2
            if case .polynomial(let p) = rule { degree = p.degree }
            var sums: [Num] = []
            var total = Num.zero
            for m in 1...(degree + 2) {
                total = total.plus(try termValue(rule, m))
                sums.append(total)
            }
            let fitted = try newtonPolynomial(sums, degree: degree + 1)
            formula = fitted.expression("n")
            let shown = sums.enumerated().map { "S" + (subscriptText(String($0.offset + 1)) ?? "") + " = " + $0.element.plainText }
            steps.add("Adding up a degree-\(degree) rule gives a degree-\(degree + 1) formula. Work out the first \(degree + 2) sums",
                      MathRow.text(shown.joined(separator: ", ")))
            steps.add("Fit a degree-\(degree + 1) polynomial through them", label.row + equals + formula.row)
        case .recurrence:
            throw CalcError.syntax("This sequence has no simple formula for the sum of n terms")
        }
        return MathSolution(problem: problem, steps: steps.steps, answer: label.row + equals + formula.row,
                            answerText: label.text + " = " + formula.row.plainText, notes: [ruleNote(rule)])
    }

    /// "is 99 a term of 3, 7, 11, 15, …"
    private static func memberSolution(_ x: Num, _ values: [Num], text: String) throws -> MathSolution {
        var steps = StepList()
        let rule = try sequenceRule(values, &steps)
        let problem = MathRow.text("Is \(x.plainText) a term of \(text)?")
        var answer: String
        if case .arithmetic(let first, let d) = rule, !d.isZero {
            let n = try x.minus(first).divided(by: d).plus(.one)
            if let k = n.integer, k >= 1 {
                answer = "Yes, \(subscriptLabel("a", String(k)).text) = \(x.plainText)"
            } else {
                answer = n.integer == nil ? "No: n = \(n.plainText) isn't a whole number" : "No: it would come before the first term"
            }
            steps.add("Solve a₁ + (n − 1)d = \(x.plainText) for n",
                      MathRow.text("\(first.plainText) + (n − 1) × \(factorText(d)) = \(x.plainText), so n = \(n.plainText)"))
        } else {
            answer = "No: \(x.plainText) isn't in the first 10,000 terms"
            var previous: Num? = nil
            for k in 1...10_000 {
                let t = try termValue(rule, k)
                if t == x {
                    answer = "Yes, \(subscriptLabel("a", String(k)).text) = \(x.plainText)"
                    break
                }
                if let before = previous,
                   (before.double < x.double && x.double < t.double) || (before.double > x.double && x.double > t.double) {
                    answer = "No: it falls between \(subscriptLabel("a", String(k - 1)).text) = \(before.plainText) and \(subscriptLabel("a", String(k)).text) = \(t.plainText)"
                    break
                }
                if abs(t.double) > 1e12 { break }
                previous = t
            }
            steps.add("Work out terms until one is \(x.plainText) or they go past it", MathRow.text(answer))
        }
        return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(answer), answerText: answer, notes: [ruleNote(rule)])
    }

    /// The question part of a given arithmetic or geometric sequence: a kth term, a sum, or the nth term.
    private static func givenSequenceAnswer(_ rule: SequenceRule, _ s: String, steps: StepList) throws -> MathSolution {
        let problem = MathRow.text(s)
        if let g = groups(#"\bsum\s+of\s+(?:the\s+)?first\s+(\d+)\s+terms\b"#, s), let k = Int(g[0]) {
            return try partialSumSolution(rule, k, problem: problem, steps: steps)
        }
        if has(#"\b(?:sum\s+to\s+infinity|infinite\s+(?:sum|series)|sum\s+of\s+(?:all\s+)?(?:the\s+)?(?:infinite|terms))\b"#, s) {
            return try infiniteSumSolution(rule, problem: problem, steps: steps)
        }
        if let g = groups(#"\b(\d+)(?:st|nd|rd|th)\s+term\b"#, s), let k = Int(g[0]) {
            return try kthTermSolution(rule, k, problem: problem, steps: steps)
        }
        if let g = groups(#"\bfind\s+(?:the\s+)?[au]_?(\d+)\b"#, s), let k = Int(g[0]) {
            return try kthTermSolution(rule, k, problem: problem, steps: steps)
        }
        return nthTermSolution(rule, problem: problem, steps: steps)
    }

    /// "arithmetic sequence with a₃ = 7 and a₁₀ = 28": d (or r) from two terms, then a₁.
    private static func twoGivenTerms(_ kind: String, _ s: String, _ number: String) throws -> (rule: SequenceRule, steps: StepList)? {
        if kind == "arithmetic" && has(#"\bd\s*=|\bcommon\s+difference\b"#, s) { return nil }
        if kind == "geometric" && has(#"\br\s*=|\bratio\b"#, s) { return nil }
        var given: [(index: Int, value: Num)] = []
        for g in allGroups(#"(?<![a-z])[au]_?\(?(\d+)\)?\s*=\s*"# + number, s) {
            guard let i = Int(g[0]), i >= 1, let v = plainNumber(g[1].replacingOccurrences(of: " ", with: "")),
                  !given.contains(where: { $0.index == i }) else { continue }
            given.append((index: i, value: v))
        }
        guard given.count >= 2 else { return nil }
        given.sort { $0.index < $1.index }
        let i = given[0].index
        let u = given[0].value
        let j = given[1].index
        let w = given[1].value
        let gap = j - i
        let ai = subscriptLabel("a", String(i)).text
        let aj = subscriptLabel("a", String(j)).text
        let steps = gap == 1 ? "step" : "steps"
        var list = StepList()
        if kind == "arithmetic" {
            let d = try w.minus(u).divided(by: .integer(gap))
            let first = u.minus(Num.integer(i - 1).times(d))
            list.add("\(aj) is \(gap) \(steps) after \(ai), so \(aj) − \(ai) = \(gap)d",
                     MathRow.text("\(w.plainText) − \(factorText(u)) = \(gap)d, so d = \(d.plainText)"))
            if i != 1 {
                let back = i == 2 ? "d" : "\(i - 1)d"
                let working = i == 2 ? factorText(d) : "\(i - 1) × \(factorText(d))"
                list.add("Go back to the first term: a₁ = \(ai) − \(back)",
                         MathRow.text("a₁ = \(u.plainText) − \(working) = \(first.plainText)"))
            }
            return (.arithmetic(first: first, difference: d), list)
        }
        guard !u.isZero, let ratio = (try? w.divided(by: u))?.rational else { return nil }
        var root: Rational? = nil
        if ratio.isNegative {
            if gap % 2 == 1, let size = exactRoot(ratio.negated, gap) { root = size.negated }
        } else {
            root = exactRoot(ratio, gap)
        }
        guard let base = root else { throw CalcError.syntax("The common ratio doesn't come out exactly") }
        let r = Num.exact(base)
        let first = try u.divided(by: try r.raised(to: .integer(i - 1)))
        let power = superscriptText(String(gap)) ?? "^\(gap)"
        let other = gap % 2 == 0 && !r.isZero ? " (r = \(r.negated.plainText) works too)" : ""
        list.add("\(aj) is \(gap) \(steps) after \(ai), so \(aj) ÷ \(ai) = r\(power)",
                 MathRow.text("r\(power) = \(w.plainText) ÷ \(factorText(u)) = \(Num.exact(ratio).plainText), so r = \(r.plainText)\(other)"))
        if i != 1 {
            let back = i == 2 ? "" : (superscriptText(String(i - 1)) ?? "^\(i - 1)")
            list.add("Go back to the first term: a₁ = \(ai) ÷ r\(back)",
                     MathRow.text("a₁ = \(u.plainText) ÷ \(factorText(r))\(back) = \(first.plainText)"))
        }
        return (.geometric(first: first, ratio: r), list)
    }

    /// "a₁ = 2, aₙ = 3aₙ₋₁ + 1, find a₅"; also with a₂ and aₙ₋₂.
    private static func recursiveSequence(_ s: String) throws -> MathSolution? {
        guard let ruleText = groups(#"(?<![a-z])a_?\(?n\)?\s*=\s*(.+?)\s*(?:,|;|\band\b|\bfind\b|\bwhat\b|$)"#, s)?.first,
              has(#"(?<![a-z])a_?\(?n\s*[−-]\s*1\)?"#, ruleText) else { return nil }
        var body = replacingMatches(of: #"(?<![a-z])a_?\(?n\s*[−-]\s*2\)?"#, in: ruleText, with: " w ")
        body = replacingMatches(of: #"(?<![a-z])a_?\(?n\s*[−-]\s*1\)?"#, in: body, with: " u ")
        guard let e = try? MathParser.parse(prepare(body)), e.variables.isSubset(of: ["u", "w", "n"]) else { return nil }
        let number = #"([−-]?\s*\d+(?:\.\d+)?(?:\s*/\s*\d+)?)"#
        var known: [Int: Num] = [:]
        for g in allGroups(#"(?<![a-z])a_?\(?(\d+)\)?\s*=\s*"# + number, s) {
            if let i = Int(g[0]), let v = plainNumber(g[1].replacingOccurrences(of: " ", with: "")) { known[i] = v }
        }
        let needsTwo = e.variables.contains("w")
        guard let first = known[1] else { throw CalcError.syntax("Give the first term, like a₁ = 2") }
        if needsTwo && known[2] == nil { throw CalcError.syntax("This rule needs a₁ and a₂") }
        var target = 5
        var listing = true
        if let g = groups(#"\bfind\s+(?:the\s+)?a_?\(?(\d+)\)?"#, s) ?? groups(#"\b(\d+)(?:st|nd|rd|th)\s+term\b"#, s), let k = Int(g[0]) {
            target = k
            listing = false
        } else if let g = groups(#"\bfirst\s+(\d+)\s+terms\b"#, s), let k = Int(g[0]) {
            target = k
        }
        guard target >= 1, target <= 1000 else { throw CalcError.syntax("Pick a term from 1 to 1,000") }
        var terms: [Num] = [first]
        if let second = known[2] { terms.append(second) }
        let ruleShown = "aₙ = " + e.row.plainText.replacingOccurrences(of: "u", with: "aₙ₋₁").replacingOccurrences(of: "w", with: "aₙ₋₂")
        var steps = StepList()
        steps.add("Start from the given term\(terms.count > 1 ? "s" : "") and use the rule again and again", MathRow.text(ruleShown))
        while terms.count < target {
            let index = terms.count + 1
            var filled = substitute(e, variable: "u", with: terms[terms.count - 1])
            if needsTwo { filled = substitute(filled, variable: "w", with: terms[terms.count - 2]) }
            filled = substitute(filled, variable: "n", with: .integer(index))
            let value = try evaluate(filled)
            terms.append(value)
            if index <= 10 || index == target {
                steps.add("n = \(index)", MathRow.text("\(subscriptLabel("a", String(index)).text) = \(filled.row.plainText) = \(value.plainText)"))
            } else if index == 11 {
                steps.add("Keep going the same way up to n = \(target)", MathRow.text("…"))
            }
        }
        let problem = MathRow.text(s)
        if listing {
            let text = terms.prefix(target).map(\.plainText).joined(separator: ", ")
            return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(text), answerText: text)
        }
        let value = terms[target - 1]
        let answer = subscriptLabel("a", String(target)).text + " = " + value.plainText
        return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(answer), answerText: answer,
                            notes: notes(for: value), value: value.double, number: value)
    }

    /// "sum of (1/3)^k for k = 1 to infinity": geometric terms only.
    private static func infiniteSigma(_ s: String) throws -> MathSolution? {
        let endless = #"(?:infinity|∞|inf)"#
        var parts: [String]? = nil
        if let g = groups(#"^(?:the\s+)?(?:sum|summation|σ|∑)\s*(?:of\s+)?(.+?)\s*,?\s+(?:for|from|where|with)\s+([a-z])\s*=\s*([−-]?\d+)\s*(?:to|through|until|up\s+to)\s*"# + endless + #"\s*$"#, s) {
            parts = g
        } else if let g = groups(#"^(?:the\s+)?(?:sum|summation|σ|∑)\s*(?:from\s+)?([a-z])\s*=\s*([−-]?\d+)\s*(?:to|through)\s*"# + endless + #"\s*(?:of\s+)?(.+)$"#, s) {
            parts = [g[2], g[0], g[1]]
        }
        guard let p = parts, let low = Int(p[2].replacingOccurrences(of: "−", with: "-")),
              let e = try? MathParser.parse(prepare(p[0])), e.variables.isSubset(of: [p[1]]) else { return nil }
        var terms: [Num] = []
        for k in low..<(low + 4) { terms.append(try evaluate(e, x: .integer(k))) }
        let problem = MathRow.text("Sum of ") + e.row + MathRow.text(" for \(p[1]) = \(low) to ∞")
        var steps = StepList()
        steps.add("Write out the first few terms", MathRow.text(terms.map(\.plainText).joined(separator: " + ") + " + …"))
        guard !terms[0].isZero, let r = try? terms[1].divided(by: terms[0]),
              (1..<3).allSatisfy({ i in (try? terms[i + 1].divided(by: terms[i])) == r }) else {
            throw CalcError.syntax("Only geometric sums (each term a fixed multiple of the one before) can go on forever here")
        }
        steps.add("Each term is \(r.plainText) times the one before: a geometric series with a = \(terms[0].plainText) and r = \(r.plainText)",
                  MathRow.text("r = \(r.plainText)"))
        if abs(r.double) < 1 {
            let total = try terms[0].divided(by: Num.one.minus(r))
            steps.add("|r| < 1, so the sum settles: S = a/(1 − r)",
                      MathRow.text("S = ") + MathExpr.fraction(.number(terms[0]), .subtract(.number(.one), .number(r))).row
                        + MathRow.text(" = ") + MathExpr.number(total).row)
            let answer = MathRow.text("S = ") + MathExpr.number(total).row
            return MathSolution(problem: problem, steps: steps.steps, answer: answer, answerText: answer.plainText,
                                notes: notes(for: total), value: total.double, number: total)
        }
        let text = "No sum: the series diverges"
        steps.add("|r| ≥ 1, so the terms don't shrink to 0 and the sum never settles", MathRow.text(text))
        return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(text), answerText: text)
    }

    // MARK: Conics with an xy term

    /// 2x + 4y − 24
    private static func linearXY(_ px: Num, _ py: Num, _ k: Num) -> String {
        var terms: [(Bool, MathExpr)] = []
        for (value, name) in [(px, "x"), (py, "y")] where !value.isZero {
            terms.append((value.isNegative, Poly.term(value.isNegative ? value.negated : value, power: 1, variable: name)))
        }
        if !k.isZero { terms.append((k.isNegative, .number(k.isNegative ? k.negated : k))) }
        return joinedTerms(terms).row.plainText
    }

    private static func exactOrDecimalRoot(_ n: Num) -> Num {
        if let r = n.rational?.squareRoot { return .exact(r) }
        return .approx(n.double.squareRoot())
    }

    /// A line through (h, k) with the slope given: y = 2x, y = 1 − (x − 2), y = 3.
    private static func slopeLine(_ slope: String, _ h: Num, _ k: Num) -> String {
        if slope == "0" { return "y = \(k.plainText)" }
        let negative = slope.hasPrefix("−")
        let size = negative ? String(slope.dropFirst()) : slope
        let shown = size == "1" ? "" : (size.contains(" ") || size.contains("/") ? "(\(size))" : size)
        let across = h.isZero ? "x" : "(" + Poly(h.negated, .one).expression("x").row.plainText + ")"
        if k.isZero { return "y = \(negative ? "−" : "")\(shown)\(across)" }
        return "y = \(k.plainText) \(negative ? "−" : "+") \(shown)\(across)"
    }

    private static func decimalOrExact(_ v: Double) -> String {
        if abs(v) < 1e-12 { return "0" }
        if let q = snappedRational(v) { return Num.exact(q).plainText }
        return NumberFormat.approximate(v)
    }

    /// Ax² + Bxy + Cy² + Dx + Ey + F = 0 with B ≠ 0: turn the axes to remove the xy term.
    private static func rotatedConic(a: Num, b: Num, c: Num, d: Num, e: Num, f: Num, problem: MathRow, named: Bool) throws -> MathSolution? {
        guard [a, b, c, d, e, f].allSatisfy({ $0.rational != nil }) else { return nil }
        var steps = StepList()
        let disc = b.times(b).minus(Num.integer(4).times(a).times(c))
        let kind = disc.isZero ? "a parabola" : (disc.isNegative ? "an ellipse" : "a hyperbola")
        steps.add("There's an xy term, so the axes are turned. B² − 4AC tells the type: \(disc.isZero ? "0" : (disc.isNegative ? "negative" : "positive")) means \(kind)",
                  MathRow.text("B² − 4AC = \(factorText(b))² − 4 × \(factorText(a)) × \(factorText(c)) = \(disc.plainText)"))
        let thetaDegrees = atan2(b.double, a.minus(c).double) / 2 * 180 / .pi
        let angle = angleText(thetaDegrees)
        let turn: String
        if a == c {
            turn = "A = C, so 2θ = " + (b.isNegative ? "−90°" : "90°")
        } else {
            let ratio = try b.divided(by: a.minus(c))
            turn = "tan 2θ = B/(A − C) = " + ratio.plainText
        }
        if disc.isZero {
            return try rotatedParabola(a: a, b: b, c: c, d: d, e: e, f: f, angle: angle, turn: turn, problem: problem, steps: steps)
        }
        let spread = exactOrDecimalRoot(a.minus(c).times(a.minus(c)).plus(b.times(b)))
        let big = try a.plus(c).plus(spread).divided(by: .integer(2))
        let small = try a.plus(c).minus(spread).divided(by: .integer(2))
        let det = disc.negated
        let h = try b.times(e).minus(Num.integer(2).times(c).times(d)).divided(by: det)
        let k = try b.times(d).minus(Num.integer(2).times(a).times(e)).divided(by: det)
        let moved = f.plus(try d.times(h).plus(e.times(k)).divided(by: .integer(2)))
        let point = "(\(h.plainText), \(k.plainText))"
        steps.add("The center is where both slopes are 0: 2Ax + By + D = 0 and Bx + 2Cy + E = 0",
                  MathRow.text(linearXY(Num.integer(2).times(a), b, d) + " = 0 and " + linearXY(b, Num.integer(2).times(c), e) + " = 0, so the center is " + point))
        steps.add("Turn the axes by θ, where \(turn)", MathRow.text("θ = \(angle)"))
        let rightSide = moved.negated
        func coefficient(_ n: Num) -> String {
            if n.isOne { return "" }
            let t = numberText(n)
            return t.contains("/") || t.contains("√") || t.contains(".") ? "(\(t))" : t
        }
        let smallSize = small.isNegative ? small.negated : small
        steps.add("Move the center to (0, 0): the number becomes F + (Dh + Ek)/2 = \(numberText(moved)). Turning makes the x′² and y′² numbers ((A + C) ± √((A − C)² + B²))/2",
                  MathRow.text("\(coefficient(big))x′² \(small.isNegative ? "−" : "+") \(coefficient(smallSize))y′² = \(numberText(rightSide))"))
        let alongX = try rightSide.divided(by: big)
        let alongY = try rightSide.divided(by: small)
        if disc.isNegative {
            guard alongX.double > 0 && alongY.double > 0 else {
                let text = rightSide.isZero ? "A single point: \(point)" : "No points: this ellipse equation has no real solutions"
                steps.add("The two sides can't be equal for any real point except as shown", MathRow.text(text))
                return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(text), answerText: text)
            }
            let standard = "x′²/\(numberText(alongX)) + y′²/\(numberText(alongY)) = 1"
            steps.add("Divide both sides by \(numberText(rightSide))", MathRow.text(standard))
            let wideX = alongX.double >= alongY.double
            let major = rootForm(wideX ? alongX : alongY)
            let minor = rootForm(wideX ? alongY : alongX)
            let answer = "Ellipse (axes turned \(angle)): center \(point), a = \(major.row.plainText), b = \(minor.row.plainText)"
            let notes = ["Standard form in the turned axes: " + standard,
                         "The long axis is at \(angleText(wideX ? thetaDegrees : thetaDegrees + 90)) to the x-axis"]
            return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(answer), answerText: answer, notes: notes)
        }
        guard !rightSide.isZero else {
            let text = "Two crossing lines through \(point)"
            steps.add("The right side is 0", MathRow.text(text))
            return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(text), answerText: text)
        }
        let positiveX = alongX.double > 0
        let a2 = positiveX ? alongX : alongY
        let b2 = (positiveX ? alongY : alongX).negated
        let standard = positiveX ? "x′²/\(numberText(a2)) − y′²/\(numberText(b2)) = 1" : "y′²/\(numberText(a2)) − x′²/\(numberText(b2)) = 1"
        steps.add("Divide both sides by \(numberText(rightSide))", MathRow.text(standard))
        let semiA = rootForm(a2)
        let semiB = rootForm(b2)
        var lines: [String] = []
        if c.isZero {
            lines.append("x = \(h.plainText)")
            var slope = Num.zero
            if !a.isZero { slope = try a.negated.divided(by: b) }
            lines.append(slopeLine(slope.plainText, h, k))
        } else {
            for root in labeledRoots(Poly(a, b, c), variable: "m") { lines.append(slopeLine(root.label, h, k)) }
        }
        let answer = "Hyperbola (axes turned \(angle)): center \(point), a = \(semiA.row.plainText), b = \(semiB.row.plainText)"
        var notes = ["Standard form in the turned axes: " + standard,
                     "It opens along the line at \(angleText(positiveX ? thetaDegrees : thetaDegrees + 90)) to the x-axis"]
        if !lines.isEmpty { notes.append("Asymptotes: " + lines.joined(separator: " and ")) }
        return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(answer), answerText: answer, notes: notes)
    }

    private static func rotatedParabola(a: Num, b: Num, c: Num, d: Num, e: Num, f: Num, angle: String, turn: String,
                                        problem: MathRow, steps: StepList) throws -> MathSolution {
        var steps = steps
        let flip = a.isNegative || c.isNegative
        let (pa, pb, pc, pd, pe, pf) = flip ? (a.negated, b.negated, c.negated, d.negated, e.negated, f.negated) : (a, b, c, d, e, f)
        let total = pa.plus(pc)
        let theta = atan2(pb.double, pa.minus(pc).double) / 2
        let cosT = cos(theta)
        let sinT = sin(theta)
        let dTurned = pd.double * cosT + pe.double * sinT
        let eTurned = -pd.double * sinT + pe.double * cosT
        let lambda = total.double
        steps.add("The x², xy and y² terms make a perfect square. Turn the axes by θ, where \(turn)", MathRow.text("θ = \(angle)"))
        guard abs(eTurned) > 1e-12 else {
            let inside = dTurned * dTurned - 4 * lambda * pf.double
            let text = inside > 1e-12 ? "Two parallel lines" : (abs(inside) <= 1e-12 ? "One line (counted twice)" : "No points")
            steps.add("After turning there's no y′ term left, so it isn't a true parabola", MathRow.text(text))
            return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(text), answerText: text)
        }
        let xv = -dTurned / (2 * lambda)
        let yv = -(lambda * xv * xv + dTurned * xv + pf.double) / eTurned
        let vertex = "(\(decimalOrExact(xv * cosT - yv * sinT)), \(decimalOrExact(xv * sinT + yv * cosT)))"
        steps.add("In the turned axes it's \(numberText(total))x′² + D′x′ + E′y′ + F = 0. Complete the square in x′, then turn the vertex back",
                  MathRow.text("Vertex: \(vertex)"))
        let answer = "Parabola (axes turned \(angle)): vertex \(vertex)"
        var notes: [String] = []
        if let p = pa.rational?.squareRoot, let qSize = pc.rational?.squareRoot {
            let q = pb.isNegative ? qSize.negated : qSize
            let px = Num.exact(p)
            let qy = Num.exact(q)
            if let right = try? pd.times(px).plus(pe.times(qy)).negated.divided(by: Num.integer(2).times(total)),
               let w = wholeNumbers([right, px, qy]) {
                notes.append("Axis of symmetry: " + linearXY(.integer(w[1]), .integer(w[2]), .integer(-w[0])) + " = 0")
            }
        }
        notes.append("It opens toward the \(eTurned < 0 ? "+" : "−")y′ direction, at \(angleText(theta * 180 / .pi + (eTurned < 0 ? 90 : -90))) to the x-axis")
        return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(answer), answerText: answer, notes: notes)
    }

    // MARK: Domains with tan, and ranges of rational functions

    /// One gap in a domain with tan, 1/sin or 1/cos: scale·x + shift can't be base + 180°k.
    private struct TrigGap {
        var scale: Num
        var shift: Num
        var base: Int
        var why: String
    }

    private static func isSinOrCos(_ e: MathExpr) -> Bool {
        if case .function(let name, _) = e { return name == "sin" || name == "cos" }
        return false
    }

    private static func trigGaps(_ e: MathExpr, variable v: String, into list: inout [TrigGap]) throws {
        switch e {
        case .function(let name, let u) where name == "tan" && u.variables.contains(v):
            list.append(try trigGap(u, base: 90, variable: v, why: "tan = sin/cos isn't defined where cos is 0, at 90° + 180°k"))
        case .fraction(_, let bottom), .divide(_, let bottom):
            if case .function(let name, let u) = stripped(bottom), name == "sin" || name == "cos", u.variables.contains(v) {
                list.append(try trigGap(u, base: name == "sin" ? 0 : 90, variable: v,
                                        why: "The bottom can't be 0, and \(name) is 0 at \(name == "sin" ? "180°k" : "90° + 180°k")"))
            }
        default:
            break
        }
        for child in e.children { try trigGaps(child, variable: v, into: &list) }
    }

    private static func trigGap(_ u: MathExpr, base: Int, variable v: String, why: String) throws -> TrigGap {
        guard let p = try? polynomial(u, variable: v), p.degree == 1 else { throw CalcError.syntax("That domain is too complicated for me") }
        return TrigGap(scale: p.c[1], shift: p.c[0], base: base, why: why)
    }

    private static func trigDomain(_ gaps: [TrigGap], variable v: String, steps: inout StepList) throws -> (text: String, interval: String) {
        var unique: [TrigGap] = []
        for gap in gaps where !unique.contains(where: { $0.scale == gap.scale && $0.shift == gap.shift && $0.base == gap.base }) {
            unique.append(gap)
        }
        var texts: [String] = []
        for gap in unique {
            let inside = Poly(gap.shift, gap.scale).expression(v).row.plainText
            let period = try Num.integer(180).divided(by: gap.scale.isNegative ? gap.scale.negated : gap.scale)
            var start = try Num.integer(gap.base).minus(gap.shift).divided(by: gap.scale)
            let turns = Int((start.double / period.double).rounded(.down))
            start = start.minus(period.times(.integer(turns)))
            let text = start.isZero ? "\(v) ≠ \(period.plainText)°k" : "\(v) ≠ \(start.plainText)° + \(period.plainText)°k"
            steps.add(gap.why, MathRow.text("\(inside) ≠ \(gap.base == 90 ? "90° + 180°k" : "180°k")"))
            if !(gap.scale.isOne && gap.shift.isZero) { steps.add("Solve for \(v) (k is any whole number)", MathRow.text(text)) }
            texts.append(text)
        }
        let except = texts.map { $0.replacingOccurrences(of: "\(v) ≠ ", with: "") }.joined(separator: " and ")
        return (texts.joined(separator: " and ") + ", for any whole number k", "all real numbers except " + except)
    }

    /// (A)x² + (B)x + (C), where A, B and C are polynomials in y.
    private static func quadraticInText(_ partA: Poly, _ partB: Poly, _ partC: Poly, variable v: String) -> String {
        var pieces: [String] = []
        for (part, power) in [(partA, 2), (partB, 1), (partC, 0)] where !part.isZero {
            if part.degree == 0 {
                let k = part.c[0]
                let body = Poly.term(k.isNegative ? k.negated : k, power: power, variable: v).row.plainText
                pieces.append((pieces.isEmpty ? (k.isNegative ? "−" : "") : (k.isNegative ? " − " : " + ")) + body)
            } else if part.c.filter({ !$0.isZero }).count == 1 || power == 0 {
                let unknown = power == 2 ? "\(v)²" : (power == 1 ? v : "")
                let body = part.expression("y").row.plainText + unknown
                let negative = body.hasPrefix("−")
                let size = negative ? String(body.dropFirst()) : body
                pieces.append((pieces.isEmpty ? (negative ? "−" : "") : (negative ? " − " : " + ")) + size)
            } else {
                let unknown = power == 2 ? "\(v)²" : (power == 1 ? v : "")
                pieces.append((pieces.isEmpty ? "" : " + ") + "(" + part.expression("y").row.plainText + ")" + unknown)
            }
        }
        return pieces.isEmpty ? "0" : pieces.joined()
    }

    /// The range of p(x)/q(x) with p and q at most x²: y is an output when y·q(x) − p(x) = 0 has a real x that's allowed.
    private static func rationalRange(_ e: MathExpr, variable v: String, steps: inout StepList, onlyWithHoles: Bool) throws -> (text: String, interval: String)? {
        var top: Poly
        var bottom: Poly
        switch stripped(e) {
        case .fraction(let a, let b), .divide(let a, let b):
            guard let t = try? polynomial(a, variable: v), let u = try? polynomial(b, variable: v) else { return nil }
            top = t
            bottom = u
        default:
            guard let f = try? polyFraction(e, variable: v) else { return nil }
            top = f.top
            bottom = f.bottom
        }
        guard bottom.degree >= 1, !top.isZero else { return nil }
        let original = MathExpr.fraction(top.expression(v), bottom.expression(v))
        var holes: [Num] = []
        let common = polyGCD(top, bottom)
        if common.degree >= 1 {
            holes = realRoots(of: common)
            top = try polyDivide(top, by: common).quotient
            bottom = try polyDivide(bottom, by: common).quotient
        }
        if onlyWithHoles && holes.isEmpty { return nil }
        guard top.degree <= 2, bottom.degree <= 2 else { return nil }
        var simpler = MathExpr.fraction(top.expression(v), bottom.expression(v))
        if bottom.degree == 0 {
            let scale = try Num.one.divided(by: bottom.c[0])
            simpler = top.scaled(by: scale).expression(v)
        }
        if !holes.isEmpty {
            let excluded = holes.map { "\(v) = \($0.plainText)" }.joined(separator: " and ")
            steps.add("(\(common.expression(v).row.plainText)) cancels, but \(excluded) still isn't allowed", MathExpr.equationRow(original, simpler))
        }
        let p = (0...2).map { top.coefficient($0) }
        let q = (0...2).map { bottom.coefficient($0) }
        let partA = Poly(p[2].negated, q[2])
        let partB = Poly(p[1].negated, q[1])
        let partC = Poly(p[0].negated, q[0])
        let disc = try partB.times(partB).minus(try partA.times(partC).scaled(by: .integer(4)))
        steps.add("Set y = \(simpler.row.plainText)" + (bottom.degree == 0 ? " and rearrange" : " and multiply by the bottom")
                  + ". A number y is an output when this has a real \(v)",
                  MathRow.text(quadraticInText(partA, partB, partC, variable: v) + " = 0"))
        if !partA.isZero {
            steps.add("When the \(v)² part isn't 0, that needs b² − 4ac ≥ 0", MathRow.text(disc.expression("y").row.plainText + " ≥ 0"))
        }
        var points: [(value: Double, label: String)] = labeledRoots(disc, variable: "y")
        for part in [partA, partB] where part.degree == 1 {
            if let r = try? part.c[0].negated.divided(by: part.c[1]) { points.append((value: r.double, label: r.plainText)) }
        }
        for h in holes {
            let below = bottom.value(at: h)
            guard !below.isZero, let y = try? top.value(at: h).divided(by: below) else { continue }
            points.append((value: y.double, label: y.plainText))
        }
        points.sort { $0.value < $1.value }
        var distinct: [(value: Double, label: String)] = []
        for point in points where !distinct.contains(where: { abs($0.value - point.value) < 1e-9 * max(1, abs(point.value)) }) {
            distinct.append(point)
        }
        let holeValues = holes.map(\.double)
        let pd = p.map(\.double)
        let qd = q.map(\.double)
        func reachable(_ y: Double, _ atPoint: Bool) -> Bool {
            let a = qd[2] * y - pd[2]
            let b = qd[1] * y - pd[1]
            let c = qd[0] * y - pd[0]
            let size = max(abs(a), abs(b), abs(c), 1)
            var xs: [Double] = []
            if abs(a) > 1e-12 * size {
                var d = b * b - 4 * a * c
                if atPoint && abs(d) < 1e-9 * max(1, b * b, abs(4 * a * c)) { d = 0 }
                guard d >= 0 else { return false }
                xs = [(-b - d.squareRoot()) / (2 * a), (-b + d.squareRoot()) / (2 * a)]
            } else if abs(b) > 1e-12 * size {
                xs = [-c / b]
            } else {
                return abs(c) <= 1e-12 * size
            }
            return xs.contains { x in !holeValues.contains { abs($0 - x) < 1e-9 * max(1, abs(x)) } }
        }
        let found = sectionsText(distinct, variable: "y", allowed: reachable)
        steps.add("Check the edges and the special values of y", MathRow.text(found.text))
        return found
    }
}

// MARK: - Quiz wording: "the range of this quadratic", smallest root, intercepts as points, rounding

extension MathSolver {

    /// Quiz and worksheet wording made plain:
    /// "Find the vertex of the following quadratic. f(x) = x² − x − 6" → "vertex of f(x) = x² − x − 6",
    /// "What is the maximum height that the ball reaches? f(x) = −16x² + 96x + 5" → "maximum of −16x² + 96x + 5".
    static func quizWording(_ text: String) -> String {
        // "x–intercepts" written with a long dash.
        var s = replacingMatches(of: #"\b([xy])\s*[‐‑–—]\s*(?=intercept)"#, in: text.trimmingCharacters(in: .whitespacesAndNewlines), with: "$1-")
        // "use De Moivre's theorem to find (1 + i)⁸": powers of complex numbers already work that way.
        s = replacingMatches(of: #"^use\s+de\s*moivre['’]?s?\s+(?:theorem|formula)\s+to\s+(?:find|compute|evaluate|calculate|simplify|work\s+out)\s+"#, in: s, with: "")
        if let rewritten = extremeWordProblem(s) { return rewritten }
        let lead = #"^\s*(?:please\s+)?(?:name|state|give|identify|find|determine|write\s+down|what\s+is|what's|whats|what\s+are)\s+(?:the\s+)?"#
        let feature = #"(?:vertex|turning\s+point|axis\s+of\s+symmetry|[xy]\s*-?\s*intercepts?|intercepts|zeros?|zeroes|roots?|solutions?|(?:smallest|largest|greatest|least|biggest|lowest|highest)\s+(?:real\s+)?(?:roots?|zeros?|zeroes|solutions?|x\s*-?\s*intercepts?)|maximum|minimum|max|min|domain|range)\b"#
        // The question after the equation: "y = x² − x − 6, find the x-intercepts" → "x-intercepts of y = x² − x − 6".
        if let g = groups(#"^([^,;=]+=[^,;=]+?)\s*[,;.:]?\s+(?:(?:find|state|give|name|identify|determine|what\s+is|what\s+are)\s+)?(?:the\s+)?("# + feature + #")\s*[.?]?\s*$"#, s) {
            s = g[1] + " of " + g[0]
        }
        guard has(lead + feature, s) || has(#"^\s*(?:the\s+)?"# + feature, s) else { return s }
        let plain = replacingMatches(of: lead, in: s, with: "")
        // "of the following quadratic:", "for this quadratic?", "of a parabola", "of the graph of".
        return replacingMatches(of: #"\s+(?:of|for)\s+(?:this|these|the\s+following|following|the\s+given|the|a|an|each)\s+(?:quadratic|function|parabola|equation|polynomial|graph|curve)s?(?:\s+(?:function|equation))?(?:\s+of)?\s*[:.?]?\s*"#,
                                in: plain, with: " of ")
    }

    /// A word problem with the function last: "… What is the maximum height that the ball reaches? f(x) = −16x² + 96x + 5".
    private static func extremeWordProblem(_ s: String) -> String? {
        guard let g = groups(#"^(.*?)(?:\b[a-z]\s*\(\s*[a-z]\s*\)|\b[hy])\s*=\s*([^=?]+?)\s*[.?]?\s*$"#, s) else { return nil }
        let sentences = g[0].components(separatedBy: CharacterSet(charactersIn: ".?!:"))
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard let question = sentences.last else { return nil }
        let excluded = #"\b(?:roots?|zeros?|zeroes|intercepts?|domain|range|vertex|axis|solutions?|solve|inverse|slope|derivative|integral|average|rate)\b"#
        guard !has(excluded, question) else { return nil }
        let body = g[1].trimmingCharacters(in: .whitespaces)
        // The answer "Maximum value 149 at x = 3" also gives the time, so "when" needs nothing extra.
        if has(#"\b(?:maximum|max|highest|greatest|largest|biggest|peak|tallest|how\s+high)\b"#, question) {
            return "maximum of " + body
        }
        if has(#"\b(?:minimum|min|lowest|least|smallest)\b"#, question) {
            return "minimum of " + body
        }
        return nil
    }

    /// Axis of symmetry from the vertex, smallest or largest root, x-intercepts as points, the y-intercept of a curve.
    fileprivate static func quizRequest(_ text: String) throws -> MathSolution? {
        if let g = groups(#"^(?:the\s+)?axis\s+of\s+symmetry\b.*?\bvertex\b\s*(?:of|at|=)?\s*\(\s*([^(),]+?)\s*,\s*([^(),]+?)\s*\)"#, text),
           let h = plainNumber(g[0]), let k = plainNumber(g[1]) {
            let answer = MathExpr.equationRow(.variable("x"), .number(h))
            var steps = StepList()
            steps.add("The axis of symmetry is the up-and-down line through the vertex, so x is the vertex's x-value", answer)
            return MathSolution(problem: MathRow.text("Axis of symmetry, vertex ") + pointRow(h, k), steps: steps.steps,
                                answer: answer, answerText: answer.plainText, notes: ["Vertex: " + pointRow(h, k).plainText],
                                value: h.double, number: h)
        }
        if let g = groups(#"^(?:the\s+)?(smallest|least|lowest|largest|greatest|biggest|highest)\s+(?:real\s+)?(?:roots?|zeros?|zeroes|solutions?|x\s*-?\s*intercepts?)\s+(?:of\s+)?(.+)$"#, text) {
            return try extremeRoot(g[1], smallest: ["smallest", "least", "lowest"].contains(g[0].lowercased()))
        }
        if let g = groups(#"^(?:the\s+)?x\s*-?\s*intercepts?\s+(?:of\s+)?(.+)$"#, text) {
            return try interceptPoints(g[0])
        }
        if let g = groups(#"^(?:the\s+)?y\s*-?\s*intercept\s+(?:of\s+)?(.+)$"#, text) {
            return try curveYIntercept(g[0])
        }
        return nil
    }

    private struct PolynomialEquation {
        let left: MathExpr
        let right: MathExpr
        let p: Poly
        let v: String
    }

    /// "f(x) = (x + 4)(x + 8)" or "x² = 4" as p = 0, for a polynomial in one letter. Nil otherwise.
    private static func polynomialToSolve(_ text: String) -> PolynomialEquation? {
        let sides = stripFunctionName(text).split(separator: "=", omittingEmptySubsequences: false).map(String.init)
        guard sides.count <= 2, let left = try? MathParser.parse(sides[0]) else { return nil }
        var right = MathExpr.number(.zero)
        if sides.count == 2 {
            guard let parsed = try? MathParser.parse(sides[1]) else { return nil }
            right = parsed
        }
        let names = left.variables.union(right.variables)
        guard names.count == 1, let v = names.first,
              let p = try? polynomial(left, variable: v).minus(polynomial(right, variable: v)), p.degree >= 1 else { return nil }
        return PolynomialEquation(left: left, right: right, p: p, v: v)
    }

    /// The real roots of p, smallest first, each written the way the solved answer writes it: −8, 2 + √3, 1/2.
    private static func writtenRoots(_ p: Poly, answerText: String) -> [(value: Num, written: MathExpr)] {
        var written: [MathExpr] = []
        for raw in answerText.components(separatedBy: " or ") {
            var piece = replacingMatches(of: #"^\s*[a-z]\s*[=≈]\s*"#, in: raw, with: "")
            piece = replacingMatches(of: #"\s*\([^()]*(?:double|repeated|twice)[^()]*\)\s*$"#, in: piece, with: "")
            var variants = [piece]
            if piece.hasPrefix("±") {
                variants = [String(piece.dropFirst()), "−" + String(piece.dropFirst())]
            } else if piece.contains("±") {
                variants = [piece.replacingOccurrences(of: "±", with: "+"), piece.replacingOccurrences(of: "±", with: "−")]
            }
            for variant in variants {
                if let e = try? MathParser.parse(variant), e.variables.isEmpty { written.append(e) }
            }
        }
        var found: [(value: Num, written: MathExpr)] = []
        for r in realRoots(of: p).sorted(by: { $0.double < $1.double })
        where !found.contains(where: { abs($0.value.double - r.double) < 1e-9 * max(1, abs(r.double)) }) {
            let match = written.first { e in
                guard let value = try? evaluate(e) else { return false }
                return abs(value.double - r.double) < 1e-7 * max(1, abs(r.double))
            }
            found.append((r, match ?? .number(r)))
        }
        return found
    }

    /// "smallest root of f(x) = (x + 4)(x + 8)": solve, then pick from the roots in order.
    private static func extremeRoot(_ text: String, smallest: Bool) throws -> MathSolution? {
        guard let found = polynomialToSolve(text) else { return nil }
        let solved = try solveEquation(found.left, found.right)
        var steps = StepList()
        for step in solved.steps { steps.add(step.explanation, step.math) }
        let word = smallest ? "smallest" : "largest"
        let problem = MathRow.text((smallest ? "Smallest" : "Largest") + " root of ") + MathExpr.equationRow(found.left, found.right)
        let roots = writtenRoots(found.p, answerText: solved.answerText)
        guard let pick = smallest ? roots.first : roots.last else {
            let none = "No real roots"
            return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(none), answerText: none,
                                notes: [solved.answerText])
        }
        let answer = MathExpr.equationRow(.variable(found.v), pick.written)
        if roots.count > 1 {
            let listed = roots.map { $0.written.row.plainText }.joined(separator: ", ")
            steps.add("In order the roots are \(listed). The \(word) is \(pick.written.row.plainText)", answer)
        }
        return MathSolution(problem: problem, steps: steps.steps, answer: answer, answerText: answer.plainText,
                            notes: ["All roots: " + solved.answerText], value: pick.value.double, number: pick.value)
    }

    /// "x-intercepts of f(x) = x² − x − 6" → (−2, 0) and (3, 0).
    private static func interceptPoints(_ text: String) throws -> MathSolution? {
        guard !stripFunctionName(text).contains("="), let found = polynomialToSolve(text) else { return nil }
        let solved = try solveEquation(found.left, found.right)
        var steps = StepList()
        steps.add("The x-intercepts are where the graph crosses the x-axis, where y = 0", MathExpr.equationRow(found.left, found.right))
        for step in solved.steps { steps.add(step.explanation, step.math) }
        let problem = MathRow.text("x-intercepts of y = ") + found.left.row
        let roots = writtenRoots(found.p, answerText: solved.answerText)
        guard !roots.isEmpty else {
            let none = "No x-intercepts"
            steps.add("There are no real solutions, so the graph never touches the x-axis", MathRow.text(none))
            return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(none), answerText: none,
                                notes: [solved.answerText])
        }
        var answer = MathRow()
        for (index, root) in roots.enumerated() {
            if index > 0 { answer = answer + MathRow.text(index == roots.count - 1 ? " and " : ", ") }
            answer = answer + MathRow.text("(") + root.written.row + MathRow.text(", 0)")
        }
        steps.add(roots.count == 1 ? "Write it as a point (x, 0)" : "Write them as points (x, 0)", answer)
        return MathSolution(problem: problem, steps: steps.steps, answer: answer, answerText: answer.plainText,
                            notes: [solved.answerText])
    }

    /// "y-intercept of f(x) = 4x² − 7x + 13" → (0, 13). Straight lines have their own steps.
    private static func curveYIntercept(_ text: String) throws -> MathSolution? {
        let body = stripFunctionName(text)
        guard !body.contains("="), let e = try? MathParser.parse(body), e.variables.count == 1, let v = e.variables.first else {
            return nil
        }
        if let p = try? polynomial(e, variable: v), p.degree <= 1 { return nil }
        let name = groups(#"^\s*([a-z])\s*\(\s*[a-z]\s*\)\s*="#, text)?.first?.lowercased() ?? "y"
        let call = name == "y" ? "y" : "\(name)(0)"
        let filled = substitute(e, variable: v, with: .zero)
        let problem = MathRow.text("y-intercept of y = ") + e.row
        var steps = StepList()
        steps.add("The y-intercept is where the graph crosses the y-axis, where \(v) = 0", MathRow.text("\(call) = ") + filled.row)
        guard let worked = try? calculate(filled), let y = worked.number else {
            let none = "No y-intercept"
            steps.add("\(call) isn't defined, so the graph never crosses the y-axis", MathRow.text(none))
            return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(none), answerText: none)
        }
        for step in worked.steps { steps.add(step.explanation, MathRow.text("\(call) = ") + step.math) }
        let answer = pointRow(.zero, y)
        steps.add("Write it as a point (0, y)", answer)
        return MathSolution(problem: problem, steps: steps.steps, answer: answer, answerText: answer.plainText,
                            notes: ["\(call) = \(y.plainText)"], value: y.double, number: y)
    }

    /// "∛548 to the nearest hundredth", "√92 rounded to 3 decimal places".
    fileprivate static func roundingRequest(_ text: String, target: String?) throws -> MathSolution? {
        let place = #"(?:(?:rounded|round(?:ed)?(?:\s+it)?|correct|accurate|approximated?|approx)\s+)?to\s+(?:the\s+)?(?:nearest\s+(tenth|hundredth|thousandth|ten[\s-]*thousandth|whole(?:\s+number)?|integer|one|unit)s?|(\d+)\s+(?:decimal\s+places?|d\.?\s*p\.?|places?))"#
        let lead = #"(?:(?:use\s+a\s+calculator\s+(?:to\s+)?)?(?:approximate|estimate|round|evaluate|calculate)\s+)?"#
        guard let parts = groups(#"^\s*"# + lead + #"(.+?)\s*,?\s*(?:and\s+)?"# + place + #"\s*$"#, text) else { return nil }
        let expression = parts[0].trimmingCharacters(in: .whitespaces)
        guard !expression.isEmpty else { return nil }
        let word = parts[1].lowercased()
        let places: Int
        if let n = Int(parts[2]) {
            places = min(n, 10)
        } else if word.hasPrefix("ten") && word.contains("thousandth") {
            places = 4
        } else if word.hasPrefix("thousandth") {
            places = 3
        } else if word.hasPrefix("hundredth") {
            places = 2
        } else if word.hasPrefix("tenth") {
            places = 1
        } else {
            places = 0
        }
        let names = ["the nearest whole number", "the nearest tenth", "the nearest hundredth", "the nearest thousandth",
                     "the nearest ten-thousandth"]
        let shownPlace = parts[2].isEmpty ? names[places] : "\(places) decimal place\(places == 1 ? "" : "s")"
        func rounded(_ d: Double) -> String {
            let factor = pow(10.0, Double(places))
            let r = (d * factor).rounded() / factor
            let digits = String(format: "%.\(places)f", abs(r))
            return (r < 0 && (Double(digits) ?? 0) != 0 ? "−" : "") + digits
        }
        let worked = try solvePrepared(expression, target: target)
        var steps = StepList()
        for step in worked.steps { steps.add(step.explanation, step.math) }
        let problem = worked.problem + MathRow.text(" to \(shownPlace)")
        let before = (has(#"\d\.\d"#, worked.answerText) ? "Before rounding: " : "Exact: ") + worked.answerText
        var value = worked.value
        if value == nil, let e = try? MathParser.parse(expression), e.variables.isEmpty, let n = try? evaluate(e) {
            value = n.double
        }
        if let d = value, d.isFinite {
            let shown = rounded(d)
            steps.add("Round to \(shownPlace)", MathRow.text(Num.approx(d).plainText + " ≈ " + shown))
            return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(shown), answerText: shown,
                                notes: [before], value: Double(shown.replacingOccurrences(of: "−", with: "-")))
        }
        // shortcut: equations keep their exact answer (decimals are in the notes); round each solution if a class needs it.
        return worked
    }
}

// MARK: - Pre-algebra: percents, ratios, scientific notation, GCF and LCM, prime factors, unit conversions

extension MathSolver {

    fileprivate static func preAlgebraRequest(_ text: String) throws -> MathSolution? {
        let s = replacingMatches(of: #"\s*\b(?:per\s*cent|percentage|percent)\b"#, in: text, with: "%")
        if let found = try percentRequest(s) { return found }
        if let found = ratioRequest(s) { return found }
        if let found = try scientificRequest(s) { return found }
        if let found = factorsRequest(s) { return found }
        if let found = unitRequest(s) { return found }
        return nil
    }

    /// An exact answer with its steps.
    private static func numberAnswer(_ problem: MathRow, _ steps: StepList, _ value: Num, shown: String? = nil) -> MathSolution {
        let text = shown ?? value.plainText
        return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(text), answerText: text,
                            value: value.double, number: value)
    }

    /// "15% of 80", "what % of 80 is 12", "12 is what % of 80", "30 is 20% of what", "increase 40 by 25%",
    /// "% change from 50 to 75".
    private static func percentRequest(_ s: String) throws -> MathSolution? {
        let n = #"([−-]?\d+(?:\.\d+)?(?:/\d+)?)"#
        let hundred = Num.integer(100)
        if let g = groups("^" + n + #"\s*%\s*of\s+"# + n + "$", s), let p = plainNumber(g[0]), let whole = plainNumber(g[1]) {
            let rate = try p.divided(by: hundred)
            let result = rate.times(whole)
            var steps = StepList()
            steps.add("Write the percent as a fraction over 100", MathRow.text("\(p.plainText)% = \(p.plainText)/100 = \(rate.plainText)"))
            steps.add("Multiply it by the number", MathRow.text("\(rate.plainText) × \(whole.plainText) = \(result.plainText)"))
            return numberAnswer(MathRow.text("\(p.plainText)% of \(whole.plainText)"), steps, result)
        }
        let whatOf = groups(#"^what\s*%\s*of\s+"# + n + #"\s+is\s+"# + n + "$", s)
            ?? groups("^" + n + #"\s+is\s+what\s*%\s*of\s+"# + n + "$", s).map { [$0[1], $0[0]] }
        if let g = whatOf, let whole = plainNumber(g[0]), let part = plainNumber(g[1]), !whole.isZero {
            let fraction = try part.divided(by: whole)
            let result = fraction.times(hundred)
            var steps = StepList()
            steps.add("Divide the part by the whole", MathRow.text("\(part.plainText)/\(whole.plainText) = \(fraction.plainText)"))
            steps.add("Multiply by 100 to make it a percent", MathRow.text("\(fraction.plainText) × 100 = \(result.plainText)%"))
            return numberAnswer(MathRow.text("\(part.plainText) out of \(whole.plainText) as a percent"), steps, result, shown: result.plainText + "%")
        }
        if let g = groups("^" + n + #"\s+is\s+"# + n + #"\s*%\s*of\s+what(?:\s+number)?$"#, s),
           let part = plainNumber(g[0]), let p = plainNumber(g[1]), !p.isZero {
            let rate = try p.divided(by: hundred)
            let result = try part.divided(by: rate)
            var steps = StepList()
            steps.add("\(p.plainText)% of the number is \(part.plainText)", MathRow.text("\(rate.plainText) × n = \(part.plainText)"))
            steps.add("Divide both sides by \(rate.plainText)", MathRow.text("n = \(part.plainText) ÷ \(rate.plainText) = \(result.plainText)"))
            return numberAnswer(MathRow.text("\(part.plainText) is \(p.plainText)% of what?"), steps, result)
        }
        if let g = groups(#"^(increase|decrease)\s+"# + n + #"\s+by\s+"# + n + #"\s*%$"#, s),
           let start = plainNumber(g[1]), let p = plainNumber(g[2]) {
            let change = try p.divided(by: hundred).times(start)
            let up = g[0].lowercased() == "increase"
            let result = up ? start.plus(change) : start.minus(change)
            var steps = StepList()
            steps.add("Find \(p.plainText)% of \(start.plainText)", MathRow.text("\(p.plainText)/100 × \(start.plainText) = \(change.plainText)"))
            steps.add(up ? "Add it on" : "Take it away",
                      MathRow.text("\(start.plainText) \(up ? "+" : "−") \(change.plainText) = \(result.plainText)"))
            return numberAnswer(MathRow.text("\(up ? "Increase" : "Decrease") \(start.plainText) by \(p.plainText)%"), steps, result)
        }
        if let g = groups(#"^%?\s*(?:change|increase|decrease)\s+from\s+"# + n + #"\s+to\s+"# + n + "$", s),
           let a = plainNumber(g[0]), let b = plainNumber(g[1]), !a.isZero {
            let fraction = try b.minus(a).divided(by: a)
            let result = fraction.times(hundred)
            var steps = StepList()
            steps.add("Find the change", MathRow.text("\(b.plainText) − \(a.plainText) = \(b.minus(a).plainText)"))
            steps.add("Divide by where it started and multiply by 100",
                      MathRow.text("\(b.minus(a).plainText)/\(a.plainText) × 100 = \(result.plainText)%"))
            return numberAnswer(MathRow.text("Percent change from \(a.plainText) to \(b.plainText)"), steps, result,
                                shown: result.plainText + "%")
        }
        return nil
    }

    /// "simplify the ratio 18:24" → 3 : 4.
    private static func ratioRequest(_ s: String) -> MathSolution? {
        guard has(#"\bratio\b|\bsimplify\b"#, s),
              let g = groups(#"^(?:simplify\s+)?(?:the\s+)?(?:ratio\s+)?(\d+)\s*:\s*(\d+)(?:\s*:\s*(\d+))?$"#, s) else { return nil }
        let numbers = g.compactMap { Int($0) }
        guard numbers.count >= 2, !numbers.contains(0) else { return nil }
        let divisor = numbers.reduce(0) { Rational.gcd($0, $1) }
        let simplest = numbers.map { String($0 / divisor) }.joined(separator: " : ")
        var steps = StepList()
        steps.add("The greatest common factor of \(numbers.map(String.init).joined(separator: ", ")) is \(divisor)",
                  MathRow.text("GCF = \(divisor)"))
        steps.add("Divide each part by \(divisor)", MathRow.text(simplest))
        return MathSolution(problem: MathRow.text("Ratio " + numbers.map(String.init).joined(separator: " : ")), steps: steps.steps,
                            answer: MathRow.text(simplest), answerText: simplest)
    }

    /// 6000000000 → "6 × 10⁹", 0.00045 → "4.5 × 10⁻⁴".
    static func scientificText(_ x: Double) -> String? {
        guard x.isFinite, x != 0 else { return nil }
        var exponent = Int(floor(log10(abs(x))))
        var mantissa = (x / pow(10, Double(exponent)) * 1e9).rounded() / 1e9
        if abs(mantissa) >= 10 {
            mantissa /= 10
            exponent += 1
        }
        return NumberFormat.display(mantissa) + " × 10" + (superscriptText(String(exponent)) ?? "^\(exponent)")
    }

    /// "0.00045 in scientific notation", "(3 × 10⁴)(2 × 10⁵)".
    private static func scientificRequest(_ s: String) throws -> MathSolution? {
        let asked = groups(#"^(?:write\s+|convert\s+|express\s+)?(.+?)\s+(?:in|to|into|as)\s+scientific(?:\s+notation)?$"#, s)?.first
        let written = has(#"×\s*10\s*(?:\^|[⁰¹²³⁴⁵⁶⁷⁸⁹⁻])"#, s) && !has(#"[a-df-z]"#, s)
        guard let body = asked ?? (written ? s : nil) else { return nil }
        let expression = try MathParser.parse(prepare(body))
        guard expression.variables.isEmpty else { return nil }
        let worked = try calculate(expression)
        guard let value = worked.number, !value.isZero, let sci = scientificText(value.double) else { return nil }
        var steps = StepList()
        if written {
            for step in worked.steps { steps.add(step.explanation, step.math) }
        }
        steps.add("Move the decimal point until one digit (not 0) is in front of it. The number of places is the power of 10",
                  MathRow.text(NumberFormat.display(value.double) + " = " + sci))
        return MathSolution(problem: expression.row, steps: steps.steps, answer: MathRow.text(sci), answerText: sci,
                            notes: ["= " + NumberFormat.display(value.double)], value: value.double, number: value)
    }

    /// 360 → "2³ × 3² × 5".
    private static func primeFactorText(_ n: Int) -> String {
        primeFactors(n).sorted { $0.key < $1.key }
            .map { $0.value == 1 ? "\($0.key)" : "\($0.key)" + (superscriptText(String($0.value)) ?? "^\($0.value)") }
            .joined(separator: " × ")
    }

    /// "prime factorization of 360", "GCF of 24 and 36", "LCM of 4, 6 and 10".
    private static func factorsRequest(_ s: String) -> MathSolution? {
        if let g = groups(#"^(?:the\s+)?prime\s+factori[sz]ation\s+(?:of\s+)?(\d+)$"#, s), let n = Int(g[0]), n >= 2, n < 1_000_000_000 {
            var steps = StepList()
            var m = n
            var p = 2
            while m > 1 {
                if p > m / p {
                    steps.add("\(m) is prime, so stop", MathRow.text("\(m)"))
                    break
                }
                if m % p == 0 {
                    steps.add("Divide by the prime \(p)", MathRow.text("\(m) ÷ \(p) = \(m / p)"))
                    m /= p
                } else {
                    p += 1
                }
            }
            let answer = primeFactorText(n)
            steps.add("Write the primes, with powers for repeats", MathRow.text("\(n) = " + answer))
            return MathSolution(problem: MathRow.text("Prime factorization of \(n)"), steps: steps.steps,
                                answer: MathRow.text(answer), answerText: answer)
        }
        let names = #"(gcf|gcd|hcf|greatest\s+common\s+(?:factor|divisor)|highest\s+common\s+factor|lcm|least\s+common\s+multiple|lowest\s+common\s+multiple)"#
        guard let g = groups(#"^(?:the\s+)?"# + names + #"\s+(?:of\s+)?(\d+(?:\s*(?:,|and|&)\s*(?:and\s+)?\d+)+)$"#, s) else { return nil }
        let numbers = g[1].components(separatedBy: CharacterSet.decimalDigits.inverted).compactMap { Int($0) }
        guard numbers.count >= 2, numbers.allSatisfy({ $0 > 0 && $0 < 1_000_000 }) else { return nil }
        let isLCM = g[0].lowercased().hasPrefix("l")
        var steps = StepList()
        let factored = numbers.map { primeFactors($0) }
        for n in numbers {
            steps.add("Break \(n) into primes", MathRow.text("\(n) = " + (n == 1 ? "1" : primeFactorText(n))))
        }
        var chosen: [Int: Int] = [:]
        for prime in Set(factored.flatMap { $0.keys }) {
            let powers = factored.map { $0[prime] ?? 0 }
            let power = isLCM ? powers.max() ?? 0 : powers.min() ?? 0
            if power > 0 { chosen[prime] = power }
        }
        var result = 1
        for (prime, power) in chosen {
            for _ in 0..<power {
                guard let next = Rational.checkedMultiply(result, prime) else { return nil }
                result = next
            }
        }
        let written = chosen.isEmpty ? "1" : chosen.sorted { $0.key < $1.key }
            .map { $0.value == 1 ? "\($0.key)" : "\($0.key)" + (superscriptText(String($0.value)) ?? "^\($0.value)") }
            .joined(separator: " × ")
        steps.add(isLCM ? "Take every prime that appears, with its biggest power" : "Take the primes they all share, with the smallest power",
                  MathRow.text(written + " = \(result)"))
        let label = isLCM ? "LCM" : "GCF"
        let answer = "\(label) = \(result)"
        return MathSolution(problem: MathRow.text("\(label) of " + numbers.map(String.init).joined(separator: ", ")), steps: steps.steps,
                            answer: MathRow.text(answer), answerText: answer, value: Double(result), number: .integer(result))
    }

    /// "5 miles to km", "convert 3.5 hours to minutes".
    private static func unitRequest(_ s: String) -> MathSolution? {
        guard let g = groups(#"^(?:convert\s+)?([−-]?\d+(?:\.\d+)?)\s*(.+?)\s+(?:to|in|into|as)\s+(.+)$"#, s),
              let amount = Double(g[0].replacingOccurrences(of: "−", with: "-")),
              let from = UnitConverter.unit(named: g[1]), let to = UnitConverter.unit(named: g[2]),
              let result = UnitConverter.convert(amount, from: from, to: to) else { return nil }
        var steps = StepList()
        let shown = NumberFormat.display(result) + " " + to.symbol
        if from.kind == .temperature {
            steps.add("Use the temperature formula", MathRow.text("\(NumberFormat.display(amount)) \(from.symbol) = " + shown))
        } else {
            let factor = from.factor / to.factor
            steps.add("One \(from.symbol) is \(NumberFormat.display(factor)) \(to.symbol)",
                      MathRow.text("1 \(from.symbol) = \(NumberFormat.display(factor)) \(to.symbol)"))
            steps.add("Multiply", MathRow.text("\(NumberFormat.display(amount)) × \(NumberFormat.display(factor)) = " + shown))
        }
        return MathSolution(problem: MathRow.text("\(NumberFormat.display(amount)) \(from.symbol) to \(to.symbol)"), steps: steps.steps,
                            answer: MathRow.text(shown), answerText: shown, value: result)
    }
}

// MARK: - More algebra: piecewise functions, factor and remainder theorems, rational roots, Descartes, rationalizing, variation

extension MathSolver {

    fileprivate static func moreAlgebraRequest(_ s: String) throws -> MathSolution? {
        if let found = try factorTheorem(s) { return found }
        if let found = try remainderTheorem(s) { return found }
        if let found = rationalRoots(s) { return found }
        if let found = descartesRule(s) { return found }
        if let found = try rationalizeRequest(s) { return found }
        if let found = try variationRequest(s) { return found }
        return nil
    }

    /// A polynomial in one letter written in the problem.
    private static func onePoly(_ text: String) -> (p: Poly, v: String)? {
        let body = stripFunctionName(text).trimmingCharacters(in: CharacterSet(charactersIn: " .?"))
        guard let e = try? MathParser.parse(body), e.variables.count <= 1 else { return nil }
        let v = e.variables.first ?? "x"
        guard let p = try? polynomial(e, variable: v) else { return nil }
        return (p, v)
    }

    private static func polyText(_ p: Poly, _ v: String) -> String {
        p.expression(v).row.plainText
    }

    /// "is x − 2 a factor of x³ − 3x² + 4": f(2) = 0 means yes.
    private static func factorTheorem(_ s: String) throws -> MathSolution? {
        guard let g = groups(#"^(?:is|check\s+(?:if|whether))\s+(.+?)\s+(?:is\s+)?a\s+factor\s+of\s+(.+)$"#, s),
              let d = onePoly(g[0]), d.p.degree == 1, let f = onePoly(g[1]), f.p.degree >= 1, f.v == d.v else { return nil }
        let v = f.v
        let r = try d.p.c[0].negated.divided(by: d.p.c[1])
        let value = f.p.value(at: r)
        let divisor = polyText(d.p, v)
        var steps = StepList()
        steps.add("By the factor theorem, \(divisor) is a factor exactly when f(\(r.plainText)) = 0", MathRow.text("f(\(v)) = " + polyText(f.p, v)))
        steps.add("Put in \(v) = \(r.plainText)", MathRow.text("f(\(r.plainText)) = ") + substitute(f.p.expression(v), variable: v, with: r).row)
        steps.add("Work it out", MathRow.text("f(\(r.plainText)) = \(value.plainText)"))
        let answer = value.isZero ? "Yes: f(\(r.plainText)) = 0, so \(divisor) is a factor"
            : "No: f(\(r.plainText)) = \(value.plainText), not 0, so \(divisor) isn't a factor"
        var notes: [String] = []
        if value.isZero, let division = try? polyDivide(f.p, by: d.p) {
            notes.append(polyText(f.p, v) + " = (" + divisor + ")(" + polyText(division.quotient, v) + ")")
        }
        return MathSolution(problem: MathRow.text("Is \(divisor) a factor of \(polyText(f.p, v))?"), steps: steps.steps,
                            answer: MathRow.text(answer), answerText: answer, notes: notes)
    }

    /// "use the remainder theorem to find the remainder when x⁴ − 3x³ + x − 5 is divided by x − 2" → f(2).
    private static func remainderTheorem(_ s: String) throws -> MathSolution? {
        guard has(#"remainder\s+theorem"#, s),
              let g = groups(#"remainder\s+when\s+(.+?)\s+is\s+divided\s+by\s+(.+)$"#, s),
              let f = onePoly(g[0]), let d = onePoly(g[1]), d.p.degree == 1 else { return nil }
        let v = f.v
        let r = try d.p.c[0].negated.divided(by: d.p.c[1])
        let value = f.p.value(at: r)
        var steps = StepList()
        steps.add("By the remainder theorem, dividing by \(polyText(d.p, v)) leaves f(\(r.plainText))", MathRow.text("f(\(v)) = " + polyText(f.p, v)))
        steps.add("Put in \(v) = \(r.plainText)", MathRow.text("f(\(r.plainText)) = ") + substitute(f.p.expression(v), variable: v, with: r).row)
        steps.add("Work it out", MathRow.text("f(\(r.plainText)) = \(value.plainText)"))
        let answer = "Remainder = \(value.plainText)"
        return MathSolution(problem: MathRow.text("Remainder of (\(polyText(f.p, v))) ÷ (\(polyText(d.p, v)))"), steps: steps.steps,
                            answer: MathRow.text(answer), answerText: answer, value: value.double, number: value)
    }

    /// "possible rational roots of 2x³ − 3x² − 11x + 6" → ±p/q.
    private static func rationalRoots(_ s: String) -> MathSolution? {
        guard let g = groups(#"^(?:list\s+)?(?:all\s+)?(?:the\s+)?possible\s+rational\s+(?:roots|zeros|zeroes|solutions)\s+(?:of\s+)?(.+)$"#, s),
              let f = onePoly(g[0]), f.p.degree >= 1, var whole = wholeNumbers(Array(f.p.c[0...f.p.degree])) else { return nil }
        var hasZero = false
        while whole.first == 0 {
            whole.removeFirst()
            hasZero = true
        }
        guard let constant = whole.first, let lead = whole.last, abs(constant) <= 100_000, abs(lead) <= 100_000 else { return nil }
        func divisors(_ n: Int) -> [Int] {
            let m = abs(n)
            return (1...m).filter { m % $0 == 0 }
        }
        let ps = divisors(constant)
        let qs = divisors(lead)
        var steps = StepList()
        steps.add("p: the factors of the constant term \(constant)", MathRow.text("p = ±" + ps.map(String.init).joined(separator: ", ±")))
        steps.add("q: the factors of the leading coefficient \(lead)", MathRow.text("q = ±" + qs.map(String.init).joined(separator: ", ±")))
        var candidates: [Rational] = []
        for p in ps {
            for q in qs {
                if let r = Rational(p, q), !candidates.contains(r) { candidates.append(r) }
            }
        }
        candidates.sort { ($0.denominator, $0.numerator) < ($1.denominator, $1.numerator) }
        let list = (hasZero ? ["0"] : []) + candidates.map { "±" + Num.exact($0).plainText }
        let answer = list.joined(separator: ", ")
        steps.add("Every possible rational root is ±p/q", MathRow.text(answer))
        let actual = candidates.flatMap { [Num.exact($0), Num.exact($0).negated] }.filter { f.p.value(at: $0).isZero }
        var notes: [String] = []
        if !actual.isEmpty || hasZero {
            notes.append("Checking them, the rational roots are " + ((hasZero ? ["0"] : []) + actual.map(\.plainText)).joined(separator: ", "))
        }
        return MathSolution(problem: MathRow.text("Possible rational roots of " + polyText(f.p, f.v)), steps: steps.steps,
                            answer: MathRow.text(answer), answerText: answer, notes: notes)
    }

    /// "Descartes' rule of signs for x³ − 2x² − x + 2".
    private static func descartesRule(_ s: String) -> MathSolution? {
        guard let g = groups(#"^descartes(?:['’]s?)?\s+rule\s+of\s+signs?\s*(?:for|on|of|to|:)?\s*(.+)$"#, s),
              let f = onePoly(g[0]), f.p.degree >= 1 else { return nil }
        let v = f.v
        func signs(_ p: Poly) -> [Bool] {
            (0...p.degree).reversed().compactMap { p.c[$0].isZero ? nil : !p.c[$0].isNegative }
        }
        func changes(_ list: [Bool]) -> Int {
            zip(list, list.dropFirst()).filter { $0.0 != $0.1 }.count
        }
        func options(_ n: Int) -> String {
            stride(from: n, through: 0, by: -2).map(String.init).joined(separator: " or ")
        }
        func signText(_ p: Poly) -> String {
            signs(p).map { $0 ? "+" : "−" }.joined(separator: " ")
        }
        var flipped = f.p
        for k in 0...flipped.degree where k % 2 == 1 { flipped.c[k] = flipped.c[k].negated }
        let positive = changes(signs(f.p))
        let negative = changes(signs(flipped))
        var steps = StepList()
        steps.add("Signs of f(\(v)) from the highest power: \(signText(f.p)). They change \(positive) time(s)",
                  MathRow.text("f(\(v)) = " + polyText(f.p, v)))
        steps.add("Put in −\(v): signs \(signText(flipped)). They change \(negative) time(s)", MathRow.text("f(−\(v)) = " + polyText(flipped, v)))
        let answer = "Positive real roots: \(options(positive)); negative real roots: \(options(negative))"
        steps.add("The number of roots is the number of changes, or fewer by an even number", MathRow.text(answer))
        return MathSolution(problem: MathRow.text("Descartes' rule of signs for " + polyText(f.p, v)), steps: steps.steps,
                            answer: MathRow.text(answer), answerText: answer)
    }

    /// a + b√n with fractions a and b.
    private struct Surd {
        var a: Num
        var b: Num
        var n: Int
    }

    private static func surd(_ e: MathExpr) -> Surd? {
        switch e {
        case .number(let k):
            return Surd(a: k, b: .zero, n: 1)
        case .group(let inner):
            return surd(inner)
        case .negate(let inner):
            guard let s = surd(inner) else { return nil }
            return Surd(a: s.a.negated, b: s.b.negated, n: s.n)
        case .root(let inner):
            guard case .number(let k) = inner, let m = k.integer, m > 0, let root = simplifiedRoot(m) else { return nil }
            return root.inside == 1 ? Surd(a: .integer(root.outside), b: .zero, n: 1) : Surd(a: .zero, b: .integer(root.outside), n: root.inside)
        case .multiply(let l, let r, _):
            guard let p = surd(l), let q = surd(r) else { return nil }
            if p.b.isZero { return Surd(a: p.a.times(q.a), b: p.a.times(q.b), n: q.n) }
            if q.b.isZero { return Surd(a: q.a.times(p.a), b: q.a.times(p.b), n: p.n) }
            return nil
        case .add(let l, let r), .subtract(let l, let r):
            guard let p = surd(l), var q = surd(r) else { return nil }
            if case .subtract = e { q = Surd(a: q.a.negated, b: q.b.negated, n: q.n) }
            if p.b.isZero { return Surd(a: p.a.plus(q.a), b: q.b, n: q.n) }
            if q.b.isZero || p.n == q.n { return Surd(a: p.a.plus(q.a), b: p.b.plus(q.b), n: p.n) }
            return nil
        default:
            return nil
        }
    }

    /// 6 + 3√3, 5√2/2, (1 − √5)/2.
    private static func surdText(_ s: Surd) -> String {
        guard let a = s.a.rational, let b = s.b.rational, let d = Rational.lcm(a.denominator, b.denominator) else { return "" }
        func signed(_ k: Int) -> String { String(k).replacingOccurrences(of: "-", with: "−") }
        let topA = a.numerator * (d / a.denominator)
        let topB = b.numerator * (d / b.denominator)
        func rootPart(_ k: Int) -> String { k == 1 ? "√\(s.n)" : "\(k)√\(s.n)" }
        let body: String
        if topB == 0 || s.n == 1 {
            body = signed(topA + (s.n == 1 ? topB : 0))
        } else if topA == 0 {
            body = (topB < 0 ? "−" : "") + rootPart(abs(topB))
        } else {
            body = signed(topA) + (topB < 0 ? " − " : " + ") + rootPart(abs(topB))
        }
        if d == 1 { return body }
        return (topA == 0 || topB == 0 || s.n == 1) ? body + "/\(d)" : "(\(body))/\(d)"
    }

    /// "rationalize 3/(2 − √3)" → 6 + 3√3, "rationalize 5/√2" → 5√2/2.
    private static func rationalizeRequest(_ s: String) throws -> MathSolution? {
        guard let g = groups(#"^rationali[sz]e(?:\s+the\s+denominator)?(?:\s+of)?\s*:?\s*(.+)$"#, s) else { return nil }
        let e = try MathParser.parse(g[0])
        let top: MathExpr, bottom: MathExpr
        switch e {
        case .fraction(let t, let b), .divide(let t, let b):
            top = t
            bottom = b
        default:
            return nil
        }
        guard let num = surd(top), let den = surd(bottom), !den.b.isZero, num.b.isZero || num.n == den.n else { return nil }
        let n = den.n
        func times(_ p: Surd, _ q: Surd) -> Surd {
            Surd(a: p.a.times(q.a).plus(p.b.times(q.b).times(.integer(n))), b: p.a.times(q.b).plus(p.b.times(q.a)), n: n)
        }
        let multiplier = den.a.isZero ? Surd(a: .zero, b: .one, n: n) : Surd(a: den.a, b: den.b.negated, n: n)
        let newTop = times(Surd(a: num.a, b: num.b, n: n), multiplier)
        let newBottom = times(den, multiplier)
        guard newBottom.b.isZero, !newBottom.a.isZero else { return nil }
        let result = Surd(a: try newTop.a.divided(by: newBottom.a), b: try newTop.b.divided(by: newBottom.a), n: n)
        var steps = StepList()
        steps.add(den.a.isZero ? "Multiply the top and bottom by √\(n)" : "Multiply the top and bottom by the conjugate \(surdText(multiplier))",
                  MathRow.text("(\(surdText(num)))/(\(surdText(den))) × (\(surdText(multiplier)))/(\(surdText(multiplier)))"))
        steps.add("The bottom has no root left", MathRow.text("Bottom: \(newBottom.a.plainText)"))
        steps.add("Multiply out the top", MathRow.text("Top: " + surdText(newTop)))
        let answer = surdText(result)
        steps.add(newBottom.a.isOne ? "Simplify" : "Divide by \(newBottom.a.plainText) and simplify", MathRow.text(answer))
        let value = result.a.double + result.b.double * Double(n).squareRoot()
        return MathSolution(problem: e.row, steps: steps.steps, answer: MathRow.text(answer), answerText: answer, value: value)
    }

    /// "y varies directly with x, and y = 12 when x = 4. find y when x = 7", inversely, jointly.
    private static func variationRequest(_ s: String) throws -> MathSolution? {
        var kind = "directly"
        var dependent = ""
        var factors: [String] = []
        var power = 1
        if let g = groups(#"\b([a-z])\s+(?:varies|is)\s+jointly\s+(?:with|as)\s+([a-z])\s+and\s+([a-z])\b"#, s) {
            kind = "jointly"
            dependent = g[0]
            factors = [g[1], g[2]]
        } else if let g = groups(#"\b([a-z])\s+(?:varies|is)\s+(directly|inversely)\s+(?:with|as|proportional\s+to)\s+(?:the\s+(square|cube)\s+of\s+)?([a-z])\b"#, s) {
            kind = g[1].lowercased()
            dependent = g[0]
            factors = [g[3]]
            power = g[2] == "square" ? 2 : (g[2] == "cube" ? 3 : 1)
        } else {
            return nil
        }
        guard let split = s.range(of: #"\b(?:find|what\s+is|determine|calculate|then)\b"#, options: [.regularExpression, .caseInsensitive]) else { return nil }
        func values(_ part: Substring) -> [String: Num] {
            var found: [String: Num] = [:]
            for g in allGroups(#"\b([a-z])\s*=\s*([−-]?\d+(?:\.\d+)?(?:/\d+)?)"#, String(part)) {
                if let n = plainNumber(g[1]) { found[g[0]] = n }
            }
            return found
        }
        let known = values(s[..<split.lowerBound])
        let asked = values(s[split.upperBound...])
        guard let y0 = known[dependent], factors.allSatisfy({ known[$0] != nil && asked[$0] != nil }) else { return nil }
        func product(_ v: [String: Num]) -> Num {
            factors.reduce(Num.one) { total, f in
                var t = total
                for _ in 0..<power { t = t.times(v[f] ?? .one) }
                return t
            }
        }
        let p0 = product(known)
        let p1 = product(asked)
        let inverse = kind == "inversely"
        guard !p0.isZero, !(inverse && p1.isZero) else { return nil }
        let k = inverse ? y0.times(p0) : try y0.divided(by: p0)
        let answerValue = inverse ? try k.divided(by: p1) : k.times(p1)
        let powerText = power == 1 ? "" : (superscriptText(String(power)) ?? "")
        let term = factors.map { $0 + powerText }.joined()
        let model = inverse ? "\(dependent) = k/\(term)" : "\(dependent) = k\(term)"
        func filled(_ v: [String: Num]) -> String {
            factors.map { "(\(v[$0]?.plainText ?? ""))" + powerText }.joined(separator: " × ")
        }
        var steps = StepList()
        steps.add("\(dependent) varies \(kind): write it with a constant k", MathRow.text(model))
        steps.add("Put in the values you know", MathRow.text(inverse ? "\(y0.plainText) = k/" + filled(known) : "\(y0.plainText) = k × " + filled(known)))
        steps.add("Solve for k", MathRow.text("k = \(k.plainText)"))
        steps.add("Put in the new values", MathRow.text(inverse ? "\(dependent) = \(k.plainText)/" + filled(asked) : "\(dependent) = \(k.plainText) × " + filled(asked)))
        let answer = "\(dependent) = \(answerValue.plainText)"
        return MathSolution(problem: MathRow.text("\(dependent) varies \(kind) with " + factors.joined(separator: " and ")), steps: steps.steps,
                            answer: MathRow.text(answer), answerText: answer, notes: [model.replacingOccurrences(of: "k", with: k.plainText)],
                            value: answerValue.double, number: answerValue)
    }

    /// "f(x) = x² if x < 0, 2x + 1 if x ≥ 0; find f(−3)".
    fileprivate static func piecewiseRequest(_ text: String) throws -> MathSolution? {
        guard has(#"\bif\b|\botherwise\b"#, text),
              let g = groups(#"^\s*([a-z])\s*\(\s*([a-z])\s*\)\s*=\s*\{?\s*(.+?)\s*\}?\s*[;.,]\s*(?:find\s+|what\s+is\s+|evaluate\s+|and\s+)?([a-z])\s*\(\s*([^()]+?)\s*\)\s*$"#, text),
              g[0].lowercased() == g[3].lowercased(), let a = plainNumber(g[4]) else { return nil }
        let name = g[0]
        let v = g[1]
        var pieces: [(expression: String, condition: String?)] = []
        for raw in g[2].components(separatedBy: CharacterSet(charactersIn: ",;")) {
            let piece = raw.trimmingCharacters(in: .whitespaces)
            if let p = groups(#"^(.+?)\s+(?:if|for|when)\s+(.+)$"#, piece) {
                pieces.append((p[0], p[1]))
            } else if let p = groups(#"^(.+?)\s*,?\s*(?:otherwise|else)$"#, piece) {
                pieces.append((p[0], nil))
            } else {
                return nil
            }
        }
        guard pieces.count >= 2 else { return nil }
        func holds(_ condition: String) -> Bool? {
            var operands: [String] = []
            var operators: [String] = []
            var current = ""
            for ch in condition {
                if "<>≤≥=≠".contains(ch) {
                    operands.append(current)
                    operators.append(String(ch))
                    current = ""
                } else {
                    current.append(ch)
                }
            }
            operands.append(current)
            guard !operators.isEmpty else { return nil }
            var values: [Double] = []
            for o in operands {
                let t = o.trimmingCharacters(in: .whitespaces)
                if t == v {
                    values.append(a.double)
                } else if let n = plainNumber(t) {
                    values.append(n.double)
                } else {
                    return nil
                }
            }
            for (i, op) in operators.enumerated() {
                let l = values[i], r = values[i + 1]
                let ok: Bool
                switch op {
                case "<": ok = l < r - 1e-12
                case ">": ok = l > r + 1e-12
                case "≤": ok = l <= r + 1e-12
                case "≥": ok = l >= r - 1e-12
                case "=": ok = abs(l - r) <= 1e-12
                default: ok = abs(l - r) > 1e-12
                }
                if !ok { return false }
            }
            return true
        }
        var chosen: (expression: String, condition: String?)? = nil
        for piece in pieces {
            guard let condition = piece.condition else {
                if chosen == nil { chosen = piece }
                continue
            }
            guard let ok = holds(condition) else { return nil }
            if ok {
                chosen = piece
                break
            }
        }
        guard let use = chosen else {
            throw CalcError.syntax("\(name)(\(a.plainText)) isn't defined: \(v) = \(a.plainText) fits none of the pieces")
        }
        let e = try MathParser.parse(use.expression)
        let call = "\(name)(\(a.plainText))"
        var steps = StepList()
        steps.add(use.condition.map { "\(v) = \(a.plainText) fits \($0), so use the piece \(use.expression)" }
                    ?? "\(v) = \(a.plainText) fits no other piece, so use \(use.expression)",
                  MathRow.text("\(call) = ") + substitute(e, variable: v, with: a).row)
        let worked = try calculate(substitute(e, variable: v, with: a))
        for step in worked.steps { steps.add(step.explanation, MathRow.text("\(call) = ") + step.math) }
        let answer = MathRow.text("\(call) = ") + worked.answer
        return MathSolution(problem: MathRow.text("\(name)(\(v)) piecewise, \(call)"), steps: steps.steps, answer: answer,
                            answerText: answer.plainText, value: worked.value, number: worked.number)
    }
}

// MARK: - Functions and graphing: transformations, asymptotes and holes, end behavior, even/odd, one-to-one, graphs

extension MathSolver {

    fileprivate static func graphingRequest(_ s: String) throws -> MathSolution? {
        if let found = try transformationRequest(s) { return found }
        if let found = try asymptoteRequest(s) { return found }
        if let found = endBehavior(s) { return found }
        if let found = try evenOddRequest(s) { return found }
        if let found = try oneToOneRequest(s) { return found }
        if let found = try graphRequest(s) { return found }
        return nil
    }

    /// "f(x) = …" or "y = …": the name to write, the letter and the expression.
    private static func definedFunction(_ text: String) -> (name: String, v: String, e: MathExpr)? {
        let body = text.trimmingCharacters(in: CharacterSet(charactersIn: " .?:"))
        let name = groups(#"^\s*([a-z])\s*\(\s*[a-z]\s*\)\s*="#, body)?.first.map { "\($0)(x)" } ?? "y"
        guard let e = try? MathParser.parse(stripFunctionName(body)), e.variables.count == 1, let v = e.variables.first else { return nil }
        return (name.replacingOccurrences(of: "(x)", with: "(\(v))"), v, e)
    }

    /// a·parent(x − h) + k for the parents x², x³, |x|, √x, ∛x, 1/x and x.
    private static func transformationParts(_ e: MathExpr, v: String) -> (a: Num, h: Num, k: Num, parent: String)? {
        func constant(_ x: MathExpr) -> Num? { x.variables.isEmpty ? try? evaluate(x) : nil }
        var body = stripped(e)
        var k = Num.zero
        switch body {
        case .add(let l, let r) where constant(r) != nil:
            k = constant(r)!
            body = l
        case .add(let l, let r) where constant(l) != nil:
            k = constant(l)!
            body = r
        case .subtract(let l, let r) where constant(r) != nil:
            k = constant(r)!.negated
            body = l
        default:
            break
        }
        // −2|x + 1| parses as (−2)·|x + 1|
        func scale(_ x: MathExpr) -> (Num, MathExpr) {
            switch x {
            case .group(let inner):
                return scale(inner)
            case .negate(let inner):
                let (a, rest) = scale(inner)
                return (a.negated, rest)
            case .multiply(let l, let inner, _) where constant(l) != nil:
                let (a, rest) = scale(inner)
                return (constant(l)!.times(a), rest)
            case .multiply(let inner, let r, _) where constant(r) != nil:
                let (a, rest) = scale(inner)
                return (constant(r)!.times(a), rest)
            default:
                return (.one, x)
            }
        }
        let (a, core) = scale(body)
        func shift(_ base: MathExpr) -> Num? {
            switch stripped(base) {
            case .variable(let n) where n == v: return .zero
            case .subtract(.variable(let n), let c) where n == v: return constant(c)
            case .add(.variable(let n), let c) where n == v: return constant(c)?.negated
            default: return nil
            }
        }
        switch core {
        case .power(let base, .number(let n)):
            guard let h = shift(base), let p = n.integer, p >= 2 else { return nil }
            return (a, h, k, v + (superscriptText(String(p)) ?? "^\(p)"))
        case .function("abs", let base):
            guard let h = shift(base) else { return nil }
            return (a, h, k, "|\(v)|")
        case .root(let base):
            guard let h = shift(base) else { return nil }
            return (a, h, k, "√\(v)")
        case .function("root_3", let base):
            guard let h = shift(base) else { return nil }
            return (a, h, k, "∛\(v)")
        case .fraction(.number(let one), let base), .divide(.number(let one), let base):
            guard one.isOne, let h = shift(base) else { return nil }
            return (a, h, k, "1/\(v)")
        default:
            guard let h = shift(core) else { return nil }
            return (a, h, k, v)
        }
    }

    /// "describe the transformation from f(x) = x² to g(x) = (x − 3)² + 2".
    private static func transformationRequest(_ s: String) throws -> MathSolution? {
        guard has(#"\btransform(?:ation|ations|ed|s)?\b|\bshifts?\b"#, s) else { return nil }
        let definitions = allGroups(#"\b([a-z])\s*\(\s*([a-z])\s*\)\s*=\s*(.+?)(?=\s*(?:,|;|\bto\b|\bfrom\b|\bcompared\b|\brelative\b|\band\b|$))"#, s)
        var best: (name: String, a: Num, h: Num, k: Num, parent: String, e: MathExpr)? = nil
        var parents: [String] = []
        for d in definitions {
            guard let e = try? MathParser.parse(d[2]), let t = transformationParts(e, v: d[1]) else { continue }
            if t.a.isOne && t.h.isZero && t.k.isZero {
                parents.append(t.parent)
            } else if best == nil || d[0] == "g" {
                best = (name: "\(d[0])(\(d[1]))", a: t.a, h: t.h, k: t.k, parent: t.parent, e: e)
            }
        }
        guard let g = best, parents.allSatisfy({ $0 == g.parent }) else { return nil }
        var moves: [String] = []
        var steps = StepList()
        steps.add("Compare with the parent function y = \(g.parent): it has the form a·f(x − h) + k",
                  MathRow.text("a = \(g.a.plainText), h = \(g.h.plainText), k = \(g.k.plainText)"))
        if g.a.isNegative {
            moves.append("reflect over the x-axis")
            steps.add("a is negative, so the graph flips over the x-axis", MathRow.text("reflect over the x-axis"))
        }
        let size = g.a.isNegative ? g.a.negated : g.a
        if !size.isOne {
            let move = size.double > 1 ? "stretch vertically by a factor of \(size.plainText)" : "compress vertically by a factor of \(size.plainText)"
            moves.append(move)
            steps.add("|a| = \(size.plainText)", MathRow.text(move))
        }
        if !g.h.isZero {
            let move = g.h.isNegative ? "shift left \(g.h.negated.plainText)" : "shift right \(g.h.plainText)"
            moves.append(move)
            steps.add("h = \(g.h.plainText) moves the graph sideways (x − h inside means right h)", MathRow.text(move))
        }
        if !g.k.isZero {
            let move = g.k.isNegative ? "shift down \(g.k.negated.plainText)" : "shift up \(g.k.plainText)"
            moves.append(move)
            steps.add("k = \(g.k.plainText) outside moves it up or down", MathRow.text(move))
        }
        let answer = moves.isEmpty ? "No change" : sentence(moves, ", ")
        return MathSolution(problem: MathRow.text("\(g.name) = ") + g.e.row, steps: steps.steps, answer: MathRow.text(answer), answerText: answer,
                            notes: ["Parent: y = \(g.parent)"])
    }

    /// ["shift right 3", "shift up 2"] → "Shift right 3, shift up 2".
    private static func sentence(_ parts: [String], _ separator: String) -> String {
        let joined = parts.joined(separator: separator)
        return joined.prefix(1).uppercased() + joined.dropFirst()
    }

    /// "asymptotes of f(x) = (2x + 1)/(x − 3)", "holes of …", "asymptotes and holes of …".
    private static func asymptoteRequest(_ s: String) throws -> MathSolution? {
        guard let g = groups(#"^(?:the\s+)?((?:vertical\s+|horizontal\s+|slant\s+|oblique\s+)?asymptotes?(?:\s+and\s+holes?)?|holes?(?:\s+and\s+(?:the\s+)?asymptotes?)?)\s+(?:of\s+)?(?:the\s+graph\s+of\s+)?(.+)$"#, s),
              let f = definedFunction(g[1]) else { return nil }
        let v = f.v
        let top: MathExpr, bottom: MathExpr
        switch stripped(f.e) {
        case .fraction(let t, let b), .divide(let t, let b):
            top = t
            bottom = b
        default:
            return nil
        }
        guard var p = try? polynomial(top, variable: v), var q = try? polynomial(bottom, variable: v), q.degree >= 1 else { return nil }
        var steps = StepList()
        steps.add("Look at the top and bottom", MathRow.text("top: " + polyText(p, v) + ", bottom: " + polyText(q, v)))
        var holes: [(x: Num, y: Num)] = []
        for r in realRoots(of: q) where r.rational != nil && p.value(at: r).isZero {
            let factor = Poly(r.negated, .one)
            while q.degree >= 1, q.value(at: r).isZero, p.value(at: r).isZero,
                  let dq = try? polyDivide(q, by: factor), let dp = try? polyDivide(p, by: factor) {
                q = dq.quotient
                p = dp.quotient
            }
            let qr = q.value(at: r)
            if !qr.isZero {
                let y = try p.value(at: r).divided(by: qr)
                holes.append((r, y))
                steps.add("\(polyText(factor, v)) cancels from the top and bottom, so there is a hole at \(v) = \(r.plainText)",
                          MathRow.text("(\(polyText(p, v)))/(\(polyText(q, v))), hole at " + pointRow(r, y).plainText))
            }
        }
        let vertical = realRoots(of: q)
        var parts: [String] = []
        if !holes.isEmpty { parts.append("Hole at " + holes.map { pointRow($0.x, $0.y).plainText }.joined(separator: " and ")) }
        if vertical.isEmpty {
            steps.add("The bottom is never 0, so there is no vertical asymptote", MathRow.text("no vertical asymptote"))
        } else {
            let list = vertical.map { "\(v) = \($0.plainText)" }.joined(separator: " and ")
            steps.add("The bottom is 0 there (and the top isn't)", MathRow.text("vertical asymptote: " + list))
            parts.append("vertical asymptote " + list)
        }
        if q.degree == 0 {
            steps.add("Nothing is left on the bottom, so the graph is a line or curve with a gap", MathRow.text("no horizontal or slant asymptote"))
        } else if p.degree < q.degree {
            steps.add("The top's degree is smaller than the bottom's", MathRow.text("horizontal asymptote: y = 0"))
            parts.append("horizontal asymptote y = 0")
        } else if p.degree == q.degree {
            let ratio = try p.leading.divided(by: q.leading)
            steps.add("The degrees are equal, so divide the leading coefficients", MathRow.text("horizontal asymptote: y = \(ratio.plainText)"))
            parts.append("horizontal asymptote y = \(ratio.plainText)")
        } else if p.degree == q.degree + 1 {
            let division = try polyDivide(p, by: q)
            let line = polyText(division.quotient, v).replacingOccurrences(of: v, with: "x")
            steps.add("The top's degree is one more, so divide: the quotient is the slant asymptote", MathRow.text("slant asymptote: y = " + line))
            parts.append("slant asymptote y = " + line)
        } else {
            steps.add("The top's degree is more than one bigger, so there is no horizontal or slant asymptote", MathRow.text("none"))
        }
        let answer = parts.isEmpty ? "No asymptotes or holes" : sentence(parts, "; ")
        return MathSolution(problem: MathRow.text("\(f.name) = ") + f.e.row, steps: steps.steps, answer: MathRow.text(answer), answerText: answer)
    }

    /// "end behavior of f(x) = −2x³ + x".
    private static func endBehavior(_ s: String) -> MathSolution? {
        guard let g = groups(#"^(?:the\s+)?end\s+behaviou?r\s+(?:of\s+)?(?:the\s+graph\s+of\s+)?(.+)$"#, s),
              let f = definedFunction(g[0]), let p = try? polynomial(f.e, variable: f.v), p.degree >= 1 else { return nil }
        let v = f.v
        let call = f.name == "y" ? "y" : f.name
        let rightUp = !p.leading.isNegative
        let leftUp = p.degree % 2 == 0 ? rightUp : !rightUp
        let right = rightUp ? "∞" : "−∞"
        let left = leftUp ? "∞" : "−∞"
        var steps = StepList()
        let lead = Poly.term(p.leading, power: p.degree, variable: v)
        steps.add("For large \(v) the leading term \(lead.row.plainText) decides everything", lead.row)
        steps.add("Degree \(p.degree) is \(p.degree % 2 == 0 ? "even" : "odd") and the leading coefficient is \(p.leading.isNegative ? "negative" : "positive")",
                  MathRow.text("as \(v) → ∞, \(call) → \(right); as \(v) → −∞, \(call) → \(left)"))
        let answer = "As \(v) → ∞, \(call) → \(right); as \(v) → −∞, \(call) → \(left)"
        return MathSolution(problem: MathRow.text("\(f.name) = ") + f.e.row, steps: steps.steps, answer: MathRow.text(answer), answerText: answer)
    }

    /// "is f(x) = x⁴ − 3x² even, odd or neither".
    private static func evenOddRequest(_ s: String) throws -> MathSolution? {
        guard has(#"\beven\b"#, s), has(#"\bodd\b"#, s),
              let g = groups(#"^(?:is\s+|determine\s+(?:if|whether)\s+)?(?:the\s+function\s+)?(.+?)\s+(?:is\s+)?(?:an?\s+)?(?:even|odd)\b"#, s),
              let f = definedFunction(g[0]) else { return nil }
        let v = f.v
        let flippedE = replacing(f.e, part: .variable(v), with: .group(.negate(.variable(v))))
        var steps = StepList()
        var shown = flippedE.row
        if let p = try? polynomial(f.e, variable: v) {
            var flipped = p
            for k in 0...flipped.degree where k % 2 == 1 { flipped.c[k] = flipped.c[k].negated }
            shown = flipped.expression(v).row
        }
        steps.add("Replace \(v) with −\(v)", MathRow.text("f(−\(v)) = ") + shown)
        var even = true
        var odd = true
        for t in [0.7, 1.3, 2.1, 3.4] {
            guard let a = try? evaluate(substitute(f.e, variable: v, with: .approx(t))).double,
                  let b = try? evaluate(substitute(f.e, variable: v, with: .approx(-t))).double else { return nil }
            if abs(a - b) > 1e-9 * max(1, abs(a)) { even = false }
            if abs(a + b) > 1e-9 * max(1, abs(a)) { odd = false }
        }
        let answer: String
        if even {
            answer = "Even: f(−\(v)) = f(\(v))"
        } else if odd {
            answer = "Odd: f(−\(v)) = −f(\(v))"
        } else {
            answer = "Neither: f(−\(v)) is not f(\(v)) or −f(\(v))"
        }
        steps.add(even ? "It's the same as f(\(v))" : (odd ? "It's exactly −f(\(v))" : "It's neither f(\(v)) nor −f(\(v))"), MathRow.text(answer))
        return MathSolution(problem: MathRow.text("\(f.name) = ") + f.e.row, steps: steps.steps, answer: MathRow.text(answer), answerText: answer,
                            notes: even ? ["The graph is symmetric about the y-axis"] : (odd ? ["The graph is symmetric about the origin"] : []))
    }

    /// "is f(x) = x³ + 1 one-to-one": a polynomial is one-to-one when f′ never changes sign.
    private static func oneToOneRequest(_ s: String) throws -> MathSolution? {
        guard let g = groups(#"^(?:is\s+|determine\s+(?:if|whether)\s+)?(?:the\s+function\s+)?(.+?)\s+(?:is\s+)?(?:a\s+)?one[\s-]*to[\s-]*one(?:\s+function)?$"#, s),
              let f = definedFunction(g[0]), let p = try? polynomial(f.e, variable: f.v), p.degree >= 1 else { return nil }
        let v = f.v
        let slope = p.derivative
        var steps = StepList()
        steps.add("Use the slope: a one-to-one function only goes up or only goes down", MathRow.text("f′(\(v)) = " + polyText(slope, v)))
        let roots = realRoots(of: slope).map(\.double).sorted()
        var tests: [Double] = roots.isEmpty ? [0] : [roots[0] - 1, roots[roots.count - 1] + 1]
        for (l, r) in zip(roots, roots.dropFirst()) { tests.append((l + r) / 2) }
        let values = tests.map { slope.value(at: .approx($0)).double }
        let up = values.contains { $0 > 1e-12 }
        let down = values.contains { $0 < -1e-12 }
        let answer: String
        if up && down {
            var reason = "f′(\(v)) changes sign, so the graph turns around and fails the horizontal line test"
            if p.degree % 2 == 0, (1...p.degree).allSatisfy({ $0 % 2 == 0 || p.c[$0].isZero }) {
                reason += ": f(−1) = f(1) = \(p.value(at: .one).plainText)"
            }
            answer = "No: " + reason
        } else {
            answer = "Yes: f′(\(v)) never changes sign, so every horizontal line hits the graph at most once"
        }
        steps.add(up && down ? "f′ is positive in some places and negative in others" : "f′ is never negative (or never positive)", MathRow.text(answer))
        return MathSolution(problem: MathRow.text("\(f.name) = ") + f.e.row, steps: steps.steps, answer: MathRow.text(answer), answerText: answer)
    }

    /// "graph y = x² − 4": the intercepts and turning point, with a picture.
    private static func graphRequest(_ s: String) throws -> MathSolution? {
        guard let g = groups(#"^(?:graph|plot|sketch|draw)\s+(?:the\s+graph\s+of\s+)?(?:the\s+function\s+)?(.+)$"#, s),
              let f = definedFunction(g[0]) else { return nil }
        let v = f.v
        var marks: [Plot.Mark] = []
        var parts: [String] = []
        var steps = StepList()
        if let p = try? polynomial(f.e, variable: v), p.degree >= 1 {
            let roots = realRoots(of: p).sorted { $0.double < $1.double }
            if roots.isEmpty {
                steps.add("Set \(f.name) = 0: no real solutions", MathRow.text("no x-intercepts"))
            } else {
                let points = roots.map { pointRow($0, .zero).plainText }
                steps.add("x-intercepts: set \(f.name) = 0 and solve", MathRow.text(points.joined(separator: ", ")))
                parts.append("x-intercepts: " + points.joined(separator: ", "))
                marks += roots.map { Plot.Mark(x: $0.double, y: 0, label: pointRow($0, .zero).plainText) }
            }
            let c = p.value(at: .zero)
            steps.add("y-intercept: put \(v) = 0", MathRow.text(pointRow(.zero, c).plainText))
            parts.append("y-intercept: " + pointRow(.zero, c).plainText)
            marks.append(Plot.Mark(x: 0, y: c.double, label: pointRow(.zero, c).plainText))
            if p.degree == 2 {
                let h = try p.c[1].negated.divided(by: p.c[2].times(.integer(2)))
                let k = p.value(at: h)
                steps.add("Vertex: \(v) = −b/(2a) = \(h.plainText)", MathRow.text(pointRow(h, k).plainText))
                parts.append("vertex: " + pointRow(h, k).plainText)
                marks.append(Plot.Mark(x: h.double, y: k.double, label: pointRow(h, k).plainText))
            }
        } else if let c = try? evaluate(substitute(f.e, variable: v, with: .zero)) {
            steps.add("y-intercept: put \(v) = 0", MathRow.text(pointRow(.zero, c).plainText))
            parts.append("y-intercept: " + pointRow(.zero, c).plainText)
            marks.append(Plot.Mark(x: 0, y: c.double, label: pointRow(.zero, c).plainText))
        }
        let xsMarked = marks.map(\.x)
        let low = min((xsMarked.min() ?? 0) - 2, -5)
        let high = max((xsMarked.max() ?? 0) + 2, 5)
        var xs: [Double] = []
        var ys: [Double] = []
        for i in 0...80 {
            let x = low + (high - low) * Double(i) / 80
            xs.append(x)
            ys.append((try? evaluate(substitute(f.e, variable: v, with: .approx(x))).double) ?? .nan)
        }
        let answer = parts.isEmpty ? "Graph of \(f.name)" : parts.joined(separator: "; ")
        return MathSolution(problem: MathRow.text("\(f.name) = ") + f.e.row, steps: steps.steps, answer: MathRow.text(answer), answerText: answer,
                            plot: Plot(xs: xs, ys: ys, marks: marks))
    }
}

// MARK: - Trigonometry: exact values in degrees and radians, sec/csc/cot, inverse trig, identities, equations on an interval, triangles, polar points

extension MathSolver {

    fileprivate static func trigRequest(_ s: String) throws -> MathSolution? {
        if let found = try trigValue(s) { return found }
        if let found = try inverseTrig(s) { return found }
        if let found = try trigIdentity(s) { return found }
        if let found = try trigEquation(s) { return found }
        if let found = try triangleRequest(s) { return found }
        if let found = try polarPoint(s) { return found }
        return nil
    }

    /// k·√s
    private typealias RootTerm = (Rational, Int)

    private static func rootTerm(_ n: Int) -> RootTerm? {
        if n == 0 { return (Rational(0), 1) }
        guard let root = simplifiedRoot(n) else { return nil }
        return (Rational(root.outside), root.inside)
    }

    /// (a√p)/(b√q) = (a/(bq))·√(pq), simplified; nil when the bottom is 0.
    private static func rootQuotient(_ top: RootTerm, _ bottom: RootTerm) -> RootTerm? {
        guard bottom.0.numerator != 0 else { return nil }
        if top.0.numerator == 0 { return (Rational(0), 1) }
        guard let root = rootTerm(top.1 * bottom.1),
              let k = try? Num.exact(top.0).times(.exact(root.0)).divided(by: Num.exact(bottom.0).times(.integer(bottom.1))),
              let r = k.rational else { return nil }
        return (r, root.1)
    }

    private static func rootText(_ t: RootTerm) -> String { surdTermText(t.0, t.1, imaginary: false) }

    private static func rootValue(_ t: RootTerm) -> Double { t.0.doubleValue * Double(t.1).squareRoot() }

    /// 1/2, √2/2 for 0.7071…, or a decimal.
    private static func surdGuess(_ n: Num) -> String {
        if n.rational != nil { return n.plainText }
        let d = n.double
        if let q = snappedRational(d * d), q.numerator > 0, q.denominator <= 100,
           let t = rootQuotient((Rational(d < 0 ? -1 : 1), q.numerator), (Rational(1), q.denominator)) {
            return rootText(t)
        }
        return NumberFormat.display(d)
    }

    /// −64 − 1.4e−14i from √3 written as a decimal → −64.
    private static func tidyPart(_ n: Num, size: Double) -> Num {
        guard case .approx(let d) = n else { return n }
        if abs(d) < 1e-9 * max(1, size) { return .zero }
        if let r = snappedRational(d), r.denominator <= 12 { return .exact(r) }
        return n
    }

    /// The value of an expression with sin, cos and tan in radians.
    private static func radianValue(_ e: MathExpr, _ v: String, _ x: Double) -> Double? {
        let parts = e.children.map { radianValue($0, v, x) }
        if parts.contains(where: { $0 == nil }) { return nil }
        let a = parts.first.flatMap { $0 } ?? 0
        let b = parts.count > 1 ? parts[1] ?? 0 : 0
        switch e {
        case .number(let n): return n.double
        case .scaledFraction(let p, let q): return Double(p) / Double(q)
        case .variable(let name): return name == v ? x : nil
        case .constant(let c): return c == "π" ? Double.pi : exp(1.0)
        case .add: return a + b
        case .subtract: return a - b
        case .multiply: return a * b
        case .divide, .fraction: return a / b
        case .power: return pow(a, b)
        case .root: return a.squareRoot()
        case .negate: return -a
        case .group: return a
        case .plusMinus: return nil
        case .function(let name, _):
            switch name {
            case "sin": return sin(a)
            case "cos": return cos(a)
            case "tan": return tan(a)
            case "ln": return log(a)
            case "abs": return abs(a)
            case "root_3": return cbrt(a)
            default: return nil
            }
        }
    }

    /// "150°" → 150, "5π/6" → 150, "2π" → 360; nil for anything else.
    private static func exactDegrees(_ text: String) -> Rational? {
        if has(#"°|\bdeg"#, text) {
            return plainNumber(replacingMatches(of: #"\s*(?:°|degrees?|deg)\s*"#, in: text, with: ""))?.rational
        }
        guard text.contains("π"), let e = try? MathParser.parse(text), e.variables.isEmpty,
              let ratio = try? evaluate(replacing(e, part: .constant("π"), with: .number(.one))), let r = ratio.rational,
              let value = radianValue(e, "", 0), abs(value - r.doubleValue * .pi) < 1e-9 * max(1, abs(value)) else { return nil }
        return Num.exact(r).times(.integer(180)).rational
    }

    /// An angle in degrees: "360°", "2π", or a plain number taken as radians.
    private static func degreesValue(_ text: String) -> Double? {
        if let d = exactDegrees(text) { return d.doubleValue }
        guard !has(#"°|\bdeg"#, text), let e = try? MathParser.parse(text), e.variables.isEmpty, let value = radianValue(e, "", 0) else { return nil }
        return value * 180 / .pi
    }

    private static func degreeText(_ d: Int) -> String { Num.integer(d).plainText + "°" }

    /// "sin(150°)", "cos(5π/6)", "sec(π/3)", "csc(7π/4)": exact values from the unit circle.
    private static func trigValue(_ s: String) throws -> MathSolution? {
        guard let g = groups(#"^(sin|cos|tan|sec|csc|cot)\s*\(\s*([^()]+?)\s*\)\s*[?.]?$"#, s) else { return nil }
        let name = g[0], written = g[1]
        let radians = written.contains("π")
        guard radians || has(#"°|\bdeg"#, written) || ["sec", "csc", "cot"].contains(name),
              !has(#"[a-z]"#, replacingMatches(of: #"deg(?:rees?)?"#, in: written, with: "")),
              let degrees = exactDegrees(written) ?? plainNumber(written)?.rational else { return nil }
        let problem = MathRow.text("\(name)(\(written))")
        var steps = StepList()
        guard let d = Num.exact(degrees).integer, let unit = exactCosSin(d) else {
            let r = degrees.doubleValue * .pi / 180
            let base = name == "sin" || name == "csc" ? sin(r) : (name == "cos" || name == "sec" ? cos(r) : sin(r) / cos(r))
            let value = ["sec", "csc", "cot"].contains(name) ? 1 / base : base
            guard value.isFinite, abs(value) < 1e12 else { throw CalcError.domain("\(name) isn't defined at \(Num.exact(degrees).plainText)°") }
            let shown = NumberFormat.display(value)
            steps.add("\(Num.exact(degrees).plainText)° isn't a multiple of 30° or 45°, so work it out as a decimal", MathRow.text("\(name)(\(written)) ≈ \(shown)"))
            return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(shown), answerText: shown, value: value)
        }
        if radians { steps.add("Change to degrees: multiply by 180°/π", MathRow.text("\(written) = \(degreeText(d))")) }
        let m = ((d % 360) + 360) % 360
        if m % 90 == 0 {
            steps.add("\(degreeText(d)) is on an axis", MathRow.text("the point (\(rootText(unit.cos)), \(rootText(unit.sin)))"))
        } else {
            let quadrant = m / 90 + 1
            let reference = [m, 180 - m, m - 180, 360 - m][quadrant - 1]
            steps.add("\(degreeText(d)) is in quadrant \(["I", "II", "III", "IV"][quadrant - 1]), \(reference)° from the x-axis",
                      MathRow.text("reference angle \(reference)°"))
            steps.add("On the unit circle that point is (cos, sin), with the signs of quadrant \(["I", "II", "III", "IV"][quadrant - 1])",
                      MathRow.text("(\(rootText(unit.cos)), \(rootText(unit.sin)))"))
        }
        let one: RootTerm = (Rational(1), 1)
        let value: RootTerm?
        let rule: String
        switch name {
        case "sin":
            value = unit.sin
            rule = "sin is the y-coordinate"
        case "cos":
            value = unit.cos
            rule = "cos is the x-coordinate"
        case "tan":
            value = rootQuotient(unit.sin, unit.cos)
            rule = "tan = sin/cos"
        case "cot":
            value = rootQuotient(unit.cos, unit.sin)
            rule = "cot = cos/sin"
        case "sec":
            value = rootQuotient(one, unit.cos)
            rule = "sec = 1/cos"
        default:
            value = rootQuotient(one, unit.sin)
            rule = "csc = 1/sin"
        }
        guard let v = value else {
            throw CalcError.domain("\(name)(\(written)) isn't defined: \(name == "tan" || name == "sec" ? "cos" : "sin") is 0 there")
        }
        let answer = rootText(v)
        steps.add(rule + (name.count == 3 && !["sin", "cos"].contains(name) ? ", with any root moved out of the bottom" : ""),
                  MathRow.text("\(name)(\(written)) = \(answer)"))
        return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(answer), answerText: answer,
                            notes: v.1 == 1 ? [] : ["≈ " + NumberFormat.display(rootValue(v))], value: rootValue(v),
                            number: v.1 == 1 ? .exact(v.0) : nil)
    }

    /// "arcsin(√3/2)", "arctan(−1)", "cos(arcsin(3/5))".
    private static func inverseTrig(_ s: String) throws -> MathSolution? {
        let arc = #"(?:arc(sin|cos|tan)|(sin|cos|tan)\s*⁻¹|a(sin|cos|tan))"#
        if let g = groups(#"^(sin|cos|tan|sec|csc|cot)\s*\(\s*"# + arc + #"\s*\(\s*([^()]+?)\s*\)\s*\)\s*[?.]?$"#, s) {
            return try trigOfInverse(g[0], g[1] + g[2] + g[3], g[4])
        }
        guard let g = groups("^" + arc + #"\s*\(\s*([^()]+?)\s*\)\s*[?.]?$"#, s) else { return nil }
        let name = g[0] + g[1] + g[2]
        let written = g[3]
        guard let x = plainNumber(written) else { return nil }
        let d = x.double
        if name != "tan" && abs(d) > 1 { throw CalcError.domain("arc\(name) only takes numbers from −1 to 1") }
        let angle = (name == "sin" ? asin(d) : (name == "cos" ? acos(d) : atan(d))) * 180 / .pi
        let range = name == "cos" ? "from 0 to π" : "from −π/2 to π/2"
        let problem = MathRow.text("arc\(name)(\(written))")
        var steps = StepList()
        let rounded = angle.rounded()
        if abs(angle - rounded) < 1e-7, let whole = Int(exactly: rounded), let q = Rational(whole, 180), q.denominator <= 12 {
            let answer = radianText(whole)
            steps.add("arc\(name) gives the angle \(range) whose \(name) is \(written)", MathRow.text("\(name)(\(answer)) = \(written)"))
            steps.add("So the angle is \(answer), which is \(angleText(angle))", MathRow.text("arc\(name)(\(written)) = \(answer)"))
            return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(answer), answerText: answer,
                                notes: ["= " + angleText(angle)], value: angle * .pi / 180)
        }
        let value = angle * .pi / 180
        let shown = NumberFormat.display(value)
        steps.add("arc\(name) gives the angle \(range) whose \(name) is \(written). It isn't a standard angle, so work it out in radians",
                  MathRow.text("arc\(name)(\(written)) ≈ \(shown)"))
        return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(shown), answerText: shown,
                            notes: ["≈ " + angleText(angle)], value: value)
    }

    /// cos(arcsin(3/5)) from a right triangle with opposite 3 and hypotenuse 5.
    private static func trigOfInverse(_ outer: String, _ inner: String, _ written: String) throws -> MathSolution? {
        guard let x = plainNumber(written), let r = x.rational, abs(r.numerator) < 30000, r.denominator < 30000 else { return nil }
        let p = r.numerator, q = r.denominator
        if inner != "tan" && abs(p) > q { throw CalcError.domain("arc\(inner) only takes numbers from −1 to 1") }
        func squared(_ k: Int) -> String { k < 0 ? "(\(Num.integer(k).plainText))²" : "\(k)²" }
        let opposite: RootTerm, adjacent: RootTerm, hypotenuse: RootTerm
        let given: (String, String)
        let missing: String
        let third: String
        switch inner {
        case "sin":
            guard let a = rootTerm(q * q - p * p) else { return nil }
            opposite = (Rational(p), 1)
            adjacent = a
            hypotenuse = (Rational(q), 1)
            given = ("opposite", "hypotenuse")
            missing = "adjacent"
            third = "√(\(squared(q)) − \(squared(p)))"
        case "cos":
            guard let o = rootTerm(q * q - p * p) else { return nil }
            opposite = o
            adjacent = (Rational(p), 1)
            hypotenuse = (Rational(q), 1)
            given = ("adjacent", "hypotenuse")
            missing = "opposite"
            third = "√(\(squared(q)) − \(squared(p)))"
        default:
            guard let h = rootTerm(q * q + p * p) else { return nil }
            opposite = (Rational(p), 1)
            adjacent = (Rational(q), 1)
            hypotenuse = h
            given = ("opposite", "adjacent")
            missing = "hypotenuse"
            third = "√(\(squared(p)) + \(squared(q)))"
        }
        let sides: [String: RootTerm] = ["opposite": opposite, "adjacent": adjacent, "hypotenuse": hypotenuse]
        let ratios: [String: (String, String)] = ["sin": ("opposite", "hypotenuse"), "cos": ("adjacent", "hypotenuse"), "tan": ("opposite", "adjacent"),
                                                  "csc": ("hypotenuse", "opposite"), "sec": ("hypotenuse", "adjacent"), "cot": ("adjacent", "opposite")]
        guard let ratio = ratios[outer], let top = sides[ratio.0], let bottom = sides[ratio.1] else { return nil }
        guard let value = rootQuotient(top, bottom) else { throw CalcError.domain("\(outer) isn't defined there: the \(ratio.1) side is 0") }
        var steps = StepList()
        steps.add("Let θ = arc\(inner)(\(written)), so \(inner) θ = \(written) = \(given.0)/\(given.1) in a right triangle",
                  MathRow.text("\(given.0) = \(rootText(sides[given.0]!)), \(given.1) = \(rootText(sides[given.1]!))"))
        steps.add("Pythagoras gives the third side", MathRow.text("\(missing) = \(third) = \(rootText(sides[missing]!))"))
        let answer = rootText(value)
        steps.add("\(outer) θ = \(ratio.0)/\(ratio.1)", MathRow.text("\(outer)(arc\(inner)(\(written))) = \(answer)"))
        return MathSolution(problem: MathRow.text("\(outer)(arc\(inner)(\(written)))"), steps: steps.steps, answer: MathRow.text(answer), answerText: answer,
                            value: rootValue(value), number: value.1 == 1 ? .exact(value.0) : nil)
    }

    /// sin²(x) → (sin(x))², sec(x) → (1/cos(x)), and tan(x) → (sin(x)/cos(x)) too unless keepTan.
    private static func sinCosText(_ text: String, keepTan: Bool) -> String {
        var t = replacingMatches(of: #"(?<![a-z])(sin|cos|tan|sec|csc|cot)\s*\^\s*(\d)\s*\(([^()]*)\)"#, in: text, with: "($1($3))^$2")
        t = replacingMatches(of: #"(?<![a-z])(sin|cos|tan|sec|csc|cot)\s*([²³])\s*\(([^()]*)\)"#, in: t, with: "($1($3))$2")
        t = replacingMatches(of: #"(?<![a-z])sec\s*\(([^()]*)\)"#, in: t, with: "(1/cos($1))")
        t = replacingMatches(of: #"(?<![a-z])csc\s*\(([^()]*)\)"#, in: t, with: "(1/sin($1))")
        t = replacingMatches(of: #"(?<![a-z])cot\s*\(([^()]*)\)"#, in: t, with: "(cos($1)/sin($1))")
        if !keepTan { t = replacingMatches(of: #"(?<![a-z])tan\s*\(([^()]*)\)"#, in: t, with: "(sin($1)/cos($1))") }
        return t
    }

    /// Simple answers an identity can simplify to.
    private static let trigForms: [(String, (Double) -> Double)] = [
        ("0", { _ in 0 }), ("1", { _ in 1 }), ("−1", { _ in -1 }), ("2", { _ in 2 }),
        ("sin(x)", { sin($0) }), ("cos(x)", { cos($0) }), ("tan(x)", { tan($0) }), ("cot(x)", { 1 / tan($0) }),
        ("sec(x)", { 1 / cos($0) }), ("csc(x)", { 1 / sin($0) }),
        ("−sin(x)", { -sin($0) }), ("−cos(x)", { -cos($0) }), ("−tan(x)", { -tan($0) }), ("−cot(x)", { -1 / tan($0) }),
        ("sin²(x)", { sin($0) * sin($0) }), ("cos²(x)", { cos($0) * cos($0) }), ("tan²(x)", { tan($0) * tan($0) }),
        ("sec²(x)", { 1 / (cos($0) * cos($0)) }), ("csc²(x)", { 1 / (sin($0) * sin($0)) }), ("cot²(x)", { 1 / (tan($0) * tan($0)) }),
        ("sin(2x)", { sin(2 * $0) }), ("cos(2x)", { cos(2 * $0) }), ("2sin(x)", { 2 * sin($0) }), ("2cos(x)", { 2 * cos($0) }),
        ("1 + sin(x)", { 1 + sin($0) }), ("1 − sin(x)", { 1 - sin($0) }), ("1 + cos(x)", { 1 + cos($0) }), ("1 − cos(x)", { 1 - cos($0) }),
        ("sin(x)cos(x)", { sin($0) * cos($0) }), ("sec(x)csc(x)", { 1 / (sin($0) * cos($0)) }),
        ("2sec(x)", { 2 / cos($0) }), ("2csc(x)", { 2 / sin($0) }), ("2sec²(x)", { 2 / (cos($0) * cos($0)) }), ("2csc²(x)", { 2 / (sin($0) * sin($0)) }),
    ]

    private static let samplePoints = [0.37, 0.81, 1.23, 2.05, 2.71, 3.9, 4.6, 5.3]

    private static func sameFunction(_ e: MathExpr, _ v: String, _ f: (Double) -> Double) -> Bool {
        var checked = 0
        for t in samplePoints {
            guard let a = radianValue(e, v, t), a.isFinite, abs(a) < 1e8 else { continue }
            let b = f(t)
            guard b.isFinite else { continue }
            if abs(a - b) > 1e-9 * max(1, abs(a)) { return false }
            checked += 1
        }
        return checked >= 4
    }

    private static func simplestForm(_ e: MathExpr, _ v: String) -> String? {
        trigForms.first { sameFunction(e, v, $0.1) }.map { $0.0.replacingOccurrences(of: "x", with: v) }
    }

    private static func pythagoreanHint(_ text: String, _ v: String) -> String? {
        let t = text.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "-", with: "−")
        let hint: String?
        if t.contains("1−cos²") {
            hint = "1 − cos²(x) = sin²(x)"
        } else if t.contains("1−sin²") {
            hint = "1 − sin²(x) = cos²(x)"
        } else if t.contains("sec²") && t.contains("tan²") {
            hint = "1 + tan²(x) = sec²(x)"
        } else if t.contains("csc²") && t.contains("cot²") {
            hint = "1 + cot²(x) = csc²(x)"
        } else if t.contains("²") {
            hint = "sin²(x) + cos²(x) = 1"
        } else {
            hint = nil
        }
        return hint?.replacingOccurrences(of: "(x)", with: "(\(v))")
    }

    /// "simplify (1 − cos²(x))/sin(x)", "prove sin(x)tan(x) + cos(x) = sec(x)".
    private static func trigIdentity(_ s: String) throws -> MathSolution? {
        guard let g = groups(#"^(simplify|prove|verify|show(?:\s+that)?)\s+(?:that\s+)?(.+?)\s*[?.]?$"#, s),
              has(#"(?<![a-z])(?:sin|cos|tan|sec|csc|cot)\b"#, g[1]) else { return nil }
        let body = g[1]
        let sides = body.components(separatedBy: "=").map { $0.trimmingCharacters(in: .whitespaces) }
        guard sides.count <= 2 else { return nil }
        var parsed: [MathExpr] = []
        for side in sides {
            guard let e = try? MathParser.parse(sinCosText(side, keepTan: false)) else { return nil }
            parsed.append(e)
        }
        let names = parsed.reduce(Set<String>()) { $0.union($1.variables) }
        guard names.count == 1, let v = names.first else { return nil }
        let hint = pythagoreanHint(body, v)
        let rewritten = has(#"(?<![a-z])(?:tan|sec|csc|cot)\b"#, sides[0])
        var steps = StepList()
        if sides.count == 1 {
            guard g[0] == "simplify", let form = simplestForm(parsed[0], v) else { return nil }
            if rewritten { steps.add("Write everything with sin and cos", parsed[0].row) }
            if let hint = hint { steps.add("Use the identity " + hint, MathRow.text(hint)) }
            steps.add("Cancel and simplify", MathRow.text(form))
            return MathSolution(problem: MathRow.text(sides[0]), steps: steps.steps, answer: MathRow.text(form), answerText: form)
        }
        guard g[0] != "simplify" else { return nil }
        let problem = MathRow.text("\(sides[0]) = \(sides[1])")
        var tried = 0
        for t in samplePoints {
            guard let a = radianValue(parsed[0], v, t), let b = radianValue(parsed[1], v, t),
                  a.isFinite, b.isFinite, abs(a) < 1e8, abs(b) < 1e8 else { continue }
            if abs(a - b) > 1e-9 * max(1, abs(a)) {
                let answer = "Not an identity: at \(v) = \(NumberFormat.display(t)) the left side is \(NumberFormat.display(a)) and the right side is \(NumberFormat.display(b))"
                steps.add("Try a value of \(v) in both sides", MathRow.text(answer))
                return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(answer), answerText: answer)
            }
            tried += 1
        }
        guard tried >= 4 else { return nil }
        steps.add("Start with the left side and write it with sin and cos", parsed[0].row)
        if let form = simplestForm(parsed[0], v) {
            steps.add("Combine into one fraction and use " + (hint ?? "sin²(\(v)) + cos²(\(v)) = 1"), MathRow.text("\(sides[0]) = \(form)"))
            if form.replacingOccurrences(of: " ", with: "") != sides[1].replacingOccurrences(of: " ", with: "") {
                steps.add("That matches the right side", MathRow.text("\(form) = \(sides[1])"))
            }
        } else {
            steps.add("Simplify both sides: they agree for every \(v) where they're defined", MathRow.text("\(sides[0]) = \(sides[1])"))
        }
        let answer = "Proved: \(sides[0]) = \(sides[1]) is an identity"
        return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(answer), answerText: answer)
    }

    /// "solve 2sin(x) = 1 on [0, 2π)", "solve tan(x) = √3 on [0°, 360°)", "general solution of sin(x) = 1/2".
    private static func trigEquation(_ s: String) throws -> MathSolution? {
        var equation = ""
        var low = 0.0, high = 360.0
        var closedLow = true, closedHigh = false
        var inDegrees = false
        var general = false
        var intervalText = "[0, 2π)"
        if let g = groups(#"^(?:solve\s+)?(.+?=.+?)\s*,?\s+(?:on|in|over|for)\s+(?:the\s+)?(?:interval\s+)?([\[(])\s*([^,]+?)\s*,\s*([^,]+?)\s*([\])])\s*[?.]?$"#, s) {
            equation = g[0]
            guard var a = degreesValue(g[2]), var b = degreesValue(g[3]) else { return nil }
            inDegrees = (g[2] + g[3]).contains("°")
            if !inDegrees, !(g[2] + g[3]).contains("π"), let pa = plainNumber(g[2])?.double, let pb = plainNumber(g[3])?.double, pb >= 90 {
                a = pa
                b = pb
                inDegrees = true
            }
            guard b > a, b - a <= 1440 else { return nil }
            low = a
            high = b
            closedLow = g[1] == "["
            closedHigh = g[4] == "]"
            intervalText = "\(g[1])\(g[2]), \(g[3])\(g[4])"
        } else if let g = groups(#"^(?:find\s+)?(?:the\s+)?general\s+solutions?\s+(?:of|to|for)\s+(?:the\s+equation\s+)?(.+?=.+?)\s*[?.]?$"#, s) {
            equation = g[0]
            general = true
        } else {
            return nil
        }
        guard has(#"(?<![a-z])(?:sin|cos|tan|sec|csc|cot)\b"#, equation), !equation.contains("°") else { return nil }
        let halves = sinCosText(equation, keepTan: true).components(separatedBy: "=")
        guard halves.count == 2, let l = try? MathParser.parse(halves[0]), let r = try? MathParser.parse(halves[1]) else { return nil }
        let e = MathExpr.subtract(l, .group(r))
        guard e.variables.count == 1, let v = e.variables.first else { return nil }
        var kinds = Set<String>()
        func collect(_ x: MathExpr) {
            if case .function(let name, let inside) = x { kinds.insert(inside == .variable(v) ? name : "other") }
            x.children.forEach(collect)
        }
        collect(e)
        let period = kinds == ["tan"] ? 180.0 : 360.0
        if general { high = period }
        func f(_ degrees: Double) -> Double? {
            guard let y = radianValue(e, v, degrees * .pi / 180), y.isFinite else { return nil }
            return y
        }
        var roots: [Double] = []
        var previous: (Double, Double)? = nil
        var d = low
        while d <= high + 1e-9 {
            if let y = f(d) {
                if abs(y) < 1e-9 {
                    roots.append(d)
                } else if let p = previous, abs(p.1) >= 1e-9, (p.1 < 0) != (y < 0) {
                    var a = p.0, b = d, fa = p.1
                    for _ in 0..<60 {
                        let m = (a + b) / 2
                        guard let fm = f(m) else { break }
                        if (fm < 0) == (fa < 0) {
                            a = m
                            fa = fm
                        } else {
                            b = m
                        }
                    }
                    // A sign change across a gap like tan at 90° isn't a solution.
                    if let fm = f((a + b) / 2), abs(fm) < 1e-7 { roots.append((a + b) / 2) }
                }
                previous = (d, y)
            } else {
                previous = nil
            }
            d += 0.25
        }
        roots = roots.filter { (closedLow || abs($0 - low) > 1e-6) && ((closedHigh && !general) || abs($0 - high) > 1e-6) }.sorted()
        var unique: [Double] = []
        for x in roots where unique.last.map({ abs($0 - x) > 1e-6 }) ?? true { unique.append(x) }
        guard unique.count <= 24 else { return nil }
        func exactAngle(_ degrees: Double) -> String? {
            let w = degrees.rounded()
            guard abs(degrees - w) < 1e-6, let whole = Int(exactly: w) else { return nil }
            if inDegrees { return degreeText(whole) }
            guard let q = Rational(whole, 180), q.denominator <= 12 else { return nil }
            return radianText(whole)
        }
        func angleWords(_ degrees: Double) -> String {
            exactAngle(degrees) ?? (inDegrees ? angleText(degrees) : NumberFormat.display(degrees * .pi / 180))
        }
        func named(_ degrees: Double) -> String { (exactAngle(degrees) == nil ? "\(v) ≈ " : "\(v) = ") + angleWords(degrees) }
        let span = general ? "in one turn" : "on \(intervalText)"
        var steps = StepList()
        if kinds.count == 1, let k = kinds.first, k != "other" {
            let u = replacing(e, part: .function(k, .variable(v)), with: .variable("u"))
            if u.variables == ["u"], let p = try? polynomial(u, variable: "u"), p.degree >= 1 {
                steps.add("Let u = \(k)(\(v))", MathRow.text(polyText(p, "u") + " = 0"))
                let us = realRoots(of: p)
                steps.add(us.isEmpty ? "There's no real u" : "Solve for u",
                          MathRow.text(us.isEmpty ? "no solution" : us.map { "u = " + surdGuess($0) }.joined(separator: " or ")))
                for value in us {
                    let uText = surdGuess(value)
                    if k != "tan" && abs(value.double) > 1 + 1e-12 {
                        steps.add("\(k)(\(v)) = \(uText) can't happen: \(k) stays between −1 and 1", MathRow.text("no angle"))
                        continue
                    }
                    let matching = unique.filter { x in
                        let t = x * .pi / 180
                        return abs((k == "sin" ? sin(t) : (k == "cos" ? cos(t) : tan(t))) - value.double) < 1e-6
                    }
                    steps.add("\(k)(\(v)) = \(uText) \(span)", MathRow.text(matching.isEmpty ? "no angle here" : matching.map(named).joined(separator: " or ")))
                }
            }
        }
        if steps.steps.isEmpty {
            steps.add("Find where the two sides are equal \(span)", MathRow.text(unique.isEmpty ? "none" : unique.map(named).joined(separator: " or ")))
        }
        let answer: String
        var notes: [String] = []
        if unique.isEmpty {
            answer = general ? "No solution" : "No solution on \(intervalText)"
        } else if general {
            let turn = inDegrees ? (period == 180 ? "180°k" : "360°k") : (period == 180 ? "πk" : "2πk")
            answer = unique.map { x -> String in
                let a = angleWords(x)
                return (exactAngle(x) == nil ? "\(v) ≈ " : "\(v) = ") + (a == "0" || a == "0°" ? turn : "\(a) + \(turn)")
            }.joined(separator: " or ")
            steps.add("The pattern repeats every \(inDegrees ? (period == 180 ? "180°" : "360°") : (period == 180 ? "π" : "2π")), so add any whole number of turns",
                      MathRow.text(answer))
            notes.append("k is any integer")
        } else {
            answer = unique.map(named).joined(separator: " or ")
        }
        return MathSolution(problem: MathRow.text(equation + (general ? "" : " on " + intervalText)), steps: steps.steps,
                            answer: MathRow.text(answer), answerText: answer, notes: notes)
    }

    /// Law of sines and cosines: "in triangle ABC, A = 30°, B = 45° and a = 10. find b", "sides 7, 8 and 9: the largest angle".
    private static func triangleRequest(_ s: String) throws -> MathSolution? {
        guard has(#"\btriangle\b"#, s) else { return nil }
        var sides: [String: Num] = [:]
        var angles: [String: Int] = [:]
        for g in allGroups(#"\b([abc])\s*=\s*(\d+(?:\.\d+)?)\s*(°|degrees?)?"#, s) {
            guard let n = plainNumber(g[1]) else { continue }
            if g[2].isEmpty {
                sides[g[0]] = n
            } else if let w = n.integer {
                angles[g[0]] = w
            }
        }
        if let g = groups(#"\bsides?\s+(?:of\s+)?(?:lengths?\s+)?(\d+(?:\.\d+)?)\s*,\s*(\d+(?:\.\d+)?)\s*,?\s*(?:and\s+)?(\d+(?:\.\d+)?)"#, s) {
            for (letter, text) in zip(["a", "b", "c"], g) { sides[letter] = plainNumber(text) }
        }
        let letters = ["a", "b", "c"]
        let wantsLargest = has(#"\b(?:largest|biggest|greatest)\s+angle"#, s)
        let wantsSmallest = has(#"\b(?:smallest|least)\s+angle"#, s)
        let target = groups(#"\bfind\s+(?:the\s+)?(?:length\s+of\s+|measure\s+of\s+)?(?:side\s+|angle\s+)?([abc])\b"#, s)?[0]
        let wantsAngle = wantsLargest || wantsSmallest || has(#"\bfind\s+(?:the\s+)?(?:measure\s+of\s+)?angle\b"#, s)
        var steps = StepList()
        if wantsAngle {
            guard sides.count == 3 else { return nil }
            let t: String
            if wantsLargest {
                t = letters.max { sides[$0]!.double < sides[$1]!.double }!
            } else if wantsSmallest {
                t = letters.min { sides[$0]!.double < sides[$1]!.double }!
            } else if let given = target {
                t = given
            } else {
                return nil
            }
            let others = letters.filter { $0 != t }
            let p = sides[others[0]]!, q = sides[others[1]]!, o = sides[t]!
            let cosine = try p.times(p).plus(q.times(q)).minus(o.times(o)).divided(by: Num.integer(2).times(p).times(q))
            guard abs(cosine.double) < 1 else { throw CalcError.domain("Those sides can't make a triangle") }
            let angle = acos(cosine.double) * 180 / .pi
            let big = t.uppercased()
            if wantsLargest || wantsSmallest {
                steps.add("The \(wantsLargest ? "largest" : "smallest") angle is opposite the \(wantsLargest ? "longest" : "shortest") side, \(o.plainText)",
                          MathRow.text("find angle \(big)"))
            }
            steps.add("Law of cosines: cos \(big) = (\(others[0])² + \(others[1])² − \(t)²)/(2\(others[0])\(others[1]))",
                      MathRow.text("cos \(big) = (\(p.plainText)² + \(q.plainText)² − \(o.plainText)²)/(2 · \(p.plainText) · \(q.plainText)) = \(cosine.plainText)"))
            let whole = abs(angle - angle.rounded()) < 1e-7
            let answer = "\(big) \(whole ? "=" : "≈") \(angleText(angle))"
            steps.add("Undo cos", MathRow.text("\(big) = arccos(\(cosine.plainText)) \(whole ? "=" : "≈") \(angleText(angle))"))
            return MathSolution(problem: MathRow.text("Triangle with sides " + letters.map { sides[$0]!.plainText }.joined(separator: ", ")),
                                steps: steps.steps, answer: MathRow.text(answer), answerText: answer, value: angle)
        }
        guard let t = target, sides[t] == nil else { return nil }
        let others = letters.filter { $0 != t }
        let big = t.uppercased()
        if let included = angles[t], let p = sides[others[0]], let q = sides[others[1]] {
            let cosine: Num
            if let unit = exactCosSin(included), unit.cos.1 == 1 {
                cosine = .exact(unit.cos.0)
            } else {
                cosine = .approx(cos(Double(included) * .pi / 180))
            }
            let square = p.times(p).plus(q.times(q)).minus(Num.integer(2).times(p).times(q).times(cosine))
            guard square.double > 0 else { return nil }
            steps.add("Law of cosines: \(t)² = \(others[0])² + \(others[1])² − 2\(others[0])\(others[1]) cos \(big)",
                      MathRow.text("\(t)² = \(p.plainText)² + \(q.plainText)² − 2(\(p.plainText))(\(q.plainText)) cos \(included)°"))
            steps.add("cos \(included)° = \(cosine.plainText)", MathRow.text("\(t)² = \(square.plainText)"))
            let answer = "\(t) \(square.rational != nil ? "=" : "≈") \(rootForm(square).row.plainText)"
            steps.add("Take the square root", MathRow.text(answer))
            return MathSolution(problem: MathRow.text("Find side \(t)"), steps: steps.steps, answer: MathRow.text(answer), answerText: answer,
                                value: square.double.squareRoot())
        }
        var known = angles
        if known.count == 2, let missing = letters.first(where: { known[$0] == nil }) {
            let given = letters.compactMap { known[$0] }
            let third = 180 - given.reduce(0, +)
            guard third > 0 else { throw CalcError.domain("The angles of a triangle add to 180°") }
            known[missing] = third
            steps.add("The angles add to 180°", MathRow.text("\(missing.uppercased()) = 180° − " + given.map { "\($0)°" }.joined(separator: " − ") + " = \(third)°"))
        }
        guard let opposite = known[t], let pair = letters.first(where: { $0 != t && sides[$0] != nil && known[$0] != nil }),
              let side = sides[pair], let pairAngle = known[pair] else { return nil }
        steps.add("Law of sines: \(t)/sin \(big) = \(pair)/sin \(pair.uppercased())", MathRow.text("\(t) = \(side.plainText) · sin \(opposite)°/sin \(pairAngle)°"))
        let value = side.double * sin(Double(opposite) * .pi / 180) / sin(Double(pairAngle) * .pi / 180)
        let answer: String
        if let r = side.rational, let top = exactCosSin(opposite)?.sin, let bottom = exactCosSin(pairAngle)?.sin, let ratio = rootQuotient(top, bottom),
           let k = Num.exact(r).times(.exact(ratio.0)).rational {
            answer = "\(t) = \(rootText((k, ratio.1)))"
            steps.add("sin \(opposite)° = \(rootText(top)) and sin \(pairAngle)° = \(rootText(bottom))", MathRow.text(answer))
        } else {
            answer = "\(t) ≈ \(NumberFormat.display(value))"
            steps.add("Work it out", MathRow.text(answer))
        }
        return MathSolution(problem: MathRow.text("Find side \(t)"), steps: steps.steps, answer: MathRow.text(answer), answerText: answer, value: value)
    }

    /// "convert (1, √3) to polar coordinates", "convert polar (4, 5π/6) to rectangular".
    private static func polarPoint(_ s: String) throws -> MathSolution? {
        guard let g = groups(#"^convert\s+(?:the\s+)?(?:(polar|rectangular)\s+)?(?:point\s+|coordinates\s+)?\(\s*([^,()]+?)\s*,\s*([^()]+?)\s*\)\s+(?:from\s+\w+\s+)?to\s+(polar|rectangular|cartesian)\b"#, s) else { return nil }
        var steps = StepList()
        let problem = MathRow.text("(\(g[1]), \(g[2]))")
        if g[3] == "polar" {
            guard let ex = try? MathParser.parse(g[1]), let ey = try? MathParser.parse(g[2]), let x = surd(ex), let y = surd(ey),
                  x.a.isZero || x.b.isZero, y.a.isZero || y.b.isZero else { return nil }
            let x2 = x.a.times(x.a).plus(x.b.times(x.b).times(.integer(x.n)))
            let y2 = y.a.times(y.a).plus(y.b.times(y.b).times(.integer(y.n)))
            let r = rootForm(x2.plus(y2)).row.plainText
            let xd = x.a.double + x.b.double * Double(x.n).squareRoot()
            let yd = y.a.double + y.b.double * Double(y.n).squareRoot()
            guard xd != 0 || yd != 0 else { return nil }
            var angle = atan2(yd, xd) * 180 / .pi
            if angle < 0 { angle += 360 }
            let w = angle.rounded()
            let theta: String
            if abs(angle - w) < 1e-7, let whole = Int(exactly: w), let q = Rational(whole, 180), q.denominator <= 12 {
                theta = radianText(whole)
            } else {
                theta = NumberFormat.display(angle * .pi / 180)
            }
            steps.add("r = √(x² + y²)", MathRow.text("r = √(\(x2.plainText) + \(y2.plainText)) = \(r)"))
            steps.add("θ is the angle from the positive x-axis, with tan θ = y/x in the point's quadrant", MathRow.text("θ = \(theta) (\(angleText(angle)))"))
            let answer = "(\(r), \(theta))"
            return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(answer), answerText: answer, notes: ["r = \(r), θ = \(theta)"])
        }
        guard let r = plainNumber(g[1]), let degrees = degreesValue(g[2]) else { return nil }
        let answer: String
        if let rq = r.rational, let exact = exactDegrees(g[2]), let d = Num.exact(exact).integer, let unit = exactCosSin(d),
           let xk = Num.exact(rq).times(.exact(unit.cos.0)).rational, let yk = Num.exact(rq).times(.exact(unit.sin.0)).rational {
            let x = rootText((xk, unit.cos.1)), y = rootText((yk, unit.sin.1))
            steps.add("x = r cos θ", MathRow.text("x = \(g[1]) · (\(rootText(unit.cos))) = \(x)"))
            steps.add("y = r sin θ", MathRow.text("y = \(g[1]) · (\(rootText(unit.sin))) = \(y)"))
            answer = "(\(x), \(y))"
        } else {
            let t = degrees * .pi / 180
            answer = "(\(NumberFormat.display(r.double * cos(t))), \(NumberFormat.display(r.double * sin(t))))"
            steps.add("x = r cos θ and y = r sin θ", MathRow.text(answer))
        }
        return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(answer), answerText: answer)
    }
}

// MARK: - Precalculus: vectors, eliminating the parameter, the binomial theorem, proof by induction, limits

extension MathSolver {

    fileprivate static func precalcRequest(_ s: String) throws -> MathSolution? {
        if let found = try vectorRequest(s) { return found }
        if let found = try parameterRequest(s) { return found }
        if let found = try binomialRequest(s) { return found }
        if let found = try inductionRequest(s) { return found }
        if let found = try limitRequest(s) { return found }
        return nil
    }

    /// C(n, k); nil when it doesn't fit in a whole number.
    static func choose(_ n: Int, _ k: Int) -> Int? {
        guard k >= 0, n >= 0 else { return nil }
        if k > n { return 0 }
        var result = 1
        for i in 0..<min(k, n - k) {
            let (m, overflow) = result.multipliedReportingOverflow(by: n - i)
            guard !overflow else { return nil }
            result = m / (i + 1)
        }
        return result
    }

    private static func vectorText(_ parts: [String]) -> String { "⟨" + parts.joined(separator: ", ") + "⟩" }

    /// "dot product of <3, −2> and <4, 5>", "cross product of …", "magnitude of <3, −4>", "angle between …", "unit vector in the direction of <3, 4>".
    private static func vectorRequest(_ s: String) throws -> MathSolution? {
        let found = allGroups(#"[<⟨]\s*([^<>⟨⟩]+?)\s*[>⟩]"#, s)
        guard !found.isEmpty, found.count <= 2 else { return nil }
        var vectors: [[Num]] = []
        for g in found {
            let parts = g[0].components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            guard (2...3).contains(parts.count) else { return nil }
            var v: [Num] = []
            for p in parts {
                guard let n = plainNumber(p) else { return nil }
                v.append(n)
            }
            vectors.append(v)
        }
        let shown = vectors.map { vectorText($0.map(\.plainText)) }
        var steps = StepList()
        func squares(_ v: [Num]) -> Num { v.reduce(Num.zero) { $0.plus($1.times($1)) } }
        func squaresText(_ v: [Num]) -> String { v.map { factorText($0) + "²" }.joined(separator: " + ") }
        func sumText(_ terms: [Num]) -> String { terms.map(\.plainText).joined(separator: " + ").replacingOccurrences(of: "+ −", with: "− ") }
        if vectors.count == 2, vectors[0].count == vectors[1].count, has(#"\bdot\b|scalar\s+product|inner\s+product"#, s) {
            let products = zip(vectors[0], vectors[1]).map { $0.times($1) }
            let dot = products.reduce(Num.zero) { $0.plus($1) }
            let written = zip(vectors[0], vectors[1]).map { "\(factorText($0))(\(factorText($1)))" }.joined(separator: " + ")
            steps.add("Multiply matching parts and add", MathRow.text("\(written) = \(sumText(products)) = \(dot.plainText)"))
            return MathSolution(problem: MathRow.text("\(shown[0]) · \(shown[1])"), steps: steps.steps, answer: MathRow.text(dot.plainText),
                                answerText: dot.plainText, value: dot.double, number: dot)
        }
        if vectors.count == 2, vectors[0].count == 3, vectors[1].count == 3, has(#"\bcross\b|vector\s+product"#, s) {
            let a = vectors[0], b = vectors[1]
            let c = [a[1].times(b[2]).minus(a[2].times(b[1])), a[2].times(b[0]).minus(a[0].times(b[2])), a[0].times(b[1]).minus(a[1].times(b[0]))]
            func part(_ i: Int, _ j: Int) -> String { "\(factorText(a[i]))(\(factorText(b[j]))) − \(factorText(a[j]))(\(factorText(b[i])))" }
            steps.add("u × v = ⟨u₂v₃ − u₃v₂, u₃v₁ − u₁v₃, u₁v₂ − u₂v₁⟩", MathRow.text(vectorText([part(1, 2), part(2, 0), part(0, 1)])))
            let answer = vectorText(c.map(\.plainText))
            steps.add("Work out each part", MathRow.text(answer))
            return MathSolution(problem: MathRow.text("\(shown[0]) × \(shown[1])"), steps: steps.steps, answer: MathRow.text(answer), answerText: answer)
        }
        if vectors.count == 2, vectors[0].count == vectors[1].count, has(#"\bangle\b"#, s) {
            let u = vectors[0], w = vectors[1]
            let dot = zip(u, w).reduce(Num.zero) { $0.plus($1.0.times($1.1)) }
            let nu = squares(u), nw = squares(w)
            guard !nu.isZero, !nw.isZero else { throw CalcError.domain("The zero vector has no direction") }
            let cosine = dot.double / (nu.double * nw.double).squareRoot()
            let angle = acos(max(-1, min(1, cosine))) * 180 / .pi
            var cosText = NumberFormat.display(cosine)
            if let d = dot.rational, let p = nu.times(nw).integer, let root = rootTerm(p), let q = rootQuotient((d, 1), root) { cosText = rootText(q) }
            steps.add("cos θ = (u · v)/(|u||v|)",
                      MathRow.text("cos θ = \(dot.plainText)/(\(rootForm(nu).row.plainText) · \(rootForm(nw).row.plainText)) = \(cosText)"))
            let whole = abs(angle - angle.rounded()) < 1e-7
            var notes: [String] = []
            if whole, let degrees = Int(exactly: angle.rounded()), let q = Rational(degrees, 180), q.denominator <= 12 { notes.append("= " + radianText(degrees)) }
            let answer = (whole ? "θ = " : "θ ≈ ") + angleText(angle)
            steps.add("Undo cos", MathRow.text(answer))
            return MathSolution(problem: MathRow.text("Angle between \(shown[0]) and \(shown[1])"), steps: steps.steps, answer: MathRow.text(answer),
                                answerText: answer, notes: notes, value: angle)
        }
        guard vectors.count == 1 else { return nil }
        let v = vectors[0]
        let n = squares(v)
        let length = rootForm(n).row.plainText
        if has(#"\bunit\s+vector\b|\bnormali[sz]e\b"#, s) {
            guard !n.isZero else { throw CalcError.domain("The zero vector has no direction") }
            let parts: [String]
            if let i = n.integer, let root = rootTerm(i), v.allSatisfy({ $0.rational != nil }) {
                parts = v.map { rootQuotient(($0.rational!, 1), root).map(rootText) ?? "" }
            } else {
                parts = v.map { NumberFormat.display($0.double / n.double.squareRoot()) }
            }
            steps.add("Find the length", MathRow.text("|v| = √(\(squaresText(v))) = \(length)"))
            let answer = vectorText(parts)
            steps.add("Divide each part by the length", MathRow.text(answer))
            return MathSolution(problem: MathRow.text("Unit vector along \(shown[0])"), steps: steps.steps, answer: MathRow.text(answer), answerText: answer)
        }
        guard has(#"\b(?:magnitude|length|norm|size)\b"#, s) else { return nil }
        steps.add("|v| = √(sum of the squares of the parts)", MathRow.text("√(\(squaresText(v))) = √\(n.plainText)" + (length == "√\(n.plainText)" ? "" : " = \(length)")))
        return MathSolution(problem: MathRow.text("|\(shown[0])|"), steps: steps.steps, answer: MathRow.text(length), answerText: length,
                            value: n.double.squareRoot(), number: n.rational?.squareRoot.map(Num.exact))
    }

    /// "eliminate the parameter: x = t + 1, y = t²", "… x = 3cos(t), y = 3sin(t)".
    private static func parameterRequest(_ s: String) throws -> MathSolution? {
        guard let g = groups(#"^(?:eliminate\s+the\s+parameter|(?:write|convert)\s+(?:the\s+)?parametric\s+equations?\s+(?:as|to|in)\s+(?:an?\s+)?(?:rectangular|cartesian)(?:\s+(?:form|equation))?)\s*:?\s*(?:for\s+|in\s+)?x\s*=\s*(.+?)\s*(?:,|;|\band\b)\s*y\s*=\s*(.+?)$"#, s) else { return nil }
        let xText = g[0], yText = g[1]
        let problem = MathRow.text("x = \(xText), y = \(yText)")
        var steps = StepList()
        let trig = #"^(\d*)\s*(cos|sin)\s*\(?\s*([a-z])\s*\)?$"#
        if let cx = groups(trig, xText), let cy = groups(trig, yText), cx[1] != cy[1], cx[2] == cy[2] {
            let a = Int(cx[0]) ?? 1, b = Int(cy[0]) ?? 1, t = cx[2]
            steps.add("Get \(cx[1]) and \(cy[1]) on their own", MathRow.text("\(cx[1])(\(t)) = x/\(a), \(cy[1])(\(t)) = y/\(b)"))
            steps.add("Use sin²(\(t)) + cos²(\(t)) = 1", MathRow.text("(x/\(a))² + (y/\(b))² = 1"))
            let answer = a == b ? "x² + y² = \(a * a)" : "x²/\(a * a) + y²/\(b * b) = 1"
            steps.add(a == b ? "Multiply by \(a * a): a circle of radius \(a)" : "An ellipse", MathRow.text(answer))
            return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(answer), answerText: answer)
        }
        guard let ex = try? MathParser.parse(xText), let ey = try? MathParser.parse(yText), ex.variables.count == 1, let t = ex.variables.first,
              ey.variables.isSubset(of: [t]), let px = try? polynomial(ex, variable: t), px.degree == 1 else { return nil }
        let shifted = Poly(px.c[0].negated, .one).expression("x")
        let inverse: MathExpr = px.c[1].isOne ? shifted : .fraction(shifted, .number(px.c[1]))
        steps.add("Solve x = \(xText) for \(t)", MathRow.text("\(t) = ") + inverse.row)
        let result = replacing(ey, part: .variable(t), with: groupIfNeeded(inverse))
        steps.add("Put that into y = \(yText)", MathRow.text("y = ") + result.row)
        let answer = "y = " + result.row.plainText
        var notes: [String] = []
        if let py = try? polynomial(result, variable: "x"), py.degree >= 1, polyText(py, "x") != result.row.plainText {
            notes.append("Multiplied out: y = " + polyText(py, "x"))
        }
        return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(answer), answerText: answer, notes: notes)
    }

    /// "expand (x + 2)⁴ using the binomial theorem", "3rd term of (2x − 1)⁵", "coefficient of x³ in (x + 3)⁵".
    private static func binomialRequest(_ s: String) throws -> MathSolution? {
        let raised: [String: Int] = ["": 1, "²": 2, "³": 3, "⁴": 4, "⁵": 5, "⁶": 6, "⁷": 7, "⁸": 8, "⁹": 9]
        var powerText = ""
        var termNumber: Int? = nil
        var wanted: Int? = nil
        if let g = groups(#"^(?:expand\s+)?(.+?)\s+(?:using|with|by)\s+(?:the\s+)?binomial\s+(?:theorem|expansion|formula)$"#, s)
            ?? groups(#"^binomial\s+expansion\s+of\s+(.+)$"#, s) {
            powerText = g[0]
        } else if let g = groups(#"^(\d+)(?:st|nd|rd|th)\s+term\s+(?:of|in)\s+(?:the\s+expansion\s+of\s+)?(.+)$"#, s) {
            termNumber = Int(g[0])
            powerText = g[1]
        } else if let g = groups(#"^coefficient\s+of\s+[a-z]\s*(?:\^\s*(\d+)|([²³⁴⁵⁶⁷⁸⁹]?))\s+in\s+(?:the\s+expansion\s+of\s+)?(.+)$"#, s) {
            wanted = Int(g[0]) ?? raised[g[1]]
            powerText = g[2]
        } else {
            return nil
        }
        guard let e = try? MathParser.parse(powerText), case .power(let base, let exponent) = e,
              let n = (try? evaluate(exponent))?.integer, (1...12).contains(n) else { return nil }
        let inner = stripped(base)
        guard inner.variables.count == 1, let v = inner.variables.first, let p = try? polynomial(inner, variable: v), p.degree == 1,
              !p.c[0].isZero else { return nil }
        let first = Poly(.zero, p.c[1]).expression(v).row.plainText
        let second = p.c[0]
        func termText(_ k: Int) -> String {
            let a = n - k == 0 ? "" : "(\(first))" + (n - k == 1 ? "" : superscriptText(String(n - k)) ?? "^\(n - k)")
            let b = k == 0 ? "" : "(\(second.plainText))" + (k == 1 ? "" : superscriptText(String(k)) ?? "^\(k)")
            return "C(\(n), \(k))" + a + b
        }
        func coefficient(_ k: Int) throws -> Num {
            guard let c = choose(n, k) else { throw CalcError.overflow }
            return try Num.integer(c).times(p.c[1].raised(to: .integer(n - k))).times(second.raised(to: .integer(k)))
        }
        var steps = StepList()
        let rule = "Binomial theorem: (a + b)ⁿ = Σ C(n, k)·aⁿ⁻ᵏ·bᵏ with a = \(first), b = \(second.plainText), n = \(n)"
        let problem = e.row
        if let number = termNumber {
            let k = number - 1
            guard (0...n).contains(k) else { throw CalcError.domain("(\(first) + \(second.plainText))\(superscriptText(String(n)) ?? "^\(n)") has only \(n + 1) terms") }
            let term = Poly.term(try coefficient(k), power: n - k, variable: v).row.plainText
            steps.add(rule, MathRow.text("term \(number) has k = \(k)"))
            steps.add("Work it out", MathRow.text("\(termText(k)) = \(term)"))
            return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(term), answerText: term)
        }
        if let m = wanted {
            let k = n - m
            guard (0...n).contains(k) else {
                steps.add("No term has \(v) to that power", MathRow.text("0"))
                return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text("0"), answerText: "0", value: 0, number: .zero)
            }
            let c = try coefficient(k)
            steps.add(rule, MathRow.text("the \(v) power is n − k = \(m), so k = \(k)"))
            steps.add("Work out that term", MathRow.text("\(termText(k)) = " + Poly.term(c, power: m, variable: v).row.plainText))
            return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(c.plainText), answerText: c.plainText, value: c.double, number: c)
        }
        var list = [Num](repeating: .zero, count: n + 1)
        for k in 0...n { list[n - k] = try coefficient(k) }
        let result = Poly(coefficients: list)
        steps.add(rule, MathRow.text((0...n).map(termText).joined(separator: " + ")))
        let answer = polyText(result, v)
        steps.add("Work out each term", MathRow.text(answer))
        return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(answer), answerText: answer)
    }

    /// "prove by induction that 1 + 2 + ... + n = n(n + 1)/2".
    private static func inductionRequest(_ s: String) throws -> MathSolution? {
        guard has(#"\binduction\b"#, s),
              let g = groups(#"(?:\bthat\s+|:\s*)(.+?)\s*=\s*([^=]+?)\s*(?:,?\s*for\s+(?:all\s+|every\s+)?(?:n\s*(?:≥|>=)\s*1|positive\s+integers?\s*n?|natural\s+numbers?\s*n?|n))?$"#, s) else { return nil }
        let left = g[0], right = g[1]
        // The general term is the last thing added: "1 + 3 + 5 + ... + (2n − 1)".
        var pieces: [String] = []
        var depth = 0
        var current = ""
        for ch in left {
            if ch == "(" { depth += 1 }
            if ch == ")" { depth -= 1 }
            if ch == "+" && depth == 0 {
                pieces.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(ch)
            }
        }
        pieces.append(current.trimmingCharacters(in: .whitespaces))
        guard pieces.count >= 2, let term = try? MathParser.parse(pieces[pieces.count - 1]), term.variables == ["n"],
              let formula = try? MathParser.parse(right), formula.variables == ["n"] else { return nil }
        func at(_ e: MathExpr, _ k: Int) -> Num? { try? evaluate(substitute(e, variable: "n", with: .integer(k))) }
        func with(_ e: MathExpr, _ replacement: MathExpr) -> MathExpr { replacing(e, part: .variable("n"), with: replacement) }
        guard let t1 = at(term, 1), let f1 = at(formula, 1) else { return nil }
        var steps = StepList()
        let problem = MathRow.text("\(left) = \(right)")
        steps.add("Base case: n = 1", MathRow.text("left side = \(t1.plainText), right side = ") + with(formula, .number(.one)).row + MathRow.text(" = \(f1.plainText)"))
        guard t1 == f1 else {
            let answer = "False: it fails at n = 1 (\(t1.plainText) ≠ \(f1.plainText))"
            return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(answer), answerText: answer)
        }
        for k in 0...10 {
            guard let a = at(formula, k), let b = at(term, k + 1), let c = at(formula, k + 1), a.plus(b) == c else {
                let answer = "False: the inductive step fails, so this formula isn't right for every n"
                steps.add("Check the step from n = \(k) to n = \(k + 1)", MathRow.text(answer))
                return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(answer), answerText: answer)
            }
        }
        let k = MathExpr.variable("k")
        let next = MathExpr.group(.add(.variable("k"), .number(.one)))
        steps.add("Inductive step: assume it's true for n = k", MathRow.text(left.replacingOccurrences(of: "n", with: "k") + " = ") + with(formula, k).row)
        steps.add("Add the next term, the one for n = k + 1, to both sides", with(formula, k).row + MathRow.text(" + ") + with(term, next).row)
        var simplified = with(formula, next).row
        if let sum = try? polynomial(.add(with(formula, k), with(term, next)), variable: "k") {
            simplified = MathRow.text(polyText(sum, "k") + " = ") + simplified
        }
        steps.add("Simplify: it's the formula with n = k + 1", simplified)
        steps.add("True for n = 1, and each case gives the next, so it's true for every n ≥ 1", MathRow.text("∎"))
        let answer = "Proved: the base case n = 1 holds, and if we assume it for n = k, it holds for n = k + 1"
        return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(answer), answerText: answer)
    }

    private static func fractionParts(_ e: MathExpr) -> (MathExpr, MathExpr) {
        switch stripped(e) {
        case .fraction(let t, let b), .divide(let t, let b): return (t, b)
        default: return (e, .number(.one))
        }
    }

    /// "limit as x → 2 of (x² − 4)/(x − 2)", "lim x→∞ (3x² + 1)/(x² − 5)", "lim x→0 sin(x)/x", "lim x→0 (√(x + 4) − 2)/x".
    private static func limitRequest(_ s: String) throws -> MathSolution? {
        guard let g = groups(#"^(?:limit|lim)\s*(?:as\s+)?([a-z])\s*(?:→|->|approaches|goes\s+to|tends\s+to)\s*([−-]?\s*(?:∞|infinity|[\d./π√]+))\s*(?:,\s*|\s+of\s+|\s+)(.+)$"#, s) else { return nil }
        let v = g[0]
        let toText = g[1].replacingOccurrences(of: " ", with: "")
        let exprText = sinCosText(g[2], keepTan: true)
        guard let e = try? MathParser.parse(exprText), e.variables.isSubset(of: [v]) else { return nil }
        let problem = MathRow.text("lim \(v)→\(toText) ") + e.row
        var steps = StepList()
        func finish(_ answer: String, _ number: Num?) -> MathSolution {
            MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(answer), answerText: answer, value: number?.double, number: number)
        }
        let (top, bottom) = fractionParts(e)
        if toText.contains("∞") || toText.contains("infinity") {
            let negative = toText.hasPrefix("−") || toText.hasPrefix("-")
            guard let p = try? polynomial(top, variable: v), let q = try? polynomial(bottom, variable: v), !q.isZero else { return nil }
            if q.degree > 0 {
                let power = Poly.term(.one, power: max(p.degree, q.degree), variable: v).row.plainText
                steps.add("Divide the top and bottom by \(power), the highest power", MathRow.text("every term with a smaller power of \(v) goes to 0"))
            }
            if p.degree < q.degree {
                steps.add("The top's degree is smaller, so it shrinks to 0", MathRow.text("→ 0"))
                return finish("0", .zero)
            }
            if p.degree == q.degree {
                let r = try p.leading.divided(by: q.leading)
                steps.add("Only the leading terms are left", MathRow.text("\(p.leading.plainText)/\(q.leading.plainText) = \(r.plainText)"))
                return finish(r.plainText, r)
            }
            let sameSign = p.leading.isNegative == q.leading.isNegative
            let flips = negative && (p.degree - q.degree) % 2 == 1
            let answer = sameSign != flips ? "∞" : "−∞"
            steps.add("The top's degree is bigger, so it grows without bound", MathRow.text("→ \(answer)"))
            return finish(answer, nil)
        }
        guard let a = plainNumber(toText) else { return nil }
        let hasTrig = has(#"(?<![a-z])(?:sin|cos|tan)\b"#, exprText)
        if !hasTrig, let direct = try? evaluate(substitute(e, variable: v, with: a)) {
            steps.add("It's defined at \(v) = \(a.plainText), so substitute", substitute(e, variable: v, with: a).row + MathRow.text(" = \(direct.plainText)"))
            return finish(direct.plainText, direct)
        }
        if !hasTrig, var p = try? polynomial(top, variable: v), var q = try? polynomial(bottom, variable: v), q.value(at: a).isZero {
            let factor = Poly(a.negated, .one)
            if p.value(at: a).isZero {
                steps.add("Substituting \(v) = \(a.plainText) gives 0/0, so \(polyText(factor, v)) is a factor of the top and bottom",
                          MathRow.text("(\(polyText(p, v)))/(\(polyText(q, v)))"))
                while p.value(at: a).isZero && q.value(at: a).isZero && q.degree >= 1 {
                    p = try polyDivide(p, by: factor).quotient
                    q = try polyDivide(q, by: factor).quotient
                }
                let left = q.degree == 0 && q.c[0].isOne ? polyText(p, v) : "(\(polyText(p, v)))/(\(polyText(q, v)))"
                steps.add("Cancel \(polyText(factor, v))", MathRow.text(left))
            }
            if !q.value(at: a).isZero {
                let r = try p.value(at: a).divided(by: q.value(at: a))
                steps.add("Now substitute \(v) = \(a.plainText)", MathRow.text("= \(r.plainText)"))
                return finish(r.plainText, r)
            }
        }
        if case .subtract(let rootPart, let c) = stripped(top), case .root(let inside) = stripped(rootPart), c.variables.isEmpty,
           let u = try? polynomial(inside, variable: v), let k = try? evaluate(c), var q = try? polynomial(bottom, variable: v), q.value(at: a).isZero {
            var p = u.minus(Poly(k.times(k)))
            let conjugate = "√(\(polyText(u, v))) + \(k.plainText)"
            steps.add("Substituting gives 0/0. Multiply the top and bottom by the conjugate \(conjugate)",
                      MathRow.text("(\(polyText(p, v)))/((\(polyText(q, v)))(\(conjugate)))"))
            let factor = Poly(a.negated, .one)
            while p.value(at: a).isZero && q.value(at: a).isZero && q.degree >= 1 {
                p = try polyDivide(p, by: factor).quotient
                q = try polyDivide(q, by: factor).quotient
            }
            if !q.value(at: a).isZero, let root = u.value(at: a).rational?.squareRoot {
                let bottomValue = q.value(at: a).times(Num.exact(root).plus(k))
                let r = try p.value(at: a).divided(by: bottomValue)
                steps.add("Cancel \(polyText(factor, v)), then substitute \(v) = \(a.plainText)",
                          MathRow.text("\(p.value(at: a).plainText)/(\(q.value(at: a).plainText) · (\(root.plainText) + \(k.plainText))) = \(r.plainText)"))
                return finish(r.plainText, r)
            }
        }
        // Look at values on both sides.
        func near(_ h: Double) -> (Double, Double)? {
            guard let l = radianValue(e, v, a.double - h), let r = radianValue(e, v, a.double + h), l.isFinite, r.isFinite else { return nil }
            return (l, r)
        }
        guard let far = near(1e-3), let close = near(1e-5) else { return nil }
        let table = "\(v) = \(a.plainText) ± 0.001: \(NumberFormat.display(far.0)), \(NumberFormat.display(far.1)); \(v) = \(a.plainText) ± 0.00001: \(NumberFormat.display(close.0)), \(NumberFormat.display(close.1))"
        steps.add("Substituting \(v) = \(a.plainText) doesn't work directly, so look at values of \(v) close to \(a.plainText)", MathRow.text(table))
        if abs(close.0 - close.1) > 1e-4 * max(1, abs(close.0)) {
            let answer = abs(close.0) > 1e4 || abs(close.1) > 1e4 ? "Does not exist: it grows without bound" : "Does not exist: the left and right sides approach different values"
            steps.add("The two sides don't agree", MathRow.text(answer))
            return finish(answer, nil)
        }
        let middle = (close.0 + close.1) / 2
        if let r = snappedRational(middle), r.denominator <= 100 {
            if case .fraction(.function("sin", let inside), let below) = stripped(e), inside == below {
                steps.add("This is the standard limit sin(θ)/θ → 1 as θ → 0", MathRow.text("= 1"))
            } else {
                steps.add("Both sides approach \(Num.exact(r).plainText)", MathRow.text("= \(Num.exact(r).plainText)"))
            }
            return finish(Num.exact(r).plainText, .exact(r))
        }
        let answer = NumberFormat.display(middle)
        steps.add("Both sides approach about \(answer)", MathRow.text("≈ \(answer)"))
        return finish(answer, .approx(middle))
    }
}

// MARK: - Calculus beyond polynomials: product, quotient and chain rules, implicit derivatives, integrals, area, optimization, related rates, series, differential equations

extension MathSolver {

    fileprivate static func calculusRequest(_ s: String) throws -> MathSolution? {
        if let found = try symbolicDerivative(s) { return found }
        if let found = try implicitDerivative(s) { return found }
        if let found = try symbolicIntegral(s) { return found }
        if let found = try areaBetween(s) { return found }
        if let found = try optimization(s) { return found }
        if let found = try relatedRates(s) { return found }
        if let found = try seriesRequest(s) { return found }
        if let found = try differentialEquation(s) { return found }
        return nil
    }

    private static func isWhole(_ e: MathExpr, _ k: Int) -> Bool {
        if case .number(let n) = e, n.rational != nil, n.integer == k { return true }
        return false
    }

    private static func onlyNumbers(_ e: MathExpr) -> Bool {
        switch e {
        case .number, .scaledFraction: return true
        case .variable, .constant, .function, .root, .plusMinus: return false
        default: return e.children.allSatisfy(onlyNumbers)
        }
    }

    /// Light tidying for derivatives and integrals: 0 and 1 terms, double minus signs, numbers in front.
    private static func simplifiedCalculus(_ e: MathExpr) -> MathExpr {
        let e = e.withChildren(e.children.map(simplifiedCalculus))
        if !e.isValue, onlyNumbers(e), let n = try? evaluate(e), n.rational != nil { return .number(n) }
        switch e {
        case .group(let a):
            if case .group = a { return a }
            return a.precedence >= 6 ? a : e
        case .add(let a, let b):
            if isWhole(a, 0) { return b }
            if isWhole(b, 0) { return a }
            if case .negate(let inner) = b { return .subtract(a, inner) }
            if case .number(let n) = b, n.isNegative { return .subtract(a, .number(n.negated)) }
            return e
        case .subtract(let a, let b):
            if isWhole(b, 0) { return a }
            if isWhole(a, 0) { return simplifiedCalculus(.negate(b)) }
            if case .negate(let inner) = b { return .add(a, inner) }
            return e
        case .multiply(let a, let b, _):
            if isWhole(a, 0) || isWhole(b, 0) { return .number(.zero) }
            if isWhole(a, 1) { return b }
            if isWhole(b, 1) { return a }
            if isWhole(a, -1) { return simplifiedCalculus(.negate(b)) }
            if isWhole(b, -1) { return simplifiedCalculus(.negate(a)) }
            if case .negate(let inner) = a { return simplifiedCalculus(.negate(.multiply(inner, b, implicit: true))) }
            if case .negate(let inner) = b { return simplifiedCalculus(.negate(.multiply(a, inner, implicit: true))) }
            if case .number(let n) = b, n.isNegative { return simplifiedCalculus(.negate(.multiply(a, .number(n.negated), implicit: true))) }
            if case .number(let n) = a, n.isNegative { return simplifiedCalculus(.negate(.multiply(.number(n.negated), b, implicit: true))) }
            if case .number = b, !a.isValue { return simplifiedCalculus(.multiply(b, a, implicit: true)) }
            if case .number(let p) = a, case .multiply(.number(let q), let rest, _) = b {
                return simplifiedCalculus(.multiply(.number(p.times(q)), rest, implicit: true))
            }
            if case .fraction(let top, let bottom) = b, onlyNumbers(top), onlyNumbers(bottom), !a.isValue {
                return simplifiedCalculus(.fraction(.multiply(top, a, implicit: true), bottom))
            }
            return .multiply(a, b, implicit: true)
        case .negate(let a):
            if case .negate(let inner) = a { return inner }
            if case .number(let n) = a { return .number(n.negated) }
            return e
        case .fraction(let a, let b), .divide(let a, let b):
            if isWhole(b, 1) { return a }
            if isWhole(a, 0) { return .number(.zero) }
            if case .negate(let inner) = a { return simplifiedCalculus(.negate(.fraction(inner, b))) }
            if case .number(let n) = b, n.isNegative { return simplifiedCalculus(.negate(.fraction(a, .number(n.negated)))) }
            return .fraction(a, b)
        case .power(let a, let b):
            if isWhole(b, 1) { return a }
            if isWhole(b, 0) { return .number(.one) }
            return e
        default:
            return e
        }
    }

    /// The derivative, untidied; nil for anything not covered.
    private static func derivativeOf(_ e: MathExpr, _ v: String) -> MathExpr? {
        if !e.variables.contains(v) { return .number(.zero) }
        switch e {
        case .variable:
            return .number(.one)
        case .group(let a):
            return derivativeOf(a, v)
        case .negate(let a):
            return derivativeOf(a, v).map { .negate($0) }
        case .add(let a, let b), .subtract(let a, let b):
            guard let da = derivativeOf(a, v), let db = derivativeOf(b, v) else { return nil }
            if case .add = e { return .add(da, db) }
            return .subtract(da, db)
        case .multiply(let a, let b, _):
            if !a.variables.contains(v) { return derivativeOf(b, v).map { .multiply(a, $0, implicit: true) } }
            if !b.variables.contains(v) { return derivativeOf(a, v).map { .multiply(b, $0, implicit: true) } }
            guard let da = derivativeOf(a, v), let db = derivativeOf(b, v) else { return nil }
            return .add(.multiply(da, b, implicit: true), .multiply(a, db, implicit: true))
        case .fraction(let a, let b), .divide(let a, let b):
            if !b.variables.contains(v) { return derivativeOf(a, v).map { .fraction($0, b) } }
            guard let da = derivativeOf(a, v), let db = derivativeOf(b, v) else { return nil }
            let square = MathExpr.power(groupIfNeeded(b), .number(.integer(2)))
            if !a.variables.contains(v) { return .negate(.fraction(.multiply(a, db, implicit: true), square)) }
            return .fraction(.subtract(.multiply(da, b, implicit: true), .multiply(a, db, implicit: true)), square)
        case .power(let base, let exponent):
            if !exponent.variables.contains(v) {
                guard let n = try? evaluate(exponent), let db = derivativeOf(base, v) else { return nil }
                return .multiply(db, .multiply(.number(n), .power(base, .number(n.minus(.one))), implicit: true), implicit: true)
            }
            guard let du = derivativeOf(exponent, v) else { return nil }
            if base == .constant("e") { return .multiply(du, e, implicit: true) }
            if !base.variables.contains(v) { return .multiply(du, .multiply(e, .function("ln", base), implicit: true), implicit: true) }
            return nil
        case .root(let a):
            guard let da = derivativeOf(a, v) else { return nil }
            return .fraction(da, .multiply(.number(.integer(2)), .root(a), implicit: true))
        case .function(let name, let a):
            guard let da = derivativeOf(a, v) else { return nil }
            switch name {
            case "sin": return .multiply(da, .function("cos", a), implicit: true)
            case "cos": return .negate(.multiply(da, .function("sin", a), implicit: true))
            case "tan": return .fraction(da, .power(.function("cos", a), .number(.integer(2))))
            case "ln": return .fraction(da, a)
            case "log": return .fraction(da, .multiply(a, .function("ln", .number(.integer(10))), implicit: true))
            default: return nil
            }
        default:
            return nil
        }
    }

    /// "d/dx x²sin(x)", "derivative of (x² + 1)/(x − 1)", "d/dx e^(2x)", "d/dx ln(x² + 1)". Polynomials go the power-rule way.
    private static func symbolicDerivative(_ s: String) throws -> MathSolution? {
        guard let g = groups(#"^(?:d/d([a-z])\s*|derivative\s+of\s+|differentiate\s+)(.+?)(?:\s+with\s+respect\s+to\s+([a-z]))?$"#, s) else { return nil }
        let text = sinCosText(stripFunctionName(g[1]), keepTan: true)
        guard let e = try? MathParser.parse(text), e.variables.count <= 1 else { return nil }
        let v = !g[0].isEmpty ? g[0] : (!g[2].isEmpty ? g[2] : (e.variables.first ?? "x"))
        if (try? polynomial(e, variable: v)) != nil { return nil }
        var steps = StepList()
        let result: MathExpr
        let body = stripped(e)
        switch body {
        case .fraction(let top, let bottom), .divide(let top, let bottom):
            if let p = try? polynomial(top, variable: v), let q = try? polynomial(bottom, variable: v), q.degree >= 1,
               let pq = try? p.derivative.times(q), let qp = try? p.times(q.derivative) {
                steps.add("Quotient rule: (u/v)′ = (u′v − uv′)/v², with u = \(polyText(p, v)) and v = \(polyText(q, v))",
                          MathRow.text("((\(polyText(p.derivative, v)))(\(polyText(q, v))) − (\(polyText(p, v)))(\(polyText(q.derivative, v))))/(\(polyText(q, v)))²"))
                let top = pq.minus(qp)
                result = .fraction(top.expression(v), .power(groupIfNeeded(q.expression(v)), .number(.integer(2))))
                steps.add("Multiply out the top", result.row)
            } else {
                guard let d = derivativeOf(e, v) else { return nil }
                result = simplifiedCalculus(d)
                steps.add("Quotient rule: (u/v)′ = (u′v − uv′)/v², with u = \(top.row.plainText) and v = \(bottom.row.plainText)", result.row)
            }
        case .multiply(let a, let b, _) where a.variables.contains(v) && b.variables.contains(v):
            guard let d = derivativeOf(e, v), let da = derivativeOf(a, v), let db = derivativeOf(b, v) else { return nil }
            steps.add("Product rule: (uv)′ = u′v + uv′, with u = \(a.row.plainText) and v = \(b.row.plainText)",
                      MathRow.text("u′ = \(simplifiedCalculus(da).row.plainText), v′ = \(simplifiedCalculus(db).row.plainText)"))
            result = simplifiedCalculus(d)
            steps.add("Put them together", result.row)
        default:
            guard let d = derivativeOf(e, v) else { return nil }
            result = simplifiedCalculus(d)
            var inner: MathExpr? = nil
            switch body {
            case .function(_, let u), .power(.constant("e"), let u), .root(let u): inner = u
            case .power(let u, let k) where !k.variables.contains(v): inner = u
            default: break
            }
            if let u = inner, stripped(u) != .variable(v), let du = derivativeOf(u, v) {
                steps.add("Chain rule: the derivative of the outside, times the derivative of the inside (\(stripped(u).row.plainText))",
                          MathRow.text("inside′ = \(simplifiedCalculus(du).row.plainText)"))
                steps.add("Multiply", result.row)
            } else {
                steps.add("Differentiate each part", result.row)
            }
        }
        return MathSolution(problem: MathRow.text("d/d\(v) ") + e.row, steps: steps.steps, answer: result.row, answerText: result.row.plainText)
    }

    /// "find dy/dx if x² + y² = 25": differentiate both sides, then solve for dy/dx = −Fx/Fy.
    private static func implicitDerivative(_ s: String) throws -> MathSolution? {
        guard let g = groups(#"^(?:dy/dx|y′|y')\s+(?:if|for|when|given(?:\s+that)?|of|from)\s+(.+?)\s*=\s*([^=]+)$"#, s)
            ?? groups(#"^(?:use\s+)?implicit(?:ly)?\s+differentia(?:te|tion)\s+(?:to\s+find\s+dy/dx\s+)?(?:of\s+|for\s+)?(.+?)\s*=\s*([^=]+)$"#, s) else { return nil }
        guard let l = try? MathParser.parse(g[0]), let r = try? MathParser.parse(g[1]) else { return nil }
        let f = MathExpr.subtract(l, .group(r))
        guard f.variables == ["x", "y"], let fxRaw = derivativeOf(f, "x"), let fyRaw = derivativeOf(f, "y") else { return nil }
        var fx = simplifiedCalculus(fxRaw), fy = simplifiedCalculus(fyRaw)
        var steps = StepList()
        steps.add("Differentiate both sides with respect to x. y depends on x, so every y-term picks up a factor dy/dx",
                  MathRow.text("(\(fx.row.plainText)) + (\(fy.row.plainText))·dy/dx = 0"))
        var top = simplifiedCalculus(.negate(fx))
        if let px = try? mpoly(fx), let py = try? mpoly(fy) {
            let numbers = Array(px.terms.values) + Array(py.terms.values)
            if numbers.allSatisfy({ $0.integer != nil }) {
                let common = numbers.compactMap(\.integer).reduce(0) { Rational.gcd(abs($0), abs($1)) }
                if common > 1 {
                    let k = Num.exact(Rational(1, common)!)
                    fx = mpolyExpression(px.scaled(by: k), order: ["x", "y"])
                    fy = mpolyExpression(py.scaled(by: k), order: ["x", "y"])
                }
                top = mpolyExpression((try? mpoly(fx))?.negated ?? px.negated, order: ["x", "y"])
            }
        }
        let result = simplifiedCalculus(.fraction(top, fy))
        steps.add("Solve for dy/dx", MathRow.text("dy/dx = ") + result.row)
        let answer = "dy/dx = " + result.row.plainText
        return MathSolution(problem: MathRow.text("\(g[0]) = \(g[1])"), steps: steps.steps, answer: MathRow.text(answer), answerText: answer)
    }

    private static func linearParts(_ u: MathExpr, _ v: String) -> (a: Num, b: Num)? {
        guard u.variables == [v], let p = try? polynomial(u, variable: v), p.degree == 1 else { return nil }
        return (p.c[1], p.c[0])
    }

    /// An antiderivative, untidied; nil for anything not covered.
    private static func antiderivativeOf(_ e: MathExpr, _ v: String) -> MathExpr? {
        if !e.variables.contains(v) { return .multiply(e, .variable(v), implicit: true) }
        if let p = try? polynomial(e, variable: v), let a = try? p.antiderivative() { return a.expression(v) }
        switch e {
        case .group(let a):
            return antiderivativeOf(a, v)
        case .negate(let a):
            return antiderivativeOf(a, v).map { .negate($0) }
        case .add(let a, let b), .subtract(let a, let b):
            guard let fa = antiderivativeOf(a, v), let fb = antiderivativeOf(b, v) else { return nil }
            if case .add = e { return .add(fa, fb) }
            return .subtract(fa, fb)
        case .multiply(let a, let b, _):
            if !a.variables.contains(v) { return antiderivativeOf(b, v).map { .multiply(a, $0, implicit: true) } }
            if !b.variables.contains(v) { return antiderivativeOf(a, v).map { .multiply(b, $0, implicit: true) } }
            return byParts(a, b, v) ?? byParts(b, a, v)
        case .fraction(let top, let bottom), .divide(let top, let bottom):
            if !bottom.variables.contains(v) { return antiderivativeOf(top, v).map { .fraction($0, bottom) } }
            if !top.variables.contains(v), let l = linearParts(bottom, v) {
                return .fraction(.multiply(top, .function("ln", .function("abs", stripped(bottom))), implicit: true), .number(l.a))
            }
            return partialFractionIntegral(top, bottom, v)
        case .power(let base, let exponent):
            if base == .constant("e"), let l = linearParts(exponent, v) { return .fraction(e, .number(l.a)) }
            if !exponent.variables.contains(v), let l = linearParts(base, v), let n = try? evaluate(exponent) {
                if n == .integer(-1) { return .fraction(.function("ln", .function("abs", stripped(base))), .number(l.a)) }
                let m = n.plus(.one)
                return .fraction(.power(base, .number(m)), .number(l.a.times(m)))
            }
            return nil
        case .function(let name, let u):
            guard let l = linearParts(u, v) else { return nil }
            switch name {
            case "sin": return .negate(.fraction(.function("cos", u), .number(l.a)))
            case "cos": return .fraction(.function("sin", u), .number(l.a))
            case "ln" where l.a.isOne && l.b.isZero: return .subtract(.multiply(.variable(v), e, implicit: true), .variable(v))
            default: return nil
            }
        default:
            return nil
        }
    }

    /// ∫P·e^(ax+b), ∫P·sin(ax+b), ∫P·cos(ax+b) for a polynomial P, by parts over and over.
    private static func byParts(_ pe: MathExpr, _ f: MathExpr, _ v: String) -> MathExpr? {
        guard let p = try? polynomial(pe, variable: v), p.degree >= 1, p.degree <= 6 else { return nil }
        var list: [Poly] = []
        var d = p
        while !d.isZero {
            list.append(d)
            d = d.derivative
        }
        switch f {
        case .power(.constant("e"), let u):
            guard let l = linearParts(u, v) else { return nil }
            var total = Poly(coefficients: [.zero])
            var scale = Num.one
            for (k, d) in list.enumerated() {
                guard let next = try? scale.divided(by: l.a) else { return nil }
                scale = next
                total = k % 2 == 0 ? total.plus(d.scaled(by: scale)) : total.minus(d.scaled(by: scale))
            }
            return .multiply(groupIfNeeded(total.expression(v)), f, implicit: true)
        case .function(let name, let u) where name == "sin" || name == "cos":
            guard let l = linearParts(u, v) else { return nil }
            // The k-th antiderivative of sin is sin, −cos, −sin, cos, … over aᵏ; cos starts one step later.
            let cycle: [(Bool, Int)] = [(true, 1), (false, -1), (true, -1), (false, 1)]
            let offset = name == "sin" ? 0 : 3
            var sinPart = Poly(coefficients: [.zero]), cosPart = Poly(coefficients: [.zero])
            var scale = Num.one
            for (k, d) in list.enumerated() {
                guard let next = try? scale.divided(by: l.a) else { return nil }
                scale = next
                let (isSin, sign) = cycle[(k + 1 + offset) % 4]
                let part = d.scaled(by: scale.times(.integer(sign * (k % 2 == 0 ? 1 : -1))))
                if isSin { sinPart = sinPart.plus(part) } else { cosPart = cosPart.plus(part) }
            }
            var pieces: [MathExpr] = []
            if !sinPart.isZero { pieces.append(.multiply(groupIfNeeded(sinPart.expression(v)), .function("sin", u), implicit: true)) }
            if !cosPart.isZero { pieces.append(.multiply(groupIfNeeded(cosPart.expression(v)), .function("cos", u), implicit: true)) }
            guard let first = pieces.first else { return .number(.zero) }
            return pieces.dropFirst().reduce(first) { .add($0, $1) }
        default:
            return nil
        }
    }

    /// ∫P/Q when Q has distinct whole-number or fraction roots: Σ A ln|x − r| with A = P(r)/Q′(r).
    private static func partialFractionIntegral(_ top: MathExpr, _ bottom: MathExpr, _ v: String) -> MathExpr? {
        guard let p = try? polynomial(top, variable: v), let q = try? polynomial(bottom, variable: v), q.degree >= 1 else { return nil }
        var parts: [MathExpr] = []
        var remainder = p
        if p.degree >= q.degree {
            guard let division = try? polyDivide(p, by: q), let poly = try? division.quotient.antiderivative() else { return nil }
            if !division.quotient.isZero { parts.append(poly.expression(v)) }
            remainder = division.remainder
        }
        let roots = realRoots(of: q)
        guard roots.count == q.degree, roots.allSatisfy({ $0.rational != nil }) else { return nil }
        let slope = q.derivative
        for r in roots {
            guard let a = try? remainder.value(at: r).divided(by: slope.value(at: r)), let k = a.rational, !a.isZero else { continue }
            parts.append(coefficientTimes(k, .function("ln", .function("abs", Poly(r.negated, .one).expression(v)))))
        }
        guard let first = parts.first else { return .number(.zero) }
        return parts.dropFirst().reduce(first) { .add($0, $1) }
    }

    private static func boundValue(_ text: String) -> Double? {
        guard let e = try? MathParser.parse(text), e.variables.isEmpty else { return nil }
        return radianValue(e, "", 0)
    }

    /// 2, 1/6, 30π, or a decimal.
    private static func exactOrDecimal(_ d: Double) -> (String, Num?) {
        if let r = snappedRational(d), r.denominator <= 100 { return (Num.exact(r).plainText, .exact(r)) }
        if let r = snappedRational(d / .pi), r.denominator <= 12, r.numerator != 0 {
            let k = Num.exact(r)
            let text = r.denominator == 1 ? (k.isOne ? "π" : (r.numerator == -1 ? "−π" : "\(k.plainText)π")) : "\(r.numerator == 1 ? "" : (r.numerator == -1 ? "−" : Num.integer(r.numerator).plainText))π/\(r.denominator)"
            return (text, nil)
        }
        return (NumberFormat.display(d), .approx(d))
    }

    /// "∫ x e^x dx", "∫ 1/(x² − 1) dx", "integral of sin(x) from 0 to π", "∫ from 1 to e of 1/x dx". Polynomials go the power-rule way.
    private static func symbolicIntegral(_ s: String) throws -> MathSolution? {
        var integrand = "", v = "x"
        var lower: String? = nil, upper: String? = nil
        if let g = groups(#"^(?:∫|(?:definite\s+)?integral|integrate)\s*from\s+(.+?)\s+to\s+(.+?)\s+(?:of\s+)?(.+?)\s*d([a-z])$"#, s) {
            lower = g[0]
            upper = g[1]
            integrand = g[2]
            v = g[3]
        } else if let g = groups(#"^(?:∫|(?:definite\s+|indefinite\s+)?integral\s+of\s+|integrate\s+)\s*(.+?)(?:\s*d([a-z]))?(?:\s+from\s+(.+?)\s+to\s+(.+))?$"#, s) {
            integrand = g[0]
            if !g[1].isEmpty { v = g[1] }
            if !g[2].isEmpty { lower = g[2] }
            if !g[3].isEmpty { upper = g[3] }
        } else {
            return nil
        }
        guard let e = try? MathParser.parse(sinCosText(integrand, keepTan: true)), e.variables.isSubset(of: [v]) else { return nil }
        if (try? polynomial(e, variable: v)) != nil { return nil }
        guard let raw = antiderivativeOf(e, v) else { return nil }
        let F = simplifiedCalculus(raw)
        var steps = StepList()
        let body = stripped(e)
        var method = "Integrate each part with the basic rules"
        if case .multiply(let a, let b, _) = body, a.variables.contains(v), b.variables.contains(v) {
            let u = (try? polynomial(a, variable: v)) != nil ? a : b
            method = "Integration by parts, ∫u dv = uv − ∫v du, with u = \(u.row.plainText) (repeat until u′ is a number)"
        } else if case .fraction(let top, let bottom) = body, bottom.variables.contains(v), let q = try? polynomial(bottom, variable: v), q.degree >= 2 {
            let factors = realRoots(of: q).map { "(" + polyText(Poly($0.negated, .one), v) + ")" }.joined()
            steps.add("Factor the bottom and split into partial fractions", MathRow.text("\(top.row.plainText)/\(q.leading.isOne ? "" : q.leading.plainText)\(factors)"))
            method = "Each A/(\(v) − r) integrates to A ln|\(v) − r|"
        } else if case .fraction = body {
            method = "∫ 1/(a\(v) + b) d\(v) = ln|a\(v) + b|/a"
        }
        steps.add(method, F.row + MathRow.text(" + C"))
        let problem = MathRow.text("∫ ") + e.row + MathRow.text(" d\(v)")
        guard let lo = lower, let hi = upper else {
            let answer = F.row + MathRow.text(" + C")
            return MathSolution(problem: problem, steps: steps.steps, answer: answer, answerText: answer.plainText)
        }
        guard let a = boundValue(lo), let b = boundValue(hi), let fb = radianValue(F, v, b), let fa = radianValue(F, v, a), fb.isFinite, fa.isFinite else { return nil }
        let (text, number) = exactOrDecimal(fb - fa)
        steps.add("Put in the limits: F(\(hi)) − F(\(lo))", MathRow.text("\(NumberFormat.display(fb)) − \(NumberFormat.display(fa)) = \(text)"))
        return MathSolution(problem: problem + MathRow.text(" from \(lo) to \(hi)"), steps: steps.steps, answer: MathRow.text(text), answerText: text,
                            value: fb - fa, number: number)
    }

    /// "area between y = x² and y = x".
    private static func areaBetween(_ s: String) throws -> MathSolution? {
        guard let g = groups(#"^(?:the\s+)?area\s+(?:between|enclosed\s+by|bounded\s+by)\s+(?:the\s+curves\s+)?y\s*=\s*(.+?)\s+and\s+y\s*=\s*(.+?)(?:\s+from\s+x\s*=\s*(.+?)\s+to\s+x\s*=\s*(.+))?$"#, s),
              let ef = try? MathParser.parse(g[0]), let eg = try? MathParser.parse(g[1]),
              let f = try? polynomial(ef, variable: "x"), let h0 = try? polynomial(eg, variable: "x") else { return nil }
        let h = f.minus(h0)
        var cuts = realRoots(of: h).filter { $0.rational != nil }.sorted { $0.double < $1.double }
        if !g[2].isEmpty, let a = plainNumber(g[2]), let b = plainNumber(g[3]) {
            cuts = [a] + cuts.filter { $0.double > a.double && $0.double < b.double } + [b]
        }
        guard cuts.count >= 2, let big = try? h.antiderivative() else { return nil }
        var steps = StepList()
        steps.add("Where do they meet? Set \(g[0]) = \(g[1])", MathRow.text("x = " + cuts.map(\.plainText).joined(separator: ", x = ")))
        var total = Num.zero
        for (a, b) in zip(cuts, cuts.dropFirst()) {
            let piece = big.value(at: b).minus(big.value(at: a))
            let middle = (a.double + b.double) / 2
            let topIsF = h.value(at: .approx(middle)).double >= 0
            steps.add("From x = \(a.plainText) to x = \(b.plainText), y = \(topIsF ? g[0] : g[1]) is on top",
                      MathRow.text("∫ (\(polyText(topIsF ? h : h.negated, "x"))) dx = \((piece.isNegative ? piece.negated : piece).plainText)"))
            total = total.plus(piece.isNegative ? piece.negated : piece)
        }
        steps.add("Add the pieces", MathRow.text("Area = \(total.plainText)"))
        return MathSolution(problem: MathRow.text("Area between y = \(g[0]) and y = \(g[1])"), steps: steps.steps,
                            answer: MathRow.text(total.plainText), answerText: total.plainText, value: total.double, number: total)
    }

    /// "maximize A = x(100 − 2x)", "a rectangle has a perimeter of 40. what is its maximum area?"
    private static func optimization(_ s: String) throws -> MathSolution? {
        if let g = groups(#"^(maximi[sz]e|minimi[sz]e)\s+(?:[a-z]\s*=\s*)?(.+?)$"#, s) {
            return try extreme(of: g[1], findingMinimum: g[0].hasPrefix("min"))
        }
        guard has(#"\brectangle\b"#, s), has(#"\bmaximum\s+area\b|\bmaximi[sz]e\s+(?:the\s+)?area\b|\blargest\s+area\b"#, s),
              let g = groups(#"\bperimeter\s+(?:of\s+|is\s+)?(\d+(?:\.\d+)?)"#, s), let perimeter = plainNumber(g[0]) else { return nil }
        let half = try perimeter.divided(by: .integer(2))
        let side = try half.divided(by: .integer(2))
        let area = side.times(side)
        var steps = StepList()
        steps.add("Call the sides x and \(half.plainText) − x (half the perimeter)", MathRow.text("A = x(\(half.plainText) − x) = \(half.plainText)x − x²"))
        steps.add("A′ = \(half.plainText) − 2x = 0", MathRow.text("x = \(side.plainText)"))
        steps.add("A″ = −2 < 0, so that's a maximum: a \(side.plainText) by \(side.plainText) square", MathRow.text("A = \(side.plainText) × \(side.plainText) = \(area.plainText)"))
        let answer = "Maximum area = \(area.plainText)"
        return MathSolution(problem: MathRow.text("Rectangle with perimeter \(perimeter.plainText)"), steps: steps.steps, answer: MathRow.text(answer),
                            answerText: answer, notes: ["Sides \(side.plainText) by \(side.plainText)"], value: area.double, number: area)
    }

    /// A number times π when it is one: 30π.
    private static func piValue(_ e: MathExpr) -> String? {
        guard let k = try? evaluate(replacing(e, part: .constant("π"), with: .number(.one))), let r = k.rational else { return nil }
        if !mentionsPi(e) { return Num.exact(r).plainText }
        guard let value = radianValue(e, "", 0), abs(value - r.doubleValue * .pi) < 1e-9 * max(1, abs(value)) else { return nil }
        return r == Rational(1) ? "π" : (r == Rational(-1) ? "−π" : (r.isInteger ? "\(Num.exact(r).plainText)π" : "\(Num.exact(r).plainText)·π"))
    }

    /// "A = πr², dr/dt = 3. find dA/dt when r = 5", "the radius of a sphere grows at 2 cm/s. how fast is the volume changing when r = 3 cm?"
    private static func relatedRates(_ s: String) throws -> MathSolution? {
        var steps = StepList()
        if let g = groups(#"^([a-z])\s*=\s*(.+?)\s*[,;]\s*d([a-z])/dt\s*=\s*(.+?)\s*[.,;]\s*(?:find\s+)?d([a-z])/dt\s+(?:when|at)\s+([a-z])\s*=\s*(.+?)$"#, s),
           g[4] == g[0], g[5] == g[2], let formula = try? MathParser.parse(g[1]), let rate = plainNumber(g[3]), let at = plainNumber(g[6]),
           let raw = derivativeOf(formula, g[2]) {
            let d = simplifiedCalculus(raw)
            let q = g[0], r = g[2]
            steps.add("Differentiate with respect to t (chain rule)", MathRow.text("d\(q)/dt = ") + d.row + MathRow.text(" · d\(r)/dt"))
            let value = MathExpr.multiply(substitute(d, variable: r, with: at), .number(rate), implicit: false)
            guard let text = piValue(value) else { return nil }
            steps.add("Put in \(r) = \(at.plainText) and d\(r)/dt = \(rate.plainText)", MathRow.text("d\(q)/dt = \(text)"))
            let answer = "d\(q)/dt = \(text)"
            return MathSolution(problem: MathRow.text("\(q) = ") + formula.row, steps: steps.steps, answer: MathRow.text(answer), answerText: answer)
        }
        guard has(#"\bhow\s+fast\b|\brate\b"#, s),
              let rateGroups = groups(#"\b(grows|increases|expands|is\s+increasing|is\s+growing|changes|decreases|shrinks|is\s+decreasing|is\s+shrinking)\s+(?:at\s+)?(?:a\s+rate\s+of\s+)?(\d+(?:\.\d+)?)"#, s),
              let atGroups = groups(#"\bwhen\s+(?:the\s+)?(?:[rs]|radius|side|edge)\s*(?:=|is)\s*(\d+(?:\.\d+)?)"#, s),
              let speed = plainNumber(rateGroups[1]), let at = plainNumber(atGroups[0]) else { return nil }
        let rate = has(#"decreas|shrink"#, rateGroups[0]) ? speed.negated : speed
        // (formula text, coefficient, power, has π, letter)
        let shape: (String, Num, Int, Bool, String)
        if has(#"\bsphere|\bball|\bballoon"#, s) {
            shape = has(#"surface\s+area"#, s) ? ("S = 4πr²", .integer(4), 2, true, "S") : ("V = (4/3)πr³", .exact(Rational(4, 3)!), 3, true, "V")
        } else if has(#"\bcircle|\bripple|\bcircular"#, s) {
            shape = has(#"circumference"#, s) ? ("C = 2πr", .integer(2), 1, true, "C") : ("A = πr²", .one, 2, true, "A")
        } else if has(#"\bcube\b"#, s) {
            shape = has(#"surface\s+area"#, s) ? ("S = 6s²", .integer(6), 2, false, "S") : ("V = s³", .one, 3, false, "V")
        } else {
            return nil
        }
        let letter = shape.3 ? "r" : "s"
        let slope = shape.1.times(.integer(shape.2))
        let value = try slope.times(at.raised(to: .integer(shape.2 - 1))).times(rate)
        let text = shape.3 ? (value.isOne ? "π" : "\(value.plainText)π") : value.plainText
        let derivative = Poly.term(slope, power: shape.2 - 1, variable: letter).row.plainText
        steps.add("The formula", MathRow.text(shape.0))
        steps.add("Differentiate with respect to t (chain rule)", MathRow.text("d\(shape.4)/dt = \(derivative)\(shape.3 ? "π" : "") · d\(letter)/dt"))
        steps.add("Put in \(letter) = \(at.plainText) and d\(letter)/dt = \(rate.plainText)", MathRow.text("d\(shape.4)/dt = \(text)"))
        let answer = "d\(shape.4)/dt = \(text)"
        return MathSolution(problem: MathRow.text(shape.0), steps: steps.steps, answer: MathRow.text(answer), answerText: answer)
    }

    /// "Maclaurin series of e^x up to x⁴", "Taylor series of ln(x) at x = 1 up to degree 3".
    private static func seriesRequest(_ s: String) throws -> MathSolution? {
        guard let g = groups(#"^(maclaurin|taylor)\s+(?:series|polynomial|expansion)\s+(?:of|for)\s+(.+)$"#, s) else { return nil }
        let rest = g[1]
        let raised: [String: Int] = ["²": 2, "³": 3, "⁴": 4, "⁵": 5, "⁶": 6, "⁷": 7, "⁸": 8, "⁹": 9]
        guard let degreeGroups = groups(#"(?:up\s+to|to|through)\s+(?:the\s+)?(?:x\s*\^\s*(\d+)|x\s*([²³⁴⁵⁶⁷⁸⁹])|(?:degree|order)\s+(\d+)|(\d+)(?:st|nd|rd|th)\s+(?:degree|order))"#, rest),
              let n = Int(degreeGroups[0]) ?? raised[degreeGroups[1]] ?? Int(degreeGroups[2]) ?? Int(degreeGroups[3]), (1...8).contains(n),
              let fText = groups(#"^(.+?)(?:\s+(?:at|about|around|centered\s+at|up\s+to|to|through)\b.*)?$"#, rest)?[0] else { return nil }
        var center = Num.zero
        if let c = groups(#"\b(?:at|about|around|centered\s+at)\s+x\s*=\s*([^\s,]+)"#, rest), let a = plainNumber(c[0]) { center = a }
        guard g[0] == "taylor" || center.isZero,
              let f = try? MathParser.parse(sinCosText(fText, keepTan: true)), f.variables.count == 1, let v = f.variables.first else { return nil }
        var steps = StepList()
        var d = f
        var coefficients: [Rational] = []
        var values: [String] = []
        var factorial = 1
        for k in 0...n {
            if k > 0 { factorial *= k }
            guard let y = radianValue(d, v, center.double), y.isFinite, let r = snappedRational(y), r.denominator <= 1000,
                  let c = try? Num.exact(r).divided(by: .integer(factorial)), let cr = c.rational else { return nil }
            coefficients.append(cr)
            values.append("f\(String(repeating: "′", count: min(k, 3)))\(k > 3 ? "⁽\(k)⁾" : "")(\(center.plainText)) = \(Num.exact(r).plainText)")
            if k < n {
                guard let next = derivativeOf(d, v) else { return nil }
                d = simplifiedCalculus(next)
            }
        }
        let base = center.isZero ? v : "(" + polyText(Poly(center.negated, .one), v) + ")"
        var text = ""
        for (k, c) in coefficients.enumerated() where c.numerator != 0 {
            let size = abs(c.numerator)
            let power = k == 0 ? "" : (k == 1 ? base : base + (superscriptText(String(k)) ?? "^\(k)"))
            var term = k == 0 ? "\(size)" : (size == 1 ? power : "\(size)\(power)")
            if c.denominator != 1 { term += "/\(c.denominator)" }
            if text.isEmpty {
                text = (c.numerator < 0 ? "−" : "") + term
            } else {
                text += (c.numerator < 0 ? " − " : " + ") + term
            }
        }
        if text.isEmpty { text = "0" }
        steps.add("Work out the derivatives at \(v) = \(center.plainText)", MathRow.text(values.joined(separator: ", ")))
        steps.add("Each term is f⁽ᵏ⁾(\(center.plainText))/k! · \(base)ᵏ", MathRow.text(text))
        return MathSolution(problem: MathRow.text("\(g[0].capitalized) series of ") + f.row, steps: steps.steps, answer: MathRow.text(text), answerText: text)
    }

    /// "solve dy/dx = 2xy", "solve dy/dx + y = x", "solve dy/dx = 3x², y(0) = 2".
    private static func differentialEquation(_ s: String) throws -> MathSolution? {
        guard has(#"dy/dx|y′|y'"#, s), !has(#"\bif\b|\bfor\b"#, s),
              let g = groups(#"^(?:solve\s+)?(?:the\s+(?:differential\s+)?equation\s+)?(.+?=.+?)(?:\s*,\s*y\s*\(\s*([^)]+?)\s*\)\s*=\s*(.+))?$"#, s) else { return nil }
        let equation = g[0].replacingOccurrences(of: "dy/dx", with: "w").replacingOccurrences(of: "y′", with: "w").replacingOccurrences(of: "y'", with: "w")
        let halves = sinCosText(equation, keepTan: true).components(separatedBy: "=")
        guard halves.count == 2, let l = try? MathParser.parse(halves[0]), let r = try? MathParser.parse(halves[1]) else { return nil }
        let whole = MathExpr.subtract(l, .group(r))
        guard whole.variables.isSubset(of: ["w", "x", "y"]), whole.variables.contains("w"),
              let slope = derivativeOf(whole, "w"), slope.variables.isEmpty, let a = try? evaluate(simplifiedCalculus(slope)), !a.isZero else { return nil }
        let f = simplifiedCalculus(.negate(.fraction(replacing(whole, part: .variable("w"), with: .number(.zero)), .number(a))))
        func value(_ e: MathExpr, _ x: Double, _ y: Double) -> Double? { radianValue(substitute(e, variable: "y", with: .approx(y)), "x", x) }
        let xs = [0.6, 1.1, 1.7, 2.3]
        var linear = true, homogeneous = true
        var slopes: [Double] = []
        for x in xs {
            guard let f0 = value(f, x, 0), let f1 = value(f, x, 1), let f2 = value(f, x, 2) else { return nil }
            if abs(f2 - 2 * f1 + f0) > 1e-9 * max(1, abs(f2)) { linear = false }
            if abs(f0) > 1e-12 { homogeneous = false }
            slopes.append(f1 - f0)
        }
        let constantSlope = !slopes.contains { abs($0 - slopes[0]) > 1e-9 * max(1, abs(slopes[0])) }
        var steps = StepList()
        steps.add("Write it as dy/dx = f(x, y)", MathRow.text("dy/dx = ") + f.row)
        let multiplier: MathExpr
        let particular: MathExpr
        if !f.variables.contains("y") {
            guard let raw = antiderivativeOf(f, "x") else { return nil }
            multiplier = .number(.one)
            particular = simplifiedCalculus(raw)
            steps.add("There's no y on the right, so integrate both sides", MathRow.text("y = ") + particular.row + MathRow.text(" + C"))
        } else if linear && homogeneous {
            let p = simplifiedCalculus(replacing(f, part: .variable("y"), with: .number(.one)))
            steps.add("Separate the variables", MathRow.text("dy/y = ") + p.row + MathRow.text(" dx"))
            let ks = xs.compactMap { x in radianValue(p, "x", x).map { $0 * x } }
            if ks.count == xs.count, ks.allSatisfy({ abs($0 - ks[0]) < 1e-9 }), let k = snappedRational(ks[0]), k.isInteger {
                multiplier = k == Rational(1) ? .variable("x") : .power(.variable("x"), .number(.exact(k)))
                steps.add("Integrate: ln|y| = \(Num.exact(k).plainText)ln|x| + c, so y = C\(multiplier.row.plainText)", MathRow.text("y = C") + multiplier.row)
            } else {
                guard let raw = antiderivativeOf(p, "x") else { return nil }
                let exponent = simplifiedCalculus(raw)
                multiplier = .power(.constant("e"), exponent)
                steps.add("Integrate both sides, then undo ln", MathRow.text("ln|y| = ") + exponent.row + MathRow.text(" + c"))
            }
            particular = .number(.zero)
        } else if linear && constantSlope, let k = snappedRational(slopes[0]) {
            let p = Num.exact(k)
            let qExpr = simplifiedCalculus(replacing(f, part: .variable("y"), with: .number(.zero)))
            guard let q = try? polynomial(qExpr, variable: "x") else { return nil }
            var total = Poly(coefficients: [.zero])
            var d = q
            var scale = try Num.integer(-1).divided(by: p)
            while !d.isZero {
                total = total.plus(d.scaled(by: scale))
                scale = try scale.divided(by: p)
                d = d.derivative
            }
            particular = total.expression("x")
            multiplier = .power(.constant("e"), simplifiedCalculus(.multiply(.number(p), .variable("x"), implicit: true)))
            steps.add("It's linear: dy/dx − (\(p.plainText))y = \(polyText(q, "x")). Try a polynomial for one solution", MathRow.text("y = ") + particular.row)
            steps.add("Add every solution of dy/dx = (\(p.plainText))y", MathRow.text("C") + multiplier.row)
        } else {
            return nil
        }
        var result: MathExpr
        if !g[1].isEmpty {
            guard let x0 = plainNumber(g[1]), let y0 = plainNumber(g[2]), let m = radianValue(multiplier, "x", x0.double), m != 0,
                  let h = radianValue(particular, "x", x0.double) else { return nil }
            let c = (y0.double - h) / m
            let cNum: Num = snappedRational(c).map { Num.exact($0) } ?? .approx(c)
            steps.add("Use y(\(x0.plainText)) = \(y0.plainText) to find C", MathRow.text("C = \(cNum.plainText)"))
            result = simplifiedCalculus(.add(particular, .multiply(.number(cNum), multiplier, implicit: true)))
        } else {
            result = simplifiedCalculus(.add(particular, .multiply(.variable("C"), multiplier, implicit: true)))
        }
        let answer = "y = " + result.row.plainText
        steps.add(g[1].isEmpty ? "C is any constant" : "So", MathRow.text(answer))
        return MathSolution(problem: MathRow.text(g[0] + (g[1].isEmpty ? "" : ", y(\(g[1])) = \(g[2])")), steps: steps.steps,
                            answer: MathRow.text(answer), answerText: answer)
    }
}

// MARK: - Linear algebra: Gaussian elimination, Cramer's rule, span, independence, column and null space

extension MathSolver {

    fileprivate static func linearAlgebraRequest(_ s: String) throws -> MathSolution? {
        if let found = try methodSystem(s) { return found }
        return vectorSpaceQuestion(s)
    }

    /// "solve by Gaussian elimination: …", "Cramer's rule 2x + y = 3, …", "… using Cramer's rule".
    private static func methodSystem(_ s: String) throws -> MathSolution? {
        let method = #"(gauss(?:ian)?(?:[\s-]+jordan)?(?:\s+elimination)?|row\s+reduction|(?:an?\s+)?(?:augmented\s+)?matri(?:x|ces)|cramer['’]?s?\s+rule)"#
        let name: String, body: String
        if let g = groups(#"^(?:solve\s+)?(?:the\s+system\s+)?(?:(?:by|using|with)\s+|use\s+)?(?:the\s+)?"# + method
                          + #"\s*(?:to\s+solve)?\s*(?:the\s+system)?\s*:?\s*(.+=.+)$"#, s) {
            (name, body) = (g[0].lowercased(), g[1])
        } else if let g = groups(#"^(?:solve\s+)?(?:the\s+system\s+)?(.+=.+?)\s*,?\s+(?:by|using|with)\s+(?:the\s+)?"# + method + "$", s) {
            (name, body) = (g[1].lowercased(), g[0])
        } else { return nil }

        let parts = replacingMatches(of: #"\s*(?:,|;|\band\b)\s*"#, in: body, with: "\u{1}")
            .split(separator: "\u{1}").map(String.init).filter { $0.contains("=") }
        guard parts.count >= 2 else { return nil }
        var forms: [Linear] = []
        var shown: [MathRow] = []
        for part in parts {
            let sides = part.components(separatedBy: "=")
            guard sides.count == 2 else { throw CalcError.syntax("Write each equation like 2x + y = 5") }
            let left = try MathParser.parse(sides[0]), right = try MathParser.parse(sides[1])
            forms.append(try linear(left).plus(linear(right).scaled(by: Num.integer(-1))))
            shown.append(MathExpr.equationRow(left, right))
        }
        let names = Set(forms.flatMap { $0.terms.filter { !$0.value.isZero }.map(\.key) }).sorted()
        guard (2...4).contains(names.count) else { throw CalcError.syntax("Use two to four letters, like x, y and z") }
        let n = names.count
        let aug = NumMatrix(rows: forms.map { f in names.map { f.coefficient($0) } + [f.constant.negated] })
        let problem = shown.dropFirst().reduce(shown[0]) { $0 + MathRow.text(",   ") + $1 }

        func byRows(_ steps: inout StepList) -> String {
            steps.add("Augmented matrix: one row per equation, columns \(names.joined(separator: ", ")) | number", MathRow.text(aug.text))
            let r = reducedRows(aug, &steps, show: true)
            if let row = r.pivots.firstIndex(of: n) {
                steps.add("Row \(row + 1) says 0 = \(r.matrix.rows[row][n].plainText), which can't happen", MathRow.text("No solution"))
                return "No solution"
            }
            if r.pivots.count < n {
                let free = names.indices.filter { !r.pivots.contains($0) }
                let pieces = r.pivots.enumerated().map { row, p -> String in
                    let terms: [(Num, String?)] = [(r.matrix.rows[row][n], nil)] + free.map { (r.matrix.rows[row][$0].negated, names[$0]) }
                    return "\(names[p]) = \(linearExpression(terms).row.plainText)"
                }
                let freeText = free.map { names[$0] }.joined(separator: ", ")
                steps.add("No leading 1 for \(freeText), so \(free.count == 1 ? "it is" : "they are") free. Solve for the rest",
                          MathRow.text(pieces.joined(separator: ", ")))
                return "Infinitely many solutions: \(pieces.joined(separator: ", ")), \(freeText) any number"
            }
            let values = (0..<n).map { "\(names[$0]) = \(r.matrix.rows[$0][n].plainText)" }
            steps.add("Each row now reads letter = number", MathRow.text(values.joined(separator: ", ")))
            return values.joined(separator: ", ")
        }

        var steps = StepList()
        let answer: String
        if name.hasPrefix("cramer") {
            guard forms.count == n, n <= 3 else { throw CalcError.syntax("Cramer's rule needs as many equations as letters, up to three") }
            let a = NumMatrix(rows: aug.rows.map { Array($0.prefix(n)) })
            steps.add("D is the determinant of the coefficients, columns \(names.joined(separator: ", "))", MathRow.text(a.text))
            let d = determinantSteps(a, &steps)
            if d.isZero {
                steps.add("D = 0, so Cramer's rule can't give one answer. Row reduce instead", MathRow.text("D = 0"))
                answer = byRows(&steps)
            } else {
                var values: [String] = []
                for (i, v) in names.enumerated() {
                    let swapped = NumMatrix(rows: a.rows.enumerated().map { r, row in
                        var row = row
                        row[i] = aug.rows[r][n]
                        return row
                    })
                    let di = matrixDeterminantValue(swapped)
                    let value = try di.divided(by: d)
                    steps.add("D\(v): put the numbers in column \(i + 1) and take the determinant",
                              MathRow.text("det \(swapped.text) = \(di.plainText)"))
                    steps.add("\(v) = D\(v)/D", MathRow.text("\(v) = \(di.plainText)/\(factorText(d)) = \(value.plainText)"))
                    values.append("\(v) = \(value.plainText)")
                }
                answer = values.joined(separator: ", ")
            }
        } else {
            answer = byRows(&steps)
        }
        return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(answer), answerText: answer)
    }

    /// Vectors written (1, 2, 3), <1, 2, 3> or ⟨1, 2, 3⟩, in order. Nil if an entry isn't a number.
    private static func vectorsIn(_ text: String) -> [[Num]]? {
        guard let regex = try? NSRegularExpression(pattern: #"[(<⟨]([^()<>⟨⟩]*,[^()<>⟨⟩]*)[)>⟩]"#) else { return nil }
        var result: [[Num]] = []
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range(at: 1), in: text) else { return nil }
            var v: [Num] = []
            for piece in text[range].components(separatedBy: ",") {
                guard let k = plainNumber(piece.trimmingCharacters(in: .whitespaces)) else { return nil }
                v.append(k)
            }
            result.append(v)
        }
        return result.isEmpty ? nil : result
    }

    private static func tupleText(_ v: [Num]) -> String { "(" + v.map(\.plainText).joined(separator: ", ") + ")" }

    /// 2(1, 0, 1) − (0, 1, 1), skipping zero multiples.
    private static func comboText(_ c: [Num], _ vectors: [[Num]]) -> String {
        var text = ""
        for (k, v) in zip(c, vectors) where !k.isZero {
            let size = k.isNegative ? k.negated : k
            let term = (size.isOne ? "" : size.plainText) + tupleText(v)
            text += text.isEmpty ? (k.isNegative ? "−" : "") + term : (k.isNegative ? " − " : " + ") + term
        }
        return text.isEmpty ? "0" : text
    }

    /// One vector per free column: that variable 1, the other free ones 0, the pivot ones read off the reduced rows.
    private static func nullBasis(_ r: (matrix: NumMatrix, pivots: [Int]), columns n: Int) -> [[Num]] {
        (0..<n).filter { !r.pivots.contains($0) }.map { f in
            var v = [Num](repeating: .zero, count: n)
            v[f] = .one
            for (row, p) in r.pivots.enumerated() { v[p] = r.matrix.rows[row][f].negated }
            return v
        }
    }

    private static func vectorSpaceQuestion(_ s: String) -> MathSolution? {
        let problem = MathRow.text(s)
        var steps = StepList()
        func done(_ answer: String) -> MathSolution {
            MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(answer), answerText: answer)
        }
        let letters = ["c₁", "c₂", "c₃", "c₄", "c₅", "c₆"]

        // Is w in the span of v₁, v₂, …? Solve c₁v₁ + c₂v₂ + … = w.
        if let g = groups(#"^(?:is|does)\s+(.+?)\s+(?:lie\s+)?in\s+(?:the\s+)?span\s+of\s+(.+)$"#, s),
           let w = vectorsIn(g[0])?.first, let vs = vectorsIn(g[1]), vs.count <= letters.count,
           vs.allSatisfy({ $0.count == w.count }) {
            let k = vs.count
            let aug = NumMatrix(rows: w.indices.map { i in vs.map { $0[i] } + [w[i]] })
            let combo = (0..<k).map { "\(letters[$0])\(tupleText(vs[$0]))" }.joined(separator: " + ")
            steps.add("Look for numbers with \(combo) = \(tupleText(w)). Vectors go in columns, the target last", MathRow.text(aug.text))
            let r = reducedRows(aug, &steps, show: true)
            if let row = r.pivots.firstIndex(of: k) {
                steps.add("Row \(row + 1) says 0 = \(r.matrix.rows[row][k].plainText), so no numbers work", MathRow.text("Not in the span"))
                return done("No, \(tupleText(w)) is not in the span")
            }
            var c = [Num](repeating: .zero, count: k)
            for (row, p) in r.pivots.enumerated() { c[p] = r.matrix.rows[row][k] }
            steps.add("Read off the numbers", MathRow.text((0..<k).map { "\(letters[$0]) = \(c[$0].plainText)" }.joined(separator: ", ")))
            return done("Yes: \(tupleText(w)) = \(comboText(c, vs))")
        }

        // Linearly independent: every column of the reduced matrix gets a leading 1.
        if let g = groups(#"^(?:are|is)\s+(?:the\s+)?(?:vectors\s+)?(.+?)\s+linearly\s+(in)?dependent$"#, s),
           let vs = vectorsIn(g[0]), vs.count >= 2, vs.allSatisfy({ $0.count == vs[0].count }) {
            let m = NumMatrix(rows: vs[0].indices.map { i in vs.map { $0[i] } })
            steps.add("Put the vectors in columns and row reduce. They're independent when every column gets a leading 1", MathRow.text(m.text))
            let r = reducedRows(m, &steps, show: true)
            let independent = r.pivots.count == vs.count
            if independent {
                steps.add("Every column has a leading 1, so only all-zero numbers give the zero vector", MathRow.text("Independent"))
            } else if let relation = nullBasis(r, columns: vs.count).first {
                steps.add("A column has no leading 1, which gives a way to make zero", MathRow.text("\(comboText(relation, vs)) = 0"))
            }
            let yes = independent == !g[1].isEmpty
            return done("\(yes ? "Yes" : "No"), they are linearly \(independent ? "independent" : "dependent")")
        }

        // Span Rⁿ: rank n.
        if let g = groups(#"^(?:do|does|will)\s+(.+?)\s+span\s+r\s*\^?\s*([0-9²³⁴])$"#, s),
           let vs = vectorsIn(g[0]), let n = Int(g[1]) ?? ["²": 2, "³": 3, "⁴": 4][g[1]],
           vs.allSatisfy({ $0.count == n }) {
            let space = "R" + (superscriptText(String(n)) ?? "^\(n)")
            let m = NumMatrix(rows: (0..<n).map { i in vs.map { $0[i] } })
            steps.add("Put the vectors in columns and row reduce. They span \(space) when every row gets a leading 1", MathRow.text(m.text))
            let r = reducedRows(m, &steps, show: true)
            let rank = r.pivots.count
            steps.add("\(rank) of \(n) rows have a leading 1", MathRow.text("rank = \(rank)"))
            return done(rank == n ? "Yes, they span \(space)" : "No, they don't span \(space)")
        }

        // Basis for the column, row or null space of a matrix.
        if let g = groups(#"^(?:(?:a\s+)?basis\s+(?:for|of)\s+)?(?:the\s+)?(column|row|null)\s*space\s+(?:of|for)\s+(?:the\s+)?(?:matrix\s+)?(.+)$"#, s)
            ?? groups(#"^(?:(?:a\s+)?basis\s+(?:for|of)\s+)?(?:the\s+)?(kernel)\s+(?:of|for)\s+(?:the\s+)?(?:matrix\s+)?(.+)$"#, s),
           let found = matrixLiterals(g[1]), found.matrices.count == 1,
           found.template.trimmingCharacters(in: .whitespaces) == "@0" {
            let a = found.matrices[0]
            steps.add("Row reduce", MathRow.text(a.text))
            let r = reducedRows(a, &steps, show: true)
            let columns = r.pivots.map { String($0 + 1) }.joined(separator: ", ")
            let basis: [[Num]]
            switch g[0].lowercased() {
            case "column":
                basis = r.pivots.map { p in a.rows.map { $0[p] } }
                steps.add("Leading 1s in column\(r.pivots.count == 1 ? "" : "s") \(columns), so take those columns of the original matrix",
                          MathRow.text(basis.map(tupleText).joined(separator: ", ")))
            case "row":
                basis = Array(r.matrix.rows.prefix(r.pivots.count))
                steps.add("The rows that aren't all zeros", MathRow.text(basis.map(tupleText).joined(separator: ", ")))
            default:
                basis = nullBasis(r, columns: a.columnCount)
                if basis.isEmpty {
                    steps.add("Every column has a leading 1, so Ax = 0 only for x = 0", MathRow.text("x = 0"))
                    return done("Only the zero vector")
                }
                steps.add("Set each free variable to 1 in turn (the others 0) and solve for the leading ones",
                          MathRow.text(basis.map(tupleText).joined(separator: ", ")))
            }
            return done("Basis: {" + basis.map(tupleText).joined(separator: ", ") + "}")
        }
        return nil
    }
}

// MARK: - Discrete math and number theory: mod, congruences, Diophantine equations, counting, recurrences, logic

extension MathSolver {

    fileprivate static func discreteRequest(_ s: String, original: String) throws -> MathSolution? {
        if let found = logicRequest(s, original: original) { return found }
        if let found = try modRequest(s) { return found }
        if let found = try congruenceRequest(s) { return found }
        if let found = try diophantineRequest(s) { return found }
        if let found = try countingRequest(s) { return found }
        return try recurrenceRequest(s)
    }

    private static func plainSolution(_ problem: String, _ steps: StepList, _ answer: String, notes: [String] = [],
                                      number: Num? = nil) -> MathSolution {
        MathSolution(problem: MathRow.text(problem), steps: steps.steps, answer: MathRow.text(answer), answerText: answer,
                     notes: notes, value: number?.double, number: number)
    }

    /// ((a mod m) + m) mod m: never negative.
    private static func mod(_ a: Int, _ m: Int) -> Int { ((a % m) + m) % m }

    /// a·b mod m in double width, so it can't overflow: the watch's Int is 32-bit.
    private static func mulmod(_ a: Int, _ b: Int, _ m: Int) -> Int {
        m.dividingFullWidth(mod(a, m).multipliedFullWidth(by: mod(b, m))).remainder
    }

    /// a·b, or a "too big" error instead of a crash.
    private static func checkedTimes(_ a: Int, _ b: Int) throws -> Int {
        let (p, overflow) = a.multipliedReportingOverflow(by: b)
        guard !overflow else { throw CalcError.overflow }
        return p
    }

    /// gcd(a, b) with a·s + b·t = gcd, for a, b ≥ 0.
    private static func extendedGCD(_ a: Int, _ b: Int) -> (g: Int, s: Int, t: Int) {
        if b == 0 { return (a, 1, 0) }
        let next = extendedGCD(b, a % b)
        return (next.g, next.t, next.s - (a / b) * next.t)
    }

    /// The divisions of Euclid's algorithm, as one step.
    private static func euclidSteps(_ a: Int, _ b: Int, _ steps: inout StepList) {
        var (x, y) = (a, b)
        var lines: [String] = []
        while y != 0 {
            lines.append("\(x) = \(x / y) × \(y) + \(x % y)")
            (x, y) = (y, x % y)
        }
        steps.add("Euclid's algorithm: divide, then divide the divisor by the remainder until it's 0", MathRow.text(lines.joined(separator: ";  ")))
    }

    /// The inverse of a mod m, with steps. Nil when gcd(a, m) isn't 1.
    private static func inverseSteps(_ a: Int, _ m: Int, _ steps: inout StepList) -> Int? {
        let a = mod(a, m)
        euclidSteps(m, a, &steps)
        let e = extendedGCD(a, m)
        guard e.g == 1 else {
            steps.add("gcd(\(a), \(m)) = \(e.g), not 1, so there's no inverse", MathRow.text("No inverse"))
            return nil
        }
        let inverse = mod(e.s, m)
        steps.add("Work back up the divisions", MathRow.text("\(a) × \(factorText(.integer(e.s))) + \(m) × \(factorText(.integer(e.t))) = 1"))
        steps.add("So \(a) × \(inverse) leaves 1 when divided by \(m)", MathRow.text("\(a) × \(inverse) ≡ 1 (mod \(m))"))
        return inverse
    }

    // MARK: Remainders, powers and inverses mod m

    private static func modRequest(_ s: String) throws -> MathSolution? {
        let digits = Dictionary(uniqueKeysWithValues: zip("⁰¹²³⁴⁵⁶⁷⁸⁹", "0123456789"))
        var t = ""
        var lastWasSuperscript = false
        for c in s.replacingOccurrences(of: "⁻¹", with: "^(-1)") {
            if let d = digits[c] {
                t += lastWasSuperscript ? String(d) : "^" + String(d)
                lastWasSuperscript = true
            } else {
                t.append(c)
                lastWasSuperscript = false
            }
        }
        t = t.replacingOccurrences(of: "−", with: "-")
        var steps = StepList()
        if let g = groups(#"^(?:the\s+)?(?:modular\s+|multiplicative\s+)?inverse\s+of\s+(-?\d+)\s+(?:mod(?:ulo)?\s*|\(\s*mod\s*)(\d+)\s*\)?$"#, t)
            ?? groups(#"^(-?\d+)\s*(?:\^\s*\(?\s*-\s*1\s*\)?|⁻¹)\s*(?:mod(?:ulo)?\s*|\(\s*mod\s*)(\d+)\s*\)?$"#, t),
           let a = Int(g[0]), let m = Int(g[1]), m > 1 {
            guard let inverse = inverseSteps(a, m, &steps) else {
                return plainSolution(s, steps, "No inverse", notes: ["\(a) and \(m) share a factor"])
            }
            return plainSolution(s, steps, String(inverse), notes: ["\(a)⁻¹ ≡ \(inverse) (mod \(m))"], number: .integer(inverse))
        }
        if let g = groups(#"^(-?\d+)\s*\^\s*\(?(\d+)\)?\s*(?:mod(?:ulo)?|%)\s*(\d+)$"#, t),
           let a = Int(g[0]), let k = Int(g[1]), let m = Int(g[2]), m > 0 {
            // Square again and again: a, a², a⁴, a⁸, … mod m, then multiply the powers that add up to k.
            func power(_ p: Int) -> String { "\(a)" + (superscriptText(String(p)) ?? "^\(p)") }
            var square = mod(a, m)
            var p = 1
            var lines: [String] = []
            var used: [(Int, Int)] = []
            while p <= k {
                lines.append("\(power(p)) ≡ \(square)")
                if k & p != 0 { used.append((p, square)) }
                square = mulmod(square, square, m)
                if p > k / 2 { break }
                p *= 2
            }
            var result = 1 % m
            for (_, value) in used { result = mulmod(result, value, m) }
            if k == 0 {
                steps.add("Anything to the power 0 is 1", MathRow.text("\(power(0)) = 1"))
            } else {
                steps.add("Square again and again, taking the remainder mod \(m) each time", MathRow.text(lines.joined(separator: ",  ")))
                steps.add("\(k) = " + used.map { String($0.0) }.joined(separator: " + "),
                          MathRow.text("\(power(k)) ≡ " + used.map { String($0.1) }.joined(separator: " × ") + " ≡ \(result) (mod \(m))"))
            }
            return plainSolution(s, steps, String(result), notes: ["\(power(k)) ≡ \(result) (mod \(m))"], number: .integer(result))
        }
        if let g = groups(#"^(-?\d+)\s*(?:mod(?:ulo)?|%)\s*(\d+)$"#, t), let a = Int(g[0]), let m = Int(g[1]), m > 0 {
            let r = mod(a, m)
            let q = (a - r) / m
            steps.add("Divide by \(m) and keep the remainder", MathRow.text("\(a) = \(q) × \(m) + \(r)"))
            return plainSolution(s, steps, String(r), number: .integer(r))
        }
        return nil
    }

    // MARK: Linear congruences and the Chinese remainder theorem

    private static func congruenceRequest(_ s: String) throws -> MathSolution? {
        let t = replacingMatches(of: #"\s+(?:is\s+)?congruent\s+to\s+"#, in: s, with: " ≡ ")
        guard t.contains("≡"),
              let body = groups(#"^(?:solve\s+)?(?:the\s+)?(?:system\s+|congruences?\s+)?:?\s*(.+)$"#, t)?.first
        else { return nil }
        let pieces = replacingMatches(of: #"(\)|mod\s*\d+)\s*(?:,|;|\band\b)\s*"#, in: body, with: "$1\u{1}")
            .replacingOccurrences(of: ";", with: "\u{1}")
            .split(separator: "\u{1}").map(String.init)
        var steps = StepList()
        var name: String?
        var reduced: [(r: Int, m: Int)] = []
        for piece in pieces {
            guard let g = groups(#"^\s*(.+?)\s*≡\s*(.+?)\s*\(?\s*mod(?:ulo)?\s*(\d+)\s*\)?\s*$"#, piece), let m = Int(g[2]), m > 1 else { return nil }
            let form = try linear(MathParser.parse(g[0])).plus(linear(MathParser.parse(g[1])).scaled(by: Num.integer(-1)))
            let letters = form.terms.filter { !$0.value.isZero }.map(\.key)
            guard letters.count == 1, name == nil || name == letters[0],
                  let a = form.coefficient(letters[0]).integer, let c = form.constant.integer else { return nil }
            name = letters[0]
            let x = letters[0]
            let (a0, b0) = (mod(a, m), mod(-c, m))
            steps.add("Tidy up mod \(m)", MathRow.text("\(a0 == 1 ? "" : String(a0))\(x) ≡ \(b0) (mod \(m))"))
            let g0 = Rational.gcd(a0, m)
            guard g0 != 0, b0 % g0 == 0 else {
                steps.add("gcd(\(a0), \(m)) = \(g0) doesn't divide \(b0)", MathRow.text("No solution"))
                return plainSolution(s, steps, "No solution")
            }
            let (a1, b1, m1) = (a0 / g0, b0 / g0, m / g0)
            if g0 > 1 { steps.add("Divide everything by gcd = \(g0)", MathRow.text("\(a1 == 1 ? "" : String(a1))\(x) ≡ \(b1) (mod \(m1))")) }
            var r = mod(b1, m1)
            if a1 % m1 != 1 % m1, m1 > 1 {
                guard let inverse = inverseSteps(a1, m1, &steps) else { return nil }
                r = mulmod(b1, inverse, m1)
                steps.add("Multiply both sides by \(inverse)", MathRow.text("\(x) ≡ \(b1) × \(inverse) ≡ \(r) (mod \(m1))"))
            }
            reduced.append((r, m1))
        }
        guard let x = name, var current = reduced.first else { return nil }
        for next in reduced.dropFirst() {
            // x = r₁ + m₁t, then pick t so it also fits the next one.
            let g0 = Rational.gcd(current.m, next.m)
            let difference = next.r - current.r
            steps.add("From \(x) ≡ \(current.r) (mod \(current.m)), write \(x) = \(current.r) + \(current.m)t and put it in \(x) ≡ \(next.r) (mod \(next.m))",
                      MathRow.text("\(current.m)t ≡ \(mod(difference, next.m)) (mod \(next.m))"))
            let step = next.m / g0
            let e = extendedGCD(mod(current.m / g0, step), step)
            guard difference % g0 == 0, e.g == 1 else {
                steps.add("These can't both hold", MathRow.text("No solution"))
                return plainSolution(s, steps, "No solution")
            }
            let tValue = mulmod(difference / g0, e.s, step)
            let lcm = try checkedTimes(current.m / g0, next.m)
            let value = mod(current.r + current.m * tValue, lcm)
            steps.add("t ≡ \(tValue) (mod \(step)), so \(x) = \(current.r) + \(current.m) × \(tValue)", MathRow.text("\(x) ≡ \(value) (mod \(lcm))"))
            current = (value, lcm)
        }
        if current.m == 1 { return plainSolution(s, steps, "Every integer works") }
        return plainSolution(s, steps, "\(x) ≡ \(current.r) (mod \(current.m))")
    }

    // MARK: Linear Diophantine equations

    private static func diophantineRequest(_ s: String) throws -> MathSolution? {
        guard let body = groups(#"^(?:solve\s+)?(?:the\s+diophantine\s+equation\s+)?(.+=.+?)\s+(?:in|over|for)\s+(?:the\s+)?integers$"#, s)?.first
                ?? groups(#"^(?:all\s+)?integer\s+solutions?\s+(?:of|to|for)\s+(.+=.+)$"#, s)?.first
                ?? groups(#"^(?:solve\s+)?(?:the\s+)?diophantine\s+(?:equation\s+)?:?\s*(.+=.+)$"#, s)?.first
        else { return nil }
        let sides = body.components(separatedBy: "=")
        guard sides.count == 2 else { return nil }
        let form = try linear(MathParser.parse(sides[0])).plus(linear(MathParser.parse(sides[1])).scaled(by: Num.integer(-1)))
        let names = form.terms.filter { !$0.value.isZero }.map(\.key).sorted()
        guard names.count == 2, let a = form.coefficient(names[0]).integer, let b = form.coefficient(names[1]).integer,
              let c = form.constant.negated.integer else { return nil }
        let (x, y) = (names[0], names[1])
        var steps = StepList()
        let e = extendedGCD(abs(a), abs(b))
        guard c % e.g == 0 else {
            steps.add("gcd(\(abs(a)), \(abs(b))) = \(e.g), and \(e.g) doesn't divide \(c)", MathRow.text("No integer solutions"))
            return plainSolution(s, steps, "No integer solutions", notes: ["The left side is always a multiple of \(e.g)"])
        }
        steps.add("gcd(\(abs(a)), \(abs(b))) = \(e.g), which divides \(c), so there are integer solutions", MathRow.text("gcd = \(e.g)"))
        euclidSteps(max(abs(a), abs(b)), min(abs(a), abs(b)), &steps)
        let (s0, t0) = (a < 0 ? -e.s : e.s, b < 0 ? -e.t : e.t)
        steps.add("Work back up the divisions", MathRow.text("\(a) × \(factorText(.integer(s0))) + \(factorText(.integer(b))) × \(factorText(.integer(t0))) = \(e.g)"))
        let scale = c / e.g
        let (stepX, stepY) = (b / e.g, a / e.g)
        var x0 = try checkedTimes(s0, scale), y0 = try checkedTimes(t0, scale)
        if scale != 1 {
            steps.add("Multiply by \(scale)", MathRow.text("\(x) = \(x0), \(y) = \(y0) works"))
        }
        // Smallest x ≥ 0 makes the answer tidy.
        let shift = (mod(x0, abs(stepX)) - x0) / stepX
        x0 += stepX * shift
        y0 -= try checkedTimes(stepY, shift)
        let xText = linearExpression([(.integer(x0), nil), (.integer(abs(stepX)), "k")]).row.plainText
        let yText = linearExpression([(.integer(y0), nil), (.integer(stepX < 0 ? stepY : -stepY), "k")]).row.plainText
        steps.add("Adding \(abs(stepX)) to \(x) and taking \(stepX < 0 ? -stepY : stepY) from \(y) keeps the total the same",
                  MathRow.text("\(x) = \(xText), \(y) = \(yText)"))
        return plainSolution(s, steps, "\(x) = \(xText), \(y) = \(yText)", notes: ["k is any integer"])
    }

    // MARK: Permutations, combinations and arrangements

    private static func countingRequest(_ s: String) throws -> MathSolution? {
        var steps = StepList()
        func product(_ from: Int, _ count: Int) throws -> Int {
            var result = 1
            for k in 0..<count {
                let (next, overflow) = result.multipliedReportingOverflow(by: from - k)
                guard !overflow else { throw CalcError.overflow }
                result = next
            }
            return result
        }
        func factors(_ from: Int, _ count: Int) -> String {
            count <= 8 ? (0..<count).map { String(from - $0) }.joined(separator: " × ") : "\(from) × \(from - 1) × … × \(from - count + 1)"
        }
        if let g = groups(#"^(?:p|npr)\s*\(\s*(\d+)\s*,\s*(\d+)\s*\)$"#, s) ?? groups(#"^(\d+)\s*p\s*(\d+)$"#, s),
           let n = Int(g[0]), let r = Int(g[1]), r <= n {
            let value = try product(n, r)
            steps.add("P(n, r) = n!/(n − r)!: multiply \(r) numbers counting down from \(n)", MathRow.text(r == 0 ? "1" : "\(factors(n, r)) = \(value)"))
            return plainSolution(s, steps, String(value), number: .integer(value))
        }
        var chosen: (n: Int, r: Int)?
        if let g = groups(#"^(?:c|ncr|binomial)\s*\(\s*(\d+)\s*,\s*(\d+)\s*\)$"#, s) ?? groups(#"^(\d+)\s*c\s*(\d+)$"#, s)
            ?? groups(#"^\(?\s*(\d+)\s+choose\s+(\d+)\s*\)?$"#, s), let n = Int(g[0]), let r = Int(g[1]) {
            chosen = (n, r)
        } else if let g = groups(#"^(?:in\s+)?how\s+many\b.*?\b(?:committee|team|group|panel|subset|selection|hand)s?\s+of\s+(\d+)\b.*?\b(?:from|out\s+of)\s+(?:a\s+(?:group|class|set|pool|team)\s+of\s+)?(\d+)\b"#, s),
                  let r = Int(g[0]), let n = Int(g[1]) {
            chosen = (n, r)
            steps.add("Order doesn't matter in a group, so this is a combination", MathRow.text("C(\(n), \(r))"))
        }
        if let pair = chosen, pair.r <= pair.n {
            let (n, r) = pair
            guard let value = choose(n, r) else { throw CalcError.overflow }
            let k = min(r, n - r)
            steps.add("C(n, r) = n!/(r!(n − r)!)", MathRow.text(k == 0 ? "1" : "(\(factors(n, k)))/(\(factors(k, k))) = \(value)"))
            return plainSolution(s, steps, String(value), number: .integer(value))
        }
        if let g = groups(#"^(?:in\s+)?how\s+many\b.*?\bletters\s+(?:of|in)\s+(?:the\s+word\s+)?["“']?([a-z]+)["”']?"#, s) {
            let word = g[0].uppercased()
            var counts: [(Character, Int)] = []
            for c in word {
                if let i = counts.firstIndex(where: { $0.0 == c }) { counts[i].1 += 1 } else { counts.append((c, 1)) }
            }
            var value = 1
            var left = word.count
            for (_, k) in counts {
                guard let ways = choose(left, k) else { throw CalcError.overflow }
                let (next, overflow) = value.multipliedReportingOverflow(by: ways)
                guard !overflow else { throw CalcError.overflow }
                value = next
                left -= k
            }
            let repeats = counts.filter { $0.1 > 1 }
            let below = repeats.map { "\($0.1)!" }.joined(separator: " × ")
            steps.add("\(word.count) letters" + (repeats.isEmpty ? ", all different" : ", with " + repeats.map { "\($0.0) \($0.1) times" }.joined(separator: ", ")),
                      MathRow.text(repeats.isEmpty ? "\(word.count)! = \(value)" : "\(word.count)!/\(repeats.count == 1 ? below : "(\(below))") = \(value)"))
            if !repeats.isEmpty { steps.add("Divide because swapping the same letters gives the same word", MathRow.text("= \(value)")) }
            return plainSolution(s, steps, String(value), number: .integer(value))
        }
        return nil
    }

    // MARK: Recurrences

    /// 2·3ⁿ − 2ⁿ from (coefficient, "3ⁿ") pairs; an empty body is a plain number.
    private static func powerSum(_ terms: [(Num, String)]) -> String {
        var text = ""
        for (k, body) in terms where !k.isZero {
            let size = k.isNegative ? k.negated : k
            let term = body.isEmpty ? size.plainText : size.isOne ? body
                : (size.isExactNonInteger ? "(\(size.plainText))" : size.plainText) + "·" + body
            text += text.isEmpty ? (k.isNegative ? "−" : "") + term : (k.isNegative ? " − " : " + ") + term
        }
        return text.isEmpty ? "0" : text
    }

    private static func powerBody(_ r: Num) -> String {
        if r.isOne { return "" }
        return (r.isNegative || r.isExactNonInteger ? "(\(r.plainText))" : r.plainText) + "ⁿ"
    }

    private static func recurrenceRequest(_ s: String) throws -> MathSolution? {
        guard let body = groups(#"^(?:solve\s+(?:the\s+)?recurrence(?:\s+relation)?|(?:a\s+)?(?:closed[\s-]+form|explicit\s+formula|general\s+term)\s+(?:for|of))\s*:?\s*(.+)$"#, s)?.first
        else { return nil }
        let map = Dictionary(uniqueKeysWithValues: zip("₀₁₂₃₄₅₆₇₈₉ₙ₋", "0123456789n-"))
        let parts = replacingMatches(of: #"\s*(?:,|;|\band\b|\bwith\b|\bwhere\b)\s*"#, in: body, with: "\u{1}")
            .split(separator: "\u{1}").map { part -> String in
                let plain = String(part.map { map[$0] ?? $0 })
                return replacingMatches(of: #"([a-z])_?\{?(n(?:\s*[−-]\s*\d)?|\d+)\}?(?![a-z(])"#, in: plain, with: "$1($2)")
            }
        guard let rule = parts.compactMap({ groups(#"^([a-z])\s*\(\s*n\s*\)\s*=\s*(.+)$"#, $0) }).first else { return nil }
        let letter = rule[0]
        let starts: [(Int, Num)] = parts.compactMap { part in
            guard let g = groups(#"^([a-z])\s*\(\s*(\d+)\s*\)\s*=\s*(.+)$"#, part), g[0] == letter, let i = Int(g[1]),
                  let v = plainNumber(g[2]) else { return nil }
            return (i, v)
        }
        var right = replacingMatches(of: letter + #"\s*\(\s*n\s*[−-]\s*1\s*\)"#, in: rule[1], with: "(u)")
        right = replacingMatches(of: letter + #"\s*\(\s*n\s*[−-]\s*2\s*\)"#, in: right, with: "(v)")
        let form = try linear(MathParser.parse(right))
        guard form.terms.keys.allSatisfy({ $0 == "u" || $0 == "v" || form.terms[$0]?.isZero == true }) else {
            throw CalcError.syntax("Closed forms work for rules like a(n) = 5a(n − 1) − 6a(n − 2)")
        }
        let (p, q, c) = (form.coefficient("u"), form.coefficient("v"), form.constant)
        let name = "\(letter)(n)"
        var steps = StepList()
        func done(_ text: String) -> MathSolution { plainSolution(s, steps, "\(name) = \(text)") }

        if q.isZero {
            guard let first = starts.first else { throw CalcError.syntax("Give a starting value, like \(letter)(0) = 1") }
            let (i, start) = first
            if p.isOne {
                // Adds c each time.
                let text = linearExpression([(c, "n"), (start.minus(c.times(.integer(i))), nil)]).row.plainText
                steps.add("Each term adds \(c.plainText), so it's arithmetic", MathRow.text("\(name) = \(text)"))
                return done(text)
            }
            let fixed = try c.divided(by: Num.one.minus(p))
            let k = try start.minus(fixed).divided(by: p.raised(to: .integer(i)))
            if !c.isZero {
                steps.add("The number that stays put: L = \(c.plainText) + \(p.plainText)L", MathRow.text("L = \(fixed.plainText)"))
            }
            steps.add("So \(name) = A·\(p.plainText)ⁿ\(c.isZero ? "" : " + L"). Use \(letter)(\(i)) = \(start.plainText)", MathRow.text("A = \(k.plainText)"))
            return done(powerSum([(k, powerBody(p)), (fixed, "")]))
        }

        guard c.isZero else { throw CalcError.syntax("Closed forms with a constant added need one earlier term only, like a(n) = 2a(n − 1) + 1") }
        guard starts.count >= 2 else { throw CalcError.syntax("Give two starting values, like \(letter)(0) = 1, \(letter)(1) = 4") }
        let (i, ai) = starts[0], (j, aj) = starts[1]
        steps.add("Try rⁿ: the characteristic equation is r² = \(linearExpression([(p, "r"), (q, nil)]).row.plainText)",
                  MathRow.text(linearExpression([(.one, "r²"), (p.negated, "r"), (q.negated, nil)]).row.plainText + " = 0"))
        let discriminant = p.times(p).plus(q.times(.integer(4)))
        guard let d = discriminant.rational, d.numerator >= 0, let root = d.squareRoot else {
            // shortcut: roots must be rational; irrational or complex roots (Fibonacci-style) would need surds.
            throw CalcError.syntax("The characteristic equation's roots aren't whole numbers or fractions")
        }
        let two = Num.integer(2)
        let r1 = try p.plus(.exact(root)).divided(by: two)
        let r2 = try p.minus(.exact(root)).divided(by: two)
        if r1 == r2 {
            steps.add("One repeated root r = \(r1.plainText), so \(name) = (A + Bn)·\(powerBody(r1))", MathRow.text("r = \(r1.plainText)"))
            let u = try ai.divided(by: r1.raised(to: .integer(i)))
            let w = try aj.divided(by: r1.raised(to: .integer(j)))
            let b = try w.minus(u).divided(by: .integer(j - i))
            let a = u.minus(b.times(.integer(i)))
            steps.add("Use \(letter)(\(i)) = \(ai.plainText) and \(letter)(\(j)) = \(aj.plainText)", MathRow.text("A = \(a.plainText), B = \(b.plainText)"))
            let inner = linearExpression([(a, nil), (b, "n")]).row.plainText
            let body = powerBody(r1)
            return done(b.isZero ? powerSum([(a, body)]) : body.isEmpty ? inner : "(\(inner))·\(body)")
        }
        steps.add("Roots r = \(r1.plainText) and r = \(r2.plainText), so \(name) = A·\(powerBody(r1)) + B·\(powerBody(r2))",
                  MathRow.text("r = \(r1.plainText), \(r2.plainText)"))
        let x1 = try r1.raised(to: .integer(i)), y1 = try r2.raised(to: .integer(i))
        let x2 = try r1.raised(to: .integer(j)), y2 = try r2.raised(to: .integer(j))
        let det = x1.times(y2).minus(x2.times(y1))
        let a = try ai.times(y2).minus(aj.times(y1)).divided(by: det)
        let b = try x1.times(aj).minus(x2.times(ai)).divided(by: det)
        steps.add("Use \(letter)(\(i)) = \(ai.plainText) and \(letter)(\(j)) = \(aj.plainText)",
                  MathRow.text("\(x1.plainText)A + \(y1.plainText)B = \(ai.plainText),  \(x2.plainText)A + \(y2.plainText)B = \(aj.plainText)"))
        steps.add("Solve the pair", MathRow.text("A = \(a.plainText), B = \(b.plainText)"))
        return done(powerSum([(a, powerBody(r1)), (b, powerBody(r2))]))
    }

    // MARK: Logic: truth tables and simplifying

    private indirect enum Logic {
        case letter(String), not(Logic), and(Logic, Logic), or(Logic, Logic), xor(Logic, Logic), implies(Logic, Logic), iff(Logic, Logic)

        func value(_ v: [String: Bool]) -> Bool {
            switch self {
            case .letter(let n): return v[n] ?? false
            case .not(let a): return !a.value(v)
            case .and(let a, let b): return a.value(v) && b.value(v)
            case .or(let a, let b): return a.value(v) || b.value(v)
            case .xor(let a, let b): return a.value(v) != b.value(v)
            case .implies(let a, let b): return !a.value(v) || b.value(v)
            case .iff(let a, let b): return a.value(v) == b.value(v)
            }
        }

        var letters: Set<String> {
            switch self {
            case .letter(let n): return [n]
            case .not(let a): return a.letters
            case .and(let a, let b), .or(let a, let b), .xor(let a, let b), .implies(let a, let b), .iff(let a, let b):
                return a.letters.union(b.letters)
            }
        }

        /// 0 ↔, 1 →, 2 ∨, 3 ⊕, 4 ∧, 5 ¬ and letters.
        var level: Int {
            switch self {
            case .iff: return 0
            case .implies: return 1
            case .or: return 2
            case .xor: return 3
            case .and: return 4
            default: return 5
            }
        }

        private func side(_ e: Logic, _ least: Int, _ show: (String) -> String) -> String {
            e.level < least ? "(" + e.text(show) + ")" : e.text(show)
        }

        func text(_ show: (String) -> String) -> String {
            switch self {
            case .letter(let n): return show(n)
            case .not(let a): return "¬" + side(a, 5, show)
            case .and(let a, let b): return side(a, 4, show) + " ∧ " + side(b, 5, show)
            case .or(let a, let b): return side(a, 2, show) + " ∨ " + side(b, 3, show)
            case .xor(let a, let b): return side(a, 3, show) + " ⊕ " + side(b, 4, show)
            case .implies(let a, let b): return side(a, 2, show) + " → " + side(b, 1, show)
            case .iff(let a, let b): return side(a, 0, show) + " ↔ " + side(b, 1, show)
            }
        }
    }

    private static func logicExpression(_ text: String) -> Logic? {
        var s = " " + text + " "
        for (pattern, symbol) in [(#"\bif\s+and\s+only\s+if\b|\biff\b|<->|<=>|⇔"#, "↔"), (#"\bimplies\b|->|=>|⇒"#, "→"), (#"\bxor\b"#, "⊕"),
                                  (#"\band\b|&&?"#, "∧"), (#"\bor\b|\|\|?"#, "∨"), (#"\bnot\b|!|~"#, "¬")] {
            s = replacingMatches(of: pattern, in: s, with: " \(symbol) ")
        }
        guard s.contains(where: { "↔→⊕∧∨¬".contains($0) }) else { return nil }
        let tokens = Array(s.filter { !$0.isWhitespace })
        var i = 0
        func peek() -> Character? { i < tokens.count ? tokens[i] : nil }
        func parse(_ level: Int) -> Logic? {
            if level == 5 {
                guard let c = peek() else { return nil }
                i += 1
                if c == "¬" { return parse(5).map { Logic.not($0) } }
                if c == "(" {
                    guard let inner = parse(0), peek() == ")" else { return nil }
                    i += 1
                    return inner
                }
                guard c.isASCII, c.isLetter, !(peek()?.isLetter ?? false) else { return nil }
                return .letter(String(c))
            }
            let symbols: [Character] = ["↔", "→", "∨", "⊕", "∧"]
            guard var left = parse(level + 1) else { return nil }
            while peek() == symbols[level] {
                i += 1
                if level == 1 {
                    // p → q → r means p → (q → r).
                    guard let right = parse(1) else { return nil }
                    return .implies(left, right)
                }
                guard let right = parse(level + 1) else { return nil }
                switch level {
                case 0: left = .iff(left, right)
                case 2: left = .or(left, right)
                case 3: left = .xor(left, right)
                default: left = .and(left, right)
                }
            }
            return left
        }
        guard let e = parse(0), i == tokens.count else { return nil }
        return e
    }

    /// Letters as the person typed them: A stays A even though the text was lowered.
    private static func letterCase(_ original: String) -> (String) -> String {
        var shown: [String: String] = [:]
        if let regex = try? NSRegularExpression(pattern: #"(?<![A-Za-z])[A-Za-z](?![A-Za-z])"#) {
            for match in regex.matches(in: original, range: NSRange(original.startIndex..., in: original)) {
                guard let range = Range(match.range, in: original) else { continue }
                let c = String(original[range])
                if shown[c.lowercased()] == nil { shown[c.lowercased()] = c }
            }
        }
        return { shown[$0] ?? $0 }
    }

    private static func logicRequest(_ s: String, original: String) -> MathSolution? {
        let table = groups(#"^(?:a\s+|the\s+)?truth\s+table\s+(?:for|of)\s+(.+)$"#, s)?.first
        let simplify = table == nil
            ? groups(#"^(?:simplify|minimi[sz]e|reduce)\s+(?:the\s+)?(?:boolean\s+|logical?\s+)?(?:expression\s+)?:?\s*(.+)$"#, s)?.first : nil
        guard let body = table ?? simplify, let e = logicExpression(body) else { return nil }
        let show = letterCase(original)
        let names = e.letters.sorted()
        let n = names.count
        guard n <= 4 else { return nil }  // shortcut: 16 rows at most, more needs a smarter simplifier
        func assignment(_ v: Int) -> [String: Bool] {
            Dictionary(uniqueKeysWithValues: names.enumerated().map { ($0.element, (v >> (n - 1 - $0.offset)) & 1 == 1) })
        }
        let rows = (0..<(1 << n)).reversed().map { $0 }  // TT…T first
        let values = Dictionary(uniqueKeysWithValues: rows.map { ($0, e.value(assignment($0))) })
        let mark = { (b: Bool) in b ? "T" : "F" }
        let header = e.text(show)
        var steps = StepList()

        if table != nil {
            for v in rows {
                let a = assignment(v)
                steps.add(names.map { "\(show($0)) = \(mark(a[$0]!))" }.joined(separator: ", "), MathRow.text("\(header) is \(mark(values[v]!))"))
            }
            let answer = rows.map { mark(values[$0]!) }.joined(separator: ", ")
            let order = rows.map { v in names.map { mark(assignment(v)[$0]!) }.joined() }.joined(separator: ", ")
            return plainSolution(s, steps, answer, notes: ["Rows in order \(names.map(show).joined(separator: " ")) = \(order)"])
        }

        let ones = rows.filter { values[$0]! }
        steps.add("Truth table, rows " + names.map(show).joined(separator: " ") + " from all T to all F",
                  MathRow.text(rows.map { v in names.map { mark(assignment(v)[$0]!) }.joined() + " → " + mark(values[v]!) }.joined(separator: ",  ")))
        if ones.isEmpty {
            steps.add("False in every row: a contradiction", MathRow.text("F"))
            return plainSolution(s, steps, "F")
        }
        if ones.count == rows.count {
            steps.add("True in every row: a tautology", MathRow.text("T"))
            return plainSolution(s, steps, "T")
        }
        // Blocks of true rows (mask = letters that are fixed, bits = their values); keep the largest ones, then the fewest that cover.
        var blocks: [(mask: Int, bits: Int)] = []
        for mask in 0..<(1 << n) {
            for bits in 0..<(1 << n) where bits & ~mask == 0 {
                if (0..<(1 << n)).allSatisfy({ $0 & mask != bits || values[$0]! }) { blocks.append((mask, bits)) }
            }
        }
        let primes = blocks.filter { b in
            !blocks.contains { o in o.mask != b.mask && o.mask & ~b.mask == 0 && b.bits & o.mask == o.bits }
        }
        func covers(_ b: (mask: Int, bits: Int), _ v: Int) -> Bool { v & b.mask == b.bits }
        var best: [(mask: Int, bits: Int)] = primes
        if primes.count <= 16 {  // shortcut: past 16 blocks keep them all; still right, maybe not the shortest
            var bestCost = Int.max
            for subset in 1..<(1 << primes.count) {
                let chosen = primes.indices.filter { subset & (1 << $0) != 0 }.map { primes[$0] }
                guard ones.allSatisfy({ v in chosen.contains { covers($0, v) } }) else { continue }
                let cost = chosen.count * 100 + chosen.map { $0.mask.nonzeroBitCount }.reduce(0, +)
                if cost < bestCost { (best, bestCost) = (chosen, cost) }
            }
        }
        let terms = best.map { b -> (text: String, size: Int) in
            let literals = names.indices.filter { b.mask & (1 << (n - 1 - $0)) != 0 }
                .map { (b.bits & (1 << (n - 1 - $0)) != 0 ? "" : "¬") + show(names[$0]) }
            return (literals.joined(separator: " ∧ "), literals.count)
        }
        let answer = terms.count == 1 ? terms[0].text
            : terms.map { $0.size > 1 ? "(\($0.text))" : $0.text }.joined(separator: " ∨ ")
        steps.add("Group the true rows into as few blocks as possible. A letter that changes inside a block drops out", MathRow.text(answer))
        return plainSolution(s, steps, answer)
    }
}

// MARK: - Probability and statistics

extension MathSolver {

    fileprivate static func statisticsRequest(_ s: String) throws -> MathSolution? {
        let s = s.replacingOccurrences(of: "−", with: "-")
        if let found = try dataSummary(s) { return found }
        if let found = try regressionRequest(s) { return found }
        if let found = try binomialProbability(s) { return found }
        if let found = try normalProbability(s) { return found }
        if let found = try zScore(s) { return found }
        if let found = try drawProbability(s) { return found }
        return try probabilityRules(s)
    }

    private static let statNumber = #"(-?\d+(?:\.\d+)?(?:/\d+)?)"#

    /// 0.5 → 1/2, so probabilities come out exact.
    private static func exactNum(_ n: Num) -> Num {
        if n.rational == nil, let r = snappedRational(n.double) { return .exact(r) }
        return n
    }

    private static func dataValues(_ list: String) -> [Num]? {
        let pieces = list.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == " " }).map(String.init)
            .filter { !$0.isEmpty && $0 != "and" }
        guard pieces.count >= 2 else { return nil }
        var values: [Num] = []
        for piece in pieces {
            guard let v = plainNumber(piece) else { return nil }
            values.append(v)
        }
        return values
    }

    private static func statSolution(_ s: String, _ steps: StepList, _ answer: MathRow, notes: [String] = [], number: Num? = nil,
                                     value: Double? = nil) -> MathSolution {
        MathSolution(problem: MathRow.text(s), steps: steps.steps, answer: answer, answerText: answer.plainText,
                     notes: notes, value: value ?? number?.double, number: number)
    }

    // MARK: Mean, median, mode, range, variance, standard deviation

    private static func dataSummary(_ s: String) throws -> MathSolution? {
        guard let g = groups(#"^(?:the\s+)?(mean|average|median|mode|range|(?:population\s+|sample\s+)?(?:variance|standard\s+deviation))\s+(?:of\s+)?(?:the\s+)?(?:data(?:\s+set)?|numbers|values|scores)?\s*:?\s*(.+)$"#, s),
              let data = dataValues(g[1]) else { return nil }
        let kind = g[0].lowercased()
        var steps = StepList()
        let count = Num.integer(data.count)
        let sum = data.reduce(Num.zero) { $0.plus($1) }
        let mean = try sum.divided(by: count)
        let sorted = data.sorted { $0.double < $1.double }
        let list = { (v: [Num]) in v.map(\.plainText).joined(separator: ", ") }

        switch kind {
        case "mean", "average":
            steps.add("Add the \(data.count) numbers", MathRow.text(data.map(\.plainText).joined(separator: " + ") + " = " + sum.plainText))
            steps.add("Divide by \(data.count)", MathRow.text("\(sum.plainText)/\(data.count) = \(mean.plainText)"))
            return statSolution(s, steps, MathExpr.number(mean).row, number: mean)
        case "median":
            steps.add("Put them in order", MathRow.text(list(sorted)))
            let middle = data.count / 2
            if data.count % 2 == 1 {
                steps.add("The middle one (number \(middle + 1) of \(data.count))", MathRow.text(sorted[middle].plainText))
                return statSolution(s, steps, MathExpr.number(sorted[middle]).row, number: sorted[middle])
            }
            let median = try sorted[middle - 1].plus(sorted[middle]).divided(by: .integer(2))
            steps.add("An even count, so average the middle two",
                      MathRow.text("(\(sorted[middle - 1].plainText) + \(sorted[middle].plainText))/2 = \(median.plainText)"))
            return statSolution(s, steps, MathExpr.number(median).row, number: median)
        case "mode":
            var counts: [Num: Int] = [:]
            for v in data { counts[v, default: 0] += 1 }
            let most = counts.values.max() ?? 0
            steps.add("Count each value", MathRow.text(sorted.reduce(into: [Num]()) { if !$0.contains($1) { $0.append($1) } }
                .map { "\($0.plainText): \(counts[$0]!)" }.joined(separator: ", ")))
            guard most > 1 else {
                steps.add("Every value appears once", MathRow.text("No mode"))
                return statSolution(s, steps, MathRow.text("No mode"))
            }
            let modes = sorted.reduce(into: [Num]()) { if counts[$1] == most && !$0.contains($1) { $0.append($1) } }
            let text = modes.map(\.plainText).joined(separator: " and ")
            steps.add("Most often (\(most) times)", MathRow.text(text))
            return statSolution(s, steps, MathRow.text(text), number: modes.count == 1 ? modes[0] : nil)
        case "range":
            let range = sorted[sorted.count - 1].minus(sorted[0])
            steps.add("Largest minus smallest", MathRow.text("\(sorted[sorted.count - 1].plainText) − \(factorText(sorted[0])) = \(range.plainText)"))
            return statSolution(s, steps, MathExpr.number(range).row, number: range)
        default:
            let sample = kind.hasPrefix("sample")
            steps.add("Mean = \(sum.plainText)/\(data.count)", MathRow.text("x̄ = \(mean.plainText)"))
            let squares = data.map { $0.minus(mean).times($0.minus(mean)) }
            let total = squares.reduce(Num.zero) { $0.plus($1) }
            steps.add("Square each distance from the mean, then add", MathRow.text(list(squares) + " → \(total.plainText)"))
            let divisor = sample ? data.count - 1 : data.count
            let variance = try total.divided(by: .integer(divisor))
            steps.add(sample ? "A sample: divide by n − 1 = \(divisor)" : "Divide by n = \(divisor)",
                      MathRow.text("\(sample ? "s²" : "σ²") = \(total.plainText)/\(divisor) = \(variance.plainText)"))
            if kind.hasSuffix("variance") { return statSolution(s, steps, MathExpr.number(variance).row, number: variance) }
            let root = rootForm(variance)
            steps.add("Take the square root", MathRow.text(sample ? "s = " : "σ = ") + root.row)
            let value = variance.double.squareRoot()
            return statSolution(s, steps, root.row, notes: ["≈ \(NumberFormat.display(value))"], value: value)
        }
    }

    // MARK: Least-squares line

    private static func regressionRequest(_ s: String) throws -> MathSolution? {
        guard let g = groups(#"^(?:the\s+)?(?:linear\s+regression(?:\s+line|\s+equation)?|least[\s-]+squares?(?:\s+regression)?(?:\s+line)?|(?:line|equation)\s+of\s+best\s+fit|best[\s-]+fit\s+line|regression\s+line)\s*(?:for|of|through|with)?\s*(?:the\s+(?:data|points)\s*:?\s*)?(.+)$"#, s),
              let pts = points(in: g[0]), pts.count >= 2 else { return nil }
        let n = Num.integer(pts.count)
        func total(_ f: ((x: Num, y: Num)) -> Num) -> Num { pts.reduce(Num.zero) { $0.plus(f($1)) } }
        let sx = total { $0.x }, sy = total { $0.y }, sxy = total { $0.x.times($0.y) }
        let sxx = total { $0.x.times($0.x) }, syy = total { $0.y.times($0.y) }
        let below = n.times(sxx).minus(sx.times(sx))
        guard !below.isZero else { throw CalcError.syntax("Every x is the same, so the line would be vertical") }
        let top = n.times(sxy).minus(sx.times(sy))
        let m = try top.divided(by: below)
        let b = try sy.minus(m.times(sx)).divided(by: n)
        var steps = StepList()
        steps.add("Add up what the formulas need", MathRow.text("n = \(pts.count), Σx = \(sx.plainText), Σy = \(sy.plainText), Σxy = \(sxy.plainText), Σx² = \(sxx.plainText)"))
        steps.add("Slope m = (nΣxy − ΣxΣy)/(nΣx² − (Σx)²)", MathRow.text("m = \(top.plainText)/\(factorText(below)) = \(m.plainText)"))
        steps.add("Intercept b = (Σy − mΣx)/n", MathRow.text("b = \(b.plainText)"))
        let answer = MathExpr.equationRow(.variable("y"), linearExpression([(m, "x"), (b, nil)]))
        let spread = n.times(syy).minus(sy.times(sy))
        var notes = ["≈ y = \(NumberFormat.display(m.double))x \(b.isNegative ? "−" : "+") \(NumberFormat.display(abs(b.double)))"]
        if spread.double > 0 { notes.append("r ≈ \(NumberFormat.display((top.double / (below.double * spread.double).squareRoot() * 10000).rounded() / 10000))") }
        return statSolution(s, steps, answer, notes: notes)
    }

    // MARK: Binomial, normal and z-scores

    private static func binomialProbability(_ s: String) throws -> MathSolution? {
        guard s.contains("binomial"),
              let nText = groups(#"\bn\s*=\s*(\d+)"#, s)?.first, let n = Int(nText), n <= 1000,
              let pText = groups(#"\bp\s*=\s*"# + statNumber, s)?.first, let pRaw = plainNumber(pText),
              let t = groups(#"p\(\s*x\s*(=|≤|<=|<|≥|>=|>)\s*(\d+)\s*\)"#, s), let k = Int(t[1]) else { return nil }
        let p = exactNum(pRaw), q = Num.one.minus(p)
        let op = t[0]
        let ks = (0...n).filter { j in
            switch op {
            case "=": return j == k
            case "≤", "<=": return j <= k
            case "<": return j < k
            case "≥", ">=": return j >= k
            default: return j > k
            }
        }
        var steps = StepList()
        steps.add("P(X = k) = C(n, k)·pᵏ·(1 − p)ⁿ⁻ᵏ with n = \(n), p = \(p.plainText)", MathRow.text("1 − p = \(q.plainText)"))
        var total = Num.zero
        var shown: [String] = []
        for j in ks {
            guard let c = choose(n, j) else { throw CalcError.overflow }
            let term = try Num.integer(c).times(p.raised(to: .integer(j))).times(q.raised(to: .integer(n - j)))
            total = total.plus(term)
            let (pt, qt) = (p.isExactNonInteger ? "(\(p.plainText))" : p.plainText, q.isExactNonInteger ? "(\(q.plainText))" : q.plainText)
            if shown.count < 6 { shown.append("P(X = \(j)) = \(c) × \(pt)^\(j) × \(qt)^\(n - j) = \(term.plainText)") }
        }
        steps.add(ks.count == 1 ? "Put in k = \(k)" : "Add the cases k = " + ks.map(String.init).prefix(6).joined(separator: ", ") + (ks.count > 6 ? ", …" : ""),
                  MathRow.text(shown.joined(separator: ";  ")))
        let opText = ["<=": "≤", ">=": "≥"][op] ?? op
        let answer = MathRow.text("P(X \(opText) \(k)) = ") + MathExpr.number(total).row
        return statSolution(s, steps, answer, notes: ["≈ \(NumberFormat.display(total.double))"], number: total)
    }

    private static func normalProbability(_ s: String) throws -> MathSolution? {
        guard s.contains("normal"),
              let meanText = groups(#"(?:mean|μ|mu)\s*(?:of|is|=|:)?\s*"# + statNumber, s)?.first, let mu = plainNumber(meanText)?.double,
              let sdText = groups(#"(?:standard\s+deviation|sd|σ|sigma)\s*(?:of|is|=|:)?\s*"# + statNumber, s)?.first,
              let sigma = plainNumber(sdText)?.double, sigma > 0 else { return nil }
        var low = -Double.infinity, high = Double.infinity
        var label = ""
        if let g = groups(#"p\(\s*"# + statNumber + #"\s*(?:<|≤|<=)\s*x\s*(?:<|≤|<=)\s*"# + statNumber + #"\s*\)"#, s),
           let a = plainNumber(g[0])?.double, let b = plainNumber(g[1])?.double {
            (low, high, label) = (a, b, "P(\(g[0]) < X < \(g[1]))")
        } else if let g = groups(#"p\(\s*x\s*(<|≤|<=|>|≥|>=)\s*"# + statNumber + #"\s*\)"#, s), let a = plainNumber(g[1])?.double {
            let below = g[0].hasPrefix("<") || g[0] == "≤"
            if below { high = a } else { low = a }
            label = "P(X \(below ? "<" : ">") \(g[1]))"
        } else { return nil }
        var steps = StepList()
        func z(_ x: Double) -> Double {
            let value = (x - mu) / sigma
            steps.add("z = (x − μ)/σ", MathRow.text("z = (\(NumberFormat.display(x)) − \(NumberFormat.display(mu)))/\(NumberFormat.display(sigma)) = \(NumberFormat.display(value))"))
            return value
        }
        func phi(_ z: Double) -> Double { 0.5 * (1 + erf(z / 2.0.squareRoot())) }
        let lowPart = low.isFinite ? phi(z(low)) : 0
        let highPart = high.isFinite ? phi(z(high)) : 1
        let p = highPart - lowPart
        let text = String(format: "%.4f", p)
        steps.add(low.isFinite && high.isFinite ? "Area between the two z values under the bell curve"
                  : high.isFinite ? "Area to the left of z under the bell curve" : "Area to the right of z: 1 minus the area to the left",
                  MathRow.text("\(label) ≈ \(text)"))
        return statSolution(s, steps, MathRow.text("\(label) ≈ \(text)"), value: p)
    }

    private static func zScore(_ s: String) throws -> MathSolution? {
        guard let g = groups(#"z[\s-]*score\s+(?:of|for)\s+(?:x\s*=\s*)?"# + statNumber, s), let x = plainNumber(g[0]),
              let mt = groups(#"(?:mean|μ)\s*(?:of|is|=|:)?\s*"# + statNumber, s)?.first, let mu = plainNumber(mt),
              let st = groups(#"(?:standard\s+deviation|sd|σ)\s*(?:of|is|=|:)?\s*"# + statNumber, s)?.first, let sigma = plainNumber(st),
              !sigma.isZero else { return nil }
        let z = try x.minus(mu).divided(by: sigma)
        var steps = StepList()
        steps.add("z = (x − μ)/σ", MathRow.text("z = (\(x.plainText) − \(factorText(mu)))/\(sigma.plainText) = \(z.plainText)"))
        let side = z.isNegative ? "below" : "above"
        return statSolution(s, steps, MathRow.text("z = ") + MathExpr.number(z).row,
                            notes: ["\(NumberFormat.display(abs(z.double))) standard deviations \(side) the mean"], number: z)
    }

    // MARK: Drawing from a bag, and the addition and multiplication rules

    private static func drawProbability(_ s: String) throws -> MathSolution? {
        let words = ["a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5]
        guard let g = groups(#"\b(?:drawing|draw|drawn|picking|pick|choosing|choose|selecting|select|getting|get)\s+(a|an|one|two|three|four|five|\d+)\s+([a-z]+)"#, s),
              let r = Int(g[0]) ?? words[g[0]], r >= 1,
              let clause = groups(#"\b(?:has|contains|holds|there\s+are)\s+([^.]+)"#, s)?.first,
              let regex = try? NSRegularExpression(pattern: #"(\d+)\s+([a-z]+)"#) else { return nil }
        var counts: [(String, Int)] = []
        for match in regex.matches(in: clause, range: NSRange(clause.startIndex..., in: clause)) {
            guard let a = Range(match.range(at: 1), in: clause), let b = Range(match.range(at: 2), in: clause), let k = Int(clause[a]) else { continue }
            counts.append((String(clause[b]), k))
        }
        let color = g[1].hasSuffix("s") && !counts.contains(where: { $0.0 == g[1] }) ? String(g[1].dropLast()) : g[1]
        guard counts.count >= 2, let k = counts.first(where: { $0.0 == color })?.1 else { return nil }
        let total = counts.reduce(0) { $0 + $1.1 }
        let replaced = s.contains("with replacement") && !s.contains("without")
        guard replaced || r <= k else { return nil }
        var steps = StepList()
        steps.add("\(total) in all, \(k) \(color)", MathRow.text(counts.map { "\($0.1) \($0.0)" }.joined(separator: " + ") + " = \(total)"))
        var p = Num.one
        var factors: [String] = []
        for i in 0..<r {
            let top = replaced ? k : k - i, bottom = replaced ? total : total - i
            p = p.times(.exact(Rational(top, bottom) ?? Rational(0)))
            factors.append("\(top)/\(bottom)")
        }
        steps.add(r == 1 ? "\(k) of the \(total) are \(color)"
                  : replaced ? "Each draw goes back in, so every draw is \(k)/\(total); multiply"
                  : "Each draw leaves one fewer \(color) and one fewer in all; multiply",
                  MathRow.text(factors.joined(separator: " × ") + " = \(p.plainText)"))
        return statSolution(s, steps, MathExpr.number(p).row, notes: ["≈ \(NumberFormat.display(p.double))"], number: p)
    }

    /// "a and b" → a∩b, "a or b" → a∪b, "a given b" → a|b, "not a" or a' → ¬a; a∩b and a∪b in letter order.
    private static func eventKey(_ e: String) -> String {
        var t = e.replacingOccurrences(of: " ", with: "")
        for (word, symbol) in [("given", "|"), ("and", "∩"), ("or", "∪"), ("not", "¬"), ("&", "∩")] {
            t = t.replacingOccurrences(of: word, with: symbol)
        }
        if let g = groups(#"^([a-z])['′ᶜ]$"#, t) { return "¬" + g[0] }
        if let g = groups(#"^([a-z])([∩∪])([a-z])$"#, t), g[0] > g[2] { return g[2] + g[1] + g[0] }
        return t
    }

    private static func probabilityRules(_ s: String) throws -> MathSolution? {
        guard s.contains("p("), let target = groups(#"p\(([^)=]*)\)\s*$"#, s)?.first,
              let regex = try? NSRegularExpression(pattern: #"p\(([^)]*)\)\s*=\s*"# + statNumber) else { return nil }
        var known: [String: Num] = [:]
        var decimals = false
        for match in regex.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
            guard let a = Range(match.range(at: 1), in: s), let b = Range(match.range(at: 2), in: s),
                  let v = plainNumber(String(s[b])) else { continue }
            decimals = decimals || s[b].contains(".")
            known[eventKey(String(s[a]))] = exactNum(v)
        }
        let goal = eventKey(target)
        guard !known.isEmpty, known[goal] == nil else { return nil }
        let independent = s.contains("independent")
        let exclusive = s.contains("mutually exclusive") || s.contains("disjoint")
        var steps = StepList()
        func up(_ k: String) -> String { k.uppercased() }
        func show(_ n: Num) -> String { decimals ? NumberFormat.display(n.double) : n.plainText }
        func single(_ a: String) -> Num? {
            if let v = known[a] { return v }
            if let v = known["¬" + a] {
                let value = Num.one.minus(v)
                steps.add("P(\(up(a))) = 1 − P(not \(up(a)))", MathRow.text("1 − \(show(v)) = \(show(value))"))
                return value
            }
            return nil
        }
        func both(_ a: String, _ b: String) -> Num? {
            let key = a < b ? a + "∩" + b : b + "∩" + a
            if let v = known[key] { return v }
            if exclusive {
                steps.add("Mutually exclusive, so they can't both happen", MathRow.text("P(\(up(a)) and \(up(b))) = 0"))
                return .zero
            }
            if let pb = known["\(a)|\(b)"], let b0 = single(b) {
                let v = pb.times(b0)
                steps.add("P(\(up(a)) and \(up(b))) = P(\(up(a)) | \(up(b)))·P(\(up(b)))", MathRow.text("\(show(pb)) × \(show(b0)) = \(show(v))"))
                return v
            }
            if let pa = known["\(b)|\(a)"], let a0 = single(a) {
                let v = pa.times(a0)
                steps.add("P(\(up(a)) and \(up(b))) = P(\(up(b)) | \(up(a)))·P(\(up(a)))", MathRow.text("\(show(pa)) × \(show(a0)) = \(show(v))"))
                return v
            }
            if let union = known[a < b ? a + "∪" + b : b + "∪" + a], let a0 = single(a), let b0 = single(b) {
                let v = a0.plus(b0).minus(union)
                steps.add("P(\(up(a)) and \(up(b))) = P(\(up(a))) + P(\(up(b))) − P(\(up(a)) or \(up(b)))",
                          MathRow.text("\(show(a0)) + \(show(b0)) − \(show(union)) = \(show(v))"))
                return v
            }
            if independent, let a0 = single(a), let b0 = single(b) {
                let v = a0.times(b0)
                steps.add("Independent, so multiply", MathRow.text("P(\(up(a)) and \(up(b))) = \(show(a0)) × \(show(b0)) = \(show(v))"))
                return v
            }
            return nil
        }
        var result: Num?
        if let g = groups(#"^([a-z])∪([a-z])$"#, goal), let a0 = single(g[0]), let b0 = single(g[1]), let ab = both(g[0], g[1]) {
            result = a0.plus(b0).minus(ab)
            steps.add("Addition rule: P(\(up(g[0])) or \(up(g[1]))) = P(\(up(g[0]))) + P(\(up(g[1]))) − P(\(up(g[0])) and \(up(g[1])))",
                      MathRow.text("\(show(a0)) + \(show(b0)) − \(show(ab)) = \(show(result!))"))
        } else if let g = groups(#"^([a-z])∩([a-z])$"#, goal) {
            result = both(g[0], g[1])
        } else if let g = groups(#"^([a-z])\|([a-z])$"#, goal) {
            if independent, let a0 = single(g[0]) {
                steps.add("Independent, so knowing \(up(g[1])) doesn't change it", MathRow.text("P(\(up(g[0])) | \(up(g[1]))) = \(show(a0))"))
                result = a0
            } else if let ab = both(g[0], g[1]), let b0 = single(g[1]), !b0.isZero {
                result = try ab.divided(by: b0)
                steps.add("P(\(up(g[0])) | \(up(g[1]))) = P(\(up(g[0])) and \(up(g[1])))/P(\(up(g[1])))",
                          MathRow.text("\(show(ab))/\(show(b0)) = \(show(result!))"))
            }
        } else if let g = groups(#"^¬([a-z])$"#, goal), let a0 = known[g[0]] {
            result = Num.one.minus(a0)
            steps.add("Complement: P(not \(up(g[0]))) = 1 − P(\(up(g[0])))", MathRow.text("1 − \(show(a0)) = \(show(result!))"))
        } else if let a0 = single(goal), goal.count == 1 {
            result = a0
        }
        guard let value = result else { return nil }
        return statSolution(s, steps, MathRow.text(show(value)), number: value)
    }
}

// MARK: - Word problems: mixture, work, distance, interest, age, consecutive integers, numbers, rectangles

extension MathSolver {

    /// What the words say, the equation they make, and how to word the answer from its solution.
    private typealias WordSetup = (setup: [(String, String)], equation: String, answer: (Num) -> String)

    fileprivate static func wordProblemRequest(_ s: String) throws -> MathSolution? {
        if let found = interestProblem(s) { return found }
        guard let w = wordSetup(s) else { return nil }
        let solved = try solve(w.equation)
        guard let value = solved.number else { return nil }
        var steps = StepList()
        for (why, math) in w.setup { steps.add(why, MathRow.text(math)) }
        steps.add("The equation", MathRow.text(w.equation))
        for step in solved.steps { steps.add(step.explanation, step.math) }
        let answer = w.answer(value)
        return MathSolution(problem: MathRow.text(s), steps: steps.steps, answer: MathRow.text(answer), answerText: answer,
                            value: value.double, number: value)
    }

    private static let wordNumber = #"(\d+(?:\.\d+)?)"#
    private static let smallNumbers = ["a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6,
                                       "seven": 7, "eight": 8, "nine": 9, "ten": 10]

    /// "twice" → 2, "half" → 1/2, "3 times" or "three times" → 3.
    private static func timesValue(_ text: String) -> String? {
        if text == "twice" { return "2" }
        if text == "half" { return "1/2" }
        guard let first = text.split(separator: " ").first.map(String.init) else { return nil }
        return Int(first).map(String.init) ?? smallNumbers[first].map(String.init)
    }

    private static func wordSetup(_ s: String) -> WordSetup? {
        let n = wordNumber
        let speed = #"\s*(mph|km/h|kph|miles\s+per\s+hour|kilometers\s+per\s+hour|m/s|ft/s)"#

        // Mixture: pure amount before = pure amount after.
        if let g = groups(#"how\s+(?:many|much)\s+(\w+)\s+of\s+(?:a\s+|an\s+)?"# + n + #"\s*%.*?\bmix(?:ed)?\s+with\s+"# + n
                          + #"\s+(?:\w+\s+)?of\s+(?:a\s+|an\s+)?"# + n + #"\s*%.*?\b(?:make|get|produce|obtain|give|form)\s+(?:a\s+|an\s+)?"# + n + #"\s*%"#, s) {
            let (unit, p1, amount, p2, p3) = (g[0], g[1], g[2], g[3], g[4])
            return ([("Let x = \(unit) of the \(p1)% one. The pure part before mixing equals the pure part after", "\(p1)% of x + \(p2)% of \(amount) = \(p3)% of (x + \(amount))"),
                     ("Multiply by 100 to clear the percents", "\(p1)x + \(p2) × \(amount) = \(p3)(x + \(amount))")],
                    "\(p1)x + \(p2) × \(amount) = \(p3)(x + \(amount))", { "x = \($0.plainText) \(unit)" })
        }

        // Work: each does 1/a of the job per hour; together the parts make one job.
        if s.contains("together"),
           let g = groups(#"\bcan\s+.*?\bin\s+"# + n + #"\s+(hours?|minutes?|days?|weeks?).*?\bcan\s+.*?\bin\s+"# + n + #"\s+(?:hours?|minutes?|days?|weeks?)"#, s) {
            let (a, unit, b) = (g[0], g[1], g[2])
            let one = unit.hasSuffix("s") ? String(unit.dropLast()) : unit
            return ([("In t \(one)s together, one does t/\(a) of the job and the other t/\(b)", "t/\(a) + t/\(b)"),
                     ("The two parts make one whole job", "= 1")],
                    "t/\(a) + t/\(b) = 1", { "t = \($0.plainText) \($0.isOne ? one : one + "s")" })
        }

        // Two travellers: apart (or together) at the sum of the speeds, or the difference going the same way.
        if let g = groups(#"\b(opposite\s+directions?|toward(?:s)?\s+each\s+other|same\s+direction)\b.*?\bat\s+"# + n + #"(?:"# + speed + #")?\s+and\s+"# + n
                          + #"(?:"# + speed + #")?.*?\b"# + n + #"\s+(?:miles|km|kilometers|meters|m)\s+apart"#, s),
           let r1 = Double(g[1]), let r2 = Double(g[3]) {
            let same = g[0].hasPrefix("same")
            let (fast, slow) = r1 >= r2 ? (g[1], g[3]) : (g[3], g[1])
            let unit = g[4].hasSuffix("/s") ? "seconds" : "hours"
            return ([(same ? "Same direction: the gap grows by the difference of the speeds" : "The gap changes by the sum of the speeds", same ? "\(fast) − \(slow)" : "\(g[1]) + \(g[3])"),
                     ("Distance = speed × time", "d = rt")],
                    same ? "\(fast)t − \(slow)t = \(g[5])" : "\(g[1])t + \(g[3])t = \(g[5])", { "t = \($0.plainText) \(unit)" })
        }

        // One trip: d = rt.
        let moves = #"\b(?:travels|travelled|traveled|drives|drove|goes|went|walks|walked|runs|ran|rides|rode|flies|flew|covers)\s+"#
        if let g = groups(moves + n + #"\s+(miles|km|kilometers|meters|feet)\s+at\s+(?:a\s+(?:speed|rate)\s+of\s+)?"# + n + speed, s) {
            let unit = g[3].hasSuffix("/s") ? "seconds" : "hours"
            return ([("Distance = speed × time", "d = rt")], "\(g[2])t = \(g[0])", { "t = \($0.plainText) \(unit)" })
        }
        if let g = groups(moves + n + #"\s+(miles|km|kilometers|meters|feet)\s+in\s+"# + n + #"\s+(hours?|minutes?|seconds?)"#, s) {
            let per = g[3].hasSuffix("s") ? String(g[3].dropLast()) : g[3]
            return ([("Distance = speed × time", "d = rt")], "\(g[2])r = \(g[0])", { "r = \($0.plainText) \(g[1]) per \(per)" })
        }

        // Age: now parent = k₁·child; in (or ago) N years parent ± N = k₂(child ± N).
        let times = #"(twice|half|(?:\d+|two|three|four|five|six|seven|eight|nine|ten)\s+times)"#
        if let g = groups(#"\bis\s+"# + times + #"\s+as\s+old\s+as\s+(?:his|her|their|the)?\s*(\w+).*?\b(?:in\s+(\d+)\s+years?|(\d+)\s+years?\s+ago)\b.*?\b(?:will\s+be|was|were)\s+"# + times + #"\s+as\s+old"#, s),
           let k1 = timesValue(g[0]), let k2 = timesValue(g[4]) {
            let child = g[1]
            let (sign, years) = g[2].isEmpty ? ("−", g[3]) : ("+", g[2])
            return ([("Let c = the \(child)'s age now, so the other is \(k1)c", "\(k1)c"),
                     (g[2].isEmpty ? "\(years) years ago both were \(years) younger" : "In \(years) years both are \(years) older", "\(k1)c \(sign) \(years) = \(k2)(c \(sign) \(years))")],
                    "\(k1)c \(sign) \(years) = \(k2)(c \(sign) \(years))", { "\(child.prefix(1).uppercased() + child.dropFirst()) = \($0.plainText) years old" })
        }

        // Consecutive integers: n, n + 1, … (n + 2, n + 4, … for even or odd).
        if let g = groups(#"\bsum\s+of\s+(two|three|four|five|six|\d+)\s+consecutive\s+(even\s+|odd\s+)?(?:integers|numbers|whole\s+numbers)\s+is\s+(-?\d+)"#, s),
           let k = Int(g[0]) ?? smallNumbers[g[0]], (2...6).contains(k) {
            let kind = g[1].trimmingCharacters(in: .whitespaces)
            let gap = kind.isEmpty ? 1 : 2
            let terms = (0..<k).map { $0 == 0 ? "n" : "(n + \($0 * gap))" }
            return ([("Call the first one n; the next ones go up by \(gap)", terms.joined(separator: ", "))],
                    terms.joined(separator: " + ") + " = \(g[2])", { value in
                        guard let first = value.integer, kind.isEmpty || abs(first % 2) == (kind == "even" ? 0 : 1) else {
                            return "No such integers"
                        }
                        let all = (0..<k).map { String(first + $0 * gap) }
                        return all.dropLast().joined(separator: ", ") + " and " + all[all.count - 1]
                    })
        }

        // Rectangle: length = k·width ± d, perimeter = 2(length + width).
        if let g = groups(#"\blength\s+(?:of\s+(?:a|the)\s+rectangle\s+)?is\s+"# + n + #"\s+(more|less)\s+than\s+(?:(twice|(?:\d+|two|three|four|five)\s+times)\s+)?(?:its|the)\s+width.*?\bperimeter\s+(?:is|of)\s+"# + n, s) {
            let k = g[2].isEmpty ? "" : (timesValue(g[2]) ?? "")
            let length = "\(k)w \(g[1] == "more" ? "+" : "−") \(g[0])"
            let wantLength = s.range(of: #"\b(?:find|what\s+is)\s+(?:the\s+)?length\b"#, options: .regularExpression) != nil
            return ([("Let w = the width, so the length is \(length)", "ℓ = \(length)"),
                     ("Perimeter = 2(length + width)", "2(\(length)) + 2w = \(g[3])")],
                    "2(\(length)) + 2w = \(g[3])", { w in
                        guard wantLength, let kv = plainNumber(k.isEmpty ? "1" : k), let d = plainNumber(g[0]) else { return "Width = \(w.plainText)" }
                        return "Length = \(w.times(kv).plus(g[1] == "more" ? d : d.negated).plainText)"
                    })
        }

        // "A number increased by 7 is 19": turn the words into symbols.
        if let first = s.components(separatedBy: ". ").first, first.range(of: #"\b(?:a|the)\s+number\b"#, options: .regularExpression) != nil {
            var t = first
            for (pattern, symbol) in [
                (#"\b(?:a|the)\s+number\b"#, "x"),
                (#"\btwice\s+x\b"#, "2x"), (#"\bhalf\s+(?:of\s+)?x\b"#, "x/2"), (#"(\d+)\s+times\s+x\b"#, "$1x"),
                (#"(\d+(?:\.\d+)?)\s+more\s+than\s+(\d*x)"#, "$2 + $1"), (#"(\d+(?:\.\d+)?)\s+less\s+than\s+(\d*x)"#, "$2 − $1"),
                (#"\b(?:increased\s+by|plus|added\s+to)\b"#, "+"), (#"\b(?:decreased\s+by|reduced\s+by|minus)\b"#, "−"),
                (#"\b(?:multiplied\s+by|times)\b"#, "×"), (#"\bdivided\s+by\b"#, "/"),
                (#"\b(?:is\s+equal\s+to|equals|is|gives|results\s+in)\b"#, "="),
            ] {
                t = replacingMatches(of: pattern, in: t, with: symbol)
            }
            guard t.allSatisfy({ "0123456789x+−-×/=.() ".contains($0) }), t.filter({ $0 == "=" }).count == 1, t.contains("x") else { return nil }
            return ([("Write the words as symbols, with x for the number", t)], t, { "Number = \($0.plainText)" })
        }
        return nil
    }

    /// $1,123.60; whole amounts without cents.
    private static func moneyText(_ x: Double) -> String {
        let rounded = (x * 100).rounded() / 100
        return "$" + rounded.formatted(.number.precision(.fractionLength(rounded == rounded.rounded() ? 0 : 2)))
    }

    private static func interestProblem(_ s: String) -> MathSolution? {
        let money = #"\$\s*(\d[\d,]*(?:\.\d+)?)|(\d[\d,]*(?:\.\d+)?)\s+dollars"#
        func amount(_ g: [String]) -> Double? { Double((g[0].isEmpty ? g[1] : g[0]).replacingOccurrences(of: ",", with: "")) }
        var steps = StepList()
        let wantsTotal = s.range(of: #"\b(?:total|amount|worth|balance|value|how\s+much\s+(?:money\s+)?(?:is|will)\s+(?:there|it|be))\b"#, options: .regularExpression) != nil

        if s.contains("simple interest"),
           let m = groups("(?:" + money + ")", s), let p = amount(m),
           let r = groups(#"\bat\s+"# + wordNumber + #"\s*%"#, s)?.first.flatMap({ Double($0) }),
           let t = groups(#"\bfor\s+"# + wordNumber + #"\s+years?"#, s)?.first.flatMap({ Double($0) }) {
            let interest = p * r / 100 * t
            steps.add("Simple interest: I = Prt, with r = \(NumberFormat.display(r))% = \(NumberFormat.display(r / 100))",
                      MathRow.text("I = \(moneyText(p)) × \(NumberFormat.display(r / 100)) × \(NumberFormat.display(t)) = \(moneyText(interest))"))
            if wantsTotal && !s.contains("interest on") {
                steps.add("Add it to the starting amount", MathRow.text("A = \(moneyText(p)) + \(moneyText(interest)) = \(moneyText(p + interest))"))
                return MathSolution(problem: MathRow.text(s), steps: steps.steps, answer: MathRow.text("A = \(moneyText(p + interest))"),
                                    answerText: "A = \(moneyText(p + interest))", value: p + interest)
            }
            return MathSolution(problem: MathRow.text(s), steps: steps.steps, answer: MathRow.text("Interest = \(moneyText(interest))"),
                                answerText: "Interest = \(moneyText(interest))", value: interest)
        }

        guard let c = groups("(?:" + money + #")\s+(?:is\s+|are\s+|was\s+)?(?:invested|deposited|put|placed|saved)\b.*?\bat\s+"# + wordNumber
                             + #"\s*%.*?\b(annually|yearly|semi-?annually|twice\s+a\s+year|quarterly|monthly|weekly|daily|continuously)\b.*?\bfor\s+"# + wordNumber + #"\s+years?"#, s),
              let p = amount(c), let r = Double(c[2]), let t = Double(c[4]) else { return nil }
        let rate = r / 100
        let a: Double
        if c[3] == "continuously" {
            a = p * exp(rate * t)
            steps.add("Compounded continuously: A = Pe^(rt)", MathRow.text("A = \(moneyText(p)) × e^(\(NumberFormat.display(rate)) × \(NumberFormat.display(t)))"))
        } else {
            let perYear: Double = ["annually": 1, "yearly": 1, "quarterly": 4, "monthly": 12, "weekly": 52, "daily": 365][c[3]] ?? 2
            a = p * pow(1 + rate / perYear, perYear * t)
            steps.add("Compound interest: A = P(1 + r/n)^(nt), with n = \(NumberFormat.display(perYear)) a year",
                      MathRow.text("A = \(moneyText(p))(1 + \(NumberFormat.display(rate))/\(NumberFormat.display(perYear)))^(\(NumberFormat.display(perYear * t)))"))
        }
        steps.add("Work it out and round to the cent", MathRow.text("A ≈ \(moneyText(a))"))
        if s.range(of: #"\b(?:how\s+much\s+interest|interest\s+earned|the\s+interest)\b"#, options: .regularExpression) != nil {
            steps.add("Interest = A − P", MathRow.text("\(moneyText(a)) − \(moneyText(p)) = \(moneyText(a - p))"))
            return MathSolution(problem: MathRow.text(s), steps: steps.steps, answer: MathRow.text("Interest = \(moneyText(a - p))"),
                                answerText: "Interest = \(moneyText(a - p))", value: a - p)
        }
        return MathSolution(problem: MathRow.text(s), steps: steps.steps, answer: MathRow.text("A = \(moneyText(a))"),
                            answerText: "A = \(moneyText(a))", value: a)
    }
}
