// Portions derived from Deathcore Studio (AGPL-3.0).
#pragma once
// NÚCLEO · El bloque de correlación normalizada (fase 4 · trackers).
//
// POR QUÉ ESTA PIEZA EXISTE:
//   Para saber dónde está el rasgo hay que comparar la plantilla con la
//   imagen y quedarse con el sitio donde más casan. La comparación es la
//   CORRELACIÓN NORMALIZADA (NCC): el cociente entre la covarianza y las
//   desviaciones, que vale 1 cuando la plantilla está exactamente encima y
//   0 cuando no hay relación ninguna.
//
//   La NCC es la que hace que el tracker aguante un cambio de luz: si la
//   escena se aclara, todas las intensidades se multiplican por lo mismo y
//   el resultado de la correlación no cambia ✓ (un resta de la media, que es
//   lo que hace la normalización, quita justo ese factor común ✓).
//
//   Aquí está el cálculo y la búsqueda del pico. No depende de la GPU ni de
//   la plataforma ✓.
#include "tracking/image_pyramid.h"

#include <vector>

namespace moga::tracking {

// El pico de la correlación: dónde está la plantilla y cuánto casa.
struct CorrelationPeak {
    int x = 0;         // la esquina superior izquierda de la plantilla, en píxeles
    int y = 0;
    double score = 0;  // [-1, 1]
    bool valid = false;
};

// Los momentos de una imagen (suma y suma de cuadrados) en tablas
// acumuladas: la suma de un rectángulo sale en O(1) en vez de O(área) ✓.
//
// Con esto, puntuar un candidato cuesta lo que el producto escalar con la
// plantilla (lo inevitable) y nada más por la media y la varianza ✓.
class ImageMoments {
public:
    void build(const GrayImage& image);

    // La suma de los píxeles del rectángulo (x, y, w, h).
    double sum(int x, int y, int w, int h) const;

    // La suma de los cuadrados de esos píxeles.
    double sumSquares(int x, int y, int w, int h) const;

private:
    int width_ = 0;
    int height_ = 0;
    std::vector<double> sums_;
    std::vector<double> squares_;
};

// La plantilla que se busca, con su máscara opcional.
//
// La máscara es lo que hace posible "seguir con la máscara" (el punto 3 del
// plan de la fase 4): el usuario marca qué parte del rectángulo contiene el
// rasgo y el resto se ignora ✓. Los píxeles con valor <= 0.5 quedan fuera de
// la correlación.
class CorrelationBlock {
public:
    // `mask` es opcional y debe medir lo mismo que la plantilla.
    void build(const GrayImage& templateImage, const GrayImage* mask = nullptr);

    int width() const { return width_; }
    int height() const { return height_; }
    bool hasMask() const { return masked_; }
    bool empty() const { return width_ <= 0 || height_ <= 0; }

    // La correlación normalizada entre la plantilla y la región de `image`
    // que empieza en (x, y). Vale [-1, 1]; 0 si la ventana es degenerada
    // (toda de un solo tono) o no cabe.
    double scoreAt(const GrayImage& image, int x, int y) const;

    // El máximo de la correlación en un radio alrededor de (centerX,
    // centerY). La búsqueda es exhaustiva dentro de esa ventana: es el
    // bloque que la pirámide hace barato ✓.
    CorrelationPeak findPeak(const GrayImage& image, int centerX, int centerY, int radius) const;

private:
    double scoreWithMoments(const GrayImage& image, const ImageMoments& moments, int x, int y) const;
    double scoreMasked(const GrayImage& image, int x, int y) const;

    int width_ = 0;
    int height_ = 0;
    bool masked_ = false;
    std::vector<float> template_;
    std::vector<float> mask_;
    std::vector<int> active_;         // los píxeles que cuentan (con máscara: solo los marcados)
    double count_ = 0;                // cuántos píxeles cuentan
    double sumTemplate_ = 0;          // Σ T
    double sumSquaresTemplate_ = 0;   // Σ T²
};

} // namespace moga::tracking
