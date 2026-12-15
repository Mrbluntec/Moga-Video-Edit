// Portions derived from Deathcore Studio (AGPL-3.0).
#include "tracking/planar_tracker.h"

#include <algorithm>
#include <cmath>

namespace moga::tracking {
namespace {

// Un generador congruencial lineal: el RANSAC tiene que ser DETERMINISTA
// (la misma entrada da la misma salida), así que no se usa rand() ✓.
class Rng {
public:
    explicit Rng(unsigned seed) : state_(seed ? seed : 1u) {}
    unsigned next() {
        state_ = state_ * 1664525u + 1013904223u;
        return state_ >> 8;
    }
    // Un entero en [0, n).
    int below(int n) { return n <= 0 ? 0 : static_cast<int>(next() % static_cast<unsigned>(n)); }

private:
    unsigned state_;
};

// Resuelve un sistema lineal denso por eliminación de Gauss con pivoteo
// parcial. `a` es n×n (por filas) y `b` es el lado derecho; la solución
// vuelve en `x`.
//
// Devuelve false si la matriz es singular (un pivote nulo) ✓.
bool solveLinear(std::vector<std::vector<double>>& a, std::vector<double>& b, std::vector<double>& x) {
    const int n = static_cast<int>(b.size());
    x.assign(static_cast<size_t>(n), 0.0);
    for (int col = 0; col < n; ++col) {
        // Pivoteo: la fila con el mayor valor absoluto en esta columna ✓.
        int pivot = col;
        double best = std::fabs(a[static_cast<size_t>(col)][static_cast<size_t>(col)]);
        for (int r = col + 1; r < n; ++r) {
            const double v = std::fabs(a[static_cast<size_t>(r)][static_cast<size_t>(col)]);
            if (v > best) {
                best = v;
                pivot = r;
            }
        }
        if (best < 1e-12) return false; // singular: no hay solución única
        if (pivot != col) {
            std::swap(a[static_cast<size_t>(col)], a[static_cast<size_t>(pivot)]);
            std::swap(b[static_cast<size_t>(col)], b[static_cast<size_t>(pivot)]);
        }
        const double d = a[static_cast<size_t>(col)][static_cast<size_t>(col)];
        for (int r = col + 1; r < n; ++r) {
            const double factor = a[static_cast<size_t>(r)][static_cast<size_t>(col)] / d;
            if (factor == 0.0) continue;
            for (int c = col; c < n; ++c) {
                a[static_cast<size_t>(r)][static_cast<size_t>(c)] -= factor * a[static_cast<size_t>(col)][static_cast<size_t>(c)];
            }
            b[static_cast<size_t>(r)] -= factor * b[static_cast<size_t>(col)];
        }
    }
    for (int r = n - 1; r >= 0; --r) {
        double sum = b[static_cast<size_t>(r)];
        for (int c = r + 1; c < n; ++c) {
            sum -= a[static_cast<size_t>(r)][static_cast<size_t>(c)] * x[static_cast<size_t>(c)];
        }
        x[static_cast<size_t>(r)] = sum / a[static_cast<size_t>(r)][static_cast<size_t>(r)];
    }
    return true;
}

// La nube de puntos normalizada de Hartley: se centra en su media y se escala
// para que la distancia media al centro sea √2. Con eso, el sistema de la
// homografía queda bien condicionado (si no, los puntos agrupados en una
// esquina dan una solución numéricamente inestable) ✓.
struct Normalization {
    double meanX = 0, meanY = 0;
    double scale = 1;
};

Normalization computeNormalization(const std::vector<std::pair<double, double>>& pts) {
    Normalization n;
    if (pts.empty()) return n;
    double sx = 0, sy = 0;
    for (const auto& p : pts) {
        sx += p.first;
        sy += p.second;
    }
    n.meanX = sx / static_cast<double>(pts.size());
    n.meanY = sy / static_cast<double>(pts.size());
    double dist = 0;
    for (const auto& p : pts) {
        const double dx = p.first - n.meanX;
        const double dy = p.second - n.meanY;
        dist += std::sqrt(dx * dx + dy * dy);
    }
    dist /= static_cast<double>(pts.size());
    if (dist > 1e-12) n.scale = std::sqrt(2.0) / dist;
    return n;
}

void applyNormalization(const Normalization& n, double x, double y, double& outX, double& outY) {
    outX = (x - n.meanX) * n.scale;
    outY = (y - n.meanY) * n.scale;
}

void composeHomography(const Homography& a, const Homography& b, Homography& out) {
    double tmp[9];
    for (int r = 0; r < 3; ++r) {
        for (int c = 0; c < 3; ++c) {
            double sum = 0;
            for (int k = 0; k < 3; ++k) sum += a.h[r * 3 + k] * b.h[k * 3 + c];
            tmp[r * 3 + c] = sum;
        }
    }
    for (int i = 0; i < 9; ++i) out.h[i] = tmp[i];
}

// La descomposición de una homografía en una SIMILITUD (escala + giro +
// traslación): la mejor de esas que la explica.
//
// Hace falta para la estabilización: la trayectoria de la cámara se suaviza
// en el espacio de la similaridad (escala, giro, traslación) y no
// promediando matrices de homografía —promediarlas no da una transformación, y
// puede dejar de ser invertible— ✓.
//
// LA FORMULACIÓN COMPLEJA: una similitud es multiplicar por un número
// complejo a = s·e^{iθ} (y sumar una traslación). El ajuste por mínimos
// cuadrados tiene solución cerrada:
//
//     a = Σ conj(pₖ)·qₖ / Σ |pₖ|²      (con las nubes centradas)
//
// Se eligió esta formulación y no la de la covarianza (Umeyama) porque esta
// última no puede determinar la escala cuando no hay rotación: con una
// traslación pura da escala CERO y la trayectoria suavizada perdía el
// movimiento ✓.
// El ajuste de similitud entre dos nubes de puntos correspondidos ✓.
Similarity fitSimilarity(const std::vector<std::pair<double, double>>& from,
                          const std::vector<std::pair<double, double>>& to) {
    Similarity out;
    const size_t n = from.size();
    if (n < 2 || to.size() != n) return out;

    double fx = 0, fy = 0, tx = 0, ty = 0;
    for (size_t i = 0; i < n; ++i) {
        fx += from[i].first;
        fy += from[i].second;
        tx += to[i].first;
        ty += to[i].second;
    }
    const double dn = static_cast<double>(n);
    fx /= dn; fy /= dn; tx /= dn; ty /= dn;

    // Σ conj(p)·q y Σ |p|², con las nubes centradas ✓.
    double numRe = 0, numIm = 0, den = 0;
    for (size_t i = 0; i < n; ++i) {
        const double px = from[i].first - fx;
        const double py = from[i].second - fy;
        const double qx = to[i].first - tx;
        const double qy = to[i].second - ty;
        // conj(p)·q = (px - i·py)(qx + i·qy) ✓.
        numRe += px * qx + py * qy;
        numIm += px * qy - py * qx;
        den += px * px + py * py;
    }
    if (den < 1e-18) return out; // los puntos de origen están todos juntos

    const double aRe = numRe / den;
    const double aIm = numIm / den;
    out.scale = std::sqrt(aRe * aRe + aIm * aIm);
    out.rotationRad = std::atan2(aIm, aRe);
    // La traslación: q̄ = a·p̄ + t ✓.
    const double cs = std::cos(out.rotationRad) * out.scale;
    const double sn = std::sin(out.rotationRad) * out.scale;
    out.tx = tx - (cs * fx - sn * fy);
    out.ty = ty - (sn * fx + cs * fy);
    return out;
}

// Las cuatro esquinas del cuadrado unidad: la referencia para medir una
// homografía en el espacio de la similaridad ✓.
const std::pair<double, double> kUnitSquare[4] = {{0, 0}, {1, 0}, {1, 1}, {0, 1}};

} // namespace

Homography Similarity::toHomography() const {
    const double c = std::cos(rotationRad) * scale;
    const double s = std::sin(rotationRad) * scale;
    Homography m;
    m.h[0] = c;
    m.h[1] = -s;
    m.h[2] = tx;
    m.h[3] = s;
    m.h[4] = c;
    m.h[5] = ty;
    return m;
}

// ─────────────────────────────────────────────────────────── Homography

bool Homography::apply(double x, double y, double& outX, double& outY) const {
    const double w = h[6] * x + h[7] * y + h[8];
    if (std::fabs(w) < 1e-12) return false;
    outX = (h[0] * x + h[1] * y + h[2]) / w;
    outY = (h[3] * x + h[4] * y + h[5]) / w;
    return true;
}

bool Homography::invert(Homography& out) const {
    const double a = h[0], b = h[1], c = h[2];
    const double d = h[3], e = h[4], f = h[5];
    const double g = h[6], i = h[7], j = h[8];

    const double c00 = e * j - f * i;
    const double c01 = -(d * j - f * g);
    const double c02 = d * i - e * g;
    const double det = a * c00 + b * c01 + c * c02;
    if (std::fabs(det) < 1e-14) return false;

    const double inv = 1.0 / det;
    out.h[0] = c00 * inv;
    out.h[1] = -(b * j - c * i) * inv;
    out.h[2] = (b * f - c * e) * inv;
    out.h[3] = c01 * inv;
    out.h[4] = (a * j - c * g) * inv;
    out.h[5] = -(a * f - c * d) * inv;
    out.h[6] = c02 * inv;
    out.h[7] = -(a * i - b * g) * inv;
    out.h[8] = (a * e - b * d) * inv;
    return true;
}

Homography Homography::identity() { return Homography{}; }

Homography Homography::similarity(double scale, double rotationDeg, double tx, double ty) {
    const double rad = rotationDeg * 3.14159265358979323846 / 180.0;
    const double c = std::cos(rad) * scale;
    const double s = std::sin(rad) * scale;
    Homography m;
    m.h[0] = c;
    m.h[1] = -s;
    m.h[2] = tx;
    m.h[3] = s;
    m.h[4] = c;
    m.h[5] = ty;
    return m;
}

bool Homography::isIdentity() const {
    static const double kId[9] = {1, 0, 0, 0, 1, 0, 0, 0, 1};
    for (int i = 0; i < 9; ++i) {
        if (std::fabs(h[i] - kId[i]) > 1e-9) return false;
    }
    return true;
}

// ────────────────────────────────────────────────────── PlanarTracker

bool PlanarTracker::estimateNormalized(const std::vector<PointPair>& pairs, Homography& out) {
    // El DLT normalizado (Hartley).
    //
    // Se normalizan las dos nubes de puntos (se centran y se escalan): sin
    // eso, unos puntos agrupados en una esquina dan un sistema mal
    // condicionado y la solución se va ✓.
    //
    // Con la normalización, el sistema lineal es
    //
    //     x·h0 + y·h1 + h2 - u·x·h6 - u·y·h7 = u
    //     x·h3 + y·h4 + h5 - v·x·h6 - v·y·h7 = v
    //
    // con ocho incógnitas (h8 = 1). Son 2n ecuaciones para ocho incógnitas:
    // se resuelve por mínimos cuadrados (las ecuaciones normales, AᵀA·h = Aᵀb)
    // ✓.
    const size_t n = pairs.size();
    if (n < 4) return false;

    std::vector<std::pair<double, double>> src, dst;
    src.reserve(n);
    dst.reserve(n);
    for (const auto& p : pairs) {
        src.emplace_back(p.fromX, p.fromY);
        dst.emplace_back(p.toX, p.toY);
    }
    const Normalization ns = computeNormalization(src);
    const Normalization nd = computeNormalization(dst);

    std::vector<std::pair<double, double>> nsrc, ndst;
    nsrc.reserve(n);
    ndst.reserve(n);
    for (size_t i = 0; i < n; ++i) {
        double x, y, u, v;
        applyNormalization(ns, src[i].first, src[i].second, x, y);
        applyNormalization(nd, dst[i].first, dst[i].second, u, v);
        nsrc.emplace_back(x, y);
        ndst.emplace_back(u, v);
    }

    // La matriz A (2n×8) y el lado derecho b (2n) ✓.
    const int rows = static_cast<int>(n) * 2;
    const int cols = 8;
    std::vector<std::vector<double>> a(static_cast<size_t>(rows), std::vector<double>(cols, 0.0));
    std::vector<double> b(static_cast<size_t>(rows), 0.0);
    for (size_t i = 0; i < n; ++i) {
        const double x = nsrc[i].first, y = nsrc[i].second;
        const double u = ndst[i].first, v = ndst[i].second;
        const int r0 = static_cast<int>(i) * 2;
        a[static_cast<size_t>(r0)][0] = x;
        a[static_cast<size_t>(r0)][1] = y;
        a[static_cast<size_t>(r0)][2] = 1.0;
        a[static_cast<size_t>(r0)][6] = -u * x;
        a[static_cast<size_t>(r0)][7] = -u * y;
        b[static_cast<size_t>(r0)] = u;
        a[static_cast<size_t>(r0 + 1)][3] = x;
        a[static_cast<size_t>(r0 + 1)][4] = y;
        a[static_cast<size_t>(r0 + 1)][5] = 1.0;
        a[static_cast<size_t>(r0 + 1)][6] = -v * x;
        a[static_cast<size_t>(r0 + 1)][7] = -v * y;
        b[static_cast<size_t>(r0 + 1)] = v;
    }

    // Las ecuaciones normales: (AᵀA)·h = Aᵀb ✓.
    std::vector<std::vector<double>> ata(cols, std::vector<double>(cols, 0.0));
    std::vector<double> atb(cols, 0.0);
    for (int r = 0; r < rows; ++r) {
        for (int i = 0; i < cols; ++i) {
            const double ai = a[static_cast<size_t>(r)][static_cast<size_t>(i)];
            if (ai == 0.0) continue;
            atb[static_cast<size_t>(i)] += ai * b[static_cast<size_t>(r)];
            for (int j = 0; j < cols; ++j) {
                ata[static_cast<size_t>(i)][static_cast<size_t>(j)] +=
                    ai * a[static_cast<size_t>(r)][static_cast<size_t>(j)];
            }
        }
    }
    std::vector<double> solution;
    if (!solveLinear(ata, atb, solution)) return false;

    double h[9];
    for (int i = 0; i < 8; ++i) h[i] = solution[static_cast<size_t>(i)];
    h[8] = 1.0;

    // Desnormalización: H = T_dst⁻¹ · Hn · T_src, con
    // T_src = [[s, 0, -s·mx], [0, s, -s·my], [0, 0, 1]] ✓.
    Homography ts, td, hnMat;
    ts.h[0] = ns.scale; ts.h[1] = 0; ts.h[2] = -ns.scale * ns.meanX;
    ts.h[3] = 0; ts.h[4] = ns.scale; ts.h[5] = -ns.scale * ns.meanY;
    ts.h[6] = 0; ts.h[7] = 0; ts.h[8] = 1;
    td.h[0] = nd.scale; td.h[1] = 0; td.h[2] = -nd.scale * nd.meanX;
    td.h[3] = 0; td.h[4] = nd.scale; td.h[5] = -nd.scale * nd.meanY;
    td.h[6] = 0; td.h[7] = 0; td.h[8] = 1;
    for (int i = 0; i < 9; ++i) hnMat.h[i] = h[i];

    Homography tmp;
    composeHomography(hnMat, ts, tmp);
    Homography tdi;
    if (!td.invert(tdi)) return false;
    composeHomography(tdi, tmp, out);
    return true;
}

bool PlanarTracker::estimateDirect(const std::vector<PointPair>& pairs, Homography& out) {
    return estimateNormalized(pairs, out);
}

PlanarResult PlanarTracker::estimate(const std::vector<PointPair>& pairs,
                                      const PlanarSettings& settings) const {
    PlanarResult result;
    const size_t n = pairs.size();
    if (n < static_cast<size_t>(settings.minPoints)) return result;

    // Con exactamente cuatro puntos no hay nada que descartar: todos son
    // inliers por definición ✓.
    if (n == static_cast<size_t>(settings.minPoints)) {
        if (!estimateDirect(pairs, result.transform)) return result;
        result.inliers = static_cast<int>(n);
        result.confidence = 1.0;
        result.tracked = true;
        return result;
    }

    Rng rng(settings.seed);
    int bestInliers = 0;
    std::vector<int> bestSet;
    Homography bestTransform;

    const int iterations = std::max(settings.maxIterations, 1);
    for (int it = 0; it < iterations; ++it) {
        // Cuatro puntos distintos, al azar ✓.
        std::vector<int> sample;
        sample.reserve(4);
        int guard = 0;
        while (static_cast<int>(sample.size()) < 4 && guard < 64) {
            ++guard;
            const int candidate = rng.below(static_cast<int>(n));
            if (std::find(sample.begin(), sample.end(), candidate) == sample.end()) {
                sample.push_back(candidate);
            }
        }
        if (static_cast<int>(sample.size()) < 4) break;

        std::vector<PointPair> subset;
        subset.reserve(4);
        for (int idx : sample) subset.push_back(pairs[static_cast<size_t>(idx)]);

        Homography h;
        if (!estimateDirect(subset, h)) continue;

        // Los inliers: los puntos que el modelo predice bien ✓.
        std::vector<int> inliers;
        for (size_t i = 0; i < n; ++i) {
            double px, py;
            if (!h.apply(pairs[i].fromX, pairs[i].fromY, px, py)) continue;
            const double dx = px - pairs[i].toX;
            const double dy = py - pairs[i].toY;
            if (std::sqrt(dx * dx + dy * dy) <= settings.inlierThreshold) {
                inliers.push_back(static_cast<int>(i));
            }
        }
        if (static_cast<int>(inliers.size()) > bestInliers) {
            bestInliers = static_cast<int>(inliers.size());
            bestSet = inliers;
            bestTransform = h;
        }
        if (bestInliers == static_cast<int>(n)) break;
    }

    if (bestInliers < static_cast<int>(settings.minPoints)) return result;

    // Refino: se vuelve a estimar con TODOS los inliers ✓.
    std::vector<PointPair> inlierPairs;
    inlierPairs.reserve(bestSet.size());
    for (int idx : bestSet) inlierPairs.push_back(pairs[static_cast<size_t>(idx)]);
    Homography refined;
    if (estimateDirect(inlierPairs, refined)) bestTransform = refined;

    result.transform = bestTransform;
    result.inliers = bestInliers;
    result.confidence = static_cast<double>(bestInliers) / static_cast<double>(n);
    result.tracked = result.confidence >= settings.minInlierRatio;
    return result;
}

GrayImage PlanarTracker::warp(const GrayImage& image, const Homography& transform, int outputWidth,
                               int outputHeight) {
    if (image.empty()) return GrayImage();
    const int w = outputWidth > 0 ? outputWidth : image.width;
    const int h = outputHeight > 0 ? outputHeight : image.height;
    GrayImage out(w, h);

    // Se mapea el destino al origen (la inversa), para que el muestreo sea
    // bilineal y no haya huecos ✓.
    Homography inverse;
    if (!transform.invert(inverse)) {
        // Si la transformación no tiene inversa, se copia la imagen tal cual
        // (el resultado es visible, no un fallo silencioso) ✓.
        out = image;
        return out;
    }
    for (int y = 0; y < h; ++y) {
        for (int x = 0; x < w; ++x) {
            double sx, sy;
            if (!inverse.apply(static_cast<double>(x) + 0.5, static_cast<double>(y) + 0.5, sx, sy)) {
                continue;
            }
            out.pixel(x, y) = image.sample(static_cast<float>(sx - 0.5), static_cast<float>(sy - 0.5));
        }
    }
    return out;
}

bool PlanarTracker::inverseTransform(const Homography& in, Homography& out) { return in.invert(out); }

// ───────────────────────────────────────────────── CameraStabilizer

Similarity Similarity::compose(const Similarity& a, const Similarity& b) {
    // a∘b: primero b, luego a ✓. En números complejos, a = s·e^{iθ} ✓.
    Similarity out;
    out.scale = a.scale * b.scale;
    out.rotationRad = a.rotationRad + b.rotationRad;
    const double ca = std::cos(a.rotationRad) * a.scale;
    const double sa = std::sin(a.rotationRad) * a.scale;
    out.tx = ca * b.tx - sa * b.ty + a.tx;
    out.ty = sa * b.tx + ca * b.ty + a.ty;
    return out;
}

Similarity Similarity::inverted() const {
    Similarity out;
    out.scale = 1.0 / scale;
    out.rotationRad = -rotationRad;
    const double c = std::cos(out.rotationRad) * out.scale;
    const double s = std::sin(out.rotationRad) * out.scale;
    out.tx = -(c * tx - s * ty);
    out.ty = -(s * tx + c * ty);
    return out;
}

Similarity CameraStabilizer::accumulatedAt(int index) const {
    Similarity acc = Similarity::identity();
    for (int k = 0; k <= index && k < static_cast<int>(trajectory_.size()); ++k) {
        acc = Similarity::compose(trajectory_[static_cast<size_t>(k)], acc);
    }
    return acc;
}

int CameraStabilizer::addAndCorrect(const Homography& cameraMotion, Homography& correction,
                                     const Settings& settings) {
    // El movimiento de este fotograma, descompuesto en una similitud ✓.
    std::vector<std::pair<double, double>> from, to;
    for (const auto& corner : kUnitSquare) {
        double px, py;
        if (!cameraMotion.apply(corner.first, corner.second, px, py)) continue;
        from.emplace_back(corner.first, corner.second);
        to.emplace_back(px, py);
    }
    Similarity motion;
    if (from.size() >= 2) motion = fitSimilarity(from, to);
    trajectory_.push_back(motion);

    // La trayectoria real acumulada ✓.
    accumulated_ = Similarity::compose(motion, accumulated_);

    // RETRASO FIJO (ver la cabecera ✓): la corrección del fotograma i solo
    // se entrega cuando ya han llegado los fotogramas hasta i + half. Solo
    // así su ventana de suavizado es SIMÉTRICA (centrada en el fotograma que
    // se corrige ✓). Si se entrega sin esperar, la ventana queda de un solo
    // lado: la media de una onda de 20 fotogramas en 8 muestras seguidas
    // conserva ~0,75 de su amplitud — el temblor atraviesa el suavizado ✗.
    const int half = std::max(1, settings.windowSize) / 2;
    if (static_cast<int>(trajectory_.size()) - 1 < nextCorrection_ + half)
        return -1;   // la ventana todavía no está completa ✓

    return deliver(nextCorrection_, correction, settings);
}

// Entrega la corrección del fotograma `index` y avanza el contador ✓.
//
// La ventana del suavizado queda CENTRADA en el fotograma `index`, truncada
// por los bordes del vídeo (al principio no hay pasado ✓; al final, cuando
// `flush` entrega la cola, no hay futuro más ✓). El centro de la ventana es
// lo que conserva un barrido regular: la media de una rampa en una ventana
// simétrica da la rampa en su centro, sin retraso ✓.
int CameraStabilizer::deliver(int index, Homography& correction, const Settings& settings) {
    const int window = std::max(1, settings.windowSize);
    const int half = window / 2;
    const int size = static_cast<int>(trajectory_.size());
    if (index < 0 || index >= size) return -1;

    // La trayectoria suavizada hasta el fotograma que se corrige ✓: compone
    // los movimientos suavizados de todos los fotogramas hasta `index`, cada
    // uno con su ventana centrada (truncada por los bordes ✓).
    Similarity smoothedAccumulated = Similarity::identity();
    for (int k = 0; k <= index; ++k) {
        const int f = std::max(0, k - half);
        const int l = std::min(size - 1, k + half);
        double ss = 0, s1 = 0, s2 = 0, s3 = 0, s4 = 0;
        int c2 = 0;
        for (int j = f; j <= l; ++j) {
            const Similarity& t = trajectory_[static_cast<size_t>(j)];
            ss += t.scale;
            s1 += std::sin(t.rotationRad);
            s2 += std::cos(t.rotationRad);
            s3 += t.tx;
            s4 += t.ty;
            ++c2;
        }
        if (c2 > 0) {
            // El giro se promedia con seno y coseno: promediar ángulos
            // directamente falla al pasar de π a −π ✓.
            Similarity m;
            m.scale = ss / static_cast<double>(c2);
            m.rotationRad = std::atan2(s1, s2);
            m.tx = s3 / static_cast<double>(c2);
            m.ty = s4 / static_cast<double>(c2);
            smoothedAccumulated = Similarity::compose(m, smoothedAccumulated);
        }
    }
    accumulatedSmoothed_ = smoothedAccumulated;

    // La corrección: la diferencia entre la trayectoria real y la suavizada.
    //
    // El contenido del fotograma i está donde lo puso la trayectoria real
    // (A_i); lo que se quiere es que esté donde lo pone la suavizada (S_i).
    // La corrección C cumple C(A_i(p)) = S_i(p), es decir
    // C = S_i · A_i⁻¹ ✓.
    const Similarity realAtIndex = accumulatedAt(index);
    Similarity correctionSim = Similarity::compose(accumulatedSmoothed_, realAtIndex.inverted());
    // Se mezcla con la identidad según el suavizado pedido: 0 = sin
    // suavizar (no se corrige nada), 1 = corrección completa ✓.
    Similarity mixed;
    mixed.scale = 1.0 + settings.smoothing * (correctionSim.scale - 1.0);
    mixed.rotationRad = settings.smoothing * correctionSim.rotationRad;
    mixed.tx = settings.smoothing * correctionSim.tx;
    mixed.ty = settings.smoothing * correctionSim.ty;
    correction = mixed.toHomography();

    ++nextCorrection_;
    return index;
}

void CameraStabilizer::flush(std::vector<Homography>& corrections, const Settings& settings) {
    // Los fotogramas del final: su ventana nunca verá la mitad futura (ya no
    // queda vídeo ✓), así que se corrigen con la ventana recortada ✓.
    Homography correction;
    while (nextCorrection_ < static_cast<int>(trajectory_.size())) {
        deliver(nextCorrection_, correction, settings);
        corrections.push_back(correction);
    }
}

void CameraStabilizer::reset() {
    trajectory_.clear();
    accumulated_ = Similarity::identity();
    accumulatedSmoothed_ = Similarity::identity();
    nextCorrection_ = 0;
}

// ────────────────────────────────────────────── homografía de 4 puntos

Homography homographyFromFourPoints(const double src[8], const double dst[8]) {
    std::vector<PointPair> pairs(4);
    for (int i = 0; i < 4; ++i) {
        pairs[static_cast<size_t>(i)] =
            PointPair{src[i * 2], src[i * 2 + 1], dst[i * 2], dst[i * 2 + 1]};
    }
    Homography h;
    if (!PlanarTracker::estimateDirect(pairs, h)) return Homography::identity();
    return h;
}

} // namespace moga::tracking
