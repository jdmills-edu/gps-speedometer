import Foundation
import StoreKit

/// Pro access: a one-time $2.99 unlock, with a free 7-day trial before it.
///
/// Apple's approved pattern for trials of non-subscription apps (App Review Guideline 3.1.1):
/// a $0 non-consumable named "7-Day Trial" alongside the paid unlock. The trial's start
/// date is the App Store's purchase date for that item, so it follows the Apple ID and
/// can't be reset by reinstalling. Nothing is ever charged automatically.
@MainActor
final class Store: ObservableObject {
    // These IDs must match the in-app purchases you create in App Store Connect
    // (and Lancetta.storekit, used for testing in Xcode).
    static let proID = "lancetta.pro"
    static let trialID = "lancetta.trial.7day"

    enum Access: Equatable {
        case loading
        case trialAvailable          // never started a trial
        case trial(endsAt: Date)     // trial running
        case trialEnded              // trial used up, not purchased
        case pro                     // purchased
    }

    /// The store switch: the LANCETTA_STORE_ENABLED build setting (Info.plist key
    /// LancettaStoreEnabled). NO unlocks every Pro feature and never shows the store, for
    /// testing before the in-app purchases exist in App Store Connect. Set it to YES (in
    /// both Debug and Release) to test the trial and $2.99 purchase, and for release.
    static let storeEnabled: Bool = {
        let v = Bundle.main.object(forInfoDictionaryKey: "LancettaStoreEnabled") as? String
        return ["YES", "1", "TRUE"].contains(v?.uppercased() ?? "YES")
    }()

    @Published private(set) var access: Access = Store.storeEnabled ? .loading : .pro
    @Published private(set) var proProduct: Product?
    @Published private(set) var trialProduct: Product?
    @Published private(set) var busy = false
    @Published var errorMessage: String?

    /// True while Pro features should work: purchased, or inside the trial.
    var hasPro: Bool {
        switch access {
        case .pro: return true
        case .trial(let end): return end > Date()
        default: return false
        }
    }

    var priceText: String { proProduct?.displayPrice ?? "$2.99" }

    /// 7 days. In Debug builds you can shorten it for testing with the launch argument
    /// `-trialSeconds 120` (Edit Scheme › Run › Arguments).
    static var trialLength: TimeInterval {
        #if DEBUG
        let override = UserDefaults.standard.double(forKey: "trialSeconds")
        if override > 0 { return override }
        #endif
        return 7 * 24 * 60 * 60
    }

    #if DEBUG
    /// Debug builds: force a state with SPEEDO_ACCESS=available|trial|ended|pro
    /// (SIMCTL_CHILD_SPEEDO_ACCESS=… with simctl launch). The simulator demo drive
    /// (SPEEDO_DEMO) gets Pro unless told otherwise, so the island still shows.
    static var debugAccess: Access? {
        let env = ProcessInfo.processInfo.environment
        switch env["SPEEDO_ACCESS"] {
        case "available": return .trialAvailable
        case "trial": return .trial(endsAt: Date().addingTimeInterval(5 * 86_400 - 60))
        case "ended": return .trialEnded
        case "pro": return .pro
        default: return env["SPEEDO_DEMO"] != nil ? .pro : nil
        }
    }
    #endif

    private var updates: Task<Void, Never>?
    private var expiryTimer: Timer?

    init() {
        updates = Task { [weak self] in
            for await result in Transaction.updates {
                if case .verified(let t) = result { await t.finish() }
                await self?.refresh()
            }
        }
        Task {
            if Store.storeEnabled { await loadProducts() }
            await refresh()
        }
    }

    func loadProducts() async {
        do {
            let products = try await Product.products(for: [Store.proID, Store.trialID])
            proProduct = products.first { $0.id == Store.proID }
            trialProduct = products.first { $0.id == Store.trialID }
        } catch {
            errorMessage = "Couldn't reach the App Store. Check your connection."
        }
    }

    /// Recomputes access from the App Store's record of this Apple ID's purchases.
    func refresh() async {
        var pro = false
        var trialStart: Date?
        for await result in Transaction.currentEntitlements {
            guard case .verified(let t) = result, t.revocationDate == nil else { continue }
            if t.productID == Store.proID { pro = true }
            if t.productID == Store.trialID { trialStart = t.purchaseDate }
        }
        if pro {
            access = .pro
        } else if let start = trialStart {
            let end = start.addingTimeInterval(Store.trialLength)
            access = end > Date() ? .trial(endsAt: end) : .trialEnded
        } else {
            access = .trialAvailable
        }
        if !Store.storeEnabled { access = .pro }
        #if DEBUG
        if let forced = Store.debugAccess { access = forced }
        #endif
        scheduleExpiryCheck()
    }

    func startTrial() async { await buy(trialProduct) }
    func buyPro() async { await buy(proProduct) }

    func restore() async {
        busy = true
        defer { busy = false }
        do {
            try await AppStore.sync()
            await refresh()
        } catch {
            errorMessage = "Restore didn't complete. Try again in a moment."
        }
    }

    private func buy(_ product: Product?) async {
        guard let product else {
            errorMessage = "The App Store isn't available right now. Try again in a moment."
            return
        }
        busy = true
        defer { busy = false }
        do {
            switch try await product.purchase() {
            case .success(.verified(let t)):
                await t.finish()
                await refresh()
            case .success(.unverified):
                errorMessage = "The App Store couldn't verify that purchase."
            case .pending:
                errorMessage = "Purchase pending approval. Pro unlocks once it's approved."
            case .userCancelled:
                break
            @unknown default:
                break
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Flip to "trial ended" at the exact moment it ends, even mid-session.
    private func scheduleExpiryCheck() {
        expiryTimer?.invalidate()
        guard case .trial(let end) = access else { return }
        expiryTimer = Timer.scheduledTimer(withTimeInterval: max(1, end.timeIntervalSinceNow), repeats: false) { [weak self] _ in
            Task { await self?.refresh() }
        }
    }
}
