#pragma once

// Speech to text with whisper.cpp on this computer (optional at build time: WHISPER_DIR). Nothing is
// downloaded; the model is a ggml file the person has. Blocking: call it off the GUI thread.

#include "transcripts.h"

#include <atomic>
#include <functional>

namespace moga::speech {

bool available(); // built with whisper.cpp

// The model to use: `chosen` if set (empty result when it is gone), else the first ggml-*.bin (ggml-small.bin
// preferred) in models/ beside the program or in %APPDATA%/MogaVideoEdit/models. Empty when there is none.
QString findModel(const QString &chosen);

// "es" or "en" from a setting or locale ("es-EC"); anything else is "auto".
QString languageCode(const QString &locale);

struct Result {
    bool ok = false;
    bool cancelled = false;
    QString error;
    Transcript transcript;
};

// `language` is "auto", "es" or "en". `progress` gets 0...1.
Result transcribe(const QString &mediaPath, double duration, const QString &modelPath, const QString &language,
                  const std::atomic<bool> &cancel, const std::function<void(double)> &progress = {});

} // namespace moga::speech
