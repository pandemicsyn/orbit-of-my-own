import Foundation
import GameContent
@testable import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

/// Beta 26 personal storylines, played from the edition the game bundles
/// in `GameContent.newCareer.catalog`, behind the engine's own paid-trip gate.
private let livesPlanner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())

/// The resource file as authored, to compare with the bundled edition.
private func livesDocument() throws -> Data {
    let package = (0..<3).reduce(URL(fileURLWithPath: #filePath)) { path, _ in path.deletingLastPathComponent() }
    return try Data(contentsOf: package.appendingPathComponent("Sources/GameContent/Resources/CaptainLives.json"))
}

/// The fixed shape of one life: five letters, and the ending each settled
/// branch must reach. Renaming an ending breaks future introductions.
struct CaptainLifeStory: CustomTestStringConvertible, Sendable {
    let arc: String
    let origin: CaptainOrigin
    let starter: String
    let cast: [String: String]
    /// Opening, first-job branch, second-job branch, reconnection and late return.
    let steps: [String]
    let delays: [Int]
    let endings: [String: String]
    var testDescription: String { arc }

    static let all = [
        CaptainLifeStory(arc: "family", origin: .ownName, starter: "pipit",
             cast: ["dad": "Dad", "kit": "Kit", "rue": "Rue Park"],
             steps: ["halfpenny", "kit-ticket", "tender", "one-galley", "buyback"], delays: [0, 480, 480, 1_095, 3_650],
             endings: ["kit-ticket.declined": "park-colors", "kit-ticket.missed": "short-handed",
                       "tender.declined": "parks-note", "tender.missed": "tramp-work",
                       "one-galley.declined": "two-chairs", "one-galley.missed": "held-the-slot",
                       "buyback.deposit-run": "both-boats", "buyback.payroll-run": "park-and-family",
                       "buyback.declined": "close-enough", "buyback.missed": "on-the-wall"]),
        CaptainLifeStory(arc: "watch", origin: .offWatch, starter: "petrel",
             cast: ["tamsin": "Tamsin", "del": "Del Ibarra", "ada": "Ada Suri"],
             steps: ["aster", "terrace", "cruise", "four-bells", "mediator"], delays: [0, 450, 480, 1_095, 3_285],
             endings: ["terrace.declined": "pear-crumble", "terrace.missed": "first-year",
                       "cruise.declined": "chief-of-the-boat", "cruise.missed": "half-built",
                       "four-bells.declined": "saving-the-chair", "four-bells.missed": "next-leave",
                       "mediator.scanner-boards": "same-room", "mediator.aster-cells": "station-kept",
                       "mediator.declined": "next-season", "mediator.missed": "the-archive"]),
        CaptainLifeStory(arc: "belt", origin: .beltRat, starter: "cicada",
             cast: ["ren": "Ren Dlamini", "luz": "Luz Vega", "imani": "Imani Vale"],
             steps: ["berth-window", "luz-season", "ren-season", "corvid", "strike"], delays: [0, 480, 480, 1_095, 4_015],
             endings: ["luz-season.declined": "good-day", "luz-season.missed": "down-to-nine",
                       "ren-season.declined": "by-liner", "ren-season.missed": "turnaround",
                       "corvid.declined": "regular-money", "corvid.missed": "the-plate",
                       "strike.picket-food": "walked-back-in", "strike.clinic-water": "split-terms",
                       "strike.declined": "season-turned", "strike.missed": "that-season"]),
    ]
}

private extension OrderTestRun {
    var life: CampaignRun? { state.personalRuns.first }

    mutating func flyOrders(limit: Int = 400) throws {
        for _ in 0..<limit {
            guard state.orders.active != nil, let step = state.schedule.nextBoundary else {
                if state.orders.active != nil { Issue.record("The orders stalled with nothing scheduled.") }
                // A finished route pauses for the captain's handoff.
                if state.isPaused { try send(.setPaused(false)) }
                return
            }
            try send(.advanceTime(to: step))
        }
        Issue.record("The orders did not end.")
    }

    /// Carry the most profitable affordable desk job that isn't personal.
    mutating func flyPublicJob() throws {
        let desk = FreightDesk(state: state, catalog: catalog, planner: livesPlanner)
        let plans = desk.jobs.compactMap(\.best).filter {
            $0.affordable && $0.forecast.net > 0 && $0.offer.map { state.campaign(for: $0) == nil } == true
        }
        let plan = try #require(plans.max { $0.forecast.net < $1.forecast.net })
        try send(.schedule(.route([ScheduledLeg(plan: plan)]), ship: ship))
        try flyOrders()
    }

    /// One empty hop on a full tank.
    mutating func hop(to port: StationID) throws {
        let here = try #require(state.player.currentStation)
        let hull = try #require(state.player.boardedShip)
        for (item, units) in hull.cargo where units > 0 {
            try send(.sell(commodity: item, quantity: units, station: here, ship: ship))
        }
        let vessel = try #require(state.player.boardedShip)
        if vessel.fuel < vessel.fuelCapacity {
            try send(.refuel(units: vessel.fuelCapacity - vessel.fuel, station: here, ship: ship))
        }
        var lastError: (any Error)?
        for burn in [BurnProfile.economy, .standard, .express] {
            do {
                try send(.depart(destination: port, burnProfile: burn, ship: ship))
                lastError = nil
                break
            } catch { lastError = error }
        }
        if let lastError { throw lastError }
        try send(.advanceTime(to: #require(state.activeJourney?.arrivesAt)))
    }

    /// Fly empty to the pickup, refuelling at inner ports when one tank won't reach.
    mutating func reposition(to port: StationID) throws {
        guard let here = state.player.currentStation, here != port else { return }
        let inner = ["mercury-helios-forge", "venus-aerostat-exchange", "earth-luna-gateway", "mars-arcadia-exchange",
                     "vesta-quiet-works", "ceres-mining-one"].map { StationID(rawValue: "station." + $0) }
        var frontier = [self], visited: Set = [here]
        for _ in 0..<4 {
            var next: [OrderTestRun] = []
            for run in frontier {
                for stop in [port] + inner where !visited.contains(stop) {
                    var copy = run
                    guard (try? copy.hop(to: stop)) != nil else { continue }
                    if stop == port {
                        self = copy
                        return
                    }
                    visited.insert(stop)
                    next.append(copy)
                }
            }
            frontier = next
        }
        throw CommandRejection(.unavailableRoute, "No empty route reaches \(port.rawValue).")
    }

    /// Fly one personal job with whatever starter ship the origin received,
    /// on the best-value departure the freight desk offers. A route that stops
    /// for changed terms while waiting is planned again, as a captain would.
    mutating func deliver(_ job: String, location: SourceLocation = #_sourceLocation) throws {
        let run = try #require(life, sourceLocation: location)
        let visit = try #require(run.active, sourceLocation: location)
        let step = try #require(catalog.campaign(run.source)?.step(visit.id), sourceLocation: location)
        let index = try #require(step.jobs.firstIndex { $0.id == job }, sourceLocation: location)
        let offer = visit.offers[index]
        // Ferries to the pickup are the captain's own cost, not the job's.
        var paid = state.player.credits
        for attempt in 0..<3 where life?.visits.first(where: { $0.id == visit.id })?.decision == nil {
            let ferry = state.player.credits
            try reposition(to: offer.origin)
            paid -= ferry - state.player.credits
            let desk = FreightDesk(state: state, catalog: catalog, planner: livesPlanner, destinations: [offer.destination])
            let preview = try #require(desk.jobs.first { $0.id == offer.id },
                                       "\(job) is not on the \(offer.origin.rawValue) desk", sourceLocation: location)
            let buying = preview.missing > 0 ? [offer.commodity: preview.missing] : [:]
            let plans = preview.options.compactMap {
                try? state.loadPlan(for: $0, buying: buying, offer: offer, catalog: catalog, planner: livesPlanner, spareCargo: .keep)
            }.filter(\.affordable)
            // The best-value departure, which may wait for a cheaper window.
            let plan = try #require(plans.max { $0.forecast.net < $1.forecast.net }, "\(job) has no flight", sourceLocation: location)
            if attempt == 0 {
                // Cargo, fuel and the flight from the pickup all come out of the posted pay.
                #expect(plan.forecast.net >= 150, "\(job) net \(plan.forecast.net)", sourceLocation: location)
            }
            try send(.schedule(.route([ScheduledLeg(plan: plan)]), ship: ship))
            try flyOrders()
        }
        let decision = try #require(life?.visits.first { $0.id == visit.id }?.decision, sourceLocation: location)
        #expect(decision.reason == .delivered && decision.job == job, sourceLocation: location)
        #expect(state.player.credits > paid, "\(job) lost money", sourceLocation: location)
    }

    mutating func decline(location: SourceLocation = #_sourceLocation) throws {
        let run = try #require(life, sourceLocation: location)
        let visit = try #require(run.active, sourceLocation: location)
        let credits = state.player.credits
        try send(.declineCampaign(run.id, step: visit.id))
        #expect(state.player.credits == credits, sourceLocation: location)
    }

    mutating func miss(location: SourceLocation = #_sourceLocation) throws {
        let visit = try #require(life?.active, sourceLocation: location)
        let credits = state.player.credits
        try send(.advanceTime(to: visit.deadline.addingDays(1)))
        #expect(life?.visits.first { $0.id == visit.id }?.decision?.reason == .missed, sourceLocation: location)
        #expect(state.player.credits == credits, "Ignoring a letter never costs money", sourceLocation: location)
    }

    /// The next letter waits for its pacing delay after the decision.
    mutating func expectLetter(_ step: String, after days: Int, location: SourceLocation = #_sourceLocation) throws {
        let run = try #require(life, sourceLocation: location)
        let decided = try #require(run.visits.last?.decision?.at, sourceLocation: location)
        #expect(run.active == nil, sourceLocation: location)
        if days > 1 {
            try send(.advanceTime(to: decided.addingDays(days - 1)))
            #expect(life?.visits.count == run.visits.count, "\(step) opened early", sourceLocation: location)
        }
        try send(.advanceTime(to: decided.addingDays(days)))
        let visit = try #require(life?.active, "\(step) did not open", sourceLocation: location)
        #expect(visit.id == step && visit.openedAt == decided.addingDays(days), sourceLocation: location)
    }

    func expectEnding(_ ending: String?, location: SourceLocation = #_sourceLocation) {
        #expect(life?.active == nil, sourceLocation: location)
        #expect(life?.ending(in: catalog) == ending, sourceLocation: location)
    }
}

private func begin(_ life: CaptainLifeStory, seed: UInt64 = 31) throws -> OrderTestRun {
    var run = try OrderTestRun(origin: life.origin, seed: seed)
    #expect(run.catalog.lives != nil, "The new-career catalog carries the personal edition")
    #expect(run.state.player.boardedShip?.hull.rawValue == "hull." + life.starter)
    // The edition holds the first letter until enough paid trips. Keep earning until it arrives.
    for _ in 0..<12 where run.life?.active == nil { try run.flyPublicJob() }
    let opened = try #require(run.life?.active)
    let threshold = try #require(run.catalog.personalCampaign(life.arc)?.when?.paidTrips)
    #expect(threshold == 6 && run.state.ledger.paidTrips == threshold, "The letter opens on the sixth paid trip")
    #expect(run.life?.source == StoryReference(namespace: CaptainLives.namespace, revision: CaptainLives.revision, story: life.arc))
    #expect(opened.id == life.steps[0])
    #expect(opened.openedAt == run.life?.eligibleAt, "The opening letter has no delay of its own")
    #expect(run.state.personalRuns.count == 1)
    return run
}

struct CaptainLifeStoryTests {
    @Test func theBundledDocumentValidatesAsThreeOriginLives() throws {
        let catalog = GameContent.newCareer.catalog
        let lives = try #require(catalog.lives)
        let authored = try ContentPin(livesDocument())
        #expect(authored.id == CaptainLives.namespace && authored.revision == CaptainLives.revision)
        #expect(authored.document.stories.isEmpty && lives.checksum == authored.checksum)
        try lives.pin.document.validateCampaigns(in: catalog)
        // Each arc opens on its origin after six paid trips, and nothing else.
        // The edition's own gate is the whole rule. Checked by key, since the
        // condition type is still growing.
        let raw = try #require(JSONSerialization.jsonObject(with: livesDocument()) as? [String: Any])
        let gates = try #require(raw["campaigns"] as? [[String: Any]]).map { ($0["when"] as? [String: Any]).map { Set($0.keys) } }
        #expect(gates == Array(repeating: ["origin", "paidTrips"], count: 3))
        #expect(lives.campaigns.map { $0.when?.paidTrips } == [6, 6, 6])
        #expect(lives.checksum == CaptainLives.publishedChecksum, "Revision 1 is frozen")

        var endings = Set<String>(), steps = Set<String>(), jobs = Set<String>()
        let ports = ["mercury-helios-forge": "Mercury", "venus-aerostat-exchange": "Venus", "earth-luna-gateway": "Earth-Luna",
                     "mars-arcadia-exchange": "Mars", "ceres-mining-one": "Ceres", "vesta-quiet-works": "Vesta"]
            .reduce(into: [String: String]()) { $0["station." + $1.key] = $1.value }
        #expect(lives.campaigns.map(\.id) == CaptainLifeStory.all.map(\.arc))
        for (arc, life) in zip(lives.campaigns, CaptainLifeStory.all) {
            #expect(arc.id == life.arc)
            #expect(arc.when?.origin == life.origin && lives.campaign(for: life.origin) == arc)
            #expect(Dictionary(uniqueKeysWithValues: arc.contacts.map { ($0.id, $0.name) }) == life.cast)
            #expect(arc.steps.map(\.id) == life.steps)
            #expect(arc.steps.map { $0.delayDays ?? 0 } == life.delays)
            #expect(arc.affectedSites.isEmpty, "Personal freight never changes a shared industry")
            let hull = try #require(catalog.hulls[ShipHullID(rawValue: "hull." + life.starter)])
            let vessel = hull.stockShip(id: ShipID(rawValue: "lives.check"), serial: 1)
            for step in arc.steps {
                #expect(steps.insert(step.id).inserted)
                #expect((1...2).contains(step.jobs.count) && step.days >= 540)
                for job in step.jobs {
                    #expect(jobs.insert(job.id).inserted)
                    let size = try #require(catalog.commodities[CommodityID(rawValue: job.commodity)]?.cargoUnitsPerItem)
                    #expect(catalog.availableVolume(on: vessel, for: CommodityID(rawValue: job.commodity)) / size >= job.quantity,
                            "\(job.id) must fit a stock \(life.starter)")
                    #expect((job.bonus ?? 0) > 0)
                    // The letter names the load exactly as the freight desk will.
                    let words = ["", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
                                 "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen"]
                    let item = try #require(catalog.commodities[CommodityID(rawValue: job.commodity)]?.displayName)
                    let letter = step.message.lowercased()
                    let load = try #require(letter.range(of: "\(words[job.quantity]) \(item.lowercased())"),
                                            "\(step.id) must name \(job.quantity) \(item)")
                    let origin = try #require(ports[job.origin]).lowercased()
                    let destination = try #require(ports[job.destination])
                    #expect(letter[load.upperBound...].contains("from \(origin)"), "\(job.id) must load from \(origin)")
                    #expect(letter.contains(destination.lowercased()), "\(step.id) must name \(destination) for \(job.id)")
                }
                let letters = step.outcomes.map(\.message)
                #expect(Set(letters).count == letters.count)
                // No letter may assume an optional milestone, or turn a dispute
                // at one company's berth into station news.
                for text in [step.message] + letters {
                    for phrase in ["first invoice", "postcard", "station-wide", "every berth", "the wire", "whole station"] {
                        #expect(!text.lowercased().contains(phrase), "\(step.id) says \(phrase)")
                    }
                }
                for (key, outcome) in zip(step.jobs.map(\.id) + ["declined", "missed"], step.outcomes) {
                    if let ending = outcome.ending {
                        #expect(endings.insert(ending).inserted, "\(ending) repeats")
                        #expect(life.endings["\(step.id).\(key)"] == ending)
                    }
                }
            }
            // The opening never ends the story. A missed invitation reconnects later on a different path.
            let opening = arc.steps[0]
            #expect(opening.outcomes.allSatisfy { $0.next != nil })
            #expect(Set(opening.jobs.map { $0.delivered.next }) == [life.steps[1], life.steps[2]])
            #expect(opening.declined.next == life.steps[3] && opening.missed.next == life.steps[3])
            #expect(arc.steps[1...3].allSatisfy { step in step.jobs.allSatisfy { $0.delivered.next == life.steps[4] } })
            #expect(arc.steps[4].outcomes.allSatisfy { $0.ending != nil })
        }
        #expect(endings.count == 30)
    }

    @Test func onlyTheMatchingOriginReceivesALife() throws {
        let catalog = GameContent.newCareer.catalog
        let lives = try #require(catalog.lives)
        for origin in CaptainOrigin.allCases where !CaptainLifeStory.all.contains(where: { $0.origin == origin }) {
            #expect(lives.campaign(for: origin) == nil, "\(origin) keeps its earlier career without a life")
        }
        for life in CaptainLifeStory.all {
            var run = try OrderTestRun(origin: life.origin)
            for _ in 0..<12 where run.life == nil { try run.flyPublicJob() }
            #expect(run.state.personalRuns.map(\.source.story) == [life.arc])
            for arc in lives.campaigns {
                #expect(run.state.qualifies(for: arc, namespace: CaptainLives.namespace, catalog: catalog) == (arc.id == life.arc),
                        "\(life.origin) and \(arc.id)")
            }
        }
    }

    /// Fly every job once with the starting ship and settle every ending.
    @Test(arguments: CaptainLifeStory.all, [31, 812] as [UInt64])
    func everyBranchIsPlayableFromTheStarterShip(_ life: CaptainLifeStory, seed: UInt64) throws {
        let s = life.steps, delay = life.delays
        let opening = try begin(life, seed: seed)
        let source = try #require(opening.life?.source)
        let jobs = try #require(opening.catalog.campaign(source)).steps.map { $0.jobs.map(\.id) }

        var first = opening
        try first.deliver(jobs[0][0])
        try first.expectLetter(s[1], after: delay[1])
        var settled = first
        try settled.decline()
        settled.expectEnding(life.endings["\(s[1]).declined"])
        settled = first
        try settled.miss()
        settled.expectEnding(life.endings["\(s[1]).missed"])
        var late = first
        try late.deliver(jobs[1][0])
        try late.coldLoad()
        if late.state.isPaused { try late.send(.setPaused(false)) }
        try late.expectLetter(s[4], after: delay[4])
        settled = late
        try settled.deliver(jobs[4][0])
        settled.expectEnding(life.endings["\(s[4]).\(jobs[4][0])"])
        try late.decline()
        late.expectEnding(life.endings["\(s[4]).declined"])
        late = first
        try late.deliver(jobs[1][1])
        try late.expectLetter(s[4], after: delay[4])

        var second = opening
        try second.deliver(jobs[0][1])
        try second.expectLetter(s[2], after: delay[2])
        settled = second
        try settled.decline()
        settled.expectEnding(life.endings["\(s[2]).declined"])
        settled = second
        try settled.miss()
        settled.expectEnding(life.endings["\(s[2]).missed"])
        late = second
        try late.deliver(jobs[2][0])
        try late.expectLetter(s[4], after: delay[4])
        settled = late
        try settled.deliver(jobs[4][1])
        settled.expectEnding(life.endings["\(s[4]).\(jobs[4][1])"])
        try late.miss()
        late.expectEnding(life.endings["\(s[4]).missed"])
        late = second
        try late.deliver(jobs[2][1])
        try late.expectLetter(s[4], after: delay[4])

        // Declining and missing the opening both reconnect years later.
        var declined = opening
        try declined.decline()
        try declined.expectLetter(s[3], after: delay[3])
        settled = declined
        try settled.decline()
        settled.expectEnding(life.endings["\(s[3]).declined"])
        try declined.deliver(jobs[3][0])
        try declined.expectLetter(s[4], after: delay[4])

        var silent = opening
        try silent.miss()
        try silent.expectLetter(s[3], after: delay[3])
        settled = silent
        try settled.miss()
        settled.expectEnding(life.endings["\(s[3]).missed"])
        try silent.deliver(jobs[3][1])
        try silent.expectLetter(s[4], after: delay[4])
    }
}
