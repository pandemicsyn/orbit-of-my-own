import GameCore
import SwiftUI

/// Every notice for a return in one place: the standing report, with the
/// absence's other news on its plate, and any save or load warning on its
/// own. `condensed` leaves room for one row, so a warning takes it first.
struct ReturnNotices: View {
    let store: GameStore
    var condensed = false

    var body: some View {
        let notice = store.persistenceNotice
        let warning = notice.flatMap { notice -> StorePersistenceNotice? in
            if case .offlineProgress = notice { return nil }
            return notice
        }
        VStack(spacing: 6) {
            if let wake = store.standingWake, !(condensed && warning != nil) {
                StandingWakePlate(store: store, wake: wake, news: news(notice), condensed: condensed)
            }
            if let shown = store.standingWake == nil ? notice : warning {
                PersistenceNotice(notice: shown, dismiss: store.dismissPersistenceNotice)
            }
        }
    }

    /// The absence's other news, shown under the report instead of a second
    /// banner.
    private func news(_ notice: StorePersistenceNotice?) -> String? {
        if case .offlineProgress(_, _, let recap)? = notice { return recap }
        return nil
    }
}

@MainActor private enum WakeAnnouncements {
    static var said: Set<UUID> = []
}

/// The report on return for a standing line: how long, what it flew and
/// earned, and where it stands, on the same plate, glyphs and keys as the
/// rest of the console. Orders keeps every detail; this is the headline.
struct StandingWakePlate: View {
    let store: GameStore
    let wake: StandingWake
    var news: String?
    var condensed = false
    @Environment(\.openOrders) private var openOrders
    @Environment(\.colorSchemeContrast) private var contrast

    private var catalog: GameCatalog { store.catalog }

    /// The stance holds until the line writes a later entry in play; after
    /// that the live status in the console bar is the line's.
    private var stance: StandingWake.Stance? {
        guard store.state.orders.entries.first(where: { $0.kind != .price })?.id == wake.entry else { return nil }
        return wake.stance
    }

    private var tone: Color {
        switch stance {
        case .ended(let entry, _)?: entry.kind == .stopped ? PortPalette.warning : PortPalette.good
        case .waiting?: PortPalette.keyLight
        case .flying?, .ready?: PortPalette.good
        case nil: PortPalette.instrumentBlue
        }
    }

    private var glyph: String {
        switch stance {
        case .ended(let entry, _)?: entry.kind == .stopped ? "exclamationmark.triangle.fill" : "checkmark.seal.fill"
        case .waiting?: "hourglass"
        case .flying?: "arrow.up.right"
        case .ready?, nil: "point.topleft.down.to.point.bottomright.curvepath"
        }
    }

    /// The port the line is at, or bound for, for its badge.
    private var port: StationID? {
        switch stance {
        case .flying(_, let to, _)?: to
        case .waiting(let at, _, _, _)?, .ready(let at)?: at
        case .ended(_, let at)?: at
        case nil: nil
        }
    }

    private var heading: String {
        var parts = ["While away · " + StandingWakeText.elapsed(wake.seconds) + (wake.capped ? " (offline limit)" : "")]
        parts.append("Standing \(wake.arrived)/\(wake.terms.trips)")
        if let ship = store.state.player.ownedShips[wake.ship] { parts.append(ship.displayName) }
        return parts.joined(separator: " · ")
    }

    private var flown: String {
        StandingWakeText.landings(wake, detailed: !condensed) ?? "No landings while away"
    }

    private var stanceText: String? { stance.map { StandingWakeText.stance($0, catalog: catalog) } }
    private var missText: String? { wake.missed.map { StandingWakeText.missed($0, catalog: catalog) } }

    var body: some View {
        let plate = ClippedPlate()
        HStack(spacing: condensed ? 8 : 11) {
            if condensed {
                Image(systemName: glyph).foregroundStyle(tone).font(.system(size: 15, weight: .semibold))
                    .frame(width: 22).accessibilityHidden(true)
                Text(summary).font(.system(size: 13, weight: .medium)).foregroundStyle(PortPalette.ink)
                    .lineLimit(1).truncationMode(.tail).minimumScaleFactor(0.85)
                    .consoleHelp(summary)
            } else {
                badge
                VStack(alignment: .leading, spacing: 3) {
                    InstrumentLabel(heading, tone: PortPalette.secondaryInk).lineLimit(1).minimumScaleFactor(0.8)
                    figures
                    if let text = stanceText ?? missText {
                        Label { Text(text) } icon: { Image(systemName: glyph).foregroundStyle(tone) }
                            .font(.system(size: 13, weight: .medium)).foregroundStyle(PortPalette.ink)
                            .lineLimit(1).truncationMode(.tail)
                            .consoleHelp(text)
                    }
                    if let extra = stanceText == nil ? news : missText ?? news {
                        Text(extra).font(.system(size: 12)).foregroundStyle(PortPalette.secondaryInk)
                            .lineLimit(1).truncationMode(.tail)
                            .consoleHelp(extra)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            Spacer(minLength: 0)
            ordersKey
            Button { store.dismissStandingWake() } label: {
                Image(systemName: "xmark").font(.system(size: 13, weight: .bold))
                    .foregroundStyle(PortPalette.secondaryInk)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.console)
            .accessibilityLabel("Dismiss the report")
            .accessibilityIdentifier("wake.dismiss")
            .consoleHelp("Dismiss this report. Orders keeps the log and the totals.")
        }
        .padding(.leading, condensed ? 10 : 8)
        .padding(.vertical, condensed ? 0 : 6)
        .frame(minHeight: 44)
        .background(PortPalette.instrument, in: plate)
        .overlay(alignment: .leading) {
            Rectangle().fill(tone).frame(width: 3).padding(.vertical, 6).accessibilityHidden(true)
        }
        .overlay { plate.stroke(tone.opacity(contrast == .increased ? 0.9 : 0.45), lineWidth: contrast == .increased ? 2 : 1) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("wake.report")
        .task(id: wake.id) {
            // Once per report, not again on each screen that shows it.
            guard WakeAnnouncements.said.insert(wake.id).inserted else { return }
            AccessibilityNotification.Announcement("Report on return. " + summary).post()
        }
    }

    private var badge: some View {
        let art = port.flatMap { catalog.stations[$0]?.visualIdentity.mapIconAssetName }
        return ZStack {
            ClippedPlate(cut: 5).fill(PortPalette.deepSteel)
            if let art {
                Image(art).resizable().interpolation(.none).scaledToFit().padding(3)
            } else {
                Image(systemName: "list.bullet.clipboard.fill").font(.system(size: 17)).foregroundStyle(PortPalette.keyLight)
            }
        }
        .frame(width: 40, height: 40)
        .overlay(alignment: .bottomTrailing) {
            Image(systemName: glyph).font(.system(size: 10, weight: .bold)).foregroundStyle(PortPalette.actionInk)
                .frame(width: 17, height: 17).background(tone, in: ClippedPlate(cut: 3))
                .offset(x: 3, y: 3)
        }
        .overlay { ClippedPlate(cut: 5).stroke(PortPalette.seam) }
        .accessibilityHidden(true)
    }

    private var figures: some View {
        HStack(spacing: 10) {
            Text(flown).foregroundStyle(PortPalette.ink).lineLimit(1).truncationMode(.tail)
                .layoutPriority(0)
            Spacer(minLength: 4)
            ForEach(StandingWakeText.money(wake.figures), id: \.label) { line in
                HStack(spacing: 4) {
                    Text(line.label).foregroundStyle(PortPalette.secondaryInk)
                    Text(line.value.netText).font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .foregroundStyle(line.value.netColor)
                }
                .fixedSize().layoutPriority(1)
            }
        }
        .font(.system(size: 13, weight: .medium))
        .consoleHelp(StandingWakeText.breakdown(wake.figures))
    }

    private var ordersKey: some View {
        Button {
            openOrders(.desk)
            store.dismissStandingWake(keepingNews: true)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "list.bullet.clipboard.fill")
                if !condensed { Text("Orders") }
                Image(systemName: "chevron.right").font(.caption.bold())
            }
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(PortPalette.keyLight)
            .padding(.horizontal, 9)
            .frame(minHeight: 32)
            .background(PortPalette.keyBase, in: ClippedPlate(cut: 5))
            .overlay { ClippedPlate(cut: 5).stroke(PortPalette.emptyMeter) }
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.console)
        .accessibilityLabel("Open Orders")
        .accessibilityIdentifier("wake.orders")
        .consoleHelp("Open Orders for every flight, payment and stop. · ⌘O")
    }

    /// One line for a folded berth and VoiceOver: what it flew, what it
    /// netted, where it stands.
    private var summary: String {
        var parts = ["While away " + StandingWakeText.elapsed(wake.seconds), flown]
        if wake.figures.hasNet { parts.append("net \(wake.figures.net.netText)") }
        else if wake.figures.cash != 0 { parts.append("cash \(wake.figures.cash.netText)") }
        if let text = stanceText ?? missText { parts.append(text) }
        return parts.joined(separator: " · ")
    }
}
