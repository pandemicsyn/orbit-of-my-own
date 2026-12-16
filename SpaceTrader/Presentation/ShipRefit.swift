import GameCore
import SwiftUI

extension InstallationCost {
    var breakdown: String {
        guard rigging > 0 else { return "" }
        let hardware = parts == 0 ? "From locker" : "\(parts.credits) parts"
        return "\(hardware) · \(rigging.credits) one-time rigging for this mount."
    }

    func status(installed: Bool, stored: Int) -> String {
        if installed { return "Fitted" }
        return total == 0 ? "Locker × \(stored)" : total.credits
    }
}

struct ShipRefit: View {
    let harbor: Harbor
    let ship: ShipState
    let hull: ShipHullDefinition
    let locked: Bool

    private enum Rack: String, CaseIterable {
        case builder = "Builder", utility = "Utility", service = "Service"
    }
    private struct Review {
        let command: GameCommand
        let action: String
        let price: Int
        let detail: String
    }

    @State private var rack: Rack
    private var fit: ShipPlanFit { harbor.navigation.proposal(for: ship) }
    private var part: ShipSystem? { fit.system }
    private var utility: UtilityFitting? { fit.utility }

    private func propose(_ selection: ShipPlanFit) {
        harbor.navigation.propose(selection, on: ship)
    }
    @State private var review: Review?
    @State private var completed: ShipPlanFit?
    @State private var route = LoadSelection()
    @State private var showTrial = false
    private var catalog: GameCatalog { harbor.catalog }
    private var state: GameState { harbor.state }
    private var port: StationID { harbor.port }
    private var preview: ShipState {
        switch rack {
        case .builder, .utility: return fit.applying(to: ship)
        case .service:
            var restored = ship
            restored.condition = 100
            return restored
        }
    }

    init(harbor: Harbor, ship: ShipState, hull: ShipHullDefinition, service: Bool, locked: Bool) {
        self.harbor = harbor
        self.ship = ship
        self.hull = hull
        self.locked = locked
        let draft = harbor.navigation.proposal(for: ship)
        let utilityFirst = hull.systems.isEmpty || (draft.system == ship.system && draft.utility != ship.fitting)
        _rack = State(initialValue: service ? .service : (utilityFirst ? .utility : .builder))
    }

    var body: some View {
        harbor.panelLayout {
            VStack(spacing: 0) {
                if showTrial {
                    HStack {
                        BackKey(destination: "refit") { showTrial = false }
                            .accessibilityIdentifier("refit.back")
                            .preference(key: HarborDepth.self, value: 2)
                        Spacer()
                        ShipPortrait(finish: ShipFinish(hull, ship: preview)).frame(width: 77, height: 43)
                        Text(previewTitle).font(.headline)
                    }.padding(.horizontal, harbor.inset)
                    DockRule()
                }
                WorkPane {
                    if showTrial { comparison(summary: false).padding(harbor.inset) }
                    else { workbench }
                }.id(showTrial)
            }
            HarborAction(harbor: harbor) { controls }
        }
        .onChange(of: fit) { _, next in
            if next != completed { completed = nil }
            if rack == .service && next != ShipPlanFit(ship) {
                rack = next.system != ship.system ? .builder : .utility
            }
        }
        .selectionSound(showTrial)
        .selectionSound(part)
        .selectionSound(utility)
        .alert((review?.action ?? "Review refit") + "?", isPresented: Binding(
            get: { review != nil }, set: { if !$0 { review = nil } }
        ), presenting: review) { offer in
            Button(offer.price > 0 ? "Pay \(offer.price.credits)" : "Confirm") {
                if harbor.send(offer.command), case .install(let applied) = offer.command {
                    completed = applied.fit
                    harbor.navigation.propose(ShipPlanFit(ship), on: ship)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { offer in
            Text("\(ship.displayName) · \(ship.registration)\n\(offer.detail)\nBalance after work · \((harbor.player.credits - offer.price).credits)")
        }
    }

    private var wide: Bool { !harbor.narrow && harbor.width - harbor.listWidth >= 628 }

    private var workbench: some View {
        VStack(alignment: .leading, spacing: 0) {
            let height = wide ? min(225, max(174, harbor.height * 0.26)) : min(162, max(120, harbor.height * 0.20))
            let layout = wide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            layout {
                InspectionBay(harbor: harbor, ship: preview, hull: hull, detail: previewTitle, height: height, site: previewSite)
                if wide {
                    Rectangle().fill(PortPalette.seam).frame(width: 1, height: height)
                    comparison(summary: true)
                        .frame(width: min(434, (harbor.width - harbor.listWidth) * 0.49), height: height)
                        .background(PortPalette.deepSteel)
                } else {
                    comparison(summary: true)
                }
            }
            DockRule()
            if rack != .service {
                fitStrip
                DockRule()
            }
            VStack(alignment: .leading, spacing: 12) {
                Selector(choices: hull.systems.isEmpty ? [.utility, .service] : Rack.allCases,
                         selection: $rack) { $0.rawValue }
                    .portHint(locked || rack == .service ? nil : .refit(serviceTrips: state.ledger.serviceTrips))
                switch rack {
                case .builder: parts
                case .utility: utilities
                case .service: overhaul
                }
            }.padding(.horizontal, harbor.inset).padding(.vertical, 12)
        }
    }

    private var fitStrip: some View {
        let changed = fit != ShipPlanFit(ship)
        return HStack(spacing: 12) {
            fittingLabel("Builder", part?.spec.name ?? "Factory", changed: part != ship.system)
            Rectangle().fill(PortPalette.seam).frame(width: 1, height: 26)
            fittingLabel("Utility", utility?.title ?? "Empty", changed: utility != ship.fitting)
            if changed {
                Button { propose(ShipPlanFit(ship)) } label: {
                    Label("Reset", systemImage: "arrow.counterclockwise").font(.callout.bold())
                        .foregroundStyle(PortPalette.instrumentBlue).frame(minHeight: 44)
                }
                .buttonStyle(.console).accessibilityIdentifier("refit.reset")
                .consoleHelp("Discard the preview and restore the installed equipment.")
            }
        }
        .padding(.horizontal, harbor.inset).padding(.vertical, 4)
        .frame(minHeight: 56).background(PortPalette.instrument)
    }

    private func fittingLabel(_ label: String, _ name: String, changed: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            InstrumentLabel(changed ? "\(label) · New" : label, tone: changed ? PortPalette.brass : PortPalette.secondaryInk)
            Text(name).font(.callout.bold()).lineLimit(1).minimumScaleFactor(0.76)
                .foregroundStyle(changed ? PortPalette.keyLight : PortPalette.ink)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func comparison(summary: Bool) -> some View {
        return LoadComparison(harbor: harbor, hull: hull, origin: port, before: ship, after: preview, route: $route,
                              left: "Current", right: rack == .service ? "Serviced" : "Proposed",
                              inspect: summary ? { showTrial = true } : nil, compact: !wide)
    }

    private var previewSite: ShipDesign.Hardpoint? {
        switch rack {
        case .builder: (part ?? ship.system).flatMap { hull.design.plan?.systems[$0] }
        case .utility: (utility ?? ship.fitting).flatMap { hull.design.plan?.utilities[$0] }
        case .service: nil
        }
    }

    private var previewTitle: String {
        switch rack {
        case .builder: part?.spec.name ?? "Factory mount"
        case .utility: utility?.title ?? "Empty utility"
        case .service: "Overhaul"
        }
    }

    @ViewBuilder private var parts: some View {
        HStack(spacing: 8) {
            BuilderMark(builder: hull.builder).frame(width: 21, height: 15)
            InstrumentLabel(hull.builder.rawValue, tone: hull.builder.livery)
            Spacer()
            Text(ship.system?.spec.name ?? "Factory").font(.callout.bold())
        }
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 9), count: min(2, max(1, hull.systems.count))), spacing: 9) {
            ForEach(hull.systems, id: \.self) { option in
                let stored = harbor.player.storedSystem(option, at: port)
                let installed = ship.system == option
                let price = state.installation(option, on: ship, at: port, model: hull)
                let status = price.status(installed: installed, stored: stored)
                partButton(asset: option.asset, name: option.spec.name, status: status,
                           sample: preview.configured(system: option), site: hull.design.plan?.systems[option],
                           selected: part == option) {
                    propose(ShipPlanFit(system: option, utility: utility))
                }
            }
        }
        if let part {
            let spec = part.spec
            if part != ship.system { rigging(state.installation(part, on: ship, at: port, model: hull)) }
            Text("\(spec.category)   ·   \(spec.effects)").font(.callout.bold()).foregroundStyle(PortPalette.ink)
                .fixedSize(horizontal: false, vertical: true)
            if let site = hull.design.plan?.systems[part] {
                Text(site.note).font(.callout).foregroundStyle(PortPalette.secondaryInk)
            }
            if !catalog.suppliers(of: part, for: hull, on: state.currentTime).contains(port), harbor.player.storedSystem(part, at: port) == 0, ship.system != part {
                let dealers = harbor.ports.filter { catalog.suppliers(of: part, for: hull, on: state.currentTime).contains($0) }
                AccountLine("Stocked at", dealers.map(catalog.portName).joined(separator: " / "), color: PortPalette.brass)
            }
        }
        if ship.system == nil, part != nil {
            clearButton("Use factory mount", selected: false) { propose(ShipPlanFit(utility: utility)) }
        }
        if let old = ship.system {
            if !hull.systems.contains(old) {
                Text("This \(old.spec.name) can stay fitted. Once stored it will only fit a compatible \(old.spec.builder.rawValue) ship.")
                    .font(.callout).foregroundStyle(PortPalette.brass).fixedSize(horizontal: false, vertical: true)
            }
            clearButton("Store \(old.spec.name) at \(harbor.location)", selected: part == nil) { propose(ShipPlanFit(utility: utility)) }
        }
        capacityLine
    }

    @ViewBuilder private var utilities: some View {
        AccountLine("Utility slot", ship.fitting?.title ?? "Empty")
        HStack(spacing: 9) {
            ForEach(UtilityFitting.allCases, id: \.self) { item in
                let stored = harbor.player.stored(item, at: port)
                let price = state.installation(item, on: ship, at: port, model: hull)
                let status = price.status(installed: item == ship.fitting, stored: stored)
                partButton(asset: item.rawValue, name: item.title, status: status,
                           sample: preview.configured(with: item), site: hull.design.plan?.utilities[item],
                           selected: utility == item) {
                    propose(ShipPlanFit(system: part, utility: item))
                }
            }
        }
        if let utility, utility != ship.fitting {
            rigging(state.installation(utility, on: ship, at: port, model: hull))
        }
        if ship.fitting == nil, utility != nil {
            clearButton("Leave slot empty", selected: false) { propose(ShipPlanFit(system: part)) }
        }
        if let old = ship.fitting {
            clearButton("Store \(old.title) at \(harbor.location)", selected: utility == nil) { propose(ShipPlanFit(system: part)) }
        }
        if let utility, let site = hull.design.plan?.utilities[utility] {
            Text(site.note).font(.callout).foregroundStyle(PortPalette.secondaryInk)
        }
        capacityLine
    }

    @ViewBuilder private func rigging(_ price: InstallationCost) -> some View {
        if price.rigging > 0 {
            Text(price.breakdown).font(.callout).foregroundStyle(PortPalette.brass)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var capacityLine: some View {
        HStack(spacing: 16) {
            AccountLine("Hold", "\(ship.cargoCapacity) → \(preview.cargoCapacity)",
                        color: preview.cargoCapacity == ship.cargoCapacity ? PortPalette.ink : PortPalette.good)
            AccountLine("Tank", "\(ship.fuelCapacity) → \(preview.fuelCapacity)",
                        color: preview.fuelCapacity == ship.fuelCapacity ? PortPalette.ink : PortPalette.instrumentBlue)
        }
    }

    private func clearButton(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: "shippingbox") }
            .buttonStyle(StationKeyStyle(selected: selected))
            .accessibilityIdentifier("hangar.remove")
    }

    private func partButton(asset: String, name: String, status: String, sample: ShipState,
                            site: ShipDesign.Hardpoint?, selected: Bool, action: @escaping () -> Void) -> some View {
        let artwork = InstallationDetail(finish: ShipFinish(hull, ship: sample), site: site, fallback: asset)
        return Button(action: action) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    artwork.frame(width: wide ? 112 : 82, height: wide ? 64 : 56)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(name).font(.headline)
                        Text(status).font(.system(.callout, design: .monospaced, weight: .bold))
                    }.fixedSize()
                }
                VStack(spacing: 4) {
                    artwork.frame(height: 45)
                    Text(name).font(.callout.bold())
                    Text(status).font(.system(.caption, design: .monospaced, weight: .bold))
                }.lineLimit(1).minimumScaleFactor(0.8)
            }.padding(.vertical, 7)
        }
        .buttonStyle(StationKeyStyle(selected: selected))
        .accessibilityIdentifier("refit.\(asset)").accessibilityLabel("\(name), \(status)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var serviceBenefit: String {
        if ship.fuelPenalty > 0 {
            return "Removes the \(ship.fuelPenalty)% fuel penalty and restores full trade value."
        }
        if ship.condition == 100 { return "This hull is in factory condition." }
        return "Replenishes the wear reserve. Fuel use and trade value are unchanged."
    }

    @ViewBuilder private var overhaul: some View {
        SeriesNote(hull: hull, now: state.currentTime, catalog: catalog)
        SectionLabel("Full overhaul", detail: ship.condition == 100 ? "100%" : "\(ship.condition)% → 100%")
        ResourceGauge(value: ship.condition, capacity: 100, color: ship.fuelPenalty > 0 ? PortPalette.warning : PortPalette.good)
        if ship.fuelPenalty > 0 {
            AccountLine("Fuel penalty", "+\(ship.fuelPenalty)% → 0%", color: PortPalette.good)
            AccountLine("Trade value", "\(hull.tradeValue(at: ship.condition, on: state.currentTime).credits) → \(hull.tradeValue(at: 100, on: state.currentTime).credits)")
        } else {
            AccountLine("Wear reserve", "\(ship.condition - ShipWear.reserve) / \(100 - ShipWear.reserve) points")
            Text(serviceBenefit).font(.callout).foregroundStyle(PortPalette.good)
        }
        Text("Economy costs 1 point per flight, Standard 2 and Express 3. Trips over \(ShipWear.longHaulDays) days cost one extra. A parked ship takes no wear.")
            .font(.callout).foregroundStyle(PortPalette.secondaryInk)
        if let part = ship.system, part.spec.protection > 0 {
            Text("\(part.spec.name) saves \(part.spec.protection) point per flight, down to a minimum of 1.")
                .font(.callout).foregroundStyle(PortPalette.good)
        }
        Text("Below \(ShipWear.reserve)%, wear cuts trade value and increases fuel use. Wear stops at \(ShipWear.floor)%. Overhaul is optional and keeps all cargo and equipment.")
            .font(.callout).foregroundStyle(PortPalette.secondaryInk)
    }

    private func terms() throws -> Review {
        if rack == .service {
            let quote = try state.serviceQuote(for: ship.id, catalog: catalog)
            return Review(command: .service(quote), action: "Overhaul ship", price: quote.cost,
                          detail: "Restore condition to 100%. \(serviceBenefit)")
        }
        let quote = try state.outfitQuote(fit, for: ship.id, catalog: catalog)
        var lines: [String] = []
        var removed: [String] = []
        if quote.changesSystem {
            if let part { lines.append(line(part.spec.name, quote.builder)) }
            if let old = ship.system { removed.append(old.spec.name) }
        }
        if quote.changesUtility {
            if let utility { lines.append(line(utility.title, quote.utility)) }
            if let old = ship.fitting { removed.append(old.title) }
        }
        if quote.rigging > 0 { lines.append("One-time rigging · \(quote.rigging.credits)") }
        if !removed.isEmpty {
            lines.append("To your locker at \(harbor.location) · \(removed.joined(separator: ", "))")
        }
        lines.append("Hold \(ship.cargoCapacity) → \(preview.cargoCapacity)  ·  Tank \(ship.fuelCapacity) → \(preview.fuelCapacity)")
        return Review(command: .install(quote), action: "Confirm refit", price: quote.cost,
                      detail: lines.joined(separator: "\n"))
    }

    private func line(_ name: String, _ price: InstallationCost) -> String {
        name + " · " + (price.parts == 0 ? "From locker" : price.parts.credits)
    }

    private func priceLabel(_ mount: String, _ charge: InstallationCost, removed: Bool) -> some View {
        let amount = charge.total > 0 ? charge.total.credits : removed ? "Store" : "Locker"
        return HStack(spacing: 5) {
            Text(mount).foregroundStyle(PortPalette.secondaryInk)
            Text(amount).monospacedDigit().foregroundStyle(PortPalette.ink)
        }
    }

    @ViewBuilder private var controls: some View {
        switch Result(catching: terms) {
        case .success(let offer):
            let balance = harbor.player.credits - offer.price
            if balance < 0 {
                AccountLine("Short by", (-balance).credits, color: PortPalette.warning)
            } else {
                if case .install(let quote) = offer.command {
                    let horizontal = !harbor.landscape && (harbor.narrow ? harbor.width : harbor.width - harbor.listWidth) >= 500
                    let flow = horizontal ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 6))
                    flow {
                        HStack(spacing: 12) {
                            if quote.changesSystem { priceLabel("Builder", quote.builder, removed: part == nil) }
                            if quote.changesUtility { priceLabel("Utility", quote.utility, removed: utility == nil) }
                            Spacer(minLength: 0)
                        }
                        HStack(spacing: 8) {
                            Text("After work")
                            if !horizontal { Spacer(minLength: 0) }
                            Text(balance.credits).monospacedDigit().foregroundStyle(PortPalette.good)
                        }.fixedSize(horizontal: horizontal, vertical: true)
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.78)
                } else {
                    AccountLine("After work", balance.credits, color: PortPalette.good)
                }
            }
            Button {
                review = offer
            } label: {
                HStack {
                    Text(offer.action)
                    Spacer()
                    Text(offer.price > 0 ? offer.price.credits : "Free").monospacedDigit()
                }.padding(.horizontal, 6)
            }
            .disabled(locked || balance < 0)
            .buttonStyle(StationKeyStyle(primary: true, height: 46)).accessibilityIdentifier("refit.review")
            .consoleHelp(locked ? "This ship is committed to an order. Review its orders before fitting parts." :
                            balance < 0 ? "You need \((-balance).credits) more for this work." :
                            "Review the price and changes to cargo, fuel and performance.")
        case .failure(let error):
            let issue = error as? CommandRejection
            let complete = issue?.reason == .serviceUnavailable || (rack != .service && fit == ShipPlanFit(ship))
            let ready = completed == fit ? "Refit complete · \(fit.name)" : "As fitted · Select parts to preview a refit"
            let hint = complete && rack != .service ? ready : issue?.message
            Label(hint ?? "Work unavailable", systemImage: complete ? "checkmark.seal" : "info.circle")
                .font(.callout.bold()).foregroundStyle(complete ? PortPalette.good : PortPalette.brass)
                .frame(minHeight: 35)
        }
    }
}

/// Show the actual assembly against its load-bearing structure. A loose
/// inventory icon remains useful for a ship without an exterior drawing.
private struct InstallationDetail: View {
    let finish: ShipFinish
    let site: ShipDesign.Hardpoint?
    let fallback: String

    var body: some View {
        if let plan = finish.design.plan, let layer = site?.layer,
           let image = ShipPainter.image(finish, maxWidth: 1_024) {
            GeometryReader { proxy in
                let width = proxy.size.width, height = proxy.size.height
                let scale = min(width / (CGFloat(layer.width) * 1.12), height / (CGFloat(layer.height) * 1.16))
                let x = CGFloat(layer.x) + CGFloat(layer.width) / 2
                let y = CGFloat(layer.y) + CGFloat(layer.height) / 2
                Image(decorative: image, scale: 1).resizable().interpolation(.high)
                    .frame(width: plan.width * scale, height: plan.height * scale)
                    .position(x: width / 2 + (plan.width / 2 - x) * scale,
                              y: height / 2 + (plan.height / 2 - y) * scale)
            }
            .clipped().background(PortPalette.deepSteel.opacity(0.85))
            .clipShape(ClippedPlate(cut: 5))
            .overlay { ClippedPlate(cut: 5).stroke(PortPalette.seam) }
            .accessibilityHidden(true)
        } else {
            Image(fallback).resizable().interpolation(.high).scaledToFit()
        }
    }
}
