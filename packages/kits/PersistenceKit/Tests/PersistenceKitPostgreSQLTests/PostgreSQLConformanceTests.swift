// PostgreSQLConformanceTests.swift
// Live on POSTGRES_TEST_URL. The run gets one database of its own
// (`.freshPostgreSQLDatabase`, which settles the skip-or-fail rule when there
// is no server). On PostgreSQL one database is one estate, and the runner's
// groups reuse kit IDs and table names and expect an empty estate, so each
// factory call closes the storage before it and drops non-system schemas
// except `public` (`ResettingEstate.reset`), so the next storage opens with
// an empty estate without creating a database per call.

import Testing
import Foundation
import PersistenceKit
@testable import PersistenceKitPostgreSQL
import PersistenceKitPostgreSQLTestSupport
import PersistenceKitConformance

struct PostgreSQLConformanceTests {
    // slow: 19 factory calls, each a schema reset and the open of an empty estate, then the group's own round
    // trips, the vector group's 1,001 single-row inserts among them.
    @Test(.freshPostgreSQLDatabase) func allFixtures() async throws {
        let estate = ResettingEstate(url: try #require(PostgreSQLTestDatabase.url))
        let runner = ConformanceRunner(backendName: "PostgreSQL", marker: { storage, change in
            guard let storage = storage as? PostgreSQLStorage else {
                Issue.record("Unexpected conformance backend")
                return
            }
            storage.backend.observerRegistry.deliver(.row(change))
        }) {
            try await estate.next()
        }
        do {
            try await runner.runAll()
        } catch {
            await estate.close()
            throw error
        }
        await estate.close()
    }
}

/// One database handed out as a fresh empty estate on every `next()`.
private actor ResettingEstate {
    /// Drops every schema but `public`, `information_schema` and the `pg_`
    /// system ones: the estate schema, the archive schema and any other an
    /// open or a custom migration made. The Rust twin runs the same statement.
    static let reset = """
        DO $$ DECLARE s text; BEGIN \
        FOR s IN SELECT nspname FROM pg_namespace \
        WHERE nspname !~ '^pg_' AND nspname NOT IN ('public', 'information_schema') \
        LOOP EXECUTE format('DROP SCHEMA %I CASCADE', s); END LOOP; END $$
        """

    private let url: String
    private var current: PostgreSQLStorage?

    init(url: String) {
        self.url = url
    }

    /// Close the storage handed out last (a group may have left its close
    /// running unawaited), reset the database, and return a new storage on it.
    func next() async throws -> PostgreSQLStorage {
        await close()
        _ = try await PostgreSQLTestDatabase.strings(Self.reset, in: url)
        let storage = PostgreSQLStorage(configuration: EstateConfiguration(
            estateID: UUID(), backend: .postgresql(connectionString: url, poolSize: 2)))
        current = storage
        return storage
    }

    /// Close the storage handed out last, if any.
    func close() async {
        await current?.close()
        current = nil
    }
}
