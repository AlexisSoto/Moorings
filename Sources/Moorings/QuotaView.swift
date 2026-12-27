import SwiftUI
import MooringsCore

/// What is left of the subscriptions, always in sight above the projects. The rest shows while the pointer is over it.
struct QuotaStrip: View {
    @ObservedObject var model: AppModel
    @State var hovered: Quota.Service?
    /// `hovered`, once the pointer has stayed a little.
    @State var detailed: Quota.Service?

    var body: some View {
        let services = Stored.quotaServices
        if !services.isEmpty {
            VStack(spacing: 0) {
                VStack(spacing: 0) {
                    ForEach(services, id: \.self) { service in
                        QuotaRow(service: service, quota: model.quota(of: service), problem: model.quotaProblems[service], now: model.now)
                            .contentShape(Rectangle())
                            .onHover { isOver in
                                if isOver { hovered = service } else if hovered == service { hovered = nil }
                            }
                            .overlay {
                                if detailed == service, let quota = model.quota(of: service) {
                                    GeometryReader { row in
                                        QuotaDetails(quota: quota, problem: model.quotaProblems[service], now: model.now)
                                            .padding(.horizontal, 10)
                                            .offset(y: row.size.height)
                                    }
                                    // What it covers stays within reach: the pointer has only to go there.
                                    .allowsHitTesting(false)
                                }
                            }
                            .zIndex(detailed == service ? 1 : 0)
                    }
                }
                .padding(.vertical, 4)
                // Its details go over the line below.
                .zIndex(1)
                .task(id: hovered) {
                    if hovered != nil, detailed == nil { try? await Task.sleep(for: .milliseconds(200)) }
                    if !Task.isCancelled { detailed = hovered }
                }
                Divider()
            }
        }
    }
}

struct QuotaRow: View {
    let service: Quota.Service
    let quota: Quota?
    let problem: String?
    let now: Date

    var body: some View {
        HStack(spacing: 12) {
            Text(service.rawValue).font(.system(size: 12, weight: .semibold)).lineLimit(1).frame(width: 56, alignment: .leading)
            if let quota {
                if let session = quota.session { QuotaGauge(name: "Session", window: session, now: now) }
                if let week = quota.week { QuotaGauge(name: "Semaine", window: week, now: now) }
            } else {
                Text(problem ?? tr("lecture…")).font(.rowDetail).foregroundStyle(.secondary).lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        // Old figures must not pass for the current ones.
        .opacity(quota.map { now.timeIntervalSince($0.readAt) > 3600 } ?? false ? 0.5 : 1)
        .padding(.leading, 20)
        .padding(.trailing, 14)
        .padding(.vertical, 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(quota.map { Format.summary($0, now: now) } ?? tr("\(service.rawValue) : \(problem ?? tr("lecture…"))"))
    }
}

/// `46 %`, its bar, a mark where a steady pace would be, and the time of the reset.
struct QuotaGauge: View {
    let name: LocalizedStringKey
    let window: Quota.Window
    let now: Date

    var body: some View {
        VStack(spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(Format.percent(window.used)).font(.system(size: 13, weight: .semibold)).monospacedDigit()
                Text(name).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if let reset = window.resetsAt { Text(Format.reset(reset, now: now)).foregroundStyle(.secondary).monospacedDigit().minimumScaleFactor(0.8) }
            }
            .font(.system(size: 11)).lineLimit(1).fixedSize(horizontal: false, vertical: true)
            QuotaBar(window: window, now: now)
        }
        .frame(maxWidth: .infinity)
    }
}

struct QuotaBar: View {
    let window: Quota.Window
    let now: Date

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.12)).frame(height: 6)
                if window.used > 0 {
                    Capsule().fill(window.level(now: now).color).frame(width: max(6, width * window.used / 100), height: 6)
                }
                if let elapsed = window.elapsed(now: now) {
                    Capsule().fill(Color.primary).frame(width: 2, height: 12)
                        .offset(x: min(width - 2, max(0, width * elapsed / 100 - 1)))
                }
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: 12)
    }
}

/// Everything there is to know of a service.
struct QuotaDetails: View {
    let quota: Quota
    let problem: String?
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let session = quota.session { part("Session", session) }
            if let week = quota.week { part("Semaine", week) }
            ForEach(quota.scoped, id: \.scope) { part("Semaine, \($0.scope ?? "")", $0) }
            Text("Trait : consommation d'un rythme régulier · lu \(Format.ago(quota.readAt, now: now))")
                .foregroundStyle(.secondary)
            if let problem { Text(problem).foregroundStyle(.orange) }
        }
        .font(.rowDetail)
        .fixedSize(horizontal: false, vertical: true)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.15)))
        .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
    }

    private func part(_ name: LocalizedStringKey, _ window: Quota.Window) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(name).fontWeight(.semibold)
                Spacer()
                Text(Format.percent(window.used)).fontWeight(.semibold).monospacedDigit()
                if let elapsed = window.elapsed(now: now) {
                    Text("pour \(Format.percent(elapsed)) du temps").foregroundStyle(.secondary).monospacedDigit()
                }
            }
            let level = window.level(now: now)
            Text(Format.pace(window, now: now)).foregroundStyle(level == .calm ? Color.secondary : level.color)
            if let reset = window.resetsAt {
                Text("Remise à zéro \(Format.day(reset, now: now)), dans \(Format.uptime(since: now, now: reset))").foregroundStyle(.secondary)
            }
        }
    }
}

extension Quota.Level {
    var color: Color {
        switch self {
        case .calm: .accentColor
        case .fast: .orange
        case .critical: .red
        }
    }
}
