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

    var icon: String {
        switch self {
        case .market: "shippingbox.fill"
        case .jobs: "doc.text.fill"
        case .ship: "wrench.and.screwdriver.fill"
        case .ledger: "book.closed.fill"
        case .hangar: "building.2.fill"
        }
    }
}

struct PlannerIntent {
    var destination: StationID?
    var burn: BurnProfile = .economy
    var job: FreightOffer?
    var preferWindow = false
    var purchase: OrderQuote?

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
    }
}

struct MarketTicket: Equatable {
    var item: CommodityID
    var side: OrderSide = .buy
    var count = 1
    var editing = false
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
    let assistance: DepartureAssistance?
    let show: (DockTab) -> Void
    let service: (ShipService) -> Void
    let reviewJob: (FreightOffer) -> Void
    let trade: (MarketTicket) -> Void
    let plan: (PlannerIntent) -> Void
    let feedback: (GameFeedback) -> Void

    var authority: CharacterDefinition? { catalog.characters.values.first { $0.station == port } }
    var catalog: GameCatalog { store.catalog }
    var state: GameState { store.state }
    var port: StationID { station.id }
    var desk: FreightDesk { FreightDesk(state: state, catalog: catalog, planner: store.transferPlanner) }

    /// The first lead comes from the signed captain's equipment. After
    /// that, offer suitable work for the ship actually at this counter.
    var featuredOrder: FreightOffer? {
        if let dispatch = state.firstDispatch(in: catalog) { return dispatch }
        guard let hull = catalog.hulls[ship.hull],
              let lane = catalog.suggestedLane(for: hull, from: port, among: state.board.offers.map(\.lane)) else { return nil }
        return state.board.offers.first { $0.lane.id == lane.id }
    }
    var featuredCargo: CommodityID { featuredOrder?.commodity ?? CommodityID(rawValue: "commodity.water") }

    @discardableResult
    func send(_ command: GameCommand) -> Bool {
        var arrivalItem: CommodityID?
        if case .sellArrivalCargo = command, let sales = try? state.arrivalBids(catalog: catalog), sales.count == 1 {
            arrivalItem = sales.first?.basis.commodity
        }
        let result = store.send(command)
        feedback(GameFeedback(result: result, catalog: catalog, arrivalItem: arrivalItem))
        return result.wasAccepted
    }
}

extension GameCatalog {
    /// Demonstrate the ship's opening job at its home port. Then prefer
    /// specialist work and larger loads. Flights and prices are checked separately.
    func suggestedLane(for hull: ShipHullDefinition, from port: StationID, among lanes: [FreightLane]) -> FreightLane? {
        func volume(_ lane: FreightLane) -> Int {
            lane.quantity * (commodities[lane.commodity]?.cargoUnitsPerItem ?? 0)
        }
        let suitable = lanes.filter {
            $0.origin == port && $0.accepts(hull) &&
            (hull.bay == nil || hull.bay?.commodity == $0.commodity) && (1...hull.hold).contains(volume($0))
        }
        let opening = Set(starts.values.filter { $0.hull == hull.id }.map(\.dispatch))
        if let lead = suitable.first(where: { opening.contains($0.id) }) { return lead }
        return suitable.max { a, b in
            if a.isSpecialist != b.isSpecialist { return !a.isSpecialist }
            return volume(a) < volume(b)
        }
    }

    func portName(_ id: StationID) -> String {
        guard let station = stations[id] else { return "Unknown port" }
        switch id.rawValue {
        case "station.callisto-freeport": return "Callisto"
        case "station.earth-luna-gateway": return "Earth-Luna"
        default: return bodies[station.body]?.displayName ?? station.displayName
        }
    }

    func good(_ id: CommodityID) -> String { commodities[id]?.displayName ?? "Cargo" }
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
            Text(count.formatted()).font(.system(size: 19, weight: .bold, design: .monospaced))
                .lineLimit(1).minimumScaleFactor(0.75)
                .frame(minWidth: 36).monospacedDigit().contentTransition(.numericText())
                .accessibilityLabel("Quantity, \(count)")
            Button { count = min(limit, count + 1) } label: {
                Image(systemName: "plus").frame(width: 34)
            }
            .disabled(count >= limit).accessibilityLabel("Increase quantity")
            Button { count = max(1, limit) } label: {
                Text("Max").font(.system(size: 14, weight: .bold)).foregroundStyle(PortPalette.brass)
                    .frame(minWidth: 35)
            }
            .disabled(limit <= 0 || limit == count).accessibilityLabel("Maximum quantity, \(limit)")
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
