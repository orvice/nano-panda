import Foundation
import NanoPandaCore

extension AppState {
    func lastWrite(of overview: ServerOverview) -> Date? {
        agentWriteDates(for: overview.server.enabledTools).max()
    }

    func writeActivity(
        of overview: ServerOverview? = nil, now: Date = .now, calendar: Calendar = .current
    ) -> [Double] {
        let days = 14
        let today = calendar.startOfDay(for: now)
        var counts = [Double](repeating: 0, count: days)
        for date in agentWriteDates(for: overview?.server.enabledTools) {
            let day = calendar.startOfDay(for: date)
            guard let offset = calendar.dateComponents([.day], from: day, to: today).day,
                  (0..<days).contains(offset) else { continue }
            counts[days - 1 - offset] += 1
        }
        return counts
    }

    private func agentWriteDates(for tools: Set<ToolID>?) -> [Date] {
        let history = registry.agentWrites
        return (tools ?? Set(history.keys)).flatMap { history[$0, default: []] }
    }
}

enum RelativeTime {
    private static let formatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.unitsStyle = .full
        formatter.dateTimeStyle = .numeric
        return formatter
    }()

    static func text(for date: Date, now: Date = .now) -> String {
        if now.timeIntervalSince(date) < 45 { return "刚刚" }
        return formatter.localizedString(for: date, relativeTo: now)
    }
}
