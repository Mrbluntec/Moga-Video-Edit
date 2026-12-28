#include <QFontDatabase>
#include "recentprojects.h"
#include "thumbnailprovider.h"
#include "magicagent.h"
#include "projectcontroller.h"
#include "selftest.h"
#include "startup.h"
#include "mcpserver.h"

#include <QCommandLineParser>
#include <QDeadlineTimer>
#include <QDir>
#include <QGuiApplication>
#include <QIcon>
#include <QImage>
#include <QQmlApplicationEngine>
#include <QQmlError>
#include <QQuickStyle>
#include <QQuickWindow>
#include <QSaveFile>
#include <QStandardPaths>
#include <QTimer>

#ifdef Q_OS_WIN
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#endif

#include <cstdio>
#include <memory>

namespace {

void printError(const QString &message)
{
    std::fprintf(stderr, "moga_video_edit: %s\n", qPrintable(message));
}

// The GUI build has no console, so a startup failure would vanish: tell the person in a message box.
// Never shown by --selftest, --screenshot or an offscreen run (CI), which read the exit code instead.
void reportFatal(const QString &message, bool interactive)
{
    printError(message);
#ifdef Q_OS_WIN
    if (interactive)
        MessageBoxW(nullptr, reinterpret_cast<const wchar_t *>(message.utf16()),
                    L"Moga Video Edit", MB_OK | MB_ICONERROR | MB_SETFOREGROUND);
#else
    Q_UNUSED(interactive)
#endif
}

bool writePng(const QImage &image, const QString &path)
{
    QSaveFile file(path);
    return !image.isNull() && file.open(QIODevice::WriteOnly) && image.save(&file, "PNG") && file.commit();
}

QStringList qmlWarnings;
QtMessageHandler previousHandler = nullptr;

void collectWarnings(QtMsgType type, const QMessageLogContext &context, const QString &message)
{
    const QString file = QString::fromUtf8(context.file);
    if (type != QtDebugMsg && type != QtInfoMsg
        && (message.contains(QLatin1String("qrc:")) || message.contains(QLatin1String("QML"))
            || file.endsWith(QLatin1String(".qml"))))
        qmlWarnings << message;
    previousHandler(type, context, message);
}

} // namespace

int main(int argc, char *argv[])
{
    QGuiApplication app(argc, argv);
    QGuiApplication::setApplicationName(QStringLiteral("Moga Video Edit"));
    QGuiApplication::setOrganizationName(QStringLiteral("MogaGod"));
    QGuiApplication::setApplicationVersion(QStringLiteral("1.1.0"));
    QGuiApplication::setWindowIcon(QIcon(QStringLiteral(":/icons/MogaVideoEdit-256.png")));
    QQuickStyle::setStyle(QStringLiteral("Basic"));

    QCommandLineParser parser;
    parser.addHelpOption();
    parser.addVersionOption();
    parser.addPositionalArgument(QStringLiteral("project"),
                                 QStringLiteral(".mogaproj or .room project (with --selftest: media folder)."));
    const QCommandLineOption screenshot(QStringLiteral("screenshot"),
                                        QStringLiteral("Capture the window into <png> and quit."),
                                        QStringLiteral("png"));
    const QCommandLineOption selftest(QStringLiteral("selftest"),
                                      QStringLiteral("Test the application end to end in <folder> and quit."),
                                      QStringLiteral("folder"));
    const QCommandLineOption noMcp(QStringLiteral("no-mcp"), QStringLiteral("Do not start the MCP server on 127.0.0.1:47920."));
    const QCommandLineOption themeOption(QStringLiteral("theme"),
                                         QStringLiteral("Draw with <name> (auto, moga, dark, grey, amber, light) for this run, e.g. with --screenshot."),
                                         QStringLiteral("name"));
    const QCommandLineOption sizeOption(QStringLiteral("size"),
                                        QStringLiteral("Window size <WxH> in logical pixels, e.g. 1480x890 with --screenshot (the offscreen screen is only 800x600)."),
                                        QStringLiteral("WxH"));
    parser.addOptions({screenshot, selftest, noMcp, themeOption, sizeOption});
    parser.process(app);

    const QStringList files = parser.positionalArguments();
    const bool capture = parser.isSet(screenshot);
    const bool testing = parser.isSet(selftest);
#ifdef Q_OS_WIN
    if (QGuiApplication::platformName() == "offscreen") {
        const auto fonts = qEnvironmentVariable("WINDIR") + "/Fonts/";
        for (const auto *file : {"segoeui.ttf", "segoeuib.ttf", "seguisb.ttf", "consola.ttf"})
            QFontDatabase::addApplicationFont(fonts + file);
        app.setFont(QFont("Segoe UI", 9));
    }
#endif
    if (testing) {
        if (files.isEmpty()) {
            printError(QStringLiteral("--selftest needs the test media folder."));
            return 2;
        }
        previousHandler = qInstallMessageHandler(collectWarnings);
    }

    ProjectController controller;
    // The MCP server (same tools as the Mac app) listens on 127.0.0.1 only; never in the capture and test modes.
    RecentProjects history(!testing && !capture);
    std::unique_ptr<moga::mcp::Tools> mcpTools;
    std::unique_ptr<moga::mcp::Server> mcpServer;
    if (!testing && !capture && !parser.isSet(noMcp)) {
        mcpTools = std::make_unique<moga::mcp::Tools>(&controller, history);
        mcpServer = std::make_unique<moga::mcp::Server>(mcpTools.get());
        if (!mcpServer->listen())
            printError(QStringLiteral("MCP server not started: %1").arg(mcpServer->errorString()));
    }
    // The runs of Magic with an external agent (Claude, ChatGPT, Antigravity) serve their draft
    // through the ?draft= addresses of this server.
    controller.magic()->wireServer(mcpServer.get());
    bool opened = true;
    if (!files.isEmpty() && !testing) {
        opened = controller.openFile(QDir::current().absoluteFilePath(files.first()));
        if (!opened)
            printError(controller.status());
    }
    if (capture && (files.isEmpty() || !opened)) {
        if (files.isEmpty())
            printError(QStringLiteral("--screenshot needs a project."));
        return 2;
    }
    if (parser.isSet(themeOption))
        controller.setPref(QStringLiteral("appearance"), parser.value(themeOption)); // this run only unless prefs are on
    if (testing)
        controller.player().setVolume(0);
    else if (!capture) {
        controller.enableRecovery(QStandardPaths::writableLocation(QStandardPaths::AppDataLocation));
        controller.enablePrefs();
    }

    QQmlApplicationEngine engine;
    engine.addImageProvider(QStringLiteral("thumb"), new ThumbnailProvider);
    engine.addImageProvider(QStringLiteral("wave"), new WaveformProvider);
    engine.addImageProvider(QStringLiteral("skim"), new SkimProvider);
    engine.addImageProvider(QStringLiteral("fxthumb"), new EffectThumbProvider);
    engine.addImageProvider(QStringLiteral("histogram"), new HistogramProvider);
    engine.setInitialProperties({{QStringLiteral("controller"), QVariant::fromValue(&controller)}, {"history", QVariant::fromValue(&history)}, {"showHome", startsOnHome(testing, capture, files, opened)}});
    QStringList loadProblems;
    QObject::connect(&engine, &QQmlApplicationEngine::warnings, &engine, [&loadProblems](const QList<QQmlError> &list) {
        for (const QQmlError &e : list)
            loadProblems << e.toString();
    });
    engine.loadFromModule("MogaVideoEdit", "Main");
    const bool interactive = !testing && !capture && QGuiApplication::platformName() != QLatin1String("offscreen");
    if (engine.rootObjects().isEmpty()) {
        for (const auto &message : qmlWarnings) printError(message);
        loadProblems.removeDuplicates();
        reportFatal(QStringLiteral("The interface could not be loaded. The installation may be incomplete: reinstall "
                                   "Moga Video Edit, or restore the qml folder next to the program.\n\n%1")
                        .arg(loadProblems.mid(0, 6).join(QLatin1Char('\n'))),
                    interactive);
        return 1;
    }
    auto *window = qobject_cast<QQuickWindow *>(engine.rootObjects().constFirst());
    if (!window) {
        reportFatal(QStringLiteral("The main window could not be created."), interactive);
        return 1;
    }

    if (parser.isSet(sizeOption)) {
        const QStringList wh = parser.value(sizeOption).split(QLatin1Char('x'));
        if (wh.size() == 2 && wh[0].toInt() > 0 && wh[1].toInt() > 0)
            window->resize(wh[0].toInt(), wh[1].toInt());
    }
    if (testing) {
        const QString out = QDir::current().absoluteFilePath(parser.value(selftest));
        const QString media = QDir::current().absoluteFilePath(files.first());
        QTimer::singleShot(0, window, [&controller, window, out, media] {
            QCoreApplication::exit(runSelfTest(controller, window, out, media, qmlWarnings) ? 1 : 0);
        });
    } else if (capture) {
        const QString target = QDir::current().absoluteFilePath(parser.value(screenshot));
        // Wait for the first preview frame, then give layouts and fonts time to settle.
        auto *poll = new QTimer(window);
        QObject::connect(poll, &QTimer::timeout, window,
                         [&controller, window, target, poll, deadline = QDeadlineTimer(15'000)] {
                             const bool ready = controller.composition().value("duration").toDouble() <= 0
                                 || !controller.frame().isNull();
                             if (!ready && !deadline.hasExpired())
                                 return;
                             poll->stop();
                             QTimer::singleShot(800, window, [window, target] {
                                 const bool saved = writePng(window->grabWindow(), target);
                                 if (!saved)
                                     printError(QStringLiteral("Could not write the capture to %1").arg(target));
                                 QCoreApplication::exit(saved ? 0 : 3);
                             });
                         });
        poll->start(50);
    }
    return app.exec();
}

