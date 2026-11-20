#!/usr/bin/env python3
"""Writes the model fixtures in tests/run/testdata/models.

    python3 tools/genmodels.py

rig.fbx and rig_ascii.fbx hold the same FBX 7.4 document, once in the
binary encoding (zlib-compressed vertex array, 32-bit record headers) and
once as ASCII, so tests/run/model_fbx.bi can check that both read the same.
The document has two models with a pivot-free transform, a mesh of a quad
and a triangle with two materials (split by polygon), normals, an indexed
uv layer, a skin cluster, a texture with embedded image bytes, a second
bone with a duplicate name, and an animation stack moving the bone.

The OBJ, MTL and STL fixtures are plain text and written as they are.
"""

import base64
import os
import struct
import zlib

OUT = os.path.join(os.path.dirname(__file__), "..", "tests", "run", "testdata", "models")

KTIME_SECOND = 46186158000


class Arr:
    """A typed array value: kind is one of i, l, d, f, b."""

    def __init__(self, kind, values, compress=False):
        self.kind = kind
        self.values = list(values)
        self.compress = compress


class Raw:
    def __init__(self, data):
        self.data = data


class Node:
    def __init__(self, name, props=(), children=()):
        self.name = name
        self.props = list(props)
        self.children = list(children)


def P(name, ptype, label, flags, *values):
    return Node("P", [name, ptype, label, flags, *values])


def props70(*ps):
    return Node("Properties70", [], ps)


def obj(kind, oid, cls_name, sub, children=()):
    # cls_name is "Class::Name" as ASCII FBX writes it
    return Node(kind, [oid, cls_name, sub], children)


IDENTITY = [1.0, 0, 0, 0, 0, 1.0, 0, 0, 0, 0, 1.0, 0, 0, 0, 0, 1.0]
LINK = [1.0, 0, 0, 0, 0, 1.0, 0, 0, 0, 0, 1.0, 0, 0, 0, 5.0, 1.0]


def document():
    header = Node("FBXHeaderExtension", [], [
        Node("FBXHeaderVersion", [1003]),
        Node("FBXVersion", [7400]),
        Node("Creator", ["bismuth genmodels.py"]),
    ])
    globals_ = Node("GlobalSettings", [], [
        Node("Version", [1000]),
        props70(
            P("UpAxis", "int", "Integer", "", 1),
            P("UpAxisSign", "int", "Integer", "", 1),
            P("FrontAxis", "int", "Integer", "", 2),
            P("FrontAxisSign", "int", "Integer", "", 1),
            P("UnitScaleFactor", "double", "Number", "", 1.0),
            P("TimeMode", "enum", "", "", 6),
        ),
    ])
    definitions = Node("Definitions", [], [
        Node("Version", [100]),
        Node("ObjectType", ["Model"], [
            Node("Count", [3]),
            Node("PropertyTemplate", ["FbxNode"], [
                props70(
                    P("Lcl Scaling", "Lcl Scaling", "", "A", 1.0, 1.0, 1.0),
                    P("RotationOrder", "enum", "", "", 0),
                ),
            ]),
        ]),
    ])
    geometry = obj("Geometry", 1001, "Geometry::PlaneGeo", "Mesh", [
        Node("Vertices", [Arr("d", [0, 0, 0, 1, 0, 0, 1, 1, 0, 0, 1, 0, 2, 0, 0], compress=True)]),
        Node("PolygonVertexIndex", [Arr("i", [0, 1, 2, -4, 1, 4, -3])]),
        Node("GeometryVersion", [124]),
        Node("LayerElementNormal", [0], [
            Node("Version", [101]),
            Node("Name", [""]),
            Node("MappingInformationType", ["ByPolygonVertex"]),
            Node("ReferenceInformationType", ["Direct"]),
            Node("Normals", [Arr("d", [0, 0, 1] * 7)]),
        ]),
        Node("LayerElementUV", [0], [
            Node("Version", [101]),
            Node("Name", ["map1"]),
            Node("MappingInformationType", ["ByPolygonVertex"]),
            Node("ReferenceInformationType", ["IndexToDirect"]),
            Node("UV", [Arr("d", [0, 0, 1, 0, 1, 1, 0, 1, 2, 0])]),
            Node("UVIndex", [Arr("i", [0, 1, 2, 3, 1, 4, 2])]),
        ]),
        Node("LayerElementMaterial", [0], [
            Node("Version", [101]),
            Node("Name", [""]),
            Node("MappingInformationType", ["ByPolygon"]),
            Node("ReferenceInformationType", ["IndexToDirect"]),
            Node("Materials", [Arr("i", [0, 1])]),
        ]),
        Node("Layer", [0], [
            Node("Version", [100]),
            Node("LayerElement", [], [Node("Type", ["LayerElementNormal"]), Node("TypedIndex", [0])]),
        ]),
    ])
    plane = obj("Model", 2001, "Model::Plane", "Mesh", [
        Node("Version", [232]),
        props70(
            P("Lcl Translation", "Lcl Translation", "", "A", 1.0, 2.0, 3.0),
            P("Lcl Rotation", "Lcl Rotation", "", "A", 0.0, 0.0, 90.0),
            P("Lcl Scaling", "Lcl Scaling", "", "A", 2.0, 2.0, 2.0),
            P("Tag", "KString", "", "U", "flag"),
        ),
        Node("Shading", ["T"]),
        Node("Culling", ["CullingOff"]),
    ])
    bone = obj("Model", 2002, "Model::Bone", "LimbNode", [
        Node("Version", [232]),
        props70(P("Lcl Translation", "Lcl Translation", "", "A", 0.0, 0.0, 0.0)),
    ])
    bone2 = obj("Model", 2003, "Model::Bone", "LimbNode", [
        Node("Version", [232]),
        props70(P("Lcl Translation", "Lcl Translation", "", "A", 0.0, 1.0, 0.0)),
    ])
    attr = obj("NodeAttribute", 3001, "NodeAttribute::", "LimbNode", [Node("TypeFlags", ["Skeleton"])])
    green = obj("Material", 4001, "Material::Green", "", [
        Node("Version", [102]),
        Node("ShadingModel", ["phong"]),
        props70(
            P("DiffuseColor", "Color", "", "A", 0.0, 1.0, 0.0),
            P("DiffuseFactor", "Number", "", "A", 0.5),
            P("Opacity", "double", "Number", "", 1.0),
            P("ShininessExponent", "double", "Number", "", 20.0),
        ),
    ])
    plain = obj("Material", 4002, "Material::Plain", "", [
        Node("Version", [102]),
        Node("ShadingModel", ["lambert"]),
        props70(P("DiffuseColor", "Color", "", "A", 1.0, 1.0, 1.0)),
    ])
    texture = obj("Texture", 5001, "Texture::Tex", "", [
        Node("Type", ["TextureVideoClip"]),
        Node("FileName", ["C:/assets/tex.png"]),
        Node("RelativeFilename", ["tex.png"]),
        props70(
            P("UVSet", "KString", "", "", "map1"),
            P("Scaling", "Vector", "", "A", 2.0, 3.0, 1.0),
        ),
    ])
    video = obj("Video", 5101, "Video::TexVideo", "Clip", [
        Node("Type", ["Clip"]),
        Node("RelativeFilename", ["tex.png"]),
        Node("Content", [Raw(b"PNGDATA")]),
    ])
    skin = obj("Deformer", 6001, "Deformer::Skin", "Skin", [
        Node("Version", [101]),
        Node("Link_DeformAcuracy", [50.0]),
    ])
    cluster = obj("Deformer", 6002, "SubDeformer::Cluster", "Cluster", [
        Node("Version", [100]),
        Node("Indexes", [Arr("i", [0, 1, 4])]),
        Node("Weights", [Arr("d", [1.0, 0.5, 0.25])]),
        Node("Transform", [Arr("d", IDENTITY)]),
        Node("TransformLink", [Arr("d", LINK)]),
    ])
    stack = obj("AnimationStack", 7001, "AnimStack::Take 001", "", [
        props70(P("LocalStop", "KTime", "Time", "", KTIME_SECOND)),
    ])
    layer = obj("AnimationLayer", 7002, "AnimLayer::BaseLayer", "")
    curve_node = obj("AnimationCurveNode", 7003, "AnimCurveNode::T", "", [
        props70(
            P("d|X", "Number", "", "A", 0.0),
            P("d|Y", "Number", "", "A", 0.0),
            P("d|Z", "Number", "", "A", 0.0),
        ),
    ])
    curve = obj("AnimationCurve", 7004, "AnimCurve::", "", [
        Node("Default", [0.0]),
        Node("KeyVer", [4008]),
        Node("KeyTime", [Arr("l", [0, KTIME_SECOND])]),
        Node("KeyValueFloat", [Arr("f", [0.0, 10.0])]),
        Node("KeyAttrFlags", [Arr("i", [24836])]),
        Node("KeyAttrDataFloat", [Arr("i", [0, 0, 0, 0])]),
        Node("KeyAttrRefCount", [Arr("i", [2])]),
    ])
    objects = Node("Objects", [], [geometry, plane, bone, bone2, attr, green, plain, texture, video,
                                    skin, cluster, stack, layer, curve_node, curve])

    def C(kind, child, parent, prop=None):
        return Node("C", [kind, child, parent] + ([prop] if prop is not None else []))

    connections = Node("Connections", [], [
        C("OO", 2001, 0),
        C("OO", 2002, 0),
        C("OO", 2003, 2002),
        C("OO", 3001, 2002),
        C("OO", 1001, 2001),
        C("OO", 4001, 2001),
        C("OO", 4002, 2001),
        C("OP", 5001, 4001, "DiffuseColor"),
        C("OO", 5101, 5001),
        C("OO", 6001, 1001),
        C("OO", 6002, 6001),
        C("OO", 2002, 6002),
        C("OO", 7002, 7001),
        C("OO", 7003, 7002),
        C("OP", 7003, 2002, "Lcl Translation"),
        C("OP", 7004, 7003, "d|X"),
    ])
    return [header, globals_, definitions, objects, connections]


# ---------------------------------------------------------------- binary

def binary_name(s):
    # "Class::Name" -> "Name\x00\x01Class", as binary FBX stores object names
    if "::" in s:
        cls, name = s.split("::", 1)
        return name.encode() + b"\x00\x01" + cls.encode()
    return s.encode()


def encode_prop(v, is_object_name=False):
    if isinstance(v, bool):
        return b"C" + struct.pack("<B", int(v))
    if isinstance(v, int):
        if -2**31 <= v < 2**31:
            return b"I" + struct.pack("<i", v)
        return b"L" + struct.pack("<q", v)
    if isinstance(v, float):
        return b"D" + struct.pack("<d", v)
    if isinstance(v, str):
        data = binary_name(v) if is_object_name else v.encode()
        return b"S" + struct.pack("<I", len(data)) + data
    if isinstance(v, Raw):
        return b"R" + struct.pack("<I", len(v.data)) + v.data
    if isinstance(v, Arr):
        fmt = {"i": "<i", "l": "<q", "d": "<d", "f": "<f", "b": "<B"}[v.kind]
        raw = b"".join(struct.pack(fmt, x) for x in v.values)
        if v.compress:
            data = zlib.compress(raw)
            return v.kind.encode() + struct.pack("<III", len(v.values), 1, len(data)) + data
        return v.kind.encode() + struct.pack("<III", len(v.values), 0, len(raw)) + raw
    raise TypeError(v)


OBJECT_KINDS = {"Geometry", "Model", "NodeAttribute", "Material", "Texture", "Video", "Deformer",
                "AnimationStack", "AnimationLayer", "AnimationCurveNode", "AnimationCurve"}


def encode_node(node, offset, in_objects=False):
    props = b"".join(encode_prop(v, in_objects and node.name in OBJECT_KINDS and i == 1)
                     for i, v in enumerate(node.props))
    name = node.name.encode()
    head = 13 + len(name)
    body = props
    pos = offset + head + len(props)
    kids = b""
    for c in node.children:
        enc = encode_node(c, pos + len(kids), in_objects or node.name == "Objects")
        kids += enc
    if node.children or not node.props:
        kids += b"\x00" * 13
    end = offset + head + len(body) + len(kids)
    return struct.pack("<IIIB", end, len(node.props), len(props), len(name)) + name + body + kids


def write_binary(path, nodes):
    out = bytearray(b"Kaydara FBX Binary  \x00\x1a\x00" + struct.pack("<I", 7400))
    for n in nodes:
        out += encode_node(n, len(out))
    out += b"\x00" * 13
    # a footer as the SDK writes one (readers stop at the null record)
    out += bytes(16) + bytes(4) + struct.pack("<I", 7400) + bytes(120)
    out += bytes([0xf8, 0x5a, 0x8c, 0x6a, 0xde, 0xf5, 0xd9, 0x7e, 0xec, 0xe9, 0x0c, 0xe3, 0x75, 0x8f, 0x29, 0x0b])
    with open(path, "wb") as f:
        f.write(out)


# ---------------------------------------------------------------- ASCII

def ascii_value(v):
    if isinstance(v, bool):
        return "1" if v else "0"
    if isinstance(v, int):
        return str(v)
    if isinstance(v, float):
        return repr(v)
    if isinstance(v, str):
        return '"' + v.replace('"', "&quot;") + '"'
    if isinstance(v, Raw):
        return '"' + base64.b64encode(v.data).decode() + '"'
    raise TypeError(v)


def ascii_node(node, depth, lines):
    pad = "\t" * depth
    if len(node.props) == 1 and isinstance(node.props[0], Arr):
        a = node.props[0]
        vals = ",".join(repr(float(x)) if a.kind in "df" else str(x) for x in a.values)
        lines.append(f"{pad}{node.name}: *{len(a.values)} {{")
        lines.append(f"{pad}\ta: {vals}")
        lines.append(f"{pad}}}")
        return
    head = f"{pad}{node.name}: " + ", ".join(ascii_value(v) for v in node.props)
    if node.children or not node.props:
        lines.append(head.rstrip() + " {")
        for c in node.children:
            ascii_node(c, depth + 1, lines)
        lines.append(pad + "}")
    else:
        lines.append(head)


def write_ascii(path, nodes):
    lines = ["; FBX 7.4.0 project file", "; written by tools/genmodels.py", ""]
    for n in nodes:
        ascii_node(n, 0, lines)
    with open(path, "w", newline="\n") as f:
        f.write("\n".join(lines) + "\n")


# ---------------------------------------------------------------- text fixtures

CUBE_OBJ = """# a cube of side 2 around the origin, with two materials
mtllib cube.mtl
o Cube
v -1 -1 1
v 1 -1 1
v 1 1 1
v -1 1 1
v -1 -1 -1
v 1 -1 -1
v 1 1 -1
v -1 1 -1
vt 0 0
vt 1 0
vt 1 1
vt 0 1
vn 0 0 1
vn 0 0 -1
vn 1 0 0
vn -1 0 0
vn 0 1 0
vn 0 -1 0
s off
usemtl red
f 1/1/1 2/2/1 3/3/1 4/4/1
f 6/1/2 5/2/2 8/3/2 7/4/2
f 2/1/3 6/2/3 7/3/3 3/4/3
usemtl blue
f 5/1/4 1/2/4 4/3/4 8/4/4
f 4/1/5 3/2/5 7/3/5 8/4/5
f -4/1/6 -3/2/6 -7/3/6 -8/4/6
"""

CUBE_MTL = """# materials for cube.obj
newmtl red
Ka 0 0 0
Kd 1 0 0
Ks 0.5 0.5 0.5
Ns 32
d 1
illum 2
map_Kd -s 2 2 1 -clamp on red.png

newmtl blue
Kd 0 0 1
d 0.5
Pr 0.25
Pm 1
illum 1
norm -bm 0.5 blue_normal.png
"""

# an L-shaped hexagon (concave), a line and a point, with vertex colours
SHAPES_OBJ = """g shapes
v 0 0 0 1 0 0
v 2 0 0 1 0 0
v 2 1 0 1 0 0
v 1 1 0 0 1 0
v 1 2 0 0 1 0
v 0 2 0 0 0 1
f 1 2 3 4 5 6
l 1 3 5
p 2
"""

TETRA_STL = """solid tetra
  facet normal 0 0 -1
    outer loop
      vertex 0 0 0
      vertex 0 1 0
      vertex 1 0 0
    endloop
  endfacet
  facet normal 0 -1 0
    outer loop
      vertex 0 0 0
      vertex 1 0 0
      vertex 0 0 1
    endloop
  endfacet
  facet normal -1 0 0
    outer loop
      vertex 0 0 0
      vertex 0 0 1
      vertex 0 1 0
    endloop
  endfacet
  facet normal 0.57735 0.57735 0.57735
    outer loop
      vertex 1 0 0
      vertex 0 1 0
      vertex 0 0 1
    endloop
  endfacet
endsolid tetra
"""


def main():
    os.makedirs(OUT, exist_ok=True)
    doc = document()
    write_binary(os.path.join(OUT, "rig.fbx"), doc)
    write_ascii(os.path.join(OUT, "rig_ascii.fbx"), doc)
    for name, text in (("cube.obj", CUBE_OBJ), ("cube.mtl", CUBE_MTL), ("shapes.obj", SHAPES_OBJ),
                       ("tetra.stl", TETRA_STL)):
        with open(os.path.join(OUT, name), "w", newline="\n") as f:
            f.write(text)


if __name__ == "__main__":
    main()
