import XCTest
import WebKit
@testable import VelaIPA

final class CoreTests: XCTestCase {
    @MainActor func testIsolatedTabsDoNotShareResolverCookies() throws {
        let a = BrowserSession(isolated: true)
        let b = BrowserSession(isolated: true)
        XCTAssertFalse(a.webView.configuration.websiteDataStore.isPersistent)
        XCTAssertFalse(a.webView.configuration.websiteDataStore === b.webView.configuration.websiteDataStore)
        let cookie = try XCTUnwrap(HTTPCookie(properties: [.name: "session", .value: "demo", .domain: "site.test", .path: "/"]))
        a.resolverCookies.setCookie(cookie)
        XCTAssertTrue(a.resolverCookies.cookies?.contains { $0.name == "session" } == true)
        XCTAssertFalse(b.resolverCookies.cookies?.contains { $0.name == "session" } == true)
    }

    @MainActor func testOnlyReuseSuccessfulProbesWithinBatch() async throws {
        var probes = 0
        let model = AppModel(fetch: { url, _ in try self.manifestPage(url) },
                             probePackage: { _, _ in probes += 1; return nil },
                             importCookies: { _ in }, exportCookies: { _ in })
        let origin = URL(string: "https://site.test/")!
        for path in ["a/demo.plist", "b/demo.plist"] {
            model.browser.onLink?(origin.appendingPathComponent(path), "测试", origin)
        }
        try await waitForIdle(model)
        XCTAssertEqual(model.browser.manifestCount, 2)
        XCTAssertEqual(probes, 1)
        XCTAssertEqual(model.candidates.count, 1)
        model.browser.onLink?(origin.appendingPathComponent("a/demo.plist"), "测试", origin)
        try await waitForIdle(model)
        XCTAssertEqual(probes, 2)
    }

    func testRecoverySkipsSymbolicLinksAndLeavesInvalidFilesIntact() throws {
        try PackageStorage.prepare()
        let file = PackageStorage.directory.appendingPathComponent(UUID().uuidString + ".ipa")
        let link = PackageStorage.directory.appendingPathComponent(UUID().uuidString + ".ipa")
        defer {
            try? FileManager.default.removeItem(at: link)
            try? FileManager.default.removeItem(at: file)
        }
        let data = Data("not an archive".utf8)
        try data.write(to: file)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        XCTAssertFalse(PackageStorage.isPackageFile(link))
        let (items, skipped) = try PackageStorage.recover(excluding: [])
        XCTAssertFalse(items.contains { $0.filename == file.lastPathComponent })
        XCTAssertGreaterThanOrEqual(skipped, 1)
        XCTAssertEqual(try Data(contentsOf: file), data)
    }

    func testBinaryMetadataAndStrictPackageProbes() throws {
        let plist = try PropertyListSerialization.data(fromPropertyList: ["items": ["sample"]], format: .binary, options: 0)
        var body = Data()
        for byte in plist {
            XCTAssertEqual(BoundedFetch.appendChunk(Data([byte]), to: &body, probe: false), .pending)
        }
        XCTAssertEqual(body, plist)
        body = Data()
        XCTAssertEqual(BoundedFetch.appendChunk(plist, to: &body, probe: true), .invalid)
        XCTAssertEqual(body.count, 4)
        body = Data([0x50])
        let chunk = Data([0x4b, 3, 4]) + Data(count: 2097153)
        XCTAssertEqual(BoundedFetch.appendChunk(chunk, to: &body, probe: false), .package)
        XCTAssertEqual(body.count, 4)
        body = Data()
        XCTAssertEqual(BoundedFetch.appendChunk(chunk, to: &body, probe: false), .tooLarge)
    }

    func testRecoveryRetainsHTMLAcrossProfileAndAuxiliaryResponses() {
        var location = BrowserLocation()
        let entry = URL(string: "https://example.test/start?token=a%2Bb")!
        let page = URL(string: "https://example.test/app?token=x%2Fy")!
        location.begin(entry)
        XCTAssertEqual(location.recovery, entry)
        location.accept(page, mime: "text/html", mainFrame: true, status: 200)
        for path in ["device.mobileconfig", "embedded.mobileprovision", "app.ipa", "install.plist"] {
            location.accept(URL(string: "https://example.test/" + path)!, mime: "text/html", mainFrame: true, status: 200)
            XCTAssertEqual(location.recovery, page)
        }
        location.accept(URL(string: "https://example.test/download")!, mime: "application/x-apple-aspen-config", mainFrame: true, status: 200)
        location.accept(entry, mime: "text/html", mainFrame: false, status: 200)
        location.accept(entry, mime: "text/html", mainFrame: true, status: 500)
        XCTAssertEqual(location.recovery, page)
        XCTAssertEqual(location.entry, entry)
        location.begin(entry)
        XCTAssertEqual(location.recovery, entry)
    }

    func testProfilePayloadTypesAndFalsePositives() throws {
        func data(_ root: [String: Any], _ format: PropertyListSerialization.PropertyListFormat = .xml) throws -> Data {
            try PropertyListSerialization.data(fromPropertyList: root, format: format, options: 0)
        }
        let mdm: [String: Any] = ["PayloadType": "Configuration", "PayloadContent": [["PayloadType": "com.apple.mdm"]]]
        XCTAssertEqual(ProfileInspector.inspect(try data(mdm)), .mdm)
        XCTAssertEqual(ProfileInspector.inspect(try data(mdm, .binary)), .mdm)
        let classic = try data([
            "PayloadType": "Profile Service",
            "PayloadContent": [
                "URL": "https://callback.example.test/udid",
                "DeviceAttributes": ["UDID", "IMEI", "ICCID", "VERSION", "PRODUCT"]
            ]
        ])
        XCTAssertEqual(ProfileInspector.inspect(classic), .deviceInformation)
        let classicAnalysis = ProfileInspector.analyze(classic)
        XCTAssertEqual(classicAnalysis.profileServiceHost, "callback.example.test")
        XCTAssertNil(classicAnalysis.enrollmentFingerprint)
        XCTAssertEqual(ProfileInspector.inspect(try data(["PayloadType": "Configuration", "PayloadDisplayName": "com.apple.mdm"])), .configuration)
        XCTAssertEqual(ProfileInspector.inspect(Data("<html>com.apple.mdm</html>".utf8)), .unknown)
        XCTAssertEqual(ProfileInspector.inspect(Data([0x30, 0x82, 0x01, 0x02])), .unknown)
        XCTAssertEqual(ProfileInspector.inspect(try data(["PayloadType": "Profile Service"])), .unknown)
    }
    func testMDMProfileAnalysisReportsOnlySafeStructure() throws {
        let mdm: [String: Any] = [
            "PayloadType": "Configuration",
            "PayloadUUID": "ROOT-SECRET-UUID",
            "PayloadIdentifier": "com.example.secret.root",
            "PayloadContent": [[
                "PayloadType": "com.apple.mdm",
                "PayloadUUID": "MDM-SECRET-UUID",
                "PayloadIdentifier": "com.example.secret.mdm",
                "CheckInURL": "https://checkin.example.test/mdm/checkin?token=SECRET",
                "ServerURL": "https://command.example.test/mdm/server/SECRET",
                "Topic": "com.apple.mgmt.External.secret",
                "IdentityCertificateUUID": "SECRET-CERT-UUID"
            ]]
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: mdm, format: .xml, options: 0)
        let analysis = ProfileInspector.analyze(data)
        XCTAssertEqual(analysis.kind, .mdm)
        XCTAssertEqual(analysis.checkInHost, "checkin.example.test")
        XCTAssertEqual(analysis.serverHost, "command.example.test")
        XCTAssertTrue(analysis.hasTopic)
        XCTAssertTrue(analysis.hasIdentityCertificateUUID)
        XCTAssertFalse(analysis.decodedCMS)
        XCTAssertNil(analysis.profileServiceHost)
        XCTAssertEqual(analysis.fingerprint.count, 16)
        XCTAssertEqual(analysis.enrollmentFingerprint?.count, 16)
        let description = String(describing: analysis)
        XCTAssertFalse(description.contains("SECRET-CERT-UUID"))
        XCTAssertFalse(description.contains("ROOT-SECRET-UUID"))
        XCTAssertFalse(description.contains("MDM-SECRET-UUID"))
    }
    func testEnrollmentFingerprintChangesWhenMDMIdentityChanges() throws {
        func profile(_ uuid: String) throws -> Data {
            let root: [String: Any] = [
                "PayloadType": "Configuration",
                "PayloadUUID": "ROOT",
                "PayloadContent": [[
                    "PayloadType": "com.apple.mdm",
                    "PayloadUUID": uuid,
                    "CheckInURL": "https://checkin.example.test/mdm",
                    "ServerURL": "https://command.example.test/mdm",
                    "Topic": "com.apple.mgmt.External.demo"
                ]]
            ]
            return try PropertyListSerialization.data(fromPropertyList: root, format: .xml, options: 0)
        }
        let a1 = ProfileInspector.analyze(try profile("A"))
        let a2 = ProfileInspector.analyze(try profile("A"))
        let b = ProfileInspector.analyze(try profile("B"))
        XCTAssertEqual(a1.enrollmentFingerprint, a2.enrollmentFingerprint)
        XCTAssertNotEqual(a1.enrollmentFingerprint, b.enrollmentFingerprint)
    }
    func testProfileFingerprintIsStableAndContentSensitive() {
        let first = Data("profile-a".utf8)
        let second = Data("profile-b".utf8)
        XCTAssertEqual(ProfileInspector.fingerprint(first), ProfileInspector.fingerprint(first))
        XCTAssertNotEqual(ProfileInspector.fingerprint(first), ProfileInspector.fingerprint(second))
    }
    func testProfileResponseDetection() {
        let url = URL(string: "https://example.test/download?id=123")!
        XCTAssertTrue(ProfileInspector.isProfile(url: url, mime: "application/x-apple-aspen-config; charset=utf-8"))
        XCTAssertTrue(ProfileInspector.isProfile(url: url, filename: "device.MOBILECONFIG"))
        XCTAssertFalse(ProfileInspector.isProfile(url: url, mime: "application/octet-stream"))
        XCTAssertFalse(ProfileInspector.isProfile(url: URL(string: "https://example.test/app.ipa?name=.mobileconfig")!))
    }
    @MainActor func testProfileEntryDoesNotBecomePackageAndResets() {
        let session = BrowserSession()
        var count = 0
        session.onLink = { _, _, _ in count += 1 }
        session.captureProfile(URL(string: "https://example.test/profile")!, canInspect: false)
        XCTAssertNotNil(session.profileURL)
        XCTAssertEqual(session.profileKind, .unknown)
        XCTAssertFalse(session.inspectingProfile)
        XCTAssertTrue(session.awaitingProfileReturn)
        XCTAssertEqual(count, 0)
        session.open(URL(string: "about:blank")!)
        XCTAssertNotNil(session.profileURL) // Invalid page navigation does not discard state.
        session.open(URL(string: "https://example.test/next")!)
        XCTAssertNil(session.profileURL)
        XCTAssertFalse(session.awaitingProfileReturn)
    }
    @MainActor func testProfileHandoffUsesExactInterceptedURLAndKeepsSessionPending() {
        let session = BrowserSession()
        session.open(URL(string: "https://example.test/start")!)
        let profile = URL(string: "https://example.test/current.mobileconfig?token=A%2BB")!
        session.captureProfile(profile, canInspect: false)
        XCTAssertEqual(session.prepareProfileHandoff(), profile)
        XCTAssertTrue(session.awaitingProfileReturn)
        XCTAssertEqual(session.profileHandoffCount, 1)
        XCTAssertEqual(session.profileURL, profile)
        XCTAssertTrue(session.note.contains("当前这一份描述文件"))
    }

    @MainActor func testContinueAfterProfilePreservesCurrentWebSession() {
        let session = BrowserSession()
        session.open(URL(string: "https://example.test/start")!)
        session.captureProfile(URL(string: "https://example.test/profile.mobileconfig")!, canInspect: false)
        XCTAssertTrue(session.awaitingProfileReturn)
        XCTAssertNotNil(session.profileURL)
        XCTAssertTrue(session.continueAfterProfile())
        XCTAssertFalse(session.awaitingProfileReturn)
        XCTAssertNotNil(session.profileURL)
        XCTAssertTrue(session.note.contains("保持原分发会话"))
        XCTAssertFalse(session.continueAfterProfile())
    }

    @MainActor func testSafariCompatibilityToggleDoesNotClearCapturedProfileState() {
        let session = BrowserSession()
        let profile = URL(string: "https://example.test/current.mobileconfig")!
        session.captureProfile(profile, canInspect: false)
        session.setSafariCompatibility(true)
        XCTAssertEqual(session.profileURL, profile)
        XCTAssertTrue(session.awaitingProfileReturn)
    }

    @MainActor func testProfileRouteEvidenceStartsEmpty() {
        let session = BrowserSession()
        XCTAssertTrue(session.profileRouteEvidence.isEmpty)
        XCTAssertFalse(session.profileEnrollmentChanged)
        XCTAssertTrue(session.routeDiagnosis.isEmpty)
    }

    @MainActor func testMDMRouteDiagnosisDistinguishesHiddenManifestPath() {
        let session = BrowserSession()
        session.updateRouteDiagnosis(endpoint: "/api/app/AppDataInfo/p6ip300dk4gxym/",
                                     body: ["signType": "0", "downloadType": "2"])
        session.updateRouteDiagnosis(endpoint: "/api/device/mdm_download",
                                     body: ["hasMobileConfig": "yes"])
        XCTAssertTrue(session.routeDiagnosis.contains("MDM 分发链"))

        session.updateRouteDiagnosis(endpoint: "/api/device/install/query",
                                     body: ["dataStatus": "0", "repeat": "29"])
        XCTAssertTrue(session.routeDiagnosis.contains("enrollment 未确认"))

        session.updateRouteDiagnosis(endpoint: "/api/device/install/query",
                                     body: ["dataStatus": "2", "repeat": "5"])
        XCTAssertTrue(session.routeDiagnosis.contains("InstallApplication"))
        XCTAssertTrue(session.routeDiagnosis.contains("未暴露"))
    }

    @MainActor func testVisiblePackageOverridesOpaqueMDMDiagnosis() {
        let session = BrowserSession()
        session.updateRouteDiagnosis(endpoint: "/api/device/mdm_download",
                                     body: ["hasMobileConfig": "yes"])
        session.updateRouteDiagnosis(endpoint: "/api/ipa/plistInfo/demo/",
                                     body: ["hasPlist": "yes"])
        XCTAssertTrue(session.routeDiagnosis.contains("网页可见下载链"))
    }

    func testTestFlightJoinCodeAndPublicInviteParsing() throws {
        let url = URL(string: "https://testflight.apple.com/join/tVC8WkbW")!
        XCTAssertEqual(TestFlightInspector.code(from: url), "tVC8WkbW")
        let html = """
        <html><head><title>Join the Mithka beta - TestFlight - Apple</title></head>
        <body><div>Step 2</div><div>View Mithka Beta</div>
        <p>A messaging client inspired by QQ</p><a>View in TestFlight</a></body></html>
        """
        let invite = try XCTUnwrap(TestFlightInspector.parse(Data(html.utf8), url: url))
        XCTAssertEqual(invite.appName, "Mithka")
        XCTAssertEqual(invite.description, "A messaging client inspired by QQ")
        XCTAssertEqual(invite.state, .available)
    }

    func testTestFlightFullAndClosedStates() throws {
        let fullURL = URL(string: "https://testflight.apple.com/join/qWzeGBNj")!
        let full = try XCTUnwrap(TestFlightInspector.parse(
            Data("<title>Join the Soft beta - TestFlight - Apple</title><body>This beta is full.</body>".utf8),
            url: fullURL))
        XCTAssertEqual(full.state, .full)

        let closedURL = URL(string: "https://testflight.apple.com/join/32J0SR5m")!
        let closed = try XCTUnwrap(TestFlightInspector.parse(
            Data("<title>TestFlight - Apple</title><body>This beta isn't accepting any new testers right now.</body>".utf8),
            url: closedURL))
        XCTAssertEqual(closed.state, .notAccepting)
    }

    func testInputAcceptsTestFlightURLFollowedByLabel() {
        XCTAssertEqual(URLRules.input("https://testflight.apple.com/join/tVC8WkbW Mithka")?.absoluteString,
                       "https://testflight.apple.com/join/tVC8WkbW")
    }

    func testInstallWrapperPreservesSignedQuery() throws {
        let inner = "https://cdn.example.test/manifest?token=a%2Bb%2Fc&sig=A+B"
        var parts = URLComponents(string: "itms-services://")!
        parts.queryItems = [URLQueryItem(name: "action", value: "download-manifest"), URLQueryItem(name: "url", value: inner)]
        XCTAssertEqual(URLRules.manifestURL(try XCTUnwrap(parts.url))?.absoluteString, inner)
    }
    func testRejectsInvalidSchemeAndCredentials() {
        XCTAssertNil(URLRules.webURL("file:///tmp/file.ipa"))
        XCTAssertNil(URLRules.webURL("https://user:pass@example.test/file.ipa"))
        XCTAssertNil(URLRules.manifestURL(URL(string: "itms-services://?action=other&url=https://example.test/a")!))
    }
    func testDiagnosticURLRedactsQueryValuesAndFragments() {
        let original = URL(string: "https://example.test/api/device/install?token=secret&UDID=00008030#fragment")!
        let safe = BrowserSession.redactedDiagnosticURL(original)
        XCTAssertTrue(safe.contains("/api/device/install"))
        XCTAssertTrue(safe.contains("token="))
        XCTAssertTrue(safe.contains("UDID="))
        XCTAssertFalse(safe.contains("secret"))
        XCTAssertFalse(safe.contains("00008030"))
        XCTAssertFalse(safe.contains("fragment"))
        let pathSecret = URL(string: "https://example.test/files/ABCDEF0123456789ABCDEF0123456789/app")!
        let safePath = BrowserSession.redactedDiagnosticURL(pathSecret)
        XCTAssertFalse(safePath.contains("ABCDEF0123456789ABCDEF0123456789"))
        XCTAssertTrue(safePath.contains("redacted"))
    }
    func testRefererRedactionAcrossOrigins() {
        let source = URL(string: "https://source.test/page?token=secret#fragment")!
        XCTAssertEqual(URLRules.referer(source, for: URL(string: "https://cdn.test/file")!), "https://source.test/")
        XCTAssertEqual(URLRules.referer(source, for: URL(string: "https://source.test/file")!), "https://source.test/page?token=secret")
        XCTAssertNil(URLRules.referer(source, for: URL(string: "http://source.test/file")!))
    }
    @MainActor func testBinaryManifestSelectsPackageOnly() throws {
        let root: [String: Any] = ["items": [["metadata": ["title": "Demo", "bundle-version": "7"],
            "assets": [["kind": "display-image", "url": "https://cdn.test/icon.png"],
                       ["kind": "software-package", "url": "../download?sig=A%2BB"]]]]]
        let data = try PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0)
        let result = LinkParser().manifest(data, base: URL(string: "https://cdn.test/manifests/install.plist")!, source: "test", referer: nil)
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.url.absoluteString, "https://cdn.test/download?sig=A%2BB")
        XCTAssertEqual(result.first?.title, "Demo")
    }
    @MainActor func testSharedScannerLoadedInHostBundle() {
        let result = LinkParser().scan("<a href='https://cdn.test/app.ipa?token=a%2Bb&amp;x=2'>Install</a>", base: URL(string: "https://example.test")!)
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.0.absoluteString, "https://cdn.test/app.ipa?token=a%2Bb&x=2")
    }
    @MainActor func testMalformedManifestReturnsNoPackages() {
        XCTAssertTrue(LinkParser().manifest(Data("<html>Denied</html>".utf8), base: URL(string: "https://example.test")!, source: "test", referer: nil).isEmpty)
    }
    @MainActor func testSafariCompatibilityChangesWebKitIdentityAndRestoresIt() async throws {
        let browser = BrowserSession()
        let original = try await browser.webView.evaluateJavaScript("navigator.userAgent") as? String
        browser.setSafariCompatibility(true)
        let compatible = try await browser.webView.evaluateJavaScript("navigator.userAgent") as? String
        XCTAssertTrue(try XCTUnwrap(compatible).contains("Safari/604.1"))
        XCTAssertTrue(try XCTUnwrap(compatible).contains("Version/"))
        XCTAssertNotEqual(compatible, original)
        browser.setSafariCompatibility(false)
        let restored = try await browser.webView.evaluateJavaScript("navigator.userAgent") as? String
        XCTAssertEqual(restored, original)
    }
    private func manifestPage(_ url: URL) throws -> FetchedPage {
        let data = try PropertyListSerialization.data(fromPropertyList: ["items": [["assets": [[
            "kind": "software-package", "url": "https://cdn.test/" + url.lastPathComponent + ".ipa"
        ]]]]], format: .xml, options: 0)
        return FetchedPage(url: url, data: data, isPackage: false)
    }
    @MainActor private func waitForIdle(_ model: AppModel) async throws {
        for _ in 0..<250 {
            if !model.busy { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("Resolver did not drain its queue within 5 seconds")
    }
    @MainActor func testBurstOfEightManifestLinksIsNotDropped() async throws {
        let model = AppModel(fetch: { url, _ in try self.manifestPage(url) },
                             probePackage: { _, _ in 1024 },
                             importCookies: { _ in }, exportCookies: { _ in })
        for i in 0..<8 {
            model.browser.onLink?(URL(string: "https://site.test/\(i).plist")!, "页面内容", nil)
        }
        try await waitForIdle(model)
        XCTAssertEqual(model.candidates.count, 8)
        XCTAssertEqual(model.browser.pendingCount, 0)
    }
    @MainActor func testManifestPackageMustPassPreflight() async throws {
        let manifestURL = URL(string: "https://site.test/install.plist")!
        let packageURL = URL(string: "https://cdn.test/app.ipa")!
        let manifest = try PropertyListSerialization.data(fromPropertyList: ["items": [["assets": [[
            "kind": "software-package", "url": packageURL.absoluteString
        ]]]]], format: .xml, options: 0)
        let model = AppModel(fetch: { url, _ in
            if url == manifestURL { return FetchedPage(url: url, data: manifest, isPackage: false) }
            throw VelaError.message("unexpected fetch")
        }, probePackage: { _, _ in throw VelaError.message("invalid package body") },
           importCookies: { _ in }, exportCookies: { _ in })
        model.input = manifestURL.absoluteString
        model.analyze()
        try await waitForIdle(model)
        XCTAssertTrue(model.candidates.isEmpty)
        XCTAssertTrue(model.status.contains("识别未完成"))
    }

    @MainActor func testDirectIPAIsPreflightedBeforeCandidateIsShown() async throws {
        let packageURL = URL(string: "https://cdn.test/app.ipa")!
        let model = AppModel(fetch: { _, _ in
            throw VelaError.message("direct IPA should use probePackage")
        }, probePackage: { url, _ in
            XCTAssertEqual(url, packageURL)
            return 136_222_886
        }, importCookies: { _ in }, exportCookies: { _ in })
        model.input = packageURL.absoluteString
        model.analyze()
        try await waitForIdle(model)
        XCTAssertEqual(model.candidates.count, 1)
        XCTAssertEqual(model.candidates.first?.verifiedBytes, 136_222_886)
    }

    @MainActor func testWrappedManifestSharesOnlyExactPendingRequest() async throws {
        var seen: [String] = []
        let model = AppModel(fetch: { url, _ in
            seen.append(url.absoluteString)
            return FetchedPage(url: url, data: Data("<html>expired</html>".utf8), isPackage: false)
        }, importCookies: { _ in }, exportCookies: { _ in })
        let base = "https://site.test:2000//storage/app.plist?key=1"
        for raw in [base, "itms-services://?action=download-manifest&url=https%3A%2F%2Fsite.test%3A2000%2F%2Fstorage%2Fapp.plist%3Fkey%3D1",
                    base + "2", "https://site.test:2000/storage/app.plist?key=1"] {
            model.browser.onLink?(URL(string: raw)!, "test", nil)
        }
        try await waitForIdle(model)
        XCTAssertEqual(seen, [base, base + "2", "https://site.test:2000/storage/app.plist?key=1"])
        XCTAssertTrue(model.status.contains("返回了网页"))
        XCTAssertTrue(model.browser.resolutionFailed)
        XCTAssertTrue(model.candidates.isEmpty)
    }
    func testTransferRecordRestoresPausedState() throws {
        var job = TransferRecord(url: URL(string: "https://files.test/demo.ipa?q=1")!, name: "Demo")
        job.taskID = 42
        job.paused = true
        let restored = try JSONDecoder().decode(TransferRecord.self, from: JSONEncoder().encode(job))
        XCTAssertEqual(restored.id, job.id)
        XCTAssertEqual(restored.taskID, 42)
        XCTAssertTrue(restored.paused)
        XCTAssertEqual(restored.url, job.url)
    }
    @MainActor func testDownloadQueueKeepsOrderAndRejectsDuplicates() {
        let session = BrowserSession()
        session.downloadName = "busy"
        let first = Candidate(url: URL(string: "https://example.test/a.ipa")!, source: "test", referer: nil)
        let second = Candidate(url: URL(string: "https://example.test/b.ipa")!, source: "test", referer: nil)
        session.start(first)
        session.start(second)
        session.start(first)
        XCTAssertEqual(session.waiting, [first, second])
        session.discard(first)
        XCTAssertEqual(session.waiting, [second])
        XCTAssertFalse(session.containsTask(first))
    }
    @MainActor func testInstallFetchFailureIsVisibleWithoutSignedURL() async throws {
        let model = AppModel(fetch: { url, _ in
            XCTAssertEqual(url.port, 2000)
            XCTAssertEqual(url.path, "//storage/mdm/plist/demo.plist")
            throw URLError(.timedOut)
        }, importCookies: { _ in }, exportCookies: { _ in })
        let link = URL(string: "itms-services://?action=download-manifest&url=https%3A%2F%2Fsite.test%3A2000%2F%2Fstorage%2Fmdm%2Fplist%2Fdemo.plist%3Ftoken%3DsecretValue")!
        model.browser.onLink?(link, "安装按钮", nil)
        model.rescanPage()
        try await waitForIdle(model)
        let log = try String(contentsOf: model.browser.diagnosticExportURL, encoding: .utf8)
        XCTAssertTrue(log.contains("rescan-deferred"))
        XCTAssertTrue(log.contains("resolver-failed"))
        XCTAssertTrue(log.contains("code=-1001"))
        XCTAssertTrue(log.contains("results=0 errors=true"))
        XCTAssertFalse(log.contains("secretValue"))
    }
    @MainActor func testFailedManifestCanBeRetriedAtSameURL() async throws {
        var calls = 0
        let model = AppModel(fetch: { url, _ in
            calls += 1
            if calls == 1 { throw VelaError.message("temporary failure") }
            return try self.manifestPage(url)
        }, probePackage: { _, _ in 1024 },
           importCookies: { _ in }, exportCookies: { _ in })
        let url = URL(string: "https://site.test/retry.plist")!
        model.browser.onLink?(url, "安装按钮", nil)
        try await waitForIdle(model)
        XCTAssertTrue(model.candidates.isEmpty)
        model.browser.onLink?(url, "安装按钮", nil)
        try await waitForIdle(model)
        XCTAssertEqual(model.candidates.count, 1)
        XCTAssertEqual(calls, 2)
    }
    @MainActor func testCancelledOldResolutionDoesNotReplaceNewResults() async throws {
        let entered = expectation(description: "old fetch started")
        let model = AppModel(fetch: { url, _ in
            entered.fulfill()
            try? await Task.sleep(nanoseconds: 100_000_000)
            return try self.manifestPage(url)
        }, probePackage: { _, _ in 1024 },
           importCookies: { _ in }, exportCookies: { _ in })
        model.input = "https://site.test/old.plist"; model.analyze()
        await fulfillment(of: [entered], timeout: 5)
        model.cancelAnalysis()
        model.input = "https://cdn.test/new.ipa"; model.analyze()
        try await waitForIdle(model)
        XCTAssertEqual(model.candidates.map(\.url.absoluteString), ["https://cdn.test/new.ipa"])
    }
}

