import GameContent
import GameCore
import OrbitalMechanics
import SwiftUI

enum ShipService: String, CaseIterable {
    case cargo = "Cargo"
    case fuel = "Fuel"
    case outfit = "Outfitter"
}

struct HoldList: View {
    let dock: Dock

    var body: some View {
        let cargo = (try? dock.ship.manifest()) ?? []
        let volume = dock.catalog.cargoUnitsUsed(by: dock.ship)
        VStack(alignment: .leading, spacing: 10) {
            if dock.compact && !dock.layout.sideBySide {
                HStack {
                    InstrumentLabel("\(dock.ship.displayName)  ·  Hull \(dock.ship.condition)%")
                    Spacer(minLength: 5)
                    InstrumentLabel(dock.ship.system?.spec.name ?? dock.ship.fitting?.title ?? "Stock hull", tone: PortPalette.instrumentBlue)
                }
            }
            SectionLabel("Cargo hold", detail: "\(volume) / \(dock.ship.cargoCapacity) units")
            ResourceGauge(value: volume, capacity: dock.ship.cargoCapacity, color: PortPalette.good)
            if let bay = dock.ship.configuration.bay {
                AccountLine("General space free", "\(dock.catalog.availableVolume(on: dock.ship)) units")
                AccountLine("\(dock.catalog.good(bay.commodity)) only", "\(bay.capacity) units reserved")
            }
            if dock.seats > 0 {
                Button { dock.show(.cabin) } label: {
                    Label(dock.seats == 1 ? "Find a passenger" : "Book passengers · \(dock.seats) seats", systemImage: "person.2.fill")
                }
                .buttonStyle(StationKeyStyle())
            }
            if cargo.isEmpty {
                Text("Empty hold. Visit the exchange or load a contract from the board.")
                    .font(.callout).foregroundStyle(PortPalette.secondaryInk)
                Button("Browse jobs") { dock.show(.jobs) }.buttonStyle(StationKeyStyle())
            }
            ForEach(cargo, id: \.commodity) { lot in
                Button {
                    dock.trade(MarketTicket(item: lot.commodity, side: .sell, count: lot.quantity))
                } label: {
                    HStack(spacing: 10) {
                        CommodityIcon(id: lot.commodity)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(lot.quantity) × \(dock.catalog.good(lot.commodity))")
                                .font(.system(size: 16, weight: .bold))
                            Text("Cost \(lot.cost.credits)")
                                .font(.system(size: 13)).foregroundStyle(PortPalette.secondaryInk)
                            if lot.openingQuantity > 0 {
                                Text("Opening lot  ·  \(lot.openingQuantity) for \(lot.openingCost.credits)")
                                    .font(.system(size: 12)).foregroundStyle(PortPalette.secondaryInk)
                            }
                        }
                        Spacer(minLength: 0)
                        let maxSale = dock.state.maximumOrder(.sell, for: lot.commodity, catalog: dock.catalog)
                        if let quote = try? dock.state.orderQuote(.sell, commodity: lot.commodity, quantity: maxSale,
                                                                 station: dock.port, ship: dock.ship.id, catalog: dock.catalog) {
                            VStack(alignment: .trailing, spacing: 3) {
                                InstrumentLabel("Sell \(maxSale)")
                                Text(quote.total.credits).font(.system(size: 15, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(PortPalette.good)
                            }
                        } else {
                            Text("No bid").font(.callout).foregroundStyle(PortPalette.warning)
                        }
                        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(PortPalette.brass)
                    }
                    .frame(minHeight: 48).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Review sale or surrender")
                DockRule()
            }
            if !cargo.isEmpty {
                Text("Select a lot to review a sale. Oldest units clear first.")
                    .font(.system(size: 13)).foregroundStyle(PortPalette.secondaryInk)
            }
        }
        .padding(16)
    }
}

struct FuelPump: View {
    let dock: Dock
    @State private var amount = 1

    var body: some View {
        let rate = dock.station.services.propellantUnitPrice
        let room = dock.ship.fuelCapacity - dock.ship.fuel
        let available = min(room, dock.state.player.credits / max(1, rate))
        VStack(alignment: .leading, spacing: 14) {
            SectionLabel("Fuel pump", detail: "\(rate.credits) / unit")
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "fuelpump.fill").font(.title3).foregroundStyle(PortPalette.instrumentBlue)
                Text("\(dock.ship.fuel) / \(dock.ship.fuelCapacity)")
                    .font(.system(size: 20, weight: .bold, design: .monospaced))
                Spacer()
                if available > 0 {
                    Text("After  \(dock.ship.fuel + amount) / \(dock.ship.fuelCapacity)")
                        .font(.system(size: 14, weight: .bold, design: .monospaced))
                        .foregroundStyle(PortPalette.instrumentBlue)
                }
            }
            ResourceGauge(value: dock.ship.fuel, capacity: dock.ship.fuelCapacity, color: PortPalette.instrumentBlue)
            if available > 0 {
                HStack {
                    QuantityControl(count: $amount, limit: available)
                    Spacer(minLength: 5)
                    Text((amount * rate).credits)
                        .font(.system(size: 17, weight: .bold, design: .monospaced))
                }
                AccountLine("Cash after", (dock.state.player.credits - amount * rate).credits)
                Button("Refuel · \(amount) \(amount == 1 ? "unit" : "units")") {
                    if dock.send(.refuel(units: amount, station: dock.port, ship: dock.ship.id)) { amount = 1 }
                }
                .buttonStyle(StationKeyStyle(primary: true, height: 46))
                .disabled(amount > available)
                .accessibilityIdentifier("ship.refuel")
            } else {
                Text(room == 0 ? "Tank full" : "Insufficient funds for tank fuel.")
                    .font(.callout).foregroundStyle(PortPalette.secondaryInk)
            }
            Text("The pump fills your tank. Propellant cells travel as cargo.")
                .font(.system(size: 13)).foregroundStyle(PortPalette.secondaryInk)
        }
        .onChange(of: available, initial: true) { _, limit in amount = min(amount, max(1, limit)) }
        .padding(18)
    }
}

struct ShipyardView: View {
    let dock: Dock
    @Binding var service: ShipService
    @State private var comparison: StationID?
    @State private var burn: BurnProfile = .economy
    @State private var candidate: UtilityFitting? = .freightRack
    @State private var pendingPurchase: UtilityFitting?

    private var ports: [StationID] {
        dock.catalog.stations.keys.filter { $0 != dock.port }
            .sorted { dock.catalog.portName($0) < dock.catalog.portName($1) }
    }

    private var selection: Binding<ShipService> {
        Binding(get: { !dock.compact && service == .fuel ? .cargo : service }, set: { service = $0 })
    }

    var body: some View {
        Workbench(compact: dock.compact) {
            VStack(spacing: 0) {
                Selector(choices: dock.compact ? ShipService.allCases : [.cargo, .outfit], selection: selection) {
                    !dock.compact && $0 == .cargo ? "Cargo & fuel" : $0.rawValue
                }
                .padding(.horizontal, 12).padding(.top, 9)
                WorkPane {
                    switch selection.wrappedValue {
                    case .cargo: HoldList(dock: dock)
                    case .fuel: FuelPump(dock: dock)
                    case .outfit:
                        VStack(spacing: 0) {
                            catalog
                            if dock.compact { comparisonPanel }
                        }
                    }
                }.id(selection.wrappedValue)
            }
        } detail: {
            WorkPane {
                if service == .outfit { comparisonPanel } else { FuelPump(dock: dock) }
            }.id(service == .outfit)
        }
        .alert("Purchase and install?", isPresented: Binding(
            get: { pendingPurchase != nil }, set: { if !$0 { pendingPurchase = nil } }
        ), presenting: pendingPurchase) { item in
            Button("Install for \(price(for: item).credits)") {
                dock.send(.refit(item, ship: dock.ship.id))
            }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            let fitted = dock.ship.configured(with: item)
            let charge = costs(for: item)
            Text("\(item.title) gives you \(fitted.cargoCapacity) hold and \(fitted.fuelCapacity) tank. You’ll have \((dock.state.player.credits - price(for: item)).credits) left. Removed fittings stay at this port. \(charge?.breakdown ?? "")")
        }
    }

    private func costs(for item: UtilityFitting) -> InstallationCost? {
        guard let model = dock.catalog.hulls[dock.ship.hull] else { return nil }
        return dock.state.installation(item, on: dock.ship, at: dock.port, model: model)
    }

    private func price(for item: UtilityFitting) -> Int { costs(for: item)?.total ?? dock.state.fittingPrice }

    private var catalog: some View {
        let jobs = dock.state.ledger.serviceTrips
        let locked = jobs < UtilityFitting.requiredJobs
        return VStack(alignment: .leading, spacing: 10) {
            Button { dock.show(.hangar) } label: {
                HStack(spacing: 9) {
                    Image(systemName: "wrench.and.screwdriver")
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Hangar workshop")
                        Text("\(dock.ship.system?.spec.name ?? "Factory") · \(dock.ship.livery.title) · Hull \(dock.ship.condition)%")
                            .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption)
                }.padding(5)
            }.buttonStyle(StationKeyStyle()).accessibilityIdentifier("outfitter.workshop")
            SectionLabel("Utility slot", detail: locked ? "\(jobs) / \(UtilityFitting.requiredJobs) jobs" : "Unlocked")
            HStack(spacing: 10) {
                ForEach(UtilityFitting.allCases, id: \.self) { item in
                    module(item)
                }
            }
            if dock.ship.fitting != nil {
                let stock = dock.ship.configured(with: nil)
                Button("Clear slot  ·  \(stock.cargoCapacity) hold  /  \(stock.fuelCapacity) tank") { candidate = nil }
                    .buttonStyle(StationKeyStyle(selected: candidate == nil))
            }
            Text(locked ? "Complete two contracts or passenger flights to unlock the slot. Sponsored runs don’t count."
                        : "Removed fittings stay here. Once a mount is rigged, refitting from this locker is free.")
                .font(.system(size: 13)).foregroundStyle(PortPalette.secondaryInk)
        }.padding(15)
    }

    private func module(_ item: UtilityFitting) -> some View {
        let owned = dock.state.player.stored(item, at: dock.port) > 0
        let fitted = dock.ship.configured(with: item)
        let installed = dock.ship.fitting == item
        return Button { candidate = item } label: {
            VStack(spacing: 4) {
                Image(item.rawValue).resizable().interpolation(.none).scaledToFit()
                    .frame(height: dock.compact ? 64 : 80)
                    .accessibilityHidden(true)
                Text(item.title).font(.system(size: 15, weight: .bold))
                Text("\(fitted.cargoCapacity) hold  ·  \(fitted.fuelCapacity) tank").font(.system(size: 13))
                Text(installed ? "Installed" : price(for: item) == 0 ? "In storage" : price(for: item).credits)
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundStyle(owned ? PortPalette.good : PortPalette.brass)
            }
            .padding(.vertical, 7).lineLimit(1).minimumScaleFactor(0.75)
        }
        .buttonStyle(StationKeyStyle(selected: candidate == item))
        .accessibilityAddTraits(candidate == item ? .isSelected : [])
    }

    private var comparisonPanel: some View {
        let destination = comparison ?? ports.first
        let target = dock.ship.configured(with: candidate)
        let quote = destination.flatMap {
            try? dock.store.transferPlanner.quote(destination: $0, burnProfile: burn, ship: dock.ship.id,
                                                 state: dock.state, catalog: dock.catalog)
        }
        return VStack(alignment: .leading, spacing: 10) {
            SectionLabel(candidate?.title ?? "Empty utility", detail: "\(max(0, target.cargoCapacity - (target.configuration.bay?.capacity ?? 0)) / 4) machinery slots")
            HStack {
                Text("Compare flight to").font(.callout).foregroundStyle(PortPalette.secondaryInk)
                Spacer()
                if let destination {
                    Picker("Compare flight to", selection: Binding(get: { destination }, set: { comparison = $0 })) {
                        ForEach(ports, id: \.self) { port in Text(dock.catalog.portName(port)).tag(port) }
                    }
                    .pickerStyle(.menu).labelsHidden().fixedSize()
                }
            }
            Selector(choices: dock.catalog.hulls[dock.ship.hull]?.burns ?? BurnProfile.allCases, selection: $burn) { $0.rawValue.capitalized }
            if let quote {
                AccountLine("Fuel required", "\(quote.fuelRequired) units")
                AccountLine("Current · \(dock.ship.fuelCapacity) tank", range(quote, tank: dock.ship.fuelCapacity))
                AccountLine("Preview · \(target.fuelCapacity) tank", range(quote, tank: target.fuelCapacity),
                            color: quote.fuelRequired <= target.fuelCapacity ? PortPalette.good : PortPalette.warning)
            } else {
                Text("Route unavailable for this burn.").font(.callout).foregroundStyle(PortPalette.warning)
            }
            Text("Reserves assume a full tank today. A refit keeps your actual fuel unchanged.")
                .font(.system(size: 13)).foregroundStyle(PortPalette.secondaryInk)
            if target.fitting == dock.ship.fitting {
                Label("Currently installed", systemImage: "checkmark").font(.callout.bold()).foregroundStyle(PortPalette.good)
            } else if dock.state.ledger.serviceTrips >= UtilityFitting.requiredJobs {
                installation(candidate)
            }
        }
        .padding(17)
        .background(PortPalette.instrument)
    }

    private func range(_ quote: TransferQuote, tank: Int) -> String {
        let left = tank - quote.fuelRequired
        return left >= 0 ? "\(left) reserve" : "\(-left) out of range"
    }

    @ViewBuilder private func installation(_ item: UtilityFitting?) -> some View {
        let cost = Result { try dock.state.refitCost(item, ship: dock.ship.id, catalog: dock.catalog) }
        switch cost {
        case .success(let value):
            if let item, let charge = costs(for: item), charge.rigging > 0 {
                Text(charge.breakdown).font(.caption).foregroundStyle(PortPalette.brass)
            }
            Button(value > 0 ? "Install · \(value.credits)" : item == nil ? "Remove fitting" : "Install from storage") {
                if value > 0 { pendingPurchase = item } else { dock.send(.refit(item, ship: dock.ship.id)) }
            }
            .buttonStyle(StationKeyStyle(primary: true, height: 46))
        case .failure(let error):
            Text((error as? CommandRejection)?.message ?? "Unable to refit.")
                .font(.callout).foregroundStyle(PortPalette.warning)
        }
    }
}
