import CoreGraphics

struct TilingPlan {
    let anchor: CGRect
    let peerFrames: [CGRect]
}

/// Partitions the usable area around the active window, then divides each free
/// rectangle with a weighted binary tree so its assigned windows get equal area.
enum BinarySplitTiler {
    /// Leave a small clearance on both sides of vertical tile boundaries.
    private static let verticalSplitGap: CGFloat = 25 // height of macOS title bar

    static func plan(layout: Layout, in area: CGRect, requestedAnchor: CGRect, peerCount: Int) -> TilingPlan {
        guard peerCount > 0 else { return TilingPlan(anchor: requestedAnchor, peerFrames: []) }

        var anchor = requestedAnchor
        let regions: [CGRect]
        switch layout {
        case .left:
            regions = [rightHalf(of: area)]
        case .right:
            regions = [leftHalf(of: area)]
        case .topLeft:
            if peerCount == 1 {
                anchor = leftHalf(of: area)
                regions = [rightHalf(of: area)]
            } else {
                anchor = topLeftQuarter(of: area)
                regions = [bottomLeftQuarter(of: area), rightHalf(of: area)]
            }
        case .topRight:
            if peerCount == 1 {
                anchor = rightHalf(of: area)
                regions = [leftHalf(of: area)]
            } else {
                anchor = topRightQuarter(of: area)
                regions = [bottomRightQuarter(of: area), leftHalf(of: area)]
            }
        case .bottomLeft:
            if peerCount == 1 {
                anchor = leftHalf(of: area)
                regions = [rightHalf(of: area)]
            } else {
                anchor = bottomLeftQuarter(of: area)
                regions = [topLeftQuarter(of: area), rightHalf(of: area)]
            }
        case .bottomRight:
            if peerCount == 1 {
                anchor = rightHalf(of: area)
                regions = [leftHalf(of: area)]
            } else {
                anchor = bottomRightQuarter(of: area)
                regions = [topRightQuarter(of: area), leftHalf(of: area)]
            }
        }

        let counts = distribute(peerCount, across: regions)
        let peerFrames = zip(regions, counts).flatMap { split($0.0, into: $0.1) }
        return TilingPlan(anchor: anchor, peerFrames: peerFrames)
    }

    /// Partitions the usable area around an arbitrary focused-window frame.
    static func plan(around requestedAnchor: CGRect, in area: CGRect, peerCount: Int) -> TilingPlan {
        guard peerCount > 0 else { return TilingPlan(anchor: requestedAnchor, peerFrames: []) }
        let anchor = requestedAnchor.intersection(area)
        let regions = [
            CGRect(x: area.minX, y: area.minY, width: anchor.minX - area.minX, height: area.height),
            CGRect(x: anchor.maxX, y: area.minY, width: area.maxX - anchor.maxX, height: area.height),
            CGRect(x: anchor.minX, y: area.minY, width: anchor.width, height: anchor.minY - area.minY),
            CGRect(x: anchor.minX, y: anchor.maxY, width: anchor.width, height: area.maxY - anchor.maxY)
        ].filter { $0.width > 0 && $0.height > 0 }
        guard !regions.isEmpty else { return TilingPlan(anchor: anchor, peerFrames: []) }
        let selectedRegions = regions.sorted { $0.width * $0.height > $1.width * $1.height }
            .prefix(peerCount)
        let counts = distribute(peerCount, across: Array(selectedRegions))
        let peerFrames = zip(selectedRegions, counts).flatMap { split($0.0, into: $0.1) }
        return TilingPlan(anchor: anchor, peerFrames: peerFrames)
    }

    /// Returns a target-frame index for each current frame, minimizing total
    /// straight-line movement between their origins.
    static func minimumMovementAssignment(currentFrames: [CGRect], targetFrames: [CGRect]) -> [Int] {
        let count = currentFrames.count
        guard count > 0, count == targetFrames.count else { return [] }

        // Hungarian algorithm. Iteration order and strict comparisons make
        // equal-cost assignments deterministic in input order.
        var rowPotential = Array(repeating: 0.0, count: count + 1)
        var columnPotential = Array(repeating: 0.0, count: count + 1)
        var matchedRow = Array(repeating: 0, count: count + 1)
        var previousColumn = Array(repeating: 0, count: count + 1)

        for row in 1...count {
            matchedRow[0] = row
            var currentColumn = 0
            var minimumReducedCost = Array(repeating: Double.infinity, count: count + 1)
            var used = Array(repeating: false, count: count + 1)

            repeat {
                used[currentColumn] = true
                let currentRow = matchedRow[currentColumn]
                var delta = Double.infinity
                var nextColumn = 0

                for column in 1...count where !used[column] {
                    let dx = Double(currentFrames[currentRow - 1].minX - targetFrames[column - 1].minX)
                    let dy = Double(currentFrames[currentRow - 1].minY - targetFrames[column - 1].minY)
                    let cost = hypot(dx, dy)
                    let reducedCost = cost - rowPotential[currentRow] - columnPotential[column]
                    if reducedCost < minimumReducedCost[column] {
                        minimumReducedCost[column] = reducedCost
                        previousColumn[column] = currentColumn
                    }
                    if minimumReducedCost[column] < delta {
                        delta = minimumReducedCost[column]
                        nextColumn = column
                    }
                }

                for column in 0...count {
                    if used[column] {
                        rowPotential[matchedRow[column]] += delta
                        columnPotential[column] -= delta
                    } else {
                        minimumReducedCost[column] -= delta
                    }
                }
                currentColumn = nextColumn
            } while matchedRow[currentColumn] != 0

            repeat {
                let priorColumn = previousColumn[currentColumn]
                matchedRow[currentColumn] = matchedRow[priorColumn]
                currentColumn = priorColumn
            } while currentColumn != 0
        }

        var assignment = Array(repeating: 0, count: count)
        for column in 1...count {
            assignment[matchedRow[column] - 1] = column - 1
        }
        return assignment
    }

    private static func distribute(_ count: Int, across regions: [CGRect]) -> [Int] {
        let totalArea = regions.reduce(CGFloat.zero) { $0 + $1.width * $1.height }
        let quotas = regions.map { CGFloat(count) * $0.width * $0.height / totalArea }
        var allocations = quotas.map { max(1, Int($0.rounded(.down))) }

        while allocations.reduce(0, +) < count {
            let next = quotas.indices.max { lhs, rhs in
                quotas[lhs] - CGFloat(allocations[lhs]) < quotas[rhs] - CGFloat(allocations[rhs])
            }!
            allocations[next] += 1
        }
        while allocations.reduce(0, +) > count {
            guard let next = quotas.indices.filter({ allocations[$0] > 1 }).min(by: {
                quotas[$0] - CGFloat(allocations[$0]) < quotas[$1] - CGFloat(allocations[$1])
            }) else { break }
            allocations[next] -= 1
        }
        return allocations
    }

    private static func split(_ rect: CGRect, into count: Int) -> [CGRect] {
        guard count > 1 else { return [rect] }
        let firstCount = count / 2
        let secondCount = count - firstCount
        let firstFraction = CGFloat(firstCount) / CGFloat(count)

        if rect.width > rect.height {
            let firstWidth = rect.width * firstFraction
            let first = CGRect(x: rect.minX, y: rect.minY, width: firstWidth, height: rect.height)
            let second = CGRect(x: first.maxX, y: rect.minY, width: rect.maxX - first.maxX, height: rect.height)
            return split(first, into: firstCount) + split(second, into: secondCount)
        } else {
            let firstHeight = rect.height * firstFraction
            let boundary = rect.maxY - firstHeight
            let halfGap = verticalSplitGap / 2
            let first = CGRect(x: rect.minX, y: boundary + halfGap,
                               width: rect.width, height: rect.maxY - boundary - halfGap)
            let second = CGRect(x: rect.minX, y: rect.minY,
                                width: rect.width, height: boundary - halfGap - rect.minY)
            return split(first, into: firstCount) + split(second, into: secondCount)
        }
    }

    private static func leftHalf(of area: CGRect) -> CGRect {
        CGRect(x: area.minX, y: area.minY, width: area.width / 2, height: area.height)
    }

    private static func rightHalf(of area: CGRect) -> CGRect {
        CGRect(x: area.midX, y: area.minY, width: area.width / 2, height: area.height)
    }

    private static func topLeftQuarter(of area: CGRect) -> CGRect {
        CGRect(x: area.minX, y: area.midY + verticalSplitGap / 2,
               width: area.width / 2, height: area.height / 2 - verticalSplitGap / 2)
    }

    private static func topRightQuarter(of area: CGRect) -> CGRect {
        CGRect(x: area.midX, y: area.midY + verticalSplitGap / 2,
               width: area.width / 2, height: area.height / 2 - verticalSplitGap / 2)
    }

    private static func bottomLeftQuarter(of area: CGRect) -> CGRect {
        CGRect(x: area.minX, y: area.minY,
               width: area.width / 2, height: area.height / 2 - verticalSplitGap / 2)
    }

    private static func bottomRightQuarter(of area: CGRect) -> CGRect {
        CGRect(x: area.midX, y: area.minY,
               width: area.width / 2, height: area.height / 2 - verticalSplitGap / 2)
    }
}
