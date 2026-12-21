import Foundation

/// One port call in a single set of categories. A flight quote, an order
/// preview and the final receipt all reconcile line by line:
///
///     profit = payments + spot − cost of goods − fuel burned − fees
///     cash after = cash before − cargo bought − pump − fees + payments + spot
///
/// The two differ only by value moved, not earned: cargo bought but kept
/// stays in the hold at cost, and the pump refills the tank at the fuel's
/// replacement value.
public struct StopAccount: Equatable, Sendable {
    public enum Source: Equatable, Sendable { case forecast, actual }

    /// Every signed or booked payment on the crossing, each counted once.
    /// A combined flight carries a job and public parties together.
    public struct Payments: Equatable, Sendable {
        /// Freight pay for an on-time delivery, without any charter fare.
        public internal(set) var job = 0
        /// A charter guest's fixed fare, paid inside the job's payment.
        public internal(set) var charterFare = 0
        /// Early or priority pay on the job. Lost if late.
        public internal(set) var jobBonus = 0
        /// Public parties' base fares.
        public internal(set) var fares = 0
        /// Public parties' on-time bonus.
        public internal(set) var fareBonus = 0
        public internal(set) var sponsorship = 0
        /// Signed through freight delivered here: base pay, then early or
        /// priority pay, summed over the jobs in `throughJobs`.
        public internal(set) var through = 0
        public internal(set) var throughBonus = 0
        /// Each through job paid here, on its own frozen terms.
        public internal(set) var throughJobs: [ThroughDelivery] = []
        /// A signed job on this flight that pays nothing: missed deadline.
        public internal(set) var jobMissed = false
        /// Booked parties that pay nothing: missed connection, fares returned.
        public internal(set) var faresMissed = false

        public var contracted: Int { StopAccount.sum([job, charterFare, fares, sponsorship, through]) }
        public var bonuses: Int { StopAccount.sum([jobBonus, fareBonus, throughBonus]) }
        public var total: Int { StopAccount.sum([contracted, bonuses]) }

        /// `throughPaid` is the total when the jobs themselves are unknown,
        /// as on an old departure estimate; it is then all base pay.
        init(_ manifest: FlightManifest, jobPaid: Int?, faresPaid: Int,
             throughJobs: [ThroughDelivery], throughPaid: Int? = nil) {
            if manifest.sponsored { sponsorship = FlightManifest.sponsorshipPay }
            self.throughJobs = throughJobs
            for delivery in throughJobs {
                let base = min(delivery.payment, delivery.offer.lane.payment)
                through = StopAccount.sum([through, base])
                throughBonus = StopAccount.sum([throughBonus, delivery.payment - base])
            }
            if throughJobs.isEmpty, let throughPaid { through = throughPaid }
            if let offer = manifest.contract {
                if let paid = jobPaid, paid > 0 {
                    let base = min(paid, offer.lane.payment)
                    charterFare = min(base, offer.lane.passenger?.fare ?? 0)
                    job = base - charterFare
                    jobBonus = paid - base
                } else {
                    jobMissed = true
                }
            }
            if let flight = manifest.passengers {
                if faresPaid > 0 {
                    fares = min(faresPaid, flight.booking.fare)
                    fareBonus = faresPaid - fares
                } else {
                    faresMissed = true
                }
            }
        }
    }

    public let source: Source
    public let origin, destination: StationID
    public let departure, arrival: GameTime
    public let payments: Payments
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
    /// Spare cargo still aboard after the stop, and its carried FIFO cost.
    public let kept: [CommodityID: Int]
    public let carriedCost: Int
    /// A hypothetical sale of the kept cargo at the same warehouse. Never
    /// part of profit or cash. Nil when the kept goods were not priced.
    public let keptBids: [CargoSale]?
    public let cashBefore: Int?
    public let cashAfter: Int?

    /// Base pay due on any on-time delivery: freight, charter and public
    /// fares, and a sponsored crate.
    public var contracted: Int { payments.contracted }
    /// Early or priority bonuses inside those payments. Lost if late.
    public var bonuses: Int { payments.bonuses }
    public var earnings: Int { Self.sum([payments.total, spotProceeds]) }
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

    private init(
        source: Source, origin: StationID, destination: StationID, departure: GameTime, arrival: GameTime,
        manifest: FlightManifest, sales: [CargoSale], payments: Payments,
        kept: [CommodityID: Int], carriedCost: Int, keptBids: [CargoSale]?,
        cargoBought: Int?, fuelBought: Int, cashBefore: Int?, cashAfter: Int?
    ) {
        self.source = source
        self.origin = origin
        self.destination = destination
        self.departure = departure
        self.arrival = arrival
        self.payments = payments
        spotProceeds = Self.sum(sales.filter { $0.kind == .spot }.map(\.proceeds))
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

    private init(source: Source, receipt: VoyageReceipt, keptBids: [CargoSale]?,
                 cargoBought: Int?, fuelBought: Int, cashBefore: Int?, cashAfter: Int?) {
        let journey = receipt.journey
        self.init(source: source, origin: journey.origin, destination: journey.destination,
                  departure: journey.departedAt, arrival: journey.arrivesAt, manifest: receipt.manifest,
                  sales: receipt.sales,
                  payments: Payments(receipt.manifest, jobPaid: receipt.contractPayment,
                                     faresPaid: receipt.manifest.passengers?.payout ?? 0,
                                     throughJobs: receipt.throughDeliveries),
                  kept: receipt.unsold, carriedCost: max(0, receipt.carriedBasis - receipt.signedOnwardCost), keptBids: keptBids,
                  cargoBought: cargoBought, fuelBought: fuelBought, cashBefore: cashBefore, cashAfter: cashAfter)
    }

    private static func forecastPayments(_ manifest: FlightManifest, through: [ThroughDelivery]? = nil) -> Payments {
        Payments(manifest, jobPaid: manifest.forecastSales.first { $0.kind == .contract }?.proceeds,
                 faresPaid: manifest.passengers?.payout ?? 0,
                 throughJobs: through ?? [], throughPaid: manifest.forecastThroughPayment)
    }

    /// A quote before departure. `purchases` are the cargo bought for it
    /// and `cashBefore` the wallet before buying them.
    public init(forecast: VoyageForecast, purchases: [OrderQuote] = [], cashBefore: Int? = nil) {
        let manifest = forecast.manifest
        let flight = forecast.quote
        let payments = Self.forecastPayments(manifest, through: forecast.throughJobs)
        let bought = Self.sum(purchases.map(\.total))
        // Signed freight riding on is carried, but never kept cargo.
        let carried = max(0, Self.sum(manifest.cargo.map(\.cost)) - Self.sum(manifest.forecastSales.map(\.basis.cost))
                          - forecast.onwardCost)
        let spot = Self.sum(manifest.forecastSales.filter { $0.kind == .spot }.map(\.proceeds))
        let kept = forecast.keptUnits
        let after = cashBefore.map {
            Int(clamping: Int128($0) - Int128(bought) - Int128(forecast.topUpCost) - Int128(manifest.fees)
                + Int128(payments.total) + Int128(spot))
        }
        self.init(source: .forecast, origin: StationID(rawValue: flight.origin.rawValue),
                  destination: StationID(rawValue: flight.destination.rawValue),
                  departure: GameTime(elapsedSeconds: flight.departureElapsedSeconds),
                  arrival: GameTime(elapsedSeconds: flight.arrivalElapsedSeconds),
                  manifest: manifest, sales: manifest.forecastSales, payments: payments,
                  kept: kept, carriedCost: carried,
                  keptBids: kept.isEmpty || forecast.keptBids.isEmpty ? nil : forecast.keptBids,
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
        self.init(source: .forecast, receipt: receipt,
                  keptBids: receipt.unsold.isEmpty || bids?.isEmpty != false ? nil : bids,
                  cargoBought: Self.sum(projection.purchases.map(\.total)), fuelBought: projection.fuelCost,
                  cashBefore: projection.startCredits, cashAfter: projection.arrival.player.credits)
    }

    /// The settled receipt, including any sales made later at that dock.
    public init(receipt: VoyageReceipt, cashAfter: Int? = nil) {
        self.init(source: .actual, receipt: receipt, keptBids: nil, cargoBought: nil,
                  fuelBought: receipt.manifest.fuelPurchases, cashBefore: nil, cashAfter: cashAfter)
    }

    /// The estimate recorded at departure, for comparison with the receipt.
    public init(departureEstimateOf receipt: VoyageReceipt) {
        let manifest = receipt.manifest
        let journey = receipt.journey
        let carried = max(0, Self.sum(manifest.cargo.map(\.cost)) - Self.sum(manifest.forecastSales.map(\.basis.cost))
                          - receipt.signedOnwardCost)
        self.init(source: .forecast, origin: journey.origin, destination: journey.destination,
                  departure: journey.departedAt, arrival: journey.arrivesAt, manifest: manifest,
                  sales: manifest.forecastSales, payments: Self.forecastPayments(manifest),
                  kept: manifest.keptUnits(excluding: receipt.signedOnward), carriedCost: carried, keptBids: nil,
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
