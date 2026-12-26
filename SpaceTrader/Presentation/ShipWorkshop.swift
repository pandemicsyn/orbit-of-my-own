import GameCore
import SwiftUI

/// The selected serial owns the entire detail pane, including all preview
/// state. Selecting another hull discards unconfirmed drafts.
struct ShipWorkshop: View {
    let harbor: Harbor
    let ship: ShipState
    let hull: ShipHullDefinition
    let station: StationDefinition

    private var page: WorkshopPage { harbor.navigation.workshop }
    private var selection: Binding<WorkshopPage> {
        Binding(get: { harbor.navigation.workshop }, set: { harbor.navigation.workshop = $0 })
    }
    @State private var service = false
    private var here: Bool { station.id == harbor.port }
    private var active: Bool { harbor.player.activeShip == ship.id }
    private var catalog: GameCatalog { harbor.catalog }
    private var name: String { catalog.portName(station.id) }
    private var locked: Bool { harbor.state.orders.active != nil }

    var body: some View {
        VStack(spacing: 0) {
            Selector(choices: here ? WorkshopPage.allCases : [.berth, .log], selection: selection) { $0.rawValue }
                .padding(.horizontal, harbor.inset).padding(.vertical, harbor.landscape ? 4 : 9)
            if locked && (page == .livery || page == .refit) {
                Text("Cancel active orders to change this ship. Previews are still available.")
                    .font(.callout).foregroundStyle(PortPalette.warning).padding(.horizontal, harbor.inset)
            }
            switch page {
            case .livery:
                LiveryEditor(harbor: harbor, ship: ship, hull: hull, locked: locked)
            case .refit:
                ShipRefit(harbor: harbor, ship: ship, hull: hull, service: service, locked: locked)
                    .onDisappear { service = false }
            case .berth, .log:
                harbor.panelLayout {
                    WorkPane {
                        if page == .log {
                            ShipLogbook(ship: ship, hull: hull, catalog: catalog).padding(harbor.inset)
                        } else { overview }
                    }.id(page)
                    operations
                }
            }
        }
    }

    private var overview: some View {
        VStack(spacing: 0) {
            HarborArt(station: station, asset: hull.asset, state: harbor.state, ship: ship, hull: hull, catalog: catalog,
                      caption: "\(name)   /   \(active ? "In command" : "Parked")", height: harbor.heroHeight)
            VStack(alignment: .leading, spacing: 14) {
                ShipPlate(hull: hull, name: ship.displayName)
                ShipGauges(ship: ship, catalog: catalog)
                SeriesNote(hull: hull, now: harbor.state.currentTime, catalog: catalog)
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            InstrumentLabel("Condition")
                            Spacer()
                            Text("\(ship.condition)%").font(.system(.callout, design: .monospaced, weight: .bold))
                        }
                        ResourceGauge(value: ship.condition, capacity: 100,
                                      color: ship.fuelPenalty > 0 ? PortPalette.warning : PortPalette.good)
                        Text(ship.efficiencyLabel)
                            .font(.caption.bold()).foregroundStyle(ship.fuelPenalty > 0 ? PortPalette.warning : PortPalette.secondaryInk)
                    }
                    if here, ship.condition < 100 {
                        Button { service = true; harbor.navigation.workshop = .refit } label: {
                            Label("Service · \(hull.serviceCost(at: ship.condition, on: harbor.state.currentTime).credits)", systemImage: "wrench.and.screwdriver")
                                .lineLimit(1).minimumScaleFactor(0.8)
                        }
                        .buttonStyle(StationKeyStyle()).frame(maxWidth: 208)
                        .accessibilityIdentifier("hangar.service")
                        .consoleHelp("Inspect the cost of restoring hull condition.")
                    }
                }
                if !here, let ticket = harbor.options[station.id]?.cheapest {
                    BerthWorkView(harbor: harbor, ship: ship, ticket: ticket)
                }
                DockRule()
                AccountLine("Registry", ship.registration)
                if let edition = ship.record.edition { AccountLine("Factory plate", edition.title, color: PortPalette.keyLight) }
                AccountLine("Paint", ship.livery.title)
                AccountLine("Builder mount", ship.system.map { "\($0.spec.name) · \($0.spec.category)" } ?? "Factory")
                AccountLine("Utility slot", ship.fitting?.title ?? "Empty")
                AccountLine("Trade value", hull.tradeValue(at: ship.condition, on: harbor.state.currentTime).credits, color: PortPalette.good)
                let services = hull.equipmentLabel(on: ship)
                if !services.isEmpty {
                    AccountLine("Specialist work", services)
                }
                if let bay = ship.configuration.bay {
                    AccountLine("Reserved for \(catalog.bayLabel(bay))", "\(bay.capacity) units")
                }
                if !ship.lots.isEmpty {
                    ForEach((try? ship.manifest()) ?? [], id: \.commodity) { lot in
                        HStack {
                            CommodityIcon(id: lot.commodity, size: 27)
                            AccountLine("\(lot.quantity) × \(catalog.good(lot.commodity))", "Cost \(lot.cost.credits)")
                        }
                    }
                } else {
                    AccountLine("Cargo", "Empty")
                }
            }.padding(harbor.inset)
        }
    }

    private var operations: some View {
        HarborAction(harbor: harbor) {
            if locked && here {
                Text("Finish or cancel active orders before changing command.")
                    .font(.callout).foregroundStyle(PortPalette.warning)
            }
            if active {
                HStack(spacing: 10) {
                    Button("Park ship") { _ = harbor.send(.park(ship: ship.id)) }
                        .buttonStyle(StationKeyStyle()).disabled(locked)
                        .accessibilityIdentifier("hangar.park")
                        .consoleHelp("Leave this ship here with its fuel and cargo. You can travel by Starliner.")
                    Button("Return to ship") { harbor.leave(.market) }
                        .buttonStyle(StationKeyStyle(primary: true))
                }
            } else if here {
                Button("Board \(ship.displayName) · Free") {
                    if harbor.send(.board(ship: ship.id)) {
                        harbor.leave(harbor.state.dockedReceipt?.remaining.isEmpty == false ? .ledger : .market)
                    }
                }.buttonStyle(StationKeyStyle(primary: true)).disabled(locked).accessibilityIdentifier("hangar.board")
                    .consoleHelp(locked ? "Finish or cancel active orders before switching ships." : "Make this your active ship at this port.")
            } else if let ticket = harbor.options[station.id]?.cheapest {
                Button("\(ticket.standby ? "Standby" : "Book passage") to \(name) · \(ticket.charge.credits)") {
                    harbor.passage(station.id)
                }.buttonStyle(StationKeyStyle(primary: true)).accessibilityIdentifier("hangar.passage")
                    .consoleHelp("Find a passenger service to this ship’s station.")
            }
        }
    }
}

extension ShipState {
    var efficiencyLabel: String {
        fuelPenalty > 0 ? "+\(fuelPenalty)% fuel rate from wear" : "No wear penalty"
    }
}

extension ShipPlanFit {
    var equipmentNames: String {
        [system?.spec.name, utility?.title].compactMap { $0 }.joined(separator: " + ")
    }
}

private extension ShipRecord.Transfer.Kind {
    var title: String {
        switch self {
        case .commissioned: "New"
        case .purchased: "Bought used"
        case .traded: "Traded in"
        case .repurchased: "Bought back"
        }
    }
}

struct ShipLogbook: View {
    let ship: ShipState
    let hull: ShipHullDefinition
    let catalog: GameCatalog
    var sale = false
    private var record: ShipRecord { ship.record }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 14) {
                ShipPortrait(finish: ShipFinish(hull, ship: ship)).frame(width: 102, height: 71)
                VStack(alignment: .leading, spacing: 3) {
                    Text(ship.displayName).font(.title2.bold())
                    InstrumentLabel("\(hull.displayName)   /   \(ship.registration)")
                }
            }
            if let edition = record.edition {
                Label(edition.title + " · system mount prepared", systemImage: "seal.fill")
                    .font(.callout.bold()).foregroundStyle(PortPalette.keyLight)
            }
            SectionLabel("Lifetime record", detail: ship.livery.title)
            HStack(spacing: 8) {
                reading("Voyages", record.lifetime.voyages.formatted())
                reading("Hold units", record.lifetime.hauled.formatted())
                reading("Revenue", record.lifetime.revenue.credits)
            }
            AccountLine("Lifetime voyage net", record.lifetime.net.netText, color: record.lifetime.net.netColor)
            if record.previous.voyages > 0 && (!sale || record.captain.voyages > 0) {
                DockRule()
                SectionLabel("Under your command", detail: "\(record.captain.voyages) flights")
                AccountLine("Hold units hauled", record.captain.hauled.formatted())
                AccountLine("Freight revenue", record.captain.revenue.credits)
                AccountLine("Voyage net", record.captain.net.netText, color: record.captain.net.netColor)
            }
            if !sale || record.serviceSpend > 0 { AccountLine("Overhauls", (-record.serviceSpend).credits) }
            DockRule()
            AccountLine("Former owners", record.formerOwners.isEmpty ? "First registration" : record.formerOwners.joined(separator: " → "))
            if let survey = record.survey {
                Label(survey, systemImage: "checkmark.seal").font(.callout).foregroundStyle(PortPalette.instrumentBlue)
            }
            if !record.transfers.isEmpty {
                SectionLabel("Title history", detail: "Latest \(record.transfers.count)")
                ForEach(Array(record.transfers.enumerated()), id: \.offset) { _, entry in
                    VStack(alignment: .leading, spacing: 4) {
                        AccountLine(entry.kind.title + " · " + catalog.portName(entry.station), entry.price.credits)
                        let parts = entry.equipment.equipmentNames
                        InstrumentLabel(GameTimeText.day(entry.at) + "  /  " + (parts.isEmpty ? "Stock" : parts))
                    }
                }
            }
            if !record.entries.isEmpty {
                SectionLabel("Registry & service", detail: "Latest \(record.entries.count)")
                ForEach(Array(record.entries.enumerated()), id: \.offset) { _, entry in
                    HStack(spacing: 11) {
                        Rectangle().fill(hull.builder.livery).frame(width: 3)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(entry.note).font(.callout.weight(.medium))
                            InstrumentLabel("\(GameTimeText.day(entry.at))   /   \(catalog.portName(entry.station))")
                        }
                    }
                }
            }
            Text("Voyage net includes sold cargo costs, fuel burned and fees. Ship purchases, equipment and service are separate.")
                .font(.caption).foregroundStyle(PortPalette.secondaryInk)
        }
    }

    private func reading(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            InstrumentLabel(label)
            Text(value).font(.system(size: 19, weight: .bold, design: .monospaced)).foregroundStyle(PortPalette.ink)
        }.lineLimit(1).minimumScaleFactor(0.62).frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct LiveryEditor: View {
    let harbor: Harbor
    let ship: ShipState
    let hull: ShipHullDefinition
    let locked: Bool
    @State private var name: String
    @State private var paint: ShipLivery
    @State private var applied = false
    @FocusState private var typing: Bool

    init(harbor: Harbor, ship: ShipState, hull: ShipHullDefinition, locked: Bool) {
        self.harbor = harbor
        self.ship = ship
        self.hull = hull
        self.locked = locked
        _name = State(initialValue: ship.displayName)
        _paint = State(initialValue: ship.livery)
    }

    private var valid: String? { try? ShipState.registeredName(name) }
    private var changed: Bool { valid != ship.displayName || paint != ship.livery }

    var body: some View {
        harbor.panelLayout {
            WorkPane {
                VStack(alignment: .leading, spacing: 16) {
                    InspectionBay(harbor: harbor, ship: ship, hull: hull, paint: paint, detail: paint.title,
                                  height: min(278, max(142, min(harbor.heroHeight, harbor.height * 0.32))))
                        .onTapGesture { typing = false }
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            InstrumentLabel("Registered name")
                            Spacer()
                            InstrumentLabel("\(name.count) / 22", tone: valid == nil ? PortPalette.warning : PortPalette.secondaryInk)
                        }
                        HStack {
                            TextField("Ship name", text: $name)
                                .textFieldStyle(.plain).font(.system(size: 22, weight: .bold, design: .rounded))
                                .focused($typing).disableAutocorrection(true)
                                .onSubmit { typing = false }
                                .accessibilityIdentifier("hangar.name")
                            Button { name = ""; typing = true } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(PortPalette.secondaryInk)
                                    .frame(width: 42, height: 44)
                            }.buttonStyle(.console).accessibilityLabel("Clear ship name")
                        }.padding(.leading, 12)
                            .background(PortPalette.deepSteel, in: ClippedPlate(cut: 5))
                            .overlay { ClippedPlate(cut: 5).stroke(typing ? PortPalette.brass : PortPalette.seam) }
                        if valid == nil {
                            Text("Use 1–22 letters or numbers. Spaces, dots, apostrophes and dashes are allowed.")
                                .font(.caption).foregroundStyle(PortPalette.warning)
                        }
                        SectionLabel("Hull paint", detail: paint.title)
                        let room = harbor.width - (harbor.narrow ? 0 : harbor.listWidth) - 2 * harbor.inset
                        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: room >= 680 ? 8 : 4)
                        LazyVGrid(columns: columns, spacing: 9) {
                            ForEach(ShipLivery.allCases, id: \.self) { option in
                                swatch(option)
                            }
                        }
                        Text("The registry number stays with this hull. Names and paint are free at any local berth.")
                            .font(.callout).foregroundStyle(PortPalette.secondaryInk)
                    }.padding(.horizontal, harbor.inset).padding(.bottom, 18)
                }
            }
            HarborAction(harbor: harbor) {
                HStack(spacing: 9) {
                    Button("Revert") {
                        name = ship.displayName
                        paint = ship.livery
                        typing = false
                    }.buttonStyle(StationKeyStyle()).disabled(!changed)
                    Button {
                        guard let valid else { return }
                        typing = false
                        if harbor.send(.customize(ship: ship.id, name: valid, livery: paint)) {
                            name = valid
                            applied = true
                        }
                    } label: {
                        Label(applied && !changed ? "Saved" : "Apply · Free", systemImage: "checkmark")
                    }.buttonStyle(StationKeyStyle(primary: true))
                        .accessibilityIdentifier("hangar.apply")
                        .consoleHelp("Register your new name and paint scheme.")
                        .disabled(!changed || valid == nil || locked)
                }
            }
        }
        .selectionSound(paint)
    }

    private func swatch(_ option: ShipLivery) -> some View {
        let chosen = paint == option
        return Button {
            paint = option
            typing = false
        } label: {
            VStack(spacing: 5) {
                ZStack {
                    ClippedPlate(cut: 5)
                        .fill(LinearGradient(colors: [option.swatch, option.swatch.opacity(0.73)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                    if option == .factory {
                        HStack(spacing: 5) {
                            ForEach(0..<3) { _ in Rectangle().fill(PortPalette.deepSteel.opacity(0.45)).frame(width: 9) }
                        }.rotationEffect(.degrees(30)).clipped()
                    }
                    if chosen {
                        Image(systemName: "checkmark").font(.system(size: 12, weight: .black))
                            .foregroundStyle(.white).frame(width: 21, height: 21)
                            .background(PortPalette.deepSteel, in: Circle())
                    }
                }.frame(height: 34)
                Text(option.title).font(.system(size: 13, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.68)
                    .foregroundStyle(chosen ? PortPalette.brass : PortPalette.secondaryInk)
            }.padding(5)
                .background(chosen ? PortPalette.selected : .clear, in: ClippedPlate(cut: 5))
                .overlay { ClippedPlate(cut: 5).stroke(chosen ? PortPalette.brass : PortPalette.seam) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.console).accessibilityLabel(option.title)
        .accessibilityIdentifier("paint.\(option.rawValue)")
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// The engineering view shares the actual dock renderer's hull finish.
/// Registration and the preview title stay outside the inspection area.
struct InspectionBay: View {
    let harbor: Harbor
    let ship: ShipState
    let hull: ShipHullDefinition
    var paint: ShipLivery?
    let detail: String
    let height: CGFloat
    var site: ShipDesign.Hardpoint?
    @State private var showSite = false

    var body: some View {
        ZStack {
            RadialGradient(colors: [hull.builder.livery.opacity(0.13), PortPalette.deepSteel],
                           center: .center, startRadius: 8, endRadius: height * 1.25)
            Canvas { context, size in
                var grid = Path()
                for x in stride(from: CGFloat(0), through: size.width / 2, by: 27) {
                    for shift in [-x, x] {
                        grid.move(to: CGPoint(x: size.width / 2 + shift, y: 0))
                        grid.addLine(to: CGPoint(x: size.width / 2 + shift, y: size.height))
                    }
                }
                for y in stride(from: CGFloat(0), through: size.height, by: 27) {
                    grid.move(to: CGPoint(x: 0, y: y))
                    grid.addLine(to: CGPoint(x: size.width, y: y))
                }
                context.stroke(grid, with: .color(PortPalette.instrumentBlue.opacity(0.09)), lineWidth: 0.7)
                var marks = Path()
                for x in [18.0, size.width - 18] {
                    for i in -5...5 {
                        let y = size.height / 2 + CGFloat(i) * 9
                        let length: CGFloat = i.isMultiple(of: 5) ? 11 : 5
                        marks.move(to: CGPoint(x: x, y: y))
                        marks.addLine(to: CGPoint(x: x + (x < 20 ? length : -length), y: y))
                    }
                }
                context.stroke(marks, with: .color(PortPalette.instrumentBlue.opacity(0.62)), lineWidth: 1)
            }
            ShipPortrait(finish: ShipFinish(hull, ship: ship, paint: paint))
                .overlay {
                    if showSite, let site, let plan = hull.design.plan {
                        HardpointGuide(site: site, plan: plan, color: PortPalette.brass)
                    }
                }
                .padding(.horizontal, 40).padding(.top, 31).padding(.bottom, 29)
                .shadow(color: .black.opacity(0.85), radius: 6, y: 7)
            VStack {
                HStack(spacing: 7) {
                    BuilderMark(builder: hull.builder).frame(width: 20, height: 13)
                    InstrumentLabel(hull.displayName, tone: hull.builder.livery)
                    Spacer()
                    InstrumentLabel(detail, tone: PortPalette.ink)
                }
                Spacer()
                HStack {
                    ShipPlansButton(hull: hull, ship: ship, paint: paint, catalog: harbor.catalog,
                                    dock: .init(station: harbor.station, state: harbor.state), compact: height < 150)
                        .padding(.vertical, -10)
                    Spacer()
                    if let site {
                        Button { showSite.toggle() } label: {
                            Label(site.name, systemImage: showSite ? "scope" : "viewfinder")
                                .font(.caption.bold())
                                .foregroundStyle(showSite ? PortPalette.brass : PortPalette.instrumentBlue)
                                .padding(.vertical, 12)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.console)
                        .padding(.vertical, -12)
                        .help(showSite ? "Hide the hardpoint markers" : "Show the hardpoint on the ship")
                        .accessibilityLabel("Locate \(site.name)")
                        .accessibilityValue(showSite ? "Highlighted" : "Hidden")
                        .accessibilityIdentifier("refit.hardpoint")
                    }
                }
            }.padding(.horizontal, 15).padding(.vertical, 10).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity).frame(height: height).background(PortPalette.deepSteel)
        .overlay(alignment: .bottom) { DockRule() }
    }
}
