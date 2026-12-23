import Foundation
import GameCore
import OrbitalMechanics

/// What a route edit removes and changes, in words, for the confirmation
/// the captain answers before anything is saved.
struct RouteEdit: Equatable {
    var removed: [String] = []
    var notes: [String] = []
    var isEmpty: Bool { removed.isEmpty && notes.isEmpty }
}

// MARK: - Route edits that keep work

extension VoyageDraft {
    /// The dock call the leg at `index` departs from: nil for this berth,
    /// otherwise the key of the stop that arrived there. Goods and waits are
    /// instructions for a dock call, so they stay with it when stops move.
    func departureVisit(_ index: Int) -> Int? { index == 0 ? nil : stops[safe: index - 1]?.key }

    /// After a reorder, insert or removal, keep every instruction where the
    /// captain set it. Goods and waits stay with their dock call and go to
    /// whichever leg now leaves it; caps, reserves, burns, sales, departure
    /// rules and retries stay on their own leg. A job or party whose leg no
    /// longer suits it moves to a leg that leaves its port, the same dock
    /// call first; anything that can't be placed stays, and
    /// ``breaks(_:_:)`` names it. Every move and drop is listed for the
    /// captain's confirmation. Nothing is silently merged or overwritten.
    mutating func rehome(from old: VoyageDraft, _ state: GameState, _ catalog: GameCatalog) throws -> RouteEdit {
        var stops = itinerary.stops
        let ports = itinerary.ports
        var edit = RouteEdit()
        let alive = Set(stops.map(\.key))
        var departing: [Int?: Int] = [:]
        for index in stops.indices { departing[departureVisit(index)] = index }

        // Goods and waits: the dock call's own.
        for index in stops.indices {
            stops[index].purchases = []
            stops[index].waitSeconds = 0
        }
        for (oldIndex, was) in old.stops.enumerated() where !was.purchases.isEmpty || was.waitSeconds > 0 {
            let visit = old.departureVisit(oldIndex)
            let port = old.itinerary.ports[oldIndex]
            let at = catalog.portName(port)
            let wait = GameTimeText.interval(was.waitSeconds)
            if visit.map(alive.contains) ?? true, let index = departing[visit] {
                stops[index].purchases = was.purchases
                stops[index].waitSeconds = was.waitSeconds
                guard stops[index].key != was.key else { continue }
                let to = catalog.portName(stops[index].port), from = catalog.portName(was.port)
                if !was.purchases.isEmpty {
                    let goods = was.purchases.map { "\($0.quantity) × \(catalog.good($0.item).lowercased())" }.joined(separator: ", ")
                    var note = "Buying \(goods) at \(at) now loads for the leg to \(to) instead of \(from)."
                    if alive.contains(was.key), let cap = was.maximumSpend {
                        note += " The \(cap.credits) cap stays on the leg to \(from)."
                    }
                    if let cap = stops[index].maximumSpend { note += " The leg to \(to) keeps its own \(cap.credits) cap." }
                    edit.notes.append(note)
                }
                if was.waitSeconds > 0 {
                    edit.notes.append("The \(wait) wait at \(at) now comes before the leg to \(to) instead of \(from).")
                }
            } else {
                edit.removed += was.purchases.map { old.purchaseName($0, at: port, catalog) }
                if was.waitSeconds > 0 { edit.removed.append("the \(wait) wait at \(at)") }
            }
        }
        if let was = old.first, let now = stops.first, was.key != now.key, was.departure != now.departure {
            edit.notes.append("The first leg, now to \(catalog.portName(now.port)), leaves \(Self.departureRule(now.departure)) by its own setting, not \(Self.departureRule(was.departure)).")
        }

        // Work: each job and party on a leg that leaves where it signs or boards.
        var jobs: [(job: FreightOffer, home: Int, visit: Int?)] = []
        var parties: [(cabin: CabinReservation, home: Int, visit: Int?)] = []
        for index in stops.indices {
            let from = ports[index]
            let visit = old.itinerary.index(of: stops[index].key).map { old.departureVisit($0) } ?? departureVisit(index)
            if let offer = stops[index].offer, offer.origin != from || offer.destination != stops[index].port {
                jobs.append((offer, index, visit))
                stops[index].offer = nil
            }
            // A pickup bound for this stop's own port becomes its direct job.
            for job in stops[index].through where job.origin != from || !ports[(index + 2)...].contains(job.destination) {
                jobs.append((job, index, visit))
            }
            stops[index].through.removeAll { job in jobs.contains { $0.job.id == job.id } }
            if let cabin = stops[index].cabin, cabin.origin != from || cabin.destination != stops[index].port {
                parties.append((cabin, index, visit))
                stops[index].cabin = nil
            }
        }
        // Clear first so no intermediate state holds a job twice.
        let stripped = stops
        for index in stripped.indices { try itinerary.update(at: index) { $0 = stripped[index] } }
        for (job, home, visit) in jobs {
            let legs = stops.indices.filter { ports[$0] == job.origin && stops[$0...].contains { $0.port == job.destination } }
            let leg = legs.first { departureVisit($0) == visit } ?? legs.first
            let direct = state.throughFreightIssue(job, catalog: catalog)
            if let leg, stops[leg].port == job.destination, stops[leg].offer == nil {
                stops[leg].offer = job
            } else if let leg, direct == nil {
                stops[leg].through.append(job)
                if leg != home || old.stop(stops[leg].key)?.through.contains(where: { $0.id == job.id }) != true {
                    edit.notes.append("\(job.lane.name) still signs at \(catalog.portName(job.origin)) and rides through to \(catalog.portName(job.destination)).")
                }
            } else {
                // Left where it was: the plan flags it for the captain.
                if stops[home].offer == nil, stops[home].port == job.destination { stops[home].offer = job }
                else { stops[home].through.append(job) }
            }
        }
        for (cabin, home, visit) in parties {
            let legs = stops.indices.filter { ports[$0] == cabin.origin && stops[$0].port == cabin.destination && stops[$0].cabin == nil }
            stops[(legs.first { departureVisit($0) == visit } ?? legs.first) ?? home].cabin = cabin
        }
        // "The latest departure for its job" needs that job on the leg.
        // A leg whose direct job moved away leaves as soon as it may, named.
        for index in stops.indices where stops[index].departure == .latest && stops[index].offer == nil {
            stops[index].departure = nil
            let from = catalog.portName(ports[index])
            edit.removed.append("leaving \(from) at the latest departure for its job: no job is signed for that leg now")
        }
        let placed = stops
        for index in placed.indices { try itinerary.update(at: index) { $0 = placed[index] } }
        return edit
    }

    /// Add a blank stop before the stop at `index`: an insertion before
    /// that stop's deliveries, which still reach it afterwards.
    mutating func insertStop(_ port: StationID, before index: Int, _ state: GameState, _ catalog: GameCatalog) throws -> RouteEdit {
        let old = self
        return try keepingAllowedBackups {
            try $0.itinerary.insert(port, at: index, burn: $0.stops[safe: index]?.burn ?? $0.burn)
            return try $0.rehome(from: old, state, catalog)
        }
    }

    /// Add a blank stop after the last one.
    mutating func extend(_ port: StationID) throws {
        try keepingAllowedBackups {
            try $0.itinerary.append(port, burn: $0.stops.last?.burn ?? $0.burn)
        }
    }

    /// Move a stop. Work stays with the port where it signs or boards;
    /// goods and waits with their dock call; limits with their leg.
    mutating func moveStop(_ key: Int, to target: Int, _ state: GameState, _ catalog: GameCatalog) throws -> RouteEdit {
        guard let index = itinerary.index(of: key) else { throw CommandRejection(reason: .invalidState, message: "This stop is no longer on the plan.") }
        let old = self
        return try keepingAllowedBackups {
            try $0.itinerary.move(from: index, to: target)
            return try $0.rehome(from: old, state, catalog)
        }
    }

    /// Remove a stop with the work bound for its port, its sale and its
    /// leg's own limits. Pickups for later ports, and the goods and wait of
    /// the dock call it left from, pass to the next leg, which now leaves
    /// that dock call. Goods and a wait set for the removed port's own dock
    /// call go, named. Returns everything removed and moved.
    mutating func removeStop(_ key: Int, _ state: GameState, _ catalog: GameCatalog) throws -> RouteEdit {
        guard let index = itinerary.index(of: key) else { throw CommandRejection(reason: .invalidState, message: "This stop is no longer on the plan.") }
        let old = self
        let stop = stops[index]
        let from = itinerary.ports[index]
        var removed: [String] = []
        if let offer = stop.offer { removed.append(Self.jobName(offer, catalog)) }
        if let cabin = stop.cabin { removed.append(Self.partyName(cabin, catalog)) }
        let carried = stop.through.filter { $0.destination != stop.port }
        removed += stop.through.filter { $0.destination == stop.port }.map { Self.jobName($0, catalog) }
        if index + 1 >= stops.count { removed += carried.map { Self.jobName($0, catalog) } }
        if let floor = stop.minimumSpotProceeds { removed.append(saleName(floor, of: stop, catalog)) }
        removed += legInstructionNames(on: key, catalog)
        var edit = try keepingAllowedBackups { draft -> RouteEdit in
            if index + 1 < draft.stops.count {
                let next = draft.stops[index + 1].key
                try draft.itinerary.update(at: index) { $0.through = [] }
                try draft.update(next) { leg in
                    leg.through += carried.filter { job in !leg.through.contains { $0.id == job.id } }
                }
            }
            try draft.itinerary.remove(at: index)
            guard !draft.itinerary.stops.isEmpty else {
                var gone = stop.purchases.map { old.purchaseName($0, at: from, catalog) }
                if stop.waitSeconds > 0 { gone.append("the \(GameTimeText.interval(stop.waitSeconds)) wait at \(catalog.portName(from))") }
                return RouteEdit(removed: gone)
            }
            return try draft.rehome(from: old, state, catalog)
        }
        edit.removed = removed + edit.removed
        return edit
    }
}

extension VoyageDraft {
    /// Run a route change with backup loads set aside, then put each back
    /// where the engine still allows one: the final stop, with no signed or
    /// passenger work. ``backupsLost(in:_:)`` names any that can't return.
    @discardableResult
    mutating func keepingAllowedBackups<Result>(_ change: (inout VoyageDraft) throws -> Result) throws -> Result {
        var backups: [Int: AlternateLoad] = [:]
        for index in stops.indices {
            guard case .adaptive(let load) = stops[index].response else { continue }
            backups[stops[index].key] = load
            try itinerary.update(at: index) { $0.response = nil }
        }
        let result = try change(&self)
        for (key, load) in backups {
            if let index = itinerary.index(of: key), AlternateLoad.allowed(on: index, of: self) {
                try itinerary.update(at: index) { $0.response = .adaptive(load) }
            }
        }
        return result
    }

    /// Backup loads this plan approves that `next` no longer does, named.
    func backupsLost(in next: VoyageDraft, _ catalog: GameCatalog) -> [String] {
        stops.compactMap { stop in
            guard case .adaptive(let load) = stop.response else { return nil }
            if case .adaptive(let kept)? = next.stop(stop.key)?.response, kept == load { return nil }
            // Name the rule this edit broke: a stop that is no longer last,
            // or one that now carries signed or passenger work.
            let why: String
            if let index = next.itinerary.index(of: stop.key) {
                why = index == next.stops.count - 1 ? "a stop with signed or passenger work can’t divert" : "only the final stop can divert"
            } else {
                why = "its stop is removed"
            }
            return "the backup load to \(catalog.portName(load.destination)) (\(why))"
        }
    }
}
