import Foundation
import GameCore

/// Someone who writes to the captain more than once. Names and roles are
/// fixed. Nothing here assumes the captain's name, age or gender.
public struct Correspondent: Equatable, Sendable, Identifiable {
    public let id: ContactID
    public let name: String
    public let role: String

    /// Stable art key for each contact. Imani already has a portrait as the
    /// Ceres trade authority; everyone else uses their contact sheet entry.
    public var portrait: AssetID {
        id == .imani ? AssetManifest.ceresTradeAuthority : AssetID(rawValue: "character.contact." + id.rawValue)
    }

    public static let cast: [Correspondent] = [
        // Roles match the personal arcs, without fixing anyone's later career.
        .init(id: .dad, name: "Dad", role: "Your father · the family freighters"),
        .init(id: .kit, name: "Kit", role: "Your younger sister · the family freighters"),
        .init(id: .rue, name: "Rue Park", role: "Dispatcher · Park Haulage, Ceres"),
        .init(id: .tamsin, name: "Tamsin", role: "Your old watchmate"),
        .init(id: .del, name: "Del Ibarra", role: "Retired ship’s surgeon · Venus"),
        .init(id: .ada, name: "Ada Suri", role: "Commander · Terran Navy"),
        .init(id: .ren, name: "Ren Dlamini", role: "Organizer · Ceres crane crews"),
        .init(id: .luz, name: "Luz Vega", role: "Ice hauler · Ceres tugs"),
        .init(id: .imani, name: "Imani Vale", role: "Traffic controller · Ceres Mining Station One"),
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
        public static let adaMediator: CaptainMoment = "letter.ada.mediator"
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
                "The crane crews at {port} voted to walk out over double shifts, starting {lead}. There’s family work on a boat in the loading queue there, waiting on {goods} that won’t move once the cranes stop. Dad says the queue will clear first. It won’t. He also says the crews are right, which is the most he’s agreed with anyone all year. Nobody needs rescuing. I just wanted you to hear it from us, not only from the Wire.")),
            .init(L.dadDust, when: .all([own, .witnessed([.dust], at: nil)]), contact: .dad, message: .init(
                "Dad", "Dust over Arcadia",
                "The Wire says dust season is coming to Mars: two transfer windows of poor light over the greenhouses. Arcadia has already opened its canteens to every surface settlement. If anyone in this family has a hold free when the dust comes, the food goes in and nobody haggles over the bid. Kit says we can’t afford to be sentimental. She’s right, and we’ll be sentimental anyway. Some loads you carry because of the people standing in line at the other end.")),
            .init(L.dadTradeUp, when: .all([own, .acquired(.small)]), contact: .dad,
                  variants: [.init("helped-family", when: .completed(.family), message: .init(
                      "Dad", "Room on the wall",
                      "Kit sent me the registry notice: a {ship}, your name on the title. I went to take your first invoice down to make room for the bill of sale and found I couldn’t. The overflow invoice you charged us is in the frame beside it now, at your rate, itemized. So the {ship} goes up on the other side, crooked. Kit says it’s level. Kit is being kind. I offered you a berth once. I’m glad you said no."))],
                  message: .init(
                      "Dad", "Room on the wall",
                      "Kit sent me the registry notice: a {ship}, your name on the title. I went to take your first invoice down to make room for the bill of sale and found I couldn’t. So the invoice stays where it is, and the {ship} goes up beside it, crooked. Kit says it’s level. Kit is being kind. I offered you a berth once. I’m glad you said no.")),
            .init(L.kitBench, when: .all([own, .seasons(3), .jobs(12)]), contact: .kit, message: .init(
                "Kit", "Offered a bench",
                "A yard on Mars has offered me a bench. Real tools, a pension and a door that locks. Dad says take it, which means he’s afraid I will. I keep thinking about how you just went: no family berth, no safety line, your own name on the license. I haven’t decided. I wanted to tell somebody who wouldn’t decide for me.")),
            .init(L.kitStays, when: .all([own, .after(L.kitBench, seasons: 3)]), contact: .kit, message: .init(
                "Kit", "Still here",
                "I never took the bench. I wanted my own name on the work more than I wanted a door that locks. Dad still pretends the yard never asked, and I let him. They send a card every year anyway. I keep the cards in a drawer with the Wire clippings about you. Don’t make it weird.")),
            .init(L.rueRegard, when: .all([own, .received(L.rueBoard), .jobs(40)]), contact: .rue,
                  variants: [.init("helped-family", when: .completed(.family), message: .init(
                      "Rue Park", "For the record",
                      "Forty jobs. I had you down for a season. I also remember the overflow load your family handed you instead of me, and I’ve stopped being angry about it, mostly. When a skipper asks me now who flies clean out of Ceres, I give them your name first and mine second. Don’t let it go to your head. I’m still faster on the board."))],
                  message: .init(
                      "Rue Park", "For the record",
                      "Forty jobs. I had you down for a season. When a skipper asks me now who flies clean out of Ceres, I give them your name first and mine second. Don’t let it go to your head. I’m still faster on the board.")),
            .init(L.dadApproach, when: .all([own, .received(L.dadTradeUp), .called(nil, season: 6)]), contact: .dad,
                  message: .init(
                      "Dad", "On the approach board",
                      "Somebody at {home} sent word that your registry came up on the approach board, and I pretended not to care. Kit pulled your docking from the traffic log. She says you were a hair slow on the final burn. I told her that’s my side of the family. The first invoice is still on the wall. So is the frame for the next one.")),
            .init(L.dadBerth, when: .all([own, .acquired(.large), .after(L.dadTradeUp, seasons: 1)]), contact: .dad,
                  variants: [.init("helped-family", when: .completed(.family), message: .init(
                      "Dad", "A bunk, if you have one",
                      "Your {ship} made the registry, and I read the notice twice. I’ve spent my life finding room aboard for other people’s cargo and other people’s kids. So I’m asking a question I never thought I’d ask. The next time the {ship} has a long run and a spare bunk, I’d like it. Not the bridge. A bunk, a window and somebody else’s name on the invoice. You flew our overflow at your own rate when we needed it. I’m not asking for a rate. I’m asking for a berth."))],
                  message: .init(
                      "Dad", "A bunk, if you have one",
                      "Your {ship} made the registry, and I read the notice twice. I’ve spent my life finding room aboard for other people’s cargo and other people’s kids. So I’m asking a question I never thought I’d ask. The next time the {ship} has a long run and a spare bunk, I’d like it. Not the bridge. A bunk, a window and somebody else’s name on the invoice. I offered you a berth once. You said no, and you were right. Kit says it’s your turn to say yes.")),
        ]

        let offWatch: [StoryMilestone] = [
            .init(L.adaCountersigned, when: .all([watch, .jobs(3)]), contact: .ada, message: .init(
                "Cmdr. Ada Suri", "Countersigned",
                "Your discharge came back across my desk for the final countersignature, three paid contracts late, which is about how long the Fleet takes to believe anyone leaves. I signed it, and I didn’t read your manifests, which took more discipline than you’d think. Tamsin has asked me twice this month what civilian freight pays. I told her to write to you. Consider yourself warned.")),
            .init(L.adaMediator, when: .all([watch, strike]), contact: .ada, message: .init(
                "Cmdr. Ada Suri", "Lent to {port}",
                "The port authority at {port} has borrowed me to sit between it and the crane crews. The vote was over double shifts, and the walkout starts {lead}. I mean to have both sides in one room before then. Open contracts, spot trades and the Starliners keep moving. New {goods} jobs out of {port} won’t. I’ve stood enough double watches to pick a side, and I’m keeping it to myself, which Tamsin will tell you is a first. I’ll write to the old watch when it’s over.")),
            .init(L.delTerrace, when: .all([watch, .received(.gardens), .jobs(5)]), contact: .del,
                  variants: [.init("postcard", when: .received(.postcard), message: .init(
                      "Del Ibarra", "Two decks below your terrace",
                      "Tamsin passed your postcard around half the old wardroom, so I know you found the terrace. My own terrace is two decks below it. Thirty years patching sailors, and now I graft pears onto stubborn stock and argue with the gondola crews. If you’re ever ashore at Venus again, the coffee on my deck is worse than the terrace and the company is better."))],
                  message: .init(
                      "Del Ibarra", "Two decks below your terrace",
                      "Tamsin tells me you finally went ashore at Venus. My own terrace is two decks below that one. Thirty years patching sailors, and now I graft pears onto stubborn stock and argue with the gondola crews. If you’re ever ashore again, the coffee on my deck is worse than the terrace and the company is better.")),
            .init(L.tamsinPapers, when: .all([watch, .received(L.adaCountersigned), strike, .after(L.adaMediator, seasons: 3)]),
                  contact: .tamsin, message: .init(
                "Tamsin", "Four in the morning, again",
                "The crews at {port} got their shorter rotation in the end. Suri got a commendation she didn’t want and keeps in a drawer. I still wake at four in the morning, wherever I happen to be sleeping, and lie there counting the watch we used to stand. I don’t know what that means yet. Don’t answer that. Just tell me the gardens were worth it.")),
            .init(L.tamsinReply, when: .all([watch, .after(.postcard, seasons: 1)]), contact: .tamsin,
                  message: .init(
                "Tamsin", "Re: Greetings from Venus",
                "Your postcard is taped up where I see it every morning, coffee ring and all. It took its time finding me, and then I passed it around the old watch, so everyone has read it and nobody admits it. The old watch says hello. Somebody swears they found your gum wrapper in a console rail. I told them it’s a tradition.")),
            .init(L.tamsinTradeUp, when: .all([watch, .acquired(.small)]), contact: .tamsin,
                  message: .init(
                "Tamsin", "Fleet notice",
                "Suri sent your registry change to the old watch list like a fleet notice: one {ship}, civilian, no escort required. No comment, which for her is a parade. You’re the first of the old watch to own anything bigger than a sea bag. Save me a look at the bridge.")),
            .init(L.tamsinVenus, when: .all([watch, .witnessed([.lift], at: nil)]), contact: .tamsin,
                  variants: [
                      .init("del-ashore", when: .received(L.delTerrace), contact: .del, message: .init(
                          "Del Ibarra", "Preserves on the terrace",
                          "The produce gondolas are grounded above the cloud deck, and the terrace is already counting its preserves. Mercury has it worse. Helios is looking to Earth for its next meal. I’ve volunteered at the aerostat infirmary, which mostly means telling people that a week of tinned peaches is not a medical emergency. Tamsin keeps asking whether I’m eating. I am. Preserves. The pears are fine. The pears are always fine.")),
                  ],
                  message: .init(
                "Tamsin", "The gondolas are still",
                "The Wire says the Venus cloud lift has stalled. The produce gondolas are grounded above the deck, and Mercury is looking to Earth for its next meal. I keep picturing your terrace above all that stillness, and the gardens waiting for their fruit. Go and look at them for me.")),
            .init(L.adaBoard, when: .all([watch, .after(L.tamsinPapers, seasons: 2), .called(nil, season: 7)]), contact: .ada,
                  message: .init(
                      "Cmdr. Ada Suri", "Still reading the traffic board",
                      "Your registry came through {home} and you didn’t call. I know because I still read the traffic board, wherever they post me. It’s an old habit. Most of the old watch has scattered, and the ones who write do it when they remember to. Someone has to mind the board. Call next time.")),
            .init(L.watchBerth, when: .all([watch, .acquired(.large), .after(L.tamsinTradeUp, seasons: 1)]), contact: .del,
                  message: .init(
                      "Del Ibarra", "A table you could bolt down",
                      "Tamsin tells me you’re flying a {ship} now. Big enough for a surgery, I’d think. The Freeport clinic on Callisto has gone a long time without a surgeon, and I still have hands that work. I’m not asking you to change course. If the {ship} is ever out that way with a spare cabin, I’d ride along with my instruments in my lap, hold a week of clinics and come home to my pears.")),
        ]

        let beltRat: [StoryMilestone] = [
            .init(L.luzLane, when: .all([belt, .jobs(2)]), contact: .luz, message: .init(
                "Luz Vega", "Your voice on the lane",
                "Luz Vega, ice hauler, Ceres to Mars and back since before you could reach the bunk light. Imani says you’re the one who used to count our trains by the shake in the walls. I always wondered who was keeping score. When the water price drops at Mars, everybody dumps at once and the berths fill. Welcome to the lane, {callsign}.")),
            .init(L.renHall, when: .all([belt, .jobs(4)]), contact: .ren, message: .init(
                "Ren Dlamini", "From the hall",
                "Ren Dlamini, organizer for the Ceres crane crews. The night shift remembers you. We don’t ask independents to join anything. We ask them to know who loads them, and to say so when a board squeezes the crews to make its numbers. You’ll hear from me if it comes to that. I hope you won’t.")),
            .init(L.renStrike, when: .all([belt, strike]), contact: .ren,
                  variants: [.init("ceres", when: .witnessed([.strike], at: ceres), message: .init(
                      "Ren Dlamini", "We voted",
                      "We voted, {callsign}. The crane crews at Ceres walk out over double shifts {lead}. Open contracts, spot trades and the Starliners keep moving. New {goods} jobs out of here don’t. I’m not asking you to park your ship. I’m asking you to remember whose hands are on the cranes when the board goes quiet. You used to count our trains through your bunk. Count us now."))],
                  message: .init(
                      "Ren Dlamini", "{headline}",
                      "The crane crews at {port} have voted to walk out over double shifts, starting {lead}. Ceres is still working, but every crew on the Belt knows that rota. The hall is sending what it can spare. Open contracts, spot trades and the Starliners keep moving there. New {goods} jobs won’t. If you’re ever through {port} while the cranes are still, tell them someone out here was listening.")),
            .init(L.imaniBeltThree, when: .all([belt, .witnessed([.conveyor], at: ceres)]), contact: .imani, message: .init(
                "Imani Vale", "From my desk",
                "The drive shaft under Belt Three has split. It should hold until the shutdown, and after that the night shift will move ice by cart while the fitters rebuild it. I’ve asked Mars for spares through the Wire. You know these trains better than most captains on my board, so I wanted you to hear it from me as well.")),
            .init(L.luzMars, when: .all([belt, .received(L.luzLane), .deliveries(10, at: mars)]), contact: .luz,
                  variants: [.init("vale-shares", when: .completed(.vale), message: .init(
                      "Luz Vega", "Asked about you",
                      "The water clerk at Arcadia asked me whether I knew you. Ten loads into Mars, and every one of Imani’s reserved shares delivered. I said I taught you everything. I taught you nothing. Let me have this one."))],
                  message: .init(
                      "Luz Vega", "Asked about you",
                      "The water clerk at Arcadia asked me whether I knew you. Ten loads into Mars, all on the docket. I said I taught you everything. I taught you nothing. Let me have this one.")),
            .init(L.luzTradeUp, when: .all([belt, .acquired(.small)]), contact: .luz, message: .init(
                "Luz Vega", "Bigger hull, same voice",
                "Saw a {ship} with your registry on the Ceres board and nearly walked into the tram line. The ice lane lost a good small hauler today. Don’t go quiet on channel just because you’ve got more hold. The dispatchers still know your voice, and so do I.")),
            .init(L.renRotation, when: .all([belt, strike, .after(L.renStrike, seasons: 4)]), contact: .ren, message: .init(
                "Ren Dlamini", "The rotation held",
                "It’s been years since that walkout over double shifts at {port}. The crews won their shorter rotation that time. Some of the crane hands from that walkout run crews of their own now, which means I spend my evenings organizing against people who once organized with us. That’s the job. I kept the notice from the {headline}. Somebody should remember how it started.")),
            .init(L.imaniApproach, when: .all([belt, .received(L.luzLane), .called(ceres, season: 6)]), contact: .imani,
                  variants: [.init("vale-shares", when: .completed(.vale), message: .init(
                      "Imani Vale", "After all this time",
                      "Heard your voice on approach tonight and thought of the first time I put you on the miners’ rate. It’s been years. The new tram crew asked who you were. I told them, and I told them Arcadia still lists you as a regular for our water. Luz still asks after you. The night shift has a new train counter on the wall. They named it after you, which I’m told is an honor and also a joke."))],
                  message: .init(
                      "Imani Vale", "After all this time",
                      "Heard your voice on approach tonight and thought of the first time I put you on the miners’ rate. It’s been years. The new tram crew asked who you were. I told them. Luz still asks after you. The night shift has a new train counter on the wall. They named it after you, which I’m told is an honor and also a joke.")),
            .init(L.luzBerth, when: .all([belt, .acquired(.large), .after(L.luzTradeUp, seasons: 1)]), contact: .luz, message: .init(
                "Luz Vega", "Room in the bins",
                "Your {ship} carries more than the old ice train put together. Twenty-two years on the Ceres–Mars run, and I’ve never once ridden in a hold that size. I’m not after charity or a wage. Next time the {ship} takes a long ice run with a spare bunk, I’d take a shift on the bins for the view. You’re the only captain I know who still thanks the crane crews.")),
        ]

        // The earlier licenses share these, each in its own familiar voice.
        let dockworker = StoryCondition.origin(.dockworker)
        let corporate = StoryCondition.origin(.corporate)
        let general: [StoryMilestone] = [
            .init(L.strike, when: .all([earlier, strike]), contact: .imani,
                  variants: [.init("dockworker", when: dockworker, message: .init(
                      "Imani Vale", "Notice from {port}",
                      "Port control at {port} has posted the crane crews’ notice: a walkout over double shifts, starting {lead}. Open contracts, spot trades and Starliners keep moving. New outbound {goods} jobs won’t post there until the crews return. You’ve worked those shifts, {callsign}. You know why they voted."))],
                  message: .init(
                      "Imani Vale", "Notice from {port}",
                      "Port control at {port} has posted the crane crews’ notice: a walkout over double shifts, starting {lead}. Open contracts, spot trades and Starliners keep moving. New outbound {goods} jobs won’t post there until the crews return. I’m writing to every captain I’ve worked with. Last time, half of them heard it from a stuck winch.")),
            .init(L.helios, when: .all([earlier, .witnessed([.heat], at: nil)]),
                  variants: [
                      .init("dockworker", when: dockworker, message: .init(
                          "Fitting crew", "Steam over Helios",
                          "Mercury’s sunward radiators are venting steam, and Helios is drawing water from the exchange to keep the foundries open. Half our crew has fitted fins on those radiators. The other half says they told them so. Nobody here is laughing. People drink that water.")),
                      .init("corporate", when: corporate, message: .init(
                          "Meridian Freight", "Rationing at Helios",
                          "Our Helios office expects water rationing while the foundries draw from the exchange and the Venus tankers take priority. The sales floor has gone very quiet. You’d have hated it. We miss you anyway.")),
                  ],
                  message: .init(
                      "Dispatch desk", "Helios is boiling",
                      "Helios is venting steam from its sunward radiators and drawing water from the exchange to keep the foundries open. Tankers from Venus have priority. The mail still goes. It just waits behind the water. Our clerk there says the corridors smell like a kettle.")),
            .init(L.tradeUp, when: .all([earlier, .acquired(.small)]),
                  variants: [
                      .init("dockworker", when: dockworker, message: .init(
                          "Fitting crew", "A {ship}!",
                          "Bring the {ship} by the yard and we’ll tell you everything the builder got wrong. Shop rate, as ever. Congratulations, {callsign}.")),
                      .init("corporate", when: corporate, message: .init(
                          "Meridian Freight", "Registry confirmed",
                          "The registry confirms a {ship}. Congratulations, {callsign}. Your old colleagues have opened a pool on what you’ll buy next.")),
                  ],
                  message: .init(
                      "Dispatch desk", "New hull number",
                      "Your {ship} is on the registry, {callsign}. We moved your old bag tag to the new hull number. Habit.")),
            .init(L.berth, when: .all([earlier, .acquired(.large), .after(L.tradeUp, seasons: 1)]),
                  variants: [
                      .init("dockworker", when: dockworker, message: .init(
                          "Fitting crew", "Room for a toolbox",
                          "A {ship}. Our apprentice wants to know if you need someone to keep her racks honest on the long runs. We told him to ask you himself. He’s too shy, so this is him asking.")),
                      .init("corporate", when: corporate, message: .init(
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

    /// Never announce as coming what had already begun when the letter was
    /// sent. This happens only when content adds a letter to a career that
    /// already remembers the story.
    private static func lateNews(_ moment: CaptainMoment, from sender: String, kind: WorldEventKind) -> CaptainMessage {
        switch (moment, kind) {
        case (CaptainMoment.Letter.adaMediator, .strike):
            .init(sender, "Late word from {port}",
                  "The port authority at {port} borrowed me to sit between it and the crane crews, but the walkout over double shifts began {began}, before I could get both sides into one room. {outcome} I’m writing to the old watch late, because some of you fly that way.")
        case (_, .strike):
            .init(sender, "Late word from {port}",
                  "The crane crews at {port} walked out over double shifts {began}. {outcome} This should have reached you sooner. I wanted you to hear it from me as well as from the Wire.")
        default:
            .init(sender, "Late news",
                  "You’ve likely seen it on the Wire already: “{headline}” began {began}. I wanted you to hear it from me too.")
        }
    }

    /// Fill the tokens from the license and what this letter remembers.
    internal func letter(_ moment: CaptainMoment, catalog: GameCatalog) -> CaptainMessage? {
        guard let registry = catalog.registry, let beat = registry.milestone(moment) else { return nil }
        var note = beat.message(variant: log.first { $0.id == moment }?.variant)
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
            // Calendar days from the letter's own date, as the log shows it.
            let sent = log.first { $0.id == moment }?.at ?? event.announcedAt
            func day(_ time: GameTime) -> Int64 { time.elapsedSeconds / CoreLoopCommandHandler.gameDaySeconds }
            if sent < event.startsAt {
                let ahead = day(event.startsAt) - day(sent)
                tokens["lead"] = ahead <= 0 ? "later today" : ahead == 1 ? "tomorrow" : "in \(ahead) days"
            } else {
                // A letter added after the walkout began reports it instead.
                let since = day(sent) - day(event.startsAt)
                tokens["began"] = switch since {
                case ...0: "earlier today"
                case 1: "yesterday"
                case ..<365: "\(since) days ago"
                case ..<730: "over a year ago"
                default: "about \(since / 365) years ago"
                }
                // Older memories lack recoversAt; say only what endsAt proves.
                tokens["outcome"] = if let back = event.recoversAt, sent < back {
                    "The cranes are still stopped."
                } else if sent >= event.recoversAt ?? event.endsAt {
                    "The crews have since won a shorter rotation, and the cranes are moving again."
                } else {
                    "The Wire will say when the cranes move again."
                }
                if note.text.contains("{lead}") { note = Self.lateNews(moment, from: note.from, kind: event.kind) }
            }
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
