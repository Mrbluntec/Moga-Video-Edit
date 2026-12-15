// Portions derived from Deathcore Studio (AGPL-3.0).
#pragma once
// NÚCLEO · El tracker planar (fase 4 · trackers).
//
// POR QUÉ ESTA PIEZA EXISTE:
//   El tracker de un punto (point_tracker.h) sigue UN rasgo: dice cuánto se
//   ha movido un punto. Eso basta para una capa que solo se traslada.
//
//   El tracker PLANAR sigue una SUPERFICIE: un rectángulo, un cartel, un
//   suelo. No solo dice cuánto se ha movido: dice cómo se ha DEFORMADO. La
//   transformación de un plano a un plano es una HOMOGRAFÍA (una matriz 3×3
//   con 8 grados de libertad) ✓, y con ella se puede corregir una perspectiva,
//   enderezar un rótulo o estabilizar la cámara.
//
//   El movimiento de la cámara es lo mismo visto al revés: si el plano está
//   quieto en el mundo y la cámara se mueve, la homografía que lleva la
//   imagen de un fotograma al siguiente es la del movimiento de la cámara ✓.
//   Invertirla y aplicarla a la imagen corrige el temblor ✓.
//
//   Aquí está la parte PURA: la estimación de la homografía, el RANSAC que la
//   hace robusta a los puntos que mienten, y la estabilización. No depende de
//   la GPU ni de la plataforma: solo de la biblioteca estándar ✓.
#include "tracking/image_pyramid.h"

#include <vector>

namespace moga::tracking {

// Una homografía: la transformación proyectiva de un plano.
//
// Se guarda como una matriz 3×3 (9 números) en orden de fila:
//   h[0] h[1] h[2]
//   h[3] h[4] h[5]
//   h[6] h[7] h[8]
// La convención es la de siempre: un punto (x, y) se lleva a
//   (h0·x + h1·y + h2, h3·x + h4·y + h5) / (h6·x + h7·y + 1) ✓.
// h[8] se supone 1 (la escala de una homografía es indeterminada) ✓.
struct Homography {
    double h[9] = {1, 0, 0, 0, 1, 0, 0, 0, 1};

    // Aplica la homografía a un punto. `w` es el denominador; si está muy
    // cerca de cero (el punto detrás del plano en el espacio proyectivo), el
    // resultado no es válido ✓.
    bool apply(double x, double y, double& outX, double& outY) const;

    // La inversa. Devuelve false si la matriz es singular ✓.
    bool invert(Homography& out) const;

    // La homografía identidad ✓.
    static Homography identity();

    // Una transformación de escala+rotación+traslación en el plano, sin
    // perspectiva. Sirve como punto de partida y para las pruebas ✓.
    static Homography similarity(double scale, double rotationDeg, double tx, double ty);

    bool isIdentity() const;
};

// Un par de puntos que corresponden: el mismo rasgo en dos fotogramas.
struct PointPair {
    double fromX = 0, fromY = 0;
    double toX = 0, toY = 0;
};

// Lo que devuelve el tracker planar.
struct PlanarResult {
    Homography transform;  // de `from` a `to` ✓
    int inliers = 0;       // los puntos que casaron ✓
    double confidence = 0; // [0,1]: los inliers sobre los puntos dados ✓
    bool tracked = false;  // si hubo una solución con confianza ✓
};

// Cómo estima el tracker planar.
struct PlanarSettings {
    int maxIterations = 200;      // iteraciones del RANSAC ✓
    double inlierThreshold = 3.0; // desviación máxima (en píxeles) para ser inlier ✓
    double minInlierRatio = 0.4;  // proporción mínima de inliers para aceptar ✓
    int minPoints = 4;             // menos de cuatro puntos no define una homografía ✓
    unsigned seed = 12345u;        // la semilla del RANSAC (determinista) ✓
};

// La estimación de la homografía.
//
// La estimación directa es un sistema lineal (el DLT normalizado de Hartley):
// con cuatro correspondencias en posición general hay solución única, y con
// más se resuelve por mínimos cuadrados ✓.
//
// Pero en la vida real hay puntos que mienten: una mano tapa el cartel, un
// objeto se mueve, el tracker se equivoca. Por eso se usa RANSAC: se prueban
// muchas combinaciones de cuatro puntos, se toma la que más inliers tiene, y
// luego se refina con todos los inliers ✓.
class PlanarTracker {
public:
    // Estima la homografía de un conjunto de correspondencias (RANSAC).
    //
    // Devuelve `tracked` a falso si no hay suficientes puntos o si el mejor
    // conjunto no llega a la proporción de inliers pedida ✓.
    PlanarResult estimate(const std::vector<PointPair>& pairs, const PlanarSettings& settings) const;

    // Estima la homografía sin RANSAC (todos los puntos son buenos): es la
    // que se usa cuando los puntos vienen refinados ✓.
    static bool estimateDirect(const std::vector<PointPair>& pairs, Homography& out);

    // Aplica una homografía a una imagen: la deforma (sampling bilineal en el
    // destino, con el borde sujeto) ✓.
    //
    // `outputSize` es el tamaño de la imagen resultante; si es (0,0), se usa
    // el de la entrada ✓.
    static GrayImage warp(const GrayImage& image, const Homography& transform, int outputWidth = 0,
                          int outputHeight = 0);

    // La transformación INVERSA (de `to` a `from`): la que deshace el
    // movimiento ✓.
    static bool inverseTransform(const Homography& in, Homography& out);

private:
    static bool estimateNormalized(const std::vector<PointPair>& pairs, Homography& out);
};

// Una similitud: escala + giro + traslación, sin perspectiva.
struct Similarity {
    double scale = 1;
    double rotationRad = 0;
    double tx = 0;
    double ty = 0;

    Homography toHomography() const;

    // La identidad (sin escala, sin giro, sin traslación) ✓.
    static Similarity identity() { return Similarity{}; }

    // La composición a∘b (primero b, luego a) ✓.
    static Similarity compose(const Similarity& a, const Similarity& b);

    // La inversa ✓.
    Similarity inverted() const;
};

// La ESTABILIZACIÓN: quita el temblor y conserva el movimiento.
//
// LA IDEA: el movimiento de la cámara entre dos fotogramas es una homografía.
// El movimiento ACUMULADO (la trayectoria) dice dónde ha acabado la cámara
// respecto del primer fotograma. Si a cada fotograma se le aplica la
// diferencia entre esa trayectoria y una versión SUAVIZADA de ella, la
// imagen queda como si la cámara no hubiera temblado ✓.
//
// LO QUE SE SUAVIZA: la trayectoria, en el espacio de la similitud (escala,
// giro, traslación) — no las matrices de homografía, porque promediarlas no
// da una transformación y puede dejar de ser invertible ✓.
//
// POR QUÉ HAY RETRASO: para suavizar el fotograma i hace falta la trayectoria
// de los fotogramas de alrededor (una ventana centrada). El estabilizador, por
// tanto, entrega la corrección del fotograma i cuando ya ha visto hasta el
// fotograma i + windowSize/2 ✓. Es el mismo retraso que tienen los
// estabilizadores de verdad (el de After Effects, el de ffmpeg): hace falta
// mirar un poco hacia el futuro para saber qué parte del movimiento es
// temblor y qué parte es decisión de la persona.
//
// En el núcleo esto es solo la matemática (el filtro y la composición de
// transformaciones); el bucle de vídeo vive en la plataforma ✓.
class CameraStabilizer {
public:
    // Los ajustes del suavizado.
    struct Settings {
        int windowSize = 15;      // fotogramas de la ventana del suavizado ✓
        double smoothing = 0.85;  // 0 = sin suavizar, 1 = corrección completa ✓
    };

    // Añade el movimiento del fotograma actual (el que lo lleva desde el
    // anterior) y devuelve, en `correction`, la corrección de un fotograma
    // anterior que ya tiene su ventana completa.
    //
    // Devuelve el índice del fotograma al que pertenece la corrección, o -1 si
    // todavía no hay ninguna lista ✓.
    //
    // La corrección es la que hay que APLICAR al fotograma: con ella, el
    // contenido del fotograma queda donde lo pondría la trayectoria
    // suavizada ✓.
    int addAndCorrect(const Homography& cameraMotion, Homography& correction, const Settings& settings);

private:
    // Entrega la corrección del fotograma `index` (ver el .cpp ✓): calcula
    // la trayectoria suavizada hasta ese fotograma y compone la corrección.
    // La llama addAndCorrect cuando la ventana ya está completa y flush
    // para la cola ✓.
    int deliver(int index, Homography& correction, const Settings& settings);

public:

    // Los fotogramas que quedan al final (su ventana nunca se llenará): se
    // corrigen con la ventana parcial ✓.
    void flush(std::vector<Homography>& corrections, const Settings& settings);

    void reset();

    int sampleCount() const { return static_cast<int>(trajectory_.size()); }

    // La trayectoria real acumulada (los movimientos medidos) y la suavizada:
    // la diferencia entre las dos es lo que se corrige ✓.

private:
    // La trayectoria real acumulada hasta el fotograma `index` ✓.
    Similarity accumulatedAt(int index) const;

    // La trayectoria de la cámara: un movimiento por fotograma ✓.
    std::vector<Similarity> trajectory_;
    // La trayectoria real acumulada y la suavizada ✓.
    Similarity accumulated_;
    Similarity accumulatedSmoothed_;
    // El índice del próximo fotograma cuya corrección se entrega ✓.
    int nextCorrection_ = 0;
};

// La homografía de una transformación proyectiva 3D→2D (la de una cámara
// mirando a un plano) a partir de 4 puntos: es la que permite medir la
// perspectiva de un rectángulo ✓.
Homography homographyFromFourPoints(const double src[8], const double dst[8]);

} // namespace moga::tracking
