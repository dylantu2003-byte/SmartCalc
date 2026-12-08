import SwiftUI

/// Draws math the textbook way: stacked fractions, raised exponents, root signs,
/// empty boxes while typing, and the cursor.
struct MathView: View {
    let row: MathRow
    var size: CGFloat = 24

    var body: some View {
        HStack(alignment: .center, spacing: 0) {
            ForEach(Array(row.items.enumerated()), id: \.offset) { _, item in
                MathItemView(item: item, size: size)
            }
        }
        .fixedSize()
    }
}

private struct MathItemView: View {
    let item: MathItem
    let size: CGFloat

    var body: some View {
        switch item {
        case .text(let string):
            Text(string)
                .font(.system(size: size, weight: .medium, design: .rounded))
                .lineLimit(1)
                .fixedSize()
        case .fraction(let top, let bottom):
            VStack(spacing: size * 0.06) {
                MathView(row: top, size: size * 0.8)
                Rectangle()
                    .frame(height: max(1, size * 0.07))
                MathView(row: bottom, size: size * 0.8)
            }
            .fixedSize()
            .padding(.horizontal, size * 0.08)
        case .power(let exponent):
            MathView(row: exponent, size: size * 0.62)
                .padding(.bottom, size * 0.7)
        case .lowered(let lowered):
            MathView(row: lowered, size: size * 0.62)
                .padding(.top, size * 0.6)
        case .root(let inner):
            HStack(alignment: .center, spacing: 0) {
                Text("√")
                    .font(.system(size: size * 1.05, weight: .regular, design: .rounded))
                MathView(row: inner, size: size)
                    .padding(.top, size * 0.14)
                    .overlay(alignment: .top) {
                        Rectangle()
                            .frame(height: max(1, size * 0.07))
                    }
            }
            .fixedSize()
        case .nthRoot(let index, let inner):
            // The small number sits in the crook of the √, with a gap before it so 2∛21 doesn't read as 2³√21.
            HStack(alignment: .center, spacing: 0) {
                MathView(row: index, size: size * 0.5)
                    .padding(.bottom, size * 0.45)
                    .padding(.leading, size * 0.22)
                    .padding(.trailing, -size * 0.3)
                Text("√")
                    .font(.system(size: size * 1.05, weight: .regular, design: .rounded))
                MathView(row: inner, size: size)
                    .padding(.top, size * 0.14)
                    .overlay(alignment: .top) {
                        Rectangle()
                            .frame(height: max(1, size * 0.07))
                    }
            }
            .fixedSize()
        case .placeholder(let active):
            RoundedRectangle(cornerRadius: size * 0.12)
                .strokeBorder(active ? Color.orange : Color.gray,
                              style: StrokeStyle(lineWidth: 1.2, dash: [2, 2]))
                .frame(width: size * 0.55, height: size * 0.75)
                .padding(.horizontal, 1)
        case .cursor:
            Rectangle()
                .fill(Color.orange)
                .frame(width: 2, height: size * 0.95)
        }
    }
}

/// Shrinks its content (down to 40%) so it fits the space, pinned to one edge.
struct FitToSize<Content: View>: View {
    let alignment: Alignment
    let content: Content
    @State private var contentSize: CGSize = .zero

    init(alignment: Alignment = .bottomTrailing, @ViewBuilder content: () -> Content) {
        self.alignment = alignment
        self.content = content()
    }

    var body: some View {
        GeometryReader { proxy in
            let widthScale = contentSize.width > 0 ? proxy.size.width / contentSize.width : 1
            let heightScale = contentSize.height > 0 ? proxy.size.height / contentSize.height : 1
            let scale = max(0.4, min(1, widthScale, heightScale))
            content
                .fixedSize()
                .background {
                    GeometryReader { inner in
                        Color.clear
                            .onAppear { contentSize = inner.size }
                            .onChange(of: inner.size) { _, newSize in contentSize = newSize }
                    }
                }
                .scaleEffect(scale, anchor: anchor)
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: alignment)
        }
        .clipped()
    }

    private var anchor: UnitPoint {
        switch alignment {
        case .leading: return .leading
        case .trailing: return .trailing
        case .topLeading: return .topLeading
        default: return .bottomTrailing
        }
    }
}

/// One line of math that scrolls sideways if it's too wide for the screen.
struct MathLine: View {
    let row: MathRow
    var size: CGFloat = 18

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            MathView(row: row, size: size)
                .padding(.vertical, 3)
        }
    }
}

struct StepRow: View {
    let step: MathStep

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(step.explanation)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            MathLine(row: step.math)
        }
        .padding(.vertical, 2)
    }
}

struct AnswerCard: View {
    let solution: MathSolution
    var showsProblem = true

    private var answerHasFraction: Bool {
        solution.answer.items.contains { item in
            if case .fraction = item { return true }
            return false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if showsProblem {
                MathLine(row: solution.problem, size: 15)
                    .foregroundStyle(.secondary)
            }
            // Long answers shrink to fit the screen instead of running off the edge.
            FitToSize(alignment: .leading) {
                MathView(row: solution.answer, size: 24)
                    .foregroundStyle(.orange)
            }
            .frame(height: answerHasFraction ? 54 : 32)
            ForEach(solution.notes, id: \.self) { note in
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let plot = solution.plot {
                GraphView(plot: plot)
            }
        }
    }
}

/// A small graph of a curve with its key points marked.
struct GraphView: View {
    let plot: Plot

    var body: some View {
        Canvas { context, size in
            guard let minX = plot.xs.min(), let maxX = plot.xs.max(), maxX > minX else { return }
            let markYs = plot.marks.map(\.y)
            let curveYs = plot.ys.filter { $0.isFinite }
            let base = markYs.isEmpty ? curveYs : markYs
            guard var minY = base.min(), var maxY = base.max() else { return }
            let pad = max(2, (maxY - minY) * 0.6)
            minY -= pad
            maxY += pad
            func point(_ x: Double, _ y: Double) -> CGPoint {
                CGPoint(x: (x - minX) / (maxX - minX) * size.width, y: size.height - (y - minY) / (maxY - minY) * size.height)
            }
            var axes = Path()
            if minY <= 0 && maxY >= 0 {
                axes.move(to: point(minX, 0))
                axes.addLine(to: point(maxX, 0))
            }
            if minX <= 0 && maxX >= 0 {
                axes.move(to: point(0, minY))
                axes.addLine(to: point(0, maxY))
            }
            context.stroke(axes, with: .color(.gray), lineWidth: 1)
            var curve = Path()
            var drawing = false
            for (x, y) in zip(plot.xs, plot.ys) {
                guard y.isFinite, y > minY - 10 * pad, y < maxY + 10 * pad else {
                    drawing = false
                    continue
                }
                if drawing {
                    curve.addLine(to: point(x, y))
                } else {
                    curve.move(to: point(x, y))
                    drawing = true
                }
            }
            context.stroke(curve, with: .color(.accentColor), lineWidth: 2)
            for mark in plot.marks {
                let p = point(mark.x, mark.y)
                context.fill(Path(ellipseIn: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)), with: .color(.orange))
            }
        }
        .frame(height: 110)
        .clipped()
        .accessibilityElement()
        .accessibilityLabel("Graph marking " + plot.marks.map(\.label).joined(separator: ", "))
    }
}

/// The full working for a problem.
struct StepsView: View {
    let solution: MathSolution

    var body: some View {
        List {
            Section("Problem") {
                MathLine(row: solution.problem)
            }
            if !solution.steps.isEmpty {
                Section("Steps") {
                    ForEach(solution.steps) { step in
                        StepRow(step: step)
                    }
                }
            }
            Section("Answer") {
                AnswerCard(solution: solution, showsProblem: false)
            }
        }
    }
}
