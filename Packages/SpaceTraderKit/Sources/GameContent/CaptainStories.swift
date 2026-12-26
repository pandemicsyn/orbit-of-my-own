import Foundation
import GameCore

public extension FreightOffer {
    var premiumDescription: String {
        premiums.map { premium in
            let title = switch premium {
            case .minersRate: "Miners’ rate"
            case .courierRate: "Courier rate"
            case .regular: "Regular customer"
            }
            return "\(title) +\(premium.percent)%"
        }.joined(separator: " · ")
    }
}

public extension CaptainOrigin {
    var keepsake: AssetID { AssetID(rawValue: "captain.memory." + rawValue.lowercased()) }

    var title: String {
        switch self {
        case .beltRat: "Belt Rat"
        case .courier: "Former Courier"
        case .dockworker: "Dockworker"
        case .corporate: "Corporate Expat"
        case .offWatch: "Off Watch"
        case .ownName: "Under My Own Name"
        }
    }

    var trade: String {
        switch self {
        case .offWatch, .ownName: "Independent Trader"
        default: title
        }
    }

    var benefit: String {
        switch self {
        case .beltRat: "10% more base pay on regular freight out of Ceres"
        case .courier: "15% more base pay on regular mail contracts"
        case .dockworker: "20% off builder and utility parts"
        case .corporate: "5% off new Meridian ships"
        case .offWatch: "+400 cr from your service savings"
        case .ownName: "+400 cr from your dock wages"
        }
    }

    var story: String {
        switch self {
        case .beltRat:
            "You grew up counting ice trains by the vibration in your bunk. Half the dispatchers on Ceres still know your voice on an open channel."
        case .courier:
            "For years you flew relay packets between the inner worlds. The dispatch desk still trusts you with the last bag off the train."
        case .dockworker:
            "You’ve fitted cargo racks on every model in the yard. Now the ship is yours, and the crew still charges you the shop rate."
        case .corporate:
            "You spent a decade selling freighters for Meridian. You handed back the office keys, but your old dealer number still works."
        case .offWatch:
            "As a kid on Earth you dreamed of cruising the system. Six passes over the gardens of Venus with the Terran Navy, and never a day ashore. You left, bought a Petrel and pinned that garden postcard above the throttle."
        case .ownName:
            "Your family runs two little freighters. The day you qualified, they offered you a berth. You turned it down, bought a two-seat Pipit with your dock wages and applied for a license of your own."
        }
    }
}

public extension MerchantRegistry {
    /// Starting from an editable, complete draft makes a quick start one tap.
    /// The draft and `randomLicense()` only use `CaptainOrigin.newCareers`.
    func draft() -> CaptainLicense {
        CaptainLicense(name: "Mika Reyes", callsign: "KESTREL", portrait: .f1, home: ceres, origin: .ownName)
    }

    func randomLicense() -> CaptainLicense {
        let given = ["Ari", "Alex", "Morgan", "Kai", "Sam", "Remy", "Robin", "Nico", "Sasha", "Juno", "Dani", "Ezra"]
        let family = ["Reyes", "Li", "Mensah", "Kato", "Nasser", "Singh", "Novak", "Rossi", "Ortiz", "Hart", "Adeyemi", "Park"]
        let radio = ["WREN", "BISCUIT", "VAGABOND", "NIGHTJAR", "SWITCH", "COMET", "SUNDOG", "COPPER", "KITE", "TANGO", "SKIP", "MAGPIE"]
        let origin = CaptainOrigin.newCareers.randomElement() ?? .ownName
        return CaptainLicense(
            name: "\(given.randomElement()!) \(family.randomElement()!)", callsign: radio.randomElement()!,
            portrait: CaptainPortrait.allCases.randomElement() ?? .m1,
            home: origin == .offWatch ? earth : homes.randomElement() ?? ceres, origin: origin
        )
    }
}

public extension CaptainMoment {
    static let firstInvoice: Self = "firstInvoice"
    static let gardens: Self = "gardens"
    static let repaired: Self = "repaired"
    static let vale: Self = "vale"
    static let lastAllotment: Self = "lastAllotment"
    static let finch: Self = "finch"
    static let rook: Self = "rook"
    static let deliveredSpares: Self = "deliveredSpares"
    static let family: Self = "family"
    static let helpedFamily: Self = "helpedFamily"
}

public extension CaptainCommission {
    static let vale: Self = "vale"
    static let finch: Self = "finch"
    static let rook: Self = "rook"
    static let family: Self = "family"
}

extension ShippingNetwork {
    /// A message can unlock a commission. Its completion can earn a later
    /// message, even after the original contract and Wire edition expire.
    var milestones: [StoryMilestone] {
        [
            .init(.firstInvoice, when: .all([.origin(.ownName), .deliveries(1, at: nil)]), contact: .kit,
                  message: .init("Family channel", "Paid in full", "Invoice came through. It’s on the galley wall between the two launch photos.")),
            .init(.gardens, when: .all([.origin(.offWatch), .visited(venus)]),
                  message: .init("Personal log", "A morning on Venus", "Found the terrace from the old postcard. I could watch the orchard gondolas disappear into those clouds all day.")),
            .init(.repaired, when: .repaired(.beltThreeSpares), authorityAt: ceres, contact: .imani,
                  message: .init("Imani Vale", "Belt Three", "Those parts put us ahead of the shutdown schedule, {callsign}. The night shift wants you to know.")),
            .init(.vale, when: .any([.received(.repaired), .deliveries(2, at: ceres)]), authorityAt: ceres, contact: .imani,
                  message: .init("Imani Vale", "First refusal", "The next three water loads out of Ceres are yours if you want them. I can split off six for a packet. The bigger lots are ten or twenty.")),
            .init(.lastAllotment, when: .completed(.vale), authorityAt: ceres, contact: .imani,
                  message: .init("Imani Vale", "Three loads clear", "That’s the last of our reserved water, {callsign}. Arcadia has you down as a regular now.")),
            .init(.finch, when: .any([.delivered(.lunarTugReserve), .delivered(.tugHandover), .deliveries(2, at: earth)]), authorityAt: earth,
                  message: .init("Elara Finch", "A sealed bag for Mars", "{callsign}, I can use a fast ship at Earth-Luna. I’ve set aside six Mail Pods for Director Rook at Arcadia. Look for my express run in Jobs.")),
            .init(.rook, when: .completed(.finch), authorityAt: mars,
                  message: .init("Cassian Rook", "A name I can use", "Finch’s manifests arrived intact. Four machinery crates need a reliable hand from Mars to Ceres. I’ve listed you for priority work.")),
            .init(.deliveredSpares, when: .completed(.rook), authorityAt: mars,
                  message: .init("Cassian Rook", "Receipt confirmed", "Vale called to confirm the delivery. Next time Finch asks me for a captain, I’ll give her your name.")),
            .init(.family, when: .all([.origin(.ownName), .deliveries(2, at: nil)]), contact: .kit,
                  message: .init("Family dispatch", "A buyer asked for you", "We’ve got a buyer asking for you by name. Check Family overflow at the freight desk. What’s your rate, Captain?")),
            .init(.helpedFamily, when: .completed(.family), contact: .kit,
                  message: .init("Family dispatch", "Paid at your rate", "Your ship, your invoice. We’re proud of you, {callsign}. And yes, they asked us for your number again.")),
        ]
    }
}

public extension CaptainRecord {
    func message(_ moment: CaptainMoment, catalog: GameCatalog) -> CaptainMessage {
        let call = license.callsign
        switch moment {
        case .licensed:
            switch license.origin {
            case .offWatch:
                return .init("Old watch · Tamsin", "Off the roster", "Four in the morning. I’m on watch. Bet you’re wide awake anyway. Send me a postcard from the gardens when you get to Venus.")
            case .ownName:
                return .init("Family channel", "From the galley", "Send us a copy of your first paid invoice. Your dad’s already bought a frame. Says it was on sale.")
            case .beltRat:
                return .init("Imani Vale", "On the local rate", "Recognized your voice, \(call). I’ve put you on the miners’ rate. Check the water loads for Mars.")
            case .courier:
                return .init("Dispatch desk", "Back on frequency", "Kept your old bag tag, \(call). Bring a packet to Mercury if you want the Foundry manifests run. The mail rate still stands.")
            case .dockworker:
                return .init("Fitting crew", "Shop rate", "Two paid jobs and they’ll clear your utility slot. Ask for the crew rate when you buy the first rack. We sent your number ahead.")
            case .corporate:
                return .init("Meridian Freight", "Account retained", "Your staff rate is still on file, \(call). Stop by our Mars or Earth-Luna yard when you’re ready for a Mule.")
            }
        case .homecoming:
            let port = catalog.stations[license.home]?.displayName ?? "your home port"
            return .init("Port control", "Home waters", "Welcome home, \(call). First time we’ve seen your own license at \(port).")
        case .postcard:
            return .init("Sent to Tamsin", "Greetings from Venus", "The coffee was terrible. I stayed for a second cup.")
        default:
            // Fills {callsign} and the tokens a personal letter quotes.
            return letter(moment, catalog: catalog)
                ?? .init("Captain’s log", "Archived message", "This message is no longer available.")
        }
    }
}
