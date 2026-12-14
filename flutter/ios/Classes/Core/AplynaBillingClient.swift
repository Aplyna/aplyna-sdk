import Foundation
import CryptoKit
import Security
import StoreKit

public enum AplynaBillingEnvironment: String, Codable, Sendable { case sandbox, production }
public struct AplynaEntitlement: Codable, Sendable {
    public let identifier: String
    public let active: Bool
    public let productId: String
    public let expiresAt: String?
}
public struct AplynaSubscription: Codable, Sendable {
    public let provider: String
    public let productId: String
    public let originalTransactionId: String
    public let active: Bool
    public let status: String
    public let expiresAt: String?
    public let autoRenew: Bool?
    public let billingRetry: Bool?
    public let gracePeriodExpiresAt: String?
    public let isTrial: Bool?
}
public struct AplynaCustomerInfo: Codable, Sendable {
    public let customerId: String
    public let environment: String
    public let entitlements: [AplynaEntitlement]
    public let checkedAt: String
    public let subscriptions: [AplynaSubscription]?
    public func hasAccess(to identifier: String) -> Bool {
        entitlements.contains { entitlement in
            guard entitlement.identifier == identifier && entitlement.active else { return false }
            guard let expiry = entitlement.expiresAt else { return true }
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return (formatter.date(from: expiry) ?? ISO8601DateFormatter().date(from: expiry) ?? .distantPast) > Date()
        }
    }
}
public enum AplynaBillingError: Error, LocalizedError, Sendable {
    case insecureTransport, invalidResponse, invalidIdentity, keychain(Int32), unverifiedPurchase, pending, cancelled, unmappedProduct
    case environmentMismatch, customerConflict, busy, unsupportedPlatform
    /// Transport failure before any server answer. `offline` is true when the device has no connection.
    case network(code: Int, offline: Bool)
    case server(Int, String)
    public var code: String {
        switch self {
        case .pending: return "APLYNA_BILLING_PENDING"
        case .cancelled: return "APLYNA_BILLING_CANCELLED"
        case .environmentMismatch: return "APLYNA_BILLING_ENVIRONMENT"
        case .customerConflict: return "APLYNA_BILLING_CUSTOMER_CONFLICT"
        case .unmappedProduct: return "APLYNA_BILLING_UNMAPPED_PRODUCT"
        case .unverifiedPurchase: return "APLYNA_BILLING_UNVERIFIED"
        case .busy: return "APLYNA_BILLING_BUSY"
        case .unsupportedPlatform: return "APLYNA_BILLING_UNSUPPORTED"
        case .network(_, let offline): return offline ? "APLYNA_BILLING_OFFLINE" : "APLYNA_BILLING_NETWORK"
        case .server(let status, _): return "APLYNA_BILLING_HTTP_\(status)"
        default: return "APLYNA_BILLING_ERROR"
        }
    }
    public var errorDescription: String? {
        switch self {
        case .pending: return "The purchase is pending approval or payment."
        case .cancelled: return "The purchase was cancelled."
        case .environmentMismatch: return "This billing client requires the matching verified App Store environment. Sandbox tests cannot use production purchases."
        case .customerConflict: return "This purchase belongs to another customer. Restore the original identity; no transfer was performed."
        case .unmappedProduct: return "This product has no Aplyna entitlement mapping."
        case .unverifiedPurchase: return "The App Store signature could not be verified."
        case .insecureTransport: return "Billing requires a secure gateway URL."
        case .busy: return "Another purchase is already in progress."
        case .unsupportedPlatform: return "This billing action is available only on iOS."
        case .network(_, let offline): return offline ? "The device is offline. Check the connection and try again." : "The billing service could not be reached. Try again."
        case .server(_, let message): return message
        default: return "The billing operation could not complete."
        }
    }
}
struct BillingIdentity: Codable, Sendable {
    let id: UUID
    let customerToken: String
    let appAccountToken: UUID
}
struct BillingProducts: Decodable {
    struct Entry: Decodable { let identifier: String; let provider: String; let type: String; let entitlements: [String] }
    let products: [Entry]
}
/// Offerings configured in the Aplyna product catalog, before store products are attached.
public struct AplynaOfferingsCatalog: Decodable, Sendable {
    public struct Item: Decodable, Sendable { public let identifier: String; public let store: String; public let duration: String?; public let entitlements: [String] }
    public struct Package: Decodable, Sendable { public let identifier: String; public let description: String?; public let products: [Item] }
    public struct Offering: Decodable, Sendable { public let identifier: String; public let description: String?; public let packages: [Package] }
    public let current: String?
    public let offerings: [Offering]
}
/// The server's product mapping, reused for a few minutes so checkout opens
/// without a network read. The server still verifies every purchase itself.
struct BillingMappingCache {
    static let lifetime: TimeInterval = 300
    private var stored: (entries: [BillingProducts.Entry], at: Date)?
    /// The stored mapping while it is recent enough, otherwise nil.
    func entries(now: Date = Date()) -> [BillingProducts.Entry]? {
        guard let stored, now >= stored.at, now.timeIntervalSince(stored.at) < Self.lifetime else { return nil }
        return stored.entries
    }
    mutating func store(_ entries: [BillingProducts.Entry], now: Date = Date()) { stored = (entries, now) }
}
/// Preserve the Keychain identity; cross-device login/migration is separate.
public actor AplynaBillingClient {
    private let gatewayURL: URL
    private let sdkKey: String
    private let environment: AplynaBillingEnvironment
    private let keychainAccount: String
    private let session: URLSession
    private let sandboxOnly: Bool
    private var purchasing = false
    private var identity: BillingIdentity?
    private var creatingIdentity: Task<BillingIdentity, Error>?
    private var revocationIterator: Transaction.Transactions.AsyncIterator?
    private var pendingRevocation: VerificationResult<Transaction>?
    private var reconcilingRevocations = false
    private var acknowledgedRevocations = Set<String>()
    private var cached: AplynaCustomerInfo?
    private var verifiedEnvironment: String?
    private var mapping = BillingMappingCache()
    private var revocationAcknowledgementOrder: [String] = []
    /// The app's own user ID a new billing customer starts with; anonymous IDs stay unset.
    private let appUserID: String?
    public init(gatewayURL: URL, sdkKey: String, environment: AplynaBillingEnvironment, sandboxOnly: Bool = false, session: URLSession = .shared, appUserID: String? = nil) throws {
        guard gatewayURL.host != nil, gatewayURL.user == nil, gatewayURL.password == nil, gatewayURL.query == nil, gatewayURL.fragment == nil,
              gatewayURL.scheme == "https" || gatewayURL.scheme == "http" && ["localhost", "127.0.0.1", "::1", "[::1]"].contains(gatewayURL.host ?? "") else { throw AplynaBillingError.insecureTransport }
        guard !sandboxOnly || environment == .sandbox else { throw AplynaBillingError.environmentMismatch }
        self.gatewayURL = gatewayURL; self.sdkKey = sdkKey; self.environment = environment; self.session = session
        self.sandboxOnly = sandboxOnly
        self.appUserID = appUserID
        self.keychainAccount = "\(gatewayURL.absoluteString)|\(Bundle.main.bundleIdentifier ?? "app")|\(environment.rawValue)"
    }
    /// Lets the app's own backend read this customer's verified info from the
    /// Aplyna gateway (`GET /v1/customers/{id}` with the SDK key and
    /// `X-Aplyna-Customer-Token`). Send it only over HTTPS to your own server.
    public func serverCredential() async throws -> (customerId: String, customerToken: String, environment: String) {
        let customer = try await customerIdentity()
        return (customer.id.uuidString.lowercased(), customer.customerToken, environment.rawValue)
    }

    public func customerInfo() async throws -> AplynaCustomerInfo {
        let customer = try await customerIdentity()
        let info: AplynaCustomerInfo = try await request(path: "v1/customers/\(customer.id.uuidString.lowercased())", customer: customer)
        remember(info)
        return info
    }
    /// Last server-verified answer, kept for offline display. Expiry is still checked locally
    /// by `hasAccess(to:)`; a cached answer never extends access past its verified bound.
    public func cachedCustomerInfo() -> AplynaCustomerInfo? {
        if let cached { return cached }
        guard let data = UserDefaults.standard.data(forKey: cacheKey) else { return nil }
        cached = try? JSONDecoder().decode(AplynaCustomerInfo.self, from: data)
        return cached
    }
    private func remember(_ info: AplynaCustomerInfo) {
        cached = info
        if let data = try? JSONEncoder().encode(info) { UserDefaults.standard.set(data, forKey: cacheKey) }
    }
    private var cacheKey: String { "com.aplyna.billing.customerInfo." + SHA256.hash(data: Data(keychainAccount.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined() }
    /// Stable billing customer for this install.
    public func customerID() async throws -> String { try await customerIdentity().id.uuidString.lowercased() }
    /// Offerings and packages from the product catalog. `projectID` is only needed for legacy app-wide keys.
    public func offeringsCatalog(projectID: String? = nil) async throws -> AplynaOfferingsCatalog {
        var components = URLComponents(url: gatewayURL.deletingLastPathComponent().appendingPathComponent("v1/offerings"), resolvingAgainstBaseURL: false)
        if let projectID, !projectID.isEmpty { components?.queryItems = [URLQueryItem(name: "project_id", value: projectID)] }
        guard let url = components?.url else { throw AplynaBillingError.invalidResponse }
        return try await request(url: url)
    }
    /// Store products for catalog identifiers; unknown identifiers are simply absent.
    public func storeProducts(for identifiers: [String]) async throws -> [Product] {
        guard identifiers.count <= 100 else { throw AplynaBillingError.invalidResponse }
        return try await Product.products(for: Set(identifiers))
    }
    /// Sends customer attributes. A nil value deletes the attribute on the server.
    public func sendAttributes(_ attributes: [String: (value: String?, updatedAt: Date)], appUserID: String?) async throws {
        let customer = try await customerIdentity()
        var rows: [String: Any] = [:]
        for (key, entry) in attributes { rows[key] = ["value": entry.value as Any? ?? NSNull(), "updatedAtMs": Int(entry.updatedAt.timeIntervalSince1970 * 1000)] }
        var body: [String: Any] = ["attributes": rows]
        if let appUserID { body["appUserId"] = appUserID }
        let payload = try JSONSerialization.data(withJSONObject: body)
        let _: [String: Int] = try await request(path: "v1/customers/\(customer.id.uuidString.lowercased())/attributes", method: "POST", body: payload, customer: customer)
    }
    /// Checks StoreKit's verified app transaction before any purchase UI opens.
    public func storeEnvironment() async throws -> String { try await Self.detectStoreEnvironment() }
    /// The App Store environment this install runs in: production for App Store
    /// installs, sandbox for TestFlight, development and App Review.
    public static func detectStoreEnvironment() async throws -> String {
        guard case .verified(let app) = try await AppTransaction.shared else { throw AplynaBillingError.unverifiedPurchase }
        return resolvedStoreEnvironment(reported: app.environment.rawValue.lowercased(), receiptName: Bundle.main.appStoreReceiptURL?.lastPathComponent, simulator: isSimulator)
    }
    /// The Simulator only ever reaches the sandbox store, and has no receipt to say so.
    static var isSimulator: Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }
    /// The store environment of this install. `reported` is the environment of Apple's
    /// verified app transaction, nil when Apple delivered none (no sandbox account signed
    /// in, an App Store outage). One sandbox sign is enough: the Simulator, a
    /// `sandboxReceipt` receipt (TestFlight, development and App Review builds) or a
    /// verified app transaction that is not production. Production is only what is left,
    /// because assuming it wrongly refuses every test purchase before the store sheet
    /// opens. The purchased transaction's own signed environment is still checked before
    /// it is sent, and again by the server.
    static func resolvedStoreEnvironment(reported: String?, receiptName: String?, simulator: Bool) -> String {
        // "sandbox", or "xcode" for local StoreKit testing, which the server does not accept.
        if let reported, reported != "production" { return reported }
        return simulator || receiptName == "sandboxReceipt" ? "sandbox" : "production"
    }
    public func owns(_ transaction: Transaction) async throws -> Bool {
        let customer = try await customerIdentity()
        return transaction.environment.rawValue.lowercased() == environment.rawValue && transaction.appAccountToken == customer.appAccountToken
    }
    private func requireStoreEnvironment() async throws {
        // An install's store environment cannot change while it runs: one verified read serves every later check.
        let actual: String
        if let verifiedEnvironment { actual = verifiedEnvironment } else {
            do { actual = try await storeEnvironment(); verifiedEnvironment = actual }
            catch AplynaBillingError.unverifiedPurchase { throw AplynaBillingError.unverifiedPurchase }
            catch {
                // Apple could not deliver the app transaction: a development build with no sandbox
                // account signed in, or an App Store outage. Checkout stays possible; the next call asks Apple again.
                guard let assumed = Self.assumedStoreEnvironment(receiptName: Bundle.main.appStoreReceiptURL?.lastPathComponent, simulator: Self.isSimulator, sandboxOnly: sandboxOnly) else { throw error }
                actual = assumed
            }
        }
        guard actual == environment.rawValue, !sandboxOnly || actual == "sandbox" else { throw AplynaBillingError.environmentMismatch }
    }
    /// The environment to assume when Apple returns no app transaction at all, decided as
    /// when `Purchases` creates this client. A sandbox-only client never assumes: it needs
    /// Apple's verified answer.
    static func assumedStoreEnvironment(receiptName: String?, simulator: Bool, sandboxOnly: Bool) -> String? {
        sandboxOnly ? nil : resolvedStoreEnvironment(reported: nil, receiptName: receiptName, simulator: simulator)
    }
    /// Which products the server maps to entitlements. `fresh` always reads the server.
    private func productMapping(customer: BillingIdentity, fresh: Bool = false) async throws -> [BillingProducts.Entry] {
        if !fresh, let entries = mapping.entries() { return entries }
        let catalog: BillingProducts = try await request(path: "v1/customers/\(customer.id.uuidString.lowercased())/products", customer: customer)
        mapping.store(catalog.products)
        return catalog.products
    }
    /// Reads what checkout needs before the customer taps (billing customer, store
    /// environment, product mapping), so the store sheet opens without waiting on
    /// the network. Call it when a paywall appears. Failures are ignored: `purchase`
    /// reads whatever is still missing.
    public func prepareForPurchase() async {
        try? await requireStoreEnvironment()
        guard let customer = try? await customerIdentity() else { return }
        _ = try? await productMapping(customer: customer)
    }
    /// Subscriptions and lifetime items grant entitlements; consumables are recorded purchases.
    private static func purchasable(_ entry: BillingProducts.Entry) -> Bool {
        entry.provider == "apple" && (entry.type == "consumable" || !entry.entitlements.isEmpty)
    }
    public func mappedProducts() async throws -> [Product] {
        let customer = try await customerIdentity()
        let identifiers = try await productMapping(customer: customer, fresh: true).filter(Self.purchasable).map(\.identifier)
        guard identifiers.count <= 100 else { throw AplynaBillingError.invalidResponse }
        return try await Product.products(for: identifiers).sorted { $0.id < $1.id }
    }
    /// `beforeSubmit` runs after the store confirmed the purchase and before it is sent
    /// to the server, for work that may overlap the store sheet instead of delaying it.
    public func purchase(_ product: Product, beforeSubmit: (@Sendable () async -> Void)? = nil) async throws -> AplynaCustomerInfo {
        guard !purchasing else { throw AplynaBillingError.busy }
        purchasing = true
        defer { purchasing = false }
        try await requireStoreEnvironment()
        let customer = try await customerIdentity()
        let mapped: ([BillingProducts.Entry]) -> Bool = { $0.contains { Self.purchasable($0) && $0.identifier == product.id } }
        let reused = mapping.entries() != nil
        var entries = try await productMapping(customer: customer)
        // A product mapped since the reused read is found by reading once more before refusing.
        if reused, !mapped(entries) { entries = try await productMapping(customer: customer, fresh: true) }
        guard mapped(entries) else { throw AplynaBillingError.unmappedProduct }
        switch try await product.purchase(options: [.appAccountToken(customer.appAccountToken)]) {
        case .success(let result):
            await beforeSubmit?()
            return try await submit(result, customer: customer)
        case .pending: throw AplynaBillingError.pending
        case .userCancelled: throw AplynaBillingError.cancelled
        @unknown default: throw AplynaBillingError.invalidResponse
        }
    }
    /// Call on launch and when Transaction.updates produces a result.
    /// StoreKit keeps unfinished transactions available when the network fails.
    public func syncPendingPurchases() async throws -> AplynaCustomerInfo { try await syncPurchases(claim: false) }
    /// Purchases made before Aplyna have no account token, or the token the previous
    /// platform set (RevenueCat uses its App User ID when that is a UUID): they are
    /// offered to the server, which adopts them while no Aplyna customer owns them. A
    /// purchase another customer owns moves only on an explicit restore (claim); once
    /// the server said so, this device stops offering it.
    private func syncable(_ transaction: Transaction, customer: BillingIdentity, claim: Bool) -> Bool {
        claim || transaction.appAccountToken == customer.appAccountToken || !conflicts().contains(String(transaction.originalID))
    }
    private var conflictsKey: String { "com.aplyna.billing.conflicts|\(keychainAccount)" }
    private func conflicts() -> [String] { UserDefaults.standard.stringArray(forKey: conflictsKey) ?? [] }
    private func noteConflict(_ originalID: UInt64, _ conflict: Bool) {
        var values = conflicts().filter { $0 != String(originalID) }
        if conflict { values.append(String(originalID)) }
        UserDefaults.standard.set(Array(values.suffix(64)), forKey: conflictsKey)
    }
    private func submitTolerant(_ result: VerificationResult<Transaction>, customer: BillingIdentity, renewal: VerificationResult<Product.SubscriptionInfo.RenewalInfo>? = nil, claim: Bool) async throws {
        do { _ = try await submit(result, customer: customer, renewal: renewal, claim: claim) }
        catch AplynaBillingError.server(409, _) where !claim {}
        catch AplynaBillingError.customerConflict where !claim {}
    }
    private func syncPurchases(claim: Bool) async throws -> AplynaCustomerInfo {
        try await requireStoreEnvironment()
        let customer = try await customerIdentity()
        for await result in Transaction.unfinished {
            if case .verified(let transaction) = result, syncable(transaction, customer: customer, claim: claim) { try await submitTolerant(result, customer: customer, claim: claim) }
        }
        try await reconcileRevocations(customer: customer)
        // Status includes expired/revoked transactions, so a foreground refresh
        // can reconcile access even if no new purchase is delivered on device.
        var groups = Set<String>()
        for product in try await mappedProducts() {
            if let subscription = product.subscription, groups.insert(subscription.subscriptionGroupID).inserted {
                for status in try await subscription.status {
                    if case .verified(let transaction) = status.transaction, syncable(transaction, customer: customer, claim: claim) {
                        try await submitTolerant(status.transaction, customer: customer, renewal: status.renewalInfo, claim: claim)
                    }
                }
            }
        }
        // Lifetime and non-renewing purchases made before Aplyna are finished and have
        // no subscription status: offer those whose entitlements the server lacks.
        let entries = try await productMapping(customer: customer, fresh: false)
        var known: AplynaCustomerInfo?
        for await result in Transaction.currentEntitlements {
            guard case .verified(let transaction) = result, transaction.productType == .nonConsumable || transaction.productType == .nonRenewable,
                  transaction.revocationDate == nil, transaction.environment.rawValue.lowercased() == environment.rawValue,
                  syncable(transaction, customer: customer, claim: claim),
                  let entry = entries.first(where: { $0.provider == "apple" && $0.identifier == transaction.productID }) else { continue }
            if known == nil { known = try await customerInfo() }
            if !claim, let known, entry.entitlements.allSatisfy(known.hasAccess(to:)) { continue }
            try await submitTolerant(result, customer: customer, claim: claim)
        }
        return try await customerInfo()
    }
    /// A finished refund may predate this launch and is absent from unfinished
    /// purchases and the latest subscription status. Continue the history scan
    /// across calls, with bounded work and an unacknowledged proof retained for retry.
    private func reconcileRevocations(customer: BillingIdentity) async throws {
        guard !reconcilingRevocations else { return }
        reconcilingRevocations = true
        // The legacy StoreKit iterator is not Sendable. This task is its only
        // consumer: the actor guard above excludes concurrent scans, and the
        // stored reference is removed until this task returns it in defer.
        nonisolated(unsafe) var iterator = revocationIterator ?? Transaction.all.makeAsyncIterator()
        revocationIterator = nil
        var complete = false
        defer {
            revocationIterator = complete ? nil : iterator
            reconcilingRevocations = false
        }
        var inspected = 0
        var submitted = 0
        while inspected < 100 && submitted < 20 {
            let result: VerificationResult<Transaction>
            if let pendingRevocation { result = pendingRevocation }
            else if let next = await iterator.next() { result = next }
            else { complete = true; break }
            inspected += 1
            guard case .verified(let transaction) = result,
                  transaction.revocationDate != nil,
                  transaction.appAccountToken == customer.appAccountToken,
                  transaction.environment.rawValue.lowercased() == environment.rawValue else {
                pendingRevocation = nil
                continue
            }
            guard !acknowledgedRevocations.contains(revocationFingerprint(result)) else {
                pendingRevocation = nil
                continue
            }
            pendingRevocation = result
            _ = try await submit(result, customer: customer)
            pendingRevocation = nil
            submitted += 1
        }
    }
    private func revocationFingerprint(_ result: VerificationResult<Transaction>) -> String {
        SHA256.hash(data: Data(result.jwsRepresentation.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    public func handleTransactionUpdate(_ result: VerificationResult<Transaction>) async throws -> AplynaCustomerInfo {
        try await submit(result, customer: try await customerIdentity())
    }
    /// Invoke only from a user-requested Restore purchases action. It moves this
    /// Apple Account's purchases to this device's customer.
    public func restorePurchases() async throws -> AplynaCustomerInfo {
        try await requireStoreEnvironment()
        try await AppStore.sync()
        return try await syncPurchases(claim: true)
    }
    private func submit(_ result: VerificationResult<Transaction>, customer: BillingIdentity, renewal: VerificationResult<Product.SubscriptionInfo.RenewalInfo>? = nil, claim: Bool = false) async throws -> AplynaCustomerInfo {
        guard case .verified(let transaction) = result else { throw AplynaBillingError.unverifiedPurchase }
        guard transaction.environment.rawValue.lowercased() == environment.rawValue else { throw AplynaBillingError.environmentMismatch }
        guard syncable(transaction, customer: customer, claim: claim) else { throw AplynaBillingError.customerConflict }
        // Signature and environment are verified again by the server. Xcode
        // local StoreKit signatures are intentionally not accepted in cloud.
        var body: [String: Any] = ["environment": environment.rawValue, "signedTransaction": result.jwsRepresentation]
        if claim { body["claim"] = true }
        if let renewal {
            guard case .verified(let value) = renewal, value.originalTransactionID == transaction.originalID else { throw AplynaBillingError.unverifiedPurchase }
            body["signedRenewalInfo"] = renewal.jwsRepresentation
        }
        let payload = try JSONSerialization.data(withJSONObject: body)
        let info: AplynaCustomerInfo
        do { info = try await request(path: "v1/customers/\(customer.id.uuidString.lowercased())/purchases/apple", method: "POST", body: payload, customer: customer) }
        catch AplynaBillingError.server(409, let message) where !claim && message.contains("different customer") {
            noteConflict(transaction.originalID, true)
            throw AplynaBillingError.server(409, message)
        }
        if claim { noteConflict(transaction.originalID, false) }
        remember(info)
        await transaction.finish()
        if transaction.revocationDate != nil {
            let fingerprint = revocationFingerprint(result)
            if acknowledgedRevocations.insert(fingerprint).inserted {
                revocationAcknowledgementOrder.append(fingerprint)
                if revocationAcknowledgementOrder.count > 128 {
                    acknowledgedRevocations.remove(revocationAcknowledgementOrder.removeFirst())
                }
            }
        }
        return info
    }
    private func customerIdentity() async throws -> BillingIdentity {
        if let identity { return identity }
        if let creatingIdentity { return try await creatingIdentity.value }
        if let saved = try keychainRead(keychainAccount) { identity = saved; return saved }
        let task = Task { () throws -> BillingIdentity in
            // The customer is chosen and saved on the device before the request, so a
            // lost response, a failed save or a second instance retries the same one
            // instead of creating another billing customer.
            let pendingAccount = keychainAccount + "|pending"
            var pending = try keychainRead(pendingAccount)
            if pending == nil {
                let chosen = try Self.newIdentity()
                let status = keychainAdd(pendingAccount, chosen)
                if status == errSecDuplicateItem { pending = try keychainRead(pendingAccount) }
                else if status == errSecSuccess { pending = chosen }
                else { throw AplynaBillingError.keychain(status) }
            }
            guard let pending else { throw AplynaBillingError.invalidIdentity }
            let body = Self.creationBody(pending, environment: environment, installedAt: Self.installDate(), appUserID: appUserID)
            let created: BillingIdentity
            do { created = try await request(path: "v1/customers", method: "POST", body: try JSONSerialization.data(withJSONObject: body)) }
            catch AplynaBillingError.server(422, _) {
                // A gateway older than 14 December 2026 refuses device-chosen customers
                // (for example after a worker rollback): let it choose, as before.
                var legacy = body; legacy["id"] = nil; legacy["customerToken"] = nil
                created = try await request(path: "v1/customers", method: "POST", body: try JSONSerialization.data(withJSONObject: legacy))
            }
            catch AplynaBillingError.server(409, let message) {
                // Unusable ID: forget it so the next attempt chooses a new one.
                keychainDelete(pendingAccount)
                throw AplynaBillingError.server(409, message)
            }
            let saved = keychainAdd(keychainAccount, created)
            if saved == errSecDuplicateItem, let existing = try keychainRead(keychainAccount) { keychainDelete(pendingAccount); return existing }
            guard saved == errSecSuccess else { throw AplynaBillingError.keychain(saved) }
            keychainDelete(pendingAccount)
            return created
        }
        creatingIdentity = task
        defer { creatingIdentity = nil }
        let created = try await task.value; identity = created; return created
    }
    /// A new customer ID and secret chosen on the device (the token is 32 random bytes).
    static func newIdentity() throws -> BillingIdentity {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else { throw AplynaBillingError.keychain(status) }
        let token = Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let id = UUID()
        return BillingIdentity(id: id, customerToken: token, appAccountToken: id)
    }
    static func creationBody(_ chosen: BillingIdentity, environment: AplynaBillingEnvironment, installedAt: Date?, appUserID: String?) -> [String: Any] {
        var body: [String: Any] = ["environment": environment.rawValue, "id": chosen.id.uuidString.lowercased(), "customerToken": chosen.customerToken]
        if let installedAt { body["installedAt"] = timestamp(installedAt) }
        if let appUserID { body["appUserId"] = appUserID }
        return body
    }
    private func keychainRead(_ account: String) throws -> BillingIdentity? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.aplyna.billing", kSecAttrAccount as String: account, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw AplynaBillingError.keychain(status) }
        guard let data = item as? Data, let saved = try? JSONDecoder().decode(BillingIdentity.self, from: data) else { throw AplynaBillingError.invalidIdentity }
        return saved
    }
    private func keychainAdd(_ account: String, _ value: BillingIdentity) -> OSStatus {
        guard let data = try? JSONEncoder().encode(value) else { return errSecParam }
        let values: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.aplyna.billing", kSecAttrAccount as String: account, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, kSecValueData as String: data]
        return SecItemAdd(values as CFDictionary, nil)
    }
    private func keychainDelete(_ account: String) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.aplyna.billing", kSecAttrAccount as String: account]
        SecItemDelete(query as CFDictionary)
    }
    /// When this app was installed on the device: its Documents folder is created
    /// with the container, kept across updates and recreated on reinstall. An
    /// existing user updating into an Aplyna build is then not a new customer.
    static func installDate() -> Date? {
        #if os(macOS)
        return nil
        #else
        guard let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return nil }
        return (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate
        #endif
    }
    static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }
    private func request<T: Decodable>(path: String = "", url: URL? = nil, method: String = "GET", body: Data? = nil, customer: BillingIdentity? = nil) async throws -> T {
        var request = URLRequest(url: url ?? gatewayURL.appendingPathComponent(path))
        request.httpMethod = method; request.httpBody = body; request.timeoutInterval = 55
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(sdkKey)", forHTTPHeaderField: "Authorization")
        if let customer { request.setValue(customer.customerToken, forHTTPHeaderField: "X-Aplyna-Customer-Token") }
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: request) }
        catch let error as URLError {
            // Report transport failures as such instead of a raw NSURLErrorDomain code.
            let offline = [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff].contains(error.code)
            throw AplynaBillingError.network(code: error.code.rawValue, offline: offline)
        }
        guard let http = response as? HTTPURLResponse else { throw AplynaBillingError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            let message = (try? JSONDecoder().decode([String: String].self, from: data)["error"]) ?? "Could not verify this purchase."
            throw AplynaBillingError.server(http.statusCode, message)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }
}
