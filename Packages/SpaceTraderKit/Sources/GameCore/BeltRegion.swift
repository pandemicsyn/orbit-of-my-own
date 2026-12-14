import Foundation

/// A cooperative hires one tug at the hub and moves it between short leases.
/// These are local tenders. There is no second warehouse or solar orbit.
public struct BeltRegion: Codable, Equatable, Sendable {
    public struct Site: Codable, Equatable, Sendable {
        public let name: String
        public let description: String
        public let ore: Int
        public let travelDays: Int
        public let fee: Int
        public let share: Int

        package init(_ name: String, _ description: String, ore: Int, travelDays: Int, fee: Int, share: Int) {
            self.name = name
            self.description = description
            self.ore = ore
            self.travelDays = travelDays
            self.fee = fee
            self.share = share
        }
    }

    public let hub: StationID
    public let buyer: StationID
    public let food, machinery, ore: CommodityID
    public let cooperative: String
    public let boss: String
    public let background, portrait, marker: String
    public let sites: [Site]

    package init(hub: StationID, buyer: StationID, food: CommodityID, machinery: CommodityID, ore: CommodityID,
                 cooperative: String, boss: String, background: String, portrait: String, marker: String, sites: [Site]) {
        self.hub = hub
        self.buyer = buyer
        self.food = food
        self.machinery = machinery
        self.ore = ore
        self.cooperative = cooperative
        self.boss = boss
        self.background = background
        self.portrait = portrait
        self.marker = marker
        self.sites = sites
    }

    public static let leaseDays = 180
    static let day = CoreLoopCommandHandler.gameDaySeconds
    static let interval = Int64(leaseDays) * day
    static let serviceDays = 40
    static let buyerPrice = 31
    static let buyerOpens = 24
    static let buyerCloses = 84

    func hasBuyer(at time: GameTime, seed: UInt64) -> Bool {
        guard time >= .zero else { return false }
        let offset = Int((time.elapsedSeconds % Self.interval) / Self.day)
        return (Self.buyerOpens..<Self.buyerCloses).contains(offset) &&
            assay(time.elapsedSeconds / Self.interval, seed: seed)
    }

    /// Lease zero is the same training run in every career. Later assays
    /// vary by career seed, independently of the news calendar.
    func assay(_ cycle: Int64, seed: UInt64) -> Bool {
        cycle > 0 && (UInt64(cycle) &+ seed) % 3 == 1
    }
}

public struct BeltClaim: Equatable, Sendable {
    public let cycle: Int64
    public let site: BeltRegion.Site
    public let nextSite: BeltRegion.Site
    public let opened: GameTime
    public let closes: GameTime
    public let storesThrough: GameTime
    public let remaining: Int
    public let nextRequest: GameTime
    public let isSlow: Bool
    public let rushEnds: GameTime?
    public let share: Int
    public var depleted: Bool { remaining < share }
    public var buyerPrice: Int? { rushEnds == nil ? nil : BeltRegion.buyerPrice }
    public var accepting: Bool { !depleted && nextRequest < closes }
}

public extension GameState {
    /// Integrate only this lease. A year away or ten years away costs the
    /// same. Count twelfths of a unit so frame rate cannot change depletion.
    func beltClaim(in catalog: GameCatalog) -> BeltClaim? {
        guard let region = catalog.belt, !region.sites.isEmpty, currentTime >= .zero else { return nil }
        let cycle = currentTime.elapsedSeconds / BeltRegion.interval
        let start = GameTime(elapsedSeconds: cycle * BeltRegion.interval)
        let closes = start.addingDays(BeltRegion.leaseDays)
        guard currentTime < closes else { return nil }
        let index = Int(cycle % Int64(region.sites.count))
        let site = region.sites[index]
        let next = region.sites[(index + 1) % region.sites.count]
        var cursor = start
        var stores = start.addingDays(20)
        var request = start
        var extracted = 0
        var reserved = 0
        func excavate(until time: GameTime) {
            let through = min(time, max(stores, cursor))
            let day = BeltRegion.day
            let full = through.elapsedSeconds / day - cursor.elapsedSeconds / day
            let short = time.elapsedSeconds / day - through.elapsedSeconds / day
            extracted += Int(4 * full + short)
            cursor = time
        }
        // The last eight receipts cover a full 180-day lease, even with
        // the fastest packet. Reserve the share as soon as the pilot signs.
        let bookings = beltReceipts.reversed().map(\.shift) + [beltFlight].compactMap { $0 }
        for run in bookings where run.cycle == cycle {
            reserved += run.oreCount
            request = run.handoff.addingDays(BeltRegion.serviceDays)
            if run.handoff <= currentTime {
                excavate(until: run.handoff)
                stores = request.addingDays(10)
            }
        }
        excavate(until: currentTime)
        let rush = region.hasBuyer(at: currentTime, seed: worldSeed ?? 0)
        let remaining = max(0, site.ore - extracted / 12 - reserved)
        let share = min(site.share + (rush ? 2 : 0), max(site.share, remaining))
        return BeltClaim(cycle: cycle, site: site, nextSite: next, opened: start, closes: closes,
                         storesThrough: min(stores, closes), remaining: remaining,
                         nextRequest: max(currentTime, request), isSlow: currentTime >= stores,
                         rushEnds: rush ? start.addingDays(BeltRegion.buyerCloses) : nil, share: share)
    }
}
