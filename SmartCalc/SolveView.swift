import SwiftUI
import WatchKit

/// Write (Scribble), say or type a problem and get the answer with every step:
/// "3(x − 2) = 2x + 5", "x² − 5x + 6 = 0", "1/2 + 1/3", "(x + 1)(x − 1)", "|2x − 3| = 7",
/// "2^x = 32", "y = mx + b for x", "line through (1, 2) and (3, 8)", "f(x) = 2x + 3, f(4)".
struct SolveView: View {
    @Environment(HistoryStore.self) private var history
    var onUseResult: (Double) -> Void

    @State private var problem = ""
    @State private var solution: MathSolution? = nil
    @State private var errorMessage: String? = nil

    private let examples = [
        "2x + 3 = 11",
        "3(x − 2) = 2x + 5",
        "x² − 5x + 6 = 0",
        "x² + 6x + 3 = 0",
        "1/2 + 1/3",
        "(x + 1)(x − 1)",
        "x² + 5x + 6",
        "(x² − 9)/(x − 3)",
        "|2x − 3| = 7",
        "√(2x + 1) = x − 1",
        "2^x = 32",
        "log₂(x) = 5",
        "log(x) + log(x − 3) = 1",
        "2x + 3y = 6",
        "y = mx + b for x",
        "2x + y = 5, x − y = 1",
        "x + y + z = 6, 2x − y + z = 3, x + 2y − z = 2",
        "y = x², y = x + 2",
        "2x + 3 < 11",
        "−3 < 2x + 1 < 7",
        "|x − 1| < 4",
        "x² − 5x + 6 < 0",
        "2x + 3 when x = 4",
        "f(x) = x² + 1, f(3)",
        "line through (1, 2) and (3, 8)",
        "vertex of x² − 4x + 1",
        "x² + 6x + 5 = 0 by completing the square",
        "d/dx x³ − 3x",
        "integral of x² from 0 to 3",
        "minimum of x² − 4x + 1",
        "sin(x) = 0.5",
        "∛168",
        "±√(49x⁴)",
        "∛(−(y − 9)⁹)",
        "{(7, 7), (4, 9), (3, −7)}",
        "inverse of h(x) = (x − 4)/3",
        "f(x) = 3x + 1, g(x) = (x − 1)/3",
        "f(x) = 2x + 1, g(x) = x², f(g(x))",
        "343^(−4/3)",
        "(9n⁴)^(1/2)",
        "(√10)³ in exponential form",
    ]

    private let tips = [
        "Keypad: abc gives letters; f(x) gives |x|, log, ln, sin, cos, tan, eˣ, ⁿ√, ±, f(, g( and f⁻¹.",
        "Two or three equations: put a comma between them.",
        "Absolute value: |x − 3| or “absolute value of x − 3”.",
        "Logs: log(100), log₂(8), log2(8) or “log base 2 of 8”. ln(x) is the natural log.",
        "Formulas: add “for” and a letter, like A = πr² for r.",
        "Put in a value: 2x + 3 when x = 4.",
        "Functions: f(x) = 2x + 3, f(4).",
        "Roots: ∛8, ⁴√x, or “cube root of 8”. On the keypad, f(x) then ⁿ√: the small number, →, then the inside.",
        "Inverses: f(x) = 3x + 1, f⁻¹(x) or “inverse of f(x) = 3x + 1”. Two functions: checks if they're inverses.",
        "Combining: f(x) = 2x, g(x) = x + 1, then f(g(x)), (f∘g)(x) or (f + g)(x).",
        "Points: {(1, 2), (3, 4)} gives the inverse, domain and range.",
        "Fraction powers: 7^(1/2) gives √7, 36^(3/2) gives 216. Add “radical form” or “exponential form” to pick one.",
        "Keypad fraction power: xʸ, then a/b inside it: 7, xʸ, 1, a/b, 2.",
        "Lines: line through (1, 2) and (3, 8), slope of …, midpoint of …, distance from … to ….",
        "Parabolas: vertex of …, zeros of …, complete the square ….",
        "Or just say it: “two x plus three equals eleven”.",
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

                Section("How to enter") {
                    ForEach(tips, id: \.self) { tip in
                        Text(tip)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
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
