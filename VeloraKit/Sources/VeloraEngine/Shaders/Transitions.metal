struct TransParams { int id; float t; float intensity; float angle; float4 color; };

static float4 both(Src A, Src B, float2 uv, float t) { return mix(A.sample(lin, uv), B.sample(lin, uv), t); }
static float4 inside_(Src s, float2 uv) { return any(uv < 0) || any(uv > 1) ? float4(0) : s.sample(lin, uv); }

kernel void transition(Src A [[texture(0)]], Src B [[texture(1)]], Dst dst [[texture(2)]], constant TransParams& P [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float2 size = float2(dst.get_width(), dst.get_height());
    float2 uv = (float2(gid) + 0.5) / size, c = uv - 0.5;
    float t = P.t, k = P.intensity, bell = sin(t * 3.14159265);
    float2 dir = float2(cos(P.angle), sin(P.angle));
    float4 o;
    switch (P.id) {
    case 0: o = both(A, B, uv, t); break;
    case 1: case 2: case 3: {
        float3 cc = P.id == 1 ? float3(0) : (P.id == 2 ? float3(1) : toLinear(P.color.rgb));
        float4 mid = float4(cc, 1);
        o = t < 0.5 ? mix(A.sample(lin, uv), mid, t * 2) : mix(mid, B.sample(lin, uv), t * 2 - 1); break; }
    case 4: o = uv.x + t < 1 ? A.sample(lin, uv + float2(t, 0)) : B.sample(lin, uv + float2(t - 1, 0)); break;
    case 5: o = uv.x - t >= 0 ? A.sample(lin, uv - float2(t, 0)) : B.sample(lin, uv - float2(t - 1, 0)); break;
    case 6: o = uv.y < 1 - t ? A.sample(lin, uv) : B.sample(lin, uv - float2(0, 1 - t)); break;
    case 7: o = uv.y > t ? A.sample(lin, uv) : B.sample(lin, uv + float2(0, 1 - t)); break;
    case 8: { float span = abs(dir.x) + abs(dir.y); float d = dot(c, dir) / span + 0.5; o = both(A, B, uv, 1 - smoothstep(t * 1.04 - 0.04, t * 1.04, d)); break; }
    case 9: o = mix(A.sample(lin, c / (1 + t * (0.5 + k)) + 0.5), B.sample(lin, uv), smoothstep(0.3, 1.0, t)); break;
    case 10: case 14: {
        float amt = bell * k * (P.id == 14 ? 0.5 : 0.18); float4 acc = 0;
        float2 shift = P.id == 14 ? dir * (t < 0.5 ? t : t - 1) : float2(0);
        for (int i = 0; i < 20; i++) { float2 q = uv + shift + dir * amt * (float(i) / 19 - 0.5);
            q = abs(fract(q * 0.5 + 0.5) * 2 - 1); acc += both(A, B, q, P.id == 14 ? step(0.5, t) : t); }
        o = acc / 20; break; }
    case 11: { float n = hash21(floor(uv * 9)) * 0.5 + hash21(floor(uv * 23)) * 0.2 + uv.x * 0.3;
        o = both(A, B, uv, smoothstep(n - 0.1, n + 0.1, t * 1.3 - 0.1)); o.rgb += float3(1, 0.3, 0.03) * bell * k * 1.6 * (1 - abs(n - t)); break; }
    case 12: { o = both(A, B, uv, t); o.rgb += float3(1, 0.5, 0.15) * bell * k * 2 * exp(-2.5 * length(uv - float2(t, 0.3))); break; }
    case 13: { o = both(A, B, uv, t); float2 q = c - float2(t - 0.5, 0) * 1.2;
        o.rgb += float3(0.65, 0.8, 1) * bell * k * 2 * (exp(-6 * length(q)) + exp(-90 * abs(q.y)) * exp(-2 * abs(q.x))); break; }
    case 15: { float2 j = float2(sin(t * 61), cos(t * 47)) * bell * k * 0.06; o = both(A, B, (c + j) * (1 - bell * k * 0.12) + 0.5, smoothstep(0.35, 0.65, t)); break; }
    case 16: { float e = t * t * (3 - 2 * t); o = mix(A.sample(lin, c * (1 - e * 0.6) + 0.5), B.sample(lin, c * (0.4 + e * 0.6) + 0.5), e); break; }
    case 17: { float r = bell * k * 40 * size.y / 1080; float4 acc = 0;
        for (int i = 0; i < 32; i++) { float a = float(i) * 2.39996, d = sqrt(float(i) / 32) * r; acc += both(A, B, uv + float2(cos(a), sin(a)) * d / size, t); }
        o = acc / 32; break; }
    case 18: { o = both(A, B, uv, step(0.5, t)); o = mix(o, float4(1), pow(bell, 3.0) * (0.5 + k * 0.5)); break; }
    case 19: { float band = floor(uv.y * 18); float off = (hash21(float2(band, floor(t * 12))) - 0.5) * bell * k * 0.5;
        o = both(A, B, uv + float2(off, 0), step(hash21(float2(band, 5)), t)); break; }
    case 20: { float2 s_ = float2(bell * k * 0.08, 0);
        o = float4(both(A, B, uv + s_, t).r, both(A, B, uv, t).g, both(A, B, uv - s_, t).b, both(A, B, uv, t).a); break; }
    case 21: { float n = hash21(floor(float2(gid) / max(1.0, 12 * size.y / 1080))); o = both(A, B, uv, step(n, t * 1.0001)); break; }
    case 22: { float d = length(c * float2(size.x / size.y, 1)), R = t * (length(float2(size.x / size.y, 1)) * 0.5 + 0.03);
        o = both(A, B, uv, 1 - smoothstep(R - 0.02, R, d)); break; }
    case 23: { float a = fract(atan2(c.x, -c.y) / 6.2831853); o = both(A, B, uv, 1 - smoothstep(t * 1.02 - 0.02, t * 1.02, a)); break; }
    case 24: { float a = t * 6.2831853 * (t < 0.5 ? 0.5 : -0.5); float2 q = c * float2(size.x / size.y, 1);
        q = float2(q.x * cos(a) - q.y * sin(a), q.x * sin(a) + q.y * cos(a)) / max(1 - bell * 0.7, 0.05);
        float2 s_ = q * float2(size.y / size.x, 1) + 0.5; o = t < 0.5 ? inside_(A, s_) : inside_(B, s_); break; }
    case 25: { float w = abs(cos(t * 3.14159265)); float2 q = float2(c.x / max(w, 0.001), c.y) + 0.5;
        o = t < 0.5 ? inside_(A, q) : inside_(B, q); o.rgb *= 0.35 + 0.65 * w; break; }
    case 26: { float edge = 1 - t * 1.25, r = 0.125, d = uv.x - edge;
        if (d < 0) o = A.sample(lin, uv);
        else if (d < r) { float th = asin(d / r); o = A.sample(lin, float2(min(edge + th * r, 1.0), uv.y)); o.rgb *= cos(th) * 0.8 + 0.2; }
        else { o = B.sample(lin, uv); o.rgb *= mix(0.55, 1.0, smoothstep(r, r + 0.12, d)); }
        if (t >= 0.999) o = B.sample(lin, uv); break; }
    case 27: { float b = max(1.0, bell * k * 160 * size.y / 1080); float2 q = (floor(float2(gid) / b) + 0.5) * b / size; o = both(A, B, q, t); break; }
    case 28: { float2 w = float2(sin(uv.y * 18 + t * 8), cos(uv.x * 14 + t * 6)) * bell * k * 0.07; o = mix(A.sample(lin, uv + w), B.sample(lin, uv - w), t); break; }
    default: o = both(A, B, uv, t);
    }
    dst.write(o, gid);
}
