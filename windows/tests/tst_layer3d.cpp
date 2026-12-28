// 3D layers in the CPU compositor: perspective of a layer through the camera, depth order, camera
// and light layers, undo and the project file round trip. Pixels are measured against a projection
// worked out here by hand, not against the renderer's own maths.

#include "editsession.h"
#include "layer3d.h"
#include "primitives.h"
#include "projectio.h"
#include "renderer.h"
#include "usd.h"

#include <QDataStream>
#include <QFile>
#include <QHash>
#include <QJsonObject>
#include <QPainter>
#include <QTemporaryDir>
#include <QTest>

#include <algorithm>
#include <cmath>
#include <memory>

using namespace moga;

namespace {

constexpr double kPi = 3.14159265358979323846;
const QSize kSize(192, 108);

bool lit(const QImage &image, int x, int y)
{
    if (!QRect(QPoint(0, 0), image.size()).contains(x, y))
        return false;
    const QRgb c = image.pixel(x, y);
    return qRed(c) + qGreen(c) + qBlue(c) > 200;
}

QImage render(const EditSession &s, double time = 0.5)
{
    FrameRenderer r;
    return r.render(s.project(), QString(), time, kSize);
}

} // namespace

class Layer3DTest : public QObject {
    Q_OBJECT

    static EditSession *fresh()
    {
        auto *s = new EditSession;
        s->newProject(1920, 1080, 30);
        return s;
    }

private slots:
    // A layer turned 30 degrees about Y becomes a trapezoid: its far (left) edge is shorter. Measured on
    // the top and bottom edges at one column, against the pinhole projection worked out by hand.
    void rotatedLayerIsATrapezoid()
    {
        std::unique_ptr<EditSession> s(fresh());
        const QString id = s->addSolid(0, {1, 1, 1, 1}, 5);
        QVERIFY(s->setLayer3D(id, "rotY", 30));
        const QImage img = render(*s);
        QCOMPARE(img.size(), kSize);

        const double hw = kSize.width() / 2.0, hh = kSize.height() / 2.0;
        const double d = hh / std::tan(25 * kPi / 180); // default camera: 50 degrees vertical
        const double a = 30 * kPi / 180;
        const double lx = -70; // a column of the layer, measured from the centre
        const double zc = d - std::sin(a) * lx; // rotY: z = -sin(a) * x
        const double sx = hw + d * std::cos(a) * lx / zc;
        const double top = hh - d * hh / zc, bottom = hh + d * hh / zc;
        const int x = int(std::lround(sx));
        QVERIFY2(top > 4 && bottom < kSize.height() - 4, "the test column must be inside the frame");
        QVERIFY(lit(img, x, int(top) + 3));
        QVERIFY(lit(img, x, int(bottom) - 3));
        QVERIFY(!lit(img, x, int(top) - 3));
        QVERIFY(!lit(img, x, int(bottom) + 3));
        // The far edge ends where the projection says; nothing lies beyond it.
        const double left = hw + d * std::cos(a) * -hw / (d + std::sin(a) * hw);
        QVERIFY(!lit(img, int(left) - 3, kSize.height() / 2));
        QVERIFY(lit(img, int(left) + 3, kSize.height() / 2));
        // Nearer edge is taller: more lit rows at the right of the frame than at the left.
        const auto rows = [&](int col) {
            int n = 0;
            for (int y = 0; y < img.height(); ++y)
                n += lit(img, col, y);
            return n;
        };
        QVERIFY(rows(int(left) + 6) < rows(kSize.width() - 4));
    }

    // The 3D switch alone changes nothing; neither does a layer at Z = 0 that does not turn.
    void sameWithoutRotation()
    {
        std::unique_ptr<EditSession> s(fresh());
        const QString id = s->addSolid(0, {0.8, 0.3, 0.1, 1}, 5);
        QVERIFY(s->setClipProperty(id, ClipProperty::Scale, 0.5));
        QVERIFY(s->setClipProperty(id, ClipProperty::X, 0.1));
        const QImage flat = render(*s);
        QVERIFY(s->set3D(id, true));
        const QImage three = render(*s);
        QCOMPARE(three.size(), flat.size());
        int differing = 0;
        for (int y = 0; y < flat.height(); ++y)
            for (int x = 0; x < flat.width(); ++x) {
                const QRgb a = flat.pixel(x, y), b = three.pixel(x, y);
                if (std::abs(qRed(a) - qRed(b)) > 2 || std::abs(qGreen(a) - qGreen(b)) > 2 || std::abs(qBlue(a) - qBlue(b)) > 2)
                    ++differing;
            }
        QVERIFY2(differing <= 4, qPrintable(QString::number(differing)));
    }

    // Depth wins over track order between 3D layers: the nearer one is on top even from the lower track.
    void depthOrder()
    {
        std::unique_ptr<EditSession> s(fresh());
        const QString lower = s->addSolid(0, {0, 1, 0, 1}, 5); // V1, green
        const QString upper = s->addSolid(0, {1, 0, 0, 1}, 5); // V2, red
        QVERIFY(!lower.isEmpty() && !upper.isEmpty());
        QVERIFY(s->set3D(lower, true));
        QVERIFY(s->set3D(upper, true));
        QImage img = render(*s);
        QCOMPARE(img.pixel(96, 54), qRgb(255, 0, 0)); // same depth: track order
        QVERIFY(s->setLayer3D(upper, "posZ", 400)); // red goes back
        img = render(*s);
        QCOMPARE(qGreen(img.pixel(96, 54)) > 200 && qRed(img.pixel(96, 54)) < 50, true);
        QVERIFY(s->setLayer3D(upper, "posZ", -100)); // red comes forward
        img = render(*s);
        QVERIFY(qRed(img.pixel(96, 54)) > 200 && qGreen(img.pixel(96, 54)) < 50);
    }

    // A camera layer moves what the 3D layers show; a layer behind the camera is dropped.
    void cameraLayer()
    {
        std::unique_ptr<EditSession> s(fresh());
        const QString id = s->addSolid(0, {1, 1, 1, 1}, 5);
        QVERIFY(s->setClipProperty(id, ClipProperty::Scale, 0.25));
        QVERIFY(s->set3D(id, true));
        const auto centreOfMass = [](const QImage &img) {
            double sum = 0, n = 0;
            for (int y = 0; y < img.height(); ++y)
                for (int x = 0; x < img.width(); ++x)
                    if (lit(img, x, y)) {
                        sum += x;
                        n += 1;
                    }
            return n ? sum / n : -1.0;
        };
        const double before = centreOfMass(render(*s));
        QVERIFY(std::abs(before - 96) < 2);

        const QString cam = s->addCameraLayer(0, 5, 50);
        QVERIFY(!cam.isEmpty());
        QCOMPARE(s->cameraData(cam).value("enabled").toBool(), true);
        QVERIFY(s->setCamera(cam, "posX", 300));
        QVERIFY(s->setCamera(cam, "poiX", 300)); // looks straight ahead from there
        const double moved = centreOfMass(render(*s));
        QVERIFY2(moved < 96 - 4, qPrintable(QString::number(moved))); // the camera went right: the layer goes left
        QCOMPARE(render(*s).size(), kSize);

        // A camera sitting in front of the layer's plane sees nothing of it.
        QVERIFY(s->setCamera(cam, "posX", 0));
        QVERIFY(s->setCamera(cam, "poiX", 0));
        QVERIFY(s->setCamera(cam, "posZ", 500));
        QVERIFY(s->setCamera(cam, "poiZ", 1000));
        QCOMPARE(centreOfMass(render(*s)), -1.0);
    }

    // A point light darkens a layer that faces away from it.
    void lightShadesTheLayer()
    {
        std::unique_ptr<EditSession> s(fresh());
        const QString id = s->addSolid(0, {1, 1, 1, 1}, 5);
        QVERIFY(s->set3D(id, true));
        const int plain = qRed(render(*s).pixel(96, 54));
        QCOMPARE(plain, 255);
        const QString light = s->addLightLayer(0, 5, "point", "#FFFFFF", 100);
        QVERIFY(!light.isEmpty());
        QVERIFY(s->setLight(light, "posX", 0));
        QVERIFY(s->setLight(light, "posY", 0));
        QVERIFY(s->setLight(light, "posZ", 1500)); // behind the layer: its front is unlit
        QVERIFY(s->setLight(light, "ambient", 0.2));
        const int dark = qRed(render(*s).pixel(96, 54));
        QVERIFY2(dark < 200, qPrintable(QString::number(dark)));
        QVERIFY(s->setLayer3D(id, "acceptsLights", false));
        QCOMPARE(qRed(render(*s).pixel(96, 54)), 255);
    }

    void circleOfConfusion()
    {
        // The Mac's Camera3D.circleOfConfusion: aperture * |z - focus| / z * blur / 100.
        l3d::Camera cam;
        cam.dofEnabled = true;
        cam.dofFocus = 1000;
        cam.dofAperture = 25;
        cam.dofBlur = 100;
        QCOMPARE(cam.circleOfConfusion(1000), 0.0);  // on the focus plane: sharp
        QCOMPARE(cam.circleOfConfusion(2000), 12.5); // 25 * 1000 / 2000
        QCOMPARE(cam.circleOfConfusion(500), 25.0);  // 25 * 500 / 500
        cam.autoFocusPOI = true;
        cam.focusDistance = 500; // focus follows the point of interest
        QCOMPARE(cam.circleOfConfusion(1000), 12.5); // 25 * 500 / 1000
        cam.dofEnabled = false;
        QCOMPARE(cam.circleOfConfusion(2000), 0.0);
        // cameraFrom reads the DoF fields of the camera object, as the project stores them.
        const QJsonObject o{{"posX", 0}, {"posY", 0}, {"posZ", -1000}, {"poiX", 0}, {"poiY", 0}, {"poiZ", 0},
                            {"dofEnabled", true}, {"dofFocus", 800}, {"dofAperture", 10}, {"dofBlur", 50}};
        const l3d::Camera from = l3d::cameraFrom(o, 1080);
        QVERIFY(from.dofEnabled);
        QCOMPARE(from.dofFocus, 800.0);
        QCOMPARE(from.dofAperture, 10.0);
        QCOMPARE(from.dofBlur, 50.0);
        QVERIFY(!from.autoFocusPOI); // Auto-Focus POI stays off unless asked
        // Camera scene effects are read from the same object (Mac Camera3D).
        const l3d::Camera withFx = l3d::cameraFrom(QJsonObject{{"bloom", 40}, {"bloomThreshold", 60}, {"ambientOcclusion", 25}}, 1080);
        QCOMPARE(withFx.bloom, 40.0);
        QCOMPARE(withFx.bloomThreshold, 60.0);
        QCOMPARE(withFx.ambientOcclusion, 25.0);
        const l3d::Camera plainCam = l3d::cameraFrom(QJsonObject{}, 1080);
        QCOMPARE(plainCam.bloom, 0.0);
        QCOMPARE(plainCam.bloomThreshold, 70.0);
        QCOMPARE(plainCam.ambientOcclusion, 0.0);
    }

    void inspectionCamera()
    {
        // The Mac's Viewport3DView: Orbit (yaw -28, pitch 18, 1400 px), Front, Top, Left, Right.
        l3d::InspectState s;
        s.view = l3d::Inspect::Orbit;
        const l3d::Camera orbit = l3d::inspectionCamera(s, 1080);
        QVERIFY(orbit.active);
        QCOMPARE(orbit.fovY, 45.0);
        const double yr = s.yaw * l3d::kDeg, pr = s.pitch * l3d::kDeg;
        QVERIFY(std::abs(orbit.position.x - 1400.0 * std::cos(pr) * std::sin(yr)) < 1e-6);
        QVERIFY(std::abs(orbit.position.y - 1400.0 * std::sin(pr)) < 1e-6);
        QVERIFY(std::abs(orbit.position.z + 1400.0 * std::cos(pr) * std::cos(yr)) < 1e-6);
        QVERIFY(std::abs(l3d::depthOf(orbit, l3d::Vec3{0, 0, 0}) - 1400.0) < 1e-3); // it looks at the origin
        s.view = l3d::Inspect::Front;
        const l3d::Camera front = l3d::inspectionCamera(s, 1080);
        QCOMPARE(front.position.z, -1400.0);
        QVERIFY(std::abs(l3d::depthOf(front, l3d::Vec3{0, 0, 0}) - 1400.0) < 1e-3);
        s.view = l3d::Inspect::Top;
        const l3d::Camera top = l3d::inspectionCamera(s, 1080);
        QCOMPARE(top.position.y, 1400.0);
        QVERIFY(std::abs(l3d::depthOf(top, l3d::Vec3{0, 0, 0}) - 1400.0) < 1e-2);
        s.view = l3d::Inspect::Left;
        QCOMPARE(l3d::inspectionCamera(s, 1080).position.x, -1400.0);
        s.view = l3d::Inspect::Right;
        QCOMPARE(l3d::inspectionCamera(s, 1080).position.x, 1400.0);
    }

    void primitiveMesh()
    {
        // A .moga3d names its shape and colour; every shape makes a mesh of triangles.
        for (const char *shape : {"cube", "sphere", "cylinder", "cone", "torus", "capsule", "pyramid"}) {
            const auto mesh = primitives::parse(QByteArray("{\"shape\": \"") + shape + "\", \"color\": \"E94B3C\"}");
            QVERIFY(mesh.has_value());
            QVERIFY(mesh->triangles.size() >= 6); // the pyramid is 4 sides + 2 base triangles
            QCOMPARE(mesh->color.red(), 0xE9);
            QCOMPARE(mesh->color.green(), 0x4B);
            QCOMPARE(mesh->color.blue(), 0x3C);
        }
        QVERIFY(!primitives::parse("{\"shape\": \"blob\"}").has_value());
        QVERIFY(!primitives::parse("not json").has_value());
        // The rasterizer fills the silhouette and nothing else: a 27 px cube at the centre of a 192×108
        // canvas, through the default camera (a pixel at Z = 0 lands at its own size).
        QImage layer(192, 108, QImage::Format_ARGB32_Premultiplied);
        layer.fill(Qt::transparent);
        const auto cube = primitives::parse("{\"shape\": \"cube\", \"color\": \"FFFFFF\"}");
        QVERIFY(cube.has_value());
        primitives::rasterize(layer, *cube, l3d::scaling(27, 27, 27), l3d::defaultCamera(108), {});
        QCOMPARE(qAlpha(layer.pixel(96, 54)), 255); // the middle of the solid
        QCOMPARE(qAlpha(layer.pixel(2, 2)), 0);     // outside it
    }

    void extrusionOutline()
    {
        // The outline of a picture's opaque part: clockwise around the fill, straight runs compressed.
        QImage picture(64, 64, QImage::Format_ARGB32_Premultiplied);
        picture.fill(Qt::transparent);
        {
            QPainter p(&picture);
            p.fillRect(16, 16, 32, 32, QColor(255, 255, 255));
        }
        const auto loops = primitives::outline(picture);
        QCOMPARE(loops.size(), size_t(1));
        QCOMPARE(loops[0].size(), size_t(4)); // a square: only its four corners
        // A ring: the fill around and the hole inside make two loops.
        {
            QPainter p(&picture);
            p.setCompositionMode(QPainter::CompositionMode_Clear);
            p.fillRect(28, 28, 8, 8, Qt::transparent);
        }
        QCOMPARE(primitives::outline(picture).size(), size_t(2));
        // Nothing opaque: no loops.
        QImage empty(32, 32, QImage::Format_ARGB32_Premultiplied);
        empty.fill(Qt::transparent);
        QVERIFY(primitives::outline(empty).empty());
    }

    void modelFiles()
    {
        // .obj: vertices and faces (a polygon is fanned into triangles); every model is centred and
        // scaled to a longest side of 2.0 (Mac Model3DRenderer.normalize).
        const QByteArray obj("v 0 1 0\nv -1 0 1\nv 1 0 1\nv 1 0 -1\nv -1 0 -1\n"
                             "f 1 2 3\nf 1 3 4\nf 1 4 5\nf 1 5 2\nf 2 3 4 5\n");
        const auto fromObj = primitives::parseModel(obj, QStringLiteral("obj"));
        QVERIFY(fromObj.has_value());
        QCOMPARE(fromObj->triangles.size(), size_t(6)); // 4 side triangles + the base's two
        double lo[3] = {1e9, 1e9, 1e9}, hi[3] = {-1e9, -1e9, -1e9};
        for (const l3d::Vec3 &v : fromObj->vertices) {
            lo[0] = std::min(lo[0], v.x); hi[0] = std::max(hi[0], v.x);
            lo[1] = std::min(lo[1], v.y); hi[1] = std::max(hi[1], v.y);
            lo[2] = std::min(lo[2], v.z); hi[2] = std::max(hi[2], v.z);
        }
        QVERIFY(std::abs(std::max({hi[0] - lo[0], hi[1] - lo[1], hi[2] - lo[2]}) - 2.0) < 1e-6);
        // .stl (binary): one triangle.
        QByteArray stl;
        {
            QDataStream ds(&stl, QIODevice::WriteOnly);
            ds.setByteOrder(QDataStream::LittleEndian);
            ds.setFloatingPointPrecision(QDataStream::SinglePrecision);
            ds.writeRawData(QByteArray(80, '\0').constData(), 80);
            ds << quint32(1);
            for (const float f : {0.f, 0.f, 1.f, 0.f, 0.f, 0.f, 1.f, 0.f, 0.f, 0.f, 1.f, 0.f})
                ds << f;
            ds << quint16(0);
        }
        const auto fromStl = primitives::parseModel(stl, QStringLiteral("stl"));
        QVERIFY(fromStl.has_value());
        QCOMPARE(fromStl->triangles.size(), size_t(1));
        // .glb: the JSON chunk and the binary chunk, one red triangle (its material's baseColorFactor).
        QByteArray json("{\"asset\":{\"version\":\"2.0\"},"
                        "\"meshes\":[{\"primitives\":[{\"attributes\":{\"POSITION\":0},\"indices\":1,\"material\":0}]}],"
                        "\"accessors\":[{\"bufferView\":0,\"componentType\":5126,\"count\":3,\"type\":\"VEC3\"},"
                        "{\"bufferView\":1,\"componentType\":5123,\"count\":3,\"type\":\"SCALAR\"}],"
                        "\"bufferViews\":[{\"buffer\":0,\"byteOffset\":0,\"byteLength\":36},"
                        "{\"buffer\":0,\"byteOffset\":36,\"byteLength\":6}],"
                        "\"buffers\":[{\"byteLength\":42}],"
                        "\"materials\":[{\"pbrMetallicRoughness\":{\"baseColorFactor\":[1,0,0,1]}}]}");
        while (json.size() % 4)
            json.append(' ');
        QByteArray bin;
        {
            QDataStream ds(&bin, QIODevice::WriteOnly);
            ds.setByteOrder(QDataStream::LittleEndian);
            ds.setFloatingPointPrecision(QDataStream::SinglePrecision);
            for (const float f : {0.f, 0.f, 0.f, 1.f, 0.f, 0.f, 0.f, 1.f, 0.f})
                ds << f;
            for (const quint16 i : {quint16(0), quint16(1), quint16(2)})
                ds << i;
        }
        QByteArray glb;
        {
            QDataStream ds(&glb, QIODevice::WriteOnly);
            ds.setByteOrder(QDataStream::LittleEndian);
            ds << quint32(0x46546C67u) << quint32(2)
               << quint32(12 + 8 + json.size() + 8 + bin.size());
            ds << quint32(json.size()) << quint32(0x4E4F534Au);
            ds.writeRawData(json.constData(), json.size());
            ds << quint32(bin.size()) << quint32(0x004E4942u);
            ds.writeRawData(bin.constData(), bin.size());
        }
        const auto fromGlb = primitives::parseModel(glb, QStringLiteral("glb"));
        QVERIFY(fromGlb.has_value());
        QCOMPARE(fromGlb->triangles.size(), size_t(1));
        QCOMPARE(fromGlb->color.red(), 255);
        QCOMPARE(fromGlb->color.green(), 0);
        // Garbage or an unknown extension is not a model.
        QVERIFY(!primitives::parseModel(QByteArray("hello"), QStringLiteral("glb")).has_value());
        QVERIFY(!primitives::parseModel(obj, QStringLiteral("xyz")).has_value());
    }

    void materialShading()
    {
        // Mac Layer3D material options: multipliers on ambient, diffuse and specular; shininess on
        // the exponent; the PBR pair (metalness lowers the diffuse, roughness spreads the highlight).
        l3d::Light ambient;
        ambient.kind = QStringLiteral("ambient");
        ambient.intensity = 1.0;
        const std::vector<l3d::Light> lights{ambient};
        QCOMPARE(l3d::shadeAt(lights, {0, 0, -1}, {0, 0, 0}, {0, 0, -100}).dr, 1.0);
        l3d::Material half;
        half.ambient = 0.5;
        QCOMPARE(l3d::shadeAt(lights, {0, 0, -1}, {0, 0, 0}, {0, 0, -100}, half).dr, 0.5);
        l3d::Material off;
        off.acceptsLights = false;
        QCOMPARE(l3d::shadeAt(lights, {0, 0, -1}, {0, 0, 0}, {0, 0, -100}, off).dr, 1.0); // unshaded
        // materialOf reads the layer3D object (Mac defaults: multipliers 1, no PBR).
        const l3d::Material m = l3d::materialOf(QJsonObject{{"matAmbient", 0.4}, {"matDiffuse", 0.7},
                                                            {"matSpecular", 1.5}, {"matShininess", 2.0},
                                                            {"matMetal", 0.8}, {"matRough", 0.25}});
        QCOMPARE(m.ambient, 0.4);
        QCOMPARE(m.diffuse, 0.7);
        QCOMPARE(m.specular, 1.5);
        QCOMPARE(m.shininess, 2.0);
        QVERIFY(m.metal.has_value() && *m.metal == 0.8);
        QVERIFY(m.rough.has_value() && *m.rough == 0.25);
        QVERIFY(m.isPBR());
        QVERIFY(m.acceptsLights);
        const l3d::Material d = l3d::materialOf(QJsonObject{});
        QCOMPARE(d.ambient, 1.0);
        QVERIFY(!d.isPBR());
        QVERIFY(d.acceptsLights);
    }

    void gltfFile()
    {
        // .gltf (glTF JSON): its buffers are .bin files next to it or data: URIs inside the JSON.
        QByteArray bin;
        {
            QDataStream ds(&bin, QIODevice::WriteOnly);
            ds.setByteOrder(QDataStream::LittleEndian);
            ds.setFloatingPointPrecision(QDataStream::SinglePrecision);
            for (const float f : {0.f, 0.f, 0.f, 1.f, 0.f, 0.f, 0.f, 1.f, 0.f})
                ds << f;
            for (const quint16 i : {quint16(0), quint16(1), quint16(2)})
                ds << i;
        }
        const QByteArray json("{\"asset\":{\"version\":\"2.0\"},"
                              "\"meshes\":[{\"primitives\":[{\"attributes\":{\"POSITION\":0},\"indices\":1}]}],"
                              "\"accessors\":[{\"bufferView\":0,\"componentType\":5126,\"count\":3,\"type\":\"VEC3\"},"
                              "{\"bufferView\":1,\"componentType\":5123,\"count\":3,\"type\":\"SCALAR\"}],"
                              "\"bufferViews\":[{\"buffer\":0,\"byteOffset\":0,\"byteLength\":36},"
                              "{\"buffer\":0,\"byteOffset\":36,\"byteLength\":6}],"
                              "\"buffers\":[{\"byteLength\":42,\"uri\":\"mesh.bin\"}]}");
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        {
            QFile f(dir.filePath(QStringLiteral("mesh.bin")));
            QVERIFY(f.open(QIODevice::WriteOnly));
            f.write(bin);
        }
        const auto fromFile = primitives::parseModel(json, QStringLiteral("gltf"), dir.path());
        QVERIFY(fromFile.has_value());
        QCOMPARE(fromFile->triangles.size(), size_t(1));
        // The same bytes as a data: URI inside the JSON.
        QByteArray inlineJson("{\"asset\":{\"version\":\"2.0\"},"
                              "\"meshes\":[{\"primitives\":[{\"attributes\":{\"POSITION\":0},\"indices\":1}]}],"
                              "\"accessors\":[{\"bufferView\":0,\"componentType\":5126,\"count\":3,\"type\":\"VEC3\"},"
                              "{\"bufferView\":1,\"componentType\":5123,\"count\":3,\"type\":\"SCALAR\"}],"
                              "\"bufferViews\":[{\"buffer\":0,\"byteOffset\":0,\"byteLength\":36},"
                              "{\"buffer\":0,\"byteOffset\":36,\"byteLength\":6}],"
                              "\"buffers\":[{\"byteLength\":42,\"uri\":\"data:application/octet-stream;base64,");
        inlineJson += bin.toBase64();
        inlineJson += "\"}]}";
        const auto fromData = primitives::parseModel(inlineJson, QStringLiteral("gltf"));
        QVERIFY(fromData.has_value());
        QCOMPARE(fromData->triangles.size(), size_t(1));
        // Without the .bin beside it the external buffer is not found: not a model.
        QVERIFY(!primitives::parseModel(json, QStringLiteral("gltf"), QString()).has_value());
    }

    // A card in front of a wall, lit from the left: its shadow falls to the right, where the geometry says.
    void shadows_data()
    {
        QTest::addColumn<QString>("kind");
        QTest::newRow("directional") << "directional";
        QTest::newRow("spot") << "spot";
    }
    void shadows()
    {
        QFETCH(QString, kind);
        std::unique_ptr<EditSession> s(fresh());
        const QString wall = s->addSolid(0, {1, 1, 1, 1}, 5), card = s->addSolid(0, {1, 0, 0, 1}, 5);
        QVERIFY(s->setLayer3D(wall, "posZ", 300));
        QVERIFY(s->setClipProperty(wall, ClipProperty::Scale, 2));
        QVERIFY(s->set3D(card, true));
        QVERIFY(s->setClipProperty(card, ClipProperty::Scale, 0.2)); // 384 x 216, at Z = 0
        const QString light = s->addLightLayer(0, 5, kind, "#FFFFFF", 100);
        for (const auto &[key, value] : {std::pair{"posX", -500.0}, {"posY", 0.0}, {"posZ", -1000.0}, {"targetX", 0.0},
                                         {"targetY", 0.0}, {"targetZ", 0.0}, {"ambient", 0.2}, {"specular", 0.0}, {"coneAngle", 100.0}})
            s->setLight(light, key, value);
        // World (300, 0) on the wall is behind the card for the light, and world (-300, 0) is not. Both are seen
        // beside the card: 300 * 1158 / 1458 = 238 px from the centre, 24 on this canvas.
        const auto shaded = [&] { return qRed(render(*s).pixel(120, 54)); };
        const auto open = [&] { return qRed(render(*s).pixel(72, 54)); };
        const int without = shaded(), before = open();
        QVERIFY(without > 150);
        QVERIFY(s->setLight(light, "castsShadows", true));
        const int dark = shaded();
        QVERIFY2(dark < without / 2, qPrintable(QString("%1 of %2").arg(dark).arg(without)));
        QCOMPARE(open(), before);                                // no acne where nothing is in the way
        QVERIFY(qRed(render(*s).pixel(120, 80)) > dark * 3 / 2); // below the card's shadow the wall is lit
        // Darkness is a percentage of the light (85 when it is not set, as on the Mac).
        QVERIFY(s->setLight(light, "shadowDarkness", 85));
        QCOMPARE(shaded(), dark);
        QVERIFY(s->setLight(light, "shadowDarkness", 40));
        QVERIFY(shaded() > dark && shaded() < without);
        QVERIFY(s->setLight(light, "shadowDarkness", 100));
        QVERIFY(shaded() < dark);
        QVERIFY(s->setLayer3D(card, "castsShadows", false)); // a layer can step out of the shadows
        QCOMPARE(shaded(), without);
        QVERIFY(!unsupportedFeatures(s->project()).contains("3D shadows"));
    }

    // A picture's transparent part lets the light through, and a point light casts nothing (like the Mac).
    void shadowOfAlpha()
    {
        QTemporaryDir dir;
        QImage half(400, 200, QImage::Format_ARGB32_Premultiplied);
        half.fill(Qt::transparent);
        {
            QPainter p(&half);
            p.fillRect(0, 0, 400, 100, Qt::red); // only the top half is opaque
        }
        shadow3d::Caster caster;
        caster.coverage = half;
        const auto v = [](double x, double y, double u, double w) { return shadow3d::Caster::Vertex{{x, y, 0}, u, w}; };
        caster.triangles = {v(-100, -100, 0, 0), v(100, -100, 1, 0), v(100, 100, 1, 1),
                            v(-100, -100, 0, 0), v(100, 100, 1, 1), v(-100, 100, 0, 1)};
        l3d::Light light;
        light.kind = QStringLiteral("directional");
        light.position = {0, 0, -1000};
        light.castsShadows = true;
        light.darkness = 1;
        const auto map = shadow3d::Map::build(light, {caster});
        QVERIFY(map.has_value());
        QCOMPARE(map->loss({0, -50, 200}, {0, 0, 1}, -1, false), 1.0);
        QCOMPARE(map->loss({0, 50, 200}, {0, 0, 1}, -1, false), 0.0);
        QCOMPARE(map->loss({0, -50, -200}, {0, 0, 1}, -1, false), 0.0); // in front of the caster
        QCOMPARE(map->loss({500, 0, 200}, {0, 0, 1}, -1, false), 0.0);
        QCOMPARE(map->loss({0, -50, 0}, {0, 0, 1}, 0, false), 0.0); // it does not shade itself
        light.kind = QStringLiteral("point");
        QVERIFY(!shadow3d::Map::build(light, {caster}).has_value());
    }

    // A smaller canvas (the preview) shows the export's perspective: depths shrink with it.
    void previewMatchesExport()
    {
        std::unique_ptr<EditSession> s(fresh());
        const QString id = s->addSolid(0, {1, 1, 1, 1}, 5);
        QVERIFY(s->setClipProperty(id, ClipProperty::Scale, 0.5));
        QVERIFY(s->setLayer3D(id, "posZ", 1158)); // twice the default camera's distance: half the size
        const auto width = [&](QSize size) {
            const QImage img = FrameRenderer().render(s->project(), QString(), 0.5, size);
            int n = 0;
            for (int x = 0; x < img.width(); ++x)
                n += lit(img, x, img.height() / 2);
            return double(n) / img.width();
        };
        QVERIFY2(std::abs(width({1920, 1080}) - 0.25) < 0.01, qPrintable(QString::number(width({1920, 1080}))));
        QVERIFY2(std::abs(width({480, 270}) - 0.25) < 0.01, qPrintable(QString::number(width({480, 270}))));
        const QString cam = s->addCameraLayer(0, 5, 50);
        QVERIFY(s->setCamera(cam, "posZ", -2000));
        QVERIFY(s->setCamera(cam, "posX", 400));
        QVERIFY(std::abs(width({1920, 1080}) - width({480, 270})) < 0.01);
    }

    // A layer that crosses the camera's plane keeps the part in front of it.
    void crossesTheCamera()
    {
        std::unique_ptr<EditSession> s(fresh());
        const QString id = s->addSolid(0, {1, 1, 1, 1}, 5);
        QVERIFY(s->setClipProperty(id, ClipProperty::Scale, 3)); // 5760 px wide, the camera 1158 away
        QVERIFY(s->setLayer3D(id, "rotY", 60));
        const QImage img = render(*s);
        // rotY 60: x = lx / 2, z = -0.866 lx. The side with lx > 0 comes at the camera and passes it.
        QVERIFY(lit(img, 96, 54));
        QVERIFY(lit(img, 190, 54)); // the near side reaches the edge of the frame
        // The far edge: lx = -2880 -> x = -1440, z = 2494: 1440 * 1158 / 3652 = 457 px, 46 on this canvas.
        QVERIFY(lit(img, 96 - 43, 54));
        QVERIFY(!lit(img, 96 - 49, 54));
        // A solid cut by the camera's plane is drawn too: a face half in front, half behind.
        primitives::Mesh mesh;
        mesh.color = Qt::white;
        mesh.vertices = {{-50, 20, 500}, {50, 20, 500}, {0, 20, -500}};
        mesh.triangles = {{0, 1, 2}};
        l3d::Camera cam;
        QImage layer(192, 108, QImage::Format_ARGB32_Premultiplied);
        layer.fill(Qt::transparent);
        primitives::rasterize(layer, mesh, {}, cam, {});
        QCOMPARE(qAlpha(layer.pixel(96, 100)), 255); // the floor goes on under the camera
        QCOMPARE(qAlpha(layer.pixel(96, 30)), 0);
    }

    // With every track taken, a new camera, light or null still lands at the playhead, on a track of its own.
    void rigLandsAtThePlayhead()
    {
        std::unique_ptr<EditSession> s(fresh());
        for (int i = 0; i < 3; ++i)
            s->addSolid(0, {1, 1, 1, 1}, 5);
        for (const QString &id : {s->addCameraLayer(0, 5, 50), s->addLightLayer(0, 5, "point"), s->addNull3D(0, 5)}) {
            QVERIFY(!id.isEmpty());
            for (const Clip &c : s->project().clips)
                if (c.id == id)
                    QCOMPARE(c.start, 0.0);
        }
    }

    // A camera and a light with a parent move with it.
    void parentsOfCameraAndLight()
    {
        std::unique_ptr<EditSession> s(fresh());
        const QString id = s->addSolid(0, {1, 1, 1, 1}, 5), null = s->addSolid(0, {0, 0, 1, 1}, 5);
        QVERIFY(s->setClipProperty(id, ClipProperty::Scale, 0.2));
        QVERIFY(s->set3D(id, true));
        QVERIFY(s->set3D(null, true));
        const QString cam = s->addCameraLayer(0, 5, 50), light = s->addLightLayer(0, 5, "point", "#FFFFFF", 100);
        for (const char *key : {"posX", "posY", "poiX", "poiY", "poiZ"})
            s->setCamera(cam, key, 0);
        s->setCamera(cam, "posZ", -1158);
        QVERIFY(s->setCamera(cam, "fov", 50)); // a 50 mm lens is 22.9 degrees
        for (const auto &[key, value] : {std::pair{"posX", 0.0}, {"posY", 0.0}, {"posZ", -800.0}})
            s->setLight(light, key, value);
        QVERIFY(s->setParent(cam, null));
        QVERIFY(s->setParent(light, null));
        QVERIFY(s->setClipProperty(null, ClipProperty::X, 0.25)); // 480 px to the right
        const auto at = FrameRenderer::gizmo(s->activeComposition(), id, 1.0);
        QVERIFY(at.has_value());
        QVERIFY2(std::abs(at->origin.x() - 0.25) < 0.002, qPrintable(QString::number(at->origin.x()))); // the camera went right
        const auto lamp = FrameRenderer::gizmo(s->activeComposition(), light, 1.0);
        QVERIFY(lamp.has_value());
        QVERIFY(std::abs(lamp->origin.x() - 0.5) < 0.002); // it moves with the camera: same place on screen
        QCOMPARE(lamp->position[0], 0.0);                  // its own numbers stay in the parent's space
        QVERIFY(s->setParent(light, QString()));
        QVERIFY(std::abs(FrameRenderer::gizmo(s->activeComposition(), light, 1.0)->origin.x() - 0.5) > 0.2);
    }

    void colladaAndNodes()
    {
        // Two instances of one unit square, one of them moved, turned and scaled; Z up; two colours.
        const QByteArray dae("<?xml version=\"1.0\"?>\n"
            "<COLLADA xmlns=\"http://www.collada.org/2005/11/COLLADASchema\" version=\"1.4.1\">\n"
            "<asset><up_axis>Z_UP</up_axis></asset>\n"
            "<library_effects><effect id=\"fx\"><profile_COMMON><technique sid=\"c\"><lambert><diffuse><color>1 0 0 1</color></diffuse></lambert></technique></profile_COMMON></effect></library_effects>\n"
            "<library_materials><material id=\"red\"><instance_effect url=\"#fx\"/></material></library_materials>\n"
            "<library_geometries><geometry id=\"g\"><mesh>\n"
            "<source id=\"p\"><float_array id=\"pa\" count=\"12\">0 0 0  1 0 0  1 0 1  0 0 1</float_array><technique_common><accessor source=\"#pa\" count=\"4\" stride=\"3\"/></technique_common></source>\n"
            "<source id=\"n\"><float_array id=\"na\" count=\"3\">0 1 0</float_array></source>\n"
            "<vertices id=\"v\"><input semantic=\"POSITION\" source=\"#p\"/></vertices>\n"
            "<polylist count=\"1\" material=\"M\"><input semantic=\"VERTEX\" source=\"#v\" offset=\"0\"/><input semantic=\"NORMAL\" source=\"#n\" offset=\"1\"/><vcount>4</vcount><p>0 0 1 0 2 0 3 0</p></polylist>\n"
            "</mesh></geometry></library_geometries>\n"
            "<library_visual_scenes><visual_scene id=\"s\">\n"
            "<node id=\"a\"><instance_geometry url=\"#g\"><bind_material><technique_common><instance_material symbol=\"M\" target=\"#red\"/></technique_common></bind_material></instance_geometry></node>\n"
            "<node id=\"b\"><translate>0 0 3</translate><rotate>0 0 1 180</rotate><node><scale>2 1 1</scale><instance_geometry url=\"#g\"/></node></node>\n"
            "</visual_scene></library_visual_scenes>\n"
            "<scene><instance_visual_scene url=\"#s\"/></scene></COLLADA>");
        const auto m = primitives::parseModel(dae, QStringLiteral("DAE"));
        QVERIFY(m.has_value());
        QCOMPARE(m->triangles.size(), size_t(4));
        QCOMPARE(m->paints.size(), size_t(1));
        QCOMPARE(m->paints[0], QColor(255, 0, 0));
        QCOMPARE(m->triangles[0].paint, 0);
        QCOMPARE(m->triangles[2].paint, -1);
        // In the file: a is x 0..1, z 0..1; b is x -2..0, z 3..4. Up is 4 long: k = 0.5, centre (-0.5, 2).
        const auto near = [](l3d::Vec3 v, double x, double y, double z) {
            return std::abs(v.x - x) < 1e-9 && std::abs(v.y - y) < 1e-9 && std::abs(v.z - z) < 1e-9;
        };
        QVERIFY(near(m->vertices[0], 0.25, 1, 0));  // the file's floor is at the bottom (Y down)
        QVERIFY(near(m->vertices[2], 0.75, 0.5, 0));
        QVERIFY(near(m->vertices[5], -0.75, -0.5, 0)); // (1, 0, 0) doubled, turned half a circle and raised 3
        QVERIFY(!primitives::parseDae("<COLLADA").has_value());
        QVERIFY(!primitives::parseDae("<x/>").has_value());

        // glTF: the scene's nodes place the meshes (translation, rotation, scale, and a child of a parent).
        QByteArray buffer;
        {
            QDataStream ds(&buffer, QIODevice::WriteOnly);
            ds.setByteOrder(QDataStream::LittleEndian);
            ds.setFloatingPointPrecision(QDataStream::SinglePrecision);
            for (const float f : {0.f, 0.f, 0.f, 1.f, 0.f, 0.f, 0.f, 1.f, 0.f})
                ds << f;
        }
        const QByteArray gltf = QByteArray("{\"buffers\":[{\"byteLength\":36,\"uri\":\"data:application/octet-stream;base64,") + buffer.toBase64()
            + "\"}],\"bufferViews\":[{\"buffer\":0,\"byteLength\":36}],\"accessors\":[{\"bufferView\":0,\"componentType\":5126,\"count\":3,\"type\":\"VEC3\"}],\n"
            "\"meshes\":[{\"primitives\":[{\"attributes\":{\"POSITION\":0},\"material\":0}]},{\"primitives\":[{\"attributes\":{\"POSITION\":0},\"material\":1}]}],\n"
            "\"materials\":[{\"pbrMetallicRoughness\":{\"baseColorFactor\":[1,0,0,1]}},{\"pbrMetallicRoughness\":{\"baseColorFactor\":[0,0,1,1]}}],\n"
            "\"nodes\":[{\"mesh\":0,\"children\":[1]},{\"mesh\":1,\"translation\":[0,3,0],\"rotation\":[0,0,1,0],\"scale\":[2,1,1]},{\"mesh\":0}],\n"
            "\"scenes\":[{\"nodes\":[0]}]}";
        const auto g = primitives::parseModel(gltf, QStringLiteral("gltf"));
        QVERIFY(g.has_value());
        QCOMPARE(g->triangles.size(), size_t(2)); // node 2 is not in the scene
        QCOMPARE(g->paints[size_t(g->triangles[0].paint)], QColor(255, 0, 0));
        QCOMPARE(g->paints[size_t(g->triangles[1].paint)], QColor(0, 0, 255));
        // a: x 0..1, y 0..1; b: x -2..0, y 2..3. Both sides 3 long: k = 2/3, centre (-0.5, 1.5).
        QVERIFY(near(g->vertices[0], 1.0 / 3, 1, 0));
        QVERIFY(near(g->vertices[4], -1, -1, 0)); // (1, 0) -> (-2, 3)
        // .usdz: written by Apple's usdcat and usdzip; the points below come from the USD library itself (the file
        // has a Z up axis, a pivot, rotateXYZ, a quaternion, a matrix, a time sample, a hidden mesh, two materials
        // on one mesh and a displayColor on the other).
        QFile usdz(QStringLiteral(MOGA_TEST_DATA "/scene.usdz"));
        QVERIFY(usdz.open(QIODevice::ReadOnly));
        const QByteArray packed = usdz.readAll();
        const auto u = usd::parse(packed);
        QVERIFY(u.has_value());
        QCOMPARE(u->vertices.size(), size_t(84));
        QCOMPARE(u->triangles.size(), size_t(129));
        for (const l3d::Vec3 want : {l3d::Vec3{-0.571765, 2.534245, 0.630795},
                                   l3d::Vec3{1.385643, 2.988104, -6.014520},
                                   l3d::Vec3{1.898859, 4.207709, -5.970054},
                                   l3d::Vec3{2.847047, 4.426114, -5.617460},
                                   l3d::Vec3{8.622102, -15.635257, 14.789524},
                                   l3d::Vec3{9.045074, -15.408385, 14.929607},
                                   l3d::Vec3{7.832291, -14.693997, 15.649889}}) {
            double best = 1e9;
            for (const l3d::Vec3 &v : u->vertices)
                best = std::min(best, l3d::length(l3d::Vec3{want.x, -want.z, want.y} - v));
            QVERIFY2(best < 1e-5, qPrintable(QString::number(best)));
        }
        QHash<QString, int> colours;
        for (const primitives::Mesh::Tri &t : u->triangles)
            ++colours[u->paints[size_t(t.paint)].name()];
        QCOMPARE(colours, (QHash<QString, int>{{"#ff0000", 64}, {"#0000ff", 64}, {"#00ff00", 1}}));
        QVERIFY(primitives::parseModel(packed, QStringLiteral("usdz")).has_value());
        for (qsizetype n = 0; n < packed.size(); n += 97) // a cut file is refused, not read past its end
            (void)usd::parse(packed.left(n));

        // A node that is its own child does not hang.
        QByteArray loop = gltf;
        loop.replace("\"children\":[1]", "\"children\":[0]");
        QVERIFY(primitives::parseModel(loop, QStringLiteral("gltf")).has_value());
    }

    void keyframesUndoAndRoundTrip()
    {
        std::unique_ptr<EditSession> s(fresh());
        const QString id = s->addSolid(0, {1, 1, 1, 1}, 4);
        QVERIFY(s->setLayer3D(id, "rotY", 10));
        QVERIFY(s->toggleKeyframe(id, "rotY", 0));
        QVERIFY(s->setKeyframe(id, "rotY", 2, 40));
        QCOMPARE(s->trackValue(id, "rotY", 2), 40.0);
        QVERIFY(s->setLayer3D(id, "rotY", 25, 1.0)); // an animated value becomes a key at the time
        QCOMPARE(s->keyframes(id, "rotY").size(), 3);
        const QString cam = s->addCameraLayer(0, 4, 35, false);
        QVERIFY(s->setCamera(cam, "rotX", 5));
        QVERIFY(s->toggleKeyframe(cam, "cam.posZ", 0));
        QVERIFY(s->setKeyframe(cam, "cam.posZ", 3, -400));
        QVERIFY(s->setLight(s->addLightLayer(0, 4, "spot", "#FFE4B5", 150, true), "coneAngle", 40));
        QVERIFY(s->addNull3D(0, 4).size() > 0);
        QVERIFY(s->setCamera(QString(), "enabled", true)); // the sequence's own camera
        QVERIFY(s->setCamera(QString(), "fov", 70));

        QString error;
        auto parsed = parseDocument(serializeDocument(s->document()), &error);
        QVERIFY2(parsed, qPrintable(error));
        const Project &p = parsed->project;
        QCOMPARE(p.raw.value("camera3D").toObject().value("fov").toDouble(), 70.0);
        int cameras = 0, lights = 0, nulls = 0;
        for (const Clip &c : p.clips) {
            if (c.kind == "camera") {
                ++cameras;
                QCOMPARE(c.raw.value("camera3D").toObject().value("twoNode").toBool(true), false);
                QVERIFY(c.raw.value("anim").toObject().value("tracks").toObject().contains("cam.posZ"));
            } else if (c.kind == "light") {
                ++lights;
                QCOMPARE(c.raw.value("light3D").toObject().value("kind").toString(), QString("spot"));
                QCOMPARE(c.raw.value("light3D").toObject().value("castsShadows").toBool(), true);
            } else if (c.raw.value("layer3D").toObject().value("is3D").toBool() && c.id != id) {
                ++nulls;
            } else if (c.id == id) {
                QCOMPARE(c.raw.value("layer3D").toObject().value("rotY").toDouble(), 10.0);
            }
        }
        QCOMPARE(cameras, 1);
        QCOMPARE(lights, 1);
        QCOMPARE(nulls, 1);

        QVERIFY(s->undo()); // the sequence camera's fov
        QCOMPARE(s->cameraData(QString()).value("fov").toDouble(50), 50.0);
        QVERIFY(s->redo());
        QVERIFY(!s->setCamera(id, "posX", 1)); // not a camera layer
        QVERIFY(!s->setLayer3D(cam, "posZ", 1)); // a camera is not a 3D layer
        QVERIFY(!s->setLight(QString(), "kind", "laser"));
    }
};

QTEST_GUILESS_MAIN(Layer3DTest)
#include "tst_layer3d.moc"
