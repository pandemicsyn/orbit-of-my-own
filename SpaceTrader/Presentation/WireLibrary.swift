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

    init(_ url: URL, catalog: GameCatalog) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let attributes = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard attributes.isRegularFile == true, let size = attributes.fileSize, size <= ContentPin.maximumBytes else {
            throw ContentError("File", "Choose a JSON file up to 1 MiB.")
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try self.init(data: handle.read(upToCount: ContentPin.maximumBytes + 1) ?? Data(), catalog: catalog)
    }

    init(data: Data, catalog: GameCatalog) throws {
        self.data = data
        let candidate = try catalog.installingContent(data)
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
                        if store.catalog.hulls[ShipHullID(rawValue: "hull.caravel")]?.supportsVariant == true,
                           !store.catalog.currentPacks.contains(where: { $0.id == "meridian.caravel" }) {
                            caravelLaunch
                        }
                        ForEach(store.catalog.currentPacks) { pin in
                            DockRule()
                            HStack {
                                label(pin)
                                Spacer()
                                if pin.isBundled {
                                    InstrumentLabel("Built in", tone: PortPalette.instrumentBlue)
                                } else if pin.shipLaunch != nil && pin.headlines.count == 1 {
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
                                review = try PackReview(data: data, catalog: store.catalog)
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
            do { review = try PackReview(selection.get(), catalog: store.catalog) }
            catch { failure = error.localizedDescription }
        }
        #if os(macOS)
        .frame(width: 500, height: 520)
        #endif
    }

    private var familyBusiness: some View {
        Button {
            receipt = nil
            failure = nil
            do { review = try PackReview(data: GameContent.familyBusiness(), catalog: store.catalog) }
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

    private var caravelLaunch: some View {
        Button {
            receipt = nil
            failure = nil
            do { review = try PackReview(data: GameContent.lastCaravel(), catalog: store.catalog) }
            catch { failure = error.localizedDescription }
        } label: {
            HStack(spacing: 12) {
                if let hull = store.catalog.hulls[ShipHullID(rawValue: "hull.caravel")] {
                    ShipPortrait(finish: ShipFinish(hull, ship: nil)).frame(width: 102, height: 75).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 5) {
                    InstrumentLabel("Shipyard bulletin", tone: PortPalette.instrumentBlue)
                    Text("Last of the Line").font(.headline)
                    Text("Meridian replaces the Caravel. Review the launch, lease returns and parts agreement…")
                        .font(.callout).foregroundStyle(PortPalette.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }.multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").foregroundStyle(PortPalette.brass)
            }.padding(10).background(PortPalette.instrument, in: ClippedPlate())
                .overlay { ClippedPlate().stroke(PortPalette.seam) }.contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("wire.caravel")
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
                        } else if review.pin.shipLaunch != nil {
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
            if let draft = review.pin.shipLaunch,
               let line = review.candidate.shipProductions.first(where: { $0.id == review.pin.id }),
               let model = review.candidate.hulls[line.successor], let old = review.candidate.hulls[line.original] {
                ShipLaunchReview(model: model, old: old, draft: draft, catalog: review.candidate,
                                 filed: store.catalog.shipProductions.contains(where: { $0.id == line.id }))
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
