// bins: [0..<768) RGB histogram, then 256x128 luma waveform, 3x(256x128) parade, 256x256 vectorscope.
kernel void scopes(Src src [[texture(0)]], device atomic_uint* bins [[buffer(0)]], constant uint2& grid [[buffer(1)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= grid.x || gid.y >= grid.y) return;
    float2 uv = (float2(gid) + 0.5) / float2(grid);
    float3 g = saturate(toGamma(unpremul(src.sample(lin, uv)).rgb));
    uint3 q = uint3(g * 255 + 0.5);
    atomic_fetch_add_explicit(&bins[q.r], 1, memory_order_relaxed);
    atomic_fetch_add_explicit(&bins[256 + q.g], 1, memory_order_relaxed);
    atomic_fetch_add_explicit(&bins[512 + q.b], 1, memory_order_relaxed);
    uint col = min(uint(uv.x * 256), 255u);
    float y = luma(g);
    atomic_fetch_add_explicit(&bins[768 + uint(y * 127 + 0.5) * 256 + col], 1, memory_order_relaxed);
    for (uint ch = 0; ch < 3; ch++)
        atomic_fetch_add_explicit(&bins[768 + 32768 * (1 + ch) + uint(g[ch] * 127 + 0.5) * 256 + col], 1, memory_order_relaxed);
    float cb = (g.b - y) / 1.8556, cr = (g.r - y) / 1.5748;
    uint2 v = uint2(clamp((float2(cb, cr) + 0.5) * 255, 0.0, 255.0));
    atomic_fetch_add_explicit(&bins[768 + 32768 * 4 + v.y * 256 + v.x], 1, memory_order_relaxed);
}
