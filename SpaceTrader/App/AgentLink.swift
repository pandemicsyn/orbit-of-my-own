import Foundation
import GameCore
import Observation

enum AgentAccess: String, CaseIterable {
    case off = "Off", observer = "Observer", director = "Game Master", builder = "World Builder"

    func permits(_ tool: WireTool) -> Bool {
        // Adding a new capability must force an explicit access decision.
        switch tool {
        case .observe: self != .off
        case .validate, .simulate, .commission, .agreement, .episode: self == .director || self == .builder
        case .propose: self == .builder
        }
    }

    var explanation: String {
        switch self {
        case .off: "Local agents are disconnected. Your confirmed commissions still run."
        case .observer: "Agents can read public prices, routes, hulls and published news."
        case .director: "Agents can read public data, rehearse stories and book a supplier event. Contributions also need a standing agreement under Surprises."
        case .builder: "Includes Game Master access. Agents can send story packs for you to review and install here."
        }
    }

    static var configuration: String? {
        guard let path = Bundle.main.executableURL?.path else { return nil }
        let server: OrbitMCP.Object = ["command": path, "args": ["--orbit-mcp"]]
        return String(decoding: OrbitMCP.encode(["mcpServers": ["orbit": server]]), as: UTF8.self)
    }
}

/// One opt-in session for the one live GameStore. The session token binds
/// both work in flight and the listener to the current permission grant.
@MainActor @Observable
final class AgentLink {
    struct Proposal: Sendable, Equatable {
        let data: Data
        let title: String
    }

    /// An app-only witness of one permission grant: equal only while the
    /// same grant stands. It is never encoded, sent, saved or shown.
    struct Session: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
        private let id = UUID()
        fileprivate init() {}
        var description: String { "AgentLink.Session" }
        var customMirror: Mirror { Mirror(self, children: [:]) }
    }

    private(set) var access = AgentAccess.off
    private(set) var proposal: Proposal?
    private(set) var checking = false
    private var generation = Session()
    var session: Session { generation }
    private struct Baseline: Sendable {
        let id: String
        let state: GameState
        let catalog: GameCatalog
    }
    @ObservationIgnored private var rehearsal: Baseline?
    @ObservationIgnored private var listener: WireListener?
    @ObservationIgnored private var cancelWork: (() -> Void)?

    func revoke() {
        generation = Session()
        cancelWork?()
        cancelWork = nil
        checking = false
        proposal = nil
        rehearsal = nil
        listener = nil
        access = .off
    }

    func change(to level: AgentAccess, store: GameStore, path: String = WireSocket.path) throws {
        guard access != level else { return }
        revoke()
        guard level != .off else { return }
        _ = try store.agentSnapshot()
        let session = generation
        listener = try WireListener(at: path) { [weak self, weak store] request in
            guard let self, let store, session == self.generation else {
                return OrbitMCP.toolError("The captain closed this session.")
            }
            return await self.handle(request, store: store)
        }
        access = level
    }

    func dismissProposal() { proposal = nil }

    func handle(_ data: Data, store: GameStore) async -> Data {
        do {
            let request = try OrbitToolRequest(data, access: access)
            let state = try store.agentSnapshot(), catalog = store.catalog
            switch request {
            case .observe:
                return try publicUniverse(state: state, catalog: catalog)
            case .agreement:
                guard let grant = state.ongoingMaster else {
                    return OrbitMCP.toolResult(["active": false, "guestOpen": false])
                }
                let terms = grant.terms
                let topics = terms.themes.sorted { $0.rawValue < $1.rawValue }
                return OrbitMCP.toolResult([
                    "active": true, "guestOpen": terms.editor != .local && state.queuedEpisode == nil,
                    "editor": terms.editor.rawValue, "remaining": grant.remaining,
                    "prepaidGameCredits": grant.unusedCredits, "gameCreditsPerIssue": terms.intensity.fee,
                    "minimumGameYears": terms.pace.rawValue, "intensity": terms.intensity.rawValue,
                    "themes": topics.map(\.rawValue),
                    "commodities": Dictionary(uniqueKeysWithValues: topics.map { ($0.rawValue, $0.commodities) }),
                    "maxFlowMilliPerDay": terms.intensity.limit, "maxImpacts": 5, "batchUnits": 0,
                    "leadDays": [45, 180], "durationDays": [160, 540], "recoveryDays": [30, 180]
                ])
            case .episode(let id, let theme, let pack):
                let plan = try await check(store: store) {
                    try state.prepareGuestIssue(requestID: id, theme: theme, pack: pack, catalog: catalog)
                }
                let item = try store.commitCommission { try $0.acceptGuestIssue(plan, catalog: $1) }
                return OrbitMCP.toolResult(["id": item.id, "agreement": item.agreement,
                                            "status": item.cancelled ? "cancelled" : (item.pending ? "queued" : "announced")])
            case .commission(let id, let years):
                if let existing = try state.commissionReceipt(requestID: id, years: years) {
                    return try OrbitMCP.toolResult(OrbitMCP.object(existing))
                }
                let plan = try await check(store: store) {
                    try state.prepareSurprise(requestID: id, withinGameYears: years, catalog: catalog)
                }
                let receipt = try store.commitCommission { try $0.acceptSurprise(plan, catalog: $1) }
                return try OrbitMCP.toolResult(OrbitMCP.object(receipt))
            case .simulate(let pack, let baseline, let offset, let days):
                let sample: Baseline
                if let baseline {
                    guard let previous = rehearsal, previous.id == baseline, previous.catalog == catalog else {
                        throw ContentError("baselineId", "The sample expired. Omit baselineId to start a new comparison.")
                    }
                    sample = previous
                } else {
                    sample = Baseline(id: UUID().uuidString, state: state, catalog: catalog)
                }
                let response = try await check(store: store) {
                    let reports = try sample.state.simulateContent(pack, catalog: sample.catalog, startInDays: offset, observeDays: days)
                    let response = try OrbitMCP.toolResult([
                        "baselineId": sample.id, "startInDays": offset, "observeDays": days,
                        "stories": reports.map { try OrbitMCP.object($0) }
                    ])
                    guard response.count <= WireSocket.limit else {
                        throw ContentError("Simulation", "Split this draft into smaller groups of stories for testing.")
                    }
                    return response
                }
                rehearsal = sample
                return response
            case .pack(let tool, let pack):
                let pin = try await check(store: store) {
                    let candidate = try catalog.installingContent(pack, at: state.currentTime)
                    guard let pin = candidate.currentPacks.first(where: { !catalog.currentPacks.contains($0) }) else {
                        throw ContentError("Pack", "No new revision.")
                    }
                    return pin
                }
                if tool == .propose {
                    guard proposal == nil || proposal?.data == pack else {
                        throw ContentError("Library", "The captain already has a proposal to review.")
                    }
                    proposal = Proposal(data: pack, title: pin.title)
                }
                return OrbitMCP.toolResult(["namespace": pin.id, "revision": pin.revision, "checksum": pin.checksum,
                                            "status": tool == .propose ? "awaiting_captain_review" : "valid"])
            }
        } catch let error as ContentError {
            return OrbitMCP.toolError(error.localizedDescription)
        } catch is CancellationError {
            return OrbitMCP.toolError("This permission grant has ended.")
        } catch {
            // Never echo unreleased story data or validation internals.
            return OrbitMCP.toolError("The game could not verify that request. Check the career and retry.")
        }
    }

    private func check<Value: Sendable>(store: GameStore,
                                       work: @escaping @Sendable () throws -> Value) async throws -> Value {
        guard !checking else { throw ContentError("Wire", "Another check is running. Retry shortly with the same ID.") }
        let token = generation, catalog = store.catalog
        checking = true
        let task = Task.detached(priority: .utility) { try work() }
        cancelWork = { task.cancel() }
        defer {
            if token == generation { checking = false; cancelWork = nil }
        }
        let value = try await task.value
        guard generation == token, !task.isCancelled else { throw CancellationError() }
        guard store.catalog == catalog else { throw ContentError("Library", "The catalog changed during review. Try again.") }
        return value
    }

    /// Explicit fields only. Never encode the state, catalog, seeds, pending
    /// stories, captain details, wallet or the underlying save as a response.
    private func publicUniverse(state: GameState, catalog: GameCatalog) throws -> Data {
        typealias Object = OrbitMCP.Object
        let ports: [Object] = try catalog.stations.values.sorted { $0.id.rawValue < $1.id.rawValue }.map { station in
            let prices: [Object] = try station.marketRules.keys.sorted { $0.rawValue < $1.rawValue }.map { item in
                let book = try state.pricing(at: station.id, for: item, catalog: catalog)
                var price: Object = ["commodity": item.rawValue, "stock": book.listing.stock,
                                     "name": catalog.commodities[item]?.displayName ?? item.rawValue,
                                     "unitsPerItem": catalog.commodities[item]?.cargoUnitsPerItem ?? 1,
                                     "targetStock": book.rule.targetStock, "capacity": book.rule.storageCapacity,
                                     "supplyMilliPerDay": book.rule.productionMilliPerDay,
                                     "demandMilliPerDay": book.rule.consumptionMilliPerDay,
                                     "warehouseRoom": book.warehouseRoom, "freightDays": book.rule.freightDays ?? 365]
                price["storage"] = catalog.commodities[item]?.storage?.rawValue
                price["baseSupplyMilliPerDay"] = station.marketRules[item]?.productionMilliPerDay
                price["baseDemandMilliPerDay"] = station.marketRules[item]?.consumptionMilliPerDay
                price["ask"] = book.ask
                price["bid"] = book.bid
                return price
            }
            return ["station": station.id.rawValue, "name": station.displayName,
                    "fuelPrice": station.services.propellantUnitPrice, "market": prices]
        }
        let factories = try catalog.economyRecipes.keys.sorted { $0.rawValue < $1.rawValue }.flatMap { port in
            try state.factories(at: port, catalog: catalog).map { $0.publicRecord }
        }
        let passengers: [Object] = state.publicPassengerDemand(catalog: catalog).map { gate in
            let route = gate.route
            var row: Object = ["origin": route.origin.rawValue, "destination": route.destination.rawValue,
                               "service": route.service.rawValue, "baseFare": route.fare,
                               "seats": gate.parties.reduce(0) { $0 + $1.seats },
                               "nextShift": gate.nextShift.elapsedSeconds]
            row["news"] = gate.news
            return row
        }
        let liners: [Object] = catalog.starliners.map {
            ["a": $0.a.rawValue, "b": $0.b.rawValue, "intervalDays": $0.intervalDays, "fare": $0.fare]
        }
        let reports = state.settlementReports(catalog: catalog)
        let ordinary = catalog.freightLanes + state.industryRelief(catalog: catalog) + state.supplyDecisions.compactMap(\.route)
        let routes: [Object] = (ordinary + reports.flatMap { $0.plan.lanes }).map {
            ["id": $0.id.rawValue, "origin": $0.origin.rawValue, "destination": $0.destination.rawValue,
             "commodity": $0.commodity.rawValue, "units": $0.quantity, "basePayment": $0.payment, "days": $0.days,
             "withdrawn": state.withdrawn($0, catalog: catalog)]
        }
        let now = state.currentTime
        let classes = Set(catalog.designClasses.map(\.id))
        let hulls: [Object] = catalog.hullsByPrice.map { model in
            var record: Object = [
                "id": model.id.rawValue, "model": model.displayName, "role": model.role, "hold": model.hold,
                "tank": model.tank, "seats": model.passengerSeats, "price": model.price, "driveRating": model.driveRating,
                "dryMass": model.dryMass, "builder": model.builder.rawValue, "tier": model.tier.rawValue,
                "dealers": model.factoryPorts(on: now).map(\.rawValue),
                "territories": model.dealers.map(\.rawValue), "usedPorts": model.usedPorts(on: now).map(\.rawValue),
                "serviceProvider": model.serviceProvider(on: now), "systems": model.systems.map(\.rawValue),
                "supportsVariant": model.canFileSeries(on: now), "designClass": classes.contains(model.id),
                "availability": model.availability(at: now).rawValue
            ]
            record["capabilities"] = model.capabilities.map(\.rawValue).sorted()
            record["burns"] = model.burns.map(\.rawValue)
            record["localServiceOnly"] = model.localServiceOnly
            // Only public training requirements. Career progress, hangar and
            // the savings balance stay on the captain's side of the link.
            record["requiredPaidTrips"] = model.tier.qualifyingTrips
            record["endorsement"] = model.endorsement?.rawValue
            record["training"] = model.endorsement?.training
            record["bridge"] = BridgeSize(model.tier).rawValue
            record["plating"] = model.design.plating.rawValue
            record["cabin"] = model.design.cabin.rawValue
            record["metres"] = model.design.plan?.metres
            if let bay = model.bay {
                var area: Object = ["commodity": bay.commodity.rawValue, "capacity": bay.capacity]
                area["storage"] = catalog.storage(of: bay)?.rawValue
                area["accepts"] = catalog.commodities.keys.filter { catalog.accepts($0, in: bay) }.map(\.rawValue).sorted()
                record["reservedBay"] = area
            }
            // Only public specifications. Check a prospective job against
            // the space left after fitting any part it requires.
            let stock = model.stockShip(id: .init(rawValue: "ship.catalog"), serial: 1)
            record["parts"] = model.systems.map { part -> Object in
                let sample = stock.configured(system: part)
                return [
                    "id": part.rawValue, "name": part.spec.name, "price": part.spec.price,
                    "firstRigging": model.rigging(for: nil).system,
                    "ports": catalog.suppliers(of: part, for: model, on: now).map(\.rawValue).sorted(),
                    "hold": sample.cargoCapacity, "tank": sample.fuelCapacity,
                    "seats": model.passengerSeats(on: sample),
                    "capabilities": model.capabilities(on: sample).map(\.rawValue).sorted(),
                    "fuelSavingPercent": part.spec.saving, "effects": part.spec.effects
                ]
            }
            return record
        }
        let builders: [Object] = catalog.builders.map { builder in
            var entry: Object = ["name": builder.rawValue]
            if let charter = catalog.charter(for: builder) {
                entry["signature"] = charter.signature
                entry["licensedFrom"] = charter.licensedFrom
            }
            return entry
        }
        let changes: [Object] = catalog.builderTransitions.map { change in
            var item: Object = ["namespace": change.id, "builder": change.builder.rawValue, "summary": change.summary,
                                "announcedAt": change.announcedAt.elapsedSeconds, "withdrawnPorts": change.lostPorts.map(\.rawValue),
                                "serviceName": change.serviceName, "servicePorts": change.servicePorts.map(\.rawValue)]
            item["withdrawal"] = change.withdrawal?.elapsedSeconds
            item["closure"] = change.closure?.elapsedSeconds
            return item
        }
        let introductions: [Object] = catalog.shipIntroductions.map {
            ["namespace": $0.id, "hull": $0.hull.rawValue, "classHull": $0.classHull.rawValue,
             "announcedAt": $0.announcedAt.elapsedSeconds, "launch": $0.launch.elapsedSeconds]
        }
        let yards: [Object] = catalog.shipProductions.map { line in
            ["original": line.original.rawValue, "successor": line.successor.rawValue,
             "phase": line.phase(at: state.currentTime).rawValue, "announcedAt": line.announcedAt.elapsedSeconds,
             "launch": line.launch.elapsedSeconds, "retirement": line.retirement.elapsedSeconds,
             "handover": line.handover.elapsedSeconds, "serviceName": line.serviceName,
             "servicePort": line.servicePort.rawValue]
        }
        let programs: [Object] = catalog.supplyPrograms.map { program in
            ["id": program.id, "title": program.title, "station": program.successful.destination.rawValue,
             "commodity": program.successful.commodity.rawValue, "issued": state.supplyDecisions.contains { $0.id == program.id }]
        }
        let industries: [Object] = catalog.industries.map { site in
            let notice = state.markets[site.station]?.industry
            let status = notice?.change.status ?? .operating
            let shift = state.production(for: site, catalog: catalog)
            var result: Object = [
                "id": site.id, "name": site.name, "station": site.station.rawValue,
                "input": site.input.rawValue, "output": site.output.rawValue,
                "inputMilliPerDay": site.inputRate, "outputMilliPerDay": site.outputRate,
                "status": status.rawValue, "owner": notice?.change.owner ?? site.name,
                "capacityPercent": status.percent, "reliefLane": site.replacement.id.rawValue
            ]
            result["changedAt"] = notice?.at.elapsedSeconds
            // An untouched site is part of the ordinary port rates. Once a
            // bulletin changes it, the actual shift can run below capacity.
            result["currentInputMilliPerDay"] = shift?.inputMilli ?? (notice == nil ? site.inputRate : 0)
            result["currentOutputMilliPerDay"] = shift?.outputMilli ?? (notice == nil ? site.outputRate : 0)
            return result
        }
        // Catalog definitions only. Whether this captain was offered,
        // finished or reached an ending stays on the captain's side.
        let commissions: [Object] = (catalog.registry?.commissions ?? []).map {
            ["id": $0.id.rawValue, "sender": $0.sender, "limit": $0.limit]
        }
        let lives: [Object] = catalog.personalCampaigns.compactMap { arc in
            CaptainLives.origins[arc.id].map { ["story": arc.id, "origin": $0.rawValue, "title": arc.title, "endings": arc.endings.sorted()] }
        }
        let packs: [Object] = catalog.currentPacks.map { ["namespace": $0.id, "revision": $0.revision, "enabled": $0.enabled] }
        return OrbitMCP.toolResult([
            "access": access.rawValue, "gameSeconds": state.currentTime.elapsedSeconds, "paused": state.isPaused,
            "wireOpen": state.world != nil, "ports": ports, "routes": routes, "hulls": hulls, "shipyards": yards, "packs": packs,
            "builders": builders, "builderChanges": changes, "shipDesigns": introductions,
            "passengerRoutes": passengers, "starliners": liners,
            "settlements": reports.map { $0.publicRecord(in: catalog) },
            "workshops": catalog.workshops.map { $0.publicRecord(state: state, catalog: catalog) },
            "factories": factories, "industries": industries, "news": state.liveEvents.map(\.headline), "supplyPrograms": programs,
            "commissions": commissions, "personalStories": lives, "surpriseAuthor": "local-generator"
        ])
    }
}

private extension FactoryReport {
    var publicRecord: OrbitMCP.Object {
        let ingredients: [OrbitMCP.Object] = recipe.inputs.map {
            ["commodity": $0.item.rawValue, "units": $0.units, "currentMilliPerDay": consumed($0.item)]
        }
        return [
            "id": recipe.id, "name": recipe.name, "station": recipe.station.rawValue,
            "inputs": ingredients, "output": recipe.output.item.rawValue, "unitsOut": recipe.output.units,
            "capacityMilliPerDay": recipe.batchesMilliPerDay * recipe.output.units,
            "currentOutputMilliPerDay": outputMilli, "missing": missing.map(\.rawValue),
            "storageLimited": storageLimited
        ]
    }
}

private extension Workshop {
    func publicRecord(state: GameState, catalog: GameCatalog) -> OrbitMCP.Object {
        let flow = state.production(for: self, catalog: catalog)
        return [
            "id": id, "name": name, "station": station.rawValue,
            "input": recipe.input.rawValue, "output": recipe.output.rawValue,
            "unitsIn": recipe.inputPerBatch, "unitsOut": recipe.outputPerInput,
            "inputMilliPerDay": recipe.inputMilliPerDay,
            "currentInputMilliPerDay": flow?.inputMilli ?? 0, "currentOutputMilliPerDay": flow?.outputMilli ?? 0
        ]
    }
}

private extension SettlementReport {
    func publicRecord(in catalog: GameCatalog) -> OrbitMCP.Object {
        let line = plan.recipe
        var record: OrbitMCP.Object = [
            "id": plan.id, "name": plan.name, "trade": plan.trade, "station": plan.station.rawValue,
            "rival": catalog.settlements[plan.rival]?.id ?? plan.rival.rawValue,
            "phase": phase.rawValue, "capacityPercent": phase.shifts, "residents": residents,
            "fullStaff": plan.residents, "provisions": plan.provisions.rawValue,
            "annualImport": plan.evidence.rawValue, "unitsPerYear": plan.annualUnits,
            "creditedThisYear": unitsThisYear, "shortfall": shortfall, "qualifyingYears": qualifyingYears,
            "yearsNeeded": progress.yearsNeeded, "windowYears": SettlementPlan.windowYears,
            "yearDays": SettlementPlan.yearDays, "constructionLane": plan.construction.id.rawValue,
            "installationDays": SettlementPlan.installationDays,
            "feedLane": plan.feed.id.rawValue, "exportLane": plan.export.id.rawValue,
            "replacesAtFullCapacity": plan.substitutes.map(\.rawValue),
            "input": line.input.rawValue, "output": line.output.rawValue,
            "unitsIn": line.inputPerBatch, "unitsOut": line.outputPerInput,
            "inputMilliPerDay": line.inputMilliPerDay, "currentInputMilliPerDay": shift?.inputMilli ?? 0,
            "currentOutputMilliPerDay": shift?.outputMilli ?? 0,
            "localSales": progress.localSales, "rivalSales": progress.rivalSales,
            "lossMargin": SettlementPlan.exportMargin, "openings": progress.openings
        ]
        record["canteenLane"] = plan.canteen?.id.rawValue
        record["fullShiftLanes"] = plan.bulkLanes.map(\.id.rawValue)
        record["history"] = progress.history.map { event -> OrbitMCP.Object in
            ["at": event.at.elapsedSeconds, "cause": event.cause.rawValue, "phase": event.phase.rawValue,
             "localSales": event.localSales, "rivalSales": event.rivalSales]
        }
        record["nextPeriod"] = nextPeriod?.elapsedSeconds
        record["nextReview"] = progress.nextReview?.elapsedSeconds
        record["firstOpening"] = progress.firstOpening?.elapsedSeconds
        return record
    }
}
