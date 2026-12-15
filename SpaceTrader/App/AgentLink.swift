#if os(macOS)
import Foundation
import GameCore
import Observation

enum AgentAccess: String, CaseIterable {
    case off = "Off", observer = "Observer", director = "Game Master", builder = "World Builder"

    func permits(_ tool: WireTool) -> Bool {
        switch self {
        case .off: false
        case .observer: tool == .observe
        case .director: tool != .propose
        case .builder: true
        }
    }

    var explanation: String {
        switch self {
        case .off: "Local agents are disconnected. Your confirmed commissions still run."
        case .observer: "Agents can read public prices, routes, hulls and published news."
        case .director: "Agents can read public data, test stories and book a hidden event with an approved route decision."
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

    private(set) var access = AgentAccess.off
    private(set) var proposal: Proposal?
    private(set) var checking = false
    private var generation = UUID()
    @ObservationIgnored private var listener: WireListener?
    @ObservationIgnored private var cancelWork: (() -> Void)?

    func change(to level: AgentAccess, store: GameStore, path: String = WireSocket.path) throws {
        guard access != level else { return }
        generation = UUID()
        cancelWork?()
        cancelWork = nil
        checking = false
        proposal = nil
        listener = nil
        access = .off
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
            case .commission(let id, let years):
                if let existing = try state.commissionReceipt(requestID: id, years: years) {
                    return try OrbitMCP.toolResult(OrbitMCP.object(existing))
                }
                let plan = try await check(store: store) {
                    try state.prepareSurprise(requestID: id, withinGameYears: years, catalog: catalog)
                }
                let receipt = try store.commitCommission { try $0.acceptSurprise(plan, catalog: $1) }
                return try OrbitMCP.toolResult(OrbitMCP.object(receipt))
            case .pack(let tool, let pack):
                if tool == .simulate {
                    let results = try await check(store: store) { try state.simulateContent(pack, catalog: catalog) }
                    return try OrbitMCP.toolResult(["stories": results.map { try OrbitMCP.object($0) }])
                }
                let pin = try await check(store: store) {
                    let candidate = try catalog.installingContent(pack)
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
                                     "warehouseRoom": book.warehouseRoom]
                price["ask"] = book.ask
                price["bid"] = book.bid
                return price
            }
            return ["station": station.id.rawValue, "name": station.displayName,
                    "fuelPrice": station.services.propellantUnitPrice, "market": prices]
        }
        let routes: [Object] = (catalog.freightLanes + state.supplyDecisions.compactMap(\.route)).map {
            ["id": $0.id.rawValue, "origin": $0.origin.rawValue, "destination": $0.destination.rawValue,
             "commodity": $0.commodity.rawValue, "units": $0.quantity, "basePayment": $0.payment, "days": $0.days]
        }
        let hulls: [Object] = catalog.hullsByPrice.map {
            ["id": $0.id.rawValue, "model": $0.displayName, "role": $0.role, "hold": $0.hold,
             "tank": $0.tank, "seats": $0.passengerSeats, "price": $0.price]
        }
        let programs: [Object] = catalog.supplyPrograms.map { program in
            ["id": program.id, "title": program.title, "station": program.successful.destination.rawValue,
             "commodity": program.successful.commodity.rawValue, "issued": state.supplyDecisions.contains { $0.id == program.id }]
        }
        let packs: [Object] = catalog.currentPacks.map { ["namespace": $0.id, "revision": $0.revision, "enabled": $0.enabled] }
        return OrbitMCP.toolResult([
            "access": access.rawValue, "gameSeconds": state.currentTime.elapsedSeconds, "paused": state.isPaused,
            "wireOpen": state.world != nil, "ports": ports, "routes": routes, "hulls": hulls, "packs": packs,
            "news": state.liveEvents.map(\.headline), "supplyPrograms": programs, "surpriseAuthor": "local-generator"
        ])
    }
}
#endif
