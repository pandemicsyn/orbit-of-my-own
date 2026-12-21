import Foundation
import GameCore
import Observation
import OrbitalMechanics

/// These surfaces can appear without the captain touching a control. Only a
/// live signature, trade or manual departure can start their transmissions.
enum GuideTrigger: Equatable {
    case dispatch
    case flight(JourneyID)
}

/// Preferences belong to this license on this installation. A captain
/// restored without a guide record never opted in. Only signing a new
/// license opts in by default. Temporary captains have no defaults suite.
@MainActor @Observable
final class PortGuide {
    private let key: String
    private var defaults: UserDefaults?
    private var preference: Bool?
    private var seen: Set<String>
    private(set) var voyage: VoyageProgress?
    private var source: UUID?
    private(set) var current: GuideTopic?
    private(set) var replay = 0
    private(set) var live: GuideTrigger?
    var automaticVoice = true { didSet { save() } }
    var subtitles = true { didSet { save() } }

    private static func key(for captain: UUID?) -> String {
        "spaceTrader.portGuide.v1" + (captain.map { "." + $0.uuidString } ?? "")
    }

    static func forget(captain: UUID?, in defaults: UserDefaults?) {
        defaults?.removeObject(forKey: key(for: captain))
    }

    func retire() {
        suspend()
        defaults = nil
    }

    init(defaults: UserDefaults? = nil, captain: UUID? = nil) {
        key = Self.key(for: captain)
        self.defaults = defaults
        let record = defaults?.dictionary(forKey: key)
        preference = record?["enabled"] as? Bool
        automaticVoice = record?["voice"] as? Bool ?? true
        subtitles = record?["subtitles"] as? Bool ?? true
        voyage = (record?["voyage"] as? String).flatMap(VoyageProgress.init)
        seen = Set(record?["seen"] as? [String] ?? [])
    }

    var enabled: Bool { preference == true }
    var offerOnSigning: Bool { preference ?? true }

    func setEnabled(_ enabled: Bool) {
        preference = enabled
        current = nil
        save()
    }

    func restart(at trigger: GuideTrigger = .dispatch) {
        seen.removeAll()
        voyage = trigger == .dispatch ? .offered : .underway
        live = trigger
        setEnabled(true)
        replay += 1
    }

    /// Clock ticks and offline reconciliation never start a conversation.
    func playerActed(_ result: CommandResult) {
        guard case .accepted(let receipt) = result else { return }
        switch receipt {
        case .licenseSigned:
            voyage = .offered
            setEnabled(preference ?? true)
            live = .dispatch
        case .bought, .sold:
            live = .dispatch
        case .departed(let journey, _, _, _, _):
            live = .flight(journey)
            if voyage == .offered || voyage == .reviewed { advance(to: .underway) }
            else if voyage == .readReceipt || voyage == .underway { finishVoyage() }
        default: break
        }
    }

    private func advance(to progress: VoyageProgress) {
        voyage = progress
        save()
    }

    func reviewedDispatch() {
        guard enabled, voyage == .offered else { return }
        advance(to: .reviewed)
    }

    func readReceipt() {
        guard enabled, voyage == .underway else { return }
        advance(to: .readReceipt)
    }

    func finishVoyage() {
        guard voyage != nil, voyage != .finished else { return }
        advance(to: .finished)
    }

    func suspend() {
        live = nil
        current = nil
    }

    /// Record delivery, not just dismissal. Revisiting a desk, opening a
    /// second window or relaunching must not repeat an ignored transmission.
    func offer(_ topic: GuideTopic, from id: UUID, automatic: GuideTrigger? = nil) {
        guard enabled, automatic == nil || automatic == live, seen.insert(topic.rawValue).inserted else { return }
        current = topic
        source = id
        save()
    }

    // Keep playback and hint delivery independent. A muted device, a
    // fast dismissal or a busy radio must never spend a first listen.
    func canIntroduce(_ lesson: GuideLesson, requiring trigger: GuideTrigger? = nil) -> Bool {
        enabled && automaticVoice && (trigger == nil || trigger == live) && !seen.contains(lesson.clipID)
    }

    func heard(_ lesson: GuideLesson) {
        if seen.insert(lesson.clipID).inserted { save() }
    }

    func dismiss(from id: UUID) {
        if source == id { current = nil }
    }

    func showing(_ topic: GuideTopic, from id: UUID) -> Bool {
        current == topic && source == id
    }

    private func save() {
        var record: [String: Any] = ["enabled": enabled, "seen": seen.sorted()]
        record["voice"] = automaticVoice
        record["subtitles"] = subtitles
        record["voyage"] = voyage?.rawValue
        defaults?.set(record, forKey: key)
    }
}

/// Stable topic IDs also index the always-available captain's handbook.
enum GuideTopic: String, CaseIterable {
    case dispatch, spare, load, plan, margin, reserve, time, arrival, refit, route, limit, wire

    var title: String {
        switch self {
        case .dispatch: "Your first job"
        case .wire: "System Wire"
        case .spare: "Make room"
        case .load: "Load the job"
        case .plan: "Check the contract"
        case .margin: "Trading margin"
        case .reserve: "Fuel reserve"
        case .time: "Flight time"
        case .arrival: "Read the receipt"
        case .refit: "Refit the ship"
        case .route: "Schedule a route"
        case .limit: "Set a limit buy"
        }
    }

    var symbol: String {
        switch self {
        case .dispatch: "person.text.rectangle"
        case .wire: "antenna.radiowaves.left.and.right"
        case .spare: "shippingbox"
        case .load: "shippingbox.and.arrow.backward"
        case .plan: "doc.text"
        case .margin: "chart.line.uptrend.xyaxis"
        case .reserve: "fuelpump"
        case .time: "forward"
        case .arrival: "receipt"
        case .refit: "wrench.and.screwdriver"
        case .route: "calendar.badge.clock"
        case .limit: "bell.badge"
        }
    }

    var briefing: String {
        switch self {
        case .dispatch:
            "At Ceres, review the first job from Port Control or find other work in Jobs. Check what the buyer pays, what you need to load and when it’s due. Looking costs nothing."
        case .wire:
            "Open the Wire to check disruptions, shortages and new work. A higher bid can disappear before you land. Check the dates and your fuel cost before changing course."
        case .spare:
            "Cargo uses different amounts of space. Count the units needed for the missing goods. Keep spare machinery if the delivery fits, or review a sale in Ship → Cargo."
        case .load:
            "Buying cargo fills your hold immediately. The job stays unsigned until departure. Extra cargo travels at your risk and may fetch a different price when you land."
        case .plan:
            "Compare burns before you fly. Check the signing cutoff and the time left at arrival. A faster burn can earn a bonus, but it also burns more fuel. Fly now signs the job and commits the flight."
        case .margin:
            "Compare the buyer’s bid with what you paid for the lot. Prices change with each unit. Open Buyers to estimate net for selling that good alone after its cost and fuel; other cargo stays aboard. Spot bids can move in flight."
        case .reserve:
            "Reserve is the fuel left at landing. Flying buys the fuel a leg needs; with no reserve set, you land with an empty tank. Set a reserve on the stop, or use Fuel at the dock, to buy extra for the next leg. Propellant Cells are cargo and won’t refill your tank."
        case .time:
            "Change speed in flight to reach the next port sooner. Away from the game, travel runs at ×1. Pause freezes the clock even while you’re away."
        case .arrival:
            "Ledger → Arrival shows what cleared. Trip net deducts the cost of cleared goods, fuel burned and fees. Keep all lets you compare onward loads without selling. Receipt lists the charges."
        case .refit:
            "In Hangar → Refit, preview a part and check a loaded route before paying. A rack trades tank space for cargo. A tank does the reverse. Utility unlocks after \(UtilityFitting.requiredJobs) deliveries or passenger flights. Buying your first ship takes \(GameState.firstPurchaseTrips) paid trips."
        case .route:
            "A plan holds up to \(VoyageItinerary.maximumStops) stops. Approve the next leg, several stops or the whole route as orders in Flight or Orders. Each stop’s cap covers cargo and fuel, including the reserve you keep at landing. Check the departure time and each stop’s cargo choice (Keep all, Sell chosen or Sell all free) and its floor. Approved orders can spend when due, even while you’re away. Choose whether to stop, retry or fly an approved backup. After an interruption the ship stays docked and the world clock continues."
        case .limit:
            "An alert only reports a price. An approved limit buy can spend while you’re away. Every unit must fit the ceiling and the whole order must fit the cap. A fill or expiry pauses time."
        }
    }
}

/// A hint reads the quote already on screen. It never holds a command,
/// writes a ticket, advances the clock or calculates an independent forecast.
struct PortHint: Equatable {
    let topic: GuideTopic
    let text: String

    init(_ topic: GuideTopic, _ text: String) {
        self.topic = topic
        self.text = text
    }

    static func cargo(_ job: JobPreview, catalog: GameCatalog) -> Self? {
        guard job.loadingIssue == nil, let plan = job.best else { return nil }
        if let order = job.purchase {
            let aboard = job.offer.quantity - order.quantity
            let cargo = catalog.good(order.commodity).lowercased()
            return Self(.load, "\(aboard) \(cargo) aboard. Buy the missing \(order.quantity) for \(order.total.credits). Extras need a spot buyer.")
        }
        let destination = catalog.portName(plan.destination)
        return Self(.plan, "Cargo ready for \(destination). Compare burns for free. You sign the job when you depart.")
    }

    static func margin(_ order: OrderQuote, ship: ShipState) -> Self {
        if order.side == .sell {
            guard let basis = try? ship.basis(of: order.commodity, quantity: order.quantity) else {
                return Self(.margin, "Compare the \(order.total.credits) bid with what you paid for this lot. Allow for fuel before counting your profit.")
            }
            return Self(.margin, "That lot cost \(basis.cost.credits). A sale at \(order.total.credits) gives \((order.total - basis.cost).netText) before fuel. The oldest goods sell first.")
        }
        return Self(.margin, "This load costs \(order.total.credits). Your margin is the sale price less that cost. Allow for fuel too. Check Buyers for estimates.")
    }

    static func reserve(_ quote: TransferQuote, fuel: Int) -> Self? {
        let burn = quote.burnProfile.rawValue.capitalized
        switch quote.feasibility {
        case .invalidRequest:
            return nil
        case .exceedsTankCapacity:
            return Self(.reserve, "\(burn) needs \(quote.fuelRequired) fuel, more than a full tank. Try another burn or a later window.")
        case .insufficientCurrentFuel:
            return Self(.reserve, "\(burn) needs \(quote.fuelRequired - fuel) more fuel. A minimum top-up leaves zero reserve. Buy extra at the port pump for the next leg.")
        case .feasible:
            return Self(.reserve, "\(burn) uses \(quote.fuelRequired) fuel. You’ll land with \(quote.projectedArrivalFuel) in reserve. Keep cash for the next fill.")
        }
    }

    /// The plan's own leg: what it burns, what flying it buys first and
    /// what is left at landing, from the engine's quote.
    static func reserve(_ leg: PlanLeg) -> Self? {
        guard leg.flies, let burned = leg.fuelUsed, let landing = leg.arrivalFuel else { return nil }
        let burn = leg.burn?.rawValue.capitalized ?? "This burn"
        let buys = leg.fuelCost > 0 ? " Flying it buys the fuel it needs first, \(leg.fuelCost.credits)." : ""
        let after = landing == 0
            ? "You land with an empty tank. Set a reserve on the stop to buy extra for the next leg."
            : "You land with \(landing) in reserve. Keep cash for the next fill."
        return Self(.reserve, "\(burn) burns \(burned) fuel.\(buys) \(after)")
    }

    static func arrival(_ report: ArrivalReport) -> Self {
        if report.offered > 0 {
            return Self(.arrival, "You cleared \(report.receipt.realizedNet.netText). The forecast includes optional sales. Selling at this bid would bring the trip to \(report.netAfterSale.netText).")
        }
        return Self(.arrival, "Trip net is \(report.receipt.realizedNet.netText) after the cost of cleared goods, fuel and fees. Open the receipt for details.")
    }

    /// Approving the plan's stops as orders, with the live limit.
    static func route(_ shown: PlanAuthorization, paused: Bool) -> Self {
        let stops = shown.legs.count == 1 ? "the next leg" : "\(shown.legs.count) stops"
        let cap = shown.ceiling == 0
            ? "Approved as orders, \(stops) can’t buy cargo or fuel."
            : "Approved as orders, \(stops) can spend up to \(shown.ceiling.credits) on cargo and fuel."
        let timing = paused
            ? "Orders wait for Resume, then can run while you’re away."
            : "Orders leave when each leg is due, now or while you’re away."
        return Self(.route, "\(cap) \(timing)")
    }

    static func route(_ leg: ScheduledLeg, paused: Bool) -> Self {
        let cap = leg.maximumSpend == 0
            ? "This leg can’t buy cargo or fuel."
            : "This leg can spend up to \(leg.maximumSpend.credits) on cargo and fuel."
        let timing = paused
            ? "Queue waits for Resume. Orders can run while you’re away."
            : "Check departure. Approved orders can run immediately or while you’re away."
        return Self(.route, "\(cap) \(timing)")
    }

    static func limit(ceiling: Int, cap: Int, paused: Bool, fillNow: Bool) -> Self {
        let timing = if paused {
            "Queue waits for Resume, then can buy while you’re away."
        } else if fillNow {
            "Approval buys immediately and pauses time."
        } else {
            "An approved buy can fill while you’re away."
        }
        return Self(.limit, "Alerts only report prices. \(timing) Limits are \(ceiling.credits) per item and \(cap.credits) in total.")
    }

    static func refit(serviceTrips: Int) -> Self {
        let left = UtilityFitting.requiredJobs - serviceTrips
        let access = left > 0
            ? "Utility unlocks after \(left) more \(left == 1 ? "delivery or passenger flight" : "deliveries or passenger flights")."
            : "A rack trades tank space for cargo. A tank does the reverse."
        return Self(.refit, "\(access) Preview a part and use Route check to compare loaded range before paying.")
    }
}
