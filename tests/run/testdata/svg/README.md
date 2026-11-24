# Claymore's editor icons

The 42 SVG icons of the Claymore editor (`assets/icons` in
ryan/claymore), unchanged, used by `tests/run/ui_svg_icons.bi`: they are
what std.ui's SVG rasterizer (`std/ui/svg.bi`) was written to draw, and
between them they use every element and attribute it supports but
`transform` and `gradientTransform` (which `tests/run/ui_svg.bi` covers).
