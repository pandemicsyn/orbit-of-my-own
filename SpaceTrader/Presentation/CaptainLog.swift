import GameContent
import GameCore
import SwiftUI

struct CaptainOpener: Sendable {
    let show: @MainActor @Sendable (Dock?) -> Void
    @MainActor func callAsFunction(_ dock: Dock?) { show(dock) }
}

extension EnvironmentValues {
    @Entry var openCaptain = CaptainOpener { _ in }
}

/// The same license is available on the ship, on foot and in transit.
struct CaptainKey: View {
    let record: CaptainRecord?
    var dock: Dock?
    var compact = true
    @Environment(\.openCaptain) private var open

    var body: some View {
        if let record {
            Button { open(dock) } label: {
                HStack(spacing: 8) {
                    CaptainPhoto(portrait: record.license.portrait, side: compact ? 31 : 38)
                    if !compact {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(record.license.callsign)
                                .font(.system(size: 13, weight: .bold, design: .monospaced))
                                .lineLimit(1)
                                .foregroundStyle(PortPalette.ink)
                            Text(record.hasMail ? "NEW MAIL" : "CAPTAIN’S LOG")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundStyle(record.hasMail ? PortPalette.keyLight : PortPalette.secondaryInk)
                        }.padding(.trailing, 8)
                    }
                }
                .padding(2)
                .background(PortPalette.deepSteel.opacity(0.94))
                .overlay { Rectangle().stroke(record.hasMail ? PortPalette.brass : PortPalette.seam) }
                .overlay(alignment: .topTrailing) {
                    if compact && record.hasMail {
                        Circle().fill(PortPalette.keyLight).frame(width: 9, height: 9)
                            .overlay { Circle().stroke(PortPalette.deepSteel, lineWidth: 1) }
                            .offset(x: 2, y: -2)
                    }
                }
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut("k", modifiers: .command)
            .accessibilityLabel(record.hasMail ? "Captain’s log, new mail" : "Captain’s log")
            .accessibilityIdentifier("captain.log")
            .help("Captain’s log")
        }
    }
}

struct LicenseLine: View {
    let record: CaptainRecord?
    let role: String

    var body: some View {
        if let record {
            HStack(spacing: 8) {
                CaptainPhoto(portrait: record.license.portrait, side: 27)
                Text(role).font(.callout).foregroundStyle(PortPalette.secondaryInk)
                Text(record.license.name).font(.callout.weight(.semibold))
                Spacer(minLength: 0)
                InstrumentLabel(record.license.callsign, tone: PortPalette.keyLight)
            }
            .lineLimit(1).minimumScaleFactor(0.76)
            .accessibilityElement(children: .combine)
        }
    }
}

/// Frozen identifiers and dates come from the log. Live jobs are resolved
/// again using the active hull, cargo, prices and current departure options.
struct CaptainLog: View {
    @Environment(\.openWire) private var openWire
    @Environment(\.consoleSound) private var console
    let store: GameStore
    let record: CaptainRecord
    let registry: MerchantRegistry
    var dock: Dock?
    let close: () -> Void

    private var catalog: GameCatalog { store.catalog }
    private var state: GameState { store.state }
    private var license: CaptainLicense { record.license }

    var body: some View {
        GeometryReader { proxy in
            let narrow = proxy.size.width < 730
            let width = min(990, max(270, proxy.size.width - (narrow ? 16 : 42)))
            let height = min(740, max(210, proxy.size.height - (narrow ? 12 : 42)))
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    RegistrySeal().frame(width: 38, height: 38)
                    Text("Captain’s log").font(.system(size: 26, weight: .heavy).width(.condensed))
                    Spacer()
                    Button(action: close) {
                        Image(systemName: "xmark").frame(width: 35)
                    }.buttonStyle(StationKeyStyle(expand: false))
                        .keyboardShortcut(.cancelAction).accessibilityLabel("Close captain’s log")
                        .accessibilityIdentifier("captain.close")
                }
                .padding(.horizontal, 18).padding(.vertical, 9)
                .background(PortPalette.selected.opacity(0.45))
                DockRule()
                if narrow {
                    WorkPane {
                        VStack(alignment: .leading, spacing: 18) {
                            identity
                            correspondence
                            standing
                        }.padding(16)
                    }
                } else {
                    HStack(spacing: 0) {
                        WorkPane {
                            VStack(alignment: .leading, spacing: 21) {
                                identity
                                standing
                            }.padding(20)
                        }
                        .frame(width: min(384, width * 0.41))
                        Rectangle().fill(PortPalette.seam).frame(width: 1)
                        WorkPane { correspondence.padding(21) }
                            .background(PortPalette.deepSteel.opacity(0.75))
                    }
                }
            }
            .frame(width: width, height: height)
            .clipShape(ClippedPlate(cut: 14))
            .background(RegistryPlate())
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.black.opacity(0.7).ignoresSafeArea())
        .foregroundStyle(PortPalette.ink)
        .tint(PortPalette.brass)
        .onAppear { if record.hasMail { store.send(.readCaptainLog) } }
    }

    private var identity: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 15) {
                CaptainPhoto(portrait: license.portrait, side: 100)
                    .overlay { Rectangle().stroke(PortPalette.brass.opacity(0.65)) }
                VStack(alignment: .leading, spacing: 5) {
                    InstrumentLabel(license.callsign, tone: PortPalette.keyLight)
                    Text(license.name).font(.system(size: 21, weight: .bold).width(.condensed))
                        .lineLimit(2).minimumScaleFactor(0.76)
                    Text(license.origin.trade).font(.callout.weight(.medium))
                    if license.origin.trade != license.origin.title {
                        Text(license.origin.title).font(.callout).foregroundStyle(PortPalette.secondaryInk)
                    }
                }
            }
            HStack {
                Label(license.home == registry.earth ? "Earth" : catalog.portName(license.home), systemImage: "house")
                Spacer()
                Text("Issued \(GameTimeText.day(record.issued))")
            }
            .font(.system(size: 13, weight: .semibold, design: .monospaced))
            .foregroundStyle(PortPalette.secondaryInk)
            Label(license.origin.benefit, systemImage: "plus.diamond.fill")
                .font(.callout.weight(.semibold)).foregroundStyle(PortPalette.good)
            DockRule()
            HStack {
                stat("Orders", "\(state.ledger.completedJobs)")
                Spacer()
                stat("Ports", "\(record.visits.count)/\(registry.homes.count)")
                Spacer()
                stat("Ships", "\(state.player.ownedShips.count)")
            }
        }
    }

    private func stat(_ name: String, _ amount: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            InstrumentLabel(name)
            Text(amount).font(.system(size: 20, weight: .semibold, design: .monospaced))
        }
    }

    private var standing: some View {
        VStack(alignment: .leading, spacing: 8) {
            InstrumentLabel("Port standing", tone: PortPalette.keyLight)
            Text("Two signed deliveries to a port earn 5% more base pay on regular jobs bound there.")
                .font(.callout).foregroundStyle(PortPalette.secondaryInk)
            ForEach(registry.homes, id: \.self) { port in
                let count = record.jobs(at: port)
                DockRule()
                HStack(spacing: 9) {
                    WorldBadge(port: port, catalog: catalog, size: 32)
                    Text(catalog.portName(port)).font(.system(size: 15, weight: .semibold))
                    Spacer(minLength: 0)
                    Text(count >= 2 ? "Regular +5%" : count == 1 ? "Known" :
                         record.visits[port] == nil ? "Unvisited" : "Visited")
                        .foregroundStyle(count >= 2 ? PortPalette.good : PortPalette.secondaryInk)
                    Text("\(count)").font(.body.monospacedDigit().bold()).frame(minWidth: 17)
                }
                .font(.system(size: 13, weight: .medium))
            }
        }
    }

    private var correspondence: some View {
        VStack(alignment: .leading, spacing: 17) {
            if !availableCommissions.isEmpty {
                commissions
                DockRule()
            }
            InstrumentLabel("Personal channel", tone: PortPalette.keyLight)
            ForEach(record.log.reversed()) { entry in
                let note = record.message(entry.id, catalog: catalog)
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 8) {
                        if let art = sender(entry.id) {
                            Image(art).resizable().interpolation(.high).frame(width: 42, height: 42)
                                .accessibilityHidden(true)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(note.subject).font(.system(size: 17, weight: .bold))
                            Text(note.from).font(.callout.weight(.semibold)).foregroundStyle(PortPalette.instrumentBlue)
                        }
                        Spacer(minLength: 0)
                        if let window = console.window,
                           let clip = RadioLibrary.shared.message(entry.id, origin: license.origin) {
                            let playing = GameSound.shared.radio.playingID == clip.id
                            Button {
                                GameSound.shared.listen(clip.id, channel: note.from, window: window)
                            } label: {
                                Image(systemName: playing ? "stop.fill" : "waveform")
                                    .frame(width: 36, height: 36).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(PortPalette.instrumentBlue)
                            .disabled(GameSound.shared.settings.quiet || GameSound.shared.settings.muted ||
                                      GameSound.shared.settings.radio.voices == 0)
                            .help(playing ? "Stop transmission" : "Play voice message")
                            .accessibilityLabel((playing ? "Stop message from " : "Play message from ") + note.from)
                            .accessibilityIdentifier("captain.audio." + entry.id.rawValue)
                        }
                        Text(GameTimeText.day(entry.at)).font(.caption.monospacedDigit())
                            .foregroundStyle(PortPalette.secondaryInk)
                    }
                    Text(note.text).font(.system(size: 15)).lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                    if let brief = store.projects.first(where: { $0.latest?.id == entry.id }) {
                        Button {
                            close()
                            openWire.project(brief.site, dock: dock)
                        } label: {
                            Label("View " + brief.site.name, systemImage: "building.2.crop.circle")
                        }
                        .buttonStyle(StationKeyStyle())
                        .accessibilityIdentifier("captain.project")
                    }
                    if entry.id == .licensed {
                        Image(license.origin.keepsake.rawValue)
                            .resizable().interpolation(.high).scaledToFit()
                            .clipShape(ClippedPlate(cut: 9))
                            .overlay { ClippedPlate(cut: 9).stroke(PortPalette.brass.opacity(0.42)) }
                            .padding(.top, 5)
                            .accessibilityHidden(true)
                    }
                    if entry.id == registry.postcardPrompt && !record.received(.postcard) {
                        Button { store.send(.sendPostcard); store.send(.readCaptainLog) } label: {
                            Label("Send postcard to Tamsin", systemImage: "paperplane.fill")
                        }
                        .buttonStyle(StationKeyStyle(primary: true))
                        .accessibilityIdentifier("captain.postcard")
                    }
                }
                DockRule()
            }
            InstrumentLabel(license.origin.title)
            Text(license.origin.story).font(.callout).foregroundStyle(PortPalette.secondaryInk)
        }
    }

    private func sender(_ moment: CaptainMoment) -> String? {
        guard let port = registry.milestone(moment)?.authorityAt else { return nil }
        return catalog.stations[port]?.visualIdentity.authorityPortraitAssetName
    }

    private var availableCommissions: [CommissionDefinition] {
        registry.commissions.filter { $0.available(to: record) }
    }

    private var commissions: some View {
        let jobs = state.board.offers.contains { $0.commission != nil }
            ? dock?.desk.jobs.filter { $0.offer.commission != nil } ?? [] : []
        return VStack(alignment: .leading, spacing: 11) {
            InstrumentLabel("Private commissions", tone: PortPalette.keyLight)
            ForEach(availableCommissions) { jobDefinition in
                let task = jobDefinition.id
                let candidates = jobs.filter { $0.offer.commission == task }
                if let signed = state.activeJourney?.manifest.contract, signed.commission == task {
                    Label("\(signed.lane.name) · En route to \(catalog.portName(signed.destination))",
                          systemImage: "shippingbox.fill")
                        .font(.callout.bold()).foregroundStyle(PortPalette.good)
                } else if let dock, !candidates.isEmpty {
                    ForEach(candidates) { job in
                        Button {
                            close()
                            dock.reviewJob(job.offer)
                        } label: {
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(job.offer.lane.name).font(.callout.bold())
                                    Text("\(job.offer.quantity) × \(catalog.good(job.offer.commodity)) to \(catalog.portName(job.offer.destination))")
                                        .font(.callout).foregroundStyle(PortPalette.ink)
                                    Text("Sign by \(GameTimeText.stamp(job.offer.acceptUntil))")
                                        .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                                }
                                Spacer(minLength: 6)
                                Text(job.offer.lane.payment.credits).font(.callout.monospacedDigit().bold())
                                Image(systemName: "chevron.right")
                            }.padding(7)
                        }
                        .buttonStyle(StationKeyStyle())
                        .accessibilityIdentifier("captain.review.\(job.offer.id)")
                    }
                }
                if state.activeJourney?.manifest.contract?.commission != task {
                    Text(instructions(jobDefinition, offered: !candidates.isEmpty))
                        .font(.callout).foregroundStyle(PortPalette.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func instructions(_ job: CommissionDefinition, offered: Bool) -> String {
        let remaining = job.limit > 1 ? "\(job.limit - record.completed(job.id)) of \(job.limit) loads left. " : ""
        if offered { return remaining + "Select a load to review its terms." }
        let ports = Set(job.lanes.map(\.origin))
        let whereTo = ports.count == 1 ? "Jobs at \(catalog.portName(job.lanes[0].origin))" : "the local Jobs board"
        return "\(remaining)\(job.sender) · Check \(whereTo) with a ship. Offers depend on stock and a reachable deadline."
    }
}
