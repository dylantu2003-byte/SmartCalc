import Foundation
import Observation

/// A key on the calculator keypad.
enum CalcKey: Hashable {
    case digit(String)
    case op(String)        // "+", "−", "×", "÷", "^"
    case dot, paren, percent, sqrt, pi, clear, backspace, equals, fn

    enum Style {
        case number, operation, function, equals
    }

    var label: String {
        switch self {
        case .digit(let digit): return digit
        case .op(let symbol): return symbol == "^" ? "xʸ" : symbol
        case .dot: return "."
        case .paren: return "( )"
        case .percent: return "%"
        case .sqrt: return "√"
        case .pi: return "π"
        case .clear: return "C"
        case .backspace: return "⌫"
        case .equals: return "="
        case .fn: return "fn"
        }
    }

    var accessibilityName: String {
        switch self {
        case .digit(let digit): return digit
        case .op("+"): return "plus"
        case .op("−"): return "minus"
        case .op("×"): return "times"
        case .op("÷"): return "divided by"
        case .op: return "to the power of"
        case .dot: return "point"
        case .paren: return "parenthesis"
        case .percent: return "percent"
        case .sqrt: return "square root"
        case .pi: return "pi"
        case .clear: return "clear"
        case .backspace: return "delete"
        case .equals: return "equals"
        case .fn: return "more functions"
        }
    }

    var style: Style {
        switch self {
        case .digit, .dot: return .number
        case .op: return .operation
        case .equals: return .equals
        default: return .function
        }
    }
}

/// The calculator's state: what's typed, the live preview, and the last result.
@Observable
final class CalculatorModel {
    enum Outcome {
        case nothing
        case evaluated(input: String, value: Double, display: String)
        case failed
    }

    private(set) var expression = ""
    private(set) var resultText: String? = nil
    private(set) var lastInput = ""
    private(set) var errorMessage: String? = nil
    private(set) var justEvaluated = false
    var fnMode = false

    private static let operators: Set<Character> = ["+", "−", "×", "÷", "^"]
    /// After these, a new number needs an implied "×" (e.g. ")5" → ")×5").
    private static let valueEnders = ")π%!"

    // MARK: - What the display shows

    /// Big line: the result after "=", otherwise what's being typed.
    var mainText: String {
        if justEvaluated, let resultText { return resultText }
        return expression.isEmpty ? "0" : expression
    }

    /// Small line: an error, the finished expression, or a live preview of the answer.
    var subText: String {
        if let errorMessage { return errorMessage }
        if justEvaluated { return lastInput + " =" }
        if let preview { return "= " + preview }
        return " "
    }

    private var preview: String? {
        guard !expression.isEmpty,
              expression.contains(where: { "+−×÷^%√π!(".contains($0) }),
              let value = try? ExpressionEvaluator.evaluate(expression)
        else { return nil }
        return NumberFormat.display(value)
    }

    // MARK: - Keys

    @discardableResult
    func press(_ key: CalcKey) -> Outcome {
        errorMessage = nil
        if key != .fn { fnMode = false }

        switch key {
        case .digit(let digit):
            if justEvaluated { reset() }
            appendImpliedMultiplication()
            expression += digit

        case .dot:
            if justEvaluated { reset() }
            let currentNumber = expression.reversed().prefix(while: { $0.isNumber || $0 == "." })
            guard !currentNumber.contains(".") else { return .nothing }
            if currentNumber.isEmpty {
                appendImpliedMultiplication()
                expression += "0."
            } else {
                expression += "."
            }

        case .op(let symbol):
            continueFromResult()
            // "5×" then "−" means a negative number; otherwise a new operator replaces the old one.
            let lastIsMultiplicative = expression.last.map({ "×÷^".contains($0) }) ?? false
            if !(symbol == "−" && lastIsMultiplicative) {
                while let last = expression.last, Self.operators.contains(last) {
                    expression.removeLast()
                }
            }
            if let last = expression.last, last != "(", last != "√" {
                expression += symbol
            } else if symbol == "−" {
                expression += symbol
            }

        case .paren:
            if justEvaluated { reset() }
            let open = expression.filter { $0 == "(" }.count
            let close = expression.filter { $0 == ")" }.count
            if endsWithValue {
                expression += open > close ? ")" : "×("
            } else {
                expression += "("
            }

        case .percent:
            continueFromResult()
            if endsWithValue && expression.last != "%" {
                expression += "%"
            }

        case .sqrt:
            if justEvaluated {
                let previous = expression
                reset()
                expression = "√" + previous
            } else {
                expression += "√"
            }

        case .pi:
            if justEvaluated { reset() }
            expression += "π"

        case .clear:
            reset()

        case .backspace:
            continueFromResult()
            if !expression.isEmpty { expression.removeLast() }

        case .equals:
            guard !justEvaluated else { return .nothing }
            let input = trimmedForEvaluation
            guard !input.isEmpty else { return .nothing }
            do {
                let value = try ExpressionEvaluator.evaluate(input)
                let display = NumberFormat.display(value)
                lastInput = input
                resultText = display
                expression = NumberFormat.editable(value)
                justEvaluated = true
                return .evaluated(input: input, value: value, display: display)
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? "Error"
                return .failed
            }

        case .fn:
            fnMode.toggle()
        }
        return .nothing
    }

    /// Presses one key per character, e.g. "12×(3+4)=". Used by tests and demo screenshots.
    func type(_ keys: String) {
        for character in keys {
            switch character {
            case "0"..."9": press(.digit(String(character)))
            case "+", "−", "×", "÷", "^": press(.op(String(character)))
            case "-": press(.op("−"))
            case "*": press(.op("×"))
            case "/": press(.op("÷"))
            case "(", ")": press(.paren)
            case ".": press(.dot)
            case "%": press(.percent)
            case "√": press(.sqrt)
            case "π": press(.pi)
            case "=": press(.equals)
            case "C": press(.clear)
            default: break
            }
        }
    }

    /// Drops a number (from History or Ask) into the expression.
    func insert(_ value: Double) {
        if justEvaluated { reset() }
        if endsWithValue { expression += "×" }
        expression += NumberFormat.editable(value)
        errorMessage = nil
    }

    func reset() {
        expression = ""
        resultText = nil
        lastInput = ""
        justEvaluated = false
    }

    // MARK: - Helpers

    private var endsWithValue: Bool {
        guard let last = expression.last else { return false }
        return last.isNumber || last == "." || Self.valueEnders.contains(last)
    }

    private func appendImpliedMultiplication() {
        if let last = expression.last, Self.valueEnders.contains(last) {
            expression += "×"
        }
    }

    /// Typing an operator right after "=" keeps going from the answer.
    private func continueFromResult() {
        guard justEvaluated else { return }
        justEvaluated = false
        resultText = nil
    }

    /// The expression without dangling operators, with parentheses closed: "5×(2+" → "5×(2)".
    private var trimmedForEvaluation: String {
        var text = expression
        while let last = text.last, Self.operators.contains(last) || last == "√" || last == "(" {
            text.removeLast()
        }
        return ExpressionEvaluator.autoClosed(text)
    }
}
