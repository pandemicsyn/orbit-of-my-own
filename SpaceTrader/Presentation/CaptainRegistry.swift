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
    @State private var paperwork: CGFloat = 0
    @State private var chrome = (top: CGFloat(0), bottom: CGFloat(0))
    @State private var livesHeight: CGFloat = 0
    @State private var atEnd = false
    @State private var openings = OpeningJobs()
    @State private var error: String?
    @FocusState private var focus: Field?
    @FocusState private var lifeFocus: CaptainOrigin?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Lands VoiceOver on the first dispatch after the header jump, whose key goes away at the end.
    @AccessibilityFocusState private var dispatchFocus: Bool

    /// Shared by the portrait picker and the short-window fit above it.
    private static let pickerSpacing: CGFloat = 13
    private static let keyGap: CGFloat = 6
    private static let paperworkEnd = "license.paperworkEnd"
    private static func keySide(column: CGFloat) -> CGFloat { ((column - keyGap * 4) / 5).rounded(.down) }
    private enum Field { case name, callsign }

    init(store: GameStore, registry: MerchantRegistry, captains: CaptainLibrary?, openCaptains: @escaping () -> Void) {
        self.store = store
        self.registry = registry
        self.captains = captains
        self.openCaptains = openCaptains
        _draft = State(initialValue: registry.draft())
        _hints = State(initialValue: store.guide.offerOnSigning)
    }

    private var earthOnly: Bool { draft.origin == .offWatch }
    /// The office's own normalization, so the homeworld shown is the one signed.
    private var license: CaptainLicense { (try? registry.newCareer(draft)) ?? draft }
    private var starter: ShipState? { store.state.startingShip(for: draft.origin, in: store.catalog) }
    private var wallet: Int { balance(for: draft.origin) }
    private func balance(for origin: CaptainOrigin) -> Int { store.state.player.credits + origin.workingCapital }

    var body: some View {
        GeometryReader { proxy in
            let narrow = proxy.size.width < 710
            let short = proxy.size.height < 900
            let width = min(984, max(260, proxy.size.width - (narrow ? 20 : proxy.size.width < 840 ? 32 : 70)))
            let inset: CGFloat = narrow ? 14 : width < 830 ? 18 : 26
            let photo = min(short ? 236 : 304, narrow ? min(256, width - 2 * inset) : max(short ? 220 : 246, (width * 0.315).rounded()))
            let returning = captains?.returnTo != nil
            let margin: CGFloat = narrow || returning || short ? 10 : 18
            let papers: CGFloat = (width < 930 ? 1_120 : 1_050) + (returning ? 60 : 0)
            // The header, Cancel and the Sign footer stay on the plate. Only
            // the paperwork between them scrolls, and only when it must.
            // If even 160pt of paperwork doesn't fit between them (a small
            // window with Cancel, a notice and an error), the whole plate
            // scrolls instead, so neither the header nor Sign is ever cut off.
            let room = max(0, proxy.size.height - 2 * margin)
            let fit = room - chrome.top - chrome.bottom
            let cramped = paperwork > 0 && fit < min(160, paperwork)
            let scroll: CGFloat? = paperwork > 0 ? (cramped ? paperwork : min(paperwork, fit)) : nil
            // On a short, wide window only the featured portrait shrinks, so
            // the ten portrait keys keep their size and sit above the footer
            // on first view. The column width, and so each key, is unchanged.
            // Below the lives row: the rule, the row padding, the picker's two
            // gaps, its label and both rows of keys, plus a little air. When
            // all of that fits, the portrait keeps its full size.
            let rowPad: CGFloat = returning || short ? 14 : inset
            let keys = Self.keySide(column: photo) * 2 + Self.keyGap
            let below = 1 + rowPad + 2 * Self.pickerSpacing + 16 + keys + 12
            let featured = !narrow && !cramped && livesHeight > 0 ?
                max(72, min(photo, (fit - livesHeight - below).rounded(.down))) : photo
            let overflowing = !cramped && scroll.map { $0 < paperwork } == true
            ScrollView(cramped ? .vertical : []) {
                VStack(spacing: 0) {
                    VStack(spacing: 0) {
                        header(width: width, short: short)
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
                            .padding(.horizontal, inset).padding(.vertical, short ? 6 : 8)
                        }
                        if let notice = store.persistenceNotice {
                            PersistenceNotice(notice: notice, dismiss: store.dismissPersistenceNotice)
                        }
                        DockRule()
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { chrome.top = $0 }
                    ScrollView {
                        ScrollViewReader { reader in
                            VStack(spacing: 0) {
                                if !narrow, proxy.size.height >= max(910, papers + 200),
                                   let station = store.catalog.stations[registry.ceres],
                                   let starter, let hull = store.catalog.hulls[starter.hull] {
                                    BerthPanorama(station: station, asset: hull.asset,
                                                  state: store.state, ship: starter)
                                        .frame(maxWidth: .infinity)
                                        .frame(height: min(width * 0.405, proxy.size.height - papers))
                                        .clipped()
                                        .allowsHitTesting(false)
                                        .accessibilityHidden(true)
                                    DockRule()
                                }
                                // While the paperwork runs past the footer, the lives
                                // header offers a jump to its end in place of "Choose one".
                                let more: (() -> Void)? = overflowing && !atEnd ? {
                                    // Jump immediately so VoiceOver can follow the dispatch
                                    // even when the window receives no animation frames.
                                    reader.scrollTo(Self.paperworkEnd, anchor: .bottom)
                                    dispatchFocus = true
                                } : nil
                                lives(width: width, inset: inset, short: short, more: more)
                                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { livesHeight = $0 }
                                DockRule()
                                let layout = narrow ? AnyLayout(VStackLayout(spacing: 21)) :
                                    AnyLayout(HStackLayout(alignment: short || featured < photo ? .top : .center, spacing: inset))
                                layout {
                                    portraitPicker(size: photo, featured: featured, narrow: narrow)
                                    if !narrow { Rectangle().fill(PortPalette.seam).frame(width: 1) }
                                    credentials(compact: width < 895)
                                }
                                .padding(.horizontal, inset)
                                .padding(.vertical, rowPad)
                                Color.clear.frame(height: 0).id(Self.paperworkEnd)
                            }
                            // Flexible, so a legacy scroller never covers the trailing edge.
                            .frame(maxWidth: .infinity)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { paperwork = $0 }
                        }
                    }
                    .frame(height: scroll)
                    .scrollDismissesKeyboard(.interactively)
                    .scrollBounceBehavior(.basedOnSize)
                    .scrollIndicators(overflowing ? .visible : .automatic)
                    // Starts false, so an overflowing first view offers the jump
                    // before any scroll callback arrives.
                    .onScrollGeometryChange(for: Bool.self) { geometry in
                        geometry.contentOffset.y + geometry.containerSize.height >= geometry.contentSize.height - 12
                    } action: { _, end in atEnd = end }
                    .accessibilityIdentifier("license.paperwork")
                    VStack(spacing: 0) {
                        DockRule()
                        if let error {
                            Label(error, systemImage: "exclamationmark.triangle.fill")
                                .font(.callout.weight(.medium)).foregroundStyle(PortPalette.warning).padding(9)
                        }
                        footer(narrow: narrow, width: width, short: short)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { chrome.bottom = $0 }
                }
                .frame(width: width)
                // Until the paperwork is measured, cap the plate at the window.
                .frame(maxHeight: scroll == nil ? room : nil)
                .clipShape(ClippedPlate(cut: 14))
                .background(RegistryPlate())
                .padding(.vertical, cramped ? margin : 0)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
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

    private func header(width: CGFloat, short: Bool) -> some View {
        let title = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? ProcessInfo.processInfo.processName
        let narrow = width < 825
        let stacked = width < 495
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 9)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            HStack(spacing: narrow ? 10 : 16) {
                RegistrySeal().frame(width: narrow ? 39 : short ? 48 : 56, height: narrow ? 39 : short ? 48 : 56)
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
                .consoleHelp("Draw a different name, callsign, portrait, homeworld and one of the three lives.")
            }
        }
        .padding(.horizontal, narrow ? 14 : 26)
        .padding(.vertical, narrow || short ? 12 : 18)
        .background(LinearGradient(colors: [PortPalette.selected.opacity(0.65), PortPalette.instrument],
                                   startPoint: .leading, endPoint: .trailing))
    }

    private func portraitPicker(size: CGFloat, featured: CGFloat, narrow: Bool) -> some View {
        let gap = Self.keyGap
        let side = Self.keySide(column: size)
        return VStack(spacing: Self.pickerSpacing) {
            ZStack {
                CaptainPhoto(portrait: draft.portrait, side: narrow ? min(size, 208) : featured)
                Viewfinder().stroke(PortPalette.keyLight, lineWidth: 2).padding(9)
            }
            .fixedSize()
            .overlay { Rectangle().strokeBorder(PortPalette.brass.opacity(0.65)) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(draft.portrait.description)
            .accessibilityAddTraits(.isImage)
            .accessibilityIdentifier("license.photo")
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
            life(compact: compact)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func entry(_ title: String, field: Field, value: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            InstrumentLabel(title)
            TextField(title, text: value)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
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

    /// Three equal cards. Each shows the ship, the money on signing and the
    /// edge that comes with that life. The detail beside the portrait follows
    /// the selected card.
    private func lives(width: CGFloat, inset: CGFloat, short: Bool, more: (() -> Void)?) -> some View {
        let stacked = width < 700
        let compact = width < 895
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 8)) :
            AnyLayout(HStackLayout(alignment: .top, spacing: compact ? 8 : 12))
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 10) {
                    InstrumentLabel("Three lives at Ceres")
                    Rectangle().fill(PortPalette.seam).frame(height: 1)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(more == nil ? "Three lives at Ceres, Choose one" : "Three lives at Ceres")
                .accessibilityAddTraits(.isHeader)
                // The row keeps the height of "Choose one" either way, so the
                // jump never pushes the portrait keys toward the footer.
                ZStack(alignment: .trailing) {
                    Text("Choose one")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(PortPalette.secondaryInk)
                        .opacity(more == nil ? 1 : 0)
                        .accessibilityHidden(true)
                    if let more {
                        Button(action: more) {
                            HStack(spacing: 5) {
                                Text("View first dispatch")
                                Image(systemName: "arrow.down").font(.system(size: 10, weight: .bold))
                            }
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(PortPalette.keyLight)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .overlay { ClippedPlate(cut: 5).stroke(PortPalette.brass.opacity(0.7)) }
                        }
                        .buttonStyle(.console)
                        .padding(.vertical, -3)
                        .fixedSize()
                        .accessibilityLabel("View first dispatch")
                        .accessibilityIdentifier("license.viewDispatch")
                        .consoleHelp("Scroll to the story, who will write to you, and the first dispatch.")
                        .transition(.opacity)
                    }
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: more == nil)
            }
            layout {
                ForEach(CaptainOrigin.newCareers, id: \.self) { origin in
                    lifeCard(origin, compact: compact, stacked: stacked, short: short)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            // Focus follows the selection so Space never re-selects the card left behind.
            .onMoveCommand { direction in
                let lives = CaptainOrigin.newCareers
                let index = lives.firstIndex(of: lifeFocus ?? draft.origin) ?? 0
                let next = switch direction {
                case .left, .up: lives[max(0, index - 1)]
                case .right, .down: lives[min(lives.count - 1, index + 1)]
                default: draft.origin
                }
                draft.origin = next
                if lifeFocus != nil { lifeFocus = next }
            }
        }
        .padding(.horizontal, inset)
        .padding(.vertical, compact || short ? 12 : 16)
    }

    private func lifeCard(_ origin: CaptainOrigin, compact: Bool, stacked: Bool, short: Bool) -> some View {
        let chosen = draft.origin == origin
        let ship = store.state.startingShip(for: origin, in: store.catalog)
        let hull = ship.flatMap { store.catalog.hulls[$0.hull] }
        let money = balance(for: origin)
        let shipName = hull.map { "\($0.builder.rawValue) \($0.displayName)" } ?? "Starter ship"
        return Button { draft.origin = origin } label: {
            let art = Group {
                if let ship, let hull {
                    ShipPortrait(finish: ShipFinish(hull, ship: ship))
                        .frame(width: stacked ? 96 : nil, height: stacked ? 58 : compact || short ? 60 : 80)
                        .frame(maxWidth: stacked ? 96 : .infinity)
                        .id(hull.id)
                }
            }
            let words = VStack(alignment: .leading, spacing: compact ? 5 : 7) {
                HStack(alignment: .center, spacing: 7) {
                    Image(systemName: origin.symbol).font(.system(size: compact ? 14 : 16, weight: .semibold))
                        .frame(width: compact ? 22 : 26, height: 20)
                    Text(origin.title)
                        .font(.system(size: compact ? 17 : 20, weight: .heavy).width(.condensed))
                        .lineLimit(1).minimumScaleFactor(0.72)
                    Spacer(minLength: 0)
                    Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(chosen ? PortPalette.keyLight : PortPalette.secondaryInk)
                }
                Text(origin.epithet)
                    .font(.system(size: compact ? 12 : 13, weight: .medium))
                    .foregroundStyle(PortPalette.secondaryInk)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                if !stacked { art }
                if let hull {
                    HStack(spacing: 6) {
                        BuilderMark(builder: hull.builder).frame(width: 18, height: 12)
                        Text(shipName).font(.system(size: compact ? 12 : 13, weight: .bold))
                            .foregroundStyle(PortPalette.ink)
                            .lineLimit(1).minimumScaleFactor(0.72)
                    }
                }
                let terms = compact && !stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) :
                    AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
                terms {
                    Text(money.credits)
                        .font(.system(size: compact ? 13 : 14, weight: .bold, design: .monospaced))
                        .foregroundStyle(PortPalette.keyLight)
                    if !compact || stacked { Spacer(minLength: 0) }
                    Label(origin.edge, systemImage: "plus.diamond.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(PortPalette.good)
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            HStack(alignment: .center, spacing: 10) {
                if stacked { art }
                words
            }
            .padding(.horizontal, compact ? 10 : 13)
            .padding(.top, compact ? 10 : 13)
            .padding(.bottom, compact ? 9 : 11)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .contentShape(Rectangle())
        }
        .buttonStyle(RegistryChoice(selected: chosen))
        .focused($lifeFocus, equals: origin)
        .accessibilityLabel(origin.title)
        .accessibilityValue("\(origin.epithet). \(shipName). Opening balance \(money.credits). \(origin.benefit).")
        .accessibilityHint("Selects this life for your license.")
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier("license.origin.\(origin.rawValue)")
        .consoleHelp("\(origin.title): \(shipName), \(money.credits) on signing. \(origin.benefit).")
    }

    /// The selected life in full: history, the people who will write and
    /// the first dispatch waiting at Ceres.
    private func life(compact: Bool) -> some View {
        let origin = draft.origin
        return VStack(alignment: .leading, spacing: compact ? 11 : 13) {
            HStack(spacing: 10) {
                InstrumentLabel(origin.title)
                Rectangle().fill(PortPalette.seam).frame(height: 1)
            }
            .accessibilityAddTraits(.isHeader)
            Text(origin.story)
                .font(.system(size: compact ? 15 : 16))
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("license.story")
            detail("envelope.fill", title: "Who will write", tone: PortPalette.keyLight) {
                Text(origin.circle).font(.system(size: 14, weight: .bold))
                Text(origin.promise).font(.system(size: 14))
                    .foregroundStyle(PortPalette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityIdentifier("license.circle")
            detail("plus.diamond.fill", title: "Your edge", tone: PortPalette.good) {
                Text(origin.benefit).font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(PortPalette.good)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityIdentifier("license.benefit")
            if let offer = openings.offer(for: origin, store: store, registry: registry) {
                let lane = offer.lane
                let route = "\(store.catalog.portName(lane.origin)) → \(store.catalog.portName(lane.destination))"
                let rider = lane.passenger.map { " · \($0.name) aboard" } ?? ""
                let rate = offer.premiums.isEmpty ? "" : ", \(offer.premiumDescription) included,"
                detail("shippingbox.fill", title: "First dispatch", tone: PortPalette.brass) {
                    Text("\(lane.name)  ·  \(route)").font(.system(size: 14, weight: .bold))
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    Text("\(lane.quantity) \(store.catalog.good(lane.commodity))\(rider) · deliver within \(lane.days) days")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(PortPalette.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Pays \(lane.payment.credits)\(rate) before early-delivery bonuses")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(PortPalette.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityIdentifier("license.dispatch")
                .accessibilityFocused($dispatchFocus)
            }
        }
    }

    private func detail(_ symbol: String, title: String, tone: Color,
                        @ViewBuilder content: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(tone)
                .frame(width: 16)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                InstrumentLabel(title)
                content()
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func footer(narrow: Bool, width: CGFloat, short: Bool) -> some View {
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
                    .toggleStyle(.console)
                    .font(.callout.weight(.semibold))
                    .fixedSize(horizontal: !narrow, vertical: true)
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
        .padding(.vertical, narrow || short ? 10 : 16)
        .background(PortPalette.deepSteel.opacity(0.88))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Signing")
        .accessibilityIdentifier("license.footer")
    }

    private func sign() {
        focus = nil
        if case .rejected(let failure) = store.signNewCareer(draft) {
            error = failure.message
        } else {
            store.guide.setEnabled(hints)
        }
    }
}

/// The opening job for each life, as the engine posts it: a sample license
/// signed on a scratch copy of the unsigned state. Nothing is saved, the
/// clock and the live draft are untouched, and each origin is priced once.
@MainActor
private final class OpeningJobs {
    /// Only signing is accepted before a license, and unsigned states are
    /// never checkpointed, so the board a sample signing posts can only
    /// change with a different store or berth, or a moved clock.
    private struct Desk: Equatable {
        let store: ObjectIdentifier
        let time: GameTime
        let seed: UInt64?
        let ship: ShipID?
    }
    private var offers: [CaptainOrigin: FreightOffer?] = [:]
    private var desk: Desk?

    func offer(for origin: CaptainOrigin, store: GameStore, registry: MerchantRegistry) -> FreightOffer? {
        let state = store.state
        let current = Desk(store: ObjectIdentifier(store), time: state.currentTime, seed: state.worldSeed,
                           ship: state.player.boardedShip?.id)
        if desk != current {
            desk = current
            offers = [:]
        }
        if let known = offers[origin] { return known }
        let offer = registry.sampleLicense(for: origin).flatMap { sample -> FreightOffer? in
            let signed = store.preview(.signLicense(sample))
            return signed.result.wasAccepted ? signed.state.firstDispatch(in: store.catalog) : nil
        }
        offers[origin] = offer
        return offer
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
        case .ownName: "signature"
        case .offWatch: "binoculars.fill"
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
