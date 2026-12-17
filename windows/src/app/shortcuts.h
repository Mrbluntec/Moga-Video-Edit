#pragma once
// Every action that can have a keyboard shortcut (the Mac's ShortcutAction ids). The window handles the
// first-listed (default) keys; a rebound key is translated back to them, so the dispatch stays in one place.

#include <QKeySequence>
#include <QStringList>
#include <QVector>

namespace moga::shortcuts {

struct Action {
    const char *id;
    const char *group;
    const char *title;
    QStringList defaults; // portable key sequences; the first is the one the menu names
};

inline const QVector<Action> &actions()
{
    static const QVector<Action> list{
        {"new", "File", "New Project", {"Ctrl+N"}},
        {"open", "File", "Open…", {"Ctrl+O"}},
        {"save", "File", "Save", {"Ctrl+S"}},
        {"saveAs", "File", "Save As…", {"Ctrl+Shift+S"}},
        {"importMedia", "File", "Import Media…", {"Ctrl+I"}},
        {"export", "File", "Export…", {"Ctrl+E"}},
        {"home", "File", "Home", {"Ctrl+Shift+H"}},
        {"settings", "File", "Settings…", {"Ctrl+,"}},
        {"closeTab", "Tabs", "Close Tab", {"Ctrl+W"}},
        {"previousTab", "Tabs", "Show Previous Tab", {"Ctrl+Shift+[", "Ctrl+Shift+Tab"}},
        {"nextTab", "Tabs", "Show Next Tab", {"Ctrl+Shift+]", "Ctrl+Tab"}},
        {"undo", "Edit", "Undo", {"Ctrl+Z"}},
        {"redo", "Edit", "Redo", {"Ctrl+Shift+Z", "Ctrl+Y"}},
        {"cut", "Edit", "Cut Clips", {"Ctrl+X"}},
        {"copy", "Edit", "Copy Clips", {"Ctrl+C"}},
        {"paste", "Edit", "Paste Clips", {"Ctrl+V"}},
        {"selectAll", "Edit", "Select All", {"Ctrl+A"}},
        {"split", "Clip", "Split at Playhead", {"Ctrl+K"}},
        {"addDissolve", "Clip", "Add Dissolve", {"Ctrl+D"}},
        {"detachAudio", "Clip", "Detach Audio", {"Ctrl+Shift+L"}},
        {"duplicate", "Clip", "Duplicate", {"Ctrl+Shift+D"}},
        {"precompose", "Clip", "Pre-compose", {"Ctrl+Alt+P"}},
        {"freezeFrame", "Clip", "Freeze Frame", {"Alt+F"}},
        {"reverse", "Clip", "Reverse", {"Alt+R"}},
        {"copyProperties", "Clip", "Copy Properties", {"Ctrl+Alt+C"}},
        {"pasteProperties", "Clip", "Paste Properties", {"Ctrl+Alt+V"}},
        {"copyGrade", "Clip", "Copy Grade", {"Ctrl+Shift+C"}},
        {"pasteGrade", "Clip", "Paste Grade", {"Ctrl+Shift+V"}},
        {"delete", "Clip", "Delete", {"Backspace", "Del"}},
        {"rippleDelete", "Clip", "Ripple Delete", {"Shift+Backspace", "Shift+Del"}},
        {"rippleTrimStart", "Clip", "Ripple Trim Start to Playhead", {"Q"}},
        {"rippleTrimEnd", "Clip", "Ripple Trim End to Playhead", {"W"}},
        {"addText", "Clip", "Add Text", {"Ctrl+T"}},
        {"revealInMedia", "Clip", "Reveal in Media", {"Shift+F"}},
        {"playPause", "Playback", "Play / Pause", {"Space"}},
        {"stepBack", "Playback", "Back One Frame", {"Left"}},
        {"stepForward", "Playback", "Forward One Frame", {"Right"}},
        {"previousEdit", "Playback", "Previous Edit", {"Up", "Shift+Left"}},
        {"nextEdit", "Playback", "Next Edit", {"Down", "Shift+Right"}},
        {"goToStart", "Playback", "Go to Start", {"Home"}},
        {"goToEnd", "Playback", "Go to End", {"End"}},
        {"loop", "Playback", "Loop Playback", {"L"}},
        {"fullScreenViewer", "Playback", "Full Screen Viewer", {"F"}},
        {"selectTool", "Tools", "Select Tool", {"V", "A"}},
        {"cutTool", "Tools", "Cut Tool", {"C"}},
        {"penTool", "Tools", "Pen Tool", {"G"}},
        {"addMarker", "Mark", "Add Marker", {"M"}},
        {"setIn", "Mark", "Set In", {"I"}},
        {"setOut", "Mark", "Set Out", {"O"}},
        {"clearIn", "Mark", "Clear In", {"Alt+I"}},
        {"clearOut", "Mark", "Clear Out", {"Alt+O"}},
        {"clearInOut", "Mark", "Clear In and Out", {"Shift+X"}},
        {"zoomIn", "View", "Zoom In", {"Ctrl+=", "="}},
        {"zoomOut", "View", "Zoom Out", {"Ctrl+-", "-"}},
        {"zoomToFit", "View", "Zoom to Fit", {"Ctrl+0", "\\", "Shift+Z"}},
        {"revealKeyframed", "View", "Reveal Keyframed Properties", {"U"}},
        {"revealPosition", "View", "Reveal Position", {"P"}},
        {"revealScale", "View", "Reveal Scale", {"S"}},
        {"revealRotation", "View", "Reveal Rotation", {"R"}},
        {"revealOpacity", "View", "Reveal Opacity", {"T"}},
        {"snapping", "View", "Snapping", {"N"}},
        {"sticky", "View", "Sticky Edges", {"Shift+R"}},
        {"skimming", "View", "Skimming", {"K"}},
        {"audioScrubbing", "View", "Audio Scrubbing", {"Shift+S"}},
        {"safeMargins", "View", "Safe Margins", {"'"}},
    };
    return list;
}

// One spelling for a key press: Shift changes some keys' names on most layouts.
inline int normalized(int key, int modifiers)
{
    modifiers &= int(Qt::ShiftModifier | Qt::ControlModifier | Qt::AltModifier | Qt::MetaModifier);
    if (key == Qt::Key_Backtab)
        key = Qt::Key_Tab;
    else if (key == Qt::Key_BraceLeft)
        key = Qt::Key_BracketLeft;
    else if (key == Qt::Key_BraceRight)
        key = Qt::Key_BracketRight;
    else if (key == Qt::Key_Plus) {
        key = Qt::Key_Equal;
        modifiers &= ~int(Qt::ShiftModifier);
    }
    return key | modifiers;
}

// 0 when the text is not one key with its modifiers.
inline int parse(const QString &text)
{
    const QKeySequence sequence = QKeySequence::fromString(text, QKeySequence::PortableText);
    if (sequence.count() != 1 || sequence[0].key() == Qt::Key_unknown)
        return 0;
    return normalized(int(sequence[0].key()), int(sequence[0].keyboardModifiers()));
}

inline QString text(int combined)
{
    return QKeySequence(combined).toString(QKeySequence::PortableText);
}

} // namespace moga::shortcuts
