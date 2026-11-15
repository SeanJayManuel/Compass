import Foundation

/// A calendar Claude may write an event to, as Calendar describes it.
public struct EventCalendar: Hashable, Sendable {
    public var id: String
    public var title: String
    /// Calendar's `allowsContentModifications`.
    public var allowsChanges: Bool

    public init(id: String, title: String, allowsChanges: Bool) {
        self.id = id
        self.title = title
        self.allowsChanges = allowsChanges
    }
}

/// Which calendar Claude writes an event to (seam 31, Nov 15, 2026): the
/// Compass calendar unless they name another they can change.
extension ClaudeRules {
    /// The calendar named, or nil for the Compass calendar (made on first use).
    public static func writableCalendar(
        named name: String?, in calendars: [EventCalendar], hidden: Set<String>, compassCalendarID: String?
    ) throws -> EventCalendar? {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        // "Compass" is the one Compass made, never one of theirs; by the name
        // they've given it, it's one more calendar of that name.
        if name.sameTitle(as: calendarName) { return calendars.first { $0.id == compassCalendarID } }
        let named = calendars.filter { name.sameTitle(as: $0.title) }
        let choices = writableNames(calendars, hidden: hidden, compassCalendarID: compassCalendarID).joined(separator: ", ")
        let writable = named.filter(\.allowsChanges)
        let shown = writable.filter { !hidden.contains($0.id) }
        guard shown.count <= 1 else {
            throw ClaudeRefusal("More than one calendar Claude can write to is called \(name); they can rename one in Calendar.")
        }
        if let found = shown.first { return found }
        if let hiddenOne = writable.first {
            throw ClaudeRefusal(
                "They hide the \(hiddenOne.title) calendar from Compass, so Claude doesn't write to it. Calendars Claude can write to: \(choices).")
        }
        if let readOnly = named.first {
            throw ClaudeRefusal("The \(readOnly.title) calendar is read-only. Calendars Claude can write to: \(choices).")
        }
        throw ClaudeRefusal("No calendar called \(name). Calendars Claude can write to: \(choices).")
    }

    /// A new event's repeat, as add_reminder reads one: nil (or "none") for a
    /// single event. It ends on or after its first day, and a weekly one on
    /// weekdays starts on one of them, since Calendar always shows the first.
    public static func eventRepeat(_ repeating: Repeating?, startingOn first: Day) throws -> ReminderRepeat? {
        guard let rule = repeating?.repeatRule else { return nil }
        if let until = rule.until, until < first {
            throw ClaudeRefusal("The repeat ends \(until.iso), before the event starts (\(first.iso)).")
        }
        let weekday = Playbook.weekday(first)
        if !rule.weekdays.isEmpty, !rule.weekdays.contains(weekday) {
            throw ClaudeRefusal(
                "The event starts on a \(ReminderRepeat.weekdayNames[weekday]), which isn't one of the repeat's weekdays; start it on one of them.")
        }
        return rule
    }

    /// What Claude can write to, the Compass calendar first (even before it's
    /// made): the rest A to Z, leaving out ones they hide from Compass.
    public static func writableNames(_ calendars: [EventCalendar], hidden: Set<String>, compassCalendarID: String?) -> [String] {
        let others = calendars.filter { $0.id != compassCalendarID && $0.allowsChanges && !hidden.contains($0.id) }
        return [calendars.first { $0.id == compassCalendarID }?.title ?? calendarName]
            + others.map(\.title).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}

extension ClaudeRules {
    /// Whether an event Claude may change (`checkChange`) may go to `target`,
    /// a calendar `writableCalendar` found: into the Compass calendar only
    /// Claude's own (it holds nothing else), and not a repeating event, which
    /// moves whole, so they move it in Calendar.
    public static func checkMove(
        _ event: CalendarEvent, access: EventAccess, to target: EventCalendar, compassCalendarID: String?, own: Set<String>
    ) throws {
        guard target.allowsChanges else { throw ClaudeRefusal("The \(target.title) calendar is read-only.") }
        guard !access.repeats else {
            throw ClaudeRefusal("\(event.title) repeats, and a repeating event moves to another calendar whole; they can move it in Calendar.")
        }
        if target.id == compassCalendarID, event.calendarID != compassCalendarID {
            guard isOwn(event, in: own) else {
                throw ClaudeRefusal("The Compass calendar holds only events Claude made, so \(event.title) can't move into it.")
            }
        }
    }
}

extension ClaudeRules {
    /// Whether Claude made the event, named as the event or one of its dates.
    public static func isOwn(_ event: CalendarEvent, in own: Set<String>) -> Bool {
        own.contains(event.id) || own.contains(occurrence(event.id).itemID)
    }

    /// Claude deletes only events it made (Nov 15, 2026: on any calendar it
    /// wrote to, not just the Compass calendar). Outside the Compass calendar
    /// the calendar must still be one Claude changes: shown, writable, and the
    /// event without guests or another organizer.
    public static func checkDelete(
        _ event: CalendarEvent, access: EventAccess, hidden: Set<String>, compassCalendarID: String?, own: Set<String>
    ) throws {
        guard isOwn(event, in: own) else {
            throw ClaudeRefusal("Claude didn't create \(event.title), so it can't delete it; they can delete it in Calendar.")
        }
        guard event.calendarID != compassCalendarID else { return }
        try checkChange(event, access: access, hidden: hidden, compassCalendarID: compassCalendarID, own: own)
    }
}
