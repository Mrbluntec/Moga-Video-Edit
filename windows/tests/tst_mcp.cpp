// The MCP server: the catalogue of the Mac app, the HTTP transport on loopback, the validation of
// arguments, and a real edit session driven through the tools.
#include "mcpserver.h"
#include "projectcontroller.h"

#include <QElapsedTimer>
#include <QEventLoop>
#include <QFile>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QNetworkAccessManager>
#include <QNetworkReply>
#include <QSet>
#include <QTcpSocket>
#include <QTemporaryDir>
#include <QtTest>

using namespace moga::mcp;

namespace {
QString dataPath(const QString &name) { return QString::fromUtf8(MOGA_TEST_DATA) + QLatin1Char('/') + name; }
}

class TestMcp : public QObject {
    Q_OBJECT

    ProjectController *c = nullptr;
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
        c = new ProjectController;
        tools = new Tools(c);
        server = new Server(tools);
        QVERIFY2(server->listen(0), qPrintable(server->errorString()));
    }

    void cleanupTestCase()
    {
        delete server;
        delete tools;
        delete c;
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
        QVERIFY(real.size() >= 45);
        for (const QString &n : none)
            QVERIFY2(!tools->unsupportedReason(n).isEmpty(), qPrintable(n));
        qInfo() << "MCP tools:" << tools->names().size() << "listed," << real.size() << "implemented," << none.size()
                << "answer 'not supported on Windows yet'";
    }

    void unsupportedAnswersClearly()
    {
        bool isError = false;
        const QJsonObject o = call(QStringLiteral("add_camera_layer"), {}, &isError);
        QVERIFY(isError);
        QVERIFY(o.value("text").toString().startsWith(QLatin1String("not supported on Windows yet: ")));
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
        QVERIFY(!transformed.value("not_applied").toArray().isEmpty()); // zoom is not supported: said, not hidden
        const QJsonObject keyed = call("set_keyframes", {{"clip_id", clip}, {"keyframes", QJsonArray{
            QJsonObject{{"property", "opacity"}, {"time", now.value("start").toDouble() + 0.2}, {"value", 0.2}},
            QJsonObject{{"property", "opacity"}, {"time", now.value("start").toDouble() + 0.8}, {"value", 1.0}, {"ease", "easeOut"}},
            QJsonObject{{"property", "posZ"}, {"time", 1}, {"value", 1}}}}});
        const QJsonArray results = keyed.value("results").toArray();
        QVERIFY(results.at(0).toObject().value("ok").toBool());
        QVERIFY(results.at(1).toObject().value("ok").toBool());
        QVERIFY(!results.at(2).toObject().value("ok").toBool()); // 3D is reported, not ignored

        // title, markers, range, tracks
        const QJsonObject title = call("add_title", {{"text", "Hello MCP"}, {"start", 0}, {"duration", 1}});
        QVERIFY(title.value("ok").toBool());
        const QString titleId = title.value("clips").toArray().first().toObject().value("id").toString();
        QVERIFY(call("set_title_style", {{"clip_id", titleId}, {"text", "Styled"}, {"size", 90}, {"bold", true}, {"color", "#FF8800"},
                                         {"outline", true}, {"shadow", true}, {"animation", QJsonObject{{"preset", "rise"}}}}).value("ok").toBool());
        QCOMPARE(call("get_project", {}).value("clips").toArray().first().toObject().value("name").toString().isEmpty(), false);
        QVERIFY(call("set_marker", {{"time", 3}, {"name", "beat"}}).value("ok").toBool());
        QCOMPARE(call("get_project", {}).value("markers").toArray().size(), 1);
        QVERIFY(call("set_in_out", {{"in", 1}, {"out", 3}}).value("in").toDouble() > 0.9);
        QVERIFY(call("add_track", {{"kind", "video"}}).value("track").toString().startsWith('V'));
        QVERIFY(call("set_track", {{"track", "V1"}, {"hidden", true}}).value("ok").toBool());
        QVERIFY(call("set_track", {{"track", "V1"}, {"hidden", false}}).value("ok").toBool());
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
        QVERIFY(errorOf("export", {{"format", "exr_sequence"}}).contains("not supported on Windows yet"));
        QVERIFY(errorOf("export", {{"format", "mp4"}, {"alpha", true}}).contains("alpha"));
        QVERIFY(errorOf("export", {{"format", "gif"}, {"loudness", -16}}).contains("loudness"));
        QVERIFY(errorOf("export", {{"format", "mkv"}, {"codec", "vp9"}}).contains("not supported"));
        QStringList formatNames;
        for (const QJsonValue &f : call("list_export_formats", {}).value("formats").toArray())
            formatNames << f.toObject().value("name").toString();
        for (const char *n : {"webm", "gif", "apng", "png_sequence"})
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
        QTcpSocket a, b, c;
        QVERIFY(open(a));
        QVERIFY(open(b));
        QTest::qWait(100); // let the server accept both
        QVERIFY(open(c));
        QVERIFY(QTest::qWaitFor([&] { return c.state() != QAbstractSocket::ConnectedState || c.bytesAvailable() > 0; }, 3000));
        QVERIFY(c.readAll().startsWith("HTTP/1.1 503"));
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
            QTest::qWaitFor([&] { return socket.state() == QAbstractSocket::ConnectedState; }, 3000);
            socket.write(request);
            QTest::qWaitFor([&] { return socket.state() != QAbstractSocket::ConnectedState; }, 3000);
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
};

QTEST_MAIN(TestMcp)
#include "tst_mcp.moc"
