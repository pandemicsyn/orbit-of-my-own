import GameContent
import GameCore
import SwiftUI

/// Unissued papers live only in this window. A second window can preview
/// another draft, but only the first signed license starts the simulation.
struct CaptainRegistry: View {
    let store: GameStore
    let registry: MerchantRegistry
    let captains: CaptainLibrary?
    let openCaptains: () -> Void
    @State private var draft: CaptainLicense
    @State private var hints: Bool
    @State private var traderStory: CaptainOrigin = .ownName
    @State private var error: String?
    @FocusState private var focus: Field?
    private enum Field { case name, callsign }

    init(store: GameStore, registry: MerchantRegistry, captains: CaptainLibrary?, openCaptains: @escaping () -> Void) {
        self.store = store
        self.registry = registry
        self.captains = captains
        self.openCaptains = openCaptains
        _draft = State(initialValue: registry.draft())
        _hints = State(initialValue: store.guide.offerOnSigning)
    }

    private var independent: Bool { draft.origin == .ownName || draft.origin == .offWatch }
    private var earthOnly: Bool { draft.origin == .offWatch }
    private var license: CaptainLicense {
        var copy = draft
        if earthOnly { copy.home = registry.earth }
        return copy
    }
    private var starter: ShipState? { store.state.startingShip(for: draft.origin, in: store.catalog) }
    private var wallet: Int { store.state.player.credits + draft.origin.workingCapital }

    var body: some View {
        GeometryReader { proxy in
            let narrow = proxy.size.width < 710
            let width = min(984, max(260, proxy.size.width - (narrow ? 20 : proxy.size.width < 840 ? 32 : 70)))
            let inset: CGFloat = narrow ? 14 : width < 830 ? 18 : 26
            let photo = min(304, narrow ? min(256, width - 2 * inset) : max(246, (width * 0.315).rounded()))
            let returning = captains?.returnTo != nil
            let papers: CGFloat = (width < 930 ? 800 : 740) + (returning ? 60 : 0)
            ScrollView {
                VStack(spacing: 0) {
                    header(width: width)
                    if let captains, let previous = captains.returnTo {
                        DockRule()
                        HStack(spacing: 12) {
                            Button {
                                do { try captains.resume(previous.slot) }
                                catch { store.reportUnavailableCaptain(error) }
                            } label: {
                                Label("Back to \(previous.callsign)", systemImage: "chevron.left")
                                    .padding(.horizontal, 6)
                            }
                            .buttonStyle(StationKeyStyle(expand: false))
                            .keyboardShortcut(.cancelAction)
                            .accessibilityIdentifier("license.cancel")
                            .consoleHelp("Discard this unsigned draft and return to your captains.")
                            Spacer(minLength: 0)
                            if width >= 460 {
                                Text(narrow ? "Unsigned" : "Your new captain is saved when you sign.")
                                    .font(.callout).foregroundStyle(PortPalette.secondaryInk)
                            }
                        }
                        .padding(.horizontal, inset).padding(.vertical, 8)
                    }
                    if let notice = store.persistenceNotice {
                        PersistenceNotice(notice: notice, dismiss: store.dismissPersistenceNotice)
                    }
                    if !narrow, proxy.size.height >= max(910, papers + 125),
                       let station = store.catalog.stations[registry.ceres],
                       let starter, let hull = store.catalog.hulls[starter.hull] {
                        BerthPanorama(station: station, asset: hull.asset,
                                      state: store.state, ship: starter)
                            .frame(width: width, height: min(width * 0.405, proxy.size.height - papers))
                            .clipped()
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    DockRule()
                    let layout = narrow ? AnyLayout(VStackLayout(spacing: 21)) :
                        AnyLayout(HStackLayout(alignment: .center, spacing: inset))
                    layout {
                        portraitPicker(size: photo, narrow: narrow)
                        if !narrow { Rectangle().fill(PortPalette.seam).frame(width: 1) }
                        credentials(compact: width < 895)
                    }
                    .padding(.horizontal, inset)
                    .padding(.vertical, returning ? 14 : inset)
                    DockRule()
                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.callout.weight(.medium)).foregroundStyle(PortPalette.warning).padding(9)
                    }
                    footer(narrow: narrow, width: width)
                }
                .frame(width: width)
                .fixedSize(horizontal: false, vertical: true)
                .clipShape(ClippedPlate(cut: 14))
                .background(RegistryPlate())
                .padding(.vertical, narrow || returning ? 10 : 18)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollBounceBehavior(.basedOnSize)
        }
        .foregroundStyle(PortPalette.ink)
        .tint(PortPalette.brass)
        .background { RegistryBackdrop() }
        .onChange(of: draft) { error = nil }
        .selectionSound(draft.origin)
        .selectionSound(draft.portrait)
        .selectionSound(draft.home)
        .sensoryFeedback(.selection, trigger: draft.portrait)
        .sensoryFeedback(.selection, trigger: draft.origin)
    }

    private func header(width: CGFloat) -> some View {
        let title = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? ProcessInfo.processInfo.processName
        let narrow = width < 825
        let stacked = width < 495
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 9)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            HStack(spacing: narrow ? 10 : 16) {
                RegistrySeal().frame(width: narrow ? 39 : 56, height: narrow ? 39 : 56)
                VStack(alignment: .leading, spacing: 3) {
                    InstrumentLabel(narrow ? title : "\(title)   /   Ceres Registry", tone: PortPalette.keyLight)
                        .lineLimit(1).minimumScaleFactor(0.80)
                    Text(narrow ? "Merchant License" : "Interplanetary Merchant License")
                        .font(.system(size: narrow ? 23 : 31, weight: .heavy).width(.condensed))
                        .lineLimit(1).minimumScaleFactor(0.72)
                        .accessibilityAddTraits(.isHeader)
                }
                Spacer(minLength: 0)
                if stacked { SoundKey() }
            }
            HStack(spacing: narrow ? 8 : 14) {
                if captains != nil {
                    CaptainsKey(compact: false) {
                        focus = nil
                        openCaptains()
                    }
                }
                if stacked { Spacer(minLength: 0) }
                else { SoundKey() }
                Button {
                    focus = nil
                    draft = registry.randomLicense()
                    if independent { traderStory = draft.origin }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "dice.fill").font(.system(size: 19))
                        if stacked || width >= 630 { Text("Randomize") }
                    }
                    .padding(.horizontal, 10)
                }
                .buttonStyle(StationKeyStyle(expand: false))
                .accessibilityLabel("Randomize captain")
                .accessibilityIdentifier("license.randomize")
                .consoleHelp("Generate a different captain and background before signing.")
            }
        }
        .padding(.horizontal, narrow ? 14 : 26)
        .padding(.vertical, narrow ? 14 : 18)
        .background(LinearGradient(colors: [PortPalette.selected.opacity(0.65), PortPalette.instrument],
                                   startPoint: .leading, endPoint: .trailing))
    }

    private func portraitPicker(size: CGFloat, narrow: Bool) -> some View {
        let gap: CGFloat = 6
        let side = ((size - gap * 4) / 5).rounded(.down)
        return VStack(spacing: 13) {
            ZStack {
                CaptainPhoto(portrait: draft.portrait, side: narrow ? min(size, 208) : size)
                Viewfinder().stroke(PortPalette.keyLight, lineWidth: 2).padding(9)
            }
            .fixedSize()
            .overlay { Rectangle().strokeBorder(PortPalette.brass.opacity(0.65)) }
            .accessibilityLabel(draft.portrait.description)
            HStack(spacing: 10) {
                InstrumentLabel("Portrait")
                Rectangle().fill(PortPalette.seam).frame(height: 1)
                Text(String(format: "%02d / %02d", (CaptainPortrait.allCases.firstIndex(of: draft.portrait) ?? 0) + 1,
                            CaptainPortrait.allCases.count))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(PortPalette.secondaryInk)
            }
            VStack(spacing: gap) {
                ForEach(0..<2, id: \.self) { row in
                    HStack(spacing: gap) {
                        ForEach(CaptainPortrait.allCases.dropFirst(row * 5).prefix(5), id: \.self) { portrait in
                            let selected = draft.portrait == portrait
                            Button { draft.portrait = portrait } label: {
                                CaptainPhoto(portrait: portrait, side: side)
                                    .overlay {
                                        Rectangle().strokeBorder(selected ? PortPalette.keyLight : PortPalette.seam,
                                                                 lineWidth: selected ? 2.5 : 1)
                                    }
                                    .overlay(alignment: .bottomTrailing) {
                                        if selected {
                                            Image(systemName: "checkmark").font(.system(size: 10, weight: .black))
                                                .foregroundStyle(PortPalette.actionInk)
                                                .frame(width: 16, height: 15).background(PortPalette.keyLight)
                                        }
                                    }
                            }
                            .buttonStyle(.console)
                            .accessibilityLabel(portrait.description)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .accessibilityIdentifier("license.portrait.\(portrait.rawValue)")
                            .consoleHelp("Use this portrait on your license.")
                        }
                    }
                }
            }
        }.frame(width: size)
    }

    private func credentials(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: compact ? 16 : 19) {
            HStack(spacing: 12) {
                entry("Captain’s name", field: .name, value: $draft.name)
                entry("Callsign", field: .callsign, value: $draft.callsign)
                    .frame(maxWidth: compact ? 133 : 198)
            }
            homeworlds(compact: compact)
            backgrounds(compact: compact)
            VStack(alignment: .leading, spacing: 10) {
                if independent {
                    HStack(spacing: 5) {
                        ForEach([CaptainOrigin.offWatch, .ownName], id: \.self) { story in
                            let chosen = story == draft.origin
                            Button {
                                draft.origin = story
                                traderStory = story
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                                    Text(story.title).lineLimit(1).minimumScaleFactor(0.78)
                                }
                                .font(.system(size: compact ? 13 : 15, weight: .semibold))
                                .foregroundStyle(chosen ? PortPalette.keyLight : PortPalette.secondaryInk)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.console)
                            .accessibilityAddTraits(chosen ? .isSelected : [])
                            .accessibilityIdentifier("license.story.\(story.rawValue)")
                            .consoleHelp("Preview this history and its starting ship.")
                        }
                    }
                    .background(PortPalette.deepSteel, in: ClippedPlate(cut: 4))
                }
                Text(draft.origin.story)
                    .font(.system(size: compact ? 15 : 16))
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                Label(draft.origin.benefit, systemImage: "plus.diamond.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(PortPalette.good)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func entry(_ title: String, field: Field, value: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            InstrumentLabel(title)
            TextField(title, text: value)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(field == .name ? .words : .characters)
                .submitLabel(field == .name ? .next : .done)
                #endif
                .font(.system(size: 17, weight: .semibold, design: field == .name ? .default : .monospaced))
                .focused($focus, equals: field)
                .onSubmit { focus = field == .name ? .callsign : nil }
                .padding(.horizontal, 12).frame(minHeight: 44)
                .background(PortPalette.deepSteel, in: ClippedPlate(cut: 4))
                .overlay {
                    ClippedPlate(cut: 4).stroke(focus == field ? PortPalette.brass : PortPalette.seam)
                }
                .accessibilityLabel(title)
                .accessibilityIdentifier(field == .name ? "license.name" : "license.callsign")
        }
    }

    private func homeworlds(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                InstrumentLabel("Homeworld")
                if earthOnly {
                    Label("Terran Navy", systemImage: "lock.fill")
                        .font(.caption.bold()).foregroundStyle(PortPalette.keyLight)
                }
            }
            HStack(spacing: compact ? 3 : 6) {
                ForEach(registry.homes, id: \.self) { home in
                    let chosen = license.home == home
                    let title = home == registry.earth ? "Earth" : store.catalog.portName(home)
                    Button { draft.home = home } label: {
                        VStack(spacing: 3) {
                            WorldBadge(port: home, catalog: store.catalog, size: compact ? 27 : 32)
                            Text(title).font(.system(size: compact ? 11 : 13, weight: .semibold))
                                .lineLimit(1).minimumScaleFactor(0.72)
                        }
                        .frame(maxWidth: .infinity, minHeight: compact ? 60 : 68)
                    }
                    .buttonStyle(RegistryChoice(selected: chosen))
                    .disabled(earthOnly)
                    .opacity(earthOnly && !chosen ? 0.42 : 1)
                    .accessibilityAddTraits(chosen ? .isSelected : [])
                    .accessibilityIdentifier("license.home.\(home.rawValue)")
                }
            }
        }
    }

    private func backgrounds(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            InstrumentLabel("Background")
            HStack(spacing: compact ? 3 : 6) {
                ForEach([CaptainOrigin.beltRat, .courier, .dockworker, .corporate, traderStory], id: \.self) { option in
                    let chosen = draft.origin == option
                    Button { draft.origin = option } label: {
                        VStack(spacing: 5) {
                            Image(systemName: option.symbol).font(.system(size: 17, weight: .medium))
                            Text(option.trade)
                                .font(.system(size: compact ? 12 : 13, weight: .semibold))
                                .lineLimit(2).minimumScaleFactor(0.70)
                                .multilineTextAlignment(.center)
                        }
                        .padding(.horizontal, 3)
                        .frame(maxWidth: .infinity, minHeight: 69)
                    }
                    .buttonStyle(RegistryChoice(selected: chosen))
                    .accessibilityAddTraits(chosen ? .isSelected : [])
                    .accessibilityIdentifier("license.background.\(option.trade)")
                    .consoleHelp("Choose a background to preview your ship, credits and first job.")
                }
            }
        }
    }

    private func footer(narrow: Bool, width: CGFloat) -> some View {
        let layout = width < 930 ? AnyLayout(VStackLayout(spacing: 15)) : AnyLayout(HStackLayout(spacing: 24))
        return layout {
            HStack(spacing: 11) {
                if let starter, let hull = store.catalog.hulls[starter.hull] {
                    ShipPortrait(finish: ShipFinish(hull, ship: starter))
                        .frame(width: narrow ? 80 : 131, height: narrow ? 54 : 72)
                        .id(hull.id)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            BuilderMark(builder: hull.builder).frame(width: 18, height: 12)
                            InstrumentLabel(hull.builder.rawValue, tone: hull.builder.livery)
                        }
                        HStack(alignment: .firstTextBaseline, spacing: 9) {
                            Text(hull.displayName).font(.system(size: 19, weight: .bold))
                            if !narrow {
                                Text(hull.role).font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(PortPalette.secondaryInk)
                            }
                        }
                        let cabin = hull.capabilities.contains(.passengerBerth)
                        let tank = narrow ? "" : "\(hull.tank) tank  ·  "
                        Text("\(hull.hold) hold  ·  " + tank + (cabin ? hull.seatLabel : "Freight only"))
                            .font(.system(size: 13, weight: .medium)).foregroundStyle(PortPalette.secondaryInk)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Starter ship, \(hull.builder.rawValue) \(hull.displayName), \(hull.role), \(hull.hold) hold, \(hull.tank) tank, \(hull.equipmentLabel.isEmpty ? "Freight only" : hull.equipmentLabel)")
                    .accessibilityIdentifier("license.ship")
                    .lineLimit(1).minimumScaleFactor(0.74)
                    .layoutPriority(1)
                }
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 4) {
                    InstrumentLabel("Opening balance").lineLimit(1).minimumScaleFactor(0.72)
                    Text(wallet.credits).font(.system(size: 19, weight: .bold, design: .monospaced))
                        .foregroundStyle(PortPalette.keyLight)
                        .accessibilityIdentifier("license.wallet")
                }
            }
            let actions = narrow ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 24))
            actions {
                Toggle("Guided first voyage", isOn: $hints)
                    .toggleStyle(.switch)
                    .font(.callout.weight(.semibold))
                    .fixedSize(horizontal: !narrow, vertical: true)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("license.hints")
                    .consoleHelp("Follow your first job from purchase to payment, with optional voice tips. Skip or restart from the flight guide.")
                Button(action: sign) {
                    HStack(spacing: 12) {
                        Text("Sign license").font(.system(size: 17, weight: .bold))
                        Image(systemName: "arrow.right")
                    }
                }
                .buttonStyle(StationKeyStyle(primary: true, height: 50))
                .frame(maxWidth: narrow ? .infinity : 214)
                .accessibilityIdentifier("license.sign")
                .consoleHelp("Start this career at Ceres with the ship and balance shown here. · ⌘Return")
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(.horizontal, narrow ? 14 : 26)
        .padding(.vertical, narrow ? 12 : 16)
        .background(PortPalette.deepSteel.opacity(0.88))
    }

    private func sign() {
        focus = nil
        if case .rejected(let failure) = store.send(.signLicense(license)) {
            error = failure.message
        } else {
            store.guide.setEnabled(hints)
        }
    }
}

private struct RegistryChoice: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        let shape = ClippedPlate(cut: 5)
        configuration.label
            .foregroundStyle(selected ? PortPalette.keyLight : PortPalette.ink)
            .background(shape.fill(selected ? PortPalette.brass.opacity(0.11) : PortPalette.deepSteel.opacity(0.74)))
            .overlay { shape.stroke(selected ? PortPalette.brass : PortPalette.seam, lineWidth: selected ? 1.5 : 1) }
            .overlay(alignment: .top) {
                if selected { Rectangle().fill(PortPalette.keyLight).frame(width: 20, height: 3) }
            }
            .contentShape(Rectangle())
            .modifier(ConsoleLight(pressed: configuration.isPressed))
            .opacity(configuration.isPressed ? 0.66 : 1)
    }
}

extension CaptainOrigin {
    var symbol: String {
        switch self {
        case .beltRat: "mountain.2.fill"
        case .courier: "paperplane.fill"
        case .dockworker: "wrench.and.screwdriver.fill"
        case .corporate: "building.2.fill"
        case .ownName, .offWatch: "safari.fill"
        }
    }
}

struct CaptainPhoto: View {
    let portrait: CaptainPortrait
    let side: CGFloat

    var body: some View {
        Image(portrait.art.rawValue)
            .resizable().interpolation(.high)
            .frame(width: side, height: side)
            .accessibilityHidden(true)
    }
}

struct WorldBadge: View {
    let port: StationID
    let catalog: GameCatalog
    let size: CGFloat

    var body: some View {
        if let identity = catalog.stations[port]?.visualIdentity,
           let asset = identity.homeIconAssetName ?? identity.mapIconAssetName {
            Image(asset).resizable().interpolation(.high).scaledToFit()
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }
}

private struct Viewfinder: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        for x in [rect.minX, rect.maxX] {
            for y in [rect.minY, rect.maxY] {
                path.move(to: CGPoint(x: x, y: y + (y == rect.minY ? 15 : -15)))
                path.addLine(to: CGPoint(x: x, y: y))
                path.addLine(to: CGPoint(x: x + (x == rect.minX ? 15 : -15), y: y))
            }
        }
        return path
    }
}

/// The same Independent Wings pin marks the draft and the captain’s log.
struct RegistrySeal: View {
    var body: some View {
        Image(AssetManifest.independentWings.rawValue)
            .resizable().interpolation(.high).scaledToFit()
            .blendMode(.lighten)
            .accessibilityHidden(true)
    }
}

struct RegistryBackdrop: View {
    var body: some View {
        GeometryReader { proxy in
            Image(AssetManifest.ceresVault.rawValue).resizable().scaledToFill()
                .frame(width: proxy.size.width, height: proxy.size.height).clipped()
                .overlay {
                    LinearGradient(colors: [PortPalette.deepSteel.opacity(0.12), .black.opacity(0.6)],
                                   startPoint: .top, endPoint: .bottom)
                }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

struct RegistryPlate: View {
    var body: some View {
        let plate = ClippedPlate(cut: 14)
        plate.fill(LinearGradient(colors: [PortPalette.instrument, Color(red: 0.044, green: 0.077, blue: 0.107)],
                                  startPoint: .top, endPoint: .bottom))
            .shadow(color: .black.opacity(0.7), radius: 24, y: 10)
            .overlay { plate.stroke(PortPalette.secondaryInk.opacity(0.47), lineWidth: 1) }
    }
}
