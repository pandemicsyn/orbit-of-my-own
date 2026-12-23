import AppKit
import Foundation
import GameContent
import GameCore
import GamePersistence
import SwiftUI
import Testing
@testable import SpaceTrader

private struct StillClock: UnixWallClock {
    func nowUnixSeconds() -> Int64 { 0 }
}

private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
private let vesta = StationID(rawValue: "station.vesta-quiet-works")
private let water = CommodityID(rawValue: "commodity.water")
private let machinery = CommodityID(rawValue: "commodity.machinery")

/// The Exchange's Held column, the order ticket and the hold list count
/// the same cargo. Seed 31: a Pipit at Ceres with 2 water and 1 machinery
/// takes Quiet Works' six-water job to Vesta by way of Mars, so at the
/// Mars layover all six water are signed and only free units may sell.
@MainActor
struct HeldCargoTests {
    private func career() throws -> GameStore {
        var scenario = GameContent.newCareer
        scenario.initialState.worldSeed = 31
        let store = GameStore(scenario: scenario, repository: nil, clock: StillClock(),
                              gameSecondsPerRealSecond: 1, uptime: { 1_000 })
        if store.needsLicense {
            var license = try #require(store.catalog.registry?.draft())
            license.origin = .ownName
            try #require(store.send(.signLicense(license)).wasAccepted)
        }
        return store
    }

    /// Sign the water for Vesta at Ceres, carry Nell to Mars first and land there.
    private func marsLayover() throws -> GameStore {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        let job = try #require(store.forecasts.jobs.first { $0.offer.id.hasPrefix("board:quiet.coolant") })
        #expect(store.proposeVoyage(PlannerIntent(try #require(job.best))) == nil)
        try #require(store.send(.buy(commodity: water, quantity: 4, station: ceres, ship: ship)).wasAccepted)
        let gate = try #require(store.state.passengerOffers(catalog: store.catalog).first { $0.id == mars })
        let nell = try #require(gate.parties.first { $0.lead.name == "Nell Ward" })
        var request = PlannerIntent(destination: mars)
        request.cabin = gate.reserving([nell.id])
        let choice = try #require(store.proposeVoyage(request))
        #expect(store.resolveVoyage(choice, .stopFirst) == .done)
        try #require(store.approvePlan(try store.planAuthorization(.approve(legs: 1)).get()).wasAccepted)
        let flight = try #require(store.state.activeJourney)
        try #require(store.send(.advanceTime(to: flight.arrivesAt)).wasAccepted)
        if store.state.isPaused { try #require(store.send(.setPaused(false)).wasAccepted) }
        try #require(store.state.player.currentStation == mars)
        return store
    }

    /// The native replay: sell the spare machinery, then buy one water.
    private func mixedWater() throws -> (GameStore, buy: OrderQuote) {
        let store = try marsLayover()
        let ship = try #require(store.state.player.activeShip)
        let spare = store.state.maximumOrder(.sell, for: machinery, catalog: store.catalog)
        try #require(spare == 1)
        try #require(store.send(.sell(commodity: machinery, quantity: spare, station: mars, ship: ship)).wasAccepted)
        let buy = try store.state.orderQuote(.buy, commodity: water, quantity: 1, station: mars, ship: ship,
                                             catalog: store.catalog)
        let cash = store.state.player.credits
        try #require(store.send(.buy(commodity: water, quantity: 1, station: mars, ship: ship)).wasAccepted)
        #expect(store.state.player.credits == cash - buy.total)
        return (store, buy)
    }

    private func held(_ store: GameStore, _ item: CommodityID = water) throws -> HeldGoods {
        HeldGoods(item, on: try #require(store.state.player.boardedShip), catalog: store.catalog)
    }

    private func sale(_ state: GameState, _ catalog: GameCatalog, _ item: CommodityID = water) throws -> HoldOffer {
        let goods = HeldGoods(item, on: try #require(state.player.boardedShip), catalog: catalog)
        return HoldOffer.at(state, item: item, held: goods, catalog: catalog)
    }

    /// Fill the dock's warehouse for this good, as a separate copy of the career.
    private func fullWarehouse(_ store: GameStore, _ item: CommodityID = water) throws -> GameState {
        var state = store.state
        let book = try state.pricing(at: mars, for: item, catalog: store.catalog)
        state.markets[mars]?.listings[item]?.stockMilli = book.rule.storageCapacity * 1_000
        try #require(try state.pricing(at: mars, for: item, catalog: store.catalog).warehouseRoom == 0)
        return state
    }

    // MARK: Unsigned

    @Test func unsignedCargoKeepsTheOriginalCountsAndCopy() throws {
        let store = try career()
        let goods = try held(store)
        #expect(goods.total == 2 && goods.free == 2 && goods.signed == 0 && goods.destinations.isEmpty)
        #expect(goods.signedNote == nil && goods.protectedNote == nil && goods.spoken == "2 aboard")
        let quote: OrderQuote
        switch try sale(store.state, store.catalog) {
        case .sell(let found): quote = found
        case let other: Issue.record("Free water at Ceres sells, got \(other)"); return
        }
        #expect(quote.quantity == store.state.maximumOrder(.sell, for: water, catalog: store.catalog))
        let ticket = HoldOffer.sell(quote).ticket(for: water, held: goods)
        #expect(ticket.side == .sell && ticket.count == quote.quantity)
        #expect(HoldOffer.sell(quote).help(held: goods, good: "Water") == "Review sale or surrender")
    }

    // MARK: Fully signed

    @Test func fullySignedWaterIsCountedButNeverOffered() throws {
        let store = try marsLayover()
        let goods = try held(store)
        #expect(goods.total == 6 && goods.free == 0 && goods.signed == 6 && goods.destinations == ["Vesta"])
        #expect(goods.spoken == "6 aboard, 0 free, 6 signed for Vesta")
        #expect(goods.protectedNote == "The 6 signed for Vesta stay aboard")
        #expect(try store.state.pricing(at: mars, for: water, catalog: store.catalog).bid != nil,
                "Mars has an open bid: the hold must not say No bid")
        #expect(store.state.maximumOrder(.sell, for: water, catalog: store.catalog) == 0)

        let signed = try sale(store.state, store.catalog)
        #expect(signed == .signed)
        let ticket = signed.ticket(for: water, held: goods)
        #expect(ticket.side == .buy && ticket.count == 1, "Opens the market, not a sale that can't go through")
        #expect(signed.help(held: goods, good: "Water") == "The 6 signed for Vesta stay aboard for delivery. Review Water at the exchange.")
        let hull = try #require(store.state.player.boardedShip)
        let lot = try #require(try hull.manifest().first { $0.commodity == water })
        let spoken = HoldOffer.spoken(lot, good: "Water", held: goods, sale: signed)
        #expect(spoken.hasPrefix("6 × Water, 0 free, 6 signed for Vesta") && spoken.hasSuffix("stays aboard"), "\(spoken)")
        #expect(!spoken.contains("no bid") && !spoken.contains("sell"))

        // A full warehouse never turns signed water into a surrender.
        #expect(try sale(try fullWarehouse(store), store.catalog) == .signed)
    }

    // MARK: Mixed lots

    @Test func mixedWaterSellsOnlyTheFreeUnitAndProtectsTheConsignment() throws {
        let (store, buy) = try mixedWater()
        let ship = try #require(store.state.player.boardedShip)
        let consignments = ship.consignments
        let goods = try held(store)
        #expect(goods.total == 7 && goods.free == 1 && goods.signed == 6 && goods.destinations == ["Vesta"])
        #expect(goods.spoken == "7 aboard, 1 free, 6 signed for Vesta")
        #expect(store.state.maximumOrder(.sell, for: water, catalog: store.catalog) == 1)
        #expect(throws: CommandRejection.self) {
            try store.state.orderQuote(.sell, commodity: water, quantity: 7, station: mars, ship: ship.id,
                                       catalog: store.catalog)
        }

        let sell = try sale(store.state, store.catalog)
        guard case .sell(let quote) = sell else { Issue.record("The free water sells, got \(sell)"); return }
        #expect(quote.quantity == 1, "Sale quantity is the free unit, not the whole lot")
        let ticket = sell.ticket(for: water, held: goods)
        #expect(ticket.side == .sell && ticket.count == 1)
        #expect(sell.help(held: goods, good: "Water") == "Review selling 1 free Water. The 6 signed for Vesta stay aboard.")
        // FIFO prices only the free lot: the water bought here, not the signed lots ahead of it.
        #expect(try ship.basis(of: water, quantity: 1).cost == buy.total)

        let cash = store.state.player.credits
        try #require(store.send(.sell(commodity: water, quantity: ticket.count, station: mars, ship: ship.id)).wasAccepted)
        let after = try #require(store.state.player.boardedShip)
        #expect(store.state.player.credits == cash + quote.total)
        #expect(after.cargo[water] == 6 && after.freeCargo[water] == nil)
        #expect(after.consignments == consignments, "Each consignment keeps its signed lots and terms")
        #expect(try sale(store.state, store.catalog) == .signed)
        #expect(buy.total == 92 && quote.total == 86, "The native replay: buy one water for 92 cr, sell only it for 86 cr")
    }

    // MARK: Full warehouse

    @Test func aFullWarehouseOffersOnlyTheFreeUnitsForSurrender() throws {
        let (store, _) = try mixedWater()
        let state = try fullWarehouse(store)
        let ship = try #require(state.player.boardedShip)
        let goods = HeldGoods(water, on: ship, catalog: store.catalog)
        let full = try sale(state, store.catalog)
        #expect(full == .warehouseFull)
        let ticket = full.ticket(for: water, held: goods)
        #expect(ticket.side == .sell && ticket.count == 1, "Only the free unit, never the whole lot of 7")
        #expect(full.help(held: goods, good: "Water") == "Review surrendering the 1 free Water. The warehouse is full. The 6 signed for Vesta stay aboard.")
        // Each request is reviewed against the same full-warehouse state it is checked in.
        let one = try #require(SurrenderRequest(item: water, count: 1, port: mars, ship: ship.id, state: state))
        #expect(one.reviewed.free == 1 && one.reviewed.signed == 6, "The plate sees 1 free and 6 signed")
        #expect(SurrenderDecision.blocked(one, state: state, catalog: store.catalog) == nil)
        let whole = try #require(SurrenderRequest(item: water, count: 7, port: mars, ship: ship.id, state: state))
        #expect(whole.reviewed.free == 1 && whole.reviewed.signed == 6)
        #expect(SurrenderDecision.blocked(whole, state: state, catalog: store.catalog) == "Only 1 free aboard now.",
                "The signed six are never surrendered with the free unit")
    }

    @Test func aFullWarehouseOfUnsignedCargoStillOffersEveryUnit() throws {
        let store = try marsLayover()
        let state = try fullWarehouse(store, machinery)
        let goods = HeldGoods(machinery, on: try #require(state.player.boardedShip), catalog: store.catalog)
        #expect(goods.total == 1 && goods.free == 1 && goods.signed == 0)
        let full = try sale(state, store.catalog, machinery)
        #expect(full == .warehouseFull)
        #expect(full.ticket(for: machinery, held: goods).count == 1)
        #expect(full.help(held: goods, good: "Machinery") == "Review sale or surrender")
    }

    // MARK: Drawing

    /// The hold list lays out each state at a laptop and a large desktop
    /// size without trading: opening a row only hands a ticket to Market.
    @Test(arguments: [CGSize(width: 1_140, height: 704), CGSize(width: 1_920, height: 1_080)])
    func theHoldListDrawsMixedCargoWithoutTrading(_ size: CGSize) throws {
        let (store, _) = try mixedWater()
        let before = store.state
        let station = try #require(store.catalog.stations[mars])
        let layout = StationLayout(size: size, sizeClass: .regular, folded: false, largeText: false)
        var opened: [MarketTicket] = []
        let dock = Dock(store: store, station: station, ship: try #require(store.state.player.boardedShip),
                        layout: layout, assistance: nil, show: { _ in }, service: { _ in }, reviewJob: { _ in },
                        trade: { opened.append($0) }, plan: { _ in }, feedback: { _ in })
        let host = NSHostingView(rootView: HoldList(dock: dock).frame(width: 520).environment(\.colorScheme, .dark))
        host.frame = CGRect(x: 0, y: 0, width: 520, height: 600)
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize.height > 0)
        #expect(opened.isEmpty && store.state == before, "Drawing the hold spends nothing")
    }

    /// The Exchange with the mixed water selected on a sell ticket draws at
    /// compact, short laptop and large desktop sizes, and drawing trades nothing.
    @Test(arguments: [CGSize(width: 760, height: 560), CGSize(width: 1_140, height: 560), CGSize(width: 1_140, height: 704),
                      CGSize(width: 1_920, height: 1_080)])
    func theExchangeDrawsMixedCargoWithoutTrading(_ size: CGSize) throws {
        let (store, _) = try mixedWater()
        let before = store.state
        let station = try #require(store.catalog.stations[mars])
        let layout = StationLayout(size: size, sizeClass: .regular, folded: false, largeText: false)
        let dock = Dock(store: store, station: station, ship: try #require(store.state.player.boardedShip),
                        layout: layout, assistance: nil, show: { _ in }, service: { _ in }, reviewJob: { _ in },
                        trade: { _ in }, plan: { _ in }, feedback: { _ in })
        let ticket = MarketTicket(item: water, side: .sell, editing: true)
        let view = MarketView(dock: dock, ticket: .constant(ticket)) { _ in }
            .frame(width: size.width, height: size.height).environment(\.colorScheme, .dark)
        let host = NSHostingView(rootView: view)
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        #expect(store.state == before, "Drawing the exchange spends nothing")
    }
}
