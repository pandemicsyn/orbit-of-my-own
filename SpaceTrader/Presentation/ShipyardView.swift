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
                let held = HeldGoods(lot.commodity, on: dock.ship, catalog: dock.catalog)
                let sale = HoldOffer.at(dock.state, item: lot.commodity, held: held, catalog: dock.catalog)
                Button {
                    dock.trade(sale.ticket(for: lot.commodity, held: held))
                } label: {
                    HStack(spacing: 10) {
                        CommodityIcon(id: lot.commodity)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(lot.quantity) × \(dock.catalog.good(lot.commodity))")
                                .font(.system(size: 16, weight: .bold))
                            if let note = held.signedNote {
                                Label(held.free > 0 ? "\(note)  ·  \(held.free) free" : note, systemImage: "lock.fill")
                                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(PortPalette.instrumentBlue)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Text("Cost \(lot.cost.credits)")
                                .font(.system(size: 13)).foregroundStyle(PortPalette.secondaryInk)
                            if lot.openingQuantity > 0 {
                                Text("Opening lot  ·  \(lot.openingQuantity) for \(lot.openingCost.credits)")
                                    .font(.system(size: 12)).foregroundStyle(PortPalette.secondaryInk)
                            }
                        }
                        Spacer(minLength: 0)
                        switch sale {
                        case .sell(let quote):
                            VStack(alignment: .trailing, spacing: 3) {
                                InstrumentLabel("Sell \(quote.quantity)")
                                Text(quote.total.credits).font(.system(size: 15, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(PortPalette.good)
                            }
                        case .warehouseFull, .noBid:
                            Text(sale == .noBid ? "No bid" : "Warehouse full").font(.callout).foregroundStyle(PortPalette.warning)
                        case .signed:
                            VStack(alignment: .trailing, spacing: 3) {
                                InstrumentLabel("Signed", tone: PortPalette.instrumentBlue)
                                Text("Stays aboard").font(.system(size: 13)).foregroundStyle(PortPalette.secondaryInk)
                            }
                        }
                        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(PortPalette.brass)
                    }
                    .frame(minHeight: 48).contentShape(Rectangle())
                }
                .buttonStyle(.console)
                .accessibilityLabel(HoldOffer.spoken(lot, good: dock.catalog.good(lot.commodity), held: held, sale: sale))
                .accessibilityIdentifier("hold.\(lot.commodity.rawValue)")
                .consoleHelp(sale.help(held: held, good: dock.catalog.good(lot.commodity)))
                DockRule()
            }
            if !cargo.isEmpty {
                Text(dock.ship.consignments.isEmpty ? "Select a lot to review a sale. Oldest units clear first."
                     : "Select a lot to review a sale. Oldest free units clear first. Signed units stay aboard.")
                    .font(.system(size: 13)).foregroundStyle(PortPalette.secondaryInk)
            }
        }
        .padding(16)
    }
}

/// One good aboard, split the way this dock may use it. Free units can be
/// sold or surrendered here. Signed units ride on to the buyer they were
/// signed to, whatever their place in the lot order.
struct HeldGoods: Equatable {
    /// Everything physically aboard, signed or free.
    let total: Int
    let free: Int
    /// The ports the signed units are owed at, by name.
    let destinations: [String]
    var signed: Int { total - free }

    init(_ item: CommodityID, on ship: ShipState, catalog: GameCatalog) {
        total = ship.cargo[item, default: 0]
        free = min(total, ship.freeCargo[item, default: 0])
        destinations = Set(ship.consignments.filter { $0.offer.commodity == item }.map(\.destination))
            .map { catalog.portName($0) }.sorted()
    }

    /// "Vesta", "Ceres and Vesta" or "Ceres, Mars and Vesta", in the game's
    /// English whatever the Mac's language. Signed terms always name a port;
    /// the fallback only keeps the sentence whole.
    var owedAt: String {
        guard let last = destinations.last else { return "another port" }
        let rest = destinations.dropLast()
        return rest.isEmpty ? last : rest.joined(separator: ", ") + " and " + last
    }

    /// "6 signed for Vesta", or nil when nothing is signed.
    var signedNote: String? { signed > 0 ? "\(signed) signed for \(owedAt)" : nil }

    /// "The 6 signed for Vesta stay aboard", or nil when nothing is signed.
    var protectedNote: String? { signedNote.map { "The \($0) \(signed == 1 ? "stays" : "stay") aboard" } }

    /// Read after the exchange's prices: "7 aboard, 1 free, 6 signed for Vesta".
    var spoken: String { signedNote.map { "\(total) aboard, \(free) free, \($0)" } ?? "\(total) aboard" }
}

/// What the hold can do with one good at this dock now. Only free units
/// are ever priced, and never more than the dock will take.
enum HoldOffer: Equatable {
    /// The largest free sale the dock takes, quoted as the ticket will.
    case sell(OrderQuote)
    /// Free units with no room in the warehouse: the ticket offers a surrender.
    case warehouseFull
    /// Free units this dock won't buy.
    case noBid
    /// Nothing free: every unit is signed and stays aboard for its buyer.
    case signed

    static func at(_ state: GameState, item: CommodityID, held: HeldGoods, catalog: GameCatalog) -> HoldOffer {
        guard held.free > 0 else { return .signed }
        guard let port = state.player.currentStation, let ship = state.player.boardedShip else { return .noBid }
        let most = state.maximumOrder(.sell, for: item, catalog: catalog)
        if most > 0, let quote = try? state.orderQuote(.sell, commodity: item, quantity: most,
                                                       station: port, ship: ship.id, catalog: catalog) {
            return .sell(quote)
        }
        if let book = try? state.pricing(at: port, for: item, catalog: catalog), book.warehouseRoom == 0 {
            return .warehouseFull
        }
        return .noBid
    }

    /// The ticket a hold row opens: the quoted sale, every free unit when
    /// nothing can be sold, or the market's buy side when nothing is free.
    func ticket(for item: CommodityID, held: HeldGoods) -> MarketTicket {
        switch self {
        case .sell(let quote): MarketTicket(item: item, side: .sell, count: quote.quantity)
        case .warehouseFull, .noBid: MarketTicket(item: item, side: .sell, count: held.free)
        case .signed: MarketTicket(item: item, side: .buy)
        }
    }

    func help(held: HeldGoods, good: String) -> String {
        guard let kept = held.protectedNote else { return "Review sale or surrender" }
        switch self {
        case .sell(let quote): return "Review selling \(quote.quantity) free \(good). \(kept)."
        case .warehouseFull: return "Review surrendering the \(held.free) free \(good). The warehouse is full. \(kept)."
        case .noBid: return "Review the \(held.free) free \(good). \(kept)."
        case .signed: return "\(kept) for delivery. Review \(good) at the exchange."
        }
    }

    static func spoken(_ lot: CargoBasis, good: String, held: HeldGoods, sale: HoldOffer) -> String {
        var parts = ["\(lot.quantity) × \(good)"]
        if let note = held.signedNote { parts += ["\(held.free) free", note] }
        parts.append("cost \(lot.cost.credits)")
        if lot.openingQuantity > 0 { parts.append("opening lot \(lot.openingQuantity) for \(lot.openingCost.credits)") }
        switch sale {
        case .sell(let quote): parts.append("sell \(quote.quantity) for \(quote.total.credits)")
        case .warehouseFull: parts.append("warehouse full")
        case .noBid: parts.append("no bid")
        case .signed: parts.append("stays aboard")
        }
        return parts.joined(separator: ", ")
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
