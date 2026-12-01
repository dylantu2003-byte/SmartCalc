import SwiftUI
import WatchKit

/// The keypad calculator: a display on top and a 4 × 5 grid of keys.
/// Tap "fn" to swap the top row for %, √, xʸ and π.
struct CalculatorView: View {
    @Environment(CalculatorModel.self) private var calculator
    @Environment(HistoryStore.self) private var history

    private var rows: [[CalcKey]] {
        let top: [CalcKey] = calculator.fnMode
            ? [.percent, .sqrt, .op("^"), .pi]
            : [.clear, .paren, .backspace, .op("÷")]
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
            let displayHeight = proxy.size.height * 0.22
            let keyHeight = max(18, (proxy.size.height - displayHeight - spacing * rowCount) / rowCount)

            VStack(spacing: spacing) {
                display
                    .frame(height: displayHeight)

                ForEach(0..<rows.count, id: \.self) { rowIndex in
                    HStack(spacing: spacing) {
                        ForEach(rows[rowIndex], id: \.self) { key in
                            KeyButton(key: key, highlighted: key == .fn && calculator.fnMode) {
                                press(key)
                            }
                            .frame(height: keyHeight)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 2)
        .onAppear {
            // Launching with `-demoKeys "12×(3+4)="` types those keys. Used for screenshots.
            if let keys = UserDefaults.standard.string(forKey: "demoKeys") {
                calculator.reset()
                calculator.type(keys)
            }
        }
    }

    private var display: some View {
        VStack(alignment: .trailing, spacing: 0) {
            Text(calculator.subText)
                .font(.system(size: 12, design: .rounded))
                .foregroundStyle(calculator.errorMessage == nil ? Color.secondary : Color.red)
                .lineLimit(1)
                .truncationMode(.head)
            Text(calculator.mainText)
                .font(.system(size: 32, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .minimumScaleFactor(0.35)
                .lineLimit(1)
                .truncationMode(.head)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .padding(.leading, 4)
        .padding(.trailing, 12)   // keeps the numbers clear of the page dots on the right edge
        .accessibilityElement(children: .combine)
    }

    private func press(_ key: CalcKey) {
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

struct KeyButton: View {
    let key: CalcKey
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
        .accessibilityLabel(key.accessibilityName)
    }

    @ViewBuilder
    private var label: some View {
        if key == .backspace {
            Image(systemName: "delete.left")
        } else {
            Text(key.label)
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

/// Shrinks and dims a key while it's pressed.
struct KeyPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.93 : 1)
            .opacity(configuration.isPressed ? 0.65 : 1)
    }
}
