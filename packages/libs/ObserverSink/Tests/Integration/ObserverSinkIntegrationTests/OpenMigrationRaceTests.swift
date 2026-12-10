import Foundation
import Testing
import ObserverSink

@Suite("Monitoring migration concurrent opens")
struct OpenMigrationRaceTests {
    @Test(arguments: ["default", "user", "unknown"])
    func openPreservesConcurrentOptOut(source: String) async throws {
        for round in 0..<(source == "default" ? 50 : 1) {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("observer-migration-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let url = directory.appendingPathComponent("stats.sqlite")
            let writer = try StatsStore(url: url)
            try await writer.open()
            try setMigrationRows(at: url, source: source)

            if source == "default" {
                let opener = try StatsStore(url: url)
                async let opening: Void = opener.open()
                async let disabling: Void = writer.setMonitoringEnabled(false)
                try await opening
                try await disabling
                await opener.close()
            } else {
                let stores = try (0..<4).map { _ in try StatsStore(url: url) }
                try await withThrowingTaskGroup(of: Void.self) { group in
                    for store in stores {
                        group.addTask {
                            try await store.open()
                            await store.close()
                        }
                    }
                    try await group.waitForAll()
                }
            }
            await writer.close()
            let rows = try migrationRows(at: url)
            #expect(rows["monitoring"] == "0", "source \(source), round \(round)")
            #expect(rows["monitoring_source"] == (source == "default" ? "user" : source),
                    "source \(source), round \(round)")
        }
    }
}
