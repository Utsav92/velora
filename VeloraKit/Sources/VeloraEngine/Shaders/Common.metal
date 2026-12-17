#include <metal_stdlib>
using namespace metal;

typedef texture2d<float, access::sample> Src;
typedef texture2d<float, access::write> Dst;
constexpr sampler lin(coord::normalized, address::clamp_to_edge, filter::linear);

// Working textures are linear Rec.709 primaries, premultiplied alpha, rgba16Float.
static float3 toGamma(float3 c) { return select(1.055 * pow(max(c, 0.0), float3(1/2.4)) - 0.055, 12.92 * c, c <= 0.0031308); }
static float3 toLinear(float3 c) { return select(pow((max(c, 0.0) + 0.055) / 1.055, float3(2.4)), c / 12.92, c <= 0.04045); }
static float4 unpremul(float4 c) { return c.a > 1e-5 ? float4(c.rgb / c.a, c.a) : float4(0); }
static float4 premul(float4 c) { return float4(c.rgb * c.a, c.a); }
static float luma(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }
static float hash21(float2 p) {
    uint2 q = uint2(int2(floor(p))) * uint2(1597334673u, 3812015801u);
    uint n = (q.x ^ q.y) * 1597334673u;
    return float(n) / 4294967295.0;
}
static float3 rgb2hsv(float3 c) {
    float4 K = float4(0, -1.0/3, 2.0/3, -1);
    float4 p = mix(float4(c.bg, K.wz), float4(c.gb, K.xy), step(c.b, c.g));
    float4 q = mix(float4(p.xyw, c.r), float4(c.r, p.yzx), step(p.x, c.r));
    float d = q.x - min(q.w, q.y);
    return float3(abs(q.z + (q.w - q.y) / (6 * d + 1e-10)), d / (q.x + 1e-10), q.x);
}
static float3 hsv2rgb(float3 c) {
    float3 p = abs(fract(c.xxx + float3(1, 2.0/3, 1.0/3)) * 6 - 3);
    return c.z * mix(float3(1), saturate(p - 1), c.y);
}
