#pragma once

#include "model.h"

namespace moga {

// FCPXML 1.10 of one composition (Final Cut Pro, DaVinci Resolve), as Mac Engine/FCPXMLExporter.swift.
// V1 is the spine; upper video tracks and unlinked sound are connected clips on lanes.
QString fcpxml(const Project &project, const Composition &timeline, const QString &title);

} // namespace moga
