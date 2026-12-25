import GameCore
import SwiftUI

/// Every notice for a return in one place: a save or load warning first,
/// then the standing report, then the absence's other news, each on its own
/// plate so dismissing one never hides another unseen. `single` shows only
/// the first of them, for the berth's overlay; the next takes its place
/// when it is dismissed. `condensed` draws the report as one row.
struct ReturnNotices: View {
    let store: GameStore
    var condensed = false
    var single = false

    var body: some View {
        let notice = store.persistenceNotice
        let news: StorePersistenceNotice? = if case .offlineProgress? = notice { notice } else { nil }
        let warning = news == nil ? notice : nil
        let wake = store.standingWake
        VStack(spacing: 6) {
            if let warning {
                PersistenceNotice(notice: warning, dismiss: store.dismissPersistenceNotice)
            }
            if let wake, !single || warning == nil {
                StandingWakePlate(store: store, wake: wake, condensed: condensed)
            }
            if let news, !single || (warning == nil && wake == nil) {
                PersistenceNotice(notice: news, dismiss: store.dismissPersistenceNotice)
            }
        }
    }
}

@MainActor private enum WakeAnnouncements {
    static var said: Set<UUID> = []
}

/// The report on return for a standing line: how long, what it flew,
/// what it netted and what cash moved by, and where it stands, on the same
/// plate, glyphs and keys as the rest of the console. Orders keeps every
/// detail; this is the headline.
///
/// The plate fits the width it is offered and never asks for more: a row
/// with its badge and labelled Orders key when there is room, its keys
/// stacked at the side on a narrow column such as the flight telemetry, and
/// one row when the caller asks for it or the column is narrower still.
struct StandingWakePlate: View {
    let store: GameStore
    let wake: StandingWake
    var condensed = false
    @Environment(\.openOrders) private var openOrders
    @Environment(\.colorSchemeContrast) private var contrast
    /// The width the plate was offered, measured on the plate itself. It
    /// starts at the one-row form, the narrowest, so a first pass never
    /// widens its column.
    @State private var width: CGFloat = 0

    enum Form: Equatable { case row, stacked, condensed }

    /// The row needs its badge, two keys and room for the figures; the
    /// stacked form, its key column and the figures under short labels.
    static func form(width: CGFloat, condensed: Bool) -> Form {
        if condensed || width < 240 { return .condensed }
        return width >= 470 ? .row : .stacked
    }

    private var form: Form { Self.form(width: width, condensed: condensed) }
    private var catalog: GameCatalog { store.catalog }

    /// The stance holds until the line writes a later entry in play; after
    /// that the live status in the console bar is the line's.
    private var stance: StandingWake.Stance? {
        guard store.state.orders.entries.first(where: { $0.kind != .price })?.id == wake.entry else { return nil }
        // Looks write no entry: once the next look is due, the wait's date
        // is the console's to tell.
        if case .waiting(_, _, let next, _)? = wake.stance, next <= store.state.currentTime { return nil }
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

    private var away: String {
        StandingWakeText.elapsed(wake.seconds) + (wake.capped ? " (offline limit)" : "")
    }

    private var shipName: String? { store.state.player.ownedShips[wake.ship]?.displayName }

    /// Longest first; a narrow plate takes the first that fits.
    private var headings: [String] {
        let standing = "Standing \(wake.arrived)/\(wake.terms.trips)"
        var all = ["While away · \(away) · \(standing)", "Away \(away) · \(wake.arrived)/\(wake.terms.trips)"]
        if let shipName { all.insert(all[0] + " · " + shipName, at: 0) }
        return all
    }

    /// A flight still out at the return: its spend is in cash, not net.
    private var inFlight: Bool {
        if case .flying? = wake.stance { return true }
        return false
    }

    /// What it flew, and the flight still out, whose outcome is unknown.
    private func flown(detailed: Bool) -> String {
        let text = StandingWakeText.landings(wake, detailed: detailed) ?? "No landings while away"
        return inFlight ? text + " · 1 in flight" : text
    }

    private var stanceText: String? { stance.map { StandingWakeText.stance($0, catalog: catalog) } }
    private var shortStanceText: String? { stance.map { StandingWakeText.shortStance($0, catalog: catalog) } }
    private var missText: String? { wake.missed.map { StandingWakeText.missed($0, catalog: catalog) } }
    private var shortMissText: String? { wake.missed.map { StandingWakeText.shortMissed($0, catalog: catalog) } }

    var body: some View {
        let plate = ClippedPlate()
        let form = form
        HStack(alignment: form == .stacked ? .top : .center, spacing: form == .condensed ? 8 : 11) {
            switch form {
            case .condensed:
                // The tone bar carries the state when the row is too narrow for both.
                if width >= 240 {
                    Image(systemName: glyph).foregroundStyle(tone).font(.system(size: 15, weight: .semibold))
                        .frame(width: 22).accessibilityHidden(true)
                }
                ViewThatFits(in: .horizontal) {
                    ForEach(Array(summaries.enumerated()), id: \.offset) { Text($0.element).lineLimit(1) }
                }
                .font(.system(size: 13, weight: .medium)).foregroundStyle(PortPalette.ink)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(Text(details))
                .accessibilityLabel(spoken)
                .accessibilityHint(Text(breakdown))
                .accessibilityIdentifier("wake.summary")
                ordersKey(labelled: false)
                dismissKey
            case .row:
                badge
                lines.frame(maxWidth: .infinity, alignment: .leading)
                ordersKey(labelled: true)
                dismissKey
            case .stacked:
                lines.frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: 0) {
                    dismissKey
                    // Orders before Dismiss for VoiceOver, as in the other forms.
                    ordersKey(labelled: false).accessibilitySortPriority(1)
                }
                .accessibilityElement(children: .contain)
                .padding(.trailing, 4)
            }
        }
        .padding(.leading, form == .condensed ? 10 : form == .stacked ? 11 : 8)
        .padding(.vertical, form == .condensed ? 0 : form == .stacked ? 4 : 6)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .background(PortPalette.instrument, in: plate)
        .overlay(alignment: .leading) {
            Rectangle().fill(tone).frame(width: 3).padding(.vertical, 6).accessibilityHidden(true)
        }
        .overlay { plate.stroke(tone.opacity(contrast == .increased ? 0.9 : 0.45), lineWidth: contrast == .increased ? 2 : 1) }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("wake.report")
        .task(id: wake.id) {
            // Once per report, not again on each screen that shows it.
            guard WakeAnnouncements.said.insert(wake.id).inserted else { return }
            AccessibilityNotification.Announcement("Report on return. " + spoken).post()
        }
    }

    /// Heading, work, both figures, then where it stands: each one line,
    /// shortening before it truncates, so the plate keeps its height.
    private var lines: some View {
        // A narrow column gives the stance a second line beside its keys,
        // or, when the line also waited while away, keeps it to one and
        // leaves the wait to help and VoiceOver, so the plate stays short.
        let stacked = form == .stacked
        let showsMiss = !stacked || shortMissText == nil || stance == nil
        let stanceLines = stacked && shortMissText == nil ? 2 : 1
        return VStack(alignment: .leading, spacing: 3) {
            ViewThatFits(in: .horizontal) {
                ForEach(headings, id: \.self) { InstrumentLabel($0, tone: PortPalette.secondaryInk).lineLimit(1) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            ViewThatFits(in: .horizontal) {
                Text(flown(detailed: true)).lineLimit(1)
                Text(flown(detailed: false)).lineLimit(1).truncationMode(.tail)
            }
            .font(.system(size: 13, weight: .medium)).foregroundStyle(PortPalette.ink)
            .frame(maxWidth: .infinity, alignment: .leading)
            figures
            if let text = shortStanceText ?? shortMissText {
                Label { Text(text) } icon: { Image(systemName: glyph).foregroundStyle(tone) }
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(PortPalette.ink)
                    .lineLimit(stanceLines).truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if stance != nil, showsMiss, let extra = shortMissText {
                Text(extra).font(.system(size: 12)).foregroundStyle(PortPalette.secondaryInk)
                    .lineLimit(1).truncationMode(.tail)
            }
        }
        .help(Text(details))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
        .accessibilityHint(Text(breakdown))
        .accessibilityIdentifier("wake.summary")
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

    /// Net after service and cash, always both when the line has both: the
    /// labels shorten, then the two stack, but neither is dropped and cash
    /// is never called net.
    private var figures: some View {
        let long = StandingWakeText.money(wake.figures)
        let short = StandingWakeText.shortMoney(wake.figures)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) { figureItems(long) }
            HStack(spacing: 12) { figureItems(short) }
            // Last, one figure a line, shrinking rather than widening the plate.
            VStack(alignment: .leading, spacing: 3) { figureItems(short, fixed: false) }
        }
        .font(.system(size: 13, weight: .medium))
    }

    @ViewBuilder
    private func figureItems(_ money: [(label: String, value: Int)], fixed: Bool = true) -> some View {
        ForEach(money, id: \.label) { line in
            HStack(spacing: 4) {
                Text(line.label).foregroundStyle(PortPalette.secondaryInk)
                Text(line.value.netText).font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundStyle(line.value.netColor)
            }
            .lineLimit(1).minimumScaleFactor(fixed ? 1 : 0.75)
            .fixedSize(horizontal: fixed, vertical: true)
        }
    }

    private func ordersKey(labelled: Bool) -> some View {
        Button {
            openOrders(.report)
            store.dismissStandingWake()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "list.bullet.clipboard.fill")
                if labelled { Text("Orders") }
                Image(systemName: "chevron.right").font(.caption.bold())
            }
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(PortPalette.keyLight)
            .padding(.horizontal, 9)
            .frame(minHeight: 32)
            .background(PortPalette.keyBase, in: ClippedPlate(cut: 5))
            .overlay { ClippedPlate(cut: 5).stroke(PortPalette.emptyMeter) }
            .frame(minHeight: 44).contentShape(Rectangle())
            .fixedSize()
        }
        .buttonStyle(.console)
        .accessibilityLabel("Open Orders")
        .accessibilityIdentifier("wake.orders")
        .consoleHelp("Open the Orders log for every flight, payment and stop, and set this report aside.")
    }

    private var dismissKey: some View {
        Button { store.dismissStandingWake() } label: {
            Image(systemName: "xmark").font(.system(size: 13, weight: .bold))
                .foregroundStyle(PortPalette.secondaryInk)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.console)
        .accessibilityLabel("Dismiss the report")
        .accessibilityIdentifier("wake.dismiss")
        .consoleHelp("Dismiss this report. Orders keeps the log and the totals; other news stays.")
    }

    /// One line for a one-row plate, longest first: what it flew, its
    /// first figure under its own label, where it stands; a narrow row
    /// keeps the figure before the rest.
    private var summaries: [String] {
        let figure = StandingWakeText.shortMoney(wake.figures).first.map { "\($0.label) \($0.value.netText)" }
        let work = flown(detailed: false)
        var full = ["While away " + StandingWakeText.elapsed(wake.seconds), work]
        if let figure { full.append(figure.lowercased()) }
        if let text = shortStanceText ?? shortMissText { full.append(text) }
        let brief = [work] + [figure].compactMap { $0 }
        let placed = brief + [shortStanceText ?? shortMissText].compactMap { $0 }
        return [full.joined(separator: " · "), placed.joined(separator: " · "), brief.joined(separator: " · "), figure ?? work]
    }

    /// Everything the plate shortens, in full, for VoiceOver.
    private var spoken: String {
        var parts = ["While away \(away)", "Standing \(wake.arrived) of \(wake.terms.trips)"]
        if let shipName { parts.append(shipName) }
        parts.append(flown(detailed: true))
        parts += StandingWakeText.money(wake.figures).map { "\($0.label) \($0.value.netText)" }
        if let stanceText { parts.append(stanceText) }
        if let missText { parts.append(missText) }
        return parts.joined(separator: ". ")
    }

    /// How cash differs from net, for help and as VoiceOver's hint; the
    /// label already speaks the long stance.
    private var breakdown: String { StandingWakeText.breakdown(wake.figures, inFlight: inFlight) }

    /// The long forms with their numbers, and how cash differs from net.
    private var details: String {
        ([stanceText, missText].compactMap { $0 } + [breakdown]).joined(separator: "\n")
    }
}
