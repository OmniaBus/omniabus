# ADR 0010: Licensing — GPL-3.0-or-later with a mod exception

- **Status:** Accepted
- **Date:** 2026-12-02

## Context

The repositories are public on GitHub. Without a license no rights are granted. The game
should stay open: improvements to the engine must flow back. At the same time, modders
(bus models, Lua vehicle scripts, map overlays) must not be forced to put their own work
under the GPL — it is unclear whether a script written against the game's API is a
derivative work, and that uncertainty alone deters modders. Mods that are abandoned must
remain maintainable by the community (lesson from vBus2), and the mod index relies on
mirroring (ADR 0005), which requires redistribution rights.

## Decision

- **Game and importer code:** `GPL-3.0-or-later` (`LICENSE` in `omniabus` and `importer`).
- **Mod exception:** an additional permission under GPL-3.0 section 7
  (`omniabus/LICENSE-MOD-EXCEPTION.md`): content loaded at runtime through the documented
  mod interfaces may be licensed freely, as long as it does not copy OmniaBus code.
  It is added now, while all code has a single copyright holder.
- **Mod templates, example packages and code snippets in the mod documentation:** CC0 (or
  MIT where a code license is preferred), so modders can copy them without GPL obligations.
- **Game assets made for OmniaBus** (e.g. the default bus): CC BY-SA 4.0 (one-way compatible
  with GPLv3). Third-party CC0 textures keep their license (see `CREDITS.md`).
- **Inclusion in the mod index** (amends ADR 0005, "open license") requires licenses that
  allow redistribution *and* modification:
  - code (Lua): an OSI-approved license;
  - assets (models, textures, sounds): CC0, CC BY or CC BY-SA;
  - data derived from OpenStreetMap: ODbL (mandatory anyway).
  NonCommercial (NC) and NoDerivatives (ND) licenses are **not** accepted. Such mods can
  still be installed manually; they are just not listed in the index.

## Consequences

- Every source repository carries the GPL text; new source files may add an SPDX header
  `SPDX-License-Identifier: GPL-3.0-or-later`.
- Outside contributions are accepted under the same license including the mod exception
  (to be stated in a CONTRIBUTING file once outside contributions start).
- The mod index CI checks the declared license of each entry against the allowed list.
- Some modders used to NC licenses (common in the OMSI scene) will not get index listing;
  accepted in exchange for long-term maintainability of mods.
