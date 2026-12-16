import Foundation
import GameCore

public extension GameContent {
    /// The public example uses the same reviewed format as a guest author.
    static func coldChain() throws -> Data { try examplePack("ColdChain") }
    static func lastCaravel() throws -> Data { try examplePack("LastCaravel") }
    static func northlight() throws -> Data { try examplePack("Northlight") }
    static func meridianClosure() throws -> Data { try examplePack("MeridianClosure") }

    static let northlightPortrait = try? ContentPin.bundledPortrait(in: northlight())

    private static func examplePack(_ resource: String) throws -> Data {
        guard let url = Bundle.module.url(forResource: resource, withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try Data(contentsOf: url)
    }
}
