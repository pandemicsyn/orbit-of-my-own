import GameCore
import SwiftUI

/// The merchant register: distinctions earned through the ships a captain
/// has registered, the collection itself and the lifetime record. A model
/// counts once, whatever is traded or bought back. The ordinary dealer
/// still makes every sale, and reading the register never changes the game.
struct CareerDesk: View {
    let store: GameStore
    let width: CGFloat
    let inset: CGFloat
    var dealer: ((ShipHullID) -> Void)?
    /// Opens on one distinction, for example from a link in the captain's log.
    var opening: CareerDistinctionKey?
    @Environment(\.dynamicTypeSize) private var type
    @State private var focus: ShipHullID?
    @State private var honor: CareerDistinctionKey?
    /// The distinction a model was opened from, for the way back.
    @State private var trail: CareerDistinctionKey?
    @State private var missingOnly = false
    @State private var applied: CareerDistinctionKey?

    private var state: GameState { store.state }
    private var catalog: GameCatalog { store.catalog }
    private var split: Bool { width >= 745 && !type.isAccessibilitySize }

    var body: some View {
        let register = state.careerRegister(in: catalog)
        let models = register.inService.compactMap { catalog.hulls[$0] }
        let inventory = Set(state.player.ownedShips.values.map(\.hull))
        let entries = missingOnly ? models.filter { !inventory.contains($0.id) } : models
        let entry = honor.flatMap(register.distinction)
        let picked = [focus, state.savingsTarget].compactMap { value in models.first { $0.id == value } }.first ??
            models.first { !register.registered.contains($0.id) } ?? models.first
        let asking = state.askingPrices(for: models, in: catalog)
        let page = RegisterPage(store: store, register: register, asking: asking, split: split, inset: inset, dealer: dealer,
                                trail: trail.flatMap(register.distinction), openModel: openModel, openHonor: openHonor)
        VStack(spacing: 0) {
            masthead(register, held: inventory, asking: asking)
            DockRule()
            if split {
                HStack(alignment: .top, spacing: 0) {
                    ScrollView { index(register, entries: entries, current: picked?.id, held: inventory, asking: asking) }
                    Rectangle().fill(PortPalette.seam).frame(width: 1)
                    ScrollView { page.body(for: entry, model: picked) }
                        .frame(width: min(448, width * 0.446))
                        .background(PortPalette.instrument)
                        .id(entry.map { "honor." + $0.key.rawValue } ?? picked.map { "model." + $0.id.rawValue })
                }
            } else {
                ScrollViewReader { scroll in
                    ScrollView {
                        page.body(for: entry, model: picked).background(PortPalette.instrument).id("registerPage")
                        index(register, entries: entries, current: picked?.id, held: inventory, asking: asking)
                    }
                    .onChange(of: focus) { _, _ in scroll.scrollTo("registerPage", anchor: .top) }
                    .onChange(of: honor) { _, _ in scroll.scrollTo("registerPage", anchor: .top) }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("career.models")
        .onAppear { show(opening, in: register) }
        .onChange(of: opening) { _, _ in show(opening, in: register) }
    }

    private func openModel(_ id: ShipHullID, from source: CareerDistinctionKey?) {
        focus = id
        honor = nil
        trail = source
    }

    private func openHonor(_ key: CareerDistinctionKey?) {
        honor = key
        trail = nil
    }

    /// Apply a link once per key, so returning to a kept-alive desk does
    /// not undo where the captain has moved since.
    private func show(_ key: CareerDistinctionKey?, in register: CareerRegister) {
        guard key != applied else { return }
        applied = key
        guard let key, register.distinction(key) != nil else { return }
        openHonor(key)
    }

    // MARK: Masthead

    private func masthead(_ register: CareerRegister, held: Set<ShipHullID>,
                          asking: RegisterAsking) -> some View {
        let columns = type.isAccessibilitySize || width < 614 ? 2 : 4
        let next = register.nextModels(limit: width < 614 || type.isAccessibilitySize ? 1 : split ? 3 : 2) { id in
            asking[id]?.price ?? .max
        }
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 14) {
                RegisterSeal(earned: !register.earned.isEmpty, glyph: "books.vertical.fill", size: 46)
                VStack(alignment: .leading, spacing: 3) {
                    InstrumentLabel("Merchant register · Ceres license office", tone: PortPalette.brass)
                    if let captain = state.captain {
                        Text("\(captain.license.name) · \(captain.license.callsign)")
                            .font(.title3.bold()).lineLimit(1).minimumScaleFactor(0.75)
                        Text("Licensed \(GameTimeText.day(captain.issued)) · Each model counts once")
                            .font(.callout).foregroundStyle(PortPalette.secondaryInk).lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: columns), spacing: 10) {
                total("Registered models", "\(register.registeredInService) / \(register.inService.count)", PortPalette.brass,
                      help: "Models you have owned at least once, out of every model now in service. Trades and buybacks never add a second entry.")
                total("In your hangar", "\(held.count) / \(register.inService.count)", PortPalette.good,
                      help: "Models you own right now. Selling or trading a ship keeps its registration.")
                total("Distinctions", "\(register.earned.count) / \(register.distinctions.count)", PortPalette.keyLight,
                      help: "Entries in the register. An earned distinction stays earned when new models arrive.")
                total("Wallet", state.player.credits.credits, PortPalette.ink, help: "Cash on hand now.")
            }
            if let target = state.savings(in: catalog) {
                Button { openModel(target.model.id, from: nil) } label: {
                    VStack(spacing: 7) {
                        HStack {
                            Label(target.model.displayName, systemImage: "scope").fontWeight(.bold)
                            Spacer()
                            Text(target.funded ? "Cash ready" : "\(target.needed.credits) to go")
                                .foregroundStyle(target.funded ? PortPalette.good : PortPalette.brass)
                        }
                        ProgressView(value: target.progress).tint(PortPalette.brass)
                    }.font(.callout).contentShape(Rectangle())
                }.buttonStyle(.console)
                    .accessibilityLabel("Review savings for \(target.model.displayName), \(target.needed.credits) remaining")
                    .consoleHelp("Your savings target. Saving never sets money aside or buys a ship.")
            }
            if !next.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    InstrumentLabel("Next entries within reach · today → if registered")
                    // One row of equal plates: the row takes the tallest card's height.
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(Array(next.enumerated()), id: \.element.model) { index, goal in
                            nextCard(goal, index: index, asking: asking[goal.model])
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, inset).padding(.vertical, 16)
        .background(LinearGradient(colors: [PortPalette.keyTop, PortPalette.instrument], startPoint: .leading, endPoint: .trailing))
    }

    private func total(_ label: String, _ value: String, _ color: Color, help: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            InstrumentLabel(label)
            Text(value).foregroundStyle(color).font(.system(.title2, design: .monospaced, weight: .bold))
        }
        .lineLimit(1).minimumScaleFactor(0.64)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .consoleHelp(help)
    }

    private func nextCard(_ goal: CareerRegister.NextModel, index: Int,
                          asking: (price: Int, usedAt: StationID?)?) -> some View {
        let model = catalog.hulls[goal.model]
        let rating = model.map { state.rating(for: $0, in: catalog) }
        let lead = goal.advances.first
        return Button { openModel(goal.model, from: lead?.key) } label: {
            HStack(alignment: .top, spacing: 10) {
                RegisterSeal(earned: false, glyph: lead?.glyph ?? "seal", builder: lead?.builder, size: 30)
                VStack(alignment: .leading, spacing: 5) {
                    if let model {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(model.displayName).font(.headline).lineLimit(1)
                            Spacer(minLength: 4)
                            Text(asking.map { $0.price.credits } ?? "Not listed").font(.callout.monospaced().bold())
                        }
                        if let port = asking?.usedAt {
                            Text("Used · " + catalog.portName(port)).font(.caption).foregroundStyle(PortPalette.instrumentBlue)
                        }
                    }
                    ForEach(goal.advances.prefix(3)) { entry in
                        HStack(spacing: 6) {
                            Text(entry.title).lineLimit(type.isAccessibilitySize ? nil : 1).minimumScaleFactor(0.8)
                            Spacer(minLength: 4)
                            // The short count keeps the title legible in three columns;
                            // the seal stands in for "completes".
                            HStack(spacing: 3) {
                                Text(entry.countProjection).monospaced()
                                if entry.remaining == 1 { Image(systemName: "checkmark.seal") }
                            }
                            .lineLimit(1).fixedSize()
                            .layoutPriority(1)
                            .foregroundStyle(PortPalette.keyLight)
                        }
                        .font(.caption)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(entry.title + ", " + entry.spokenProjection)
                    }
                    if goal.advances.count > 3 {
                        Text("+ \(goal.advances.count - 3) more").font(.caption).foregroundStyle(PortPalette.secondaryInk)
                    }
                    Text(asking == nil ? "No used listing today" :
                        rating?.requirement.map { "License · " + $0 } ?? "Licensed to buy")
                        .font(.caption)
                        .foregroundStyle(asking != nil && rating?.qualified == true ? PortPalette.good : PortPalette.brass)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(PortPalette.deepSteel.opacity(0.55), in: ClippedPlate())
            .overlay { ClippedPlate().stroke(PortPalette.seam) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.console)
        .accessibilityIdentifier("career.next.\(index)")
        .consoleHelp("Registering a \(model?.displayName ?? "model") advances " +
            goal.advances.map(\.title).joined(separator: ", ") + ". Opens its record; nothing is bought here.")
    }

    // MARK: Index

    private func index(_ register: CareerRegister, entries: [ShipHullDefinition], current: ShipHullID?,
                       held: Set<ShipHullID>, asking: RegisterAsking) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            distinctions(register)
            DockRule()
            shelf(entries, register: register, current: current, held: held, asking: asking)
            DockRule()
            if let lifetime = register.lifetime { LifetimeRecord(lifetime: lifetime, compact: width < 614).padding(inset) }
        }
    }

    private func distinctions(_ register: CareerRegister) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                InstrumentLabel("Distinctions")
                Spacer()
                Text("\(register.earned.count) of \(register.distinctions.count) entered")
                    .font(.caption.monospaced()).foregroundStyle(PortPalette.secondaryInk)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: type.isAccessibilitySize ? 280 : 196), spacing: 10)], spacing: 10) {
                ForEach(register.distinctions) { entry in
                    DistinctionPlate(entry: entry, selected: honor == entry.key) {
                        openHonor(honor == entry.key ? nil : entry.key)
                    }
                }
            }
        }.padding(inset)
    }

    private func shelf(_ entries: [ShipHullDefinition], register: CareerRegister, current: ShipHullID?,
                       held: Set<ShipHullID>, asking: RegisterAsking) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                InstrumentLabel("Ship collection")
                Spacer()
                Toggle("Missing from hangar", isOn: $missingOnly).toggleStyle(.console).font(.callout)
                    .accessibilityIdentifier("career.missingOnly")
            }
            if entries.isEmpty {
                Label("Every available model is in your hangar.", systemImage: "checkmark.seal.fill")
                    .foregroundStyle(PortPalette.good)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: type.isAccessibilitySize ? 260 : 179), spacing: 12)], spacing: 12) {
                ForEach(entries) { model in
                    modelCard(model, register: register, asking: asking, owned: held.contains(model.id),
                              selected: honor == nil && current == model.id)
                }
            }
            Text("Your registration survives a trade or sale. Buying the same model again adds nothing to the register.")
                .font(.caption).foregroundStyle(PortPalette.secondaryInk)
        }.padding(inset)
    }

    private func modelCard(_ model: ShipHullDefinition, register: CareerRegister, asking: RegisterAsking,
                           owned: Bool, selected: Bool) -> some View {
        let visited = register.registered.contains(model.id)
        let tracked = state.savingsTarget == model.id
        let gains = visited ? [] : register.advanced(by: model.id)
        let status = owned ? "In hangar" : visited ? "Registered · formerly owned" : RegisterPrice.text(asking[model.id])
        return Button { openModel(model.id, from: nil) } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    InstrumentLabel(model.tier.rawValue)
                    Spacer()
                    if !gains.isEmpty {
                        Image(systemName: "seal").foregroundStyle(PortPalette.keyLight).font(.caption)
                        Text("\(gains.count)").font(.caption.monospaced().bold()).foregroundStyle(PortPalette.keyLight)
                    }
                    if tracked { Image(systemName: "scope").foregroundStyle(PortPalette.brass) }
                }
                ShipPortrait(finish: ShipFinish(model, ship: nil))
                    .frame(maxWidth: .infinity).frame(height: 76)
                    .shadow(color: .black.opacity(0.75), radius: 3, y: 4)
                    .accessibilityHidden(true)
                Text(model.displayName).font(.headline).lineLimit(2)
                Text(status)
                    .font(.system(.caption, design: .monospaced, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                    .foregroundStyle(owned ? PortPalette.good : visited ? PortPalette.instrumentBlue : PortPalette.secondaryInk)
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? PortPalette.keyTop : PortPalette.instrument, in: ClippedPlate())
            .overlay { ClippedPlate().stroke(selected ? PortPalette.brass : PortPalette.seam, lineWidth: selected ? 1.6 : 1) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.console)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityIdentifier("career.model." + model.id.rawValue)
        .consoleHelp(gains.isEmpty
            ? "\(model.displayName) · \(model.builder.rawValue)" + (visited ? ". Already registered." : ".")
            : "Registering a \(model.displayName) advances " + gains.map(\.title).joined(separator: ", ") + ".")
    }
}

// MARK: - Detail pages

/// The side page (or the top of a narrow register) for one distinction or
/// one model. Every button here only navigates, except the existing
/// savings and dealer keys.
@MainActor private struct RegisterPage {
    let store: GameStore
    let register: CareerRegister
    let asking: RegisterAsking
    let split: Bool
    let inset: CGFloat
    let dealer: ((ShipHullID) -> Void)?
    let trail: CareerDistinction?
    let openModel: (ShipHullID, CareerDistinctionKey?) -> Void
    let openHonor: (CareerDistinctionKey?) -> Void

    private var state: GameState { store.state }
    private var catalog: GameCatalog { store.catalog }

    @ViewBuilder func body(for entry: CareerDistinction?, model: ShipHullDefinition?) -> some View {
        if let entry {
            distinction(entry)
        } else if let model {
            detail(model)
        }
    }

    private func distinction(_ entry: CareerDistinction) -> some View {
        let scope = scopeModels(entry)
        let left = entry.advancing.compactMap { catalog.hulls[$0] }
        return VStack(alignment: .leading, spacing: 14) {
            BackKey(destination: "ship collection", handlesEscape: false) { openHonor(nil) }
                .accessibilityIdentifier("career.honor.back")
            HStack(alignment: .center, spacing: 12) {
                RegisterSeal(earned: entry.isEarned, glyph: entry.glyph, builder: entry.builder, size: 54)
                VStack(alignment: .leading, spacing: 3) {
                    InstrumentLabel(entry.familyLabel, tone: PortPalette.instrumentBlue)
                    Text(entry.title).font(.title2.bold()).fixedSize(horizontal: false, vertical: true)
                }
            }
            Text(entry.requirement).font(.callout).foregroundStyle(PortPalette.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 7) {
                AccountLine(entry.isEarned ? "Entered" : "Progress", entry.statusText,
                            color: entry.isEarned ? PortPalette.good : PortPalette.brass)
                AccountLine("Counted", entry.progressText)
                RegisterMeter(count: entry.count, goal: entry.goal, tone: entry.isEarned ? PortPalette.good : PortPalette.brass)
            }
            if entry.outgrown {
                Label("Your entry stands. The register grew by \(entry.remaining) \(entry.remaining == 1 ? entry.unit : entry.unit + "s") after you earned it.",
                      systemImage: "checkmark.seal")
                    .font(.callout).foregroundStyle(PortPalette.instrumentBlue)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !scope.isEmpty {
                DockRule()
                InstrumentLabel("Registered")
                Text(scope.map(\.displayName).joined(separator: " · "))
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if !left.isEmpty {
                DockRule()
                InstrumentLabel(entry.isEarned ? "Added since" : "Would count · cheapest first")
                ForEach(left) { model in candidate(model, from: entry) }
            }
        }
        .padding(inset).frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("career.honor." + entry.key.rawValue)
    }

    /// Registered models that belong to a builder line. Wider registers
    /// show their count only, so the page stays short.
    private func scopeModels(_ entry: CareerDistinction) -> [ShipHullDefinition] {
        guard let builder = entry.builder else { return [] }
        return register.inService.compactMap { catalog.hulls[$0] }
            .filter { $0.builder == builder && register.registered.contains($0.id) }
    }

    private func candidate(_ model: ShipHullDefinition, from entry: CareerDistinction) -> some View {
        let rating = state.rating(for: model, in: catalog)
        return Button { openModel(model.id, entry.key) } label: {
            HStack(spacing: 10) {
                ShipPortrait(finish: ShipFinish(model, ship: nil)).frame(width: 64, height: 36).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.displayName).font(.headline)
                    Text("\(model.builder.rawValue) · \(model.tier.rawValue)").font(.caption)
                        .foregroundStyle(PortPalette.secondaryInk).lineLimit(1)
                }
                Spacer(minLength: 6)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(RegisterPrice.text(asking[model.id])).font(.callout.monospaced().bold())
                    Text(rating.qualified ? "Licensed" : "In training").font(.caption)
                        .foregroundStyle(rating.qualified ? PortPalette.good : PortPalette.brass)
                }
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(PortPalette.secondaryInk)
            }
            .padding(.vertical, 6).padding(.horizontal, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.console)
        .accessibilityIdentifier("career.honor.model." + model.id.rawValue)
        .consoleHelp(rating.requirement.map { "License · " + $0 } ?? "Open the \(model.displayName) record.")
    }

    private func detail(_ model: ShipHullDefinition) -> some View {
        let ports = model.showroomPorts(on: state.currentTime)
        let new = model.availability(at: state.currentTime).orderable
        let owned = state.player.ownedShips.values.contains { $0.hull == model.id }
        let known = register.registered.contains(model.id)
        let gains = known ? [] : register.advanced(by: model.id)
        return VStack(alignment: .leading, spacing: 14) {
            if let trail {
                BackKey(destination: trail.title, handlesEscape: false) { openHonor(trail.key) }
                    .accessibilityIdentifier("career.model.back")
            }
            HStack {
                InstrumentLabel(model.builder.rawValue, tone: PortPalette.instrumentBlue)
                Spacer()
                BuilderMark(builder: model.builder).frame(width: 30, height: 19)
            }
            HStack(alignment: .firstTextBaseline) {
                Text(model.displayName).font(.title.bold())
                Spacer()
                if owned || known {
                    Image(systemName: owned ? "checkmark.seal.fill" : "checkmark.seal")
                        .foregroundStyle(owned ? PortPalette.good : PortPalette.instrumentBlue)
                        .accessibilityLabel(owned ? "In hangar" : "Formerly owned")
                        .consoleHelp(owned ? "In your hangar and registered." : "Registered. You no longer own one.")
                }
            }
            Text(model.role + "  ·  " + model.tier.rawValue).font(.callout).foregroundStyle(PortPalette.secondaryInk)
            if split {
                ShipPortrait(finish: ShipFinish(model, ship: nil)).frame(maxWidth: .infinity).frame(height: 122)
                    .shadow(color: .black.opacity(0.68), radius: 4, y: 5).accessibilityHidden(true)
            }
            if owned {
                ForEach(state.player.hangar.filter { $0.hull == model.id }, id: \.id) { ship in
                    AccountLine(ship.displayName, state.position(of: ship.id)?.station.map(catalog.portName) ?? "In transit",
                                color: PortPalette.good)
                }
            }
            AccountLine(new ? "New" : "Original list", (new ? state.purchasePrice(for: model) : model.price).credits)
            if !new {
                if let used = asking[model.id], let port = used.usedAt {
                    AccountLine("Best used · " + catalog.portName(port), used.price.credits, color: PortPalette.instrumentBlue)
                } else {
                    AccountLine("Best used", "No listing today", color: PortPalette.secondaryInk)
                }
            }
            AccountLine(new ? "Dealer" : "Used market", ports.map(catalog.portName).joined(separator: " / "))
            AccountLine("Hold · Tank · Seats", "\(model.hold) · \(model.tank) · \(model.passengerSeats)")
            entries(gains, known: known)
            LicenseStatus(store: store, model: model)
            if let dealer, state.player.currentStation != nil, !state.isTravelling, state.player.boardedShip != nil {
                Button { dealer(model.id) } label: {
                    Label("View at shipyard", systemImage: "arrow.up.right").frame(maxWidth: .infinity)
                }.buttonStyle(StationKeyStyle())
                    .consoleHelp("Open the dealer for this model. Nothing is bought until you confirm there.")
            }
        }.padding(inset).frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func entries(_ gains: [CareerDistinction], known: Bool) -> some View {
        DockRule()
        VStack(alignment: .leading, spacing: 8) {
            Label("Register", systemImage: "books.vertical").font(.headline)
            if known {
                Text("Registered. Another hull of this model adds no entry.")
                    .font(.callout).foregroundStyle(PortPalette.secondaryInk)
            } else if gains.isEmpty {
                Text("Registering it adds to your model count. It advances no open distinction.")
                    .font(.callout).foregroundStyle(PortPalette.secondaryInk)
            } else {
                Text("Registering it would advance, from today's count:").font(.callout).foregroundStyle(PortPalette.secondaryInk)
                ForEach(gains) { entry in
                    Button { openHonor(entry.key) } label: {
                        HStack(spacing: 8) {
                            RegisterSeal(earned: false, glyph: entry.glyph, builder: entry.builder, size: 22)
                            Text(entry.title).fontWeight(.semibold)
                            Spacer(minLength: 4)
                            Text(entry.projection)
                                .font(.callout.monospaced()).foregroundStyle(PortPalette.keyLight)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(entry.title + ", " + entry.spokenProjection)
                        .padding(.vertical, 4).padding(.horizontal, 6).contentShape(Rectangle())
                    }
                    .buttonStyle(.console)
                    .accessibilityIdentifier("career.model.gain." + entry.key.rawValue)
                    .consoleHelp(entry.requirement)
                }
            }
        }
    }
}

// MARK: - Register pieces

/// "21,500 cr" new, "From 96,300 cr used" after production ends, or
/// "Not listed" when no used hull is for sale anywhere today.
typealias RegisterAsking = [ShipHullID: (price: Int, usedAt: StationID?)]

enum RegisterPrice {
    static func text(_ asking: (price: Int, usedAt: StationID?)?) -> String {
        guard let asking else { return "Not listed" }
        return asking.usedAt == nil ? asking.price.credits : "From \(asking.price.credits) used"
    }
}

extension CareerDistinction {
    var glyph: String {
        switch key {
        case .firstTradeUp: "arrow.up.forward"
        case .everyBand: "chart.bar.fill"
        case .everyYard: "building.2.fill"
        case .baseRegister: "book.closed.fill"
        case .fullRegister: "books.vertical.fill"
        default: "wrench.and.screwdriver.fill"
        }
    }

    var familyLabel: String {
        switch family {
        case .progression: "Career distinction"
        case .builder: "Builder distinction"
        case .collection: "Collection distinction"
        }
    }

    /// Today's count and the count after registering one more model, so a
    /// projection never reads as a current total: "1 → 2 / 15".
    var projection: String {
        remaining == 1 ? countProjection + " · completes" : countProjection
    }

    /// The bare count change, for cards too narrow for "completes".
    var countProjection: String { "\(count) → \(count + 1) / \(goal)" }

    var spokenProjection: String {
        remaining == 1 ? "completes it at \(goal) of \(goal)" : "from \(count) to \(count + 1) of \(goal)"
    }

    /// "Day 51", "Earned" or "3 models to go". Never a forecast.
    var statusText: String {
        if let earnedAt { return GameTimeText.day(earnedAt) }
        if isEarned { return "Before this register" }
        return "\(remaining.formatted()) \(remaining == 1 ? unit : unit + "s") to go"
    }
}

/// A registry stamp. Builder entries carry the builder's own mark.
struct RegisterSeal: View {
    let earned: Bool
    let glyph: String
    var builder: Shipbuilder?
    var size: CGFloat = 34

    var body: some View {
        ZStack {
            Image(systemName: earned ? "seal.fill" : "seal")
                .resizable().scaledToFit()
                .foregroundStyle(earned ? PortPalette.brass : PortPalette.emptyMeter)
            if let builder {
                BuilderMark(builder: builder).frame(width: size * 0.5, height: size * 0.33)
                    .opacity(earned ? 1 : 0.75)
            } else {
                Image(systemName: glyph).font(.system(size: size * 0.34, weight: .bold))
                    .foregroundStyle(earned ? PortPalette.actionInk : PortPalette.secondaryInk)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// One tick per counted unit, read like a dock meter. Large goals use a bar.
struct RegisterMeter: View {
    let count: Int
    let goal: Int
    var tone: Color = PortPalette.brass

    var body: some View {
        Group {
            if goal > 0 && goal <= 24 {
                HStack(spacing: 2) {
                    ForEach(0..<goal, id: \.self) { tick in
                        Rectangle().fill(tick < count ? tone : PortPalette.emptyMeter)
                    }
                }
            } else {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Rectangle().fill(PortPalette.emptyMeter)
                        Rectangle().fill(tone)
                            .frame(width: proxy.size.width * (goal > 0 ? min(1, CGFloat(count) / CGFloat(goal)) : 0))
                    }
                }
            }
        }
        .frame(height: 5)
        .accessibilityHidden(true)
    }
}

/// A compact entry for any screen that lists distinctions, for example a
/// captain's log link. It only reports; the action belongs to the caller.
struct CareerDistinctionLine: View {
    let summary: CareerDistinction.Summary
    var builder: Shipbuilder? { summary.key.builder }

    var body: some View {
        HStack(spacing: 8) {
            RegisterSeal(earned: summary.isEarned, glyph: "seal", builder: builder, size: 22)
            Text(summary.title).fontWeight(.semibold).lineLimit(1)
            Spacer(minLength: 4)
            Text(summary.earnedAt.map(GameTimeText.day) ?? (summary.isEarned ? "Earned" : summary.progressText))
                .font(.callout.monospaced())
                .foregroundStyle(summary.isEarned ? PortPalette.good : PortPalette.secondaryInk)
        }
        .accessibilityElement(children: .combine)
        .consoleHelp(summary.requirement)
    }
}

private struct DistinctionPlate: View {
    let entry: CareerDistinction
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 10) {
                RegisterSeal(earned: entry.isEarned, glyph: entry.glyph, builder: entry.builder, size: 36)
                VStack(alignment: .leading, spacing: 5) {
                    Text(entry.title).font(.headline).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    Text(entry.isEarned ? "Entered · " + entry.statusText : entry.progressText)
                        .font(.caption.monospaced())
                        .foregroundStyle(entry.isEarned ? PortPalette.good : PortPalette.secondaryInk)
                        .lineLimit(1).minimumScaleFactor(0.75)
                    RegisterMeter(count: entry.count, goal: entry.goal, tone: entry.isEarned ? PortPalette.good : PortPalette.brass)
                    if entry.outgrown {
                        Text("Kept · \(entry.remaining) new since").font(.caption2.monospaced())
                            .foregroundStyle(PortPalette.instrumentBlue)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .frame(maxWidth: .infinity, minHeight: 74, alignment: .topLeading)
            .background(selected ? PortPalette.keyTop : entry.isEarned ? PortPalette.selected.opacity(0.55) : PortPalette.instrument,
                        in: ClippedPlate())
            .overlay {
                ClippedPlate().stroke(selected ? PortPalette.brass : entry.isEarned ? PortPalette.brass.opacity(0.45) : PortPalette.seam,
                                      lineWidth: selected ? 1.6 : 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.console)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(entry.title), \(entry.isEarned ? "entered" : entry.progressText)")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityIdentifier("career.distinction." + entry.key.rawValue)
        .consoleHelp(entry.requirement)
    }
}

/// Totals that never roll off with the receipts. None of them is a profit
/// figure, so each says exactly what it adds up.
private struct LifetimeRecord: View {
    let lifetime: CareerLifetime
    let compact: Bool
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let columns = type.isAccessibilitySize ? 1 : compact ? 2 : 4
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                InstrumentLabel("Lifetime record")
                Spacer()
                Text("Since \(GameTimeText.day(lifetime.licensed))").font(.caption.monospaced())
                    .foregroundStyle(PortPalette.secondaryInk)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .topLeading), count: columns),
                      alignment: .leading, spacing: 12) {
                figure("Paid trips", lifetime.paidTrips.formatted(),
                       "Flights that paid for a job, a cabin or a cargo sale, plus Belt shifts. A shared flight counts once.")
                figure("Jobs delivered", lifetime.jobsDelivered.formatted(), "Signed freight jobs completed.")
                figure("Passengers carried", lifetime.passengersCarried.formatted(),
                       "Travellers delivered on \(lifetime.passengerFlights.formatted()) public cabin \(lifetime.passengerFlights == 1 ? "flight" : "flights").")
                figure("Ports called", lifetime.portsVisited.formatted(), "Different ports this license has called at, Ceres included.")
                figure("Gross takings", lifetime.grossTakings.credits,
                       "Freight pay, passenger fares, Belt shift pay and market sales, before any cost. Not profit.")
                figure("Spent on ships", lifetime.spentOnShips.credits, "Every hull bought, new or used, at the price paid.")
                figure("Trade-in credit", lifetime.tradeInCredit.credits, "Allowances received for ships traded at a dealer.")
                figure("Cash since license", lifetime.cashSinceLicense.netText,
                       "Wallet now (\(lifetime.wallet.credits)) minus the opening balance (\(lifetime.openingBalance.credits)). Ships and cargo are not counted, so this is not a profit figure.",
                       tone: lifetime.cashSinceLicense.netColor)
            }
            Text("Accounts lists only the latest runs. These totals keep every flight since the license was issued.")
                .font(.caption).foregroundStyle(PortPalette.secondaryInk)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("career.lifetime")
    }

    private func figure(_ label: String, _ value: String, _ help: String, tone: Color = PortPalette.ink) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            InstrumentLabel(label)
            Text(value).font(.system(.title3, design: .monospaced, weight: .bold)).foregroundStyle(tone)
                .lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .consoleHelp(help)
    }
}

struct LicenseStatus: View {
    let store: GameStore
    let model: ShipHullDefinition
    private var state: GameState { store.state }

    var body: some View {
        let rating = state.rating(for: model, in: store.catalog)
        let ship = state.savingsTarget == model.id ? state.savings(in: store.catalog) : nil
        let owned = state.player.ownedShips.values.contains { $0.hull == model.id }
        if state.captain != nil, model.availability(at: state.currentTime) != .announced {
            DockRule()
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("License", systemImage: "person.text.rectangle").font(.headline)
                    Spacer()
                    Text(owned ? "In service" : rating.qualified ? "Qualified" : "In training")
                        .foregroundStyle(owned || rating.qualified ? PortPalette.good : PortPalette.brass)
                        .font(.callout.bold())
                }
                if !owned && !rating.qualified {
                    AccountLine("Paid trips", "\(state.ledger.paidTrips) / \(rating.tripsRequired)")
                }
                if let specialty = rating.specialty {
                    AccountLine(specialty.rawValue, rating.trainingRemaining > 0 ? "\(3 - rating.trainingRemaining) / 3" : "Endorsed")
                    if rating.trainingRemaining > 0 {
                        Text(specialty.training).font(.callout).foregroundStyle(PortPalette.secondaryInk)
                    }
                }
                if !owned {
                    if let ship {
                        if let used = ship.usedAt { AccountLine("Best used · " + store.catalog.portName(used), ship.askingPrice.credits) }
                        AccountLine("Working cash", model.tier.workingBalance.credits)
                        AccountLine("Savings target", ship.goal.credits, color: PortPalette.brass)
                        ProgressView(value: ship.progress).tint(PortPalette.brass)
                            .accessibilityLabel("Saved toward \(model.displayName)")
                        Text(ship.funded ? "Cash ready. The final price depends on the dealer." :
                            "\(ship.needed.credits) left. Set a cash stop in Orders → Standing to pause at this balance.")
                            .font(.callout).foregroundStyle(PortPalette.secondaryInk)
                    }
                    Button { store.send(.saveFor(ship == nil ? model.id : nil)) } label: {
                        Label(ship == nil ? "Save for \(model.displayName)" : "Clear savings target",
                              systemImage: ship == nil ? "scope" : "xmark.circle").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(StationKeyStyle(primary: ship == nil))
                    .accessibilityIdentifier("career.saveFor." + model.id.rawValue)
                    if ship == nil, let id = state.savingsTarget, let current = store.catalog.hulls[id] {
                        Text("Replaces your \(current.displayName) target. Your money stays available.")
                            .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                    }
                }
            }
        }
    }
}
