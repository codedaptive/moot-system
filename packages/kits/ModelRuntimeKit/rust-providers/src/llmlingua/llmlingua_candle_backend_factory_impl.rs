use super::*;

impl LLMLinguaCandleBackendFactory {
    /// Factory that loads the LLMLingua-2 Candle weights onto `device`, used as given: no
    /// availability probe runs here. `load` builds the weights on this device, and the backend
    /// keeps it for inference.
    pub fn on_device(device: Device) -> Self { Self { device } }
}
