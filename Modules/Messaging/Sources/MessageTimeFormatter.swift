// MessageTimeFormatter (post-v0.1 polish): the one place a message's time
// is rendered for the UI — the chats list and the conversation bubbles
// alike. A message from today shows the local hour and minute; an older
// one shows a short date in the platform's own format. The day and the
// clock come from the device: its time zone, read at every label so a
// zone change shows at once, and the current time, both injectable.

import Foundation

public struct MessageTimeFormatter: Sendable {
    private let now: @Sendable () -> Date
    private let timeZone: @Sendable () -> TimeZone
    private let locale: Locale

    public init(
        now: @escaping @Sendable () -> Date = { Date() },
        timeZone: @escaping @Sendable () -> TimeZone = { .current },
        locale: Locale = .autoupdatingCurrent
    ) {
        self.now = now
        self.timeZone = timeZone
        self.locale = locale
    }

    /// The label for a wire timestamp (ms since epoch): today's hour and
    /// minute, or the short date of an earlier day.
    public func label(for ts: Int64) -> String {
        let date = Date(timeIntervalSince1970: Double(ts) / 1000)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone()
        if calendar.isDate(date, inSameDayAs: now()) {
            return String(
                format: "%02d:%02d",
                calendar.component(.hour, from: date),
                calendar.component(.minute, from: date)
            )
        }
        return date.formatted(
            Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale, timeZone: calendar.timeZone)
        )
    }
}
