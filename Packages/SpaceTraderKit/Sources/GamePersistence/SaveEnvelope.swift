import Foundation
import GameCore

/// Stable freight IDs, signed base rates, story progress and hull loadouts.
public struct SaveEnvelope: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 5

    public var schemaVersion: Int
    public var savedAtUnixSeconds: Int64
    public var state: GameState

    public init(
        schemaVersion: Int = SaveEnvelope.currentSchemaVersion,
        savedAtUnixSeconds: Int64,
        state: GameState
    ) {
        self.schemaVersion = schemaVersion
        self.savedAtUnixSeconds = savedAtUnixSeconds
        self.state = state
    }
}
