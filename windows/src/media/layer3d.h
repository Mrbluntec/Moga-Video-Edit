#pragma once

// Pure 3D layer maths for the CPU compositor. World: origin at the centre of the frame, X right,
// Y down, Z away from the viewer, in pixels of the canvas. Euler order is After Effects' (X, then Y,
// then Z). Rotation matrices follow Model/Transform3D.swift on the Mac (itself from Deathcore
// Studio's core/timeline/transform3d.h).

#include <QJsonObject>
#include <QRectF>
#include <QSizeF>
#include <QString>
#include <QTransform>

#include <algorithm>
#include <array>
#include <cmath>
#include <optional>
#include <vector>

namespace moga::l3d {

constexpr double kDeg = 3.14159265358979323846 / 180.0;

struct Vec3 {
    double x = 0, y = 0, z = 0;
};
inline Vec3 operator+(Vec3 a, Vec3 b) { return {a.x + b.x, a.y + b.y, a.z + b.z}; }
inline Vec3 operator-(Vec3 a, Vec3 b) { return {a.x - b.x, a.y - b.y, a.z - b.z}; }
inline Vec3 operator*(Vec3 a, double s) { return {a.x * s, a.y * s, a.z * s}; }
inline double dot(Vec3 a, Vec3 b) { return a.x * b.x + a.y * b.y + a.z * b.z; }
inline double length(Vec3 a) { return std::sqrt(dot(a, a)); }
inline Vec3 cross(Vec3 a, Vec3 b) { return {a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x}; }
inline Vec3 normalized(Vec3 a)
{
    const double l = length(a);
    return l > 1e-9 ? a * (1 / l) : Vec3{0, 0, 1};
}

// 4x4, column-major like GLSL: m[column * 4 + row]. M * v takes the point on the right.
struct Mat4 {
    std::array<double, 16> m{1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1};
    double &at(int col, int row) { return m[size_t(col * 4 + row)]; }
    double at(int col, int row) const { return m[size_t(col * 4 + row)]; }
};

inline Mat4 operator*(const Mat4 &a, const Mat4 &b) // applies b first
{
    Mat4 r;
    for (int c = 0; c < 4; ++c)
        for (int row = 0; row < 4; ++row) {
            double s = 0;
            for (int k = 0; k < 4; ++k)
                s += a.at(k, row) * b.at(c, k);
            r.at(c, row) = s;
        }
    return r;
}
inline Mat4 translation(double x, double y, double z)
{
    Mat4 r;
    r.at(3, 0) = x;
    r.at(3, 1) = y;
    r.at(3, 2) = z;
    return r;
}
inline Mat4 scaling(double x, double y, double z)
{
    Mat4 r;
    r.at(0, 0) = x;
    r.at(1, 1) = y;
    r.at(2, 2) = z;
    return r;
}
inline Mat4 rotX(double rad)
{
    Mat4 r;
    const double c = std::cos(rad), s = std::sin(rad);
    r.at(1, 1) = c; r.at(2, 1) = -s;
    r.at(1, 2) = s; r.at(2, 2) = c;
    return r;
}
inline Mat4 rotY(double rad)
{
    Mat4 r;
    const double c = std::cos(rad), s = std::sin(rad);
    r.at(0, 0) = c; r.at(2, 0) = s;
    r.at(0, 2) = -s; r.at(2, 2) = c;
    return r;
}
inline Mat4 rotZ(double rad)
{
    Mat4 r;
    const double c = std::cos(rad), s = std::sin(rad);
    r.at(0, 0) = c; r.at(1, 0) = -s;
    r.at(0, 1) = s; r.at(1, 1) = c;
    return r;
}
// X first, then Y, then Z (After Effects' order).
inline Mat4 euler(double rxDeg, double ryDeg, double rzDeg) { return rotZ(rzDeg * kDeg) * rotY(ryDeg * kDeg) * rotX(rxDeg * kDeg); }
inline Vec3 point(const Mat4 &m, Vec3 p)
{
    return {m.at(0, 0) * p.x + m.at(1, 0) * p.y + m.at(2, 0) * p.z + m.at(3, 0),
            m.at(0, 1) * p.x + m.at(1, 1) * p.y + m.at(2, 1) * p.z + m.at(3, 1),
            m.at(0, 2) * p.x + m.at(1, 2) * p.y + m.at(2, 2) * p.z + m.at(3, 2)};
}
inline Vec3 direction(const Mat4 &m, Vec3 p) { return point(m, p) - Vec3{m.at(3, 0), m.at(3, 1), m.at(3, 2)}; }

// One step of a layer's chain, in the space of its parent: position (x, y as fractions of the frame,
// z in pixels), anchor (fractions of the frame, z in pixels), uniform scale and orientation in degrees.
struct Local {
    double x = 0, y = 0, z = 0;
    double anchorX = 0, anchorY = 0, anchorZ = 0;
    double scale = 1;
    double rotX = 0, rotY = 0, rotZ = 0;
};
inline Mat4 localMatrix(const Local &l, double width, double height)
{
    const double ax = l.anchorX * width, ay = l.anchorY * height;
    return translation(l.x * width + ax, l.y * height + ay, l.z + l.anchorZ)
         * euler(l.rotX, l.rotY, l.rotZ) * scaling(l.scale, l.scale, 1)
         * translation(-ax, -ay, -l.anchorZ);
}

// A camera: where it is and how it looks. `right`, `down` and `forward` are world directions.
struct Camera {
    Vec3 position;
    Vec3 right{1, 0, 0}, down{0, 1, 0}, forward{0, 0, 1};
    double fovY = 50; // degrees
    bool active = false;
    // Depth of field (the Mac's Camera3D: dofEnabled, dofFocus, dofAperture, dofBlur, autoFocusPOI).
    bool dofEnabled = false;
    double dofFocus = 1000, dofAperture = 25, dofBlur = 100;
    bool autoFocusPOI = false;
    double focusDistance = 0; // camera to its point of interest (cameraFrom fills it)
    // Scene effects of the camera (Mac Camera3D / Model3DRenderer): bloom on the bright parts (0...100,
    // 0 = off) starting at `bloomThreshold` (0...100), and ambient occlusion (0...100, 0 = off).
    double bloom = 0, bloomThreshold = 70, ambientOcclusion = 0;
    // Camera3D.circleOfConfusion: the blur diameter (canvas pixels) of a layer `z` away, on the focus
    // plane. 0 when DoF is off or the focus is not in front of the camera.
    double circleOfConfusion(double z) const
    {
        if (!dofEnabled || z <= 1e-3)
            return 0;
        const double focus = autoFocusPOI ? std::max(1.0, focusDistance) : dofFocus;
        if (focus <= 0)
            return 0;
        return std::max(0.0, dofAperture) * std::abs(z - focus) / z * std::max(0.0, dofBlur) / 100.0;
    }
};

// The camera every 3D layer sees when no camera layer exists: 1 world pixel is 1 canvas pixel at z = 0.
inline Camera defaultCamera(double height, double fovY = 50)
{
    Camera c;
    c.fovY = std::clamp(fovY, 5.0, 160.0);
    c.position = {0, 0, -(height / 2) / std::tan(c.fovY * 0.5 * kDeg)};
    return c;
}

// From a camera3D object (keys as on the Mac: posX.., poiX.., rotX.., fov, twoNode). Two-Node aims at the
// point of interest and then adds the orientation; One-Node only has the orientation.
inline Camera cameraFrom(const QJsonObject &o, double height)
{
    Camera c;
    c.active = true;
    c.fovY = std::clamp(o.value("fov").toDouble(50), 5.0, 160.0);
    c.position = {o.value("posX").toDouble(), o.value("posY").toDouble(), o.value("posZ").toDouble(-1000)};
    Vec3 right{1, 0, 0}, down{0, 1, 0}, forward{0, 0, 1};
    const bool twoNode = o.contains("twoNode") ? o.value("twoNode").toBool(true) : true;
    if (twoNode) {
        const Vec3 poi{o.value("poiX").toDouble(), o.value("poiY").toDouble(), o.value("poiZ").toDouble()};
        const Vec3 to = poi - c.position;
        if (length(to) > 1e-6) {
            forward = normalized(to);
            Vec3 r = cross(Vec3{0, 1, 0}, forward);
            if (length(r) < 1e-6)
                r = Vec3{1, 0, 0}; // looking straight along Y
            right = normalized(r);
            down = cross(forward, right);
        }
    }
    // The orientation turns the camera about its own axes: B' = B * R.
    const Mat4 r = euler(o.value("rotX").toDouble(), o.value("rotY").toDouble(), o.value("rotZ").toDouble());
    const auto turn = [&](int col) {
        return right * r.at(col, 0) + down * r.at(col, 1) + forward * r.at(col, 2);
    };
    c.right = normalized(turn(0));
    c.down = normalized(turn(1));
    c.forward = normalized(turn(2));
    c.dofEnabled = o.value("dofEnabled").toBool();
    c.dofFocus = o.value("dofFocus").toDouble(1000);
    c.dofAperture = o.value("dofAperture").toDouble(25);
    c.dofBlur = o.value("dofBlur").toDouble(100);
    c.bloom = o.value("bloom").toDouble(0);
    c.bloomThreshold = o.value("bloomThreshold").toDouble(70);
    c.ambientOcclusion = o.value("ambientOcclusion").toDouble(0);
    // Mac: the focus follows the point of interest only on a Two-Node camera with Auto-Focus POI on.
    c.autoFocusPOI = twoNode && o.value("autoFocusPOI").toBool();
    const Vec3 poi{o.value("poiX").toDouble(), o.value("poiY").toDouble(), o.value("poiZ").toDouble()};
    c.focusDistance = length(poi - c.position);
    (void)height;
    return c;
}

// The viewer's 3D inspection camera (Mac Transform3D.swift: Viewport3DView + Viewport3DState): the
// camera the preview is drawn through while the person looks at the scene from outside. Preview
// only: the export never sees it. Angles in degrees, distance and pan in canvas pixels.
enum class Inspect { Active, Orbit, Front, Top, Left, Right };

struct InspectState {
    Inspect view = Inspect::Active;
    double yaw = -28, pitch = 18, distance = 1400, panX = 0, panY = 0;
};

inline Camera inspectionCamera(const InspectState &s, double canvasHeight)
{
    Camera c;
    c.active = true;
    c.fovY = 45;
    const double d = std::max(120.0, s.distance);
    const auto from = [canvasHeight](double px, double py, double pz, double tx, double ty, double tz) {
        const QJsonObject o{{"posX", px}, {"posY", py}, {"posZ", pz}, {"poiX", tx}, {"poiY", ty}, {"poiZ", tz},
                            {"fov", 45}, {"twoNode", true}};
        return cameraFrom(o, canvasHeight);
    };
    switch (s.view) {
    case Inspect::Active:
        return c; // the caller draws through the composition's own camera
    case Inspect::Orbit: {
        const double yr = s.yaw * kDeg, pr = s.pitch * kDeg;
        return from(s.panX + d * std::cos(pr) * std::sin(yr), s.panY + d * std::sin(pr),
                    -d * std::cos(pr) * std::cos(yr), s.panX, s.panY, 0);
    }
    case Inspect::Front: return from(s.panX, s.panY, -d, s.panX, s.panY, 0);
    case Inspect::Top: return from(s.panX, d, s.panY - 1, s.panX, 0, s.panY);
    case Inspect::Left: return from(-d, s.panY, s.panX, 0, s.panY, s.panX);
    case Inspect::Right: return from(d, s.panY, s.panX, 0, s.panY, s.panX);
    }
    return c;
}

// Positions, depths and lens distances are stored in project pixels; a smaller canvas (the preview) draws
// the same view with all of them `k` times as large (Mac unitScale).
inline Camera scaled(Camera c, double k)
{
    c.position = c.position * k;
    c.dofFocus *= k;
    c.dofAperture *= k;
    c.focusDistance *= k;
    return c;
}

// A triangle cut by a plane: what is left on the side where `distance` is positive, as a fan of up to
// four corners. `between(a, b, t)` interpolates two corners.
template <class V>
struct Clipped {
    std::array<V, 4> v;
    int count = 0;
};
template <class V, class Distance, class Between>
Clipped<V> clipNear(const V (&tri)[3], const Distance &distance, const Between &between)
{
    Clipped<V> out;
    for (int i = 0; i < 3; ++i) {
        const V &a = tri[i], &b = tri[(i + 1) % 3];
        const double da = distance(a), db = distance(b);
        if (da >= 0)
            out.v[size_t(out.count++)] = a;
        if ((da >= 0) != (db >= 0))
            out.v[size_t(out.count++)] = between(a, b, da / (da - db));
    }
    return out;
}

// Distance of a world point along the camera's view direction (what orders layers: larger = farther).
inline double depthOf(const Camera &cam, Vec3 p) { return dot(p - cam.position, cam.forward); }

// Where a world point lands in the frame, as fractions of it; empty when it is behind the camera.
inline std::optional<QPointF> screenFraction(Vec3 p, const Camera &cam, QSizeF canvas)
{
    const Vec3 d = p - cam.position;
    const double depth = dot(d, cam.forward);
    if (depth < 1.0)
        return std::nullopt;
    const double f = (canvas.height() / 2) / std::tan(cam.fovY * 0.5 * kDeg);
    return QPointF(0.5 + f * dot(d, cam.right) / depth / canvas.width(), 0.5 + f * dot(d, cam.down) / depth / canvas.height());
}

// The 3x3 that sends a canvas pixel of the layer's own plane (its picture drawn at the unmoved place)
// to the screen: perspective of `model` through `cam`. Null when any corner of `plane` is behind the
// camera (nothing sensible to draw).
inline std::optional<QTransform> projection(const Mat4 &model, const Camera &cam, QSizeF canvas, const QRectF &plane)
{
    const double f = (canvas.height() / 2) / std::tan(cam.fovY * 0.5 * kDeg);
    const double hw = canvas.width() / 2, hh = canvas.height() / 2;
    // The plane point (lx, ly) relative to the frame centre becomes world u*lx + v*ly + p.
    const Vec3 u = direction(model, {1, 0, 0}), v = direction(model, {0, 1, 0});
    const Vec3 p = point(model, {0, 0, 0}) - cam.position;
    const double near = 1.0;
    const QPointF corners[] = {plane.topLeft(), plane.topRight(), plane.bottomLeft(), plane.bottomRight()};
    for (const QPointF &c : corners) {
        const double lx = c.x() - hw, ly = c.y() - hh;
        if (dot(u * lx + v * ly + p, cam.forward) < near)
            return std::nullopt;
    }
    // rows of [Xn; Yn; Wn] over (lx, ly, 1)
    const double wx = dot(u, cam.forward), wy = dot(v, cam.forward), w0 = dot(p, cam.forward);
    const double xx = f * dot(u, cam.right) + hw * wx, xy = f * dot(v, cam.right) + hw * wy, x0 = f * dot(p, cam.right) + hw * w0;
    const double yx = f * dot(u, cam.down) + hh * wx, yy = f * dot(v, cam.down) + hh * wy, y0 = f * dot(p, cam.down) + hh * w0;
    // Pixel (px, py) = (lx + hw, ly + hh): fold that shift into the last column.
    const double X0 = x0 - xx * hw - xy * hh, Y0 = y0 - yx * hw - yy * hh, W0 = w0 - wx * hw - wy * hh;
    // Normalised so that a layer that is not turned or moved in depth is a plain 2D transform (m33 = 1).
    return QTransform(xx / W0, yx / W0, wx / W0, xy / W0, yy / W0, wy / W0, X0 / W0, Y0 / W0, 1.0);
}

// ---- Lights -----------------------------------------------------------------------------------------

struct Light {
    QString id;                             // the light layer's id; empty for the composition's own light
    QString kind = QStringLiteral("point"); // point, spot, directional, ambient
    Vec3 position{400, -400, -800}, target;
    double r = 1, g = 1, b = 1;
    double intensity = 1, ambient = 0.35, specular = 0.25, shininess = 32;
    double cone = 60, feather = 50;
    QString falloff = QStringLiteral("none");
    double falloffRadius = 500, falloffDistance = 1000;
    bool castsShadows = false; // spot and directional only (media/shadow3d)
    double darkness = 0.85;    // how much of this light a shadow takes away, 0...1
};

struct Shading {
    double dr = 1, dg = 1, db = 1; // diffuse multiplier per channel
    double sr = 0, sg = 0, sb = 0; // specular, added (premultiplied by alpha)
};

// Material options of a 3D layer (Mac Layer3D: matAmbient, matDiffuse, matSpecular, matShininess, and
// the PBR pair matMetal / matRough; acceptsLights). The Mac defaults every multiplier to 1 and calls
// the layer PBR when either PBR number is set.
struct Material {
    double ambient = 1, diffuse = 1, specular = 1, shininess = 1;
    std::optional<double> metal, rough;
    bool acceptsLights = true;
    bool isPBR() const { return metal.has_value() || rough.has_value(); }
};

inline Material materialOf(const QJsonObject &layer3D)
{
    Material m;
    m.ambient = layer3D.value("matAmbient").toDouble(1.0);
    m.diffuse = layer3D.value("matDiffuse").toDouble(1.0);
    m.specular = layer3D.value("matSpecular").toDouble(1.0);
    m.shininess = layer3D.value("matShininess").toDouble(1.0);
    if (layer3D.contains("matMetal"))
        m.metal = layer3D.value("matMetal").toDouble();
    if (layer3D.contains("matRough"))
        m.rough = layer3D.value("matRough").toDouble();
    m.acceptsLights = layer3D.value("acceptsLights").toBool(true);
    return m;
}

// What `lights` do to a surface point with normal `n` at world position `p`, seen from `eye`: diffuse
// Lambert, specular Blinn-Phong, lit from both sides (the normal turns toward the eye). Shared by the
// flat layers (shade), the .moga3d mesh faces and the extruded sides (media/primitives.cpp). `mat`
// carries the layer's material options (Mac Light3DData.compositeShading): the multipliers scale the
// ambient, diffuse and specular terms, `shininess` multiplies the exponent, and with the PBR pair
// set the metalness lowers the diffuse light (an environment floor keeps metal from going black) and
// the roughness spreads the highlight (exponent 2/rough^4 - 2).
// `hidden` is a light that does not reach the point (it only keeps its ambient part); -1 is none.
inline Shading shadeAt(const std::vector<Light> &lights, Vec3 n, Vec3 p, Vec3 eye,
                       const Material &mat = Material{}, int hidden = -1)
{
    Shading out;
    if (lights.empty() || !mat.acceptsLights)
        return out;
    n = normalized(n);
    const Vec3 view = normalized(eye - p);
    if (dot(n, view) < 0)
        n = n * -1;
    const bool pbr = mat.isPBR();
    const double metal = pbr ? std::clamp(mat.metal.value_or(0.0), 0.0, 1.0) : 0.0;
    const double rough = pbr ? std::clamp(mat.rough.value_or(0.35), 0.02, 1.0) : 0.5;
    const double mShin = std::max(0.1, mat.shininess);
    double dr = 0, dg = 0, db = 0, sr = 0, sg = 0, sb = 0;
    for (const Light &l : lights) {
        const double inten = std::max(0.0, l.intensity);
        const double amb = std::clamp(l.ambient, 0.0, 1.0);
        if (l.kind == QLatin1String("ambient")) {
            const double a = inten * mat.ambient;
            dr += l.r * a; dg += l.g * a; db += l.b * a;
            continue;
        }
        dr += l.r * amb * 0.5 * mat.ambient; dg += l.g * amb * 0.5 * mat.ambient; db += l.b * amb * 0.5 * mat.ambient;
        if (hidden >= 0 && &l == &lights[size_t(hidden)])
            continue;
        Vec3 to = l.kind == QLatin1String("directional") ? l.position - l.target : l.position - p;
        const double dist = length(to);
        to = normalized(to);
        double atten = 1;
        if (l.kind != QLatin1String("directional") && l.falloff != QLatin1String("none") && dist > l.falloffRadius) {
            const double x = (dist - l.falloffRadius) / std::max(1.0, l.falloffDistance);
            if (l.falloff == QLatin1String("smooth")) {
                const double t = std::min(1.0, x);
                atten = 1 - t * t * (3 - 2 * t);
            } else {
                atten = 1 / (1 + x * x);
            }
        }
        double spot = 1;
        if (l.kind == QLatin1String("spot")) {
            const Vec3 dir = normalized(l.target - l.position);
            const double cosA = dot(to * -1, dir);
            const double half = std::clamp(l.cone, 2.0, 175.0) * 0.5 * kDeg;
            const double feather = std::clamp(l.feather, 0.0, 100.0) / 100;
            const double cosOuter = std::cos(half), cosInner = std::cos(half * std::max(0.01, 1 - feather));
            if (cosA <= cosOuter)
                spot = 0;
            else if (cosA < cosInner) {
                const double t = (cosA - cosOuter) / std::max(1e-5, cosInner - cosOuter);
                spot = t * t * (3 - 2 * t);
            }
        }
        const double ndotl = std::max(0.0, dot(n, to)) * spot * atten;
        const double diff = (1 - amb * 0.5) * inten * ndotl * mat.diffuse * (pbr ? 1.0 - metal : 1.0);
        dr += l.r * diff; dg += l.g * diff; db += l.b * diff;
        const double spec = std::clamp(l.specular, 0.0, 2.0) * mat.specular * (pbr ? 1.0 + 2.0 * metal : 1.0);
        if (ndotl > 0 && spec > 0 && inten > 0) {
            const Vec3 h = normalized(to + view);
            const double exponent = pbr ? std::clamp(2.0 / (rough * rough * rough * rough) - 2.0, 1.0, 256.0)
                                        : std::clamp(l.shininess * mShin, 1.0, 256.0);
            const double s = spec * inten * spot * atten * std::pow(std::max(0.0, dot(n, h)), exponent);
            sr += l.r * s; sg += l.g * s; sb += l.b * s;
        }
    }
    // A metal with no studio environment to reflect would go dark: a soft floor stands in for it.
    if (pbr && metal > 0) {
        const double env = 0.35 * metal;
        dr += env; dg += env; db += env;
    }
    out.dr = std::max(0.02, dr);
    out.dg = std::max(0.02, dg);
    out.db = std::max(0.02, db);
    out.sr = sr; out.sg = sg; out.sb = sb;
    return out;
}

// What `lights` do to a flat layer with the world matrix `model`, seen from `eye`. Diffuse is Lambert
// per layer (one normal), specular Blinn-Phong; the layer is lit from both sides.
inline Shading shade(const std::vector<Light> &lights, const Mat4 &model, Vec3 eye,
                     const Material &mat = Material{})
{
    if (lights.empty() || !mat.acceptsLights)
        return Shading{};
    const Vec3 n = normalized(cross(direction(model, {1, 0, 0}), direction(model, {0, 1, 0})));
    return shadeAt(lights, n, point(model, {0, 0, 0}), eye, mat);
}

} // namespace moga::l3d
