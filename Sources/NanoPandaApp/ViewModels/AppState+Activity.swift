import Foundation
import NanoPandaCore

extension AppState {
    /// 该服务所在的工具配置文件最近一次被写入的时间，取自写入前备份。
    func lastWrite(of overview: ServerOverview) -> Date? {
        let tools = Set(overview.entries.filter { $0.state != .disabled }.map(\.tool))
        return snapshots.filter { tools.contains($0.tool) }.map(\.createdAt).max()
    }

    /// 该服务所在的工具配置文件近 `days` 天每天被写入的次数，最后一项是今天。没有记录时全部为 0。
    func writeActivity(
        of overview: ServerOverview, days: Int = 14, now: Date = .now, calendar: Calendar = .current
    ) -> [Double] {
        let tools = Set(overview.entries.filter { $0.state != .disabled }.map(\.tool))
        let today = calendar.startOfDay(for: now)
        var counts = [Double](repeating: 0, count: days)
        for snapshot in snapshots where tools.contains(snapshot.tool) {
            let day = calendar.startOfDay(for: snapshot.createdAt)
            guard let offset = calendar.dateComponents([.day], from: day, to: today).day,
                  (0..<days).contains(offset) else { continue }
            counts[days - 1 - offset] += 1
        }
        return counts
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
