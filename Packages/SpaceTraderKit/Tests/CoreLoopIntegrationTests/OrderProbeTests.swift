import Foundation
import GameContent
@testable import GameCore
import OrbitalMechanics
import Testing

// The search behind every standing line, desk and comparison sizes each
// spot load with `maximumOrder` and prices it with `loadPlan`. Both reuse
// the dock's own book instead of pricing it again; each must answer
// exactly as the full order quote it stands for, on every good, wallet,
// stock and ledger edge.

private let calculator = DeterministicTransferCalculator()
private let planner = GameTransferPlanner(transferQuoting: calculator)

/// The binary search `maximumOrder` has always made, each probe a full
/// `orderQuote` on a copy of the state.
private func quotedMaximum(_ side: OrderSide, _ item: CommodityID, in state: GameState, catalog: GameCatalog) -> Int {
    guard let station = state.player.currentStation, let ship = state.player.boardedShip,
          let definition = catalog.commodities[item], definition.cargoUnitsPerItem > 0,
          let book = try? state.pricing(at: station, for: item, catalog: catalog), !state.isTravelling else { return 0 }
    var lower = 0
    var upper = side == .buy
        ? min(book.listing.stock, catalog.availableVolume(on: ship, for: item) / definition.cargoUnitsPerItem)
        : min(book.warehouseRoom, ship.freeCargo[item, default: 0])
    while lower < upper {
        let count = lower + (upper - lower + 1) / 2
        if (try? state.orderQuote(side, commodity: item, quantity: count, station: station, ship: ship.id, catalog: catalog)) != nil {
            lower = count
        } else {
            upper = count - 1
        }
    }
    return lower
}

/// Docked careers at two seeds, before and after the markets drift, each
/// with the wallets, stock and running totals a probe can meet.
private func dockedStates() throws -> [(String, GameState, GameCatalog)] {
    var cases: [(String, GameState, GameCatalog)] = []
    for (origin, seed, days) in [(CaptainOrigin.dockworker, UInt64(31), 0), (.ownName, 31, 0), (.dockworker, 17, 100), (.ownName, 17, 240)] {
        var game = try OrderTestRun(origin: origin, seed: seed)
        if days > 0 { try game.send(.advanceTime(to: game.now.addingDays(days))) }
        let base = game.state, port = try #require(base.player.currentStation)
        cases.append(("\(origin)/\(seed)/\(days)", base, game.catalog))
        for credits in [0, 1, 37, 400, 2_415, 1_000_000_000] {
            var state = base
            state.player.credits = credits
            cases.append(("\(origin)/\(seed)/\(days) credits \(credits)", state, game.catalog))
        }
        // The ledger's running total is the one check a buy makes after it
        // starts to write: leave room for small orders only.
        for room in [0, 30, 2_000] {
            var state = base
            state.ledger.cash.stockBought = Int.max - room
            cases.append(("\(origin)/\(seed)/\(days) ledger room \(room)", state, game.catalog))
        }
        for (index, item) in (base.markets[port]?.listings.keys.sorted { $0.rawValue < $1.rawValue } ?? []).enumerated() {
            var state = base
            let stock = [0, 1, 3][index % 3]
            state.markets[port]?.listings[item]?.stockMilli = stock * 1_000
            cases.append(("\(origin)/\(seed)/\(days) \(item.rawValue) stock \(stock)", state, game.catalog))
        }
    }
    return cases
}

@Test func aBuyProbeAnswersAsTheFullOrderQuote() throws {
    var probes = 0, refused = 0, positive = 0
    for (label, state, catalog) in try dockedStates() {
        let station = try #require(state.player.currentStation), ship = try #require(state.player.activeShip)
        for item in catalog.commodities.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
            let most = state.maximumOrder(.buy, for: item, catalog: catalog)
            #expect(most == quotedMaximum(.buy, item, in: state, catalog: catalog), "\(label) \(item.rawValue)")
            #expect(state.maximumOrder(.sell, for: item, catalog: catalog) == quotedMaximum(.sell, item, in: state, catalog: catalog),
                    "\(label) \(item.rawValue) sell")
            positive += most > 0 ? 1 : 0
            guard let book = try? state.pricing(at: station, for: item, catalog: catalog) else {
                #expect(most == 0)
                continue
            }
            // Every quantity up to past the stock and the hold, not only the
            // ones a binary search visits.
            let ceiling = min(book.listing.stock + 2, catalog.availableVolume(on: try #require(state.player.boardedShip)) + 2)
            for quantity in 0...max(2, ceiling) {
                let quote = try? state.orderQuote(.buy, commodity: item, quantity: quantity, station: station, ship: ship, catalog: catalog)
                #expect(state.quotesBuy(item, quantity, at: station, ship: ship, catalog: catalog, book: book) == (quote != nil),
                        "\(label) \(item.rawValue) ×\(quantity)")
                probes += 1
                refused += quote == nil ? 1 : 0
            }
        }
    }
    // The cases reach both answers, and real loads.
    #expect(probes > 1_000 && refused > 100 && probes - refused > 100 && positive > 20)
}

@Test func aClearPricedWithTheDocksBookChangesNothing() throws {
    for (label, state, catalog) in try dockedStates() {
        let station = try #require(state.player.currentStation), ship = try #require(state.player.activeShip)
        for item in catalog.commodities.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
            guard let book = try? state.pricing(at: station, for: item, catalog: catalog) else { continue }
            let aboard = state.player.boardedShip?.freeCargo[item, default: 0] ?? 0
            let most = state.maximumOrder(.buy, for: item, catalog: catalog)
            for (side, quantity) in [(OrderSide.buy, 1), (.buy, most), (.buy, most + 1), (.sell, 1), (.sell, aboard), (.sell, aboard + 1)] {
                var plain = state, priced = state
                let expected = Result(catching: { try plain.clear(side, item, quantity, at: station, ship: ship, catalog: catalog) })
                let actual = Result(catching: { try priced.clear(side, item, quantity, at: station, ship: ship, catalog: catalog, book: book) })
                #expect((try? actual.get()) == (try? expected.get()), "\(label) \(side) \(item.rawValue) ×\(quantity)")
                // The same refusal, word for word.
                func refusal(_ result: Result<OrderQuote, any Error>) -> CommandRejection? {
                    guard case .failure(let error) = result else { return nil }
                    return error as? CommandRejection ?? .arithmetic
                }
                #expect(refusal(actual) == refusal(expected), "\(label) \(side) \(item.rawValue) ×\(quantity)")
                #expect(priced == plain, "\(label) \(side) \(item.rawValue) ×\(quantity)")
            }
        }
    }
}

@Test func aSpotLoadPricedWithTheDocksBookIsTheSamePlan() throws {
    var compared = 0
    for (label, state, catalog) in try dockedStates() where !label.contains("stock") {
        let station = try #require(state.player.currentStation)
        let desk = FreightDesk(state: state, catalog: catalog, planner: planner, windows: false)
        for item in catalog.commodities.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
            let most = state.maximumOrder(.buy, for: item, catalog: catalog)
            guard most > 0, let book = try? state.pricing(at: station, for: item, catalog: catalog) else { continue }
            for flight in desk.flights.prefix(8) {
                for quantity in Set([1, max(1, most / 2), most, most + 1]).sorted() {
                    func plan(_ book: MarketPricing?) -> LoadPlan? {
                        var arrivals: [SpotArrival: MarketState]? = [:]
                        return try? state.loadPlan(
                            departing: GameTime(elapsedSeconds: flight.departureElapsedSeconds),
                            to: StationID(rawValue: flight.destination.rawValue), burn: flight.burnProfile,
                            buying: [item: quantity], offer: nil, spareCargo: .sell, selling: [item], book: book,
                            catalog: catalog, planner: planner, spotArrivals: &arrivals)
                    }
                    let expected = plan(nil)
                    #expect(plan(book) == expected, "\(label) \(item.rawValue) ×\(quantity) \(flight.destination.rawValue)")
                    compared += expected == nil ? 0 : 1
                }
            }
        }
    }
    #expect(compared > 100)
}
