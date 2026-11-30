import Foundation

@main
struct PersonStatementChecks {
    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        precondition(condition(), message)
    }

    static var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    static func day(_ d: Int, hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: d, hour: hour))!
    }

    static func line(_ d: Int, _ kind: StatementLine.Kind, _ amount: Double, hour: Int = 12) -> StatementLine {
        StatementLine(id: UUID(), date: day(d, hour: hour), title: "\(kind) \(amount)", detail: nil, kind: kind, amount: amount)
    }

    static func main() {
        // Settled once on the 5th, then two new bills and a part payment.
        let ledger = [
            line(10, .theyPaid, 100),
            line(1, .share, 300),
            line(5, .theyPaid, 300),
            line(8, .share, 200),
            line(3, .theyCovered, 0.004),
            line(12, .youPaid, 50),
        ]

        let all = PersonStatement.make(from: ledger, range: .allTime, calendar: calendar)
        expect(all.lines.map(\.date) == all.lines.map(\.date).sorted(), "All time is oldest first")
        expect(abs(all.closing - 149.996) < 0.0001, "All time closing is the full balance")

        let since = PersonStatement.make(from: ledger, range: .sinceSettled, calendar: calendar)
        expect(since.lines.count == 3, "Since settled starts after the last zero balance")
        expect(since.opening == 0 && since.closing == 150, "Since settled closing matches what's owed now")
        expect(since.start == day(8), "Since settled starts at the first unsettled entry")

        // Fully settled now: show the cycle that ended settled.
        let settled = ledger + [line(20, .theyPaid, 150)]
        let lastCycle = PersonStatement.make(from: settled, range: .sinceSettled, calendar: calendar)
        expect(lastCycle.lines.count == 4 && abs(lastCycle.closing) < PersonStatement.epsilon, "Settled now shows the last settled cycle")

        let neverSettled = [line(1, .share, 10), line(2, .share, 20)]
        expect(PersonStatement.make(from: neverSettled, range: .sinceSettled, calendar: calendar).lines.count == 2, "Never settled shows everything")
        expect(PersonStatement.make(from: [], range: .sinceSettled, calendar: calendar).isEmpty, "Empty ledger is empty")

        // Custom range: whole days, opening carried in, later entries excluded.
        let custom = PersonStatement.make(from: ledger, range: .custom(start: day(8, hour: 23), end: day(10, hour: 0)), calendar: calendar)
        expect(custom.lines.count == 2, "Custom range includes both end days")
        expect(abs(custom.opening - (-0.004)) < 0.0001, "Opening carries the balance before the range")
        expect(abs(custom.closing - 99.996) < 0.0001, "Closing is opening plus the period")
        let reversed = PersonStatement.make(from: ledger, range: .custom(start: day(10), end: day(8)), calendar: calendar)
        expect(reversed == custom, "Reversed dates give the same range")

        expect(since.total(.share) == 200 && since.total(.youPaid) == 50 && since.total(.theyPaid) == 100, "Totals by kind")
        print("PersonStatementChecks passed")
    }
}
