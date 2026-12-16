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
                AccountLine("\(dock.catalog.bayLabel(bay)) only", "\(bay.capacity) units reserved")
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
                .buttonStyle(.console)
                .consoleHelp("Review sale or surrender")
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
                .consoleHelp(amount > available ? "Reduce the amount to fit your tank and balance." : "Buy fuel for your ship’s tank now.")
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

    var body: some View {
        Workbench(compact: dock.compact) {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    if dock.compact {
                        Selector(choices: [.cargo, .fuel], selection: $service) { $0.rawValue }
                    } else {
                        InstrumentLabel("Ship services", tone: PortPalette.secondaryInk)
                        Spacer(minLength: 0)
                    }
                    Button { dock.service(.outfit) } label: {
                        Label("Outfitter", systemImage: "wrench.and.screwdriver")
                            .lineLimit(1).minimumScaleFactor(0.85)
                    }
                    .buttonStyle(StationKeyStyle()).frame(maxWidth: 161)
                    .accessibilityIdentifier("ship.outfitter")
                    .consoleHelp("Preview the effect of equipment and repairs before paying.")
                }
                .padding(.horizontal, 14).padding(.top, 9)
                WorkPane {
                    if dock.compact && service == .fuel { FuelPump(dock: dock) }
                    else {
                        VStack(spacing: 0) {
                            HoldList(dock: dock)
                            if dock.layout.tallDesk, let hull = dock.catalog.hulls[dock.ship.hull],
                               let plan = hull.design.plan {
                                DockRule()
                                ServiceDeck(dock: dock, hull: hull, plan: plan).id(dock.ship.id)
                            }
                        }
                    }
                }.id(service)
            }
        } detail: {
            WorkPane {
                VStack(spacing: 0) {
                    FuelPump(dock: dock)
                    if dock.layout.tallDesk {
                        DockRule()
                        FuelRange(dock: dock)
                    }
                }
            }
        }
    }
}

/// Inspect the real fittings and deck while working on the active ship.
private struct ServiceDeck: View {
    let dock: Dock
    let hull: ShipHullDefinition
    let plan: ShipDesign.Plan
    @State private var room: ShipDesign.Room?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ShipPlate(hull: hull, name: dock.ship.displayName).padding(16)
            ShipPlanDrawing(hull: hull, plan: plan, ship: dock.ship, paint: dock.ship.livery,
                            cutaway: true, room: $room)
                .frame(height: min(380, dock.layout.workHeight * 0.36))
                .overlay(alignment: .topLeading) {
                    if room != nil {
                        BackKey(destination: "full deck", handlesEscape: false) { room = nil }
                            .padding(.leading, 12)
                    } else {
                        InstrumentLabel("Cutaway  ·  \(plan.metres) m").padding(16)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    ShipPlansButton(hull: hull, ship: dock.ship, catalog: dock.catalog,
                                    dock: .init(station: dock.station, state: dock.state))
                        .padding(.trailing, 12)
                }
            VStack(alignment: .leading, spacing: 12) {
                if let room { Text(room.title).font(.headline) }
                Text(room?.note ?? plan.story).font(.callout).foregroundStyle(PortPalette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                DockRule()
                AccountLine("Builder mount", dock.ship.system?.spec.name ?? "Factory")
                AccountLine("Utility slot", dock.ship.fitting?.title ?? "Empty")
                AccountLine("Hull \(dock.ship.condition)%", dock.ship.efficiencyLabel,
                            color: dock.ship.fuelPenalty > 0 ? PortPalette.warning : PortPalette.good)
            }.padding(16)
        }
    }
}

/// Quote the ship as it stands. Only a completed pump order changes the
/// readings. Opening a route carries its destination and burn to the chart.
private struct FuelRange: View {
    let dock: Dock

    var body: some View {
        let flights = dock.desk.flight(purchase: nil, cabin: nil, preview: dock.store.preview)
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel("Direct flights", detail: "Economy  ·  Current load")
            Text(dock.state.orders.active == nil
                 ? "Fuel needed to leave now. Select a port to review the flight."
                 : "Fuel needed to leave now. Review active orders before planning another flight.")
                .font(.callout).foregroundStyle(PortPalette.secondaryInk)
            ForEach(dock.catalog.destinations(from: dock.port), id: \.id) { station in
                if let flight = flights.quote(station.id, .economy, at: nil), flight.feasibility != .invalidRequest {
                    DockRule()
                    route(station, flight)
                }
            }
        }
        .padding(18)
    }

    private func route(_ station: StationDefinition, _ flight: TransferQuote) -> some View {
        let short = flight.fuelRequired - dock.ship.fuel
        let reserve = !flight.withinTank ? "Beyond tank range" : short > 0 ? "Add \(short) fuel" : "\(-short) left"
        return Button { dock.plan(PlannerIntent(destination: station.id, burn: flight.burnProfile)) } label: {
            HStack(spacing: 12) {
                if let icon = station.visualIdentity.mapIconAssetName {
                    Image(icon).resizable().interpolation(.none).scaledToFit()
                        .frame(width: 34, height: 34).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(dock.catalog.portName(station.id)).font(.headline)
                    Text(GameTimeText.interval(flight.flightDurationSeconds)).foregroundStyle(PortPalette.secondaryInk)
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 3) {
                    Text("\(flight.fuelRequired) fuel").font(.system(.body, design: .monospaced, weight: .bold))
                    Text(reserve).foregroundStyle(!flight.withinTank ? PortPalette.warning :
                        short > 0 || flight.warnings.contains(.lowArrivalFuel) ? PortPalette.brass : PortPalette.good)
                }
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(PortPalette.brass)
            }.font(.callout).frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.console)
        .disabled(dock.state.orders.active != nil)
        .accessibilityIdentifier("ship.route.\(station.id.rawValue)")
        .consoleHelp(dock.state.orders.active == nil ? "Review the flight to \(station.displayName) without departing." :
                         "Review your active orders before planning another flight.")
    }
}
