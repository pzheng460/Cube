R"metal(
#include <metal_stdlib>
using namespace metal;

struct Cell { uint atlas, fg, bg, flags; };
struct Params {
    uint width, height, cellW, cellH, pad, cols, rows, base;
    int cursor, shape, focused, selStart, selEnd;
    uint thickness;
    uint cursorColor, cursorText, selection, selectionText, clearColor;
};
struct Vertex {
    float4 position [[position]];
    float2 local;
    float2 atlas [[flat]];
    half3 fg [[flat]];
    half4 bg [[flat]];
    uint flags [[flat]];
    int cursor [[flat]];
};

half3 rgb(uint c) {
    return half3(c >> 16 & 255, c >> 8 & 255, c & 255) * (1.0h/255.0h);
}

vertex Vertex cellVertex(uint v [[vertex_id]], uint i [[instance_id]],
                         device const Cell *cells [[buffer(0)]],
                         constant Params& p [[buffer(1)]]) {
    uint col = i % p.cols, row = i / p.cols;
    uint stored = (row + p.base) % p.rows;
    Cell c = cells[stored * p.cols + col];
    float2 unit = float2(v & 1, v >> 1);
    float2 size = float2(p.cellW, p.cellH);
    float2 pos = (float2(col, row) + unit) * size + float(p.pad);
    Vertex o;
    o.position = float4(pos / float2(p.width,p.height) * float2(2,-2) + float2(-1,1),0,1);
    o.local = unit * size;
    o.atlas = float2(c.atlas & 65535, c.atlas >> 16);
    o.fg = rgb(c.fg);
    o.bg = half4(rgb(c.bg),half(c.bg>>24)*(1.0h/255.0h));
    o.flags = c.flags;
    bool selected = int(i) >= p.selStart && int(i) < p.selEnd;
    // Blank cells of the default background were already drawn by the
    // attachment clear. Cull both triangles before the fragment stage.
    if (!selected && int(i) != p.cursor && c.bg == p.clearColor &&
        !(c.flags & (8u | 128u | 256u | 1024u)))
        o.position = float4(-2,-2,0,1);
    if (selected) {
        o.bg = half4(rgb(p.selection),1);
        o.fg = rgb(p.selectionText);
    }
    o.cursor = int(i) != p.cursor ? 0 : !p.focused ? 4 :
               p.shape >= 5 ? 3 : p.shape >= 3 ? 2 : 1;
    if (o.cursor == 1) {
        o.fg = rgb(p.cursorText);
        o.bg = half4(rgb(p.cursorColor),1);
    }
    return o;
}

inline half4 shade(Vertex in, texture2d<half,access::read> glyphs, constant Params& p) {
    uint2 xy = uint2(in.local);
    bool bottom = xy.y + p.thickness >= p.cellH;
    bool edge = bottom || xy.x < p.thickness || xy.y < p.thickness || xy.x + p.thickness >= p.cellW;
    if ((in.cursor == 4 && edge) || (in.cursor == 3 && xy.x < p.thickness) ||
        (in.cursor == 2 && bottom)) return half4(rgb(p.cursorColor),1);
    half4 color = in.bg;
    if ((in.flags & 64u) == 0) {
        if (in.flags & 1024u) {
            uint mask = uint(in.atlas.x);
            uint2 c = (uint2(p.cellW,p.cellH)-p.thickness)/2;
            bool h = xy.y >= c.y && xy.y < c.y + p.thickness;
            bool v = xy.x >= c.x && xy.x < c.x + p.thickness;
            if ((h && (((mask&1u) && xy.x < c.x + p.thickness) || ((mask&2u) && xy.x >= c.x))) ||
                (v && (((mask&4u) && xy.y < c.y + p.thickness) || ((mask&8u) && xy.y >= c.y))))
                color = half4(in.fg,1);
        } else if (in.flags & 256u) {
            half4 g = glyphs.read(uint2(in.atlas) + xy);
            color = (in.flags & 512u) ? g + in.bg*(1.0h-g.a) : mix(in.bg,half4(in.fg,1),g.a);
        }
        if (((in.flags & 8u) && xy.y + 3*p.thickness >= p.cellH && xy.y + 2*p.thickness < p.cellH)
         || ((in.flags & 128u) && xy.y >= p.cellH/2 && xy.y < p.cellH/2 + p.thickness))
            color = half4(in.fg,1);
    }
    return color;
}

// Leave alpha dead in the opaque variant so Metal can eliminate all
// per-fragment alpha arithmetic without a mode branch.
fragment half4 cellFragment(Vertex in [[stage_in]],
                            texture2d<half,access::read> glyphs [[texture(0)]],
                            constant Params& p [[buffer(1)]]) {
    return half4(shade(in,glyphs,p).rgb,1);
}
fragment half4 transparentFragment(Vertex in [[stage_in]],
                                   texture2d<half,access::read> glyphs [[texture(0)]],
                                   constant Params& p [[buffer(1)]]) {
    return shade(in,glyphs,p);
}
)metal"
