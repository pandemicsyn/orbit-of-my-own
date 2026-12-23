import GameCore
import SpaceAudio
import SwiftUI

/// The berth, status strip and service keys stay put while the two work areas
/// scroll independently. In portrait a detail replaces the list in the same slot.
struct StationLayout: Equatable {
    let compact: Bool
    let sideBySide: Bool
    let berthWidth: CGFloat
    let berthHeight: CGFloat
    let overhead: CGFloat
    let instrumentHeight: CGFloat
    let keyHeight: CGFloat
    let radioWidth: CGFloat
    let radioHeight: CGFloat
    let canExpand: Bool
    let expanded: Bool
    let counter: Bool
    // Leave a 44-point touch target beside transient dispatch messages.
    var roomForCaptain: Bool { !folded && berthWidth - radioWidth >= 360 }
    var pictureHeight: CGFloat { berthHeight - radioHeight }
    // A three-line transmission, charter terms and load keys take about
    // 248 points stacked. A portrait strip puts them side by side.
    var pinDispatchKeys: Bool {
        guard !compact else { return false }
        return sideBySide ? radioHeight < 248 : radioWidth > 0 && berthHeight < 248
    }
    let folded: Bool
    let columnWidth: CGFloat
    let workHeight: CGFloat
    let short: Bool
    var extended: Bool { !compact && workHeight >= 510 }
    var tallDesk: Bool { sideBySide && !compact && workHeight >= 800 }

    // Keep room for the trade ticket and hold. At smaller interface scales
    // use the extra height to compare more destinations for the same load.
    var visibleBuyerCount: Int {
        guard tallDesk else { return 3 }
        return 3 + max(0, Int((workHeight - 920) / 72))
    }

    func marketRowHeight(goods: Int) -> CGFloat {
        if compact { return short ? 54 : 60 }
        if tallDesk {
            // Leave the header visible above the whole book when possible.
            // A larger catalog continues to scroll at a legible row height.
            return min(96, max(50, (workHeight - 51) / CGFloat(max(1, goods))))
        }
        return min(82, max(45, ((workHeight - 52) / 6).rounded(.down)))
    }

    init(size: CGSize, sizeClass: UserInterfaceSizeClass?, folded: Bool, largeText: Bool, topInset: CGFloat = 0,
         expand: Bool = false) {
        // A tall window can stack the berth above a two-column desk.
        let portrait = sizeClass != .compact && size.width >= 744 && size.height > size.width && size.height >= 843
        compact = largeText || (!portrait && PortLayoutPolicy.layout(
            horizontalSizeClass: sizeClass, containerWidth: size.width
        ) == .compact)
        canExpand = !compact && size.height >= 530
        expanded = canExpand && expand
        counter = expanded && !portrait
        let narrowSplit = compact && size.width >= 580 && size.height < 490
        // A short, wide Mac window would squash the dock into a strip.
        // Put the desk on the right once there is room for two full columns.
        let normalHeight = min(size.width * 0.44, size.height * 0.405, max(164, size.height - 454))
        let dispatchWidth = min(440, max(312, size.width * 0.337))
        let wideSplit = canExpand && !expanded && size.width >= 1_220 &&
            size.width - dispatchWidth > normalHeight * 3.15
        sideBySide = narrowSplit || wideSplit
        // Give very wide windows a more panoramic dock while keeping enough
        // width for both the list and the selected order.
        berthWidth = wideSplit ? min(max(size.width * 0.42, size.width - 1_460), size.width * 0.55, size.width - 820) :
            narrowSplit ? size.width * 0.38 : size.width
        self.folded = folded && compact && !sideBySide
        overhead = self.folded ? 0 : max(0, topInset)
        let contentWidth = sideBySide ? size.width - berthWidth : size.width
        columnWidth = compact ? min(72, max(34, (contentWidth * 0.112).rounded(.down))) :
            min(78, max(42, (contentWidth * 0.055).rounded(.down)))
        short = size.height < 720
        instrumentHeight = narrowSplit ? 45 : compact ? (short ? 50 : 55) : 62
        keyHeight = counter ? 0 : narrowSplit ? 51 : compact ? (short ? 59 : 64) : 67
        // Give the radio more room on shallow desks before stretching a vista.
        let wideRadio = min(510, size.width - 492, size.width - normalHeight * 3.2)
        radioWidth = compact || portrait || expanded || wideSplit ? 0 : max(dispatchWidth, wideRadio)
        radioHeight = wideSplit ? min(berthWidth < 520 ? 166 : 212, max(146, size.height - keyHeight - instrumentHeight - berthWidth / 2.1)) :
            portrait && !compact && !expanded ? 142 : 0
        if sideBySide {
            berthHeight = max(0, size.height - keyHeight - instrumentHeight)
        } else if self.folded {
            berthHeight = 54
        } else if compact {
            berthHeight = min(size.width * 0.60, size.height * 0.30, max(112, size.height - 510))
        } else if counter {
            berthHeight = size.height - instrumentHeight - (size.width < 1030 ? 127 : 85)
        } else if portrait {
            let ratio: CGFloat = expanded ? 0.67 : 0.427
            berthHeight = min(size.width * ratio + radioHeight, size.height - 454)
        } else {
            berthHeight = normalHeight
        }
        workHeight = max(0, size.height - keyHeight - instrumentHeight - (sideBySide ? 0 : berthHeight))
    }
}

struct ClippedPlate: Shape {
    var cut: CGFloat = 7
    func path(in rect: CGRect) -> Path {
        let edge = min(cut, min(rect.width, rect.height) / 2)
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX - edge, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + edge))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX + edge, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - edge))
        p.closeSubpath()
        return p
    }
}

struct InstrumentLabel: View {
    let label: String
    var tone: Color = PortPalette.secondaryInk
    init(_ label: String, tone: Color = PortPalette.secondaryInk) {
        self.label = label
        self.tone = tone
    }

    var body: some View {
        Text(label.uppercased())
            .font(.system(size: 11, weight: .bold, design: .monospaced)).tracking(0.8)
            .foregroundStyle(tone)
    }
}

/// Bevels are reserved for keys. Selected keys sit lower in their surrounds.
struct StationKeyStyle: ButtonStyle {
    var primary = false
    var selected = false
    var height: CGFloat = 44
    var expand = true

    @Environment(\.consoleSound) private var console
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed && enabled
        let brass = primary && enabled
        let face: [Color] = if brass {
            [PortPalette.keyLight, PortPalette.brass]
        } else if selected {
            [PortPalette.selected, PortPalette.deepSteel]
        } else {
            [PortPalette.keyTop, PortPalette.keyBase]
        }
        let plate = ClippedPlate(cut: 5)
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .multilineTextAlignment(.center)
            .padding(.horizontal, expand ? 8 : 5)
            .frame(maxWidth: expand ? .infinity : nil, minHeight: height)
            .foregroundStyle(brass ? PortPalette.actionInk : selected ? PortPalette.brass : PortPalette.ink)
            .background {
                plate.fill(LinearGradient(colors: face, startPoint: .top, endPoint: .bottom))
                    .shadow(color: .black.opacity(pressed ? 0 : 0.7), radius: 0.5, y: 1.5)
            }
            .overlay {
                plate.stroke(
                    LinearGradient(colors: [.white.opacity(brass ? 0.62 : 0.22), .white.opacity(0.06)],
                                   startPoint: .top, endPoint: .bottom), lineWidth: 1)
            }
            .contentShape(Rectangle())
            .modifier(ConsoleLight(brass: brass, pressed: pressed))
            .offset(y: pressed && !reduceMotion ? 1 : 0)
            .opacity(enabled ? (pressed ? 0.78 : 1) : 0.48)
            .onChange(of: pressed) { if pressed { console(STKey) } }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: pressed)
    }
}

/// Exclusive choices in an inset well, in place of a segmented control.
/// Labels of several words wrap to a second line before shrinking; a single
/// word only shrinks. With keyboard focus on a segment, Left and Right move
/// focus and Space selects, as in the system control. Each change sounds once.
struct Selector<Key: Hashable>: View {
    @Environment(\.consoleSound) private var console
    @Environment(\.colorSchemeContrast) private var contrast
    @FocusState private var focus: Key?
    let title: String?
    let choices: [Key]
    @Binding var selection: Key
    let key: ((Key) -> String)?
    let label: (Key) -> String

    init(_ title: String? = nil, choices: [Key], selection: Binding<Key>, key: ((Key) -> String)? = nil,
         label: @escaping (Key) -> String) {
        self.title = title
        self.choices = choices
        _selection = selection
        self.key = key
        self.label = label
    }

    /// The neighbouring choice, held at either end.
    static func neighbour(of current: Key, in choices: [Key], offset: Int) -> Key? {
        guard let index = choices.firstIndex(of: current) else { return choices.first }
        let next = min(choices.count - 1, max(0, index + offset))
        return next == index ? nil : choices[next]
    }

    var body: some View {
        let firm = contrast == .increased
        HStack(spacing: 0) {
            ForEach(Array(choices.enumerated()), id: \.element) { index, choice in
                let active = choice == selection
                // Seams beside the lit segment disappear into it.
                let seam = index > 0 && !active && choices[index - 1] != selection
                let text = label(choice)
                Button { choose(choice) } label: {
                    Text(text)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(text.contains(" ") ? 2 : 1).minimumScaleFactor(0.7)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 4)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .foregroundStyle(active ? PortPalette.ink : firm ? PortPalette.ink.opacity(0.86) : PortPalette.secondaryInk)
                        .background {
                            if active {
                                ClippedPlate(cut: 3)
                                    .fill(LinearGradient(colors: [PortPalette.selected, PortPalette.keyBase],
                                                         startPoint: .top, endPoint: .bottom))
                                    .overlay { ClippedPlate(cut: 3).stroke(.white.opacity(firm ? 0.5 : 0.14)) }
                            }
                        }
                        .overlay(alignment: .bottom) {
                            if active {
                                Rectangle().fill(PortPalette.brass).frame(height: firm ? 3 : 2).padding(.horizontal, 6)
                                    .shadow(color: firm ? .clear : PortPalette.brass.opacity(0.7), radius: 2)
                            }
                        }
                        .overlay(alignment: .leading) {
                            if seam {
                                Rectangle().fill(PortPalette.seam).frame(width: 1).padding(.vertical, 9)
                                    .accessibilityHidden(true)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.console)
                .focused($focus, equals: choice)
                .accessibilityAddTraits(active ? .isSelected : [])
                .modifier(SegmentIdentifier(identifier: key?(choice)))
            }
        }
        .padding(2)
        .instrumentWell(cut: 4)
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
            guard let focused = focus else { return .ignored }
            if let next = Self.neighbour(of: focused, in: choices, offset: press.key == .leftArrow ? -1 : 1) {
                focus = next
            }
            return .handled
        }
        .accessibilityElement(children: .contain)
        .modifier(GroupTitle(title: title))
    }

    private func choose(_ choice: Key) {
        if selection != choice { console() }
        selection = choice
    }
}

private struct SegmentIdentifier: ViewModifier {
    let identifier: String?
    func body(content: Content) -> some View {
        if let identifier { content.accessibilityIdentifier(identifier) } else { content }
    }
}

private struct GroupTitle: ViewModifier {
    let title: String?
    func body(content: Content) -> some View {
        if let title { content.accessibilityLabel(title) } else { content }
    }
}

struct WorkPane<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        ScrollView {
            content()
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct Workbench<List: View, Detail: View>: View {
    let compact: Bool
    var detailOpen = false
    @ViewBuilder var list: () -> List
    @ViewBuilder var detail: () -> Detail

    var body: some View {
        if compact {
            if detailOpen {
                detail().background(PortPalette.instrument)
            } else {
                list()
            }
        } else {
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    list().frame(width: (proxy.size.width * 0.545).rounded())
                    Rectangle().fill(PortPalette.seam).frame(width: 1)
                    detail().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .background(PortPalette.instrument)
                }
            }
        }
    }
}

struct SelectionRow: ViewModifier {
    let selected: Bool

    func body(content: Content) -> some View {
        content
            .background(selected ? PortPalette.selected : .clear)
            .overlay(alignment: .leading) {
                if selected { Rectangle().fill(PortPalette.brass).frame(width: 4) }
            }
            .overlay(alignment: .bottom) { DockRule() }
            .contentShape(Rectangle())
    }
}

struct PanelBack: View {
    let label: String
    let action: () -> Void
    var body: some View {
        BackKey(destination: label, action: action)
    }
}

struct ResourceGauge: View {
    let value: Int
    let capacity: Int
    let color: Color

    var body: some View {
        Canvas { context, size in
            let segments = min(28, max(6, Int(size.width / 7)))
            let gap: CGFloat = 2
            let stride = (size.width + gap) / CGFloat(segments)
            let amount = min(1, max(0, CGFloat(value) / CGFloat(max(1, capacity)))) * CGFloat(segments)
            for i in 0..<segments {
                var block = CGRect(x: CGFloat(i) * stride, y: 0, width: max(0, stride - gap), height: size.height)
                context.fill(Path(block), with: .color(PortPalette.emptyMeter))
                block.size.width *= min(1, max(0, amount - CGFloat(i)))
                context.fill(Path(block), with: .color(color))
            }
        }
        .frame(height: 5)
        .accessibilityHidden(true)
    }
}

struct StationInstruments: View {
    @Environment(\.openAccounts) private var accounts
    let dock: Dock
    let layout: StationLayout
    let service: (ShipService) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced
    private var density: Bool { layout.compact && !layout.sideBySide }
    private var hold: Int { dock.catalog.cargoUnitsUsed(by: dock.ship) }

    var body: some View {
        HStack(spacing: 0) {
            if !density {
                Button { service(.outfit) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "wrench.and.screwdriver.fill").font(.title3)
                            .foregroundStyle(PortPalette.secondaryInk)
                        VStack(alignment: .leading, spacing: 1) {
                            InstrumentLabel("Hull  \(dock.ship.condition)%")
                            Text(dock.ship.displayName).font(.system(size: 18, weight: .bold, design: .default))
                        }
                        disclosure
                    }
                    .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                }
                .consoleHelp("Preview upgrades and servicing for your active ship.")
                seam
            }
            Button { accounts.open() } label: {
                HStack(spacing: 9) {
                    if !density {
                        Image(systemName: "creditcard.fill").font(.title3).foregroundStyle(PortPalette.brass)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        InstrumentLabel("Balance")
                        Text(dock.state.player.credits.credits)
                            .font(.system(size: density ? 16 : 20, weight: .bold, design: .monospaced))
                            .foregroundStyle(PortPalette.brass)
                            .contentTransition(reduced ? .identity : .numericText())
                            .animation(reduced ? nil : .easeOut(duration: 0.18), value: dock.state.player.credits)
                    }
                    if !density { disclosure }
                }
                .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityHint("Open financial dashboard")
            .accessibilityIdentifier("balance.open")
            .help("Inspect cash flow, cargo value and savings goals. · ⌘L")
            seam
            meter("Hold", symbol: "shippingbox.fill", value: hold, limit: dock.ship.cargoCapacity,
                  color: hold >= dock.ship.cargoCapacity ? PortPalette.brass : PortPalette.good, page: .cargo)
            seam
            meter("Fuel", symbol: "fuelpump.fill", value: dock.ship.fuel, limit: dock.ship.fuelCapacity,
                  color: dock.ship.fuel * 5 < dock.ship.fuelCapacity ? PortPalette.warning : PortPalette.instrumentBlue,
                  page: .fuel)
        }
        .buttonStyle(.console)
        .lineLimit(1).minimumScaleFactor(0.7)
        .padding(.horizontal, density ? 0 : 12)
        .frame(maxWidth: .infinity, minHeight: layout.instrumentHeight, maxHeight: layout.instrumentHeight)
        .background(LinearGradient(colors: [PortPalette.keyBase, PortPalette.instrument],
                                   startPoint: .top, endPoint: .bottom))
        .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.23)).frame(height: 1) }
        .overlay(alignment: .bottom) { Rectangle().fill(.black).frame(height: 2) }
    }

    private var disclosure: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 11, weight: .bold)).foregroundStyle(PortPalette.brass)
            .accessibilityHidden(true)
    }

    private var seam: some View {
        HStack(spacing: 0) {
            Rectangle().fill(.black.opacity(0.65))
            Rectangle().fill(.white.opacity(0.12))
        }.frame(width: 2, height: layout.instrumentHeight * 0.62)
    }

    private func meter(_ name: String, symbol: String, value: Int, limit: Int, color: Color, page: ShipService) -> some View {
        Button { service(page) } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    if !density { Image(systemName: symbol).font(.callout).foregroundStyle(color) }
                    InstrumentLabel(name)
                    Spacer(minLength: 0)
                    Text("\(value)/\(limit)").font(.system(size: density ? 14 : 16, weight: .semibold, design: .monospaced))
                        .layoutPriority(1)
                    if !density { disclosure }
                }
                ResourceGauge(value: value, capacity: limit, color: color)
            }
            .frame(maxWidth: 205)
            .padding(.horizontal, density ? 11 : 22)
            .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("\(name), \(value) of \(limit)")
        .consoleHelp(page == .fuel ? "Open the fuel pump. Reserve is what remains after landing." :
                        "Inspect cargo, cost and available space. A single item may take several units.")
    }
}

struct StationKeys: View {
    @Environment(\.openBelt) private var openBelt
    @Environment(\.openOrders) private var openOrders
    let dock: Dock
    let tab: DockTab
    let layout: StationLayout
    @State private var asking: CabinIntent?

    var body: some View {
        // Portrait can fit the full desk, but eight horizontal key labels would truncate.
        let short = layout.compact || (!layout.sideBySide && layout.berthWidth < 980)
        let height = layout.keyHeight - (layout.compact && layout.sideBySide ? 7 : 14)
        let axis = short ? AnyLayout(VStackLayout(spacing: 3)) : AnyLayout(HStackLayout(spacing: 10))
        HStack(spacing: short ? 5 : 10) {
            ForEach(Array(DockTab.allCases.filter { $0 != .cabin || dock.seats > 0 }.enumerated()), id: \.element) { index, item in
                let selected = tab == item
                Button { dock.show(item) } label: {
                    axis {
                        Image(systemName: item.icon)
                            .font(.system(size: short ? 16 : 17, weight: .medium))
                        Text(item.rawValue)
                            .font(.system(size: short ? 12 : 16, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity, minHeight: height)
                    .overlay(alignment: .top) {
                        if selected {
                            Rectangle().fill(PortPalette.brass).frame(width: short ? 24 : 45, height: 3)
                                .shadow(color: PortPalette.brass.opacity(0.75), radius: 3)
                        }
                    }
                }
                .buttonStyle(StationKeyStyle(selected: selected, height: height))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .consoleHelp(item.help)
                .keyboardShortcut(KeyEquivalent(item == .cabin ? "c" : Character("\(item == .hangar ? 6 : index + 1)")),
                                  modifiers: item == .cabin ? [.command, .shift] : .command)
                .accessibilityIdentifier("dock.\(item.rawValue.lowercased())")
            }
            if !layout.compact, dock.port == dock.catalog.belt?.hub {
                Button { openBelt() } label: {
                    axis {
                        Image(systemName: "circle.hexagongrid")
                            .font(.system(size: short ? 16 : 17, weight: .medium))
                        Text("Belt")
                            .font(.system(size: short ? 12 : 16, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity, minHeight: height)
                }
                .buttonStyle(StationKeyStyle(height: height))
                .keyboardShortcut("b", modifiers: .command)
                .accessibilityIdentifier("dock.belt")
                .consoleHelp("Inspect local supply runs and the next ore claim. · ⌘B")
            }
            let assigned = dock.state.orders.active != nil
            Button {
                if assigned { openOrders(.desk) }
                // In Cabin, the same step as Review flight.
                else { dock.openPlan(from: dock.cabinOpen ? dock.cabinIntent : nil) { asking = $0 } }
            } label: {
                axis {
                    Image(systemName: "point.topleft.down.to.point.bottomright.curvepath.fill")
                        .font(.system(size: 17, weight: .semibold))
                    Text(assigned ? "Orders" : layout.compact || dock.seats > 0 ? "Flight" : "Plan flight")
                        .font(.system(size: short ? 12 : 16, weight: .bold))
                }.frame(maxWidth: .infinity)
            }
            .buttonStyle(StationKeyStyle(primary: !dock.guidingDispatch, height: height))
            .accessibilityLabel(assigned ? "Review orders" : "Plan flight")
            .keyboardShortcut("5", modifiers: .command)
            .accessibilityIdentifier("dock.plan")
            .modifier(CabinSuggestionPrompt(dock: dock, asking: $asking))
            .consoleHelp(assigned ? "Review the orders controlling this ship. · ⌘5" :
                            "Open your voyage plan. Compare routes, fuel and arrival times before departing. · ⌘5")
        }
        .lineLimit(1).minimumScaleFactor(0.75)
        .padding(.horizontal, short ? 7 : 18)
        .frame(maxWidth: .infinity, minHeight: layout.keyHeight, maxHeight: layout.keyHeight)
        .background(PortPalette.deepSteel)
        .overlay(alignment: .top) { DockRule() }
    }
}
