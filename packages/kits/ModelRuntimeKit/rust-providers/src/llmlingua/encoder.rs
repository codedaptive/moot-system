use super::*;

pub(super) enum Encoder { Bert(BertModel), Xlm(XLMRobertaModel) }
