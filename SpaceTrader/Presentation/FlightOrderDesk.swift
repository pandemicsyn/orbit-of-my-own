import GameCore
import OrbitalMechanics
import SwiftUI

/// The final leg is editable. Removing it restores the preceding draft with
/// its exact limits. Earlier quotes stay visible as the route grows.
struct FlightOrderDesk: View {
    @Binding var route: OrderRoute
    let narrow: Bool
    let paused: Bool
    /// The shared plan has a decision to make before anything is approved.
    var blocked = false
    let approve: (TradeInstruction) -> Void
    /// A change that would drop a contract or passengers from this leg.
    @State private var pending: Pending?

    private struct Pending: Identifiable {
        let id = UUID()
        let title: String
        let dropped: String
        let change: (inout RouteDraft) -> Void
    }

    /// A pick from the menu asks only when it would drop work from the leg.
    /// The captain's reserve, burn, timing and limits always stay.
    private func pick(_ plan: LoadPlan, title: String) {
        confirm(title, dropping: step.dropped(by: plan)) { $0.use(plan) }
    }

    private func confirm(_ title: String, dropping dropped: [String], _ change: @escaping (inout RouteDraft) -> Void) {
        if dropped.isEmpty {
            change(&route.current)
        } else {
            pending = Pending(title: title, dropped: dropped.joined(separator: " and "), change: change)
        }
    }

    private var step: RouteDraft { route.current }
    private var catalog: GameCatalog { step.catalog }
    private var leg: ScheduledLeg { step.leg }
    private var count: Int { route.previous.count + 1 }
    private var forecast: LegProjection? { step.projection }

    var body: some View {
        VStack(spacing: 0) {
            OrderColumns(narrow: narrow) {
                itinerary
            } right: {
                editor.id(count)
            }
            DockRule()
            footer
        }
        .confirmationDialog(pending?.title ?? "", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), titleVisibility: .visible, presenting: pending) { pending in
            Button("Replace and drop \(pending.dropped)", role: .destructive) {
                pending.change(&route.current)
                self.pending = nil
            }
            Button("Keep leg \(count) as planned", role: .cancel) { self.pending = nil }
        } message: { pending in
            Text("This removes \(pending.dropped) from your voyage plan. Your reserve, burn and limits stay. Nothing has been bought or signed.")
        }
    }

    private var itinerary: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                InstrumentLabel("Flight plan", tone: PortPalette.keyLight)
                Spacer()
                Text(step.ship.displayName).font(.system(size: 14, weight: .semibold)).lineLimit(1)
            }
            CourseDiagram(leg: leg, ship: step.ship, catalog: catalog)
            ForEach(Array(route.rows.enumerated()), id: \.offset) { index, draft in
                let current = index == count - 1
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 9) {
                        Text("0\(index + 1)").font(.system(size: 13, weight: .bold, design: .monospaced))
                            .frame(width: 32, height: 26)
                            .background(current ? PortPalette.keyLight : PortPalette.keyTop, in: ClippedPlate(cut: 4))
                            .foregroundStyle(current ? PortPalette.actionInk : PortPalette.ink)
                        Text("\(catalog.portName(draft.leg.origin)) → \(catalog.portName(draft.leg.destination))")
                            .font(.system(size: 19, weight: .bold).width(.condensed))
                        Spacer(minLength: 2)
                        if let quote = draft.projection {
                            Text(quote.net.netText).font(.system(size: 15, weight: .bold, design: .monospaced))
                                .foregroundStyle(quote.net.netColor)
                        }
                    }
                    HStack(spacing: 7) {
                        if let item = draft.leg.offer?.commodity ?? draft.leg.purchases.first?.item {
                            CommodityIcon(id: item, size: 23)
                        }
                        Text(draft.description).font(.system(size: 15, weight: .semibold))
                        Text("· \(draft.leg.burn.rawValue.capitalized)").orderHint()
                    }
                    if let quote = draft.projection {
                        let flight = quote.flight
                        Text("\(GameTimeText.day(flight.departedAt)) → \(GameTimeText.day(flight.arrivesAt))  ·  \(draft.leg.maximumSpend.credits) cap")
                            .orderHint()
                        if !current {
                            Text("\(draft.leg.policyName) · \(draft.leg.fuelReserve) reserve · \(draft.leg.minimumSpotProceeds.map { "Sell extras ≥ \($0.credits)" } ?? "Keep extras")").orderHint()
                        }
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("orders.leg.\(index)")
                DockRule()
            }
            HStack {
                if count > 1 {
                    Button { route.remove() } label: { Label("Remove last", systemImage: "minus.circle") }
                        .buttonStyle(StationKeyStyle()).accessibilityIdentifier("orders.removeLeg")
                        .consoleHelp("Remove the last leg from this draft.")
                }
                if count < TradeInstruction.maximumLegs {
                    Button { route.add() } label: { Label("Add leg", systemImage: "plus.circle.fill") }
                        .buttonStyle(StationKeyStyle()).disabled(!route.canAdd)
                        .accessibilityIdentifier("orders.addLeg")
                        .consoleHelp("Plan another leg starting at the last destination.")
                }
            }
            if let first = route.rows.first {
                AccountLine("Starting cash", first.start.player.credits.credits)
                if let forecast { AccountLine("Cash after route", forecast.arrival.player.credits.credits) }
                AccountLine("Total spending caps", route.budget.credits)
            }
            Text("Later jobs and bids are estimates based on published news. Each leg is checked again before spending.").orderHint()
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                InstrumentLabel("Leg \(count) · Load and destination", tone: PortPalette.keyLight)
                Spacer(minLength: 2)
                if let forecast {
                    Text(forecast.ratePerDay.rateText)
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .foregroundStyle(forecast.net.netColor)
                }
            }
            options
            if let cabin = leg.cabin {
                CabinList(booking: cabin)
                AccountLine(cabin.seatLabel + " · " + cabin.baggageLabel,
                            (forecast?.receipt.passengerFare ?? cabin.fare).credits, color: PortPalette.good)
            }
            if let offer = leg.offer {
                CampaignTerms(offer: offer, state: step.start, catalog: catalog)
                if let passenger = offer.lane.passenger {
                    Label("\(passenger.name) · \(passenger.fare.credits) fare included", systemImage: "person.fill")
                        .font(.callout).foregroundStyle(PortPalette.keyLight)
                }
                HStack {
                    CommodityIcon(id: offer.commodity, size: 31)
                    Text("Deliver \(offer.quantity) × \(catalog.good(offer.commodity))").font(.callout.bold())
                    Spacer()
                    if let forecast {
                        // The job's share. Public fares are listed above.
                        Text((leg.cabin == nil ? forecast.receipt.deliveryPayment : forecast.receipt.freightPayment).credits)
                            .font(.callout.monospacedDigit().bold())
                            .foregroundStyle(PortPalette.good)
                    }
                }
            } else if leg.cabin == nil {
                load
            }
            Selector(choices: step.availableBurns, selection: Binding(
                get: { leg.burn }, set: { route.current.setBurn($0) }
            )) { $0.rawValue.capitalized }
            DockRule()
            HStack {
                InstrumentLabel("Departure", tone: PortPalette.keyLight)
                Spacer()
                if leg.departure > step.start.currentTime {
                    Text("Wait \(GameTimeText.interval(leg.departure.elapsedSeconds - step.start.currentTime.elapsedSeconds))")
                        .font(.callout.bold()).foregroundStyle(PortPalette.instrumentBlue)
                }
            }
            Selector(choices: step.availableTimings, selection: Binding(
                get: { step.timing }, set: { route.current.setTiming($0) }
            )) { $0.rawValue }
            .portHint(.route(leg, paused: paused))
            if let note = step.timingNote {
                Label(note, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(PortPalette.warning).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("orders.timingHeld")
                Button("Leave now") { route.current.setTiming(.now) }
                    .buttonStyle(StationKeyStyle(height: 34))
                    .accessibilityIdentifier("orders.leaveNow")
            }
            if step.timing == .delay {
                OrderNumber(title: "Days at port", detail: "From \(GameTimeText.day(step.start.currentTime))",
                            value: step.delay, bounds: 1...3_650, key: "orders.delay") { route.current.setDelay($0) }
            }
            if step.timing == .window {
                Text("Next efficient window for the loaded ship.").orderHint()
            }
            if (step.timing != .window || step.window != nil) && (step.timing != .latest || step.latest != nil) {
                AccountLine("Depart", GameTimeText.stamp(leg.departure))
                AccountLine("Latest departure", leg.offer != nil && step.latest == nil ? "Unavailable" : GameTimeText.deadline(leg.latestDeparture),
                            color: leg.latestDeparture < leg.departure ? PortPalette.warning : PortPalette.secondaryInk)
            }
            if let forecast {
                AccountLine("Arrive", GameTimeText.stamp(forecast.flight.arrivesAt))
                if let due = leg.cabin?.dueAt ?? leg.offer?.dueAt {
                    let margin = DeliveryMargin(arriving: forecast.flight.arrivesAt, by: due)
                    AccountLine(leg.cabin == nil ? "Delivery margin" : "Connection margin", margin.label, color: margin.color)
                }
            }
            if let issue = step.issue {
                Label(issue, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(PortPalette.warning).fixedSize(horizontal: false, vertical: true)
                if leg.offer != nil {
                    Button("Remove contract and keep load") { route.current.removeOffer() }
                        .buttonStyle(StationKeyStyle())
                        .accessibilityIdentifier("orders.removeOffer")
                }
                if leg.cabin != nil {
                    Button("Clear passengers") { route.current.removeCabin() }
                        .buttonStyle(StationKeyStyle())
                        .accessibilityIdentifier("orders.removeCabin")
                }
            }
            DockRule()
            limits
            DockRule()
            responses
        }
    }

    private var responses: some View {
        VStack(alignment: .leading, spacing: 10) {
            InstrumentLabel("If the market changes", tone: PortPalette.keyLight)
            OrderMenu(text: leg.policyName, key: "orders.response") {
                Button("Conservative · Stop and report") { route.current.setResponse(nil) }
                Button("Flexible · Wait and recheck") { route.current.setResponse(.flexible(days: 30)) }
                if !step.alternatives.isEmpty {
                    Section("Adaptive · Approve a backup") {
                        ForEach(step.alternatives, id: \.load.destination) { quote in
                            let load = quote.load
                            Button("\(load.purchase.quantity) × \(catalog.good(load.purchase.item)) → \(catalog.portName(load.destination)) · \(quote.net.netText) est. net") {
                                route.current.setResponse(.adaptive(load))
                            }
                        }
                    }
                }
            }
            switch leg.response {
            case nil:
                Text("Stop the route at the berth. Keep unsold cargo aboard. The dock clock continues.").orderHint()
                if step.alternatives.isEmpty {
                    Text("Adaptive needs an empty hold, no passengers and a profitable backup that fits this burn and reserve.").orderHint()
                }
            case .flexible(let days):
                OrderNumber(title: "Maximum wait", detail: "Days per wait · original cutoffs still apply",
                            value: days, bounds: 1...30, key: "orders.waitDays") { route.current.setResponse(.flexible(days: $0)) }
                Text("Retry daily before departure or while holding cargo for a better bid. A withdrawn posting stops the route. Later legs keep their original dates.").orderHint()
            case .adaptive(let backup):
                backupControls(backup)
            }
        }
    }

    private func backupControls(_ load: AlternateLoad) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                CommodityIcon(id: load.purchase.item, size: 30)
                Text("\(load.purchase.quantity) × \(catalog.good(load.purchase.item)) → \(catalog.portName(load.destination))")
                    .font(.callout.bold())
            }
            if let alternate = step.alternateProjection {
                AccountLine("Backup spend", alternate.spend.credits)
                AccountLine("Backup net", alternate.net.netText, color: alternate.net.netColor)
                AccountLine("Backup arrival", GameTimeText.stamp(alternate.flight.arrivesAt))
            }
            OrderNumber(title: "Unit ceiling", detail: "Backup purchase", value: load.purchase.unitCeiling,
                        bounds: 1...999_999, key: "orders.alternateUnit") { value in
                route.current.editBackup { $0.purchase.unitCeiling = value }
            }
            OrderNumber(title: "Minimum sale", detail: "Backup load", value: load.minimumProceeds,
                        step: 10, key: "orders.alternateSale") { value in
                route.current.editBackup { $0.minimumProceeds = value }
            }
            OrderNumber(title: "Minimum net", detail: "After cargo and fuel", value: load.minimumNet,
                        step: 10, key: "orders.alternateNet") { value in
                route.current.editBackup { $0.minimumNet = value }
            }
            Text("Only if departure fails. Same burn, spending cap and fuel reserve. A different destination must be the last leg. If the bid falls short at arrival, keep the load.").orderHint()
        }
    }

    private var options: some View {
        OrderMenu(text: "\(step.description)  →  \(catalog.portName(leg.destination))", key: "orders.load") {
            let jobs = step.choices.filter { $0.offer != nil }
            let loads = step.choices.filter { $0.offer == nil && $0.cabin == nil }
            let cabins = step.choices.filter { $0.cabin != nil }
            if !cabins.isEmpty {
                Section("Passengers") {
                    ForEach(cabins.indices, id: \.self) { i in
                        let plan = cabins[i]
                        let when = plan.waitSeconds > 0 ? "Next shift" : "Now"
                        if let cabin = plan.cabin {
                            Button("\(catalog.portName(plan.destination)) · \(when) · \(cabin.seatLabel) · \(plan.forecast.net.credits) net") {
                                pick(plan, title: "Board these passengers instead?")
                            }
                        }
                    }
                }
            }
            if !jobs.isEmpty {
                Section("Freight board") {
                    ForEach(jobs.indices, id: \.self) { i in
                        let job = jobs[i]
                        if let offer = job.offer {
                            Button("\(offer.lane.name) · \(offer.quantity) × \(catalog.good(offer.commodity)) → \(catalog.portName(job.destination))") {
                                pick(job, title: "Take \(offer.lane.name) instead?")
                            }
                        }
                    }
                }
            }
            if !loads.isEmpty {
                Section("Spot loads") {
                    ForEach(loads.indices, id: \.self) { i in
                        let offer = loads[i]
                        if let load = offer.purchases.first {
                            Button("\(load.quantity) × \(catalog.good(load.commodity)) → \(catalog.portName(offer.destination))") {
                                pick(offer, title: "Fly a spot load instead?")
                            }
                        }
                    }
                }
            }
            Section("Choose your own cargo") {
                ForEach(catalog.orderPorts.filter { $0 != leg.origin }, id: \.self) { id in
                    Button("To \(catalog.portName(id))") {
                        let goods = leg.purchases.map { "\($0.quantity) × \(catalog.good($0.item)) to buy" }
                        confirm("Fly to \(catalog.portName(id)) instead?", dropping: step.dropped(byItem: nil) + goods) {
                            $0.chooseItem(nil)
                            $0.chooseDestination(id)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var load: some View {
        OrderMenu(text: leg.purchases.first.map { "Buy \(catalog.good($0.item))" } ?? "Fly with current hold", key: "orders.goods") {
            Button("Fly with current hold") {
                let goods = leg.purchases.map { "\($0.quantity) × \(catalog.good($0.item)) to buy" }
                confirm("Fly with the current hold?", dropping: step.dropped(byItem: nil) + goods) { $0.chooseItem(nil) }
            }
            ForEach(catalog.orderGoods, id: \.self) { id in
                Button("Buy \(catalog.good(id))") {
                    let goods = leg.purchases.filter { $0.item != id }.map { "\($0.quantity) × \(catalog.good($0.item)) to buy" }
                    confirm("Buy \(catalog.good(id)) instead?", dropping: step.dropped(byItem: id) + goods) { $0.chooseItem(id) }
                }
                    .disabled(!catalog.hasStorage(for: id, in: step.ship.configuration.bay))
            }
        }
        if let buy = leg.purchases.first {
            let available = catalog.availableVolume(on: step.ship, for: buy.item) /
                max(1, catalog.commodities[buy.item]?.cargoUnitsPerItem ?? 1)
            OrderNumber(title: "Buy quantity", detail: "\(available) fit in the hold", value: buy.quantity,
                        bounds: 1...max(1, available), key: "orders.quantity") { route.current.setQuantity($0) }
        }
    }

    private var limits: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                InstrumentLabel("Departure limits", tone: PortPalette.keyLight)
                Spacer()
                Button("Match quote") { route.current.matchQuote() }
                    .font(.callout.bold()).foregroundStyle(PortPalette.instrumentBlue)
                    .buttonStyle(.console).disabled(forecast == nil)
                    .accessibilityIdentifier("orders.match")
                    .consoleHelp(forecast == nil ? "Resolve the route issue to get a quote." :
                                    "Use the current quote to set this leg’s trade limits.")
            }
            if let buy = leg.purchases.first {
                let info = forecast?.purchases.first.map { "\($0.quantity) × \(catalog.good($0.commodity)) · last \($0.lastUnitPrice.credits)" } ?? "Every unit"
                OrderNumber(title: "Unit ceiling", detail: info, value: buy.unitCeiling,
                            bounds: 1...999_999, key: "orders.ceiling") { route.current.setCeiling($0) }
            }
            let fuel = forecast.map { "\($0.flight.fuelCommitted) burn · \($0.flight.projectedArrivalFuel) left" } ?? "Minimum on arrival"
            OrderNumber(title: "Fuel reserve", detail: fuel, value: leg.fuelReserve,
                        bounds: 0...step.ship.fuelCapacity, key: "orders.reserve") { route.current.setReserve($0) }
            let total = forecast.map { "\(($0.spend - $0.fuelCost).credits) cargo + \($0.fuelCost.credits) fuel" } ?? "Cargo and pump combined"
            let capped = step.alreadySpent > 0 && step.captainLimits.maximumSpend != nil
            OrderNumber(title: capped ? "Spend still allowed" : "Maximum spend", detail: total, value: leg.maximumSpend, step: 10,
                        key: "orders.cap") { route.current.setSpend($0) }
            if step.alreadySpent > 0 {
                Text("Already paid \(step.alreadySpent.credits) for this leg in Flight or Cabin."
                     + (capped ? " It counts against your cap and isn’t refunded here." : ""))
                    .orderHint().accessibilityIdentifier("orders.alreadySpent")
            }
            if step.hasExtras {
                DockRule()
                Toggle(isOn: Binding(get: { leg.minimumSpotProceeds != nil }, set: { route.current.setSpotSale($0) })) {
                    Text("Sell all remaining cargo on arrival").font(.system(size: 15, weight: .semibold))
                }.toggleStyle(.switch)
                if let floor = leg.minimumSpotProceeds {
                    OrderNumber(title: "Minimum proceeds", detail: forecast.map { "Bids est. \($0.spotProceeds.credits)" } ?? "All or nothing",
                                value: floor, step: 10, key: "orders.floor") { route.current.setFloor($0) }
                } else {
                    Text("All cargo outside the contract stays aboard. Its resale value is excluded from net.").orderHint()
                }
            }
            if let warning = step.limitWarning, step.issue == nil {
                Label(warning, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(PortPalette.warning)
            }
        }
    }

    private var footer: some View {
        let pending = route.rows.contains { $0.limitWarning != nil }
        return HStack(spacing: narrow ? 8 : 18) {
            VStack(alignment: .leading, spacing: 4) {
                if forecast != nil {
                    HStack {
                        Text(narrow ? "Est." : "Est. net").foregroundStyle(PortPalette.secondaryInk)
                        Text(route.net.netText).foregroundStyle(route.net.netColor)
                    }.font(.system(size: narrow ? 15 : 19, weight: .bold, design: .monospaced))
                    Text("\(GameTimeText.interval(route.duration)) · \(route.rate.rateText)")
                        .font(.system(size: narrow ? 11 : 13, weight: .medium, design: .monospaced))
                        .foregroundStyle(PortPalette.secondaryInk)
                } else {
                    Text("Review leg \(count)").font(.headline).foregroundStyle(PortPalette.warning)
                }
            }
            Spacer(minLength: 0)
            if !narrow {
                Text(pending ? "Outside limits. Review the flagged terms."
                     : paused ? "Queued until you resume. Pauses at the last port."
                        : "Pauses on completion. A stopped route returns to dock time.")
                    .orderHint().frame(maxWidth: 320, alignment: .leading)
            }
            Button {
                approve(route.instruction)
            } label: {
                Text("\(paused ? "Queue" : "Approve") \(count) \(count == 1 ? "leg" : "legs")")
            }.buttonStyle(StationKeyStyle(primary: true, height: 46))
                .frame(maxWidth: narrow ? 152 : 214)
                .disabled(forecast == nil || step.issue != nil || blocked || route.rows.contains { $0.heldTiming != nil })
                .accessibilityIdentifier("orders.approve")
                .consoleHelp(blocked ? "Resolve the voyage plan notes above before approving." :
                                route.rows.contains(where: { $0.heldTiming != nil }) ? "Choose a departure for the flagged leg before approving." :
                                forecast == nil || step.issue != nil ? "Review the flagged leg before approving." :
                                "Authorize this itinerary and its spending limits, including while you’re away.")
        }
        .padding(.horizontal, narrow ? 12 : 20).padding(.vertical, 11)
        .background(PortPalette.instrument)
    }
}

private struct CourseDiagram: View {
    let leg: ScheduledLeg
    let ship: ShipState
    let catalog: GameCatalog

    var body: some View {
        VStack(spacing: 3) {
            HStack(spacing: 0) {
                WorldBadge(port: leg.origin, catalog: catalog, size: 57)
                ZStack {
                    GeometryReader { proxy in
                        let w = proxy.size.width
                        let h = proxy.size.height
                        Path { line in
                            line.move(to: CGPoint(x: 0, y: h * 0.58))
                            line.addQuadCurve(to: CGPoint(x: w, y: h * 0.58), control: CGPoint(x: w / 2, y: -h * 0.16))
                        }.stroke(PortPalette.brass.opacity(0.86), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    }
                    if let hull = catalog.hulls[ship.hull] {
                        ShipPortrait(finish: ShipFinish(hull, ship: ship, map: true))
                            .frame(maxWidth: 88, maxHeight: 43).shadow(color: .black, radius: 4, y: 3)
                            .accessibilityHidden(true)
                    }
                }.frame(height: 58)
                WorldBadge(port: leg.destination, catalog: catalog, size: 57)
            }
            HStack {
                Text(catalog.portName(leg.origin))
                Spacer()
                Image(systemName: "arrow.right").foregroundStyle(PortPalette.keyLight)
                Spacer()
                Text(catalog.portName(leg.destination))
            }.font(.system(size: 15, weight: .bold))
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(LinearGradient(colors: [PortPalette.deepSteel, PortPalette.selected.opacity(0.43)],
                                   startPoint: .top, endPoint: .bottom), in: ClippedPlate())
        .overlay { ClippedPlate().stroke(PortPalette.seam) }
        .accessibilityHidden(true)
    }
}
