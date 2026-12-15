// Portions derived from Deathcore Studio (AGPL-3.0).
#pragma once
// NÚCLEO · La imagen en gris y su pirámide (fase 4 · trackers).
//
// POR QUÉ ESTA PIEZA EXISTE:
//   El tracker de un punto (After Effects, Final Cut) no busca el rasgo en la
//   imagen entera: lo busca en una ventana alrededor de donde estaba, y para
//   que esa ventana no tenga que ser enorme (el coste crece con el área)
//   usa una PIRÁMIDE: la misma imagen a media resolución, a un cuarto, y así
//   hasta que el rasgo queda grande y se localiza rápido; luego se refina en
//   la escala fina.
//
//   Aquí está la imagen de un solo canal (la correlación normalizada trabaja
//   sobre intensidades, no sobre color) y la construcción de la pirámide.
//   No depende de la GPU ni de la plataforma: solo de la biblioteca estándar ✓.
//
// El submuestreo va precedido de un desenfoque gaussiano (binomial de cinco
// taps): sin él, reducir a la mitad copia el contenido de un píxel y descarta
// el del vecino, y el rasgo aparece con aliasing (unas veces con el mismo
// aspecto y otras no) ✓.
#include <vector>

namespace moga::tracking {

// Una imagen de un solo canal.
//
// El rango de los valores no importa: la correlación normalizada es
// invariante frente a la escala y frente al offset ✓. Se usan [0,1] por
// comodidad.
struct GrayImage {
    int width = 0;
    int height = 0;
    std::vector<float> pixels;

    GrayImage() = default;
    GrayImage(int w, int h, float fill = 0.0f);

    bool empty() const { return width <= 0 || height <= 0; }

    // El valor de un píxel; fuera de la imagen, 0.
    float at(int x, int y) const;

    // El píxel para escribirlo (el índice tiene que estar dentro) ✓.
    float& pixel(int x, int y) {
        return pixels[static_cast<size_t>(y) * static_cast<size_t>(width) + static_cast<size_t>(x)];
    }

    // Muestreo bilineal; fuera de la imagen, el borde sujeto (clamp).
    float sample(float x, float y) const;
};

// La pirámide de una imagen: el nivel 0 es la imagen entera y cada nivel
// siguiente mide la mitad del anterior (en ancho y en alto).
class ImagePyramid {
public:
    // Construye hasta `levels` niveles. Si la imagen es demasiado pequeña,
    // se construyen menos (hasta que el nivel tiene un píxel).
    void build(const GrayImage& base, int levels);

    int levels() const { return static_cast<int>(levels_.size()); }

    // El nivel pedido; fuera de rango, la imagen vacía.
    const GrayImage& level(int index) const;

    const GrayImage& base() const { return level(0); }

    // La escala del nivel respecto del original: 1, 1/2, 1/4…
    double scaleOf(int index) const;

private:
    std::vector<GrayImage> levels_;
};

// Desenfoque gaussiano separable (binomial de cinco taps) con el borde sujeto.
GrayImage blurGaussian(const GrayImage& image);

// Reduce a la mitad: desenfoca y toma uno de cada dos píxeles.
GrayImage downsampleHalf(const GrayImage& image);

// Corta un rectángulo de la imagen. La posición se ajusta para que el
// rectángulo quepa entero; si la imagen es más pequeña, sale la imagen vacía.
GrayImage cutRegion(const GrayImage& image, int x, int y, int width, int height);

// Corta un rectángulo con posición FRACCIONAL: cada píxel sale de un
// muestreo bilineal. Es lo que quita el medio píxel de sesgo del redondeo:
// una plantilla cortada en entero solo mide el movimiento en pasos de un
// píxel ✓.
GrayImage cutRegionSubpixel(const GrayImage& image, double x, double y, int width, int height);

} // namespace moga::tracking
