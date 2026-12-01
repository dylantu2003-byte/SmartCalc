import SwiftUI
import WatchKit

/// Tip and bill splitter. Tap a wheel, then turn the Digital Crown to change it.
struct TipView: View {
    @Environment(HistoryStore.self) private var history
    @AppStorage("tipPercent") private var percent = 18
    @AppStorage("tipPeople") private var people = 1
    @AppStorage("tipBill") private var bill = 0.0
    @State private var isEditingBill = false

    private var tip: Double { bill * Double(percent) / 100 }
    private var total: Double { bill + tip }
    private var each: Double { total / Double(max(people, 1)) }

    /// The latest answer that could be a bill: money or a plain number, not "8.05 km".
    private var suggestedBill: HistoryItem? {
        history.items.first { item in
            item.value > 0 && item.result.rangeOfCharacter(from: .letters) == nil
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 8) {
                    Button {
                        isEditingBill = true
                    } label: {
                        HStack {
                            Text("Bill")
                            Spacer()
                            Text(NumberFormat.money(bill))
                                .fontWeight(.semibold)
                        }
                    }

                    HStack(spacing: 4) {
                        Picker("Tip", selection: $percent) {
                            ForEach(0...40, id: \.self) { value in
                                Text("\(value)%").tag(value)
                            }
                        }
                        Picker("People", selection: $people) {
                            ForEach(1...20, id: \.self) { value in
                                Text("\(value)").tag(value)
                            }
                        }
                    }
                    .pickerStyle(.wheel)
                    .frame(height: 72)

                    VStack(spacing: 3) {
                        amountRow("Tip", tip)
                        amountRow("Total", total)
                        if people > 1 {
                            amountRow("Each", each)
                                .foregroundStyle(.orange)
                        }
                    }

                    if let suggestion = suggestedBill, suggestion.value != bill {
                        Button("Use \(suggestion.result) as bill") {
                            bill = suggestion.value
                        }
                        .font(.footnote)
                    }
                }
            }
            .navigationTitle("Tip")
            .sheet(isPresented: $isEditingBill) {
                AmountPad(title: "Bill", value: $bill)
            }
        }
    }

    private func amountRow(_ label: String, _ amount: Double) -> some View {
        HStack {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer()
            Text(NumberFormat.money(amount))
                .fontWeight(.semibold)
        }
    }
}

/// A small number pad for typing an amount, shown as a sheet.
struct AmountPad: View {
    let title: String
    @Binding var value: Double
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    private let rows: [[String]] = [
        ["1", "2", "3"],
        ["4", "5", "6"],
        ["7", "8", "9"],
        [".", "0", "⌫"],
    ]

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                let spacing: CGFloat = 3
                let displayHeight: CGFloat = 30
                let keyHeight = max(18, (proxy.size.height - displayHeight - spacing * 4) / 4)

                VStack(spacing: spacing) {
                    Text(text.isEmpty ? "0" : text)
                        .font(.system(size: 26, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .minimumScaleFactor(0.5)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .frame(height: displayHeight)

                    ForEach(rows, id: \.self) { row in
                        HStack(spacing: spacing) {
                            ForEach(row, id: \.self) { key in
                                Button {
                                    tap(key)
                                } label: {
                                    Group {
                                        if key == "⌫" {
                                            Image(systemName: "delete.left")
                                        } else {
                                            Text(key)
                                        }
                                    }
                                    .font(.system(size: 20, weight: .medium, design: .rounded))
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .background(Color(white: 0.2), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                }
                                .buttonStyle(KeyPressStyle())
                                .frame(height: keyHeight)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 2)
            .navigationTitle(title)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        value = Double(text) ?? 0
                        dismiss()
                    }
                }
            }
        }
        .onAppear {
            if value == 0 {
                text = ""
            } else if value == value.rounded() {
                text = String(format: "%.0f", value)
            } else {
                text = String(format: "%.2f", value)
            }
        }
    }

    private func tap(_ key: String) {
        switch key {
        case "⌫":
            if !text.isEmpty { text.removeLast() }
        case ".":
            if !text.contains(".") { text += text.isEmpty ? "0." : "." }
        default:
            guard text.count < 9 else { return }
            // Money: at most two digits after the point.
            if let dot = text.firstIndex(of: "."), text.distance(from: dot, to: text.endIndex) > 2 { return }
            text = text == "0" ? key : text + key
        }
        WKInterfaceDevice.current().play(.click)
    }
}
