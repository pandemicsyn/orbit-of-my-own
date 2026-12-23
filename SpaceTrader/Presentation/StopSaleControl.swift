import GameContent
import GameCore
import OrbitalMechanics
import SwiftUI

/// What orders do with free cargo on arriving at one stop: keep it all,
/// sell chosen quantities, or sell every free unit. Signed freight is never
/// offered. Each choice is floored at the plan's quote for exactly those
/// units, and approving records the units, so nothing widens it later.
struct StopSale: View {
    enum Mode: Hashable { case keep, chosen, all }

    let store: GameStore
    let review: VoyageReview
    let index: Int
    let report: (String?) -> Void

    private var draft: VoyageDraft { review.draft }
    private var stop: ItineraryStop { draft.stops[index] }
    private var id: String { "plan.stop.\(index + 1)" }
    private var catalog: GameCatalog { store.catalog }
    private var quoted: ItineraryQuote.Stop? { review.quote.stops[safe: index] }

    @State private var refusal: String?

    private var mode: Mode { StopSaleModel.mode(stop) }
    private var goods: [StopSaleModel.Row] { StopSaleModel.rows(stop, quoted) }

    /// Units the quote sells here, per good.
    private var sold: [CommodityID: Int] {
        (quoted?.projection?.receipt.sales ?? []).filter { $0.kind == .spot }
            .reduce(into: [:]) { $0[$1.basis.commodity, default: 0] += $1.basis.quantity }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // The lit segment is always read from the saved decision, so a
            // refused choice never stays lit.
            Selector("Cargo at \(catalog.portName(stop.port))", choices: [Mode.keep, .chosen, .all],
                     selection: Binding(get: { mode }, set: { choose($0) }),
                     key: { "\(id).sale.\(StopSaleModel.key($0))" }) { StopSaleModel.title($0) }
                .accessibilityIdentifier("\(id).sale")
                .consoleHelp("Keep all sells nothing here. Sell chosen offers only the quantities you set. Sell all free offers every unit still free at arrival, after any delivery. Signed freight is never sold. Approved orders sell only if bids meet your floor. With a retry set, they try again daily until the retry ends. Flown by hand, nothing sells unless you sell it.")
            if case .sellUnits(let units) = stop.disposition {
                ForEach(goods, id: \.item) { good in
                    let chosen = units[good.item]
                    // The range reaches a stale request so it can be lowered;
                    // the label always says what is really free.
                    HStack(alignment: .center, spacing: 8) {
                        CommodityIcon(id: good.item, size: 24)
                        ConsoleStepper(StopSaleModel.name(good, catalog), detail: StopSaleModel.detail(good, chosen: chosen),
                                       value: Binding(get: { chosen },
                                                      set: { value in sell(units.setting(good.item, to: min(good.range, max(0, value)))) }),
                                       in: 0...max(good.range, 0)) { "\($0)" }
                            .accessibilityIdentifier("\(id).sale.\(good.item.rawValue)")
                    }
                    .help(StopSaleModel.label(good, chosen: chosen, catalog))
                }
                let short = units.lines.filter { sold[$0.item, default: 0] < $0.quantity }
                if quoted?.projection != nil, !short.isEmpty {
                    Text(short.map { "The buyer here takes \(sold[$0.item, default: 0]) of \($0.quantity) × \(catalog.good($0.item).lowercased())" }
                        .joined(separator: "; ") + ". The rest stays aboard.")
                        .font(.system(size: 12)).foregroundStyle(PortPalette.warning).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("\(id).sale.short")
                }
            }
            if mode != .keep, goods.isEmpty {
                Text(quoted?.projection == nil ? "Fix this stop to see the goods it can sell." : "No free cargo is projected aboard here.")
                    .font(.system(size: 12)).foregroundStyle(PortPalette.secondaryInk).fixedSize(horizontal: false, vertical: true)
            }
            if let refusal {
                Text(refusal).font(.system(size: 12)).foregroundStyle(PortPalette.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("\(id).sale.refused")
            }
            if let floor = stop.minimumSpotProceeds {
                ConsoleStepper("Only for at least", value: Binding(
                    get: { floor }, set: { value in edit { $0.minimumSpotProceeds = max(0, value) } }), in: 0...10_000_000, step: 50) { $0.credits }
                    .accessibilityIdentifier("\(id).saleFloor")
                if let limits = quoted?.limits {
                    Text("Estimated \(limits.spotProceeds.credits) for these units at arrival")
                        .font(.system(size: 12)).foregroundStyle(PortPalette.secondaryInk)
                        .accessibilityIdentifier("\(id).saleQuote")
                }
            }
        }
    }

    private func choose(_ next: Mode) {
        guard next != mode else { return }
        refusal = nil
        switch next {
        case .keep: edit { $0.keepCargo() }
        case .all: sell(nil)
        case .chosen:
            switch StopSaleModel.start(stop, goods, projected: quoted?.projection != nil, current: mode) {
            case .success(let units): sell(units)
            case .failure(let why):
                refusal = why.message
            }
        }
    }

    /// Saved onto the plan shown, floored at the new quote for these units.
    private func sell(_ units: CargoDisposal?) {
        let key = stop.key
        let forecasts = store.forecasts
        let result = store.editVoyage(from: draft) { draft in
            try draft.authorizeSale(key, units: units) { forecasts.itinerary($0) }
        }
        report(result.refusal)
    }

    private func edit(_ change: @escaping (inout ItineraryStop) -> Void) {
        let key = stop.key
        report(store.editVoyage(from: draft) { try $0.update(key, change) }.refusal)
    }
}

/// What a stop's sale control shows, apart from the view so it is tested:
/// the saved decision, the goods really free on arrival (never signed
/// freight), and the captain's chosen units kept distinct from them.
enum StopSaleModel {
    struct Row: Equatable {
        let item: CommodityID
        /// Free units the plan projects aboard on arrival, before any sale.
        let free: Int
        /// Units the captain chose here, which may exceed `free` when the
        /// plan changed since.
        let chosen: Int
        /// The quote projected this stop, so `free` is known. Unprojected,
        /// no free count is claimed.
        var known = true
        /// The stepper's reach: enough to lower a stale request.
        var range: Int { max(free, chosen) }
    }

    /// The segment that matches the saved decision, always.
    static func mode(_ stop: ItineraryStop) -> StopSale.Mode {
        switch stop.disposition {
        case .keep: .keep
        case .sell: .all
        case .sellUnits: .chosen
        }
    }

    static func rows(_ stop: ItineraryStop, _ quoted: ItineraryQuote.Stop?) -> [Row] {
        var free = quoted?.freeCargo ?? [:]
        for sale in quoted?.projection?.receipt.sales ?? [] where sale.kind == .spot {
            free[sale.basis.commodity, default: 0] += sale.basis.quantity
        }
        let chosen = stop.saleUnits.map { Dictionary($0.lines.map { ($0.item, $0.quantity) }) { first, _ in first } } ?? [:]
        let items = Set(free.filter { $0.value > 0 }.keys).union(chosen.filter { $0.value > 0 }.keys)
        let known = quoted?.projection != nil
        return items.sorted { $0.rawValue < $1.rawValue }
            .map { Row(item: $0, free: free[$0, default: 0], chosen: chosen[$0, default: 0], known: known) }
    }

    /// The segment's words.
    static func title(_ mode: StopSale.Mode) -> String {
        switch mode {
        case .keep: "Keep all"
        case .chosen: "Sell chosen"
        case .all: "Sell all free"
        }
    }

    /// The segment's identifier suffix.
    static func key(_ mode: StopSale.Mode) -> String {
        switch mode {
        case .keep: "keep"
        case .chosen: "chosen"
        case .all: "all"
        }
    }

    /// A chosen-units stepper's caption: the good, and beneath it what is
    /// really free, never the request.
    static func name(_ row: Row, _ catalog: GameCatalog) -> String { "Sell \(catalog.good(row.item).lowercased())" }

    static func detail(_ row: Row, chosen: Int) -> String {
        guard row.known else { return "Free units show once this stop can be quoted" }
        return chosen > row.free ? "Only \(row.free) free" : "\(row.free) free"
    }

    static func label(_ row: Row, chosen: Int, _ catalog: GameCatalog) -> String {
        let good = catalog.good(row.item).lowercased()
        guard row.known else { return "Sell \(chosen) × \(good) · free units show once this stop can be quoted" }
        return chosen > row.free
            ? "Sell \(chosen) × \(good) · only \(row.free) free"
            : "Sell \(chosen) of \(row.free) free × \(good)"
    }

    /// The first selection for Sell chosen: the free goods this leg buys,
    /// else every free good. A purchase a job claims is never a spare, so
    /// with none of it free the other free goods are offered instead. With
    /// nothing free there is nothing to choose: refused, named.
    static func start(_ stop: ItineraryStop, _ rows: [Row], projected: Bool,
                      current: StopSale.Mode = .keep) -> Result<CargoDisposal, StopSaleRefusal> {
        let free = rows.filter { $0.free > 0 }
        let bought = Set(stop.purchases.map(\.item))
        let start = free.contains { bought.contains($0.item) } ? free.filter { bought.contains($0.item) } : free
        guard !start.isEmpty else {
            let kept = current == .keep ? "Keep all stays." : "The saved sale stays as it is."
            return .failure(StopSaleRefusal(message: projected
                ? "No free cargo is projected aboard here, so there is nothing to choose. Signed freight is never sold. \(kept)"
                : "Fix this stop to see the goods it can sell. \(kept)"))
        }
        return .success(CargoDisposal(selling: Dictionary(start.map { ($0.item, $0.free) }) { first, _ in first }))
    }
}

struct StopSaleRefusal: Error, Equatable { let message: String }
