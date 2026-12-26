import GameContent
import GameCore
import Testing
@testable import EconomyReport

struct ReportArgumentsTests {
    private func parse(_ line: String) throws -> ReportArguments {
        try ReportArguments(line.split(separator: " ").map(String.init))
    }

    @Test func specialistTracksAreOptInForBothProgressionEntryPoints() throws {
        #expect(CareerTrack.defaults == [.freight, .single, .stock, .used, .courier, .gas, .passenger])
        for (track, targets) in [(CareerTrack.express, ["swift", "shrike", "albatross"]),
                                 (.heavy, ["mule", "caravel", "bastion", "massif"])] {
            #expect(track.targets == targets)
            for command in ["--ships", "--progression"] {
                let args = try parse("\(command) --track \(track.rawValue) --worlds 1 --first-seed 31")
                #expect(args.values["--track"] == track.rawValue)
            }
        }
    }

    @Test func malformedDuplicateOrMisplacedOptionsNeverRunSomethingElse() throws {
        for line in [
            "--routes --line ceres,,vesta", "--routes --line ceres,mars --line ceres,vesta", "--routes --lines ceres,vesta",
            "--routes --line ceres", "--routes --line ceres,vesta,mars", "--routes --line mars,venus", "--routes --line ceres,ceres",
            "--standing --line ceres,vesta", "--routes --seeds 1,,17", "--routes --seeds 1,1", "--routes --trips 0",
            "--routes stray", "--routes --standing", "--events --routes", "--supply --demand routePercent=6",
            "--earnings --demand routePercent=6", "--earnings --legs 30", "--earnings --licensed --demand off",
            "--routes --demand", "--routes --demand bogus=1", "--routes --demand routePercent=6,routePercent=7",
            "--routes --demand seasonDays=0", "--routes --demand supplyRecoveryDays=0", "--progression --worlds",
            "--track freight", "--progression --first-seed 7", "--ships --first-seed 7", "--ships --track bogus",
            "--progression --worlds 0", "--recommendations --priority fastest", "--earnings --hull hull.nothing",
            "--settlements --demand routePercent=6",
            "--routes --demand ,,", "--routes --demand ,", "--routes --demand supplyPercent=7,,lowestPercent=-32",
            "--routes --demand supplyPercent=7,", "--routes --demand ,supplyPercent=7", "--routes --demand supplyPercent=",
            "--routes --demand =7", "--routes --demand supplyPercent=7=8", "--ships --demand ,,",
            "--earnings --licensed --demand supplyPercent=7,,lowestPercent=-32",
        ] {
            #expect(throws: RouteSurveyError.self, "\(line)") {
                let arguments = try parse(line)
                if arguments.survey == "--routes" { _ = try RouteSurveyOptions(arguments) }
            }
        }
    }

    @Test func demandKeepsOffApartFromTheShippedRules() throws {
        let shipped = try #require(GameContent.newCareer.catalog.freightDemand)
        let none = try parse("--routes")
        #expect(none.demand == nil)
        let off = try parse("--routes --demand off")
        #expect(off.demand == .some(nil))
        let custom = try parse("--routes --demand routePercent=6,lowestPercent=-30")
        var expected = shipped
        expected.routePercent = 6
        expected.lowestPercent = -30
        #expect(custom.demand == .some(expected))

        // A career built with each choice posts what the header says.
        #expect(Playthrough(GameContent.newCareer, demand: none.demand).catalog.freightDemand == shipped)
        #expect(Playthrough(GameContent.newCareer, demand: off.demand).catalog.freightDemand == nil)
        #expect(Playthrough(GameContent.newCareer, demand: custom.demand).catalog.freightDemand == expected)
        // The unlicensed laboratory never has market rates to replace.
        #expect(Playthrough(demand: custom.demand).catalog.freightDemand == nil)
    }

    @Test func aValidRouteCommandParsesEveryOption() throws {
        let options = try RouteSurveyOptions(parse(
            "--routes --seeds 2,6 --trips 40 --priorities daily --origins courier --line ceres,vesta --menu --no-alternatives"))
        #expect(options.seeds == [2, 6] && options.trips == 40 && options.priorities == [.daily] && options.origins == [.courier])
        #expect(options.line?.0 == ceres && options.line?.1 == StationID(rawValue: "station.vesta-quiet-works"))
        #expect(options.menu && !options.alternatives)
        #expect(try parse("--earnings --licensed --worlds 3 --legs 25 --hull hull.massif").count("--legs", default: 30, in: 1...200) == 25)
    }

    /// The licensed survey must compare opposite configurations: catalog
    /// rates never carry market terms, and live rates do.
    @Test func licensedHullRunsCompareCatalogAndLiveRates() throws {
        let rules = try #require(GameContent.newCareer.catalog.freightDemand)
        let model = try #require(GameContent.newCareer.catalog.hulls[ShipHullID(rawValue: "hull.cicada")])
        let still = try licensedHullRun(model, fitted: false, seed: 1, legs: 12, rules: nil)
        let live = try licensedHullRun(model, fitted: false, seed: 1, legs: 12, rules: rules)
        #expect(still.legs == 12 && live.legs == 12 && !still.stalled && !live.stalled)
        #expect(still.adjusted == 0 && still.adjustment == 0)
        #expect(live.adjusted > 0 && live.adjustedBase > 0)
        #expect(still.contracts > 0 && live.contracts > 0)
    }

    /// Even samples take the mean of the two middle values.
    @Test func mediansUseBothMiddleValuesOfAnEvenSample() {
        #expect(surveyMedian([]) == nil)
        #expect(surveyMedian([4]) == 4)
        #expect(surveyMedian([3, 1, 2]) == 2)
        #expect(surveyMedian([4, 1, 3, 2]) == 2.5)
        #expect(surveyMedian([10, 20]) == 15)
        #expect(surveyMedian([5, 5, 1, 9]) == 5)
    }

    /// Beta 22 and `--recommendations --immediate --demand off` failed with
    /// "Economy check failed missingContent" here. The Belt Rat's Cicada,
    /// world 1, reaches Mercury on trip 9 with an empty tank; the only route
    /// out, to Venus, waits 109 days for its window. Leave-now advice has
    /// nothing to fly, so this career stops with that reason and the rest
    /// of the survey continues.
    @Test func anImmediateDryDockStopsOneCareerWithItsReason() throws {
        let run = try recommendationRun(origin: .beltRat, seed: 1, priority: .balanced, immediate: true,
                                        demand: .some(nil))
        #expect(run.trips.map(\.trip) == Array(2...9))
        let last = try #require(run.trips.last)
        #expect(last.corridor == "station.mercury-helios-forge/station.venus-aerostat-exchange")
        #expect(last.mix == LoadMix(freight: true) && last.forecast == 298 && last.realized == 298 && last.cash == 10_137)
        #expect(run.stop == RecommendationStop(
            trip: 10, port: StationID(rawValue: "station.mercury-helios-forge"),
            reason: "no load leaves now; 13 loads to station.venus-aerostat-exchange wait for a window, " +
                "the first in 109.3 days, best net 890 cr; tank 0/68, 10137 cr"))
        // Waiting is allowed without --immediate: the same career flies on.
        let waiting = try recommendationRun(origin: .beltRat, seed: 1, priority: .balanced, immediate: false,
                                            demand: .some(nil), trips: 2...10)
        #expect(waiting.stop == nil && waiting.trips.count == 9)
    }

    @Test func loadModesNameEveryPartOfAMixedLoad() {
        #expect(LoadMix().name == "empty" && !LoadMix().isMixed)
        #expect(LoadMix(freight: true).name == "freight")
        #expect(LoadMix(cabin: true).name == "cabin")
        #expect(LoadMix(spot: true).name == "spot")
        #expect(LoadMix(freight: true, spot: true).name == "freight+spot" && LoadMix(freight: true, spot: true).isMixed)
        #expect(LoadMix(freight: true, cabin: true, spot: true).name == "freight+cabin+spot")
    }
}
