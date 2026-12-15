import Foundation
import GameCore

public extension GameContent {
    /// The public example uses the same reviewed format as a guest author.
    static func lastCaravel() throws -> Data { try yardFiling("LastCaravel") }
    static func northlight() throws -> Data { try yardFiling("Northlight") }
    static func meridianClosure() throws -> Data { try yardFiling("MeridianClosure") }

    static let northlightPortrait = try? ContentPin.bundledPortrait(in: northlight())

    private static func yardFiling(_ resource: String) throws -> Data {
        guard let url = Bundle.module.url(forResource: resource, withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try Data(contentsOf: url)
    }
}
