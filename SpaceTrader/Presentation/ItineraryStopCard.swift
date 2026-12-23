import GameContent
import GameCore
import OrbitalMechanics
import SwiftUI

/// One stop on the route rail: the planet it reaches, its place in the
/// route, when it arrives, and what boards, signs, is bought, delivered and
/// sold there, each against its own deadlines.
struct ItineraryStopCard: View {
    let store: GameStore
    let review: VoyageReview
    let index: Int
    @Binding var open: Int?
    let move: (Int) -> Void
    let remove: () -> Void
    /// Shows why an edit from this card wasn't saved.
    var report: (String?) -> Void = { _ in }

    private var draft: VoyageDraft { review.draft }
    private var stop: ItineraryStop { draft.stops[index] }
    private var quote: ItineraryQuote.Stop? { review.quote.stops[safe: index] }
    private var catalog: GameCatalog { store.catalog }
    private var ordinal: Int { index + 1 }
    private var locked: Bool { index < review.locked }
    private var id: String { "plan.stop.\(ordinal)" }
    private var name: String { catalog.portName(stop.port) }
    private var leg: RouteLeg { RouteLeg(index, review) }
    /// The flight that launched this leg, now in the air: to this port, or
    /// to the approved backup's when it diverted. What it carries decides
    /// what the stop says.
    private var flying: ActiveJourney? {
        guard locked, index == 0, let journey = store.state.activeJourney, journey.ship == draft.ship,
              journey.origin == draft.origin else { return nil }
        return journey
    }
    /// The flight's own arrival while it is in the air to this port, else
    /// the quote's. Only the quoted arrival prices passengers; this only labels.
    private var arrival: GameTime? {
        if let flying, flying.destination == stop.port { return flying.arrivesAt }
        return quote?.arrival
    }

    var body: some View {
        // The party leaving here is the one this stop's leg boards: one
        // row says who they are, where they board and what they pay here.
        let parties = review.parties.filter { $0.key == stop.key }
        let leaving = review.disembarking(at: index)
        HStack(alignment: .top, spacing: RouteRail.spacing) {
            StopBadge(port: stop.port, ordinal: ordinal, leg: leg, catalog: catalog)
            VStack(alignment: .leading, spacing: 6) {
                header
                if index == 0, !locked { aboard }
                ForEach(review.jobs.filter { $0.key == stop.key }) { job in
                    JobLine(store: store, review: review, job: job, locked: locked,
                            aboard: flying.map { StopCopy.signed(job.planned, on: $0, store.state.consignments) }, report: report)
                }
                ForEach(parties) { party in
                    let here = leaving == party.planned
                    PartyLine(store: store, review: review, party: party, locked: locked,
                              aboard: flying.map { StopCopy.boarded(party.planned, on: $0) },
                              leavesHere: here, report: report) {
                        if here, let leaving { disembark(leaving, under: true) }
                    }
                }
                ForEach(stop.purchases, id: \.item) { buy in purchase(buy) }
                deliveries
                if let leaving, !parties.contains(where: { $0.planned == leaving }) { disembark(leaving) }
                if stop.minimumSpotProceeds != nil {
                    Label(stop.saleSummary(catalog), systemImage: "tag")
                        .font(.system(size: 12)).foregroundStyle(PortPalette.secondaryInk).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("\(id).saleSummary")
                }
                if StopCopy.unquotedInFlight(review, index: index, flight: store.state.activeJourney) {
                    // Not a fault: in the air there is no berth to quote any stop from.
                    Label(StopCopy.unquotedInFlight, systemImage: "clock")
                        .font(.system(size: 12)).foregroundStyle(PortPalette.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("\(id).issue")
                } else if let issue = review.stopIssue(index, catalog) {
                    warning(issue).accessibilityIdentifier(quote?.issue != nil ? "\(id).issue" : "\(id).limits")
                }
                ForEach(review.breaks.filter { $0.key == stop.key }, id: \.self) { problem in warning(problem.message) }
                if open == stop.key, !locked {
                    StopSettings(store: store, review: review, index: index, report: report)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 6)
        .background(alignment: .topLeading) {
            RouteRail(above: leg, below: index + 1 < draft.stops.count ? RouteLeg(index + 1, review) : .open,
                      node: 6 + StopBadge.side / 2)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(id)
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.system(size: 12)).foregroundStyle(PortPalette.warning)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var phase: String {
        if locked { return store.state.activeJourney != nil && index == 0 ? "In flight" : "Approved" }
        return index == 0 ? "Next leg" : "Planned"
    }

    /// Port, phase and the stop's keys; then the arrival readout and the
    /// leg's terms. Keys drop below the name when the column is narrow.
    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            BesideOrBelow(spacing: 10, rowSpacing: 5) {
                title
                keys
            }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    eta
                    schedule(wraps: false)
                }
                VStack(alignment: .leading, spacing: 2) {
                    eta
                    schedule(wraps: true)
                }
            }
        }
    }

    @ViewBuilder private var eta: some View {
        if let arrival {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text("ETA").font(.system(size: 10, weight: .bold, design: .monospaced)).tracking(0.6)
                    .foregroundStyle(PortPalette.secondaryInk)
                Text(GameTimeText.stamp(arrival))
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundStyle(leg == .planned ? PortPalette.ink : PortPalette.keyLight)
            }
            .fixedSize()
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Arrives \(GameTimeText.stamp(arrival))")
            .accessibilityIdentifier("\(id).eta")
        }
    }

    private var title: some View {
        HStack(alignment: .center, spacing: 7) {
            Text(name).font(.system(size: 16, weight: .bold)).lineLimit(1).fixedSize()
                .foregroundStyle(PortPalette.ink)
            Text(phase.uppercased())
                .font(.system(size: 10, weight: .bold, design: .monospaced)).tracking(0.6)
                .lineLimit(1).fixedSize()
                .padding(.horizontal, 5).padding(.vertical, 2)
                .foregroundStyle(leg.tone)
                .background(leg.tone.opacity(0.13), in: Capsule())
                .overlay(Capsule().stroke(leg.tone.opacity(0.5)))
                .accessibilityIdentifier("\(id).phase")
        }
    }

    @ViewBuilder private var keys: some View {
        if !locked {
            HStack(spacing: 4) {
                Button { move(index - 1) } label: { glyph("arrow.up") }
                    .planKey()
                    .disabled(index == 0 || index - 1 < review.locked)
                    .accessibilityLabel("Move \(name) earlier")
                    .accessibilityIdentifier("\(id).moveUp")
                    .help("Move \(name) earlier. A move that would strand a passenger is refused, and one that drops work asks first.")
                Button { move(index + 1) } label: { glyph("arrow.down") }
                    .planKey()
                    .disabled(index == draft.stops.count - 1)
                    .accessibilityLabel("Move \(name) later")
                    .accessibilityIdentifier("\(id).moveDown")
                    .help("Move \(name) later. A move that would strand a passenger is refused, and one that drops work asks first.")
                let editing = open == stop.key
                Button { open = editing ? nil : stop.key } label: { glyph("slider.horizontal.3") }
                    .planKey(selected: editing)
                    .accessibilityLabel("Edit the \(name) leg")
                    .accessibilityAddTraits(editing ? .isSelected : [])
                    .accessibilityIdentifier("\(id).edit")
                    .help(editing ? "Close the \(name) leg’s settings."
                          : "Burn, departure, goods, fuel reserve, spending cap, sale and what orders do if terms fail.")
                Button(action: remove) { glyph("xmark") }
                    .planKey()
                    .accessibilityLabel("Remove \(name)")
                    .accessibilityIdentifier("\(id).remove")
                    .help("Remove \(name) from the plan. You see everything it takes with it before anything changes.")
            }
            .fixedSize()
        }
    }

    private func glyph(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.system(size: 12, weight: .bold)).frame(width: 18, height: 18)
    }

    /// Free cargo aboard and what it is for, in one line: "6 × Water for
    /// Vesta · 1 × Machinery free". The proof (paid for, what each job no
    /// longer buys, what orders sell) is in the help text.
    @ViewBuilder private var aboard: some View {
        let free = store.state.player.ownedShips[draft.ship]?.freeCargo.filter { $0.value > 0 } ?? [:]
        if !free.isEmpty {
            let parts = Self.aboardParts(free, stop: stop, catalog: catalog) + Self.owedParts(free, stop: stop, catalog: catalog)
            let use = stop.minimumSpotProceeds != nil ? stop.saleSummary(catalog)
                : "What jobs don’t take stays aboard."
            let shares = stop.heldShares(from: free)
            let covered = stop.jobs.compactMap { job -> String? in
                let held = shares[job.id, default: 0]
                guard held > 0 else { return nil }
                let rest = max(0, job.quantity - held)
                return "\(job.lane.name) takes \(held) from the hold, "
                    + (rest == 0 ? "so none is bought for it." : "so \(rest) more is bought for it.")
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("IN HOLD").font(.system(size: 10, weight: .bold, design: .monospaced)).tracking(0.6)
                    .foregroundStyle(PortPalette.good).fixedSize()
                Text(parts.joined(separator: " · "))
                    .font(.system(size: 12)).foregroundStyle(PortPalette.ink.opacity(0.86))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(parts.joined(separator: " · "))
            .consoleHelp((["Already aboard and paid for."] + covered + [use]).joined(separator: " "))
            .accessibilityIdentifier("\(id).aboard")
        }
    }

    /// Free cargo split between the stop's jobs, by their port, and the
    /// rest, free.
    static func aboardParts(_ free: [CommodityID: Int], stop: ItineraryStop, catalog: GameCatalog) -> [String] {
        let shares = stop.heldShares(from: free)
        var left = free
        var parts: [String] = []
        for job in stop.jobs {
            let take = shares[job.id, default: 0]
            guard take > 0 else { continue }
            left[job.commodity, default: 0] -= take
            parts.append("\(take) × \(catalog.good(job.commodity)) for \(catalog.portName(job.destination))")
        }
        for (item, units) in left.sorted(by: { $0.key.rawValue < $1.key.rawValue }) where units > 0 {
            parts.append("\(units) × \(catalog.good(item)) free")
        }
        return parts
    }

    /// Per good, where jobs on this leg share it: what is aboard against
    /// what they need in all, and what the leg buys. Units are one pool,
    /// so the totals are the honest figure.
    static func owedParts(_ free: [CommodityID: Int], stop: ItineraryStop, catalog: GameCatalog) -> [String] {
        let goods = Dictionary(grouping: stop.jobs, by: \.commodity).filter { $0.value.count > 1 }
        return goods.keys.sorted { $0.rawValue < $1.rawValue }.map { item in
            let need = goods[item, default: []].reduce(0) { $0 + $1.quantity }
            let buys = stop.purchases.first { $0.item == item }?.quantity ?? 0
            let name = catalog.good(item).lowercased()
            return "\(name): \(free[item, default: 0]) aboard of \(need) for \(goods[item, default: []].count) jobs"
                + (buys > 0 ? " · buys \(buys)" : "")
        }
    }

    /// The leg's own terms: burn, wait, departure, reserve and spending,
    /// beside the arrival readout when they fit on its line.
    private func schedule(wraps: Bool) -> some View {
        var parts: [String] = [stop.burn.rawValue.capitalized]
        if let flying {
            // The leg has left: what it actually flies, not what it was to do.
            parts = StopCopy.flown(flying, planned: stop.port, catalog)
        } else if stop.waitSeconds > 0 {
            parts.append("waits \(GameTimeText.interval(stop.waitSeconds)) at \(catalog.portName(draft.itinerary.ports[index]))")
        }
        if flying == nil, let departure = quote?.departure {
            parts.append(quote?.departsNow == true ? "leaves now" : "leaves " + GameTimeText.stamp(departure))
        }
        if flying == nil, stop.fuelReserve > 0 { parts.append("reserve \(stop.fuelReserve)") }
        if flying == nil, let limits = quote?.limits, limits.spend > 0 || !limits.followsQuote {
            parts.append("spends \(limits.spend.credits)" + (limits.followsQuote ? "" : " of \(limits.maximumSpend.credits) cap"))
        }
        return Text(parts.joined(separator: " · "))
            .font(.system(size: 12)).foregroundStyle(PortPalette.secondaryInk)
            .lineLimit(wraps ? 3 : 1).fixedSize(horizontal: !wraps, vertical: true)
            .accessibilityIdentifier("\(id).schedule")
    }

    private func purchase(_ buy: PurchaseLimit) -> some View {
        let from = catalog.portName(draft.itinerary.ports[index])
        // Once the leg has left, its buy is settled either way: never "to buy", never a price still to pay.
        let price = flying == nil ? quote?.limits?.purchases.first { $0.item == buy.item } : nil
        var terms = flying != nil ? StopCopy.pastBuy(from: from) : "at \(from) before the leg leaves · unpaid"
        if flying == nil, buy.unitCeiling < VoyageItinerary.maximumQuantity { terms += " · ≤\(buy.unitCeiling.credits)/u" }
        return ManifestLine {
            ManifestIcon(item: buy.item, mark: "cart.fill", tone: flying != nil ? PortPalette.secondaryInk : PortPalette.instrumentBlue)
        } content: {
            ManifestHeadline {
                ManifestTitle((flying != nil ? "Departure buy of " : "To buy ") + "\(buy.quantity) × \(catalog.good(buy.item))")
            } figure: {
                if let price { Money("≈" + price.total.credits, tone: PortPalette.ink) }
            }
            Text(terms).font(.system(size: 12)).foregroundStyle(PortPalette.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        } accessory: {
            if !locked {
                Button {
                    let key = stop.key
                    report(store.editVoyage(from: draft) { try $0.update(key) { $0.purchases.removeAll { $0.item == buy.item } } }.refusal)
                } label: {
                    Image(systemName: "minus").font(.system(size: 12, weight: .bold)).frame(width: 16, height: 16)
                }
                .planKey(height: 26)
                .accessibilityLabel("Don’t buy \(catalog.good(buy.item).lowercased())")
                .accessibilityIdentifier("\(id).buy.\(buy.item.rawValue).remove")
                .help("Don’t buy \(catalog.good(buy.item).lowercased()) for this leg. Jobs that needed it say so.")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("\(id).buy.\(buy.item.rawValue)")
    }

    /// Freight paid here, each against its own cutoffs at this stop's ETA.
    @ViewBuilder private var deliveries: some View {
        ForEach(review.deliveries(at: index), id: \.offer.id) { item in
            ManifestLine {
                ManifestIcon(item: item.offer.commodity, mark: "arrow.down.to.line", tone: PortPalette.good)
            } content: {
                ManifestHeadline {
                    ManifestTitle("Delivers \(item.offer.quantity) × \(catalog.good(item.offer.commodity))")
                } figure: {
                    Money(StopCopy.freightPays(item), tone: PortPalette.good)
                }
                ForEach(StopCopy.freightWindows(item), id: \.label) { MarginRow(window: $0) }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("\(id).delivery.\(item.offer.id)")
        }
    }

    /// Passengers leaving the ship here: their payout at the quoted ETA and
    /// the connection and early-bonus cutoffs it is measured against. Only a
    /// quoted arrival prices it, as before; the flight's own time only labels.
    /// With the party's own line above it, its base fare is already shown.
    @ViewBuilder private func disembark(_ cabin: CabinReservation, under line: Bool = false) -> some View {
        // Never shown leaving on a departure the party can't board.
        if let arrival = quote?.arrival, quote?.departure.map({ StopCopy.boards(cabin, at: $0) }) == true {
            VStack(alignment: .leading, spacing: 2) {
                ManifestHeadline {
                    Label("Leaves the ship here", systemImage: "figure.walk.departure")
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(PortPalette.ink)
                } figure: {
                    // A stop whose landing the engine didn't price, or whose own
                    // terms void it, shows the terms, never a payment.
                    if StopCopy.priced(quote) {
                        Money(StopCopy.passengerPays(cabin, at: arrival, underParty: line), tone: PortPalette.good)
                    } else if !line {
                        Money("base \(cabin.fare.credits)", tone: PortPalette.secondaryInk)
                    }
                }
                ForEach(StopCopy.passengerWindows(cabin, at: arrival), id: \.label) { MarginRow(window: $0) }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("\(cabin.partyLabel) leaves the ship here")
            .accessibilityIdentifier("\(id).disembark")
        }
    }
}

/// "Freight due +3d 4h spare", always with its own label. An owed
/// deadline reads late in warning; a bonus window only reads missed.
struct MarginRow: View {
    let label: String
    let margin: Int64?
    var kind: StopCopy.Window.Kind = .owed

    init(window: StopCopy.Window) {
        label = window.label
        margin = window.margin
        kind = window.kind
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline) {
                caption.fixedSize()
                Spacer(minLength: 6)
                value
            }
            VStack(alignment: .leading, spacing: 0) {
                caption.fixedSize(horizontal: false, vertical: true)
                value
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var caption: some View {
        Text(label).font(.system(size: 12)).foregroundStyle(PortPalette.secondaryInk)
    }

    @ViewBuilder private var value: some View {
        if let reading = StopCopy.reading(margin, kind) {
            Text(reading.text).font(.system(size: 12, weight: .semibold, design: .monospaced)).foregroundStyle(reading.tone.color)
                .lineLimit(1).fixedSize()
        } else {
            Text("—").font(.system(size: 12)).foregroundStyle(PortPalette.secondaryInk)
        }
    }
}

extension DeliveryMargin {
    init(seconds: Int64) { self.init(arriving: GameTime(elapsedSeconds: 0), by: GameTime(elapsedSeconds: seconds)) }
}

/// A row of the stop's manifest: the good or face it concerns, its terms,
/// and at most one key.
struct ManifestLine<Icon: View, Content: View, Accessory: View>: View {
    @ViewBuilder let icon: () -> Icon
    @ViewBuilder let content: () -> Content
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            icon()
            VStack(alignment: .leading, spacing: 2) { content() }
                .frame(maxWidth: .infinity, alignment: .leading)
            accessory()
        }
    }
}

extension ManifestLine where Accessory == EmptyView {
    init(@ViewBuilder icon: @escaping () -> Icon, @ViewBuilder content: @escaping () -> Content) {
        self.init(icon: icon, content: content, accessory: { EmptyView() })
    }
}

/// A good's own icon in a small recess, marked with what happens to it.
struct ManifestIcon: View {
    let item: CommodityID
    var mark: String?
    var tone: Color = PortPalette.secondaryInk
    static let side: CGFloat = 28

    var body: some View {
        CommodityIcon(id: item, size: Self.side - 6)
            .frame(width: Self.side, height: Self.side)
            .background(PortPalette.deepSteel, in: ClippedPlate(cut: 3))
            .overlay(ClippedPlate(cut: 3).stroke(PortPalette.seam))
            .overlay(alignment: .bottomTrailing) {
                if let mark { ManifestMark(symbol: mark, tone: tone).offset(x: 4, y: 4) }
            }
            .padding(.trailing, mark == nil ? 0 : 3)
            .accessibilityHidden(true)
    }
}

/// The corner lamp on a manifest icon: bought, delivered, signed.
struct ManifestMark: View {
    let symbol: String
    let tone: Color

    var body: some View {
        Image(systemName: symbol).font(.system(size: 8, weight: .heavy))
            .foregroundStyle(PortPalette.actionInk)
            .frame(width: 14, height: 14)
            .background(tone, in: Circle())
            .overlay(Circle().stroke(PortPalette.deepSteel, lineWidth: 1.5))
            .accessibilityHidden(true)
    }
}

/// A figure in the manifest: a payment, price or destination.
struct Money: View {
    let text: String
    let tone: Color
    init(_ text: String, tone: Color) {
        self.text = text
        self.tone = tone
    }

    var body: some View {
        Text(text).font(.system(size: 13, weight: .semibold, design: .monospaced)).foregroundStyle(tone)
    }
}

/// The first line of a manifest row: what it is, its state and its
/// figure. It keeps one line where the column allows, then puts the state
/// under the title, then stacks all three; the words never shrink.
struct ManifestHeadline<Title: View, Tag: View, Figure: View>: View {
    @ViewBuilder let title: () -> Title
    @ViewBuilder var tag: () -> Tag
    @ViewBuilder var figure: () -> Figure

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                title().fixedSize()
                tag().fixedSize()
                Spacer(minLength: 6)
                figure().fixedSize()
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    title().fixedSize()
                    Spacer(minLength: 6)
                    figure().fixedSize()
                }
                tag().fixedSize()
            }
            VStack(alignment: .leading, spacing: 3) {
                title().fixedSize(horizontal: false, vertical: true)
                tag().fixedSize()
                figure().fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

extension ManifestHeadline where Tag == EmptyView {
    init(@ViewBuilder title: @escaping () -> Title, @ViewBuilder figure: @escaping () -> Figure) {
        self.init(title: title, tag: { EmptyView() }, figure: figure)
    }
}

/// A manifest row's name, at the size every row uses.
struct ManifestTitle: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.system(size: 14, weight: .semibold)).foregroundStyle(PortPalette.ink)
    }
}

/// Whether a job's freight leaves the ship at this stop or rides through
/// intermediate docks to a later one, and when it is due.
struct FreightRoute: View {
    let deliversHere: Bool
    let destination: String
    let due: GameTime

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                chip.fixedSize()
                deadline
            }
            VStack(alignment: .leading, spacing: 2) {
                chip.fixedSize(horizontal: false, vertical: true)
                deadline
            }
        }
    }

    private var chip: some View {
        let tone = deliversHere ? PortPalette.good : PortPalette.instrumentBlue
        return (Text(Image(systemName: deliversHere ? "arrow.down.to.line" : "arrow.forward")) + Text(" ")
                + Text(deliversHere ? "DELIVERS HERE" : "RIDES THROUGH TO \(destination.uppercased())"))
            .font(.system(size: 10, weight: .bold, design: .monospaced)).tracking(0.4)
            .foregroundStyle(tone)
            .accessibilityLabel(deliversHere ? "Delivers here" : "Rides through to \(destination)")
    }

    private var deadline: some View {
        Text("due \(GameTimeText.day(due))").font(.system(size: 12, weight: .semibold, design: .monospaced))
            .foregroundStyle(PortPalette.ink.opacity(0.86)).lineLimit(1).fixedSize()
    }
}

/// A job on a stop: where it signs and where it is paid, with what to do
/// about it. Expired work offers only its removal, never a flight.
private struct JobLine: View {
    let store: GameStore
    let review: VoyageReview
    let job: VoyageReview.Job
    let locked: Bool
    /// Nil unless its leg is in flight; then whether that flight really
    /// carries it signed. Goods bought for it don't sign it.
    let aboard: Bool?
    let report: (String?) -> Void

    var body: some View {
        let offer = job.planned
        let catalog = store.catalog
        let blocked = job.status.blocksDeparture
        let deliversHere = review.draft.stop(job.key)?.port == offer.destination
        ManifestLine {
            ManifestIcon(item: offer.commodity, mark: job.status == .aboard || aboard == true ? "checkmark" : nil, tone: PortPalette.good)
        } content: {
            ManifestHeadline {
                ManifestTitle("\(offer.quantity) × \(catalog.good(offer.commodity))")
            } tag: {
                WorkTag(status: job.status, aboard: aboard, orders: store.state.orders.active != nil)
            } figure: {
                Money("base " + offer.lane.payment.credits, tone: blocked ? PortPalette.secondaryInk : PortPalette.good)
            }
            FreightRoute(deliversHere: deliversHere, destination: catalog.portName(offer.destination), due: offer.dueAt)
            Text(StopCopy.jobDetail(offer, blocked: blocked, signed: aboard, catalog))
                .font(.system(size: 12)).foregroundStyle(PortPalette.secondaryInk)
                .lineLimit(3).fixedSize(horizontal: false, vertical: true)
            switch job.status {
            case .changed(let detail):
                note(detail)
                HStack(spacing: 8) {
                    if let live = job.live {
                        Button("Use current terms") { replace(offer, with: live) }
                            .buttonStyle(StationKeyStyle(height: 30))
                            .accessibilityIdentifier("plan.job.\(offer.id).acceptTerms")
                    }
                    removal(offer).buttonStyle(StationKeyStyle(height: 30))
                }
            case .expired(let detail):
                note(detail)
                removal(offer).buttonStyle(StationKeyStyle(height: 30))
            default:
                EmptyView()
            }
        } accessory: {
            if !blocked, !locked {
                Button(action: { remove(offer) }) {
                    Image(systemName: "minus").font(.system(size: 12, weight: .bold)).frame(width: 16, height: 16)
                }
                .planKey(height: 26)
                .accessibilityLabel("Remove this job")
                .accessibilityIdentifier("plan.job.\(offer.id).remove")
                .consoleHelp(Self.removeHelp(offer))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("plan.job.\(offer.id)")
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(PortPalette.warning).fixedSize(horizontal: false, vertical: true)
    }

    static func removeHelp(_ offer: FreightOffer) -> String {
        "Take \(offer.lane.name) off the plan. Its cargo stays aboard. The planned buy shrinks only by what this job needed. Other work and extra goods you planned stay."
    }

    private func removal(_ offer: FreightOffer) -> some View {
        Button("Remove this job") { remove(offer) }
            .accessibilityIdentifier("plan.job.\(offer.id).remove")
            .consoleHelp(Self.removeHelp(offer))
    }

    private func remove(_ offer: FreightOffer) {
        let removal = store.removeJob(offer, from: review)
        report(removal.refusal ?? removal.account)
    }

    private func replace(_ offer: FreightOffer, with live: FreightOffer) {
        let key = job.key
        report(store.editVoyage(from: review.draft) { draft in
            try draft.update(key) { stop in
                if stop.offer?.id == offer.id { stop.offer = live }
                if let at = stop.through.firstIndex(where: { $0.id == offer.id }) { stop.through[at] = live }
            }
        }.refusal)
    }
}

/// A party on a stop: who they are, where they board, and, on the stop
/// they leave at, what they pay there.
private struct PartyLine<Leaving: View>: View {
    let store: GameStore
    let review: VoyageReview
    let party: VoyageReview.Party
    let locked: Bool
    /// Nil unless its leg is in flight; then whether the party boarded it.
    let aboard: Bool?
    /// This card shows them leaving the ship, so the line needn't say where.
    let leavesHere: Bool
    let report: (String?) -> Void
    @ViewBuilder let leaving: () -> Leaving

    var body: some View {
        let cabin = party.planned
        let catalog = store.catalog
        let blocked = party.status.blocksDeparture
        ManifestLine {
            PartyFaces(cabin: cabin)
        } content: {
            ManifestHeadline {
                ManifestTitle(cabin.partyLabel)
            } tag: {
                WorkTag(status: party.status, aboard: aboard, orders: store.state.orders.active != nil)
            } figure: {
                Money("base " + cabin.fare.credits, tone: blocked ? PortPalette.secondaryInk : PortPalette.good)
            }
            Text(StopCopy.partyDetail(cabin, blocked: blocked, boarded: aboard, leavesHere: leavesHere, catalog))
                .font(.system(size: 12)).foregroundStyle(PortPalette.secondaryInk)
                .lineLimit(3).fixedSize(horizontal: false, vertical: true)
            if case .expired(let detail) = party.status { note(detail) }
            if case .changed(let detail) = party.status { note(detail) }
            leaving()
            if !locked, blocked { removal.buttonStyle(StationKeyStyle(height: 30)) }
        } accessory: {
            if !locked, !blocked {
                Button(action: remove) {
                    Image(systemName: "minus").font(.system(size: 12, weight: .bold)).frame(width: 16, height: 16)
                }
                .planKey(height: 26)
                .accessibilityLabel("Remove passengers")
                .accessibilityIdentifier("plan.party.\(party.key).remove")
                .consoleHelp(Self.removeHelp)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("plan.party.\(party.key)")
    }

    static var removeHelp: String { "The parties stay at the gate. Other work stays." }

    private var removal: some View {
        Button("Remove passengers", action: remove)
            .accessibilityIdentifier("plan.party.\(party.key).remove")
            .consoleHelp(Self.removeHelp)
    }

    private func remove() {
        let key = party.key
        report(store.editVoyage(from: review.draft) { draft in try draft.update(key) { $0.cabin = nil } }.refusal)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(PortPalette.warning).fixedSize(horizontal: false, vertical: true)
    }
}

/// A job's or party's state. On the leg in flight it says what the flight
/// really carries, with "On orders" kept only while orders fly it.
struct WorkTag: View {
    let status: VoyageReview.Status
    /// Nil unless the leg is in flight.
    let aboard: Bool?
    let orders: Bool

    var body: some View {
        if aboard == false {
            HStack(spacing: 4) {
                Text("NOT ABOARD")
                    .font(.system(size: 10, weight: .bold, design: .monospaced)).tracking(0.6)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .foregroundStyle(PortPalette.warning)
                    .overlay(Capsule().stroke(PortPalette.warning.opacity(0.55)))
                    .accessibilityLabel("Not aboard")
                if orders { VoyageStatusTag(status: status) }
            }
        } else if aboard == true {
            HStack(spacing: 4) {
                Text("ABOARD")
                    .font(.system(size: 10, weight: .bold, design: .monospaced)).tracking(0.6)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .foregroundStyle(PortPalette.good)
                    .overlay(Capsule().stroke(PortPalette.good.opacity(0.55)))
                    .accessibilityLabel("Aboard")
                if orders { VoyageStatusTag(status: status) }
            }
        } else {
            VoyageStatusTag(status: status)
        }
    }
}

/// The lead passenger's portrait; a second party's lead behind it.
struct PartyFaces: View {
    let cabin: CabinReservation

    var body: some View {
        let side = ManifestIcon.side
        ZStack(alignment: .topLeading) {
            if cabin.parties.count > 1, let second = cabin.parties.dropFirst().first {
                PartyPortrait(party: second, side: side - 6).offset(x: 8, y: 8).opacity(0.75)
            }
            if let lead = cabin.parties.first {
                PartyPortrait(party: lead, side: side - (cabin.parties.count > 1 ? 6 : 0))
            } else {
                Image(systemName: "person.2.fill").frame(width: side, height: side)
            }
        }
        .frame(width: side, height: side, alignment: .topLeading)
        .padding(.trailing, cabin.parties.count > 1 ? 2 : 0)
        .accessibilityHidden(true)
    }
}

/// One stop's leg settings: burn, departure, reserve, spending, sale and
/// what orders do if terms change. Each change is saved at once, onto the
/// plan these controls showed, and the plan is checked again.
private struct StopSettings: View {
    let store: GameStore
    let review: VoyageReview
    let index: Int
    let report: (String?) -> Void

    private var draft: VoyageDraft { review.draft }
    private var stop: ItineraryStop { draft.stops[index] }
    private var id: String { "plan.stop.\(index + 1)" }
    private var catalog: GameCatalog { store.catalog }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            section("Leg to \(catalog.portName(stop.port))") {
                Selector("Burn", choices: BurnProfile.allCases, selection: binding(\.burn),
                         key: { "\(id).burn.\($0.rawValue)" }) { $0.rawValue.capitalized }
                    .accessibilityIdentifier("\(id).burn")
                departure
            }
            rule
            section(index > 0 ? "Work and goods" : "Goods") {
                if index > 0 { StopWorkMenu(store: store, review: review, index: index) }
                StopPurchases(store: store, review: review, index: index)
            }
            rule
            section("Limits") {
                ConsoleStepper("Fuel reserve", value: binding(\.fuelReserve), in: 0...10_000) { "\($0)" }
                    .accessibilityIdentifier("\(id).reserve")
                cap
            }
            rule
            section("On arrival") {
                StopSale(store: store, review: review, index: index, report: report)
            }
            rule
            StopResponse(store: store, review: review, index: index)
        }
        .padding(10)
        .instrumentWell(cut: 6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("\(id).settings")
    }

    private var rule: some View {
        Rectangle().fill(PortPalette.seam).frame(height: 1).accessibilityHidden(true)
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            InstrumentLabel(title, tone: PortPalette.keyLight).lineLimit(1).minimumScaleFactor(0.8)
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }

    /// The first leg: when to leave the berth. A timed departure set
    /// elsewhere stays listed so the menu always shows the saved choice.
    private var timings: [Int] {
        var tags = [0, 1, 2] + [1, 3, 7, 10, 14, 30].map { 100 + $0 }
        if case .at = draft.timing { tags.append(-1) }
        return tags
    }

    private func timingLabel(_ tag: Int) -> String {
        switch tag {
        case 0: "Now"
        case 1: "Next window"
        case 2: "Latest for job"
        case 101: "In 1 day"
        case 102...: "In \(tag - 100) days"
        default:
            if case .at(let time) = draft.timing { "At " + GameTimeText.stamp(time) } else { "Now" }
        }
    }

    @ViewBuilder private var departure: some View {
        if index == 0 {
            ConsoleMenu("Leave", selection: Binding(get: { choice(draft.timing) }, set: { timing($0) }),
                        choices: timings, showsTitle: true) { timingLabel($0) }
                .accessibilityIdentifier("\(id).timing")
            if stop.waitSeconds > 0 {
                HStack(spacing: 8) {
                    Text("Then waits \(GameTimeText.interval(stop.waitSeconds)) more at \(catalog.portName(draft.origin))")
                        .font(.system(size: 12)).foregroundStyle(PortPalette.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button("Don’t wait") { edit { $0.waitSeconds = 0 } }
                        .planKey(height: 28)
                        .accessibilityIdentifier("\(id).wait.clear")
                        .help("Leave as soon as the departure rule allows, without the extra wait.")
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("\(id).wait")
            }
        } else {
            // The exact wait is shown, never rounded to whole days: a party's
            // shift may need part of one.
            let day = CoreLoopCommandHandler.gameDaySeconds
            let standard = [0, 1, 2, 3, 5, 7, 14, 30].map { Int64($0) * day }
            let waits = standard.contains(stop.waitSeconds) ? standard : standard + [stop.waitSeconds]
            ConsoleMenu("Wait after arriving", selection: Binding(
                get: { stop.waitSeconds },
                set: { seconds in edit { $0.waitSeconds = seconds } }), choices: waits, showsTitle: true) { seconds in
                standard.contains(seconds) ? (seconds == 0 ? "No wait" : seconds == day ? "1 day" : "\(seconds / day) days")
                    : GameTimeText.interval(seconds)
            }
            .accessibilityIdentifier("\(id).wait")
            VStack(alignment: .leading, spacing: 4) {
                InstrumentLabel("Then leave").accessibilityHidden(true)
                Selector("Then leave", choices: [StopDeparture?.none, .some(.window), .some(.latest)], selection: Binding(
                    get: { stop.departure }, set: { value in if value != stop.departure { edit { $0.departure = value } } }),
                         key: { "\(id).departure.\($0?.rawValue ?? "once")" }) { rule in
                    switch rule {
                    case nil: "At once"
                    case .window?: "Next window"
                    case .latest?: "Latest for job"
                    }
                }
                .accessibilityIdentifier("\(id).departure")
            }
        }
    }

    private var cap: some View {
        let quoted = review.quote.stops[safe: index]?.limits?.spend ?? 0
        return VStack(alignment: .leading, spacing: 2) {
            Toggle(isOn: Binding(
                get: { stop.maximumSpend != nil },
                set: { on in edit { $0.maximumSpend = on ? quoted : nil } })) {
                Text("Cap goods + fuel").font(.system(size: 14, weight: .semibold))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.console)
            if stop.maximumSpend == nil {
                Text("Follows the quote · \(quoted.credits)").font(.system(size: 12)).foregroundStyle(PortPalette.secondaryInk)
                    .padding(.leading, 5)
            }
            if let cap = stop.maximumSpend {
                ConsoleStepper("Spend at most", value: Binding(get: { cap }, set: { value in edit { $0.maximumSpend = max(0, value) } }),
                               in: 0...10_000_000, step: 25) { $0.credits }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("\(id).cap")
    }

    private func choice(_ timing: VoyageDraft.Timing) -> Int {
        switch timing {
        case .now: 0
        case .window: 1
        case .latest: 2
        case .at: -1
        }
    }

    private func timing(_ tag: Int) {
        let next: VoyageDraft.Timing = switch tag {
        case 1: .window
        case 2: .latest
        case 101...: .at(store.state.currentTime.addingDays(tag - 100))
        case -1: draft.timing
        default: .now
        }
        report(store.editVoyage(from: draft) { try $0.setTiming(next) }.refusal)
    }

    /// Re-choosing the lit segment saves nothing, as a stock picker did.
    private func binding<Value: Equatable>(_ path: WritableKeyPath<ItineraryStop, Value>) -> Binding<Value> {
        Binding(get: { stop[keyPath: path] }, set: { value in
            if value != stop[keyPath: path] { edit { $0[keyPath: path] = value } }
        })
    }

    /// Saved only onto the plan these controls showed.
    private func edit(_ change: @escaping (inout ItineraryStop) -> Void) {
        let key = stop.key
        report(store.editVoyage(from: draft) { try $0.update(key, change) }.refusal)
    }
}

/// What a stop says about its deadlines and its leg in flight, taken from
/// the quote, the bookings and the flight itself; nothing read back out of
/// text. A due date or a passenger connection is owed: missing it loses the
/// pay, so it reads late. A bonus window is optional: missing it only
/// forgoes that bonus. Freight bonuses are tiers, never added together:
/// the priority bonus by its cutoff, else the early bonus by its own.
enum StopCopy {
    struct Window: Equatable {
        enum Kind: Equatable {
            case owed
            case bonus
            /// A lower bonus that pays only if the higher one slips.
            case fallback
        }
        let label: String
        let margin: Int64?
        let kind: Kind
        /// The cutoff the margin is measured to, for an exact date beside it.
        var cutoff: GameTime? = nil
    }

    enum Tone: Equatable {
        case good, cutoff, late, quiet, plain
        var color: Color {
            switch self {
            case .plain: PortPalette.ink
            case .good: PortPalette.good
            case .cutoff: PortPalette.brass
            case .late: PortPalette.warning
            case .quiet: PortPalette.secondaryInk
            }
        }
    }

    struct Reading: Equatable {
        let text: String
        let tone: Tone
    }

    /// A margin in signed days and hours. Cutoffs are inclusive, so one
    /// met on the dot still pays.
    static func reading(_ margin: Int64?, _ kind: Window.Kind) -> Reading? {
        guard let margin else { return nil }
        let value = DeliveryMargin(seconds: margin)
        switch kind {
        case .owed:
            return Reading(text: value.label, tone: margin < 0 ? .late : margin == 0 ? .cutoff : .good)
        case .bonus, .fallback:
            if margin < 0 { return Reading(text: "missed by " + GameTimeText.interval(abs(margin)), tone: .quiet) }
            return Reading(text: value.label, tone: kind == .fallback ? .quiet : margin == 0 ? .cutoff : .good)
        }
    }

    enum Tier: Equatable { case priority, early, base, unpaid }

    /// The tier the engine's own terms pay at this landing.
    static func tier(_ offer: FreightOffer, at eta: GameTime?) -> Tier {
        guard let eta, let terms = offer.terms(at: eta) else { return .unpaid }
        if terms.cutoff == offer.priorityBy { return .priority }
        return terms.cutoff == offer.earlyBy ? .early : .base
    }

    /// The quoted payment and, where it is exactly base plus one bonus,
    /// which one.
    static func freightPays(_ item: ItineraryQuote.Commitment) -> String {
        let lane = item.offer.lane
        let base = lane.payment
        if item.payment == base { return "pays \(item.payment.credits)" }
        let tier = tier(item.offer, at: item.eta)
        let bonus = tier == .priority ? lane.priorityBonus : tier == .early ? lane.earlyBonus : 0
        if bonus > 0, item.payment == base + bonus {
            return "pays \(item.payment.credits) · base \(base.credits) + \(tier == .priority ? "priority" : "early") \(bonus.credits)"
        }
        return "pays \(item.payment.credits) at this ETA · base \(base.credits)"
    }

    static func freightWindows(_ item: ItineraryQuote.Commitment) -> [Window] {
        freightWindows(item.offer, eta: item.eta, due: item.dueMargin, early: item.earlyMargin, priority: item.priorityMargin)
    }

    /// The same windows for a landing at `eta`, margins measured to it.
    static func freightWindows(_ offer: FreightOffer, eta: GameTime?) -> [Window] {
        func margin(_ cutoff: GameTime) -> Int64? { eta.map { cutoff.elapsedSeconds - $0.elapsedSeconds } }
        return freightWindows(offer, eta: eta, due: margin(offer.dueAt), early: margin(offer.earlyBy), priority: margin(offer.priorityBy))
    }

    /// An early window shows only where it is its own tier: customer lanes
    /// share the priority cutoff, so their early bonus never pays apart.
    private static func freightWindows(_ offer: FreightOffer, eta: GameTime?, due: Int64?, early: Int64?, priority: Int64?) -> [Window] {
        let lane = offer.lane
        var windows = [Window(label: "Freight due", margin: due, kind: .owed, cutoff: offer.dueAt)]
        if lane.priorityBonus > 0 {
            windows.append(Window(label: "Freight priority bonus \(lane.priorityBonus.credits)", margin: priority, kind: .bonus,
                                  cutoff: offer.priorityBy))
        }
        if lane.earlyBonus > 0, offer.earlyBy > offer.priorityBy {
            windows.append(tier(offer, at: eta) == .priority
                ? Window(label: "Freight early bonus \(lane.earlyBonus.credits) if priority slips", margin: early, kind: .fallback,
                         cutoff: offer.earlyBy)
                : Window(label: "Freight early bonus \(lane.earlyBonus.credits)", margin: early, kind: .bonus, cutoff: offer.earlyBy))
        }
        return windows
    }

    /// What the party pays on landing. Under their own line the base fare
    /// is already shown.
    static func passengerPays(_ cabin: CabinReservation, at arrival: GameTime, underParty: Bool) -> String {
        let payout = cabin.payout(at: arrival)
        if payout == cabin.fare { return underParty ? "pays \(payout.credits)" : "pays \(payout.credits) · base fares" }
        if cabin.bonus > 0, payout == cabin.fare + cabin.bonus {
            return underParty ? "pays \(payout.credits) · with early \(cabin.bonus.credits)"
                : "pays \(payout.credits) · fares \(cabin.fare.credits) + early \(cabin.bonus.credits)"
        }
        return "pays \(payout.credits) at this ETA" + (underParty ? "" : " · base \(cabin.fare.credits)")
    }

    static func passengerWindows(_ cabin: CabinReservation, at arrival: GameTime) -> [Window] {
        var windows = [Window(label: "Passenger connection", margin: cabin.dueAt.elapsedSeconds - arrival.elapsedSeconds, kind: .owed,
                              cutoff: cabin.dueAt)]
        if cabin.bonus > 0 {
            windows.append(Window(label: "Early bonus \(cabin.bonus.credits)",
                                  margin: cabin.priorityBy.elapsedSeconds - arrival.elapsedSeconds, kind: .bonus, cutoff: cabin.priorityBy))
        }
        return windows
    }

    // MARK: Flight details beside the rail

    /// A landing to measure cutoffs against: the engine's quote of the
    /// plan's leg to this port, or, failing that, a fuel-and-time preview
    /// of the same route, which is only conditional and says so. Never the
    /// dock clock.
    struct Landing: Equatable {
        let at: GameTime
        let quoted: Bool
        var label: String { (quoted ? "ETA " : "preview ETA ") + GameTimeText.day(at) }
    }

    /// A party's landing. A quoted leg or a preview counts only if it
    /// leaves while the whole party can still board, as the booking
    /// itself requires.
    static func landing(_ leg: PlanLeg?, preview: TransferQuote?, for cabin: CabinReservation) -> Landing? {
        landing(leg, preview: preview, from: cabin.origin, to: cabin.destination) { boards(cabin, at: $0) }
    }

    /// The booking's own boarding window: open, and every party ready and
    /// not yet past boarding.
    static func boards(_ cabin: CabinReservation, at departure: GameTime) -> Bool {
        cabin.postedAt <= departure && departure <= cabin.closesAt && cabin.parties.allSatisfy { $0.canBoard(at: departure) }
    }

    /// The engine projected this stop's landing and the leg flies as
    /// quoted, the same rule as PlanLeg.flies: a sale floor alone doesn't
    /// ground it, since by hand nothing is sold; a flag or a hold on
    /// limits does.
    static func priced(_ stop: ItineraryQuote.Stop?) -> Bool {
        guard let stop, stop.projection != nil else { return false }
        return stop.onlySaleFloorFails || (stop.issue == nil && !stop.waitsOnLimits)
    }

    static func landing(_ leg: PlanLeg?, preview: TransferQuote?, from origin: StationID, to port: StationID,
                        boards: (GameTime) -> Bool) -> Landing? {
        if let leg, leg.port == port, let at = leg.arrival {
            // The plan's own leg decides: one the party can't board times
            // nothing, and no preview stands in for it.
            return leg.departure.map(boards) == true ? Landing(at: at, quoted: true) : nil
        }
        guard let preview, preview.withinTank, preview.origin.rawValue == origin.rawValue,
              preview.destination.rawValue == port.rawValue,
              boards(GameTime(elapsedSeconds: preview.departureElapsedSeconds)) else { return nil }
        return Landing(at: GameTime(elapsedSeconds: preview.arrivalElapsedSeconds), quoted: false)
    }

    /// Fares the engine priced for this party's landing: only a quoted leg
    /// to their own port that flies as quoted. A flagged or held stop keeps
    /// its planned landing but is paid nothing as authored, so it shows none.
    static func quotedFares(_ leg: PlanLeg?, landing: Landing?) -> Int? {
        guard let leg, landing?.quoted == true, leg.flies else { return nil }
        return leg.fares
    }

    /// What a leg's projected net may claim. Only a leg that flies as
    /// quoted has one. The engine's net counts the cargo it would sell at
    /// the bids it forecasts at arrival, after any signed work is delivered.
    /// Flown by hand nothing sells unless the captain sells it, so that net
    /// is an estimate on the sale. A sale under the stop's floor can't be
    /// authorized at all, so that leg claims no net or rate.
    enum LegNet: Equatable {
        /// Scheduled pay only: job, signed freight and fares.
        case scheduled(net: Int, rate: Double?)
        /// Counts `spot` cr of cargo sold at the arrival forecast.
        case ifSold(net: Int, rate: Double?, spot: Int)
        /// The projected sale misses the stop's minimum.
        case belowFloor

        var net: Int? {
            switch self {
            case .scheduled(let net, _), .ifSold(let net, _, _): net
            case .belowFloor: nil
            }
        }

        /// The net's own label, without its rate.
        var title: String {
            switch self {
            case .scheduled, .belowFloor: "Leg net"
            case .ifSold: "Est. leg net if sold"
            }
        }

        /// The per-day rate, only beside a net the leg may claim.
        var rate: Double? {
            switch self {
            case .scheduled(_, let rate), .ifSold(_, let rate, _): rate
            case .belowFloor: nil
            }
        }

        var line: Line {
            switch self {
            case .scheduled(let net, _):
                Line(label: title + (rate.map { " · " + $0.rateText } ?? ""), value: net.netText, tone: net > 0 ? .good : net < 0 ? .late : .plain)
            case .ifSold(let net, _, _):
                Line(label: title + (rate.map { " · " + $0.rateText } ?? ""), value: net.netText, tone: net < 0 ? .late : .quiet)
            case .belowFloor:
                Line(label: title, value: "needs review", tone: .late)
            }
        }

        /// One short reading where space is tight.
        var short: String {
            switch self {
            case .scheduled(let net, _): "\(net.netText) leg net"
            case .ifSold(let net, _, _): "\(net.netText) est. if sold"
            case .belowFloor: "Sale below floor · review"
            }
        }

        /// A narrow burn card's two lines: the figure, and under it what
        /// it is. Only scheduled pay reads as a plain net with its rate.
        var card: Line {
            switch self {
            case .scheduled: Line(label: rate?.rateText ?? "leg net", value: line.value, tone: line.tone)
            case .ifSold: Line(label: "est. if sold", value: line.value, tone: line.tone)
            case .belowFloor: Line(label: "Sale below floor", value: line.value, tone: .late)
            }
        }

        var note: String? {
            switch self {
            case .scheduled: nil
            case .ifSold(_, _, let spot):
                "Counts an estimated \(spot.credits) for spare cargo sold at arrival, after any delivery. Approved orders sell it only if bids meet your floor. With a retry set, they try again daily until the retry ends. Flown by hand, nothing sells unless you sell it."
            case .belowFloor:
                "The sale forecast at arrival, after any delivery, misses this stop’s floor, so the leg’s net isn’t shown. Flown by hand, nothing is sold. Review the stop’s floor."
            }
        }
    }

    /// The Flight readout's money on arrival, read through the leg's
    /// LegNet so it claims what the Cabin and job cards claim. Job, signed
    /// freight and fares count only on a leg that flies as quoted. The
    /// engine's cash on arrival includes its projected sale, so the wallet
    /// reads with nothing sold, and the sale only beside it as an estimate;
    /// under the floor the sale adds nothing at all. Read for a plan's
    /// first leg: a later stop's cash also holds earlier stops' sales.
    struct ArrivalMoney: Equatable {
        let net: LegNet?
        /// The projected spot sale, labelled for what it is.
        let sale: Line?
        let wallet: [Line]
        /// The engine projected this leg, but it can't fly as quoted, so
        /// none of its pay is counted.
        let unquoted: Bool

        /// Job, signed freight and fares are paid as quoted.
        var paysScheduled: Bool { net != nil }

        static let unquotedNote = "This leg can’t fly as quoted, so its arrival pay and net aren’t counted."
    }

    static func arrivalMoney(_ leg: PlanLeg) -> ArrivalMoney {
        guard let net = legNet(leg) else {
            return ArrivalMoney(net: nil, sale: nil, wallet: [], unquoted: leg.net != nil)
        }
        // The engine's wallet less its own projected sale: nothing repriced.
        func unsold(_ label: String) -> [Line] {
            leg.cash.map { [Line(label: label, value: ($0 - leg.spot).credits, tone: .plain)] } ?? []
        }
        switch net {
        case .scheduled:
            return ArrivalMoney(net: net, sale: nil, wallet: unsold("Cash on arrival"), unquoted: false)
        case .ifSold(_, _, let spot):
            let sold = leg.cash.map { [Line(label: "Est. cash if sold", value: $0.credits, tone: .quiet)] } ?? []
            return ArrivalMoney(net: net, sale: Line(label: "Est. sale at arrival", value: spot.credits, tone: .quiet),
                                wallet: unsold("Cash on arrival · nothing sold") + sold, unquoted: false)
        case .belowFloor:
            return ArrivalMoney(net: net, sale: Line(label: "Forecast sale at arrival · misses floor", value: leg.spot.credits, tone: .late),
                                wallet: unsold("Cash on arrival · nothing sold"), unquoted: false)
        }
    }

    static func legNet(_ leg: PlanLeg?) -> LegNet? {
        guard let leg, leg.flies, let net = leg.net else { return nil }
        if leg.floorShort { return .belowFloor }
        return leg.spot > 0 ? .ifSold(net: net, rate: leg.ratePerDay, spot: leg.spot) : .scheduled(net: net, rate: leg.ratePerDay)
    }

    struct Line: Equatable {
        let label: String
        let value: String
        let tone: Tone
    }

    /// The party's bonus window and connection at a landing, from the same
    /// windows the rail shows; with no landing, only their exact deadlines.
    static func passengerLines(_ cabin: CabinReservation, landing: Landing?) -> (bonus: Line?, connection: Line) {
        guard let landing else {
            return (cabin.bonus > 0 ? Line(label: "Early bonus \(cabin.bonus.credits)", value: "by " + GameTimeText.deadline(cabin.priorityBy),
                                           tone: .plain) : nil,
                    Line(label: "Passenger connection", value: "by " + GameTimeText.deadline(cabin.dueAt), tone: .plain))
        }
        let windows = passengerWindows(cabin, at: landing.at)
        func line(_ window: Window, _ label: String) -> Line {
            let read = reading(window.margin, window.kind)
            return Line(label: label, value: read?.text ?? "—", tone: read?.tone ?? .quiet)
        }
        let bonus = windows.dropFirst().first.map {
            line($0, $0.label + " · " + GameTimeText.day(cabin.priorityBy) + (landing.quoted ? "" : " · preview"))
        }
        return (bonus, line(windows[0], "Passenger connection · " + landing.label))
    }

    /// A job's bonus windows at a landing, or with none their terms alone.
    /// Its due date is shown on its own line by the caller.
    static func bonusWindows(_ offer: FreightOffer, eta: GameTime?) -> [Window] {
        Array(freightWindows(offer, eta: eta).dropFirst())
    }

    // MARK: The leg in flight

    /// The flight carries this job signed: as its own contract, or as
    /// through freight consigned to this ship. Goods bought for a job
    /// don't count.
    static func signed(_ offer: FreightOffer, on flight: ActiveJourney, _ consignments: [Consignment]) -> Bool {
        flight.manifest.contract?.id == offer.id || consignments.contains { $0.ship == flight.ship && $0.offer.id == offer.id }
    }

    /// Every party in this booking is on the flight's passenger manifest.
    static func boarded(_ cabin: CabinReservation, on flight: ActiveJourney) -> Bool {
        guard let booked = flight.manifest.passengers?.booking.partyIDs, !cabin.partyIDs.isEmpty else { return false }
        return cabin.partyIDs.isSubset(of: booked)
    }

    /// `signed` is nil unless the leg is in flight.
    static func jobDetail(_ offer: FreightOffer, blocked: Bool, signed: Bool?, _ catalog: GameCatalog) -> String {
        let origin = catalog.portName(offer.origin)
        if blocked { return offer.lane.name + " · was posted at \(origin) · can’t be signed as planned" }
        switch signed {
        case true?: return offer.lane.name + " · signed at \(origin)"
        case false?: return offer.lane.name + " · not signed on this flight"
        case nil: return offer.lane.name + " · signs at \(origin) when its leg departs"
        }
    }

    /// `boarded` is nil unless the leg is in flight.
    static func partyDetail(_ cabin: CabinReservation, blocked: Bool, boarded: Bool?, leavesHere: Bool,
                            _ catalog: GameCatalog) -> String {
        let origin = catalog.portName(cabin.origin)
        let boarding: String = switch (blocked, boarded) {
        case (true, _): "Was to board at \(origin)"
        case (false, true?): "Boarded at \(origin)"
        case (false, false?): "Didn’t board at \(origin)"
        case (false, nil): "Boards at \(origin) by \(GameTimeText.stamp(cabin.closesAt))"
        }
        return boarding + (leavesHere ? "" : " · leaves at \(catalog.portName(cabin.destination))") + " · \(cabin.baggageLabel)"
    }

    /// The leg as flown: its actual burn, when it left, and where it is
    /// really bound when that isn't the planned port.
    static func flown(_ flight: ActiveJourney, planned port: StationID, _ catalog: GameCatalog) -> [String] {
        [flight.burnProfile.rawValue.capitalized, "left \(catalog.portName(flight.origin)) " + GameTimeText.stamp(flight.departedAt)]
            + (flight.destination == port ? [] : ["bound for \(catalog.portName(flight.destination)) instead"])
    }

    /// In the air there is no berth to quote the plan from.
    static let unquotedInFlight = "In flight · no quote until the ship berths."

    /// The plan's first leg is in the air, so the quote opens on "plan from
    /// the current berth" and skips every stop. Not a fault of this stop:
    /// it reads as a quiet note, not a warning.
    static func unquotedInFlight(_ review: VoyageReview, index: Int, flight: ActiveJourney?) -> Bool {
        guard let flight, review.locked >= 1, flight.ship == review.draft.ship, flight.origin == review.draft.origin,
              review.quote.stops.first?.issue?.reason == .wrongStation else { return false }
        return review.quote.stops[safe: index]?.issue != nil
    }

    /// A buy planned for a leg that has already left: closed whether it
    /// bought all, some or none of it.
    static func pastBuy(from port: String) -> String {
        "planned for leaving \(port) · the leg has left, so this buy is closed"
    }
}
