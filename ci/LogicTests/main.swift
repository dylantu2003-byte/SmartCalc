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

// MARK: Keypad

let calculator = CalculatorModel()

calculator.type("12×(3+4)=")
check("keys 12×(3+4)=", calculator.mainText == "84", "shows \(calculator.mainText)")

calculator.type("+1=")
check("keeps going from the answer", calculator.mainText == "85", "shows \(calculator.mainText)")

calculator.reset()
calculator.type("5+×")
check("new operator replaces the old one", calculator.expression == "5×", "expression \(calculator.expression)")

calculator.reset()
calculator.type("5×−3=")
check("minus after × makes a negative", calculator.mainText == "−15", "shows \(calculator.mainText)")

calculator.reset()
calculator.type("7=8")
check("a digit after = starts fresh", calculator.expression == "8", "expression \(calculator.expression)")

calculator.reset()
calculator.type("2(3=")
check("bracket after a number multiplies", calculator.mainText == "6", "shows \(calculator.mainText)")

calculator.reset()
calculator.type("1.2.3")
check("only one decimal point per number", calculator.expression == "1.23", "expression \(calculator.expression)")

calculator.reset()
calculator.type("9÷0=")
check("divide by zero shows an error", calculator.errorMessage == "Can't divide by zero",
      "error \(String(describing: calculator.errorMessage))")

// MARK: Result

print("\(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
