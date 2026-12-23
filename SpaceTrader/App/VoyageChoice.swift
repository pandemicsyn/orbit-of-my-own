import Foundation
import GameCore
import OrbitalMechanics

// MARK: - Requests from the desks

/// A request that would move, replace or drop planned work, or that can't
/// share a leg with it. The plan is untouched until the captain picks one
/// of the offered options.
struct VoyageChoice: Equatable, Identifiable {
    enum Kind: Equatable {
        /// The request is for a port that isn't on the route.
        case destination
        /// Another contract or party for a stop already on the route.
        case sameStop
        /// Work that can only fly direct, or a party, for a later stop.
        case laterStop
        /// The plan was made at another port.
        case stale
        /// The request can't share its leg with the planned work: a
        /// charter, too many seats or too many bags. ``reason`` says which.
        case conflict
        /// On the leg's planned burn the request's work arrives late.
        case burn
        /// A suggestion with no new work for the plan's next stop, flown on
        /// another burn or with another sale. The plan stays unless the
        /// captain takes the suggestion's terms.
        case suggestion
        /// A job the plan carries was re-posted on other terms. Only the
        /// posting changes, on its own stop; ``reason`` names the terms.
        case newTerms
        /// The save refused the change. Nothing changed; ``reason`` says why.
        case refused
    }

    enum Option: String, CaseIterable, Identifiable {
        /// Leave the plan as it is.
        case keep
        /// Remove the listed work and plan the request instead.
        case replace
        /// Fly to the requested port first. Freight signed here still goes
        /// to its own port.
        case stopFirst
        /// Continue to the requested port after the last stop.
        case stopAfter
        /// Make the requested later stop the next one.
        case flyFirst
        /// Keep the old plan's later stops, flown from this port.
        case continueHere
        /// Add the work and fly the leg on the request's burn instead.
        case adoptBurn
        /// Fly the next stop on the suggestion's burn and sale.
        case adoptSuggestion
        /// Put the re-posted job's terms on the stop that carries it.
        case useNewTerms
        var id: String { rawValue }
    }

    /// One option's result, or why it can't be offered. `removes` lists, in
    /// words, everything the option drops or moves.
    enum Outcome: Equatable {
        case plan(VoyageItinerary?, removes: [String])
        case unavailable(String)
    }

    let id: UUID
    let kind: Kind
    let ship: ShipID
    /// Where the ship is docked now.
    let port: StationID
    let request: PlannerIntent
    let target: StationID
    let current: VoyageDraft
    /// Free cargo aboard when the request was made.
    let held: [CommodityID: Int]
    /// Every option the dialog lists or explains, in order.
    let outcomes: [(Option, Outcome)]
    /// Why the request can't simply join, for a conflict, a late burn or a
    /// refusal.
    var reason: String?

    var options: [Option] {
        outcomes.compactMap { option, outcome in if case .plan = outcome { option } else { nil } }
    }

    var unavailable: [(Option, String)] {
        outcomes.compactMap { option, outcome in if case .unavailable(let why) = outcome { (option, why) } else { nil } }
    }

    func outcome(_ option: Option) -> Outcome? { outcomes.first { $0.0 == option }?.1 }

    static func == (a: VoyageChoice, b: VoyageChoice) -> Bool { a.id == b.id }
}

enum VoyageProposal: Equatable {
    /// The request merged without changing other work. Nil clears the plan.
    case applied(VoyageItinerary)
    case choose(VoyageChoice)
    /// The request only opens the plan.
    case unchanged
}
