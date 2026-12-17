struct FXParams { int id; int pass; float time; float intensity; float p1, p2, p3, p4, p5, p6, p7; };

static float4 blurLine(Src s, float2 uv, float2 step_, int n) {
    float4 acc = 0; float wsum = 0;
    for (int i = -n; i <= n; i++) {
        float w = exp(-2.5 * float(i * i) / float(n * n));
        acc += s.sample(lin, uv + step_ * float(i)) * w; wsum += w;
    }
    return acc / wsum;
}
static float edgeAt(Src s, float2 uv, float2 px) {
    float tl = luma(toGamma(s.sample(lin, uv + float2(-1,-1)*px).rgb)), t = luma(toGamma(s.sample(lin, uv + float2(0,-1)*px).rgb));
    float tr = luma(toGamma(s.sample(lin, uv + float2(1,-1)*px).rgb)), l = luma(toGamma(s.sample(lin, uv + float2(-1,0)*px).rgb));
    float r = luma(toGamma(s.sample(lin, uv + float2(1,0)*px).rgb)), bl = luma(toGamma(s.sample(lin, uv + float2(-1,1)*px).rgb));
    float b = luma(toGamma(s.sample(lin, uv + float2(0,1)*px).rgb)), br = luma(toGamma(s.sample(lin, uv + float2(1,1)*px).rgb));
    float gx = tr + 2*r + br - tl - 2*l - bl, gy = bl + 2*b + br - tl - 2*t - tr;
    return saturate(length(float2(gx, gy)));
}

static float2 rot2(float2 p, float a) { return float2(p.x * cos(a) - p.y * sin(a), p.x * sin(a) + p.y * cos(a)); }
// One particle per grid cell, drifting with time. xy: offset from the particle in cell units, z: per-particle random.
static float3 particle(float2 p, float cells, float2 drift, float layer) {
    float2 q = p * cells - drift;
    float2 id = floor(q), f = fract(q);
    float2 at = 0.25 + 0.5 * float2(hash21(id + layer * 13 + 1), hash21(id + layer * 29 + 57));
    return float3(f - at, hash21(id + layer * 7 + 113));
}

static float vnoise(float2 p) {
    float2 i = floor(p), f = fract(p); f = f * f * (3 - 2 * f);
    return mix(mix(hash21(i + 500), hash21(i + float2(501, 500)), f.x), mix(hash21(i + float2(500, 501)), hash21(i + 501), f.x), f.y);
}

kernel void effect(Src src [[texture(0)]], Dst dst [[texture(1)]], constant FXParams& P [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float2 size = float2(dst.get_width(), dst.get_height());
    float2 uv = (float2(gid) + 0.5) / size, px = 1 / size;
    float unit = size.y / 1080.0;            // keep looks resolution-independent
    float k = P.intensity, t = P.time;
    float4 orig = src.sample(lin, uv);
    float4 u = unpremul(orig);
    float3 g = toGamma(u.rgb);
    float4 out = orig;
    bool color = false;                       // true: result is in g / u.a
    float2 c = uv - 0.5;
    switch (P.id) {
    case 0: g += k * 0.5; color = true; break;
    case 1: g = (g - 0.5) * (1 + k) + 0.5; color = true; break;
    case 2: g = mix(float3(luma(g)), g, 1 + k); color = true; break;
    case 3: g = toGamma(u.rgb * exp2(k * 2)); color = true; break;
    case 4: g = pow(max(g, 0.0), float3(exp2(-k))); color = true; break;
    case 5: g += k * 0.4 * smoothstep(0.45, 1.0, luma(g)); color = true; break;
    case 6: g += k * 0.4 * (1 - smoothstep(0.0, 0.55, luma(g))); color = true; break;
    case 7: g *= float3(1 + 0.2*k, 1, 1 - 0.2*k); color = true; break;
    case 8: g *= float3(1 + 0.1*k, 1 - 0.15*k, 1 + 0.1*k); color = true; break;
    case 9: { float sat = max3(g.r, g.g, g.b) - min3(g.r, g.g, g.b); g = mix(float3(luma(g)), g, 1 + k * (1 - sat)); color = true; break; }
    case 10: g = mix(g, g * 0.65 + 0.25, k); color = true; break;
    case 20: { int n = max(1, min(48, int(k * 40 * unit))); float2 d = P.pass == 0 ? float2(px.x, 0) : float2(0, px.y);
               out = k <= 0 ? orig : blurLine(src, uv, d, n); break; }
    case 21: out = blurLine(src, uv, float2(px.x * k * 3 * unit, 0), 16); break;
    case 22: { float a = P.p1 * 6.2831853; out = blurLine(src, uv, float2(cos(a), sin(a)) * px * k * 3 * unit, 16); break; }
    case 23: { float4 acc = 0; for (int i = 0; i < 24; i++) { float a = (float(i)/23 - 0.5) * k * 0.25;
               float2 q = c * float2(size.x/size.y, 1); q = float2(q.x*cos(a) - q.y*sin(a), q.x*sin(a) + q.y*cos(a));
               acc += src.sample(lin, q * float2(size.y/size.x, 1) + 0.5); } out = acc / 24; break; }
    case 24: { float4 acc = 0; for (int i = 0; i < 24; i++) acc += src.sample(lin, c * (1 - k * 0.25 * float(i)/23) + 0.5); out = acc / 24; break; }
    case 25: { float m = smoothstep(P.p1, P.p1 + 0.3, length(c)); float4 acc = 0; float r = k * 18 * unit;
               for (int i = 0; i < 32; i++) { float a = float(i) * 2.39996, d = sqrt(float(i)/32) * r; acc += src.sample(lin, uv + float2(cos(a), sin(a)) * d * px); }
               out = mix(orig, acc / 32, m); break; }
    case 40: g += (hash21(float2(gid) / max(unit, 0.5) + floor(t * 24) * 131) - 0.5) * k * 0.35; color = true; break;
    case 41: g *= 1 - k * smoothstep(0.3, 0.75, length(c)); color = true; break;
    case 42: case 43: case 49: {
        float thr = P.id == 42 ? P.p1 : (P.id == 43 ? 0.25 : 0.75);
        float3 acc = 0;
        for (int i = 0; i < 48; i++) { float a = float(i) * 2.39996, d = sqrt(float(i)/48) * 30 * unit;
            float3 s_ = src.sample(lin, uv + float2(cos(a), sin(a)) * d * px).rgb;
            acc += s_ * smoothstep(thr * thr, thr * thr + 0.2, luma(s_)); }
        acc /= 48;
        float3 add = P.id == 49 ? acc * float3(1.6, 0.35, 0.15) : acc;
        out = float4(orig.rgb + add * k * 2.5 * orig.a, orig.a); break; }
    case 44: { float2 o = c * k * 0.025; out = float4(src.sample(lin, uv + o).r, orig.g, src.sample(lin, uv - o).b, orig.a); break; }
    case 45: { float2 q = c * (1 + k * dot(c, c) * 1.2) + 0.5; out = any(q < 0) || any(q > 1) ? float4(0) : src.sample(lin, q); break; }
    case 46: { float2 pos = float2(0.15 + 0.25 * sin(t * 0.7), 0.3 + 0.2 * cos(t * 0.5));
               float l = exp(-3.0 * length(uv - pos)); out = float4(orig.rgb + float3(1, 0.42, 0.1) * l * k * orig.a, orig.a); break; }
    case 47: { float f = floor(t * 12); float line_ = 0;
               for (int i = 0; i < 3; i++) { float x = hash21(float2(f, float(i) * 17 + 3)); line_ += (1 - smoothstep(0.0, 1.5 * px.x * max(unit, 1.0), abs(uv.x - x))) * hash21(float2(f + 9, float(i))); }
               g = mix(g, float3(0.92), saturate(line_ * k)); color = true; break; }
    case 48: { float h = (size.x / P.p1) / size.y; if (abs(c.y) > h * 0.5) out = mix(orig, float4(0,0,0,1), k); break; }
    case 60: { float f = floor(t * 10); float band = floor(uv.y * 24);
               float on = step(1 - k * 0.6, hash21(float2(band, f)));
               float2 q = uv + float2((hash21(float2(f, band + 7)) - 0.5) * 0.2 * k * on, 0);
               out = float4(src.sample(lin, q + float2(0.01*k*on, 0)).r, src.sample(lin, q).g, src.sample(lin, q - float2(0.01*k*on, 0)).b, src.sample(lin, q).a); break; }
    case 61: { float2 o = float2(k * 0.03, 0); out = float4(src.sample(lin, uv + o).r, orig.g, src.sample(lin, uv - o).b, orig.a); break; }
    case 62: { float2 q = uv + float2(sin(uv.y * 180 + t * 9) * 0.0025 * k, 0);
               float4 s_ = unpremul(float4(src.sample(lin, q + float2(0.006*k, 0)).r, src.sample(lin, q).g, src.sample(lin, q - float2(0.006*k, 0)).b, orig.a));
               g = toGamma(s_.rgb) * (1 - 0.18 * k * step(0.5, fract(float(gid.y) / (3 * max(unit, 0.34)))));
               g += (hash21(float2(gid) + floor(t * 30) * 7) - 0.5) * 0.15 * k; color = true; break; }
    case 63: { float b = max(1.0, k * 80 * unit); float2 q = (floor(float2(gid) / b) + 0.5) * b * px; out = src.sample(lin, q); break; }
    case 64: { float b = max(2.0, k * 90 * unit); float2 cell = float2(gid) / b; float2 base = floor(cell); float best = 9; float2 bp = cell;
               for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) { float2 n = base + float2(x, y);
                   float2 s_ = n + float2(hash21(n), hash21(n + 31)); float d = distance(cell, s_); if (d < best) { best = d; bp = s_; } }
               out = src.sample(lin, bp * b * px); break; }
    case 65: { float n = mix(24.0, 3.0, k); g = floor(g * n + 0.5) / n; color = true; break; }
    case 66: g = mix(g, 1 - g, k); color = true; break;
    case 67: { float3 a = hsv2rgb(float3(P.p1, 0.85, 0.3)), b = hsv2rgb(float3(P.p2, 0.55, 1)); g = mix(g, mix(a, b, luma(g)), k); color = true; break; }
    case 68: { float e = edgeAt(src, uv, px * max(unit, 1.0)); g = mix(g, float3(1 - e), k); color = true; break; }
    case 69: { float e = edgeAt(src, uv, px * max(unit, 1.0)); g = mix(g, float3(e), k); color = true; break; }
    case 70: { float e = edgeAt(src, uv, px * 2 * max(unit, 1.0)); g = mix(g, hsv2rgb(float3(P.p1, 0.9, 1)) * e * 1.6, k); color = true; break; }
    case 71: { float2 q = c * float2(size.x/size.y, 1); float r = length(q), a = atan2(q.y, q.x), seg = 6.2831853 / floor(P.p1);
               a = abs(fmod(a + 62.83185, seg) - seg * 0.5);
               float2 s_ = float2(cos(a), sin(a)) * r * float2(size.y/size.x, 1) + 0.5; out = mix(orig, src.sample(lin, s_), k); break; }
    case 72: out = mix(orig, src.sample(lin, float2(min(uv.x, 1 - uv.x), uv.y)), k); break;
    case 73: { float2 q = c * mix(1.0, 0.55 + 1.4 * dot(c, c), k) + 0.5; out = src.sample(lin, q); break; }
    case 74: out = src.sample(lin, uv + float2(sin(uv.y * 25 + t * 3), cos(uv.x * 25 + t * 3)) * 0.02 * k); break;
    case 80: case 82: { float rad = P.id == 82 ? P.p1 * unit : 1; float4 avg = 0;
               for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) avg += src.sample(lin, uv + float2(x, y) * px * rad);
               avg /= 9; out = float4(max(orig.rgb + (orig.rgb - avg.rgb) * k * 2.5, 0.0), orig.a); break; }
    case 81: { float4 acc = 0; float wsum = 0;
               for (int y = -2; y <= 2; y++) for (int x = -2; x <= 2; x++) { float4 s_ = src.sample(lin, uv + float2(x, y) * px);
                   float3 d = toGamma(unpremul(s_).rgb) - g; float w = exp(-float(x*x + y*y) / 6 - dot(d, d) / (0.002 + k * 0.03)); acc += s_ * w; wsum += w; }
               out = acc / wsum; break; }
    case 83: { float3 hsv = rgb2hsv(g); float dh = abs(hsv.x - P.p1); dh = min(dh, 1 - dh);
               float dist = dh * 2.5 + (1 - smoothstep(0.08, 0.3, hsv.y)) * 0.6 + (1 - smoothstep(0.03, 0.15, hsv.z)) * 0.6;
               float a = smoothstep(P.p2, P.p2 + P.p3 + 0.001, dist);
               if (P.p6 > 0.5) a = 1 - a;
               float spill = (1 - smoothstep(0.04, 0.22, dh)) * P.p4 * k;
               float3 cg = mix(g, float3(luma(g)), spill * hsv.y);
               float keep = mix(1.0, a, k);
               float shadow = P.p5 * (1 - keep) * (1 - hsv.z);
               cg = mix(cg, float3(0), shadow > 0 ? saturate(shadow / max(keep + shadow, 1e-4)) : 0);
               float al = u.a * saturate(keep + shadow);
               if (P.p7 > 0.5) out = float4(float3(keep) * u.a, u.a); else out = premul(float4(toLinear(cg), al));
               break; }
    case 84: { float a = smoothstep(P.p1, P.p1 + P.p2 + 0.001, luma(g)); if (P.p6 > 0.5) a = 1 - a; out = orig * mix(1.0, a, k); break; }
    case 85: { float3 hsv = rgb2hsv(g); float dh = abs(hsv.x - P.p1); dh = min(dh, 1 - dh);
               float m = (1 - smoothstep(P.p3, P.p3 * 1.6, dh)) * smoothstep(0.05, 0.2, hsv.y) * k;
               g = mix(g, hsv2rgb(float3(fract(hsv.x + P.p2 - P.p1), hsv.y, hsv.z)), m); color = true; break; }
    case 86: { float3 hsv = rgb2hsv(g); float dh = abs(hsv.x - P.p1); dh = min(dh, 1 - dh);
               float m = 1 - smoothstep(P.p3, P.p3 * 1.6, dh);
               g = mix(g, mix(float3(luma(g)), g, 1 + k), m); color = true; break; }
    case 100: { float f = t * 18; float2 i = float2(floor(f), 3);
               float2 a = float2(hash21(i), hash21(i + 41)), b = float2(hash21(i + float2(1, 0)), hash21(i + float2(42, 0)));
               float2 o = (mix(a, b, smoothstep(0.0, 1.0, fract(f))) - 0.5) * 0.07 * k;
               out = src.sample(lin, c * (1 - 0.07 * k) + 0.5 + o); break; }
    case 101: { float z = 1 + k * 0.28 * exp(-4.5 * fract(t * 1.6)); out = src.sample(lin, c / z + 0.5); break; }
    case 102: { float f = k * exp(-5 * fract(t * 1.25)); out = float4(mix(orig.rgb, float3(orig.a), f), orig.a); break; }
    case 103: { float on = step(0.5, fract(t * 4)); out = float4(orig.rgb * (1 - k * 0.85 * on), orig.a); break; }
    case 104: { float asp = size.x / size.y; float2 q = rot2(c * float2(asp, 1), sin(t * 2.2) * k * 0.9) / (1 + k * 0.6);
               out = src.sample(lin, q / float2(asp, 1) + 0.5); break; }
    case 105: { float open = 0.56 * abs(cos(t * 1.45)); float lid = smoothstep(open, open + 0.06, abs(c.y) * (1 + 0.6 * c.x * c.x));
               out = mix(orig, float4(0, 0, 0, orig.a), lid * k); break; }
    case 106: { float asp = size.x / size.y; float2 q = rot2((uv - float2(0.5, -0.2)) * float2(asp, 1), sin(t * 2.6) * 0.13 * k) / (1 + 0.22 * k);
               out = src.sample(lin, q / float2(asp, 1) + float2(0.5, -0.2 + 0.1 * k)); break; }
    case 107: { float2 q = float2(fract(uv.x * 2) * 0.5 + 0.25, uv.y); out = mix(orig, src.sample(lin, q), k); break; }
    case 108: out = mix(orig, src.sample(lin, fract(uv * 2)), k); break;
    case 109: out = mix(orig, src.sample(lin, fract(uv * 3)), k); break;
    case 110: { float2 p = uv * float2(size.x / size.y, 1); float s_ = 0;
               for (int i = 0; i < 3; i++) { float n = 7 + 6 * float(i); float3 q = particle(p + float2(sin(t * 0.6 + i) * 0.03, 0), n, float2(0, t * (1.6 + 0.5 * i)), float(i));
                   float r = 0.07 + 0.09 * q.z; s_ += (1 - smoothstep(r * 0.3, r, length(q.xy))) * (1 - 0.25 * i); }
               out = float4(mix(orig.rgb, float3(orig.a), saturate(s_ * k)), orig.a); break; }
    case 111: { float2 p = uv * float2(size.x / size.y, 1); p.x += p.y * 0.18; float s_ = 0;
               for (int i = 0; i < 2; i++) { float n = 26 + 16 * float(i); float2 q = float2(p.x * n, p.y * n * 0.12 - t * (5 + 2 * i));
                   float2 id = floor(q), f = fract(q); float x = 0.2 + 0.6 * hash21(id + i * 19);
                   s_ += (1 - smoothstep(0.03, 0.11, abs(f.x - x))) * sin(f.y * 3.14159) * step(0.35, hash21(id + 71)); }
               float3 base = orig.rgb * (1 - 0.25 * k);
               out = float4(mix(base, float3(0.55, 0.65, 0.8) * orig.a, saturate(s_ * k * 0.8)), orig.a); break; }
    case 112: { float2 p = uv * float2(size.x / size.y, 1); float s_ = 0;
               for (int i = 0; i < 2; i++) { float3 q = particle(p, 5 + 4 * float(i), float2(0), float(i));
                   float tw = pow(0.5 + 0.5 * sin(t * (2.5 + 3 * q.z) + q.z * 40), 3.0);
                   float2 d = abs(q.xy); float star = exp(-38 * d.x * d.y - 7 * length(q.xy));
                   s_ += star * tw * (1 - smoothstep(0.18, 0.25, max(d.x, d.y))); }
               out = float4(orig.rgb + float3(1, 0.9, 0.55) * s_ * k * 2.2 * orig.a, orig.a); break; }
    case 113: { float2 p = uv * float2(size.x / size.y, 1); float3 col = orig.rgb;
               for (int i = 0; i < 2; i++) { float3 q = particle(p, 9 + 5 * float(i), float2(0, t * (1.5 + 0.6 * i)), float(i));
                   float2 r = rot2(q.xy, t * (2 + 4 * q.z) + q.z * 6);
                   float m = step(abs(r.x), 0.17) * step(abs(r.y), 0.09 * (0.35 + abs(sin(t * 3 + q.z * 9))));
                   col = mix(col, toLinear(hsv2rgb(float3(q.z, 0.85, 1))) * orig.a, m * k); }
               out = float4(col, orig.a); break; }
    case 114: { float2 p = uv * float2(size.x / size.y, 1); float s_ = 0;
               for (int i = 0; i < 2; i++) { float3 q = particle(p + float2(sin(t + p.y * 4) * 0.02, 0), 4.5 + 3 * float(i), float2(0, -t * (0.55 + 0.3 * i)), float(i));
                   float r = 0.12 + 0.11 * q.z, d = length(q.xy);
                   float ring = smoothstep(r * 0.7, r, d) * (1 - smoothstep(r, r + 0.025, d));
                   s_ += ring + 0.12 * (1 - smoothstep(r * 0.9, r, d)) + (1 - smoothstep(0.0, r * 0.25, length(q.xy + r * 0.4))); }
               out = float4(orig.rgb + float3(0.75, 0.9, 1) * s_ * k * 0.8 * orig.a, orig.a); break; }
    case 115: { float2 p = uv * float2(size.x / size.y, 1); float3 col = orig.rgb;
               for (int i = 0; i < 2; i++) { float3 q = particle(p, 5 + 3 * float(i), float2(0, -t * (0.7 + 0.35 * i)), float(i));
                   float2 h = float2(q.x, -q.y) / (0.17 + 0.07 * q.z); h.y += 0.25;
                   float a = h.x * h.x + h.y * h.y - 1; float m = 1 - smoothstep(-0.08, 0.08, a * a * a - h.x * h.x * h.y * h.y * h.y);
                   m *= step(max(abs(h.x), abs(h.y)), 1.5);
                   col = mix(col, toLinear(hsv2rgb(float3(0.93 + 0.07 * q.z, 0.8, 1))) * orig.a, m * k); }
               out = float4(col, orig.a); break; }
    case 116: { float asp = size.x / size.y; float2 sun = float2(0.5 + 0.36 * sin(t * 0.8), 0.22);
               float2 d = (uv - sun) * float2(asp, 1); float r = length(d);
               float3 add = float3(1, 0.75, 0.4) * (0.9 * exp(-7 * r) + 0.55 * exp(-70 * abs(d.y)) * exp(-1.6 * abs(d.x)));
               for (int i = 1; i <= 3; i++) { float2 g_ = mix(sun, 1 - sun, 0.38 * float(i));
                   add += hsv2rgb(float3(0.12 + 0.18 * i, 0.6, 0.28)) * (1 - smoothstep(0.03 + 0.02 * i, 0.06 + 0.03 * i, length((uv - g_) * float2(asp, 1)))); }
               out = float4(orig.rgb + add * k * orig.a, orig.a); break; }
    case 117: { float3 r = hsv2rgb(float3(fract(uv.x * 0.7 + uv.y * 0.35 - t * 0.22), 0.85, 1));
               g = mix(g, 1 - (1 - g) * (1 - r), k); color = true; break; }
    case 118: { float asp = size.x / size.y; float3 add = 0;
               for (int i = 0; i < 5; i++) { float fi = float(i);
                   float2 pos = float2(0.5 + 0.42 * sin(t * (0.9 + 0.23 * fi) + fi * 2.1), 0.5 + 0.38 * cos(t * (1.1 + 0.17 * fi) + fi * 1.3));
                   add += hsv2rgb(float3(fract(fi * 0.21 + t * 0.08), 0.9, 1)) * exp(-7 * length((uv - pos) * float2(asp, 1))); }
               out = float4(orig.rgb * (1 - 0.35 * k) + add * k * 0.75 * orig.a, orig.a); break; }
    case 119: { float l = saturate(luma(g)); float3 heat = hsv2rgb(float3(0.72 * (1 - l), 1, 0.25 + 0.75 * smoothstep(0.0, 0.45, l)));
               g = mix(g, heat, k); color = true; break; }
    case 120: { float l = luma(g); float3 nv = float3(0.08, 1, 0.18) * (l * 1.35 + 0.06);
               nv += (hash21(float2(gid) + floor(t * 30) * 11) - 0.5) * 0.22;
               nv *= 1 - smoothstep(0.38, 0.72, length(c));
               g = mix(g, nv, k); color = true; break; }
    case 121: { float2 q = c * (1 + dot(c, c) * 0.32 * k) + 0.5;
               if (any(q < 0) || any(q > 1)) { out = float4(0, 0, 0, orig.a); break; }
               float4 s_ = unpremul(src.sample(lin, q)); g = toGamma(s_.rgb);
               g = mix(g, float3(luma(g)) * float3(0.95, 1, 0.92), 0.45 * k);
               g *= 1 - 0.3 * k * (0.5 + 0.5 * sin(q.y * 620));
               g += 0.12 * k * exp(-60 * abs(fract(q.y - t * 0.3) - 0.5));
               color = true; break; }
    case 122: { float3 hsv = rgb2hsv(g); hsv.x = fract(hsv.x + t * 0.35); hsv.y = max(hsv.y, 0.25);
               g = mix(g, hsv2rgb(hsv), k); color = true; break; }
    case 123: { float cell = max(4.0, 14 * unit); float2 p = rot2(float2(gid), 0.4) / cell;
               float r = sqrt(1 - saturate(luma(g))) * 0.68;
               float dot_ = 1 - smoothstep(r - 0.12, r + 0.12, length(fract(p) - 0.5));
               float3 ink = mix(min(g * 1.35 + 0.12, 1.0), g * 0.28, dot_);
               g = mix(g, ink, k); color = true; break; }
    case 124: { float2 o = float2(cos(t * 1.3), sin(t * 1.3)) * 0.06 * k;
               float4 a = src.sample(lin, uv + o), b = src.sample(lin, uv - o);
               out = float4(mix(orig.rgb, float3(a.r, orig.g, b.b), 0.9) + (a.rgb + b.rgb) * 0.12 * k, orig.a); break; }
    case 125: { float4 acc = orig; float wsum = 1;
               for (int i = 1; i <= 4; i++) { float w = k * pow(0.68, float(i));
                   acc += src.sample(lin, c / (1 + 0.075 * i * (1 + 0.3 * sin(t * 2))) + 0.5) * w; wsum += w; }
               out = acc / wsum; break; }
    case 140: { float2 p = uv * 4.5; float2 n = float2(vnoise(p + t * 0.5), vnoise(p + 17 - t * 0.4)) - 0.5;
               out = src.sample(lin, uv + n * 0.16 * k); break; }
    case 141: { float asp = size.x / size.y; float4 acc = orig; float2 q = c * float2(asp, 1);
               for (int i = 1; i <= 10; i++) { q = rot2(q, 0.035 * sin(t * 0.9)) / 1.055;
                   float4 s_ = src.sample(lin, q / float2(asp, 1) + 0.5);
                   float3 tint = toLinear(hsv2rgb(float3(fract(0.07 * i + t * 0.1), 0.65, 1)));
                   acc.rgb = max(acc.rgb, s_.rgb * tint * pow(0.84, float(i)) * k * 1.5); }
               out = acc; break; }
    case 142: { float rows = 72; float best = 0; float3 col = 0;
               for (int i = -7; i <= 7; i++) { float r = (floor(uv.y * rows) + float(i) + 0.5) / rows;
                   float3 s_ = toGamma(unpremul(src.sample(lin, float2(uv.x, r))).rgb);
                   float y = r - (luma(s_) - 0.35) * 0.085;
                   float m = 1 - smoothstep(0.6 * px.y, 2.2 * px.y, abs(uv.y - y));
                   if (m > best) { best = m; col = s_ * 1.35 + 0.08; } }
               g = mix(g, col * best, k); color = true; break; }
    case 143: { float cell = max(3.0, 9 * unit); float2 mid = (floor(float2(gid) / cell) + 0.5) * cell;
               float3 s_ = toGamma(unpremul(src.sample(lin, mid * px)).rgb);
               float r = cell * (0.12 + 0.42 * sqrt(luma(s_))) * (0.9 + 0.1 * sin(t * 3 + mid.x));
               float m = 1 - smoothstep(r - 0.8, r + 0.8, distance(float2(gid), mid));
               g = mix(g, (s_ * 1.4 + 0.06) * m, k); color = true; break; }
    case 144: { float cell = max(4.0, 16 * unit); float2 f = fract(float2(gid) / cell) - 0.5;
               float3 s_ = toGamma(unpremul(src.sample(lin, (floor(float2(gid) / cell) + 0.5) * cell * px)).rgb);
               float m = 1 - smoothstep(0.30, 0.44, max(abs(f.x), abs(f.y)));
               g = mix(g, s_ * 1.25 * (0.08 + 0.92 * m), k); color = true; break; }
    case 145: { float cell = max(6.0, 15 * unit); float2 f = fract(float2(gid) / cell);
               float3 s_ = toGamma(unpremul(src.sample(lin, (floor(float2(gid) / cell) + 0.5) * cell * px)).rgb);
               // 5x5 bitmaps, darkest to brightest: . : - + o & 8 @
               int glyphs[8] = {4096, 131200, 14336, 145536, 15255086, 13195790, 15252014, 13199452};
               int bits = glyphs[min(7, int(luma(s_) * 8.5))];
               int2 b = int2(floor(f * float2(6, 6))) ;
               float on = (b.x < 5 && b.y < 5) ? float((bits >> (b.x + 5 * b.y)) & 1) : 0.0;
               g = mix(g, (s_ * 1.5 + 0.12) * on, k); color = true; break; }
    case 146: { float l = luma(g) * 9 + t * 0.6; float d = abs(fract(l) - 0.5);
               float m = smoothstep(0.36, 0.48, d);
               float3 ink = hsv2rgb(float3(fract(floor(l) * 0.09 + 0.5), 0.75, 1));
               g = mix(g, g * 0.2 + ink * m, k); color = true; break; }
    case 147: { float band = floor(uv.x * 90);
               float o = sin(band * 0.13 + t * 2.1) * 0.11 + sin(band * 0.047 - t * 1.3) * 0.08;
               out = src.sample(lin, float2(uv.x, uv.y + o * k)); break; }
    case 148: { float cut = mix(1.0, 0.35, k) + 0.04 * sin(t * 1.7); float y = min(uv.y, cut);
               out = src.sample(lin, float2(uv.x, y)); break; }
    case 149: { float2 p = uv * 3; float2 w = float2(vnoise(p + t * 0.3), vnoise(p + 9 + t * 0.25));
               float2 q = uv + (float2(vnoise(p + 2.5 * w + 3), vnoise(p + 2.5 * w + 29)) - 0.5) * 0.28 * k;
               out = src.sample(lin, q); break; }
    case 150: { float asp = size.x / size.y; float2 d = c * float2(asp, 1); float r = length(d);
               float wv = sin(r * 38 - t * 6) * 0.022 * k * exp(-1.6 * r);
               float2 q = uv + (r > 1e-4 ? d / r : float2(0)) * wv / float2(asp, 1);
               float4 s_ = src.sample(lin, q); out = float4(s_.rgb * (1 + wv * 14), s_.a); break; }
    case 151: { float asp = size.x / size.y; float2 d = c * float2(asp, 1); float r = max(length(d), 1e-3), a = atan2(d.y, d.x);
               float2 q = float2(abs(fract(a / 6.2831853 * 2 + 0.25) * 2 - 1), abs(fract(0.28 / r + t * 0.3) * 2 - 1));
               float4 s_ = src.sample(lin, q); s_.rgb *= smoothstep(0.02, 0.35, r);
               out = mix(orig, s_, k); break; }
    case 152: { float2 q = c; float grow = pow(2.0, fract(t * 0.4)); q /= grow;
               for (int i = 0; i < 6; i++) { if (max(abs(q.x), abs(q.y)) < 0.25) q *= 2; }
               out = mix(orig, src.sample(lin, q + 0.5), k); break; }
    case 153: { float v = sin(uv.x * 9 + t) + sin(uv.y * 7 - t * 1.3) + sin((uv.x + uv.y) * 6 + t * 0.7) + sin(length(c) * 16 - t * 2);
               float3 pl = hsv2rgb(float3(fract(v * 0.14 + t * 0.05), 0.85, 1));
               g = mix(g, pl * (0.25 + 0.95 * luma(g)), k); color = true; break; }
    case 154: { float2 q = uv + float2(step(0.93, hash21(float2(floor(uv.y * 40), floor(t * 9)))) * 0.025, 0);
               float3 s_ = toGamma(unpremul(src.sample(lin, q)).rgb);
               float e = edgeAt(src, q, px * 1.5 * max(unit, 1.0));
               float3 h = float3(0.1, 0.85, 1) * (luma(s_) * 1.1 + e * 1.3);
               h *= 0.72 + 0.28 * sin(uv.y * 520 - t * 7);
               h += float3(0.3, 0.9, 1) * 0.35 * exp(-45 * abs(fract(uv.y * 0.7 - t * 0.28) - 0.5));
               g = mix(g, h, k); color = true; break; }
    case 155: { float cell = max(8.0, 42 * unit); float2 p = float2(gid) / cell;
               p.y += luma(g) * 0.9;
               float2 f = abs(fract(p) - 0.5);
               float grid = smoothstep(0.43, 0.49, max(f.x, f.y));
               float e = edgeAt(src, uv, px * 1.5 * max(unit, 1.0));
               g = mix(g, hsv2rgb(float3(P.p1, 0.9, 1)) * (grid * (0.25 + luma(g)) + e * 1.5), k); color = true; break; }
    case 156: { float cell = max(1.0, 3 * unit); uint2 b = uint2(float2(gid) / cell) % 4;
               float m[16] = {0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5};
               float on = step((m[b.x + 4 * b.y] + 0.5) / 16, luma(g));
               g = mix(g, mix(float3(0.06, 0.07, 0.12), float3(0.93, 0.95, 0.82), on), k); color = true; break; }
    case 157: { float f = floor(t * 3); float2 blk = floor(uv * float2(16, 10));
               float on = step(1 - 0.55 * k, hash21(blk + f * 37));
               float2 o = (float2(hash21(blk + f + 5), hash21(blk + f + 91)) - 0.5) * 0.22 * k * on;
               float4 a = src.sample(lin, uv + o);
               out = float4(mix(a.r, src.sample(lin, uv + o * 1.35).r, on), a.g, mix(a.b, src.sample(lin, uv + o * 0.65).b, on), a.a); break; }
    case 158: { float asp = size.x / size.y; float2 d = c * float2(asp, 1);
               float a = k * 5.5 * pow(saturate(1 - length(d) / 0.75), 2.0) * (0.75 + 0.25 * sin(t * 1.5));
               out = src.sample(lin, rot2(d, a) / float2(asp, 1) + 0.5); break; }
    case 159: { float2 grid = float2(14 * size.x / size.y, 14); float2 f = fract(uv * grid) - 0.5;
               float2 q = uv + f * dot(f, f) * 0.22 * k + 0.006 * k * sin(t + floor(uv * grid));
               float4 s_ = src.sample(lin, q);
               float rim = smoothstep(0.42, 0.5, max(abs(f.x), abs(f.y)));
               out = float4(s_.rgb + rim * 0.12 * k * s_.a, s_.a); break; }
    case 160: { float cell = max(2.0, 5 * unit); float prog = k * (0.5 - 0.5 * cos(t * 1.5));
               float2 here = floor(float2(gid) / cell); float2 cells = size / cell;
               float2 home = here / cells; float n0 = vnoise(home * 5) * 0.55 + home.x * 0.45;
               float gone = smoothstep(n0, n0 + 0.08, prog * 1.6);
               float4 res = orig * (1 - gone);
               // Look back along the wind for a particle that has drifted onto this cell.
               for (int i = 1; i <= 28; i++) {
                   float2 from = here + float2(-float(i), floor(float(i) * 0.45));
                   float2 fu = from / cells; if (any(fu < 0) || any(fu > 1)) continue;
                   float fn = vnoise(fu * 5) * 0.55 + fu.x * 0.45;
                   float age = prog * 1.6 - fn; float r = hash21(from);
                   float travel = floor(age * (25 + 75 * r));
                   if (age > 0 && travel == float(i) && r > 0.35) {
                       float4 s_ = src.sample(lin, (from + 0.5) * cell * px);
                       res = max(res, s_ * 1.25 * (1 - smoothstep(0.1, 0.75, age))); } }
               res.a = orig.a; out = res; break; }
    case 161: { float asp = size.x / size.y; float2 p = c * float2(asp, 1); float f = 0;
               for (int i = 0; i < 6; i++) { float fi = float(i);
                   float2 b = float2(0.62 * sin(t * (0.5 + 0.13 * fi) + fi * 2.4), 0.34 * cos(t * (0.62 + 0.11 * fi) + fi * 1.7));
                   f += (0.028 + 0.009 * fi) / max(dot(p - b, p - b), 1e-4); }
               float inside = smoothstep(0.85, 1.05, f); float rim = inside * (1 - smoothstep(1.05, 1.9, f));
               float2 q = uv - c * 0.18 * inside * saturate(f - 0.85);
               float3 s_ = toGamma(unpremul(src.sample(lin, q)).rgb);
               float3 outside = float3(luma(g)) * 0.3;
               float3 v = mix(outside, s_ * 1.1, inside) + hsv2rgb(float3(fract(0.55 + f * 0.12 + t * 0.05), 0.75, 1)) * rim * 0.75;
               g = mix(g, v, k); color = true; break; }
    case 162: { float f = floor(t * 12); float row = floor(uv.y * (8 + 30 * hash21(float2(f, 2))));
               float on = step(1 - k * 0.7, hash21(float2(row, f)));
               float2 q = uv + float2((hash21(float2(f, row + 7)) - 0.5) * 0.45 * k * on, 0);
               float o = 0.035 * k * (0.4 + on);
               float4 s_ = float4(src.sample(lin, q + float2(o, 0)).r, src.sample(lin, q).g, src.sample(lin, q - float2(o, 0.006 * k)).b, orig.a);
               if (hash21(float2(row + 31, f)) > 1 - 0.14 * k) s_.rgb = 1 - s_.rgb;
               s_.rgb += (hash21(float2(gid) + f * 17) - 0.5) * 0.12 * k;
               out = float4(max(s_.rgb, 0.0), orig.a); break; }
    case 163: { float wave = 0.5 + 0.5 * sin(t * 1.4 + vnoise(uv * 3) * 5);
               float cell = max(2.0, mix(3.0, 46.0, wave * k) * unit);
               float2 mid = (floor(float2(gid) / cell) + 0.5) * cell * px;
               float2 flow = float2(vnoise(mid * 4 + t * 0.4), vnoise(mid * 4 + 33 - t * 0.3)) - 0.5;
               float3 s_ = toGamma(unpremul(src.sample(lin, mid + flow * 0.13 * k)).rgb);
               float3 data = mix(s_, hsv2rgb(float3(fract(0.5 + luma(s_) * 0.4), 0.8, luma(s_) * 1.3 + 0.1)), 0.45 * wave);
               g = mix(g, data, k); color = true; break; }
    case 164: { float cell = max(3.0, 12 * unit); float2 id = floor(float2(gid) / cell);
               float amt = k * (0.55 + 0.45 * sin(t * 1.6));
               float r = hash21(id);
               float2 o = (float2(hash21(id + 19), hash21(id + 73)) - 0.5) * 0.28 * amt * step(0.35, r);
               float4 s_ = src.sample(lin, uv + o);
               if (r > 1 - 0.16 * k) { float3 code = float3(0.1, 1, 0.55) * step(0.5, hash21(floor(float2(gid) / (cell / 3)) + floor(t * 8)));
                   s_.rgb = mix(s_.rgb, code * orig.a, 0.8); }
               out = s_; break; }
    case 165: { float cell = max(5.0, 17 * unit); float2 base = floor(float2(gid) / cell);
               float3 acc = 0; float wsum = 0; float cover = 0;
               for (int y = -2; y <= 2; y++) for (int x = -2; x <= 2; x++) {
                   float2 id = base + float2(x, y);
                   float2 mu = (id + float2(hash21(id), hash21(id + 41))) * cell;
                   float3 s_ = toGamma(unpremul(src.sample(lin, mu * px)).rgb);
                   float2 d = rot2(float2(gid) - mu, hash21(id + 97) * 3.14159 + 0.3 * sin(t + hash21(id) * 6));
                   float2 sig = cell * float2(0.75 + 0.7 * hash21(id + 5), 0.28 + 0.25 * hash21(id + 11));
                   float w = exp(-0.5 * dot(d / sig, d / sig));
                   acc += s_ * w; wsum += w; cover += w; }
               float3 v = acc / max(wsum, 1e-4) * smoothstep(0.02, 0.45, cover);
               g = mix(g, v, k); color = true; break; }
    case 166: { float cell = max(3.0, 8 * unit); float swing = sin(t * 1.2) * 0.09;
               float3 best = 0;
               for (int i = -6; i <= 6; i++) for (int j = -2; j <= 2; j++) {
                   float2 id = floor(float2(gid) / cell) + float2(i, j);
                   float2 mid = (id + 0.5) * cell;
                   float3 s_ = toGamma(unpremul(src.sample(lin, mid * px)).rgb);
                   float z = luma(s_);
                   float2 at = mid + float2((z - 0.4) * swing * size.x * 0.55, -(z - 0.4) * 0.05 * size.y);
                   float r = cell * (0.22 + 0.3 * z);
                   float m = 1 - smoothstep(r - 0.8, r + 0.8, distance(float2(gid), at));
                   best = max(best, (s_ * 1.3 + float3(0.02, 0.06, 0.12)) * m * (0.45 + 0.9 * z)); }
               g = mix(g, best, k); color = true; break; }
    case 167: { float a = 0.035 * k;
               float2 r_ = float2(sin(uv.y * 9 + t * 2.6), cos(uv.x * 7 + t * 2.1)) * a;
               float2 b_ = float2(sin(uv.y * 11 - t * 2.2 + 2), cos(uv.x * 9 - t * 2.9 + 1)) * a;
               out = float4(src.sample(lin, uv + r_).r, orig.g, src.sample(lin, uv + b_).b, orig.a); break; }
    case 168: { float3 acc = 0; float2 dir = float2(cos(t * 0.8), sin(t * 0.8) * 0.5) * 0.02 * k;
               for (int i = 0; i < 6; i++) { float fi = float(i);
                   float3 s_ = src.sample(lin, uv - dir * fi).rgb;
                   float3 band = hsv2rgb(float3(fi / 6.0, 0.95, 1));
                   acc += s_ * band; }
               out = float4(mix(orig.rgb, acc / 2.7, k), orig.a); break; }
    case 169: { float cell = max(6.0, 24 * unit); float2 f = fract(float2(gid) / cell);
               float3 s_ = toGamma(unpremul(src.sample(lin, (floor(float2(gid) / cell) + 0.5) * cell * px)).rgb);
               float shade = f.y < 0.22 ? 1.35 : (f.x > 0.78 ? 0.55 : 1.0);
               float edge = step(0.04, f.x) * step(0.04, f.y);
               g = mix(g, s_ * shade * (0.25 + 0.75 * edge), k); color = true; break; }
    case 170: { float2 gridN = float2(7 * size.x / size.y, 7); float2 p = uv * gridN; float2 base = floor(p);
               float d1 = 9, d2 = 9; float2 win = base;
               for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) { float2 id = base + float2(x, y);
                   float d = distance(p, id + float2(hash21(id + 3), hash21(id + 59)));
                   if (d < d1) { d2 = d1; d1 = d; win = id; } else if (d < d2) d2 = d; }
               float amt = k * (0.6 + 0.4 * sin(t * 1.7));
               float2 o = (float2(hash21(win + 7), hash21(win + 87)) - 0.5) * 0.14 * amt;
               float4 s_ = src.sample(lin, uv + o);
               float crack = 1 - smoothstep(0.015, 0.06, d2 - d1);
               out = float4(mix(s_.rgb * (0.8 + 0.45 * hash21(win + 23)), float3(0.9) * orig.a, crack * k), orig.a); break; }
    case 171: { float col = floor(float(gid.x) / max(1.0, 2 * unit));
               float len = (0.08 + 0.35 * hash21(float2(col, 9))) * k * (0.75 + 0.25 * sin(t * 1.4 + col * 0.05));
               float4 best = orig; float bl = luma(orig.rgb);
               for (int i = 1; i <= 40; i++) { float4 s_ = src.sample(lin, uv - float2(0, len * float(i) / 40));
                   float l = luma(s_.rgb) * (1 - 0.6 * float(i) / 40);
                   if (l > bl && l > 0.12) { bl = l; best = s_; } }
               out = float4(best.rgb, orig.a); break; }
    case 180: { float e = edgeAt(src, uv, px * 1.5 * max(unit, 1.0)); float l = luma(g);
               float3 x = float3(0.62, 0.82, 1) * (pow(saturate(1 - l), 1.7) * 0.75 + e * 1.25);
               x *= 1 - 0.55 * smoothstep(0.3, 0.8, length(c));
               g = mix(g, x, k); color = true; break; }
    case 181: { float3 v = g * 0.72; float2 gridN = float2(5, 3);
               float2 id = floor(uv * gridN), f = fract(uv * gridN);
               if (hash21(id + 5) > 0.42) {
                   float2 mid = 0.5 + 0.08 * float2(sin(t * 1.3 + id.x * 2), cos(t * 1.1 + id.y * 3));
                   float2 hs = 0.22 + 0.14 * float2(hash21(id + 11), hash21(id + 23));
                   float2 d = abs(f - mid) - hs; float2 w = px * gridN * 2 * max(unit, 0.6);
                   bool box = max(d.x / w.x, d.y / w.y) < 0.5 && max(d.x / w.x, d.y / w.y) > -0.5;
                   bool corner = abs(d.x) < hs.x * 0.45 || abs(d.y) < hs.y * 0.45;
                   float3 ink = hsv2rgb(float3(fract(0.28 + 0.2 * hash21(id + 31)), 0.9, 1));
                   if (box && (corner && (d.x > -hs.x * 0.45 && d.y > -hs.y * 0.45))) v = ink;
                   else if (box) v = mix(v, ink, 0.35);
                   else if (max(d.x, d.y) < 0) v = g * 1.08;
               }
               g = mix(g, v, k); color = true; break; }
    case 182: { float3 acc = 0; for (int i = 0; i < 24; i++) { float a = float(i) * 2.39996, r = sqrt(float(i) / 24) * 14 * unit;
                   acc += toGamma(unpremul(src.sample(lin, uv + float2(cos(a), sin(a)) * r * px)).rgb); }
               float z = saturate(luma(acc / 24) * 0.75 + uv.y * 0.4);
               g = mix(g, hsv2rgb(float3(0.75 * (1 - z), 0.9, 0.2 + 0.8 * z)), k); color = true; break; }
    case 183: { float cell = max(8.0, 24 * unit); float2 mid = (floor(float2(gid) / cell) + 0.5) * cell;
               float2 e = px * cell * 0.5; float2 m = mid * px;
               float2 gr = float2(luma(toGamma(src.sample(lin, m + float2(e.x, 0)).rgb)) - luma(toGamma(src.sample(lin, m - float2(e.x, 0)).rgb)),
                                  luma(toGamma(src.sample(lin, m + float2(0, e.y)).rgb)) - luma(toGamma(src.sample(lin, m - float2(0, e.y)).rgb)));
               float a = atan2(gr.x, -gr.y) + 0.25 * sin(t * 2); float len = cell * 0.48 * saturate(0.25 + length(gr) * 3);
               float2 d = rot2(float2(gid) - mid, -a);
               float on = (1 - smoothstep(0.6, 1.6, abs(d.y))) * step(abs(d.x), len);
               on = max(on, 1 - smoothstep(1.2, 2.4, length(d - float2(len, 0))));
               float3 ink = hsv2rgb(float3(fract(a / 6.2831853 + 0.5), 0.9, 1));
               g = mix(g, mix(g * 0.38, ink, on), k); color = true; break; }
    case 184: { float cell = max(6.0, 20 * unit); float2 base = floor(float2(gid) / cell); float on = 0;
               for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) { float2 id = base + float2(x, y);
                   float2 p = (id + 0.2 + 0.6 * float2(hash21(id), hash21(id + 9))) * cell;
                   if (edgeAt(src, p * px, px * 2 * max(unit, 1.0)) > 0.38) {
                       float d = distance(float2(gid), p), r = cell * (0.27 + 0.06 * sin(t * 3 + hash21(id) * 6));
                       on = max(on, 1 - smoothstep(0.7, 1.7, abs(d - r))); on = max(on, 1 - smoothstep(1.0, 2.0, d)); } }
               g = mix(g, mix(g * 0.55, float3(0.2, 1, 0.55), on), k); color = true; break; }
    case 185: { float cell = max(8.0, 30 * unit); float2 p = float2(gid) / cell; p.y += luma(g) * 0.7; p.x += p.y * 0.5;
               float2 f = fract(p); float line_ = min(min(f.x, f.y), abs(f.x - f.y));
               float wire = 1 - smoothstep(0.015, 0.065, line_);
               float sweep = 0.55 + 0.45 * exp(-9 * abs(fract(uv.y - t * 0.3) - 0.5));
               g = mix(g, g * 0.3 + float3(0.25, 0.95, 1) * wire * sweep, k); color = true; break; }
    case 186: { float l = luma(g); float cell = max(3.0, 7 * unit);
               float2 q = float2(gid); q.y += l * 38 * unit;
               float2 f = fract(q / cell) - 0.5; float dot_ = 1 - smoothstep(0.2, 0.42, length(f));
               float scan = fract(t * 0.32); float beam = exp(-55 * abs(uv.x - scan));
               float3 pc = hsv2rgb(float3(0.62 - 0.55 * l, 0.95, 1)) * dot_ * (0.35 + l);
               g = mix(g, pc + float3(0.4, 1, 0.8) * beam, k); color = true; break; }
    case 187: { float2 q = c * (1 + dot(c, c) * 0.22 * k) + 0.5;
               float3 s_ = toGamma(unpremul(src.sample(lin, q)).rgb);
               float3 v = float3(luma(s_)) * float3(0.85, 1, 0.88);
               v *= 0.86 + 0.14 * sin(uv.y * 700);
               v += (hash21(float2(gid) + floor(t * 15) * 19) - 0.5) * 0.14;
               v *= 1 - smoothstep(0.42, 0.78, length(c));
               float2 rp = (uv - float2(0.055, 0.09)) * float2(size.x / size.y, 1);
               v = mix(v, float3(1, 0.08, 0.05), (1 - smoothstep(0.022, 0.028, length(rp))) * step(0.5, fract(t)));
               float2 fr = abs(c) - 0.46;
               if ((abs(fr.x) < 0.003 && abs(c.y) > 0.36 && abs(c.y) < 0.463) || (abs(fr.y) < 0.005 && abs(c.x) > 0.4 && abs(c.x) < 0.463)) v = float3(0.95);
               g = mix(g, v, k); color = true; break; }
    case 188: { float leaf = saturate((g.g - g.b) * 2.5 + (g.g - g.r) * 1.5);
               float3 ir = float3(g.g * 1.25 + leaf * 0.6, g.r * 0.45 + luma(g) * 0.35, g.b * 0.9 + g.r * 0.25);
               g = mix(g, ir, k); color = true; break; }
    case 189: { float3 acc = 0; for (int i = 0; i < 16; i++) { float a = float(i) * 2.39996, r = sqrt(float(i) / 16) * 9 * unit;
                   acc += toGamma(unpremul(src.sample(lin, uv + float2(cos(a), sin(a)) * r * px)).rgb); }
               float3 hsv = rgb2hsv(acc / 16);
               float cls = floor(hsv.z * 4) + 4 * step(0.35, hsv.y) + 8 * floor(hsv.x * 3) * step(0.35, hsv.y);
               float3 col = hsv2rgb(float3(fract(cls * 0.381), 0.78, 0.95));
               g = mix(g, col * (0.75 + 0.25 * luma(g)), k); color = true; break; }
    case 190: { float cell = max(8.0, 26 * unit); float2 base = floor(float2(gid) / cell); float f = 0; float3 acc = 0; float wsum = 1e-4;
               for (int y = -2; y <= 2; y++) for (int x = -2; x <= 2; x++) { float2 id = base + float2(x, y);
                   float ph = hash21(id + 3) * 6.28;
                   float2 p = (id + 0.5 + 0.75 * float2(sin(t * 1.3 + ph), cos(t * 1.05 + ph * 1.7))) * cell;
                   float3 s_ = toGamma(unpremul(src.sample(lin, (id + 0.5) * cell * px)).rgb);
                   float r = cell * (0.16 + 0.34 * sqrt(luma(s_)));
                   float w = r * r / max(dot(float2(gid) - p, float2(gid) - p), 1.0);
                   f += w; acc += s_ * w * w; wsum += w * w; }
               float m = smoothstep(0.85, 1.1, f);
               g = mix(g, (acc / wsum) * 1.3 * m + float3(0.015, 0.02, 0.05), k); color = true; break; }
    case 191: { float2 q = uv; float3 acc = 0;
               for (int i = 0; i < 22; i++) { float n = vnoise(q * 4 + t * 0.15) * 12.566;
                   q += float2(cos(n), sin(n)) * 2.2 * px * max(unit, 0.6) * 2;
                   float2 sid = floor(q * size / max(3.0, 6 * unit));
                   float spark = step(0.86, hash21(sid + floor(t * 2)));
                   acc += toGamma(unpremul(src.sample(lin, q)).rgb) * spark * (1 - float(i) / 22); }
               g = mix(g, g * 0.28 + acc * 0.75, k); color = true; break; }
    case 192: { float2 p = uv * float2(size.x / size.y, 1) * 9;
               float2 w = float2(vnoise(p * 0.6 + t * 0.2), vnoise(p * 0.6 + 40 - t * 0.15)) * 3.2;
               float v = sin((vnoise(p + w) + luma(g) * 0.55) * 24);
               float cells = smoothstep(-0.15, 0.15, v);
               g = mix(g, mix(g * 0.18, g * 1.25 + float3(0.08, 0.14, 0.12), cells), k); color = true; break; }
    case 193: { float2 p = uv * float2(size.x / size.y, 1) * 3 + float2(t * 0.12, 0); float n = 0, a = 0.55;
               for (int i = 0; i < 5; i++) { n += a * vnoise(p); p = p * 2.03 + 11; a *= 0.5; }
               float m = smoothstep(0.38, 0.78, n) * k;
               g = mix(g, float3(0.93, 0.95, 1), m); color = true; break; }
    case 194: { float l = luma(g); float x = fract(l * 0.85 + t * 0.08);
               float3 ramp = 0.5 + 0.5 * cos(6.2831853 * (x + float3(0, 0.33, 0.67)));
               g = mix(g, ramp * (0.2 + 0.95 * l), k); color = true; break; }
    case 195: { float2 e = px * 1.5 * max(unit, 1.0);
               float2 s_ = float2(luma(toGamma(src.sample(lin, uv + float2(e.x, 0)).rgb)) - luma(toGamma(src.sample(lin, uv - float2(e.x, 0)).rgb)),
                                  luma(toGamma(src.sample(lin, uv + float2(0, e.y)).rgb)) - luma(toGamma(src.sample(lin, uv - float2(0, e.y)).rgb)));
               float3 n = normalize(float3(-s_ * 5, 1));
               float3 light = normalize(float3(cos(t), sin(t), 0.75));
               float d = max(dot(n, light), 0.0);
               g = mix(g, g * (0.2 + 1.15 * d) + pow(d, 18.0) * 0.35, k); color = true; break; }
    case 196: { float2 o = px * 2 * max(unit, 1.0);
               float d = luma(toGamma(src.sample(lin, uv - o).rgb)) - luma(toGamma(src.sample(lin, uv + o).rgb));
               g = mix(g, float3(0.5 + d * 2.6), k); color = true; break; }
    case 197: { float r = (1 - smoothstep(0.15, 0.75, luma(g))) * 26 * k * unit * (0.75 + 0.25 * sin(t * 1.5)); float4 acc = 0;
               for (int i = 0; i < 32; i++) { float a = float(i) * 2.39996, d = sqrt(float(i) / 32) * r; acc += src.sample(lin, uv + float2(cos(a), sin(a)) * d * px); }
               out = acc / 32; break; }
    case 198: { float asp = size.x / size.y; float2 d = c * float2(asp, 1);
               float2 q = float2(abs(fract(atan2(d.y, d.x) / 6.2831853 + t * 0.04) * 2 - 1), saturate(length(d) * 1.35));
               out = mix(orig, src.sample(lin, q), k); break; }
    case 199: { float2 gridN = float2(6, 4); float2 id = floor(uv * gridN), f = fract(uv * gridN) - 0.5;
               float a = sin(t * 1.4 + (id.x + id.y) * 0.7) * 0.7;
               float2 q = rot2(f, a) * 1.18;
               if (max(abs(q.x), abs(q.y)) > 0.5) { out = mix(orig, float4(0, 0, 0, orig.a), k); break; }
               out = mix(orig, src.sample(lin, (id + 0.5 + q) / gridN), k); break; }
    case 200: { float2 e = px * 9 * max(unit, 0.6);
               float2 s_ = float2(luma(toGamma(src.sample(lin, uv + float2(e.x, 0)).rgb)) - luma(toGamma(src.sample(lin, uv - float2(e.x, 0)).rgb)),
                                  luma(toGamma(src.sample(lin, uv + float2(0, e.y)).rgb)) - luma(toGamma(src.sample(lin, uv - float2(0, e.y)).rgb)));
               out = src.sample(lin, uv + rot2(s_, t) * 0.16 * k); break; }
    case 201: { float2 p = uv * float2(size.x / size.y, 1); float3 add = 0;
               for (int i = 0; i < 3; i++) { float fi = float(i);
                   float3 q = particle(p + 0.035 * float2(sin(t * 0.9 + fi * 2), cos(t * 0.7 + fi)), 5 + 3 * fi, float2(t * 0.08 * (fi + 1), sin(t * 0.3)), fi);
                   float pulse = 0.45 + 0.55 * sin(t * (1.5 + 2 * q.z) + q.z * 30);
                   float d = length(q.xy);
                   add += float3(1, 0.88, 0.3) * (exp(-11 * d) + 0.9 * exp(-38 * d)) * pulse * (1 - smoothstep(0.18, 0.25, max(abs(q.x), abs(q.y)))); }
               out = float4(orig.rgb * (1 - 0.3 * k) + add * k * 1.5 * orig.a, orig.a); break; }
    case 210: { float3 acc = 0;
               for (int ray = 0; ray < 4; ray++) { float a = float(ray) * 0.7853982 + 0.3927; float2 d = float2(cos(a), sin(a));
                   for (int i = -14; i <= 14; i++) { float3 s_ = src.sample(lin, uv + d * float(i) * 5 * unit * px).rgb;
                       acc += s_ * smoothstep(0.45, 0.85, luma(s_)) * exp(-abs(float(i)) * 0.2); } }
               out = float4(orig.rgb + acc * 0.09 * k * orig.a, orig.a); break; }
    case 211: { float r = smoothstep(0.12, 0.42, abs(c.y)) * 20 * k * unit; float4 acc = 0;
               for (int i = 0; i < 32; i++) { float a = float(i) * 2.39996, d = sqrt(float(i) / 32) * r; acc += src.sample(lin, uv + float2(cos(a), sin(a)) * d * px); }
               float4 b_ = acc / 32; float3 sg = toGamma(unpremul(b_).rgb);
               out = premul(float4(toLinear(mix(float3(luma(sg)), sg, 1 + 0.35 * k)), b_.a)); break; }
    case 212: { float e = edgeAt(src, uv, px * 1.5 * max(unit, 1.0));
               float l = luma(g); float band = (floor(l * 4) + 0.6) / 4;
               float3 v = g * band / max(l, 0.04) * (1 - smoothstep(0.25, 0.6, e));
               g = mix(g, v, k); color = true; break; }
    // Adobe
    case 220: { float3 acc = 0; float2 o = float2(0.5, 0.18);
               for (int i = 0; i < 40; i++) { float3 s_ = src.sample(lin, mix(uv, o, float(i) / 40 * 0.75)).rgb;
                   acc += s_ * smoothstep(0.25, 0.75, luma(s_)) * (1 - float(i) / 40); }
               out = float4(orig.rgb + acc / 12 * k * orig.a, orig.a); break; }
    case 221: { float2 q = uv * 5 + t * 0.25;
               float2 d = float2(vnoise(q) + 0.5 * vnoise(q * 2.3), vnoise(q + 19.7) + 0.5 * vnoise(q * 2.3 + 7.1)) - 0.75;
               out = src.sample(lin, uv + d * 0.07 * k); break; }
    case 222: { float e = edgeAt(src, uv, px * 1.5 * max(unit, 1.0));
               g = mix(g, 1 - saturate(e * 2.2) * (1 - g * 0.6), k); color = true; break; }
    case 223: { float cell = 11 * max(unit, 0.35); float3 v;
               for (int ch = 0; ch < 3; ch++) { float2 q = rot2(uv * size, 0.26 + float(ch) * 0.52) / cell; float r = length(fract(q) - 0.5);
                   v[ch] = 1 - smoothstep(-0.08, 0.08, sqrt(1 - g[ch]) * 0.68 - r); }
               g = mix(g, v, k); color = true; break; }
    case 224: { float f = fract(uv.y * 14); float open = 0.55 + 0.4 * sin(t * 1.5);
               float m = smoothstep(open, open + 0.06, f);
               out = float4(orig.rgb * (1 - m * k * 0.93), orig.a); break; }
    case 225: { float cell = 16 * max(unit, 0.3); float2 p_ = uv * size / cell; float2 mid = (floor(p_) + 0.5) * cell / size;
               float4 s_ = src.sample(lin, mid); float2 f = fract(p_) - 0.5; float r = length(f);
               float z = sqrt(max(0.0, 0.23 - r * r)) * 2.1;
               float3 ball = s_.rgb * (0.25 + 0.9 * z) + pow(max(0.0, 1 - length(f + 0.17) * 3.5), 3.0) * 0.6 * s_.a;
               float4 v = float4(ball, s_.a) * (1 - smoothstep(0.43, 0.48, r));
               out = mix(orig, v, k); break; }
    case 226: { float2 a_ = float2(size.x / size.y, 1); float r = length(c * a_) / 0.48;
               float f = r < 1 ? mix(1.0, smoothstep(0.0, 1.0, r) * 0.55 + 0.45, k) : 1;
               out = src.sample(lin, 0.5 + c * f); break; }
    case 227: { float l = luma(g); float3 v = l < 0.5 ? mix(float3(0.07, 0.03, 0.25), float3(0.9, 0.25, 0.42), l * 2) : mix(float3(0.9, 0.25, 0.42), float3(1, 0.93, 0.62), l * 2 - 1);
               g = mix(g, v, k); color = true; break; }
    case 228: { float3 m[4] = {0, 0, 0, 0}; float3 sq[4] = {0, 0, 0, 0}; float2 st = px * 2 * max(unit, 0.6);
               for (int qd = 0; qd < 4; qd++) { float2 sg = float2(qd & 1 ? 1 : -1, qd & 2 ? 1 : -1);
                   for (int x = 0; x < 4; x++) for (int y = 0; y < 4; y++) {
                       float3 s_ = toGamma(unpremul(src.sample(lin, uv + float2(x, y) * sg * st)).rgb);
                       m[qd] += s_ / 16; sq[qd] += s_ * s_ / 16; } }
               float best = 1e9; float3 v = g;
               for (int qd = 0; qd < 4; qd++) { float3 var_ = abs(sq[qd] - m[qd] * m[qd]); float e = var_.r + var_.g + var_.b;
                   if (e < best) { best = e; v = m[qd]; } }
               g = mix(g, v, k); color = true; break; }
    case 229: { float3 h = rgb2hsv(g); h.z = (floor(h.z * 4) + 0.7) / 4; h.y = min(1.0, h.y * 1.35);
               float e = edgeAt(src, uv, px * 1.3 * max(unit, 1.0));
               g = mix(g, hsv2rgb(h) * (1 - smoothstep(0.35, 0.7, e)), k); color = true; break; }
    case 230: { float2 d_ = min(uv, 1 - uv) * size / min(size.x, size.y); float w = 0.07;
               float edge = min(d_.x, d_.y); float lit = d_.x < d_.y ? (uv.x < 0.5 ? 0.5 : -0.5) : (uv.y < 0.5 ? 0.65 : -0.65);
               float m = (1 - smoothstep(w * 0.85, w, edge)) * k;
               g = saturate(g + lit * m); color = true; break; }
    case 231: { float3 warm = g * float3(1.18, 0.98, 0.68) + float3(0.06, 0.02, 0);
               g = mix(g, saturate(warm), k); color = true; break; }
    // VFX
    case 240: { float2 q = float2(uv.x * 5, uv.y * 4 + t * 1.8);
               float n_ = vnoise(q) * 0.6 + vnoise(q * 2.1) * 0.3 + vnoise(q * 4.3) * 0.15;
               float f = saturate((uv.y - 0.35) * 1.75 + (n_ - 0.55) * 1.5);
               float3 fire = float3(1.6 * f, 0.75 * f * f, 0.18 * f * f * f);
               out = float4(orig.rgb + fire * k * orig.a, orig.a); break; }
    case 241: { float2 q = float2(uv.x * 3 + t * 0.12, uv.y * 3 + t * 0.3);
               float n_ = vnoise(q) * 0.6 + vnoise(q * 2.2 + 4) * 0.35 + vnoise(q * 4.6) * 0.2;
               float a_ = smoothstep(0.3, 0.85, n_) * k * (0.35 + 0.65 * uv.y);
               out = float4(mix(orig.rgb, float3(0.42) * orig.a, a_), orig.a); break; }
    case 242: { float seed = floor(t * 5); float3 add = 0;
               for (int b_ = 0; b_ < 2; b_++) {
                   float x0 = 0.2 + 0.6 * hash21(float2(seed, float(b_) + 3));
                   float x = x0 + (vnoise(float2(uv.y * 6, seed + float(b_) * 9)) - 0.5) * 0.35 + (vnoise(float2(uv.y * 28, seed)) - 0.5) * 0.06;
                   float d_ = abs(uv.x - x);
                   add += float3(0.55, 0.7, 1.4) * (0.006 / (d_ + 0.004)) * (1 - uv.y * 0.55); }
               out = float4((orig.rgb * (1 + 0.25 * k) + add * k * orig.a), orig.a); break; }
    case 243: { float ph = fract(t / 2.2 + 0.2); float2 a_ = float2(size.x / size.y, 1); float2 p_ = (uv - float2(0.5, 0.6)) * a_;
               float r = length(p_) + (vnoise(p_ * 7 + ph) - 0.5) * 0.16; float R = 0.1 + ph * 0.75;
               float ball = (1 - smoothstep(R * 0.35, R, r)) * (1 - ph * 0.75);
               float3 col = mix(float3(1.5, 0.28, 0.03), float3(2.2, 1.7, 0.8), saturate(1 - r / R));
               out = float4(orig.rgb + col * ball * k * orig.a, orig.a); break; }
    case 244: { float ph = fract(t / 1.6 + 0.15); float2 a_ = float2(size.x / size.y, 1); float2 p_ = c * a_; float r = length(p_);
               float w = (r - ph * 0.9) / 0.07; float ring = exp(-w * w) * (1 - ph);
               float2 off = normalize(p_ + 1e-5) * ring * 0.07 * k / a_;
               float4 s_ = src.sample(lin, uv - off);
               out = float4(s_.rgb + ring * 0.55 * k * s_.a, s_.a); break; }
    case 245: { float3 add = 0; float2 a_ = float2(size.x / size.y, 1);
               for (int i = 0; i < 70; i++) { float fi = float(i);
                   float life = fract(t * (0.5 + 0.5 * hash21(float2(fi, 1))) + hash21(float2(fi, 2)));
                   float ang = -1.5708 + (hash21(float2(fi, 3)) - 0.5) * 2.3; float sp = 0.45 + 0.7 * hash21(float2(fi, 4));
                   float2 pos = float2(0.5, 0.88) * a_ + float2(cos(ang), sin(ang)) * sp * life + float2(0, 0.7 * life * life);
                   float d_ = length(uv * a_ - pos);
                   add += float3(1.5, 0.75, 0.2) * (0.0011 / (d_ + 0.0015)) * (1 - life); }
               out = float4(orig.rgb + add * k * orig.a, orig.a); break; }
    case 246: { float2 a_ = float2(size.x / size.y, 1); float2 p_ = c * a_; float r = length(p_); float ang = atan2(p_.y, p_.x);
               float sw = vnoise(float2(cos(ang + r * 6 - t * 2), sin(ang + r * 6 - t * 2)) * 2.5 + r * 5);
               float ring = exp(-abs(r - 0.36) * 14) * (0.5 + sw);
               float inside = 1 - smoothstep(0.3, 0.37, r);
               float4 s_ = src.sample(lin, 0.5 + rot2(p_, inside * (0.36 - r) * 5 * k) / a_);
               float3 v = s_.rgb * mix(float3(1), float3(0.6, 0.75, 1.3), inside * k) + float3(0.55, 0.2, 1.5) * ring * k * s_.a;
               out = float4(v, s_.a); break; }
    case 247: { float2 a_ = float2(size.x / size.y, 1); float2 p_ = c * a_; float r = length(p_) / 0.47;
               float2 q = p_ * 13; q.x += step(1.0, fmod(floor(q.y) + 40, 2.0)) * 0.5;
               float2 f = abs(fract(q) - 0.5); float grid = smoothstep(0.4, 0.48, max(f.x, f.y));
               float inside = 1 - smoothstep(0.97, 1.0, r);
               float rim = pow(saturate(r), 3.0) * inside;
               float pulse = 0.65 + 0.35 * sin(t * 3 - r * 7);
               out = float4(orig.rgb + float3(0.15, 0.75, 1.4) * (rim * 0.9 + grid * inside * 0.3 + inside * 0.06) * pulse * k * orig.a, orig.a); break; }
    case 248: { float y = 0.5 + 0.045 * sin(uv.x * 9 - t * 6) + (vnoise(float2(uv.x * 12 - t * 5, 1)) - 0.5) * 0.09;
               float d_ = abs(uv.y - y);
               float3 add = float3(0.2, 1.3, 0.85) * (0.018 / (d_ + 0.008)) + float3(1) * (0.004 / (d_ + 0.003));
               out = float4(orig.rgb + add * 0.75 * k * orig.a, orig.a); break; }
    case 249: { float ph = fract(t * 2.2); float fl = 0.45 + 0.55 * exp(-ph * 4);
               float2 a_ = float2(size.x / size.y, 1); float2 p_ = (uv - float2(0.5, 0.62)) * a_;
               float r = length(p_); float ang = atan2(p_.y, p_.x);
               float star = 0.09 + 0.17 * pow(abs(cos(ang * 4 + floor(t * 2.2))), 6.0);
               float v = (1 - smoothstep(star * 0.3, star, r)) + exp(-r * 5) * 0.55;
               out = float4(orig.rgb + float3(2.0, 1.2, 0.4) * v * fl * k * orig.a, orig.a); break; }
    case 250: { float n_ = vnoise(float2(uv.x * 2.5 - t * 0.15, uv.y * 4)) * 0.7 + vnoise(float2(uv.x * 6 - t * 0.3, uv.y * 9)) * 0.4;
               float a_ = saturate(smoothstep(0.15, 0.95, uv.y) * (0.35 + n_)) * k * 0.88;
               out = float4(mix(orig.rgb, float3(0.62, 0.67, 0.74) * orig.a, a_), orig.a); break; }
    case 251: { float3 add = 0; float2 a_ = float2(size.x / size.y, 1); float2 dir = normalize(float2(-0.75, 1));
               for (int i = 0; i < 14; i++) { float fi = float(i);
                   float life = fract(t * (0.3 + 0.35 * hash21(float2(fi, 5))) + hash21(float2(fi, 6)));
                   float2 head = float2(hash21(float2(fi, 7)) * 1.8, -0.2) * a_ + dir * life * 1.9;
                   float2 rel = uv * a_ - head; float along = dot(rel, -dir);
                   float across = abs(dot(rel, float2(dir.y, -dir.x)));
                   float tail = step(0.0, along) * exp(-along * 7) * 0.0022 / (across + 0.0018);
                   add += float3(1.3, 0.8, 0.45) * (tail + 0.0022 / (length(rel) + 0.003)); }
               out = float4(orig.rgb * (1 - 0.25 * k) + add * k * orig.a, orig.a); break; }
    default: break;
    }
    if (color) out = premul(float4(toLinear(g), u.a));
    dst.write(out, gid);
}
