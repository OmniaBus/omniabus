#!/usr/bin/env python3
"""Bakes the passengers (ADR 0020 §2): MakeHuman bodies + Quaternius clips -> vertex animations.

Usage: make_passengers.py --makehuman DIR --system-assets DIR --clips FILE.glb --out DIR [--preview DIR]
                          [--only NAME]

  --makehuman      checkout of github.com/makehumancommunity/makehuman (base mesh, targets, rig: CC0)
  --system-assets  unpacked "MakeHuman system assets" pack (clothes, hair, skins: CC0)
  --clips          AnimationLibrary_Godot_Standard.glb of the Universal Animation Library (CC0)

Needs numpy and pillow.
Exact sources and licences: game/assets/passengers/CREDITS.md. Writes per person <name>.png (atlas)
and <name>.bin (mesh + clips, read by game/tests/tools/import_passengers.gd, which makes the .res).

Every person: morphed base mesh + clothes, faces nobody can see removed, parts simplified to their
share of the triangles, one atlas, all clips
baked to position/normal rows. Figures stand on y = 0 at the origin and face -z; sitting ones have
the origin on the cushion below the hips.
"""
import argparse
import heapq
import json
import math
import re
import struct
import sys
from pathlib import Path

import numpy as np
from PIL import Image, ImageFilter

ATLAS = 1024
GUTTER = 4
CELL = 4  # px: grid of the packing
# Triangles of the parts (near, far). Heads and hands are what one looks at.
BUDGET = {"head": (760, 100), "hands": (250, 24), "eyes": (24, 0), "suit": (720, 184), "hair": (220, 60), "shoes": (100, 28), "phone": (12, 0)}

# clip name -> (source clip, rows per second, pose). The library's idle stands ready to fight, so
# waiting people get a pose: calm = how much legs and back go to the upright stance; L, R = directions of
# upper arm and forearm (x outwards, y up, z ahead), blended in by arm_share; legs = the same for thigh
# and shin; legs_in, arms_in = what is left of the clip's sideways spread; stride = the same for the legs'
# way ahead and back, swing = for the arms'; upright = how much back, neck and head go to the upright stance; bow = head down,
# look = head turned (rad); palm = right hand turned palm up (rad); clear = where a hand moves if it touches
# the body: "side" (rests there), "front", "up" (lies on the thigh; see clear_hands()); arms_of = clip whose
# first frame the arms take (the gestures of sitting people hang in the air on wider bodies).
HANG = ((0.07, -1.0, 0.02), (0.0, -1.0, 0.20))
STAND = {"L": ((-0.025, -1.0, 0.01), (-0.01, -1.0, -0.05)), "R": ((-0.025, -1.0, 0.01), (-0.01, -1.0, -0.05))}
# The weight on the left leg, the other one relaxed a little ahead.
LEAN = {"L": ((-0.07, -1.0, 0.0), (-0.05, -1.0, -0.05)), "R": ((0.03, -1.0, 0.16), (0.02, -1.0, -0.10))}
LEAN_R = {"L": LEAN["R"], "R": LEAN["L"]}
CLIPS = {
    "idle": ("Idle_Loop", 5, {"calm": 0.96, "arm_share": 0.96, "L": HANG, "R": HANG, "legs": STAND, "clear": {"L": "side", "R": "side"}}),
    "wait": ("Idle_Loop", 5, {"calm": 0.96, "arm_share": 0.96, "legs": LEAN, "look": 0.35, "clear": {"L": "front", "R": "front"},  # hands together
                              "L": ((0.10, -1.0, 0.16), (-0.52, -0.62, 0.55)), "R": ((0.10, -1.0, 0.20), (-0.50, -0.66, 0.60))}),
    "phone": ("Idle_Loop", 5, {"calm": 0.96, "arm_share": 0.96, "L": HANG, "bow": 0.38, "legs": LEAN_R, "palm": 0.9, "clear": {"L": "side", "R": "front"},
                               "R": ((0.10, -1.0, 0.36), (-0.34, 0.42, 0.85))}),
    "hold": ("Idle_Loop", 5, {"calm": 0.9, "arm_share": 0.96, "L": HANG, "legs": STAND, "clear": {"L": "side"},
                              "R": ((0.45, 0.05, 0.75), (0.02, 0.95, 0.35))}),
    "talk": ("Idle_Talking_Loop", 10, {"calm": 0.96, "legs": LEAN, "arms_in": 0.5, "clear": {"L": "front", "R": "front"}}),
    "walk": ("Walk_Loop", 18, {"legs_in": 0.55, "arms_in": 0.45, "stride": 0.9, "swing": 0.65, "upright": 0.6, "clear": {"L": "side", "R": "side"}}),
    "sit": ("Sitting_Idle_Loop", 6, {"legs_in": 0.3, "arms_in": 0.6, "upright": 0.5, "clear": {"L": "up", "R": "up"}}),
    "sit_talk": ("Sitting_Talking_Loop", 8, {"legs_in": 0.3, "arms_in": 0.6, "upright": 0.5, "arms_of": "Sitting_Idle_Loop", "clear": {"L": "up", "R": "up"}}),
}

# Who rides the bus. targets: MakeHuman macro targets with weights; dye: what the instance colour
# tints ("top" = upper garment, "all" = the whole suit, None); skirt: sits with the knees together.
PEOPLE = {
    "jacket_man": {
        "sex": "male", "race": "caucasian", "age": 0.15, "muscle": "average", "weight": "average", "height": 1.79,
        "suit": "male_casualsuit05", "shoes": "shoes05", "hair": "short02", "skin": "young_caucasian_male",
        "brows": "eyebrow001", "dye": "outer"},
    "jeans_woman": {
        "sex": "female", "race": "caucasian", "age": 0.0, "muscle": "average", "weight": "average", "height": 1.68,
        "suit": "female_casualsuit01", "shoes": "shoes06", "hair": "ponytail01", "skin": "young_caucasian_female",
        "brows": "eyebrow002", "dye": "top"},
    "suit_man": {
        "sex": "male", "race": "caucasian", "age": 0.45, "muscle": "average", "weight": "max", "height": 1.82,
        "suit": "male_elegantsuit01", "shoes": "shoes04", "hair": "short04", "skin": "middleage_caucasian_male",
        "brows": "eyebrow001", "dye": "suit"},
    "old_woman": {
        "sex": "female", "race": "caucasian", "age": 0.85, "muscle": "average", "weight": "max", "height": 1.60,
        "suit": "female_elegantsuit01", "shoes": "shoes04", "hair": "short01", "grey": True, "skin": "old_caucasian_female",
        "brows": "eyebrow003", "dye": "all", "skirt": True},
    "sweater_man": {
        "sex": "male", "race": "african", "age": 0.05, "muscle": "average", "weight": "average", "height": 1.84,
        "suit": "male_casualsuit02", "shoes": "shoes02", "hair": "afro01", "skin": "young_african_male",
        "brows": "eyebrow001", "dye": "top"},
    "bob_woman": {
        "sex": "female", "race": "asian", "age": 0.25, "muscle": "average", "weight": "average", "height": 1.64,
        "suit": "female_casualsuit01", "shoes": "shoes05", "hair": "bob01", "skin": "middleage_asian_female",
        "brows": "eyebrow002", "dye": "top"},
}

# Clip bone -> (MakeHuman joint it turns around, tail joint or None = keep the direction, bones it carries).
SIDE = {
    "shoulder": ("clavicle", "clavicle", ["clavicle", "shoulder01"]),
    "upper_arm": ("upperarm01", "upperarm02", ["upperarm01", "upperarm02"]),
    "forearm": ("lowerarm01", "lowerarm02", ["lowerarm01", "lowerarm02"]),
    "hand": ("wrist", "metacarpal2", ["wrist", "metacarpal1", "metacarpal2", "metacarpal3", "metacarpal4"]),
    "thigh": ("upperleg01", "upperleg02", ["upperleg01", "upperleg02"]),
    "shin": ("lowerleg01", "lowerleg02", ["lowerleg01", "lowerleg02"]),
    "foot": ("foot", None, ["foot"]),
    "toe": ("toe1-1", None, []),
}
FINGERS = {"thumb": 1, "f_index": 2, "f_middle": 3, "f_ring": 4, "f_pinky": 5}


def rows(path):
    return Path(path).read_text(encoding="utf-8", errors="replace").splitlines()


# --- sources ---------------------------------------------------------------------------------------


def load_obj(path):
    """-> positions, uvs, faces [(vertex, uv) x 3-4], group name per face"""
    v, vt, faces, groups, group = [], [], [], [], ""
    for line in rows(path):
        p = line.split()
        if not p:
            continue
        if p[0] == "v":
            v.append([float(x) for x in p[1:4]])
        elif p[0] == "vt":
            vt.append([float(x) for x in p[1:3]])
        elif p[0] == "g":
            group = p[1] if len(p) > 1 else ""
        elif p[0] == "f":
            faces.append([(int(a[0]) - 1, int(a[1]) - 1 if len(a) > 1 and a[1] else 0) for a in (c.split("/") for c in p[1:])])
            groups.append(group)
    return np.array(v), np.array(vt), faces, groups


def add_target(v, path, weight):
    if weight == 0.0:
        return
    data = np.array([[float(x) for x in line.split()] for line in rows(path) if line.strip() and not line.startswith("#")])
    if len(data):
        v[data[:, 0].astype(int)] += data[:, 1:4] * weight


def morphed_base(base, data, p, body):
    """The person's shape, scaled to metres, p["height"] tall."""
    tall = lambda factor: _morph(base, data, p, factor)
    span = lambda v: np.ptp(v[body][:, 1]) * 0.1  # MakeHuman units are decimetres
    plain = tall(0.0)
    way = 1.0 if p["height"] > span(plain) else -1.0
    full = tall(way)
    share = np.clip((p["height"] - span(plain)) / (span(full) - span(plain)), 0.0, 1.0)
    v = tall(way * share) * 0.1
    v[:, 1] -= v[body][:, 1].min()
    return v


def _morph(base, data, p, height):
    v = base.copy()
    macro = data / "targets/macrodetails"
    for age, w in (("young", 1.0 - p["age"]), ("old", p["age"])):
        add_target(v, macro / f"{p['race']}-{p['sex']}-{age}.target", w)
        body = f"{p['sex']}-{age}-{p['muscle']}muscle-{p['weight']}weight"
        mix = [(p["weight"], w)] if p["weight"] == "average" else [(p["weight"], 0.6 * w), ("average", 0.4 * w)]
        for weight, share in mix:
            name = macro / f"universal-{p['sex']}-{age}-{p['muscle']}muscle-{weight}weight.target"
            if name.exists():
                add_target(v, name, share)
        tall = "max" if height > 0 else "min"
        add_target(v, macro / "height" / f"{body}-{tall}height.target", abs(height) * w)
    return v


class Clothes:
    """A .mhclo mesh fitted to the base mesh."""

    def __init__(self, folder, name):
        path = next(Path(folder).glob("*.mhclo")) if name is None else Path(folder) / f"{name}.mhclo"
        self.refs, self.weights, self.offsets, self.deleted, self.scales = [], [], [], [], []
        obj, material, mode = None, None, ""
        for line in rows(path):
            p = line.split("#")[0].split()
            if not p:
                continue
            if p[0] in ("x_scale", "y_scale", "z_scale"):
                self.scales.append(("xyz".index(p[0][0]), int(p[1]), int(p[2]), float(p[3])))
            elif p[0] == "obj_file":
                obj = p[1]
            elif p[0] == "material":
                material = p[1]
            elif p[0] in ("verts", "delete_verts"):
                mode = p[0]
            elif mode == "verts" and re.match(r"^-?\d", p[0]):
                if len(p) == 1:
                    self.refs.append([int(p[0])] * 3)
                    self.weights.append([1.0, 0.0, 0.0])
                    self.offsets.append([0.0, 0.0, 0.0])
                else:
                    self.refs.append([int(x) for x in p[:3]])
                    self.weights.append([float(x) for x in p[3:6]])
                    self.offsets.append([float(x) for x in p[6:9]])
            elif mode == "delete_verts":
                for a, b in re.findall(r"(\d+)(?:\s*-\s*(\d+))?", line):
                    self.deleted += range(int(a), int(b or a) + 1)
        self.refs, self.weights, self.offsets = map(np.array, (self.refs, self.weights, self.offsets))
        _, self.uv, self.faces, _ = load_obj(path.parent / obj)
        self.texture = None
        for line in rows((path.parent / material).resolve()):
            if line.startswith("diffuseTexture"):
                self.texture = (path.parent / material).resolve().parent / line.split(None, 1)[1].strip()

    def fit(self, v):
        scale = np.ones(3)
        for axis, a, b, ref in self.scales:
            scale[axis] = abs(v[a][axis] - v[b][axis]) / ref
        return (v[self.refs] * self.weights[:, :, None]).sum(1) + self.offsets * scale

    def carry(self, weights):
        """Bone weights of the base mesh -> of this mesh."""
        w = np.clip((weights[self.refs] * self.weights[:, :, None]).sum(1), 0.0, None)
        return w / np.maximum(w.sum(1, keepdims=True), 1e-9)


# --- clips -----------------------------------------------------------------------------------------


def quat_matrix(q):
    x, y, z, w = np.moveaxis(q / np.linalg.norm(q, axis=-1, keepdims=True), -1, 0)
    return np.stack([1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w), 2 * (x * y + z * w),
                     1 - 2 * (x * x + z * z), 2 * (y * z - x * w), 2 * (x * z - y * w), 2 * (y * z + x * w),
                     1 - 2 * (x * x + y * y)], -1).reshape(q.shape[:-1] + (3, 3))


class ClipLibrary:
    def __init__(self, path):
        b = Path(path).read_bytes()
        n = struct.unpack_from("<I", b, 12)[0]
        self.g = json.loads(b[20:20 + n])
        self.bin = b[28 + n:]
        self.nodes = self.g["nodes"]
        self.parent = {c: i for i, node in enumerate(self.nodes) for c in node.get("children", [])}
        self.index = {node["name"]: i for i, node in enumerate(self.nodes)}
        self.anims = {a["name"]: a for a in self.g["animations"]}

    def accessor(self, i):
        a = self.g["accessors"][i]
        view = self.g["bufferViews"][a["bufferView"]]
        k = {"SCALAR": 1, "VEC3": 3, "VEC4": 4}[a["type"]]
        assert a["componentType"] == 5126 and "byteStride" not in view
        at = view.get("byteOffset", 0) + a.get("byteOffset", 0)
        return np.frombuffer(self.bin, "<f4", a["count"] * k, at).reshape(-1, k).astype(float)

    def length(self, name):
        return max(self.accessor(s["input"])[-1, 0] for s in self.anims[name]["samplers"])

    def pose(self, name, times):
        """-> {bone: (rotations [t,3,3], positions [t,3])} in the model frame"""
        tracks = {}
        for c in self.anims[name]["channels"]:
            s = self.anims[name]["samplers"][c["sampler"]]
            t, val = self.accessor(s["input"])[:, 0], self.accessor(s["output"])
            assert s.get("interpolation", "LINEAR") != "CUBICSPLINE"
            hi = np.clip(np.searchsorted(t, times), 1, max(len(t) - 1, 1)) if len(t) > 1 else np.zeros(len(times), int)
            lo = np.maximum(hi - 1, 0)
            f = np.clip((times - t[lo]) / np.maximum(t[hi] - t[lo], 1e-9), 0, 1)[:, None]
            a, z = val[lo], val[hi]
            if c["target"]["path"] == "rotation":
                z = np.where((a * z).sum(1, keepdims=True) < 0, -z, z)
            tracks[c["target"]["node"], c["target"]["path"]] = a * (1 - f) + z * f
        done = {}

        def world(i):
            if i in done:
                return done[i]
            node = self.nodes[i]
            n = len(times)
            r = quat_matrix(tracks.get((i, "rotation"), np.tile(node.get("rotation", [0, 0, 0, 1]), (n, 1)).astype(float)))
            p = tracks.get((i, "translation"), np.tile(node.get("translation", [0, 0, 0]), (n, 1)).astype(float))
            if i in self.parent:
                pr, pp = world(self.parent[i])
                r, p = pr @ r, pp + (pr @ p[:, :, None])[:, :, 0]
            done[i] = (r, p)
            return done[i]

        return {node["name"]: world(i) for i, node in enumerate(self.nodes)}


def turn_between(a, b):
    """The smallest rotation that turns direction a into b."""
    a, b = a / np.linalg.norm(a), b / np.linalg.norm(b)
    v, c = np.cross(a, b), a @ b
    k = np.array([[0, -v[2], v[1]], [v[2], 0, -v[0]], [-v[1], v[0], 0]])
    return np.eye(3) + k + k @ k / (1 + c)


def about(axis, angle):
    """The rotation around an axis (unit vector)."""
    k = np.array([[0, -axis[2], axis[1]], [axis[2], 0, -axis[0]], [-axis[1], axis[0], 0]])
    return np.eye(3) + math.sin(angle) * k + (1 - math.cos(angle)) * k @ k


def hinge(upper, fore, sign):
    """Turns of upper arm and forearm from the T-pose (palms down) to these directions. The elbow only
    bends: turned each on its own way, the two would be twisted against each other and the sleeve pinched."""
    u, f = upper / np.linalg.norm(upper), fore / np.linalg.norm(fore)
    n = np.cross(u, f) / np.linalg.norm(np.cross(u, f))
    rest = np.array([[sign, 0, 0], [0, 0, 1.0], np.cross([sign, 0, 0], [0, 0, 1.0])])  # along, where it bends to, axis
    return tuple(np.stack([d, np.cross(n, d), n], 1) @ rest for d in (u, f))


def blend(turn, other, share):
    """Rotations [t,3,3] on the way to another one."""
    m = turn * (1.0 - share) + other * share
    u, _, v = np.linalg.svd(m)
    return u @ v


class Rig:
    """MakeHuman's rig driven by the clips' bones."""

    def __init__(self, data, v, lib):
        skel = json.loads((data / "rigs/default.mhskel").read_text())
        raw = json.loads((data / "rigs/default_weights.mhw").read_text())["weights"]
        joint = {k: v[idx].mean(0) for k, idx in skel["joints"].items()}
        self.lib, bones = lib, skel["bones"]
        head = {b: joint[bones[b]["head"]] for b in bones}
        # bone: (parent, pivot, tail, carried MakeHuman bones, clip bones giving the direction)
        self.bones = {}
        hip = (head["upperleg01.L"] + head["upperleg01.R"]) / 2
        self.bones["DEF-hips"] = (None, hip, None, ["root", "pelvis.L", "pelvis.R", "spine05"], None)
        self.bones["DEF-spine.001"] = ("DEF-hips", head["spine04"], None, ["spine04"], None)
        self.bones["DEF-spine.002"] = ("DEF-spine.001", head["spine03"], None, ["spine03", "spine02", "breast.L", "breast.R"], None)
        self.bones["DEF-spine.003"] = ("DEF-spine.002", head["spine01"], None, ["spine01"], None)
        self.bones["DEF-neck"] = ("DEF-spine.003", head["neck01"], None, ["neck01", "neck02", "neck03"], None)
        self.bones["DEF-head"] = ("DEF-neck", head["head"], None, ["head"], None)
        for s in "LR":
            j = lambda bone, side=s: head[f"{bone}.{side}"]
            for name, parent, tail, to in (
                    ("shoulder", "DEF-spine.003", j("upperarm01"), "upper_arm"), ("upper_arm", "shoulder", j("lowerarm01"), "forearm"),
                    ("forearm", "upper_arm", j("wrist"), "hand"), ("hand", "forearm", j("finger3-1"), "f_middle.01"),
                    ("thigh", "DEF-hips", j("lowerleg01"), "shin"), ("shin", "thigh", j("foot"), "foot"),
                    ("foot", "shin", None, None), ("toe", "foot", None, None)):
                carried = [f"{b}.{s}" for b in SIDE[name][2]]
                if name == "toe":
                    carried = [b for b in bones if b.startswith("toe") and b.endswith(s)]
                self.bones[f"DEF-{name}.{s}"] = (parent if parent.startswith("DEF") else f"DEF-{parent}.{s}",
                                                 j(SIDE[name][0]), tail, carried, to and f"DEF-{to}.{s}")
            for name, n in FINGERS.items():
                for k in (1, 2, 3):
                    tail = joint[bones[f"finger{n}-{k}.{s}"]["tail"]]
                    self.bones[f"DEF-{name}.0{k}.{s}"] = (
                        f"DEF-hand.{s}" if k == 1 else f"DEF-{name}.0{k - 1}.{s}", j(f"finger{n}-{k}"), tail,
                        [f"finger{n}-{k}.{s}"], f"DEF-{name}.0{k + 1}.{s}" if k < 3 else "same")
        self.order = list(self.bones)
        self.lips = (head["oris01"] + head["oris05"]) / 2
        carrier = {b: i for i, d in enumerate(self.order) for b in self.bones[d][3]}
        self.weights = np.zeros((len(v), len(self.order)))
        for b, pairs in raw.items():
            up = b
            while up not in carrier:  # face and helper bones follow their parent
                up = bones[up]["parent"]
            for i, w in pairs:
                self.weights[int(i), carrier[up]] += w
        self.weights[self.weights.sum(1) == 0, 0] = 1.0
        self.weights /= self.weights.sum(1, keepdims=True)
        self.rest = lib.pose("A_TPose", np.zeros(1))
        self.align = {}
        for name, (parent, pivot, tail, _, to) in self.bones.items():
            if to is None:
                self.align[name] = np.eye(3)
            elif to == "same":  # finger tips: like the bone before
                self.align[name] = self.align[parent]
            else:
                self.align[name] = turn_between(tail - pivot, self.rest[to][1][0] - self.rest[name][1][0])

    def spread(self, name, turn, share, lean, sign, ahead=1.0):
        """The turn with the bone's sideways part scaled by share (its way ahead by ahead), then tilted inwards by lean."""
        now = turn @ self.align[name] @ (self.bones[name][2] - self.bones[name][1])
        now /= np.linalg.norm(now)
        return turn_between(now, now * [share, 1.0, ahead] - [lean * sign, 0.0, 0.0]) @ turn

    def play(self, clip, times, calm=0.0, arm_share=0.0, bow=0.0, look=0.0, legs=None, legs_in=1.0, arms_in=1.0,
             stride=1.0, swing=1.0, upright=0.0, palm=0.0, knees=None, clear=None, arms_of=None, **arms):
        """-> rotations [t, bone, 3, 3], offsets [t, bone, 3]: posed = R v + offset

        The bones take the clip's directions, not its turns: the rest poses differ (T-pose there, A-pose
        with spread legs here). Our hips are wider than the clip rig's; the legs lean in by that much,
        else every step and stance comes out wide. knees = their distance from the middle (m) when sitting.
        """
        pose = self.lib.pose(clip, times)
        if arms_of:
            still = self.lib.pose(arms_of, np.zeros(len(times)))
            pose.update({b: still[b] for b in self.bones if b[4:].split(".")[0] in ("upper_arm", "forearm", "hand", *FINGERS)})
        size = self.bones["DEF-thigh.L"][1][1] / self.rest["DEF-thigh.L"][1][0][1]
        turns, places, free = {}, {}, {}
        hip = self.bones["DEF-thigh.L"][1]
        lean = (hip[0] - self.rest["DEF-thigh.L"][1][0][0] * size) / (hip[1] - self.bones["DEF-foot.L"][1][1])
        for name, (parent, pivot, *_rest) in self.bones.items():
            turn = free[name] = pose[name][0] @ self.rest[name][0][0].T
            kind, side = name[4:].split(".")[0], name[-1]
            mirror = np.array([1.0 if side == "L" else -1.0, 1.0, 1.0])
            if calm and legs and kind in ("thigh", "shin"):
                now = self.align[name] @ (self.bones[name][2] - pivot)
                turn = blend(turn, turn_between(now, np.array(legs[side][kind == "shin"]) * mirror), calm)
            elif calm and kind in ("hips", "thigh", "shin", "foot", "toe"):
                turn = blend(turn, np.eye(3), calm)
            elif kind in ("spine", "neck", "head", "shoulder") and (calm or upright):
                # The library's idle holds one shoulder far back: both go to where the body has them.
                turn = blend(turn, self.align[name].T, calm if kind == "shoulder" else max(calm * 0.85, upright))
            if kind == "head" and (bow or look):
                aside = np.array([[math.cos(look), 0, math.sin(look)], [0, 1.0, 0], [-math.sin(look), 0, math.cos(look)]])
                turn = aside @ turn_between(np.array([0, 1.0, 0]), np.array([0, math.cos(bow), math.sin(bow)])) @ turn
            if side in arms and kind in ("upper_arm", "forearm"):
                turn = blend(turn, hinge(*(np.array(d) * mirror for d in arms[side]), mirror[0])[kind == "forearm"], arm_share)
            elif side in arms and (kind == "hand" or kind in FINGERS):  # as they are on the forearm
                fore = f"DEF-forearm.{side}"
                turn = turns[fore] @ self.align[fore].T @ np.swapaxes(free[fore], 1, 2) @ turn
                if palm and side == "R":
                    turn = np.array([about(m @ [mirror[0], 0, 0], palm) @ t for m, t in zip(turns[fore] @ self.align[fore].T, turn)])
            if kind in ("thigh", "shin") and not legs:
                turn = np.array([self.spread(name, m, legs_in, lean, mirror[0], stride) for m in turn])
                if knees is not None:
                    now = turn @ self.align[name] @ (self.bones[name][2] - pivot)
                    aside = (knees - abs(pivot[0])) * mirror[0] if kind == "thigh" else 0.0
                    turn = np.array([turn_between(d, np.array([aside, d[1], d[2]])) @ m for d, m in zip(now, turn)])
            elif kind in ("upper_arm", "forearm") and side not in arms:
                turn = np.array([self.spread(name, m, arms_in, 0.0, mirror[0], swing) for m in turn])
            turns[name] = turn @ self.align[name]
            if parent is None:
                places[name] = pivot + (pose[name][1] - self.rest[name][1][0]) * size * (1.0 - calm)
            else:
                places[name] = places[parent] + (turns[parent] @ (pivot - self.bones[parent][1]))
        r = np.stack([turns[n] for n in self.order], 1)
        o = np.stack([places[n] - turns[n] @ self.bones[n][1] for n in self.order], 1)
        return r, o

    def turn_hand(self, r, o, side, turn):
        """Turns the hand with its fingers around the wrist, the same way in all frames."""
        mine = [i for i, b in enumerate(self.order) if b.endswith(side) and b[4:].split(".")[0] in ("hand", *FINGERS)]
        wrist = self.order.index(f"DEF-hand.{side}")
        for k in range(len(r)):
            at = r[k, wrist] @ self.bones[self.order[wrist]][1] + o[k, wrist]
            for i in mine:
                r[k, i] = turn @ r[k, i]
                o[k, i] = turn @ (o[k, i] - at) + at

    def move_hand(self, r, o, side, way):
        """Shifts the hand in place; shoulder and elbow follow (the elbow stays in its plane)."""
        upper, fore, hand = (self.order.index(f"DEF-{b}.{side}") for b in ("upper_arm", "forearm", "hand"))
        joint = lambda k, i: r[k, i] @ self.bones[self.order[i]][1] + o[k, i]
        for k in range(len(r)):
            a, b, c = (joint(k, i) for i in (upper, fore, hand))
            la, lb = np.linalg.norm(b - a), np.linalg.norm(c - b)
            to = c + way
            along = to - a
            far = min(np.linalg.norm(along), (la + lb) * 0.999)
            along /= np.linalg.norm(along)
            to = a + along * far
            pole = b - a - along * ((b - a) @ along)
            pole /= np.linalg.norm(pole)
            s = (la * la - lb * lb + far * far) / (2 * far)
            elbow = a + along * s + pole * math.sqrt(max(la * la - s * s, 0.0))
            for i, turn, pivot in ((upper, turn_between(b - a, elbow - a), a), (fore, turn_between(c - b, to - elbow), elbow)):
                r[k, i] = turn @ r[k, i]
                o[k, i] = pivot - r[k, i] @ self.bones[self.order[i]][1]
            for i, name in enumerate(self.order):
                if name.endswith(side) and name[4:].split(".")[0] in ("hand", *FINGERS):
                    o[k, i] += to - c


# --- meshes ----------------------------------------------------------------------------------------


class Part:
    """Triangles with their own texture: position, uv and bone weights per corner vertex."""

    def __init__(self, name, v, uv, faces, weights, texture):
        wedge, index, tris = {}, [], []
        for f in faces:
            ids = []
            for c in f:
                if c not in wedge:
                    wedge[c] = len(index)
                    index.append(c)
                ids.append(wedge[c])
            tris += [[ids[0], ids[k], ids[k + 1]] for k in range(1, len(ids) - 1)]
        index = np.array(index)
        self.name, self.v, self.uv = name, v[index[:, 0]], uv[index[:, 1]] % 1.0001
        self.w, self.tris, self.texture = weights[index[:, 0]], np.array(tris), texture
        self.n = normals(v, np.array([[f[0][0], f[k][0], f[k + 1][0]] for f in faces for k in range(1, len(f) - 1)]))[index[:, 0]]
        self.dye = np.zeros(len(self.v))
        self.label = None
        self.care = np.ones(len(self.v))  # weight of errors here in simplify()

    def keep(self, mask):
        self.tris = self.tris[mask]

    def islands(self):
        """-> label per vertex of the connected pieces in the uv plane (corner vertices are split at seams)"""
        if self.label is not None:
            return self.label
        label = np.arange(len(self.v))
        while True:
            low = label[self.tris].min(1)
            new = label.copy()
            for k in range(3):
                np.minimum.at(new, self.tris[:, k], low)
            new = new[new]
            if (new == label).all():
                self.label = label
                return label
            label = new


def normals(v, tris):
    n = np.zeros_like(v)
    c = np.cross(v[tris[:, 1]] - v[tris[:, 0]], v[tris[:, 2]] - v[tris[:, 0]])
    for k in range(3):
        np.add.at(n, tris[:, k], c)
    return n / np.maximum(np.linalg.norm(n, axis=1, keepdims=True), 1e-12)


def welded(v):
    """-> id per vertex: the same for vertices at the same place"""
    return np.unique(v.round(5), axis=0, return_inverse=True)[1].reshape(-1)


def renew_normals(part, tris, which, smooth=0):
    """Normals of the vertices `which` from these triangles alone, `smooth` times averaged with the neighbours."""
    spot = welded(part.v)
    at = np.zeros((spot.max() + 1, 3))
    at[spot] = part.v
    t = spot[tris]
    n = normals(at, t)
    for _ in range(smooth):
        total = n.copy()
        for a, b in ((0, 1), (1, 2), (2, 0)):
            np.add.at(total, t[:, a], n[t[:, b]])
            np.add.at(total, t[:, b], n[t[:, a]])
        n = total / np.maximum(np.linalg.norm(total, axis=1, keepdims=True), 1e-9)
    ok = which & (np.linalg.norm(n[spot], axis=1) > 0.5)
    part.n[ok] = n[spot[ok]]


def surface_points(v, tris, step):
    """Points on the triangles at most ~step apart -> (triangle, barycentrics)"""
    a, b, c = v[tris[:, 0]], v[tris[:, 1]], v[tris[:, 2]]
    longest = np.maximum(np.linalg.norm(b - a, axis=1), np.maximum(np.linalg.norm(c - a, axis=1), np.linalg.norm(c - b, axis=1)))
    k = np.clip(np.ceil(longest / step).astype(int), 1, 400)
    out_t, out_b = [], []
    for n in np.unique(k):
        i, j = np.meshgrid(np.arange(n), np.arange(n), indexing="ij")
        up = np.stack([i + 1 / 3, j + 1 / 3], -1)[i + j < n] / n
        down = np.stack([i + 2 / 3, j + 2 / 3], -1)[i + j < n - 1] / n
        s = np.concatenate([up, down])
        s = np.column_stack([1 - s.sum(1), s])
        which = np.nonzero(k == n)[0]
        out_t.append(np.repeat(which, len(s)))
        out_b.append(np.tile(s, (len(which), 1)))
    return np.concatenate(out_t), np.concatenate(out_b)


def view_axes(yaw, pitch):
    f = np.array([np.sin(yaw) * np.cos(pitch), np.sin(pitch), np.cos(yaw) * np.cos(pitch)])  # to the viewer
    r = np.cross([0.0, 1.0, 0.0], f)
    r /= np.linalg.norm(r)
    return r, np.cross(f, r), f


def seen(v, tris, step=0.004):
    """How often each triangle is seen from outside in this pose (both sides count as opaque): number of
    its points, and share of all glances at it."""
    t, bary = surface_points(v, tris, step)
    pts = (v[tris[t]] * bary[:, :, None]).sum(1)
    n = np.cross(v[tris[:, 1]] - v[tris[:, 0]], v[tris[:, 2]] - v[tris[:, 0]])
    hits = np.zeros(len(tris))
    for pitch in (-0.4, 0.1, 0.6, 1.3):
        for yaw in np.arange(8) * np.pi / 4 + pitch:
            r, u, f = view_axes(yaw, pitch)
            cell = np.floor((np.column_stack([pts @ r, pts @ u]) + 2.5) / (step * 1.7)).astype(int)
            key = cell[:, 0] * 1024 + cell[:, 1]
            depth = pts @ f
            best = np.full(1024 * 1024, -np.inf)
            np.maximum.at(best, key, depth)
            ok = (depth > best[key] - 0.004) & (n[t] @ f > 0)
            hits += np.bincount(t[ok], minlength=len(tris))
    return hits, hits / np.bincount(t, minlength=len(tris)) / 32  # 32 views


def simplify(part, tris, target):
    """Edge collapses with quadric errors (Garland/Heckbert) down to target triangles.

    A vertex moves onto a neighbour. Corners on a uv island the neighbour is not part of get a new
    vertex there that keeps their uv: seams stay closed and never block. Loose crumbs go first when
    nothing else can.
    """
    if target == 0:
        return tris[:0]
    tris = [list(t) for t in tris]
    if len(tris) <= target:
        return np.array(tris)
    point, spot = np.unique(part.v.round(5), axis=0, return_inverse=True)
    spot = list(spot.reshape(-1))
    island = list(part.islands())
    at = [tuple(x) for x in point.tolist()]
    uv = [tuple(x) for x in part.uv.tolist()]
    source = list(range(len(uv)))  # vertex -> the original one with its position, normal, weights, dye
    around = [set() for _ in at]
    quadric = [[0.0] * 10 for _ in at]

    def add_plane(s, n, d, w):
        a, b, c = n
        for k, x in enumerate((a * a, a * b, a * c, a * d, b * b, b * c, b * d, c * c, c * d, d * d)):
            quadric[s][k] += x * w

    def cross(a, b, c):
        u, v = (b[0] - a[0], b[1] - a[1], b[2] - a[2]), (c[0] - a[0], c[1] - a[1], c[2] - a[2])
        return u[1] * v[2] - u[2] * v[1], u[2] * v[0] - u[0] * v[2], u[0] * v[1] - u[1] * v[0]

    care_at, pieces = [1.0] * len(at), [set() for _ in at]
    for k, s in enumerate(spot):
        care_at[s] = max(care_at[s], float(part.care[k]))
        pieces[s].add(island[k])
    edges = {}
    alive = [True] * len(tris)
    for k, t in enumerate(tris):
        a, b, c = (spot[x] for x in t)
        if len({a, b, c}) < 3:
            alive[k] = False
            continue
        n = cross(at[a], at[b], at[c])
        size = math.sqrt(n[0] ** 2 + n[1] ** 2 + n[2] ** 2)
        for x in (a, b, c):
            around[x].add(k)
        if size < 1e-12:
            continue
        n = tuple(x / size for x in n)
        care = max(part.care[x] for x in t)
        for x in (a, b, c):
            add_plane(x, n, -sum(i * o for i, o in zip(n, at[x])), size / 2 * care)
        for x, y, ix, iy in ((a, b, t[0], t[1]), (b, c, t[1], t[2]), (c, a, t[2], t[0])):
            edges.setdefault((min(x, y), max(x, y)), []).append((n, (min(ix, iy), max(ix, iy))))
    for (x, y), sides in edges.items():  # rims and seams keep their course
        rim = len(sides) == 1
        if rim or len({s[1] for s in sides}) > 1:
            e = tuple(q - r for q, r in zip(at[y], at[x]))
            n = sides[0][0]
            m = (e[1] * n[2] - e[2] * n[1], e[2] * n[0] - e[0] * n[2], e[0] * n[1] - e[1] * n[0])
            size = math.sqrt(sum(q * q for q in m))
            if size > 1e-12:
                m = tuple(q / size for q in m)
                weight = size * size * (3.0 if rim else 0.3) * max(part.care[k] for side in sides for k in side[1])
                for z in (x, y):
                    add_plane(z, m, -sum(i * o for i, o in zip(m, at[z])), weight)

    def cost(p, q):
        x, y, z = at[q]
        e = quadric[p]
        f = quadric[q]
        k = [i + o for i, o in zip(e, f)]
        plane = k[0] * x * x + 2 * k[1] * x * y + 2 * k[2] * x * z + 2 * k[3] * x + k[4] * y * y + 2 * k[5] * y * z + 2 * k[6] * y + k[7] * z * z + 2 * k[8] * z + k[9]
        far = sum((i - o) ** 2 for i, o in zip(at[p], at[q]))
        # Long moves smear the texture, most of all where a corner has to keep its uv.
        return max(plane, 0.0) + far * care_at[p] * (3e-5 if pieces[p] - pieces[q] else 2e-6)

    stamp = [0] * len(at)
    heap = []

    def neighbours(p):
        return {spot[x] for k in around[p] for x in tris[k]} - {p}

    def push(p):
        for q in neighbours(p):
            heapq.heappush(heap, (cost(p, q), p, q, stamp[p], stamp[q]))
            heapq.heappush(heap, (cost(q, p), q, p, stamp[q], stamp[p]))

    for p in range(len(at)):
        for q in neighbours(p):
            heapq.heappush(heap, (cost(p, q), p, q, 0, 0))
    left = sum(alive)
    while left > target:
        if not heap:  # only loose crumbs are left: the smallest piece goes
            piece = _smallest_piece(tris, alive, spot, at, cross)
            if len(piece) == left:
                break
            for k in piece:
                alive[k] = False
                for x in tris[k]:
                    around[spot[x]].discard(k)
            left -= len(piece)
            continue
        _, p, q, sp, sq = heapq.heappop(heap)
        if stamp[p] != sp or stamp[q] != sq:
            continue
        shared = around[p] & around[q]
        if not shared or len(neighbours(p) & neighbours(q)) > max(len(shared), 1):
            continue
        moved = around[p] - shared
        ok = True
        for k in moved:
            old = [at[spot[x]] for x in tris[k]]
            new = [at[q] if spot[x] == p else at[spot[x]] for x in tris[k]]
            a, b = cross(*old), cross(*new)
            la, lb = math.sqrt(sum(x * x for x in a)), math.sqrt(sum(x * x for x in b))
            if lb < 1e-10 or sum(x * y for x, y in zip(a, b)) < 0.25 * la * lb:
                ok = False
                break
        if not ok:
            continue
        corner = {}  # island -> the vertex at q
        for k in around[q]:
            for x in tris[k]:
                if spot[x] == q:
                    corner.setdefault(island[x], x)
        some = next(iter(corner.values()))
        for k in shared:
            alive[k] = False
            for x in tris[k]:
                around[spot[x]].discard(k)
        for k in moved:
            for c, x in enumerate(tris[k]):
                if spot[x] == p:
                    if island[x] not in corner:
                        corner[island[x]] = len(uv)
                        pieces[q].add(island[x])
                        uv.append(uv[x])
                        spot.append(q)
                        island.append(island[x])
                        source.append(source[some])
                    tris[k][c] = corner[island[x]]
            around[q].add(k)
        around[p].clear()
        quadric[q] = [i + o for i, o in zip(quadric[p], quadric[q])]
        left -= len(shared)
        stamp[p] += 1
        stamp[q] += 1
        push(q)
    if len(uv) > len(part.v):
        part.v, part.n, part.w = part.v[source], part.n[source], part.w[source]
        part.care = part.care[source]
        # The dye belongs to the uv island, not to the place.
        by_island = dict(zip(part.islands().tolist(), part.dye.tolist()))
        part.uv, part.label = np.array(uv), np.array(island)
        part.dye = np.array([by_island[i] for i in island])
    return np.array([t for t, a in zip(tris, alive) if a])


def _smallest_piece(tris, alive, spot, at, cross):
    root = {}

    def find(x):
        while root.setdefault(x, x) != x:
            x = root[x]
        return x

    live = [k for k, a in enumerate(alive) if a]
    for k in live:
        a, b, c = (find(spot[x]) for x in tris[k])
        root[b] = a
        root[find(c)] = a
    area, piece = {}, {}
    for k in live:
        r = find(spot[tris[k][0]])
        area[r] = area.get(r, 0.0) + math.sqrt(sum(x * x for x in cross(*(at[spot[y]] for y in tris[k]))))
        piece.setdefault(r, []).append(k)
    return piece[min(area, key=area.get)]


# --- textures --------------------------------------------------------------------------------------


def opaque(path):
    """RGB float image; see-through parts take the mean colour of the rest."""
    im = np.asarray(Image.open(path).convert("RGBA")).astype(float) / 255.0
    if im.shape[0] > ATLAS:  # finer than the atlas can hold
        k = im.shape[0] // ATLAS
        im = im.reshape(ATLAS, k, ATLAS, k, 4).mean((1, 3))
    a = im[:, :, 3:]
    if a.min() < 0.99:
        solid = im[a[:, :, 0] > 0.8][:, :3].mean(0)
        a = np.clip(a * 1.5, 0, 1)
        return im[:, :, :3] * a + solid * (1 - a)
    return im[:, :, :3]


def trim_see_through(part, path):
    """Drops the triangles that are mostly see-through: strands of hair end where they end."""
    alpha = np.asarray(Image.open(path).convert("RGBA").getchannel("A").resize((512, 512), Image.Resampling.BOX)) / 255.0
    corners = np.array([[4, 1, 1], [1, 4, 1], [1, 1, 4], [2, 2, 2]]) / 6.0
    at = np.einsum("sc,tcd->tsd", corners, part.uv[part.tris]) * 511
    part.keep(alpha[(511 - at[:, :, 1]).round().astype(int), at[:, :, 0].round().astype(int)].mean(1) > 0.5)


def paint_brows(skin, base_uv, base_faces, brows, keep):
    """Draws the eyebrow cards into the skin texture (they would cost triangles and see-through pixels)."""
    h, w, _ = skin.shape
    corner = {}
    for f in base_faces:
        for v, t in f:
            corner.setdefault(v, t)
    im = np.asarray(Image.open(brows.texture).convert("RGBA")).astype(float) / 255.0
    uv = (base_uv[np.vectorize(corner.get)(brows.refs)] * brows.weights[:, :, None]).sum(1)
    tris = np.array([[f[0], f[k], f[k + 1]] for f in brows.faces for k in range(1, len(f) - 1)])
    tris = tris[keep[tris[:, :, 0]].all(1)]
    at = np.column_stack([uv[tris[:, :, 0].reshape(-1)], np.zeros(tris.shape[0] * 3)]) * w
    t, b = surface_points(at, np.arange(len(at)).reshape(-1, 3), 0.7)
    to = (at[t[:, None] * 3 + np.arange(3)] * b[:, :, None]).sum(1)
    src = (brows.uv[tris[t][:, :, 1]] * b[:, :, None]).sum(1)
    c = im[np.clip(((1 - src[:, 1]) * im.shape[0]).astype(int), 0, im.shape[0] - 1), np.clip((src[:, 0] * im.shape[1]).astype(int), 0, im.shape[1] - 1)]
    x, y = np.clip(to[:, 0].astype(int), 0, w - 1), np.clip(h - to[:, 1].astype(int), 0, h - 1)
    total, count = np.zeros((h, w, 4)), np.zeros((h, w, 1))
    np.add.at(total, (y, x), c)
    np.add.at(count, (y, x), 1)
    total /= np.maximum(count, 1)
    a = total[:, :, 3:] * 0.8
    return skin * (1 - a) + total[:, :, :3] * a


def dyeable(texture, mask):
    """Greys the cloth inside mask to a bright neutral tone (the instance colour tints it) and drops prints."""
    rgb = texture[mask]
    lum = rgb @ [0.3, 0.6, 0.1]
    mid = np.median(rgb, axis=0)
    print_ = np.linalg.norm(rgb - mid, axis=1) > 0.33  # logos and coloured seams
    lum[print_ | (lum < 0.35 * np.median(lum))] = np.median(lum)  # and holes behind pockets
    lum = np.clip(0.78 * lum / max(np.median(lum), 0.02), 0.25, 1.0)
    texture[mask] = lum[:, None]


def pack(parts, textures, scales):
    """Shelf-packs the uv islands of all parts into one atlas; rewrites part.uv (top-left origin)."""
    boxes = []
    for i, p in enumerate(parts):
        label = p.islands()
        used = np.unique(p.tris)
        for island in np.unique(label[used]):
            ids = used[label[used] == island]
            boxes.append((i, ids, p.uv[ids].min(0), p.uv[ids].max(0)))

    def layout(size):
        top = np.zeros(ATLAS // CELL, int)  # skyline
        spots = {}
        px = [np.ceil((b[3] - b[2]) * scales[parts[b[0]].name] * size).astype(int) + 2 * GUTTER + 1 for b in boxes]
        for b in sorted(range(len(boxes)), key=lambda b: (-px[b][1], b)):
            w, h = px[b]
            if w > ATLAS:
                return None
            wide = -(-w // CELL)
            floor = np.lib.stride_tricks.sliding_window_view(top, wide).max(1)
            cell = int(np.argmin(floor))
            x, y = cell * CELL, int(floor[cell])
            if y + h > ATLAS:
                return None
            spots[b] = (x, y, w, h)
            top[cell:cell + wide] = y + h
        return spots

    lo, hi = 50.0, 4000.0
    while hi - lo > 2:
        mid = (lo + hi) / 2
        lo, hi = (mid, hi) if layout(mid) else (lo, mid)
    spots = layout(lo)
    atlas = np.full((ATLAS, ATLAS, 3), 0.4)
    uv = [np.zeros_like(p.uv) for p in parts]
    for b, (i, ids, low, high) in enumerate(boxes):
        x, y, w, h = spots[b]
        s = scales[parts[i].name] * lo
        th, tw, _ = textures[i].shape
        # Box-filtered copy: source window incl. the gutter, resized.
        win = ((low[0] - GUTTER / s) * tw, (1 - low[1]) * th - (h - GUTTER) / s * th, (low[0] + (w - GUTTER) / s) * tw, (1 - low[1] + GUTTER / s) * th)
        xs = np.clip((win[0] + (np.arange(w * 3) + 0.5) / (w * 3) * (win[2] - win[0])).astype(int), 0, tw - 1)
        ys = np.clip((win[1] + (np.arange(h * 3) + 0.5) / (h * 3) * (win[3] - win[1])).astype(int), 0, th - 1)
        atlas[y:y + h, x:x + w] = textures[i][np.ix_(ys, xs)].reshape(h, 3, w, 3, 3).mean((1, 3))
        uv[i][ids] = (np.column_stack([x + GUTTER + (parts[i].uv[ids, 0] - low[0]) * s, y + h - GUTTER - (parts[i].uv[ids, 1] - low[1]) * s])) / ATLAS
    for p, u in zip(parts, uv):
        p.uv = u
    # Texels no triangle uses take the island's mean: nothing foreign in the mip levels.
    for b, (i, ids, _, _) in enumerate(boxes):
        x, y, w, h = spots[b]
        p = parts[i]
        mine = p.tris[np.isin(p.tris[:, 0], ids)]
        at = np.column_stack([p.uv * ATLAS - [x, y], np.zeros(len(p.uv))])
        t, bary = surface_points(at, mine, 0.6)
        to = (at[mine[t]] * bary[:, :, None]).sum(1)
        used = np.zeros((h, w), np.uint8)
        used[np.clip(to[:, 1].astype(int), 0, h - 1), np.clip(to[:, 0].astype(int), 0, w - 1)] = 255
        used = np.asarray(Image.fromarray(used).filter(ImageFilter.MaxFilter(2 * GUTTER - 1))) > 0
        window = atlas[y:y + h, x:x + w]
        window[~used] = window[used].mean(0)
    return atlas


# --- one person ------------------------------------------------------------------------------------


def build(p, args, lib, base):
    data, assets = args.makehuman / "makehuman/data", args.system_assets
    base_v, base_uv, base_faces, groups = base
    skin_points = np.unique([c[0] for f, g in zip(base_faces, groups) if g == "body" for c in f])
    v = morphed_base(base_v, data, p, skin_points)
    rig = Rig(data, v, lib)
    body = [f for f, g in zip(base_faces, groups) if g == "body"]
    suit, shoes, hair = (Clothes(assets / k / p[kind], None) for kind, k in (("suit", "clothes"), ("shoes", "clothes"), ("hair", "hair")))
    eyes = Clothes(data / "eyes/low-poly", None)
    brows = Clothes(assets / "eyebrows" / p["brows"], None)
    gone = set(suit.deleted) | set(shoes.deleted)
    body = [f for f in body if not all(c[0] in gone for c in f)]
    skin_tex = paint_brows(opaque(next((assets / "skins" / p["skin"]).glob("*diffuse*.png"))), base_uv, body, brows,
                           brows.fit(v)[:, 1] > eyes.fit(v)[:, 1].mean() + 0.008)  # not the strip on the lower lid
    skin = Part("skin", v, base_uv, body, rig.weights, skin_tex)
    parts = [skin]
    for kind, c in (("eyes", eyes), ("suit", suit), ("hair", hair), ("shoes", shoes)):
        parts.append(Part(kind, c.fit(v), c.uv, c.faces, c.carry(rig.weights), opaque(c.texture)))
    trim_see_through(parts[3], hair.texture)
    if p.get("skirt"):
        skirt_weights(parts[2], rig)
    head = [rig.order.index("DEF-head")]
    for part in parts:
        if part.name in ("hair", "eyes"):  # no bending with the neck
            part.w[:] = 0.0
            part.w[:, head] = 1.0
    parts[3].v += parts[3].n * 0.004
    tuck(parts[4], parts[2])  # socks
    if p.get("grey"):
        parts[3].texture = np.clip(parts[3].texture.mean(2, keepdims=True) * [2.3, 2.3, 2.25] + 0.22, 0, 0.9)
    scalp = tuck(skin, parts[3])
    under = scalp | tuck(skin, parts[2])
    drop_socks(parts[4], parts[2])
    drop_buttons(parts[2])
    skin.care = np.where(~under & (skin.w[:, head[0]] > 0.5) & (skin.n[:, 2] > 0.0), 6.0, 1.0)  # the face
    lids = np.linalg.norm(skin.v[:, None] - np.array([parts[1].v[parts[1].v[:, 0] * side > 0].mean(0) for side in (-1, 1)]), axis=2).min(1)
    skin.care[lids < 0.025] = 25.0
    for part, joints in ((skin, (("upper_arm", "forearm"), ("forearm", "hand"))), (parts[2], (("upper_arm", "forearm"),))):
        for side in "LR":  # enough vertices to bend at
            for a, b in joints:
                both = np.minimum(*(part.w[:, rig.order.index(f"DEF-{x}.{side}")] for x in (a, b)))
                part.care[both > 0.15] = 10.0 if b == "forearm" else 4.0
    for part in parts:
        fill_unused(part)
    paint_scalp(skin, scalp, parts[3])
    if p["dye"]:
        dye_suit(parts[2], p["dye"], rig)
        fill_unused(parts[2])  # again: now with the greyed cloth
    # What nobody ever sees goes, judged in a few poses.
    offsets = np.cumsum([0] + [len(q.v) for q in parts])
    tris = np.concatenate([q.tris + o for q, o in zip(parts, offsets)])
    visible, share = np.zeros(len(tris)), np.zeros(len(tris))
    poses = [("A_TPose", 0.0, {})] + [(CLIPS[c][0], t, CLIPS[c][2]) for c, t in (("idle", 0.0), ("phone", 0.0), ("walk", 0.0), ("walk", 0.5), ("sit", 0.0))]
    for clip, t, pose in poses:
        r, o = rig.play(clip, np.array([t]), **pose)
        hits, part_of = seen(np.concatenate([skinned(q, r[0], o[0])[0] for q in parts]), tris)
        visible, share = visible + hits, share + part_of / len(poses)
    # Inside the mouth and the nose a few glances get in: the face needs more than that.
    inner = np.zeros(len(tris), bool)
    face = parts[0].v[parts[0].tris].mean(1) - rig.lips
    inner[:len(face)] = (np.linalg.norm(face, axis=1) < 0.05) & (share[:len(face)] < 0.07)
    visible = (visible > 2) & ~inner
    for q, mine in zip(parts, np.split(visible, np.cumsum([len(q.tris) for q in parts])[:-1])):
        q.keep(mine)
    fill_unused(skin)  # the texels of the mouth's inside take the colour of the lips
    close_mouth(skin, rig)
    renew_normals(skin, skin.tris, skin.w[:, head[0]] > 0.3, 4)
    middle = parts[1].v.mean(0) + [0.0, 0.02, -0.07]
    ball = parts[3].v - middle
    parts[3].n = parts[3].n * 0.4 + ball / np.linalg.norm(ball, axis=1, keepdims=True) * 0.6
    parts[3].n /= np.linalg.norm(parts[3].n, axis=1, keepdims=True)
    parts.append(phone_part(rig))
    return parts, rig


def skinned(part, r, o):
    m = np.einsum("vb,bij->vij", part.w, r)
    pos = np.einsum("vij,vj->vi", m, part.v) + part.w @ o
    n = np.einsum("vij,vj->vi", m, part.n)
    return pos, n / np.maximum(np.linalg.norm(n, axis=1, keepdims=True), 1e-9)


REACH = {"side": (0, 0.006), "front": (2, 0.015), "up": (1, 0.002)}  # axis a hand moves along, gap to the body (m)


def clear_hands(parts, rig, r, o, clear):
    """Moves the hands (the same way in all frames) out of the body: these people are wider than the clips' rig."""
    group = lambda *kinds: [i for i, b in enumerate(rig.order) if b[4:].split(".")[0] in kinds]
    arm = group("upper_arm", "forearm", "hand", *FINGERS)
    solid = [q for q in parts if q.name in ("skin", "suit")]
    for side, way in clear.items():
        axis, gap = REACH[way]
        sign = -1.0 if way == "side" and side == "R" else 1.0
        flat = [k for k in range(3) if k != axis]
        body = group("hips", "thigh", "shin") if way == "up" else [i for i in range(len(rig.order)) if i not in arm]
        mine = [i for i in group("hand", "forearm", *FINGERS) if rig.order[i].endswith(side) and not (way == "up" and "forearm" in rig.order[i])]

        def gaps(k):
            """-> points of the hand in frame k, how far each is outside the body (inf: nothing there)"""
            wall, hand = np.full((400, 400), -np.inf), []
            for q in solid:
                v = skinned(q, r[k], o[k])[0]
                tris = q.tris[(q.w[:, body].sum(1) > 0.6)[q.tris].all(1)]
                if len(tris):
                    t, b = surface_points(v, tris, 0.008)
                    at = (v[tris[t]] * b[:, :, None]).sum(1)
                    np.maximum.at(wall, tuple((at[:, flat] * 100 + 200).astype(int).clip(0, 399).T), at[:, axis] * sign)
                tris = q.tris[(q.w[:, mine].sum(1) > 0.6)[q.tris].all(1)]
                if len(tris):
                    t, b = surface_points(v, tris, 0.006)
                    hand.append((v[tris[t]] * b[:, :, None]).sum(1))
            hand = np.concatenate(hand)
            return hand, hand[:, axis] * sign - wall[tuple((hand[:, flat] * 100 + 200).astype(int).clip(0, 399).T)]

        if way == "up":  # flat on the thigh: heel and finger tips equally high above it, then both edges of the hand
            wrist, tip = rig.order.index(f"DEF-hand.{side}"), rig.order.index(f"DEF-f_middle.03.{side}")
            for step in range(8):
                hand, d = gaps(0)
                start = r[0, wrist] @ rig.bones[rig.order[wrist]][1] + o[0, wrist]
                along = (r[0, tip] @ rig.bones[rig.order[tip]][2] + o[0, tip] - start) * [1.0, 0.0, 1.0]
                far = np.linalg.norm(along)
                across = np.cross([0.0, 1.0, 0.0], along / far)
                share, wide, axle = (hand - start) @ along / far ** 2, far, across
                if step % 2:
                    share, axle = (hand - start) @ across, -along / far
                    low, high = np.percentile(share, [5, 95])
                    share, wide = (share - low) / (high - low), high - low
                near, away = d[share < 0.4].min(), d[share > 0.6].min()
                if np.isfinite(near - away):
                    rig.turn_hand(r, o, side, about(axle, float(np.clip((away - near) / (0.6 * wide), -0.2, 0.2))))
        move = max(-gaps(k)[1].min() for k in range(0, len(r), max(1, len(r) // 12))) + gap
        if way == "front":  # only as far as it touches; elsewhere it rests on the body
            move = max(move, 0.0)
        if np.isfinite(move):
            rig.move_hand(r, o, side, np.eye(3)[axis] * sign * max(move, -0.12))


def rims(part, tris):
    """The open edges of these triangles -> closed lines of vertices, around the holes against the triangles."""
    spot = welded(part.v)
    label = part.islands()
    ahead = {(a, b) for t in spot[tris] for a, b in ((t[0], t[1]), (t[1], t[2]), (t[2], t[0]))}
    follow = {}
    for a, b in ahead:
        if (b, a) not in ahead and a != b:
            follow.setdefault(b, []).append(a)
    corner = {}
    main = np.bincount(label[tris[:, 0]]).argmax()
    for x in np.unique(tris):
        if spot[x] not in corner or label[x] == main:
            corner[spot[x]] = x
    out = []
    while follow:
        start = next(iter(follow))
        loop, x = [], start
        while x in follow:
            if x in loop:  # a figure of eight: its closed part first
                break
            loop.append(x)
            x = follow[x][-1]
        ring = loop[loop.index(x):] if x in loop else loop
        for y in ring:
            follow[y].pop()
            if not follow[y]:
                del follow[y]
        if x in ring and len(ring) >= 3:
            out.append([corner[y] for y in ring])
    return out


def skirt_weights(suit, rig):
    """A skirt goes with the thighs, not with shins and hips: its back would hang down behind the knees of who sits."""
    w, hip = suit.w, rig.bones["DEF-thigh.L"][1][1]
    low = np.clip((hip - 0.05 - suit.v[:, 1]) / 0.15, 0.0, 1.0)  # 0 at the hips, 1 well below
    trunk = rig.order.index("DEF-hips")
    down = w[:, trunk] * low
    w[:, trunk] -= down
    left = np.clip(0.5 + suit.v[:, 0] / 0.1, 0.0, 1.0)
    for side, share in (("L", left), ("R", 1.0 - left)):
        thigh, shin = (rig.order.index(f"DEF-{b}.{side}") for b in ("thigh", "shin"))
        w[:, thigh] += w[:, shin] + down * share
        w[:, shin] = 0.0


def close_hem(suit, tris):
    """Cloth across the lower opening of a skirt: nobody looks into it when she sits, the legs go through."""
    length = lambda ring: np.linalg.norm(suit.v[ring] - suit.v[np.roll(ring, 1)], axis=1).sum()
    hem = min((ring for ring in rims(suit, tris) if length(ring) > 0.5), key=lambda ring: suit.v[ring][:, 1].mean())
    return np.array([[hem[i] for i in t] for t in span_hole(suit.v[hem])])


def close_mouth(skin, rig):
    """Closes the holes that are left of mouth and nostrils once their insides are gone."""
    new = []
    for ring in rims(skin, skin.tris):
        at = skin.v[ring]
        if len(ring) <= 90 and (np.linalg.norm(at - rig.lips, axis=1) < 0.055).all():
            new += [[ring[i] for i in t] for t in span_hole(at)]
    if new:
        skin.tris = np.concatenate([skin.tris, np.array(new)])
        skin.label = None


PHONE = np.array([0.036, 0.074, 0.005])  # m, half sizes: across, along, thick


def phone_part(rig):
    """What people with the clip "phone" look at; finish() puts it into the hand there and folds it away elsewhere."""
    corner = np.array([[x, y, z] for z in (-1, 1) for y in (-1, 1) for x in (-1, 1)], float)
    sides = [(4, 5, 7, 6), (1, 0, 2, 3), (0, 1, 5, 4), (3, 2, 6, 7), (0, 4, 6, 2), (5, 1, 3, 7)]  # screen first
    uv = np.array([[0.55, 0.05], [0.95, 0.05], [0.95, 0.95], [0.55, 0.95], [0.05, 0.05], [0.45, 0.05], [0.45, 0.95], [0.05, 0.95]])
    faces = [[(v, k + (0 if side == 0 else 4)) for k, v in enumerate(q)] for side, q in enumerate(sides)]
    texture = np.full((64, 64, 3), 0.03)
    texture[:, 32:] = [0.55, 0.68, 0.80]
    weights = np.zeros((8, len(rig.order)))
    weights[:, rig.order.index("DEF-hand.R")] = 1.0
    part = Part("phone", corner * PHONE, uv, faces, weights, texture)
    a, b, c = (part.v[part.tris[:, k]] for k in range(3))
    part.n[part.tris.reshape(-1)] = (np.cross(b - a, c - a) / np.linalg.norm(np.cross(b - a, c - a), axis=1, keepdims=True)).repeat(3, 0)
    part.place = part.v.copy()
    return part


def hold_phone(part, rig, r, o, shown):
    """-> positions and normals of the phone in this pose: over the palm, the screen towards the eyes."""
    hand = rig.order.index("DEF-hand.R")
    at = r[hand] @ rig.bones["DEF-hand.R"][2] + o[hand]
    if not shown:
        return np.tile(at, (len(part.v), 1)), part.n
    eyes = r[rig.order.index("DEF-head")] @ (rig.lips + [0.0, 0.07, 0.0]) + o[rig.order.index("DEF-head")]
    z = (eyes - at) / np.linalg.norm(eyes - at)
    x = np.cross([0.0, 1.0, 0.0], z)
    x /= np.linalg.norm(x)
    turn = np.stack([x, np.cross(z, x), z], 1)
    return part.place @ turn.T + at + z * 0.018 + np.cross(z, x) * 0.012, part.n @ turn.T


def span_hole(at):
    """Triangles over a closed line with the least total area."""
    n = len(at)
    best, cut = np.zeros((n, n)), np.zeros((n, n), int)
    for gap in range(2, n):
        for i in range(n - gap):
            j = i + gap
            k = np.arange(i + 1, j)
            area = np.linalg.norm(np.cross(at[k] - at[i], at[j] - at[i]), axis=1)
            total = best[i, k] + best[k, j] + area
            c = int(np.argmin(total))
            best[i, j], cut[i, j] = total[c], k[c]
    out, todo = [], [(0, n - 1)]
    while todo:
        i, j = todo.pop()
        if j - i >= 2:
            k = cut[i, j]
            out.append((i, k, j))
            todo += [(i, k), (k, j)]
    return out


def drop_socks(shoes, suit):
    """Socks inside trouser legs would poke through them; what is near the hem stays."""
    hem = suit.v[:, 1].min()
    if hem < 0.25:  # a skirt covers no socks
        shoes.keep(~(shoes.v[shoes.tris][:, :, 1] > hem + 0.025).any(1))


def pieces(part):
    """-> label per triangle: the same for triangles that hang together"""
    tris = welded(part.v)[part.tris]
    root = np.arange(tris.max() + 1)
    while True:
        low = root[tris].min(1)
        new = root.copy()
        for k in range(3):
            np.minimum.at(new, tris[:, k], low)
        new = new[new]
        if (new == root).all():
            return root[tris[:, 0]]
        root = new


def drop_buttons(suit, area=0.0016):
    """Loose bits smaller than this (m2) only turn into splinters."""
    piece = pieces(suit)
    a, b, c = (suit.v[suit.tris[:, k]] for k in range(3))
    size = np.bincount(piece, np.linalg.norm(np.cross(b - a, c - a), axis=1) / 2)
    suit.keep(size[piece] > area)


def paint_scalp(skin, under, hair):
    """The skin below the hair takes its colour: gaps between the strands show no bald head."""
    size = skin.texture.shape[0]
    tris = skin.tris[under[skin.tris].any(1)]
    at = np.column_stack([skin.uv[:, 0] * size, (1 - skin.uv[:, 1]) * size, np.zeros(len(skin.uv))])
    t, b = surface_points(at, tris, 0.6)
    to = (at[tris[t]] * b[:, :, None]).sum(1).astype(int).clip(0, size - 1)
    share = np.zeros((size, size))
    np.maximum.at(share, (to[:, 1], to[:, 0]), np.clip(((under[tris[t]] * b).sum(1) - 0.35) * 3.0, 0, 1))
    used = (hair.uv[np.unique(hair.tris)] * (hair.texture.shape[0] - 1)).astype(int)
    color = np.median(hair.texture[hair.texture.shape[0] - 1 - used[:, 1], used[:, 0]], axis=0) * 0.9
    skin.texture = skin.texture * (1 - share[:, :, None]) + color * share[:, :, None]


def tuck(skin, cover, depth=0.012):
    """Moves skin that lies under hair or clothes inwards, so that it never pokes through them."""
    t, b = surface_points(cover.v, cover.tris, 0.008)
    pts = (cover.v[cover.tris[t]] * b[:, :, None]).sum(1)
    pts = pts[np.unique(np.floor(pts / 0.007).astype(int), axis=0, return_index=True)[1]]
    cells = {}
    for k, c in enumerate(map(tuple, np.floor(pts / 0.035).astype(int))):
        cells.setdefault(c, []).append(k)
    around = [(x, y, z) for x in (-1, 0, 1) for y in (-1, 0, 1) for z in (-1, 0, 1)]
    under = np.zeros(len(skin.v), bool)
    for i in np.unique(skin.tris):
        c = np.floor(skin.v[i] / 0.035).astype(int)
        near = [k for o in around for k in cells.get((c[0] + o[0], c[1] + o[1], c[2] + o[2]), ())]
        if near:
            d = pts[near] - skin.v[i]
            up = d @ skin.n[i]
            under[i] = ((up > -0.006) & (up < 0.035) & ((d * d).sum(1) - up * up < 0.010 ** 2)).any()
    skin.v[under] -= skin.n[under] * depth
    return under


def fill_unused(part):
    """Spreads the colours at the rim of the used texels over the unused ones (push-pull): simplified
    triangles may cross gaps between them."""
    h, w, _ = part.texture.shape
    at = np.column_stack([part.uv[:, 0] * w, (1 - part.uv[:, 1]) * h, np.zeros(len(part.uv))])
    t, b = surface_points(at, part.tris, 0.8)
    to = (at[part.tris[t]] * b[:, :, None]).sum(1)
    used = np.zeros((h, w, 1))
    used[np.clip(to[:, 1].astype(int), 0, h - 1), np.clip(to[:, 0].astype(int), 0, w - 1)] = 1.0
    levels = [(part.texture * used, used)]
    while levels[-1][1].shape[0] > 1:
        levels.append(tuple(x.reshape(x.shape[0] // 2, 2, x.shape[1] // 2, 2, -1).mean((1, 3)) for x in levels[-1]))
    color = levels[-1][0] / np.maximum(levels[-1][1], 1e-9)
    for c, a in reversed(levels[:-1]):
        color = np.where(a > 0, c / np.maximum(a, 1e-9), color.repeat(2, 0).repeat(2, 1))
    part.texture = color


def dye_suit(part, what, rig):
    """Marks and greys the islands of the garment that takes the dye."""
    label = part.islands()
    knee = rig.bones["DEF-shin.L"][1][1]
    size = part.texture.shape[0]
    chosen = np.zeros(len(part.v), bool)
    for island in np.unique(label):
        ids = np.nonzero(label == island)[0]
        if what == "all" or part.v[ids, 1].min() > knee:  # trousers reach below the knee
            chosen[ids] = True
    if what in ("outer", "suit"):  # not the shirt below: it is redder (jacket) or white (suit)
        px = lambda ids: part.texture[np.clip(((1 - part.uv[ids, 1]) * size).astype(int), 0, size - 1),
                                      np.clip((part.uv[ids, 0] * size).astype(int), 0, size - 1)]
        for island in np.unique(label[chosen]):
            ids = np.nonzero(label == island)[0]
            c = px(ids).mean(0)
            chosen[ids] = c[0] - c[1] < 0.02 if what == "outer" else c.mean() < 0.4
    part.dye = chosen.astype(float)
    tris = part.tris[chosen[part.tris[:, 0]]]
    at = np.column_stack([part.uv * size, np.zeros(len(part.uv))])
    t, b = surface_points(at, tris, 0.7)
    to = (at[tris[t]] * b[:, :, None]).sum(1)
    mask = np.zeros((size, size), bool)
    mask[np.clip((size - to[:, 1]).astype(int), 0, size - 1), np.clip(to[:, 0].astype(int), 0, size - 1)] = True
    mask = np.asarray(Image.fromarray(mask).convert("L").filter(ImageFilter.MaxFilter(5))) > 0
    dyeable(part.texture, mask)


def motion(name, parts, rig, lib, clip, frames):
    """-> rotations, offsets of a clip as this person does it"""
    source, _, pose = CLIPS[clip]
    if PEOPLE[name].get("skirt") and clip.startswith("sit"):
        pose = {**pose, "knees": 0.06}
    r, o = rig.play(source, np.arange(frames) * lib.length(source) / frames, **pose)
    clear_hands(parts, rig, r, o, pose["clear"])
    return r, o


def finish(name, parts, rig, lib, out):
    """Simplify, pack, bake, write. -> dict for the preview"""
    # The skin's loose pieces: the head with neck and chest, the rest are arms, hands and legs. (Cut
    # anywhere else, the two sides would shrink apart.)
    head_bones = [rig.order.index(b) for b in ("DEF-head", "DEF-neck")]
    near, far = [], []
    for part in parts:
        if part.name == "skin":
            piece = pieces(part)
            is_head = piece == np.bincount(piece, part.w[:, head_bones].sum(1)[part.tris].mean(1)).argmax()
            chunks = [("head", part.tris[is_head]), ("hands", part.tris[~is_head])]
        else:
            chunks = [(part.name, part.tris)]
        n, f = [], []
        for kind, tris in chunks:
            if len(tris):
                n.append(simplify(part, tris, BUDGET[kind][0]))
                f.append(simplify(part, n[-1], BUDGET[kind][1]))
        near.append(np.concatenate(n))
        far.append(np.concatenate(f))
        part.tris = np.concatenate([near[-1], far[-1]])
        if part.name not in ("hair", "phone"):  # the simplified shape has its own creases; the face keeps its smooth ones
            renew_normals(part, near[-1], part.w[:, head_bones].sum(1) < 0.3 if part.name == "skin" else np.ones(len(part.v), bool))
        if part.name == "suit" and PEOPLE[name].get("skirt"):
            near[-1], far[-1] = (np.concatenate([t, close_hem(part, t)]) for t in (near[-1], far[-1]))
            part.tris = np.concatenate([near[-1], far[-1]])
    atlas = pack(parts, [q.texture for q in parts], {"skin": 1.5, "eyes": 0.2, "suit": 1.0, "hair": 0.55, "shoes": 0.35, "phone": 0.03})
    # One vertex list.
    sub, count, near_all, far_all = [], 0, [], []
    for part, n, f in zip(parts, near, far):
        used = np.unique(part.tris)
        remap = np.full(len(part.v), -1)
        remap[used] = np.arange(len(used)) + count
        near_all.append(remap[n])
        far_all.append(remap[f])
        sub.append(used)
        count += len(used)
    near_all, far_all = np.concatenate(near_all), np.concatenate(far_all)
    # Far vertices first: the far mesh then needs only the start of the vertex buffer.
    first = np.unique(far_all)
    order = np.concatenate([first, np.setdiff1d(np.arange(count), first)])
    place = np.empty(count, int)
    place[order] = np.arange(count)
    near_all, far_all = place[near_all], place[far_all]
    join = lambda key: np.concatenate([getattr(q, key)[s] for q, s in zip(parts, sub)])[order]
    uv, dye = join("uv"), join("dye")
    pos_rows, nrm_rows, clips = [], [], {}
    for clip, (source, rate, _) in CLIPS.items():
        length = lib.length(source)
        frames = max(2, round(length * rate))
        r, o = motion(name, parts, rig, lib, clip, frames)
        pos, nrm = [], []
        for k in range(frames):
            a = [hold_phone(q, rig, r[k], o[k], clip == "phone") if q.name == "phone" else skinned(q, r[k], o[k]) for q in parts]
            pos.append(np.concatenate([x[0][s] for x, s in zip(a, sub)])[order])
            nrm.append(np.concatenate([x[1][s] for x, s in zip(a, sub)])[order])
        pos, nrm = np.array(pos), np.array(nrm)
        speed = 0.0
        if clip.startswith("sit"):
            pos[:, :, 1] -= seat_height(parts, sub, order, pos)
            pos[:, :, 2] -= np.mean([o[k, 0] + r[k, 0] @ rig.bones["DEF-hips"][1] for k in range(frames)], 0)[2]
        else:
            pos[:, :, 1] -= pos[:, :, 1].min(1, keepdims=True)
            if clip == "walk":
                speed = walk_speed(pos, length)
        turn = np.array([-1.0, 1.0, -1.0])  # face -z
        clips[clip] = {"row": sum(len(x) for x in pos_rows), "frames": frames, "length": round(float(length), 4), "speed": round(float(speed), 3)}
        pos_rows.append(np.concatenate([pos, pos[:1]]) * turn)
        nrm_rows.append(np.concatenate([nrm, nrm[:1]]) * turn)
    pos, nrm = np.concatenate(pos_rows), np.concatenate(nrm_rows)
    meta = {"name": name, "vertices": count, "far_vertices": len(first), "near": len(near_all) * 3, "far": len(far_all) * 3,
            "rows": len(pos), "clips": clips, "marks": marks(parts, sub, order, near_all, rig), "height": round(float(pos[0, :, 1].max()), 3)}
    head = json.dumps(meta, sort_keys=True).encode()
    with open(out / f"{name}.bin", "wb") as f:
        f.write(struct.pack("<I", len(head)) + head)
        for a, kind in ((uv, "<f4"), (dye, "<f4"), (near_all, "<i4"), (far_all, "<i4")):
            f.write(a.astype(kind).tobytes())
        f.write(np.concatenate([pos, np.ones(pos.shape[:2] + (1,))], 2).astype("<f2").tobytes())
        f.write(np.concatenate([np.round(nrm * 127.5 + 127.5), np.full(nrm.shape[:2] + (1,), 255)], 2).astype("u1").tobytes())
    Image.fromarray((np.clip(atlas, 0, 1) * 255).round().astype("u1")).save(out / f"{name}.png", optimize=True)
    print(json.dumps({k: x for k, x in meta.items() if k != "marks"}))
    return {"meta": meta, "uv": uv, "dye": dye, "near": near_all, "far": far_all, "pos": pos, "nrm": nrm, "atlas": atlas}


def marks(parts, sub, order, tris, rig):
    """What the unit test measures the baked people by: vertices of the hands and around elbows and wrists
    (with their mean distance from the middle in the bind pose, m), near triangles of trunk and legs."""
    w = np.concatenate([q.w[s] * (q.name in ("skin", "suit")) for q, s in zip(parts, sub)])[order]
    v = np.concatenate([q.v[s] for q, s in zip(parts, sub)])[order]
    kinds = [b[4:].split(".")[0] for b in rig.order]
    share = lambda names, side="": w[:, [i for i, k in enumerate(kinds) if k in names and rig.order[i].endswith(side)]].sum(1)
    near = np.isin(np.arange(len(v)), tris)
    out = {}
    for side in "LR":
        upper, fore, hand = share(("upper_arm",), side), share(("forearm",), side), share(("hand", *FINGERS), side)
        for joint, a, b in (("elbow", upper, fore), ("wrist", fore, hand)):
            ring = np.nonzero(near & (a > 0.2) & (b > 0.2))[0]
            out[f"{joint}_{side}"] = ring.tolist()
            out[f"{joint}_{side}_size"] = round(float(np.linalg.norm(v[ring] - v[ring].mean(0), axis=1).mean()), 5)
        out[f"hand_{side}"] = np.nonzero(near & (hand > 0.9))[0].tolist()
    arms = share(("upper_arm", "forearm", "hand", *FINGERS))
    solid, legs = near & (arms < 0.4) & (w.sum(1) > 0.5), share(("hips", "thigh", "shin")) > 0.6
    out["trunk"] = np.nonzero(solid[tris].all(1))[0].tolist()
    out["legs"] = np.nonzero((solid & legs)[tris].all(1))[0].tolist()
    return out


def seat_height(parts, sub, order, pos):
    """The cushion under the hips and thighs: the lowest point there."""
    w = np.concatenate([q.w[s] for q, s in zip(parts, sub)])[order]
    return pos[:, w[:, 0] > 0.25, 1].min()


def walk_speed(pos, length):
    """How fast the planted foot slides back (m/s) = how fast the figure must move to not slide."""
    frames = len(pos)
    step = np.roll(pos, -1, 0) - pos
    down = (pos[:, :, 1] < 0.03) & (np.roll(pos, -1, 0)[:, :, 1] < 0.03)
    return float(np.median(-step[:, :, 2][down])) * frames / length


def draw(b, row, mesh, yaw, pitch=0.1, size=320, span=1.95, dye=(0.35, 0.5, 0.75), at=0.92):
    v, n, tris = b["pos"][row], b["nrm"][row], b[mesh]
    r, u, f = view_axes(yaw, pitch)
    t, bary = surface_points(v, tris, span / size)
    corners = tris[t]
    pts = (v[corners] * bary[:, :, None]).sum(1)
    nn = (n[corners] * bary[:, :, None]).sum(1)
    uv = (b["uv"][corners] * bary[:, :, None]).sum(1)
    front = np.cross(v[tris[:, 1]] - v[tris[:, 0]], v[tris[:, 2]] - v[tris[:, 0]]) @ f > 0
    nn = np.where(front[t][:, None], nn, -nn)  # both sides are drawn, like in the game
    c = b["atlas"][np.clip((uv[:, 1] * ATLAS).astype(int), 0, ATLAS - 1), np.clip((uv[:, 0] * ATLAS).astype(int), 0, ATLAS - 1)]
    d = b["dye"][corners[:, 0]][:, None]
    light = 0.45 + 0.6 * np.clip(nn @ (np.array([0.3, 0.7, 0.0]) + 0.6 * f), 0, None)
    c = np.clip(c * (1 - d + d * np.array(dye)) * light[:, None], 0, 1)
    x = np.floor((pts @ r) / span * size + size / 2).astype(int)
    y = np.floor(size / 2 - ((pts - [0, at, 0]) @ u) / span * size).astype(int)
    ok = (x >= 0) & (x < size) & (y >= 0) & (y < size)
    image = np.full((size, size, 3), 0.62)
    order = np.argsort((pts @ f)[ok])
    image[y[ok][order], x[ok][order]] = c[ok][order]
    return image


def preview(b, folder):
    c = b["meta"]["clips"]
    big = dict(size=320)
    top = [draw(b, 0, "near", y, **big) for y in (np.pi, np.pi + 0.8, np.pi / 2, 0.0)] + [
        draw(b, 0, "near", np.pi + 0.4, size=320, span=0.5, at=b["meta"]["height"] - 0.17)]
    low = [draw(b, c["walk"]["row"] + k, "near", np.pi / 2 + 0.3, **big) for k in (0, c["walk"]["frames"] // 4)] + [
        draw(b, c["sit"]["row"], "near", np.pi / 2 + 0.5, at=0.3, **big), draw(b, c["phone"]["row"], "near", np.pi + 0.6, **big), draw(b, c["hold"]["row"], "near", np.pi + 0.6, at=1.05, **big)]
    sheet = np.concatenate([np.concatenate(top, 1), np.concatenate(low, 1)])
    Image.fromarray((sheet * 255).astype("u1")).save(folder / f"{b['meta']['name']}.png")


def main():
    a = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    for k in ("makehuman", "system-assets", "clips", "out"):
        a.add_argument(f"--{k}", type=Path, required=True)
    a.add_argument("--preview", type=Path)
    a.add_argument("--only", choices=PEOPLE)
    args = a.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    lib = ClipLibrary(args.clips)
    base = load_obj(args.makehuman / "makehuman/data/3dobjs/base.obj")
    for name, p in PEOPLE.items():
        if args.only in (None, name):
            parts, rig = build(p, args, lib, base)
            b = finish(name, parts, rig, lib, args.out)
            if args.preview:
                args.preview.mkdir(parents=True, exist_ok=True)
                preview(b, args.preview)


if __name__ == "__main__":
    sys.exit(main())
