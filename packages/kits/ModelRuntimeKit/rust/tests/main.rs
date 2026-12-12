// One test executable for the crate. Every file in this directory is a module of this
// program instead of its own statically linked executable, so a change relinks one
// program, not one per file, and the shared Rust cache holds one copy of the kit stack.
// Run one file's tests with a name filter: `CARGO_TEST_ARGS="<module>::"`. A new test
// file is added here as `mod <file>;`; autotests is off in the manifest, so a file that
// is not listed does not run.

mod descriptor_setup;
mod host_registration_tests;
mod memory_preference_strict_tests;
mod model_locations_tests;
mod mootai_payload_tests;
mod p15_memory_preference_tests;
mod runtime_contract_tests;
mod runtime_failure_display_tests;
mod runtime_failure_for_host_error_tests;
mod token_id_split_tests;
