import Foundation

/// One port call in a single set of categories. A flight quote, an order
/// preview and the final receipt all reconcile line by line:
///
///     profit = contracted + bonuses + spot − cost of goods − fuel burned − fees
///
/// Cash is separate. Buying cargo moves it into the hold at cost, and the
/// pump charges what was actually topped up, not the fuel's value.
public struct StopAccount: Equatable, Sendable {
    public enum Source: Equatable, Sendable { case forecast, actual }

    public let source: Source
    public let origin, destination: StationID
    public let departure, arrival: GameTime
    /// Base pay due on any on-time delivery: signed freight (including a
    /// charter fare), public fares and a sponsored crate.
    public let contracted: Int
    /// Early or priority bonuses inside that payout. Lost if late.
    public let bonuses: Int
    /// Optional spot sales: bids on a forecast, cash on a receipt.
    public let spotProceeds: Int
    /// FIFO cost of exactly the units delivered or sold.
    public let costOfGoods: Int
    /// Replacement value of the fuel burned, at the origin's pump price.
    public let fuelBurned: Int
    public let fees: Int
    /// Cash for cargo bought at the origin for this stop. Nil when the
    /// receipt cannot know: goods bought by hand before a manual departure.
    public let cargoBought: Int?
    /// Pump cash for this stop: the top-up still to buy in a quote or order
    /// preview, or every pump purchase of that dock visit on a receipt.
    public let fuelBought: Int
    /// Free cargo still aboard after the stop, and its carried FIFO cost.
    public let kept: [CommodityID: Int]
    public let carriedCost: Int
    /// A hypothetical sale of the kept cargo at the same warehouse. Never
    /// part of profit or cash. Nil when the kept goods were not priced.
    public let keptBids: [CargoSale]?
    public let cashBefore: Int?
    public let cashAfter: Int?

    public var earnings: Int { Self.sum([contracted, bonuses, spotProceeds]) }
    public var costs: Int { Self.sum([costOfGoods, fuelBurned, fees]) }
    public var profit: Int { Int(clamping: Int128(earnings) - Int128(costs)) }
    /// What leaves the wallet for this stop: cargo, pump and fees.
    public var cashSpent: Int { Self.sum([cargoBought ?? 0, fuelBought, fees]) }
    public var keptBidProceeds: Int? { keptBids.map { Self.sum($0.map(\.proceeds)) } }
    /// Profit if the kept cargo were also sold at those bids.
    public var profitIfKeptSold: Int? {
        keptBids.map { bids in
            Int(clamping: bids.reduce(Int128(profit)) { $0 + Int128($1.proceeds) - Int128($1.basis.cost) })
        }
    }

    static func sum(_ values: [Int]) -> Int { Int(clamping: values.reduce(Int128(0)) { $0 + Int128($1) }) }

    /// Base and bonus for whatever was signed or booked on this flight.
    private static func payments(_ manifest: FlightManifest, contractProceeds: Int?) -> (base: Int, bonus: Int) {
        if manifest.sponsored { return (FlightManifest.sponsorshipPay, 0) }
        if let flight = manifest.passengers {
            let paid = flight.payout
            let base = paid > 0 ? min(paid, flight.booking.fare) : 0
            return (base, paid - base)
        }
        guard let job = manifest.contract, let paid = contractProceeds, paid > 0 else { return (0, 0) }
        let base = min(paid, job.lane.payment)
        return (base, paid - base)
    }

    private init(
        source: Source, journey: ActiveJourney, sales: [CargoSale], contractProceeds: Int?,
        kept: [CommodityID: Int], carriedCost: Int, keptBids: [CargoSale]?,
        cargoBought: Int?, fuelBought: Int, cashBefore: Int?, cashAfter: Int?
    ) {
        let manifest = journey.manifest
        let pay = Self.payments(manifest, contractProceeds: contractProceeds)
        self.source = source
        origin = journey.origin
        destination = journey.destination
        departure = journey.departedAt
        arrival = journey.arrivesAt
        contracted = pay.base
        bonuses = pay.bonus
        spotProceeds = Self.sum(sales.filter { $0.kind != .contract }.map(\.proceeds))
        costOfGoods = Self.sum(sales.map(\.basis.cost))
        fuelBurned = manifest.fuelValue
        fees = manifest.fees
        self.cargoBought = cargoBought
        self.fuelBought = fuelBought
        self.kept = kept
        self.carriedCost = carriedCost
        self.keptBids = keptBids
        self.cashBefore = cashBefore
        self.cashAfter = cashAfter
    }

    /// A quote before departure. `purchases` are the cargo bought for it
    /// and `cashBefore` the wallet before buying them.
    public init(forecast: VoyageForecast, purchases: [OrderQuote] = [], cashBefore: Int? = nil) {
        let manifest = forecast.manifest
        let flight = forecast.quote
        let journey = ActiveJourney(
            ship: ShipID(rawValue: "forecast"),
            origin: StationID(rawValue: flight.origin.rawValue), destination: StationID(rawValue: flight.destination.rawValue),
            departedAt: GameTime(elapsedSeconds: flight.departureElapsedSeconds),
            arrivesAt: GameTime(elapsedSeconds: flight.arrivalElapsedSeconds), burnProfile: flight.burnProfile,
            fuelCommitted: flight.fuelRequired, projectedArrivalFuel: flight.projectedArrivalFuel, manifest: manifest
        )
        let bought = Self.sum(purchases.map(\.total))
        let carried = Self.sum(manifest.cargo.map(\.cost)) - Self.sum(manifest.forecastSales.map(\.basis.cost))
        let contract = manifest.forecastSales.first { $0.kind == .contract }?.proceeds
        let earned = Self.sum(manifest.forecastSales.map(\.proceeds) + [manifest.sponsored ? FlightManifest.sponsorshipPay : manifest.passengers?.payout ?? 0])
        let after = cashBefore.map {
            Int(clamping: Int128($0) - Int128(bought) - Int128(forecast.topUpCost) - Int128(manifest.fees) + Int128(earned))
        }
        self.init(source: .forecast, journey: journey, sales: manifest.forecastSales, contractProceeds: contract,
                  kept: manifest.keptUnits, carriedCost: carried,
                  keptBids: manifest.keptUnits.isEmpty || forecast.keptBids.isEmpty ? nil : forecast.keptBids,
                  cargoBought: bought, fuelBought: forecast.topUpCost, cashBefore: cashBefore, cashAfter: after)
    }

    public init(plan: LoadPlan, cashBefore: Int? = nil) {
        self.init(forecast: plan.forecast, purchases: plan.purchases, cashBefore: cashBefore)
    }

    /// An order preview. The projected receipt already includes the leg's
    /// own arrival sale, and the arrival state holds the resulting wallet.
    public init(projection: LegProjection, catalog: GameCatalog? = nil) {
        let receipt = projection.receipt
        let bids = catalog.flatMap { try? projection.arrival.arrivalBids(catalog: $0) }
        self.init(source: .forecast, journey: receipt.journey, sales: receipt.sales,
                  contractProceeds: receipt.sales.first { $0.kind == .contract }?.proceeds,
                  kept: receipt.remaining, carriedCost: receipt.carriedBasis,
                  keptBids: receipt.remaining.isEmpty || bids?.isEmpty != false ? nil : bids,
                  cargoBought: Self.sum(projection.purchases.map(\.total)), fuelBought: projection.fuelCost,
                  cashBefore: projection.startCredits, cashAfter: projection.arrival.player.credits)
    }

    /// The settled receipt, including any sales made later at that dock.
    public init(receipt: VoyageReceipt, cashAfter: Int? = nil) {
        self.init(source: .actual, journey: receipt.journey, sales: receipt.sales,
                  contractProceeds: receipt.sales.first { $0.kind == .contract }?.proceeds,
                  kept: receipt.remaining, carriedCost: receipt.carriedBasis, keptBids: nil,
                  cargoBought: nil, fuelBought: receipt.manifest.fuelPurchases, cashBefore: nil, cashAfter: cashAfter)
    }

    /// The estimate recorded at departure, for comparison with the receipt.
    public init(departureEstimateOf receipt: VoyageReceipt) {
        let manifest = receipt.manifest
        let carried = Self.sum(manifest.cargo.map(\.cost)) - Self.sum(manifest.forecastSales.map(\.basis.cost))
        self.init(source: .forecast, journey: receipt.journey, sales: manifest.forecastSales,
                  contractProceeds: manifest.forecastSales.first { $0.kind == .contract }?.proceeds,
                  kept: manifest.keptUnits, carriedCost: carried, keptBids: nil,
                  cargoBought: nil, fuelBought: manifest.fuelPurchases, cashBefore: nil, cashAfter: nil)
    }
}

/// Several stops of one itinerary. Flows add up. Cargo aboard and the
/// wallet are stocks, so the totals report the last stop's values.
public struct VoyageAccounts: Equatable, Sendable {
    public let stops: [StopAccount]

    public init(_ stops: [StopAccount]) { self.stops = stops }

    public init(projections: [LegProjection], catalog: GameCatalog? = nil) {
        stops = projections.map { StopAccount(projection: $0, catalog: catalog) }
    }

    private func total(_ value: (StopAccount) -> Int) -> Int { StopAccount.sum(stops.map(value)) }

    public var contracted: Int { total(\.contracted) }
    public var bonuses: Int { total(\.bonuses) }
    public var spotProceeds: Int { total(\.spotProceeds) }
    public var costOfGoods: Int { total(\.costOfGoods) }
    public var fuelBurned: Int { total(\.fuelBurned) }
    public var fees: Int { total(\.fees) }
    public var fuelBought: Int { total(\.fuelBought) }
    public var cargoBought: Int? {
        stops.contains { $0.cargoBought == nil } ? nil : total { $0.cargoBought ?? 0 }
    }
    public var earnings: Int { total(\.earnings) }
    public var profit: Int { total(\.profit) }
    public var cashSpent: Int { total(\.cashSpent) }
    public var kept: [CommodityID: Int] { stops.last?.kept ?? [:] }
    public var carriedCost: Int { stops.last?.carriedCost ?? 0 }
    public var cashBefore: Int? { stops.first?.cashBefore }
    public var cashAfter: Int? { stops.last?.cashAfter }
}

public extension GameTransferPlanner {
    /// The suggested sale for a leg, read from the projected arrival's own
    /// bids. A spot purchase offers every unit of the goods bought for it.
    /// Otherwise offer each free good whose bid covers its FIFO cost.
    /// The captain can then change any quantity.
    func standardDisposal(for leg: ScheduledLeg, from state: GameState, catalog: GameCatalog) throws -> CargoDisposal {
        var keep = leg
        keep.minimumSpotProceeds = nil
        keep.disposal = nil
        keep.response = nil
        let arrival = try project(keep, from: state, catalog: catalog).arrival
        let bought = leg.offer == nil && leg.cabin == nil ? Set(leg.purchases.map(\.item)) : []
        let bids = try arrival.arrivalBids(catalog: catalog).filter {
            bought.isEmpty ? $0.proceeds >= $0.basis.cost : bought.contains($0.basis.commodity)
        }
        return CargoDisposal(selling: bids.reduce(into: [:]) { $0[$1.basis.commodity, default: 0] += $1.basis.quantity })
    }
}
