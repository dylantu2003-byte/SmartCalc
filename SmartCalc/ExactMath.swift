import Foundation

/// An exact fraction in lowest terms with a positive bottom number, like 5/6 or −3/4.
struct Rational: Hashable {
    let numerator: Int
    let denominator: Int

    init?(_ numerator: Int, _ denominator: Int) {
        guard denominator != 0, numerator != .min, denominator != .min else { return nil }
        let divisor = Rational.gcd(abs(numerator), abs(denominator))
        let sign = denominator < 0 ? -1 : 1
        self.numerator = sign * (numerator / divisor)
        self.denominator = abs(denominator) / divisor
    }

    init(_ integer: Int) {
        numerator = integer
        denominator = 1
    }

    private init(reduced numerator: Int, denominator: Int) {
        self.numerator = numerator
        self.denominator = denominator
    }

    /// Reads a decimal exactly: "3.25" → 13/4.
    init?(decimal text: String) {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2 else { return nil }
        let whole = String(parts[0])
        let fractionDigits = parts.count == 2 ? String(parts[1]) : ""
        let digits = whole + fractionDigits
        guard !digits.isEmpty, digits.count <= 15,
              digits.allSatisfy({ $0.isASCII && $0.isNumber }),
              let value = Int(digits)
        else { return nil }
        var scale = 1
        for _ in 0..<fractionDigits.count { scale *= 10 }
        self.init(value, scale)
    }

    var isInteger: Bool { denominator == 1 }
    var isNegative: Bool { numerator < 0 }
    var doubleValue: Double { Double(numerator) / Double(denominator) }
    var negated: Rational { Rational(reduced: -numerator, denominator: denominator) }
    var reciprocal: Rational? { Rational(denominator, numerator) }

    func adding(_ other: Rational) -> Rational? {
        let divisor = Rational.gcd(denominator, other.denominator)
        guard let left = Rational.checkedMultiply(numerator, other.denominator / divisor),
              let right = Rational.checkedMultiply(other.numerator, denominator / divisor),
              let top = Rational.checkedAdd(left, right),
              let bottom = Rational.checkedMultiply(denominator, other.denominator / divisor)
        else { return nil }
        return Rational(top, bottom)
    }

    func subtracting(_ other: Rational) -> Rational? {
        adding(other.negated)
    }

    func multiplied(by other: Rational) -> Rational? {
        // Cancel first to keep the numbers small.
        let first = Rational.gcd(abs(numerator), other.denominator)
        let second = Rational.gcd(abs(other.numerator), denominator)
        guard let top = Rational.checkedMultiply(numerator / first, other.numerator / second),
              let bottom = Rational.checkedMultiply(denominator / second, other.denominator / first)
        else { return nil }
        return Rational(top, bottom)
    }

    func divided(by other: Rational) -> Rational? {
        guard let flipped = other.reciprocal else { return nil }
        return multiplied(by: flipped)
    }

    func power(_ exponent: Int) -> Rational? {
        guard abs(exponent) <= 64 else { return nil }
        if exponent < 0 { return reciprocal?.power(-exponent) }
        var result = Rational(1)
        for _ in 0..<exponent {
            guard let next = result.multiplied(by: self) else { return nil }
            result = next
        }
        return result
    }

    /// The exact square root, when the top and bottom are both perfect squares.
    var squareRoot: Rational? {
        guard numerator >= 0,
              let top = Rational.exactSquareRoot(numerator),
              let bottom = Rational.exactSquareRoot(denominator)
        else { return nil }
        return Rational(top, bottom)
    }

    /// "5/6", "−3/4", "7"
    var plainText: String {
        let sign = numerator < 0 ? "−" : ""
        let top = abs(numerator)
        return denominator == 1 ? "\(sign)\(top)" : "\(sign)\(top)/\(denominator)"
    }

    /// "2 1/3" for 7/3, or nil when it isn't bigger than 1.
    var mixedNumberText: String? {
        guard denominator != 1, abs(numerator) > denominator else { return nil }
        let whole = abs(numerator) / denominator
        let rest = abs(numerator) % denominator
        return "\(numerator < 0 ? "−" : "")\(whole) \(rest)/\(denominator)"
    }

    // MARK: Integer helpers

    static func gcd(_ a: Int, _ b: Int) -> Int {
        var a = a
        var b = b
        while b != 0 {
            (a, b) = (b, a % b)
        }
        return a == 0 ? 1 : a
    }

    static func lcm(_ a: Int, _ b: Int) -> Int? {
        checkedMultiply(a / gcd(a, b), b)
    }

    static func checkedMultiply(_ a: Int, _ b: Int) -> Int? {
        let result = a.multipliedReportingOverflow(by: b)
        return result.overflow ? nil : result.partialValue
    }

    static func checkedAdd(_ a: Int, _ b: Int) -> Int? {
        let result = a.addingReportingOverflow(b)
        return result.overflow ? nil : result.partialValue
    }

    private static func exactSquareRoot(_ n: Int) -> Int? {
        guard n >= 0 else { return nil }
        let guess = Int(Double(n).squareRoot().rounded())
        for candidate in [guess - 1, guess, guess + 1] where candidate >= 0 {
            let square = candidate.multipliedReportingOverflow(by: candidate)
            if !square.overflow && square.partialValue == n { return candidate }
        }
        return nil
    }
}

/// A number that stays exact (a fraction) for as long as it can, and becomes a
/// decimal only when it has to, as with π, √2 or 2^0.5.
enum Num: Hashable {
    case exact(Rational)
    case approx(Double)

    static func integer(_ value: Int) -> Num { .exact(Rational(value)) }
    static let zero = Num.integer(0)
    static let one = Num.integer(1)

    var double: Double {
        switch self {
        case .exact(let r): return r.doubleValue
        case .approx(let d): return d
        }
    }

    var rational: Rational? {
        if case .exact(let r) = self { return r }
        return nil
    }

    var integer: Int? {
        if case .exact(let r) = self, r.isInteger { return r.numerator }
        return nil
    }

    var isZero: Bool { double == 0 }
    var isOne: Bool { double == 1 }
    var isNegative: Bool { double < 0 }

    var isExactNonInteger: Bool {
        if case .exact(let r) = self { return !r.isInteger }
        return false
    }

    var negated: Num {
        switch self {
        case .exact(let r): return .exact(r.negated)
        case .approx(let d): return .approx(-d)
        }
    }

    func plus(_ other: Num) -> Num {
        if let a = rational, let b = other.rational, let sum = a.adding(b) { return .exact(sum) }
        return .approx(double + other.double)
    }

    func minus(_ other: Num) -> Num {
        plus(other.negated)
    }

    func times(_ other: Num) -> Num {
        if let a = rational, let b = other.rational, let product = a.multiplied(by: b) { return .exact(product) }
        return .approx(double * other.double)
    }

    func divided(by other: Num) throws -> Num {
        guard !other.isZero else { throw CalcError.divisionByZero }
        if let a = rational, let b = other.rational, let quotient = a.divided(by: b) { return .exact(quotient) }
        return .approx(double / other.double)
    }

    func raised(to exponent: Num) throws -> Num {
        if let base = rational, let k = exponent.integer {
            if base.numerator == 0 && k < 0 { throw CalcError.divisionByZero }
            if let result = base.power(k) { return .exact(result) }
        }
        let value = pow(double, exponent.double)
        if value.isNaN { throw CalcError.domain("Can't raise a negative to that power") }
        if value.isInfinite { throw CalcError.overflow }
        return .approx(value)
    }

    func squareRoot() throws -> Num {
        guard !isNegative else { throw CalcError.domain("No square root of a negative") }
        if let exact = rational?.squareRoot { return .exact(exact) }
        return .approx(double.squareRoot())
    }

    /// "5/6", "−2", "1.414213562"
    var plainText: String {
        switch self {
        case .exact(let r): return r.plainText
        case .approx(let d): return NumberFormat.display(d)
        }
    }
}
