# ADR 0005: Decentralised mods with a central mod index

- **Status:** Accepted
- **Date:** 2026-12-02

## Context

Mods should be easy to publish and discover, but a single central asset repository does not
scale and takes ownership away from modders. Mods disappearing must not break maps.

## Decision

- Every modder keeps **their own repo**.
- A central **`mod-index`** repo contains only entries: repo URL, fixed tag/version,
  checksum, dependencies.
- New versions are added via pull request; CI verifies that the package loads and that
  scripts use only allowed APIs (see ADR 0003).
- Approved releases are mirrored/cached by the community.
- An open license is required for inclusion.
- The in-game mod browser reads the index.

## Consequences

- *Amended by ADR 0010:* "open license" means redistribution and modification are allowed
  (OSI licenses for code; CC0, CC BY, CC BY-SA for assets; ODbL for OSM-derived data).
  NC and ND licenses are not accepted.

- The index entry format must be specified and versioned.
- Mirroring needs infrastructure and a clear policy.
