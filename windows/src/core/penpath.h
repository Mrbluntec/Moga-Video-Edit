#pragma once

#include <QJsonObject>
#include <QPointF>
#include <QRectF>

#include <optional>

// The Bézier operations of the Pen tool (VectorMaskPath in Model/VectorMask.swift): a path is the JSON
// {"vertices": [{x, y, inX, inY, outX, outY}], "closed": bool}. Points are fractions of the clip's own
// picture (y from the top); the tangents are relative to their vertex. No GUI and no session here.
namespace moga::pen {

int count(const QJsonObject &path);
bool isClosed(const QJsonObject &path);
// A closed path has as many segments as vertices, an open one a few less.
int segmentCount(const QJsonObject &path);

QPointF vertexAt(const QJsonObject &path, int index);
QPointF inHandle(const QJsonObject &path, int index);  // absolute position
QPointF outHandle(const QJsonObject &path, int index); // absolute position
bool hasIn(const QJsonObject &path, int index);
bool hasOut(const QJsonObject &path, int index);

// The cubic Bézier of segment `seg` at t in 0..1.
QPointF eval(const QJsonObject &path, int seg, double t);

struct Hit {
    int segment = 0;
    double t = 0;
    double distance = 0; // in the units of x, with x scaled by `aspect`
};
// The nearest point of the outline to (x, y), sampled at 28 steps per segment like the Mac app.
// `aspect` (width / height) makes the distance the same in every direction on screen.
std::optional<Hit> closestPoint(const QJsonObject &path, double x, double y, double aspect);

// Adds a point on a segment without bending the curve (De Casteljau); returns its index.
int insertPoint(QJsonObject &path, int seg, double t);
// Puts a new corner point at the end; returns its index.
int append(QJsonObject &path, double x, double y);
// Pulls the out tangent to (dx, dy) and the in tangent to the opposite side (a drag with the Pen).
void setTangents(QJsonObject &path, int index, double dx, double dy);
// Moves one tangent; the other stays opposite and keeps its length unless `broken` (Alt).
void setHandle(QJsonObject &path, int index, bool isOut, double dx, double dy, bool broken);
// Moves a point, its tangents going along with it.
void moveVertex(QJsonObject &path, int index, double x, double y);
// A corner becomes smooth (Catmull-Rom tangents) and a smooth point a corner.
void toggleSmooth(QJsonObject &path, int index);
// Deletes a point; fewer than three leave the path open.
void removeVertex(QJsonObject &path, int index);
void setClosed(QJsonObject &path, bool closed);

// The box around the vertices (as VectorMaskPath.bounds), empty when there are none.
std::optional<QRectF> bounds(const QJsonObject &path);

} // namespace moga::pen
