import Foundation

/// The sheet's columns on the photo, worked out from every located answer, so a gutter is known
/// even beside an answer the reader couldn't locate. Normalized like `Box`.
struct SheetColumns {
    /// Every sheet has five columns, and problems are numbered along the rows.
    private static let count = 5

    /// A column runs straight on the photo, but leans if the photo was taken at an angle.
    private struct Line {
        let top, slope: Double

        func x(at y: Double) -> Double { top + slope * y }
    }

    /// Children write in the middle of the box, or line up the digits at its right.
    private struct Column {
        /// Through the middles of the answers.
        let middle: Line
        /// Through their right ends.
        let end: Line
    }

    /// By column, from 0; without the columns that have no located answer. Empty unless the rows
    /// are known to run from left to right: on a sideways photo the free space is elsewhere.
    private let columns: [Int: Column]
    /// How wide the box for an answer is, for a spacing of 1 between the columns.
    private let boxWidth: Double

    init(_ problems: [GradedProblem]) {
        // Measured from printed sheets. The longest ones are shrunk to fit the page.
        boxWidth = problems.count > 45 ? 0.4 : 0.46
        guard Self.isUpright(problems) else {
            columns = [:]
            return
        }
        let boxes = Dictionary(
            grouping: problems.filter { $0.box != nil }, by: { ($0.number - 1) % Self.count }
        ).mapValues { $0.compactMap(\.box) }
        // The lean of a column with a single answer.
        let lean = Self.median(boxes.values.flatMap { Self.slopes($0, \.middle) }) ?? 0
        columns = boxes.mapValues { boxes in
            // Not the average, so a few long, off-center or misplaced answers don't move a line.
            func line(_ x: KeyPath<Box, Double>, share: Double) -> Line {
                let slope = Self.median(Self.slopes(boxes, x)) ?? lean
                let tops = boxes.map { $0[keyPath: x] - slope * $0.height }
                return Line(top: Self.quantile(tops, share) ?? 0, slope: slope)
            }
            return Column(middle: line(\.middle, share: 0.5), end: line(\.x1, share: 0.8))
        }
    }

    /// Whether each row runs from left to right on the photo. False if there is no way to tell.
    private static func isUpright(_ problems: [GradedProblem]) -> Bool {
        let boxes = Dictionary(problems.map { ($0.number, $0.box) }) { first, _ in first }
        let steps = boxes.compactMap { number, box -> (x: Double, y: Double)? in
            guard number % count != 0, let box, let next = boxes[number + 1] ?? nil else {
                return nil
            }
            return (next.middle - box.middle, next.height - box.height)
        }
        guard let right = median(steps.map(\.x)), let down = median(steps.map(\.y)) else {
            return false
        }
        return right > abs(down)
    }

    /// Where the free space right of an answer ends at height `y`: at the next column's print,
    /// or the photo's edge after the last column. nil if too few answers were located to tell.
    func gutterEnd(after number: Int, at y: Double) -> Double? {
        guard !columns.isEmpty else { return nil }
        let column = (number - 1) % Self.count
        guard column < Self.count - 1 else { return 1 }
        guard let own = x(of: column, \.middle, at: y), let next = x(of: column + 1, \.middle, at: y),
            let end = x(of: column + 1, \.end, at: y)
        else { return nil }
        // The print starts where the box does. The answers show either the box's middle or its
        // right end, whichever puts the start further left.
        let box = boxWidth * (next - own)
        return min(next - box / 2, end - box)
    }

    private func x(of column: Int, _ line: KeyPath<Column, Line>, at y: Double) -> Double? {
        if let known = columns[column] { return known[keyPath: line].x(at: y) }
        // Continue the spacing of the two nearest columns.
        let near = columns.sorted { abs($0.key - column) < abs($1.key - column) }.prefix(2)
            .map { (column: $0.key, x: $0.value[keyPath: line].x(at: y)) }
        guard near.count == 2 else { return nil }
        let spacing = (near[1].x - near[0].x) / Double(near[1].column - near[0].column)
        return near[0].x + spacing * Double(column - near[0].column)
    }

    /// Of the lines through every two of the answers.
    private static func slopes(_ boxes: [Box], _ x: KeyPath<Box, Double>) -> [Double] {
        boxes.enumerated().flatMap { index, a in
            boxes[(index + 1)...].filter { $0.height != a.height }.map {
                ($0[keyPath: x] - a[keyPath: x]) / ($0.height - a.height)
            }
        }
    }

    private static func median(_ values: [Double]) -> Double? { quantile(values, 0.5) }

    private static func quantile(_ values: [Double], _ share: Double) -> Double? {
        values.isEmpty ? nil : values.sorted()[Int(Double(values.count) * share)]
    }
}

extension Box {
    fileprivate var middle: Double { (x0 + x1) / 2 }
    /// On the photo, from its top.
    fileprivate var height: Double { (y0 + y1) / 2 }
}
