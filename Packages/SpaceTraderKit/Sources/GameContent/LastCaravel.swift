import Foundation

public extension GameContent {
    /// The public example uses the same reviewed format as a guest author.
    static func lastCaravel() throws -> Data {
        guard let url = Bundle.module.url(forResource: "LastCaravel", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try Data(contentsOf: url)
    }
}
