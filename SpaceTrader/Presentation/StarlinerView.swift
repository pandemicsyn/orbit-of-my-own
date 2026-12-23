import GameContent
import GameCore
import SwiftUI

struct StarlinerView: View {
    let harbor: Harbor
    @Binding var destination: StationID?
    private var catalog: GameCatalog { harbor.catalog }
    private var ports: [StationID] {
        harbor.ports.compactMap { harbor.options[$0]?.cheapest }.sorted {
            ($0.charge, $0.arrival) < ($1.charge, $1.arrival)
        }.map(\.destination)
    }
    private var current: StationID? { destination ?? ports.first }

    var body: some View {
        HarborSplit(harbor: harbor, detailOpen: destination != nil, back: { destination = nil }) {
            VStack(spacing: 0) {
                if harbor.narrow {
                    HarborArt(station: harbor.station, asset: AssetManifest.starlinerDocked.rawValue, state: harbor.state,
                              caption: "Starliner  /  Passenger service", height: 130)
                }
                HarborLabel(title: "From \(harbor.location)", detail: "Lowest fare")
                ForEach(ports, id: \.self) { port in
                    if let options = harbor.options[port] { row(port, options) }
                }
                VStack(alignment: .leading, spacing: 8) {
                    InstrumentLabel("Passenger service", tone: PortPalette.instrumentBlue)
                    Text("One ticket covers every connection. Your ship, fuel and cargo stay here. Take another liner or board a local ship on arrival.")
                    Text("Sailings leave at midnight. A later departure can arrive sooner.")
                }
                .font(.callout).foregroundStyle(PortPalette.secondaryInk)
                .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            }
        } detail: {
            if let current, let options = harbor.options[current] {
                TicketDesk(harbor: harbor, options: options).id(current)
            } else {
                Text("No services are available.").foregroundStyle(PortPalette.secondaryInk).padding()
            }
        }
    }

    private func row(_ id: StationID, _ options: PassengerOptions) -> some View {
        let quote = options.cheapest
        let ships = harbor.player.hangar.filter { $0.berth == id }
        return VStack(spacing: 0) {
            Button { destination = id } label: {
                HStack(spacing: 12) {
                    if let asset = catalog.stations[id]?.visualIdentity.mapIconAssetName {
                        Image(asset).resizable().interpolation(.none).scaledToFit()
                            .frame(width: 44, height: 44).shadow(color: .black, radius: 4)
                            .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(catalog.portName(id)).font(.system(size: 18, weight: .bold))
                            Spacer(minLength: 0)
                            Text(quote.charge.credits)
                                .font(.system(size: 15, weight: .bold, design: .monospaced))
                                .foregroundStyle(quote.affordable ? PortPalette.brass : PortPalette.secondaryInk)
                        }
                        Text("Leave \(GameTimeText.day(quote.departure))  ·  \(quote.legs.count == 1 ? "Direct" : "\(quote.connections.count) stop\(quote.connections.count == 1 ? "" : "s")")")
                            .font(.system(size: 13)).foregroundStyle(PortPalette.secondaryInk)
                        if let ship = ships.first {
                            InstrumentLabel(quote.standby ? "Standby to your ship" : "\(ship.displayName) parked here", tone: PortPalette.good)
                        }
                    }
                    if harbor.narrow { Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(PortPalette.brass) }
                }
                .padding(.horizontal, 15).padding(.vertical, 13).contentShape(Rectangle())
            }
            .buttonStyle(.console)
            .modifier(SelectionRow(selected: !harbor.narrow && id == current))
            .accessibilityIdentifier("starliner.\(id.rawValue)")
            DockRule()
        }
    }
}

private struct TicketDesk: View {
    let harbor: Harbor
    let options: PassengerOptions
    @State private var fastest = false
    @State private var confirmation: PassageDecision.Review?
    private var ticket: TicketQuote { fastest ? options.earliest : options.cheapest }
    private var catalog: GameCatalog { harbor.catalog }
    private var destination: String { catalog.portName(ticket.destination) }
    private var available: [ShipState] { harbor.player.hangar.filter { $0.berth == ticket.destination } }
    private var closing: [FreightOffer] {
        harbor.state.board.offers.filter { $0.isOpen(at: harbor.state.currentTime) && $0.acceptUntil < ticket.arrival }
    }

    var body: some View {
        harbor.panelLayout {
            WorkPane {
                VStack(spacing: 0) {
                    if !harbor.narrow {
                        HarborArt(station: harbor.station, asset: AssetManifest.starlinerDocked.rawValue, state: harbor.state,
                                  caption: "Starliner  /  Passenger service", height: harbor.heroHeight)
                    }
                    VStack(alignment: .leading, spacing: 13) {
                        LicenseLine(record: harbor.state.captain, role: "Passenger")
                        TicketHeader(quote: ticket, catalog: catalog)
                        if options.choices.count > 1 {
                            Selector(choices: [false, true], selection: $fastest) {
                                $0 ? "Earliest · \(options.earliest.charge.credits)" : "Lowest · \(options.cheapest.charge.credits)"
                            }
                            Text("Earliest arrives \(GameTimeText.interval(options.cheapest.arrival.elapsedSeconds - options.earliest.arrival.elapsedSeconds)) sooner.")
                                .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                        } else {
                            InstrumentLabel("Earliest arrival   /   Lowest fare", tone: PortPalette.good)
                        }
                        AccountLine("Wait at \(harbor.location)", GameTimeText.interval(ticket.departure.elapsedSeconds - harbor.state.currentTime.elapsedSeconds))
                        ItineraryStrip(ticket: ticket, catalog: catalog)
                        DockRule()
                        AccountLine("Time away", GameTimeText.interval(ticket.arrival.elapsedSeconds - harbor.state.currentTime.elapsedSeconds))
                        if let ship = harbor.player.boardedShip {
                            AccountLine("Stays at \(harbor.location)", ship.displayName)
                        }
                        AccountLine("At \(destination)", available.isEmpty ? "No ship · Arrive on foot" :
                                        available.map(\.displayName).joined(separator: ", "))
                        WireAdvisory(state: harbor.state, catalog: harbor.catalog, destination: ticket.destination, arrival: ticket.arrival, passenger: true)
                        if ticket.affordable && !available.isEmpty {
                            ConsoleDisclosure(title: "Forecast work at arrival", id: "starliner.forecast") {
                                ForEach(available, id: \.id) { ship in
                                    BerthWorkView(harbor: harbor, ship: ship, ticket: ticket, showShip: true)
                                        .padding(.top, 6)
                                }
                            }
                        }
                        if ticket.standby {
                            Label("Standby returns you to your ship. The port covers \((ticket.regularFare - ticket.charge).credits) of the \(ticket.regularFare.credits) fare.",
                                  systemImage: "lifepreserver.fill")
                                .font(.callout).foregroundStyle(PortPalette.good)
                        }
                        if let first = closing.first {
                            Label("\(closing.count) local \(closing.count == 1 ? "order closes" : "orders close") before arrival, including \(first.lane.name) on \(GameTimeText.day(first.acceptUntil)).",
                                  systemImage: "clock.badge.exclamationmark.fill")
                                .font(.callout).foregroundStyle(PortPalette.warning)
                            if closing.count > 1 {
                                ConsoleDisclosure(title: "View all closing orders", id: "starliner.closing") {
                                    ForEach(closing) { job in
                                        AccountLine(job.lane.name, GameTimeText.day(job.acceptUntil)).padding(.top, 5)
                                    }
                                }
                            }
                        }
                        Text("Refundable until first departure. Connections are paid in full and require at least one day to transfer.")
                            .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                    }
                    .padding(harbor.inset)
                }
            }
            HarborAction(harbor: harbor) {
                AccountLine(ticket.affordable ? "Balance after fare" : "Additional credits needed",
                            abs(ticket.balance).credits, color: ticket.affordable ? PortPalette.good : PortPalette.warning)
                Button { confirmation = PassageDecision.review(ticket, harbor: harbor) } label: {
                    HStack {
                        Image(systemName: "ticket.fill")
                        Text(ticket.standby ? "Standby to \(destination)" : "Book to \(destination)")
                        Spacer()
                        Text(ticket.charge.credits).monospacedDigit()
                    }.padding(.horizontal, 5)
                }
                .buttonStyle(StationKeyStyle(primary: true, height: 46))
                .disabled(!ticket.affordable).accessibilityIdentifier("starliner.review")
                .consoleHelp(ticket.affordable ? "Review passage for your captain. Your ship stays where it is." : "You need more credits for this fare.")
            }
        }
        .gameDialog(item: $confirmation) { review in
            PassageDecision.dialog(review, harbor: harbor, current: options) {
                // The sailing the captain read: the desk refuses it if the
                // fare or timetable has moved.
                _ = harbor.send(.book(review.quote))
            }
        }
    }
}

/// Booking a seat: the route, when you leave and land, what stays behind,
/// what waits at the far end, the fare and the wallet after. Paying is
/// never the Return key; the desk checks the captured ticket again.
@MainActor
enum PassageDecision {
    struct Review: Equatable {
        let quote: TicketQuote
        let rows: [DecisionLedger.Row]
    }

    static func review(_ quote: TicketQuote, harbor: Harbor) -> Review {
        typealias Row = DecisionLedger.Row
        let catalog = harbor.catalog
        let state = harbor.state
        let from = catalog.portName(quote.origin)
        let to = catalog.portName(quote.destination)
        let waiting = quote.departure.elapsedSeconds - state.currentTime.elapsedSeconds
        let away = quote.arrival.elapsedSeconds - state.currentTime.elapsedSeconds
        let ships = harbor.player.hangar.filter { $0.berth == quote.destination }
        var rows = [
            Row(label: "Depart", value: GameTimeText.stamp(quote.departure),
                detail: waiting > 0 ? "\(GameTimeText.interval(waiting)) at \(from)" : nil),
            Row(label: "Arrive", value: GameTimeText.stamp(quote.arrival), detail: "\(GameTimeText.interval(away)) away"),
            Row(label: "Route", value: "\(from) → \(to) · \(quote.legs.count == 1 ? "Direct" : "\(quote.legs.count) legs")",
                detail: quote.legs.count > 1 ? "Connections need at least one day to transfer." : nil),
        ]
        if let id = quote.parkedShip, let ship = harbor.player.ownedShips[id] {
            rows.append(Row(label: "Your ship", value: ship.displayName, detail: "Stays at \(from) with its cargo and fuel."))
        }
        rows.append(Row(label: "At \(to)", value: ships.isEmpty ? "No ship · Arrive on foot" : ships.map(\.displayName).joined(separator: ", "),
                        detail: ships.isEmpty ? "You have no ship at \(to)." : nil))
        for event in state.news(at: quote.destination).prefix(2) {
            let timing: String
            if ships.isEmpty, let job = event.openOrders.first(where: { $0.origin == quote.destination && $0.dueAt >= quote.arrival }) {
                timing = "\(job.lane.name) due \(GameTimeText.day(job.dueAt))."
            } else {
                timing = WireAdvisory.comparison(event, port: quote.destination, arrival: quote.arrival)
            }
            rows.append(Row(label: "Wire", value: event.title(at: state.currentTime), detail: timing))
        }
        rows.append(Row(label: quote.standby ? "Standby" : "Fare", value: quote.charge.credits,
                        detail: quote.standby ? "The port covers \((quote.regularFare - quote.charge).credits) of the \(quote.regularFare.credits) fare." : nil,
                        tone: .total, id: "starliner.fare"))
        return Review(quote: quote, rows: rows)
    }

    /// `current` is what the desk sells now; a ticket it no longer offers
    /// can't be paid for here.
    static func dialog(_ review: Review, harbor: Harbor, current: PassengerOptions?,
                       perform: @escaping @MainActor () -> Void) -> GameDialog {
        let quote = review.quote
        let catalog = harbor.catalog
        let to = catalog.portName(quote.destination)
        let changed = harbor.port != quote.origin || !(current?.choices.contains(quote) ?? false)
        var rows = review.rows
        rows.append(DecisionLedger.wallet(harbor.player.credits, after: harbor.player.credits - quote.charge))
        let pay = quote.charge == 0 ? "Take standby seat" : "Pay \(quote.charge.credits)"
        let help = changed ? "The sailing or fare changed. Cancel to review the new ticket."
            : !quote.affordable ? "You need more credits for this fare."
            : "Book this seat. Refundable at the gate until the first departure."
        return GameDialog(quote.standby ? "Take standby to \(to)?" : "Book passage to \(to)?",
                          department: "Starliner · \(catalog.portName(quote.origin))",
                          reading: quote.legs.count == 1 ? "Direct" : "\(quote.legs.count) legs",
                          message: "You travel as a passenger. Refundable until first departure.",
                          width: 620, identifier: "starliner.confirmation",
                          actions: [GameDialogAction(pay, id: "starliner.confirm", isEnabled: !changed && quote.affordable,
                                                     help: help, perform: perform)],
                          cancel: GameDialogCancel("Cancel", id: "starliner.confirmation.cancel"))
            .hero {
                BerthDecisionHero(station: catalog.stations[quote.destination],
                                  finish: ShipFinish(asset: AssetManifest.starlinerDocked.rawValue, design: .init(), ship: nil),
                                  caption: "\(catalog.portName(quote.origin))  →  \(to)")
            }
            .details {
                VStack(alignment: .leading, spacing: 12) {
                    if changed {
                        DecisionWarning(text: "The sailing or fare changed while you were reviewing. Nothing was charged. Cancel to see the new ticket.")
                    }
                    DecisionLedger(rows: rows)
                    if quote.legs.count > 1 {
                        ItineraryStrip(ticket: quote, catalog: catalog)
                    }
                }
            }
    }
}

/// A console fold for secondary detail, in place of the stock disclosure
/// triangle. The whole row is the key; the state is spoken and drawn.
private struct ConsoleDisclosure<Content: View>: View {
    let title: String
    let id: String
    @ViewBuilder let content: () -> Content
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.consoleSound) private var console

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                console()
                expanded.toggle()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .foregroundStyle(PortPalette.keyLight)
                        .accessibilityHidden(true)
                    Text(title).font(.callout.bold()).foregroundStyle(PortPalette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 4)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.console)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            .accessibilityIdentifier(id)
            .help(expanded ? "Hide \(title.lowercased())" : "Show \(title.lowercased())")
            if expanded {
                VStack(alignment: .leading, spacing: 0) { content() }
                    .font(.callout)
                    .transition(.opacity)
            }
        }
        .animation(reduced ? nil : .easeOut(duration: 0.14), value: expanded)
    }
}

struct TicketHeader: View {
    let quote: TicketQuote
    let catalog: GameCatalog

    var body: some View {
        HStack(spacing: 9) {
            VStack(alignment: .leading, spacing: 5) {
                InstrumentLabel("Departure")
                Text(catalog.portName(quote.origin)).font(.title2.bold())
                Text(GameTimeText.stamp(quote.departure)).font(.system(.caption, design: .monospaced))
            }
            Spacer(minLength: 0)
            Image(systemName: "arrow.right").font(.title3.bold()).foregroundStyle(PortPalette.brass)
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 5) {
                InstrumentLabel("Arrival")
                Text(catalog.portName(quote.destination)).font(.title2.bold())
                Text(GameTimeText.stamp(quote.arrival)).font(.system(.caption, design: .monospaced))
            }
        }.lineLimit(1).minimumScaleFactor(0.72)
    }
}

struct ItineraryStrip: View {
    let ticket: TicketQuote
    let catalog: GameCatalog
    var current: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(ticket.legs.enumerated()), id: \.offset) { index, leg in
                let done = index < (current ?? 0)
                let tone = done ? PortPalette.good : current == index ? PortPalette.brass : PortPalette.instrumentBlue
                if index > 0 {
                    let wait = leg.departure.elapsedSeconds - ticket.legs[index - 1].arrival.elapsedSeconds
                    HStack(spacing: 12) {
                        Rectangle().fill(PortPalette.seam).frame(width: 2, height: 29).padding(.horizontal, 11)
                        Text("\(GameTimeText.interval(wait)) transfer at \(catalog.portName(leg.origin))")
                            .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                    }
                }
                HStack(spacing: 12) {
                    ZStack {
                        Circle().stroke(tone, lineWidth: 1.5)
                        if done { Image(systemName: "checkmark").font(.caption.bold()) }
                        else { Text("\(index + 1)").font(.system(.caption, design: .monospaced, weight: .bold)) }
                    }.frame(width: 24, height: 24).foregroundStyle(tone)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(catalog.portName(leg.origin)) → \(catalog.portName(leg.destination))")
                            .font(.callout.bold())
                        Text("\(GameTimeText.day(leg.departure)) – \(GameTimeText.day(leg.arrival))")
                            .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                    }
                    Spacer(minLength: 3)
                    Text(leg.fare.credits).font(.system(.callout, design: .monospaced, weight: .semibold))
                }.padding(.vertical, 5)
            }
        }.padding(12).background(PortPalette.deepSteel, in: ClippedPlate())
    }
}

/// Use the quoted seat, future market and actual parked hold. Only the
/// current captain can take the order once they reach the ship.
struct BerthWorkView: View {
    let harbor: Harbor
    let ship: ShipState
    let ticket: TicketQuote
    var showShip = false
    @State private var forecast: LoadPlan?

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if showShip {
                InstrumentLabel(ship.displayName, tone: PortPalette.instrumentBlue)
            } else {
                HStack {
                    InstrumentLabel("Next passage", tone: PortPalette.instrumentBlue)
                    Spacer()
                    Text("\(GameTimeText.day(ticket.departure)) → \(GameTimeText.day(ticket.arrival))")
                        .monospacedDigit()
                }
            }
            if !ticket.affordable {
                Text("Earn \((-ticket.balance).credits) more to reach this berth.")
                    .foregroundStyle(PortPalette.warning)
            } else if let plan = forecast, let cabin = plan.cabin {
                let net = plan.forecast.net - ticket.charge
                let elapsed = plan.forecast.quote.arrivalElapsedSeconds - harbor.state.currentTime.elapsedSeconds
                let rate = Double(net) * Double(CoreLoopCommandHandler.gameDaySeconds) / Double(max(1, elapsed))
                Label(cabin.seatLabel + " → " + harbor.catalog.portName(plan.destination), systemImage: "person.2.fill")
                    .font(.callout.bold())
                AccountLine("After fuel and ticket", net.netText, color: net.netColor)
                AccountLine("\(GameTimeText.interval(elapsed)) incl. passage", rate.rateText)
                Text("Estimated cabin income. The roster can change before you board.")
                    .font(.caption).foregroundStyle(PortPalette.secondaryInk)
            } else if let plan = forecast,
                      let good = plan.offer?.commodity ?? plan.purchases.first?.commodity ?? plan.forecast.manifest.forecastSales.first?.basis.commodity {
                let net = plan.forecast.net - ticket.charge
                let quantity = plan.forecast.manifest.cargo.first { $0.commodity == good }?.quantity ?? 0
                HStack(spacing: 9) {
                    CommodityIcon(id: good, size: 32)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(plan.offer?.lane.name ?? "Spot trade").font(.callout.bold())
                        Text("\(quantity) × \(harbor.catalog.good(good)) → \(harbor.catalog.portName(plan.destination))")
                            .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                    }
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing, spacing: 3) {
                        Text(net.netText).monospacedDigit().bold().foregroundStyle(net.netColor)
                        Text("After fare").font(.caption).foregroundStyle(PortPalette.secondaryInk)
                    }
                }
                let elapsed = plan.forecast.quote.arrivalElapsedSeconds - harbor.state.currentTime.elapsedSeconds
                let rate = Double(net) * Double(CoreLoopCommandHandler.gameDaySeconds) / Double(max(1, elapsed))
                HStack {
                    Text("\(GameTimeText.interval(elapsed)) incl. passage")
                    Spacer()
                    Text(rate.rateText).monospacedDigit().bold()
                }
                .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                Text(StarlinerView.netNote(plan.spareCargo))
                    .font(.caption).foregroundStyle(PortPalette.secondaryInk)
            } else {
                Text("No profitable load forecast with this hold and balance at arrival. Check existing cargo and fuel before leaving.")
                    .font(.caption).foregroundStyle(PortPalette.secondaryInk)
            }
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12).background(PortPalette.deepSteel, in: ClippedPlate(cut: 5))
        // The same sailing lands in the same future market. Avoid rerunning
        // all possible loads every second while its departure counts down.
        .onChange(of: ticket, initial: true) {
            forecast = harbor.store.transferPlanner.workAtBerth(
                for: ship.id, after: ticket, state: harbor.state, catalog: harbor.catalog
            )
        }
    }
}


extension StarlinerView {
    /// What the forecast net counts, by the load's own spare-cargo choice.
    static func netNote(_ spare: SpareCargoDisposition) -> String {
        let sale = switch spare {
        case .keep: "spare cargo kept aboard at cost"
        case .sell: "free cargo sold on arrival"
        case .sellUnits: "only the chosen spare units sold on arrival"
        }
        return "After cargo, fuel and fare, with \(sale). Signed freight is never sold. Jobs and prices can change."
    }
}
