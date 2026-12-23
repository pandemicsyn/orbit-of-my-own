import Foundation
import GameCore
import OrbitalMechanics

/// The options a request offers when it can't simply join the plan, and
/// the reasons the dialog gives. ``propose(_:onto:)`` reaches this file
/// only through ``choice(_:_:_:_:reason:)`` and the reason builders; every
/// option builder stays private here.
extension VoyageProposer {
    // MARK: Choices

    func choice(_ kind: VoyageChoice.Kind, _ request: PlannerIntent, _ target: StationID,
                        _ plan: VoyageDraft, reason: String? = nil) -> VoyageChoice {
        var outcomes: [(VoyageChoice.Option, VoyageChoice.Outcome)] = [(.keep, .plan(plan.itinerary, removes: []))]
        switch kind {
        case .destination:
            outcomes.append((.stopFirst, stopFirst(request, target, plan)))
            outcomes.append((.stopAfter, stopAfter(request, target, plan)))
            outcomes.append((.replace, replace(request, kind, plan)))
        case .laterStop:
            outcomes.append((.flyFirst, flyFirst(request, target, plan)))
            outcomes.append((.replace, replace(request, kind, plan)))
        case .stale:
            outcomes.append((.continueHere, continueHere(plan)))
            outcomes.append((.replace, replace(request, kind, plan)))
        case .sameStop:
            outcomes.append((.replace, replace(request, kind, plan)))
        case .conflict:
            outcomes.append((.replace, replaceConflict(request, plan)))
        case .burn:
            outcomes.append((.adoptBurn, adoptBurn(request, plan)))
            outcomes.append((.replace, replace(request, kind, plan)))
        case .suggestion:
            outcomes.append((.adoptSuggestion, plan.destination == target ? adoptSuggestion(request, plan) : freshSuggestion(request, plan)))
        case .newTerms:
            outcomes.append((.useNewTerms, useNewTerms(request, plan)))
        case .refused:
            break
        }
        var reason = reason
        // Replacing for a party drops the planned job; its goods already
        // bought stay aboard. Keeping it, they ride with the job.
        let replaces = outcomes.contains { if $0.0 == .replace, case .plan = $0.1 { true } else { false } }
        if kind == .conflict, replaces, request.cabin != nil, request.job?.id != plan.first?.offer?.id,
           let paid = paidGoods(for: plan), !paid.isEmpty {
            let sale = plan.first?.minimumSpotProceeds.map { floor in
                " Orders offer it for sale at \(catalog.portName(plan.first?.port ?? port))" + (floor > 0 ? ", never below \(floor.credits)." : ".")
            } ?? ""
            reason = (reason ?? "") + "\nIf you replace the job, \(paid) stays aboard as your own cargo; if you keep it, it rides with the job." + sale
        }
        return VoyageChoice(id: UUID(), kind: kind, ship: ship, port: port, request: request, target: target,
                            current: plan, held: held, outcomes: outcomes, reason: reason)
    }

    /// Goods already aboard and paid for that the first leg's job carries.
    private func paidGoods(for plan: VoyageDraft) -> String? {
        guard let first = plan.first, let job = first.offer, let have = held[job.commodity], have > 0 else { return nil }
        // Jobs riding through take their share of the held goods first:
        // only what the direct job alone used is freed by replacing it.
        let others = first.through.filter { $0.commodity == job.commodity }.reduce(0) { $0 + $1.quantity }
        let freed = min(max(0, have - others), job.quantity)
        guard freed > 0 else { return nil }
        return "the \(freed) × \(catalog.good(job.commodity).lowercased()) already bought"
    }

    /// The new port becomes the first stop. Work signed here for the old
    /// first stop still signs here and rides through to its own port. A
    /// party boarding here for the old first stop can't, so the option is
    /// explained instead.
    private func stopFirst(_ request: PlannerIntent, _ target: StationID, _ plan: VoyageDraft) -> VoyageChoice.Outcome {
        // A resale sold here first would take goods a later stop's sale names.
        if let sale = request.sale, sale != .keep, request.job == nil, request.cabin == nil,
           let later = plan.stops.first(where: { Self.sellsFirst($0, of: sale) }), let floor = later.minimumSpotProceeds {
            return .unavailable("Selling those goods at \(catalog.portName(target)) first would take them from \(plan.saleName(floor, of: later, catalog)). Replace the plan, or set each stop’s sale in the plan.")
        }
        // Work with a quoted sale joins; the sale stays off the new stop
        // when a later stop's sale names those goods, and that is said.
        var request = request
        var withheld: String?
        if let sale = request.sale, sale != .keep, let later = plan.stops.first(where: { Self.sellsFirst($0, of: sale) }),
           let floor = later.minimumSpotProceeds {
            request.sale = nil
            withheld = "\(catalog.portName(target)) doesn’t take this quote’s sale: those goods stay for \(plan.saleName(floor, of: later, catalog))."
        }
        var next = plan
        var edit: RouteEdit
        do {
            edit = try next.insertStop(target, before: 0, state, catalog)
            guard let key = next.first?.key else { return .unavailable("This plan can’t take another stop.") }
            try next.update(key) { $0.burn = request.burn }
            try adopt(request, onFirstOf: &next, key: key)
            if let withheld { edit.notes.append(withheld) }
        } catch let rejection as CommandRejection {
            return .unavailable(rejection.message)
        } catch {
            return .unavailable("This plan can’t take another stop.")
        }
        if let stop = next.first, let why = manifestConflict(stop, from: port) { return .unavailable(why) }
        return checked(next, against: plan, edit)
    }

    /// The new port is added after the last stop. A party or direct-only
    /// job for it can't board or sign here for a later leg.
    private func stopAfter(_ request: PlannerIntent, _ target: StationID, _ plan: VoyageDraft) -> VoyageChoice.Outcome {
        let last = plan.ports.last.map { catalog.portName($0) } ?? catalog.portName(port)
        if let cabin = request.cabin {
            return .unavailable("\(cabin.partyLabel) boards at \(catalog.portName(cabin.origin)). After \(last) the ship leaves from \(last), so the party couldn’t board.")
        }
        if let job = request.job, let issue = state.throughFreightIssue(job, catalog: catalog) {
            return .unavailable("\(job.lane.name) can’t wait for a later leg. \(issue.message)")
        }
        if plan.ports.last == target {
            return .unavailable("\(catalog.portName(target)) is already the last stop.")
        }
        // A resale can't promise goods an earlier stop's sale may take.
        if let sale = request.sale, sale != .keep, request.job == nil, request.cabin == nil,
           plan.stops.contains(where: { Self.sellsFirst($0, of: sale) }) {
            return .unavailable("An earlier stop sells cargo first, so this quote’s sale at \(catalog.portName(target)) can’t be promised after it. Set that stop’s sale in the plan instead.")
        }
        var next = plan
        do {
            try next.keepingAllowedBackups { next in
                try next.itinerary.append(target, burn: request.burn)
                if let job = request.job {
                    try next.updateFirst { stop in
                        if !stop.through.contains(where: { $0.id == job.id }) { stop.through.append(job) }
                    }
                }
                try next.plan(request.purchase, for: request.job, held: held)
            }
            // The new last stop takes the quoted sale exactly, floored at
            // the plan's own quote there.
            // Unless an earlier stop's sale may take those goods first.
            if let sale = request.sale, sale != .keep, let key = next.stops.last?.key,
               !next.stops.dropLast().contains(where: { Self.sellsFirst($0, of: sale) }) {
                try next.authorizeSale(key, units: sale.units, quote: quote)
            }
        } catch let rejection as CommandRejection {
            return .unavailable(rejection.message)
        } catch {
            return .unavailable("This plan can’t take another stop.")
        }
        if let stop = next.first, let why = manifestConflict(stop, from: port) { return .unavailable(why) }
        return checked(next, against: plan, RouteEdit())
    }

    /// Move a later stop to the front for a party or direct-only job.
    private func flyFirst(_ request: PlannerIntent, _ target: StationID, _ plan: VoyageDraft) -> VoyageChoice.Outcome {
        guard let index = plan.ports.firstIndex(of: target), index > 0 else {
            return .unavailable("\(catalog.portName(target)) isn’t a later stop.")
        }
        var next = plan
        let key = plan.stops[index].key
        let edit: RouteEdit
        do {
            edit = try next.moveStop(key, to: 0, state, catalog)
            try adopt(request, onFirstOf: &next, key: key)
        } catch let rejection as CommandRejection {
            return .unavailable(rejection.message)
        } catch {
            return .unavailable("This plan can’t be reordered.")
        }
        if let stop = next.first, let why = manifestConflict(stop, from: port) { return .unavailable(why) }
        return checked(next, against: plan, edit)
    }

    /// The old plan's stops from here on, after the stop at this port or
    /// after the missed first leg. Work posted at the old port stays,
    /// flagged for review: it can't sign here.
    private func continueHere(_ plan: VoyageDraft) -> VoyageChoice.Outcome {
        let drop = (plan.ports.firstIndex(of: port).map { $0 + 1 }) ?? 1
        guard drop < plan.stops.count else { return .unavailable("No later stops remain after this port.") }
        var next = plan
        do {
            try next.itinerary.reorigin(port, dropping: drop)
        } catch let rejection as CommandRejection {
            return .unavailable(rejection.message)
        } catch {
            return .unavailable("These stops can’t be flown from here.")
        }
        let removed = plan.stops.prefix(drop).flatMap { plan.workNames(on: $0.key, catalog) }
        return .plan(next.itinerary, removes: removed)
    }

    private func replace(_ request: PlannerIntent, _ kind: VoyageChoice.Kind, _ plan: VoyageDraft) -> VoyageChoice.Outcome {
        if kind == .sameStop, let first = plan.first {
            var next = plan
            do {
                try next.update(first.key) { stop in
                    if request.job != nil { stop.offer = nil }
                    if request.cabin != nil { stop.cabin = nil }
                }
                try adopt(request, onFirstOf: &next, key: first.key)
            } catch let rejection as CommandRejection {
                return .unavailable(rejection.message)
            } catch {
                return .unavailable("This work can’t replace the plan’s.")
            }
            if let stop = next.first, let why = manifestConflict(stop, from: port) { return .unavailable(why) }
            var removed: [String] = []
            if request.job != nil, let job = first.offer { removed.append(VoyageDraft.jobName(job, catalog)) }
            if request.cabin != nil, let cabin = first.cabin { removed.append(VoyageDraft.partyName(cabin, catalog)) }
            removed += plan.backupsLost(in: next, catalog)
            return .plan(next.itinerary, removes: removed)
        }
        guard let fresh = fresh(request, settings: plan.origin == port ? plan : nil, keepTiming: false) else {
            return .unavailable("This request can’t start a plan here.")
        }
        var removed = plan.stops.flatMap { stop in
            plan.workNames(on: stop.key, catalog).filter { name in
                // The reserve and cap carry over to a new plan from this port.
                !(plan.origin == port && stop.key == plan.first?.key
                  && (name.contains("spending cap") || name.contains("fuel reserve")))
            }
        }
        if let ready = plan.itinerary.readyAt { removed.append("leaving no earlier than \(GameTimeText.stamp(ready))") }
        let next = VoyageDraft(ship: ship, itinerary: fresh, revision: plan.revision)
        removed += plan.backupsLost(in: next, catalog)
        if plan.origin == port { removed += signedLosses(next, against: plan) }
        return .plan(fresh, removes: removed)
    }

    /// The request takes the leg from the planned work it can't share the
    /// cabin with. Everything else on the plan stays.
    private func replaceConflict(_ request: PlannerIntent, _ plan: VoyageDraft) -> VoyageChoice.Outcome {
        guard let first = plan.first else { return .unavailable("Choose a destination first.") }
        var next = plan
        var removed: [String] = []
        do {
            try next.update(first.key) { stop in
                if request.cabin != nil, let job = stop.offer, request.job?.id != job.id {
                    removed.append(VoyageDraft.jobName(job, catalog))
                    stop.offer = nil
                    // Only the job's share of the buy goes: jobs riding
                    // through keep what they still need beyond free cargo.
                    if let at = stop.purchases.firstIndex(where: { $0.item == job.commodity }) {
                        var buy = stop.purchases[at]
                        let kept = min(buy.quantity, VoyageDraft.need(job.commodity, jobs: stop.jobs, held: held))
                        buy.quantity -= kept
                        if buy.quantity > 0 { removed.append(plan.purchaseName(buy, at: port, catalog)) }
                        if kept > 0 { stop.purchases[at].quantity = kept } else { stop.purchases.remove(at: at) }
                    }
                }
                if request.job != nil, request.cabin == nil, let cabin = stop.cabin {
                    removed.append(VoyageDraft.partyName(cabin, catalog))
                    stop.cabin = nil
                }
            }
            try adopt(request, onFirstOf: &next, key: first.key)
        } catch let rejection as CommandRejection {
            return .unavailable(rejection.message)
        } catch {
            return .unavailable("This work can’t replace the plan’s.")
        }
        if let stop = next.first, let why = manifestConflict(stop, from: port) { return .unavailable(why) }
        return .plan(next.itinerary, removes: removed + plan.backupsLost(in: next, catalog))
    }

    /// Add the work and fly the first leg on the request's burn.
    private func adoptBurn(_ request: PlannerIntent, _ plan: VoyageDraft) -> VoyageChoice.Outcome {
        guard let first = plan.first else { return .unavailable("Choose a destination first.") }
        var next = plan
        do {
            try adopt(request, onFirstOf: &next, key: first.key)
            try next.update(first.key) { $0.burn = request.burn }
        } catch let rejection as CommandRejection {
            return .unavailable(rejection.message)
        } catch {
            return .unavailable("This burn can’t be planned.")
        }
        let change = "the leg to \(catalog.portName(first.port)) flies \(request.burn.rawValue.capitalized) instead of \(first.burn.rawValue.capitalized)"
        return .plan(next.itinerary, removes: [change] + plan.backupsLost(in: next, catalog))
    }

    /// The next stop flown on the suggestion's burn, with its sale: the
    /// goods it names floored at today's quote, or Keep all. Work, limits
    /// and every later stop stay as planned.
    private func adoptSuggestion(_ request: PlannerIntent, _ plan: VoyageDraft) -> VoyageChoice.Outcome {
        guard let first = plan.first else { return .unavailable("Choose a destination first.") }
        var next = plan
        do {
            try next.update(first.key) { $0.burn = request.burn }
            switch request.sale {
            case nil: break
            case .keep?: try next.update(first.key) { $0.keepCargo() }
            case .sell?:
                try next.authorizeSale(first.key, units: nil) { state.itineraryQuote($0, catalog: catalog, planner: planner) }
            case .sellUnits(let units)?:
                try next.authorizeSale(first.key, units: units) { state.itineraryQuote($0, catalog: catalog, planner: planner) }
            }
        } catch let rejection as CommandRejection {
            return .unavailable(rejection.message)
        } catch {
            return .unavailable("This suggestion can’t be planned.")
        }
        // A slower burn may break a party's connection or make signed
        // freight late at this stop or a later one: named, or refused.
        return checked(next, against: plan, RouteEdit())
    }

    /// A route with no work whose own sale differs: the suggestion's port,
    /// burn and exact sale, with the captain's reserve, cap and timing.
    private func freshSuggestion(_ request: PlannerIntent, _ plan: VoyageDraft) -> VoyageChoice.Outcome {
        var bare = plan
        do {
            try bare.updateFirst { $0.keepCargo(); $0.spareCargo = nil }
        } catch {
            return .unavailable("This suggestion can’t be planned.")
        }
        guard let next = fresh(request, settings: bare, keepTiming: true) else { return .unavailable("This suggestion can’t be planned.") }
        // Signed freight it skips or makes late, and party breaks, are named.
        return checked(VoyageDraft(ship: ship, itinerary: next, revision: plan.revision), against: plan, RouteEdit())
    }

    /// The re-posted job on the stop that carries the old posting. Its
    /// party, purchases, limits, sale and every other stop stay.
    private func useNewTerms(_ request: PlannerIntent, _ plan: VoyageDraft) -> VoyageChoice.Outcome {
        guard let job = request.job, let old = plan.reposted(job) else { return .unavailable("The plan no longer carries this job.") }
        guard old.offer.quantity == job.quantity else {
            return .unavailable("The new posting carries \(job.quantity) units, not \(old.offer.quantity). Remove the job from stop \(old.index + 1) and add it again to plan its goods.")
        }
        var next = plan
        do {
            try next.update(old.key) { stop in
                if stop.offer?.id == old.offer.id { stop.offer = job }
                stop.through = stop.through.map { $0.id == old.offer.id ? job : $0 }
            }
        } catch let rejection as CommandRejection {
            return .unavailable(rejection.message)
        } catch {
            return .unavailable("This stop can’t take the new terms.")
        }
        let late = signedLosses(next, against: plan)
        return .plan(next.itinerary, removes: late)
    }

    /// A candidate is offered only when it adds no break to a party. Other
    /// new breaks, every moved or dropped instruction and any signed
    /// freight it would make late are named in the option.
    private func checked(_ next: VoyageDraft, against plan: VoyageDraft, _ edit: RouteEdit) -> VoyageChoice.Outcome {
        let added = plan.newBreaks(next, state, catalog)
        if let party = added.first(where: \.isParty) { return .unavailable(party.message) }
        let lost = plan.backupsLost(in: next, catalog).map { "Drops \($0)." }
        let signed = signedLosses(next, against: plan)
        let dropped = edit.removed.isEmpty ? [] : ["Drops " + edit.removed.joined(separator: "; ") + "."]
        return .plan(next.itinerary, removes: added.map(\.message) + dropped + edit.notes + lost + signed)
    }

    // MARK: Reasons

    /// The plan's own sales, where they stay and what replacing does: a new
    /// stop never inherits another buyer's sale or floor.
    func plannedSales(_ plan: VoyageDraft, _ request: PlannerIntent, target: StationID) -> String? {
        let sales = plan.stops.compactMap { stop in stop.minimumSpotProceeds.map { plan.saleName($0, of: stop, catalog) } }
        guard !sales.isEmpty else { return nil }
        let there = catalog.portName(target)
        let sells: String = switch request.sale {
        case .sellUnits(let units)? where !units.keepsEverything:
            "only this quote’s sale of " + units.lines.map { "\($0.quantity) × \(catalog.good($0.item).lowercased())" }.joined(separator: ", ")
        case .sell?: "only this quote’s sale"
        case nil where request.purchase != nil && request.job == nil && request.cabin == nil:
            "only the sale of the goods it buys"
        default: "no sale"
        }
        let names = sales.joined(separator: "; ")
        let (it, stays) = sales.count == 1 ? ("it", "it is") : ("them", "they are")
        // A resale of the same goods can't also sell them beside that sale.
        let sameGoods = request.job == nil && request.cabin == nil
            && request.sale.map { sale in sale != .keep && plan.stops.contains { Self.sellsFirst($0, of: sale) } } == true
        let adding = sameGoods
            ? "This quote sells the same goods, so they can’t also be sold at \(there) on this plan: only replacing it sells them there. "
            : "Adding \(there) as another stop keeps \(it) where \(stays). "
        return "Your plan has \(names). " + adding
            + "If you replace the plan, \(there) starts with \(sells), never the old buyer’s. Keep leaves everything as it is."
    }

    /// Why a quoted sale isn't added to a later stop that has its own.
    func laterSaleReason(_ sale: SpareCargoDisposition, at stop: ItineraryStop, earlierSale: Bool) -> String {
        let at = catalog.portName(stop.port)
        let quoted = sale.units.map { units in
            units.lines.map { "\($0.quantity) × \(catalog.good($0.item).lowercased())" }.joined(separator: ", ")
        } ?? "every free unit"
        let own = earlierSale
            ? "an earlier stop sells cargo first, so these goods may be gone by then."
            : "your own sale there: " + (stop.saleSummary(catalog).components(separatedBy: ". ").first ?? "") + "."
        let options = earlierSale
            ? "Keep leaves your plan as it is. Flying \(at) first or replacing the plan takes this quote’s sale."
            : "Keep leaves your plan as it is. Flying \(at) first keeps that stop’s sale as set; replacing the plan takes this quote’s sale."
        return "This quote sells \(quoted) at \(at), flying straight there. Your plan reaches \(at) later, with \(own) " + options
    }

    /// What changed on the re-posting, old → new, and what stays.
    func newTermsReason(_ old: FreightOffer, _ new: FreightOffer, at index: Int, _ plan: VoyageDraft) -> String {
        var lines = ["\(new.lane.name) on stop \(index + 1) was re-posted:"]
        lines += VoyageDraft.termChanges(old, new)
        var kept = ["The stop’s purchases, limits and sale"]
        if !plan.cabins.isEmpty { kept.append(ListFormatter.localizedString(byJoining: plan.cabins.flatMap { $0.parties.map(\.lead.name) })) }
        if !(state.player.ownedShips[ship]?.consignments.isEmpty ?? true) { kept.append("signed freight aboard") }
        lines.append(ListFormatter.localizedString(byJoining: kept) + " stay as planned. Nothing is signed until the stop leaves.")
        return lines.joined(separator: "\n")
    }

    /// The plan's next leg beside the suggestion, in the captain's terms,
    /// with the signed freight both deliver.
    func suggestionReason(_ request: PlannerIntent, _ plan: VoyageDraft, target: StationID) -> String {
        guard let first = plan.first else { return "" }
        let port = catalog.portName(first.port)
        func sale(_ disposition: SpareCargoDisposition?) -> String {
            switch disposition {
            case nil, .keep?: return "keeps the spare cargo"
            case .sell?: return "sells all free cargo"
            case .sellUnits(let units)?:
                return "sells " + units.lines.map { "\($0.quantity) × \(catalog.good($0.item).lowercased())" }.joined(separator: ", ")
            }
        }
        guard first.port == target else {
            return "Your plan flies to \(port) and \(sale(first.disposition)) there, as you set it. "
                + "This suggestion flies to \(catalog.portName(target)) on \(request.burn.rawValue.capitalized) and \(sale(request.sale)) there."
        }
        var lines = ["Your plan already flies to \(port) on \(first.burn.rawValue.capitalized) and \(sale(first.disposition))."]
        lines.append("This suggestion flies \(request.burn.rawValue.capitalized) and \(sale(request.sale ?? first.disposition)) there.")
        let owed = (state.player.ownedShips[ship]?.consignments ?? []).filter { $0.destination == first.port }
        if !owed.isEmpty {
            // Each signed posting by its own quoted outcome on both plans,
            // never inferred from a difference: on time, late or both.
            var next = plan
            try? next.update(first.key) { $0.burn = request.burn }
            let mine = deliveredOnTime(plan), theirs = deliveredOnTime(next)
            let burn = request.burn.rawValue.capitalized
            for item in owed {
                let job = "\(item.offer.lane.name) (\(item.offer.quantity) × \(catalog.good(item.offer.commodity).lowercased())), due by \(GameTimeText.stamp(item.dueAt))"
                switch (mine.contains(item.offer.id), theirs.contains(item.offer.id)) {
                case (true, true): lines.append("Signed \(job) is delivered on time either way.")
                // Newly late is named once, by the option's own check.
                case (true, false): break
                case (false, true): lines.append("On \(burn), signed \(job) is delivered on time. Your plan arrives too late for it.")
                case (false, false): lines.append("Signed \(job) arrives late either way: it stays aboard and earns nothing.")
                }
            }
        }
        if plan.stops.count > 1 { lines.append("Later stops stay as planned.") }
        return lines.joined(separator: " ")
    }

    // MARK: Signed freight


    /// Signed freight aboard that `next` no longer delivers on time, though
    /// `plan` does, named with what it costs.
    private func signedLosses(_ next: VoyageDraft, against plan: VoyageDraft) -> [String] {
        guard let signed = state.player.ownedShips[ship]?.consignments, !signed.isEmpty else { return [] }
        let before = deliveredOnTime(plan), after = deliveredOnTime(next)
        return signed.filter { before.contains($0.offer.id) && !after.contains($0.offer.id) }.map { item in
            let port = catalog.portName(item.destination)
            let job = "\(item.offer.lane.name) (\(item.offer.quantity) × \(catalog.good(item.offer.commodity).lowercased()))"
            return next.ports.contains(item.destination)
                ? "Reaches \(port) too late for signed \(job), due by \(GameTimeText.stamp(item.dueAt)). It stays signed aboard and earns nothing on this plan."
                : "Skips \(port). Signed \(job) remains due there by \(GameTimeText.stamp(item.dueAt)) and stays aboard."
        }
    }

    /// Signed postings this plan's own quote delivers on time, by id.
    private func deliveredOnTime(_ draft: VoyageDraft) -> Set<String> {
        Set(quote(draft.itinerary).commitments.filter { $0.isDelivered && $0.issue == nil }.map(\.offer.id))
    }
}
