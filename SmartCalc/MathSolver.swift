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
        let prepared = prepare(text)
        if let calculusSolution = try calculus(prepared) { return calculusSolution }
        if let systemSolution = try system(prepared) { return systemSolution }
        if let inequalitySolution = try inequality(prepared) { return inequalitySolution }
        if let trigSolution = try trig(prepared) { return trigSolution }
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
            return try solveEquation(MathParser.parse(leftText), MathParser.parse(rightText))
        default:
            throw CalcError.syntax("Use just one = sign")
        }
    }

    /// Solves what was built on the calculator keypad.
    static func solve(editor row: EditRow) throws -> MathSolution {
        // d/dx, ∫, min and max keys start the problem; those go through the text solver.
        let text = row.linearText
        if ["d/d", "∫", "min ", "max "].contains(where: { text.hasPrefix($0) }) {
            return try solve(text)
        }
        let sides = row.linearText.split(separator: "=", omittingEmptySubsequences: false).map(String.init)
        switch sides.count {
        case 1:
            return try solveExpression(MathParser.parse(sides[0]))
        case 2:
            guard !sides[0].isEmpty, !sides[1].isEmpty else {
                throw CalcError.syntax("Write something on both sides of =")
            }
            return try solveEquation(MathParser.parse(sides[0]), MathParser.parse(sides[1]))
        default:
            throw CalcError.syntax("Use just one = sign")
        }
    }

    static func solveExpression(_ expression: MathExpr) throws -> MathSolution {
        let names = expression.variables
        guard names.count <= 1 else { throw CalcError.syntax("Use just one letter, like x") }
        if let name = names.first {
            return try simplify(expression, variable: name)
        }
        return try calculate(expression)
    }

    /// Turns dictated or loosely written problems into math: "two x plus three equals eleven" → "2 x + 3 = 11".
    static func prepare(_ text: String) -> String {
        var s = SmartParser.numbersFromWords(text.lowercased())
        let rules: [(String, String)] = [
            // Typed the textbook/LaTeX way: x^{3} → x^3, other {…} → (…).
            (#"\^\{\s*(\d+)\s*\}"#, "^$1"),
            (#"\{"#, "("),
            (#"\}"#, ")"),
            (#"^\s*(?:solve|simplify|factorise|factorize|factor|expand|calculate|work out|what is|what's|whats)\s*:?\s*"#, ""),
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
            (#"\bis\b"#, " = "),
            (#"\bsquare root of\b"#, " √"),
            (#"\bto the power of\b"#, " ^ "),
            (#"\bsquared\b"#, "²"),
            (#"\bcubed\b"#, "³"),
            (#"\b(?:multiplied by|times)\b"#, " × "),
            (#"\b(?:divided by|over)\b"#, " / "),
            (#"\bplus\b"#, " + "),
            (#"\bminus\b"#, " − "),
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
            notes: notes(for: value),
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
                case .group, .root, .fraction: deeper += 1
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
        case .power, .root, .fraction: return 4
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
        let written = baseText + (superscriptText(exponent.plainText) ?? "^\(exponent.plainText)")
        let explanation: String
        if let k = exponent.integer, (2...5).contains(k), base.integer != nil || base.isExactNonInteger {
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
        }
    }

    static func notes(for value: Num) -> [String] {
        guard case .exact(let r) = value, !r.isInteger else { return [] }
        var notes = ["≈ " + NumberFormat.approximate(r.doubleValue)]
        if let mixed = r.mixedNumberText { notes.append("Mixed number: " + mixed) }
        return notes
    }

    // MARK: Equations

    static func solveEquation(_ left: MathExpr, _ right: MathExpr) throws -> MathSolution {
        let names = left.variables.union(right.variables)
        guard names.count <= 1 else { throw CalcError.syntax("Use just one letter, like x") }
        let problem = MathExpr.equationRow(left, right)
        guard let v = names.first else {
            return try checkEquality(left, right, problem: problem)
        }
        // (x + 8)² = 36 or 3(x − 15)² = 6: take square roots rather than multiplying out.
        if let squared = try squareRootMethod(left, right, variable: v, problem: problem) {
            return squared
        }

        let leftPoly = try polynomial(left, variable: v)
        let rightPoly = try polynomial(right, variable: v)
        var steps = StepList()
        let tidy = MathExpr.equationRow(leftPoly.expression(v), rightPoly.expression(v))
        if tidy != problem {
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
                return noSolution("No real solution", problem: problem, steps: steps)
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
            return noSolution("No real solution", problem: problem, steps: steps)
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

    private static func rootsSolution(problem: MathRow, steps: StepList, variable v: String, roots: [Num]) -> MathSolution {
        var unique: [Num] = []
        for root in roots.sorted(by: { $0.double < $1.double })
        where !unique.contains(where: { abs($0.double - root.double) < 1e-12 }) {
            unique.append(root)
        }
        var answer = MathRow()
        for (index, root) in unique.enumerated() {
            if index > 0 { answer = answer + MathRow.text(" or ") }
            answer = answer + MathExpr.equationRow(.variable(v), .number(root))
        }
        let approximations = unique.compactMap { root -> String? in
            guard root.isExactNonInteger else { return nil }
            return "\(v) ≈ \(NumberFormat.approximate(root.double))"
        }
        return MathSolution(problem: problem, steps: steps.steps, answer: answer, answerText: answer.plainText,
                            notes: approximations, value: unique.first?.double, number: unique.first)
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
        let roots = findRoots(p, variable: v, steps: &steps)
        guard !roots.isEmpty else {
            steps.add("No real number makes it 0", MathRow.text("No real solution"))
            return MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text("No real solution"),
                                answerText: "No real solution")
        }
        return rootsSolution(problem: problem, steps: steps, variable: v, roots: roots)
    }

    /// The real roots of p, exact where possible: factor out x, then try fraction roots
    /// (the rational root test), then the quadratic formula, then narrow in numerically.
    private static func findRoots(_ p: Poly, variable v: String, steps: inout StepList) -> [Num] {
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
            }
        default:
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
        guard text.filter({ $0 == "=" }).count == 2 else { return nil }
        let parts = replacingMatches(of: #"\s*(?:,|;|\band\b)\s*"#, in: text, with: "\u{1}")
            .split(separator: "\u{1}").map { String($0) }.filter { $0.contains("=") }
        guard parts.count == 2 else { return nil }

        var equations: [(left: MathExpr, right: MathExpr, form: Linear)] = []
        for part in parts {
            let sides = part.split(separator: "=", omittingEmptySubsequences: false).map(String.init)
            guard sides.count == 2, !sides[0].trimmingCharacters(in: .whitespaces).isEmpty,
                  !sides[1].trimmingCharacters(in: .whitespaces).isEmpty
            else { throw CalcError.syntax("Write each equation like 2x + y = 5") }
            let left = try MathParser.parse(sides[0])
            let right = try MathParser.parse(sides[1])
            let form = try linear(left).plus(linear(right).scaled(by: Num.integer(-1)))
            equations.append((left, right, form))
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
        let leftPoly = try polynomial(left, variable: v)
        let rightPoly = try polynomial(right, variable: v)
        var steps = StepList()

        func row(_ l: MathExpr, _ r: Relation, _ rightSide: MathExpr) -> MathRow {
            l.row + MathRow.text(" \(r.rawValue) ") + rightSide.row
        }
        func finish(_ text: String, value: Num? = nil) -> MathSolution {
            MathSolution(problem: problem, steps: steps.steps, answer: MathRow.text(text), answerText: text,
                         value: value?.double, number: value)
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
            return noSolution("No real solution", problem: problem, steps: steps)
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
