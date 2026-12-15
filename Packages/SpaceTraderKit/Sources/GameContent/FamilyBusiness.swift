import Foundation

public extension GameContent {
    /// A playable, optional example. It goes through ordinary import and
    /// captain review, including in careers that predate correspondence.
    static func familyBusiness() throws -> Data {
        guard let url = Bundle.module.url(forResource: "FamilyBusiness", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try Data(contentsOf: url)
    }
}
