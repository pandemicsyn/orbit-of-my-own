import GameCore
import SwiftUI

/// Read-only copies of the actual catalog and ship. Trying two parts here
/// never reserves hardware, changes a quote, or touches a captain's save.
struct ShipPlanDock {
    let station: StationDefinition
    let state: GameState
}

struct ShipPlansButton: View {
    let hull: ShipHullDefinition
    var ship: ShipState?
    var paint: ShipLivery?
    let catalog: GameCatalog
    var dock: ShipPlanDock?
    var compact = false
    @State private var presented = false
    /// The fit chosen in the plans and the ship it was chosen for, handed to
    /// the workshop once the plans have closed.
    @State private var proposal: (ship: ShipID, fit: ShipPlanFit)?
    @Environment(\.openRefit) private var openRefit
    @Environment(\.consoleSound) private var console
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if hull.design.plan != nil {
            Button {
                console()
                presented = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "square.3.layers.3d")
                    if !compact { Text("Ship plans") }
                }
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(PortPalette.instrumentBlue)
                .padding(.horizontal, compact ? 6 : 11)
                .frame(minWidth: 32, minHeight: 30)
                .background(PortPalette.deepSteel.opacity(0.94), in: ClippedPlate(cut: 5))
                .overlay { ClippedPlate(cut: 5).stroke(PortPalette.instrumentBlue.opacity(0.48)) }
                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.console)
            .accessibilityLabel("Inspect \(hull.displayName) ship plans")
            .accessibilityIdentifier("plans.open")
            .help("Compare builds and explore the \(hull.displayName) cutaway")
            // Over the dimmed game, sized by this window. The plans bring
            // their own header and close key.
            .gameWorkspace(isPresented: $presented, onDismiss: handOff) {
                GameWorkspace("\(hull.displayName) ship plans", department: "Ship plans", showsHeader: false,
                              identifier: "plans.workspace") {
                    plans
                        // The host draws this with the window's environment.
                        .environment(\.consoleSound, console)
                        .environment(\.dynamicTypeSize, typeSize)
                }
            }
        }
    }

    private var plans: some View {
        ShipPlans(hull: hull, ship: ship, paint: paint, catalog: catalog, dock: dock, review: { id, fit in
            // A repeated click asks for the same fit on the same ship.
            proposal = (id, fit)
            presented = false
        })
    }

    // Runs once the plans have closed, for whatever closed them. Only a
    // fit the captain sent to the workshop opens it.
    private func handOff() {
        defer { proposal = nil }
        if let proposal, proposal.ship == ship?.id { openRefit?.open(proposal.ship, proposal.fit) }
    }
}

extension ShipPlanFit {
    static func builds(_ model: ShipHullDefinition) -> [Self] {
        let systems: [ShipSystem?] = [nil] + model.systems
        let utilities: [UtilityFitting?] = [nil] + UtilityFitting.allCases
        return systems.flatMap { system in utilities.map { Self(system: system, utility: $0) } }
    }

    var name: String {
        let labels = [system?.spec.name, utility?.title].compactMap { $0 }
        return labels.isEmpty ? "Stock" : labels.joined(separator: " + ")
    }

    /// List cost for a factory hull. The workshop separately quotes actual
    /// discounts, locker inventory and any rigging already paid for.
    func newCost(on hull: ShipHullDefinition) -> (parts: Int, rigging: Int) {
        let price = hull.rigging(for: nil)
        let hardware = (system?.spec.price ?? 0) + (utility == nil ? 0 : UtilityFitting.price)
        return (hardware, (system == nil ? 0 : price.system) + (utility == nil ? 0 : price.utility))
    }
}

struct ShipPlans: View {
    enum Page: String, CaseIterable { case exterior = "Exterior", deck = "Cutaway", builds = "Builds", scale = "To scale" }

    let hull: ShipHullDefinition
    var ship: ShipState?
    var paint: ShipLivery?
    let catalog: GameCatalog
    var dock: ShipPlanDock?
    /// Open the workshop on this fit for the ship it was drawn for.
    var review: ((ShipID, ShipPlanFit) -> Void)?
    @State var page: Page = .exterior
    @State var room: ShipDesign.Room?
    @State private var viewing: ShipHullID?
    @State private var drafts: [ShipHullID: ShipPlanFit] = [:]
    @State private var atDock = false
    @State private var comparing = false
    @Environment(\.gameDismiss) private var dismiss
    @Environment(\.consoleSound) private var console
    @Environment(\.dynamicTypeSize) private var type

    private var model: ShipHullDefinition { viewing.flatMap { catalog.hulls[$0] } ?? hull }
    private var original: ShipState {
        if model.id == hull.id, let ship { return ship }
        return model.stockShip(id: ShipID(rawValue: "plan." + model.id.rawValue), serial: 0)
    }
    private var initial: ShipPlanFit { .init(system: original.system, utility: original.fitting) }
    private var selection: ShipPlanFit { drafts[model.id] ?? initial }
    private var fit: ShipPlanFit { comparing ? .stock : selection }
    private var preview: ShipState { fit.applying(to: original) }
    private var color: ShipLivery { model.id == hull.id ? paint ?? original.livery : .factory }
    private var fleet: [ShipHullDefinition] {
        catalog.hullsByPrice.filter { $0.design.plan != nil }
    }

    var body: some View {
        GeometryReader { proxy in
            let compact = proxy.size.width < 670 || type.isAccessibilitySize
            VStack(spacing: 0) {
                header(compact: compact)
                DockRule()
                if let plan = model.design.plan {
                    switch page {
                    case .scale:
                        FleetScale(fleet: fleet, selected: model.id, choose: selectModel)
                    case .builds:
                        ShipBuildGrid(hull: model, ship: original, paint: color, selected: selection) { build in
                            console()
                            drafts[model.id] = build
                            page = .exterior
                        }
                    case .exterior, .deck:
                        detail(plan, compact: compact, size: proxy.size)
                    }
                }
            }
            .onChange(of: page) { _, _ in room = nil; comparing = false }
        }
        .foregroundStyle(PortPalette.ink)
        // The first Escape leaves a room; the next closes the plans.
        .gameWorkspaceClaimsEscape(room != nil)
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) {
            if room != nil { console(); room = nil } else { dismiss() }
        }
    }

    private func selectModel(_ id: ShipHullID) {
        console()
        viewing = id
        room = nil
        comparing = false
        atDock = false
        if page == .scale { page = .exterior }
    }

    private func header(compact: Bool) -> some View {
        let layout = compact ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 18))
        return layout {
            HStack(spacing: 12) {
                BuilderMark(builder: model.builder).frame(width: 32, height: 24)
                Menu {
                    ForEach(catalog.builders, id: \.self) { builder in
                        Section(builder.rawValue) {
                            ForEach(fleet.filter { $0.builder == builder }) { other in
                                Button { selectModel(other.id) } label: {
                                    if model.id == other.id {
                                        Label(other.displayName, systemImage: "checkmark")
                                    } else { Text(other.displayName) }
                                }
                            }
                        }
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 7) {
                            Text(model.displayName).font(.system(size: 23, weight: .bold, design: .rounded))
                            Image(systemName: "chevron.down").font(.caption.bold()).foregroundStyle(PortPalette.instrumentBlue)
                        }
                        InstrumentLabel(model.role, tone: model.builder.livery)
                    }
                    .lineLimit(1).minimumScaleFactor(0.78)
                    .frame(minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .menuStyle(.button).buttonStyle(.console).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Ship model, \(model.displayName)")
                Spacer(minLength: 2)
                if compact { close }
            }
            Selector(choices: Page.allCases, selection: $page, key: { "plans.page.\($0)" }) { $0.rawValue }
                .frame(maxWidth: compact ? .infinity : 486)
            if !compact { close }
        }
        .padding(.horizontal, compact ? 13 : 22).padding(.vertical, compact ? 8 : 13)
    }

    private var close: some View {
        CloseKey(handlesEscape: room == nil, panel: "ship plans", action: { dismiss() })
            .accessibilityIdentifier("plans.close")
    }

    private func detail(_ plan: ShipDesign.Plan, compact: Bool, size: CGSize) -> some View {
        let deck = page == .deck
        let allowance: CGFloat = compact ? 390 : deck ? 224 : 335
        let available = max(compact ? 225 : 242, size.height - allowance)
        let paired = !compact && available - size.width * 0.52 > 172
        let height = paired ? max(256, available * 0.53) : min(size.width * (compact ? 0.72 : 0.59), available)
        return ScrollView {
            VStack(spacing: 0) {
                ZStack {
                    if atDock, !deck, let dock {
                        BerthPanorama(station: dock.station, asset: model.asset, state: dock.state, ship: preview,
                                      design: model.design, catalog: catalog, paint: color)
                    } else {
                        ShipPlanDrawing(hull: model, plan: plan, ship: preview, paint: color, cutaway: deck,
                                        room: $room)
                    }
                }
                .frame(height: height).clipped()
                .overlay(alignment: .top) { drawingTools(plan, compact: compact) }
                DockRule()
                if deck {
                    roomIndex(plan, compact: compact)
                } else {
                    performance(plan, compact: compact)
                    DockRule()
                    controls(plan, compact: compact)
                }
                if paired {
                    companion(height: available - height, showDeck: !deck)
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .id(page)
    }

    // Tall windows have room for both synchronized sides of the drawing.
    private func companion(height: CGFloat, showDeck: Bool) -> some View {
        let label = showDeck ? "Explore rooms" : "View exterior"
        return Button {
            console()
            atDock = false
            page = showDeck ? .deck : .exterior
        } label: {
            ShipPortrait(finish: ShipFinish(model, ship: preview, paint: color, cutaway: showDeck))
                .padding(.horizontal, 18).padding(.top, 36).padding(.bottom, 9)
                .frame(maxWidth: .infinity).frame(height: height)
                .background(PortPalette.deepSteel)
                .overlay(alignment: .top) {
                    HStack {
                        InstrumentLabel(showDeck ? "Cutaway" : "Exterior")
                        Spacer()
                        Label(label, systemImage: "arrow.up.right")
                            .font(.callout.bold()).foregroundStyle(PortPalette.instrumentBlue)
                    }
                    .padding(.horizontal, 20).padding(.top, 13)
                }
                .overlay(alignment: .top) { DockRule() }.contentShape(Rectangle())
        }
        .buttonStyle(.console).accessibilityLabel(label)
        .help(showDeck ? "Inspect the rooms on this deck." : "See the exterior with the same fittings.")
    }

    private func drawingTools(_ plan: ShipDesign.Plan, compact: Bool) -> some View {
        HStack(spacing: 10) {
            InstrumentLabel(room?.title ?? fit.name, tone: PortPalette.ink)
                .padding(.horizontal, 9).padding(.vertical, 5)
                .background(PortPalette.deepSteel.opacity(0.88), in: ClippedPlate(cut: 4))
                .lineLimit(1).minimumScaleFactor(0.7)
            Spacer(minLength: 0)
            if page == .deck {
                if room != nil {
                    tool("Full deck", "arrow.down.right.and.arrow.up.left") { room = nil }
                } else {
                    InstrumentLabel("\(plan.rooms.count) rooms", tone: PortPalette.secondaryInk)
                }
            } else {
                if selection != .stock {
                    tool(comparing ? "Show build" : "Stock", "arrow.left.arrow.right", active: comparing) {
                        comparing.toggle()
                    }
                }
                if dock != nil {
                    tool(atDock ? "Plans" : "At dock", atDock ? "viewfinder" : "building.2", active: atDock) {
                        atDock.toggle()
                    }
                }
            }
        }
        .padding(.horizontal, compact ? 9 : 17).padding(.top, 4)
    }

    private func tool(_ title: String, _ icon: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button { console(); action() } label: {
            Label(title, systemImage: icon).font(.caption.bold())
                .foregroundStyle(active ? PortPalette.brass : PortPalette.instrumentBlue)
                .padding(.horizontal, 10).frame(height: 29)
                .background(PortPalette.deepSteel.opacity(0.92), in: ClippedPlate(cut: 4))
                .overlay { ClippedPlate(cut: 4).stroke(PortPalette.seam) }
                .frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.console)
    }

    private func performance(_ plan: ShipDesign.Plan, compact: Bool) -> some View {
        HStack(spacing: 0) {
            metric("Hold", "\(preview.cargoCapacity)", delta: preview.cargoCapacity - model.hold)
            metric("Tank", "\(preview.fuelCapacity)", delta: preview.fuelCapacity - model.tank)
            metric("Fuel rate", "\(100 - (fit.system?.spec.saving ?? 0))%")
            metric("Guests", "\(model.passengerSeats(on: preview))", delta: model.passengerSeats(on: preview) - model.passengerSeats)
            if !compact { metric("Length", "≈ \(plan.metres) m") }
        }
        .padding(.vertical, 11).background(PortPalette.deepSteel)
    }

    private func metric(_ label: String, _ value: String, delta: Int = 0) -> some View {
        VStack(spacing: 4) {
            InstrumentLabel(label)
            HStack(spacing: 5) {
                Text(value).font(.system(.headline, design: .monospaced, weight: .bold))
                if delta != 0 {
                    Text(delta > 0 ? "+\(delta)" : "\(delta)")
                        .font(.system(.caption, design: .monospaced, weight: .bold))
                        .foregroundStyle(delta > 0 ? PortPalette.good : PortPalette.warning)
                }
            }
        }.lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity)
    }

    private func controls(_ plan: ShipDesign.Plan, compact: Bool) -> some View {
        let system = fit.system.flatMap { plan.systems[$0] }
        let utility = fit.utility.flatMap { plan.utilities[$0] }
        let layout = compact ? AnyLayout(VStackLayout(spacing: 16)) : AnyLayout(HStackLayout(alignment: .top, spacing: 25))
        let systems: [ShipSystem?] = [nil] + model.systems
        let utilities: [UtilityFitting?] = [nil] + UtilityFitting.allCases
        let price = fit.newCost(on: model)
        return VStack(alignment: .leading, spacing: 10) {
            layout {
                VStack(alignment: .leading, spacing: 7) {
                    InstrumentLabel("Builder  /  \(system?.name ?? model.builder.rawValue)", tone: model.builder.livery)
                    if systems.count > 3 {
                        ConsoleMenu("Builder", selection: choice(\.system), choices: systems) { $0?.spec.name ?? "Standard" }
                    } else {
                        Selector(choices: systems, selection: choice(\.system)) { $0?.spec.name ?? "Standard" }
                    }
                    if let part = fit.system { Text(part.spec.effects).foregroundStyle(PortPalette.ink) }
                    if let note = system?.note { Text(note) }
                    else if fit.system == nil { Text(model.description) }
                }
                VStack(alignment: .leading, spacing: 7) {
                    InstrumentLabel("Utility  /  \(utility?.name ?? "Unfitted")", tone: PortPalette.instrumentBlue)
                    Selector(choices: utilities, selection: choice(\.utility)) { item in
                        switch item {
                        case .freightRack: "Freight rack"
                        case .auxiliaryTank: "Aux tank"
                        case nil: "Empty"
                        }
                    }
                    Text(utility?.note ?? plan.story)
                }
            }.font(.callout).foregroundStyle(PortPalette.secondaryInk).fixedSize(horizontal: false, vertical: true)
            DockRule()
            if !model.equipmentLabel(on: preview).isEmpty {
                AccountLine("Specialist work", model.equipmentLabel(on: preview))
            }
            if let dock, let owned, let review, !comparing {
                let flow = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) :
                    AnyLayout(HStackLayout(spacing: 12))
                flow {
                    HStack(spacing: 9) {
                        if fit == ShipPlanFit(owned) {
                            Text("As fitted  ·  \(owned.displayName)")
                        } else if let quote = try? dock.state.outfitQuote(fit, for: owned.id, catalog: catalog) {
                            Text("Refit  ·  \(quote.cost.credits)")
                            if quote.rigging > 0 && !compact {
                                Text("Includes \(quote.rigging.credits) rigging").foregroundStyle(PortPalette.secondaryInk)
                            }
                        } else {
                            Text("Check requirements in the workshop")
                        }
                        Spacer(minLength: 0)
                        if selection != initial { reset }
                    }
                    Button { console(); review(owned.id, fit) } label: {
                        Label("Open in refit", systemImage: "wrench.and.screwdriver")
                    }
                    .buttonStyle(StationKeyStyle(primary: true))
                    .frame(maxWidth: compact ? .infinity : 204)
                    .accessibilityIdentifier("plans.refit")
                }
                .font(.callout.weight(.semibold)).foregroundStyle(PortPalette.brass)
            } else {
                HStack(spacing: 8) {
                    if fit == .stock {
                        Text("Hull list price  ·  \(model.price.credits)")
                    } else if price.rigging > 0 {
                        Text("New fit  ·  \((price.parts + price.rigging).credits)  ·  \(price.parts.credits) parts + \(price.rigging.credits) rigging")
                    } else {
                        Text("New fit  ·  \(price.parts.credits)  ·  Rigging included")
                    }
                    Spacer(minLength: 5)
                    if selection != initial || comparing { reset }
                    else { InstrumentLabel("Preview").frame(minHeight: 44) }
                }.font(.callout.weight(.semibold)).foregroundStyle(PortPalette.brass)
            }
        }.padding(.horizontal, compact ? 14 : 23).padding(.top, 16).padding(.bottom, 9)
    }

    private var owned: ShipState? {
        guard model.id == hull.id, let ship, let dock,
              let actual = dock.state.player.ownedShips[ship.id], actual.hull == model.id,
              dock.state.player.currentStation == dock.station.id,
              dock.state.position(of: ship.id)?.station == dock.station.id else { return nil }
        return actual
    }

    private var reset: some View {
        tool("Reset", "arrow.counterclockwise") {
            drafts[model.id] = nil
            comparing = false
        }
    }

    private func choice<Value>(_ key: WritableKeyPath<ShipPlanFit, Value>) -> Binding<Value> {
        Binding(get: { fit[keyPath: key] }, set: { value in
            var next = fit
            next[keyPath: key] = value
            drafts[model.id] = next
            comparing = false
        })
    }

    private func roomIndex(_ plan: ShipDesign.Plan, compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            let count = compact ? min(3, plan.rooms.count) : plan.rooms.count
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 7), count: count), spacing: 7) {
                ForEach(plan.rooms.indices, id: \.self) { index in
                    let item = plan.rooms[index]
                    Button {
                        console()
                        room = room == item ? nil : item
                    } label: {
                        HStack(spacing: 6) {
                            Text("\(index + 1)").font(.system(.caption, design: .monospaced, weight: .bold))
                                .foregroundStyle(PortPalette.brass)
                            Text(item.title).font(.callout.bold()).lineLimit(2).minimumScaleFactor(0.76)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(room == item ? PortPalette.selected : PortPalette.deepSteel, in: ClippedPlate(cut: 4))
                        .overlay { ClippedPlate(cut: 4).stroke(room == item ? PortPalette.brass : PortPalette.seam) }
                        .contentShape(Rectangle())
                    }.buttonStyle(.console)
                        .accessibilityIdentifier("plans.room.\(index)")
                        .consoleHelp(room == item ? "Return to the full deck." : item.note)
                        .accessibilityAddTraits(room == item ? .isSelected : [])
                }
            }
            Text(room?.note ?? plan.story).font(.body).foregroundStyle(PortPalette.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(compact ? 13 : 21)
        .frame(maxWidth: 1050, alignment: .leading)
    }
}
