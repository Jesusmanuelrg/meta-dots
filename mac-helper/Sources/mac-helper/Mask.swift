/// One flag per pixel, row by row.
struct Mask {
    let width: Int
    private(set) var cells: [Bool]

    init(width: Int, cells: [Bool]) {
        self.width = width
        self.cells = cells
    }

    init(width: Int, height: Int, where isSet: (Int) -> Bool) {
        self.init(width: width, cells: (0..<width * height).map(isSet))
    }

    var height: Int { cells.count / width }
    var count: Int { cells.reduce(0) { $0 + ($1 ? 1 : 0) } }
    var indices: [Int] { cells.indices.filter { cells[$0] } }
    var inverted: Mask { Mask(width: width, cells: cells.map { !$0 }) }

    subscript(at: Int) -> Bool { cells[at] }

    private mutating func take(from starts: [Int]) -> [Int] {
        var taken: [Int] = [], stack = starts
        while let at = stack.popLast() {
            guard cells[at] else { continue }
            cells[at] = false
            taken.append(at)
            Mask.eachNeighbour(of: at, width, cells.count) { stack.append($0) }
        }
        return taken
    }

    func parts() -> [[Int]] {
        var left = self
        return cells.indices.compactMap { left.cells[$0] ? left.take(from: [$0]) : nil }
    }

    func reachedFromBorder() -> Mask {
        var left = self
        let border = cells.indices.filter { $0 < width || $0 >= cells.count - width || $0 % width == 0 || $0 % width == width - 1 }
        _ = left.take(from: border)
        return Mask(width: width, cells: zip(cells, left.cells).map { $0 && !$1 })
    }

    func grown(by steps: Int) -> Mask {
        (0..<steps).reduce(self) { now, _ in
            var next = now
            for at in now.cells.indices where now.cells[at] {
                Mask.eachNeighbour(of: at, width, now.cells.count) { next.cells[$0] = true }
            }
            return next
        }
    }

    func shrunk(by steps: Int) -> Mask {
        inverted.grown(by: steps).inverted
    }

    static func eachNeighbour(of at: Int, _ width: Int, _ count: Int, _ visit: (Int) -> Void) {
        if at % width > 0 { visit(at - 1) }
        if at % width < width - 1 { visit(at + 1) }
        if at >= width { visit(at - width) }
        if at + width < count { visit(at + width) }
    }
}
