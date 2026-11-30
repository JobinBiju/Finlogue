//
//  PersonStatement.swift
//  Finlogue
//
//  The maths behind a shareable statement for one person: which ledger lines
//  fall in a period, the balance carried in, and the balance at the end.
//  Foundation-only so it can be checked outside the app (Tests/).
//

import Foundation

/// One ledger entry as it appears on a statement. `amount` is always positive;
/// `kind` says which way it moves what the person owes you.
struct StatementLine: Identifiable, Equatable {
    enum Kind: Equatable {
        /// Their share of a bill you paid — they owe more.
        case share
        /// Money you paid them (repayment or a loan) — they owe more.
        case youPaid
        /// Money they paid you — they owe less.
        case theyPaid
        /// An expense of yours they paid for — they owe less.
        case theyCovered
    }

    let id: UUID
    let date: Date
    let title: String
    let detail: String?
    let kind: Kind
    let amount: Double

    /// Signed change to "what they owe you".
    var effect: Double {
        switch kind {
        case .share, .youPaid: amount
        case .theyPaid, .theyCovered: -amount
        }
    }
}

enum StatementRange: Hashable {
    /// Everything since the balance last came back to zero. When the balance is
    /// zero right now, the last cycle that ended settled.
    case sinceSettled
    case allTime
    /// Whole days, both ends inclusive.
    case custom(start: Date, end: Date)
}

struct PersonStatement: Equatable {
    /// Balance carried into the period (positive = they owe you).
    let opening: Double
    /// Lines in the period, oldest first.
    let lines: [StatementLine]
    /// Balance at the end of the period.
    let closing: Double
    /// First and last day the statement covers; nil when it has no lines and
    /// no fixed range.
    let start: Date?
    let end: Date?

    static let epsilon = 0.005

    var isEmpty: Bool { lines.isEmpty && abs(opening) < Self.epsilon }

    func total(_ kind: StatementLine.Kind) -> Double {
        lines.filter { $0.kind == kind }.reduce(0) { $0 + $1.amount }
    }

    static func make(
        from all: [StatementLine],
        range: StatementRange,
        calendar: Calendar = .current
    ) -> PersonStatement {
        // Stable oldest-first order: ties keep the order they came in.
        let sorted = all.enumerated()
            .sorted { ($0.element.date, $0.offset) < ($1.element.date, $1.offset) }
            .map(\.element)

        switch range {
        case .allTime:
            return PersonStatement(
                opening: 0, lines: sorted, closing: sum(sorted),
                start: sorted.first?.date, end: sorted.last?.date
            )

        case .sinceSettled:
            var running = 0.0
            var zeros: [Int] = []
            for (index, line) in sorted.enumerated() {
                running += line.effect
                if abs(running) < epsilon { zeros.append(index) }
            }
            let settledNow = abs(running) < epsilon
            // When settled now, the last zero is the end of the list; start
            // after the one before it so the statement shows that last cycle.
            let cut = settledNow ? zeros.dropLast().last : zeros.last
            let lines = Array(sorted[(cut.map { $0 + 1 } ?? 0)...])
            return PersonStatement(
                opening: 0, lines: lines, closing: sum(lines),
                start: lines.first?.date, end: lines.last?.date
            )

        case .custom(let start, let end):
            let from = calendar.startOfDay(for: min(start, end))
            let lastDay = calendar.startOfDay(for: max(start, end))
            let until = calendar.date(byAdding: .day, value: 1, to: lastDay) ?? lastDay
            let opening = sum(sorted.filter { $0.date < from })
            let lines = sorted.filter { $0.date >= from && $0.date < until }
            return PersonStatement(
                opening: opening, lines: lines, closing: opening + sum(lines),
                start: from, end: lastDay
            )
        }
    }

    private static func sum(_ lines: [StatementLine]) -> Double {
        lines.reduce(0) { $0 + $1.effect }
    }
}
