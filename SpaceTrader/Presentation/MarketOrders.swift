import GameCore
import SwiftUI

extension GameCatalog {
    var orderGoods: [CommodityID] { commodities.keys.sorted { good($0) < good($1) } }
    var orderPorts: [StationID] {
        stations.keys.sorted {
            let first = stations[$0].flatMap { bodies[$0.body]?.orbit.semiMajorAxisAU } ?? 0
            let second = stations[$1].flatMap { bodies[$0.body]?.orbit.semiMajorAxisAU } ?? 0
            return first == second ? $0.rawValue < $1.rawValue : first < second
        }
    }
}

private struct CargoChoice: View {
    let catalog: GameCatalog
    let item: CommodityID
    var ship: ShipState? = nil
    let select: (CommodityID) -> Void

    var body: some View {
        HStack(spacing: 12) {
            CommodityIcon(id: item, size: 52)
            OrderMenu("Cargo", text: catalog.good(item), key: "orders.commodity") {
                ForEach(catalog.orderGoods, id: \.self) { id in
                    Button(catalog.good(id)) { select(id) }
                        .disabled(ship.map { !catalog.hasStorage(for: id, in: $0.configuration.bay) } ?? false)
                }
            }
        }
    }
}

struct LimitPurchaseDesk: View {
    let store: GameStore
    let ticket: MarketTicket
    let revision: LimitOrder?
    let narrow: Bool
    let approve: (TradeInstruction) -> Void
    @State private var item: CommodityID
    @State private var count: Int
    @State private var ceiling = 1
    @State private var cap = 1
    @State private var capPinned = false
    @State private var days = 90

    init(store: GameStore, ticket: MarketTicket, narrow: Bool, revision: LimitOrder?, approve: @escaping (TradeInstruction) -> Void) {
        self.store = store
        self.ticket = ticket
        self.revision = revision
        self.narrow = narrow
        self.approve = approve
        _item = State(initialValue: ticket.item)
        _count = State(initialValue: max(1, ticket.count))
    }

    private var catalog: GameCatalog { store.catalog }
    private var state: GameState { store.state }
    private var book: MarketPricing? {
        guard let port = state.player.currentStation else { return nil }
        return try? state.pricing(at: port, for: item, catalog: catalog)
    }
    private var quote: OrderQuote? { try? book?.order(.buy, commodity: item, quantity: count) }
    private var capacity: Int {
        guard let ship = state.player.boardedShip, let good = catalog.commodities[item] else { return 0 }
        return catalog.availableVolume(on: ship, for: item) / good.cargoUnitsPerItem
    }
    private var fillNow: Bool {
        guard let quote else { return false }
        return quote.lastUnitPrice <= ceiling && quote.total <= cap && quote.total <= state.player.credits && capacity >= count
    }

    var body: some View {
        OrderColumns(narrow: narrow) {
            VStack(alignment: .leading, spacing: 15) {
                InstrumentLabel("Local exchange", tone: PortPalette.keyLight)
                if let port = state.player.currentStation {
                    HStack(spacing: 10) {
                        WorldBadge(port: port, catalog: catalog, size: 40)
                        Text(catalog.stations[port]?.displayName ?? catalog.portName(port))
                            .font(.system(size: 23, weight: .heavy).width(.condensed))
                    }
                }
                CargoChoice(catalog: catalog, item: item, ship: state.player.boardedShip) { next in
                    item = next
                    count = 1
                    suggest()
                }
                AccountLine("Available now", (book?.listing.stock ?? 0).itemCount)
                AccountLine("First unit", book?.ask?.credits ?? "Sold out")
                AccountLine("Last unit", quote?.lastUnitPrice.credits ?? "—")
                AccountLine("Full order", quote?.total.credits ?? "No quote")
                DockRule()
                AccountLine("Room aboard", capacity.itemCount)
                AccountLine("Available cash", state.player.credits.credits)
                if let quote {
                    Button("Use current quote") {
                        ceiling = quote.lastUnitPrice
                        cap = quote.total
                        capPinned = false
                    }.buttonStyle(StationKeyStyle()).accessibilityIdentifier("orders.useQuote")
                        .consoleHelp("Set limits from the current market quote.")
                }
            }
        } right: {
            VStack(alignment: .leading, spacing: 15) {
                InstrumentLabel("One-time purchase", tone: PortPalette.keyLight)
                Text("Buy \(count) × \(catalog.good(item))")
                    .font(.system(size: 25, weight: .heavy).width(.condensed))
                OrderNumber(title: "Quantity", detail: "Buy in full", value: count, bounds: 1...max(1, capacity),
                            key: "limit.quantity") { next in
                    count = next
                    if !capPinned { cap = min(999_999, ceiling * count) }
                }
                OrderNumber(title: "Unit ceiling", detail: "Every item, in credits", value: ceiling,
                            bounds: 1...999_999, key: "limit.price") { next in
                    ceiling = next
                    if !capPinned { cap = min(999_999, ceiling * count) }
                }
                .portHint(.limit(ceiling: ceiling, cap: cap, paused: state.isPaused, fillNow: fillNow))
                OrderNumber(title: "Maximum spend", detail: "Total credits", value: cap, bounds: 1...999_999,
                            step: 5, key: "limit.cap") { new in
                    cap = new
                    capPinned = true
                }
                OrderNumber(title: "Days to wait", detail: "Through \(GameTimeText.day(state.currentTime.addingDays(days)))",
                            value: days, bounds: 1...TradeInstruction.maximumBuyDays, step: 5, key: "limit.days") { days = $0 }
                DockRule()
                Label(status, systemImage: fillNow ? "checkmark.circle.fill" : "clock")
                    .font(.body.bold()).foregroundStyle(fillNow ? PortPalette.good : PortPalette.keyLight)
                Text("Keep this ship at port. Check the entire order now and at each market change. Pause when filled, expired or unable to pay.").orderHint()
                Button(state.isPaused ? "Queue limit buy" : fillNow ? "Buy now and pause" : "Place limit buy") {
                    guard let port = state.player.currentStation else { return }
                    let buy = PurchaseLimit(item: item, quantity: count, unitCeiling: ceiling)
                    approve(.purchase(.init(station: port, buy: buy, maximumSpend: cap, through: state.currentTime.addingDays(days))))
                }.buttonStyle(StationKeyStyle(primary: true)).disabled(count > capacity)
                    .accessibilityIdentifier("limit.approve")
                    .consoleHelp(count > capacity ? "Only \(capacity) fit in the hold. Reduce the quantity or free some space." :
                                    state.isPaused ? "Authorize this purchase. The first check runs when you resume." :
                                    "Authorize an automatic purchase up to both limits. It can fill immediately.")
                if state.isPaused { Text("The first check runs when you resume.").orderHint() }
            }
        }
        .onAppear {
            if let revision {
                item = revision.buy.item
                count = revision.buy.quantity
                ceiling = revision.buy.unitCeiling
                cap = revision.maximumSpend
                capPinned = true
            } else {
                count = max(1, min(ticket.count, capacity))
                suggest()
            }
        }
    }

    private var status: String {
        if let storage = catalog.commodities[item]?.storage {
            guard catalog.hasStorage(for: item, in: state.player.boardedShip?.configuration.bay) else {
                return storage.title + " tanks required. Choose another cargo."
            }
            if capacity < count { return "Free tank space first." }
        }
        if capacity < count { return "Free hold space first." }
        guard let quote else { return "Waiting for enough stock." }
        if quote.lastUnitPrice > ceiling { return "Waiting for a lower unit price." }
        if quote.total > cap { return "Waiting for the full load to fit your cap." }
        if quote.total > state.player.credits { return "Insufficient cash. This order would stop." }
        return "Ready to fill for \(quote.total.credits)"
    }

    private func suggest() {
        capPinned = false
        ceiling = max(1, (quote?.lastUnitPrice ?? book?.ask ?? book?.rule.basePrice ?? 1) - 1)
        cap = min(999_999, count * ceiling)
    }
}

struct MarketWatches: View {
    let store: GameStore
    let narrow: Bool
    let send: (GameCommand) -> Void
    @State private var watch: PriceWatch

    init(store: GameStore, ticket: MarketTicket, initial: PriceWatch?, narrow: Bool, send: @escaping (GameCommand) -> Void) {
        self.store = store
        self.narrow = narrow
        self.send = send
        let state = store.state
        let port = state.player.currentStation ?? state.activeJourney?.destination ?? state.passage?.ticket.destination
        let station = port ?? store.catalog.orderPorts[0]
        let book = try? state.pricing(at: station, for: ticket.item, catalog: store.catalog)
        let key = PriceWatch(station: station, item: ticket.item, side: ticket.side, target: Self.defaultPrice(book, ticket.side))
        _watch = State(initialValue: initial ?? state.orders.watches.first(where: { $0.id == key.id }) ?? key)
    }

    private var catalog: GameCatalog { store.catalog }
    private var active: [PriceWatch] { store.state.orders.watches }
    private var editing: Bool { active.contains { $0.id == watch.id } }
    private func book(_ port: StationID) -> MarketPricing? {
        try? store.state.pricing(at: port, for: watch.item, catalog: catalog)
    }

    private static func defaultPrice(_ book: MarketPricing?, _ side: OrderSide) -> Int {
        let base = book?.rule.basePrice ?? 1
        return side == .buy ? max(1, (book?.ask ?? base) - 1) : (book?.bid ?? base) + 1
    }

    private func suggest() {
        watch.target = active.first(where: { $0.id == watch.id })?.target ?? Self.defaultPrice(book(watch.station), watch.side)
    }

    private var triggers: Bool {
        guard let price = book(watch.station) else { return false }
        return watch.side == .buy ? (price.ask ?? Int.max) <= watch.target : (price.bid ?? -1) >= watch.target
    }

    var body: some View {
        OrderColumns(narrow: narrow) {
            VStack(alignment: .leading, spacing: 12) {
                InstrumentLabel("Market prices · per unit", tone: PortPalette.keyLight)
                CargoChoice(catalog: catalog, item: watch.item) { watch.item = $0; suggest() }
                HStack {
                    InstrumentLabel("Station")
                    Spacer()
                    InstrumentLabel("Ask").frame(width: 65, alignment: .trailing)
                    InstrumentLabel("Bid").frame(width: 65, alignment: .trailing)
                }.padding(.horizontal, 8)
                VStack(spacing: 1) {
                    ForEach(catalog.orderPorts, id: \.self) { port in
                        let here = book(port)
                        Button {
                            watch.station = port
                            suggest()
                        } label: {
                            HStack(spacing: 6) {
                                WorldBadge(port: port, catalog: catalog, size: 31)
                                Text(catalog.portName(port)).font(.system(size: 15, weight: .semibold))
                                    .lineLimit(1).minimumScaleFactor(0.8)
                                Spacer(minLength: 0)
                                Text(here?.ask.map(String.init) ?? "—").frame(width: 65, alignment: .trailing)
                                Text(here?.bid.map(String.init) ?? "—").frame(width: 65, alignment: .trailing)
                                    .foregroundStyle(PortPalette.good)
                            }
                            .font(.system(size: 15, weight: .medium, design: .monospaced))
                            .padding(.horizontal, 8).frame(minHeight: 49)
                            .modifier(SelectionRow(selected: port == watch.station))
                        }.buttonStyle(.console)
                            .accessibilityIdentifier("watch.\(port.rawValue)")
                    }
                }
            }
        } right: {
            VStack(alignment: .leading, spacing: 15) {
                InstrumentLabel("Price alert", tone: PortPalette.keyLight)
                Text("\(catalog.good(watch.item)) at \(catalog.portName(watch.station))")
                    .font(.system(size: 25, weight: .heavy).width(.condensed))
                Selector(choices: [OrderSide.buy, .sell],
                         selection: Binding(get: { watch.side }, set: { watch.side = $0; suggest() })) {
                    $0 == .buy ? "Ask falls to" : "Bid rises to"
                }
                OrderNumber(title: "\(watch.comparison) \(watch.target.credits)", detail: "First unit", value: watch.target,
                            bounds: 1...999_999, key: "watch.price") { watch.target = $0 }
                Text(triggers ? "This price is already available. You’ll see a report immediately."
                     : "One in-game notice when the price is reached, including while away. A watch never places a trade.").orderHint()
                Button(editing ? "Update price alert" : "Set price alert") { send(.watch(watch)) }
                    .buttonStyle(StationKeyStyle(primary: true)).accessibilityIdentifier("watch.save")
                    .consoleHelp("Save an alert. The game will report a matching price without buying or selling.")
                DockRule()
                InstrumentLabel("Watching · \(active.count) / \(CaptainOrders.maximumWatches)")
                if active.isEmpty { Text("No active alerts. Triggered prices go to the order log.").orderHint() }
                ForEach(active) { tracked in
                    HStack(spacing: 10) {
                        Button { watch = tracked } label: {
                            HStack(spacing: 10) {
                                CommodityIcon(id: tracked.item, size: 34)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("\(catalog.portName(tracked.station)) · \(catalog.good(tracked.item))").font(.callout.bold())
                                    Text("\(tracked.comparison) \(tracked.target.credits)").orderHint()
                                }
                            }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.console)
                        Button { send(.removeWatch(tracked)) } label: {
                            Image(systemName: "bell.slash").frame(width: 34)
                        }.buttonStyle(StationKeyStyle(expand: false)).accessibilityLabel("Remove alert")
                            .accessibilityIdentifier("watch.remove.\(tracked.id)")
                    }
                }
            }
        }
    }
}
