import GameCore
import OrbitalMechanics
import SwiftUI

/// What a Flight control was drawn from: the boarded hull and its plan.
struct PlanShown: Equatable {
    let ship: ShipID?
    let draft: VoyageDraft?
}

/// A chart pick that leaves planned stops or signed freight behind.
struct FlightDetour {
    let port: StationID
    let plan: VoyageDraft
    /// The plan with the picked port flown first, every later stop and
    /// each owed port kept. Nil when the plan cannot take the detour.
    let detour: VoyageDraft?
    /// The plan replaced by one blank stop at the picked port, at the
    /// revision shown: same burn, reserve and spending cap, no work.
    let only: VoyageDraft?
    let notes: [String]
    let dropped: [StationID]
    /// Every job, party and purchase planning only the pick gives up.
    let droppedWork: [String]
    let signed: [(port: StationID, lots: [Consignment])]
    let catalog: GameCatalog

    /// Nil when the pick leaves nothing behind: no later stop and no
    /// signed freight owed anywhere else. Works on a copy; saves nothing.
    init?(to station: StationID, from plan: VoyageDraft, state: GameState, catalog: GameCatalog) {
        guard plan.destination != station else { return nil }
        let later = plan.ports.dropFirst().filter { $0 != station }
        let signed = Self.owed(state, ship: plan.ship).filter { $0.port != station }
        guard !signed.isEmpty || !later.isEmpty else { return nil }
        var next = plan
        var edit = RouteEdit()
        var refusal: String?
        do {
            // A port already later on the route moves up; any other is
            // inserted. Then every port still owed goes back on the end.
            if let key = plan.stops.dropFirst().first(where: { $0.port == station })?.key {
                edit = try next.moveStop(key, to: 0, state, catalog)
            } else {
                edit = try next.insertStop(station, before: 0, state, catalog)
            }
            for owed in signed where !next.ports.contains(owed.port) { try next.extend(owed.port) }
        } catch {
            refusal = (error as? CommandRejection)?.message ?? "The plan can’t take this detour."
        }
        port = station
        self.plan = plan
        detour = refusal == nil && next.ports.first == station ? next : nil
        // Work the reroute can't keep is named first, then what moved.
        let lost = edit.removed.isEmpty ? [] : ["Drops " + edit.removed.joined(separator: ", ") + "."]
        self.notes = refusal.map { [$0] } ?? lost + edit.notes + Self.changes(from: plan, to: next, catalog: catalog)
        dropped = plan.ports.filter { $0 != station }
        var single = VoyageItinerary(origin: plan.origin)
        var replacement: VoyageDraft?
        if (try? single.append(station, burn: plan.burn)) != nil, let first = plan.first,
           (try? single.update(at: 0, { stop in
               stop.fuelReserve = first.fuelReserve
               stop.maximumSpend = first.maximumSpend
               // A flexible departure is timing, not work: it stays.
               if case .flexible = first.response { stop.response = first.response }
           })) != nil {
            replacement = VoyageDraft(ship: plan.ship, itinerary: single, revision: plan.revision)
        }
        only = replacement
        // Work by name, then what else a blank stop gives up: any backup
        // load and the first leg's planned departure timing.
        var given = plan.stops.flatMap { plan.workNames(on: $0.key, catalog) }
        if let replacement { given += plan.backupsLost(in: replacement, catalog) }
        if let first = plan.first, first.departure != nil || first.waitSeconds != 0 || plan.itinerary.readyAt != nil {
            given.append("the first leg’s planned departure timing (it would leave now)")
        }
        droppedWork = given
        self.signed = signed
        self.catalog = catalog
    }

    /// Signed freight aboard a hull, by the port it is owed at.
    static func owed(_ state: GameState, ship: ShipID) -> [(port: StationID, lots: [Consignment])] {
        let held = state.consignments.filter { $0.ship == ship }
        return Dictionary(grouping: held, by: \.destination).sorted { $0.key.rawValue < $1.key.rawValue }
            .map { ($0.key, $0.value) }
    }

    /// Ports owed signed freight that the plan does not reach.
    static func unreached(_ state: GameState, plan: VoyageDraft?) -> [StationID] {
        guard let ship = plan?.ship ?? state.player.activeShip else { return [] }
        let route = Set(plan?.ports ?? [])
        return owed(state, ship: ship).map(\.port).filter { !route.contains($0) && $0 != state.player.currentStation }
    }

    /// What an edit costs that the captain didn't ask for: a backup load
    /// the new last stop can't divert to, or another leg's timing.
    static func changes(from plan: VoyageDraft, to next: VoyageDraft, catalog: GameCatalog) -> [String] {
        var lines = plan.backupsLost(in: next, catalog).map { "Drops " + $0 + "." }
        for stop in plan.stops {
            guard let moved = next.stop(stop.key) else { continue }
            if moved.departure != stop.departure || moved.waitSeconds != stop.waitSeconds {
                lines.append("The leg to \(catalog.portName(stop.port)) changes its departure timing.")
            }
        }
        return lines
    }

    /// Put each port still owed signed freight back at the end.
    static func addOwed(to plan: inout VoyageDraft, state: GameState) throws {
        for port in unreached(state, plan: plan) where !plan.ports.contains(port) { try plan.extend(port) }
    }

    private var name: String { catalog.portName(port) }

    var keepLabel: String {
        let rest = (detour?.ports.dropFirst()).map { $0.map { catalog.portName($0) }.joined(separator: " → ") } ?? ""
        return detour == nil ? "Detour unavailable" : "\(name), then \(rest)"
    }

    var replaceLabel: String { "Plan only \(name)" }

    var message: String {
        var lines: [String] = []
        for (port, lots) in signed {
            lines.append("Signed for \(catalog.portName(port)) and still owed there: \(OwedText.lots(lots, catalog: catalog)).")
        }
        if !dropped.isEmpty {
            lines.append("Planning only \(name) drops " + dropped.map { catalog.portName($0) }.joined(separator: ", ") + " from the plan"
                         + (droppedWork.isEmpty ? "." : ", with " + droppedWork.joined(separator: ", ") + "."))
        } else if !signed.isEmpty {
            lines.append("Planning only \(name) leaves that freight with no stop to deliver it.")
        }
        lines.append(contentsOf: notes)
        return lines.joined(separator: "\n")
    }
}
