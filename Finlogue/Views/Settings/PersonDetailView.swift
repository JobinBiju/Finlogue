//
//  PersonDetailView.swift
//  Finlogue
//
//  A person's ledger: outstanding balance, their shares of shared transactions,
//  and repayments — with a button to record a new repayment.
//

import SwiftUI
import SwiftData

struct PersonDetailView: View {
    let person: Person

    @EnvironmentObject private var store: TransactionStore
    @EnvironmentObject private var tabBarVisibility: TabBarVisibility
    @Environment(\.dismiss) private var dismiss

    @State private var showSettlement = false
    @State private var showBorrowed = false
    @State private var showLent = false
    @State private var showEdit = false
    @State private var showStatement = false
    @State private var editing: EditTarget?

    /// What an activity row opens. Keyed on the transaction, not the ledger
    /// entry: saving a shared bill rebuilds its splits, and a sheet keyed on a
    /// (now deleted) split would read a dead model while dismissing.
    private enum EditTarget: Identifiable {
        case sharedBill(Transaction)
        case settlement(Transaction)
        case borrowed(Transaction)

        var id: UUID {
            switch self {
            case .sharedBill(let t), .settlement(let t), .borrowed(let t): t.id
            }
        }
    }

    private enum LedgerEntry: Identifiable {
        case share(TransactionSplit)
        case settlement(Transaction)
        case borrowed(Transaction)

        var id: UUID {
            switch self {
            case .share(let s): s.id
            case .settlement(let t), .borrowed(let t): t.id
            }
        }
        var date: Date {
            switch self {
            case .share(let s): s.transaction?.date ?? s.createdAt
            case .settlement(let t), .borrowed(let t): t.date
            }
        }
    }

    private var ledger: [LedgerEntry] {
        let shares = (person.splits ?? []).map(LedgerEntry.share)
        let transactions = person.transactions ?? []
        let settlements = transactions
            .filter { $0.isSettlement }
            .map(LedgerEntry.settlement)
        let borrowed = transactions
            .filter { $0.paidByPerson }
            .map(LedgerEntry.borrowed)
        return (shares + settlements + borrowed).sorted { $0.date > $1.date }
    }

    /// The most recent real settlement (a "previous debt" opening entry has
    /// no account and isn't one). Activity after it is what the balance is
    /// made of; everything before is history.
    private var lastSettlement: Transaction? {
        (person.transactions ?? [])
            .filter { $0.isSettlement && $0.account != nil }
            .max { $0.date < $1.date }
    }

    private var recentEntries: [LedgerEntry] {
        guard let settled = lastSettlement else { return ledger }
        return ledger.filter { $0.date > settled.date }
    }

    private var earlierEntries: [LedgerEntry] {
        guard let settled = lastSettlement else { return [] }
        return ledger.filter { $0.date <= settled.date }
    }

    var body: some View {
        List {
            headerSection
            balanceSection
            if !ledger.isEmpty {
                let recent = recentEntries
                let earlier = earlierEntries
                if !recent.isEmpty {
                    activitySection(recent, title: lastSettlement == nil ? "Activity" : "Since last settled")
                }
                if !earlier.isEmpty {
                    activitySection(earlier, title: recent.isEmpty ? "Activity" : "Earlier")
                }
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(20)
        .scrollContentBackground(.hidden)
        .background(FinTheme.canvas)
        .contentMargins(.horizontal, 24, for: .scrollContent)
        .contentMargins(.bottom, 24, for: .scrollContent)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear { tabBarVisibility.isHidden = true }
        .sheet(isPresented: $showSettlement) {
            SettlementEditorView(
                person: person,
                direction: person.outstanding < -0.005 ? .paid : .received
            )
        }
        .sheet(isPresented: $showBorrowed) {
            BorrowedExpenseEditorView(person: person)
        }
        .sheet(isPresented: $showLent) {
            SettlementEditorView(person: person, lending: true)
        }
        .sheet(isPresented: $showEdit) {
            PersonEditorView(person: person)
        }
        .sheet(isPresented: $showStatement) {
            PersonStatementView(person: person)
        }
        .sheet(item: $editing) { target in
            editor(for: target)
        }
    }

    private func activitySection(_ entries: [LedgerEntry], title: String) -> some View {
        Section {
            ForEach(entries) { entry in
                ledgerRow(entry)
                    .contentShape(Rectangle())
                    .onTapGesture { edit(entry) }
                    .swipeActions(edge: .trailing) {
                        Button {
                            edit(entry)
                        } label: {
                            Label("Edit", systemImage: "pencil")
                        }
                        .tint(.orange)
                    }
            }
        } header: {
            SectionHeader(title)
        }
    }

    // MARK: Editing activity

    /// Each kind of entry opens the editor it was made with: a share edits the
    /// whole shared bill (splits included), settlements and "they paid for me"
    /// expenses reopen their own sheets.
    private func edit(_ entry: LedgerEntry) {
        let target: EditTarget? = switch entry {
        case .share(let split): split.transaction.map(EditTarget.sharedBill)
        case .settlement(let transaction): .settlement(transaction)
        case .borrowed(let transaction): .borrowed(transaction)
        }
        guard let target else { return }
        FinHaptics.tap()
        editing = target
    }

    @ViewBuilder
    private func editor(for target: EditTarget) -> some View {
        switch target {
        case .sharedBill(let transaction):
            TransactionEditorView(transaction: transaction)
        case .settlement(let transaction):
            SettlementEditorView(person: person, settlement: transaction)
        case .borrowed(let transaction):
            BorrowedExpenseEditorView(person: person, expense: transaction)
        }
    }

    // MARK: Header

    private var headerSection: some View {
        Section {
        } header: {
            HStack {
                Button {
                    FinHaptics.tap()
                    dismiss()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(FinTheme.ink)
                        .frame(width: 44, height: 44)
                        .background(FinTheme.paper, in: Circle())
                        .shadow(color: FinTheme.shadowTint.opacity(0.06), radius: 4, x: 0, y: 2)
                }
                .buttonStyle(.plain)
                Text(person.name)
                    .font(.system(size: 26, weight: .heavy))
                    .kerning(-0.5)
                    .foregroundStyle(FinTheme.ink)
                    .lineLimit(1)
                    .padding(.leading, 8)
                Spacer()
                Button {
                    FinHaptics.tap()
                    showStatement = true
                } label: {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(FinTheme.ink)
                        .frame(width: 44, height: 44)
                        .background(FinTheme.paper, in: Circle())
                        .shadow(color: FinTheme.shadowTint.opacity(0.06), radius: 4, x: 0, y: 2)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Share statement")
                Button {
                    FinHaptics.tap()
                    showEdit = true
                } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(FinTheme.ink)
                        .frame(width: 44, height: 44)
                        .background(FinTheme.paper, in: Circle())
                        .shadow(color: FinTheme.shadowTint.opacity(0.06), radius: 4, x: 0, y: 2)
                }
                .buttonStyle(.plain)
            }
            .textCase(nil)
            .finHeaderAligned()
            .padding(.top, 8)
        }
    }

    // MARK: Outstanding balance + action

    private var isSettled: Bool { abs(person.outstanding) <= 0.005 }

    private var balanceSection: some View {
        Section {
            VStack(spacing: 18) {
                PersonAvatar(person: person, size: 56)

                VStack(spacing: 4) {
                    Text(balanceCaption)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(FinTheme.ink400)
                    Text(CurrencyFormatter.string(abs(person.outstanding)))
                        .font(.system(size: 36, weight: .heavy))
                        .kerning(-0.6)
                        .foregroundStyle(balanceColor)
                        .monospacedDigit()
                        .contentTransition(.numericText(value: person.outstanding))
                        .animation(FinMotion.surface, value: person.outstanding)
                    if let detail = balanceDetail {
                        Text(detail)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(FinTheme.ink400)
                            .padding(.top, 2)
                    }
                }

                VStack(spacing: 10) {
                    if !isSettled {
                        Button {
                            FinHaptics.tap()
                            showSettlement = true
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "arrow.left.arrow.right")
                                    .font(.system(size: 15, weight: .semibold))
                                Text("Settle up")
                                    .font(.system(size: 15, weight: .bold))
                            }
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 50)
                            .background(FinTheme.coral, in: Capsule())
                            .shadow(color: FinTheme.coral.opacity(0.18), radius: 6, x: 0, y: 3)
                        }
                        .buttonStyle(.pressable)
                        .transition(BlurSwap())
                    }

                    HStack(spacing: 10) {
                        secondaryAction("I paid for them", symbol: "arrow.up.right") {
                            showLent = true
                        }
                        secondaryAction("They paid for me", symbol: "arrow.down.left") {
                            showBorrowed = true
                        }
                    }
                }
                .animation(FinMotion.surface, value: isSettled)
            }
            .padding(20)
            .frame(maxWidth: .infinity)
            .listRowInsets(EdgeInsets())
            .listRowBackground(FinTheme.paper)
        }
    }

    private func secondaryAction(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button {
            FinHaptics.tap()
            action()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .semibold))
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .foregroundStyle(FinTheme.ink)
            .frame(maxWidth: .infinity)
            .frame(height: 46)
            .background {
                Capsule().strokeBorder(FinTheme.line, lineWidth: 1.5)
            }
        }
        .buttonStyle(.pressable)
    }

    /// One line of context under the figure: how many entries make it up and
    /// since when.
    private var balanceDetail: String? {
        let count = recentEntries.count
        guard count > 0 else {
            if let settled = lastSettlement {
                let when = settled.date.formatted(.dateTime.day().month(.abbreviated))
                return isSettled ? "Settled \(when)" : "Last payment \(when)"
            }
            return nil
        }
        let entries = count == 1 ? "1 entry" : "\(count) entries"
        if let settled = lastSettlement {
            return "\(entries) since \(settled.date.formatted(.dateTime.day().month(.abbreviated)))"
        }
        if let first = ledger.last {
            return "Since \(first.date.formatted(.dateTime.day().month(.abbreviated)))"
        }
        return entries
    }

    private var balanceCaption: String {
        if person.outstanding > 0.005 { return "\(person.name) owes you" }
        if person.outstanding < -0.005 { return "You owe \(person.name)" }
        return "All settled up"
    }

    private var balanceColor: Color {
        if person.outstanding > 0.005 { return FinTheme.green }
        if person.outstanding < -0.005 { return FinTheme.red }
        return FinTheme.ink400
    }

    // MARK: Ledger rows

    @ViewBuilder
    private func ledgerRow(_ entry: LedgerEntry) -> some View {
        switch entry {
        case .share(let split):
            row(
                symbol: split.transaction?.category?.symbol ?? "cart",
                tint: Color(hex: split.transaction?.category?.colorHex ?? "#8C877B"),
                title: split.transaction?.name ?? "Shared expense",
                date: entry.date,
                breakdown: billBreakdown(split.transaction),
                amount: split.shareAmount,
                sign: "+",
                amountColor: FinTheme.ink
            )
        case .settlement(let transaction) where transaction.type == .income:
            let custom = !TransactionStore.isGeneratedSettlementName(transaction.name, personName: person.name)
            row(
                symbol: transaction.category?.symbol ?? "arrow.down.left",
                tint: transaction.category.map { Color(hex: $0.colorHex) } ?? FinTheme.green,
                title: custom ? transaction.name
                    : (transaction.account == nil ? "Previous debt to \(person.name)" : "\(person.name) paid you"),
                date: entry.date,
                breakdown: custom ? "\(person.name) paid you" : transaction.account.map { "To \($0.name)" },
                amount: transaction.amount,
                sign: "−",
                amountColor: FinTheme.red
            )
        case .settlement(let transaction):
            let custom = !TransactionStore.isGeneratedSettlementName(transaction.name, personName: person.name)
            row(
                symbol: transaction.category?.symbol ?? "arrow.up.right",
                tint: transaction.category.map { Color(hex: $0.colorHex) } ?? FinTheme.coral,
                title: custom ? transaction.name
                    : (transaction.account == nil ? "Previous debt from \(person.name)" : "You paid \(person.name)"),
                date: entry.date,
                breakdown: custom ? "You paid \(person.name)" : transaction.account.map { "From \($0.name)" },
                amount: transaction.amount,
                sign: "+",
                amountColor: FinTheme.ink
            )
        case .borrowed(let transaction):
            row(
                symbol: transaction.category?.symbol ?? "cart",
                tint: Color(hex: transaction.category?.colorHex ?? "#8C877B"),
                title: transaction.name,
                date: entry.date,
                breakdown: "Paid by \(person.name)",
                amount: transaction.amount,
                sign: "−",
                amountColor: FinTheme.red
            )
        }
    }

    /// "Bill ₹4,500 + ₹90 fee" — amount and charges shown separately.
    private func billBreakdown(_ transaction: Transaction?) -> String? {
        guard let transaction else { return nil }
        let ways = (transaction.splits ?? []).count + 1
        var text = "Of \(CurrencyFormatter.string(transaction.amount + transaction.charges))"
        if ways > 2 { text += " · \(ways) ways" }
        return text
    }

    private func row(
        symbol: String, tint: Color, title: String, date: Date,
        breakdown: String?, amount: Double, sign: String, amountColor: Color
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 36, height: 36)
                .background(tint.opacity(0.14), in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(FinTheme.ink)
                    .lineLimit(1)
                Text([date.formatted(.dateTime.day().month(.abbreviated)), breakdown]
                        .compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 12))
                    .foregroundStyle(FinTheme.ink400)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            Spacer(minLength: 12)
            Text("\(sign)\(CurrencyFormatter.string(amount))")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(amountColor)
                .monospacedDigit()
                .lineLimit(1)
                .layoutPriority(1)
        }
        .padding(.vertical, 4)
        .listRowBackground(FinTheme.paper)
        .listRowSeparatorTint(FinTheme.lineSoft)
    }
}
