// 3D layers in the CPU compositor: perspective of a layer through the camera, depth order, camera
// and light layers, undo and the project file round trip. Pixels are measured against a projection
// worked out here by hand, not against the renderer's own maths.

#include "editsession.h"
#include "layer3d.h"
#include "primitives.h"
#include "projectio.h"
#include "renderer.h"

#include <QDataStream>
#include <QFile>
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
            const auto mesh = primitives::parse(QByteArray(R"({"shape": ")") + shape + R"(", "color": "E94B3C"})");
            QVERIFY(mesh.has_value());
            QVERIFY(mesh->triangles.size() >= 12);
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
        const auto cube = primitives::parse(R"({"shape": "cube", "color": "FFFFFF"})");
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
