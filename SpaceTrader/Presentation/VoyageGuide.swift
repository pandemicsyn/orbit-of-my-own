import GameCore
import SwiftUI

/// The objective is always reachable even after a one-time hint has gone
/// away. Keep it inside the existing status strip to preserve the viewport.
struct VoyageKey: View {
    let step: VoyageStep
    let compact: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: "location.north.line.fill")
                    .font(.system(size: 13, weight: .bold))
                ViewThatFits(in: .horizontal) {
                    if !compact {
                        Text("First voyage  \(step.rawValue)/\(VoyageStep.allCases.count)  ·  \(step.title)")
                            .fixedSize()
                    }
                    Text(step.title).fixedSize()
                    Text("Guide")
                }
                Image(systemName: "chevron.right").font(.caption.bold())
            }
            .font(.system(size: compact ? 12 : 14, weight: .semibold))
            .foregroundStyle(PortPalette.instrumentBlue)
            .lineLimit(1)
            .padding(.horizontal, compact ? 2 : 8)
            .frame(minHeight: 32)
            .background(PortPalette.selected.opacity(0.66), in: ClippedPlate(cut: 4))
            .frame(minHeight: 44)
        }
        .buttonStyle(.console)
        .accessibilityLabel("First voyage, step \(step.rawValue) of \(VoyageStep.allCases.count), \(step.title)")
        .accessibilityIdentifier("voyage.objective")
        .consoleHelp("Return to this step of your first voyage. No purchase or flight will be made.")
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Port Control uses the same quote as the freight board. The opening card
/// only opens a listing. Buying cargo always has its own priced key.
struct VoyageDispatch: View {
    let dock: Dock
    let job: JobPreview
    let step: VoyageStep
    private var offer: FreightOffer { job.offer }
    private var destination: String { dock.catalog.portName(offer.destination) }
    private var item: String { dock.catalog.good(offer.commodity) }
    private var review: Bool { dock.guidedJob == nil }
    private var strip: Bool { dock.layout.radioHeight > 0 && !dock.layout.sideBySide }
    private var inset: CGFloat { dock.layout.pinDispatchKeys ? 7 : 12 }

    var body: some View {
        let layout = strip ? AnyLayout(HStackLayout(spacing: 18)) : AnyLayout(VStackLayout(spacing: 8))
        layout {
            if dock.compact {
                details
            } else {
                WorkPane { details }
            }
            if review {
                Button { dock.reviewJob(offer) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "doc.text")
                        Text(step == .find ? "Review first job" : "Return to job")
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.caption.bold())
                    }
                    .lineLimit(1).minimumScaleFactor(0.78).padding(.horizontal, 6)
                }
                .buttonStyle(StationKeyStyle(primary: true, height: 46))
                .frame(maxWidth: strip ? 207 : .infinity)
                .guideTarget(true)
                .accessibilityIdentifier("voyage.review")
                .consoleHelp("Read this offer in Jobs. Check the cargo cost and deadline before you spend anything.")
            }
        }
        .guideVoice(review ? (step == .find ? .dispatch : nil) : (step == .load ? .load : nil), requiring: .dispatch)
        .padding(.vertical, inset).padding(.horizontal, 15)
        .background(LinearGradient(colors: [PortPalette.selected.opacity(0.65), PortPalette.instrument],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        .overlay(alignment: .leading) {
            Rectangle().fill(PortPalette.instrumentBlue.opacity(0.7)).frame(width: 2)
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: dock.layout.pinDispatchKeys ? 5 : 10) {
            HStack(spacing: 10) {
                if let art = dock.station.visualIdentity.authorityPortraitAssetName {
                    Image(art).resizable().scaledToFill()
                        .frame(width: 44, height: 44).clipShape(ClippedPlate())
                        .overlay { ClippedPlate().stroke(PortPalette.emptyMeter) }
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 3) {
                    InstrumentLabel("Port control", tone: PortPalette.instrumentBlue)
                    Text(dock.authority?.displayName ?? dock.station.displayName)
                        .font(.system(size: 15, weight: .semibold))
                }
                Spacer(minLength: 0)
                SkipGuideKey(guide: dock.store.guide)
            }.lineLimit(1).minimumScaleFactor(0.76)
            HStack(spacing: 6) {
                Text(offer.lane.name).font(.system(size: 18, weight: .bold))
                Spacer(minLength: 0)
                Text(offer.lane.payment.credits).foregroundStyle(PortPalette.good)
                    .font(.system(size: 16, weight: .bold, design: .monospaced))
                    .help("Base payment on delivery, before bonuses, cargo and fuel costs.")
            }
            .lineLimit(1).minimumScaleFactor(0.78)
            Text(advice)
                .font(.system(size: 14, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("voyage.brief")
            if !review, !dock.compact, !strip, dock.layout.berthHeight >= 203 {
                let loaded = offer.quantity - job.missing
                VStack(spacing: 6) {
                    HStack {
                        InstrumentLabel(item)
                        Spacer(minLength: 4)
                        Text("\(loaded) / \(offer.quantity) aboard")
                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    }
                    ResourceGauge(value: loaded, capacity: offer.quantity,
                                  color: loaded == offer.quantity ? PortPalette.good : PortPalette.instrumentBlue)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .foregroundStyle(PortPalette.ink)
    }

    private var advice: String {
        if review {
            let guest = offer.lane.passenger.map { " \($0.name) is traveling with the cargo." } ?? ""
            return "Deliver \(offer.quantity) × \(item) to \(destination) by \(GameTimeText.day(offer.dueAt)).\(guest)"
        }
        if let issue = job.loadingIssue {
            return dock.spareSale(for: job) == nil ? issue.message :
                "This load needs more space. Selling the spare machinery will free enough room."
        }
        if let order = job.purchase {
            return "Buy the remaining \(order.quantity) × \(item) for \(order.total.credits). You sign the contract when you depart."
        }
        return "Cargo ready for \(destination). Compare the bonus for arriving early with the cost of a faster burn."
    }
}

struct SkipGuideKey: View {
    let guide: PortGuide
    @Environment(\.consoleSound) private var console
    var body: some View {
        Button {
            console()
            guide.setEnabled(false)
        } label: {
            Text("Skip guide").font(.system(size: 13, weight: .semibold))
                .foregroundStyle(PortPalette.secondaryInk)
                .padding(.horizontal, 4).frame(minHeight: 44)
        }
        .fixedSize()
        .buttonStyle(.console)
        .accessibilityIdentifier("guide.skip")
        .consoleHelp("Turn off the first voyage and all hints. The flight guide can restart them.")
    }
}
