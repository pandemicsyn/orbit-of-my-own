import GameCore

/// Progress records only decisions the simulation cannot infer. A partly
/// loaded hold, a sale or a different route can change the next instruction.
enum VoyageProgress: String {
    case offered, reviewed, underway, readReceipt, finished
}

enum VoyageStep: Int, CaseIterable {
    case find = 1, load, plan, travel, receipt, next

    var title: String {
        switch self {
        case .find: "Find work"
        case .load: "Load cargo"
        case .plan: "Plan delivery"
        case .travel: "In flight"
        case .receipt: "Read receipt"
        case .next: "Choose work"
        }
    }

    var topic: GuideTopic {
        switch self {
        case .find: .dispatch
        case .load: .load
        case .plan: .plan
        case .travel: .time
        case .receipt: .arrival
        case .next: .margin
        }
    }
}

extension GameStore {
    /// This is a read-only projection of the player's own career. Don't
    /// resurrect a closed listing, take over scheduled work or teach a
    /// captain to sell spare equipment that fits beside the requested load.
    var firstVoyage: VoyageStep? {
        guard guide.enabled, let progress = guide.voyage, progress != .finished,
              state.orders.active == nil, !needsLicense, state.passage == nil, state.beltFlight == nil,
              state.ledger.tickets.isEmpty, state.ledger.voyages.count <= 1,
              let vessel = state.player.boardedShip else { return nil }
        if state.activeJourney != nil {
            return state.ledger.voyages.isEmpty && progress == .underway ? .travel : nil
        }
        if !state.ledger.voyages.isEmpty {
            guard state.dockedReceipt != nil else { return nil }
            if progress == .readReceipt { return .next }
            return progress == .underway ? .receipt : nil
        }
        guard let offer = state.firstDispatch(in: catalog) else { return nil }
        if vessel.freeCargo[offer.commodity, default: 0] >= offer.quantity { return .plan }
        return progress == .offered ? .find : .load
    }
}

extension Dock {
    var guidingDispatch: Bool {
        guard (guideOpening || guidedJob != nil), store.firstVoyage != nil, assistance == nil else { return false }
        return openingJob != nil
    }

    var openingJob: JobPreview? {
        guard let offer = state.firstDispatch(in: catalog) else { return nil }
        return desk.jobs(to: offer.destination).first { $0.id == offer.id }
    }

    /// Only suggest the opening spare when its removal really resolves
    /// the space problem. A missing bid, funds or stock needs different help.
    func spareSale(for job: JobPreview) -> OrderQuote? {
        let machinery = CommodityID(rawValue: "commodity.machinery")
        guard job.loadingIssue?.reason == .cargoFull, job.missing > 0,
              job.offer.commodity != machinery,
              ship.lots.contains(where: { $0.commodity == machinery && $0.opening }),
              let size = catalog.commodities[job.offer.commodity]?.cargoUnitsPerItem, size > 0,
              let freed = catalog.commodities[machinery]?.cargoUnitsPerItem,
              job.missing <= (catalog.availableVolume(on: ship, for: job.offer.commodity) + freed) / size
        else { return nil }
        return try? state.orderQuote(.sell, commodity: machinery, quantity: 1,
                                     station: port, ship: ship.id, catalog: catalog)
    }
}
