import SwiftUI

struct HistoryItem: Identifiable, Codable, Hashable {
    var id = UUID()
    var input: String
    var result: String
    var value: Double
    var date = Date()
}

/// Every answer from the calculator and Ask, newest first. Saved on the watch.
@Observable
final class HistoryStore {
    private(set) var items: [HistoryItem] = []
    private let storageKey = "history"
    private let limit = 100

    init() {
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let saved = try? JSONDecoder().decode([HistoryItem].self, from: data) {
            items = saved
        }
    }

    func add(input: String, result: String, value: Double) {
        items.insert(HistoryItem(input: input, result: result, value: value), at: 0)
        if items.count > limit {
            items.removeLast(items.count - limit)
        }
        save()
    }

    func delete(at offsets: IndexSet) {
        items.remove(atOffsets: offsets)
        save()
    }

    func clear() {
        items.removeAll()
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        UserDefaults.standard.set(data, forKey: storageKey)
    }
}

/// Tap an answer to send it to the calculator. Swipe left to delete one.
struct HistoryView: View {
    @Environment(HistoryStore.self) private var history
    var onUseResult: (Double) -> Void
    @State private var isConfirmingClear = false

    var body: some View {
        NavigationStack {
            Group {
                if history.items.isEmpty {
                    ContentUnavailableView(
                        "No history yet",
                        systemImage: "clock.arrow.circlepath",
                        description: Text("Answers from the calculator and Ask show up here.")
                    )
                } else {
                    List {
                        ForEach(history.items) { item in
                            Button {
                                onUseResult(item.value)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.input)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                    Text(item.result)
                                        .font(.headline)
                                        .minimumScaleFactor(0.6)
                                        .lineLimit(1)
                                }
                            }
                        }
                        .onDelete { offsets in
                            history.delete(at: offsets)
                        }

                        Button("Clear History", role: .destructive) {
                            isConfirmingClear = true
                        }
                    }
                }
            }
            .navigationTitle("History")
            .confirmationDialog("Clear all history?", isPresented: $isConfirmingClear) {
                Button("Clear", role: .destructive) {
                    history.clear()
                }
            }
        }
    }
}
