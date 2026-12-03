# Lua 5.4.9 (vendored)

Unmodified `src/` directory of the official Lua release, used by the vehicle script sandbox
(`src/script/`, ADR 0003). License: MIT, see `LICENSE` (copied from the end of `src/lua.h`).

- Source: https://www.lua.org/ftp/lua-5.4.9.tar.gz (released 2026-08-10)
- SHA-256: `2335b6c582a52654f94612bf10d2f4672805d05329aa6568b1d8cd9e5c6fb8e6`
  (as published on https://www.lua.org/ftp/)
- Not copied: `Makefile`, `doc/`, `README` of the tarball.

Only the core and the libraries the sandbox exposes are compiled (see `LUA_SOURCES` in
`SConstruct`): the standalone interpreter/compiler (`lua.c`, `luac.c`), `linit.c` and the
`io`, `os`, `package`, `debug` and `coroutine` libraries are deliberately **not** built.

To update: replace `src/` with the `src/` of a newer 5.4.x release (keep the file list in
`SConstruct` in step), update version and checksum here, run `scons tests` (the sandbox tests in
`tests/sim/test_lua_sandbox.cpp` must stay green) and re-check the sandbox audit notes in
`docs/formats/bus-package-v0.md` against the release notes.
