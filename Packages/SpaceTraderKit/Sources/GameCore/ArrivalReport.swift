/// A view of the boarded ship's last arrival, including only the FIFO lots
/// that can actually clear here. Reading the bid never books a sale.
public struct ArrivalReport: Equatable, Sendable, Identifiable {
    public let receipt: VoyageReceipt
    public let bids: [CargoSale]
    public var id: JourneyID { receipt.id }
    public var dueAt: GameTime? {
        receipt.manifest.contract?.dueAt ?? receipt.manifest.passengers?.booking.dueAt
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

    /// Start from the flight's own plan. A planned sale offers its goods.
    /// A plan that kept its hold sells nothing. An older manifest without
    /// either offers only goods whose bid covers their cost.
    /// Spot units already sold for this arrival count against the plan, so
    /// a completed order sale or a partial hand sale is never offered again.
    public var defaultSelection: CargoDisposal {
        let planned = receipt.manifest.plannedSale
        if !planned.keepsEverything {
            let left = receipt.sales.filter { $0.kind == .spot }.reduce(into: planned.units) {
                $0[$1.basis.commodity, default: 0] -= $1.basis.quantity
            }
            return CargoDisposal(selling: left).limited(to: offerable)
        }
        if receipt.manifest.keepExtras == true { return .keepAll }
        return CargoDisposal(selling: bids.filter { $0.proceeds >= $0.basis.cost }
            .reduce(into: [:]) { $0[$1.basis.commodity, default: 0] += $1.basis.quantity })
    }

    /// A new quote, a partial sale in another window or boarding a different
    /// ship invalidates the entire offer before any cargo leaves the hold.
    public var sale: GameCommand { .sellArrivalCargo(journey: id, bids: bids) }

    public init?(state: GameState, catalog: GameCatalog) {
        guard let receipt = state.dockedReceipt else { return nil }
        self.receipt = receipt
        bids = (try? state.arrivalBids(catalog: catalog)) ?? []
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
    public var command: GameCommand? { bids.isEmpty ? nil : .sellArrivalCargo(journey: journey, bids: bids) }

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
    }
}
