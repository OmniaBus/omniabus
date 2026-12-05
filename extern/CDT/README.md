# CDT (vendored)

Constrained Delaunay triangulation used by the ground mesher (`src/ground/ground_mesher.cpp`,
ADR 0018). Header-only mode, unmodified.

- Source: https://github.com/artem-ogre/CDT, `CDT/include/` at tag 2.1.0
  (commit d66c2024ea3d7f06dca22bcbea93a8d5211ef5fb)
- Licenses: MPL-2.0 (`LICENSE`); `predicates.h` (Shewchuk-style robust predicates by
  William C. Lenthe) BSD-3-Clause (`LICENSE-predicates.txt`); `portable_nth_element.hpp`
  Apache-2.0 with LLVM exception (`LICENSE-LLVM.txt`). All are compatible with the game's
  GPL-3.0-or-later (MPL-2.0 §3.3: the files are not marked "Incompatible With Secondary
  Licenses"; the files stay under their own licences and are distributed in source form here).
- The library throws on bad input: the ground mesher sources are compiled with exceptions
  (`SConstruct`) and catch them; nothing propagates into the rest of the extension.
