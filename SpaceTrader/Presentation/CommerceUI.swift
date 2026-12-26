import GameContent
import GameCore
import OrbitalMechanics
import SwiftUI

enum DockTab: String, CaseIterable {
    case market = "Market"
    case jobs = "Jobs"
    case ship = "Ship"
    case ledger = "Ledger"
    case hangar = "Hangar"
    case cabin = "Cabin"

    var help: String {
        switch self {
        case .market: "Check prices and trade cargo at this station. · ⌘1"
        case .jobs: "Find contracts and compare payments, cargo and deadlines. · ⌘2"
        case .ship: "Inspect your cargo, refuel or open the outfitter. · ⌘3"
        case .ledger: "Review receipts, trip profit and possible next loads. · ⌘4"
        case .hangar: "Manage your ships, visit dealers or travel by Starliner. · ⌘6"
        case .cabin: "Check passenger groups, fares and baggage space. · ⇧⌘C"
        }
    }

    var icon: String {
        switch self {
        case .market: "shippingbox.fill"
        case .jobs: "doc.text.fill"
        case .ship: "wrench.and.screwdriver.fill"
        case .ledger: "book.closed.fill"
        case .hangar: "building.2.fill"
        case .cabin: "person.2.fill"
        }
    }
}

struct PlannerIntent {
    var destination: StationID?
    var burn: BurnProfile = .economy
    var job: FreightOffer?
    var preferWindow = false
    var purchase: OrderQuote?
    var cabin: CabinReservation?
    /// Nil leaves immediately. A named shift stays on its absolute date
    /// while the captain reviews different drive settings.
    var boardingTime: GameTime?
    /// The chosen plan's disposition of spare goods. Nil is a manual
    /// Flight plan, which keeps a job's or cabin's extras and otherwise
    /// estimates selling the free hold.
    var sale: SpareCargoDisposition?

    init(destination: StationID? = nil, burn: BurnProfile = .economy, job: FreightOffer? = nil, preferWindow: Bool = false) {
        self.destination = destination
        self.burn = burn
        self.job = job
        self.preferWindow = preferWindow
    }

    init(_ load: LoadPlan) {
        self.init(destination: load.destination, burn: load.forecast.quote.burnProfile,
                  job: load.offer, preferWindow: load.waitSeconds > 0)
        purchase = load.purchases.first
        cabin = load.cabin
        // The exact units the quote sold, never "every free unit": goods
        // bought or freed later are not part of the sale that was shown.
        sale = load.spareCargo == .sell ? .selling(load.plannedSale) : load.spareCargo
        if cabin != nil, load.waitSeconds > 0 {
            boardingTime = GameTime(elapsedSeconds: load.forecast.quote.departureElapsedSeconds)
        }
    }
}

extension ItineraryStop {
    /// The goods this stop's sale offers, in words.
    func saleGoods(_ catalog: GameCatalog) -> String {
        guard let units = saleUnits, !units.keepsEverything else { return "all free cargo" }
        return units.lines.map { "\($0.quantity) × \(catalog.good($0.item).lowercased())" }.joined(separator: ", ")
    }

    /// The stop's authorized arrival sale in one line, for the plan and Orders.
    func saleSummary(_ catalog: GameCatalog) -> String {
        guard let floor = minimumSpotProceeds else { return "Keeps all cargo aboard at \(catalog.portName(port))" }
        return "Orders sell \(saleGoods(catalog)) at \(catalog.portName(port))"
            + (floor > 0 ? " for at least \(floor.credits)" : " at any price") + ". The rest stays aboard. Flown by hand, you sell it yourself."
    }
}

extension ScheduledLeg {
    /// The approved arrival sale in words. A floor without named units is
    /// an older order that offers the whole hold.
    func saleSummary(catalog: GameCatalog) -> String {
        guard let floor = minimumSpotProceeds else { return "Keep extras" }
        guard let units = saleUnits else { return "Sell all extras ≥ \(floor.credits)" }
        let goods = units.lines.map { "\($0.quantity) × \(catalog.good($0.item))" }.joined(separator: ", ")
        return "Sell \(goods) ≥ \(floor.credits)"
    }
}

struct MarketTicket: Equatable {
    var item: CommodityID
    var side: OrderSide = .buy
    var count = 1
    var editing = false
    var showBuyers = false

    // On a two-column desk the default ticket is already visible. The
    // captain can adjust it without ever selecting a commodity row.
    var reviewing: Bool { editing || side == .sell || count > 1 }
}

/// Short-lived data for the currently rendered port. No UI owns a mutable
/// wallet, stock count, quote or independently ticking job timer.
@MainActor
struct Dock {
    let store: GameStore
    let station: StationDefinition
    let ship: ShipState
    let layout: StationLayout
    var compact: Bool { layout.compact }
    var seats: Int { catalog.hulls[ship.hull]?.passengerSeats(on: ship) ?? 0 }
    let assistance: DepartureAssistance?
    let show: (DockTab) -> Void
    let service: (ShipService) -> Void
    let reviewJob: (FreightOffer) -> Void
    let trade: (MarketTicket) -> Void
    let plan: (PlannerIntent) -> Void
    let feedback: (GameFeedback) -> Void
    var cabinOpen = false
    /// What the open Cabin shows, picked or suggested.
    var cabinIntent: CabinIntent?
    /// The captain's own picks and clears in Cabin, per route, kept while
    /// the ship stays at this port so a cleared cabin stays clear.
    var cabinPicks: [StationID: CabinIntent] = [:]
    var guideOpening = false
    var guidedJob: String?

    var authority: CharacterDefinition? { catalog.characters.values.first { $0.station == port } }
    var catalog: GameCatalog { store.catalog }
    var state: GameState { store.state }
    var port: StationID { station.id }
    var desk: TradingForecasts { store.forecasts }

    /// The first lead comes from the signed captain's equipment. After
    /// that, offer suitable work for the ship actually at this counter.
    var featuredOrder: FreightOffer? {
        if let dispatch = state.firstDispatch(in: catalog) { return dispatch }
        guard let hull = catalog.hulls[ship.hull],
              let lane = catalog.suggestedLane(for: hull, fitted: ship, from: port, among: state.board.offers.map(\.lane)) else { return nil }
        return state.board.offers.first { $0.lane.id == lane.id }
    }
    var featuredCargo: CommodityID { featuredOrder?.commodity ?? CommodityID(rawValue: "commodity.water") }

    @discardableResult
    func send(_ command: GameCommand) -> Bool {
        var arrivalItem: CommodityID?
        if case .sellArrivalCargo(_, let quoted, _) = command, let sales = quoted ?? desk.arrival?.bids, sales.count == 1 {
            arrivalItem = sales.first?.basis.commodity
        }
        let result = store.send(command)
        feedback(GameFeedback(result: result, catalog: catalog, arrivalItem: arrivalItem))
        return result.wasAccepted
    }
}

extension GameCatalog {
    /// Keep the fuel desk and flight planner in the same Sun-outward order.
    func destinations(from origin: StationID?) -> [StationDefinition] {
        stations.values.filter { $0.id != origin }.sorted {
            let a = bodies[$0.body]?.orbit.semiMajorAxisAU ?? 0
            let b = bodies[$1.body]?.orbit.semiMajorAxisAU ?? 0
            return a == b ? $0.id.rawValue < $1.id.rawValue : a < b
        }
    }

    /// Demonstrate the ship's opening job at its home port. Then prefer
    /// specialist work and larger loads. Flights and prices are checked separately.
    func suggestedLane(
        for hull: ShipHullDefinition, fitted: ShipState? = nil, from port: StationID, among lanes: [FreightLane]
    ) -> FreightLane? {
        let ship = fitted ?? hull.stockShip(id: .init(rawValue: "ship.trial"), serial: 1)
        func volume(_ lane: FreightLane) -> Int {
            lane.quantity * (commodities[lane.commodity]?.cargoUnitsPerItem ?? 0)
        }
        let suitable = lanes.filter { $0.origin == port && canHaul($0, on: ship) }
        if fitted == nil {
            let opening = Set(starts.values.filter { $0.hull == hull.id }.map(\.dispatch))
            if let lead = suitable.first(where: { opening.contains($0.id) }) { return lead }
        }
        return suitable.max { a, b in
            if a.isSpecialist != b.isSpecialist { return !a.isSpecialist }
            return volume(a) < volume(b)
        }
    }

    /// Keep the selected moon recognizable on the chart. Earth and
    /// Luna share one gateway and a single planet marker.
    func chartName(_ id: StationID) -> String {
        if id.rawValue == "station.earth-luna-gateway" { return "Earth" }
        return portName(id)
    }

    func portName(_ id: StationID) -> String {
        guard let station = stations[id] else { return "Unknown port" }
        switch id.rawValue {
        case "station.titan-stillwater": return "Titan"
        case "station.callisto-freeport": return "Callisto"
        case "station.earth-luna-gateway": return "Earth-Luna"
        default: return bodies[station.body]?.displayName ?? station.displayName
        }
    }

    func good(_ id: CommodityID) -> String { commodities[id]?.displayName ?? "Cargo" }
}

extension ShipHullDefinition {
    var seatLabel: String { passengerSeats == 1 ? "1 passenger" : "\(passengerSeats) passengers" }
    var equipmentLabel: String { equipmentLabel(seats: passengerSeats, capabilities: capabilities) }

    func equipmentLabel(on ship: ShipState) -> String {
        equipmentLabel(seats: passengerSeats(on: ship), capabilities: capabilities(on: ship))
    }

    private func equipmentLabel(seats passengerSeats: Int, capabilities: Set<ShipCapability>) -> String {
        let seatLabel = passengerSeats == 1 ? "1 passenger" : "\(passengerSeats) passengers"
        guard passengerSeats > 0 else { return capabilities.equipmentList }
        let cabin = localServiceOnly ? "\(seatLabel) · local service" : seatLabel
        let extra = capabilities.subtracting([.passengerBerth]).equipmentList
        return extra.isEmpty ? cabin : cabin + " · " + extra
    }
}

extension UtilityFitting {
    var title: String { self == .freightRack ? "Freight rack" : "Auxiliary tank" }
}

extension Int {
    var credits: String { "\(formatted()) cr" }
    var itemCount: String { "\(formatted()) \(self == 1 ? "item" : "items")" }
    var netText: String { (self > 0 ? "+" : "") + credits }
    var netColor: Color { self < 0 ? PortPalette.warning : self > 0 ? PortPalette.good : PortPalette.ink }
}

extension Double {
    var rateText: String { "\(formatted(.number.precision(.fractionLength(2)))) cr/day" }
}

extension GameTimeText {
    static func day(_ time: GameTime) -> String {
        "Day \((time.elapsedSeconds / 86_400).formatted(.number.grouping(.never)))"
    }

    static func deadline(_ time: GameTime) -> String {
        let left = time.elapsedSeconds % 86_400
        return day(time) + String(format: " · %02d:%02d:%02d", left / 3_600, left % 3_600 / 60, left % 60)
    }
}

/// Positive margins mean time to spare. Use the arrival on the loaded
/// quote, even if the deadline prevented the forecast from signing the job.
extension VoyageReceipt {
    /// Each commitment settled at this landing against its own cutoff:
    /// the direct job, signed freight from earlier ports and passengers.
    var margins: [(label: String, cutoff: GameTime, margin: DeliveryMargin)] {
        let landed = journey.arrivesAt
        var list: [(String, GameTime, DeliveryMargin)] = []
        if let job = manifest.contract {
            list.append(("Freight due", job.dueAt, DeliveryMargin(arriving: landed, by: job.dueAt)))
        }
        for delivery in throughDeliveries {
            list.append(("Signed freight due", delivery.offer.dueAt, DeliveryMargin(arriving: landed, by: delivery.offer.dueAt)))
        }
        if let party = manifest.passengers {
            list.append(("Passenger connection", party.booking.dueAt, DeliveryMargin(arriving: landed, by: party.booking.dueAt)))
        }
        return list
    }
}

enum PaymentText {
    /// A payment with its base and any bonus named apart, so a job posted
    /// at 920 and paid 1035 never reads as two different prices.
    static func paid(_ payment: Int, base: Int) -> String {
        payment > base && base > 0 ? "\(payment.credits) (\(base.credits) base + \((payment - base).credits) bonus)" : payment.credits
    }

    /// What signed work still pays: its base, and the most it pays with
    /// every bonus it can still reach after `now`.
    static func owed(_ job: FreightOffer, now: GameTime) -> String {
        let best = job.payout(at: now)
        return best > job.lane.payment ? "\(job.lane.payment.credits) base · up to \(best.credits)" : "\(job.lane.payment.credits) base"
    }
}

/// Signed freight owed at one port, counted per good and due date, so
/// mixed lots never read as one total of several goods.
enum OwedText {
    struct Group: Equatable {
        let units: Int
        let good: String
        let due: GameTime
        var text: String { "\(units) × \(good) by \(GameTimeText.day(due))" }
    }

    static func groups(_ lots: [Consignment], catalog: GameCatalog) -> [Group] {
        Dictionary(grouping: lots) { "\($0.basis.commodity.rawValue)|\($0.dueAt.elapsedSeconds)" }.values.compactMap { lots in
            lots.first.map { Group(units: lots.reduce(0) { $0 + $1.basis.quantity },
                                   good: catalog.good($0.basis.commodity), due: $0.dueAt) }
        }
        .sorted { ($0.due, $0.good) < ($1.due, $1.good) }
    }

    /// "6 × Water by Day 190 and 2 × Machinery by Day 205".
    static func lots(_ lots: [Consignment], catalog: GameCatalog) -> String {
        let parts = groups(lots, catalog: catalog).map(\.text)
        guard parts.count > 1 else { return parts.first ?? "" }
        return parts.dropLast().joined(separator: ", ") + " and " + parts[parts.count - 1]
    }
}

struct DeliveryMargin: Equatable {
    let seconds: Int64

    init(arriving arrival: GameTime, by cutoff: GameTime) {
        seconds = cutoff.elapsedSeconds - arrival.elapsedSeconds
    }

    var interval: String {
        if seconds == 0 { return "At cutoff" }
        return (seconds > 0 ? "+" : "−") + GameTimeText.interval(abs(seconds))
    }

    var label: String {
        if seconds == 0 { return "At cutoff" }
        return interval + (seconds > 0 ? " spare" : " late")
    }

    var color: Color { seconds < 0 ? PortPalette.warning : seconds == 0 ? PortPalette.brass : PortPalette.good }
}

struct MissionTiming {
    let offer: FreightOffer
    let arrival: GameTime
    let openAtDeparture: Bool

    init?(_ offer: FreightOffer?, flight: TransferQuote) {
        guard let offer, flight.withinTank, flight.origin.rawValue == offer.origin.rawValue,
              flight.destination.rawValue == offer.destination.rawValue else { return nil }
        self.offer = offer
        arrival = GameTime(elapsedSeconds: flight.arrivalElapsedSeconds)
        openAtDeparture = offer.isOpen(at: GameTime(elapsedSeconds: flight.departureElapsedSeconds))
    }

    /// The job on the saved plan's leg, timed as the engine quotes it.
    init?(_ offer: FreightOffer?, leg: PlanLeg?) {
        guard let offer, let leg, let arrival = leg.arrival, let departure = leg.departure,
              offer.destination == leg.port else { return nil }
        self.offer = offer
        self.arrival = arrival
        openAtDeparture = offer.isOpen(at: departure)
    }

    var margin: DeliveryMargin { DeliveryMargin(arriving: arrival, by: offer.dueAt) }

    var tier: String {
        guard openAtDeparture else { return "Closed at launch" }
        guard let terms = offer.terms(at: arrival) else { return "Missed deadline" }
        let bonus = terms.payout - offer.lane.payment
        guard bonus > 0 else { return "Base pay" }
        let name = terms.cutoff == offer.priorityBy ? "Priority" : "Early"
        return "\(name) +\(bonus.credits)"
    }
}

/// Keep the deadline visible alongside the action even when the route
/// details scroll offscreen. Closed postings must never promise a bonus.
struct MissionETA: View {
    let timing: MissionTiming

    var body: some View {
        VStack(spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("ETA  \(GameTimeText.deadline(timing.arrival))")
                    .foregroundStyle(PortPalette.ink)
                Spacer(minLength: 0)
                Text(timing.margin.label)
                    .foregroundStyle(timing.openAtDeparture ? timing.margin.color : PortPalette.secondaryInk)
                    .fontWeight(.bold)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("Due  \(GameTimeText.deadline(timing.offer.dueAt))")
                Spacer(minLength: 0)
                Text(timing.tier)
                    .foregroundStyle(timing.openAtDeparture && timing.margin.seconds >= 0 ? PortPalette.secondaryInk : PortPalette.warning)
            }
            .foregroundStyle(PortPalette.secondaryInk)
        }
        .font(.system(.caption, design: .monospaced, weight: .semibold))
        .lineLimit(1).minimumScaleFactor(0.78)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("flight.deliveryMargin")
    }
}

struct SectionLabel: View {
    let title: String
    var detail: String?
    init(_ title: String, detail: String? = nil) {
        self.title = title
        self.detail = detail
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title).font(.system(size: 19, weight: .bold))
            Spacer(minLength: 0)
            if let detail {
                Text(detail)
                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                    .multilineTextAlignment(.trailing)
                    .foregroundStyle(PortPalette.secondaryInk)
            }
        }
    }
}

struct AccountLine: View {
    let label: String
    let value: String
    let color: Color

    init(_ label: String, _ value: String, color: Color = PortPalette.ink) {
        self.label = label
        self.value = value
        self.color = color
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).font(.system(size: 14)).foregroundStyle(PortPalette.secondaryInk)
            Spacer(minLength: 4)
            Text(value).font(.system(size: 14, weight: .semibold, design: .monospaced))
                .multilineTextAlignment(.trailing).foregroundStyle(color)
        }
        .accessibilityElement(children: .combine)
    }
}

struct DockRule: View {
    var body: some View { Rectangle().fill(PortPalette.seam).frame(height: 1) }
}

struct QuantityControl: View {
    @Binding var count: Int
    let limit: Int

    var body: some View {
        HStack(spacing: 3) {
            Button { count = max(1, count - 1) } label: {
                Image(systemName: "minus").frame(width: 34)
            }
            .disabled(count <= 1).accessibilityLabel("Decrease quantity")
            .help(count <= 1 ? "The minimum quantity is one." : "Remove one from the quote.")
            Text(count.formatted()).font(.system(size: 19, weight: .bold, design: .monospaced))
                .lineLimit(1).minimumScaleFactor(0.75)
                .frame(minWidth: 36).monospacedDigit().contentTransition(.numericText())
                .accessibilityLabel("Quantity, \(count)")
            Button { count = min(limit, count + 1) } label: {
                Image(systemName: "plus").frame(width: 34)
            }
            .disabled(count >= limit).accessibilityLabel("Increase quantity")
            .help(count >= limit ? "This quote is at its limit." : "Add one to the quote.")
            Button { count = max(1, limit) } label: {
                Text("Max").font(.system(size: 14, weight: .bold)).foregroundStyle(PortPalette.brass)
                    .frame(minWidth: 35)
            }
            .disabled(limit <= 0 || limit == count).accessibilityLabel("Maximum quantity, \(limit)")
            .help(limit <= 0 ? "No units available." : "Quote the maximum available quantity (\(limit)).")
        }
        .buttonStyle(StationKeyStyle(expand: false))
        .buttonRepeatBehavior(.enabled)
    }
}

struct CargoName: View {
    let item: CommodityID
    let catalog: GameCatalog
    let quantity: Int
    var body: some View {
        HStack(spacing: 9) {
            CommodityIcon(id: item)
            Text("\(quantity) × \(catalog.good(item))")
                .font(.callout.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Why a public buyer moved base pay when this job was posted, one short
/// line per cause. Exact counts and recovery timing are in each line's
/// help. The terms are fixed once signed, so a receipt reads as posted.
struct MarketRateNotes: View {
    let offer: FreightOffer
    let catalog: GameCatalog
    /// A receipt explains the rate it was signed at, not today's board.
    var settled = false
    /// Several identical jobs share one explanation; the change is per job.
    var each = false

    var body: some View {
        let reasons = offer.demandReasons(in: catalog, settled: settled, port: catalog.portName)
        VStack(alignment: .leading, spacing: 3) {
            let change = offer.demandAdjustment
            Text(settled ? "Market rate fixed when signed · \(change.netText) base pay\(each ? " each" : "")"
                 : "\(offer.demandTitle ?? "Market rate") · \(change.netText) base pay")
                .font(.callout.weight(.semibold)).foregroundStyle(offer.demandTone)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(reasons) { reason in
                Text(reason.text).font(.caption).foregroundStyle(PortPalette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(reason.detail)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint(reasons.map(\.detail).joined(separator: " "))
    }
}

extension FreightOffer {
    /// Colour follows the credits actually changed, so a change that
    /// rounds to nothing stays neutral.
    var demandTone: Color {
        demandAdjustment > 0 ? PortPalette.good : demandAdjustment < 0 ? PortPalette.warning : PortPalette.secondaryInk
    }

    /// The causes behind a row's market label, for its help.
    func demandSummary(in catalog: GameCatalog) -> String {
        demandReasons(in: catalog, port: catalog.portName).map(\.text).joined(separator: ". ")
    }
}
