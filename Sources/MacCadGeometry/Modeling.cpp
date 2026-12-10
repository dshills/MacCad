#include "GeometryInternal.h"

#include <BOPAlgo_CellsBuilder.hxx>
#include <BRepAdaptor_Curve.hxx>
#include <BRepAdaptor_Surface.hxx>
#include <BRepAlgoAPI_Cut.hxx>
#include <BRepAlgoAPI_Fuse.hxx>
#include <BRepAlgoAPI_Common.hxx>
#include <BRepAlgoAPI_Section.hxx>
#include <BRepAlgoAPI_Splitter.hxx>
#include <BRepBndLib.hxx>
#include <BRepBuilderAPI_Copy.hxx>
#include <BRepBuilderAPI_Transform.hxx>
#include <BRepGProp.hxx>
#include <GProp_GProps.hxx>
#include <BRepBuilderAPI_MakeEdge.hxx>
#include <BRepBuilderAPI_MakeFace.hxx>
#include <BRepBuilderAPI_MakePolygon.hxx>
#include <BRepBuilderAPI_MakeSolid.hxx>
#include <BRepBuilderAPI_MakeVertex.hxx>
#include <BRepBuilderAPI_MakeWire.hxx>
#include <BRepBuilderAPI_Sewing.hxx>
#include <BRepClass_FaceClassifier.hxx>
#include <BRepClass3d.hxx>
#include <BRepClass3d_SolidClassifier.hxx>
#include <BRepExtrema_DistShapeShape.hxx>
#include <BRepFilletAPI_MakeFillet.hxx>
#include <BRepFilletAPI_MakeChamfer.hxx>
#include <BRepLib.hxx>
#include <BRepOffsetAPI_DraftAngle.hxx>
#include <BRepOffsetAPI_MakePipeShell.hxx>
#include <BRepPrimAPI_MakePrism.hxx>
#include <BRepPrimAPI_MakeRevol.hxx>
#include <BRepTools.hxx>
#include <BRep_Builder.hxx>
#include <BRep_Tool.hxx>
#include <Draft_Modification.hxx>
#include <ElSLib.hxx>
#include <GC_MakeSegment2d.hxx>
#include <GCPnts_AbscissaPoint.hxx>
#include <Geom2dAPI_InterCurveCurve.hxx>
#include <Geom2d_BezierCurve.hxx>
#include <Geom2d_Circle.hxx>
#include <Geom2d_TrimmedCurve.hxx>
#include <GeomAPI.hxx>
#include <GeomConvert.hxx>
#include <GeomFill_Generator.hxx>
#include <Geom_BSplineSurface.hxx>
#include <Geom_BezierCurve.hxx>
#include <Geom_BezierSurface.hxx>
#include <Geom_Circle.hxx>
#include <Geom_SurfaceOfLinearExtrusion.hxx>
#include <IntAna2d_AnaIntersection.hxx>
#include <IntCurvesFace_ShapeIntersector.hxx>
#include <NCollection_Array1.hxx>
#include <NCollection_Array2.hxx>
#include <NCollection_DataMap.hxx>
#include <Precision.hxx>
#include <TopExp.hxx>
#include <TopExp_Explorer.hxx>
#include <TopoDS.hxx>
#include <TopoDS_Compound.hxx>
#include <TopoDS_Edge.hxx>
#include <TopoDS_Face.hxx>
#include <TopoDS_Iterator.hxx>
#include <TopoDS_Shell.hxx>
#include <TopoDS_Wire.hxx>
#include <TopLoc_Location.hxx>
#include <gp_Ax2.hxx>
#include <gp_Circ.hxx>
#include <gp_Circ2d.hxx>
#include <gp_Cone.hxx>
#include <gp_Cylinder.hxx>
#include <gp_Elips.hxx>
#include <gp_Lin.hxx>
#include <gp_Pln.hxx>
#include <gp_Quaternion.hxx>
#include <gp_Torus.hxx>
#include <math_Function.hxx>
#include <math_KronrodSingleIntegration.hxx>
#include <CommonCrypto/CommonDigest.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <iterator>
#include <limits>
#include <map>
#include <optional>
#include <set>
#include <stdexcept>
#include <tuple>
#include <type_traits>
#include <variant>

using namespace maccad;

namespace {
constexpr double tolerance = 0.00001;
const double fullCircle = 2 * std::acos(-1.0);
using Strings = std::set<std::string>;
const std::array<TopAbs_ShapeEnum, 3> selectable {TopAbs_FACE, TopAbs_EDGE, TopAbs_VERTEX};

std::string digest(const void *data, size_t count) {
    unsigned char bytes[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data, static_cast<CC_LONG>(count), bytes);
    constexpr char hex[] = "0123456789abcdef";
    std::string result;
    for (const auto byte : bytes) {
        result += hex[byte >> 4];
        result += hex[byte & 15];
    }
    return result;
}

std::string digest(const std::string &value) { return digest(value.data(), value.size()); }

// Inputs here are UUIDs, prior hex keys, and the fixed schema literals below.
std::string joined(const Strings &keys, bool quoted) {
    std::string result;
    for (const auto &key : keys) {
        if (!result.empty()) { result += ','; }
        result += quoted ? '"' + key + '"' : key;
    }
    return result;
}

std::string subshapeKey(const char *kind, const char *role, const Strings &sources) {
    return "shape/" + digest(std::string("[\"") + kind + "\",\"" + role + "\",[" + joined(sources, true) + "]]");
}

struct CircularDomain {
    gp_Pnt2d center;
    double radius, start, span;
};

struct ProfileCurve {
    occ::handle<Geom2d_Curve> curve;
    gp_Pnt2d first, last;
    std::string key;
    std::optional<CircularDomain> circular;
    bool spline;

    bool isFullCircle() const { return circular && circular->span == fullCircle; }
};

class ProfileError : public std::runtime_error {
public:
    ProfileError(const char *message, std::initializer_list<std::string> entities = {},
                 MCGInputRole input = MCG_INPUT_PROFILE)
        : std::runtime_error(message), entities(entities), input(input) {}

    MCGStatus diagnostic() const {
        auto result = status(MCG_UNSUPPORTED_TOPOLOGY, what(), input);
        for (size_t i = 0; i < std::min(entities.size(), std::size(result.sketchEntities)); ++i) {
            std::snprintf(result.sketchEntities[i], sizeof(result.sketchEntities[i]), "%s", entities[i].c_str());
        }
        return result;
    }

private:
    std::vector<std::string> entities;
    MCGInputRole input;
};

struct TaggedEdge { TopoDS_Edge edge; std::string key; };
struct TaggedVertex { TopoDS_Vertex vertex; Strings entities, endpoints; };
struct Loop {
    TopoDS_Face region;
    TopoDS_Wire wire;
    std::vector<TaggedEdge> edges;
    std::vector<size_t> curveIndices;
    gp_Pnt2d testPoint;
    std::vector<size_t> containers;
};

bool isImmediateHole(const Loop &loop, const Loop &outer, size_t index) {
    return loop.containers.size() == outer.containers.size() + 1
        && std::find(loop.containers.begin(), loop.containers.end(), index) != loop.containers.end();
}

std::optional<MCGPoint2> concentricCenter(const std::vector<Loop> &loops, size_t index,
                                          const std::vector<ProfileCurve> &curves) {
    const auto centerOf = [&](const Loop &loop) -> const gp_Pnt2d * {
        if (loop.curveIndices.size() != 1) { return nullptr; }
        const auto &curve = curves[loop.curveIndices.front()];
        return curve.isFullCircle() ? &curve.circular->center : nullptr;
    };
    const auto &outer = loops[index];
    const auto *center = centerOf(outer);
    if (!center) { return std::nullopt; }
    for (const auto &loop : loops) {
        if (!isImmediateHole(loop, outer, index)) { continue; }
        const auto *centerOfHole = centerOf(loop);
        if (!centerOfHole || centerOfHole->X() != center->X() || centerOfHole->Y() != center->Y()) {
            return std::nullopt;
        }
    }
    return MCGPoint2{center->X(), center->Y()};
}

bool near(const gp_Pnt2d &left, const gp_Pnt2d &right) { return left.Distance(right) <= tolerance; }

double endpointSpacing(double first, double second) {
    const double endpoint = std::max(std::abs(first), std::abs(second));
    return std::nextafter(endpoint, std::numeric_limits<double>::infinity()) - endpoint;
}

bool supportedSketchLine(MCGPoint2 first, MCGPoint2 last) {
    const auto dx = last.x - first.x, dy = last.y - first.y;
    const double span = std::hypot(dx, dy);
    if (!std::isfinite(span) || span <= 0) { return false; }
    // Match the sketch validator when distant endpoints round a 0.001 mm line down.
    const auto roundoff = 2 * (std::abs(dx / span) * endpointSpacing(first.x, last.x)
                               + std::abs(dy / span) * endpointSpacing(first.y, last.y));
    return span + roundoff >= 0.001;
}

bool localProfilePoint(MCGPoint2 point) {
    // A face sketch can use a frame origin up to 400,000 mm from zero on
    // each axis. Its local coordinates are projections of world differences.
    constexpr double faceLocalLimit = 866026;
    return std::abs(point.x) <= faceLocalLimit && std::abs(point.y) <= faceLocalLimit;
}

std::string profileKey(const MCGCurve &curve) {
    return std::string(curve.entity, strnlen(curve.entity, sizeof(curve.entity)));
}

std::array<MCGPoint2, 4> splinePoles(const MCGCurve &curve) {
    return {curve.start, curve.control1, curve.control2, curve.end};
}

std::array<double, 2> cubicStationaryParameters(const std::array<double, 4> &poles) {
    const auto first = poles[1] - poles[0], middle = poles[2] - poles[1], last = poles[3] - poles[2];
    const double a = (last - middle) - (middle - first), b = 2 * (middle - first), c = first;
    if (a == 0) { return {b == 0 ? 0 : -c / b, 0}; }
    const double discriminant = std::fma(b, b, -4 * a * c);
    if (discriminant < 0) { return {0, 0}; }
    const double q = -0.5 * (b + std::copysign(std::sqrt(discriminant), b));
    return q == 0 ? std::array<double, 2>{-b / (2 * a), 0} : std::array<double, 2>{q / a, c / q};
}

double cubicValue(const std::array<double, 4> &poles, double t) {
    const auto mix = [t](double a, double b) { return std::fma(t, b - a, a); };
    const auto a = mix(poles[0], poles[1]), b = mix(poles[1], poles[2]), c = mix(poles[2], poles[3]);
    return mix(mix(a, b), mix(b, c));
}

template <typename Projection>
std::array<double, 4> projectSpline(const MCGCurve &spline, Projection project) {
    std::array<double, 4> projected;
    const auto poles = splinePoles(spline);
    std::transform(poles.begin(), poles.end(), projected.begin(), project);
    return projected;
}

void checkSplineRegularity(const occ::handle<Geom2d_BezierCurve> &spline, const MCGCurve &input) {
    const auto x = projectSpline(input, [](MCGPoint2 point) { return point.x; });
    const auto y = projectSpline(input, [](MCGPoint2 point) { return point.y; });
    const auto span = [](const auto &values) {
        const auto [lo, hi] = std::minmax_element(values.begin(), values.end());
        return *hi - *lo;
    };
    const double precision = std::max(span(x), span(y)) * 128 * std::numeric_limits<double>::epsilon();
    const auto &dimension = span(x) >= span(y) ? x : y;
    for (const double t : cubicStationaryParameters(dimension)) {
        if (t > 0 && t < 1 && spline->DN(t, 1).Magnitude() <= precision) {
            throw ProfileError("A spline in this profile has a cusp or folds back on itself.", {profileKey(input)});
        }
    }
    const Geom2dAPI_InterCurveCurve selfIntersections(spline, tolerance);
    if (selfIntersections.NbPoints() || selfIntersections.NbSegments()) {
        throw ProfileError("A spline in this profile crosses or touches itself.", {profileKey(input)});
    }
}

ProfileCurve profileCurve(const MCGCurve &input) {
    occ::handle<Geom2d_Curve> curve;
    std::optional<CircularDomain> circular;
    switch (input.kind) {
    case MCG_LINE:
        curve = GC_MakeSegment2d(gp_Pnt2d(input.start.x, input.start.y), gp_Pnt2d(input.end.x, input.end.y)).Value();
        break;
    case MCG_CIRCLE: {
        const gp_Pnt2d center(input.center.x, input.center.y);
        curve = new Geom2d_Circle(gp_Ax2d(center, gp_Dir2d(1, 0)), input.radius);
        circular = CircularDomain{center, input.radius, 0, fullCircle};
        break;
    }
    case MCG_ARC: {
        const auto center = gp_Pnt2d(input.center.x, input.center.y);
        const auto start = gp_Dir2d(std::cos(input.startAngle), std::sin(input.startAngle));
        // Starting the parameter at zero preserves the signed sweep across the circle seam.
        const occ::handle<Geom2d_Circle> circle = new Geom2d_Circle(gp_Ax2d(center, start), input.radius, input.sweep > 0);
        curve = new Geom2d_TrimmedCurve(circle, 0, std::abs(input.sweep), true, false);
        const double ccwStart = std::atan2(start.Y(), start.X()) + std::min(0.0, input.sweep);
        const double normalized = std::fmod(ccwStart, fullCircle);
        circular = CircularDomain{center, input.radius, normalized < 0 ? normalized + fullCircle : normalized,
                                  std::abs(input.sweep)};
        break;
    }
    case MCG_SPLINE: {
        const auto points = splinePoles(input);
        if (!std::all_of(points.begin(), points.end(), localProfilePoint)
            || !supportedSketchLine(input.start, input.end)) {
            throw ProfileError("Spline endpoints must be at least 0.001 mm apart and all points must be in range.",
                               {profileKey(input)});
        }
        NCollection_Array1<gp_Pnt2d> poles(1, static_cast<int>(points.size()));
        for (size_t index = 0; index < points.size(); ++index) {
            poles.SetValue(static_cast<int>(index + 1), gp_Pnt2d(points[index].x, points[index].y));
        }
        const occ::handle<Geom2d_BezierCurve> spline = new Geom2d_BezierCurve(poles);
        checkSplineRegularity(spline, input);
        curve = spline;
        break;
    }
    }
    if (curve.IsNull()) { throw std::invalid_argument("Unsupported sketch curve."); }
    return {curve, curve->Value(curve->FirstParameter()), curve->Value(curve->LastParameter()),
            profileKey(input), circular, input.kind == MCG_SPLINE};
}

std::vector<Loop> connect(const std::vector<ProfileCurve> &curves, const gp_Pln &plane) {
    std::vector<bool> used(curves.size(), false);
    std::vector<Loop> loops;
    for (size_t seed = 0; seed < curves.size(); ++seed) {
        if (used[seed]) { continue; }
        BRepBuilderAPI_MakeWire builder;
        Loop loop;
        loop.testPoint = curves[seed].first;
        size_t current = seed;
        bool reverse = false;
        std::optional<gp_Pnt> firstPoint, previousEnd;
        do {
            const auto &item = curves[current];
            const auto end = reverse ? item.first : item.last;
            const bool closed = item.isFullCircle() || near(end, loop.testPoint);
            auto edge = BRepBuilderAPI_MakeEdge(GeomAPI::To3d(item.curve, plane)).Edge();
            if (reverse) { edge.Reverse(); }
            TopoDS_Vertex first, last;
            TopExp::Vertices(edge, first, last, true);
            // Widen only the intended joint when its endpoints differ. Inflating
            // exact vertices can make later Booleans overlook thin intersections.
            const auto join = [](const TopoDS_Vertex &vertex, const gp_Pnt &other) {
                const double gap = BRep_Tool::Pnt(vertex).Distance(other);
                if (gap >= BRep_Tool::Tolerance(vertex)) {
                    BRep_Builder().UpdateVertex(vertex, std::nextafter(gap, std::numeric_limits<double>::infinity()));
                }
            };
            if (!first.IsNull()) {
                if (!firstPoint) { firstPoint = BRep_Tool::Pnt(first); }
                if (previousEnd) { join(first, *previousEnd); }
            }
            if (!last.IsNull()) {
                previousEnd = BRep_Tool::Pnt(last);
                if (closed && firstPoint && !last.IsSame(first)) { join(last, *firstPoint); }
            }
            builder.Add(edge);
            if (!builder.IsDone()) {
                throw ProfileError("The sketch edges could not be joined into a wire.", {item.key});
            }
            loop.edges.push_back({builder.Edge(), item.key});
            loop.curveIndices.push_back(current);
            used[current] = true;
            if (closed) { break; }
            size_t next = curves.size();
            for (size_t index = 0; index < curves.size(); ++index) {
                if (used[index] || curves[index].isFullCircle()) { continue; }
                const bool start = near(end, curves[index].first);
                const bool finish = near(end, curves[index].last);
                if (!start && !finish) { continue; }
                if (next != curves.size()) {
                    throw ProfileError("The sketch profile branches at a joint.", {item.key, curves[next].key, curves[index].key});
                }
                next = index;
                reverse = finish && !start;
            }
            if (next == curves.size()) {
                throw ProfileError("Close the open endpoints of the sketch profile.", {curves[seed].key, item.key});
            }
            current = next;
        } while (true);
        BRepBuilderAPI_MakeFace face(plane, builder.Wire(), true);
        if (!face.IsDone()) { throw ProfileError("The sketch does not enclose a face.", {curves[seed].key}); }
        loop.region = face.Face();
        loop.wire = BRepTools::OuterWire(loop.region);
        loops.push_back(std::move(loop));
    }
    return loops;
}

bool sameSupportingCircle(const CircularDomain &left, const CircularDomain &right) {
    const double scale = std::max({1.0, left.radius, right.radius,
                                   std::abs(left.center.X()), std::abs(left.center.Y()),
                                   std::abs(right.center.X()), std::abs(right.center.Y())});
    const double roundoff = 64 * std::numeric_limits<double>::epsilon() * scale;
    return left.center.Distance(right.center) <= roundoff && std::abs(left.radius - right.radius) <= roundoff;
}

bool circularDomainsOverlap(const CircularDomain &left, const CircularDomain &right) {
    if (left.span == fullCircle || right.span == fullCircle) { return true; }
    const double roundoff = 64 * std::numeric_limits<double>::epsilon() * fullCircle;
    const double leftEnd = left.start + left.span;
    for (const double offset : {-fullCircle, 0.0, fullCircle}) {
        const double rightStart = right.start + offset;
        const double rightEnd = rightStart + right.span;
        if (std::min(leftEnd, rightEnd) - std::max(left.start, rightStart) > roundoff) { return true; }
    }
    return false;
}

bool circlesMeetOnlyAtJoinedEndpoint(const ProfileCurve &left, const ProfileCurve &right) {
    if (!left.circular || !right.circular || left.isFullCircle() || right.isFullCircle()) { return false; }
    const gp_Dir2d x(1, 0);
    const gp_Circ2d leftCircle(gp_Ax2d(left.circular->center, x), left.circular->radius);
    const gp_Circ2d rightCircle(gp_Ax2d(right.circular->center, x), right.circular->radius);
    const IntAna2d_AnaIntersection intersection(leftCircle, rightCircle);
    // A tolerance segment on adjacent arcs can describe a single tangent
    // joint. The analytic supports must have exactly one intersection.
    if (!intersection.IsDone() || intersection.NbPoints() != 1) { return false; }
    const auto &point = intersection.Point(1).Value();
    for (const auto &a : {left.first, left.last}) {
        for (const auto &b : {right.first, right.last}) {
            if (near(a, b) && near(a, point) && near(b, point)) { return true; }
        }
    }
    return false;
}

bool lineCrossesJoinedArc(const ProfileCurve &line, const ProfileCurve &arc) {
    const auto &circle = *arc.circular;
    const double length = line.first.Distance(line.last);
    const double scale = std::max({1.0, circle.radius, std::abs(circle.center.X()), std::abs(circle.center.Y()),
                                   std::abs(line.first.X()), std::abs(line.first.Y()),
                                   std::abs(line.last.X()), std::abs(line.last.Y())});
    const double roundoff = 2 * std::numeric_limits<double>::epsilon() * scale;
    const double minSeparation = std::max(tolerance, 4 * roundoff * circle.radius / length);
    for (const double endAngle : {circle.start, circle.start + circle.span}) {
        const gp_Vec2d radial(circle.radius * std::cos(endAngle), circle.radius * std::sin(endAngle));
        const auto endpoint = circle.center.Translated(radial);
        for (const bool forward : {true, false}) {
            const auto &joint = forward ? line.first : line.last;
            const auto &other = forward ? line.last : line.first;
            if (endpoint.Distance(joint) > roundoff) { continue; }
            const auto direction = gp_Vec2d(joint, other) / length;
            // The shared endpoint gives one root at zero. Factoring it out
            // preserves the second root even when OCCT merges both at a cusp.
            const double distance = -2 * radial.Dot(direction);
            if (distance <= minSeparation || distance > length) { continue; }
            const auto offset = radial + distance * direction;
            const double progress = std::fmod(std::atan2(offset.Y(), offset.X()) - circle.start + 2 * fullCircle, fullCircle);
            if (progress < circle.span) {
                const auto crossing = circle.center.Translated(offset);
                if (!near(crossing, arc.first) && !near(crossing, arc.last)) { return true; }
            }
        }
    }
    return false;
}

void checkIntersections(const std::vector<ProfileCurve> &curves, const std::vector<Loop> &loops) {
    std::set<std::pair<size_t, size_t>> adjacent;
    for (const auto &loop : loops) {
        const auto &indices = loop.curveIndices;
        for (size_t i = 0; i < indices.size(); ++i) {
            auto a = indices[i], b = indices[(i + 1) % indices.size()];
            adjacent.emplace(std::min(a, b), std::max(a, b));
        }
    }
    for (size_t a = 0; a < curves.size(); ++a) {
        for (size_t b = a + 1; b < curves.size(); ++b) {
            const auto &left = curves[a], &right = curves[b];
            const bool neighbors = adjacent.count({a, b}) != 0;
            if (left.circular && right.circular && sameSupportingCircle(*left.circular, *right.circular)) {
                // OCCT may return whole tolerance segments when co-circular
                // arcs share only an endpoint. Compare their trims directly.
                if (circularDomainsOverlap(*left.circular, *right.circular)) {
                    throw ProfileError("Sketch profile edges overlap.", {left.key, right.key});
                }
                if (!neighbors && (near(left.first, right.first) || near(left.first, right.last)
                                    || near(left.last, right.first) || near(left.last, right.last))) {
                    throw ProfileError("Sketch profile loops cross or touch.", {left.key, right.key});
                }
                continue;
            }
            if (neighbors && !left.spline && !right.spline && left.circular.has_value() != right.circular.has_value()) {
                const auto &arc = left.circular ? left : right;
                const auto &line = left.circular ? right : left;
                if (lineCrossesJoinedArc(line, arc)) {
                    throw ProfileError("Sketch profile loops cross or touch.", {left.key, right.key});
                }
            }
            Geom2dAPI_InterCurveCurve hit(left.curve, right.curve, tolerance);
            if (hit.NbSegments() > 0 && !(neighbors && circlesMeetOnlyAtJoinedEndpoint(left, right))) {
                throw ProfileError("Sketch profile edges overlap.", {left.key, right.key});
            }
            for (int i = 1; i <= hit.NbPoints(); ++i) {
                const auto p = hit.Point(i);
                const bool atLeft = near(p, left.first) || near(p, left.last);
                const bool atRight = near(p, right.first) || near(p, right.last);
                if (!atLeft || !atRight || !neighbors) {
                    throw ProfileError("Sketch profile loops cross or touch.", {left.key, right.key});
                }
            }
        }
    }
}

std::array<ShapeMap, 3> maps(const TopoDS_Shape &shape) {
    std::array<ShapeMap, 3> result;
    for (size_t index = 0; index < selectable.size(); ++index) {
        TopExp::MapShapes(shape, selectable[index], result[index]);
    }
    return result;
}

struct Contributions { Strings retained, modified, generated; };
using ContributionsByShape = std::array<std::vector<Contributions>, 3>;

ContributionsByShape emptyContributions(const std::array<ShapeMap, 3> &shapes) {
    ContributionsByShape result;
    for (size_t i = 0; i < result.size(); ++i) {
        result[i].resize(static_cast<size_t>(shapes[i].Extent() + 1));
    }
    return result;
}

// For a prism the three contribution fields stand for start, end, and lateral.
void contribute(ContributionsByShape &all, const std::array<ShapeMap, 3> &shapes,
                const TopoDS_Shape &output, const Strings &keys, Strings Contributions::*field) {
    if (output.IsNull()) { return; }
    const auto type = std::find(selectable.begin(), selectable.end(), output.ShapeType());
    if (type == selectable.end()) { return; }
    const auto slot = static_cast<size_t>(type - selectable.begin());
    const auto index = shapes[slot].FindIndex(output);
    if (index > 0) { (all[slot][index].*field).insert(keys.begin(), keys.end()); }
}

std::pair<const Strings &, const char *> provenance(const Contributions &entry, bool prism) {
    if (!entry.retained.empty()) { return {entry.retained, prism ? "start" : "retained"}; }
    if (!entry.modified.empty()) { return {entry.modified, prism ? "end" : "modified"}; }
    return {entry.generated, prism ? "lateral" : "generated"};
}

void tag(std::vector<ShapeTag> &tags, const std::array<ShapeMap, 3> &shapes, const ContributionsByShape &all, bool prism) {
    for (size_t i = 0; i < shapes.size(); ++i) {
        for (int index = 1; index <= shapes[i].Extent(); ++index) {
            const auto [keys, role] = provenance(all[i][index], prism);
            if (!keys.empty()) {
                tags.push_back({shapes[i](index), subshapeKey(prism ? "profile" : "history", role, keys),
                                static_cast<uint32_t>(index)});
            }
        }
    }
}

Bnd_Box inPlaneCoordinates(const TopoDS_Shape &shape, const TopLoc_Location &worldToPlane);

std::pair<TopoDS_Shape, TopoDS_Shape> trimSweep(BRepAlgoAPI_Splitter &splitter, const TopoDS_Shape &prism,
                                               const TopoDS_Shape &start, const gp_Pln &plane) {
    const ProfileError failure("The termination face could not cut the entire extrusion.", {}, MCG_INPUT_SUPPORT);
    gp_Trsf transform;
    transform.SetTransformation(plane.Position());
    const auto bounds = inPlaneCoordinates(prism, TopLoc_Location(transform));
    if (bounds.IsVoid() || bounds.IsOpen()) { throw failure; }
    const auto lower = bounds.CornerMin(), upper = bounds.CornerMax();
    BRepBuilderAPI_MakeFace tool(plane, lower.X() - 1, upper.X() + 1, lower.Y() - 1, upper.Y() + 1);
    if (!tool.IsDone()) { throw failure; }

    NCollection_List<TopoDS_Shape> arguments, tools;
    arguments.Append(prism);
    tools.Append(tool.Face());
    splitter.SetArguments(arguments);
    splitter.SetTools(tools);
    splitter.SetNonDestructive(true);
    splitter.SetToFillHistory(true);
    splitter.Build();
    if (!splitter.IsDone() || splitter.HasErrors()) { throw failure; }

    ShapeMap solids;
    TopExp::MapShapes(splitter.Shape(), TopAbs_SOLID, solids);
    if (solids.Extent() != 2) { throw failure; }
    ShapeMap first, second;
    TopExp::MapShapes(solids(1), TopAbs_FACE, first);
    TopExp::MapShapes(solids(2), TopAbs_FACE, second);
    const auto includesStart = [&](const ShapeMap &faces) {
        if (faces.Contains(start)) { return true; }
        const auto &images = splitter.Modified(start);
        return std::any_of(images.begin(), images.end(), [&](const auto &face) { return faces.Contains(face); });
    };
    const bool keepFirst = includesStart(first);
    if (keepFirst == includesStart(second)) { throw failure; }

    const auto &kept = keepFirst ? first : second;
    const auto &removed = keepFirst ? second : first;
    TopoDS_Shape end;
    for (int index = 1; index <= kept.Extent(); ++index) {
        if (!removed.Contains(kept(index))) { continue; }
        if (!end.IsNull()) { throw failure; }
        end = kept(index);
    }
    gp_Pln capPlane;
    if (end.IsNull() || !supportPlane(TopoDS::Face(end), capPlane)
        || !plane.Axis().Direction().IsParallel(capPlane.Axis().Direction(), 1e-8)
        || plane.Distance(capPlane.Location()) > tolerance) { throw failure; }
    return {solids(keepFirst ? 1 : 2), end};
}

template <typename Sweep>
std::unique_ptr<MCGShape> sweepBody(const std::vector<Loop> &loops, size_t index, const gp_Pln &plane,
                                    Sweep makeSweep, bool caps, bool recoverRevolveFaces = false,
                                    TopoDS_Face *section = nullptr, const gp_Pln *termination = nullptr) {
    const auto &outer = loops[index];
    BRepBuilderAPI_MakeFace builder(plane, outer.wire, true);
    std::vector<TaggedEdge> edges = outer.edges;
    for (const auto &loop : loops) {
        if (isImmediateHole(loop, outer, index)) {
            builder.Add(TopoDS::Wire(loop.wire.Reversed()));
            edges.insert(edges.end(), loop.edges.begin(), loop.edges.end());
        }
    }
    const auto profile = builder.Face();
    if (section) { *section = profile; }
    auto prism = makeSweep(profile);
    if (!prism.IsDone()) { throw std::runtime_error("OCCT could not sweep the profile."); }
    auto output = std::make_unique<MCGShape>();
    auto startFace = caps ? prism.FirstShape() : TopoDS_Shape{};
    auto endFace = caps ? prism.LastShape() : TopoDS_Shape{};
    output->solid = prism.Shape();
    std::optional<BRepAlgoAPI_Splitter> splitter;
    ShapeMap endEdges, endVertices;
    if (termination) {
        const auto [solid, cap] = trimSweep(splitter.emplace(), output->solid, startFace, *termination);
        output->solid = solid;
        endFace = cap;
        TopExp::MapShapes(endFace, TopAbs_EDGE, endEdges);
        TopExp::MapShapes(endFace, TopAbs_VERTEX, endVertices);
    }
    const auto shapes = maps(output->solid);
    auto all = emptyContributions(shapes);
    const auto sweepImages = [&](const TopoDS_Shape &source, const auto &visit) {
        if (source.IsNull()) { return; }
        if (!splitter) {
            visit(source);
            return;
        }
        const auto type = std::find(selectable.begin(), selectable.end(), source.ShapeType());
        if (type == selectable.end()) { return; }
        const auto &topology = shapes[static_cast<size_t>(type - selectable.begin())];
        if (topology.Contains(source)) { visit(source); }
        for (const auto &image : splitter->Modified(source)) {
            if (topology.Contains(image)) { visit(image); }
        }
    };
    const auto startContribution = [&](ContributionsByShape &names, const TopoDS_Shape &source, const Strings &keys) {
        sweepImages(source, [&](const auto &image) { contribute(names, shapes, image, keys, &Contributions::retained); });
    };
    const auto sweepContribution = [&](ContributionsByShape &names, const TopoDS_Shape &source, const Strings &keys,
                                        TopAbs_ShapeEnum capChild, const ShapeMap &endChildren) {
        sweepImages(source, [&](const auto &image) {
            contribute(names, shapes, image, keys, &Contributions::generated);
            if (!splitter) { return; }
            // A terminating edge or vertex inherits the sketch entity whose
            // swept face or segment actually occurs on the new cap boundary.
            for (TopExp_Explorer child(image, capChild); child.More(); child.Next()) {
                if (endChildren.Contains(child.Current())) {
                    contribute(names, shapes, child.Current(), keys, &Contributions::modified);
                }
            }
        });
    };
    Strings faceKeys, outerKeys;
    for (const auto &item : outer.edges) { outerKeys.insert(item.key); }
    output->bodyKey = "profile/" + digest(joined(outerKeys, false));
    std::vector<TaggedVertex> vertices;
    for (const auto &item : edges) {
        faceKeys.insert(item.key);
        const Strings source{item.key};
        if (caps) { startContribution(all, prism.FirstShape(item.edge), source); }
        if (caps && !splitter) { contribute(all, shapes, prism.LastShape(item.edge), source, &Contributions::modified); }
        const auto &generated = prism.Generated(item.edge);
        for (const auto &result : generated) {
            sweepContribution(all, result, source, TopAbs_EDGE, endEdges);
        }
        if constexpr (std::is_same_v<decltype(prism), BRepPrimAPI_MakeRevol>) {
            if (recoverRevolveFaces && generated.IsEmpty()) {
                // MakeRevol omits some full-turn planar faces from Generated.
                // Read the mutable operation's underlying sweep and keep only
                // an exact topological match in the published result.
                auto &sweep = const_cast<BRepSweep_Revol &>(prism.Revol());
                const auto sweptFace = sweep.Shape(item.edge);
                if (!sweptFace.IsNull() && sweptFace.ShapeType() == TopAbs_FACE) {
                    contribute(all, shapes, sweptFace, source, &Contributions::generated);
                }
            }
        }
        TopoDS_Vertex start, end;
        // The curve's parameter order defines the original sketch roles, even
        // when the wire builder reverses this edge to join the surrounding loop.
        TopExp::Vertices(item.edge, start, end, false);
        const auto rememberEndpoint = [&](const TopoDS_Vertex &vertex, const char *role) {
            if (vertex.IsNull()) { return; }
            auto found = std::find_if(vertices.begin(), vertices.end(), [&](const auto &v) { return v.vertex.IsSame(vertex); });
            const auto endpoint = item.key + role;
            if (found == vertices.end()) { vertices.push_back({vertex, source, {endpoint}}); }
            else {
                found->entities.insert(item.key);
                found->endpoints.insert(endpoint);
            }
        };
        rememberEndpoint(start, "/start");
        rememberEndpoint(end, "/end");
    }
    const auto prismStart = startFace;
    sweepImages(prismStart, [&](const auto &image) {
        startFace = image;
        contribute(all, shapes, image, faceKeys, &Contributions::retained);
    });
    contribute(all, shapes, endFace, faceKeys, &Contributions::modified);
    const auto nameVertices = [&](ContributionsByShape &names, Strings TaggedVertex::*sources) {
        for (const auto &source : vertices) {
            const auto &keys = source.*sources;
            if (caps) { startContribution(names, prism.FirstShape(source.vertex), keys); }
            if (caps && !splitter) { contribute(names, shapes, prism.LastShape(source.vertex), keys, &Contributions::modified); }
            for (const auto &result : prism.Generated(source.vertex)) {
                sweepContribution(names, result, keys, TopAbs_VERTEX, endVertices);
            }
        }
    };
    nameVertices(all, &TaggedVertex::entities);
    tag(output->tags, shapes, all, true);

    std::map<std::pair<TopAbs_ShapeEnum, std::string>, std::vector<size_t>> groups;
    for (size_t i = 0; i < output->tags.size(); ++i) {
        const auto &item = output->tags[i];
        if (item.shape.ShapeType() != TopAbs_FACE) { groups[{item.shape.ShapeType(), item.key}].push_back(i); }
    }
    if (std::any_of(groups.begin(), groups.end(), [](const auto &group) { return group.second.size() > 1; })) {
        auto endpointNames = emptyContributions(shapes);
        nameVertices(endpointNames, &TaggedVertex::endpoints);
        for (const auto &[identity, items] : groups) {
            if (items.size() < 2) { continue; }
            const auto slot = identity.first == TopAbs_EDGE ? MCG_EDGE : MCG_VERTEX;
            std::vector<std::string> replacements;
            Strings unique;
            for (const auto index : items) {
                const auto [keys, role] = provenance(endpointNames[slot][output->tags[index].ordinal], true);
                if (keys.empty()) { break; }
                auto name = subshapeKey("profile-joint", role, keys);
                if (!unique.insert(name).second) { break; }
                replacements.push_back(std::move(name));
            }
            // Keep the old naming stream for replay of later features. Publish
            // the new names only when every candidate has distinct ancestry.
            if (replacements.size() != items.size()) { continue; }
            if (output->stableTags.empty()) { output->stableTags = output->tags; }
            for (size_t i = 0; i < items.size(); ++i) {
                output->stableTags[items[i]].key = std::move(replacements[i]);
            }
        }
    }
    if (caps) {
        const auto capTag = [&](const TopoDS_Shape &cap, const char *role) -> size_t {
            if (cap.IsNull() || cap.ShapeType() != TopAbs_FACE) { return 0; }
            const auto key = subshapeKey("profile", role, faceKeys);
            const auto found = std::find_if(output->tags.begin(), output->tags.end(), [&](const ShapeTag &tag) {
                return tag.shape.IsSame(cap) && tag.key == key;
            });
            return found == output->tags.end() ? 0 : static_cast<size_t>(found - output->tags.begin()) + 1;
        };
        const auto start = capTag(startFace, "start");
        const auto end = capTag(endFace, "end");
        if (start && end && start != end) { output->sweepCapTags = {start, end}; }
    }
    return output;
}

const TopoDS_Shape *resolve(const MCGShape *shape, TopAbs_ShapeEnum type, const char *key);

void tagFinishHistory(MCGShape &output, std::vector<ShapeTag> &tags, const MCGShape &target,
                      const std::vector<ShapeTag> &inputTags, const std::array<ShapeMap, 3> &shapes,
                      const ContributionsByShape &all) {
    const auto &faces = shapes[MCG_FACE], &edges = shapes[MCG_EDGE];
    std::vector<const ShapeTag *> faceTags(static_cast<size_t>(faces.Extent()) + 1, nullptr);
    std::map<std::string, size_t> faceCounts;
    Strings directEdgeKeys;
    for (const auto &tag : tags) {
        if (tag.shape.ShapeType() == TopAbs_FACE) {
            faceTags[tag.ordinal] = &tag;
            ++faceCounts[tag.key];
        } else if (tag.shape.ShapeType() == TopAbs_EDGE) {
            directEdgeKeys.insert(tag.key);
        }
    }
    const auto uniqueLineage = [&](const TopoDS_Shape &face) -> const Contributions * {
        const int ordinal = faces.FindIndex(face);
        const auto *tag = faceTags[ordinal];
        return tag && faceCounts.at(tag->key) == 1 ? &all[MCG_FACE][ordinal] : nullptr;
    };
    const auto isGenerated = [](const Contributions &entry) {
        return entry.retained.empty() && entry.modified.empty();
    };

    // Generated blends depend on the exact source edge, even when that edge is
    // still valid under a previous retained/modified name for the same shape.
    std::map<std::string, Strings> sourceAliases;
    std::map<std::string, size_t> faceDescendants;
    if (!target.referenceAliases.empty()) {
        NCollection_DataMap<TopoDS_Shape, Strings, TopTools_ShapeMapHasher> byShape;
        for (const auto &alias : target.referenceAliases) {
            if (!resolve(&target, alias.shape.ShapeType(), alias.key.c_str())) { continue; }
            if (auto *names = byShape.ChangeSeek(alias.shape)) { names->insert(alias.key); }
            else { byShape.Bind(alias.shape, {alias.key}); }
        }
        std::map<std::string, size_t> inputCounts;
        for (const auto &tag : inputTags) { ++inputCounts[tag.key]; }
        for (const auto &tag : inputTags) {
            if (const auto *aliases = byShape.Seek(tag.shape); aliases && inputCounts[tag.key] == 1) {
                sourceAliases.emplace(tag.key, *aliases);
            }
        }
        for (const auto &entry : all[MCG_FACE]) {
            auto sources = entry.retained;
            sources.insert(entry.modified.begin(), entry.modified.end());
            sources.insert(entry.generated.begin(), entry.generated.end());
            for (const auto &key : sources) { ++faceDescendants[key]; }
        }
    }

    std::set<std::tuple<TopAbs_ShapeEnum, uint32_t, std::string>> published;
    if (!sourceAliases.empty()) {
        for (const auto &alias : output.referenceAliases) { published.emplace(alias.shape.ShapeType(), alias.ordinal, alias.key); }
    }
    const auto publishAlias = [&](const TopoDS_Shape &shape, int index, std::string key) {
        const auto ordinal = static_cast<uint32_t>(index);
        if (published.emplace(shape.ShapeType(), ordinal, key).second) {
            output.referenceAliases.push_back({shape, std::move(key), ordinal});
        }
    };
    const auto uniqueSource = [&](const Contributions &entry) -> const std::string * {
        const auto &keys = provenance(entry, false).first;
        if (keys.size() != 1) { return nullptr; }
        const auto count = faceDescendants.find(*keys.begin());
        if (count == faceDescendants.end() || count->second != 1) { return nullptr; }
        if ((!entry.retained.empty() && entry.retained != keys)
            || (!entry.modified.empty() && entry.modified != keys)
            || (!entry.generated.empty() && entry.generated != keys)) { return nullptr; }
        return &*keys.begin();
    };
    for (int index = 1; index <= faces.Extent(); ++index) {
        const auto &entry = all[MCG_FACE][index];
        if (!isGenerated(entry)) { continue; }
        if (const auto *key = uniqueSource(entry)) {
            if (const auto aliases = sourceAliases.find(*key); aliases != sourceAliases.end()) {
                for (const auto &alias : aliases->second) {
                    if (alias != *key) { publishAlias(faces(index), index, subshapeKey("history", "generated", {alias})); }
                }
            }
        }
    }

    NCollection_IndexedDataMap<TopoDS_Shape, NCollection_List<TopoDS_Shape>, TopTools_ShapeMapHasher> neighbors;
    TopExp::MapShapesAndUniqueAncestors(output.solid, TopAbs_EDGE, TopAbs_FACE, neighbors);
    std::vector<ShapeTag> additions;
    for (int ordinal = 1; ordinal <= edges.Extent(); ++ordinal) {
        if (!provenance(all[MCG_EDGE][ordinal], false).first.empty()) { continue; }
        const auto &edge = edges(ordinal);
        const auto *incident = neighbors.Seek(edge);
        if (!incident || incident->Size() != 2) { continue; }
        const auto *a = uniqueLineage(incident->First());
        const auto *b = uniqueLineage(incident->Last());
        if (!a || !b || isGenerated(*a) == isGenerated(*b)) { continue; }

        // OCCT reports a new finish face but may omit its boundary edges from
        // history. Inherit the exact incident faces' input ancestry for an edge
        // between a generated finish and a retained or modified stock face.
        Strings sources = provenance(*a, false).first;
        const auto &other = provenance(*b, false).first;
        sources.insert(other.begin(), other.end());
        auto key = subshapeKey("history", "generated", sources);
        if (!directEdgeKeys.count(key)) {
            const auto *first = uniqueSource(*a), *second = uniqueSource(*b);
            if (first && second && *first != *second) {
                Strings firstNames{*first}, secondNames{*second};
                if (const auto aliases = sourceAliases.find(*first); aliases != sourceAliases.end()) {
                    firstNames.insert(aliases->second.begin(), aliases->second.end());
                }
                if (const auto aliases = sourceAliases.find(*second); aliases != sourceAliases.end()) {
                    secondNames.insert(aliases->second.begin(), aliases->second.end());
                }
                for (const auto &left : firstNames) {
                    for (const auto &right : secondNames) {
                        if (left == right || (left == *first && right == *second)) { continue; }
                        publishAlias(edge, ordinal, subshapeKey("history", "generated", {left, right}));
                    }
                }
            }
            additions.push_back({edge, std::move(key), static_cast<uint32_t>(ordinal)});
        }
    }
    // Do not choose between several edges with the same inferred ancestry.
    tags.insert(tags.end(), std::make_move_iterator(additions.begin()), std::make_move_iterator(additions.end()));
}

const TopoDS_Shape *resolve(const MCGShape *shape, TopAbs_ShapeEnum type, const char *key) {
    if (!shape || !key) { return nullptr; }
    const TopoDS_Shape *match = nullptr;
    for (const auto *tags : {&shape->stableTags, &shape->tags, &shape->referenceAliases}) {
        for (const auto &item : *tags) {
            if (item.shape.ShapeType() == type && item.key == key) {
                if (match && !match->IsSame(item.shape)) { return nullptr; }
                match = &item.shape;
            }
        }
    }
    if (type == TopAbs_FACE) {
        for (const auto &lineage : shape->faceLineage) {
            if (!lineage.published || lineage.tag.key != key) { continue; }
            if (match && !match->IsSame(lineage.tag.shape)) { return nullptr; }
            match = &lineage.tag.shape;
        }
    }
    if (!match) {
        for (const auto &alias : shape->rigidReferenceAliases) {
            if (alias.shape.ShapeType() == type && alias.key == key) { return &alias.shape; }
        }
    }
    return match;
}

const std::vector<ShapeTag> &preferredTags(const MCGShape &shape) {
    return shape.stableTags.empty() ? shape.tags : shape.stableTags;
}

TopoDS_Shape inspectionSubshape(const MCGShape *shape, TopAbs_ShapeEnum type, const char *key,
                                uint32_t meshOrdinal) {
    if (!shape) { return {}; }
    if (key && *key) {
        if (const auto *subshape = resolve(shape, type, key)) { return *subshape; }
    } else if (meshOrdinal > 0) {
        ShapeMap shapes;
        TopExp::MapShapes(shape->solid, type, shapes);
        if (meshOrdinal <= static_cast<uint32_t>(shapes.Extent())) {
            return shapes(static_cast<int>(meshOrdinal));
        }
    }
    return {};
}

std::map<std::string, const ShapeTag *> unambiguousAliases(const MCGShape &input, TopAbs_ShapeEnum type) {
    std::map<std::string, const ShapeTag *> owners;
    for (const auto &alias : input.referenceAliases) {
        if (alias.shape.ShapeType() == type) { owners.emplace(alias.key, &alias); }
    }
    if (owners.empty()) { return owners; }
    for (const auto *tags : {&input.tags, &input.stableTags, &input.referenceAliases}) {
        for (const auto &record : *tags) {
            if (record.shape.ShapeType() != type) { continue; }
            const auto owner = owners.find(record.key);
            if (owner != owners.end() && owner->second && !owner->second->shape.IsSame(record.shape)) {
                owner->second = nullptr;
            }
        }
    }
    return owners;
}

template <typename Operation>
void tagCutRims(MCGShape &output, Operation &operation, const std::array<ShapeMap, 3> &shapes,
                const std::vector<const MCGShape *> &inputs) {
    const auto &faces = shapes[MCG_FACE], &edges = shapes[MCG_EDGE];
    std::vector<std::array<Strings, 2>> sources(static_cast<size_t>(faces.Extent()) + 1);
    NCollection_DataMap<TopoDS_Shape, Strings, TopTools_ShapeMapHasher> aliasesByFace;
    for (const auto &[key, owner] : unambiguousAliases(*inputs.front(), TopAbs_FACE)) {
        if (!owner) { continue; }
        if (auto *names = aliasesByFace.ChangeSeek(owner->shape)) { names->insert(key); }
        else { aliasesByFace.Bind(owner->shape, {key}); }
    }
    std::map<std::string, const Strings *> stockAliases;
    for (size_t i = 0; i < inputs.size(); ++i) {
        const auto &input = *inputs[i];
        const bool cutter = i != 0;
        for (const auto &record : preferredTags(input)) {
            if (record.shape.ShapeType() != TopAbs_FACE || (cutter && !std::binary_search(
                    input.cutSideFaces.begin(), input.cutSideFaces.end(), record.ordinal))) { continue; }
            if (!resolve(&input, TopAbs_FACE, record.key.c_str())) { continue; }
            if (!cutter) {
                if (const auto *aliases = aliasesByFace.Seek(record.shape)) { stockAliases.emplace(record.key, aliases); }
            }
            const auto remember = [&](const TopoDS_Shape &face) {
                const int ordinal = faces.FindIndex(face);
                if (ordinal > 0) { sources[ordinal][cutter ? 1 : 0].insert(record.key); }
            };
            remember(record.shape);
            for (const auto &face : operation.Modified(record.shape)) { remember(face); }
        }
    }

    NCollection_IndexedDataMap<TopoDS_Shape, NCollection_List<TopoDS_Shape>, TopTools_ShapeMapHasher> neighbors;
    TopExp::MapShapesAndUniqueAncestors(output.solid, TopAbs_EDGE, TopAbs_FACE, neighbors);
    std::map<uint32_t, std::string> rimKeys;
    std::map<std::string, size_t> rimCounts;
    for (int ordinal = 1; ordinal <= edges.Extent(); ++ordinal) {
        const auto &edge = TopoDS::Edge(edges(ordinal));
        const auto *incident = neighbors.Seek(edge);
        if (!incident || incident->Size() != 2 || BRepAdaptor_Curve(edge).GetType() != GeomAbs_Circle) { continue; }
        const auto &a = sources[faces.FindIndex(incident->First())];
        const auto &b = sources[faces.FindIndex(incident->Last())];
        const bool stockFirst = a[0].size() == 1 && a[1].empty() && b[0].empty() && b[1].size() == 1;
        const bool stockLast = b[0].size() == 1 && b[1].empty() && a[0].empty() && a[1].size() == 1;
        if (!stockFirst && !stockLast) { continue; }
        const auto &stock = *(stockFirst ? a[0] : b[0]).begin();
        const auto &wall = *(stockFirst ? b[1] : a[1]).begin();
        auto key = subshapeKey("history", "cut-rim", {stock, wall});
        const auto edgeOrdinal = static_cast<uint32_t>(ordinal);
        ++rimCounts[key];
        rimKeys.emplace(edgeOrdinal, std::move(key));
        // Preserve rim names that used an older name of this exact stock
        // face. Attach each name to every candidate so a split stays ambiguous.
        if (const auto names = stockAliases.find(stock); names != stockAliases.end()) {
            for (const auto &alias : *names->second) {
                if (alias == stock || alias == wall) { continue; }
                output.referenceAliases.push_back({edge, subshapeKey("history", "cut-rim", {alias, wall}), edgeOrdinal});
            }
        }
    }
    // A round cut can open onto the side of the stock. A single remaining arc
    // has the same ancestry as the closed rim. If several arcs share the key,
    // keep their published names and leave the old rim key ambiguous.
    for (auto rim = rimKeys.begin(); rim != rimKeys.end();) {
        const auto &edge = edges(static_cast<int>(rim->first));
        if (rimCounts.at(rim->second) > 1) {
            output.referenceAliases.push_back({edge, rim->second, rim->first});
            rim = rimKeys.erase(rim);
        } else {
            ++rim;
        }
    }
    // Preserve legacy names from both streams when adding the stable rim.
    std::map<uint32_t, const std::string *> rawNames;
    for (const auto &item : output.tags) {
        if (item.shape.ShapeType() == TopAbs_EDGE && rimKeys.count(item.ordinal)) {
            rawNames.emplace(item.ordinal, &item.key);
        }
    }
    auto &tags = output.stableTags;
    tags.erase(std::remove_if(tags.begin(), tags.end(), [&](const ShapeTag &item) {
        if (item.shape.ShapeType() != TopAbs_EDGE || !rimKeys.count(item.ordinal)) { return false; }
        const auto raw = rawNames.find(item.ordinal);
        if (item.key != rimKeys.at(item.ordinal)
            && (!BRep_Tool::IsClosed(item.shape) || raw == rawNames.end() || *raw->second != item.key)) {
            output.referenceAliases.push_back(item);
        }
        return true;
    }), tags.end());
    for (auto &[ordinal, key] : rimKeys) { tags.push_back({edges(static_cast<int>(ordinal)), std::move(key), ordinal}); }
}

void aliasDirectSubshapes(MCGShape &output, TopAbs_ShapeEnum type, const ShapeMap &shapes,
                          const std::vector<Contributions> &history, const std::vector<const MCGShape *> &inputs,
                          bool stable, bool alsoAliasBooleanRole, bool alsoAliasFinishEdgeRole,
                          bool trackFaceLineage) {
    struct Source {
        const ShapeTag *tag;
        size_t input;
        size_t descendants = 0;
    };
    const auto isType = [type](const ShapeTag &tag) { return tag.shape.ShapeType() == type; };
    const auto hasAliases = [&](const MCGShape &input) {
        return std::any_of(input.referenceAliases.begin(), input.referenceAliases.end(), isType);
    };
    if (!alsoAliasBooleanRole && !alsoAliasFinishEdgeRole && !hasAliases(*inputs.front()) && !trackFaceLineage) {
        return;
    }

    std::map<std::string, Source> sources;
    for (size_t index = 0; index < inputs.size(); ++index) {
        const auto &input = *inputs[index];
        for (const auto &record : stable ? preferredTags(input) : input.tags) {
            if (!isType(record)) { continue; }
            const auto [entry, inserted] = sources.try_emplace(record.key, Source{&record, index});
            // Coincident geometry or a shared import payload can carry the same
            // key on multiple inputs. Such a key alone cannot identify a source.
            if (!inserted) { entry->second.tag = nullptr; }
        }
    }
    for (int index = 1; index <= shapes.Extent(); ++index) {
        const auto &entry = history[index];
        for (const auto &key : entry.retained) {
            if (const auto source = sources.find(key); source != sources.end()) { ++source->second.descendants; }
        }
        for (const auto &key : entry.modified) {
            if (entry.retained.count(key)) { continue; }
            if (const auto source = sources.find(key); source != sources.end()) { ++source->second.descendants; }
        }
    }

    using AliasesByShape = NCollection_DataMap<TopoDS_Shape, Strings, TopTools_ShapeMapHasher>;
    using LineageByShape = NCollection_DataMap<TopoDS_Shape, const MCGShape::FaceLineage *, TopTools_ShapeMapHasher>;
    std::vector<LineageByShape> priorLineage(trackFaceLineage ? inputs.size() : 0);
    Strings ambiguousSources;
    std::map<std::string, std::optional<MCGShape::FaceLineage>> continuity;
    for (size_t i = 0; i < priorLineage.size(); ++i) {
        const auto &input = *inputs[i];
        for (const auto &record : input.faceLineage) { priorLineage[i].Bind(record.tag.shape, &record); }
        for (const auto *tags : {&input.tags, &input.stableTags, &input.referenceAliases}) {
            for (const auto &record : *tags) {
                if (!isType(record)) { continue; }
                const auto source = sources.find(record.key);
                if (source != sources.end() && source->second.input == i && source->second.tag
                    && !source->second.tag->shape.IsSame(record.shape)) { ambiguousSources.insert(record.key); }
            }
        }
    }
    const auto aliasesFor = [&](const MCGShape &input) {
        AliasesByShape priorAliases;
        for (const auto &[key, owner] : unambiguousAliases(input, type)) {
            if (!owner) { continue; }
            if (auto *names = priorAliases.ChangeSeek(owner->shape)) { names->insert(key); }
            else { priorAliases.Bind(owner->shape, {key}); }
        }
        return priorAliases;
    };
    // A uniquely derived pocket floor can come from the consumed tool. Keep its
    // alternate names tied to that input as well as those of the target stock.
    std::vector<std::optional<AliasesByShape>> priorAliases(type == TopAbs_FACE ? inputs.size() : 1);
    for (size_t index = 0; index < priorAliases.size(); ++index) {
        if (hasAliases(*inputs[index])) { priorAliases[index].emplace(aliasesFor(*inputs[index])); }
    }
    std::set<std::pair<int, std::string>> published;
    for (const auto &alias : output.referenceAliases) {
        if (isType(alias)) { published.emplace(alias.ordinal, alias.key); }
    }
    const auto publish = [&](int index, std::string key) {
        if (published.emplace(index, key).second) {
            output.referenceAliases.push_back({shapes(index), std::move(key), static_cast<uint32_t>(index)});
        }
    };
    for (int index = 1; index <= shapes.Extent(); ++index) {
        const auto &entry = history[index];
        auto direct = entry.retained;
        direct.insert(entry.modified.begin(), entry.modified.end());
        if (direct.size() != 1) { continue; }
        const auto source = sources.find(*direct.begin());
        if (source == sources.end() || !source->second.tag || source->second.descendants != 1) { continue; }

        const bool retained = !entry.retained.empty();
        const auto input = source->second.input;
        if (trackFaceLineage && entry.generated.empty() && !ambiguousSources.count(*direct.begin())) {
            const auto &original = *source->second.tag;
            const auto *previous = priorLineage[input].Seek(original.shape);
            if (previous || alsoAliasBooleanRole) {
                const auto key = previous ? (*previous)->tag.key : subshapeKey("history", "direct", direct);
                const bool published = previous && ((*previous)->published || alsoAliasBooleanRole);
                auto [record, inserted] = continuity.try_emplace(key,
                    MCGShape::FaceLineage{{shapes(index), key, static_cast<uint32_t>(index)}, published});
                // The same ancestry may occur on more than one input body.
                // If both survive, neither result establishes a unique lineage.
                if (!inserted) { record->second.reset(); }
            }
        }
        if ((alsoAliasBooleanRole && (input == 0 || type == TopAbs_FACE))
            || (alsoAliasFinishEdgeRole && entry.generated.empty())) {
            // A stock edge or face can be trimmed in one evaluation and left
            // intact in another. Preserve both names for a unique descendant.
            publish(index, subshapeKey("history", retained ? "modified" : "retained", direct));
        }
        if (input >= priorAliases.size() || !priorAliases[input]) { continue; }
        if (const auto *aliases = priorAliases[input]->Seek(source->second.tag->shape)) {
            // Use the exact role from this operation for inherited names.
            // They remain lookup-only and do not become extra ancestry.
            for (const auto &alias : *aliases) {
                publish(index, subshapeKey("history", retained ? "retained" : "modified", {alias}));
            }
        }
    }
    for (auto &[key, record] : continuity) {
        if (record) { output.faceLineage.push_back(std::move(*record)); }
    }
}

template <typename Operation>
void mapHistory(MCGShape &output, Operation &operation, const std::vector<const MCGShape *> &inputs) {
    const auto shapes = maps(output.solid);
    constexpr bool isBoolean = std::is_same_v<Operation, BRepAlgoAPI_Cut>
        || std::is_same_v<Operation, BRepAlgoAPI_Fuse> || std::is_same_v<Operation, BRepAlgoAPI_Common>
        || std::is_same_v<Operation, BRepAlgoAPI_Splitter> || std::is_same_v<Operation, BOPAlgo_CellsBuilder>;
    constexpr bool isFinish = std::is_same_v<Operation, BRepFilletAPI_MakeChamfer>
        || std::is_same_v<Operation, BRepFilletAPI_MakeFillet>;
    const bool cutter = std::is_same_v<Operation, BRepAlgoAPI_Cut> && std::any_of(inputs.begin() + 1, inputs.end(),
        [](const MCGShape *input) { return !input->cutSideFaces.empty(); });
    const bool hasStable = cutter || std::any_of(inputs.begin(), inputs.end(),
        [](const MCGShape *input) { return !input->stableTags.empty(); });
    const bool trackFaceLineage = isBoolean || !inputs.front()->faceLineage.empty();
    const auto propagate = [&](std::vector<ShapeTag> &tags, bool stable) {
        auto all = emptyContributions(shapes);
        for (const auto *input : inputs) {
            for (const auto &record : stable ? preferredTags(*input) : input->tags) {
                const Strings keys{record.key};
                contribute(all, shapes, record.shape, keys, &Contributions::retained);
                for (const auto &shape : operation.Modified(record.shape)) {
                    contribute(all, shapes, shape, keys, &Contributions::modified);
                }
                for (const auto &shape : operation.Generated(record.shape)) {
                    contribute(all, shapes, shape, keys, &Contributions::generated);
                }
            }
        }
        tag(tags, shapes, all, false);
        for (const auto slot : {MCG_FACE, MCG_EDGE}) {
            aliasDirectSubshapes(output, selectable[slot], shapes[slot], all[slot], inputs, stable, isBoolean,
                                  slot == MCG_EDGE && isFinish,
                                  slot == MCG_FACE && trackFaceLineage && stable == hasStable);
        }
        if constexpr (isFinish) {
            const auto &target = *inputs.front();
            tagFinishHistory(output, tags, target, stable ? preferredTags(target) : target.tags, shapes, all);
        }
    };
    propagate(output.tags, false);
    if (hasStable) {
        propagate(output.stableTags, true);
        if (cutter) { tagCutRims(output, operation, shapes, inputs); }
    }
}

MCGStatus oneValidSolid(const TopoDS_Shape &shape, MCGProperties &result, double coordinateLimit = 100000) {
    const auto check = properties(shape, result, coordinateLimit, MCG_EMPTY_RESULT);
    if (check.code != MCG_OK) { return check; }
    return result.solidCount == 1 ? status()
        : status(MCG_MULTIPLE_RESULTS, "The operation would leave multiple bodies. It must leave one solid.");
}

// Unwrap a one-solid result before reusing it as a target for another operation.
TopoDS_Shape soleSolid(const TopoDS_Shape &shape) {
    ShapeMap solids;
    TopExp::MapShapes(shape, TopAbs_SOLID, solids);
    return solids(1);
}
}

void maccad::tagImportedShape(MCGShape &shape, const uint8_t *data, size_t count) {
    const auto payload = digest(data, count);
    const auto topology = maps(shape.solid);
    const std::array<const char *, 3> names{"face", "edge", "vertex"};
    for (size_t slot = 0; slot < topology.size(); ++slot) {
        for (int index = 1; index <= topology[slot].Extent(); ++index) {
            const auto tuple = "[\"import\",\"" + payload + "\",\"" + names[slot] + "\"," + std::to_string(index - 1) + "]";
            shape.tags.push_back({topology[slot](index), "shape/" + digest(tuple), static_cast<uint32_t>(index)});
        }
    }
}

namespace {
struct RevolvedSection {
    TopoDS_Shape face;
    Bnd_Box bounds;
    bool belowAxis;
};

MCGStatus checkRevolvedOverlap(const RevolvedSection &first, const RevolvedSection &reflected) {
    if (first.belowAxis == reflected.belowAxis || first.bounds.IsOut(reflected.bounds)) { return status(); }
    BRepAlgoAPI_Common common;
    NCollection_List<TopoDS_Shape> arguments, tools;
    // The original sections may share topology with published sweep caps.
    arguments.Append(BRepBuilderAPI_Copy(first.face, false, false).Shape());
    tools.Append(BRepBuilderAPI_Copy(reflected.face, false, false).Shape());
    common.SetArguments(arguments);
    common.SetTools(tools);
    common.SetNonDestructive(true);
    common.SetRunParallel(false);
    common.Build();
    if (!common.IsDone() || common.HasErrors()) {
        return status(MCG_KERNEL_ERROR, "OCCT could not check the revolved bodies for overlap.", MCG_INPUT_PROFILE);
    }
    ShapeMap sharedFaces;
    TopExp::MapShapes(common.Shape(), TopAbs_FACE, sharedFaces);
    for (int index = 1; index <= sharedFaces.Extent(); ++index) {
        GProp_GProps area;
        BRepGProp::SurfaceProperties(sharedFaces(index), area);
        if (!std::isfinite(area.Mass())) {
            return status(MCG_KERNEL_ERROR, "OCCT could not measure the overlap between revolved bodies.", MCG_INPUT_PROFILE);
        }
        // Opposite sections sweep overlapping angles only above a half turn.
        // Any positive section area then produces a positive shared volume.
        if (area.Mass() > 0) {
            return status(MCG_UNSUPPORTED_TOPOLOGY, "The revolved profiles overlap. Reduce the angle or edit the sketch.",
                          MCG_INPUT_PROFILE);
        }
    }
    return status();
}

enum class SweepProfileTracking { None, RoundSection, Cut };

template <typename SweepForPlane, typename CheckLoop>
MCGStatus sweepProfile(const MCGCurve *curves, size_t count, MCGFrame frame, double start,
                       SweepForPlane sweepForPlane, CheckLoop checkLoop, bool caps, MCGSolids **out,
                       double coordinateLimit = 100000, bool recoverRevolveFaces = false,
                       const std::optional<gp_Ax2d> &overlapAxis = std::nullopt,
                       SweepProfileTracking tracking = SweepProfileTracking::None,
                       const gp_Pln *termination = nullptr) {
    return guarded([&] {
        try {
            const gp_Vec x(frame.x.x, frame.x.y, frame.x.z), y(frame.y.x, frame.y.y, frame.y.z);
            const gp_Dir normal(x.Crossed(y));
            const auto origin = gp_Pnt(frame.origin.x, frame.origin.y, frame.origin.z).Translated(gp_Vec(normal) * start);
            const gp_Pln plane(gp_Ax3(origin, normal, gp_Dir(x)));
            const auto makeSweep = sweepForPlane(plane);
            std::optional<TopLoc_Location> reflection;
            if (overlapAxis) {
                const auto &location = overlapAxis->Location();
                const auto &direction = overlapAxis->Direction();
                const gp_Vec u(plane.XAxis().Direction()), v(plane.YAxis().Direction());
                gp_Trsf mirror;
                mirror.SetMirror(gp_Ax1(origin.Translated(u * location.X() + v * location.Y()),
                                        gp_Dir(u * direction.X() + v * direction.Y())));
                reflection = TopLoc_Location(mirror);
            }
            std::vector<ProfileCurve> analytic;
            analytic.reserve(count);
            for (size_t i = 0; i < count; ++i) { analytic.push_back(profileCurve(curves[i])); }
            auto loops = connect(analytic, plane);
            checkIntersections(analytic, loops);
            for (size_t i = 0; i < loops.size(); ++i) {
                for (size_t j = 0; j < loops.size(); ++j) {
                    if (i == j) { continue; }
                    BRepClass_FaceClassifier classifier(loops[j].region, loops[i].testPoint, tolerance);
                    if (classifier.State() == TopAbs_IN) { loops[i].containers.push_back(j); }
                    if (classifier.State() == TopAbs_ON) { throw ProfileError("Sketch profile loops touch."); }
                }
            }
            auto result = std::make_unique<MCGSolids>();
            std::vector<RevolvedSection> completedSections;
            for (size_t i = 0; i < loops.size(); ++i) {
                if (loops[i].containers.size() % 2 != 0) { continue; }
                const bool belowAxis = checkLoop(loops[i]);
                TopoDS_Face section;
                auto body = sweepBody(loops, i, plane, makeSweep, caps, recoverRevolveFaces,
                                      reflection ? &section : nullptr, termination);
                MCGProperties measured{};
                const auto check = oneValidSolid(body->solid, measured, coordinateLimit);
                if (check.code != MCG_OK) { return check; }
                if (tracking != SweepProfileTracking::None) {
                    if (const auto center = concentricCenter(loops, i, analytic)) {
                        body->roundExtrusion = MCGShape::RoundExtrusion{*center, frame};
                    }
                }
                if (tracking == SweepProfileTracking::Cut) {
                    for (const auto &item : body->tags) {
                        if (item.shape.ShapeType() == TopAbs_FACE
                            && BRepAdaptor_Surface(TopoDS::Face(item.shape)).GetType() == GeomAbs_Cylinder) {
                            body->cutSideFaces.push_back(item.ordinal);
                        }
                    }
                }
                if (reflection) {
                    RevolvedSection reflected{section.Moved(*reflection), {}, belowAxis};
                    BRepBndLib::Add(reflected.face, reflected.bounds, false);
                    for (const auto &prior : completedSections) {
                        const auto overlap = checkRevolvedOverlap(prior, reflected);
                        if (overlap.code != MCG_OK) { return overlap; }
                    }
                    RevolvedSection original{section, {}, belowAxis};
                    BRepBndLib::Add(original.face, original.bounds, false);
                    completedSections.push_back(std::move(original));
                }
                result->shapes.push_back(std::move(body));
            }
            if (result->shapes.empty()) { return status(MCG_EMPTY_RESULT, "The profile did not create any solids.", MCG_INPUT_PROFILE); }
            *out = result.release();
            return status();
        } catch (const ProfileError &error) {
            return error.diagnostic();
        }
    });
}

// Inspect extrema of the profile's signed distance to the directed axis.
bool checkRevolutionLoop(const Loop &loop, const MCGCurve *curves, MCGPoint2 a, MCGPoint2 b,
                         gp_Dir2d normal, bool fullTurn) {
    const double axisScale = std::max({1.0, std::abs(a.x), std::abs(a.y), std::abs(b.x), std::abs(b.y)});
    const auto distance = [&](MCGPoint2 point) {
        return std::fma(point.x - a.x, normal.X(), (point.y - a.y) * normal.Y());
    };
    const auto alongAxis = [&](MCGPoint2 point) {
        return std::fma(point.x - a.x, normal.Y(), -(point.y - a.y) * normal.X());
    };
    const auto uncertainty = [&](MCGPoint2 point, double radius = 0) {
        // A profile can cross the axis by much less than the wire-join
        // tolerance. Only allow for roundoff in the projection.
        const double scale = std::max({axisScale, std::abs(point.x), std::abs(point.y), radius});
        return 8 * std::numeric_limits<double>::epsilon() * scale;
    };
    struct AxisContact { double position, roundoff; const MCGCurve *source; };
    std::vector<AxisContact> contacts;
    std::vector<std::pair<double, double>> axialSegments;
    bool below = false, above = false;
    const auto include = [&](double value, double axial, double roundoff, const MCGCurve &curve) {
        below |= value < -roundoff;
        above |= value > roundoff;
        if (fullTurn && std::abs(value) <= roundoff) { contacts.push_back({axial, roundoff, &curve}); }
    };
    const double normalAngle = std::atan2(normal.Y(), normal.X());
    for (const auto index : loop.curveIndices) {
        const auto &curve = curves[index];
        if (curve.kind == MCG_SPLINE) {
            const auto distances = projectSpline(curve, distance);
            const auto positions = projectSpline(curve, alongAxis);
            const auto poles = splinePoles(curve);
            double roundoff = 0;
            for (const auto point : poles) { roundoff = std::max(roundoff, uncertainty(point)); }
            if (fullTurn && std::all_of(distances.begin(), distances.end(),
                                       [roundoff](double value) { return std::abs(value) <= roundoff; })) {
                axialSegments.emplace_back(std::min(positions.front(), positions.back()) - roundoff,
                                           std::max(positions.front(), positions.back()) + roundoff);
            } else {
                include(distances.front(), positions.front(), roundoff, curve);
                include(distances.back(), positions.back(), roundoff, curve);
                for (const double t : cubicStationaryParameters(distances)) {
                    if (t > 0 && t < 1) { include(cubicValue(distances, t), cubicValue(positions, t), roundoff, curve); }
                }
            }
            continue;
        }
        if (curve.kind == MCG_LINE) {
            const double startDistance = distance(curve.start), endDistance = distance(curve.end);
            const double startPosition = alongAxis(curve.start), endPosition = alongAxis(curve.end);
            const double startRoundoff = uncertainty(curve.start), endRoundoff = uncertainty(curve.end);
            if (fullTurn && std::abs(startDistance) <= startRoundoff && std::abs(endDistance) <= endRoundoff) {
                axialSegments.emplace_back(std::min(startPosition - startRoundoff, endPosition - endRoundoff),
                                           std::max(startPosition + startRoundoff, endPosition + endRoundoff));
            } else {
                include(startDistance, startPosition, startRoundoff, curve);
                include(endDistance, endPosition, endRoundoff, curve);
            }
            continue;
        }
        const double centerDistance = distance(curve.center);
        const double centerPosition = alongAxis(curve.center);
        const double roundoff = uncertainty(curve.center, curve.radius);
        if (curve.kind == MCG_ARC) {
            for (double angle : {curve.startAngle, curve.startAngle + curve.sweep}) {
                const double x = std::cos(angle), y = std::sin(angle);
                const double radial = std::fma(x, normal.X(), y * normal.Y());
                const double axial = std::fma(x, normal.Y(), -y * normal.X());
                include(std::fma(curve.radius, radial, centerDistance),
                        std::fma(curve.radius, axial, centerPosition), roundoff, curve);
            }
        }
        for (double direction : {1.0, -1.0}) {
            const double angle = direction > 0 ? normalAngle : normalAngle + fullCircle / 2;
            const double delta = curve.sweep >= 0 ? angle - curve.startAngle : curve.startAngle - angle;
            const double offset = std::fmod(std::fmod(delta, fullCircle) + fullCircle, fullCircle);
            if (curve.kind == MCG_CIRCLE || offset <= std::abs(curve.sweep)) {
                include(centerDistance + direction * curve.radius, centerPosition, roundoff, curve);
            }
        }
    }
    if (below && above) {
        throw ProfileError("The profile crosses its construction axis.", {}, MCG_INPUT_AXIS);
    }
    // In a full turn, both off-axis branches at an isolated contact sweep
    // separate neighborhoods meeting only at a point. An axial segment
    // collapses to the axis and leaves one boundary neighborhood at each pole.
    for (const auto &contact : contacts) {
        const bool joinedToAxis = std::any_of(axialSegments.begin(), axialSegments.end(), [&](const auto &segment) {
            return contact.position + contact.roundoff >= segment.first && contact.position - contact.roundoff <= segment.second;
        });
        if (!joinedToAxis) {
            const auto *entity = contact.source->entity;
            throw ProfileError("A full turn creates a zero-thickness point where the profile touches the axis. "
                               "Move the profile away from the axis or let it share an edge with the axis.",
                               {std::string(entity, strnlen(entity, sizeof(contact.source->entity)))}, MCG_INPUT_AXIS);
        }
    }
    return below;
}

double sweepCoordinateLimit(MCGSweepMode mode) {
    // Allow cutters outside the world bounds while still checking that
    // the temporary shape is bounded and its topology is sound.
    return mode == MCG_SWEEP_CUT || mode == MCG_SWEEP_THROUGH_CUT ? 1'000'000 : 100'000;
}

SweepProfileTracking sweepProfileTracking(MCGSweepMode mode) {
    if (mode == MCG_SWEEP_CUT || mode == MCG_SWEEP_THROUGH_CUT) { return SweepProfileTracking::Cut; }
    return mode == MCG_SWEEP_JOIN ? SweepProfileTracking::RoundSection : SweepProfileTracking::None;
}

std::pair<double, double> terminationTravel(const MCGCurve *curves, size_t count, const gp_Ax3 &frame,
                                             const gp_Pln &termination, double incidence) {
    const gp_Vec normal(termination.Axis().Direction());
    const double distance = gp_Vec(frame.Location(), termination.Location()).Dot(normal) / incidence;
    const double x = -normal.Dot(gp_Vec(frame.XDirection())) / incidence;
    const double y = -normal.Dot(gp_Vec(frame.YDirection())) / incidence;
    const auto travelAt = [&](const gp_Pnt2d &point) { return std::fma(x, point.X(), std::fma(y, point.Y(), distance)); };
    double nearest = std::numeric_limits<double>::infinity();
    double farthest = -nearest;
    const auto include = [&](double travel) {
        if (!std::isfinite(travel)) {
            throw ProfileError("The profile has a nonfinite projection onto the termination face.", {}, MCG_INPUT_SUPPORT);
        }
        nearest = std::min(nearest, travel);
        farthest = std::max(farthest, travel);
    };
    const double highAngle = std::atan2(y, x);
    const double gradient = std::hypot(x, y);
    for (size_t index = 0; index < count; ++index) {
        const auto curve = profileCurve(curves[index]);
        include(travelAt(curve.first));
        include(travelAt(curve.last));
        if (curve.spline) {
            const auto travel = projectSpline(curves[index], [&](MCGPoint2 point) {
                return std::fma(x, point.x, y * point.y);
            });
            for (const double t : cubicStationaryParameters(travel)) {
                if (t > 0 && t < 1) { include(distance + cubicValue(travel, t)); }
            }
        }
        if (!curve.circular) { continue; }
        const auto &arc = *curve.circular;
        const auto withinArc = [&](double angle) {
            const auto shift = std::fmod(angle - arc.start, fullCircle);
            return (shift < 0 ? shift + fullCircle : shift) <= arc.span;
        };
        const double center = travelAt(arc.center);
        if (withinArc(highAngle)) { include(center + arc.radius * gradient); }
        if (withinArc(highAngle + fullCircle / 2)) { include(center - arc.radius * gradient); }
    }
    return {nearest, farthest};
}
}

MCGStatus mcg_extrude(const MCGCurve *curves, size_t count, MCGFrame frame, double start,
                      double distance, MCGSweepMode mode, MCGSolids **out) {
    if (!out) { return status(MCG_INVALID_INPUT, "A solid output is required."); }
    *out = nullptr;
    // A projected target box can be longer than one world axis. Keep temporary
    // excess bounded without changing the supported envelope for finished solids.
    const double lengthLimit = mode == MCG_SWEEP_THROUGH_CUT ? 400000 : 100000;
    if (!curves || !count) { return status(MCG_MISSING_INPUT, "Select a profile to extrude.", MCG_INPUT_PROFILE); }
    if (!std::isfinite(start) || !std::isfinite(distance)
        || std::abs(start) > lengthLimit || std::abs(distance) < 0.001 || std::abs(distance) > lengthLimit) {
        return status(MCG_INVALID_INPUT, "Enter a valid extrusion distance.", MCG_INPUT_AMOUNT);
    }
    return sweepProfile(curves, count, frame, start, [distance](const gp_Pln &plane) {
        const auto vector = gp_Vec(plane.Axis().Direction()) * distance;
        return [vector](const TopoDS_Face &face) { return BRepPrimAPI_MakePrism(face, vector); };
    }, [](const Loop &) { return false; }, true, out, sweepCoordinateLimit(mode), false, std::nullopt,
        sweepProfileTracking(mode));
}

MCGStatus mcg_extrude_to_plane(const MCGCurve *curves, size_t count, MCGFrame frame, MCGPlane end,
                               double direction, MCGSweepMode mode, MCGSolids **out) {
    if (!out) { return status(MCG_INVALID_INPUT, "A solid output is required."); }
    *out = nullptr;
    if (!curves || !count) { return status(MCG_MISSING_INPUT, "Select a profile to extrude.", MCG_INPUT_PROFILE); }
    if (direction != 1 && direction != -1) {
        return status(MCG_INVALID_INPUT, "Choose a single extrusion direction.", MCG_INPUT_SUPPORT);
    }
    const std::array<double, 6> values{end.origin.x, end.origin.y, end.origin.z, end.normal.x, end.normal.y, end.normal.z};
    const double scale = std::max({std::abs(end.normal.x), std::abs(end.normal.y), std::abs(end.normal.z)});
    if (scale == 0 || !std::all_of(values.begin(), values.end(), [](double value) { return std::isfinite(value); })) {
        return status(MCG_INVALID_INPUT, "Choose a valid planar termination face.", MCG_INPUT_SUPPORT);
    }
    return guarded([&] {
        const gp_Vec x(frame.x.x, frame.x.y, frame.x.z), y(frame.y.x, frame.y.y, frame.y.z);
        const gp_Ax3 sketch(gp_Pnt(frame.origin.x, frame.origin.y, frame.origin.z), gp_Dir(x.Crossed(y)), gp_Dir(x));
        const gp_Pln termination(gp_Pnt(end.origin.x, end.origin.y, end.origin.z),
                                 gp_Dir(end.normal.x / scale, end.normal.y / scale, end.normal.z / scale));
        const gp_Vec travel = gp_Vec(sketch.Direction()) * direction;
        const gp_Vec normal(termination.Axis().Direction());
        const double incidence = travel.Dot(normal);
        if (std::abs(incidence) <= 1e-9) {
            return status(MCG_INVALID_INPUT, "Choose a face that the extrusion direction reaches.", MCG_INPUT_SUPPORT);
        }
        try {
            const auto [nearest, farthest] = terminationTravel(curves, count, sketch, termination, incidence);
            if (nearest < 0.001) {
                return status(MCG_INVALID_INPUT, "The face must be ahead of the whole profile in the chosen direction.",
                              MCG_INPUT_SUPPORT);
            }
            if (farthest > 100000) {
                return status(MCG_INVALID_INPUT, "The face is more than 100,000 mm from part of the profile.",
                              MCG_INPUT_SUPPORT);
            }
            if (travel.CrossMagnitude(normal) <= 1e-12) {
                return mcg_extrude(curves, count, frame, 0, direction * (nearest + (farthest - nearest) / 2), mode, out);
            }
            const gp_Vec vector = travel * (farthest + 0.01);
            return sweepProfile(curves, count, frame, 0, [vector](const gp_Pln &) {
                return [vector](const TopoDS_Face &face) { return BRepPrimAPI_MakePrism(face, vector); };
            }, [](const Loop &) { return false; }, true, out, sweepCoordinateLimit(mode), false, std::nullopt,
                sweepProfileTracking(mode), &termination);
        } catch (const ProfileError &error) {
            return error.diagnostic();
        }
    });
}

namespace {
struct SketchPlaneGeometry {
    gp_Pnt origin;
    gp_Vec x, y, normal;

    gp_Pnt pointAt(MCGPoint2 point) const { return origin.Translated(x * point.x + y * point.y); }
};

struct LoftSection : SketchPlaneGeometry {
    const char *id;
    const MCGCurve *curves;
    size_t count;
    double position = 0;
};

bool readSketchPlane(SketchPlaneGeometry &section, MCGFrame frame) {
    section.origin = gp_Pnt(frame.origin.x, frame.origin.y, frame.origin.z);
    section.x = gp_Vec(frame.x.x, frame.x.y, frame.x.z);
    section.y = gp_Vec(frame.y.x, frame.y.y, frame.y.z);
    // Account for the full face-frame limit plus the allowed sketch-plane offset.
    constexpr double placedFrameLimit = 500000;
    if (!(std::abs(frame.origin.x) <= placedFrameLimit && std::abs(frame.origin.y) <= placedFrameLimit
        && std::abs(frame.origin.z) <= placedFrameLimit && std::abs(section.x.SquareMagnitude() - 1) <= 1e-9
        && std::abs(section.y.SquareMagnitude() - 1) <= 1e-9 && std::abs(section.x.Dot(section.y)) <= 1e-9)) {
        return false;
    }
    section.x.Normalize();
    section.normal = section.x.Crossed(section.y).Normalized();
    section.y = section.normal.Crossed(section.x);
    return true;
}

struct LoftRectangle {
    double width = 0, depth = 0;
    std::array<gp_Pnt, 4> corners;
    std::array<std::string, 4> edges;
};

std::optional<LoftRectangle> loftRectangle(const LoftSection &section, const SketchPlaneGeometry &basis) {
    std::array<std::array<gp_Pnt2d, 2>, 4> ends;
    double lowX = std::numeric_limits<double>::infinity(), lowY = lowX;
    double highX = -lowX, highY = -lowY;
    for (size_t side = 0; side < ends.size(); ++side) {
        const auto &line = section.curves[side];
        if (line.kind != MCG_LINE || !localProfilePoint(line.start) || !localProfilePoint(line.end)) {
            return std::nullopt;
        }
        const auto project = [&](MCGPoint2 point) {
            const gp_Vec offset(basis.origin, section.pointAt(point));
            return gp_Pnt2d(offset.Dot(basis.x), offset.Dot(basis.y));
        };
        ends[side] = {project(line.start), project(line.end)};
        for (const auto &end : ends[side]) {
            lowX = std::min(lowX, end.X());
            lowY = std::min(lowY, end.Y());
            highX = std::max(highX, end.X());
            highY = std::max(highY, end.Y());
        }
    }
    const double width = highX - lowX, depth = highY - lowY;
    if (width < 0.001 || depth < 0.001) { return std::nullopt; }
    const std::array<gp_Pnt2d, 4> corners{{{lowX, lowY}, {highX, lowY}, {highX, highY}, {lowX, highY}}};
    LoftRectangle result{width, depth, {}, {}};
    std::array<bool, 4> present{};
    for (size_t index = 0; index < ends.size(); ++index) {
        const auto &edge = ends[index];
        for (size_t side = 0; side < corners.size(); ++side) {
            const auto &first = corners[side];
            const auto &last = corners[(side + 1) % corners.size()];
            if ((near(edge[0], first) && near(edge[1], last)) || (near(edge[0], last) && near(edge[1], first))) {
                if (present[side]) { return std::nullopt; }
                present[side] = true;
                const auto &entity = section.curves[index].entity;
                result.edges[side].assign(entity, strnlen(entity, sizeof(entity)));
                break;
            }
        }
    }
    if (std::find(present.begin(), present.end(), false) != present.end()) { return std::nullopt; }
    for (size_t corner = 0; corner < corners.size(); ++corner) {
        result.corners[corner] = basis.pointAt({corners[corner].X(), corners[corner].Y()})
            .Translated(basis.normal * section.position);
    }
    return result;
}

std::optional<SketchPlaneGeometry> loftRectangleBasis(const LoftSection &section) {
    double longest = 0;
    double angle = 0;
    for (size_t index = 0; index < 4; ++index) {
        const auto &line = section.curves[index];
        if (line.kind != MCG_LINE || !localProfilePoint(line.start) || !localProfilePoint(line.end)) {
            return std::nullopt;
        }
        const double x = line.end.x - line.start.x, y = line.end.y - line.start.y;
        const double length = std::hypot(x, y);
        if (length > longest) {
            longest = length;
            angle = std::atan2(y, x);
        }
    }
    if (longest < 0.001) { return std::nullopt; }
    // Choose the same X direction for all four parallel or perpendicular side directions.
    angle = std::remainder(angle, fullCircle / 4);
    if (std::abs(std::abs(angle) - fullCircle / 8) <= Precision::Angular()) { angle = fullCircle / 8; }
    const auto x = section.x * std::cos(angle) + section.y * std::sin(angle);
    return SketchPlaneGeometry{section.origin, x, section.normal.Crossed(x), section.normal};
}

TopoDS_Face loftQuadrilateral(const std::array<gp_Pnt, 4> &points, const std::array<gp_Pnt, 4> *opening = nullptr) {
    BRepBuilderAPI_MakePolygon wire(points[0], points[1], points[2], points[3], true);
    if (!wire.IsDone()) { return {}; }
    BRepBuilderAPI_MakeFace face(wire.Wire(), true);
    if (opening) {
        const auto &inner = *opening;
        BRepBuilderAPI_MakePolygon boundary(inner[0], inner[1], inner[2], inner[3], true);
        if (!boundary.IsDone() || !face.IsDone()) { return {}; }
        face.Add(TopoDS::Wire(boundary.Wire().Reversed()));
    }
    return face.IsDone() ? face.Face() : TopoDS_Face{};
}

struct AnalyticBoundaryFace {
    TopoDS_Face face;
    std::string key;
    int cap = -1;
};

TopoDS_Face roundSectionCap(const gp_Ax2 &frame, double outerRadius, double innerRadius = 0) {
    const auto rim = [&](double radius) {
        return BRepBuilderAPI_MakeWire(BRepBuilderAPI_MakeEdge(gp_Circ(frame, radius)).Edge()).Wire();
    };
    BRepBuilderAPI_MakeFace cap(gp_Pln(frame), rim(outerRadius), true);
    if (innerRadius > 0) {
        auto bore = rim(innerRadius);
        bore.Reverse();
        cap.Add(bore);
    }
    return cap.Face();
}

TopoDS_Face loftRoundWall(const gp_Ax2 &frame, double firstRadius, double lastRadius, double height,
                          double firstAngle = 0, double lastAngle = fullCircle) {
    const double change = lastRadius - firstRadius;
    const gp_Ax3 axes(frame);
    if (change == 0) {
        return BRepBuilderAPI_MakeFace(gp_Cylinder(axes, firstRadius), firstAngle, lastAngle, 0, height).Face();
    }
    const gp_Cone cone(axes, std::atan2(change, height), firstRadius);
    // The cone's V coordinate follows the slant. This also keeps shallow
    // tapers analytic when the primitive solid builder considers the radii equal.
    return BRepBuilderAPI_MakeFace(cone, firstAngle, lastAngle, 0, std::hypot(change, height)).Face();
}

TopoDS_Face loftEccentricWall(const gp_Ax2 &first, const gp_Ax2 &last, double firstRadius, double lastRadius) {
    // Keep the surface poles and derivatives local. A short loft far from the
    // origin can otherwise make OCCT's adaptive integration chase roundoff.
    const gp_Vec offset(first.Location().XYZ());
    gp_Trsf placement;
    placement.SetTranslation(offset);
    const gp_Circ start(gp_Ax2(gp_Pnt(), first.Direction(), first.XDirection()), firstRadius);
    const gp_Circ end(last.Translated(-offset), lastRadius);
    if (firstRadius == lastRadius) {
        const gp_Vec travel(first.Location(), last.Location());
        const occ::handle<Geom_SurfaceOfLinearExtrusion> wall =
            new Geom_SurfaceOfLinearExtrusion(new Geom_Circle(start), gp_Dir(travel));
        const auto face = BRepBuilderAPI_MakeFace(wall, 0, fullCircle, 0, travel.Magnitude(), Precision::Confusion()).Face();
        return TopoDS::Face(face.Moved(TopLoc_Location(placement)));
    }
    // Convert both circles to the same exact rational parameterization before
    // building the ruled surface. Passing circles directly fits each curve.
    const occ::handle<Geom_Circle> startRim = new Geom_Circle(start), endRim = new Geom_Circle(end);
    GeomFill_Generator ruled;
    ruled.AddCurve(GeomConvert::CurveToBSplineCurve(startRim, Convert_QuasiAngular));
    ruled.AddCurve(GeomConvert::CurveToBSplineCurve(endRim, Convert_QuasiAngular));
    ruled.Perform(Precision::PConfusion());
    const auto surface = ruled.Surface();
    double u0, u1, v0, v1;
    surface->Bounds(u0, u1, v0, v1);
    const auto face = BRepBuilderAPI_MakeFace(surface, u0, u1, v0, v1, Precision::Confusion()).Face();
    BRep_Builder builder;
    for (TopExp_Explorer edges(face, TopAbs_EDGE); edges.More(); edges.Next()) {
        const auto edge = TopoDS::Edge(edges.Current());
        if (BRep_Tool::IsClosed(edge, face)) { continue; }
        double firstParameter, lastParameter;
        const auto trim = BRep_Tool::CurveOnSurface(edge, face, firstParameter, lastParameter);
        const auto v = trim->Value((firstParameter + lastParameter) / 2).Y();
        builder.UpdateEdge(edge, v < (v0 + v1) / 2 ? startRim : endRim, Precision::Confusion());
        builder.Range(edge, 0, fullCircle, true);
        builder.SameRange(edge, false);
        builder.SameParameter(edge, false);
        BRepLib::SameParameter(edge, Precision::Confusion());
        if (!BRep_Tool::SameParameter(edge) || BRep_Tool::Tolerance(edge) > tolerance) { return {}; }
    }
    return TopoDS::Face(face.Moved(TopLoc_Location(placement)));
}

void tagAnalyticIncidences(MCGShape &shape, const ShapeMap &topology, TopAbs_ShapeEnum kind,
                           const char *role, size_t firstAncestor, size_t pastLastAncestor,
                           size_t minimumAncestors) {
    std::vector<Strings> names(topology.Extent() + 1);
    for (size_t index = firstAncestor; index < pastLastAncestor; ++index) {
        ShapeMap members;
        TopExp::MapShapes(shape.tags[index].shape, kind, members);
        for (int member = 1; member <= members.Extent(); ++member) {
            const auto ordinal = topology.FindIndex(members(member));
            if (ordinal) { names[ordinal].insert(shape.tags[index].key); }
        }
    }
    std::map<Strings, size_t> counts;
    for (const auto &keys : names) { ++counts[keys]; }
    for (int ordinal = 1; ordinal <= topology.Extent(); ++ordinal) {
        const auto &keys = names[ordinal];
        // A periodic seam has only one incident face. It and ambiguous coincident
        // ancestry must not become persistent reference targets.
        if (keys.size() >= minimumAncestors && counts[keys] == 1) {
            shape.tags.push_back({topology(ordinal), subshapeKey("history", role, keys), static_cast<uint32_t>(ordinal)});
        }
    }
}

class CircularRimSewing final : public BRepBuilderAPI_Sewing {
public:
    CircularRimSewing(double tolerance, bool preserveRims)
        : BRepBuilderAPI_Sewing(tolerance), preserveRims(preserveRims) {}

protected:
    TopoDS_Edge SameParameterEdge(const TopoDS_Edge &first, const TopoDS_Edge &last,
                                 const NCollection_List<TopoDS_Shape> &firstFaces,
                                 const NCollection_List<TopoDS_Shape> &lastFaces,
                                 bool forward, int &which, bool firstCall) override {
        if (preserveRims && firstCall && BRep_Tool::IsGeometric(first) && BRep_Tool::IsGeometric(last)) {
            const auto a = BRepAdaptor_Curve(first).GetType(), b = BRepAdaptor_Curve(last).GetType();
            if ((a == GeomAbs_Circle && b == GeomAbs_BSplineCurve) ||
                (b == GeomAbs_Circle && a == GeomAbs_BSplineCurve)) {
                // OCCT normally tries the longer curve first. A numerically
                // longer fitted pipe rim must not replace the exact circle
                // shared with the cap or the neighboring analytic segment.
                which = a == GeomAbs_Circle ? 2 : 1;
                const auto edge = BRepBuilderAPI_Sewing::SameParameterEdge(first, last, firstFaces, lastFaces,
                                                                         forward, which, false);
                if (!edge.IsNull() && BRep_Tool::SameParameter(edge) && BRep_Tool::Tolerance(edge) <= Tolerance()) {
                    return edge;
                }
                return {};
            }
        }
        return BRepBuilderAPI_Sewing::SameParameterEdge(first, last, firstFaces, lastFaces, forward, which, firstCall);
    }

private:
    bool preserveRims;
};

MCGStatus finishAnalyticBody(const std::vector<AnalyticBoundaryFace> &faces, double expectedVolume,
                             const std::string &operation, const char *seed, MCGShape **out,
                             double rimTolerance = Precision::Confusion(), double volumeTolerance = 1e-6,
                             bool preserveRims = false, std::optional<size_t> cavityFace = std::nullopt,
                             bool singleFaceShells = false) {
    const auto invalid = status(MCG_INVALID_SHAPE, "OCCT could not close the faces into one valid solid.");
    CircularRimSewing sewing(rimTolerance, preserveRims);
    ShapeMap shells;
    if (singleFaceShells) {
        // OCCT leaves a completely periodic torus face as a face after sewing.
        const BRep_Builder builder;
        for (const auto &face : faces) {
            TopoDS_Shell shell;
            builder.MakeShell(shell);
            builder.Add(shell, face.face);
            if (!BRep_Tool::IsClosed(shell)) { return invalid; }
            shell.Closed(true);
            shells.Add(shell);
        }
    } else {
        for (const auto &face : faces) { sewing.Add(face.face); }
        sewing.Perform();
        if (sewing.SewedShape().IsNull() || sewing.NbFreeEdges() || sewing.NbMultipleEdges()
            || sewing.NbDeletedFaces()) { return invalid; }
        TopExp::MapShapes(sewing.SewedShape(), TopAbs_SHELL, shells);
    }
    if (shells.Extent() != (cavityFace ? 2 : 1)) { return invalid; }
    const auto sewnFace = [&](const TopoDS_Face &source) {
        return !singleFaceShells && sewing.IsModified(source) ? sewing.Modified(source) : TopoDS_Shape(source);
    };
    int outerIndex = 1;
    if (cavityFace) {
        ShapeMap firstShellFaces;
        TopExp::MapShapes(shells(1), TopAbs_FACE, firstShellFaces);
        if (firstShellFaces.Contains(sewnFace(faces[*cavityFace].face))) { outerIndex = 2; }
    }
    auto solid = BRepBuilderAPI_MakeSolid(TopoDS::Shell(shells(outerIndex))).Solid();
    if (!BRepLib::OrientClosedSolid(solid)) { return invalid; }
    if (cavityFace) {
        auto bore = BRepBuilderAPI_MakeSolid(TopoDS::Shell(shells(3 - outerIndex))).Solid();
        if (!BRepLib::OrientClosedSolid(bore)) { return invalid; }
        const auto inner = BRepClass3d::OuterShell(bore);
        const auto outer = BRepClass3d::OuterShell(solid);
        if (inner.IsNull() || outer.IsNull()) { return invalid; }
        const TopExp_Explorer witness(inner, TopAbs_VERTEX);
        if (!witness.More()) { return invalid; }
        BRepClass3d_SolidClassifier contained(solid);
        contained.Perform(BRep_Tool::Pnt(TopoDS::Vertex(witness.Current())), Precision::Confusion());
        if (contained.State() != TopAbs_IN) { return invalid; }
        solid = BRepBuilderAPI_MakeSolid(outer, TopoDS::Shell(inner.Reversed())).Solid();
    }
    MCGProperties measured{};
    const auto check = oneValidSolid(solid, measured);
    if (check.code != MCG_OK) { return check; }
    if (std::abs(measured.volume - expectedVolume) > std::max(volumeTolerance, expectedVolume * 1e-8)) {
        return status(MCG_INVALID_SHAPE, "The solid volume does not match the source geometry.");
    }
    const auto topology = maps(solid);
    const auto &finalFaces = topology[MCG_FACE];
    if (static_cast<size_t>(finalFaces.Extent()) != faces.size()) { return invalid; }
    auto result = std::make_unique<MCGShape>();
    result->solid = solid;
    result->bodyKey = operation + "/" + seed;
    std::set<int> used;
    Strings keys;
    for (const auto &source : faces) {
        const auto face = sewnFace(source.face);
        const auto ordinal = finalFaces.FindIndex(face);
        if (!ordinal || !used.insert(ordinal).second || !keys.insert(source.key).second) {
            return status(MCG_INVALID_SHAPE, "OCCT could not identify a face for future edits.");
        }
        result->tags.push_back({finalFaces(ordinal), source.key, static_cast<uint32_t>(ordinal)});
        if (source.cap >= 0) { result->sweepCapTags[source.cap] = result->tags.size(); }
    }
    tagAnalyticIncidences(*result, topology[MCG_EDGE], TopAbs_EDGE, (operation + "-edge").c_str(), 0, faces.size(), 2);
    tagAnalyticIncidences(*result, topology[MCG_VERTEX], TopAbs_VERTEX, (operation + "-vertex").c_str(),
                          faces.size(), result->tags.size(), 2);
    *out = result.release();
    return status();
}

std::string loftCapKey(const char *seed, const LoftSection &station) {
    return subshapeKey("history", "loft-cap", {seed, station.id});
}

constexpr double loftMinimumOpening = 0.001;

bool loftOpeningFits(double remaining) {
    // Account for roundoff when subtracting the inset from a large measured section.
    return remaining >= loftMinimumOpening - 1e-9;
}

MCGStatus collapsedLoftOpening(size_t index) {
    return status(MCG_INVALID_INPUT, "Use a thinner wall to keep this loft section open.", MCG_INPUT_AMOUNT, index + 1);
}

std::array<gp_Pnt, 4> insetLoftCorners(const std::array<gp_Pnt, 4> &corners, double thickness) {
    std::array<gp_Pnt, 4> result;
    for (size_t i = 0; i < corners.size(); ++i) {
        const auto &corner = corners[i];
        const gp_Vec next(corner, corners[(i + 1) % corners.size()]);
        const gp_Vec previous(corner, corners[(i + corners.size() - 1) % corners.size()]);
        result[i] = corner.Translated((next.Normalized() + previous.Normalized()) * thickness);
    }
    return result;
}

std::string loftInsideWallKey(const std::string &outside) {
    return subshapeKey("history", "loft-inner-wall", {outside});
}

MCGStatus loftRectangularBody(const std::vector<LoftSection> &stations, double thickness, const char *seed, MCGShape **out) {
    const auto &first = stations.front();
    std::vector<LoftRectangle> rectangles;
    rectangles.reserve(stations.size());
    const auto readRectangles = [&](const SketchPlaneGeometry &basis) {
        rectangles.clear();
        for (const auto &station : stations) {
            const auto section = loftRectangle(station, basis);
            if (!section) { break; }
            rectangles.push_back(*section);
        }
        return rectangles.size();
    };
    // A small first rectangle may match the sketch axes within tolerance even though its
    // actual axes are rotated. Try its own axes if the sketch frame cannot fit every section.
    auto ready = readRectangles(first);
    if (ready < stations.size()) {
        if (const auto rotated = loftRectangleBasis(first)) { ready = std::max(ready, readRectangles(*rotated)); }
        if (ready == 0) {
            return status(MCG_UNSUPPORTED_TOPOLOGY, "Draw a closed rectangle with four straight sides.", MCG_INPUT_PROFILE, 1);
        }
        if (ready < stations.size()) {
            return status(MCG_UNSUPPORTED_TOPOLOGY, "Align the four sides of this rectangle with the first section.",
                          MCG_INPUT_PROFILE, ready + 1);
        }
    }

    std::vector<std::array<gp_Pnt, 4>> openings;
    const bool hollow = thickness > 0;
    if (hollow) {
        openings.reserve(rectangles.size());
        for (size_t i = 0; i < rectangles.size(); ++i) {
            const auto &section = rectangles[i];
            if (!loftOpeningFits(std::min(section.width, section.depth) - 2 * thickness)) {
                return collapsedLoftOpening(i);
            }
            openings.push_back(insetLoftCorners(section.corners, thickness));
        }
    }
    const auto startCap = loftQuadrilateral(rectangles.front().corners, hollow ? &openings.front() : nullptr);
    if (startCap.IsNull()) {
        return status(MCG_INVALID_SHAPE, "OCCT could not build the cap at this loft section.", MCG_INPUT_PROFILE, 1);
    }
    const auto endCap = loftQuadrilateral(rectangles.back().corners, hollow ? &openings.back() : nullptr);
    if (endCap.IsNull()) {
        return status(MCG_INVALID_SHAPE, "OCCT could not build the cap at this loft section.", MCG_INPUT_PROFILE, stations.size());
    }
    std::vector<AnalyticBoundaryFace> faces{{startCap, loftCapKey(seed, first), 0},
                                            {endCap, loftCapKey(seed, stations.back()), 1}};
    const std::array<const char *, 4> roles{"loft-wall-y-low", "loft-wall-x-high", "loft-wall-y-high", "loft-wall-x-low"};
    std::map<std::string, size_t> wallKeyCounts;
    double volume = 0;
    for (size_t index = 1; index < rectangles.size(); ++index) {
        const auto &a = rectangles[index - 1], &b = rectangles[index];
        for (size_t side = 0; side < roles.size(); ++side) {
            const auto next = (side + 1) % roles.size();
            const auto face = loftQuadrilateral({a.corners[side], a.corners[next], b.corners[next], b.corners[side]});
            if (face.IsNull()) {
                return status(MCG_INVALID_SHAPE, "OCCT could not build a ruled wall to this loft section.",
                              MCG_INPUT_PROFILE, index + 1);
            }
            auto key = !a.edges[side].empty() && !b.edges[side].empty()
                ? subshapeKey("history", "loft-wall", {seed, a.edges[side], b.edges[side]})
                : subshapeKey("history", roles[side], {seed});
            ++wallKeyCounts[key];
            faces.push_back({face, std::move(key)});
        }
        const double height = std::abs(stations[index].position - stations[index - 1].position);
        if (hollow) {
            // The wall area varies linearly because both sides of the bore inset by the same amount.
            volume += height * thickness * (a.width + a.depth + b.width + b.depth - 4 * thickness);
        } else {
            // Simpson's rule integrates the product of the linearly varying width and depth exactly.
            const double middleArea = (a.width + b.width) * (a.depth + b.depth) / 4;
            volume += height * (a.width * a.depth + 4 * middleArea + b.width * b.depth) / 6;
        }
    }
    // Reuse unique wall references. When different spans reuse the same sketch entity IDs,
    // identify the wall by its two section-and-edge pairs so reversing the loft keeps its name.
    const auto edgeSource = [&](size_t station, size_t side) {
        const auto &edge = rectangles[station].edges[side];
        return subshapeKey("history", "loft-section-edge",
                           {"section/" + std::string(stations[station].id), edge.empty() ? roles[side] : "curve/" + edge});
    };
    for (size_t index = 2; index < faces.size(); ++index) {
        auto &key = faces[index].key;
        if (wallKeyCounts.at(key) == 1) { continue; }
        const size_t station = (index - 2) / roles.size(), side = (index - 2) % roles.size();
        key = subshapeKey("history", "loft-rectangular-span-wall", {seed, edgeSource(station, side), edgeSource(station + 1, side)});
    }
    if (hollow) {
        const size_t outsideCount = faces.size();
        for (size_t index = 2; index < outsideCount; ++index) {
            const size_t station = (index - 2) / roles.size(), side = (index - 2) % roles.size();
            const size_t next = (side + 1) % roles.size();
            const auto &a = openings[station], &b = openings[station + 1];
            auto face = loftQuadrilateral({a[side], a[next], b[next], b[side]});
            if (face.IsNull()) {
                return status(MCG_INVALID_SHAPE, "OCCT could not build the inner wall to this loft section.",
                              MCG_INPUT_PROFILE, station + 2);
            }
            face.Reverse();
            faces.push_back({face, loftInsideWallKey(faces[index].key)});
        }
    }
    return finishAnalyticBody(faces, volume, "loft", seed, out);
}

// Four consistently directed edges define each transition station. Circular
// quarters are centered on the corresponding rectangle sides.
struct LoftTransitionLoop {
    std::optional<LoftRectangle> rectangle;
    gp_Ax2 circle;
    double radius = 0;

    static double firstAngle(size_t side) { return (2 * static_cast<double>(side) - 3) * fullCircle / 8; }

    std::array<gp_Pnt, 3> poles(size_t side) const {
        if (rectangle) {
            const auto &a = rectangle->corners[side], &b = rectangle->corners[(side + 1) % 4];
            return {a, a.Translated(gp_Vec(a, b) / 2), b};
        }
        const auto pointAt = [&](double angle, double distance) {
            return circle.Location().Translated(gp_Vec(circle.XDirection()) * (distance * std::cos(angle))
                                                + gp_Vec(circle.YDirection()) * (distance * std::sin(angle)));
        };
        const double angle = firstAngle(side);
        return {pointAt(angle, radius), pointAt(angle + fullCircle / 8, radius / std::sqrt(0.5)),
                pointAt(angle + fullCircle / 4, radius)};
    }

    TopoDS_Edge edge(size_t side, const gp_Vec &offset = {}) const {
        if (rectangle) {
            return BRepBuilderAPI_MakeEdge(rectangle->corners[side].Translated(offset),
                                           rectangle->corners[(side + 1) % 4].Translated(offset)).Edge();
        }
        const double angle = firstAngle(side);
        return BRepBuilderAPI_MakeEdge(gp_Circ(circle.Translated(offset), radius), angle, angle + fullCircle / 4).Edge();
    }

    TopoDS_Wire wire() const {
        BRepBuilderAPI_MakeWire boundary;
        for (size_t side = 0; side < 4; ++side) { boundary.Add(edge(side)); }
        return boundary.IsDone() ? boundary.Wire() : TopoDS_Wire{};
    }

    LoftTransitionLoop inset(double thickness) const {
        auto result = *this;
        if (result.rectangle) {
            result.rectangle->corners = insetLoftCorners(result.rectangle->corners, thickness);
            result.rectangle->width -= 2 * thickness;
            result.rectangle->depth -= 2 * thickness;
        } else {
            result.radius -= thickness;
        }
        return result;
    }
};

TopoDS_Face loftTransitionCap(const LoftTransitionLoop &outer, const LoftTransitionLoop *inner, const gp_Dir &normal) {
    const auto perimeter = outer.wire();
    if (perimeter.IsNull()) { return {}; }
    BRepBuilderAPI_MakeFace cap(gp_Pln(outer.poles(0).front(), normal), perimeter, true);
    if (!cap.IsDone()) { return {}; }
    if (inner) {
        auto bore = inner->wire();
        if (bore.IsNull()) { return {}; }
        bore.Reverse();
        cap.Add(bore);
    }
    return cap.IsDone() ? cap.Face() : TopoDS_Face{};
}

TopoDS_Face loftTransitionWall(const LoftTransitionLoop &a, const LoftTransitionLoop &b,
                               size_t side, double height, const gp_Dir &normal) {
    if (a.rectangle && b.rectangle) {
        const auto next = (side + 1) % 4;
        return loftQuadrilateral({a.rectangle->corners[side], a.rectangle->corners[next],
                                  b.rectangle->corners[next], b.rectangle->corners[side]});
    }
    if (!a.rectangle && !b.rectangle) {
        const auto shift = gp_Vec(a.circle.Location(), b.circle.Location()) - gp_Vec(normal) * height;
        if (shift.Magnitude() <= Precision::Confusion()) {
            const double angle = LoftTransitionLoop::firstAngle(side);
            return loftRoundWall(a.circle, a.radius, b.radius, height, angle, angle + fullCircle / 4);
        }
    }

    const auto start = a.poles(side), end = b.poles(side);
    const gp_Vec offset(start.front().XYZ());
    NCollection_Array2<gp_Pnt> poles(1, 3, 1, 2);
    NCollection_Array2<double> weights(1, 3, 1, 2);
    for (int i = 1; i <= 3; ++i) {
        poles.SetValue(i, 1, start[i - 1].Translated(-offset));
        poles.SetValue(i, 2, end[i - 1].Translated(-offset));
        // Equal rows of weights make V affine in physical section height.
        const double weight = i == 2 ? std::sqrt(0.5) : 1;
        weights.SetValue(i, 1, weight);
        weights.SetValue(i, 2, weight);
    }
    const occ::handle<Geom_BezierSurface> surface = new Geom_BezierSurface(poles, weights);
    BRepBuilderAPI_MakeFace wall(surface, 0, 1, 0, 1, Precision::Confusion());
    if (!wall.IsDone()) { return {}; }
    const auto face = wall.Face();
    BRep_Builder builder;
    for (TopExp_Explorer edges(face, TopAbs_EDGE); edges.More(); edges.Next()) {
        const auto edge = TopoDS::Edge(edges.Current());
        double first, last;
        const auto trim = BRep_Tool::CurveOnSurface(edge, face, first, last);
        if (trim.IsNull()) { return {}; }
        const auto middle = trim->Value((first + last) / 2);
        // The bounded surface gives B-spline edge geometry. Restore the
        // exact planar lines/circles to support analytic edge inspection.
        TopoDS_Edge analytic;
        if (middle.Y() < 0.25) { analytic = a.edge(side, -offset); }
        else if (middle.Y() > 0.75) { analytic = b.edge(side, -offset); }
        else {
            const auto index = middle.X() < 0.5 ? 0 : 2;
            analytic = BRepBuilderAPI_MakeEdge(start[index].Translated(-offset), end[index].Translated(-offset)).Edge();
        }
        auto curve = BRep_Tool::Curve(analytic, first, last);
        if (curve.IsNull()) { return {}; }
        // Keep the natural endpoint order of the original surface edge.
        double oldFirst, oldLast;
        const auto old = BRep_Tool::Curve(edge, oldFirst, oldLast);
        if (old.IsNull()) { return {}; }
        const auto oldStart = old->Value(oldFirst);
        if (oldStart.Distance(curve->Value(last)) < oldStart.Distance(curve->Value(first))) {
            const double reversedFirst = curve->ReversedParameter(last);
            last = curve->ReversedParameter(first);
            first = reversedFirst;
            curve = curve->Reversed();
        }
        builder.UpdateEdge(edge, curve, Precision::Confusion());
        builder.Range(edge, first, last, true);
        builder.SameParameter(edge, false);
        builder.SameRange(edge, false);
        BRepLib::SameParameter(edge, Precision::Confusion());
        if (!BRep_Tool::SameParameter(edge) || BRep_Tool::Tolerance(edge) > tolerance) { return {}; }
    }
    gp_Trsf placement;
    placement.SetTranslation(offset);
    return TopoDS::Face(face.Moved(TopLoc_Location(placement)));
}

double loftTransitionVolume(const LoftTransitionLoop &a, const LoftTransitionLoop &b, double height, double thickness) {
    if (a.rectangle && b.rectangle) {
        const auto &r = *a.rectangle, &s = *b.rectangle;
        if (thickness > 0) { return height * thickness * (r.width + r.depth + s.width + s.depth - 4 * thickness); }
        const double middle = (r.width + s.width) * (r.depth + s.depth) / 4;
        return height * (r.width * r.depth + 4 * middle + s.width * s.depth) / 6;
    }
    if (!a.rectangle && !b.rectangle) {
        const double r = a.radius, s = b.radius;
        if (thickness > 0) { return (fullCircle / 2) * height * thickness * (r + s - thickness); }
        return (fullCircle / 2) * height * (r * r + r * s + s * s) / 3;
    }
    const auto &rectangle = a.rectangle ? *a.rectangle : *b.rectangle;
    const double radius = a.rectangle ? b.radius : a.radius;
    const double sides = rectangle.width + rectangle.depth;
    // The station area is quadratic in height. Integrating the mixed area
    // term over four side-centered rational quarters gives this coefficient.
    const double coefficient = std::sqrt(2.0) * (fullCircle / 8 + 0.5) / 6;
    if (thickness > 0) {
        // Evaluate the outside-minus-inside formula without cancellation.
        const double areas = 2 * thickness * (sides - 2 * thickness)
            + (fullCircle / 2) * thickness * (2 * radius - thickness);
        const double mixed = thickness * (sides + 4 * (radius - thickness));
        return height * (areas / 3 + coefficient * mixed);
    }
    return height * ((rectangle.width * rectangle.depth + (fullCircle / 2) * radius * radius) / 3
                     + coefficient * radius * sides);
}

std::optional<SketchPlaneGeometry> loftTransitionBasis(const LoftSection &section,
                                                      std::optional<SketchPlaneGeometry> fallback) {
    if (!fallback) { return std::nullopt; }
    const MCGCurve *anchor = nullptr;
    std::string anchorKey;
    for (size_t i = 0; i < section.count; ++i) {
        if (section.curves[i].kind != MCG_LINE) { continue; }
        const auto key = profileKey(section.curves[i]);
        if (!key.empty() && (!anchor || key < anchorKey)) {
            anchor = &section.curves[i];
            anchorKey = key;
        }
    }
    if (!anchor) { return fallback; }
    const double dx = anchor->end.x - anchor->start.x, dy = anchor->end.y - anchor->start.y;
    if (std::hypot(dx, dy) < Precision::Confusion()) { return std::nullopt; }
    const auto x = (section.x * dx + section.y * dy).Normalized();
    return SketchPlaneGeometry{section.origin, x, section.normal.Crossed(x), section.normal};
}

MCGStatus loftMixedBody(const std::vector<LoftSection> &stations, double thickness, const char *seed, MCGShape **out) {
    // Anchor the four side/quarter correspondences to persistent sketch and
    // line IDs across section reversal, resizing and in-plane rotation.
    const LoftSection *anchor = nullptr;
    for (const auto &station : stations) {
        if (station.count == 4 && (!anchor || std::strcmp(station.id, anchor->id) < 0)) { anchor = &station; }
    }
    const auto basis = loftTransitionBasis(*anchor, loftRectangleBasis(*anchor));
    if (!basis) {
        return status(MCG_UNSUPPORTED_TOPOLOGY, "Draw a closed rectangle with four straight sides.",
                      MCG_INPUT_PROFILE, static_cast<size_t>(anchor - stations.data()) + 1);
    }
    struct Profile {
        LoftTransitionLoop outer;
        LoftTransitionLoop inner;
        double position;
    };
    std::vector<Profile> profiles;
    const gp_Dir normal(basis->normal), x(basis->x);
    for (size_t i = 0; i < stations.size(); ++i) {
        auto station = stations[i];
        station.position = gp_Vec(basis->origin, station.origin).Dot(basis->normal);
        LoftTransitionLoop outer;
        if (station.count == 4) {
            outer.rectangle = loftRectangle(station, *basis);
            if (!outer.rectangle) {
                return status(MCG_UNSUPPORTED_TOPOLOGY, "Draw a closed rectangle aligned with the other rectangular sections.",
                              MCG_INPUT_PROFILE, i + 1);
            }
            if (thickness > 0 && !loftOpeningFits(std::min(outer.rectangle->width, outer.rectangle->depth) - 2 * thickness)) {
                return collapsedLoftOpening(i);
            }
        } else {
            const auto &circle = *station.curves;
            if (circle.kind != MCG_CIRCLE || !localProfilePoint(circle.center)
                || !(circle.radius >= 0.001 && circle.radius <= 100000)) {
                return status(MCG_UNSUPPORTED_TOPOLOGY, "Draw one complete circle for this round loft section.",
                              MCG_INPUT_PROFILE, i + 1);
            }
            if (thickness > 0 && !loftOpeningFits(circle.radius - thickness)) { return collapsedLoftOpening(i); }
            const auto center = station.pointAt(circle.center);
            const auto correction = station.position - gp_Vec(basis->origin, center).Dot(basis->normal);
            outer.circle = gp_Ax2(center.Translated(basis->normal * correction), normal, x);
            outer.radius = circle.radius;
        }
        profiles.push_back({outer, thickness > 0 ? outer.inset(thickness) : LoftTransitionLoop{}, station.position});
    }
    const auto start = loftTransitionCap(profiles.front().outer, thickness > 0 ? &profiles.front().inner : nullptr, normal);
    const auto end = loftTransitionCap(profiles.back().outer, thickness > 0 ? &profiles.back().inner : nullptr, normal);
    if (start.IsNull() || end.IsNull()) {
        return status(MCG_INVALID_SHAPE, "OCCT could not build the cap at this loft section.",
                      MCG_INPUT_PROFILE, start.IsNull() ? 1 : stations.size());
    }
    std::vector<AnalyticBoundaryFace> faces{{start, loftCapKey(seed, stations.front()), 0},
                                            {end, loftCapKey(seed, stations.back()), 1}};
    const auto sideSource = [&](size_t i, size_t side) {
        const auto &profile = profiles[i].outer;
        const auto &station = stations[i];
        const std::string name = profile.rectangle ? profile.rectangle->edges[side]
            : profileKey(*station.curves);
        return subshapeKey("history", profile.rectangle ? "loft-section-edge" : "loft-section-quarter",
                           {"section/" + std::string(station.id), "curve/" + name, "side/" + std::to_string(side)});
    };
    double volume = 0;
    for (size_t i = 1; i < profiles.size(); ++i) {
        const auto &previous = profiles[i - 1], &next = profiles[i];
        const auto ascending = previous.position < next.position;
        const auto &a = ascending ? previous : next, &b = ascending ? next : previous;
        const double height = b.position - a.position;
        for (size_t side = 0; side < 4; ++side) {
            const auto outside = loftTransitionWall(a.outer, b.outer, side, height, normal);
            if (outside.IsNull()) {
                return status(MCG_INVALID_SHAPE, "OCCT could not build a ruled wall to this loft section.",
                              MCG_INPUT_PROFILE, i + 1);
            }
            const auto key = subshapeKey("history", "loft-transition-wall", {seed, sideSource(i - 1, side), sideSource(i, side)});
            faces.push_back({outside, key});
            if (thickness > 0) {
                auto inside = loftTransitionWall(a.inner, b.inner, side, height, normal);
                if (inside.IsNull()) {
                    return status(MCG_INVALID_SHAPE, "OCCT could not build the inner wall to this loft section.",
                                  MCG_INPUT_PROFILE, i + 1);
                }
                inside.Reverse();
                faces.push_back({inside, loftInsideWallKey(key)});
            }
        }
        volume += loftTransitionVolume(a.outer, b.outer, height, thickness);
    }
    return finishAnalyticBody(faces, volume, "loft", seed, out, tolerance, 1e-6, true);
}

struct RoundedLoftLoop {
    SketchPlaneGeometry plane;
    double width, depth, radius;
    bool circular = false;

    std::array<gp_Pnt, 2> side(size_t index) const {
        const std::array<MCGPoint2, 8> endpoints {{
            {radius, 0}, {width - radius, 0},
            {width, radius}, {width, depth - radius},
            {width - radius, depth}, {radius, depth},
            {0, depth - radius}, {0, radius}
        }};
        return {plane.pointAt(endpoints[2 * index]), plane.pointAt(endpoints[2 * index + 1])};
    }

    LoftTransitionLoop corner(size_t index) const {
        const std::array<MCGPoint2, 4> centers {{
            {width - radius, radius}, {width - radius, depth - radius},
            {radius, depth - radius}, {radius, radius}
        }};
        // The mixed loft uses side-centered quarters. Rotate its circle seam
        // by 45° so the same quarters run between rounded-rectangle tangencies.
        return {std::nullopt, gp_Ax2(plane.pointAt(centers[index]), gp_Dir(plane.normal),
                                    gp_Dir(plane.x + plane.y)), radius};
    }

    TopoDS_Edge edge(size_t slot) const {
        const auto index = slot / 2;
        if (slot % 2) { return corner(index).edge(index); }
        const auto points = side(index);
        return BRepBuilderAPI_MakeEdge(points[0], points[1]).Edge();
    }

    TopoDS_Wire wire() const {
        BRepBuilderAPI_MakeWire wire;
        for (size_t slot = circular ? 1 : 0; slot < 8; slot += circular ? 2 : 1) { wire.Add(edge(slot)); }
        return wire.IsDone() ? wire.Wire() : TopoDS_Wire{};
    }

    RoundedLoftLoop inset(double thickness) const {
        auto inner = *this;
        inner.plane.origin = inner.plane.pointAt({thickness, thickness});
        inner.radius -= thickness;
        inner.width = circular ? 2 * inner.radius : width - 2 * thickness;
        inner.depth = circular ? 2 * inner.radius : depth - 2 * thickness;
        return inner;
    }
};

struct RoundedLoftProfile {
    RoundedLoftLoop outer;
    std::array<std::string, 8> sourceKeys;
    double position;
};

std::optional<SketchPlaneGeometry> roundedLoftBasis(const LoftSection &station) {
    double longest = 0, angle = 0;
    for (size_t index = 0; index < station.count; ++index) {
        const auto &line = station.curves[index];
        if (line.kind != MCG_LINE || !localProfilePoint(line.start) || !localProfilePoint(line.end)) { continue; }
        const double dx = line.end.x - line.start.x, dy = line.end.y - line.start.y;
        const double length = std::hypot(dx, dy);
        if (length > longest) {
            longest = length;
            angle = std::atan2(dy, dx);
        }
    }
    if (!loftOpeningFits(longest)) { return std::nullopt; }
    angle = std::remainder(angle, fullCircle / 4);
    if (std::abs(std::abs(angle) - fullCircle / 8) <= Precision::Angular()) { angle = fullCircle / 8; }
    const auto x = station.x * std::cos(angle) + station.y * std::sin(angle);
    return SketchPlaneGeometry{station.origin, x, station.normal.Crossed(x), station.normal};
}

std::optional<RoundedLoftProfile> roundedLoftCircle(const LoftSection &station, const SketchPlaneGeometry &basis) {
    const auto &circle = *station.curves;
    if (circle.kind != MCG_CIRCLE || !localProfilePoint(circle.center) || !dimension(circle.radius)) { return std::nullopt; }
    const double position = gp_Vec(basis.origin, station.origin).Dot(basis.normal);
    const auto center = station.pointAt(circle.center);
    const double correction = position - gp_Vec(basis.origin, center).Dot(basis.normal);
    const auto origin = center.Translated(basis.normal * correction - (basis.x + basis.y) * circle.radius);
    const double diameter = 2 * circle.radius;
    RoundedLoftProfile profile{{{origin, basis.x, basis.y, basis.normal}, diameter, diameter, circle.radius, true}, {}, position};
    const auto curve = profileKey(circle);
    for (size_t slot = 0; slot < profile.sourceKeys.size(); ++slot) {
        profile.sourceKeys[slot] = subshapeKey("history", slot % 2 ? "loft-circle-quarter" : "loft-circle-tangency",
            {"section/" + std::string(station.id), "curve/" + curve, "quadrant/" + std::to_string(slot / 2)});
    }
    return profile;
}

std::optional<RoundedLoftProfile> roundedLoftProfile(const LoftSection &station, const SketchPlaneGeometry &basis) {
    const auto project = [&](MCGPoint2 point) {
        const gp_Vec offset(basis.origin, station.pointAt(point));
        return gp_Pnt2d(offset.Dot(basis.x), offset.Dot(basis.y));
    };
    double lowX = std::numeric_limits<double>::infinity(), lowY = lowX;
    double highX = -lowX, highY = -lowY;
    double radius = std::numeric_limits<double>::infinity(), maximumRadius = 0;
    size_t lines = 0, arcs = 0;
    for (size_t index = 0; index < station.count; ++index) {
        const auto &curve = station.curves[index];
        if (curve.kind == MCG_LINE && localProfilePoint(curve.start) && localProfilePoint(curve.end)) {
            ++lines;
            for (const auto &point : {project(curve.start), project(curve.end)}) {
                lowX = std::min(lowX, point.X());
                lowY = std::min(lowY, point.Y());
                highX = std::max(highX, point.X());
                highY = std::max(highY, point.Y());
            }
        } else if (curve.kind == MCG_ARC && localProfilePoint(curve.center) && dimension(curve.radius)
                   && std::isfinite(curve.startAngle)
                   && std::abs(std::abs(curve.sweep) - fullCircle / 4) <= 1e-6) {
            radius = std::min(radius, curve.radius);
            maximumRadius = std::max(maximumRadius, curve.radius);
            ++arcs;
        } else {
            return std::nullopt;
        }
    }
    const double width = highX - lowX, depth = highY - lowY;
    if (lines != 4 || arcs != 4 || maximumRadius - radius > tolerance
        || !loftOpeningFits(std::min(width, depth) - 2 * radius)) {
        return std::nullopt;
    }
    const auto matches = [](const gp_Pnt2d &a, const gp_Pnt2d &b, const gp_Pnt2d &c, const gp_Pnt2d &d) {
        return (near(a, c) && near(b, d)) || (near(a, d) && near(b, c));
    };
    const std::array<gp_Pnt2d, 8> tangencies {{
        {lowX + radius, lowY}, {highX - radius, lowY},
        {highX, lowY + radius}, {highX, highY - radius},
        {highX - radius, highY}, {lowX + radius, highY},
        {lowX, highY - radius}, {lowX, lowY + radius}
    }};
    const std::array<gp_Pnt2d, 4> centers {{
        {highX - radius, lowY + radius}, {highX - radius, highY - radius},
        {lowX + radius, highY - radius}, {lowX + radius, lowY + radius}
    }};
    const double position = gp_Vec(basis.origin, station.origin).Dot(basis.normal);
    const auto origin = basis.pointAt({lowX, lowY}).Translated(basis.normal * position);
    RoundedLoftProfile profile{{{origin, basis.x, basis.y, basis.normal}, width, depth, radius}, {}, position};
    std::array<bool, 8> present{};
    for (size_t index = 0; index < station.count; ++index) {
        const auto &curve = station.curves[index];
        const bool arc = curve.kind == MCG_ARC;
        const auto pointAt = [&](double angle) {
            return MCGPoint2{curve.center.x + curve.radius * std::cos(angle),
                             curve.center.y + curve.radius * std::sin(angle)};
        };
        const auto start = project(arc ? pointAt(curve.startAngle) : curve.start);
        const auto end = project(arc ? pointAt(curve.startAngle + curve.sweep) : curve.end);
        bool matched = false;
        for (size_t side = 0; side < 4; ++side) {
            const auto slot = 2 * side + (arc ? 1 : 0);
            if (arc && !near(project(curve.center), centers[side])) { continue; }
            if (!matches(start, end, tangencies[slot], tangencies[(slot + 1) % tangencies.size()])) { continue; }
            if (present[slot]) { return std::nullopt; }
            const auto entity = profileKey(curve);
            const auto source = entity.empty() ? "slot/" + std::to_string(slot) : "curve/" + entity;
            profile.sourceKeys[slot] = subshapeKey("history", "loft-rounded-section-edge",
                                                  {"section/" + std::string(station.id), source});
            matched = present[slot] = true;
            break;
        }
        if (!matched) { return std::nullopt; }
    }
    return profile;
}

TopoDS_Face roundedLoftCap(const RoundedLoftLoop &outer, const RoundedLoftLoop *inner) {
    const auto rim = outer.wire();
    if (rim.IsNull()) { return {}; }
    BRepBuilderAPI_MakeFace cap(gp_Pln(outer.plane.origin, gp_Dir(outer.plane.normal)), rim, true);
    if (!cap.IsDone()) { return {}; }
    if (inner) {
        auto opening = inner->wire();
        if (opening.IsNull()) { return {}; }
        opening.Reverse();
        cap.Add(opening);
    }
    return cap.IsDone() ? cap.Face() : TopoDS_Face{};
}

MCGStatus loftRoundedBody(const std::vector<LoftSection> &stations, bool hasCircles,
                          double thickness, const char *seed, MCGShape **out) {
    // Mixed stations need a persistent correspondence for the unnamed circular
    // quarters. Anchor to the same rounded sketch and side in either order.
    const auto *anchor = &stations.front();
    if (hasCircles) {
        anchor = nullptr;
        for (const auto &station : stations) {
            if (station.count == 8 && (!anchor || std::strcmp(station.id, anchor->id) < 0)) { anchor = &station; }
        }
    }
    auto basis = roundedLoftBasis(*anchor);
    if (hasCircles) { basis = loftTransitionBasis(*anchor, basis); }
    if (!basis) {
        return status(MCG_UNSUPPORTED_TOPOLOGY, "Use four straight sides and four tangent quarter-circle corners.",
                      MCG_INPUT_PROFILE, static_cast<size_t>(anchor - stations.data()) + 1);
    }
    const bool hollow = thickness > 0;
    std::vector<RoundedLoftProfile> profiles;
    std::vector<RoundedLoftLoop> openings;
    for (size_t index = 0; index < stations.size(); ++index) {
        const auto &station = stations[index];
        const auto section = station.count == 1 ? roundedLoftCircle(station, *basis) : roundedLoftProfile(station, *basis);
        if (!section) {
            return status(MCG_UNSUPPORTED_TOPOLOGY,
                          station.count == 1 ? "Draw one complete circle for this round loft section."
                              : "Use four straight sides aligned with the other sections and four equal tangent quarter-circle corners.",
                          MCG_INPUT_PROFILE, index + 1);
        }
        profiles.push_back(*section);
        if (hollow) {
            const auto inner = section->outer.inset(thickness);
            if (!loftOpeningFits(std::min({inner.width, inner.depth, inner.radius}))) {
                return collapsedLoftOpening(index);
            }
            openings.push_back(inner);
        }
    }
    const auto start = roundedLoftCap(profiles.front().outer, hollow ? &openings.front() : nullptr);
    const auto end = roundedLoftCap(profiles.back().outer, hollow ? &openings.back() : nullptr);
    if (start.IsNull() || end.IsNull()) {
        return status(MCG_INVALID_SHAPE, "OCCT could not build the cap at this loft section.",
                      MCG_INPUT_PROFILE, start.IsNull() ? 1 : stations.size());
    }
    std::vector<AnalyticBoundaryFace> faces{{start, loftCapKey(seed, stations.front()), 0},
                                            {end, loftCapKey(seed, stations.back()), 1}};
    const auto area = [&](double width, double depth, double radius) {
        const double corners = 4 - fullCircle / 2;
        if (hollow) {
            // Evaluate the area difference directly to keep small insets precise.
            return thickness * (2 * (width + depth - 2 * thickness) - corners * (2 * radius - thickness));
        }
        return width * depth - corners * radius * radius;
    };
    const gp_Dir normal(basis->normal);
    double volume = 0;
    for (size_t index = 1; index < profiles.size(); ++index) {
        const auto &previous = profiles[index - 1], &next = profiles[index];
        const bool ascending = previous.position < next.position;
        const double height = std::abs(next.position - previous.position);
        const auto wall = [&](const RoundedLoftLoop &first, const RoundedLoftLoop &last, size_t slot) -> TopoDS_Face {
            const auto &a = ascending ? first : last, &b = ascending ? last : first;
            const auto side = slot / 2;
            if (slot % 2) { return loftTransitionWall(a.corner(side), b.corner(side), side, height, normal); }
            const auto firstEdge = a.side(side), lastEdge = b.side(side);
            if (a.circular || b.circular) {
                // A straight side reaches one tangency on the circular rim.
                auto wire = a.circular
                    ? BRepBuilderAPI_MakePolygon(firstEdge[0], lastEdge[1], lastEdge[0], true)
                    : BRepBuilderAPI_MakePolygon(firstEdge[0], firstEdge[1], lastEdge[0], true);
                if (!wire.IsDone()) { return {}; }
                BRepBuilderAPI_MakeFace face(wire.Wire(), true);
                return face.IsDone() ? face.Face() : TopoDS_Face{};
            }
            return loftQuadrilateral({firstEdge[0], firstEdge[1], lastEdge[1], lastEdge[0]});
        };
        for (size_t slot = 0; slot < previous.sourceKeys.size(); ++slot) {
            if (slot % 2 == 0 && previous.outer.circular && next.outer.circular) { continue; }
            const auto outside = wall(previous.outer, next.outer, slot);
            if (outside.IsNull()) {
                return status(MCG_INVALID_SHAPE, "OCCT could not build a rounded wall to this loft section.",
                              MCG_INPUT_PROFILE, index + 1);
            }
            const auto key = subshapeKey("history", "loft-rounded-wall", {seed, previous.sourceKeys[slot], next.sourceKeys[slot]});
            faces.push_back({outside, key});
            if (hollow) {
                auto inside = wall(openings[index - 1], openings[index], slot);
                if (inside.IsNull()) {
                    return status(MCG_INVALID_SHAPE, "OCCT could not build the inner wall to this loft section.",
                                  MCG_INPUT_PROFILE, index + 1);
                }
                inside.Reverse();
                faces.push_back({inside, loftInsideWallKey(key)});
            }
        }
        const auto &a = previous.outer, &b = next.outer;
        // Width, depth and radius interpolate linearly, so the area is quadratic.
        const double middle = area((a.width + b.width) / 2, (a.depth + b.depth) / 2, (a.radius + b.radius) / 2);
        volume += height * (area(a.width, a.depth, a.radius) + 4 * middle + area(b.width, b.depth, b.radius)) / 6;
    }
    return finishAnalyticBody(faces, volume, "loft", seed, out, tolerance, 1e-6, true);
}

MCGStatus loftSections(const MCGCurve *curves, size_t curveCount, const MCGLoftSection *sections,
                       size_t sectionCount, std::optional<double> requestedThickness, const char *seed, MCGShape **out) {
    if (!out) { return status(MCG_INVALID_INPUT, "A solid output is required."); }
    *out = nullptr;
    if (requestedThickness && !dimension(*requestedThickness)) {
        return status(MCG_INVALID_INPUT, "Enter a loft wall thickness from 0.001 to 100,000 mm.", MCG_INPUT_AMOUNT);
    }
    if (!curves || !sections || sectionCount < 2 || sectionCount > 8) {
        return status(MCG_MISSING_INPUT, "Choose 2–8 sketch sections for Loft.", MCG_INPUT_PROFILE);
    }
    if (!seed || !*seed) { return status(MCG_INVALID_INPUT, "A valid loft feature identifier is required."); }
    return guarded([&] {
        bool hasRectangles = false, hasCircles = false, hasRounded = false;
        Strings ids;
        size_t consumed = 0;
        std::vector<LoftSection> stations;
        stations.reserve(sectionCount);
        for (size_t i = 0; i < sectionCount; ++i) {
            const auto &input = sections[i];
            if (!input.id || !*input.id || !ids.insert(input.id).second) {
                return status(MCG_INVALID_INPUT, "Choose a distinct sketch for each loft section.", MCG_INPUT_PROFILE, i + 1);
            }
            if ((input.count != 1 && input.count != 4 && input.count != 8) || input.count > curveCount - consumed) {
                return status(MCG_UNSUPPORTED_TOPOLOGY, "Use one circle, rectangle, or rounded rectangle per loft section.",
                              MCG_INPUT_PROFILE, i + 1);
            }
            if ((input.count == 8 && hasRectangles) || (input.count == 4 && hasRounded)) {
                return status(MCG_UNSUPPORTED_TOPOLOGY, "Use either sharp or rounded rectangles throughout this loft.",
                              MCG_INPUT_PROFILE, i + 1);
            }
            hasRectangles |= input.count == 4;
            hasCircles |= input.count == 1;
            hasRounded |= input.count == 8;
            LoftSection station{{}, input.id, curves + consumed, input.count};
            if (!readSketchPlane(station, input.frame)) {
                return status(MCG_INVALID_INPUT, "Choose a valid sketch plane for the loft section.", MCG_INPUT_PROFILE, i + 1);
            }
            if (i) {
                const auto &basis = stations.front();
                if (basis.normal.CrossMagnitude(station.normal) > 1e-9) {
                    return status(MCG_UNSUPPORTED_TOPOLOGY, "Loft sections must be on parallel planes.", MCG_INPUT_PROFILE, i + 1);
                }
                station.position = gp_Vec(basis.origin, station.origin).Dot(basis.normal);
                const auto step = station.position - stations.back().position;
                if (std::abs(step) < 0.001) {
                    return status(MCG_INVALID_INPUT, "Space neighboring loft planes at least 0.001 mm apart.",
                                  MCG_INPUT_PROFILE, i + 1);
                }
                if (i > 1 && (step > 0) != (stations[1].position > 0)) {
                    return status(MCG_INVALID_INPUT, "Order loft sections consecutively from the first plane to the last.",
                                  MCG_INPUT_PROFILE, i + 1);
                }
            }
            stations.push_back(station);
            consumed += input.count;
        }
        if (consumed != curveCount) {
            return status(MCG_INVALID_INPUT, "Each loft profile must belong to a section.", MCG_INPUT_PROFILE);
        }
        const double thickness = requestedThickness.value_or(0);
        if (hasRounded) { return loftRoundedBody(stations, hasCircles, thickness, seed, out); }
        if (hasRectangles && hasCircles) { return loftMixedBody(stations, thickness, seed, out); }
        if (hasRectangles) { return loftRectangularBody(stations, thickness, seed, out); }
        const auto &first = stations.front(), &last = stations.back();
        const auto startKey = loftCapKey(seed, first);
        const auto endKey = loftCapKey(seed, last);
        std::vector<AnalyticBoundaryFace> faces;
        const gp_Dir direction(first.normal * (last.position > 0 ? 1 : -1));
        const gp_Dir seam(first.x);
        std::vector<gp_Ax2> circles;
        circles.reserve(stations.size());
        for (size_t i = 0; i < stations.size(); ++i) {
            const auto &station = stations[i];
            const auto &circle = *station.curves;
            if (circle.kind != MCG_CIRCLE || !localProfilePoint(circle.center)
                || !(circle.radius >= 0.001 && circle.radius <= 100000)) {
                return status(MCG_UNSUPPORTED_TOPOLOGY, "Draw one complete circle for each round loft section.",
                              MCG_INPUT_PROFILE, i + 1);
            }
            if (requestedThickness && !loftOpeningFits(circle.radius - thickness)) { return collapsedLoftOpening(i); }
            const auto actual = station.pointAt(circle.center);
            // Align near-parallel input frames to the first section's normal and
            // seam so matching rim angles share the same generator direction.
            const double correction = station.position - gp_Vec(first.origin, actual).Dot(first.normal);
            const auto center = actual.Translated(first.normal * correction);
            circles.emplace_back(center, direction, seam);
        }
        double volume = 0;
        for (size_t i = 1; i < stations.size(); ++i) {
            const auto &previous = stations[i - 1], &next = stations[i];
            const double a = previous.curves->radius, b = next.curves->radius;
            const double height = std::abs(next.position - previous.position);
            const auto &start = circles[i - 1], &end = circles[i];
            const auto shift = gp_Vec(start.Location(), end.Location()) - gp_Vec(direction) * height;
            const bool straight = shift.Magnitude() <= Precision::Confusion();
            const auto makeWall = [&](double firstRadius, double lastRadius) {
                return straight ? loftRoundWall(start, firstRadius, lastRadius, height)
                                : loftEccentricWall(start, end, firstRadius, lastRadius);
            };
            const auto wall = makeWall(a, b);
            if (wall.IsNull()) {
                return status(MCG_INVALID_SHAPE, "OCCT could not build a ruled wall between these loft sections.",
                              MCG_INPUT_PROFILE, i + 1);
            }
            const auto wallKey = subshapeKey("history", "loft-wall", {seed, previous.id, next.id});
            faces.push_back({wall, wallKey});
            if (requestedThickness) {
                auto inside = makeWall(a - thickness, b - thickness);
                if (inside.IsNull()) {
                    return status(MCG_INVALID_SHAPE, "OCCT could not build the inner wall to this loft section.",
                                  MCG_INPUT_PROFILE, i + 1);
                }
                inside.Reverse();
                faces.push_back({inside, loftInsideWallKey(wallKey)});
                volume += (fullCircle / 2) * height * thickness * (a + b - thickness);
            } else {
                volume += (fullCircle / 2) * height * (a * a + a * b + b * b) / 3;
            }
            if (i == 1) { faces.push_back({roundSectionCap(start, a, requestedThickness ? a - thickness : 0), startKey, 0}); }
            if (i == stations.size() - 1) {
                faces.push_back({roundSectionCap(end, b, requestedThickness ? b - thickness : 0), endKey, 1});
            }
        }
        return finishAnalyticBody(faces, volume, "loft", seed, out);
    });
}
}

MCGStatus mcg_loft(const MCGCurve *curves, size_t curveCount, const MCGLoftSection *sections,
                   size_t sectionCount, const char *seed, MCGShape **out) {
    return loftSections(curves, curveCount, sections, sectionCount, std::nullopt, seed, out);
}

MCGStatus mcg_loft_hollow(const MCGCurve *curves, size_t curveCount, const MCGLoftSection *sections,
                          size_t sectionCount, double wallThickness, const char *seed, MCGShape **out) {
    return loftSections(curves, curveCount, sections, sectionCount, wallThickness, seed, out);
}

namespace {
constexpr double sweepAngularTolerance = 1e-6;
constexpr double sweepSewingTolerance = 3 * tolerance;
constexpr double splineSweepTolerance = 3e-8;
constexpr size_t maximumSweepSegments = 16;

enum class SweepSectionKind { circle, rectangle, roundedRectangle };

const char *sweepBendMessage(SweepSectionKind kind) {
    switch (kind) {
        case SweepSectionKind::circle: return "Use a circle smaller than every bend radius.";
        case SweepSectionKind::rectangle: return "Make the rectangle narrower across the path to clear every bend.";
        case SweepSectionKind::roundedRectangle: return "Make the rounded section narrower across the path to clear every bend.";
    }
}

struct SweepCubic {
    std::array<gp_Pnt, 4> poles;

    std::array<gp_Vec, 3> derivativePoles() const {
        return {gp_Vec(poles[0], poles[1]), gp_Vec(poles[1], poles[2]), gp_Vec(poles[2], poles[3])};
    }

    std::pair<SweepCubic, SweepCubic> split() const {
        const auto midpoint = [](const gp_Pnt &a, const gp_Pnt &b) { return a.Translated(gp_Vec(a, b) * 0.5); };
        const auto ab = midpoint(poles[0], poles[1]), bc = midpoint(poles[1], poles[2]);
        const auto cd = midpoint(poles[2], poles[3]), abc = midpoint(ab, bc), bcd = midpoint(bc, cd);
        const auto middle = midpoint(abc, bcd);
        return {{{poles[0], ab, abc, middle}}, {{middle, bcd, cd, poles[3]}}};
    }

    occ::handle<Geom_BezierCurve> localCurve() const {
        NCollection_Array1<gp_Pnt> local(1, 4);
        for (size_t i = 0; i < poles.size(); ++i) {
            local.SetValue(static_cast<int>(i + 1), gp_Pnt(gp_Vec(poles[0], poles[i]).XYZ()));
        }
        return new Geom_BezierCurve(local);
    }

    double curvatureBound() const {
        const gp_Vec chord(poles[0], poles[3]);
        if (chord.SquareMagnitude() == 0) { return std::numeric_limits<double>::infinity(); }
        const auto axis = chord.Normalized();
        const auto q = derivativePoles();
        const double speed = std::min({q[0].Dot(axis), q[1].Dot(axis), q[2].Dot(axis)});
        if (speed <= 0) { return std::numeric_limits<double>::infinity(); }
        const std::array<gp_Vec, 2> a{q[1] - q[0], q[2] - q[1]};
        double cross = 0;
        for (const auto &first : q) {
            for (const auto &second : a) { cross = std::max(cross, first.CrossMagnitude(second)); }
        }
        // A Bernstein curve lies in its control hull. The chord-axis
        // derivative gives a lower speed, and the bilinear cross product is
        // bounded by the largest cross product of the two derivative hulls.
        return (2.0 / 3.0) * cross / (speed * speed * speed);
    }

    double lengthBound() const {
        return poles[0].Distance(poles[1]) + poles[1].Distance(poles[2]) + poles[2].Distance(poles[3]);
    }

    bool hasTightEndpoint(double radius) const {
        const auto q = derivativePoles();
        const auto tooTight = [radius](const gp_Vec &velocity, const gp_Vec &acceleration) {
            const auto speed = velocity.Magnitude();
            return speed > 0 && (2.0 / 3.0) * radius * velocity.CrossMagnitude(acceleration) >= speed * speed * speed;
        };
        return tooTight(q[0], q[1] - q[0]) || tooTight(q[2], q[2] - q[1]);
    }
};

struct SweepPathSegment {
    gp_Pnt start, end;
    gp_Vec startTangent, endTangent;
    std::optional<gp_Ax2> arc;
    std::optional<SweepCubic> spline;
    double length = 0, bendRadius = 0, turn = 0;
    std::string id;

    gp_Pnt pointAt(double parameter) const {
        if (!arc) { return start.Translated(startTangent * (length * parameter)); }
        const auto angle = turn * parameter;
        return arc->Location().Translated(gp_Vec(arc->XDirection()) * (bendRadius * std::cos(angle))
                                          + gp_Vec(arc->YDirection()) * (bendRadius * std::sin(angle)));
    }

    gp_Vec tangentAt(double parameter) const {
        if (!arc) { return startTangent; }
        const auto angle = turn * parameter;
        return gp_Vec(arc->YDirection()) * std::cos(angle) - gp_Vec(arc->XDirection()) * std::sin(angle);
    }
};

MCGStatus readSweepSegment(const MCGCurve &curve, const SketchPlaneGeometry &plane, const gp_Pnt &previous,
                           double sectionRadius, SweepSectionKind kind, size_t index, SweepPathSegment &segment) {
    segment.id.assign(curve.entity, strnlen(curve.entity, sizeof(curve.entity)));
    if (segment.id.empty()) {
        return status(MCG_MISSING_INPUT, "Replace the missing path segment.", MCG_INPUT_PATH, index + 1);
    }
    if (curve.kind == MCG_CIRCLE && localProfilePoint(curve.center) && dimension(curve.radius)) {
        if (!(curve.radius - sectionRadius > tolerance)) {
            return status(MCG_INVALID_INPUT, sweepBendMessage(kind), MCG_INPUT_PROFILE);
        }
        const auto center = plane.pointAt(curve.center);
        const gp_Vec sectionOffset(center, previous);
        const auto projected = sectionOffset - plane.normal * sectionOffset.Dot(plane.normal);
        if (projected.Magnitude() <= Precision::Confusion()) {
            return status(MCG_INVALID_INPUT, "Center the section on the circular path.", MCG_INPUT_PROFILE);
        }
        const auto radial = projected.Normalized();
        segment.start = segment.end = center.Translated(radial * curve.radius);
        segment.arc = gp_Ax2(center, gp_Dir(plane.normal), gp_Dir(radial));
        segment.startTangent = segment.endTangent = plane.normal.Crossed(radial);
        segment.length = fullCircle * curve.radius;
        segment.bendRadius = curve.radius;
        segment.turn = fullCircle;
        return status();
    }
    if (curve.kind == MCG_LINE && localProfilePoint(curve.start) && localProfilePoint(curve.end)
        && supportedSketchLine(curve.start, curve.end)) {
        segment.start = plane.pointAt(curve.start);
        segment.end = plane.pointAt(curve.end);
        if (previous.Distance(segment.end) < previous.Distance(segment.start)) {
            std::swap(segment.start, segment.end);
        }
        const gp_Vec travel(segment.start, segment.end);
        segment.length = travel.Magnitude();
        if (segment.length > Precision::Confusion()) {
            segment.startTangent = segment.endTangent = travel / segment.length;
            return status();
        }
    } else if (curve.kind == MCG_SPLINE) {
        const auto points = splinePoles(curve);
        if (!std::all_of(points.begin(), points.end(), localProfilePoint)
            || !supportedSketchLine(curve.start, curve.end)) {
            return status(MCG_INVALID_INPUT, "Use a spline with distinct, in-range endpoints and controls.",
                          MCG_INPUT_PATH, index + 1);
        }
        auto &spline = segment.spline.emplace(SweepCubic{});
        std::transform(points.begin(), points.end(), spline.poles.begin(),
                       [&](MCGPoint2 point) { return plane.pointAt(point); });
        if (previous.Distance(spline.poles.back()) < previous.Distance(spline.poles.front())) {
            std::reverse(spline.poles.begin(), spline.poles.end());
        }
        segment.start = spline.poles.front();
        segment.end = spline.poles.back();
        const auto tangents = spline.derivativePoles();
        if (tangents.front().Magnitude() <= Precision::Confusion() || tangents.back().Magnitude() <= Precision::Confusion()) {
            return status(MCG_UNSUPPORTED_TOPOLOGY, "Move the spline controls away from the path endpoints.",
                          MCG_INPUT_PATH, index + 1);
        }
        try {
            // Reject an interior cusp or self-contact before diagnosing any
            // regular bend for which a smaller circle could succeed.
            (void)profileCurve(curve);
        } catch (const ProfileError &error) {
            return status(MCG_UNSUPPORTED_TOPOLOGY, error.what(), MCG_INPUT_PATH, index + 1);
        }
        segment.startTangent = tangents.front().Normalized();
        segment.endTangent = tangents.back().Normalized();
        const auto edge = BRepBuilderAPI_MakeEdge(spline.localCurve()).Edge();
        segment.length = GCPnts_AbscissaPoint::Length(BRepAdaptor_Curve(edge), 1e-10);
        if (!std::isfinite(segment.length) || segment.length < 0.001) {
            return status(MCG_INVALID_INPUT, "Use a spline with a measurable length.", MCG_INPUT_PATH, index + 1);
        }
        return status();
    } else if (curve.kind == MCG_ARC && localProfilePoint(curve.center) && dimension(curve.radius)
               && std::isfinite(curve.startAngle)) {
        const double turn = std::abs(curve.sweep);
        if (!(turn < fullCircle / 2 && turn * curve.radius >= 0.001)) {
            return status(MCG_UNSUPPORTED_TOPOLOGY, "Use nonzero path arcs shorter than 180°.", MCG_INPUT_PATH, index + 1);
        }
        if (!(curve.radius - sectionRadius > tolerance)) {
            return status(MCG_INVALID_INPUT, sweepBendMessage(kind), MCG_INPUT_PROFILE);
        }
        const auto center = plane.pointAt(curve.center);
        auto firstRadial = plane.x * std::cos(curve.startAngle) + plane.y * std::sin(curve.startAngle);
        auto lastRadial = firstRadial * std::cos(curve.sweep)
            + plane.normal.Crossed(firstRadial) * std::sin(curve.sweep);
        segment.start = center.Translated(firstRadial * curve.radius);
        segment.end = center.Translated(lastRadial * curve.radius);
        auto direction = plane.normal * std::copysign(1.0, curve.sweep);
        if (previous.Distance(segment.end) < previous.Distance(segment.start)) {
            std::swap(segment.start, segment.end);
            std::swap(firstRadial, lastRadial);
            direction.Reverse();
        }
        segment.arc = gp_Ax2(center, gp_Dir(direction), gp_Dir(firstRadial));
        segment.startTangent = direction.Crossed(firstRadial);
        segment.endTangent = direction.Crossed(lastRadial);
        segment.length = turn * curve.radius;
        segment.bendRadius = curve.radius;
        segment.turn = turn;
        return status();
    }
    return status(MCG_UNSUPPORTED_TOPOLOGY, "Use one circle or nonzero lines, circular arcs, and splines in the path.",
                  MCG_INPUT_PATH, index + 1);
}

struct SweepStrip {
    TopoDS_Wire boundary;
    TopoDS_Face face;
    Bnd_Box bounds;
};

SweepStrip sweepStrip(const SweepPathSegment &segment, const gp_Vec &normal, double radius) {
    TopoDS_Wire boundary;
    gp_Dir faceNormal(normal);
    if (segment.arc) {
        const auto &axis = *segment.arc;
        const double smallRadius = segment.bendRadius - radius, largeRadius = segment.bendRadius + radius;
        const auto inner = BRepBuilderAPI_MakeEdge(gp_Circ(axis, smallRadius), 0, segment.turn).Edge();
        const auto outer = BRepBuilderAPI_MakeEdge(gp_Circ(axis, largeRadius), 0, segment.turn).Edge();
        const auto startRadial = gp_Vec(axis.XDirection()) * radius;
        const auto endRadial = segment.endTangent.Crossed(gp_Vec(axis.Direction())) * radius;
        const auto start = BRepBuilderAPI_MakeEdge(segment.start.Translated(-startRadial),
                                                   segment.start.Translated(startRadial)).Edge();
        const auto end = BRepBuilderAPI_MakeEdge(segment.end.Translated(endRadial),
                                                 segment.end.Translated(-endRadial)).Edge();
        boundary = BRepBuilderAPI_MakeWire(outer, end, TopoDS::Edge(inner.Reversed()), start).Wire();
        faceNormal = axis.Direction();
    } else {
        const auto halfWidth = segment.startTangent.Crossed(normal) * radius;
        boundary = BRepBuilderAPI_MakePolygon(segment.start.Translated(halfWidth), segment.end.Translated(halfWidth),
                                               segment.end.Translated(-halfWidth), segment.start.Translated(-halfWidth),
                                               true).Wire();
    }
    SweepStrip strip{boundary, BRepBuilderAPI_MakeFace(gp_Pln(segment.start, faceNormal), boundary, true).Face(), {}};
    BRepBndLib::AddOptimal(boundary, strip.bounds, false, true);
    strip.bounds.Enlarge(sweepSewingTolerance);
    return strip;
}

MCGStatus sweepClearance(const std::vector<SweepPathSegment> &segments, const gp_Vec &normal, double radius,
                         SweepSectionKind kind, bool closed) {
    if (segments.size() < 3) { return status(); }
    std::vector<SweepStrip> strips;
    strips.reserve(segments.size());
    for (const auto &segment : segments) { strips.push_back(sweepStrip(segment, normal, radius)); }
    for (size_t i = 2; i < strips.size(); ++i) {
        for (size_t j = 0; j + 1 < i; ++j) {
            if (closed && j == 0 && i + 1 == strips.size()) { continue; }
            const auto &left = strips[j], &right = strips[i];
            if (left.bounds.IsOut(right.bounds)) { continue; }
            // Neighboring segments lie on opposite sides of the tangent section
            // plane. For other pairs, each filled tube projects onto this strip
            // in the common path plane, so disjoint strips prove clearance.
            const BRepExtrema_DistShapeShape closest(left.boundary, right.boundary, Precision::Confusion());
            if (!closest.IsDone() || closest.NbSolution() < 1) {
                return status(MCG_KERNEL_ERROR, "OCCT could not verify clearance between path segments.", MCG_INPUT_PATH, i + 1);
            }
            if (closest.Value() <= sweepSewingTolerance
                || BRepClass_FaceClassifier(left.face, segments[i].pointAt(0.5), tolerance).State() != TopAbs_OUT
                || BRepClass_FaceClassifier(right.face, segments[j].pointAt(0.5), tolerance).State() != TopAbs_OUT) {
                char message[180];
                const auto size = kind == SweepSectionKind::circle ? "circle"
                    : kind == SweepSectionKind::rectangle ? "rectangle width" : "rounded section width";
                std::snprintf(message, sizeof(message),
                              "Sweep may intersect itself between path segments %zu and %zu. Reduce the %s or separate the path.",
                              j + 1, i + 1, size);
                return status(MCG_INVALID_SHAPE, message, MCG_INPUT_PATH, i + 1);
            }
        }
    }
    return status();
}

struct SweepSpan {
    size_t segment;
    std::optional<SweepCubic> spline;
    double first = 0, last = 1;
    double curvature = 0, turning = 0;

    std::pair<SweepSpan, SweepSpan> split() const {
        auto left = *this, right = *this;
        left.last = right.first = (first + last) / 2;
        if (spline) {
            const auto [a, b] = spline->split();
            left.spline = a;
            right.spline = b;
            left.turning = curvature * a.lengthBound();
            right.turning = curvature * b.lengthBound();
        } else {
            left.turning = right.turning = turning / 2;
        }
        return {left, right};
    }

    gp_Vec tangent(const SweepPathSegment &path) const {
        if (!spline) { return path.tangentAt((first + last) / 2); }
        const auto q = spline->derivativePoles();
        return (q[0] + 2 * q[1] + q[2]).Normalized();
    }

    std::pair<double, double> projection(const SweepPathSegment &path, const gp_Vec &normal,
                                         const gp_Pnt &origin, const gp_Vec &axis, double radius) const {
        double low = std::numeric_limits<double>::infinity(), high = -low;
        const auto include = [&](const gp_Pnt &point) {
            const double coordinate = gp_Vec(origin, point).Dot(axis);
            low = std::min(coordinate, low);
            high = std::max(coordinate, high);
        };
        double sagitta = 0;
        if (spline) {
            for (const auto &pole : spline->poles) { include(pole); }
        } else {
            include(path.pointAt(first));
            include(path.pointAt(last));
            if (path.arc) {
                const auto half = std::sin(turning / 4);
                sagitta = 2 * path.bendRadius * half * half;
            }
        }
        // Each circular section projects into a line along this normal. A
        // unit normal can move by no more than the chord of its turning arc.
        const double wander = 2 * std::sin(std::min(fullCircle / 2, turning) / 2);
        const double width = radius * std::min(1.0, std::abs(tangent(path).Crossed(normal).Dot(axis)) + wander);
        return {low - sagitta - width, high + sagitta + width};
    }
};

enum class SweepSpanCheck { good, tight, unproven };

SweepSpanCheck collectSweepSpans(const SweepSpan &current, double radius, size_t depth,
                                size_t &checks, std::vector<SweepSpan> &spans) {
    auto span = current;
    if (span.spline) {
        span.curvature = span.spline->curvatureBound();
        span.turning = span.curvature * span.spline->lengthBound();
    }
    if (span.curvature * radius < 1 && span.turning <= fullCircle / 16) {
        spans.push_back(span);
        return SweepSpanCheck::good;
    }
    if ((span.spline && span.spline->hasTightEndpoint(radius)) || (!span.spline && span.curvature * radius >= 1)) {
        return SweepSpanCheck::tight;
    }
    if (++checks > 4096 || depth == 20) { return SweepSpanCheck::unproven; }
    const auto [left, right] = span.split();
    const auto result = collectSweepSpans(left, radius, depth + 1, checks, spans);
    return result == SweepSpanCheck::good ? collectSweepSpans(right, radius, depth + 1, checks, spans) : result;
}

bool separatedSweepSpans(const SweepSpan &left, const SweepSpan &right, const std::vector<SweepPathSegment> &path,
                         const gp_Vec &normal, double radius, size_t depth, size_t &checks) {
    const auto &a = path[left.segment], &b = path[right.segment];
    const auto aTangent = left.tangent(a), bTangent = right.tangent(b);
    const auto &origin = left.spline ? left.spline->poles[0] : a.start;
    for (const auto &axis : {aTangent, aTangent.Crossed(normal), bTangent, bTangent.Crossed(normal)}) {
        const auto [lowA, highA] = left.projection(a, normal, origin, axis, radius);
        const auto [lowB, highB] = right.projection(b, normal, origin, axis, radius);
        if (highA < lowB || highB < lowA) { return true; }
    }
    if (++checks > 4096 || depth == 32) { return false; }
    const auto size = [](const SweepSpan &span, const SweepPathSegment &segment) {
        return span.spline ? span.spline->lengthBound() : segment.length * (span.last - span.first);
    };
    if (size(left, a) > size(right, b)) {
        const auto [before, after] = left.split();
        return separatedSweepSpans(before, right, path, normal, radius, depth + 1, checks)
            && separatedSweepSpans(after, right, path, normal, radius, depth + 1, checks);
    }
    const auto [before, after] = right.split();
    return separatedSweepSpans(left, before, path, normal, radius, depth + 1, checks)
        && separatedSweepSpans(left, after, path, normal, radius, depth + 1, checks);
}

MCGStatus splineSweepClearance(const std::vector<SweepPathSegment> &segments,
                               const gp_Vec &normal, double radius, SweepSectionKind kind, bool closed) {
    // Leave room for the pipe surface approximation and the sewn rim.
    const double limit = radius + sweepSewingTolerance;
    std::vector<SweepSpan> spans;
    size_t checks = 0;
    for (size_t i = 0; i < segments.size(); ++i) {
        const auto &segment = segments[i];
        const double curvature = segment.arc ? 1 / segment.bendRadius : 0;
        switch (collectSweepSpans({i, segment.spline, 0, 1, curvature, segment.turn}, limit, 0, checks, spans)) {
        case SweepSpanCheck::tight:
            return status(MCG_INVALID_INPUT, sweepBendMessage(kind), MCG_INPUT_PROFILE);
        case SweepSpanCheck::unproven:
            return status(MCG_UNSUPPORTED_TOPOLOGY, "Use a smooth spline without cusps or tightly folded spans.",
                          MCG_INPUT_PATH, i + 1);
        case SweepSpanCheck::good:
            break;
        }
    }
    // If every tangent has positive projection onto one axis, all offsets
    // are monotone along it because radius times curvature is below one.
    // At fixed projected position the normal offsets are strictly ordered.
    if (!closed) {
        const auto axis = gp_Vec(segments.front().start, segments.back().end).Normalized();
        const bool monotone = std::all_of(spans.begin(), spans.end(), [&](const SweepSpan &span) {
            if (span.spline) {
                const auto tangents = span.spline->derivativePoles();
                return std::all_of(tangents.begin(), tangents.end(), [&](const gp_Vec &v) { return v.Dot(axis) > 0; });
            }
            const auto &segment = segments[span.segment];
            return segment.tangentAt(span.first).Dot(axis) > 0 && segment.tangentAt(span.last).Dot(axis) > 0;
        });
        if (monotone) { return status(); }
    }
    double totalTurning = 0;
    if (closed) {
        for (const auto &span : spans) { totalTurning += span.turning; }
    }
    for (size_t i = 0; i < spans.size(); ++i) {
        auto turning = spans[i].turning;
        for (size_t j = i + 1; j < spans.size(); ++j) {
            turning += spans[j].turning;
            // Within a right angle of total turning, integrating the tangent
            // separates each pair of normal sections by the curvature bound.
            if (turning <= fullCircle / 4 - sweepAngularTolerance) { continue; }
            // The same local proof applies to the other direction through
            // the closing joint. Count both end spans in that bound as well.
            if (closed && totalTurning - turning + spans[i].turning + spans[j].turning
                          <= fullCircle / 4 - sweepAngularTolerance) { continue; }
            if (!separatedSweepSpans(spans[i], spans[j], segments, normal, limit, 0, checks)) {
                return status(MCG_INVALID_SHAPE,
                              kind == SweepSectionKind::circle
                                  ? "The sweep may intersect itself. Use a smaller circle or separate the path spans."
                                  : kind == SweepSectionKind::rectangle
                                  ? "The sweep may intersect itself. Use a narrower rectangle or separate the path spans."
                                  : "The sweep may intersect itself. Use a narrower rounded section or separate the path spans.",
                              MCG_INPUT_PATH, spans[j].segment + 1);
            }
        }
    }
    return status();
}

struct SweepRouteGeometry {
    std::vector<SweepPathSegment> segments;
    double length = 0, rimDrift = 0;
    bool usesSpline = false;
    bool closed = false;
};

MCGStatus readSweepRoute(const MCGCurve *path, size_t pathCount, const SketchPlaneGeometry &pathPlane,
                         const gp_Pnt &center, const gp_Vec &sectionNormal, double halfWidth, double rimExtent,
                         SweepSectionKind kind, SweepRouteGeometry &route) {
    auto &segments = route.segments;
    segments.reserve(pathCount);
    Strings pathIDs;
    for (size_t i = 0; i < pathCount; ++i) {
        if (path[i].kind == MCG_CIRCLE && pathCount != 1) {
            return status(MCG_UNSUPPORTED_TOPOLOGY, "Use a complete circle as the whole sweep path.", MCG_INPUT_PATH, i + 1);
        }
        auto &segment = segments.emplace_back();
        const auto &prior = i ? segments[i - 1].end : center;
        const auto check = readSweepSegment(path[i], pathPlane, prior, halfWidth, kind, i, segment);
        if (check.code != MCG_OK) { return check; }
        if (!pathIDs.insert(segment.id).second) {
            return status(MCG_INVALID_INPUT, "Use each path segment only once.", MCG_INPUT_PATH, i + 1);
        }
        const double gap = segment.start.Distance(prior);
        if (gap > tolerance) {
            if (path[i].kind == MCG_CIRCLE) {
                return status(MCG_INVALID_INPUT, "Center the section on the circular path.", MCG_INPUT_PROFILE);
            }
            return i ? status(MCG_INVALID_INPUT, "Connect the endpoints of consecutive path segments.",
                              MCG_INPUT_PATH, i + 1)
                     : status(MCG_INVALID_INPUT, kind == SweepSectionKind::circle
                                  ? "Center the circle on an endpoint of the first path segment."
                                  : kind == SweepSectionKind::rectangle
                                  ? "Center the rectangle on an endpoint of the first path segment."
                                  : "Center the rounded rectangle on an endpoint of the first path segment.",
                              MCG_INPUT_PROFILE);
        }
        const auto &tangent = i ? segments[i - 1].endTangent : sectionNormal;
        const double misalignment = segment.startTangent.CrossMagnitude(tangent);
        if (misalignment > sweepAngularTolerance || misalignment * rimExtent > tolerance
            || (i && segment.startTangent.Dot(tangent) <= 0)) {
            return i ? status(MCG_INVALID_INPUT, "Align the tangents at this path join.", MCG_INPUT_PATH, i + 1)
                     : status(MCG_INVALID_INPUT, "Use a section plane perpendicular to the start of the path.",
                              MCG_INPUT_PROFILE);
        }
        route.length += segment.length;
        if (i) { route.rimDrift += gap + misalignment * rimExtent; }
        route.usesSpline |= segment.spline.has_value();
    }
    const auto &first = segments.front(), &last = segments.back();
    const auto closingGap = first.start.Distance(last.end);
    route.closed = closingGap <= tolerance;
    if (route.closed) {
        const auto misalignment = first.startTangent.CrossMagnitude(last.endTangent);
        if (misalignment > sweepAngularTolerance || misalignment * rimExtent > tolerance
            || first.startTangent.Dot(last.endTangent) <= 0) {
            return status(MCG_INVALID_INPUT, "Align the tangents where the path closes.", MCG_INPUT_PATH, pathCount);
        }
        route.rimDrift += closingGap + misalignment * rimExtent;
    }
    return route.usesSpline ? splineSweepClearance(segments, pathPlane.normal, halfWidth, kind, route.closed)
                            : sweepClearance(segments, pathPlane.normal, halfWidth, kind, route.closed);
}

TopoDS_Face sweepWall(const SweepPathSegment &segment, const gp_Vec &pathNormal, double radius) {
    if (segment.spline) {
        const auto edge = BRepBuilderAPI_MakeEdge(segment.spline->localCurve()).Edge();
        const auto spine = BRepBuilderAPI_MakeWire(edge).Wire();
        const gp_Ax2 frame(gp_Pnt(), gp_Dir(segment.startTangent), gp_Dir(pathNormal));
        const auto rim = BRepBuilderAPI_MakeWire(BRepBuilderAPI_MakeEdge(gp_Circ(frame, radius)).Edge()).Wire();
        BRepOffsetAPI_MakePipeShell pipe(spine);
        pipe.SetMode(gp_Dir(pathNormal));
        pipe.SetTolerance(splineSweepTolerance, splineSweepTolerance, sweepAngularTolerance);
        pipe.SetMaxSegments(100);
        pipe.SetMaxDegree(14);
        pipe.Add(rim);
        pipe.Build();
        if (!pipe.IsDone() || !(pipe.ErrorOnSurface() <= sweepSewingTolerance / 4)) { return {}; }
        TopExp_Explorer faces(pipe.Shape(), TopAbs_FACE);
        if (!faces.More()) { return {}; }
        const auto face = TopoDS::Face(faces.Current());
        faces.Next();
        if (faces.More()) { return {}; }
        gp_Trsf placement;
        placement.SetTranslation(gp_Vec(segment.start.XYZ()));
        return TopoDS::Face(face.Moved(TopLoc_Location(placement)));
    }
    if (!segment.arc) {
        const gp_Ax3 frame(gp_Ax2(segment.start, gp_Dir(segment.startTangent), gp_Dir(pathNormal)));
        return BRepBuilderAPI_MakeFace(gp_Cylinder(frame, radius), 0, fullCircle, 0, segment.length).Face();
    }
    const auto &axis = *segment.arc;
    const gp_Torus torus(gp_Ax3(axis), segment.bendRadius, radius);
    // Build the natural periodic face so OCCT shares both pairs of seam edges.
    if (segment.turn == fullCircle) { return BRepBuilderAPI_MakeFace(torus).Face(); }
    // Put the seam of every rim at the same side of the path plane.
    const double seam = std::copysign(fullCircle / 4, gp_Vec(axis.Direction()).Dot(pathNormal));
    return BRepBuilderAPI_MakeFace(torus, 0, segment.turn, seam, seam + fullCircle).Face();
}

using SweepRectangleSection = std::array<gp_Pnt2d, 4>;
using SweepRectangleRim = std::array<gp_Pnt, 4>;

SweepRectangleRim sweepRectangleRim(const SweepRectangleSection &section, const gp_Pnt &center,
                                     const gp_Vec &tangent, const gp_Vec &normal) {
    const auto transverse = tangent.Crossed(normal);
    SweepRectangleRim rim;
    std::transform(section.begin(), section.end(), rim.begin(), [&](const gp_Pnt2d &corner) {
        return center.Translated(normal * corner.X() + transverse * corner.Y());
    });
    return rim;
}

TopoDS_Face generatedSweepWall(const TopoDS_Shape &shape) {
    TopExp_Explorer faces(shape, TopAbs_FACE);
    if (!faces.More()) { return {}; }
    const auto face = TopoDS::Face(faces.Current());
    faces.Next();
    return faces.More() ? TopoDS_Face{} : face;
}

std::optional<std::array<TopoDS_Face, 4>> sweepRectangleWalls(const SweepPathSegment &segment,
                                                              const gp_Vec &pathNormal,
                                                              const SweepRectangleSection &section) {
    std::array<TopoDS_Face, 4> walls;
    if (segment.spline) {
        const auto spine = BRepBuilderAPI_MakeWire(BRepBuilderAPI_MakeEdge(segment.spline->localCurve()).Edge()).Wire();
        const auto rim = sweepRectangleRim(section, gp_Pnt(), segment.startTangent, pathNormal);
        std::array<TopoDS_Vertex, 4> vertices;
        std::array<TopoDS_Edge, 4> edges;
        BRepBuilderAPI_MakeWire profile;
        for (size_t side = 0; side < rim.size(); ++side) {
            vertices[side] = BRepBuilderAPI_MakeVertex(rim[side]).Vertex();
        }
        for (size_t side = 0; side < rim.size(); ++side) {
            edges[side] = BRepBuilderAPI_MakeEdge(vertices[side], vertices[(side + 1) % rim.size()]).Edge();
            profile.Add(edges[side]);
        }
        if (!profile.IsDone()) { return std::nullopt; }
        BRepOffsetAPI_MakePipeShell pipe(spine);
        pipe.SetMode(gp_Dir(pathNormal));
        pipe.SetTolerance(splineSweepTolerance, splineSweepTolerance, sweepAngularTolerance);
        pipe.SetMaxSegments(100);
        pipe.SetMaxDegree(14);
        pipe.Add(profile.Wire());
        pipe.Build();
        if (!pipe.IsDone() || !(pipe.ErrorOnSurface() <= sweepSewingTolerance / 4)) { return std::nullopt; }
        gp_Trsf placement;
        placement.SetTranslation(gp_Vec(segment.start.XYZ()));
        for (size_t side = 0; side < walls.size(); ++side) {
            const auto &results = pipe.Generated(edges[side]);
            if (results.Extent() != 1 || results.First().ShapeType() != TopAbs_FACE) { return std::nullopt; }
            walls[side] = TopoDS::Face(results.First().Moved(TopLoc_Location(placement)));
        }
    } else {
        const auto rim = sweepRectangleRim(section, segment.start, segment.startTangent, pathNormal);
        for (size_t side = 0; side < walls.size(); ++side) {
            const auto edge = BRepBuilderAPI_MakeEdge(rim[side], rim[(side + 1) % rim.size()]).Edge();
            const auto shape = segment.arc
                ? BRepPrimAPI_MakeRevol(edge, gp_Ax1(segment.arc->Location(), segment.arc->Direction()), segment.turn).Shape()
                : BRepPrimAPI_MakePrism(edge, gp_Vec(segment.start, segment.end)).Shape();
            walls[side] = generatedSweepWall(shape);
            if (walls[side].IsNull()) { return std::nullopt; }
        }
    }
    return walls;
}

std::optional<std::array<TopoDS_Face, 8>> sweepRoundedWalls(const SweepPathSegment &segment,
                                                           const gp_Vec &pathNormal,
                                                           const RoundedLoftLoop &rim) {
    std::array<TopoDS_Face, 8> walls;
    if (segment.spline) {
        const auto spine = BRepBuilderAPI_MakeWire(BRepBuilderAPI_MakeEdge(segment.spline->localCurve()).Edge()).Wire();
        auto local = rim;
        const gp_Vec offset(segment.start.XYZ());
        local.plane.origin.Translate(-offset);
        BRepBuilderAPI_MakeWire profile;
        std::array<TopoDS_Edge, 8> edges;
        for (size_t slot = 0; slot < edges.size(); ++slot) {
            profile.Add(local.edge(slot));
            if (!profile.IsDone()) { return std::nullopt; }
            // Connecting a new edge can replace its vertices. Query history
            // with the edge as it was actually added to the section wire.
            edges[slot] = profile.Edge();
        }
        BRepOffsetAPI_MakePipeShell pipe(spine);
        pipe.SetMode(gp_Dir(pathNormal));
        pipe.SetTolerance(splineSweepTolerance, splineSweepTolerance, sweepAngularTolerance);
        pipe.SetMaxSegments(100);
        pipe.SetMaxDegree(14);
        pipe.Add(profile.Wire());
        pipe.Build();
        if (!pipe.IsDone() || !(pipe.ErrorOnSurface() <= sweepSewingTolerance / 4)) { return std::nullopt; }
        gp_Trsf placement;
        placement.SetTranslation(offset);
        for (size_t slot = 0; slot < walls.size(); ++slot) {
            const auto &results = pipe.Generated(edges[slot]);
            if (results.Extent() != 1 || results.First().ShapeType() != TopAbs_FACE) { return std::nullopt; }
            walls[slot] = TopoDS::Face(results.First().Moved(TopLoc_Location(placement)));
        }
    } else {
        for (size_t slot = 0; slot < walls.size(); ++slot) {
            const auto edge = rim.edge(slot);
            const auto shape = segment.arc
                ? BRepPrimAPI_MakeRevol(edge, gp_Ax1(segment.arc->Location(), segment.arc->Direction()), segment.turn).Shape()
                : BRepPrimAPI_MakePrism(edge, gp_Vec(segment.start, segment.end)).Shape();
            walls[slot] = generatedSweepWall(shape);
            if (walls[slot].IsNull()) { return std::nullopt; }
        }
    }
    return walls;
}
}

MCGStatus mcg_sweep(MCGCurve section, MCGFrame sectionFrame, MCGFrame pathFrame, const MCGCurve *path,
                    size_t pathCount, double wallThickness, const char *seed, MCGShape **out) {
    if (!out) { return status(MCG_INVALID_INPUT, "A solid output is required."); }
    *out = nullptr;
    if (!seed || !*seed) { return status(MCG_INVALID_INPUT, "A valid sweep feature identifier is required."); }
    if (!path || !pathCount || pathCount > maximumSweepSegments) {
        return status(MCG_MISSING_INPUT, "Choose one to sixteen path segments.", MCG_INPUT_PATH);
    }
    const double outerRadius = section.radius;
    const double innerRadius = wallThickness == 0 ? 0 : outerRadius - wallThickness;
    return guarded([&] {
        const std::string circleID(section.entity, strnlen(section.entity, sizeof(section.entity)));
        SketchPlaneGeometry circlePlane, pathPlane;
        if (section.kind != MCG_CIRCLE || circleID.empty() || !dimension(outerRadius)
            || !localProfilePoint(section.center) || !readSketchPlane(circlePlane, sectionFrame)) {
            return status(MCG_INVALID_INPUT, "Choose a sketch with one complete circle.", MCG_INPUT_PROFILE);
        }
        if (!readSketchPlane(pathPlane, pathFrame)) {
            return status(MCG_INVALID_INPUT, "Choose a valid path sketch plane.", MCG_INPUT_PATH);
        }
        if (wallThickness != 0 && (!dimension(wallThickness)
            || innerRadius + 2 * endpointSpacing(outerRadius, wallThickness) < 0.001)) {
            return status(MCG_INVALID_INPUT, "Leave at least 0.001 mm of bore radius inside the wall.", MCG_INPUT_AMOUNT);
        }
        const auto circleCenter = circlePlane.pointAt(section.center);
        SweepRouteGeometry route;
        const auto clear = readSweepRoute(path, pathCount, pathPlane, circleCenter, circlePlane.normal,
                                          outerRadius, outerRadius, SweepSectionKind::circle, route);
        if (clear.code != MCG_OK) { return clear; }
        const auto &segments = route.segments;
        std::vector<AnalyticBoundaryFace> faces;
        faces.reserve(2 + (innerRadius > 0 ? 2 : 1) * pathCount);
        if (!route.closed) {
            const auto &first = segments.front(), &last = segments.back();
            const gp_Dir capX(pathPlane.normal);
            auto start = roundSectionCap(gp_Ax2(first.start, gp_Dir(first.startTangent), capX), outerRadius, innerRadius);
            start.Reverse();
            const auto end = roundSectionCap(gp_Ax2(last.end, gp_Dir(last.endTangent), capX), outerRadius, innerRadius);
            faces.push_back({start, subshapeKey("history", "sweep-start-cap", {seed, circleID, first.id}), 0});
            faces.push_back({end, subshapeKey("history", "sweep-end-cap", {seed, circleID, last.id}), 1});
        }
        std::optional<size_t> cavityFace;
        for (size_t index = 0; index < segments.size(); ++index) {
            const auto &segment = segments[index];
            const Strings sources{seed, circleID, segment.id};
            const auto outer = sweepWall(segment, pathPlane.normal, outerRadius);
            const auto pipeFailure = status(MCG_INVALID_SHAPE, "OCCT could not build a circular wall along this spline.",
                                            MCG_INPUT_PATH, index + 1);
            if (outer.IsNull()) { return pipeFailure; }
            faces.push_back({outer, subshapeKey("history", "sweep-outer-wall", sources)});
            if (innerRadius > 0) {
                auto inner = sweepWall(segment, pathPlane.normal, innerRadius);
                if (inner.IsNull()) { return pipeFailure; }
                inner.Reverse();
                if (route.closed && !cavityFace) { cavityFace = faces.size(); }
                faces.push_back({inner, subshapeKey("history", "sweep-inner-wall", sources)});
            }
        }
        const double area = (fullCircle / 2) * (outerRadius - innerRadius) * (outerRadius + innerRadius);
        return finishAnalyticBody(faces, area * route.length, "sweep", seed, out, sweepSewingTolerance,
                                  std::max(1e-6, 2 * area * route.rimDrift), route.usesSpline, cavityFace,
                                  route.closed && segments.size() == 1);
    });
}

MCGStatus mcg_sweep_rectangle(const MCGCurve *section, size_t sectionCount, MCGFrame sectionFrame, MCGFrame pathFrame,
                              const MCGCurve *path, size_t pathCount, double wallThickness, const char *seed, MCGShape **out) {
    if (!out) { return status(MCG_INVALID_INPUT, "A solid output is required."); }
    *out = nullptr;
    if (!seed || !*seed) { return status(MCG_INVALID_INPUT, "A valid sweep feature identifier is required."); }
    if (!path || !pathCount || pathCount > maximumSweepSegments) {
        return status(MCG_MISSING_INPUT, "Choose one to sixteen path segments.", MCG_INPUT_PATH);
    }
    return guarded([&] {
        const auto invalidSection = status(MCG_INVALID_INPUT, "Choose a sketch with one complete rectangle.", MCG_INPUT_PROFILE);
        LoftSection rectanglePlane{{}, seed, section, sectionCount};
        SketchPlaneGeometry pathPlane;
        if (!section || sectionCount != 4 || !readSketchPlane(rectanglePlane, sectionFrame)) { return invalidSection; }
        if (!readSketchPlane(pathPlane, pathFrame)) {
            return status(MCG_INVALID_INPUT, "Choose a valid path sketch plane.", MCG_INPUT_PATH);
        }
        const auto basis = loftRectangleBasis(rectanglePlane);
        if (!basis) { return invalidSection; }
        const auto rectangle = loftRectangle(rectanglePlane, *basis);
        if (!rectangle) { return invalidSection; }
        const Strings edgeIDs(rectangle->edges.begin(), rectangle->edges.end());
        if (edgeIDs.size() != rectangle->edges.size() || edgeIDs.count("")) { return invalidSection; }

        const bool hollow = wallThickness != 0;
        if (hollow && (!dimension(wallThickness) || !loftOpeningFits(rectangle->width - 2 * wallThickness)
                      || !loftOpeningFits(rectangle->depth - 2 * wallThickness))) {
            return status(MCG_INVALID_INPUT, "Leave at least 0.001 mm clear inside the wall along both sides.", MCG_INPUT_AMOUNT);
        }
        const auto &corners = rectangle->corners;
        const auto center = corners[0].Translated(gp_Vec(corners[0], corners[2]) / 2);
        auto transverse = rectanglePlane.normal.Crossed(pathPlane.normal);
        if (transverse.Magnitude() <= Precision::Confusion()) {
            return status(MCG_INVALID_INPUT, "Use a section plane perpendicular to the start of the path.", MCG_INPUT_PROFILE);
        }
        transverse.Normalize();
        const auto up = transverse.Crossed(rectanglePlane.normal);
        double halfWidth = 0, rimExtent = 0;
        for (const auto &corner : corners) {
            const gp_Vec offset(center, corner);
            halfWidth = std::max(halfWidth, std::abs(offset.Dot(transverse)));
            rimExtent = std::max(rimExtent, offset.Magnitude());
        }
        SweepRouteGeometry route;
        const auto clear = readSweepRoute(path, pathCount, pathPlane, center, rectanglePlane.normal,
                                          halfWidth, rimExtent, SweepSectionKind::rectangle, route);
        if (clear.code != MCG_OK) { return clear; }
        const auto &first = route.segments.front();
        if (rectanglePlane.normal.Dot(first.startTangent) < 0) { transverse.Reverse(); }
        const auto sectionCoordinates = [&](const SweepRectangleRim &rim) {
            SweepRectangleSection coordinates;
            std::transform(rim.begin(), rim.end(), coordinates.begin(), [&](const gp_Pnt &corner) {
                const gp_Vec offset(center, corner);
                return gp_Pnt2d(offset.Dot(up), offset.Dot(transverse));
            });
            return coordinates;
        };
        const auto outer = sectionCoordinates(corners);
        const auto inner = hollow ? sectionCoordinates(insetLoftCorners(corners, wallThickness)) : SweepRectangleSection{};
        const auto cap = [&](const gp_Pnt &point, const gp_Vec &tangent) {
            const auto perimeter = sweepRectangleRim(outer, point, tangent, pathPlane.normal);
            const auto opening = hollow ? sweepRectangleRim(inner, point, tangent, pathPlane.normal) : SweepRectangleRim{};
            return loftQuadrilateral(perimeter, hollow ? &opening : nullptr);
        };
        std::vector<AnalyticBoundaryFace> faces;
        faces.reserve(2 + (hollow ? 8 : 4) * pathCount);
        if (!route.closed) {
            const auto &last = route.segments.back();
            auto start = cap(first.start, first.startTangent);
            auto end = cap(last.end, last.endTangent);
            if (start.IsNull() || end.IsNull()) {
                return status(MCG_INVALID_SHAPE, "OCCT could not build the rectangular end faces.");
            }
            if (rectanglePlane.normal.Dot(first.startTangent) > 0) { start.Reverse(); }
            else { end.Reverse(); }
            auto caps = edgeIDs;
            caps.insert(seed);
            auto endSources = caps;
            caps.insert(first.id);
            endSources.insert(last.id);
            faces.push_back({start, subshapeKey("history", "sweep-start-cap", caps), 0});
            faces.push_back({end, subshapeKey("history", "sweep-end-cap", endSources), 1});
        }
        std::optional<size_t> cavityFace;
        for (size_t i = 0; i < route.segments.size(); ++i) {
            const auto &segment = route.segments[i];
            const auto outside = sweepRectangleWalls(segment, pathPlane.normal, outer);
            const auto inside = hollow ? sweepRectangleWalls(segment, pathPlane.normal, inner) : std::nullopt;
            if (!outside || (hollow && !inside)) {
                return status(MCG_INVALID_SHAPE, "OCCT could not build the rectangular walls along this path segment.",
                              MCG_INPUT_PATH, i + 1);
            }
            for (size_t side = 0; side < outside->size(); ++side) {
                const Strings sources{seed, rectangle->edges[side], segment.id};
                faces.push_back({(*outside)[side], subshapeKey("history", "sweep-outer-wall", sources)});
                if (inside) {
                    auto wall = (*inside)[side];
                    wall.Reverse();
                    if (route.closed && !cavityFace) { cavityFace = faces.size(); }
                    faces.push_back({wall, subshapeKey("history", "sweep-inner-wall", sources)});
                }
            }
        }
        const double area = hollow ? 2 * wallThickness * (rectangle->width + rectangle->depth - 2 * wallThickness)
                                   : rectangle->width * rectangle->depth;
        return finishAnalyticBody(faces, area * route.length, "sweep", seed, out, sweepSewingTolerance,
                                  std::max(1e-6, 2 * area * route.rimDrift), false, cavityFace);
    });
}

MCGStatus mcg_sweep_rounded_rectangle(const MCGCurve *section, size_t sectionCount, MCGFrame sectionFrame, MCGFrame pathFrame,
                                      const MCGCurve *path, size_t pathCount, double wallThickness, const char *seed, MCGShape **out) {
    if (!out) { return status(MCG_INVALID_INPUT, "A solid output is required."); }
    *out = nullptr;
    if (!seed || !*seed) { return status(MCG_INVALID_INPUT, "A valid sweep feature identifier is required."); }
    if (!path || !pathCount || pathCount > maximumSweepSegments) {
        return status(MCG_MISSING_INPUT, "Choose one to sixteen path segments.", MCG_INPUT_PATH);
    }
    return guarded([&] {
        const auto invalidSection = status(MCG_INVALID_INPUT,
            "Use one rounded rectangle with four straight sides and four equal tangent quarter-circle corners.", MCG_INPUT_PROFILE);
        LoftSection sectionPlane{{}, seed, section, sectionCount};
        SketchPlaneGeometry pathPlane;
        if (!section || sectionCount != 8 || !readSketchPlane(sectionPlane, sectionFrame)) { return invalidSection; }
        if (!readSketchPlane(pathPlane, pathFrame)) {
            return status(MCG_INVALID_INPUT, "Choose a valid path sketch plane.", MCG_INPUT_PATH);
        }
        const auto basis = roundedLoftBasis(sectionPlane);
        if (!basis) { return invalidSection; }
        const auto profile = roundedLoftProfile(sectionPlane, *basis);
        if (!profile) { return invalidSection; }
        Strings sectionIDs;
        for (size_t slot = 0; slot < sectionCount; ++slot) {
            const auto id = profileKey(section[slot]);
            if (id.empty() || !sectionIDs.insert(id).second) { return invalidSection; }
        }

        const auto &outer = profile->outer;
        const bool hollow = wallThickness != 0;
        if (hollow && (!dimension(wallThickness) || !loftOpeningFits(outer.radius - wallThickness)
                      || !loftOpeningFits(std::min(outer.width, outer.depth) - 2 * wallThickness))) {
            return status(MCG_INVALID_INPUT, "Leave at least 0.001 mm of inside corner radius and clearance between the walls.",
                          MCG_INPUT_AMOUNT);
        }
        const auto center = outer.plane.pointAt({outer.width / 2, outer.depth / 2});
        auto transverse = sectionPlane.normal.Crossed(pathPlane.normal);
        if (transverse.Magnitude() <= Precision::Confusion()) {
            return status(MCG_INVALID_INPUT, "Use a section plane perpendicular to the start of the path.", MCG_INPUT_PROFILE);
        }
        transverse.Normalize();
        const auto up = transverse.Crossed(sectionPlane.normal);
        const double halfWidth = outer.width / 2 - outer.radius, halfDepth = outer.depth / 2 - outer.radius;
        // A rounded rectangle expands the central rectangle by the corner radius in every direction.
        const double support = halfWidth * std::abs(outer.plane.x.Dot(transverse))
                             + halfDepth * std::abs(outer.plane.y.Dot(transverse)) + outer.radius;
        const double rimExtent = std::hypot(halfWidth, halfDepth) + outer.radius;
        SweepRouteGeometry route;
        const auto clear = readSweepRoute(path, pathCount, pathPlane, center, sectionPlane.normal,
                                          support, rimExtent, SweepSectionKind::roundedRectangle, route);
        if (clear.code != MCG_OK) { return clear; }

        const auto &first = route.segments.front();
        const double orientation = sectionPlane.normal.Dot(first.startTangent) < 0 ? -1 : 1;
        transverse *= orientation;
        const double xUp = outer.plane.x.Dot(up), xAcross = outer.plane.x.Dot(transverse);
        const auto rimAt = [&](const gp_Pnt &point, const gp_Vec &tangent) {
            const auto across = tangent.Crossed(pathPlane.normal);
            const auto x = (pathPlane.normal * xUp + across * xAcross).Normalized();
            const auto normal = tangent * orientation;
            const auto y = normal.Crossed(x);
            const auto origin = point.Translated(-x * (outer.width / 2) - y * (outer.depth / 2));
            return RoundedLoftLoop{{origin, x, y, normal}, outer.width, outer.depth, outer.radius};
        };
        const auto cap = [&](const gp_Pnt &point, const gp_Vec &tangent) {
            const auto rim = rimAt(point, tangent);
            const auto opening = hollow ? rim.inset(wallThickness) : rim;
            return roundedLoftCap(rim, hollow ? &opening : nullptr);
        };

        std::vector<AnalyticBoundaryFace> faces;
        faces.reserve(2 + (hollow ? 16 : 8) * pathCount);
        if (!route.closed) {
            const auto &last = route.segments.back();
            auto start = cap(first.start, first.startTangent);
            auto end = cap(last.end, last.endTangent);
            if (start.IsNull() || end.IsNull()) {
                return status(MCG_INVALID_SHAPE, "OCCT could not build the rounded end faces.");
            }
            if (orientation > 0) { start.Reverse(); }
            else { end.Reverse(); }
            auto startSources = sectionIDs;
            startSources.insert(seed);
            auto endSources = startSources;
            startSources.insert(first.id);
            endSources.insert(last.id);
            faces.push_back({start, subshapeKey("history", "sweep-start-cap", startSources), 0});
            faces.push_back({end, subshapeKey("history", "sweep-end-cap", endSources), 1});
        }
        std::optional<size_t> cavityFace;
        for (size_t i = 0; i < route.segments.size(); ++i) {
            const auto &segment = route.segments[i];
            const auto rim = rimAt(segment.start, segment.startTangent);
            const auto outside = sweepRoundedWalls(segment, pathPlane.normal, rim);
            const auto inside = hollow ? sweepRoundedWalls(segment, pathPlane.normal, rim.inset(wallThickness)) : std::nullopt;
            if (!outside || (hollow && !inside)) {
                return status(MCG_INVALID_SHAPE, "OCCT could not build the rounded walls along this path segment.",
                              MCG_INPUT_PATH, i + 1);
            }
            for (size_t slot = 0; slot < outside->size(); ++slot) {
                const Strings sources{seed, profile->sourceKeys[slot], segment.id};
                faces.push_back({(*outside)[slot], subshapeKey("history", "sweep-outer-wall", sources)});
                if (inside) {
                    auto wall = (*inside)[slot];
                    wall.Reverse();
                    if (route.closed && !cavityFace) { cavityFace = faces.size(); }
                    faces.push_back({wall, subshapeKey("history", "sweep-inner-wall", sources)});
                }
            }
        }
        const double corners = 4 - fullCircle / 2;
        const double area = hollow
            ? wallThickness * (2 * (outer.width + outer.depth - 2 * wallThickness)
                             - corners * (2 * outer.radius - wallThickness))
            : outer.width * outer.depth - corners * outer.radius * outer.radius;
        return finishAnalyticBody(faces, area * route.length, "sweep", seed, out, sweepSewingTolerance,
                                  std::max(1e-6, 2 * area * route.rimDrift), route.usesSpline, cavityFace);
    });
}

MCGStatus mcg_revolve(const MCGCurve *curves, size_t count, MCGFrame frame, MCGPoint2 a, MCGPoint2 b,
                      double angle, MCGSweepMode mode, MCGSolids **out) {
    if (!out) { return status(MCG_INVALID_INPUT, "A solid output is required."); }
    *out = nullptr;
    const double turn = 2 * std::acos(-1.0);
    if (!curves || !count) { return status(MCG_MISSING_INPUT, "Select a profile to revolve.", MCG_INPUT_PROFILE); }
    if (!supportedSketchLine(a, b)) {
        return status(MCG_INVALID_INPUT, "Select a valid construction line for the axis.", MCG_INPUT_AXIS);
    }
    const auto dx = b.x - a.x, dy = b.y - a.y;
    const double magnitude = std::abs(angle);
    if (!std::isfinite(magnitude) || magnitude < 1e-6 || magnitude > turn) {
        return status(MCG_INVALID_INPUT, "Enter a nonzero revolve angle up to 360°.", MCG_INPUT_AMOUNT);
    }
    const bool fullTurn = magnitude == turn;
    // BRepSweep_Revol merges the two end faces within its angular tolerance.
    if (!fullTurn && turn - magnitude <= Precision::Angular()) {
        return status(MCG_INVALID_INPUT, "This partial sweep is too close to a full turn to create separate end faces. "
                      "Use a smaller angle magnitude or enter an exact full turn.", MCG_INPUT_AMOUNT);
    }
    return guarded([&] {
        const gp_Dir2d normal(-dy, dx);
        const auto overlapAxis = mode == MCG_SWEEP_NEW_BODY && magnitude > turn / 2
            ? std::optional(gp_Ax2d(gp_Pnt2d(a.x, a.y), gp_Dir2d(dx, dy))) : std::nullopt;
        return sweepProfile(curves, count, frame, 0, [=](const gp_Pln &plane) {
            const gp_Vec x(plane.XAxis().Direction()), y(plane.YAxis().Direction());
            const auto origin = plane.Location().Translated(x * a.x + y * a.y);
            const gp_Dir dir((x * dx + y * dy) * (angle < 0 ? -1 : 1));
            const gp_Ax1 axis(origin, dir);
            return [axis, magnitude](const TopoDS_Face &face) {
                return BRepPrimAPI_MakeRevol(face, axis, magnitude);
            };
        }, [&](const Loop &loop) { return checkRevolutionLoop(loop, curves, a, b, normal, fullTurn); }, !fullTurn, out,
           sweepCoordinateLimit(mode), fullTurn, overlapAxis);
    });
}

static MCGStatus makeHoleTool(MCGFrame frame, MCGHoleTool hole, std::optional<double> pointDepth,
                              const char *seed, MCGShape **out) {
    if (!out) { return status(MCG_INVALID_INPUT, "A hole tool output is required."); }
    *out = nullptr;
    const bool standard = hole.entrance == MCG_HOLE_STANDARD;
    if (!seed || !*seed || !(std::abs(hole.center.x) <= 200000 && std::abs(hole.center.y) <= 200000)
        || !(hole.diameter >= 0.002 && hole.diameter <= 100000)
        || !(hole.length >= 0.001 && hole.length <= 400000)
        || (!standard && ((hole.entrance != MCG_HOLE_COUNTERBORE && hole.entrance != MCG_HOLE_COUNTERSINK)
            || !(hole.entranceDiameter <= 100000 && hole.entranceDiameter - hole.diameter >= 0.0019)
            || !(hole.entranceDepth >= 0.001 && hole.length - hole.entranceDepth >= 0.0009)))) {
        return status(MCG_INVALID_INPUT, "Invalid hole tool dimensions.");
    }
    const double end = hole.length + pointDepth.value_or(0);
    if (pointDepth && !(*pointDepth >= 0.001 && end <= 100000)) {
        return status(MCG_INVALID_INPUT, "The drill point must be at least 0.001 mm deep and keep total depth within 100,000 mm.",
                      MCG_INPUT_DRILL_POINT_ANGLE);
    }
    return guarded([&] {
        const gp_Vec x(frame.x.x, frame.x.y, frame.x.z), y(frame.y.x, frame.y.y, frame.y.z);
        const gp_Vec inward = y.Crossed(x);
        const auto center = gp_Pnt(frame.origin.x, frame.origin.y, frame.origin.z)
            .Translated(x * hole.center.x + y * hole.center.y);
        const gp_Pln section(gp_Ax3(center, gp_Dir(x.Crossed(inward)), gp_Dir(x)));
        const gp_Ax1 axis(center, gp_Dir(inward));
        const double radius = hole.diameter / 2;
        const double mouthRadius = standard ? radius : hole.entranceDiameter / 2;

        // Each vertex names the edge that starts there, so parametric changes keep the
        // shaft, entrance and their rims identifiable through the same Boolean history.
        std::vector<std::pair<gp_Pnt2d, const char *>> profile{
            {{0, 0}, "mouth"}
        };
        switch (hole.entrance) {
        case MCG_HOLE_STANDARD:
            profile.push_back({{radius, 0}, "shaft"});
            break;
        case MCG_HOLE_COUNTERBORE:
            profile.push_back({{mouthRadius, 0}, "counterbore-wall"});
            profile.push_back({{mouthRadius, hole.entranceDepth}, "counterbore-floor"});
            profile.push_back({{radius, hole.entranceDepth}, "shaft"});
            break;
        case MCG_HOLE_COUNTERSINK:
            profile.push_back({{mouthRadius, 0}, "countersink"});
            profile.push_back({{radius, hole.entranceDepth}, "shaft"});
            break;
        }
        profile.push_back({{radius, hole.length}, pointDepth ? "drill-point" : "bottom"});
        profile.push_back({{0, end}, "axis"});

        std::vector<ProfileCurve> curves;
        curves.reserve(profile.size());
        for (size_t i = 0; i < profile.size(); ++i) {
            const auto &[a, role] = profile[i];
            const auto &b = profile[(i + 1) % profile.size()].first;
            curves.push_back({GC_MakeSegment2d(a, b).Value(), a, b, subshapeKey("hole", role, {seed}), std::nullopt});
        }
        try {
            auto cutter = sweepBody(connect(curves, section), 0, section, [&](const TopoDS_Face &face) {
                return BRepPrimAPI_MakeRevol(face, axis, 2 * std::acos(-1.0), true);
            }, false);
            MCGProperties measured{};
            const auto check = oneValidSolid(cutter->solid, measured, 800000);
            if (check.code != MCG_OK) { return check; }
            cutter->holeAxisFrame = MCGFrame{point(center), frame.x, frame.y};
            // The stock opening meets a cylindrical tool wall even when the
            // tool's temporary bottom cap happens to coincide with the stock.
            for (const auto &item : cutter->tags) {
                if (item.shape.ShapeType() == TopAbs_FACE
                    && BRepAdaptor_Surface(TopoDS::Face(item.shape)).GetType() == GeomAbs_Cylinder) {
                    cutter->cutSideFaces.push_back(item.ordinal);
                }
            }
            *out = cutter.release();
            return status();
        } catch (const ProfileError &error) {
            return status(MCG_INVALID_INPUT, error.what());
        }
    });
}

MCGStatus mcg_make_hole_tool(MCGFrame frame, MCGHoleTool hole, const char *seed, MCGShape **out) {
    return makeHoleTool(frame, hole, std::nullopt, seed, out);
}

MCGStatus mcg_make_pointed_hole_tool(MCGFrame frame, MCGHoleTool hole, double pointDepth,
                                    const char *seed, MCGShape **out) {
    return makeHoleTool(frame, hole, pointDepth, seed, out);
}

size_t mcg_solid_count(const MCGSolids *solids) { return solids ? solids->shapes.size() : 0; }
const char *mcg_profile_key(const MCGSolids *solids, size_t index) {
    return solids && index < solids->shapes.size() && solids->shapes[index] ? solids->shapes[index]->bodyKey.c_str() : "";
}
MCGStatus mcg_take_solid(MCGSolids *solids, size_t index, MCGSweepCapKeys capKeys, MCGShape **out) {
    if (!out) { return status(MCG_INVALID_INPUT, "A solid output is required."); }
    *out = nullptr;
    return guarded([&] {
        if (!solids || index >= solids->shapes.size() || !solids->shapes[index]) {
            return status(MCG_KERNEL_ERROR, "OCCT returned an empty profile sweep result.");
        }
        auto &shape = solids->shapes[index];
        const auto &[start, end] = shape->sweepCapTags;
        if (start && end && capKeys.start && capKeys.end) {
            shape->tags[start - 1].key = capKeys.start;
            shape->tags[end - 1].key = capKeys.end;
            if (!shape->stableTags.empty()) {
                shape->stableTags[start - 1].key = capKeys.start;
                shape->stableTags[end - 1].key = capKeys.end;
            }
        }
        *out = shape.release();
        return status();
    });
}
MCGSweepCapKeys mcg_sweep_cap_keys(const MCGShape *shape) {
    if (!shape) { return {}; }
    const auto &[start, end] = shape->sweepCapTags;
    if (!start || !end) { return {}; }
    return {shape->tags[start - 1].key.c_str(), shape->tags[end - 1].key.c_str()};
}
void mcg_release_solids(MCGSolids *solids) { delete solids; }

const char *mcg_subshape_key(const MCGShape *shape, MCGSubshape type, uint32_t ordinal) {
    if (!shape || type < MCG_FACE || type > MCG_VERTEX) { return nullptr; }
    if (type == MCG_FACE) {
        for (const auto &lineage : shape->faceLineage) {
            if (lineage.published && lineage.tag.ordinal == ordinal
                && resolve(shape, TopAbs_FACE, lineage.tag.key.c_str())) { return lineage.tag.key.c_str(); }
        }
    }
    const auto shapeType = selectable[type];
    const auto &tags = preferredTags(*shape);
    const auto item = std::find_if(tags.begin(), tags.end(), [&](const auto &record) {
        return record.ordinal == ordinal && record.shape.ShapeType() == shapeType;
    });
    return item != tags.end() && resolve(shape, shapeType, item->key.c_str()) ? item->key.c_str() : nullptr;
}

const char *mcg_face_lineage_key(const MCGShape *shape, const char *key) {
    const auto *original = resolve(shape, TopAbs_FACE, key);
    if (!original) { return nullptr; }
    for (const auto &lineage : shape->faceLineage) {
        if (lineage.published && lineage.tag.shape.IsSame(*original)
            && resolve(shape, TopAbs_FACE, lineage.tag.key.c_str())) { return lineage.tag.key.c_str(); }
    }
    return nullptr;
}

const char *mcg_legacy_face_key(const MCGShape *shape, uint32_t ordinal, const char *current) {
    if (!shape || !current || shape->faceLineage.empty()) { return nullptr; }
    const auto &tags = preferredTags(*shape);
    const auto old = std::find_if(tags.begin(), tags.end(), [&](const auto &record) {
        return record.ordinal == ordinal && record.shape.ShapeType() == TopAbs_FACE;
    });
    if (old == tags.end() || old->key == current) { return nullptr; }
    const auto *exact = resolve(shape, TopAbs_FACE, current);
    const auto *legacy = resolve(shape, TopAbs_FACE, old->key.c_str());
    return exact && legacy && exact->IsSame(old->shape) && exact->IsSame(*legacy) ? old->key.c_str() : nullptr;
}

MCGStatus mcg_follow_face(const MCGShape *shape, const char *previousKey, const char **out) {
    if (!shape || !previousKey || !out) { return status(MCG_INVALID_INPUT, "A shape and prior face key are required."); }
    *out = nullptr;
    return guarded([&] {
        for (const auto &lineage : shape->faceLineage) {
            if (lineage.published && lineage.tag.key == previousKey) {
                if (resolve(shape, TopAbs_FACE, previousKey)) { *out = lineage.tag.key.c_str(); }
                return status();
            }
        }
        for (const auto &alias : shape->rigidReferenceAliases) {
            if (alias.shape.ShapeType() == TopAbs_FACE && alias.key == previousKey) {
                *out = mcg_subshape_key(shape, MCG_FACE, alias.ordinal);
                return status();
            }
        }
        const Strings source{previousKey};
        const auto retained = subshapeKey("history", "retained", source);
        const auto modified = subshapeKey("history", "modified", source);
        const ShapeTag *descendant = nullptr;
        for (const auto *tags : {&shape->stableTags, &shape->tags, &shape->referenceAliases}) {
            for (const auto &record : *tags) {
                if (record.shape.ShapeType() != TopAbs_FACE || (record.key != retained && record.key != modified)) { continue; }
                if (descendant && !descendant->shape.IsSame(record.shape)) { return status(); }
                descendant = &record;
            }
        }
        if (descendant) { *out = mcg_subshape_key(shape, MCG_FACE, descendant->ordinal); }
        return status();
    });
}

namespace {
gp_Vec radialFrom(const gp_Ax1 &axis, const gp_Pnt &point) {
    const gp_Vec direction(axis.Direction());
    const gp_Vec fromAxis(axis.Location(), point);
    return fromAxis - direction * fromAxis.Dot(direction);
}

std::optional<bool> planarTrimFacesCavity(const TopoDS_Face &face, const TopoDS_Shape &sharedEdge,
                                          const gp_Pln &plane, const gp_Ax1 &axis) {
    TopoDS_Edge use;
    for (TopExp_Explorer edges(face, TopAbs_EDGE); edges.More(); edges.Next()) {
        if (!edges.Current().IsSame(sharedEdge)) { continue; }
        if (!use.IsNull()) { return std::nullopt; }
        use = TopoDS::Edge(edges.Current());
    }
    if (use.IsNull() || (use.Orientation() != TopAbs_FORWARD && use.Orientation() != TopAbs_REVERSED)) {
        return std::nullopt;
    }
    const BRepAdaptor_Curve curve(use);
    const auto first = curve.FirstParameter(), last = curve.LastParameter();
    if (!std::isfinite(first) || !std::isfinite(last) || last <= first) { return std::nullopt; }
    gp_Pnt point;
    gp_Vec tangent;
    curve.D1(first + (last - first) / 2, point, tangent);
    if (use.Orientation() == TopAbs_REVERSED) { tangent.Reverse(); }
    const auto radial = radialFrom(axis, point);
    if (tangent.Magnitude() <= Precision::Confusion() || radial.Magnitude() <= Precision::Confusion()) {
        return std::nullopt;
    }
    // The oriented planar boundary has material on the left. An inward-facing
    // trim is a shoulder or floor; the usual surrounding stock is radially outside.
    const auto inward = gp_Vec(plane.Axis().Direction()).Crossed(tangent.Normalized());
    const auto side = inward.Dot(radial.Normalized());
    if (std::abs(side) <= Precision::Angular()) { return std::nullopt; }
    return side < 0;
}
}

MCGStatus mcg_hole_faces_unchanged(const MCGShape *stock, const MCGShape *drilled,
                                   const MCGPoint *centers, size_t centerCount, MCGPoint outward, double entranceRadius,
                                   const MCGShape *const *versions, const uint8_t *rigidSteps,
                                   size_t count, int32_t *unchanged) {
    if (!stock || !drilled || !centers || !centerCount || centerCount > 100 || !unchanged
        || (count && (!versions || !rigidSteps))) {
        return status(MCG_INVALID_INPUT, "Stock, the drilled body, and its subsequent versions are required.");
    }
    *unchanged = 0;
    return guarded([&] {
        gp_Vec holeOutward(outward.x, outward.y, outward.z);
        if (!std::isfinite(holeOutward.Magnitude()) || holeOutward.Magnitude() <= Precision::Confusion()
            || !dimension(entranceRadius)) { return status(MCG_INVALID_INPUT, "The hole inspection frame is invalid."); }
        holeOutward.Normalize();
        std::vector<gp_Pnt> mouths;
        mouths.reserve(centerCount);
        for (size_t index = 0; index < centerCount; ++index) {
            const auto &center = centers[index];
            if (!std::isfinite(center.x) || !std::isfinite(center.y) || !std::isfinite(center.z)) {
                return status(MCG_INVALID_INPUT, "The hole centers must be finite.");
            }
            mouths.emplace_back(center.x, center.y, center.z);
        }

        // Trimmed stock faces keep their supporting surfaces. New cutter surfaces
        // include the shaft and any seat, shoulder, floor, or drill point.
        std::map<const Geom_Surface *, std::vector<TopLoc_Location>> stockSurfaces;
        for (TopExp_Explorer explorer(stock->solid, TopAbs_FACE); explorer.More(); explorer.Next()) {
            TopLoc_Location location;
            const auto &surface = BRep_Tool::Surface(TopoDS::Face(explorer.Current()), location);
            stockSurfaces[surface.get()].push_back(location);
        }

        ShapeMap currentFaces;
        TopExp::MapShapes(drilled->solid, TopAbs_FACE, currentFaces);
        std::set<int> protectedFaces;
        std::map<int, gp_Ax1> roundWalls;
        std::vector<bool> witnessed(centerCount);
        for (int ordinal = 1; ordinal <= currentFaces.Extent(); ++ordinal) {
            const auto &face = TopoDS::Face(currentFaces(ordinal));
            TopLoc_Location location;
            const auto &surface = BRep_Tool::Surface(face, location);
            if (surface.IsNull()) { return status(); }
            const auto found = stockSurfaces.find(surface.get());
            if (found == stockSurfaces.end() || std::find(found->second.begin(), found->second.end(), location)
                    == found->second.end()) { protectedFaces.insert(ordinal); }

            // A cutter can deepen a previously machined seat without replacing
            // its wall. Include all inward round faces on the authored axes.
            const BRepAdaptor_Surface adaptor(face);
            const auto type = adaptor.GetType();
            if (type != GeomAbs_Cylinder && type != GeomAbs_Cone) { continue; }
            const auto axis = type == GeomAbs_Cylinder ? adaptor.Cylinder().Axis() : adaptor.Cone().Axis();
            if (std::abs(gp_Vec(axis.Direction()).Dot(holeOutward)) < 1 - 1e-10) { continue; }
            const gp_Lin line(axis);
            std::vector<size_t> matching;
            for (size_t index = 0; index < mouths.size(); ++index) {
                if (line.Distance(mouths[index]) <= tolerance) { matching.push_back(index); }
            }
            if (matching.empty()) { continue; }
            if (matching.size() != 1 || (face.Orientation() != TopAbs_FORWARD && face.Orientation() != TopAbs_REVERSED)) {
                return status();
            }
            const auto u = (adaptor.FirstUParameter() + adaptor.LastUParameter()) / 2;
            const auto v = (adaptor.FirstVParameter() + adaptor.LastVParameter()) / 2;
            if (!std::isfinite(u) || !std::isfinite(v)) { return status(); }
            gp_Pnt point;
            gp_Vec du, dv;
            adaptor.D1(u, v, point, du, dv);
            auto normal = du.Crossed(dv);
            if (face.Orientation() == TopAbs_REVERSED) { normal.Reverse(); }
            const auto radial = radialFrom(axis, point);
            if (normal.Magnitude() <= Precision::Confusion() || radial.Magnitude() <= Precision::Confusion()) {
                return status();
            }
            const auto side = normal.Normalized().Dot(radial.Normalized());
            if (std::abs(side) <= Precision::Angular()) { return status(); }
            if (side > 0) { continue; }
            roundWalls.emplace(ordinal, axis);
            protectedFaces.insert(ordinal);
            if (radial.Magnitude() <= entranceRadius + tolerance) { witnessed[matching.front()] = true; }
        }
        if (std::find(witnessed.begin(), witnessed.end(), false) != witnessed.end()) { return status(); }

        NCollection_IndexedDataMap<TopoDS_Shape, NCollection_List<TopoDS_Shape>, TopTools_ShapeMapHasher> adjacent;
        TopExp::MapShapesAndUniqueAncestors(drilled->solid, TopAbs_EDGE, TopAbs_FACE, adjacent);
        for (const auto &[ordinal, axis] : roundWalls) {
            const auto &wall = TopoDS::Face(currentFaces(ordinal));
            for (TopExp_Explorer edges(wall, TopAbs_EDGE); edges.More(); edges.Next()) {
                const auto &edge = TopoDS::Edge(edges.Current());
                if (BRep_Tool::Degenerated(edge) || BRep_Tool::IsClosed(edge, wall)) { continue; }
                const auto *neighbors = adjacent.Seek(edge);
                if (!neighbors || neighbors->Size() != 2) { return status(); }
                const auto &other = neighbors->First().IsSame(wall) ? neighbors->Last() : neighbors->First();
                const auto neighbor = currentFaces.FindIndex(other);
                if (!neighbor) { return status(); }
                if (protectedFaces.count(neighbor)) { continue; }
                const auto &face = TopoDS::Face(currentFaces(neighbor));
                gp_Pln plane;
                if (!supportPlane(face, plane)) { return status(); }
                const auto inside = planarTrimFacesCavity(face, edge, plane, axis);
                if (!inside) { return status(); }
                if (*inside) { protectedFaces.insert(neighbor); }
            }
        }

        std::vector<TopoDS_Shape> witnesses;
        witnesses.reserve(protectedFaces.size());
        for (const auto ordinal : protectedFaces) { witnesses.push_back(currentFaces(ordinal)); }
        const auto *current = drilled;
        for (size_t step = 0; step < count; ++step) {
            const auto *next = versions[step];
            if (!next) { return status(MCG_INVALID_INPUT, "A subsequent body version is missing."); }
            ShapeMap nextFaces;
            TopExp::MapShapes(next->solid, TopAbs_FACE, nextFaces);
            std::set<int> seen;
            for (auto &face : witnesses) {
                int ordinal = 0;
                if (rigidSteps[step]) {
                    const auto prior = currentFaces.FindIndex(face);
                    const auto *key = prior ? mcg_subshape_key(current, MCG_FACE, static_cast<uint32_t>(prior)) : nullptr;
                    const char *following = nullptr;
                    if (!key) { return status(); }
                    const auto mapped = mcg_follow_face(next, key, &following);
                    if (mapped.code != MCG_OK) { return mapped; }
                    const auto *candidate = following ? resolve(next, TopAbs_FACE, following) : nullptr;
                    ordinal = candidate ? nextFaces.FindIndex(*candidate) : 0;
                } else {
                    // A modified or replaced face can keep a reference while changing a
                    // bore's depth or opening. Only the same oriented trim is sufficient.
                    ordinal = nextFaces.FindIndex(face);
                    if (ordinal && !face.IsEqual(nextFaces(ordinal))) { return status(); }
                }
                if (!ordinal || !seen.insert(ordinal).second) { return status(); }
                face = nextFaces(ordinal);
            }
            current = next;
            currentFaces = std::move(nextFaces);
        }
        *unchanged = 1;
        return status();
    });
}

const char *mcg_stable_subshape_key(const MCGShape *shape, MCGSubshape type, const char *key) {
    if (!shape || type < MCG_FACE || type > MCG_VERTEX || shape->stableTags.empty()) { return nullptr; }
    const auto shapeType = selectable[type];
    const auto *original = resolve(shape, shapeType, key);
    if (!original) { return nullptr; }
    for (const auto &item : shape->stableTags) {
        if (item.shape.IsSame(*original) && item.key != key && resolve(shape, shapeType, item.key.c_str())) {
            return item.key.c_str();
        }
    }
    return nullptr;
}

const char *mcg_legacy_edge_key(const MCGShape *shape, uint32_t ordinal, const char *current) {
    if (!shape || !current || shape->stableTags.empty()) { return nullptr; }
    const auto old = std::find_if(shape->tags.begin(), shape->tags.end(), [&](const auto &record) {
        return record.ordinal == ordinal && record.shape.ShapeType() == TopAbs_EDGE;
    });
    // An old key can collide or have been replaced by the naming stream for
    // this exact edge. Only report it when the normal B-rep resolver agrees.
    return old != shape->tags.end() && old->key != current && resolve(shape, TopAbs_EDGE, old->key.c_str())
        ? old->key.c_str() : nullptr;
}

size_t mcg_edge_alias_capacity(const MCGShape *shape) {
    return shape ? shape->referenceAliases.size() + shape->rigidReferenceAliases.size() : 0;
}

MCGStatus mcg_edge_aliases(const MCGShape *shape, MCGEdgeAlias *aliases, size_t capacity, size_t *count) {
    if (!count) { return status(MCG_INVALID_INPUT, "An edge alias count is required."); }
    *count = 0;
    if (!shape || !aliases || capacity < mcg_edge_alias_capacity(shape)) {
        return status(MCG_INVALID_INPUT, "An edge alias buffer of the required capacity is needed.");
    }
    return guarded([&] {
        for (const auto &[key, owner] : unambiguousAliases(*shape, TopAbs_EDGE)) {
            if (owner) { aliases[(*count)++] = {owner->key.c_str(), owner->ordinal}; }
        }
        for (const auto &alias : shape->rigidReferenceAliases) {
            if (alias.shape.ShapeType() == TopAbs_EDGE) {
                aliases[(*count)++] = {alias.key.c_str(), alias.ordinal};
            }
        }
        return status();
    });
}

size_t mcg_rigid_face_alias_capacity(const MCGShape *shape) {
    if (!shape) { return 0; }
    const auto &aliases = shape->rigidReferenceAliases;
    return std::count_if(aliases.begin(), aliases.end(), [](const ShapeTag &alias) {
        return alias.shape.ShapeType() == TopAbs_FACE;
    });
}

MCGStatus mcg_rigid_face_aliases(const MCGShape *shape, MCGFaceAlias *aliases, size_t capacity, size_t *count) {
    if (!count) { return status(MCG_INVALID_INPUT, "A face alias count is required."); }
    *count = 0;
    const auto required = mcg_rigid_face_alias_capacity(shape);
    if (!shape || (required > 0 && !aliases) || capacity < required) {
        return status(MCG_INVALID_INPUT, "A face alias buffer of the required capacity is needed.");
    }
    for (const auto &alias : shape->rigidReferenceAliases) {
        if (alias.shape.ShapeType() == TopAbs_FACE) {
            aliases[(*count)++] = {alias.key.c_str(), alias.ordinal};
        }
    }
    return status();
}

MCGStatus mcg_face_plane(const MCGShape *shape, const char *key, uint32_t meshOrdinal, MCGPlane *out) {
    if (!out) { return status(MCG_INVALID_INPUT, "A plane output is required."); }
    return guarded([&] {
        const auto match = inspectionSubshape(shape, TopAbs_FACE, key, meshOrdinal);
        if (match.IsNull()) { return status(MCG_REFERENCE_ERROR, "The support face is missing or ambiguous.", MCG_INPUT_SUPPORT); }
        gp_Pln plane;
        if (!supportPlane(TopoDS::Face(match), plane)) {
            return status(MCG_REFERENCE_ERROR, "The support face must be planar.", MCG_INPUT_SUPPORT);
        }
        const auto &direction = plane.Axis().Direction();
        *out = {point(plane.Location()), {direction.X(), direction.Y(), direction.Z()}};
        return status();
    });
}

namespace {
MCGStatus orientedPlanarFace(const MCGShape *shape, const char *key, TopoDS_Face &face, gp_Pln &plane) {
    const auto *match = resolve(shape, TopAbs_FACE, key);
    ShapeMap faces;
    if (match) { TopExp::MapShapes(shape->solid, TopAbs_FACE, faces); }
    const auto ordinal = match ? faces.FindIndex(*match) : 0;
    if (!ordinal) {
        return status(MCG_REFERENCE_ERROR, "The support face is missing or ambiguous.", MCG_INPUT_SUPPORT);
    }
    // A lookup alias identifies the topology. Take its orientation from the solid.
    face = TopoDS::Face(faces(ordinal));
    if (!supportPlane(face, plane)) {
        return status(MCG_REFERENCE_ERROR, "The support face must be planar.", MCG_INPUT_SUPPORT);
    }
    return status();
}

std::optional<std::array<gp_Pnt, 2>> straightEdgeEndpoints(const TopoDS_Edge &edge, const gp_Pln *plane = nullptr) {
    const auto orientation = edge.Orientation();
    if ((orientation != TopAbs_FORWARD && orientation != TopAbs_REVERSED)
        || !BRep_Tool::IsGeometric(edge) || BRep_Tool::Degenerated(edge)) { return std::nullopt; }
    const BRepAdaptor_Curve curve(edge);
    if (curve.GetType() != GeomAbs_Line) { return std::nullopt; }
    const auto first = curve.FirstParameter(), last = curve.LastParameter();
    if (last <= first || !std::isfinite(last - first)) { return std::nullopt; }
    const auto a = curve.Value(first), b = curve.Value(last);
    const auto squareLength = a.SquareDistance(b);
    if (!std::isfinite(squareLength) || squareLength <= Precision::SquareConfusion()) { return std::nullopt; }
    if (plane && (plane->Distance(a) > tolerance || plane->Distance(b) > tolerance
        || std::abs(curve.Line().Direction().Dot(plane->Axis().Direction())) > 1e-6)) { return std::nullopt; }
    return orientation == TopAbs_REVERSED ? std::array{b, a} : std::array{a, b};
}
}

MCGStatus mcg_face_hinge_edges(const MCGShape *shape, const char *faceKey,
                               uint32_t *ordinals, size_t capacity, size_t *count) {
    if (!count || (!ordinals && capacity != 0)) {
        return status(MCG_INVALID_INPUT, "An edge count and a valid ordinal buffer are required.");
    }
    *count = 0;
    return guarded([&] {
        TopoDS_Face face;
        gp_Pln plane;
        const auto support = orientedPlanarFace(shape, faceKey, face, plane);
        if (support.code != MCG_OK) { return support; }
        ShapeMap edges;
        TopExp::MapShapes(shape->solid, TopAbs_EDGE, edges);
        std::map<uint32_t, TopoDS_Edge> uses;
        for (TopExp_Explorer iter(face, TopAbs_EDGE); iter.More(); iter.Next()) {
            const auto &edge = TopoDS::Edge(iter.Current());
            const auto ordinal = static_cast<uint32_t>(edges.FindIndex(edge));
            if (!ordinal) { continue; }
            // Repeated uses of one edge do not define a unique boundary direction.
            auto [entry, unique] = uses.try_emplace(ordinal, edge);
            if (!unique) { entry->second.Nullify(); }
        }
        std::vector<uint32_t> matches;
        for (const auto &[ordinal, edge] : uses) {
            if (!edge.IsNull() && mcg_subshape_key(shape, MCG_EDGE, ordinal) && straightEdgeEndpoints(edge, &plane)) {
                matches.push_back(ordinal);
            }
        }
        *count = matches.size();
        if (ordinals) {
            if (capacity < matches.size()) {
                return status(MCG_INVALID_INPUT, "The hinge edge ordinal buffer is too small.");
            }
            std::copy(matches.begin(), matches.end(), ordinals);
        }
        return status();
    });
}

MCGStatus mcg_projection_boundary_edges(const MCGShape *shape, const char *faceKey,
                                        uint32_t *ordinals, size_t capacity, size_t *count) {
    if (!count || (!ordinals && capacity != 0)) {
        return status(MCG_INVALID_INPUT, "An edge count and a valid ordinal buffer are required.");
    }
    *count = 0;
    return guarded([&] {
        TopoDS_Face face;
        gp_Pln plane;
        const auto support = orientedPlanarFace(shape, faceKey, face, plane);
        if (support.code != MCG_OK) { return support; }

        ShapeMap solidEdges;
        TopExp::MapShapes(shape->solid, TopAbs_EDGE, solidEdges);
        std::set<uint32_t> boundary;
        const auto included = [](const TopoDS_Shape &part) {
            return part.Orientation() == TopAbs_FORWARD || part.Orientation() == TopAbs_REVERSED;
        };
        for (TopoDS_Iterator wires(face); wires.More(); wires.Next()) {
            const auto &wire = wires.Value();
            if (!included(wire)) { continue; }
            if (wire.ShapeType() != TopAbs_WIRE || !BRep_Tool::IsClosed(wire)) {
                return status(MCG_UNSUPPORTED_TOPOLOGY, "The face boundary must contain closed wires.", MCG_INPUT_SUPPORT);
            }
            bool hasEdges = false;
            for (TopoDS_Iterator edges(wire); edges.More(); edges.Next()) {
                const auto &item = edges.Value();
                if (!included(item)) { continue; }
                if (item.ShapeType() != TopAbs_EDGE) {
                    return status(MCG_UNSUPPORTED_TOPOLOGY, "The face boundary does not contain ordinary edges.", MCG_INPUT_EDGES);
                }
                const auto &edge = TopoDS::Edge(item);
                if (!BRep_Tool::IsGeometric(edge) || BRep_Tool::Degenerated(edge)) {
                    return status(MCG_UNSUPPORTED_TOPOLOGY, "The face has a degenerate boundary edge.", MCG_INPUT_EDGES);
                }
                const auto ordinal = static_cast<uint32_t>(solidEdges.FindIndex(edge));
                if (!ordinal || !mcg_subshape_key(shape, MCG_EDGE, ordinal) || !boundary.insert(ordinal).second) {
                    return status(MCG_REFERENCE_ERROR, "A face boundary edge is missing or ambiguous.", MCG_INPUT_EDGES);
                }
                hasEdges = true;
            }
            if (!hasEdges) {
                return status(MCG_UNSUPPORTED_TOPOLOGY, "The face has an empty boundary wire.", MCG_INPUT_SUPPORT);
            }
        }
        if (boundary.empty()) {
            return status(MCG_UNSUPPORTED_TOPOLOGY, "The face has no closed boundary to project.", MCG_INPUT_SUPPORT);
        }
        if (ordinals) {
            if (capacity < boundary.size()) {
                return status(MCG_INVALID_INPUT, "The face boundary edge buffer is too small.");
            }
            std::copy(boundary.begin(), boundary.end(), ordinals);
        }
        *count = boundary.size();
        return status();
    });
}

MCGStatus mcg_face_hinge(const MCGShape *shape, const char *faceKey, const char *edgeKey,
                         MCGPoint *start, MCGPoint *end, MCGPoint *normal) {
    if (!start || !end || !normal) {
        return status(MCG_INVALID_INPUT, "Endpoints and a normal output are required.");
    }
    return guarded([&] {
        TopoDS_Face face;
        gp_Pln plane;
        const auto support = orientedPlanarFace(shape, faceKey, face, plane);
        if (support.code != MCG_OK) { return support; }
        const auto *match = resolve(shape, TopAbs_EDGE, edgeKey);
        if (!match) {
            return status(MCG_REFERENCE_ERROR, "The hinge edge is missing or ambiguous.", MCG_INPUT_EDGES);
        }
        TopoDS_Edge use;
        // Exploration accumulates the face and wire orientations on the edge.
        for (TopExp_Explorer iter(face, TopAbs_EDGE); iter.More(); iter.Next()) {
            if (!iter.Current().IsSame(*match)) { continue; }
            if (!use.IsNull()) {
                return status(MCG_REFERENCE_ERROR, "The hinge edge has more than one use on this face.", MCG_INPUT_EDGES);
            }
            use = TopoDS::Edge(iter.Current());
        }
        const auto endpoints = use.IsNull() ? std::nullopt : straightEdgeEndpoints(use, &plane);
        if (!endpoints) {
            return status(MCG_REFERENCE_ERROR, "Choose a straight boundary edge on the support face.", MCG_INPUT_EDGES);
        }
        *start = point((*endpoints)[0]);
        *end = point((*endpoints)[1]);
        const auto &direction = plane.Axis().Direction();
        *normal = {direction.X(), direction.Y(), direction.Z()};
        return status();
    });
}

MCGStatus mcg_planar_face_contains(const MCGShape *shape, const char *key, MCGPoint location, int32_t *contains) {
    if (!contains) { return status(MCG_INVALID_INPUT, "A containment output is required."); }
    *contains = 0;
    return guarded([&] {
        const auto *match = resolve(shape, TopAbs_FACE, key);
        if (!match) { return status(MCG_REFERENCE_ERROR, "The support face is missing or ambiguous.", MCG_INPUT_SUPPORT); }
        const auto face = TopoDS::Face(*match);
        gp_Pln plane;
        if (!supportPlane(face, plane)) {
            return status(MCG_REFERENCE_ERROR, "The support face must be planar.", MCG_INPUT_SUPPORT);
        }
        const double limit = 100000 + tolerance;
        if (!(std::abs(location.x) <= limit && std::abs(location.y) <= limit && std::abs(location.z) <= limit)) { return status(); }
        const gp_Pnt point(location.x, location.y, location.z);
        if (plane.Distance(point) > tolerance) { return status(); }
        const BRepClass_FaceClassifier classifier(face, point, tolerance);
        *contains = classifier.State() == TopAbs_IN || classifier.State() == TopAbs_ON;
        return status();
    });
}

MCGStatus mcg_closest_point_on_planar_face(const MCGShape *shape, const char *key, MCGPoint location, MCGPoint *out) {
    if (!out || !std::isfinite(location.x) || !std::isfinite(location.y) || !std::isfinite(location.z)) {
        return status(MCG_INVALID_INPUT, "A finite placement point is required.");
    }
    return guarded([&] {
        const auto *match = resolve(shape, TopAbs_FACE, key);
        if (!match) { return status(MCG_REFERENCE_ERROR, "The support face is missing or ambiguous.", MCG_INPUT_SUPPORT); }
        const auto face = TopoDS::Face(*match);
        gp_Pln plane;
        if (!supportPlane(face, plane)) {
            return status(MCG_REFERENCE_ERROR, "The support face must be planar.", MCG_INPUT_SUPPORT);
        }
        const gp_Pnt candidate(location.x, location.y, location.z);
        if (plane.Distance(candidate) <= tolerance) {
            const BRepClass_FaceClassifier classifier(face, candidate, tolerance);
            if (classifier.State() == TopAbs_IN || classifier.State() == TopAbs_ON) {
                *out = location;
                return status();
            }
        }
        const BRepExtrema_DistShapeShape closest(BRepBuilderAPI_MakeVertex(candidate).Vertex(), face, Precision::Confusion());
        if (closest.IsDone()) {
            for (int index = 1; index <= closest.NbSolution(); ++index) {
                const auto &pointOnFace = closest.PointOnShape2(index);
                const BRepClass_FaceClassifier classifier(face, pointOnFace, tolerance);
                if (classifier.State() == TopAbs_IN || classifier.State() == TopAbs_ON) {
                    *out = point(pointOnFace);
                    return status();
                }
            }
        }
        return status(MCG_REFERENCE_ERROR, "Could not place the hole center on the selected face.", MCG_INPUT_SUPPORT);
    });
}

namespace {
using StockDescendants = std::array<std::vector<uint32_t>, 2>;

void relocateBooleanGeometry(MCGShape &shape, const TopLoc_Location &location) {
    shape.solid.Move(location);
    for (auto *tags : {&shape.tags, &shape.stableTags, &shape.referenceAliases, &shape.rigidReferenceAliases}) {
        for (auto &tag : *tags) { tag.shape.Move(location); }
    }
    for (auto &lineage : shape.faceLineage) { lineage.tag.shape.Move(location); }
}

struct CutPositionInputs {
    uint32_t count;
    // A position equal to count is occupied by this cutter at every position.
    const std::vector<uint32_t> &positionByCutter;
    std::vector<size_t> *redundantCutters = nullptr;
    StockDescendants *stockDescendants = nullptr;
};

enum class CutterStockContact { Effective, Miss, CoincidentMiss };

CutterStockContact cutterStockContact(const TopoDS_Shape &tool, const Bnd_Box &stockBounds,
                                      const TopoDS_Shape &stock, const ShapeMap &resultFaces,
                                      const ShapeMap &stockFaces, BRepAlgoAPI_Cut &cut) {
    Bnd_Box toolBounds;
    BRepBndLib::Add(tool, toolBounds, false);
    if (!stockBounds.IsVoid() && !toolBounds.IsVoid() && stockBounds.IsOut(toolBounds)) {
        return CutterStockContact::Miss;
    }
    bool touchesExistingBoundary = false;
    const auto createsMaterialBoundary = [&](const TopoDS_Shape &face) {
        if (!resultFaces.Contains(face)) { return false; }
        if (!stockFaces.Contains(face)) { return true; }
        touchesExistingBoundary = true;
        return false;
    };
    for (TopExp_Explorer faces(tool, TopAbs_FACE); faces.More(); faces.Next()) {
        const auto &face = faces.Current();
        if (createsMaterialBoundary(face)) { return CutterStockContact::Effective; }
        for (const auto &result : cut.Modified(face)) {
            if (createsMaterialBoundary(result)) { return CutterStockContact::Effective; }
        }
    }

    // Another copy can remove the same stock and hide this cutter's history.
    // A coincident old opening can also produce the same faces without new
    // material removal. Check the original target before reporting a miss.
    BRepAlgoAPI_Common common;
    NCollection_List<TopoDS_Shape> argument, tools;
    argument.Append(stock);
    tools.Append(tool);
    common.SetArguments(argument);
    common.SetTools(tools);
    common.SetNonDestructive(true);
    common.SetRunParallel(false);
    common.Build();
    if (!common.IsDone() || common.HasErrors() || common.HasWarnings() || common.Shape().IsNull()
        || TopExp_Explorer(common.Shape(), TopAbs_SOLID).More()) { return CutterStockContact::Effective; }
    return touchesExistingBoundary ? CutterStockContact::CoincidentMiss : CutterStockContact::Miss;
}

void diagnoseCutPositions(MCGShape &result, BRepAlgoAPI_Cut &cut, const std::vector<const MCGShape *> &inputs,
                          const CutPositionInputs &pattern) {
    const auto &stock = inputs.front()->solid;
    Bnd_Box stockBounds;
    BRepBndLib::Add(stock, stockBounds, false);
    ShapeMap resultFaces;
    TopExp::MapShapes(result.solid, TopAbs_FACE, resultFaces);
    ShapeMap stockFaces;
    for (TopExp_Explorer faces(stock, TopAbs_FACE); faces.More(); faces.Next()) {
        const auto &source = faces.Current();
        if (resultFaces.Contains(source)) { stockFaces.Add(source); }
        for (const auto &modified : cut.Modified(source)) {
            if (resultFaces.Contains(modified)) { stockFaces.Add(modified); }
        }
    }
    std::vector<MCGCutPositionEffect> effects(pattern.count, MCG_CUT_POSITION_NO_STOCK);
    for (size_t index = 1; index < inputs.size(); ++index) {
        const auto position = pattern.positionByCutter[index - 1];
        if (position < pattern.count && effects[position] != MCG_CUT_POSITION_NO_STOCK) { continue; }
        const auto contact = cutterStockContact(inputs[index]->solid, stockBounds, stock, resultFaces, stockFaces, cut);
        if (contact == CutterStockContact::CoincidentMiss && pattern.redundantCutters) {
            pattern.redundantCutters->push_back(index - 1);
        }
        if (contact != CutterStockContact::Effective) { continue; }
        if (position == pattern.count) {
            // The common footprint belongs to the seed and every copy.
            return;
        }
        effects[position] = MCG_CUT_POSITION_UNCLASSIFIED;
    }
    result.cutPatternDiagnostics = std::move(effects);
}

std::vector<uint32_t> uniqueStockDescendants(const TopoDS_Shape &stock, const TopoDS_Shape &result,
                                             TopAbs_ShapeEnum type, BRepAlgoAPI_Cut &cut) {
    ShapeMap inputShapes, resultShapes;
    TopExp::MapShapes(stock, type, inputShapes);
    TopExp::MapShapes(result, type, resultShapes);
    std::vector<uint32_t> descendants(static_cast<size_t>(inputShapes.Extent()) + 1);
    std::vector<size_t> sourceCounts(static_cast<size_t>(resultShapes.Extent()) + 1);
    for (int index = 1; index <= inputShapes.Extent(); ++index) {
        const auto &source = inputShapes(index);
        std::set<int> direct;
        if (const int unchanged = resultShapes.FindIndex(source)) { direct.insert(unchanged); }
        for (const auto &modified : cut.Modified(source)) {
            if (const int changed = resultShapes.FindIndex(modified)) { direct.insert(changed); }
        }
        for (const int item : direct) { ++sourceCounts[item]; }
        if (direct.size() == 1) { descendants[index] = static_cast<uint32_t>(*direct.begin()); }
    }
    for (auto &descendant : descendants) {
        if (sourceCounts[descendant] != 1) { descendant = 0; }
    }
    return descendants;
}

bool hasNonManifoldBoundaryEdge(const TopoDS_Shape &solid) {
    const auto isBoundary = [](const TopoDS_Shape &shape) {
        return shape.Orientation() == TopAbs_FORWARD || shape.Orientation() == TopAbs_REVERSED;
    };
    NCollection_DataMap<TopoDS_Shape, int, TopTools_ShapeMapHasher> uses;
    for (TopExp_Explorer faces(solid, TopAbs_FACE); faces.More(); faces.Next()) {
        if (!isBoundary(faces.Current())) { continue; }
        for (TopExp_Explorer edges(faces.Current(), TopAbs_EDGE); edges.More(); edges.Next()) {
            const auto &edge = TopoDS::Edge(edges.Current());
            if (!isBoundary(edge) || BRep_Tool::Degenerated(edge)) { continue; }
            // Count uses, including both appearances of a periodic seam on one face.
            // More than two uses leave zero-thickness stock even when BRepCheck accepts it.
            if (auto *count = uses.ChangeSeek(edge)) {
                if (++*count > 2) { return true; }
            } else { uses.Bind(edge, 1); }
        }
    }
    return false;
}

bool boundaryShellsShareVertex(const TopoDS_Shape &solid) {
    ShapeMap shells;
    TopExp::MapShapes(solid, TopAbs_SHELL, shells);
    if (shells.Extent() < 2) { return false; }

    NCollection_IndexedDataMap<TopoDS_Shape, NCollection_List<TopoDS_Shape>, TopTools_ShapeMapHasher> owners;
    TopExp::MapShapesAndUniqueAncestors(solid, TopAbs_VERTEX, TopAbs_SHELL, owners);
    for (int index = 1; index <= owners.Extent(); ++index) {
        int boundaryShells = 0;
        for (const auto &shell : owners.FindFromIndex(index)) {
            if ((shell.Orientation() == TopAbs_FORWARD || shell.Orientation() == TopAbs_REVERSED)
                && ++boundaryShells > 1) { return true; }
        }
    }
    return false;
}

bool cutExceedsToolBounds(const std::vector<const MCGShape *> &inputs, double removed, double margin) {
    Bnd_Box stock;
    BRepBndLib::Add(inputs.front()->solid, stock, false);
    if (stock.IsVoid() || stock.IsOpen()) { return false; }
    const auto minimum = stock.CornerMin(), maximum = stock.CornerMax();
    double remaining = removed - margin;
    for (auto input = inputs.begin() + 1; input != inputs.end(); ++input) {
        Bnd_Box tool;
        BRepBndLib::Add((*input)->solid, tool, false);
        if (tool.IsVoid() || tool.IsOpen()) { return false; }
        const auto low = tool.CornerMin(), high = tool.CornerMax();
        double intersection = 1;
        for (int axis = 1; axis <= 3; ++axis) {
            intersection *= std::max(0.0, std::min(maximum.Coord(axis), high.Coord(axis))
                                        - std::max(minimum.Coord(axis), low.Coord(axis)));
        }
        remaining -= intersection;
        if (remaining <= 0) { return false; }
    }
    return remaining > 0;
}

MCGStatus checkPatternAddition(const MCGProperties &before, const MCGProperties &after) {
    const double minimum = std::max(1e-6, before.volume * 1e-9);
    return after.volume - before.volume > minimum ? status()
        : status(MCG_NO_MATERIAL_EFFECT, "The pattern does not add measurable material to the target.");
}

// Match only retained shapes and same-type OCCT modifications. A source that
// splits into several descendants cannot keep its old selection key.
template <typename Operation>
void aliasBooleanSource(MCGShape &output, Operation &operation, const MCGShape &source) {
    const auto original = maps(source.solid);
    const auto joined = maps(output.solid);
    using Names = std::array<std::map<std::string, int>, 3>;
    const auto namesOf = [](const MCGShape &body, const std::array<ShapeMap, 3> &topology) {
        Names names;
        const auto record = [&](const ShapeTag &tag) {
            const auto type = std::find(selectable.begin(), selectable.end(), tag.shape.ShapeType());
            if (type == selectable.end()) { return; }
            const auto slot = static_cast<size_t>(type - selectable.begin());
            const auto ordinal = topology[slot].FindIndex(tag.shape);
            const auto [entry, inserted] = names[slot].try_emplace(tag.key, ordinal);
            if (!inserted && entry->second != ordinal) { entry->second = 0; }
        };
        for (const auto *tags : {&body.tags, &body.stableTags, &body.referenceAliases, &body.rigidReferenceAliases}) {
            for (const auto &tag : *tags) { record(tag); }
        }
        for (const auto &lineage : body.faceLineage) {
            if (lineage.published) { record(lineage.tag); }
        }
        return names;
    };
    const auto sourceNames = namesOf(source, original);
    auto joinedNames = namesOf(output, joined);
    for (size_t slot = 0; slot < original.size(); ++slot) {
        std::vector<int> descendants(original[slot].Extent() + 1);
        for (int index = 1; index <= original[slot].Extent(); ++index) {
            const auto &shape = original[slot](index);
            int destination = joined[slot].FindIndex(shape);
            for (const auto &changed : operation.Modified(shape)) {
                const auto candidate = joined[slot].FindIndex(changed);
                if (!candidate) { continue; }
                if (destination && destination != candidate) {
                    destination = 0;
                    break;
                }
                destination = candidate;
            }
            descendants[index] = destination;
        }
        for (const auto &[key, index] : sourceNames[slot]) {
            const int destination = descendants[index];
            if (!destination) { continue; }
            const auto append = [&](const std::string &name) {
                if (joinedNames[slot].try_emplace(name, destination).second) {
                    output.referenceAliases.push_back({joined[slot](destination), name, static_cast<uint32_t>(destination)});
                }
            };
            append(key);
            if (slot == MCG_FACE) {
                const bool retained = original[slot](index).IsSame(joined[slot](destination));
                append(subshapeKey("history", retained ? "retained" : "modified", {key}));
            }
        }
    }
}

enum class BooleanPolicy { standard, addingPattern, mirrorJoin, bodyPatternJoin, targetedSweep };

template <typename Algorithm, BooleanPolicy policy = BooleanPolicy::standard>
MCGStatus booleanResult(const MCGShape *target, const MCGShape *const *tools, size_t count, MCGShape **out,
                        const CutPositionInputs *pattern = nullptr) {
    constexpr bool allMembers = std::is_same_v<Algorithm, BOPAlgo_CellsBuilder>;
    constexpr bool intersect = std::is_same_v<Algorithm, BRepAlgoAPI_Common> || allMembers;
    constexpr bool cut = std::is_same_v<Algorithm, BRepAlgoAPI_Cut>;
    constexpr bool mirrorJoin = policy == BooleanPolicy::mirrorJoin;
    constexpr bool bodyPatternJoin = policy == BooleanPolicy::bodyPatternJoin;
    constexpr bool joinsCopies = mirrorJoin || bodyPatternJoin;
    constexpr bool targetedSweep = policy == BooleanPolicy::targetedSweep;
    if (!out) { return status(MCG_INVALID_INPUT, "A shape output is required."); }
    *out = nullptr;
    if (!target) { return status(MCG_MISSING_INPUT, "Select a target body.", MCG_INPUT_TARGET); }
    if (!tools || !count) { return status(MCG_MISSING_INPUT, "Select a tool.", MCG_INPUT_TOOL); }
    return guarded([&] {
        std::vector<const MCGShape *> inputs{target};
        for (size_t i = 0; i < count; ++i) {
            if (!tools[i]) { return status(MCG_MISSING_INPUT, "The tool is missing.", MCG_INPUT_TOOL); }
            inputs.push_back(tools[i]);
        }
        MCGProperties before{};
        auto check = oneValidSolid(target->solid, before);
        if (check.code != MCG_OK) { return check; }
        double referenceVolume = before.volume;
        double combinedVolume = 2 * before.volume;
        if constexpr (bodyPatternJoin) {
            combinedVolume = before.volume;
            for (size_t index = 1; index < inputs.size(); ++index) {
                MCGProperties copy{};
                check = oneValidSolid(inputs[index]->solid, copy);
                if (check.code != MCG_OK) { return check; }
                combinedVolume += copy.volume;
            }
        }
        if constexpr (intersect) {
            for (size_t index = 1; index < inputs.size(); ++index) {
                MCGProperties tool{};
                check = oneValidSolid(inputs[index]->solid, tool);
                if (check.code != MCG_OK) { return check; }
                referenceVolume = std::min(referenceVolume, tool.volume);
            }
        }
        // Intersect measures the resulting region directly, so it does not
        // need the larger floor used for differences of measured volumes.
        const double minimum = std::max(intersect ? 1e-15 : 1e-6, referenceVolume * 1e-9);
        const auto attempt = [&](const std::vector<const MCGShape *> &placedInputs, const TopLoc_Location &toWorld,
                                 bool simplify) {
            return guarded([&] {
                NCollection_List<TopoDS_Shape> arguments, profiles;
                arguments.Append(placedInputs.front()->solid);
                for (auto input = placedInputs.begin() + 1; input != placedInputs.end(); ++input) {
                    profiles.Append((*input)->solid);
                }
                const auto build = [&](auto &operation) {
                    operation.SetArguments(arguments);
                    operation.SetTools(profiles);
                    operation.SetNonDestructive(true);
                    operation.SetRunParallel(false);
                    operation.Build();
                    return operation.IsDone() && !operation.HasErrors();
                };
                if constexpr (std::is_same_v<Algorithm, BRepAlgoAPI_Fuse> && !joinsCopies) {
                    BRepAlgoAPI_Common common;
                    if (!build(common)) { return status(MCG_KERNEL_ERROR, "OCCT could not compute the overlap."); }
                    GProp_GProps overlap;
                    BRepGProp::VolumeProperties(common.Shape(), overlap);
                    if (!std::isfinite(overlap.Mass()) || overlap.Mass() <= minimum) {
                        return status(MCG_NO_MATERIAL_EFFECT, "Join requires a measurable overlap with the target.");
                    }
                }
                Algorithm operation;
                if constexpr (allMembers) {
                    // OCCT Common keeps the overlap of two *groups*. An all-body
                    // intersection keeps only cells shared by every individual input.
                    for (const auto &profile : profiles) { arguments.Append(profile); }
                    operation.SetArguments(arguments);
                    operation.SetNonDestructive(true);
                    operation.SetRunParallel(false);
                    operation.Perform();
                    if (operation.HasErrors()) { return status(MCG_KERNEL_ERROR, "OCCT could not find the volume shared by all the bodies."); }
                    // Selecting cells refreshes their history. With immediate
                    // boundary removal OCCT skips that refresh for a lone cell.
                    operation.AddToResult(arguments, {}, 1);
                    operation.RemoveInternalBoundaries();
                    if (operation.HasErrors()) { return status(MCG_KERNEL_ERROR, "OCCT could not combine the shared volumes."); }
                } else if (!build(operation)) {
                    return status(MCG_KERNEL_ERROR, "OCCT could not combine the solids.");
                }
                double joinedVolume = 0;
                if constexpr (joinsCopies) {
                    MCGProperties joined{};
                    const auto valid = oneValidSolid(operation.Shape().Moved(toWorld), joined);
                    if (valid.code == MCG_MULTIPLE_RESULTS || valid.code == MCG_EMPTY_RESULT) {
                        return status(MCG_MULTIPLE_RESULTS,
                                      mirrorJoin ? "Choose a mirror plane where the halves share a face or overlap."
                                                 : "The source and pattern copies must form one connected solid through face contact or overlap.",
                                      mirrorJoin ? MCG_INPUT_AMOUNT : MCG_INPUT_NONE);
                    }
                    if (valid.code != MCG_OK) { return valid; }
                    if (joined.volume - before.volume <= minimum) {
                        return status(MCG_NO_MATERIAL_EFFECT,
                                      mirrorJoin ? "The reflection adds no measurable material to the source."
                                                 : "The pattern does not add measurable material to the source.",
                                      mirrorJoin ? MCG_INPUT_AMOUNT : MCG_INPUT_NONE);
                    }
                    const double volumeTolerance = std::max(minimum, (mirrorJoin ? before.volume : combinedVolume) * 1e-7);
                    if (joined.volume - combinedVolume > volumeTolerance) {
                        return status(MCG_INVALID_SHAPE,
                                      mirrorJoin ? "The joined mirror exceeds the combined volume of the halves."
                                                 : "The joined pattern exceeds the combined volume of its bodies.");
                    }
                    joinedVolume = joined.volume;
                    if (simplify) { operation.SimplifyResult(); }
                }
                MCGProperties after{};
                const auto resultCheck = oneValidSolid(operation.Shape().Moved(toWorld), after);
                if constexpr (intersect) {
                    if (resultCheck.code == MCG_EMPTY_RESULT || (resultCheck.code == MCG_OK && after.volume <= minimum)) {
                        const char *message = allMembers
                            ? "Intersect requires a solid volume shared by every selected body."
                            : "Intersect requires a shared solid volume. Choose overlapping bodies.";
                        return status(MCG_NO_MATERIAL_EFFECT, message, MCG_INPUT_TOOL);
                    }
                    if (resultCheck.code == MCG_OK && after.volume - referenceVolume > std::max(minimum, referenceVolume * 1e-7)) {
                        return status(MCG_INVALID_SHAPE, "The intersection exceeds the volume of an input body.");
                    }
                }
                if (resultCheck.code != MCG_OK) { return resultCheck; }
                if constexpr (joinsCopies) {
                    if (std::abs(after.volume - joinedVolume) > std::max(minimum, joinedVolume * 1e-7)) {
                        return status(MCG_INVALID_SHAPE,
                                      mirrorJoin ? "Removing the mirror seam changed the joined volume."
                                                 : "Removing the pattern seams changed the joined volume.");
                    }
                }
                if constexpr (policy == BooleanPolicy::addingPattern) {
                    const auto addition = checkPatternAddition(before, after);
                    if (addition.code != MCG_OK) { return addition; }
                }
                if constexpr (targetedSweep && !cut) {
                    if (after.volume - before.volume <= minimum) {
                        return status(MCG_NO_MATERIAL_EFFECT, "The sweep adds no measurable material. Move or enlarge the sweep "
                                                             "so it extends beyond the target while still overlapping it.");
                    }
                }
                if constexpr (cut) {
                    const auto removed = before.volume - after.volume;
                    if (removed <= minimum) {
                        return status(MCG_NO_MATERIAL_EFFECT, "The cut does not remove a measurable volume.");
                    }
                    // A topologically valid OCCT result can still contain the wrong region.
                    // Bound the possible removal conservatively, counting overlaps in full.
                    if (cutExceedsToolBounds(placedInputs, removed, std::max(minimum, removed * 1e-7))) {
                        return status(MCG_INVALID_SHAPE, "The cut result exceeds the space covered by its tools. Adjust the cut inputs.");
                    }
                }
                auto result = std::make_unique<MCGShape>();
                result->solid = soleSolid(operation.Shape());
                if (hasNonManifoldBoundaryEdge(result->solid)) {
                    return status(MCG_INVALID_SHAPE, "The operation creates a zero-thickness edge. Adjust the inputs to leave material or cut through it.");
                }
                if (boundaryShellsShareVertex(result->solid)) {
                    return status(MCG_INVALID_SHAPE, "The operation creates a zero-thickness point where boundary shells touch. "
                                                     "Adjust the inputs to leave material or cut through it.");
                }
                result->bodyKey = target->bodyKey;
                mapHistory(*result, operation, placedInputs);
                if constexpr (joinsCopies || targetedSweep) { aliasBooleanSource(*result, operation, *placedInputs.front()); }
                if constexpr (cut) {
                    if (pattern) {
                        // A diagnostic with insufficient evidence must not reject a valid cut.
                        guarded([&] {
                            diagnoseCutPositions(*result, operation, placedInputs, *pattern);
                            if (pattern->stockDescendants
                                && (!pattern->redundantCutters || !pattern->redundantCutters->empty())) {
                                for (const auto slot : {MCG_FACE, MCG_EDGE}) {
                                    (*pattern->stockDescendants)[slot] =
                                        uniqueStockDescendants(placedInputs.front()->solid, result->solid, selectable[slot], operation);
                                }
                            }
                            return status();
                        });
                    }
                }
                if (!toWorld.IsIdentity()) { relocateBooleanGeometry(*result, toWorld); }
                *out = result.release();
                return status();
            });
        };

        const auto atPlacement = [&](const std::vector<const MCGShape *> &placedInputs, const TopLoc_Location &toWorld) {
            const auto result = attempt(placedInputs, toWorld, joinsCopies);
            if constexpr (joinsCopies) {
                if (result.code == MCG_INVALID_SHAPE || result.code == MCG_KERNEL_ERROR) {
                    // Keep the exact joined B-rep if simplification is not valid.
                    return attempt(placedInputs, toWorld, false);
                }
            }
            return result;
        };
        const auto worldResult = atPlacement(inputs, {});
        if (worldResult.code == MCG_OK) { return worldResult; }

        // An intersection far from the origin can disappear in OCCT's world-space
        // calculation. Retry near the stock using a shared location, so both the
        // original topology and the exact ancestry returned by the Boolean survive.
        // Keep successful world-space results and their existing provenance.
        const auto &lo = before.minimum, &hi = before.maximum;
        const gp_Vec center(std::round((lo.x + hi.x) / 2), std::round((lo.y + hi.y) / 2), std::round((lo.z + hi.z) / 2));
        const double span = std::max({hi.x - lo.x, hi.y - lo.y, hi.z - lo.z});
        if (std::max({std::abs(center.X()), std::abs(center.Y()), std::abs(center.Z())}) <= span) { return worldResult; }
        gp_Trsf shift;
        shift.SetTranslation(-center);
        const TopLoc_Location toLocal(shift);
        std::vector<MCGShape> local;
        local.reserve(inputs.size());
        std::vector<const MCGShape *> localInputs;
        localInputs.reserve(inputs.size());
        for (const auto *input : inputs) {
            local.push_back(*input);
            relocateBooleanGeometry(local.back(), toLocal);
            localInputs.push_back(&local.back());
        }
        const auto localResult = atPlacement(localInputs, toLocal.Inverted());
        return localResult.code == MCG_OK ? localResult : worldResult;
    });
}

}

MCGStatus mcg_cut(const MCGShape *target, const MCGShape *const *tools, size_t count, MCGShape **out) {
    return booleanResult<BRepAlgoAPI_Cut>(target, tools, count, out);
}

MCGStatus mcg_apply_sweep(const MCGShape *target, const MCGShape *tool, MCGSweepMode mode, MCGShape **out) {
    switch (mode) {
        case MCG_SWEEP_JOIN: return booleanResult<BRepAlgoAPI_Fuse, BooleanPolicy::targetedSweep>(target, &tool, 1, out);
        case MCG_SWEEP_CUT: return booleanResult<BRepAlgoAPI_Cut, BooleanPolicy::targetedSweep>(target, &tool, 1, out);
        default:
            if (out) { *out = nullptr; }
            return status(MCG_INVALID_INPUT, "Choose Join or Cut for a sweep with a target.");
    }
}

MCGStatus mcg_intersect(const MCGShape *target, const MCGShape *tool, MCGShape **out) {
    return mcg_intersect_many(target, &tool, 1, out);
}

MCGStatus mcg_intersect_many(const MCGShape *target, const MCGShape *const *tools, size_t count, MCGShape **out) {
    if (count <= 1) { return booleanResult<BRepAlgoAPI_Common>(target, tools, count, out); }
    return booleanResult<BOPAlgo_CellsBuilder>(target, tools, count, out);
}

namespace {
struct ShellSide {
    gp_Pnt2d first, last;
    std::string source;
};

struct ShellRound {
    gp_Pnt2d first, last, middle, center;
    double radius, span;
    bool closed;
    std::string source;
};

struct ShellBoundary {
    std::vector<ShellSide> lines;
    std::vector<ShellRound> rounds;
    Strings walls;
    bool prismatic = true;
};

struct RadialShellOutline {
    gp_Pnt2d first, last;
    double radius, length;
    std::array<std::string, 2> sides, rounds;

    double area(double inset = 0) const {
        const double r = radius - inset;
        return fullCircle / 2 * r * r + 2 * r * length;
    }
};

struct ShellOutline {
    struct Corner {
        gp_Pnt2d center, horizontalTangent, verticalTangent;
        double radius;
        gp_Vec2d outward;
    };

    double left, right, bottom, top;
    std::array<std::string, 4> sides;
    // Counterclockwise from the lower-left corner. A rectangle has zero radii.
    std::array<double, 4> radii{};
    std::array<std::string, 4> rounds;

    Corner corner(size_t index, double inset = 0) const {
        const bool isLeft = index == 0 || index == 3, isBottom = index < 2;
        const double x = isLeft ? left : right, y = isBottom ? bottom : top;
        const double dx = isLeft ? 1 : -1, dy = isBottom ? 1 : -1;
        const double outerRadius = radii[index], radius = outerRadius > 0 ? outerRadius - inset : 0;
        const double fromBounds = outerRadius > 0 ? outerRadius : inset;
        const gp_Pnt2d center(x + dx * fromBounds, y + dy * fromBounds);
        return {center, {center.X(), center.Y() - dy * radius}, {center.X() - dx * radius, center.Y()},
                radius, gp_Vec2d(-dx, -dy)};
    }

    std::array<gp_Pnt2d, 2> side(size_t index, double inset = 0) const {
        const auto first = corner(index, inset), last = corner((index + 1) % 4, inset);
        if (index % 2 == 0) { return {first.horizontalTangent, last.horizontalTangent}; }
        return {first.verticalTangent, last.verticalTangent};
    }

    double area(double inset = 0) const {
        double area = (width() - 2 * inset) * (height() - 2 * inset);
        for (const double radius : radii) {
            if (radius > 0) { area -= (1 - fullCircle / 8) * std::pow(radius - inset, 2); }
        }
        return area;
    }

    double width() const { return right - left; }
    double height() const { return top - bottom; }
    bool isRounded() const { return radii.front() > 0; }
};

double taperedShellVolume(const ShellOutline &first, const ShellOutline &last, double depth) {
    // Both spans and corner radii are linear, so the section area is quadratic.
    double middleArea = (first.width() + last.width()) * (first.height() + last.height()) / 4;
    for (size_t index = 0; index < first.radii.size(); ++index) {
        const double radius = (first.radii[index] + last.radii[index]) / 2;
        middleArea -= (1 - fullCircle / 8) * radius * radius;
    }
    return depth * (first.area() + 4 * middleArea + last.area()) / 6;
}

struct TaperedShellOutline {
    ShellOutline opening, opposite;

    double area() const { return opening.area(); }

    ShellOutline inset(double depth, double station, double thickness) const {
        const auto bound = [=](double first, double last, double direction) {
            const double slope = (last - first) / depth;
            // A perpendicular wall offset projects onto a cap plane with
            // this factor, which differs for each wall of an asymmetric taper.
            return first + slope * station + direction * thickness * std::hypot(1.0, slope);
        };
        ShellOutline result{bound(opening.left, opposite.left, 1), bound(opening.right, opposite.right, -1),
                            bound(opening.bottom, opposite.bottom, 1), bound(opening.top, opposite.top, -1),
                            opening.sides, {}, opening.rounds};
        if (opening.isRounded()) {
            for (size_t index = 0; index < result.radii.size(); ++index) {
                result.radii[index] = bound(opening.radii[index], opposite.radii[index], -1);
            }
        }
        return result;
    }
};

double circularFrustumVolume(double firstRadius, double lastRadius, double depth) {
    return fullCircle / 2 * depth * (firstRadius * firstRadius + firstRadius * lastRadius + lastRadius * lastRadius) / 3;
}

struct ConicalShellOutline {
    gp_Pnt2d center;
    double openingRadius, oppositeRadius;
    std::string wall;

    double area() const { return fullCircle / 2 * openingRadius * openingRadius; }
    double slope(double depth) const { return (oppositeRadius - openingRadius) / depth; }
};

int wireCount(const TopoDS_Shape &face) {
    ShapeMap wires;
    TopExp::MapShapes(face, TopAbs_WIRE, wires);
    return wires.Extent();
}

struct ShellTopology {
    ShapeMap faces;
    NCollection_IndexedDataMap<TopoDS_Shape, NCollection_List<TopoDS_Shape>, TopTools_ShapeMapHasher> incident;

    explicit ShellTopology(const TopoDS_Shape &solid) {
        TopExp::MapShapes(solid, TopAbs_FACE, faces);
        TopExp::MapShapesAndUniqueAncestors(solid, TopAbs_EDGE, TopAbs_FACE, incident);
    }
};

std::optional<ShellBoundary> shellBoundary(const MCGShape &target, const ShellTopology &topology,
                                           const TopoDS_Face &cap, const gp_Ax3 &basis) {
    if (wireCount(cap) != 1) { return std::nullopt; }
    ShapeMap edges;
    TopExp::MapShapes(BRepTools::OuterWire(cap), TopAbs_EDGE, edges);
    if (edges.Extent() != 1 && edges.Extent() != 4 && edges.Extent() != 8) { return std::nullopt; }
    const auto local = [&](const gp_Pnt &point) {
        const gp_Vec relative(basis.Location(), point);
        return gp_Pnt2d(relative.Dot(gp_Vec(basis.XDirection())), relative.Dot(gp_Vec(basis.YDirection())));
    };
    ShellBoundary boundary;
    for (int index = 1; index <= edges.Extent(); ++index) {
        const auto edge = TopoDS::Edge(edges(index));
        const auto *neighbors = topology.incident.Seek(edge);
        if (!neighbors || neighbors->Size() != 2 || !BRep_Tool::IsGeometric(edge) || BRep_Tool::Degenerated(edge)) {
            return std::nullopt;
        }
        const auto &side = neighbors->First().IsSame(cap) ? neighbors->Last() : neighbors->First();
        if (side.IsSame(cap) || side.ShapeType() != TopAbs_FACE) { return std::nullopt; }
        const auto *key = mcg_subshape_key(&target, MCG_FACE, static_cast<uint32_t>(topology.faces.FindIndex(side)));
        if (!key) { return std::nullopt; }
        boundary.walls.insert(key);
        const BRepAdaptor_Surface wall(TopoDS::Face(side));
        const BRepAdaptor_Curve curve(edge);
        const double first = curve.FirstParameter(), last = curve.LastParameter();
        if (!(last > first) || !std::isfinite(last - first)) { return std::nullopt; }
        const auto a = local(curve.Value(first)), b = local(curve.Value(last));
        switch (curve.GetType()) {
        case GeomAbs_Line:
            boundary.lines.push_back({a, b, key});
            boundary.prismatic &= wall.GetType() == GeomAbs_Plane
                && std::abs(wall.Plane().Axis().Direction().Dot(basis.Direction())) <= 1e-8;
            break;
        case GeomAbs_Circle: {
            const auto circle = curve.Circle();
            const bool closed = std::abs(last - first - fullCircle) <= 1e-8 && BRep_Tool::IsClosed(edge);
            if (circle.Radius() <= Precision::Confusion()) { return std::nullopt; }
            boundary.rounds.push_back({a, b, local(curve.Value(first + (last - first) / 2)), local(circle.Location()),
                                       circle.Radius(), last - first, closed, key});
            boundary.prismatic &= wall.GetType() == GeomAbs_Cylinder
                && wall.Cylinder().Axis().Direction().IsParallel(basis.Direction(), 1e-8);
            break;
        }
        default: return std::nullopt;
        }
    }
    boundary.prismatic &= topology.faces.Extent() == edges.Extent() + 2
        && boundary.walls.size() == static_cast<size_t>(edges.Extent());
    return boundary;
}

bool shellEndsMatch(const gp_Pnt2d &a, const gp_Pnt2d &b, const gp_Pnt2d &p, const gp_Pnt2d &q) {
    const double limit = Precision::Confusion();
    return (a.Distance(p) <= limit && b.Distance(q) <= limit)
        || (a.Distance(q) <= limit && b.Distance(p) <= limit);
}

std::optional<RadialShellOutline> radialShellOutline(const ShellBoundary &boundary) {
    const auto &rounds = boundary.rounds;
    if (boundary.lines.empty() && rounds.size() == 1 && rounds.front().closed) {
        const auto &circle = rounds.front();
        return RadialShellOutline{circle.center, circle.center, circle.radius, 0, {}, {circle.source, {}}};
    }
    if (boundary.lines.size() != 2 || rounds.size() != 2) { return std::nullopt; }
    const auto &first = rounds[0], &last = rounds[1];
    const double match = Precision::Confusion();
    const gp_Vec2d axis(first.center, last.center);
    const double length = axis.Magnitude();
    if (length <= match || std::abs(first.radius - last.radius) > match) { return std::nullopt; }
    const gp_Vec2d longitudinal = axis / length;
    const gp_Vec2d normal(-longitudinal.Y(), longitudinal.X());
    const double radius = first.radius;
    const auto lowerFirst = first.center.Translated(-normal * radius);
    const auto lowerLast = last.center.Translated(-normal * radius);
    const auto upperFirst = first.center.Translated(normal * radius);
    const auto upperLast = last.center.Translated(normal * radius);
    // Tangent endpoints alone cannot tell a convex end cap from an inward arc.
    if (std::abs(first.span - fullCircle / 2) > 1e-8 || std::abs(last.span - fullCircle / 2) > 1e-8
        || first.middle.Distance(first.center.Translated(-longitudinal * radius)) > match
        || last.middle.Distance(last.center.Translated(longitudinal * radius)) > match
        || !shellEndsMatch(first.first, first.last, lowerFirst, upperFirst)
        || !shellEndsMatch(last.first, last.last, lowerLast, upperLast)) { return std::nullopt; }
    const auto &sides = boundary.lines;
    const auto isLower = [&](const ShellSide &side) {
        return shellEndsMatch(side.first, side.last, lowerFirst, lowerLast);
    };
    const size_t lower = isLower(sides[0]) ? 0 : 1;
    const size_t upper = 1 - lower;
    if (!isLower(sides[lower]) || !shellEndsMatch(sides[upper].first, sides[upper].last, upperFirst, upperLast)) {
        return std::nullopt;
    }
    return RadialShellOutline{first.center, last.center, radius, length, {sides[lower].source, sides[upper].source},
                              {first.source, last.source}};
}

std::optional<ShellOutline> shellOutline(const ShellBoundary &boundary) {
    const double match = Precision::Confusion();
    const auto &rounds = boundary.rounds;
    std::vector<ShellSide> horizontal, vertical;
    for (const auto &line : boundary.lines) {
        const double dx = std::abs(line.first.X() - line.last.X()), dy = std::abs(line.first.Y() - line.last.Y());
        if (dy <= match && dx > match) { horizontal.push_back(line); }
        else if (dx <= match && dy > match) { vertical.push_back(line); }
        else { return std::nullopt; }
    }
    if (horizontal.size() != 2 || vertical.size() != 2 || (rounds.size() != 0 && rounds.size() != 4)) {
        return std::nullopt;
    }
    if (horizontal[0].first.Y() > horizontal[1].first.Y()) { std::swap(horizontal[0], horizontal[1]); }
    if (vertical[0].first.X() > vertical[1].first.X()) { std::swap(vertical[0], vertical[1]); }
    const std::array<ShellSide, 4> sides{horizontal[0], vertical[1], horizontal[1], vertical[0]};
    ShellOutline outline{vertical[0].first.X(), vertical[1].first.X(),
                         horizontal[0].first.Y(), horizontal[1].first.Y(),
                         {sides[0].source, sides[1].source, sides[2].source, sides[3].source}};
    for (const auto &round : rounds) {
        // An inward offset of a convex quarter circle stays concentric.
        // Reject arcs that only have the right endpoints but bulge elsewhere.
        if (std::abs(round.span - fullCircle / 4) > 1e-8) { return std::nullopt; }
        size_t matched = 4;
        for (size_t index = 0; index < 4; ++index) {
            auto candidate = outline;
            candidate.radii[index] = round.radius;
            const auto corner = candidate.corner(index);
            const auto middle = corner.center.Translated(corner.outward * (round.radius / std::sqrt(2.0)));
            if (corner.center.Distance(round.center) <= match && middle.Distance(round.middle) <= match
                && shellEndsMatch(round.first, round.last, corner.horizontalTangent, corner.verticalTangent)) {
                if (matched != 4 || outline.radii[index] != 0) { return std::nullopt; }
                matched = index;
            }
        }
        if (matched == 4) { return std::nullopt; }
        outline.radii[matched] = round.radius;
        outline.rounds[matched] = round.source;
    }
    for (size_t index = 0; index < 4; ++index) {
        const auto expected = outline.side(index);
        const gp_Vec2d delta(expected[0], expected[1]);
        const std::array<double, 4> lengths{delta.X(), delta.Y(), -delta.X(), -delta.Y()};
        if (lengths[index] <= match || !shellEndsMatch(sides[index].first, sides[index].last, expected[0], expected[1])) {
            return std::nullopt;
        }
    }
    return outline;
}

std::string shellWallKey(const std::string &feature, const std::string &source) {
    return subshapeKey("history", "shell-wall", {feature, source});
}

ProfileCurve shellWallProfileCurve(const MCGCurve &curve, const std::string &source, const std::string &feature) {
    auto edge = profileCurve(curve);
    edge.key = shellWallKey(feature, source);
    return edge;
}

std::vector<ProfileCurve> shellCavityProfile(const ShellOutline &outline, double thickness, const std::string &feature) {
    std::vector<ProfileCurve> profile;
    profile.reserve(8);
    const double quarterTurn = fullCircle / 4;
    for (size_t index = 0; index < 4; ++index) {
        const auto side = outline.side(index, thickness);
        MCGCurve line{};
        line.kind = MCG_LINE;
        line.start = {side[0].X(), side[0].Y()};
        line.end = {side[1].X(), side[1].Y()};
        profile.push_back(shellWallProfileCurve(line, outline.sides[index], feature));

        const auto next = (index + 1) % 4;
        if (outline.radii[next] == 0) { continue; }
        const auto corner = outline.corner(next, thickness);
        MCGCurve arc{};
        arc.kind = MCG_ARC;
        arc.center = {corner.center.X(), corner.center.Y()};
        arc.radius = corner.radius;
        arc.startAngle = (static_cast<double>(next) - 2) * quarterTurn;
        arc.sweep = quarterTurn;
        profile.push_back(shellWallProfileCurve(arc, outline.rounds[next], feature));
    }
    return profile;
}

std::vector<ProfileCurve> shellCavityProfile(const RadialShellOutline &outline, double thickness,
                                            const std::string &feature) {
    const double radius = outline.radius - thickness;
    if (outline.length == 0) {
        MCGCurve circle{};
        circle.kind = MCG_CIRCLE;
        circle.center = {outline.first.X(), outline.first.Y()};
        circle.radius = radius;
        return {shellWallProfileCurve(circle, outline.rounds[0], feature)};
    }

    const gp_Vec2d axis(outline.first, outline.last);
    const gp_Vec2d offset = gp_Vec2d(-axis.Y(), axis.X()) * (radius / outline.length);
    const double halfTurn = fullCircle / 2;
    const double lower = std::atan2(axis.Y(), axis.X()) - halfTurn / 2;
    const auto line = [&](const gp_Pnt2d &start, const gp_Pnt2d &end, size_t side) {
        MCGCurve curve{};
        curve.kind = MCG_LINE;
        curve.start = {start.X(), start.Y()};
        curve.end = {end.X(), end.Y()};
        return shellWallProfileCurve(curve, outline.sides[side], feature);
    };
    const auto arc = [&](const gp_Pnt2d &center, double start, size_t round) {
        MCGCurve curve{};
        curve.kind = MCG_ARC;
        curve.center = {center.X(), center.Y()};
        curve.radius = radius;
        curve.startAngle = start;
        curve.sweep = halfTurn;
        return shellWallProfileCurve(curve, outline.rounds[round], feature);
    };
    return {
        line(outline.first.Translated(-offset), outline.last.Translated(-offset), 0),
        arc(outline.last, lower, 1),
        line(outline.last.Translated(offset), outline.first.Translated(offset), 1),
        arc(outline.first, lower + halfTurn, 0),
    };
}

TopoDS_Shape shellRelatedFace(const MCGShape &result, const std::string &inputKey) {
    TopoDS_Shape face;
    for (const char *role : {"retained", "modified", "generated"}) {
        const auto key = subshapeKey("history", role, {inputKey});
        const auto *match = resolve(&result, TopAbs_FACE, key.c_str());
        if (!match) { continue; }
        if (!face.IsNull() && !face.IsSame(*match)) { return {}; }
        face = *match;
    }
    return face;
}

void publishSemanticFaceKey(MCGShape &result, const TopoDS_Shape &face, const std::string &key) {
    // Keep the history-derived aliases while publishing the semantic name.
    for (auto *tags : {&result.tags, &result.stableTags}) {
        for (auto &tag : *tags) {
            if (!tag.shape.IsSame(face) || tag.key == key) { continue; }
            result.referenceAliases.push_back(tag);
            tag.key = key;
        }
    }
}

bool shellCapMatches(const TopoDS_Shape &face, const gp_Pnt &location, const gp_Dir &normal, int wires) {
    gp_Pln plane;
    return !face.IsNull() && wireCount(face) == wires && supportPlane(TopoDS::Face(face), plane)
        && plane.Axis().Direction().IsEqual(normal, 1e-8) && plane.Distance(location) <= tolerance;
}

using ShellSection = std::variant<ShellOutline, RadialShellOutline, TaperedShellOutline, ConicalShellOutline>;

struct ShellOpeningPlan {
    gp_Ax3 basis;
    gp_Dir outward;
    TopoDS_Face cap;
    std::string key;
    double depth;
    ShellSection section;
};

MCGStatus unsupportedAuthoredShell() {
    return status(MCG_UNSUPPORTED_TOPOLOGY,
        "Shell requires an unmodified rectangular, rounded rectangular, circular, or obround extrusion without holes.",
        MCG_INPUT_TARGET);
}

TopLoc_Location shellLocalFrame(const MCGProperties &before) {
    // Work close to the stock to preserve narrow walls on relocated sketch planes.
    const auto &lo = before.minimum, &hi = before.maximum;
    const gp_Vec center(std::round((lo.x + hi.x) / 2), std::round((lo.y + hi.y) / 2), std::round((lo.z + hi.z) / 2));
    gp_Trsf shift;
    shift.SetTranslation(-center);
    return TopLoc_Location(shift);
}

gp_Pnt shellCapOrigin(const gp_Pln &plane) {
    const gp_Vec normal(plane.Axis().Direction());
    return gp_Pnt().Translated(normal * gp_Vec(gp_Pnt(), plane.Location()).Dot(normal));
}

std::optional<double> shellPrismDepth(const gp_Pln &opening, const gp_Pln &opposite) {
    const auto &outward = opening.Axis().Direction();
    const double depth = gp_Vec(opposite.Location(), opening.Location()).Dot(gp_Vec(outward));
    if (depth <= 0 || !opposite.Axis().Direction().IsOpposite(outward, 1e-8)) { return std::nullopt; }
    return depth;
}

std::optional<ShellSection> shellSection(const ShellBoundary &boundary) {
    if (const auto radial = radialShellOutline(boundary)) { return *radial; }
    if (const auto rectilinear = shellOutline(boundary)) { return *rectilinear; }
    return std::nullopt;
}

bool sameShellWalls(const ShellBoundary &boundary, const std::optional<ShellBoundary> &opposite) {
    return boundary.prismatic && opposite && opposite->prismatic && boundary.walls == opposite->walls;
}

bool shellCapAreaMatches(const TopoDS_Face &cap, double area) {
    GProp_GProps capArea;
    BRepGProp::SurfaceProperties(cap, capArea);
    return std::abs(capArea.Mass() - area) <= std::max(1e-8, capArea.Mass() * 1e-8);
}

bool shellStockMatches(const TopoDS_Face &cap, double area, double expectedVolume, double volume) {
    return shellCapAreaMatches(cap, area)
        && std::abs(expectedVolume - volume) <= std::max(1e-6, volume * 1e-8);
}

gp_Pnt shellPoint(const gp_Ax3 &basis, const gp_Pnt2d &point) {
    return basis.Location().Translated(gp_Vec(basis.XDirection()) * point.X() + gp_Vec(basis.YDirection()) * point.Y());
}

bool shellRoundWallMatches(const BRepAdaptor_Surface &surface, const gp_Pnt &center, const gp_Dir &normal,
                           double depth, double firstRadius, double lastRadius, bool acceptCylinder) {
    const double precision = Precision::Confusion();
    if (acceptCylinder && surface.GetType() == GeomAbs_Cylinder) {
        const auto cylinder = surface.Cylinder();
        const auto axis = cylinder.Axis();
        return axis.Direction().IsParallel(normal, 1e-8) && gp_Lin(axis).Distance(center) <= precision
            && std::abs(firstRadius - cylinder.Radius()) <= precision
            && std::abs(lastRadius - cylinder.Radius()) <= precision;
    }
    if (surface.GetType() != GeomAbs_Cone) { return false; }
    const auto cone = surface.Cone();
    const auto axis = cone.Axis();
    if (!axis.Direction().IsParallel(normal, 1e-8) || gp_Lin(axis).Distance(center) > precision) { return false; }
    const auto signedRadius = [&](const gp_Pnt &point) {
        const double axial = gp_Vec(axis.Location(), point).Dot(gp_Vec(axis.Direction()));
        return cone.RefRadius() + axial * std::tan(cone.SemiAngle());
    };
    const double first = signedRadius(center);
    const double last = signedRadius(center.Translated(-gp_Vec(normal) * depth));
    // Opposite signs would cross the apex rather than span one tapered wall.
    return std::signbit(first) == std::signbit(last) && std::abs(std::abs(first) - firstRadius) <= precision
        && std::abs(std::abs(last) - lastRadius) <= precision;
}

std::optional<TaperedShellOutline> taperedShellOutline(const MCGShape &stock, const ShellTopology &topology,
                                                       const ShellSection &section, const TopoDS_Face &opposite,
                                                       const std::optional<ShellBoundary> &otherSide,
                                                       const gp_Ax3 &basis, double depth) {
    const auto *opening = std::get_if<ShellOutline>(&section);
    if (!opening || !otherSide) { return std::nullopt; }
    const bool rounded = opening->isRounded();
    const size_t wallCount = rounded ? 8 : 4;
    if (topology.faces.Extent() != static_cast<int>(wallCount + 2) || otherSide->walls.size() != wallCount) {
        return std::nullopt;
    }
    const auto other = shellOutline(*otherSide);
    // Each pair of corresponding cap edges must identify the same exact wall.
    if (!other || opening->sides != other->sides || opening->rounds != other->rounds
        || !shellCapAreaMatches(opposite, other->area())) { return std::nullopt; }
    for (const auto &key : opening->sides) {
        const auto *face = resolve(&stock, TopAbs_FACE, key.c_str());
        if (!face || wireCount(*face) != 1 || BRepAdaptor_Surface(TopoDS::Face(*face)).GetType() != GeomAbs_Plane) {
            return std::nullopt;
        }
    }
    if (rounded) {
        for (size_t index = 0; index < opening->rounds.size(); ++index) {
            const auto corner = opening->corner(index);
            const auto farCorner = other->corner(index);
            if (corner.center.Distance(farCorner.center) > Precision::Confusion()) { return std::nullopt; }
            const auto *face = resolve(&stock, TopAbs_FACE, opening->rounds[index].c_str());
            if (!face || wireCount(*face) != 1
                || !shellRoundWallMatches(BRepAdaptor_Surface(TopoDS::Face(*face)), shellPoint(basis, corner.center),
                                          basis.Direction(), depth, corner.radius, farCorner.radius, true)) {
                return std::nullopt;
            }
        }
    }
    return TaperedShellOutline{*opening, *other};
}

std::optional<ConicalShellOutline> conicalShellOutline(const MCGShape &stock, const ShellTopology &topology,
                                                       const ShellSection &section, const TopoDS_Face &opposite,
                                                       const std::optional<ShellBoundary> &otherSide,
                                                       const gp_Ax3 &basis, double depth) {
    const auto *opening = std::get_if<RadialShellOutline>(&section);
    if (!opening || opening->length != 0 || topology.faces.Extent() != 3 || !otherSide) { return std::nullopt; }
    const auto other = radialShellOutline(*otherSide);
    if (!other || other->length != 0 || other->rounds[0] != opening->rounds[0]
        || opening->first.Distance(other->first) > Precision::Confusion()
        || !shellCapAreaMatches(opposite, other->area())) { return std::nullopt; }
    const auto *wall = resolve(&stock, TopAbs_FACE, opening->rounds[0].c_str());
    if (!wall || wireCount(*wall) != 1) { return std::nullopt; }
    if (!shellRoundWallMatches(BRepAdaptor_Surface(TopoDS::Face(*wall)), shellPoint(basis, opening->first),
                               basis.Direction(), depth, opening->radius, other->radius, false)) { return std::nullopt; }
    return ConicalShellOutline{opening->first, opening->radius, other->radius, opening->rounds[0]};
}

MCGStatus authoredShellOpening(const MCGShape &stock, const ShellTopology &topology, const char *openingKey,
                               MCGFrame sourceFrame, ShellOpeningPlan &plan) {
    const auto unsupported = unsupportedAuthoredShell();
    const auto missingCap = status(MCG_REFERENCE_ERROR,
        "Choose a start or end cap of the original extrusion.", MCG_INPUT_SUPPORT);
    const auto caps = mcg_sweep_cap_keys(&stock);
    if (!caps.start || !caps.end) { return unsupported; }
    const auto *selected = resolve(&stock, TopAbs_FACE, openingKey);
    const auto *start = resolve(&stock, TopAbs_FACE, caps.start), *end = resolve(&stock, TopAbs_FACE, caps.end);
    if (!selected || !start || !end || start->IsSame(*end)) { return missingCap; }
    const bool opensStart = selected->IsSame(*start);
    if (!opensStart && !selected->IsSame(*end)) {
        return status(MCG_UNSUPPORTED_TOPOLOGY, "Choose a start or end cap of the original extrusion.", MCG_INPUT_SUPPORT);
    }
    const auto cap = TopoDS::Face(*selected), opposite = TopoDS::Face(*(opensStart ? end : start));
    gp_Pln openingPlane, oppositePlane;
    if (!supportPlane(cap, openingPlane) || !supportPlane(opposite, oppositePlane) || wireCount(opposite) != 1) {
        return unsupported;
    }
    const auto depth = shellPrismDepth(openingPlane, oppositePlane);
    if (!depth) { return unsupported; }

    const auto &outward = openingPlane.Axis().Direction();
    const gp_Vec x(sourceFrame.x.x, sourceFrame.x.y, sourceFrame.x.z);
    const gp_Vec y(sourceFrame.y.x, sourceFrame.y.y, sourceFrame.y.z);
    const auto normal = x.Crossed(y);
    if (normal.SquareMagnitude() < 0.5 || !gp_Dir(normal).IsParallel(outward, 1e-8)) { return unsupported; }
    const auto profileNormal = normal.Dot(gp_Vec(outward)) > 0 ? outward : outward.Reversed();
    const gp_Ax3 basis(shellCapOrigin(openingPlane), profileNormal, gp_Dir(x));
    const auto boundary = shellBoundary(stock, topology, cap, basis);
    if (!boundary) { return unsupported; }
    const auto section = shellSection(*boundary);
    if (!section || (std::holds_alternative<RadialShellOutline>(*section)
        && !sameShellWalls(*boundary, shellBoundary(stock, topology, opposite, basis)))) { return unsupported; }

    plan = {basis, outward, cap, opensStart ? caps.start : caps.end, *depth, *section};
    return status();
}

std::optional<ShellOpeningPlan> existingShellOpening(const MCGShape &stock, const ShellTopology &topology,
                                                      uint32_t ordinal, double volume) {
    const auto *key = mcg_subshape_key(&stock, MCG_FACE, ordinal);
    const auto cap = TopoDS::Face(topology.faces(static_cast<int>(ordinal)));
    gp_Pln opening;
    if (!key || (cap.Orientation() != TopAbs_FORWARD && cap.Orientation() != TopAbs_REVERSED)
        || !supportPlane(cap, opening) || wireCount(cap) != 1) { return std::nullopt; }

    const auto &outward = opening.Axis().Direction();
    auto xDirection = opening.Position().XDirection();
    for (TopExp_Explorer edges(BRepTools::OuterWire(cap), TopAbs_EDGE); edges.More(); edges.Next()) {
        const auto line = straightEdgeEndpoints(TopoDS::Edge(edges.Current()), &opening);
        if (!line) { continue; }
        xDirection = gp_Dir(gp_Vec((*line)[0], (*line)[1]));
        break;
    }
    const gp_Ax3 basis(shellCapOrigin(opening), outward, xDirection);
    const auto boundary = shellBoundary(stock, topology, cap, basis);
    if (!boundary) { return std::nullopt; }
    const auto section = shellSection(*boundary);
    if (!section) { return std::nullopt; }
    const double area = std::visit([](const auto &outline) { return outline.area(); }, *section);

    for (int index = 1; index <= topology.faces.Extent(); ++index) {
        if (index == static_cast<int>(ordinal)) { continue; }
        const auto opposite = TopoDS::Face(topology.faces(index));
        gp_Pln plane;
        if (!supportPlane(opposite, plane)) { continue; }
        const auto depth = shellPrismDepth(opening, plane);
        if (!depth) { continue; }
        const auto oppositeBoundary = shellBoundary(stock, topology, opposite, basis);
        auto result = *section;
        double expectedVolume = area * *depth;
        if (!sameShellWalls(*boundary, oppositeBoundary)) {
            if (const auto tapered = taperedShellOutline(stock, topology, *section, opposite, oppositeBoundary, basis, *depth)) {
                expectedVolume = taperedShellVolume(tapered->opening, tapered->opposite, *depth);
                result = *tapered;
            } else if (const auto cone = conicalShellOutline(stock, topology, *section, opposite, oppositeBoundary, basis, *depth)) {
                expectedVolume = circularFrustumVolume(cone->openingRadius, cone->oppositeRadius, *depth);
                result = *cone;
            } else {
                continue;
            }
        }
        if (!shellStockMatches(cap, area, expectedVolume, volume)) { continue; }
        // The Boolean records its latest contribution under the current history tag even
        // when the picker publishes an older, still-resolvable face lineage key.
        const auto *historyKey = mcg_legacy_face_key(&stock, ordinal, key);
        return ShellOpeningPlan{basis, outward, cap, historyKey ? historyKey : key, *depth, std::move(result)};
    }
    return std::nullopt;
}

// Keep a margin above the opening for the Boolean. If the wall planes converge
// outside the stock, stop before the extension can collapse either dimension.
double shellCutterOverrun(const TaperedShellOutline &outline, const ShellOutline &mouth,
                          double depth, double thickness) {
    double overrun = std::min(1.0, thickness);
    const double widthGrowth = outline.opposite.width() - outline.opening.width();
    const double heightGrowth = outline.opposite.height() - outline.opening.height();
    if (widthGrowth > 0) { overrun = std::min(overrun, depth * mouth.width() / (2 * widthGrowth)); }
    if (heightGrowth > 0) { overrun = std::min(overrun, depth * mouth.height() / (2 * heightGrowth)); }
    for (size_t index = 0; index < mouth.radii.size(); ++index) {
        const double radiusGrowth = outline.opposite.radii[index] - outline.opening.radii[index];
        if (radiusGrowth > 0) { overrun = std::min(overrun, depth * mouth.radii[index] / (2 * radiusGrowth)); }
    }
    return overrun;
}

MCGStatus taperedShellCutter(const ShellOpeningPlan &opening, const ShellOutline &floor, const ShellOutline &overrun,
                             double cavityDepth, double extra, const std::string &feature, MCGShape **out) {
    const auto &basis = opening.basis;
    const gp_Vec outward(opening.outward);
    const auto first = basis.Translated(-outward * cavityDepth), last = basis.Translated(outward * extra);
    const auto cap = [&](const ShellOutline &section, const gp_Ax3 &frame) -> TopoDS_Face {
        const auto profile = shellCavityProfile(section, 0, feature);
        const auto loops = connect(profile, gp_Pln(frame));
        return loops.size() == 1 ? loops.front().region : TopoDS_Face{};
    };
    const auto floorFace = cap(floor, first), endFace = cap(overrun, last);
    const auto invalid = status(MCG_INVALID_SHAPE, "OCCT could not close the tapered cavity.", MCG_INPUT_AMOUNT);
    if (floorFace.IsNull() || endFace.IsNull()) { return invalid; }
    std::vector<AnalyticBoundaryFace> faces{{floorFace, subshapeKey("history", "shell-tool-floor", {feature}), 0},
                                            {endFace, subshapeKey("history", "shell-tool-end", {feature}), 1}};
    const double height = cavityDepth + extra;
    const double quarter = fullCircle / 4;
    for (size_t side = 0; side < floor.sides.size(); ++side) {
        const auto low = floor.side(side), high = overrun.side(side);
        const auto wall = loftQuadrilateral({shellPoint(first, low[0]), shellPoint(first, low[1]),
                                             shellPoint(last, high[1]), shellPoint(last, high[0])});
        if (wall.IsNull()) { return invalid; }
        faces.push_back({wall, shellWallKey(feature, floor.sides[side])});
        if (floor.isRounded()) {
            const size_t index = (side + 1) % floor.radii.size();
            const gp_Ax2 corner(shellPoint(first, floor.corner(index).center), opening.outward, basis.XDirection());
            const double start = ((index + 2) % 4) * quarter;
            const auto curve = loftRoundWall(corner, floor.radii[index], overrun.radii[index], height, start, start + quarter);
            if (curve.IsNull()) { return invalid; }
            faces.push_back({curve, shellWallKey(feature, floor.rounds[index])});
        }
    }
    auto result = finishAnalyticBody(faces, taperedShellVolume(floor, overrun, height), "shell-tool",
                                     feature.c_str(), out, Precision::Confusion(), 1e-6, floor.isRounded());
    if (result.code != MCG_OK) { result.input = MCG_INPUT_AMOUNT; }
    return result;
}

MCGStatus conicalShellCutter(const ShellOpeningPlan &opening, const gp_Pnt &floorCenter,
                             double floorRadius, double endRadius, double travel, const std::string &wallKey,
                             const std::string &feature, MCGShape **out) {
    const gp_Ax2 first(floorCenter, opening.outward, opening.basis.XDirection());
    const auto last = first.Translated(gp_Vec(opening.outward) * travel);
    const auto floor = roundSectionCap(first, floorRadius);
    const auto end = roundSectionCap(last, endRadius);
    const auto wall = loftRoundWall(first, floorRadius, endRadius, travel);
    if (floor.IsNull() || end.IsNull() || wall.IsNull()) {
        return status(MCG_INVALID_SHAPE, "OCCT could not close the conical cavity.", MCG_INPUT_AMOUNT);
    }
    const std::vector<AnalyticBoundaryFace> faces{{floor, subshapeKey("history", "shell-tool-floor", {feature}), 0},
                                                 {end, subshapeKey("history", "shell-tool-end", {feature}), 1},
                                                 {wall, wallKey}};
    auto result = finishAnalyticBody(faces, circularFrustumVolume(floorRadius, endRadius, travel),
                                     "shell-tool", feature.c_str(), out);
    if (result.code != MCG_OK) { result.input = MCG_INPUT_AMOUNT; }
    return result;
}

MCGStatus shellSolid(const MCGShape &target, const char *openingKey, const MCGFrame *sourceFrame,
                     double wallThickness, double floorThickness, MCGInputRole floorInput,
                     const std::string &feature, MCGShape **out) {
    const auto collapsed = status(MCG_INVALID_INPUT,
        "Use a thinner wall to leave room for the cavity and its inside corners.", MCG_INPUT_AMOUNT);
    const auto collapsedFloor = floorInput == MCG_INPUT_AMOUNT ? collapsed : status(MCG_INVALID_INPUT,
        "Use a thinner floor to leave room for the cavity inside the solid.", floorInput);
    const auto wrongResult = status(MCG_INVALID_SHAPE,
        "OCCT could not leave the specified walls, floor, and opening.", MCG_INPUT_AMOUNT);
    MCGProperties before{};
    const auto check = oneValidSolid(target.solid, before);
    if (check.code != MCG_OK) { return check; }

    const auto toLocal = shellLocalFrame(before);
    auto stock = target;
    relocateBooleanGeometry(stock, toLocal);
    const ShellTopology topology(stock.solid);
    ShellOpeningPlan opening{};
    if (sourceFrame) {
        const auto authored = authoredShellOpening(stock, topology, openingKey, *sourceFrame, opening);
        if (authored.code != MCG_OK) { return authored; }
    } else {
        const auto *selected = resolve(&stock, TopAbs_FACE, openingKey);
        const int ordinal = selected ? topology.faces.FindIndex(*selected) : 0;
        if (!ordinal) {
            return status(MCG_REFERENCE_ERROR, "The opening face is missing or ambiguous.", MCG_INPUT_SUPPORT);
        }
        const auto existing = existingShellOpening(stock, topology, static_cast<uint32_t>(ordinal), before.volume);
        if (!existing) {
            return status(MCG_UNSUPPORTED_TOPOLOGY,
                "Choose a planar end cap of a supported prism or tapered rectangular, rounded rectangular, or round solid.",
                MCG_INPUT_SUPPORT);
        }
        opening = *existing;
    }

    const double precision = 10 * Precision::Confusion();
    const auto &outward = opening.outward;
    const auto depth = opening.depth;
    const double cavityDepth = depth - floorThickness;
    const double minimumRemoval = std::max(1e-6, before.volume * 1e-9);
    const auto capOrigin = opening.basis.Location();
    const auto floor = capOrigin.Translated(-gp_Vec(outward) * cavityDepth);
    std::unique_ptr<MCGShape> tool;
    std::vector<std::pair<std::string, std::string>> wallTags; // Cutter tag followed by the public Shell reference.
    double expectedRemoval;
    if (const auto *tapered = std::get_if<TaperedShellOutline>(&opening.section)) {
        const auto mouth = tapered->inset(depth, 0, wallThickness);
        const auto hasSpan = [&](const ShellOutline &outline) {
            if (std::min(outline.width(), outline.height()) <= precision) { return false; }
            if (!tapered->opening.isRounded()) { return true; }
            for (size_t index = 0; index < outline.radii.size(); ++index) {
                if (outline.radii[index] <= precision) { return false; }
                const auto side = outline.side(index);
                if (side[0].Distance(side[1]) <= precision) { return false; }
            }
            return true;
        };
        if (!hasSpan(mouth)) { return collapsed; }
        if (cavityDepth <= precision) { return collapsedFloor; }
        const auto cavityFloor = tapered->inset(depth, cavityDepth, wallThickness);
        if (!hasSpan(cavityFloor)) { return collapsed; }
        expectedRemoval = taperedShellVolume(mouth, cavityFloor, cavityDepth);
        if (!std::isfinite(expectedRemoval)) { return collapsed; }
        if (expectedRemoval <= minimumRemoval) { return collapsedFloor; }
        const double extra = shellCutterOverrun(*tapered, mouth, depth, wallThickness);
        const auto overrun = tapered->inset(depth, -extra, wallThickness);
        if (extra <= precision || !hasSpan(overrun)) { return collapsed; }
        for (const auto *walls : {&mouth.sides, &mouth.rounds}) {
            for (const auto &source : *walls) {
                if (source.empty()) { continue; }
                const auto key = shellWallKey(feature, source);
                wallTags.emplace_back(key, key);
            }
        }
        MCGShape *cutter = nullptr;
        const auto built = taperedShellCutter(opening, cavityFloor, overrun, cavityDepth, extra, feature, &cutter);
        if (built.code != MCG_OK) { return built; }
        tool.reset(cutter);
    } else if (const auto *cone = std::get_if<ConicalShellOutline>(&opening.section)) {
        const double slope = cone->slope(depth);
        // Project the normal wall offset onto the plane of a circular section.
        const double mouth = cone->openingRadius - wallThickness * std::hypot(1.0, slope);
        if (mouth <= precision) { return collapsed; }
        if (cavityDepth <= precision) { return collapsedFloor; }
        const double cavityFloor = mouth + slope * cavityDepth;
        if (cavityFloor <= precision) { return collapsed; }
        expectedRemoval = circularFrustumVolume(mouth, cavityFloor, cavityDepth);
        if (!std::isfinite(expectedRemoval)) { return collapsed; }
        if (expectedRemoval <= minimumRemoval) { return collapsedFloor; }

        double extra = std::min(1.0, wallThickness);
        // The extension past the opening must stop before a converging wall reaches its apex.
        if (slope > 0) { extra = std::min(extra, mouth / (2 * slope)); }
        const double beyondMouth = mouth - slope * extra;
        if (extra <= precision || beyondMouth <= precision) { return collapsed; }
        const auto center = floor.Translated(gp_Vec(opening.basis.XDirection()) * cone->center.X()
                                             + gp_Vec(opening.basis.YDirection()) * cone->center.Y());
        const auto key = shellWallKey(feature, cone->wall);
        MCGShape *cutter = nullptr;
        const auto built = conicalShellCutter(opening, center, cavityFloor, beyondMouth, cavityDepth + extra,
                                             key, feature, &cutter);
        if (built.code != MCG_OK) { return built; }
        tool.reset(cutter);
        wallTags.emplace_back(key, key);
    } else {
        std::vector<ProfileCurve> profile;
        double innerArea;
        if (const auto *radial = std::get_if<RadialShellOutline>(&opening.section)) {
            if (radial->radius - wallThickness <= precision) { return collapsed; }
            innerArea = radial->area(wallThickness);
            profile = shellCavityProfile(*radial, wallThickness, feature);
        } else {
            const auto &outline = std::get<ShellOutline>(opening.section);
            const double clearance = std::min(outline.width(), outline.height()) - 2 * wallThickness;
            if (clearance <= precision || std::any_of(outline.radii.begin(), outline.radii.end(), [&](double radius) {
                return radius > 0 && radius - wallThickness <= precision;
            })) { return collapsed; }
            innerArea = outline.area(wallThickness);
            profile = shellCavityProfile(outline, wallThickness, feature);
        }
        if (cavityDepth <= precision) { return collapsedFloor; }
        expectedRemoval = innerArea * cavityDepth;
        if (!std::isfinite(expectedRemoval)) { return collapsed; }
        if (expectedRemoval <= minimumRemoval) { return innerArea * depth <= minimumRemoval ? collapsed : collapsedFloor; }
        if (sourceFrame) {
            const double area = std::visit([](const auto &outline) { return outline.area(); }, opening.section);
            if (!shellStockMatches(opening.cap, area, area * depth, before.volume)) { return unsupportedAuthoredShell(); }
        }
        auto floorBasis = opening.basis;
        floorBasis.SetLocation(floor);
        const gp_Pln floorPlane(floorBasis);
        const auto loops = connect(profile, floorPlane);
        if (loops.size() != 1) { return collapsed; }
        // Extend past the opening so the cutter's end cannot seal the cavity.
        const auto sweep = gp_Vec(outward) * (cavityDepth + std::min(1.0, wallThickness));
        tool = sweepBody(loops, 0, floorPlane, [&](const TopoDS_Face &face) {
            return BRepPrimAPI_MakePrism(face, sweep);
        }, true);
        for (const auto &curve : profile) {
            wallTags.emplace_back(subshapeKey("profile", "lateral", {curve.key}), curve.key);
        }
    }
    const auto toolCaps = mcg_sweep_cap_keys(tool.get());
    if (!toolCaps.start) { return wrongResult; }
    const MCGShape *tools[]{tool.get()};
    MCGShape *raw = nullptr;
    auto cut = booleanResult<BRepAlgoAPI_Cut>(&stock, tools, 1, &raw);
    if (cut.code != MCG_OK) { cut.input = MCG_INPUT_AMOUNT; return cut; }
    std::unique_ptr<MCGShape> result(raw);

    const auto rim = shellRelatedFace(*result, opening.key);
    const auto floorFace = shellRelatedFace(*result, toolCaps.start);
    ShapeMap shells;
    TopExp::MapShapes(result->solid, TopAbs_SHELL, shells);
    if (shells.Extent() != 1 || !shellCapMatches(rim, capOrigin, outward, 2)
        || !shellCapMatches(floorFace, floor, outward, 1)) { return wrongResult; }
    publishSemanticFaceKey(*result, floorFace, subshapeKey("history", "shell-floor", {feature}));
    for (const auto &[from, to] : wallTags) {
        const auto side = shellRelatedFace(*result, from);
        if (side.IsNull()) { return wrongResult; }
        publishSemanticFaceKey(*result, side, to);
    }

    relocateBooleanGeometry(*result, toLocal.Inverted());
    MCGProperties after{};
    const auto valid = oneValidSolid(result->solid, after);
    if (valid.code != MCG_OK) { return valid; }
    const auto samePoint = [](MCGPoint a, MCGPoint b) {
        return std::max({std::abs(a.x - b.x), std::abs(a.y - b.y), std::abs(a.z - b.z)}) <= tolerance;
    };
    if (!samePoint(before.minimum, after.minimum) || !samePoint(before.maximum, after.maximum)
        || std::abs((before.volume - after.volume) - expectedRemoval) > std::max(1e-6, before.volume * 1e-8)) {
        return wrongResult;
    }
    *out = result.release();
    return status();
}

MCGStatus shellWithFloor(const MCGShape *target, const char *openingKey, const MCGFrame *sourceFrame,
                         double wallThickness, double floorThickness, MCGInputRole floorInput,
                         const char *seed, MCGShape **out) {
    if (!out || !seed || !*seed) { return status(MCG_INVALID_INPUT, "A shape output and feature seed are required."); }
    *out = nullptr;
    if (!target) { return status(MCG_MISSING_INPUT, "Select a body to shell.", MCG_INPUT_TARGET); }
    if (!openingKey || !*openingKey) { return status(MCG_MISSING_INPUT, "Choose the opening cap.", MCG_INPUT_SUPPORT); }
    if (!std::isfinite(wallThickness) || wallThickness < 0.001 || wallThickness > 100000) {
        return status(MCG_INVALID_INPUT, "Enter a wall thickness between 0.001 and 100,000 mm.", MCG_INPUT_AMOUNT);
    }
    if (!std::isfinite(floorThickness) || floorThickness < 0.001 || floorThickness > 100000) {
        return status(MCG_INVALID_INPUT, "Enter a floor thickness between 0.001 and 100,000 mm.", floorInput);
    }
    if (sourceFrame) {
        const auto &x = sourceFrame->x, &y = sourceFrame->y;
        const std::array<double, 6> axes{x.x, x.y, x.z, y.x, y.y, y.z};
        if (!std::all_of(axes.begin(), axes.end(), [](double component) { return std::isfinite(component); })) {
            return status(MCG_INVALID_INPUT, "The extrusion has an invalid sketch frame.", MCG_INPUT_TARGET);
        }
    }
    return guarded([&] {
        try {
            return shellSolid(*target, openingKey, sourceFrame, wallThickness, floorThickness, floorInput, seed, out);
        } catch (const ProfileError &) {
            return status(MCG_INVALID_SHAPE, "OCCT could not join the inner wall edges.", MCG_INPUT_AMOUNT);
        }
    });
}
}

MCGStatus mcg_shell(const MCGShape *target, const char *openingKey, MCGFrame sourceFrame,
                    double thickness, const char *seed, MCGShape **out) {
    return shellWithFloor(target, openingKey, &sourceFrame, thickness, thickness, MCG_INPUT_AMOUNT, seed, out);
}

MCGStatus mcg_shell_with_floor(const MCGShape *target, const char *openingKey, MCGFrame sourceFrame,
                               double wallThickness, double floorThickness, const char *seed, MCGShape **out) {
    return shellWithFloor(target, openingKey, &sourceFrame, wallThickness, floorThickness, MCG_INPUT_FLOOR_THICKNESS,
                          seed, out);
}

MCGStatus mcg_shell_face_options(const MCGShape *target, MCGShellOpening *openings, size_t capacity, size_t *count) {
    if (!count || (!openings && capacity)) {
        return status(MCG_INVALID_INPUT, "A face count and a valid opening buffer are required.");
    }
    *count = 0;
    if (!target) { return status(MCG_MISSING_INPUT, "Select a body to shell.", MCG_INPUT_TARGET); }
    return guarded([&] {
        ShapeMap faces;
        TopExp::MapShapes(target->solid, TopAbs_FACE, faces);
        // A supported section has one, four, or eight side walls and two planar caps.
        if (faces.Extent() != 3 && faces.Extent() != 6 && faces.Extent() != 10) { return status(); }
        MCGProperties before{};
        if (oneValidSolid(target->solid, before).code != MCG_OK) { return status(); }
        auto stock = *target;
        relocateBooleanGeometry(stock, shellLocalFrame(before));
        const ShellTopology topology(stock.solid);
        std::vector<MCGShellOpening> matches;
        for (int index = 1; index <= topology.faces.Extent(); ++index) {
            const auto ordinal = static_cast<uint32_t>(index);
            if (const auto plan = existingShellOpening(stock, topology, ordinal, before.volume)) {
                const auto &normal = plan->outward;
                const double area = std::visit([](const auto &outline) { return outline.area(); }, plan->section);
                matches.push_back({ordinal, {normal.X(), normal.Y(), normal.Z()}, area, plan->depth});
            }
        }
        *count = matches.size();
        if (openings) {
            if (capacity < matches.size()) { return status(MCG_INVALID_INPUT, "The opening buffer is too small."); }
            std::copy(matches.begin(), matches.end(), openings);
        }
        return status();
    });
}

MCGStatus mcg_shell_from_face(const MCGShape *target, const char *openingKey, double wallThickness,
                              double floorThickness, int32_t independentFloor, const char *seed, MCGShape **out) {
    return shellWithFloor(target, openingKey, nullptr, wallThickness,
                         independentFloor ? floorThickness : wallThickness,
                         independentFloor ? MCG_INPUT_FLOOR_THICKNESS : MCG_INPUT_AMOUNT, seed, out);
}

namespace {
class DraftOperation final : public BRepOffsetAPI_DraftAngle {
public:
    explicit DraftOperation(const TopoDS_Shape &solid) : BRepOffsetAPI_DraftAngle(solid) {}

    bool addWall(const TopoDS_Face &wall, const gp_Dir &pull, double angle, const gp_Pln &neutral) {
        if (std::abs(angle) > 1e-4) {
            Add(wall, pull, angle, neutral);
            return AddDone();
        }
        // The public Add method skips small angles before calling the modifier.
        return occ::down_cast<Draft_Modification>(myModification)->Add(wall, pull, angle, neutral, true);
    }

    const NCollection_List<TopoDS_Shape> &Modified(const TopoDS_Shape &source) override {
        updated.Clear();
        const auto result = ModifiedShape(source);
        if (!result.IsNull() && !result.IsSame(source)) { updated.Append(result); }
        return updated;
    }

    const NCollection_List<TopoDS_Shape> &Generated(const TopoDS_Shape &) override {
        // Draft preserves the topology. OCCT classifies replacement wall surfaces as generated.
        return noGeneratedShapes;
    }

private:
    NCollection_List<TopoDS_Shape> updated, noGeneratedShapes;
};

MCGStatus draftNeutral(const MCGShape *target, const char *key, const ShapeMap &faces,
                       TopoDS_Face &neutral, gp_Pln &plane) {
    if (!key || !*key) { return status(MCG_MISSING_INPUT, "Select a planar neutral face.", MCG_INPUT_SUPPORT); }
    const auto *selected = resolve(target, TopAbs_FACE, key);
    const int ordinal = selected ? faces.FindIndex(*selected) : 0;
    if (!ordinal) { return status(MCG_REFERENCE_ERROR, "The neutral face is missing or ambiguous.", MCG_INPUT_SUPPORT); }
    neutral = TopoDS::Face(faces(ordinal));
    if ((neutral.Orientation() != TopAbs_FORWARD && neutral.Orientation() != TopAbs_REVERSED)
        || !supportPlane(neutral, plane)) {
        return status(MCG_UNSUPPORTED_TOPOLOGY, "Select an outward-facing planar neutral face.", MCG_INPUT_SUPPORT);
    }
    return status();
}

std::vector<uint32_t> draftCandidates(const ShapeMap &faces, const TopoDS_Face &neutral, const gp_Pln &plane) {
    ShapeMap boundary;
    for (TopExp_Explorer edge(neutral, TopAbs_EDGE); edge.More(); edge.Next()) {
        if (!BRep_Tool::Degenerated(TopoDS::Edge(edge.Current()))) { boundary.Add(edge.Current()); }
    }
    const auto &normal = plane.Axis().Direction();
    std::vector<uint32_t> result;
    for (int ordinal = 1; ordinal <= faces.Extent(); ++ordinal) {
        const auto &face = TopoDS::Face(faces(ordinal));
        if (face.IsSame(neutral) || (face.Orientation() != TopAbs_FORWARD && face.Orientation() != TopAbs_REVERSED)) {
            continue;
        }
        const BRepAdaptor_Surface surface(face);
        const auto type = surface.GetType();
        const bool eligible = (type == GeomAbs_Plane && surface.Plane().Axis().Direction().IsNormal(normal, 1e-8))
            || (type == GeomAbs_Cylinder && surface.Cylinder().Axis().Direction().IsParallel(normal, 1e-8));
        if (!eligible) { continue; }
        for (TopExp_Explorer edge(face, TopAbs_EDGE); edge.More(); edge.Next()) {
            if (boundary.Contains(edge.Current())) {
                result.push_back(static_cast<uint32_t>(ordinal));
                break;
            }
        }
    }
    return result;
}

double draftFaceArea(const TopoDS_Shape &shape) {
    GProp_GProps properties;
    BRepGProp::SurfaceProperties(shape, properties);
    return properties.Mass();
}

bool fixedDraftNeutral(const TopoDS_Face &before, const TopoDS_Face &after, const gp_Pln &fixed) {
    gp_Pln plane;
    if (!supportPlane(after, plane) || !plane.Axis().Direction().IsEqual(fixed.Axis().Direction(), 1e-9)
        || fixed.Distance(plane.Location()) > Precision::Confusion() || wireCount(before) != wireCount(after)) {
        return false;
    }
    if (before.IsSame(after)) { return true; }

    // Confirm the trimmed regions coincide, including any interior boundaries.
    const double area = draftFaceArea(before);
    const double threshold = std::max(Precision::SquareConfusion(), area * 1e-9);
    if (!std::isfinite(area) || area <= 0 || !(std::abs(draftFaceArea(after) - area) <= threshold)) { return false; }
    BRepAlgoAPI_Common intersection;
    NCollection_List<TopoDS_Shape> arguments, tools;
    arguments.Append(before);
    tools.Append(after);
    intersection.SetArguments(arguments);
    intersection.SetTools(tools);
    intersection.SetNonDestructive(true);
    intersection.SetRunParallel(false);
    intersection.Build();
    return intersection.IsDone() && !intersection.HasErrors()
        && std::abs(draftFaceArea(intersection.Shape()) - area) <= threshold;
}

bool matchesDraftWall(const TopoDS_Face &before, const TopoDS_Face &after, const gp_Dir &pull, double angle) {
    const BRepAdaptor_Surface source(before), surface(after);
    if (source.GetType() == GeomAbs_Plane && surface.GetType() == GeomAbs_Plane) {
        gp_Pln originalPlane, draftedPlane;
        if (!supportPlane(before, originalPlane) || !supportPlane(after, draftedPlane)) { return false; }
        const auto normal = draftedPlane.Axis().Direction();
        return std::abs(normal.Dot(pull) - std::sin(angle)) <= 1e-8
            && std::abs(normal.Dot(originalPlane.Axis().Direction()) - std::cos(angle)) <= 1e-8;
    }
    if (source.GetType() == GeomAbs_Cylinder && surface.GetType() == GeomAbs_Cone) {
        const auto cone = surface.Cone();
        if (!cone.Axis().Direction().IsParallel(pull, 1e-8)
            || std::abs(std::abs(cone.SemiAngle()) - std::abs(angle)) > 1e-8) { return false; }
        // OCCT can produce a double cone with a positive volume after a wall
        // has already collapsed. Keep the drafted wall on one side of its apex.
        gp_Trsf toApex;
        toApex.SetTransformation(gp_Ax3(cone.Apex(), pull));
        const auto bounds = inPlaneCoordinates(after, TopLoc_Location(toApex));
        return !bounds.IsVoid() && !bounds.IsOpen()
            && (bounds.CornerMin().Z() > Precision::Confusion() || bounds.CornerMax().Z() < -Precision::Confusion());
    }
    return false;
}

MCGStatus draftBody(const MCGShape &target, const char *neutralKey, const char *const *wallKeys,
                    size_t count, double angle, const std::string &feature, MCGShape **out) {
    MCGProperties before{};
    auto valid = oneValidSolid(target.solid, before);
    if (valid.code != MCG_OK) { valid.input = MCG_INPUT_TARGET; return valid; }

    // OCCT may fix wires and vertex tolerances. Give it independent topology and
    // a local coordinate frame while retaining the exact references of the stock.
    const auto &lo = before.minimum, &hi = before.maximum;
    gp_Trsf shift;
    shift.SetTranslation(gp_Vec(-std::round((lo.x + hi.x) / 2), -std::round((lo.y + hi.y) / 2),
                                -std::round((lo.z + hi.z) / 2)));
    const TopLoc_Location toLocal(shift);
    auto stock = target;
    relocateBooleanGeometry(stock, toLocal);
    BRepBuilderAPI_Copy copy(stock.solid, false, false);
    stock.solid = copy.Shape();
    for (auto *tags : {&stock.tags, &stock.stableTags, &stock.referenceAliases, &stock.rigidReferenceAliases}) {
        for (auto &tag : *tags) { tag.shape = copy.ModifiedShape(tag.shape); }
    }
    for (auto &lineage : stock.faceLineage) { lineage.tag.shape = copy.ModifiedShape(lineage.tag.shape); }

    ShapeMap faces;
    TopExp::MapShapes(stock.solid, TopAbs_FACE, faces);
    TopoDS_Face neutral;
    gp_Pln plane;
    const auto support = draftNeutral(&stock, neutralKey, faces, neutral, plane);
    if (support.code != MCG_OK) { return support; }
    const auto candidates = draftCandidates(faces, neutral, plane);
    ShapeMap selected;
    for (size_t i = 0; i < count; ++i) {
        const auto *wall = resolve(&stock, TopAbs_FACE, wallKeys[i]);
        const auto ordinal = wall ? static_cast<uint32_t>(faces.FindIndex(*wall)) : 0;
        if (!ordinal) {
            return status(MCG_REFERENCE_ERROR, "A selected wall face is missing or ambiguous.", MCG_INPUT_FACES, i + 1);
        }
        if (!std::binary_search(candidates.begin(), candidates.end(), ordinal)) {
            return status(MCG_UNSUPPORTED_TOPOLOGY,
                          "Choose a perpendicular planar or axial cylindrical wall sharing an edge with the neutral face.",
                          MCG_INPUT_FACES, i + 1);
        }
        if (selected.Add(faces(static_cast<int>(ordinal))) != static_cast<int>(i + 1)) {
            return status(MCG_INVALID_INPUT, "Select each draft wall face once.", MCG_INPUT_FACES, i + 1);
        }
    }

    const auto pull = plane.Axis().Direction().Reversed();
    DraftOperation operation(stock.solid);
    ShapeMap affected;
    for (int i = 1; i <= selected.Extent(); ++i) {
        if (affected.Contains(selected(i))) { continue; }
        const auto index = static_cast<size_t>(i);
        if (!operation.addWall(TopoDS::Face(selected(i)), pull, angle, plane)) {
            return status(MCG_INVALID_SHAPE, "OCCT could not draft this wall at the specified angle.", MCG_INPUT_AMOUNT);
        }
        for (const auto &face : operation.ModifiedFaces()) {
            if (!selected.Contains(face)) {
                return status(MCG_UNSUPPORTED_TOPOLOGY,
                              "Draft would also taper an unselected tangent face. Select the full eligible tangent group.",
                              MCG_INPUT_FACES, index);
            }
            affected.Add(face);
        }
        if (!affected.Contains(selected(i))) {
            return status(MCG_UNSUPPORTED_TOPOLOGY, "OCCT did not accept a selected draft wall.", MCG_INPUT_FACES, index);
        }
    }

    operation.Build();
    if (!operation.IsDone()) {
        return status(MCG_INVALID_SHAPE, "The selected walls cannot use this draft angle.", MCG_INPUT_AMOUNT);
    }
    MCGProperties after{};
    valid = oneValidSolid(operation.Shape(), after);
    if (valid.code == MCG_INVALID_SHAPE) {
        return status(MCG_INVALID_SHAPE, "This draft angle collapses the body or leaves invalid walls. Try a smaller angle.",
                      MCG_INPUT_AMOUNT);
    }
    if (valid.code != MCG_OK) { valid.input = MCG_INPUT_AMOUNT; return valid; }
    auto result = std::make_unique<MCGShape>();
    result->solid = soleSolid(operation.Shape());
    result->bodyKey = target.bodyKey;
    const auto invalid = status(MCG_INVALID_SHAPE, "Draft must leave one closed solid with the neutral face fixed.", MCG_INPUT_AMOUNT);
    for (TopExp_Explorer shell(result->solid, TopAbs_SHELL); shell.More(); shell.Next()) {
        if (!BRep_Tool::IsClosed(shell.Current())) { return invalid; }
    }
    const double removal = before.volume - after.volume;
    if (!(angle > 0 ? removal > 0 : removal < 0)) {
        return status(MCG_NO_MATERIAL_EFFECT, "This angle does not taper material in the specified direction.", MCG_INPUT_AMOUNT);
    }

    ShapeMap finished, descendants;
    TopExp::MapShapes(result->solid, TopAbs_FACE, finished);
    if (finished.Extent() != faces.Extent()) { return invalid; }
    for (int i = 1; i <= faces.Extent(); ++i) {
        const auto &source = faces(i);
        const auto ordinal = finished.FindIndex(operation.ModifiedShape(source));
        if (!ordinal || descendants.Add(finished(ordinal)) != i) { return invalid; }
        const auto &face = TopoDS::Face(descendants(i));
        if (source.IsSame(neutral) && !fixedDraftNeutral(neutral, face, plane)) { return invalid; }
        if (selected.Contains(source) && !matchesDraftWall(TopoDS::Face(source), face, pull, angle)) {
            return status(MCG_INVALID_SHAPE, "A selected wall collapsed or could not retain this angle.", MCG_INPUT_AMOUNT);
        }
    }

    mapHistory(*result, operation, {&stock});
    for (int i = 1; i <= faces.Extent(); ++i) {
        const char *source = mcg_subshape_key(&stock, MCG_FACE, static_cast<uint32_t>(i));
        if (!source) { continue; }
        const auto &face = descendants(i);
        const auto ordinal = static_cast<uint32_t>(finished.FindIndex(face));
        if (selected.Contains(faces(i))) {
            publishSemanticFaceKey(*result, face, subshapeKey("history", "draft-wall", {feature, source}));
        } else {
            publishSemanticFaceKey(*result, face, source);
        }
        result->referenceAliases.push_back({face, source, ordinal});
    }

    relocateBooleanGeometry(*result, toLocal.Inverted());
    after = {};
    valid = oneValidSolid(result->solid, after);
    if (valid.code != MCG_OK) { valid.input = MCG_INPUT_AMOUNT; return valid; }
    *out = result.release();
    return status();
}
}

MCGStatus mcg_draft_wall_faces(const MCGShape *target, const char *neutralKey,
                               uint32_t *ordinals, size_t capacity, size_t *count) {
    if (!count || (!ordinals && capacity)) {
        return status(MCG_INVALID_INPUT, "A face count and a valid ordinal buffer are required.");
    }
    *count = 0;
    if (!target) { return status(MCG_MISSING_INPUT, "Select a body to draft.", MCG_INPUT_TARGET); }
    return guarded([&] {
        ShapeMap faces;
        TopExp::MapShapes(target->solid, TopAbs_FACE, faces);
        TopoDS_Face neutral;
        gp_Pln plane;
        const auto support = draftNeutral(target, neutralKey, faces, neutral, plane);
        if (support.code != MCG_OK) { return support; }
        auto matches = draftCandidates(faces, neutral, plane);
        matches.erase(std::remove_if(matches.begin(), matches.end(), [&](uint32_t ordinal) {
            return !mcg_subshape_key(target, MCG_FACE, ordinal);
        }), matches.end());
        *count = matches.size();
        if (ordinals) {
            if (capacity < matches.size()) { return status(MCG_INVALID_INPUT, "The face ordinal buffer is too small."); }
            std::copy(matches.begin(), matches.end(), ordinals);
        }
        return status();
    });
}

MCGStatus mcg_draft_faces(const MCGShape *target, const char *neutralKey, const char *const *wallKeys,
                         size_t count, double angle, const char *seed, MCGShape **out) {
    if (!out || !seed || !*seed) { return status(MCG_INVALID_INPUT, "A shape output and feature seed are required."); }
    *out = nullptr;
    if (!target) { return status(MCG_MISSING_INPUT, "Select a body to draft.", MCG_INPUT_TARGET); }
    if (!neutralKey || !*neutralKey) {
        return status(MCG_MISSING_INPUT, "Select a planar neutral face.", MCG_INPUT_SUPPORT);
    }
    if (!wallKeys || !count) { return status(MCG_MISSING_INPUT, "Select one or more wall faces.", MCG_INPUT_FACES); }
    if (!std::isfinite(angle) || std::abs(angle) < 1e-6 || std::abs(angle) > fullCircle / 12) {
        return status(MCG_INVALID_INPUT, "Enter a nonzero draft angle up to 30°.", MCG_INPUT_AMOUNT);
    }
    return guarded([&] { return draftBody(*target, neutralKey, wallKeys, count, angle, seed, out); });
}

namespace {
constexpr uint32_t maximumPatternPositions = 100;
constexpr size_t maximumPatternTools = 256;

std::string circularPositionKey(uint32_t position) { return "circular:" + std::to_string(position); }

struct ProfilePlacement {
    TopLoc_Location location;
    std::string key;
};

bool sameSketchFrame(const MCGFrame &frame, const MCGFrame &other) {
    const auto samePoint = [](MCGPoint a, MCGPoint b) { return a.x == b.x && a.y == b.y && a.z == b.z; };
    return samePoint(frame.origin, other.origin) && samePoint(frame.x, other.x) && samePoint(frame.y, other.y);
}

bool isCoincidentRoundCopy(const MCGShape &source, const MCGCutCircle *circle) {
    const auto &round = source.roundExtrusion;
    return circle && round && sameSketchFrame(round->frame, circle->sketchFrame)
        && round->center.x == circle->sketchCenter.x && round->center.y == circle->sketchCenter.y;
}

MCGShape placePatternProfile(const MCGShape &source, const TopLoc_Location &location, const std::string &key) {
    MCGShape copy{source.solid.Moved(location)};
    copy.cutSideFaces = source.cutSideFaces;
    const auto placeTags = [&](const std::vector<ShapeTag> &tags, std::vector<ShapeTag> &result) {
        result.reserve(tags.size());
        for (const auto &tag : tags) {
            auto name = key.empty() ? tag.key : subshapeKey("pattern", "position", {tag.key, key});
            result.push_back({tag.shape.Moved(location), std::move(name), tag.ordinal});
        }
    };
    // Legacy and endpoint-specific ancestry are independent for every instance.
    placeTags(source.tags, copy.tags);
    placeTags(source.stableTags, copy.stableTags);
    return copy;
}

struct RoundCutterSeam {
    gp_Pnt center;
    gp_Trsf orientation;

    TopLoc_Location placedAt(const TopLoc_Location &location) const {
        gp_Trsf translation;
        translation.SetTranslation(gp_Vec(center, center.Transformed(location.Transformation())));
        return TopLoc_Location(translation.Multiplied(orientation));
    }
};

RoundCutterSeam reorientRoundCutter(const gp_Pnt &center, const gp_Dir &normal, double radialAngle,
                                   const MCGCutCircle &circle, double seamOffset = 0) {
    const auto coverage = std::abs(circle.sweep) == fullCircle
        ? circle.sweep * (circle.positions - 1) / circle.positions : circle.sweep;
    // A shared seam oblique to the chord avoids placing the periodic boundaries
    // at the intersection of nearly coincident cylindrical faces.
    const auto angle = radialAngle + coverage / 2 + std::copysign(3 * fullCircle / 8, circle.sweep) + seamOffset;
    gp_Trsf orientation;
    orientation.SetRotation(gp_Ax1(center, normal), angle);
    return {center, orientation};
}

RoundCutterSeam roundExtrusionSeam(const MCGShape::RoundExtrusion &round, const MCGCutCircle &circle) {
    const auto &[center, frame] = round;
    const gp_Vec x(frame.x.x, frame.x.y, frame.x.z), y(frame.y.x, frame.y.y, frame.y.z);
    const gp_Ax3 basis(gp_Pnt(frame.origin.x, frame.origin.y, frame.origin.z), gp_Dir(x.Crossed(y)), gp_Dir(x));
    const auto worldCenter = basis.Location().Translated(gp_Vec(basis.XDirection()) * center.x
                                                        + gp_Vec(basis.YDirection()) * center.y);
    const auto radialAngle = std::atan2(center.y - circle.sketchCenter.y, center.x - circle.sketchCenter.x);
    return reorientRoundCutter(worldCenter, basis.Direction(), radialAngle, circle);
}

std::optional<RoundCutterSeam> roundHoleSeam(const MCGFrame &frame, const MCGCutCircle &circle, double seamOffset = 0) {
    const gp_Vec x(frame.x.x, frame.x.y, frame.x.z), y(frame.y.x, frame.y.y, frame.y.z);
    const gp_Dir patternNormal(circle.normal.x, circle.normal.y, circle.normal.z);
    if (!gp_Dir(x.Crossed(y)).IsParallel(patternNormal, Precision::Angular())) { return std::nullopt; }
    // The Hole tool frame starts at its center and can use the opposite normal
    // from its layout frame. Measure the angle in the pattern's rotation sense.
    const gp_Ax3 basis(gp_Pnt(frame.origin.x, frame.origin.y, frame.origin.z), patternNormal, gp_Dir(x));
    const gp_Vec radial(gp_Pnt(circle.center.x, circle.center.y, circle.center.z), basis.Location());
    const auto radialAngle = std::atan2(radial.Dot(gp_Vec(basis.YDirection())), radial.Dot(gp_Vec(basis.XDirection())));
    return reorientRoundCutter(basis.Location(), patternNormal, radialAngle, circle, seamOffset);
}

bool holeCopiesNearIntersectionTolerance(const RoundCutterSeam &seam, const MCGCutCircle &circle) {
    const gp_Vec radial(gp_Pnt(circle.center.x, circle.center.y, circle.center.z), seam.center);
    const gp_Dir axis(circle.normal.x, circle.normal.y, circle.normal.z);
    const double radius = radial.Crossed(gp_Vec(axis)).Magnitude();
    const double sweep = std::abs(circle.sweep);
    const double pitch = sweep == fullCircle ? sweep / circle.positions
        : std::min(sweep / (circle.positions - 1), fullCircle - sweep);
    const double spacing = 2 * radius * std::sin(pitch / 2);
    // The face intersector can merge periodic boundaries within 10 times the
    // linear confusion tolerance. Include roundoff from calculating the pitch.
    const double tolerance = 10 * Precision::Confusion()
        + 8 * std::numeric_limits<double>::epsilon() * radius;
    return spacing > 0 && spacing <= tolerance;
}

void aliasCoincidentCutCaps(MCGShape &result, const std::vector<const MCGShape *> &tools, uint32_t positions) {
    ShapeMap faces;
    TopExp::MapShapes(result.solid, TopAbs_FACE, faces);
    for (const auto *tool : tools) {
        for (const auto cap : tool->sweepCapTags) {
            if (!cap) { continue; }
            const auto &sourceKey = tool->tags[cap - 1].key;
            const auto *retained = resolve(&result, TopAbs_FACE, subshapeKey("history", "retained", {sourceKey}).c_str());
            const auto *modified = resolve(&result, TopAbs_FACE, subshapeKey("history", "modified", {sourceKey}).c_str());
            if (retained && modified && !retained->IsSame(*modified)) { continue; }
            const auto *face = retained ? retained : modified;
            if (!face) { continue; }
            const auto ordinal = faces.FindIndex(*face);
            if (!ordinal) { continue; }

            // The old Boolean split the periodic wall at each copied seam, but
            // shared the intact circular cap between the coincident cutters.
            Strings priorSources{sourceKey};
            for (uint32_t position = 1; position < positions; ++position) {
                priorSources.insert(subshapeKey("pattern", "position", {sourceKey, circularPositionKey(position)}));
            }
            result.referenceAliases.push_back({*face, subshapeKey("history", "modified", priorSources),
                                               static_cast<uint32_t>(ordinal)});
        }
    }
}

bool sameCircle(const gp_Circ &first, const gp_Circ &second) {
    const double roundoff = 64 * std::numeric_limits<double>::epsilon()
        * std::max({1.0, first.Radius(), second.Radius(), first.Location().XYZ().Modulus(), second.Location().XYZ().Modulus()});
    return first.Location().Distance(second.Location()) <= roundoff && std::abs(first.Radius() - second.Radius()) <= roundoff
        && first.Axis().IsParallel(second.Axis(), Precision::Angular());
}

std::optional<gp_Circ> completeCircle(const TopoDS_Edge &edge) {
    if (!BRep_Tool::IsClosed(edge) || !BRep_Tool::IsGeometric(edge) || BRep_Tool::Degenerated(edge)) {
        return std::nullopt;
    }
    const BRepAdaptor_Curve curve(edge);
    if (curve.GetType() != GeomAbs_Circle
        || std::abs(curve.LastParameter() - curve.FirstParameter() - fullCircle) > Precision::Angular()) {
        return std::nullopt;
    }
    return curve.Circle();
}

bool hasSameCompleteRim(const TopoDS_Shape &edge, const TopoDS_Shape &source) {
    if (edge.IsSame(source)) { return true; }
    const auto a = completeCircle(TopoDS::Edge(edge)), b = completeCircle(TopoDS::Edge(source));
    return a && b && sameCircle(*a, *b);
}

std::optional<gp_Circ> circularFloorBoundary(const TopoDS_Face &face) {
    ShapeMap wires, edges;
    TopExp::MapShapes(face, TopAbs_WIRE, wires);
    if (wires.Extent() != 1 || !BRep_Tool::IsClosed(wires(1))) { return std::nullopt; }
    TopExp::MapShapes(wires(1), TopAbs_EDGE, edges);
    return edges.Extent() == 1 ? completeCircle(TopoDS::Edge(edges(1))) : std::nullopt;
}

bool hasSameCircularFloor(const TopoDS_Shape &face, const TopoDS_Shape &source) {
    if (face.IsSame(source)) { return true; }
    const auto first = TopoDS::Face(face), second = TopoDS::Face(source);
    gp_Pln a, b;
    if (!supportPlane(first, a) || !supportPlane(second, b)
        || !a.Axis().Direction().IsEqual(b.Axis().Direction(), Precision::Angular())) { return false; }
    const auto firstRim = circularFloorBoundary(first), secondRim = circularFloorBoundary(second);
    return firstRim && secondRim && sameCircle(*firstRim, *secondRim);
}

void aliasRedundantHoleReferences(MCGShape &filtered, const MCGShape &original, const MCGShape &target,
                                  TopAbs_ShapeEnum type, const std::vector<uint32_t> &originalHistory,
                                  const std::vector<uint32_t> &filteredHistory) {
    if (originalHistory.size() != filteredHistory.size() || originalHistory.empty()) { return; }
    ShapeMap inputShapes, originalShapes, filteredShapes;
    TopExp::MapShapes(target.solid, type, inputShapes);
    TopExp::MapShapes(original.solid, type, originalShapes);
    TopExp::MapShapes(filtered.solid, type, filteredShapes);
    if (originalHistory.size() != static_cast<size_t>(inputShapes.Extent()) + 1) { return; }
    std::vector<uint32_t> equivalent(static_cast<size_t>(originalShapes.Extent()) + 1);
    const auto sameDomain = type == TopAbs_EDGE ? hasSameCompleteRim : hasSameCircularFloor;
    for (size_t source = 1; source < originalHistory.size(); ++source) {
        const auto before = originalHistory[source], after = filteredHistory[source];
        if (!before || before > static_cast<uint32_t>(originalShapes.Extent())
            || !after || after > static_cast<uint32_t>(filteredShapes.Extent())) { continue; }
        const auto &stockShape = inputShapes(static_cast<int>(source));
        const auto &oldShape = originalShapes(static_cast<int>(before));
        const auto &newShape = filteredShapes(static_cast<int>(after));
        // The two Boolean histories identify a unique descendant of the
        // same stock subshape. Only migrate intact domains.
        if (oldShape.IsSame(newShape) || (sameDomain(oldShape, stockShape) && sameDomain(newShape, stockShape))) {
            equivalent[before] = after;
        }
    }
    const auto alias = [&](const ShapeTag &tag) {
        if (tag.shape.ShapeType() != type || tag.ordinal >= equivalent.size() || !equivalent[tag.ordinal]
            || resolve(&filtered, type, tag.key.c_str())) { return; }
        const auto *prior = resolve(&original, type, tag.key.c_str());
        if (!prior || !prior->IsSame(tag.shape)) { return; }
        const auto ordinal = equivalent[tag.ordinal];
        filtered.referenceAliases.push_back({filteredShapes(static_cast<int>(ordinal)), tag.key, ordinal});
    };
    for (const auto *tags : {&original.tags, &original.stableTags, &original.referenceAliases}) {
        for (const auto &tag : *tags) { alias(tag); }
    }
    if (type == TopAbs_FACE) {
        for (const auto &record : original.faceLineage) {
            if (record.published) { alias(record.tag); }
        }
    }
}

using PatternOmissions = std::array<bool, maximumPatternPositions>;

MCGStatus readPatternOmissions(uint32_t positions, const uint32_t *omissions, size_t omissionCount,
                               PatternOmissions &omitted) {
    if (omissionCount > positions - 1 || (omissionCount > 0 && !omissions)) {
        return status(MCG_INVALID_INPUT, "Choose valid pattern positions to omit.");
    }
    for (size_t i = 0; i < omissionCount; ++i) {
        const auto position = omissions[i];
        if (position == 0 || position >= positions || omitted[position]) {
            return status(MCG_INVALID_INPUT, "Choose distinct pattern positions other than the seed.", MCG_INPUT_NONE, i + 1);
        }
        omitted[position] = true;
    }
    return status();
}

struct HoleTermination {
    gp_Pln plane;
    gp_Pnt mouth;
    gp_Vec inward;
    double length;
};

MCGStatus trimHoleTool(MCGShape &cutter, const HoleTermination &termination, size_t position) {
    const auto failure = status(MCG_INVALID_SHAPE, "The end face could not trim the entire hole.",
                                MCG_INPUT_HOLE_END_FACE, position);
    TopoDS_Shape mouth, bottom;
    const auto far = termination.mouth.Translated(termination.inward * termination.length);
    for (TopExp_Explorer faces(cutter.solid, TopAbs_FACE); faces.More(); faces.Next()) {
        gp_Pln plane;
        if (!supportPlane(TopoDS::Face(faces.Current()), plane)
            || std::abs(gp_Vec(plane.Axis().Direction()).Dot(termination.inward)) < 1 - 1e-12) { continue; }
        if (plane.Distance(termination.mouth) <= tolerance) { mouth = faces.Current(); }
        if (plane.Distance(far) <= tolerance) { bottom = faces.Current(); }
    }
    if (mouth.IsNull() || bottom.IsNull()) { return failure; }

    try {
        BRepAlgoAPI_Splitter splitter;
        const auto [solid, end] = trimSweep(splitter, cutter.solid, mouth, termination.plane);
        const auto shapes = maps(solid), originalEnd = maps(bottom), trimmedEnd = maps(end);
        const auto remap = [&](std::vector<ShapeTag> &tags) {
            std::vector<ShapeTag> trimmed;
            for (const auto &tag : tags) {
                const auto type = std::find(selectable.begin(), selectable.end(), tag.shape.ShapeType());
                if (type == selectable.end()) { continue; }
                const auto slot = static_cast<size_t>(type - selectable.begin());
                const auto &topology = shapes[slot];
                int ordinal = topology.FindIndex(tag.shape);
                if (!ordinal) {
                    for (const auto &image : splitter.Modified(tag.shape)) {
                        const int candidate = topology.FindIndex(image);
                        if (!candidate) { continue; }
                        if (ordinal && ordinal != candidate) { ordinal = 0; break; }
                        ordinal = candidate;
                    }
                }
                if (!ordinal && originalEnd[slot].Extent() == 1 && trimmedEnd[slot].Extent() == 1
                    && originalEnd[slot].Contains(tag.shape)) {
                    // The new cap (or its unique boundary) replaces the temporary flat bottom.
                    ordinal = topology.FindIndex(trimmedEnd[slot](1));
                }
                if (ordinal) { trimmed.push_back({topology(ordinal), tag.key, static_cast<uint32_t>(ordinal)}); }
            }
            tags = std::move(trimmed);
        };
        remap(cutter.tags);
        remap(cutter.stableTags);
        cutter.solid = solid;
        cutter.cutSideFaces.clear();
        for (const auto &item : cutter.tags) {
            if (item.shape.ShapeType() == TopAbs_FACE
                && BRepAdaptor_Surface(TopoDS::Face(item.shape)).GetType() == GeomAbs_Cylinder) {
                cutter.cutSideFaces.push_back(item.ordinal);
            }
        }
        MCGProperties measured{};
        return oneValidSolid(solid, measured, 800000).code == MCG_OK ? status() : failure;
    } catch (const ProfileError &) {
        return failure;
    }
}

template <bool keyedPlacement = false, typename Place>
MCGStatus cutPattern(const MCGShape *target, const MCGShape *const *tools, size_t count,
                     uint32_t positions, Place place, MCGShape **out, const MCGCutCircle *circle = nullptr,
                     const uint32_t *omissions = nullptr, size_t omissionCount = 0,
                     const HoleTermination *termination = nullptr) {
    if (!target) { return status(MCG_MISSING_INPUT, "Select a target body.", MCG_INPUT_TARGET); }
    if (!tools || !count) { return status(MCG_MISSING_INPUT, "Select a profile for the cut.", MCG_INPUT_PROFILE); }
    if (positions < (keyedPlacement ? 1 : 2) || positions > maximumPatternPositions
        || count > maximumPatternTools / positions) {
        return status(MCG_INVALID_INPUT, "Reduce the pattern to at most 100 positions and 256 cut profiles.");
    }
    PatternOmissions omitted{};
    const auto omit = readPatternOmissions(positions, omissions, omissionCount, omitted);
    if (omit.code != MCG_OK) { return omit; }

    std::vector<bool> coincides(count);
    std::vector<const MCGShape *> coincident;
    for (size_t seed = 0; seed < count; ++seed) {
        if (!tools[seed]) { return status(MCG_MISSING_INPUT, "A seed profile is missing.", MCG_INPUT_PROFILE); }
        if (isCoincidentRoundCopy(*tools[seed], circle)) {
            // The whole B-rep occupies the same region at every position. A
            // rotated parameter seam must not split the face or its rims.
            coincides[seed] = true;
            coincident.push_back(tools[seed]);
        }
    }
    const auto attempt = [&](const std::vector<std::optional<RoundCutterSeam>> &seams, MCGShape **result) {
        std::vector<MCGShape> placed;
        placed.reserve(positions * count);
        std::vector<const MCGShape *> cutterPointers;
        cutterPointers.reserve(positions * count);
        std::vector<uint32_t> cutterPositions;
        cutterPositions.reserve(positions * count);
        for (uint32_t position = 0; position < positions; ++position) {
            if (omitted[position]) { continue; }
            const auto placement = position == 0 && !keyedPlacement ? ProfilePlacement{} : place(position);
            for (size_t seed = 0; seed < count; ++seed) {
                if (position != 0 && coincides[seed]) { continue; }
                cutterPositions.push_back(coincides[seed] ? positions : position);
                const auto *seam = !seams.empty() && seams[seed] ? &*seams[seed] : nullptr;
                if (position == 0 && !keyedPlacement && !seam && !termination) {
                    cutterPointers.push_back(tools[seed]);
                    continue;
                }
                const auto &source = *tools[seed];
                const auto location = seam ? seam->placedAt(placement.location) : placement.location;
                placed.push_back(placePatternProfile(source, location, placement.key));
                if (termination) {
                    const auto check = trimHoleTool(placed.back(), *termination, position + 1);
                    if (check.code != MCG_OK) { return check; }
                }
                cutterPointers.push_back(&placed.back());
            }
        }
        std::vector<size_t> redundant;
        StockDescendants originalHistory;
        const bool holePattern = count == 1 && tools[0]->holeAxisFrame.has_value();
        const CutPositionInputs evidence{positions, cutterPositions, holePattern ? &redundant : nullptr,
                                         holePattern ? &originalHistory : nullptr};
        MCGShape *initial = nullptr;
        const auto report = booleanResult<BRepAlgoAPI_Cut>(target, cutterPointers.data(), cutterPointers.size(), &initial,
                                                          coincident.size() == count ? nullptr : &evidence);
        std::unique_ptr<MCGShape> proposed(initial);
        if (report.code != MCG_OK) { return report; }
        if (redundant.empty()) {
            *result = proposed.release();
            return report;
        }

        // A cutter that removes no stock can still appear in OCCT's shape
        // history for existing faces. Repeat without it to keep those stock
        // references and periodic seams independent of the missed copy.
        std::vector<const MCGShape *> effectiveCutters;
        std::vector<uint32_t> effectivePositions;
        for (size_t i = 0; i < cutterPointers.size(); ++i) {
            if (std::find(redundant.begin(), redundant.end(), i) != redundant.end()) { continue; }
            effectiveCutters.push_back(cutterPointers[i]);
            effectivePositions.push_back(cutterPositions[i]);
        }
        if (!effectiveCutters.empty()) {
            MCGShape *filtered = nullptr;
            StockDescendants filteredHistory;
            const CutPositionInputs filteredEvidence{positions, effectivePositions, nullptr, &filteredHistory};
            const auto filteredReport = booleanResult<BRepAlgoAPI_Cut>(target, effectiveCutters.data(), effectiveCutters.size(),
                                                                       &filtered, &filteredEvidence);
            std::unique_ptr<MCGShape> replacement(filtered);
            if (filteredReport.code == MCG_OK) {
                guarded([&] {
                    for (const auto slot : {MCG_FACE, MCG_EDGE}) {
                        aliasRedundantHoleReferences(*replacement, *proposed, *target, selectable[slot],
                                                     originalHistory[slot], filteredHistory[slot]);
                    }
                    return status();
                });
                proposed = std::move(replacement);
            }
        }
        *result = proposed.release();
        return report;
    };

    std::vector<std::optional<RoundCutterSeam>> sharedSeams;
    bool preferSharedSeams = false;
    if (circle) {
        sharedSeams.resize(count);
        for (size_t seed = 0; seed < count; ++seed) {
            const auto &tool = *tools[seed];
            const auto &round = tool.roundExtrusion;
            if (!coincides[seed] && round && sameSketchFrame(round->frame, circle->sketchFrame)) {
                sharedSeams[seed] = roundExtrusionSeam(*round, *circle);
            } else if (tool.holeAxisFrame) {
                auto &seam = sharedSeams[seed];
                seam = roundHoleSeam(*tool.holeAxisFrame, *circle);
                preferSharedSeams = preferSharedSeams || (seam && holeCopiesNearIntersectionTolerance(*seam, *circle));
            }
        }
    }
    MCGShape *cut = nullptr;
    const std::vector<std::optional<RoundCutterSeam>> originalSeams;
    auto report = attempt(preferSharedSeams ? sharedSeams : originalSeams, &cut);
    if (report.code != MCG_OK && std::any_of(sharedSeams.begin(), sharedSeams.end(), [](const auto &seam) { return seam.has_value(); })) {
        const auto recovered = attempt(preferSharedSeams ? originalSeams : sharedSeams, &cut);
        if (recovered.code == MCG_OK || preferSharedSeams) { report = recovered; }
    }
    if (report.code != MCG_OK && preferSharedSeams) {
        // Near the intersection tolerance, move the common seams away from the
        // first oblique direction if both previous placements failed.
        for (size_t seed = 0; seed < count; ++seed) {
            const auto &frame = tools[seed]->holeAxisFrame;
            auto &seam = sharedSeams[seed];
            if (frame && seam && holeCopiesNearIntersectionTolerance(*seam, *circle)) {
                seam = roundHoleSeam(*frame, *circle, std::copysign(fullCircle / 16, -circle->sweep));
            }
        }
        const auto recovered = attempt(sharedSeams, &cut);
        if (recovered.code == MCG_OK) { report = recovered; }
    }
    if (report.code == MCG_OK) {
        std::unique_ptr<MCGShape> result(cut);
        if (!coincident.empty()) { aliasCoincidentCutCaps(*result, coincident, positions); }
        if (coincident.size() == count) {
            result->cutPatternDiagnostics.assign(positions, MCG_CUT_POSITION_COINCIDENT);
            result->cutPatternDiagnostics.front() = MCG_CUT_POSITION_UNCLASSIFIED;
        }
        if (omissionCount > 0) {
            result->cutPatternDiagnostics.resize(positions, MCG_CUT_POSITION_UNCLASSIFIED);
            for (size_t i = 0; i < omissionCount; ++i) {
                result->cutPatternDiagnostics[omissions[i]] = MCG_CUT_POSITION_OMITTED;
            }
        }
        *out = result.release();
    }
    return report;
}

MCGStatus joinPatternInOrder(const MCGShape *target, const std::vector<const MCGShape *> &profiles, MCGShape **out) {
    std::unique_ptr<MCGShape> current;
    for (const auto *profile : profiles) {
        MCGShape *joined = nullptr;
        const auto step = booleanResult<BRepAlgoAPI_Fuse>(current ? current.get() : target, &profile, 1, &joined);
        if (step.code != MCG_OK) { return step; }
        current.reset(joined);
    }
    MCGProperties before{}, after{};
    const auto targetCheck = oneValidSolid(target->solid, before);
    if (targetCheck.code != MCG_OK) { return targetCheck; }
    const auto resultCheck = oneValidSolid(current->solid, after);
    if (resultCheck.code != MCG_OK) { return resultCheck; }
    const auto addition = checkPatternAddition(before, after);
    if (addition.code != MCG_OK) { return addition; }
    *out = current.release();
    return status();
}

template <typename Place>
MCGStatus joinPattern(const MCGShape *target, const MCGShape *const *tools, size_t count,
                      uint32_t positions, Place place, MCGShape **out, const MCGCutCircle *circle = nullptr) {
    if (!target) { return status(MCG_MISSING_INPUT, "Select a target body.", MCG_INPUT_TARGET); }
    if (!tools || !count) { return status(MCG_MISSING_INPUT, "Select a profile to join.", MCG_INPUT_PROFILE); }
    if (positions < 2 || positions > maximumPatternPositions || count > maximumPatternTools / positions) {
        return status(MCG_INVALID_INPUT, "Reduce the pattern to at most 100 positions and 256 joined profiles.");
    }
    std::vector<bool> coincides(count);
    std::vector<std::optional<RoundCutterSeam>> seams(count);
    bool canShiftSeams = false;
    for (size_t seed = 0; seed < count; ++seed) {
        if (!tools[seed]) { return status(MCG_MISSING_INPUT, "A seed profile is missing.", MCG_INPUT_PROFILE); }
        const auto &profile = *tools[seed];
        coincides[seed] = isCoincidentRoundCopy(profile, circle);
        if (circle && !coincides[seed] && profile.roundExtrusion
            && sameSketchFrame(profile.roundExtrusion->frame, circle->sketchFrame)) {
            seams[seed] = roundExtrusionSeam(*profile.roundExtrusion, *circle);
            canShiftSeams = true;
        }
    }
    const auto fuse = [&](bool shiftSeams, bool sequential = false) {
        std::vector<MCGShape> placed;
        std::vector<const MCGShape *> profiles;
        placed.reserve(positions * count);
        profiles.reserve(positions * count);
        for (uint32_t position = 0; position < positions; ++position) {
            const auto placement = position == 0 ? ProfilePlacement{} : place(position);
            for (size_t seed = 0; seed < count; ++seed) {
                if (position != 0 && coincides[seed]) { continue; }
                const auto *seam = shiftSeams && seams[seed] ? &*seams[seed] : nullptr;
                if (position == 0 && !seam) {
                    profiles.push_back(tools[seed]);
                } else {
                    const auto location = seam ? seam->placedAt(placement.location) : placement.location;
                    placed.push_back(placePatternProfile(*tools[seed], location, placement.key));
                    profiles.push_back(&placed.back());
                }
            }
        }
        return sequential ? joinPatternInOrder(target, profiles, out)
            : booleanResult<BRepAlgoAPI_Fuse, BooleanPolicy::addingPattern>(target, profiles.data(), profiles.size(), out);
    };
    const auto report = fuse(false);
    if (report.code != MCG_OK && canShiftSeams) {
        const auto recovered = fuse(true);
        if (recovered.code == MCG_OK) { return recovered; }
        // OCCT can lose the stock intersection when many nearly coincident
        // cylindrical walls participate in one Common and Fuse. Add poses
        // in order to limit each intersection to the current outer boundary.
        const auto sequential = fuse(false, true);
        if (sequential.code == MCG_OK) { return sequential; }
        const auto aligned = fuse(true, true);
        if (aligned.code == MCG_OK) { return aligned; }
    }
    return report;
}

template <typename Apply>
MCGStatus gridPositions(MCGCutGrid grid, Apply apply) {
    if (grid.columns == 0 || grid.rows == 0
        || grid.columns > maximumPatternPositions || grid.rows > maximumPatternPositions) {
        return status(MCG_INVALID_INPUT, "Enter valid row and column counts.");
    }
    return guarded([&] {
        const gp_Vec column(grid.columnStep.x, grid.columnStep.y, grid.columnStep.z);
        const gp_Vec row(grid.rowStep.x, grid.rowStep.y, grid.rowStep.z);
        const auto validStep = [](double length, uint32_t copies) {
            return copies == 1 ? length == 0 : length >= 0.001 - 1e-12 && length <= 100000 + 1e-8;
        };
        if (!validStep(column.Magnitude(), grid.columns) || !validStep(row.Magnitude(), grid.rows)) {
            return status(MCG_INVALID_INPUT, "Enter a valid pattern spacing on each repeated axis.");
        }
        const auto place = [&](uint32_t position) {
            const uint32_t x = position % grid.columns;
            const uint32_t y = position / grid.columns;
            gp_Trsf transform;
            transform.SetTranslation(column * x + row * y);
            return ProfilePlacement{TopLoc_Location(transform), std::to_string(x) + ":" + std::to_string(y)};
        };
        return apply(grid.columns * grid.rows, place);
    });
}

template <typename Apply>
MCGStatus circularPositions(MCGCutCircle circle, Apply apply) {
    if (circle.positions < 2 || circle.positions > maximumPatternPositions) {
        return status(MCG_INVALID_INPUT, "Enter between 2 and 100 circular pattern positions.");
    }
    const double turn = 2 * std::acos(-1.0);
    const double sweepMagnitude = std::abs(circle.sweep);
    if (!std::isfinite(sweepMagnitude) || sweepMagnitude < 1e-6 || sweepMagnitude > turn
        || !std::isfinite(circle.center.x) || !std::isfinite(circle.center.y) || !std::isfinite(circle.center.z)) {
        return status(MCG_INVALID_INPUT, "Enter a valid center and sweep for the circular pattern.");
    }
    const bool fullTurn = sweepMagnitude == turn;
    const double step = circle.sweep / (fullTurn ? circle.positions : circle.positions - 1);
    return guarded([&] {
        const gp_Vec normal(circle.normal.x, circle.normal.y, circle.normal.z);
        if (!std::isfinite(normal.Magnitude()) || normal.Magnitude() < 1e-8) {
            return status(MCG_INVALID_INPUT, "The sketch does not define a pattern axis.");
        }
        const gp_Ax1 axis(gp_Pnt(circle.center.x, circle.center.y, circle.center.z), gp_Dir(normal));
        const auto place = [&](uint32_t position) {
            gp_Trsf transform;
            const double angle = !fullTurn && position == circle.positions - 1 ? circle.sweep : step * position;
            transform.SetRotation(axis, angle);
            return ProfilePlacement{TopLoc_Location(transform), circularPositionKey(position)};
        };
        return apply(circle.positions, place);
    });
}

template <typename Apply>
MCGStatus holeLayoutPositions(const MCGHolePlacement *positions, size_t count, MCGFrame frame, Apply apply) {
    if (!positions || count < 1 || count > maximumPatternPositions) {
        return status(MCG_INVALID_INPUT, "Select from 1 to 100 sketch centers.", MCG_INPUT_PROFILE);
    }
    return guarded([&] {
        SketchPlaneGeometry section;
        if (!readSketchPlane(section, frame)) {
            return status(MCG_INVALID_INPUT, "Choose a valid hole entry face.", MCG_INPUT_SUPPORT);
        }
        std::vector<ProfilePlacement> placements;
        placements.reserve(count);
        Strings keys;
        for (size_t i = 0; i < count; ++i) {
            const auto &position = positions[i];
            if (!position.key || !*position.key || !keys.insert(position.key).second) {
                return status(MCG_INVALID_INPUT, "Choose a distinct sketch curve for each center.", MCG_INPUT_PROFILE, i + 1);
            }
            const auto &offset = position.offset;
            const gp_Vec shift(offset.x, offset.y, offset.z);
            if (!std::isfinite(offset.x) || !std::isfinite(offset.y) || !std::isfinite(offset.z)
                || std::max({std::abs(offset.x), std::abs(offset.y), std::abs(offset.z)}) > 200000 + tolerance
                || (!i && shift.SquareMagnitude() != 0) || std::abs(shift.Dot(section.normal)) > tolerance) {
                return status(MCG_INVALID_INPUT, "Place each sketch center in the hole entry plane.", MCG_INPUT_PROFILE, i + 1);
            }
            const auto matches = [&](const ProfilePlacement &other) {
                const auto &translation = other.location.Transformation().TranslationPart();
                return (shift - gp_Vec(translation)).SquareMagnitude() <= tolerance * tolerance;
            };
            if (std::any_of(placements.cbegin(), placements.cend(), matches)) {
                return status(MCG_INVALID_INPUT, "Select centers at different locations.", MCG_INPUT_PROFILE, i + 1);
            }
            gp_Trsf transform;
            transform.SetTranslation(shift);
            placements.push_back({TopLoc_Location(transform), "sketch-center:" + std::string(position.key)});
        }
        return apply(static_cast<uint32_t>(count), [&](uint32_t index) { return placements[index]; });
    });
}

template <bool joining>
MCGStatus sweepGrid(const MCGShape *target, const MCGShape *const *tools,
                    size_t count, MCGCutGrid grid, MCGShape **out,
                    const uint32_t *omissions = nullptr, size_t omissionCount = 0) {
    if (!out) { return status(MCG_INVALID_INPUT, "A shape output is required."); }
    *out = nullptr;
    return gridPositions(grid, [&](uint32_t positions, auto place) {
        if constexpr (joining) { return joinPattern(target, tools, count, positions, place, out); }
        else { return cutPattern(target, tools, count, positions, place, out, nullptr, omissions, omissionCount); }
    });
}

template <bool joining>
MCGStatus sweepCircle(const MCGShape *target, const MCGShape *const *tools,
                      size_t count, MCGCutCircle circle, MCGShape **out,
                      const uint32_t *omissions = nullptr, size_t omissionCount = 0) {
    if (!out) { return status(MCG_INVALID_INPUT, "A shape output is required."); }
    *out = nullptr;
    return circularPositions(circle, [&](uint32_t positions, auto place) {
        if constexpr (joining) { return joinPattern(target, tools, count, positions, place, out, &circle); }
        else { return cutPattern(target, tools, count, positions, place, out, &circle, omissions, omissionCount); }
    });
}

struct TerminatedExtrusion {
    const MCGCurve *curves;
    size_t count;
    MCGFrame frame;
    MCGPlane end;
    double direction;
    MCGSweepMode mode;
};

MCGFrame placeSketchFrame(const MCGFrame &frame, const TopLoc_Location &location) {
    const auto &transform = location.Transformation();
    const auto origin = gp_Pnt(frame.origin.x, frame.origin.y, frame.origin.z).Transformed(transform);
    const auto x = gp_Vec(frame.x.x, frame.x.y, frame.x.z).Transformed(transform);
    const auto y = gp_Vec(frame.y.x, frame.y.y, frame.y.z).Transformed(transform);
    return {point(origin), {x.X(), x.Y(), x.Z()}, {y.X(), y.Y(), y.Z()}};
}

template <bool keyedPlacement = false, typename Place, typename Label>
MCGStatus cutHoleToPlane(const MCGShape *target, MCGFrame frame, MCGHoleTool hole, MCGPlane end,
                         const char *seed, uint32_t positions, Place place, Label label, MCGShape **out,
                         const MCGCutCircle *circle = nullptr, bool coincident = false,
                         const uint32_t *omissions = nullptr, size_t omissionCount = 0) {
    if (!out) { return status(MCG_INVALID_INPUT, "A shape output is required."); }
    *out = nullptr;
    if (!target) { return status(MCG_MISSING_INPUT, "Select a target body.", MCG_INPUT_TARGET); }
    if (positions < 1 || positions > maximumPatternPositions) {
        return status(MCG_INVALID_INPUT, "Use at most 100 hole positions.");
    }
    PatternOmissions omitted{};
    const auto omit = readPatternOmissions(positions, omissions, omissionCount, omitted);
    if (omit.code != MCG_OK) { return omit; }

    const std::array<double, 6> coordinates{end.origin.x, end.origin.y, end.origin.z,
                                            end.normal.x, end.normal.y, end.normal.z};
    const double scale = std::max({std::abs(end.normal.x), std::abs(end.normal.y), std::abs(end.normal.z)});
    if (!(scale > 0) || !std::all_of(coordinates.begin(), coordinates.end(), [](double value) { return std::isfinite(value); })) {
        return status(MCG_INVALID_INPUT, "Choose a valid planar end face.", MCG_INPUT_HOLE_END_FACE);
    }
    const auto annotate = [&](MCGStatus report) {
        if ((positions > 1 || keyedPlacement) && report.input == MCG_INPUT_HOLE_END_FACE
            && report.inputNumber > 0 && report.inputNumber <= positions) {
            const auto detail = label(static_cast<uint32_t>(report.inputNumber - 1)) + ": " + report.message;
            std::snprintf(report.message, sizeof(report.message), "%s", detail.c_str());
        }
        return report;
    };
    return guarded([&] {
        SketchPlaneGeometry section;
        if (!readSketchPlane(section, frame)) {
            return status(MCG_INVALID_INPUT, "Choose a valid hole placement face.", MCG_INPUT_SUPPORT);
        }
        const auto mouth = section.pointAt(hole.center);
        const auto inward = -section.normal;
        const gp_Pln plane(gp_Pnt(end.origin.x, end.origin.y, end.origin.z),
                           gp_Dir(end.normal.x / scale, end.normal.y / scale, end.normal.z / scale));
        const gp_Vec planeNormal(plane.Axis().Direction());
        const double incidence = inward.Dot(planeNormal);
        if (std::abs(incidence) <= 1e-9) {
            return status(MCG_INVALID_INPUT, "Choose a face that the hole direction reaches.", MCG_INPUT_HOLE_END_FACE);
        }
        const double gradient = inward.CrossMagnitude(planeNormal) / std::abs(incidence);
        const bool parallel = gradient <= 1e-12;
        const bool standard = hole.entrance == MCG_HOLE_STANDARD;
        const auto shaft = hole.diameter / 2;
        const auto entrance = standard ? shaft : hole.entranceDiameter / 2;
        // The widest radius at the seat matters for a counterbore. The
        // countersink's allowable depth varies linearly from mouth to shaft.
        const auto seatRadius = hole.entrance == MCG_HOLE_COUNTERBORE ? entrance : shaft;
        const auto seedDepth = gp_Vec(mouth, plane.Location()).Dot(planeNormal) / incidence;
        double farthest = 0;
        for (uint32_t position = 0; position < positions; ++position) {
            if (omitted[position] || (position && coincident)) { continue; }
            const auto center = position ? mouth.Transformed(place(position).location.Transformation()) : mouth;
            const auto depth = gp_Vec(center, plane.Location()).Dot(planeNormal) / incidence;
            if (depth - entrance * gradient < 0.001) {
                return annotate(status(MCG_INVALID_INPUT, "The end face must lie ahead of the entire hole opening.",
                                       MCG_INPUT_HOLE_END_FACE, position + 1));
            }
            if (!standard && depth - seatRadius * gradient < hole.entranceDepth + 0.001) {
                return annotate(status(MCG_INVALID_INPUT, "The end face must leave at least 0.001 mm of shaft past the entrance.",
                                       MCG_INPUT_HOLE_END_FACE, position + 1));
            }
            const auto maxTravel = depth + shaft * gradient;
            if (maxTravel > 100000) {
                return annotate(status(MCG_INVALID_INPUT, "The end face exceeds 100,000 mm of hole travel.",
                                       MCG_INPUT_HOLE_END_FACE, position + 1));
            }
            farthest = std::max(farthest, maxTravel);
        }
        hole.length = parallel ? seedDepth : farthest + 0.01;
        MCGShape *raw = nullptr;
        const auto check = mcg_make_hole_tool(frame, hole, seed, &raw);
        std::unique_ptr<MCGShape> tool(raw);
        if (check.code != MCG_OK) { return check; }
        const HoleTermination termination{plane, mouth, inward, hole.length};
        if ((positions == 1 && !keyedPlacement) || coincident) {
            if (!parallel) {
                const auto trim = trimHoleTool(*tool, termination, 1);
                if (trim.code != MCG_OK) { return annotate(trim); }
            }
            if (coincident) { return mcg_cut_coincident_hole(target, tool.get(), positions, out); }
            const auto *cutter = tool.get();
            return mcg_cut(target, &cutter, 1, out);
        }
        const auto *cutter = tool.get();
        return annotate(cutPattern<keyedPlacement>(target, &cutter, 1, positions, place, out, circle,
                                                   omissions, omissionCount, parallel ? nullptr : &termination));
    });
}

template <typename Place, typename Label>
MCGStatus sweepPatternToPlane(const MCGShape *target, const TerminatedExtrusion &sweep, uint32_t positions,
                             Place place, Label label, MCGShape **out, const MCGCutCircle *circle = nullptr) {
    if (!target) { return status(MCG_MISSING_INPUT, "Select a target body.", MCG_INPUT_TARGET); }
    if (sweep.mode != MCG_SWEEP_JOIN && sweep.mode != MCG_SWEEP_CUT) {
        return status(MCG_INVALID_INPUT, "Choose Join or Cut for the pattern.");
    }
    const auto budget = status(MCG_INVALID_INPUT, "Reduce the pattern to at most 100 positions and 256 swept profiles.");
    if (positions < 2 || positions > maximumPatternPositions) { return budget; }

    const auto sweepAt = [&](const TopLoc_Location &location, uint32_t position, std::unique_ptr<MCGSolids> &group) {
        MCGSolids *raw = nullptr;
        auto report = mcg_extrude_to_plane(sweep.curves, sweep.count, placeSketchFrame(sweep.frame, location),
                                           sweep.end, sweep.direction, sweep.mode, &raw);
        group.reset(raw);
        if (report.input == MCG_INPUT_SUPPORT) {
            const auto detail = label(position) + ": " + report.message;
            std::snprintf(report.message, sizeof(report.message), "%s", detail.c_str());
        }
        return report;
    };

    std::unique_ptr<MCGSolids> seeds;
    const auto seedReport = sweepAt({}, 0, seeds);
    if (seedReport.code != MCG_OK) { return seedReport; }
    const size_t count = seeds->shapes.size();
    if (count > maximumPatternTools / positions) { return budget; }

    std::vector<bool> coincides(count);
    std::vector<const MCGShape *> coincident;
    for (size_t seed = 0; seed < count; ++seed) {
        const auto *tool = seeds->shapes[seed].get();
        if (isCoincidentRoundCopy(*tool, circle)) {
            coincides[seed] = true;
            coincident.push_back(tool);
        }
    }
    const bool joining = sweep.mode == MCG_SWEEP_JOIN;
    if (coincident.size() == count) {
        // A rotationally symmetric section trimmed by the common plane occupies the same region at every pose.
        return joining ? joinPattern(target, coincident.data(), count, positions, place, out, circle)
            : cutPattern(target, coincident.data(), count, positions, place, out, circle);
    }

    std::optional<RoundCutterSeam> seam;
    if (circle && count == 1 && seeds->shapes.front()->roundExtrusion) {
        seam = roundExtrusionSeam(*seeds->shapes.front()->roundExtrusion, *circle);
    }
    const auto combine = [&](bool shiftSeam) {
        std::unique_ptr<MCGSolids> shiftedSeed;
        const MCGSolids *start = seeds.get();
        if (shiftSeam) {
            const auto report = sweepAt(seam->placedAt({}), 0, shiftedSeed);
            if (report.code != MCG_OK) { return report; }
            start = shiftedSeed.get();
        }
        std::vector<MCGShape> placed;
        std::vector<const MCGShape *> tools;
        std::vector<uint32_t> cutterPositions;
        placed.reserve(positions * count);
        tools.reserve(positions * count);
        cutterPositions.reserve(positions * count);
        for (size_t seed = 0; seed < count; ++seed) {
            tools.push_back(start->shapes[seed].get());
            cutterPositions.push_back(coincides[seed] ? positions : 0);
        }
        for (uint32_t position = 1; position < positions; ++position) {
            const auto pose = place(position);
            const auto location = shiftSeam ? seam->placedAt(pose.location) : pose.location;
            std::unique_ptr<MCGSolids> group;
            const auto report = sweepAt(location, position, group);
            if (report.code != MCG_OK) { return report; }
            if (group->shapes.size() != count) {
                return status(MCG_INVALID_SHAPE, "OCCT returned different profiles at a pattern position.", MCG_INPUT_PROFILE);
            }
            for (size_t seed = 0; seed < count; ++seed) {
                if (coincides[seed]) { continue; }
                // The shape already sits at its pose. Only scope its history to this position.
                placed.push_back(placePatternProfile(*group->shapes[seed], {}, pose.key));
                tools.push_back(&placed.back());
                cutterPositions.push_back(position);
            }
        }
        if (joining) {
            const auto report = booleanResult<BRepAlgoAPI_Fuse, BooleanPolicy::addingPattern>(target, tools.data(), tools.size(), out);
            if (report.code == MCG_OK || !shiftSeam) { return report; }
            const auto sequential = joinPatternInOrder(target, tools, out);
            return sequential.code == MCG_OK ? sequential : report;
        }
        const CutPositionInputs evidence{positions, cutterPositions, nullptr, nullptr};
        const auto report = booleanResult<BRepAlgoAPI_Cut>(target, tools.data(), tools.size(), out, &evidence);
        if (report.code == MCG_OK && !coincident.empty()) { aliasCoincidentCutCaps(**out, coincident, positions); }
        return report;
    };

    const auto report = combine(false);
    if (report.code != MCG_OK && report.input != MCG_INPUT_SUPPORT && seam) {
        // Align periodic seams before trimming, so the common termination plane stays fixed.
        const auto recovered = combine(true);
        if (recovered.code == MCG_OK) { return recovered; }
    }
    return report;
}
}

MCGStatus mcg_cut_grid(const MCGShape *target, const MCGShape *const *tools,
                       size_t count, MCGCutGrid grid, MCGShape **out) {
    return sweepGrid<false>(target, tools, count, grid, out);
}

MCGStatus mcg_cut_grid_omitting(const MCGShape *target, const MCGShape *const *tools, size_t count,
                                MCGCutGrid grid, const uint32_t *omissions, size_t omissionCount, MCGShape **out) {
    return sweepGrid<false>(target, tools, count, grid, out, omissions, omissionCount);
}

MCGStatus mcg_join_grid(const MCGShape *target, const MCGShape *const *tools,
                        size_t count, MCGCutGrid grid, MCGShape **out) {
    return sweepGrid<true>(target, tools, count, grid, out);
}

MCGStatus mcg_cut_circle(const MCGShape *target, const MCGShape *const *tools,
                         size_t count, MCGCutCircle circle, MCGShape **out) {
    return sweepCircle<false>(target, tools, count, circle, out);
}

MCGStatus mcg_cut_circle_omitting(const MCGShape *target, const MCGShape *const *tools, size_t count,
                                  MCGCutCircle circle, const uint32_t *omissions, size_t omissionCount, MCGShape **out) {
    return sweepCircle<false>(target, tools, count, circle, out, omissions, omissionCount);
}

MCGStatus mcg_join_circle(const MCGShape *target, const MCGShape *const *tools,
                          size_t count, MCGCutCircle circle, MCGShape **out) {
    return sweepCircle<true>(target, tools, count, circle, out);
}

MCGStatus mcg_extrude_grid_to_plane(const MCGShape *target, const MCGCurve *curves, size_t count, MCGFrame frame,
                                    MCGPlane end, double direction, MCGSweepMode mode, MCGCutGrid grid, MCGShape **out) {
    if (!out) { return status(MCG_INVALID_INPUT, "A shape output is required."); }
    *out = nullptr;
    return gridPositions(grid, [&](uint32_t positions, auto place) {
        const auto label = [&](uint32_t position) {
            return "Column " + std::to_string(position % grid.columns + 1) + ", Row " + std::to_string(position / grid.columns + 1);
        };
        return sweepPatternToPlane(target, {curves, count, frame, end, direction, mode}, positions, place, label, out);
    });
}

MCGStatus mcg_extrude_circle_to_plane(const MCGShape *target, const MCGCurve *curves, size_t count, MCGFrame frame,
                                      MCGPlane end, double direction, MCGSweepMode mode, MCGCutCircle circle, MCGShape **out) {
    if (!out) { return status(MCG_INVALID_INPUT, "A shape output is required."); }
    *out = nullptr;
    return circularPositions(circle, [&](uint32_t positions, auto place) {
        const auto label = [](uint32_t position) { return "Instance " + std::to_string(position + 1); };
        return sweepPatternToPlane(target, {curves, count, frame, end, direction, mode}, positions, place, label, out, &circle);
    });
}

MCGStatus mcg_cut_hole_to_plane(const MCGShape *target, MCGFrame frame, MCGHoleTool hole, MCGPlane end,
                                const char *seed, MCGShape **out) {
    return cutHoleToPlane(target, frame, hole, end, seed, 1, [](uint32_t) { return ProfilePlacement{}; },
                          [](uint32_t) { return std::string{}; }, out);
}

MCGStatus mcg_cut_hole_grid_to_plane(const MCGShape *target, MCGFrame frame, MCGHoleTool hole, MCGPlane end,
                                     const char *seed, MCGCutGrid grid, const uint32_t *omissions,
                                     size_t omissionCount, MCGShape **out) {
    if (!out) { return status(MCG_INVALID_INPUT, "A shape output is required."); }
    *out = nullptr;
    return gridPositions(grid, [&](uint32_t positions, auto place) {
        const auto label = [&](uint32_t position) {
            return "Column " + std::to_string(position % grid.columns + 1) + ", Row " + std::to_string(position / grid.columns + 1);
        };
        return cutHoleToPlane(target, frame, hole, end, seed, positions, place, label, out, nullptr, false,
                              omissions, omissionCount);
    });
}

MCGStatus mcg_cut_hole_circle_to_plane(const MCGShape *target, MCGFrame frame, MCGHoleTool hole, MCGPlane end,
                                       const char *seed, MCGCutCircle circle, int32_t coincident,
                                       const uint32_t *omissions, size_t omissionCount, MCGShape **out) {
    if (!out) { return status(MCG_INVALID_INPUT, "A shape output is required."); }
    *out = nullptr;
    return circularPositions(circle, [&](uint32_t positions, auto place) {
        const auto label = [](uint32_t position) { return "Instance " + std::to_string(position + 1); };
        return cutHoleToPlane(target, frame, hole, end, seed, positions, place, label, out, &circle,
                              coincident != 0, omissions, omissionCount);
    });
}

MCGStatus mcg_cut_hole_layout(const MCGShape *target, const MCGShape *tool,
                             const MCGHolePlacement *placements, size_t count, MCGShape **out) {
    if (!out) { return status(MCG_INVALID_INPUT, "A shape output is required."); }
    *out = nullptr;
    if (!tool || !tool->holeAxisFrame) { return status(MCG_INVALID_INPUT, "Build a hole cutter for the sketch centers."); }
    return holeLayoutPositions(placements, count, *tool->holeAxisFrame, [&](uint32_t positions, auto place) {
        return cutPattern<true>(target, &tool, 1, positions, place, out);
    });
}

MCGStatus mcg_cut_hole_layout_to_plane(const MCGShape *target, MCGFrame frame, MCGHoleTool hole, MCGPlane end,
                                      const char *seed, const MCGHolePlacement *placements, size_t count, MCGShape **out) {
    if (!out) { return status(MCG_INVALID_INPUT, "A shape output is required."); }
    *out = nullptr;
    return holeLayoutPositions(placements, count, frame, [&](uint32_t positions, auto place) {
        const auto label = [](uint32_t position) { return "Center " + std::to_string(position + 1); };
        return cutHoleToPlane<true>(target, frame, hole, end, seed, positions, place, label, out);
    });
}

MCGStatus mcg_cut_coincident_hole(const MCGShape *target, const MCGShape *tool,
                                 uint32_t positions, MCGShape **out) {
    if (!out) { return status(MCG_INVALID_INPUT, "A shape output is required."); }
    *out = nullptr;
    if (positions < 2 || positions > maximumPatternPositions) {
        return status(MCG_INVALID_INPUT, "Enter between 2 and 100 circular pattern positions.");
    }
    MCGShape *cut = nullptr;
    const auto check = mcg_cut(target, &tool, 1, &cut);
    if (check.code != MCG_OK) { return check; }
    std::unique_ptr<MCGShape> result(cut);
    return guarded([&] {
        // Old concentric patterns split the periodic walls at each rotated seam.
        // Their unsplit planar floors and seats carried the combined tool-face
        // ancestry. Keep that exact legacy name when this face has a unique result.
        for (const auto &face : tool->tags) {
            if (face.shape.ShapeType() != TopAbs_FACE
                || BRepAdaptor_Surface(TopoDS::Face(face.shape)).GetType() != GeomAbs_Plane) { continue; }
            const Strings source{face.key};
            for (const auto *role : {"retained", "modified"}) {
                const auto key = subshapeKey("history", role, source);
                if (!resolve(result.get(), TopAbs_FACE, key.c_str())) { continue; }
                const auto existing = std::find_if(result->tags.begin(), result->tags.end(), [&](const ShapeTag &item) {
                    return item.shape.ShapeType() == TopAbs_FACE && item.key == key;
                });
                if (existing == result->tags.end()) { continue; }
                Strings legacySources = source;
                for (uint32_t position = 1; position < positions; ++position) {
                    legacySources.insert(subshapeKey("pattern", "position", {face.key, circularPositionKey(position)}));
                }
                if (result->stableTags.empty()) { result->stableTags = result->tags; }
                existing->key = subshapeKey("history", "modified", legacySources);
            }
        }
        result->cutPatternDiagnostics.assign(positions, MCG_CUT_POSITION_COINCIDENT);
        result->cutPatternDiagnostics.front() = MCG_CUT_POSITION_UNCLASSIFIED;
        *out = result.release();
        return status();
    });
}

MCGCutPatternDiagnostics mcg_cut_pattern_diagnostics(const MCGShape *shape) {
    return shape ? MCGCutPatternDiagnostics{shape->cutPatternDiagnostics.data(), shape->cutPatternDiagnostics.size()}
                 : MCGCutPatternDiagnostics{};
}

MCGStatus mcg_join(const MCGShape *target, const MCGShape *const *tools, size_t count, MCGShape **out) {
    return booleanResult<BRepAlgoAPI_Fuse>(target, tools, count, out);
}

MCGStatus mcg_join_body_copies(const MCGShape *source, const MCGBodyCopy *copies, size_t count, MCGShape **out) {
    if (!out) { return status(MCG_INVALID_INPUT, "A shape output is required."); }
    *out = nullptr;
    if (!source) { return status(MCG_MISSING_INPUT, "Select a source body to pattern.", MCG_INPUT_TARGET); }
    if (!copies || count == 0 || count >= maximumPatternPositions) {
        return status(MCG_INVALID_INPUT, "A joined body pattern requires 2 to 100 positions including the source.");
    }
    return guarded([&] {
        Strings keys;
        std::vector<MCGShape> placed;
        placed.reserve(count);
        for (size_t index = 0; index < count; ++index) {
            const auto &copy = copies[index];
            if (!copy.shape) { return status(MCG_MISSING_INPUT, "A pattern copy is missing."); }
            if (!copy.key || !*copy.key || !keys.emplace(copy.key).second) {
                return status(MCG_INVALID_INPUT, "Each pattern copy requires a distinct position identifier.");
            }
            placed.push_back(placePatternProfile(*copy.shape, {}, "joined-pattern/" + std::string(copy.key)));
        }
        std::vector<const MCGShape *> tools;
        tools.reserve(count);
        for (const auto &copy : placed) { tools.push_back(&copy); }
        return booleanResult<BRepAlgoAPI_Fuse, BooleanPolicy::bodyPatternJoin>(source, tools.data(), tools.size(), out);
    });
}

namespace {
MCGStatus validateFinishCavities(const TopoDS_Shape &solid) {
    ShapeMap shells;
    TopExp::MapShapes(solid, TopAbs_SHELL, shells);
    if (shells.Extent() < 2) { return status(); }

    // Fillet and chamfer can reuse the old cavity topology even when the new
    // exterior crosses it. Check on a private copy because OCCT marks topology.
    const auto copy = TopoDS::Solid(BRepBuilderAPI_Copy(solid, false, false).Shape());
    shells.Clear();
    TopExp::MapShapes(copy, TopAbs_SHELL, shells);
    const auto exterior = BRepClass3d::OuterShell(copy);
    if (exterior.IsNull()) {
        return status(MCG_INVALID_SHAPE, "The finished solid has no valid exterior shell.", MCG_INPUT_AMOUNT);
    }
    BRepClass3d_SolidClassifier contains(BRepBuilderAPI_MakeSolid(exterior).Solid());
    std::vector<Bnd_Box> bounds(static_cast<size_t>(shells.Extent()) + 1);
    for (int index = 1; index <= shells.Extent(); ++index) {
        BRepBndLib::Add(shells(index), bounds[index], false);
        for (int prior = 1; prior < index; ++prior) {
            if (bounds[index].IsOut(bounds[prior])) { continue; }
            BRepAlgoAPI_Section section;
            NCollection_List<TopoDS_Shape> arguments, tools;
            arguments.Append(shells(index));
            tools.Append(shells(prior));
            section.SetArguments(arguments);
            section.SetTools(tools);
            section.SetNonDestructive(true);
            section.SetRunParallel(false);
            section.Build();
            if (!section.IsDone() || section.HasErrors()) {
                return status(MCG_KERNEL_ERROR, "OCCT could not verify the finished cavity boundaries.", MCG_INPUT_AMOUNT);
            }
            if (TopExp_Explorer(section.Shape(), TopAbs_VERTEX).More()) {
                return status(MCG_INVALID_SHAPE, "This radius or distance makes a cavity touch or cross another boundary.",
                              MCG_INPUT_AMOUNT);
            }
        }
        if (shells(index).IsSame(exterior)) { continue; }
        const TopExp_Explorer vertex(shells(index), TopAbs_VERTEX);
        if (vertex.More()) {
            // A connected boundary with no intersections is wholly in or out.
            contains.Perform(BRep_Tool::Pnt(TopoDS::Vertex(vertex.Current())), Precision::Confusion());
            if (contains.State() != TopAbs_IN) {
                return status(MCG_INVALID_SHAPE, "This radius or distance leaves a cavity outside the finished solid.",
                              MCG_INPUT_AMOUNT);
            }
        }
    }
    return status();
}

std::unique_ptr<MCGBytes> contourEdgeKeys(const MCGShape *target, const ShapeMap &missing) {
    ShapeMap targetEdges;
    TopExp::MapShapes(target->solid, TopAbs_EDGE, targetEdges);
    auto result = std::make_unique<MCGBytes>();
    for (int i = 1; i <= missing.Extent(); ++i) {
        const auto &edge = missing(i);
        const int ordinal = targetEdges.FindIndex(edge);
        if (ordinal == 0) { return nullptr; }
        const char *key = mcg_subshape_key(target, MCG_EDGE, static_cast<uint32_t>(ordinal));
        const auto *resolved = resolve(target, TopAbs_EDGE, key);
        if (!resolved || !resolved->IsSame(edge)) { return nullptr; }
        result->data.append(key);
        result->data.push_back('\0');
    }
    return result;
}

using FinishNeighbors = NCollection_IndexedDataMap<TopoDS_Shape, NCollection_List<TopoDS_Shape>, TopTools_ShapeMapHasher>;

const NCollection_List<TopoDS_Shape> *finishNeighbors(const FinishNeighbors &incident, const TopoDS_Edge &edge) {
    const auto *faces = incident.Seek(edge);
    return faces && faces->Size() == 2 && !BRep_Tool::Degenerated(edge) ? faces : nullptr;
}

bool bordersFinishFace(const FinishNeighbors &incident, const TopoDS_Edge &edge, const TopoDS_Shape &face) {
    const auto *faces = finishNeighbors(incident, edge);
    return faces && (faces->First().IsSame(face) || faces->Last().IsSame(face));
}

struct ReferencedChamfer {
    enum class Method { twoDistances, distanceAngle };

    const char *faceKey;
    Method method;
    double otherValue;
};

template <typename Algorithm>
MCGStatus buildEdgeFinish(const MCGShape *target, Algorithm &finish, const char *failure, MCGShape **out) {
    finish.Build();
    if (!finish.IsDone()) { return status(MCG_INVALID_SHAPE, failure, MCG_INPUT_AMOUNT); }
    MCGProperties measured{};
    const auto check = oneValidSolid(finish.Shape(), measured);
    if (check.code != MCG_OK) { return check; }
    auto result = std::make_unique<MCGShape>();
    result->solid = soleSolid(finish.Shape());
    const auto cavities = validateFinishCavities(result->solid);
    if (cavities.code != MCG_OK) { return cavities; }
    result->bodyKey = target->bodyKey;
    mapHistory(*result, finish, {target});
    if constexpr (std::is_same_v<Algorithm, BRepFilletAPI_MakeFillet>) {
        ShapeMap faces;
        TopExp::MapShapes(result->solid, TopAbs_FACE, faces);
        std::set<uint32_t> blends;
        for (int surface = 1; surface <= finish.NbSurfaces(); ++surface) {
            for (const auto &face : finish.NewFaces(surface)) {
                const int ordinal = faces.FindIndex(face);
                if (ordinal > 0 && BRepAdaptor_Surface(TopoDS::Face(face)).GetType() != GeomAbs_Plane) {
                    blends.insert(static_cast<uint32_t>(ordinal));
                }
            }
        }
        result->filletFaceKeys.assign(blends.begin(), blends.end());
    } else if constexpr (std::is_same_v<Algorithm, BRepFilletAPI_MakeChamfer>) {
        ShapeMap faces;
        TopExp::MapShapes(result->solid, TopAbs_FACE, faces);
        std::set<uint32_t> bevels;
        for (int contour = 1; contour <= finish.NbContours(); ++contour) {
            for (int member = 1; member <= finish.NbEdges(contour); ++member) {
                for (const auto &generated : finish.Generated(finish.Edge(contour, member))) {
                    const auto ordinal = faces.FindIndex(generated);
                    if (ordinal > 0) { bevels.insert(static_cast<uint32_t>(ordinal)); }
                }
            }
        }
        result->chamferFaceKeys.assign(bevels.begin(), bevels.end());
    }
    *out = result.release();
    return status();
}

template <typename Algorithm>
MCGStatus finishEdges(const MCGShape *target, const char *const *edges, size_t count, double radius,
                      bool explicitTangentEdges, MCGShape **out, MCGBytes **missingKeys,
                      std::optional<ReferencedChamfer> chamfer = std::nullopt) {
    if (missingKeys) { *missingKeys = nullptr; }
    if (!out) { return status(MCG_INVALID_INPUT, "A shape output is required."); }
    *out = nullptr;
    if (!target) { return status(MCG_MISSING_INPUT, "Select a target body.", MCG_INPUT_TARGET); }
    if (!edges || !count) { return status(MCG_MISSING_INPUT, "Select one or more edges.", MCG_INPUT_EDGES); }
    if (!std::isfinite(radius) || radius < 0.001 || radius > 100000) {
        return status(MCG_INVALID_INPUT, "Enter a radius or distance between 0.001 and 100,000 mm.", MCG_INPUT_AMOUNT);
    }
    if (chamfer) {
        const auto value = chamfer->otherValue;
        if (chamfer->method == ReferencedChamfer::Method::twoDistances) {
            if (!std::isfinite(value) || value < 0.001 || value > 100000) {
                return status(MCG_INVALID_INPUT, "Enter the other distance between 0.001 and 100,000 mm.", MCG_INPUT_AMOUNT);
            }
        } else if (!std::isfinite(value) || value < 0.000001 || value > fullCircle / 2 - 0.000001) {
            return status(MCG_INVALID_INPUT, "Enter an angle greater than 0° and less than 180°.", MCG_INPUT_CHAMFER_ANGLE);
        }
    }
    return guarded([&] {
        TopoDS_Face reference;
        FinishNeighbors incident;
        if (chamfer) {
            const auto *face = chamfer->faceKey && *chamfer->faceKey ? resolve(target, TopAbs_FACE, chamfer->faceKey) : nullptr;
            if (!face) {
                return status(MCG_REFERENCE_ERROR, "Choose a persistent reference face on the chamfer body.", MCG_INPUT_SUPPORT);
            }
            gp_Pln plane;
            reference = TopoDS::Face(*face);
            if (!supportPlane(reference, plane)) {
                return status(MCG_REFERENCE_ERROR, "The chamfer reference face must be planar.", MCG_INPUT_SUPPORT);
            }
            TopExp::MapShapesAndUniqueAncestors(target->solid, TopAbs_EDGE, TopAbs_FACE, incident);
        }
        Algorithm fillet(target->solid);
        ShapeMap selection;
        std::vector<int> contours;
        contours.reserve(count);
        for (size_t i = 0; i < count; ++i) {
            const auto *edge = resolve(target, TopAbs_EDGE, edges[i]);
            if (!edge) {
                return status(MCG_REFERENCE_ERROR, "A selected edge is missing or ambiguous.", MCG_INPUT_EDGES, i + 1);
            }
            const auto &selected = TopoDS::Edge(*edge);
            if constexpr (std::is_same_v<Algorithm, BRepFilletAPI_MakeChamfer>) {
                if (chamfer) {
                    if (!bordersFinishFace(incident, selected, reference)) {
                        return status(MCG_REFERENCE_ERROR, "The reference face must border every selected edge.",
                                      MCG_INPUT_SUPPORT);
                    }
                    if (chamfer->method == ReferencedChamfer::Method::distanceAngle) {
                        fillet.AddDA(radius, chamfer->otherValue, selected, reference);
                    } else {
                        fillet.Add(radius, chamfer->otherValue, selected, reference);
                    }
                } else {
                    fillet.Add(radius, selected);
                }
            } else {
                fillet.Add(radius, selected);
            }
            const int contour = fillet.Contour(selected);
            if (contour == 0) {
                return status(MCG_UNSUPPORTED_TOPOLOGY, "The marked edge cannot be rounded or beveled.", MCG_INPUT_EDGES, i + 1);
            }
            if (explicitTangentEdges) {
                selection.Add(selected);
                contours.push_back(contour);
            }
        }
        // OCCT adds neighboring tangent edges to its contours. Only build contours
        // whose members were all explicitly selected for this feature.
        std::set<int> checkedContours;
        ShapeMap missing;
        size_t firstIncomplete = 0;
        for (size_t i = 0; i < contours.size(); ++i) {
            const int contour = contours[i];
            if (!checkedContours.insert(contour).second) { continue; }
            for (int member = 1; member <= fillet.NbEdges(contour); ++member) {
                const auto &edge = fillet.Edge(contour, member);
                if (chamfer && !bordersFinishFace(incident, edge, reference)) {
                    return status(MCG_REFERENCE_ERROR, "The reference face must border the entire tangent contour.",
                                  MCG_INPUT_SUPPORT);
                }
                if (!selection.Contains(edge)) {
                    if (!firstIncomplete) { firstIncomplete = i + 1; }
                    missing.Add(edge);
                }
            }
        }
        if (firstIncomplete) {
            if (missingKeys) { *missingKeys = contourEdgeKeys(target, missing).release(); }
            return status(MCG_UNSUPPORTED_TOPOLOGY, "Select all tangent edges in this contour.", MCG_INPUT_EDGES,
                          firstIncomplete);
        }
        const auto message = chamfer && chamfer->method == ReferencedChamfer::Method::distanceAngle
            ? "The selected edges cannot use this distance and angle."
            : "The selected edges cannot use this radius or distance.";
        return buildEdgeFinish(target, fillet, message, out);
    });
}

struct VariableFilletContour {
    int index = 0;
    std::array<TopoDS_Vertex, 2> endpoints;
    std::vector<double> spanEnds;
};

MCGStatus prepareVariableFillet(const MCGShape *target, const char *edgeKey, BRepFilletAPI_MakeFillet &fillet,
                                VariableFilletContour &contour) {
    const auto *shape = resolve(target, TopAbs_EDGE, edgeKey);
    if (!shape) {
        return status(MCG_REFERENCE_ERROR, "The fillet edge is missing or ambiguous.", MCG_INPUT_EDGES, 1);
    }
    const auto &edge = TopoDS::Edge(*shape);
    if (!BRep_Tool::IsGeometric(edge) || BRep_Tool::Degenerated(edge)) {
        return status(MCG_UNSUPPORTED_TOPOLOGY, "Choose a regular edge for a variable radius.", MCG_INPUT_EDGES, 1);
    }
    fillet.Add(edge);
    contour.index = fillet.Contour(edge);
    if (!contour.index || fillet.NbEdges(contour.index) < 1) {
        return status(MCG_UNSUPPORTED_TOPOLOGY, "This edge does not bound two faces that can be rounded.",
                      MCG_INPUT_EDGES, 1);
    }
    contour.endpoints = {fillet.FirstVertex(contour.index), fillet.LastVertex(contour.index)};
    if (contour.endpoints[0].IsNull() || contour.endpoints[1].IsNull()) {
        return status(MCG_REFERENCE_ERROR, "The tangent chain needs two identifiable ends.", MCG_INPUT_SUPPORT);
    }
    if (contour.endpoints[0].IsSame(contour.endpoints[1])) {
        return status(MCG_UNSUPPORTED_TOPOLOGY, "Variable Radius needs an open tangent chain with two distinct ends.",
                      MCG_INPUT_EDGES, 1);
    }

    const auto spanCount = fillet.NbEdges(contour.index);
    const double length = fillet.Length(contour.index);
    if (!std::isfinite(length) || length <= Precision::Confusion()) {
        return status(MCG_UNSUPPORTED_TOPOLOGY, "The selected tangent chain has no usable length.", MCG_INPUT_EDGES, 1);
    }
    double previous = 0.0;
    contour.spanEnds.reserve(static_cast<size_t>(spanCount));
    for (int i = 1; i <= spanCount; ++i) {
        const auto &span = fillet.Edge(contour.index, i);
        const auto end = TopExp::LastVertex(span, true);
        const double abscissa = end.IsNull() ? -1.0 : fillet.Abscissa(contour.index, end);
        const bool finalSpan = i == spanCount;
        if (!std::isfinite(abscissa) || abscissa - previous <= Precision::Confusion()
            || (finalSpan ? std::abs(abscissa - length) > Precision::Confusion() : abscissa >= length)) {
            return status(MCG_UNSUPPORTED_TOPOLOGY, "Choose a tangent chain with distinct, nondegenerate spans.",
                          MCG_INPUT_EDGES, 1);
        }
        if (!BRep_Tool::IsGeometric(span) || BRep_Tool::Degenerated(span)) {
            return status(MCG_UNSUPPORTED_TOPOLOGY, "Choose a tangent chain with regular edges.", MCG_INPUT_EDGES, 1);
        }
        const auto type = BRepAdaptor_Curve(span).GetType();
        if (type != GeomAbs_Line && type != GeomAbs_Circle) {
            return status(MCG_UNSUPPORTED_TOPOLOGY, "Variable Radius supports tangent chains of straight and circular edges.",
                          MCG_INPUT_EDGES, 1);
        }
        contour.spanEnds.push_back(finalSpan ? 1.0 : abscissa / length);
        previous = abscissa;
    }
    return status();
}
}

MCGStatus mcg_fillet(const MCGShape *target, const char *const *edges, size_t count, double radius,
                     int32_t explicitTangentEdges, MCGShape **out, MCGBytes **missingKeys) {
    return finishEdges<BRepFilletAPI_MakeFillet>(target, edges, count, radius, explicitTangentEdges != 0, out, missingKeys);
}

MCGStatus mcg_variable_fillet_endpoints(const MCGShape *target, const char *edge,
                                       MCGFilletEndpoint *start, MCGFilletEndpoint *end) {
    return mcg_variable_fillet_contour(target, edge, start, end, nullptr);
}

MCGStatus mcg_variable_fillet_contour(const MCGShape *target, const char *edge,
                                     MCGFilletEndpoint *start, MCGFilletEndpoint *end, size_t *edgeCount) {
    if (edgeCount) { *edgeCount = 0; }
    if (!start || !end || start == end) { return status(MCG_INVALID_INPUT, "Two endpoint outputs are required."); }
    *start = {};
    *end = {};
    if (!target) { return status(MCG_MISSING_INPUT, "Select a target body.", MCG_INPUT_TARGET); }
    return guarded([&] {
        BRepFilletAPI_MakeFillet fillet(target->solid);
        VariableFilletContour contour;
        const auto selection = prepareVariableFillet(target, edge, fillet, contour);
        if (selection.code != MCG_OK) { return selection; }

        ShapeMap vertices;
        TopExp::MapShapes(target->solid, TopAbs_VERTEX, vertices);
        std::array<MCGFilletEndpoint, 2> resolved;
        for (size_t i = 0; i < contour.endpoints.size(); ++i) {
            const auto &endpoint = contour.endpoints[i];
            const auto ordinal = static_cast<uint32_t>(vertices.FindIndex(endpoint));
            const auto *key = ordinal ? mcg_subshape_key(target, MCG_VERTEX, ordinal) : nullptr;
            const auto *vertex = resolve(target, TopAbs_VERTEX, key);
            if (!vertex || !vertex->IsSame(endpoint)) {
                return status(MCG_REFERENCE_ERROR, "Choose a tangent chain with two persistent ends.", MCG_INPUT_SUPPORT);
            }
            resolved[i] = {key, point(BRep_Tool::Pnt(endpoint))};
        }
        *start = resolved[0];
        *end = resolved[1];
        if (edgeCount) { *edgeCount = contour.spanEnds.size(); }
        return status();
    });
}

MCGStatus mcg_variable_fillet(const MCGShape *target, const char *edge, const char *startVertex, const char *endVertex,
                             double startRadius, double endRadius, MCGShape **out) {
    if (!out) { return status(MCG_INVALID_INPUT, "A shape output is required."); }
    *out = nullptr;
    if (!target) { return status(MCG_MISSING_INPUT, "Select a target body.", MCG_INPUT_TARGET); }
    if (!(startRadius >= 0.001 && startRadius <= 100000)) {
        return status(MCG_INVALID_INPUT, "Enter a start radius between 0.001 and 100,000 mm.", MCG_INPUT_AMOUNT);
    }
    if (!(endRadius >= 0.001 && endRadius <= 100000)) {
        return status(MCG_INVALID_INPUT, "Enter an end radius between 0.001 and 100,000 mm.", MCG_INPUT_FILLET_END_RADIUS);
    }
    return guarded([&] {
        BRepFilletAPI_MakeFillet fillet(target->solid);
        VariableFilletContour contour;
        const auto selection = prepareVariableFillet(target, edge, fillet, contour);
        if (selection.code != MCG_OK) { return selection; }

        const auto *start = resolve(target, TopAbs_VERTEX, startVertex);
        const auto *end = resolve(target, TopAbs_VERTEX, endVertex);
        const bool forward = start && end && contour.endpoints[0].IsSame(*start) && contour.endpoints[1].IsSame(*end);
        const bool backward = start && end && contour.endpoints[0].IsSame(*end) && contour.endpoints[1].IsSame(*start);
        if (!forward && !backward) {
            return status(MCG_REFERENCE_ERROR, "The saved endpoints no longer bound this tangent chain. Choose its current ends.",
                          MCG_INPUT_SUPPORT);
        }
        const auto first = forward ? startRadius : endRadius;
        const auto last = forward ? endRadius : startRadius;
        double spanStart = 0.0;
        for (size_t span = 0; span < contour.spanEnds.size(); ++span) {
            const int index = static_cast<int>(span) + 1;
            if (first == last) {
                fillet.SetRadius(first, contour.index, index);
                continue;
            }

            // OCCT applies each edge's samples in spine order and maps them into a single
            // curvilinear law. Take the radii from the same arc-length taper on every span.
            // Linear samples limit the effect of OCCT's zero-slope endpoint interpolation.
            const double spanEnd = contour.spanEnds[span];
            const double spanFraction = spanEnd - spanStart;
            const int intervals = std::max(2, static_cast<int>(std::ceil(64 * spanFraction)));
            NCollection_Array1<gp_Pnt2d> radii(1, intervals + 1);
            for (int sample = 0; sample <= intervals; ++sample) {
                const double local = static_cast<double>(sample) / intervals;
                const double t = (1.0 - local) * spanStart + local * spanEnd;
                radii.SetValue(sample + 1, gp_Pnt2d(local, (1.0 - t) * first + t * last));
            }
            fillet.SetRadius(radii, contour.index, index);
            spanStart = spanEnd;
        }
        return buildEdgeFinish(target, fillet, "The tangent chain cannot use these fillet radii.", out);
    });
}

MCGStatus mcg_chamfer(const MCGShape *target, const char *const *edges, size_t count, double distance,
                      int32_t explicitTangentEdges, MCGShape **out, MCGBytes **missingKeys) {
    return finishEdges<BRepFilletAPI_MakeChamfer>(target, edges, count, distance, explicitTangentEdges != 0, out, missingKeys);
}

MCGStatus mcg_chamfer_reference_faces(const MCGShape *target, const char *const *edges, size_t edgeCount,
                                      uint32_t *ordinals, size_t capacity, size_t *count) {
    if (!count || (!ordinals && capacity)) {
        return status(MCG_INVALID_INPUT, "A face count and a valid ordinal buffer are required.");
    }
    *count = 0;
    if (!target) { return status(MCG_MISSING_INPUT, "Select a target body.", MCG_INPUT_TARGET); }
    if (!edges || !edgeCount) { return status(MCG_MISSING_INPUT, "Select one or more edges.", MCG_INPUT_EDGES); }
    return guarded([&] {
        FinishNeighbors incident;
        TopExp::MapShapesAndUniqueAncestors(target->solid, TopAbs_EDGE, TopAbs_FACE, incident);
        ShapeMap common;
        for (size_t i = 0; i < edgeCount; ++i) {
            const auto *edge = resolve(target, TopAbs_EDGE, edges[i]);
            if (!edge) {
                return status(MCG_REFERENCE_ERROR, "A selected edge is missing or ambiguous.", MCG_INPUT_EDGES, i + 1);
            }
            const auto &selected = TopoDS::Edge(*edge);
            ShapeMap next;
            if (const auto *faces = finishNeighbors(incident, selected)) {
                for (const auto &face : *faces) {
                    if (i == 0 || common.Contains(face)) { next.Add(face); }
                }
            }
            common = std::move(next);
        }
        ShapeMap faces;
        TopExp::MapShapes(target->solid, TopAbs_FACE, faces);
        std::vector<uint32_t> matches;
        for (int index = 1; index <= faces.Extent(); ++index) {
            const auto &face = faces(index);
            gp_Pln plane;
            if (!common.Contains(face) || !supportPlane(TopoDS::Face(face), plane)) { continue; }
            const auto ordinal = static_cast<uint32_t>(index);
            const char *key = mcg_subshape_key(target, MCG_FACE, ordinal);
            const auto *resolved = key ? resolve(target, TopAbs_FACE, key) : nullptr;
            if (resolved && resolved->IsSame(face)) { matches.push_back(ordinal); }
        }
        *count = matches.size();
        if (ordinals) {
            if (capacity < matches.size()) {
                return status(MCG_INVALID_INPUT, "The face ordinal buffer is too small.");
            }
            std::copy(matches.begin(), matches.end(), ordinals);
        }
        return status();
    });
}

MCGStatus mcg_chamfer_two_distances(const MCGShape *target, const char *const *edges, size_t count,
                                    const char *referenceFace, double distance, double otherDistance,
                                    MCGShape **out, MCGBytes **missingKeys) {
    return finishEdges<BRepFilletAPI_MakeChamfer>(target, edges, count, distance, true, out, missingKeys,
                                                ReferencedChamfer{referenceFace, ReferencedChamfer::Method::twoDistances,
                                                                  otherDistance});
}

MCGStatus mcg_chamfer_distance_angle(const MCGShape *target, const char *const *edges, size_t count,
                                    const char *referenceFace, double distance, double angle,
                                    MCGShape **out, MCGBytes **missingKeys) {
    return finishEdges<BRepFilletAPI_MakeChamfer>(target, edges, count, distance, true, out, missingKeys,
                                                ReferencedChamfer{referenceFace, ReferencedChamfer::Method::distanceAngle,
                                                                  angle});
}

namespace {
gp_Trsf worldAxisRotation(size_t axis, double angle) {
    const auto quarterTurn = fullCircle / 4;
    const auto turns = std::round(angle / quarterTurn);
    const auto integerLimit = std::ldexp(1.0, std::numeric_limits<double>::digits - 1);
    gp_Trsf rotation;
    if (std::abs(turns) >= integerLimit || angle != turns * quarterTurn) {
        std::array<double, 3> direction{};
        direction[axis] = 1;
        rotation.SetRotation(gp_Ax1(gp_Pnt(), gp_Dir(direction[0], direction[1], direction[2])), angle);
        return rotation;
    }

    // A trigonometric residue can move an envelope-bound vertex past the
    // limit. Model exact quarter turns with a signed permutation matrix.
    const auto reduced = std::remainder(turns, 4.0);
    if (reduced == 0) { return rotation; }
    const bool halfTurn = std::abs(reduced) == 2;
    const auto cosine = halfTurn ? -1.0 : 0.0;
    const auto sine = halfTurn ? 0.0 : std::copysign(1.0, reduced);
    const auto first = (axis + 1) % 3, second = (axis + 2) % 3;
    std::array<std::array<double, 3>, 3> matrix{};
    matrix[axis][axis] = 1;
    matrix[first][first] = matrix[second][second] = cosine;
    matrix[first][second] = -sine;
    matrix[second][first] = sine;
    rotation.SetValues(matrix[0][0], matrix[0][1], matrix[0][2], 0,
                       matrix[1][0], matrix[1][1], matrix[1][2], 0,
                       matrix[2][0], matrix[2][1], matrix[2][2], 0);
    rotation.SetForm(gp_Rotation);
    return rotation;
}

void aliasRigidSubshapes(MCGShape &output, const MCGShape &input, const BRepBuilderAPI_Transform &operation) {
    const auto originals = maps(input.solid), transformed = maps(output.solid);
    for (size_t slot = 0; slot < selectable.size(); ++slot) {
        const auto &source = originals[slot], &destination = transformed[slot];
        if (source.Extent() != destination.Extent()) { continue; }

        // Require a bijection from OCCT's exact history for this subshape type.
        // The ordinals only index the resulting map and never identify a match.
        std::vector<int> counterpart(source.Extent() + 1);
        std::vector<bool> assigned(destination.Extent() + 1);
        bool bijective = true;
        for (int index = 1; index <= source.Extent(); ++index) {
            const auto mapped = destination.FindIndex(operation.ModifiedShape(source(index)));
            if (!mapped || assigned[mapped]) { bijective = false; break; }
            counterpart[index] = mapped;
            assigned[mapped] = true;
        }
        if (!bijective) { continue; }

        const auto owners = [&](const MCGShape &body, const ShapeMap &shapes) {
            std::map<std::string, int> result;
            const auto record = [&](const ShapeTag &tag) {
                if (tag.shape.ShapeType() != selectable[slot]) { return; }
                const auto ordinal = shapes.FindIndex(tag.shape);
                const auto [entry, inserted] = result.try_emplace(tag.key, ordinal);
                if (!inserted && entry->second != ordinal) { entry->second = 0; }
            };
            for (const auto *tags : {&body.tags, &body.stableTags, &body.referenceAliases, &body.rigidReferenceAliases}) {
                for (const auto &tag : *tags) { record(tag); }
            }
            if (selectable[slot] == TopAbs_FACE) {
                for (const auto &lineage : body.faceLineage) {
                    if (lineage.published) { record(lineage.tag); }
                }
            }
            return result;
        };

        const auto used = owners(output, destination);
        for (const auto &[key, original] : owners(input, source)) {
            // A reserved output key already resolves through its usual lookup
            // stream, or is ambiguous there. An alias must not change either.
            if (!original || used.count(key)) { continue; }
            const auto mapped = counterpart[original];
            output.rigidReferenceAliases.push_back({destination(mapped), key, static_cast<uint32_t>(mapped)});
        }
    }
}

MCGStatus publishTransformedSolid(const MCGShape &target, const gp_Trsf &transform,
                                 const char *failure, MCGShape **out) {
    BRepBuilderAPI_Transform operation(target.solid, transform, true);
    if (!operation.IsDone()) { return status(MCG_KERNEL_ERROR, failure); }
    MCGProperties measured{};
    const auto check = oneValidSolid(operation.Shape(), measured);
    if (check.code != MCG_OK) { return check; }
    auto result = std::make_unique<MCGShape>();
    result->solid = soleSolid(operation.Shape());
    result->bodyKey = target.bodyKey;
    mapHistory(*result, operation, {&target});
    if (!transform.IsNegative()) { aliasRigidSubshapes(*result, target, operation); }
    if (!target.filletFaceKeys.empty() || !target.chamferFaceKeys.empty()) {
        ShapeMap originalFaces, transformedFaces;
        TopExp::MapShapes(target.solid, TopAbs_FACE, originalFaces);
        TopExp::MapShapes(result->solid, TopAbs_FACE, transformedFaces);
        const auto mapFaces = [&](const std::vector<uint32_t> &source, std::vector<uint32_t> &destination) {
            for (const auto face : source) {
                const auto mapped = transformedFaces.FindIndex(operation.ModifiedShape(originalFaces(static_cast<int>(face))));
                if (mapped) { destination.push_back(static_cast<uint32_t>(mapped)); }
            }
        };
        mapFaces(target.filletFaceKeys, result->filletFaceKeys);
        mapFaces(target.chamferFaceKeys, result->chamferFaceKeys);
    }
    *out = result.release();
    return status();
}
}

MCGStatus mcg_transform(const MCGShape *target, MCGPoint rotation, MCGPoint translation, MCGShape **out) {
    if (!out) { return status(MCG_INVALID_INPUT, "A shape output is required."); }
    *out = nullptr;
    const std::array<double, 6> values{rotation.x, rotation.y, rotation.z, translation.x, translation.y, translation.z};
    if (!target) { return status(MCG_MISSING_INPUT, "Select a body to move.", MCG_INPUT_TARGET); }
    if (!std::all_of(values.begin(), values.end(), [](double value) { return std::isfinite(value); })) {
        return status(MCG_INVALID_INPUT, "Enter finite rotation and translation values.");
    }
    return guarded([&] {
        const auto x = worldAxisRotation(0, rotation.x);
        const auto y = worldAxisRotation(1, rotation.y);
        const auto z = worldAxisRotation(2, rotation.z);
        auto transform = z * y * x;
        transform.SetTranslationPart(gp_Vec(translation.x, translation.y, translation.z));
        return publishTransformedSolid(*target, transform, "OCCT could not move the body.", out);
    });
}

MCGStatus mcg_transform_quaternion(const MCGShape *target, MCGQuaternion rotation, MCGPoint translation, MCGShape **out) {
    if (!out) { return status(MCG_INVALID_INPUT, "A shape output is required."); }
    *out = nullptr;
    if (!target) { return status(MCG_MISSING_INPUT, "Select a body to move.", MCG_INPUT_TARGET); }
    const std::array<double, 7> values{rotation.x, rotation.y, rotation.z, rotation.w,
                                       translation.x, translation.y, translation.z};
    const double scale = std::max({std::abs(rotation.x), std::abs(rotation.y), std::abs(rotation.z), std::abs(rotation.w)});
    if (scale == 0 || !std::all_of(values.begin(), values.end(), [](double value) { return std::isfinite(value); })) {
        return status(MCG_INVALID_INPUT, "The face placement requires a finite translation and a nonzero rotation quaternion.");
    }
    return guarded([&] {
        gp_Quaternion unit(rotation.x / scale, rotation.y / scale, rotation.z / scale, rotation.w / scale);
        unit.Normalize();
        gp_Trsf transform;
        transform.SetRotation(unit);
        transform.SetTranslationPart(gp_Vec(translation.x, translation.y, translation.z));
        return publishTransformedSolid(*target, transform, "OCCT could not align the body.", out);
    });
}

MCGStatus mcg_rotate_about(const MCGShape *target, MCGPoint origin, MCGPoint normal, double angle, MCGShape **out) {
    if (!out) { return status(MCG_INVALID_INPUT, "A shape output is required."); }
    *out = nullptr;
    if (!target) { return status(MCG_MISSING_INPUT, "Select a body to rotate.", MCG_INPUT_TARGET); }
    const std::array<double, 6> values{origin.x, origin.y, origin.z, normal.x, normal.y, normal.z};
    const double scale = std::max({std::abs(normal.x), std::abs(normal.y), std::abs(normal.z)});
    if (scale == 0 || !std::all_of(values.begin(), values.end(), [](double value) { return std::isfinite(value); })) {
        return status(MCG_INVALID_INPUT, "Select a finite rotation axis with a nonzero direction.", MCG_INPUT_SUPPORT);
    }
    if (!std::isfinite(angle)) { return status(MCG_INVALID_INPUT, "Enter a finite rotation angle.", MCG_INPUT_AMOUNT); }
    return guarded([&] {
        const gp_Pnt pivot(origin.x, origin.y, origin.z);
        const std::array<double, 3> components{normal.x, normal.y, normal.z};
        const double sweep = std::remainder(angle, fullCircle);
        gp_Trsf transform;
        if (std::count(components.begin(), components.end(), 0.0) == 2) {
            // Preserve exact cardinal quarter turns even when the pivot is displaced.
            const auto axis = std::find_if(components.begin(), components.end(), [](double value) { return value != 0; });
            transform = worldAxisRotation(static_cast<size_t>(axis - components.begin()), *axis < 0 ? -sweep : sweep);
            transform.SetTranslationPart(gp_Vec(pivot.Transformed(transform), pivot));
        } else {
            const gp_Dir direction(normal.x / scale, normal.y / scale, normal.z / scale);
            transform.SetRotation(gp_Ax1(pivot, direction), sweep);
        }
        const auto &offset = transform.TranslationPart();
        if (!std::isfinite(offset.X()) || !std::isfinite(offset.Y()) || !std::isfinite(offset.Z())) {
            return status(MCG_INVALID_SHAPE, "The rotated shape exceeds the modeling envelope.");
        }
        return publishTransformedSolid(*target, transform, "OCCT could not rotate the body.", out);
    });
}

MCGStatus mcg_reflect(const MCGShape *target, MCGPoint origin, MCGPoint normal, MCGShape **out) {
    if (!out) { return status(MCG_INVALID_INPUT, "A shape output is required."); }
    *out = nullptr;
    if (!target) { return status(MCG_MISSING_INPUT, "Select a body to mirror.", MCG_INPUT_TARGET); }
    const std::array<double, 6> values{origin.x, origin.y, origin.z, normal.x, normal.y, normal.z};
    const double scale = std::max({std::abs(normal.x), std::abs(normal.y), std::abs(normal.z)});
    if (scale == 0 || !std::all_of(values.begin(), values.end(), [](double value) { return std::isfinite(value); })) {
        return status(MCG_INVALID_INPUT, "Select a finite mirror plane with a nonzero normal.", MCG_INPUT_SUPPORT);
    }
    return guarded([&] {
        const gp_Pnt point(origin.x, origin.y, origin.z);
        const gp_Dir direction(normal.x / scale, normal.y / scale, normal.z / scale);
        gp_Trsf transform;
        transform.SetMirror(gp_Ax2(point, direction));
        const auto &translation = transform.TranslationPart();
        if (!std::isfinite(translation.X()) || !std::isfinite(translation.Y()) || !std::isfinite(translation.Z())) {
            return status(MCG_INVALID_SHAPE, "The reflected shape exceeds the modeling envelope.");
        }
        return publishTransformedSolid(*target, transform, "OCCT could not mirror the body.", out);
    });
}

MCGStatus mcg_reflect_join(const MCGShape *target, MCGPoint origin, MCGPoint normal, const char *seed, MCGShape **out) {
    if (!out) { return status(MCG_INVALID_INPUT, "A shape output is required."); }
    *out = nullptr;
    if (!seed || !*seed) { return status(MCG_INVALID_INPUT, "A valid mirror feature identifier is required."); }
    return guarded([&] {
        MCGShape *reflected = nullptr;
        const auto check = mcg_reflect(target, origin, normal, &reflected);
        const std::unique_ptr<MCGShape> copy(reflected);
        if (check.code != MCG_OK) { return check; }
        // Qualify the copy before both halves contribute to Boolean history.
        // The original and reflected topology must have independent ancestry.
        const auto mirrored = placePatternProfile(*copy, {}, "mirror/" + std::string(seed));
        const auto *tool = &mirrored;
        return booleanResult<BRepAlgoAPI_Fuse, BooleanPolicy::mirrorJoin>(target, &tool, 1, out);
    });
}

namespace {
Bnd_Box inPlaneCoordinates(const TopoDS_Shape &shape, const TopLoc_Location &worldToPlane) {
    Bnd_Box result;
    BRepBndLib::AddOptimal(shape.Moved(worldToPlane), result, false, false);
    return result;
}

void tagSplitCap(MCGShape &result, const ShapeMap &faces, const TopoDS_Shape &cap, const std::string &key) {
    const auto index = faces.FindIndex(cap);
    const ShapeTag name{faces(index), key, static_cast<uint32_t>(index)};
    const auto publish = [&](std::vector<ShapeTag> &tags) {
        const auto current = std::find_if(tags.begin(), tags.end(), [&](const ShapeTag &tag) {
            return tag.shape.IsSame(cap);
        });
        if (current == tags.end()) { tags.push_back(name); }
        else { *current = name; }
    };
    publish(result.tags);
    if (!result.stableTags.empty()) { publish(result.stableTags); }
}

MCGStatus splitSolid(const MCGShape &target, const gp_Pnt &origin, const gp_Dir &normal, const char *seed,
                     MCGShape **negative, MCGShape **positive) {
    const auto miss = status(MCG_NO_MATERIAL_EFFECT, "The plane must cut through the interior of the body.",
                             MCG_INPUT_AMOUNT);
    const auto disconnected = status(MCG_MULTIPLE_RESULTS, "The plane creates more than one solid on a side. "
                                     "Move the plane to leave one connected solid on each side.", MCG_INPUT_AMOUNT);
    const auto invalid = status(MCG_INVALID_SHAPE, "OCCT did not produce a valid solid on each side of the plane.",
                                MCG_INPUT_AMOUNT);

    MCGProperties before{};
    const auto sourceCheck = oneValidSolid(target.solid, before);
    if (sourceCheck.code != MCG_OK) { return sourceCheck; }
    const gp_Pnt minimum(before.minimum.x, before.minimum.y, before.minimum.z);
    const gp_Pnt maximum(before.maximum.x, before.maximum.y, before.maximum.z);
    const gp_Vec diagonal(minimum, maximum);
    const gp_Pnt center = minimum.Translated(diagonal * 0.5);
    const double height = gp_Vec(origin, center).Dot(gp_Vec(normal));
    if (!std::isfinite(height) || std::abs(height) > diagonal.Magnitude() * 0.5 + tolerance) { return miss; }

    // Work around the projected body center. A datum picked far along the same
    // plane must still produce a finite tool face that fully covers the body.
    const gp_Pln plane(center.Translated(gp_Vec(normal) * -height), normal);
    gp_Trsf transform;
    transform.SetTransformation(plane.Position());
    const TopLoc_Location worldToPlane(transform);
    const auto extent = inPlaneCoordinates(target.solid, worldToPlane);
    if (extent.IsVoid() || extent.IsOpen()) { return invalid; }

    const auto lower = extent.CornerMin(), upper = extent.CornerMax();
    if (lower.Z() >= -tolerance || upper.Z() <= tolerance) { return miss; }
    BRepBuilderAPI_MakeFace tool(plane, lower.X() - 1, upper.X() + 1, lower.Y() - 1, upper.Y() + 1);
    if (!tool.IsDone()) { return status(MCG_KERNEL_ERROR, "OCCT could not build the split plane.", MCG_INPUT_SUPPORT); }

    BRepAlgoAPI_Splitter operation;
    NCollection_List<TopoDS_Shape> arguments, tools;
    arguments.Append(target.solid);
    tools.Append(tool.Face());
    operation.SetArguments(arguments);
    operation.SetTools(tools);
    operation.SetNonDestructive(true);
    operation.SetToFillHistory(true);
    operation.Build();
    if (!operation.IsDone() || operation.HasErrors()) {
        return status(MCG_KERNEL_ERROR, "OCCT could not split the body.", MCG_INPUT_AMOUNT);
    }

    ShapeMap solids;
    TopExp::MapShapes(operation.Shape(), TopAbs_SOLID, solids);
    if (solids.IsEmpty()) { return invalid; }
    if (solids.Extent() == 1) { return miss; }
    if (solids.Extent() > 2) { return disconnected; }

    std::array<std::unique_ptr<MCGShape>, 2> halves;
    double volume = 0;
    for (int i = 1; i <= solids.Extent(); ++i) {
        const auto &solid = solids(i);
        const auto bounds = inPlaneCoordinates(solid, worldToPlane);
        if (bounds.IsVoid() || bounds.IsOpen()) { return invalid; }
        const double lo = bounds.CornerMin().Z(), hi = bounds.CornerMax().Z();
        const bool below = lo < -tolerance && hi <= tolerance;
        const bool above = hi > tolerance && lo >= -tolerance;
        if (!below && !above) { return invalid; }
        auto &half = halves[above ? 1 : 0];
        if (half) { return disconnected; }

        MCGProperties after{};
        const auto check = oneValidSolid(solid, after);
        if (check.code != MCG_OK) { return check; }
        volume += after.volume;
        half = std::make_unique<MCGShape>();
        half->solid = solid;
        half->bodyKey = target.bodyKey;
        mapHistory(*half, operation, {&target});
    }
    if (std::abs(volume - before.volume) > std::max(1e-6, before.volume * 1e-8)) { return invalid; }

    // The two result solids have identical interface faces with opposite
    // orientation. This separates newly cut faces from coplanar stock faces.
    ShapeMap negativeFaces, positiveFaces, caps;
    TopExp::MapShapes(halves[0]->solid, TopAbs_FACE, negativeFaces);
    TopExp::MapShapes(halves[1]->solid, TopAbs_FACE, positiveFaces);
    for (int i = 1; i <= negativeFaces.Extent(); ++i) {
        if (positiveFaces.Contains(negativeFaces(i))) { caps.Add(negativeFaces(i)); }
    }
    if (caps.IsEmpty()) { return invalid; }
    if (caps.Extent() == 1) {
        const Strings feature{seed};
        tagSplitCap(*halves[0], negativeFaces, caps(1), subshapeKey("history", "split-negative-cap", feature));
        tagSplitCap(*halves[1], positiveFaces, caps(1), subshapeKey("history", "split-positive-cap", feature));
    }

    *negative = halves[0].release();
    *positive = halves[1].release();
    return status();
}
}

MCGStatus mcg_split_body(const MCGShape *target, MCGPoint origin, MCGPoint normal, const char *seed,
                         MCGShape **negative, MCGShape **positive) {
    if (negative) { *negative = nullptr; }
    if (positive) { *positive = nullptr; }
    if (!negative || !positive || negative == positive) {
        return status(MCG_INVALID_INPUT, "Two distinct shape outputs are required.");
    }
    if (!seed || !*seed || seed[std::strspn(seed, "abcdefghijklmnopqrstuvwxyz0123456789-")]) {
        return status(MCG_INVALID_INPUT, "A valid split feature identifier is required.");
    }
    if (!target) { return status(MCG_MISSING_INPUT, "Select a body to split.", MCG_INPUT_TARGET); }
    const std::array<double, 6> values{origin.x, origin.y, origin.z, normal.x, normal.y, normal.z};
    const double scale = std::max({std::abs(normal.x), std::abs(normal.y), std::abs(normal.z)});
    if (scale == 0 || !std::all_of(values.begin(), values.end(), [](double value) { return std::isfinite(value); })) {
        return status(MCG_INVALID_INPUT, "Select a finite split plane with a nonzero normal.", MCG_INPUT_SUPPORT);
    }
    return guarded([&] {
        return splitSolid(*target, gp_Pnt(origin.x, origin.y, origin.z),
                          gp_Dir(normal.x / scale, normal.y / scale, normal.z / scale), seed, negative, positive);
    });
}

MCGStatus mcg_clearance(const MCGShape *first, const MCGShape *second, MCGClearance *out, MCGShape **overlap) {
    if (out) { *out = {}; }
    if (overlap) { *overlap = nullptr; }
    if (!out || !overlap) { return status(MCG_INVALID_INPUT, "Clearance and overlap outputs are required."); }
    if (!first || !second) { return status(MCG_MISSING_INPUT, "Select two solid bodies to measure clearance."); }
    return guarded([&] {
        MCGProperties a{}, b{};
        auto check = oneValidSolid(first->solid, a);
        if (check.code != MCG_OK) { return check; }
        check = oneValidSolid(second->solid, b);
        if (check.code != MCG_OK) { return check; }

        // Work in a shared local frame. Copy topology so the measurement
        // cannot change the operands' flags, cached meshes, or references.
        const auto midpoint = [](double aMin, double aMax, double bMin, double bMax) {
            return std::round((std::min(aMin, bMin) + std::max(aMax, bMax)) / 2);
        };
        const gp_Vec center(midpoint(a.minimum.x, a.maximum.x, b.minimum.x, b.maximum.x),
                           midpoint(a.minimum.y, a.maximum.y, b.minimum.y, b.maximum.y),
                           midpoint(a.minimum.z, a.maximum.z, b.minimum.z, b.maximum.z));
        gp_Trsf shift;
        shift.SetTranslation(-center);
        const TopLoc_Location local(shift);
        const auto left = BRepBuilderAPI_Copy(first->solid.Moved(local), false, false).Shape();
        const auto right = BRepBuilderAPI_Copy(second->solid.Moved(local), false, false).Shape();

        const bool mayOverlap = a.minimum.x <= b.maximum.x && b.minimum.x <= a.maximum.x
            && a.minimum.y <= b.maximum.y && b.minimum.y <= a.maximum.y
            && a.minimum.z <= b.maximum.z && b.minimum.z <= a.maximum.z;
        if (mayOverlap) {
            NCollection_List<TopoDS_Shape> arguments, tools;
            arguments.Append(left);
            tools.Append(right);
            BRepAlgoAPI_Common common;
            common.SetArguments(arguments);
            common.SetTools(tools);
            common.SetNonDestructive(true);
            common.SetRunParallel(false);
            common.Build();
            if (!common.IsDone() || common.HasErrors()) {
                return status(MCG_KERNEL_ERROR, "OCCT could not compute the shared volume.");
            }
            ShapeMap solids;
            TopExp::MapShapes(common.Shape(), TopAbs_SOLID, solids);
            if (!solids.IsEmpty()) {
                // Keep only the solid components. A point, edge, or face shared
                // elsewhere describes contact rather than interference volume.
                TopoDS_Shape region = solids(1);
                if (solids.Extent() > 1) {
                    BRep_Builder builder;
                    TopoDS_Compound compound;
                    builder.MakeCompound(compound);
                    for (const auto &solid : solids) { builder.Add(compound, solid); }
                    region = compound;
                }
                MCGProperties shared{};
                check = properties(region, shared, 200000);
                if (check.code != MCG_OK) { return check; }
                auto result = std::make_unique<MCGShape>();
                result->solid = region.Moved(local.Inverted());
                out->overlapVolume = shared.volume;
                *overlap = result.release();
                return status();
            }
        }

        const BRepExtrema_DistShapeShape closest(left, right, Precision::Confusion());
        if (!closest.IsDone() || closest.InnerSolution() || closest.NbSolution() < 1) {
            return status(MCG_KERNEL_ERROR, "OCCT could not compute the shortest clearance between the bodies.");
        }
        int best = 1;
        double distance = std::numeric_limits<double>::infinity();
        for (int index = 1; index <= closest.NbSolution(); ++index) {
            const double candidate = closest.PointOnShape1(index).Distance(closest.PointOnShape2(index));
            if (candidate < distance) {
                best = index;
                distance = candidate;
            }
        }
        if (!std::isfinite(distance)) {
            return status(MCG_KERNEL_ERROR, "OCCT returned a nonfinite clearance.");
        }
        const auto aPoint = point(closest.PointOnShape1(best).Translated(center));
        const auto bPoint = point(closest.PointOnShape2(best).Translated(center));
        const std::array<double, 6> witnesses{aPoint.x, aPoint.y, aPoint.z, bPoint.x, bPoint.y, bPoint.z};
        if (!std::all_of(witnesses.begin(), witnesses.end(), [](double value) { return std::isfinite(value); })) {
            return status(MCG_KERNEL_ERROR, "OCCT returned a nonfinite clearance point.");
        }
        *out = {distance <= Precision::Confusion() ? 0 : distance, 0, aPoint, bPoint};
        return status();
    });
}

namespace {
std::optional<gp_Circ> analyticEdgeCircle(const TopoDS_Edge &edge) {
    if (!BRep_Tool::IsGeometric(edge) || BRep_Tool::Degenerated(edge)) { return std::nullopt; }
    const BRepAdaptor_Curve curve(edge);
    if (curve.GetType() != GeomAbs_Circle) { return std::nullopt; }
    return curve.Circle();
}

std::optional<double> integrateEdgeMeasurement(math_Function &integrand, double first, double last) {
    constexpr double relativeError = 1e-12;
    const math_KronrodSingleIntegration result(integrand, first, last, 15, relativeError, 64);
    return result.IsDone() && std::isfinite(result.Value()) && result.ErrorReached() <= relativeError
        ? std::optional(result.Value()) : std::nullopt;
}

class EllipticArcIntegrand : public math_Function {
public:
    enum class Component { Length, MajorMoment, MinorMoment };

    EllipticArcIntegrand(const gp_Elips &ellipse, Component component)
        : major(ellipse.MajorRadius()), minor(ellipse.MinorRadius()), component(component) {}

    bool Value(double parameter, double &value) override {
        const double sine = std::sin(parameter), cosine = std::cos(parameter);
        value = std::hypot(major * sine, minor * cosine);
        // Shift the unit moments so relative quadrature error stays meaningful
        // even when the centroid is close to the corresponding axis.
        if (component == Component::MajorMoment) { value *= 2 + cosine; }
        if (component == Component::MinorMoment) { value *= 2 + sine; }
        return std::isfinite(value);
    }

private:
    double major, minor;
    Component component;
};

MCGStatus measureEllipticArc(const TopoDS_Edge &edge, const BRepAdaptor_Curve &curve, double &value, MCGPoint *position) {
    using Component = EllipticArcIntegrand::Component;
    const auto ellipse = curve.Ellipse();
    const double first = curve.FirstParameter(), last = curve.LastParameter();
    const auto integrate = [&](Component component) {
        EllipticArcIntegrand integrand(ellipse, component);
        return integrateEdgeMeasurement(integrand, first, last);
    };
    const auto length = integrate(Component::Length);
    if (!length || *length <= 0) { return status(MCG_INVALID_SHAPE, "The elliptical edge length could not be measured."); }
    if (position) {
        auto centroid = ellipse.Location();
        if (!BRep_Tool::IsClosed(edge) || std::abs(last - first - fullCircle) > Precision::Angular()) {
            const auto x = integrate(Component::MajorMoment), y = integrate(Component::MinorMoment);
            if (!x || !y) { return status(MCG_INVALID_SHAPE, "The elliptical edge centroid could not be measured."); }
            centroid.Translate(gp_Vec(ellipse.XAxis().Direction()) * (ellipse.MajorRadius() * (*x / *length - 2))
                               + gp_Vec(ellipse.YAxis().Direction()) * (ellipse.MinorRadius() * (*y / *length - 2)));
        }
        *position = point(centroid);
    }
    value = *length;
    return status();
}

class CurveArcIntegrand : public math_Function {
public:
    explicit CurveArcIntegrand(const Adaptor3d_Curve &curve) : curve(curve) {}

    CurveArcIntegrand(const Adaptor3d_Curve &curve, int coordinate, double origin, double length)
        : curve(curve), coordinate(coordinate), origin(origin), length(length) {}

    bool Value(double parameter, double &value) override {
        gp_Pnt position;
        gp_Vec tangent;
        curve.D1(parameter, position, tangent);
        value = tangent.Magnitude();
        // Distance from a point on the edge cannot exceed its arc length.
        // Shift and normalize the moment to keep relative integration stable
        // when a local centroid lies close to the reference plane.
        if (coordinate) { value *= 2 + (position.Coord(*coordinate) - origin) / length; }
        return std::isfinite(value);
    }

private:
    const Adaptor3d_Curve &curve;
    std::optional<int> coordinate;
    double origin = 0, length = 1;
};

MCGStatus measureCurveArc(const BRepAdaptor_Curve &curve, double &value, MCGPoint *position) {
    // Integrate before applying the placement so a remote translation cannot
    // cancel significant digits in the first moments.
    const Adaptor3d_Curve &local = curve.Is3DCurve()
        ? static_cast<const Adaptor3d_Curve &>(curve.Curve())
        : static_cast<const Adaptor3d_Curve &>(curve.CurveOnSurface());
    const double first = local.FirstParameter(), last = local.LastParameter();
    NCollection_Array1<double> spanBounds(1, local.NbIntervals(GeomAbs_CN) + 1);
    local.Intervals(spanBounds, GeomAbs_CN);
    const auto integrate = [&](CurveArcIntegrand &integrand) -> std::optional<double> {
        double total = 0;
        for (int index = spanBounds.Lower(); index < spanBounds.Upper(); ++index) {
            // An edge can trim through the first and last spans. Each
            // derivative is evaluated only inside an actual smooth span.
            const auto lower = std::max(spanBounds(index), first), upper = std::min(spanBounds(index + 1), last);
            if (upper <= lower) { continue; }
            const auto result = integrateEdgeMeasurement(integrand, lower, upper);
            if (!result) { return std::nullopt; }
            total += *result;
        }
        return std::isfinite(total) ? std::optional(total) : std::nullopt;
    };
    CurveArcIntegrand speed(local);
    const auto localLength = integrate(speed);
    const double length = localLength.value_or(0) * std::abs(curve.Trsf().ScaleFactor());
    if (!std::isfinite(length) || length <= 0) { return status(MCG_INVALID_SHAPE, "The curved edge length could not be measured."); }
    if (position) {
        const auto origin = local.Value(first + (last - first) * 0.5);
        auto centroid = origin;
        for (int coordinate = 1; coordinate <= 3; ++coordinate) {
            CurveArcIntegrand moment(local, coordinate, origin.Coord(coordinate), *localLength);
            const auto result = integrate(moment);
            if (!result) { return status(MCG_INVALID_SHAPE, "The curved edge centroid could not be measured."); }
            centroid.SetCoord(coordinate, origin.Coord(coordinate) + (*result - 2 * *localLength));
        }
        *position = point(centroid.Transformed(curve.Trsf()));
    }
    value = length;
    return status();
}

}

MCGStatus mcg_measure(const MCGShape *shape, MCGSubshape kind, const char *key, uint32_t meshOrdinal,
                      double *value, MCGPoint *position) {
    return guarded([&] {
        if (!shape || kind < MCG_FACE || kind > MCG_VERTEX) {
            return status(MCG_INVALID_INPUT, "A solid and supported measurement type are required.");
        }
        const auto type = selectable[kind];
        const auto subshape = inspectionSubshape(shape, type, key, meshOrdinal);
        if (subshape.IsNull()) { return status(MCG_REFERENCE_ERROR, "The selection is missing or ambiguous."); }
        if (type == TopAbs_VERTEX) {
            if (!position) { return status(MCG_INVALID_INPUT, "A point output is required."); }
            const auto point = BRep_Tool::Pnt(TopoDS::Vertex(subshape));
            *position = {point.X(), point.Y(), point.Z()};
        } else {
            if (!value) { return status(MCG_INVALID_INPUT, "A value output is required."); }
            if (type == TopAbs_EDGE) {
                const auto edge = TopoDS::Edge(subshape);
                if (BRep_Tool::IsGeometric(edge) && !BRep_Tool::Degenerated(edge)) {
                    const BRepAdaptor_Curve curve(edge);
                    const auto curveType = curve.GetType();
                    if (curveType == GeomAbs_Ellipse) { return measureEllipticArc(edge, curve, *value, position); }
                    if (curveType == GeomAbs_BezierCurve || curveType == GeomAbs_BSplineCurve
                        || curveType == GeomAbs_Parabola || curveType == GeomAbs_Hyperbola) {
                        return measureCurveArc(curve, *value, position);
                    }
                }
            }
            GProp_GProps properties;
            // Fixed-order integration can miss curvature within a spline face.
            if (type == TopAbs_FACE) { BRepGProp::SurfaceProperties(subshape, properties, 1e-12); }
            else { BRepGProp::LinearProperties(subshape, properties); }
            *value = properties.Mass();
            if (!std::isfinite(*value)) { return status(MCG_INVALID_SHAPE, "The measurement is not finite."); }
            if (position) { *position = point(properties.CentreOfMass()); }
        }
        return status();
    });
}

MCGStatus mcg_planar_face_centroid(const MCGShape *shape, const char *key, MCGPlane *out) {
    if (!out) { return status(MCG_INVALID_INPUT, "A plane output is required."); }
    *out = {};
    return guarded([&] {
        TopoDS_Face face;
        gp_Pln plane;
        const auto support = orientedPlanarFace(shape, key, face, plane);
        if (support.code != MCG_OK) { return support; }
        GProp_GProps properties(plane.Location());
        BRepGProp::SurfaceProperties(face, properties, 1e-12);
        const double area = properties.Mass();
        if (!std::isfinite(area) || area <= 0) {
            return status(MCG_REFERENCE_ERROR, "The selected face has no usable centroid.", MCG_INPUT_SUPPORT);
        }
        const auto normal = plane.Axis().Direction();
        const gp_Vec perpendicular(normal);
        const auto center = properties.CentreOfMass();
        const auto anchor = center.Translated(-gp_Vec(plane.Location(), center).Dot(perpendicular) * perpendicular);
        if (!std::isfinite(anchor.X()) || !std::isfinite(anchor.Y()) || !std::isfinite(anchor.Z())) {
            return status(MCG_REFERENCE_ERROR, "The selected face has no usable centroid.", MCG_INPUT_SUPPORT);
        }
        *out = {point(anchor), {normal.X(), normal.Y(), normal.Z()}};
        return status();
    });
}

MCGStatus mcg_face_distance(const MCGShape *first, const char *firstKey, uint32_t firstOrdinal,
                            const MCGShape *second, const char *secondKey, uint32_t secondOrdinal,
                            MCGFaceDistance *out) {
    if (!out) { return status(MCG_INVALID_INPUT, "A face distance output is required."); }
    *out = {};
    return guarded([&] {
        const auto a = inspectionSubshape(first, TopAbs_FACE, firstKey, firstOrdinal);
        const auto b = inspectionSubshape(second, TopAbs_FACE, secondKey, secondOrdinal);
        if (a.IsNull() || b.IsNull()) {
            return status(MCG_REFERENCE_ERROR, "A selected face is missing or ambiguous.");
        }
        if (first == second && a.IsSame(b)) {
            return status(MCG_INVALID_INPUT, "Select two different faces.");
        }

        Bnd_Box aBounds, bBounds;
        BRepBndLib::AddOptimal(a, aBounds, false, true);
        BRepBndLib::AddOptimal(b, bBounds, false, true);
        if (aBounds.IsVoid() || aBounds.IsOpen() || bBounds.IsVoid() || bBounds.IsOpen()) {
            return status(MCG_INVALID_SHAPE, "The selected faces need finite bounds.");
        }
        auto combined = aBounds;
        combined.Add(bBounds);
        const gp_Pnt minimum = combined.CornerMin(), maximum = combined.CornerMax();
        const gp_Vec origin(std::round(minimum.X() + (maximum.X() - minimum.X()) / 2),
                            std::round(minimum.Y() + (maximum.Y() - minimum.Y()) / 2),
                            std::round(minimum.Z() + (maximum.Z() - minimum.Z()) / 2));
        gp_Trsf shift;
        shift.SetTranslation(-origin);
        const TopLoc_Location local(shift);
        const auto left = BRepBuilderAPI_Copy(a.Moved(local), false, false).Shape();
        const auto right = BRepBuilderAPI_Copy(b.Moved(local), false, false).Shape();
        const BRepExtrema_DistShapeShape extrema(left, right, Precision::Confusion());
        double distance = std::numeric_limits<double>::infinity();
        gp_Pnt firstPoint, secondPoint;
        if (extrema.IsDone() && !extrema.InnerSolution()) {
            for (int index = 1; index <= extrema.NbSolution(); ++index) {
                const auto &start = extrema.PointOnShape1(index), &end = extrema.PointOnShape2(index);
                const double candidate = start.Distance(end);
                if (candidate < distance) {
                    distance = candidate;
                    firstPoint = start;
                    secondPoint = end;
                }
            }
        }
        if (distance > Precision::Confusion() && !aBounds.IsOut(bBounds)) {
            // A crossing can run entirely in the interiors of both trims. Check
            // their intersection when boundary or stationary extrema didn't find it.
            BRepAlgoAPI_Section section;
            NCollection_List<TopoDS_Shape> arguments, tools;
            arguments.Append(left);
            tools.Append(right);
            section.SetArguments(arguments);
            section.SetTools(tools);
            section.SetNonDestructive(true);
            section.SetRunParallel(false);
            section.Build();
            if (!section.IsDone() || section.HasErrors()) {
                return status(MCG_KERNEL_ERROR, "OCCT could not verify whether the faces intersect.");
            }
            const TopExp_Explorer vertex(section.Shape(), TopAbs_VERTEX);
            if (vertex.More()) {
                distance = 0;
                firstPoint = secondPoint = BRep_Tool::Pnt(TopoDS::Vertex(vertex.Current()));
            }
        }
        if (!std::isfinite(distance)) {
            return status(MCG_KERNEL_ERROR, "OCCT could not measure the shortest distance between the faces.");
        }
        const auto firstWorld = point(firstPoint.Translated(origin));
        const auto secondWorld = point(secondPoint.Translated(origin));
        const std::array<double, 6> witnesses{firstWorld.x, firstWorld.y, firstWorld.z,
                                              secondWorld.x, secondWorld.y, secondWorld.z};
        if (!std::all_of(witnesses.begin(), witnesses.end(), [](double value) { return std::isfinite(value); })) {
            return status(MCG_KERNEL_ERROR, "OCCT returned a nonfinite face distance point.");
        }
        *out = {distance <= Precision::Confusion() ? 0 : distance, firstWorld, secondWorld};
        return status();
    });
}

MCGStatus mcg_wall_thickness(const MCGShape *shape, const char *key, uint32_t meshOrdinal,
                             MCGPoint pickedPoint, MCGFaceDistance *out) {
    if (!out) { return status(MCG_INVALID_INPUT, "A wall thickness output is required."); }
    *out = {};
    const std::array<double, 3> coordinates{pickedPoint.x, pickedPoint.y, pickedPoint.z};
    if (!std::all_of(coordinates.begin(), coordinates.end(), [](double value) {
            return std::isfinite(value) && std::abs(value) <= 100000 + tolerance;
        })) {
        return status(MCG_INVALID_INPUT, "Pick a finite point on a visible face.", MCG_INPUT_SUPPORT);
    }
    return guarded([&] {
        const auto match = inspectionSubshape(shape, TopAbs_FACE, key, meshOrdinal);
        if (match.IsNull()) {
            return status(MCG_REFERENCE_ERROR, "The selected face is missing or ambiguous.", MCG_INPUT_SUPPORT);
        }

        ShapeMap faces;
        TopExp::MapShapes(shape->solid, TopAbs_FACE, faces);
        const auto ordinal = faces.FindIndex(match);
        if (!ordinal) {
            return status(MCG_REFERENCE_ERROR, "The selected face does not belong to the solid.", MCG_INPUT_SUPPORT);
        }

        // A persistent reference identifies a face, but the solid supplies its orientation.
        // Work around the picked point to keep a far placement out of the ray calculation.
        const gp_Vec origin(pickedPoint.x, pickedPoint.y, pickedPoint.z);
        gp_Trsf shift;
        shift.SetTranslation(-origin);
        const TopLoc_Location local(shift);
        const auto solid = shape->solid.Moved(local);
        const auto face = TopoDS::Face(faces(ordinal).Moved(local));
        const auto orientation = face.Orientation();
        if (orientation != TopAbs_FORWARD && orientation != TopAbs_REVERSED) {
            return status(MCG_UNSUPPORTED_TOPOLOGY, "Choose a face on the solid boundary.", MCG_INPUT_SUPPORT);
        }

        gp_Pnt entry;
        gp_Dir inward;
        gp_Pln plane;
        if (supportPlane(face, plane)) {
            const gp_Vec outward(plane.Axis().Direction());
            entry = gp_Pnt().Translated(gp_Vec(plane.Location(), gp_Pnt()).Dot(outward) * -outward);
            inward = plane.Axis().Direction().Reversed();
        } else {
            const BRepAdaptor_Surface surface(face);
            if (surface.GetType() == GeomAbs_Cylinder) {
                const auto cylinder = surface.Cylinder();
                const auto &axis = cylinder.Axis();
                const gp_Vec along(axis.Direction());
                const auto foot = axis.Location().Translated(gp_Vec(axis.Location(), gp_Pnt()).Dot(along) * along);
                const gp_Vec radial(foot, gp_Pnt());
                if (radial.Magnitude() <= Precision::Confusion()) {
                    return status(MCG_INVALID_INPUT, "Pick a point on the cylindrical wall away from its axis.", MCG_INPUT_SUPPORT);
                }
                const auto unitRadial = radial.Normalized();
                entry = foot.Translated(cylinder.Radius() * unitRadial);
                inward = gp_Dir((cylinder.Direct() == (orientation == TopAbs_FORWARD)) ? -unitRadial : unitRadial);
            } else if (surface.GetType() == GeomAbs_Cone) {
                const auto cone = surface.Cone();
                if (gp_Lin(cone.Axis()).Distance(gp_Pnt()) <= Precision::Confusion()) {
                    return status(MCG_INVALID_INPUT, "Pick a point on the conical wall away from its axis.", MCG_INPUT_SUPPORT);
                }
                const auto picked = BRepBuilderAPI_MakeVertex(gp_Pnt()).Vertex();
                const BRepExtrema_DistShapeShape closest(picked, face, Precision::Confusion());
                if (!closest.IsDone() || closest.NbSolution() == 0) {
                    return status(MCG_KERNEL_ERROR, "OCCT could not project the point to the conical face.", MCG_INPUT_SUPPORT);
                }
                entry = closest.PointOnShape2(1);
                for (int index = 2; index <= closest.NbSolution(); ++index) {
                    if (entry.Distance(closest.PointOnShape2(index)) > Precision::Confusion()) {
                        return status(MCG_INVALID_INPUT, "Pick a point with a unique projection onto the conical wall.", MCG_INPUT_SUPPORT);
                    }
                }
                // The cone normal has an axial component and changes sign on the inner wall.
                double u, v;
                ElSLib::Parameters(cone, entry, u, v);
                gp_Pnt surfacePoint;
                gp_Vec du, dv;
                surface.D1(u, v, surfacePoint, du, dv);
                const auto normal = du.Crossed(dv);
                if (normal.Magnitude() <= Precision::Confusion() || surfacePoint.Distance(entry) > tolerance) {
                    return status(MCG_INVALID_INPUT, "Pick a point on the conical wall away from its apex.", MCG_INPUT_SUPPORT);
                }
                inward = gp_Dir(orientation == TopAbs_FORWARD ? -normal : normal);
            } else {
                return status(MCG_UNSUPPORTED_TOPOLOGY, "Choose a planar, cylindrical, or conical face.", MCG_INPUT_SUPPORT);
            }
        }

        const BRepClass_FaceClassifier onFace(face, entry, tolerance);
        if (onFace.State() != TopAbs_IN) {
            bool periodicSeam = false;
            if (onFace.State() == TopAbs_ON) {
                const auto &boundary = onFace.Edge().Edge();
                periodicSeam = !boundary.IsNull() && BRep_Tool::IsClosed(boundary, face);
            }
            if (!periodicSeam) {
                return status(MCG_INVALID_INPUT, "Pick inside the face, away from a trim edge.", MCG_INPUT_SUPPORT);
            }
        }

        Bnd_Box bounds;
        BRepBndLib::AddOptimal(solid, bounds, false, true);
        if (bounds.IsVoid() || bounds.IsOpen()) {
            return status(MCG_INVALID_SHAPE, "The selected body needs finite bounds.");
        }
        const double limit = std::sqrt(bounds.SquareExtent()) + 8 * tolerance;
        if (!std::isfinite(limit)) {
            return status(MCG_INVALID_SHAPE, "The selected body needs finite bounds.");
        }
        IntCurvesFace_ShapeIntersector intersection;
        intersection.Load(solid, Precision::Confusion());
        intersection.Perform(gp_Lin(entry, inward), 0, limit);
        if (!intersection.IsDone()) {
            return status(MCG_KERNEL_ERROR, "OCCT could not intersect the wall normal with the body.");
        }

        std::vector<double> cuts{0};
        // Perform sorts WParameter in ascending order.
        for (int index = 1; index <= intersection.NbPnt(); ++index) {
            const auto distance = intersection.WParameter(index);
            if (!std::isfinite(distance)) {
                return status(MCG_KERNEL_ERROR, "The wall normal returned a nonfinite intersection.");
            }
            if (distance - cuts.back() > Precision::Confusion()) { cuts.push_back(distance); }
        }
        cuts.push_back(limit);

        // Classify open intervals instead of trusting individual face intersections.
        // A seam may be hit twice, and a tangent contact may leave material on both sides.
        BRepClass3d_SolidClassifier classifier(solid);
        const gp_Vec direction(inward);
        for (size_t index = 1; index < cuts.size(); ++index) {
            const auto before = cuts[index - 1];
            const auto span = cuts[index] - before;
            if (span <= 2 * tolerance) { break; }
            classifier.Perform(entry.Translated((before + span / 2) * direction), tolerance);
            if (classifier.State() == TopAbs_IN) { continue; }
            if (classifier.State() == TopAbs_OUT && index > 1) {
                const auto world = entry.Translated(origin);
                *out = {before, point(world), point(world.Translated(before * direction))};
                return status();
            }
            break;
        }
        return status(MCG_UNSUPPORTED_TOPOLOGY, "The wall normal has no clear material exit. Pick another point.",
                      MCG_INPUT_SUPPORT);
    });
}

MCGStatus mcg_measure_diameter(const MCGShape *shape, MCGSubshape kind, const char *key, uint32_t meshOrdinal,
                               double *value) {
    return guarded([&] {
        if (!shape || !value || (kind != MCG_EDGE && kind != MCG_FACE)) {
            return status(MCG_INVALID_INPUT, "Diameter requires an edge or face and a value output.");
        }
        const auto subshape = inspectionSubshape(shape, selectable[kind], key, meshOrdinal);
        if (subshape.IsNull()) { return status(MCG_REFERENCE_ERROR, "The selection is missing or ambiguous."); }
        double radius = 0;
        if (kind == MCG_EDGE) {
            const auto circle = analyticEdgeCircle(TopoDS::Edge(subshape));
            if (!circle) {
                return status(MCG_INVALID_INPUT, "Select a circular edge to measure its diameter.");
            }
            radius = circle->Radius();
        } else {
            const BRepAdaptor_Surface surface(TopoDS::Face(subshape));
            if (surface.GetType() != GeomAbs_Cylinder) {
                return status(MCG_INVALID_INPUT, "Select a cylindrical face to measure its diameter.");
            }
            radius = surface.Cylinder().Radius();
        }
        const double diameter = 2 * radius;
        if (!std::isfinite(diameter) || diameter <= 0) {
            return status(MCG_INVALID_SHAPE, "The diameter could not be measured.");
        }
        *value = diameter;
        return status();
    });
}

MCGStatus mcg_edge_circle_center(const MCGShape *shape, const char *key, uint32_t meshOrdinal, MCGPoint *out) {
    if (!shape || !out) {
        return status(MCG_INVALID_INPUT, "A solid and a circle center output are required.");
    }
    MCGPlane plane{};
    const auto result = mcg_edge_circle_plane(shape, key, meshOrdinal, &plane);
    *out = plane.origin;
    return result;
}

MCGStatus mcg_edge_circle_plane(const MCGShape *shape, const char *key, uint32_t meshOrdinal, MCGPlane *out) {
    if (!shape || !out) {
        return status(MCG_INVALID_INPUT, "A solid and a circle plane output are required.");
    }
    *out = {};
    return guarded([&] {
        const auto subshape = inspectionSubshape(shape, TopAbs_EDGE, key, meshOrdinal);
        if (subshape.IsNull()) { return status(MCG_REFERENCE_ERROR, "The edge is missing or ambiguous.", MCG_INPUT_EDGES); }
        const auto circle = analyticEdgeCircle(TopoDS::Edge(subshape));
        if (!circle) { return status(MCG_INVALID_INPUT, "Select a circular edge to measure its center.", MCG_INPUT_EDGES); }
        const auto &center = circle->Location();
        const auto &normal = circle->Axis().Direction();
        if (!std::isfinite(center.X()) || !std::isfinite(center.Y()) || !std::isfinite(center.Z())
            || !std::isfinite(normal.X()) || !std::isfinite(normal.Y()) || !std::isfinite(normal.Z())
            || !std::isfinite(circle->Radius()) || circle->Radius() <= 0) {
            return status(MCG_INVALID_SHAPE, "The circle center could not be measured.", MCG_INPUT_EDGES);
        }
        *out = {point(center), {normal.X(), normal.Y(), normal.Z()}};
        return status();
    });
}

MCGStatus mcg_edge_line_direction(const MCGShape *shape, const char *key, uint32_t meshOrdinal, MCGPoint *out) {
    if (!shape || !out) {
        return status(MCG_INVALID_INPUT, "A solid and a direction output are required.");
    }
    return guarded([&] {
        const auto subshape = inspectionSubshape(shape, TopAbs_EDGE, key, meshOrdinal);
        if (subshape.IsNull()) { return status(MCG_REFERENCE_ERROR, "The edge selection is missing or ambiguous."); }
        const auto edge = TopoDS::Edge(subshape);
        if (!BRep_Tool::IsGeometric(edge) || BRep_Tool::Degenerated(edge)) {
            return status(MCG_INVALID_SHAPE, "The selected edge has no measurable direction.");
        }
        const BRepAdaptor_Curve curve(edge);
        if (curve.GetType() != GeomAbs_Line) {
            return status(MCG_UNSUPPORTED_TOPOLOGY, "Select two straight edges to measure their angle.");
        }
        const double span = curve.LastParameter() - curve.FirstParameter();
        if (!std::isfinite(span) || span <= 0) {
            return status(MCG_INVALID_SHAPE, "The selected edge has no measurable direction.");
        }
        // The adaptor applies the edge location to the analytic line.
        const auto direction = curve.Line().Direction();
        *out = {direction.X(), direction.Y(), direction.Z()};
        return status();
    });
}

MCGStatus mcg_edge_line_endpoints(const MCGShape *shape, const char *key, uint32_t meshOrdinal,
                                  MCGPoint *start, MCGPoint *end) {
    if (!shape || !start || !end) {
        return status(MCG_INVALID_INPUT, "A solid and two endpoint outputs are required.");
    }
    return guarded([&] {
        const auto subshape = inspectionSubshape(shape, TopAbs_EDGE, key, meshOrdinal);
        if (subshape.IsNull()) {
            return status(MCG_REFERENCE_ERROR, "The edge is missing or ambiguous.", MCG_INPUT_EDGES);
        }
        const auto endpoints = straightEdgeEndpoints(TopoDS::Edge(subshape));
        if (!endpoints) {
            return status(MCG_UNSUPPORTED_TOPOLOGY, "Choose a straight edge with two distinct endpoints.", MCG_INPUT_EDGES);
        }
        *start = point((*endpoints)[0]);
        *end = point((*endpoints)[1]);
        return status();
    });
}

MCGStatus mcg_edge_projection_geometry(const MCGShape *shape, const char *key, uint32_t meshOrdinal,
                                       MCGProjectedEdge *out) {
    if (!shape || !out) {
        return status(MCG_INVALID_INPUT, "A solid and an edge geometry output are required.");
    }
    *out = {};
    return guarded([&] {
        const auto subshape = inspectionSubshape(shape, TopAbs_EDGE, key, meshOrdinal);
        if (subshape.IsNull()) {
            return status(MCG_REFERENCE_ERROR, "The edge is missing or ambiguous.", MCG_INPUT_EDGES);
        }
        const auto unsupported = [] {
            return status(MCG_UNSUPPORTED_TOPOLOGY,
                          "Choose a straight or circular edge, or a single polynomial spline span.", MCG_INPUT_EDGES);
        };
        const auto edge = TopoDS::Edge(subshape);
        const auto orientation = edge.Orientation();
        if ((orientation != TopAbs_FORWARD && orientation != TopAbs_REVERSED)
            || !BRep_Tool::IsGeometric(edge) || BRep_Tool::Degenerated(edge)) { return unsupported(); }

        const BRepAdaptor_Curve curve(edge);
        if (curve.GetType() == GeomAbs_Line) {
            const auto endpoints = straightEdgeEndpoints(edge);
            if (!endpoints) { return unsupported(); }
            out->kind = MCG_LINE;
            out->start = point((*endpoints)[0]);
            out->end = point((*endpoints)[1]);
            return status();
        }
        if (curve.GetType() != GeomAbs_Circle) {
            const auto poles = splineEdgePoles(curve);
            if (!poles) { return unsupported(); }
            out->kind = MCG_SPLINE;
            out->start = (*poles)[0];
            out->control1 = (*poles)[1];
            out->control2 = (*poles)[2];
            out->end = (*poles)[3];
            return status();
        }

        const double first = curve.FirstParameter(), last = curve.LastParameter(), span = last - first;
        // A trim just short of one revolution is still an arc, even if the
        // edge's vertices happen to coincide within OCCT's linear tolerance.
        const bool closed = last == first + fullCircle && BRep_Tool::IsClosed(edge);
        if (!std::isfinite(span) || span <= 0 || (!closed && span >= fullCircle)) { return unsupported(); }

        const auto circle = curve.Circle();
        const auto &axes = circle.Position();
        const auto &center = circle.Location();
        const auto &normal = axes.Direction();
        const auto radius = circle.Radius();
        if (!std::isfinite(center.X()) || !std::isfinite(center.Y()) || !std::isfinite(center.Z())
            || !std::isfinite(normal.X()) || !std::isfinite(normal.Y()) || !std::isfinite(normal.Z())
            || !std::isfinite(radius) || radius <= 0) { return unsupported(); }
        const auto radial = [&](double u) {
            return gp_Vec(axes.XDirection()) * std::cos(u) + gp_Vec(axes.YDirection()) * std::sin(u);
        };
        const double roundoff = 64 * std::numeric_limits<double>::epsilon()
            * std::max({1.0, radius, std::abs(center.X()), std::abs(center.Y()), std::abs(center.Z())});
        for (const auto u : {first, first + 0.5 * span, last}) {
            const double error = center.Translated(radial(u) * radius).Distance(curve.Value(u));
            if (!std::isfinite(error) || error > roundoff) { return unsupported(); }
        }

        const bool reverse = orientation == TopAbs_REVERSED;
        const auto startDirection = radial(reverse ? last : first);
        out->kind = closed ? MCG_CIRCLE : MCG_ARC;
        out->center = point(center);
        out->normal = {normal.X(), normal.Y(), normal.Z()};
        out->startDirection = {startDirection.X(), startDirection.Y(), startDirection.Z()};
        out->radius = radius;
        out->sweep = (reverse ? -1 : 1) * (closed ? fullCircle : span);
        return status();
    });
}
