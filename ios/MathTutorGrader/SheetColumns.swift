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

    /// By column, from 0; without the columns that have no located answer.
    private let lines: [Int: Line]

    init(_ problems: [GradedProblem]) {
        let centers = problems.compactMap { problem in
            problem.box.map {
                (column: (problem.number - 1) % Self.count, x: ($0.x0 + $0.x1) / 2,
                 y: ($0.y0 + $0.y1) / 2)
            }
        }
        // Medians, so a few long, off-center or misplaced answers don't move a column.
        lines = Dictionary(grouping: centers) { $0.column }.mapValues { points in
            let slopes = points.enumerated().flatMap { index, a in
                points[(index + 1)...].filter { $0.y != a.y }.map { ($0.x - a.x) / ($0.y - a.y) }
            }
            let slope = Self.median(slopes) ?? 0
            return Line(top: Self.median(points.map { $0.x - slope * $0.y }) ?? 0, slope: slope)
        }
    }

    /// Where the free space right of an answer ends at height `y`: at the next column's print,
    /// or the photo's edge after the last column. nil if too few answers were located to tell.
    func gutterEnd(after number: Int, at y: Double) -> Double? {
        let column = (number - 1) % Self.count
        guard column < Self.count - 1 else { return 1 }
        guard let own = center(of: column, at: y), let next = center(of: column + 1, at: y)
        else { return nil }
        // Print and answer boxes reach 22% of the spacing to either side of a column's center.
        return next - (next - own) * 0.22
    }

    private func center(of column: Int, at y: Double) -> Double? {
        if let line = lines[column] { return line.x(at: y) }
        // Continue the spacing of the two nearest columns.
        let near = lines.sorted { abs($0.key - column) < abs($1.key - column) }.prefix(2)
        guard let a = near.first, let b = near.last, a.key != b.key else { return nil }
        let spacing = (b.value.x(at: y) - a.value.x(at: y)) / Double(b.key - a.key)
        return a.value.x(at: y) + spacing * Double(column - a.key)
    }

    private static func median(_ values: [Double]) -> Double? {
        values.isEmpty ? nil : values.sorted()[values.count / 2]
    }
}
