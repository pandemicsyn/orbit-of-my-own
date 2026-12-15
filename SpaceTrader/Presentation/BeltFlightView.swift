import GameCore
import GameContent
import SwiftUI

struct BeltFlightView: View {
    let store: GameStore
    let region: BeltRegion
    let run: BeltShift
    private var state: GameState { store.state }
    private var phase: BeltShift.Phase { run.phase(at: state.currentTime) }
    private var finish: ShipFinish? {
        guard let vessel = state.player.boardedShip, let model = store.catalog.hulls[vessel.hull] else { return nil }
        return ShipFinish(model, ship: vessel, map: true)
    }

    var body: some View {
        GeometryReader { proxy in
            let wide = proxy.size.width >= 884
            VStack(spacing: 0) {
                HStack {
                    TravelRadio(state: state, name: state.player.boardedShip?.displayName.uppercased() ?? run.name,
                                symbol: "circle.hexagongrid")
                    Spacer()
                    CaptainKey(record: state.captain)
                    WireButton(state: state, small: true)
                }
                .font(.system(.caption, design: .monospaced, weight: .bold))
                .padding(.horizontal, 16).frame(minHeight: 42)
                DockRule()
                if wide {
                    HStack(spacing: 0) {
                        window(height: max(190, proxy.size.height - 226))
                        ScrollView { instruments }.frame(width: min(458, proxy.size.width * 0.41))
                    }
                } else {
                    ScrollView {
                        VStack(spacing: 0) {
                            window(height: min(350, proxy.size.width * 0.5))
                            instruments
                        }
                    }
                }
            }
        }
        .foregroundStyle(PortPalette.ink)
        .background(PortPalette.deepSteel)
    }

    private func window(height: CGFloat) -> some View {
        VStack(spacing: 0) {
            CutterVista(region: region, working: !state.isPaused, fast: phase == .loading)
                .frame(height: height)
                .overlay(alignment: .bottomLeading) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("CERES   /   LOCAL SUPPLY")
                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                            .tracking(1).foregroundStyle(PortPalette.keyLight)
                        Text(run.name).font(.system(size: 32, weight: .bold, design: .rounded))
                    }
                    .padding(20).frame(maxWidth: .infinity, alignment: .leading)
                    .background(LinearGradient(colors: [.clear, .black.opacity(0.9)], startPoint: .top, endPoint: .bottom))
                }
            DockRule()
            BeltChart(region: region, name: run.name, run: run, clock: store.mapClock, finish: finish)
                .frame(maxWidth: .infinity, minHeight: 140, maxHeight: .infinity)
        }
    }

    private var instruments: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text(phase.rawValue).font(.title.bold())
                Spacer(minLength: 0)
                if let vessel = state.player.boardedShip, let hull = store.catalog.hulls[vessel.hull] {
                    ShipPlansButton(hull: hull, ship: vessel, catalog: store.catalog, compact: true)
                }
            }
            TimelineView(.animation(minimumInterval: 1.0 / 15, paused: !store.isClockRunning)) { _ in
                let remaining = max(0, Double(run.arrival.elapsedSeconds) - store.mapClock.current)
                let length = Double(run.arrival.elapsedSeconds - run.departure.elapsedSeconds)
                VStack(spacing: 10) {
                    ProgressView(value: max(0, 1 - remaining / length)).tint(PortPalette.brass)
                    AccountLine("To Ceres", GameTimeText.interval(Int64(ceil(remaining))))
                }
            }
            AccountLine("Return", GameTimeText.stamp(run.arrival), color: PortPalette.instrumentBlue)
            HStack(spacing: 13) {
                Image(region.portrait).resizable().interpolation(.none).frame(width: 62, height: 62)
                    .clipShape(ClippedPlate(cut: 6))
                VStack(alignment: .leading, spacing: 5) {
                    Text(region.boss).font(.callout.bold()).foregroundStyle(PortPalette.keyLight)
                    Text(call).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            }
            DockRule()
            logLine(.outbound, run.departure, "1 Food · 1 Machinery")
            logLine(.loading, run.handoff, "Supplies handed over")
            logLine(.returning, run.loaded, run.keptOre > 0 ? "\(run.keptOre) Iron Ore loaded" : "Local buyer collects ore")
            DockRule()
            AccountLine("Pay at Ceres", run.proceeds.credits, color: PortPalette.good)
            AccountLine("Home burn reserved", "\(run.homeFuel) fuel")
            AccountLine("Fuel after docking", "\(run.fuelRemaining)")
            if state.isPaused {
                Button("Resume shift") { store.send(.setPaused(false)) }
                    .buttonStyle(StationKeyStyle(primary: true))
            } else {
                TravelSpeed(store: store)
            }
        }.padding(20)
    }

    private var call: String {
        switch phase {
        case .outbound: "Come in over the ridge. I’ll light the boom when you’re close."
        case .loading: "The drive’s in and the crew’s eating. We’re weighing your share."
        case .returning: run.keptOre > 0 ? "Cages sealed. Ask the foundries on Mars before you sell." :
            "The lighter took all of it. The credits will be waiting at One."
        }
    }

    private func logLine(_ item: BeltShift.Phase, _ time: GameTime, _ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: phase == item ? "arrowtriangle.right.fill" :
                    (time < state.currentTime ? "checkmark.circle.fill" : "circle"))
                .font(.caption)
            Text(text).font(.callout.weight(.medium))
            Spacer()
            Text(GameTimeText.day(time)).font(.callout.monospacedDigit())
        }.foregroundStyle(phase == item ? PortPalette.keyLight : PortPalette.secondaryInk)
    }
}
