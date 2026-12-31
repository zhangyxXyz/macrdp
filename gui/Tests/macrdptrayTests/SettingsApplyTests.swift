import XCTest
import Combine
import ConfigSupport
@testable import macrdptray

final class SettingsApplyTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var url: URL { directory.appendingPathComponent("config.env") }
    private let original = Data("# local\nA=0\n".utf8)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        try original.write(to: url)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    func testRestartKeepsNewEditsAndBlocksDuplicateSubmissions() throws {
        let controller = AppController()
        let model = SettingsModel(controller: controller, sample: ["A": "0"])
        let release = DispatchSemaphore(value: 0)
        let done = expectation(description: "restart finished")
        var restarts = 0
        let operation = SettingsApply(url: url, pid: { XCTAssertFalse(Thread.isMainThread); return 10 },
            validate: { _ in try ConfigValidation(data: Data(#"{"schema_version":1,"ok":true,"config_revision":"a"}"#.utf8)) },
            restart: {
                restarts += 1
                XCTAssertFalse(Thread.isMainThread)
                XCTAssertEqual(release.wait(timeout: .now() + 5), .success)
                return .ready
            })
        let restart = model.$isRestarting.filter { $0 }.sink { _ in
            XCTAssertTrue(Thread.isMainThread)
            model.draft["A"] = "2"
            model.draft["EXTRA_FLAGS"] = "--fps 40"
            model.apply(using: operation, expected: self.original)
            release.signal()
        }
        let completion = model.$isApplying.dropFirst().filter { !$0 }.sink { _ in done.fulfill() }
        defer { restart.cancel(); completion.cancel() }
        model.draft["A"] = "1"
        model.apply(using: operation, expected: original)
        model.apply(using: operation, expected: original)
        wait(for: [done], timeout: 10)
        XCTAssertEqual(restarts, 1)
        XCTAssertEqual(model.saved, ["A": "1"])
        XCTAssertEqual(model.draft, ["A": "2", "EXTRA_FLAGS": "--fps 40"])
        XCTAssertTrue(model.isDirty)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "# local\nA=1\n")
    }

    func testInvalidDraftCannotRestartOrOverwriteConfiguration() throws {
        let controller = AppController()
        let model = SettingsModel(controller: controller, sample: ["A": "0"])
        let done = expectation(description: "save rejected")
        let completion = model.$isApplying.dropFirst().filter { !$0 }.sink { _ in done.fulfill() }
        defer { completion.cancel() }
        model.draft["A"] = "1\n"
        model.apply(using: SettingsApply(url: url, pid: { 10 },
            validate: { _ in XCTFail(); throw ConfigError.externalChange },
            restart: { XCTFail(); return .ready }), expected: original)
        wait(for: [done], timeout: 5)
        XCTAssertNotNil(model.applyError)
        XCTAssertEqual(model.draft["A"], "1\n")
        XCTAssertTrue(model.isDirty)
        XCTAssertEqual(try Data(contentsOf: url), original)
    }

    func testWarningAcceptanceIsScopedToSubmittedDraft() throws {
        let controller = AppController()
        let model = SettingsModel(controller: controller, sample: ["A": "0"])
        let stopped = SettingsApply(url: url, pid: { nil }, validate: { _ in
            try ConfigValidation(data: Data(#"{"schema_version":1,"ok":true,"config_revision":"b","warnings":["Confirm"]}"#.utf8))
        }, restart: { XCTFail(); return .ready })
        func save(accept: Bool) {
            let done = expectation(description: "save completed")
            let completion = model.$isApplying.dropFirst().filter { !$0 }.sink { _ in done.fulfill() }
            defer { completion.cancel() }
            model.apply(using: stopped, expected: original, acceptWarnings: accept)
            wait(for: [done], timeout: 5)
        }
        model.draft["A"] = "1"
        save(accept: false)
        XCTAssertEqual(model.reviewWarnings, ["Confirm"])
        model.draft["A"] = "2"
        save(accept: true)
        XCTAssertEqual(try Data(contentsOf: url), original)
        XCTAssertEqual(model.reviewWarnings, ["Confirm"])
        save(accept: true)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "# local\nA=2\n")
        XCTAssertFalse(model.isDirty)
        XCTAssertTrue(model.reviewWarnings.isEmpty)
    }
}
