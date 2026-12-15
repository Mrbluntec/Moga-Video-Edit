// Portions derived from Deathcore Studio (AGPL-3.0).
#include "tracking/point_tracker.h"

#include <algorithm>
#include <cmath>

namespace moga::tracking {

namespace {

// Un desplazamiento en píxeles.
struct Offset {
    double x = 0.0;
    double y = 0.0;
};

// El valor de un píxel con el borde sujeto (para los gradientes del borde
// de la imagen, que si no se oscurecerían).
float atClamped(const GrayImage& image, int x, int y) {
    return image.at(std::clamp(x, 0, image.width - 1), std::clamp(y, 0, image.height - 1));
}

// El gradiente de una imagen (diferencias centrales): lo que necesita el
// ajuste por mínimos cuadrados para saber hacia dónde se mueve el rasgo.
void buildGradients(const GrayImage& image, GrayImage& gradX, GrayImage& gradY) {
    gradX = GrayImage(image.width, image.height);
    gradY = GrayImage(image.width, image.height);
    for (int y = 0; y < image.height; ++y) {
        for (int x = 0; x < image.width; ++x) {
            gradX.pixel(x, y) = 0.5f * (atClamped(image, x + 1, y) - atClamped(image, x - 1, y));
            gradY.pixel(x, y) = 0.5f * (atClamped(image, x, y + 1) - atClamped(image, x, y - 1));
        }
    }
}

// El desplazamiento que alinea la plantilla con la imagen.
//
// Es un Gauss-Newton sobre el residuo "imagen - plantilla": en cada
// iteración se monta el sistema normal de 2×2 (las derivadas de la imagen
// por la muestra, que se muestrean de forma bilineal) y se resuelve en una
// línea ✓. La plantilla está cortada en `originX, originY` (con subpíxel),
// así que el desplazamiento que sale no arrastra el redondeo ✓.
//
// El modelo de luz es AFFINE (ganancia y nivel): el residuo es
// "ganancia · imagen + nivel - plantilla". Sin esto, un cambio de luz
// (una toma más clara, un fogonazo) haría que el ajuste buscase un sitio
// donde la imagen se parece a la plantilla en tono, y no en forma: el
// tracker se iría hacia la parte plana del fondo en vez de seguir el rasgo ✓.
// Con el modelo affine, el ajuste solo ve la FORMA y el resultado no depende
// de la luz ✓ (que es justo lo que garantiza la correlación normalizada).
Offset refineSubpixel(const GrayImage& image, const GrayImage& gradX, const GrayImage& gradY,
                       const GrayImage& templ, const GrayImage* mask, double originX, double originY, double initX,
                       double initY, int iterations) {
    Offset offset;
    offset.x = initX;
    offset.y = initY;
    const int width = templ.width;
    const int height = templ.height;
    for (int iteration = 0; iteration < iterations; ++iteration) {
        // Primera pasada: la ganancia y el nivel que mejor explican la
        // plantilla con la imagen en la posición actual.
        double sumImage = 0.0;
        double sumSquaresImage = 0.0;
        double sumCross = 0.0;
        double sumTemplate = 0.0;
        double count = 0.0;
        for (int i = 0; i < height; ++i) {
            for (int j = 0; j < width; ++j) {
                if (mask && mask->at(j, i) <= 0.5f) continue;
                const float px = static_cast<float>(originX + j + offset.x);
                const float py = static_cast<float>(originY + i + offset.y);
                const double value = image.sample(px, py);
                const double reference = templ.at(j, i);
                sumImage += value;
                sumSquaresImage += value * value;
                sumCross += value * reference;
                sumTemplate += reference;
                count += 1.0;
            }
        }
        if (count <= 0.0) break;
        const double determinant = sumSquaresImage * count - sumImage * sumImage;
        if (std::abs(determinant) < 1e-12) break; // la imagen no da información de luz
        const double gain = (sumCross * count - sumTemplate * sumImage) / determinant;
        const double level = (sumSquaresImage * sumTemplate - sumImage * sumCross) / determinant;

        // Segunda pasada: el residuo con el modelo de luz ya ajustado y las
        // derivadas de la imagen (el jacobiano del residuo es la ganancia por
        // el gradiente) ✓.
        double sumXX = 0.0;
        double sumXY = 0.0;
        double sumYY = 0.0;
        double rhsX = 0.0;
        double rhsY = 0.0;
        for (int i = 0; i < height; ++i) {
            for (int j = 0; j < width; ++j) {
                if (mask && mask->at(j, i) <= 0.5f) continue;
                const float px = static_cast<float>(originX + j + offset.x);
                const float py = static_cast<float>(originY + i + offset.y);
                const double residual =
                    gain * static_cast<double>(image.sample(px, py)) + level - static_cast<double>(templ.at(j, i));
                const double gx = gain * static_cast<double>(gradX.sample(px, py));
                const double gy = gain * static_cast<double>(gradY.sample(px, py));
                sumXX += gx * gx;
                sumXY += gx * gy;
                sumYY += gy * gy;
                rhsX -= gx * residual;
                rhsY -= gy * residual;
            }
        }
        const double systemDeterminant = sumXX * sumYY - sumXY * sumXY;
        if (std::abs(systemDeterminant) < 1e-9) break; // el rasgo no da información de dirección
        const double stepX = (sumYY * rhsX - sumXY * rhsY) / systemDeterminant;
        const double stepY = (sumXX * rhsY - sumXY * rhsX) / systemDeterminant;
        offset.x += stepX;
        offset.y += stepY;
        if (std::hypot(stepX, stepY) < 1e-5) break;
    }
    return offset;
}

} // namespace

void PointTracker::setTemplate(const GrayImage& image, int x, int y, int w, int h) {
    if (image.empty() || w <= 0 || h <= 0 || w > image.width || h > image.height) {
        clear();
        return;
    }
    templateWidth_ = w;
    templateHeight_ = h;
    positionX_ = static_cast<double>(x);
    positionY_ = static_cast<double>(y);
    hasTemplate_ = true;
}

void PointTracker::setMask(const GrayImage& mask) {
    if (mask.empty() || mask.width != templateWidth_ || mask.height != templateHeight_) {
        mask_ = GrayImage();
        return;
    }
    mask_ = mask;
}

void PointTracker::clear() {
    hasTemplate_ = false;
    templateWidth_ = 0;
    templateHeight_ = 0;
    positionX_ = 0.0;
    positionY_ = 0.0;
    mask_ = GrayImage();
}

void PointTracker::setPosition(double x, double y) {
    positionX_ = x;
    positionY_ = y;
}

TrackResult PointTracker::follow(const GrayImage& previousFrame, const GrayImage& currentFrame) {
    TrackResult result;
    if (!hasTemplate_ || previousFrame.empty() || currentFrame.empty()) return result;
    const int width = templateWidth_;
    const int height = templateHeight_;
    if (width <= 0 || height <= 0) return result;
    if (previousFrame.width < width || previousFrame.height < height) return result;
    if (currentFrame.width < width || currentFrame.height < height) return result;
    // Si la plantilla no cabe entera en el fotograma anterior, el rasgo se
    // ha salido del encuadre: seguirlo daría un movimiento inventado ✓.
    if (positionX_ < 0.0 || positionY_ < 0.0 ||
        positionX_ + double(width) > double(previousFrame.width) ||
        positionY_ + double(height) > double(previousFrame.height)) {
        return result;
    }

    // Las escalas. La más gruesa debe conservar una plantilla reconocible:
    // por debajo de `minTemplateSize` la correlación ya no distingue un
    // rasgo de otro, así que esa escala no se usa ✓.
    int levels = std::max(1, settings_.pyramidLevels);
    while (levels > 1 && (width >> (levels - 1)) < settings_.minTemplateSize) --levels;

    ImagePyramid previousPyramid;
    ImagePyramid currentPyramid;
    previousPyramid.build(previousFrame, levels);
    currentPyramid.build(currentFrame, levels);
    levels = std::min(previousPyramid.levels(), currentPyramid.levels());
    if (levels <= 0) return result;

    const bool hasMask = !mask_.empty() && mask_.width == width && mask_.height == height;
    ImagePyramid maskPyramid;
    if (hasMask) maskPyramid.build(mask_, levels);

    // La cascada: de la escala más gruesa a la más fina.
    //
    // En cada escala la plantilla se corta del fotograma ANTERIOR, en la
    // posición del rasgo EN AQUEL FOTOGRAMA (que no se mueve), y se busca en
    // el nuevo. La posición estimada (la del fotograma nuevo) solo sirve de
    // centro de la búsqueda ✓: confundir las dos mediría mal el movimiento
    // en cada escala.
    //
    // La posición estimada se ancla en la rejilla de cada escala, así que el
    // error de una escala no se acumula en la siguiente ✓.
    const double originX = positionX_;
    const double originY = positionY_;
    double estimateX = positionX_;
    double estimateY = positionY_;
    double score = 0.0;
    bool found = false;
    for (int level = levels - 1; level >= 0; --level) {
        const double scale = 1.0 / static_cast<double>(1 << level);
        const int templateWidth = std::max(1, width >> level);
        const int templateHeight = std::max(1, height >> level);
        const GrayImage& previousLevel = previousPyramid.level(level);
        const GrayImage& currentLevel = currentPyramid.level(level);
        if (previousLevel.width < templateWidth || previousLevel.height < templateHeight) return result;
        if (currentLevel.width < templateWidth || currentLevel.height < templateHeight) return result;

        const int cutX =
            std::clamp(static_cast<int>(std::floor(originX * scale)), 0, previousLevel.width - templateWidth);
        const int cutY = std::clamp(static_cast<int>(std::floor(originY * scale)), 0,
                                    previousLevel.height - templateHeight);
        const GrayImage templateLevel = cutRegion(previousLevel, cutX, cutY, templateWidth, templateHeight);
        GrayImage maskLevel;
        const GrayImage* maskPointer = nullptr;
        if (hasMask) {
            maskLevel = cutRegion(maskPyramid.level(level), cutX, cutY, templateWidth, templateHeight);
            maskPointer = &maskLevel;
        }
        CorrelationBlock block;
        block.build(templateLevel, maskPointer);
        if (block.empty()) return result;

        const int centerX = static_cast<int>(std::lround(estimateX * scale));
        const int centerY = static_cast<int>(std::lround(estimateY * scale));
        const int radius = std::max(2, static_cast<int>(std::ceil(settings_.searchRadius * scale)));
        const CorrelationPeak peak = block.findPeak(currentLevel, centerX, centerY, radius);
        if (!peak.valid) return result;

        estimateX = static_cast<double>(peak.x) / scale;
        estimateY = static_cast<double>(peak.y) / scale;
        score = peak.score;
        found = true;
    }
    if (!found) return result;

    // El ajuste fino. La plantilla se corta del fotograma ANTERIOR en la
    // posición EXACTA del rasgo (con subpíxel: si se cortara en entero, el
    // desplazamiento arrastraría medio píxel de redondeo) y se busca el
    // desplazamiento que la alinea con el fotograma nuevo ✓.
    const GrayImage templateFine = cutRegionSubpixel(previousFrame, positionX_, positionY_, width, height);
    GrayImage maskFine;
    const GrayImage* maskPointer = nullptr;
    if (hasMask) {
        maskFine = cutRegionSubpixel(mask_, positionX_, positionY_, width, height);
        maskPointer = &maskFine;
    }
    GrayImage gradX;
    GrayImage gradY;
    buildGradients(currentFrame, gradX, gradY);
    const double coarseX = estimateX - positionX_;   // el desplazamiento del pico burdo ✓
    const double coarseY = estimateY - positionY_;
    const Offset refined =
        refineSubpixel(currentFrame, gradX, gradY, templateFine, maskPointer, positionX_, positionY_,
                        estimateX - positionX_, estimateY - positionY_, settings_.refineIterations);

    // El ajuste fino es un descenso sin cota: en una escena sin textura
    // (ruido, cielo, agua) la correlación tiene cerraduras falsas y el
    // descenso se desliza literalmente a CIENTOS de píxeles de la posición
    // correcta con buen «estilo» ✓. El pico burdo, en cambio, está ACOTADO
    // por el radio de búsqueda ✓. Si el afinado se aleja de él más que el
    // doble del radio, la cerradura era falsa: gana el burdo (peor en
    // precisión, mejor en cordura ✓).
    const double driftLimit = 2.0 * double(std::max(1, settings_.searchRadius));
    double resultX = refined.x;
    double resultY = refined.y;
    if (std::hypot(refined.x - coarseX, refined.y - coarseY) > driftLimit) {
        resultX = coarseX;
        resultY = coarseY;
    }
    result.dx = resultX;
    result.dy = resultY;
    result.score = score;
    result.tracked = score >= settings_.minScore;
    if (result.tracked) {
        // La posición se mueve solo si el rasgo se encontró: si se perdió, el
        // tracker se queda donde estaba y el siguiente fotograma se busca
        // desde ahí ✓.
        positionX_ += result.dx;
        positionY_ += result.dy;
    }
    return result;
}

} // namespace moga::tracking
