import Foundation

/// A statement can always be rebuilt from a checkpoint. No balance, sale
/// or derived asset value is recorded twice, even for an older parked ship.
public struct CaptainAccounts: Equatable, Sendable {
    public struct Holding: Equatable, Sendable, Identifiable {
        public let ship: ShipState
        public let tradeValue: Int
        public let cargoCost: Int
        public let station: StationID?
        public var id: ShipID { ship.id }

        fileprivate init(ship: ShipState, state: GameState, catalog: GameCatalog) {
            self.ship = ship
            tradeValue = catalog.hulls[ship.hull]?.tradeValue(at: ship.condition, on: state.currentTime) ?? 0
            cargoCost = Int(clamping: ship.lots.reduce(Int128(0)) {
                $0 + Int128($1.quantity) * Int128($1.unitCost)
            })
            station = state.position(of: ship.id)?.station
        }
    }

    /// Work receipts, oldest to newest. A spot sale updates its original
    /// voyage. A commercial Starliner ticket is an expense, never a run.
    public struct Run: Equatable, Identifiable, Sendable {
        public enum ID: Hashable, Sendable { case voyage(JourneyID), belt(GameTime) }
        public let id: ID
        public let ship: ShipID
        public let name: String
        public let origin: StationID
        public let destination: StationID
        public let assignment: String
        public let departed, arrived: GameTime
        public let proceeds, cargoCost, fuelCost, fees, net: Int
        public let unsold: Int
        public var duration: Int64 { arrived.elapsedSeconds - departed.elapsedSeconds }
        public var netPerDay: Double {
            guard duration > 0 else { return 0 }
            return Double(net) * Double(CoreLoopCommandHandler.gameDaySeconds) / Double(duration)
        }

        fileprivate init(_ receipt: VoyageReceipt, state: GameState) {
            let flight = receipt.journey
            id = .voyage(receipt.id)
            ship = flight.ship
            name = receipt.inspection?.name ?? state.player.ownedShips[flight.ship]?.displayName ?? "Former ship"
            origin = flight.origin
            destination = flight.destination
            departed = flight.departedAt
            arrived = flight.arrivesAt
            if let lane = receipt.manifest.contract?.lane {
                assignment = receipt.manifest.passengers == nil ? lane.name : lane.name + " + passengers"
            }
            else if receipt.manifest.passengers != nil { assignment = "Passenger service" }
            else if receipt.manifest.sponsored { assignment = "Sponsored crossing" }
            else if let first = receipt.throughDeliveries.first {
                let more = receipt.throughDeliveries.count - 1
                assignment = first.offer.lane.name + (more > 0 ? " + \(more) more" : "")
            }
            else if !receipt.signedOnward.isEmpty && receipt.unsold.isEmpty && receipt.sales.isEmpty {
                assignment = "Signed freight in transit"
            }
            else { assignment = receipt.manifest.quantity > 0 ? "Spot trade" : "Empty crossing" }
            proceeds = receipt.proceeds
            cargoCost = receipt.realizedBasis
            fuelCost = receipt.manifest.fuelValue
            fees = receipt.manifest.fees
            net = receipt.realizedNet
            // Signed units bound for later buyers are not unsold cargo.
            unsold = receipt.unsold.values.reduce(0, +)
        }

        fileprivate init(_ receipt: BeltReceipt) {
            let shift = receipt.shift
            id = .belt(receipt.id)
            ship = shift.ship
            name = receipt.vessel
            origin = shift.hub
            destination = shift.hub
            assignment = shift.name
            departed = shift.departure
            arrived = shift.arrival
            proceeds = shift.proceeds
            cargoCost = shift.food.cost + shift.machinery.cost
            fuelCost = shift.fuelValue
            fees = 0
            net = shift.net
            // Ore kept at the cutter has zero acquisition cost. A subsequent
            // sale belongs to the spot ledger and cannot be inferred here.
            unsold = 0
        }
    }

    public let balance: Int
    public let cash: CashFlow
    public let inflow, outflow, passengerIncome, paidTrips: Int
    public let holdings: [Holding]
    public let recent: [Run]
    public let orderLimit: Int
    public var cargoCost: Int { Int(clamping: holdings.reduce(Int128(0)) { $0 + Int128($1.cargoCost) }) }
    public var hullValue: Int { Int(clamping: holdings.reduce(Int128(0)) { $0 + Int128($1.tradeValue) }) }
    public var assets: Int { Int(clamping: Int128(balance) + Int128(cargoCost) + Int128(hullValue)) }

    public init(state: GameState, catalog: GameCatalog) {
        let cash = state.ledger.cash
        self.cash = cash
        balance = state.player.credits
        inflow = Int(clamping: Int128(cash.spotSales) + Int128(cash.deliveries) + Int128(cash.tradeIns))
        outflow = Int(clamping: Int128(cash.stockBought) + Int128(cash.propellant) + Int128(cash.fittings)
            + Int128(cash.wire) + Int128(cash.service) + Int128(cash.shipsBought) + Int128(cash.fares))
        passengerIncome = state.ledger.passengerIncome
        paidTrips = state.ledger.paidTrips
        holdings = state.player.hangar.map { Holding(ship: $0, state: state, catalog: catalog) }

        // Only eight Belt receipts are retained. Restrict both lists to
        // their shared history depth before merging, excluding pinned extras.
        let voyages = state.ledger.voyages.prefix(8).map { Run($0, state: state) }
        let shifts = state.beltReceipts.prefix(8).map { Run($0) }
        recent = Array((voyages + shifts).sorted { $0.arrived < $1.arrived }.suffix(8))

        // Future approvals are ceilings. Never deduct them from assets, or
        // include the departure that was already paid when boarding.
        if let run = state.orders.active {
            switch run.instruction {
            case .standing(let terms):
                let remaining = terms.trips - run.index - (run.journey == nil ? 0 : 1)
                orderLimit = Int(clamping: Int128(remaining) * Int128(terms.maximumSpend))
            case .purchase(let order):
                orderLimit = order.maximumSpend
            case .route(let legs):
                let first = run.index + (run.journey == nil ? 0 : 1)
                orderLimit = Int(clamping: legs.dropFirst(first).reduce(Int128(0)) { $0 + Int128($1.maximumSpend) })
            }
        } else {
            orderLimit = 0
        }
    }
}
