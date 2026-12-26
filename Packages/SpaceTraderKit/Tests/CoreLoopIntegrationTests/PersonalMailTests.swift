import Foundation
import GameContent
@testable import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
private let ore = CommodityID(rawValue: "commodity.ore")
private let machinery = CommodityID(rawValue: "commodity.machinery")
private let day = CoreLoopCommandHandler.gameDaySeconds
private let engine = CoreLoopCommandHandler(transferQuoting: DeterministicTransferCalculator())

/// A one-arc stand-in for the author's CaptainLives.json, installed only
/// here. Two steps: a request whose delivery opens a delayed follow-up.
private let fixture = """
{
  "schemaVersion": 1, "namespace": "orbit.lives", "revision": 1, "title": "Captain's lives",
  "stories": [],
  "campaigns": [{
    "id": "family", "title": "Under my own name", "when": { "origin": "ownName", "paidTrips": 6 },
    "contacts": [
      { "id": "mara", "name": "Mara", "role": "Your mother · Tern, family freighter" },
      { "id": "jo", "name": "Jo", "role": "Your cousin · Wren, family freighter" }
    ],
    "steps": [
      {
        "id": "invoice", "sender": "mara", "days": 540,
        "message": "We framed your first invoice. Tern has a load of ore waiting for Mars if you have room.",
        "jobs": [{
          "id": "frame", "sender": "mara", "name": "Family ore",
          "origin": "station.ceres-mining-one", "destination": "station.mars-arcadia-exchange",
          "commodity": "commodity.ore", "quantity": 8, "payment": 780, "bonus": 145,
          "delivered": { "message": "The ore made it. Jo wants a word about the season.", "next": "season" }
        }],
        "declined": { "message": "We found another hauler. Fly safe.", "ending": "own-way" },
        "missed": { "message": "The ore sat on the dock all year.", "ending": "quiet-year" }
      },
      {
        "id": "season", "sender": "jo", "delayDays": 30, "days": 460,
        "message": "A bad season. Wren needs spares at Ceres.",
        "jobs": [{
          "id": "spares", "sender": "jo", "name": "Wren spares",
          "origin": "station.mars-arcadia-exchange", "destination": "station.ceres-mining-one",
          "commodity": "commodity.machinery", "quantity": 2, "payment": 1150, "bonus": 180,
          "delivered": { "message": "Wren is flying again.", "ending": "afloat" }
        }],
        "declined": { "message": "We laid Wren up for the year.", "ending": "laid-up" },
        "missed": { "message": "Wren went to auction.", "ending": "lost" }
      }
    ]
  }]
}
"""

private let bare: GameCatalog = {
    var catalog = GameContent.newCareer.catalog
    catalog.lives = nil
    return catalog
}()
private let lives = try! bare.installingLives(Data(fixture.utf8))

private struct MailWall: UnixWallClock {
    let seconds: Int64
    func nowUnixSeconds() -> Int64 { seconds }
}

private let invoiceRequest = PersonalMailItem(run: "orbit.lives/family", visit: 0, step: "invoice", part: .request)
private let invoiceReply = PersonalMailItem(run: "orbit.lives/family", visit: 0, step: "invoice", part: .reply)
private let seasonRequest = PersonalMailItem(run: "orbit.lives/family", visit: 1, step: "season", part: .request)

private extension OrderTestRun {
    /// An Under My Own Name career after `trips` paid crossings: the signed
    /// first dispatch, then spot trades. Nothing has been read yet.
    static func mailCareer(catalog: GameCatalog = lives, trips: Int = 6) throws -> Self {
        var run = try OrderTestRun(origin: .ownName)
        run.catalog = catalog
        let opening = try #require(run.state.firstDispatch(in: catalog))
        let aboard = run.state.player.boardedShip?.cargo[opening.commodity] ?? 0
        if aboard < opening.quantity {
            try run.send(.buy(commodity: opening.commodity, quantity: opening.quantity - aboard, station: ceres, ship: run.ship))
        }
        let vessel = try #require(run.state.player.boardedShip)
        if vessel.fuelCapacity > vessel.fuel {
            try run.send(.refuel(units: vessel.fuelCapacity - vessel.fuel, station: ceres, ship: run.ship))
        }
        try run.send(.signAndDepart(offer: opening.id, burnProfile: .economy, ship: run.ship))
        try run.send(.advanceTime(to: #require(run.state.activeJourney?.arrivesAt)))
        for _ in 1..<trips {
            try run.mailTrip(to: run.state.player.currentStation == ceres ? mars : ceres)
        }
        return run
    }

    mutating func mailTrip(to destination: StationID) throws {
        let here = try #require(state.player.currentStation)
        let vessel = try #require(state.player.boardedShip)
        if vessel.fuelCapacity > vessel.fuel {
            try send(.refuel(units: vessel.fuelCapacity - vessel.fuel, station: here, ship: ship))
        }
        let item = here == ceres ? ore : machinery
        try send(.buy(commodity: item, quantity: 3, station: here, ship: ship))
        for _ in 0..<240 where state.activeJourney == nil {
            if (try? send(.depart(destination: destination, burnProfile: .economy, ship: ship))) == nil {
                try send(.advanceTime(to: now.addingDays(1)))
            }
        }
        try send(.advanceTime(to: #require(state.activeJourney?.arrivesAt)))
        try send(.sell(commodity: item, quantity: 3, station: destination, ship: ship))
    }

    /// Save, decode and reconcile, optionally after time away.
    mutating func mailReload(days: Int64 = 0, base: GameCatalog = lives) throws {
        let save = SaveEnvelope(savedAtUnixSeconds: 0, state: state, catalog: catalog)
        let copy = try JSONDecoder().decode(SaveEnvelope.self, from: JSONEncoder().encode(save))
        let summary = try OfflineReconciler(clock: MailWall(seconds: days * day), gameSecondsPerRealSecond: 1,
                                            maxOfflineGameSeconds: 4_000 * day)
            .reconcile(copy, catalog: base, commandHandler: engine)
        state = summary.state
        catalog = summary.catalog
    }

    var mail: [PersonalMailItem] { state.unreadPersonalMail }
    var flagged: Bool { state.captain?.hasMail == true }
    var personalUnread: Int { state.captain?.unreadPersonalLetters ?? 0 }
    var family: CampaignRun? { state.personalRun("family") }
}

struct PersonalMailTests {
    @Test func aNewPersonalRequestRaisesTheMailFlagOnceUntilTheLogIsRead() throws {
        var run = try OrderTestRun.mailCareer(trips: 5)
        try run.send(.readCaptainLog)
        #expect(run.state.campaigns.isEmpty && !run.flagged && run.mail.isEmpty)
        #expect(run.state.captain?.personalMail == nil, "No receipt before the first personal letter.")

        try run.mailTrip(to: run.state.player.currentStation == ceres ? mars : ceres)
        let request = try #require(run.family?.active)
        #expect(run.state.captain.map { $0.log.count == $0.readCount } == true, "No ordinary letter stands in for the request.")
        #expect(run.flagged && run.state.captain?.unreadPersonalLetters == 1)
        #expect(run.mail == [invoiceRequest])
        #expect(run.mail.isNew(request, in: try #require(run.family)))
        #expect(run.mail.isNew(.request, of: request, in: try #require(run.family)))
        #expect(!run.mail.isNew(.reply, of: request, in: try #require(run.family)))

        // A reload and time away keep the request unread, exactly once.
        try run.mailReload()
        try run.mailReload(days: 3)
        #expect(run.flagged && run.mail == [invoiceRequest])

        // Reading clears it with the ordinary letters and nothing else moves.
        let before = run.state
        try run.send(.readCaptainLog)
        #expect(!run.flagged && run.mail.isEmpty && run.state.captain?.unreadPersonalLetters == 0)
        var expected = before
        expected.captain = run.state.captain
        #expect(run.state == expected)
        #expect(run.state.board == before.board && run.state.orders == before.orders && run.state.ledger == before.ledger)
        #expect(run.state.campaignOffers == before.campaignOffers)

        // The same live request never comes back as new: not after saves,
        // offline days, another trip or another read.
        try run.mailReload()
        try run.mailReload(days: 20)
        try run.mailTrip(to: run.state.player.currentStation == ceres ? mars : ceres)
        try run.send(.readCaptainLog)
        try run.mailReload()
        #expect(run.family?.active?.id == "invoice")
        #expect(!run.flagged && run.mail.isEmpty)
    }

    @Test func aMissedRequestSettlesAsNewMailWhetherPlayedOrAway() throws {
        var start = try OrderTestRun.mailCareer()
        try start.send(.readCaptainLog)
        let visit = try #require(start.family?.active)
        let end = visit.deadline.addingDays(10)

        var background = start
        try background.send(.advanceTime(to: end))
        var foreground = start
        while foreground.now < end {
            try foreground.send(.advanceTime(to: min(end, foreground.now.addingDays(30))))
        }
        var absent = start
        try absent.mailReload(days: (end.elapsedSeconds - start.now.elapsedSeconds) / day)
        var split = start
        try split.send(.advanceTime(to: visit.deadline.addingDays(-1)))
        try split.mailReload(days: 11)
        for other in [foreground, absent, split] { #expect(other.state == background.state) }

        #expect(background.family?.visits.first?.decision?.reason == .missed)
        #expect(background.flagged && background.mail == [invoiceReply])
        #expect(background.mail.isNew(.reply, of: try #require(background.family?.visits.first), in: try #require(background.family)))
        #expect(background.state.player.credits == start.state.player.credits)

        try background.send(.readCaptainLog)
        try background.mailReload()
        try background.mailReload(days: 400)
        #expect(background.personalUnread == 0 && background.mail.isEmpty, "A settled story stays read.")
    }

    @Test func aDeclineIsTheCaptainsOwnAnswerAndStaysRead() throws {
        var run = try OrderTestRun.mailCareer()
        try run.send(.readCaptainLog)
        try run.send(.declineCampaign("orbit.lives/family", step: "invoice"))
        #expect(run.family?.ending(in: run.catalog) == "own-way")
        #expect(!run.flagged && run.mail.isEmpty)
        try run.mailReload(days: 30)
        // Ordinary letters can arrive while away. None of them is personal.
        #expect(run.personalUnread == 0 && run.mail.isEmpty)

        // Answering a request anywhere, such as the Inbox, means it was read,
        // without opening the log or touching the ordinary letters.
        var elsewhere = try OrderTestRun.mailCareer()
        let ordinary = try #require(elsewhere.state.captain?.readCount)
        #expect(elsewhere.mail == [invoiceRequest])
        try elsewhere.send(.declineCampaign("orbit.lives/family", step: "invoice"))
        #expect(elsewhere.mail.isEmpty && elsewhere.state.captain?.unreadPersonalLetters == 0)
        #expect(elsewhere.state.captain?.readCount == ordinary)
        try elsewhere.mailReload()
        #expect(elsewhere.mail.isEmpty)
    }

    @Test func aPackDispatchLeavesThePersonalReceiptAlone() throws {
        let catalog = try bare.installingContent(GameContent.familyBusiness())
        var run = try OrderTestRun.mailCareer(catalog: catalog)
        #expect(run.state.campaigns.map(\.id) == ["arcadia.family/pump"])
        try run.send(.readCaptainLog)
        #expect(!run.flagged && run.mail.isEmpty && run.state.captain?.personalMail == nil)
        let before = run.state
        try run.mailReload(base: catalog)
        #expect(run.state == before)
    }

    @Test func aDeliveryReplyAndTheDelayedFollowUpEachArriveAsNewMail() throws {
        var run = try OrderTestRun.mailCareer()
        try run.send(.readCaptainLog)
        let offer = try #require(run.state.campaignOffers.first)
        try run.flyResponse(offer)
        for _ in 0..<120 where run.state.activeJourney == nil { try run.send(.advanceTime(to: run.now.addingDays(1))) }
        let flight = try #require(run.state.activeJourney)
        #expect(!run.flagged, "Signing and flying a personal job is not new mail.")
        try run.mailReload()
        try run.send(.advanceTime(to: flight.arrivesAt))
        #expect(run.family?.visits.first?.decision?.reason == .delivered)
        #expect(run.flagged && run.mail == [invoiceReply])
        // Orders pause at arrival; reading leaves the pause alone.
        #expect(run.state.isPaused)
        try run.send(.readCaptainLog)
        #expect(!run.flagged && run.state.isPaused)

        // A paused career does not advance while away, so nothing new arrives.
        let waiting = run.now
        try run.mailReload(days: 31)
        #expect(run.now == waiting && run.family?.active == nil && !run.flagged)

        // The follow-up opens offline a month later, after the reply was read.
        try run.send(.setPaused(false))
        try run.mailReload(days: 31)
        let season = try #require(run.family?.active)
        #expect(season.id == "season")
        #expect(run.flagged && run.mail == [seasonRequest])
        let family = try #require(run.family)
        #expect(run.mail.isNew(season, in: family) && !run.mail.isNew(family.visits[0], in: family))
        try run.mailReload()
        #expect(run.mail == [seasonRequest])
        try run.send(.readCaptainLog)
        try run.mailReload()
        #expect(!run.flagged)
    }

    @Test func theFollowUpArrivesTheSameInPlayAndAway() throws {
        var start = try OrderTestRun.mailCareer()
        try start.send(.readCaptainLog)
        try start.flyResponse(try #require(start.state.campaignOffers.first))
        for _ in 0..<120 where start.state.activeJourney == nil { try start.send(.advanceTime(to: start.now.addingDays(1))) }
        try start.send(.advanceTime(to: try #require(start.state.activeJourney?.arrivesAt)))
        try start.send(.setPaused(false))
        let end = start.now.addingDays(31)

        var live = start
        while live.now < end { try live.send(.advanceTime(to: min(end, live.now.addingDays(5)))) }
        var away = start
        try away.mailReload(days: 31)
        var split = start
        try split.send(.advanceTime(to: start.now.addingDays(10)))
        try split.mailReload(days: 21)
        for other in [away, split] { #expect(other.state == live.state) }
        #expect(live.family?.active?.id == "season")
        #expect(live.mail == [invoiceReply, seasonRequest], "The reply and the follow-up both wait for the log.")
    }

    @Test func readingWhilePausedClearsMailWithoutTouchingThePause() throws {
        var run = try OrderTestRun.mailCareer()
        try run.send(.setPaused(true))
        #expect(run.state.isPaused && run.flagged)
        try run.mailReload()
        #expect(run.state.isPaused && run.flagged && run.mail == [invoiceRequest])
        let orders = run.state.orders
        try run.send(.readCaptainLog)
        #expect(run.state.isPaused && run.state.orders == orders && !run.flagged)
        try run.mailReload()
        #expect(run.state.isPaused && !run.flagged)
    }

    @Test func earlierSavesReceiveTheirPersonalMailUnreadAndADamagedReceiptIsRepaired() throws {
        // A career saved before personal mail shipped hears at the checkpoint.
        var old = try OrderTestRun.mailCareer(catalog: bare)
        try old.send(.readCaptainLog)
        #expect(old.state.campaigns.isEmpty && !old.flagged)
        try old.mailReload()
        #expect(old.family?.active != nil && old.flagged && old.mail == [invoiceRequest])

        // A save from before the receipt keeps its history and shows it unread once.
        var run = try OrderTestRun.mailCareer()
        try run.send(.readCaptainLog)
        var legacy = run
        legacy.state.captain?.personalMail = nil
        let json = try JSONEncoder().encode(legacy.state)
        #expect(!String(decoding: json, as: UTF8.self).contains("\"personalMail\""))
        try legacy.mailReload()
        #expect(legacy.flagged && legacy.mail == [invoiceRequest])
        try legacy.send(.readCaptainLog)
        #expect(legacy.state == run.state)

        // An earlier save with an answered story shows only the reply as new.
        var answered = run
        try answered.send(.declineCampaign("orbit.lives/family", step: "invoice"))
        answered.state.captain?.personalMail = nil
        try answered.mailReload()
        #expect(answered.mail.isEmpty)

        // A receipt that disagrees with history is derived again, never trusted or rejected.
        var damaged = run
        damaged.state.captain?.personalMail = PersonalMailReceipt(received: ["orbit.lives/family": 9, "orbit.lives/ghost": 2],
                                                                  read: ["orbit.lives/family": 9, "orbit.lives/ghost": 2])
        try damaged.mailReload()
        #expect(damaged.state == run.state)

        // Careers without personal mail keep no receipt and restore unchanged.
        var control = try OrderTestRun.mailCareer(catalog: bare)
        let before = control.state
        try control.mailReload(base: bare)
        #expect(control.state == before && control.state.captain?.personalMail == nil)
    }
}
