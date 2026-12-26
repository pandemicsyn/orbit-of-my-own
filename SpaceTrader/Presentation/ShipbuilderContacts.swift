import GameContent
import GameCore
import SwiftUI

// MARK: - Reading the standing

/// Presentation terms for one maker. Every count, port and unlock comes
/// from `GameState.builderStanding(for:in:)`; nothing here decides a
/// threshold, a price or who sells what.
extension BuilderStanding {
    var portrait: String { "character.contact." + contact.key }

    /// The allocation the next rung is waiting on.
    var nextWork: BuilderWork? {
        next?.commission.flatMap { id in work.first { $0.commission == id } }
    }

    /// The private work open now.
    var openWork: BuilderWork? {
        commission.flatMap { id in work.first { $0.commission == id } }
    }

    /// Loads delivered of the allocation in view: the next rung's or, at
    /// the top, the standing account's. Nil before the introduction.
    var meter: (done: Int, of: Int)? {
        if let work = nextWork { return (work.completed, work.limit) }
        guard rung != nil, next == nil, let work = openWork ?? work.last else { return nil }
        return (work.completed, work.limit)
    }

    /// One line in game terms: "2 loads → Known", "Meet · …", "Top rung · 18 loads open".
    var headline: String {
        guard rung != nil else { return "Not yet met" }
        if let next, let left = next.remaining {
            return left == 0 ? "\(next.title) letter due" : "\(StandingTerms.loads(left)) → \(next.title)"
        }
        return remaining > 0 ? "Top rung · \(StandingTerms.loads(remaining)) open" : "Top rung · account filled"
    }

    /// Everything a captain asks before reading the detail, for VoiceOver.
    var spoken: String {
        let standing = rung == nil ? "Not yet introduced" : "\(title). \(headline)"
        return "\(contact.name), \(contact.role), \(builder.rawValue). \(standing). \(StandingTerms.loads(completedWork)) delivered."
    }
}

enum StandingTerms {
    static func loads(_ count: Int) -> String { count == 1 ? "1 load" : "\(count) loads" }

    /// Short chip text for a career rate.
    static func chip(_ privilege: BuilderPrivilege) -> String {
        switch privilege {
        case .mailRate: "+\(privilege.percent)% mail pay"
        case .partsRate: "−\(privilege.percent)% parts"
        case .hullRate: "−\(privilege.percent)% new Meridian"
        }
    }
}

/// What a captain can do about one lane of a builder's open work, right
/// now. Reviewing opens Jobs and plotting opens Flight on a draft; neither
/// signs, buys or departs.
enum BuilderLaneAccess: Equatable {
    /// Signed and aboard for this destination.
    case underWay(StationID)
    /// Quoted on this board. Review in Jobs.
    case quoted([String])
    /// Posted on this board, but the freight desk can't plan it for this
    /// ship now: no launch window meets the deadline, or fuel, cash or
    /// stock rule it out.
    case posted([String])
    /// At the pickup with a ship, but no offer is posted now.
    case unposted
    /// Docked elsewhere with a ship that can carry it.
    case plot(StationID)
    /// Docked, but this ship can never carry the load.
    case unfit(String)
    /// No ship at a berth: in flight, aboard a Starliner, on a shift or on foot.
    case readOnly(String)

    @MainActor
    static func of(_ lane: FreightLane, commission: CaptainCommission, state: GameState, catalog: GameCatalog,
                   dock: Dock?, quoted: [JobPreview]) -> Self {
        if let signed = state.activeJourney?.manifest.contract, signed.commission == commission, signed.lane.id == lane.id {
            return .underWay(signed.destination)
        }
        if let reason = BuilderLaneAccess.away(state: state, catalog: catalog, dock: dock) { return .readOnly(reason) }
        guard let dock else { return .readOnly("Board a ship to review or plot.") }
        if !catalog.canHaul(lane, on: dock.ship) {
            return .unfit("\(dock.ship.displayName) can’t carry \(lane.quantity) × \(catalog.good(lane.commodity)).")
        }
        if dock.port == lane.origin {
            let ids = quoted.filter { $0.offer.commission == commission && $0.offer.lane.id == lane.id }.map(\.id)
            if !ids.isEmpty { return .quoted(ids) }
            let posted = state.board.offers.filter {
                $0.commission == commission && $0.lane.id == lane.id && $0.origin == dock.port && $0.isOpen(at: state.currentTime)
            }.map(\.id)
            return posted.isEmpty ? .unposted : .posted(posted)
        }
        return .plot(lane.origin)
    }

    /// Why the log can only be read. Nil at a berth with a ship.
    @MainActor
    static func away(state: GameState, catalog: GameCatalog, dock: Dock?) -> String? {
        if let flight = state.activeJourney {
            return "In flight to \(catalog.portName(flight.destination)). Review and plot when you dock."
        }
        if let passage = state.passage {
            return "Aboard a Starliner to \(catalog.portName(passage.ticket.destination)). Plot once you’re back with a ship."
        }
        if state.beltFlight != nil { return "On a belt shift. Plot once you’re back at a berth." }
        guard dock == nil else { return nil }
        if let port = state.player.currentStation {
            return "On foot at \(catalog.portName(port)). Board a ship to review or plot."
        }
        return "Board a ship to review or plot."
    }
}

/// Where a part is sold to this captain, from the same supplier list the
/// workshop checks: the builder's dealers, counters earned through
/// standing, and earned counters the builder's network has suspended.
struct PartCounters: Equatable {
    let sold: Set<StationID>
    /// Sold only because the captain earned the counter.
    let earned: Set<StationID>
    /// Earned counters for this part that sell nothing today.
    let suspended: [StationID]

    init(_ part: ShipSystem, for hull: ShipHullDefinition, state: GameState, catalog: GameCatalog) {
        let sold = state.systemSuppliers(of: part, for: hull, catalog: catalog)
        self.sold = sold
        earned = sold.subtracting(catalog.suppliers(of: part, for: hull, on: state.currentTime))
        suspended = hull.systems.contains(part)
            ? (state.builderStanding(for: part.spec.builder, in: catalog)?.yards ?? [])
                .filter { !$0.parts.contains(part) && !sold.contains($0.station) }.map(\.station)
            : []
    }
}

/// Who a career rate came from: the license carries it from the first
/// day; otherwise the builder whose standing granted it.
enum CareerRateSource {
    static func of(_ privilege: BuilderPrivilege, captain: CaptainRecord, state: GameState, catalog: GameCatalog) -> String {
        if captain.license.origin == privilege.origin { return "your license" }
        return state.builderStandings(in: catalog).first { $0.privileges.contains(privilege) }
            .map { "\($0.builder.rawValue) standing" } ?? "your standing"
    }
}

// MARK: - Desk

/// The log's Shipbuilders destination: who to talk to at each of the four
/// makers, where their work loads, what counts and how many loads stand
/// between the captain and the next benefit. Read-only until a key hands
/// off to Jobs or Flight.
struct ShipbuilderContacts: View {
    let store: GameStore
    let dock: Dock?
    let close: () -> Void
    @State private var chosen: String?
    /// Narrow windows list the makers and push one at a time.
    @State private var pushed = false

    private var state: GameState { store.state }
    private var catalog: GameCatalog { store.catalog }

    var body: some View {
        let standings = state.builderStandings(in: catalog)
        GeometryReader { proxy in
            let compact = proxy.size.width < 640
            let selected = standings.first { $0.id == (chosen ?? lead(standings)) } ?? standings.first
            ZStack(alignment: .bottomTrailing) {
                shortcuts(standings)
                Group {
                if standings.isEmpty {
                    WorkPane {
                        Text("No shipbuilders keep accounts with this license.")
                            .font(.callout).foregroundStyle(PortPalette.secondaryInk).padding(24)
                    }
                } else if compact {
                    if pushed, let selected {
                        VStack(spacing: 0) {
                            HStack {
                                BackKey(destination: "Shipbuilders", handlesEscape: false) { pushed = false }
                                    .accessibilityIdentifier("builders.back")
                                Spacer()
                            }
                            .padding(.horizontal, 12).padding(.vertical, 4)
                            DockRule()
                            WorkPane { detail(selected, compact: true).padding(14) }.id(selected.id)
                        }
                    } else {
                        WorkPane {
                            VStack(alignment: .leading, spacing: 10) {
                                InstrumentLabel("Shipbuilders · \(standings.count) yards", tone: PortPalette.keyLight)
                                ForEach(Array(standings.enumerated()), id: \.element.id) { index, standing in
                                    key(standing, index: index, selected: false, wide: true) { pushed = true }
                                }
                            }.padding(14)
                        }
                    }
                } else if let selected {
                    VStack(spacing: 0) {
                        strip(standings, selected: selected.id, width: proxy.size.width)
                        DockRule()
                        WorkPane {
                            detail(selected, compact: proxy.size.width < 700)
                                .frame(maxWidth: 1_020, alignment: .leading)
                                .padding(.horizontal, 24).padding(.vertical, 18)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .id(selected.id)
                    }
                }
                }
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            }
        }
        .selectionSound(chosen)
        // One container, so the log's own identifier lands here and never
        // replaces the identifiers inside.
        .accessibilityElement(children: .contain)
    }

    /// Open on the maker whose work loads here, then anyone with work
    /// open, then the first maker not yet met.
    private func lead(_ standings: [BuilderStanding]) -> String? {
        let here = state.player.currentStation
        return (standings.first { $0.commission != nil && here.map($0.ports.contains) == true }
            ?? standings.first { $0.commission != nil }
            ?? standings.first { $0.rung == nil }
            ?? standings.first)?.id
    }

    /// ⌥1–⌥9 pick a maker from any layout. Like a compact row, they always
    /// mark it opened; the wide layout ignores `pushed`, so a wide pick opens
    /// straight to that maker's detail if the window narrows, and Back
    /// returns to the compact list. Nothing here reads geometry, so a key
    /// equivalent registered before a resize still opens the maker after it.
    private func shortcuts(_ standings: [BuilderStanding]) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(standings.prefix(9).enumerated()), id: \.element.id) { index, standing in
                Button(standing.contact.name) {
                    chosen = standing.id
                    pushed = true
                }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .option)
            }
        }
        .frame(width: 0, height: 0).clipped().opacity(0)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityHidden(true)
    }

    private func strip(_ standings: [BuilderStanding], selected: String, width: CGFloat) -> some View {
        HStack(spacing: 8) {
            ForEach(Array(standings.enumerated()), id: \.element.id) { index, standing in
                key(standing, index: index, selected: standing.id == selected, wide: width >= 900) {
                    chosen = standing.id
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(PortPalette.deepSteel.opacity(0.55))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Shipbuilder contacts")
    }

    private func key(_ standing: BuilderStanding, index: Int, selected: Bool, wide: Bool,
                     action: @escaping () -> Void) -> some View {
        Button {
            chosen = standing.id
            action()
        } label: {
            BuilderContactKey(standing: standing, selected: selected, wide: wide)
        }
        .buttonStyle(.console)
        .accessibilityLabel(standing.spoken)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
        .accessibilityIdentifier("builders.contact." + standing.contact.key)
        .consoleHelp("\(standing.contact.name) · \(standing.builder.rawValue). \(standing.headline)." + (index < 9 ? " · ⌥\(index + 1)" : ""))
    }

    private func detail(_ standing: BuilderStanding, compact: Bool) -> some View {
        BuilderContactDetail(store: store, standing: standing, dock: dock, compact: compact, close: close)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("builders.detail." + standing.contact.key)
    }
}

/// One maker on the selection strip: face, name, standing and the one
/// number that matters next.
private struct BuilderContactKey: View {
    let standing: BuilderStanding
    let selected: Bool
    let wide: Bool

    var body: some View {
        let tone = standing.builder.livery
        HStack(alignment: .top, spacing: 9) {
            BuilderFace(standing: standing, side: wide ? 64 : 50)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    BuilderMark(builder: standing.builder).frame(width: 15, height: 10)
                    Text(standing.builder.short.uppercased())
                        .font(.system(size: 10, weight: .bold, design: .monospaced)).tracking(0.6)
                        .foregroundStyle(tone)
                }
                Text(standing.contact.name).font(.system(size: wide ? 15 : 14, weight: .bold))
                    .foregroundStyle(selected ? PortPalette.keyLight : PortPalette.ink)
                RungPips(standing: standing)
                Text(standing.headline)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(standing.rung == nil ? PortPalette.secondaryInk : PortPalette.good)
            }
            .lineLimit(1).minimumScaleFactor(0.72)
            Spacer(minLength: 0)
        }
        .padding(8)
        .frame(maxWidth: .infinity, minHeight: wide ? 86 : 74, alignment: .topLeading)
        .background(selected ? PortPalette.selected.opacity(0.85) : PortPalette.instrument.opacity(0.8),
                    in: ClippedPlate(cut: 6))
        .overlay { ClippedPlate(cut: 6).stroke(selected ? PortPalette.brass : PortPalette.seam, lineWidth: selected ? 2 : 1) }
        .overlay(alignment: .top) {
            if selected { Rectangle().fill(tone).frame(height: 3).padding(.horizontal, 6) }
        }
        .contentShape(Rectangle())
    }
}

private struct BuilderFace: View {
    let standing: BuilderStanding
    let side: CGFloat

    var body: some View {
        Group {
            if let art = ContactArt.available(standing.portrait) {
                Image(art).resizable().interpolation(.high).scaledToFill()
                    .frame(width: side, height: side).clipped()
            } else {
                WireSeal(mark: .initials(standing.contact.name), tone: standing.builder.livery)
                    .scaleEffect(side / 66).frame(width: side, height: side)
            }
        }
        // A maker not yet met is a face seen across the yard.
        .saturation(standing.rung == nil ? 0.35 : 1)
        .overlay { Rectangle().stroke(standing.builder.livery.opacity(0.7)) }
        .accessibilityHidden(true)
    }
}

/// ● ● ○ for Introduced · Known · Trusted.
private struct RungPips: View {
    let standing: BuilderStanding

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<standing.rungs, id: \.self) { index in
                let held = standing.rung.map { index <= $0 } ?? false
                Capsule().fill(held ? standing.builder.livery : PortPalette.emptyMeter)
                    .frame(width: 11, height: 5)
            }
            Text(standing.rung == nil ? "—" : standing.title)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(PortPalette.secondaryInk)
        }
        .accessibilityHidden(true)
    }
}

extension Shipbuilder {
    /// The first word of the company, for tight labels.
    var short: String { rawValue.split(separator: " ").first.map(String.init) ?? rawValue }
}

// MARK: - Detail

private struct BuilderContactDetail: View {
    let store: GameStore
    let standing: BuilderStanding
    let dock: Dock?
    let compact: Bool
    let close: () -> Void

    private var state: GameState { store.state }
    private var catalog: GameCatalog { store.catalog }
    private var relation: BuilderRelationship? { catalog.registry?.relationship(standing.builder) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            identity
            NextBenefit(standing: standing, catalog: catalog)
            if compact {
                BuilderHulls(builder: standing.builder, state: state, catalog: catalog, compact: true)
            }
            ladder
            if let edition = relation?.edition, let job = catalog.registry?.commission(edition.commission) {
                evaluation(edition, job: job)
            }
            work
            counters
            record
        }
    }

    @State private var pendingPlate: ShipID?
    @State private var plateError: String?

    private func evaluation(_ edition: FactoryEdition, job: CommissionDefinition) -> some View {
        let yards = state.editionYards(edition, catalog: catalog)
        let invited = state.captain?.received(edition.invitation) == true
        let delivered = state.captain?.completed(job.id) == 1
        let plate = state.issuedPlate(edition)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(edition.title, systemImage: "seal.fill")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(standing.builder.livery)
                Spacer()
                InstrumentLabel(plate != nil ? "Issued" : delivered ? "Earned" : invited ? "Private trial" : "At Trusted")
            }
            if let plate {
                let name = state.player.ownedShips[plate.ship]?.displayName ?? "Traded"
                Text("\(name) · \(plate.registration) · system mount prepared")
                    .font(.callout.bold().monospacedDigit())
                Text("The factory stripes and plate stay with this registration, including on resale.")
            } else {
                Text("One paid evaluation at Trusted, separate from the 20 standing loads. Choose one \(standing.builder.short) hull for permanent racing stripes and a numbered plate. We cover outstanding system rigging. Parts and utility work cost the usual rate. Claim before the last factory closes.")
                if !yards.isEmpty {
                    Text("Conversion yards · " + yards.map { catalog.portName($0) }.joined(separator: " · "))
                        .font(.callout.weight(.semibold))
                } else {
                    Label("The last factory yard has closed. No new evaluations or conversions are available.", systemImage: "lock")
                        .foregroundStyle(PortPalette.warning)
                }
                if delivered {
                    candidates(edition, yards: yards)
                } else if invited, !yards.isEmpty ||
                            state.activeJourney?.manifest.contract?.commission == job.id {
                    let quoted = quotes(for: job)
                    ForEach(job.lanes) { lane in
                        BuilderLaneRow(store: store, lane: lane, standing: standing, dock: dock, close: close,
                                       quoted: quoted, compact: compact,
                                       access: .of(lane, commission: job.id, state: state, catalog: catalog, dock: dock, quoted: quoted))
                    }
                    if let reason = BuilderLaneAccess.away(state: state, catalog: catalog, dock: dock) {
                        Text(reason).foregroundStyle(PortPalette.brass)
                    }
                }
            }
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
        .padding(14)
        .background(PortPalette.instrument, in: ClippedPlate(cut: 8))
        .overlay { ClippedPlate(cut: 8).stroke(standing.builder.livery.opacity(0.55)) }
        .accessibilityIdentifier("builders.evaluation." + standing.id)
    }

    @ViewBuilder private func candidates(_ edition: FactoryEdition, yards: [StationID]) -> some View {
        let local = state.player.hangar.filter { ship in
            guard let here = state.player.currentStation, yards.contains(here) else { return false }
            return state.player.location(of: ship.id) == here && catalog.hulls[ship.hull]?.builder == edition.builder &&
                ship.record.edition == nil
        }
        if local.isEmpty && !yards.isEmpty {
            Text("Evaluation delivered. Visit a listed yard with your \(standing.builder.short) ship, boarded or parked there.")
                .foregroundStyle(PortPalette.good)
        }
        ForEach(local, id: \.id) { ship in
            if let model = catalog.hulls[ship.hull] {
                let saving = model.rigging(for: ship).system
                let confirming = pendingPlate == ship.id
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        ShipPortrait(finish: ShipFinish(model, ship: ship, previewEdition: edition), maxWidth: 240)
                            .frame(width: 96, height: 56)
                        VStack(alignment: .leading) {
                            Text("\(ship.displayName) · \(model.displayName)").bold()
                            Text(ship.registration).monospaced()
                            Text(saving > 0 ? "System rigging covered · \(saving.credits)" : "No rigging due · finish only, no refund")
                                .foregroundStyle(PortPalette.secondaryInk)
                        }
                    }
                    if confirming {
                        Text("Permanently assign \(edition.title) to \(ship.registration)? Selling it won’t restore your choice.")
                            .foregroundStyle(PortPalette.keyLight)
                        Button("Cancel") { pendingPlate = nil; plateError = nil }
                            .buttonStyle(StationKeyStyle(expand: false))
                    }
                    Button(confirming ? "Confirm conversion · 0 cr" : "Choose \(ship.displayName)") {
                        plateError = nil
                        if confirming {
                            if case .rejected(let error) = store.send(.convertEdition(edition, ship: ship.id)) {
                                plateError = error.message
                            }
                            pendingPlate = nil
                        } else {
                            pendingPlate = ship.id
                        }
                    }
                    .buttonStyle(StationKeyStyle(primary: confirming, expand: false))
                    .accessibilityIdentifier("builders.convert." + ship.id.rawValue)
                }
            }
        }
        if let plateError { Text(plateError).foregroundStyle(PortPalette.warning) }
    }

    // Who, where and how well they know you.
    private var identity: some View {
        HStack(alignment: .top, spacing: compact ? 12 : 18) {
            BuilderFace(standing: standing, side: compact ? 92 : 132)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) {
                    BuilderMark(builder: standing.builder).frame(width: 24, height: 16)
                    InstrumentLabel(standing.builder.rawValue, tone: standing.builder.livery)
                }
                Text(standing.contact.name).font(.system(size: compact ? 24 : 28, weight: .heavy).width(.condensed))
                    .accessibilityAddTraits(.isHeader)
                Text(standing.contact.role + " · " + catalog.portName(standing.contact.office))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(PortPalette.secondaryInk)
                    .accessibilityIdentifier("builders.office")
                HStack(spacing: 8) {
                    StandingChip(standing: standing)
                    if let since = standing.since {
                        Text("since " + LogDate.text(since, now: state.currentTime))
                            .font(.caption.monospacedDigit()).foregroundStyle(PortPalette.secondaryInk)
                    }
                }
                ForEach(standing.privileges, id: \.self) { privilege in
                    let licensed = standing.licensed.contains(privilege)
                    Label(StandingTerms.chip(privilege) + (licensed ? " · already on your license" : " · earned"),
                          systemImage: licensed ? "checkmark.seal" : "plus.diamond.fill")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(licensed ? PortPalette.secondaryInk : PortPalette.good)
                        .help(privilege.summary + (licensed ? ". Your license already pays it, so it never doubles." : "."))
                }
            }
            .lineLimit(2).minimumScaleFactor(0.8)
            Spacer(minLength: 0)
            if !compact {
                BuilderHulls(builder: standing.builder, state: state, catalog: catalog, compact: false)
            }
        }
    }

    // Introduced → Known → Trusted, and what each rung opened.
    @ViewBuilder private var ladder: some View {
        if let relation {
            VStack(alignment: .leading, spacing: 8) {
                InstrumentLabel("Standing", tone: PortPalette.keyLight)
                let layout = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                    : AnyLayout(HStackLayout(alignment: .top, spacing: 6))
                layout {
                    ForEach(Array(relation.rungs.enumerated()), id: \.offset) { index, rung in
                        RungCard(index: index, rung: rung, standing: standing, catalog: catalog)
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("builders.ladder")
        }
    }

    // The builder's private work, one row per lane. Not the whole Jobs board.
    @ViewBuilder private var work: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let id = standing.commission, let job = catalog.registry?.commission(id), let open = standing.openWork {
                HStack(alignment: .firstTextBaseline) {
                    InstrumentLabel("Work for \(standing.contact.name)", tone: PortPalette.keyLight)
                    Spacer(minLength: 6)
                    Text("\(open.completed) of \(open.limit) delivered · \(StandingTerms.loads(standing.remaining)) left")
                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                        .foregroundStyle(PortPalette.secondaryInk)
                }
                let quoted = quotes(for: job)
                ForEach(job.lanes) { lane in
                    BuilderLaneRow(store: store, lane: lane, standing: standing, dock: dock, close: close,
                                   quoted: quoted, compact: compact,
                                   access: .of(lane, commission: id, state: state, catalog: catalog, dock: dock, quoted: quoted))
                }
                if let reason = BuilderLaneAccess.away(state: state, catalog: catalog, dock: dock) {
                    Label(reason, systemImage: "lock")
                        .font(.callout.weight(.semibold)).foregroundStyle(PortPalette.brass)
                        .accessibilityIdentifier("builders.readonly")
                }
                Text("Each delivered load counts once toward \(standing.contact.name)’s allocation. Offers depend on stock and a reachable deadline. Public jobs keep their place on the board.")
                    .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            } else if standing.rung == nil {
                // The next-benefit card already says how to meet them and what it opens.
                EmptyView()
            } else {
                InstrumentLabel("Work for \(standing.contact.name)", tone: PortPalette.keyLight)
                Text(standing.next == nil ? "The standing account is filled. Every rung is earned."
                                          : "\(standing.next?.title ?? "The next rung") opens with \(standing.contact.name)’s next letter.")
                    .font(.callout).foregroundStyle(PortPalette.secondaryInk)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("builders.work")
    }

    /// Offers for this builder on the local board, priced by the freight
    /// desk with the ship at this berth. Empty away from a berth.
    private func quotes(for job: CommissionDefinition) -> [JobPreview] {
        guard let dock, state.board.offers.contains(where: { $0.commission == job.id }) else { return [] }
        let local = job.lanes.filter { $0.origin == dock.port }.map(\.destination)
        return dock.desk.jobs(to: local).filter { $0.offer.commission == job.id }
    }

    // Counters this captain has earned beyond the builder's own dealers.
    @ViewBuilder private var counters: some View {
        if !standing.yards.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                InstrumentLabel("Your parts counters", tone: PortPalette.keyLight)
                ForEach(standing.yards) { yard in
                    HStack(spacing: 9) {
                        WorldBadge(port: yard.station, catalog: catalog, size: 26)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(catalog.portName(yard.station)).font(.system(size: 14, weight: .semibold))
                            Text(yard.suspended ? "Suspended · \(standing.builder.short) no longer supplies this yard"
                                                : yard.parts.map(\.spec.name).joined(separator: " · ") + " · fits \(standing.builder.short) hulls")
                                .font(.caption).foregroundStyle(yard.suspended ? PortPalette.warning : PortPalette.secondaryInk)
                        }
                        Spacer(minLength: 4)
                        InstrumentLabel(yard.suspended ? "Suspended" : "Open", tone: yard.suspended ? PortPalette.warning : PortPalette.good)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("builders.yard." + yard.station.rawValue)
                }
            }
        }
    }

    // Lifetime record with this builder.
    private var record: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                InstrumentLabel("Completed for \(standing.builder.short)", tone: PortPalette.keyLight)
                Spacer()
                Text(StandingTerms.loads(standing.completedWork))
                    .font(.system(size: 15, weight: .bold, design: .monospaced))
                    .accessibilityIdentifier("builders.completed")
            }
            ForEach(standing.work.filter { $0.completed > 0 }) { item in
                AccountLine(item.lanes.first?.name ?? item.title, "\(item.completed) / \(item.limit)")
            }
            if standing.completedWork == 0 {
                Text("No loads delivered for \(standing.contact.name) yet.")
                    .font(.caption).foregroundStyle(PortPalette.secondaryInk)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

private struct StandingChip: View {
    let standing: BuilderStanding

    var body: some View {
        let met = standing.rung != nil
        Text((met ? standing.title : "Not yet introduced").uppercased())
            .font(.system(size: 11, weight: .heavy, design: .monospaced)).tracking(0.8)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .foregroundStyle(met ? PortPalette.actionInk : PortPalette.secondaryInk)
            .background(met ? standing.builder.livery : PortPalette.keyBase, in: ClippedPlate(cut: 4))
            .accessibilityIdentifier("builders.standing")
    }
}

/// The hero number: loads to go, the meter and exactly what it unlocks.
private struct NextBenefit: View {
    let standing: BuilderStanding
    let catalog: GameCatalog

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let next = standing.next {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    if next.remaining == 0 {
                        Image(systemName: "envelope.badge").font(.system(size: 30, weight: .bold))
                            .foregroundStyle(standing.builder.livery)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(next.title) · letter due").font(.system(size: 18, weight: .bold))
                            Text("The allocation is delivered. \(standing.contact.name)’s next letter opens this rung.")
                                .font(.callout).foregroundStyle(PortPalette.secondaryInk)
                        }
                    } else if let left = next.remaining {
                        Text("\(left)").font(.system(size: 40, weight: .heavy, design: .monospaced))
                            .foregroundStyle(standing.builder.livery)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(left == 1 ? "load to \(next.title)" : "loads to \(next.title)")
                                .font(.system(size: 18, weight: .bold))
                            Text(next.requirement).font(.callout).foregroundStyle(PortPalette.secondaryInk)
                        }
                    } else {
                        Image(systemName: "person.badge.plus").font(.system(size: 30, weight: .bold))
                            .foregroundStyle(standing.builder.livery)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Meet \(standing.contact.name)").font(.system(size: 18, weight: .bold))
                            Text(next.requirement).font(.callout).foregroundStyle(PortPalette.secondaryInk)
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                if let meter = standing.meter {
                    ResourceGauge(value: meter.done, capacity: meter.of, color: standing.builder.livery)
                        .frame(height: 6)
                    Text("\(meter.done) of \(meter.of) delivered")
                        .font(.caption.monospacedDigit()).foregroundStyle(PortPalette.secondaryInk)
                }
                if !next.ports.isEmpty, next.remaining != 0 {
                    PortRow(label: next.remaining == nil ? "Go to" : "Loads at", ports: next.ports, catalog: catalog)
                }
                UnlockChips(yards: next.yards, privilege: next.privilege, adds: next.addsPrivilege,
                            opens: catalog.registry?.commission(next.opens)?.lanes.first?.name, builder: standing.builder,
                            catalog: catalog)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: "rosette").font(.system(size: 30, weight: .bold)).foregroundStyle(standing.builder.livery)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Every rung earned").font(.system(size: 18, weight: .bold))
                        Text(standing.remaining > 0 ? "\(StandingTerms.loads(standing.remaining)) open on the standing account."
                                                    : "The standing account is filled.")
                            .font(.callout).foregroundStyle(PortPalette.secondaryInk)
                    }
                }
                if let meter = standing.meter {
                    ResourceGauge(value: meter.done, capacity: meter.of, color: standing.builder.livery).frame(height: 6)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(PortPalette.instrument, in: ClippedPlate(cut: 8))
        .overlay { ClippedPlate(cut: 8).stroke(standing.builder.livery.opacity(0.55)) }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("builders.next")
    }
}

private struct PortRow: View {
    let label: String
    let ports: [StationID]
    let catalog: GameCatalog

    var body: some View {
        HStack(spacing: 8) {
            InstrumentLabel(label)
            ForEach(ports, id: \.self) { port in
                HStack(spacing: 5) {
                    WorldBadge(port: port, catalog: catalog, size: 20)
                    Text(catalog.portName(port)).font(.system(size: 13, weight: .semibold))
                }
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(PortPalette.deepSteel, in: ClippedPlate(cut: 4))
            }
        }
        .lineLimit(1).minimumScaleFactor(0.75)
    }
}

private struct UnlockChips: View {
    let yards: [StationID]
    let privilege: BuilderPrivilege?
    let adds: Bool
    let opens: String?
    let builder: Shipbuilder
    let catalog: GameCatalog

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { chips }
            VStack(alignment: .leading, spacing: 5) { chips }
        }
    }

    @ViewBuilder private var chips: some View {
        InstrumentLabel("Unlocks")
        ForEach(yards, id: \.self) { port in
            chip("\(catalog.portName(port)) parts counter", icon: "wrench.and.screwdriver.fill", tone: builder.livery)
                .help("\(catalog.portName(port)) will sell \(builder.systems.map(\.spec.name).joined(separator: " and ")) for your \(builder.short) hulls.")
        }
        if let privilege {
            chip(StandingTerms.chip(privilege) + (adds ? "" : " · already yours"), icon: "plus.diamond.fill",
                 tone: adds ? PortPalette.good : PortPalette.secondaryInk)
                .help(privilege.summary + (adds ? "." : ". Your license already includes this rate."))
        }
        if let opens {
            chip(opens, icon: "shippingbox.fill", tone: PortPalette.instrumentBlue)
                .help("The next private commission from this builder.")
        }
    }

    private func chip(_ text: String, icon: String, tone: Color) -> some View {
        Label(text, systemImage: icon)
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(tone)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(tone.opacity(0.12), in: ClippedPlate(cut: 4))
            .lineLimit(1).fixedSize()
    }
}

private struct RungCard: View {
    let index: Int
    let rung: BuilderRung
    let standing: BuilderStanding
    let catalog: GameCatalog

    var body: some View {
        let held = standing.rung.map { index <= $0 } ?? false
        let current = standing.rung == index
        let upcoming = standing.next?.rung == index
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: held ? "checkmark.circle.fill" : upcoming ? "circle.dashed" : "circle")
                    .foregroundStyle(held ? standing.builder.livery : PortPalette.secondaryInk)
                Text(rung.title).font(.system(size: 14, weight: .bold))
                    .foregroundStyle(current ? PortPalette.keyLight : held ? PortPalette.ink : PortPalette.secondaryInk)
            }
            Text(gains).font(.caption).foregroundStyle(PortPalette.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(current ? PortPalette.selected.opacity(0.6) : PortPalette.deepSteel.opacity(0.7), in: ClippedPlate(cut: 5))
        .overlay { ClippedPlate(cut: 5).stroke(upcoming ? standing.builder.livery.opacity(0.7) : PortPalette.seam) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(rung.title), \(held ? "earned" : upcoming ? "next" : "later"). \(gains)")
    }

    /// What reaching this rung opens. The price of the rung is the
    /// previous rung's allocation, shown on the hero card.
    private var gains: String {
        var parts: [String] = []
        parts += rung.yards.map { catalog.portName($0) + " parts counter" }
        if let privilege = rung.privilege { parts.append(StandingTerms.chip(privilege)) }
        if let work = catalog.registry?.commission(rung.commission) {
            parts.append("\(work.lanes.first?.name ?? "private work") (\(StandingTerms.loads(work.limit)))")
        }
        return "Opens " + parts.joined(separator: " · ")
    }
}

/// The builder's ships, with the captain's own marked.
private struct BuilderHulls: View {
    let builder: Shipbuilder
    let state: GameState
    let catalog: GameCatalog
    let compact: Bool

    var body: some View {
        let owned = Set(state.player.ownedShips.values.map(\.hull))
        let hulls = catalog.hulls.values.filter { $0.builder == builder && $0.availability(at: state.currentTime) != .announced }
            .sorted { (owned.contains($0.id) ? 0 : 1, $0.price, $0.id.rawValue) < (owned.contains($1.id) ? 0 : 1, $1.price, $1.id.rawValue) }
            .prefix(compact ? 3 : 4)
        VStack(alignment: compact ? .leading : .trailing, spacing: 4) {
            InstrumentLabel("\(builder.short) hulls", tone: builder.livery)
            HStack(spacing: 6) {
                ForEach(Array(hulls)) { hull in
                    VStack(spacing: 2) {
                        ShipPortrait(finish: ShipFinish(hull, ship: nil), maxWidth: 240)
                            .frame(width: compact ? 64 : 74, height: compact ? 36 : 42)
                        Text(hull.displayName).font(.system(size: 10, weight: .bold))
                            .foregroundStyle(owned.contains(hull.id) ? PortPalette.good : PortPalette.secondaryInk)
                            .lineLimit(1).minimumScaleFactor(0.7)
                    }
                    .frame(width: compact ? 66 : 76)
                    .help(hull.displayName + (owned.contains(hull.id) ? " · in your fleet" : "") + " · " + hull.role)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(hull.displayName + (owned.contains(hull.id) ? ", in your fleet" : ""))
                }
            }
        }
    }
}

/// One lane of the builder's open work: route, cargo, base pay and what the
/// captain can do about it here. Live terms come from the freight desk.
private struct BuilderLaneRow: View {
    let store: GameStore
    let lane: FreightLane
    let standing: BuilderStanding
    let dock: Dock?
    let close: () -> Void
    let quoted: [JobPreview]
    let compact: Bool
    let access: BuilderLaneAccess

    private var catalog: GameCatalog { store.catalog }
    private var state: GameState { store.state }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                CommodityIcon(id: lane.commodity, size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(lane.name).font(.system(size: 15, weight: .bold))
                    HStack(spacing: 5) {
                        WorldBadge(port: lane.origin, catalog: catalog, size: 16)
                        Text(catalog.portName(lane.origin))
                        Image(systemName: "arrow.right").font(.caption2)
                        WorldBadge(port: lane.destination, catalog: catalog, size: 16)
                        Text(catalog.portName(lane.destination))
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(PortPalette.secondaryInk)
                }
                Spacer(minLength: 6)
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(lane.quantity) × \(catalog.good(lane.commodity))").font(.system(size: 12, weight: .semibold))
                    Text(lane.payment.credits).font(.system(size: 14, weight: .bold, design: .monospaced))
                        .foregroundStyle(PortPalette.good)
                        .help("Base pay. The posted offer may add your career rates.")
                }
            }
            .lineLimit(1).minimumScaleFactor(0.76)
            action
        }
        .padding(10)
        .background(PortPalette.deepSteel.opacity(0.8), in: ClippedPlate(cut: 6))
        .overlay { ClippedPlate(cut: 6).stroke(PortPalette.seam) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("builders.lane." + lane.id.rawValue)
    }

    @ViewBuilder private var action: some View {
        switch access {
        case .underWay(let destination):
            Label("Signed · aboard for \(catalog.portName(destination))", systemImage: "shippingbox.fill")
                .font(.callout.bold()).foregroundStyle(PortPalette.good)
        case .quoted(let ids):
            ForEach(quoted.filter { ids.contains($0.id) }) { job in quote(job) }
        case .posted(let ids):
            ForEach(state.board.offers.filter { ids.contains($0.id) }) { offer in posted(offer) }
        case .unposted:
            Label("Loads here · not posted now. Offers depend on stock and a reachable deadline.", systemImage: "clock")
                .font(.callout).foregroundStyle(PortPalette.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        case .plot(let origin):
            HStack(spacing: 8) {
                Text("Opens Flight to review the route. Nothing is signed here.")
                    .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if let dock {
                    Button {
                        close()
                        dock.plan(PlannerIntent(destination: origin))
                    } label: {
                        Label("Plot pickup · \(catalog.portName(origin))", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                    }
                    .buttonStyle(StationKeyStyle(expand: false))
                    .accessibilityIdentifier("builders.plot." + lane.id.rawValue)
                    .consoleHelp("Open Flight with \(catalog.portName(origin)) as the destination. You review the route and sign nothing here.")
                }
            }
        case .unfit(let reason):
            Label(reason, systemImage: "exclamationmark.triangle")
                .font(.callout).foregroundStyle(PortPalette.warning)
                .accessibilityIdentifier("builders.unfit." + lane.id.rawValue)
        case .readOnly:
            // The desk names the reason once, below the lanes.
            Text("Loads at \(catalog.portName(lane.origin))").font(.caption).foregroundStyle(PortPalette.secondaryInk)
        }
    }

    /// A posted offer: urgency, stock and room kept apart, then Review.
    private func quote(_ job: JobPreview) -> some View {
        let offer = job.offer
        let left = offer.acceptUntil.elapsedSeconds - state.currentTime.elapsedSeconds
        let urgent = left < 7 * 86_400
        let flow = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 10))
        return flow {
            VStack(alignment: .leading, spacing: 3) {
                Label("Sign by \(GameTimeText.stamp(offer.acceptUntil)) · \(GameTimeText.interval(left)) left",
                      systemImage: "timer")
                    .foregroundStyle(urgent ? PortPalette.keyLight : PortPalette.ink)
                Label("Due \(GameTimeText.day(offer.dueAt)) at \(catalog.portName(offer.destination))", systemImage: "flag.checkered")
                    .foregroundStyle(PortPalette.secondaryInk)
                Label(stock(job), systemImage: "cube.box")
                    .foregroundStyle(job.missing == 0 ? PortPalette.good : PortPalette.ink)
                if let room = room(job) {
                    Label(room.text, systemImage: "shippingbox")
                        .foregroundStyle(room.fits ? PortPalette.secondaryInk : PortPalette.warning)
                }
                if let issue = job.loadingIssue {
                    Label(issue.message, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(PortPalette.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.system(size: 12, weight: .semibold))
            if !compact { Spacer(minLength: 4) }
            if let dock {
                Button {
                    close()
                    dock.reviewJob(offer)
                } label: {
                    HStack(spacing: 6) {
                        Text("Review terms")
                        Text(offer.lane.payment.credits).monospacedDigit()
                        Image(systemName: "chevron.right")
                    }
                }
                .buttonStyle(StationKeyStyle(primary: job.loadingIssue == nil, expand: false))
                .accessibilityIdentifier("builders.review.\(offer.id)")
                .consoleHelp("Open these terms in Jobs. Nothing is signed until you sign there.")
            }
        }
    }

    /// Posted, but no plan works for this ship yet. Jobs shows the detail.
    private func posted(_ offer: FreightOffer) -> some View {
        let flow = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 10))
        return flow {
            VStack(alignment: .leading, spacing: 3) {
                Label("Posted · sign by \(GameTimeText.stamp(offer.acceptUntil)) · due \(GameTimeText.day(offer.dueAt))",
                      systemImage: "timer")
                    .foregroundStyle(PortPalette.ink)
                Label("No flight, fuel or cash plan for \(dock?.ship.displayName ?? "this ship") meets its deadline yet. Jobs shows why.",
                      systemImage: "exclamationmark.triangle")
                    .foregroundStyle(PortPalette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.system(size: 12, weight: .semibold))
            if !compact { Spacer(minLength: 4) }
            if let dock {
                Button {
                    close()
                    dock.show(.jobs)
                } label: {
                    Label("Open Jobs", systemImage: "list.bullet.rectangle")
                }
                .buttonStyle(StationKeyStyle(expand: false))
                .accessibilityIdentifier("builders.jobs.\(offer.id)")
                .consoleHelp("Open the Jobs board here. Nothing is signed until you sign there.")
            }
        }
    }

    /// Hold space the missing cargo needs on the ship at this berth.
    private func room(_ job: JobPreview) -> (text: String, fits: Bool)? {
        guard let dock, job.missing > 0, let size = catalog.commodities[job.offer.commodity]?.cargoUnitsPerItem else { return nil }
        let needed = job.missing * size
        let free = catalog.availableVolume(on: dock.ship, for: job.offer.commodity)
        return ("Room · needs \(needed) of \(free) free in \(dock.ship.displayName)", needed <= free)
    }

    private func stock(_ job: JobPreview) -> String {
        if job.missing == 0 { return "Cargo aboard · ready to load" }
        if let purchase = job.purchase {
            return "Buy \(purchase.quantity) × \(catalog.good(purchase.commodity)) here · \(purchase.total.credits)"
        }
        return "\(job.missing) × \(catalog.good(job.offer.commodity)) needed"
    }
}
