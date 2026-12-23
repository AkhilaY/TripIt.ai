import Foundation
import Observation
import StoreKit
import SwiftUI  // PurchaseAction (the purchase action SwiftUI gives a view) lives in StoreKit's SwiftUI part

/// Plus, bought in the App Store (StoreKit 2). Each purchase carries the account's token, and its signed transaction
/// goes to the server, which checks Apple's signature before turning Plus on. Renewals and refunds reach the server
/// from Apple directly; the app also passes on any transaction it hears about, in case one was missed.
@MainActor
@Observable
final class Purchases {
    static let shared = Purchases()

    var products: [Product] = []
    var busy = false
    var loadFailed = false
    /// TestFlight only: how the last attempt ended, shown on the upgrade screen. App Review also runs in the test
    /// store, so take this off the screen before submitting.
    var lastAttempt: String?

    private var listener: Task<Void, Never>?

    /// Loads the products and starts listening for transactions (renewals, purchases approved later, refunds).
    func start(store: Store) {
        guard listener == nil else { return }
        listener = Task {
            for await update in StoreKit.Transaction.updates {
                await self.deliver(update, store: store)
            }
        }
        Task { await loadProducts() }
    }

    func loadProducts() async {
        let ids = Purchases.productIDs
        do {
            let found = try await Product.products(for: ids)
            products = found.sorted { ($0.subscription?.subscriptionPeriod.unit == .year ? 1 : 0) < ($1.subscription?.subscriptionPeriod.unit == .year ? 1 : 0) }
            loadFailed = found.isEmpty
            if found.count < ids.count { Self.report("products loaded: \(found.map(\.id)) of \(ids)") }
        } catch {
            loadFailed = true
            Self.report("products failed to load: \(String(describing: error))")
        }
    }

    static let productIDs = ["plus.monthly", "plus.yearly"]

    enum Outcome { case purchased, pending, cancelled }

    /// Buys Plus. The server confirms it before this returns `.purchased`. `action` is SwiftUI's purchase action,
    /// which shows Apple's sheet over the screen you're on; without it the product buys directly.
    func buy(_ product: Product, store: Store, action: PurchaseAction? = nil) async throws -> Outcome {
        busy = true
        lastAttempt = nil
        defer { busy = false }
        let started = Date()
        var options: Set<Product.PurchaseOption> = []
        if let token = store.plan?.accountToken, let uuid = UUID(uuidString: token) {
            options.insert(.appAccountToken(uuid))
        }
        let result: Product.PurchaseResult
        do {
            if let action {
                result = try await action(product, options: options)
            } else {
                result = try await product.purchase(options: options)
            }
        } catch {
            await note("failed: \(String(describing: error))", product, since: started)
            throw error
        }
        switch result {
        case .success(let verification):
            do {
                try await send(verification, store: store)
            } catch {
                Self.report("server didn't confirm: \(error.localizedDescription)")
                throw error
            }
            return .purchased
        case .pending:
            Self.report("pending")
            return .pending  // e.g. Ask to Buy: arrives later through StoreKit.Transaction.updates
        case .userCancelled:
            // Sometimes the sheet reports a cancel although the purchase went through: check before giving up.
            if let latest = await StoreKit.Transaction.latest(for: product.id), case .verified(let tx) = latest, tx.revocationDate == nil,
               (tx.expirationDate ?? .distantFuture) > Date() {
                Self.report("cancelled, but an entitlement was found; confirming it")
                try await send(latest, store: store)
                return .purchased
            }
            await note("cancelled by the App Store", product, since: started)
            return .cancelled
        @unknown default:
            Self.report("unknown purchase result")
            return .cancelled
        }
    }

    /// Records an attempt that ended without a purchase, with what tells the causes apart: how long Apple's sheet was
    /// up, the iOS version, the store country and whether this is Apple's test store.
    private func note(_ outcome: String, _ product: Product, since started: Date) async {
        let country = await Storefront.current?.countryCode ?? "no store"
        var place = "store unknown"
        if case .verified(let app)? = try? await AppTransaction.shared { place = app.environment.rawValue }
        let system = ProcessInfo.processInfo.operatingSystemVersion
        let text = "\(outcome.prefix(140)) after \(Int(Date().timeIntervalSince(started)))s (\(product.id), "
            + "iOS \(system.majorVersion).\(system.minorVersion).\(system.patchVersion), \(country), \(place), "
            + "payments \(AppStore.canMakePayments ? "allowed" : "not allowed"))"
        Self.report(text)
        if Self.isSandbox { lastAttempt = text }
    }

    /// Passes what happened during a purchase to error reporting (no personal details), so a purchase that stops
    /// can be traced.
    static func report(_ message: String) {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        Task { try? await API.shared.call("POST", "/v1/client-errors", ["source": "ios", "message": "Plus purchase: " + message, "version": version]) }
    }

    /// Restore Purchases: asks the App Store for this Apple ID's subscriptions and passes the current one on.
    /// Returns whether Plus is on afterwards.
    func restore(store: Store) async throws -> Bool {
        busy = true
        defer { busy = false }
        try await AppStore.sync()
        for await entitlement in StoreKit.Transaction.currentEntitlements {
            try await send(entitlement, store: store)
        }
        await store.loadPlan()
        return store.plan?.isPlus == true
    }

    /// On launch: passes on the current subscription quietly, so the server stays in step if a notification
    /// from Apple went astray.
    func refresh(store: Store) async {
        for await entitlement in StoreKit.Transaction.currentEntitlements {
            try? await send(entitlement, store: store)
        }
    }

    /// TestFlight and development builds buy in Apple's sandbox.
    static var isSandbox: Bool { Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt" }

    private func deliver(_ result: VerificationResult<StoreKit.Transaction>, store: Store) async {
        try? await send(result, store: store)
    }

    private func send(_ result: VerificationResult<StoreKit.Transaction>, store: Store) async throws {
        guard case .verified(let transaction) = result, Purchases.productIDs.contains(transaction.productID) else {
            throw PurchaseError.unverified
        }
        let plan: PlanInfo = try await API.shared.post("/v1/me/plan/appstore", ["signed_transaction": result.jwsRepresentation])
        store.plan = plan
        await transaction.finish()
        if plan.isPlus { await store.loadPlan() }  // saves a post kept while out of free saves
    }
}

enum PurchaseError: LocalizedError {
    case unverified
    var errorDescription: String? { "The App Store couldn't confirm this purchase. Try again in a moment." }
}

extension Product {
    /// "$4.99 a month", "$34.99 a year".
    var priceLine: String {
        guard let period = subscription?.subscriptionPeriod else { return displayPrice }
        let unit: String
        switch period.unit {
        case .day: unit = "day"
        case .week: unit = "week"
        case .month: unit = "month"
        case .year: unit = "year"
        @unknown default: unit = "period"
        }
        return period.value == 1 ? "\(displayPrice) a \(unit)" : "\(displayPrice) every \(period.value) \(unit)s"
    }

    var isYearly: Bool { subscription?.subscriptionPeriod.unit == .year }

    /// For the yearly plan: what it works out to each month ("$2.92 a month").
    var monthlyEquivalent: String? {
        guard isYearly else { return nil }
        return (price / 12).formatted(priceFormatStyle) + " a month"
    }

    var trialLine: String? {
        guard let offer = subscription?.introductoryOffer, offer.paymentMode == .freeTrial else { return nil }
        let p = offer.period
        let unit = p.unit == .day ? "day" : p.unit == .week ? "week" : p.unit == .month ? "month" : "year"
        return "\(p.value)-\(unit) free trial"
    }
}
