use super::*;

pub(super) struct LLMLinguaOnnxBackend {pub(super) session:Option<Session>, pub(super) names:Vec<String>, pub(super) output:String, pub(super) special:(u32,u32,u32), pub(super) form:Form}
