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

/// One chronological desk for new classes, new series and changes of
/// franchise. Only the most recent phase appears on the Live channel.
struct YardBulletin: Identifiable {
    enum Filing {
        case series(ShipProduction)
        case design(ShipIntroduction)
        case change(BuilderTransition)
    }

    let filing: Filing
    let id, title, headline: String
    let builder: Shipbuilder
    let date: GameTime
}

extension GameCatalog {
    func yardBulletins(at now: GameTime) -> [YardBulletin] {
        var items: [YardBulletin] = []
        for line in shipProductions {
            guard let hull = hulls[line.successor] else { continue }
            items.append(.init(filing: .series(line), id: line.id, title: hull.displayName,
                               headline: line.headline(at: now, in: self), builder: hull.builder,
                               date: line.date(of: line.phase(at: now))))
        }
        for launch in shipIntroductions {
            guard let model = hulls[launch.hull] else { continue }
            let launched = now >= launch.launch
            let headline = launched ? "\(model.displayName) enters service" :
                "\(model.builder.rawValue) unveils the \(model.displayName)"
            items.append(.init(filing: .design(launch), id: launch.id, title: model.displayName,
                               headline: headline, builder: model.builder, date: launched ? launch.launch : launch.announcedAt))
        }
        for record in builderTransitions {
            let company = record.builder.rawValue
            let headline: String
            if let close = record.closure, now >= close {
                headline = "\(company) closes its last production line"
            } else if let loss = record.withdrawal, now >= loss {
                headline = "\(company) leaves \(record.lostPorts.map(portName).joined(separator: " and "))"
            } else if let close = record.closure {
                headline = "\(company) to end production on \(GameTimeText.day(close))"
            } else {
                headline = "\(company) announces a dealer withdrawal"
            }
            let title = contentPacks.first { $0.id == record.id && $0.builderChange != nil }?.title ?? company
            items.append(.init(filing: .change(record), id: record.id, title: title, headline: headline,
                               builder: record.builder, date: record.latest(at: now)))
        }
        return items.sorted { first, second in
            if first.date != second.date { return first.date > second.date }
            // The company-wide news explains coincident service transfers.
            let a = first.isBuilderChange, b = second.isBuilderChange
            return a != b ? a : first.id < second.id
        }
    }
}

private extension YardBulletin {
    var isBuilderChange: Bool {
        if case .change = filing { return true }
        return false
    }
}

extension GameStore {
    var latestShipyard: YardBulletin? { catalog.yardBulletins(at: state.currentTime).first }

    func shipyardNews(since: GameTime) -> String? {
        guard let line = latestShipyard, line.date > since else { return nil }
        return line.headline + ". See Wire → Yards."
    }
}

struct ShipyardLink: View {
    let line: YardBulletin
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 11) {
                BuilderMark(builder: line.builder).frame(width: 35, height: 28).accessibilityHidden(true)
                Text(line.headline)
                    .font(.callout.bold()).lineLimit(2).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(PortPalette.brass)
            }.padding(.vertical, 9).frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.console).accessibilityIdentifier("wire.shipyard." + line.id)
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
        let lines = catalog.yardBulletins(at: now)
        if let line = lines.first(where: { $0.id == selected }) ?? lines.first {
            if lines.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(lines) { item in
                            Button(item.title) { selected = item.id }
                                .buttonStyle(StationKeyStyle(selected: item.id == line.id))
                        }
                    }.padding(.horizontal, 16).padding(.vertical, 8)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 12) {
                        BuilderMark(builder: line.builder).frame(width: 42, height: 36)
                        VStack(alignment: .leading, spacing: 4) {
                            InstrumentLabel("Shipyard bulletin   /   " + line.builder.rawValue, tone: line.builder.livery)
                            Text(line.headline).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                        }
                    }
                    switch line.filing {
                    case .series(let series): record(series)
                    case .design(let launch):
                        if let model = catalog.hulls[launch.hull] {
                            newModel(model, launch)
                        }
                    case .change(let change):
                        builderRecord(change)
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

    @ViewBuilder private func record(_ line: ShipProduction) -> some View {
        if let original = catalog.hulls[line.original], let next = catalog.hulls[line.successor] {
            Text(next.description).font(.callout).foregroundStyle(PortPalette.secondaryInk)
            let columns = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 18)) : AnyLayout(VStackLayout(spacing: 12))
            columns {
                plate(original, successor: false)
                plate(next, successor: true)
            }
            DockRule()
            SectionLabel("Production record", detail: next.factoryPorts(on: now).isEmpty ? next.availability(at: now).caption : next.factoryPorts(on: now).map(catalog.portName).joined(separator: " / "))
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
        }
    }

    @ViewBuilder private func newModel(_ model: ShipHullDefinition, _ launch: ShipIntroduction) -> some View {
        let columns = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 18)) : AnyLayout(VStackLayout(spacing: 14))
        columns {
            plate(model, successor: true)
            VStack(alignment: .leading, spacing: 12) {
                SectionLabel(model.role, detail: model.tier.rawValue)
                Text(model.description).font(.callout)
                AccountLine("Orders open", GameTimeText.day(launch.launch))
                AccountLine("Opening ports", model.dealers.map(catalog.portName).joined(separator: " / "))
                AccountLine("Passenger berths", "\(model.passengerSeats)")
                AccountLine("Systems", model.systems.map { $0.spec.name }.joined(separator: " / "))
                DockRule()
                if let charter = catalog.charter(for: model.builder) {
                    Text(charter.signature).font(.callout).foregroundStyle(PortPalette.secondaryInk)
                    AccountLine("Hardware licence", charter.licensedFrom)
                }
                ShipPlansButton(hull: model, catalog: catalog)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        DockRule()
        ShipPortrait(finish: ShipFinish(model, ship: nil, cutaway: true)).frame(height: wide ? 196 : 114)
            .frame(maxWidth: .infinity)
        if let story = model.design.plan?.story {
            Text(story).font(.callout).foregroundStyle(PortPalette.secondaryInk)
        }
    }

    @ViewBuilder private func builderRecord(_ change: BuilderTransition) -> some View {
        BuilderTerms(change: change, catalog: catalog, now: now)
        DockRule()
        SectionLabel("Affected ships", detail: "Select for prices and routes")
        let ships = catalog.hullsByPrice.filter { hull in
            hull.builder == change.builder && (change.closure != nil || !Set(hull.dealers).isDisjoint(with: change.lostPorts))
        }
        ForEach(ships) { hull in
            let openPorts = hull.factoryPorts(on: now)
            let status = hull.availability(at: now)
            let listing = store.state.player.currentStation.flatMap { port in
                store.state.usedShips(at: port, catalog: catalog).filter { $0.ship.hull == hull.id }.min { $0.price < $1.price }
            }
            Button { open(hull.id, status.orderable ? nil : listing?.id) } label: {
                HStack(spacing: 12) {
                    ShipPortrait(finish: ShipFinish(hull, ship: nil), maxWidth: 400)
                        .frame(width: wide ? 174 : 92, height: wide ? 70 : 52)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(hull.displayName).font(.headline)
                        Text(openPorts.isEmpty ? status.caption : "New at " + openPorts.map(catalog.portName).joined(separator: " / "))
                            .foregroundStyle(PortPalette.secondaryInk)
                        Text("Service · \(hull.serviceProvider(on: now))").foregroundStyle(PortPalette.instrumentBlue)
                    }.font(.callout).multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    if wide, let listing {
                        VStack(alignment: .trailing, spacing: 4) {
                            InstrumentLabel("Used here")
                            Text(listing.price.credits).monospacedDigit().foregroundStyle(PortPalette.good)
                        }
                    }
                    if store.state.player.currentStation != nil { Image(systemName: "chevron.right") }
                }.frame(maxWidth: .infinity, minHeight: 55, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.console).disabled(store.state.player.currentStation == nil)
                .accessibilityIdentifier("yard.change." + hull.id.rawValue)
            DockRule()
        }
    }

    private func entry(_ phase: ShipProduction.Phase, _ line: ShipProduction, _ old: ShipHullDefinition,
                       _ new: ShipHullDefinition) -> String {
        switch phase {
        case .announced: "\(new.builder.rawValue) announces the \(new.displayName). Existing refits stay compatible."
        case .launched: "Both series on sale. Dealers lower their valuations of the original."
        case .retired: line.retirement == line.handover ? "Factory orders stop. Fitted lease returns join used stock." :
            "Factory orders close for the original. Fitted lease returns join used stock. Builder service continues."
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
                .buttonStyle(.console)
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
        if let text = terms {
            let status = hull.availability(at: now)
            Label(text, systemImage: "wrench.and.screwdriver")
                .font(.callout.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(status == .finalRun ? PortPalette.brass : PortPalette.instrumentBlue)
                .accessibilityIdentifier("yard.terms")
        }
    }

    private var terms: String? {
        let status = hull.availability(at: now)
        if status == .independent {
            let ports = hull.independentPorts(on: now).map(catalog.portName).joined(separator: " / ")
            return "Used only. Service by \(hull.serviceProvider(on: now)). Parts at \(ports). Overhauls cost 15% more at all docks."
        }
        if status == .announced, let date = hull.firstSale {
            return "Orders open \(GameTimeText.day(date)). Preview this design and test a route now."
        }
        if let close = hull.builderChanges.compactMap(\.closure).first, close > now {
            return "Factory closes \(GameTimeText.day(close)). Owned ships, refits and signed work keep their terms."
        }
        if let line = hull.production { return detail(line, status) }
        let yards = hull.independentPorts(on: now)
        if !yards.isEmpty {
            return "Independent parts and used stock at \(yards.map(catalog.portName).joined(separator: " / "))."
        }
        if let first = hull.introduction {
            return "In service since \(GameTimeText.day(first.launch)). \(hull.systems.map { $0.spec.name }.joined(separator: " and ")) mounts."
        }
        return nil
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
                if let line = old.production {
                    let ports = model.factoryPorts(on: line.launch).map(catalog.portName).joined(separator: " and ")
                    let day = CoreLoopCommandHandler.gameDaySeconds
                    let overlap = (line.retirement.elapsedSeconds - line.launch.elapsedSeconds) / day
                    let support = (line.handover.elapsedSeconds - line.retirement.elapsedSeconds) / day
                    Text("Orders open in \(draft.launchInDays) days at \(ports). The original \(old.displayName) goes used-only \(overlap) days later. You keep your ships and fittings.")
                    let initial = old.tradeValue(at: 100, on: line.announcedAt)
                    let first = initial - old.tradeValue(at: 100, on: line.launch)
                    let total = initial - old.tradeValue(at: 100, on: line.retirement)
                    Text("The original loses \(first.credits) in resale value at launch and \(total.credits) in total by retirement.")
                    let when = support > 0 ? "\(support) days after retirement" : "at retirement"
                    Text("\(line.serviceName) takes over \(when) and stocks parts at \(catalog.portName(line.servicePort)). All docks still provide service at a 15% premium.")
                }
                Text("This schedule continues offline and survives pack changes.").fontWeight(.semibold)
            }
            Text(draft.summary).foregroundStyle(PortPalette.secondaryInk)
        }.font(.callout).fixedSize(horizontal: false, vertical: true)
    }
}

/// In review the dates are relative to approval. The permanent record
/// uses the actual game clock and a separate line for each effect.
struct BuilderTerms: View {
    let change: BuilderTransition
    let catalog: GameCatalog
    var now: GameTime?

    private func when(_ date: GameTime) -> String {
        guard now != nil else {
            let days = (date.elapsedSeconds - change.announcedAt.elapsedSeconds) / CoreLoopCommandHandler.gameDaySeconds
            return "Day +\(days)"
        }
        return GameTimeText.day(date)
    }

    private func event(_ date: GameTime, _ action: String) -> some View {
        let settled = now.map { $0 >= date } ?? false
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: settled ? "checkmark.circle.fill" : "clock")
                .foregroundStyle(settled ? PortPalette.good : PortPalette.brass)
                .accessibilityLabel(settled ? "Effective" : "Scheduled")
            Text(when(date)).font(.callout.monospacedDigit().bold())
            Text(action).font(.callout).fixedSize(horizontal: false, vertical: true)
        }.accessibilityElement(children: .combine)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            if now == nil {
                Label("Permanent change · \(change.builder.rawValue)", systemImage: "building.2")
                    .font(.headline).foregroundStyle(PortPalette.warning)
            }
            Text(change.summary).font(.callout).fixedSize(horizontal: false, vertical: true)
            if let withdrawal = change.withdrawal {
                event(withdrawal, "Factory sales end at \(change.lostPorts.map(catalog.portName).joined(separator: " / ")). Local used sales continue.")
            }
            if let close = change.closure {
                event(close, "All remaining lines close. Fitted lease returns enter the used market.")
            }
            DockRule()
            AccountLine("Parts and service", change.serviceName, color: PortPalette.instrumentBlue)
            AccountLine("Independent yards", change.servicePorts.map(catalog.portName).joined(separator: " / "))
            Text("An existing model agreement takes priority. When a line loses its last dealer, overhauls remain available at every dock for 15% more. Used values fall to the retired rate.")
                .font(.callout).foregroundStyle(PortPalette.secondaryInk)
            if now == nil {
                Text("Approval starts the clock. Unconfirmed factory quotes expire when sales end. Ownership, accepted flights, cargo and fitted hardware stay intact.")
                    .font(.callout.bold())
            }
        }.fixedSize(horizontal: false, vertical: true)
    }
}

struct ShipDesignReview: View {
    let model: ShipHullDefinition
    let draft: NewShipDesign
    let catalog: GameCatalog
    let filed: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                BuilderMark(builder: model.builder).frame(width: 34, height: 25)
                VStack(alignment: .leading, spacing: 3) {
                    InstrumentLabel(model.builder.rawValue, tone: model.builder.livery)
                    Text(model.displayName + " · " + model.role).font(.headline)
                }
                Spacer()
                ShipPlansButton(hull: model, catalog: catalog, compact: true)
            }
            ShipPortrait(finish: ShipFinish(model, ship: nil)).frame(height: 128).frame(maxWidth: .infinity)
            Text(model.description)
            AccountLine("New · \(model.tier.rawValue)", model.price.credits, color: PortPalette.brass)
            AccountLine("Hold · tank · passengers", "\(model.hold)  /  \(model.tank)  /  \(model.passengerSeats)")
            AccountLine("Dealers", model.dealers.map(catalog.portName).joined(separator: " / "))
            AccountLine("Builder systems", model.systems.map { $0.spec.name }.joined(separator: " / "))
            if let charter = draft.charter {
                Text(charter.signature).foregroundStyle(PortPalette.secondaryInk)
                AccountLine("Hardware licence", charter.licensedFrom)
            }
            if filed {
                Text("Already on file. The launch date and original design stay in place.")
            } else {
                Label("Permanent design · orders open in \(draft.launchInDays) days", systemImage: "calendar.badge.clock")
                    .foregroundStyle(PortPalette.warning).fontWeight(.semibold)
                Text("Approval adds this ship to the career. Its drawings, equipment and licence stay available offline.")
                    .foregroundStyle(PortPalette.secondaryInk)
            }
        }.font(.callout).fixedSize(horizontal: false, vertical: true)
    }
}
