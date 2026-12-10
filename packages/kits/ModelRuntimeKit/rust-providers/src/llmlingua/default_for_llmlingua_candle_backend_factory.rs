use super::*;

impl Default for LLMLinguaCandleBackendFactory {
    fn default() -> Self {
        #[cfg(target_os="macos")]
        if let Ok(device) = Device::new_metal(0) { return Self { device }; }
        Self { device: Device::Cpu }
    }
}
