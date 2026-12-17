struct LayerParams {
    float3x3 toLayer;     // canvas pixel -> layer uv
    float4 crop;          // left, top, right, bottom
    float opacity; int blend; int flipH; int flipV;
};

static float3 blendChannel(int mode, float3 b, float3 s) {
    switch (mode) {
    case 1: return b * s;
    case 2: return b + s - b * s;
    case 3: return select(1 - 2 * (1 - b) * (1 - s), 2 * b * s, b <= 0.5);
    case 4: return min(b, s);
    case 5: return max(b, s);
    case 6: return select(min(float3(1), b / max(1 - s, 1e-5)), float3(0), b <= 0);
    case 7: return select(1 - min(float3(1), (1 - b) / max(s, 1e-5)), float3(1), b >= 1);
    case 8: { float3 d = select(sqrt(b), ((16 * b - 12) * b + 4) * b, b <= 0.25);
              return select(b + (2 * s - 1) * (d - b), b - (1 - 2 * s) * b * (1 - b), s <= 0.5); }
    case 9: return select(1 - 2 * (1 - b) * (1 - s), 2 * b * s, s <= 0.5);
    case 10: return abs(b - s);
    case 11: return b + s - 2 * b * s;
    default: return s;
    }
}

kernel void composite(Src layer [[texture(0)]], texture2d<float, access::read> base [[texture(1)]], Dst dst [[texture(2)]],
                      constant LayerParams& P [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 b = base.read(gid);
    float3 q = P.toLayer * float3(float2(gid) + 0.5, 1);
    if (q.z <= 1e-6) { dst.write(b, gid); return; }
    float2 uv = q.xy / q.z;
    float2 lsize = float2(layer.get_width(), layer.get_height());
    float2 fw = float2(length(float2(P.toLayer[0].x, P.toLayer[1].x)), length(float2(P.toLayer[0].y, P.toLayer[1].y))) / q.z;
    float2 lo = P.crop.xy, hi = 1 - P.crop.zw;
    float2 cov = saturate((uv - lo) / fw + 0.5) * saturate((hi - uv) / fw + 0.5);
    float a = cov.x * cov.y * P.opacity;
    if (a <= 0) { dst.write(b, gid); return; }
    if (P.flipH) uv.x = 1 - uv.x;
    if (P.flipV) uv.y = 1 - uv.y;
    float4 s = layer.sample(lin, clamp(uv, 0.5 / lsize, 1 - 0.5 / lsize)) * a;
    if (P.blend == 0) { dst.write(s + b * (1 - s.a), gid); return; }
    float4 su = unpremul(s), bu = unpremul(b);
    float3 mixed = toLinear(blendChannel(P.blend, saturate(toGamma(bu.rgb)), saturate(toGamma(su.rgb))));
    float3 rgb = s.rgb * (1 - b.a) + b.rgb * (1 - s.a) + s.a * b.a * mixed;
    dst.write(float4(rgb, s.a + b.a * (1 - s.a)), gid);
}

kernel void fillColor(Dst dst [[texture(0)]], constant float4& c [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    dst.write(float4(toLinear(c.rgb) * c.a, c.a), gid);
}
