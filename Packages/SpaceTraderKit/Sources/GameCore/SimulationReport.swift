/// What crossed a simulation boundary. One report per committed command, also
/// returned by dry runs. No observers run here. Consumers independently decide
/// how to present these facts and a rejected transaction publishes no changes.
///
/// Arrivals are lossless and in journey order. Order notices are the new part
/// of the captain's bounded log, newest first. `orderTotals` counts what the
/// orders did over the whole step, however many entries the log rotated out.
/// Other signals coalesce within a catch-up so an interrupted or connecting
/// flight never floods the UI.
public struct SimulationReport: Equatable, Sendable {
    public enum Signal: Hashable, Sendable {
        case clockChanged, pauseChanged, shipChanged, ordersChanged
        case departed, passageChanged, passageDeparted, beltChanged, oreLoaded
        case captainLog, correspondence, campaign, supply, commissions
        case boardRefreshed, news, localNews
    }

    public enum Qualification: Equatable, Sendable {
        case band(ShipTier)
        case endorsement(MerchantEndorsement)
    }

    public private(set) var qualifications: [Qualification] = []
    public private(set) var signals: Set<Signal> = []
    public private(set) var arrivals: [GameEvent]
    public private(set) var notices: [OrderEntry] = []
    public private(set) var settlements: [StationID] = []
    /// Departures, landings, money by kind and net that running orders
    /// recorded during this step. Nil when they recorded none. One catch-up
    /// and the same span split across several reports add up the same.
    public private(set) var orderTotals: OrderTotals?

    public init(arrivals: [GameEvent] = []) { self.arrivals = arrivals }

    public func contains(_ signal: Signal) -> Bool { signals.contains(signal) }
    public func reported(_ kind: OrderEntry.Kind) -> Bool { notices.contains { $0.kind == kind } }

    /// Ordinary clock drift and predictable rotations are replayable. Save
    /// authorizations, changes to a journey and durable changes to the world.
    public var needsCheckpoint: Bool {
        !arrivals.isEmpty || !notices.isEmpty || !settlements.isEmpty ||
            !signals.isDisjoint(with: [.pauseChanged, .ordersChanged, .departed, .passageChanged,
                                       .passageDeparted, .beltChanged, .campaign, .supply, .commissions])
    }

    public var warrantsSummary: Bool {
        !arrivals.isEmpty || !notices.isEmpty || !settlements.isEmpty ||
            !signals.isDisjoint(with: [.captainLog, .correspondence, .news, .departed, .passageChanged,
                                       .passageDeparted, .oreLoaded, .supply, .commissions])
    }

    public var resetsClock: Bool {
        !arrivals.isEmpty || !signals.isDisjoint(with: [.clockChanged, .pauseChanged, .departed,
                                                        .passageChanged, .beltChanged, .ordersChanged])
    }

    public init(from old: GameState, to next: GameState, arrivals: [GameEvent], catalog: GameCatalog) {
        self.arrivals = arrivals
        if old.captain != nil && next.ledger.paidTrips > old.ledger.paidTrips {
            for tier in ShipTier.allCases where tier != .starter && old.ledger.paidTrips < tier.qualifyingTrips &&
                    next.ledger.paidTrips >= tier.qualifyingTrips {
                qualifications.append(.band(tier))
            }
            for specialty in MerchantEndorsement.allCases where old.qualifyingRuns(specialty, in: catalog) < 3 &&
                    next.qualifyingRuns(specialty, in: catalog) >= 3 {
                qualifications.append(.endorsement(specialty))
            }
        }
        if old.currentTime != next.currentTime { signals.insert(.clockChanged) }
        if old.isPaused != next.isPaused { signals.insert(.pauseChanged) }
        if old.player.activeShip != next.player.activeShip { signals.insert(.shipChanged) }
        if old.orders.active != next.orders.active { signals.insert(.ordersChanged) }
        if old.orders.latest?.id != next.orders.latest?.id {
            let previous = old.orders.latest?.id ?? 0
            notices = Array(next.orders.entries.prefix { $0.id > previous })
        }
        orderTotals = OrderTotals.change(from: old.orders.account, to: next.orders.account)
        if let trip = next.activeJourney, trip.id != old.activeJourney?.id { signals.insert(.departed) }
        if old.passage?.ticket.id != next.passage?.ticket.id || old.passage?.legIndex != next.passage?.legIndex {
            signals.insert(.passageChanged)
        }
        if let booking = next.passage, next.currentTime >= booking.leg.departure,
           old.passage?.leg != booking.leg || old.currentTime < booking.leg.departure {
            signals.insert(.passageDeparted)
        }
        if let shift = next.beltFlight {
            if shift.id != old.beltFlight?.id {
                signals.formUnion([.beltChanged, .departed])
            } else if shift.phase(at: old.currentTime) != shift.phase(at: next.currentTime) {
                signals.insert(.beltChanged)
                if old.currentTime < shift.loaded, next.currentTime >= shift.loaded { signals.insert(.oreLoaded) }
            }
        } else if old.beltFlight != nil {
            signals.insert(.beltChanged)
        }
        if old.captain?.log.last != next.captain?.log.last { signals.insert(.captainLog) }
        if old.campaigns != next.campaigns {
            signals.insert(.campaign)
            if old.correspondence != next.correspondence { signals.insert(.correspondence) }
        }
        if old.supplyDecisions != next.supplyDecisions { signals.insert(.supply) }
        if old.wireEpisodes != next.wireEpisodes || old.commissionReceipts != next.commissionReceipts {
            signals.insert(.commissions)
        }
        if old.board.postedAt != next.board.postedAt { signals.insert(.boardRefreshed) }
        if let news = next.world?.history.first, news.id != old.world?.history.first?.id {
            signals.insert(.news)
            let destination = next.activeJourney?.destination ?? next.passage?.leg.destination ?? next.player.currentStation
            if news.scope == .system || news.impacts.contains(where: { $0.station == destination }) {
                signals.insert(.localNews)
            }
        }
        settlements = catalog.settlements.keys.filter { old.markets[$0]?.settlement != next.markets[$0]?.settlement }
            .sorted { $0.rawValue < $1.rawValue }
    }
}
