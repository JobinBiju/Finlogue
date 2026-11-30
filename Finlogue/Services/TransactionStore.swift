//
//  TransactionStore.swift
//  Finlogue
//
//  Single mutation choke point: every write saves the context and pushes a
//  fresh snapshot to the watch.
//

import Foundation
import SwiftData

/// Which way money moved in a person settlement.
enum SettlementDirection: String, Identifiable {
    /// They paid you — a repayment of what they owe, or a loan to you.
    case received
    /// You paid them — settling what you owe, or lending them money.
    case paid

    var id: String { rawValue }
}

@MainActor
final class TransactionStore: ObservableObject {
    /// For App Intents, which run headless with no SwiftUI environment to read
    /// the store from. Backed by `AppModelContainer.shared`, so it works through
    /// the same `mainContext` as the instance the app's views use.
    static let shared = TransactionStore(container: AppModelContainer.shared)

    let container: ModelContainer

    var context: ModelContext { container.mainContext }

    init(container: ModelContainer) {
        self.container = container
        seedDefaultCategoriesIfNeeded()
        backfillCategoryIfMissing(
            name: "Investments", type: .expense,
            symbol: "chart.line.uptrend.xyaxis", colorHex: "#0EA5E9"
        )
        migratePersonTagsToSplitsIfNeeded()
        // Also drained on activation, but `.onChange(of: scenePhase)` never
        // fires on a cold launch — the app is already active by then — so a
        // message shared while the app was closed would sit unseen.
        drainSharedInbox()
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-seedSampleData") {
            seedSampleData()
        }
        if ProcessInfo.processInfo.arguments.contains("-seedSpendingHistory") {
            seedSpendingHistory()
        }
        if ProcessInfo.processInfo.arguments.contains("-previewSpendingAlerts") {
            Task { [context] in await SpendingAlerts.shared.printPreview(context: context) }
        }
        if ProcessInfo.processInfo.arguments.contains("-previewCoachReview") {
            Task { [context] in await SpendingCoach.printPreview(context: context) }
        }
        if ProcessInfo.processInfo.arguments.contains("-runSMSParserChecks") {
            SMSParserChecks.run()
        }
        // Test hook: puts one parsed message in the review inbox so the Home
        // banner and inbox rows can be inspected without a real SMS.
        if ProcessInfo.processInfo.arguments.contains("-seedPendingImport") {
            _ = SMSImportService.ingest(
                text: "Spent Rs.639 On HDFC Bank Card 3429 At Ing*REDBUS INDIA PVT L On 2026-07-30:14:45:58.Not You? To Block+Reissue Call 18002586161/SMS BLOCK CC 3429 to 7308080808",
                sender: "VM-HDFCBK-T",
                store: self
            )
        }
        #endif
    }

    func onAppBecameActive() {
        drainSharedInbox()
        RecurringEngine.processDueRules(store: self)
        PhoneSyncEngine.shared.pushSnapshot()
        // Catches imports saved while the app was in the background, where
        // the debounced check after a save may never have run.
        SpendingAlerts.shared.scheduleCheck(context: context)
    }

    /// Messages shared into the app land in an App Group file because the share
    /// extension has no access to this store. Parsing happens here rather than
    /// in the extension, so anything queued benefits from later parser fixes.
    private func drainSharedInbox() {
        for item in SharedInboxQueue.drain() {
            _ = SMSImportService.ingest(
                text: item.text,
                sender: "",
                store: self,
                now: item.receivedAt
            )
        }
    }

    // MARK: Transactions

    /// A friend's share of a transaction, as passed from the editor.
    typealias SplitShare = (person: Person, amount: Double)

    func addTransaction(
        type: TransactionType,
        name: String,
        amount: Double,
        charges: Double = 0,
        date: Date,
        note: String?,
        account: Account?,
        toAccount: Account? = nil,
        category: Category?,
        splits: [SplitShare] = [],
        splitSettings: SplitSettings = SplitSettings()
    ) {
        let transaction = Transaction(
            type: type, name: name, amount: amount,
            charges: max(0, charges), date: date,
            note: note, account: account,
            toAccount: type == .transfer ? toAccount : nil,
            category: type == .transfer ? nil : category
        )
        transaction.splitSettings = type == .expense ? splitSettings : SplitSettings()
        context.insert(transaction)
        applySplits(splits, to: transaction, type: type)
        persist()
    }

    func updateTransaction(
        _ transaction: Transaction,
        type: TransactionType,
        name: String,
        amount: Double,
        charges: Double = 0,
        date: Date,
        note: String?,
        account: Account?,
        toAccount: Account? = nil,
        category: Category?,
        splits: [SplitShare] = [],
        splitSettings: SplitSettings = SplitSettings()
    ) {
        transaction.type = type
        transaction.name = name
        transaction.amount = amount
        transaction.charges = max(0, charges)
        transaction.date = date
        transaction.note = note
        transaction.account = account
        transaction.toAccount = type == .transfer ? toAccount : nil
        transaction.category = type == .transfer ? nil : category
        transaction.updatedAt = .now
        transaction.splitSettings = type == .expense ? splitSettings : SplitSettings()
        applySplits(splits, to: transaction, type: type)
        persist()
    }

    /// Keep zero amounts for calculated splits so participants survive rounding
    /// on tiny bills and can participate when the total is edited later.
    private func applySplits(_ splits: [SplitShare], to transaction: Transaction, type: TransactionType) {
        for existing in transaction.splits ?? [] {
            context.delete(existing)
        }
        transaction.splits = []
        guard type == .expense else { return }
        for share in splits where share.amount > 0 || (share.amount == 0 && transaction.splitSettings.method != .exact) {
            let split = TransactionSplit(
                transaction: transaction, person: share.person, shareAmount: share.amount
            )
            context.insert(split)
        }
    }

    func delete(_ transaction: Transaction) {
        context.delete(transaction)
        persist()
    }

    /// Logs a settlement with a person: money they paid you (`.received`,
    /// income) or money you paid them (`.paid`, expense). Settlements move the
    /// account balance when one is chosen, but are kept out of income/expense
    /// stats and insights — the underlying spending was already counted.
    /// The name a settlement gets when the user doesn't give it one.
    nonisolated static func settlementDefaultName(
        direction: SettlementDirection, account: Account?, personName: String
    ) -> String {
        "\(account == nil ? "Previous debt" : (direction == .received ? "Repayment" : "Paid")) · \(personName)"
    }

    /// Whether a settlement still carries a generated name (so rows can show
    /// a friendlier line) rather than one the user typed.
    nonisolated static func isGeneratedSettlementName(_ name: String, personName: String) -> Bool {
        ["Previous debt", "Repayment", "Paid"].contains { name == "\($0) · \(personName)" }
    }

    func recordSettlement(
        person: Person,
        direction: SettlementDirection,
        amount: Double,
        date: Date,
        account: Account?,
        note: String?,
        name: String? = nil,
        category: Category? = nil
    ) {
        let transaction = Transaction(
            type: direction == .received ? .income : .expense,
            name: name ?? Self.settlementDefaultName(direction: direction, account: account, personName: person.name),
            amount: amount,
            date: date,
            note: note,
            account: account,
            category: category,
            person: person,
            isSettlement: true
        )
        context.insert(transaction)
        persist()
    }

    /// Edits a settlement in place; the person and settlement flag stay as they
    /// were. Without a name, the generated one follows the direction.
    func updateSettlement(
        _ transaction: Transaction,
        direction: SettlementDirection,
        amount: Double,
        date: Date,
        account: Account?,
        note: String?,
        name: String? = nil,
        category: Category? = nil
    ) {
        let personName = transaction.person?.name ?? ""
        transaction.type = direction == .received ? .income : .expense
        transaction.name = name ?? Self.settlementDefaultName(direction: direction, account: account, personName: personName)
        transaction.amount = amount
        transaction.date = date
        transaction.account = account
        transaction.category = category
        transaction.note = note
        transaction.updatedAt = .now
        persist()
    }

    /// Logs an expense someone else paid on your behalf: it counts toward your
    /// insights and budgets like any spending, touches no account, and adds to
    /// what you owe that person.
    func recordBorrowedExpense(
        person: Person,
        name: String,
        amount: Double,
        category: Category?,
        date: Date,
        note: String?
    ) {
        let transaction = Transaction(
            type: .expense,
            name: name,
            amount: amount,
            date: date,
            note: note,
            account: nil,
            category: category,
            person: person,
            paidByPerson: true
        )
        context.insert(transaction)
        persist()
    }

    /// Edits an expense someone paid on your behalf. It still touches no account.
    func updateBorrowedExpense(
        _ transaction: Transaction,
        name: String,
        amount: Double,
        category: Category?,
        date: Date,
        note: String?
    ) {
        transaction.name = name
        transaction.amount = amount
        transaction.category = category
        transaction.date = date
        transaction.note = note
        transaction.updatedAt = .now
        persist()
    }

    // MARK: Accounts

    /// - Returns: the saved account, so callers can attach related records (such
    ///   as SMS `AccountIdentifier`s) to a newly created one.
    @discardableResult
    func saveAccount(
        _ account: Account?,
        name: String,
        type: AccountType,
        openingBalance: Double,
        creditLimit: Double?,
        statementDay: Int? = nil,
        creditGroup: CreditGroup? = nil
    ) -> Account? {
        let day = type == .creditCard ? statementDay : nil
        let group = type == .creditCard ? creditGroup : nil
        if let account {
            account.name = name
            account.type = type
            account.openingBalance = openingBalance
            account.creditLimit = creditLimit
            account.statementDay = day
            account.creditGroup = group
            account.updatedAt = .now
            persist()
            return account
        }

        let created = Account(
            name: name, type: type,
            openingBalance: openingBalance, creditLimit: creditLimit,
            statementDay: day
        )
        created.creditGroup = group
        context.insert(created)
        persist()
        return created
    }

    func delete(_ account: Account) {
        context.delete(account)
        persist()
    }

    // MARK: Credit groups (shared limits)

    @discardableResult
    func saveCreditGroup(_ group: CreditGroup?, name: String, sharedLimit: Double) -> CreditGroup {
        if let group {
            group.name = name
            group.sharedLimit = sharedLimit
            group.updatedAt = .now
            persist()
            return group
        } else {
            let created = CreditGroup(name: name, sharedLimit: sharedLimit)
            context.insert(created)
            persist()
            return created
        }
    }

    func delete(_ group: CreditGroup) {
        context.delete(group)
        persist()
    }

    // MARK: Categories

    func saveCategory(
        _ category: Category?,
        name: String,
        type: TransactionType,
        symbol: String,
        colorHex: String
    ) {
        if let category {
            category.name = name
            category.type = type
            category.symbol = symbol
            category.colorHex = colorHex
            category.updatedAt = .now
        } else {
            let count = (try? context.fetchCount(FetchDescriptor<Category>())) ?? 0
            context.insert(Category(
                name: name, type: type, symbol: symbol, colorHex: colorHex, sortOrder: count
            ))
        }
        persist()
    }

    func delete(_ category: Category) {
        context.delete(category)
        persist()
    }

    // MARK: People

    /// What to do with a person's avatar photo on save.
    enum PhotoChange {
        case keep
        case set(Data)
        case remove
    }

    @discardableResult
    func savePerson(
        _ person: Person?, name: String, colorHex: String, photo: PhotoChange = .keep
    ) -> Person {
        func apply(_ change: PhotoChange, to person: Person) {
            switch change {
            case .keep: break
            case .set(let data): person.photoData = data
            case .remove: person.photoData = nil
            }
        }
        if let person {
            person.name = name
            person.colorHex = colorHex
            apply(photo, to: person)
            person.updatedAt = .now
            persist()
            return person
        } else {
            let count = (try? context.fetchCount(FetchDescriptor<Person>())) ?? 0
            let created = Person(
                name: name,
                colorHex: colorHex.isEmpty ? Person.color(forIndex: count) : colorHex
            )
            apply(photo, to: created)
            context.insert(created)
            persist()
            return created
        }
    }

    func delete(_ person: Person) {
        context.delete(person)
        persist()
    }

    // MARK: Budgets

    func saveBudget(_ budget: Budget?, categories: [Category], limit: Double) {
        // The legacy single slot mirrors the first category so old watch
        // snapshots and backups keep something sensible.
        if let budget {
            budget.categories = categories
            budget.category = categories.first
            budget.limit = limit
            budget.updatedAt = .now
        } else {
            context.insert(Budget(category: categories.first, categories: categories, limit: limit))
        }
        persist()
    }

    func delete(_ budget: Budget) {
        context.delete(budget)
        persist()
    }

    // MARK: Recurring rules

    func saveRecurringRule(
        _ rule: RecurringRule?,
        name: String,
        amount: Double,
        type: TransactionType,
        account: Account?,
        toAccount: Account? = nil,
        category: Category?,
        frequency: RecurrenceFrequency,
        dayAnchor: Date,
        remainingInstallments: Int?,
        autoPost: Bool,
        splits: [SplitShare] = [],
        splitSettings: SplitSettings = SplitSettings()
    ) {
        let destination = type == .transfer ? toAccount : nil
        let ruleCategory = type == .transfer ? nil : category
        let target: RecurringRule
        if let rule {
            rule.name = name
            rule.amount = amount
            rule.type = type
            rule.account = account
            rule.toAccount = destination
            rule.category = ruleCategory
            rule.frequency = frequency
            rule.dayAnchor = dayAnchor
            rule.remainingInstallments = remainingInstallments
            rule.autoPost = autoPost
            rule.updatedAt = .now
            target = rule
        } else {
            let created = RecurringRule(
                name: name, amount: amount, type: type, account: account,
                toAccount: destination, category: ruleCategory,
                frequency: frequency, dayAnchor: dayAnchor,
                remainingInstallments: remainingInstallments, autoPost: autoPost
            )
            context.insert(created)
            target = created
        }
        target.splitSettings = type == .expense ? splitSettings : SplitSettings()
        applyRuleSplits(splits, to: target, type: type)
        persist()
    }

    /// Replaces a rule's split templates. Only expenses can be split.
    private func applyRuleSplits(_ splits: [SplitShare], to rule: RecurringRule, type: TransactionType) {
        for existing in rule.splits ?? [] {
            context.delete(existing)
        }
        rule.splits = []
        guard type == .expense else { return }
        for share in splits where share.amount > 0 || (share.amount == 0 && rule.splitSettings.method != .exact) {
            context.insert(RecurringSplit(
                rule: rule, person: share.person, shareAmount: share.amount
            ))
        }
    }

    func delete(_ rule: RecurringRule) {
        context.delete(rule)
        persist()
    }

    /// Posts one due occurrence of a rule as a real transaction.
    func postOccurrence(of rule: RecurringRule, on dueDate: Date) {
        let transaction = Transaction(
            type: rule.type,
            name: rule.name,
            amount: rule.amount,
            date: dueDate,
            note: "Auto: \(rule.frequency.label.lowercased()) mandate",
            account: rule.account,
            toAccount: rule.toAccount,
            category: rule.category
        )
        context.insert(transaction)
        transaction.splitSettings = rule.splitSettings
        // Copy the rule's split templates onto this occurrence as real splits.
        for template in rule.splits ?? [] {
            guard let person = template.person else { continue }
            context.insert(TransactionSplit(
                transaction: transaction, person: person, shareAmount: template.shareAmount
            ))
        }
        rule.lastPostedDate = dueDate
        if let remaining = rule.remainingInstallments {
            rule.remainingInstallments = remaining - 1
            if remaining - 1 <= 0 {
                rule.isActive = false
            }
        }
        rule.updatedAt = .now
        persist()
    }

    // MARK: Shared

    func persist() {
        do {
            try context.save()
        } catch {
            print("TransactionStore.persist failed: \(error)")
        }
        PhoneSyncEngine.shared.pushSnapshot()
        SpendingAlerts.shared.scheduleCheck(context: context)
    }

    private func seedDefaultCategoriesIfNeeded() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: AppSettings.didSeedCategoriesKey) else { return }
        let existing = (try? context.fetchCount(FetchDescriptor<Category>())) ?? 0
        guard existing == 0 else {
            defaults.set(true, forKey: AppSettings.didSeedCategoriesKey)
            return
        }
        let seeds: [(String, TransactionType, String, String)] = [
            ("Food & Dining", .expense, "fork.knife", "#F97316"),
            ("Groceries", .expense, "cart", "#22C55E"),
            ("Transport", .expense, "car", "#3B82F6"),
            ("Shopping", .expense, "bag", "#EC4899"),
            ("Bills & Utilities", .expense, "bolt", "#EAB308"),
            ("Entertainment", .expense, "film", "#8B5CF6"),
            ("Health", .expense, "cross.case", "#EF4444"),
            ("Rent", .expense, "house", "#14B8A6"),
            ("EMI & Loans", .expense, "indianrupeesign.circle", "#64748B"),
            ("Investments", .expense, "chart.line.uptrend.xyaxis", "#0EA5E9"),
            ("Salary", .income, "briefcase", "#22C55E"),
            ("Refunds", .income, "arrow.uturn.backward.circle", "#3B82F6"),
            ("Other Income", .income, "plus.circle", "#8B5CF6"),
        ]
        for (index, seed) in seeds.enumerated() {
            context.insert(Category(
                name: seed.0, type: seed.1, symbol: seed.2, colorHex: seed.3, sortOrder: index
            ))
        }
        try? context.save()
        defaults.set(true, forKey: AppSettings.didSeedCategoriesKey)
    }

    /// Converts existing single-person expense tags into the new split model:
    /// a person-tagged expense becomes one split for the full outlay (your share
    /// zero), preserving its exclusion from insights and turning it into a
    /// visible receivable. The `person` field is then reused only for
    /// settlements. Runs once per install.
    private func migratePersonTagsToSplitsIfNeeded() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: AppSettings.didMigratePersonToSplitsKey) else { return }
        let tagged = (try? context.fetch(FetchDescriptor<Transaction>(
            predicate: #Predicate { $0.person != nil && $0.isSettlement == false && $0.paidByPerson == false }
        ))) ?? []
        for transaction in tagged {
            guard let person = transaction.person, !(transaction.isSplit) else {
                transaction.person = nil
                continue
            }
            let split = TransactionSplit(
                transaction: transaction, person: person,
                shareAmount: transaction.splitTotal
            )
            context.insert(split)
            transaction.person = nil
        }
        try? context.save()
        defaults.set(true, forKey: AppSettings.didMigratePersonToSplitsKey)
    }

    /// Inserts a default category on installs that were seeded before it existed.
    private func backfillCategoryIfMissing(
        name: String, type: TransactionType, symbol: String, colorHex: String
    ) {
        let existing = (try? context.fetch(FetchDescriptor<Category>(
            predicate: #Predicate { $0.name == name }
        ))) ?? []
        guard existing.isEmpty else { return }
        let count = (try? context.fetchCount(FetchDescriptor<Category>())) ?? 0
        context.insert(Category(
            name: name, type: type, symbol: symbol, colorHex: colorHex, sortOrder: count
        ))
        try? context.save()
    }

    #if DEBUG
    /// Test fixture: `-seedSampleData` launch argument fills the store with
    /// two months of realistic data. Runs once per install.
    private func seedSampleData() {
        let existing = (try? context.fetchCount(FetchDescriptor<Transaction>())) ?? 0
        guard existing == 0 else { return }
        let categories = (try? context.fetch(FetchDescriptor<Category>())) ?? []
        func category(_ name: String) -> Category? {
            categories.first { $0.name == name }
        }

        // Two Axis cards sharing one ₹2,00,000 limit.
        let axisGroup = CreditGroup(name: "Axis", sharedLimit: 200_000)
        context.insert(axisGroup)

        let bank = Account(name: "HDFC Savings", type: .bank, openingBalance: 50_000)
        let card = Account(name: "Flipkart Axis", type: .creditCard, statementDay: 10)
        card.creditGroup = axisGroup
        let axisAce = Account(name: "Axis Ace", type: .creditCard, statementDay: 18)
        axisAce.creditGroup = axisGroup
        let federal = Account(name: "Federal Bank", type: .bank, openingBalance: 15_000)
        let cash = Account(name: "Wallet", type: .cash, openingBalance: 2_000)
        [bank, card, axisAce, federal, cash].forEach { context.insert($0) }

        let calendar = Calendar.current
        func daysAgo(_ days: Int) -> Date {
            calendar.date(byAdding: .day, value: -days, to: .now) ?? .now
        }

        // Salary and rent land at the start of this month and the last, so
        // "this month" always has income whatever day the seed runs.
        let intoMonth = calendar.component(.day, from: .now) - 1
        let samples: [(TransactionType, String, Double, Int, String?, Account)] = [
            (.income, "Salary", 85_000, intoMonth + 30, "Salary", bank),
            (.income, "Salary", 85_000, intoMonth, "Salary", bank),
            (.expense, "Rent", 22_000, intoMonth + 29, "Rent", bank),
            (.expense, "Rent", 22_000, max(intoMonth - 1, 0), "Rent", bank),
            (.expense, "Swiggy dinner", 460, 36, "Food & Dining", card),
            (.expense, "BigBasket", 2_350, 32, "Groceries", card),
            (.expense, "Uber to office", 240, 28, "Transport", cash),
            (.expense, "Electricity bill", 1_850, 25, "Bills & Utilities", bank),
            (.expense, "Movie night", 800, 20, "Entertainment", card),
            (.expense, "Myntra order", 3_200, 16, "Shopping", card),
            (.expense, "Pharmacy", 540, 11, "Health", cash),
            (.expense, "Swiggy lunch", 320, 8, "Food & Dining", card),
            (.expense, "Groceries", 1_780, 6, "Groceries", card),
            (.expense, "Petrol", 2_000, 4, "Transport", card),
            (.expense, "Coffee", 180, 2, "Food & Dining", cash),
            (.expense, "Zepto order", 640, 1, "Groceries", card),
        ]
        for sample in samples {
            context.insert(Transaction(
                type: sample.0, name: sample.1, amount: sample.2,
                date: daysAgo(sample.3),
                account: sample.5,
                category: sample.4.flatMap(category)
            ))
        }
        // People and a split bill: I paid ₹4,500 (+₹90 fee) for a group dinner;
        // Rahul and Priya each owe ₹1,530, leaving my share ₹1,530. Rahul has
        // partially paid back. Plus a plain credit-card surcharge example.
        let rahul = Person(name: "Rahul", colorHex: Person.color(forIndex: 0))
        let priya = Person(name: "Priya", colorHex: Person.color(forIndex: 3))
        [rahul, priya].forEach { context.insert($0) }

        let dinner = Transaction(
            type: .expense, name: "Group dinner", amount: 4_500, charges: 90,
            date: daysAgo(9), account: card, category: category("Food & Dining")
        )
        context.insert(dinner)
        context.insert(TransactionSplit(transaction: dinner, person: rahul, shareAmount: 1_530))
        context.insert(TransactionSplit(transaction: dinner, person: priya, shareAmount: 1_530))

        context.insert(Transaction(
            type: .expense, name: "Flight fee", amount: 3_200, charges: 250,
            date: daysAgo(5), account: card, category: category("Transport")
        ))
        // Spends on the second Axis card (shares the group limit with the first).
        context.insert(Transaction(
            type: .expense, name: "Amazon order", amount: 5_400,
            date: daysAgo(7), account: axisAce, category: category("Shopping")
        ))
        context.insert(Transaction(
            type: .expense, name: "Fuel", amount: 3_000,
            date: daysAgo(3), account: axisAce, category: category("Transport")
        ))
        context.insert(Transaction(
            type: .income, name: "Repayment · Rahul", amount: 1_000,
            date: daysAgo(2), account: bank, person: rahul, isSettlement: true
        ))

        // Transfers: card bill payment and a savings sweep between banks.
        context.insert(Transaction(
            type: .transfer, name: "Card bill payment", amount: 8_000,
            date: daysAgo(3), account: bank, toAccount: card
        ))
        context.insert(Transaction(
            type: .transfer, name: "Savings sweep", amount: 20_000,
            date: daysAgo(13), account: bank, toAccount: federal
        ))

        context.insert(Budget(category: category("Food & Dining"), limit: 3_000))
        context.insert(Budget(category: category("Groceries"), limit: 4_000))
        context.insert(Budget(category: category("Shopping"), limit: 2_500))

        context.insert(RecurringRule(
            name: "Netflix", amount: 649, category: category("Entertainment"),
            frequency: .monthly, dayAnchor: daysAgo(-3), autoPost: true
        ))
        context.insert(RecurringRule(
            name: "Car EMI", amount: 12_500, account: bank, category: category("EMI & Loans"),
            frequency: .monthly, dayAnchor: daysAgo(-5),
            remainingInstallments: 18, autoPost: false
        ))
        try? context.save()
    }

    /// Test fixture: `-seedSpendingHistory` fills an empty store with four
    /// steady months plus a fortnight where food delivery has taken off, so
    /// the spending coach has a "usual" to compare against — by calendar month
    /// and by the card's statement cycle (18th).
    private func seedSpendingHistory() {
        let existing = (try? context.fetchCount(FetchDescriptor<Transaction>())) ?? 0
        guard existing == 0 else { return }
        let categories = (try? context.fetch(FetchDescriptor<Category>())) ?? []
        func category(_ name: String) -> Category? {
            categories.first { $0.name == name }
        }
        let bank = Account(name: "HDFC Savings", type: .bank, openingBalance: 60_000)
        let card = Account(name: "HDFC Card", type: .creditCard, statementDay: 18)
        let cash = Account(name: "Wallet", type: .cash, openingBalance: 3_000)
        [bank, card, cash].forEach { context.insert($0) }

        let calendar = Calendar.current
        let now = Date.now
        // The fortnight the spike covers; older food and shopping stays modest.
        let spikeStart = calendar.date(byAdding: .day, value: -13, to: calendar.startOfDay(for: now)) ?? now
        func insert(_ type: TransactionType, _ name: String, _ amount: Double, _ date: Date,
                    _ categoryName: String, _ account: Account) {
            context.insert(Transaction(
                type: type, name: name, amount: amount, date: date,
                account: account, category: category(categoryName)
            ))
        }
        func add(
            _ type: TransactionType, _ name: String, _ amount: Double,
            monthOffset: Int, day: Int, _ categoryName: String, _ account: Account,
            beforeSpike: Bool = false
        ) {
            guard let month = calendar.date(byAdding: .month, value: monthOffset, to: now),
                  let start = calendar.dateInterval(of: .month, for: month)?.start,
                  let days = calendar.range(of: .day, in: .month, for: month)?.count,
                  let date = calendar.date(
                    byAdding: DateComponents(day: min(day, days) - 1, hour: 13), to: start
                  ),
                  date <= now, !beforeSpike || date < spikeStart
            else { return }
            insert(type, name, amount, date, categoryName, account)
        }

        // A steady routine every month.
        for offset in -4...0 {
            let wobble = Double(offset + 5) * 40
            add(.income, "Salary", 85_000, monthOffset: offset, day: 1, "Salary", bank)
            add(.expense, "Rent", 22_000, monthOffset: offset, day: 3, "Rent", bank)
            add(.expense, "SIP · Nifty 50", 10_000, monthOffset: offset, day: 5, "Investments", bank)
            add(.expense, "Electricity bill", 1_700 + wobble, monthOffset: offset, day: 12, "Bills & Utilities", bank)
            add(.expense, "Jio recharge", 599, monthOffset: offset, day: 15, "Bills & Utilities", card)
            for (index, day) in [4, 11, 18, 25].enumerated() {
                add(.expense, index.isMultiple(of: 2) ? "BigBasket" : "Zepto",
                    1_350 + wobble + Double(index * 90), monthOffset: offset, day: day, "Groceries", card)
            }
            for (index, day) in [2, 6, 9, 13, 17, 21, 24, 28].enumerated() {
                add(.expense, "Uber", 210 + Double(index * 15), monthOffset: offset, day: day, "Transport", cash)
            }
            add(.expense, "Petrol", 2_000, monthOffset: offset, day: 16, "Transport", card)
            add(.expense, "PVR Cinemas", 780, monthOffset: offset, day: 20, "Entertainment", card)

            // Modest eating out and regular shopping, up to the spike.
            for (index, day) in [7, 14, 19, 26].enumerated() {
                add(.expense, index.isMultiple(of: 2) ? "Swiggy" : "Zomato",
                    420 + wobble + Double(index * 30), monthOffset: offset, day: day,
                    "Food & Dining", card, beforeSpike: true)
            }
            add(.expense, "Dinner out", 1_400, monthOffset: offset, day: 22, "Food & Dining", card, beforeSpike: true)
            add(.expense, "Myntra order", 2_600 + wobble, monthOffset: offset, day: 10, "Shopping", card, beforeSpike: true)
            add(.expense, "Amazon order", 1_900, monthOffset: offset, day: 23, "Shopping", card, beforeSpike: true)
        }

        // The last fortnight: delivery most days, lots of coffees, little shopping.
        for daysAgo in 0...13 {
            guard let day = calendar.date(byAdding: .day, value: -daysAgo, to: calendar.startOfDay(for: now)),
                  let lunch = calendar.date(byAdding: .hour, value: 13, to: day),
                  let morning = calendar.date(byAdding: .hour, value: 9, to: day)
            else { continue }
            if daysAgo % 4 != 3 {
                insert(.expense, "Swiggy", 380 + Double((daysAgo % 4) * 70), min(lunch, now), "Food & Dining", card)
            }
            if daysAgo.isMultiple(of: 2) {
                insert(.expense, "Third Wave Coffee", 240, min(morning, now), "Food & Dining", cash)
            }
        }
        if let dinner = calendar.date(byAdding: .day, value: -6, to: now) {
            insert(.expense, "Dinner out", 2_300, dinner, "Food & Dining", card)
        }
        if let order = calendar.date(byAdding: .day, value: -5, to: now) {
            insert(.expense, "Amazon order", 900, order, "Shopping", card)
        }

        context.insert(Budget(category: category("Food & Dining"), limit: 6_000))
        context.insert(Budget(category: category("Groceries"), limit: 7_000))
        try? context.save()
    }
    #endif
}
