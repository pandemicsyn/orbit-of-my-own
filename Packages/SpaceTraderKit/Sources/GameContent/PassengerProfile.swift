import GameCore

/// The numeric ID travels with an existing booking, even in an old receipt.
/// Keep it with this person when the artwork or the order of the list changes.
/// Bios are authoring context and never part of a signed fare or a save.
public struct PassengerProfile: Identifiable, Sendable {
    public let id: Int
    public let art: AssetID
    public let name: String
    public let role: String
    public let bio: String

    private init(_ id: Int, _ key: String, _ name: String, _ role: String, _ bio: String) {
        self.id = id
        art = AssetID(rawValue: "character.passenger." + key)
        self.name = name
        self.role = role
        self.bio = bio
    }

    static let joIbarra = Self(0, "jo-ibarra", "Jo Ibarra", "Pump engineer",
        "Jo learned to hear a failing pump through a spanner. She still checks every berth by ear.")

    static let laleOkafor = Self(1, "lale-okafor", "Lale Okafor", "Orchard keeper",
        "Lale raised the first pear tree on her deck. Every spring she sends the first blossom to her sister.")

    static let tessLin = Self(2, "tess-lin", "Tess Lin", "Relief captain",
        "Tess takes the watches other captains miss. She knows her own packet by the flicker of its green running light.")

    static let julesOrtiz = Self(3, "jules-ortiz", "Jules Ortiz", "Tug pilot",
        "Jules called out clearances from the stern of his mother’s tug. Today the harbor hands him his own set of keys.")

    static let soraNadir = Self(4, "sora-nadir", "Sora Nadir", "Cellist",
        "Sora tunes her cello in the stairwell before a show. The echo reminds her of the halls under Luna.")

    static let miraSen = Self(5, "mira-sen", "Mira Sen", "Atmospheric scientist",
        "Mira spent twelve years mapping the clouds below her aerostat. She still gasps when a ship cuts a path through them.")

    static let devPark = Self(6, "dev-park", "Dev Park", "Optics fitter",
        "Dev ground his first lens from a scratched porthole. It still hangs above his bench at Helios.")

    static let ariBell = Self(7, "ari-bell", "Ari Bell", "Ice cutter",
        "Ari can sleep through the ice saws. On the way home he stays awake to hear the first ore train.")

    static let inesBatra = Self(8, "ines-batra", "Inés Batra", "Lift mechanic",
        "Inés raced her sister up the service ladders as a kid. Now she keeps the cloud deck lifts running.")

    static let rafiHaddad = Self(9, "rafi-haddad", "Rafi Haddad", "Night baker",
        "Rafi learned to bake on a foundry shift. He sets aside the heel of every loaf for the last worker through the door.")

    static let kofiMensah = Self(10, "kofi-mensah", "Kofi Mensah", "Rail electrician",
        "Kofi marks dead circuits along the ore line with yellow chalk. His little boy checks his ears for it after work.")

    static let nellWard = Self(11, "nell-ward", "Nell Ward", "Postmistress",
        "After thirty years tracing lost mail, Nell has one satchel left from the town where she grew up.")

    static let ivoNovak = Self(12, "ivo-novak", "Ivo Novak", "Ore assayer",
        "Ivo grades ore by the tonne. The first stone his dad brought back from Callisto still rides in his pocket.")

    static let emilVoss = Self(13, "emil-voss", "Emil Voss", "Field recordist",
        "Emil records the sound of docks before they close. He gives a copy to everyone who worked the last shift.")

    public static let all: [Self] = [
        .joIbarra, .laleOkafor, .tessLin, .julesOrtiz,
        .soraNadir, .miraSen, .devPark, .ariBell,
        .inesBatra, .rafiHaddad, .kofiMensah,
        .nellWard, .ivoNovak, .emilVoss
    ]
}

extension CabinBooking {
    init(_ traveler: PassengerProfile, fare: Int, request: String, arrival: String) {
        self.init(traveler.name, role: traveler.role, fare: fare, portrait: traveler.id,
                  request: request, arrival: arrival)
    }

    public var profile: PassengerProfile? {
        guard let portrait else { return nil }
        return PassengerProfile.all.first { $0.id == portrait }
    }
}
