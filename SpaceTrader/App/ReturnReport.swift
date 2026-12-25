import Foundation
import GameCore
import GamePersistence

/// Text for one completed catch-up. Evaluate against a snapshot before
/// another tick or a sale can change bids, receipts or the news feed.
@MainActor
struct ReturnReport {
    let state: GameState
    let catalog: GameCatalog
    let report: SimulationReport
    let projects: [ProjectBrief]
    let expansion: String?
    let yards: String?

    /// `standingReported`: a ``StandingWake`` already tells what the
    /// standing line did, how long the captain was away and where the line
    /// stands. The note then carries only the other news, and none at all
    /// when there is nothing else.
    func notice(since saved: GameState, seconds: Int64, capped: Bool, standingReported: Bool = false) -> StorePersistenceNotice? {
        guard seconds > 0,
              report.warrantsSummary || saved.isTravelling || saved.orders.active != nil ||
              report.contains(.boardRefreshed) || yards != nil || expansion != nil ||
              seconds >= CoreLoopCommandHandler.gameDaySeconds else { return nil }
        let recap = offlineRecap(since: saved, standingReported: standingReported)
        if standingReported && recap == nil { return nil }
        return .offlineProgress(gameSeconds: seconds, wasCapped: capped, recap: recap)
    }

    /// Describe changes at reconciliation, before the next dock tick or sale.
    private func offlineRecap(since saved: GameState, standingReported: Bool) -> String? {
        let award = state.supplyDecisions.first { !saved.supplyDecisions.contains($0) }.map { entry in
            (entry.route.map { $0.name + " won the contract." } ?? "A supplier decision is waiting.") + " See Wire → Awards."
        }
        let correspondence = state.correspondence.filter { !saved.campaigns.contains($0) }
        let update = correspondence.first.flatMap { run -> String? in
            guard let arc = catalog.campaign(run.source) else { return nil }
            let site = catalog.industries.first { site in
                guard let notice = state.markets[site.station]?.industry else { return false }
                return notice.source == run.source && notice != saved.markets[site.station]?.industry
            }
            let headline: String
            if let site, let change = state.markets[site.station]?.industry?.change {
                headline = site.name + " · " + change.description
            } else if let visit = run.active {
                headline = arc.title + " · Due " + GameTimeText.day(visit.deadline)
            } else {
                headline = arc.title + " · Decision filed"
            }
            return headline + ". See Wire → Inbox."
        }
        let newItems = report.notices
        let qualifications = report.qualifications.isEmpty ? nil :
            "License updated · " + report.qualifications.map(\.label).joined(separator: ", ") + "."
        let signals = newItems.filter { $0.kind == .price }
        let notice = signals.count > 1 ? "\(signals.count) price alerts in Orders." : signals.first?.message
        let construction = projects.first { brief in
            brief.hasNewReport(since: saved)
        }?.announcement
        if standingReported {
            let rest = [qualifications, update, award, expansion, construction, yards, notice].compactMap { $0 }
            return rest.isEmpty ? nil : rest.joined(separator: " ")
        }
        if saved.orders.active != nil {
            let cash = state.player.credits - saved.player.credits
            let change = cash == 0 ? nil : "Cash \(cash > 0 ? "+" : "")\(cash.formatted()) cr."
            let action = newItems.first(where: { $0.kind != .price })?.message ?? "Orders still active."
            let standing = saved.orders.active?.standing != nil
            let pair = saved.orders.standing.flatMap { old in state.orders.standing.map { (old: old, latest: $0) } }
            let earnings = Self.ordersEarnings(report.orderTotals, standing: standing, summaries: standing ? pair : nil,
                                               salePending: state.orders.salePending)
            return [action, earnings, change, qualifications, update, award, expansion, construction, yards, notice].compactMap { $0 }.joined(separator: " ")
        }
        let parts = [tradeRecap(since: saved), qualifications, update, award, expansion, construction, yards, notice].compactMap { $0 }
        if update != nil || award != nil || expansion != nil { return parts.joined(separator: " ") }
        let base = parts.isEmpty ? nil : parts.joined(separator: " ")
        let history = state.world?.history ?? []
        let changed = history.filter { event in
            event.announcedAt > saved.currentTime ||
            event.phase(at: saved.currentTime) != event.phase(at: state.currentTime) ||
            event.deliveries.contains { $0.deliveredAt > saved.currentTime }
        }
        let port = state.player.currentStation ?? state.activeJourney?.destination ?? state.passage?.ticket.destination
        let local = changed.first { story in
            guard let port else { return false }
            return story.affects(port) || story.openOrders.contains { $0.origin == port }
        }
        let contribution = changed.first { $0.deliveries.contains { $0.deliveredAt > saved.currentTime } }
        guard let event = contribution ?? local ?? changed.first else { return base }
        let response = event.deliveries.first { $0.deliveredAt > saved.currentTime }
        let status = response.map { $0.daysSaved > 0 ? "Recovery advanced by \($0.daysSaved) days" : "Order filled" }
            ?? event.phase(at: state.currentTime).rawValue
        let title = response == nil ? event.title(at: state.currentTime) : event.headline
        return [base, "\(title) · \(status)."].compactMap { $0 }.joined(separator: " ")
    }

    /// The orders' line in the return note: the recorded totals, else the
    /// standing summary's change for orders that predate them. A pending
    /// sale comes from the phase the orders end in, never from counts: a
    /// sale held at sleep that settles while away, then a later landing
    /// that waits again, moves both. One held since before the absence
    /// writes nothing while it waits, yet is still pending.
    static func ordersEarnings(_ totals: OrderTotals?, standing: Bool,
                               summaries: (old: StandingReport, latest: StandingReport)?, salePending: Bool) -> String? {
        if let recap = totals.flatMap({ ordersRecap($0, standing: standing, saleHeld: salePending) }) { return recap }
        if let (old, latest) = summaries {
            let flights = latest.arrived - old.arrived
            let net = Int(clamping: Int128(latest.net) - Int128(old.net))
            if flights > 0 || net != 0 {
                return "\(flights) \(flights == 1 ? "landing" : "landings") while away · \(net.netText) net after service."
            }
        }
        return salePending ? "Sale pending." : nil
    }

    /// What the orders did while away, from the totals they recorded:
    /// however many landings, whatever the log still shows. Payments, spot
    /// sales, spending and service stay separate; net counts settled legs.
    /// `saleHeld` is the ending phase: a route leg landed and paid, its
    /// approved sale retried later. A load search, a departure wait or a
    /// cancelled order holds no sale.
    static func ordersRecap(_ totals: OrderTotals, standing: Bool, saleHeld: Bool) -> String? {
        var parts: [String] = []
        if totals.landings > 0 {
            parts.append("\(totals.landings) \(totals.landings == 1 ? "landing" : "landings") while away")
        } else if totals.departures > 0 {
            parts.append(totals.departures == 1 ? "Departed while away" : "\(totals.departures) departures while away")
        }
        let amounts = [("Freight", totals.freight), ("Fares", totals.fares), ("Sales", totals.spot),
                       ("Spent", totals.spent), ("Service", totals.service)]
        parts += amounts.filter { $0.1 != 0 }.map { "\($0.0) \($0.1.credits)" }
        if saleHeld { parts.append("Sale pending") }
        if totals.settled > 0 || totals.service > 0 {
            parts.append("\(totals.net.netText) net" + (standing || totals.service > 0 ? " after service" : ""))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ") + "."
    }

    private func tradeRecap(since saved: GameState) -> String? {
        if let run = saved.beltFlight {
            if state.beltFlight != nil { return "\(run.name) · Returns to Ceres \(GameTimeText.stamp(run.arrival))." }
            return "\(run.name) paid \(run.proceeds.credits). " + (run.keptOre > 0
                ? "\(run.keptOre) Iron Ore aboard at Ceres." : "Your ore share went to the local buyer.")
        }
        if let trip = saved.passage {
            if state.passage == nil {
                let name = catalog.stations[trip.ticket.destination]?.displayName ?? "the destination"
                return "Starliner arrived at \(name). Your ships are in their original berths."
            }
            if let now = state.passage, now.legIndex > trip.legIndex {
                return "Connection secured. Leg \(now.legIndex + 1) of \(now.ticket.legs.count)."
            }
        }
        if let flight = saved.activeJourney, let receipt = state.ledger.latest, receipt.id == flight.id {
            let port = catalog.stations[flight.destination]?.displayName ?? "the destination"
            var recap = "Docked at \(port)."
            if receipt.deliveryPayment > 0 {
                recap += " Received \(receipt.deliveryPayment.formatted()) cr."
                if let cabin = receipt.manifest.passengers?.booking {
                    recap += receipt.passengersLate ? " Connection missed. Fares refunded." : " \(cabin.seatLabel) disembarked."
                } else if let guest = receipt.manifest.passenger {
                    recap += " \(guest.name) disembarked. Fare included."
                }
                if receipt.manifest.contract != nil, receipt.contractLate { recap += " Delivery deadline missed." }
            } else if receipt.late {
                var missed: [String] = []
                if receipt.contractLate { missed.append("Delivery deadline missed.") }
                if receipt.passengersLate { missed.append("Connection missed. Fares refunded.") }
                recap += " " + missed.joined(separator: " ")
            }
            // Signed freight this landing gave up: past its deadline, or the
            // buyer couldn't take it. Its goods are free cargo now.
            let carried = Dictionary(saved.consignments.filter { $0.ship == flight.ship }.map { ($0.id, $0) }) { first, _ in first }
            let lost = state.consignmentOutcomes.filter {
                // A lapse is dated at its deadline, before the landing: what
                // is new since the save, for freight this flight carried.
                $0.ship == flight.ship && ($0.kind == .lapsed || $0.kind == .refused)
                    && !saved.consignmentOutcomes.contains($0)
            }.compactMap { outcome in carried[outcome.id].map { (outcome.kind, $0) } }
            for kind in [ConsignmentOutcome.Kind.lapsed, .refused] {
                let names = lost.filter { $0.0 == kind }.map(\.1.offer.lane.name)
                guard !names.isEmpty else { continue }
                recap += " " + ListFormatter.localizedString(byJoining: names)
                    + (kind == .lapsed ? " missed the deadline, unpaid." : " couldn’t be received, unpaid.")
                    + (names.count == 1 ? " Its goods are" : " Their goods are") + " your own cargo now."
            }
            let left = receipt.unsold.values.reduce(0, +)
            if left > 0 { recap += " \(left) unsold item\(left == 1 ? "" : "s") aboard." }
            // Signed lots stay apart from free cargo: each counted once.
            let onward = Dictionary(grouping: state.consignments.filter { $0.ship == flight.ship }, by: \.destination)
                .sorted { $0.key.rawValue < $1.key.rawValue }
                .map { destination, lots in
                    let goods = Dictionary(grouping: lots, by: \.basis.commodity)
                        .sorted { $0.key.rawValue < $1.key.rawValue }
                        .map { item, lots in "\(lots.reduce(0) { $0 + $1.basis.quantity }) × \(catalog.good(item).lowercased())" }
                    return goods.joined(separator: ", ") + " for \(catalog.portName(destination))"
                }
            if !onward.isEmpty { recap += " Signed freight aboard: " + onward.joined(separator: "; ") + "." }
            return recap
        }
        guard let port = state.player.currentStation, saved.player.currentStation == port else { return nil }
        var changes: [String] = []
        if report.contains(.boardRefreshed) { changes.append("The freight board refreshed.") }
        let bids = catalog.commodities.keys.sorted { $0.rawValue < $1.rawValue }.compactMap { item -> (String, Int)? in
            guard let name = catalog.commodities[item]?.displayName,
                  let old = try? saved.pricing(at: port, for: item, catalog: catalog).bid,
                  let new = try? state.pricing(at: port, for: item, catalog: catalog).bid, old != new else { return nil }
            let source = state.world?.history.first {
                event in event.endsAt > saved.currentTime && event.impacts.contains {
                    $0.station == port && $0.commodity == item && event.begins($0) < state.currentTime
                }
            }
            let credit = source.map { " (\($0.recapName))" } ?? ""
            return ("The \(name.lowercased()) bid moved from \(old.formatted()) to \(new.formatted()) cr\(credit).", abs(new - old))
        }
        if let largest = bids.max(by: { $0.1 < $1.1 }) { changes.append(largest.0) }
        return changes.isEmpty ? nil : changes.joined(separator: " ")
    }
}

extension SimulationReport.Qualification {
    var label: String {
        switch self {
        case .band(let tier): tier.rawValue + " ship license"
        case .endorsement(let type): type.rawValue + " endorsement"
        }
    }
}
