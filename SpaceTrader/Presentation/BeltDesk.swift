import GameContent
import GameCore
import OrbitalMechanics
import SwiftUI

struct BeltOpener: Sendable {
    var show: @MainActor @Sendable () -> Void
    @MainActor func callAsFunction() { show() }
}

extension EnvironmentValues {
    @Entry var openBelt = BeltOpener {}
}

struct BeltPosting: View {
    let region: BeltRegion
    let claim: BeltClaim
    let now: GameTime
    @Environment(\.openBelt) private var openBelt

    var body: some View {
        Button { openBelt() } label: {
            HStack(spacing: 13) {
                Image(region.marker).resizable().interpolation(.none).frame(width: 46, height: 46)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Main Belt · \(claim.site.name)").font(.system(size: 16, weight: .bold))
                    if claim.accepting && claim.nextRequest <= now {
                        Text(claim.rushEnds == nil ? "Supply run  ·  \(claim.site.fee.credits) + \(claim.share) Iron Ore" :
                                "Rich seam  ·  Buyer on site").foregroundStyle(PortPalette.good)
                    } else {
                        let opens = claim.accepting ? claim.nextRequest : claim.closes
                        Text("Next call · \(GameTimeText.day(opens))").foregroundStyle(PortPalette.secondaryInk)
                    }
                }.font(.system(size: 14, weight: .medium))
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(PortPalette.brass)
            }
            .padding(.vertical, 9).padding(.horizontal, 16)
            .background(PortPalette.selected.opacity(0.42))
        }.buttonStyle(.console).accessibilityIdentifier("jobs.belt")
    }
}

struct BeltDesk: View {
    let store: GameStore
    var returnTo = "Market"
    let close: () -> Void
    let plan: (PlannerIntent) -> Void
    @State private var sellAtClaim = false
    @State private var burn = BurnProfile.economy
    @State private var message: String?
    @State private var waiting: ApprovedWait?
    @Environment(\.dynamicTypeSize) private var textSize
    private var state: GameState { store.state }
    private var now: GameTime { state.currentTime }

    var body: some View {
        GeometryReader { proxy in
            if let region = store.catalog.belt, let claim = state.beltClaim(in: store.catalog),
               let vessel = state.player.boardedShip, state.player.currentStation == region.hub {
                let wide = proxy.size.width >= 884 && !textSize.isAccessibilitySize
                let forecast = store.transferPlanner.beltForecast(
                    from: state, catalog: store.catalog, sellAtClaim: sellAtClaim && claim.buyerPrice != nil, burn: burn
                )
                VStack(spacing: 0) {
                    heading(vessel, width: proxy.size.width)
                    DockRule()
                    if wide {
                        HStack(spacing: 0) {
                            ScrollView {
                                VStack(spacing: 0) {
                                    landscape(region, claim, height: min(408, max(186, proxy.size.height - 514)))
                                    claimDetails(region, claim, forecast.shift)
                                }
                            }
                            .frame(width: min(proxy.size.width * 0.52, 795))
                            Rectangle().fill(PortPalette.seam).frame(width: 1)
                            ScrollView { terms(region, claim, forecast) }
                                .background(PortPalette.instrument)
                        }
                    } else {
                        ScrollView {
                            VStack(spacing: 0) {
                                landscape(region, claim, height: min(295, proxy.size.width * 0.48, proxy.size.height * 0.32))
                                terms(region, claim, forecast).background(PortPalette.instrument)
                                DockRule()
                                claimDetails(region, claim, forecast.shift)
                            }
                        }
                    }
                    DockRule()
                    actions(region, claim, forecast, compact: !wide)
                }
                .onChange(of: claim.rushEnds) { _, _ in sellAtClaim = false }
                .onChange(of: claim.cycle) { _, _ in message = nil }
                .onChange(of: burn) { _, _ in message = nil }
                .onChange(of: sellAtClaim) { _, _ in message = nil }
            } else {
                BackKey(destination: returnTo, action: close)
            }
        }
        .foregroundStyle(PortPalette.ink)
        .background(PortPalette.deepSteel)
    }

    private func heading(_ vessel: ShipState, width: CGFloat) -> some View {
        HStack(spacing: 13) {
            BackKey(destination: returnTo, action: close)
                .accessibilityIdentifier("belt.back")
            Rectangle().fill(PortPalette.seam).frame(width: 1, height: 21)
            Text("Main Belt").font(.system(size: 18, weight: .bold))
            if width >= 680 {
                Text("Ceres approaches").foregroundStyle(PortPalette.secondaryInk).font(.callout)
            }
            Spacer(minLength: 0)
            if width >= 840 {
                Text(vessel.displayName).font(.callout.bold())
                Label("\(vessel.fuel)/\(vessel.fuelCapacity)", systemImage: "fuelpump.fill")
                    .foregroundStyle(PortPalette.instrumentBlue).font(.callout.monospacedDigit())
            }
            Text(state.player.credits.credits)
                .font(.system(size: 16, weight: .bold, design: .monospaced)).foregroundStyle(PortPalette.keyLight)
        }.lineLimit(1).minimumScaleFactor(0.75).padding(.horizontal, 18).frame(minHeight: 50)
    }

    private func landscape(_ region: BeltRegion, _ claim: BeltClaim, height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            CutterVista(region: region, working: !claim.depleted && !state.isPaused, fast: !claim.isSlow)
                .frame(height: height)
                .overlay(alignment: .bottomLeading) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(claim.rushEnds == nil ? "CLAIM  \(String(format: "%03lld", claim.cycle + 1))" : "RICH SEAM   /   BUYER ON SITE")
                            .font(.system(size: 12, weight: .bold, design: .monospaced)).tracking(1.6)
                            .foregroundStyle(PortPalette.keyLight)
                        Text(claim.site.name).font(.system(size: 32, weight: .bold, design: .rounded))
                    }
                    .shadow(radius: 2)
                    .padding(18).frame(maxWidth: .infinity, alignment: .leading)
                    .background(LinearGradient(colors: [.clear, .black.opacity(0.9)], startPoint: .top, endPoint: .bottom))
                }
            DockRule()
            HStack(alignment: .center, spacing: 14) {
                Image(region.portrait).resizable().interpolation(.none).frame(width: 70, height: 70)
                    .clipShape(ClippedPlate(cut: 6))
                VStack(alignment: .leading, spacing: 5) {
                    Text("\(region.boss)   /   Shift boss")
                        .font(.system(size: 14, weight: .bold)).foregroundStyle(PortPalette.keyLight)
                    Text(dispatch(claim)).font(.system(size: 15)).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }.padding(.horizontal, 17).padding(.vertical, 13).background(PortPalette.instrument)
            DockRule()
        }
    }

    private func claimDetails(_ region: BeltRegion, _ claim: BeltClaim, _ run: BeltShift?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            BeltChart(region: region, name: claim.site.name, run: run).frame(height: 142)
            DockRule()
            VStack(alignment: .leading, spacing: 11) {
                HStack {
                    Text(region.cooperative).font(.headline)
                    Spacer()
                    Text("Closes \(GameTimeText.day(claim.closes))").font(.callout.monospacedDigit())
                        .foregroundStyle(PortPalette.secondaryInk)
                }
                HStack(spacing: 12) {
                    CommodityIcon(id: region.ore, size: 30)
                    ProgressView(value: Double(claim.remaining), total: Double(claim.site.ore))
                        .tint(PortPalette.brass)
                    Text("\(claim.remaining) / \(claim.site.ore) ore").font(.callout.monospacedDigit())
                }
                Text(claim.depleted ? "Cut exhausted" : claim.isSlow ? "Short on stores · 1 ore every 12 days" :
                        "Supplied until \(GameTimeText.day(claim.storesThrough)) · 1 ore every 3 days")
                    .font(.callout).foregroundStyle(claim.isSlow || claim.depleted ? PortPalette.warning : PortPalette.good)
                Text("Next lease · \(claim.nextSite.name)").font(.callout).foregroundStyle(PortPalette.secondaryInk)
            }.padding(18)
        }
    }

    private func dispatch(_ claim: BeltClaim) -> String {
        if claim.depleted { return "We’re down to dust. I’m moving the cutter to \(claim.nextSite.name) when our tow comes in." }
        if claim.nextRequest > now { return "Both heads are cutting again. I’ll call when we’re down to the last crate." }
        if let until = claim.rushEnds { return "Bright metal all the way through. A lighter’s buying shares here until \(GameTimeText.day(until))." }
        if claim.isSlow { return "One head’s idle. Bring the spare drive and a crate of food. Give us eight days to get back up to speed." }
        return claim.site.description
    }

    @ViewBuilder
    private func terms(_ region: BeltRegion, _ claim: BeltClaim, _ forecast: BeltForecast) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if let notice = store.persistenceNotice {
                PersistenceNotice(notice: notice, dismiss: store.dismissPersistenceNotice)
            }
            if let previous = state.beltReceipts.first, previous.shift.ship == state.player.activeShip,
               forecast.shift == nil || now < previous.shift.arrival.addingDays(1) {
                SectionLabel("Shift settled", detail: previous.shift.name)
                BeltStatement(receipt: previous)
                DockRule()
            }
            if let run = forecast.shift {
                SectionLabel("Supply run", detail: "\(GameTimeText.duration(run.arrival.elapsedSeconds - run.departure.elapsedSeconds)) round trip")
                stores(region.food, cost: run.foodBought)
                stores(region.machinery, cost: run.machineryBought)
                HStack(spacing: 11) {
                    Image(systemName: "fuelpump.fill").font(.system(size: 17))
                        .foregroundStyle(PortPalette.instrumentBlue).frame(width: 31)
                    Text("\(run.fuel) fuel · both legs").font(.system(size: 15, weight: .semibold))
                    Spacer()
                    Text(run.fuelBought == 0 ? "In tank" : "Top up \((run.fuelBought * run.fuelPrice).credits)")
                        .font(.callout.weight(.medium)).foregroundStyle(PortPalette.instrumentBlue)
                }
                DockRule()
                HStack {
                    Text("Pay on return").font(.headline)
                    Spacer()
                    Text(run.proceeds.credits).foregroundStyle(PortPalette.good).font(.title3.bold().monospacedDigit())
                    if run.keptOre > 0 {
                        Text("+ \(run.keptOre)").font(.headline)
                        CommodityIcon(id: run.ore, size: 27)
                    }
                }
                if let price = claim.buyerPrice {
                    Selector("Iron Ore", choices: [false, true], selection: $sellAtClaim,
                             key: { "belt.ore.\($0 ? "sell" : "keep")" }) { sell in
                        sell ? "Sell for \((price * run.oreCount).credits)" : "Keep \(run.oreCount) ore"
                    }
                    .accessibilityIdentifier("belt.ore")
                }
                AccountLine(run.keptOre == 0 ? "Net with ore sale" : "Net before ore sale", run.net.netText, color: run.net.netColor)
                AccountLine("Return to Ceres", GameTimeText.stamp(run.arrival))
                Text("Includes \((run.food.cost + run.machinery.cost).credits) for stores and \(run.fuelValue.credits) in fuel. " +
                     (run.keptOre == 0 ? "The buyer collects your share at the claim." :
                        "Your share stays aboard." + (forecast.hubBid.map { " Ceres bid ≈ \($0.credits)." } ?? "")))
                    .font(.system(size: 13)).lineSpacing(2).foregroundStyle(PortPalette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let issue = forecast.issue {
                SectionLabel(claim.depleted ? "Claim exhausted" : "Supply call")
                Text(issue.message).font(.callout).foregroundStyle(PortPalette.keyLight)
                if !claim.accepting || claim.nextRequest > now {
                    let next = claim.accepting ? claim.nextRequest : claim.closes
                    AccountLine("Next opening", GameTimeText.stamp(next))
                } else {
                    Text("Bring 1 Food and 1 Machinery. The tender buys missing supplies from Ceres at the current ask.")
                        .foregroundStyle(PortPalette.secondaryInk).font(.callout)
                    if sellAtClaim {
                        Button("Keep ore instead") { sellAtClaim = false }.buttonStyle(StationKeyStyle())
                    } else if let bid = claim.buyerPrice {
                        Button("Sell at the claim for \((bid * claim.share).credits)") { sellAtClaim = true }
                            .buttonStyle(StationKeyStyle())
                    }
                }
            }
            DockRule()
            if let leg = state.orders.active?.leg {
                SectionLabel("Scheduled departure")
                AccountLine(store.catalog.portName(leg.destination), GameTimeText.stamp(leg.departure))
                if forecast.shift != nil {
                    Text("The return fits your approved launch, fuel reserve and spending cap at current prices.")
                        .font(.callout).foregroundStyle(PortPalette.good)
                }
            } else if state.orders.active == nil {
                comparisons(forecast)
            }
        }
        .padding(19)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func stores(_ item: CommodityID, cost: Int) -> some View {
        HStack(spacing: 11) {
            CommodityIcon(id: item, size: 31)
            Text("1 × \(store.catalog.good(item))").font(.system(size: 15, weight: .semibold))
            Spacer()
            Text(cost == 0 ? "Aboard" : "Buy \(cost.credits)")
                .font(.callout.weight(.medium)).foregroundStyle(cost == 0 ? PortPalette.good : PortPalette.ink)
        }
    }

    @ViewBuilder private func comparisons(_ forecast: BeltForecast) -> some View {
        SectionLabel("Onward to Mars", detail: "Arcadia")
        let hull = state.player.boardedShip.flatMap { store.catalog.hulls[$0.hull] }
        Selector("Mars burn", choices: BurnProfile.allCases.filter { hull?.burns.contains($0) == true }, selection: $burn,
                 key: { "belt.burn.\($0.rawValue)" }) { $0.rawValue.capitalized }
            .accessibilityIdentifier("belt.burn")
        departure("Leave now", forecast.direct)
        if forecast.shift != nil {
            DockRule()
            departure("Shift first", forecast.afterShift)
        }
        Text("Forecast includes the best available job and sale of spare cargo at arrival. Prices and unsigned jobs can change.")
            .font(.system(size: 13)).lineSpacing(2).foregroundStyle(PortPalette.secondaryInk)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func departure(_ text: String, _ option: BeltDeparture?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(text).font(.system(size: 16, weight: .bold))
                Spacer()
                if let option {
                    Text(option.net.netText).font(.system(size: 17, weight: .bold, design: .monospaced))
                        .foregroundStyle(option.net.netColor)
                }
            }
            if let option {
                let job = option.plan.offer?.lane.name ?? "Spot sale"
                let premium = option.bonus > 0 ? " · +\(option.bonus.formatted()) bonus" : ""
                Text("\(job)\(premium)").font(.system(size: 14)).foregroundStyle(PortPalette.secondaryInk)
                let seconds = max(1, option.arrival.elapsedSeconds - now.elapsedSeconds)
                let rate = Double(option.net) * Double(CoreLoopCommandHandler.gameDaySeconds) / Double(seconds)
                HStack {
                    Text("Arrive \(GameTimeText.stamp(option.arrival))")
                    Spacer(minLength: 6)
                    Text(rate.rateText)
                }
                .lineLimit(1).minimumScaleFactor(0.77)
                .font(.system(size: 13, weight: .medium, design: .monospaced)).foregroundStyle(PortPalette.instrumentBlue)
            } else {
                Text("No affordable burn with this load. Check flight planning.")
                    .font(.callout).foregroundStyle(PortPalette.warning)
            }
        }
    }

    private func actions(_ region: BeltRegion, _ claim: BeltClaim, _ forecast: BeltForecast, compact: Bool) -> some View {
        VStack(spacing: 8) {
            if compact, let run = forecast.shift {
                HStack {
                    Text(GameTimeText.duration(run.arrival.elapsedSeconds - run.departure.elapsedSeconds))
                    Spacer()
                    let ore = run.keptOre > 0 ? " + \(run.keptOre) ore" : ""
                    Text("Pay \(run.proceeds.credits)\(ore)").foregroundStyle(PortPalette.good)
                }
                .font(.system(size: 14, weight: .semibold, design: .monospaced))
                .lineLimit(1).minimumScaleFactor(0.8)
                .frame(maxWidth: 810)
            }
            if let message { Text(message).font(.callout.weight(.medium)).foregroundStyle(PortPalette.warning) }
            HStack(spacing: 12) {
                if let direct = forecast.direct, state.orders.active == nil {
                    Button { plan(PlannerIntent(direct.plan)) } label: {
                        Label("Plan Mars", systemImage: "arrow.up.right")
                    }
                    .buttonStyle(StationKeyStyle(height: 48))
                    .accessibilityIdentifier("belt.plan")
                }
                if let run = forecast.shift {
                    Button {
                        perform(.startBeltShift(run))
                    } label: {
                        Text(run.spend > 0 ? "Load & fly · \(run.spend.credits)" : "Fly supply run").fontWeight(.bold)
                    }
                    .buttonStyle(StationKeyStyle(primary: true, height: 48))
                    .accessibilityIdentifier("belt.sign")
                    .help("Commit both burns and collect pay and cargo automatically at Ceres")
                } else if (!claim.accepting || claim.nextRequest > now) && state.orders.active == nil {
                    let next = claim.accepting ? claim.nextRequest : claim.closes
                    Button("Wait for call") {
                        waiting = ApprovedWait(until: next, port: region.hub, ship: state.player.activeShip)
                    }
                    .buttonStyle(StationKeyStyle(height: 48)).disabled(state.isPaused)
                    .accessibilityIdentifier("belt.wait")
                    .consoleHelp("Review the wait first. Nothing changes until you confirm.")
                    .gameDialog(item: $waiting) { wait in
                        BeltWaitDecision.dialog(store: store, region: region, claim: claim, current: next, wait: wait) { command in
                            perform(command)
                        }
                    }
                } else {
                    Button("Back to \(returnTo)", action: close).buttonStyle(StationKeyStyle(height: 48))
                }
            }
            .lineLimit(1).minimumScaleFactor(0.68).frame(maxWidth: 810)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private func perform(_ command: GameCommand) {
        message = nil
        if case .rejected(let issue) = store.send(command) { message = issue.message }
    }
}

/// Waiting docked at the hub for the claim's next call: the shift boss
/// asking, the exact date, and what the wait does to the board and to work.
@MainActor
enum BeltWaitDecision {
    static func dialog(store: GameStore, region: BeltRegion, claim: BeltClaim, current: GameTime?, wait: ApprovedWait,
                       send: @escaping @MainActor (GameCommand) -> Void) -> GameDialog {
        let state = store.state
        let why = DockWaitTerms.blocked(wait, current: current, state: state)
        let risk = !DockWaitTerms.lapsing(state, before: wait.until).isEmpty
        let confirm = GameDialogAction("Wait until \(GameTimeText.day(wait.until))", id: "belt.wait.confirm",
                                       role: risk ? .destructive : .primary, isEnabled: why == nil,
                                       help: why ?? "Advance the clock at \(store.catalog.portName(wait.port)) to the next call.") {
            // Only the reviewed date, and only while the claim still calls then.
            guard DockWaitTerms.blocked(wait, current: current, state: store.state) == nil else { return }
            send(.advanceTime(to: wait.until))
        }
        let seconds = wait.until.elapsedSeconds - state.currentTime.elapsedSeconds
        return GameDialog("Advance to \(GameTimeText.stamp(wait.until))?", department: "Main Belt · \(region.cooperative)",
                          reading: "Wait " + GameTimeText.interval(seconds),
                          message: "Markets, events and unsigned freight deadlines will advance.",
                          width: 620, identifier: "belt.wait.prompt", actions: [confirm],
                          cancel: GameDialogCancel("Cancel", id: "belt.wait.cancel"))
            .hero { BeltWaitHero(region: region, claim: claim) }
            .emblem {
                Image(region.portrait).resizable().interpolation(.none).frame(width: 72, height: 72)
                    .clipShape(ClippedPlate(cut: 6))
                    .overlay { ClippedPlate(cut: 6).stroke(.white.opacity(0.28), lineWidth: 1) }
                    .accessibilityLabel("\(region.boss), shift boss")
            }
            .details { PlateTerms(rows: terms(store: store, claim: claim, wait: wait), identifier: "belt.wait.terms") }
    }

    static func terms(store: GameStore, claim: BeltClaim, wait: ApprovedWait) -> [PlateTerms.Row] {
        let call: PlateTerms.Row = claim.accepting
            ? .init("Next call", claim.site.name, key: "call",
                    detail: "Supply run · \(claim.site.fee.credits) + \(claim.share) ore")
            : .init("Next lease", claim.nextSite.name, key: "call", detail: "This claim closes " + GameTimeText.stamp(claim.closes))
        return [call] + DockWaitTerms.rows(wait, state: store.state, catalog: store.catalog)
    }
}

/// The cutter at rest under the claim's name.
private struct BeltWaitHero: View {
    let region: BeltRegion
    let claim: BeltClaim

    var body: some View {
        CutterVista(region: region, working: false)
            .frame(height: 118)
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("CLAIM  \(String(format: "%03lld", claim.cycle + 1))")
                        .font(.system(size: 11, weight: .bold, design: .monospaced)).tracking(1.4)
                        .foregroundStyle(PortPalette.keyLight)
                    Text(claim.site.name).font(.system(size: 20, weight: .bold, design: .rounded))
                        .foregroundStyle(PortPalette.ink)
                }
                .shadow(color: .black.opacity(0.8), radius: 2, y: 1)
                .padding(.horizontal, 20).padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(claim.site.name), Main Belt")
    }
}

struct BeltStatement: View {
    let receipt: BeltReceipt
    var body: some View {
        let run = receipt.shift
        VStack(alignment: .leading, spacing: 8) {
            AccountLine("\(receipt.vessel) · \(GameTimeText.day(run.arrival))",
                        GameTimeText.interval(run.arrival.elapsedSeconds - run.departure.elapsedSeconds))
            TripTotals(proceeds: run.proceeds, net: run.net)
            Label(run.keptOre > 0 ? "\(run.keptOre) Iron Ore kept aboard" : "Ore sold at the cutter",
                  systemImage: "shippingbox.fill")
                .font(.callout).foregroundStyle(PortPalette.keyLight)
        }
    }
}
