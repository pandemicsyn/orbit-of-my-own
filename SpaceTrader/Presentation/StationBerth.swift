import GameContent
import GameCore
import SwiftUI

struct StationBerth: View {
    @Environment(\.consoleSound) private var console
    let dock: Dock
    let layout: StationLayout
    let feedback: GameFeedback?
    let flagAssistance: Bool
    let toggleExpansion: () -> Void
    let toggleFold: () -> Void

    private var help: String? {
        guard layout.compact && flagAssistance else { return nil }
        switch dock.assistance {
        case .sponsored: return "Sponsored flight"
        case .window: return "Flight window"
        case nil: return nil
        }
    }
    private var canFold: Bool { layout.compact && !layout.sideBySide }
    private var narrowPicture: Bool { layout.canExpand && layout.berthWidth < 520 }
    private var title: String { dock.catalog.portName(dock.port) }
    private var subtitle: String {
        let name = dock.station.displayName
        return name.hasPrefix(title + " ") ? String(name.dropFirst(title.count + 1)) : name
    }

    var body: some View {
        let row = layout.radioHeight > 0 ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        row {
            ZStack(alignment: .topLeading) {
                if !layout.folded {
                    BerthPanorama(station: dock.station, asset: dock.catalog.hulls[dock.ship.hull]?.asset ?? AssetManifest.cicadaDocked.rawValue,
                                  state: dock.state, ship: dock.ship, signal: feedback,
                                  departure: dock.linerDeparture, design: dock.catalog.hulls[dock.ship.hull]?.design,
                                  catalog: dock.catalog)
                        .environment(\.dockSound, console.dock(at: dock.station.interior))
                    if layout.canExpand {
                        RadialGradient(colors: [.black.opacity(0.74), .black.opacity(0.44), .clear],
                                       center: .topLeading, startRadius: 0, endRadius: 249)
                            .frame(width: 250, height: min(layout.pictureHeight, 250))
                            .allowsHitTesting(false)
                    } else {
                        LinearGradient(colors: [.black.opacity(0.77), .black.opacity(0.35), .clear],
                                       startPoint: .top, endPoint: .bottom)
                            .frame(height: min(146, layout.pictureHeight * 0.54) + layout.overhead)
                            .offset(y: -layout.overhead)
                            .allowsHitTesting(false)
                    }
                }
                if feedback == nil && dock.store.persistenceNotice == nil {
                    location
                } else if layout.roomForCaptain {
                    HStack {
                        Spacer()
                        CaptainKey(record: dock.state.captain, dock: dock)
                    }
                    .padding(.top, 10).padding(.trailing, 10)
                } else if layout.folded {
                    HStack { Spacer(); foldButton }.padding(.top, 5).padding(.trailing, 3)
                }
                if !layout.folded, let help {
                    VStack {
                        Spacer()
                        assistanceButton(help)
                    }
                    .padding(.leading, 11).padding(.bottom, 4)
                } else if !layout.folded {
                    VStack {
                        Spacer()
                        Button { dock.show(.hangar) } label: {
                            HStack(spacing: 8) {
                                Circle().fill(PortPalette.good).frame(width: 6, height: 6)
                                if !narrowPicture { Text("DOCKED").tracking(1.3) }
                                Text(dock.ship.displayName.uppercased()).foregroundStyle(PortPalette.secondaryInk)
                                Image(systemName: "chevron.right").foregroundStyle(PortPalette.brass)
                            }
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .padding(.vertical, 6).padding(.horizontal, 10)
                            .background(PortPalette.deepSteel.opacity(0.88), in: ClippedPlate(cut: 5))
                            .frame(minHeight: 44, alignment: .bottom)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Open hangar, ship dealers and Starliners")
                    }
                    .padding(.leading, layout.compact ? 12 : 22)
                    .padding(.bottom, layout.compact ? 9 : 15)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .overlay(alignment: .bottomTrailing) {
                if !layout.folded {
                    HStack(alignment: .bottom, spacing: 9) {
                        if layout.canExpand { expandButton }
                        WireButton(state: dock.state, dock: dock,
                                   small: narrowPicture || layout.compact && layout.sideBySide, keycap: true)
                    }
                    .padding(.trailing, layout.compact ? 12 : 22)
                    .padding(.bottom, layout.compact ? 9 : 15)
                }
            }
            if layout.radioHeight > 0 {
                StationRadio(dock: dock, condensed: true)
                    .frame(height: layout.radioHeight)
            } else if layout.radioWidth > 0 {
                let minimum = layout.radioWidth < 340 ? 325 : layout.canExpand ? 280 : 295
                StationRadio(dock: dock, condensed: layout.berthHeight < CGFloat(minimum))
                    .frame(width: layout.radioWidth)
            }
        }
    }

    private var expandButton: some View {
        Button(action: toggleExpansion) {
            Label(layout.expanded ? "Return" : "Dock view",
                  systemImage: layout.expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                .textCase(.uppercase)
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .foregroundStyle(PortPalette.ink)
                .padding(.horizontal, 10).frame(height: 27)
                .background(PortPalette.deepSteel.opacity(0.94), in: ClippedPlate(cut: 5))
                .overlay { ClippedPlate(cut: 5).stroke(PortPalette.secondaryInk.opacity(0.5)) }
                .frame(minHeight: 44, alignment: .bottom)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut("8", modifiers: .command)
        .accessibilityIdentifier("dock.expand")
        .accessibilityLabel(layout.expanded ? "Return to station" : "Expand dock view")
        .help(layout.expanded ? "Return to station · ⌘8" : "Expand dock view · ⌘8")
    }

    private func assistanceButton(_ message: String) -> some View {
        Button { dock.show(.market) } label: {
            Label(message, systemImage: "antenna.radiowaves.left.and.right")
                .font(.system(size: 13, weight: .bold)).foregroundStyle(PortPalette.brass)
                .padding(.horizontal, 10).frame(minHeight: 44)
                .background(PortPalette.deepSteel.opacity(0.94), in: ClippedPlate())
        }
        .buttonStyle(.plain)
        .accessibilityHint("View dispatch in Market")
    }

    private var foldButton: some View {
        Button(action: toggleFold) {
            Image(systemName: layout.folded ? "chevron.down" : "chevron.up")
                .font(.system(size: 15, weight: .bold))
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(layout.folded ? "Show berth" : "Collapse berth")
    }

    private var location: some View {
        let small = layout.compact || layout.pictureHeight < 220 || narrowPicture
        let size: CGFloat = layout.folded ? 20 : small ? 31 : 46
        return HStack(alignment: layout.folded ? .center : .top, spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title.uppercased())
                    .font(.system(size: size, weight: .heavy).width(.condensed))
                    .tracking(size * 0.022).foregroundStyle(.white)
                if !layout.folded {
                    Text(subtitle)
                        .font(.system(size: small ? 13 : 16, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                CaptainKey(record: dock.state.captain, dock: dock, compact: small || layout.berthWidth < 555)
                if layout.folded { WireButton(state: dock.state, dock: dock, small: true) }
                if let help, layout.folded {
                    assistanceButton(help)
                }
                if canFold { foldButton }
            }
            .padding(.top, layout.folded || small ? 0 : 7)
        }
        .lineLimit(1).minimumScaleFactor(0.65)
        .shadow(color: .black.opacity(0.9), radius: 4, y: 1)
        .padding(.top, layout.folded ? 5 : small ? 9 : 16)
        .padding(.leading, small ? 15 : 22)
        .padding(.trailing, canFold ? 3 : small ? 15 : 22)
    }
}

struct BerthPanorama: View {
    let station: StationDefinition
    let asset: String
    let state: GameState
    var ship: ShipState?
    var signal: GameFeedback?
    var departure: GameTime?
    var design: ShipDesign?
    var catalog = GameContent.newCareer.catalog
    var paint: ShipLivery?

    var body: some View {
        if let berth = BerthState(station: station, asset: asset, ship: ship, state: state, departure: departure,
                                  design: design, catalog: catalog, paint: paint) {
            // A dealer can switch ports in place. Keep the SKView through
            // trades and resizes, and replace the whole set on a port change.
            LiveBerth(berth: berth, signal: signal).id(station.id)
        } else {
            // A content pack may supply a painting without a live set.
            ZStack {
                if let image = station.visualIdentity.backgroundAssetName {
                    Image(image).resizable().scaledToFill()
                }
                ShipPortrait(finish: ShipFinish(asset: asset, design: design ?? ShipDesign(), ship: ship, paint: paint)).padding()
            }
            .clipped().accessibilityHidden(true)
        }
    }
}

/// This channel is also used by compact screens above the exchange list.
struct StationRadio: View {
    let dock: Dock
    var condensed = false

    var body: some View {
        let opening = OpeningDispatch(dock: dock, condensed: true, highlighted: true)
        let available = dock.guideOpening && dock.store.guide.enabled && dock.assistance == nil &&
            dock.state.orders.active == nil && dock.store.arrivalSummary == nil && dock.dispatch == nil
        GuideReceiver(hint: available ? opening.hint : nil, automatic: .dispatch) { callout in
            if let callout {
                if dock.compact {
                    guided(callout, opening)
                } else if dock.layout.pinDispatchKeys {
                    opening.withPinnedKeys(below: callout)
                        .padding(.horizontal, 12).padding(.vertical, 5)
                        .background(PortPalette.instrument)
                } else {
                    WorkPane { guided(callout, opening) }
                        .background(PortPalette.instrument)
                }
            } else {
                regular
            }
        }
    }

    // A portrait iPad has a shallow radio strip. Put the controller's
    // message beside the live offer so its action stays in view.
    private func guided(_ callout: GuideCallout, _ opening: OpeningDispatch) -> some View {
        let strip = dock.layout.radioHeight > 0 && !dock.layout.sideBySide
        let layout = strip ? AnyLayout(HStackLayout(spacing: 20)) : AnyLayout(VStackLayout(spacing: 12))
        return layout {
            HStack(spacing: 10) {
                portrait(size: strip ? 68 : 48)
                callout
            }
            .frame(maxWidth: strip ? dock.layout.berthWidth * 0.46 : .infinity)
            opening
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(PortPalette.instrument)
    }

    @ViewBuilder private var regular: some View {
        if dock.layout.radioHeight > 0, dock.layout.sideBySide {
            WorkPane {
                HStack(alignment: .top, spacing: 14) {
                    portrait(size: dock.layout.berthWidth < 520 ? 54 : 74)
                    VStack(alignment: .leading, spacing: 8) {
                        InstrumentLabel(dock.authority?.displayName ?? "Port control", tone: PortPalette.good)
                        transmission
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
            }
            .background(PortPalette.instrument)
            .overlay(alignment: .top) { DockRule() }
        } else if dock.layout.radioHeight > 0 {
            HStack(spacing: 18) {
                portrait(size: 76)
                VStack(alignment: .leading, spacing: 5) {
                    InstrumentLabel("Port control", tone: PortPalette.good)
                    Text(dock.authority?.displayName ?? "Port authority").font(.headline)
                    Text(dock.authority?.role ?? dock.station.displayName)
                        .font(.subheadline).foregroundStyle(PortPalette.secondaryInk)
                }
                .frame(width: 165, alignment: .leading)
                .lineLimit(2).minimumScaleFactor(0.8)
                Rectangle().fill(PortPalette.seam).frame(width: 1, height: 94)
                WorkPane { transmission.padding(.vertical, 10) }
            }
            .padding(.horizontal, 20)
            .background(LinearGradient(colors: [PortPalette.keyBase, PortPalette.instrument, PortPalette.deepSteel],
                                       startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(alignment: .top) { DockRule() }
        } else if dock.compact {
            HStack(alignment: .top, spacing: 11) {
                portrait(size: 48)
                transmission
            }
            .padding(.horizontal, 13).padding(.vertical, 10)
            .background(PortPalette.instrument)
            .overlay(alignment: .bottom) { DockRule() }
        } else {
            WorkPane {
                VStack(alignment: .leading, spacing: condensed ? 8 : 14) {
                    if condensed && (dock.assistance != nil || dock.layout.berthHeight < 190) {
                        if dock.assistance == nil {
                            InstrumentLabel(dock.authority?.displayName ?? "Port control", tone: PortPalette.good)
                        }
                    } else {
                        HStack(spacing: 13) {
                            portrait(size: condensed ? 45 : 72)
                            VStack(alignment: .leading, spacing: 4) {
                                if !condensed {
                                    HStack(spacing: 7) {
                                        Image(systemName: "waveform").foregroundStyle(PortPalette.good)
                                        InstrumentLabel("Port control", tone: PortPalette.good)
                                    }
                                }
                                Text(dock.authority?.displayName ?? "Port authority")
                                    .font(.system(size: condensed ? 15 : 18, weight: .bold))
                                Text(dock.authority?.role ?? dock.station.displayName)
                                    .font(.system(size: 13, weight: .medium)).foregroundStyle(PortPalette.secondaryInk)
                            }
                            .lineLimit(1).minimumScaleFactor(0.72)
                        }
                    }
                    if !condensed { DockRule() }
                    transmission
                }
                .padding(.horizontal, condensed ? 14 : 20)
                .padding(.vertical, condensed ? 10 : 18)
            }
            .background(LinearGradient(colors: [PortPalette.keyBase, PortPalette.instrument, PortPalette.deepSteel],
                                       startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(alignment: .leading) { Rectangle().fill(PortPalette.seam).frame(width: 2) }
        }
    }

    private func portrait(size: CGFloat) -> some View {
        Group {
            if let asset = dock.station.visualIdentity.authorityPortraitAssetName {
                Image(asset).resizable().interpolation(.none).scaledToFill()
            } else {
                Image(systemName: "person.bust.fill")
            }
        }
        .frame(width: size, height: size)
        .background(PortPalette.deepSteel)
        .clipShape(ClippedPlate())
        .overlay { ClippedPlate().stroke(PortPalette.emptyMeter) }
        .accessibilityLabel(dock.authority?.displayName ?? "Port authority")
        .accessibilityHidden(!dock.compact)
    }

    @Environment(\.openWire) private var openWire

    @ViewBuilder private var transmission: some View {
        if let run = dock.state.orders.active {
            PendingDispatch(dock: dock, run: run)
        } else if let landing = dock.store.arrivalSummary, landing.station == dock.port,
                  let report = dock.desk.arrival, report.receipt.journey.arrivesAt == landing.arrivedAt {
            ArrivalHail(dock: dock, report: report, condensed: condensed)
        } else {
            switch dock.assistance {
            case .window(let flight, let cost):
                DepartureWindow(dock: dock, flight: flight, topUpCost: cost)
            case .sponsored(let route):
                SponsoredDispatch(dock: dock, route: route)
            case nil:
                if dock.cabinOpen {
                    CabinDispatch(dock: dock, booking: dock.cabinSelection, condensed: condensed)
                } else if let letter = dock.state.correspondence.first(where: {
                    $0.active?.offers.contains(where: { $0.origin == dock.port }) == true
                }) {
                    CampaignLink(run: letter, catalog: dock.catalog) { openWire.campaign(letter, dock: dock) }
                } else if let news = dock.store.projectNews, news.site.station == dock.port,
                   dock.state.ledger.latest?.journey.arrivesAt == news.issued {
                    VStack(alignment: .leading, spacing: 6) {
                        if !condensed {
                            Text(news.latest?.message.subject ?? news.site.name)
                                .font(.headline).fixedSize(horizontal: false, vertical: true)
                        }
                        ProjectLink(brief: news) { openWire.project(news.site, dock: dock) }
                    }
                } else if let dispatch = dock.dispatch {
                    WireDispatch(dock: dock, event: dispatch.event, offer: dispatch.offer, condensed: condensed)
                } else if dock.seats > 1,
                          let lead = dock.desk.departures.compactMap(\.best).first(where: { $0.affordable && $0.forecast.net > 0 }) {
                    CabinDispatch(dock: dock, booking: lead.cabin, condensed: condensed, suggestion: lead)
                } else {
                    OpeningDispatch(dock: dock, condensed: condensed)
                }
            }
        }
    }
}

private struct PendingDispatch: View {
    let dock: Dock
    let run: OrderRun
    @Environment(\.openOrders) private var openOrders

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            switch run.instruction {
            case .standing(let line):
                Label("Standing orders · \(run.index) of \(line.trips) landed", systemImage: "repeat")
                    .font(.headline).foregroundStyle(PortPalette.keyLight)
                if let date = run.retryDeparture {
                    Text("Checking for eligible work on \(GameTimeText.stamp(date))").orderHint()
                }
                Text("\(line.work.title) · Keep \(line.cashReserve.credits) and \(line.fuelReserve) fuel").orderHint()
            case .purchase(let order):
                Label("Limit buy · \(dock.catalog.good(order.buy.item))", systemImage: "shippingbox.fill")
                    .font(.headline).foregroundStyle(PortPalette.keyLight)
                Text("Buy \(order.buy.quantity) at up to \(order.buy.unitCeiling.credits) each. Spend at most \(order.maximumSpend.credits).")
                    .font(.callout)
                Text("Expires \(GameTimeText.stamp(order.through))").orderHint()
            case .route(let legs):
                if let leg = run.leg {
                    HStack(spacing: 10) {
                        WorldBadge(port: leg.destination, catalog: dock.catalog, size: 32)
                        Text("Departure for \(dock.catalog.portName(leg.destination))").font(.headline)
                        Spacer(minLength: 0)
                        InstrumentLabel("\(run.index + 1)/\(legs.count)", tone: PortPalette.keyLight)
                    }
                    Text("\(leg.cabin?.seatLabel ?? leg.offer?.lane.name ?? leg.burn.rawValue.capitalized) · \(GameTimeText.stamp(leg.departure))")
                        .font(.callout.weight(.medium))
                    Text("Cargo and fuel up to \(leg.maximumSpend.credits) · Keep \(leg.fuelReserve) fuel").orderHint()
                }
            }
            Button { openOrders(.desk) } label: {
                HStack {
                    Label("Review orders", systemImage: "list.bullet.clipboard")
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption.bold())
                }.padding(.horizontal, 6)
            }.buttonStyle(StationKeyStyle()).accessibilityIdentifier("dispatch.orders")
        }
    }
}
