#include "gpu.h"

#include <QColor>
#include <QString>
#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstring>
#include <memory>
#include <numbers>

#ifdef Q_OS_WIN
#ifndef NOMINMAX
#define NOMINMAX
#endif
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <d3d11.h>
#include <d3dcompiler.h>
#include <dxgi.h>

namespace moga::gpu {
namespace {

// One shader with a small mode switch: grade, box blur and the per-pixel colour effects of
// fxcolor.cpp ported line by line (byte-space rounding and alpha clamps included).
const char *kHlsl = R"HLSL(
Texture2D<float4> tex0 : register(t0);
Texture2D<float4> tex1 : register(t1);
cbuffer Params : register(b0) {
    float4 p0;
    float4 p1;
    float4 p2;
    float4 p3;
    float4 p4;
    int4 meta;
};
struct VSOut { float4 pos : SV_Position; float2 uv : TEXCOORD0; };
VSOut VSMain(uint id : SV_VertexID) {
    float2 q = float2(id == 1 ? 2.0 : 0.0, id == 2 ? 2.0 : 0.0);
    VSOut o;
    o.pos = float4(q.x * 2.0 - 1.0, 1.0 - q.y * 2.0, 0.0, 1.0);
    o.uv = q;
    return o;
}
float luma3(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }
float unitc(float x) { return clamp(x, 0.0, 1.0); }
float rnd(float x) { return x >= 0.0 ? floor(x + 0.5) : -floor(-x + 0.5); }
float3 rgbOut(float3 c, float aByte) {
    float3 q = clamp(floor(clamp(c, 0.0, 1.0) * aByte + 0.5), 0.0, 255.0);
    return q / 255.0;
}
// Premultiplied 0..255 pixel helpers of fxlight.cpp (Pixel::rgba rounds and clamps to alpha).
float3 pb(float4 s) { return floor(s.rgb * 255.0 + 0.5); }
float ab(float4 s) { return floor(s.a * 255.0 + 0.5); }
float4 rgbaOut(float3 c, float a) {
    float al = clamp(floor(a + 0.5), 0.0, 255.0);
    float3 q = clamp(floor(c + 0.5), 0.0, al);
    return float4(q / 255.0, al / 255.0);
}
float4 auxAt(int2 xy) { return tex1.Load(int3(clamp(xy, int2(0, 0), int2(meta.y - 1, meta.z - 1)), 0)); }
float4 mainAt(int2 xy) { return tex0.Load(int3(clamp(xy, int2(0, 0), int2(meta.y - 1, meta.z - 1)), 0)); }
// fxlight screen pixel: x + (1 - x/255) * clamp(y, 0, 255). The light's coverage is screened over
// the pixel's own alpha `a`, so light can spread past a matte without eating it.
float4 screenOut(float3 p, float a, float3 light) {
    float3 l = clamp(light, 0.0, 255.0);
    float3 c = p + (1.0 - p / 255.0) * l;
    float cov = max(l.r, max(l.g, l.b));
    return rgbaOut(c, a + (1.0 - a / 255.0) * cov);
}
float4 PSMain(VSOut i) : SV_Target {
    int2 xy = int2(i.uv * float2(float(meta.y), float(meta.z)));
    xy = clamp(xy, int2(0, 0), int2(meta.y - 1, meta.z - 1));
    float4 src = tex0.Load(int3(xy, 0));
    float px = float(xy.x) + 0.5;
    float py = float(xy.y) + 0.5;
    int mode = meta.x;
    if (mode == 0) {
        float3 c = src.rgb;
        c.r = c.r * p0.x + p0.y;
        c.g = c.g * p0.x - p0.z;
        c.b = c.b * p0.x - p0.y;
        float l = clamp(luma3(c), 0.0, 1.0);
        float sh = 1.0 - l;
        float mid = 4.0 * l * (1.0 - l);
        c += p2.xyz * sh + p3.xyz * mid + p4.xyz * l;
        c = (c - 0.5) * p0.w + 0.5;
        float l2 = luma3(c);
        c = l2 + (c - l2) * p1.x;
        return float4(floor(clamp(c, 0.0, 1.0) * 255.0 + 0.5) / 255.0, src.a);
    }
    if (mode == 1) {
        int r = int(rnd(p0.x));
        int vertical = int(p1.x + 0.5);
        int roundMode = int(p1.y + 0.5);
        float3 sum = float3(0.0, 0.0, 0.0);
        float sa = 0.0;
        for (int k = -r; k <= r; ++k) {
            int2 c = vertical != 0 ? int2(xy.x, clamp(xy.y + k, 0, meta.z - 1))
                                   : int2(clamp(xy.x + k, 0, meta.y - 1), xy.y);
            float4 s = tex0.Load(int3(c, 0)) * 255.0;
            sum += s.rgb;
            sa += s.a;
        }
        float inv = 1.0 / float(2 * r + 1);
        if (roundMode != 0) {
            float a = clamp(floor(sa * inv + 0.5), 0.0, 255.0);
            float3 c3 = clamp(floor(sum * inv + 0.5), 0.0, a);
            return float4(c3 / 255.0, a / 255.0);
        }
        return float4(floor(sum * inv + 0.001) / 255.0, floor(sa * inv + 0.001) / 255.0);
    }
    if (mode == 19) {
        // Mosaic copies whole texels, transparent borders included; it must run before the alpha skip.
        float size = p0.x;
        float cx = float(meta.y) * 0.5;
        float cy = float(meta.z) * 0.5;
        float ix = floor(rnd((px - cx) / size) * size + cx);
        float iy = floor(rnd((py - cy) / size) * size + cy);
        int2 s = int2(clamp(ix, 0.0, float(meta.y - 1)), clamp(iy, 0.0, float(meta.z - 1)));
        return tex0.Load(int3(s, 0));
    }
    // Colour effects leave transparent pixels alone. The fxlight kernels (30+) must not: halos, blurs
    // and shadows land outside the matte.
    if (mode < 30 && src.a <= 0.0) return src;
    if (mode == 10) {
        bool rev = p0.x >= 0.5;
        float3 c3 = rev ? float3(src.b, src.r, src.g) : float3(src.g, src.b, src.r);
        return float4(c3, src.a);
    }
    if (mode == 11) {
        float r = p0.x;
        float f = p0.y;
        float dx = r - min(px, float(meta.y) - px);
        float dy = r - min(py, float(meta.z) - py);
        float d = (dx > 0.0 && dy > 0.0) ? sqrt(dx * dx + dy * dy) : max(dx, dy);
        float t = unitc((r - d) / f);
        float k = t * t * (3.0 - 2.0 * t);
        if (k >= 1.0) return src;
        if (k <= 0.0) return float4(0.0, 0.0, 0.0, 0.0);
        float4 b = floor(src * 255.0 + 0.5);
        return clamp(floor(b * k + 0.5) / 255.0, 0.0, 1.0);
    }
    float aByte = floor(src.a * 255.0 + 0.5);
    float3 c = src.rgb / src.a;
    if (mode == 12) {
        float contrast = 1.0 + p0.x * 0.25;
        float g = luma3(c);
        float3 m;
        m.r = c.r < 0.5 ? 2.0 * c.r * g : 1.0 - 2.0 * (1.0 - c.r) * (1.0 - g);
        m.g = c.g < 0.5 ? 2.0 * c.g * g : 1.0 - 2.0 * (1.0 - c.g) * (1.0 - g);
        m.b = c.b < 0.5 ? 2.0 * c.b * g : 1.0 - 2.0 * (1.0 - c.b) * (1.0 - g);
        c += (m - c) * 0.55;
        float lg = luma3(c);
        float3 mixed = lerp(c, float3(lg, lg, lg), 0.3);
        c = (mixed - 0.5) * contrast + 0.5;
        return float4(rgbOut(c, aByte), src.a);
    }
    if (mode == 13) {
        float contrast = 1.0 + p0.x * 0.6;
        float m = 0.5 + (luma3(c) - 0.5) * contrast;
        return float4(rgbOut(float3(m, m, m), aByte), src.a);
    }
    if (mode == 14) {
        return float4(src.a - src.r, src.a - src.g, src.a - src.b, src.a);
    }
    if (mode == 15) {
        float3 o = float3(dot(p0.xyz, c), dot(p1.xyz, c), dot(p2.xyz, c));
        return float4(rgbOut(o, aByte), src.a);
    }
    if (mode == 16) {
        float3 o = lerp(c, lerp(p0.xyz, p1.xyz, luma3(c)), p0.w);
        return float4(rgbOut(o, aByte), src.a);
    }
    if (mode == 17) {
        float g = luma3(c);
        float3 o = lerp(c, lerp(lerp(p0.xyz, p1.xyz, g), lerp(p1.xyz, p2.xyz, g), g), p0.w);
        return float4(rgbOut(o, aByte), src.a);
    }
    if (mode == 18) {
        float m = luma3(c) >= p0.x ? 1.0 : 0.0;
        return float4(rgbOut(float3(m, m, m), aByte), src.a);
    }
    if (mode == 20) {
        float n = p0.x;
        float3 o = float3(rnd(c.x * n) / n, rnd(c.y * n) / n, rnd(c.z * n) / n);
        return float4(rgbOut(o, aByte), src.a);
    }
    if (mode == 21) {
        // Byte space, as fxcolor.cpp works (premultiplied 0..255 over alpha 0..255).
        float rb = floor(src.r * 255.0 + 0.5);
        float gb = floor(src.g * 255.0 + 0.5);
        float bb = floor(src.b * 255.0 + 0.5);
        float g = (0.34 * rb + 0.59 * gb + 0.14 * bb) / aByte;
        float amount = g * p0.x - p0.y;
        if (amount >= 1.0) return src;
        if (amount <= 0.0) return float4(0.0, 0.0, 0.0, 0.0);
        float4 b = floor(src * 255.0 + 0.5);
        return clamp(floor(b * amount + 0.5) / 255.0, 0.0, 1.0);
    }
    if (mode == 22) {
        float3 o = lerp(c, p0.xyz, p0.w);
        return float4(rgbOut(o, aByte), src.a);
    }
    if (mode == 23) {
        float t = 0.5 + ((px - float(meta.y) * 0.5) * p2.x + (py - float(meta.z) * 0.5) * p2.y) * p2.z;
        float3 o = lerp(c, lerp(p0.xyz, p1.xyz, unitc(t)), p0.w);
        return float4(rgbOut(o, aByte), src.a);
    }
    if (mode == 24) {
        float dist = (px - float(meta.y) * 0.5) * p0.x + (py - float(meta.z) * 0.5) * p0.y;
        float amount;
        if (p1.z < 0.5) {
            amount = 0.5 + (dist - p0.z) / p0.w;
        } else {
            float phase = abs(dist - p1.x * rnd(dist / p1.x));
            amount = 0.5 + (1.0 - p1.y) * p1.x * 0.5 - phase;
        }
        if (amount >= 1.0) return src;
        if (amount <= 0.0) return float4(0.0, 0.0, 0.0, 0.0);
        float4 b = floor(src * 255.0 + 0.5);
        return clamp(floor(b * amount + 0.5) / 255.0, 0.0, 1.0);
    }
    // --- fxlight pixel kernels (they run on premultiplied bytes, whatever the alpha) ------------
    if (mode == 30) { // bloom / screen with a halo (tex1), optional chroma shift
        float3 h = pb(auxAt(xy));
        int shift = int(rnd(p0.y));
        if (shift != 0) {
            float4 hr = auxAt(int2(xy.x - shift, xy.y));
            float4 hb = auxAt(int2(xy.x + shift, xy.y));
            h.r = floor(hr.r * 255.0 + 0.5);
            h.b = floor(hb.b * 255.0 + 0.5);
        }
        return screenOut(pb(src), ab(src), h * p0.x);
    }
    if (mode == 31) { // highlights
        float3 p = floor(src.rgb * 255.0 + 0.5);
        float a = floor(src.a * 255.0 + 0.5);
        float3 o = clamp((p - p0.x * a) * p0.y, 0.0, a);
        return rgbaOut(o, a);
    }
    if (mode == 32) { // deepGlow tint scale
        float3 p = floor(src.rgb * 255.0 + 0.5);
        float a = floor(src.a * 255.0 + 0.5);
        float3 o = p * (1.0 + (p0.xyz - 1.0) * p0.w);
        return rgbaOut(o, a);
    }
    if (mode == 33) { // halo += layer * weight
        float3 o = floor(src.rgb * 255.0 + 0.5) + floor(auxAt(xy).rgb * 255.0 + 0.5) * p0.x;
        float a = floor(src.a * 255.0 + 0.5) + floor(auxAt(xy).a * 255.0 + 0.5) * p0.x;
        return rgbaOut(o, a);
    }
    if (mode == 34) { // dreamBlur screen combine
        float3 p = floor(src.rgb * 255.0 + 0.5);
        float4 s4 = auxAt(xy);
        float3 b = floor(s4.rgb * 255.0 + 0.5);
        float3 pp = p * 0.45 + b * 0.55;
        return screenOut(pp, ab(src) * 0.45 + ab(s4) * 0.55, b * p0.x);
    }
    if (mode == 35) { // lensBlur combine
        float3 p = floor(src.rgb * 255.0 + 0.5);
        float a = floor(src.a * 255.0 + 0.5);
        float4 s4 = auxAt(xy);
        float3 b = floor(s4.rgb * 255.0 + 0.5);
        float ba = floor(s4.a * 255.0 + 0.5);
        float ddx = px - float(meta.y) * 0.5, ddy = py - float(meta.z) * 0.5;
        float t = clamp((sqrt(ddx * ddx + ddy * ddy) - p0.x) / p1.x, 0.0, 1.0);
        float3 o = p + (b - p) * t;
        return rgbaOut(o, a + (ba - a) * t);
    }
    if (mode == 36) { // lightWrap
        float3 p = floor(src.rgb * 255.0 + 0.5);
        float a = floor(src.a * 255.0 + 0.5);
        float rim = (1.0 - floor(auxAt(xy).a * 255.0 + 0.5) / 255.0) * p0.w;
        float3 lit = p0.xyz * rim;
        float3 o = p + (a - p) * lit / 255.0;
        return rgbaOut(o, a);
    }
    if (mode == 37) { // dropShadow alpha lift
        float3 p = floor(src.rgb * 255.0 + 0.5);
        float a = floor(src.a * 255.0 + 0.5);
        int ox = int(rnd(p0.x)), oy = int(rnd(p0.y));
        int2 s = int2(xy.x - ox, xy.y - oy);
        if (s.x >= 0 && s.x < meta.y && s.y >= 0 && s.y < meta.z) {
            float sa = floor(tex1.Load(int3(s, 0)).a * 255.0 + 0.5);
            a += (1.0 - a / 255.0) * sa * p0.z;
        }
        return rgbaOut(p, a);
    }
    if (mode == 38) { // lightSweep
        float3 p = floor(src.rgb * 255.0 + 0.5);
        float a = floor(src.a * 255.0 + 0.5);
        float d = (px - float(meta.y) * 0.5) * p0.x + (py - float(meta.z) * 0.5) * p0.y - p0.z;
        float gain = max(0.0, 1.0 - abs(d) / p0.w) * p1.x;
        return rgbaOut(p + (a - p) * gain, a);
    }
    if (mode == 39) { // lensFlare
        float3 p = floor(src.rgb * 255.0 + 0.5);
        float a = floor(src.a * 255.0 + 0.5);
        float u = (px - p0.x) / p0.z, z = (py - p0.y) / p0.z;
        float d2 = u * u + z * z;
        if (d2 > 144.0) return rgbaOut(p, a);
        float ang = atan2(z, u);
        float ray = pow(abs(cos(8.0 * ang)), 16.0);
        float energy = 1.4 / (1.0 + d2 * d2) + 0.65 * p0.w * ray / (1.0 + 0.2 * d2);
        return screenOut(p, a, p1.xyz * (p0.w * 1.15 * energy));
    }
    if (mode == 40) { // sharpen / unsharp / brush
        float3 p = floor(src.rgb * 255.0 + 0.5);
        float a = floor(src.a * 255.0 + 0.5);
        float3 b = floor(auxAt(xy).rgb * 255.0 + 0.5);
        float3 o = p + (p - b) * p0.x;
        if (p0.y > 0.0 && a > 0.0) {
            float step = a / p0.y;
            o.r = rnd(o.r / step) * step;
            o.g = rnd(o.g / step) * step;
            o.b = rnd(o.b / step) * step;
        }
        return rgbaOut(o, a);
    }
    if (mode == 41) { // emboss / edgeDetect / neonOutline
        float3 p = floor(src.rgb * 255.0 + 0.5);
        float a = floor(src.a * 255.0 + 0.5);
        int l = max(0, xy.x - 1), r = min(meta.y - 1, xy.x + 1);
        int u = max(0, xy.y - 1), dn = min(meta.z - 1, xy.y + 1);
        float3 lineR = pb(tex0.Load(int3(r, xy.y, 0)));
        float3 lineL = pb(tex0.Load(int3(l, xy.y, 0)));
        float3 nextP = pb(tex0.Load(int3(xy.x, dn, 0)));
        float3 prevP = pb(tex0.Load(int3(xy.x, u, 0)));
        float3 gx = lineR - lineL;
        float3 gy = nextP - prevP;
        int variant = int(rnd(p0.x));
        if (variant == 0) {
            float3 nextR = pb(tex0.Load(int3(r, dn, 0)));
            float3 prevL = pb(tex0.Load(int3(l, u, 0)));
            float3 delta = (nextR - prevL) + (gx + gy) * 0.5;
            return rgbaOut(p + delta * (3.0 * p0.z), a);
        }
        float3 edges = min(float3(255.0, 255.0, 255.0),
                           sqrt(gx * gx + gy * gy) * p0.y);
        if (variant == 1) return rgbaOut(edges, a);
        float lum = (edges.r + edges.g + edges.b) / (3.0 * 255.0);
        return rgbaOut(p1.xyz * (lum * 2.2), a);
    }
    if (mode == 42) { // neonOutline tail: screen(original * 0.22, image)
        float3 o0 = floor(auxAt(xy).rgb * 255.0 + 0.5) * 0.22;
        float3 p = floor(src.rgb * 255.0 + 0.5);
        float a = floor(src.a * 255.0 + 0.5);
        float3 l = clamp(p, 0.0, 255.0);
        return rgbaOut(o0 + (1.0 - o0 / 255.0) * l, a);
    }
    if (mode == 43) { // directional / radial blur / light rays
        int n = int(rnd(p2.x));
        float k = p1.w / float(n);
        float ux = k * (p0.x > 0.5 ? p0.y : (p1.x - float(xy.x)) * 2.0 / p1.z);
        float uy = k * (p0.x > 0.5 ? p0.z : (p1.y - float(xy.y)) * 2.0 / p1.z);
        float3 sum = 0.0;
        float sa = 0.0;
        for (int i = -n; i <= n; ++i) {
            int xx = clamp(int(float(xy.x) + ux * float(i) + 0.5), 0, meta.y - 1);
            int yy = clamp(int(float(xy.y) + uy * float(i) + 0.5), 0, meta.z - 1);
            float4 s4 = tex0.Load(int3(xx, yy, 0));
            sum += floor(s4.rgb * 255.0 + 0.5);
            sa += floor(s4.a * 255.0 + 0.5);
        }
        float inv = 1.0 / float(2 * n + 1);
        float3 result = sum * inv;
        if (p2.z > 0.5)
            return screenOut(pb(src), ab(src), result * (p2.y * 1.15));
        return rgbaOut(result, sa * inv);
    }
    return src;
}
)HLSL";

struct alignas(16) Constants {
    float p[5][4] = {};
    int meta[4] = {};
};

std::atomic<int> g_override{-1};

struct Engine {
    ID3D11Device *device = nullptr;
    ID3D11DeviceContext *context = nullptr;
    ID3D11VertexShader *vs = nullptr;
    ID3D11PixelShader *ps = nullptr;
    ID3D11Buffer *cb = nullptr;
    ID3D11RasterizerState *rs = nullptr;
    bool ok = false;
    QString adapter;
    QString error; // set when the card is there but the pipeline could not be built

    Engine() { init(); }
    ~Engine() { release(); }

    void release()
    {
        auto drop = [](auto *&p) {
            if (p) {
                p->Release();
                p = nullptr;
            }
        };
        drop(rs);
        drop(cb);
        drop(ps);
        drop(vs);
        drop(context);
        drop(device);
    }

    // A device without a working pipeline is a bug, not a missing card: say so instead of quietly
    // falling back to the CPU.
    void fail(const char *step, ID3DBlob *log = nullptr)
    {
        error = QString::fromLatin1(step);
        if (log)
            error += QStringLiteral(": ")
                     + QString::fromLocal8Bit(static_cast<const char *>(log->GetBufferPointer())).trimmed();
        static std::atomic<bool> said{false};
        if (!said.exchange(true))
            qWarning("GPU effects disabled, %s", qPrintable(error));
    }

    void init()
    {
        HRESULT hr = D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr, 0, nullptr, 0,
                                       D3D11_SDK_VERSION, &device, nullptr, &context);
        if (FAILED(hr) || !device || !context)
            return;
        if (IDXGIDevice *dxgi = nullptr; SUCCEEDED(device->QueryInterface(__uuidof(IDXGIDevice), reinterpret_cast<void **>(&dxgi)))) {
            if (IDXGIAdapter *ad = nullptr; SUCCEEDED(dxgi->GetAdapter(&ad))) {
                DXGI_ADAPTER_DESC desc{};
                if (SUCCEEDED(ad->GetDesc(&desc)))
                    adapter = QString::fromWCharArray(desc.Description);
                ad->Release();
            }
            dxgi->Release();
        }
        ID3DBlob *vsb = nullptr;
        ID3DBlob *psb = nullptr;
        ID3DBlob *err = nullptr;
        hr = D3DCompile(kHlsl, std::strlen(kHlsl), "moga_gpu", nullptr, nullptr, "VSMain", "vs_5_0", 0, 0, &vsb, &err);
        if (FAILED(hr) || !vsb)
            fail("vertex shader", err);
        if (err) {
            err->Release();
            err = nullptr;
        }
        if (FAILED(hr) || !vsb)
            return;
        hr = D3DCompile(kHlsl, std::strlen(kHlsl), "moga_gpu", nullptr, nullptr, "PSMain", "ps_5_0", 0, 0, &psb, &err);
        if (FAILED(hr) || !psb)
            fail("pixel shader", err);
        if (err) {
            err->Release();
            err = nullptr;
        }
        if (FAILED(hr) || !psb) {
            vsb->Release();
            return;
        }
        const bool madeVs = SUCCEEDED(device->CreateVertexShader(vsb->GetBufferPointer(), vsb->GetBufferSize(), nullptr, &vs));
        const bool madePs = SUCCEEDED(device->CreatePixelShader(psb->GetBufferPointer(), psb->GetBufferSize(), nullptr, &ps));
        vsb->Release();
        psb->Release();
        if (!madeVs || !madePs)
            return fail("shader creation");
        D3D11_BUFFER_DESC bd{};
        bd.ByteWidth = sizeof(Constants);
        bd.Usage = D3D11_USAGE_DEFAULT;
        bd.BindFlags = D3D11_BIND_CONSTANT_BUFFER;
        if (FAILED(device->CreateBuffer(&bd, nullptr, &cb)))
            return fail("constant buffer");
        D3D11_RASTERIZER_DESC rd{};
        rd.FillMode = D3D11_FILL_SOLID;
        rd.CullMode = D3D11_CULL_NONE;
        rd.DepthClipEnable = TRUE;
        if (FAILED(device->CreateRasterizerState(&rd, &rs)))
            return fail("rasterizer state");
        ok = true;
    }

    // Runs `passes` full-screen shader passes from `source` and leaves the last result in `dest`.
    bool run(const QImage &source, QImage &dest, Constants c, int passes, bool alternateVertical,
             const QImage *aux = nullptr)
    {
        if (!ok || source.isNull() || passes < 1)
            return false;
        const int w = source.width(), h = source.height();
        const QImage::Format format = source.format();
        if (format != QImage::Format_ARGB32 && format != QImage::Format_ARGB32_Premultiplied)
            return false;
        // Tiny pictures (effect thumbnails, test samples) are cheaper on the CPU than the device
        // round trip; the card earns its keep on preview frames and layers.
        if (qint64(w) * qint64(h) < 32768)
            return false;
        const int pitch = w * 4;
        QImage input(w, h, format);
        // Copy row by row: QImage's own scanlines may be padded (they are not for ARGB32, but be safe).
        for (int y = 0; y < h; ++y)
            std::memcpy(input.scanLine(y), source.constScanLine(y), size_t(pitch));

        D3D11_TEXTURE2D_DESC td{};
        td.Width = UINT(w);
        td.Height = UINT(h);
        td.MipLevels = 1;
        td.ArraySize = 1;
        td.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
        td.SampleDesc.Count = 1;
        td.Usage = D3D11_USAGE_DEFAULT;
        td.BindFlags = D3D11_BIND_RENDER_TARGET | D3D11_BIND_SHADER_RESOURCE;
        D3D11_SUBRESOURCE_DATA init{};
        init.pSysMem = input.constBits();
        init.SysMemPitch = UINT(input.bytesPerLine());
        ID3D11Texture2D *texA = nullptr;
        ID3D11Texture2D *texB = nullptr;
        if (FAILED(device->CreateTexture2D(&td, &init, &texA)))
            return false;
        if (FAILED(device->CreateTexture2D(&td, nullptr, &texB))) {
            texA->Release();
            return false;
        }
        ID3D11ShaderResourceView *srvA = nullptr;
        ID3D11ShaderResourceView *srvB = nullptr;
        ID3D11RenderTargetView *rtvA = nullptr;
        ID3D11RenderTargetView *rtvB = nullptr;
        device->CreateShaderResourceView(texA, nullptr, &srvA);
        device->CreateShaderResourceView(texB, nullptr, &srvB);
        device->CreateRenderTargetView(texA, nullptr, &rtvA);
        device->CreateRenderTargetView(texB, nullptr, &rtvB);
        bool good = srvA && srvB && rtvA && rtvB;

        // Second input (tex1) for the two-image kernels (halo, soft layer, original).
        ID3D11Texture2D *texC = nullptr;
        ID3D11ShaderResourceView *srvC = nullptr;
        if (good && aux && !aux->isNull()) {
            if (aux->size() != source.size()
                || (aux->format() != QImage::Format_ARGB32 && aux->format() != QImage::Format_ARGB32_Premultiplied)) {
                good = false;
            } else {
                QImage auxCopy(w, h, aux->format());
                for (int y = 0; y < h; ++y)
                    std::memcpy(auxCopy.scanLine(y), aux->constScanLine(y), size_t(pitch));
                D3D11_SUBRESOURCE_DATA initAux{};
                initAux.pSysMem = auxCopy.constBits();
                initAux.SysMemPitch = UINT(auxCopy.bytesPerLine());
                if (FAILED(device->CreateTexture2D(&td, &initAux, &texC))
                    || FAILED(device->CreateShaderResourceView(texC, nullptr, &srvC)))
                    good = false;
            }
        }

        D3D11_VIEWPORT vp{};
        vp.Width = float(w);
        vp.Height = float(h);
        vp.MaxDepth = 1.0f;
        ID3D11ShaderResourceView *nullSrvs[2] = {nullptr, nullptr};
        for (int pass = 0; good && pass < passes; ++pass) {
            Constants cc = c;
            cc.meta[0] = c.meta[0];
            cc.meta[1] = w;
            cc.meta[2] = h;
            cc.meta[3] = 0;
            if (alternateVertical)
                cc.p[1][0] = float(pass % 2); // horizontal first, then vertical
            context->UpdateSubresource(cb, 0, nullptr, &cc, 0, 0);
            ID3D11RenderTargetView *rtv = (pass % 2 == 0) ? rtvB : rtvA;
            ID3D11ShaderResourceView *srv = (pass % 2 == 0) ? srvA : srvB;
            ID3D11ShaderResourceView *srvs[2] = {srv, srvC};
            context->OMSetRenderTargets(1, &rtv, nullptr);
            context->RSSetViewports(1, &vp);
            context->RSSetState(rs);
            context->IASetInputLayout(nullptr);
            context->IASetPrimitiveTopology(D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
            context->VSSetShader(vs, nullptr, 0);
            context->PSSetShader(ps, nullptr, 0);
            context->PSSetConstantBuffers(0, 1, &cb);
            context->PSSetShaderResources(0, 2, srvs);
            context->Draw(3, 0);
            context->PSSetShaderResources(0, 2, nullSrvs);
            context->OMSetRenderTargets(0, nullptr, nullptr);
        }

        if (good) {
            ID3D11Texture2D *finalTex = (passes % 2 == 0) ? texA : texB;
            D3D11_TEXTURE2D_DESC sd = td;
            sd.Usage = D3D11_USAGE_STAGING;
            sd.BindFlags = 0;
            sd.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
            ID3D11Texture2D *staging = nullptr;
            if (SUCCEEDED(device->CreateTexture2D(&sd, nullptr, &staging))) {
                context->CopyResource(staging, finalTex);
                D3D11_MAPPED_SUBRESOURCE mapped{};
                if (SUCCEEDED(context->Map(staging, 0, D3D11_MAP_READ, 0, &mapped))) {
                    QImage out(w, h, format);
                    for (int y = 0; y < h; ++y)
                        std::memcpy(out.scanLine(y), static_cast<const uchar *>(mapped.pData) + size_t(y) * mapped.RowPitch,
                                    size_t(pitch));
                    context->Unmap(staging, 0);
                    dest = out;
                } else {
                    good = false;
                }
                staging->Release();
            } else {
                good = false;
            }
        }
        if (srvC) srvC->Release();
        if (texC) texC->Release();
        if (srvA) srvA->Release();
        if (srvB) srvB->Release();
        if (rtvA) rtvA->Release();
        if (rtvB) rtvB->Release();
        texA->Release();
        texB->Release();
        return good;
    }
};

Engine *engine()
{
    // Deliberately kept alive for the life of the thread (process): tearing a D3D11 device down
    // during thread/application exit while Qt is destroying windows is a known source of hangs,
    // and the OS reclaims everything when the process ends.
    thread_local Engine *instance = new Engine();
    return instance;
}

float unitf(float x) { return std::clamp(x, 0.0f, 1.0f); }

// The HSV helper of fxcolor.cpp (hue in degrees, saturation and brightness 0..1).
void hsv(double hue, float saturation, float brightness, float out[3])
{
    const auto c = QColor::fromHsvF(float(hue / 360 - std::floor(hue / 360)), unitf(saturation), unitf(brightness));
    out[0] = float(c.redF());
    out[1] = float(c.greenF());
    out[2] = float(c.blueF());
}

} // namespace

bool enabled()
{
    static const bool envOn = qEnvironmentVariable("MOGA_GPU") != QLatin1String("0");
    const int over = g_override.load();
    return over < 0 ? envOn : over == 1;
}

void setEnabled(bool on)
{
    g_override.store(on ? 1 : 0);
}

bool available()
{
    return enabled() && engine() && engine()->ok;
}

QString initError()
{
    return engine() ? engine()->error : QString();
}

QString adapterName()
{
    return engine() && engine()->ok ? engine()->adapter : QString();
}

bool grade(QImage &image, const GradeParams &params)
{
    if (!available() || image.isNull() || image.format() != QImage::Format_ARGB32)
        return false;
    Constants c{};
    c.meta[0] = 0;
    c.p[0][0] = float(params.gain);
    c.p[0][1] = float(params.temperature);
    c.p[0][2] = float(params.tint);
    c.p[0][3] = float(params.contrast);
    c.p[1][0] = float(params.saturation);
    for (int i = 0; i < 3; ++i) {
        c.p[2][i] = float(params.range[0][i]);
        c.p[3][i] = float(params.range[1][i]);
        c.p[4][i] = float(params.range[2][i]);
    }
    QImage out;
    if (!engine()->run(image, out, c, 1, false))
        return false;
    image = out;
    return true;
}

bool boxPass(QImage &image, QImage &result, int radius, bool vertical, bool roundMode)
{
    if (!available() || image.isNull())
        return false;
    // The shader sums 2r+1 taps per pixel; wide kernels are linear-time on the CPU's sliding window,
    // so only the small radii (the ones inside FX chains) go to the card.
    if (radius < 1 || radius > 16)
        return false;
    Constants c{};
    c.meta[0] = 1;
    c.p[0][0] = float(radius);
    c.p[1][0] = vertical ? 1.0f : 0.0f;
    c.p[1][1] = roundMode ? 1.0f : 0.0f;
    QImage out;
    if (!engine()->run(image, out, c, 1, false))
        return false;
    result = out;
    return true;
}

bool blurBox(QImage &blurred, int radius)
{
    if (!available() || blurred.isNull() || radius < 1 || radius > 16)
        return false;
    Constants c{};
    c.meta[0] = 1;
    c.p[0][0] = float(std::clamp(radius, 1, 400));
    c.p[1][1] = 0.0f; // integer division, like blurRGBA
    QImage out;
    if (!engine()->run(blurred, out, c, 6, true))
        return false;
    blurred = out;
    return true;
}

bool color(QImage &image, const QString &kind, const fx::Values &v)
{
    if (!available() || image.isNull())
        return false;
    const auto pct = [&](const char *key) { return float(v.value(QLatin1String(key)) * .01); };
    const float w = float(image.width()), h = float(image.height());
    const float side = std::min(w, h);
    Constants c{};
    c.meta[0] = 0;
    if (kind == QLatin1String("channelShuffle")) {
        c.meta[0] = 10;
        c.p[0][0] = v.value(QStringLiteral("order")) >= .5 ? 1.0f : 0.0f;
    } else if (kind == QLatin1String("roundCorners")) {
        const float r = std::clamp(pct("radius"), 0.f, .5f) * side;
        const float f = std::max(1.f, pct("feather") * side);
        if (!r || side - f <= 2)
            return true; // nothing to draw, as in the CPU path
        c.meta[0] = 11;
        c.p[0][0] = r;
        c.p[0][1] = f;
    } else if (kind == QLatin1String("bleachBypass")) {
        c.meta[0] = 12;
        c.p[0][0] = pct("contrast");
    } else if (kind == QLatin1String("blackWhite")) {
        c.meta[0] = 13;
        c.p[0][0] = pct("contrast");
    } else if (kind == QLatin1String("invert")) {
        c.meta[0] = 14;
    } else if (kind == QLatin1String("channelMixer")) {
        c.meta[0] = 15;
        c.p[0][0] = pct("rr");
        c.p[0][1] = pct("rg");
        c.p[0][2] = pct("rb");
        c.p[1][0] = pct("gr");
        c.p[1][1] = pct("gg");
        c.p[1][2] = pct("gb");
        c.p[2][0] = pct("br");
        c.p[2][1] = pct("bg");
        c.p[2][2] = pct("bb");
    } else if (kind == QLatin1String("duoTone") || kind == QLatin1String("tint")) {
        const bool tint = kind == QLatin1String("tint");
        float a[3], b[3];
        if (tint) {
            hsv(v.value(QStringLiteral("blackHue")), .75f, .14f, a);
            hsv(v.value(QStringLiteral("whiteHue")), .45f, 1.f, b);
        } else {
            hsv(v.value(QStringLiteral("shadow")), .85f, .28f, a);
            hsv(v.value(QStringLiteral("light")), .7f, 1.f, b);
        }
        c.meta[0] = 16;
        c.p[0][0] = a[0];
        c.p[0][1] = a[1];
        c.p[0][2] = a[2];
        c.p[0][3] = tint ? pct("amount") : 1.f;
        c.p[1][0] = b[0];
        c.p[1][1] = b[1];
        c.p[1][2] = b[2];
    } else if (kind == QLatin1String("tritone")) {
        float a[3], b[3], d[3];
        hsv(v.value(QStringLiteral("shadows")), .85f, .22f, a);
        hsv(v.value(QStringLiteral("midtones")), .75f, .62f, b);
        hsv(v.value(QStringLiteral("highlights")), .55f, 1.f, d);
        c.meta[0] = 17;
        c.p[0][0] = a[0];
        c.p[0][1] = a[1];
        c.p[0][2] = a[2];
        c.p[0][3] = pct("blend");
        c.p[1][0] = b[0];
        c.p[1][1] = b[1];
        c.p[1][2] = b[2];
        c.p[2][0] = d[0];
        c.p[2][1] = d[1];
        c.p[2][2] = d[2];
    } else if (kind == QLatin1String("threshold")) {
        c.meta[0] = 18;
        c.p[0][0] = pct("level");
    } else if (kind == QLatin1String("mosaic")) {
        c.meta[0] = 19;
        c.p[0][0] = std::max(2.f, pct("size") * side * .09f);
    } else if (kind == QLatin1String("posterize")) {
        const float n = std::max(1.f, float(std::round(v.value(QStringLiteral("levels")))) - 1.f);
        c.meta[0] = 20;
        c.p[0][0] = n;
    } else if (kind == QLatin1String("unmult")) {
        c.meta[0] = 21;
        c.p[0][0] = pct("boost");
        c.p[0][1] = pct("threshold");
    } else if (kind == QLatin1String("fill")) {
        float f[3];
        hsv(v.value(QStringLiteral("hue")), pct("sat"), pct("bri"), f);
        c.meta[0] = 22;
        c.p[0][0] = f[0];
        c.p[0][1] = f[1];
        c.p[0][2] = f[2];
        c.p[0][3] = pct("opacity");
    } else if (kind == QLatin1String("gradientRamp") || kind == QLatin1String("linearWipe")
               || kind == QLatin1String("venetianBlinds")) {
        const float angle = float(v.value(QStringLiteral("angle")) * std::numbers::pi / 180.);
        const float dx = std::cos(angle), dy = -std::sin(angle);
        if (kind == QLatin1String("gradientRamp")) {
            float a[3], b[3];
            hsv(v.value(QStringLiteral("startHue")), .85f, .9f, a);
            hsv(v.value(QStringLiteral("endHue")), .85f, .9f, b);
            const float sx = w * dx, sy = h * dy;
            const float inv = 1.f / std::max(1.f, sx * sx + sy * sy);
            c.meta[0] = 23;
            c.p[0][0] = a[0];
            c.p[0][1] = a[1];
            c.p[0][2] = a[2];
            c.p[0][3] = pct("blend");
            c.p[1][0] = b[0];
            c.p[1][1] = b[1];
            c.p[1][2] = b[2];
            c.p[2][0] = sx;
            c.p[2][1] = sy;
            c.p[2][2] = inv;
        } else {
            const float done = pct("completion");
            if (done <= .001f)
                return true;
            if (done >= .999f) {
                image.fill(Qt::transparent);
                return true;
            }
            const float pos = (done - .5f) * (std::abs(dx) * w + std::abs(dy) * h);
            const float feather = std::max(1.f, pct("feather") * side * .25f);
            const float period = std::max(4.f, pct("width") * side * .18f);
            c.meta[0] = 24;
            c.p[0][0] = dx;
            c.p[0][1] = dy;
            c.p[0][2] = pos;
            c.p[0][3] = feather;
            c.p[1][0] = period;
            c.p[1][1] = done;
            c.p[1][2] = kind == QLatin1String("venetianBlinds") ? 1.f : 0.f;
        }
    } else {
        return false; // recipes (looks) and anything else: CPU
    }
    QImage out;
    if (!engine()->run(image, out, c, 1, false))
        return false;
    image = out;
    return true;
}

namespace {

bool runOne(QImage &image, Constants c, const QImage *aux = nullptr)
{
    if (!available() || image.isNull())
        return false;
    QImage out;
    if (!engine()->run(image, out, c, 1, false, aux))
        return false;
    image = out;
    return true;
}

} // namespace

bool bloomScreen(QImage &image, const QImage &halo, double gain, int shift)
{
    if (!available() || halo.isNull())
        return false;
    Constants c{};
    c.meta[0] = 30;
    c.p[0][0] = float(gain);
    c.p[0][1] = float(shift);
    return runOne(image, c, &halo);
}

bool highlights(QImage &image, double threshold, double gain)
{
    if (!available())
        return false;
    Constants c{};
    c.meta[0] = 31;
    c.p[0][0] = float(threshold);
    c.p[0][1] = float(gain);
    return runOne(image, c);
}

bool tintScale(QImage &image, const int color[3], double amount)
{
    if (!available())
        return false;
    Constants c{};
    c.meta[0] = 32;
    c.p[0][0] = float(color[0]) / 255.f;
    c.p[0][1] = float(color[1]) / 255.f;
    c.p[0][2] = float(color[2]) / 255.f;
    c.p[0][3] = float(amount);
    return runOne(image, c);
}

bool addScaled(QImage &halo, const QImage &layer, double weight)
{
    if (!available() || layer.isNull())
        return false;
    Constants c{};
    c.meta[0] = 33;
    c.p[0][0] = float(weight);
    return runOne(halo, c, &layer);
}

bool dreamBlur(QImage &image, const QImage &soft, double glow)
{
    if (!available() || soft.isNull())
        return false;
    Constants c{};
    c.meta[0] = 34;
    c.p[0][0] = float(glow);
    return runOne(image, c, &soft);
}

bool lensBlur(QImage &image, const QImage &soft, double focus, double span)
{
    if (!available() || soft.isNull())
        return false;
    Constants c{};
    c.meta[0] = 35;
    c.p[0][0] = float(focus);
    c.p[1][0] = float(span);
    return runOne(image, c, &soft);
}

bool lightWrap(QImage &image, const QImage &soft, const int color[3], double strength)
{
    if (!available() || soft.isNull())
        return false;
    Constants c{};
    c.meta[0] = 36;
    c.p[0][0] = float(color[0]);
    c.p[0][1] = float(color[1]);
    c.p[0][2] = float(color[2]);
    c.p[0][3] = float(strength);
    return runOne(image, c, &soft);
}

bool dropShadow(QImage &image, const QImage &soft, int ox, int oy, double opacity)
{
    if (!available() || soft.isNull())
        return false;
    Constants c{};
    c.meta[0] = 37;
    c.p[0][0] = float(ox);
    c.p[0][1] = float(oy);
    c.p[0][2] = float(opacity);
    return runOne(image, c, &soft);
}

bool lightSweep(QImage &image, double dx, double dy, double center, double width, double strength)
{
    if (!available())
        return false;
    Constants c{};
    c.meta[0] = 38;
    c.p[0][0] = float(dx);
    c.p[0][1] = float(dy);
    c.p[0][2] = float(center);
    c.p[0][3] = float(width);
    c.p[1][0] = float(strength);
    return runOne(image, c);
}

bool lensFlare(QImage &image, double cx, double cy, double sun, double brightness, const int color[3])
{
    if (!available())
        return false;
    Constants c{};
    c.meta[0] = 39;
    c.p[0][0] = float(cx);
    c.p[0][1] = float(cy);
    c.p[0][2] = float(sun);
    c.p[0][3] = float(brightness);
    c.p[1][0] = float(color[0]);
    c.p[1][1] = float(color[1]);
    c.p[1][2] = float(color[2]);
    return runOne(image, c);
}

bool sharpen(QImage &image, const QImage &soft, double amount, double levels)
{
    if (!available() || soft.isNull())
        return false;
    Constants c{};
    c.meta[0] = 40;
    c.p[0][0] = float(amount);
    c.p[0][1] = float(levels);
    return runOne(image, c, &soft);
}

bool embossEdge(QImage &image, int variant, double k, double strength, const int color[3])
{
    if (!available())
        return false;
    Constants c{};
    c.meta[0] = 41;
    c.p[0][0] = float(variant);
    c.p[0][1] = float(k);
    c.p[0][2] = float(strength);
    c.p[1][0] = float(color[0]);
    c.p[1][1] = float(color[1]);
    c.p[1][2] = float(color[2]);
    return runOne(image, c);
}

bool neonFinal(QImage &image, const QImage &original)
{
    if (!available() || original.isNull())
        return false;
    Constants c{};
    c.meta[0] = 42;
    return runOne(image, c, &original);
}

bool rays(QImage &image, bool linear, double dx, double dy, double cx, double cy, double side,
          double distance, int n, double strength, bool raysMode)
{
    if (!available())
        return false;
    Constants c{};
    c.meta[0] = 43;
    c.p[0][0] = linear ? 1.f : 0.f;
    c.p[0][1] = float(dx);
    c.p[0][2] = float(dy);
    c.p[1][0] = float(cx);
    c.p[1][1] = float(cy);
    c.p[1][2] = float(side);
    c.p[1][3] = float(distance);
    c.p[2][0] = float(n);
    c.p[2][1] = float(strength);
    c.p[2][2] = raysMode ? 1.f : 0.f;
    return runOne(image, c);
}

} // namespace moga::gpu

#else // not Windows

namespace moga::gpu {
bool enabled() { return false; }
void setEnabled(bool) {}
bool available() { return false; }
QString adapterName() { return {}; }
QString initError() { return {}; }
bool grade(QImage &, const GradeParams &) { return false; }
bool boxPass(QImage &, QImage &, int, bool, bool) { return false; }
bool blurBox(QImage &, int) { return false; }
bool color(QImage &, const QString &, const fx::Values &) { return false; }
bool bloomScreen(QImage &, const QImage &, double, int) { return false; }
bool highlights(QImage &, double, double) { return false; }
bool tintScale(QImage &, const int[3], double) { return false; }
bool addScaled(QImage &, const QImage &, double) { return false; }
bool dreamBlur(QImage &, const QImage &, double) { return false; }
bool lensBlur(QImage &, const QImage &, double, double) { return false; }
bool lightWrap(QImage &, const QImage &, const int[3], double) { return false; }
bool dropShadow(QImage &, const QImage &, int, int, double) { return false; }
bool lightSweep(QImage &, double, double, double, double, double) { return false; }
bool lensFlare(QImage &, double, double, double, double, const int[3]) { return false; }
bool sharpen(QImage &, const QImage &, double, double) { return false; }
bool embossEdge(QImage &, int, double, double, const int[3]) { return false; }
bool neonFinal(QImage &, const QImage &) { return false; }
bool rays(QImage &, bool, double, double, double, double, double, double, int, double, bool) { return false; }
} // namespace moga::gpu

#endif
