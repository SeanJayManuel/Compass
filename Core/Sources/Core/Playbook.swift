import Foundation

// The Playbook was removed on Dec 29, 2026. What was saved in it stays in the
// store and in backups, so these types remain to read it; nothing shows or
// changes it.

/// What a Playbook entry is: a thing they buy, steps they follow, or just
/// something worth remembering.
public enum PlaybookKind: String, Hashable, Codable, Sendable, CaseIterable {
    case pick
    case routine
    case note
}

/// One step of a routine, on chosen weekdays or every day.
public struct PlaybookStep: Hashable, Identifiable, Codable, Sendable {
    public var id: UUID
    public var text: String
    /// 0 is Monday, 6 is Sunday; empty is every day.
    public var weekdays: Set<Int>

    public init(id: UUID = UUID(), text: String, weekdays: Set<Int> = []) {
        self.id = id
        self.text = text
        self.weekdays = weekdays
    }
}

/// The reminder a repeating entry was linked to in Reminders.
public enum PlaybookReminder: Hashable, Codable, Sendable {
    /// Its `calendarItemIdentifier` and `calendarItemExternalIdentifier`.
    case linked(id: String, externalID: String)
    /// They deleted it in Reminders.
    case off
}

/// Something that works for them, kept so they don't have to figure it out
/// twice: the tee they rebuy, their shower routine, their workout split.
public struct PlaybookEntry: Hashable, Identifiable, Codable, Sendable {
    public var id: UUID
    /// Clothes, Hair, Fitness and so on.
    public var area: String
    public var kind: PlaybookKind
    public var title: String
    /// What exactly: "Uniqlo Supima Cotton crew, white and black".
    public var detail: String
    /// Where it's from: a shop, a site.
    public var source: String
    public var size: String
    public var notes: String
    /// A routine's steps, in order.
    public var steps: [PlaybookStep]
    /// For something done every so often, like cutting nails.
    public var repeatEveryDays: Int?
    public var lastDone: Day?
    /// Entries saved before repeats had reminders read back with none.
    public var reminder: PlaybookReminder?

    public init(
        id: UUID = UUID(), area: String, kind: PlaybookKind, title: String, detail: String = "", source: String = "",
        size: String = "", notes: String = "", steps: [PlaybookStep] = [], repeatEveryDays: Int? = nil, lastDone: Day? = nil,
        reminder: PlaybookReminder? = nil
    ) {
        self.id = id
        self.area = area
        self.kind = kind
        self.title = title
        self.detail = detail
        self.source = source
        self.size = size
        self.notes = notes
        self.steps = steps
        self.repeatEveryDays = repeatEveryDays
        self.lastDone = lastDone
        self.reminder = reminder
    }
}

/// One line of the sizes card: "Suit", "38S".
public struct PlaybookSize: Hashable, Identifiable, Codable, Sendable {
    public var id: UUID
    public var label: String
    public var value: String

    public init(id: UUID = UUID(), label: String, value: String) {
        self.id = id
        self.label = label
        self.value = value
    }
}

/// Every size they wear in one place, with a note for brand exceptions.
public struct PlaybookSizes: Hashable, Codable, Sendable {
    public var rows: [PlaybookSize]
    public var note: String

    public init(rows: [PlaybookSize] = [], note: String = "") {
        self.rows = rows
        self.note = note
    }
}
