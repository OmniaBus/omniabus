#!/usr/bin/env python3
"""Builds the exterior model of the 12 m city bus as a binary glTF.

Usage: python3 tools/models/make_bus.py [out.glb]
       (default: game/assets/vehicles/bus-linz-ag/model.glb)

A generic two-axle low-floor solo bus (proportions of a Mercedes-Benz Citaro / MAN Lion's
City) in a "Linz Linien"-like look: glossy black upper body and window band, silver skirt,
thin orange cant-rail stripe, orange front corners, white roof. No logos or trademarks.

Only the Python standard library is needed, and the output is deterministic (no randomness,
fixed iteration order), so re-running gives a byte-identical file.

Vehicle frame = Godot frame: x right, y up, -z forward; origin on the ground below the body
centre at nominal ride height. Wheel positions and body size match the physics
(src/sim/bus_params.h, game/bus/bus.gd). Node names are documented in
game/assets/vehicles/bus-linz-ag/README.md.
"""
import json
import math
import struct
import sys
from pathlib import Path

FORMAT_VERSION = "0.1"

# --- Dimensions (m), shared with the physics ------------------------------------------------
HALF_W = 2.55 / 2.0
HALF_L = 12.135 / 2.0  # collision box length in bus.gd
FLOOR = 0.35  # body bottom above ground (bus.gd BODY_BOTTOM)
ROOF = 2.92  # roof skin; the AC unit reaches 3.10 (collision box top)
FRONT_AXLE_Z = -3.2625  # bus_params.h: 2.805 m behind the front face
WHEELBASE = 5.845
REAR_AXLE_Z = FRONT_AXLE_Z + WHEELBASE
WHEEL_RADIUS = 0.478  # 275/70 R22.5
WHEEL_Y = 0.83 - 0.35  # suspension mount height - nominal length
FRONT_WHEEL_X = 1.05
REAR_WHEEL_X = 0.90  # centre of the twin tyres

ZF, ZR = -HALF_L, HALF_L
RX = 0.28  # horizontal radius of all body edges
RY_TOP, RY_BOT = 0.25, 0.06
RZ_FRONT, RZ_REAR = 0.30, 0.22

# --- Body features -------------------------------------------------------------------------
SKIRT_TOP = 0.98  # silver below, black above
WIN_BOT, WIN_TOP = 1.12, 2.52  # side windows
DOOR_TOP = 2.42
CAB_Z = -4.25  # driver's cab partition
CAB_FLOOR = 0.37  # passenger floor = cab floor, 1 cm above the door leaves' bottom edge
DOORS = [(-5.75, -4.55), (-1.25, 0.05), (3.30, 4.60)]  # right side, front to rear (z0, z1)
LEFT_PANES = [(-5.745, -4.30), (-4.22, -2.90), (-2.82, -1.50), (-1.42, -0.10), (-0.02, 1.30),
              (1.38, 2.70), (2.78, 4.10), (4.18, 5.55)]
RIGHT_PANES = [(-4.47, -2.90), (-2.82, -1.33), (0.13, 1.30), (1.38, 2.70), (2.78, 3.22),
               (4.68, 5.55)]
ARCHES = [(FRONT_AXLE_Z, 0.62), (REAR_AXLE_Z, 0.58)]  # (centre z, radius)
HOUSING_X = 0.55  # inner wall of the wheel housings (room for the steered front wheels)
WINDSCREEN = (1.19, 1.00, 2.60)  # half width, bottom, top
FRONT_LAMP_Y = (0.66, 0.90)
HEADLIGHT_X = (0.58, 1.10)
DISPLAY_FRONT = (0.95, 2.62, 2.82)  # half width, bottom, top
DISPLAY_SIDE = (-4.40, -3.00, 2.20, 2.48)  # z0, z1, y0, y1 (right side, behind door 1)
DISPLAY_REAR = (0.55, 2.52, 2.72)
REAR_WINDOW = (0.95, 1.55, 2.45)
TAIL_Y = (0.85, 1.35)
REAR_IND_Y = (1.37, 1.52)
PLATE_FRONT = (0.26, 0.40, 0.52)
PLATE_REAR = (0.26, 0.58, 0.70)
BUMPER_TOP = 0.62
TRIM_BOT = 0.60  # chrome trim strip across the front below the lamps

# Small or hidden parts whose shadows nobody would miss (saves shadow draw calls).
NO_SHADOW = {"omniabus": {"cast_shadow": False}}

# LOD visibility ranges (m) — read by game/bus/bus.gd from the node names.
LOD_RANGES = {"LOD0": (0.0, 40.0), "LOD1": (40.0, 150.0), "LOD2": (150.0, 0.0),
              "LOD01": (0.0, 150.0), "Interior": (0.0, 40.0)}


# --- Materials -----------------------------------------------------------------------------
def srgb(c):
    return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4


# Geometry is tagged with colour names; on export they map onto a few shared materials and the
# colour goes into the vertex colours (COLOR_0). Fewer materials = fewer draw calls (the model
# measured ~0.1 ms more per 10 draw calls on the UHD 630).
COLOURS = {
    # name: (sRGB colour, material)
    "Paint_Black": ((0.018, 0.018, 0.02), "Paint"),
    "Paint_Silver": ((0.70, 0.71, 0.73), "Paint"),
    "Paint_Orange": ((0.95, 0.42, 0.08), "Paint"),
    "Paint_White": ((0.90, 0.90, 0.88), "Paint"),
    "Chrome": ((0.80, 0.80, 0.82), "Paint"),
    "Glass_Dark": (None, "Window"),
    "Door_Glass": ((0.07, 0.085, 0.10), "Glass"),
    "Frame_Black": ((0.02, 0.02, 0.022), "Glass"),
    "Mirror": ((0.55, 0.57, 0.60), "Glass"),
    "Glass_Clear": (None, "Glass_Clear"),
    "Rubber": ((0.045, 0.045, 0.045), "Matte"),
    "Plastic_Black": ((0.06, 0.06, 0.065), "Matte"),
    "Plastic_Grey": ((0.62, 0.63, 0.63), "Matte"),
    "Rim_Silver": ((0.72, 0.72, 0.74), "Matte"),
    "Plate": ((0.92, 0.92, 0.92), "Matte"),
    "Interior": ((0.30, 0.31, 0.33), "Interior"),
    "Ceiling": ((0.78, 0.78, 0.76), "Interior"),
    "Floor": ((0.20, 0.20, 0.21), "Interior"),
    "Pole": ((0.90, 0.68, 0.08), "Interior"),
    # Coarse inner box of the far body LODs (Matte: no extra draw call there).
    "Inner_Dark": ((0.12, 0.12, 0.13), "Matte"),
    "Inner_Light": ((0.55, 0.55, 0.53), "Matte"),
    "Cab_Black": ((0.06, 0.06, 0.065), "Interior"),
    "Seat": ((0.10, 0.12, 0.20), "Interior"),
    "Lamp_Head": (None, "Lamp_Head"),
    "Lamp_Tail": (None, "Lamp_Tail"),
    "Lamp_Indicator": (None, "Lamp_Indicator"),
    "Display": (None, "Display"),
}

MATERIALS = {
    # name: (sRGB base colour or None = vertex colours, metallic, roughness, extra)
    "Paint": (None, 0.1, 0.25, {}),
    "Glass": (None, 0.5, 0.03, {}),
    # Side/rear windows: tinted, the saloon shows through; glow = lit interior.
    "Window": ((0.03, 0.04, 0.05), 0.5, 0.03, {"alpha": 0.82}),
    "Matte": (None, 0.0, 0.75, {}),
    "Interior": (None, 0.0, 0.8, {"double": True}),
    "Glass_Clear": ((0.08, 0.10, 0.11), 0.2, 0.02, {"alpha": 0.5}),
    "Lamp_Head": ((0.85, 0.86, 0.88), 0.4, 0.1, {}),
    "Lamp_Tail": ((0.55, 0.04, 0.04), 0.0, 0.2, {}),
    "Lamp_Indicator": ((0.95, 0.50, 0.08), 0.0, 0.2, {}),
    "Display": ((0.02, 0.02, 0.022), 0.0, 0.3, {}),
}
MATERIAL_INDEX = {name: i for i, name in enumerate(MATERIALS)}


# --- Small vector helpers ------------------------------------------------------------------
def add(a, b):
    return (a[0] + b[0], a[1] + b[1], a[2] + b[2])


def sub(a, b):
    return (a[0] - b[0], a[1] - b[1], a[2] - b[2])


def mul(a, s):
    return (a[0] * s, a[1] * s, a[2] * s)


def dot(a, b):
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]


def cross(a, b):
    return (a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0])


def norm(a):
    length = math.sqrt(dot(a, a))
    return (0.0, 1.0, 0.0) if length < 1e-12 else mul(a, 1.0 / length)


def rot_x(a):
    c, s = math.cos(a), math.sin(a)
    return ((1, 0, 0), (0, c, -s), (0, s, c))


def rot_y(a):
    c, s = math.cos(a), math.sin(a)
    return ((c, 0, s), (0, 1, 0), (-s, 0, c))


def rot_z(a):
    c, s = math.cos(a), math.sin(a)
    return ((c, -s, 0), (s, c, 0), (0, 0, 1))


def mat_mul(m, n):
    return tuple(tuple(sum(m[i][k] * n[k][j] for k in range(3)) for j in range(3)) for i in range(3))


def mat_vec(m, v):
    return (dot(m[0], v), dot(m[1], v), dot(m[2], v))


def mat_to_quat(m):
    """Rotation matrix (rows) -> glTF quaternion (x, y, z, w)."""
    tr = m[0][0] + m[1][1] + m[2][2]
    if tr > 0:
        s = math.sqrt(tr + 1.0) * 2
        return ((m[2][1] - m[1][2]) / s, (m[0][2] - m[2][0]) / s, (m[1][0] - m[0][1]) / s, 0.25 * s)
    if m[0][0] > m[1][1] and m[0][0] > m[2][2]:
        s = math.sqrt(1.0 + m[0][0] - m[1][1] - m[2][2]) * 2
        return (0.25 * s, (m[0][1] + m[1][0]) / s, (m[0][2] + m[2][0]) / s, (m[2][1] - m[1][2]) / s)
    if m[1][1] > m[2][2]:
        s = math.sqrt(1.0 + m[1][1] - m[0][0] - m[2][2]) * 2
        return ((m[0][1] + m[1][0]) / s, 0.25 * s, (m[1][2] + m[2][1]) / s, (m[0][2] - m[2][0]) / s)
    s = math.sqrt(1.0 + m[2][2] - m[0][0] - m[1][1]) * 2
    return ((m[0][2] + m[2][0]) / s, (m[1][2] + m[2][1]) / s, 0.25 * s, (m[1][0] - m[0][1]) / s)


IDENTITY = ((1, 0, 0), (0, 1, 0), (0, 0, 1))


# --- Mesh ----------------------------------------------------------------------------------
class Mesh:
    """Triangles grouped by material; vertices are shared per material when identical."""

    def __init__(self):
        self.prims = {}  # material -> [positions, normals, uvs, indices, lookup]

    def _vertex(self, prim, p, n):
        # Planar UV from the dominant normal axis (no textures yet, but importers like UVs).
        ax = max(range(3), key=lambda i: abs(n[i]))
        uv = (p[2], p[1]) if ax == 0 else ((p[0], p[2]) if ax == 1 else (p[0], p[1]))
        key = tuple(round(v, 5) for v in (*p, *n))
        idx = prim[4].get(key)
        if idx is None:
            idx = len(prim[0])
            prim[0].append(p)
            prim[1].append(n)
            prim[2].append(uv)
            prim[4][key] = idx
        return idx

    def tri(self, mat, a, b, c, na=None, nb=None, nc=None):
        face = cross(sub(b, a), sub(c, a))
        if dot(face, face) < 1e-14:
            return  # degenerate (collapsed by the wheel-arch snapping)
        if na is None:
            na = nb = nc = norm(face)
        elif dot(face, add(add(na, nb), nc)) <= 0.0:
            # Self-check: counter-clockwise from the side the normals point to (glTF front face).
            raise ValueError("%s triangle wound against its normals at %s" % (mat, a))
        prim = self.prims.setdefault(mat, [[], [], [], [], {}])
        prim[3].extend((self._vertex(prim, a, na), self._vertex(prim, b, nb), self._vertex(prim, c, nc)))

    def quad(self, mat, p, n=None):
        """Quad p[0..3], counter-clockwise seen from the front."""
        if n is None:
            self.tri(mat, p[0], p[1], p[2])
            self.tri(mat, p[0], p[2], p[3])
        else:
            self.tri(mat, p[0], p[1], p[2], n[0], n[1], n[2])
            self.tri(mat, p[0], p[2], p[3], n[0], n[2], n[3])

    def add_mesh(self, other, rot=IDENTITY, offset=(0.0, 0.0, 0.0), mirror_x=False, material=None):
        for mat, (pos, nrm, _uv, idx, _lk) in other.prims.items():
            mat = material or mat
            def tp(v):
                v = (-v[0], v[1], v[2]) if mirror_x else v
                return add(mat_vec(rot, v), offset)

            def tn(v):
                v = (-v[0], v[1], v[2]) if mirror_x else v
                return mat_vec(rot, v)

            for t in range(0, len(idx), 3):
                i, j, k = idx[t], idx[t + 1], idx[t + 2]
                if mirror_x:
                    j, k = k, j  # mirroring flips the winding
                self.tri(mat, tp(pos[i]), tp(pos[j]), tp(pos[k]), tn(nrm[i]), tn(nrm[j]), tn(nrm[k]))

    def triangle_count(self):
        return sum(len(p[3]) // 3 for p in self.prims.values())

    def empty(self):
        return not self.prims


def box(mesh, mat, lo, hi, faces="xXyYzZ"):
    """Axis-aligned box from corner lo to corner hi; `faces` picks the sides to emit
    (x = -x side, X = +x side, ...)."""
    x0, y0, z0 = lo
    x1, y1, z1 = hi
    sides = {
        "X": [(x1, y0, z1), (x1, y0, z0), (x1, y1, z0), (x1, y1, z1)],
        "x": [(x0, y0, z0), (x0, y0, z1), (x0, y1, z1), (x0, y1, z0)],
        "Y": [(x0, y1, z1), (x1, y1, z1), (x1, y1, z0), (x0, y1, z0)],
        "y": [(x0, y0, z0), (x1, y0, z0), (x1, y0, z1), (x0, y0, z1)],
        "Z": [(x0, y0, z1), (x1, y0, z1), (x1, y1, z1), (x0, y1, z1)],
        "z": [(x1, y0, z0), (x0, y0, z0), (x0, y1, z0), (x1, y1, z0)],
    }
    for f in faces:
        mesh.quad(mat, sides[f])


def hexahedron(mesh, mat, c):
    """Convex block from 8 corners: c[0..3] bottom ring, c[4..7] top ring (same order)."""
    mesh.quad(mat, [c[3], c[2], c[1], c[0]])
    mesh.quad(mat, [c[4], c[5], c[6], c[7]])
    for i in range(4):
        j = (i + 1) % 4
        mesh.quad(mat, [c[i], c[j], c[j + 4], c[i + 4]])


def beam(mesh, mat, a, b, t, up=(0.0, 1.0, 0.0)):
    """Square bar of thickness t from point a to point b."""
    d = norm(sub(b, a))
    side = norm(cross(d, up)) if abs(dot(d, up)) < 0.95 else norm(cross(d, (1.0, 0.0, 0.0)))
    up2 = cross(side, d)
    h = t * 0.5
    corners = []
    for end in (a, b):
        for sx, sy in ((-1, -1), (1, -1), (1, 1), (-1, 1)):
            corners.append(add(end, add(mul(side, sx * h), mul(up2, sy * h))))
    hexahedron(mesh, mat, [corners[0], corners[1], corners[2], corners[3],
                           corners[4], corners[5], corners[6], corners[7]])


def lathe(mesh, mat, profile, segments, rot=IDENTITY, offset=(0.0, 0.0, 0.0), cap=False):
    """Surface of revolution around the local x axis. profile = [(x, r), ...]; each profile
    edge gets its own normal (smooth around the axis): the edge direction turned by +90 deg in
    the (x, r) plane, so a profile running towards +x faces away from the axis and one running
    towards larger r faces -x. The cap at the last point faces +x."""
    rings = []
    for i in range(segments):
        a = 2.0 * math.pi * i / segments
        rings.append((math.cos(a), math.sin(a)))
    for k in range(len(profile) - 1):
        (x0, r0), (x1, r1) = profile[k], profile[k + 1]
        dx, dr = x1 - x0, r1 - r0
        length = math.hypot(dx, dr)
        if length < 1e-9:
            continue
        nx, nr = -dr / length, dx / length  # profile edge normal (rotated tangent)
        for i in range(segments):
            c0, s0 = rings[i]
            c1, s1 = rings[(i + 1) % segments]
            p = [(x0, r0 * c0, r0 * s0), (x0, r0 * c1, r0 * s1), (x1, r1 * c1, r1 * s1), (x1, r1 * c0, r1 * s0)]
            n = [(nx, nr * c0, nr * s0), (nx, nr * c1, nr * s1), (nx, nr * c1, nr * s1), (nx, nr * c0, nr * s0)]
            p = [add(mat_vec(rot, v), offset) for v in p]
            n = [mat_vec(rot, v) for v in n]
            # Wind counter-clockwise seen from the side the edge normal points to.
            if dot(cross(sub(p[1], p[0]), sub(p[3], p[0])), add(n[0], n[2])) < 0.0:
                p, n = p[::-1], n[::-1]
            mesh.quad(mat, [p[1], p[2], p[3], p[0]], [n[1], n[2], n[3], n[0]])
    if cap:
        x, r = profile[-1]
        centre = add(mat_vec(rot, (x, 0.0, 0.0)), offset)
        n = mat_vec(rot, (1.0, 0.0, 0.0))
        for i in range(segments):
            c0, s0 = rings[i]
            c1, s1 = rings[(i + 1) % segments]
            a = add(mat_vec(rot, (x, r * c0, r * s0)), offset)
            b = add(mat_vec(rot, (x, r * c1, r * s1)), offset)
            mesh.tri(mat, centre, a, b, n, n, n)


# --- Rounded body --------------------------------------------------------------------------
class RoundedBox:
    """A box with elliptic edges (separate radii per side). The surface is built from a grid
    on the plain box (q space) that is pushed onto the rounded shape; grid lines in q space
    are chosen so that feature edges (windows, doors, colour bands) land on grid lines."""

    def __init__(self, lo, hi, rx, ry, rz):
        self.lo, self.hi = lo, hi
        self.r_lo = (rx[0], ry[0], rz[0])
        self.r_hi = (rx[1], ry[1], rz[1])
        self.inner_lo = tuple(lo[i] + self.r_lo[i] for i in range(3))
        self.inner_hi = tuple(hi[i] - self.r_hi[i] for i in range(3))

    def project(self, q):
        inner, r, d = [], [], []
        for i in range(3):
            if q[i] < self.inner_lo[i]:
                inner.append(self.inner_lo[i])
                r.append(self.r_lo[i])
            elif q[i] > self.inner_hi[i]:
                inner.append(self.inner_hi[i])
                r.append(self.r_hi[i])
            else:
                inner.append(q[i])
                r.append(1.0)
            d.append(q[i] - inner[i])
        u = norm((d[0] / r[0], d[1] / r[1], d[2] / r[2]))
        p = (inner[0] + r[0] * u[0], inner[1] + r[1] * u[1], inner[2] + r[2] * u[2])
        n = norm((u[0] / r[0], u[1] / r[1], u[2] / r[2]))
        return p, n

    def lines(self, axis, nround, features, max_step):
        """Grid lines (q values) along one axis: rounding zones at uniform angles (0..45 deg,
        the other 45 deg come from the neighbouring face), feature positions (given on the
        surface, converted to q) and fill lines in flat stretches."""
        lo, hi = self.lo[axis], self.hi[axis]
        ilo, ihi = self.inner_lo[axis], self.inner_hi[axis]
        rlo, rhi = self.r_lo[axis], self.r_hi[axis]
        out = [lo, hi, ilo, ihi]
        for i in range(1, nround):
            t = math.tan(math.radians(45.0 * i / nround))
            out += [ilo - rlo * t, ihi + rhi * t]
        for p in features:
            if p <= lo or p >= hi:
                continue
            if p < ilo or p > ihi:
                inner, r = (ilo, rlo) if p < ilo else (ihi, rhi)
                s = abs(p - inner) / r
                if s >= 0.705:
                    continue  # on the other face's half of the edge
                q = inner + math.copysign(r * s / math.sqrt(1.0 - s * s), p - inner)
            else:
                q = p
            out.append(q)
        out.sort()
        merged = [out[0]]
        for v in out[1:]:
            if v - merged[-1] > 0.003:
                merged.append(v)
        filled = [merged[0]]
        for v in merged[1:]:
            gap = v - filled[-1]
            if gap > max_step and ilo <= filled[-1] and v <= ihi:
                n = int(math.ceil(gap / max_step))
                base = filled[-1]
                filled += [base + gap * k / n for k in range(1, n)]
            filled.append(v)
        return filled

    def quads(self, xs, ys, zs, snap=None):
        """Yields (corners, normals) of every grid quad, counter-clockwise from outside.
        snap(q) may move q-space vertices (wheel arches) before projection."""
        grids = {0: xs, 1: ys, 2: zs}
        # (fixed axis, side, u axis, v axis) with e_u x e_v = outward normal.
        faces = [(0, 1, 1, 2), (0, 0, 2, 1), (1, 1, 2, 0), (1, 0, 0, 2), (2, 1, 0, 1), (2, 0, 1, 0)]
        for k, side, ua, va in faces:
            fixed = self.hi[k] if side else self.lo[k]
            us, vs = grids[ua], grids[va]
            cache = {}

            def vertex(i, j):
                key = (i, j)
                if key not in cache:
                    q = [0.0, 0.0, 0.0]
                    q[k], q[ua], q[va] = fixed, us[i], vs[j]
                    if snap:
                        q = snap(q, k)
                    cache[key] = self.project(tuple(q))
                return cache[key]

            for i in range(len(us) - 1):
                for j in range(len(vs) - 1):
                    vtx = [vertex(i, j), vertex(i + 1, j), vertex(i + 1, j + 1), vertex(i, j + 1)]
                    yield [v[0] for v in vtx], [v[1] for v in vtx]


def arch_top(z):
    """Height of the wheel-arch opening edge at z, or None outside the arches."""
    for zc, r in ARCHES:
        dz = z - zc
        if abs(dz) <= r + 1e-9:
            return WHEEL_Y + math.sqrt(max(0.0, r * r - dz * dz))
    return None


def arch_snap(q, k):
    # Side-face vertices below the arch edge are lifted onto it; faces collapse and vanish.
    if k == 0:
        top = arch_top(q[2])
        if top is not None and q[1] < top:
            q[1] = top
    return q


def in_ranges(v, ranges):
    return any(a <= v <= b for a, b in ranges)


def classify(p, n, lod):
    """Material and part of a body face from its centre p and normal n; None drops it.
    Parts other than "body" become separate nodes (lamps, displays, plates)."""
    x, y, z = p
    ax = abs(x)
    s = "L" if x < 0 else "R"
    if n[1] < -0.75:
        return None  # underside: the separate underbody mesh covers it
    if lod < 2:
        for z0, z1 in DOORS:
            if x > 0 and z0 < z < z1 and y < DOOR_TOP and n[0] > 0.1:
                return None  # door opening (leaves are separate nodes)
    top = arch_top(z)
    if top is not None and y < top - 1e-6 and ax > HOUSING_X:
        return None
    front = z < ZF + RZ_FRONT + 1e-6
    rear = z > ZR - RZ_REAR - 1e-6
    roof_edge = y > ROOF - RY_TOP
    if n[1] >= 0.5:
        return "Paint_White", "body"
    if front:
        if roof_edge or y > WINDSCREEN[2]:
            if lod == 0 and ax < DISPLAY_FRONT[0] and DISPLAY_FRONT[1] < y < DISPLAY_FRONT[2]:
                return "Display", "Display_Front"
            return ("Paint_Orange" if ax > WINDSCREEN[0] and n[2] > -0.6 else "Paint_Black"), "body"
        if ax < WINDSCREEN[0] and WINDSCREEN[1] < y < WINDSCREEN[2]:
            # Far LODs: dark but not the glowing "Window" (the cab is not the lit passenger area).
            return ("Glass_Clear" if lod == 0 else "Door_Glass"), "body"
        if FRONT_LAMP_Y[0] < y < FRONT_LAMP_Y[1] and ax > HEADLIGHT_X[0]:
            if ax < HEADLIGHT_X[1]:
                return "Lamp_Head", "Light_Head_" + s
            return "Lamp_Indicator", "Indicator_F" + s
        if lod == 0 and ax < PLATE_FRONT[0] and PLATE_FRONT[1] < y < PLATE_FRONT[2]:
            return "Plate", "body"
        if ax > WINDSCREEN[0] and y > BUMPER_TOP:
            return "Paint_Orange", "body"
        if TRIM_BOT < y < BUMPER_TOP and ax < WINDSCREEN[0]:
            return "Chrome", "body"
        if y < BUMPER_TOP:
            return "Paint_Silver", "body"
        return "Paint_Black", "body"
    if rear:
        if ax > 1.0 and TAIL_Y[0] < y < TAIL_Y[1]:
            return "Lamp_Tail", "Light_Tail_" + s
        if ax > 1.0 and REAR_IND_Y[0] < y < REAR_IND_Y[1]:
            return "Lamp_Indicator", "Indicator_R" + s
        if roof_edge and abs(n[0]) > 0.3 and n[2] < 0.6:
            return "Paint_Orange", "body"
        if lod == 0 and ax < DISPLAY_REAR[0] and DISPLAY_REAR[1] < y < DISPLAY_REAR[2]:
            return "Display", "Display_Rear"
        if ax < REAR_WINDOW[0] and REAR_WINDOW[1] < y < REAR_WINDOW[2]:
            return "Glass_Dark", "body"
        if lod == 0 and ax < PLATE_REAR[0] and PLATE_REAR[1] < y < PLATE_REAR[2]:
            return "Plate", "body"
        return ("Paint_Silver" if y < SKIRT_TOP else "Paint_Black"), "body"
    # Sides.
    if roof_edge:
        return "Paint_Orange", "body"
    if y < SKIRT_TOP:
        return "Paint_Silver", "body"
    if lod == 2 and x > 0 and y < DOOR_TOP and any(z0 < z < z1 for z0, z1 in DOORS):
        return "Door_Glass", "body"  # far away: doors painted on (like the leaves, no glow)
    if WIN_BOT < y < WIN_TOP:
        if lod == 0 and x > 0 and DISPLAY_SIDE[0] < z < DISPLAY_SIDE[1] and DISPLAY_SIDE[2] < y < DISPLAY_SIDE[3]:
            return "Display", "Display_Side"
        if lod == 2:
            return ("Door_Glass" if z < CAB_Z else "Glass_Dark"), "body"  # one band, no pillars
        panes = LEFT_PANES if x < 0 else RIGHT_PANES
        if in_ranges(z, panes):
            if z < CAB_Z:
                return ("Glass_Clear" if lod == 0 else "Door_Glass"), "body"
            return "Glass_Dark", "body"
    return "Paint_Black", "body"


def body_lines(box, lod):
    nround = (3, 2, 1)[lod]
    xf = [WINDSCREEN[0], HOUSING_X, 1.0, HEADLIGHT_X[1], HEADLIGHT_X[0], REAR_WINDOW[0]]
    yf = [SKIRT_TOP, TRIM_BOT, WIN_BOT, WIN_TOP, WINDSCREEN[1], WINDSCREEN[2], DOOR_TOP, BUMPER_TOP,
          REAR_WINDOW[1], REAR_WINDOW[2], *TAIL_Y, *REAR_IND_Y, *FRONT_LAMP_Y]
    zf = [CAB_Z]
    for z0, z1 in DOORS:
        zf += [z0, z1]
    if lod < 2:
        for z0, z1 in LEFT_PANES + RIGHT_PANES:
            zf += [z0, z1]
    if lod == 0:
        xf += [DISPLAY_FRONT[0], DISPLAY_REAR[0], PLATE_FRONT[0]]
        yf += [*DISPLAY_FRONT[1:], *DISPLAY_SIDE[2:], *DISPLAY_REAR[1:], *PLATE_FRONT[1:], *PLATE_REAR[1:]]
        zf += list(DISPLAY_SIDE[:2])
    arch_steps = (12, 6, 4)[lod]
    for zc, r in ARCHES:
        zf += [zc - r - 0.012, zc + r + 0.012]
        for i in range(arch_steps + 1):
            zf.append(zc - r + 2.0 * r * i / arch_steps)
    xf = [v for f in xf for v in (f, -f)]
    step = (0.6, 1.2, 3.0)[lod]
    return (box.lines(0, nround, xf, step), box.lines(1, nround, yf, step), box.lines(2, nround, zf, step))


# The inner skin comes from the coarser LOD 1 grid (enough for pillars and roof seen from
# inside, a third of the triangles).
INNER_SKIN_LOD = 1


def build_body(lod):
    """Body shell of one LOD -> {part name: Mesh}; INNER_SKIN_LOD also returns the inner skin
    of cab and saloon ("inner")."""
    box = RoundedBox((-HALF_W, FLOOR, ZF), (HALF_W, ROOF, ZR), (RX, RX), (RY_BOT, RY_TOP), (RZ_FRONT, RZ_REAR))
    xs, ys, zs = body_lines(box, lod)
    parts = {"body": Mesh()}
    inner = Mesh()
    for corners, normals in box.quads(xs, ys, zs, arch_snap):
        c = mul(add(add(corners[0], corners[1]), add(corners[2], corners[3])), 0.25)
        n = norm(add(add(normals[0], normals[1]), add(normals[2], normals[3])))
        result = classify(c, n, lod)
        if result is None:
            continue
        mat, part = result
        mesh = parts.setdefault(part, Mesh())
        if part != "body":
            corners = [add(v, mul(nv, 0.004)) for v, nv in zip(corners, normals)]
        mesh.quad(mat, corners, normals)
        # (Not the tight bottom edge below the cab floor: insetting would fold its faces.)
        if lod == INNER_SKIN_LOD and c[1] > FLOOR + RY_BOT + 0.01 and "Glass" not in mat:
            # Inner skin: side panels, pillars and the light ceiling seen through windows and doors.
            ins = [add(v, mul(nv, -0.025)) for v, nv in zip(corners, normals)]
            colour = "Ceiling" if c[1] > WIN_TOP - 0.01 else "Interior"
            inner.quad(colour, ins[::-1], [mul(nv, -1.0) for nv in normals[::-1]])
    if lod == INNER_SKIN_LOD:
        parts["inner"] = inner
    return parts


def build_roof_units(lod):
    mesh = Mesh()
    nround = (3, 2, 1)[lod]
    # Air-conditioning unit (front half of the roof) and two roof hatches.
    units = [((-0.95, ROOF - 0.03, -3.4), (0.95, 3.10, -0.6), 0.10, "Plastic_Grey")]
    if lod < 2:
        units += [((-0.45, ROOF - 0.02, 1.0), (0.45, ROOF + 0.05, 1.8), 0.03, "Plastic_Grey"),
                  ((-0.45, ROOF - 0.02, 3.6), (0.45, ROOF + 0.05, 4.4), 0.03, "Plastic_Grey")]
    for lo, hi, r, mat in units:
        b = RoundedBox(lo, hi, (r, r), (0.01, r), (r * 2, r))
        for corners, normals in b.quads(b.lines(0, nround, [], 0.5), b.lines(1, nround, [], 0.5),
                                        b.lines(2, nround, [], 0.8)):
            nc = norm(add(normals[0], normals[2]))
            if nc[1] < -0.5:
                continue
            mesh.quad(mat, corners, normals)
    return mesh


def build_underbody():
    """Dark underside with the wheel housings: liner half-cylinders and inner walls."""
    mesh = Mesh()
    y = FLOOR + 0.004
    (fz, fr), (rz, rr) = ARCHES
    w = HALF_W - 0.03
    spans = [(ZF + 0.15, fz - fr), (fz + fr, rz - rr), (rz + rr, ZR - 0.1)]
    for z0, z1 in spans:
        mesh.quad("Plastic_Black", [(-w, y, z0), (w, y, z0), (w, y, z1), (-w, y, z1)])
    for zc, r in ARCHES:
        h = HOUSING_X
        mesh.quad("Plastic_Black", [(-h, y, zc - r), (h, y, zc - r), (h, y, zc + r), (-h, y, zc + r)])
        for sgn in (-1.0, 1.0):
            x0, x1 = sgn * h, sgn * (HALF_W - 0.004)
            steps = 16
            for i in range(steps):
                a0 = math.pi * i / steps
                a1 = math.pi * (i + 1) / steps
                p0 = (zc + r * math.cos(a0), WHEEL_Y + r * math.sin(a0))
                p1 = (zc + r * math.cos(a1), WHEEL_Y + r * math.sin(a1))
                n0 = (0.0, -math.sin(a0), -math.cos(a0))
                n1 = (0.0, -math.sin(a1), -math.cos(a1))
                q = [(x0, p0[1], p0[0]), (x1, p0[1], p0[0]), (x1, p1[1], p1[0]), (x0, p1[1], p1[0])]
                nn = [n0, n0, n1, n1]
                if sgn < 0:
                    q, nn = q[::-1], nn[::-1]
                mesh.quad("Plastic_Black", [q[3], q[2], q[1], q[0]], [nn[3], nn[2], nn[1], nn[0]])
                # Inner wall (faces the wheel).
                c = (x0, WHEEL_Y, zc)
                a, b = (x0, p0[1], p0[0]), (x0, p1[1], p1[0])
                if sgn > 0:
                    mesh.tri("Plastic_Black", c, b, a)
                else:
                    mesh.tri("Plastic_Black", c, a, b)
            # Vertical ends of the opening down to the body bottom, and the lower inner wall.
            for zz, nz in ((zc - r, 1.0), (zc + r, -1.0)):
                q = [(x0, FLOOR, zz), (x1, FLOOR, zz), (x1, WHEEL_Y, zz), (x0, WHEEL_Y, zz)]
                if (nz > 0) != (sgn > 0):
                    q = q[::-1]
                mesh.quad("Plastic_Black", q)
            q = [(x0, FLOOR, zc - r), (x0, FLOOR, zc + r), (x0, WHEEL_Y, zc + r), (x0, WHEEL_Y, zc - r)]
            if sgn < 0:
                q = q[::-1]
            mesh.quad("Plastic_Black", q)
    # A few hanging parts: fuel tank, engine sump, exhaust silencer.
    box(mesh, "Plastic_Black", (-1.15, 0.27, -2.4), (-0.45, FLOOR, -1.4), "xXyzZ")
    box(mesh, "Plastic_Black", (-0.7, 0.26, 4.2), (0.5, FLOOR, 5.6), "xXyzZ")
    box(mesh, "Chrome", (0.55, 0.28, 3.6), (0.85, FLOOR, 4.6), "xXyzZ")
    return mesh


def build_rear_grille():
    """Engine-compartment grille on the flat rear face between the tail lights."""
    mesh = Mesh()
    z = ZR + 0.003
    x0, x1, y0, y1 = -0.80, 0.80, 1.00, 1.42
    mesh.quad("Plastic_Black", [(x0, y0, z), (x1, y0, z), (x1, y1, z), (x0, y1, z)])
    for i in range(6):
        y = y0 + 0.04 + i * (y1 - y0 - 0.08) / 5
        box(mesh, "Paint_Black", (x0 + 0.03, y - 0.012, z), (x1 - 0.03, y + 0.012, z + 0.02), "xXyYZ")
    return mesh


def build_shadow_hull():
    """Closed coarse body + AC unit for the shadow proxy (no openings: the wheels are inside)."""
    mesh = Mesh()
    hull = RoundedBox((-HALF_W, FLOOR, ZF), (HALF_W, ROOF, ZR), (RX, RX), (RY_BOT, RY_TOP), (RZ_FRONT, RZ_REAR))
    ac = RoundedBox((-0.95, ROOF - 0.03, -3.4), (0.95, 3.10, -0.6), (0.1, 0.1), (0.01, 0.1), (0.2, 0.1))
    for b in (hull, ac):
        for corners, normals in b.quads(b.lines(0, 1, [], 9.0), b.lines(1, 1, [], 9.0), b.lines(2, 1, [], 9.0)):
            mesh.quad("Paint_Black", corners, normals)
    return mesh


def build_shadow_wheel(rear):
    """Plain 10-sided cylinder of the (twin) wheel for the shadow proxy."""
    mesh = Mesh()
    hw = 0.30 if rear else 0.14
    lathe(mesh, "Paint_Black", [(-hw, 0.0), (-hw, WHEEL_RADIUS), (hw, WHEEL_RADIUS), (hw, 0.0)], 10)
    return mesh


# --- Interior: cab and passenger saloon ---------------------------------------------------
# Passenger saloon: double seats facing forward (front edge z, side), a raised platform over the
# engine behind the rear door with the rear bench, and the multi-purpose area opposite door 2.
SEAT_ROWS_LEFT = [-4.0, -3.2, -2.4, 0.5, 1.3, 2.1, 2.9, 3.7, 4.75]
SEAT_ROWS_RIGHT = [-3.7, -2.9, -2.1, 0.40, 1.15, 1.90, 2.55, 4.75]  # (2.55: clear of door 3's leaf)
REAR_PLATFORM = (DOORS[2][1] + 0.10, 0.72)  # front edge z, top y
REAR_BENCH_Z = 5.42
SEAT_DEPTH = 0.45
AISLE_X = 0.30  # half width of the aisle between the double seats
RAIL = (0.62, 2.22)  # ceiling grab rails: |x|, y (above the backrests of the seats on the housings)


def housing_top(z0, z1, x):
    """Top of the inner wheel housing under the span z0..z1 on the side of x, else None."""
    for zc, r in ARCHES:
        if z0 < zc + r and z1 > zc - r and abs(x) > HOUSING_X:
            return WHEEL_Y + r + 0.06
    return None


def seat(mesh, x0, x1, z, base):
    """Forward-facing seat (pair) from x0 to x1, front edge at z, standing on base."""
    cushion = base + 0.45
    box(mesh, "Cab_Black", (x0 + 0.15, base, z + 0.12), (x1 - 0.15, cushion - 0.08, z + 0.30), "xXzZ")
    box(mesh, "Seat", (x0, cushion - 0.08, z), (x1, cushion, z + SEAT_DEPTH))
    hexahedron(mesh, "Seat", [(x0, cushion, z + SEAT_DEPTH - 0.08), (x1, cushion, z + SEAT_DEPTH - 0.08),
                              (x1, cushion, z + SEAT_DEPTH), (x0, cushion, z + SEAT_DEPTH),
                              (x0, cushion + 0.55, z + SEAT_DEPTH + 0.02), (x1, cushion + 0.55, z + SEAT_DEPTH + 0.02),
                              (x1, cushion + 0.55, z + SEAT_DEPTH + 0.10), (x0, cushion + 0.55, z + SEAT_DEPTH + 0.10)])


def seat_rows():
    """The double seats: x0, x1, front edge z, what they stand on (a housing, the platform, the floor)."""
    w = HALF_W - 0.03
    for rows, x0, x1 in ((SEAT_ROWS_LEFT, -w + 0.03, -AISLE_X), (SEAT_ROWS_RIGHT, AISLE_X, w - 0.03)):
        for z in rows:
            yield x0, x1, z, housing_top(z, z + SEAT_DEPTH + 0.1, x0 + x1) or (
                REAR_PLATFORM[1] if z > REAR_PLATFORM[0] else CAB_FLOOR)


def passenger_places():
    """-> [(node name, position, turn about y)]: where passengers sit (on the cushion, below the
    hips) and stand (on the floor); they face the node's -z."""
    sit = []
    for x0, x1, z, base in seat_rows():
        for share in (0.26, 0.74):
            sit.append(((x0 + (x1 - x0) * share, base + 0.45, z + 0.27), 0.0))
    for k in range(5):
        sit.append(((-0.96 + 0.48 * k, REAR_PLATFORM[1] + 0.45, REAR_BENCH_Z + 0.27), 0.0))
    # Standing: in the aisle one behind the other, in the area opposite door 2 facing the door, and
    # beside the doors 2 and 3 clear of their leaves (they reach in to x ~0.62).
    stand = [((-0.06 if k % 2 else 0.06, CAB_FLOOR, -4.05 + 0.46 * k), 0.0) for k in range(6)]
    stand += [((-0.06 if k % 2 else 0.06, CAB_FLOOR, 0.55 + 0.46 * k), 0.0) for k in range(6)]
    stand += [((-0.12, CAB_FLOOR, 0.55 + 0.46 * k), 0.0) for k in range(6, 9)]  # past door 3
    stand += [((x, CAB_FLOOR, z), -math.pi / 2) for z in (-1.30, -0.82, -0.34, 0.14) for x in (-0.98, -0.55, -0.12, 0.30)]
    stand += [((0.38, CAB_FLOOR, z), -math.pi / 2) for z in (3.45, 3.95, 4.42)]
    return [("Seat_%d" % (k + 1), p, turn) for k, (p, turn) in enumerate(sit)] + [
        ("Stand_%d" % (k + 1), p, turn) for k, (p, turn) in enumerate(stand)]


def build_interior():
    """Cab and passenger saloon (without the inner skin of the body): seen through the windows,
    the windscreen and open doors, and from the driver's seat."""
    mesh = Mesh()
    w = HALF_W - 0.03
    floor_y = CAB_FLOOR
    front, back = ZF + 0.05, ZR - 0.03
    # Floor; at the doors it reaches the leaves' plane (threshold), with a step face below.
    mesh.quad("Floor", [(-w, floor_y, back), (w, floor_y, back), (w, floor_y, front), (-w, floor_y, front)])
    for z0, z1 in DOORS:
        # (The step face sits inside the closed leaf's 3 cm, 5 mm behind its outer face: hidden,
        # no z-fighting; open, the floor reaches the leaves' plane.)
        step_x = DOOR_X - 0.005
        mesh.quad("Floor", [(w, floor_y, z1), (step_x, floor_y, z1), (step_x, floor_y, z0), (w, floor_y, z0)])
        mesh.quad("Floor", [(step_x, FLOOR - 0.04, z1), (step_x, FLOOR - 0.04, z0), (step_x, floor_y, z0), (step_x, floor_y, z1)])
        # Jambs and header facing the opening: it shows a wall thickness, not a slit into the body.
        box(mesh, "Cab_Black", (w - 0.02, floor_y, z0 - 0.04), (DOOR_X, DOOR_TOP, z0), "Z")
        box(mesh, "Cab_Black", (w - 0.02, floor_y, z1), (DOOR_X, DOOR_TOP, z1 + 0.04), "z")
        box(mesh, "Cab_Black", (w - 0.02, DOOR_TOP, z0), (DOOR_X, DOOR_TOP + 0.04, z1), "y")
    # Kick plates along the walls (the inner skin stops above the bottom edge), not at the doors.
    for sgn in (-1.0, 1.0):
        spans = [(front, back)]
        if sgn > 0:
            spans, z = [], front
            for z0, z1 in DOORS:
                spans.append((z, z0))
                z = z1
            spans.append((z, back))
        for z0, z1 in spans:
            q = [(sgn * w, floor_y, z1), (sgn * w, floor_y, z0), (sgn * w, 0.48, z0), (sgn * w, 0.48, z1)]
            mesh.quad("Interior", q if sgn > 0 else [q[1], q[0], q[3], q[2]])
    # Raised rear platform over the engine.
    pz, py = REAR_PLATFORM
    # Seats; over a wheel housing or the platform they stand on it.
    seats = list(seat_rows())
    # Wheel housings: boxes from the floor over the wheels (the far-side wheels stay hidden),
    # 1 cm inside the underbody's liner walls, not in their plane; widened into a podium under
    # every seat standing on them (no seat may hang over the edge).
    hx = HOUSING_X - 0.01
    for zc, r in ARCHES:
        top = WHEEL_Y + r + 0.06
        for sgn in (-1.0, 1.0):
            inner, z0, z1 = hx, zc - r, zc + r
            for x0, x1, z, base in seats:
                if base == top and (x0 + x1) * sgn > 0 and z < zc + r and z + SEAT_DEPTH + 0.1 > zc - r:
                    inner = min(inner, min(abs(x0), abs(x1)))
                    z0, z1 = min(z0, z), max(z1, z + SEAT_DEPTH + 0.1)
            if sgn > 0:
                box(mesh, "Interior", (inner, floor_y, z0), (w, top, z1), "xYzZ")
            else:
                box(mesh, "Interior", (-w, floor_y, z0), (-inner, top, z1), "XYzZ")
    box(mesh, "Floor", (-w, floor_y, pz), (w, py, back), "Yz")
    # Driver's partition (left half; the front door leads into the saloon on the right).
    box(mesh, "Cab_Black", (-w, floor_y, CAB_Z + 0.02), (-AISLE_X, 1.30, CAB_Z + 0.06), "XYzZ")
    box(mesh, "Cab_Black", (-1.24, floor_y, -5.6), (-0.25, 0.62, CAB_Z), "XYz")
    for x0, x1, z, base in seats:
        seat(mesh, x0, x1, z, base)
    seat(mesh, -w + 0.03, w - 0.03, REAR_BENCH_Z, py)
    # Grab rails under the ceiling and poles at the doors and along the aisle. The right rail
    # ends at the door poles: the open leaves of doors 2 and 3 reach in to x ~0.62.
    rail_z0, rail_z1 = CAB_Z + 0.3, REAR_PLATFORM[0]
    beam(mesh, "Pole", (-RAIL[0], RAIL[1], rail_z0), (-RAIL[0], RAIL[1], rail_z1), 0.035)
    z = rail_z0
    for z0, z1 in DOORS[1:] + [(rail_z1 + 0.12, rail_z1 + 0.12)]:
        end = min(z0 - 0.12, rail_z1)
        if end > z:
            beam(mesh, "Pole", (RAIL[0], RAIL[1], z), (RAIL[0], RAIL[1], end), 0.035)
        z = z1 + 0.12
    poles = [(RAIL[0], z) for z0, z1 in DOORS[1:] for z in (z0 - 0.12, z1 + 0.12)]
    poles += [(RAIL[0], DOORS[0][1] + 0.6), (-RAIL[0], -1.6), (-RAIL[0], 0.45), (-RAIL[0], 1.95)]  # (1.95: in front of the rear podium)
    for x, z in poles:
        beam(mesh, "Pole", (x, floor_y, z), (x, ROOF - 0.12, z), 0.035)
    # Driver's console with a sloped instrument panel, low dash to the right (ends before the
    # front door's leaf swings in).
    hexahedron(mesh, "Cab_Black", [(-1.22, 0.62, -5.95), (-0.30, 0.62, -5.95), (-0.30, 0.62, -5.45), (-1.22, 0.62, -5.45),
                                       (-1.22, 1.42, -5.95), (-0.30, 1.42, -5.95), (-0.30, 1.28, -5.45), (-1.22, 1.28, -5.45)])
    hexahedron(mesh, "Cab_Black", [(-0.30, floor_y, -5.98), (0.55, floor_y, -5.98), (0.55, floor_y, -5.72), (-0.30, floor_y, -5.72),
                                       (-0.30, 0.95, -6.0), (0.55, 0.95, -5.97), (0.55, 0.92, -5.78), (-0.30, 0.92, -5.78)])
    # Driver's seat on a pedestal, cushion 0.5 m above the platform (eye point DRIVER_EYE).
    box(mesh, "Cab_Black", (-0.88, 0.62, -4.75), (-0.62, 0.98, -4.50), "xXzZ")
    box(mesh, "Seat", (-1.0, 0.98, -4.92), (-0.50, 1.12, -4.40))
    hexahedron(mesh, "Seat", [(-1.0, 1.06, -4.46), (-0.50, 1.06, -4.46), (-0.50, 1.06, -4.32), (-1.0, 1.06, -4.32),
                              (-0.98, 1.85, -4.36), (-0.52, 1.85, -4.36), (-0.52, 1.85, -4.24), (-0.98, 1.85, -4.24)])
    return mesh


def build_inner_box():
    """Far LODs (beyond the interior's range): a box inside the shell facing inwards, so windows
    and open doors show a dim saloon with a light ceiling instead of the sky."""
    outward = Mesh()
    lo, hi = (-HALF_W + 0.06, CAB_FLOOR, ZF + 0.12), (HALF_W - 0.06, ROOF - 0.08, ZR - 0.10)
    box(outward, "Inner_Dark", lo, hi, "xXyzZ")
    box(outward, "Inner_Light", lo, hi, "Y")  # the ceiling
    mesh = Mesh()
    for mat, (pos, _nrm, _uv, idx, _lk) in outward.prims.items():
        for t in range(0, len(idx), 3):
            mesh.tri(mat, pos[idx[t]], pos[idx[t + 2]], pos[idx[t + 1]])  # reversed: seen from inside
    return mesh


STEER_POS = (-0.75, 1.50, -5.36)
# Seated driver's eye (node DriverEye, the driver camera): ~0.85 m above the cushion, above the
# middle of the seat.
DRIVER_EYE = (-0.75, 1.95, -4.65)
STEER_TILT = math.radians(35.0)  # column axis leans back from vertical towards the driver


def build_steering_wheel():
    """In the node's frame: wheel rim in the local XZ plane, column axis = local +Y."""
    mesh = Mesh()
    ring_r, tube = 0.25, 0.02
    seg, side = 28, 8
    for i in range(seg):
        for j in range(side):
            def pt(ii, jj):
                a = 2 * math.pi * ii / seg
                b = 2 * math.pi * jj / side
                cx, cz = math.cos(a), math.sin(a)
                p = ((ring_r + tube * math.cos(b)) * cx, tube * math.sin(b), (ring_r + tube * math.cos(b)) * cz)
                n = (math.cos(b) * cx, math.sin(b), math.cos(b) * cz)
                return p, n
            v = [pt(i, j), pt(i, j + 1), pt(i + 1, j + 1), pt(i + 1, j)]
            mesh.quad("Cab_Black", [x[0] for x in v], [x[1] for x in v])
    for a in (math.radians(0), math.radians(180), math.radians(90)):  # T: lower spoke towards the driver (+z)
        beam(mesh, "Cab_Black", (0.0, 0.0, 0.0), (ring_r * math.cos(a), -0.01, ring_r * math.sin(a)), 0.03, (0, 0, 1))
    lathe(mesh, "Cab_Black", [(-0.25, 0.03), (-0.03, 0.03), (-0.03, 0.07), (0.02, 0.07)], 12,
          rot=rot_z(math.pi / 2), cap=True)
    return mesh


# --- Doors, wipers, mirrors ----------------------------------------------------------------
DOOR_BOT = 0.36
DOOR_X = HALF_W - 0.004


def build_door_leaf(width, direction):
    """Leaf in the hinge frame: hinge edge on the local y axis, leaf along direction * z,
    outer face at x = 0, 3 cm thick."""
    mesh = Mesh()
    h = DOOR_TOP - DOOR_BOT - 0.01
    t, f = 0.03, 0.06
    z0, z1 = sorted((0.0, direction * width))
    zi0, zi1 = z0 + f, z1 - f
    for x, outward in ((0.0, True), (-t, False)):
        rects = [(z0, z1, 0.0, f), (z0, z1, h - f, h), (z0, zi0, f, h - f), (zi1, z1, f, h - f),
                 (zi0, zi1, 1.0 - DOOR_BOT - 0.03, 1.0 - DOOR_BOT + 0.03)]
        for a, b, c, d in rects:
            q = [(x, c, b), (x, c, a), (x, d, a), (x, d, b)]
            mesh.quad("Frame_Black", q if outward else q[::-1])
        for c, d in ((f, 1.0 - DOOR_BOT - 0.03), (1.0 - DOOR_BOT + 0.03, h - f)):
            q = [(x, c, zi1), (x, c, zi0), (x, d, zi0), (x, d, zi1)]
            mesh.quad("Glass_Clear", q if outward else q[::-1])
    box(mesh, "Frame_Black", (-t, 0.0, z0), (0.0, h, z1), "yYzZ")
    return mesh


def build_wiper(length):
    """Pivot at the origin, blade along +x lying on the windscreen (faces -z)."""
    mesh = Mesh()
    beam(mesh, "Plastic_Black", (0.0, 0.0, -0.01), (length * 0.55, 0.02, -0.015), 0.022)
    box(mesh, "Plastic_Black", (length * 0.05, 0.012, -0.02), (length, 0.034, -0.005))
    lathe(mesh, "Plastic_Black", [(0.0, 0.03), (0.03, 0.03)], 8, rot=rot_y(math.pi / 2), cap=True)
    return mesh


def build_mirror(sgn):
    """Ram-horn mirror hanging from the front roof corner, in the mount frame (origin at the
    mount point). sgn = -1 left, +1 right."""
    mesh = Mesh()
    pts = [(0.0, 0.0, 0.0), (sgn * 0.12, 0.08, -0.20), (sgn * 0.30, 0.02, -0.36), (sgn * 0.34, -0.18, -0.38)]
    for a, b in zip(pts, pts[1:]):
        beam(mesh, "Frame_Black", a, b, 0.045)
    cx, cy, cz = sgn * 0.34, -0.42, -0.38
    box(mesh, "Frame_Black", (cx - 0.12, cy - 0.24, cz - 0.06), (cx + 0.12, cy + 0.24, cz + 0.04), "xXyYz")
    mesh.quad("Mirror", [(cx - 0.11, cy - 0.23, cz + 0.041), (cx + 0.11, cy - 0.23, cz + 0.041),
                         (cx + 0.11, cy + 0.23, cz + 0.041), (cx - 0.11, cy + 0.23, cz + 0.041)])
    return mesh


# --- Wheels --------------------------------------------------------------------------------
def tyre(mesh, centre_x, width, segments):
    hw = width * 0.5
    r = WHEEL_RADIUS
    profile = [(-hw + 0.01, 0.29), (-hw, 0.33), (-hw - 0.004, 0.40), (-hw + 0.01, 0.455), (-hw + 0.035, r),
               (hw - 0.035, r), (hw - 0.01, 0.455), (hw + 0.004, 0.40), (hw, 0.33), (hw - 0.01, 0.29)]
    lathe(mesh, "Rubber", [(x + centre_x, rr) for x, rr in profile], segments)


def rim_face(mesh, x, depth, segments, cover):
    """Outer rim face at local x (wheel outward = +x): rim flange, dish, hub cover, nuts."""
    prof = [(x - 0.01, 0.292), (x, 0.285), (x - depth, 0.26), (x - depth, 0.17)]
    lathe(mesh, "Rim_Silver", prof, segments)
    lathe(mesh, "Rim_Silver", [(x - depth - 0.01, 0.17), (x - depth + 0.02, 0.15)], segments)
    if cover:
        lathe(mesh, "Rim_Silver", [(x - depth + 0.02, 0.15), (x - depth + 0.05, 0.11), (x - depth + 0.06, 0.0)],
              segments)
    else:
        lathe(mesh, "Rubber", [(x - depth + 0.02, 0.15), (x - depth + 0.02, 0.0)], segments)
    # Ten wheel nuts make the rotation visible.
    for i in range(10):
        a = 2 * math.pi * i / 10
        cy, cz = 0.13 * math.cos(a), 0.13 * math.sin(a)
        box(mesh, "Rim_Silver", (x - depth + 0.02, cy - 0.012, cz - 0.012), (x - depth + 0.045, cy + 0.012, cz + 0.012),
            "XyYzZ")


def build_wheel(rear, lod):
    """Right-hand wheel (outer face +x) around the origin; mirrored for the left side."""
    mesh = Mesh()
    seg = 24 if lod == 0 else 12
    if rear:
        for cx in (-0.163, 0.163):
            tyre(mesh, cx, 0.276, seg)
        if lod == 0:
            rim_face(mesh, 0.163 + 0.13, 0.16, seg, cover=False)
            lathe(mesh, "Rim_Silver", [(-0.163 - 0.12, 0.25), (-0.163 - 0.12, 0.0)][::-1], seg)
        else:
            lathe(mesh, "Rim_Silver", [(0.29, 0.29), (0.29, 0.0)], seg)
    else:
        tyre(mesh, 0.0, 0.276, seg)
        if lod == 0:
            rim_face(mesh, 0.13, 0.05, seg, cover=True)
            lathe(mesh, "Rim_Silver", [(-0.12, 0.25), (-0.12, 0.0)][::-1], seg)
        else:
            lathe(mesh, "Rim_Silver", [(0.13, 0.29), (0.13, 0.0)], seg)
    return mesh


# --- glTF writer ---------------------------------------------------------------------------
class Gltf:
    def __init__(self):
        self.bin = bytearray()
        self.buffer_views, self.accessors, self.meshes, self.nodes = [], [], [], []

    def _view(self, data, target):
        while len(self.bin) % 4:
            self.bin.append(0)
        self.buffer_views.append({"buffer": 0, "byteOffset": len(self.bin), "byteLength": len(data), "target": target})
        self.bin.extend(data)
        return len(self.buffer_views) - 1

    def _accessor(self, values, kind):
        if kind == "SCALAR":
            fmt, comp = ("<%dH" if max(values) < 65536 else "<%dI"), (5123 if max(values) < 65536 else 5125)
            data = struct.pack(fmt % len(values), *values)
            view = self._view(data, 34963)
            acc = {"bufferView": view, "componentType": comp, "count": len(values), "type": "SCALAR"}
        else:
            flat = [c for v in values for c in v]
            view = self._view(struct.pack("<%df" % len(flat), *flat), 34962)
            acc = {"bufferView": view, "componentType": 5126, "count": len(values), "type": kind}
            if kind == "VEC3":
                acc["min"] = [min(v[i] for v in values) for i in range(3)]
                acc["max"] = [max(v[i] for v in values) for i in range(3)]
        self.accessors.append(acc)
        return len(self.accessors) - 1

    def add_mesh(self, name, mesh):
        groups = {}  # material -> [positions, normals, uvs, colours, indices]
        for colour_name in sorted(mesh.prims, key=list(COLOURS).index):
            pos, nrm, uv, idx, _ = mesh.prims[colour_name]
            colour, mat = COLOURS[colour_name]
            g = groups.setdefault(mat, [[], [], [], [], []])
            base = len(g[0])
            g[0] += pos
            g[1] += nrm
            g[2] += uv
            if colour is not None:
                g[3] += [tuple(srgb(c) for c in colour) + (1.0,)] * len(pos)
            g[4] += [base + i for i in idx]
        prims = []
        for mat in sorted(groups, key=MATERIAL_INDEX.get):
            pos, nrm, uv, col, idx = groups[mat]
            attributes = {"POSITION": self._accessor(pos, "VEC3"), "NORMAL": self._accessor(nrm, "VEC3"),
                          "TEXCOORD_0": self._accessor(uv, "VEC2")}
            if MATERIALS[mat][0] is None:
                attributes["COLOR_0"] = self._accessor(col, "VEC4")
            prims.append({"attributes": attributes, "indices": self._accessor(idx, "SCALAR"),
                          "material": MATERIAL_INDEX[mat]})
        self.meshes.append({"name": name, "primitives": prims})
        return len(self.meshes) - 1

    def node(self, name, mesh=None, translation=None, rotation=None, children=None, extras=None):
        n = {"name": name}
        if mesh is not None and not mesh.empty():
            n["mesh"] = self.add_mesh(name, mesh)
        if translation is not None:
            n["translation"] = [round(v, 6) for v in translation]
        if rotation is not None:
            n["rotation"] = [round(v, 9) for v in rotation]
        if children:
            n["children"] = children
        if extras:
            n["extras"] = extras
        self.nodes.append(n)
        return len(self.nodes) - 1

    def materials(self):
        out = []
        for name, (col, metal, rough, extra) in MATERIALS.items():
            col = col or (1.0, 1.0, 1.0)  # vertex colours carry the colour
            pbr = {"baseColorFactor": [round(srgb(c), 6) for c in col] + [extra.get("alpha", 1.0)],
                   "metallicFactor": metal, "roughnessFactor": rough}
            m = {"name": name, "pbrMetallicRoughness": pbr}
            if "alpha" in extra:
                m["alphaMode"] = "BLEND"
            if extra.get("double"):
                m["doubleSided"] = True
            out.append(m)
        return out

    def write(self, path, root):
        doc = {
            "asset": {"version": "2.0", "generator": "OmniaBus tools/models/make_bus.py",
                      "copyright": "OmniaBus contributors, CC BY-SA 4.0"},
            "scene": 0,
            "scenes": [{"name": "Bus", "nodes": [root]}],
            "nodes": self.nodes,
            "meshes": self.meshes,
            "materials": self.materials(),
            "accessors": self.accessors,
            "bufferViews": self.buffer_views,
            "buffers": [{"byteLength": len(self.bin)}],
        }
        js = json.dumps(doc, separators=(",", ":")).encode()
        js += b" " * (-len(js) % 4)
        binary = bytes(self.bin) + b"\0" * (-len(self.bin) % 4)
        total = 12 + 8 + len(js) + 8 + len(binary)
        with open(path, "wb") as f:
            f.write(struct.pack("<III", 0x46546C67, 2, total))
            f.write(struct.pack("<II", len(js), 0x4E4F534A) + js)
            f.write(struct.pack("<II", len(binary), 0x004E4942) + binary)


def build(out_path):
    g = Gltf()
    stats = {}
    children = []

    def count(name, mesh):
        stats[name] = mesh.triangle_count()
        return mesh

    # Body LODs. Separate parts (lamps, displays, plates) come from the LOD 0 body.
    lod_children = {0: [], 1: [], 2: []}
    loose = {}
    shadow_proxy = build_shadow_hull()
    for lod in range(3):
        parts = build_body(lod)
        body = parts.pop("body")
        roof = build_roof_units(lod)
        # Near LODs cast no shadow themselves: the coarse LOD 2 shell does it for them in
        # one draw call per shadow split (proxy below).
        own_shadow = None if lod == 2 else NO_SHADOW
        # One node per LOD keeps the draw calls down (one per material).
        body.add_mesh(roof)
        if lod < 2:
            body.add_mesh(build_underbody())
        if lod > 0:
            body.add_mesh(build_inner_box())  # LOD 0 has the full interior instead
        if lod == INNER_SKIN_LOD:
            inner_skin = parts.pop("inner")
        if lod == 0:
            body.add_mesh(build_rear_grille())
            loose = parts
        lod_children[lod].append(g.node("Body_LOD%d" % lod, count("Body_LOD%d" % lod, body), extras=own_shadow))

    # Cab and saloon: seen through windows and open doors and from the driver's seat (LOD 0 range).
    inner_skin.add_mesh(build_interior())
    interior = [g.node("Cab", count("Cab", inner_skin))]
    sw = build_steering_wheel()
    tilt = rot_x(STEER_TILT)  # local +Y -> up and back (+z) towards the driver
    interior.append(g.node("SteeringWheel", count("SteeringWheel", sw), translation=STEER_POS,
                           rotation=mat_to_quat(tilt), extras={"omniabus": {"role": "steering_wheel", "axis": [0, 1, 0]}}))
    interior.append(g.node("DriverEye", translation=DRIVER_EYE, extras={"omniabus": {"role": "driver_eye"}}))
    for name, at, turn in passenger_places():
        interior.append(g.node(name, translation=at, rotation=(0.0, math.sin(turn / 2), 0.0, math.cos(turn / 2)) if turn else None))
    lod_children[0].append(g.node("Interior", children=interior, extras={"omniabus": {
        "visibility_range": list(LOD_RANGES["Interior"]), "cast_shadow": False}}))
    wipers = [("Wiper_L", (-0.98, WINDSCREEN[1] + 0.05, ZF - 0.012), 0.95), ("Wiper_R", (0.12, WINDSCREEN[1] + 0.03, ZF - 0.012), 0.95)]
    for name, pos, length in wipers:
        lod_children[0].append(g.node(name, count(name, build_wiper(length)), translation=pos,
                                      rotation=mat_to_quat(rot_z(math.radians(4.0))),
                                      extras={"omniabus": {"role": "wiper", "axis": [0, 0, 1], "cast_shadow": False}}))
    for lod in range(3):
        children.append(g.node("LOD%d" % lod, children=lod_children[lod],
                               extras={"omniabus": {"visibility_range": list(LOD_RANGES["LOD%d" % lod])}}))

    # Near/mid details: doors, mirrors, displays, plates (the far LOD paints doors on).
    near_mid = []
    for i, (z0, z1) in enumerate(DOORS, start=1):
        width = (z1 - z0) * 0.5
        for leaf, hinge_z, direction, open_sign in (("Front", z0, 1.0, -1.0), ("Rear", z1, -1.0, 1.0)):
            name = "Door%d_%s" % (i, leaf)
            near_mid.append(g.node(name, count(name, build_door_leaf(width, direction)),
                                   translation=(DOOR_X, DOOR_BOT, hinge_z),
                                   extras={"omniabus": {"role": "door_leaf", "door": i, "axis": [0, 1, 0], "cast_shadow": False,
                                                        "open_angle": round(open_sign * math.radians(95.0), 4)}}))
    for name, sgn in (("Mirror_L", -1.0), ("Mirror_R", 1.0)):
        mount = (sgn * 1.12, ROOF - 0.20, ZF + 0.06)
        mirror = build_mirror(sgn)
        shadow_proxy.add_mesh(mirror, offset=mount, material="Paint_Black")
        near_mid.append(g.node(name, count(name, mirror), translation=mount,
                               extras={"omniabus": {"role": "mirror", "cast_shadow": False}}))
    for name in ("Display_Front", "Display_Side", "Display_Rear"):
        near_mid.append(g.node(name, count(name, loose.pop(name)),
                               extras={"omniabus": {"role": "destination_display", "cast_shadow": False}}))
    children.append(g.node("LOD01", children=near_mid,
                           extras={"omniabus": {"visibility_range": list(LOD_RANGES["LOD01"])}}))

    # Lamps stay visible at every distance (lights at night).
    lights = []
    for name in ("Light_Head_L", "Light_Head_R", "Light_Tail_L", "Light_Tail_R",
                 "Indicator_FL", "Indicator_FR", "Indicator_RL", "Indicator_RR"):
        role = "indicator" if name.startswith("Indicator") else ("headlight" if "Head" in name else "tail_light")
        tags = {"role": role}
        if role == "indicator":
            tags["visibility_range"] = list(LOD_RANGES["LOD01"])  # not driven yet: no far draw calls
        lights.append(g.node(name, count(name, loose.pop(name)), extras={"omniabus": tags}))
    children.append(g.node("Lights", children=lights, extras=NO_SHADOW))
    assert not loose, "unplaced body parts: %s" % sorted(loose)

    # Wheels at the physics wheel positions (nominal ride height).
    wheels = [("Wheel_FL", -FRONT_WHEEL_X, FRONT_AXLE_Z, False), ("Wheel_FR", FRONT_WHEEL_X, FRONT_AXLE_Z, False),
              ("Wheel_RL", -REAR_WHEEL_X, REAR_AXLE_Z, True), ("Wheel_RR", REAR_WHEEL_X, REAR_AXLE_Z, True)]
    for name, x, z, rear in wheels:
        lods = []
        for lod in (0, 1):
            m = Mesh()
            m.add_mesh(build_wheel(rear, lod), mirror_x=x < 0)
            lods.append(g.node("%s_LOD%d" % (name, lod), count("%s_LOD%d" % (name, lod), m),
                               extras={"omniabus": {"visibility_range": list(LOD_RANGES["LOD%d" % lod] if lod == 0 else (40.0, 0.0))}}))
        # Wheels cast no shadow of their own: a static copy in the proxy does (they hardly
        # show under the body, and every shadow-casting instance costs draw calls).
        shadow_proxy.add_mesh(build_shadow_wheel(rear), offset=(x, WHEEL_Y, z))
        children.append(g.node(name, translation=(x, WHEEL_Y, z), children=lods,
                               extras={"omniabus": {"role": "wheel", "radius": WHEEL_RADIUS, "cast_shadow": False}}))
    # All static shadow casters in one mesh: one draw call per shadow split.
    children.append(g.node("ShadowProxy", count("ShadowProxy", shadow_proxy),
                           extras={"omniabus": {"visibility_range": [0.0, LOD_RANGES["LOD2"][0]], "shadow_only": True}}))

    root = g.node("BusModel", children=children, extras={"omniabus": {"format": "bus-model", "version": FORMAT_VERSION}})
    g.write(out_path, root)
    return stats


def main():
    out = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(__file__).resolve().parents[2] / "game/assets/vehicles/bus-linz-ag/model.glb"
    out.parent.mkdir(parents=True, exist_ok=True)
    stats = build(out)
    near = sum(v for k, v in stats.items() if "LOD1" not in k and "LOD2" not in k and k != "ShadowProxy")
    for k, v in stats.items():
        print("%-20s %6d" % (k, v))
    print("LOD0 view total: %d triangles; LOD1 body %d; LOD2 body %d" % (near, stats["Body_LOD1"], stats["Body_LOD2"]))
    print("wrote", out, out.stat().st_size, "bytes")


if __name__ == "__main__":
    main()
