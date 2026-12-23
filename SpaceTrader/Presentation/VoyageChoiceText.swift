import GameContent
import GameCore
import OrbitalMechanics
import SwiftUI

/// The words of a plan choice, shared with tests.
enum VoyageChoiceText {
    /// A sentence about signed freight an option makes late or skips: said
    /// on its own, never counted as an item the option drops.
    static func isSignedNote(_ text: String) -> Bool {
        (text.hasPrefix("Skips ") && text.contains(". Signed ")) || (text.hasPrefix("Reaches ") && text.contains(" too late for signed "))
    }

    static func label(_ option: VoyageChoice.Option, _ choice: VoyageChoice, _ catalog: GameCatalog) -> String {
        let target = catalog.portName(choice.target)
        let next = choice.current.destination.map { catalog.portName($0) } ?? "the plan"
        switch option {
        case .keep:
            switch choice.kind {
            case .stale: return "Keep the old plan"
            case .refused: return "OK"
            case .conflict: return conflictNames(choice).map { "Keep \($0.planned)" } ?? "Keep the plan as it is"
            case .suggestion: return "Keep my plan"
            case .newTerms: return "Keep the planned terms"
            default: return "Keep the plan as it is"
            }
        case .replace:
            if choice.kind == .conflict, let names = conflictNames(choice) {
                return "Replace \(names.planned) with \(names.requested)"
            }
            guard case .plan(_, let removes)? = choice.outcome(.replace) else { return "Replace the plan" }
            let dropped = removes.filter { !isSignedNote($0) }.count
            return dropped == 0 ? "Replace the plan" : "Replace the plan · drop \(dropped == 1 ? "1 item" : "\(dropped) items")"
        case .useNewTerms:
            return "Use the new terms"
        case .adoptSuggestion:
            let sale: String = switch choice.request.sale {
            case nil: ""
            case .keep?: " and keep the cargo"
            case .sell?: " and sell all free cargo"
            case .sellUnits(let units)?:
                " and sell " + units.lines.map { "\($0.quantity) × \(catalog.good($0.item).lowercased())" }.joined(separator: ", ")
            }
            let moves = choice.current.destination.map { $0 != choice.target } ?? false
            return (moves ? "Fly to \(target) on " : "Fly ") + "\(choice.request.burn.rawValue.capitalized)\(sale)"
        case .adoptBurn:
            return "Add it and fly \(choice.request.burn.rawValue.capitalized) instead of \(choice.current.burn.rawValue.capitalized)"
        case .stopFirst:
            let carried = choice.current.firstLegJobs.contains { $0.destination != choice.target }
            return "Stop at \(target) first, then \(next)" + (carried ? " · freight still signs here" : "")
        case .stopAfter: return "Continue to \(target) after \(choice.current.ports.last.map { catalog.portName($0) } ?? next)"
        case .flyFirst: return "Fly to \(target) first"
        case .continueHere: return "Keep the later stops from here"
        }
    }

    /// Who can't share the leg, by name: "Jo’s charter" and "Nell Ward".
    static func conflictNames(_ choice: VoyageChoice) -> (planned: String, requested: String)? {
        // Only a replacement that can be made names what it would drop.
        guard case .plan? = choice.outcome(.replace) else { return nil }
        func charter(_ job: FreightOffer) -> String {
            job.lane.passenger.map { "\($0.name.split(separator: " ").first.map(String.init) ?? $0.name)’s charter" } ?? job.lane.name
        }
        func party(_ cabin: CabinReservation) -> String {
            ListFormatter.localizedString(byJoining: cabin.parties.map(\.lead.name))
        }
        // Name exactly what Replace drops: a party request drops the
        // stop's direct job; a job request drops the stop's party.
        let first = choice.current.first
        if let cabin = choice.request.cabin, let held = first?.offer, choice.request.job?.id != held.id {
            return (charter(held), party(cabin))
        }
        if let job = choice.request.job, choice.request.cabin == nil, let cabin = first?.cabin {
            return (party(cabin), charter(job))
        }
        return nil
    }

    /// A bare one-stop plan that only sells, met by another port: either a
    /// resale of the same goods (one sale or the other) or work that must
    /// fly first. Nil for anything else, which gets the full message.
    enum SaleOnly: Equatable { case swap, addFirst }

    static func saleOnly(_ choice: VoyageChoice) -> SaleOnly? {
        let plan = choice.current
        guard choice.kind == .destination, plan.stops.count == 1, let stop = plan.first, stop.minimumSpotProceeds != nil,
              !stop.hasWork, stop.purchases.isEmpty, stop.backup == nil else { return nil }
        // Signed freight an option makes late or skips: the full message.
        let signed = choice.outcomes.contains { _, outcome in
            if case .plan(_, let notes) = outcome { notes.contains(where: isSignedNote) } else { false }
        }
        guard !signed else { return nil }
        func refused(_ option: VoyageChoice.Option) -> Bool {
            if case .unavailable? = choice.outcome(option) { true } else { false }
        }
        let request = choice.request
        if request.job == nil, request.cabin == nil, request.purchase == nil, let sale = request.sale, sale != .keep,
           VoyageProposer.sellsFirst(stop, of: sale), refused(.stopFirst), refused(.stopAfter),
           case .plan? = choice.outcome(.replace) {
            return .swap
        }
        // Continuing after, when offered with its own changes: the full text.
        if case .plan(_, let notes)? = choice.outcome(.stopAfter), !notes.isEmpty { return nil }
        if request.job != nil || request.cabin != nil, case .plan? = choice.outcome(.stopFirst) { return .addFirst }
        return nil
    }

    private static func saleOnlyMessage(_ choice: VoyageChoice, _ kind: SaleOnly, _ catalog: GameCatalog) -> String? {
        let plan = choice.current
        guard let stop = plan.first, let floor = stop.minimumSpotProceeds else { return nil }
        let old = catalog.portName(stop.port), new = catalog.portName(choice.target)
        let ours = stop.saleGoods(catalog)
        // What Replace gives up beyond this sale, from its own outcome.
        var replaced: VoyageItinerary?
        var others: [String] = []
        var replaceRefused: String?
        switch choice.outcome(.replace) {
        case .plan(let next, let removes)?:
            replaced = next
            others = removes.filter { $0 != plan.saleName(floor, of: stop, catalog) }
        case .unavailable(let why)?: replaceRefused = why
        case nil: break
        }
        var lines: [String] = []
        switch kind {
        case .swap:
            let quoted = choice.request.sale?.units
            let theirs = quoted.map { units in
                units.lines.map { "\($0.quantity) × \(catalog.good($0.item).lowercased())" }.joined(separator: ", ")
            } ?? "all free cargo"
            // Only enough for one when, for a good both name, the free hold
            // is short of both sales together; "every free unit" always is.
            let short: Bool = {
                guard let mine = stop.saleUnits, let quoted else { return true }
                return mine.units.contains { item, count in
                    let other = quoted.units[item, default: 0]
                    return count > 0 && other > 0 && choice.held[item, default: 0] < count + other
                }
            }()
            let wanted = theirs == ours ? (ours == "all free cargo" ? "Both buyers want all free cargo." : "Both buyers want the same \(ours).")
                : "Your \(old) sale (\(ours)) and this \(new) quote (\(theirs)) name the same goods."
            lines.append(wanted + (short ? " There’s only enough aboard for one sale."
                : " Orders can’t promise them to both buyers; set each stop’s sale in the plan to sell at both."))
            lines.append("Your \(old) order has " + (floor > 0 ? "a \(floor.credits) minimum." : "no minimum."))
            // `.swap` is only chosen when Replace is offered.
            let newFloor = replaced?.stops.first?.minimumSpotProceeds
            lines.append("Replacing it " + (newFloor.map { $0 > 0 ? "sets the \(new) minimum to \($0.credits)." : "plans a sale at \(new) with no minimum." }
                ?? "plans no sale at \(new)."))
            if !others.isEmpty { lines.append("Replacing also drops " + joined(others) + ".") }
            lines.append("Nothing is sold now.")
        case .addFirst:
            let afterImplied = choice.request.cabin != nil
            let afterOffered: Bool = if case .plan? = choice.outcome(.stopAfter) { true } else { false }
            if let cabin = choice.request.cabin {
                lines.append("\(cabin.partyLabel) boards here at \(catalog.portName(cabin.origin)), so \(new) comes first.")
            } else if let job = choice.request.job {
                lines.append("\(job.lane.name) signs here at \(catalog.portName(job.origin)); \(new) can come "
                    + (afterOffered ? "before or after \(old)." : "first."))
            }
            lines.append("Your \(old) sale stays planned: \(ours), " + (floor > 0 ? "at least \(floor.credits)." : "with no minimum."))
            if case .plan(_, let notes)? = choice.outcome(.stopFirst), !notes.isEmpty { lines.append(notes.joined(separator: " ")) }
            if let replaceRefused {
                lines.append("Replacing isn’t offered. \(replaceRefused)")
            } else if choice.outcome(.replace) != nil {
                let own = replaced?.stops.first?.minimumSpotProceeds.map { floor in
                    " \(new) then plans only this quote’s sale" + (floor > 0 ? ", at least \(floor.credits)." : ", with no minimum.")
                } ?? ""
                lines.append("Replacing the plan drops " + joined(["the \(old) sale"] + others) + "." + own)
            }
            for (option, why) in choice.unavailable where !(afterImplied && option == .stopAfter) && option != .replace {
                lines.append(unavailableName(option, choice, catalog) + " isn’t offered. " + why)
            }
        }
        return lines.joined(separator: "\n")
    }

    /// "a", "a and b", "a, b and c": in the dialog's own language.
    private static func joined(_ items: [String]) -> String {
        guard let last = items.last, items.count > 1 else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " and " + last
    }

    static func message(_ choice: VoyageChoice, _ catalog: GameCatalog) -> String {
        if let kind = saleOnly(choice), let short = saleOnlyMessage(choice, kind, catalog) { return short }
        let plan = choice.current
        if choice.kind == .refused {
            return (choice.reason ?? "The save refused this change.") + "\nNothing changed. The plan is as it was."
        }
        if choice.kind == .newTerms {
            var lines = [choice.reason ?? ""]
            switch choice.outcome(.useNewTerms) {
            case .plan(_, let notes)?: lines += notes
            case .unavailable(let why)?: lines.append(why)
            case nil: break
            }
            return lines.joined(separator: "\n")
        }
        // A conflict says who can't ride together, what replacing gives up
        // and what stays aboard, once each.
        if choice.kind == .conflict {
            var lines = [choice.reason ?? "This can’t share the leg with the planned work."]
            if case .plan(_, let removes)? = choice.outcome(.replace), !removes.isEmpty {
                lines.append("Replacing gives up " + removes.joined(separator: "; ") + ".")
            }
            return lines.joined(separator: "\n")
        }
        var work: [String] = plan.jobs.map { VoyageDraft.jobName($0, catalog) }
        work += plan.cabins.map { VoyageDraft.partyName($0, catalog) }
        for (index, stop) in plan.stops.enumerated() {
            work += stop.purchases.map { plan.purchaseName($0, at: plan.itinerary.ports[index], catalog) }
        }
        let route = plan.ports.map { catalog.portName($0) }.joined(separator: " → ")
        var lines = [work.isEmpty ? "Planned route: \(route)." : "Planned (\(route)), not yet signed or bought: " + work.joined(separator: "; ") + "."]
        if choice.kind == .stale {
            lines.insert("The plan from \(catalog.portName(plan.origin)) can’t sign or load anything here.", at: 0)
        }
        if let reason = choice.reason { lines.insert(reason, at: 0) }
        // Every option that would change the plan names what it breaks,
        // moves or makes late, a suggestion's other burn included.
        var signedLate = false
        for option in [VoyageChoice.Option.adoptSuggestion, .stopFirst, .stopAfter, .flyFirst, .continueHere] {
            if case .plan(_, let notes)? = choice.outcome(option), !notes.isEmpty {
                signedLate = signedLate || notes.contains(where: isSignedNote)
                lines.append(unavailableName(option, choice, catalog) + ": " + notes.joined(separator: " "))
            }
        }
        if case .plan(_, let removes)? = choice.outcome(.replace), !removes.isEmpty {
            // Signed freight a replacement makes late or skips is named in
            // its own sentences; the rest is what the plan gives up.
            let (signed, dropped) = removes.partitioned(VoyageChoiceText.isSignedNote)
            signedLate = signedLate || !signed.isEmpty
            if !dropped.isEmpty { lines.append("Replacing drops " + dropped.joined(separator: "; ") + ".") }
            lines += signed.map { "Replacing " + $0.prefix(1).lowercased() + $0.dropFirst() }
        }
        for (option, why) in choice.unavailable {
            lines.append(unavailableName(option, choice, catalog) + " isn’t offered. " + why)
        }
        lines.append(signedLate
            ? "Signed freight stays signed aboard whichever you choose; only a late arrival forfeits its pay."
            : "Cargo aboard and signed freight stay as they are.")
        return lines.joined(separator: "\n")
    }

    private static func unavailableName(_ option: VoyageChoice.Option, _ choice: VoyageChoice, _ catalog: GameCatalog) -> String {
        let target = catalog.portName(choice.target)
        switch option {
        case .stopFirst: return "Stopping at \(target) first"
        case .stopAfter: return "Continuing to \(target) afterwards"
        case .flyFirst: return "Flying to \(target) first"
        case .continueHere: return "Keeping the later stops"
        case .replace: return "Replacing"
        case .keep: return "Keeping"
        case .adoptBurn: return "Flying the request’s burn"
        case .adoptSuggestion: return "Taking the suggestion"
        case .useNewTerms: return "Using the new terms"
        }
    }
}

extension Array {
    /// Elements matching `test`, then the rest, each in order.
    func partitioned(_ test: (Element) -> Bool) -> ([Element], [Element]) {
        reduce(into: ([], [])) { if test($1) { $0.0.append($1) } else { $0.1.append($1) } }
    }
}
