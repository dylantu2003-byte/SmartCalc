import Foundation

/// The result of a natural-language question.
struct SmartAnswer: Equatable {
    struct Detail: Identifiable, Equatable {
        let label: String
        let value: String
        var id: String { label }
    }

    /// How the question was understood, e.g. "18% tip on $84.50, split 3 ways".
    let title: String
    /// The main number, which can be sent to the calculator.
    let value: Double
    /// The main number formatted for display, e.g. "$32.39" or "8.04672 km".
    let display: String
    var details: [Detail] = []
}

/// Understands typed or dictated questions such as:
///   "15% tip on 84.50 split 3 ways", "20% off 79.99", "5 miles in km",
///   "how many cups in a gallon", "40 is what percent of 160",
///   "twelve times seven plus three", "square root of 144".
enum SmartParser {

    static func answer(for query: String) -> SmartAnswer? {
        let text = normalize(query)
        guard !text.isEmpty else { return nil }
        return tip(text) ?? split(text) ?? percentage(text) ?? conversion(text) ?? expression(text)
    }

    // MARK: - Normalizing

    static func normalize(_ query: String) -> String {
        var s = query.lowercased()
        s = s.replacingOccurrences(of: "’", with: "'")
        for symbol in ["$", "€", "£", "¥", "₹"] {
            s = s.replacingOccurrences(of: symbol, with: "")
        }
        s = replace(#"(?<=\d),(?=\d{3}(?!\d))"#, in: s, with: "")   // 1,234 → 1234
        s = s.replacingOccurrences(of: ",", with: " ")
        s = replace(#"(?<=[a-z])-(?=[a-z])"#, in: s, with: " ")     // twenty-five → twenty five
        s = replace(#"\s+"#, in: s, with: " ")
        s = numbersFromWords(s)
        s = replace(#"\b(?:percentage|percent|per cent|pct)\b"#, in: s, with: "%")
        s = replace(#"^(?:hey |ok |okay )?(?:what is|what's|whats|calculate|compute|convert|how much is|tell me|work out)\s+"#, in: s, with: "")
        s = replace(#"^(?:a|an)\s+"#, in: s, with: "")
        s = replace(#"[.?!\s]+$"#, in: s, with: "")
        s = replace(#"\s+"#, in: s, with: " ")
        return s.trimmingCharacters(in: .whitespaces)
    }

    // MARK: - Tips and bill splitting

    /// A number such as 12, 84.50, .5 or -3.
    private static let number = #"(-?(?:\d+(?:\.\d+)?|\.\d+))"#

    /// Optional ending like " split 3 ways" / " divided between 4 people".
    private static var splitSuffix: String {
        #"(?:\s+(?:split|divided|shared)\s+(?:(?:between|by|among|amongst|into|in)\s+)?\#(number)\s*(?:ways?|people|persons|guests)?)?"#
    }

    private static func tip(_ s: String) -> SmartAnswer? {
        let n = number
        let split = splitSuffix
        // Which capture group holds the bill and which holds the tip percent.
        let candidates: [(pattern: String, bill: Int, percent: Int)] = [
            // "15% tip on 84.50"
            (#"^\#(n)\s*%\s*tip\s*(?:on|for|of)?\s*\#(n)\#(split)$"#, 1, 0),
            // "tip 15% on 84.50"
            (#"^tip\s+(?:of\s+)?\#(n)\s*%\s+(?:on|for)\s+\#(n)\#(split)$"#, 1, 0),
            // "tip on 84.50 at 15%"
            (#"^tip\s+(?:on|for)\s+\#(n)\s+(?:(?:at|with)\s+)?\#(n)\s*%\#(split)$"#, 0, 1),
            // "84.50 with 15% tip"
            (#"^\#(n)\s+(?:(?:with|plus|and|\+)\s+)?(?:a\s+)?\#(n)\s*%\s*tip\#(split)$"#, 0, 1),
        ]
        for candidate in candidates {
            guard let groups = match(candidate.pattern, s),
                  let bill = Double(groups[candidate.bill]),
                  let percent = Double(groups[candidate.percent])
            else { continue }
            let people = max(1, Int(Double(groups[2]) ?? 1))
            return tipAnswer(bill: bill, percent: percent, people: people)
        }
        return nil
    }

    private static func tipAnswer(bill: Double, percent: Double, people: Int) -> SmartAnswer {
        let tip = bill * percent / 100
        let total = bill + tip
        let title = "\(f(percent))% tip on \(money(bill))"
        var details = [
            SmartAnswer.Detail(label: "Tip", value: money(tip)),
            SmartAnswer.Detail(label: "Total", value: money(total)),
        ]
        guard people > 1 else {
            return SmartAnswer(title: title, value: tip, display: money(tip), details: [details[1]])
        }
        let each = total / Double(people)
        details.append(SmartAnswer.Detail(label: "Each of \(people)", value: money(each)))
        return SmartAnswer(title: title + ", split \(people) ways", value: each, display: money(each), details: details)
    }

    private static func split(_ s: String) -> SmartAnswer? {
        let n = number
        let tail = #"\s+(?:(?:between|by|among|amongst|into|in)\s+)?\#(n)\s*(?:ways?|people|persons|guests)?$"#
        for pattern in [#"^split\s+\#(n)"# + tail, #"^\#(n)\s+split"# + tail] {
            guard let groups = match(pattern, s),
                  let total = Double(groups[0]),
                  let peopleValue = Double(groups[1]), peopleValue >= 1
            else { continue }
            let people = Int(peopleValue)
            let each = total / Double(people)
            return SmartAnswer(title: "\(money(total)) split \(people) ways", value: each, display: money(each))
        }
        return nil
    }

    // MARK: - Percentages

    private static func percentage(_ s: String) -> SmartAnswer? {
        let n = number

        // "20% of 150"
        if let g = match(#"^\#(n)\s*%\s*of\s+\#(n)$"#, s), let p = Double(g[0]), let x = Double(g[1]) {
            let value = x * p / 100
            return SmartAnswer(title: "\(f(p))% of \(f(x))", value: value, display: f(value))
        }
        // "20% off 79.99"
        if let g = match(#"^\#(n)\s*%\s*off\s+(?:of\s+)?\#(n)$"#, s), let p = Double(g[0]), let x = Double(g[1]) {
            return discount(price: x, percent: p)
        }
        // "79.99 with 20% off"
        if let g = match(#"^\#(n)\s+(?:with|at)\s+\#(n)\s*%\s*(?:off|discount)$"#, s), let x = Double(g[0]), let p = Double(g[1]) {
            return discount(price: x, percent: p)
        }
        // "40 is what % of 160"
        if let g = match(#"^\#(n)\s+is\s+what\s*%\s*of\s+\#(n)$"#, s), let a = Double(g[0]), let b = Double(g[1]), b != 0 {
            let value = a / b * 100
            return SmartAnswer(title: "\(f(a)) out of \(f(b))", value: value, display: f(value) + "%")
        }
        // "what % of 160 is 40"
        if let g = match(#"^what\s*%\s*of\s+\#(n)\s+is\s+\#(n)$"#, s), let b = Double(g[0]), let a = Double(g[1]), b != 0 {
            let value = a / b * 100
            return SmartAnswer(title: "\(f(a)) out of \(f(b))", value: value, display: f(value) + "%")
        }
        // "30 is 20% of what"
        if let g = match(#"^\#(n)\s+is\s+\#(n)\s*%\s*of\s+what$"#, s), let a = Double(g[0]), let p = Double(g[1]), p != 0 {
            let value = a / (p / 100)
            return SmartAnswer(title: "\(f(a)) is \(f(p))% of…", value: value, display: f(value))
        }
        // "% change from 50 to 75"
        if let g = match(#"^(?:%\s*)?(?:change|increase|decrease|difference)\s+from\s+\#(n)\s+to\s+\#(n)$"#, s),
           let a = Double(g[0]), let b = Double(g[1]), a != 0 {
            let value = (b - a) / abs(a) * 100
            let sign = value > 0 ? "+" : ""
            return SmartAnswer(title: "Change from \(f(a)) to \(f(b))", value: value, display: sign + f(value) + "%")
        }
        return nil
    }

    private static func discount(price: Double, percent: Double) -> SmartAnswer {
        let saved = price * percent / 100
        let salePrice = price - saved
        return SmartAnswer(
            title: "\(f(percent))% off \(money(price))",
            value: salePrice,
            display: money(salePrice),
            details: [SmartAnswer.Detail(label: "You save", value: money(saved))]
        )
    }

    // MARK: - Unit conversion

    private static func conversion(_ s: String) -> SmartAnswer? {
        let n = number
        var amount: Double?
        var fromName = ""
        var toName = ""

        if let g = match(#"^\#(n)\s*(.+?)\s+(?:in|to|into|as)\s+(.+)$"#, s) {
            // "5 miles in km", "72 f to c"
            amount = Double(g[0])
            fromName = g[1]
            toName = g[2]
        } else if let g = match(#"^how\s+many\s+(.+?)\s+(?:are\s+)?in\s+(?:(?:a|an)\s+)?\#(n)?\s*(.+)$"#, s) {
            // "how many cups in a gallon", "how many feet in 3 miles"
            toName = g[0]
            amount = g[1].isEmpty ? 1 : Double(g[1])
            fromName = g[2]
        }

        guard let amount,
              let from = UnitConverter.unit(named: fromName),
              let to = UnitConverter.unit(named: toName),
              let result = UnitConverter.convert(amount, from: from, to: to)
        else { return nil }

        return SmartAnswer(
            title: "\(f(amount)) \(from.symbol) → \(to.symbol)",
            value: result,
            display: "\(f(result)) \(to.symbol)"
        )
    }

    // MARK: - Plain math ("twelve times seven plus three")

    private static let wordOperators: [(pattern: String, replacement: String)] = [
        (#"\bsquare root of\b"#, " √ "),
        (#"\bsquare root\b"#, " √ "),
        (#"\b(?:root of|sqrt of)\b"#, " √ "),
        (#"\bto the power of\b"#, " ^ "),
        (#"\braised to(?: the)?(?: power of)?\b"#, " ^ "),
        (#"\bto the\b"#, " ^ "),
        (#"(?<=\d)(?:st|nd|rd|th)\b"#, ""),
        (#"\bsquared\b"#, " ^ 2 "),
        (#"\bcubed\b"#, " ^ 3 "),
        (#"\b(?:multiplied by|multiply by|times)\b"#, " × "),
        (#"\b(?:divided by|divide by|over)\b"#, " ÷ "),
        (#"\bplus\b"#, " + "),
        (#"\b(?:minus|less)\b"#, " − "),
        (#"\bnegative\b"#, " − "),
        (#"\b(?:modulo|mod)\b"#, " mod "),
        (#"\bfactorial\b"#, " ! "),
        (#"\bhalf of\b"#, " 0.5 × "),
        (#"\b(?:twice|double)\b"#, " 2 × "),
        (#"\btriple\b"#, " 3 × "),
        (#"%\s*of\b"#, "% × "),
        (#"\bof\b"#, " × "),
        (#"\bpi\b"#, " π "),
        (#"\b(?:open|left) (?:paren|parenthesis|bracket)\b"#, " ( "),
        (#"\b(?:close|right) (?:paren|parenthesis|bracket)\b"#, " ) "),
        (#"\b(?:equals|equal|the|is|by)\b"#, " "),
        (#"="#, " "),
    ]

    private static func expression(_ s: String) -> SmartAnswer? {
        var text = s
        for rule in wordOperators {
            text = replace(rule.pattern, in: text, with: rule.replacement)
        }
        text = replace(#"\s+"#, in: text, with: " ").trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, let value = try? ExpressionEvaluator.evaluate(text) else { return nil }
        return SmartAnswer(title: text, value: value, display: f(value))
    }

    // MARK: - Number words ("one hundred and five" → "105")

    private static let ones: [String: Int] = [
        "zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6,
        "seven": 7, "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12,
        "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16,
        "seventeen": 17, "eighteen": 18, "nineteen": 19,
    ]
    private static let tens: [String: Int] = [
        "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50,
        "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90,
    ]
    private static let scales: [String: Int] = [
        "thousand": 1_000, "million": 1_000_000, "billion": 1_000_000_000,
    ]

    static func numbersFromWords(_ text: String) -> String {
        let words = text.split(separator: " ").map(String.init)
        var output: [String] = []
        var i = 0
        while i < words.count {
            if let number = readNumber(words, at: i) {
                output.append(number.text)
                i = number.next
            } else {
                output.append(words[i])
                i += 1
            }
        }
        return output.joined(separator: " ")
    }

    private static func readNumber(_ words: [String], at start: Int) -> (text: String, next: Int)? {
        var i = start
        var total = 0
        var current = 0
        var found = false
        var afterScale = false   // just read "hundred"/"thousand"…, where "and" or a smaller number may follow

        // "a hundred", "a thousand"
        if words[i] == "a" || words[i] == "an", i + 1 < words.count,
           words[i + 1] == "hundred" || scales[words[i + 1]] != nil {
            current = 1
            found = true
            i += 1
        }

        while i < words.count {
            let word = words[i]
            if let value = ones[word] {
                let rest = current % 100
                let fits = (rest == 0 && (!found || afterScale))
                    || (rest >= 20 && rest % 10 == 0 && value < 10)   // "twenty" + "five"
                guard fits else { break }
                current += value
                found = true
                afterScale = false
                i += 1
            } else if let value = tens[word] {
                guard current % 100 == 0 && (!found || afterScale) else { break }
                current += value
                found = true
                afterScale = false
                i += 1
            } else if word == "hundred" && found && !afterScale {
                current = (current == 0 ? 1 : current) * 100
                afterScale = true
                i += 1
            } else if let scale = scales[word], found {
                total += (current == 0 ? 1 : current) * scale
                current = 0
                afterScale = true
                i += 1
            } else if word == "and", afterScale, i + 1 < words.count,
                      ones[words[i + 1]] != nil || tens[words[i + 1]] != nil {
                i += 1
            } else if word == "point", found, i + 1 < words.count,
                      (ones[words[i + 1]] ?? 10) < 10 {
                i += 1
                var digits = ""
                while i < words.count, let digit = ones[words[i]], digit < 10 {
                    digits += String(digit)
                    i += 1
                }
                return ("\(total + current).\(digits)", i)
            } else {
                break
            }
        }
        return found ? (String(total + current), i) : nil
    }

    // MARK: - Helpers

    private static func f(_ x: Double) -> String { NumberFormat.display(x) }
    private static func money(_ x: Double) -> String { NumberFormat.money(x) }

    private static func replace(_ pattern: String, in text: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
    }

    /// Capture groups of the first match, with "" for groups that didn't take part.
    private static func match(_ pattern: String, _ text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let result = regex.firstMatch(in: text, options: [], range: NSRange(text.startIndex..., in: text))
        else { return nil }
        return (1..<result.numberOfRanges).map { index in
            Range(result.range(at: index), in: text).map { String(text[$0]) } ?? ""
        }
    }
}

// MARK: - Units

enum UnitConverter {
    enum Kind {
        case length, mass, volume, speed, time, temperature
    }

    struct Unit {
        let symbol: String
        let kind: Kind
        /// How many base units one of this unit is (meters, kilograms, liters, m/s, seconds).
        /// Not used for temperature, which needs offsets.
        let factor: Double
    }

    private static let definitions: [(unit: Unit, names: [String])] = [
        // Length, base: meter
        (Unit(symbol: "mm", kind: .length, factor: 0.001), ["mm", "millimeter", "millimetre"]),
        (Unit(symbol: "cm", kind: .length, factor: 0.01), ["cm", "centimeter", "centimetre"]),
        (Unit(symbol: "m", kind: .length, factor: 1), ["m", "meter", "metre"]),
        (Unit(symbol: "km", kind: .length, factor: 1000), ["km", "kilometer", "kilometre"]),
        (Unit(symbol: "in", kind: .length, factor: 0.0254), ["in", "inch"]),
        (Unit(symbol: "ft", kind: .length, factor: 0.3048), ["ft", "foot", "feet"]),
        (Unit(symbol: "yd", kind: .length, factor: 0.9144), ["yd", "yard"]),
        (Unit(symbol: "mi", kind: .length, factor: 1609.344), ["mi", "mile"]),
        (Unit(symbol: "nmi", kind: .length, factor: 1852), ["nmi", "nautical mile"]),
        // Mass, base: kilogram
        (Unit(symbol: "mg", kind: .mass, factor: 0.000001), ["mg", "milligram"]),
        (Unit(symbol: "g", kind: .mass, factor: 0.001), ["g", "gram", "gramme"]),
        (Unit(symbol: "kg", kind: .mass, factor: 1), ["kg", "kilo", "kilogram", "kilogramme"]),
        (Unit(symbol: "oz", kind: .mass, factor: 0.028349523125), ["oz", "ounce"]),
        (Unit(symbol: "lb", kind: .mass, factor: 0.45359237), ["lb", "lbs", "pound"]),
        (Unit(symbol: "st", kind: .mass, factor: 6.35029318), ["st", "stone"]),
        (Unit(symbol: "t", kind: .mass, factor: 1000), ["tonne", "metric ton"]),
        // Volume, base: liter
        (Unit(symbol: "mL", kind: .volume, factor: 0.001), ["ml", "milliliter", "millilitre"]),
        (Unit(symbol: "L", kind: .volume, factor: 1), ["l", "liter", "litre"]),
        (Unit(symbol: "tsp", kind: .volume, factor: 0.00492892159375), ["tsp", "teaspoon"]),
        (Unit(symbol: "tbsp", kind: .volume, factor: 0.01478676478125), ["tbsp", "tablespoon"]),
        (Unit(symbol: "fl oz", kind: .volume, factor: 0.0295735295625), ["fl oz", "floz", "fluid ounce"]),
        (Unit(symbol: "cups", kind: .volume, factor: 0.2365882365), ["cup"]),
        (Unit(symbol: "pt", kind: .volume, factor: 0.473176473), ["pt", "pint"]),
        (Unit(symbol: "qt", kind: .volume, factor: 0.946352946), ["qt", "quart"]),
        (Unit(symbol: "gal", kind: .volume, factor: 3.785411784), ["gal", "gallon"]),
        // Speed, base: meters per second
        (Unit(symbol: "m/s", kind: .speed, factor: 1), ["m/s", "mps", "meter per second", "meters per second", "metres per second"]),
        (Unit(symbol: "km/h", kind: .speed, factor: 1 / 3.6), ["km/h", "kmh", "kph", "kmph", "km per hour", "kilometers per hour", "kilometres per hour"]),
        (Unit(symbol: "mph", kind: .speed, factor: 0.44704), ["mph", "mile per hour", "miles per hour"]),
        (Unit(symbol: "knots", kind: .speed, factor: 1852.0 / 3600.0), ["kn", "kt", "knot"]),
        // Time, base: second
        (Unit(symbol: "s", kind: .time, factor: 1), ["s", "sec", "second"]),
        (Unit(symbol: "min", kind: .time, factor: 60), ["min", "minute"]),
        (Unit(symbol: "h", kind: .time, factor: 3600), ["h", "hr", "hour"]),
        (Unit(symbol: "days", kind: .time, factor: 86_400), ["d", "day"]),
        (Unit(symbol: "weeks", kind: .time, factor: 604_800), ["wk", "week"]),
        (Unit(symbol: "years", kind: .time, factor: 31_557_600), ["yr", "year"]),
        // Temperature, converted with offsets
        (Unit(symbol: "°C", kind: .temperature, factor: 1), ["c", "celsius", "centigrade"]),
        (Unit(symbol: "°F", kind: .temperature, factor: 1), ["f", "fahrenheit"]),
        (Unit(symbol: "K", kind: .temperature, factor: 1), ["k", "kelvin"]),
    ]

    private static let lookup: [String: Unit] = {
        var table: [String: Unit] = [:]
        for definition in UnitConverter.definitions {
            for name in definition.names {
                table[name] = definition.unit
            }
        }
        return table
    }()

    static func unit(named rawName: String) -> Unit? {
        var name = rawName.lowercased().trimmingCharacters(in: .whitespaces)
        for prefix in ["degrees ", "degree ", "deg "] where name.hasPrefix(prefix) {
            name.removeFirst(prefix.count)
        }
        name = name.replacingOccurrences(of: "°", with: "").trimmingCharacters(in: .whitespaces)
        if let unit = lookup[name] { return unit }
        // Plurals: "inches" → "inch", "miles" → "mile"
        if name.hasSuffix("es"), let unit = lookup[String(name.dropLast(2))] { return unit }
        if name.hasSuffix("s"), let unit = lookup[String(name.dropLast())] { return unit }
        return nil
    }

    static func convert(_ value: Double, from: Unit, to: Unit) -> Double? {
        guard from.kind == to.kind else { return nil }
        guard from.kind == .temperature else { return value * from.factor / to.factor }

        let kelvin: Double
        switch from.symbol {
        case "°C": kelvin = value + 273.15
        case "°F": kelvin = (value - 32) * 5 / 9 + 273.15
        default: kelvin = value
        }
        switch to.symbol {
        case "°C": return kelvin - 273.15
        case "°F": return (kelvin - 273.15) * 9 / 5 + 32
        default: return kelvin
        }
    }
}
