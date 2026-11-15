import Core
import Foundation
import Testing

/// Seam 31 (Nov 15, 2026): which calendar Claude writes an event to, a new
/// event's repeat, and moving an event to another calendar.
@Suite struct EventCalendarsTests {
    // Sunday Nov 15, 2026.
    let today = Day(year: 2026, month: 11, day: 15)

    func refusal(_ body: () throws -> Void) -> String? {
        do { try body(); return nil } catch let refusal as ClaudeRefusal { return refusal.message } catch { return "\(error)" }
    }

    let calendars = [
        EventCalendar(id: "compass", title: "Compass", allowsChanges: true),
        EventCalendar(id: "home", title: "Home", allowsChanges: true),
        EventCalendar(id: "work", title: "Work", allowsChanges: true),
        EventCalendar(id: "holidays", title: "US Holidays", allowsChanges: false)
    ]

    func resolve(_ name: String?, hidden: Set<String> = [], compass: String? = "compass") throws -> EventCalendar? {
        try ClaudeRules.writableCalendar(named: name, in: calendars, hidden: hidden, compassCalendarID: compass)
    }

    // MARK: Choosing a calendar

    @Test func noNameMeansTheCompassCalendar() throws {
        // Nil: the Compass calendar, made on first use.
        #expect(try resolve(nil) == nil)
        #expect(try resolve(nil, compass: nil) == nil)
    }

    @Test func aWritableCalendarIsFoundByNameIgnoringCase() throws {
        #expect(try resolve("Home")?.id == "home")
        #expect(try resolve(" work ")?.id == "work")
        // "Compass" is the calendar Compass made, or nil to make it.
        #expect(try resolve("compass")?.id == "compass")
        #expect(try resolve("Compass", compass: nil) == nil)
        // One of theirs that happens to be called Compass is never taken over.
        let theirs = [EventCalendar(id: "mine", title: "Compass", allowsChanges: true)]
        #expect(try ClaudeRules.writableCalendar(named: "Compass", in: theirs, hidden: [], compassCalendarID: nil) == nil)
    }

    @Test func aReadOnlyCalendarIsRefusedNamingTheWritableOnes() {
        let message = refusal { _ = try resolve("US Holidays") }
        #expect(message?.contains("read-only") == true)
        #expect(message?.contains("Compass, Home, Work") == true)
        #expect(message?.contains("US Holidays can") != true)
    }

    @Test func anUnknownNameIsRefusedNamingTheWritableOnes() {
        let message = refusal { _ = try resolve("Gym") }
        #expect(message?.contains("No calendar called Gym") == true)
        #expect(message?.contains("Compass, Home, Work") == true)
        // A calendar they hide from Compass: Claude couldn't read the event back.
        let hidden = refusal { _ = try resolve("Work", hidden: ["work"]) }
        #expect(hidden?.contains("hide") == true && hidden?.contains("Compass, Home.") == true)
        // Two writable calendars of one name (iCloud and On My Mac) can't be told apart.
        let twice = calendars + [EventCalendar(id: "home2", title: "home", allowsChanges: true)]
        #expect(
            refusal { _ = try ClaudeRules.writableCalendar(named: "Home", in: twice, hidden: [], compassCalendarID: "compass") }?
                .contains("More than one") == true)
    }

    // MARK: Moving an event to another calendar

    func dentist(in calendar: String) -> ClaudeEvent {
        ClaudeEvent(
            id: "e1", externalID: nil, title: "Dentist", start: .distantPast, end: .distantFuture, isAllDay: false,
            calendarID: calendar)
    }

    @Test func anEventMovesToAnotherWritableCalendar() throws {
        let moved = try ClaudeRules.editEvent(dentist(in: "home"), title: nil, notes: nil, calendarID: "work")
        #expect(moved.calendarID == "work" && moved.title == "Dentist" && moved.notes == nil)
        // A title and a calendar at once.
        let both = try ClaudeRules.editEvent(dentist(in: "home"), title: "Dentist, Dr. Lee", notes: nil, calendarID: "work")
        #expect(both.calendarID == "work" && both.title == "Dentist, Dr. Lee")
        // Already there: nothing to change.
        #expect(refusal { _ = try ClaudeRules.editEvent(self.dentist(in: "home"), title: nil, notes: nil, calendarID: "home") }?.contains("nothing") == true)

        let work = calendars[2]
        let event = CalendarEvent(id: "e1@1", title: "Dentist", calendarID: "home", start: .distantPast, end: .distantFuture)
        let access = EventAccess(calendarTitle: "Home", allowsChanges: true, organizedBySomeoneElse: false)
        #expect(refusal { try ClaudeRules.checkMove(event, access: access, to: work, compassCalendarID: "compass", own: []) } == nil)
        // The Compass calendar holds only Claude's own events, which it may move out.
        #expect(
            refusal { try ClaudeRules.checkMove(event, access: access, to: self.calendars[0], compassCalendarID: "compass", own: []) }?
                .contains("Compass calendar") == true)
        #expect(refusal { try ClaudeRules.checkMove(event, access: access, to: self.calendars[0], compassCalendarID: "compass", own: ["e1"]) } == nil)
        // A repeating event moves whole, which they do in Calendar.
        var repeating = access
        repeating.repeats = true
        #expect(
            refusal { try ClaudeRules.checkMove(event, access: repeating, to: work, compassCalendarID: "compass", own: []) }?
                .contains("repeats") == true)
    }

    @Test func anEventClaudeMadeStaysItsOwnAfterAMoveChangesItsID() {
        let made = ClaudeEvent(id: "a", externalID: "ext-a", title: "Focus", start: .now, end: .now, isAllDay: false, calendarID: "compass")
        var moved = made
        (moved.id, moved.externalID, moved.calendarID) = ("b", "ext-b", "work")
        var theirs = dentist(in: "home")
        theirs.id = "t"
        var theirsMoved = theirs
        (theirsMoved.id, theirsMoved.calendarID) = ("u", "work")
        // Newest first, as the log reads.
        let log = [
            ClaudeActivity(tool: "edit_event", summary: "Moved Dentist", change: .eventEdited(before: theirs, after: theirsMoved)),
            ClaudeActivity(tool: "edit_event", summary: "Moved Focus", change: .eventEdited(before: made, after: moved)),
            ClaudeActivity(tool: "create_event", summary: "Added Focus", change: .eventCreated(made))
        ]
        #expect(ClaudeRules.ownEvents(log) == ["a", "ext-a", "b", "ext-b"])
    }

    @Test func aRenamedCompassCalendarSharingAnotherNameIsAmbiguous() {
        var renamed = calendars
        renamed[0].title = "Home"
        #expect(
            refusal { _ = try ClaudeRules.writableCalendar(named: "Home", in: renamed, hidden: [], compassCalendarID: "compass") }?
                .contains("More than one") == true)
        // Its own name still finds it.
        #expect((try? ClaudeRules.writableCalendar(named: "Compass", in: renamed, hidden: [], compassCalendarID: "compass"))??.id == "compass")
    }

    // MARK: Deleting

    @Test func claudeDeletesTheEventsItMadeOnAnyCalendar() {
        let home = EventAccess(calendarTitle: "Home", allowsChanges: true, organizedBySomeoneElse: false)
        // Its own on Home, named by one date or as the event: deleted.
        let run = CalendarEvent(id: "run@1793448000", title: "Run", calendarID: "home", start: .distantPast, end: .distantFuture)
        #expect(refusal { try ClaudeRules.checkDelete(run, access: home, hidden: [], compassCalendarID: "compass", own: ["run"]) } == nil)
        // Theirs on Home: refused.
        #expect(
            refusal { try ClaudeRules.checkDelete(run, access: home, hidden: [], compassCalendarID: "compass", own: ["other"]) }?
                .contains("didn't create") == true)
        // In the Compass calendar, as before: only its own.
        let focus = CalendarEvent(id: "focus", title: "Focus", calendarID: "compass", start: .distantPast, end: .distantFuture)
        #expect(refusal { try ClaudeRules.checkDelete(focus, access: home, hidden: [], compassCalendarID: "compass", own: ["focus"]) } == nil)
        #expect(refusal { try ClaudeRules.checkDelete(focus, access: home, hidden: [], compassCalendarID: "compass", own: []) } != nil)
        // Its own, once the calendar went read-only, hidden, or someone added guests: refused.
        let readOnly = EventAccess(calendarTitle: "Home", allowsChanges: false, organizedBySomeoneElse: false)
        #expect(
            refusal { try ClaudeRules.checkDelete(run, access: readOnly, hidden: [], compassCalendarID: "compass", own: ["run"]) }?
                .contains("read-only") == true)
        #expect(
            refusal { try ClaudeRules.checkDelete(run, access: home, hidden: ["home"], compassCalendarID: "compass", own: ["run"]) }?
                .contains("hide") == true)
        let guests = EventAccess(calendarTitle: "Home", allowsChanges: true, organizedBySomeoneElse: false, hasGuests: true)
        #expect(
            refusal { try ClaudeRules.checkDelete(run, access: guests, hidden: [], compassCalendarID: "compass", own: ["run"]) }?
                .contains("guests") == true)
    }

    @Test func theLogKnowsEventsClaudeMadeOnOtherCalendars() {
        let run = ClaudeEvent(
            id: "run", externalID: "ext-run", title: "Run", start: .now, end: .now, isAllDay: false, calendarID: "home",
            repeating: ReminderRepeat(frequency: .weekly))
        let log = [ClaudeActivity(tool: "create_event", summary: "Added Run", change: .eventCreated(run))]
        #expect(
            ClaudeRules.isOwn(CalendarEvent(id: "run@1793448000", title: "Run", calendarID: "home", start: .now, end: .now), in: ClaudeRules.ownEvents(log)))
        #expect(
            !ClaudeRules.isOwn(CalendarEvent(id: "gym@1793448000", title: "Gym", calendarID: "home", start: .now, end: .now), in: ClaudeRules.ownEvents(log)))
    }

    @Test func eventsLoggedBeforeCalendarsAndRepeatsReadBack() throws {
        let old = #"{"id":"e1","title":"Focus","start":0,"end":3600,"isAllDay":false}"#
        let event = try JSONDecoder().decode(ClaudeEvent.self, from: Data(old.utf8))
        #expect(event.calendarID == nil && event.repeating == nil && event.title == "Focus")
    }

    // MARK: A new event's repeat

    @Test func aWeekdayRepeatWithAnEndDayIsKept() throws {
        // Tuesday Nov 17, 2026; Tuesdays and Thursdays through the year's end.
        let tuesday = Day(year: 2026, month: 11, day: 17)
        let end = Day(year: 2026, month: 12, day: 31)
        let asked = try ClaudeRules.reminderRepeat("weekly", every: nil, weekdays: ["tue", "thu"], until: end)
        let rule = try ClaudeRules.eventRepeat(asked, startingOn: tuesday)
        #expect(rule == ReminderRepeat(frequency: .weekly, weekdays: [1, 3], until: end))
        #expect(rule?.text == "weekly on Tue, Thu until 2026-12-31")
        // No repeat, or "none", is a single event.
        #expect(try ClaudeRules.eventRepeat(nil, startingOn: tuesday) == nil)
        #expect(try ClaudeRules.eventRepeat(.never, startingOn: tuesday) == nil)
    }

    @Test func aRepeatThatEndsBeforeItStartsOrSkipsItsFirstDayIsRefused() throws {
        let tuesday = Day(year: 2026, month: 11, day: 17)
        let early = try ClaudeRules.reminderRepeat("daily", every: nil, weekdays: [], until: today)
        #expect(refusal { _ = try ClaudeRules.eventRepeat(early, startingOn: tuesday) }?.contains("before") == true)
        // Calendar would show a Tuesday that isn't on a Mon/Wed rule.
        let skips = try ClaudeRules.reminderRepeat("weekly", every: nil, weekdays: ["mon", "wed"], until: nil)
        #expect(refusal { _ = try ClaudeRules.eventRepeat(skips, startingOn: tuesday) }?.contains("Tue") == true)
    }
}
