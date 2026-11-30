//
//  PersonStatementView.swift
//  Finlogue
//
//  A shareable statement of what a person owes: pick a period (since last
//  settled, all time, or custom dates), preview the receipt, and share it as a
//  PDF or a JPG. The receipt uses a fixed light palette so it reads the same
//  on the friend's phone whatever theme you use.
//

import SwiftUI
import UIKit

struct PersonStatementView: View {
    let person: Person

    @Environment(\.dismiss) private var dismiss

    @State private var mode: Mode = .sinceSettled
    @State private var customStart: Date
    @State private var customEnd = Date.now
    @State private var sharing: SharedFile?

    private enum Mode: CaseIterable, Hashable {
        case sinceSettled, allTime, custom

        var label: String {
            switch self {
            case .sinceSettled: "Since settled"
            case .allTime: "All time"
            case .custom: "Dates"
            }
        }
    }

    private struct SharedFile: Identifiable {
        let url: URL
        var id: URL { url }
    }

    init(person: Person) {
        self.person = person
        let monthAgo = Calendar.current.date(byAdding: .month, value: -1, to: .now) ?? .now
        _customStart = State(initialValue: monthAgo)
    }

    private var range: StatementRange {
        switch mode {
        case .sinceSettled: .sinceSettled
        case .allTime: .allTime
        case .custom: .custom(start: customStart, end: customEnd)
        }
    }

    private var statement: PersonStatement {
        PersonStatement.make(from: person.statementLines, range: range)
    }

    var body: some View {
        let statement = statement
        VStack(spacing: 0) {
            Capsule()
                .fill(FinTheme.line)
                .frame(width: 38, height: 5)
                .padding(.top, 10)
                .padding(.bottom, 2)

            HStack {
                Button("Done") { dismiss() }
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(FinTheme.ink600)
                Spacer()
                Text("Statement")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(FinTheme.ink)
                Spacer()
                Text("Done").font(.system(size: 16, weight: .medium)).hidden()
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 12)

            VStack(spacing: 12) {
                LiquidSegmentedControl(
                    items: Mode.allCases,
                    selection: mode,
                    spacing: 4,
                    onSelect: { newMode in
                        FinHaptics.selection()
                        withAnimation(FinMotion.move) { mode = newMode }
                    },
                    segment: { item, _, onPill in
                        Text(item.label)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(onPill ? FinTheme.cream : FinTheme.ink600)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                    },
                    pill: { shape in shape.fill(FinTheme.ink) }
                )
                .padding(4)
                .background(FinTheme.paper, in: Capsule())

                if mode == .custom {
                    HStack {
                        Text("From").font(.system(size: 14, weight: .medium)).foregroundStyle(FinTheme.ink400)
                        ThemedDateField(date: $customStart)
                        Spacer()
                        Text("To").font(.system(size: 14, weight: .medium)).foregroundStyle(FinTheme.ink400)
                        ThemedDateField(date: $customEnd)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(FinTheme.paper, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .transition(.opacity)
                }
            }
            .padding(.horizontal, 20)

            ScrollView {
                StatementReceipt(person: person, statement: statement, range: range)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .shadow(color: FinTheme.shadowTint.opacity(0.10), radius: 12, x: 0, y: 6)
                    .padding(20)
            }

            HStack(spacing: 10) {
                shareButton("PDF", symbol: "doc.richtext", primary: true) {
                    StatementExporter.pdf(person: person, statement: statement, range: range)
                }
                shareButton("Image", symbol: "photo", primary: false) {
                    StatementExporter.jpeg(person: person, statement: statement, range: range)
                }
            }
            .disabled(statement.isEmpty)
            .opacity(statement.isEmpty ? 0.45 : 1)
            .padding(.horizontal, 20)
            .padding(.top, 4)
            .padding(.bottom, 12)
        }
        .background(FinTheme.canvas)
        .sheet(item: $sharing) { file in
            ShareSheet(items: [file.url])
                .presentationDetents([.medium, .large])
        }
    }

    private func shareButton(
        _ title: String, symbol: String, primary: Bool, export: @escaping () -> URL?
    ) -> some View {
        Button {
            FinHaptics.tap()
            if let url = export() { sharing = SharedFile(url: url) }
        } label: {
            Label("Share \(title)", systemImage: symbol)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(primary ? .white : FinTheme.ink)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background {
                    if primary {
                        Capsule().fill(FinTheme.coral)
                    } else {
                        Capsule().strokeBorder(FinTheme.line, lineWidth: 1.5)
                    }
                }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Ledger → statement lines

extension Person {
    /// Every ledger entry for this person, phrased for someone reading the
    /// statement (the person themself, not you).
    var statementLines: [StatementLine] {
        let shares = (splits ?? []).map { split -> StatementLine in
            let transaction = split.transaction
            var detail: String?
            if let transaction {
                detail = "Share of \(CurrencyFormatter.string(transaction.amount)) bill"
                if transaction.charges > 0 {
                    detail! += " + \(CurrencyFormatter.string(transaction.charges)) fee"
                }
            }
            return StatementLine(
                id: split.id,
                date: transaction?.date ?? split.createdAt,
                title: transaction?.name ?? "Shared expense",
                detail: detail,
                kind: .share,
                amount: split.shareAmount
            )
        }
        let others = (transactions ?? []).compactMap { transaction -> StatementLine? in
            let note = transaction.note?.trimmingCharacters(in: .whitespacesAndNewlines)
            let detail = (note?.isEmpty ?? true) ? nil : note
            if transaction.isSettlement {
                let received = transaction.type == .income
                let earlier = transaction.account == nil
                let title = switch (received, earlier) {
                case (true, false): "Payment from \(name)"
                case (true, true): "Earlier balance owed to \(name)"
                case (false, false): "Paid to \(name)"
                case (false, true): "Earlier balance owed by \(name)"
                }
                return StatementLine(
                    id: transaction.id, date: transaction.date, title: title, detail: detail,
                    kind: received ? .theyPaid : .youPaid, amount: transaction.amount
                )
            }
            if transaction.paidByPerson && transaction.type == .expense {
                return StatementLine(
                    id: transaction.id, date: transaction.date, title: transaction.name,
                    detail: "Paid by \(name)", kind: .theyCovered, amount: transaction.amount
                )
            }
            return nil
        }
        return shares + others
    }
}

// MARK: - Receipt

/// The statement itself — used for the on-screen preview and for export.
struct StatementReceipt: View {
    let person: Person
    let statement: PersonStatement
    let range: StatementRange
    var generatedAt = Date.now

    // Fixed palette: the shared file should not depend on the app theme.
    private let paper = Color.white
    private let ink = Color(hex: "#1F1B16")
    private let muted = Color(hex: "#8C877B")
    private let line = Color(hex: "#E6E0D4")
    private let wash = Color(hex: "#F7F3EC")
    private let green = Color(hex: "#2E9E5B")
    private let red = Color(hex: "#D64545")

    private var closing: Double { statement.closing }

    private var headline: String {
        if closing > PersonStatement.epsilon { return "\(person.name) owes" }
        if closing < -PersonStatement.epsilon { return "Owed to \(person.name)" }
        return "All settled up"
    }

    private var period: String {
        func span(_ start: Date, _ end: Date) -> String {
            if Calendar.current.isDate(start, inSameDayAs: end) {
                return start.formatted(.dateTime.day().month(.abbreviated).year())
            }
            // "21–28 Nov 2026" / "28 Oct – 4 Nov 2026"
            return (min(start, end)..<max(start, end)).formatted(.interval.day().month(.abbreviated).year())
        }
        switch range {
        case .custom:
            guard let start = statement.start, let end = statement.end else { return "" }
            return span(start, end)
        case .sinceSettled, .allTime:
            guard let start = statement.start, let end = statement.end else { return "No activity yet" }
            let span = span(start, end)
            if case .sinceSettled = range, abs(closing) >= PersonStatement.epsilon {
                return "Since last settled · \(span)"
            }
            return span
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            dashed
            if statement.isEmpty {
                Text("Nothing in this period.")
                    .font(.system(size: 14))
                    .foregroundStyle(muted)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
            } else {
                entries
                dashed
                summary
            }
            footer
        }
        .background(paper)
        .environment(\.colorScheme, .light)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("STATEMENT")
                        .font(.system(size: 11, weight: .bold))
                        .kerning(1.4)
                        .foregroundStyle(muted)
                    Text(person.name)
                        .font(.system(size: 24, weight: .heavy))
                        .kerning(-0.4)
                        .foregroundStyle(ink)
                    Text(period)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(muted)
                }
                Spacer(minLength: 12)
                Text(person.initials)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(Color(hex: person.colorHex), in: Circle())
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(headline)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(muted)
                Text(CurrencyFormatter.string(abs(closing)))
                    .font(.system(size: 34, weight: .heavy))
                    .kerning(-0.6)
                    .monospacedDigit()
                    .foregroundStyle(abs(closing) < PersonStatement.epsilon ? muted : ink)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(wash, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .padding(22)
    }

    private var entries: some View {
        VStack(spacing: 0) {
            if abs(statement.opening) >= PersonStatement.epsilon {
                entryRow(
                    date: statement.start, title: "Balance brought forward",
                    detail: statement.opening > 0 ? "\(person.name) owed" : "Owed to \(person.name)",
                    signed: statement.opening,
                    divider: !statement.lines.isEmpty
                )
            }
            ForEach(statement.lines) { item in
                entryRow(
                    date: item.date, title: item.title, detail: item.detail, signed: item.effect,
                    // The dashed rule below the list already closes the last row.
                    divider: item.id != statement.lines.last?.id
                )
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 8)
    }

    private func entryRow(date: Date?, title: String, detail: String?, signed: Double, divider: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(date?.formatted(.dateTime.day().month(.abbreviated)) ?? "")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(muted)
                .monospacedDigit()
                .frame(width: 46, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(ink)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail {
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            Text(CurrencyFormatter.signedString(signed))
                .font(.system(size: 14, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(signed < 0 ? green : ink)
        }
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) {
            if divider {
                Rectangle().fill(line.opacity(0.6)).frame(height: 0.5)
            }
        }
    }

    private var summary: some View {
        VStack(spacing: 8) {
            if abs(statement.opening) >= PersonStatement.epsilon {
                summaryRow("Brought forward", CurrencyFormatter.signedString(statement.opening))
            }
            summaryItem("Shared bills", .share, sign: 1)
            summaryItem("Paid to \(person.name)", .youPaid, sign: 1)
            summaryItem("Payments from \(person.name)", .theyPaid, sign: -1)
            summaryItem("Paid by \(person.name)", .theyCovered, sign: -1)
            HStack {
                Text(closing < -PersonStatement.epsilon ? "Balance owed to \(person.name)" : "Balance due")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(ink)
                Spacer()
                Text(CurrencyFormatter.string(abs(closing)))
                    .font(.system(size: 17, weight: .heavy))
                    .monospacedDigit()
                    .foregroundStyle(closing < -PersonStatement.epsilon ? red : ink)
            }
            .padding(.top, 6)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
    }

    @ViewBuilder
    private func summaryItem(_ title: String, _ kind: StatementLine.Kind, sign: Double) -> some View {
        let total = statement.total(kind)
        if total >= PersonStatement.epsilon {
            summaryRow(title, CurrencyFormatter.signedString(sign * total))
        }
    }

    private func summaryRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).font(.system(size: 13)).foregroundStyle(muted)
            Spacer()
            Text(value).font(.system(size: 13, weight: .medium)).monospacedDigit().foregroundStyle(ink)
        }
    }

    private var footer: some View {
        Text("Made with Finlogue · \(generatedAt.formatted(date: .abbreviated, time: .shortened))")
            .font(.system(size: 11))
            .foregroundStyle(muted)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(wash)
    }

    private var dashed: some View {
        Line()
            .stroke(line, style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            .frame(height: 1)
            .padding(.horizontal, 22)
    }

    private struct Line: Shape {
        func path(in rect: CGRect) -> Path {
            Path { $0.move(to: CGPoint(x: 0, y: rect.midY)); $0.addLine(to: CGPoint(x: rect.maxX, y: rect.midY)) }
        }
    }
}

// MARK: - Export

@MainActor
enum StatementExporter {
    /// Width of the exported receipt in points — phone-friendly, prints fine.
    static let width: CGFloat = 400

    static func pdf(person: Person, statement: PersonStatement, range: StatementRange) -> URL? {
        let renderer = makeRenderer(person: person, statement: statement, range: range)
        guard let url = fileURL(for: person, ext: "pdf") else { return nil }
        var ok = false
        renderer.render { size, draw in
            var box = CGRect(origin: .zero, size: size)
            guard let context = CGContext(url as CFURL, mediaBox: &box, nil) else { return }
            context.beginPDFPage(nil)
            draw(context)
            context.endPDFPage()
            context.closePDF()
            ok = true
        }
        return ok ? url : nil
    }

    static func jpeg(person: Person, statement: PersonStatement, range: StatementRange) -> URL? {
        let renderer = makeRenderer(person: person, statement: statement, range: range)
        // Keep very long statements under ~16k pixels tall.
        let height = renderer.uiImage.map { $0.size.height } ?? 1000
        renderer.scale = min(3, max(1, 16_000 / max(height, 1)))
        guard let data = renderer.uiImage?.jpegData(compressionQuality: 0.92),
              let url = fileURL(for: person, ext: "jpg") else { return nil }
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    private static func makeRenderer(
        person: Person, statement: PersonStatement, range: StatementRange
    ) -> ImageRenderer<some View> {
        let renderer = ImageRenderer(
            content: StatementReceipt(person: person, statement: statement, range: range)
                .frame(width: width)
        )
        renderer.proposedSize = ProposedViewSize(width: width, height: nil)
        renderer.isOpaque = true
        renderer.scale = 1
        return renderer
    }

    private static func fileURL(for person: Person, ext: String) -> URL? {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Statements", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let safeName = person.name
            .components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>"))
            .joined(separator: "-")
        let stamp = Date.now.formatted(.iso8601.year().month().day())
        return folder.appendingPathComponent("\(safeName) statement \(stamp).\(ext)")
    }
}
