// Command-line tests for the parts of SmartCalc that don't need a watch:
// the expression evaluator, the Ask parser, unit conversion and the keypad logic.
// The GitHub workflow compiles this together with those source files and runs it.
import Foundation

var passed = 0
var failed = 0

func check(_ name: String, _ condition: Bool, _ detail: @autoclosure () -> String = "") {
    if condition {
        passed += 1
    } else {
        failed += 1
        print("FAIL  \(name)  \(detail())")
    }
}

func close(_ actual: Double?, _ expected: Double) -> Bool {
    guard let actual else { return false }
    return abs(actual - expected) <= 1e-6 * max(1, abs(expected))
}

// MARK: Expression evaluator

let expressions: [(String, Double)] = [
    ("12×(3+4)", 84),
    ("80+15%", 92),
    ("80−15%", 68),
    ("20%×50", 10),
    ("2^3^2", 512),
    ("−2^2", -4),
    ("(−5)^2", 25),
    ("√16+2", 6),
    ("2π", 2 * Double.pi),
    ("5!", 120),
    ("10 mod 3", 1),
    ("(3+4", 7),
    ("5×−3", -15),
    ("sin(30)", 0.5),
    ("sin 180", 0),
    ("50%", 0.5),
    ("2(3)", 6),
    ("1e3+1", 1001),
    ("3x4", 12),
    ("1/4", 0.25),
    ("0.1+0.2", 0.3),
]
for (input, expected) in expressions {
    let value = try? ExpressionEvaluator.evaluate(input)
    check("evaluate \(input)", close(value, expected), "got \(String(describing: value)), want \(expected)")
}

for bad in ["1÷0", "5+", "√−4", "()", "hello", ""] {
    let value = try? ExpressionEvaluator.evaluate(bad)
    check("rejects \"\(bad)\"", value == nil, "got \(String(describing: value))")
}

// MARK: Number formatting

check("0.1+0.2 shows as 0.3",
      NumberFormat.display((try? ExpressionEvaluator.evaluate("0.1+0.2")) ?? 0) == "0.3",
      NumberFormat.display((try? ExpressionEvaluator.evaluate("0.1+0.2")) ?? 0))
for x in [84.0, -5.5, 1e15, 1.5e-7, 1.0 / 3.0] {
    let text = NumberFormat.editable(x)
    let back = try? ExpressionEvaluator.evaluate(text)
    check("round trip \(x) via \(text)", close(back, x), "got \(String(describing: back))")
}

// MARK: Ask parser

let questions: [(String, Double)] = [
    ("15% tip on 84.50 split 3 ways", 97.175 / 3),
    ("15% tip on $84.50", 12.675),
    ("tip 20% on 60", 12),
    ("tip on 60 at 20%", 12),
    ("60 with a 20% tip", 12),
    ("split 120 between 4 people", 30),
    ("120 split 4 ways", 30),
    ("20% off 79.99", 63.992),
    ("What's 20% of 150?", 30),
    ("40 is what percent of 160", 25),
    ("what percent of 160 is 40", 25),
    ("30 is 20% of what", 150),
    ("percent change from 50 to 75", 50),
    ("5 miles in km", 8.04672),
    ("72 f to c", 22.222222222),
    ("72 degrees fahrenheit to celsius", 22.222222222),
    ("10 kg in lbs", 22.046226218),
    ("100 km/h to mph", 62.137119224),
    ("how many cups in a gallon", 16),
    ("how many feet in a mile", 5280),
    ("12 inches to cm", 30.48),
    ("square root of 144", 12),
    ("twelve times seven plus three", 87),
    ("one hundred and five divided by five", 21),
    ("twenty-five percent of eighty", 20),
    ("five point five plus one", 6.5),
    ("2 to the power of 10", 1024),
    ("3 squared", 9),
    ("half of 250", 125),
    ("1,234 + 1", 1235),
]
for (question, expected) in questions {
    let answer = SmartParser.answer(for: question)
    let got = answer.map { "\($0.value) [\($0.title)]" } ?? "nil"
    check("ask \"\(question)\"", close(answer?.value, expected), "got \(got), want \(expected)")
}

for nonsense in ["banana", "tip", "how many apples in a tree"] {
    let answer = SmartParser.answer(for: nonsense)
    check("ask rejects \"\(nonsense)\"", answer == nil, "got \(String(describing: answer))")
}

// MARK: Solver: arithmetic with fractions and powers (exact answers)

let arithmetic: [(String, String)] = [
    ("1/2 + 1/3", "5/6"),
    ("1/2 − 3/4", "−1/4"),
    ("2 + 1/3", "7/3"),
    ("0.5 + 1/4", "3/4"),
    ("6/8", "3/4"),
    ("2 × 3/4", "3/2"),
    ("3/4 ÷ 1/2", "3/2"),
    ("(2/3)^2", "4/9"),
    ("(2/3)² + 2³", "76/9"),
    ("2^3 + 4×5", "28"),
    ("2^-1", "1/2"),
    ("√(9/4)", "3/2"),
    ("12 × (3 + 4) − 2³", "76"),
    ("5 − 7", "−2"),
    ("10 ÷ 4", "5/2"),
]
for (problem, expected) in arithmetic {
    do {
        let solution = try MathSolver.solve(problem)
        check("solve \(problem)", solution.answerText == expected, "got \(solution.answerText), want \(expected)")
        check("solve \(problem) shows steps", !solution.steps.isEmpty || !problem.contains(where: { "+−×÷/^√²³".contains($0) }),
              "no steps")
    } catch {
        check("solve \(problem)", false, "threw \(error)")
    }
}

if let steps = try? MathSolver.solve("1/2 + 1/3").steps.map(\.explanation) {
    check("fraction steps explain the common bottom number",
          steps.contains { $0.contains("same bottom number") } && steps.contains { $0.contains("top numbers") },
          "steps: \(steps)")
}

let approximate = try? MathSolver.solve("√2")
check("√2 is a decimal", approximate?.answerText == "1.414213562", "got \(String(describing: approximate?.answerText))")

// MARK: Solver: equations

let equations: [(String, String)] = [
    ("2x + 3 = 11", "x = 4"),
    ("3(x − 2) = 2x + 5", "x = 11"),
    ("x/4 + 1 = 3", "x = 8"),
    ("11 = 2x + 3", "x = 4"),
    ("1/2x + 1/3 = 1", "x = 4/3"),
    ("5 − x = 2", "x = 3"),
    ("3y = 7", "y = 7/3"),
    ("x² − 5x + 6 = 0", "x = 2 or x = 3"),
    ("x^2 = 9", "x = −3 or x = 3"),
    ("x² + 2x = 0", "x = −2 or x = 0"),
    ("2x² + 3x − 2 = 0", "x = −2 or x = 1/2"),
    ("x² − 4x + 4 = 0", "x = 2"),
    ("x² + 1 = 0", "No real solution"),
    ("2x + 1 = 2x + 3", "No solution"),
    ("x + x = 2x", "Every number works"),
    ("two x plus three equals eleven", "x = 4"),
    ("x squared minus 9 equals 0", "x = −3 or x = 3"),
    ("2 + 2 = 4", "True"),
]
for (problem, expected) in equations {
    do {
        let solution = try MathSolver.solve(problem)
        check("solve \(problem)", solution.answerText == expected, "got \(solution.answerText), want \(expected)")
    } catch {
        check("solve \(problem)", false, "threw \(error)")
    }
}

if let linear = try? MathSolver.solve("3(x − 2) = 2x + 5") {
    let explanations = linear.steps.map(\.explanation)
    check("linear steps expand, move and check",
          explanations.first == "Expand brackets and combine like terms"
            && explanations.contains("Subtract 2x from both sides")
            && explanations.contains("Add 6 to both sides")
            && (explanations.last ?? "").hasPrefix("Check"),
          "steps: \(explanations)")
}

// MARK: Solver: simplifying

let simplifications: [(String, String)] = [
    ("2x + 3x − 4", "5x − 4"),
    ("(x + 1)(x − 1)", "x² − 1"),
    ("(x + 2)²", "x² + 4x + 4"),
]
for (problem, expected) in simplifications {
    let solution = try? MathSolver.solve(problem)
    check("simplify \(problem)", solution?.answerText == expected, "got \(String(describing: solution?.answerText))")
}

for bad in ["1/0", "x¹³ = 8", "= 5", "hello there"] {
    let solution = try? MathSolver.solve(bad)
    check("solve rejects \"\(bad)\"", solution == nil, "got \(String(describing: solution?.answerText))")
}

// MARK: Keypad with fraction and exponent boxes

let calculator = CalculatorModel()

calculator.type("12×(3+4)=")
check("keys 12×(3+4)=", calculator.solution?.answerText == "84", "got \(String(describing: calculator.solution?.answerText))")

calculator.type("+1=")
check("keeps going from the answer", calculator.solution?.answerText == "85", "got \(String(describing: calculator.solution?.answerText))")

calculator.reset()
calculator.type("1/2>+1/3>=")
check("keys 1/2 + 1/3 = 5/6", calculator.solution?.answerText == "5/6", "got \(String(describing: calculator.solution?.answerText))")

calculator.type("+1/6>=")
check("keeps going from a fraction answer", calculator.solution?.answerText == "1", "got \(String(describing: calculator.solution?.answerText))")

calculator.reset()
calculator.type("2^3+1=")
check("+ ends an exponent", calculator.solution?.answerText == "9", "got \(String(describing: calculator.solution?.answerText))")

calculator.reset()
calculator.type("2^3>+1/2>")
check("live preview of a fraction sum", calculator.subText == "= 17/2", "shows \(calculator.subText)")

calculator.reset()
calculator.type("3/")
check("a/b pulls the number into the top", calculator.row.linearText == "⟦3⟧⁄⟦⟧" && calculator.isInsideBox,
      "row \(calculator.row.linearText)")
calculator.type("4=")
check("= moves out of the box first", !calculator.isInsideBox && calculator.solution == nil, "still inside")
calculator.type("=")
check("then = solves", calculator.solution?.answerText == "3/4", "got \(String(describing: calculator.solution?.answerText))")

calculator.reset()
calculator.type("/>>=")
check("empty boxes are an error", calculator.errorMessage == "Fill in the empty boxes",
      "error \(String(describing: calculator.errorMessage))")

calculator.reset()
calculator.type("5+×")
check("new operator replaces the old one", calculator.row.linearText == "5×", "row \(calculator.row.linearText)")

calculator.reset()
calculator.type("5×−3=")
check("minus after × makes a negative", calculator.solution?.answerText == "−15", "got \(String(describing: calculator.solution?.answerText))")

calculator.reset()
calculator.type("7=8")
check("a digit after = starts fresh", calculator.row.linearText == "8", "row \(calculator.row.linearText)")

calculator.reset()
calculator.type("2(3=")
check("bracket after a number multiplies", calculator.solution?.answerText == "6", "got \(String(describing: calculator.solution?.answerText))")

calculator.reset()
calculator.type("1.2.3")
check("only one decimal point per number", calculator.row.linearText == "1.23", "row \(calculator.row.linearText)")

calculator.reset()
calculator.type("9/0>=")
check("divide by zero shows an error", calculator.errorMessage == "Can't divide by zero",
      "error \(String(describing: calculator.errorMessage))")

calculator.reset()
calculator.type("2^<<")
check("⌫ removes an empty exponent box", calculator.row.linearText == "" && !calculator.isInsideBox,
      "row \(calculator.row.linearText)")

// MARK: Keypad equations with letters ("~" is the = sign key)

calculator.reset()
calculator.type("2x+3~11")
check("letters make it an equation", calculator.isEquation && calculator.row.linearText == "2x+3=11",
      "row \(calculator.row.linearText)")
calculator.type("=")
check("keys 2x + 3 = 11 solve", calculator.solution?.answerText == "x = 4",
      "got \(String(describing: calculator.solution?.answerText)) \(String(describing: calculator.errorMessage))")

calculator.reset()
calculator.type("x^2>−5x+6~0=")
check("keys x² − 5x + 6 = 0 solve", calculator.solution?.answerText == "x = 2 or x = 3",
      "got \(String(describing: calculator.solution?.answerText)) \(String(describing: calculator.errorMessage))")

calculator.reset()
calculator.type("x/4>+1~3=")
check("keys x/4 + 1 = 3 solve", calculator.solution?.answerText == "x = 8",
      "got \(String(describing: calculator.solution?.answerText)) \(String(describing: calculator.errorMessage))")

calculator.reset()
calculator.type("3(y−2)~2y+5=")
check("any letter works", calculator.solution?.answerText == "y = 11",
      "got \(String(describing: calculator.solution?.answerText)) \(String(describing: calculator.errorMessage))")

calculator.reset()
calculator.type("2x+3x")
check("simplify on the keypad", calculator.row.linearText == "2x+3x", "row \(calculator.row.linearText)")
calculator.type("=")
check("2x + 3x simplifies", calculator.solution?.answerText == "5x", "got \(String(describing: calculator.solution?.answerText))")

calculator.reset()
calculator.type("xy")
check("two letters side by side multiply", calculator.row.linearText == "x×y", "row \(calculator.row.linearText)")

calculator.reset()
calculator.type("x2")
check("a digit after a letter multiplies", calculator.row.linearText == "x×2", "row \(calculator.row.linearText)")

calculator.reset()
calculator.type("x~1~")
check("only one = sign", calculator.errorMessage == "An equation has just one =" && calculator.row.linearText == "x=1",
      "row \(calculator.row.linearText) error \(String(describing: calculator.errorMessage))")

calculator.reset()
calculator.type("~−2")
check("= needs a left side first", calculator.row.linearText == "−2", "row \(calculator.row.linearText)")

calculator.reset()
calculator.press(.abc)
check("abc shows letters", calculator.lettersMode, "not in letters mode")
calculator.press(.letter("x"))
check("letters go back to numbers after one", !calculator.lettersMode, "still in letters mode")

// MARK: Higher powers and calculus

let advanced: [(String, String)] = [
    ("x³ − 6x² + 11x − 6 = 0", "x = 1 or x = 2 or x = 3"),
    ("x³ = 8", "x = 2"),
    ("x^4 − 5x^2 + 4 = 0", "x = −2 or x = −1 or x = 1 or x = 2"),
    ("x³ + x = 0", "x = 0"),
    ("2x³ − x² − 2x + 1 = 0", "x = −1 or x = 1/2 or x = 1"),
    ("x² = x² + 2x + 4", "x = −2"),
    ("d/dx x^3 − 3x", "3x² − 3"),
    ("derivative of 2x^2 + 5", "4x"),
    ("d/dt t^4", "4t³"),
    ("differentiate (x + 1)(x − 1)", "2x"),
    ("∫ 2x dx", "x² + C"),
    ("integral of 3x^2 + 1", "x³ + x + C"),
    ("integral of x^2 from 0 to 3", "9"),
    ("∫ x dx from 1 to 2", "3/2"),
    ("minimum of x^2 − 4x + 1", "Minimum value −3 at x = 2"),
    ("max of −x^2 + 2x", "Maximum value 1 at x = 1"),
    ("find the minimum of f(x) = x^2 + 1", "Minimum value 1 at x = 0"),
    ("minimum of x^3", "No minimum"),
]
for (problem, expected) in advanced {
    do {
        let solution = try MathSolver.solve(problem)
        check("solve \(problem)", solution.answerText == expected, "got \(solution.answerText), want \(expected)")
    } catch {
        check("solve \(problem)", false, "threw \(error)")
    }
}

if let numeric = try? MathSolver.solve("x³ − 2 = 0") {
    check("x³ = 2 is found numerically", close(numeric.value, 1.259921049894873), "got \(String(describing: numeric.value))")
} else {
    check("x³ = 2 is found numerically", false, "threw")
}

if let local = try? MathSolver.solve("minimum of x^3 − 3x") {
    check("odd power gives a local minimum", local.answerText == "Local minimum value −2 at x = 1", "got \(local.answerText)")
}

calculator.reset()
calculator.type("Dx^3>−3x=")
check("keypad d/dx", calculator.solution?.answerText == "3x² − 3",
      "got \(String(describing: calculator.solution?.answerText)) \(String(describing: calculator.errorMessage))")

calculator.reset()
calculator.type("I2x=")
check("keypad ∫", calculator.solution?.answerText == "x² + C",
      "got \(String(describing: calculator.solution?.answerText)) \(String(describing: calculator.errorMessage))")

calculator.reset()
calculator.type("Nx^2>−4x+1=")
check("keypad min", calculator.solution?.answerText == "Minimum value −3 at x = 2",
      "got \(String(describing: calculator.solution?.answerText)) \(String(describing: calculator.errorMessage))")

calculator.reset()
calculator.type("x^3>−8~0=")
check("keypad x³ − 8 = 0", calculator.solution?.answerText == "x = 2",
      "got \(String(describing: calculator.solution?.answerText)) \(String(describing: calculator.errorMessage))")

// MARK: Systems, inequalities and trig

let algebra: [(String, String)] = [
    ("2x + y = 5, x − y = 1", "x = 2, y = 1"),
    ("x + y = 10 and x − y = 2", "x = 6, y = 4"),
    ("3a + 2b = 12; a − b = −1", "a = 2, b = 3"),
    ("y = 2x, x + y = 9", "x = 3, y = 6"),
    ("x + y = 2, 2x + 2y = 4", "Infinitely many solutions"),
    ("x + y = 2, x + y = 3", "No solution"),
    ("2x + 3 < 11", "x < 4"),
    ("−2x ≥ 6", "x ≤ −3"),
    ("5 − x > 2", "x < 3"),
    ("2x + 1 is greater than 7", "x > 3"),
    ("3x <= 2x + 5", "x ≤ 5"),
    ("x is at least 4 minus x", "x ≥ 2"),
    ("x² − 5x + 6 < 0", "2 < x < 3"),
    ("x² − 4 ≥ 0", "x ≤ −2 or x ≥ 2"),
    ("x² + 1 > 0", "Every number works"),
    ("x² + 1 < 0", "No solution"),
    ("x^2 ≤ 0", "x = 0"),
    ("x³ − x > 0", "−1 < x < 0 or x > 1"),
    ("sin(x) = 0.5", "x = 30° or x = 150°"),
    ("cos x = 0", "x = 90° or x = 270°"),
    ("2sin(x) + 1 = 0", "x = 210° or x = 330°"),
    ("tan(x) = 1", "x = 45° or x = 225°"),
    ("sin(x) = 2", "No solution"),
]
for (problem, expected) in algebra {
    do {
        let solution = try MathSolver.solve(problem)
        check("solve \(problem)", solution.answerText == expected, "got \(solution.answerText), want \(expected)")
    } catch {
        check("solve \(problem)", false, "threw \(error)")
    }
}

if let system = try? MathSolver.solve("2x + y = 5, x − y = 1") {
    let explanations = system.steps.map(\.explanation)
    check("system steps eliminate and substitute",
          explanations.contains { $0.contains("cancel") } && explanations.contains { $0.hasPrefix("Put x = 2") },
          "steps: \(explanations)")
}

if let flip = try? MathSolver.solve("−2x ≥ 6") {
    check("dividing by a negative explains the flip",
          flip.steps.contains { $0.explanation.contains("flips the sign") }, "steps: \(flip.steps.map(\.explanation))")
}

// MARK: Factor or not

let factoring: [(String, String)] = [
    // Multiplied out → factor it.
    ("x² + 5x + 6", "(x + 2)(x + 3)"),
    ("2x² + 4x", "2x(x + 2)"),
    ("x² − 9", "(x − 3)(x + 3)"),
    ("x² − 6x + 9", "(x − 3)²"),
    ("2x² + 3x − 2", "(2x − 1)(x + 2)"),
    ("x³ − x", "x(x − 1)(x + 1)"),
    ("x³ − 6x² + 11x − 6", "(x − 1)(x − 2)(x − 3)"),
    ("−x² + x", "−x(x − 1)"),
    ("3x² + 6", "3(x² + 2)"),
    ("6x² + 3x", "3x(2x + 1)"),
    // Can't be factored with whole numbers, or not worth it → leave it.
    ("x² + 1", "x² + 1"),
    ("x² + 2x − 1", "x² + 2x − 1"),
    ("2x + 4", "2x + 4"),
    ("x²", "x²"),
    // Typed with brackets → multiply it out.
    ("(x + 2)(x + 3)", "x² + 5x + 6"),
    ("3(x + 2)", "3x + 6"),
    ("x(x − 1)", "x² − x"),
    // Equations: factor when it splits, quadratic formula when it doesn't.
    ("2x² + 5x + 3 = 0", "x = −3/2 or x = −1"),
    ("4x² − 8x − 12 = 0", "x = −1 or x = 3"),
    ("x² − 6x + 9 = 0", "x = 3"),
    ("6x² − x − 2 = 0", "x = −1/2 or x = 2/3"),
    ("x³ − 2x² − 3x = 0", "x = −1 or x = 0 or x = 3"),
    // Sums and differences of cubes, including the x^{3} way of typing.
    ("125x³ + 8", "(5x + 2)(25x² − 10x + 4)"),
    ("125x^{3}+8", "(5x + 2)(25x² − 10x + 4)"),
    ("factor 125x^3 + 8", "(5x + 2)(25x² − 10x + 4)"),
    ("x³ − 8", "(x − 2)(x² + 2x + 4)"),
    ("2x³ + 16", "2(x + 2)(x² − 2x + 4)"),
    ("125x³ + 8 = 0", "x = −2/5"),
]
for (problem, expected) in factoring {
    do {
        let solution = try MathSolver.solve(problem)
        check("factor or not: \(problem)", solution.answerText == expected, "got \(solution.answerText), want \(expected)")
    } catch {
        check("factor or not: \(problem)", false, "threw \(error)")
    }
}

func explanations(_ problem: String) -> [String] {
    (try? MathSolver.solve(problem))?.steps.map(\.explanation) ?? []
}
check("x² − 5x + 6 = 0 factors", explanations("x² − 5x + 6 = 0").contains { $0.hasPrefix("Factor:") },
      "steps: \(explanations("x² − 5x + 6 = 0"))")
check("2x² + 3x − 2 = 0 uses the a·c rule",
      explanations("2x² + 3x − 2 = 0").contains { $0.contains("a·c") }
        && !explanations("2x² + 3x − 2 = 0").contains { $0.contains("quadratic formula") },
      "steps: \(explanations("2x² + 3x − 2 = 0"))")
check("4x² − 8x − 12 = 0 divides by 4 first", explanations("4x² − 8x − 12 = 0").contains("Divide both sides by 4"),
      "steps: \(explanations("4x² − 8x − 12 = 0"))")
check("x² − 6x + 9 = 0 is a perfect square", explanations("x² − 6x + 9 = 0").contains { $0.contains("perfect square") },
      "steps: \(explanations("x² − 6x + 9 = 0"))")
check("x² + 2x − 1 = 0 uses the formula, not factoring",
      explanations("x² + 2x − 1 = 0").contains { $0.contains("quadratic formula") }
        && !explanations("x² + 2x − 1 = 0").contains { $0.hasPrefix("Factor") },
      "steps: \(explanations("x² + 2x − 1 = 0"))")
check("(x + 2)(x + 3) expands without factoring back",
      !explanations("(x + 2)(x + 3)").contains { $0.contains("Factor") },
      "steps: \(explanations("(x + 2)(x + 3)"))")
check("6x² + 3x takes out 3x first", explanations("6x² + 3x").first == "Take out the common factor 3x",
      "steps: \(explanations("6x² + 3x"))")

check("125x³ + 8 names the sum of cubes", explanations("125x³ + 8").contains { $0.hasPrefix("Sum of two cubes") },
      "steps: \(explanations("125x³ + 8"))")

calculator.reset()
calculator.type("x^2>+5x+6=")
check("keypad factors x² + 5x + 6", calculator.solution?.answerText == "(x + 2)(x + 3)",
      "got \(String(describing: calculator.solution?.answerText)) \(String(describing: calculator.errorMessage))")

calculator.reset()
calculator.type("125x^3>+8=")
check("keypad factors 125x³ + 8", calculator.solution?.answerText == "(5x + 2)(25x² − 10x + 4)",
      "got \(String(describing: calculator.solution?.answerText)) \(String(describing: calculator.errorMessage))")

// MARK: Simplest radical form and the square-root method (worksheet problems)

let radicals: [(String, String)] = [
    ("x² + 6x + 3 = 0", "x = −3 ± √6"),
    ("3x² − 4x + 1 = 0", "x = 1/3 or x = 1"),
    ("(x + 8)² = 36", "x = −14 or x = −2"),
    ("3(x − 15)² = 6", "x = 15 ± √2"),
    ("x² = 49", "x = −7 or x = 7"),
    ("x² + 16x = −63", "x = −9 or x = −7"),
    ("x² − 2x − 2 = 0", "x = 1 ± √3"),
    ("2x² − 2x − 1 = 0", "x = (1 ± √3)/2"),
    ("x² + 2x − 1 = 0", "x = −1 ± √2"),
    ("x² = 2", "x = ±√2"),
    ("x² = 12", "x = ±2√3"),
    ("(x − 1)² = −4", "No real solution"),
    ("(2x + 1)² = 9", "x = −2 or x = 1"),
    ("x² + x + 1 = 0", "No real solution"),
]
for (problem, expected) in radicals {
    do {
        let solution = try MathSolver.solve(problem)
        check("radical form: \(problem)", solution.answerText == expected, "got \(solution.answerText), want \(expected)")
    } catch {
        check("radical form: \(problem)", false, "threw \(error)")
    }
}
check("x² + 6x + 3 = 0 simplifies √24 to 2√6",
      explanations("x² + 6x + 3 = 0").contains { $0.contains("√24 = 2√6") }, "steps: \(explanations("x² + 6x + 3 = 0"))")
check("3(x − 15)² = 6 takes square roots instead of expanding",
      explanations("3(x − 15)² = 6").contains("Take the square root of both sides")
        && !explanations("3(x − 15)² = 6").contains { $0.contains("quadratic formula") },
      "steps: \(explanations("3(x − 15)² = 6"))")
if let approx = try? MathSolver.solve("x² + 6x + 3 = 0") {
    check("radical answers keep a decimal note", (approx.notes.first?.contains("5.449") == true && approx.notes.first?.contains("0.550") == true), "notes: \(approx.notes)")
}

calculator.reset()
calculator.type("x^2>+6x+3~0=")
check("keypad x² + 6x + 3 = 0", calculator.solution?.answerText == "x = −3 ± √6",
      "got \(String(describing: calculator.solution?.answerText)) \(String(describing: calculator.errorMessage))")

// MARK: All kinds of algebra

let allAlgebra: [(String, String)] = [
    // Absolute value, roots, powers and logs
    ("|2x − 3| = 7", "x = −2 or x = 5"),
    ("|x − 1| < 4", "−3 < x < 5"),
    ("|2x − 3| > 5", "x < −1 or x > 4"),
    ("√(2x + 1) = x − 1", "x = 4"),
    ("2^x = 32", "x = 5"),
    ("4^x = 8", "x = 3/2"),
    ("log2(x) = 5", "x = 32"),
    ("log(x) + log(x − 3) = 1", "x = 5"),
    ("log(100)", "2"),
    ("|−5|", "5"),
    // x in a bottom
    ("x/x = 1", "Every number except x = 0"),
    ("(x² − 9)/(x − 3)", "x + 3"),
    // Several letters
    ("y = mx + b for x", "x = (y − b)/m"),
    ("2x + 3y = 6", "y = −2x/3 + 2"),
    ("A = πr² for r", "r = ±√(a/π)"),
    ("3a + 2b − a + 4b", "2a + 6b"),
    ("x² − y²", "(x − y)(x + y)"),
    ("6xy + 9x", "3x(2y + 3)"),
    // Systems
    ("x + y + z = 6, 2x − y + z = 3, x + 2y − z = 2", "x = 1, y = 2, z = 3"),
    ("y = x², y = x + 2", "x = −1, y = 1 or x = 2, y = 4"),
    // Asking in words
    ("2x + 3 when x = 4", "11"),
    ("f(x) = 2x + 3, f(4)", "f(4) = 11"),
    ("line through (1, 2) and (3, 8)", "y = 3x − 1"),
    ("slope of (1, 2) and (3, 8)", "m = 3"),
    ("midpoint of (1, 2) and (3, 8)", "(2, 5)"),
    ("distance from (1, 2) to (4, 6)", "d = 5"),
    ("vertex of x² − 4x + 1", "(2, −3)"),
    ("complete the square x² − 4x + 1", "(x − 2)² − 3"),
    ("x² + 6x + 5 = 0 by completing the square", "x = −5 or x = −1"),
    ("−3 < 2x + 1 < 7", "−2 < x < 3"),
    // Said out loud
    ("the absolute value of x minus 3 equals 7", "x = −4 or x = 10"),
    ("log base 2 of 8", "3"),
    ("what is 2 to the 5th power?", "32"),
    ("find x if 2x + 3 = 11", "x = 4"),
    ("solve for r: a = πr²", "r = ±√(a/π)"),
]
for (problem, expected) in allAlgebra {
    do {
        let solution = try MathSolver.solve(problem)
        check("algebra: \(problem)", solution.answerText == expected, "got \(solution.answerText), want \(expected)")
    } catch {
        check("algebra: \(problem)", false, "threw \(error)")
    }
}

if let complex = try? MathSolver.solve("x² + 2x + 5 = 0") {
    check("complex answers note", complex.notes.contains("Complex answers: x = −1 ± 2i"), "notes: \(complex.notes)")
} else {
    check("complex answers note", false, "threw")
}
if let interval = try? MathSolver.solve("2x + 3 < 11") {
    check("interval note", interval.notes.contains("Interval: (−∞, 4)"), "notes: \(interval.notes)")
} else {
    check("interval note", false, "threw")
}

calculator.reset()
calculator.type("L100")
check("the log key is not an unknown", !calculator.isEquation && calculator.subText == "= 2",
      "row \(calculator.row.linearText) sub \(calculator.subText)")
calculator.type("=")
check("keypad log(100)", calculator.solution?.answerText == "2",
      "got \(String(describing: calculator.solution?.answerText)) \(String(describing: calculator.errorMessage))")

calculator.reset()
calculator.type("|x-3>~7=")
check("keypad |x − 3| = 7", calculator.solution?.answerText == "x = −4 or x = 10",
      "got \(String(describing: calculator.solution?.answerText)) \(String(describing: calculator.errorMessage))")

calculator.reset()
calculator.type("2x+1[7=")
check("keypad 2x + 1 < 7", calculator.solution?.answerText == "x < 3",
      "got \(String(describing: calculator.solution?.answerText)) \(String(describing: calculator.errorMessage))")

calculator.reset()
calculator.type("x+y~5,x-y~1=")
check("keypad system with a comma", calculator.solution?.answerText == "x = 3, y = 2",
      "got \(String(describing: calculator.solution?.answerText)) \(String(describing: calculator.errorMessage))")

// MARK: Worked examples, printed so the steps can be read over

let workedExamples = [
    "|2x − 3| = 7", "2|x − 1| + 3 = 11", "|x − 1| = |2x + 3|", "|x − 1| < 4", "|2x − 3| > 5",
    "√(2x + 1) = x − 1", "√(x + 3) = √(2x − 1)", "2^x = 32", "4^x = 8", "3^x = 20", "5 × 2^x = 40",
    "log2(x) = 5", "log(x) + log(x − 3) = 1", "ln(x) = 2", "log(100)", "log base 2 of 8", "natural log of e", "sin of 30",
    "x/x = 1", "1/x + 1/2 = 3/4", "(x + 2)/(x − 3) = 4", "(x² − 9)/(x − 3)", "1/x + 1/(x + 1)",
    "y = mx + b for x", "2x + 3y = 6", "A = πr² for r", "3a + 2b − a + 4b", "(a + b)²", "x² − y²", "6xy + 9x", "1/a + 1/b",
    "x + y + z = 6, 2x − y + z = 3, x + 2y − z = 2", "y = x², y = x + 2", "x² + y² = 25, x + y = 7",
    "2x + 3 when x = 4", "x² + y² where x = 3 and y = 4", "f(x) = 2x + 3, f(4)", "f(x) = x² − 4, f(x) = 0",
    "f(x) = x² + 1, f(a + 1)", "line through (1, 2) and (3, 8)", "slope of (1, 2) and (3, 8)",
    "midpoint of (1, 2) and (3, 8)", "distance from (1, 2) to (4, 6)", "distance from (0, 0) to (2, 4)",
    "line with slope 2 through (1, 3)", "slope 2 and y-intercept −3", "line parallel to y = 2x + 1 through (2, 3)",
    "line perpendicular to 2x + 3y = 6 through (1, 1)", "slope of 2x + 3y = 6", "intercepts of 2x + 3y = 6",
    "vertex of x² − 4x + 1", "axis of symmetry of y = 2x² + 8x + 3", "zeros of x² − 5x + 6",
    "complete the square x² − 4x + 1", "complete the square 2x² + 8x + 3", "x² + 6x + 5 = 0 by completing the square",
    "−3 < 2x + 1 < 7", "7 > 2x + 1 > −3", "2x + 3 < 11", "x² + 2x + 5 = 0", "x² + 4 = 0", "(x − 1)² = −4",
    "the absolute value of x minus 3 equals 7", "what is 2 to the 5th power?", "find x if 2x + 3 = 11", "solve for r: a = πr²",
]
print("---- worked examples ----")
for problem in workedExamples {
    do {
        let worked = try MathSolver.solve(problem)
        print("== \(problem)   [shown as: \(worked.problem.plainText)]")
        for step in worked.steps { print("   \(step.explanation)   |   \(step.math.plainText)") }
        print("   ANSWER \(worked.answerText)   NOTES \(worked.notes)")
    } catch {
        print("== \(problem)   THREW \((error as? LocalizedError)?.errorDescription ?? "\(error)")")
    }
}
print("---- end ----")


// MARK: Simplest radical form (worksheet: √27, √72, √8x², √18c²d⁴, √12x⁷, √45cd³)

let radicalCases: [(String, String)] = [
    ("√27", "3√3"),
    ("√72", "6√2"),
    ("√(8x²)", "2x√2"),
    ("√(18c²d⁴)", "3cd²√2"),
    ("√(12x⁷)", "2x³√3x"),
    ("√(45cd³)", "3d√5cd"),
    ("√(x²)", "x"),
    ("√(x⁸)", "x⁴"),
    ("√(x⁵)", "x²√x"),
    ("√(16x⁴)", "4x²"),
    ("3√12", "6√3"),
    ("2√(50a³)", "10a√2a"),
    ("simplify √(75x³y²)", "5xy√3x"),
]
for (problem, expected) in radicalCases {
    do {
        let solution = try MathSolver.solve(problem)
        check("radical: \(problem)", solution.answerText == expected, "got \(solution.answerText), want \(expected)")
    } catch {
        check("radical: \(problem)", false, "threw \(error)")
    }
}
check("√2 stays a decimal", (try? MathSolver.solve("√2"))?.answerText == "1.414213562", "")
check("√16 is still 4", (try? MathSolver.solve("√16"))?.answerText == "4", "")
check("√27 shows its decimal", (try? MathSolver.solve("√27"))?.notes.contains("≈ 5.196152423") == true,
      "notes: \(String(describing: (try? MathSolver.solve("√27"))?.notes))")
check("√(2x) is already simplest", (try? MathSolver.solve("√(2x)"))?.answerText == "√2x", "")

for (keys, expected) in [("√27>=", "3√3"), ("√8x^2>>=", "2x√2"), ("√18c^2>d^4>>=", "3cd²√2"),
                         ("√12x^7>>=", "2x³√3x"), ("√45cd^3>>=", "3d√5cd")] {
    calculator.reset()
    calculator.type(keys)
    check("keypad \(keys)", calculator.solution?.answerText == expected,
          "row \(calculator.row.linearText) got \(String(describing: calculator.solution?.answerText)) \(String(describing: calculator.errorMessage))")
}
for problem in ["√72", "√(8x²)", "√(18c²d⁴)", "√(12x⁷)", "√(45cd³)", "3√12", "√(16x⁴)"] {
    if let worked = try? MathSolver.solve(problem) {
        print("== \(problem)")
        for step in worked.steps { print("   \(step.explanation)   |   \(step.math.plainText)") }
        print("   ANSWER \(worked.answerText)   NOTES \(worked.notes)")
    }
}


// MARK: Roots, inverses and combining functions (worksheets: nth roots, inverses, compositions, hundredths)

let rootCases: [(String, String)] = [
    ("±√(121x⁴y¹⁶)", "±11x²y⁸"),
    ("±√(49x⁴)", "±7x²"),
    ("−√(81a¹⁶b²⁰c¹²)", "−9a⁸b¹⁰c⁶"),
    ("√((x + 15)⁴)", "(x + 15)²"),
    ("√((a² + 4a)¹²)", "(a² + 4a)⁶"),
    ("∛(−(y − 9)⁹)", "−(y − 9)³"),
    ("⁴√(a¹⁶)", "a⁴"),
    ("∜(a¹⁶)", "a⁴"),
    ("⁸√(x¹⁶y²⁴)", "x²y³"),
    ("∛168", "2∛21"),
    ("⁶√(8912²)", "2∛1114"),
    ("√92", "2√23"),
    ("∛8", "2"),
    ("∛(−8)", "−2"),
    ("cube root of 27", "3"),
    ("⁴√81", "3"),
    ("⁴√9", "√3"),
    ("√−16", "4i"),
    ("√(−18)", "3i√2"),
    ("±√49", "±7"),
    ("(√x)⁴", "x²"),
    ("2∛(16x⁴)", "4x∛2x"),
    ("∛x = 2", "x = 8"),
    ("∛(x + 1) = −2", "x = −9"),
    ("⁴√x = 2", "x = 16"),
]
for (problem, expected) in rootCases {
    do {
        let solution = try MathSolver.solve(problem)
        check("root: \(problem)", solution.answerText == expected, "got \(solution.answerText), want \(expected)")
    } catch {
        check("root: \(problem)", false, "threw \(error)")
    }
}
func rootNotes(_ problem: String) -> [String] { (try? MathSolver.solve(problem))?.notes ?? [] }
check("⁸√ note gives the |…| form", rootNotes("⁸√(x¹⁶y²⁴)").contains("If letters can be negative: x²|y³|"),
      "notes: \(rootNotes("⁸√(x¹⁶y²⁴)"))")
check("√92 to the nearest hundredth", rootNotes("√92").contains("Nearest hundredth: 9.59"), "notes: \(rootNotes("√92"))")
check("√0.43 is a decimal", (try? MathSolver.solve("√0.43"))?.answerText == "0.6557438524",
      "got \(String(describing: (try? MathSolver.solve("√0.43"))?.answerText))")
check("√0.43 to the nearest hundredth", rootNotes("√0.43").contains("Nearest hundredth: 0.66"), "notes: \(rootNotes("√0.43"))")
check("∛168 to the nearest hundredth", rootNotes("∛168").contains("Nearest hundredth: 5.52"), "notes: \(rootNotes("∛168"))")
check("⁶√(8912²) to the nearest hundredth", rootNotes("⁶√(8912²)").contains("Nearest hundredth: 20.73"),
      "notes: \(rootNotes("⁶√(8912²)"))")
check("x⁴ is read as a power", (try? MathParser.parse("x⁴"))?.row.plainText == "x⁴",
      "got \(String(describing: (try? MathParser.parse("x⁴"))?.row.plainText))")

// Adding and subtracting like radicals (Algebra 2, Unit 10 Lesson 1 worksheet), then a few more.
for (problem, expected) in [
    ("⁶√7 + ⁶√7", "2⁶√7"),
    ("−3⁵√2 + 10⁵√2", "7⁵√2"),
    ("∛6 + ∛48", "3∛6"),
    ("2⁴√176 − 5⁴√11", "−∜11"),
    ("∛14 − ∛112", "−∛14"),
    ("∛270 + 2∛10", "5∛10"),
    ("⁴√2 − ⁴√162", "−2∜2"),
    ("3⁵√2 − ⁵√64", "⁵√2"),
    ("simplify ∛6 + ∛48", "3∛6"),
    ("cube root of 6 plus cube root of 48", "3∛6"),
    ("√8 + √18 − √2", "4√2"),
    ("√8 − 2√2", "0"),
    ("√8 + √3", "2√2 + √3"),
    ("∜9 + √3", "2√3"),
    ("5 + √12 − 2", "3 + 2√3"),
] {
    let got = try? MathSolver.solve(problem)
    check("like radicals \(problem)", got?.answerText == expected, "got \(String(describing: got?.answerText))")
    check("like radicals \(problem) has steps", got?.steps.isEmpty == false)
}
check("2⁴√176 reads as 2 times ∜176", (try? MathParser.parse("2⁴√176"))?.row.plainText == "2∜176",
      "got \(String(describing: (try? MathParser.parse("2⁴√176"))?.row.plainText))")
check("5²√2 still reads as 5² times √2", (try? MathParser.parse("5²√2"))?.row.plainText == "5²√2",
      "got \(String(describing: (try? MathParser.parse("5²√2"))?.row.plainText))")
check("√2 + √3 doesn't combine, so it's worked out", (try? MathSolver.solve("√2 + √3"))?.answerText.hasPrefix("3.14") == true,
      "got \(String(describing: (try? MathSolver.solve("√2 + √3"))?.answerText))")
let likeRootSteps = (try? MathSolver.solve("∛6 + ∛48"))?.steps.map(\.explanation) ?? []
check("∛6 + ∛48 steps", likeRootSteps == [
    "Only like roots, with the same index and the same number inside, can be added or subtracted. Simplify each root first to see which ones are alike",
    "Factor 48 into primes: 48 = 2⁴ × 3",
    "A cube root takes out factors in groups of 3: 2³ = 8 is a perfect cube, and 6 is left inside",
    "Split the root in two: ∛(8 × 6) = ∛8 × ∛6",
    "∛8 = 2, because 2³ = 8",
    "A root with no number in front has a 1 there: ∛6 = 1∛6",
    "The ∛6 terms are like roots. Add the numbers in front and keep ∛6, the way x + 2x = 3x: 1 + 2 = 3",
    "Check with decimals: ∛6 + ∛48 ≈ 5.451 and 3∛6 ≈ 5.451, so they match ✓",
], "steps \(likeRootSteps)")
let fourthRootSteps = (try? MathSolver.solve("2⁴√176 − 5⁴√11"))?.steps.map(\.explanation) ?? []
check("2⁴√176 − 5⁴√11 multiplies the numbers in front", fourthRootSteps.contains("Multiply the numbers in front: 2 × 2 = 4"),
      "steps \(fourthRootSteps)")
check("∛168 starts from its prime factors", (try? MathSolver.solve("∛168"))?.steps.first?.explanation == "Factor 168 into primes: 168 = 2³ × 3 × 7",
      "steps \(String(describing: (try? MathSolver.solve("∛168"))?.steps.map(\.explanation)))")
for problem in ["⁶√7 + ⁶√7", "−3⁵√2 + 10⁵√2", "2⁴√176 − 5⁴√11", "⁴√2 − ⁴√162", "3⁵√2 − ⁵√64", "√8 − 2√2", "√8 + √3", "∜9 + √3", "5 + √12 − 2"] {
    if let worked = try? MathSolver.solve(problem) {
        print("== \(problem)")
        for step in worked.steps { print("   \(step.explanation)   |   \(step.math.plainText)") }
    }
}
check("3∛6 to the nearest hundredth", rootNotes("∛6 + ∛48").contains("Nearest hundredth: 5.45"), "notes: \(rootNotes("∛6 + ∛48"))")

let functionCases: [(String, String)] = [
    ("{(7, 7), (4, 9), (3, −7)}", "{(7, 7), (9, 4), (−7, 3)}"),
    ("{(4, 3), (−4, −4), (−3, −5), (5, 2)}", "{(3, 4), (−4, −4), (−5, −3), (2, 5)}"),
    ("inverse of (1, 2), (3, 4)", "{(2, 1), (4, 3)}"),
    ("domain of {(1, 2), (3, 4), (1, 5)}", "Domain: {1, 3}"),
    ("is {(1, 2), (3, 4), (1, 5)} a function", "No, it's not a function"),
    ("f(x) = 3x + 1, g(x) = (x − 1)/3", "Yes, they're inverses"),
    ("f(x) = 2x − 5, g(x) = ½x + 5", "No, they're not inverses"),
    ("f(x) = 2x − 5 and g(x) = 1/2x + 5, are they inverses", "No, they're not inverses"),
    ("inverse of g(x) = 5x", "g⁻¹(x) = x/5"),
    ("find the inverse of h(x) = (x − 4)/3", "h⁻¹(x) = 3x + 4"),
    ("g(x) = x + 4, find g⁻¹(x)", "g⁻¹(x) = x − 4"),
    ("inverse of f(x) = ½x² − 1", "f⁻¹(x) = ±√(2x + 2)"),
    ("inverse of f(x) = 3x + 1", "f⁻¹(x) = (x − 1)/3"),
    ("inverse of y = 2x + 3", "y = (x − 3)/2"),
    ("inverse of f(x) = x³ + 2", "f⁻¹(x) = ∛(x − 2)"),
    ("inverse of f(x) = √(x − 3)", "f⁻¹(x) = x² + 3"),
    ("inverse of f(x) = 2^x", "f⁻¹(x) = log₂(x)"),
    ("f(x) = 2x + 1, g(x) = x², f(g(x))", "f(g(x)) = 2x² + 1"),
    ("f(x) = 2x + 1, g(x) = x², g(f(x))", "g(f(x)) = 4x² + 4x + 1"),
    ("f(x) = 2x + 1, g(x) = x², f(g(3))", "f(g(3)) = 19"),
    ("f(x) = 2x + 1, g(x) = x², (f + g)(x)", "(f + g)(x) = x² + 2x + 1"),
    ("f(x) = 2x + 1, g(x) = x², g(2)", "g(2) = 4"),
    ("f(x) = x³, g(x) = ∛x", "Yes, they're inverses"),
    ("f(x) = 2x + 3, f(4)", "f(4) = 11"),
]
for (problem, expected) in functionCases {
    do {
        let solution = try MathSolver.solve(problem)
        check("functions: \(problem)", solution.answerText == expected, "got \(solution.answerText), want \(expected)")
    } catch {
        check("functions: \(problem)", false, "threw \(error)")
    }
}

for (keys, expected) in [("R3>168>=", "2∛21"), ("R8>x^16>y^24>>=", "x²y³"), ("±√49x^4>>=", "±7x²"),
                         ("R3>6>+R3>48>=", "3∛6"), ("2R4>176>-5R4>11>=", "−∜11"),
                         ("-√81a^16>b^20>c^12>>=", "−9a⁸b¹⁰c⁶"),
                         ("(7,7),(4,9),(3,-7)=", "{(7, 7), (9, 4), (−7, 3)}"),
                         ("Qx)~3x+1V=", "f⁻¹(x) = (x − 1)/3"),
                         ("Qx)~3x+1,Wx)~(x-1)/3>=", "Yes, they're inverses")] {
    calculator.reset()
    calculator.type(keys)
    check("keypad \(keys)", calculator.solution?.answerText == expected,
          "row \(calculator.row.linearText) got \(String(describing: calculator.solution?.answerText)) \(String(describing: calculator.errorMessage))")
}
calculator.reset()
calculator.type("R3>8<<")
check("⌫ goes back to a root's small number", calculator.row.linearText == "√_⟦3⟧⟦⟧" && calculator.isInsideBox,
      "row \(calculator.row.linearText)")
calculator.reset()
calculator.type("R3>8>")
check("live preview of ∛8", calculator.subText == "= 2", "shows \(calculator.subText)")
calculator.reset()

for problem in ["∛168", "⁶√(8912²)", "∛(−(y − 9)⁹)", "⁸√(x¹⁶y²⁴)", "−√(81a¹⁶b²⁰c¹²)", "√(−18)", "√((x + 15)⁴)",
                "{(7, 7), (4, 9), (3, −7)}", "inverse of h(x) = (x − 4)/3", "inverse of f(x) = ½x² − 1",
                "inverse of f(x) = x³ + 2", "f(x) = 3x + 1, g(x) = (x − 1)/3", "f(x) = 2x − 5, g(x) = ½x + 5",
                "f(x) = 2x + 1, g(x) = x², g(f(x))"] {
    if let worked = try? MathSolver.solve(problem) {
        print("== \(problem)")
        for step in worked.steps { print("   \(step.explanation)   |   \(step.math.plainText)") }
        print("   ANSWER \(worked.answerText)   NOTES \(worked.notes)")
    } else {
        print("== \(problem)   FAILED")
    }
}


// MARK: Function operations, inverses, radicals and rational exponents (Kuta worksheets)

let operationCases: [(String, String)] = [
    ("g(n) = n² + 4 + 2n, h(n) = −3n + 2, (g·h)(1)", "(g × h)(1) = −7"),
    ("g(n) = n² + 4 + 2n, h(n) = −3n + 2, (gh)(1)", "(g × h)(1) = −7"),
    ("f(x) = 4x − 3, g(x) = x³ + 2x, (f − g)(4)", "(f − g)(4) = −59"),
    ("h(x) = 3x + 3, g(x) = −4x + 1, (h + g)(10)", "(h + g)(10) = −6"),
    ("g(a) = 3a + 2, f(a) = 2a − 4, (g/f)(3)", "(g/f)(3) = 11/2"),
    ("g(x) = 2x − 5, h(x) = 4x + 5, g(3) − h(3)", "g(3) − h(3) = −16"),
    ("g(a) = 2a − 1, h(a) = 3a − 3, (g·h)(−4)", "(g × h)(−4) = 135"),
    ("g(t) = t² + 3, h(t) = 4t − 3, (g·h)(−1)", "(g × h)(−1) = −28"),
    ("g(n) = 3n + 2, f(n) = 2n² + 5, g(f(2))", "g(f(2)) = 41"),
    ("g(x) = −x² − 1 − 2x, f(x) = x + 5, (g − f)(x)", "(g − f)(x) = −x² − 3x − 6"),
    ("f(x) = 3x − 1, g(x) = x² − x, (f/g)(x)", "(f/g)(x) = (3x − 1)/(x² − x)"),
    ("g(a) = −3a − 3, f(a) = a² + 5, (g − f)(a)", "(g − f)(a) = −a² − 3a − 8"),
    ("h(t) = 2t + 1, g(t) = 2t + 2, (h − g)(t)", "(h − g)(t) = −1"),
    ("f(x) = 2x³ − 5x², g(x) = 2x − 1, (f·g)(x)", "(f × g)(x) = 4x⁴ − 12x³ + 5x²"),
    ("h(n) = 4n + 5, g(n) = 3n + 4, (h − g)(n)", "(h − g)(n) = n + 1"),
    ("g(a) = −3a² − a, h(a) = −2a − 4, (g/h)(a)", "(g/h)(a) = (−3a² − a)/(−2a − 4)"),
    ("f(n) = 2n, g(n) = −n − 4, (f∘g)(n)", "(f∘g)(n) = −2n − 8"),
    ("h(a) = 3a, g(a) = −a³ − 3, (h/g)(a)", "(h/g)(a) = 3a/(−a³ − 3)"),
    ("g(n) = 2n + 3, h(n) = n − 1, (g∘h)(n)", "(g∘h)(n) = 2n + 1"),
    ("h(x) = x² − 2, g(x) = 4x + 1, (h∘g)(x)", "(h∘g)(x) = 16x² + 8x − 1"),
    ("g(t) = 2t + 5, f(t) = −t² + 5, (g + f)(t)", "(g + f)(t) = −t² + 2t + 10"),
    ("g(x) = 2x − 2, f(x) = x² + 3x, (g∘f)(−2 + x)", "(g∘f)(−2 + x) = 2x² − 2x − 6"),
    ("g(a) = 2a + 2, h(a) = −2a − 5, (g∘h)(−4 + a)", "(g∘h)(−4 + a) = −4a + 8"),
]
let inverseSheetCases: [(String, String)] = [
    ("g(x) = 4 − 3/2x, f(x) = 1/2x + 3/2", "No, they're not inverses"),
    ("g(n) = (−12 − 2n)/3, f(n) = (−5 + 6n)/5", "No, they're not inverses"),
    ("f(n) = (−16 + n)/4, g(n) = 4n + 16", "Yes, they're inverses"),
    ("f(x) = −4/7x − 16/7, g(x) = 3/2x − 3/2", "No, they're not inverses"),
    ("f(n) = −(n + 1)³, g(n) = 3 + n³", "No, they're not inverses"),
    ("f(n) = 2(n − 2)³, g(n) = (4 + ∛(4n))/2", "Yes, they're inverses"),
    ("f(x) = 4/(−x − 2) + 2, h(x) = −1/(x + 3)", "No, they're not inverses"),
    ("g(x) = −2/x − 1, f(x) = −2/(x + 1)", "Yes, they're inverses"),
    ("inverse of h(x) = ∛x − 3", "h⁻¹(x) = (x + 3)³"),
    ("inverse of g(x) = 1/x − 2", "g⁻¹(x) = 1/(x + 2)"),
    ("inverse of h(x) = 2x³ + 3", "h⁻¹(x) = ∛((x − 3)/2)"),
    ("inverse of g(x) = −4x + 1", "g⁻¹(x) = (−x + 1)/4"),
    ("inverse of g(x) = (7x + 18)/2", "g⁻¹(x) = (2x − 18)/7"),
    ("inverse of f(x) = x + 3", "f⁻¹(x) = x − 3"),
    ("inverse of f(x) = −x + 3", "f⁻¹(x) = −x + 3"),
    ("inverse of f(x) = 4x", "f⁻¹(x) = x/4"),
    ("inverse of f(x) = −1 − 1/5x", "f⁻¹(x) = −5x − 5"),
    ("inverse of g(x) = 1/(x − 1)", "g⁻¹(x) = 1/x + 1"),
    ("inverse of f(x) = −2x³ + 1", "f⁻¹(x) = ∛((−x + 1)/2)"),
    ("inverse of g(x) = (−x − 5)/3", "g⁻¹(x) = −3x − 5"),
]
let exponentCases: [(String, String)] = [
    ("7^(1/2)", "√7"),
    ("4^(4/3)", "(∛4)⁴"),
    ("2^(5/3)", "(∛2)⁵"),
    ("7^(4/3)", "(∛7)⁴"),
    ("6^(3/2)", "(√6)³"),
    ("2^(1/6)", "⁶√2"),
    ("(5x)^(−5/4)", "1/(∜5x)⁵"),
    ("(5x)^(−1/2)", "1/√5x"),
    ("(10n)^(3/2)", "(√10n)³"),
    ("a^(6/5)", "(⁵√a)⁶"),
    ("(6v)^1.5", "(√6v)³"),
    ("m^(−1/2)", "1/√m"),
    ("radical form 7^(1/2)", "√7"),
    ("write 4^(4/3) in radical form", "(∛4)⁴"),
    ("exponential form (√10)³", "10^(3/2)"),
    ("exponential form ⁶√2", "2^(1/6)"),
    ("(⁴√2)⁵ in exponential form", "2^(5/4)"),
    ("exponential form (⁴√5)⁵", "5^(5/4)"),
    ("exponential form ∛2", "2^(1/3)"),
    ("exponential form ⁶√10", "10^(1/6)"),
    ("exponential form (⁴√m)³", "m^(3/4)"),
    ("exponential form (∛(6x))⁴", "(6x)^(4/3)"),
    ("exponential form ⁴√v", "v^(1/4)"),
    ("exponential form √(6p)", "(6p)^(1/2)"),
    ("exponential form (∛(3a))⁴", "(3a)^(4/3)"),
    ("exponential form 1/(√(3k))⁵", "(3k)^(−5/2)"),
    ("1/(√(3k))⁵", "(3k)^(−5/2)"),
    ("9^(1/2)", "3"),
    ("343^(−4/3)", "1/2401"),
    ("1000000^(1/6)", "10"),
    ("36^(3/2)", "216"),
    ("(x⁶)^(1/2)", "x³"),
    ("(9n⁴)^(1/2)", "3n²"),
    ("(64n¹²)^(−1/6)", "1/(2n²)"),
    ("(81m⁶)^(1/2)", "9m³"),
    ("8^(2/3)", "4"),
    ("−8^(2/3)", "−4"),
    ("3x^(1/2)", "3√x"),
    ("(√10)³", "10√10"),
]
for (problem, expected) in operationCases + inverseSheetCases + exponentCases {
    do {
        let solution = try MathSolver.solve(problem)
        check("worksheet: \(problem)", solution.answerText == expected, "got \(solution.answerText), want \(expected)")
    } catch {
        check("worksheet: \(problem)", false, "threw \(error)")
    }
}
func worksheetNotes(_ problem: String) -> [String] { (try? MathSolver.solve(problem))?.notes ?? [] }
check("4^(4/3) gives its simplest form", worksheetNotes("4^(4/3)").contains("Simplest form: 4∛4"), "notes: \(worksheetNotes("4^(4/3)"))")
check("4^(4/3) to the nearest hundredth", worksheetNotes("4^(4/3)").contains("Nearest hundredth: 6.35"), "notes: \(worksheetNotes("4^(4/3)"))")
check("(√10)³ gives the exponent form", worksheetNotes("(√10)³").contains("Exponent form: 10^(3/2)"), "notes: \(worksheetNotes("(√10)³"))")
check("⁶√2 gives the exponent form", worksheetNotes("⁶√2").contains("Exponent form: 2^(1/6)"), "notes: \(worksheetNotes("⁶√2"))")
check("√2 has no exponent note", !worksheetNotes("√2").contains { $0.hasPrefix("Exponent form") }, "notes: \(worksheetNotes("√2"))")
check("inverse check says f(g(x)) = x", worksheetNotes("f(n) = 2(n − 2)³, g(n) = (4 + ∛(4n))/2").contains("f(g(x)) = x ✓"),
      "notes: \(worksheetNotes("f(n) = 2(n − 2)³, g(n) = (4 + ∛(4n))/2"))")
check("2^0.3 stays a decimal", (try? MathSolver.solve("2^0.3"))?.answerText == "1.231144413",
      "got \(String(describing: (try? MathSolver.solve("2^0.3"))?.answerText))")

for (keys, expected) in [("7^1/2>>=", "√7"), ("343^-4/3>>=", "1/2401"), ("(9n^4>)^1/2>>=", "3n²"), ("a^6/5>>=", "(⁵√a)⁶")] {
    calculator.reset()
    calculator.type(keys)
    check("keypad \(keys)", calculator.solution?.answerText == expected,
          "row \(calculator.row.linearText) got \(String(describing: calculator.solution?.answerText)) \(String(describing: calculator.errorMessage))")
}
calculator.reset()

for problem in ["343^(−4/3)", "(9n⁴)^(1/2)", "(64n¹²)^(−1/6)", "36^(3/2)", "4^(4/3)", "(5x)^(−5/4)", "(6v)^1.5",
                "exponential form 1/(√(3k))⁵", "exponential form (∛(6x))⁴", "(√10)³", "⁶√2",
                "g(n) = n² + 4 + 2n, h(n) = −3n + 2, (gh)(1)", "f(n) = 2(n − 2)³, g(n) = (4 + ∛(4n))/2"] {
    if let worked = try? MathSolver.solve(problem) {
        print("== \(problem)")
        for step in worked.steps { print("   \(step.explanation)   |   \(step.math.plainText)") }
        print("   ANSWER \(worked.answerText)   NOTES \(worked.notes)")
    } else {
        print("== \(problem)   FAILED")
    }
}

// MARK: Practice problems: fraction powers inside functions
for (problem, expected) in [("f(x) = x^(2/3) + 1, g(x) = 8x³, f(g(x))", "f(g(x)) = 4x² + 1"),
                            ("inverse of f(x) = x^(2/3) + 1", "f⁻¹(x) = ±(x − 1)^(3/2)"),
                            ("inverse of f(x) = x^(1/3) − 2", "f⁻¹(x) = (x + 2)³"),
                            ("inverse of f(x) = 2x^(3/5)", "f⁻¹(x) = (x/2)^(5/3)"),
                            ("f(x) = √x, g(x) = 16x⁴, f(g(x))", "f(g(x)) = 4x²"),
                            ("9^(3/2)", "27"), ("27^(2/3) + 1", "10")] {
    let got = try? MathSolver.solve(problem)
    check("practice \(problem)", got?.answerText == expected, "got \(String(describing: got?.answerText))")
}
check("27^(2/3) step shows the root",
      (try? MathSolver.solve("27^(2/3) + 1"))?.steps.first?.explanation == "The bottom of the power is the root: 27^(2/3) = (∛27)² = 3² = 9",
      "steps: \(String(describing: (try? MathSolver.solve("27^(2/3) + 1"))?.steps.map(\.explanation)))")
for problem in ["f(x) = x^(2/3) + 1, g(x) = 8x³, f(g(x))", "inverse of f(x) = x^(2/3) + 1", "27^(2/3) + 1",
                "inverse of f(x) = 2x^(3/5)"] {
    if let worked = try? MathSolver.solve(problem) {
        print("== \(problem)")
        for step in worked.steps { print("   \(step.explanation)   |   \(step.math.plainText)") }
        print("   ANSWER \(worked.answerText)   NOTES \(worked.notes)")
    } else {
        print("== \(problem)   FAILED")
    }
}

// MARK: Advanced topics: matrices, complex numbers, division, partial fractions, sequences, log rules, conics, domain and range
for (problem, expected) in [("det [[1, 2], [3, 4]]", "det = −2"),
                            ("determinant of [[2, 0, 1], [1, 3, 2], [1, 1, 2]]", "det = 6"),
                            ("det [1, 2; 3, 4]", "det = −2"),
                            ("inverse of [[1, 2], [3, 4]]", "[[−2, 1], [3/2, −1/2]]"),
                            ("inverse of [[2, 1, 1], [1, 3, 2], [1, 0, 0]]", "[[0, 0, 1], [−2, 1, 3], [3, −1, −5]]"),
                            ("inverse of [[1, 2], [2, 4]]", "No inverse"),
                            ("[[1, 2], [3, 4]] × [[5, 6], [7, 8]]", "[[19, 22], [43, 50]]"),
                            ("[[1, 2], [3, 4]] − [[5, 6], [7, 8]]", "[[−4, −4], [−4, −4]]"),
                            ("3[[1, −2], [0, 4]]", "[[3, −6], [0, 12]]"),
                            ("transpose of [[1, 2, 3], [4, 5, 6]]", "[[1, 4], [2, 5], [3, 6]]"),
                            ("(2 + 3i)(1 − i)", "5 + i"), ("(1 + i)/(1 − i)", "i"), ("i^7", "−i"), ("|3 + 4i|", "5"),
                            ("conjugate of 2 − 5i", "2 + 5i"), ("√(−16)", "4i"), ("(4 + 2i)/(3 − i)", "1 + i"),
                            ("(2 − i)²", "3 − 4i"),
                            ("(2x³ + 3x² − x + 5) ÷ (x + 2)", "2x² − x + 1 + 3/(x + 2)"),
                            ("divide x⁴ − 1 by x² + 1", "x² − 1"),
                            ("partial fractions 1/(x² − 1)", "1/(2(x − 1)) − 1/(2(x + 1))"),
                            ("partial fractions (x + 3)/(x² + 2x + 1)", "1/(x + 1) + 2/(x + 1)²"),
                            ("partial fractions (2x² + 3)/(x³ + x)", "3/x − x/(x² + 1)"),
                            ("partial fractions (x² + 2)/(x² − 1)", "1 + 3/(2(x − 1)) − 3/(2(x + 1))"),
                            ("nth term of 3, 7, 11, 15", "aₙ = 4n − 1"),
                            ("nth term of 2, 6, 18, 54", "aₙ = 2 × 3^(n − 1)"),
                            ("20th term of 3, 7, 11, 15", "a₂₀ = 79"),
                            ("sum of the first 10 terms of 3, 7, 11, 15", "S₁₀ = 210"),
                            ("sum of 6, 4, 8/3, ...", "S = 18"), ("sum of k² for k = 1 to 5", "55"),
                            ("12th term of arithmetic sequence a₁ = 5, d = 3", "a₁₂ = 38"),
                            ("expand log(x²y/z)", "2log(x) + log(y) − log(z)"), ("expand log₂(8x)", "3 + log₂(x)"),
                            ("condense ln(a) − 3ln(b)", "ln(a/b³)"), ("condense 1/2log(x) + log(y)", "log(y√x)"),
                            ("x² + y² − 4x + 6y − 3 = 0", "Circle: center (2, −3), radius 4"),
                            ("4x² + 9y² − 16x + 18y − 11 = 0", "Ellipse: center (2, −1), a = 3, b = 2"),
                            ("x²/16 − y²/9 = 1", "Hyperbola: center (0, 0), opens left and right, a = 4, b = 3"),
                            ("x = y² + 2y", "Parabola: vertex (−1, −1), opens right"),
                            ("domain of f(x) = √(x + 4)/(x − 1)", "Domain: x ≥ −4 and x ≠ 1"),
                            ("domain of √(9 − x²)", "Domain: −3 ≤ x ≤ 3"),
                            ("range of 1/x", "Range: y ≠ 0"), ("range of √(x − 2) + 1", "Range: y ≥ 1"),
                            ("range of 2^x + 3", "Range: y > 3")] {
    let got = try? MathSolver.solve(problem)
    check("topic \(problem)", got?.answerText == expected, "got \(String(describing: got?.answerText))")
    check("topic \(problem) has steps", got?.steps.isEmpty == false, "no steps")
}
for problem in ["determinant of [[2, 0, 1], [1, 3, 2], [1, 1, 2]]", "inverse of [[2, 1, 1], [1, 3, 2], [1, 0, 0]]",
                "inverse of [[1, 2], [2, 4]]", "(4 + 2i)/(3 − i)", "i^7", "(2x³ + 3x² − x + 5) ÷ (x + 2)",
                "partial fractions (2x² + 3)/(x³ + x)", "partial fractions (3x + 5)/((x + 1)(x + 2))",
                "nth term of 3, 5, 9, 15, 23", "sum of 1/2, 1/4, 1/8, ...", "expand ln(x³√y)", "condense 2log(x) + log(y) − log(z)",
                "4x² + 9y² − 16x + 18y − 11 = 0", "9x² − 4y² − 36 = 0", "identify the conic y = x² − 4x + 1",
                "domain of 1/(x² − 4)", "range of −2x² + 8x", "range of 1/x"] {
    if let worked = try? MathSolver.solve(problem) {
        print("== \(problem)")
        for step in worked.steps { print("   \(step.explanation)   |   \(step.math.plainText)") }
        print("   ANSWER \(worked.answerText)   NOTES \(worked.notes)")
    } else {
        print("== \(problem)   FAILED")
    }
}

// MARK: Harder topics: rank, rref, eigenvalues, polar form, complex roots, harder sequences, turned conics, tan domains, rational ranges
for (problem, expected) in [("rank of [[1, 2, 3], [2, 4, 6], [1, 0, 1]]", "rank = 2"),
                            ("rref of [[1, 2], [3, 4]]", "[[1, 0], [0, 1]]"),
                            ("eigenvalues of [[4, 1], [2, 3]]", "λ = 2 or λ = 5"),
                            ("eigenvalues of [[0, −1], [1, 0]]", "λ = −i or λ = i"),
                            ("eigenvectors of [[2, 1], [1, 2]]", "λ = 1: [−1, 1]; λ = 3: [1, 1]"),
                            ("[[1, 1], [0, 1]]^20", "[[1, 20], [0, 1]]"),
                            ("polar form of 1 + i", "√2(cos 45° + i sin 45°)"),
                            ("argument of −1 + i", "θ = 135°"),
                            ("√(3 + 4i)", "2 + i"),
                            ("cube roots of 8i", "z = √3 + i or z = −√3 + i or z = −2i"),
                            ("square roots of −5 + 12i", "z = 2 + 3i or z = −2 − 3i"),
                            ("nth term of 1, 8, 27, 64, 125", "aₙ = n³"),
                            ("next term of 1, 1, 2, 3, 5, 8", "13"),
                            ("sum of the first n terms of 3, 7, 11, 15", "Sₙ = 2n² + n"),
                            ("is 99 a term of 3, 7, 11, 15, ...", "Yes, a₂₅ = 99"),
                            ("a₁ = 2, aₙ = 3aₙ₋₁ + 1, find a₅", "a₅ = 202"),
                            ("sum of (1/3)^k for k = 1 to infinity", "S = 1/2"),
                            ("xy = 4", "Hyperbola (axes turned 45°): center (0, 0), a = 2√2, b = 2√2"),
                            ("x² + xy + y² = 3", "Ellipse (axes turned 45°): center (0, 0), a = √6, b = √2"),
                            ("domain of tan(2x)", "Domain: x ≠ 45° + 90°k, for any whole number k"),
                            ("range of x/(x² + 1)", "Range: −1/2 ≤ y ≤ 1/2"),
                            ("range of (x² − 4)/(x − 2)", "Range: y ≠ 4"),
                            ("range of 3sin(x) + 1", "Range: −2 ≤ y ≤ 4"),
                            ("range of e^(−x²)", "Range: 0 < y ≤ 1")] {
    let got = try? MathSolver.solve(problem)
    check("harder \(problem)", got?.answerText == expected, "got \(String(describing: got?.answerText))")
    check("harder \(problem) has steps", got?.steps.isEmpty == false, "no steps")
}
let keypadCircle = EditRow(items: [.symbol("x"), .power(EditRow(items: [.symbol("2")])), .symbol("+"), .symbol("y"),
                                   .power(EditRow(items: [.symbol("2")])), .symbol("="), .symbol("2"), .symbol("5")])
let keypadConic = try? MathSolver.solve(editor: keypadCircle)
check("keypad conic x² + y² = 25", keypadConic?.answerText == "Circle: center (0, 0), radius 5", "got \(String(describing: keypadConic?.answerText))")
for problem in ["rank of [[1, 2, 3], [2, 4, 6], [1, 0, 1]]", "rref of [[2, 4, −2], [1, 3, 0], [3, 7, −2]]",
                "eigenvalues of [[2, 0, 0], [0, 3, 4], [0, 4, 9]]", "eigenvectors of [[4, 1], [2, 3]]",
                "eigenvalues of [[1, 2], [3, 4]]", "[[1, 1], [1, 0]]^10", "polar form of −√3 + i", "argument of 3 + 4i",
                "cube roots of 8i", "fourth roots of −16", "solve z³ = −8", "√(−8 − 6i)",
                "nth term of 1, 8, 27, 64, 125", "next term of 1, 1, 2, 3, 5, 8", "sum of the first n terms of 2, 6, 18, 54",
                "sum of the first n terms of 1, 4, 9, 16, 25", "is 100 a term of 3, 7, 11, 15, ...",
                "arithmetic sequence with a₃ = 7 and a₁₀ = 28, find a₂₀", "geometric sequence with a₂ = 6 and a₅ = 162, find the 8th term",
                "a₁ = 1, a₂ = 1, aₙ = aₙ₋₁ + aₙ₋₂, find a₁₀", "a₁ = 5, aₙ = 2aₙ₋₁ − 3, first 6 terms",
                "sum of 3(1/2)^n for n = 0 to infinity", "sum of 2^k for k = 1 to infinity",
                "partial fractions 1/((x² + 1)(x² + x + 1))", "xy = 4", "x² + xy + y² = 3", "x² − 2xy + y² − 8x − 8y = 0",
                "5x² + 4xy + 2y² − 24x − 12y + 18 = 0", "domain of tan(2x)", "domain of 1/sin(x)", "domain of tan(x − 30)",
                "range of x/(x² + 1)", "range of (x² − 4)/(x − 2)", "range of (x + 1)/(x − 3)", "range of 3sin(x) + 1",
                "range of e^(−x²)", "nth term of 1, 3, 7, 15, 31", "range of x³/(x² + 1)", "cube roots of −8",
                "eigenvalues of [[1, 2, 0], [2, 1, 0], [0, 0, 3]]", "characteristic polynomial of [[1, 2], [3, 4]]"] {
    if let worked = try? MathSolver.solve(problem) {
        print("== \(problem)")
        for step in worked.steps { print("   \(step.explanation)   |   \(step.math.plainText)") }
        print("   ANSWER \(worked.answerText)   NOTES \(worked.notes)")
    } else {
        do {
            _ = try MathSolver.solve(problem)
        } catch {
            print("== \(problem)   FAILED \(error)")
        }
    }
}

// MARK: Tier 8: a class quiz and worksheet (quadratic features, rounding, k·f(x) ± m·g(x), inverse checks)

for (problem, expected) in [
    ("what is the range of this quadratic? f(x) = x² − 4", "Range: y ≥ −4"),
    ("what is the maximum height that the ball reaches? f(x) = −16x² + 96x + 5", "Maximum value 149 at x = 3"),
    ("The following formula represents the height of a ball that was hit in the infield during a baseball game. "
     + "What is the maximum height that the ball reaches? f(x) = −16x² + 96x + 5", "Maximum value 149 at x = 3"),
    ("minimum value of f(x) = 2x² − 8x + 3", "Minimum value −5 at x = 2"),
    ("when does the ball reach its highest point? h = −16t² + 64t", "Maximum value 64 at t = 2"),
    ("what is the y-intercept of the following quadratic: f(x) = 4x² − 7x + 13", "(0, 13)"),
    ("y-intercept of y = 2x + 3", "(0, 3)"),
    ("x-intercept of 2x + 3y = 6", "(3, 0)"),
    ("find the vertex of the following quadratic. f(x) = x² − x − 6", "(1/2, −25/4)"),
    ("what is the axis of symmetry of a quadratic that has a vertex of (−4, 6)?", "x = −4"),
    ("name the smallest root of the function: f(x) = (x + 4)(x + 8)", "x = −8"),
    ("largest root of f(x) = (x + 4)(x + 8)", "x = −4"),
    ("x-intercepts of f(x) = x² − x − 6", "(−2, 0) and (3, 0)"),
    ("x-intercepts of y = x² + 1", "No x-intercepts"),
    ("y = x² − x − 6", "(−2, 0) and (3, 0)"),
    ("y=x^2-x-6", "(−2, 0) and (3, 0)"),
    ("y = x² + 1", "No x-intercepts"),
    ("y = 2x + 3", "y = 2x + 3"),
    ("x\u{2013}intercepts of y = x² − x − 6", "(−2, 0) and (3, 0)"),
    ("x\u{2010}intercepts of y = x^2 - x - 6", "(−2, 0) and (3, 0)"),
    ("y = x^2 - x - 6 x-intercepts", "(−2, 0) and (3, 0)"),
    ("y = x² − x − 6, find the x-intercepts", "(−2, 0) and (3, 0)"),
    ("f(x) = x² − 4. What is the range?", "Range: y ≥ −4"),
    ("∛548 to the nearest hundredth", "8.18"),
    ("⁶√(5673²) to the nearest hundredth", "17.83"),
    ("⁵√(−4382) to the nearest hundredth", "−5.35"),
    ("√2 to 3 decimal places", "1.414"),
    ("y = 2x + 3 when x = 4", "y = 11"),
    ("2x + 3 when x = 4", "11"),
    ("Let f(x) = 2x + 3 and g(x) = 3x − 4. Find 3f(x) − 4g(x)", "3f(x) − 4g(x) = −6x + 25"),
    ("Let f(x) = 2x + 3 and g(x) = 3x − 4. Find 3g(x) − 4f(x)", "3g(x) − 4f(x) = x − 24"),
    ("f(x) = 2x + 3, g(x) = 3x − 4, 2f(1) + g(1)", "2f(1) + g(1) = 9"),
    ("Let f(x) = 2x + 3 and g(x) = 3x − 4. Find (f ∘ g)(−2)", "(f∘g)(−2) = −17"),
    ("are f(x) = −6x + 8 and g(x) = (8 − x)/6 inverses of each other?", "Yes, they're inverses"),
    ("are f(x) = 4x + 15 and g(x) = 1/4x − 15 inverses of each other?", "No, they're not inverses"),
    ("f(x) = 4x + 15 and g(x) = 1/4x − 15, show (f∘g)(x) = x and (g∘f)(x) = x", "No, they're not inverses"),
    ("inverse of f(x) = −2x + 6", "f⁻¹(x) = (−x + 6)/2"),
] {
    let got = try? MathSolver.solve(problem)
    check("quiz \(problem)", got?.answerText == expected, "got \(String(describing: got?.answerText))")
    check("quiz \(problem) has steps", got?.steps.isEmpty == false, "no steps")
}
let quizDomain = try? MathSolver.solve("what is the domain for this quadratic? f(x) = (x − 3)² + 2")
check("quiz domain is all real numbers", quizDomain?.answerText.lowercased().contains("all real") == true,
      "got \(String(describing: quizDomain?.answerText))")
let quizFormula = try? MathSolver.solve("r = ∛(V/π), find r when V = 500")
check("quiz formula r = ∛(V/π) at V = 500", quizFormula?.answerText.hasPrefix("r = ") == true
      && close(quizFormula?.value, 5.419260701), "got \(String(describing: quizFormula?.answerText)) \(String(describing: quizFormula?.value))")
calculator.reset()
calculator.type("y~x^2>-x-6=")
check("keypad y = x² − x − 6 gives the x-intercepts", calculator.solution?.answerText == "(−2, 0) and (3, 0)",
      "got \(String(describing: calculator.solution?.answerText))")
check("y = x² − x − 6 notes the vertex and y-intercept",
      (try? MathSolver.solve("y = x² − x − 6"))?.notes.contains("Vertex: (1/2, −25/4)") == true
      && (try? MathSolver.solve("y = x² − x − 6"))?.notes.contains("y-intercept: (0, −6)") == true,
      "notes: \(String(describing: (try? MathSolver.solve("y = x² − x − 6"))?.notes))")
check("y = x² + 3x for x still solves for x", (try? MathSolver.solve("y = x² + 3x for x"))?.answerText.contains("x = ") == true,
      "got \(String(describing: (try? MathSolver.solve("y = x² + 3x for x"))?.answerText))")
let quizIrrational = try? MathSolver.solve("smallest root of x² − 2x − 1")
check("quiz smallest root keeps the exact form", quizIrrational?.answerText.contains("√") == true
      && close(quizIrrational?.value, 1 - 2.0.squareRoot()), "got \(String(describing: quizIrrational?.answerText))")
check("quiz √(x²) keeps the |x| note", (try? MathSolver.solve("√(x²)"))?.notes.contains("If letters can be negative: |x|") == true,
      "notes: \(String(describing: (try? MathSolver.solve("√(x²)"))?.notes))")
for problem in ["x-intercepts of f(x) = x² − x − 6", "name the smallest root of the function: f(x) = (x + 4)(x + 8)",
                "∛548 to the nearest hundredth", "Let f(x) = 2x + 3 and g(x) = 3x − 4. Find 3f(x) − 4g(x)",
                "r = ∛(V/π), find r when V = 500", "what is the y-intercept of the following quadratic: f(x) = 4x² − 7x + 13",
                "what is the axis of symmetry of a quadratic that has a vertex of (−4, 6)?",
                "f(x) = 4x + 15 and g(x) = 1/4x − 15, show (f∘g)(x) = x and (g∘f)(x) = x"] {
    if let worked = try? MathSolver.solve(problem) {
        print("== \(problem)")
        for step in worked.steps { print("   \(step.explanation)   |   \(step.math.plainText)") }
        print("   ANSWER \(worked.answerText)   NOTES \(worked.notes)")
    } else {
        do {
            _ = try MathSolver.solve(problem)
        } catch {
            print("== \(problem)   FAILED \(error)")
        }
    }
}

// MARK: Tier 9: pre-algebra
for (problem, expected) in [
    ("15% of 80", "12"), ("what percent of 80 is 12", "15%"), ("12 is what percent of 80", "15%"), ("increase 40 by 25%", "50"),
    ("30 is 20% of what", "150"), ("simplify the ratio 18:24", "3 : 4"), ("0.00045 in scientific notation", "4.5 × 10⁻⁴"),
    ("(3 × 10⁴)(2 × 10⁵)", "6 × 10⁹"), ("GCF of 24 and 36", "GCF = 12"), ("LCM of 4, 6 and 10", "LCM = 60"),
    ("prime factorization of 360", "2³ × 3² × 5"), ("2 1/2 + 1 3/4", "17/4"), ("convert 3.5 hours to minutes", "210 min"),
] {
    let got = try? MathSolver.solve(problem)
    check("pre-algebra \(problem)", got?.answerText == expected, "got \(String(describing: got?.answerText))")
    check("pre-algebra \(problem) has steps", got?.steps.isEmpty == false)
}

// MARK: Tier 9: more algebra
for (problem, expected) in [
    ("f(x) = x² if x < 0, 2x + 1 if x ≥ 0; find f(2)", "f(2) = 5"), ("f(x) = x² if x < 0, 2x + 1 if x ≥ 0; find f(−3)", "f(−3) = 9"),
    ("possible rational roots of 2x³ − 3x² − 11x + 6", "±1, ±2, ±3, ±6, ±1/2, ±3/2"),
    ("Descartes' rule of signs for x³ − 2x² − x + 2", "Positive real roots: 2 or 0; negative real roots: 1"),
    ("rationalize 3/(2 − √3)", "6 + 3√3"), ("rationalize 5/√2", "5√2/2"), ("rationalize 1/(1 + √5)", "(−1 + √5)/4"),
    ("y varies inversely with x, and y = 6 when x = 2. find y when x = 3", "y = 4"),
    ("use the remainder theorem to find the remainder when x⁴ − 3x³ + x − 5 is divided by x − 2", "Remainder = −11"),
] {
    let got = try? MathSolver.solve(problem)
    check("more algebra \(problem)", got?.answerText == expected, "got \(String(describing: got?.answerText))")
    check("more algebra \(problem) has steps", got?.steps.isEmpty == false)
}
check("is x − 2 a factor: yes", (try? MathSolver.solve("is x − 2 a factor of x³ − 3x² + 4"))?.answerText.hasPrefix("Yes") == true)
check("vertex form", (try? MathSolver.solve("vertex form of y = 2x² − 8x + 3"))?.answerText.contains("2(x − 2)² − 5") == true,
      "got \(String(describing: (try? MathSolver.solve("vertex form of y = 2x² − 8x + 3"))?.answerText))")

// MARK: Tier 9: functions and graphing
for (problem, expected) in [
    ("describe the transformation from f(x) = x² to g(x) = (x − 3)² + 2", "Shift right 3, shift up 2"),
    ("transformations of g(x) = −2|x + 1| − 4 from f(x) = |x|", "Reflect over the x-axis, stretch vertically by a factor of 2, shift left 1, shift down 4"),
    ("asymptotes of f(x) = (2x + 1)/(x − 3)", "Vertical asymptote x = 3; horizontal asymptote y = 2"),
    ("holes of f(x) = (x² − 4)/(x − 2)", "Hole at (2, 4)"),
    ("end behavior of f(x) = −2x³ + x", "As x → ∞, f(x) → −∞; as x → −∞, f(x) → ∞"),
    ("is f(x) = x² + x even, odd or neither", "Neither: f(−x) is not f(x) or −f(x)"),
] {
    let got = try? MathSolver.solve(problem)
    check("functions \(problem)", got?.answerText == expected, "got \(String(describing: got?.answerText))")
    check("functions \(problem) has steps", got?.steps.isEmpty == false)
}
let graphed = try? MathSolver.solve("graph y = x² − 4")
check("graph y = x² − 4 marks 4 points", graphed?.plot?.marks.count == 4 && graphed?.answerText.contains("(−2, 0)") == true,
      "got \(String(describing: graphed?.answerText)) marks \(String(describing: graphed?.plot?.marks.count))")
check("is x² one-to-one: no", (try? MathSolver.solve("is f(x) = x² one-to-one"))?.answerText.hasPrefix("No") == true)
check("is x³ + 1 one-to-one: yes", (try? MathSolver.solve("is f(x) = x³ + 1 one-to-one"))?.answerText.hasPrefix("Yes") == true)

// MARK: Tier 9: trigonometry
for (problem, expected) in [
    ("sin(150°)", "1/2"),
    ("cos(5π/6)", "−√3/2"),
    ("csc(7π/4)", "−√2"),
    ("sec(π/3)", "2"),
    ("arctan(−1)", "−π/4"),
    ("cos(arcsin(3/5))", "4/5"),
    ("simplify tan(x)cos(x)", "sin(x)"),
    ("simplify sec²(x) − tan²(x)", "1"),
    ("solve 2sin(x) = 1 on [0, 2π)", "x = π/6 or x = 5π/6"),
    ("solve tan(x) = √3 on [0°, 360°)", "x = 60° or x = 240°"),
    ("general solution of sin(x) = 1/2", "x = π/6 + 2πk or x = 5π/6 + 2πk"),
    ("in triangle ABC, a = 5, b = 7 and C = 60°. find c", "c = √39"),
    ("in triangle ABC, A = 30°, B = 45° and a = 10. find b", "b = 10√2"),
    ("convert (1, √3) to polar coordinates", "(2, π/3)"),
    ("convert polar (4, 5π/6) to rectangular", "(−2√3, 2)"),
    ("(√3 + i)⁶", "−64"),
    ("use De Moivre's theorem to find (1 + i)⁸", "16"),
] {
    let got = try? MathSolver.solve(problem)
    check("trig \(problem)", got?.answerText == expected, "got \(String(describing: got?.answerText))")
    check("trig \(problem) has steps", got?.steps.isEmpty == false)
}
check("prove sin(x)tan(x) + cos(x) = sec(x)", (try? MathSolver.solve("prove sin(x)tan(x) + cos(x) = sec(x)"))?.answerText.hasPrefix("Proved") == true)
check("prove sin(x) = cos(x) fails", (try? MathSolver.solve("prove sin(x) = cos(x)"))?.answerText.hasPrefix("Not an identity") == true)
check("largest angle of 7, 8, 9", (try? MathSolver.solve("a triangle has sides 7, 8 and 9. find the largest angle"))?.answerText == "C ≈ 73.40°")
check("sin(30) still in degrees", (try? MathSolver.solve("sin(30)"))?.answerText == "1/2")

// MARK: Tier 9: precalculus
for (problem, expected) in [
    ("dot product of <3, −2> and <4, 5>", "2"),
    ("cross product of <1, 2, 3> and <4, 5, 6>", "⟨−3, 6, −3⟩"),
    ("magnitude of <3, −4>", "5"),
    ("angle between <1, 0> and <1, 1>", "θ = 45°"),
    ("unit vector in the direction of <3, 4>", "⟨3/5, 4/5⟩"),
    ("eliminate the parameter: x = t + 1, y = t²", "y = (x − 1)²"),
    ("eliminate the parameter: x = 3cos(t), y = 3sin(t)", "x² + y² = 9"),
    ("expand (x + 2)⁴ using the binomial theorem", "x⁴ + 8x³ + 24x² + 32x + 16"),
    ("3rd term of (2x − 1)⁵", "80x³"),
    ("coefficient of x³ in (x + 3)⁵", "90"),
    ("limit as x → 2 of (x² − 4)/(x − 2)", "4"),
    ("lim x→∞ (3x² + 1)/(x² − 5)", "3"),
    ("lim x→0 sin(x)/x", "1"),
    ("lim x→0 (√(x + 4) − 2)/x", "1/4"),
    ("lim x→3 (x² + 1)", "10"),
    ("solve 2cos²(x) − 1 = 0 on [0, 2π)", "x = π/4 or x = 3π/4 or x = 5π/4 or x = 7π/4"),
] {
    let got = try? MathSolver.solve(problem)
    check("precalc \(problem)", got?.answerText == expected, "got \(String(describing: got?.answerText))")
    check("precalc \(problem) has steps", got?.steps.isEmpty == false)
}
check("induction 1 + 2 + ... + n", (try? MathSolver.solve("prove by induction that 1 + 2 + ... + n = n(n + 1)/2"))?.answerText.hasPrefix("Proved") == true)
check("induction wrong formula", (try? MathSolver.solve("prove by induction that 1 + 2 + ... + n = n²"))?.answerText.hasPrefix("False") == true)

// MARK: Tier 9: calculus
for (problem, expected) in [
    ("d/dx x²sin(x)", "2x sin(x) + x² cos(x)"),
    ("derivative of (x² + 1)/(x − 1)", "(x² − 2x − 1)/(x − 1)²"),
    ("d/dx e^(2x)", "2e^(2x)"),
    ("d/dx ln(x² + 1)", "2x/(x² + 1)"),
    ("find dy/dx if x² + y² = 25", "dy/dx = −x/y"),
    ("∫ x cos(x) dx", "x sin(x) + cos(x) + C"),
    ("∫ (3x + 5)/(x² + 3x + 2) dx", "2ln|x + 1| + ln|x + 2| + C"),
    ("integral of sin(x) from 0 to π", "2"),
    ("∫ from 1 to e of 1/x dx", "1"),
    ("area between y = x² and y = x", "1/6"),
    ("maximize A = x(100 − 2x)", "Maximum value 1250 at x = 25"),
    ("a rectangle has a perimeter of 40. what is its maximum area?", "Maximum area = 100"),
    ("A = πr², dr/dt = 3. find dA/dt when r = 5", "da/dt = 30π"),
    ("Maclaurin series of e^x up to x⁴", "1 + x + x²/2 + x³/6 + x⁴/24"),
    ("solve dy/dx = y/x", "y = Cx"),
    ("solve dy/dx = 3x², y(0) = 2", "y = x³ + 2"),
] {
    let got = try? MathSolver.solve(problem)
    check("calculus \(problem)", got?.answerText == expected, "got \(String(describing: got?.answerText))")
    check("calculus \(problem) has steps", got?.steps.isEmpty == false)
}
check("d/dx 3x² still uses the power rule", (try? MathSolver.solve("d/dx 3x²"))?.answerText == "6x")

// MARK: Tier 9: linear algebra
for (problem, expected) in [
    ("solve by Gaussian elimination: x + y + z = 6, 2x − y + z = 3, x + 2y − z = 2", "x = 1, y = 2, z = 3"),
    ("Gaussian elimination: x + 2y = 3, 2x + 4y = 6", "Infinitely many solutions: x = 3 − 2y, y any number"),
    ("Gaussian elimination: x + y = 1, x + y = 2", "No solution"),
    ("use Cramer's rule: 2x + 3y = 8, x − y = −1", "x = 1, y = 2"),
    ("Cramer's rule 2x + y − z = 3, x − y + 2z = 3, 3x + 2y + z = 10", "x = 7/5, y = 2, z = 9/5"),
    ("is (1, 2, 3) in the span of (1, 0, 1) and (0, 1, 1)", "Yes: (1, 2, 3) = (1, 0, 1) + 2(0, 1, 1)"),
    ("is (1, 2, 4) in the span of (1, 0, 1) and (0, 1, 1)", "No, (1, 2, 4) is not in the span"),
    ("are (1, 2) and (2, 4) linearly independent", "No, they are linearly dependent"),
    ("are (1, 0, 0), (1, 1, 0) and (1, 1, 1) linearly independent", "Yes, they are linearly independent"),
    ("basis for the column space of [[1, 2, 3], [2, 4, 6], [1, 1, 1]]", "Basis: {(1, 2, 1), (2, 4, 1)}"),
    ("do (1, 2) and (3, 4) span R²", "Yes, they span R²"),
    ("null space of [[1, 2], [2, 4]]", "Basis: {(−2, 1)}"),
    ("null space of [[1, 0], [0, 1]]", "Only the zero vector"),
] {
    let got = try? MathSolver.solve(problem)
    check("linear algebra \(problem)", got?.answerText == expected, "got \(String(describing: got?.answerText))")
    check("linear algebra \(problem) has steps", got?.steps.isEmpty == false)
}

// MARK: Tier 9: discrete math
for (problem, expected) in [
    ("17 mod 5", "2"),
    ("−7 mod 3", "2"),
    ("3^100 mod 7", "4"),
    ("3^1000000006 mod 1000000007", "1"),  // Fermat; squares pass 32 bits, so this checks mulmod
    ("inverse of 3 mod 11", "4"),
    ("inverse of 4 mod 6", "No inverse"),
    ("solve 3x ≡ 4 (mod 7)", "x ≡ 6 (mod 7)"),
    ("solve 2x ≡ 3 (mod 4)", "No solution"),
    ("solve x ≡ 2 (mod 3), x ≡ 3 (mod 5)", "x ≡ 8 (mod 15)"),
    ("solve 3x + 5y = 1 in integers", "x = 2 + 5k, y = −1 − 3k"),
    ("solve 6x + 9y = 21 in integers", "x = 2 + 3k, y = 1 − 2k"),
    ("solve 4x + 6y = 5 in integers", "No integer solutions"),
    ("P(10, 3)", "720"),
    ("C(10, 3)", "120"),
    ("10 choose 3", "120"),
    ("how many ways can the letters of BOOK be arranged", "12"),
    ("how many ways can a committee of 3 be chosen from 8 people", "56"),
    ("solve the recurrence a(n) = 5a(n − 1) − 6a(n − 2), a(0) = 1, a(1) = 4", "a(n) = 2·3ⁿ − 2ⁿ"),
    ("closed form for a(n) = 2a(n − 1) + 1, a(1) = 1", "a(n) = 2ⁿ − 1"),
    ("solve the recurrence a(n) = 4a(n − 1) − 4a(n − 2), a(0) = 1, a(1) = 4", "a(n) = (1 + n)·2ⁿ"),
    ("simplify (A and B) or (A and not B)", "A"),
    ("simplify not (A or B)", "¬A ∧ ¬B"),
    ("truth table for p → q", "T, F, T, T"),
    ("truth table for (p or q) → not p", "F, F, T, T"),
] {
    let got = try? MathSolver.solve(problem)
    check("discrete \(problem)", got?.answerText == expected, "got \(String(describing: got?.answerText))")
    check("discrete \(problem) has steps", got?.steps.isEmpty == false)
}

// MARK: Tier 9: statistics
for (problem, expected) in [
    ("mean of 4, 8, 15, 16, 23, 42", "18"),
    ("median of 3, 1, 4, 1, 5, 9", "7/2"),
    ("mode of 2, 3, 3, 5, 7, 7, 7, 9", "7"),
    ("range of 3, 9, 4", "6"),
    ("standard deviation of 2, 4, 4, 4, 5, 5, 7, 9", "2"),
    ("sample standard deviation of 1, 2, 3, 4, 5", "√10/2"),
    ("P(A) = 0.3, P(B) = 0.5 and P(A and B) = 0.1. find P(A or B)", "0.7"),
    ("A and B are independent, P(A) = 1/3 and P(B) = 1/4. find P(A and B)", "1/12"),
    ("P(A and B) = 0.12 and P(B) = 0.4. find P(A | B)", "0.3"),
    ("binomial n = 10, p = 0.5, P(X = 3)", "P(X = 3) = 15/128"),
    ("binomial n = 5, p = 1/2, P(X ≤ 1)", "P(X ≤ 1) = 3/16"),
    ("normal distribution with mean 100 and standard deviation 15, P(X < 130)", "P(X < 130) ≈ 0.9772"),
    ("z-score of 85 if the mean is 70 and the standard deviation is 10", "z = 3/2"),
    ("linear regression for (1, 2), (2, 4), (3, 5), (4, 4), (5, 5)", "y = 3x/5 + 11/5"),
    ("a bag has 3 red and 5 blue marbles. what is the probability of drawing 2 red without replacement?", "3/28"),
] {
    let got = try? MathSolver.solve(problem)
    check("statistics \(problem)", got?.answerText == expected, "got \(String(describing: got?.answerText))")
    check("statistics \(problem) has steps", got?.steps.isEmpty == false)
}

// MARK: Tier 9: word problems
for (problem, expected) in [
    ("how many liters of a 20% solution must be mixed with 10 liters of a 50% solution to make a 30% solution?", "x = 20 liters"),
    ("Alice can paint a room in 3 hours and Bob can paint it in 6 hours. how long will it take them working together?", "t = 2 hours"),
    ("two trains leave the same station in opposite directions at 60 mph and 80 mph. how long until they are 420 miles apart?", "t = 3 hours"),
    ("a car travels 150 miles at 50 mph. how long does the trip take?", "t = 3 hours"),
    ("find the simple interest on $2000 at 5% for 3 years", "Interest = $300"),
    ("$1000 is invested at 6% compounded annually for 2 years. how much is it worth?", "A = $1123.60"),
    ("$500 is invested at 4% compounded continuously for 10 years. find the amount", "A = $745.91"),
    ("John is 3 times as old as his son. in 10 years he will be twice as old as his son. how old is the son?", "Son = 10 years old"),
    ("the sum of two consecutive integers is 41. find the integers", "20 and 21"),
    ("the sum of two consecutive even integers is 41. find the integers", "No such integers"),
    ("a number increased by 7 is 19. what is the number?", "Number = 12"),
    ("the length of a rectangle is 3 more than its width. the perimeter is 26. find the width", "Width = 5"),
] {
    let got = try? MathSolver.solve(problem)
    // Thousands separators depend on the locale, so compare without them.
    check("word problem \(problem)", got?.answerText.replacingOccurrences(of: ",", with: "") == expected, "got \(String(describing: got?.answerText))")
    check("word problem \(problem) has steps", got?.steps.isEmpty == false)
}

// MARK: Result

print("\(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
