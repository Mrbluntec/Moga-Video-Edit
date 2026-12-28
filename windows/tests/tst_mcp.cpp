// The MCP server: the catalogue of the Mac app, the HTTP transport on loopback, the validation of
// arguments, and a real edit session driven through the tools.
#include "analyze.h"
#include "mcpdownload.h"
#include "mcpserver.h"
#include "transcripts.h"
#include "projectcontroller.h"
#include "recentprojects.h"

#include <QXmlStreamReader>
#include <QElapsedTimer>
#include <QEventLoop>
#include <QFile>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QNetworkAccessManager>
#include <QNetworkReply>
#include <QSet>
#include <QSignalSpy>
#include <QPainter>
#include <QStandardPaths>
#include <QStorageInfo>
#include <QTcpServer>
#include <QTcpSocket>
#include <QTemporaryDir>
#include <QtTest>

using namespace moga::mcp;

namespace {
QString dataPath(const QString &name) { return QString::fromUtf8(MOGA_TEST_DATA) + QLatin1Char('/') + name; }

// 16-bit mono WAV of `seconds`, its samples given by `at(time)`.
template <typename F> QByteArray wav(double seconds, F at)
{
    constexpr int rate = 48000;
    const int n = int(seconds * rate);
    QByteArray out;
    QDataStream s(&out, QIODevice::WriteOnly);
    s.setByteOrder(QDataStream::LittleEndian);
    s.writeRawData("RIFF", 4);
    s << quint32(36 + n * 2);
    s.writeRawData("WAVEfmt ", 8);
    s << quint32(16) << quint16(1) << quint16(1) << quint32(rate) << quint32(rate * 2) << quint16(2) << quint16(16);
    s.writeRawData("data", 4);
    s << quint32(n * 2);
    for (int i = 0; i < n; ++i)
        s << qint16(std::lround(at(double(i) / rate) * 32000));
    return out;
}

double tone(double t) { return 0.5 * std::sin(2 * 3.14159265358979 * 220 * t); }
// Two bursts a second long with silence between and after.
double talking(double t) { return t < 1 || (t >= 2.5 && t < 3.5) ? tone(t) : 0; }
// A low thump every half second: 120 BPM.
double clicks(double t)
{
    const double since = std::fmod(t, 0.5);
    return since < 0.08 ? 0.9 * std::exp(-since * 50) * std::sin(2 * 3.14159265358979 * 80 * since) : 0;
}

void writeFile(const QString &path, const QByteArray &bytes)
{
    QFile file(path);
    QVERIFY(file.open(QIODevice::WriteOnly));
    file.write(bytes);
}
}

class TestMcp : public QObject {
    Q_OBJECT

    ProjectController *c = nullptr;
    RecentProjects history{true};
    Tools *tools = nullptr;
    Server *server = nullptr;

    // tools/call straight into the server; returns the parsed text payload (or {} for an image).
    QJsonObject call(const QString &name, const QJsonObject &args, bool *isError = nullptr, QJsonObject *raw = nullptr)
    {
        const QJsonObject request{{"jsonrpc", "2.0"}, {"id", 7}, {"method", "tools/call"},
                                  {"params", QJsonObject{{"name", name}, {"arguments", args}}}};
        QJsonValue out;
        bool got = false;
        server->handle(request, [&](const QJsonValue &v) { out = v; got = true; });
        for (int i = 0; i < 600 && !got; ++i)
            QTest::qWait(50);
        if (!got) {
            QTest::qFail(qPrintable(name + ": no answer"), __FILE__, __LINE__);
            return {};
        }
        const QJsonObject result = out.toObject().value("result").toObject();
        if (raw)
            *raw = result;
        if (isError)
            *isError = result.value("isError").toBool();
        const QJsonObject first = result.value("content").toArray().first().toObject();
        if (first.value("type").toString() != QLatin1String("text"))
            return {};
        const QJsonDocument doc = QJsonDocument::fromJson(first.value("text").toString().toUtf8());
        return doc.isObject() ? doc.object() : QJsonObject{{"text", first.value("text").toString()}};
    }

    QString errorOf(const QString &name, const QJsonObject &args)
    {
        bool isError = false;
        const QJsonObject o = call(name, args, &isError);
        if (!isError)
            return {};
        return o.value("text").toString();
    }

private slots:
    void initTestCase()
    {
        QStandardPaths::setTestModeEnabled(true); // caches and downloads stay out of the person's folders
        QCoreApplication::setOrganizationName(QStringLiteral("MogaVideoEditTests"));
        c = new ProjectController;
        tools = new Tools(c, history);
        server = new Server(tools);
        QVERIFY2(server->listen(0), qPrintable(server->errorString()));
    }

    void cleanupTestCase()
    {
        delete server;
        delete tools;
        delete c;
    }

    // Batch A at the controller: clipboard, "Show time as", marker panel and Sequence fields.
    void batchAController()
    {
        QVERIFY(call("new_project", {{"width", 1280}, {"height", 720}, {"fps", 30}}).value("ok").toBool());
        // Show time as
        QCOMPARE(c->timeStyle(), QString("timecode"));
        QCOMPARE(c->timecode(5.5), QString("00:00:05:15"));
        c->setPref("timeStyle", "simple");
        QCOMPARE(c->timeStyle(), QString("simple"));
        QCOMPARE(c->timecode(5.5), QString("0:05.50"));
        QCOMPARE(c->parseTime("0:05.50"), 5.5);
        QCOMPARE(c->parseTime("hola"), -1.0);
        QCOMPARE(c->rulerLabel(5, 1), QString("0:05"));
        c->setPref("timeStyle", "timecode");
        QCOMPARE(c->timecode(5.5), QString("00:00:05:15"));
        QCOMPARE(c->parseTime("00:00:05:15"), 5.5);

        // Clipboard: copy, paste at the playhead, one undo step
        c->addSolid();
        QCOMPARE(c->selection().size(), 1);
        const QString original = c->selection().first();
        QCOMPARE(c->clipboardCount(), 0);
        c->copySelection();
        QCOMPARE(c->clipboardCount(), 1);
        // The playhead stops at the end of the timeline, so paste there.
        const double end = c->composition().value("duration").toDouble();
        QVERIFY(end > 0);
        c->setPlayhead(end);
        c->pasteClips();
        QCOMPARE(c->selection().size(), 1);
        QVERIFY(c->selection().first() != original);
        QCOMPARE(c->selected().value("start").toString(), c->timecode(end));
        const QString pasted = c->selection().first();
        c->undo();
        c->selectAll();
        QVERIFY(!c->selection().contains(pasted)); // the paste went in one undo step
        // Cut removes and the paste brings it back
        c->select(original, false);
        c->cutSelection();
        c->selectAll();
        QVERIFY(c->selection().isEmpty());
        c->pasteClips(); // an empty timeline: the playhead is at 0
        QCOMPARE(c->selection().size(), 1);
        QCOMPARE(c->selected().value("start").toString(), c->timecode(0));

        // Markers: rename, tint, jump
        c->setPlayhead(4);
        c->addMarker();
        QCOMPARE(c->markers().size(), 1);
        const QString mid = c->markers().first().toMap().value("id").toString();
        c->renameMarker(mid, "Intro");
        c->setMarkerTint(mid, "red");
        QCOMPARE(c->markers().first().toMap().value("name").toString(), QString("Intro"));
        QCOMPARE(c->markers().first().toMap().value("tint").toString(), QString("red"));
        c->setPlayhead(0);
        c->jumpToMarker(mid);
        QCOMPARE(c->playhead(), 4.0);

        // Sequence: size, rate, camera and light switches; all undoable
        c->setSequenceSize(1920, 1080);
        QCOMPARE(c->composition().value("width").toInt(), 1920);
        QCOMPARE(c->composition().value("height").toInt(), 1080);
        c->setSequenceFps(24);
        QCOMPARE(c->composition().value("fps").toDouble(), 24.0);
        // The preview is drawn again at the new shape.
        c->setSequenceSize(1080, 1920);
        QTRY_VERIFY(!c->frame().isNull() && c->frame().height() > c->frame().width());
        c->setSequenceSize(1920, 1080);
        QTRY_VERIFY(c->frame().width() > c->frame().height());
        c->undo();
        c->undo();
        c->setSequenceSize(0, 0); // refused
        QCOMPARE(c->composition().value("width").toInt(), 1920);
        QVERIFY(!c->composition().value("cameraOn").toBool());
        c->setSequenceCamera("enabled", true);
        c->setSequenceLight("enabled", true);
        QVERIFY(c->composition().value("cameraOn").toBool());
        QVERIFY(c->composition().value("lightOn").toBool());
        QVERIFY(!c->composition().value("hdr").toBool());
        c->undo();
        QVERIFY(!c->composition().value("lightOn").toBool());
        c->undo();
        QVERIFY(!c->composition().value("cameraOn").toBool());
        c->undo();
        QCOMPARE(c->composition().value("fps").toDouble(), 30.0);
        c->undo();
        QCOMPARE(c->composition().value("width").toInt(), 1280);
    }

    void catalogueMatchesTheMac()
    {
        QFile file(QStringLiteral(":/mcp/tools.json"));
        QVERIFY(file.open(QIODevice::ReadOnly));
        QCOMPARE(tools->definitions().size(), QJsonDocument::fromJson(file.readAll()).array().size());
        QVERIFY(tools->names().size() >= 100); // 87 of MCPTools.swift + 17 of MCPExtras.swift
        const QStringList all = tools->names();
        const QSet<QString> names(all.begin(), all.end());
        QCOMPARE(names.size(), all.size());
        for (const char *n : {"get_project", "list_media", "import_media", "add_clip", "add_title", "move_clip", "trim_clip", "set_speed",
                              "set_speed_ramp", "split_clip", "delete_clips", "set_grade", "set_audio", "set_transition", "set_matte",
                              "add_track", "set_sequence", "playback", "history", "save_project", "export", "export_status", "set_marker",
                              "delete_markers", "set_in_out", "set_effects", "set_transform", "set_camera", "set_keyframes",
                              "set_title_style", "duplicate_clip", "set_track", "add_solid", "list_effects", "list_transitions",
                              "list_blend_modes", "list_export_formats", "get_ui", "set_ui", "new_project", "open_project", "precompose",
                              "list_compositions", "switch_composition", "magic", "color_match", "add_primitive", "motion_keys",
                              "remove_track", "relink_media", "list_shortcuts", "set_shortcut"})
            QVERIFY2(names.contains(QLatin1String(n)), n);
        const QStringList real = tools->supportedNames(), none = tools->unsupportedNames();
        QCOMPARE(real.size() + none.size(), tools->names().size());
        QVERIFY(real.size() >= 76);
        for (const char *n : {"look_at_media", "note_media", "analyze_media", "download_media"})
            QVERIFY2(real.contains(QLatin1String(n)), n);
        for (const QString &n : none)
            QVERIFY2(!tools->unsupportedReason(n).isEmpty(), qPrintable(n));
        qInfo() << "MCP tools:" << tools->names().size() << "listed," << real.size() << "implemented," << none.size()
                << "answer 'not supported on Windows yet'";
    }

    // Shortcuts: the tools, the conflicts and what the window's handler is told a press means.
    void shortcutsCanBeRebound()
    {
        const auto keysOf = [this](const QString &id) {
            for (const QJsonValue &v : call("list_shortcuts", {}).value("shortcuts").toArray())
                if (v.toObject().value("action").toString() == id)
                    return v.toObject().value("shortcut").toArray().toVariantList();
            return QVariantList{QStringLiteral("missing")};
        };
        QCOMPARE(keysOf("split"), QVariantList{"Ctrl+K"});
        const QJsonObject set = call("set_shortcut", {{"action", "split"}, {"key", "m"}});
        QCOMPARE(set.value("taken_from").toString(), QStringLiteral("addMarker"));
        QCOMPARE(keysOf("split"), QVariantList{"M"});
        QCOMPARE(keysOf("addMarker"), QVariantList{});
        QVERIFY(c);
        QVariantMap k = c->translateKey(Qt::Key_M, 0); // the new key acts as the old one
        QCOMPARE(k.value("key").toInt(), int(Qt::Key_K));
        QCOMPARE(k.value("modifiers").toInt(), int(Qt::ControlModifier));
        QCOMPARE(c->translateKey(Qt::Key_K, Qt::ControlModifier).value("key").toInt(), 0); // the old one is free
        QCOMPARE(c->translateKey(Qt::Key_Space, 0).value("key").toInt(), int(Qt::Key_Space));
        call("set_shortcut", {{"action", "addMarker"}, {"reset", true}});
        QCOMPARE(keysOf("addMarker"), QVariantList{"M"});
        QCOMPARE(keysOf("split"), QVariantList{});
        call("set_shortcut", {{"action", "split"}, {"key", "k"}, {"command", true}, {"shift", true}});
        QCOMPARE(keysOf("split"), QVariantList{"Ctrl+Shift+K"});
        QVERIFY(errorOf("set_shortcut", {{"action", "nothing"}, {"key", "x"}}).contains("list_shortcuts"));
        QVERIFY(errorOf("set_shortcut", {{"action", "split"}, {"key", "escape"}}).contains("Give key"));
        QVERIFY(!c->setShortcutKey("split", Qt::Key_Escape, 0).value("ok").toBool());
        call("set_shortcut", {{"reset_all", true}});
        QCOMPARE(keysOf("split"), QVariantList{"Ctrl+K"});
    }

    // Captions through the tools and the controller, from a transcript already on disk (no model needed).
    void captionsAndTranscripts()
    {
        QTemporaryDir dir;
        qputenv("MOGA_TRANSCRIPTS_DIR", dir.filePath("t").toUtf8());
        const QString path = dir.filePath("speech.wav");
        writeFile(path, wav(4, talking));
        QVERIFY(call("new_project", {{"width", 640}, {"height", 360}, {"fps", 30}}).value("ok").toBool());
        c->importUrls({QUrl::fromLocalFile(path)});
        const QString asset = c->session().project().assets.last().id;
        moga::Transcript t;
        t.language = "es";
        const QStringList said{"Hola", "a", "todos,", "bienvenidos.", "Gracias"};
        const double starts[] = {0.1, 0.4, 0.6, 1.0, 2.6};
        for (int i = 0; i < said.size(); ++i)
            t.words << moga::Transcript::Word{starts[i], starts[i] + 0.2, said.at(i)};
        QVERIFY(moga::transcripts::put(c->session().project().asset(asset)->resolvedPath, t));

        const QJsonObject script = call("get_transcript", {{"asset_id", asset}, {"words", true}});
        QCOMPARE(script.value("status").toString(), QString("ready"));
        QCOMPARE(script.value("words").toArray().size(), 5);
        QCOMPARE(script.value("sentences").toArray().size(), 2);

        const QString clip = call("add_clip", {{"asset_id", asset}}).value("clips").toArray().first().toObject().value("id").toString();
        QVERIFY(!clip.isEmpty());
        QJsonObject out = call("set_captions", {{"clip_ids", QJsonArray{clip}}, {"size", 80}}).value("captions").toObject();
        QVERIFY(out.value("count").toInt() >= 2);
        QCOMPARE(out.value("size").toDouble(), 80.0);
        QCOMPARE(c->captionTrack().value("size").toDouble(), 80.0);
        QCOMPARE(c->captionList().size(), out.value("count").toInt());
        c->undo(); // one step: the track and its style go together
        QVERIFY(c->captionTrack().isEmpty() && c->captionList().isEmpty());
        c->redo();

        out = call("set_captions", {{"edit", QJsonArray{QJsonObject{{"at", 2.65}, {"text", "Muchas gracias"}}}}})
                  .value("captions").toObject();
        QCOMPARE(out.value("captions").toArray().last().toObject().value("text").toString(), QString("Muchas gracias"));
        QVERIFY(!errorOf("set_captions", {{"edit", QJsonArray{QJsonObject{{"at", 99}, {"text", "x"}}}}}).isEmpty());

        const QJsonObject hit = call("search_media", {{"said", "muchas"}});
        QCOMPARE(hit.value("found").toArray().size(), 0); // the fix is the caption's, not the file's
        QCOMPARE(call("search_media", {{"said", "a todos"}}).value("found").toArray().size(), 1);
        QVERIFY(call("search_media", {{"shows", "speech"}}).value("note").toString().contains("no picture tagging"));

        // The controller: edit, style, hide, each one undo step; add and remove from the selection.
        const QString first = c->captionList().first().toMap().value("id").toString();
        const QString before = c->captionList().first().toMap().value("text").toString();
        QVERIFY(c->setCaptionText(first, "Buenas"));
        QCOMPARE(c->captionList().first().toMap().value("text").toString(), QString("Buenas"));
        c->undo();
        QCOMPARE(c->captionList().first().toMap().value("text").toString(), before);
        c->setCaptionStyle("hidden", true);
        QVERIFY(c->captionTrack().value("hidden").toBool());
        c->undo();
        QVERIFY(!c->captionTrack().value("hidden").toBool());
        c->removeCaptionTrack();
        QVERIFY(c->captionTrack().isEmpty());
        c->select(clip, false);
        QVERIFY(c->addCaptions());
        QVERIFY(!c->captionList().isEmpty());
        c->removeCaptions();
        QVERIFY(c->captionTrack().isEmpty());
        c->undo();
        QVERIFY(!c->captionList().isEmpty());
        QCOMPARE(call("set_captions", {{"remove", true}}).value("captions"), QJsonValue(QJsonValue::Null));
        qunsetenv("MOGA_TRANSCRIPTS_DIR");
    }

    void unsupportedAnswersClearly()
    {
        // Every tool of the Mac catalogue answers on Windows now (add_primitive arrived with the CPU
        // primitive renderer): the "not supported" list is empty and the last gap is real.
        QVERIFY(tools->unsupportedNames().isEmpty());
        bool isError = false;
        const QJsonObject o = call(QStringLiteral("add_primitive"), {{"shape", "cube"}, {"color", "D63A2F"}}, &isError);
        QVERIFY2(!isError, qPrintable(o.value("text").toString()));
        QVERIFY(!o.value("asset_id").toString().isEmpty());
        QVERIFY(!o.value("clip_id").toString().isEmpty());
    }

    void threeDTools()
    {
        QVERIFY(call("new_project", {{"width", 640}, {"height", 360}, {"fps", 30}}).value("ok").toBool());
        const QString layer = call("add_solid", {{"color", "#FFFFFF"}, {"duration", 4}}).value("clips").toArray().first().toObject().value("id").toString();
        QVERIFY(!layer.isEmpty());
        QVERIFY(call("set_transform", {{"clip_id", layer}, {"is_3d", true}, {"rot_y", 30}, {"pos_z", 100}}).value("ok").toBool());
        const QString camera = call("add_camera_layer", {{"lens_mm", 35}, {"start", 0}, {"duration", 4}}).value("clips").toArray().first().toObject().value("id").toString();
        QVERIFY(!camera.isEmpty());
        QJsonObject set = call("set_camera", {{"clip_id", camera}, {"pos_x", 120}, {"two_node", false}});
        QVERIFY(set.value("ok").toBool());
        QCOMPARE(set.value("camera").toObject().value("posX").toDouble(), 120.0);
        QCOMPARE(set.value("camera").toObject().value("twoNode").toBool(true), false);
        QVERIFY(call("set_camera", {{"fov", 60}}).value("camera").toObject().value("fov").toDouble() == 60.0); // the sequence's own
        const QString light = call("add_light_layer", {{"light_type", "spot"}, {"intensity", 150}, {"color", "#FFE4B5"}}).value("clips").toArray().first().toObject().value("id").toString();
        QVERIFY(!light.isEmpty());
        QCOMPARE(call("set_light", {{"clip_id", light}, {"intensity", 200}, {"cone_angle", 40}}).value("light").toObject().value("intensity").toDouble(), 2.0);
        QVERIFY(!call("add_null_3d", {}).value("clips").toArray().isEmpty());
        QVERIFY(call("motion_depth", {{"clip_ids", QJsonArray{layer}}, {"action", "reset_rotation"}}).value("ok").toBool());
        bool isError = false;
        call("set_camera", {{"clip_id", layer}, {"fov", 40}}, &isError); // not a camera layer
        QVERIFY(isError);
    }

    void validatesArguments()
    {
        QVERIFY(errorOf("move_clip", {{"clip_id", "x"}}).contains("start is needed"));
        QVERIFY(errorOf("move_clip", {{"clip_id", "x"}, {"start", 1.0e300}}).contains("out of range"));
        QVERIFY(errorOf("move_clip", {{"clip_id", "x"}, {"start", "soon"}}).contains("must be a number"));
        QVERIFY(errorOf("move_clip", {{"clip_id", "x"}, {"start", 1}, {"bogus", 1}}).contains("Unknown parameter"));
        QVERIFY(errorOf("history", {{"action", "sideways"}}).contains("must be one of"));
        QVERIFY(errorOf("new_project", {{"width", 1.5}}).contains("whole number"));
        QVERIFY(errorOf("new_project", {{"width", 1.0e9}}).contains("out of range"));
        QVERIFY(errorOf("nope", {}).contains("Unknown tool"));
        QVERIFY(errorOf("split_clip", {{"clip_id", "missing"}, {"at", 1}}).contains("is not a clip"));
    }

    void editsAProject()
    {
        QVERIFY(call("new_project", {{"width", 1280}, {"height", 720}, {"fps", 30}}).value("ok").toBool());
        QJsonObject imported = call("import_media", {{"paths", QJsonArray{dataPath("a_clip.mp4")}}});
        QVERIFY(imported.value("ok").toBool());
        QCOMPARE(imported.value("imported").toArray().size(), 1);
        const QString asset = imported.value("imported").toArray().first().toObject().value("id").toString();
        QCOMPARE(call("list_media", {}).value("media").toArray().size(), 1);

        const QJsonObject added = call("add_clip", {{"asset_id", asset}, {"start", 1}, {"track", "V1"}});
        QVERIFY(added.value("ok").toBool());
        QJsonArray clips = added.value("clips").toArray();
        QVERIFY(clips.size() >= 1);
        const QJsonObject video = clips.first().toObject();
        const QString clip = video.value("id").toString();
        QCOMPARE(video.value("start").toDouble(), 1.0);
        QCOMPARE(video.value("track").toString(), QStringLiteral("V1"));

        // move, trim, split
        QCOMPARE(call("move_clip", {{"clip_id", clip}, {"start", 2.5}}).value("clips").toArray().first().toObject().value("start").toDouble(), 2.5);
        const double end = video.value("duration").toDouble() + 2.5;
        QVERIFY(call("trim_clip", {{"clip_id", clip}, {"end", end - 0.5}}).value("ok").toBool());
        QVERIFY(call("set_speed", {{"clip_id", clip}, {"speed", 2}}).value("ok").toBool());
        const QJsonObject project = call("get_project", {});
        QJsonObject now;
        for (const QJsonValue &v : project.value("clips").toArray())
            if (v.toObject().value("id").toString() == clip)
                now = v.toObject();
        QCOMPARE(now.value("speed").toDouble(), 2.0);
        const double mid = now.value("start").toDouble() + now.value("duration").toDouble() / 2;
        const QJsonObject split = call("split_clip", {{"clip_id", clip}, {"at", mid}});
        QVERIFY(split.value("ok").toBool());
        QVERIFY(split.value("clips").toArray().size() >= 1);

        // grade, effects, transform, keyframes
        QVERIFY(call("set_grade", {{"clip_ids", QJsonArray{clip}}, {"exposure", 0.5}, {"saturation", 20}}).value("ok").toBool());
        QVERIFY(call("set_effects", {{"clip_id", clip}, {"fx", QJsonObject{{"glow", QJsonObject{{"intensity", 80}}}}}, {"blend", "multiply"},
                                     {"stylize", QJsonObject{{"vignette", 40}}}}).value("ok").toBool());
        {
            QJsonObject styled;
            for (const QJsonValue &v : call("get_project", {}).value("clips").toArray())
                if (v.toObject().value("id").toString() == clip)
                    styled = v.toObject();
            QCOMPARE(styled.value("blend").toString(), QStringLiteral("multiply"));
            QCOMPARE(styled.value("fx").toArray().size(), 1);
            QCOMPARE(styled.value("fx").toArray().first().toObject().value("kind").toString(), QStringLiteral("glow"));
            QCOMPARE(styled.value("fx").toArray().first().toObject().value("values").toObject().value("intensity").toDouble(), 80.0);
        }
        const QJsonObject withFx =call("set_effects", {{"clip_id", clip}, {"fx", QJsonObject{{"nothing_like_this", QJsonObject{}}}}}, nullptr);
        QVERIFY(withFx.value("text").toString().contains("not an effect"));
        const QJsonObject transformed = call("set_transform", {{"clip_id", clip}, {"scale", 1.5}, {"x", 0.1}, {"zoom", "in"}});
        QVERIFY(transformed.value("ok").toBool());
        QVERIFY(transformed.value("not_applied").toArray().isEmpty());
        // Animated zoom and X/Y moves, with the Mac tool's defaults; the clip says them back.
        const auto told = [&](const QJsonObject &args) {
            QJsonObject all{{"clip_id", clip}};
            for (auto it = args.begin(); it != args.end(); ++it)
                all.insert(it.key(), it.value());
            const QJsonObject answer = call("set_transform", all);
            return answer.value("ok").toBool() && answer.value("not_applied").toArray().isEmpty()
                ? answer.value("clips").toArray().first().toObject() : QJsonObject();
        };
        const double length = told({}).value("duration").toDouble();
        QCOMPARE(told({}).value("zoom").toObject().value("mode").toString(), QStringLiteral("in"));
        QJsonObject moved_ = told({{"zoom", "out"}, {"zoom_seconds", 0.2}, {"zoom_from", 1.2}, {"zoom_smooth", false}});
        const QJsonObject zoomed = moved_.value("zoom").toObject();
        QCOMPARE(zoomed.value("mode").toString(), QStringLiteral("out"));
        QCOMPARE(zoomed.value("from").toDouble(), 1.2);
        QVERIFY(!zoomed.value("smooth").toBool());
        QVERIFY(std::abs(zoomed.value("out").toArray().at(0).toDouble() - (length - 0.2)) < 0.002);
        moved_ = told({{"zoom", "off"}, {"x_from", -0.2}, {"motion_blur", true}});
        QVERIFY(!moved_.contains("zoom"));
        QVERIFY(moved_.value("motion_blur").toBool());
        const QJsonArray pan = moved_.value("x_move").toObject().value("in").toArray();
        QVERIFY(std::abs(pan.at(1).toDouble() - length) < 0.002); // a starting offset alone pans the whole clip
        moved_ = told({{"focus_x", 0.6}});
        QVERIFY(std::abs(moved_.value("x").toDouble() + 0.15) < 1e-6);
        bool badMode = false;
        call("set_transform", {{"clip_id", clip}, {"y_move", "sideways"}}, &badMode);
        QVERIFY(badMode);
        moved_ = told({{"x_move", "off"}, {"x", 0.1}, {"motion_blur", false}});
        QVERIFY(!moved_.contains("x_move") && !moved_.contains("motion_blur"));
        const QJsonObject keyed = call("set_keyframes", {{"clip_id", clip}, {"keyframes", QJsonArray{
            QJsonObject{{"property", "opacity"}, {"time", now.value("start").toDouble() + 0.2}, {"value", 0.2}},
            QJsonObject{{"property", "opacity"}, {"time", now.value("start").toDouble() + 0.8}, {"value", 1.0}, {"ease", "easeOut"}},
            QJsonObject{{"property", "anchorZ"}, {"time", 1}, {"value", 1}}}}});
        const QJsonArray results = keyed.value("results").toArray();
        QVERIFY(results.at(0).toObject().value("ok").toBool());
        QVERIFY(results.at(1).toObject().value("ok").toBool());
        QVERIFY(!results.at(2).toObject().value("ok").toBool()); // a property that can't be animated is reported, not ignored

        // Anchor point: set_transform writes it raw; motion_anchor keeps the picture where it was.
        QVERIFY(call("set_transform", {{"clip_id", clip}, {"anchor_x", 0.25}}).value("ok").toBool());
        const QJsonObject pivot = call("motion_anchor", {{"clip_ids", QJsonArray{clip}}, {"x", -1}, {"y", 0}});
        const QJsonObject moved = pivot.value("clips").toArray().at(0).toObject();
        QCOMPARE(moved.value("anchor_x").toDouble(), -1.0);
        // scale 1.5, pivot moved from 0.25 to -0.5 of the width: x 0.1 - (1 - 1.5) * -0.75 = -0.275
        QVERIFY(std::abs(moved.value("x").toDouble() + 0.275) < 0.002);

        // FCPXML: the timeline as XML that a parser accepts.
        const QJsonObject xmlOut = call("export", {{"format", "fcpxml"}, {"name", "moga-mcp-fcp"}});
        QFile xmlFile(xmlOut.value("path").toString());
        QVERIFY(xmlFile.open(QIODevice::ReadOnly));
        QXmlStreamReader reader(&xmlFile);
        int spines = 0;
        while (!reader.atEnd())
            if (reader.readNext() == QXmlStreamReader::StartElement && reader.name() == QLatin1String("spine"))
                ++spines;
        QVERIFY2(!reader.hasError(), qPrintable(reader.errorString()));
        QCOMPARE(spines, 1);
        xmlFile.close();
        xmlFile.remove();

        // Motion tools: pingpong repeats two keys to the end of the clip; curves apply to every key.
        call("set_keyframes", {{"clip_id", clip}, {"keyframes", QJsonArray{
            QJsonObject{{"property", "scale"}, {"time", now.value("start").toDouble()}, {"value", 1.0}},
            QJsonObject{{"property", "scale"}, {"time", now.value("start").toDouble() + 0.2}, {"value", 1.2}}}}});
        QVERIFY(call("motion_keys", {{"clip_ids", QJsonArray{clip}}, {"action", "pingpong"}}).value("properties_changed").toInt() >= 1);
        QVERIFY(call("motion_keys", {{"clip_ids", QJsonArray{clip}}, {"action", "bounce"}}).value("properties_changed").toInt() >= 1);

        // Colour match: a warm reference pulls the clip towards it, by sliders and by a baked look.
        QImage warm(160, 90, QImage::Format_RGB32);
        for (int y = 0; y < warm.height(); ++y)
            for (int px = 0; px < warm.width(); ++px)
                warm.setPixel(px, y, qRgb(60 + px, 40 + px / 2, 20 + y / 3));
        const QString warmPath = QDir::temp().filePath("moga-mcp-warm.png");
        QVERIFY(warm.save(warmPath));
        for (const bool sliders : {true, false}) {
            const QJsonObject match = call("color_match", {{"clip_ids", QJsonArray{clip}}, {"reference_path", warmPath},
                                                           {"sliders", sliders}})
                                          .value("matched").toArray().at(0).toObject();
            QVERIFY(match.value("difference_after").toDouble() < match.value("difference_before").toDouble());
            const QString look = match.value("look").toString();
            QCOMPARE(look.endsWith(".cube"), !sliders);
            QVERIFY(call("history", {{"action", "undo"}}).value("ok").toBool());
            if (!sliders)
                QVERIFY(QFile::remove(look));
        }
        QFile::remove(warmPath);

        const auto beforeMagic = call("get_project", {}).value("clips").toArray();
        const auto revision = c->session().revision();
        QVERIFY(!call("magic", {{"action", "status"}}).value("running").toBool());
        c->startMagic();
        QVERIFY(call("magic", {{"action", "status"}}).value("running").toBool());
        call("magic", {{"action", "stop"}});
        QTRY_VERIFY(!c->magicRunning());
        QCOMPARE(c->session().revision(), revision);
        QCOMPARE(call("get_project", {}).value("clips").toArray(), beforeMagic);

        const QJsonObject cut = call("auto_edit", {});
        // A loaded edit is improved (Magic — Improve the Edit); an empty timeline is cut fresh.
        QVERIFY2(cut.value("applied").toBool() || cut.value("shots").toInt() >= 1,
                 qPrintable(QString::fromUtf8(QJsonDocument(cut).toJson())));
        QVERIFY(cut.value("mode").toString() == QLatin1String("improve") ? cut.value("length_after").toDouble() > 0
                                                                          : cut.value("duration").toDouble() > 0);
        QVERIFY(call("history", {{"action", "undo"}}).value("ok").toBool());
        QCOMPARE(call("get_project", {}).value("clips").toArray(), beforeMagic);

        // title, markers, range, tracks
        const QJsonObject title = call("add_title", {{"text", "Hello MCP"}, {"start", 0}, {"duration", 1}});
        QVERIFY(title.value("ok").toBool());
        const QString titleId = title.value("clips").toArray().first().toObject().value("id").toString();
        QVERIFY(call("set_title_style", {{"clip_id", titleId}, {"text", "Styled"}, {"size", 90}, {"bold", true}, {"color", "#FF8800"},
                                         {"outline", true}, {"shadow", true}, {"animation", QJsonObject{{"preset", "rise"}}}}).value("ok").toBool());
        QCOMPARE(call("get_project", {}).value("clips").toArray().first().toObject().value("name").toString().isEmpty(), false);
        const QJsonObject marker = call("set_marker", {{"time", 3}, {"name", "beat"}});
        QVERIFY(marker.value("ok").toBool());
        QCOMPARE(call("get_project", {}).value("markers").toArray().size(), 1);
        const QString markerId = marker.value("marker").toObject().value("id").toString();
        const auto updatedMarker = call("set_marker", {{"marker_id", markerId}, {"time", 2},
                                              {"name", "intro"}, {"color", "blue"}}).value("marker").toObject();
        QCOMPARE(updatedMarker.value("id").toString(), markerId);
        QCOMPARE(updatedMarker.value("time").toDouble(), 2.0);
        QCOMPARE(updatedMarker.value("name").toString(), QStringLiteral("intro"));
        QCOMPARE(updatedMarker.value("color").toString(), QStringLiteral("blue"));
        QVERIFY(!errorOf("set_marker", {{"marker_id", markerId}, {"time", 1}, {"color", "invalid"}}).isEmpty());
        QCOMPARE(call("get_project", {}).value("markers").toArray().first().toObject(), updatedMarker);
        QVERIFY(call("history", {{"action", "undo"}}).value("ok").toBool());
        QCOMPARE(call("get_project", {}).value("markers").toArray().first().toObject().value("time").toDouble(), 3.0);
        QVERIFY(call("set_in_out", {{"in", 1}, {"out", 3}}).value("in").toDouble() > 0.9);
        QVERIFY(call("add_track", {{"kind", "video"}}).value("track").toString().startsWith('V'));
        QVERIFY(call("set_track", {{"track", "V1"}, {"hidden", true}}).value("ok").toBool());
        QVERIFY(call("set_track", {{"track", "V1"}, {"hidden", false}}).value("ok").toBool());
        const auto gain = [&] {
            return call("get_project", {}).value("tracks").toObject().value("audio")
                .toArray().first().toObject().value("gain_db").toDouble();
        };
        const double originalGain = gain();
        QVERIFY(!call("set_track", {{"track", "V1"}, {"gain_db", 0}}).value("not_applied").toArray().isEmpty());
        QVERIFY(call("set_track", {{"track", "A1"}, {"gain_db", -7.5}}).value("ok").toBool());
        QCOMPARE(gain(), -7.5);
        QVERIFY(call("history", {{"action", "undo"}}).value("ok").toBool());
        QCOMPARE(gain(), originalGain);
        QVERIFY(call("set_transition", {{"clip_id", titleId}, {"kind", "dissolve"}, {"duration", 0.3}}).value("ok").toBool());
        QVERIFY(errorOf("set_transition", {{"clip_id", titleId}, {"kind", "teleport"}}).contains("not a transition"));

        // a picture of the cut, as an image
        bool isError = true;
        QJsonObject raw;
        call("get_frame", {{"time", 0.5}}, &isError, &raw);
        QVERIFY(!isError);
        const QJsonObject image = raw.value("content").toArray().first().toObject();
        QCOMPARE(image.value("type").toString(), QStringLiteral("image"));
        QVERIFY(QImage::fromData(QByteArray::fromBase64(image.value("data").toString().toLatin1()), "PNG").width() == 640);

        // history
        QVERIFY(call("history", {{"action", "undo"}}).value("ok").toBool());
        QVERIFY(call("history", {{"action", "redo"}}).value("ok").toBool());
        QVERIFY(call("delete_clips", {{"clip_ids", QJsonArray{titleId}}}).value("ok").toBool());
        QVERIFY(call("history", {{"action", "undo"}}).value("ok").toBool());
        QVERIFY(call("get_project", {}).value("can_undo").toBool());
    }

    // The timeline operations that used to answer "not supported": one case per tool, each one undo step.
    void previewCacheReusesFramesAndInvalidatesOnEdit()
    {
        QVERIFY(call("new_project", {{"width", 640}, {"height", 360}, {"fps", 30}}).value("ok").toBool());
        c->addSolid();
        c->setPlayhead(0.25);
        const double first = c->playhead();
        QTRY_COMPARE(c->frameTime(), first);
        const QImage firstFrame = c->frame();
        QVERIFY(!firstFrame.isNull());
        c->setPlayhead(0.5);
        QTRY_COMPARE(c->frameTime(), 0.5);
        c->setPlayhead(first);
        QCOMPARE(c->frameTime(), first);
        QCOMPARE(c->frame(), firstFrame);
        const auto cache = call("get_ui", {}).value("preview_cache").toObject();
        QCOMPARE(cache.value("hits").toInt(), 1);
        QVERIFY(cache.value("frames").toInt() >= 2);
        QVERIFY(cache.value("bytes").toDouble() >= firstFrame.sizeInBytes() * 2);
        QVERIFY(cache.value("ranges").toArray().size() >= 2);

        c->addSolid();
        QCOMPARE(c->previewCache().value("frames").toInt(), 0);
        QCOMPARE(c->previewCache().value("hits").toInt(), 0);
    }

    void previewCacheSpillsToDisk()
    {
        const QStorageInfo space(QDir::tempPath());
        if (space.bytesAvailable() < (qint64{10} << 30) + 1024 * 1024)
            QSKIP("The preview cache preserves a 10 GiB disk reserve.");
        QVERIFY(call("new_project", {{"width", 64}, {"height", 64}, {"fps", 30}}).value("ok").toBool());
        c->addSolid();
        const auto snapshot = std::make_shared<const moga::Project>(c->session().project());
        const QSize size(64, 64);

        Player small(nullptr, 64 * 64 * 4);
        QSignalSpy shown(&small, &Player::frameReady);
        small.setSource(snapshot, {}, 30, 2);
        small.requestFrame(0, size);
        QTRY_COMPARE(shown.count(), 1);
        const auto original = qvariant_cast<QImage>(shown.first().first());
        QVERIFY(!original.isNull());
        small.requestFrame(0.5, size);
        QTRY_COMPARE(shown.count(), 2);
        QTRY_COMPARE(small.diskCachedFrames(), 1);
        small.requestFrame(0, size);
        QTRY_COMPARE(shown.count(), 3);
        QCOMPARE(small.diskCacheHits(), 1);
        QCOMPARE(qvariant_cast<QImage>(shown.last().first()), original);
        small.setTransparent(true);
        QCOMPARE(small.diskCachedFrames(), 0);
        QCOMPARE(small.cachedFrames(), 0);
        QCOMPARE(small.diskCacheHits(), 0);
    }

    void previewCachePrefetchesWhenIdle()
    {
        QVERIFY(call("new_project", {{"width", 64}, {"height", 64}, {"fps", 30}}).value("ok").toBool());
        c->addSolid();
        const auto snapshot = std::make_shared<const moga::Project>(c->session().project());
        Player idle(nullptr, 512 * 1024);
        QSignalSpy idleShown(&idle, &Player::frameReady);
        idle.setSource(snapshot, {}, 30, 2);
        idle.requestFrame(0, QSize(64, 64));
        QTRY_VERIFY(idle.cachedFrames() >= 2);
        QCOMPARE(idleShown.count(), 1);
        QCOMPARE(idle.cachedRanges().size(), 1);
    }

    void linkedFolderRescansAndRelinksWithoutReplacingIds()
    {
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        QDir root(temp.path());
        QVERIFY(root.mkpath("Media/Nested"));
        const QString oldRoot = root.filePath("Media");
        QImage picture(64, 64, QImage::Format_RGB32);
        picture.fill(Qt::darkCyan);
        QVERIFY(picture.save(root.filePath("Media/Nested/Clip.png")));
        QVERIFY(call("new_project", {{"width", 640}, {"height", 360}, {"fps", 30}}).value("ok").toBool());
        QVERIFY(call("import_media", {{"paths", QJsonArray{oldRoot}}}).value("ok").toBool());
        const auto initial = call("list_media", {});
        QCOMPARE(initial.value("folders").toArray().size(), 1);
        const auto items = initial.value("media").toArray();
        QCOMPARE(items.size(), 1);
        const auto item = items.first().toObject();
        QCOMPARE(item.value("folder").toString(), oldRoot);
        const auto id = item.value("id").toString();
        QVERIFY(call("add_clip", {{"asset_id", id}, {"track", "V1"}, {"start", 0}}).value("ok").toBool());
        QVERIFY(picture.save(root.filePath("Media/Extra.png")));
        QVERIFY(call("reload_media", {{"folders", QJsonArray{oldRoot}}}).value("ok").toBool());
        QCOMPARE(call("list_media", {}).value("media").toArray().size(), 2);
        QVERIFY(root.rename("Media", "Moved"));
        QVERIFY(!errorOf("reload_media", {{"folders", QJsonArray{oldRoot}}}).isEmpty());
        QVERIFY(c->session().project().asset(id)->isOffline());
        const QString movedRoot = root.filePath("Moved");
        QVERIFY(call("relink_media", {{"folder", oldRoot}, {"path", movedRoot}}).value("ok").toBool());
        const auto *relocated = c->session().project().asset(id);
        QVERIFY(relocated);
        QCOMPARE(relocated->resolvedPath, root.filePath("Moved/Nested/Clip.png"));
        QVERIFY(!errorOf("remove_media", {{"folders", QJsonArray{movedRoot}}}).isEmpty());
        QVERIFY(c->removeFolder(movedRoot));
        QCOMPARE(call("list_media", {}).value("folders").toArray().size(), 0);
        QCOMPARE(call("list_media", {}).value("media").toArray().size(), 2);
        QVERIFY(QFileInfo::exists(root.filePath("Moved/Nested/Clip.png")));
    }

    void clearRecentsUpdatesTheSharedModel()
    {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const QString path = dir.filePath("Recent.mogaproj");
        writeFile(path, "{}");
        history.record(QUrl::fromLocalFile(path));
        QVERIFY(!history.list().isEmpty());
        const QSignalSpy updates(&history, &RecentProjects::changed);
        QVERIFY(call("clear_recents", {}).value("ok").toBool());
        QCOMPARE(updates.count(), 1);
        QVERIFY(history.list().isEmpty());
        QVERIFY(QFile::exists(path));
    }

    void magicRequiresMainComp()
    {
        QVERIFY(call("new_project", {{"width", 640}, {"height", 360}, {"fps", 30}}).value("ok").toBool());
        const auto title = call("add_title", {{"text", "Magic test"}, {"start", 0}, {"duration", 1}});
        const QString clip = title.value("clips").toArray().first().toObject().value("id").toString();
        const QString precomp = call("precompose", {{"clip_ids", QJsonArray{clip}}})
                                    .value("composition").toString();
        QVERIFY(!precomp.isEmpty());
        const auto before = call("get_project", {}).value("clips").toArray();
        QVERIFY(call("switch_composition", {{"target", precomp}}).value("ok").toBool());
        QVERIFY(errorOf("auto_edit", {}).contains("Main Comp"));
        QVERIFY(!c->magicRunning());
        QVERIFY(call("set_track", {{"track", "A1"}, {"gain_db", -8}}).value("ok").toBool());
        const auto audio = call("get_project", {}).value("tracks").toObject().value("audio").toArray();
        QCOMPARE(audio.first().toObject().value("gain_db").toDouble(), -8.0);
        QVERIFY(call("switch_composition", {{"target", "main"}}).value("ok").toBool());
        QCOMPARE(call("get_project", {}).value("clips").toArray(), before);
    }

    void timelineTools()
    {
        QVERIFY(call("new_project", {{"width", 1280}, {"height", 720}, {"fps", 30}}).value("ok").toBool());
        const QString asset = call("import_media", {{"paths", QJsonArray{dataPath("a_clip.mp4")}}})
                                  .value("imported").toArray().first().toObject().value("id").toString();
        const auto clips = [&] { return c->session().activeComposition().clips; };
        const auto find = [&](const QString &id) {
            for (const moga::Clip &k : clips())
                if (k.id == id)
                    return k;
            return moga::Clip();
        };
        const auto undo = [&] { QVERIFY(call("history", {{"action", "undo"}}).value("ok").toBool()); };
        const auto firstOf = [&](const QJsonObject &o) { return o.value("clips").toArray().first().toObject().value("id").toString(); };

        const QString video = firstOf(call("add_clip", {{"asset_id", asset}, {"start", 0}, {"track", "V1"}}));
        QVERIFY(!video.isEmpty());
        const moga::Clip original = find(video);
        const QString link = original.linkId.value_or(QString());

        // set_parent
        const QString solid = firstOf(call("add_solid", {{"color", "#336699"}, {"start", 0}, {"duration", 2}, {"track", "V2"}}));
        QVERIFY(call("set_parent", {{"clip_id", solid}, {"parent_id", video}}).value("ok").toBool());
        QCOMPARE(c->session().parentOf(solid), video);
        QVERIFY(errorOf("set_parent", {{"clip_id", video}, {"parent_id", solid}}).length() > 0); // upwards: not offered
        QVERIFY(errorOf("set_parent", {{"clip_id", solid}, {"parent_id", solid}}).contains("its own parent"));
        undo();
        QVERIFY(c->session().parentOf(solid).isEmpty());
        QVERIFY(call("set_parent", {{"clip_id", solid}, {"parent_id", video}}).value("ok").toBool());
        QVERIFY(call("set_parent", {{"clip_id", solid}}).value("ok").toBool()); // let go
        QVERIFY(c->session().parentOf(solid).isEmpty());

        // reverse_clip: the same stretch of footage from the other end, and back again
        const int before = clips().size();
        QVERIFY(call("reverse_clip", {{"clip_id", video}}).value("ok").toBool());
        QVERIFY(find(video).raw.value("reversed").toBool());
        QVERIFY(call("reverse_clip", {{"clip_id", video}}).value("ok").toBool());
        QVERIFY(!find(video).raw.contains("reversed"));
        QCOMPARE(find(video).sourceStart, original.sourceStart);
        QCOMPARE(clips().size(), before);

        // detach_audio (when the footage has sound it is linked)
        if (!link.isEmpty()) {
            QVERIFY(call("detach_audio", {{"clip_id", video}}).value("ok").toBool());
            QVERIFY(!find(video).linkId.has_value());
            undo();
            QVERIFY(find(video).linkId.has_value());
        } else {
            QVERIFY(errorOf("detach_audio", {{"clip_id", video}}).contains("isn't linked"));
        }

        // align_clips / distribute_clips on three solids
        QStringList three;
        for (int i = 0; i < 3; ++i)
            three << firstOf(call("add_solid", {{"color", "#AA5500"}, {"start", 10.0 + i * 3}, {"duration", 2}}));
        QVERIFY(call("set_transform", {{"clip_id", three[0]}, {"scale", 0.3}, {"x", -0.4}}).value("ok").toBool());
        QVERIFY(call("set_transform", {{"clip_id", three[1]}, {"scale", 0.3}, {"x", 0.3}}).value("ok").toBool());
        QVERIFY(call("set_transform", {{"clip_id", three[2]}, {"scale", 0.3}, {"x", 0.4}}).value("ok").toBool());
        QVERIFY(call("distribute_clips", {{"clip_ids", QJsonArray::fromStringList(three)}, {"axis", "horizontal"}}).value("ok").toBool());
        const auto xOf = [&](const QString &id) { return find(id).raw.value("transform").toObject().value("x").toDouble(); };
        QVERIFY(std::abs(xOf(three[1]) - (xOf(three[0]) + xOf(three[2])) / 2) < 1e-9);
        QVERIFY(errorOf("distribute_clips", {{"clip_ids", QJsonArray{three[0], three[1]}}, {"axis", "horizontal"}}).contains("at least 3"));
        QVERIFY(call("align_clips", {{"clip_ids", QJsonArray{three[0]}}, {"alignment", "left"}}).value("ok").toBool());
        QVERIFY(xOf(three[0]) < -0.3); // against the left edge of the frame
        QVERIFY(call("align_clips", {{"clip_ids", QJsonArray{three[0]}}, {"alignment", "center_frame"}}).value("ok").toBool());
        QCOMPARE(find(three[0]).raw.contains("transform") ? xOf(three[0]) : 0.0, 0.0);
        undo();
        QVERIFY(xOf(three[0]) < -0.3);
        QVERIFY(errorOf("align_clips", {{"clip_ids", QJsonArray{three[0]}}, {"alignment", "sideways"}}).length() > 0);

        // freeze_frame: cut, hold, and what follows moves along
        const moga::Clip after = find(three[0]);
        QVERIFY(call("delete_clips", {{"clip_ids", QJsonArray::fromStringList(three)}}).value("ok").toBool());
        const moga::Clip v = find(video);
        const QString held = firstOf(call("freeze_frame", {{"clip_id", video}, {"at", v.start + v.duration / 2}, {"seconds", 1.5}}));
        QVERIFY(!held.isEmpty());
        QVERIFY(find(held).raw.value("freeze").toBool());
        QCOMPARE(find(held).duration, 1.5);
        QVERIFY(errorOf("freeze_frame", {{"clip_id", held}}).contains("video clip"));
        QVERIFY(errorOf("freeze_frame", {{"clip_id", video}, {"at", 99999}}).length() > 0);
        undo();
        QVERIFY(find(held).id.isEmpty());
        Q_UNUSED(after)

        // close_gaps and ripple_trim: a clip moved away leaves a gap that closes
        QVERIFY(call("add_track", {{"kind", "video"}}).value("ok").toBool());
        const QString second = firstOf(call("add_clip", {{"asset_id", asset}, {"start", 40}, {"track", "V3"}}));
        QVERIFY(!second.isEmpty());
        // Gaps between clips close from the first clip on; the empty stretch before the first one stays.
        const QString third = firstOf(call("add_clip", {{"asset_id", asset}, {"start", 50}, {"track", "V3"}}));
        QVERIFY(!third.isEmpty());
        const double firstEnd = find(second).end();
        QVERIFY(call("close_gaps", {{"tracks", QJsonArray{"V3"}}}).value("changed").toBool());
        QCOMPARE(find(second).start, 40.0);
        QVERIFY(std::abs(find(third).start - firstEnd) < 1e-6);
        QVERIFY(!call("close_gaps", {{"tracks", QJsonArray{"V3"}}}).value("changed").toBool());
        undo();
        QCOMPARE(find(third).start, 50.0);
        QVERIFY(errorOf("close_gaps", {{"tracks", QJsonArray{"V3"}}, {"at", 40.1}}).length() > 0); // a clip is there
        QVERIFY(call("close_gaps", {{"tracks", QJsonArray{"V3"}}, {"at", 5}}).value("ok").toBool());
        QVERIFY(find(second).start < 39); // as far left as its sound fits

        const moga::Clip target = find(second);
        const double mid = target.start + target.duration / 2;
        const double length = target.duration;
        const QJsonObject trimmed = call("ripple_trim", {{"side", "start"}, {"time", mid}});
        QVERIFY(trimmed.value("ok").toBool());
        QVERIFY(std::abs(trimmed.value("removed_seconds").toDouble() - length / 2) < 0.1);
        QVERIFY(errorOf("ripple_trim", {{"side", "end"}, {"time", 500}}).contains("Nothing to trim"));
        undo();

        // copy_properties: the grade of one clip onto another, then everything
        QVERIFY(call("set_grade", {{"clip_ids", QJsonArray{video}}, {"exposure", 0.5}}).value("ok").toBool());
        QVERIFY(call("set_transform", {{"clip_id", video}, {"scale", 1.4}}).value("ok").toBool());
        QVERIFY(!find(second).raw.contains("grade") || find(second).raw.value("grade") != find(video).raw.value("grade"));
        QVERIFY(call("copy_properties", {{"from_clip_id", video}, {"to_clip_ids", QJsonArray{second}}, {"only", "grade"}}).value("ok").toBool());
        QCOMPARE(find(second).raw.value("grade"), find(video).raw.value("grade"));
        QVERIFY(!find(second).raw.contains("transform"));
        QVERIFY(call("copy_properties", {{"from_clip_id", video}, {"to_clip_ids", QJsonArray{second}}}).value("ok").toBool());
        QCOMPARE(find(second).raw.value("transform"), find(video).raw.value("transform"));
        undo();
        QVERIFY(!find(second).raw.contains("transform"));
        QVERIFY(errorOf("copy_properties", {{"from_clip_id", solid}, {"to_clip_ids", QJsonArray{second}}, {"only", "grade"}}).contains("colour grade"));

        // even_out_levels: only audio with a measurable level
        const QString lastError = errorOf("even_out_levels", {});
        if (!link.isEmpty()) {
            QVERIFY2(lastError.isEmpty() || lastError.contains("measurable"), qPrintable(lastError));
        }

        // make_proxies / reload_media
        QVERIFY(call("make_proxies", {{"asset_ids", QJsonArray{asset}}}).value("ok").toBool());
        QVERIFY(call("reload_media", {{"asset_ids", QJsonArray{asset}}}).value("reloaded").toBool());
        QVERIFY(call("set_settings", {{"autosave", false}, {"media_layout", "list"}, {"theme", "dark"}}).value("not_applied").toArray().size() == 1);
        QVERIFY(!call("get_settings", {}).value("autosave").toBool());
        QCOMPARE(call("get_settings", {}).value("media_layout").toString(), QStringLiteral("list"));
        QVERIFY(call("set_settings", {{"autosave", true}, {"media_layout", "thumbnails"}}).value("ok").toBool());
        QVERIFY(errorOf("reload_media", {{"folders", QJsonArray{"C:/nowhere"}}}).contains("could not be found"));
        QVERIFY(call("set_ui", {{"cancel_tracking", true}}).value("ok").toBool());
        QVERIFY(!call("get_ui", {}).value("tracking").toObject().value("running").toBool());
    }

    void readOnlyCatalogues()
    {
        QVERIFY(call("list_effects", {}).value("effects").toArray().size() >= 50);
        QVERIFY(call("list_transitions", {}).value("transitions").toArray().size() >= 40);
        QVERIFY(call("list_blend_modes", {}).value("modes").toArray().size() >= 17);
        QVERIFY(!call("list_looks", {}).value("looks").toArray().isEmpty());
        QVERIFY(!call("list_export_formats", {}).value("formats").toArray().isEmpty());
        QVERIFY(call("get_ui", {}).contains("playhead"));
        QVERIFY(call("list_projects", {}).contains("open"));
        QVERIFY(call("list_compositions", {}).value("compositions").toArray().size() >= 1);
    }

    void exportsAndWaits()
    {
        QVERIFY(call("new_project", {}).value("ok").toBool());
        QVERIFY(call("add_title", {{"text", "Out"}, {"start", 0}, {"duration", 0.5}}).value("ok").toBool());
        QVERIFY(errorOf("export", {{"format", "mp4"}, {"alpha", true}}).contains("alpha"));
        QVERIFY(errorOf("export", {{"format", "gif"}, {"loudness", -16}}).contains("loudness"));
        QVERIFY(errorOf("export", {{"format", "mp4"}, {"codec", "vp9"}}).contains("not supported"));
        QStringList formatNames;
        for (const QJsonValue &f : call("list_export_formats", {}).value("formats").toArray())
            formatNames << f.toObject().value("name").toString();
        for (const char *n : {"webm", "gif", "apng", "png_sequence", "exr_sequence", "mp3"})
            QVERIFY(formatNames.contains(QLatin1String(n)));
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        // the default folder is the person's; use a name that cannot clash and remove the file after
        const QString name = QStringLiteral("moga-mcp-test-%1").arg(QDateTime::currentMSecsSinceEpoch());
        bool isError = false;
        const QJsonObject done = call("export", {{"name", name}, {"format", "mp4"}, {"height", 360}, {"wait", true}}, &isError);
        QVERIFY2(!isError, qPrintable(done.value("text").toString()));
        const QString path = done.value("path").toString();
        QVERIFY(QFileInfo::exists(path));
        QVERIFY(QFileInfo(path).size() > 1000);
        QVERIFY(errorOf("export", {{"name", name}}).contains("already exists"));
        QVERIFY(call("export_status", {}).value("last").toObject().value("ok").toBool());
        QFile::remove(path);

        // The new formats, loudness and the captions file go through the same route.
        const QString name2 = name + QStringLiteral("-b");
        const QJsonObject webm = call("export", {{"name", name2}, {"format", "webm"}, {"alpha", true}, {"height", 180},
                                                 {"loudness", -16}, {"captions", true}, {"wait", true}}, &isError);
        QVERIFY2(!isError, qPrintable(webm.value("text").toString()));
        const QString webmPath = webm.value("path").toString();
        QVERIFY(webmPath.endsWith(".webm") && QFileInfo(webmPath).size() > 500);
        const QString srt = QFileInfo(webmPath).dir().filePath(name2 + ".srt");
        QVERIFY(QFileInfo::exists(srt));
        QFile::remove(webmPath);
        QFile::remove(srt);
        const QString name3 = name + QStringLiteral("-c");
        const QJsonObject seq = call("export", {{"name", name3}, {"format", "png_sequence"}, {"height", 90}, {"wait", true}}, &isError);
        QVERIFY2(!isError, qPrintable(seq.value("text").toString()));
        QVERIFY(QDir(seq.value("path").toString()).entryList({"*.png"}).size() >= 1);
        QDir(seq.value("path").toString()).removeRecursively();
        const QString name4 = name + QStringLiteral("-d");
        const QJsonObject tall = call("export", {{"name", name4}, {"format", "mov"}, {"codec", "dnxhr_sq"}, {"shape", "vertical"},
                                                 {"height", 360}, {"reframe_x", 0.3}, {"wait", true}}, &isError);
        QVERIFY2(!isError, qPrintable(tall.value("text").toString()));
        QVERIFY(QFileInfo(tall.value("path").toString()).size() > 1000);
        QFile::remove(tall.value("path").toString());
    }

    void httpTransport()
    {
        QNetworkAccessManager net;
        const QUrl url(QStringLiteral("http://127.0.0.1:%1/mcp").arg(server->port()));
        const auto post = [&](const QJsonObject &body) {
            QNetworkRequest request(url);
            request.setHeader(QNetworkRequest::ContentTypeHeader, "application/json");
            QNetworkReply *reply = net.post(request, QJsonDocument(body).toJson(QJsonDocument::Compact));
            QEventLoop loop;
            QObject::connect(reply, &QNetworkReply::finished, &loop, &QEventLoop::quit);
            loop.exec();
            const int status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
            const QJsonObject json = QJsonDocument::fromJson(reply->readAll()).object();
            reply->deleteLater();
            return std::pair{status, json};
        };
        auto [s1, init] = post({{"jsonrpc", "2.0"}, {"id", 1}, {"method", "initialize"},
                                {"params", QJsonObject{{"protocolVersion", "2025-03-26"}}}});
        QCOMPARE(s1, 200);
        QCOMPARE(init.value("result").toObject().value("serverInfo").toObject().value("name").toString(), QStringLiteral("mogavideoedit"));
        auto [s2, listed] = post({{"jsonrpc", "2.0"}, {"id", 2}, {"method", "tools/list"}});
        QCOMPARE(s2, 200);
        QCOMPARE(listed.value("result").toObject().value("tools").toArray().size(), tools->names().size());
        auto [s3, called] = post({{"jsonrpc", "2.0"}, {"id", 3}, {"method", "tools/call"},
                                  {"params", QJsonObject{{"name", "get_ui"}, {"arguments", QJsonObject{}}}}});
        QCOMPARE(s3, 200);
        QVERIFY(!called.value("result").toObject().value("isError").toBool());
        QCOMPARE(called.value("id").toInt(), 3);
        auto [s4, ignored] = post({{"jsonrpc", "2.0"}, {"method", "notifications/initialized"}});
        QCOMPARE(s4, 202);
        auto [s5, missing] = post({{"jsonrpc", "2.0"}, {"id", 5}, {"method", "nothing/here"}});
        QCOMPARE(missing.value("error").toObject().value("code").toInt(), -32601);
        Q_UNUSED(ignored);
        Q_UNUSED(s5);
    }

    void saveAsNeverOverwritesUnlessAsked()
    {
        QVERIFY(call("new_project", {}).value("ok").toBool());
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const QString path = dir.filePath("a.mogaproj");
        QVERIFY(call("save_project_as", {{"path", path}}).value("ok").toBool());
        QVERIFY(QFileInfo::exists(path));
        QVERIFY(call("close_project", {{"discard", true}}).value("ok").toBool()); // it must not stay open in a tab
        QVERIFY(errorOf("save_project_as", {{"path", path}}).contains("already exists"));
        QVERIFY(call("save_project_as", {{"path", path}, {"overwrite", true}}).value("ok").toBool());
    }

    void anInspectorGestureSurvivesAnMcpEdit()
    {
        QVERIFY(call("new_project", {{"width", 1280}, {"height", 720}, {"fps", 30}}).value("ok").toBool());
        auto &s = const_cast<std::remove_cvref_t<decltype(c->session())> &>(c->session());
        s.beginGesture("Drag");
        QVERIFY(s.setSequence(640, 360, 30)); // the person's drag so far
        QVERIFY(call("set_sequence", {{"width", 800}, {"height", 450}}).value("ok").toBool());
        // Their gesture is still open, under its own name, and the tool's edit is not folded into it.
        QVERIFY(s.inGesture());
        QCOMPARE(s.gestureName(), QStringLiteral("Drag"));
        QCOMPARE(s.project().width, 800);
        c->endEdit();
        QVERIFY(!s.inGesture());
        QVERIFY(s.undo()); // the tool's change
        QCOMPARE(s.project().width, 640);
        QVERIFY(s.undo()); // the drag, on its own
        QCOMPARE(s.project().width, 1280);
        QVERIFY(call("close_project", {{"discard", true}}).value("ok").toBool());
    }

    void dropsIdleConnectionsAndCapsTheirNumber()
    {
        Server small(tools);
        small.setIdleTimeout(200);
        small.setMaxConnections(2);
        QVERIFY(small.listen(0));
        const auto open = [&](QTcpSocket &s) {
            s.connectToHost(QHostAddress::LocalHost, small.port());
            return s.waitForConnected(3000);
        };
        QTcpSocket a, b, third;
        QVERIFY(open(a));
        QVERIFY(open(b));
        QTest::qWait(100); // let the server accept both
        QVERIFY(open(third));
        QVERIFY(QTest::qWaitFor([&] { return third.state() != QAbstractSocket::ConnectedState || third.bytesAvailable() > 0; }, 3000));
        QVERIFY(third.readAll().startsWith("HTTP/1.1 503"));
        // the quiet ones are cut off by the idle timeout
        QVERIFY(QTest::qWaitFor([&] { return a.state() != QAbstractSocket::ConnectedState; }, 3000));
        QVERIFY(QTest::qWaitFor([&] { return b.state() != QAbstractSocket::ConnectedState; }, 3000));
    }

    void dripFeedExpiresButLongCallsSurvive()
    {
        Server small(tools);
        small.setIdleTimeout(400);
        QVERIFY(small.listen(0));
        // a byte every 100 ms never completes the request: the absolute deadline cuts it off
        QTcpSocket drip;
        drip.connectToHost(QHostAddress::LocalHost, small.port());
        QVERIFY(drip.waitForConnected(3000));
        const QByteArray head = "POST /mcp HTTP/1.1\r\nHost: localhost\r\nContent-Length: 1000\r\n\r\n";
        QElapsedTimer clock;
        clock.start();
        for (int i = 0; i < head.size() && drip.state() == QAbstractSocket::ConnectedState && clock.elapsed() < 3000; ++i) {
            drip.write(head.mid(i, 1));
            drip.flush();
            QTest::qWait(100);
        }
        QVERIFY(QTest::qWaitFor([&] { return drip.state() != QAbstractSocket::ConnectedState; }, 3000));
        // a complete request is not subject to the deadline while the call runs
        QTcpSocket whole;
        whole.connectToHost(QHostAddress::LocalHost, small.port());
        QVERIFY(whole.waitForConnected(3000));
        const QByteArray body = R"({"jsonrpc":"2.0","id":1,"method":"ping"})";
        whole.write("POST /mcp HTTP/1.1\r\nHost: localhost\r\nContent-Length: " + QByteArray::number(body.size()) + "\r\n\r\n" + body);
        QVERIFY(QTest::qWaitFor([&] { return whole.bytesAvailable() > 0 || whole.state() != QAbstractSocket::ConnectedState; }, 3000));
        QVERIFY(whole.readAll().startsWith("HTTP/1.1 200"));
    }

    void refusesForeignHostsAndBigBodies()
    {
        const auto raw = [&](const QByteArray &request) {
            QTcpSocket socket;
            socket.connectToHost(QHostAddress::LocalHost, server->port());
            static_cast<void>(QTest::qWaitFor([&] { return socket.state() == QAbstractSocket::ConnectedState; }, 3000));
            socket.write(request);
            static_cast<void>(QTest::qWaitFor([&] { return socket.state() != QAbstractSocket::ConnectedState; }, 3000));
            return socket.readAll();
        };
        const QByteArray body = R"({"jsonrpc":"2.0","id":1,"method":"ping"})";
        const auto post = [&](const QByteArray &host, const QByteArray &extra) {
            return raw("POST /mcp HTTP/1.1\r\nHost: " + host + "\r\n" + extra + "Content-Length: " + QByteArray::number(body.size())
                       + "\r\n\r\n" + body);
        };
        QVERIFY(post("127.0.0.1:1", "").startsWith("HTTP/1.1 200"));
        QVERIFY(post("evil.example.com", "").startsWith("HTTP/1.1 403"));
        QVERIFY(post("127.0.0.1", "Origin: http://evil.example.com\r\n").startsWith("HTTP/1.1 403"));
        QVERIFY(raw("GET /mcp HTTP/1.1\r\nHost: localhost\r\n\r\n").startsWith("HTTP/1.1 405"));
        QVERIFY(raw("POST /mcp HTTP/1.1\r\nHost: localhost\r\nContent-Length: 99999999\r\n\r\n").startsWith("HTTP/1.1 413"));
        QVERIFY(raw("POST /elsewhere HTTP/1.1\r\nHost: localhost\r\nContent-Length: 0\r\n\r\n").startsWith("HTTP/1.1 404"));
    }
    void measuresSoundAndPicture()
    {
        using namespace moga::analyze;
        // Pause plan: air is kept round each stretch, only pieces of 0.3 s or more go, silence-only shots stay.
        const QList<Span> cuts = pausesToCut({{1, 2}, {2.2, 3}, {5, 6}}, 0, 8);
        QCOMPARE(cuts.size(), 3);
        QCOMPARE(cuts.at(0).end, 0.88);
        QCOMPARE(cuts.at(1).start, 3.2);
        QCOMPARE(cuts.at(1).end, 4.88);
        QCOMPARE(cuts.at(2).start, 6.2);
        QVERIFY(pausesToCut({}, 0, 8).isEmpty());

        QTemporaryDir dir;
        writeFile(dir.filePath("talk.wav"), wav(4, talking));
        const auto spans = soundSpans(dir.filePath("talk.wav"), 0, 4);
        QVERIFY(spans.has_value());
        QCOMPARE(spans->size(), 2);
        QVERIFY(std::abs(spans->at(0).end - 1) < 0.05);
        QVERIFY(std::abs(spans->at(1).start - 2.5) < 0.05);
        QVERIFY(!soundSpans(dir.filePath("missing.wav"), 0, 4).has_value());

        std::vector<float> beat;
        for (int i = 0; i < 24000 * 30; ++i)
            beat.push_back(float(clicks(i / 24000.0)));
        const auto music = findBeats(beat, 24000);
        QVERIFY(music.has_value());
        QVERIFY2(std::abs(music->bpm - 120) < 1.5, qPrintable(QString::number(music->bpm)));
        QVERIFY(std::abs(music->beats.at(5) - music->beats.at(4) - 0.5) < 0.02);
        QVERIFY(!findBeats(std::vector<float>(24000 * 3), 24000).has_value()); // too short to have a tempo

        QList<QImage> frames;
        QList<double> times;
        for (int i = 0; i < 10; ++i) {
            QImage image(96, 54, QImage::Format_RGB32);
            image.fill(i < 6 ? Qt::darkBlue : Qt::yellow);
            frames << image;
            times << i * 0.2;
        }
        const QList<double> shots = sceneCuts(frames, times);
        QCOMPARE(shots.size(), 1);
        QVERIFY(std::abs(shots.first() - 1.1) < 1e-6);
        QVERIFY(sceneCuts(frames.mid(0, 6), times.mid(0, 6)).isEmpty());

        // Detail, change and exposure of a frame.
        FrameMeasure measure;
        const Sample flat = measure.sample(frames.first(), 0);
        QImage busy(160, 90, QImage::Format_RGB32);
        for (int y = 0; y < 90; ++y)
            for (int x = 0; x < 160; ++x)
                busy.setPixel(x, y, (x / 4 + y / 4) % 2 ? qRgb(255, 255, 255) : qRgb(0, 0, 0));
        const Sample detailed = measure.sample(busy, 1);
        QVERIFY(flat.sharpness < 1 && detailed.sharpness > 100);
        QCOMPARE(flat.motion, 0.0);
        QVERIFY(detailed.motion > 0.2);
        ClipAnalysis clip;
        clip.duration = 6;
        for (int i = 0; i < 12; ++i) // blurred first half, sharp second
            clip.samples << Sample{0.25 + i * 0.5, 0.45, i < 6 ? 1.0 : 500.0, 0, 0.2};
        const QList<Moment> best = bestMoments(clip, 6, 2);
        QVERIFY(!best.isEmpty() && best.first().start >= 2.75);
        for (int i = 1; i < best.size(); ++i)
            QVERIFY(best.at(i).end <= best.first().start || best.at(i).start >= best.first().end);
    }

    void looksNotesAndAnalyzes()
    {
        QVERIFY(call("new_project", {{"width", 640}, {"height", 360}, {"fps", 30}}).value("ok").toBool());
        const QString video = call("import_media", {{"paths", QJsonArray{dataPath("a_clip.mp4")}}})
                                  .value("imported").toArray().first().toObject().value("id").toString();
        QJsonObject raw;
        bool isError = false;
        call("look_at_media", {{"asset_id", video}, {"frames", 4}}, &isError, &raw);
        QVERIFY(!isError);
        const QJsonArray content = raw.value("content").toArray();
        QCOMPARE(content.size(), 2);
        QCOMPARE(content.at(0).toObject().value("mimeType").toString(), QStringLiteral("image/jpeg"));
        const QImage sheet = QImage::fromData(QByteArray::fromBase64(content.at(0).toObject().value("data").toString().toLatin1()), "JPEG");
        QVERIFY(sheet.width() > sheet.height() && sheet.width() > 600); // four across
        QVERIFY(content.at(1).toObject().value("text").toString().contains("Frames at "));
        QVERIFY(content.at(1).toObject().value("text").toString().contains("Save what you see"));

        const QJsonObject analysis = call("analyze_media", {{"asset_id", video}, {"moment_length", 1}}, &isError);
        QVERIFY2(!isError, qPrintable(analysis.value("text").toString()));
        QVERIFY(!analysis.value("best_moments").toArray().isEmpty());
        const double brightness = analysis.value("average_brightness").toDouble();
        QVERIFY(brightness > 0 && brightness < 1);
        QVERIFY(!analysis.contains("has_faces")); // not measured, so not claimed
        QCOMPARE(call("analyze_media", {{"asset_id", video}, {"moment_length", 1}}).value("best_moments"), analysis.value("best_moments")); // cached

        QVERIFY(call("note_media", {{"asset_id", video}, {"notes", "0-2s test card"}}).value("saved").toBool());
        QCOMPARE(call("list_media", {}).value("media").toArray().first().toObject().value("notes").toString(),
                 QStringLiteral("0-2s test card"));
        QTemporaryDir dir;
        const QString project = dir.filePath("notes.mogaproj");
        QVERIFY(errorOf("save_project_as", {{"path", project}}).isEmpty());
        QVERIFY(call("new_project", {}).value("ok").toBool());
        QVERIFY(errorOf("open_project", {{"path", project}}).isEmpty());
        QCOMPARE(call("list_media", {}).value("media").toArray().first().toObject().value("notes").toString(),
                 QStringLiteral("0-2s test card"));
        QVERIFY(errorOf("note_media", {{"asset_id", "nothing"}, {"notes", "x"}}).contains("No library item"));

        writeFile(dir.filePath("beat.wav"), wav(30, clicks));
        const QString song = call("import_media", {{"paths", QJsonArray{dir.filePath("beat.wav")}}})
                                 .value("imported").toArray().first().toObject().value("id").toString();
        const QJsonObject beats = call("analyze_media", {{"asset_id", song}}, &isError);
        QVERIFY2(!isError, qPrintable(beats.value("text").toString()));
        QVERIFY(std::abs(beats.value("bpm").toDouble() - 120) < 1.5);
        QVERIFY(beats.value("bar_starts").toArray().size() >= 4);
        QVERIFY(errorOf("look_at_media", {{"asset_id", song}}).contains("sound only"));
    }

    void cutsSilences()
    {
        // A video with two bursts of sound, made by exporting one.
        QTemporaryDir dir;
        writeFile(dir.filePath("talk.wav"), wav(4.5, talking));
        QVERIFY(call("new_project", {{"width", 320}, {"height", 180}, {"fps", 30}}).value("ok").toBool());
        const QString sound = call("import_media", {{"paths", QJsonArray{dir.filePath("talk.wav")}}})
                                  .value("imported").toArray().first().toObject().value("id").toString();
        QVERIFY(call("add_solid", {{"color", "#336699"}, {"duration", 4.5}}).value("ok").toBool());
        QVERIFY(call("add_clip", {{"asset_id", sound}, {"start", 0}}).value("ok").toBool());
        const QString name = QStringLiteral("moga-silence-%1").arg(QDateTime::currentMSecsSinceEpoch());
        bool isError = false;
        const QJsonObject done = call("export", {{"name", name}, {"format", "mp4"}, {"wait", true}}, &isError);
        QVERIFY2(!isError, qPrintable(done.value("text").toString()));
        const QString path = done.value("path").toString();

        QVERIFY(call("new_project", {{"width", 320}, {"height", 180}, {"fps", 30}}).value("ok").toBool());
        const QString video = call("import_media", {{"paths", QJsonArray{path}}})
                                  .value("imported").toArray().first().toObject().value("id").toString();
        QVERIFY(call("add_clip", {{"asset_id", video}, {"start", 0}, {"track", "V1"}}).value("ok").toBool());
        const double before = c->composition().value("duration").toDouble();
        QCOMPARE(c->cutSilences(), 2);
        const double after = c->composition().value("duration").toDouble();
        QVERIFY2(std::abs(after - 2.52) < 0.2, qPrintable(QString::number(after)));
        // Picture and sound stay the same length and together.
        const QJsonArray clips = call("get_project", {}).value("clips").toArray();
        double videoLength = 0, audioLength = 0;
        for (const QJsonValue &v : clips) {
            const QJsonObject o = v.toObject();
            (o.value("kind").toString() == QLatin1String("audio") ? audioLength : videoLength) += o.value("duration").toDouble();
        }
        if (audioLength > 0)
            QVERIFY(std::abs(videoLength - audioLength) < 0.05);
        QCOMPARE(c->cutSilences(), 0); // already tight
        c->undo();
        QCOMPARE(c->composition().value("duration").toDouble(), before); // one step
        QFile::remove(path);
    }

    void downloadsOnlyAudioOverHttps()
    {
        const QByteArray sound = wav(2, tone);
        QTcpServer web;
        QVERIFY(web.listen(QHostAddress::LocalHost, 0));
        connect(&web, &QTcpServer::newConnection, this, [&] {
            QTcpSocket *socket = web.nextPendingConnection();
            connect(socket, &QTcpSocket::readyRead, socket, [&, socket] {
                if (!socket->canReadLine())
                    return;
                const QByteArray target = socket->readLine().split(' ').value(1);
                socket->readAll();
                QByteArray head = "HTTP/1.1 200 OK\r\nContent-Type: audio/wav\r\n", body = sound;
                if (target == "/page")
                    head = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n", body = "<html></html>";
                else if (target == "/junk.mp3")
                    body = QByteArray(2000, 'x');
                else if (target == "/missing")
                    head = "HTTP/1.1 404 Not Found\r\n", body = "no";
                else if (target == "/elsewhere")
                    head = "HTTP/1.1 302 Found\r\nLocation: http://10.0.0.1/a.wav\r\n", body = {};
                else if (target == "/away")
                    head = "HTTP/1.1 302 Found\r\nLocation: file:///C:/Windows/win.ini\r\n", body = {};
                socket->write(head + "Content-Length: " + QByteArray::number(body.size()) + "\r\nConnection: close\r\n\r\n" + body);
                socket->disconnectFromHost();
            });
        });
        const QString base = QStringLiteral("http://127.0.0.1:%1").arg(web.serverPort());
        const auto args = [](const QString &url) {
            return QJsonObject{{"url", url}, {"name", "Song: a/b"}, {"source_page", "test"}, {"licence", "CC0"}};
        };
        QTemporaryDir dir;
        QVERIFY(call("new_project", {}).value("ok").toBool());
        QVERIFY(errorOf("save_project_as", {{"path", dir.filePath("d.mogaproj")}}).isEmpty());

        QVERIFY(errorOf("download_media", args("file:///C:/Windows/win.ini")).contains("https"));
        QVERIFY(errorOf("download_media", args(base + "/a.wav")).contains("https")); // plain http, no test hook
        QVERIFY(errorOf("download_media", args("https://192.168.1.1/a.mp3")).contains("local network"));
        QVERIFY(errorOf("download_media", args("https://localhost/a.mp3")).contains("local network"));

        moga::mcp::downloadLimits().allowLoopbackHttp = true;
        bool isError = false;
        const QJsonObject out = call("download_media", args(base + "/a.wav"), &isError);
        QVERIFY2(!isError, qPrintable(out.value("text").toString()));
        const QString saved = out.value("added").toObject().value("saved_to").toString();
        QCOMPARE(QFileInfo(saved).fileName(), QStringLiteral("Song  a b.wav"));
        QCOMPARE(QFileInfo(saved).size(), sound.size());
        QCOMPARE(call("list_media", {}).value("media").toArray().size(), 1);
        QFile sources(QFileInfo(saved).absolutePath() + "/Sources.txt");
        QVERIFY(sources.open(QIODevice::ReadOnly));
        QVERIFY(sources.readAll().contains("Licence: CC0"));

        QVERIFY(errorOf("download_media", args(base + "/page")).contains("web page"));
        QVERIFY(errorOf("download_media", args(base + "/junk.mp3")).contains("isn't audio"));
        QVERIFY(errorOf("download_media", args(base + "/missing")).contains("404"));
        QVERIFY(!errorOf("download_media", args(base + "/away")).isEmpty()); // a redirect to a file is refused
        QVERIFY(errorOf("download_media", args(base + "/elsewhere")).contains("https")); // as is one to plain http elsewhere
        moga::mcp::downloadLimits().maxBytes = 1000;
        QVERIFY(errorOf("download_media", args(base + "/a.wav")).contains("too big"));
        moga::mcp::downloadLimits() = {};
        QCOMPARE(QDir(QFileInfo(saved).absolutePath()).entryList(QDir::Files).size(), 2); // nothing refused was left behind
    }
};

QTEST_MAIN(TestMcp)
#include "tst_mcp.moc"
