import Testing
import Combine
import AppKit
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import SQLite3
@testable import LightboxNative

@Test func localizationTablesCoverEveryTextKey() async throws {
    for key in LightboxTextKey.allCases {
        #expect(LightboxLocalization.hasTranslation(key, language: .english), "Missing English translation for \(key.rawValue)")
        #expect(LightboxLocalization.hasTranslation(key, language: .simplifiedChinese), "Missing Chinese translation for \(key.rawValue)")
        #expect(LightboxLocalization.hasTranslation(key, language: .traditionalChinese), "Missing Traditional Chinese translation for \(key.rawValue)")
        #expect(LightboxLocalization.hasTranslation(key, language: .japanese), "Missing Japanese translation for \(key.rawValue)")
    }
}

@Test func colorTagNamesAreLocalizedForFilterHelp() async throws {
    #expect(LightboxLocalization.colorTagName("Red", language: .simplifiedChinese) == "红色")
    #expect(LightboxLocalization.colorTagName("Blue", language: .japanese) == "青")
    #expect(LightboxLocalization.filterColorTag("Green", language: .english) == "Filter Green")
    #expect(LightboxLocalization.filterColorTag("Purple", language: .simplifiedChinese) == "筛选紫色标签")
}

@Test func updateCheckerChoosesMainReleaseAsset() async throws {
    let result = try LightboxUpdateChecker.checkResult(
        from: sampleReleaseData(tag: "v1.3.1"),
        currentVersion: "1.3.0"
    )

    guard case let .updateAvailable(version, _, assetURL, digest) = result else {
        Issue.record("Expected update to be available")
        return
    }

    #expect(version == "1.3.1")
    #expect(assetURL.lastPathComponent == "Lightbox-v1.3.1.zip")
    #expect(digest == "sha256:" + String(repeating: "b", count: 64))
}

@Test func updateCheckerRejectsReleaseWithoutExactCompatibleAsset() async throws {
    let json = """
    {
      "tag_name": "v1.3.1",
      "html_url": "https://github.com/a11oydyyy/Lightbox/releases/tag/v1.3.1",
      "assets": [
        {
          "name": "Lightbox-Intel-x86-v1.3.1.zip.sha256",
          "browser_download_url": "https://example.com/Lightbox-Intel-x86-v1.3.1.zip.sha256",
          "digest": "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        }
      ]
    }
    """

    do {
        _ = try LightboxUpdateChecker.checkResult(
            from: try #require(json.data(using: .utf8)),
            currentVersion: "1.3.0"
        )
        Issue.record("Expected an exact compatible asset to be required")
    } catch let error as UpdateError {
        guard case .compatibleAssetMissing = error else {
            Issue.record("Expected compatibleAssetMissing, got \(error)")
            return
        }
    }
}

@Test func updateInstallerValidatesSHA256Digest() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxDigestTest-\(UUID().uuidString)", isDirectory: true)
    let fileURL = root.appendingPathComponent("update.zip")
    defer { try? FileManager.default.removeItem(at: root) }

    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try Data("update".utf8).write(to: fileURL)
    try LightboxUpdateInstaller.validateDigest(
        of: fileURL,
        expectedDigest: "sha256:2937013f2181810606b2a799b05bda2849f3e369a20982a4138f0e0a55984ce4"
    )

    do {
        try LightboxUpdateInstaller.validateDigest(
            of: fileURL,
            expectedDigest: "sha256:" + String(repeating: "0", count: 64)
        )
        Issue.record("Expected a digest mismatch")
    } catch let error as UpdateInstallError {
        guard case .digestMismatch = error else {
            Issue.record("Expected digestMismatch, got \(error)")
            return
        }
    }
}

@Test func updateInstallerValidatesBundleIdentityAndVersion() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxBundleValidationTest-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let validAppURL = try makeTestAppBundle(
        in: root.appendingPathComponent("valid", isDirectory: true),
        identifier: "io.github.a11oydyyy.Lightbox",
        version: "1.4.0"
    )
    try LightboxUpdateInstaller.validateBundleMetadata(
        for: validAppURL,
        currentBundleIdentifier: "io.github.a11oydyyy.Lightbox",
        expectedVersion: "v1.4.0"
    )

    let wrongVersionAppURL = try makeTestAppBundle(
        in: root.appendingPathComponent("wrong-version", isDirectory: true),
        identifier: "io.github.a11oydyyy.Lightbox",
        version: "1.3.4"
    )
    do {
        try LightboxUpdateInstaller.validateBundleMetadata(
            for: wrongVersionAppURL,
            currentBundleIdentifier: "io.github.a11oydyyy.Lightbox",
            expectedVersion: "1.4.0"
        )
        Issue.record("Expected a staged app version mismatch")
    } catch let error as UpdateInstallError {
        guard case .appVersionMismatch = error else {
            Issue.record("Expected appVersionMismatch, got \(error)")
            return
        }
    }
}

@Test func updateInstallScriptRestoresCurrentAppWhenCopyFails() async throws {
    #expect(!LightboxUpdateInstaller.installScript.contains("/usr/bin/xattr"))
    #expect(LightboxUpdateInstaller.installScript.contains(LightboxUpdateHealth.markerArgument))
    #expect(!LightboxUpdateInstaller.installScript.contains("MOVED_CURRENT"))
    #expect(LightboxUpdateInstaller.installScript.contains("NEW_APP_PID=$!"))

    let fileManager = FileManager.default
    let root = fileManager.temporaryDirectory
        .appendingPathComponent("LightboxInstallRollbackTest-\(UUID().uuidString)", isDirectory: true)
    let currentAppURL = root.appendingPathComponent("Lightbox.app", isDirectory: true)
    let markerURL = currentAppURL.appendingPathComponent("marker")
    let missingStagedAppURL = root
        .appendingPathComponent("staging", isDirectory: true)
        .appendingPathComponent("Lightbox.app", isDirectory: true)
    let scriptURL = root.appendingPathComponent("install.sh")
    defer { try? fileManager.removeItem(at: root) }

    try fileManager.createDirectory(at: currentAppURL, withIntermediateDirectories: true)
    try fileManager.createDirectory(
        at: missingStagedAppURL.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try Data("original".utf8).write(to: markerURL)
    try LightboxUpdateInstaller.installScript.write(to: scriptURL, atomically: true, encoding: .utf8)

    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = [scriptURL.path, currentAppURL.path, missingStagedAppURL.path, "99999999"]
    process.standardOutput = Pipe()
    process.standardError = Pipe()
    try process.run()
    process.waitUntilExit()

    #expect(process.terminationStatus != 0)
    #expect(fileManager.fileExists(atPath: markerURL.path))
    #expect(!fileManager.fileExists(atPath: scriptURL.path))
    #expect(!fileManager.fileExists(atPath: missingStagedAppURL.deletingLastPathComponent().path))
    let leftovers = try fileManager.contentsOfDirectory(atPath: root.path)
    #expect(!leftovers.contains { $0.hasPrefix("Lightbox.app.old-") })
}

@Test func updateInstallScriptTerminatesFailedNewAppBeforeRollback() async throws {
    let fileManager = FileManager.default
    let root = fileManager.temporaryDirectory
        .appendingPathComponent("LightboxInstallHealthTimeoutTest-\(UUID().uuidString)", isDirectory: true)
    let currentAppURL = root.appendingPathComponent("Lightbox.app", isDirectory: true)
    let originalMarkerURL = currentAppURL.appendingPathComponent("original")
    let stagingRootURL = root
        .appendingPathComponent("LightboxUpdate-\(UUID().uuidString)", isDirectory: true)
    let stagedAppURL = stagingRootURL.appendingPathComponent("Lightbox.app", isDirectory: true)
    let stagedContentsURL = stagedAppURL.appendingPathComponent("Contents", isDirectory: true)
    let stagedMacOSURL = stagedContentsURL.appendingPathComponent("MacOS", isDirectory: true)
    let stagedExecutableURL = stagedMacOSURL.appendingPathComponent("LightboxTest")
    let launchedPIDURL = root.appendingPathComponent("launched-pid")
    let terminatedURL = root.appendingPathComponent("terminated")
    let scriptURL = root.appendingPathComponent("install.sh")
    defer { try? fileManager.removeItem(at: root) }

    try fileManager.createDirectory(at: currentAppURL, withIntermediateDirectories: true)
    try Data("original".utf8).write(to: originalMarkerURL)
    try fileManager.createDirectory(at: stagedMacOSURL, withIntermediateDirectories: true)
    let info: [String: Any] = [
        "CFBundleExecutable": "LightboxTest",
        "CFBundleIdentifier": "io.github.a11oydyyy.Lightbox",
        "CFBundlePackageType": "APPL"
    ]
    let infoData = try PropertyListSerialization.data(
        fromPropertyList: info,
        format: .xml,
        options: 0
    )
    try infoData.write(to: stagedContentsURL.appendingPathComponent("Info.plist"))
    let executable = """
        #!/bin/sh
        trap '/bin/echo terminated > "\(terminatedURL.path)"; exit 0' TERM
        /bin/echo "$$" > "\(launchedPIDURL.path)"
        while :; do
          /bin/sleep 0.05
        done
        """
    try executable.write(to: stagedExecutableURL, atomically: true, encoding: .utf8)
    try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stagedExecutableURL.path)
    try LightboxUpdateInstaller.installScript.write(to: scriptURL, atomically: true, encoding: .utf8)

    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = [
        scriptURL.path,
        currentAppURL.path,
        stagedAppURL.path,
        "99999999",
        // The stub never reports healthy; the timeout only has to outlast its
        // launch while the rest of the suite loads the machine.
        "60",
        "0.05"
    ]
    process.standardOutput = Pipe()
    let errorPipe = Pipe()
    process.standardError = errorPipe
    try process.run()
    process.waitUntilExit()
    let installerError = String(
        data: errorPipe.fileHandleForReading.readDataToEndOfFile(),
        encoding: .utf8
    ) ?? ""

    #expect(process.terminationStatus != 0)
    #expect(fileManager.fileExists(atPath: originalMarkerURL.path))
    #expect(fileManager.fileExists(atPath: terminatedURL.path), "Installer stderr: \(installerError)")
    let launchedPIDString = try String(contentsOf: launchedPIDURL, encoding: .utf8)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    let launchedPID = try #require(pid_t(launchedPIDString))
    let processCheck = kill(launchedPID, 0)
    let processCheckError = errno
    #expect(processCheck == -1)
    #expect(processCheckError == ESRCH)
    #expect(!fileManager.fileExists(atPath: scriptURL.path))
    #expect(!fileManager.fileExists(atPath: stagingRootURL.path))
    let leftovers = try fileManager.contentsOfDirectory(atPath: root.path)
    #expect(!leftovers.contains { $0.hasPrefix("Lightbox.app.old-") })
}

@Test func updateHealthMarkerOnlyWritesInsidePreparedStagingRoot() async throws {
    let fileManager = FileManager.default
    let stagingRoot = fileManager.temporaryDirectory
        .appendingPathComponent("LightboxUpdate-\(UUID().uuidString)", isDirectory: true)
    let markerURL = stagingRoot.appendingPathComponent("launch-healthy")
    let rejectedRoot = fileManager.temporaryDirectory
        .appendingPathComponent("Untrusted-\(UUID().uuidString)", isDirectory: true)
    let rejectedMarkerURL = rejectedRoot.appendingPathComponent("launch-healthy")
    let symlinkDestination = fileManager.temporaryDirectory
        .appendingPathComponent("LightboxHealthDestination-\(UUID().uuidString)", isDirectory: true)
    let symlinkRoot = fileManager.temporaryDirectory
        .appendingPathComponent("LightboxUpdate-\(UUID().uuidString)", isDirectory: true)
    let symlinkMarkerURL = symlinkRoot.appendingPathComponent("launch-healthy")
    defer {
        try? fileManager.removeItem(at: stagingRoot)
        try? fileManager.removeItem(at: rejectedRoot)
        try? fileManager.removeItem(at: symlinkRoot)
        try? fileManager.removeItem(at: symlinkDestination)
    }

    try fileManager.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
    try fileManager.createDirectory(at: rejectedRoot, withIntermediateDirectories: true)
    try fileManager.createDirectory(at: symlinkDestination, withIntermediateDirectories: true)
    try fileManager.createSymbolicLink(at: symlinkRoot, withDestinationURL: symlinkDestination)

    #expect(LightboxUpdateHealth.isRequested(
        arguments: ["Lightbox", LightboxUpdateHealth.markerArgument, markerURL.path]
    ))
    #expect(LightboxUpdateHealth.recordLaunch(
        arguments: ["Lightbox", LightboxUpdateHealth.markerArgument, markerURL.path]
    ))
    #expect(fileManager.fileExists(atPath: markerURL.path))
    #expect(!LightboxUpdateHealth.recordLaunch(
        arguments: ["Lightbox", LightboxUpdateHealth.markerArgument, rejectedMarkerURL.path]
    ))
    #expect(!fileManager.fileExists(atPath: rejectedMarkerURL.path))
    #expect(!LightboxUpdateHealth.recordLaunch(
        arguments: ["Lightbox", LightboxUpdateHealth.markerArgument, symlinkMarkerURL.path]
    ))
    #expect(!fileManager.fileExists(atPath: symlinkDestination.appendingPathComponent("launch-healthy").path))
}

@Test func updateCheckerComparesSemanticVersionNumbers() async throws {
    #expect(LightboxUpdateChecker.isVersion("1.10.0", newerThan: "1.9.9"))
    #expect(!LightboxUpdateChecker.isVersion("1.3.0", newerThan: "1.3"))
    #expect(!LightboxUpdateChecker.isVersion("v1.3.0", newerThan: "1.3.1"))
}

private func sampleReleaseData(tag: String) throws -> Data {
    let json = """
    {
      "tag_name": "\(tag)",
      "html_url": "https://github.com/a11oydyyy/Lightbox/releases/tag/\(tag)",
      "assets": [
        {
          "name": "Lightbox-Intel-x86-v1.3.1.zip",
          "browser_download_url": "https://github.com/a11oydyyy/Lightbox/releases/download/\(tag)/Lightbox-Intel-x86-v1.3.1.zip",
          "digest": "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        },
        {
          "name": "Lightbox-v1.3.1.zip",
          "browser_download_url": "https://github.com/a11oydyyy/Lightbox/releases/download/\(tag)/Lightbox-v1.3.1.zip",
          "digest": "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        }
      ]
    }
    """

    return try #require(json.data(using: .utf8))
}

private func makeTestAppBundle(in root: URL, identifier: String, version: String) throws -> URL {
    let appURL = root.appendingPathComponent("Lightbox.app", isDirectory: true)
    let contentsURL = appURL.appendingPathComponent("Contents", isDirectory: true)
    try FileManager.default.createDirectory(at: contentsURL, withIntermediateDirectories: true)
    let info: [String: Any] = [
        "CFBundleIdentifier": identifier,
        "CFBundleShortVersionString": version,
        "CFBundlePackageType": "APPL"
    ]
    let data = try PropertyListSerialization.data(
        fromPropertyList: info,
        format: .xml,
        options: 0
    )
    try data.write(to: contentsURL.appendingPathComponent("Info.plist"))
    return appURL
}

@Test func updateCheckerKeepsInstalledVersionWhenAheadOfPublishedRelease() throws {
    let result = try LightboxUpdateChecker.checkResult(
        from: sampleReleaseData(tag: "v1.3.6"), currentVersion: "2.0.0"
    )
    guard case let .upToDate(version, _) = result else {
        Issue.record("A development release must not offer a downgrade")
        return
    }
    #expect(version == "2.0.0")
}

@Test @MainActor func updateAutomaticChecksRespectPreferenceAndDailyInterval() {
    let now = Date(timeIntervalSince1970: 100_000)
    #expect(!LightboxUpdateController.shouldCheckAutomatically(enabled: false, lastAttempt: nil, now: now))
    #expect(LightboxUpdateController.shouldCheckAutomatically(enabled: true, lastAttempt: nil, now: now))
    #expect(!LightboxUpdateController.shouldCheckAutomatically(enabled: true, lastAttempt: now.addingTimeInterval(-60), now: now))
    #expect(LightboxUpdateController.shouldCheckAutomatically(enabled: true, lastAttempt: now.addingTimeInterval(-86400), now: now))
    #expect(LightboxUpdateController.shouldCheckAutomatically(enabled: true, lastAttempt: now.addingTimeInterval(60), now: now))
}

private actor UpdateRequestCounter {
    private(set) var count = 0
    func fetch() async -> LightboxUpdateChecker.CheckResult {
        count += 1
        return .updateAvailable(version: "9.0.0", releaseURL: LightboxUpdateChecker.repositoryURL,
                                assetURL: LightboxUpdateChecker.repositoryURL, digest: "sha256:" + String(repeating: "a", count: 64))
    }
}

@Test @MainActor func updateAutomaticCheckOnlyOffersUpdateAndPersistsThrottle() async throws {
    let suite = "LightboxUpdateTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let counter = UpdateRequestCounter()
    let controller = LightboxUpdateController(defaults: defaults, fetchRelease: { await counter.fetch() })
    let state = makeTestAppState()
    controller.automaticallyChecksForUpdates = false
    await controller.checkAutomatically(appState: state)
    #expect(await counter.count == 0)
    controller.automaticallyChecksForUpdates = true
    await controller.checkAutomatically(appState: state)
    #expect(controller.updateState == .available("9.0.0"))
    #expect(controller.lastChecked != nil)
    await controller.checkAutomatically(appState: state)
    let restored = LightboxUpdateController(defaults: defaults, fetchRelease: { await counter.fetch() })
    await restored.checkAutomatically(appState: state)
    #expect(restored.updateState == .available("9.0.0"))
    #expect(restored.lastChecked == controller.lastChecked)
    #expect(await counter.count == 1)
    restored.automaticallyChecksForUpdates = false
    #expect(!LightboxUpdateController(defaults: defaults).automaticallyChecksForUpdates)
}

@Test func traditionalChineseResolvesSystemLocalesAndTerminology() {
    for identifier in ["zh-Hant", "zh-TW", "zh_HK", "zh-MO", "zh-Hant-US"] {
        #expect(LightboxLanguage.resolveSystemLanguage(identifier: identifier) == .traditionalChinese)
    }
    for identifier in ["zh-Hans", "zh-CN", "zh-Hans-HK", "zh-SG"] {
        #expect(LightboxLanguage.resolveSystemLanguage(identifier: identifier) == .simplifiedChinese)
    }
    #expect(LightboxLocalization.text(.includeSubfolders, language: .traditionalChinese) == "包含子資料夾")
    #expect(LightboxLocalization.text(.traditionalChinese, language: .english) == "繁體中文")
    #expect(LightboxLocalization.selectedCount(2, language: .traditionalChinese) == "已選取 2 個項目")
    #expect(LightboxLocalization.colorTagName("Red", language: .traditionalChinese) == "紅色")
}
