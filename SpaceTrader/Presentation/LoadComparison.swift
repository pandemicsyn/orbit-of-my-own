import GameCore
import OrbitalMechanics
import SwiftUI

struct LoadSelection {
    var target: StationID?
    var goods: CommodityID?
    var burn: BurnProfile?
}

/// No waiting for a better window on either side. Only the ship changes.
/// The cargo price, launch time, fuel price and destination bids are shared.
struct LoadComparison: View {
    let harbor: Harbor
    let hull: ShipHullDefinition
    let origin: StationID
    let before: ShipState
    let after: ShipState
    @Binding var route: LoadSelection
    var left = "Current"
    var right = "Preview"
    var inspect: (() -> Void)?
    var compact = false
    private var catalog: GameCatalog { harbor.catalog }
    private var ports: [StationID] { harbor.ports.filter { $0 != origin } }
    private var commodities: [CommodityDefinition] {
        catalog.commodities.values.sorted { $0.displayName < $1.displayName }
    }

    private var burns: [BurnProfile] {
        hull.burns.filter { mode in
            catalog.hulls[before.hull]?.burns.contains(mode) == true && catalog.hulls[after.hull]?.burns.contains(mode) == true
        }
    }

    var body: some View {
        let lane = catalog.suggestedLane(for: hull, fitted: after, from: origin, among: catalog.freightLanes)
        let selectedBurn = route.burn.flatMap { burns.contains($0) ? $0 : nil }
        let target = route.target.flatMap { ports.contains($0) ? $0 : nil }
        if let destination = target ?? lane?.destination ?? ports.first,
           let item = route.goods ?? lane?.commodity ?? hull.bay?.commodity ?? commodities.first?.id,
           let profile = selectedBurn ?? burns.first {
            let original = trial(before, to: destination, loading: item, profile: profile)
            let proposed = trial(after, to: destination, loading: item, profile: profile)
            if let inspect {
                Button(action: inspect) {
                    summary(original, proposed, port: destination, item: item, profile: profile)
                }
                .buttonStyle(.console).accessibilityIdentifier("refit.trial")
                .accessibilityHint("Edit the trial route and compare both loads")
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    SectionLabel("Loaded route", detail: "From \(catalog.portName(origin))")
                    HStack(spacing: 7) {
                        choice("To", catalog.portName(destination)) {
                            ForEach(ports, id: \.self) { id in Button(catalog.portName(id)) { route.target = id } }
                        }
                        choice("Load", catalog.good(item)) {
                            ForEach(commodities, id: \.id) { good in
                                Button(good.displayName) { route.goods = good.id }
                                    .disabled(!catalog.hasStorage(for: good.id, in: before.configuration.bay) &&
                                              !catalog.hasStorage(for: good.id, in: after.configuration.bay))
                            }
                        }
                        choice("Burn", profile.rawValue.capitalized) {
                            ForEach(burns, id: \.self) { mode in Button(mode.rawValue.capitalized) { route.burn = mode } }
                        }
                    }
                    if let original, let proposed {
                        readings(original, proposed)
                    } else if let storage = catalog.commodities[item]?.storage,
                              !catalog.hasStorage(for: item, in: before.configuration.bay) ||
                              !catalog.hasStorage(for: item, in: after.configuration.bay) {
                        let unfit = [before, after].filter { !catalog.hasStorage(for: item, in: $0.configuration.bay) }
                        ForEach(unfit.indices, id: \.self) { index in
                            AccountLine(catalog.hulls[unfit[index].hull]?.displayName ?? unfit[index].displayName,
                                        storage.title + " tanks required", color: PortPalette.warning)
                        }
                        if let trip = proposed ?? original {
                            let carrier = proposed == nil ? before : after
                            let name = catalog.hulls[carrier.hull]?.displayName ?? carrier.displayName
                            AccountLine(name + " load", "\(trip.quantity) × \(catalog.good(item))")
                            AccountLine("In flight", elapsed(trip))
                            AccountLine("Reserve", reserve(trip))
                            if let quote = trip.forecast {
                                AccountLine(quote.manifest.contract?.lane.name ?? "Spot estimate",
                                            quote.net.netText, color: quote.net.netColor)
                            }
                        }
                    } else {
                        Text("This load cannot be quoted on both ships. Try another cargo or burn.")
                            .font(.callout).foregroundStyle(PortPalette.warning)
                    }
                }
            }
        } else {
            Text("No common route or burn available.").font(.callout).foregroundStyle(PortPalette.warning)
        }
    }

    private func summary(_ a: DealerTrial?, _ b: DealerTrial?, port: StationID,
                         item: CommodityID, profile: BurnProfile) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "point.topleft.down.to.point.bottomright.curvepath").font(.callout)
                Text("\(catalog.portName(port))  ·  \(catalog.good(item))")
                    .font(.callout.bold())
                Spacer(minLength: 2)
                Text("Route check").font(.caption.bold())
                Image(systemName: "chevron.right").font(.caption.bold())
            }
            .foregroundStyle(PortPalette.brass)
            if let a, let b {
                if compact {
                    HStack {
                        Text("\(a.quantity) → \(b.quantity) items")
                        Spacer()
                        Text("\(a.full.fuelRequired) → \(b.full.fuelRequired) fuel")
                        Spacer()
                        Text(b.full.withinTank ? daily(b, includeUnit: true) : "Out of range")
                            .foregroundStyle(!b.full.withinTank || (b.forecast?.net ?? 0) < 0 ? PortPalette.warning : PortPalette.instrumentBlue)
                    }.font(.system(.caption, design: .monospaced, weight: .bold))
                        .lineLimit(1).minimumScaleFactor(0.72)
                } else {
                    Grid(horizontalSpacing: 7, verticalSpacing: 6) {
                        GridRow {
                            InstrumentLabel(profile.rawValue)
                            InstrumentLabel(left).frame(maxWidth: .infinity, alignment: .trailing)
                            InstrumentLabel(right, tone: PortPalette.brass).frame(maxWidth: .infinity, alignment: .trailing)
                        }
                        row("Items", a.quantity.formatted(), b.quantity.formatted())
                        row("Fuel", a.full.fuelRequired.formatted(), b.full.fuelRequired.formatted())
                        row("Reserve", reserve(a), reserve(b), warning: !b.full.withinTank)
                        row("Flight", elapsed(a), elapsed(b))
                        row("Net / day", daily(a), daily(b), warning: (b.forecast?.net ?? 0) < 0)
                    }.font(.system(size: 14, weight: .semibold, design: .monospaced))
                }
            } else { Text("Change route or cargo").font(.caption) }
        }
        .lineLimit(1).minimumScaleFactor(0.70)
        .padding(.horizontal, 15).padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(PortPalette.deepSteel)
        .contentShape(Rectangle())
    }

    private func trial(_ ship: ShipState, to port: StationID, loading item: CommodityID, profile: BurnProfile) -> DealerTrial? {
        harbor.state.loadTrial(ship, at: origin, to: port, loading: item, burn: profile,
                               catalog: catalog, planner: harbor.store.transferPlanner, searchForWindow: false)
    }

    private func choice<Items: View>(_ label: String, _ name: String, @ViewBuilder items: () -> Items) -> some View {
        Menu(content: items) {
            VStack(alignment: .leading, spacing: 3) {
                InstrumentLabel(label)
                HStack(spacing: 4) {
                    Text(name).font(.callout.bold()).foregroundStyle(PortPalette.ink)
                    #if os(iOS)
                    Spacer(minLength: 1)
                    Image(systemName: "chevron.down").font(.caption.bold()).foregroundStyle(PortPalette.brass)
                    #endif
                }.lineLimit(1).minimumScaleFactor(0.66)
            }
            .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading).contentShape(Rectangle())
        }
        .accessibilityLabel(label + " " + name)
        #if os(macOS)
        .menuStyle(.borderlessButton)
        #endif
        .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 48)
        .background(PortPalette.deepSteel, in: ClippedPlate(cut: 4))
        .overlay { ClippedPlate(cut: 4).stroke(PortPalette.seam) }
    }

    @ViewBuilder private func readings(_ a: DealerTrial, _ b: DealerTrial) -> some View {
        let price = catalog.stations[origin]?.services.propellantUnitPrice ?? 0
        let costA = a.full.fuelRequired * price
        let costB = b.full.fuelRequired * price
        Grid(horizontalSpacing: 8, verticalSpacing: 9) {
            GridRow {
                InstrumentLabel("Full tank").frame(maxWidth: .infinity, alignment: .leading)
                InstrumentLabel(left).frame(maxWidth: .infinity, alignment: .trailing)
                InstrumentLabel(right, tone: PortPalette.brass).frame(maxWidth: .infinity, alignment: .trailing)
            }
            row("Load", "\(a.quantity) items", "\(b.quantity) items")
            row("Cargo cost", a.cost?.credits ?? "Low stock", b.cost?.credits ?? "Low stock")
            row("Fuel used", "\(a.full.fuelRequired)", "\(b.full.fuelRequired)")
            row("Fuel cost", costA.credits, costB.credits)
            row("Reserve", reserve(a), reserve(b), warning: !b.full.withinTank)
            row("In flight", elapsed(a), elapsed(b))
            row("Wear", wear(before, a), wear(after, b))
            row("Est. net", a.forecast?.net.netText ?? "—", b.forecast?.net.netText ?? "—",
                warning: (b.forecast?.net ?? 0) < 0)
            row("Net / day", daily(a), daily(b), warning: (b.forecast?.net ?? 0) < 0)
        }
        .font(.system(size: 14, weight: .semibold, design: .monospaced))
        .lineLimit(1).minimumScaleFactor(0.66)
        if let offer = b.forecast?.manifest.contract {
            AccountLine("\(right) contract", offer.lane.name, color: PortPalette.good)
        }
        if (a.forecast?.unsold ?? 0) + (b.forecast?.unsold ?? 0) > 0 {
            AccountLine("Unsold on arrival", "\(a.forecast?.unsold ?? 0) / \(b.forecast?.unsold ?? 0) items",
                        color: PortPalette.warning)
        }
        Text("Launch now with each hold full. Net includes fuel burned and the best available job or spot bids. Cargo purchases require local stock.")
            .font(.caption).foregroundStyle(PortPalette.secondaryInk)
    }

    private func row(_ label: String, _ first: String, _ second: String, warning: Bool = false) -> some View {
        GridRow {
            Text(label).font(.system(size: 14)).foregroundStyle(PortPalette.secondaryInk).gridColumnAlignment(.leading)
            Text(first).gridColumnAlignment(.trailing)
            Text(second).gridColumnAlignment(.trailing)
                .foregroundStyle(warning ? PortPalette.warning : (first == second ? PortPalette.ink : PortPalette.brass))
        }
    }

    private func reserve(_ trial: DealerTrial) -> String {
        trial.full.withinTank ? "\(trial.full.projectedArrivalFuel)" : "Out of range"
    }

    private func elapsed(_ trial: DealerTrial) -> String {
        let q = trial.full
        return q.withinTank ? GameTimeText.interval(q.arrivalElapsedSeconds - q.departureElapsedSeconds) : "—"
    }

    private func wear(_ ship: ShipState, _ trial: DealerTrial) -> String {
        let q = trial.full
        guard q.withinTank else { return "—" }
        let amount = ship.wear(for: q.burnProfile, duration: q.arrivalElapsedSeconds - q.departureElapsedSeconds)
        return "\(ship.condition)% → \(ship.condition - amount)%"
    }

    private func daily(_ trial: DealerTrial, includeUnit: Bool = false) -> String {
        guard let forecast = trial.forecast else { return "—" }
        return forecast.ratePerDay.formatted(.number.precision(.fractionLength(2))) + (includeUnit ? " cr/day" : " cr")
    }
}
