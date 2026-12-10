//! `Pool::open_connection`: one new connection, TLS by the effective sslmode, search_path pinned.

use super::*;

impl Pool {
    /// Open one new connection and pin its search_path to the estate schema.
    /// When `ensure_schema` is set the schema is first created if absent
    /// (see `ensure_estate_schema`). Caller must hold no lock when calling
    /// this (it does real I/O).
    ///
    /// # TLS transport selection
    ///
    /// The effective sslmode is `max(env_rank, dsn_rank)`, computed by
    /// `effective_sslmode` in `postgres_tls/effective_sslmode.rs`. This enforces a strict
    /// no-downgrade rule: the env var (`ARIA_MCP_POSTGRES_TLS`) may raise
    /// security above what the DSN specifies, but it can never lower an
    /// operator-specified `sslmode=require` or stronger to `prefer`/`disable`.
    ///
    /// Transport selection follows the **effective** mode, not the raw env mode:
    /// - effective `disable` → `NoTls` (plaintext only — loopback/Unix-socket)
    /// - effective anything else → `MakeTlsConnector` (platform TLS via
    ///   `native-tls`; the `sslmode=` in the connection string instructs the
    ///   `postgres` crate on the exact policy — optional/mandatory/cert-verified).
    ///
    /// An operator-specified `sslmode=require` in the DSN stays `require` (TLS
    /// connector, no plaintext fallback) when the env var is absent; the effective
    /// mode is never weaker than the DSN's.
    ///
    /// Transport is `postgres-native-tls = "0.5"` (C-1 exception approved:
    /// `the Rust PostgreSQL TLS seam`). It wraps the
    /// platform TLS stack (Security.framework / SChannel / OpenSSL) rather
    /// than bundling a cryptographic implementation.
    pub(super) fn open_connection(conn_str: &str, schema: &str, ensure_schema: bool) -> StorageResult<Client> {
        let env_mode = PostgresTlsMode::from_env();
        // Compute the effective sslmode: max(env rank, DSN rank).
        // Returns the (possibly-rewritten) connection string and whether to
        // use a TLS connector. The DSN is the security floor — never overwrite
        // a stronger operator-specified sslmode with a weaker env default.
        let (effective_conn_str, use_tls) = effective_sslmode(conn_str, env_mode);
        let config = parse_connection_string(&effective_conn_str)?;

        let mut client = if !use_tls {
            // Effective mode is disable — plaintext connection. Appropriate only
            // for loopback or Unix-socket connections where the OS provides
            // equivalent process isolation to TLS. Note: this path is reached
            // ONLY when the effective mode (max of env + DSN) is disable; if the
            // DSN specifies require or higher, effective_sslmode returns use_tls=true
            // even when env=disable, preventing a plaintext downgrade.
            config.connect(NoTls).map_err(|e| StorageError::BackendError {
                underlying: format!("postgres connect: {e}"),
            })?
        } else {
            // Effective mode is prefer, allow, require, verify-ca, or verify-full.
            // Supply a TLS-capable connector; the sslmode= in the connection string
            // instructs the postgres crate on the exact policy (optional fallback vs
            // mandatory vs certificate-verified). One connector handles all TLS
            // levels — the policy enforcement comes from the sslmode= parameter.
            let connector = build_tls_connector()?;
            config.connect(connector).map_err(|e| StorageError::BackendError {
                underlying: format!("postgres connect (TLS): {e}"),
            })?
        };
        if ensure_schema {
            ensure_estate_schema(&mut client, schema)?;
        }
        // Pin search_path to the estate schema so all DDL and DML target the
        // estate's tables. `public` stays on the path so shared extensions
        // (e.g. pgvector) resolve. `schema` is the crate constant, never
        // caller input, so quoting it is enough.
        client
            .batch_execute(&format!("SET search_path TO {}, public;", quote_identifier(schema)))
            .map_err(|e| StorageError::BackendError {
                underlying: format!("schema setup: {e}"),
            })?;
        Ok(client)
    }
}
