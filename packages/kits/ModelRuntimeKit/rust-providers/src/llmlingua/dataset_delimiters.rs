/// checkpoint families. XLM maps those strings to ID3; replacing them with its
/// conventional 0/2 delimiters changes the evaluated model input.
pub(super) fn dataset_delimiters(xlm:bool)->(u32,u32) {if xlm {(3,3)} else {(101,102)}}
