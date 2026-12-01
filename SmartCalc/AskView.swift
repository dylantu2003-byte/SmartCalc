import SwiftUI
import WatchKit

/// Type, scribble or dictate a question ("15% tip on 84.50 split 3 ways").
/// Tapping the text field opens watchOS input, which includes the dictation mic.
struct AskView: View {
    @Environment(HistoryStore.self) private var history
    var onUseResult: (Double) -> Void

    @State private var query = ""
    @State private var answer: SmartAnswer? = nil
    @State private var didFail = false

    private let examples = [
        "15% tip on 84.50 split 3 ways",
        "20% off 79.99",
        "5 miles in km",
        "72 f to c",
        "how many cups in a gallon",
        "square root of 144",
        "40 is what percent of 160",
        "twelve times seven plus three",
    ]

    var body: some View {
        NavigationStack {
            List {
                TextField("Ask or dictate…", text: $query)
                    .onSubmit { run(query) }

                if let answer {
                    AnswerView(answer: answer)
                    Button("Use in calculator", systemImage: "plus.forwardslash.minus") {
                        onUseResult(answer.value)
                    }
                } else if didFail {
                    Text("Couldn't work that out. Try wording it like an example below.")
                        .font(.footnote)
                        .foregroundStyle(.red)
                }

                Section("Try saying") {
                    ForEach(examples, id: \.self) { example in
                        Button(example) {
                            query = example
                            run(example)
                        }
                        .font(.footnote)
                    }
                }
            }
            .navigationTitle("Ask")
        }
        .onAppear {
            // Launching with `-demoQuery "5 miles in km"` asks that question. Used for screenshots.
            if answer == nil, let demo = UserDefaults.standard.string(forKey: "demoQuery") {
                query = demo
                run(demo)
            }
        }
    }

    private func run(_ text: String) {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        if let result = SmartParser.answer(for: text) {
            answer = result
            didFail = false
            history.add(input: text, result: result.display, value: result.value)
            WKInterfaceDevice.current().play(.success)
        } else {
            answer = nil
            didFail = true
            WKInterfaceDevice.current().play(.failure)
        }
    }
}

struct AnswerView: View {
    let answer: SmartAnswer

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(answer.title)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Text(answer.display)
                .font(.system(size: 26, weight: .semibold, design: .rounded))
                .foregroundStyle(.orange)
                .minimumScaleFactor(0.4)
                .lineLimit(1)
            ForEach(answer.details) { detail in
                HStack {
                    Text(detail.label)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(detail.value)
                }
                .font(.footnote)
            }
        }
        .padding(.vertical, 2)
    }
}
