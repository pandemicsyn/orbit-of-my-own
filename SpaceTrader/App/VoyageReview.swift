import Foundation
import GameCore
import OrbitalMechanics

// MARK: - Live review

/// Compares one plan with the live dock and its engine quote. Nothing here
/// changes the plan. Each label says what is proposed, aboard, signed,
/// approved, changed or gone, at the stop where it applies.
struct VoyageReview {
    enum Status: Equatable {
        case proposed
        case partlyAboard(have: Int, need: Int)
        case aboard
        /// Signed when a later leg departs from another port.
        case later(StationID)
        case approved
        case changed(String)
        case expired(String)

        var label: String {
            switch self {
            case .proposed: "Planned"
            case .partlyAboard(let have, let need): "\(have)/\(need) aboard"
            case .aboard: "Goods aboard"
            case .later: "Signs later"
            case .approved: "On orders"
            case .changed: "Terms changed"
            case .expired: "No longer available"
            }
        }

        var blocksDeparture: Bool {
            switch self {
            case .changed, .expired: true
            default: false
            }
        }
    }

    struct Job: Identifiable {
        let key: Int
        let planned: FreightOffer
        let live: FreightOffer?
        let status: Status
        var id: String { planned.id }
    }

    struct Party: Identifiable {
        let key: Int
        let planned: CabinReservation
        let live: CabinReservation?
        let status: Status
        var id: Int { key }
    }

    let draft: VoyageDraft
    let quote: ItineraryQuote
    let jobs: [Job]
    let parties: [Party]
    let breaks: [PlanBreak]
    /// Stops approved as orders or in flight. They can't be edited here.
    let locked: Int
    /// Made at a port the hull is not at.
    let elsewhere: Bool

    var party: Party? { parties.first { $0.key == draft.first?.key } }
    /// Anything the captain must decide before the first leg flies.
    var blocked: Bool {
        elsewhere || !breaks.isEmpty || quote.stops.first?.issue != nil || quote.authorizationIssue(forFirst: 1) != nil
            || jobs.contains { $0.key == draft.first?.key && $0.status.blocksDeparture }
            || parties.contains { $0.key == draft.first?.key && $0.status.blocksDeparture }
    }
    var attention: Bool { blocked || quote.issue != nil }

    init(draft: VoyageDraft, quote: ItineraryQuote, state: GameState, catalog: GameCatalog, gate: [PassengerOffer]) {
        self.draft = draft
        self.quote = quote
        let port = state.position(of: draft.ship)?.station
        elsewhere = port != draft.origin && !(state.activeJourney?.ship == draft.ship)
        let here = !elsewhere && !state.isTravelling
        locked = state.lockedStops(for: draft.ship)
        breaks = draft.breaks(state, catalog)
        let ship = state.player.ownedShips[draft.ship]
        let now = state.currentTime
        let away = "Planned at \(catalog.portName(draft.origin))."
        var jobs: [Job] = []
        var parties: [Party] = []
        // Free units aboard each first-leg job would take, in signing order.
        let shares = draft.first?.heldShares(from: ship?.freeCargo ?? [:]) ?? [:]
        for (index, stop) in draft.stops.enumerated() {
            let approved = index < locked
            let from = draft.itinerary.ports[index]
            for planned in stop.jobs {
                let status: Status
                var live: FreightOffer?
                if approved {
                    status = .approved
                } else if index > 0 || from != draft.origin {
                    status = .later(from)
                } else if !here {
                    status = .expired(away)
                } else {
                    live = state.board.offers.first { $0.id == planned.id }
                    if let live, !live.isOpen(at: now) {
                        status = .expired("Signing closed \(GameTimeText.deadline(live.acceptUntil)).")
                    } else if live == nil {
                        status = planned.acceptUntil < now
                            ? .expired("Signing closed \(GameTimeText.deadline(planned.acceptUntil)).")
                            : .expired("The posting left the board.")
                    } else if let live, live != planned {
                        status = .changed("Now \(live.lane.payment.credits), due \(GameTimeText.day(live.dueAt)).")
                    } else {
                        let have = shares[planned.id, default: 0]
                        status = have >= planned.quantity ? .aboard
                            : have > 0 ? .partlyAboard(have: have, need: planned.quantity) : .proposed
                    }
                }
                jobs.append(Job(key: stop.key, planned: planned, live: live, status: status))
            }
            if let planned = stop.cabin {
                let status: Status
                var live: CabinReservation?
                if approved {
                    status = .approved
                } else if index > 0 {
                    status = .later(from)
                } else if !here {
                    status = .expired(away)
                } else {
                    live = gate.first { $0.id == planned.destination }?.reserving(planned.partyIDs)
                    if live == nil { status = .expired("The group left the gate.") }
                    else if live != planned { status = .changed("The gate changed this group’s terms.") }
                    else { status = .proposed }
                }
                parties.append(Party(key: stop.key, planned: planned, live: live, status: status))
            }
        }
        self.jobs = jobs
        self.parties = parties
    }

    /// Payments the quote promises at this stop. Work whose posting closed
    /// or changed promises nothing until the captain repairs it.
    func deliveries(at index: Int) -> [ItineraryQuote.Commitment] {
        quote.commitments.filter { item in
            guard case .delivered(let at) = item.status, at == index else { return false }
            return !jobs.contains { $0.id == item.offer.id && $0.status.blocksDeparture }
        }
    }

    /// A stop's problem in words, naming the stop and its port: its own
    /// reason, or the earlier stop it waits on.
    func stopIssue(_ index: Int, _ catalog: GameCatalog) -> String? {
        guard let stop = quote.stops[safe: index], let issue = stop.issue ?? stop.limits?.issue else { return nil }
        if let earlier = quote.stops.prefix(index).first(where: { $0.issue != nil }) {
            return "Stop \(index + 1), \(catalog.portName(stop.port)), waits on stop \(earlier.index + 1), \(catalog.portName(earlier.port))."
        }
        return "Stop \(index + 1), \(catalog.portName(stop.port)): \(issue.message)"
    }

    /// The party leaving the ship at this stop, unless its booking lapsed.
    func disembarking(at index: Int) -> CabinReservation? {
        guard let stop = draft.stops[safe: index], let cabin = stop.cabin else { return nil }
        return parties.contains { $0.key == stop.key && $0.status.blocksDeparture } ? nil : cabin
    }

    /// One line for the dock strip: route, then work in order.
    func summary(_ catalog: GameCatalog) -> String {
        var parts: [String] = []
        if !draft.ports.isEmpty { parts.append(draft.ports.map { catalog.portName($0) }.joined(separator: " → ")) }
        if !jobs.isEmpty { parts.append(jobs.count == 1 ? "1 job" : "\(jobs.count) jobs") }
        for party in parties { parts.append(party.planned.partyLabel) }
        for goods in draft.goods { parts.append("buy \(goods.quantity) \(catalog.good(goods.item).lowercased())") }
        return parts.isEmpty ? "No destination yet" : parts.joined(separator: " · ")
    }
}
