import GameContent
import GameCore
import SwiftUI

struct PassengerTransitView: View {
    let store: GameStore
    let passage: Passage
    @State private var problem: String?
    private var ticket: TicketQuote { passage.ticket }
    private var leg: PassengerLeg { passage.leg }
    private var catalog: GameCatalog { store.catalog }
    private var waiting: Bool { store.state.currentTime < leg.departure }
    private var boarding: Bool { passage.refundable(at: store.state.currentTime) }
    private var phase: String { boarding ? "At the gate" : waiting ? "Connecting" : "In flight" }

    var body: some View {
        GeometryReader { proxy in
            let wide = (proxy.size.width >= 780 && proxy.size.width > proxy.size.height) ||
                (proxy.size.width >= 595 && proxy.size.height < 500)
            if wide {
                HStack(spacing: 0) {
                    chart
                    panel(compact: proxy.size.height < 580)
                        .frame(width: min(448, max(308, proxy.size.width * 0.39)))
                }
            } else {
                VStack(spacing: 0) {
                    chart.frame(height: proxy.size.height * (proxy.size.width >= 700 ? 0.55 : 0.42))
                    panel(compact: proxy.size.width < 700)
                }
            }
        }
        .foregroundStyle(PortPalette.ink)
        .tint(PortPalette.brass)
        .background(PortPalette.deepSteel.ignoresSafeArea())
        // Nothing was refunded or changed; the ticket stands.
        .gameDialog(item: $problem) { reason in
            .notice("Refund unavailable", department: "Starliner · \(phase)", message: reason, refusal: true,
                    id: "starliner.refund.problem")
        }
    }

    private var chart: some View {
        VStack(spacing: 0) {
            HStack {
                TravelRadio(state: store.state, name: "STARLINER", symbol: "ticket.fill")
                Spacer()
                CaptainKey(record: store.state.captain)
                WireButton(state: store.state, small: true)
            }
            .font(.system(.caption, design: .monospaced, weight: .bold))
            .padding(.horizontal, 16).frame(minHeight: 40)
            OrbitalMapView(catalog: catalog, origin: leg.origin, destination: leg.destination, clock: store.mapClock,
                           quote: leg.flight, preview: !waiting, markerAsset: ShipFinish(asset: AssetManifest.starlinerDocked.rawValue, design: .init(), ship: nil),
                           events: store.state.liveEvents)
        }
    }

    private func panel(compact: Bool) -> some View {
        WorkPane {
            VStack(alignment: .leading, spacing: compact ? 12 : 17) {
                HStack(spacing: 12) {
                    Image(AssetManifest.starlinerDocked.rawValue)
                        .resizable().interpolation(.high).scaledToFit().frame(width: compact ? 86 : 120)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        InstrumentLabel("\(phase)  /  \(passage.legIndex + 1) of \(ticket.legs.count)", tone: PortPalette.good)
                            .lineLimit(1).minimumScaleFactor(0.76)
                        Text("\(catalog.portName(leg.origin)) → \(catalog.portName(leg.destination))")
                            .font(.system(size: compact ? 21 : 24, weight: .bold, design: .rounded))
                            .lineLimit(1).minimumScaleFactor(0.74)
                    }
                }
                LicenseLine(record: store.state.captain, role: "Passenger")
                if let notice = store.persistenceNotice {
                    PersistenceNotice(notice: notice, dismiss: store.dismissPersistenceNotice)
                }
                if waiting {
                    countdown
                } else {
                    FlightProgress(
                        departure: leg.departure.elapsedSeconds, arrival: leg.arrival.elapsedSeconds,
                        clock: store.mapClock, trajectory: catalog.trajectory(
                            from: leg.origin, to: leg.destination,
                            departure: leg.departure.elapsedSeconds, arrival: leg.arrival.elapsedSeconds
                        )
                    )
                }
                TravelSpeed(store: store)
                if boarding {
                    Button(ticket.charge > 0 ? "Cancel for \(ticket.charge.credits) refund" : "Cancel standby seat") {
                        // A second click before the gate redraws must not
                        // ask for a ticket that has already been returned.
                        guard store.state.passage?.ticket.id == ticket.id else { return }
                        if case .rejected(let error) = store.send(.cancelPassage(ticket: ticket.id)) {
                            problem = error.message
                        }
                    }
                    .buttonStyle(StationKeyStyle()).accessibilityIdentifier("starliner.cancel")
                }
                DockRule()
                WireAdvisory(state: store.state, catalog: store.catalog, destination: ticket.destination, arrival: ticket.arrival, passenger: true)
                AccountLine("Arrive \(catalog.portName(ticket.destination))", GameTimeText.stamp(ticket.arrival), color: PortPalette.brass)
                if let id = ticket.parkedShip, let ship = store.state.player.ownedShips[id] {
                    AccountLine("Parked at \(catalog.portName(ticket.origin))", ship.displayName)
                }
                AccountLine(ticket.standby ? "Standby paid" : "Fare paid", ticket.charge.credits)
                AccountLine("Balance", store.state.player.credits.credits)
                if ticket.legs.count > 1 {
                    ItineraryStrip(ticket: ticket, catalog: catalog, current: passage.legIndex)
                }
            }
            .padding(compact ? 14 : 22)
        }
        .background(PortPalette.instrument)
    }

    private var countdown: some View {
        let start = boarding ? passage.bookedAt : ticket.legs[max(0, passage.legIndex - 1)].arrival
        let departure = leg.departure.elapsedSeconds
        let duration = Double(max(1, departure - start.elapsedSeconds))
        return TimelineView(.animation(minimumInterval: 1.0 / 12, paused: !store.isClockRunning)) { _ in
            let remaining = min(duration, max(0, Double(departure) - store.mapClock.current))
            VStack(spacing: 9) {
                AccountLine("Departure", GameTimeText.stamp(leg.departure), color: PortPalette.brass)
                ResourceGauge(value: Int((1 - remaining / duration) * 1_000), capacity: 1_000, color: PortPalette.brass)
                    .accessibilityRepresentation {
                        ProgressView(value: 1 - remaining / duration).accessibilityLabel("Wait for departure")
                    }
                HStack {
                    Text("Boards in \(GameTimeText.interval(Int64(remaining)))")
                    Spacer()
                    if store.mapClock.rate > 0 {
                        Text("\(Int(ceil(remaining / store.mapClock.rate)))s at this speed")
                    }
                }.font(.system(.caption, design: .monospaced)).foregroundStyle(PortPalette.secondaryInk)
            }.padding(12).background(PortPalette.deepSteel, in: ClippedPlate())
        }
    }
}
