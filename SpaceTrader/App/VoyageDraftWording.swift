import Foundation
import GameCore
import OrbitalMechanics

// MARK: - Work and instructions, named for confirmations

extension VoyageDraft {
    /// The work authored on a stop, named for a removal confirmation.
    func workNames(on key: Int, _ catalog: GameCatalog) -> [String] {
        guard let stop = stop(key) else { return [] }
        var names = stop.jobs.map { Self.jobName($0, catalog) }
        if let cabin = stop.cabin { names.append(Self.partyName(cabin, catalog)) }
        names += stop.purchases.map { purchaseName($0, at: itinerary.ports[itinerary.index(of: key) ?? 0], catalog) }
        if let floor = stop.minimumSpotProceeds { names.append(saleName(floor, of: stop, catalog)) }
        return names + instructionNames(on: key, catalog)
    }

    /// A job in full: its name, load, signing port and buyer.
    static func jobName(_ job: FreightOffer, _ catalog: GameCatalog) -> String {
        let charter = job.lane.exclusiveCabin ? ", \(job.lane.passenger?.name ?? "a guest")’s charter" : ""
        return "\(job.lane.name) (\(job.quantity) × \(catalog.good(job.commodity).lowercased()), signs at \(catalog.portName(job.origin)) for \(catalog.portName(job.destination))\(charter))"
    }

    /// Parties in full: every lead's name, where they board and leave.
    static func partyName(_ cabin: CabinReservation, _ catalog: GameCatalog) -> String {
        "\(cabin.parties.map(\.lead.name).joined(separator: ", ")) (\(seatCount(cabin.seats)), boards at \(catalog.portName(cabin.origin)) for \(catalog.portName(cabin.destination)))"
    }

    func purchaseName(_ buy: PurchaseLimit, at port: StationID, _ catalog: GameCatalog) -> String {
        let ceiling = buy.unitCeiling < VoyageItinerary.maximumQuantity ? " (at most \(buy.unitCeiling.credits) a unit)" : ""
        return "buying \(buy.quantity) × \(catalog.good(buy.item).lowercased()) at \(catalog.portName(port))\(ceiling)"
    }

    func saleName(_ floor: Int, of stop: ItineraryStop, _ catalog: GameCatalog) -> String {
        "the sale of \(stop.saleGoods(catalog)) at \(catalog.portName(stop.port))" + (floor > 0 ? " for at least \(floor.credits)" : "")
    }

    /// The captain's own instructions on a stop, named for a confirmation:
    /// its leg's limits, departure rule and retry, then the wait before it.
    func instructionNames(on key: Int, _ catalog: GameCatalog) -> [String] {
        guard let index = itinerary.index(of: key) else { return [] }
        let wait = stops[index].waitSeconds
        return legInstructionNames(on: key, catalog)
            + (wait > 0 ? ["the \(GameTimeText.interval(wait)) wait at \(catalog.portName(itinerary.ports[index]))"] : [])
    }

    static func departureRule(_ departure: StopDeparture?) -> String {
        switch departure {
        case .window?: "at the next window"
        case .latest?: "at the latest departure for its job"
        case nil: "as soon as it may"
        }
    }

    /// Limits that belong to a stop's own leg, named: cap, reserve,
    /// departure rule and retry. Its wait belongs to the dock call.
    func legInstructionNames(on key: Int, _ catalog: GameCatalog) -> [String] {
        guard let index = itinerary.index(of: key) else { return [] }
        let stop = stops[index]
        let from = catalog.portName(itinerary.ports[index])
        let leg = "the leg to \(catalog.portName(stop.port))"
        var names: [String] = []
        if let cap = stop.maximumSpend { names.append("the \(cap.credits) spending cap on \(leg)") }
        if stop.fuelReserve > 0 { names.append("the fuel reserve of \(stop.fuelReserve) on \(leg)") }
        if stop.departure != nil { names.append("leaving \(from) \(Self.departureRule(stop.departure))") }
        if case .flexible(let days)? = stop.response { names.append("retrying \(leg) for \(days) \(days == 1 ? "day" : "days")") }
        return names
    }
}
