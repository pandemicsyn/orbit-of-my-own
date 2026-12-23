import GameContent
import GameCore
import SwiftUI

struct CaptainsKey: View {
    let compact: Bool
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 6) {
                Image(systemName: "gearshape").font(.system(size: 17, weight: .semibold))
                if !compact { Text("Captains").font(.system(size: 14, weight: .semibold)) }
            }
            .foregroundStyle(PortPalette.instrumentBlue)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.console)
        .fixedSize()
        .accessibilityLabel("Captains")
        .accessibilityHint("Start a new captain, switch saves or delete a captain.")
        .accessibilityIdentifier("captains.open")
        .help("Captains · Start, switch or delete a career")
    }
}

/// The roster shows inactive captains as of their last checkpoint. Only
/// choosing a license runs its offline clock and resolves its pinned Wire.
struct CaptainsPanel: View {
    let library: CaptainLibrary
    let close: () -> Void
    @State private var listing: CaptainFiles.Listing?
    @State private var failure: String?
    @State private var deletion: CaptainDeletion?
    @State private var refresh = 0
    @Environment(\.dynamicTypeSize) private var typeSize

    private var current: CaptainSummary? {
        guard let slot = library.current else { return nil }
        return CaptainSummary(slot: slot, state: library.store.state)
    }

    private var saveFailure: String? {
        if case .saveFailed(let detail) = library.store.persistenceNotice {
            return "Couldn’t save this captain. " + detail
        }
        return nil
    }

    var body: some View {
        GeometryReader { proxy in
            let width = min(804, max(280, proxy.size.width - (proxy.size.width < 640 ? 18 : 50)))
            let compact = width < 570 || typeSize.isAccessibilitySize
            let inset: CGFloat = compact ? 14 : 22
            VStack(spacing: 0) {
                header(compact: compact, inset: inset)
                DockRule()
                ViewThatFits(in: .vertical) {
                    roster(compact: compact, inset: inset).fixedSize(horizontal: false, vertical: true)
                    WorkPane { roster(compact: compact, inset: inset) }
                }
                if let warning = failure ?? saveFailure {
                    DockRule()
                    HStack(spacing: 12) {
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .font(.callout).foregroundStyle(PortPalette.warning)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button(saveFailure == nil ? "Refresh" : "Retry save") {
                            if saveFailure != nil { library.store.saveNow() }
                            refresh += 1
                        }
                        .buttonStyle(StationKeyStyle(expand: false))
                    }
                    .padding(.horizontal, inset).padding(.vertical, 10)
                }
            }
            .frame(width: width)
            .clipShape(ClippedPlate(cut: 14))
            .background(RegistryPlate())
            .frame(maxHeight: min(750, max(220, proxy.size.height - 28)))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .foregroundStyle(PortPalette.ink)
        .tint(PortPalette.keyLight)
        .background {
            Color.black.opacity(0.72).ignoresSafeArea().onTapGesture(perform: close)
        }
        .accessibilityAction(.escape, close)
        .gameDialog(item: $deletion) { request in
            CaptainDeletion.dialog(request, library: library,
                                   listed: listing?.captains.contains { $0.id == request.captain.id } ?? false) {
                // The save the captain read about. The library refuses it
                // if that slot now holds a different career.
                perform { try library.delete(request.captain) }
            }
        }
        .task(id: [refresh, library.rosterRevision]) {
            failure = nil
            let files = library.files, current = library.current
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try files.list(excluding: current)
                }.value
                if !Task.isCancelled { listing = result }
            } catch {
                if !Task.isCancelled { failure = "Couldn’t list saved captains. " + error.localizedDescription }
            }
        }
    }

    private func roster(compact: Bool, inset: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if compact { newCaptain }
            if let current {
                CaptainRow(captain: current, compact: compact, current: true) {
                    HStack(spacing: 6) {
                        SaveKey(store: library.store, compact: false)
                        deleteButton(current)
                    }
                }
            }
            instructions
            if let listing {
                saved(listing, compact: compact)
            } else if failure == nil {
                ProgressView().frame(maxWidth: .infinity, minHeight: 52)
            }
        }
        .padding(inset)
    }

    private func header(compact: Bool, inset: CGFloat) -> some View {
        HStack(spacing: compact ? 10 : 16) {
            RegistrySeal().frame(width: compact ? 40 : 52, height: compact ? 40 : 52)
            VStack(alignment: .leading, spacing: 2) {
                ViewThatFits {
                    InstrumentLabel("Ceres Registry  /  Local saves", tone: PortPalette.keyLight).fixedSize()
                    InstrumentLabel("Local saves", tone: PortPalette.keyLight)
                }
                Text("Captains").font(.system(size: compact ? 26 : 31, weight: .heavy).width(.condensed))
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 0)
            if !compact { newCaptain.frame(width: 184) }
            CloseKey(panel: "captains", action: close)
                .accessibilityIdentifier("captains.close")
        }
        .padding(.horizontal, inset).padding(.vertical, compact ? 10 : 14)
        .background(LinearGradient(colors: [PortPalette.selected, PortPalette.instrument],
                                   startPoint: .leading, endPoint: .trailing))
    }

    private var newCaptain: some View {
        let unsigned = library.store.needsLicense
        return Button {
            if unsigned { close() }
            else { perform { try library.newCaptain() } }
        } label: {
            Label(unsigned ? "Continue license" : "New Captain", systemImage: unsigned ? "pencil" : "person.badge.plus")
        }
        .buttonStyle(StationKeyStyle(primary: true, height: 46))
        .accessibilityIdentifier(unsigned ? "captains.continue" : "captains.new")
    }

    private var instructions: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(library.store.needsLicense
                  ? "Sign to save a new captain. Switching discards this unsigned draft."
                  : "Switching saves your progress and changes captains in every window.",
                  systemImage: "person.2")
            Label("Unpaused careers catch up when you return. Pause before switching to freeze time and orders.",
                  systemImage: "clock")
            if library.store.agentLink.access != .off {
                Label("Switching disconnects agents and clears unapproved proposals.", systemImage: "lock")
                    .foregroundStyle(PortPalette.keyLight)
            }
        }
        .font(.system(size: 14, weight: .medium))
        .foregroundStyle(PortPalette.secondaryInk)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func saved(_ listing: CaptainFiles.Listing, compact: Bool) -> some View {
        HStack(spacing: 12) {
            InstrumentLabel("Saved captains", tone: PortPalette.brass).fixedSize()
                .accessibilityAddTraits(.isHeader)
            Rectangle().fill(PortPalette.seam).frame(height: 1)
            if !compact, !listing.captains.isEmpty { InstrumentLabel("Last played").fixedSize() }
        }
        if listing.unavailable > 0 {
            Label("\(listing.unavailable) \(listing.unavailable == 1 ? "save couldn’t be read" : "saves couldn’t be read"). Files left untouched.",
                  systemImage: "exclamationmark.triangle")
                .font(.callout).foregroundStyle(PortPalette.warning)
        }
        if listing.captains.isEmpty && listing.unavailable == 0 {
            VStack(alignment: .leading, spacing: 6) {
                Text(library.store.needsLicense ? "No saved captains yet" : "No other captains yet")
                    .font(.system(size: 18, weight: .semibold))
                Text(library.store.needsLicense
                     ? "Finish your merchant license to begin at Ceres."
                     : "Choose New Captain to sign another license. Your current career will be here when you return.")
                    .font(.callout).foregroundStyle(PortPalette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(16)
            .background(PortPalette.deepSteel, in: ClippedPlate())
        }
        ForEach(listing.captains) { captain in
            CaptainRow(captain: captain, compact: compact, current: false) {
                HStack(spacing: 6) {
                    Button {
                        perform { try library.resume(captain.id) }
                    } label: {
                        Label("Switch", systemImage: "arrow.left.arrow.right")
                    }
                    .buttonStyle(StationKeyStyle())
                    .frame(maxWidth: compact ? .infinity : 108)
                    .accessibilityLabel("Switch to \(captain.license.name), \(captain.license.callsign), \(captain.license.origin.title), \(captain.location)")
                    .accessibilityIdentifier("captains.switch.\(captain.id.filename)")
                    deleteButton(captain)
                }
            }
        }
    }

    private func deleteButton(_ captain: CaptainSummary) -> some View {
        Button(role: .destructive) { deletion = CaptainDeletion(captain: captain) } label: {
            Image(systemName: "trash")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(PortPalette.warning)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.console)
        .accessibilityLabel("Delete \(captain.license.name), \(captain.license.callsign), \(captain.license.origin.title), \(captain.location)")
        .accessibilityIdentifier("captains.delete.\(captain.id.filename)")
        .help("Delete \(captain.license.callsign)…")
    }

    private func perform(_ change: () throws -> Void) {
        do { try change() }
        catch { failure = error.localizedDescription }
    }
}

/// A deletion the captain asked for, pinned to the save it was asked
/// about. Each request is its own question, even for the same captain.
struct CaptainDeletion: Equatable {
    let captain: CaptainSummary
    private let asked = UUID()

    init(captain: CaptainSummary) { self.captain = captain }

    static func == (a: Self, b: Self) -> Bool { a.asked == b.asked }

    /// Whether the captain this plate describes is still the one the
    /// registry holds in that slot: the active career for the current
    /// captain, a listed save for any other.
    @MainActor func stands(in library: CaptainLibrary, listed: Bool) -> Bool {
        if captain.isCurrent {
            return library.current == captain.id && captain.matches(library.store.state)
        }
        return library.current != captain.id && listed
    }

    /// Delete with the captain's portrait and record in view. Delete is
    /// never the Return key and never focused first; Cancel costs nothing.
    @MainActor static func dialog(_ request: Self, library: CaptainLibrary, listed: Bool,
                                  perform: @escaping @MainActor () -> Void) -> GameDialog {
        let captain = request.captain
        let license = captain.license
        let stands = request.stands(in: library, listed: listed)
        let action = captain.isCurrent ? " You’ll return to the license office." : ""
        var career = [captain.ship ?? "On foot", captain.location]
        if captain.hasOrders { career.append("Orders active") }
        let saved = captain.savedAt.map {
            Date(timeIntervalSince1970: TimeInterval($0)).formatted(date: .abbreviated, time: .shortened)
        }
        let rows: [DecisionLedger.Row] = [
            .init(label: "License", value: "\(license.callsign) · \(license.origin.title)"),
            .init(label: "Career", value: career.joined(separator: " · "),
                  detail: captain.paused ? "Paused" : nil),
            .init(label: "Date", value: GameTimeText.day(captain.time)),
            .init(label: "Wallet", value: captain.credits.credits),
            .init(label: "Saved", value: saved ?? "Playing now", id: "captains.deletion.saved"),
        ]
        return GameDialog("Delete \(license.name)?", department: "Ceres Registry · Local saves",
                          reading: license.callsign,
                          message: "This permanently deletes this captain’s ships, orders and entire universe from this device.\(action) This can’t be undone.",
                          width: 580, identifier: "captains.deletion",
                          actions: [GameDialogAction("Delete Captain", id: "captains.deletion.confirm", role: .destructive,
                                                     isEnabled: stands,
                                                     help: stands ? "Permanently delete \(license.callsign) from this device."
                                                        : "This save changed. Cancel and choose the captain again.",
                                                     perform: perform)],
                          cancel: GameDialogCancel("Cancel", id: "captains.deletion.cancel"))
            .emblem {
                CaptainPhoto(portrait: license.portrait, side: 84)
                    .overlay { Rectangle().strokeBorder(PortPalette.warning.opacity(0.7)) }
                    .accessibilityHidden(true)
            }
            .details {
                VStack(alignment: .leading, spacing: 12) {
                    if !stands {
                        DecisionWarning(text: "This save changed while you were reviewing. Nothing was deleted. Cancel and choose the captain again.",
                                        id: "captains.deletion.changed")
                    }
                    DecisionLedger(rows: rows)
                }
            }
    }
}

private struct CaptainRow<Action: View>: View {
    let captain: CaptainSummary
    let compact: Bool
    let current: Bool
    @ViewBuilder let action: () -> Action

    var body: some View {
        let layout = compact ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 14))
        let plate = ClippedPlate(cut: 7)
        layout {
            HStack(spacing: compact ? 11 : 16) {
                CaptainPhoto(portrait: captain.license.portrait, side: compact ? 66 : 92)
                    .overlay { Rectangle().strokeBorder(current ? PortPalette.brass : PortPalette.seam) }
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        InstrumentLabel(captain.license.callsign, tone: PortPalette.keyLight)
                        if current {
                            InstrumentLabel("Current", tone: PortPalette.good)
                        }
                        if captain.paused {
                            InstrumentLabel("Paused", tone: PortPalette.brass)
                        }
                    }
                    .lineLimit(1).minimumScaleFactor(0.75)
                    Text(captain.license.name)
                        .font(.system(size: compact ? 20 : 23, weight: .bold).width(.condensed))
                        .fixedSize(horizontal: false, vertical: true)
                    let voyage = [captain.ship, captain.location, captain.hasOrders ? "Orders active" : nil]
                        .compactMap { $0 }.joined(separator: "  ·  ")
                    ViewThatFits(in: .horizontal) {
                        Text("\(captain.license.origin.title)  ·  \(voyage)").fixedSize()
                        Text("\(captain.license.origin.title)\n\(voyage)")
                    }
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(PortPalette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                    Text("\(GameTimeText.day(captain.time))  ·  \(captain.credits.credits)")
                        .font(.system(size: 14, weight: .semibold, design: .monospaced))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(current ? .isSelected : [])
            VStack(spacing: 6) {
                if let seconds = captain.savedAt {
                    let date = Date(timeIntervalSince1970: TimeInterval(seconds))
                    Text(date.formatted(date: .abbreviated, time: .shortened))
                        .font(.system(size: 13)).foregroundStyle(PortPalette.secondaryInk)
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                }
                action()
            }
            .frame(maxWidth: compact ? .infinity : 158)
        }
        .padding(compact ? 11 : 14)
        .background(current ? PortPalette.selected : PortPalette.deepSteel, in: plate)
        .overlay { plate.stroke(current ? PortPalette.brass.opacity(0.65) : PortPalette.seam) }
    }
}
