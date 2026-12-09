import XCTest
@testable import Aplyna

private final class MetaRequests: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Data] = []
    func record(_ request: URLRequest) {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true { let count = stream.read(&buffer, maxLength: buffer.count); if count <= 0 { break }; data.append(contentsOf: buffer.prefix(count)) }
        }
        lock.lock(); defer { lock.unlock() }; values.append(data)
    }
    var bodies: [Data] { lock.lock(); defer { lock.unlock() }; return values }
}
final class MetaAttributionTests: XCTestCase, @unchecked Sendable {
    private let anonymous = "XZ1A2B3C4D-5E6F-7A8B-9C0D-1E2F3A4B5C6D", idfa = "6D92078A-8246-4BA4-AE5B-76104861E7DC"
    private func client(_ directory: URL, status: AplynaATTStatus?) -> AplynaClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return AplynaClient(baseURL: URL(string: "https://example.test")!, apiKey: "test", installationID: "meta_customer", cacheDirectory: directory, session: URLSession(configuration: configuration), authorizationStatusProvider: { status }, metaDeviceProvider: { ["os_version": "26.1", "app_version": "2.4.0", "app_build": "512", "device_model": "iPhone17,1", "locale": "fr-FR", "timezone": "Europe/Paris"] })
    }
    private func events(_ body: Data) throws -> [[String: Any]] {
        try XCTUnwrap((JSONSerialization.jsonObject(with: body) as? [String: Any])?["events"] as? [[String: Any]])
    }
    func testMetaIdentityNeedsConsentAndQueuesOneReservedEvent() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let requests = MetaRequests(), sdk = client(directory, status: .authorized)
        StubProtocol.respond = { request in requests.record(request); return (202, Data("{}".utf8)) }
        do { try await sdk.setMetaAttribution(appUserID: "customer_one", anonymousID: anonymous); XCTFail("Consent must be required") } catch AplynaError.consentRequired {}
        try await sdk.setConsent(true)
        try await sdk.setMetaAttribution(appUserID: "customer_one", anonymousID: anonymous, advertisingID: idfa)
        let pending = await sdk.pendingEventCount; XCTAssertEqual(pending, 1)
        try await sdk.flush()
        let event = try XCTUnwrap(events(XCTUnwrap(requests.bodies.last)).first)
        XCTAssertEqual(event["name"] as? String, "meta_identity")
        XCTAssertNil(event["flow_id"])
        XCTAssertEqual(event["properties"] as? [String: String], ["app_user_id": "customer_one", "anon_id": anonymous, "advertising_id": idfa, "tracking_status": "authorized", "os_version": "26.1", "app_version": "2.4.0", "app_build": "512", "device_model": "iPhone17,1", "locale": "fr-FR", "timezone": "Europe/Paris"])
    }
    func testLimitedAdvertisingIDIsNeverReportedAndNothingIsQueuedWithoutAnIdentifier() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let requests = MetaRequests(), sdk = client(directory, status: .denied)
        StubProtocol.respond = { request in requests.record(request); return (202, Data("{}".utf8)) }
        try await sdk.setConsent(true)
        let zeros = "00000000-0000-0000-0000-000000000000"
        try await sdk.setMetaAttribution(appUserID: "customer_one", advertisingID: zeros)
        try await sdk.setMetaAttribution(appUserID: "customer_one")
        let none = await sdk.pendingEventCount; XCTAssertEqual(none, 0)
        try await sdk.setMetaAttribution(appUserID: "customer_one", anonymousID: anonymous, advertisingID: zeros)
        try await sdk.flush()
        let properties = try XCTUnwrap(events(XCTUnwrap(requests.bodies.last)).first?["properties"] as? [String: String])
        XCTAssertNil(properties["advertising_id"])
        XCTAssertEqual(properties["anon_id"], anonymous)
        XCTAssertEqual(properties["tracking_status"], "denied")
    }
    func testInvalidIdentifiersAreRejectedBeforeQueueing() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let sdk = client(directory, status: nil)
        try await sdk.setConsent(true)
        for (user, anon, ad) in [("", anonymous, nil), ("customer_one", "bad id", nil), ("customer_one", anonymous, "not-a-uuid"), ("line\nbreak", anonymous, nil)] as [(String, String?, String?)] {
            do { try await sdk.setMetaAttribution(appUserID: user, anonymousID: anon, advertisingID: ad); XCTFail("Invalid input must be rejected") } catch AplynaError.invalidResponse {}
        }
        let pending = await sdk.pendingEventCount; XCTAssertEqual(pending, 0)
    }
    func testBridgeForwardsMetaAttributionToTheSameClient() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let bridge = AplynaBridge(storageDirectory: directory)
        _ = try await bridge.invoke(method: "configure", argumentsJSON: #"{"baseUrl":"https://example.test","apiKey":"test"}"#)
        _ = try await bridge.invoke(method: "setConsent", argumentsJSON: #"{"granted":true}"#)
        _ = try await bridge.invoke(method: "setMetaAttribution", argumentsJSON: "{\"appUserId\":\"customer_one\",\"anonymousId\":\"\(anonymous)\",\"advertisingId\":null}")
        let count = try await bridge.invoke(method: "pendingEventCount", argumentsJSON: "{}")
        XCTAssertEqual(count, "1")
        do { _ = try await bridge.invoke(method: "setMetaAttribution", argumentsJSON: #"{"anonymousId":"x"}"#); XCTFail("appUserId is required") } catch AplynaBridgeError.invalidArguments {}
    }
}
