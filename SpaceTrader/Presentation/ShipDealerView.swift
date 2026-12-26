import GameCore
import OrbitalMechanics
import SwiftUI

struct ShipDealerView: View {
    let harbor: Harbor
    private enum Inventory: String, CaseIterable { case local = "New", used = "Used", all = "All models" }
    private enum CatalogOrder: String, CaseIterable { case builder = "By builder", price = "By price" }
    @State private var inventory = Inventory.local
    @State private var order = CatalogOrder.builder
    @State private var selection: ShipHullID?
    @State private var usedSelection: ShipID?
    @State private var reveal: GameNavigation.DealerFocus?
    private var catalog: GameCatalog { harbor.catalog }
    private var grouped: Bool { inventory == .all && order == .builder }
    private var current: ShipHullDefinition? {
        if let selection, inventory != .local || harbor.localStock.contains(where: { $0.id == selection }) { return catalog.hulls[selection] }
        if inventory == .local { return harbor.localStock.first }
        return grouped ? harbor.builders.first?.models.first : harbor.models.first
    }
    private var used: [UsedShip] { harbor.state.usedShips(at: harbor.port, catalog: catalog) }

    private func reset() {
        selection = nil
        usedSelection = nil
    }

    var body: some View {
        ScrollViewReader { reader in
            exchange
                .onChange(of: reveal) { _, target in
                    guard let target else { return }
                    if !harbor.narrow { reader.scrollTo(target, anchor: .center) }
                    reveal = nil
                }
        }
    }

    private var exchange: some View {
        let listings = inventory == .used ? used : []
        let chosen = usedSelection.map { id in listings.first { $0.id == id } } ?? listings.first
        return HarborSplit(harbor: harbor, detailOpen: selection != nil || usedSelection != nil, back: reset) {
            VStack(alignment: .leading, spacing: 0) {
                Selector(choices: Inventory.allCases, selection: Binding(
                    get: { inventory }, set: { inventory = $0; reset() }
                )) { $0.rawValue }
                    .padding(.horizontal, 12).padding(.vertical, 10)
                if harbor.state.shipyardTripsRemaining > 0 {
                    ShipyardProgress(state: harbor.state)
                }
                if inventory == .used {
                    HarborLabel(title: "Used at \(harbor.location)", detail: "\(listings.count) listed")
                    ForEach(listings) { sale in
                        if let hull = catalog.hulls[sale.ship.hull] {
                            usedRow(sale, model: hull, selected: chosen?.id == sale.id)
                        }
                    }
                    Text("Dealer stock changes on \(GameTimeText.day(harbor.state.nextUsedRotation)). Your last three trade-ins at this port stay until bought back or replaced.")
                        .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                        .padding(.horizontal, 16).padding(.top, 12)
                } else if inventory == .all {
                    systemCatalog
                } else {
                    HarborLabel(title: "In stock at \(harbor.location)", detail: "Full tank")
                    ForEach(harbor.localStock) { hull in row(hull) }
                    if harbor.localStock.isEmpty {
                        Text("No factory sales here. Former dealers can still list used ships.")
                            .font(.callout).foregroundStyle(PortPalette.secondaryInk).padding(16)
                    }
                }
                VStack(alignment: .leading, spacing: 10) {
                    if let ship = harbor.player.boardedShip, let model = catalog.hulls[ship.hull] {
                        InstrumentLabel("Your ship", tone: PortPalette.instrumentBlue)
                        AccountLine(ship.displayName, "\(ship.cargoCapacity) hold · \(ship.fuelCapacity) tank")
                        AccountLine("Trade · \(ship.condition)% condition", model.tradeValue(at: ship.condition, on: harbor.state.currentTime).credits, color: PortPalette.good)
                        if !ship.lots.isEmpty {
                            Button("Review cargo before trade-in") { harbor.leave(.ship) }
                                .buttonStyle(StationKeyStyle())
                        }
                    } else {
                        Text("Board a local ship to trade it in. You can buy outright while on foot.")
                            .font(.callout).foregroundStyle(PortPalette.secondaryInk)
                    }
                    if inventory != .all {
                        Button { inventory = .all; reset() } label: {
                            Label("Browse all \(harbor.models.count) models", systemImage: "globe")
                        }.buttonStyle(StationKeyStyle())
                    }
                }.padding(16)
            }
        } detail: {
            if inventory == .used {
                if let chosen, let model = catalog.hulls[chosen.ship.hull] {
                    DealerSheet(harbor: harbor, model: model, listing: chosen).id(chosen.id)
                } else {
                    VStack(alignment: .leading, spacing: 16) {
                        Text(listings.isEmpty ? "All local stock sold" : "Listing expired").font(.title2.bold())
                        Text("Next stock arrives on \(GameTimeText.day(harbor.state.nextUsedRotation)).")
                            .font(.callout).foregroundStyle(PortPalette.secondaryInk)
                        Button(listings.isEmpty ? "Browse new ships" : "See current listings") {
                            if listings.isEmpty { inventory = .local }
                            reset()
                        }.buttonStyle(StationKeyStyle())
                    }.padding(harbor.inset)
                }
            } else if let current { DealerSheet(harbor: harbor, model: current, listing: nil).id(current.id) }
            else {
                VStack(alignment: .leading, spacing: 15) {
                    Text("Factory counter closed").font(.title2.bold())
                    Button("Browse local used ships") { inventory = .used; reset() }.buttonStyle(StationKeyStyle(primary: true))
                    Button("Find another dealer") { inventory = .all; reset() }.buttonStyle(StationKeyStyle())
                }.padding(harbor.inset)
            }
        }
        .onChange(of: harbor.navigation.dealerFocus, initial: true) { _, focus in
            guard let focus else { return }
            harbor.navigation.dealerFocus = nil
            let local = harbor.localStock.contains { $0.id == focus.model }
            inventory = focus.listing == nil ? (local ? .local : .all) : .used
            reveal = focus
            selection = focus.listing == nil ? focus.model : nil
            usedSelection = focus.listing
        }
        .selectionSound(selection)
        .selectionSound(usedSelection)
        .selectionSound(order)
    }

    @ViewBuilder private var systemCatalog: some View {
        HStack(spacing: 6) {
            InstrumentLabel("\(harbor.models.count) models", tone: PortPalette.secondaryInk)
            Spacer(minLength: 0)
            ConsoleMenu("Catalog order", value: order.rawValue, icon: "arrow.up.arrow.down") {
                ConsoleMenuChoices(title: "Catalog order", choices: CatalogOrder.allCases, selection: $order) { $0.rawValue }
            }
            .fixedSize()
            .accessibilityIdentifier("dealer.sort")
            .consoleHelp("Reorder the catalog to compare ships.")
        }
        .padding(.horizontal, 15).frame(minHeight: 44)
        .overlay(alignment: .bottom) { DockRule() }

        if grouped {
            ForEach(harbor.builders, id: \.builder) { group in
                HStack(spacing: 9) {
                    BuilderMark(builder: group.builder).frame(width: 22, height: 15)
                    InstrumentLabel(group.builder.rawValue, tone: group.builder.livery)
                        .lineLimit(1).minimumScaleFactor(0.75)
                }
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, minHeight: 37, alignment: .leading)
                .background(PortPalette.instrument)
                .overlay(alignment: .bottom) { DockRule() }
                .accessibilityAddTraits(.isHeader)
                ForEach(group.models) { hull in row(hull) }
            }
        } else {
            ForEach(harbor.models) { hull in row(hull) }
        }
    }

    private func usedRow(_ sale: UsedShip, model: ShipHullDefinition, selected: Bool) -> some View {
        let ship = sale.ship
        return VStack(spacing: 0) {
            Button { usedSelection = sale.id } label: {
                HStack(spacing: 10) {
                    ShipPortrait(finish: ShipFinish(model, ship: ship)).frame(width: 87, height: 59)
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(ship.displayName).font(.system(size: 16, weight: .bold))
                            Spacer(minLength: 1)
                            Text(sale.price.credits).font(.system(size: 14, weight: .bold, design: .monospaced))
                                .foregroundStyle(PortPalette.brass)
                        }
                        Text("\(model.displayName)  ·  \(ship.condition)%  ·  \(ship.fuel) fuel").font(.system(size: 13))
                            .foregroundStyle(PortPalette.secondaryInk)
                        let note = sale.isTradeIn ? "Buyback" : sale.isLeaseReturn ? "Lease return" : "\(ship.record.lifetime.voyages) flights"
                        let equipment = ShipPlanFit(ship)
                        InstrumentLabel(equipment == .stock ? note : note + " · " + equipment.equipmentNames,
                                        tone: sale.isTradeIn ? PortPalette.good : PortPalette.instrumentBlue)
                    }.lineLimit(1).minimumScaleFactor(0.74)
                    if harbor.narrow { Image(systemName: "chevron.right").font(.caption).foregroundStyle(PortPalette.brass) }
                }.padding(.horizontal, 13).padding(.vertical, 12).contentShape(Rectangle())
            }
            .buttonStyle(.console).modifier(SelectionRow(selected: !harbor.narrow && selected))
            .accessibilityIdentifier("used.\(sale.id.rawValue)")
            DockRule()
        }
        .id(GameNavigation.DealerFocus(model: model.id, listing: sale.id))
    }

    private func row(_ hull: ShipHullDefinition) -> some View {
        let status = hull.availability(at: harbor.state.currentTime)
        let ports = hull.showroomPorts(on: harbor.state.currentTime)
        let local = status.orderable && ports.contains(harbor.port)
        return VStack(spacing: 0) {
            Button { selection = hull.id } label: {
                HStack(spacing: 9) {
                    ShipPortrait(finish: ShipFinish(hull, ship: nil))
                        .frame(width: harbor.narrow ? 80 : 91, height: 57)
                        .shadow(color: .black.opacity(0.6), radius: 2, y: 3)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            if !grouped {
                                BuilderMark(builder: hull.builder)
                                    .frame(width: 16, height: 11)
                                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] }
                            }
                            Text(hull.displayName).font(.system(size: 17, weight: .bold))
                            Spacer(minLength: 0)
                            Text(status.orderable ? harbor.state.purchasePrice(for: hull).credits : status == .announced ? "Soon" : "Used only")
                                .font(.system(size: 14, weight: .bold, design: .monospaced))
                                .foregroundStyle(local ? PortPalette.brass : PortPalette.secondaryInk)
                        }.lineLimit(1).minimumScaleFactor(0.77)
                        Text(hull.role + (status == .standard ? (hull.passengerSeats > 0 ? "  ·  " + hull.seatLabel : "") : "  ·  " + status.caption))
                            .font(.system(size: 13)).foregroundStyle(PortPalette.secondaryInk)
                            .lineLimit(1).minimumScaleFactor(0.78)
                        Text(local ? "\(hull.hold) hold  ·  \(hull.tank) tank" :
                             ports.map(catalog.portName).joined(separator: "  /  "))
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(local ? PortPalette.good : PortPalette.instrumentBlue)
                    }
                    if harbor.narrow { Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(PortPalette.brass) }
                }
                .padding(.horizontal, 13).padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.console)
            .modifier(SelectionRow(selected: !harbor.narrow && current?.id == hull.id))
            .accessibilityIdentifier("dealer.\(hull.id.rawValue)")
            .consoleHelp("Inspect specifications, local stock and purchase requirements.")
            DockRule()
        }
        .id(GameNavigation.DealerFocus(model: hull.id, listing: nil))
    }
}

private struct ShipyardProgress: View {
    let state: GameState

    var body: some View {
        let complete = state.ledger.paidTrips
        let required = GameState.firstPurchaseTrips
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                InstrumentLabel("First purchase", tone: PortPalette.brass)
                Spacer()
                Text("\(complete) / \(required) paid trips")
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
            }
            ResourceGauge(value: complete, capacity: required, color: PortPalette.brass)
            Text("Deliver a job, sell cargo you hauled or finish a Belt run. Each trip counts once toward new and used ships.")
                .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(PortPalette.instrument)
        .overlay(alignment: .bottom) { DockRule() }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("dealer.progress")
    }
}

private struct DealerSheet: View {
    let harbor: Harbor
    let model: ShipHullDefinition
    let listing: UsedShip?
    @State private var selectedDealer: StationID?
    @State private var tradeIn = false
    @State private var includeParts = false
    private enum Page: String, CaseIterable { case specs = "Specifications", record = "History", route = "Route check" }
    @State private var page = Page.specs
    @State private var compareOwn = false
    private var showingTrial: Bool { page == .route }
    @State private var route = LoadSelection()
    private var split: Bool { listing != nil || harbor.height < 980 || harbor.narrow }
    private var name: String { listing?.ship.displayName ?? model.displayName }
    private var stock: ShipState { model.stockShip(id: ShipID(rawValue: "dealer.stock"), serial: 0) }
    @State private var confirmation: ShipPurchaseDecision.Review?
    private var catalog: GameCatalog { harbor.catalog }
    private var now: GameTime { harbor.state.currentTime }
    private var status: ShipAvailability { model.availability(at: now) }
    private var panoramaHeight: CGFloat {
        let limit = listing == nil ? harbor.heroHeight : min(192, harbor.heroHeight)
        guard !harbor.landscape else { return limit }
        // Keep the first row of figures above the fixed purchase controls.
        let controls: CGFloat = tradeIn && (active?.fittedCredit ?? 0) > 0 ? 574 : 522
        return min(limit, max(138, harbor.height - controls))
    }
    private var retired: Bool { status == .retired || status == .independent }
    private var ports: [StationID] { model.showroomPorts(on: now) }
    private var local: Bool { listing != nil || ports.contains(harbor.port) }
    private var dealer: StationID {
        if local { return harbor.port }
        if let selectedDealer, ports.contains(selectedDealer) { return selectedDealer }
        return ports.first ?? harbor.port
    }
    private var replacement: ShipHullDefinition? {
        guard retired, !model.isSuccessor, let id = model.production?.successor,
              let next = catalog.hulls[id], !next.factoryPorts(on: now).isEmpty else { return nil }
        return next
    }
    private var active: ShipState? { harbor.player.boardedShip }
    private var quote: ShipPurchase? {
        if let listing {
            return try? harbor.state.purchaseQuote(listing: listing.id, trading: tradeIn ? active?.id : nil,
                                                    includingEquipment: includeParts, catalog: catalog)
        }
        return try? harbor.state.purchaseQuote(for: model.id, trading: tradeIn ? active?.id : nil,
                                                    includingEquipment: includeParts, catalog: catalog)
    }

    var body: some View {
        harbor.panelLayout {
            WorkPane {
                VStack(alignment: .leading, spacing: 0) {
                    if split {
                        Selector(choices: listing == nil ? [.specs, .route] : Page.allCases, selection: $page) { $0.rawValue }
                            .padding(.horizontal, harbor.inset).padding(.vertical, 9)
                    }
                    // Unsplit, every page shows at once and the chosen one waits for a smaller window.
                    if page == .specs || !split, let station = catalog.stations[dealer] {
                        HarborArt(station: station, asset: model.asset, state: harbor.state,
                                  ship: listing?.ship ?? (model.isSuccessor ? stock : nil), hull: model, catalog: catalog,
                                  caption: "\(catalog.portName(dealer))   /   \(listing?.ship.registration ?? status.caption)",
                                  height: panoramaHeight)
                    }
                    VStack(alignment: .leading, spacing: 13) {
                        if page == .record, let listing {
                            ShipLogbook(ship: listing.ship, hull: model, catalog: catalog, sale: true)
                        } else if split && showingTrial {
                            HStack {
                                ShipPortrait(finish: ShipFinish(model, ship: listing?.ship)).frame(width: 86, height: 52)
                                ShipPlate(hull: model, name: name)
                            }
                        } else if let listing {
                            usedDetails(listing)
                        } else {
                            ShipPlate(hull: model, name: model.displayName)
                            HStack(spacing: 12) {
                                spec("Hold", "\(model.hold)", PortPalette.good)
                                spec("Tank", "\(model.tank)", PortPalette.instrumentBlue)
                                spec(retired ? "Last list" : harbor.state.purchasePrice(for: model) < model.price ? "Your rate" : "Price",
                                     retired ? model.price.credits : harbor.state.purchasePrice(for: model).credits, PortPalette.brass)
                            }
                            dealerRate
                            SeriesNote(hull: model, now: now, catalog: catalog)
                            Text(model.description).font(.callout).foregroundStyle(PortPalette.secondaryInk)
                            rigging
                            if !model.equipmentLabel.isEmpty {
                                AccountLine("Specialist work", model.equipmentLabel)
                            }
                            if let bay = model.bay {
                                AccountLine("\(bay.capacity) \(catalog.bayLabel(bay)) only", "\(model.hold - bay.capacity) general")
                            }
                            AccountLine(retired ? "Used at" : "Dealers", ports.map(catalog.portName).joined(separator: " / "))
                            if !model.systems.isEmpty {
                                AccountLine("Builder options", model.systems.map { $0.spec.name }.joined(separator: " / "))
                                    .consoleHelp(model.systems.map { "\($0.spec.name) · \($0.spec.effects)" }.joined(separator: "\n"))
                            }
                        }
                        LicenseStatus(store: harbor.store, model: model)
                        if !local, ports.count > 1 {
                            Selector(choices: ports, selection: Binding(get: { dealer }, set: { selectedDealer = $0 })) {
                                catalog.portName($0)
                            }
                        }
                        if showingTrial || !split {
                            DockRule()
                            routeCheck
                        }
                    }.padding(harbor.inset)
                }
            }.id(page)
            HarborAction(harbor: harbor) {
                if listing == nil && !status.orderable {
                    if retired, let local = harbor.state.usedShips(at: harbor.port, catalog: catalog)
                        .filter({ $0.ship.hull == model.id }).min(by: { $0.price < $1.price }) {
                        Button("Inspect used · \(local.price.credits)") {
                            harbor.navigation.showDealer(model.id, listing: local.id)
                        }.buttonStyle(StationKeyStyle(primary: true)).accessibilityIdentifier("dealer.usedLocal")
                    } else {
                        Label(retired ? "Used only · \(ports.map(catalog.portName).joined(separator: " / "))"
                              : "Orders open \(model.firstSale.map { GameTimeText.day($0) } ?? "soon")",
                              systemImage: retired ? "tag" : "calendar")
                            .font(.callout.bold()).foregroundStyle(PortPalette.brass).frame(minHeight: 44)
                    }
                } else if local && harbor.state.orders.active != nil {
                    Label("Finish or cancel active orders before buying a ship.", systemImage: "clock")
                        .font(.callout.bold()).foregroundStyle(PortPalette.warning).frame(minHeight: 44)
                } else if local {
                    purchase
                } else {
                    HStack(spacing: 8) {
                        if active != nil {
                            Button("Plan flight") { harbor.plan(PlannerIntent(destination: dealer)) }
                                .buttonStyle(StationKeyStyle())
                        }
                        Button("Starliner to \(catalog.portName(dealer))") { harbor.passage(dealer) }
                            .buttonStyle(StationKeyStyle(primary: true))
                            .accessibilityIdentifier("dealer.starliner")
                            .consoleHelp("Check fares to a station that sells this ship.")
                    }
                }
            }
        }
        .gameDialog(item: $confirmation) { review in
            ShipPurchaseDecision.dialog(review, harbor: harbor, model: model,
                                        current: local && harbor.state.orders.active == nil ? quote : nil) {
                // The terms the captain read, never a newer quote: the
                // dealer refuses them if anything has moved.
                if harbor.send(.purchase(review.terms)) { harbor.leave(.market) }
            }
        }
    }

    @ViewBuilder private var routeCheck: some View {
        if let active {
            Selector(choices: [false, true], selection: $compareOwn) {
                $0 ? "Against \(active.displayName)" : (listing == nil ? "Solo trial" : replacement != nil ? "Used vs successor" : retired ? "Used vs stock" : "Used vs new")
            }
        }
        if compareOwn, let active {
            LoadComparison(harbor: harbor, hull: model, origin: dealer, before: active,
                           after: listing?.ship ?? stock, route: $route, left: "Yours", right: listing == nil ? "New" : "Used")
        } else if let listing {
            let successor = replacement
            LoadComparison(harbor: harbor, hull: model, origin: dealer, before: listing.ship,
                           after: successor?.stockShip(id: stock.id, serial: 0) ?? stock,
                           route: $route, left: "As listed", right: successor?.displayName ?? (retired ? "Stock" : "New"))
        } else {
            FlightTrialView(harbor: harbor, hull: model, dealer: dealer).id(dealer)
        }
    }

    /// The quoted discount on a new hull, beside the list price it came off.
    /// Older licenses carry it from day one; an earned rate from its letter.
    @ViewBuilder private var dealerRate: some View {
        let rate = harbor.state.purchasePrice(for: model)
        if !retired, rate < model.price, let captain = harbor.state.captain {
            let source = CareerRateSource.of(.hullRate, captain: captain, state: harbor.state, catalog: catalog)
            AccountLine("Dealer rate · from \(source)", "−\((model.price - rate).credits) off \(model.price.credits)", color: PortPalette.good)
                .help("New \(model.builder.rawValue) hulls are quoted at your dealer rate. Used ships keep their asking price.")
                .accessibilityIdentifier("dealer.rate")
        }
    }

    @ViewBuilder private var rigging: some View {
        if model.tier != .starter {
            let charges = model.rigging(for: listing?.ship)
            let builder = charges.system == 0 ? "ready" : charges.system.credits
            let utility = charges.utility == 0 ? "ready" : charges.utility.credits
            AccountLine("Rigging · parts extra", "Builder \(builder) · Utility \(utility)")
        }
    }

    @ViewBuilder private func usedDetails(_ sale: UsedShip) -> some View {
        let ship = sale.ship
        let service = model.serviceCost(at: ship.condition, on: now)
        let topUp = (ship.fuelCapacity - ship.fuel) * (catalog.stations[dealer]?.services.propellantUnitPrice ?? 0)
        ShipPlate(hull: model, name: ship.displayName)
        HStack(spacing: 10) {
            spec("Condition", "\(ship.condition)%", ship.fuelPenalty > 0 ? PortPalette.warning : PortPalette.good)
            spec("Fuel", "\(ship.fuel) / \(ship.fuelCapacity)", PortPalette.instrumentBlue)
            spec(sale.isTradeIn ? "Buyback" : "Asking", sale.price.credits, PortPalette.brass)
        }
        AccountLine("Hold · \(ship.cargoCapacity) units", ship.efficiencyLabel,
                    color: ship.fuelPenalty > 0 ? PortPalette.warning : PortPalette.good)
        HStack(spacing: 12) {
            spec("Restored & full", (sale.price + service + topUp).credits, PortPalette.ink)
            if let replacement {
                spec("New \(replacement.displayName)", harbor.state.purchasePrice(for: replacement).credits, PortPalette.instrumentBlue)
            } else if retired {
                spec("Last list", model.price.credits, PortPalette.secondaryInk)
            } else {
                spec("New · full tank", harbor.state.purchasePrice(for: model).credits, PortPalette.instrumentBlue)
            }
        }
        if !model.equipmentLabel(on: ship).isEmpty {
            AccountLine("Specialist work", model.equipmentLabel(on: ship))
        }
        if !ship.installedModules.isEmpty {
            AccountLine("Included", ShipPlanFit(ship).equipmentNames, color: PortPalette.good)
        }
        SeriesNote(hull: model, now: now, catalog: catalog)
        AccountLine("Optional overhaul", service.credits)
        AccountLine("Full tank top-up", topUp.credits)
        rigging
        if let expiry = sale.expires { AccountLine("Listing ends", GameTimeText.day(expiry)) }
        if !retired && !ports.contains(dealer) {
            AccountLine("New ships at", ports.map(catalog.portName).joined(separator: " / "))
        }
        if let owner = ship.record.formerOwners.last {
            AccountLine("Last operator", owner)
        }
        Button { page = .record } label: {
            Label("History · \(ship.record.lifetime.voyages) flights", systemImage: "clock.arrow.circlepath")
        }.buttonStyle(StationKeyStyle()).accessibilityIdentifier("dealer.history")
            .consoleHelp("Review this ship’s operating record before buying.")
    }

    private func spec(_ title: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            InstrumentLabel(title)
            Text(value).font(.system(size: 19, weight: .bold, design: .monospaced))
                .foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.68)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var purchase: some View {
        if let active, let old = catalog.hulls[active.hull] {
            if active.lots.isEmpty {
                let allowance = old.tradeValue(at: active.condition, on: now)
                Selector(choices: [false, true], selection: $tradeIn) {
                    $0 ? "Trade · \((allowance + (includeParts ? active.fittedCredit : 0)).credits)" : "Keep \(active.displayName)"
                }
                if tradeIn && active.fittedCredit > 0 {
                    Selector(choices: [false, true], selection: $includeParts) {
                        $0 ? "Sell fitted · +\(active.fittedCredit.credits)" : "Store parts here"
                    }.accessibilityIdentifier("dealer.parts")
                }
            } else {
                HStack {
                    Text("Empty \(active.displayName) for \(old.tradeValue(at: active.condition, on: now).credits) trade credit.")
                        .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                    Spacer(minLength: 3)
                    Button("Cargo") { harbor.leave(.ship) }.buttonStyle(.console).font(.callout.bold())
                        .foregroundStyle(PortPalette.brass)
                }
            }
        }
        if let quote {
            HStack {
                AccountLine("After purchase", quote.affordable ? quote.balance.credits : "Short \((-quote.balance).credits)",
                            color: quote.affordable ? PortPalette.good : PortPalette.warning)
            }
            Button {
                confirmation = ShipPurchaseDecision.review(quote, harbor: harbor, active: active)
            } label: {
                HStack {
                    if quote.paidTripsRemaining > 0 {
                        let left = quote.paidTripsRemaining
                        Label(left == 1 ? "1 more paid trip" : "\(left) more paid trips", systemImage: "lock.fill")
                            .lineLimit(1).minimumScaleFactor(0.75)
                    } else if let rating = quote.rating.specialty, quote.rating.trainingRemaining > 0 {
                        Label("\(rating.rawValue) · \(quote.rating.trainingRemaining) to go", systemImage: "lock.fill")
                            .lineLimit(1).minimumScaleFactor(0.75)
                    } else {
                        Text(tradeIn ? "Review exchange" : "Buy \(name)").lineLimit(1).minimumScaleFactor(0.72)
                    }
                    Spacer()
                    Text(quote.payment < 0 ? "+\((-quote.payment).credits)" : quote.payment.credits)
                        .font(.system(.callout, design: .monospaced, weight: .bold))
                }.padding(.horizontal, 6)
            }
            .buttonStyle(StationKeyStyle(primary: true, height: 46))
            .disabled(!quote.canPurchase)
            .accessibilityIdentifier("dealer.review")
            .consoleHelp("Review the final price and any trade-in before purchase.")
        }
    }

}

/// Buying a ship, with or without a trade-in: the ship in its berth, what
/// changes hands, the payment and the wallet after. Paying is never the
/// Return key, and the dealer checks the captured terms again before it
/// charges.
@MainActor
enum ShipPurchaseDecision {
    struct Review: Equatable {
        let terms: ShipPurchase
        let rows: [DecisionLedger.Row]
    }

    /// Worked out once, when the captain asks to review: the sample run
    /// prices a load in a preview of the exchange.
    static func review(_ terms: ShipPurchase, harbor: Harbor, active: ShipState?) -> Review {
        typealias Row = DecisionLedger.Row
        let catalog = harbor.catalog
        var rows: [Row] = []
        if let sale = terms.listing {
            rows.append(Row(label: "Ship", value: terms.ship.displayName,
                            detail: "\(sale.ship.registration) · \(sale.ship.condition)% condition. Overhaul and fuel top-up are separate."))
        } else {
            rows.append(Row(label: "Ship", value: terms.ship.displayName,
                            detail: catalog.hulls[terms.ship.hull].map { "New \($0.displayName)" }))
        }
        rows.append(Row(label: "Price", value: terms.price.credits, detail: "With \(terms.ship.fuel) fuel included."))
        if let old = active {
            if terms.tradeIn != nil {
                var notes = ["Its remaining fuel goes with it."]
                if terms.equipmentCredit > 0 {
                    notes.append("Includes \(terms.equipmentCredit.credits) for \(ShipPlanFit(old).equipmentNames). The parts stay on \(old.displayName).")
                } else if let hull = catalog.hulls[old.hull], old.fuel > hull.tank {
                    notes.append("The dealer drains \(old.fuel - hull.tank) excess fuel when removing the tanks.")
                }
                rows.append(Row(label: "Trade-in", value: "\(old.displayName) · \(terms.allowance.credits)",
                                detail: notes.joined(separator: " "), tone: .gain))
                let stored = [terms.storedSystem?.spec.name, terms.stored?.title].compactMap { $0 }
                if !stored.isEmpty {
                    rows.append(Row(label: "To locker", value: stored.joined(separator: ", "), detail: "Stored at \(harbor.location)."))
                }
            } else {
                rows.append(Row(label: "Keeps", value: old.displayName, detail: "Stays at \(harbor.location) with its cargo and fuel."))
            }
        }
        rows.append(terms.payment < 0
                    ? Row(label: "Payment", value: "You receive \((-terms.payment).credits)", tone: .gain, id: "dealer.payment")
                    : Row(label: "Payment", value: terms.payment.credits, tone: .total, id: "dealer.payment"))
        if let outlook = outlook(terms, harbor: harbor) { rows.append(outlook) }
        return Review(terms: terms, rows: rows)
    }

    /// Price a load the buyer can actually afford in the new ship. The
    /// full-capacity trial may exceed the wallet left after the exchange.
    private static func outlook(_ terms: ShipPurchase, harbor: Harbor) -> DecisionLedger.Row? {
        let catalog = harbor.catalog
        let sale = harbor.store.preview(.purchase(terms))
        guard sale.result.wasAccepted else { return nil }
        let desk = FreightDesk(state: sale.state, catalog: catalog, planner: harbor.store.transferPlanner)
        let sample = desk.onward(using: desk.jobs, mixed: false).shortlist().map(\.plan).first(where: { $0.forecast.net > 0 })
        if let plan = sample, let cabin = plan.cabin {
            let route = catalog.portName(plan.destination)
            let when = plan.waitSeconds > 0 ? "Next shift" : "Now"
            return .init(label: "First run", value: "Cabin to \(route) · \(when)",
                         detail: "\(cabin.seatLabel), \(cabin.baggageLabel). Estimated net \(plan.forecast.net.netText) after fuel · \(plan.forecast.ratePerDay.rateText).")
        } else if let plan = sample, let order = plan.purchases.first {
            let item = catalog.good(order.commodity)
            let fuel = plan.forecast.quote.fuelRequired
            let route = catalog.portName(plan.destination)
            let extra = plan.forecast.topUpCost
            let topUp = extra > 0 ? " including a \(extra.credits) top-up" : " from the included tank"
            return .init(label: "First run", value: "Sample run to \(route)",
                         detail: "\(order.quantity) × \(item) for \(plan.cost.credits), \(fuel) fuel\(topUp). Estimated net \(plan.forecast.net.netText) · \(plan.forecast.ratePerDay.rateText).")
        }
        return .init(label: "First run", value: "No profitable load found",
                     detail: "Not for this balance. Consider keeping more cash for cargo.")
    }

    /// `current` is what the dealer would quote now, or nil when it would
    /// not sell. When it no longer matches, the key is off.
    static func dialog(_ review: Review, harbor: Harbor, model: ShipHullDefinition, current: ShipPurchase?,
                       perform: @escaping @MainActor () -> Void) -> GameDialog {
        let terms = review.terms
        let changed = current != terms
        let name = terms.ship.displayName
        let trading = terms.tradeIn.flatMap { harbor.player.ownedShips[$0] }
        let pay = terms.payment < 0 ? "Exchange & receive \((-terms.payment).credits)" : "Pay \(terms.payment.credits)"
        let message = trading.map { "Hand over the \($0.displayName) and take command of the \(name) at \(harbor.location)." }
            ?? "The \(name) joins your fleet at \(harbor.location) and you take command."
        var rows = review.rows
        rows.append(DecisionLedger.wallet(harbor.player.credits, after: harbor.player.credits - terms.payment))
        let help = changed ? "The dealer’s terms changed. Cancel to review the new price."
            : !terms.canPurchase ? "This purchase isn’t available yet."
            : (terms.payment < 0 ? "Complete the exchange and receive \((-terms.payment).credits)."
               : "Charge \(terms.payment.credits) and take command of the \(name).")
                + (trading.map { " The \($0.displayName) goes to the dealer. This can’t be undone." } ?? " This can’t be undone.")
        return GameDialog("Take command of \(name)?",
                          department: (terms.listing == nil ? "Shipyard · " : "Used ships · ") + harbor.location,
                          reading: terms.ship.registration, message: message, width: 620,
                          identifier: "dealer.confirmation",
                          actions: [GameDialogAction(pay, id: "dealer.confirm", role: .destructive,
                                                     isEnabled: !changed && terms.canPurchase, help: help, perform: perform)],
                          cancel: GameDialogCancel("Cancel", id: "dealer.cancel"))
            .hero {
                BerthDecisionHero(station: harbor.catalog.stations[terms.station],
                                  finish: ShipFinish(model, ship: terms.ship),
                                  caption: "\(harbor.catalog.portName(terms.station))  /  \(model.displayName)")
            }
            .details {
                VStack(alignment: .leading, spacing: 12) {
                    if changed {
                        DecisionWarning(text: "The dealer’s terms changed while you were reviewing. Nothing was charged. Cancel to see the new price.")
                    }
                    DecisionLedger(rows: rows)
                }
            }
    }
}

/// Compare exactly the same departure, burn and commodity used by the
/// planner. If a full tank cannot make it today, report the window instead.
private struct FlightTrialView: View {
    let harbor: Harbor
    let hull: ShipHullDefinition
    let dealer: StationID
    @State private var target: StationID?
    @State private var goods: CommodityID?
    @State private var burn: BurnProfile = .economy
    private var catalog: GameCatalog { harbor.catalog }
    private var ports: [StationID] { harbor.ports.filter { $0 != dealer } }

    var body: some View {
        let lane = catalog.suggestedLane(for: hull, from: dealer, among: catalog.freightLanes)
        let destination = target ?? lane?.destination ?? ports.first
        let selected = goods.flatMap { catalog.hasStorage(for: $0, in: hull.bay) ? $0 : nil }
        let item = selected ?? lane?.commodity ?? hull.bay?.commodity ?? catalog.trialCargo(for: hull)
        VStack(alignment: .leading, spacing: 11) {
            if hull.passengerSeats > 1 {
                let lines = harbor.state.cabinTrial(hull, at: dealer, catalog: catalog, planner: harbor.store.transferPlanner)
                SectionLabel("Cabin from \(catalog.portName(dealer))", detail: hull.localServiceOnly ? "Local only" : "All routes")
                ForEach(lines) { line in
                    if let plan = line.best, let booking = plan.cabin {
                        HStack(spacing: 8) {
                            WorldBadge(port: line.id, catalog: catalog, size: 31)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(catalog.portName(line.id)).font(.callout.bold())
                                Text(booking.seatLabel + (plan.waitSeconds > 0 ? " · Next shift" : " · Now"))
                                    .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                            }
                            Spacer(minLength: 4)
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(plan.forecast.net.netText).font(.callout.bold()).foregroundStyle(plan.forecast.net.netColor)
                                Text(plan.forecast.ratePerDay.rateText).font(.caption).foregroundStyle(PortPalette.secondaryInk)
                            }.monospacedDigit()
                        }.lineLimit(1).minimumScaleFactor(0.8)
                    } else {
                        AccountLine(catalog.portName(line.id), "Out of range")
                    }
                }
                Text("Live fares after fuel in a stock ship. Groups change every \(PassengerOffer.shiftDays) days.")
                    .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                DockRule()
            }
            SectionLabel(hull.passengerSeats > 1 ? "Cargo check" : "Route check", detail: "From \(catalog.portName(dealer))")
            if let destination, let item {
                // Side by side when both fit; stacked in a narrow pane.
                let menus = Group {
                    choice("To", catalog.portName(destination)) {
                        ForEach(ports, id: \.self) { id in
                            Button(catalog.portName(id)) { target = id }
                        }
                    }
                    choice("Load", catalog.good(item)) {
                        ForEach(catalog.commodities.values.sorted { $0.displayName < $1.displayName }, id: \.id) { good in
                            Button(good.displayName) { goods = good.id }
                                .disabled(!catalog.hasStorage(for: good.id, in: hull.bay))
                        }
                    }
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { menus }
                    VStack(spacing: 8) { menus }
                }
                Selector(choices: hull.burns, selection: $burn) { $0.rawValue.capitalized }
                if let trial = harbor.state.dealerTrial(
                    hull, at: dealer, to: destination, loading: item, burn: burn, catalog: catalog, planner: harbor.store.transferPlanner
                ) {
                    let price = catalog.stations[dealer]?.services.propellantUnitPrice ?? 0
                    route("Empty", trial.empty)
                    route("\(trial.quantity) × \(catalog.good(item))", trial.full)
                    AccountLine("Cargo cost", trial.cost?.credits ?? "Insufficient stock")
                    AccountLine("Replace fuel burned", (trial.full.fuelRequired * price).credits)
                    if let forecast = trial.forecast {
                        DockRule()
                        AccountLine(forecast.manifest.contract?.lane.name ?? "Spot estimate",
                                    forecast.net.netText + " • " + forecast.ratePerDay.rateText, color: forecast.net.netColor)
                        if let guest = forecast.manifest.passenger {
                            Label("\(guest.name) · \(guest.fare.credits) fare included", systemImage: "person.fill")
                                .font(.caption.weight(.medium)).foregroundStyle(PortPalette.keyLight)
                        }
                        if forecast.unsold > 0 {
                            Text("\(forecast.unsold) items remain aboard after arrival sales.")
                                .font(.caption).foregroundStyle(PortPalette.warning)
                        }
                    }
                    Text("Includes the cost of fuel burned. Bids and jobs may change before you buy.")
                        .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                }
            }
        }
    }

    private func choice<Items: View>(_ label: String, _ name: String, @ViewBuilder items: @escaping () -> Items) -> some View {
        ConsoleMenu(label, value: name, showsTitle: true, content: items)
    }

    private func route(_ name: String, _ flight: TransferQuote) -> some View {
        let wait = flight.departureElapsedSeconds - harbor.state.currentTime.elapsedSeconds
        let arrival = GameTimeText.day(GameTime(elapsedSeconds: flight.arrivalElapsedSeconds))
        return VStack(alignment: .trailing, spacing: 3) {
            AccountLine(name, flight.withinTank ? "\(flight.fuelRequired) fuel · \(arrival)" : "\(flight.fuelRequired) fuel · Out of range",
                        color: flight.withinTank ? PortPalette.ink : PortPalette.warning)
            if wait > 0 {
                Text("Wait \(GameTimeText.interval(wait)) for launch").font(.caption).foregroundStyle(PortPalette.brass)
            }
        }
    }
}

extension ShipHullDefinition {
    func showroomPorts(on date: GameTime) -> [StationID] {
        switch availability(at: date) {
        case .announced: remainingDealers(on: firstSale ?? date)
        case .retired, .independent: usedPorts(on: date)
        default: factoryPorts(on: date)
        }
    }
}
