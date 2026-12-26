import GameCore

/// The license office offers three lives at Ceres. The default draft, the
/// Randomize key and the office's Sign key all answer to `newCareers`.
///
/// The earlier origins remain valid identities. Signed licenses, saves,
/// replays, fixtures, debug previews and explicit simulations still send
/// `.signLicense` with any `CaptainOrigin` and keep their original benefits.
public extension CaptainOrigin {
    static let newCareers: [CaptainOrigin] = [.ownName, .offWatch, .beltRat]

    var opensNewCareers: Bool { Self.newCareers.contains(self) }

    /// One line under the title on the office card.
    var epithet: String {
        switch self {
        case .ownName: "Two family freighters behind you"
        case .offWatch: "Just out of the Terran Navy"
        case .beltRat: "Raised on the Ceres ice trains"
        case .courier: "Relay packets between the inner worlds"
        case .dockworker: "Every rack in the yard, fitted by hand"
        case .corporate: "A decade on Meridian’s sales floor"
        }
    }

    /// The people this start leaves behind, who will write first.
    var circle: String {
        switch self {
        case .ownName: "Your family"
        case .offWatch: "Tamsin and the old watch"
        case .beltRat: "Imani Vale and the Ceres dispatchers"
        case .courier: "The dispatch desk"
        case .dockworker: "The fitting crew"
        case .corporate: "Meridian Freight"
        }
    }

    /// What those people expect of the captain on day one.
    var promise: String {
        switch self {
        case .ownName:
            "Dad bought a frame for your first paid invoice. The family’s two little boats will be watching how you run yours."
        case .offWatch:
            "Tamsin is still on watch and wants a postcard from the gardens of Venus. The rest of the old watch has civilian plans of its own."
        case .beltRat:
            "Imani Vale puts you on the miners’ rate the moment she hears you. Miners, dock crews and buyers will all want your next shipment."
        case .courier, .dockworker, .corporate:
            benefit
        }
    }

    /// The advantage in a few words, for the card. `benefit` has the terms.
    var edge: String {
        switch self {
        case .ownName: "+400 cr dock wages"
        case .offWatch: "+400 cr service savings"
        case .beltRat: "+10% Ceres freight"
        case .courier: "+15% regular mail"
        case .dockworker: "20% off parts"
        case .corporate: "5% off Meridian hulls"
        }
    }
}

public extension MerchantRegistry {
    /// Normalize a draft from the license office. Rejects origins the office
    /// no longer offers. Off Watch always begins on Earth.
    func newCareer(_ draft: CaptainLicense) throws -> CaptainLicense {
        guard draft.origin.opensNewCareers else {
            throw CommandRejection(reason: .invalidState, message: "Choose Under My Own Name, Off Watch or Belt Rat.")
        }
        var license = draft
        if license.origin == .offWatch { license.home = earth }
        return license
    }

    /// A valid, normalized license for previewing an origin's opening job.
    /// Sign it on a scratch copy of the unsigned state with the command
    /// handler and read `firstDispatch(in:)`, so the quote is the board's own.
    func sampleLicense(for origin: CaptainOrigin) -> CaptainLicense? {
        var license = draft()
        license.origin = origin
        return try? newCareer(license)
    }
}
