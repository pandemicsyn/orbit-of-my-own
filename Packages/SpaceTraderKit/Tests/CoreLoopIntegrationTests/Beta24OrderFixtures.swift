import Foundation
import GameContent
@testable import GameCore
import Testing

/// Old order shapes, built identically by beta 24 and this build.
enum Beta24Scenario: CaseIterable {
    case openInFlight, pairPending, routeWaiting

    func orders() throws -> CaptainOrders {
        let mars = StationID(rawValue: "station.mars-arcadia-exchange")
        let vesta = StationID(rawValue: "station.vesta-quiet-works")
        var game = try OrderTestRun()
        if self == .routeWaiting {
            try game.send(.schedule(.route([try game.first(wait: 3)]), ship: game.ship))
            return game.state.orders
        }
        try game.send(.schedule(.route([try game.first()]), ship: game.ship))
        try game.send(.advanceTime(to: game.state.activeJourney!.arrivesAt))
        try game.send(.setPaused(false))
        var line = StandingOrders(home: mars, work: .mixed, trips: 5, maximumSpend: 6_000, cashReserve: 200,
                                  fuelReserve: 2, minimumNet: 1, waitDays: 60, service: true)
        if self == .pairPending {
            line.otherPort = vesta
            line.stopAtCash = 90_000
            try game.send(.setPaused(true))
        }
        try game.send(.schedule(.standing(line), ship: game.ship))
        if self == .openInFlight { try game.send(.setPaused(true)) }
        return game.state.orders
    }
}

extension Beta24Scenario {
    /// `CaptainOrders` as the beta 24 build (4a9b7bb) saved this scenario,
    /// JSON with sorted keys.
    var beta24: String {
        switch self {
        case .openInFlight:
            #"{"account":{"fromApproval":true,"opened":4,"ship":"ship.player.1","totals":{"cashChange":-1037,"departures":1,"fares":0,"freight":0,"landings":0,"realizedNet":0,"service":0,"settled":0,"spent":1037,"spot":0,"waits":0}},"active":{"index":0,"instruction":{"standing":{"_0":{"cashReserve":200,"fuelReserve":2,"home":"station.mars-arcadia-exchange","maximumSpend":6000,"minimumNet":1,"pace":"overnight","priority":"balanced","service":true,"trips":5,"waitDays":60,"work":"mixed"}}},"issued":{"elapsedSeconds":10253222},"journey":"journey:10253222:ship.player.1:station.mars-arcadia-exchange:station.earth-luna-gateway:economy","ship":"ship.player.1"},"entries":[{"credits":-1037,"date":{"elapsedSeconds":10253222},"flight":{"departed":{"_0":"journey:10253222:ship.player.1:station.mars-arcadia-exchange:station.earth-luna-gateway:economy","destination":"station.earth-luna-gateway","forecastNet":1341}},"id":5,"kind":"departed","message":"Run 1\/5 · 8 × Microchips to Earth-Luna Gateway. Forecast 1341 cr.","money":{"fares":0,"freight":0,"service":0,"spent":1037,"spot":0}},{"credits":0,"date":{"elapsedSeconds":10253222},"id":4,"kind":"approved","message":"Standing orders · Up to 5 flights. Spend ≤ 6000 cr per stop. Keep 200 cr."},{"credits":1100,"date":{"elapsedSeconds":10253222},"flight":{"landed":{"_0":"journey:1036800:ship.player.1:station.ceres-mining-one:station.mars-arcadia-exchange:economy"}},"id":3,"kind":"arrived","message":"Leg 1\/1 · Mars Arcadia Exchange. Job delivered · Arcadia coolant · 1100 cr. Route complete. All 1 approved leg flown.","money":{"fares":0,"freight":1100,"service":0,"spent":0,"spot":0},"realizedNet":448,"reason":{"routeComplete":{"legs":1,"remainingStops":0,"signedAboard":0}}},{"credits":-128,"date":{"elapsedSeconds":1036800},"flight":{"departed":{"_0":"journey:1036800:ship.player.1:station.ceres-mining-one:station.mars-arcadia-exchange:economy","destination":"station.mars-arcadia-exchange","forecastNet":448}},"id":2,"kind":"departed","message":"Leg 1\/1 · Underway to Mars Arcadia Exchange. 35 fuel committed.","money":{"fares":0,"freight":0,"service":0,"spent":128,"spot":0}},{"credits":0,"date":{"elapsedSeconds":1036800},"id":1,"kind":"approved","message":"Ceres Mining Station One → Mars Arcadia Exchange"}],"paused":true,"readThrough":0,"standing":{"arrived":0,"cashChange":-1037,"currentService":0,"net":0,"serviceCost":0,"ship":"ship.player.1","started":{"elapsedSeconds":10253222},"terms":{"cashReserve":200,"fuelReserve":2,"home":"station.mars-arcadia-exchange","maximumSpend":6000,"minimumNet":1,"pace":"overnight","priority":"balanced","service":true,"trips":5,"waitDays":60,"work":"mixed"},"waits":0},"watches":[]}"#
        case .pairPending:
            #"{"account":{"fromApproval":true,"opened":4,"ship":"ship.player.1","totals":{"cashChange":0,"departures":0,"fares":0,"freight":0,"landings":0,"realizedNet":0,"service":0,"settled":0,"spent":0,"spot":0,"waits":0}},"active":{"index":0,"instruction":{"standing":{"_0":{"cashReserve":200,"fuelReserve":2,"home":"station.mars-arcadia-exchange","maximumSpend":6000,"minimumNet":1,"otherPort":"station.vesta-quiet-works","pace":"overnight","priority":"balanced","service":true,"stopAtCash":90000,"trips":5,"waitDays":60,"work":"mixed"}}},"issued":{"elapsedSeconds":10253222},"ship":"ship.player.1"},"entries":[{"credits":0,"date":{"elapsedSeconds":10253222},"id":4,"kind":"approved","message":"Standing orders · Up to 5 flights. Spend ≤ 6000 cr per stop. Keep 200 cr. Pause at 90000 cr."},{"credits":1100,"date":{"elapsedSeconds":10253222},"flight":{"landed":{"_0":"journey:1036800:ship.player.1:station.ceres-mining-one:station.mars-arcadia-exchange:economy"}},"id":3,"kind":"arrived","message":"Leg 1\/1 · Mars Arcadia Exchange. Job delivered · Arcadia coolant · 1100 cr. Route complete. All 1 approved leg flown.","money":{"fares":0,"freight":1100,"service":0,"spent":0,"spot":0},"realizedNet":448,"reason":{"routeComplete":{"legs":1,"remainingStops":0,"signedAboard":0}}},{"credits":-128,"date":{"elapsedSeconds":1036800},"flight":{"departed":{"_0":"journey:1036800:ship.player.1:station.ceres-mining-one:station.mars-arcadia-exchange:economy","destination":"station.mars-arcadia-exchange","forecastNet":448}},"id":2,"kind":"departed","message":"Leg 1\/1 · Underway to Mars Arcadia Exchange. 35 fuel committed.","money":{"fares":0,"freight":0,"service":0,"spent":128,"spot":0}},{"credits":0,"date":{"elapsedSeconds":1036800},"id":1,"kind":"approved","message":"Ceres Mining Station One → Mars Arcadia Exchange"}],"paused":true,"readThrough":0,"standing":{"arrived":0,"cashChange":0,"currentService":0,"net":0,"serviceCost":0,"ship":"ship.player.1","started":{"elapsedSeconds":10253222},"terms":{"cashReserve":200,"fuelReserve":2,"home":"station.mars-arcadia-exchange","maximumSpend":6000,"minimumNet":1,"otherPort":"station.vesta-quiet-works","pace":"overnight","priority":"balanced","service":true,"stopAtCash":90000,"trips":5,"waitDays":60,"work":"mixed"},"waits":0},"watches":[]}"#
        case .routeWaiting:
            #"{"account":{"fromApproval":true,"opened":1,"ship":"ship.player.1","totals":{"cashChange":0,"departures":0,"fares":0,"freight":0,"landings":0,"realizedNet":0,"service":0,"settled":0,"spent":0,"spot":0,"waits":0}},"active":{"index":0,"instruction":{"route":{"_0":[{"burn":"economy","departure":{"elapsedSeconds":1296000},"destination":"station.mars-arcadia-exchange","fuelReserve":0,"latestDeparture":{"elapsedSeconds":8812799},"maximumSpend":128,"offer":{"acceptUntil":{"elapsedSeconds":8812799},"basePayment":1100,"dueAt":{"elapsedSeconds":13564800},"earlyBy":{"elapsedSeconds":9676800},"lane":{"commodity":"commodity.water","days":145,"destination":"station.mars-arcadia-exchange","earlyBonus":130,"earlyDays":100,"id":"arcadia-coolant","name":"Arcadia coolant","origin":"station.ceres-mining-one","payment":1100,"priorityBonus":310,"priorityDays":80,"quantity":10,"requiredCapabilities":[]},"postedAt":{"elapsedSeconds":1036800},"premiums":[],"priorityBy":{"elapsedSeconds":7948800},"rateBonus":0},"origin":"station.ceres-mining-one","purchases":[{"item":"commodity.water","quantity":8,"unitCeiling":17}],"spareCargo":{"keep":{}}}]}},"issued":{"elapsedSeconds":1036800},"ship":"ship.player.1"},"entries":[{"credits":0,"date":{"elapsedSeconds":1036800},"id":1,"kind":"approved","message":"Ceres Mining Station One → Mars Arcadia Exchange"}],"paused":false,"readThrough":0,"watches":[]}"#
        }
    }
}
