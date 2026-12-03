import SwiftUI
import WatchKit

/// The keypad calculator. a/b makes a stacked fraction, xʸ an exponent, and while
/// you're in a box "=" becomes "→" to move on. Tap an answer to see the steps.
/// "fn" swaps the top row for ( ), √, abc and ÷. "abc" shows letters, the = sign,
/// < > ≤ ≥ and the comma between equations; then the green key says "Solve".
/// "f(x)" shows |x|, log, ln, sin, cos, tan, eˣ, d/dx, ∫, min and max, then f(, g( and f⁻¹
/// for functions and inverses, ⁿ√ for cube and other roots, and ± for ±√.
struct CalculatorView: View {
    @Environment(CalculatorModel.self) private var calculator
    @Environment(HistoryStore.self) private var history
    @State private var showingSteps = false
    @State private var showingAlphabet = false

    private var rows: [[CalcKey]] {
        if calculator.functionsMode {
            return [
                [.function("abs"), .function("log"), .function("logₙ"), .function("ln")],
                [.function("sin"), .function("cos"), .function("tan"), .function("eˣ")],
                [.calculus("d/dx"), .calculus("∫"), .calculus("min"), .calculus("max")],
                [.function("f("), .function("g("), .function("f⁻¹"), .function("ⁿ√")],
                [.abc, .sqrt, .function("±"), .functions],
            ]
        }
        if calculator.lettersMode {
            return [
                [.letter("x"), .letter("y"), .letter("z"), .equalsSign],
                [.symbol("<"), .symbol(">"), .symbol("≤"), .symbol("≥")],
                [.letter("a"), .letter("b"), .letter("c"), .symbol(",")],
                [.letter("m"), .letter("n"), .letter("t"), .pi],
                [.abc, .letter("k"), .functions, .allLetters],
            ]
        }
        let top: [CalcKey] = calculator.fnMode
            ? [.paren, .sqrt, .abc, .op("÷")]
            : [.clear, .fraction, .power, .backspace]
        return [
            top,
            [.digit("7"), .digit("8"), .digit("9"), .op("×")],
            [.digit("4"), .digit("5"), .digit("6"), .op("−")],
            [.digit("1"), .digit("2"), .digit("3"), .op("+")],
            [.fn, .digit("0"), .dot, .equals],
        ]
    }

    var body: some View {
        GeometryReader { proxy in
            let spacing: CGFloat = 3
            let rowCount = CGFloat(rows.count)
            let displayHeight = proxy.size.height * 0.32
            let keyHeight = max(18, (proxy.size.height - displayHeight - spacing * rowCount) / rowCount)

            VStack(spacing: spacing) {
                display
                    .frame(height: displayHeight)

                ForEach(0..<rows.count, id: \.self) { rowIndex in
                    HStack(spacing: spacing) {
                        ForEach(rows[rowIndex], id: \.self) { key in
                            KeyButton(
                                key: key,
                                title: title(for: key),
                                highlighted: (key == .fn && calculator.fnMode) || (key == .abc && calculator.lettersMode)
                                    || (key == .functions && calculator.functionsMode)
                            ) {
                                press(key)
                            }
                            .frame(height: keyHeight)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 2)
        .sheet(isPresented: $showingAlphabet) {
            AlphabetSheet { letter in
                calculator.press(.letter(letter))
                showingAlphabet = false
            }
        }
        .sheet(isPresented: $showingSteps) {
            if let solution = calculator.solution {
                NavigationStack {
                    StepsView(solution: solution)
                        .navigationTitle("Steps")
                }
            }
        }
        .onAppear {
            // Launch arguments for screenshots: -demoKeys "1/2>+1/3>=" types those keys,
            // -demoShowSteps YES opens the steps.
            if let keys = UserDefaults.standard.string(forKey: "demoKeys") {
                calculator.reset()
                calculator.type(keys)
                if UserDefaults.standard.bool(forKey: "demoShowSteps"), calculator.solution != nil {
                    showingSteps = true
                }
            }
        }
    }

    private var display: some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text(calculator.subText)
                .font(.system(size: 12, design: .rounded))
                .foregroundStyle(calculator.errorMessage == nil ? Color.secondary : Color.red)
                .lineLimit(1)
                .truncationMode(.head)
                .padding(.leading, calculator.solution == nil ? 0 : 50)
            FitToSize {
                MathView(row: calculator.displayRow, size: 26)
                    .foregroundStyle(calculator.solution == nil ? Color.primary : Color.orange)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .padding(.leading, 4)
        .padding(.trailing, 12)   // keeps the numbers clear of the page dots on the right edge
        .overlay(alignment: .topLeading) {
            if calculator.solution != nil {
                Label("Steps", systemImage: "list.number")
                    .font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.orange.opacity(0.35), in: Capsule())
                    .padding(.leading, 4)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if calculator.solution != nil { showingSteps = true }
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint(calculator.solution != nil ? "Shows the steps" : "")
    }

    /// The green key reads "→" inside a box and "Solve" for equations.
    private func title(for key: CalcKey) -> String? {
        guard key == .equals else { return nil }
        if calculator.isInsideBox { return "→" }
        return calculator.isEquation ? "Solve" : nil
    }

    private func press(_ key: CalcKey) {
        if key == .allLetters {
            showingAlphabet = true
            return
        }
        switch calculator.press(key) {
        case .evaluated(let input, let value, let display):
            history.add(input: input, result: display, value: value)
            WKInterfaceDevice.current().play(.success)
        case .failed:
            WKInterfaceDevice.current().play(.failure)
        case .nothing:
            WKInterfaceDevice.current().play(.click)
        }
    }
}

/// Every letter a–z, for unknowns the abc keys don't show.
private struct AlphabetSheet: View {
    let onPick: (String) -> Void
    private let letters = "abcdefghijklmnopqrstuvwxyz".map(String.init)
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 4)

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 4) {
                ForEach(letters, id: \.self) { letter in
                    Button {
                        onPick(letter)
                    } label: {
                        Text(letter)
                            .font(.system(size: 20, weight: .medium, design: .rounded))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, minHeight: 34)
                            .background(Color(white: 0.2), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                    .buttonStyle(KeyPressStyle())
                }
            }
            .padding(.horizontal, 2)
        }
    }
}

struct KeyButton: View {
    let key: CalcKey
    var title: String? = nil
    var highlighted = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            label
                .font(.system(size: 19, weight: .medium, design: .rounded))
                .minimumScaleFactor(0.5)
                .lineLimit(1)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(background, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(KeyPressStyle())
        .accessibilityLabel(title == "→" ? "next box" : key.accessibilityName)
    }

    @ViewBuilder
    private var label: some View {
        switch key {
        case .backspace:
            Image(systemName: "delete.left")
        case .fraction:
            FractionKeyGlyph()
        default:
            Text(title ?? key.label)
        }
    }

    private var background: Color {
        if highlighted { return .blue }
        switch key.style {
        case .number: return Color(white: 0.2)
        case .function: return Color(white: 0.36)
        case .operation: return .orange
        case .equals: return .green
        }
    }
}

/// Two little boxes over a bar, like the fraction key on a school calculator.
private struct FractionKeyGlyph: View {
    var body: some View {
        VStack(spacing: 1.5) {
            RoundedRectangle(cornerRadius: 1.5)
                .stroke(lineWidth: 1.2)
                .frame(width: 8, height: 7)
            Rectangle()
                .frame(width: 14, height: 1.5)
            RoundedRectangle(cornerRadius: 1.5)
                .stroke(lineWidth: 1.2)
                .frame(width: 8, height: 7)
        }
    }
}

/// Shrinks and dims a key while it's pressed.
struct KeyPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.93 : 1)
            .opacity(configuration.isPressed ? 0.65 : 1)
    }
}
