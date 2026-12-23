import XCTest
@testable import PureMac

final class SimulatorRuntimeSupportTests: XCTestCase {

    func testResetRowsIncludeRunningAndShutDownDevicesButNeverUnavailableOrTransitionalDevices() throws {
        let json = """
        {"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-3":[
            {"udid":"11111111-1111-1111-1111-111111111111","name":"iPhone 18 Pro","isAvailable":true,"state":"Shutdown","dataPathSize":12000},
            {"udid":"22222222-2222-2222-2222-222222222222","name":"Running","isAvailable":true,"state":"Booted"},
            {"udid":"33333333-3333-3333-3333-333333333333","name":"Unavailable","isAvailable":false,"state":"Shutdown"},
            {"udid":"all","name":"Invalid","isAvailable":true,"state":"Shutdown"},
            {"udid":"44444444-4444-4444-4444-444444444444","name":"Changing","isAvailable":true,"state":"Shutting Down"}
        ]}}
        """
        let list = try JSONDecoder().decode(SimulatorResetSupport.DeviceList.self, from: Data(json.utf8))
        let rows = SimulatorResetSupport.makeCleanableItems(from: list)
        let item = try XCTUnwrap(rows.first { $0.simulatorResetID?.uuidString == "11111111-1111-1111-1111-111111111111" })
        let running = try XCTUnwrap(rows.first { $0.simulatorResetID?.uuidString == "22222222-2222-2222-2222-222222222222" })
        XCTAssertEqual(rows.count, 2)
        XCTAssertFalse(running.isSelected)
        XCTAssertTrue(running.selectOnlyByHand)
        XCTAssertTrue(item.name.contains("iPhone 18 Pro"))
        XCTAssertTrue(item.name.contains("iOS 27.3"))
        XCTAssertEqual(item.size, 12_000)
        XCTAssertEqual(item.category, .xcodeJunk)
        XCTAssertFalse(item.isSelected)
        XCTAssertTrue(item.selectOnlyByHand)
        XCTAssertTrue(item.isActionItem)
        XCTAssertNil(item.simctlRuntimeIdentifier)
        XCTAssertEqual(item.simulatorResetID?.uuidString, "11111111-1111-1111-1111-111111111111")
        XCTAssertEqual(CleanupOperation(item), .simulatorReset)
    }

    func testEraseTargetsOnlyReviewedDeviceAndMeasuresSizeChange() async throws {
        let id = UUID()
        var commands: [[String]] = []
        let freed = try await SimulatorResetSupport.erase(id: id) { args, _ in
            commands.append(args)
            switch commands.count {
            case 1: return self.deviceListOutput(id: id, size: 12_000)
            case 2: return .init(stdout: Data(), stderr: Data(), status: 0)
            default: return self.deviceListOutput(id: id, size: 2_000)
            }
        }
        let list = ["list", "devices", "available", "-j"]
        XCTAssertEqual(commands, [list, ["erase", id.uuidString], list])
        XCTAssertEqual(freed, 10_000)
    }

    func testEraseShutsDownOnlyTheSelectedRunningDeviceBeforeErasing() async throws {
        let id = UUID()
        var commands: [[String]] = []
        let freed = try await SimulatorResetSupport.erase(id: id) { args, _ in
            commands.append(args)
            switch commands.count {
            case 1: return self.deviceListOutput(id: id, state: "Booted", size: 12_000)
            case 3: return self.deviceListOutput(id: id, size: 12_000)
            case 5: return self.deviceListOutput(id: id, size: 2_000)
            default: return .init(stdout: Data(), stderr: Data(), status: 0)
            }
        }
        let list = ["list", "devices", "available", "-j"]
        XCTAssertEqual(commands, [list, ["shutdown", id.uuidString], list, ["erase", id.uuidString], list])
        XCTAssertEqual(freed, 10_000)
    }

    func testEraseDoesNotRunIfShutdownFailsOrTheDeviceIsStillRunning() async {
        let id = UUID()
        let list = ["list", "devices", "available", "-j"]
        for shutdownStatus: Int32 in [0, 1] {
            var commands: [[String]] = []
            do {
                _ = try await SimulatorResetSupport.erase(id: id) { args, _ in
                    commands.append(args)
                    return args.first == "list" ? self.deviceListOutput(id: id, state: "Booted", size: 12_000)
                        : .init(stdout: Data(), stderr: Data(), status: shutdownStatus)
                }
                XCTFail("The simulator was still running after shutdown")
            } catch {
                let expected = [list, ["shutdown", id.uuidString]] + (shutdownStatus == 0 ? [list] : [])
                XCTAssertEqual(commands, expected)
            }
        }
    }

    func testMissingSimctlSizeFallsBackToMeasuringDeviceDataDirectory() throws {
        let id = UUID()
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(id.uuidString)
        let directory = parent.appendingPathComponent("data")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }
        let device = SimulatorResetSupport.Device(udid: id.uuidString, name: "Fixture", state: "Shutdown",
                                                   isAvailable: true, dataPath: directory.path, dataPathSize: nil)
        XCTAssertEqual(device.dataSize, 0)
        try Data(repeating: 1, count: 8_192).write(to: directory.appendingPathComponent("payload"))
        XCTAssertGreaterThan(try XCTUnwrap(device.dataSize), 0)
    }

    func testFailedEraseIsNotReportedAsSuccess() async {
        let id = UUID()
        var commands: [[String]] = []
        do {
            _ = try await SimulatorResetSupport.erase(id: id) { args, _ in
                commands.append(args)
                return args.first == "list" ? self.deviceListOutput(id: id, size: 12_000)
                    : .init(stdout: Data(), stderr: Data("Device is busy".utf8), status: 1)
            }
            XCTFail("Nonzero exit status must be surfaced as an error")
        } catch {
            XCTAssertEqual(commands, [["list", "devices", "available", "-j"], ["erase", id.uuidString]])
        }
    }

    func testCleaningEngineRejectsUnreviewedAndNonUUIDResetTargets() async {
        let prefix = CleanableItem.simctlResetPathPrefix
        let unreviewed = CleanableItem(name: "Unreviewed", path: prefix + UUID().uuidString,
                                       size: 100, category: .xcodeJunk, isSelected: false, lastModified: nil)
        let invalid = CleanableItem(name: "Invalid", path: prefix + "all",
                                    size: 100, category: .xcodeJunk, isSelected: false, lastModified: nil)
        let reviewedInvalid = CleanupSelection(items: [invalid]).items[0]
        let result = await CleaningEngine().cleanItems([unreviewed, reviewedInvalid]) { _ in }
        XCTAssertEqual(result.itemsCleaned, 0)
        XCTAssertEqual(result.receiptRows.map(\.disposition), [.failed, .failed])
    }

    private func deviceListOutput(id: UUID, state: String = "Shutdown", size: Int64) -> BrewProcessOutput {
        let json = """
        {"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-3":[
            {"udid":"\(id.uuidString)","name":"iPhone 18 Pro","isAvailable":true,"state":"\(state)","dataPathSize":\(size)}
        ]}}
        """
        return .init(stdout: Data(json.utf8), stderr: Data(), status: 0)
    }

    // MARK: - JSON list parsing

    func testParseRuntimeListJSONExtractsFieldsAndSortsBySizeDescending() throws {
        let json = """
        {
          "small-id": {
            "identifier": "11111111-1111-1111-1111-111111111111",
            "version": "18.5",
            "build": "22F77",
            "platformIdentifier": "com.apple.platform.iphonesimulator",
            "sizeBytes": 1000,
            "deletable": true,
            "lastUsedAt": "2026-08-05T18:46:32Z"
          },
          "large-id": {
            "identifier": "22222222-2222-2222-2222-222222222222",
            "version": "26.5",
            "build": "23F77",
            "platformIdentifier": "com.apple.platform.iphonesimulator",
            "sizeBytes": 9000,
            "deletable": false
          }
        }
        """

        let runtimes = try XCTUnwrap(SimulatorRuntimeSupport.parseRuntimeListJSON(json))
        XCTAssertEqual(runtimes.count, 2)
        XCTAssertEqual(runtimes[0].identifier, "22222222-2222-2222-2222-222222222222")
        XCTAssertEqual(runtimes[0].displayName, "iOS 26.5 (23F77)")
        XCTAssertEqual(runtimes[0].sizeBytes, 9000)
        XCTAssertFalse(runtimes[0].deletable)
        XCTAssertNil(runtimes[0].lastUsedAt)

        XCTAssertEqual(runtimes[1].identifier, "11111111-1111-1111-1111-111111111111")
        XCTAssertEqual(runtimes[1].displayName, "iOS 18.5 (22F77)")
        XCTAssertEqual(runtimes[1].sizeBytes, 1000)
        XCTAssertTrue(runtimes[1].deletable)
        XCTAssertNotNil(runtimes[1].lastUsedAt)
    }

    func testParseRuntimeListJSONReturnsNilForEmptyOrInvalidPayload() {
        XCTAssertNil(SimulatorRuntimeSupport.parseRuntimeListJSON(""))
        XCTAssertNil(SimulatorRuntimeSupport.parseRuntimeListJSON("   "))
        XCTAssertNil(SimulatorRuntimeSupport.parseRuntimeListJSON("not-json"))
        XCTAssertNil(SimulatorRuntimeSupport.parseRuntimeListJSON("[]"))
        XCTAssertNil(SimulatorRuntimeSupport.parseRuntimeListJSON("\"string\""))
    }

    func testParseRuntimeListJSONFallsBackToDictionaryKeyAsIdentifier() throws {
        let json = """
        {
          "ABCDEF01-2345-6789-ABCD-EF0123456789": {
            "version": "2.0",
            "build": "22N318",
            "platformIdentifier": "com.apple.platform.xrsimulator",
            "sizeBytes": 50
          }
        }
        """
        let runtimes = try XCTUnwrap(SimulatorRuntimeSupport.parseRuntimeListJSON(json))
        XCTAssertEqual(runtimes.count, 1)
        XCTAssertEqual(runtimes[0].identifier, "ABCDEF01-2345-6789-ABCD-EF0123456789")
        XCTAssertEqual(runtimes[0].displayName, "visionOS 2.0 (22N318)")
        XCTAssertTrue(runtimes[0].deletable) // default when key absent
    }

    func testPlatformNameMapping() {
        XCTAssertEqual(
            SimulatorRuntimeSupport.platformName(from: "com.apple.platform.iphonesimulator"),
            "iOS"
        )
        XCTAssertEqual(
            SimulatorRuntimeSupport.platformName(from: "com.apple.platform.watchsimulator"),
            "watchOS"
        )
        XCTAssertEqual(
            SimulatorRuntimeSupport.platformName(from: "com.apple.platform.appletvsimulator"),
            "tvOS"
        )
        XCTAssertEqual(
            SimulatorRuntimeSupport.platformName(from: "com.apple.platform.xrsimulator"),
            "visionOS"
        )
        XCTAssertNil(SimulatorRuntimeSupport.platformName(from: nil))
        XCTAssertNil(SimulatorRuntimeSupport.platformName(from: "com.apple.platform.unknown"))
    }

    // MARK: - Selection policy (Smart Scan)

    func testMakeCleanableItemsNeverAutoSelectsRuntimeDownloads() {
        let runtimes = [
            SimulatorRuntimeSupport.RuntimeInfo(
                identifier: "deletable",
                displayName: "iOS 17.0 (21A)",
                sizeBytes: 100,
                deletable: true,
                lastUsedAt: nil
            ),
            SimulatorRuntimeSupport.RuntimeInfo(
                identifier: "locked",
                displayName: "iOS 16.0 (20A)",
                sizeBytes: 200,
                deletable: false,
                lastUsedAt: nil
            ),
            SimulatorRuntimeSupport.RuntimeInfo(
                identifier: "zero",
                displayName: "iOS 0",
                sizeBytes: 0,
                deletable: true,
                lastUsedAt: nil
            )
        ]

        let items = SimulatorRuntimeSupport.makeCleanableItems(from: runtimes)

        XCTAssertEqual(items.count, 2) // zero-size dropped

        let byID = Dictionary(uniqueKeysWithValues: items.map {
            ($0.simctlRuntimeIdentifier ?? "", $0)
        })

        XCTAssertEqual(byID["deletable"]?.name, "iOS 17.0 (21A)")
        XCTAssertEqual(byID["deletable"]?.isSelected, false)
        XCTAssertEqual(byID["deletable"]?.category, .xcodeJunk)
        XCTAssertTrue(byID["deletable"]?.isActionItem == true)
        XCTAssertEqual(byID["locked"]?.isSelected, false)
        XCTAssertNil(byID["zero"])
    }

    // MARK: - CleanableItem path helpers

    func testSimctlRuntimePathHelpers() {
        let item = CleanableItem(
            name: "iOS 18.5",
            path: CleanableItem.simctlRuntimePathPrefix + "F666EEDE-1029-48D9-BCAB-CF0E12B1D632",
            size: 1,
            category: .xcodeJunk,
            isSelected: false,
            lastModified: nil
        )
        XCTAssertTrue(item.isActionItem)
        XCTAssertEqual(item.simctlRuntimeIdentifier, "F666EEDE-1029-48D9-BCAB-CF0E12B1D632")

        let fileItem = CleanableItem(
            name: "DerivedData",
            path: "/Users/test/Library/Developer/Xcode/DerivedData",
            size: 1,
            category: .xcodeJunk,
            isSelected: true,
            lastModified: nil
        )
        XCTAssertFalse(fileItem.isActionItem)
        XCTAssertNil(fileItem.simctlRuntimeIdentifier)

        let dockerPrune = CleanableItem(
            name: "Docker prune",
            path: "",
            size: 1,
            category: .dockerCache,
            isSelected: false,
            lastModified: nil
        )
        XCTAssertTrue(dockerPrune.isActionItem)
        XCTAssertNil(dockerPrune.simctlRuntimeIdentifier)
    }

    // MARK: - Missing developer tools

    func testIsXcrunAvailableUsesXcodeSelectStatus() {
        XCTAssertFalse(SimulatorRuntimeSupport.isXcrunAvailable { path, arguments in
            XCTAssertEqual(path, SimulatorRuntimeSupport.xcodeSelectPath)
            XCTAssertEqual(arguments, ["-p"])
            return 2
        })
        XCTAssertTrue(SimulatorRuntimeSupport.isXcrunAvailable { _, _ in 0 })
    }

    func testRunXcrunReturnsFriendlyErrorWhenDeveloperToolsMissing() {
        let result = SimulatorRuntimeSupport.runXcrun(
            ["simctl", "runtime", "list", "-j"],
            availabilityCheck: { false }
        )
        XCTAssertEqual(result.status, -1)
        XCTAssertTrue(result.stdout.isEmpty)
        XCTAssertEqual(result.stderr, SimulatorRuntimeSupport.missingXcrunMessage)
    }

    func testDeleteSimulatorRuntimeReportsMissingXcrun() async {
        let result = SimulatorRuntimeSupport.runXcrun(
            ["simctl", "runtime", "delete", "deadbeef"],
            availabilityCheck: { false }
        )
        XCTAssertEqual(result.status, -1)
        XCTAssertEqual(result.stderr, SimulatorRuntimeSupport.missingXcrunMessage)
    }
}
