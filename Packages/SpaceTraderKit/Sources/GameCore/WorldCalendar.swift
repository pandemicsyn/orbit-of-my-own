import Foundation
import OrbitalMechanics

/// Slots are indexed from the first delivery, never from the last UI tick.
/// Different decks keep research rare, labor stories local and system
/// bulletins far enough apart that two solar emergencies cannot overlap.
public struct WorldCalendar: Codable, Equatable, Sendable {
    public let epoch: GameTime
    public let seed: UInt64
    public internal(set) var history: [WorldEvent] = []
    var index = 0

    // Twelve 16-slot decks make one full weather cycle. A large unattended
    // time jump can skip cycles only if the entire physical state repeats.
    static let cycle = 192
    static let cycleSeconds = Int64(cycle) * 460 * CoreLoopCommandHandler.gameDaySeconds
    private var slot: Int { index % Self.cycle }

    struct CommercialSlot {
        let index: Int
        let date: GameTime
        let kind: WorldEventKind
    }

    func commercialSlot(at position: Int) -> CommercialSlot? {
        guard position >= 6, position % 8 == 6 else { return nil }
        var copy = self
        copy.index = position
        guard let date = copy.nextAnnouncement, let kind = copy.deck.first else { return nil }
        return CommercialSlot(index: position, date: date, kind: kind)
    }

    func availableSlots(through limit: GameTime) -> [CommercialSlot] {
        var position = index + (14 - index % 8) % 8
        var result: [CommercialSlot] = []
        while let next = commercialSlot(at: position), next.date < limit {
            result.append(next)
            position += 8
        }
        return result
    }

    public var nextAnnouncement: GameTime? {
        guard (0..<1_000_000_000_000).contains(index) else { return nil }
        let offset: Int
        switch index {
        case 0: offset = 0
        case 1: offset = 180
        case 2: offset = 420
        default: offset = index * 460 - 480 + roll(161, salt: 1) - 80
        }
        let result = epoch.addingDays(offset)
        return result.elapsedSeconds < Int64.max ? result : nil
    }

    /// SplitMix64, keyed by edition. No randomized Swift hash values, wall
    /// time, order-dependent dictionary iteration or mutable RNG cursor.
    private func roll(_ count: Int, salt: Int, edition: Int? = nil) -> Int {
        var z = seed &+ UInt64(edition ?? slot) &* 0x9E3779B97F4A7C15 &+ UInt64(salt) &* 0xD1B54A32D192ED03
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return Int((z ^ (z >> 31)) % UInt64(count))
    }

    private var deck: [WorldEventKind] {
        if index % 4 == 2 {
            if index % 8 == 2 { return [.storm] }
            let reverse = roll(2, salt: 3, edition: slot / 16) == 1
            return [(index % 16 == 6) == reverse ? .scrap : .relay]
        }
        if index % 8 == 4 {
            let research: [WorldEventKind] = [.printer, .foundry, .orchard]
            let offset = roll(3, salt: 4, edition: 0)
            return (0..<3).map { research[(offset + index / 8 + $0) % 3] }
        }
        var local: [WorldEventKind] = [.conveyor, .dust, .strike, .lift, .ice, .yard, .convoy, .heat, .festival, .migration]
        // Introduce repair, weather and labor in the opening season. Shuffle
        // subsequent decks, favoring the longest-absent local stories.
        let fixed = index < 16 ? 4 : 0
        for position in stride(from: local.count - 1, to: fixed, by: -1) {
            local.swapAt(position, fixed + roll(position - fixed + 1, salt: 10 + position, edition: slot / 16))
        }
        let played = Set(history.prefix(index % 16).map(\.kind))
        let recent = history.filter { $0.scope != .system && !$0.kind.isBreakthrough }.prefix(5).map(\.kind)
        return local.sorted { lhs, rhs in
            // Exhaust eligible new stories before repeating a familiar one.
            if played.contains(lhs) != played.contains(rhs) { return !played.contains(lhs) }
            return (recent.firstIndex(of: lhs) ?? 10) > (recent.firstIndex(of: rhs) ?? 10)
        }
    }

    private func choose(in state: GameState, catalog: GameCatalog) -> WorldStory? {
        let now = state.currentTime
        for kind in deck {
            let editions = catalog.stories.filter { story in
                guard story.kind == kind, story.lead > 0, story.duration >= 45, story.recovery > 0,
                      index >= 3 || story.source == nil,
                      !state.supplyDecisions.contains(where: { $0.id == story.supplyProgram }),
                      story.supplyProgram == nil || story.supplyProgram != state.pendingCommission?.story.supplyProgram,
                      !story.impacts.isEmpty, story.impacts.allSatisfy({ impact in
                          catalog.stations[impact.station]?.marketRules[impact.commodity] != nil
                      }) else { return false }
                return !history.contains { previous in
                    if previous.kind == kind && previous.endsAt.addingDays(720) > now { return true }
                    guard previous.endsAt > now else { return false }
                    if story.scope == .system || previous.scope == .system { return story.scope == previous.scope }
                    return story.impacts.contains { previous.affects($0.station, $0.commodity) }
                }
            }
            if editions.isEmpty { continue }
            if let program = editions.first(where: { $0.supplyProgram != nil }) { return program }
            if kind == .convoy {
                // Only divert the convoy if stores really are low. A captain
                // who replenished that port can send it somewhere else.
                let candidates = editions.compactMap { story -> (WorldStory, Int)? in
                    guard let item = story.impacts.first,
                          let stock = state.markets[item.station]?.listings[item.commodity]?.stockMilli,
                          let target = catalog.stations[item.station]?.marketRules[item.commodity]?.targetStock,
                          target > 0, stock / target < 700 else { return nil }
                    return (story, stock / target)
                }
                if let lowest = candidates.min(by: { $0.1 < $1.1 }) { return lowest.0 }
                continue
            }
            return editions[roll(editions.count, salt: 5)]
        }
        return nil
    }

    mutating func issue(in state: GameState, catalog: GameCatalog, reserved: WorldStory? = nil) {
        defer { index += 1 }
        let now = state.currentTime
        guard let story = reserved ?? choose(in: state, catalog: catalog) else { return }
        let id = "wire.\(story.kind.rawValue).\(now.elapsedSeconds)"
        let start = now.addingDays(story.lead)
        let duration = story.kind == .conveyor ? story.duration : story.duration * (90 + roll(21, salt: 6)) / 100
        let recovery = start.addingDays(duration)
        let end = recovery.addingDays(story.recovery)
        guard start < recovery, recovery < end else { return }
        let grades = [("C · Minor", 135), ("M · Strong", 270), ("X · Severe", 480), ("X+ · Extreme", 690)]
        let flare = grades[roll(grades.count, salt: 7)]
        let impacts = story.impacts.map { original -> MarketImpact in
            var impact = original
            impact.openingBid = try? state.pricing(at: impact.station, for: impact.commodity, catalog: catalog).bid
            if story.kind == .storm, let body = catalog.stations[impact.station]?.body,
               let distance = catalog.bodies[body]?.orbit.semiMajorAxisAU, distance.isFinite, (0...100).contains(distance) {
                // Exposure and the order of reserve calls follow orbital
                // distance. Delays are logistics, not light travel time.
                let radius = Int((distance * 1_000).rounded())
                impact.demand = flare.1 * 800 / (400 + radius)
                // The Jovian relay passes the warning to the outer yards.
                // Keep calls distinct even during the shortest storm.
                let handoff = 5_440
                impact.delay = radius <= handoff ? radius / 32 : min(300, handoff / 32 + (radius - handoff) / 200)
            } else if story.kind.isBreakthrough {
                impact.batch = impact.batch * (90 + roll(21, salt: 8)) / 100
            }
            return impact
        }
        var event = WorldEvent(
            id: id, source: story.source, supplyProgram: story.supplyProgram,
            kind: story.kind, scope: story.scope, headline: story.title,
            report: story.report, update: story.update, resolution: story.resolution,
            intensity: story.kind == .storm ? flare.0 : nil,
            announcedAt: now, startsAt: start, recoversAt: recovery, endsAt: end, impacts: impacts
        )
        // A sister order can accelerate repairs. Even the quickest possible
        // repair must leave the other contracts valid through their cutoff.
        let maxRepair = story.orders.reduce(0) { $0 + $1.repairDays }
        for request in story.orders {
            let days = story.lead + duration - max(0, maxRepair - request.repairDays)
            if let offer = request.fund(in: state, catalog: catalog, eventID: id, days: days) {
                event.orders.append(offer)
                event.repairDays[offer.id] = request.repairDays
            }
        }
        history.insert(event, at: 0)
        if history.count > 24 { history.removeLast() }
    }
}

extension ResponseOrder {
    func fund(in state: GameState, catalog: GameCatalog, eventID: String, days: Int) -> FreightOffer? {
        let ready = state.currentTime.addingDays(15)
        guard days > 30, quantity > 0, payment > 0, bonus >= 0,
              !state.liveEvents.contains(where: { event in
                  event.kind == .strike && event.affects(origin, commodity) && event.phase(at: state.currentTime) == .active
              }),
              let seller = try? state.pricing(at: origin, for: commodity, catalog: catalog),
              let buyer = try? state.pricing(at: destination, for: commodity, catalog: catalog),
              seller.listing.stock >= quantity, buyer.warehouseRoom >= quantity,
              below.map({ buyer.listing.stock < $0 }) ?? true,
              let pickup = try? state.projectedPricing(at: origin, for: commodity, on: ready, catalog: catalog),
              let receiving = try? state.projectedPricing(at: destination, for: commodity, on: ready, catalog: catalog),
              receiving.warehouseRoom >= quantity,
              let load = try? pickup.order(.buy, commodity: commodity, quantity: quantity),
              let pump = catalog.stations[origin]?.services.propellantUnitPrice, pump > 0,
              let size = catalog.commodities[commodity]?.cargoUnitsPerItem, size > 0 else { return nil }

        // Quote an actual loaded, stock hull with a full tank and fifteen
        // days to load. A late or out-of-range transfer gets no appropriation.
        let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
        let id = ShipID(rawValue: "wire.dispatch")
        let cutoff = state.currentTime.addingDays(days - 15)
        let models = catalog.hulls.values.sorted { ($0.price, $0.id.rawValue) < ($1.price, $1.id.rawValue) }
        for hull in models where hull.availability(at: state.currentTime) != .announced {
            var ship = hull.stockShip(id: id, serial: 0)
            guard catalog.availableVolume(on: ship, for: commodity) / size >= quantity else { continue }
            ship.lots = load.lots
            let source = GameState(
                currentTime: ready, player: PlayerState(credits: 0, ownedShips: [id: ship], activeShip: id, currentStation: origin),
                markets: state.markets, activeJourney: nil
            )
            for burn in hull.burns {
                guard let quote = try? planner.quote(
                    destination: destination, burnProfile: burn, ship: id, state: source, catalog: catalog, searchForWindow: false
                ), quote.feasibility == .feasible, quote.arrivalElapsedSeconds <= cutoff.elapsedSeconds else { continue }
                let flight = (quote.arrivalElapsedSeconds - state.currentTime.elapsedSeconds) / CoreLoopCommandHandler.gameDaySeconds
                let priority = min(days - 1, max(Int(flight) + 15, days / 2))
                // The buyer may spend up to 50% extra to cover unfavorable
                // geometry. Freeze the appropriation once, before listing.
                let expense = Int128(load.total) + Int128(quote.fuelRequired) * Int128(pump)
                guard let floor = Int(exactly: expense + Int128(payment / 10)),
                      Int128(floor) <= Int128(payment) * 3 / 2 else { continue }
                let lane = FreightLane(
                    name, id: self.id, from: origin, to: destination, cargo: commodity, quantity: quantity,
                    payment: max(payment, floor), days: days, earlyDays: (priority + days) / 2, earlyBonus: bonus / 2,
                    priorityDays: priority, priorityBonus: bonus
                )
                return FreightOffer(lane: lane, time: state.currentTime, eventID: eventID)
            }
        }
        return nil
    }
}
