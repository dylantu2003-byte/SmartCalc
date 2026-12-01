import SwiftUI

/// The iPhone side of SmartCalc. Its main job is to carry the Apple Watch app when
/// sideloading, but it also has the step-by-step solver.
@main
struct SmartCalcPhoneApp: App {
    var body: some Scene {
        WindowGroup {
            PhoneSolveView()
        }
    }
}

struct PhoneSolveView: View {
    @State private var problem = ""
    @State private var solution: MathSolution? = nil
    @State private var errorMessage: String? = nil

    private let examples = [
        "3(x − 2) = 2x + 5",
        "x² − 5x + 6 = 0",
        "1/2 + 1/3",
        "(2/3)² + 2³",
        "(x + 1)(x − 1)",
        "x³ − 6x² + 11x − 6 = 0",
        "d/dx x³ − 3x",
        "∫ 2x dx",
        "integral of x² from 0 to 3",
        "minimum of x² − 4x + 1",
        "2x + y = 5, x − y = 1",
        "2x + 3 < 11",
        "x² − 5x + 6 < 0",
        "sin(x) = 0.5",
    ]

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label("SmartCalc is an Apple Watch app. If it isn't on your watch yet, open the Watch app on this iPhone, scroll down to Available Apps and tap Install next to SmartCalc.",
                          systemImage: "applewatch")
                        .font(.footnote)
                }

                Section("Solve on iPhone") {
                    TextField("Type a problem, e.g. 2x + 3 = 11", text: $problem)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit { solve(problem) }
                    Button("Solve") { solve(problem) }
                }

                if let solution {
                    Section("Answer") {
                        AnswerCard(solution: solution)
                    }
                    if !solution.steps.isEmpty {
                        Section("Steps") {
                            ForEach(solution.steps) { step in
                                StepRow(step: step)
                            }
                        }
                    }
                } else if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                    }
                }

                Section("Try") {
                    ForEach(examples, id: \.self) { example in
                        Button(example) {
                            problem = example
                            solve(example)
                        }
                    }
                }
            }
            .navigationTitle("SmartCalc")
        }
    }

    private func solve(_ text: String) {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        do {
            solution = try MathSolver.solve(text)
            errorMessage = nil
        } catch {
            solution = nil
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Couldn't solve that"
        }
    }
}
