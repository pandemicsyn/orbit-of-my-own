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
    public var defaultKeepAboard: Bool {
        aboard > 0 && (bids.isEmpty || bidMargin < 0 || receipt.manifest.keepExtras == true)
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
