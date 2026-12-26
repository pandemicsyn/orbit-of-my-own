import Foundation
import GameContent
@testable import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

/// Beta 26 personal storylines. The `orbit.` namespace belongs to the game,
/// so the playable checks install the same document under a rehearsal name.
/// If the game later bundles `orbit.lives`, disable that copy here so each
/// captain still receives exactly one life.
private let rehearsal = "rehearsal.lives"
private let livesPlanner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())

private func livesDocument(namespace: String? = nil) throws -> Data {
    let package = (0..<3).reduce(URL(fileURLWithPath: #filePath)) { path, _ in path.deletingLastPathComponent() }
    let data = try Data(contentsOf: package.appendingPathComponent("Sources/GameContent/Resources/CaptainLives.json"))
    guard let namespace else { return data }
    let text = String(decoding: data, as: UTF8.self)
    #expect(text.components(separatedBy: "\"namespace\": \"orbit.lives\"").count == 2)
    return Data(text.replacingOccurrences(of: "\"namespace\": \"orbit.lives\"", with: "\"namespace\": \"\(namespace)\"").utf8)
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
             steps: ["halfpenny", "kit-ticket", "tender", "one-galley", "buyback"], delays: [0, 480, 480, 1_095, 900],
             endings: ["kit-ticket.declined": "park-colors", "kit-ticket.missed": "short-handed",
                       "tender.declined": "parks-note", "tender.missed": "tramp-work",
                       "one-galley.declined": "two-chairs", "one-galley.missed": "held-the-slot",
                       "buyback.deposit-run": "both-boats", "buyback.payroll-run": "park-and-family",
                       "buyback.declined": "close-enough", "buyback.missed": "on-the-wall"]),
        CaptainLifeStory(arc: "watch", origin: .offWatch, starter: "petrel",
             cast: ["tamsin": "Tamsin", "del": "Del Ibarra", "ada": "Ada Suri"],
             steps: ["aster", "terrace", "cruise", "four-bells", "mediator"], delays: [0, 450, 480, 1_095, 900],
             endings: ["terrace.declined": "pear-crumble", "terrace.missed": "first-year",
                       "cruise.declined": "chief-of-the-boat", "cruise.missed": "half-built",
                       "four-bells.declined": "saving-the-chair", "four-bells.missed": "next-leave",
                       "mediator.scanner-boards": "same-room", "mediator.aster-cells": "station-kept",
                       "mediator.declined": "next-season", "mediator.missed": "the-archive"]),
        CaptainLifeStory(arc: "belt", origin: .beltRat, starter: "cicada",
             cast: ["ren": "Ren Dlamini", "luz": "Luz Vega", "imani": "Imani Vale"],
             steps: ["berth-window", "luz-season", "ren-season", "corvid", "strike"], delays: [0, 480, 480, 1_095, 900],
             endings: ["luz-season.declined": "good-day", "luz-season.missed": "down-to-nine",
                       "ren-season.declined": "by-liner", "ren-season.missed": "turnaround",
                       "corvid.declined": "regular-money", "corvid.missed": "the-plate",
                       "strike.picket-food": "walked-back-in", "strike.clinic-water": "split-terms",
                       "strike.declined": "season-turned", "strike.missed": "that-season"]),
    ]
}

private extension OrderTestRun {
    var life: CampaignRun? { state.campaigns.first { $0.source.namespace == rehearsal } }

    mutating func flyOrders(limit: Int = 400) throws {
        for _ in 0..<limit {
            guard state.orders.active != nil, let step = state.schedule.nextBoundary else {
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

    /// Fly one personal job with whatever starter ship the origin received.
    mutating func deliver(_ job: String, location: SourceLocation = #_sourceLocation) throws {
        let run = try #require(life, sourceLocation: location)
        let visit = try #require(run.active, sourceLocation: location)
        let step = try #require(catalog.campaign(run.source)?.step(visit.id), sourceLocation: location)
        let index = try #require(step.jobs.firstIndex { $0.id == job }, sourceLocation: location)
        let offer = visit.offers[index]
        try reposition(to: offer.origin)
        let desk = FreightDesk(state: state, catalog: catalog, planner: livesPlanner, destinations: [offer.destination])
        let preview = try #require(desk.jobs.first { $0.id == offer.id }, "\(job) is not on the \(offer.origin.rawValue) desk",
                                   sourceLocation: location)
        let plan = try #require(preview.best, "\(job) has no flight", sourceLocation: location)
        // Cargo, fuel and the flight from the pickup all come out of the posted pay.
        #expect(plan.affordable && plan.forecast.net >= 150, "\(job) net \(plan.forecast.net)", sourceLocation: location)
        let paid = state.player.credits
        try send(.schedule(.route([ScheduledLeg(plan: plan)]), ship: ship))
        try flyOrders()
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
    run.catalog = try run.catalog.installingContent(livesDocument(namespace: rehearsal))
    #expect(run.state.player.boardedShip?.hull.rawValue == "hull." + life.starter)
    // Engines may gate the opening letter on later play. Keep earning until it arrives.
    for _ in 0..<12 where run.life?.active == nil { try run.flyPublicJob() }
    let opened = try #require(run.life?.active)
    #expect(run.life?.source.story == life.arc && opened.id == life.steps[0])
    #expect(opened.openedAt == run.life?.eligibleAt, "The opening letter has no delay of its own")
    #expect(run.state.campaigns.filter { $0.source.namespace == rehearsal }.count == 1)
    return run
}

struct CaptainLifeStoryTests {
    @Test func theBundledDocumentValidatesAsThreeOriginLives() throws {
        let catalog = GameContent.newCareer.catalog
        let pin = try ContentPin(livesDocument())
        #expect(pin.id == "orbit.lives" && pin.revision == 1 && pin.document.stories.isEmpty)
        try pin.document.validateCampaigns(in: catalog)
        // The rehearsal copy goes through the complete installation path.
        let installed = try catalog.installingContent(livesDocument(namespace: rehearsal))
        #expect(installed.contentPacks.first { $0.id == rehearsal }?.campaigns.map(\.id) == ["family", "watch", "belt"])

        var endings = Set<String>(), steps = Set<String>(), jobs = Set<String>()
        let ports = ["mercury-helios-forge": "Mercury", "venus-aerostat-exchange": "Venus", "earth-luna-gateway": "Earth-Luna",
                     "mars-arcadia-exchange": "Mars", "ceres-mining-one": "Ceres", "vesta-quiet-works": "Vesta"]
            .reduce(into: [String: String]()) { $0["station." + $1.key] = $1.value }
        for (arc, life) in zip(pin.campaigns, CaptainLifeStory.all) {
            #expect(arc.id == life.arc)
            // The engine, not this document, decides how much play comes first.
            // `begin` keeps earning so the playable checks survive that gate.
            #expect(arc.when == .init(deliveries: nil, origin: life.origin, deliveredLane: nil, award: nil, ending: nil))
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
                    #expect(letter.contains("\(words[job.quantity]) \(item.lowercased())"), "\(step.id) must name \(job.quantity) \(item)")
                    for port in [job.origin, job.destination] {
                        let name = try #require(ports[port])
                        #expect(letter.contains(name.lowercased()), "\(step.id) must name \(name) for \(job.id)")
                    }
                }
                let letters = step.outcomes.map(\.message)
                #expect(Set(letters).count == letters.count)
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
        let catalog = try GameContent.newCareer.catalog.installingContent(livesDocument(namespace: rehearsal))
        let arcs = try #require(catalog.contentPacks.first { $0.id == rehearsal }?.campaigns)
        for origin in CaptainOrigin.allCases {
            var run = try OrderTestRun(origin: origin)
            run.catalog = catalog
            // As much play as `begin` allows, so a later engine gate can't make this pass vacuously.
            for _ in 0..<12 where run.life == nil { try run.flyPublicJob() }
            let owner = CaptainLifeStory.all.first { $0.origin == origin }
            #expect(run.life?.source.story == owner?.arc, "\(origin)")
            for arc in arcs {
                #expect(run.state.qualifies(for: arc, namespace: rehearsal, catalog: run.catalog) == (arc.id == owner?.arc),
                        "\(origin) and \(arc.id)")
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
