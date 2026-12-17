struct GradeParams {
    float exposure, contrast, temperature, tint, saturation, vibrance, blacks, whites, highlights, shadows;
    float lutIntensity; int lutSize;
    float4 lift, gammaW, gain, offset;
};

// curves: 256x1, rows packed in two textures: A = (master, r, g, b), B = (hueVsHue, hueVsSat, lumaVsSat, -)
kernel void grade(Src src [[texture(0)]], Dst dst [[texture(1)]], Src curvesA [[texture(2)]], Src curvesB [[texture(3)]],
                  texture3d<float, access::sample> lut [[texture(4)]], constant GradeParams& P [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 u = unpremul(src.read(gid));
    float3 lc = u.rgb * exp2(P.exposure);
    lc *= float3(1 + 0.25 * P.temperature + 0.08 * P.tint, 1 - 0.16 * P.tint, 1 - 0.25 * P.temperature + 0.08 * P.tint);
    float3 g = toGamma(lc);
    g = (g - 0.5) * (1 + P.contrast) + 0.5;
    float y = luma(g);
    g += P.blacks * 0.25 * pow(1 - saturate(y), 4.0);
    g += P.whites * 0.25 * pow(saturate(y), 4.0);
    g += P.shadows * 0.35 * (1 - smoothstep(0.0, 0.6, y));
    g += P.highlights * 0.35 * smoothstep(0.4, 1.0, y);
    float3 lift = (P.lift.rgb + P.lift.a) * 0.3, gain = 1 + (P.gain.rgb + P.gain.a) * 0.6;
    g = g * gain + lift * (1 - saturate(g)) + (P.offset.rgb + P.offset.a) * 0.3;
    g = pow(max(g, 0.0), exp2(-(P.gammaW.rgb + P.gammaW.a)));
    float sat = max3(g.r, g.g, g.b) - min3(g.r, g.g, g.b);
    g = mix(float3(luma(g)), g, (1 + P.saturation) * (1 + P.vibrance * (1 - saturate(sat))));
    g = saturate(g);
    auto at = [](float v) { return float2(v * (255.0 / 256) + 0.5 / 256, 0.5); };
    g = float3(curvesA.sample(lin, at(g.r)).x, curvesA.sample(lin, at(g.g)).x, curvesA.sample(lin, at(g.b)).x);
    g = float3(curvesA.sample(lin, at(g.r)).y, curvesA.sample(lin, at(g.g)).z, curvesA.sample(lin, at(g.b)).w);
    float3 hsv = rgb2hsv(g);
    float4 cb = curvesB.sample(lin, at(hsv.x));
    float lsat = curvesB.sample(lin, at(luma(g))).z;
    hsv.x = fract(hsv.x + (cb.x - 0.5));
    hsv.y = saturate(hsv.y * cb.y * 2 * lsat * 2);
    g = hsv2rgb(hsv);
    if (P.lutSize > 1) {
        float n = float(P.lutSize);
        g = mix(g, lut.sample(lin, saturate(g) * ((n - 1) / n) + 0.5 / n).rgb, P.lutIntensity);
    }
    dst.write(premul(float4(toLinear(g), u.a)), gid);
}
