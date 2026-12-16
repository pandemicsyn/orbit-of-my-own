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

struct WireLibrary: View {
    private enum Page: Hashable {
        case packs, commissions
        #if os(macOS)
        case agents
        #endif
    }

    let store: GameStore
    var readCampaign: ((String) -> Void)? = nil
    var readProduction: ((String) -> Void)? = nil
    var readWorks: ((String) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var picking = false
    @State private var review: PackReview?
    @State private var failure: String?
    @State private var receipt: String?
    @State private var page = Page.packs

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "books.vertical.fill").foregroundStyle(PortPalette.brass)
                Text("WIRE LIBRARY").font(.system(size: 18, weight: .bold).width(.condensed)).tracking(1)
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark").frame(width: 38, height: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel("Close library")
            }
            .padding(.horizontal, 18).padding(.vertical, 6).background(PortPalette.instrument)
            DockRule()
            if review == nil {
                Picker("Wire library", selection: $page) {
                    Text("Story packs").tag(Page.packs)
                    Text("Surprises").tag(Page.commissions)
                    #if os(macOS)
                    Text(store.agentLink.proposal == nil ? "Agents" : "Agents • 1").tag(Page.agents)
                    #endif
                }.pickerStyle(.segmented).labelsHidden().padding(.horizontal, 18).padding(.top, 14)
                    .onChange(of: page) { receipt = nil; failure = nil }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let review {
                        preview(review)
                    } else if page == .commissions {
                        CommissionDesk(store: store)
                    } else if page == .packs {
                        InstrumentLabel("This career  /  Story packs", tone: PortPalette.brass)
                        Text("Switch packs on for future news and introductions. Published stories, ongoing jobs and their effects stay in this career.")
                            .font(.callout).foregroundStyle(PortPalette.secondaryInk).fixedSize(horizontal: false, vertical: true)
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
                        ForEach(store.catalog.currentPacks) { pin in
                            DockRule()
                            HStack {
                                label(pin)
                                Spacer()
                                if pin.isBundled {
                                    InstrumentLabel("Built in", tone: PortPalette.instrumentBlue)
                                } else if let first = pin.industryCharter?.bids.first,
                                          let plan = store.catalog.settlements[first.port] {
                                    Button("View in Works") { readWorks?(plan.id) }
                                        .buttonStyle(.plain).foregroundStyle(PortPalette.brass)
                                } else if pin.hasFiling && pin.headlines.count == 1 {
                                    Button("View in Yards") { readProduction?(pin.id) }
                                        .buttonStyle(.plain).foregroundStyle(PortPalette.brass)
                                } else {
                                    Toggle("Enable " + pin.title, isOn: Binding(
                                        get: { pin.enabled }, set: { change(pin.id, enabled: $0) }
                                    )).labelsHidden().toggleStyle(.switch).tint(PortPalette.good)
                                }
                            }
                        }
                    }
                    #if os(macOS)
                    if page == .agents, review == nil {
                        AgentControls(store: store) { data in
                            do {
                                review = try PackReview(data: data, catalog: store.catalog, now: store.state.currentTime)
                                failure = nil
                            } catch { failure = error.localizedDescription }
                        }
                    }
                    #endif
                    if let receipt { Label(receipt, systemImage: "checkmark.circle").foregroundStyle(PortPalette.good) }
                    if let failure { Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(PortPalette.warning) }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
            }
            if review != nil || page == .packs {
                DockRule()
                actions
            }
        }
        .foregroundStyle(PortPalette.ink).background(PortPalette.deepSteel)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.json]) { selection in
            receipt = nil
            failure = nil
            do { review = try PackReview(selection.get(), catalog: store.catalog, now: store.state.currentTime) }
            catch { failure = error.localizedDescription }
        }
        #if os(macOS)
        .frame(width: 546, height: min(748, (NSScreen.main?.visibleFrame.height ?? 860) * 0.88))
        #endif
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
        }.buttonStyle(.plain).accessibilityIdentifier("wire.family")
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
        }.buttonStyle(.plain).accessibilityIdentifier("wire." + id)
    }

    private var actions: some View {
        HStack(spacing: 12) {
            if let review {
                Button("Cancel") { self.review = nil; failure = nil }.buttonStyle(StationKeyStyle())
                Button(review.previous == nil ? "Install pack" : "Install update") {
                    do {
                        #if os(macOS)
                        if page == .agents && store.agentLink.proposal?.data != review.data {
                            throw ContentError("Library", "This proposal has been withdrawn.")
                        }
                        #endif
                        try store.installContent(review.data)
                        #if os(macOS)
                        if page == .agents { store.agentLink.dismissProposal() }
                        #endif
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
                }.buttonStyle(StationKeyStyle(primary: true))
                    .disabled(!store.canSave)
            } else {
                Button { picking = true } label: {
                    Label("Import story pack…", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(StationKeyStyle(primary: true))
                .disabled(!store.canSave)
                .accessibilityIdentifier("wire.import")
            }
        }.padding(16).background(PortPalette.instrument)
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
            InstrumentLabel("Review incoming pack", tone: PortPalette.brass)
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
