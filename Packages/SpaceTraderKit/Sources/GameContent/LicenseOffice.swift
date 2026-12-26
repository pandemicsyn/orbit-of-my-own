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
        case .offWatch: "Earth-born, Terran Navy, done"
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
            "They framed a space on the galley wall for your first paid invoice. Their two little boats will be watching how you run yours."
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

public extension FreightPremium {
    /// Lowercase, for use inside a sentence: "with the miners’ rate".
    var rateName: String {
        switch self {
        case .minersRate: "miners’ rate"
        case .courierRate: "courier rate"
        case .regular: "regular customer rate"
        }
    }
}

/// The opening job as the office quotes it. The premium matches the one
/// the freight board applies to the same lane once the license is signed.
public struct LicenseDispatch: Equatable, Sendable {
    public let lane: FreightLane
    public let premium: FreightPremium?

    /// Base pay plus the trade premium on the freight portion.
    public var payment: Int {
        guard let premium else { return lane.payment }
        let freight = lane.payment - (lane.passenger?.fare ?? 0)
        return lane.payment + freight * premium.percent / 100
    }
}

public extension GameCatalog {
    func openingDispatch(for origin: CaptainOrigin) -> LicenseDispatch? {
        guard let registry, let start = starts[origin],
              let lane = freightLanes.first(where: { $0.id == start.dispatch }) else { return nil }
        // Mirrors the trade rule in `GameState.premiums(for:)`. At signing no
        // destination has two deliveries yet and the opening season carries no
        // market adjustment, so the trade premium is the whole difference.
        // LicenseOfficeTests compares this quote with the posted offer.
        let premium: FreightPremium? = switch origin {
        case .beltRat where lane.origin == registry.ceres: .minersRate
        case .courier where lane.commodity == registry.mail: .courierRate
        default: nil
        }
        return LicenseDispatch(lane: lane, premium: premium)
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
}
