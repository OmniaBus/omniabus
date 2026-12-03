# toml++ 3.4.0 (vendored)

Single-header TOML parser by Mark Gillard, used to read bus package manifests and definition
files (`src/package/`, ADR 0013). License: MIT, see `LICENSE`.

- Source: https://raw.githubusercontent.com/marzer/tomlplusplus/v3.4.0/toml.hpp (tag `v3.4.0`)
- SHA-256: `6b5172ad4dd6519aec67b919181fa7a38a2234131e5b2afa232dfe444819783e`
- Unmodified. Built with exceptions disabled (godot-cpp builds with `-fno-exceptions`), so
  parse errors arrive as `toml::parse_result`.
