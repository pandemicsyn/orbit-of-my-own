import Foundation

/// Seconds elapsed since the authored simulation epoch:
/// 2250-01-01 00:00:00 UTC.
///
/// GameCore never reads the wall clock. Platform code converts real elapsed
/// time into an explicit `advanceTime` command.
public struct GameTime: Codable, Comparable, Hashable, Sendable {
    public static let epochDescription = "2250-01-01T00:00:00Z"
    public static let zero = GameTime(elapsedSeconds: 0)

    public var elapsedSeconds: Int64

    public init(elapsedSeconds: Int64) {
        self.elapsedSeconds = elapsedSeconds
    }

    public static func < (lhs: GameTime, rhs: GameTime) -> Bool {
        lhs.elapsedSeconds < rhs.elapsedSeconds
    }
}

/// "1 hold unit", "3 hold units".
func holdUnits(_ count: Int) -> String { count == 1 ? "1 hold unit" : "\(count) hold units" }
