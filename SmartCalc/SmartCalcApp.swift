import SwiftUI

@main
struct SmartCalcApp: App {
    @State private var history = HistoryStore()
    @State private var calculator = CalculatorModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(history)
                .environment(calculator)
        }
    }
}

/// Five pages; swipe up/down or turn the Digital Crown to move between them.
struct ContentView: View {
    enum Page: Hashable {
        case calculator, solve, ask, tip, history
    }

    @Environment(CalculatorModel.self) private var calculator
    @State private var page: Page = ContentView.startPage

    /// Launching with `-startPage solve` (or ask / tip / history) opens that page. Used for screenshots.
    private static var startPage: Page {
        switch UserDefaults.standard.string(forKey: "startPage") {
        case "solve": return .solve
        case "ask": return .ask
        case "tip": return .tip
        case "history": return .history
        default: return .calculator
        }
    }

    var body: some View {
        TabView(selection: $page) {
            CalculatorView()
                .tag(Page.calculator)
            SolveView(onUseResult: useResult)
                .tag(Page.solve)
            AskView(onUseResult: useResult)
                .tag(Page.ask)
            TipView()
                .tag(Page.tip)
            HistoryView(onUseResult: useResult)
                .tag(Page.history)
        }
        .tabViewStyle(.verticalPage)
    }

    /// Sends a number to the calculator and jumps back to it.
    private func useResult(_ value: Double) {
        calculator.insert(value)
        withAnimation {
            page = .calculator
        }
    }
}

#Preview {
    ContentView()
        .environment(HistoryStore())
        .environment(CalculatorModel())
}
