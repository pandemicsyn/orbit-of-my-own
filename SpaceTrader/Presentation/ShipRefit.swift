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
    @State private var part: ShipSystem?
    @State private var utility: UtilityFitting?
    @State private var review: Review?
    @State private var route = LoadSelection()
    @State private var showTrial = false
    private var catalog: GameCatalog { harbor.catalog }
    private var state: GameState { harbor.state }
    private var port: StationID { harbor.port }
    private var preview: ShipState {
        switch rack {
        case .builder: return ship.configured(system: part)
        case .utility: return ship.configured(with: utility)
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
        _rack = State(initialValue: service ? .service : (hull.systems.isEmpty ? .utility : .builder))
        _part = State(initialValue: hull.systems.first { $0 != ship.system })
        _utility = State(initialValue: UtilityFitting.allCases.first { $0 != ship.fitting })
    }

    var body: some View {
        harbor.panelLayout {
            WorkPane {
                if showTrial {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Button { showTrial = false } label: {
                                Label("Back to refit", systemImage: "chevron.left")
                                    .foregroundStyle(PortPalette.brass).font(.callout.bold())
                                    .frame(minHeight: 44)
                            }.buttonStyle(.plain).accessibilityIdentifier("refit.back")
                            Spacer()
                            ShipPortrait(finish: ShipFinish(hull, ship: preview)).frame(width: 77, height: 43)
                            Text(previewTitle).font(.headline)
                        }
                        comparison(summary: false)
                    }.padding(harbor.inset)
                } else {
                    workbench
                }
            }.id(showTrial)
            HarborAction(harbor: harbor) { controls }
        }
        .selectionSound(showTrial)
        .selectionSound(part)
        .selectionSound(utility)
        .alert((review?.action ?? "Review refit") + "?", isPresented: Binding(
            get: { review != nil }, set: { if !$0 { review = nil } }
        ), presenting: review) { offer in
            Button(offer.price > 0 ? "Pay \(offer.price.credits)" : "Confirm") {
                _ = harbor.send(offer.command)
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
            VStack(alignment: .leading, spacing: 12) {
                Selector(choices: hull.systems.isEmpty ? [.utility, .service] : Rack.allCases,
                         selection: $rack) { $0.rawValue }
                switch rack {
                case .builder: parts
                case .utility: utilities
                case .service: overhaul
                }
            }.padding(.horizontal, harbor.inset).padding(.vertical, 12)
        }
    }

    private func comparison(summary: Bool) -> some View {
        let original: ShipState
        switch rack {
        case .builder where part != nil && part == ship.system: original = ship.configured(system: nil)
        case .utility where utility != nil && utility == ship.fitting: original = ship.configured(with: nil)
        default: original = ship
        }
        return LoadComparison(harbor: harbor, hull: hull, origin: port, before: original, after: preview, route: $route,
                              left: original == ship ? "Current" : "Without", right: original == ship ? "Preview" : "Fitted",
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
                           sample: ship.configured(system: option), site: hull.design.plan?.systems[option],
                           selected: part == option) {
                    part = option
                }
            }
        }
        if let part {
            let spec = part.spec
            rigging(state.installation(part, on: ship, at: port, model: hull))
            Text("\(spec.category)   ·   \(spec.effects)").font(.callout.bold()).foregroundStyle(PortPalette.ink)
                .fixedSize(horizontal: false, vertical: true)
            if let site = hull.design.plan?.systems[part] {
                Text(site.note).font(.callout).foregroundStyle(PortPalette.secondaryInk)
            }
            if !catalog.suppliers(of: part).contains(port), harbor.player.storedSystem(part, at: port) == 0, ship.system != part {
                let dealers = harbor.ports.filter { catalog.suppliers(of: part).contains($0) }
                AccountLine("Stocked at", dealers.map(catalog.portName).joined(separator: " / "), color: PortPalette.brass)
            }
        }
        if let old = ship.system {
            if !hull.systems.contains(old) {
                Text("This \(old.spec.name) can stay fitted. Once stored it will only fit a compatible \(old.spec.builder.rawValue) ship.")
                    .font(.callout).foregroundStyle(PortPalette.brass).fixedSize(horizontal: false, vertical: true)
            }
            clearButton("Store \(old.spec.name) at \(harbor.location)", selected: part == nil) { part = nil }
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
                           sample: ship.configured(with: item), site: hull.design.plan?.utilities[item],
                           selected: utility == item) {
                    utility = item
                }
            }
        }
        if let utility {
            rigging(state.installation(utility, on: ship, at: port, model: hull))
        }
        if let old = ship.fitting {
            clearButton("Store \(old.title) at \(harbor.location)", selected: utility == nil) { utility = nil }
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
        SectionLabel("Full overhaul", detail: ship.condition == 100 ? "100%" : "\(ship.condition)% → 100%")
        ResourceGauge(value: ship.condition, capacity: 100, color: ship.fuelPenalty > 0 ? PortPalette.warning : PortPalette.good)
        if ship.fuelPenalty > 0 {
            AccountLine("Fuel penalty", "+\(ship.fuelPenalty)% → 0%", color: PortPalette.good)
            AccountLine("Trade value", "\(hull.tradeValue(at: ship.condition).credits) → \(hull.tradeValue.credits)")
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
        let capacities = "\(preview.cargoCapacity) hold · \(preview.fuelCapacity) tank. Fuel level stays at \(ship.fuel)."
        func fee(_ price: InstallationCost) -> String { price.rigging > 0 ? "\n" + price.breakdown : "" }
        switch rack {
        case .service:
            let quote = try state.serviceQuote(for: ship.id, catalog: catalog)
            return Review(command: .service(quote), action: "Overhaul ship", price: quote.cost,
                          detail: "Restore condition to 100%. \(serviceBenefit)")
        case .builder:
            let quote = try state.systemQuote(part, for: ship.id, catalog: catalog)
            let removed = ship.system.map { "\n\($0.spec.name) goes into storage at \(harbor.location)." } ?? ""
            let description = part.map { $0.spec.effects + "\n" } ?? ""
            return Review(command: .install(quote), action: part.map { "Fit \($0.spec.name)" } ?? "Clear mount",
                          price: quote.cost, detail: description + capacities + removed +
                              (part.map { fee(state.installation($0, on: ship, at: port, model: hull)) } ?? ""))
        case .utility:
            guard harbor.player.activeShip == ship.id else {
                throw CommandRejection(reason: .unknownShip, message: "Board this ship to change its utility fitting.")
            }
            let cost = try state.refitCost(utility, ship: ship.id, catalog: catalog)
            let removed = ship.fitting.map { "\n\($0.title) goes into storage at \(harbor.location)." } ?? ""
            return Review(command: .refit(utility, ship: ship.id),
                          action: utility.map { "Fit \($0.title.lowercased())" } ?? "Clear slot",
                          price: cost, detail: capacities + removed +
                              (utility.map { fee(state.installation($0, on: ship, at: port, model: hull)) } ?? ""))
        }
    }

    @ViewBuilder private var controls: some View {
        switch Result(catching: terms) {
        case .success(let offer):
            let balance = harbor.player.credits - offer.price
            if balance < 0 {
                AccountLine("Short by", (-balance).credits, color: PortPalette.warning)
            } else {
                AccountLine("After work", balance.credits, color: PortPalette.good)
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
        case .failure(let error):
            let issue = error as? CommandRejection
            let complete = issue?.reason == .serviceUnavailable || (rack == .builder && ship.system == part) ||
                (rack == .utility && ship.fitting == utility)
            Label(issue?.message ?? "Work unavailable", systemImage: complete ? "checkmark.seal" : "info.circle")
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
