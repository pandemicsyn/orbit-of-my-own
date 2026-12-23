import GameCore
import GameContent
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

extension GameCatalog {
    func wireImage(_ kind: WorldEventKind, source: StoryReference?) -> Image {
        if let data = illustration(for: source),
           let image = CGImageSourceCreateWithData(data as CFData, nil),
           let frame = CGImageSourceCreateImageAtIndex(image, 0, nil) {
            return Image(decorative: frame, scale: 1)
        }
        return Image(kind.art)
    }
}

/// The picker grants access only for this read. Keep the exact bytes reviewed
/// by the player, so replacing a file between preview and install has no effect.
private struct PackReview {
    let data: Data
    let pin: ContentPin
    let stories: [WorldStory]
    let candidate: GameCatalog
    let previous: Int?

    init(_ url: URL, catalog: GameCatalog, now: GameTime) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let attributes = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard attributes.isRegularFile == true, let size = attributes.fileSize, size <= ContentPin.maximumBytes else {
            throw ContentError("File", "Choose a JSON file up to 1 MiB.")
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try self.init(data: handle.read(upToCount: ContentPin.maximumBytes + 1) ?? Data(), catalog: catalog, now: now)
    }

    init(data: Data, catalog: GameCatalog, now: GameTime) throws {
        self.data = data
        let candidate = try catalog.installingContent(data, at: now)
        self.candidate = candidate
        guard let pin = candidate.currentPacks.first(where: { !catalog.currentPacks.contains($0) }) else {
            throw ContentError("Pack", "Already installed.")
        }
        self.pin = pin
        previous = catalog.currentPacks.first(where: { $0.id == pin.id })?.revision
        stories = candidate.stories.filter { $0.source?.namespace == pin.id }
    }
}

/// The Wire's back office: story packs, surprises and agent access for this
/// career. It opens as a workspace over the dimmed game and closes through
/// `gameDismiss`; its decisions stack above it, and Escape steps back one
/// level at a time: out of a pack review first, then out of the library.
struct WireLibrary: View {
    enum Page: String, Hashable, CaseIterable {
        case packs, commissions, agents

        var title: String {
            switch self {
            case .packs: "Story packs"
            case .commissions: "Surprises"
            case .agents: "Agents"
            }
        }

        var symbol: String {
            switch self {
            case .packs: "books.vertical"
            case .commissions: "envelope.badge"
            case .agents: "dot.radiowaves.left.and.right"
            }
        }
    }

    let store: GameStore
    var readCampaign: ((String) -> Void)?
    var readProduction: ((String) -> Void)?
    var readWorks: ((String) -> Void)?
    @Environment(\.gameDismiss) private var dismiss
    @Environment(\.isEnabled) private var enabled
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var picking = false
    @State private var review: PackReview?
    @State private var failure: String?
    @State private var receipt: String?
    @State private var page: Page

    init(store: GameStore, page: Page = .packs, readCampaign: ((String) -> Void)? = nil,
         readProduction: ((String) -> Void)? = nil, readWorks: ((String) -> Void)? = nil) {
        self.store = store
        self.readCampaign = readCampaign
        self.readProduction = readProduction
        self.readWorks = readWorks
        _page = State(initialValue: page)
    }

    var body: some View {
        GeometryReader { proxy in
            let wide = proxy.size.width >= 1_020 && !textSize.isAccessibilitySize
            let short = proxy.size.height < 560
            VStack(spacing: 0) {
                masthead(wide: wide, short: short)
                if !wide && review == nil {
                    pages.padding(.horizontal, 14).padding(.vertical, 6)
                        .background(PortPalette.instrument)
                    DockRule()
                }
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        ScrollView {
                            column
                                .frame(maxWidth: 760, alignment: .leading)
                                .padding(.horizontal, wide ? 32 : 18).padding(.vertical, short ? 14 : 24)
                                .frame(maxWidth: .infinity)
                        }
                        .scrollBounceBehavior(.basedOnSize)
                        .id(review == nil ? page.rawValue : "review")
                        if review != nil || page == .packs {
                            DockRule()
                            actions
                                .frame(maxWidth: 760)
                                .padding(.horizontal, wide ? 32 : 18).padding(.vertical, short ? 10 : 14)
                                .frame(maxWidth: .infinity)
                                .background(PortPalette.instrument)
                        }
                    }
                    if wide {
                        Rectangle().fill(PortPalette.seam).frame(width: 1)
                        board.frame(width: 290)
                    }
                }
            }
        }
        .foregroundStyle(PortPalette.ink).tint(PortPalette.brass)
        .background(PortPalette.deepSteel)
        // While a pack is under review, Escape returns to the page it came from.
        .gameWorkspaceClaimsEscape(review != nil)
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) { if review != nil { closeReview() } else { dismiss() } }
        .onChange(of: page) { receipt = nil; failure = nil }
        // A Mac system service: the open panel stays native.
        .fileImporter(isPresented: $picking, allowedContentTypes: [.json]) { selection in
            receipt = nil
            failure = nil
            do { review = try PackReview(selection.get(), catalog: store.catalog, now: store.state.currentTime) }
            catch { failure = error.localizedDescription }
        }
    }

    // MARK: Desk

    private func masthead(wide: Bool, short: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: short ? 8 : 12) {
                Image(systemName: "books.vertical.fill")
                    .font(.system(size: wide && !short ? 23 : 19, weight: .bold))
                    .foregroundStyle(PortPalette.brass)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    if !short { InstrumentLabel("System Wire", tone: PortPalette.keyLight) }
                    Text("WIRE LIBRARY").tracking(1)
                        .font(.system(size: wide && !short ? 23 : 19, weight: .heavy).width(.condensed))
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityLabel("Wire library")
                }
                .fixedSize()
                Spacer(minLength: 8)
                if let review {
                    InstrumentLabel(review.previous == nil ? "Reviewing a new pack" : "Reviewing an update", tone: PortPalette.brass)
                        .lineLimit(1).minimumScaleFactor(0.8)
                    Spacer(minLength: 8)
                } else if wide {
                    pages.frame(maxWidth: 520)
                    Spacer(minLength: 8)
                }
                if !short {
                    Text(GameTimeText.day(store.state.currentTime).uppercased())
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .foregroundStyle(PortPalette.secondaryInk)
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
                CloseKey(handlesEscape: review == nil, panel: "Wire library") { dismiss() }
                    .accessibilityIdentifier("wire.library.close")
            }
            .frame(minHeight: wide && !short ? 63 : 50)
            .padding(.leading, wide ? 22 : 15).padding(.trailing, wide ? 12 : 6)
            DockRule()
        }
        .background(LinearGradient(colors: [PortPalette.keyBase, PortPalette.instrument], startPoint: .top, endPoint: .bottom))
    }

    private var pages: some View {
        Selector("Wire library", choices: Page.allCases, selection: $page, key: { "wire.library.\($0.rawValue)" }) { item in
            item == .agents && store.agentLink.proposal != nil ? "Agents • 1" : item.title
        }
    }

    /// The captain at this desk and what the Wire holds for them, read
    /// only: the tabs above are the one way between pages.
    private var board: some View {
        let state = store.state
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let captain = state.captain {
                    HStack(spacing: 12) {
                        CaptainPhoto(portrait: captain.license.portrait, side: 58)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(captain.license.callsign)
                                .font(.system(size: 14, weight: .bold, design: .monospaced))
                            Text(captain.license.name).font(.callout)
                            Text("Home · " + store.catalog.portName(captain.license.home))
                                .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                        }
                        .lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .padding(.horizontal, 18).padding(.vertical, 16)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("wire.library.captain")
                    DockRule()
                }
                if let ship = state.player.boardedShip, let hull = store.catalog.hulls[ship.hull] {
                    VStack(alignment: .leading, spacing: 6) {
                        ShipPortrait(finish: ShipFinish(hull, ship: ship), maxWidth: 240)
                            .frame(height: 74).frame(maxWidth: .infinity)
                            .accessibilityHidden(true)
                        Text(ship.displayName).font(.headline).lineLimit(1)
                        Text(state.player.currentStation.map { "Docked · " + store.catalog.portName($0) } ?? "In transit")
                            .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                    }
                    .padding(.horizontal, 18).padding(.vertical, 14)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("wire.library.ship")
                }
                AccountLine("Ship’s account", state.player.credits.credits)
                    .padding(.horizontal, 18).padding(.bottom, 14)
                DockRule()
                InstrumentLabel("On the Wire", tone: PortPalette.brass)
                    .padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 4)
                ForEach(Page.allCases, id: \.self) { statusLine($0) }
                if !store.canSave {
                    DockRule().padding(.top, 8)
                    Text("Preview only. Install, book and grant access from your main career.")
                        .font(.callout).foregroundStyle(PortPalette.keyLight)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(18)
                }
            }
            .padding(.bottom, 12)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(PortPalette.instrument.opacity(0.65))
    }

    private func statusLine(_ item: Page) -> some View {
        let (status, tone) = status(item)
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: item.symbol).font(.system(size: 13, weight: .semibold))
                .foregroundStyle(PortPalette.keyLight).frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(.system(size: 13, weight: .semibold))
                Text(status).font(.system(size: 12, weight: .medium)).foregroundStyle(tone)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 6)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("wire.library.status.\(item.rawValue)")
    }

    /// The Wire desk at the captain's port, over that port's own backdrop.
    /// The tab above already names the page, so the banner only says what
    /// it is for.
    private func deskBanner(_ standfirst: String) -> some View {
        let port = store.state.player.currentStation ?? store.state.captain?.license.home
        let art = port.flatMap { store.catalog.stations[$0]?.visualIdentity.backgroundAssetName }
        return VStack(alignment: .leading, spacing: 6) {
            InstrumentLabel("Wire desk" + (port.map { " · " + store.catalog.portName($0) } ?? ""), tone: PortPalette.keyLight)
                .accessibilityAddTraits(.isHeader)
            Text(standfirst).font(.callout.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
                .shadow(color: .black.opacity(0.9), radius: 2)
        }
        .padding(.horizontal, 16).padding(.vertical, 13)
        .frame(maxWidth: .infinity, minHeight: art == nil ? nil : 108, alignment: .bottomLeading)
        .background {
            ZStack {
                if let art {
                    Image(art).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                        .accessibilityHidden(true)
                }
                LinearGradient(colors: [PortPalette.deepSteel.opacity(art == nil ? 1 : 0.15),
                                        PortPalette.deepSteel.opacity(contrast == .increased ? 0.97 : 0.88)],
                               startPoint: .top, endPoint: .bottom)
            }
        }
        .clipShape(ClippedPlate())
        .overlay { ClippedPlate().stroke(PortPalette.seam) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("wire.library.banner")
    }

    private func status(_ item: Page) -> (String, Color) {
        let state = store.state
        switch item {
        case .packs:
            let added = store.catalog.currentPacks.filter { !$0.isBundled }
            return (added.isEmpty ? "Built-in stories only" : "\(added.count) installed", PortPalette.secondaryInk)
        case .commissions:
            if state.world == nil { return ("Locked until your first delivery", PortPalette.keyLight) }
            if let grant = state.ongoingMaster {
                return ("Game Master on air · \(grant.remaining) of \(grant.terms.count) left", PortPalette.good)
            }
            if state.queuedEpisode != nil { return ("Guest issue sealed", PortPalette.good) }
            if state.commissionReceipts.contains(where: { $0.status == .queued }) { return ("One event sealed", PortPalette.good) }
            return ("Nothing booked", PortPalette.secondaryInk)
        case .agents:
            if store.agentLink.proposal != nil { return ("Pack awaiting your review", PortPalette.good) }
            let access = store.agentLink.access
            return ("Access · " + access.rawValue, access == .off ? PortPalette.secondaryInk : PortPalette.good)
        }
    }

    private func pageHead(_ kicker: String, _ title: String, standfirst: String?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            InstrumentLabel(kicker, tone: PortPalette.brass)
            Text(title).font(.system(size: 28, weight: .heavy).width(.condensed))
                .accessibilityAddTraits(.isHeader)
            if let standfirst {
                Text(standfirst).font(.callout).foregroundStyle(PortPalette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private var column: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let review {
                preview(review)
            } else {
                if !store.canSave {
                    WireLockedNotice("Temporary captains can preview packs. Install from your main career.",
                                     detail: "Booking surprises and granting agent access also wait for a saved career.",
                                     kicker: "Preview only", identifier: "wire.library.temporary")
                }
                switch page {
                case .packs:
                    packsPage
                case .commissions:
                    deskBanner("Book one supplier decision or prepay an ongoing Game Master. You read each story when the Wire publishes it.")
                    CommissionDesk(store: store)
                case .agents:
                    AgentControls(store: store) { data in
                        do {
                            review = try PackReview(data: data, catalog: store.catalog, now: store.state.currentTime)
                            failure = nil
                        } catch { failure = error.localizedDescription }
                    }
                }
            }
            if let receipt {
                Label(receipt, systemImage: "checkmark.circle").foregroundStyle(PortPalette.good)
                    .accessibilityIdentifier("wire.library.receipt")
            }
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(PortPalette.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("wire.library.failure")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var packsPage: some View {
        deskBanner("Switch packs on for future news and introductions. Published stories, ongoing jobs and their effects stay in this career.")
        if !store.catalog.currentPacks.contains(where: { $0.id == "arcadia.family" }) {
            familyBusiness
        }
        if !store.catalog.currentPacks.contains(where: { $0.id == "gauges.sterile-ice" }),
           !store.catalog.settlements.keys.contains(where: {
               ["station.earth-luna-gateway", "station.mercury-helios-forge"].contains($0.rawValue)
           }) {
            sampleFiling("The Cold Chain", id: "ice", section: "Industrial charter",
                         description: "Two labs compete for Venus’s sterile ice contract. Review their bids and the new trade in water.",
                         data: GameContent.coldChain) {
                CommodityIcon(id: .init(rawValue: "commodity.gauges.sterile-ice"), size: 58)
            }
        }
        if store.catalog.hulls[ShipHullID(rawValue: "hull.caravel")]?.canFileSeries(on: store.state.currentTime) == true,
           !store.catalog.currentPacks.contains(where: { $0.id == "meridian.caravel" }) {
            sampleFiling("Last of the Line", id: "caravel",
                         description: "Meridian replaces the Caravel. Review the launch, lease returns and parts agreement.",
                         data: GameContent.lastCaravel) {
                portrait("hull.caravel")
            }
        }
        if !store.catalog.currentPacks.contains(where: { $0.id == "northlight.vesper" }) {
            sampleFiling("The copper fin", id: "vesper",
                         description: "Inspect Northlight’s first clipper, its deck and nine possible builds.",
                         data: GameContent.northlight) {
                if let image = Self.northlight { image.resizable().scaledToFit() }
            }
        }
        if !store.catalog.builderTransitions.contains(where: { $0.builder == .meridian }) {
            sampleFiling("The last shift", id: "closure",
                         description: "Meridian leaves Mars, then ends production. See who will service your ship.",
                         data: GameContent.meridianClosure) {
                portrait("hull.mule")
            }
        }
        InstrumentLabel("Installed", tone: PortPalette.brass).padding(.top, 6)
        ForEach(store.catalog.currentPacks) { pin in
            DockRule()
            HStack(spacing: 12) {
                label(pin)
                Spacer(minLength: 8)
                if pin.isBundled {
                    InstrumentLabel("Built in", tone: PortPalette.instrumentBlue)
                } else if let first = pin.industryCharter?.bids.first,
                          let plan = store.catalog.settlements[first.port] {
                    Button("View in Works") { readWorks?(plan.id) }
                        .buttonStyle(.console).foregroundStyle(PortPalette.brass)
                        .frame(minHeight: 44)
                } else if pin.hasFiling && pin.headlines.count == 1 {
                    Button("View in Yards") { readProduction?(pin.id) }
                        .buttonStyle(.console).foregroundStyle(PortPalette.brass)
                        .frame(minHeight: 44)
                } else {
                    Toggle(isOn: Binding(get: { pin.enabled }, set: { change(pin.id, enabled: $0) })) {
                        Text(pin.enabled ? "On" : "Off")
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundStyle(pin.enabled ? PortPalette.good : PortPalette.secondaryInk)
                    }
                    .toggleStyle(.console)
                    .fixedSize()
                    .disabled(!store.canSave)
                    .accessibilityLabel("Enable " + pin.title)
                    .accessibilityIdentifier("wire.pack." + pin.id)
                    .help(pin.enabled ? "Switch \(pin.title) off for future news. Published stories stay."
                          : "Switch \(pin.title) on for future news and introductions.")
                }
            }
        }
    }

    private func closeReview() {
        review = nil
        failure = nil
    }

    private var familyBusiness: some View {
        Button {
            receipt = nil
            failure = nil
            do { review = try PackReview(data: GameContent.familyBusiness(), catalog: store.catalog, now: store.state.currentTime) }
            catch { failure = error.localizedDescription }
        } label: {
            HStack(spacing: 12) {
                Image(WorldEventKind.foundry.art).resizable().interpolation(.none).scaledToFill()
                    .frame(width: 86, height: 86).clipShape(ClippedPlate()).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    InstrumentLabel("Optional story", tone: PortPalette.brass)
                    Text("The Family Business").font(.headline)
                    Text("A stranded sister, a rival bid and the last shift at Arcadia. Review story…")
                        .font(.callout).foregroundStyle(PortPalette.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }.multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").foregroundStyle(PortPalette.brass)
            }.padding(10).background(PortPalette.instrument, in: ClippedPlate())
                .overlay { ClippedPlate().stroke(PortPalette.seam) }.contentShape(Rectangle())
        }.buttonStyle(.console).accessibilityIdentifier("wire.family")
    }

    private static let northlight: Image? = {
        guard let data = GameContent.northlightPortrait,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let frame = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return Image(decorative: frame, scale: 1)
    }()

    @ViewBuilder private func portrait(_ hull: String) -> some View {
        if let model = store.catalog.hulls[ShipHullID(rawValue: hull)] {
            ShipPortrait(finish: ShipFinish(model, ship: nil), maxWidth: 250)
        }
    }

    private func sampleFiling(_ title: String, id: String, section: String = "Shipyard bulletin", description: String,
                              data: @escaping () throws -> Data, @ViewBuilder drawing: () -> some View) -> some View {
        Button {
            receipt = nil
            failure = nil
            do { review = try PackReview(data: data(), catalog: store.catalog, now: store.state.currentTime) }
            catch { failure = error.localizedDescription }
        } label: {
            HStack(spacing: 12) {
                drawing().frame(width: 102, height: 65).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    InstrumentLabel(section, tone: PortPalette.instrumentBlue)
                    Text(title).font(.headline)
                    Text(description).font(.callout).foregroundStyle(PortPalette.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }.multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").foregroundStyle(PortPalette.brass)
            }.padding(10).background(PortPalette.instrument, in: ClippedPlate())
                .overlay { ClippedPlate().stroke(PortPalette.seam) }.contentShape(Rectangle())
        }.buttonStyle(.console).accessibilityIdentifier("wire." + id)
    }

    private var actions: some View {
        HStack(spacing: 12) {
            if let review {
                Button("Cancel") { closeReview() }
                    .buttonStyle(StationKeyStyle())
                    .keyboardShortcut(enabled ? .cancelAction : nil)
                    .accessibilityIdentifier("wire.review.cancel")
                    .help("Back to \(page.title) without installing · Esc")
                Button(review.previous == nil ? "Install pack" : "Install update") { install(review) }
                    .buttonStyle(StationKeyStyle(primary: true))
                    .disabled(!store.canSave)
                    .accessibilityIdentifier("wire.review.install")
                    .help(store.canSave ? "Save \(review.pin.title) with this career"
                          : "Temporary captains can preview packs. Install from your main career.")
            } else {
                Button { picking = true } label: {
                    Label("Import story pack…", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(StationKeyStyle(primary: true))
                .disabled(!store.canSave)
                .accessibilityIdentifier("wire.import")
                .help("Choose a JSON story pack of up to 1 MiB. You review it before anything is installed.")
            }
        }
    }

    /// Install exactly the reviewed bytes. A proposal must still be the
    /// one waiting from the agent; anything else installs nothing.
    private func install(_ review: PackReview) {
        do {
            if page == .agents && store.agentLink.proposal?.data != review.data {
                throw ContentError("Library", "This proposal has been withdrawn.")
            }
            try store.installContent(review.data)
            if page == .agents { store.agentLink.dismissProposal() }
            self.review = nil
            failure = nil
            receipt = "\(review.pin.title) saved with this career."
            if let run = store.state.correspondence.first(where: {
                $0.source.namespace == review.pin.id && $0.source.revision == review.pin.revision
            }) {
                readCampaign?(run.id)
            } else if let first = review.pin.industryCharter?.bids.first,
                      let plan = review.candidate.settlements[first.port] {
                readWorks?(plan.id)
            } else if review.pin.hasFiling {
                readProduction?(review.pin.id)
            }
        } catch { failure = error.localizedDescription }
    }

    private func label(_ pin: ContentPin) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(pin.title).font(.headline)
            Text("\(pin.id)  ·  Rev \(pin.revision)").font(.caption.monospaced()).foregroundStyle(PortPalette.secondaryInk)
            if pin.headlines.count > 1 {
                Text("\(pin.headlines.count) stories").font(.callout).foregroundStyle(PortPalette.secondaryInk)
            } else if let headline = pin.headlines.first, headline != pin.title, review == nil {
                Text(headline).font(.callout).foregroundStyle(PortPalette.secondaryInk)
            }
        }
    }

    private func preview(_ review: PackReview) -> some View {
        Group {
            pageHead("Wire library  /  \(page.title)", "Review incoming pack", standfirst: nil)
            label(review.pin)
            if !store.canSave {
                Text("Temporary captains can preview packs. Install from your main career.")
                    .font(.callout).foregroundStyle(PortPalette.secondaryInk)
            }
            if let previous = review.previous {
                Text("Replaces revision \(previous) for future stories. Existing reports keep their original terms.")
                    .font(.callout).foregroundStyle(PortPalette.secondaryInk)
            }
            if let charter = review.pin.industryCharter, let item = review.pin.newProduct {
                CharterReview(charter: charter, item: item, catalog: review.candidate)
            }
            if let draft = review.pin.shipLaunch,
               let line = review.candidate.shipProductions.first(where: { $0.id == review.pin.id }),
               let model = review.candidate.hulls[line.successor], let old = review.candidate.hulls[line.original] {
                ShipLaunchReview(model: model, old: old, draft: draft, catalog: review.candidate,
                                 filed: store.catalog.shipProductions.contains(where: { $0.id == line.id }))
            }
            if let draft = review.pin.shipDesign,
               let filing = review.candidate.shipIntroductions.first(where: { $0.id == review.pin.id }),
               let model = review.candidate.hulls[filing.hull] {
                ShipDesignReview(model: model, draft: draft, catalog: review.candidate,
                                 filed: store.catalog.shipIntroductions.contains(where: { $0.id == filing.id }))
            }
            if review.pin.builderChange != nil,
               let change = review.candidate.builderTransitions.first(where: { $0.id == review.pin.id }) {
                let filed = store.catalog.builderTransitions.contains(where: { $0.id == change.id })
                BuilderTerms(change: change, catalog: review.candidate, now: filed ? store.state.currentTime : nil)
            }
            ForEach(review.pin.campaigns) { arc in
                DockRule()
                let source = review.pin.reference(for: arc)
                if review.candidate.illustration(for: source) != nil {
                    review.candidate.wireImage(.yard, source: source)
                        .resizable().interpolation(.none).scaledToFit().frame(maxHeight: 160).accessibilityHidden(true)
                }
                CampaignReview(arc: arc, catalog: review.candidate, showTitle: arc.title != review.pin.title)
            }
            ForEach(review.stories, id: \.source) { story in
                DockRule()
                if story.title != review.pin.title { Text(story.title).font(.headline) }
                if review.candidate.illustration(for: story.source) != nil {
                    review.candidate.wireImage(story.kind, source: story.source)
                        .resizable().scaledToFit().frame(maxHeight: 160).accessibilityHidden(true)
                }
                Text(story.report).font(.callout).fixedSize(horizontal: false, vertical: true)
                Text("\(story.scope.rawValue)  ·  \(story.lead)d notice  ·  ~\(story.duration)d active  ·  \(story.recovery)d recovery")
                    .font(.caption.monospaced()).foregroundStyle(PortPalette.secondaryInk)
                if let program = store.catalog.supplyPrograms.first(where: { $0.id == story.supplyProgram }) {
                    Label("Permanent route decision · " + program.title, systemImage: "arrow.triangle.branch")
                        .font(.callout.bold()).foregroundStyle(PortPalette.brass)
                    Text(program.invitation).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(story.impacts.indices, id: \.self) { index in
                    let item = story.impacts[index]
                    let flow = Double(item.supply - item.demand) / 1_000
                    let rate = flow.formatted(.number.sign(strategy: .always()).precision(.fractionLength(0...3)))
                    let batch = item.batch == 0 ? "" : "  ·  \(item.batch.formatted(.number.sign(strategy: .always()))) total"
                    let delay = item.delay == 0 ? "" : "  ·  +\(item.delay)d"
                    Text("\(store.catalog.portName(item.station))  /  \(store.catalog.good(item.commodity))  ·  \(rate)/day\(batch)\(delay)")
                        .font(.caption.monospaced()).foregroundStyle(PortPalette.instrumentBlue)
                }
                DisclosureGroup("Update and closing report") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(story.update)
                        Text(story.resolution)
                    }.font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func change(_ namespace: String, enabled: Bool) {
        receipt = nil
        failure = nil
        do { try store.setContent(namespace, enabled: enabled) }
        catch { failure = error.localizedDescription }
    }
}

/// A locked or preview-only part of the Wire: what is closed, why, and
/// what opens it. Marked in words and with a lock as well as color.
struct WireLockedNotice: View {
    let title: String
    var detail: String?
    var kicker: String
    var identifier: String?
    @Environment(\.colorSchemeContrast) private var contrast

    init(_ title: String, detail: String? = nil, kicker: String = "Locked", identifier: String? = nil) {
        self.title = title
        self.detail = detail
        self.kicker = kicker
        self.identifier = identifier
    }

    var body: some View {
        let firm = contrast == .increased
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "lock.fill")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(PortPalette.keyLight)
                .frame(width: 42, height: 42)
                .background(PortPalette.keyBase, in: ClippedPlate(cut: 5))
                .overlay { ClippedPlate(cut: 5).stroke(PortPalette.keyLight.opacity(firm ? 1 : 0.5)) }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                InstrumentLabel(kicker, tone: PortPalette.keyLight)
                Text(title).font(.system(size: 15, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                if let detail {
                    Text(detail).font(.callout)
                        .foregroundStyle(firm ? PortPalette.ink : PortPalette.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(PortPalette.instrument, in: ClippedPlate())
        .overlay { ClippedPlate().stroke(firm ? PortPalette.keyLight : PortPalette.seam) }
        .overlay(alignment: .leading) {
            Rectangle().fill(PortPalette.keyLight.opacity(0.85)).frame(width: 3).padding(.vertical, 10)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(identifier ?? "wire.locked")
    }
}

/// Put the lasting market change next to the approval control. A filing
/// introduces stock everywhere. Its two bids have yet to earn a single shift.
struct CharterReview: View {
    let charter: IndustrialCharter
    let item: CommodityID
    let catalog: GameCatalog

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                CommodityIcon(id: item, size: 50)
                VStack(alignment: .leading, spacing: 4) {
                    InstrumentLabel("Permanent market", tone: PortPalette.brass)
                    Text(charter.product).font(.headline)
                    Text("\(charter.cargoUnits) hold units   ·   \(charter.basePrice) cr base price")
                        .font(.callout.monospacedDigit()).foregroundStyle(PortPalette.secondaryInk)
                }
            }
            Text("All \(catalog.stations.count) exchanges will stock \(charter.product). The charter stays with this captain and can’t be disabled or replaced.")
            Text("Both teams want the supply contract at \(catalog.portName(charter.customer)). Bring \(catalog.good(charter.feedstock).lowercased()) from \(catalog.portName(charter.source)) to a site running short in three of four years. Each team still needs a separate installation.")
                .foregroundStyle(PortPalette.secondaryInk)
            ForEach(charter.bids, id: \.station) { bid in
                if let site = catalog.settlements[bid.port] {
                    DockRule()
                    InstrumentLabel(catalog.portName(bid.port), tone: PortPalette.instrumentBlue)
                    Text(bid.name + " · " + bid.trade).font(.headline)
                    Text("\(bid.annualUnits) units per year to qualify. Collect the bearing order at \(catalog.portName(site.construction.origin)).")
                    Text("\(bid.residents) residents   ·   \(bid.unitsIn) × \(catalog.good(charter.feedstock)) → \(bid.unitsOut) × \(charter.product) per batch")
                        .font(.callout.monospacedDigit()).foregroundStyle(PortPalette.secondaryInk)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(14)
        .background(PortPalette.instrument, in: ClippedPlate())
        .overlay { ClippedPlate().stroke(PortPalette.seam) }
    }
}
