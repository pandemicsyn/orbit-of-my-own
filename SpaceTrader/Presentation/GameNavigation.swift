import GameCore
import Observation
import SwiftUI

enum GameSurface: Equatable { case port, planner, belt }
enum WorkshopPage: String, CaseIterable {
    case berth = "Berth", livery = "Livery", refit = "Refit", log = "Log"
}

struct RefitOpener: Sendable {
    let open: @MainActor @Sendable (ShipID, ShipPlanFit) -> Void
}

extension EnvironmentValues {
    @Entry var openRefit: RefitOpener?
}

/// Only structural changes route a window. A normal market or clock tick
/// cannot dismiss a sheet, reset a quantity or steal the current selection.
struct NavigationContext: Equatable {
    let port: StationID?
    let ship: ShipID?
    let flight: JourneyID?
    let passage: Int?
    let shift: GameTime?
    let returned: GameTime?
    let arrival: StoreArrivalSummary?
    let scheduled: Bool
    var travelling: Bool { flight != nil || passage != nil || shift != nil }

    @MainActor init(_ store: GameStore) {
        let state = store.state
        port = state.player.currentStation
        ship = state.player.activeShip
        flight = state.activeJourney?.id
        passage = state.passage?.ticket.id
        shift = state.beltFlight?.id
        returned = state.beltReceipts.first?.id
        arrival = store.arrivalSummary
        scheduled = state.orders.active != nil
    }
}

/// One per game window. Keeps browsing and unapproved work out of the save.
@MainActor @Observable
final class GameNavigation {
    // Port is the permanent root. At most one chart and one Belt desk
    // can cover it. Returning never recreates a ticket or flight draft.
    private(set) var path: [GameSurface] = []
    private(set) var planID = UUID()
    var surface: GameSurface { path.last ?? .port }
    var stationTab: DockTab { tab == .hangar ? refitReturn ?? .market : tab }
    var backDestination: String {
        switch path.dropLast().last ?? .port {
        case .belt: return "Main Belt"
        case .planner: return "flight plan"
        case .port:
            if tab == .hangar { return harborDesk.rawValue }
            if tab == .market && ticket.showBuyers { return "Buyers" }
            return tab.rawValue
        }
    }
    /// A request that would change planned work, waiting for this window's
    /// captain to choose. The shared draft is untouched until then.
    var choice: VoyageChoice?
    var tab = DockTab.market
    var ticket = MarketTicket(item: CommodityID(rawValue: "commodity.water"))
    var selectedJob: String?
    var service = ShipService.cargo
    var cabin: CabinIntent?
    var cabinPicks: [StationID: CabinIntent] = [:]
    var harborDesk = HarborDesk.hangar
    struct DealerFocus: Hashable {
        let model: ShipHullID
        let listing: ShipID?
    }
    var dealerFocus: DealerFocus?

    func showDealer(_ model: ShipHullID, listing: ShipID? = nil) {
        enterHarbor()
        harborDesk = .dealers
        dealerFocus = DealerFocus(model: model, listing: listing)
    }
    var linerDestination: StationID?
    var workshop = WorkshopPage.berth
    private(set) var selectedShip: ShipID?
    private(set) var refitReturn: DockTab?
    private var draft: (ship: ShipID, installed: ShipPlanFit, proposal: ShipPlanFit)?
    private var berth: (port: StationID, ship: ShipID)?
    private var prior: NavigationContext?

    private(set) var guidanceVisit = 0
    var showFirstReceipt = false
    /// The Ledger turns to its Arrival page once, whatever page it was on.
    var showArrival = false

    func follow(_ step: VoyageStep, in store: GameStore) {
        guard step != .travel else { return }
        path = []
        guidanceVisit += 1
        switch step {
        case .find, .load, .plan:
            store.guide.reviewedDispatch()
            selectedJob = store.state.firstDispatch(in: store.catalog)?.id
            tab = .jobs
        case .receipt:
            showFirstReceipt = true
            tab = .ledger
        case .next:
            selectedJob = nil
            tab = .jobs
        case .travel: break
        }
    }

    /// Ledger on the docked arrival, from any desk or chart: the arrival
    /// card is where its spare cargo is sold or kept. Nothing is sold here.
    func openArrival() {
        path = []
        showArrival = true
        tab = .ledger
    }

    func prepare(port: StationID, ship: ShipID, featured: CommodityID) {
        guard berth?.port != port || berth?.ship != ship else { return }
        berth = (port, ship)
        ticket = MarketTicket(item: featured)
        selectedJob = nil
        service = .cargo
        cabin = nil
        cabinPicks = [:]
    }

    /// Open Flight on the shared voyage draft. Any request has already
    /// been merged into it, or is waiting as ``choice``.
    func plan(choice: VoyageChoice? = nil) {
        // A new quote from the Belt replaces any chart we got there
        // from. Keep the Belt under it, never create a back-button loop.
        if path.last == .planner {
            self.choice = choice
            return
        }
        path.removeAll { $0 == .planner }
        self.choice = choice
        planID = UUID()
        path.append(.planner)
    }

    func openBelt() {
        if path.contains(.belt) { path = [.belt] }
        else { path.append(.belt) }
    }

    func back() {
        _ = path.popLast()
    }

    func enterHarbor() {
        if tab != .hangar { refitReturn = tab }
        tab = .hangar
        path = []
    }

    func selectShip(_ ship: ShipID?) {
        selectedShip = ship
        workshop = .berth
        draft = nil
    }

    func proposal(for ship: ShipState) -> ShipPlanFit {
        guard let draft, draft.ship == ship.id, draft.installed == ShipPlanFit(ship) else { return ShipPlanFit(ship) }
        return draft.proposal
    }

    func propose(_ fit: ShipPlanFit, on ship: ShipState) {
        draft = fit == ShipPlanFit(ship) ? nil : (ship.id, ShipPlanFit(ship), fit)
    }

    func outfit(_ id: ShipID, fit: ShipPlanFit? = nil, in state: GameState) {
        guard let ship = state.player.ownedShips[id], let port = state.player.currentStation,
              state.position(of: id)?.station == port else { return }
        enterHarbor()
        if selectedShip != id { selectShip(id) }
        if let fit { propose(fit, on: ship) }
        harborDesk = .hangar
        workshop = .refit
    }

    func leaveHarbor(_ next: DockTab) {
        tab = next
        refitReturn = nil
        harborDesk = .hangar
        selectShip(nil)
    }

    /// Return true when an open captain log or wire no longer describes the
    /// current location. A completed order and a landing can arrive together.
    @discardableResult
    func reconcile(_ next: NavigationContext, returnedFromBelt: Bool = false) -> Bool {
        let old = prior
        prior = next
        let moved = old != nil && (old?.port != next.port || old?.ship != next.ship)
        let arrival = next.arrival != nil && next.arrival != old?.arrival
        let returned = old == nil ? returnedFromBelt : old?.returned != next.returned
        let signed = next.scheduled && old?.scheduled != true
        if moved || arrival || returned {
            berth = nil
            showFirstReceipt = false
            showArrival = false
            choice = nil
            linerDestination = nil
            dealerFocus = nil
            refitReturn = nil
            selectShip(nil)
            harborDesk = .hangar
        }
        if next.travelling || signed {
            path = []
        } else if arrival || (old?.flight != nil && !next.scheduled) {
            tab = .ledger
            path = []
        } else if returned && next.ship != nil && !next.scheduled {
            path = [.belt]
        } else if old?.passage != nil || (next.ship == nil && next.port != nil) {
            tab = .hangar
            path = []
        } else if moved {
            path = []
        }
        return moved || signed || arrival || returned || old?.flight != next.flight || old?.shift != next.shift
    }
}
