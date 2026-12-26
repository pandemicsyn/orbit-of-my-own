import GameCore
import OrbitalMechanics
import SwiftUI

struct LoadSelection {
    var target: StationID?
    var goods: CommodityID?
    var burn: BurnProfile?
}

/// No waiting for a better window on either side. Only the ship changes.
/// The cargo price, launch time and fuel price are shared. Bids follow arrival.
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
        // Keep the suggested crossing steady as the captain tries different mounts.
        let reference = before.id == after.id ? before : after
        let lane = catalog.suggestedLane(for: hull, fitted: reference, from: origin, among: catalog.freightLanes)
        let selectedBurn = route.burn.flatMap { burns.contains($0) ? $0 : nil }
        let target = route.target.flatMap { ports.contains($0) ? $0 : nil }
        if let destination = target ?? lane?.destination ?? ports.first,
           let item = route.goods ?? lane?.commodity ?? hull.bay?.commodity ?? commodities.first?.id,
           let profile = selectedBurn ?? burns.first {
            let check = harbor.state.refitRoute(from: origin, to: destination, loading: item, burn: profile,
                                               before: before, after: after, catalog: catalog,
                                               planner: harbor.store.transferPlanner)
            let original = check.current, proposed = check.proposed
            if let inspect {
                Button(action: inspect) {
                    summary(check, port: destination, item: item, profile: profile)
                }
                .buttonStyle(.console).accessibilityIdentifier("refit.trial")
                .accessibilityHint("Edit the trial route and compare both loads")
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    SectionLabel("Loaded route", detail: "From \(catalog.portName(origin))")
                    // Side by side when the three fit the pane; stacked in a
                    // narrow pane or at large text.
                    let menus = Group {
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
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 7) { menus }
                        VStack(spacing: 7) { menus }
                    }
                    if let job = harbor.state.newlyAvailableWork(before: before, after: after, burn: profile,
                                                                catalog: catalog, planner: harbor.store.transferPlanner),
                       let forecast = job.forecast, let offer = forecast.manifest.contract {
                        VStack(alignment: .leading, spacing: 4) {
                            InstrumentLabel("New work on the board · \(profile.rawValue)", tone: PortPalette.good)
                            Text(offer.lane.name).font(.headline)
                            Text("\(job.quantity) × \(catalog.good(offer.commodity)) to \(catalog.portName(offer.destination)) · \(elapsed(job))")
                            Text("Buy for \(job.cost?.credits ?? "—") · Est. net \(forecast.net.netText) on this posting")
                        }
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("refit.newWork")
                        DockRule()
                    }
                    if let original, let proposed {
                        if let pair = check.matched {
                            matchedReadings(pair, item: item)
                        } else {
                            Text("No matching purchase quote here. With low stock, a full hold only tests range.")
                                .font(.callout).foregroundStyle(PortPalette.warning)
                        }
                        DockRule()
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

    private func summary(_ check: RefitRoute, port: StationID,
                         item: CommodityID, profile: BurnProfile) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 7) {
                Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                Text(catalog.portName(port))
                Spacer(minLength: 2)
                Text("Route check")
                Image(systemName: "chevron.right")
            }.font(.callout.bold()).foregroundStyle(PortPalette.brass)
            if let pair = check.matched {
                let a = pair.current, b = pair.proposed
                Text("\(profile.rawValue.capitalized)  ·  \(a.quantity) × \(catalog.good(item))")
                    .font(.caption.bold()).foregroundStyle(PortPalette.secondaryInk)
                if compact {
                    Text("Fuel  \(a.full.fuelRequired) → \(b.full.fuelRequired)   ·   \(pair.currentFuelCost.credits) → \(pair.proposedFuelCost.credits)")
                        .font(.system(.caption, design: .monospaced, weight: .bold))
                } else {
                    Grid(horizontalSpacing: 7, verticalSpacing: 5) {
                        row("Fuel", a.full.fuelRequired.formatted(), b.full.fuelRequired.formatted())
                        row("Replace", pair.currentFuelCost.credits, pair.proposedFuelCost.credits)
                        row("Flight", elapsed(a), elapsed(b))
                    }.font(.system(size: 14, weight: .semibold, design: .monospaced))
                }
                if let old = check.current, let new = check.proposed, old.quantity != new.quantity {
                    Text("Full hold  \(old.quantity) → \(new.quantity) items")
                        .font(.caption.bold()).foregroundStyle(new.quantity < old.quantity ? PortPalette.warning : PortPalette.good)
                }
                Text(outcome(pair)).font(.callout.bold())
                    .foregroundStyle(pair.flights != nil ? PortPalette.good : PortPalette.brass)
            } else {
                Text("No shared load · Change route or cargo").font(.caption)
            }
        }
        .lineLimit(1).minimumScaleFactor(0.70)
        .padding(.horizontal, 15).padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(PortPalette.deepSteel)
        .contentShape(Rectangle())
    }

    private func outcome(_ pair: RefitRoute.MatchedLoad) -> String {
        guard let saving = pair.savings else {
            if !pair.current.full.withinTank && !pair.proposed.full.withinTank { return "Both out of range" }
            return pair.current.full.withinTank ? "\(right) out of range" : "Only \(right) in range"
        }
        if let flights = pair.flights {
            return "Save \(saving.credits) · Fuel pays back in \(flights.formatted()) \(flights == 1 ? "flight" : "flights")"
        }
        return Self.fuelResult(saving: saving, installation: pair.installation)
    }

    static func fuelResult(saving: Int, installation: Int?) -> String {
        let free = installation == 0 ? "Free fit · " : ""
        if saving < 0 { return free + "Fuel costs \(saving.magnitude.formatted()) cr more per flight" }
        if saving > 0 { return free + "Save \(saving.credits) per flight" }
        return (installation ?? 0) == 0 ? free + "Same fuel cost" : "Same fuel cost · No fuel payback"
    }

    @ViewBuilder private func matchedReadings(_ pair: RefitRoute.MatchedLoad, item: CommodityID) -> some View {
        let a = pair.current, b = pair.proposed
        SectionLabel("To " + catalog.portName(StationID(rawValue: a.full.destination.rawValue)), detail: "\(a.quantity) × \(catalog.good(item))")
        Grid(horizontalSpacing: 8, verticalSpacing: 7) {
            GridRow {
                InstrumentLabel("Launch now").frame(maxWidth: .infinity, alignment: .leading)
                InstrumentLabel(left).frame(maxWidth: .infinity, alignment: .trailing)
                InstrumentLabel(right, tone: PortPalette.brass).frame(maxWidth: .infinity, alignment: .trailing)
            }
            row("Fuel required", "\(a.full.fuelRequired)", "\(b.full.fuelRequired)")
            row("Replacement", pair.currentFuelCost.credits, pair.proposedFuelCost.credits)
            row("Reserve", reserve(a), reserve(b), warning: !b.full.withinTank)
            row("In flight", elapsed(a), elapsed(b))
            row("Condition", wear(before, a), wear(after, b))
            row("Overhaul after", overhaul(before, a), overhaul(after, b))
            row("Hold", "\(before.cargoCapacity)", "\(after.cargoCapacity)")
            row("Tank", "\(before.fuelCapacity)", "\(after.fuelCapacity)")
            row("Berths", seats(before), seats(after))
        }.font(.system(size: 14, weight: .semibold, design: .monospaced))
            .lineLimit(1).minimumScaleFactor(0.7)
        if let old = catalog.hulls[before.hull], let new = catalog.hulls[after.hull] {
            let lost = old.capabilities(on: before).subtracting(new.capabilities(on: after))
            let gained = new.capabilities(on: after).subtracting(old.capabilities(on: before))
            if !gained.isEmpty { AccountLine("Gains", gained.equipmentList, color: PortPalette.good) }
            if !lost.isEmpty { AccountLine("Loses", lost.equipmentList, color: PortPalette.warning) }
        }
        if let cost = pair.installation {
            AccountLine("Installation today", cost.credits)
        }
        Text(outcome(pair)).font(.headline).foregroundStyle(pair.flights == nil ? PortPalette.brass : PortPalette.good)
            .accessibilityIdentifier("refit.payback")
        if let change = pair.secondsChange, change != 0 {
            Text("\(GameTimeText.interval(abs(change))) \(change < 0 ? "faster" : "slower") per crossing")
                .font(.callout.bold()).foregroundStyle(PortPalette.instrumentBlue)
        }
        Text("Same load, full tanks · Fuel at \(pair.unitPrice.credits) per unit here. Payback assumes this crossing at today’s rates and condition. Service, time and sales are separate.")
            .font(.caption).foregroundStyle(PortPalette.secondaryInk)
    }

    private func seats(_ ship: ShipState) -> String {
        catalog.hulls[ship.hull].map { String($0.passengerSeats(on: ship)) } ?? "—"
    }

    /// A console face for the native route menus: label above, choice below.
    private func choice<Items: View>(_ label: String, _ name: String, @ViewBuilder items: @escaping () -> Items) -> some View {
        ConsoleMenu(label, value: name, showsTitle: true, content: items)
    }

    @ViewBuilder private func readings(_ a: DealerTrial, _ b: DealerTrial) -> some View {
        SectionLabel("Full holds", detail: a.quantity == b.quantity ? "Work estimate" : "Different loads")
        Grid(horizontalSpacing: 8, verticalSpacing: 9) {
            GridRow {
                InstrumentLabel("Full tank").frame(maxWidth: .infinity, alignment: .leading)
                InstrumentLabel(left).frame(maxWidth: .infinity, alignment: .trailing)
                InstrumentLabel(right, tone: PortPalette.brass).frame(maxWidth: .infinity, alignment: .trailing)
            }
            row("Load", "\(a.quantity) items", "\(b.quantity) items")
            row("Cargo cost", a.cost?.credits ?? "Low stock", b.cost?.credits ?? "Low stock")
            row("Fuel used", "\(a.full.fuelRequired)", "\(b.full.fuelRequired)")
            row("Fuel cost", fuelCost(a), fuelCost(b))
            row("Reserve", reserve(a), reserve(b), warning: !b.full.withinTank)
            row("In flight", elapsed(a), elapsed(b))
            row("Wear", wear(before, a), wear(after, b))
            row("Est. net", a.forecast?.net.netText ?? "—", b.forecast?.net.netText ?? "—",
                warning: (b.forecast?.net ?? 0) < 0)
            row("Net / day", daily(a), daily(b), warning: (b.forecast?.net ?? 0) < 0)
        }
        .font(.system(size: 14, weight: .semibold, design: .monospaced))
        .lineLimit(1).minimumScaleFactor(0.66)
        if let offer = a.forecast?.manifest.contract {
            AccountLine("\(left) contract", offer.lane.name)
        }
        if let offer = b.forecast?.manifest.contract {
            AccountLine("\(right) contract", offer.lane.name, color: PortPalette.good)
        }
        if (a.forecast?.unsold ?? 0) > 0 || (b.forecast?.unsold ?? 0) > 0 {
            AccountLine("Unsold on arrival", "\(a.forecast?.unsold ?? 0) / \(b.forecast?.unsold ?? 0) items",
                        color: PortPalette.warning)
        }
        Text("Fresh loads, subject to cash and stock. Net uses fuel burned and the best quoted job or spot bids. Sales and bonuses may change.")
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

    private func fuelCost(_ trial: DealerTrial) -> String {
        guard let price = catalog.stations[origin]?.services.propellantUnitPrice, price > 0,
              let value = Int(exactly: Int128(trial.full.fuelRequired) * Int128(price)) else { return "—" }
        return value.credits
    }

    private func reserve(_ trial: DealerTrial) -> String {
        trial.full.withinTank ? "\(trial.full.projectedArrivalFuel)" : "Out of range"
    }

    private func elapsed(_ trial: DealerTrial) -> String {
        let q = trial.full
        return q.withinTank ? GameTimeText.interval(q.flightDurationSeconds) : "—"
    }

    private func wear(_ ship: ShipState, _ trial: DealerTrial) -> String {
        let q = trial.full
        guard q.withinTank else { return "—" }
        let amount = ship.wear(for: q.burnProfile, duration: q.flightDurationSeconds)
        return "\(ship.condition)% → \(ship.condition - amount)%"
    }

    private func overhaul(_ ship: ShipState, _ trial: DealerTrial) -> String {
        guard trial.full.withinTank, let model = catalog.hulls[ship.hull] else { return "—" }
        let wear = ship.wear(for: trial.full.burnProfile, duration: trial.full.flightDurationSeconds)
        return model.serviceCost(at: ship.condition - wear, on: GameTime(elapsedSeconds: trial.full.arrivalElapsedSeconds)).credits
    }

    private func daily(_ trial: DealerTrial) -> String {
        guard let forecast = trial.forecast else { return "—" }
        return forecast.ratePerDay.formatted(.number.precision(.fractionLength(2))) + " cr"
    }
}
