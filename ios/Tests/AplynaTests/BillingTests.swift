import XCTest
@testable import Aplyna
final class BillingTests: XCTestCase {
    func testDecodedAccessExpiresLocally() throws {
        let json = #"{"customerId":"customer","environment":"sandbox","checkedAt":"2026-01-01T00:00:00.000Z","entitlements":[{"identifier":"expired","active":true,"productId":"monthly","expiresAt":"2000-01-01T00:00:00.000Z"},{"identifier":"lifetime","active":true,"productId":"forever","expiresAt":null}]}"#
        let info = try JSONDecoder().decode(AplynaCustomerInfo.self, from: Data(json.utf8))
        XCTAssertFalse(info.hasAccess(to: "expired"))
        XCTAssertTrue(info.hasAccess(to: "lifetime"))
        XCTAssertFalse(info.hasAccess(to: "missing"))
    }
    func testPurchaseTransportRequiresHTTPS() throws {
        XCTAssertThrowsError(try AplynaBillingClient(gatewayURL: URL(string: "http://example.com/api/billing")!, sdkKey: "key", environment: .sandbox))
        _ = try AplynaBillingClient(gatewayURL: URL(string: "https://example.com/api/billing")!, sdkKey: "key", environment: .sandbox)
    }
    func testSandboxGuardRejectsProductionAndURLCredentialsBeforeStoreAccess() throws {
        XCTAssertThrowsError(try AplynaBillingClient(gatewayURL: URL(string: "https://example.com/api/billing")!, sdkKey: "key", environment: .production, sandboxOnly: true)) { error in
            XCTAssertEqual((error as? AplynaBillingError)?.code, "APLYNA_BILLING_ENVIRONMENT")
        }
        for raw in ["https://user:secret@example.com/api/billing", "https://example.com/api/billing?token=secret", "ftp://localhost/billing"] {
            XCTAssertThrowsError(try AplynaBillingClient(gatewayURL: URL(string: raw)!, sdkKey: "key", environment: .sandbox))
        }
    }
    func testBillingStatesDecodeWithoutConflatingGraceAndPaidAccess() throws {
        let json = #"{"customerId":"customer","environment":"sandbox","checkedAt":"2026-11-09T12:00:00Z","entitlements":[{"identifier":"pro","active":true,"productId":"weekly","expiresAt":"2099-11-09T12:00:00Z"}],"subscriptions":[{"provider":"apple","productId":"weekly","originalTransactionId":"chain","active":true,"status":"grace_period","expiresAt":"2099-11-09T12:00:00Z","autoRenew":true,"billingRetry":true,"gracePeriodExpiresAt":"2099-11-09T12:00:00Z"}]}"#
        let value = try JSONDecoder().decode(AplynaCustomerInfo.self, from: Data(json.utf8))
        XCTAssertTrue(value.hasAccess(to: "pro"))
        XCTAssertEqual(value.subscriptions?.first?.status, "grace_period")
        XCTAssertEqual(value.subscriptions?.first?.billingRetry, true)
    }
    func testProductMappingIsReusedForFiveMinutesThenReadAgain() throws {
        let json = #"{"products":[{"identifier":"annual","provider":"apple","type":"subscription","entitlements":["premium"]}]}"#
        let entries = try JSONDecoder().decode(BillingProducts.self, from: Data(json.utf8)).products
        var cache = BillingMappingCache()
        let read = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertNil(cache.entries(now: read), "Nothing is reused before the first server read")
        cache.store(entries, now: read)
        XCTAssertEqual(cache.entries(now: read.addingTimeInterval(299))?.first?.identifier, "annual")
        XCTAssertNil(cache.entries(now: read.addingTimeInterval(300)), "An old mapping is read from the server again")
        XCTAssertNil(cache.entries(now: read.addingTimeInterval(-60)), "A clock set back never extends the reuse")
    }
    func testMissingAppTransactionFallsBackToTheReceiptNameExceptForSandboxOnlyClients() {
        XCTAssertEqual(AplynaBillingClient.assumedStoreEnvironment(receiptName: "sandboxReceipt", simulator: false, sandboxOnly: false), "sandbox")
        XCTAssertEqual(AplynaBillingClient.assumedStoreEnvironment(receiptName: "receipt", simulator: false, sandboxOnly: false), "production")
        XCTAssertEqual(AplynaBillingClient.assumedStoreEnvironment(receiptName: nil, simulator: false, sandboxOnly: false), "production")
        XCTAssertNil(AplynaBillingClient.assumedStoreEnvironment(receiptName: "sandboxReceipt", simulator: false, sandboxOnly: true), "A sandbox-only client needs Apple's verified answer")
    }
    func testOneSandboxSignIsEnoughAndProductionIsOnlyWhatIsLeft() {
        let resolve = AplynaBillingClient.resolvedStoreEnvironment
        // The Simulator has no sandbox receipt and often no app transaction: it is still the sandbox store.
        XCTAssertEqual(resolve(nil, "receipt", true), "sandbox")
        XCTAssertEqual(resolve(nil, nil, true), "sandbox")
        XCTAssertEqual(AplynaBillingClient.assumedStoreEnvironment(receiptName: nil, simulator: true, sandboxOnly: false), "sandbox")
        // TestFlight, development and App Review builds carry a sandbox receipt, whatever else is reported.
        XCTAssertEqual(resolve("production", "sandboxReceipt", false), "sandbox")
        XCTAssertEqual(resolve("sandbox", "receipt", false), "sandbox")
        // An App Store install.
        XCTAssertEqual(resolve("production", "receipt", false), "production")
        XCTAssertEqual(resolve(nil, "receipt", false), "production")
        // Local StoreKit testing stays distinct: the server does not accept its signatures.
        XCTAssertEqual(resolve("xcode", "receipt", true), "xcode")
    }
    func testBillingBridgeDoesNotRequireAnalyticsConsentAndRejectsTestStoreKeys() async throws {
        let bridge = AplynaBillingBridge()
        do {
            _ = try await bridge.invoke(method: "billing.configure", argumentsJSON: #"{"apiKey":"aplyna_test_example","environment":"sandbox","sandboxOnly":true,"gatewayUrl":"https://example.com/api/billing"}"#)
            XCTFail("Test Store catalog keys cannot process Apple purchases")
        } catch is AplynaBridgeError {}
        do { _ = try await bridge.invoke(method: "billing.purchase", argumentsJSON: #"{"productId":"weekly"}"#); XCTFail("Must configure billing independently") }
        catch AplynaBridgeError.notConfigured {}
    }
}

final class BillingIdentityCreationTests: XCTestCase {
    func testDeviceChoosesTheCustomerAndSendsItWithItsToken() throws {
        let chosen = try AplynaBillingClient.newIdentity(), other = try AplynaBillingClient.newIdentity()
        XCTAssertNotEqual(chosen.id, other.id)
        XCTAssertNotEqual(chosen.customerToken, other.customerToken)
        XCTAssertEqual(chosen.appAccountToken, chosen.id)
        // 32 random bytes, base64url without padding: what the worker accepts.
        XCTAssertNotNil(chosen.customerToken.range(of: "^[A-Za-z0-9_-]{43}$", options: .regularExpression))
        let body = AplynaBillingClient.creationBody(chosen, environment: .production, installedAt: Date(timeIntervalSince1970: 1_700_000_000), appUserID: "user_1")
        XCTAssertEqual(body["id"] as? String, chosen.id.uuidString.lowercased())
        XCTAssertEqual(body["customerToken"] as? String, chosen.customerToken)
        XCTAssertEqual(body["environment"] as? String, "production")
        XCTAssertEqual(body["appUserId"] as? String, "user_1")
        XCTAssertEqual(body["installedAt"] as? String, "2023-11-14T22:13:20.000Z")
        let bare = AplynaBillingClient.creationBody(chosen, environment: .sandbox, installedAt: nil, appUserID: nil)
        XCTAssertEqual(Set(bare.keys), ["environment", "id", "customerToken"])
    }
}
