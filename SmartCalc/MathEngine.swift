import Foundation

/// Errors the calculator shows to the user.
enum CalcError: LocalizedError, Equatable {
    case syntax(String)
    case divisionByZero
    case domain(String)
    case overflow

    var errorDescription: String? {
        switch self {
        case .syntax(let message), .domain(let message): return message
        case .divisionByZero: return "Can't divide by zero"
        case .overflow: return "Number too big"
        }
    }
}

/// Parses and evaluates expressions such as `12×(3+4)−15%`, `√2^2 + π` or `5!`.
///
/// Grammar, lowest precedence first:
///
///     expression := term (('+' | '−') term)*
///     term       := unary (('×' | '÷' | 'mod') unary | implicit-multiply)*
///     unary      := ('−' | '+') unary | power
///     power      := postfix ('^' unary)?          right-associative
///     postfix    := primary ('%' | '!')*
///     primary    := number | π | e | function postfix | '√' postfix | '(' expression ')'
///
/// `a + b%` and `a − b%` follow calculator conventions, so 80 + 15% = 92.
/// Trig functions use degrees.
enum ExpressionEvaluator {

    enum Token: Equatable {
        case number(Double)
        case plus, minus, times, divide, power, percent, factorial
        case leftParen, rightParen, root
        case word(String)
    }

    static let knownWords: Set<String> = ["pi", "e", "mod", "sqrt", "sin", "cos", "tan", "log", "ln", "abs"]

    static func evaluate(_ input: String) throws -> Double {
        let tokens = try tokenize(autoClosed(input))
        guard !tokens.isEmpty else { throw CalcError.syntax("Nothing to calculate") }
        var parser = Parser(tokens: tokens)
        let result = try parser.parseExpression()
        guard parser.isAtEnd else { throw CalcError.syntax("Check your expression") }
        guard result.value.isFinite else { throw CalcError.overflow }
        return result.value
    }

    /// Adds any missing closing parentheses, so "(3+4" is read as "(3+4)".
    static func autoClosed(_ input: String) -> String {
        var depth = 0
        for character in input {
            if character == "(" {
                depth += 1
            } else if character == ")" {
                depth = max(0, depth - 1)
            }
        }
        return input + String(repeating: ")", count: depth)
    }

    // MARK: - Tokenizer

    static func tokenize(_ input: String) throws -> [Token] {
        func isDigit(_ c: Character) -> Bool { c.isASCII && c.isNumber }

        var tokens: [Token] = []
        let chars = Array(input)
        var i = 0

        while i < chars.count {
            let c = chars[i]

            if c.isWhitespace {
                i += 1
                continue
            }

            // Numbers, including decimals and scientific notation like 1.5e-7
            if isDigit(c) || c == "." {
                var j = i
                var seenDot = false
                while j < chars.count && (isDigit(chars[j]) || (chars[j] == "." && !seenDot)) {
                    if chars[j] == "." { seenDot = true }
                    j += 1
                }
                if j < chars.count && (chars[j] == "e" || chars[j] == "E") {
                    var k = j + 1
                    if k < chars.count && (chars[k] == "+" || chars[k] == "-" || chars[k] == "−") { k += 1 }
                    if k < chars.count && isDigit(chars[k]) {
                        while k < chars.count && isDigit(chars[k]) { k += 1 }
                        j = k
                    }
                }
                var text = String(chars[i..<j]).replacingOccurrences(of: "−", with: "-")
                if text.hasPrefix(".") { text = "0" + text }
                if text.hasSuffix(".") { text += "0" }
                guard let value = Double(text) else { throw CalcError.syntax("Bad number") }
                tokens.append(.number(value))
                i = j
                continue
            }

            // Words: constants, functions, "mod", and "x" for times
            if c.isLetter && c != "π" {
                var j = i
                while j < chars.count && chars[j].isLetter && chars[j] != "π" { j += 1 }
                let word = String(chars[i..<j]).lowercased()
                if word == "x" {
                    tokens.append(.times)
                } else if knownWords.contains(word) {
                    tokens.append(.word(word))
                } else {
                    throw CalcError.syntax("Unknown word “\(word)”")
                }
                i = j
                continue
            }

            switch c {
            case "+": tokens.append(.plus)
            case "-", "−", "–": tokens.append(.minus)
            case "*", "×", "·": tokens.append(.times)
            case "/", "÷": tokens.append(.divide)
            case "^": tokens.append(.power)
            case "%": tokens.append(.percent)
            case "!": tokens.append(.factorial)
            case "(", "[": tokens.append(.leftParen)
            case ")", "]": tokens.append(.rightParen)
            case "√": tokens.append(.root)
            case "π": tokens.append(.word("pi"))
            default: throw CalcError.syntax("Unexpected “\(c)”")
            }
            i += 1
        }
        return tokens
    }

    // MARK: - Parser

    private struct Operand {
        var value: Double
        /// True for a bare "15%" so that `a + 15%` can mean "a plus 15% of a".
        var isPercent = false
    }

    private struct Parser {
        let tokens: [Token]
        var position = 0

        var isAtEnd: Bool { position >= tokens.count }
        var current: Token? { isAtEnd ? nil : tokens[position] }

        mutating func parseExpression() throws -> Operand {
            var left = try parseTerm()
            while let token = current, token == .plus || token == .minus {
                position += 1
                let right = try parseTerm()
                let sign: Double = token == .plus ? 1 : -1
                if right.isPercent {
                    left = Operand(value: left.value * (1 + sign * right.value))
                } else {
                    left = Operand(value: left.value + sign * right.value)
                }
            }
            return left
        }

        mutating func parseTerm() throws -> Operand {
            var left = try parseUnary()
            while let token = current {
                switch token {
                case .times:
                    position += 1
                    let right = try parseUnary()
                    left = Operand(value: left.value * right.value)
                case .divide:
                    position += 1
                    let right = try parseUnary()
                    guard right.value != 0 else { throw CalcError.divisionByZero }
                    left = Operand(value: left.value / right.value)
                case .word("mod"):
                    position += 1
                    let right = try parseUnary()
                    guard right.value != 0 else { throw CalcError.divisionByZero }
                    left = Operand(value: left.value.truncatingRemainder(dividingBy: right.value))
                case .leftParen, .root, .word:
                    // Implicit multiplication: 2(3+4), 2π, 3√4
                    let right = try parsePower()
                    left = Operand(value: left.value * right.value)
                default:
                    return left
                }
            }
            return left
        }

        mutating func parseUnary() throws -> Operand {
            if current == .minus {
                position += 1
                var operand = try parseUnary()
                operand.value = -operand.value
                return operand
            }
            if current == .plus {
                position += 1
                return try parseUnary()
            }
            return try parsePower()
        }

        mutating func parsePower() throws -> Operand {
            let base = try parsePostfix()
            guard current == .power else { return base }
            position += 1
            let exponent = try parseUnary()
            let value = pow(base.value, exponent.value)
            guard !value.isNaN else { throw CalcError.domain("Can't raise a negative to that power") }
            return Operand(value: value)
        }

        mutating func parsePostfix() throws -> Operand {
            var operand = try parsePrimary()
            while let token = current {
                if token == .percent {
                    position += 1
                    operand = Operand(value: operand.value / 100, isPercent: true)
                } else if token == .factorial {
                    position += 1
                    let result = try ExpressionEvaluator.factorial(operand.value)
                    operand = Operand(value: result)
                } else {
                    break
                }
            }
            return operand
        }

        mutating func parsePrimary() throws -> Operand {
            guard let token = current else { throw CalcError.syntax("Finish the expression") }
            position += 1
            switch token {
            case .number(let value):
                return Operand(value: value)
            case .leftParen:
                let inner = try parseExpression()
                guard current == .rightParen else { throw CalcError.syntax("Missing )") }
                position += 1
                return Operand(value: inner.value)
            case .root:
                let argument = try (current == .minus ? parseUnary() : parsePostfix())
                guard argument.value >= 0 else { throw CalcError.domain("No square root of a negative") }
                return Operand(value: argument.value.squareRoot())
            case .word("pi"):
                return Operand(value: .pi)
            case .word("e"):
                return Operand(value: exp(1.0))
            case .word(let name):
                let argument = try parsePostfix()
                let result = try ExpressionEvaluator.applyFunction(name, argument.value)
                return Operand(value: result)
            default:
                throw CalcError.syntax("Check your expression")
            }
        }
    }

    // MARK: - Functions

    fileprivate static func applyFunction(_ name: String, _ x: Double) throws -> Double {
        let radians = x * .pi / 180
        switch name {
        case "sqrt":
            guard x >= 0 else { throw CalcError.domain("No square root of a negative") }
            return x.squareRoot()
        case "sin":
            return cleaned(sin(radians))
        case "cos":
            return cleaned(cos(radians))
        case "tan":
            let cosine = cos(radians)
            guard abs(cosine) > 1e-12 else { throw CalcError.domain("tan is undefined there") }
            return cleaned(sin(radians) / cosine)
        case "log":
            guard x > 0 else { throw CalcError.domain("log needs a positive number") }
            return log10(x)
        case "ln":
            guard x > 0 else { throw CalcError.domain("ln needs a positive number") }
            return log(x)
        case "abs":
            return abs(x)
        default:
            throw CalcError.syntax("Unknown function \(name)")
        }
    }

    fileprivate static func factorial(_ x: Double) throws -> Double {
        guard x >= 0, x == x.rounded(), x <= 170 else {
            throw CalcError.domain("n! needs a whole number up to 170")
        }
        var result = 1.0
        var n = 2.0
        while n <= x {
            result *= n
            n += 1
        }
        return result
    }

    /// Turns floating-point dust like sin(180°) = 1.2e-16 into a clean 0.
    private static func cleaned(_ value: Double) -> Double {
        abs(value) < 1e-12 ? 0 : value
    }
}

// MARK: - Number formatting

enum NumberFormat {
    /// Pretty text for the screen, e.g. "1,234.5", "0.3", "1.5e−7".
    static func display(_ x: Double) -> String {
        if x.isNaN { return "Error" }
        if x.isInfinite { return x > 0 ? "∞" : "−∞" }
        // Rounding to 10 significant digits hides float noise (0.1 + 0.2 → 0.3).
        let rounded = Double(String(format: "%.10g", x)) ?? x
        if rounded == 0 { return "0" }
        let magnitude = abs(rounded)
        let text: String
        if magnitude >= 1e12 || magnitude < 1e-6 {
            text = scientific(rounded)
        } else {
            text = rounded.formatted(.number.precision(.fractionLength(0...10)))
        }
        return text.replacingOccurrences(of: "-", with: "−")
    }

    /// Plain text that can be typed back into an expression and parsed again.
    static func editable(_ x: Double) -> String {
        if x == 0 { return "0" }
        let text = String(format: "%.12g", x)
        if text.contains("e") { return "(\(text))" }
        if text.hasPrefix("-") { return "(−\(text.dropFirst()))" }
        return text
    }

    /// A shorter decimal for "≈" notes, to 6 significant digits: 0.833333.
    static func approximate(_ x: Double) -> String {
        display(Double(String(format: "%.6g", x)) ?? x)
    }

    static func money(_ x: Double) -> String {
        x.formatted(.currency(code: Locale.current.currency?.identifier ?? "USD"))
    }

    private static func scientific(_ x: Double) -> String {
        let parts = String(format: "%.6e", x).split(separator: "e")
        guard parts.count == 2 else { return String(x) }
        var mantissa = String(parts[0])
        if mantissa.contains(".") {
            while mantissa.hasSuffix("0") { mantissa.removeLast() }
            if mantissa.hasSuffix(".") { mantissa.removeLast() }
        }
        let exponent = Int(parts[1]) ?? 0
        return "\(mantissa)e\(exponent)"
    }
}
