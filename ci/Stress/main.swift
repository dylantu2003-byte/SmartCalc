// Runs SmartCalc's solver on one problem and prints the result as one line of JSON.
// ci/Stress/check.py runs this once per problem (so a crash or a hang only affects that problem)
// and checks each answer against SymPy.
import Foundation

let problem = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ""
var result: [String: Any] = ["problem": problem]
let started = Date()
do {
    let solution = try MathSolver.solve(problem)
    result["answer"] = solution.answerText
    result["notes"] = solution.notes
    result["steps"] = solution.steps.map { "\($0.explanation)  |  \($0.math.plainText)" }
} catch {
    result["error"] = "\(error)"
}
result["seconds"] = Date().timeIntervalSince(started)
let data = try JSONSerialization.data(withJSONObject: result, options: [])
print(String(decoding: data, as: UTF8.self))
