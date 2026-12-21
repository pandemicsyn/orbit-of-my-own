import Foundation

public struct CargoSale: Codable, Equatable, Sendable {
    /// `through` is signed freight delivered at its buyer after one or more
    /// legs. It is paid on the signed terms, like `contract`, but it is not
    /// the crossing's direct job.
    public enum Kind: String, Codable, Sendable { case contract, spot, surrender, through }
    public let basis: CargoBasis
    public let proceeds: Int
    public let kind: Kind
}

/// A signed order reserves space in the destination warehouse. A sponsored
/// crate occupies one unit in the hold separately from the player's lots.
public struct FlightManifest: Codable, Equatable, Sendable {
    public static let sponsorshipPay = 120
    public let cargo: [CargoBasis]
    public let contract: FreightOffer?
    public var passenger: CabinBooking? { contract?.lane.passenger }
    public let passengers: PassengerFlight?
    public var passengerCount: Int { passengers?.booking.seats ?? (passenger == nil ? 0 : 1) }
    public let sponsoredFuel: Int?
    public let fuelValue: Int
    public let fuelPurchases: Int
    public let fees: Int
    public let forecastSales: [CargoSale]
    /// Set for approved flights whose spare cargo is intentionally carried.
    public let keepExtras: Bool?
    public var sponsored: Bool { sponsoredFuel != nil }
    public var sealedUnits: Int { sponsored ? 1 : passengers?.booking.baggage ?? 0 }

    public init(
        cargo: [CargoBasis] = [], contract: FreightOffer? = nil, passengers: PassengerFlight? = nil,
        sponsoredFuel: Int? = nil,
        fuelValue: Int = 0, fuelPurchases: Int = 0, fees: Int = 0, forecastSales: [CargoSale] = [], keepExtras: Bool? = nil
    ) {
        self.cargo = cargo
        self.contract = contract
        self.passengers = passengers
        self.sponsoredFuel = sponsoredFuel
        self.fuelValue = fuelValue
        self.fuelPurchases = fuelPurchases
        self.fees = fees
        // `keepExtras` marks free cargo deliberately left aboard. It can sit
        // beside a planned sale of other goods or a partial quantity.
        self.forecastSales = forecastSales
        self.keepExtras = keepExtras
    }

    public var quantity: Int { cargo.reduce(0) { $0 + $1.quantity } }
    public var basis: Int { cargo.reduce(0) { $0 + $1.cost } }
    public var forecastProceeds: Int {
        forecastSales.reduce(sponsored ? Self.sponsorshipPay : passengers?.payout ?? 0) { $0 + $1.proceeds }
    }
    public var forecastQuantity: Int { forecastSales.reduce(0) { $0 + $1.basis.quantity } }
    public var forecastNet: Int {
        Int(clamping: Int128(forecastProceeds) - Int128(fuelValue) - Int128(fees)
            - forecastSales.reduce(Int128(0)) { $0 + Int128($1.basis.cost) })
    }
}

public struct VoyageReceipt: Codable, Equatable, Sendable, Identifiable {
    /// Capture what flew, even if the captain later renames or trades it.
    public struct ArrivalInspection: Codable, Equatable, Sendable {
        public let name: String
        public let registration: String
        public let condition: Int
        public let wear: Int
    }
    public let journey: ActiveJourney
    public internal(set) var inspection: ArrivalInspection?
    public private(set) var sales: [CargoSale] = []
    public internal(set) var response: EventDelivery?
    public internal(set) var marketNews: [String]?
    public var id: JourneyID { journey.id }
    public var manifest: FlightManifest { journey.manifest }
    /// Any commitment on this crossing missed its deadline.
    public var late: Bool { contractLate || passengersLate }
    public var contractLate: Bool { manifest.contract.map { journey.arrivesAt > $0.dueAt } ?? false }
    public var passengersLate: Bool { manifest.passengers.map { journey.arrivesAt > $0.booking.dueAt } ?? false }
    /// Both figures are portions of deliveryPayment, never additional income.
    public var passengerFare: Int {
        manifest.passengers?.payout ?? (deliveredContract ? manifest.passenger?.fare ?? 0 : 0)
    }
    public var freightPayment: Int { deliveryPayment - passengerFare }
    /// Every committed payment on this crossing: the signed job (with any
    /// charter fare) plus public fares. A combined flight pays each once.
    public var deliveryPayment: Int {
        // A sponsored crossing carries no direct job, but signed through
        // freight it delivers is still paid on its own terms.
        let base = manifest.sponsored ? FlightManifest.sponsorshipPay : manifest.passengers?.payout ?? 0
        return Int(clamping: Int128(base) + Int128(contractPayment) + Int128(throughPayment))
    }
    /// Signed through freight delivered at this port, each job at its own
    /// frozen terms. A portion of `deliveryPayment` and `freightPayment`.
    public var throughPayment: Int {
        Int(clamping: sales.filter { $0.kind == .through }.reduce(Int128(0)) { $0 + Int128($1.proceeds) })
    }
    /// Each signed through job paid here, in sale order, with the exact
    /// terms it was signed on. Two jobs of one good stay distinct.
    public var throughDeliveries: [ThroughDelivery] { throughJobs ?? [] }
    /// Signed units aboard at this arrival for buyers at later ports. They
    /// are neither free, sold, nor unsold cargo here.
    public var signedOnward: [CommodityID: Int] { onwardUnits ?? [:] }
    /// Cargo from this manifest still aboard and free to sell.
    public var unsold: [CommodityID: Int] {
        remaining.merging(signedOnward) { $0 - $1 }.filter { $0.value > 0 }
    }
    /// Jobs paid on this crossing: the direct job and any through freight.
    public var deliveredJobs: Int { sales.filter { $0.kind == .contract || $0.kind == .through }.count }
    /// The signed job was delivered and paid on this crossing.
    public var deliveredContract: Bool { sales.contains { $0.kind == .contract } }
    /// What the job's customer paid, including any charter fare and bonus.
    /// Validators that check a job's credit compare this, never the
    /// crossing total, which may also include public fares.
    public var contractPayment: Int { sales.first(where: { $0.kind == .contract })?.proceeds ?? 0 }
    public var proceeds: Int { sales.reduce(manifest.sponsored ? FlightManifest.sponsorshipPay : manifest.passengers?.payout ?? 0) { $0 + $1.proceeds } }
    public var realizedBasis: Int { sales.reduce(0) { $0 + $1.basis.cost } }
    public var realizedNet: Int {
        Int(clamping: Int128(proceeds) - Int128(realizedBasis) - Int128(manifest.fuelValue) - Int128(manifest.fees))
    }
    /// A local tender can take FIFO lots off a previous arrival. Its
    /// own receipt charges their cost, so those lots leave this manifest
    /// without a fictitious sale or a second loss.
    private var supplied: [CargoBasis]?
    // Absent from receipts without through freight.
    private var throughJobs: [ThroughDelivery]?
    private var onwardUnits: [CommodityID: Int]?
    // The FIFO cost of those onward units, by good. Absent from older receipts.
    private var onwardBasis: [CommodityID: Int]?
    /// The cost of signed freight still aboard for a later port: carried,
    /// but never the captain's kept cargo.
    public var signedOnwardCost: Int {
        Int(clamping: (onwardBasis ?? [:]).values.reduce(Int128(0)) { $0 + Int128($1) })
    }
    mutating func allocateToShift(_ basis: CargoBasis) {
        guard remaining[basis.commodity, default: 0] > 0 else { return }
        supplied = (supplied ?? []) + [basis]
    }

    public var carriedBasis: Int { manifest.basis - realizedBasis - (supplied ?? []).reduce(0) { $0 + $1.cost } }
    /// Units of the manifest already delivered, sold or supplied. It only
    /// grows, so it identifies how far this arrival's sales have progressed.
    public var settledUnits: Int {
        Int(clamping: sales.reduce(Int128(0)) { $0 + Int128($1.basis.quantity) }
            + (supplied ?? []).reduce(Int128(0)) { $0 + Int128($1.quantity) })
    }
    /// Goods of this arrival the captain has already sold, surrendered or
    /// supplied, by any route: arrival screen, Market, an order or a tender.
    /// Direct and through deliveries settle signed work and are not counted.
    public var disposedGoods: Set<CommodityID> {
        Set(sales.filter { $0.kind == .spot || $0.kind == .surrender }.map(\.basis.commodity)
            + (supplied ?? []).map(\.commodity))
    }

    public var remaining: [CommodityID: Int] {
        var counts = manifest.cargo.reduce(into: [CommodityID: Int]()) { $0[$1.commodity] = $1.quantity }
        for sale in sales { counts[sale.basis.commodity, default: 0] -= sale.basis.quantity }
        for lot in supplied ?? [] { counts[lot.commodity, default: 0] -= lot.quantity }
        return counts.filter { $0.value > 0 }
    }

    mutating func record(_ sale: CargoSale) throws {
        guard sale.basis.quantity > 0, sale.basis.quantity <= remaining[sale.basis.commodity, default: 0],
              sale.basis.cost <= carriedBasis, sale.proceeds >= 0 else { throw CommandRejection.arithmetic }
        _ = try checkedCredits(Int128(proceeds) + Int128(sale.proceeds))
        sales.append(sale)
    }

    mutating func recordThrough(_ sale: CargoSale, for job: Consignment) throws {
        guard sale.kind == .through else { throw CommandRejection.arithmetic }
        try record(sale)
        throughJobs = throughDeliveries + [ThroughDelivery(offer: job.offer, signedAt: job.signedAt, payment: sale.proceeds)]
    }

    mutating func recordOnward(_ units: [CommodityID: Int], cost: [CommodityID: Int]? = nil) {
        let kept = units.filter { $0.value > 0 }
        onwardUnits = kept.isEmpty ? nil : kept
        if let cost {
            let basis = cost.filter { kept[$0.key] != nil && $0.value > 0 }
            onwardBasis = basis.isEmpty ? nil : basis
        }
    }

    /// Onward work released or lapsed at this arrival's berth.
    /// `cost` is the released lots' exact FIFO cost; it leaves the onward
    /// cost and joins the free hold's.
    mutating func freeOnward(_ item: CommodityID, _ units: Int, cost released: Int) {
        guard units > 0, var kept = onwardUnits else { return }
        kept[item] = max(0, kept[item, default: 0] - units)
        var cost = onwardBasis ?? [:]
        if let total = cost[item] { cost[item] = max(0, total - max(0, released)) }
        if kept[item, default: 0] == 0 { cost[item] = nil }
        recordOnward(kept, cost: cost)
    }

    /// The paid jobs and the `.through` sales describe the same deliveries,
    /// each on its frozen terms. Onward units never exceed what is left.
    func checkThrough() -> Bool {
        let paid = sales.filter { $0.kind == .through }
        let jobs = throughDeliveries
        guard paid.count == jobs.count, Set(jobs.map(\.offer.id)).count == jobs.count,
              signedOnward.allSatisfy({ $0.value > 0 && $0.value <= remaining[$0.key, default: 0] }),
              // Display-only cost: shape-checked, never able to block a load.
              (onwardBasis ?? [:]).allSatisfy({ $0.value >= 0 && signedOnward[$0.key] != nil }) else { return false }
        return zip(paid, jobs).allSatisfy { sale, job in
            job.offer.hasConsistentTerms && job.offer.destination == journey.destination &&
                job.signedAt >= job.offer.postedAt && job.signedAt <= journey.departedAt &&
                journey.arrivesAt <= job.offer.dueAt && sale.basis.commodity == job.offer.commodity &&
                sale.basis.quantity == job.offer.quantity && sale.proceeds == job.payment &&
                job.offer.terms(at: journey.arrivesAt)?.payout == job.payment
        }
    }
}

/// A signed through job delivered on a crossing.
public struct ThroughDelivery: Codable, Equatable, Sendable {
    public let offer: FreightOffer
    public let signedAt: GameTime
    public let payment: Int
    public var id: ConsignmentID { Consignment.id(for: offer) }
}
