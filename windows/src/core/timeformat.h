#pragma once

#include <QString>

#include <optional>

// How times are written and read (Settings > Show time as; Mac: TimeStyle / Timecode in Project.swift).
// Two styles, as on the Mac: full timecode with frames ("00:00:05:15") or minutes and seconds with
// hundredths ("0:05.50", with hours when there are any). No GUI dependency.
namespace moga {

enum class TimeStyle { Timecode, Simple };

TimeStyle timeStyleFromName(const QString &name); // "simple" is Simple; anything else is Timecode
QString timeStyleName(TimeStyle style);           // "timecode" | "simple"

// A time in the chosen style. Non-drop-frame timecode counts frames at round(fps) per second.
QString formatTime(double seconds, double fps, TimeStyle style);
// Whole seconds only ("0:05", "1:02:05"): the ruler's labels once the zoom is wide enough.
QString formatTimeShort(double seconds);
// A ruler label: `step` is the distance between ticks in seconds. Timecode style always shows the
// frames; simple style shows hundredths only when the ticks are closer than a second (as the Mac does).
QString formatRulerLabel(double seconds, double step, double fps, TimeStyle style);

// Reads typed text. Timecode style: "1:02:03" counts from the right (frames, seconds, minutes, hours);
// plain digits are read in pairs from the right ("1000" is 10 seconds); ':', ';' and '.' separate.
// Simple style also takes "0:05.50" or "1:05" as minutes and seconds. nullopt when it does not parse.
std::optional<double> parseTime(const QString &text, double fps, TimeStyle style);

} // namespace moga
