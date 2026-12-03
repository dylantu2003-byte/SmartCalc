import Foundation
import Observation

/// A key on the calculator keypad.
enum CalcKey: Hashable {
    case digit(String)
    case op(String)        // "+", "−", "×", "÷"
    case letter(String)    // an unknown like x, for equations
    case dot, paren, fraction, power, sqrt, pi, right, clear, backspace, equals, fn
    case equalsSign        // types "=" into an equation (the green key solves)
    case abc               // shows the letter keys
    case allLetters        // opens the whole alphabet
    case calculus(String)  // "d/dx", "∫", "min", "max" in front of a problem
    case symbol(String)    // "<", ">", "≤", "≥", and "," between equations
    case function(String)  // "abs", "log", "logₙ", "ln", "sin", "cos", "tan", "eˣ", "ⁿ√", "f(", "g(", "f⁻¹", "±"
    case functions         // shows the function keys

    enum Style {
        case number, operation, function, equals
    }

    var label: String {
        switch self {
        case .digit(let digit): return digit
        case .op(let symbol): return symbol
        case .dot: return "."
        case .paren: return "( )"
        case .fraction: return "a/b"
        case .power: return "xʸ"
        case .sqrt: return "√"
        case .pi: return "π"
        case .right: return "→"
        case .clear: return "C"
        case .backspace: return "⌫"
        case .equals: return "="
        case .fn: return "fn"
        case .letter(let letter): return letter
        case .equalsSign: return "="
        case .abc: return "abc"
        case .allLetters: return "A–Z"
        case .calculus(let command): return command
        case .symbol(let symbol): return symbol
        case .function("abs"): return "|x|"
        case .function(let name): return name
        case .functions: return "f(x)"
        }
    }

    var accessibilityName: String {
        switch self {
        case .digit(let digit): return digit
        case .op("+"): return "plus"
        case .op("−"): return "minus"
        case .op("×"): return "times"
        case .op: return "divided by"
        case .dot: return "point"
        case .paren: return "parenthesis"
        case .fraction: return "fraction"
        case .power: return "exponent"
        case .sqrt: return "square root"
        case .pi: return "pi"
        case .right: return "next box"
        case .clear: return "clear"
        case .backspace: return "delete"
        case .equals: return "equals"
        case .fn: return "more functions"
        case .letter(let letter): return "letter \(letter)"
        case .equalsSign: return "equals sign"
        case .abc: return "letters"
        case .allLetters: return "all letters"
        case .calculus("d/dx"): return "derivative"
        case .calculus("∫"): return "integral"
        case .calculus("min"): return "minimum of"
        case .calculus: return "maximum of"
        case .symbol("<"): return "less than"
        case .symbol(">"): return "greater than"
        case .symbol("≤"): return "less than or equal to"
        case .symbol("≥"): return "greater than or equal to"
        case .symbol(","): return "comma, next equation"
        case .symbol(let symbol): return symbol
        case .function("abs"): return "absolute value"
        case .function("logₙ"): return "log with a base"
        case .function("eˣ"): return "e to the power"
        case .function("ⁿ√"): return "root with a small number"
        case .function("f("): return "f of"
        case .function("g("): return "g of"
        case .function("f⁻¹"): return "inverse function"
        case .function("±"): return "plus or minus"
        case .function(let name): return name
        case .functions: return "functions"
        }
    }

    var style: Style {
        switch self {
        case .digit, .dot, .letter: return .number
        case .op, .equalsSign, .symbol: return .operation
        case .equals: return .equals
        default: return .function
        }
    }
}

// MARK: - What's typed: rows of symbols with boxes for fractions, exponents and roots

struct EditRow: Equatable {
    var items: [EditItem] = []

    func row(at path: ArraySlice<SlotRef>) -> EditRow? {
        guard let first = path.first else { return self }
        guard items.indices.contains(first.item), let child = items[first.item].slot(first.slot) else { return nil }
        return child.row(at: path.dropFirst())
    }

    mutating func update(at path: ArraySlice<SlotRef>, _ change: (inout EditRow) -> Void) {
        guard let first = path.first else {
            change(&self)
            return
        }
        guard items.indices.contains(first.item), var child = items[first.item].slot(first.slot) else { return }
        child.update(at: path.dropFirst(), change)
        items[first.item] = items[first.item].replacingSlot(first.slot, with: child)
    }

    /// Text for MathParser: a fraction becomes ⟦top⟧⁄⟦bottom⟧, a power ^⟦…⟧, a root √⟦…⟧ and a cube root √_⟦3⟧⟦…⟧.
    var linearText: String {
        var text = ""
        for item in items {
            switch item {
            case .symbol(let symbol):
                text += symbol
            case .fraction(let top, let bottom):
                text += "⟦\(top.linearText)⟧⁄⟦\(bottom.linearText)⟧"
            case .power(let exponent):
                text += "^⟦\(exponent.linearText)⟧"
            case .lowered(let base):
                text += "_⟦\(base.linearText)⟧"
            case .root(let inner):
                text += "√⟦\(inner.linearText)⟧"
            case .nthRoot(let small, let inner):
                text += "√_⟦\(small.linearText)⟧⟦\(inner.linearText)⟧"
            case .abs(let inner):
                text += "abs(\(inner.linearText))"
            }
        }
        return ExpressionEvaluator.autoClosed(text)
    }

    var hasEmptyBox: Bool {
        items.contains { item in
            switch item {
            case .symbol:
                return false
            case .fraction(let top, let bottom), .nthRoot(let top, let bottom):
                return top.items.isEmpty || bottom.items.isEmpty || top.hasEmptyBox || bottom.hasEmptyBox
            case .power(let inner), .root(let inner), .lowered(let inner), .abs(let inner):
                return inner.items.isEmpty || inner.hasEmptyBox
            }
        }
    }

    /// How it looks on screen, with the cursor and empty boxes drawn in.
    func display(cursor: EditorCursor?, path: [SlotRef] = []) -> MathRow {
        let cursorHere = cursor?.path == path
        if items.isEmpty {
            if path.isEmpty {
                let empty: [MathItem] = cursorHere ? [.cursor] : [.text("0")]
                return MathRow(empty)
            }
            return MathRow([.placeholder(active: cursorHere)])
        }
        var result: [MathItem] = []
        for (index, item) in items.enumerated() {
            if cursorHere && cursor?.index == index { result.append(.cursor) }
            switch item {
            case .symbol(let symbol):
                result.append(.text(EditRow.spaced(symbol)))
            case .fraction(let top, let bottom):
                result.append(.fraction(
                    top.display(cursor: cursor, path: path + [SlotRef(item: index, slot: 0)]),
                    bottom.display(cursor: cursor, path: path + [SlotRef(item: index, slot: 1)])
                ))
            case .power(let exponent):
                result.append(.power(exponent.display(cursor: cursor, path: path + [SlotRef(item: index, slot: 0)])))
            case .lowered(let base):
                result.append(.lowered(base.display(cursor: cursor, path: path + [SlotRef(item: index, slot: 0)])))
            case .root(let inner):
                result.append(.root(inner.display(cursor: cursor, path: path + [SlotRef(item: index, slot: 0)])))
            case .nthRoot(let small, let inner):
                result.append(.nthRoot(
                    small.display(cursor: cursor, path: path + [SlotRef(item: index, slot: 0)]),
                    inner.display(cursor: cursor, path: path + [SlotRef(item: index, slot: 1)])
                ))
            case .abs(let inner):
                // Bars around the inside: |x − 3|
                result.append(.text("|"))
                result.append(contentsOf: inner.display(cursor: cursor, path: path + [SlotRef(item: index, slot: 0)]).items)
                result.append(.text("|"))
            }
        }
        if cursorHere && cursor?.index == items.count { result.append(.cursor) }
        return MathRow(result)
    }

    private static func spaced(_ symbol: String) -> String {
        if symbol == "," { return ",\u{2009}" }
        return ["+", "−", "×", "÷", "=", "<", ">", "≤", "≥"].contains(symbol) ? "\u{2009}\(symbol)\u{2009}" : symbol
    }
}

indirect enum EditItem: Equatable {
    case symbol(String)
    case fraction(EditRow, EditRow)
    case power(EditRow)
    case root(EditRow)
    case nthRoot(EditRow, EditRow)   // the small number (the 3 in ∛), then the inside
    case lowered(EditRow)   // the base of a log, like the 2 in log₂
    case abs(EditRow)         // absolute value, drawn |…|

    var slotCount: Int {
        switch self {
        case .symbol: return 0
        case .fraction, .nthRoot: return 2
        case .power, .root, .lowered, .abs: return 1
        }
    }

    func slot(_ index: Int) -> EditRow? {
        switch self {
        case .symbol:
            return nil
        case .fraction(let top, let bottom), .nthRoot(let top, let bottom):
            if index == 0 { return top }
            return index == 1 ? bottom : nil
        case .power(let inner), .root(let inner), .lowered(let inner), .abs(let inner):
            return index == 0 ? inner : nil
        }
    }

    func replacingSlot(_ index: Int, with row: EditRow) -> EditItem {
        switch self {
        case .symbol: return self
        case .fraction(let top, let bottom): return index == 0 ? .fraction(row, bottom) : .fraction(top, row)
        case .nthRoot(let small, let inner): return index == 0 ? .nthRoot(row, inner) : .nthRoot(small, row)
        case .power: return .power(row)
        case .root: return .root(row)
        case .lowered: return .lowered(row)
        case .abs: return .abs(row)
        }
    }

    var isEmptyStructure: Bool {
        guard slotCount > 0 else { return false }
        return (0..<slotCount).allSatisfy { slot($0)?.items.isEmpty ?? true }
    }
}

/// Which box: item `item` of the row, and its `slot` (0 = top/exponent/inside, 1 = bottom).
struct SlotRef: Equatable {
    var item: Int
    var slot: Int
}

struct EditorCursor: Equatable {
    var path: [SlotRef] = []
    var index = 0
}

// MARK: - The calculator

/// The keypad calculator: builds a problem with stacked fractions and exponents,
/// and solves it exactly with steps.
@Observable
final class CalculatorModel {
    enum Outcome {
        case nothing
        case evaluated(input: String, value: Double, display: String)
        case failed
    }

    private(set) var row = EditRow()
    private(set) var cursor = EditorCursor()
    private(set) var solution: MathSolution? = nil
    private(set) var errorMessage: String? = nil
    var fnMode = false
    /// Showing the letter keys. Like fn, it goes back to numbers after one letter.
    var lettersMode = false
    /// Showing log, ln, |x|, sin and so on. Goes back to numbers after one key.
    var functionsMode = false

    private static let operators: Set<String> = ["+", "−", "×", "÷"]

    /// True while typing inside a fraction, exponent or root, where "=" becomes "→".
    var isInsideBox: Bool { !cursor.path.isEmpty }

    /// True when the problem has an unknown letter or an = sign, so the green key says "Solve".
    var isEquation: Bool {
        // log, ln, sin, cos, tan, abs and e are not unknowns.
        var text = row.linearText
        for name in ["log", "ln", "sin", "cos", "tan", "abs"] {
            text = text.replacingOccurrences(of: name, with: "")
        }
        return text.contains { "=<>≤≥,".contains($0) || ($0.isLetter && $0 != "π" && $0 != "e") }
    }

    /// The big display: the answer after "=", otherwise the problem with a cursor.
    var displayRow: MathRow {
        solution?.answer ?? row.display(cursor: cursor)
    }

    /// The small line: an error, the finished problem, or a live preview of the answer.
    var subText: String {
        if let errorMessage { return errorMessage }
        if let solution {
            // The steps hold the full problem; here, the decimal (≈ 0.833333) is more useful.
            return solution.notes.first ?? solution.problem.plainText + " ="
        }
        if let preview { return "= " + preview }
        return " "
    }

    private var preview: String? {
        guard !row.items.isEmpty, !row.hasEmptyBox, !isEquation else { return nil }
        let text = row.linearText
        guard text.contains(where: { "+−×÷⟦√(π".contains($0) }),
              let expression = try? MathParser.parse(text),
              let value = try? MathSolver.evaluate(expression)
        else { return nil }
        return value.plainText
    }

    // MARK: Keys

    @discardableResult
    func press(_ key: CalcKey) -> Outcome {
        errorMessage = nil
        if key != .fn { fnMode = false }
        if key != .abc && key != .allLetters { lettersMode = false }
        if key != .functions { functionsMode = false }

        switch key {
        case .digit(let digit):
            startFreshIfShowingAnswer()
            insertMultiplyIfNeeded()
            insert(.symbol(digit))
        case .dot:
            startFreshIfShowingAnswer()
            let number = currentNumber
            guard !number.contains(".") else { return .nothing }
            if number.isEmpty {
                insertMultiplyIfNeeded()
                insert(.symbol("0"))
            }
            insert(.symbol("."))
        case .pi:
            startFreshIfShowingAnswer()
            insert(.symbol("π"))
        case .op(let symbol):
            continueFromAnswer()
            typeOperator(symbol)
        case .paren:
            startFreshIfShowingAnswer()
            typeParenthesis()
        case .fraction:
            continueFromAnswer()
            makeFraction()
        case .power:
            continueFromAnswer()
            if previousEndsValue { insertBox(.power(EditRow())) }
        case .sqrt:
            startFreshIfShowingAnswer()
            insertBox(.root(EditRow()))
        case .right:
            moveRight()
        case .backspace:
            backspace()
        case .clear:
            reset()
        case .equals:
            if isInsideBox {
                moveRight()
                return .nothing
            }
            return evaluate()
        case .fn:
            fnMode.toggle()
        case .letter(let letter):
            startFreshIfShowingAnswer()
            // Two letters side by side mean multiply: x then y → x×y.
            if case .symbol(let s)? = previousItem, s != "π", s.allSatisfy(\.isLetter) {
                insert(.symbol("×"))
            }
            insert(.symbol(letter))
        case .equalsSign:
            startFreshIfShowingAnswer()
            typeEqualsSign()
        case .abc:
            lettersMode.toggle()
        case .allLetters:
            break   // the view opens the alphabet
        case .functions:
            functionsMode.toggle()
            lettersMode = false
        case .symbol(let symbol):
            startFreshIfShowingAnswer()
            typeSymbol(symbol)
        case .function("f⁻¹"):
            startFreshIfShowingAnswer()
            typeInverse()
        case .function("±"):
            startFreshIfShowingAnswer()
            insert(.symbol("±"))
        case .function(let name):
            startFreshIfShowingAnswer()
            insertMultiplyIfNeeded()
            switch name {
            case "abs":
                insertBox(.abs(EditRow()))
            case "ⁿ√":
                // A box for the small number, then → to the inside.
                insertBox(.nthRoot(EditRow(), EditRow()))
            case "f(", "g(":
                insert(.symbol(String(name.dropLast())))
                insert(.symbol("("))
            case "eˣ":
                insert(.symbol("e"))
                insertBox(.power(EditRow()))
            case "logₙ":
                // log, then a box for the base; leaving the box opens the bracket.
                insert(.symbol("log"))
                insertBox(.lowered(EditRow()))
            default:
                insert(.symbol(name))
                insert(.symbol("("))
            }
        case .calculus(let command):
            // These go at the very start: d/dx (…), ∫ (…), min (…), max (…).
            startFreshIfShowingAnswer()
            let commands: Set<String> = ["d/dx", "∫", "min ", "max "]
            if case .symbol(let first)? = row.items.first, commands.contains(first) {
                row.items.removeFirst()          // replace an earlier d/dx, ∫, min or max
                if cursor.path.isEmpty { cursor.index -= 1 }
            }
            let symbol = command == "min" || command == "max" ? command + " " : command
            row.items.insert(.symbol(symbol), at: 0)
            if cursor.path.isEmpty {
                cursor.index += 1
            } else {
                cursor.path[0].item += 1         // the box the cursor is in moved one place right
            }
            lettersMode = false
        }
        return .nothing
    }

    /// f⁻¹ asks for the inverse of the function typed so far: f(x) = 3x + 1, f⁻¹(x).
    private func typeInverse() {
        cursor = EditorCursor()
        while case .symbol(let s)? = row.items.last, CalculatorModel.operators.contains(s) || s == "," || s == "=" {
            row.items.removeLast()
        }
        cursor.index = row.items.count
        var name = "f"
        var letter = "x"
        let text = row.linearText
        if let regex = try? NSRegularExpression(pattern: #"([fgh])\(([a-z])\)="#),
           let match = regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).last,
           let nameRange = Range(match.range(at: 1), in: text), let letterRange = Range(match.range(at: 2), in: text) {
            name = String(text[nameRange])
            letter = String(text[letterRange])
        }
        let symbol = "\(name)⁻¹(\(letter))"
        guard !row.items.contains(.symbol(symbol)) else { return }
        if !row.items.isEmpty { insert(.symbol(",")) }
        insert(.symbol(symbol))
    }

    /// Puts "=" between the two sides of an equation, outside any box. Only one is allowed.
    private func typeEqualsSign() {
        while isInsideBox { moveRight() }
        guard !currentEquationHasRelation else {
            errorMessage = "An equation has just one ="
            return
        }
        while case .symbol(let s)? = previousItem, CalculatorModel.operators.contains(s) {
            removeBeforeCursor()
        }
        guard previousItem != nil else { return }
        insert(.symbol("="))
    }

    /// True when the equation being typed (after the last comma) already has =, <, >, ≤ or ≥.
    private var currentEquationHasRelation: Bool {
        let relations: Set<String> = ["=", "<", ">", "≤", "≥"]
        for item in row.items.prefix(cursor.index).reversed() {
            guard case .symbol(let s) = item else { continue }
            if s == "," { return false }
            if relations.contains(s) { return true }
        }
        return false
    }

    /// <, >, ≤, ≥ and the comma go between whole expressions, outside any box.
    private func typeSymbol(_ symbol: String) {
        while isInsideBox { moveRight() }
        while case .symbol(let s)? = previousItem, CalculatorModel.operators.contains(s) {
            removeBeforeCursor()
        }
        guard previousItem != nil else { return }
        // A second sign is fine for 1 < x < 5, but not after an = sign.
        if symbol != ",", currentEquationHasRelation,
           row.items.prefix(cursor.index).reversed().first(where: { $0 == .symbol("=") || $0 == .symbol(",") }) == .symbol("=") {
            errorMessage = "Use = or an inequality sign, not both"
            return
        }
        insert(.symbol(symbol))
    }

    /// Presses one key per character. Used by tests and demo screenshots:
    /// "/" is the fraction key, "^" the exponent key, ">" moves to the next box, "<" deletes.
    func type(_ keys: String) {
        for character in keys {
            switch character {
            case "0"..."9": press(.digit(String(character)))
            case "+", "−", "×", "÷": press(.op(String(character)))
            case "-": press(.op("−"))
            case "*": press(.op("×"))
            case "/": press(.fraction)
            case "^": press(.power)
            case "√": press(.sqrt)
            case "π": press(.pi)
            case "(", ")": press(.paren)
            case ".": press(.dot)
            case ">": press(.right)
            case "<": press(.backspace)
            case "=": press(.equals)
            case "C": press(.clear)
            case "a"..."z": press(.letter(String(character)))
            case "~": press(.equalsSign)   // the "=" typed into an equation
            case "@": press(.abc)          // show the letter keys
            case "D": press(.calculus("d/dx"))
            case "I": press(.calculus("∫"))
            case "N": press(.calculus("min"))
            case "M": press(.calculus("max"))
            case "[": press(.symbol("<"))
            case "]": press(.symbol(">"))
            case "{": press(.symbol("≤"))
            case "}": press(.symbol("≥"))
            case ",": press(.symbol(","))
            case "|": press(.function("abs"))
            case "F": press(.functions)
            case "L": press(.function("log"))
            case "B": press(.function("logₙ"))
            case "G": press(.function("ln"))
            case "S": press(.function("sin"))
            case "K": press(.function("cos"))
            case "T": press(.function("tan"))
            case "X": press(.function("eˣ"))
            case "R": press(.function("ⁿ√"))
            case "Q": press(.function("f("))
            case "W": press(.function("g("))
            case "V": press(.function("f⁻¹"))
            case "±": press(.function("±"))
            default: break
            }
        }
    }

    /// Drops a number (from History, Ask or Solve) into the problem.
    func insert(_ value: Double) {
        if solution != nil { reset() }
        if previousEndsValue { insert(.symbol("×")) }
        let number: Num = value == value.rounded() && abs(value) < 1e15 ? .integer(Int(value)) : .approx(value)
        for item in CalculatorModel.items(for: number) { insert(item) }
    }

    func reset() {
        row = EditRow()
        cursor = EditorCursor()
        solution = nil
    }

    // MARK: Editing

    private var currentRow: EditRow {
        row.row(at: cursor.path[...]) ?? EditRow()
    }

    private var previousItem: EditItem? {
        let items = currentRow.items
        return cursor.index > 0 && cursor.index <= items.count ? items[cursor.index - 1] : nil
    }

    /// The box the cursor is in, if any.
    private var enclosingItem: EditItem? {
        guard let last = cursor.path.last, let parent = row.row(at: cursor.path.dropLast()),
              parent.items.indices.contains(last.item)
        else { return nil }
        return parent.items[last.item]
    }

    /// True when the cursor comes right after a number, ")", π or a box.
    private var previousEndsValue: Bool {
        guard let previous = previousItem else { return false }
        if case .symbol(let s) = previous {
            return s == ")" || s == "." || s.allSatisfy(\.isNumber) || s.allSatisfy(\.isLetter)
        }
        return true
    }

    /// The digits just before the cursor.
    private var currentNumber: [String] {
        let items = currentRow.items
        var digits: [String] = []
        var i = cursor.index - 1
        while i >= 0, case .symbol(let s) = items[i], s == "." || s.allSatisfy(\.isNumber) {
            digits.insert(s, at: 0)
            i -= 1
        }
        return digits
    }

    private func insert(_ item: EditItem) {
        let index = cursor.index
        row.update(at: cursor.path[...]) { $0.items.insert(item, at: index) }
        cursor.index += 1
    }

    private func removeBeforeCursor() {
        guard cursor.index > 0 else { return }
        let index = cursor.index - 1
        row.update(at: cursor.path[...]) { $0.items.remove(at: index) }
        cursor.index -= 1
    }

    /// Puts a fraction, power or root at the cursor and moves into one of its boxes.
    private func insertBox(_ item: EditItem, slot: Int = 0) {
        let index = cursor.index
        row.update(at: cursor.path[...]) { $0.items.insert(item, at: index) }
        cursor.path.append(SlotRef(item: index, slot: slot))
        cursor.index = item.slot(slot)?.items.count ?? 0
    }

    /// A digit right after ")", π or a box means multiply: (2)3 → (2)×3.
    private func insertMultiplyIfNeeded() {
        guard let previous = previousItem else { return }
        switch previous {
        case .symbol(let s):
            if s == ")" || s.allSatisfy(\.isLetter) { insert(.symbol("×")) }
        case .fraction, .power, .root, .nthRoot, .abs:
            insert(.symbol("×"))
        case .lowered:
            break
        }
    }

    private func typeOperator(_ symbol: String) {
        // In an exponent, + − × ÷ finish the exponent (2³ + 1), unless inside brackets.
        if case .power? = enclosingItem, !currentRow.items.isEmpty, openBracketsBeforeCursor == 0 {
            moveRight()
        }
        // "5×" then "−" starts a negative number.
        if symbol == "−", case .symbol(let p)? = previousItem, p == "×" || p == "÷" {
            insert(.symbol(symbol))
            return
        }
        // Otherwise a new operator replaces the old one.
        while case .symbol(let p)? = previousItem, CalculatorModel.operators.contains(p) {
            removeBeforeCursor()
        }
        if previousItem == nil || previousItem == .symbol("(") || previousItem == .symbol("=") {
            if symbol == "−" { insert(.symbol(symbol)) }
            return
        }
        insert(.symbol(symbol))
    }

    private var openBracketsBeforeCursor: Int {
        let before = currentRow.items.prefix(cursor.index)
        return before.filter { $0 == .symbol("(") }.count - before.filter { $0 == .symbol(")") }.count
    }

    /// One key for both brackets: opens one, or closes one when that makes sense.
    private func typeParenthesis() {
        let functionNames: Set<String> = ["log", "ln", "sin", "cos", "tan", "f", "g", "h"]
        if case .symbol(let s)? = previousItem, functionNames.contains(s) {
            insert(.symbol("("))
            return
        }
        if case .lowered? = previousItem {
            insert(.symbol("("))
            return
        }
        if previousEndsValue {
            if openBracketsBeforeCursor > 0 {
                insert(.symbol(")"))
            } else {
                insert(.symbol("×"))
                insert(.symbol("("))
            }
        } else {
            insert(.symbol("("))
        }
    }

    /// The number (or bracket) just typed becomes the top of the fraction: 3 → 3/□.
    private func makeFraction() {
        let items = currentRow.items
        let end = cursor.index
        var start = end
        if start > 0, items[start - 1] == .symbol(")") {
            var depth = 0
            var i = start - 1
            while i >= 0 {
                if items[i] == .symbol(")") { depth += 1 }
                if items[i] == .symbol("(") {
                    depth -= 1
                    if depth == 0 { break }
                }
                i -= 1
            }
            if i >= 0 { start = i }
        } else {
            while start > 0, case .symbol(let s) = items[start - 1],
                  s == "." || s.allSatisfy(\.isNumber) || s.allSatisfy(\.isLetter) {
                start -= 1
            }
        }
        var top = Array(items[start..<end])
        if top.first == .symbol("("), top.last == .symbol(")"), top.count >= 2 {
            top = Array(top.dropFirst().dropLast())
        }
        row.update(at: cursor.path[...]) { $0.items.removeSubrange(start..<end) }
        cursor.index = start
        insertBox(.fraction(EditRow(items: top), EditRow()), slot: top.isEmpty ? 0 : 1)
    }

    /// → : from the top of a fraction to the bottom (or a root's small number to its inside), otherwise out of the box.
    private func moveRight() {
        guard let last = cursor.path.last, let enclosing = enclosingItem else { return }
        if last.slot + 1 < enclosing.slotCount, let next = enclosing.slot(last.slot + 1) {
            cursor.path[cursor.path.count - 1].slot = last.slot + 1
            cursor.index = next.items.count
        } else {
            cursor.path.removeLast()
            cursor.index = last.item + 1
            if case .lowered = enclosing { insert(.symbol("(")) }
        }
    }

    private func backspace() {
        // After "=", ⌫ goes back to editing the problem.
        if solution != nil {
            solution = nil
            return
        }
        if let previous = previousItem {
            switch previous {
            case .symbol:
                removeBeforeCursor()
            case .fraction, .power, .root, .nthRoot, .lowered, .abs:
                if previous.isEmptyStructure {
                    removeBeforeCursor()
                } else {
                    // Step inside the box, at the end of its last part.
                    let slot = previous.slotCount - 1
                    cursor.path.append(SlotRef(item: cursor.index - 1, slot: slot))
                    cursor.index = previous.slot(slot)?.items.count ?? 0
                }
            }
            return
        }
        // At the start of a box.
        guard let last = cursor.path.last, let enclosing = enclosingItem else { return }
        if last.slot > 0, !enclosing.isEmptyStructure, let previousSlot = enclosing.slot(last.slot - 1) {
            cursor.path[cursor.path.count - 1].slot = last.slot - 1
            cursor.index = previousSlot.items.count
            return
        }
        cursor.path.removeLast()
        cursor.index = last.item
        if enclosing.isEmptyStructure {
            let index = last.item
            row.update(at: cursor.path[...]) { $0.items.remove(at: index) }
        }
    }

    // MARK: Answers

    private func evaluate() -> Outcome {
        var problem = row
        while case .symbol(let s)? = problem.items.last, CalculatorModel.operators.contains(s) {
            problem.items.removeLast()
        }
        guard !problem.items.isEmpty else { return .nothing }
        if problem.hasEmptyBox {
            errorMessage = "Fill in the empty boxes"
            return .failed
        }
        do {
            let result = try MathSolver.solve(editor: problem)
            solution = result
            return .evaluated(input: result.problem.plainText, value: result.value ?? 0, display: result.answerText)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Error"
            return .failed
        }
    }

    private func startFreshIfShowingAnswer() {
        if solution != nil { reset() }
    }

    /// Pressing an operator, a/b or xʸ after "=" keeps going from the answer.
    private func continueFromAnswer() {
        guard let previous = solution else { return }
        reset()
        if let number = previous.number {
            for item in CalculatorModel.items(for: number) { insert(item) }
        }
    }

    /// Keypad items for a number: 7, (−2), or a stacked fraction for 5/6.
    private static func items(for number: Num) -> [EditItem] {
        func digits(_ text: String) -> [EditItem] {
            text.map { EditItem.symbol(String($0)) }
        }
        if case .exact(let r) = number, !r.isInteger {
            let bar = EditItem.fraction(EditRow(items: digits(String(abs(r.numerator)))),
                                        EditRow(items: digits(String(r.denominator))))
            return r.isNegative ? [.symbol("("), .symbol("−"), bar, .symbol(")")] : [bar]
        }
        let plain = digits(plainDecimal(abs(number.double)))
        guard number.isNegative else { return plain }
        return [EditItem.symbol("("), EditItem.symbol("−")] + plain + [EditItem.symbol(")")]
    }

    /// A positive number as plain digits, never in 1e+15 style.
    private static func plainDecimal(_ x: Double) -> String {
        if x == x.rounded() && x < 1e15 { return String(Int(x)) }
        var text = String(format: "%.10f", x)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }
}
