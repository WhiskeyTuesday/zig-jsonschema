# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/).

## [0.3.0] - 2026-11-04

### Changed
- Require Zig 0.17.1 and update allocator, reflection, JSON and I/O APIs.
- Vendor the regex dependency with its license and Zig 0.17 compatibility changes
  so consumers share tracked source rather than patched dependency caches.

### Fixed
- Compare JSON union tags through their backing integers on Zig 0.17.

### Validation
- Unit tests pass. The Draft 2020-12 corpus retains its existing result:
  1,190 passed, 305 skipped and one known vocabulary-case failure.

## [0.2.0] - 2026-05-01

### Changed

- Compatible with both Zig 0.15.2 and 0.16.0. `ArrayListUnmanaged` initializers
  use `.empty` instead of the removed `{}` form.

## [0.1.0] - 2026-03-16

### Added

- Full JSON Schema Draft 2020-12 validation
- Format validation as assertion for: `uuid`, `email`, `date`, `date-time`, `time`, `uri`, `uri-reference`, `hostname`, `ipv4`, `ipv6`, `regex`, `json-pointer`
- Punycode/IDNA2008 hostname validation (RFC 3492, RFC 5891/5892)
- C API with static library and header (`libjsonschema.a`, `jsonschema.h`)
- Zero-allocation validation (allocations only during schema parsing)
- Official JSON Schema Test Suite: 1496 tests total, 1190 passing, 1 known failure, 305 skipped (intentionally unsupported features)
- Explicit rejection of unsupported keywords at parse time via `error.UnsupportedKeyword`
