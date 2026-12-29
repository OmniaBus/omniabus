# Passenger credits

The people in this directory are baked by `tools/models/make_passengers.py` from sources that are all
**CC0 1.0 (public domain)**. The result (`*.res`: meshes and vertex animations, `*.png`: textures) is
CC0 as well. The licence of every asset was checked in its own file on 2026-12-29.

| Source | Used for | Where the licence is stated |
|--------|----------|-----------------------------|
| [MakeHuman](https://github.com/makehumancommunity/makehuman), git `a8bc2d54` | base mesh, body targets, rig and weights, eyes | `LICENSE.ASSETS.md` (CC0 1.0) |
| [MakeHuman system assets](https://files.makehumancommunity.org/asset_packs/makehuman_system_assets/makehuman_system_assets_cc0.zip), sha256 `b542127a8e25547c7c29c19f2d1d2adb9a664c80396ecd694095dbc8028a0107` | clothes, shoes, hair, eyebrows, skins (list below) | header of each `.mhclo` / `.mhmat` ("explicitly released as CC0 in september 2020") |
| [Universal Animation Library](https://opengameart.org/content/universal-animation-library) (Standard) by Quaternius, sha256 `18ff1a7215f4852b320203e8aaf02a1578b5c8eef9027fbaedfcedc7b85a3ac2` | clips `Idle_Loop`, `Idle_Talking_Loop`, `Walk_Loop`, `Sitting_Idle_Loop`, `Sitting_Talking_Loop`, rest pose `A_TPose` | `License.txt` in the archive (CC0 1.0) |

System assets used: clothes `male_casualsuit02`, `male_casualsuit05`, `male_elegantsuit01`,
`female_casualsuit01`, `female_elegantsuit01`, `shoes02`, `shoes04`, `shoes05`, `shoes06`; hair `afro01`,
`bob01`, `ponytail01`, `short01`, `short02`, `short04`; eyebrows `eyebrow001`, `eyebrow002`, `eyebrow003`;
skins `young_caucasian_male`, `middleage_caucasian_male`, `young_african_male`, `young_caucasian_female`,
`middleage_asian_female`, `old_caucasian_female`. The printed logo on two shirts is painted over; the
waiting poses and the phone are made by the script.

To bake again (needs numpy and pillow):

```sh
tools/models/make_passengers.py --makehuman <checkout> --system-assets <unpacked zip> \
  --clips "<unpacked zip>/Animation Library[Standard]/Godot/AnimationLibrary_Godot_Standard.glb" --out <dir>
cp <dir>/*.png game/assets/passengers/
godot --headless --path game --import
godot --headless --path game --script res://tests/tools/import_passengers.gd -- <dir>
```
