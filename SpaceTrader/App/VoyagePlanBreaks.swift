import Foundation
import GameCore
import OrbitalMechanics

// MARK: - Structure

/// Work an itinerary can no longer carry as routed: a party left behind at
/// another port, a job signed where it isn't posted, freight with no stop
/// at its buyer, or direct-only work routed through another port. Nothing
/// is removed for it. The captain repairs or removes it.
struct PlanBreak: Hashable, Sendable {
    enum Work: Hashable, Sendable {
        case job(String)
        case party(Set<Int>)
    }
    /// The stop whose leg carries the work.
    let key: Int
    let work: Work
    let message: String
    var isParty: Bool { if case .party = work { true } else { false } }
}

extension VoyageDraft {
    /// Every structural break in this itinerary, by stop.
    func breaks(_ state: GameState, _ catalog: GameCatalog) -> [PlanBreak] {
        var found: [PlanBreak] = []
        let ports = itinerary.ports
        for (index, stop) in stops.enumerated() {
            let from = ports[index]
            let later = Set(ports.dropFirst(index + 1))
            if let cabin = stop.cabin {
                if cabin.origin != from {
                    found.append(PlanBreak(key: stop.key, work: .party(cabin.partyIDs), message:
                        "\(cabin.partyLabel) boards at \(catalog.portName(cabin.origin)), but this leg leaves \(catalog.portName(from))."))
                } else if cabin.destination != stop.port {
                    found.append(PlanBreak(key: stop.key, work: .party(cabin.partyIDs), message:
                        "\(cabin.partyLabel) travels to \(catalog.portName(cabin.destination)), not \(catalog.portName(stop.port))."))
                }
            }
            if let offer = stop.offer {
                if offer.origin != from {
                    found.append(PlanBreak(key: stop.key, work: .job(offer.id), message:
                        "\(offer.lane.name) signs at \(catalog.portName(offer.origin)), but this leg leaves \(catalog.portName(from))."))
                } else if offer.destination != stop.port {
                    found.append(PlanBreak(key: stop.key, work: .job(offer.id), message:
                        "\(offer.lane.name) delivers to \(catalog.portName(offer.destination)), not \(catalog.portName(stop.port))."))
                }
            }
            for job in stop.through {
                if job.origin != from {
                    found.append(PlanBreak(key: stop.key, work: .job(job.id), message:
                        "\(job.lane.name) signs at \(catalog.portName(job.origin)), but this leg leaves \(catalog.portName(from))."))
                } else if let issue = state.throughFreightIssue(job, catalog: catalog) {
                    found.append(PlanBreak(key: stop.key, work: .job(job.id), message: issue.message))
                } else if !later.contains(job.destination) && job.destination != stop.port {
                    found.append(PlanBreak(key: stop.key, work: .job(job.id), message:
                        "\(job.lane.name) has no stop at \(catalog.portName(job.destination)) after \(catalog.portName(from))."))
                }
            }
        }
        return found
    }

    /// What `candidate` breaks that this plan doesn't, in words, for the
    /// confirmation before the edit. Parties are listed first.
    func newBreaks(_ candidate: VoyageDraft, _ state: GameState, _ catalog: GameCatalog) -> [PlanBreak] {
        let before = Set(breaks(state, catalog).map(\.work))
        return candidate.breaks(state, catalog).filter { !before.contains($0.work) }
            .sorted { $0.isParty && !$1.isParty }
    }
}
