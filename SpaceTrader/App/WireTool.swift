import Foundation
import GameCore

enum WireTool: String, CaseIterable, Sendable {
    case observe = "get_universe"
    case validate = "validate_content"
    case simulate = "simulate_scenario"
    case propose = "install_content_pack"
    case commission = "commission_surprise"
    case agreement = "get_game_master"
    case episode = "commission_episode"

    private var summary: String {
        switch self {
        case .agreement: "Read the captain’s current standing limits and whether an episode may be contributed. Never returns hidden stories, dates or account balances."
        case .episode: "Use one prepaid issue under the current Game Master agreement. Omit pack for a sealed local selection. A supplied pack is visible to the client and must contain one temporary system story with no filings or permanent outcomes. Reuse the same ID and terms on retry."
        case .observe: "Read public markets, freight, passenger demand, Starliner schedules, hulls, shipyard schedules, live news, industries, workshops, settlement plans, inspection dates, shortages and supported supplier programs."
        case .validate: "Check an open Wire pack against the active catalog. Requires Game Master access or higher."
        case .simulate: "Compare draft stories, campaigns, original ships, builder changes, industrial charters and series against a copy of the public economy. A design trial compares all refits and a class benchmark. A builder trial compares regional sales, service, parts and used prices. A series replays matched loads. Each charter bid assumes funding and tests construction, crew demand, supplies, production and exports on independent copies. Test every reachable choice, stockouts, starter work, return flights and disruption of approved routes. Use the returned baselineId to retest edits. No future news. Requires Game Master access or higher."
        case .propose: "Send one validated pack for in-game review. Only the captain can install it. Requires World Builder access."
        case .commission: "Request one hidden system event from the local generator. The game chooses a scenario and a date. Return only its receipt. Reuse requestId for retries. Requires Game Master access or higher."
        }
    }

    typealias Object = OrbitMCP.Object
    private static func object(_ fields: Object, required: [String]? = nil) -> Object {
        ["type": "object", "properties": fields, "required": required ?? fields.keys.sorted(), "additionalProperties": false]
    }
    private static func list(_ item: Object, max: Int, min: Int = 1) -> Object {
        ["type": "array", "items": item, "minItems": min, "maxItems": max]
    }
    private static func int(_ min: Int, _ max: Int? = nil) -> Object {
        var field: Object = ["type": "integer", "minimum": min]
        if let max { field["maximum"] = max }
        return field
    }
    private static func text(_ max: Int) -> Object { ["type": "string", "minLength": 1, "maxLength": max] }

    private static var shipDesign: Object {
        let point = object(["x": int(0, 2047), "y": int(0, 2047)])
        let tile = object(["left": int(0, 2047), "top": int(0, 2047), "width": int(8, 2048),
                           "height": int(8, 2048), "x": int(0, 2047), "y": int(0, 2047)])
        let slot = object([
            "part": ["type": "string", "enum": ShipSystem.allCases.map(\.rawValue) + UtilityFitting.allCases.map(\.rawValue)],
            "name": text(46), "note": text(240), "roots": list(point, max: 4), "layer": tile
        ])
        let room = object(["title": text(40), "note": text(240), "x": int(0, 2047),
                           "y": int(0, 2047), "width": int(24, 2048)])
        var drawing = object([
            "stock": text(64), "sheet": text(64), "metres": int(12, 500), "story": text(400),
            "slots": list(slot, max: 4, min: 4), "deck": tile, "rooms": list(room, max: 12, min: 3),
            "pads": list(point, max: 4, min: 2), "hatch": point, "socket": point,
            "berthWidth": int(500, 1200), "berthBottom": int(620, 720)
        ])
        drawing["description"] = "Reference distinct stock and sheet PNG assets by ID. Top-left pixels. One tile per licensed system, utility and deck. Roots must be opaque on hull and tile."
        let charter = object(["signature": text(240), "licensedFrom": ["type": "string", "enum": Shipbuilder.factoryBuilders.map(\.rawValue)]])
        var design = object([
            "name": text(18), "builder": text(36), "charter": charter,
            "classHull": ["type": "string", "description": "A hull with designClass in get_universe. Inherits tier, handling, bays and work permissions."],
            // NewShipDesign checks the upper bounds against the chosen live
            // class. A fixed ceiling here can exclude an entire new hull.
            "role": text(32), "summary": text(220), "hold": int(5), "tank": int(13),
            "seats": int(0, 8), "dryMass": int(1), "driveRating": int(1), "price": int(1),
            "launchInDays": int(1, 3650), "dealers": list(text(64), max: 3), "drawing": drawing,
            "plating": ["type": "string", "enum": ShipDesign.Plating.allCases.map(\.rawValue)],
            "cabin": ["type": "string", "enum": ShipDesign.Cabin.allCases.map(\.rawValue)]
        ], required: ["name", "builder", "classHull", "role", "summary", "hold", "tank", "seats", "dryMass",
                      "driveRating", "price", "launchInDays", "dealers", "plating", "drawing"])
        design["description"] = "Original ship. Include charter only for a new builder. Keep class seats, price 100–125%, hold ±20%, drive, mass and tank ±10%. Stronger builds require a premium. One permanent filing per pack."
        return design
    }

    private static var builderChange: Object {
        var change = object([
            "builder": text(36), "summary": text(280), "serviceName": text(42),
            "servicePorts": list(text(64), max: 4), "closeInDays": int(1, 36500),
            "withdrawal": object(["inDays": int(1, 36500), "ports": list(text(64), max: 6)])
        ], required: ["builder", "summary", "serviceName", "servicePorts"])
        change["description"] = "Permanent filing. Withdraw a subset of territories, close all factories, or do both in order. Use a builder name and station IDs from get_universe. Service yards stock parts."
        return change
    }

    private static var industryCharter: Object {
        let bid = object([
            "station": text(64), "name": text(26), "trade": text(46), "installer": text(64),
            "annualUnits": int(2, 12), "residents": int(12, 96), "unitsIn": int(1, 4),
            "unitsOut": int(1, 3), "batchesMilliPerDay": int(15, 90)
        ], required: ["station", "name", "trade", "annualUnits", "residents", "unitsIn", "unitsOut", "batchesMilliPerDay"])
        var charter = object([
            "product": text(22), "input": text(64), "supplier": text(64), "buyer": text(64),
            "cargoUnits": int(1, 3), "basePrice": int(55, 180), "bids": list(bid, max: 2, min: 2)
        ])
        charter["description"] = "One permanent new product and two rival workshops. Use empty stories and a fresh namespace of at most 54 characters. Pick a surplus input source, a buyer and two distinct underserved stations with passenger links. Installer defaults to Vesta. The game sets pay and tests starter range. Funding still takes real deliveries."
        return charter
    }

    private static var pack: Object {
        let string = ["type": "string"]
        let id: Object = ["type": "string", "maxLength": 64, "pattern": "^[a-z][a-z0-9.-]*$"]
        let impact = object([
            "station": id, "commodity": id, "supplyMilliPerDay": int(-750, 750), "demandMilliPerDay": int(0, 750),
            "batchUnits": int(-300, 300), "delayDays": int(0, 1_035)
        ], required: ["station", "commodity"])
        let story = object([
            "id": id, "headline": ["type": "string", "maxLength": 78], "report": string, "update": string,
            "resolution": string, "leadDays": int(1, 730), "durationDays": int(50, 1_200), "recoveryDays": int(1, 365),
            "slot": ["type": "string", "enum": ["heat", "scrap", "relay"],
                     "description": "System stories use scrap or relay and affect at least two ports. Other stories use heat."],
            "scope": ["type": "string", "enum": ["Station", "Planet", "Regional", "System"]],
            "impacts": list(impact, max: 18), "supplyProgram": id, "artwork": id
        ], required: ["id", "slot", "scope", "headline", "report", "update", "resolution", "leadDays",
                      "durationDays", "recoveryDays", "impacts"])
        let change = object([
            "site": id, "status": ["type": "string", "enum": IndustryChange.Status.allCases.map(\.rawValue)],
            "owner": ["type": "string", "maxLength": 64, "description": "Required for acquired."]
        ], required: ["site", "status"])
        let outcome = object([
            "message": string, "industry": change,
            "next": ["type": "string", "description": "ID of a later step. Use exactly one of next and ending."],
            "ending": id
        ], required: ["message"])
        let job = object([
            "id": id, "name": string, "sender": id, "origin": id, "destination": id, "commodity": id,
            "quantity": int(1, 80), "payment": int(1, 25_000), "bonus": int(0, 12_500), "delivered": outcome
        ], required: ["id", "name", "sender", "origin", "destination", "commodity", "quantity", "payment", "delivered"])
        let step = object([
            "id": id, "sender": id, "message": string, "delayDays": int(0, 36_500), "days": int(60, 3_650),
            "industry": change, "jobs": list(job, max: 2), "declined": outcome, "missed": outcome
        ], required: ["id", "sender", "message", "days", "jobs", "declined", "missed"])
        var collected = id
        collected["description"] = "A hulls[].id of a game-supplied model. Ships launched or designed through packs are not accepted yet. Counts once registered, including after a trade-in."
        var commission = object(["id": id, "deliveries": int(1, 100)], required: ["id"])
        commission["description"] = "A commissions[].id from get_universe. Omit deliveries for an offered relationship. Otherwise 1 to that commission's limit. A customer only one origin can earn, such as family for ownName captains, rejects a conflicting when.origin or personal story."
        var personal = object([
            "story": ["type": "string", "enum": CaptainLives.origins.keys.sorted()],
            "result": id
        ])
        personal["description"] = "A named ending from personalStories in get_universe. Each story belongs to one origin, so a conflicting when.origin is rejected."
        var gate = object([
            "deliveries": int(1, 10_000), "deliveredLane": id,
            "origin": ["type": "string", "enum": CaptainOrigin.allCases.map(\.rawValue)],
            "award": object(["program": id, "reason": ["type": "string", "enum": ["qualified", "declined", "expired"]]]),
            "ending": object(["campaign": id, "result": id]),
            "paidTrips": int(1, 10_000), "collected": collected, "commission": commission, "personal": personal
        ], required: [])
        gate["description"] = "Every supplied condition must hold. paidTrips, collected, commission and personal read the captain's private career. A campaign using them, or following one through ending, cannot change an industrial site."
        let campaign = object([
            "id": id, "title": string, "when": gate, "artwork": id,
            "contacts": list(object(["id": id, "name": string, "role": string]), max: 8),
            "steps": list(step, max: 8)
        ], required: ["id", "title", "contacts", "steps"])
        let launch = object([
            "baseHull": ["type": "string", "description": "An approved hull with supportsVariant in get_universe."],
            "series": ["type": "string", "maxLength": 10], "summary": ["type": "string", "maxLength": 220],
            "price": ["type": "integer", "description": "Above list, up to 15% higher."],
            "driveRating": ["type": "integer", "description": "Above the parent's rating, up to 10% higher."],
            "tank": ["type": "integer", "description": "Original tank capacity through 10% more."],
            "paint": ["type": "string", "enum": ShipLivery.allCases.map(\.rawValue)],
            "launchInDays": int(1, 3_650), "overlapDays": int(90, 7_300), "serviceDays": int(365, 36_500),
            "serviceName": ["type": "string", "maxLength": 42], "servicePort": id
        ])
        let revision = int(1, 1_000_000)
        return object([
            "schemaVersion": int(1, 1), "namespace": id, "revision": revision, "title": string,
            "shipDesign": shipDesign, "builderChange": builderChange, "industryCharter": industryCharter,
            "shipLaunch": launch, "stories": list(story, max: 12, min: 0), "campaigns": list(campaign, max: 4, min: 0),
            "assets": list(object(["id": id, "sha256": string, "png": string]), max: 12, min: 0),
            "requires": ["type": "array", "items": object(["namespace": id, "minimumRevision": revision])]
        ], required: ["schemaVersion", "namespace", "revision", "title", "stories"])
    }

    var schema: Object {
        let input: Object
        switch self {
        case .observe, .agreement: input = Self.object([:])
        case .episode:
            input = Self.object([
                "requestId": ["type": "string", "pattern": "^[a-zA-Z0-9._-]{1,80}$"],
                "theme": ["type": "string", "enum": WireMandate.Theme.allCases.map(\.rawValue)],
                "pack": Self.pack
            ], required: ["requestId", "theme"])
        case .commission:
            input = Self.object([
                "requestId": ["type": "string", "pattern": "^[a-zA-Z0-9._-]{1,80}$"],
                "scope": ["type": "string", "enum": ["system"]], "withinGameYears": Self.int(1, 100),
                "count": Self.int(1, 1), "lastingOutcomes": ["type": "string", "enum": ["approved-only"]]
            ])
        case .validate, .propose: input = Self.object(["pack": Self.pack])
        case .simulate:
            input = Self.object([
                "pack": Self.pack, "startInDays": Self.int(0, 3_650), "observeDays": Self.int(30, 730),
                "baselineId": ["type": "string", "description": "Reuse the last starting snapshot for this access grant."]
            ], required: ["pack"])
        }
        return ["name": rawValue, "description": summary, "inputSchema": input,
                "annotations": ["readOnlyHint": self != .commission && self != .propose && self != .episode,
                                "destructiveHint": false, "openWorldHint": false, "idempotentHint": true]]
    }
}

/// Decode again at the game boundary. A local client cannot assert its own
/// permissions or choose the file, save, date or effect behind a commission.
enum OrbitToolRequest: Sendable {
    case observe
    case agreement
    case episode(id: String, theme: WireMandate.Theme, pack: Data?)
    case commission(id: String, years: Int)
    case pack(WireTool, Data)
    case simulate(Data, baseline: String?, offset: Int, days: Int)

    init(_ data: Data, access: AgentAccess) throws {
        let invalid = ContentError("Request", "Check the tool name and arguments against tools/list.")
        guard data.count <= WireSocket.limit,
              let object = try? JSONSerialization.jsonObject(with: data) as? OrbitMCP.Object,
              let name = object["name"] as? String, let tool = WireTool(rawValue: name),
              let args = object["arguments"] as? OrbitMCP.Object else { throw invalid }
        guard access.permits(tool) else {
            throw ContentError("Access", "The captain has not enabled this tool in Wire Library.")
        }
        switch tool {
        case .observe, .agreement:
            guard args.isEmpty else { throw invalid }
            self = tool == .observe ? .observe : .agreement
        case .episode:
            guard let id = args["requestId"] as? String, let topic = args["theme"] as? String,
                  let theme = WireMandate.Theme(rawValue: topic),
                  Set(args.keys).isSubset(of: ["requestId", "theme", "pack"]),
                  args["pack"] == nil || args["pack"] is OrbitMCP.Object else { throw invalid }
            self = .episode(id: id, theme: theme, pack: (args["pack"] as? OrbitMCP.Object).map(OrbitMCP.encode))
        case .commission:
            struct Terms: Decodable {
                let requestId, scope, lastingOutcomes: String
                let count, withinGameYears: Int
            }
            guard args.count == 5, let terms = try? JSONDecoder().decode(Terms.self, from: OrbitMCP.encode(args)),
                  terms.scope == "system", terms.count == 1, terms.lastingOutcomes == "approved-only",
                  (1...100).contains(terms.withinGameYears) else { throw invalid }
            self = .commission(id: terms.requestId, years: terms.withinGameYears)
        case .simulate:
            struct Options: Decodable {
                let baselineId: String?
                let startInDays, observeDays: Int?
            }
            guard let pack = args["pack"] as? OrbitMCP.Object,
                  Set(args.keys).isSubset(of: ["pack", "baselineId", "startInDays", "observeDays"]),
                  !args.values.contains(where: { $0 is NSNull }),
                  let options = try? JSONDecoder().decode(Options.self, from: OrbitMCP.encode(args)),
                  (0...3_650).contains(options.startInDays ?? 0), (30...730).contains(options.observeDays ?? 365) else { throw invalid }
            self = .simulate(OrbitMCP.encode(pack), baseline: options.baselineId, offset: options.startInDays ?? 0,
                             days: options.observeDays ?? 365)
        case .validate, .propose:
            guard args.count == 1, let pack = args["pack"] as? OrbitMCP.Object else { throw invalid }
            self = .pack(tool, OrbitMCP.encode(pack))
        }
    }
}
