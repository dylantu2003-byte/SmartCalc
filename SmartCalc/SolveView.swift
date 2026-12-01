import SwiftUI
import WatchKit

/// Write (Scribble), say or type a problem and get the answer with every step:
/// "3(x − 2) = 2x + 5", "x² − 5x + 6 = 0", "1/2 + 1/3", "(x + 1)(x − 1)".
struct SolveView: View {
    @Environment(HistoryStore.self) private var history
    var onUseResult: (Double) -> Void

    @State private var problem = ""
    @State private var solution: MathSolution? = nil
    @State private var errorMessage: String? = nil

    private let examples = [
        "2x + 3 = 11",
        "3(x − 2) = 2x + 5",
        "x/4 + 1 = 3",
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
                TextField("Write or say a problem", text: $problem)
                    .onSubmit { solve(problem) }

                if let solution {
                    Section {
                        AnswerCard(solution: solution)
                    }
                    if !solution.steps.isEmpty {
                        Section("Steps") {
                            ForEach(solution.steps) { step in
                                StepRow(step: step)
                            }
                        }
                    }
                    if let value = solution.value {
                        Button("Use in calculator", systemImage: "plus.forwardslash.minus") {
                            onUseResult(value)
                        }
                    }
                } else if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }

                Section("Try") {
                    ForEach(examples, id: \.self) { example in
                        Button(example) {
                            problem = example
                            solve(example)
                        }
                        .font(.footnote)
                    }
                }
            }
            .navigationTitle("Solve")
        }
        .onAppear {
            // Launching with `-demoProblem "x² − 5x + 6 = 0"` solves that. Used for screenshots.
            if solution == nil, let demo = UserDefaults.standard.string(forKey: "demoProblem") {
                problem = demo
                solve(demo)
            }
        }
    }

    private func solve(_ text: String) {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        do {
            let result = try MathSolver.solve(text)
            solution = result
            errorMessage = nil
            history.add(input: result.problem.plainText, result: result.answerText, value: result.value ?? 0)
            WKInterfaceDevice.current().play(.success)
        } catch {
            solution = nil
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Couldn't solve that"
            WKInterfaceDevice.current().play(.failure)
        }
    }
}
