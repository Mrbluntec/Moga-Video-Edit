// Portions derived from Deathcore Studio (AGPL-3.0).
#pragma once
// NÚCLEO · El tracker de un punto (fase 4 · trackers).
//
// POR QUÉ ESTA PIEZA EXISTE:
//   El tracker de un punto (After Effects, Final Cut) es la herramienta que
//   sigue un rasgo de la imagen (una esquina, una marca, una textura) a lo
//   largo de un clip y devuelve su movimiento. Es la base del tracker planar,
//   de la estabilización de cámara y de la máscara que sigue un objeto ✓.
//
//   Esto es la parte PURA: la pirámide, la correlación, la estimación del
//   movimiento y el seguimiento. La interfaz (elegir el punto, dibujar el
//   recuadro, ver la curva) no está aquí ✓.
//
// CÓMO TRABAJA (tres pasos, en este orden):
//   1. La plantilla (el rectángulo que el usuario marcó) se busca en el
//      fotograma nuevo, en una ventana alrededor de donde estaba. La búsqueda
//      es EN PIRÁMIDE: primero en la escala más gruesa (barata y con mucho
//      margen) y luego en las más finas ✓.
//   2. El pico de la correlación da la posición ENTERA: la correlación solo
//      se evalúa en posiciones enteras, así que su error es de un píxel.
//   3. El desplazamiento FINO sale de un ajuste por mínimos cuadrados
//      (Gauss-Newton) sobre la imagen: se busca el (dx, dy) que alinea la
//      plantilla con el fotograma nuevo.
//
// POR QUÉ EL AJUSTE Y NO EL PARABOLOEO:
//   El paraboloeo sobre el pico de la correlación da un subpíxel a partir de
//   TRES muestras (la del pico y sus dos vecinas). Funciona, pero la estimate
//   arrastra el sesgo de la rejilla y solo ve tres números del patrón. El
//   ajuste por mínimos cuadrados usa toda la ventana y tiene un mínimo
//   continuo: con un patrón con textura da un error de centésimas de píxel ✓.
#include "tracking/correlation.h"
#include "tracking/image_pyramid.h"

namespace moga::tracking {

// Cómo sigue el tracker.
struct TrackerSettings {
    int pyramidLevels = 4;      // escalas (la original cuenta)
    int searchRadius = 12;      // radio de búsqueda, en píxeles de la escala fina
    double minScore = 0.25;     // por debajo de esto el rasgo se ha perdido
    int refineIterations = 20;  // iteraciones del ajuste por mínimos cuadrados
    int minTemplateSize = 8;    // la plantilla en la escala más gruesa
};

// Lo que devuelve un seguimiento.
struct TrackResult {
    double dx = 0;        // el desplazamiento en x, en píxeles
    double dy = 0;
    double score = 0;     // la correlación en la posición hallada ([-1,1])
    bool tracked = false; // si el rasgo se encontró con confianza
};

// El tracker de un punto: sigue un rasgo de un fotograma al siguiente.
class PointTracker {
public:
    // La plantilla: la región (x, y, w, h) de `image` con el rasgo que se
    // sigue. La posición inicial del rasgo es esa esquina.
    void setTemplate(const GrayImage& image, int x, int y, int w, int h);

    // La máscara de la plantilla (w × h): fuera de ella el rasgo no cuenta.
    // Es lo que permite "seguir con la máscara" ✓.
    void setMask(const GrayImage& mask);

    bool hasTemplate() const { return hasTemplate_; }
    void clear();

    // Sigue el rasgo de `previousFrame` a `currentFrame`.
    //
    // La plantilla se corta del fotograma ANTERIOR (allí está el rasgo) y se
    // busca en el nuevo. El desplazamiento devuelto es el del rasgo entre
    // los dos fotogramas ✓. Si el rasgo no está (o no casa con confianza),
    // `tracked` viene a falso y la posición NO se mueve ✓.
    TrackResult follow(const GrayImage& previousFrame, const GrayImage& currentFrame);

    // La posición actual del rasgo, en píxeles del fotograma en el que está.
    double positionX() const { return positionX_; }
    double positionY() const { return positionY_; }
    void setPosition(double x, double y);

    const TrackerSettings& settings() const { return settings_; }
    void setSettings(const TrackerSettings& settings) { settings_ = settings; }

private:
    TrackerSettings settings_;
    int templateWidth_ = 0;
    int templateHeight_ = 0;
    bool hasTemplate_ = false;
    double positionX_ = 0.0;
    double positionY_ = 0.0;
    GrayImage mask_;
};

} // namespace moga::tracking
