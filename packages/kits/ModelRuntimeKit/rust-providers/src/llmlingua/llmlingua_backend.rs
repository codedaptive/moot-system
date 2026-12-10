use super::*;

pub(super) struct LLMLinguaBackend { pub(super) model: Option<(Encoder, Linear)>, pub(super) device: Device, pub(super) special:(u32,u32) }
