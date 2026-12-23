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
            // Only the plan changes: the burn and a planned sale, never a
            // departure or a sale now.
            let sale: String = switch choice.request.sale {
            case nil: ""
            case .keep?: " · keep the cargo"
            case .sell?: " · sale of all free cargo"
            case .sellUnits(let units)?:
                " · sale of " + units.lines.map { "\($0.quantity) × \(catalog.good($0.item).lowercased())" }.joined(separator: ", ")
            }
            return "Plan \(target) on \(choice.request.burn.rawValue.capitalized)\(sale)"
        case .adoptBurn:
            return "Add it and switch from \(choice.current.burn.rawValue.capitalized) to \(choice.request.burn.rawValue.capitalized)"
        case .stopFirst:
            let carried = choice.current.firstLegJobs.contains { $0.destination != choice.target }
            return "Stop at \(target) first, then \(next)" + (carried ? " · freight still signs here" : "")
        case .stopAfter: return "Continue to \(target) after \(choice.current.ports.last.map { catalog.portName($0) } ?? next)"
        case .flyFirst: return "Plan \(target) as the next stop"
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
                : " Orders can’t promise them to both buyers. To sell at both, set each stop’s sale in the plan."))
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
                lines.append("\(job.lane.name) signs here at \(catalog.portName(job.origin)), so \(new) can come "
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
            ? "Signed freight stays signed and aboard with any choice. Only a late arrival forfeits its pay."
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

// MARK: - The plate's typed reading

/// A route as a decision plate draws it: the berth it leaves, each stop
/// and what happens there. Built from an itinerary, never from words.
struct RouteSketch: Equatable {
    struct Stop: Equatable, Identifiable {
        let stop: ItineraryStop
        /// Not a stop of the plan the question was asked about.
        let added: Bool
        /// Jobs whose freight leaves the ship here.
        let delivered: [FreightOffer]
        /// Jobs whose freight stays aboard past this stop.
        let riding: [FreightOffer]
        var id: Int { stop.key }
        var port: StationID { stop.port }
    }

    /// One thing that happens at a stop, in route order.
    enum Fact: Equatable {
        /// Parties who boarded at the previous port leave here.
        case leaves(CabinReservation)
        case delivers(FreightOffer)
        case rides(FreightOffer)
        /// Bought at the previous port before the leg.
        case buys(PurchaseLimit, at: StationID)
        case sells(ItineraryStop)
    }

    let origin: StationID
    let stops: [Stop]
    /// Ports of the plan asked about that this route no longer reaches.
    let dropped: [StationID]

    /// `before` is the plan the question showed: a stop it doesn't have,
    /// by key and port, is marked new and its ports this route skips are
    /// listed. Nil compares with nothing.
    init(_ itinerary: VoyageItinerary?, from origin: StationID, against before: VoyageItinerary? = nil) {
        self.origin = itinerary?.origin ?? origin
        var open: [FreightOffer] = []
        var stops: [Stop] = []
        for stop in itinerary?.stops ?? [] {
            open += stop.jobs
            let delivered = open.filter { $0.destination == stop.port }
            open.removeAll { $0.destination == stop.port }
            let added = before.map { plan in !plan.stops.contains { $0.key == stop.key && $0.port == stop.port } } ?? false
            stops.append(Stop(stop: stop, added: added, delivered: delivered, riding: open))
        }
        self.stops = stops
        let reached = Set(stops.map(\.port))
        var dropped: [StationID] = []
        for port in before?.stops.map(\.port) ?? [] where !reached.contains(port) && !dropped.contains(port) {
            dropped.append(port)
        }
        self.dropped = dropped
    }

    var ports: [StationID] { stops.map(\.port) }

    /// The port each stop's leg leaves from.
    func departure(of index: Int) -> StationID { index == 0 ? origin : stops[index - 1].port }

    func facts(at index: Int) -> [Fact] {
        let stop = stops[index]
        var facts: [Fact] = stop.stop.purchases.map { .buys($0, at: departure(of: index)) }
        if let cabin = stop.stop.cabin { facts.append(.leaves(cabin)) }
        facts += stop.delivered.map(Fact.delivers)
        facts += stop.riding.map(Fact.rides)
        if stop.stop.minimumSpotProceeds != nil { facts.append(.sells(stop.stop)) }
        return facts
    }

    /// The stops worth a line on an option: new ones, and any whose own
    /// facts differ from the same stop on `before`. Unchanged stops are
    /// only drawn on the route.
    func changedStops(from before: RouteSketch?) -> [Int] {
        stops.indices.filter { index in
            let facts = self.facts(at: index)
            guard let before else { return !facts.isEmpty }
            let key = stops[index].stop.key
            guard !stops[index].added, let old = before.stops.firstIndex(where: { $0.stop.key == key }) else { return true }
            return facts != before.facts(at: old)
        }
    }
}

/// A plan choice as the decision plate shows it: why it asks, the plan
/// now, each offered option's route and what it changes, and what isn't
/// offered. Every string is either the proposer's own or built here from
/// typed values, so tests read the same words the captain does.
struct VoyageChoiceBrief: Equatable {
    struct Option: Equatable, Identifiable {
        let option: VoyageChoice.Option
        let label: String
        let role: GameDialogAction.Role
        let route: RouteSketch
        /// Work and instructions the option gives up, named.
        let drops: [String]
        /// What else it moves, breaks or adds, in the proposer's words.
        let changes: [String]
        /// Signed freight it makes late or skips.
        let signed: [String]
        /// Planned work the option keeps, named.
        let keeps: [String]
        var id: String { "plan.choice.\(option.rawValue)" }
        /// Nothing given up, moved, broken or made late.
        var loses: Bool { !drops.isEmpty || !changes.isEmpty || !signed.isEmpty || !route.dropped.isEmpty }
    }

    let title: String
    let department: String
    /// Why it asks, when the request alone doesn't say.
    let lead: [String]
    /// The request in one line: who or what, where, and its terms.
    let request: String?
    let now: RouteSketch
    let options: [Option]
    /// Each option that isn't offered, and why.
    let unoffered: [String]
    let keep: String
    let keepID: String
    /// What stays whichever key is pressed, that no key departs, and when
    /// a planned sale really sells.
    let closing: String
    let refusal: Bool
}

extension VoyageChoiceText {
    static func title(_ choice: VoyageChoice, _ catalog: GameCatalog) -> String {
        switch choice.kind {
        case .destination:
            if saleOnly(choice) == .swap { return "Sell at \(catalog.portName(choice.target)) instead?" }
            return "Add \(catalog.portName(choice.target)) to the route?"
        case .sameStop: return "Replace planned work?"
        case .laterStop: return "\(catalog.portName(choice.target)) is a later stop"
        case .stale: return "Start a new plan at \(catalog.portName(choice.port))?"
        case .conflict: return "This can’t share the leg to \(catalog.portName(choice.target))"
        case .burn: return "Late on the planned burn"
        case .suggestion:
            if let planned = choice.current.destination, planned != choice.target {
                return "Fly to \(catalog.portName(choice.target)) instead of \(catalog.portName(planned))?"
            }
            return "Your plan already flies to \(catalog.portName(choice.target))"
        case .newTerms: return "Use the new terms for \(choice.request.job?.lane.name ?? "this job")?"
        case .refused: return "Plan unchanged"
        }
    }

    /// The header reading: a plan question only edits the plan.
    static let planReading = "Plan edit · signs at departure"

    /// Said on every plan question: no key departs.
    static let editsOnly = "Only the plan changes. Your ship stays docked."

    /// Said when a route on the plate plans a sale: when it really sells.
    static let saleRuns = "Approved orders sell on arrival if bids meet any minimum you set. Fly by hand and you choose whether to sell."

    /// A route that sells at any stop.
    static func plansSale(_ route: RouteSketch) -> Bool { route.stops.contains { $0.stop.minimumSpotProceeds != nil } }

    /// The request in one line, from its typed parts.
    static func request(_ choice: VoyageChoice, _ catalog: GameCatalog) -> String? {
        let request = choice.request
        var parts: [String] = []
        if let cabin = request.cabin {
            parts.append("\(cabin.partyLabel) · \(seatCount(cabin.seats)) · \(catalog.portName(cabin.origin)) → \(catalog.portName(cabin.destination)) · \(cabin.fare.credits) fare")
        }
        if let job = request.job {
            parts.append("\(job.lane.name) · \(job.quantity) × \(catalog.good(job.commodity).lowercased()) → \(catalog.portName(job.destination)) · due \(GameTimeText.day(job.dueAt))")
        }
        if let buy = request.purchase, buy.commodity != request.job?.commodity {
            parts.append("Buy \(buy.quantity) × \(catalog.good(buy.commodity).lowercased()) at \(catalog.portName(choice.port))")
        }
        switch request.sale {
        case .sell?: parts.append("Sale of all free cargo at \(catalog.portName(choice.target))")
        case .sellUnits(let units)?:
            parts.append("Sale of " + units.lines.map { "\($0.quantity) × \(catalog.good($0.item).lowercased())" }.joined(separator: ", ")
                         + " at \(catalog.portName(choice.target))")
        case .keep?, nil: break
        }
        if parts.isEmpty { parts.append("\(catalog.portName(choice.target)) on \(request.burn.rawValue.capitalized)") }
        guard choice.kind != .refused else { return parts.joined(separator: "\n") }
        return parts.joined(separator: "\n") + (request.cabin != nil || request.job != nil ? " · not signed until departure" : "")
    }

    /// The plate's reading of a choice. Nothing here changes the plan.
    static func brief(_ choice: VoyageChoice, _ catalog: GameCatalog) -> VoyageChoiceBrief {
        let plan = choice.current
        let now = RouteSketch(plan.itinerary, from: plan.origin)
        let department = "Flight plan · \(catalog.portName(choice.port))"
        let keep = label(.keep, choice, catalog)
        if choice.kind == .refused {
            return VoyageChoiceBrief(title: title(choice, catalog), department: department,
                                     lead: [choice.reason ?? "The save refused this change.", "Nothing changed. The plan is as it was."],
                                     request: request(choice, catalog), now: now, options: [], unoffered: [],
                                     keep: keep, keepID: "plan.choice.ok", closing: "Cargo aboard and signed freight stay as they are.",
                                     refusal: true)
        }
        var lead: [String] = []
        if choice.kind == .stale { lead.append("The plan from \(catalog.portName(plan.origin)) can’t sign or load anything here.") }
        if let reason = choice.reason { lead.insert(reason, at: 0) }
        // Lines the sale-only cases put on one option or another.
        var extra: [VoyageChoice.Option: (drops: [String], changes: [String])] = [:]
        var unoffered: [String] = []
        // A swap only moves a sale: its closing is when a planned sale runs.
        var swap = false
        let sale = saleOnly(choice)
        if let sale, let stop = plan.first, let floor = stop.minimumSpotProceeds {
            let old = catalog.portName(stop.port), new = catalog.portName(choice.target)
            let ours = stop.saleGoods(catalog)
            let saleName = plan.saleName(floor, of: stop, catalog)
            var replaced: VoyageItinerary?
            var others: [String] = []
            var replaceRefused: String?
            switch choice.outcome(.replace) {
            case .plan(let next, let removes)?:
                replaced = next
                others = removes.filter { $0 != saleName }
            case .unavailable(let why)?: replaceRefused = why
            case nil: break
            }
            switch sale {
            case .swap:
                let quoted = choice.request.sale?.units
                let theirs = quoted.map { units in
                    units.lines.map { "\($0.quantity) × \(catalog.good($0.item).lowercased())" }.joined(separator: ", ")
                } ?? "all free cargo"
                let short: Bool = {
                    guard let mine = stop.saleUnits, let quoted else { return true }
                    return mine.units.contains { item, count in
                        let other = quoted.units[item, default: 0]
                        return count > 0 && other > 0 && choice.held[item, default: 0] < count + other
                    }
                }()
                let wanted = theirs == ours ? (ours == "all free cargo" ? "Both buyers want all free cargo." : "Both buyers want the same \(ours).")
                    : "Your \(old) sale (\(ours)) and this \(new) quote (\(theirs)) name the same goods."
                lead.append(wanted + (short ? " There’s only enough aboard for one sale."
                    : " Orders can’t promise them to both buyers. To sell at both, set each stop’s sale in the plan."))
                lead.append("Your \(old) order has " + (floor > 0 ? "a \(floor.credits) minimum." : "no minimum."))
                let newFloor = replaced?.stops.first?.minimumSpotProceeds
                let sets = newFloor.map { $0 > 0 ? "Sets the \(new) minimum to \($0.credits)." : "Plans a sale at \(new) with no minimum." }
                    ?? "Plans no sale at \(new)."
                extra[.replace] = ([saleName] + others, [sets])
                swap = true
            case .addFirst:
                let afterOffered: Bool = if case .plan? = choice.outcome(.stopAfter) { true } else { false }
                if let cabin = choice.request.cabin {
                    lead.append("\(cabin.partyLabel) boards here at \(catalog.portName(cabin.origin)), so \(new) comes first.")
                } else if let job = choice.request.job {
                    lead.append("\(job.lane.name) signs here at \(catalog.portName(job.origin)), so \(new) can come "
                        + (afterOffered ? "before or after \(old)." : "first."))
                }
                lead.append("Your \(old) sale stays planned: \(ours), " + (floor > 0 ? "at least \(floor.credits)." : "with no minimum."))
                if let replaceRefused {
                    unoffered.append("Replacing isn’t offered. \(replaceRefused)")
                } else if choice.outcome(.replace) != nil {
                    let own = replaced?.stops.first?.minimumSpotProceeds.map { floor in
                        "\(new) then plans only this quote’s sale" + (floor > 0 ? ", at least \(floor.credits)." : ", with no minimum.")
                    }
                    extra[.replace] = (["the \(old) sale"] + others, own.map { [$0] } ?? [])
                }
            }
        }
        // Each option, its route and what it changes.
        var options: [VoyageChoiceBrief.Option] = []
        var signedLate = false
        for (option, outcome) in choice.outcomes where option != .keep {
            guard case .plan(let next, let removes) = outcome else { continue }
            let route = RouteSketch(next, from: next?.origin ?? choice.port, against: plan.itinerary)
            let (signed, plain) = removes.partitioned(isSignedNote)
            signedLate = signedLate || !signed.isEmpty
            var drops: [String] = []
            var changes: [String] = []
            if option == .replace, let lines = extra[.replace] {
                (drops, changes) = lines
            } else if option == .replace {
                drops = plain
            } else {
                // Whatever another route gives up is worked out from the
                // plans themselves, not from how the proposer worded it.
                let lost = losses(plan, to: next, catalog, work: option != .useNewTerms)
                drops = lost.all
                changes = plain.filter { !lost.notes.contains($0) }
            }
            let keeps = keptWork(plan, in: next, catalog)
            options.append(VoyageChoiceBrief.Option(option: option, label: label(option, choice, catalog),
                                                    role: option == .replace || !drops.isEmpty ? .destructive : .standard,
                                                    route: route, drops: drops, changes: changes, signed: signed, keeps: keeps))
        }
        // Return takes the one option that only adds to the plan, if exactly
        // one does: every planned stop kept as it is, nothing given up,
        // moved or made late. A replacement, a new burn or sale and new
        // terms never answer it.
        let adds: Set<VoyageChoice.Option> = [.stopFirst, .stopAfter, .flyFirst, .continueHere]
        let safe = options.indices.filter { at in
            let option = options[at]
            guard adds.contains(option.option), !option.loses,
                  case .plan(let next, _)? = choice.outcome(option.option) else { return false }
            return keepsEveryStop(plan.itinerary, in: next)
        }
        if safe.count == 1, let at = safe.first {
            let only = options[at]
            options[at] = VoyageChoiceBrief.Option(option: only.option, label: only.label, role: .primary, route: only.route,
                                                   drops: only.drops, changes: only.changes, signed: only.signed, keeps: only.keeps)
        }
        let implied = sale == .addFirst && choice.request.cabin != nil
        if sale != .swap {
            for (option, why) in choice.unavailable where !(sale == .addFirst && (option == .replace || (implied && option == .stopAfter))) {
                unoffered.append(unavailableName(option, choice, catalog) + " isn’t offered. " + why)
            }
        }
        let sells = plansSale(now) || options.contains { plansSale($0.route) }
        let base: String? = swap && sells ? nil : signedLate
            ? "Signed freight stays signed and aboard with any choice. Only a late arrival forfeits its pay."
            : "Cargo aboard and signed freight stay as they are."
        let close = ([base, editsOnly].compactMap { $0 } + (sells ? [saleRuns] : [])).joined(separator: " ")
        return VoyageChoiceBrief(title: title(choice, catalog), department: department, lead: lead,
                                 request: request(choice, catalog), now: now, options: options, unoffered: unoffered,
                                 keep: keep, keepID: "plan.choice.keep", closing: close, refusal: false)
    }

    /// What a plan gives up on the way to `next`, from the plans: planned
    /// jobs and parties it no longer carries, and backup loads it can't
    /// keep, named as the plan names them. `spared` is a stop whose own jobs
    /// and parties its editor already names; `work: false` counts only backup
    /// loads, for new terms that swap a job for its own re-posting. `notes`
    /// holds every wording a proposer uses for those losses, so the plate
    /// names each one once.
    static func losses(_ plan: VoyageDraft, to next: VoyageItinerary?, _ catalog: GameCatalog,
                       sparing spared: ItineraryStop? = nil, work: Bool = true) -> (all: [String], notes: Set<String>) {
        let after = VoyageDraft(ship: plan.ship, itinerary: next ?? VoyageItinerary(origin: plan.origin), revision: plan.revision)
        var all: [String] = []
        var notes: Set<String> = []
        func lose(_ name: String) {
            all.append(name)
            notes.formUnion([name, "Drops \(name)."])
        }
        if work {
            let keptJobs = Set(after.jobs.map(\.id))
            let keptParties = Set(after.cabins.flatMap { $0.parties.map(\.id) })
            // `assign` names every job it takes off the edited stop.
            let sparedJobs = Set(spared?.jobs.map(\.id) ?? [])
            for job in plan.jobs where !keptJobs.contains(job.id) && !sparedJobs.contains(job.id) {
                lose(VoyageDraft.jobName(job, catalog))
            }
            for cabin in plan.cabins {
                let lost = cabin.parties.filter { !keptParties.contains($0.id) && !(spared?.cabin?.partyIDs.contains($0.id) ?? false) }
                guard !lost.isEmpty else { continue }
                lose(lost.count == cabin.parties.count ? VoyageDraft.partyName(cabin, catalog)
                    : lost.map(\.lead.name).joined(separator: ", "))
            }
        }
        for backup in plan.backupsLost(in: after, catalog) {
            lose(backup)
        }
        return (all, notes)
    }

    /// Every stop of `plan` is in `next` at the same port with the same
    /// buys, sale and backup. Planned jobs and parties are checked by
    /// `losses` (an inserted leg carries a job through, so it moves between
    /// stops); timing may move, and lateness is named separately.
    static func keepsEveryStop(_ plan: VoyageItinerary, in next: VoyageItinerary?) -> Bool {
        guard let next else { return plan.stops.isEmpty }
        return plan.stops.allSatisfy { stop in
            next.stops.contains { kept in
                kept.key == stop.key && kept.port == stop.port && kept.burn == stop.burn
                    && kept.purchases == stop.purchases && kept.maximumSpend == stop.maximumSpend
                    && kept.minimumSpotProceeds == stop.minimumSpotProceeds && kept.spareCargo == stop.spareCargo
                    && kept.response == stop.response
            }
        }
    }

    /// The planned jobs and parties `next` still carries, by name.
    static func keptWork(_ plan: VoyageDraft, in next: VoyageItinerary?, _ catalog: GameCatalog) -> [String] {
        let kept = work(next.map { VoyageDraft(ship: plan.ship, itinerary: $0, revision: plan.revision) }, catalog)
        return work(plan, catalog).filter { work in kept.contains { $0.id == work.id } }.map(\.name)
    }

    /// Planned jobs and parties by identity and name, in route order.
    private static func work(_ plan: VoyageDraft?, _ catalog: GameCatalog) -> [(id: String, name: String)] {
        guard let plan else { return [] }
        var work = plan.jobs
            .map { (id: "job:" + $0.id, name: "\($0.lane.name) to \(catalog.portName($0.destination))") }
        // Each party by its own id: a cabin that gains a party keeps the first.
        for cabin in plan.cabins {
            work += cabin.parties.map { (id: "party:\($0.id)", name: cabin.parties.count == 1 ? cabin.partyLabel : $0.lead.name) }
        }
        return work
    }

    /// One fact at a stop, in a line.
    static func fact(_ fact: RouteSketch.Fact, _ catalog: GameCatalog) -> String {
        switch fact {
        case .leaves(let cabin):
            return "\(cabin.partyLabel) leaves · \(cabin.fare.credits) fare"
        case .delivers(let job):
            return "Deliver \(job.quantity) × \(catalog.good(job.commodity).lowercased()) · \(job.lane.name)"
        case .rides(let job):
            return "\(job.quantity) × \(catalog.good(job.commodity).lowercased()) rides through to \(catalog.portName(job.destination))"
        case .buys(let buy, let port):
            return "Buys \(buy.quantity) × \(catalog.good(buy.item).lowercased()) at \(catalog.portName(port))"
        case .sells(let stop):
            // Planned, not sold: the floor it must clear, if any.
            let floor = stop.minimumSpotProceeds ?? 0
            return "Planned sale · \(stop.saleGoods(catalog)) · " + (floor > 0 ? "at least \(floor.credits)" : "no minimum")
        }
    }

    /// "Ceres → Mars → Vesta".
    static func route(_ sketch: RouteSketch, _ catalog: GameCatalog) -> String {
        ([sketch.origin] + sketch.ports).map { catalog.portName($0) }.joined(separator: " → ")
    }

    /// Hover help for an option's key: its route, and that it only plans.
    static func help(_ option: VoyageChoiceBrief.Option, _ catalog: GameCatalog) -> String {
        let route = option.route.stops.isEmpty ? "Clears the route." : "Plans " + Self.route(option.route, catalog) + "."
        let loss = option.drops.isEmpty ? "" : " Drops \(option.drops.count == 1 ? "1 item" : "\(option.drops.count) items")."
        let sale = plansSale(option.route) ? " " + saleRuns : ""
        return route + loss + " Nothing signs, boards or is bought until each leg departs." + sale
    }
}
