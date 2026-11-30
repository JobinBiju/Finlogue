//
//  SettlementEditorView.swift
//  Finlogue
//
//  Logs a settlement with a person, in either direction: money they paid you
//  (repayment/loan into an account) or money you paid them (settling what you
//  owe, or lending). Recorded as a settlement transaction, so it moves the
//  account balance but stays out of income/expense stats and insights.
//

import SwiftUI
import SwiftData

struct SettlementEditorView: View {
    let person: Person
    /// The settlement being edited; nil records a new one.
    var settlement: Transaction?
    /// A dedicated entry point for lending or money spent on their behalf.
    var lending = false

    @EnvironmentObject private var store: TransactionStore
    @Environment(\.dismiss) private var dismiss

    @Query(sort: \Account.createdAt) private var accounts: [Account]
    @Query(sort: \Category.sortOrder) private var categories: [Category]

    @State private var direction: SettlementDirection
    @State private var amountText = ""
    @State private var date = Date.now
    @State private var note = ""
    @State private var selectedAccountID: UUID?
    @State private var isPreviousDebt = false
    @State private var name = ""
    @State private var selectedCategoryID: UUID?
    @FocusState private var amountFocused: Bool

    private var defaultName: String {
        TransactionStore.settlementDefaultName(
            direction: direction, account: isPreviousDebt ? nil : accounts.first { $0.id == selectedAccountID },
            personName: person.name
        )
    }

    @AppStorage(AppSettings.lastAccountIDKey) private var lastAccountID = ""

    init(
        person: Person, direction: SettlementDirection = .received, settlement: Transaction? = nil,
        lending: Bool = false
    ) {
        self.person = person
        self.settlement = settlement
        self.lending = lending
        _direction = State(
            initialValue: settlement.map { $0.type == .income ? .received : .paid } ?? (lending ? .paid : direction)
        )
    }

    private var amount: Double? {
        let groupSeparator = Locale.current.groupingSeparator ?? ","
        let decimalSeparator = Locale.current.decimalSeparator ?? "."
        let raw = amountText
            .replacingOccurrences(of: groupSeparator, with: "")
            .replacingOccurrences(of: decimalSeparator, with: ".")
        return Double(raw)
    }

    private var canSave: Bool {
        guard let amount, amount.isFinite, amount > 0 else { return false }
        return isPreviousDebt || accounts.contains { $0.id == selectedAccountID }
    }

    private var title: String {
        if settlement != nil { return "Edit settlement" }
        return lending ? "I paid for them" : "Settle up"
    }

    var body: some View {
        VStack(spacing: 0) {
            Capsule()
                .fill(FinTheme.line)
                .frame(width: 38, height: 5)
                .padding(.top, 10)
                .padding(.bottom, 2)

            HStack {
                Button("Cancel") { dismiss() }
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(FinTheme.ink600)
                Spacer()
                Text(title)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(FinTheme.ink)
                Spacer()
                Button("Save") { save() }
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(canSave ? FinTheme.coral : FinTheme.ink400)
                    .disabled(!canSave)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 16)

            ScrollView {
                VStack(spacing: 24) {
                    if !lending {
                        Picker("Direction", selection: $direction) {
                            Text("\(person.name) paid").tag(SettlementDirection.received)
                            Text("You paid").tag(SettlementDirection.paid)
                        }
                        .pickerStyle(.segmented)
                    }

                    Text(lending ? "Money \(person.name) owes you" : (direction == .received ? "From \(person.name)" : "To \(person.name)"))
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(FinTheme.ink400)

                    HStack(alignment: .center, spacing: 4) {
                        Text(CurrencyFormatter.symbol())
                            .font(.system(size: 32, weight: .medium))
                            .foregroundStyle(FinTheme.ink400)
                        TextField("0", text: $amountText)
                            .keyboardType(.decimalPad)
                            .focused($amountFocused)
                            .font(.system(size: 64, weight: .heavy))
                            .kerning(-0.5)
                            .foregroundStyle(FinTheme.ink)
                            .multilineTextAlignment(.center)
                            .fixedSize()
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                    .onTapGesture { amountFocused = true }

                    if person.outstanding > 0.005 {
                        Text("\(person.name) owes you \(CurrencyFormatter.string(person.outstanding))")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(FinTheme.ink400)
                    } else if person.outstanding < -0.005 {
                        Text("You owe \(person.name) \(CurrencyFormatter.string(abs(person.outstanding)))")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(FinTheme.ink400)
                    }

                    detailsCard

                    if lending {
                        Text("Adds to what \(person.name) owes you. Repayments can be recorded with Settle up. This doesn't count as your spending.")
                            .font(.system(size: 13))
                            .foregroundStyle(FinTheme.ink400)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(FinTheme.canvas)
        .fontDesign(.rounded)
        .onAppear(perform: populate)
    }

    private var detailsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Details")
                .finSectionLabel()
                .padding(.leading, 4)
            VStack(spacing: 0) {
                Toggle(isOn: $isPreviousDebt) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Previous debt")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(FinTheme.ink600)
                        Text("Record an existing balance without changing an account.")
                            .font(.system(size: 12))
                            .foregroundStyle(FinTheme.ink400)
                    }
                }
                .tint(FinTheme.coral)
                .padding(.vertical, 12)
                Divider().overlay(FinTheme.lineSoft)
                if !isPreviousDebt {
                    detailRow(label: direction == .received ? "Into account" : "From account") {
                        Menu {
                            ForEach(accounts.grouped, id: \.group) { entry in
                                Section(entry.group.rawValue) {
                                    ForEach(entry.accounts) { account in
                                        Button(account.name) { selectedAccountID = account.id }
                                    }
                                }
                            }
                        } label: {
                            detailValue(accounts.first { $0.id == selectedAccountID }?.name ?? "Select")
                        }
                    }
                    Divider().overlay(FinTheme.lineSoft)
                    if accounts.isEmpty {
                        Text("Add an account in Settings, or choose Previous debt for an existing balance.")
                            .font(.system(size: 12))
                            .foregroundStyle(FinTheme.ink400)
                            .padding(.vertical, 8)
                    }
                }
                detailRow(label: "Name") {
                    TextField(defaultName, text: $name)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(FinTheme.ink)
                        .multilineTextAlignment(.trailing)
                        .submitLabel(.done)
                }
                Divider().overlay(FinTheme.lineSoft)
                detailRow(label: "Category") {
                    Menu {
                        Button("None") { selectedCategoryID = nil }
                        ForEach(categories) { category in
                            Button {
                                selectedCategoryID = category.id
                            } label: {
                                Label(category.name, systemImage: category.symbol)
                            }
                        }
                    } label: {
                        detailValue(categories.first { $0.id == selectedCategoryID }?.name ?? "None")
                    }
                }
                Divider().overlay(FinTheme.lineSoft)
                detailRow(label: "Date") {
                    ThemedDateField(date: $date, components: [.date, .hourAndMinute])
                }
                Divider().overlay(FinTheme.lineSoft)
                detailRow(label: "Note") {
                    TextField("Optional", text: $note)
                        .font(.system(size: 15))
                        .foregroundStyle(FinTheme.ink)
                        .multilineTextAlignment(.trailing)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .finCard(radius: 16)
        }
    }

    private func detailRow(label: String, @ViewBuilder value: () -> some View) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(FinTheme.ink600)
            Spacer()
            value()
        }
        .padding(.vertical, 12)
    }

    private func detailValue(_ text: String) -> some View {
        HStack(spacing: 6) {
            Text(text)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(FinTheme.ink)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(FinTheme.ink400)
        }
    }

    private func populate() {
        if let settlement {
            amountText = settlement.amount.formatted(.number.precision(.fractionLength(0...2)))
            date = settlement.date
            note = settlement.note ?? ""
            selectedAccountID = settlement.account?.id
            isPreviousDebt = settlement.account == nil
            selectedCategoryID = settlement.category?.id
            if !TransactionStore.isGeneratedSettlementName(settlement.name, personName: person.name) {
                name = settlement.name
            }
            return
        }
        if let uuid = UUID(uuidString: lastAccountID),
           accounts.contains(where: { $0.id == uuid }) {
            selectedAccountID = uuid
        } else {
            selectedAccountID = accounts.first?.id
        }
        // Settle up starts from what's outstanding; the field stays editable
        // for a partial payment. Lending starts empty.
        if !lending, abs(person.outstanding) > 0.005 {
            amountText = AmountInput.string(abs(person.outstanding))
        }
        amountFocused = true
    }

    private func save() {
        guard canSave, let amount else { return }
        let account = isPreviousDebt ? nil : accounts.first { $0.id == selectedAccountID }
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let category = categories.first { $0.id == selectedCategoryID }
        if let settlement {
            store.updateSettlement(
                settlement, direction: direction, amount: amount, date: date,
                account: account, note: trimmedNote.isEmpty ? nil : trimmedNote,
                name: trimmedName.isEmpty ? nil : trimmedName, category: category
            )
        } else {
            store.recordSettlement(
                person: person, direction: direction, amount: amount, date: date,
                account: account, note: trimmedNote.isEmpty ? nil : trimmedNote,
                name: trimmedName.isEmpty ? nil : trimmedName, category: category
            )
        }
        if let account { lastAccountID = account.id.uuidString }
        FinHaptics.success()
        ToastCenter.shared.show(
            settlement != nil ? "Updated" : (isPreviousDebt ? "Debt recorded" : (lending ? "Payment added" : "Settled up")),
            detail: "\(person.name) \(CurrencyFormatter.string(amount))",
            after: .milliseconds(350)
        )
        dismiss()
    }
}
