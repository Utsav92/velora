struct MaskParams { int shape; int op; int invert; int count; float4 rect; float rotation, feather, expansion, aspect; float2 pts[32]; };

static float maskValue(constant MaskParams& M, float2 uv) {
    float2 p = (uv - M.rect.xy) * float2(M.aspect, 1);
    float cs = cos(-M.rotation), sn = sin(-M.rotation);
    p = float2(p.x * cs - p.y * sn, p.x * sn + p.y * cs);
    float2 half_ = M.rect.zw * 0.5 * float2(M.aspect, 1);
    float d = 0;
    if (M.shape == 0) { float2 q = abs(p) - half_; d = length(max(q, 0)) + min(max(q.x, q.y), 0.0); }
    else if (M.shape == 1) { float2 r = max(half_, 1e-4); d = (length(p / r) - 1) * min(r.x, r.y); }
    else if (M.shape == 2) { d = p.y; }
    else {
        float2 x = uv * float2(M.aspect, 1); float best = 1e9; bool inside = false;
        for (int i = 0, j = M.count - 1; i < M.count; j = i++) {
            float2 a = M.pts[i] * float2(M.aspect, 1), b = M.pts[j] * float2(M.aspect, 1);
            float2 e = b - a, w = x - a;
            best = min(best, length(w - e * saturate(dot(w, e) / max(dot(e, e), 1e-9))));
            if (((a.y > x.y) != (b.y > x.y)) && (x.x < (b.x - a.x) * (x.y - a.y) / (b.y - a.y) + a.x)) inside = !inside;
        }
        d = inside ? -best : best;
    }
    d -= M.expansion;
    float f = max(M.feather, 0.0015);
    float v = 1 - smoothstep(-f, f, d);
    return M.invert ? 1 - v : v;
}

kernel void masks(Src src [[texture(0)]], Dst dst [[texture(1)]], constant MaskParams* list [[buffer(0)]], constant int& n [[buffer(1)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float2 uv = (float2(gid) + 0.5) / float2(dst.get_width(), dst.get_height());
    float m = list[0].op == 1 ? 1 : 0;
    for (int i = 0; i < n; i++) {
        float v = maskValue(list[i], uv);
        if (list[i].op == 0) m = m + v - m * v;
        else if (list[i].op == 1) m *= 1 - v;
        else m = i == 0 ? v : m * v;
    }
    dst.write(src.read(gid) * m, gid);
}

// Person-segmentation composite. mask is single channel, any resolution.
struct BGParams { int mode; int invert; float feather, expansion, blur, shadow; float4 color; };
kernel void background(Src src [[texture(0)]], Dst dst [[texture(1)]], Src mask [[texture(2)]], Src bgImage [[texture(3)]],
                       constant BGParams& P [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float2 size = float2(dst.get_width(), dst.get_height());
    float2 uv = (float2(gid) + 0.5) / size;
    float f = 0.02 + P.feather * 0.45, c = 0.5 - P.expansion * 0.4;
    float raw = mask.sample(lin, uv).r;
    float a = smoothstep(c - f, c + f, raw);
    if (P.invert) a = 1 - a;
    float4 s = src.read(gid);
    float4 fg = s * a;
    float4 bg = 0;
    if (P.mode == 2) bg = float4(toLinear(P.color.rgb), 1);
    else if (P.mode == 3) {
        float r = P.blur * 28 * size.y / 1080; float4 acc = 0;
        for (int i = 0; i < 40; i++) { float t = float(i) * 2.39996, d = sqrt(float(i) / 40) * r; acc += src.sample(lin, uv + float2(cos(t), sin(t)) * d / size); }
        bg = acc / 40;
    } else if (P.mode == 4) bg = bgImage.sample(lin, uv);
    if (P.shadow > 0) {
        float sh = 0;
        for (int i = 0; i < 24; i++) { float t = float(i) * 2.39996, d = sqrt(float(i) / 24) * 0.035; float v = smoothstep(c - f, c + f, mask.sample(lin, uv - float2(0.015, 0.02) + float2(cos(t), sin(t)) * d).r); sh += P.invert ? 1 - v : v; }
        sh = sh / 24 * P.shadow * 0.75;
        bg = float4(bg.rgb * (1 - sh), bg.a + (1 - bg.a) * sh);
    }
    dst.write(fg + bg * (1 - fg.a), gid);
}
