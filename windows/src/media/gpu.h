#pragma once

// GPU acceleration of the frame pipeline (Direct3D 11 on Windows; no-op elsewhere).
//
// The compositor stays portable QImage so every feature has a CPU path, but the hot pixel work —
// the colour grade of every layer, the box/gaussian blurs behind glow, deep glow, bloom and depth of
// field, and the per-pixel colour effects — runs on the graphics card through a small shader library
// (one HLSL file compiled at startup, one draw call per pass over a full-screen triangle).
//
// Every function falls back transparently to the CPU implementation when there is no GPU, the device
// is lost, or MOGA_GPU=0 is set. The shaders mirror the CPU maths bit for bit (byte-space rounding and
// clamping included) so the renderer is identical whether the card is used or not.

#include "fxkernels.h"

#include <QImage>
#include <QString>
#include <QStringList>
#include <span>

namespace moga::gpu {

// True when a hardware D3D11 device is alive on this thread and acceleration is enabled.
bool available();
// Hardware adapter in use (for the Info panel / MCP); empty when CPU only.
QString adapterName();
// Why the pipeline could not be built although the card is there; empty when it works or there is no card.
QString initError();
// Force CPU (MOGA_GPU=0 in the environment, or a manual switch); passing true re-enables when possible.
void setEnabled(bool on);
bool enabled();

// Grade of a straight ARGB32 image (renderer.cpp Grade::apply), in place. `gain`, `temperature`,
// `tint`, `contrast`, `saturation`, `range[3][3]` (shadows, midtones, highlights x rgb).
struct GradeParams {
    double gain = 1, temperature = 0, tint = 0, contrast = 1, saturation = 1;
    double range[3][3] = {};
};
bool grade(QImage &image, const GradeParams &params);

// A chain of separable box passes in one trip to the card, with fxlight's Pixel::rgba rounding
// (channels clamped to the alpha, +0.5). Zero radii are skipped. Returns false on CPU fallback,
// leaving the image untouched.
struct BoxStep {
    int radius = 0;
    bool vertical = false;
};
bool boxPasses(QImage &image, std::span<const BoxStep> boxes);

// Three box passes each way, the Gaussian approximation of renderer.cpp blurRGBA, in place.
bool blurBox(QImage &blurred, int radius);

// Per-pixel colour effects of fxcolor.cpp (same kinds; false means "not handled, use the CPU").
bool color(QImage &image, const QString &kind, const fx::Values &values);

// --- fxlight.cpp pixel kernels (premultiplied 0..255 space, rounded and clamped to alpha) ----------
// screen-combine of `image` with a halo (glow/deepGlow): optional red/blue shift for chroma.
bool bloomScreen(QImage &image, const QImage &halo, double gain, int shift);
// Bright-pass: (c - threshold * a) * gain clamped to 0..a.
bool highlights(QImage &image, double threshold, double gain);
// Colour scaling of a premultiplied image: c * (1 + (tint - 1) * amount).
bool tintScale(QImage &image, const int color[3], double amount);
// halo += layer * weight.
bool addScaled(QImage &halo, const QImage &layer, double weight);
// dreamBlur combine: screen(p * 0.45 + soft * 0.55, soft * glow).
bool dreamBlur(QImage &image, const QImage &soft, double glow);
// lensBlur combine: p + (soft - p) * clamp((d - focus) / span).
bool lensBlur(QImage &image, const QImage &soft, double focus, double span);
// lightWrap: lit rim from the blurred alpha, tinted with `color` (0..255).
bool lightWrap(QImage &image, const QImage &soft, const int color[3], double strength);
// dropShadow: alpha lift from the shifted blurred alpha.
bool dropShadow(QImage &image, const QImage &soft, int ox, int oy, double opacity);
// lightSweep: moving band of light in direction (dx, dy).
bool lightSweep(QImage &image, double dx, double dy, double center, double width, double strength);
// lensFlare: radial rays + glow at (cx, cy).
bool lensFlare(QImage &image, double cx, double cy, double sun, double brightness, const int color[3]);
// sharpen / unsharp / brush: p + (p - soft) * amount, optional posterize to `levels`.
bool sharpen(QImage &image, const QImage &soft, double amount, double levels);
// emboss (variant 0), edgeDetect (1), neonOutline (2): 3x3 gradient on the source.
bool embossEdge(QImage &image, int variant, double k, double strength, const int color[3]);
// neonOutline tail: screen(original * 0.22, image).
bool neonFinal(QImage &image, const QImage &original);
// Directional / radial blur / light rays: average of 2n+1 samples along the direction.
bool rays(QImage &image, bool linear, double dx, double dy, double cx, double cy, double side,
          double distance, int n, double strength, bool raysMode);

} // namespace moga::gpu
