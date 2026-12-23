import GameCore
import SwiftUI

/// An inventory of model registrations, independent of the three physical
/// trade-ins each yard can retain. The ordinary dealer still makes the sale.
struct CareerDesk: View {
    let store: GameStore
    let width: CGFloat
    let inset: CGFloat
    var dealer: ((ShipHullID) -> Void)?
    @Environment(\.dynamicTypeSize) private var type
    @State private var focus: ShipHullID?
    @State private var missingOnly = false

    private var state: GameState { store.state }
    private var catalog: GameCatalog { store.catalog }
    private var active: [ShipHullDefinition] {
        catalog.hullsByPrice.filter { $0.availability(at: state.currentTime) != .announced }
    }
    private var held: Set<ShipHullID> { Set(state.player.ownedShips.values.map(\.hull)) }
    private var known: Set<ShipHullID> { state.collectedModels(in: catalog) }
    private var split: Bool { width >= 745 && !type.isAccessibilitySize }

    var body: some View {
        let collection = known
        let inventory = held
        let models = active
        let entries = missingOnly ? models.filter { !inventory.contains($0.id) } : models
        let picked = [focus, state.savingsTarget].compactMap { value in entries.first { $0.id == value } }.first ??
            entries.first { !collection.contains($0.id) } ?? entries.first
        VStack(spacing: 0) {
            totals(models, inventory, collection)
            DockRule()
            if split {
                HStack(alignment: .top, spacing: 0) {
                    ScrollView { shelf(entries, current: picked?.id, held: inventory, known: collection) }
                    Rectangle().fill(PortPalette.seam).frame(width: 1)
                    ScrollView {
                        if let picked { detail(picked, owned: inventory.contains(picked.id), known: collection.contains(picked.id)) }
                    }
                    .frame(width: min(448, width * 0.446))
                    .background(PortPalette.instrument)
                    .id(picked?.id)
                }
            } else {
                ScrollViewReader { scroll in
                    ScrollView {
                        if let picked {
                            detail(picked, owned: inventory.contains(picked.id), known: collection.contains(picked.id))
                                .background(PortPalette.instrument).id("modelInfo")
                        }
                        shelf(entries, current: picked?.id, held: inventory, known: collection)
                    }.onChange(of: focus) { _, _ in scroll.scrollTo("modelInfo", anchor: .top) }
                }
            }
        }.accessibilityIdentifier("career.models")
    }

    private func totals(_ models: [ShipHullDefinition], _ held: Set<ShipHullID>, _ known: Set<ShipHullID>) -> some View {
        let count = models.filter { known.contains($0.id) }.count
        let accounts = store.forecasts.accounts
        return VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading),
                                    count: type.isAccessibilitySize ? 2 : (width < 614 ? 2 : 4)), spacing: 10) {
                total("Registered models", "\(count) / \(models.count)", PortPalette.brass)
                total("In your hangar", "\(held.count) / \(models.count)", PortPalette.good)
                total("Wallet", accounts.balance.credits, PortPalette.ink)
                total("Net worth", accounts.assets.credits, PortPalette.instrumentBlue)
            }
            if let target = state.savings(in: catalog) {
                Button { focus = target.model.id } label: {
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
            }
        }
        .padding(.horizontal, inset).padding(.vertical, 16)
        .background(LinearGradient(colors: [PortPalette.keyTop, PortPalette.instrument], startPoint: .leading, endPoint: .trailing))
    }

    private func total(_ label: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            InstrumentLabel(label)
            Text(value).foregroundStyle(color).font(.system(.title2, design: .monospaced, weight: .bold))
        }.lineLimit(1).minimumScaleFactor(0.64).accessibilityElement(children: .combine)
    }

    private func shelf(_ entries: [ShipHullDefinition], current: ShipHullID?, held: Set<ShipHullID>,
                       known: Set<ShipHullID>) -> some View {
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
                    let owned = held.contains(model.id)
                    let visited = known.contains(model.id)
                    let selected = current == model.id
                    let tracked = state.savingsTarget == model.id
                    Button { focus = model.id } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                InstrumentLabel(model.tier.rawValue)
                                Spacer()
                                if tracked { Image(systemName: "scope").foregroundStyle(PortPalette.brass) }
                            }
                            ShipPortrait(finish: ShipFinish(model, ship: nil))
                                .frame(maxWidth: .infinity).frame(height: 76)
                                .shadow(color: .black.opacity(0.75), radius: 3, y: 4)
                                .accessibilityHidden(true)
                            Text(model.displayName).font(.headline).lineLimit(2)
                            Text(owned ? "In hangar" : visited ? "Formerly owned" : state.purchasePrice(for: model).credits)
                                .font(.system(.caption, design: .monospaced, weight: .semibold))
                                .foregroundStyle(owned ? PortPalette.good : visited ? PortPalette.instrumentBlue : PortPalette.secondaryInk)
                        }
                        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                        .background(selected ? PortPalette.keyTop : PortPalette.instrument, in: ClippedPlate())
                        .overlay { ClippedPlate().stroke(selected ? PortPalette.brass : PortPalette.seam, lineWidth: selected ? 1.6 : 1) }
                        .contentShape(Rectangle())
                    }.buttonStyle(.console)
                        .accessibilityAddTraits(selected ? [.isSelected] : [])
                        .accessibilityIdentifier("career.model." + model.id.rawValue)
                }
            }
            Text("Your registration survives a trade. Net worth includes cash, hull trade-in values and cargo at cost.")
                .font(.caption).foregroundStyle(PortPalette.secondaryInk)
        }.padding(inset)
    }

    private func detail(_ model: ShipHullDefinition, owned: Bool, known: Bool) -> some View {
        let ports = model.showroomPorts(on: state.currentTime)
        let new = model.availability(at: state.currentTime).orderable
        return VStack(alignment: .leading, spacing: 14) {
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
            AccountLine(new ? "New" : "Original list", state.purchasePrice(for: model).credits)
            AccountLine(new ? "Dealer" : "Used market", ports.map(catalog.portName).joined(separator: " / "))
            AccountLine("Hold · Tank · Seats", "\(model.hold) · \(model.tank) · \(model.passengerSeats)")
            LicenseStatus(store: store, model: model)
            if let dealer, state.player.currentStation != nil, !state.isTravelling, state.player.boardedShip != nil {
                Button { dealer(model.id) } label: {
                    Label("View at shipyard", systemImage: "arrow.up.right").frame(maxWidth: .infinity)
                }.buttonStyle(StationKeyStyle())
            }
        }.padding(inset).frame(maxWidth: .infinity, alignment: .leading)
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
