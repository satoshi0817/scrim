import Foundation

/// Fits panels around the active tile on Scrim's 12 × 8 editing grid.
public struct PanelPacking {
    private let grid: PanelGrid
    private let columns = Placement.gridColumns
    private let rows = Placement.gridRows

    public init(screen: CGSize) { grid = PanelGrid(screen: screen) }

    private func cells(_ frame: CGRect) -> CGRect {
        let width = min(CGFloat(columns), max(1, ((frame.width + grid.gap) / grid.step.width).rounded()))
        let height = min(CGFloat(rows), max(1, ((frame.height + grid.gap) / grid.step.height).rounded()))
        return CGRect(x: min(CGFloat(columns)-width, max(0, ((frame.minX-grid.bounds.minX)/grid.step.width).rounded())),
                      y: min(CGFloat(rows)-height, max(0, ((frame.minY-grid.bounds.minY)/grid.step.height).rounded())),
                      width: width, height: height)
    }

    private func frame(_ rect: CGRect) -> CGRect {
        grid.frame(column: Int(rect.minX), row: Int(rect.minY), columns: Int(rect.width), rows: Int(rect.height))
    }

    public func snapped(_ target: CGRect) -> CGRect { frame(cells(target)) }

    public func initial(others: [CGRect]) -> CGRect {
        var best = CGRect.zero
        var cost = CGFloat.infinity
        for row in (0..<rows).reversed() {
            for column in 0..<(columns-1) {
                let candidate = grid.frame(column: column, row: row, columns: 2, rows: 1)
                let overlap = others.reduce(CGFloat.zero) { total, other in
                    let common = candidate.intersection(other)
                    return total + (common.isNull ? 0 : common.width * common.height)
                }
                if overlap == 0 { return candidate }
                if overlap < cost { best = candidate; cost = overlap }
            }
        }
        return best
    }

    public func layout(target: CGRect, others: [CGRect], fixed: [CGRect] = []) -> (target: CGRect, others: [CGRect])? {
        let tile = cells(target)
        let snapped = frame(tile)
        guard !fixed.contains(where: { overlaps($0, snapped) }),
              let result = fit(others.map(cells), around: [tile] + fixed.compactMap(blockedCells)) else { return nil }
        return (snapped, result.map(frame))
    }

    /// Finds room around shared panels without changing any of their frames.
    public func fitLocalPanels(_ frames: [CGRect], around fixed: [CGRect]) -> [CGRect]? {
        let conflicts = frames.map { frame in fixed.contains { overlaps($0, frame) } }
        guard conflicts.contains(true) else { return frames }
        let originals = frames.map(cells)
        return fit(originals, around: fixed.compactMap(blockedCells))?.enumerated().map { index, fitted in
            fitted == originals[index] && !conflicts[index] ? frames[index] : frame(fitted)
        }
    }

    private func overlaps(_ a: CGRect, _ b: CGRect) -> Bool { !a.intersection(b).isEmpty }

    /// A relative shared frame can fall between grid lines on another display.
    private func blockedCells(_ obstacle: CGRect) -> CGRect? {
        var blocked = CGRect.null
        for row in 0..<rows {
            for column in 0..<columns where overlaps(obstacle, grid.frame(column: column, row: row, columns: 1, rows: 1)) {
                blocked = blocked.union(CGRect(x: column, y: row, width: 1, height: 1))
            }
        }
        return blocked.isNull ? nil : blocked
    }

    private func fit(_ originals: [CGRect], around obstacles: [CGRect]) -> [CGRect]? {
        var occupied = Array(repeating: false, count: rows * columns)
        var remaining = occupied.count
        func reserve(_ rect: CGRect) {
            for y in Int(rect.minY)..<Int(rect.maxY) {
                for x in Int(rect.minX)..<Int(rect.maxX) where !occupied[y * columns + x] {
                    occupied[y * columns + x] = true
                    remaining -= 1
                }
            }
        }
        func isFree(_ rect: CGRect) -> Bool {
            for y in Int(rect.minY)..<Int(rect.maxY) {
                let start = y * columns + Int(rect.minX)
                if occupied[start..<(start + Int(rect.width))].contains(true) { return false }
            }
            return true
        }
        obstacles.forEach(reserve)
        guard remaining >= originals.count else { return nil }
        var result = originals
        // Keep unaffected tiles first. Reserve at least one cell for each remaining tile.
        func overlap(_ tile: CGRect) -> CGFloat {
            obstacles.reduce(0) { total, obstacle in
                let overlap = tile.intersection(obstacle)
                return total + (overlap.isNull ? 0 : overlap.width * overlap.height)
            }
        }
        let order = originals.indices.sorted {
            let aa = overlap(originals[$0]), ba = overlap(originals[$1])
            return aa == ba ? $0 < $1 : aa < ba
        }
        for (offset, index) in order.enumerated() {
            let original = originals[index]
            let budget = remaining - (originals.count - offset - 1)
            // An unchanged tile is the unique zero-cost fit if it leaves enough cells for later tiles.
            if Int(original.width * original.height) <= budget && isFree(original) {
                reserve(original)
                continue
            }
            var best: CGRect?
            var bestCost = CGFloat.infinity
            for y in 0..<rows {
                for x in 0..<columns where !occupied[y*columns+x] {
                    var width = min(Int(original.width), columns-x)
                    for h in 1...min(Int(original.height), rows-y) {
                        let rowStart = (y+h-1)*columns+x
                        if let block = (0..<width).first(where: { occupied[rowStart+$0] }) { width = block }
                        let w = min(width, budget/h)
                        if w == 0 { break }
                        let rect = CGRect(x: x, y: y, width: w, height: h)
                        let displacement = abs(rect.midX-original.midX) + abs(rect.midY-original.midY)
                        let cost = original.width*original.height - rect.width*rect.height + displacement * 2
                        if cost < bestCost { bestCost = cost; best = rect }
                    }
                }
            }
            guard let best else { return nil }
            result[index] = best
            reserve(best)
        }
        return result
    }
}
