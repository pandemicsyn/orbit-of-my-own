/// A view of the boarded ship's last arrival, including only the FIFO lots
/// that can actually clear here. Reading the bid never books a sale.
public struct ArrivalReport: Equatable, Sendable, Identifiable {
    public let receipt: VoyageReceipt
    public let bids: [CargoSale]
    public var id: JourneyID { receipt.id }
    public var dueAt: GameTime? {
        [receipt.manifest.contract?.dueAt, receipt.manifest.passengers?.booking.dueAt].compactMap { $0 }.min()
    }
    public var duration: Int64 {
        receipt.journey.arrivesAt.elapsedSeconds - receipt.journey.departedAt.elapsedSeconds
    }
    public var aboard: Int { receipt.remaining.values.reduce(0, +) }
    public var offered: Int { bids.reduce(0) { $0 + $1.basis.quantity } }
    public var bidTotal: Int { Int(clamping: bids.reduce(Int128(0)) { $0 + Int128($1.proceeds) }) }
    public var bidMargin: Int {
        Int(clamping: bids.reduce(Int128(0)) { $0 + Int128($1.proceeds) - Int128($1.basis.cost) })
    }
    public var netAfterSale: Int { Int(clamping: Int128(receipt.realizedNet) + Int128(bidMargin)) }
    public var defaultKeepAboard: Bool { aboard > 0 && defaultSelection.keepsEverything }

    /// The most of each good this warehouse can take now.
    public var offerable: [CommodityID: Int] {
        bids.reduce(into: [:]) { $0[$1.basis.commodity, default: 0] += $1.basis.quantity }
    }

    /// Start from the flight's own recorded plan. A plan that kept its goods
    /// selects nothing, and a price never adds goods the plan did not name.
    /// Once any unit of a good has left this arrival outside the job (here,
    /// in another window, through Market, an order or a tender), the rest of
    /// that good defaults to staying aboard: a partial sale never re-arms
    /// the units the captain held back. Goods untouched so far keep the
    /// plan's suggestion. The one price check only ever keeps: a planned
    /// good that would now sell below its FIFO cost is not pre-selected.
    /// Only the captain's command sells, and more can always be selected.
    public let defaultSelection: CargoDisposal

    private static func planned(_ receipt: VoyageReceipt, offerable: [CommodityID: Int]) -> CargoDisposal {
        let planned = receipt.manifest.plannedSale
        guard !planned.keepsEverything else { return .keepAll }
        let touched = receipt.disposedGoods
        return CargoDisposal(selling: planned.units.filter { !touched.contains($0.key) }).limited(to: offerable)
    }

    /// Units of this arrival already delivered, sold or handed to a tender.
    /// Every quote names it, so a stale or replayed quote never sells twice.
    public var settled: Int { receipt.settledUnits }

    /// A new quote, a partial sale in another window or boarding a different
    /// ship invalidates the entire offer before any cargo leaves the hold.
    public var sale: GameCommand { .sellArrivalCargo(journey: id, bids: bids, after: receipt.settledUnits) }

    public init?(state: GameState, catalog: GameCatalog) {
        guard let receipt = state.dockedReceipt else { return nil }
        self.receipt = receipt
        let bids = (try? state.arrivalBids(catalog: catalog)) ?? []
        self.bids = bids
        let offerable = bids.reduce(into: [CommodityID: Int]()) { $0[$1.basis.commodity, default: 0] += $1.basis.quantity }
        let selection = Self.planned(receipt, offerable: offerable)
        let quoted = (try? state.arrivalBids(selecting: selection, catalog: catalog)) ?? []
        let margins = quoted.reduce(into: [CommodityID: Int128]()) {
            $0[$1.basis.commodity, default: 0] += Int128($1.proceeds) - Int128($1.basis.cost)
        }
        defaultSelection = CargoDisposal(selling: selection.units.filter { margins[$0.key, default: 0] >= 0 })
    }
}

/// The exact live quote for a selected part of an arrival's cargo. The
/// command carries these bids, so the engine refuses any repricing.
public struct ArrivalSale: Equatable, Sendable {
    public let journey: JourneyID
    public let bids: [CargoSale]
    /// Units of the arrival cargo that stay aboard after this sale.
    public let kept: [CommodityID: Int]
    public let realizedNetBefore: Int
    public let cashBefore: Int
    /// The arrival's progress when quoted; see `ArrivalReport.settled`.
    public let settled: Int

    public var isEmpty: Bool { bids.isEmpty }
    public var selection: CargoDisposal {
        CargoDisposal(selling: bids.reduce(into: [:]) { $0[$1.basis.commodity, default: 0] += $1.basis.quantity })
    }
    public var proceeds: Int { Int(clamping: bids.reduce(Int128(0)) { $0 + Int128($1.proceeds) }) }
    public var cost: Int { Int(clamping: bids.reduce(Int128(0)) { $0 + Int128($1.basis.cost) }) }
    public var margin: Int { Int(clamping: Int128(proceeds) - Int128(cost)) }
    public var netAfter: Int { Int(clamping: Int128(realizedNetBefore) + Int128(margin)) }
    public var cashAfter: Int { Int(clamping: Int128(cashBefore) + Int128(proceeds)) }
    /// Nil when nothing is selected: keeping the hold needs no command.
    public var command: GameCommand? {
        bids.isEmpty ? nil : .sellArrivalCargo(journey: journey, bids: bids, after: settled)
    }

    /// Quote only units the arrival still has and the warehouse can take.
    public init?(state: GameState, selecting selection: CargoDisposal, catalog: GameCatalog) {
        guard let receipt = state.dockedReceipt,
              let bids = try? state.arrivalBids(selecting: selection, catalog: catalog) else { return nil }
        journey = receipt.id
        self.bids = bids
        var kept = receipt.remaining
        for bid in bids { kept[bid.basis.commodity, default: 0] -= bid.basis.quantity }
        self.kept = kept.filter { $0.value > 0 }
        realizedNetBefore = receipt.realizedNet
        cashBefore = state.player.credits
        settled = receipt.settledUnits
    }
}
