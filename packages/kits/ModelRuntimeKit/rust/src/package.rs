use serde::{Deserialize, Serialize};
use std::{collections::BTreeSet, fs::File, io::Read, path::Path};
use sha2::{Digest,Sha256};

mod model_locations;

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum RuntimeFailure {
    UnsupportedPackage, AssetMismatch, UnavailableBackend, ResourceDenied,
    Cancelled, DeadlineExceeded, InferenceFailed, RequestLimitExceeded, MalformedOutput,
    /// The request text or a label text holds a marker string the backend's
    /// prompt grammar reserves (for GLiClass: `<<LABEL>>`, `<<SEP>>`, `[CLS]`,
    /// `[SEP]`). The request is refused before tokenization.
    ReservedMarker,
}
// Prints the wire name (the Swift case name, e.g. `resourceDenied`): the same text as
// `runtime_failure_name` and Swift's `String(describing:)`. Debug keeps the Rust variant name.
impl std::fmt::Display for RuntimeFailure {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(crate::protocol::runtime_failure_name(self))
    }
}
impl std::error::Error for RuntimeFailure {}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all="snake_case")]
pub enum RuntimeHostPolicy { Inline, Worker }
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all="snake_case")]
pub enum RuntimePriority { Foreground, Background }

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all="camelCase")]
pub struct ModelAsset { pub name: String, pub path: String, pub sha256: String, pub bytes: i64 }
impl ModelAsset {
    /// Builds an asset from its name, path (expected absolute), lowercase hex SHA-256 digest, and size in bytes.
    /// The fields are stored as given; nothing is checked here. `validate_identity` and `validate_assets` perform the checks.
    pub fn new(name: impl Into<String>, path: impl Into<String>, sha256: impl Into<String>, bytes: i64) -> Self {
        Self { name:name.into(),path:path.into(),sha256:sha256.into(),bytes }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all="camelCase")]
pub struct ModelPackageDescriptor {
    #[serde(rename="packageID")]
    pub package_id: String, pub checkpoint_revision: String, pub assets: Vec<ModelAsset>,
    pub tokenizer_hash: String, pub architecture: String, pub precision: String,
    #[serde(rename="backendABI")]
    pub backend_abi: String, pub adapter_version: String,
    pub supported_task_kinds: BTreeSet<String>, pub languages: BTreeSet<String>,
    pub input_limit: usize, pub output_limit: usize,
    pub installed_bytes: i64, pub estimated_peak_bytes: i64,
}
impl ModelPackageDescriptor {
    /// Returns the package identity: the `raw_digest` of the descriptor's JSON with the `packageID` key omitted and `assets` replaced by entries sorted by name, each reduced to `name`, `sha256` and `bytes`.
    /// Asset paths are left out of the identity. Returns `UnsupportedPackage` if serialization fails.
    pub fn derived_package_id(&self) -> Result<String,RuntimeFailure> {
        let mut value = serde_json::to_value(self).map_err(|_|RuntimeFailure::UnsupportedPackage)?;
        let object = value.as_object_mut().ok_or(RuntimeFailure::UnsupportedPackage)?;
        object.remove("packageID");
        object.remove("packageId");
        let mut assets = self.assets.clone(); assets.sort_by(|a,b|a.name.cmp(&b.name));
        let identity_assets:Vec<_>=assets.iter().map(|asset|serde_json::json!({
            "name":asset.name,"sha256":asset.sha256,"bytes":asset.bytes
        })).collect();
        object.insert("assets".into(),serde_json::Value::Array(identity_assets));
        let bytes = serde_json::to_vec(&value).map_err(|_|RuntimeFailure::UnsupportedPackage)?;
        Ok(raw_digest(&bytes))
    }
    /// Checks the descriptor's internal consistency; any failure returns `UnsupportedPackage`.
    /// Requires non-empty `checkpoint_revision`, `architecture`, `precision`, `backend_abi`, `adapter_version` and `supported_task_kinds`; `input_limit` and `estimated_peak_bytes` above zero; `installed_bytes` not negative.
    /// Also requires unique asset names, non-empty asset names, absolute asset paths, asset `bytes` not negative, lowercase hex SHA-256 digests, asset sizes summing (checked; overflow fails) to `installed_bytes`, an empty or lowercase hex `tokenizer_hash`, and `package_id` equal to `derived_package_id()`.
    pub fn validate_identity(&self) -> Result<(),RuntimeFailure> {
        if self.checkpoint_revision.is_empty() || self.architecture.is_empty() || self.precision.is_empty()
            || self.backend_abi.is_empty() || self.adapter_version.is_empty() || self.supported_task_kinds.is_empty()
            || self.input_limit == 0 || self.estimated_peak_bytes <= 0 || self.installed_bytes < 0
            || self.assets.iter().map(|asset|&asset.name).collect::<BTreeSet<_>>().len()!=self.assets.len()
            || self.assets.iter().any(|asset| asset.name.is_empty() || !Path::new(&asset.path).is_absolute()
                || asset.bytes < 0 || !is_digest(&asset.sha256))
            || self.assets.iter().try_fold(0i64,|sum,asset|sum.checked_add(asset.bytes))!=Some(self.installed_bytes)
            || (!self.tokenizer_hash.is_empty() && !is_digest(&self.tokenizer_hash))
            || self.package_id != self.derived_package_id()? { return Err(RuntimeFailure::UnsupportedPackage); }
        Ok(())
    }
    /// Runs `validate_identity`, then reads each asset file at its `path` and checks its size and SHA-256 against the asset. Failure of `validate_identity` returns `UnsupportedPackage`.
    /// Files are streamed in 1 MiB chunks and reading stops with `AssetMismatch` as soon as a file exceeds the declared `bytes`. A file that cannot be opened or read, or whose size or digest differs, returns `AssetMismatch`.
    /// If `tokenizer_hash` is non-empty, some asset whose name contains "tokenizer" (ASCII case-insensitive) must carry that digest, otherwise `AssetMismatch`.
    pub fn validate_assets(&self) -> Result<(),RuntimeFailure> {
        self.validate_identity()?;
        for asset in &self.assets {
            let mut file=File::open(&asset.path).map_err(|_|RuntimeFailure::AssetMismatch)?;
            let mut count=0i64;let mut hasher=Sha256::new();let mut buffer=[0u8;1<<20];
            loop {
                let n=file.read(&mut buffer).map_err(|_|RuntimeFailure::AssetMismatch)?;
                if n==0 {break;}
                count+=n as i64;
                if count>asset.bytes {return Err(RuntimeFailure::AssetMismatch);}
                hasher.update(&buffer[..n]);
            }
            let digest:String=hasher.finalize().iter().map(|b|format!("{b:02x}")).collect();
            if count != asset.bytes || digest!=asset.sha256 { return Err(RuntimeFailure::AssetMismatch); }
        }
        if !self.tokenizer_hash.is_empty() && !self.assets.iter().any(|asset|
            asset.name.to_ascii_lowercase().contains("tokenizer") && asset.sha256==self.tokenizer_hash) {
            return Err(RuntimeFailure::AssetMismatch);
        }
        Ok(())
    }
}
fn is_digest(value:&str)->bool { value.len()==64 && value.bytes().all(|b|b.is_ascii_digit()||(b'a'..=b'f').contains(&b)) }
/// Returns the SHA-256 digest of `bytes` as 64 lowercase hex characters, computed by `substrate_kernel::sha256::hash`.
pub fn raw_digest(bytes:&[u8])->String {
    substrate_kernel::sha256::hash(bytes).iter().map(|b|format!("{b:02x}")).collect()
}
