import GameCore
import SwiftUI

extension ShipAvailability {
    var caption: String {
        switch self {
        case .standard: "In production"
        case .announced: "Announced"
        case .newSeries: "New series"
        case .finalRun: "Final orders"
        case .retired: "Used only"
        case .independent: "Independent service"
        }
    }
}

extension ShipProduction {
    func headline(at now: GameTime, in catalog: GameCatalog) -> String {
        let old = catalog.hulls[original]?.displayName ?? "Original model"
        let new = catalog.hulls[successor]?.displayName ?? "New model"
        switch phase(at: now) {
        case .announced: return "\(new) orders open on \(GameTimeText.day(launch))"
        case .launched: return "\(new) goes on sale. Final orders for the original \(old)"
        case .retired: return "\(old) production ends as lease ships return"
        case .independent: return "\(serviceName) takes over \(old) service"
        }
    }
}

extension GameStore {
    /// One lead item, even if more than one model changed hands overnight.
    var latestShipyard: ShipProduction? {
        let now = state.currentTime
        return catalog.shipProductions.max {
            ($0.date(of: $0.phase(at: now)), $0.id) < ($1.date(of: $1.phase(at: now)), $1.id)
        }
    }

    func shipyardNews(since: GameTime) -> String? {
        let now = state.currentTime
        guard let line = latestShipyard, line.date(of: line.phase(at: now)) > since else { return nil }
        return line.headline(at: now, in: catalog) + ". See Wire → Yards."
    }
}

struct ShipyardLink: View {
    let line: ShipProduction
    let store: GameStore
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 11) {
                if let hull = store.catalog.hulls[line.successor] {
                    BuilderMark(builder: hull.builder).frame(width: 35, height: 28).accessibilityHidden(true)
                }
                Text(line.headline(at: store.state.currentTime, in: store.catalog))
                    .font(.callout.bold()).lineLimit(2).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(PortPalette.brass)
            }.padding(.vertical, 9).frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("wire.shipyard." + line.id)
    }
}

/// Keep the series, dealer and yard history on the same calendar. The
/// announcement never borrows a rotating market-news slot.
struct ShipBulletins: View {
    let store: GameStore
    @Binding var selected: String?
    let wide: Bool
    let open: (ShipHullID, ShipID?) -> Void
    private var catalog: GameCatalog { store.catalog }
    private var now: GameTime { store.state.currentTime }

    var body: some View {
        let lines = catalog.shipProductions.sorted {
            let a = $0.date(of: $0.phase(at: now)), b = $1.date(of: $1.phase(at: now))
            return a == b ? $0.id > $1.id : a > b
        }
        if let line = lines.first(where: { $0.id == selected }) ?? lines.first,
           let original = catalog.hulls[line.original], let next = catalog.hulls[line.successor] {
            if lines.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(lines) { item in
                            Button(catalog.hulls[item.successor]?.displayName ?? item.id) { selected = item.id }
                                .buttonStyle(StationKeyStyle(selected: item.id == line.id))
                        }
                    }.padding(.horizontal, 16).padding(.vertical, 8)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 12) {
                        BuilderMark(builder: next.builder).frame(width: 42, height: 36)
                        VStack(alignment: .leading, spacing: 4) {
                            InstrumentLabel("Shipyard bulletin   /   " + next.builder.rawValue, tone: next.builder.livery)
                            Text(line.headline(at: now, in: catalog)).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                        }
                    }
                    Text(next.description).font(.callout).foregroundStyle(PortPalette.secondaryInk)
                    let columns = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 18)) : AnyLayout(VStackLayout(spacing: 12))
                    columns {
                        plate(original, successor: false)
                        plate(next, successor: true)
                    }
                    DockRule()
                    SectionLabel("Production record", detail: next.dealers.map(catalog.portName).joined(separator: " / "))
                    ForEach(ShipProduction.Phase.allCases, id: \.rawValue) { phase in
                        let current = line.phase(at: now) == phase
                        let issued = now >= line.date(of: phase)
                        HStack(alignment: .firstTextBaseline, spacing: 11) {
                            Image(systemName: current ? "circle.inset.filled" : issued ? "checkmark.circle" : "circle")
                                .font(.caption.bold()).accessibilityHidden(true)
                            Text(GameTimeText.day(line.date(of: phase))).font(.callout.monospacedDigit().bold())
                                .frame(minWidth: wide ? 105 : 76, alignment: .leading)
                            Text(entry(phase, line, original, next)).font(.callout)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .foregroundStyle(current ? PortPalette.brass : issued ? PortPalette.ink : PortPalette.secondaryInk)
                        .accessibilityElement(children: .combine)
                        .accessibilityValue(current ? "Current" : issued ? "Past" : "Upcoming")
                    }
                    if store.state.player.currentStation == nil {
                        Label("Dock to visit the shipyard.", systemImage: "clock")
                            .foregroundStyle(PortPalette.secondaryInk).font(.callout)
                    }
                }
                .padding(.horizontal, wide ? 24 : 16).padding(.vertical, 16)
                .frame(maxWidth: 980, alignment: .leading).frame(maxWidth: .infinity)
            }.id(line.id)
        }
    }

    private func entry(_ phase: ShipProduction.Phase, _ line: ShipProduction, _ old: ShipHullDefinition,
                       _ new: ShipHullDefinition) -> String {
        switch phase {
        case .announced: "\(new.builder.rawValue) announces the \(new.displayName). Existing refits stay compatible."
        case .launched: "Both series on sale. Dealers lower their valuations of the original."
        case .retired: "Factory orders close for the original. Fitted lease returns join used stock. Builder service continues."
        case .independent: "\(line.serviceName) opens a parts and resale desk at \(catalog.portName(line.servicePort)). Original hulls can still get overhauls at every port for 15% more."
        }
    }

    private func plate(_ model: ShipHullDefinition, successor: Bool) -> some View {
        let status = model.availability(at: now)
        let currentPort = store.state.player.currentStation
        let listed = currentPort.map { port in
            store.state.usedShips(at: port, catalog: catalog).filter { $0.ship.hull == model.id }
        } ?? []
        let local = listed.min { $0.price < $1.price }
        let retired = status == .retired || status == .independent
        let lease = retired ? listed.first { $0.isLeaseReturn } : nil
        let rate = retired ? model.price : store.state.purchasePrice(for: model)
        let action = if let lease, let part = lease.ship.system {
            "Lease · \(part.spec.name) · \(lease.price.credits)"
        } else if let lease {
            "Lease return · \(lease.price.credits)"
        } else if retired {
            "View \(model.displayName) record"
        } else if status == .announced {
            "Preview \(model.displayName)"
        } else {
            "View new \(model.displayName)"
        }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                InstrumentLabel(status.caption, tone: successor ? PortPalette.instrumentBlue : PortPalette.brass)
                Spacer()
                InstrumentLabel("\(model.hold) hold")
            }
            ShipPortrait(finish: ShipFinish(model, ship: nil)).frame(height: wide ? 116 : 95)
                .frame(maxWidth: .infinity).accessibilityHidden(true)
            HStack(alignment: .firstTextBaseline) {
                Text(model.displayName).font(.title3.bold())
                Spacer()
                Text(rate.credits).font(.headline.monospacedDigit())
                    .foregroundStyle(PortPalette.brass)
                    .strikethrough(retired)
                    .accessibilityLabel((retired ? "Last list price " : "Price ") + rate.credits)
            }
            AccountLine("Tank · drive rating", "\(model.tank)  /  \(model.driveRating)")
            AccountLine("Service", model.serviceProvider(on: now))
            if let local {
                Button {
                    open(model.id, local.id)
                } label: {
                    HStack(spacing: 6) {
                        Text("Used here · \(local.ship.condition)%").font(.callout.bold())
                        Spacer(minLength: 0)
                        Text(local.price.credits).font(.callout.monospacedDigit().bold())
                        Image(systemName: "chevron.right").font(.caption.bold())
                    }
                    .lineLimit(1).minimumScaleFactor(0.75).foregroundStyle(PortPalette.good)
                    .frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Inspect used \(model.displayName), \(local.ship.condition)% condition, \(local.price.credits)")
                .accessibilityIdentifier(successor ? "yard.usedSuccessor" : "yard.usedOriginal")
            } else {
                AccountLine("Used here", currentPort == nil ? "In transit" : "None listed").frame(minHeight: 44)
            }
            if currentPort != nil {
                Button {
                    open(model.id, lease?.id)
                } label: {
                    HStack {
                        Text(action)
                        Spacer()
                        Image(systemName: "chevron.right")
                    }.padding(.horizontal, 5).lineLimit(1).minimumScaleFactor(0.78)
                }.buttonStyle(StationKeyStyle(primary: successor))
                    .accessibilityIdentifier(successor ? "yard.successor" : "yard.original")
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background(LinearGradient(colors: [PortPalette.instrument, PortPalette.keyBase.opacity(0.5)],
                                   startPoint: .top, endPoint: .bottom), in: ClippedPlate())
        .overlay { ClippedPlate().stroke(PortPalette.seam) }
    }
}

/// One concise callout shared by the showroom and the captain's berth.
struct SeriesNote: View {
    let hull: ShipHullDefinition
    let now: GameTime
    let catalog: GameCatalog
    var body: some View {
        if let line = hull.production {
            let status = hull.availability(at: now)
            Label(detail(line, status), systemImage: "wrench.and.screwdriver")
                .font(.callout.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(status == .finalRun ? PortPalette.brass : PortPalette.instrumentBlue)
                .accessibilityIdentifier("yard.terms")
        }
    }

    private func detail(_ line: ShipProduction, _ status: ShipAvailability) -> String {
        switch status {
        case .standard: "Successor due \(GameTimeText.day(line.launch)). Final orders close \(GameTimeText.day(line.retirement))."
        case .announced: "Orders open \(GameTimeText.day(line.launch)). Preview this design and test a route now."
        case .newSeries: "In production since \(GameTimeText.day(line.launch)). Uses the original \(catalog.hulls[line.original]?.displayName ?? "series") fittings."
        case .finalRun: "Last orders before \(GameTimeText.day(line.retirement)). Used values have fallen. Builder service runs to \(GameTimeText.day(line.handover))."
        case .retired: "Used only. \(hull.builder.rawValue) services this series until \(GameTimeText.day(line.handover)). \(line.serviceName) takes over then."
        case .independent: "Used only. \(line.serviceName) supplies parts at \(catalog.portName(line.servicePort)). Overhauls cost 15% more at all docks."
        }
    }
}

struct ShipLaunchReview: View {
    let model, old: ShipHullDefinition
    let draft: ShipLaunch
    let catalog: GameCatalog
    let filed: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 16) {
                ShipPortrait(finish: ShipFinish(model, ship: nil)).frame(width: 140, height: 60).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    InstrumentLabel(model.builder.rawValue, tone: model.builder.livery)
                    Text(model.displayName).font(.headline)
                    Text(model.price.credits).monospacedDigit().foregroundStyle(PortPalette.brass)
                }
            }
            Text("Tank \(old.tank) → \(model.tank)   ·   Drive \(old.driveRating) → \(model.driveRating)   ·   \(model.hold) hold")
                .font(.callout.bold())
            if filed {
                Text("Already filed. This update keeps the original schedule and specifications.")
            } else {
                Label("Permanent production change", systemImage: "calendar.badge.clock")
                    .font(.callout.bold()).foregroundStyle(PortPalette.warning)
                Text("Orders open in \(draft.launchInDays) days at \(model.dealers.map(catalog.portName).joined(separator: " and ")). The original \(old.displayName) goes used-only \(draft.overlapDays) days later. You keep your ships and fittings.")
                if let line = old.production {
                    let initial = old.tradeValue(at: 100, on: line.announcedAt)
                    let first = initial - old.tradeValue(at: 100, on: line.launch)
                    let total = initial - old.tradeValue(at: 100, on: line.retirement)
                    Text("The original loses \(first.credits) in resale value at launch and \(total.credits) in total by retirement.")
                }
                Text("Builder support lasts \(draft.serviceDays) days after retirement. \(draft.serviceName) then stocks parts at \(catalog.portName(StationID(rawValue: draft.servicePort))). All docks still provide service at a 15% premium.")
                Text("This schedule continues offline and survives pack changes.").fontWeight(.semibold)
            }
            Text(draft.summary).foregroundStyle(PortPalette.secondaryInk)
        }.font(.callout).fixedSize(horizontal: false, vertical: true)
    }
}
