import Foundation

enum WindowCyclingResolver {
    static func nextIndex(count: Int, from index: Int, step: Int, isEligible: (Int) -> Bool) -> Int? {
        guard count > 0, (0..<count).contains(index), step == -1 || step == 1 else { return nil }
        var candidate = index
        for _ in 0..<count {
            candidate += step
            if candidate == count { candidate = 0 }
            if candidate < 0 { candidate = count - 1 }
            if isEligible(candidate) { return candidate }
        }
        return nil
    }
}
