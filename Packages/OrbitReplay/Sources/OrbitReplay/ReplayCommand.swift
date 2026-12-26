import Foundation
import GameCore
import OrbitalMechanics

/// One `GameCommand`, as a trace stores it.
///
/// Every case mirrors a `GameCommand` case with labeled, `Codable` engine
/// values. Both conversions switch exhaustively, so a new or changed engine
/// command fails to compile here instead of being skipped.
///
/// Three commands carry quotes that are not `Codable` engine values:
/// `.service`, `.install` and `.purchase`. They are stored as the request the
/// UI made, and the engine quotes them again on replay, as the app does
/// before a press. `ReplayRecorder` records them only when that re-quote is
/// identical to the command the game received.
public enum ReplayCommand: Codable, Equatable, Sendable {
    case signLicense(license: CaptainLicense)
    case readCaptainLog
    case saveFor(hull: ShipHullID?)
    case sendPostcard
    case buy(commodity: CommodityID, quantity: Int, station: StationID, ship: ShipID)
    case sell(commodity: CommodityID, quantity: Int, station: StationID, ship: ShipID)
    case refuel(units: Int, station: StationID, ship: ShipID)
    case depart(destination: StationID, burnProfile: BurnProfile, ship: ShipID)
    case startBeltShift(shift: BeltShift)
    case carryPassengers(cabin: CabinReservation, burn: BurnProfile, maximumFuelCost: Int, ship: ShipID)
    case signAndDepart(offer: String, burnProfile: BurnProfile, ship: ShipID)
    case departVoyage(selection: VoyageSelection, ship: ShipID)
    case departItinerary(itinerary: VoyageItinerary, ship: ShipID)
    case releaseFreight(consignment: ConsignmentID, ship: ShipID)
    case scheduleItinerary(itinerary: VoyageItinerary, legs: Int, ship: ShipID)
    case editVoyagePlan(itinerary: VoyageItinerary?, ship: ShipID, revision: Int)
    case flyVoyagePlan(ship: ShipID, revision: Int)
    case approveVoyagePlan(ship: ShipID, legs: Int, revision: Int)
    case saveStandingPreset(orders: StandingOrders, name: String, replacing: StandingPreset.Version?)
    case deleteStandingPreset(version: StandingPreset.Version)
    case sponsoredDeparture(destination: StationID, waitUntil: GameTime?, ship: ShipID)
    case sellArrivalCargo(journey: JourneyID, bids: [CargoSale]?, after: Int?)
    case surrender(commodity: CommodityID, quantity: Int, station: StationID, ship: ShipID)
    case convertEdition(FactoryEdition, ship: ShipID)
    case customize(ship: ShipID, name: String, livery: ShipLivery)
    /// Re-quoted with `GameState.serviceQuote(for:catalog:)`.
    case service(ship: ShipID)
    /// Re-quoted with `GameState.outfitQuote(_:for:catalog:)`.
    case install(ship: ShipID, fit: ShipPlanFit)
    case refit(fitting: UtilityFitting?, ship: ShipID)
    case park(ship: ShipID)
    case board(ship: ShipID)
    /// Re-quoted with `GameState.purchaseQuote`.
    case purchase(request: PurchaseRequest)
    case book(quote: TicketQuote)
    case cancelPassage(ticket: Int)
    case setPaused(paused: Bool)
    case schedule(instruction: TradeInstruction, ship: ShipID)
    case cancelOrders
    case setAsideHeldRoute(run: OrderRun)
    case watch(watch: PriceWatch)
    case removeWatch(watch: PriceWatch)
    case readOrders
    case reviewSupply
    case declineSupply(id: String)
    case declineCampaign(id: String, step: String)
    case advanceTime(to: GameTime)

    /// The dealer terms a captain asked for: a new hull or a listed used
    /// ship, with an optional trade-in.
    public struct PurchaseRequest: Codable, Equatable, Sendable {
        public var hull: ShipHullID?
        public var listing: ShipID?
        public var tradeIn: ShipID?
        public var includingEquipment: Bool

        public init(hull: ShipHullID? = nil, listing: ShipID? = nil, tradeIn: ShipID? = nil, includingEquipment: Bool = false) {
            self.hull = hull
            self.listing = listing
            self.tradeIn = tradeIn
            self.includingEquipment = includingEquipment
        }
    }

    /// The engine command name, stable across payload changes.
    public var name: String {
        switch self {
        case .signLicense: "signLicense"
        case .readCaptainLog: "readCaptainLog"
        case .saveFor: "saveFor"
        case .sendPostcard: "sendPostcard"
        case .buy: "buy"
        case .sell: "sell"
        case .refuel: "refuel"
        case .depart: "depart"
        case .startBeltShift: "startBeltShift"
        case .carryPassengers: "carryPassengers"
        case .signAndDepart: "signAndDepart"
        case .departVoyage: "departVoyage"
        case .departItinerary: "departItinerary"
        case .releaseFreight: "releaseFreight"
        case .scheduleItinerary: "scheduleItinerary"
        case .editVoyagePlan: "editVoyagePlan"
        case .flyVoyagePlan: "flyVoyagePlan"
        case .approveVoyagePlan: "approveVoyagePlan"
        case .saveStandingPreset: "saveStandingPreset"
        case .deleteStandingPreset: "deleteStandingPreset"
        case .sponsoredDeparture: "sponsoredDeparture"
        case .sellArrivalCargo: "sellArrivalCargo"
        case .surrender: "surrender"
        case .convertEdition: "convertEdition"
        case .customize: "customize"
        case .service: "service"
        case .install: "install"
        case .refit: "refit"
        case .park: "park"
        case .board: "board"
        case .purchase: "purchase"
        case .book: "book"
        case .cancelPassage: "cancelPassage"
        case .setPaused: "setPaused"
        case .schedule: "schedule"
        case .cancelOrders: "cancelOrders"
        case .setAsideHeldRoute: "setAsideHeldRoute"
        case .watch: "watch"
        case .removeWatch: "removeWatch"
        case .readOrders: "readOrders"
        case .reviewSupply: "reviewSupply"
        case .declineSupply: "declineSupply"
        case .declineCampaign: "declineCampaign"
        case .advanceTime: "advanceTime"
        }
    }

    /// Mirror `command` as issued against `state`. Quote commands become the
    /// request that reproduces them; see `ReplayRecorder` for the check that
    /// the request quotes exactly the same terms.
    public init(_ command: GameCommand, state: GameState, catalog: GameCatalog) throws {
        switch command {
        case .signLicense(let license): self = .signLicense(license: license)
        case .readCaptainLog: self = .readCaptainLog
        case .saveFor(let hull): self = .saveFor(hull: hull)
        case .sendPostcard: self = .sendPostcard
        case .buy(let commodity, let quantity, let station, let ship):
            self = .buy(commodity: commodity, quantity: quantity, station: station, ship: ship)
        case .sell(let commodity, let quantity, let station, let ship):
            self = .sell(commodity: commodity, quantity: quantity, station: station, ship: ship)
        case .refuel(let units, let station, let ship): self = .refuel(units: units, station: station, ship: ship)
        case .depart(let destination, let burn, let ship): self = .depart(destination: destination, burnProfile: burn, ship: ship)
        case .startBeltShift(let shift): self = .startBeltShift(shift: shift)
        case .carryPassengers(let cabin, let burn, let cap, let ship):
            self = .carryPassengers(cabin: cabin, burn: burn, maximumFuelCost: cap, ship: ship)
        case .signAndDepart(let offer, let burn, let ship): self = .signAndDepart(offer: offer, burnProfile: burn, ship: ship)
        case .departVoyage(let selection, let ship): self = .departVoyage(selection: selection, ship: ship)
        case .departItinerary(let itinerary, let ship): self = .departItinerary(itinerary: itinerary, ship: ship)
        case .releaseFreight(let id, let ship): self = .releaseFreight(consignment: id, ship: ship)
        case .scheduleItinerary(let itinerary, let legs, let ship):
            self = .scheduleItinerary(itinerary: itinerary, legs: legs, ship: ship)
        case .editVoyagePlan(let itinerary, let ship, let revision):
            self = .editVoyagePlan(itinerary: itinerary, ship: ship, revision: revision)
        case .flyVoyagePlan(let ship, let revision): self = .flyVoyagePlan(ship: ship, revision: revision)
        case .approveVoyagePlan(let ship, let legs, let revision): self = .approveVoyagePlan(ship: ship, legs: legs, revision: revision)
        case .saveStandingPreset(let orders, let name, let replacing):
            self = .saveStandingPreset(orders: orders, name: name, replacing: replacing)
        case .deleteStandingPreset(let version): self = .deleteStandingPreset(version: version)
        case .sponsoredDeparture(let destination, let waitUntil, let ship):
            self = .sponsoredDeparture(destination: destination, waitUntil: waitUntil, ship: ship)
        case .sellArrivalCargo(let journey, let bids, let after): self = .sellArrivalCargo(journey: journey, bids: bids, after: after)
        case .surrender(let commodity, let quantity, let station, let ship):
            self = .surrender(commodity: commodity, quantity: quantity, station: station, ship: ship)
        case .convertEdition(let edition, let ship): self = .convertEdition(edition, ship: ship)
        case .customize(let ship, let name, let livery): self = .customize(ship: ship, name: name, livery: livery)
        case .service(let quote): self = .service(ship: quote.ship.id)
        case .install(let quote): self = .install(ship: quote.ship.id, fit: quote.fit)
        case .refit(let fitting, let ship): self = .refit(fitting: fitting, ship: ship)
        case .park(let ship): self = .park(ship: ship)
        case .board(let ship): self = .board(ship: ship)
        case .purchase(let terms): self = .purchase(request: try Self.request(reproducing: terms, state: state, catalog: catalog))
        case .book(let quote): self = .book(quote: quote)
        case .cancelPassage(let ticket): self = .cancelPassage(ticket: ticket)
        case .setPaused(let paused): self = .setPaused(paused: paused)
        case .schedule(let instruction, let ship): self = .schedule(instruction: instruction, ship: ship)
        case .cancelOrders: self = .cancelOrders
        case .setAsideHeldRoute(let run): self = .setAsideHeldRoute(run: run)
        case .watch(let watch): self = .watch(watch: watch)
        case .removeWatch(let watch): self = .removeWatch(watch: watch)
        case .readOrders: self = .readOrders
        case .reviewSupply: self = .reviewSupply
        case .declineSupply(let id): self = .declineSupply(id: id)
        case .declineCampaign(let id, let step): self = .declineCampaign(id: id, step: step)
        case .advanceTime(let time): self = .advanceTime(to: time)
        }
    }

    /// The engine command for the current state. Throws the engine's own
    /// rejection when a quote command can no longer be quoted.
    public func command(in state: GameState, catalog: GameCatalog) throws -> GameCommand {
        switch self {
        case .signLicense(let license): .signLicense(license)
        case .readCaptainLog: .readCaptainLog
        case .saveFor(let hull): .saveFor(hull)
        case .sendPostcard: .sendPostcard
        case .buy(let commodity, let quantity, let station, let ship):
            .buy(commodity: commodity, quantity: quantity, station: station, ship: ship)
        case .sell(let commodity, let quantity, let station, let ship):
            .sell(commodity: commodity, quantity: quantity, station: station, ship: ship)
        case .refuel(let units, let station, let ship): .refuel(units: units, station: station, ship: ship)
        case .depart(let destination, let burn, let ship): .depart(destination: destination, burnProfile: burn, ship: ship)
        case .startBeltShift(let shift): .startBeltShift(shift)
        case .carryPassengers(let cabin, let burn, let cap, let ship):
            .carryPassengers(cabin, burn: burn, maximumFuelCost: cap, ship: ship)
        case .signAndDepart(let offer, let burn, let ship): .signAndDepart(offer: offer, burnProfile: burn, ship: ship)
        case .departVoyage(let selection, let ship): .departVoyage(selection, ship: ship)
        case .departItinerary(let itinerary, let ship): .departItinerary(itinerary, ship: ship)
        case .releaseFreight(let id, let ship): .releaseFreight(id, ship: ship)
        case .scheduleItinerary(let itinerary, let legs, let ship): .scheduleItinerary(itinerary, legs: legs, ship: ship)
        case .editVoyagePlan(let itinerary, let ship, let revision): .editVoyagePlan(itinerary, ship: ship, revision: revision)
        case .flyVoyagePlan(let ship, let revision): .flyVoyagePlan(ship: ship, revision: revision)
        case .approveVoyagePlan(let ship, let legs, let revision): .approveVoyagePlan(ship: ship, legs: legs, revision: revision)
        case .saveStandingPreset(let orders, let name, let replacing): .saveStandingPreset(orders, name: name, replacing: replacing)
        case .deleteStandingPreset(let version): .deleteStandingPreset(version)
        case .sponsoredDeparture(let destination, let waitUntil, let ship):
            .sponsoredDeparture(destination: destination, waitUntil: waitUntil, ship: ship)
        case .sellArrivalCargo(let journey, let bids, let after): .sellArrivalCargo(journey: journey, bids: bids, after: after)
        case .surrender(let commodity, let quantity, let station, let ship):
            .surrender(commodity: commodity, quantity: quantity, station: station, ship: ship)
        case .convertEdition(let edition, let ship): .convertEdition(edition, ship: ship)
        case .customize(let ship, let name, let livery): .customize(ship: ship, name: name, livery: livery)
        case .service(let ship): .service(try state.serviceQuote(for: ship, catalog: catalog))
        case .install(let ship, let fit): .install(try state.outfitQuote(fit, for: ship, catalog: catalog))
        case .refit(let fitting, let ship): .refit(fitting, ship: ship)
        case .park(let ship): .park(ship: ship)
        case .board(let ship): .board(ship: ship)
        case .purchase(let request): .purchase(try Self.quote(request, state: state, catalog: catalog))
        case .book(let quote): .book(quote)
        case .cancelPassage(let ticket): .cancelPassage(ticket: ticket)
        case .setPaused(let paused): .setPaused(paused)
        case .schedule(let instruction, let ship): .schedule(instruction, ship: ship)
        case .cancelOrders: .cancelOrders
        case .setAsideHeldRoute(let run): .setAsideHeldRoute(run)
        case .watch(let watch): .watch(watch)
        case .removeWatch(let watch): .removeWatch(watch)
        case .readOrders: .readOrders
        case .reviewSupply: .reviewSupply
        case .declineSupply(let id): .declineSupply(id)
        case .declineCampaign(let id, let step): .declineCampaign(id, step: step)
        case .advanceTime(let time): .advanceTime(to: time)
        }
    }

    private static func quote(_ request: PurchaseRequest, state: GameState, catalog: GameCatalog) throws -> ShipPurchase {
        switch (request.hull, request.listing) {
        case (let hull?, nil):
            return try state.purchaseQuote(for: hull, trading: request.tradeIn,
                                           includingEquipment: request.includingEquipment, catalog: catalog)
        case (nil, let listing?):
            return try state.purchaseQuote(listing: listing, trading: request.tradeIn,
                                           includingEquipment: request.includingEquipment, catalog: catalog)
        default:
            throw ReplayError.malformed("A purchase names exactly one of `hull` or `listing`.")
        }
    }

    /// The request whose quote equals `terms` exactly, or an error.
    private static func request(reproducing terms: ShipPurchase, state: GameState, catalog: GameCatalog) throws -> PurchaseRequest {
        for including in [false, true] {
            let request = terms.listing == nil
                ? PurchaseRequest(hull: terms.ship.hull, tradeIn: terms.tradeIn, includingEquipment: including)
                : PurchaseRequest(listing: terms.listing?.id, tradeIn: terms.tradeIn, includingEquipment: including)
            if (try? quote(request, state: state, catalog: catalog)) == terms { return request }
        }
        throw ReplayError.unrecordable("The purchase terms no longer match a live dealer quote, so they cannot be replayed exactly.")
    }
}
