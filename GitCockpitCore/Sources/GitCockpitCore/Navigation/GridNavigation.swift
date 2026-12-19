//
//  GridNavigation.swift
//  GitCockpitCore
//
//  Arrow key movement through the repository grid and the kanban board, kept apart from the views
//  so it can be tested.
//

public enum GridNavigation {
    public enum Direction: Sendable {
        // swiftlint:disable:next identifier_name
        case up, down, left, right
    }

    /// Next item in a grid of sections that wrap after `columns` items. Every section starts a new row:
    /// left/right step through all items in order, up/down move a row and keep the column where possible.
    /// Without a selection any direction starts at the first item; at an edge the result is nil.
    public static func target<ID: Equatable>(
        _ direction: Direction, from selection: ID?, sections: [[ID]], columns: Int
    ) -> ID? {
        let columns = max(1, columns)
        let rows = sections.flatMap { items in
            stride(from: 0, to: items.count, by: columns).map { Array(items[$0 ..< min($0 + columns, items.count)]) }
        }
        let flat = rows.flatMap(\.self)
        guard let selection, let index = flat.firstIndex(of: selection) else { return flat.first }

        var start = 0
        var row = 0
        while start + rows[row].count <= index {
            start += rows[row].count
            row += 1
        }
        let column = index - start

        switch direction {
        case .left: return index > 0 ? flat[index - 1] : nil
        case .right: return index + 1 < flat.count ? flat[index + 1] : nil
        case .up: return row > 0 ? rows[row - 1][min(column, rows[row - 1].count - 1)] : nil
        case .down: return row + 1 < rows.count ? rows[row + 1][min(column, rows[row + 1].count - 1)] : nil
        }
    }

    /// Next card on a board: up/down inside the column, left/right to the nearest column that has cards,
    /// at the same height where possible. Without a selection it starts at the first card.
    public static func target<ID: Equatable>(_ direction: Direction, from selection: ID?, columns: [[ID]]) -> ID? {
        guard let selection,
              let column = columns.firstIndex(where: { $0.contains(selection) }),
              let row = columns[column].firstIndex(of: selection)
        else { return columns.first { !$0.isEmpty }?.first }

        switch direction {
        case .up:
            return row > 0 ? columns[column][row - 1] : nil
        case .down:
            return row + 1 < columns[column].count ? columns[column][row + 1] : nil
        case .left, .right:
            let step = direction == .left ? -1 : 1
            var next = column + step
            while columns.indices.contains(next) {
                if !columns[next].isEmpty { return columns[next][min(row, columns[next].count - 1)] }
                next += step
            }
            return nil
        }
    }
}
