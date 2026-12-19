import Testing
@testable import GitCockpitCore

@Suite("Keyboard navigation")
struct GridNavigationTests {
    // Two sections: [1 2 3 | 4 5] with three columns, then [6 7].
    private let sections = [[1, 2, 3, 4, 5], [6, 7]]

    @Test("Grid: arrows move through rows and sections, keeping the column")
    func grid() {
        func target(_ direction: GridNavigation.Direction, _ from: Int?) -> Int? {
            GridNavigation.target(direction, from: from, sections: sections, columns: 3)
        }
        #expect(target(.down, nil) == 1)
        #expect(target(.right, 3) == 4)
        #expect(target(.left, 1) == nil)
        #expect(target(.down, 3) == 5)  // the shorter row: last item
        #expect(target(.down, 5) == 7)  // into the next section
        #expect(target(.up, 6) == 4)
        #expect(target(.down, 7) == nil)
        #expect(target(.right, 7) == nil)
        #expect(GridNavigation.target(.down, from: 1, sections: sections, columns: 0) == 2)
    }

    @Test("Board: up/down in a column, left/right skip empty columns")
    func board() {
        let columns = [[1, 2, 3], [], [4], [5, 6]]
        func target(_ direction: GridNavigation.Direction, _ from: Int?) -> Int? {
            GridNavigation.target(direction, from: from, columns: columns)
        }
        #expect(target(.right, nil) == 1)
        #expect(target(.down, 1) == 2)
        #expect(target(.up, 1) == nil)
        #expect(target(.right, 3) == 4)  // skips the empty column, clamps the row
        #expect(target(.right, 4) == 5)
        #expect(target(.left, 6) == 4)
        #expect(target(.right, 6) == nil)
        #expect(target(.down, 99) == 1)  // a vanished selection starts over
    }
}
