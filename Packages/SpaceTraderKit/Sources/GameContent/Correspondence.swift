import Foundation
import GameCore

/// Someone who writes to the captain more than once. Names and roles are
/// fixed. Nothing here assumes the captain's name, age or gender.
public struct Correspondent: Equatable, Sendable, Identifiable {
    public let id: ContactID
    public let name: String
    public let role: String

    /// Stable art key for each contact, whether or not the image ships yet.
    public var portrait: AssetID { AssetID(rawValue: "character.contact." + id.rawValue) }

    public static let cast: [Correspondent] = [
        .init(id: .dad, name: "Dad", role: "Your father · independent skipper"),
        .init(id: .kit, name: "Kit", role: "Your sister · the family mechanic"),
        .init(id: .rue, name: "Rue Park", role: "Dispatcher · a rival outfit at Ceres"),
        .init(id: .tamsin, name: "Tamsin", role: "Your old watchmate · Terran Navy"),
        .init(id: .del, name: "Del Ibarra", role: "Retired Navy surgeon · Venus"),
        .init(id: .ada, name: "Ada Suri", role: "Commander · Terran Navy"),
        .init(id: .ren, name: "Ren Dlamini", role: "Organizer · Ceres dock crews"),
        .init(id: .luz, name: "Luz Vega", role: "Ice hauler · the Ceres–Mars lane"),
        .init(id: .imani, name: "Imani Vale", role: "Controller · Ceres"),
    ]
}

public extension ContactID {
    static let dad: Self = "dad"
    static let kit: Self = "kit"
    static let rue: Self = "rue"
    static let tamsin: Self = "tamsin"
    static let del: Self = "del"
    static let ada: Self = "ada"
    static let ren: Self = "ren"
    static let luz: Self = "luz"
    static let imani: Self = "imani"

    var correspondent: Correspondent? { Correspondent.cast.first { $0.id == self } }
}

public extension CaptainMoment {
    /// Personal letters. The raw values are save keys; never rename them.
    enum Letter {
        public static let rueBoard: CaptainMoment = "letter.rue.board"
        public static let kitStrike: CaptainMoment = "letter.kit.strike"
        public static let dadDust: CaptainMoment = "letter.dad.dust"
        public static let dadTradeUp: CaptainMoment = "letter.dad.trade-up"
        public static let kitBench: CaptainMoment = "letter.kit.bench"
        public static let kitStays: CaptainMoment = "letter.kit.stays"
        public static let rueRegard: CaptainMoment = "letter.rue.regard"
        public static let dadApproach: CaptainMoment = "letter.dad.approach"
        public static let dadBerth: CaptainMoment = "letter.dad.berth"

        public static let tamsinReply: CaptainMoment = "letter.tamsin.reply"
        public static let adaCountersigned: CaptainMoment = "letter.ada.countersigned"
        public static let tamsinMediator: CaptainMoment = "letter.tamsin.mediator"
        public static let tamsinVenus: CaptainMoment = "letter.tamsin.venus"
        public static let delTerrace: CaptainMoment = "letter.del.terrace"
        public static let tamsinTradeUp: CaptainMoment = "letter.tamsin.trade-up"
        public static let tamsinPapers: CaptainMoment = "letter.tamsin.papers"
        public static let adaBoard: CaptainMoment = "letter.ada.board"
        public static let watchBerth: CaptainMoment = "letter.watch.berth"

        public static let luzLane: CaptainMoment = "letter.luz.lane"
        public static let renHall: CaptainMoment = "letter.ren.hall"
        public static let renStrike: CaptainMoment = "letter.ren.strike"
        public static let imaniBeltThree: CaptainMoment = "letter.imani.belt-three"
        public static let luzMars: CaptainMoment = "letter.luz.mars"
        public static let luzTradeUp: CaptainMoment = "letter.luz.trade-up"
        public static let renRotation: CaptainMoment = "letter.ren.rotation"
        public static let imaniApproach: CaptainMoment = "letter.imani.approach"
        public static let luzBerth: CaptainMoment = "letter.luz.berth"

        public static let strike: CaptainMoment = "letter.general.strike"
        public static let helios: CaptainMoment = "letter.general.helios"
        public static let tradeUp: CaptainMoment = "letter.general.trade-up"
        public static let berth: CaptainMoment = "letter.general.berth"
    }
}

extension ShippingNetwork {
    /// Personal letters between the paid work. They quote facts the captain
    /// lived through, so they read the same years later. None offers a job,
    /// spends money, books a seat or waits for a reply.
    ///
    /// Tokens: {callsign}, {home}, and from the remembered story or hull
    /// named by the condition: {port}, {goods}, {headline}, {lead}, {ship}.
    var letters: [StoryMilestone] {
        typealias L = CaptainMoment.Letter
        let own = StoryCondition.origin(.ownName)
        let watch = StoryCondition.origin(.offWatch)
        let belt = StoryCondition.origin(.beltRat)
        let earlier = StoryCondition.any([.origin(.courier), .origin(.dockworker), .origin(.corporate)])
        let strike = StoryCondition.witnessed([.strike], at: nil)

        let underMyOwnName: [StoryMilestone] = [
            .init(L.rueBoard, when: .all([own, .jobs(3)]), contact: .rue, message: .init(
                "Rue Park", "Another family boat",
                "Three paid jobs and your name is already on my board, bidding against the boats I dispatch. I’ve watched a lot of family kids buy a two-seater and sell it back to the dealer by their second season. You don’t have to like me, {callsign}. Just don’t fly cheaper than your fuel, and don’t make me tell your father I was right.")),
            .init(L.kitStrike, when: .all([own, strike]), contact: .kit, message: .init(
                "Kit", "Stuck in line at {port}",
                "The crane crews at {port} voted to walk out over double shifts, starting {lead} days from today. Dad has the boat in the loading queue there, waiting on {goods} that won’t move once the cranes stop. He says the queue will clear first. It won’t. He also says the crews are right, which is the most he’s agreed with anyone all year. Nobody needs rescuing. I just wanted you to hear it from us before you read it on the Wire.")),
            .init(L.dadDust, when: .all([own, .witnessed([.dust], at: nil)]), contact: .dad, message: .init(
                "Dad", "Dust over Arcadia",
                "Dust season on Mars. The greenhouse crews are sweeping roofs by hand, and Arcadia has opened its canteens to every surface settlement. Kit and I carried a food load in and didn’t haggle over the bid. Kit says we can’t afford to be sentimental. She’s right, and we did it anyway. Some loads you carry because of the people standing in line at the other end.")),
            .init(L.dadTradeUp, when: .all([own, .acquired(.small)]), contact: .dad,
                  variants: [.init(when: .completed(.family), message: .init(
                      "Dad", "Room on the wall",
                      "Kit read me the registry notice: a {ship}, your name on the title. I went to take your first invoice down to make room for the bill of sale and found I couldn’t. The overflow invoice you charged us is in the frame beside it now, at your rate, itemized. So the {ship} goes over the chart table instead, crooked, because Kit hung it. I offered you a berth once. I’m glad you said no."))],
                  message: .init(
                      "Dad", "Room on the wall",
                      "Kit read me the registry notice: a {ship}, your name on the title. I went to take your first invoice down to make room for the bill of sale and found I couldn’t. So the invoice stays where it is, and the {ship} goes over the chart table, crooked, because Kit hung it. I offered you a berth once. I’m glad you said no.")),
            .init(L.kitBench, when: .all([own, .seasons(3), .jobs(12)]), contact: .kit, message: .init(
                "Kit", "Offered a bench",
                "A yard on Mars has offered me a bench. Real tools, a pension and a door that locks. Dad says take it, which means he’s afraid I will. I keep thinking about how you just went: no family berth, no safety line, your own name on the license. I haven’t decided. I wanted to tell somebody who wouldn’t decide for me.")),
            .init(L.kitStays, when: .all([own, .after(L.kitBench, seasons: 3)]), contact: .kit, message: .init(
                "Kit", "Still here",
                "I never took the bench. It turns out I like a boat I can hear. Dad still pretends the yard never asked, and I let him. The old engine has a new knock this year. I named it after you, because it shows up at odd hours and won’t say where it’s been.")),
            .init(L.rueRegard, when: .all([own, .received(L.rueBoard), .jobs(40)]), contact: .rue,
                  variants: [.init(when: .completed(.family), message: .init(
                      "Rue Park", "For the record",
                      "Forty jobs. I had you down for a season. I also remember the overflow load your family handed you instead of me, and I’ve stopped being angry about it, mostly. When a skipper asks me now who flies clean out of Ceres, I give them your name first and mine second. Don’t let it go to your head. I’m still faster on the board."))],
                  message: .init(
                      "Rue Park", "For the record",
                      "Forty jobs. I had you down for a season. When a skipper asks me now who flies clean out of Ceres, I give them your name first and mine second. Don’t let it go to your head. I’m still faster on the board.")),
            .init(L.dadApproach, when: .all([own, .received(L.dadTradeUp), .called(nil, season: 6)]), contact: .dad,
                  message: .init(
                      "Dad", "On the approach board",
                      "Saw your registry come up on the {home} approach board and pretended I wasn’t watching. Kit timed your docking. She says you were a hair slow on the final burn. I told her that’s my side of the family. The first invoice is still on the galley wall. So is the frame for the next one.")),
            .init(L.dadBerth, when: .all([own, .acquired(.large)]), contact: .dad,
                  variants: [.init(when: .completed(.family), message: .init(
                      "Dad", "A bunk, if you have one",
                      "The older boat failed her hull survey. Kit could keep her flying another year, but on a patch over a patch, and I won’t let her. So I’m asking a question I never thought I’d ask. If there’s a bunk aboard that {ship} of yours, I’d like it. Not the bridge. A bunk, a window and somebody else’s name on the invoice. You flew our overflow at your own rate when we needed it. I’m not asking for a rate. I’m asking for a berth."))],
                  message: .init(
                      "Dad", "A bunk, if you have one",
                      "The older boat failed her hull survey. Kit could keep her flying another year, but on a patch over a patch, and I won’t let her. So I’m asking a question I never thought I’d ask. If there’s a bunk aboard that {ship} of yours, I’d like it. Not the bridge. A bunk, a window and somebody else’s name on the invoice. I offered you a berth once. You said no, and you were right. Kit says it’s your turn to say yes.")),
        ]

        let offWatch: [StoryMilestone] = [
            .init(L.tamsinReply, when: .all([watch, .after(.postcard, seasons: 1)]), contact: .tamsin, message: .init(
                "Tamsin", "Re: Greetings from Venus",
                "Your postcard is taped inside my locker door, coffee ring and all. Do you know how long a postcard takes to catch a ship on patrol? Long enough that I’d stopped checking the mail bag. The watch says hello. The new hand on your old console found your gum wrapper in the rail. I told them it’s a tradition.")),
            .init(L.adaCountersigned, when: .all([watch, .jobs(3)]), contact: .ada, message: .init(
                "Cmdr. Ada Suri", "Countersigned",
                "Your discharge came back across my desk for the final countersignature, three paid contracts late, which is about how long the Fleet takes to believe anyone leaves. I signed it. I also read your manifests: passengers on time, cargo intact. Good. Tamsin has asked me twice this month what civilian freight pays. I told her to write to you. Consider yourself warned.")),
            .init(L.tamsinMediator, when: .all([watch, strike]), contact: .tamsin, message: .init(
                "Tamsin", "Moving a mediator to {port}",
                "They’ve handed me a cutter and one passenger: Commander Suri, lent to the port authority at {port} to mediate with the crane crews. The vote was over double shifts. I’ve stood enough double watches to pick a side, and I’m keeping it to myself, which Suri says is the first diplomatic thing I’ve ever done. The walkout starts {lead} days from today. She means to have them talking before then. I’ll write when I know how it went.")),
            .init(L.delTerrace, when: .all([watch, .received(.gardens), .jobs(5)]), contact: .del,
                  variants: [.init(when: .received(.postcard), message: .init(
                      "Del Ibarra", "Two decks below your terrace",
                      "Tamsin passed your postcard around half the old wardroom, so I know you found the terrace. I live two decks below it. Thirty years patching sailors, and now I graft lemons onto stubborn stock and argue with the gondola crews. If you’re ever ashore at Venus again, the coffee on my deck is worse than the terrace and the company is better."))],
                  message: .init(
                      "Del Ibarra", "Two decks below your terrace",
                      "Tamsin tells me you finally went ashore at Venus. I live two decks below that terrace. Thirty years patching sailors, and now I graft lemons onto stubborn stock and argue with the gondola crews. If you’re ever ashore again, the coffee on my deck is worse than the terrace and the company is better.")),
            .init(L.tamsinTradeUp, when: .all([watch, .acquired(.small)]), contact: .tamsin, message: .init(
                "Tamsin", "Fleet notice",
                "Suri read your registry change out at the morning brief like a fleet notice: one {ship}, civilian, no escort required. I clapped. Nobody else did, but I think they wanted to. You’re the first of the old watch to own anything bigger than a sea bag.")),
            .init(L.tamsinPapers, when: .all([watch, .received(L.adaCountersigned), strike, .after(L.tamsinMediator, seasons: 2)]),
                  contact: .tamsin, message: .init(
                "Tamsin", "Papers in",
                "The crews at {port} got their shorter rotation in the end. Suri got a commendation she didn’t want, and I got a long ride home on a cutter to think. I put my papers in. Suri signed them without a speech, which is how I know she minded. A few weeks of handover, and then I’m a civilian with a sea bag and no idea what a civilian does at four in the morning. Don’t answer that. Just tell me the gardens were worth it.")),
            .init(L.tamsinVenus, when: .all([watch, .witnessed([.lift], at: nil)]), contact: .tamsin,
                  variants: [
                      .init(when: .all([.received(L.tamsinPapers), .received(L.delTerrace)]), contact: .del, message: .init(
                          "Del Ibarra", "Preserves on the terrace",
                          "The produce gondolas are tied off above the cloud deck, and the whole terrace is eating preserves. Mercury has it worse. Helios is on its reserves until the next shipment from Earth. I’ve volunteered at the aerostat infirmary, which mostly means telling people that a week of tinned peaches is not a medical emergency. Tamsin came to stay and is fixing my irrigation whether I like it or not. The lemons are fine. The lemons are always fine.")),
                      .init(when: .received(L.tamsinPapers), message: .init(
                          "Tamsin", "Ashore at last",
                          "My first trip as a civilian: a Starliner seat to Venus to see your terrace for myself. The week I arrived, the cloud lift stalled. The produce gondolas are tied off above the deck, and Mercury’s kitchens are on reserves until the next shipment from Earth. So I’m ashore at last, eating preserves and watching the gondolas not move. Worth it. Don’t tell Suri.")),
                  ],
                  message: .init(
                "Tamsin", "Station-keeping over Venus",
                "We’re holding station over Venus while the cloud lift is down. The produce gondolas are tied off above the deck, and Mercury’s kitchens are on reserves until the next shipment from Earth. From the bridge wing I can just make out the terrace on your postcard. I’m not allowed ashore. You would be. Some days that feels like the whole difference between us.")),
            .init(L.adaBoard, when: .all([watch, .after(L.tamsinPapers, seasons: 2), .called(nil, season: 7)]), contact: .ada,
                  message: .init(
                      "Cmdr. Ada Suri", "Still reading the traffic board",
                      "Your registry came through {home} and you didn’t call. I know because I still read the traffic board. It’s an old habit. They’ve given me a desk with a window and a title with too many words in it. Tamsin writes from wherever civilians go. Most of the old watch is ashore now. I’m the last one still on duty, and someone has to be. Call next time.")),
            .init(L.watchBerth, when: .all([watch, .acquired(.large)]), contact: .del,
                  variants: [.init(when: .received(L.tamsinPapers), contact: .tamsin, message: .init(
                      "Tamsin", "Applying",
                      "Civilian life turns out to be a lot of waiting rooms. Your {ship} has more crew bunks than my old cutter. I can stand a watch, clear a scrubber and keep quiet for nine hours at a stretch. If you’re hiring, I’m applying. If you’re not, I’m applying anyway."))],
                  message: .init(
                      "Del Ibarra", "A table you could bolt down",
                      "Tamsin tells me you’re flying a {ship} now. Big enough for a surgery, I’d think. The Freeport clinic on Callisto has gone a long time without a surgeon, and I still have hands that work. I’m not asking you to change course. If the {ship} is ever out that way with a spare cabin, I’d sit in it with my instruments in my lap.")),
        ]

        let beltRat: [StoryMilestone] = [
            .init(L.luzLane, when: .all([belt, .jobs(2)]), contact: .luz, message: .init(
                "Luz Vega", "Your voice on the lane",
                "Luz Vega, ice hauler, Ceres to Mars and back since before you could reach the bunk light. Imani says you’re the one who used to count our trains by the shake in the walls. I always wondered who was keeping score. When the water price drops at Mars, everybody dumps at once and the berths fill. Welcome to the lane, {callsign}.")),
            .init(L.renHall, when: .all([belt, .jobs(4)]), contact: .ren, message: .init(
                "Ren Dlamini", "From the hall",
                "Ren Dlamini, organizer for the Ceres dock crews. The night shift remembers you. We don’t ask independents to join anything. We ask them to know who loads them, and to say so when a board squeezes the crews to make its numbers. You’ll hear from me if it comes to that. I hope you won’t.")),
            .init(L.renStrike, when: .all([belt, strike]), contact: .ren,
                  variants: [.init(when: .witnessed([.strike], at: ceres), message: .init(
                      "Ren Dlamini", "We voted",
                      "We voted, {callsign}. The crane crews at Ceres walk out over double shifts {lead} days from today. Open contracts, spot trades and the Starliners keep moving. New {goods} jobs out of here don’t. I’m not asking you to park your ship. I’m asking you to remember whose hands are on the cranes when the board goes quiet. You used to count our trains through your bunk. Count us now."))],
                  message: .init(
                      "Ren Dlamini", "{headline}",
                      "The crane crews at {port} have voted to walk out over double shifts, starting {lead} days from today. Ceres is still working, but every crew on the Belt knows that rota. The hall is sending what it can spare. Open contracts, spot trades and the Starliners keep moving there. New {goods} jobs won’t. If you’re ever through {port} while the cranes are still, tell them someone out here was listening.")),
            .init(L.imaniBeltThree, when: .all([belt, .witnessed([.conveyor], at: ceres)]), contact: .imani, message: .init(
                "Imani Vale", "Before the Wire",
                "The drive shaft under Belt Three has split. It should hold until the shutdown, and after that the night shift will move ice by cart while the fitters rebuild it. I’ve asked Mars for spares through the Wire. You know these trains better than most captains on my board, so I wanted you to hear it from me first.")),
            .init(L.luzMars, when: .all([belt, .received(L.luzLane), .deliveries(10, at: mars)]), contact: .luz,
                  variants: [.init(when: .completed(.vale), message: .init(
                      "Luz Vega", "Asked about you",
                      "The water clerk at Arcadia asked me whether I knew you. Ten loads into Mars, and every one of Imani’s reserved shares delivered. I said I taught you everything. I taught you nothing. Let me have this one."))],
                  message: .init(
                      "Luz Vega", "Asked about you",
                      "The water clerk at Arcadia asked me whether I knew you. Ten loads into Mars, all on the docket. I said I taught you everything. I taught you nothing. Let me have this one.")),
            .init(L.luzTradeUp, when: .all([belt, .acquired(.small)]), contact: .luz, message: .init(
                "Luz Vega", "Bigger hull, same voice",
                "Saw a {ship} with your registry on the Ceres board and nearly ran my hauler into the tram line. The ice lane lost a good small hauler today. Don’t go quiet on channel just because you’ve got more hold. The dispatchers still know your voice, and so do I.")),
            .init(L.renRotation, when: .all([belt, strike, .after(L.renStrike, seasons: 4)]), contact: .ren, message: .init(
                "Ren Dlamini", "The rotation held",
                "It’s been years since the cranes stopped at {port}. The shorter rotation held. Half the crews who walked out are foremen now, which means I spend my evenings organizing against people I organized with. That’s the job. I kept the notice from the {headline}. Somebody should remember how it started.")),
            .init(L.imaniApproach, when: .all([belt, .received(L.luzLane), .called(ceres, season: 6)]), contact: .imani,
                  variants: [.init(when: .completed(.vale), message: .init(
                      "Imani Vale", "After all this time",
                      "Heard your voice on approach and checked the board twice. You’ve been away from Ceres long enough that the new tram crew asked who you were. I told them, and I told them Arcadia still lists you as a regular for our water. Luz still runs the lane, slower now. The night shift has a new train counter on the wall. They named it after you, which I’m told is an honor and also a joke."))],
                  message: .init(
                      "Imani Vale", "After all this time",
                      "Heard your voice on approach and checked the board twice. You’ve been away from Ceres long enough that the new tram crew asked who you were. I told them. Luz still runs the lane, slower now. The night shift has a new train counter on the wall. They named it after you, which I’m told is an honor and also a joke.")),
            .init(L.luzBerth, when: .all([belt, .acquired(.large)]), contact: .luz, message: .init(
                "Luz Vega", "Room in the bins",
                "My hauler failed her last survey. Twenty-two years on the Ceres–Mars ice run, and they’re cutting her up for plate. Your {ship} carries more than the old ice train put together. I’m not after charity. I’m after a bunk and a shift on the bins, and you’re the only captain I know who still thanks the crane crews.")),
        ]

        // The earlier licenses share these, each in its own familiar voice.
        let dockworker = StoryCondition.origin(.dockworker)
        let corporate = StoryCondition.origin(.corporate)
        let general: [StoryMilestone] = [
            .init(L.strike, when: .all([earlier, strike]), contact: .imani,
                  variants: [.init(when: dockworker, message: .init(
                      "Imani Vale", "Notice from {port}",
                      "Port control at {port} has posted the crane crews’ notice: a walkout over double shifts, {lead} days from today. Open contracts, spot trades and Starliners keep moving. New outbound {goods} jobs won’t post there until the crews return. You’ve worked those shifts, {callsign}. You know why they voted."))],
                  message: .init(
                      "Imani Vale", "Notice from {port}",
                      "Port control at {port} has posted the crane crews’ notice: a walkout over double shifts, {lead} days from today. Open contracts, spot trades and Starliners keep moving. New outbound {goods} jobs won’t post there until the crews return. I’m writing to every captain I’ve worked with. Last time, half of them heard it from a stuck winch.")),
            .init(L.helios, when: .all([earlier, .witnessed([.heat], at: nil)]),
                  variants: [
                      .init(when: dockworker, message: .init(
                          "Fitting crew", "Steam over Helios",
                          "Mercury’s sunward radiators are venting steam, and Helios is feeding drinking water into the cooling loop to keep the foundries open. Half our crew has fitted fins on those radiators. The other half says they told them so. Nobody here is laughing. People drink that water.")),
                      .init(when: corporate, message: .init(
                          "Meridian Freight", "Rationing at Helios",
                          "Our Helios office is on water rationing while the foundries drink from the exchange and the Venus tankers take the sunward berths. The sales floor has gone very quiet. You’d have hated it. We miss you anyway.")),
                  ],
                  message: .init(
                      "Dispatch desk", "Helios is boiling",
                      "Helios is feeding drinking water into its cooling loop while the radiator crews work, and the Venus tankers have the sunward berths. The mail still goes. It just waits behind the water. Our clerk there says the corridors smell like a kettle.")),
            .init(L.tradeUp, when: .all([earlier, .acquired(.small)]),
                  variants: [
                      .init(when: dockworker, message: .init(
                          "Fitting crew", "A {ship}!",
                          "Bring the {ship} by the yard and we’ll tell you everything the builder got wrong. Shop rate, as ever. Congratulations, {callsign}.")),
                      .init(when: corporate, message: .init(
                          "Meridian Freight", "Registry confirmed",
                          "The registry confirms a {ship}. Congratulations, {callsign}. Your old colleagues have opened a pool on what you’ll buy next.")),
                  ],
                  message: .init(
                      "Dispatch desk", "New hull number",
                      "Your {ship} is on the registry, {callsign}. We moved your old bag tag to the new hull number. Habit.")),
            .init(L.berth, when: .all([earlier, .acquired(.large)]),
                  variants: [
                      .init(when: dockworker, message: .init(
                          "Fitting crew", "Room for a toolbox",
                          "A {ship}. Our apprentice wants to know if you need someone to keep her racks honest on the long runs. We told him to ask you himself. He’s too shy, so this is him asking.")),
                      .init(when: corporate, message: .init(
                          "Meridian Freight", "A reference, if you’d give one",
                          "A {ship} is more ship than most of our clients ever fly. Your old assistant is leaving the sales floor for a working deck. If you ever need a purser aboard the {ship}, she asked us to pass on her name, and we’re happy to.")),
                  ],
                  message: .init(
                      "Dispatch desk", "Last bag off the train",
                      "A {ship}, {callsign}. The old packet crews are retiring faster than the mail is. One of them asked whether a ship your size could use a hand who knows how to sort a bag in the dark. We said we’d ask.")),
        ]
        return underMyOwnName + offWatch + beltRat + general
    }
}

public extension CaptainRecord {
    /// Who wrote a received message, if it is someone the captain knows.
    func correspondent(for moment: CaptainMoment, catalog: GameCatalog) -> Correspondent? {
        switch moment {
        case .licensed:
            switch license.origin {
            case .ownName: return ContactID.kit.correspondent
            case .offWatch: return ContactID.tamsin.correspondent
            case .beltRat: return ContactID.imani.correspondent
            default: return nil
            }
        case .postcard: return ContactID.tamsin.correspondent
        default:
            guard let registry = catalog.registry else { return nil }
            return contact(of: moment, in: registry)?.correspondent
        }
    }

    /// Fill the tokens from the license and what this letter remembers.
    internal func letter(_ moment: CaptainMoment, catalog: GameCatalog) -> CaptainMessage? {
        guard let registry = catalog.registry, let beat = registry.milestone(moment) else { return nil }
        let note = beat.message(variant: log.first { $0.id == moment }?.variant)
        let memory = recollection(of: moment, in: registry)
        // People say “Titan” or “Ceres”, not the full exchange name.
        func place(_ port: StationID) -> String? {
            catalog.stations[port].flatMap { $0.displayName.split(separator: " ").first.map(String.init) }
        }
        var tokens = ["callsign": license.callsign, "home": place(license.home) ?? "home"]
        if let event = memory?.event {
            let goods = event.goods.map { (catalog.commodities[$0]?.displayName ?? $0.rawValue).lowercased() }
            tokens["port"] = event.ports.first.flatMap(place) ?? "the port"
            tokens["goods"] = goods.count > 1 ? goods.dropLast().joined(separator: ", ") + " and " + goods.last! : goods.first ?? "cargo"
            tokens["headline"] = event.headline
            let lead = (event.startsAt.elapsedSeconds - event.announcedAt.elapsedSeconds) / CoreLoopCommandHandler.gameDaySeconds
            tokens["lead"] = "\(max(0, lead))"
        }
        if let ship = memory?.ship {
            tokens["ship"] = catalog.hulls[ship.hull]?.displayName ?? "new ship"
        }
        func fill(_ text: String) -> String {
            tokens.reduce(text) { $0.replacingOccurrences(of: "{\($1.key)}", with: $1.value) }
        }
        return .init(fill(note.from), fill(note.subject), fill(note.text))
    }
}
