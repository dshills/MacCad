#include "GeometryInternal.h"
#include <atomic>

#include <AdvApprox_ApproxAFunction.hxx>
#include <BOPAlgo_Alerts.hxx>
#include <BOPAlgo_CellsBuilder.hxx>
#include <BRepAdaptor_Curve.hxx>
#include <BRepAdaptor_Surface.hxx>
#include <BRepAlgoAPI_Check.hxx>
#include <BRepAlgoAPI_Defeaturing.hxx>
#include <BRepAlgoAPI_Cut.hxx>
#include <BRepAlgoAPI_Fuse.hxx>
#include <BRepAlgoAPI_Common.hxx>
#include <BRepAlgoAPI_Section.hxx>
#include <BRepAlgoAPI_Splitter.hxx>
#include <BRepPrimAPI_MakeBox.hxx>
#include <BRepPrimAPI_MakeTorus.hxx>
#include <BRepPrimAPI_MakeSphere.hxx>
#include <BRepBuilderAPI_Copy.hxx>
#include <BRepBuilderAPI_Transform.hxx>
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
#include <BRepOffsetAPI_MakeOffsetShape.hxx>
#include <BRepOffsetAPI_MakeThickSolid.hxx>
#include <Geom_BSplineCurve.hxx>
#include <BRepOffsetAPI_MakePipeShell.hxx>
#include <BRepOffsetAPI_ThruSections.hxx>
#include <BRepPrimAPI_MakeCylinder.hxx>
#include <BRepPrimAPI_MakePrism.hxx>
#include <BRepPrimAPI_MakeRevol.hxx>
#include <BRepTools.hxx>
#include <BRepTools_WireExplorer.hxx>
#include <BRep_Builder.hxx>
#include <BRep_Tool.hxx>
#include <BndLib_Add2dCurve.hxx>
#include <Bnd_Box2d.hxx>
#include <Draft_Modification.hxx>
#include <ElSLib.hxx>
#include <GC_MakeSegment2d.hxx>
#include <GCPnts_AbscissaPoint.hxx>
#include <Geom2dAPI_InterCurveCurve.hxx>
#include <Geom2d_BezierCurve.hxx>
#include <Geom2d_Circle.hxx>
#include <Geom2d_Line.hxx>
#include <Geom2d_TrimmedCurve.hxx>
#include <GeomAPI.hxx>
#include <GeomConvert.hxx>
#include <GeomFill_Generator.hxx>
#include <Geom_BSplineSurface.hxx>
#include <Geom_BezierCurve.hxx>
#include <Geom_BezierSurface.hxx>
#include <Geom_Circle.hxx>
#include <Geom_ConicalSurface.hxx>
#include <Geom_CylindricalSurface.hxx>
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
#include <gp_Sphere.hxx>
#include <math_Function.hxx>
#include <math_KronrodSingleIntegration.hxx>
#include <CommonCrypto/CommonDigest.h>

#include <algorithm>
#include <array>
#include <complex>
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
#include <unordered_set>
#include <variant>

using namespace maccad;

namespace {
constexpr double tolerance = 0.00001;
using Strings = std::set<std::string>;
const std::array<TopAbs_ShapeEnum, 3> selectable {TopAbs_FACE, TopAbs_EDGE, TopAbs_VERTEX};

int shapeSlot(TopAbs_ShapeEnum type) {
    return type == TopAbs_FACE ? MCG_FACE : (type == TopAbs_EDGE ? MCG_EDGE : (type == TopAbs_VERTEX ? MCG_VERTEX : -1));
}

std::string finishDigest(CC_SHA256_CTX &ctx, std::string_view prefix = {}) {
    unsigned char bytes[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(bytes, &ctx);
    constexpr char hex[] = "0123456789abcdef";
    std::string result;
    result.resize(prefix.size() + CC_SHA256_DIGEST_LENGTH * 2);
    if (!prefix.empty()) { std::memcpy(result.data(), prefix.data(), prefix.size()); }
    char *out = result.data() + prefix.size();
    for (const auto byte : bytes) { *out++ = hex[byte >> 4]; *out++ = hex[byte & 15]; }
    return result;
}

std::string digest(const void *data, size_t count) {
    CC_SHA256_CTX ctx;
    CC_SHA256_Init(&ctx);
    CC_SHA256_Update(&ctx, data, static_cast<CC_LONG>(count));
    return finishDigest(ctx);
}

std::string digest(std::string_view value) { return digest(value.data(), value.size()); }

template <typename Range>
std::string subshapeKeyRange(std::string_view kind, std::string_view role, const Range &sources) {
    CC_SHA256_CTX ctx;
    CC_SHA256_Init(&ctx);
    const auto feed = [&](std::string_view s) { CC_SHA256_Update(&ctx, s.data(), static_cast<CC_LONG>(s.size())); };
    feed("[\""); feed(kind); feed("\",\""); feed(role); feed("\",[");
    bool first = true;
    for (const auto &key : sources) {
        feed(first ? "\"" : ",\""); feed(key); feed("\"");
        first = false;
    }
    feed("]]");
    return finishDigest(ctx, "shape/");
}

std::string subshapeKey(const char *kind, const char *role, const Strings &sources) { return subshapeKeyRange(kind, role, sources); }
std::string subshapeKey(const char *kind, const char *role, std::string_view single) {
    return subshapeKeyRange(kind, role, std::array<std::string_view, 1>{single});
}
std::string subshapeKeyPair(const char *kind, const char *role, std::string_view a, std::string_view b) {
    if (a == b) { return subshapeKey(kind, role, a); }
    return subshapeKeyRange(kind, role, a < b ? std::array{a, b} : std::array{b, a});
}

struct CircularDomain { gp_Pnt2d center; double radius, start, span; };

struct ProfileCurve {
    occ::handle<Geom2d_Curve> curve;
    gp_Pnt2d first, last;
    std::string key;
    std::optional<CircularDomain> circular;
    bool spline;
    bool isFullCircle() const { return circular && circular->span == kTwoPi; }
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
    std::vector<size_t> curveIndices, containers;
    gp_Pnt2d testPoint;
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
    const double precision = scaledRoundoff(128, std::max(span(x), span(y)));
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

bool validSplinePoles(const MCGCurve &input, const std::array<MCGPoint2, 4> &points) {
    return std::all_of(points.begin(), points.end(), localProfilePoint)
        && supportedSketchLine(input.start, input.end);
}

occ::handle<Geom2d_BezierCurve> makeCheckedSpline2d(const MCGCurve &input, const std::array<MCGPoint2, 4> &points) {
    NCollection_Array1<gp_Pnt2d> poles(1, static_cast<int>(points.size()));
    for (size_t index = 0; index < points.size(); ++index) {
        poles.SetValue(static_cast<int>(index + 1), gp_Pnt2d(points[index].x, points[index].y));
    }
    const occ::handle<Geom2d_BezierCurve> spline = new Geom2d_BezierCurve(poles);
    checkSplineRegularity(spline, input);
    return spline;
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
        circular = CircularDomain{center, input.radius, 0, kTwoPi};
        break;
    }
    case MCG_ARC: {
        const auto center = gp_Pnt2d(input.center.x, input.center.y);
        const auto start = gp_Dir2d(std::cos(input.startAngle), std::sin(input.startAngle));
        // Starting the parameter at zero preserves the signed sweep across the circle seam.
        const occ::handle<Geom2d_Circle> circle = new Geom2d_Circle(gp_Ax2d(center, start), input.radius, input.sweep > 0);
        curve = new Geom2d_TrimmedCurve(circle, 0, std::abs(input.sweep), true, false);
        const double ccwStart = std::atan2(start.Y(), start.X()) + std::min(0.0, input.sweep);
        const double normalized = std::fmod(ccwStart, kTwoPi);
        circular = CircularDomain{center, input.radius, normalized < 0 ? normalized + kTwoPi : normalized,
                                  std::abs(input.sweep)};
        break;
    }
    case MCG_SPLINE: {
        const auto points = splinePoles(input);
        if (!validSplinePoles(input, points)) {
            throw ProfileError("Spline endpoints must be at least 0.001 mm apart and all points must be in range.",
                               {profileKey(input)});
        }
        curve = makeCheckedSpline2d(input, points);
        break;
    }
    }
    if (curve.IsNull()) { throw std::invalid_argument("Unsupported sketch curve."); }
    return {curve, curve->Value(curve->FirstParameter()), curve->Value(curve->LastParameter()),
            profileKey(input), circular, input.kind == MCG_SPLINE};
}

std::vector<Loop> connect(const std::vector<ProfileCurve> &curves, const gp_Pln &plane) {
    std::vector<bool> used(curves.size(), false);
    const auto nextCurve = [&](size_t current, const gp_Pnt2d &joint) -> std::optional<std::pair<size_t, bool>> {
        std::optional<std::pair<size_t, bool>> next;
        for (size_t index = 0; index < curves.size(); ++index) {
            if (used[index] || curves[index].isFullCircle()) { continue; }
            const bool start = near(joint, curves[index].first);
            const bool finish = near(joint, curves[index].last);
            if (!start && !finish) { continue; }
            if (next) {
                throw ProfileError("The sketch profile branches at a joint.",
                                   {curves[current].key, curves[next->first].key, curves[index].key});
            }
            next = std::pair(index, finish && !start);
        }
        return next;
    };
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
            if (const auto next = nextCurve(current, end)) {
                current = next->first;
                reverse = next->second;
                continue;
            }
            // The seed can be inside an open chain. Follow its other end to
            // report the curve next to the gap, or a branch on that side.
            size_t openStart = seed;
            auto startJoint = loop.testPoint;
            while (const auto previous = nextCurve(openStart, startJoint)) {
                openStart = previous->first;
                used[openStart] = true;
                startJoint = previous->second ? curves[openStart].first : curves[openStart].last;
            }
            throw ProfileError("Close the open endpoints of the sketch profile.", {curves[openStart].key, item.key});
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
    const double roundoff = scaledRoundoff(64, scale);
    return left.center.Distance(right.center) <= roundoff && std::abs(left.radius - right.radius) <= roundoff;
}

bool circularDomainsOverlap(const CircularDomain &left, const CircularDomain &right) {
    if (left.span == kTwoPi || right.span == kTwoPi) { return true; }
    const double roundoff = scaledRoundoff(64, kTwoPi);
    const double leftEnd = left.start + left.span;
    for (const double offset : {-kTwoPi, 0.0, kTwoPi}) {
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
    const double roundoff = scaledRoundoff(2, scale);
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
            const double progress = std::fmod(std::atan2(offset.Y(), offset.X()) - circle.start + 2 * kTwoPi, kTwoPi);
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
    std::vector<Bnd_Box2d> boxes(curves.size());
    for (size_t i = 0; i < curves.size(); ++i) {
        BndLib_Add2dCurve::Add(curves[i].curve, tolerance, boxes[i]);
    }
    for (size_t a = 0; a < curves.size(); ++a) {
        for (size_t b = a + 1; b < curves.size(); ++b) {
            if (!boxes[a].IsVoid() && !boxes[b].IsVoid() && boxes[a].IsOut(boxes[b])) { continue; }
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

std::vector<Loop> classifiedProfileLoops(const std::vector<ProfileCurve> &analytic, const gp_Pln &plane) {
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
    return loops;
}

TopoDS_Face profileFace(const std::vector<Loop> &loops, size_t index, const gp_Pln &plane) {
    const auto &outer = loops[index];
    BRepBuilderAPI_MakeFace builder(plane, outer.wire, true);
    for (const auto &loop : loops) {
        if (isImmediateHole(loop, outer, index)) { builder.Add(TopoDS::Wire(loop.wire.Reversed())); }
    }
    return builder.Face();
}

std::array<ShapeMap, 3> maps(const TopoDS_Shape &shape) {
    std::array<ShapeMap, 3> result;
    for (size_t index = 0; index < selectable.size(); ++index) {
        TopExp::MapShapes(shape, selectable[index], result[index]);
    }
    return result;
}

struct KeySet {
    std::vector<std::string_view> items;
    bool empty() const { return items.empty(); }
    size_t size() const { return items.size(); }
    auto begin() const { return items.begin(); }
    auto end() const { return items.end(); }
    bool operator==(const KeySet &o) const { return items == o.items; }
    bool operator!=(const KeySet &o) const { return items != o.items; }
    void insert(std::string_view key) {
        const auto pos = std::lower_bound(items.begin(), items.end(), key);
        if (pos == items.end() || *pos != key) { items.insert(pos, key); }
    }
    template <typename It> void insert(It first, It last) { for (; first != last; ++first) { insert(*first); } }
};
std::string subshapeKey(const char *kind, const char *role, const KeySet &sources) { return subshapeKeyRange(kind, role, sources.items); }

struct Contributions { KeySet retained, modified, generated; };
using ContributionsByShape = std::array<std::vector<Contributions>, 3>;

ContributionsByShape emptyContributions(const std::array<ShapeMap, 3> &shapes) {
    ContributionsByShape result;
    for (size_t i = 0; i < result.size(); ++i) { result[i].resize(static_cast<size_t>(shapes[i].Extent() + 1)); }
    return result;
}

// For a prism the three contribution fields stand for start, end, and lateral.
template <typename Keys>
void contribute(ContributionsByShape &all, const std::array<ShapeMap, 3> &shapes,
                const TopoDS_Shape &output, const Keys &keys, KeySet Contributions::*field) {
    if (output.IsNull()) { return; }
    if (const int slot = shapeSlot(output.ShapeType()); slot >= 0) {
        if (const auto index = shapes[slot].FindIndex(output); index > 0) {
            if constexpr (std::is_same_v<Keys, Strings> || std::is_same_v<Keys, KeySet>) {
                (all[slot][index].*field).insert(keys.begin(), keys.end());
            } else {
                (all[slot][index].*field).insert(keys);
            }
        }
    }
}

std::pair<const KeySet &, const char *> provenance(const Contributions &entry, bool prism) {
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

    if (!runBoolean(splitter, prism, tool.Face(), true)) { throw failure; }

    const auto solids = mapShapes(splitter.Shape(), TopAbs_SOLID);
    if (solids.Extent() != 2) { throw failure; }
    const auto first = mapShapes(solids(1), TopAbs_FACE), second = mapShapes(solids(2), TopAbs_FACE);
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
    std::vector<TaggedEdge> edges = outer.edges;
    for (const auto &loop : loops) {
        if (isImmediateHole(loop, outer, index)) {
            edges.insert(edges.end(), loop.edges.begin(), loop.edges.end());
        }
    }
    const auto profile = profileFace(loops, index, plane);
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
        const int slot = shapeSlot(source.ShapeType());
        if (slot < 0) { return; }
        const auto &topology = shapes[slot];
        if (topology.Contains(source)) { visit(source); }
        for (const auto &image : splitter->Modified(source)) {
            if (topology.Contains(image)) { visit(image); }
        }
    };
    const auto startContribution = [&](ContributionsByShape &names, const TopoDS_Shape &source, const auto &keys) {
        sweepImages(source, [&](const auto &image) { contribute(names, shapes, image, keys, &Contributions::retained); });
    };
    const auto sweepContribution = [&](ContributionsByShape &names, const TopoDS_Shape &source, const auto &keys,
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
    CC_SHA256_CTX bodyCtx;
    CC_SHA256_Init(&bodyCtx);
    bool firstBodyKey = true;
    for (const auto &key : outerKeys) {
        if (!firstBodyKey) { CC_SHA256_Update(&bodyCtx, ",", 1); }
        CC_SHA256_Update(&bodyCtx, key.data(), static_cast<CC_LONG>(key.size()));
        firstBodyKey = false;
    }
    output->bodyKey = finishDigest(bodyCtx, "profile/");
    std::vector<TaggedVertex> vertices;
    NCollection_DataMap<TopoDS_Shape, size_t, TopTools_ShapeMapHasher> vertexIndex;
    for (const auto &item : edges) {
        faceKeys.insert(item.key);
        if (caps) { startContribution(all, prism.FirstShape(item.edge), item.key); }
        if (caps && !splitter) { contribute(all, shapes, prism.LastShape(item.edge), item.key, &Contributions::modified); }
        const auto &generated = prism.Generated(item.edge);
        for (const auto &result : generated) {
            sweepContribution(all, result, item.key, TopAbs_EDGE, endEdges);
        }
        if constexpr (std::is_same_v<decltype(prism), BRepPrimAPI_MakeRevol>) {
            if (recoverRevolveFaces && generated.IsEmpty()) {
                // MakeRevol omits some full-turn planar faces from Generated.
                // Read the mutable operation's underlying sweep and keep only
                // an exact topological match in the published result.
                auto &sweep = const_cast<BRepSweep_Revol &>(prism.Revol());
                const auto sweptFace = sweep.Shape(item.edge);
                if (!sweptFace.IsNull() && sweptFace.ShapeType() == TopAbs_FACE) {
                    contribute(all, shapes, sweptFace, item.key, &Contributions::generated);
                }
            }
        }
        TopoDS_Vertex start, end;
        // The curve's parameter order defines the original sketch roles, even
        // when the wire builder reverses this edge to join the surrounding loop.
        TopExp::Vertices(item.edge, start, end, false);
        const auto rememberEndpoint = [&](const TopoDS_Vertex &vertex, const char *role) {
            if (vertex.IsNull()) { return; }
            const auto endpoint = item.key + role;
            if (const auto *existing = vertexIndex.Seek(vertex)) {
                auto &entry = vertices[*existing];
                entry.entities.insert(item.key);
                entry.endpoints.insert(endpoint);
            } else {
                vertexIndex.Bind(vertex, vertices.size());
                vertices.push_back({vertex, {item.key}, {endpoint}});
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

template <typename Visitor>
void forEachTag(const MCGShape &shape, Visitor &&visit, bool includePublishedLineage = false) {
    for (const auto *tags : {&shape.stableTags, &shape.tags, &shape.referenceAliases}) {
        for (const auto &item : *tags) { visit(item); }
    }
    if (includePublishedLineage) {
        for (const auto &lineage : shape.faceLineage) {
            if (lineage.published) { visit(lineage.tag); }
        }
    }
}

template <typename Visitor>
void forEachMutableTag(MCGShape &shape, Visitor &&visit) {
    for (auto *tags : {&shape.tags, &shape.stableTags, &shape.referenceAliases, &shape.rigidReferenceAliases}) {
        for (auto &item : *tags) { visit(item); }
    }
    for (auto &lineage : shape.faceLineage) { visit(lineage.tag); }
    shape.invalidateLookupCache();
}

const std::vector<ShapeTag> &preferredTags(const MCGShape &shape) {
    return shape.stableTags.empty() ? shape.tags : shape.stableTags;
}

const TopoDS_Shape *resolveFromCache(const ShapeLookupCache &cache, int slot, std::string_view key) {
    if (slot < 0) { return nullptr; }
    const auto it = cache.byKey[slot].find(key);
    return it != cache.byKey[slot].end() ? it->second : nullptr;
}

const ShapeLookupCache &ensureLookupCache(const MCGShape &shape) {
    if (shape.lookupCache.ptr) { return *shape.lookupCache.ptr; }
    auto cache = std::make_unique<ShapeLookupCache>();
    forEachTag(shape, [&](const ShapeTag &item) {
        if (const int slot = shapeSlot(item.shape.ShapeType()); slot >= 0) {
            auto [it, inserted] = cache->byKey[slot].try_emplace(item.key, &item.shape);
            if (!inserted && it->second && !it->second->IsSame(item.shape)) { it->second = nullptr; }
        }
    }, true);
    for (const auto &alias : shape.rigidReferenceAliases) {
        if (const int slot = shapeSlot(alias.shape.ShapeType()); slot >= 0) {
            cache->byKey[slot].try_emplace(alias.key, &alias.shape);
        }
    }
    const auto indexTags = [](const std::vector<ShapeTag> &source, auto &dest) {
        for (const auto &item : source) {
            if (const int slot = shapeSlot(item.shape.ShapeType()); slot >= 0) {
                auto &bucket = dest[slot];
                if (item.ordinal >= bucket.size()) { bucket.resize(item.ordinal + 1, nullptr); }
                if (!bucket[item.ordinal]) { bucket[item.ordinal] = &item; }
            }
        }
    };
    indexTags(preferredTags(shape), cache->preferred);
    if (!shape.stableTags.empty()) { indexTags(shape.tags, cache->raw); }
    for (const auto &lineage : shape.faceLineage) {
        if (!lineage.published || !resolveFromCache(*cache, MCG_FACE, lineage.tag.key)) { continue; }
        if (lineage.tag.ordinal >= cache->lineage.size()) { cache->lineage.resize(lineage.tag.ordinal + 1, nullptr); }
        if (!cache->lineage[lineage.tag.ordinal]) { cache->lineage[lineage.tag.ordinal] = &lineage.tag; }
    }
    return *(shape.lookupCache.ptr = std::move(cache));
}

const TopoDS_Shape *resolve(const MCGShape *shape, TopAbs_ShapeEnum type, const char *key) {
    return shape && key ? resolveFromCache(ensureLookupCache(*shape), shapeSlot(type), key) : nullptr;
}

const ShapeTag *ordinalTag(const std::vector<const ShapeTag *> &index, uint32_t ordinal) {
    return ordinal < index.size() ? index[ordinal] : nullptr;
}

void appendAliases(MCGShape &shape, std::vector<ShapeTag> &additions) {
    if (additions.empty()) { return; }
    shape.referenceAliases.insert(shape.referenceAliases.end(),
                                  std::make_move_iterator(additions.begin()), std::make_move_iterator(additions.end()));
    shape.invalidateLookupCache();
}

template <typename Predicate>
ShapeTag *findTag(std::vector<ShapeTag> &tags, Predicate &&predicate) {
    const auto found = std::find_if(tags.begin(), tags.end(), std::forward<Predicate>(predicate));
    return found == tags.end() ? nullptr : &*found;
}

void publishTagKey(MCGShape &shape, const TopoDS_Shape &subshape, uint32_t ordinal, const std::string &key,
                   bool aliasPrevious, bool insertIfMissing) {
    const auto update = [&](std::vector<ShapeTag> &tags) {
        bool matched = false;
        for (auto &tag : tags) {
            if (!tag.shape.IsSame(subshape)) { continue; }
            matched = true;
            if (!aliasPrevious) { tag = {subshape, key, ordinal}; }
            else if (tag.key != key) { shape.referenceAliases.push_back(tag); tag.key = key; }
            if (insertIfMissing) { break; }
        }
        if (!matched && insertIfMissing) { tags.push_back({subshape, key, ordinal}); }
    };
    update(shape.tags);
    if (!shape.stableTags.empty()) { update(shape.stableTags); }
    shape.invalidateLookupCache();
}

std::array<std::unordered_map<std::string, int>, 3> uniqueKeyOrdinals(const MCGShape &body, const std::array<ShapeMap, 3> &topology) {
    std::array<std::unordered_map<std::string, int>, 3> names;
    const auto record = [&](const ShapeTag &tag) {
        if (const int slot = shapeSlot(tag.shape.ShapeType()); slot >= 0) {
            const auto ordinal = topology[slot].FindIndex(tag.shape);
            const auto [entry, inserted] = names[slot].try_emplace(tag.key, ordinal);
            if (!inserted && entry->second != ordinal) { entry->second = 0; }
        }
    };
    forEachTag(body, record, true);
    for (const auto &tag : body.rigidReferenceAliases) { record(tag); }
    return names;
}

std::map<std::string_view, const ShapeTag *> unambiguousAliases(const MCGShape &input, TopAbs_ShapeEnum type) {
    std::map<std::string_view, const ShapeTag *> owners;
    for (const auto &alias : input.referenceAliases) {
        if (alias.shape.ShapeType() == type) { owners.emplace(alias.key, &alias); }
    }
    if (owners.empty()) { return owners; }
    forEachTag(input, [&](const ShapeTag &record) {
        if (record.shape.ShapeType() != type) { return; }
        const auto owner = owners.find(record.key);
        if (owner != owners.end() && owner->second && !owner->second->shape.IsSame(record.shape)) {
            owner->second = nullptr;
        }
    });
    return owners;
}

using AliasesByShape = NCollection_DataMap<TopoDS_Shape, Strings, TopTools_ShapeMapHasher>;

AliasesByShape aliasesByShape(const MCGShape &input, std::optional<TopAbs_ShapeEnum> type = std::nullopt) {
    AliasesByShape byShape;
    if (type) {
        for (const auto &[key, owner] : unambiguousAliases(input, *type)) {
            if (owner) { upsertMap(byShape, owner->shape).emplace(key); }
        }
    } else {
        for (const auto &alias : input.referenceAliases) {
            if (resolve(&input, alias.shape.ShapeType(), alias.key.c_str())) {
                upsertMap(byShape, alias.shape).insert(alias.key);
            }
        }
    }
    return byShape;
}

class AliasPublisher {
    struct Key {
        TopAbs_ShapeEnum type;
        uint32_t ordinal;
        std::string key;
        bool operator==(const Key &o) const { return type == o.type && ordinal == o.ordinal && key == o.key; }
    };
    struct KeyHash {
        size_t operator()(const Key &k) const {
            size_t h = std::hash<std::string>{}(k.key);
            h ^= (static_cast<size_t>(k.ordinal) * 2654435761u) ^ (static_cast<size_t>(k.type) << 24);
            return h;
        }
    };
    MCGShape &output;
    std::unordered_set<Key, KeyHash> published;
public:
    AliasPublisher(MCGShape &output, bool preload, std::optional<TopAbs_ShapeEnum> filter = std::nullopt) : output(output) {
        if (!preload) { return; }
        published.reserve(output.referenceAliases.size() + 16);
        for (const auto &a : output.referenceAliases) {
            if (!filter || a.shape.ShapeType() == *filter) { published.insert({a.shape.ShapeType(), a.ordinal, a.key}); }
        }
    }
    void publish(const TopoDS_Shape &shape, int index, std::string key) {
        const auto ordinal = static_cast<uint32_t>(index);
        if (published.insert({shape.ShapeType(), ordinal, key}).second) {
            output.referenceAliases.push_back({shape, std::move(key), ordinal});
            output.invalidateLookupCache();
        }
    }
};

void tagFinishHistory(MCGShape &output, std::vector<ShapeTag> &tags, const MCGShape &target,
                      const std::vector<ShapeTag> &inputTags, const std::array<ShapeMap, 3> &shapes,
                      const ContributionsByShape &all) {
    const auto &faces = shapes[MCG_FACE], &edges = shapes[MCG_EDGE];
    std::vector<const ShapeTag *> faceTags(static_cast<size_t>(faces.Extent()) + 1, nullptr);
    std::unordered_map<std::string_view, size_t> faceCounts;
    faceCounts.reserve(static_cast<size_t>(faces.Extent()));
    std::unordered_set<std::string_view> directEdgeKeys;
    directEdgeKeys.reserve(static_cast<size_t>(edges.Extent()));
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
    std::optional<AliasesByShape> byShape;
    std::unordered_map<std::string_view, const Strings *> sourceAliases;
    std::unordered_map<std::string_view, size_t> faceDescendants;
    if (!target.referenceAliases.empty()) {
        byShape.emplace(aliasesByShape(target));
        std::unordered_map<std::string_view, size_t> inputCounts;
        inputCounts.reserve(inputTags.size());
        for (const auto &tag : inputTags) { ++inputCounts[tag.key]; }
        for (const auto &tag : inputTags) {
            if (const auto *aliases = byShape->Seek(tag.shape); aliases && inputCounts[tag.key] == 1) {
                sourceAliases.emplace(tag.key, aliases);
            }
        }
        faceDescendants.reserve(all[MCG_FACE].size());
        for (const auto &entry : all[MCG_FACE]) {
            KeySet keys = entry.retained;
            keys.insert(entry.modified.begin(), entry.modified.end());
            keys.insert(entry.generated.begin(), entry.generated.end());
            for (const auto key : keys) { ++faceDescendants[key]; }
        }
    }

    AliasPublisher aliases(output, !sourceAliases.empty());
    const auto uniqueSource = [&](const Contributions &entry) -> std::optional<std::string_view> {
        const auto &keys = provenance(entry, false).first;
        if (keys.size() != 1) { return std::nullopt; }
        const auto only = *keys.begin();
        const auto count = faceDescendants.find(only);
        if (count == faceDescendants.end() || count->second != 1) { return std::nullopt; }
        if ((!entry.retained.empty() && entry.retained != keys)
            || (!entry.modified.empty() && entry.modified != keys)
            || (!entry.generated.empty() && entry.generated != keys)) { return std::nullopt; }
        return only;
    };
    for (int index = 1; index <= faces.Extent(); ++index) {
        const auto &entry = all[MCG_FACE][index];
        if (!isGenerated(entry)) { continue; }
        if (const auto key = uniqueSource(entry)) {
            if (const auto found = sourceAliases.find(*key); found != sourceAliases.end()) {
                for (const auto &alias : *found->second) {
                    if (alias != *key) { aliases.publish(faces(index), index, subshapeKey("history", "generated", std::string_view(alias))); }
                }
            }
        }
    }

    const auto neighbors = edgeFaceMap(output.solid);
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
        const auto &aKeys = provenance(*a, false).first;
        const auto &bKeys = provenance(*b, false).first;
        KeySet sources = aKeys;
        sources.insert(bKeys.begin(), bKeys.end());
        auto key = subshapeKey("history", "generated", sources);
        if (!directEdgeKeys.count(key)) {
            const auto first = uniqueSource(*a), second = uniqueSource(*b);
            if (first && second && *first != *second) {
                KeySet firstNames, secondNames;
                firstNames.insert(*first);
                secondNames.insert(*second);
                if (const auto found = sourceAliases.find(*first); found != sourceAliases.end()) {
                    firstNames.insert(found->second->begin(), found->second->end());
                }
                if (const auto found = sourceAliases.find(*second); found != sourceAliases.end()) {
                    secondNames.insert(found->second->begin(), found->second->end());
                }
                for (const auto left : firstNames) {
                    for (const auto right : secondNames) {
                        if (left == right || (left == *first && right == *second)) { continue; }
                        aliases.publish(edge, ordinal, subshapeKeyPair("history", "generated", left, right));
                    }
                }
            }
            additions.push_back({edge, std::move(key), static_cast<uint32_t>(ordinal)});
        }
    }
    // Do not choose between several edges with the same inferred ancestry.
    tags.insert(tags.end(), std::make_move_iterator(additions.begin()), std::make_move_iterator(additions.end()));
    output.invalidateLookupCache();
}

TopoDS_Shape inspectionSubshape(const MCGShape *shape, TopAbs_ShapeEnum type, const char *key,
                                uint32_t meshOrdinal) {
    if (!shape) { return {}; }
    if (key && *key) {
        if (const auto *subshape = resolve(shape, type, key)) { return *subshape; }
    } else if (meshOrdinal > 0) {
        const auto shapes = mapShapes(shape->solid, type);
        if (meshOrdinal <= static_cast<uint32_t>(shapes.Extent())) { return shapes(static_cast<int>(meshOrdinal)); }
    }
    return {};
}

template <typename Operation>
void tagCutRims(MCGShape &output, Operation &operation, const std::array<ShapeMap, 3> &shapes,
                const std::vector<const MCGShape *> &inputs) {
    const auto &faces = shapes[MCG_FACE], &edges = shapes[MCG_EDGE];
    std::vector<std::array<KeySet, 2>> sources(static_cast<size_t>(faces.Extent()) + 1);
    const auto aliasesByFace = aliasesByShape(*inputs.front(), TopAbs_FACE);
    std::unordered_map<std::string_view, const Strings *> stockAliases;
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

    const auto neighbors = edgeFaceMap(output.solid);
    std::map<uint32_t, std::string> rimKeys;
    std::unordered_map<std::string, size_t> rimCounts;
    for (int ordinal = 1; ordinal <= edges.Extent(); ++ordinal) {
        const auto &edge = TopoDS::Edge(edges(ordinal));
        const auto *incident = neighbors.Seek(edge);
        if (!incident || incident->Size() != 2 || BRepAdaptor_Curve(edge).GetType() != GeomAbs_Circle) { continue; }
        const auto &a = sources[faces.FindIndex(incident->First())];
        const auto &b = sources[faces.FindIndex(incident->Last())];
        const bool stockFirst = a[0].size() == 1 && a[1].empty() && b[0].empty() && b[1].size() == 1;
        const bool stockLast = b[0].size() == 1 && b[1].empty() && a[0].empty() && a[1].size() == 1;
        if (!stockFirst && !stockLast) { continue; }
        const auto stock = *(stockFirst ? a[0] : b[0]).begin();
        const auto wall = *(stockFirst ? b[1] : a[1]).begin();
        auto key = subshapeKeyPair("history", "cut-rim", stock, wall);
        const auto edgeOrdinal = static_cast<uint32_t>(ordinal);
        ++rimCounts[key];
        rimKeys.emplace(edgeOrdinal, std::move(key));
        // Preserve rim names that used an older name of this exact stock
        // face. Attach each name to every candidate so a split stays ambiguous.
        if (const auto names = stockAliases.find(stock); names != stockAliases.end()) {
            for (const auto &alias : *names->second) {
                if (alias == stock || alias == wall) { continue; }
                output.referenceAliases.push_back({edge, subshapeKeyPair("history", "cut-rim", alias, wall), edgeOrdinal});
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
    std::unordered_map<uint32_t, const std::string *> rawNames;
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
    output.invalidateLookupCache();
}

void aliasDirectSubshapes(MCGShape &output, TopAbs_ShapeEnum type, const ShapeMap &shapes,
                          const std::vector<Contributions> &history, const std::vector<const MCGShape *> &inputs,
                          bool stable, bool alsoAliasBooleanRole, bool alsoAliasFinishEdgeRole,
                          bool trackFaceLineage) {
    struct Source { const ShapeTag *tag; size_t input, descendants = 0; };
    const auto isType = [type](const ShapeTag &tag) { return tag.shape.ShapeType() == type; };
    const auto hasAliases = [&](const MCGShape &input) {
        return std::any_of(input.referenceAliases.begin(), input.referenceAliases.end(), isType);
    };
    if (!alsoAliasBooleanRole && !alsoAliasFinishEdgeRole && !hasAliases(*inputs.front()) && !trackFaceLineage) { return; }

    std::unordered_map<std::string_view, Source> sources;
    sources.reserve(static_cast<size_t>(shapes.Extent()) + 16);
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
        for (const auto key : entry.retained) {
            if (const auto source = sources.find(key); source != sources.end()) { ++source->second.descendants; }
        }
        for (const auto key : entry.modified) {
            if (!std::binary_search(entry.retained.begin(), entry.retained.end(), key)) {
                if (const auto source = sources.find(key); source != sources.end()) { ++source->second.descendants; }
            }
        }
    }

    using LineageByShape = NCollection_DataMap<TopoDS_Shape, const MCGShape::FaceLineage *, TopTools_ShapeMapHasher>;
    std::vector<LineageByShape> priorLineage(trackFaceLineage ? inputs.size() : 0);
    std::unordered_set<std::string_view> ambiguousSources;
    std::unordered_map<std::string, std::optional<MCGShape::FaceLineage>> continuity;
    for (size_t i = 0; i < priorLineage.size(); ++i) {
        const auto &input = *inputs[i];
        for (const auto &record : input.faceLineage) { priorLineage[i].Bind(record.tag.shape, &record); }
        forEachTag(input, [&](const ShapeTag &record) {
            if (!isType(record)) { return; }
            const auto source = sources.find(record.key);
            if (source != sources.end() && source->second.input == i && source->second.tag
                && !source->second.tag->shape.IsSame(record.shape)) { ambiguousSources.insert(record.key); }
        });
    }
    // A uniquely derived pocket floor can come from the consumed tool. Keep its
    // alternate names tied to that input as well as those of the target stock.
    std::vector<std::optional<AliasesByShape>> priorAliases(type == TopAbs_FACE ? inputs.size() : 1);
    for (size_t index = 0; index < priorAliases.size(); ++index) {
        if (hasAliases(*inputs[index])) { priorAliases[index].emplace(aliasesByShape(*inputs[index], type)); }
    }
    AliasPublisher aliases(output, true, type);
    const auto singleDirectKey = [](const Contributions &entry) -> std::optional<std::string_view> {
        if (entry.retained.size() > 1 || entry.modified.size() > 1) { return std::nullopt; }
        if (entry.retained.empty()) { return entry.modified.empty() ? std::nullopt : std::optional(*entry.modified.begin()); }
        if (entry.modified.empty() || *entry.retained.begin() == *entry.modified.begin()) { return *entry.retained.begin(); }
        return std::nullopt;
    };
    for (int index = 1; index <= shapes.Extent(); ++index) {
        const auto &entry = history[index];
        const auto directKey = singleDirectKey(entry);
        if (!directKey) { continue; }
        const auto source = sources.find(*directKey);
        if (source == sources.end() || !source->second.tag || source->second.descendants != 1) { continue; }

        const bool retained = !entry.retained.empty();
        const auto input = source->second.input;
        if (trackFaceLineage && entry.generated.empty() && !ambiguousSources.count(*directKey)) {
            const auto &original = *source->second.tag;
            const auto *previous = priorLineage[input].Seek(original.shape);
            if (previous || alsoAliasBooleanRole) {
                const auto key = previous ? (*previous)->tag.key : subshapeKey("history", "direct", *directKey);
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
            aliases.publish(shapes(index), index, subshapeKey("history", retained ? "modified" : "retained", *directKey));
        }
        if (input >= priorAliases.size() || !priorAliases[input]) { continue; }
        if (const auto *prior = priorAliases[input]->Seek(source->second.tag->shape)) {
            // Use the exact role from this operation for inherited names.
            // They remain lookup-only and do not become extra ancestry.
            for (const auto &alias : *prior) {
                aliases.publish(shapes(index), index, subshapeKey("history", retained ? "retained" : "modified", std::string_view(alias)));
            }
        }
    }
    const size_t lineageBefore = output.faceLineage.size();
    for (auto &[key, record] : continuity) {
        if (record) { output.faceLineage.push_back(std::move(*record)); }
    }
    std::sort(output.faceLineage.begin() + static_cast<ptrdiff_t>(lineageBefore), output.faceLineage.end(),
              [](const auto &a, const auto &b) { return a.tag.key < b.tag.key; });
    output.invalidateLookupCache();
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
    const bool anyInputStable = std::any_of(inputs.begin(), inputs.end(),
        [](const MCGShape *input) { return !input->stableTags.empty(); });
    const bool hasStable = cutter || anyInputStable;
    const bool trackFaceLineage = isBoolean || !inputs.front()->faceLineage.empty();
    const auto propagate = [&](std::vector<ShapeTag> &tags, bool stable, bool doLineage) {
        auto all = emptyContributions(shapes);
        for (const auto *input : inputs) {
            for (const auto &record : stable ? preferredTags(*input) : input->tags) {
                contribute(all, shapes, record.shape, record.key, &Contributions::retained);
                for (const auto &shape : operation.Modified(record.shape)) {
                    contribute(all, shapes, shape, record.key, &Contributions::modified);
                }
                for (const auto &shape : operation.Generated(record.shape)) {
                    contribute(all, shapes, shape, record.key, &Contributions::generated);
                }
            }
        }
        tag(tags, shapes, all, false);
        for (const auto slot : {MCG_FACE, MCG_EDGE}) {
            aliasDirectSubshapes(output, selectable[slot], shapes[slot], all[slot], inputs, stable, isBoolean,
                                  slot == MCG_EDGE && isFinish,
                                  slot == MCG_FACE && doLineage);
        }
        if constexpr (isFinish) {
            const auto &target = *inputs.front();
            tagFinishHistory(output, tags, target, stable ? preferredTags(target) : target.tags, shapes, all);
        }
    };
    if (hasStable && !anyInputStable) {
        propagate(output.tags, false, trackFaceLineage);
        output.stableTags = output.tags;
        if (cutter) { tagCutRims(output, operation, shapes, inputs); }
    } else {
        propagate(output.tags, false, trackFaceLineage && !hasStable);
        if (hasStable) {
            propagate(output.stableTags, true, trackFaceLineage);
            if (cutter) { tagCutRims(output, operation, shapes, inputs); }
        }
    }
    output.invalidateLookupCache();
}

MCGStatus requireSingleSolid(MCGStatus check, const MCGProperties &result) {
    if (check.code != MCG_OK || result.solidCount == 1) { return check; }
    return status(MCG_MULTIPLE_RESULTS, "The operation would leave multiple bodies. It must leave one solid.");
}

MCGStatus oneValidSolid(const TopoDS_Shape &shape, MCGProperties &result, double coordinateLimit = kEnvelopeLimit,
                        std::optional<double> rigidVolume = std::nullopt) {
    return requireSingleSolid(properties(shape, result, coordinateLimit, MCG_EMPTY_RESULT, rigidVolume), result);
}

MCGStatus oneValidSolid(const MCGShape &shape, MCGProperties &result) {
    return requireSingleSolid(properties(shape, result, MCG_EMPTY_RESULT), result);
}

// Unwrap a one-solid result before reusing it as a target for another operation.
TopoDS_Shape soleSolid(const TopoDS_Shape &shape) { return mapShapes(shape, TopAbs_SOLID)(1); }

std::unique_ptr<MCGShape> makeResultShape(TopoDS_Shape solid, const std::string &bodyKey) {
    auto result = std::make_unique<MCGShape>();
    result->solid = std::move(solid); result->bodyKey = bodyKey;
    return result;
}

void collectCutSideFaces(MCGShape &shape) {
    for (const auto &item : shape.tags) {
        if (item.shape.ShapeType() == TopAbs_FACE
            && BRepAdaptor_Surface(TopoDS::Face(item.shape)).GetType() == GeomAbs_Cylinder) {
            shape.cutSideFaces.push_back(item.ordinal);
        }
    }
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
    shape.invalidateLookupCache();
}

namespace {
struct RevolvedSection { TopoDS_Shape face; Bnd_Box bounds; bool belowAxis; };

MCGStatus checkRevolvedOverlap(const RevolvedSection &first, const RevolvedSection &reflected) {
    if (first.belowAxis == reflected.belowAxis || first.bounds.IsOut(reflected.bounds)) { return status(); }
    BRepAlgoAPI_Common common;
    // The original sections may share topology with published sweep caps.
    if (!runBoolean(common, BRepBuilderAPI_Copy(first.face, false, false).Shape(),
                    BRepBuilderAPI_Copy(reflected.face, false, false).Shape(), false)) {
        return status(MCG_KERNEL_ERROR, "OCCT could not check the revolved bodies for overlap.", MCG_INPUT_PROFILE);
    }
    const auto sharedFaces = mapShapes(common.Shape(), TopAbs_FACE);
    for (int index = 1; index <= sharedFaces.Extent(); ++index) {
        const double area = surfaceArea(sharedFaces(index));
        if (!std::isfinite(area)) {
            return status(MCG_KERNEL_ERROR, "OCCT could not measure the overlap between revolved bodies.", MCG_INPUT_PROFILE);
        }
        // Opposite sections sweep overlapping angles only above a half turn.
        // Any positive section area then produces a positive shared volume.
        if (area > 0) {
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
                       double coordinateLimit = kEnvelopeLimit, bool recoverRevolveFaces = false,
                       const std::optional<gp_Ax2d> &overlapAxis = std::nullopt,
                       SweepProfileTracking tracking = SweepProfileTracking::None,
                       const gp_Pln *termination = nullptr,
                       const std::vector<ProfileCurve> *preparsed = nullptr) {
    return guarded([&] {
        try {
            const gp_Ax3 sketch = frameAx3(frame, start);
            const auto &origin = sketch.Location();
            const gp_Pln plane(sketch);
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
            std::vector<ProfileCurve> ownedAnalytic;
            if (!preparsed) {
                ownedAnalytic.reserve(count);
                for (size_t i = 0; i < count; ++i) { ownedAnalytic.push_back(profileCurve(curves[i])); }
            }
            const auto &analytic = preparsed ? *preparsed : ownedAnalytic;
            const auto loops = classifiedProfileLoops(analytic, plane);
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
                if (coordinateLimit == kEnvelopeLimit) { body->remember(measured); }
                if (tracking != SweepProfileTracking::None) {
                    if (const auto center = concentricCenter(loops, i, analytic)) {
                        body->roundExtrusion = MCGShape::RoundExtrusion{*center, frame};
                    }
                }
                if (tracking == SweepProfileTracking::Cut) {
                    collectCutSideFaces(*body);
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
        return scaledRoundoff(8, scale);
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
            const double angle = direction > 0 ? normalAngle : normalAngle + kPi;
            const double delta = curve.sweep >= 0 ? angle - curve.startAngle : curve.startAngle - angle;
            const double offset = std::fmod(std::fmod(delta, kTwoPi) + kTwoPi, kTwoPi);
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
            throw ProfileError("A full turn creates a zero-thickness point where the profile touches the axis. "
                               "Move the profile away from the axis or let it share an edge with the axis.",
                               {profileKey(*contact.source)}, MCG_INPUT_AXIS);
        }
    }
    return below;
}

double sweepCoordinateLimit(MCGSweepMode mode) {
    // Allow cutters outside the world bounds while still checking that
    // the temporary shape is bounded and its topology is sound.
    return mode == MCG_SWEEP_CUT || mode == MCG_SWEEP_THROUGH_CUT ? 1'000'000 : kEnvelopeLimit;
}

SweepProfileTracking sweepProfileTracking(MCGSweepMode mode) {
    if (mode == MCG_SWEEP_CUT || mode == MCG_SWEEP_THROUGH_CUT) { return SweepProfileTracking::Cut; }
    return mode == MCG_SWEEP_JOIN ? SweepProfileTracking::RoundSection : SweepProfileTracking::None;
}

std::pair<double, double> terminationTravel(const MCGCurve *curves, const std::vector<ProfileCurve> &analytic,
                                             const gp_Ax3 &frame, const gp_Pln &termination, double incidence) {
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
    for (size_t index = 0; index < analytic.size(); ++index) {
        const auto &curve = analytic[index];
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
            const auto shift = std::fmod(angle - arc.start, kTwoPi);
            return (shift < 0 ? shift + kTwoPi : shift) <= arc.span;
        };
        const double center = travelAt(arc.center);
        if (withinArc(highAngle)) { include(center + arc.radius * gradient); }
        if (withinArc(highAngle + kPi)) { include(center - arc.radius * gradient); }
    }
    return {nearest, farthest};
}

MCGStatus extrudeProfile(const MCGCurve *curves, size_t count, MCGFrame frame, double start,
                         double distance, MCGSweepMode mode, MCGSolids **out,
                         const std::vector<ProfileCurve> *preparsed = nullptr) {
    // A projected target box can be longer than one world axis. Keep temporary
    // excess bounded without changing the supported envelope for finished solids.
    const double lengthLimit = mode == MCG_SWEEP_THROUGH_CUT ? 400000 : kEnvelopeLimit;
    if (!std::isfinite(start) || !std::isfinite(distance)
        || std::abs(start) > lengthLimit || std::abs(distance) < 0.001 || std::abs(distance) > lengthLimit) {
        return status(MCG_INVALID_INPUT, "Enter a valid extrusion distance.", MCG_INPUT_AMOUNT);
    }
    return sweepProfile(curves, count, frame, start, [distance](const gp_Pln &plane) {
        const auto vector = gp_Vec(plane.Axis().Direction()) * distance;
        return [vector](const TopoDS_Face &face) { return BRepPrimAPI_MakePrism(face, vector); };
    }, [](const Loop &) { return false; }, true, out, sweepCoordinateLimit(mode), false, std::nullopt,
        sweepProfileTracking(mode), nullptr, preparsed);
}
}

MCGStatus mcg_extrude(const MCGCurve *curves, size_t count, MCGFrame frame, double start,
                      double distance, MCGSweepMode mode, MCGSolids **out) {
    if (const auto r = initOut(out, "A solid output is required."); r.code != MCG_OK) { return r; }
    if (!curves || !count) { return status(MCG_MISSING_INPUT, "Select a profile to extrude.", MCG_INPUT_PROFILE); }
    const auto report = extrudeProfile(curves, count, frame, start, distance, mode, out);
    // Retain the profile only for large spline extrusions where solid-to-solid
    // extrema become expensive. The cap includes every inner wire.
    if (report.code == MCG_OK && mode == MCG_SWEEP_NEW_BODY && count >= 100 && (*out)->shapes.size() == 1
        && std::any_of(curves, curves + count, [](const MCGCurve &curve) { return curve.kind == MCG_SPLINE; })) {
        auto &body = *(*out)->shapes.front();
        const auto startCap = body.sweepCapTags[0];
        if (startCap) { body.prismEnvelope = MCGShape::PrismEnvelope{body.tags[startCap - 1].shape, distance}; }
    }
    return report;
}

MCGStatus mcg_extrude_to_plane(const MCGCurve *curves, size_t count, MCGFrame frame, MCGPlane end,
                               double direction, MCGSweepMode mode, MCGSolids **out) {
    if (const auto r = initOut(out, "A solid output is required."); r.code != MCG_OK) { return r; }
    if (!curves || !count) { return status(MCG_MISSING_INPUT, "Select a profile to extrude.", MCG_INPUT_PROFILE); }
    if (direction != 1 && direction != -1) {
        return status(MCG_INVALID_INPUT, "Choose a single extrusion direction.", MCG_INPUT_SUPPORT);
    }
    gp_Pnt endOrigin;
    gp_Dir endNormal;
    if (!parseOriginNormal(end.origin, end.normal, endOrigin, endNormal)) {
        return status(MCG_INVALID_INPUT, "Choose a valid planar termination face.", MCG_INPUT_SUPPORT);
    }
    return guarded([&] {
        const gp_Ax3 sketch = frameAx3(frame);
        const gp_Pln termination(endOrigin, endNormal);
        const gp_Vec travel = gp_Vec(sketch.Direction()) * direction, normal(termination.Axis().Direction());
        const double incidence = travel.Dot(normal);
        if (std::abs(incidence) <= 1e-9) {
            return status(MCG_INVALID_INPUT, "Choose a face that the extrusion direction reaches.", MCG_INPUT_SUPPORT);
        }
        try {
            std::vector<ProfileCurve> analytic;
            analytic.reserve(count);
            for (size_t index = 0; index < count; ++index) { analytic.push_back(profileCurve(curves[index])); }
            const auto [nearest, farthest] = terminationTravel(curves, analytic, sketch, termination, incidence);
            if (nearest < 0.001) {
                return status(MCG_INVALID_INPUT, "The face must be ahead of the whole profile in the chosen direction.", MCG_INPUT_SUPPORT);
            }
            if (farthest > kEnvelopeLimit) {
                return status(MCG_INVALID_INPUT, "The face is more than 100,000 mm from part of the profile.", MCG_INPUT_SUPPORT);
            }
            if (travel.CrossMagnitude(normal) <= 1e-12) {
                return extrudeProfile(curves, count, frame, 0, direction * (nearest + (farthest - nearest) / 2), mode, out, &analytic);
            }
            const gp_Vec vector = travel * (farthest + 0.01);
            return sweepProfile(curves, count, frame, 0, [vector](const gp_Pln &) {
                return [vector](const TopoDS_Face &face) { return BRepPrimAPI_MakePrism(face, vector); };
            }, [](const Loop &) { return false; }, true, out, sweepCoordinateLimit(mode), false, std::nullopt,
                sweepProfileTracking(mode), &termination, &analytic);
        } catch (const ProfileError &error) { return error.diagnostic(); }
    });
}

namespace {
bool endsMatch(const gp_Pnt2d &a, const gp_Pnt2d &b, const gp_Pnt2d &p, const gp_Pnt2d &q, double limit = tolerance) {
    return (a.Distance(p) <= limit && b.Distance(q) <= limit) || (a.Distance(q) <= limit && b.Distance(p) <= limit);
}

struct SketchPlaneGeometry {
    gp_Pnt origin;
    gp_Vec x, y, normal;
    gp_Pnt pointAt(MCGPoint2 point) const { return origin.Translated(x * point.x + y * point.y); }
    gp_Pnt2d project(const gp_Pnt &point) const {
        const gp_Vec offset(origin, point);
        return gp_Pnt2d(offset.Dot(x), offset.Dot(y));
    }
};
struct LoftSection : SketchPlaneGeometry { const char *id; const MCGCurve *curves; size_t count; double position = 0; };
struct LoftRectangle { double width = 0, depth = 0; std::array<gp_Pnt, 4> corners; std::array<std::string, 4> edges; };

bool readSketchPlane(SketchPlaneGeometry &section, MCGFrame frame) {
    section.origin = toPnt(frame.origin); section.x = toVec(frame.x); section.y = toVec(frame.y);
    // Account for the full face-frame limit plus the allowed sketch-plane offset.
    if (!inEnvelope(frame.origin, 500000) || std::abs(section.x.SquareMagnitude() - 1) > 1e-9
        || std::abs(section.y.SquareMagnitude() - 1) > 1e-9 || std::abs(section.x.Dot(section.y)) > 1e-9) { return false; }
    section.x.Normalize();
    section.normal = section.x.Crossed(section.y).Normalized();
    section.y = section.normal.Crossed(section.x);
    return true;
}

std::optional<LoftRectangle> loftRectangle(const LoftSection &section, const SketchPlaneGeometry &basis) {
    std::array<std::array<gp_Pnt2d, 2>, 4> ends;
    double lowX = std::numeric_limits<double>::infinity(), lowY = lowX, highX = -lowX, highY = -lowY;
    for (size_t side = 0; side < 4; ++side) {
        const auto &line = section.curves[side];
        if (line.kind != MCG_LINE || !localProfilePoint(line.start) || !localProfilePoint(line.end)) { return std::nullopt; }
        ends[side] = {basis.project(section.pointAt(line.start)), basis.project(section.pointAt(line.end))};
        for (const auto &end : ends[side]) {
            lowX = std::min(lowX, end.X()); lowY = std::min(lowY, end.Y());
            highX = std::max(highX, end.X()); highY = std::max(highY, end.Y());
        }
    }
    const double width = highX - lowX, depth = highY - lowY;
    if (width < 0.001 || depth < 0.001) { return std::nullopt; }
    const std::array<gp_Pnt2d, 4> corners{{{lowX, lowY}, {highX, lowY}, {highX, highY}, {lowX, highY}}};
    LoftRectangle result{width, depth, {}, {}};
    std::array<bool, 4> present{};
    for (size_t index = 0; index < 4; ++index) {
        const auto &edge = ends[index];
        for (size_t side = 0; side < 4; ++side) {
            if (endsMatch(edge[0], edge[1], corners[side], corners[(side + 1) % 4])) {
                if (present[side]) { return std::nullopt; }
                present[side] = true;
                result.edges[side] = profileKey(section.curves[index]);
                break;
            }
        }
    }
    if (std::find(present.begin(), present.end(), false) != present.end()) { return std::nullopt; }
    for (size_t c = 0; c < 4; ++c) {
        result.corners[c] = basis.pointAt({corners[c].X(), corners[c].Y()}).Translated(basis.normal * section.position);
    }
    return result;
}

constexpr double loftMinimumOpening = 0.001;
bool loftOpeningFits(double remaining) { return remaining >= loftMinimumOpening - 1e-9; }

std::optional<SketchPlaneGeometry> loftLineBasis(const LoftSection &section, bool linesOnly) {
    double longest = 0, angle = 0;
    for (size_t i = 0; i < (linesOnly ? 4 : section.count); ++i) {
        const auto &line = section.curves[i];
        if (line.kind != MCG_LINE || !localProfilePoint(line.start) || !localProfilePoint(line.end)) {
            if (linesOnly) { return std::nullopt; }
            continue;
        }
        const double dx = line.end.x - line.start.x, dy = line.end.y - line.start.y;
        if (const double length = std::hypot(dx, dy); length > longest) { longest = length; angle = std::atan2(dy, dx); }
    }
    if (linesOnly ? longest < 0.001 : !loftOpeningFits(longest)) { return std::nullopt; }
    // Choose the same X direction for all four parallel or perpendicular side directions.
    angle = std::remainder(angle, kPi / 2);
    if (std::abs(std::abs(angle) - kPi / 4) <= Precision::Angular()) { angle = kPi / 4; }
    const auto x = section.x * std::cos(angle) + section.y * std::sin(angle);
    return SketchPlaneGeometry{section.origin, x, section.normal.Crossed(x), section.normal};
}

TopoDS_Face loftQuadrilateral(const std::array<gp_Pnt, 4> &points, const std::array<gp_Pnt, 4> *opening = nullptr) {
    BRepBuilderAPI_MakePolygon wire(points[0], points[1], points[2], points[3], true);
    if (!wire.IsDone()) { return {}; }
    BRepBuilderAPI_MakeFace face(wire.Wire(), true);
    if (opening) {
        const auto &in = *opening;
        BRepBuilderAPI_MakePolygon boundary(in[0], in[1], in[2], in[3], true);
        if (!boundary.IsDone() || !face.IsDone()) { return {}; }
        face.Add(TopoDS::Wire(boundary.Wire().Reversed()));
    }
    return face.IsDone() ? face.Face() : TopoDS_Face{};
}

struct AnalyticBoundaryFace { TopoDS_Face face; std::string key; int cap = -1; };

TopoDS_Face roundSectionCap(const gp_Ax2 &frame, double outerRadius, double innerRadius = 0) {
    const auto rim = [&](double r) { return BRepBuilderAPI_MakeWire(BRepBuilderAPI_MakeEdge(gp_Circ(frame, r)).Edge()).Wire(); };
    BRepBuilderAPI_MakeFace cap(gp_Pln(frame), rim(outerRadius), true);
    if (innerRadius > 0) { auto bore = rim(innerRadius); bore.Reverse(); cap.Add(bore); }
    return cap.Face();
}

TopoDS_Face loftRoundWall(const gp_Ax2 &frame, double firstRadius, double lastRadius, double height,
                          double firstAngle = 0, double lastAngle = kTwoPi) {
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

bool replaceEdgeCurve(BRep_Builder &builder, const TopoDS_Edge &edge, const occ::handle<Geom_Curve> &curve,
                      double first, double last) {
    builder.UpdateEdge(edge, curve, Precision::Confusion());
    builder.Range(edge, first, last, true);
    builder.SameRange(edge, false);
    builder.SameParameter(edge, false);
    BRepLib::SameParameter(edge, Precision::Confusion());
    return BRep_Tool::SameParameter(edge) && BRep_Tool::Tolerance(edge) <= tolerance;
}

// A cubic guide describes a point on each outer rim. Subtract the linearly
// varying offset to recover the path of a reference point on each profile.
// The same path drives the inner and outer walls of a hollow section.
struct LoftRail {
    std::array<gp_Pnt, 4> centers;
    std::array<double, 4> heights;
    // Deviations from the linear half-span law. A parallel inset uses the same
    // deviations, so a hollow duct retains its radial thickness at every t.
    std::array<double, 4> halfSpanOffsets{};
    // Polygon spans are apothems. Move every vertex along its own radius.
    double vertexScale = 0;
    enum class Span { radial, width, depth };
    Span span = Span::radial;
    gp_Vec across;

    template <typename Area>
    double integrate(Area area) const {
        // A cubic half-span times a linear polygon-to-circle blend makes
        // quartic walls. Six Gauss-Legendre nodes cover area(t) * height'(t)
        // through degree ten, including nonuniform control heights.
        const auto integrand = [&](double t) {
            const double u = 1 - t;
            const double dz = 3 * (u*u * heights[1] + 2*u*t * (heights[2] - heights[1])
                                   + t*t * (heights[3] - heights[2]));
            return area(t) * dz;
        };
        const auto pair = [&](double d) { return integrand(0.5 - d) + integrand(0.5 + d); };
        return 0.23395696728634552 * pair(0.11930959304159845)
             + 0.18038078652406930 * pair(0.33060469323313226)
             + 0.08566224618958517 * pair(0.46623475710157603);
    }

    double volume(double first, double last, double thickness) const {
        return integrate([&](double t) {
            const double r = (1 - t) * first + t * last + cubicValue(halfSpanOffsets, t);
            return kPi * (thickness ? thickness * (2*r - thickness) : r*r);
        });
    }

    template <typename Section>
    std::pair<double, double> rectangleSize(const Section &a, const Section &b, double t) const {
        double w = a.width * (1 - t) + b.width * t, d = a.depth * (1 - t) + b.depth * t;
        if (span == Span::width) { w += 2 * cubicValue(halfSpanOffsets, t); }
        if (span == Span::depth) { d += 2 * cubicValue(halfSpanOffsets, t); }
        return {w, d};
    }

    double rectangleVolume(const LoftRectangle &a, const LoftRectangle &b, double thickness) const {
        return integrate([&](double t) {
            const auto [w, d] = rectangleSize(a, b, t);
            return thickness ? 2 * thickness * (w + d - 2 * thickness) : w * d;
        });
    }

    // Control point of a longitudinal cubic relative to the first section.
    gp_Pnt pole(const gp_Pnt &a, const gp_Pnt &b, int j) const {
        const double t = j / 3.0;
        gp_Vec local(centers[0], centers[j]);
        const gp_Vec fromCenter(centers[0], a);
        if (vertexScale) {
            local += fromCenter.Normalized() * (vertexScale * halfSpanOffsets[j]);
        } else if (span != Span::radial) {
            // At a circular end the two corners of a shrinking flat
            // coincide on the centerline. Use the better separated end.
            const double u = fromCenter.Dot(across), v = gp_Vec(centers[3], b).Dot(across);
            const double side = std::abs(u) > std::abs(v) ? u : v;
            local += across * (side > 0 ? halfSpanOffsets[j] : -halfSpanOffsets[j]);
        }
        return gp_Pnt((local + fromCenter * (1 - t) + gp_Vec(centers[3], b) * t).XYZ());
    }

    MCGStatus checkHeights(const gp_Vec &axis) {
        for (int i = 0; i < 4; ++i) {
            heights[i] = gp_Vec(centers[0], centers[i]).Dot(axis);
            if (i && heights[i] - heights[i - 1] <= Precision::Confusion()) {
                return status(MCG_INVALID_INPUT, "Place the guide controls in order strictly between the section planes.", MCG_INPUT_PATH);
            }
        }
        return status();
    }

    occ::handle<Geom_BSplineSurface> surface(const occ::handle<Geom_BSplineCurve> &rim,
                                             double first, double last) const {
        NCollection_Array2<gp_Pnt> poles(1, rim->NbPoles(), 1, 4);
        NCollection_Array2<double> weights(1, rim->NbPoles(), 1, 4);
        for (int i = 1; i <= rim->NbPoles(); ++i) {
            for (int j = 0; j < 4; ++j) {
                const auto radius = first + (last - first) * (j / 3.0) + halfSpanOffsets[j];
                poles(i, j + 1) = gp_Pnt(rim->Pole(i).XYZ() * (radius / first) + gp_Vec(centers[0], centers[j]).XYZ());
                weights(i, j + 1) = rim->Weight(i);
            }
        }
        NCollection_Array1<double> knots(1, 2);
        knots(1) = 0; knots(2) = 1;
        NCollection_Array1<int> multiplicities(1, 2);
        multiplicities(1) = multiplicities(2) = 4;
        return new Geom_BSplineSurface(poles, weights, rim->Knots(), knots, rim->Multiplicities(), multiplicities,
                                       rim->Degree(), 3, rim->IsPeriodic(), false);
    }
};

MCGStatus loftRailPoints(const MCGCurve &curve, MCGFrame frame, const gp_Vec &axis, std::array<gp_Pnt, 4> &points) {
    SketchPlaneGeometry plane;
    const auto poles = splinePoles(curve);
    if (curve.kind != MCG_SPLINE || !readSketchPlane(plane, frame)
        || !std::all_of(poles.begin(), poles.end(), localProfilePoint)) {
        return status(MCG_INVALID_INPUT, "Use cubic splines for the loft guides.", MCG_INPUT_PATH);
    }
    std::transform(poles.begin(), poles.end(), points.begin(), [&](auto p) { return plane.pointAt(p); });
    if (gp_Vec(points.front(), points.back()).Dot(axis) < 0) { std::reverse(points.begin(), points.end()); }
    return status();
}

// Restrict a monotone cubic to each pair of adjacent sketch planes.
// Plane spacing is not spline parameter spacing. Invert the projected
// height, then use the cubic blossom to preserve the exact guide.
MCGStatus loftGuideSpans(const MCGCurve &guide, MCGFrame frame, const std::vector<LoftSection> &sections,
                         size_t begin, size_t end, std::vector<MCGCurve> &spans) {
    if (end == begin + 1) {
        spans.push_back(guide);
        return status();
    }
    const auto &first = sections.front();
    const auto axis = first.normal * (sections.back().position > 0 ? 1 : -1);
    // Keep the first section's normal for every segment. The middle
    // sketch can face the opposite way on the same parallel plane.
    const auto level = [&](size_t i) { return std::abs(sections[i].position); };
    SketchPlaneGeometry plane;
    auto points = splinePoles(guide);
    if (guide.kind != MCG_SPLINE || !readSketchPlane(plane, frame)
        || !std::all_of(points.begin(), points.end(), localProfilePoint)) {
        return status(MCG_INVALID_INPUT, "Use a cubic spline for the loft guide.", MCG_INPUT_PATH);
    }
    auto heights = projectSpline(guide, [&](MCGPoint2 p) { return gp_Vec(first.origin, plane.pointAt(p)).Dot(axis); });
    if (heights.front() > heights.back()) {
        std::reverse(heights.begin(), heights.end());
        std::reverse(points.begin(), points.end());
    }
    if (std::abs(heights.front() - level(begin)) > tolerance || std::abs(heights.back() - level(end)) > tolerance) {
        return status(MCG_INVALID_INPUT, "Start and finish the guide on the first and last section planes.", MCG_INPUT_PATH);
    }
    for (size_t i = 1; i < heights.size(); ++i) {
        if (heights[i] - heights[i - 1] <= Precision::Confusion()) {
            return status(MCG_INVALID_INPUT, "Order the guide controls strictly between the outer section planes.", MCG_INPUT_PATH);
        }
    }
    const auto blossom = [&](double a, double b, double c) {
        auto row = points;
        size_t n = row.size();
        for (double t : {a, b, c}) {
            --n;
            for (size_t i = 0; i < n; ++i) {
                row[i] = {row[i].x + t * (row[i+1].x - row[i].x), row[i].y + t * (row[i+1].y - row[i].y)};
            }
        }
        return row.front();
    };
    double t = 0;
    for (size_t i = begin + 1; i <= end; ++i) {
        double next = 1;
        if (i < end) {
            const double height = level(i);
            double low = t, high = 1;
            for (int j = 0; j < 56; ++j) {
                const double mid = 0.5 * (low + high);
                if (cubicValue(heights, mid) < height) { low = mid; }
                else { high = mid; }
            }
            next = 0.5 * (low + high);
        }
        auto span = guide;
        span.start = i == begin + 1 ? points.front() : spans.back().end;
        span.control1 = blossom(t, t, next);
        span.control2 = blossom(t, next, next);
        span.end = next == 1 ? points.back() : blossom(next, next, next);
        spans.push_back(span);
        t = next;
    }
    return status();
}

// Both curves use the same ordered station planes. Normalize each
// direction and split once before dispatching to the section builders.
struct LoftGuides {
    MCGFrame frame;
    std::vector<MCGCurve> first, opposite;
    explicit operator bool() const { return !first.empty(); }
    bool paired() const { return !opposite.empty(); }
};

// Order the sketch curves by connectivity and height, not by the order
// they were drawn. Every junction must be on a section. A single cubic
// may still pass through any number of intermediate stations.
MCGStatus collectLoftGuides(const MCGCurve *curves, size_t count, const std::vector<LoftSection> &sections,
                            LoftGuides &rails) {
    if (!curves || !count || count > 2 * (sections.size() - 1)) {
        return status(MCG_INVALID_INPUT, "Use one or two guide chains with joins on section planes.", MCG_INPUT_PATH);
    }
    const auto &first = sections.front();
    const auto axis = first.normal * (sections.back().position > 0 ? 1 : -1);
    const auto station = [&](const gp_Pnt &point) {
        const double height = gp_Vec(first.origin, point).Dot(axis);
        for (size_t i = 0; i < sections.size(); ++i) {
            if (std::abs(height - std::abs(sections[i].position)) <= tolerance) { return i; }
        }
        return sections.size();
    };
    struct Segment {
        size_t begin, end;
        gp_Pnt from, to;
        bool used = false;
    };
    std::vector<Segment> segments;
    for (size_t i = 0; i < count; ++i) {
        std::array<gp_Pnt, 4> p;
        if (auto s = loftRailPoints(curves[i], rails.frame, axis, p); s.code != MCG_OK) { return s; }
        const auto a = station(p.front()), b = station(p.back());
        if (a >= b || b == sections.size()) {
            return status(MCG_INVALID_INPUT, "Place the ends of each guide spline on different section planes.", MCG_INPUT_PATH);
        }
        segments.push_back({a, b, p.front(), p.back()});
    }
    size_t used = 0;
    for (auto *chain : {&rails.first, &rails.opposite}) {
        size_t start = 0;
        gp_Pnt join;
        while (start + 1 < sections.size()) {
            size_t chosen = count;
            for (size_t i = 0; i < count; ++i) {
                const auto &s = segments[i];
                if (s.used || s.begin != start || (start && join.Distance(s.from) > tolerance)) { continue; }
                if (chosen != count) {
                    return status(MCG_INVALID_INPUT, "Each guide must continue without branching.", MCG_INPUT_PATH);
                }
                chosen = i;
                if (!start) { break; }
            }
            if (chosen == count) {
                return status(MCG_INVALID_INPUT, "Connect each guide from the first rim to the last with no gaps.", MCG_INPUT_PATH);
            }
            auto &s = segments[chosen];
            const auto split = loftGuideSpans(curves[chosen], rails.frame, sections, start, s.end, *chain);
            if (split.code != MCG_OK) { return split; }
            s.used = true;
            ++used;
            start = s.end;
            join = s.to;
        }
        if (used == count) { return status(); }
    }
    return status(MCG_INVALID_INPUT, "Remove unused guide splines or mark them as construction geometry.", MCG_INPUT_PATH);
}

MCGStatus readLoftRail(const MCGCurve &curve, MCGFrame frame, const gp_Ax2 &start, const gp_Ax2 &end,
                       double a, double b, LoftRail &rail) {
    const gp_Vec axis(start.Direction());
    std::array<gp_Pnt, 4> points;
    if (const auto checked = loftRailPoints(curve, frame, axis, points); checked.code != MCG_OK) { return checked; }
    const gp_Vec first(start.Location(), points.front()), last(end.Location(), points.back());
    const auto radial = first - axis * first.Dot(axis);
    if (radial.Magnitude() <= Precision::Confusion() || std::abs(first.Dot(axis)) > tolerance
        || std::abs(radial.Magnitude() - a) > tolerance || (last - radial.Normalized() * b).Magnitude() > tolerance) {
        return status(MCG_INVALID_INPUT, "Place both guide endpoints on the circular rims at the same angular position.", MCG_INPUT_PATH);
    }
    rail.centers[0] = start.Location(); rail.centers[3] = end.Location();
    for (int i : {1, 2}) {
        rail.centers[i] = points[i].Translated(-radial.Normalized() * (a + (b - a) * (i / 3.0)));
    }
    return rail.checkHeights(axis);
}

struct PairedGuideEnd {
    gp_Pnt center;
    double halfWidth, halfDepth;
    std::optional<std::pair<gp_Vec, gp_Vec>> axes;
    double corner = 0;
    bool circular = false;

    PairedGuideEnd(const gp_Pnt &origin, double radius) : center(origin), halfWidth(radius), halfDepth(radius) {}
    explicit PairedGuideEnd(const LoftRectangle &section)
        : center((section.corners[0].XYZ() + section.corners[2].XYZ()) * 0.5),
          halfWidth(0.5 * section.width), halfDepth(0.5 * section.depth),
          axes(std::make_pair(gp_Vec(section.corners[0], section.corners[1]).Normalized(),
                              gp_Vec(section.corners[0], section.corners[3]).Normalized())) {}
    PairedGuideEnd(const SketchPlaneGeometry &plane, double width, double depth, double radius, bool round)
        : center(plane.pointAt({width / 2, depth / 2})), halfWidth(width / 2), halfDepth(depth / 2),
          axes(std::make_pair(plane.x, plane.y)), corner(radius), circular(round) {}
};

struct PolygonGuide {
    size_t sides;
    double angle;
    const SketchPlaneGeometry &plane;
    bool flatMidpoints = false;

    // Distance to the rim in units of apothem. The nearest supporting
    // line limits the ray. On odd polygons the two distances can differ.
    gp_Vec nearestNormal(const gp_Vec &direction) const {
        const double step = 2 * kPi / sides;
        const double polar = std::atan2(direction.Dot(plane.y), direction.Dot(plane.x));
        const double theta = angle + step * (std::floor((polar - angle) / step) + 0.5);
        return plane.x * std::cos(theta) + plane.y * std::sin(theta);
    }

    double reach(const gp_Vec &direction) const {
        return flatMidpoints ? 1 : 1 / direction.Dot(nearestNormal(direction));
    }
};

// An opposing pair describes the span at every parameter value. For a
// rectangle it drives the dimension between the selected side midpoints.
MCGStatus readPairedLoftRails(const MCGCurve &first, const MCGCurve &opposite, MCGFrame frame, const gp_Vec &axis,
                              const PairedGuideEnd &start, const PairedGuideEnd &end, double thickness, LoftRail &rail,
                              const PolygonGuide *polygon = nullptr) {
    std::array<gp_Pnt, 4> left, right;
    if (auto s = loftRailPoints(first, frame, axis, left); s.code != MCG_OK) { return s; }
    if (auto s = loftRailPoints(opposite, frame, axis, right); s.code != MCG_OK) { return s; }
    const gp_Vec radial(start.center, left.front());
    const auto projected = radial - axis * radial.Dot(axis);
    const auto endpointHint = polygon && polygon->flatMidpoints
                            ? "Join opposite polygon side midpoints to the matching ends of a circle diameter."
                            : start.circular || end.circular
                            ? "Join opposite straight-side midpoints to the matching ends of a circle diameter."
                            : polygon ? "Join matching polygon rim points on opposite rays through each center."
                            : start.axes ? "Join opposite side midpoints on both rectangles along the same dimension."
                                         : "Join opposite points of both circles along the same diameter direction.";
    if (projected.Magnitude() <= Precision::Confusion()) { return status(MCG_INVALID_INPUT, endpointHint, MCG_INPUT_PATH); }
    auto unit = projected.Normalized();
    if (polygon && polygon->flatMidpoints) { unit = polygon->nearestNormal(unit); }
    if (start.axes) {
        const auto &[x, y] = *start.axes;
        const bool width = std::abs(unit.Dot(x)) > std::abs(unit.Dot(y));
        const auto direction = width ? x : y;
        unit = direction.Dot(unit) > 0 ? direction : -direction;
        rail.span = width ? LoftRail::Span::width : LoftRail::Span::depth;
        rail.across = unit;
    }
    const bool depth = rail.span == LoftRail::Span::depth;
    const double a = depth ? start.halfDepth : start.halfWidth;
    const double b = depth ? end.halfDepth : end.halfWidth;
    rail.centers[0] = start.center;
    rail.centers[3] = end.center;
    const double positive = polygon ? polygon->reach(unit) : 1;
    const double negative = polygon ? polygon->reach(-unit) : 1;
    if (polygon) { rail.vertexScale = 1 / std::cos(kPi / polygon->sides); }
    std::array<double, 4> spans{a, 0, 0, b};
    for (int i : {0, 3}) {
        const auto r = unit * spans[i];
        if ((gp_Vec(rail.centers[i], left[i]) - r * positive).Magnitude() > tolerance
            || (gp_Vec(rail.centers[i], right[i]) + r * negative).Magnitude() > tolerance) {
            return status(MCG_INVALID_INPUT, endpointHint, MCG_INPUT_PATH);
        }
    }
    for (int i : {1, 2}) {
        const auto span = gp_Vec(right[i], left[i]) / (positive + negative);
        spans[i] = span.Dot(unit);
        if ((span - unit * spans[i]).Magnitude() > tolerance) {
            return status(MCG_INVALID_INPUT, "Align opposite spline controls at equal heights along the same section direction.", MCG_INPUT_PATH);
        }
        rail.centers[i] = right[i].Translated(span * negative);
        rail.halfSpanOffsets[i] = spans[i] - (a + (b - a) * (i / 3.0));
    }
    // Control polygons can cross even when the curves do not. Check the true
    // extrema of the signed half-span, including narrow throats between stations.
    for (double t : cubicStationaryParameters(spans)) {
        if (t <= 0 || t >= 1) { continue; }
        const auto halfSpan = cubicValue(spans, t);
        if (!dimension(halfSpan)) {
            return status(MCG_INVALID_INPUT, "Keep opposite guides apart throughout the loft with a half-span of at least 0.001 mm.", MCG_INPUT_PATH);
        }
        if (thickness && !loftOpeningFits(halfSpan - thickness)) {
            return status(MCG_INVALID_INPUT, "Reduce wall thickness to leave an opening between the guides.", MCG_INPUT_AMOUNT);
        }
        if (polygon && !loftOpeningFits(2 * (halfSpan - thickness) * std::tan(kPi / polygon->sides))) {
            return status(MCG_INVALID_INPUT, "Keep polygon sides at least 0.001 mm long throughout the loft.",
                          thickness ? MCG_INPUT_AMOUNT : MCG_INPUT_PATH);
        }
    }
    if (start.circular && end.circular) {
        // A circle-to-circle span within a mixed loft varies radially.
        rail.span = LoftRail::Span::radial;
    } else if (start.corner || end.corner) {
        // The extrema of the straight span need not occur at the same
        // stations as those of the full span when corner radii taper.
        auto straight = spans;
        for (int j = 0; j < 4; ++j) {
            straight[j] -= start.corner + (end.corner - start.corner) * (j / 3.0);
        }
        for (double t : cubicStationaryParameters(straight)) {
            if (t > 0 && t < 1 && !loftOpeningFits(2 * cubicValue(straight, t))) {
                return status(MCG_INVALID_INPUT, "Keep the guides far enough apart to preserve a straight edge between the corners throughout the loft.", MCG_INPUT_PATH);
            }
        }
    }
    return rail.checkHeights(axis);
}

// Publish exact circular edges on the two V boundaries of a closed-U
// rational surface so downstream sketches can reference each complete rim.
TopoDS_Face circularRimWall(const occ::handle<Geom_Surface> &surface, const occ::handle<Geom_Circle> &startRim,
                           const occ::handle<Geom_Circle> &endRim) {
    double u0, u1, v0, v1;
    surface->Bounds(u0, u1, v0, v1);
    const auto face = BRepBuilderAPI_MakeFace(surface, u0, u1, v0, v1, Precision::Confusion()).Face();
    BRep_Builder builder;
    for (TopExp_Explorer edges(face, TopAbs_EDGE); edges.More(); edges.Next()) {
        const auto edge = TopoDS::Edge(edges.Current());
        if (BRep_Tool::IsClosed(edge, face)) { continue; }
        double p0, p1;
        const auto trim = BRep_Tool::CurveOnSurface(edge, face, p0, p1);
        if (!replaceEdgeCurve(builder, edge, trim->Value((p0 + p1) / 2).Y() < (v0 + v1) / 2 ? startRim : endRim, 0, kTwoPi)) {
            return {};
        }
    }
    return face;
}

TopoDS_Face loftEccentricWall(const gp_Ax2 &first, const gp_Ax2 &last, double firstRadius, double lastRadius,
                             const LoftRail *rail = nullptr) {
    // Keep the surface poles and derivatives local. A short loft far from the
    // origin can otherwise make OCCT's adaptive integration chase roundoff.
    const gp_Vec offset(first.Location().XYZ());
    const auto placement = translationLocation(offset);
    const gp_Circ start(gp_Ax2(gp_Pnt(), first.Direction(), first.XDirection()), firstRadius);
    const gp_Circ end(last.Translated(-offset), lastRadius);
    if (!rail && firstRadius == lastRadius) {
        const gp_Vec travel(first.Location(), last.Location());
        const occ::handle<Geom_SurfaceOfLinearExtrusion> wall =
            new Geom_SurfaceOfLinearExtrusion(new Geom_Circle(start), gp_Dir(travel));
        return TopoDS::Face(BRepBuilderAPI_MakeFace(wall, 0, kTwoPi, 0, travel.Magnitude(), Precision::Confusion())
                                .Face().Moved(placement));
    }
    // Convert both circles to the same exact rational parameterization before
    // building the ruled surface. Passing circles directly fits each curve.
    const occ::handle<Geom_Circle> startRim = new Geom_Circle(start), endRim = new Geom_Circle(end);
    const auto rim = GeomConvert::CurveToBSplineCurve(startRim, Convert_QuasiAngular);
    occ::handle<Geom_Surface> surface;
    if (rail) {
        surface = rail->surface(rim, firstRadius, lastRadius);
    } else {
        GeomFill_Generator ruled;
        ruled.AddCurve(rim);
        ruled.AddCurve(GeomConvert::CurveToBSplineCurve(endRim, Convert_QuasiAngular));
        ruled.Perform(Precision::PConfusion());
        surface = ruled.Surface();
    }
    const auto face = circularRimWall(surface, startRim, endRim);
    return face.IsNull() ? TopoDS_Face{} : TopoDS::Face(face.Moved(placement));
}

void tagAnalyticIncidences(MCGShape &shape, const ShapeMap &topology, TopAbs_ShapeEnum kind,
                           const char *role, size_t firstAncestor, size_t pastLastAncestor, size_t minimumAncestors) {
    std::vector<Strings> names(topology.Extent() + 1);
    for (size_t index = firstAncestor; index < pastLastAncestor; ++index) {
        const auto members = mapShapes(shape.tags[index].shape, kind);
        for (int member = 1; member <= members.Extent(); ++member) {
            if (const auto ordinal = topology.FindIndex(members(member))) { names[ordinal].insert(shape.tags[index].key); }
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

void finishAnalyticIncidences(MCGShape &shape, const std::array<ShapeMap, 3> &topology,
                              const std::string &prefix, size_t faceCount) {
    tagAnalyticIncidences(shape, topology[MCG_EDGE], TopAbs_EDGE, (prefix + "-edge").c_str(), 0, faceCount, 2);
    tagAnalyticIncidences(shape, topology[MCG_VERTEX], TopAbs_VERTEX, (prefix + "-vertex").c_str(),
                          faceCount, shape.tags.size(), 2);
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

// A gear or rack sweep preserves the same rim ancestry as a prism. The return
// flank of a herringbone tooth has its own lateral identity. At the center
// ridge, both halves contribute to the same edge or vertex.
struct ProfileWallName { std::string source, lateral; };

void tagSweptProfileIncidences(MCGShape &shape, const std::array<ShapeMap, 3> &topology,
                               const std::vector<ProfileWallName> &walls) {
    auto all = emptyContributions(topology);
    for (const auto kind : {TopAbs_EDGE, TopAbs_VERTEX}) {
        const auto first = mapShapes(shape.tags[0].shape, kind);
        const auto last = mapShapes(shape.tags[1].shape, kind);
        for (size_t i = 0; i < walls.size(); ++i) {
            for (TopExp_Explorer it(shape.tags[i + 2].shape, kind); it.More(); it.Next()) {
                const auto &part = it.Current();
                const auto role = first.Contains(part) ? &Contributions::retained
                                : last.Contains(part) ? &Contributions::modified : &Contributions::generated;
                const auto &name = role == &Contributions::generated ? walls[i].lateral : walls[i].source;
                contribute(all, topology, part, name, role);
            }
        }
    }
    tag(shape.tags, topology, all, true);
}

MCGStatus finishAnalyticBody(const std::vector<AnalyticBoundaryFace> &faces, double expectedVolume,
                             const std::string &operation, const char *seed, MCGShape **out,
                             double rimTolerance = Precision::Confusion(), double volumeTolerance = 1e-6,
                             bool preserveRims = false, std::optional<size_t> cavityFace = std::nullopt,
                             bool singleFaceShells = false, bool preserveMeasuredVolume = false,
                             const std::vector<ProfileWallName> *profileWalls = nullptr) {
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
        shells = mapShapes(sewing.SewedShape(), TopAbs_SHELL);
    }
    if (shells.Extent() != (cavityFace ? 2 : 1)) { return invalid; }
    const auto sewnFace = [&](const TopoDS_Face &source) {
        return !singleFaceShells && sewing.IsModified(source) ? sewing.Modified(source) : TopoDS_Shape(source);
    };
    int outerIndex = 1;
    if (cavityFace && mapShapes(shells(1), TopAbs_FACE).Contains(sewnFace(faces[*cavityFace].face))) { outerIndex = 2; }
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
    auto result = makeResultShape(solid, operation + "/" + seed);
    if (preserveMeasuredVolume) { result->rigidVolume = measured.volume; }
    result->remember(measured);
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
    if (profileWalls) {
        if (profileWalls->size() + 2 != faces.size()) { return invalid; }
        tagSweptProfileIncidences(*result, topology, *profileWalls);
    } else {
        finishAnalyticIncidences(*result, topology, operation, faces.size());
    }
    *out = result.release();
    return status();
}

std::string loftCapKey(const char *seed, const LoftSection &station) { return subshapeKey("history", "loft-cap", {seed, station.id}); }
std::string loftInsideWallKey(const std::string &outside) { return subshapeKey("history", "loft-inner-wall", std::string_view(outside)); }
MCGStatus collapsedLoftOpening(size_t index) {
    return status(MCG_INVALID_INPUT, "Use a thinner wall to keep this loft section open.", MCG_INPUT_AMOUNT, index + 1);
}

gp_Pnt alignedLoftPoint(const LoftSection &station, const SketchPlaneGeometry &basis, MCGPoint2 center, double position) {
    const auto actual = station.pointAt(center);
    return actual.Translated(basis.normal * (position - gp_Vec(basis.origin, actual).Dot(basis.normal)));
}

double loftRectVolume(double w1, double d1, double w2, double d2, double height, double thickness) {
    if (thickness > 0) { return height * thickness * (w1 + d1 + w2 + d2 - 4 * thickness); }
    const double middle = (w1 + w2) * (d1 + d2) / 4;
    return height * (w1 * d1 + 4 * middle + w2 * d2) / 6;
}

double loftRoundVolume(double r1, double r2, double height, double thickness) {
    return thickness > 0 ? kPi * height * thickness * (r1 + r2 - thickness) : kPi * height * (r1 * r1 + r1 * r2 + r2 * r2) / 3;
}

double roundedRectArea(double width, double depth, double radius, double thickness) {
    const double corners = 4 - kPi;
    return thickness > 0 ? thickness * (2 * (width + depth - 2 * thickness) - corners * (2 * radius - thickness))
                         : width * depth - corners * radius * radius;
}

template <typename Loop>
TopoDS_Face loftLoopCap(const gp_Pln &plane, const Loop &outer, const Loop *inner) {
    const auto rim = outer.wire();
    if (rim.IsNull()) { return {}; }
    BRepBuilderAPI_MakeFace cap(plane, rim, true);
    if (!cap.IsDone()) { return {}; }
    if (inner) {
        auto bore = inner->wire();
        if (bore.IsNull()) { return {}; }
        bore.Reverse();
        cap.Add(bore);
    }
    return cap.IsDone() ? cap.Face() : TopoDS_Face{};
}

MCGStatus addLoftCaps(std::vector<AnalyticBoundaryFace> &faces, const TopoDS_Face &start, const TopoDS_Face &end,
                      const char *seed, const std::vector<LoftSection> &stations) {
    if (start.IsNull() || end.IsNull()) {
        return status(MCG_INVALID_SHAPE, "OCCT could not build the cap at this loft section.",
                      MCG_INPUT_PROFILE, start.IsNull() ? 1 : stations.size());
    }
    faces.push_back({start, loftCapKey(seed, stations.front()), 0});
    faces.push_back({end, loftCapKey(seed, stations.back()), 1});
    return status();
}

template <typename MakeInside>
MCGStatus addLoftWallPair(std::vector<AnalyticBoundaryFace> &faces, const TopoDS_Face &outside, MakeInside &&makeInside,
                          const std::string &key, bool hollow, size_t sectionIndex, const char *outsideFailure) {
    if (outside.IsNull()) { return status(MCG_INVALID_SHAPE, outsideFailure, MCG_INPUT_PROFILE, sectionIndex); }
    faces.push_back({outside, key});
    if (hollow) {
        auto inside = makeInside();
        if (inside.IsNull()) {
            return status(MCG_INVALID_SHAPE, "OCCT could not build the inner wall to this loft section.", MCG_INPUT_PROFILE, sectionIndex);
        }
        inside.Reverse();
        faces.push_back({inside, loftInsideWallKey(key)});
    }
    return status();
}

std::array<gp_Pnt, 4> insetLoftCorners(const std::array<gp_Pnt, 4> &corners, double thickness) {
    std::array<gp_Pnt, 4> result;
    for (size_t i = 0; i < corners.size(); ++i) {
        const auto &c = corners[i];
        const gp_Vec next(c, corners[(i + 1) % 4]), prev(c, corners[(i + 3) % 4]);
        result[i] = c.Translated((next.Normalized() + prev.Normalized()) * thickness);
    }
    return result;
}

using LoftRimPair = std::pair<gp_Pnt, gp_Pnt>;

std::optional<LoftRimPair> matchLoftEdge(const std::array<gp_Pnt, 4> &points, const gp_Pnt &a, const gp_Pnt &aNext,
                                          const gp_Pnt &b, const gp_Pnt &bNext) {
    // Use the longer edge for precision on strong tapers.
    const gp_Vec start(a, aNext), end(b, bNext);
    const double fraction = std::clamp(start.SquareMagnitude() >= end.SquareMagnitude()
        ? gp_Vec(a, points.front()).Dot(start) / start.SquareMagnitude()
        : gp_Vec(b, points.back()).Dot(end) / end.SquareMagnitude(), 0.0, 1.0);
    const auto first = a.Translated(start * fraction), last = b.Translated(end * fraction);
    if (points.front().Distance(first) > tolerance || points.back().Distance(last) > tolerance) { return std::nullopt; }
    return LoftRimPair{first, last};
}

MCGStatus placeLoftRail(const std::array<gp_Pnt, 4> &points, const LoftRimPair &rim, const gp_Pnt &a,
                        const gp_Pnt &b, const gp_Vec &axis, LoftRail &rail) {
    const gp_Vec startOffset(rim.first, a), endOffset(rim.second, b);
    rail.centers[0] = a;
    rail.centers[3] = b;
    for (int j : {1, 2}) {
        const double t = j / 3.0;
        rail.centers[j] = points[j].Translated(startOffset * (1 - t) + endOffset * t);
    }
    return rail.checkHeights(axis);
}

template <typename Corners>
MCGStatus straightEdgeLoftRail(const MCGCurve &guide, MCGFrame frame, const Corners &a,
                               const Corners &b, const gp_Vec &axis, LoftRail &rail) {
    std::array<gp_Pnt, 4> points;
    if (const auto checked = loftRailPoints(guide, frame, axis, points); checked.code != MCG_OK) { return checked; }
    for (size_t i = 0; i < a.size(); ++i) {
        const size_t next = (i + 1) % a.size();
        if (const auto rim = matchLoftEdge(points, a[i], a[next], b[i], b[next])) {
            return placeLoftRail(points, *rim, a[0], b[0], axis, rail);
        }
    }
    return status(MCG_INVALID_INPUT, "Join matching corners or the same fraction along corresponding edges.", MCG_INPUT_PATH);
}

TopoDS_Face makeLocalizedBezierFace(const NCollection_Array2<gp_Pnt> &poles, const gp_Pnt &origin) {
    BRepBuilderAPI_MakeFace face(new Geom_BezierSurface(poles), 0, 1, 0, 1, Precision::Confusion());
    return face.IsDone() ? TopoDS::Face(face.Face().Moved(translationLocation(gp_Vec(origin.XYZ())))) : TopoDS_Face{};
}

template <typename Corners>
TopoDS_Face guidedLoftSide(const LoftRail &rail, const Corners &a, const Corners &b, size_t side) {
    // One exact degree-(1,3) patch. The inner loop uses the very same translation as the outside.
    NCollection_Array2<gp_Pnt> poles(1, 2, 1, 4);
    for (int i = 0; i < 2; ++i) {
        const size_t corner = (side + i) % a.size();
        for (int j = 0; j < 4; ++j) { poles(i + 1, j + 1) = rail.pole(a[corner], b[corner], j); }
    }
    return makeLocalizedBezierFace(poles, rail.centers[0]);
}

MCGStatus loftRectangularBody(const std::vector<LoftSection> &stations, double thickness, const char *seed, MCGShape **out,
                              const LoftGuides &guide) {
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
        if (const auto rotated = loftLineBasis(first, true)) { ready = std::max(ready, readRectangles(*rotated)); }
        if (ready == 0) { return status(MCG_UNSUPPORTED_TOPOLOGY, "Draw a closed rectangle with four straight sides.", MCG_INPUT_PROFILE, 1); }
        if (ready < stations.size()) {
            return status(MCG_UNSUPPORTED_TOPOLOGY, "Align the four sides of this rectangle with the first section.", MCG_INPUT_PROFILE, ready + 1);
        }
    }

    std::vector<LoftRail> rails(rectangles.size() - 1);
    if (guide) {
        const auto axis = first.normal * (stations.back().position > 0 ? 1 : -1);
        for (size_t i = 0; i < guide.first.size(); ++i) {
            const auto &a = rectangles[i], &b = rectangles[i + 1];
            const auto checked = guide.paired()
                ? readPairedLoftRails(guide.first[i], guide.opposite[i], guide.frame, axis, PairedGuideEnd(a), PairedGuideEnd(b), thickness, rails[i])
                : straightEdgeLoftRail(guide.first[i], guide.frame, a.corners, b.corners, axis, rails[i]);
            if (checked.code != MCG_OK) { return checked; }
        }
    }
    std::vector<std::array<gp_Pnt, 4>> openings;
    const bool hollow = thickness > 0;
    if (hollow) {
        openings.reserve(rectangles.size());
        for (size_t i = 0; i < rectangles.size(); ++i) {
            if (!loftOpeningFits(std::min(rectangles[i].width, rectangles[i].depth) - 2 * thickness)) { return collapsedLoftOpening(i); }
            openings.push_back(insetLoftCorners(rectangles[i].corners, thickness));
        }
    }
    std::vector<AnalyticBoundaryFace> faces;
    if (const auto caps = addLoftCaps(faces,
            loftQuadrilateral(rectangles.front().corners, hollow ? &openings.front() : nullptr),
            loftQuadrilateral(rectangles.back().corners, hollow ? &openings.back() : nullptr),
            seed, stations); caps.code != MCG_OK) { return caps; }
    const std::array<const char *, 4> roles{"loft-wall-y-low", "loft-wall-x-high", "loft-wall-y-high", "loft-wall-x-low"};
    std::map<std::string, size_t> wallKeyCounts;
    double volume = 0;
    for (size_t index = 1; index < rectangles.size(); ++index) {
        const auto &a = rectangles[index - 1], &b = rectangles[index];
        const auto &rail = rails[index - 1];
        for (size_t side = 0; side < 4; ++side) {
            const auto next = (side + 1) % 4;
            const auto face = guide ? guidedLoftSide(rail, a.corners, b.corners, side)
                                    : loftQuadrilateral({a.corners[side], a.corners[next], b.corners[next], b.corners[side]});
            if (face.IsNull()) {
                return status(MCG_INVALID_SHAPE, "OCCT could not build a ruled wall to this loft section.", MCG_INPUT_PROFILE, index + 1);
            }
            auto key = !a.edges[side].empty() && !b.edges[side].empty()
                ? subshapeKey("history", "loft-wall", {seed, a.edges[side], b.edges[side]})
                : subshapeKey("history", roles[side], std::string_view(seed));
            ++wallKeyCounts[key];
            faces.push_back({face, std::move(key)});
        }
        if (guide) {
            volume += rail.rectangleVolume(a, b, thickness);
        } else {
            volume += loftRectVolume(a.width, a.depth, b.width, b.depth, std::abs(stations[index].position - stations[index - 1].position), thickness);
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
        const size_t station = (index - 2) / 4, side = (index - 2) % 4;
        key = subshapeKey("history", "loft-rectangular-span-wall", {seed, edgeSource(station, side), edgeSource(station + 1, side)});
    }
    if (hollow) {
        const size_t outsideCount = faces.size();
        for (size_t index = 2; index < outsideCount; ++index) {
            const size_t station = (index - 2) / 4, side = (index - 2) % 4, next = (side + 1) % 4;
            const auto &a = openings[station], &b = openings[station + 1];
            auto face = guide ? guidedLoftSide(rails[station], a, b, side)
                              : loftQuadrilateral({a[side], a[next], b[next], b[side]});
            if (face.IsNull()) {
                return status(MCG_INVALID_SHAPE, "OCCT could not build the inner wall to this loft section.", MCG_INPUT_PROFILE, station + 2);
            }
            face.Reverse();
            faces.push_back({face, loftInsideWallKey(faces[index].key)});
        }
    }
    return finishAnalyticBody(faces, volume, "loft", seed, out);
}

// One arc per matching side. Rectangles use side-centered quarters. Regular
// polygons use sectors measured from the first matched vertex direction.
struct LoftTransitionLoop {
    std::optional<LoftRectangle> rectangle;
    gp_Ax2 circle;
    double radius = 0;
    size_t sides = 4;
    std::vector<gp_Pnt> polygon{};

    bool round() const { return !rectangle && polygon.empty(); }
    const gp_Pnt &corner(size_t index) const { return rectangle ? rectangle->corners[index] : polygon[index]; }
    double firstAngle(size_t side) const {
        return sides == 4 ? (2 * static_cast<double>(side) - 3) * kPi / 4 : kTwoPi * side / sides;
    }
    double middleWeight() const { return sides == 4 ? std::sqrt(0.5) : std::cos(kPi / sides); }

    std::array<gp_Pnt, 3> poles(size_t side) const {
        if (!round()) {
            const auto &a = corner(side), &b = corner((side + 1) % sides);
            return {a, a.Translated(gp_Vec(a, b) / 2), b};
        }
        const auto pointAt = [&](double angle, double distance) {
            return circle.Location().Translated(gp_Vec(circle.XDirection()) * (distance * std::cos(angle))
                                                + gp_Vec(circle.YDirection()) * (distance * std::sin(angle)));
        };
        const double angle = firstAngle(side);
        return {pointAt(angle, radius), pointAt(angle + kPi / sides, radius / middleWeight()),
                pointAt(angle + kTwoPi / sides, radius)};
    }

    TopoDS_Edge edge(size_t side, const gp_Vec &offset = {}) const {
        if (!round()) {
            return BRepBuilderAPI_MakeEdge(corner(side).Translated(offset),
                                           corner((side + 1) % sides).Translated(offset)).Edge();
        }
        const double angle = firstAngle(side);
        return BRepBuilderAPI_MakeEdge(gp_Circ(circle.Translated(offset), radius), angle, angle + kTwoPi / sides).Edge();
    }

    TopoDS_Wire wire() const {
        BRepBuilderAPI_MakeWire boundary;
        for (size_t side = 0; side < sides; ++side) { boundary.Add(edge(side)); }
        return boundary.IsDone() ? boundary.Wire() : TopoDS_Wire{};
    }

    double halfSpan(LoftRail::Span span) const {
        if (!polygon.empty()) { return radius * middleWeight(); }
        if (!rectangle) { return radius; }
        return (span == LoftRail::Span::width ? rectangle->width : rectangle->depth) * 0.5;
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

// Interpolate the two rims at unit half-span along the driven axis, then
// apply the cubic span law. Multiplying the linear blend by the cubic gives
// five exact Bernstein poles. Polygon transitions scale in both directions.
// For rectangles the perpendicular coordinate stays linear.
gp_Pnt pairedTransitionPole(const LoftRail &rail, const gp_Pnt &first, const gp_Pnt &last,
                            double a, double b, int j) {
    if (j == 0) { return gp_Pnt(gp_Vec(rail.centers[0], first).XYZ()); }
    if (j == 4) { return gp_Pnt(gp_Vec(rail.centers[0], last).XYZ()); }
    const auto column = [&](int k, const gp_Vec &offset, double scale) {
        const double span = a + (b - a) * (k / 3.0) + rail.halfSpanOffsets[k];
        if (rail.vertexScale) { return gp_Vec(rail.centers[0], rail.centers[k]) + offset * (span / scale); }
        return gp_Vec(rail.centers[0], rail.centers[k]) + offset
             + rail.across * (offset.Dot(rail.across) * (span / scale - 1));
    };
    const double t = j / 4.0;
    return gp_Pnt((column(j, gp_Vec(rail.centers[0], first), a) * (1 - t)
                 + column(j - 1, gp_Vec(rail.centers[3], last), b) * t).XYZ());
}

TopoDS_Face loftTransitionWall(const LoftTransitionLoop &a, const LoftTransitionLoop &b,
                               size_t side, double height, const gp_Dir &normal, const LoftRail *rail = nullptr) {
    if (!a.round() && !b.round()) {
        if (rail) {
            return a.rectangle ? guidedLoftSide(*rail, a.rectangle->corners, b.rectangle->corners, side)
                               : guidedLoftSide(*rail, a.polygon, b.polygon, side);
        }
        const auto next = (side + 1) % a.sides;
        return loftQuadrilateral({a.corner(side), a.corner(next), b.corner(next), b.corner(side)});
    }
    if (!rail && a.round() && b.round()) {
        const auto shift = gp_Vec(a.circle.Location(), b.circle.Location()) - gp_Vec(normal) * height;
        if (shift.Magnitude() <= Precision::Confusion()) {
            const double angle = a.firstAngle(side);
            return loftRoundWall(a.circle, a.radius, b.radius, height, angle, angle + kTwoPi / a.sides);
        }
    }
    const auto start = a.poles(side), end = b.poles(side);
    const gp_Vec offset(rail ? rail->centers[0].XYZ() : start.front().XYZ());
    const bool paired = rail && (rail->vertexScale || (rail->span != LoftRail::Span::radial && (a.rectangle || b.rectangle)));
    const int columns = paired ? 5 : rail ? 4 : 2;
    NCollection_Array2<gp_Pnt> poles(1, 3, 1, columns);
    NCollection_Array2<double> weights(1, 3, 1, columns);
    for (int i = 0; i < 3; ++i) {
        // Identical weights at each column preserve the circular end arcs.
        for (int j = 0; j < columns; ++j) {
            if (paired) {
                poles(i + 1, j + 1) = pairedTransitionPole(*rail, start[i], end[i],
                    a.halfSpan(rail->span), b.halfSpan(rail->span), j);
            } else {
                auto pole = rail ? rail->pole(start[i], end[i], j)
                                 : (j == 0 ? start[i] : end[i]).Translated(-offset);
                if (rail && rail->span == LoftRail::Span::radial && a.round() && b.round()) {
                    // The middle rational pole lies beyond the arc. Scale it with the end poles.
                    pole.Translate(gp_Vec(a.circle.Location(), start[i]) * (rail->halfSpanOffsets[j] / a.radius));
                }
                poles(i + 1, j + 1) = pole;
            }
            weights(i + 1, j + 1) = i == 1 ? a.middleWeight() : 1;
        }
    }
    BRepBuilderAPI_MakeFace wall(new Geom_BezierSurface(poles, weights), 0, 1, 0, 1, Precision::Confusion());
    if (!wall.IsDone()) { return {}; }
    const auto face = wall.Face();
    BRep_Builder builder;
    for (TopExp_Explorer edges(face, TopAbs_EDGE); edges.More(); edges.Next()) {
        const auto edge = TopoDS::Edge(edges.Current());
        double first, last, oldFirst, oldLast;
        const auto trim = BRep_Tool::CurveOnSurface(edge, face, first, last);
        if (trim.IsNull()) { return {}; }
        const auto middle = trim->Value((first + last) / 2);
        // Restore exact planar lines/circles for analytic edge inspection.
        TopoDS_Edge analytic;
        if (middle.Y() < 0.25) { analytic = a.edge(side, -offset); }
        else if (middle.Y() > 0.75) { analytic = b.edge(side, -offset); }
        else if (rail) { continue; } // Keep the longitudinal spline edges.
        else {
            const auto index = middle.X() < 0.5 ? 0 : 2;
            analytic = BRepBuilderAPI_MakeEdge(start[index].Translated(-offset), end[index].Translated(-offset)).Edge();
        }
        auto curve = BRep_Tool::Curve(analytic, first, last);
        const auto old = BRep_Tool::Curve(edge, oldFirst, oldLast);
        if (curve.IsNull() || old.IsNull()) { return {}; }
        if (const auto oldStart = old->Value(oldFirst); oldStart.Distance(curve->Value(last)) < oldStart.Distance(curve->Value(first))) {
            const double reversedFirst = curve->ReversedParameter(last);
            last = curve->ReversedParameter(first); first = reversedFirst;
            curve = curve->Reversed();
        }
        if (!replaceEdgeCurve(builder, edge, curve, first, last)) { return {}; }
    }
    return TopoDS::Face(face.Moved(translationLocation(offset)));
}

double loftTransitionVolume(const LoftTransitionLoop &a, const LoftTransitionLoop &b, double height, double thickness,
                            const LoftRail *rail) {
    if (a.rectangle && b.rectangle) {
        if (rail) { return rail->rectangleVolume(*a.rectangle, *b.rectangle, thickness); }
        return loftRectVolume(a.rectangle->width, a.rectangle->depth, b.rectangle->width, b.rectangle->depth, height, thickness);
    }
    if (!a.rectangle && !b.rectangle) {
        return rail ? rail->volume(a.radius, b.radius, thickness) : loftRoundVolume(a.radius, b.radius, height, thickness);
    }
    const auto &rectangle = a.rectangle ? *a.rectangle : *b.rectangle;
    const double radius = a.rectangle ? b.radius : a.radius, sides = rectangle.width + rectangle.depth;
    // Integrating the mixed area term over four side-centered rational quarters gives this coefficient.
    const double coefficient = std::sqrt(2.0) * (kPi / 4 + 0.5) / 6;
    if (rail && rail->span != LoftRail::Span::radial) {
        const double depth = rail->span == LoftRail::Span::width ? rectangle.depth : rectangle.width;
        const double first = a.halfSpan(rail->span), last = b.halfSpan(rail->span);
        return rail->integrate([&](double t) {
            const double r = a.rectangle ? 1 - t : t, c = 1 - r;
            const double span = first * (1 - t) + last * t + cubicValue(rail->halfSpanOffsets, t);
            // Unit half-span section area scales linearly with the span.
            const auto area = [&](double d, double rad) {
                return r*r * 2*d + r*c * 6 * coefficient * (d + 2*rad) + c*c * kPi * rad;
            };
            const double outer = area(depth, radius);
            if (!thickness) { return span * outer; }
            return thickness * outer + (span - thickness) * area(2 * thickness, thickness);
        });
    }
    if (rail) {
        // Section area is quadratic in the spline parameter, even when height is not.
        const double rectArea = thickness ? 2 * thickness * (sides - 2 * thickness) : rectangle.width * rectangle.depth;
        const double diskArea = kPi * (thickness ? thickness * (2 * radius - thickness) : radius * radius);
        const double cross = 6 * coefficient * (thickness ? thickness * (sides + 4 * (radius - thickness)) : radius * sides);
        return rail->integrate([&](double t) {
            const double r = a.rectangle ? 1 - t : t, c = 1 - r;
            return r*r * rectArea + r*c * cross + c*c * diskArea;
        });
    }
    if (thickness > 0) {
        const double areas = 2 * thickness * (sides - 2 * thickness) + kPi * thickness * (2 * radius - thickness);
        return height * (areas / 3 + coefficient * thickness * (sides + 4 * (radius - thickness)));
    }
    return height * ((rectangle.width * rectangle.depth + kPi * radius * radius) / 3 + coefficient * radius * sides);
}

std::optional<SketchPlaneGeometry> loftTransitionBasis(const LoftSection &section, std::optional<SketchPlaneGeometry> fallback) {
    if (!fallback) { return std::nullopt; }
    const MCGCurve *anchor = nullptr;
    std::string anchorKey;
    for (size_t i = 0; i < section.count; ++i) {
        if (section.curves[i].kind != MCG_LINE) { continue; }
        const auto key = profileKey(section.curves[i]);
        if (!key.empty() && (!anchor || key < anchorKey)) { anchor = &section.curves[i]; anchorKey = key; }
    }
    if (!anchor) { return fallback; }
    const double dx = anchor->end.x - anchor->start.x, dy = anchor->end.y - anchor->start.y;
    if (std::hypot(dx, dy) < Precision::Confusion()) { return std::nullopt; }
    const auto x = (section.x * dx + section.y * dy).Normalized();
    return SketchPlaneGeometry{section.origin, x, section.normal.Crossed(x), section.normal};
}

const LoftSection *earliestLoftSection(const std::vector<LoftSection> &stations, size_t count) {
    const LoftSection *anchor = nullptr;
    for (const auto &station : stations) {
        if (station.count == count && (!anchor || std::strcmp(station.id, anchor->id) < 0)) { anchor = &station; }
    }
    return anchor;
}

MCGStatus mixedLoftRail(const MCGCurve &guide, MCGFrame frame, const LoftTransitionLoop &a,
                        const LoftTransitionLoop &b, const gp_Vec &axis, LoftRail &rail) {
    if (!a.round() && !b.round()) {
        return a.rectangle ? straightEdgeLoftRail(guide, frame, a.rectangle->corners, b.rectangle->corners, axis, rail)
                           : straightEdgeLoftRail(guide, frame, a.polygon, b.polygon, axis, rail);
    }
    if (a.round() && b.round()) {
        return readLoftRail(guide, frame, a.circle, b.circle, a.radius, b.radius, rail);
    }
    std::array<gp_Pnt, 4> points;
    if (const auto checked = loftRailPoints(guide, frame, axis, points); checked.code != MCG_OK) { return checked; }
    const auto &polygon = a.round() ? b : a, &round = a.round() ? a : b;
    const auto &flatHit = a.round() ? points.back() : points.front();
    const auto &roundHit = a.round() ? points.front() : points.back();
    const auto center = round.circle.Location();
    const double chord = (polygon.rectangle ? std::sqrt(2.0) : 2 * std::sin(kPi / polygon.sides)) * round.radius;
    for (size_t i = 0; i < polygon.sides; ++i) {
        const auto &corner = polygon.corner(i);
        const gp_Vec edge(corner, polygon.corner((i + 1) % polygon.sides));
        // The common angular frame avoids magnifying corner roundoff on a
        // small polygon connected to a much larger circular section.
        const double mid = round.firstAngle(i) + kPi / round.sides;
        const auto tangent = polygon.rectangle ? edge.Normalized()
            : gp_Vec(round.circle.YDirection()) * std::cos(mid) - gp_Vec(round.circle.XDirection()) * std::sin(mid);
        // The middle pole of each rational arc projects to its chord midpoint.
        // A matching straight side therefore has the same projected chord fraction.
        const double fraction = std::clamp(edge.Magnitude() >= chord
            ? gp_Vec(corner, flatHit).Dot(tangent) / edge.Magnitude()
            : 0.5 + gp_Vec(center, roundHit).Dot(tangent) / chord, 0.0, 1.0);
        const auto flat = corner.Translated(edge * fraction);
        if (flat.Distance(flatHit) > tolerance) { continue; }
        const double along = (fraction - 0.5) * chord;
        const double outward = std::sqrt(round.radius * round.radius - along * along);
        const auto arc = center.Translated(tangent * along + tangent.Crossed(axis) * outward);
        if (arc.Distance(roundHit) > tolerance) { continue; }
        const LoftRimPair rim = a.round() ? LoftRimPair{arc, flat} : LoftRimPair{flat, arc};
        return placeLoftRail(points, rim, rim.first, rim.second, axis, rail);
    }
    return status(MCG_INVALID_INPUT, polygon.rectangle
                  ? "Join a rectangle side to its matching circle quarter. Try the midpoint of each."
                  : "Join a polygon side to its matching circular arc. Try the midpoint of each.", MCG_INPUT_PATH);
}

MCGStatus readCircleLoftSection(const LoftSection &station, const SketchPlaneGeometry &basis, const gp_Dir &normal,
                                const gp_Dir &x, double position, double thickness, size_t index, gp_Ax2 &circle,
                                double &radius, const char *invalidMessage = "Draw one complete circle for this round loft section.") {
    const auto &curve = *station.curves;
    if (curve.kind != MCG_CIRCLE || !localProfilePoint(curve.center) || !dimension(curve.radius)) {
        return status(MCG_UNSUPPORTED_TOPOLOGY, invalidMessage, MCG_INPUT_PROFILE, index + 1);
    }
    if (thickness > 0 && !loftOpeningFits(curve.radius - thickness)) { return collapsedLoftOpening(index); }
    circle = gp_Ax2(alignedLoftPoint(station, basis, curve.center, position), normal, x);
    radius = curve.radius;
    return status();
}

template <typename KeyFn>
MCGStatus addLoftTransitionSpanWalls(std::vector<AnalyticBoundaryFace> &faces, const LoftTransitionLoop &aOuter,
                                     const LoftTransitionLoop &bOuter, const LoftTransitionLoop &aInner,
                                     const LoftTransitionLoop &bInner, size_t sides, double height, const gp_Dir &normal,
                                     const LoftRail *path, bool hollow, size_t sectionIndex, const char *failure, KeyFn &&wallKey) {
    for (size_t side = 0; side < sides; ++side) {
        if (const auto added = addLoftWallPair(faces, loftTransitionWall(aOuter, bOuter, side, height, normal, path),
                [&] { return loftTransitionWall(aInner, bInner, side, height, normal, path); },
                wallKey(side), hollow, sectionIndex, failure); added.code != MCG_OK) { return added; }
    }
    return status();
}

MCGStatus loftMixedBody(const std::vector<LoftSection> &stations, double thickness, const char *seed, MCGShape **out,
                        const LoftGuides &guide) {
    // Anchor the four side/quarter correspondences to persistent sketch and line IDs.
    const auto *anchor = earliestLoftSection(stations, 4);
    const auto basis = loftTransitionBasis(*anchor, loftLineBasis(*anchor, true));
    if (!basis) {
        return status(MCG_UNSUPPORTED_TOPOLOGY, "Draw a closed rectangle with four straight sides.",
                      MCG_INPUT_PROFILE, static_cast<size_t>(anchor - stations.data()) + 1);
    }
    struct Profile { LoftTransitionLoop outer, inner; double position; };
    std::vector<Profile> profiles;
    const gp_Dir normal(basis->normal), x(basis->x);
    for (size_t i = 0; i < stations.size(); ++i) {
        auto station = stations[i];
        station.position = gp_Vec(basis->origin, station.origin).Dot(basis->normal);
        LoftTransitionLoop outer;
        if (station.count == 4) {
            outer.rectangle = loftRectangle(station, *basis);
            if (!outer.rectangle) {
                return status(MCG_UNSUPPORTED_TOPOLOGY, "Draw a closed rectangle aligned with the other rectangular sections.", MCG_INPUT_PROFILE, i + 1);
            }
            if (thickness > 0 && !loftOpeningFits(std::min(outer.rectangle->width, outer.rectangle->depth) - 2 * thickness)) { return collapsedLoftOpening(i); }
        } else {
            if (const auto check = readCircleLoftSection(station, *basis, normal, x, station.position, thickness, i, outer.circle, outer.radius);
                check.code != MCG_OK) { return check; }
        }
        profiles.push_back({outer, thickness > 0 ? outer.inset(thickness) : LoftTransitionLoop{}, station.position});
    }
    const auto cap = [&](const Profile &p) {
        return loftLoopCap(gp_Pln(p.outer.poles(0).front(), normal), p.outer, thickness > 0 ? &p.inner : nullptr);
    };
    std::vector<AnalyticBoundaryFace> faces;
    if (const auto caps = addLoftCaps(faces, cap(profiles.front()), cap(profiles.back()), seed, stations);
        caps.code != MCG_OK) { return caps; }
    const auto sideSource = [&](size_t i, size_t side) {
        const auto &profile = profiles[i].outer;
        const auto &station = stations[i];
        const std::string name = profile.rectangle ? profile.rectangle->edges[side] : profileKey(*station.curves);
        return subshapeKey("history", profile.rectangle ? "loft-section-edge" : "loft-section-quarter",
                           {"section/" + std::string(station.id), "curve/" + name, "side/" + std::to_string(side)});
    };
    double volume = 0;
    for (size_t i = 1; i < profiles.size(); ++i) {
        const auto &previous = profiles[i - 1], &next = profiles[i];
        const bool ascending = previous.position < next.position;
        const auto &a = ascending ? previous : next, &b = ascending ? next : previous;
        const double height = b.position - a.position;
        LoftRail rail{};
        if (guide.paired()) {
            const auto endpoint = [&](const LoftTransitionLoop &loop) {
                if (loop.rectangle) { return PairedGuideEnd(*loop.rectangle); }
                PairedGuideEnd rim(loop.circle.Location(), loop.radius);
                rim.circular = true;
                rim.axes = std::make_pair(basis->x, basis->y);
                return rim;
            };
            const auto checked = readPairedLoftRails(guide.first[i - 1], guide.opposite[i - 1], guide.frame, basis->normal,
                                                     endpoint(a.outer), endpoint(b.outer), thickness, rail);
            if (checked.code != MCG_OK) { return checked; }
        } else if (guide) {
            const auto checked = mixedLoftRail(guide.first[i - 1], guide.frame, a.outer, b.outer, basis->normal, rail);
            if (checked.code != MCG_OK) { return checked; }
        }
        const auto *path = guide ? &rail : nullptr;
        if (const auto walls = addLoftTransitionSpanWalls(faces, a.outer, b.outer, a.inner, b.inner, 4, height, normal,
                path, thickness > 0, i + 1, "OCCT could not build a ruled wall to this loft section.",
                [&](size_t side) { return subshapeKey("history", "loft-transition-wall", {seed, sideSource(i - 1, side), sideSource(i, side)}); });
            walls.code != MCG_OK) { return walls; }
        volume += loftTransitionVolume(a.outer, b.outer, height, thickness, path);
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

std::optional<RoundedLoftProfile> roundedLoftCircle(const LoftSection &station, const SketchPlaneGeometry &basis) {
    const auto &circle = *station.curves;
    if (circle.kind != MCG_CIRCLE || !localProfilePoint(circle.center) || !dimension(circle.radius)) { return std::nullopt; }
    const double position = gp_Vec(basis.origin, station.origin).Dot(basis.normal), diameter = 2 * circle.radius;
    const auto origin = alignedLoftPoint(station, basis, circle.center, position).Translated(-(basis.x + basis.y) * circle.radius);
    RoundedLoftProfile profile{{{origin, basis.x, basis.y, basis.normal}, diameter, diameter, circle.radius, true}, {}, position};
    const auto curve = profileKey(circle);
    for (size_t slot = 0; slot < profile.sourceKeys.size(); ++slot) {
        profile.sourceKeys[slot] = subshapeKey("history", slot % 2 ? "loft-circle-quarter" : "loft-circle-tangency",
            {"section/" + std::string(station.id), "curve/" + curve, "quadrant/" + std::to_string(slot / 2)});
    }
    return profile;
}

std::optional<RoundedLoftProfile> roundedLoftProfile(const LoftSection &station, const SketchPlaneGeometry &basis) {
    const auto project = [&](MCGPoint2 point) { return basis.project(station.pointAt(point)); };
    double lowX = std::numeric_limits<double>::infinity(), lowY = lowX, highX = -lowX, highY = -lowY;
    double radius = std::numeric_limits<double>::infinity(), maximumRadius = 0;
    size_t lines = 0, arcs = 0;
    for (size_t index = 0; index < station.count; ++index) {
        const auto &curve = station.curves[index];
        if (curve.kind == MCG_LINE && localProfilePoint(curve.start) && localProfilePoint(curve.end)) {
            ++lines;
            for (const auto &point : {project(curve.start), project(curve.end)}) {
                lowX = std::min(lowX, point.X()); lowY = std::min(lowY, point.Y());
                highX = std::max(highX, point.X()); highY = std::max(highY, point.Y());
            }
        } else if (curve.kind == MCG_ARC && localProfilePoint(curve.center) && dimension(curve.radius)
                   && std::isfinite(curve.startAngle) && std::abs(std::abs(curve.sweep) - kPi / 2) <= 1e-6) {
            radius = std::min(radius, curve.radius); maximumRadius = std::max(maximumRadius, curve.radius);
            ++arcs;
        } else { return std::nullopt; }
    }
    const double width = highX - lowX, depth = highY - lowY;
    if (lines != 4 || arcs != 4 || maximumRadius - radius > tolerance || !loftOpeningFits(std::min(width, depth) - 2 * radius)) {
        return std::nullopt;
    }
    const std::array<gp_Pnt2d, 8> tangencies {{
        {lowX + radius, lowY}, {highX - radius, lowY}, {highX, lowY + radius}, {highX, highY - radius},
        {highX - radius, highY}, {lowX + radius, highY}, {lowX, highY - radius}, {lowX, lowY + radius}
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
            return MCGPoint2{curve.center.x + curve.radius * std::cos(angle), curve.center.y + curve.radius * std::sin(angle)};
        };
        const auto start = project(arc ? pointAt(curve.startAngle) : curve.start);
        const auto end = project(arc ? pointAt(curve.startAngle + curve.sweep) : curve.end);
        bool matched = false;
        for (size_t side = 0; side < 4; ++side) {
            const auto slot = 2 * side + (arc ? 1 : 0);
            if ((arc && !near(project(curve.center), centers[side]))
                || !endsMatch(start, end, tangencies[slot], tangencies[(slot + 1) % 8])) { continue; }
            if (present[slot]) { return std::nullopt; }
            const auto entity = profileKey(curve);
            profile.sourceKeys[slot] = subshapeKey("history", "loft-rounded-section-edge",
                {"section/" + std::string(station.id), entity.empty() ? "slot/" + std::to_string(slot) : "curve/" + entity});
            matched = present[slot] = true;
            break;
        }
        if (!matched) { return std::nullopt; }
    }
    return profile;
}

TopoDS_Face roundedLoftCap(const RoundedLoftLoop &outer, const RoundedLoftLoop *inner) {
    return loftLoopCap(gp_Pln(outer.plane.origin, gp_Dir(outer.plane.normal)), outer, inner);
}

MCGStatus roundedLoftRail(const MCGCurve &guide, MCGFrame frame, const RoundedLoftLoop &a,
                          const RoundedLoftLoop &b, const gp_Vec &axis, LoftRail &rail) {
    std::array<gp_Pnt, 4> points;
    if (const auto checked = loftRailPoints(guide, frame, axis, points); checked.code != MCG_OK) { return checked; }
    for (size_t i = 0; i < 4; ++i) {
        const auto first = a.side(i), last = b.side(i);
        if (const auto rim = matchLoftEdge(points, first[0], first[1], last[0], last[1])) {
            return placeLoftRail(points, *rim, a.plane.origin, b.plane.origin, axis, rail);
        }
        // Accept equal angles on corresponding quarter circles, including tangencies.
        const auto ca = a.corner(i).circle.Location(), cb = b.corner(i).circle.Location();
        const auto hit = a.radius >= b.radius ? gp_Vec(ca, points.front()) : gp_Vec(cb, points.back());
        const auto planar = hit - axis * hit.Dot(axis);
        if (planar.Magnitude() <= Precision::Confusion()) { continue; }
        const auto radial = planar.Normalized();
        if (radial.Dot(gp_Vec(ca, first[1])) < -Precision::Confusion()
            || radial.Dot(gp_Vec(ca, a.side((i + 1) % 4)[0])) < -Precision::Confusion()) { continue; }
        const LoftRimPair rim{ca.Translated(radial * a.radius), cb.Translated(radial * b.radius)};
        if (points.front().Distance(rim.first) <= tolerance && points.back().Distance(rim.second) <= tolerance) {
            return placeLoftRail(points, rim, a.plane.origin, b.plane.origin, axis, rail);
        }
    }
    if (a.circular || b.circular) {
        return status(MCG_INVALID_INPUT, "Join a straight side to the circle along its outward normal, or match a corner angle on the circle.", MCG_INPUT_PATH);
    }
    return status(MCG_INVALID_INPUT, "Match the same straight edge fraction or corner angle on both rounded rims.", MCG_INPUT_PATH);
}

MCGStatus loftRoundedBody(const std::vector<LoftSection> &stations, bool hasCircles, double thickness,
                          const char *seed, MCGShape **out, const LoftGuides &guide) {
    const auto *anchor = hasCircles ? earliestLoftSection(stations, 8) : &stations.front();
    auto basis = loftLineBasis(*anchor, false);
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
            if (!loftOpeningFits(std::min({inner.width, inner.depth, inner.radius}))) { return collapsedLoftOpening(index); }
            openings.push_back(inner);
        }
    }
    std::vector<AnalyticBoundaryFace> faces;
    if (const auto caps = addLoftCaps(faces,
            roundedLoftCap(profiles.front().outer, hollow ? &openings.front() : nullptr),
            roundedLoftCap(profiles.back().outer, hollow ? &openings.back() : nullptr),
            seed, stations); caps.code != MCG_OK) { return caps; }
    const gp_Dir normal(basis->normal);
    double volume = 0;
    for (size_t index = 1; index < profiles.size(); ++index) {
        const auto &previous = profiles[index - 1], &next = profiles[index];
        const bool ascending = previous.position < next.position;
        const double height = std::abs(next.position - previous.position);
        LoftRail rail{};
        if (guide) {
            const auto axis = basis->normal * (ascending ? 1 : -1);
            const auto &a = previous.outer, &b = next.outer;
            const auto &span = guide.first[index - 1];
            const auto checked = guide.paired()
                ? readPairedLoftRails(span, guide.opposite[index - 1], guide.frame, axis, {a.plane, a.width, a.depth, a.radius, a.circular},
                                      {b.plane, b.width, b.depth, b.radius, b.circular}, thickness, rail)
                : roundedLoftRail(span, guide.frame, a, b, axis, rail);
            if (checked.code != MCG_OK) { return checked; }
        }
        const auto wall = [&](const RoundedLoftLoop &first, const RoundedLoftLoop &last, size_t slot) -> TopoDS_Face {
            const auto side = slot / 2;
            if (guide) {
                if (slot % 2) { return loftTransitionWall(first.corner(side), last.corner(side), side, height, normal, &rail); }
                // On a round rim both poles at this end coincide. The cubic
                // side tapers to the common point between two quarter arcs.
                return guidedLoftSide(rail, first.side(side), last.side(side), 0);
            }
            const auto &a = ascending ? first : last, &b = ascending ? last : first;
            if (slot % 2) { return loftTransitionWall(a.corner(side), b.corner(side), side, height, normal); }
            const auto firstEdge = a.side(side), lastEdge = b.side(side);
            if (a.circular || b.circular) {
                auto wire = a.circular ? BRepBuilderAPI_MakePolygon(firstEdge[0], lastEdge[1], lastEdge[0], true)
                                       : BRepBuilderAPI_MakePolygon(firstEdge[0], firstEdge[1], lastEdge[0], true);
                if (!wire.IsDone()) { return {}; }
                BRepBuilderAPI_MakeFace face(wire.Wire(), true);
                return face.IsDone() ? face.Face() : TopoDS_Face{};
            }
            return loftQuadrilateral({firstEdge[0], firstEdge[1], lastEdge[1], lastEdge[0]});
        };
        for (size_t slot = 0; slot < previous.sourceKeys.size(); ++slot) {
            if (slot % 2 == 0 && previous.outer.circular && next.outer.circular) { continue; }
            const auto key = subshapeKey("history", "loft-rounded-wall", {seed, previous.sourceKeys[slot], next.sourceKeys[slot]});
            if (const auto added = addLoftWallPair(faces, wall(previous.outer, next.outer, slot),
                    [&] { return wall(openings[index - 1], openings[index], slot); },
                    key, hollow, index + 1, "OCCT could not build a rounded wall to this loft section.");
                added.code != MCG_OK) { return added; }
        }
        const auto &a = previous.outer, &b = next.outer;
        if (guide.paired() && a.circular && b.circular) {
            volume += rail.volume(a.radius, b.radius, thickness);
            continue;
        }
        if (guide) {
            volume += rail.integrate([&](double t) {
                const auto [w, d] = rail.rectangleSize(a, b, t);
                return roundedRectArea(w, d, a.radius * (1 - t) + b.radius * t, thickness);
            });
            continue;
        }
        const double middle = roundedRectArea((a.width + b.width) / 2, (a.depth + b.depth) / 2, (a.radius + b.radius) / 2, thickness);
        volume += height * (roundedRectArea(a.width, a.depth, a.radius, thickness) + 4 * middle
                            + roundedRectArea(b.width, b.depth, b.radius, thickness)) / 6;
    }
    return finishAnalyticBody(faces, volume, "loft", seed, out, tolerance, 1e-6, true);
}

struct ConvexOutline {
    struct Vertex { gp_Pnt2d point; gp_Vec2d inset; };
    std::vector<Vertex> vertices;
    double areaAt(double inset) const { return area - inset * (perimeter - cornerSum * inset); }
    gp_Pnt2d vertex(size_t i, double inset) const {
        return vertices[i].point.Translated(vertices[i].inset * inset);
    }
    double area = 0, perimeter = 0, cornerSum = 0;
    double maxInset = std::numeric_limits<double>::infinity();
};

// Order the authored segments without assuming a start edge or winding. A
// strictly convex loop has every other vertex on the same side of each edge.
std::optional<ConvexOutline> convexOutline(const MCGCurve *curves, size_t count) {
    if (count < 3 || count > 16) { return std::nullopt; }
    std::vector<std::pair<gp_Pnt2d, gp_Pnt2d>> edges;
    for (size_t i = 0; i < count; ++i) {
        const auto &line = curves[i];
        if (line.kind != MCG_LINE || !localProfilePoint(line.start) || !localProfilePoint(line.end)) { return std::nullopt; }
        edges.emplace_back(gp_Pnt2d(line.start.x, line.start.y), gp_Pnt2d(line.end.x, line.end.y));
    }
    std::vector<gp_Pnt2d> vertices{edges.back().first};
    auto current = edges.back().second;
    edges.pop_back();
    while (!edges.empty()) {
        auto match = std::find_if(edges.begin(), edges.end(), [&](const auto &e) {
            return current.Distance(e.first) <= tolerance || current.Distance(e.second) <= tolerance;
        });
        if (match == edges.end()) { return std::nullopt; }
        vertices.push_back(current);
        current = current.Distance(match->first) <= tolerance ? match->second : match->first;
        edges.erase(match);
    }
    if (current.Distance(vertices.front()) > tolerance) { return std::nullopt; }

    ConvexOutline profile;
    std::vector<gp_Vec2d> directions;
    std::vector<double> lengths, corners;
    double winding = 0;
    for (size_t i = 0; i < count; ++i) {
        const auto next = (i + 1) % count;
        const gp_Vec2d edge(vertices[i], vertices[next]);
        const double length = edge.Magnitude();
        if (!loftOpeningFits(length)) { return std::nullopt; }
        lengths.push_back(length);
        directions.push_back(edge / length);
        profile.perimeter += length;
        profile.area += gp_Vec2d(vertices.front(), vertices[i]).Crossed(edge) / 2;
        for (size_t j = 0; j < count; ++j) {
            if (j == i || j == next) { continue; }
            const double distance = directions.back().Crossed(gp_Vec2d(vertices[i], vertices[j]));
            if (winding == 0) { winding = std::copysign(1.0, distance); }
            if (winding * distance <= tolerance) { return std::nullopt; }
        }
    }
    profile.area = std::abs(profile.area);
    // Each vertex trims both neighboring sides by inset * tan(turn / 2).
    // Stop as soon as any one end edge would fall below the modeling limit.
    for (size_t i = 0; i < count; ++i) {
        const auto &a = directions[(i + count - 1) % count], &b = directions[i];
        const double factor = std::tan(std::atan2(std::abs(a.Crossed(b)), a.Dot(b)) / 2);
        corners.push_back(factor);
        profile.cornerSum += factor;
        const auto normal = gp_Vec2d(-b.Y(), b.X()) * winding;
        profile.vertices.push_back({vertices[i], normal + b * factor});
    }
    for (size_t i = 0; i < count; ++i) {
        const auto inset = (lengths[i] - loftMinimumOpening) / (corners[i] + corners[(i + 1) % count]);
        profile.maxInset = std::min(profile.maxInset, inset);
    }
    return profile;
}

struct PolygonLoftRing {
    std::vector<gp_Pnt> corners;
    TopoDS_Wire wire() const {
        BRepBuilderAPI_MakePolygon polygon;
        for (const auto &corner : corners) { polygon.Add(corner); }
        polygon.Close();
        return polygon.IsDone() ? polygon.Wire() : TopoDS_Wire{};
    }
};

struct PolygonLoftProfile {
    gp_Pnt2d center;
    gp_Pnt origin;
    double radius = 0, angle = 0, turn = 0;
    PolygonLoftRing outer, inner;
    std::vector<std::string> keys;
};

// Parallel corresponding edges keep each ruled wall planar. Interpolating
// their signed offsets also preserves the inset throughout a hollow span.
MCGStatus alignConvexLoft(const std::vector<LoftSection> &stations, double thickness,
                          std::vector<PolygonLoftProfile> &profiles) {
    const auto &basis = stations.front();
    const size_t sides = basis.count;
    std::vector<gp_Vec> directions;
    for (size_t i = 0; i < stations.size(); ++i) {
        const auto &station = stations[i];
        const auto outline = convexOutline(station.curves, station.count);
        if (station.count != sides || !outline) {
            return status(MCG_UNSUPPORTED_TOPOLOGY, "Use convex sections with the same number of straight sides.",
                          MCG_INPUT_PROFILE, i + 1);
        }
        if (thickness > 0 && thickness > outline->maxInset + 1e-9) { return collapsedLoftOpening(i); }
        auto &profile = profiles[i];
        const auto point = [&](size_t j, double inset) {
            const auto local = outline->vertex(j, inset);
            return alignedLoftPoint(station, basis, {local.X(), local.Y()}, station.position);
        };
        auto &outer = profile.outer.corners;
        auto &inner = profile.inner.corners;
        for (size_t j = 0; j < sides; ++j) {
            outer.push_back(point(j, 0));
            if (thickness > 0) { inner.push_back(point(j, thickness)); }
        }
        if (gp_Vec(outer[0], outer[1]).Crossed(gp_Vec(outer[1], outer[2])).Dot(basis.normal) < 0) {
            std::reverse(outer.begin(), outer.end());
            std::reverse(inner.begin(), inner.end());
        }
        const auto direction = [&](size_t j) {
            return gp_Vec(outer[j % sides], outer[(j + 1) % sides]).Normalized();
        };
        if (!i) {
            for (size_t j = 0; j < sides; ++j) { directions.push_back(direction(j)); }
            continue;
        }
        size_t shift = 0;
        for (; shift < sides; ++shift) {
            size_t j = 0;
            while (j < sides && (direction(shift + j) - directions[j]).Magnitude() <= 1e-10) { ++j; }
            if (j == sides) { break; }
        }
        if (shift == sides) {
            return status(MCG_UNSUPPORTED_TOPOLOGY, "Keep each polygon side parallel to the matching side in the first section.",
                          MCG_INPUT_PROFILE, i + 1);
        }
        std::rotate(outer.begin(), outer.begin() + shift, outer.end());
        if (!inner.empty()) { std::rotate(inner.begin(), inner.begin() + shift, inner.end()); }
    }
    return status();
}

// Work relative to the first corner so large station offsets cancel before
// multiplying coordinates. A single guide translates all corners equally.
double polygonSpanArea(const PolygonLoftRing &a, const PolygonLoftRing &b, const gp_Vec &normal, double t) {
    const auto offset = [&](size_t i) {
        return gp_Vec(a.corners.front(), a.corners[i]) * (1 - t) + gp_Vec(b.corners.front(), b.corners[i]) * t;
    };
    double area = 0;
    for (size_t i = 2; i < a.corners.size(); ++i) {
        area += offset(i - 1).Crossed(offset(i)).Dot(normal);
    }
    return area * 0.5;
}

// Split the rim at two flats parallel to the guide chord. Corners on
// either side of the split follow their own rail, so the two ends can
// have different slopes or different numbers of facets.
std::optional<PairedGuideEnd> facetedGuideEnd(const PolygonLoftProfile &profile,
                                              const gp_Pnt &left, const gp_Pnt &right,
                                              const gp_Vec &x, const gp_Vec &y) {
    const auto &points = profile.outer.corners;
    const auto &inside = profile.inner.corners;
    const gp_Vec chord(right, left);
    const auto center = right.Translated(chord * 0.5);
    const double width = chord.Dot(x);
    if (width <= tolerance) { return std::nullopt; }
    double minY = 0, maxY = 0, flat = std::numeric_limits<double>::infinity();
    size_t crossings = 0;
    for (size_t i = 0; i < points.size(); ++i) {
        const size_t next = (i + 1) % points.size();
        const gp_Vec v(center, points[i]);
        const double u = v.Dot(x);
        minY = std::min(minY, v.Dot(y));
        maxY = std::max(maxY, v.Dot(y));
        // LoftRail::pole assigns the inset corner to the same moving end.
        if (std::abs(u) <= tolerance || (!inside.empty() && u * gp_Vec(center, inside[i]).Dot(x) <= 0)) {
            return std::nullopt;
        }
        if (u * gp_Vec(center, points[next]).Dot(x) >= 0) { continue; }
        const gp_Vec edge(points[i], points[next]);
        if (std::abs(edge.Dot(y)) > 1e-10 * edge.Magnitude()) { return std::nullopt; }
        ++crossings;
        flat = std::min(flat, edge.Magnitude());
        if (!inside.empty()) { flat = std::min(flat, inside[i].Distance(inside[next])); }
    }
    if (crossings != 2) { return std::nullopt; }
    PairedGuideEnd end(center, width / 2);
    end.axes = std::make_pair(x, y);
    end.halfDepth = (maxY - minY) / 2;
    // Linear interpolation of the two minimum lengths is a lower bound
    // on every flat. Add the same cubic change in width to all of them.
    end.corner = (width - flat) / 2;
    return end;
}

enum class PolygonAlignment { parallel, nearest, convex };

MCGStatus alignPolygonLoft(const std::vector<LoftSection> &stations, double thickness,
                           PolygonAlignment alignment, std::vector<PolygonLoftProfile> &profiles) {
    const auto &basis = stations.front();
    const size_t sides = basis.count;
    const double halfAngle = kPi / sides, cosine = std::cos(halfAngle);
    const bool hollow = thickness > 0;
    profiles.assign(stations.size(), PolygonLoftProfile{});
    double angle = 0;
    std::optional<size_t> collapsed;
    if (alignment == PolygonAlignment::convex) {
        const auto checked = alignConvexLoft(stations, thickness, profiles);
        if (checked.code != MCG_OK) { return checked; }
    } else {
        double largest = 0;
        for (size_t i = 0; i < stations.size(); ++i) {
            const auto &station = stations[i];
            auto &profile = profiles[i];
            if (station.count != sides) {
                return status(MCG_UNSUPPORTED_TOPOLOGY, "Use the same number of sides for all polygon loft sections.", MCG_INPUT_PROFILE, i + 1);
            }
            // Measure the radial vector in the sketch before adding any large
            // frame translation. A remote origin must not resolve a half-step tie.
            const auto first = station.curves[0].start;
            gp_XY sum(0, 0);
            for (size_t j = 0; j < sides; ++j) {
                const auto &edge = station.curves[j];
                if (edge.kind != MCG_LINE || !localProfilePoint(edge.start) || !localProfilePoint(edge.end)) {
                    return status(MCG_UNSUPPORTED_TOPOLOGY, "Draw one regular polygon per loft section.", MCG_INPUT_PROFILE, i + 1);
                }
                sum += gp_XY(first.x - edge.start.x, first.y - edge.start.y);
                sum += gp_XY(first.x - edge.end.x, first.y - edge.end.y);
            }
            const auto local = sum / (2.0 * sides);
            profile.center = basis.project(station.pointAt({first.x - local.X(), first.y - local.Y()}));
            const auto radial = station.x * local.X() + station.y * local.Y();
            const double x = radial.Dot(basis.x), y = radial.Dot(basis.y);
            profile.radius = std::hypot(x, y);
            if (!loftOpeningFits(2 * profile.radius * std::sin(halfAngle))) {
                return status(MCG_INVALID_INPUT, "Keep polygon sides at least 0.001 mm long.", MCG_INPUT_PROFILE, i + 1);
            }
            profile.angle = std::atan2(y, x);
            // Use the widest station for the most precise common angular reference.
            if (profile.radius > largest + tolerance) {
                largest = profile.radius;
                angle = profile.angle;
            }
        }
        for (size_t i = 0; i < stations.size(); ++i) {
            const auto &station = stations[i];
            auto &profile = profiles[i];
            if (alignment == PolygonAlignment::parallel) {
                profile.angle = angle;
            } else if (i) {
                // Reindex about the preceding matched vertex, not the initial one.
                // This preserves cumulative rotation across the atan2 seam.
                const double previous = profiles[i - 1].angle;
                double turn = std::remainder(profile.angle - previous, 2 * halfAngle);
                if (std::abs(turn) <= 1e-12) { turn = 0; }
                if (halfAngle - std::abs(turn) <= 1e-10) { turn = std::copysign(halfAngle, turn); }
                profile.turn = turn;
                profile.angle = previous + turn;
            }
            const double innerRadius = profile.radius - thickness / cosine;
            if (hollow && (!loftOpeningFits(innerRadius * cosine) || !loftOpeningFits(2 * innerRadius * std::sin(halfAngle)))) {
                // Delay this diagnostic until the regular outline matches.
                if (!collapsed) { collapsed = i; }
            }
            profile.origin = basis.pointAt({profile.center.X(), profile.center.Y()}).Translated(basis.normal * station.position);
            for (size_t side = 0; side < sides; ++side) {
                const double theta = profile.angle + 2 * halfAngle * side;
                const auto radial = basis.x * std::cos(theta) + basis.y * std::sin(theta);
                profile.outer.corners.push_back(profile.origin.Translated(radial * profile.radius));
                if (hollow) { profile.inner.corners.push_back(profile.origin.Translated(radial * innerRadius)); }
            }
        }
    }
    for (size_t i = 0; i < stations.size(); ++i) {
        const auto &station = stations[i];
        auto &profile = profiles[i];
        profile.keys.resize(sides);
        for (size_t j = 0; j < sides; ++j) {
            const auto &edge = station.curves[j];
            const auto p = basis.project(station.pointAt(edge.start)), q = basis.project(station.pointAt(edge.end));
            size_t side = 0;
            for (; side < sides; ++side) {
                const auto &points = profile.outer.corners;
                if (profile.keys[side].empty() && endsMatch(p, q, basis.project(points[side]), basis.project(points[(side + 1) % sides]))) {
                    const auto source = profileKey(edge);
                    profile.keys[side] = subshapeKey("history", "loft-polygon-section-edge",
                        {"section/" + std::string(station.id), source.empty() ? "slot/" + std::to_string(side) : "curve/" + source});
                    break;
                }
            }
            if (side == sides) {
                return status(MCG_UNSUPPORTED_TOPOLOGY, alignment == PolygonAlignment::nearest
                              ? "Use matching regular polygons to twist a loft."
                              : "Align the vertices of matching regular polygons without twisting.",
                              MCG_INPUT_PROFILE, i + 1);
            }
        }
    }
    if (collapsed) { return collapsedLoftOpening(*collapsed); }
    return status();
}

MCGStatus regularLoftProfiles(const std::vector<LoftSection> &stations, double thickness, bool allowTwist,
                              std::vector<PolygonLoftProfile> &profiles) {
    const auto parallel = alignPolygonLoft(stations, thickness, PolygonAlignment::parallel, profiles);
    if (!allowTwist || parallel.code != MCG_UNSUPPORTED_TOPOLOGY) { return parallel; }
    return alignPolygonLoft(stations, thickness, PolygonAlignment::nearest, profiles);
}

// The two polygon edges are the end isocurves of a single bilinear patch.
// Each corresponding point travels along a straight line between the rims.
TopoDS_Face twistedLoftSide(const PolygonLoftRing &a, const PolygonLoftRing &b, size_t side, const gp_Pnt &origin) {
    NCollection_Array2<gp_Pnt> poles(1, 2, 1, 2);
    for (int i = 0; i < 2; ++i) {
        const size_t corner = (side + i) % a.corners.size();
        poles(i + 1, 1) = gp_Pnt(gp_Vec(origin, a.corners[corner]).XYZ());
        poles(i + 1, 2) = gp_Pnt(gp_Vec(origin, b.corners[corner]).XYZ());
    }
    return makeLocalizedBezierFace(poles, origin);
}

MCGStatus loftPolygonalBody(const std::vector<LoftSection> &stations, double thickness,
                            const char *seed, MCGShape **out, const LoftGuides &guide, bool unequal = false) {
    const auto &basis = stations.front();
    const size_t sides = basis.count;
    const double halfAngle = kPi / sides, cosine = std::cos(halfAngle);
    const bool hollow = thickness > 0;
    std::vector<PolygonLoftProfile> profiles;
    const auto aligned = unequal ? alignPolygonLoft(stations, thickness, PolygonAlignment::convex, profiles)
                                 : regularLoftProfiles(stations, thickness, !guide && sides <= 16, profiles);
    if (aligned.code != MCG_OK) { return aligned; }
    for (size_t i = 1; i < profiles.size(); ++i) {
        const double turn = std::abs(profiles[i].turn);
        if (turn == halfAngle) {
            return status(MCG_INVALID_INPUT, "Two vertices are equally close. Rotate this section slightly or insert an intermediate section.",
                          MCG_INPUT_PROFILE, i + 1);
        }
        if (hollow && turn > 0) {
            // The inner and outer polygons can rotate at different rates when tapered.
            // Project the interpolated inset onto both neighboring outer side normals.
            // The smaller clearance has the sign of a(1-t)^2 + k*t(1-t) + b*t^2.
            // This stays positive over the entire span iff k > -2*sqrt(a*b).
            const double a = profiles[i - 1].radius, b = profiles[i].radius;
            const double k = (a + b) * std::cos(turn) - std::abs(a - b) * std::sin(turn) * std::tan(halfAngle);
            if (k <= -2 * std::sqrt(a * b) + Precision::Confusion()) {
                return status(MCG_INVALID_INPUT, "Reduce the taper or twist to keep the inner wall inside the loft.",
                              MCG_INPUT_PROFILE, i + 1);
            }
        }
    }
    const auto cap = [&](const PolygonLoftProfile &p) {
        return loftLoopCap(gp_Pln(p.outer.corners.front(), gp_Dir(basis.normal)), p.outer, hollow ? &p.inner : nullptr);
    };
    std::vector<AnalyticBoundaryFace> faces;
    if (const auto caps = addLoftCaps(faces, cap(profiles.front()), cap(profiles.back()), seed, stations);
        caps.code != MCG_OK) { return caps; }
    double volume = 0;
    for (size_t i = 1; i < profiles.size(); ++i) {
        const auto &a = profiles[i - 1], &b = profiles[i];
        LoftRail rail{};
        double firstDepth = 0, lastDepth = 0;
        if (unequal && guide.paired()) {
            const auto axis = basis.normal * (stations.back().position > 0 ? 1 : -1);
            const auto &first = guide.first[i - 1], &other = guide.opposite[i - 1];
            std::array<gp_Pnt, 4> left, right;
            if (auto s = loftRailPoints(first, guide.frame, axis, left); s.code != MCG_OK) { return s; }
            if (auto s = loftRailPoints(other, guide.frame, axis, right); s.code != MCG_OK) { return s; }
            const gp_Vec chord(right.front(), left.front());
            const auto across = chord - axis * chord.Dot(axis);
            if (across.Magnitude() <= tolerance) {
                return status(MCG_INVALID_INPUT, "Choose opposite tips or flat midpoints for the two guides.", MCG_INPUT_PATH);
            }
            const auto x = across.Normalized(), y = axis.Crossed(x);
            const auto start = facetedGuideEnd(a, left.front(), right.front(), x, y);
            const auto end = facetedGuideEnd(b, left.back(), right.back(), x, y);
            if (!start || !end) {
                return status(MCG_INVALID_INPUT, "Keep two flats parallel to the guide chord, one on either side. Both must cross its perpendicular bisector.", MCG_INPUT_PATH);
            }
            const auto &p = a.outer.corners, &q = b.outer.corners;
            bool onLeft = false, onRight = false;
            for (size_t j = 0; j < sides; ++j) {
                const size_t next = (j + 1) % sides;
                if (gp_Vec(start->center, p[j]).Dot(x) * gp_Vec(end->center, q[j]).Dot(x) <= 0) {
                    return status(MCG_INVALID_INPUT, "Keep matching corners on the same side of the guide midpoint.", MCG_INPUT_PATH);
                }
                // A rail must stay on its own end, not on a stretching flat.
                const double here = gp_Vec(start->center, p[j]).Dot(x);
                const double there = gp_Vec(start->center, p[next]).Dot(x);
                if (here > 0 && there > 0 && matchLoftEdge(left, p[j], p[next], q[j], q[next])) { onLeft = true; }
                if (here < 0 && there < 0 && matchLoftEdge(right, p[j], p[next], q[j], q[next])) { onRight = true; }
            }
            if (!onLeft || !onRight) {
                return status(MCG_INVALID_INPUT, "Join matching vertices or the same fraction along corresponding end edges.", MCG_INPUT_PATH);
            }
            const auto checked = readPairedLoftRails(first, other, guide.frame, axis, *start, *end, thickness, rail);
            if (checked.code != MCG_OK) { return checked; }
            firstDepth = 2 * start->halfDepth;
            lastDepth = 2 * end->halfDepth;
        } else if (guide) {
            const auto axis = basis.normal * (stations.back().position > 0 ? 1 : -1);
            const PolygonGuide polygon{sides, a.angle, basis};
            const auto &span = guide.first[i - 1];
            const auto checked = guide.paired()
                ? readPairedLoftRails(span, guide.opposite[i - 1], guide.frame, axis, {a.origin, a.radius * cosine},
                                      {b.origin, b.radius * cosine}, thickness, rail, &polygon)
                : straightEdgeLoftRail(span, guide.frame, a.outer.corners, b.outer.corners, axis, rail);
            if (checked.code != MCG_OK) { return checked; }
        }
        for (size_t side = 0; side < sides; ++side) {
            const auto wall = [&](const PolygonLoftRing &start, const PolygonLoftRing &end) {
                if (guide) { return guidedLoftSide(rail, start.corners, end.corners, side); }
                if (b.turn != 0) { return twistedLoftSide(start, end, side, a.origin); }
                const auto next = (side + 1) % sides;
                return loftQuadrilateral({start.corners[side], start.corners[next], end.corners[next], end.corners[side]});
            };
            const auto key = subshapeKey("history", "loft-polygon-wall", {seed, a.keys[side], b.keys[side]});
            if (const auto result = addLoftWallPair(faces, wall(a.outer, b.outer), [&] { return wall(a.inner, b.inner); },
                                                    key, hollow, i + 1, "OCCT could not build the polygon loft wall.");
                result.code != MCG_OK) { return result; }
        }
        const double height = std::abs(stations[i].position - stations[i - 1].position);
        if (unequal || b.turn != 0) {
            const auto area = [&](double t) {
                // Paired guides add a strip between the two moving ends.
                // Only two wall thicknesses of that strip survive in a duct.
                const double depth = hollow ? 2 * thickness : firstDepth * (1 - t) + lastDepth * t;
                return polygonSpanArea(a.outer, b.outer, basis.normal, t)
                    - (hollow ? polygonSpanArea(a.inner, b.inner, basis.normal, t) : 0)
                    + 2 * cubicValue(rail.halfSpanOffsets, t) * depth;
            };
            // Without the guides each side changes linearly, so the area is quadratic.
            volume += guide ? rail.integrate(area) : height * (area(0) + 4 * area(0.5) + area(1)) / 6;
            continue;
        }
        const double x = a.radius * cosine, y = b.radius * cosine;
        if (guide) {
            volume += rail.integrate([&](double t) {
                const double apothem = x * (1 - t) + y * t + cubicValue(rail.halfSpanOffsets, t);
                return sides * std::tan(halfAngle) * (hollow ? thickness * (2 * apothem - thickness) : apothem * apothem);
            });
            continue;
        }
        volume += height * sides * std::tan(halfAngle)
            * (hollow ? thickness * (x + y - thickness) : (x * x + x * y + y * y) / 3);
    }
    return finishAnalyticBody(faces, volume, "loft", seed, out);
}

struct PolygonCircleStation {
    LoftTransitionLoop outer, inner;
    double position;
    std::vector<std::string> keys;
};

// The inspector and the solid builder share this fit. Keep original section
// numbers when validating polygon alignment across intervening circles.
MCGStatus readPolygonCircleLoft(const std::vector<LoftSection> &stations, double thickness,
                                std::vector<PolygonCircleStation> &result) {
    std::vector<LoftSection> polygons;
    std::vector<size_t> indices;
    for (size_t i = 0; i < stations.size(); ++i) {
        if (stations[i].count == 1) { continue; }
        indices.push_back(i);
        polygons.push_back(stations[i]);
        polygons.back().position = gp_Vec(polygons.front().origin, stations[i].origin).Dot(polygons.front().normal);
    }
    const auto &basis = polygons.front();
    const auto sides = basis.count;
    std::vector<PolygonLoftProfile> fitted;
    auto aligned = alignPolygonLoft(polygons, thickness, PolygonAlignment::parallel, fitted);
    if (aligned.code != MCG_OK) {
        if (aligned.inputNumber) { aligned.inputNumber = indices[aligned.inputNumber - 1] + 1; }
        return aligned;
    }
    const auto angle = fitted.front().angle;
    const gp_Dir normal(basis.normal), seam(basis.x * std::cos(angle) + basis.y * std::sin(angle));
    // Anchor circular sectors to persistent polygon edges, independent of
    // winding, source edge order, or which end the loft starts from.
    const auto &anchor = fitted[earliestLoftSection(polygons, sides) - polygons.data()].keys;
    size_t next = 0;
    result.reserve(stations.size());
    for (size_t i = 0; i < stations.size(); ++i) {
        const auto &station = stations[i];
        PolygonCircleStation p;
        p.position = gp_Vec(basis.origin, station.origin).Dot(basis.normal);
        p.outer.sides = p.inner.sides = sides;
        if (station.count == 1) {
            if (const auto check = readCircleLoftSection(station, basis, normal, seam, p.position, thickness, i, p.outer.circle, p.outer.radius);
                check.code != MCG_OK) { return check; }
            p.inner.radius = p.outer.radius - thickness;
            for (const auto &key : anchor) {
                p.keys.push_back(subshapeKey("history", "loft-polygon-sector",
                    {"section/" + std::string(station.id), "curve/" + profileKey(*station.curves), key}));
            }
        } else {
            const auto &polygon = fitted[next++];
            p.outer.circle = gp_Ax2(polygon.origin, normal, seam);
            p.outer.radius = polygon.radius;
            p.inner.radius = polygon.radius - thickness / std::cos(kPi / sides);
            p.outer.polygon = polygon.outer.corners;
            p.inner.polygon = polygon.inner.corners;
            p.keys = polygon.keys;
        }
        p.inner.circle = p.outer.circle;
        result.push_back(std::move(p));
    }
    return status();
}

MCGStatus loftPolygonCircleBody(const std::vector<LoftSection> &stations, double thickness,
                                const char *seed, MCGShape **out, const LoftGuides &guide) {
    std::vector<PolygonCircleStation> profiles;
    if (const auto fit = readPolygonCircleLoft(stations, thickness, profiles); fit.code != MCG_OK) { return fit; }
    const bool hollow = thickness > 0;
    const auto sides = profiles.front().outer.sides;
    if (guide.paired() && sides % 2) {
        return status(MCG_UNSUPPORTED_TOPOLOGY, "Use one guide for odd-sided polygon-to-circle lofts. Two guides need opposite flats.", MCG_INPUT_PATH);
    }
    const auto &frame = profiles.front().outer.circle;
    const auto normal = frame.Direction();
    const SketchPlaneGeometry basis{frame.Location(), frame.XDirection(), frame.YDirection(), normal};
    const PolygonGuide midpoints{sides, 0, basis, true};
    const auto cap = [&](const PolygonCircleStation &p) {
        return loftLoopCap(gp_Pln(p.outer.circle.Location(), normal), p.outer, hollow ? &p.inner : nullptr);
    };
    std::vector<AnalyticBoundaryFace> faces;
    if (const auto caps = addLoftCaps(faces, cap(profiles.front()), cap(profiles.back()), seed, stations);
        caps.code != MCG_OK) { return caps; }
    const double half = kPi / sides, factor = sides * std::sin(half) * std::cos(half);
    double volume = 0;
    for (size_t i = 1; i < profiles.size(); ++i) {
        const auto &previous = profiles[i - 1], &next = profiles[i];
        const bool ascending = previous.position < next.position;
        const auto &a = ascending ? previous : next, &b = ascending ? next : previous;
        const double height = b.position - a.position;
        LoftRail rail{};
        const double start = a.outer.halfSpan(LoftRail::Span::radial), end = b.outer.halfSpan(LoftRail::Span::radial);
        if (guide.paired()) {
            const auto checked = readPairedLoftRails(guide.first[i - 1], guide.opposite[i - 1], guide.frame, gp_Vec(normal),
                {a.outer.circle.Location(), start}, {b.outer.circle.Location(), end}, thickness, rail,
                a.outer.round() && b.outer.round() ? nullptr : &midpoints);
            if (checked.code != MCG_OK) { return checked; }
        } else if (guide) {
            const auto checked = mixedLoftRail(guide.first[i - 1], guide.frame, a.outer, b.outer, gp_Vec(normal), rail);
            if (checked.code != MCG_OK) { return checked; }
        }
        const auto *path = guide ? &rail : nullptr;
        if (const auto walls = addLoftTransitionSpanWalls(faces, a.outer, b.outer, a.inner, b.inner, sides, height, normal,
                path, hollow, i + 1, "OCCT could not build the polygon-to-circle wall.",
                [&](size_t side) { return subshapeKey("history", "loft-polygon-wall", {seed, a.keys[side], b.keys[side]}); });
            walls.code != MCG_OK) { return walls; }
        // At unit radius the straight rim is the arc projected onto its
        // chord. The mixed area coefficient is the sum of the unit areas.
        // Integrate the quadratic and difference products before scaling.
        const double f = a.outer.round() ? kPi : factor, g = b.outer.round() ? kPi : factor;
        const double r = a.outer.radius, s = b.outer.radius;
        if (guide.paired()) {
            // Blend at unit apothem (unit radius at a round station), then
            // scale by the actual span. The inset follows the same shape.
            volume += rail.integrate([&](double t) {
                const double u = (1 - t) * (r / start), v = t * (s / end);
                const double shape = (f * u + g * v) * (u + v);
                const double span = (1 - t) * start + t * end + cubicValue(rail.halfSpanOffsets, t);
                return shape * (hollow ? thickness * (2 * span - thickness) : span * span);
            });
            continue;
        }
        const double x = hollow ? a.inner.radius : 0, y = hollow ? b.inner.radius : 0;
        const double first = f * (r - x) * (r + x), last = g * (s - y) * (s + y);
        const double mixed = (f + g) * ((r - x) * s + x * (s - y));
        // A single rail translates each section and supplies its cubic height law.
        volume += guide ? rail.integrate([&](double t) {
            const double u = 1 - t;
            return first * u * u + mixed * u * t + last * t * t;
        }) : height / 6 * (2 * first + mixed + 2 * last);
    }
    return finishAnalyticBody(faces, volume, "loft", seed, out, tolerance, 1e-6, true);
}

struct LoftInputs {
    std::vector<LoftSection> stations;
    bool hasRectangles = false, hasCircles = false, hasRounded = false, hasPolygons = false;

    MCGStatus read(const MCGCurve *curves, size_t curveCount, const MCGLoftSection *sections, size_t sectionCount) {
        if (!curves || !sections || sectionCount < 2 || sectionCount > 8) {
            return status(MCG_MISSING_INPUT, "Choose 2–8 sketch sections for Loft.", MCG_INPUT_PROFILE);
        }
        Strings ids;
        size_t consumed = 0;
        stations.reserve(sectionCount);
        for (size_t i = 0; i < sectionCount; ++i) {
            const auto &input = sections[i];
            if (!input.id || !*input.id || !ids.insert(input.id).second) {
                return status(MCG_INVALID_INPUT, "Choose a distinct sketch for each loft section.", MCG_INPUT_PROFILE, i + 1);
            }
            if ((input.count != 1 && (input.count < 3 || input.count > 32)) || input.count > curveCount - consumed) {
                return status(MCG_UNSUPPORTED_TOPOLOGY, "Use one circle, rectangle, rounded rectangle, or convex polygon per loft section.",
                              MCG_INPUT_PROFILE, i + 1);
            }
            const bool polygon = input.count != 1 && input.count != 4 && (input.count != 8 ||
                std::all_of(curves + consumed, curves + consumed + input.count, [](const MCGCurve &edge) { return edge.kind == MCG_LINE; }));
            if ((polygon && (hasRectangles || hasRounded)) || (hasPolygons && !polygon && input.count != 1)) {
                return status(MCG_UNSUPPORTED_TOPOLOGY, "Use matching polygons or circles throughout this loft.", MCG_INPUT_PROFILE, i + 1);
            }
            hasPolygons |= polygon;
            if ((input.count == 8 && hasRectangles) || (input.count == 4 && hasRounded)) {
                return status(MCG_UNSUPPORTED_TOPOLOGY, "Use either sharp or rounded rectangles throughout this loft.",
                              MCG_INPUT_PROFILE, i + 1);
            }
            hasRectangles |= input.count == 4;
            hasCircles |= input.count == 1;
            hasRounded |= input.count == 8 && !polygon;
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
                    return status(MCG_INVALID_INPUT, "Space neighboring loft planes at least 0.001 mm apart.", MCG_INPUT_PROFILE, i + 1);
                }
                if (i > 1 && (step > 0) != (stations[1].position > 0)) {
                    return status(MCG_INVALID_INPUT, "Order loft sections consecutively from the first plane to the last.", MCG_INPUT_PROFILE, i + 1);
                }
            }
            stations.push_back(station);
            consumed += input.count;
        }
        if (consumed != curveCount) { return status(MCG_INVALID_INPUT, "Each loft profile must belong to a section.", MCG_INPUT_PROFILE); }
        return status();
    }
};

MCGStatus loftSections(const MCGCurve *curves, size_t curveCount, const MCGLoftSection *sections,
                       size_t sectionCount, std::optional<double> requestedThickness, const char *seed, MCGShape **out,
                       const MCGCurve *guide = nullptr, MCGFrame guideFrame = {}, size_t guideCount = 0) {
    if (const auto r = initOut(out, "A solid output is required."); r.code != MCG_OK) { return r; }
    if (requestedThickness && !dimension(*requestedThickness)) {
        return status(MCG_INVALID_INPUT, "Enter a loft wall thickness from 0.001 to 100,000 mm.", MCG_INPUT_AMOUNT);
    }
    if (!seed || !*seed) { return status(MCG_INVALID_INPUT, "A valid loft feature identifier is required."); }
    return guarded([&] {
        LoftInputs inputs;
        if (auto s = inputs.read(curves, curveCount, sections, sectionCount); s.code != MCG_OK) { return s; }
        const auto &[stations, hasRectangles, hasCircles, hasRounded, hasPolygons] = inputs;
        const double thickness = requestedThickness.value_or(0);
        LoftGuides rails{guideFrame, {}, {}};
        if (guide) {
            const auto split = collectLoftGuides(guide, guideCount, stations, rails);
            if (split.code != MCG_OK) { return split; }
        }
        if (hasPolygons && hasCircles) { return loftPolygonCircleBody(stations, thickness, seed, out, rails); }
        if (hasPolygons || (hasRectangles && !hasCircles && !hasRounded)) {
            const auto result = hasPolygons ? loftPolygonalBody(stations, thickness, seed, out, rails)
                                            : loftRectangularBody(stations, thickness, seed, out, rails);
            const auto sides = stations.front().count;
            if (sides > 16 || (rails.paired() && sides < 4)
                || result.code != MCG_UNSUPPORTED_TOPOLOGY || result.input != MCG_INPUT_PROFILE) { return result; }
            if (hasRectangles && !rails) {
                // Keep the original rectangle path and keys for parallel sides.
                // Only regular squares may turn between stations.
                const auto square = loftPolygonalBody(stations, thickness, seed, out, rails);
                if (square.code != MCG_UNSUPPORTED_TOPOLOGY || square.input != MCG_INPUT_PROFILE) { return square; }
            }
            return loftPolygonalBody(stations, thickness, seed, out, rails, true);
        }
        if (hasRounded) { return loftRoundedBody(stations, hasCircles, thickness, seed, out, rails); }
        if (hasRectangles && hasCircles) { return loftMixedBody(stations, thickness, seed, out, rails); }
        const auto &first = stations.front(), &last = stations.back();
        const auto startKey = loftCapKey(seed, first);
        const auto endKey = loftCapKey(seed, last);
        std::vector<AnalyticBoundaryFace> faces;
        const gp_Dir direction(first.normal * (last.position > 0 ? 1 : -1));
        const gp_Dir seam(first.x);
        std::vector<gp_Ax2> circles;
        circles.reserve(stations.size());
        for (size_t i = 0; i < stations.size(); ++i) {
            gp_Ax2 circle; double radius = 0;
            // Align near-parallel input frames so matching rim angles share the same generator direction.
            if (const auto check = readCircleLoftSection(stations[i], first, direction, seam, stations[i].position,
                    requestedThickness ? thickness : 0, i, circle, radius, "Draw one complete circle for each round loft section.");
                check.code != MCG_OK) { return check; }
            circles.push_back(circle);
        }
        double volume = 0;
        for (size_t i = 1; i < stations.size(); ++i) {
            const auto &previous = stations[i - 1], &next = stations[i];
            const double a = previous.curves->radius, b = next.curves->radius, height = std::abs(next.position - previous.position);
            const auto &start = circles[i - 1], &end = circles[i];
            const bool straight = (gp_Vec(start.Location(), end.Location()) - gp_Vec(direction) * height).Magnitude() <= Precision::Confusion();
            LoftRail rail{};
            if (guide) {
                const auto checked = rails.paired()
                    ? readPairedLoftRails(rails.first[i - 1], rails.opposite[i - 1], guideFrame, gp_Vec(direction), {start.Location(), a},
                                          {end.Location(), b}, thickness, rail)
                    : readLoftRail(rails.first[i - 1], guideFrame, start, end, a, b, rail);
                if (checked.code != MCG_OK && sectionCount > 2 && !rails.paired()) {
                    return status(MCG_INVALID_INPUT, "Pass the guide through every circular rim at the same angular position.", MCG_INPUT_PATH);
                }
                if (checked.code != MCG_OK) { return checked; }
            }
            const auto makeWall = [&](double r0, double r1) {
                if (guide) { return loftEccentricWall(start, end, r0, r1, &rail); }
                return straight ? loftRoundWall(start, r0, r1, height) : loftEccentricWall(start, end, r0, r1);
            };
            const auto wallKey = subshapeKey("history", "loft-wall", {seed, previous.id, next.id});
            if (const auto added = addLoftWallPair(faces, makeWall(a, b),
                    [&] { return makeWall(a - thickness, b - thickness); },
                    wallKey, requestedThickness.has_value(), i + 1,
                    "OCCT could not build a ruled wall between these loft sections.");
                added.code != MCG_OK) { return added; }
            volume += guide ? rail.volume(a, b, thickness) : loftRoundVolume(a, b, height, thickness);
            if (i == 1) { faces.push_back({roundSectionCap(start, a, requestedThickness ? a - thickness : 0), startKey, 0}); }
            if (i == stations.size() - 1) { faces.push_back({roundSectionCap(end, b, requestedThickness ? b - thickness : 0), endKey, 1}); }
        }
        return finishAnalyticBody(faces, volume, "loft", seed, out);
    });
}
}

size_t mcg_polygon_circle_loft_sides(const MCGCurve *curves, size_t curveCount,
                                     const MCGLoftSection *sections, size_t sectionCount) try {
    LoftInputs inputs;
    if (inputs.read(curves, curveCount, sections, sectionCount).code != MCG_OK
        || !inputs.hasPolygons || !inputs.hasCircles) { return 0; }
    std::vector<PolygonCircleStation> profiles;
    return readPolygonCircleLoft(inputs.stations, 0, profiles).code == MCG_OK ? profiles.front().outer.sides : 0;
} catch (...) {
    return 0;
}

MCGStatus mcg_regular_loft_turns(const MCGCurve *curves, size_t curveCount, const MCGLoftSection *sections,
                                 size_t sectionCount, double *turns, size_t turnCount) {
    return guarded([&] {
        LoftInputs inputs;
        if (auto s = inputs.read(curves, curveCount, sections, sectionCount); s.code != MCG_OK) { return s; }
        if (!turns || turnCount != sectionCount - 1) {
            return status(MCG_INVALID_INPUT, "Provide one turn per loft span.");
        }
        if (inputs.hasCircles || inputs.hasRounded || inputs.stations.front().count > 16) {
            return status(MCG_UNSUPPORTED_TOPOLOGY, "Use regular polygons with 3–16 sides.", MCG_INPUT_PROFILE);
        }
        std::vector<PolygonLoftProfile> profiles;
        const auto checked = regularLoftProfiles(inputs.stations, 0, true, profiles);
        if (checked.code != MCG_OK) { return checked; }
        for (size_t i = 1; i < profiles.size(); ++i) { turns[i - 1] = profiles[i].turn; }
        return status();
    });
}

MCGStatus mcg_loft(const MCGCurve *curves, size_t curveCount, const MCGLoftSection *sections,
                   size_t sectionCount, const char *seed, MCGShape **out) {
    return loftSections(curves, curveCount, sections, sectionCount, std::nullopt, seed, out);
}
MCGStatus mcg_loft_guides(const MCGCurve *curves, size_t curveCount, const MCGLoftSection *sections,
                          size_t sectionCount, const MCGCurve *guides, size_t guideCount, MCGFrame frame,
                          double thickness, const char *seed, MCGShape **out) {
    if (!guides) {
        if (out) { *out = nullptr; }
        return status(MCG_MISSING_INPUT, "Choose a guide sketch.", MCG_INPUT_PATH);
    }
    return loftSections(curves, curveCount, sections, sectionCount,
                        thickness ? std::optional<double>(thickness) : std::nullopt, seed, out, guides, frame, guideCount);
}
MCGStatus mcg_loft_hollow(const MCGCurve *curves, size_t curveCount, const MCGLoftSection *sections,
                          size_t sectionCount, double wallThickness, const char *seed, MCGShape **out) {
    return loftSections(curves, curveCount, sections, sectionCount, wallThickness, seed, out);
}

namespace {
// Two-point Hermite interpolant of exp(i * twist * v) in Bernstein form.
// Match m derivatives (including value) at each rim. The relative position
// error is bounded by (|twist|/2)^(2m)/(2m)! since v(1-v) <= 1/4. Even
// at a quarter turn degree 13 suffices for less than 1e-9 mm on a gear.
std::vector<gp_XY> gearRotationPoles(double twist) {
    int m = 3;
    double bound = std::pow(twist / 2, 6) / 720;
    while (bound > 1e-12 && m < 7) {
        bound *= twist * twist / (4 * (2 * m + 1) * (2 * m + 2));
        ++m;
    }
    const int n = 2 * m - 1;
    const double c = std::cos(twist), s = std::sin(twist);
    std::vector<gp_XY> poles(n + 1);
    for (int i = 0; i < m; ++i) {
        gp_XY term(1, 0), sum = term;
        for (int k = 1; k <= i; ++k) {
            term = gp_XY(-term.Y(), term.X()) * (twist * (i - k + 1) / (k * (n - k + 1)));
            sum += term;
        }
        poles[i] = sum;
        poles[n - i] = gp_XY(c * sum.X() + s * sum.Y(), s * sum.X() - c * sum.Y());
    }
    return poles;
}

// A separated pair of tooth outlines stays separated throughout the shared
// axial span if every pair of side walls can be excluded. Keep only an outer
// cover of the native section. No display mesh or nominal pitch is involved.
using ToothProfile = MCGShape::ToothProfile;
static_assert(ToothProfile::padding >= ToothProfile::chordError + 10*tolerance);

std::shared_ptr<const ToothProfile> toothProfile(const MCGCurve *curves, const Loop &loop, double width,
                                                  double twist, bool ring, bool returning, double circularRadius) {
    if (BRepClass_FaceClassifier(loop.region, gp_Pnt2d(0,0), tolerance).State() != TopAbs_IN) { return {}; }
    auto result = std::make_shared<ToothProfile>();
    result->width = width;
    result->twist = twist;
    result->ring = ring;
    result->circularRadius = circularRadius;
    result->returning = returning;
    result->inner = kEnvelopeLimit;
    result->outer = 0;
    for (const auto index : loop.curveIndices) {
        const auto &c = curves[index];
        const gp_XY p(c.start.x, c.start.y), q(c.end.x, c.end.y);
        const gp_XY a(c.control1.x, c.control1.y), b(c.control2.x, c.control2.y);
        // Linear interpolation on a span h misses a curve by at most
        // h² max|C''|/8. A cubic's second derivative is linear.
        double curvature = 0;
        if (c.kind == MCG_ARC) { curvature = c.radius * c.sweep * c.sweep; }
        if (c.kind == MCG_SPLINE) {
            curvature = 6 * std::max((p - a * 2 + b).Modulus(), (a - b * 2 + q).Modulus());
        }
        const int n = std::max(1, int(std::ceil(std::sqrt(curvature / (8 * ToothProfile::chordError)))));
        if (result->boundary.size() + n > 8192) { return {}; }
        const auto sample = [&](double t) {
            if (c.kind == MCG_ARC) {
                const double angle = c.startAngle + c.sweep * t;
                return gp_XY(std::cos(angle), std::sin(angle)) * c.radius;
            }
            if (c.kind == MCG_LINE) { return t == 0 ? p : q; }
            const double u = 1 - t;
            return p*(u*u*u) + a*(3*u*u*t) + b*(3*u*t*t) + q*(t*t*t);
        };
        auto start = sample(0);
        for (int j = 1; j <= n; ++j) {
            const auto end = sample(double(j) / n);
            const auto edge = end - start;
            if (!(edge.SquareModulus() > 0)) { return {}; }
            const double t = std::clamp(-start.Dot(edge) / edge.SquareModulus(), 0., 1.);
            result->inner = std::min(result->inner, (start + edge*t).Modulus());
            result->outer = std::max(result->outer, std::max(start.Modulus(), end.Modulus()));
            result->boundary.push_back({start, end});
            start = end;
        }
    }
    return result;
}

void placeGear(const MCGShape &source, const gp_Trsf &transform, MCGShape &result) {
    if (source.gear && source.gear->source.IsEqual(source.solid)) {
        result.gear = MCGShape::Gear{source.gear->profile, transform * source.gear->placement, result.solid};
    }
}

// At fractional depth t the complex scale is s^(1+i*lambda) with
// s=1+(endScale-1)t. This gives a constant spiral angle along the cone.
// Expand at mid-width, where the normalized radius variation is <= 1/4.
// Convert to Bernstein form by Horner multiplication by 2t-1.
std::vector<gp_XY> bevelPoles(double twist, double endScale) {
    if (twist == 0) {
        // Keep a degree-six patch so trimmed walls take the same verified
        // Gaussian integration path after STEP export and reimport.
        std::vector<gp_XY> result;
        for (int i = 0; i <= 6; ++i) { result.emplace_back(1 + (endScale - 1) * i / 6, 0); }
        return result;
    }
    using Complex = std::complex<double>;
    constexpr int degree = 20;
    const Complex exponent(1, twist / std::log(endScale));
    const double mid = (1 + endScale) / 2;
    const double ratio = (endScale - 1) / (2 * mid);
    std::array<Complex, degree+1> terms{}, poles{};
    terms[0] = std::pow(mid, exponent);
    for (int i = 1; i <= degree; ++i) {
        terms[i] = terms[i-1] * (exponent - double(i - 1)) * (ratio / i);
    }
    poles[0] = terms[degree];
    for (int n = 1; n <= degree; ++n) {
        for (int i = n; i >= 0; --i) {
            const Complex right = i == 0 ? Complex{} : double(i) * poles[i-1];
            poles[i] = terms[degree-n] + (right - double(n-i) * poles[i]) / double(n);
        }
    }
    poles.front() = 1;
    poles.back() = std::polar(endScale, twist);
    std::vector<gp_XY> result;
    result.reserve(poles.size());
    for (const auto &p : poles) { result.emplace_back(p.real(), p.imag()); }
    return result;
}

TopoDS_Face gearWall(const MCGCurve &edge, const std::vector<gp_XY> &rotation, double z0, double z1, double twist, double initial, double scale) {
    if (edge.kind == MCG_CIRCLE) {
        return BRepBuilderAPI_MakeFace(gp_Cylinder(gp_Ax3(), edge.radius), 0, kTwoPi, z0, z1).Face();
    }
    auto section = splinePoles(edge);
    int count = 4;
    double weight = 1;
    if (edge.kind == MCG_LINE) {
        count = 2;
        section[1] = edge.end;
    } else if (edge.kind == MCG_ARC) {
        // The tip and root arcs are exact rational quadratics in every section.
        count = 3;
        weight = std::cos(edge.sweep / 2);
        for (int i = 0; i < count; ++i) {
            const double angle = edge.startAngle + i * edge.sweep / 2;
            const double r = i == 1 ? edge.radius / weight : edge.radius;
            section[i] = {r * std::cos(angle), r * std::sin(angle)};
        }
    }
    const int rows = static_cast<int>(rotation.size());
    NCollection_Array2<gp_Pnt> poles(1, count, 1, rows);
    NCollection_Array2<double> weights(1, count, 1, rows);
    for (int i = 0; i < count; ++i) {
        const auto p = section[i];
        for (int j = 0; j < rows; ++j) {
            const auto &r = rotation[j];
            poles(i + 1, j + 1) = gp_Pnt(p.x * r.X() - p.y * r.Y(), p.y * r.X() + p.x * r.Y(),
                                           std::fma(z1 - z0, double(j) / (rows - 1), z0));
            weights(i + 1, j + 1) = i == 1 ? weight : 1;
        }
    }
    const occ::handle<Geom_Surface> surface = new Geom_BezierSurface(poles, weights);
    BRepBuilderAPI_MakeFace builder(surface, 0, 1, 0, 1, Precision::Confusion());
    if (!builder.IsDone()) { return {}; }
    const auto face = builder.Face();
    if (edge.kind == MCG_ARC) {
        // Keep the rims selectable as analytic circles, including after STEP exchange.
        BRep_Builder edit;
        for (TopExp_Explorer it(face, TopAbs_EDGE); it.More(); it.Next()) {
            const auto rim = TopoDS::Edge(it.Current());
            double first, last;
            const auto trim = BRep_Tool::CurveOnSurface(rim, face, first, last);
            const double v = trim->Value((first + last) / 2).Y();
            if (v > 0.25 && v < 0.75) { continue; }
            const bool end = v > 0.5;
            const double angle = edge.startAngle + initial + (end ? twist : 0);
            const gp_Ax2 axes(gp_Pnt(0, 0, end ? z1 : z0), gp_Dir(0, 0, 1), gp_Dir(std::cos(angle), std::sin(angle), 0));
            if (!replaceEdgeCurve(edit, rim, new Geom_Circle(axes, edge.radius * (end ? scale : 1)), 0, edge.sweep)) { return {}; }
        }
    }
    return face;
}
}

static MCGStatus sweptGear(const MCGCurve *curves, size_t count, double width, double twist, int herringbone, double scale, bool worm,
                           const char *startKey, const char *endKey, MCGShape **out) {
    if (const auto r = initOut(out, "A gear output is required."); r.code != MCG_OK) { return r; }
    if (!curves || count < 3 || count > 60 * 16 + 1 || !startKey || !*startKey || !endKey || !*endKey) {
        return status(MCG_INVALID_INPUT, "Supply a gear profile and both cap identifiers.", MCG_INPUT_PROFILE);
    }
    if (herringbone != 0 && herringbone != 1) { return status(MCG_INVALID_INPUT, "Choose a valid gear tooth layout."); }
    if (!(width >= 0.1 && width <= 1000 && std::abs(twist) <= (worm ? 24*kPi : kPi/2) + 1e-12
          && scale >= 0.6 - 1e-12 && scale <= 1.0 && (!worm || scale == 1))) {
        return status(MCG_INVALID_INPUT, "Use a gear width of 0.1–1,000 mm and at most 90° twist per helix.", MCG_INPUT_AMOUNT);
    }
    return guarded([&] {
        try {
            const gp_Pln base{gp_Ax3()};
            std::vector<ProfileCurve> section;
            section.reserve(count);
            for (size_t i = 0; i < count; ++i) {
                const auto &edge = curves[i];
                if (edge.kind == MCG_ARC || edge.kind == MCG_CIRCLE) {
                    if (edge.center.x != 0 || edge.center.y != 0 || !dimension(edge.radius)
                        || (edge.kind == MCG_ARC && !(std::isfinite(edge.startAngle) && edge.sweep > 0 && edge.sweep < kPi / 2))) {
                        return status(MCG_INVALID_INPUT, "Keep the tooth arcs and any circular bore or rim concentric.", MCG_INPUT_PROFILE);
                    }
                } else if ((edge.kind != MCG_LINE && edge.kind != MCG_SPLINE)
                           || !localProfilePoint(edge.start) || !localProfilePoint(edge.end)) {
                    return status(MCG_INVALID_INPUT, "Supply valid tooth edges.", MCG_INPUT_PROFILE);
                }
                section.push_back(profileCurve(edge));
            }
            auto loops = classifiedProfileLoops(section, base);
            const auto circular = [&](const Loop &loop) {
                return loop.curveIndices.size() == 1 && section[loop.curveIndices.front()].isFullCircle();
            };
            const size_t outer = loops.size() == 2 && !loops.front().containers.empty() ? 1 : 0;
            if (loops.empty() || loops.size() > 2 || !loops[outer].containers.empty()
                || (loops.size() == 1 && circular(loops[0]))
                || (loops.size() == 2 && (!isImmediateHole(loops[1 - outer], loops[outer], outer)
                    || circular(loops[0]) == circular(loops[1])))) {
                return status(MCG_INVALID_INPUT, "Use one tooth outline with an optional circular bore or outer rim.", MCG_INPUT_PROFILE);
            }
            auto start = profileFace(loops, outer, base);
            GProp_GProps area;
            BRepGProp::SurfaceProperties(start, area, 1e-12);
            start.Reverse();
            gp_Trsf placement;
            placement.SetRotation(base.Axis(), herringbone ? 0 : twist);
            placement.SetScaleFactor(scale);
            placement.SetTranslationPart(gp_Vec(0, 0, width));
            // Rotate only the teeth. The cylinder seam stays straight for
            // both a pinion's inner bore and an internal gear's outer rim.
            const auto lift = translationLocation(gp_Vec(0, 0, width));
            if (scale != 1 && circular(loops[outer])) {
                return status(MCG_INVALID_INPUT, "A bevel gear needs an external profile.");
            }
            for (auto &loop : loops) {
                if (!circular(loop) && scale != 1) {
                    BRepBuilderAPI_Transform scaled(loop.wire, placement, true);
                    loop.wire = TopoDS::Wire(scaled.Shape());
                } else {
                    loop.wire = TopoDS::Wire(loop.wire.Moved(circular(loop) ? lift : TopLoc_Location(placement)));
                }
            }
            const auto end = profileFace(loops, outer, base.Translated(gp_Vec(0, 0, width)));
            std::vector<AnalyticBoundaryFace> faces{{start, startKey, 0}, {end, endKey, 1}};
            std::vector<ProfileWallName> names;
            // Subdivide long worm threads so each analytic sweep remains
            // within the quarter-turn interpolation error bound.
            const int segments = worm ? std::max(1, int(std::ceil(std::abs(twist)/(kPi/2)))) : 1 + herringbone;
            names.reserve(segments * count);
            faces.reserve(names.capacity() + 2);
            const double delta = worm ? twist / segments : twist;
            const auto poles = scale == 1 ? gearRotationPoles(delta) : bevelPoles(delta, scale);
            for (int span = 0; span < segments; ++span) {
                const bool returning = herringbone && span;
                const double initial = worm ? span * delta : 0;
                auto rotation = poles;
                if (initial != 0) {
                    const double c = std::cos(initial), s = std::sin(initial);
                    for (auto &p : rotation) { p = gp_XY(c*p.X()-s*p.Y(), s*p.X()+c*p.Y()); }
                }
                for (size_t i = 0; i < count; ++i) {
                    const bool cylinder = section[i].isFullCircle();
                    if (span && cylinder) { continue; }
                    const double z0 = returning ? width : width*span/segments;
                    const double z1 = cylinder ? width : (herringbone ? width/2 : width*(span+1)/segments);
                    auto wall = gearWall(curves[i], rotation, z0, z1, delta, initial, scale);
                    if (wall.IsNull()) { return status(MCG_INVALID_SHAPE, "Could not build a gear wall."); }
                    if (returning) { wall.Reverse(); }
                    const auto &key = section[i].key;
                    const auto lateral = returning ? key + "/return" :
                        (span ? key + "/span/" + std::to_string(span) : key);
                    names.push_back({key, lateral});
                    faces.push_back({wall, subshapeKey("profile", "lateral", lateral)});
                }
            }
            const double bore = scale != 1 && loops.size() == 2 ? curves[loops[1-outer].curveIndices.front()].radius : 0;
            const double hole = kPi * bore * bore;
            const double expectedVolume = width * ((area.Mass()+hole)*(1+scale+scale*scale)/3 - hole);
            const auto check = finishAnalyticBody(faces, expectedVolume, "helical-gear", startKey, out,
                                                  tolerance, 1e-6, false, std::nullopt, false, true, &names);
            // The parallel-axis clearance shortcut assumes a constant profile.
            if (check.code == MCG_OK && scale == 1 && !worm) {
                const bool ring = circular(loops[outer]);
                guarded([&] {
                    const double radius = loops.size() == 1 ? 0 : curves[loops[ring ? outer : 1-outer].curveIndices.front()].radius;
                    if (auto profile = toothProfile(curves, loops[ring ? 1-outer : outer], width, twist, ring, herringbone, radius)) {
                        (*out)->gear = MCGShape::Gear{profile, gp_Trsf(), (*out)->solid};
                    }
                    return status();
                });
            }
            return check;
        } catch (const ProfileError &error) { return error.diagnostic(); }
    });
}

MCGStatus mcg_helical_gear(const MCGCurve *curves, size_t count, double width, double twist, int herringbone,
                           const char *startKey, const char *endKey, MCGShape **out) {
    return sweptGear(curves, count, width, twist, herringbone, 1, false, startKey, endKey, out);
}

MCGStatus mcg_cross_axis_gear(const MCGCurve *curves, size_t count, double width, double twist, double endScale,
                              const char *startKey, const char *endKey, MCGShape **out) {
    return sweptGear(curves, count, width, twist, 0, endScale, endScale == 1, startKey, endKey, out);
}

MCGStatus mcg_helical_rack(const MCGCurve *curves, size_t count, double width, double shift, int herringbone,
                           const char *startKey, const char *endKey, MCGShape **out) {
    if (const auto r = initOut(out, "A rack output is required."); r.code != MCG_OK) { return r; }
    if (!curves || count < 12 || count > 4 * 120 + 4 || count % 4 || !startKey || !*startKey || !endKey || !*endKey) {
        return status(MCG_INVALID_INPUT, "Supply a rack profile and both cap identifiers.", MCG_INPUT_PROFILE);
    }
    const double span = herringbone ? width / 2 : width;
    if ((herringbone != 0 && herringbone != 1) || !(width >= 0.1 && width <= 1000 && std::abs(shift) <= span + 1e-12)) {
        return status(MCG_INVALID_INPUT, "Use a rack width of 0.1–1,000 mm and a helix angle within ±45°.", MCG_INPUT_AMOUNT);
    }
    return guarded([&] {
        // The ordered rack outline begins with the bottom and right end.
        // All corners except the four backing corners move by the same X
        // displacement. Check both extremes to prove every end land survives.
        const auto moving = [count](size_t i) { return i >= 3 && i < count - 1; };
        const auto badProfile = status(MCG_INVALID_INPUT, "Use an ordered rack outline with a flat base and space at both ends.",
                                       MCG_INPUT_PROFILE);
        const auto bottom = curves[0].start, right = curves[1].start;
        const double root = curves[2].start.y, tip = curves[4].start.y;
        if (right.y != bottom.y || right.x != curves[2].start.x || bottom.x != curves[count - 1].start.x
            || !loftOpeningFits(root - bottom.y) || !loftOpeningFits(tip - root)) { return badProfile; }
        PolygonLoftRing near, far;
        std::vector<gp_Pnt> peak;
        double area = 0;
        for (size_t i = 0; i < count; ++i) {
            const auto &edge = curves[i];
            const auto p = edge.start, q = curves[(i + 1) % count].start;
            if (edge.kind != MCG_LINE || !localProfilePoint(p) || edge.end.x != q.x || edge.end.y != q.y
                || (i >= 2 && p.y != (i % 4 < 2 ? tip : root))) { return badProfile; }
            const double x = p.x + (moving(i) ? shift : 0);
            if (i >= 2 && i < count - 1) {
                if (!loftOpeningFits(p.x - q.x) || !loftOpeningFits(x - (q.x + (moving(i + 1) ? shift : 0)))) {
                    return badProfile;
                }
                // Trapezoids above the backing underside. Only the lengths
                // of the two end lands change, by opposite amounts.
                area += (p.x - q.x) * ((p.y - bottom.y) + (q.y - bottom.y)) / 2;
            }
            near.corners.emplace_back(p.x, p.y, 0);
            peak.emplace_back(x, p.y, span);
            far.corners.emplace_back(herringbone ? p.x : x, p.y, width);
        }
        const auto planar = [](const PolygonLoftRing &ring, const gp_Dir &normal) {
            return loftLoopCap<PolygonLoftRing>(gp_Pln(ring.corners.front(), normal), ring, nullptr);
        };
        const auto first = planar(near, gp_Dir(0, 0, -1)), last = planar(far, gp_Dir(0, 0, 1));
        const auto failed = status(MCG_INVALID_SHAPE, "OCCT could not form a planar rack face.");
        if (first.IsNull() || last.IsNull()) { return failed; }
        std::vector<AnalyticBoundaryFace> faces{{first, startKey, 0}, {last, endKey, 1}};
        std::vector<ProfileWallName> names;
        const auto &a = near.corners, &b = far.corners;
        for (size_t i = 0; i < count; ++i) {
            const size_t j = (i + 1) % count;
            const auto source = profileKey(curves[i]);
            const auto addWall = [&](const TopoDS_Face &face, bool returning = false) {
                if (face.IsNull()) { return false; }
                names.push_back({source, returning ? source + "/return" : source});
                faces.push_back({face, subshapeKey("profile", "lateral", names.back().lateral)});
                return true;
            };
            if (!herringbone || (!moving(i) && !moving(j))) {
                if (!addWall(loftQuadrilateral({a[i], a[j], b[j], b[i]}))) { return failed; }
            } else if (a[i].Y() == a[j].Y()) {
                // A crest or land is one plane, even across the reversal.
                PolygonLoftRing land{{a[i], a[j]}};
                if (moving(j)) { land.corners.push_back(peak[j]); }
                land.corners.push_back(b[j]);
                land.corners.push_back(b[i]);
                if (moving(i)) { land.corners.push_back(peak[i]); }
                if (!addWall(planar(land, gp_Dir(0, 1, 0)))) { return failed; }
            } else {
                if (!addWall(loftQuadrilateral({a[i], a[j], peak[j], peak[i]}))
                    || !addWall(loftQuadrilateral({peak[i], peak[j], b[j], b[i]}), true)) { return failed; }
            }
        }
        return finishAnalyticBody(faces, area * width, "helical-rack", startKey, out,
                                  tolerance, 1e-6, false, std::nullopt, false, true, &names);
    });
}

namespace {
constexpr double sweepAngularTolerance = 1e-6;
constexpr double sweepSewingTolerance = 3 * tolerance;
constexpr double splineSweepTolerance = 3e-8;
constexpr size_t maximumSweepSegments = 16;

// On a partial major bend the radial rims approach each other fastest on
// the inside of the turn. Leave enough separation to keep them distinct.
bool sweepRimsTooClose(double turn, double insideRadius) {
    return turn >= kPi && (kTwoPi - turn <= Precision::Angular()
        || 2 * insideRadius * std::sin((kTwoPi - turn) / 2) <= sweepSewingTolerance);
}

enum class SweepSectionKind { circle, rectangle, roundedRectangle, polygon };

constexpr size_t kindIndex(SweepSectionKind kind) { return static_cast<size_t>(kind); }
const char *sweepBendMessage(SweepSectionKind kind) {
    constexpr std::array<const char *, 4> messages{
        "Use a circle smaller than every bend radius.",
        "Make the rectangle narrower across the path to clear every bend.",
        "Make the rounded section narrower across the path to clear every bend.",
        "Make the polygon narrower across the path to clear every bend."};
    return messages[kindIndex(kind)];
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
    // A distance station can trim a curved path to its minimum arc length.
    // Allow for the Swift station inversion and OCCT integration error at that limit.
    constexpr double minimumCurvedSpan = 0.001 - 2e-9;
    segment.id = profileKey(curve);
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
        segment.length = kTwoPi * curve.radius;
        segment.bendRadius = curve.radius;
        segment.turn = kTwoPi;
        return status();
    }
    if (curve.kind == MCG_LINE && localProfilePoint(curve.start) && localProfilePoint(curve.end)
        && supportedSketchLine(curve.start, curve.end)) {
        segment.start = plane.pointAt(curve.start); segment.end = plane.pointAt(curve.end);
        if (previous.Distance(segment.end) < previous.Distance(segment.start)) { std::swap(segment.start, segment.end); }
        const gp_Vec travel(segment.start, segment.end);
        segment.length = travel.Magnitude();
        if (segment.length > Precision::Confusion()) {
            segment.startTangent = segment.endTangent = travel / segment.length;
            return status();
        }
    } else if (curve.kind == MCG_SPLINE) {
        const auto points = splinePoles(curve);
        const auto chord = gp_Pnt2d(curve.start.x, curve.start.y).Distance(gp_Pnt2d(curve.end.x, curve.end.y));
        if (!std::all_of(points.begin(), points.end(), localProfilePoint) || !(chord > Precision::Confusion())) {
            return status(MCG_INVALID_INPUT, "Use a spline with distinct, in-range endpoints and controls.", MCG_INPUT_PATH, index + 1);
        }
        auto &spline = segment.spline.emplace(SweepCubic{});
        std::transform(points.begin(), points.end(), spline.poles.begin(), [&](MCGPoint2 p) { return plane.pointAt(p); });
        if (previous.Distance(spline.poles.back()) < previous.Distance(spline.poles.front())) {
            std::reverse(spline.poles.begin(), spline.poles.end());
        }
        segment.start = spline.poles.front(); segment.end = spline.poles.back();
        const auto tangents = spline.derivativePoles();
        if (tangents.front().Magnitude() <= Precision::Confusion() || tangents.back().Magnitude() <= Precision::Confusion()) {
            return status(MCG_UNSUPPORTED_TOPOLOGY, "Move the spline controls away from the path endpoints.", MCG_INPUT_PATH, index + 1);
        }
        try { (void)makeCheckedSpline2d(curve, points); }
        catch (const ProfileError &error) { return status(MCG_UNSUPPORTED_TOPOLOGY, error.what(), MCG_INPUT_PATH, index + 1); }
        segment.startTangent = tangents.front().Normalized(); segment.endTangent = tangents.back().Normalized();
        const auto edge = BRepBuilderAPI_MakeEdge(spline.localCurve()).Edge();
        segment.length = GCPnts_AbscissaPoint::Length(BRepAdaptor_Curve(edge), 1e-10);
        return std::isfinite(segment.length) && segment.length >= minimumCurvedSpan
            ? status() : status(MCG_INVALID_INPUT, "Use a spline with a measurable length.", MCG_INPUT_PATH, index + 1);
    } else if (curve.kind == MCG_ARC && localProfilePoint(curve.center) && dimension(curve.radius) && std::isfinite(curve.startAngle)) {
        const double turn = std::abs(curve.sweep);
        if (!(turn < kTwoPi && turn * curve.radius >= minimumCurvedSpan)) {
            return status(MCG_UNSUPPORTED_TOPOLOGY, "Use a path arc at least 0.001 mm long and shorter than 360°.",
                          MCG_INPUT_PATH, index + 1);
        }
        if (!(curve.radius - sectionRadius > tolerance)) {
            return status(MCG_INVALID_INPUT, sweepBendMessage(kind), MCG_INPUT_PROFILE);
        }
        if (sweepRimsTooClose(turn, curve.radius - sectionRadius)) {
            return status(MCG_INVALID_INPUT, "Leave more room between the arc ends or use a complete circle.",
                          MCG_INPUT_PATH, index + 1);
        }
        const auto center = plane.pointAt(curve.center);
        auto firstRadial = plane.x * std::cos(curve.startAngle) + plane.y * std::sin(curve.startAngle);
        auto lastRadial = firstRadial * std::cos(curve.sweep) + plane.normal.Crossed(firstRadial) * std::sin(curve.sweep);
        segment.start = center.Translated(firstRadial * curve.radius);
        segment.end = center.Translated(lastRadial * curve.radius);
        auto direction = plane.normal * std::copysign(1.0, curve.sweep);
        if (previous.Distance(segment.end) < previous.Distance(segment.start)) {
            std::swap(segment.start, segment.end); std::swap(firstRadial, lastRadial); direction.Reverse();
        }
        segment.arc = gp_Ax2(center, gp_Dir(direction), gp_Dir(firstRadial));
        segment.startTangent = direction.Crossed(firstRadial); segment.endTangent = direction.Crossed(lastRadial);
        segment.length = turn * curve.radius; segment.bendRadius = curve.radius; segment.turn = turn;
        return status();
    }
    return status(MCG_UNSUPPORTED_TOPOLOGY, "Use one circle or nonzero lines, circular arcs, and splines in the path.",
                  MCG_INPUT_PATH, index + 1);
}

struct SweepStrip {
    TopoDS_Wire boundary;
    TopoDS_Face face;
    Bnd_Box bounds;
    gp_Pnt interior;
    size_t source;
};

SweepStrip sweepStrip(const SweepPathSegment &segment, const gp_Vec &normal, double radius, size_t source,
                      double first = 0, double last = 1) {
    TopoDS_Wire boundary;
    gp_Dir faceNormal(normal);
    if (segment.arc) {
        const auto &axis = *segment.arc;
        const double smallRadius = segment.bendRadius - radius, largeRadius = segment.bendRadius + radius;
        const double u = first * segment.turn, v = last * segment.turn;
        const auto inner = BRepBuilderAPI_MakeEdge(gp_Circ(axis, smallRadius), u, v).Edge();
        const auto outer = BRepBuilderAPI_MakeEdge(gp_Circ(axis, largeRadius), u, v).Edge();
        const auto startRadial = segment.tangentAt(first).Crossed(gp_Vec(axis.Direction())) * radius;
        const auto endRadial = segment.tangentAt(last).Crossed(gp_Vec(axis.Direction())) * radius;
        const auto a = segment.pointAt(first), b = segment.pointAt(last);
        const auto start = BRepBuilderAPI_MakeEdge(a.Translated(-startRadial), a.Translated(startRadial)).Edge();
        const auto end = BRepBuilderAPI_MakeEdge(b.Translated(endRadial), b.Translated(-endRadial)).Edge();
        boundary = BRepBuilderAPI_MakeWire(outer, end, TopoDS::Edge(inner.Reversed()), start).Wire();
        faceNormal = axis.Direction();
    } else {
        const auto halfWidth = segment.startTangent.Crossed(normal) * radius;
        boundary = BRepBuilderAPI_MakePolygon(segment.start.Translated(halfWidth), segment.end.Translated(halfWidth),
                                               segment.end.Translated(-halfWidth), segment.start.Translated(-halfWidth),
                                               true).Wire();
    }
    SweepStrip strip{boundary, BRepBuilderAPI_MakeFace(gp_Pln(segment.start, faceNormal), boundary, true).Face(),
                     {}, segment.pointAt((first + last) / 2), source};
    BRepBndLib::AddOptimal(boundary, strip.bounds, false, true);
    strip.bounds.Enlarge(sweepSewingTolerance);
    return strip;
}

MCGStatus sweepClearance(const std::vector<SweepPathSegment> &segments, const gp_Vec &normal, double radius,
                         SweepSectionKind kind, bool closed) {
    if (segments.size() == 1 || (segments.size() == 2 && segments[0].turn < kPi && segments[1].turn < kPi)) {
        return status();
    }
    std::vector<SweepStrip> strips;
    strips.reserve(2 * segments.size());
    for (size_t i = 0; i < segments.size(); ++i) {
        // Only minor arcs stay on one side of each endpoint's tangent section plane.
        // Split the clearance strips so we also check the far half against a neighbor.
        // The actual walls still use one exact surface per original path segment.
        if (segments[i].turn >= kPi) {
            strips.push_back(sweepStrip(segments[i], normal, radius, i, 0, 0.5));
            strips.push_back(sweepStrip(segments[i], normal, radius, i, 0.5, 1));
        } else {
            strips.push_back(sweepStrip(segments[i], normal, radius, i));
        }
    }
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
                return status(MCG_KERNEL_ERROR, "OCCT could not verify clearance between path segments.", MCG_INPUT_PATH, right.source + 1);
            }
            if (closest.Value() <= sweepSewingTolerance
                || BRepClass_FaceClassifier(left.face, right.interior, tolerance).State() != TopAbs_OUT
                || BRepClass_FaceClassifier(right.face, left.interior, tolerance).State() != TopAbs_OUT) {
                constexpr std::array<const char *, 4> sizes{"circle", "rectangle width", "rounded section width", "polygon width"};
                char message[180];
                std::snprintf(message, sizeof(message),
                              "Sweep may intersect itself between path segments %zu and %zu. Reduce the %s or separate the path.",
                              left.source + 1, right.source + 1, sizes[kindIndex(kind)]);
                return status(MCG_INVALID_SHAPE, message, MCG_INPUT_PATH, right.source + 1);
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
        const double wander = 2 * std::sin(std::min(kPi, turning) / 2);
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
    if (span.curvature * radius < 1 && span.turning <= kTwoPi / 16) {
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
                               const gp_Vec &normal, double radius, SweepSectionKind kind, bool closed,
                               double &signedTurn) {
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
    // Each certified spline span turns by less than π, so summing its
    // signed endpoint angles also handles inflections and loops.
    for (const auto &span : spans) {
        if (!span.spline) { continue; }
        const auto v = span.spline->derivativePoles();
        signedTurn += std::atan2(normal.Dot(v.front().Crossed(v.back())), v.front().Dot(v.back()));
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
            if (turning <= kPi / 2 - sweepAngularTolerance) { continue; }
            // The same local proof applies to the other direction through
            // the closing joint. Count both end spans in that bound as well.
            if (closed && totalTurning - turning + spans[i].turning + spans[j].turning
                          <= kPi / 2 - sweepAngularTolerance) { continue; }
            if (!separatedSweepSpans(spans[i], spans[j], segments, normal, limit, 0, checks)) {
                constexpr std::array<const char *, 4> messages{
                    "The sweep may intersect itself. Use a smaller circle or separate the path spans.",
                    "The sweep may intersect itself. Use a narrower rectangle or separate the path spans.",
                    "The sweep may intersect itself. Use a narrower rounded section or separate the path spans.",
                    "The sweep may intersect itself. Use a smaller polygon or separate the path spans."};
                return status(MCG_INVALID_SHAPE, messages[kindIndex(kind)], MCG_INPUT_PATH, spans[j].segment + 1);
            }
        }
    }
    return status();
}

struct SweepRouteGeometry {
    std::vector<SweepPathSegment> segments;
    double length = 0, rimDrift = 0, signedTurn = 0;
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
            if (path[i].kind == MCG_CIRCLE) { return status(MCG_INVALID_INPUT, "Center the section on the circular path.", MCG_INPUT_PROFILE); }
            constexpr std::array<const char *, 4> centerMessages{
                "Center the circle on an endpoint of the first path segment.",
                "Center the rectangle on an endpoint of the first path segment.",
                "Center the rounded rectangle on an endpoint of the first path segment.",
                "Center the polygon on an endpoint of the first path segment."};
            return i ? status(MCG_INVALID_INPUT, "Connect the endpoints of consecutive path segments.", MCG_INPUT_PATH, i + 1)
                     : status(MCG_INVALID_INPUT, centerMessages[kindIndex(kind)], MCG_INPUT_PROFILE);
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
        if (segment.arc) { route.signedTurn += segment.turn * pathPlane.normal.Dot(gp_Vec(segment.arc->Direction())); }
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
    return route.usesSpline ? splineSweepClearance(segments, pathPlane.normal, halfWidth, kind, route.closed, route.signedTurn)
                            : sweepClearance(segments, pathPlane.normal, halfWidth, kind, route.closed);
}

bool buildSweepPipe(BRepOffsetAPI_MakePipeShell &pipe, const gp_Vec &pathNormal, const TopoDS_Wire &profile) {
    pipe.SetMode(gp_Dir(pathNormal));
    pipe.SetTolerance(splineSweepTolerance, splineSweepTolerance, sweepAngularTolerance);
    pipe.SetMaxSegments(100); pipe.SetMaxDegree(14);
    pipe.Add(profile); pipe.Build();
    return pipe.IsDone() && pipe.ErrorOnSurface() <= sweepSewingTolerance / 4;
}

TopoDS_Wire sweepSplineWire(const SweepCubic &spline) {
    return BRepBuilderAPI_MakeWire(BRepBuilderAPI_MakeEdge(spline.localCurve()).Edge()).Wire();
}

TopoDS_Face sweepWall(const SweepPathSegment &segment, const gp_Vec &pathNormal, double radius) {
    if (segment.spline) {
        const gp_Ax2 frame(gp_Pnt(), gp_Dir(segment.startTangent), gp_Dir(pathNormal));
        const auto rim = BRepBuilderAPI_MakeWire(BRepBuilderAPI_MakeEdge(gp_Circ(frame, radius)).Edge()).Wire();
        BRepOffsetAPI_MakePipeShell pipe(sweepSplineWire(*segment.spline));
        if (!buildSweepPipe(pipe, pathNormal, rim)) { return {}; }
        const auto faces = mapShapes(pipe.Shape(), TopAbs_FACE);
        if (faces.Extent() != 1) { return {}; }
        return TopoDS::Face(faces(1).Moved(translationLocation(gp_Vec(segment.start.XYZ()))));
    }
    if (!segment.arc) {
        const gp_Ax3 frame(gp_Ax2(segment.start, gp_Dir(segment.startTangent), gp_Dir(pathNormal)));
        return BRepBuilderAPI_MakeFace(gp_Cylinder(frame, radius), 0, kTwoPi, 0, segment.length).Face();
    }
    const auto &axis = *segment.arc;
    const gp_Torus torus(gp_Ax3(axis), segment.bendRadius, radius);
    // Build the natural periodic face so OCCT shares both pairs of seam edges.
    if (segment.turn == kTwoPi) { return BRepBuilderAPI_MakeFace(torus).Face(); }
    // Put the seam of every rim at the same side of the path plane.
    const double seam = std::copysign(kPi / 2, gp_Vec(axis.Direction()).Dot(pathNormal));
    return BRepBuilderAPI_MakeFace(torus, 0, segment.turn, seam, seam + kTwoPi).Face();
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

template <typename LocalEdge, typename WorldEdge>
std::optional<std::vector<TopoDS_Face>> sweepPolygonalWalls(const SweepPathSegment &segment, const gp_Vec &pathNormal,
                                                              size_t count, LocalEdge &&localEdge, WorldEdge &&worldEdge) {
    std::vector<TopoDS_Face> walls(count);
    if (segment.spline) {
        BRepBuilderAPI_MakeWire profile;
        std::vector<TopoDS_Edge> edges(count);
        for (size_t slot = 0; slot < count; ++slot) {
            profile.Add(localEdge(slot));
            if (!profile.IsDone()) { return std::nullopt; }
            edges[slot] = profile.Edge();
        }
        BRepOffsetAPI_MakePipeShell pipe(sweepSplineWire(*segment.spline));
        if (!buildSweepPipe(pipe, pathNormal, profile.Wire())) { return std::nullopt; }
        const auto placement = translationLocation(gp_Vec(segment.start.XYZ()));
        for (size_t slot = 0; slot < count; ++slot) {
            const auto &results = pipe.Generated(edges[slot]);
            if (results.Extent() != 1 || results.First().ShapeType() != TopAbs_FACE) { return std::nullopt; }
            walls[slot] = TopoDS::Face(results.First().Moved(placement));
        }
    } else {
        for (size_t slot = 0; slot < count; ++slot) {
            const auto edge = worldEdge(slot);
            const auto shape = segment.arc
                ? BRepPrimAPI_MakeRevol(edge, gp_Ax1(segment.arc->Location(), segment.arc->Direction()), segment.turn).Shape()
                : BRepPrimAPI_MakePrism(edge, gp_Vec(segment.start, segment.end)).Shape();
            walls[slot] = generatedSweepWall(shape);
            if (walls[slot].IsNull()) { return std::nullopt; }
        }
    }
    return walls;
}

template <typename Rim>
std::optional<std::vector<TopoDS_Face>> sweepStraightWalls(const SweepPathSegment &segment, const gp_Vec &pathNormal,
                                                           const Rim &rim) {
    std::vector<TopoDS_Vertex> vertices;
    if (segment.spline) {
        for (const auto &point : rim) { vertices.push_back(BRepBuilderAPI_MakeVertex(point).Vertex()); }
    }
    return sweepPolygonalWalls(segment, pathNormal, rim.size(),
        [&](size_t s) { return BRepBuilderAPI_MakeEdge(vertices[s], vertices[(s + 1) % rim.size()]).Edge(); },
        [&](size_t s) { return BRepBuilderAPI_MakeEdge(rim[s], rim[(s + 1) % rim.size()]).Edge(); });
}

std::optional<std::vector<TopoDS_Face>> sweepRoundedWalls(const SweepPathSegment &segment, const gp_Vec &pathNormal,
                                                           const RoundedLoftLoop &rim) {
    auto local = rim;
    if (segment.spline) { local.plane.origin.Translate(-gp_Vec(segment.start.XYZ())); }
    return sweepPolygonalWalls(segment, pathNormal, 8,
        [&](size_t s) { return local.edge(s); },
        [&](size_t s) { return rim.edge(s); });
}

MCGStatus validateSweepHeader(MCGShape **out, const char *seed, const MCGCurve *path, size_t pathCount,
                              double wallThickness, double outwardThickness) {
    if (const auto r = initOut(out, "A solid output is required."); r.code != MCG_OK) { return r; }
    if (!seed || !*seed) { return status(MCG_INVALID_INPUT, "A valid sweep feature identifier is required."); }
    if (!path || !pathCount || pathCount > maximumSweepSegments) {
        return status(MCG_MISSING_INPUT, "Choose one to sixteen path segments.", MCG_INPUT_PATH);
    }
    if (wallThickness != 0 && !dimension(wallThickness)) {
        return status(MCG_INVALID_INPUT, "Use a wall thickness between 0.001 and 100,000 mm.", MCG_INPUT_AMOUNT);
    }
    if (!(outwardThickness >= 0 && outwardThickness <= wallThickness)) {
        return status(MCG_INVALID_INPUT, "Keep the outside portion between zero and the total wall thickness.", MCG_INPUT_AMOUNT);
    }
    return status();
}

MCGStatus appendSweepCaps(std::vector<AnalyticBoundaryFace> &faces, const SweepRouteGeometry &route, const char *seed,
                          const Strings &sectionIDs, TopoDS_Face start, TopoDS_Face end, bool reverseStart,
                          const char *failure) {
    if (route.closed) { return status(); }
    if (start.IsNull() || end.IsNull()) { return status(MCG_INVALID_SHAPE, failure); }
    if (reverseStart) { start.Reverse(); } else { end.Reverse(); }
    auto startSources = sectionIDs;
    startSources.insert(seed);
    auto endSources = startSources;
    startSources.insert(route.segments.front().id);
    endSources.insert(route.segments.back().id);
    faces.push_back({start, subshapeKey("history", "sweep-start-cap", startSources), 0});
    faces.push_back({end, subshapeKey("history", "sweep-end-cap", endSources), 1});
    return status();
}

void appendSweepWallPair(std::vector<AnalyticBoundaryFace> &faces, bool closed, std::optional<size_t> &cavityFace,
                         const char *seed, const std::string &sourceKey, const std::string &segmentId,
                         const TopoDS_Face &outside, const TopoDS_Face *inside) {
    const Strings sources{seed, sourceKey, segmentId};
    faces.push_back({outside, subshapeKey("history", "sweep-outer-wall", sources)});
    if (inside) {
        auto wall = *inside;
        wall.Reverse();
        if (closed && !cavityFace) { cavityFace = faces.size(); }
        faces.push_back({wall, subshapeKey("history", "sweep-inner-wall", sources)});
    }
}
MCGStatus sweepSectionAxes(const gp_Vec &sectionNormal, const gp_Vec &pathNormal, gp_Vec &transverse, gp_Vec &up) {
    transverse = sectionNormal.Crossed(pathNormal);
    if (transverse.Magnitude() <= Precision::Confusion()) {
        return status(MCG_INVALID_INPUT, "Use a section plane perpendicular to the start of the path.", MCG_INPUT_PROFILE);
    }
    transverse.Normalize();
    up = transverse.Crossed(sectionNormal);
    return status();
}

template <typename Keys, typename CapAt, typename BuildWalls>
MCGStatus finishSweepBody(const SweepRouteGeometry &route, const char *seed, const Strings &sectionIDs,
                          const Keys &sourceKeys, bool hollow, bool forward,
                          double area, bool preserveRims, CapAt &&capAt, BuildWalls &&buildWalls,
                          const char *capFailure, const char *wallFailure, MCGShape **out,
                          double lateralMoment = 0, bool exactClosedSingle = false) {
    std::vector<AnalyticBoundaryFace> faces;
    faces.reserve(2 + (hollow ? 2 : 1) * sourceKeys.size() * route.segments.size());
    const auto &first = route.segments.front(), &last = route.segments.back();
    if (const auto caps = appendSweepCaps(faces, route, seed, sectionIDs,
            route.closed ? TopoDS_Face{} : capAt(first.start, first.startTangent),
            route.closed ? TopoDS_Face{} : capAt(last.end, last.endTangent),
            forward, capFailure); caps.code != MCG_OK) { return caps; }
    std::optional<size_t> cavityFace;
    for (size_t i = 0; i < route.segments.size(); ++i) {
        const auto &segment = route.segments[i];
        const auto outside = buildWalls(segment, false);
        const auto inside = hollow && outside ? buildWalls(segment, true) : std::nullopt;
        if (!outside || (hollow && !inside)) { return status(MCG_INVALID_SHAPE, wallFailure, MCG_INPUT_PATH, i + 1); }
        for (size_t slot = 0; slot < sourceKeys.size(); ++slot) {
            appendSweepWallPair(faces, route.closed, cavityFace, seed, sourceKeys[slot], segment.id,
                                (*outside)[slot], inside ? &(*inside)[slot] : nullptr);
        }
    }
    const double volume = area * route.length + lateralMoment * route.signedTurn * (forward ? 1 : -1);
    return finishAnalyticBody(faces, volume, "sweep", seed, out, sweepSewingTolerance,
                              std::max(1e-6, 2 * area * route.rimDrift), preserveRims, cavityFace, exactClosedSingle);
}

template <typename Body>
MCGStatus runFramedSweep(MCGShape **out, const char *seed, MCGFrame pathFrame, const MCGCurve *path, size_t pathCount,
                         double wallThickness, double outwardThickness, Body &&body) {
    if (const auto header = validateSweepHeader(out, seed, path, pathCount, wallThickness, outwardThickness);
        header.code != MCG_OK) { return header; }
    return guarded([&] {
        SketchPlaneGeometry pathPlane;
        if (!readSketchPlane(pathPlane, pathFrame)) {
            return status(MCG_INVALID_INPUT, "Choose a valid path sketch plane.", MCG_INPUT_PATH);
        }
        return body(pathPlane);
    });
}
}

MCGStatus mcg_sweep(MCGCurve section, MCGFrame sectionFrame, MCGFrame pathFrame, const MCGCurve *path,
                    size_t pathCount, double wallThickness, double outwardThickness, const char *seed, MCGShape **out) {
    return runFramedSweep(out, seed, pathFrame, path, pathCount, wallThickness, outwardThickness,
        [&](const SketchPlaneGeometry &pathPlane) {
            const double inwardThickness = wallThickness - outwardThickness;
            const double outerRadius = section.radius + outwardThickness;
            const double innerRadius = wallThickness == 0 ? 0 : section.radius - inwardThickness;
            const std::string circleID = profileKey(section);
            SketchPlaneGeometry circlePlane;
            if (section.kind != MCG_CIRCLE || circleID.empty() || !dimension(section.radius)
                || !localProfilePoint(section.center) || !readSketchPlane(circlePlane, sectionFrame)) {
                return status(MCG_INVALID_INPUT, "Choose a sketch with one complete circle.", MCG_INPUT_PROFILE);
            }
            if (!dimension(outerRadius)) {
                return status(MCG_INVALID_INPUT, "Keep the outside radius at or below 100,000 mm.", MCG_INPUT_AMOUNT);
            }
            if (wallThickness != 0 && innerRadius + 2 * endpointSpacing(section.radius, inwardThickness) < 0.001) {
                return status(MCG_INVALID_INPUT, "Leave at least 0.001 mm of bore radius inside the wall.", MCG_INPUT_AMOUNT);
            }
            SweepRouteGeometry route;
            if (const auto clear = readSweepRoute(path, pathCount, pathPlane, circlePlane.pointAt(section.center),
                                                  circlePlane.normal, outerRadius, outerRadius, SweepSectionKind::circle, route);
                clear.code != MCG_OK) { return clear; }
            const std::array<std::string, 1> keys{circleID};
            const gp_Dir capX(pathPlane.normal);
            return finishSweepBody(route, seed, {circleID}, keys, innerRadius > 0, true,
                kPi * (outerRadius - innerRadius) * (outerRadius + innerRadius), route.usesSpline,
                [&](const gp_Pnt &point, const gp_Vec &tangent) {
                    return roundSectionCap(gp_Ax2(point, gp_Dir(tangent), capX), outerRadius, innerRadius);
                },
                [&](const SweepPathSegment &seg, bool isInner) -> std::optional<std::array<TopoDS_Face, 1>> {
                    const auto wall = sweepWall(seg, pathPlane.normal, isInner ? innerRadius : outerRadius);
                    return wall.IsNull() ? std::nullopt : std::optional<std::array<TopoDS_Face, 1>>{{wall}};
                },
                "OCCT could not build the circular end faces.",
                "OCCT could not build a circular wall along this spline.", out, 0,
                route.closed && route.segments.size() == 1);
        });
}

MCGStatus mcg_sweep_polygon(const MCGCurve *section, size_t sides, MCGFrame sectionFrame, MCGFrame pathFrame,
                            const MCGCurve *path, size_t pathCount, double wallThickness, double outwardThickness,
                            const char *seed, MCGShape **out) {
    return runFramedSweep(out, seed, pathFrame, path, pathCount, wallThickness, outwardThickness,
        [&](const SketchPlaneGeometry &pathPlane) {
            const auto invalid = status(MCG_INVALID_INPUT, "Draw one convex polygon with 3 to 16 straight sides.", MCG_INPUT_PROFILE);
            SketchPlaneGeometry plane;
            if (!section || sides < 3 || sides > 16 || !readSketchPlane(plane, sectionFrame)) { return invalid; }
            gp_XY sum(0, 0);
            Strings ids;
            for (size_t i = 0; i < sides; ++i) {
                const auto &line = section[i];
                if (line.kind != MCG_LINE || !localProfilePoint(line.start) || !localProfilePoint(line.end)) { return invalid; }
                const auto key = profileKey(line);
                if (key.empty() || !ids.insert(key).second) { return invalid; }
                sum += gp_XY(line.start.x + line.end.x, line.start.y + line.end.y);
            }
            const gp_Pnt2d origin(sum / (2.0 * sides));
            const auto center = plane.pointAt({origin.X(), origin.Y()});
            const auto profile = convexOutline(section, sides);
            if (!profile) { return invalid; }
            const bool hollow = wallThickness != 0;
            const double inwardThickness = wallThickness - outwardThickness;
            if (inwardThickness > 0 && inwardThickness > profile->maxInset + 1e-9) {
                return status(MCG_INVALID_INPUT, "Reduce the wall to keep every inside edge at least 0.001 mm long.", MCG_INPUT_AMOUNT);
            }

            gp_Vec transverse, up;
            if (const auto axes = sweepSectionAxes(plane.normal, pathPlane.normal, transverse, up); axes.code != MCG_OK) { return axes; }
            std::vector<gp_Pnt2d> vertices, offsets, inset;
            double halfWidth = 0, radius = 0;
            const auto coordinates = [&](const gp_Pnt2d &p) {
                const auto v = plane.x * (p.X() - origin.X()) + plane.y * (p.Y() - origin.Y());
                return gp_Pnt2d(v.Dot(up), v.Dot(transverse));
            };
            for (size_t i = 0; i < sides; ++i) {
                vertices.push_back(profile->vertices[i].point);
                const auto outer = profile->vertex(i, -outwardThickness);
                if (outwardThickness > 0 && !inEnvelope(toPoint(plane.pointAt({outer.X(), outer.Y()})), kEnvelopeLimit + tolerance)) {
                    return status(MCG_INVALID_INPUT, "Keep the outside corners within the modeling envelope.", MCG_INPUT_AMOUNT);
                }
                offsets.push_back(coordinates(outer));
                if (hollow) { inset.push_back(coordinates(profile->vertex(i, inwardThickness))); }
                halfWidth = std::max(halfWidth, std::abs(offsets.back().Y()));
                radius = std::max(radius, origin.Distance(outer));
            }
            if (gp_Vec2d(vertices[0], vertices[1]).Crossed(gp_Vec2d(vertices[1], vertices[2])) < 0) {
                std::reverse(vertices.begin(), vertices.end());
                std::reverse(offsets.begin(), offsets.end());
                std::reverse(inset.begin(), inset.end());
            }
            std::vector<std::string> keys(sides);
            for (size_t i = 0; i < sides; ++i) {
                const auto &line = section[i];
                size_t j = 0;
                for (; j < sides; ++j) {
                    if (keys[j].empty() && endsMatch({line.start.x, line.start.y}, {line.end.x, line.end.y},
                                                     vertices[j], vertices[(j + 1) % sides])) {
                        keys[j] = profileKey(line);
                        break;
                    }
                }
                if (j == sides) { return invalid; }
            }
            SweepRouteGeometry route;
            if (const auto clear = readSweepRoute(path, pathCount, pathPlane, center, plane.normal, halfWidth, radius,
                                                  SweepSectionKind::polygon, route); clear.code != MCG_OK) { return clear; }
            const bool forward = plane.normal.Dot(route.segments.front().startTangent) > 0;
            const auto rim = [&](const gp_Pnt &point, const gp_Vec &tangent, bool inside) {
                const auto lateral = tangent.Crossed(pathPlane.normal) * (forward ? 1 : -1);
                PolygonLoftRing result;
                for (const auto &p : inside ? inset : offsets) {
                    result.corners.push_back(point.Translated(pathPlane.normal * p.X() + lateral * p.Y()));
                }
                return result;
            };
            const auto moment = [](const std::vector<gp_Pnt2d> &rim) {
                double sum = 0;
                for (size_t i = 0; i < rim.size(); ++i) {
                    const auto &a = rim[i], &b = rim[(i + 1) % rim.size()];
                    sum += (a.Y() + b.Y()) * (a.X() * b.Y() - b.X() * a.Y());
                }
                return sum / 6;
            };
            const double area = hollow ? wallThickness * (profile->perimeter + profile->cornerSum * (outwardThickness - inwardThickness))
                                       : profile->area;
            return finishSweepBody(route, seed, ids, keys, hollow, forward, area, false,
                [&](const gp_Pnt &point, const gp_Vec &tangent) {
                    const auto opening = hollow ? rim(point, tangent, true) : PolygonLoftRing{};
                    return loftLoopCap(gp_Pln(point, gp_Dir(forward ? tangent : -tangent)),
                                       rim(point, tangent, false), hollow ? &opening : nullptr);
                },
                [&](const SweepPathSegment &seg, bool inside) {
                    return sweepStraightWalls(seg, pathPlane.normal, rim(seg.spline ? gp_Pnt() : seg.start, seg.startTangent, inside).corners);
                },
                "OCCT could not build the polygon end faces.",
                "OCCT could not build the polygon walls along this path segment.", out, moment(offsets) - moment(inset));
        });
}

MCGStatus mcg_sweep_rectangle(const MCGCurve *section, size_t sectionCount, MCGFrame sectionFrame, MCGFrame pathFrame,
                              const MCGCurve *path, size_t pathCount, double wallThickness, double outwardThickness,
                              const char *seed, MCGShape **out) {
    return runFramedSweep(out, seed, pathFrame, path, pathCount, wallThickness, outwardThickness,
        [&](const SketchPlaneGeometry &pathPlane) {
            const auto invalidSection = status(MCG_INVALID_INPUT, "Choose a sketch with one complete rectangle.", MCG_INPUT_PROFILE);
            LoftSection rectanglePlane{{}, seed, section, sectionCount};
            if (!section || sectionCount != 4 || !readSketchPlane(rectanglePlane, sectionFrame)) { return invalidSection; }
            const auto basis = loftLineBasis(rectanglePlane, true);
            const auto rectangle = basis ? loftRectangle(rectanglePlane, *basis) : std::nullopt;
            if (!rectangle) {
                return mcg_sweep_polygon(section, sectionCount, sectionFrame, pathFrame, path, pathCount,
                                         wallThickness, outwardThickness, seed, out);
            }
            const Strings edgeIDs(rectangle->edges.begin(), rectangle->edges.end());
            if (edgeIDs.size() != 4 || edgeIDs.count("")) { return invalidSection; }
            const bool hollow = wallThickness != 0;
            const double inwardThickness = wallThickness - outwardThickness;
            const double outerWidth = rectangle->width + 2 * outwardThickness, outerDepth = rectangle->depth + 2 * outwardThickness;
            if (outwardThickness > 0 && std::max(outerWidth, outerDepth) > 2 * kEnvelopeLimit) {
                return status(MCG_INVALID_INPUT, "Keep the outside width and depth at or below 200,000 mm.", MCG_INPUT_AMOUNT);
            }
            if (hollow && !loftOpeningFits(std::min(rectangle->width, rectangle->depth) - 2 * inwardThickness)) {
                return status(MCG_INVALID_INPUT, "Leave at least 0.001 mm clear inside the wall along both sides.", MCG_INPUT_AMOUNT);
            }
            const auto &corners = rectangle->corners;
            const auto outerCorners = outwardThickness == 0 ? corners : insetLoftCorners(corners, -outwardThickness);
            const auto center = corners[0].Translated(gp_Vec(corners[0], corners[2]) / 2);
            gp_Vec transverse, up;
            if (const auto axes = sweepSectionAxes(rectanglePlane.normal, pathPlane.normal, transverse, up); axes.code != MCG_OK) { return axes; }
            double halfWidth = 0, rimExtent = 0;
            for (const auto &corner : outerCorners) {
                const gp_Vec offset(center, corner);
                halfWidth = std::max(halfWidth, std::abs(offset.Dot(transverse)));
                rimExtent = std::max(rimExtent, offset.Magnitude());
            }
            SweepRouteGeometry route;
            if (const auto clear = readSweepRoute(path, pathCount, pathPlane, center, rectanglePlane.normal,
                                                  halfWidth, rimExtent, SweepSectionKind::rectangle, route);
                clear.code != MCG_OK) { return clear; }
            const bool forward = rectanglePlane.normal.Dot(route.segments.front().startTangent) > 0;
            if (!forward) { transverse.Reverse(); }
            const auto sectionCoordinates = [&](const SweepRectangleRim &rim) {
                SweepRectangleSection coords;
                std::transform(rim.begin(), rim.end(), coords.begin(), [&](const gp_Pnt &c) {
                    const gp_Vec offset(center, c);
                    return gp_Pnt2d(offset.Dot(up), offset.Dot(transverse));
                });
                return coords;
            };
            const auto outer = sectionCoordinates(outerCorners);
            const auto inner = hollow ? sectionCoordinates(insetLoftCorners(corners, inwardThickness)) : SweepRectangleSection{};
            const double area = hollow ? 2 * wallThickness * (outerWidth + outerDepth - 2 * wallThickness)
                                       : rectangle->width * rectangle->depth;
            return finishSweepBody(route, seed, edgeIDs, rectangle->edges, hollow, forward, area, false,
                [&](const gp_Pnt &point, const gp_Vec &tangent) {
                    const auto opening = hollow ? sweepRectangleRim(inner, point, tangent, pathPlane.normal) : SweepRectangleRim{};
                    return loftQuadrilateral(sweepRectangleRim(outer, point, tangent, pathPlane.normal), hollow ? &opening : nullptr);
                },
                [&](const SweepPathSegment &seg, bool isInner) {
                    return sweepStraightWalls(seg, pathPlane.normal,
                        sweepRectangleRim(isInner ? inner : outer, seg.spline ? gp_Pnt() : seg.start, seg.startTangent, pathPlane.normal));
                },
                "OCCT could not build the rectangular end faces.",
                "OCCT could not build the rectangular walls along this path segment.", out);
        });
}

MCGStatus mcg_sweep_rounded_rectangle(const MCGCurve *section, size_t sectionCount, MCGFrame sectionFrame, MCGFrame pathFrame,
                                      const MCGCurve *path, size_t pathCount, double wallThickness, double outwardThickness,
                                      const char *seed, MCGShape **out) {
    return runFramedSweep(out, seed, pathFrame, path, pathCount, wallThickness, outwardThickness,
        [&](const SketchPlaneGeometry &pathPlane) {
            const auto invalidSection = status(MCG_INVALID_INPUT,
                "Use one rounded rectangle with four straight sides and four equal tangent quarter-circle corners.", MCG_INPUT_PROFILE);
            LoftSection sectionPlane{{}, seed, section, sectionCount};
            if (!section || sectionCount != 8 || !readSketchPlane(sectionPlane, sectionFrame)) { return invalidSection; }
            const auto basis = loftLineBasis(sectionPlane, false);
            const auto profile = basis ? roundedLoftProfile(sectionPlane, *basis) : std::nullopt;
            if (!profile) { return invalidSection; }
            Strings sectionIDs;
            for (size_t slot = 0; slot < sectionCount; ++slot) {
                const auto id = profileKey(section[slot]);
                if (id.empty() || !sectionIDs.insert(id).second) { return invalidSection; }
            }
            const auto &sketched = profile->outer;
            const auto outer = sketched.inset(-outwardThickness);
            const bool hollow = wallThickness != 0;
            const double inwardThickness = wallThickness - outwardThickness;
            if (outwardThickness > 0 && (!dimension(outer.radius) || std::max(outer.width, outer.depth) > 2 * kEnvelopeLimit)) {
                return status(MCG_INVALID_INPUT, "Keep the outside width and depth at or below 200,000 mm.", MCG_INPUT_AMOUNT);
            }
            if (hollow && (!loftOpeningFits(sketched.radius - inwardThickness)
                          || !loftOpeningFits(std::min(sketched.width, sketched.depth) - 2 * inwardThickness))) {
                return status(MCG_INVALID_INPUT, "Leave at least 0.001 mm of inside corner radius and clearance between the walls.", MCG_INPUT_AMOUNT);
            }
            const auto center = sketched.plane.pointAt({sketched.width / 2, sketched.depth / 2});
            gp_Vec transverse, up;
            if (const auto axes = sweepSectionAxes(sectionPlane.normal, pathPlane.normal, transverse, up); axes.code != MCG_OK) { return axes; }
            const double halfWidth = outer.width / 2 - outer.radius, halfDepth = outer.depth / 2 - outer.radius;
            const double support = halfWidth * std::abs(outer.plane.x.Dot(transverse))
                                 + halfDepth * std::abs(outer.plane.y.Dot(transverse)) + outer.radius;
            SweepRouteGeometry route;
            if (const auto clear = readSweepRoute(path, pathCount, pathPlane, center, sectionPlane.normal,
                                                  support, std::hypot(halfWidth, halfDepth) + outer.radius,
                                                  SweepSectionKind::roundedRectangle, route); clear.code != MCG_OK) { return clear; }
            const double orientation = sectionPlane.normal.Dot(route.segments.front().startTangent) < 0 ? -1 : 1;
            transverse *= orientation;
            const double xUp = outer.plane.x.Dot(up), xAcross = outer.plane.x.Dot(transverse);
            const auto rimAt = [&](const gp_Pnt &point, const gp_Vec &tangent) {
                const auto x = (pathPlane.normal * xUp + tangent.Crossed(pathPlane.normal) * xAcross).Normalized();
                const auto normal = tangent * orientation, y = normal.Crossed(x);
                return RoundedLoftLoop{{point.Translated(-x * (outer.width / 2) - y * (outer.depth / 2)), x, y, normal},
                                       outer.width, outer.depth, outer.radius};
            };
            return finishSweepBody(route, seed, sectionIDs, profile->sourceKeys, hollow, orientation > 0,
                roundedRectArea(outer.width, outer.depth, outer.radius, wallThickness), route.usesSpline,
                [&](const gp_Pnt &point, const gp_Vec &tangent) {
                    const auto rim = rimAt(point, tangent);
                    const auto opening = hollow ? rim.inset(wallThickness) : rim;
                    return roundedLoftCap(rim, hollow ? &opening : nullptr);
                },
                [&](const SweepPathSegment &seg, bool isInner) {
                    const auto rim = rimAt(seg.start, seg.startTangent);
                    return sweepRoundedWalls(seg, pathPlane.normal, isInner ? rim.inset(wallThickness) : rim);
                },
                "OCCT could not build the rounded end faces.",
                "OCCT could not build the rounded walls along this path segment.", out);
        });
}

MCGStatus mcg_revolve(const MCGCurve *curves, size_t count, MCGFrame frame, MCGPoint2 a, MCGPoint2 b,
                      double angle, MCGSweepMode mode, MCGSolids **out) {
    if (const auto r = initOut(out, "A solid output is required."); r.code != MCG_OK) { return r; }
    if (!curves || !count) { return status(MCG_MISSING_INPUT, "Select a profile to revolve.", MCG_INPUT_PROFILE); }
    if (!supportedSketchLine(a, b)) {
        return status(MCG_INVALID_INPUT, "Select a valid construction line for the axis.", MCG_INPUT_AXIS);
    }
    const auto dx = b.x - a.x, dy = b.y - a.y;
    const double magnitude = std::abs(angle);
    if (!std::isfinite(magnitude) || magnitude < 1e-6 || magnitude > kTwoPi) {
        return status(MCG_INVALID_INPUT, "Enter a nonzero revolve angle up to 360°.", MCG_INPUT_AMOUNT);
    }
    const bool fullTurn = magnitude == kTwoPi;
    // BRepSweep_Revol merges the two end faces within its angular tolerance.
    if (!fullTurn && kTwoPi - magnitude <= Precision::Angular()) {
        return status(MCG_INVALID_INPUT, "This partial sweep is too close to a full turn to create separate end faces. "
                      "Use a smaller angle magnitude or enter an exact full turn.", MCG_INPUT_AMOUNT);
    }
    return guarded([&] {
        const gp_Dir2d normal(-dy, dx);
        const auto overlapAxis = mode == MCG_SWEEP_NEW_BODY && magnitude > kPi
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
    if (const auto r = initOut(out, "A hole tool output is required."); r.code != MCG_OK) { return r; }
    const bool standard = hole.entrance == MCG_HOLE_STANDARD;
    if (!seed || !*seed || !(std::abs(hole.center.x) <= 200000 && std::abs(hole.center.y) <= 200000)
        || !(hole.diameter >= 0.002 && hole.diameter <= kEnvelopeLimit)
        || !(hole.length >= 0.001 && hole.length <= 400000)
        || (!standard && ((hole.entrance != MCG_HOLE_COUNTERBORE && hole.entrance != MCG_HOLE_COUNTERSINK)
            || !(hole.entranceDiameter <= kEnvelopeLimit && hole.entranceDiameter - hole.diameter >= 0.0019)
            || !(hole.entranceDepth >= 0.001 && hole.length - hole.entranceDepth >= 0.0009)))) {
        return status(MCG_INVALID_INPUT, "Invalid hole tool dimensions.");
    }
    const double end = hole.length + pointDepth.value_or(0);
    if (pointDepth && !(*pointDepth >= 0.001 && end <= kEnvelopeLimit)) {
        return status(MCG_INVALID_INPUT, "The drill point must be at least 0.001 mm deep and keep total depth within 100,000 mm.",
                      MCG_INPUT_DRILL_POINT_ANGLE);
    }
    return guarded([&] {
        const gp_Vec x = toVec(frame.x), y = toVec(frame.y);
        const gp_Vec inward = y.Crossed(x);
        const auto center = toPnt(frame.origin).Translated(x * hole.center.x + y * hole.center.y);
        const gp_Pln section(gp_Ax3(center, gp_Dir(x.Crossed(inward)), gp_Dir(x)));
        const gp_Ax1 axis(center, gp_Dir(inward));
        const double radius = hole.diameter / 2;
        const double mouthRadius = standard ? radius : hole.entranceDiameter / 2;

        // Each vertex names the edge that starts there, so parametric changes keep the
        // shaft, entrance and their rims identifiable through the same Boolean history.
        std::vector<std::pair<gp_Pnt2d, const char *>> profile{{{0, 0}, "mouth"}};
        switch (hole.entrance) {
        case MCG_HOLE_STANDARD: profile.push_back({{radius, 0}, "shaft"}); break;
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
            curves.push_back({GC_MakeSegment2d(a, b).Value(), a, b, subshapeKey("hole", role, seed), std::nullopt});
        }
        try {
            auto cutter = sweepBody(connect(curves, section), 0, section, [&](const TopoDS_Face &face) {
                return BRepPrimAPI_MakeRevol(face, axis, kTwoPi, true);
            }, false);
            MCGProperties measured{};
            const auto check = oneValidSolid(cutter->solid, measured, 800000);
            if (check.code != MCG_OK) { return check; }
            cutter->holeAxisFrame = MCGFrame{toPoint(center), frame.x, frame.y};
            // The stock opening meets a cylindrical tool wall even when the
            // tool's temporary bottom cap happens to coincide with the stock.
            collectCutSideFaces(*cutter);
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
MCGStatus mcg_make_pointed_hole_tool(MCGFrame frame, MCGHoleTool hole, double pointDepth, const char *seed, MCGShape **out) {
    return makeHoleTool(frame, hole, pointDepth, seed, out);
}

size_t mcg_solid_count(const MCGSolids *solids) { return solids ? solids->shapes.size() : 0; }
const char *mcg_profile_key(const MCGSolids *solids, size_t index) {
    return solids && index < solids->shapes.size() && solids->shapes[index] ? solids->shapes[index]->bodyKey.c_str() : "";
}
MCGStatus mcg_take_solid(MCGSolids *solids, size_t index, MCGSweepCapKeys capKeys, MCGShape **out) {
    if (const auto r = initOut(out, "A solid output is required."); r.code != MCG_OK) { return r; }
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
            shape->invalidateLookupCache();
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
    const auto &cache = ensureLookupCache(*shape);
    if (type == MCG_FACE) {
        if (const auto *tag = ordinalTag(cache.lineage, ordinal)) { return tag->key.c_str(); }
    }
    const auto *item = ordinalTag(cache.preferred[type], ordinal);
    return item && resolveFromCache(cache, type, item->key) ? item->key.c_str() : nullptr;
}

const char *mcg_face_lineage_key(const MCGShape *shape, const char *key) {
    const auto *original = resolve(shape, TopAbs_FACE, key);
    if (!original) { return nullptr; }
    const auto &cache = ensureLookupCache(*shape);
    for (const auto &lineage : shape->faceLineage) {
        if (lineage.published && lineage.tag.shape.IsSame(*original)
            && resolveFromCache(cache, MCG_FACE, lineage.tag.key)) { return lineage.tag.key.c_str(); }
    }
    return nullptr;
}

const char *mcg_legacy_face_key(const MCGShape *shape, uint32_t ordinal, const char *current) {
    if (!shape || !current || shape->faceLineage.empty()) { return nullptr; }
    const auto &cache = ensureLookupCache(*shape);
    const auto *old = ordinalTag(cache.preferred[MCG_FACE], ordinal);
    if (!old || old->key == current) { return nullptr; }
    const auto *exact = resolveFromCache(cache, MCG_FACE, current);
    const auto *legacy = resolveFromCache(cache, MCG_FACE, old->key);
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
        const auto retained = subshapeKey("history", "retained", previousKey);
        const auto modified = subshapeKey("history", "modified", previousKey);
        const ShapeTag *descendant = nullptr;
        bool ambiguous = false;
        forEachTag(*shape, [&](const ShapeTag &record) {
            if (ambiguous || record.shape.ShapeType() != TopAbs_FACE
                || (record.key != retained && record.key != modified)) { return; }
            if (descendant && !descendant->shape.IsSame(record.shape)) { ambiguous = true; return; }
            descendant = &record;
        });
        if (!ambiguous && descendant) { *out = mcg_subshape_key(shape, MCG_FACE, descendant->ordinal); }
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
    if (use.IsNull() || !isOriented(use)) { return std::nullopt; }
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

struct HoleTermination {
    gp_Pln plane;
    gp_Pnt mouth;
    gp_Vec inward;
    double length;
};

MCGStatus trimHoleTool(MCGShape &cutter, const HoleTermination &termination, size_t position);

std::vector<TopoDS_Shape> holeInspectionTools(const TopoDS_Shape &stock, const std::vector<gp_Pnt> &mouths,
                                              const gp_Vec &outward, MCGHoleTool tool, double pointDepth,
                                              const std::optional<gp_Pln> &endPlane) {
    // Probe just across each open end as well. A flush cap fills the opening
    // without adding volume inside the original cutter or altering its walls.
    constexpr double portDepth = 0.0001;
    const gp_Vec inward = -outward;
    std::optional<gp_Pln> obliqueGuard;
    if (endPlane) {
        const gp_Vec normal(endPlane->Axis().Direction());
        const double incidence = inward.Dot(normal);
        if (std::abs(incidence) <= 1e-9) { return {}; }
        const auto depthAt = [&](const gp_Pnt &mouth) {
            return gp_Vec(mouth, endPlane->Location()).Dot(normal) / incidence;
        };
        const double gradient = inward.CrossMagnitude(normal) / std::abs(incidence);
        tool.length = depthAt(mouths.front()) + portDepth;
        if (gradient > 1e-12) {
            double farthest = tool.length;
            for (const auto &mouth : mouths) { farthest = std::max(farthest, depthAt(mouth) + portDepth); }
            tool.length = farthest + (tool.diameter / 2) * gradient + 0.01;
            // Use the same end plane for every copy, with only the flush-cap guard beyond it.
            obliqueGuard = endPlane->Translated(inward * portDepth);
        }
    } else if (tool.length == 0) {
        // Through holes use the original stock extent.
        const auto bounds = boundedBox(stock);
        if (!bounds) { return {}; }
        const auto low = bounds->CornerMin(), high = bounds->CornerMax();
        const gp_Pnt bottom(outward.X() >= 0 ? low.X() : high.X(), outward.Y() >= 0 ? low.Y() : high.Y(),
                            outward.Z() >= 0 ? low.Z() : high.Z());
        tool.length = std::max(0.001, tool.entranceDepth + 0.001);
        for (const auto &mouth : mouths) { tool.length = std::max(tool.length, gp_Vec(bottom, mouth).Dot(outward)); }
        tool.length += portDepth;
    }

    const gp_Ax2 placement(mouths.front(), gp_Dir(outward));
    const MCGFrame frame{toPoint(placement.Location()), toPoint(gp_Vec(placement.XDirection())),
                         toPoint(gp_Vec(placement.YDirection()))};
    MCGShape *rawTool = nullptr;
    const auto built = makeHoleTool(frame, tool, pointDepth > 0 ? std::optional(pointDepth) : std::nullopt,
                                    "cavity-inspection", &rawTool);
    const std::unique_ptr<MCGShape> guardTool(rawTool);
    if (built.code != MCG_OK || !guardTool) { return {}; }
    const double mouthRadius = (tool.entrance == MCG_HOLE_STANDARD ? tool.diameter : tool.entranceDiameter) / 2;
    const auto mouthGuard = BRepPrimAPI_MakeCylinder(placement, mouthRadius, portDepth).Shape();
    std::vector<TopoDS_Shape> tools;
    tools.reserve(2 * mouths.size());
    for (size_t i = 0; i < mouths.size(); ++i) {
        const auto &mouth = mouths[i];
        const auto shift = translationLocation(gp_Vec(mouths.front(), mouth));
        auto cavity = guardTool->solid.Moved(shift);
        if (obliqueGuard) {
            MCGShape cutter{std::move(cavity)};
            const HoleTermination termination{*obliqueGuard, mouth, inward, tool.length};
            if (trimHoleTool(cutter, termination, i + 1).code != MCG_OK) { return {}; }
            cavity = std::move(cutter.solid);
        }
        tools.push_back(std::move(cavity));
        tools.push_back(mouthGuard.Moved(shift));
    }
    return tools;
}

bool addedMaterialStaysOutsideHoles(const TopoDS_Shape &before, const TopoDS_Shape &after,
                                    const std::vector<TopoDS_Shape> &tools) {
    Bnd_Box bounds;
    BRepBndLib::Add(after, bounds, false);
    if (bounds.IsVoid() || bounds.IsOpen()) { return false; }
    const auto local = localCenterLocation(bounds);
    const auto additions = evalBoolean<BRepAlgoAPI_Cut>(after.Moved(local), before.Moved(local));
    if (!additions) { return false; }

    const auto added = mapShapes(*additions, TopAbs_SOLID);
    if (added.IsEmpty()) { return true; }
    Bnd_Box addedBounds;
    BRepBndLib::Add(*additions, addedBounds, false);
    for (const auto &tool : tools) {
        const auto localTool = tool.Moved(local);
        Bnd_Box toolBounds;
        BRepBndLib::Add(localTool, toolBounds, false);
        if (addedBounds.IsOut(toolBounds)) { continue; }
        const auto touches = evalBoolean<BRepAlgoAPI_Common>(*additions, localTool);
        if (!touches || TopExp_Explorer(*touches, TopAbs_SOLID).More()) { return false; }
    }
    return true;
}

MCGStatus holeInspectionLayout(const MCGPoint *centers, size_t count, MCGPoint outward, MCGHoleTool tool,
                               const MCGPlane *endPlane, std::vector<gp_Pnt> &mouths, gp_Vec &holeOutward,
                               std::optional<gp_Pln> &termination) {
    const double entranceRadius = (tool.entrance == MCG_HOLE_STANDARD ? tool.diameter : tool.entranceDiameter) / 2;
    holeOutward = toVec(outward);
    if (!std::isfinite(holeOutward.Magnitude()) || holeOutward.Magnitude() <= Precision::Confusion() || !dimension(entranceRadius)) {
        return status(MCG_INVALID_INPUT, "The hole inspection frame is invalid.");
    }
    holeOutward.Normalize();
    if (endPlane) {
        gp_Pnt origin; gp_Dir normal;
        if (!parseOriginNormal(endPlane->origin, endPlane->normal, origin, normal)) {
            return status(MCG_INVALID_INPUT, "The hole inspection end plane is invalid.", MCG_INPUT_HOLE_END_FACE);
        }
        termination.emplace(origin, normal);
    }
    mouths.reserve(count);
    for (size_t i = 0; i < count; ++i) {
        if (!isFinite(centers[i])) { return status(MCG_INVALID_INPUT, "The hole centers must be finite."); }
        mouths.push_back(toPnt(centers[i]));
    }
    return status();
}

MCGStatus holeInspectionPlacement(const MCGHoleFaceStep &step, gp_Trsf &placement) {
    if (step.kind == MCG_HOLE_FACE_MOVE) {
        const auto &q = step.rotation;
        placement.SetRotation(gp_Quaternion(q.x, q.y, q.z, q.w));
        placement.SetTranslationPart(toVec(step.translation));
    } else if (step.kind == MCG_HOLE_FACE_SCALE) {
        if (!std::isfinite(step.scale) || step.scale <= 0 || step.scale == 1 || !isFinite(step.pivot)) {
            return status(MCG_INVALID_INPUT, "The hole inspection scale is invalid.");
        }
        placement.SetScale(toPnt(step.pivot), step.scale);
    } else if (step.kind == MCG_HOLE_FACE_REFLECT) {
        gp_Pnt origin;
        gp_Dir normal;
        if (!parseOriginNormal(step.mirror.origin, step.mirror.normal, origin, normal)) {
            return status(MCG_INVALID_INPUT, "The hole inspection mirror plane is invalid.");
        }
        placement.SetMirror(gp_Ax2(origin, normal));
    }
    if (!isFinite(toPoint(placement.TranslationPart()))) {
        return status(MCG_INVALID_INPUT, "The hole inspection placement is out of range.");
    }
    return status();
}

bool moveHoleInspectionTools(std::vector<TopoDS_Shape> &tools, const MCGHoleFaceStep &step, const gp_Trsf &placement) {
    if (!tools.empty() && step.kind == MCG_HOLE_FACE_MOVE) {
        const TopLoc_Location location(placement);
        for (auto &tool : tools) { tool = tool.Moved(location); }
    } else if (step.kind == MCG_HOLE_FACE_SCALE || step.kind == MCG_HOLE_FACE_REFLECT) {
        for (auto &tool : tools) {
            BRepBuilderAPI_Transform transformed(tool, placement, true);
            if (!transformed.IsDone() || transformed.Shape().IsNull()) { return false; }
            tool = transformed.Shape();
        }
    }
    return true;
}

bool inspectionGuardClearsIntersection(const TopoDS_Shape &guard, const TopoDS_Shape &retained,
                                       const Bnd_Box &retainedBounds) {
    const auto bounds = boundedBox(guard, true);
    if (!bounds) { return false; }
    if (bounds->Distance(retainedBounds) > tolerance) { return true; }

    const auto local = localCenterLocation(*bounds);
    const auto inspection = guard.Moved(local), body = retained.Moved(local);
    BRepExtrema_DistShapeShape gap(inspection, body);
    if (!gap.IsDone() || gap.InnerSolution() || !std::isfinite(gap.Value()) || gap.Value() <= tolerance) { return false; }

    // A wholly removed machining region must clear the retained material and its boundary.
    // A bore that still exists can have an empty solid common and a touching wall.
    const auto common = evalBoolean<BRepAlgoAPI_Common>(inspection, body);
    return common && !TopoDS_Iterator(*common).More();
}

bool coincidentCavityTrim(const TopoDS_Shape &before, const TopoDS_Shape &after) {
    if (before.IsEqual(after)) { return true; }
    if (!isOriented(before) || before.Orientation() != after.Orientation()) { return false; }
    TopLoc_Location beforeLocation, afterLocation;
    const auto &surface = BRep_Tool::Surface(TopoDS::Face(before), beforeLocation);
    if (surface.IsNull() || surface != BRep_Tool::Surface(TopoDS::Face(after), afterLocation)
        || beforeLocation != afterLocation) { return false; }

    const double area = surfaceArea(before), afterArea = surfaceArea(after);
    const double threshold = std::max(Precision::SquareConfusion(), area * 1e-9);
    if (!std::isfinite(area) || area <= 0 || !std::isfinite(afterArea)
        || std::abs(afterArea - area) > threshold) { return false; }
    const auto common = evalBoolean<BRepAlgoAPI_Common>(before, after);
    return common && std::abs(surfaceArea(*common) - area) <= threshold;
}

int uniqueCoincidentCavityTrim(const TopoDS_Shape &before, const ShapeMap &candidates) {
    int match = 0;
    for (int ordinal = 1; ordinal <= candidates.Extent(); ++ordinal) {
        if (!coincidentCavityTrim(before, candidates(ordinal))) { continue; }
        if (match) { return 0; }
        match = ordinal;
    }
    return match;
}

MCGStatus checkHoleFaces(const MCGShape *stock, const MCGShape *drilled, const MCGPoint *centers, size_t centerCount,
                         MCGPoint outward, MCGHoleTool tool, double pointDepth, const MCGPlane *endPlane,
                         const MCGHoleFaceStep *steps, size_t count, int32_t *unchanged, bool selectedOnly) {
    if (!stock || !drilled || !centers || !centerCount || centerCount > 100 || !unchanged || (count && !steps)) {
        return status(MCG_INVALID_INPUT, "Stock, the drilled body, and its subsequent versions are required.");
    }
    *unchanged = 0;
    return guarded([&] {
        const double entranceRadius = (tool.entrance == MCG_HOLE_STANDARD ? tool.diameter : tool.entranceDiameter) / 2;
        gp_Vec holeOutward;
        std::optional<gp_Pln> termination;
        std::vector<gp_Pnt> mouths;
        const auto layout = holeInspectionLayout(centers, centerCount, outward, tool, endPlane, mouths, holeOutward, termination);
        if (layout.code != MCG_OK) { return layout; }

        // Trimmed stock faces keep their supporting surfaces. An inherited wall can
        // be part of the authored cavity, as when a counterbore reuses an old seat.
        std::map<const Geom_Surface *, std::vector<TopLoc_Location>> stockSurfaces;
        for (TopExp_Explorer explorer(stock->solid, TopAbs_FACE); explorer.More(); explorer.Next()) {
            TopLoc_Location location;
            stockSurfaces[BRep_Tool::Surface(TopoDS::Face(explorer.Current()), location).get()].push_back(location);
        }

        std::vector<TopoDS_Shape> tools;
        const auto prepareTools = [&] {
            if (tools.empty()) { tools = holeInspectionTools(stock->solid, mouths, holeOutward, tool, pointDepth, termination); }
            return tools.size() == 2 * centerCount;
        };
        gp_Trsf local;
        local.SetDisplacement(gp_Ax3(mouths.front(), gp_Dir(holeOutward)), gp_Ax3());
        const TopLoc_Location axialFrame(local);
        std::vector<Bnd_Box> cavityBounds(centerCount);
        auto currentFaces = mapShapes(drilled->solid, TopAbs_FACE);
        std::set<int> protectedFaces;
        std::map<int, gp_Ax1> roundWalls;
        std::vector<bool> witnessed(centerCount);
        for (int ordinal = 1; ordinal <= currentFaces.Extent(); ++ordinal) {
            const auto &face = TopoDS::Face(currentFaces(ordinal));
            TopLoc_Location location;
            const auto &surface = BRep_Tool::Surface(face, location);
            if (surface.IsNull()) { return status(); }
            const auto found = stockSurfaces.find(surface.get());
            const bool inherited = found != stockSurfaces.end()
                && std::find(found->second.begin(), found->second.end(), location) != found->second.end();
            if (!selectedOnly && !inherited) { protectedFaces.insert(ordinal); }
            const BRepAdaptor_Surface adaptor(face);
            const auto type = adaptor.GetType();
            if (type != GeomAbs_Cylinder && type != GeomAbs_Cone) { continue; }
            const auto axis = type == GeomAbs_Cylinder ? adaptor.Cylinder().Axis() : adaptor.Cone().Axis();
            if (std::abs(gp_Vec(axis.Direction()).Dot(holeOutward)) < 1 - 1e-10) { continue; }
            const gp_Lin line(axis);
            std::vector<size_t> matching;
            for (size_t i = 0; i < mouths.size(); ++i) { if (line.Distance(mouths[i]) <= tolerance) { matching.push_back(i); } }
            if (matching.empty()) { continue; }
            if (matching.size() != 1 || !isOriented(face)) { return status(); }
            const double u = (adaptor.FirstUParameter() + adaptor.LastUParameter()) / 2;
            const double v = (adaptor.FirstVParameter() + adaptor.LastVParameter()) / 2;
            if (!std::isfinite(u) || !std::isfinite(v)) { return status(); }
            gp_Pnt point; gp_Vec du, dv;
            adaptor.D1(u, v, point, du, dv);
            auto normal = du.Crossed(dv);
            if (face.Orientation() == TopAbs_REVERSED) { normal.Reverse(); }
            const auto radial = radialFrom(axis, point);
            if (normal.Magnitude() <= Precision::Confusion() || radial.Magnitude() <= Precision::Confusion()) { return status(); }
            const auto side = normal.Normalized().Dot(radial.Normalized());
            if (std::abs(side) <= Precision::Angular()) { return status(); }
            if (side > 0) { continue; }
            const size_t position = matching.front();
            if (inherited) {
                // Coaxial recesses from opposite sides can be separated by solid
                // stock. Include an inherited wall only if its axial trim reaches
                // this position's cutter or opening, including the end guard.
                if (!prepareTools()) { return status(); }
                auto &cavity = cavityBounds[position];
                if (cavity.IsVoid()) {
                    BRepBndLib::AddOptimal(tools[position * 2].Moved(axialFrame), cavity, false, true);
                    BRepBndLib::AddOptimal(tools[position * 2 + 1].Moved(axialFrame), cavity, false, true);
                }
                Bnd_Box wall;
                BRepBndLib::AddOptimal(face.Moved(axialFrame), wall, false, true);
                if (wall.IsVoid() || wall.IsOpen() || cavity.IsVoid() || cavity.IsOpen()) { return status(); }
                if (wall.CornerMax().Z() < cavity.CornerMin().Z() - tolerance
                    || wall.CornerMin().Z() > cavity.CornerMax().Z() + tolerance) { continue; }
            }
            roundWalls.emplace(ordinal, axis);
            protectedFaces.insert(ordinal);
            if (radial.Magnitude() <= entranceRadius + tolerance) { witnessed[position] = true; }
        }
        if (std::find(witnessed.begin(), witnessed.end(), false) != witnessed.end()) { return status(); }

        const auto adjacent = edgeFaceMap(drilled->solid);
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
                const auto inside = supportPlane(face, plane) ? planarTrimFacesCavity(face, edge, plane, axis) : std::nullopt;
                if (!inside) { return status(); }
                if (*inside) { protectedFaces.insert(neighbor); }
            }
        }

        std::vector<TopoDS_Shape> witnesses; witnesses.reserve(protectedFaces.size());
        for (const auto ordinal : protectedFaces) { witnesses.push_back(currentFaces(ordinal)); }
        const auto addsMaterial = [](const auto &step) {
            return step.kind == MCG_HOLE_FACE_JOIN || step.kind == MCG_HOLE_FACE_UNION;
        };
        const bool needsOccupancy = count && std::any_of(steps, steps + count, addsMaterial);
        if (needsOccupancy && !prepareTools()) { return status(); }
        const auto *current = drilled;
        for (size_t i = 0; i < count; ++i) {
            const auto &step = steps[i];
            const auto *next = step.solid;
            if (!next) { return status(MCG_INVALID_INPUT, "A subsequent body version is missing."); }
            const bool moved = step.kind == MCG_HOLE_FACE_MOVE;
            const bool scaled = step.kind == MCG_HOLE_FACE_SCALE;
            const bool reflected = step.kind == MCG_HOLE_FACE_REFLECT;
            const bool united = step.kind == MCG_HOLE_FACE_UNION;
            const bool allowsCoincidentTrim = step.kind == MCG_HOLE_FACE_INTERSECTION || united;
            gp_Trsf placement;
            if (const auto placed = holeInspectionPlacement(step, placement); placed.code != MCG_OK) { return placed; }
            auto nextFaces = mapShapes(next->solid, TopAbs_FACE);
            std::set<int> seen;
            for (auto &face : witnesses) {
                int ordinal = 0;
                if (moved || scaled || reflected || (allowsCoincidentTrim && !nextFaces.Contains(face))) {
                    const auto prior = currentFaces.FindIndex(face);
                    const auto *key = prior ? mcg_subshape_key(current, MCG_FACE, static_cast<uint32_t>(prior)) : nullptr;
                    const char *following = nullptr;
                    if (!key) { return status(); }
                    if (const auto mapped = mcg_follow_face(next, key, &following); mapped.code != MCG_OK) { return mapped; }
                    const auto *candidate = following ? resolve(next, TopAbs_FACE, following) : nullptr;
                    ordinal = candidate ? nextFaces.FindIndex(*candidate) : 0;
                    if (ordinal && allowsCoincidentTrim && !coincidentCavityTrim(face, nextFaces(ordinal))) { ordinal = 0; }
                    // A repeated Union input can make lineage ambiguous even when exactly one unchanged trim survives.
                    if (!ordinal && united) { ordinal = uniqueCoincidentCavityTrim(face, nextFaces); }
                } else {
                    // Only the exact same oriented trim guarantees the bore did not change.
                    ordinal = nextFaces.FindIndex(face);
                    if (ordinal && !face.IsEqual(nextFaces(ordinal))) { return status(); }
                }
                if (!ordinal || !seen.insert(ordinal).second) { return status(); }
                face = nextFaces(ordinal);
            }
            if (needsOccupancy && !moveHoleInspectionTools(tools, step, placement)) { return status(); }
            // A pin can enter the bore without touching any original wall or floor.
            if (addsMaterial(step) && !addedMaterialStaysOutsideHoles(current->solid, next->solid, tools)) {
                return status();
            }
            current = next;
            currentFaces = std::move(nextFaces);
        }
        *unchanged = 1;
        return status();
    });
}
}

MCGStatus mcg_hole_faces_unchanged(const MCGShape *stock, const MCGShape *drilled,
                                   const MCGPoint *centers, size_t centerCount, MCGPoint outward,
                                   MCGHoleTool tool, double pointDepth, const MCGPlane *endPlane,
                                   const MCGHoleFaceStep *steps, size_t count, int32_t *unchanged) {
    return checkHoleFaces(stock, drilled, centers, centerCount, outward, tool, pointDepth, endPlane, steps, count, unchanged, false);
}

MCGStatus mcg_hole_selected_faces_unchanged(const MCGShape *stock, const MCGShape *drilled,
                                            const MCGPoint *centers, size_t centerCount, MCGPoint outward,
                                            MCGHoleTool tool, double pointDepth, const MCGPlane *endPlane,
                                            const MCGHoleFaceStep *steps, size_t count, int32_t *unchanged) {
    return checkHoleFaces(stock, drilled, centers, centerCount, outward, tool, pointDepth, endPlane, steps, count, unchanged, true);
}

MCGStatus mcg_hole_positions_discarded_by_clipping(const MCGShape *stock, const MCGPoint *centers, size_t centerCount,
                                                  MCGPoint outward, MCGHoleTool tool, double pointDepth,
                                                  const MCGPlane *endPlane, const MCGHoleFaceStep *steps,
                                                  size_t count, uint8_t *discarded) {
    if (!stock || !centers || !centerCount || centerCount > 100 || !discarded || (count && !steps)) {
        return status(MCG_INVALID_INPUT, "Stock, the hole positions, and the clipping history are required.");
    }
    std::fill_n(discarded, centerCount, 0);
    while (count && steps[count - 1].kind != MCG_HOLE_FACE_SPLIT && steps[count - 1].kind != MCG_HOLE_FACE_INTERSECTION) { --count; }
    if (!count) { return status(); }
    return guarded([&] {
        gp_Vec holeOutward;
        std::optional<gp_Pln> termination;
        std::vector<gp_Pnt> mouths;
        const auto layout = holeInspectionLayout(centers, centerCount, outward, tool, endPlane, mouths, holeOutward, termination);
        if (layout.code != MCG_OK) { return layout; }
        auto tools = holeInspectionTools(stock->solid, mouths, holeOutward, tool, pointDepth, termination);
        if (tools.size() != 2 * centerCount) { return status(); }
        for (size_t i = 0; i < count; ++i) {
            const auto &step = steps[i];
            if (step.kind == MCG_HOLE_FACE_INTERSECTION) {
                if (!step.solid) { return status(MCG_INVALID_INPUT, "The intersected body is missing."); }
                const auto &retained = step.solid->solid;
                const auto bounds = boundedBox(retained, true);
                if (!bounds) { continue; }
                for (size_t position = 0; position < centerCount; ++position) {
                    if (!discarded[position] && inspectionGuardClearsIntersection(tools[position * 2], retained, *bounds)
                        && inspectionGuardClearsIntersection(tools[position * 2 + 1], retained, *bounds)) { discarded[position] = 1; }
                }
                continue;
            }
            if (step.kind != MCG_HOLE_FACE_SPLIT) {
                gp_Trsf placement;
                if (const auto placed = holeInspectionPlacement(step, placement); placed.code != MCG_OK) { return placed; }
                if (!moveHoleInspectionTools(tools, step, placement)) { return status(); }
                continue;
            }
            gp_Pnt origin;
            gp_Dir inward;
            if (!parseOriginNormal(step.split.origin, step.split.normal, origin, inward)) {
                return status(MCG_INVALID_INPUT, "The hole inspection split plane is invalid.");
            }
            gp_Trsf local;
            local.SetDisplacement(gp_Ax3(origin, inward), gp_Ax3());
            const TopLoc_Location localization(local);
            for (size_t position = 0; position < centerCount; ++position) {
                if (discarded[position]) { continue; }
                Bnd_Box bounds;
                BRepBndLib::AddOptimal(tools[position * 2].Moved(localization), bounds, false, true);
                BRepBndLib::AddOptimal(tools[position * 2 + 1].Moved(localization), bounds, false, true);
                if (!bounds.IsVoid() && !bounds.IsOpen() && bounds.CornerMax().Z() < -tolerance) { discarded[position] = 1; }
            }
        }
        return status();
    });
}

const char *mcg_stable_subshape_key(const MCGShape *shape, MCGSubshape type, const char *key) {
    if (!shape || type < MCG_FACE || type > MCG_VERTEX || shape->stableTags.empty()) { return nullptr; }
    const auto shapeType = selectable[type];
    const auto *original = resolve(shape, shapeType, key);
    if (!original) { return nullptr; }
    const auto &cache = ensureLookupCache(*shape);
    for (const auto &item : shape->stableTags) {
        if (item.shape.IsSame(*original) && item.key != key && resolveFromCache(cache, type, item.key)) {
            return item.key.c_str();
        }
    }
    return nullptr;
}

const char *mcg_legacy_edge_key(const MCGShape *shape, uint32_t ordinal, const char *current) {
    if (!shape || !current || shape->stableTags.empty()) { return nullptr; }
    const auto &cache = ensureLookupCache(*shape);
    const auto *old = ordinalTag(cache.raw[MCG_EDGE], ordinal);
    // An old key can collide or have been replaced by the naming stream for
    // this exact edge. Only report it when the normal B-rep resolver agrees.
    return old && old->key != current && resolveFromCache(cache, MCG_EDGE, old->key) ? old->key.c_str() : nullptr;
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
            if (alias.shape.ShapeType() == TopAbs_EDGE) { aliases[(*count)++] = {alias.key.c_str(), alias.ordinal}; }
        }
        return status();
    });
}
size_t mcg_rigid_face_alias_capacity(const MCGShape *shape) {
    if (!shape) { return 0; }
    return std::count_if(shape->rigidReferenceAliases.begin(), shape->rigidReferenceAliases.end(),
                         [](const ShapeTag &a) { return a.shape.ShapeType() == TopAbs_FACE; });
}
MCGStatus mcg_rigid_face_aliases(const MCGShape *shape, MCGFaceAlias *aliases, size_t capacity, size_t *count) {
    if (!count) { return status(MCG_INVALID_INPUT, "A face alias count is required."); }
    *count = 0;
    const auto required = mcg_rigid_face_alias_capacity(shape);
    if (!shape || (required > 0 && !aliases) || capacity < required) {
        return status(MCG_INVALID_INPUT, "A face alias buffer of the required capacity is needed.");
    }
    for (const auto &alias : shape->rigidReferenceAliases) {
        if (alias.shape.ShapeType() == TopAbs_FACE) { aliases[(*count)++] = {alias.key.c_str(), alias.ordinal}; }
    }
    return status();
}

namespace {
MCGStatus resolvePlanarFace(const MCGShape *shape, const char *key, TopoDS_Face &face, gp_Pln &plane,
                            bool fromSolid = false, uint32_t meshOrdinal = 0) {
    const auto match = inspectionSubshape(shape, TopAbs_FACE, key, fromSolid ? 0 : meshOrdinal);
    if (match.IsNull()) { return status(MCG_REFERENCE_ERROR, "The support face is missing or ambiguous.", MCG_INPUT_SUPPORT); }
    if (fromSolid) {
        const auto faces = mapShapes(shape->solid, TopAbs_FACE);
        const auto ordinal = faces.FindIndex(match);
        if (!ordinal) { return status(MCG_REFERENCE_ERROR, "The support face is missing or ambiguous.", MCG_INPUT_SUPPORT); }
        // A lookup alias identifies the topology. Take its orientation from the solid.
        face = TopoDS::Face(faces(ordinal));
    } else {
        face = TopoDS::Face(match);
    }
    return supportPlane(face, plane)
        ? status() : status(MCG_REFERENCE_ERROR, "The support face must be planar.", MCG_INPUT_SUPPORT);
}
}

MCGStatus mcg_face_plane(const MCGShape *shape, const char *key, uint32_t meshOrdinal, MCGPlane *out) {
    if (!out) { return status(MCG_INVALID_INPUT, "A plane output is required."); }
    return guarded([&] {
        TopoDS_Face face; gp_Pln plane;
        if (const auto support = resolvePlanarFace(shape, key, face, plane, false, meshOrdinal); support.code != MCG_OK) { return support; }
        *out = {toPoint(plane.Location()), toPoint(plane.Axis().Direction())};
        return status();
    });
}

namespace {

template <typename T>
MCGStatus writeBuffer(const std::vector<T> &matches, T *out, size_t capacity, size_t *count, const char *tooSmallMessage) {
    *count = matches.size();
    if (out) {
        if (capacity < matches.size()) { return status(MCG_INVALID_INPUT, tooSmallMessage); }
        std::copy(matches.begin(), matches.end(), out);
    }
    return status();
}

MCGStatus initOrdinalOutput(uint32_t *ordinals, size_t capacity, size_t *count, const char *missing) {
    if (!count || (!ordinals && capacity)) { return status(MCG_INVALID_INPUT, missing); }
    *count = 0;
    return status();
}

std::optional<std::array<gp_Pnt, 2>> straightEdgeEndpoints(const TopoDS_Edge &edge, const gp_Pln *plane = nullptr) {
    if (!isOriented(edge) || !isGeometricEdge(edge)) { return std::nullopt; }
    const BRepAdaptor_Curve curve(edge);
    if (curve.GetType() != GeomAbs_Line) { return std::nullopt; }
    const auto first = curve.FirstParameter(), last = curve.LastParameter();
    if (last <= first || !std::isfinite(last - first)) { return std::nullopt; }
    const auto a = curve.Value(first), b = curve.Value(last);
    const auto squareLength = a.SquareDistance(b);
    if (!std::isfinite(squareLength) || squareLength <= Precision::SquareConfusion()) { return std::nullopt; }
    if (plane && (plane->Distance(a) > tolerance || plane->Distance(b) > tolerance
        || std::abs(curve.Line().Direction().Dot(plane->Axis().Direction())) > 1e-6)) { return std::nullopt; }
    return edge.Orientation() == TopAbs_REVERSED ? std::array{b, a} : std::array{a, b};
}
bool pointOnPlanarFace(const TopoDS_Face &face, const gp_Pnt &point) {
    const auto state = BRepClass_FaceClassifier(face, point, tolerance).State();
    return state == TopAbs_IN || state == TopAbs_ON;
}
}

MCGStatus mcg_face_hinge_edges(const MCGShape *shape, const char *faceKey,
                               uint32_t *ordinals, size_t capacity, size_t *count) {
    if (const auto r = initOrdinalOutput(ordinals, capacity, count, "An edge count and a valid ordinal buffer are required."); r.code != MCG_OK) { return r; }
    return guarded([&] {
        TopoDS_Face face; gp_Pln plane;
        if (const auto support = resolvePlanarFace(shape, faceKey, face, plane, true); support.code != MCG_OK) { return support; }
        const auto edges = mapShapes(shape->solid, TopAbs_EDGE);
        std::map<uint32_t, TopoDS_Edge> uses;
        for (TopExp_Explorer iter(face, TopAbs_EDGE); iter.More(); iter.Next()) {
            const auto &edge = TopoDS::Edge(iter.Current());
            const auto ordinal = static_cast<uint32_t>(edges.FindIndex(edge));
            if (!ordinal) { continue; }
            // Repeated uses of one edge do not define a unique boundary direction.
            if (auto [entry, unique] = uses.try_emplace(ordinal, edge); !unique) { entry->second.Nullify(); }
        }
        std::vector<uint32_t> matches;
        for (const auto &[ordinal, edge] : uses) {
            if (!edge.IsNull() && mcg_subshape_key(shape, MCG_EDGE, ordinal) && straightEdgeEndpoints(edge, &plane)) {
                matches.push_back(ordinal);
            }
        }
        return writeBuffer(matches, ordinals, capacity, count, "The hinge edge ordinal buffer is too small.");
    });
}

MCGStatus mcg_face_boundary_edges(const MCGShape *shape, const char *faceKey, int32_t outerOnly,
                                  uint32_t *ordinals, size_t capacity, size_t *count) {
    if (const auto r = initOrdinalOutput(ordinals, capacity, count, "An edge count and a valid ordinal buffer are required."); r.code != MCG_OK) { return r; }
    return guarded([&] {
        TopoDS_Face face; gp_Pln plane;
        if (const auto support = resolvePlanarFace(shape, faceKey, face, plane, true); support.code != MCG_OK) { return support; }
        const auto outer = outerOnly ? BRepTools::OuterWire(face) : TopoDS_Wire();
        if (outerOnly && outer.IsNull()) {
            return status(MCG_UNSUPPORTED_TOPOLOGY, "The face has no outer boundary.", MCG_INPUT_SUPPORT);
        }
        const auto solidEdges = mapShapes(shape->solid, TopAbs_EDGE);
        std::set<uint32_t> boundary;
        for (TopoDS_Iterator wires(face); wires.More(); wires.Next()) {
            const auto &wire = wires.Value();
            if (!isOriented(wire) || (outerOnly && !wire.IsSame(outer))) { continue; }
            if (wire.ShapeType() != TopAbs_WIRE || !BRep_Tool::IsClosed(wire)) {
                return status(MCG_UNSUPPORTED_TOPOLOGY, "The face boundary must contain closed wires.", MCG_INPUT_SUPPORT);
            }
            bool hasEdges = false;
            for (TopoDS_Iterator edges(wire); edges.More(); edges.Next()) {
                const auto &item = edges.Value();
                if (!isOriented(item)) { continue; }
                if (item.ShapeType() != TopAbs_EDGE) {
                    return status(MCG_UNSUPPORTED_TOPOLOGY, "The face boundary does not contain ordinary edges.", MCG_INPUT_EDGES);
                }
                const auto &edge = TopoDS::Edge(item);
                if (!isGeometricEdge(edge)) {
                    return status(MCG_UNSUPPORTED_TOPOLOGY, "The face has a degenerate boundary edge.", MCG_INPUT_EDGES);
                }
                const auto ordinal = static_cast<uint32_t>(solidEdges.FindIndex(edge));
                if (!ordinal || !mcg_subshape_key(shape, MCG_EDGE, ordinal) || !boundary.insert(ordinal).second) {
                    return status(MCG_REFERENCE_ERROR, "A face boundary edge is missing or ambiguous.", MCG_INPUT_EDGES);
                }
                hasEdges = true;
            }
            if (!hasEdges) { return status(MCG_UNSUPPORTED_TOPOLOGY, "The face has an empty boundary wire.", MCG_INPUT_SUPPORT); }
        }
        if (boundary.empty()) { return status(MCG_UNSUPPORTED_TOPOLOGY, "The face has no closed boundary.", MCG_INPUT_SUPPORT); }
        return writeBuffer(std::vector<uint32_t>(boundary.begin(), boundary.end()), ordinals, capacity, count,
                           "The face boundary edge buffer is too small.");
    });
}

MCGStatus mcg_projection_boundary_edges(const MCGShape *shape, const char *faceKey,
                                        uint32_t *ordinals, size_t capacity, size_t *count) {
    return mcg_face_boundary_edges(shape, faceKey, 0, ordinals, capacity, count);
}

MCGStatus mcg_face_hinge(const MCGShape *shape, const char *faceKey, const char *edgeKey,
                         MCGPoint *start, MCGPoint *end, MCGPoint *normal) {
    if (!start || !end || !normal) { return status(MCG_INVALID_INPUT, "Endpoints and a normal output are required."); }
    return guarded([&] {
        TopoDS_Face face; gp_Pln plane;
        if (const auto support = resolvePlanarFace(shape, faceKey, face, plane, true); support.code != MCG_OK) { return support; }
        const auto *match = resolve(shape, TopAbs_EDGE, edgeKey);
        if (!match) { return status(MCG_REFERENCE_ERROR, "The hinge edge is missing or ambiguous.", MCG_INPUT_EDGES); }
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
        if (!endpoints) { return status(MCG_REFERENCE_ERROR, "Choose a straight boundary edge on the support face.", MCG_INPUT_EDGES); }
        *start = toPoint((*endpoints)[0]); *end = toPoint((*endpoints)[1]); *normal = toPoint(plane.Axis().Direction());
        return status();
    });
}

MCGStatus mcg_verify_extrusion_face_coverage(const MCGCurve *curves, size_t count, MCGFrame frame,
                                             const MCGShape *endShape, const char *faceKey, double direction) {
    if (!curves || !count) { return status(MCG_MISSING_INPUT, "Select a profile to extrude.", MCG_INPUT_PROFILE); }
    if (direction != 1 && direction != -1) {
        return status(MCG_INVALID_INPUT, "Choose a single extrusion direction.", MCG_INPUT_SUPPORT);
    }
    return guarded([&] {
        TopoDS_Face face;
        gp_Pln termination;
        if (const auto resolved = resolvePlanarFace(endShape, faceKey, face, termination, true); resolved.code != MCG_OK) {
            return resolved;
        }
        const auto unverified = status(MCG_KERNEL_ERROR, "OCCT could not verify the projected profile on the selected face.",
                                       MCG_INPUT_SUPPORT);
        const auto uncovered = status(MCG_INVALID_INPUT, "The selected face does not cover the entire projected profile.",
                                      MCG_INPUT_SUPPORT);
        const auto bounds = boundedBox(face);
        if (!bounds || BRepTools::OuterWire(face).IsNull()) { return unverified; }
        const auto local = localCenterLocation(*bounds);
        const auto support = BRepBuilderAPI_Copy(face.Moved(local).Oriented(TopAbs_FORWARD), false, false).Shape();
        termination.Transform(local.Transformation());
        auto sketch = frameAx3(frame);
        sketch.Transform(local.Transformation());
        const gp_Vec travel = gp_Vec(sketch.Direction()) * direction;
        const gp_Vec normal(termination.Axis().Direction());
        const double incidence = travel.Dot(normal);
        if (std::abs(incidence) <= 1e-9) {
            return status(MCG_INVALID_INPUT, "Choose a face that the extrusion direction reaches.", MCG_INPUT_SUPPORT);
        }
        try {
            const gp_Pln sketchPlane(sketch);
            std::vector<ProfileCurve> analytic;
            analytic.reserve(count);
            for (size_t index = 0; index < count; ++index) { analytic.push_back(profileCurve(curves[index])); }
            const auto [nearest, farthest] = terminationTravel(curves, analytic, sketch, termination, incidence);
            if (farthest - nearest > kEnvelopeLimit || std::min(std::abs(nearest), std::abs(farthest)) > 2'000'000) {
                return uncovered;
            }
            const auto loops = classifiedProfileLoops(analytic, sketchPlane);
            const bool parallel = travel.CrossMagnitude(normal) <= 1e-12;
            for (size_t index = 0; index < loops.size(); ++index) {
                if (loops[index].containers.size() % 2 != 0) { continue; }
                const auto profile = profileFace(loops, index, sketchPlane);
                const double expectedArea = surfaceArea(profile, 1e-10) / std::abs(incidence);
                if (!(expectedArea > 0) || !std::isfinite(expectedArea)) { return unverified; }
                TopoDS_Shape footprint;
                if (parallel) {
                    footprint = profile.Moved(translationLocation(travel * (nearest + (farthest - nearest) / 2)));
                } else {
                    // Straddle the original face even when it lies at or behind
                    // the start plane. The separately offset sweep decides travel.
                    constexpr double clearance = 0.01;
                    const auto start = profile.Moved(translationLocation(travel * (nearest - clearance)));
                    BRepPrimAPI_MakePrism prism(start, travel * (farthest - nearest + 2 * clearance));
                    if (!prism.IsDone()) { return unverified; }
                    BRepAlgoAPI_Splitter splitter;
                    footprint = trimSweep(splitter, prism.Shape(), prism.FirstShape(), termination).second;
                }
                const double projectedArea = surfaceArea(footprint, 1e-10);
                if (!std::isfinite(projectedArea) || std::abs(projectedArea - expectedArea) > expectedArea * 1e-9) {
                    return unverified;
                }
                // Measure the uncovered material directly. Subtracting two
                // full areas can hide a small opening on a large face.
                const auto difference = evalBoolean<BRepAlgoAPI_Cut>(footprint.Oriented(TopAbs_FORWARD), support);
                if (!difference) { return unverified; }
                const double uncoveredArea = surfaceArea(*difference, 1e-10);
                if (!(uncoveredArea >= 0) || !std::isfinite(uncoveredArea)) { return unverified; }
                const double areaTolerance = std::min(projectedArea * 1e-5,
                    std::max(tolerance * tolerance, scaledRoundoff(64, projectedArea)));
                if (uncoveredArea > areaTolerance) { return uncovered; }
            }
            return status();
        } catch (const ProfileError &error) { return error.diagnostic(); }
    });
}

MCGStatus mcg_planar_face_contains(const MCGShape *shape, const char *key, uint32_t meshOrdinal,
                                   MCGPoint location, int32_t *contains) {
    if (!contains) { return status(MCG_INVALID_INPUT, "A containment output is required."); }
    *contains = 0;
    return guarded([&] {
        TopoDS_Face face; gp_Pln plane;
        if (const auto support = resolvePlanarFace(shape, key, face, plane, false, meshOrdinal); support.code != MCG_OK) { return support; }
        if (!inEnvelope(location, kEnvelopeLimit + tolerance)) { return status(); }
        const gp_Pnt p = toPnt(location);
        if (plane.Distance(p) <= tolerance) { *contains = pointOnPlanarFace(face, p); }
        return status();
    });
}

MCGStatus mcg_closest_point_on_planar_face(const MCGShape *shape, const char *key, MCGPoint location, MCGPoint *out) {
    if (!out || !isFinite(location)) { return status(MCG_INVALID_INPUT, "A finite placement point is required."); }
    return guarded([&] {
        TopoDS_Face face; gp_Pln plane;
        if (const auto support = resolvePlanarFace(shape, key, face, plane); support.code != MCG_OK) { return support; }
        const gp_Pnt candidate = toPnt(location);
        if (plane.Distance(candidate) <= tolerance && pointOnPlanarFace(face, candidate)) {
            *out = location;
            return status();
        }
        const BRepExtrema_DistShapeShape closest(BRepBuilderAPI_MakeVertex(candidate).Vertex(), face, Precision::Confusion());
        if (closest.IsDone()) {
            for (int index = 1; index <= closest.NbSolution(); ++index) {
                const auto &pointOnFace = closest.PointOnShape2(index);
                if (pointOnPlanarFace(face, pointOnFace)) { *out = toPoint(pointOnFace); return status(); }
            }
        }
        return status(MCG_REFERENCE_ERROR, "Could not place the hole center on the selected face.", MCG_INPUT_SUPPORT);
    });
}

namespace {
using StockDescendants = std::array<std::vector<uint32_t>, 2>;

void relocateBooleanGeometry(MCGShape &shape, const TopLoc_Location &location) {
    shape.solid.Move(location);
    if (shape.prismEnvelope) { shape.prismEnvelope->startCap.Move(location); }
    forEachMutableTag(shape, [&](ShapeTag &tag) { tag.shape.Move(location); });
}

MCGPoint shiftPoint(MCGPoint p, const gp_Vec &delta) {
    return {p.x + delta.X(), p.y + delta.Y(), p.z + delta.Z()};
}

MCGShape copyRelocated(const MCGShape &source, const TopLoc_Location &location) {
    auto copy = source;
    relocateBooleanGeometry(copy, location);
    return copy;
}

TopoDS_Shape placeLocalCopy(const TopoDS_Shape &shape, const TopLoc_Location &local, bool copyGeom = false) {
    return BRepBuilderAPI_Copy(shape.Moved(local), copyGeom, false).Shape();
}

bool parseQuaternionTransform(MCGQuaternion q, MCGPoint translation, gp_Trsf &out) {
    const double scale = std::max({std::abs(q.x), std::abs(q.y), std::abs(q.z), std::abs(q.w)});
    if (scale == 0 || !std::isfinite(q.x) || !std::isfinite(q.y) || !std::isfinite(q.z)
        || !std::isfinite(q.w) || !isFinite(translation)) { return false; }
    gp_Quaternion unit(q.x / scale, q.y / scale, q.z / scale, q.w / scale);
    unit.Normalize();
    out = gp_Trsf();
    out.SetRotation(unit);
    out.SetTranslationPart(toVec(translation));
    return true;
}

struct IsolatedLocalStock {
    MCGProperties before{};
    gp_Vec center;
    TopLoc_Location toLocal;
    MCGShape stock;

    static MCGStatus prepare(const MCGShape &target, bool copyTopology, IsolatedLocalStock &out,
                             MCGInputRole errorInput = MCG_INPUT_NONE) {
        auto valid = oneValidSolid(target, out.before);
        if (valid.code != MCG_OK) { if (errorInput != MCG_INPUT_NONE) { valid.input = errorInput; } return valid; }
        out.center = roundedCenter(out.before.minimum, out.before.maximum);
        out.toLocal = localCenterLocation(out.center);
        out.stock = copyRelocated(target, out.toLocal);
        if (copyTopology) {
            BRepBuilderAPI_Copy copy(out.stock.solid, false, false);
            out.stock.solid = copy.Shape();
            forEachMutableTag(out.stock, [&](ShapeTag &tag) { tag.shape = copy.ModifiedShape(tag.shape); });
        }
        return status();
    }

    bool inWorldEnvelope(const MCGProperties &after) const {
        return inEnvelope(shiftPoint(after.minimum, center)) && inEnvelope(shiftPoint(after.maximum, center));
    }

    void finishToWorld(MCGShape &result, const MCGProperties &after) const {
        relocateBooleanGeometry(result, toLocal.Inverted());
        if (toLocal.IsIdentity()) { result.remember(after); }
    }
};

struct ScopedBooleanPolicy {
    const char *canceled;
    bool allowsOrientationWarnings;
};

template <typename Operation>
MCGStatus buildScopedBoolean(Operation &operation, const NCollection_List<TopoDS_Shape> &stock,
                             const NCollection_List<TopoDS_Shape> &tools, bool history,
                             const occ::handle<CancelProgress> &progress, MCGInputRole role,
                             size_t number, const char *message, ScopedBooleanPolicy policy) {
    if (isCancelled(progress)) { return status(MCG_CANCELLED, policy.canceled); }
    const bool ok = runBoolean(operation, stock, tools, history, Message_ProgressIndicator::Start(progress));
    if (isCancelled(progress)) { return status(MCG_CANCELLED, policy.canceled); }
    const auto &warnings = operation.GetReport()->GetAlerts(Message_Warning);
    const bool unexpectedWarning = std::any_of(warnings.cbegin(), warnings.cend(), [&](const auto &warning) {
        return !policy.allowsOrientationWarnings || !warning->IsInstance(STANDARD_TYPE(BOPAlgo_AlertUnableToOrientTheShape));
    });
    if (!ok || unexpectedWarning || operation.Shape().IsNull()) {
        return status(MCG_KERNEL_ERROR, message, role, number);
    }
    return status();
}

MCGStatus commonSolidVolume(const TopoDS_Shape &shape, MCGInputRole role, size_t number, double &volume,
                            double envelope = 2 * kEnvelopeLimit) {
    const auto region = solidsShape(shape);
    if (region.IsNull()) { volume = 0; return status(); }
    MCGProperties measured{};
    if (const auto check = properties(region, measured, envelope); check.code != MCG_OK) {
        return status(check.code, check.message, role, number);
    }
    volume = measured.volume;
    return status();
}

MCGStatus measureScopedOverlap(const NCollection_List<TopoDS_Shape> &stock, const NCollection_List<TopoDS_Shape> &tools,
                               const occ::handle<CancelProgress> &progress, MCGInputRole role, size_t number,
                               const char *message, ScopedBooleanPolicy policy, double &volume,
                               double envelope = 2 * kEnvelopeLimit, bool *hadWarnings = nullptr) {
    BRepAlgoAPI_Common common;
    if (const auto check = buildScopedBoolean(common, stock, tools, false, progress, role, number, message, policy);
        check.code != MCG_OK) { return check; }
    if (hadWarnings) { *hadWarnings = common.HasWarnings(); }
    return commonSolidVolume(common.Shape(), role, number, volume, envelope);
}

gp_Vec pairCenter(const MCGProperties &a, const MCGProperties &b) {
    return roundedCenter(
        {std::min(a.minimum.x, b.minimum.x), std::min(a.minimum.y, b.minimum.y), std::min(a.minimum.z, b.minimum.z)},
        {std::max(a.maximum.x, b.maximum.x), std::max(a.maximum.y, b.maximum.y), std::max(a.maximum.z, b.maximum.z)});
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
    const auto common = evalBoolean<BRepAlgoAPI_Common>(stock, tool);
    if (!common || TopExp_Explorer(*common, TopAbs_SOLID).More()) { return CutterStockContact::Effective; }
    return touchesExistingBoundary ? CutterStockContact::CoincidentMiss : CutterStockContact::Miss;
}

void diagnoseCutPositions(MCGShape &result, BRepAlgoAPI_Cut &cut, const std::vector<const MCGShape *> &inputs,
                          const CutPositionInputs &pattern) {
    const auto &stock = inputs.front()->solid;
    Bnd_Box stockBounds;
    BRepBndLib::Add(stock, stockBounds, false);
    const auto resultFaces = mapShapes(result.solid, TopAbs_FACE);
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
    const auto inputShapes = mapShapes(stock, type), resultShapes = mapShapes(result, type);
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

bool boundaryShellsShareVertex(const TopoDS_Shape &solid) {
    if (shapeCount(solid, TopAbs_SHELL) < 2) { return false; }

    NCollection_IndexedDataMap<TopoDS_Shape, NCollection_List<TopoDS_Shape>, TopTools_ShapeMapHasher> owners;
    TopExp::MapShapesAndUniqueAncestors(solid, TopAbs_VERTEX, TopAbs_SHELL, owners);
    for (int index = 1; index <= owners.Extent(); ++index) {
        int boundaryShells = 0;
        for (const auto &shell : owners.FindFromIndex(index)) {
            if (isOriented(shell) && ++boundaryShells > 1) { return true; }
        }
    }
    return false;
}

enum class BoundaryContact { none, edge, point };

BoundaryContact boundaryContact(const TopoDS_Shape &solid) {
    // Two edge uses can still conceal a pinched vertex. A small sphere around
    // a regular solid vertex intersects its boundary in one connected ring,
    // even at periodic seams. Record face adjacency separately at each vertex.
    NCollection_DataMap<TopoDS_Shape, int, TopTools_ShapeMapHasher> uses, heads;
    struct Link { int first, second, next; };
    std::vector<Link> links;
    const auto connect = [&](const TopoDS_Vertex &vertex, int first, int second) {
        if (vertex.IsNull()) { return; }
        auto &head = upsertMap(heads, vertex);
        links.push_back({first, second, head});
        head = static_cast<int>(links.size());
    };
    int face = 0;
    for (TopExp_Explorer faces(solid, TopAbs_FACE); faces.More(); faces.Next()) {
        if (!isOriented(faces.Current())) { continue; }
        ++face;
        for (TopExp_Explorer edges(faces.Current(), TopAbs_EDGE); edges.More(); edges.Next()) {
            const auto &edge = TopoDS::Edge(edges.Current());
            if (!isOriented(edge) || BRep_Tool::Degenerated(edge)) { continue; }
            auto &owner = upsertMap(uses, edge);
            if (!owner) { owner = face; continue; }
            if (owner < 0) { return BoundaryContact::edge; }
            TopoDS_Vertex first, last;
            TopExp::Vertices(edge, first, last);
            connect(first, owner, face);
            if (!last.IsSame(first)) { connect(last, owner, face); }
            owner = -1;
        }
    }
    // A tangency can insert an isolated vertex in the outer face with
    // no edges. Keep the shell ownership check for closed inner cavities.
    if (boundaryShellsShareVertex(solid)) { return BoundaryContact::point; }
    // Reuse the face table, initializing only the current vertex's incident faces.
    std::vector<int> parent(face + 1);
    const auto root = [&](int i) {
        while (parent[i] != i) { i = parent[i] = parent[parent[i]]; }
        return i;
    };
    for (const int head : heads) {
        int components = 0;
        for (int i = head; i; i = links[i - 1].next) {
            const auto &link = links[i - 1];
            for (int f : {link.first, link.second}) {
                if (!parent[f]) { parent[f] = f; ++components; }
            }
            const int a = root(link.first), b = root(link.second);
            if (a != b) { parent[b] = a; --components; }
        }
        if (components > 1) { return BoundaryContact::point; }
        for (int i = head; i; i = links[i - 1].next) {
            const auto &link = links[i - 1];
            parent[link.first] = parent[link.second] = 0;
        }
    }
    return BoundaryContact::none;
}

bool hasZeroThickness(const TopoDS_Shape &solid) {
    return boundaryContact(solid) != BoundaryContact::none;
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
    const auto original = maps(source.solid), joined = maps(output.solid);
    const auto sourceNames = uniqueKeyOrdinals(source, original);
    auto joinedNames = uniqueKeyOrdinals(output, joined);
    bool added = false;
    for (size_t slot = 0; slot < original.size(); ++slot) {
        std::vector<int> descendants(original[slot].Extent() + 1);
        for (int index = 1; index <= original[slot].Extent(); ++index) {
            const auto &shape = original[slot](index);
            int destination = joined[slot].FindIndex(shape);
            for (const auto &changed : operation.Modified(shape)) {
                const auto candidate = joined[slot].FindIndex(changed);
                if (!candidate) { continue; }
                if (destination && destination != candidate) { destination = 0; break; }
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
                    added = true;
                }
            };
            append(key);
            if (slot == MCG_FACE) {
                const bool retained = original[slot](index).IsSame(joined[slot](destination));
                append(subshapeKey("history", retained ? "retained" : "modified", std::string_view(key)));
            }
        }
    }
    if (added) { output.invalidateLookupCache(); }
}

template <typename Algorithm>
void mapTaperWalls(MCGShape &output, Algorithm &operation, const std::vector<const MCGShape *> &inputs,
                   bool continuingPattern) {
    if ((!continuingPattern || inputs.front()->taperWallFaceKeys.empty())
        && std::none_of(inputs.begin() + 1, inputs.end(), [](const auto *tool) { return tool->isTaperedSweepTool; })) {
        return;
    }

    struct Contribution {
        size_t lastSource = 0;
        bool uniqueTaperWall = false;
    };
    const auto resultFaces = mapShapes(output.solid, TopAbs_FACE);
    std::vector<Contribution> contributions(static_cast<size_t>(resultFaces.Extent()) + 1);
    size_t source = 0;
    for (size_t input = 0; input < inputs.size(); ++input) {
        const auto &shape = *inputs[input];
        const auto faces = mapShapes(shape.solid, TopAbs_FACE);
        const auto &walls = shape.taperWallFaceKeys;
        const bool carriesWalls = input == 0 ? continuingPattern : shape.isTaperedSweepTool;
        for (int ordinal = 1; ordinal <= faces.Extent(); ++ordinal) {
            ++source;
            const bool taperWall = carriesWalls
                && std::binary_search(walls.begin(), walls.end(), static_cast<uint32_t>(ordinal));
            const auto remember = [&](const TopoDS_Shape &image, bool isDirectWall) {
                const int destination = resultFaces.FindIndex(image);
                if (!destination) { return; }
                auto &entry = contributions[destination];
                // A shared or merged face can also contain stock or a cap.
                if (entry.lastSource != source) {
                    entry.uniqueTaperWall = !entry.lastSource && isDirectWall;
                    entry.lastSource = source;
                } else {
                    entry.uniqueTaperWall &= isDirectWall;
                }
            };
            const auto &face = faces(ordinal);
            remember(face, taperWall);
            for (const auto &image : operation.Modified(face)) { remember(image, taperWall); }
            for (const auto &image : operation.Generated(face)) { remember(image, false); }
        }
    }
    for (int ordinal = 1; ordinal <= resultFaces.Extent(); ++ordinal) {
        if (contributions[ordinal].uniqueTaperWall) { output.taperWallFaceKeys.push_back(static_cast<uint32_t>(ordinal)); }
    }
}

enum class BooleanPolicy { standard, cellUnion, cellCut, addingPattern, mirrorJoin, bodyPatternJoin, targetedSweep, continuingPattern };

template <typename Algorithm, BooleanPolicy policy = BooleanPolicy::standard>
MCGStatus booleanResult(const MCGShape *target, const MCGShape *const *tools, size_t count, MCGShape **out,
                        const CutPositionInputs *pattern = nullptr, const MCGProperties *knownBefore = nullptr,
                        MCGProperties *outAfter = nullptr) {
    constexpr bool cells = std::is_same_v<Algorithm, BOPAlgo_CellsBuilder>;
    constexpr bool allMembers = cells && policy == BooleanPolicy::standard;
    constexpr bool intersect = std::is_same_v<Algorithm, BRepAlgoAPI_Common> || allMembers;
    constexpr bool cut = std::is_same_v<Algorithm, BRepAlgoAPI_Cut> || policy == BooleanPolicy::cellCut;
    constexpr bool fuse = std::is_same_v<Algorithm, BRepAlgoAPI_Fuse> || policy == BooleanPolicy::cellUnion;
    constexpr bool mirrorJoin = policy == BooleanPolicy::mirrorJoin;
    constexpr bool bodyPatternJoin = policy == BooleanPolicy::bodyPatternJoin;
    constexpr bool joinsCopies = mirrorJoin || bodyPatternJoin;
    constexpr bool targetedSweep = policy == BooleanPolicy::targetedSweep;
    if (const auto r = initOut(out, "A shape output is required."); r.code != MCG_OK) { return r; }
    if (!target) { return status(MCG_MISSING_INPUT, "Select a target body.", MCG_INPUT_TARGET); }
    if (!tools || !count) { return status(MCG_MISSING_INPUT, "Select a tool.", MCG_INPUT_TOOL); }
    return guarded([&] {
        std::vector<const MCGShape *> inputs{target};
        for (size_t i = 0; i < count; ++i) {
            if (!tools[i]) { return status(MCG_MISSING_INPUT, "The tool is missing.", MCG_INPUT_TOOL); }
            inputs.push_back(tools[i]);
        }
        MCGProperties before{};
        if (knownBefore) { before = *knownBefore; }
        else if (const auto check = oneValidSolid(*target, before); check.code != MCG_OK) { return check; }
        double referenceVolume = before.volume, combinedVolume = 2 * before.volume;
        std::optional<double> singleFuseToolVolume;
        if constexpr (bodyPatternJoin || intersect) {
            combinedVolume = before.volume;
            for (size_t index = 1; index < inputs.size(); ++index) {
                MCGProperties part{};
                if (const auto check = oneValidSolid(*inputs[index], part); check.code != MCG_OK) { return check; }
                combinedVolume += part.volume;
                referenceVolume = std::min(referenceVolume, part.volume);
            }
        } else if constexpr (fuse && !joinsCopies) {
            if (count == 1) {
                MCGProperties part{};
                if (oneValidSolid(*inputs[1], part).code == MCG_OK) { singleFuseToolVolume = part.volume; }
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
                for (auto input = placedInputs.begin() + 1; input != placedInputs.end(); ++input) { profiles.Append((*input)->solid); }
                const auto checkCommonOverlap = [&]() -> MCGStatus {
                    BRepAlgoAPI_Common common;
                    if (!runBoolean(common, arguments, profiles, false)) { return status(MCG_KERNEL_ERROR, "OCCT could not compute the overlap."); }
                    GProp_GProps overlap;
                    BRepGProp::VolumeProperties(common.Shape(), overlap);
                    if (!std::isfinite(overlap.Mass()) || overlap.Mass() <= minimum) {
                        return status(MCG_NO_MATERIAL_EFFECT, "Join requires a measurable overlap with the target.");
                    }
                    return status();
                };
                constexpr bool singleJoinCheck = fuse && !joinsCopies;
                const bool deferOverlapCheck = singleJoinCheck && singleFuseToolVolume.has_value();
                if constexpr (singleJoinCheck) {
                    if (!deferOverlapCheck) {
                        if (const auto ov = checkCommonOverlap(); ov.code != MCG_OK) { return ov; }
                    }
                }
                Algorithm operation;
                if constexpr (cells) {
                    // Partition everything at once. Keep the original argument lists
                    // intact for the overlap check and ancestry of the rebuilt faces.
                    auto all = arguments;
                    for (const auto &profile : profiles) { all.Append(profile); }
                    operation.SetArguments(all); operation.SetNonDestructive(true); operation.SetRunParallel(false);
                    operation.Perform();
                    if (operation.HasErrors()) { return status(MCG_KERNEL_ERROR, "Cannot partition the selected solids. Check for slivers or self-intersections."); }
                    if constexpr (cut) { operation.AddToResult(arguments, profiles, 1); }
                    else if constexpr (fuse) { operation.AddAllToResult(1); }
                    else { operation.AddToResult(all, {}, 1); }
                    operation.RemoveInternalBoundaries();
                    if (operation.HasErrors() || (!allMembers && operation.HasWarnings())) {
                        return status(MCG_KERNEL_ERROR, "The selected cells cannot form a clean solid. Check coincident or near-tangent faces.");
                    }
                } else if (!runBoolean(operation, arguments, profiles)) {
                    if (deferOverlapCheck) {
                        if (const auto ov = checkCommonOverlap(); ov.code != MCG_OK) { return ov; }
                    }
                    return status(MCG_KERNEL_ERROR, "OCCT could not combine the solids.");
                }
                double joinedVolume = 0;
                MCGProperties after{};
                MCGStatus resultCheck{};
                if constexpr (joinsCopies) {
                    MCGProperties joined{};
                    const auto valid = oneValidSolid(operation.Shape().Moved(toWorld), joined);
                    const auto inputRole = mirrorJoin ? MCG_INPUT_AMOUNT : MCG_INPUT_NONE;
                    if (valid.code == MCG_MULTIPLE_RESULTS || valid.code == MCG_EMPTY_RESULT) {
                        return status(MCG_MULTIPLE_RESULTS, mirrorJoin
                            ? "Choose a mirror plane where the halves share a face or overlap."
                            : "The source and pattern copies must form one connected solid through face contact or overlap.", inputRole);
                    }
                    if (valid.code != MCG_OK) { return valid; }
                    if (joined.volume - before.volume <= minimum) {
                        return status(MCG_NO_MATERIAL_EFFECT, mirrorJoin
                            ? "The reflection adds no measurable material to the source."
                            : "The pattern does not add measurable material to the source.", inputRole);
                    }
                    if (joined.volume - combinedVolume > std::max(minimum, (mirrorJoin ? before.volume : combinedVolume) * 1e-7)) {
                        return status(MCG_INVALID_SHAPE, mirrorJoin
                            ? "The joined mirror exceeds the combined volume of the halves."
                            : "The joined pattern exceeds the combined volume of its bodies.");
                    }
                    joinedVolume = joined.volume;
                    if (simplify) {
                        operation.SimplifyResult();
                        resultCheck = oneValidSolid(operation.Shape().Moved(toWorld), after);
                    } else {
                        after = joined;
                    }
                } else {
                    resultCheck = oneValidSolid(operation.Shape().Moved(toWorld), after);
                }
                if constexpr (singleJoinCheck) {
                    if (deferOverlapCheck) {
                        if (resultCheck.code != MCG_OK) {
                            if (const auto ov = checkCommonOverlap(); ov.code != MCG_OK) { return ov; }
                        } else {
                            const double impliedOverlap = before.volume + *singleFuseToolVolume - after.volume;
                            const double margin = std::max(minimum, (before.volume + *singleFuseToolVolume) * 1e-7);
                            if (!(impliedOverlap > minimum + margin)) {
                                if (const auto ov = checkCommonOverlap(); ov.code != MCG_OK) { return ov; }
                            }
                        }
                    }
                }
                if constexpr (intersect) {
                    if (resultCheck.code == MCG_EMPTY_RESULT || (resultCheck.code == MCG_OK && after.volume <= minimum)) {
                        return status(MCG_NO_MATERIAL_EFFECT, allMembers
                            ? "Intersect requires a solid volume shared by every selected body."
                            : "Intersect requires a shared solid volume. Choose overlapping bodies.", MCG_INPUT_TOOL);
                    }
                    if (resultCheck.code == MCG_OK && after.volume - referenceVolume > std::max(minimum, referenceVolume * 1e-7)) {
                        return status(MCG_INVALID_SHAPE, "The intersection exceeds the volume of an input body.");
                    }
                }
                if (resultCheck.code != MCG_OK) { return resultCheck; }
                if constexpr (joinsCopies) {
                    if (std::abs(after.volume - joinedVolume) > std::max(minimum, joinedVolume * 1e-7)) {
                        return status(MCG_INVALID_SHAPE, mirrorJoin
                            ? "Removing the mirror seam changed the joined volume."
                            : "Removing the pattern seams changed the joined volume.");
                    }
                }
                if constexpr (policy == BooleanPolicy::addingPattern) {
                    if (const auto addition = checkPatternAddition(before, after); addition.code != MCG_OK) { return addition; }
                }
                if constexpr (targetedSweep && !cut) {
                    if (after.volume - before.volume <= minimum) {
                        return status(MCG_NO_MATERIAL_EFFECT, "The sweep adds no measurable material. Move or enlarge the sweep "
                                                             "so it extends beyond the target while still overlapping it.");
                    }
                }
                if constexpr (cut) {
                    const auto removed = before.volume - after.volume;
                    if (removed <= minimum) { return status(MCG_NO_MATERIAL_EFFECT, "The cut does not remove a measurable volume."); }
                    if (cutExceedsToolBounds(placedInputs, removed, std::max(minimum, removed * 1e-7))) {
                        return status(MCG_INVALID_SHAPE, "The cut result exceeds the space covered by its tools. Adjust the cut inputs.");
                    }
                }
                if constexpr (cells && fuse) {
                    double limit = before.volume, largest = before.volume;
                    for (size_t i = 1; i < inputs.size(); ++i) {
                        MCGProperties tool{};
                        if (auto valid = oneValidSolid(*inputs[i], tool); valid.code != MCG_OK) { return valid; }
                        limit += tool.volume;
                        largest = std::max(largest, tool.volume);
                    }
                    const auto slack = std::max(minimum, limit * 1e-7);
                    if (after.volume + slack < largest || after.volume > limit + slack) {
                        return status(MCG_INVALID_SHAPE, "Partitioned union does not preserve the input material.");
                    }
                }
                auto result = makeResultShape(soleSolid(operation.Shape()), target->bodyKey);
                const auto contact = boundaryContact(result->solid);
                if (contact == BoundaryContact::edge) {
                    return status(MCG_INVALID_SHAPE, "The operation creates a zero-thickness edge. Adjust the inputs to leave material or cut through it.");
                }
                if (contact == BoundaryContact::point) {
                    return status(MCG_INVALID_SHAPE, "The operation creates a zero-thickness point. "
                                                     "Leave a gap or overlap the cuts beyond the touching corner.");
                }
                mapHistory(*result, operation, placedInputs);
                if constexpr (cut || fuse) {
                    mapTaperWalls(*result, operation, placedInputs, policy == BooleanPolicy::continuingPattern);
                }
                if constexpr (joinsCopies || targetedSweep) { aliasBooleanSource(*result, operation, *placedInputs.front()); }
                if constexpr (cut && !cells) {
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
                // Only subtraction preserves containment in the original world-space prism.
                if constexpr (cut) {
                    result->prismEnvelope = target->prismEnvelope;
                    placeGear(*target, gp_Trsf(), *result);
                }
                result->remember(after);
                if (outAfter) { *outAfter = after; }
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
        const auto &lo = before.minimum, &hi = before.maximum;
        const auto center = roundedCenter(lo, hi);
        const double span = std::max({hi.x - lo.x, hi.y - lo.y, hi.z - lo.z});
        if (std::max({std::abs(center.X()), std::abs(center.Y()), std::abs(center.Z())}) <= span) { return worldResult; }
        const auto toLocal = localCenterLocation(center);
        std::vector<MCGShape> local; local.reserve(inputs.size());
        std::vector<const MCGShape *> localInputs; localInputs.reserve(inputs.size());
        for (const auto *input : inputs) { local.push_back(copyRelocated(*input, toLocal)); localInputs.push_back(&local.back()); }
        const auto localResult = atPlacement(localInputs, toLocal.Inverted());
        return localResult.code == MCG_OK ? localResult : worldResult;
    });
}

}

MCGStatus mcg_boolean_cells(const MCGShape *target, const MCGShape *const *tools, size_t count,
                            MCGCellOperation operation, MCGShape **out) {
    switch (operation) {
        case MCG_CELL_UNION: return booleanResult<BOPAlgo_CellsBuilder, BooleanPolicy::cellUnion>(target, tools, count, out);
        case MCG_CELL_CUT: return booleanResult<BOPAlgo_CellsBuilder, BooleanPolicy::cellCut>(target, tools, count, out);
        case MCG_CELL_INTERSECT: return booleanResult<BOPAlgo_CellsBuilder>(target, tools, count, out);
        default: return status(MCG_INVALID_INPUT, "Choose Union, Cut or Intersect.");
    }
}

MCGStatus mcg_cut(const MCGShape *target, const MCGShape *const *tools, size_t count, MCGShape **out) {
    return booleanResult<BRepAlgoAPI_Cut>(target, tools, count, out);
}

namespace {
struct ThreadWall {
    std::array<TopoDS_Edge, 2> rims;
    std::array<gp_Pnt, 2> centers;
    gp_Cylinder cylinder;
    bool internal = false;
    double length = 0;
};

MCGStatus inspectThreadWall(const TopoDS_Face &face, ThreadWall &wall) {
    const BRepAdaptor_Surface surface(face);
    const auto unsupported = status(MCG_UNSUPPORTED_TOPOLOGY,
        "Thread requires an uninterrupted cylindrical wall bounded by two complete circles.", MCG_INPUT_FACES);
    constexpr double angularTolerance = 1e-6;
    if (surface.GetType() != GeomAbs_Cylinder
        || std::abs(surface.LastUParameter() - surface.FirstUParameter() - kTwoPi) > angularTolerance) { return unsupported; }
    wall.cylinder = surface.Cylinder();
    wall.internal = wall.cylinder.Direct() != (face.Orientation() == TopAbs_FORWARD);
    const auto axis = wall.cylinder.Axis();
    const gp_Lin centerline(axis);
    const auto edges = mapShapes(face, TopAbs_EDGE);
    size_t count = 0;
    for (const auto &shape : edges) {
        const auto edge = TopoDS::Edge(shape);
        if (BRep_Tool::IsClosed(edge, face)) { continue; }
        if (BRep_Tool::Degenerated(edge) || count == wall.rims.size()) { return unsupported; }
        const BRepAdaptor_Curve curve(edge);
        if (curve.GetType() != GeomAbs_Circle
            || std::abs(curve.LastParameter() - curve.FirstParameter() - kTwoPi) > angularTolerance) { return unsupported; }
        const auto circle = curve.Circle();
        if (!circle.Axis().Direction().IsParallel(axis.Direction(), angularTolerance)
            || centerline.Distance(circle.Location()) > tolerance
            || std::abs(circle.Radius() - wall.cylinder.Radius()) > tolerance) { return unsupported; }
        wall.rims[count] = edge;
        wall.centers[count++] = circle.Location();
    }
    if (count != wall.rims.size()) { return unsupported; }
    wall.length = std::abs(gp_Vec(wall.centers[0], wall.centers[1]).Dot(gp_Vec(axis.Direction())));
    return wall.length >= tolerance ? status() : unsupported;
}

MCGStatus resolveThreadWall(const MCGShape *target, const char *wallKey, ThreadWall &wall) {
    if (!target) { return status(MCG_MISSING_INPUT, "Select a body to thread.", MCG_INPUT_TARGET); }
    const auto *source = resolve(target, TopAbs_FACE, wallKey);
    if (!source) { return status(MCG_REFERENCE_ERROR, "Select a persistent cylindrical wall.", MCG_INPUT_FACES); }
    return inspectThreadWall(TopoDS::Face(*source), wall);
}

struct PresetShaft {
    TopoDS_Face face;
    TopoDS_Edge exitRim;
    gp_Pnt exit;
    double length;
};

bool shaftExitIsOpen(const PresetShaft &shaft, const EdgeFaces &adjacency) {
    const auto *neighbors = adjacency.Seek(shaft.exitRim);
    if (!neighbors || neighbors->Size() != 2) { return false; }
    const auto &other = neighbors->First().IsSame(shaft.face) ? neighbors->Last() : neighbors->First();
    gp_Pln plane;
    const auto face = TopoDS::Face(other);
    return supportPlane(face, plane) && BRepClass_FaceClassifier(face, shaft.exit, tolerance).State() == TopAbs_OUT;
}

std::optional<PresetShaft> presetShaft(const ShapeMap &faces, const EdgeFaces &adjacency, const gp_Pnt &mouth,
                                      const gp_Dir &inward, double radius, double seatDepth,
                                      double expectedLength, bool through) {
    const gp_Vec direction(inward);
    std::optional<PresetShaft> found;
    for (const auto &shape : faces) {
        const auto face = TopoDS::Face(shape);
        if (!isOriented(face)) { continue; }
        const BRepAdaptor_Surface surface(face);
        if (surface.GetType() != GeomAbs_Cylinder) { continue; }
        const auto cylinder = surface.Cylinder();
        const auto axis = cylinder.Axis();
        if (std::abs(cylinder.Radius() - radius) > tolerance || !inward.IsParallel(axis.Direction(), 1e-8)
            || gp_Lin(axis).Distance(mouth) > tolerance) { continue; }
        ThreadWall wall;
        if (inspectThreadWall(face, wall).code != MCG_OK || !wall.internal) { continue; }
        double start = gp_Vec(mouth, wall.centers[0]).Dot(direction), end = gp_Vec(mouth, wall.centers[1]).Dot(direction);
        const size_t exit = start <= end ? 1 : 0;
        if (!exit) { std::swap(start, end); }
        const auto length = end - start;
        if (std::abs(start - seatDepth) > tolerance
            || (expectedLength > 0 && std::abs(length - expectedLength) > tolerance)) { continue; }
        const double expectedArea = kTwoPi * radius * length;
        if (std::abs(surfaceArea(face) - expectedArea) > std::max(1e-7, expectedArea * 1e-8)) { continue; }
        const PresetShaft candidate{face, wall.rims[exit], wall.centers[exit], length};
        if (through && !shaftExitIsOpen(candidate, adjacency)) { continue; }
        if (found) { return std::nullopt; }
        found = candidate;
    }
    return found;
}

std::optional<double> shaftMaterialVolume(const TopoDS_Shape &shape, const gp_Pnt &mouth,
                                         const gp_Dir &inward, double radius, double seatDepth, double length) {
    const auto local = translationLocation(-gp_Vec(mouth.XYZ()));
    const gp_Ax2 placement(gp_Pnt().Translated(gp_Vec(inward) * seatDepth), inward);
    const auto shaft = BRepPrimAPI_MakeCylinder(placement, radius, length).Shape();
    const auto common = evalBoolean<BRepAlgoAPI_Common>(shape.Moved(local), shaft);
    if (!common) { return std::nullopt; }
    GProp_GProps volume;
    BRepGProp::VolumeProperties(*common, volume, 1e-10, true);
    return std::isfinite(volume.Mass()) && volume.Mass() >= 0 ? std::optional(volume.Mass()) : std::nullopt;
}

MCGStatus resolveThreadSupport(const MCGShape *target, const char *wallKey, const char *startKey,
                              ThreadWall &wall, size_t &start) {
    if (auto result = resolveThreadWall(target, wallKey, wall); result.code != MCG_OK) { return result; }
    const auto *edge = resolve(target, TopAbs_EDGE, startKey);
    if (!edge) { return status(MCG_REFERENCE_ERROR, "Select a persistent circular start rim.", MCG_INPUT_EDGES); }
    for (size_t i = 0; i < wall.rims.size(); ++i) {
        if (wall.rims[i].IsSame(*edge)) { start = i; return status(); }
    }
    return status(MCG_INVALID_INPUT, "The start rim must be one of the selected wall’s two end circles.", MCG_INPUT_EDGES);
}

gp_Ax3 threadFrame(const ThreadWall &wall, size_t start) {
    const auto direction = wall.cylinder.Axis().Direction();
    const bool forward = gp_Vec(wall.centers[start], wall.centers[1 - start]).Dot(gp_Vec(direction)) > 0;
    return gp_Ax3(wall.centers[start], forward ? direction : direction.Reversed(), wall.cylinder.XAxis().Direction());
}

struct ThreadGroove {
    double guideRadius, outerRadius, innerRadius, outerHalfWidth, innerHalfWidth, phase;
};

ThreadGroove metricGroove(bool internal, double nominalRadius, double pitch, double stockRadius) {
    const double flankSlope = 1 / std::sqrt(3.0);
    // Give the internal groove root room for the matching external crest.
    // This defines the modeled clearance, without assuming a tolerance class.
    if (internal) {
        const double outer = nominalRadius + 0.04 * pitch, inner = stockRadius - 0.05 * pitch;
        const double halfAtNominal = (0.0625 + 0.025) * pitch;
        return {nominalRadius, outer, inner,
                halfAtNominal - (outer - nominalRadius) * flankSlope,
                halfAtNominal + (nominalRadius - inner) * flankSlope, kPi};
    }
    const double outer = nominalRadius + 0.05 * pitch, inner = nominalRadius - 0.613434661 * pitch;
    const double halfAtNominal = 0.4375 * pitch;
    return {nominalRadius, outer, inner,
            halfAtNominal + (outer - nominalRadius) * flankSlope,
            halfAtNominal - (nominalRadius - inner) * flankSlope, 0};
}

constexpr double metricThreadRunout = 0.55;
constexpr double metricThreadLeadInBeyondStart = 0.19;

double metricThreadFirstCenter(MCGThreadOptions options) { return options.startOffset + metricThreadRunout * options.pitch; }
double metricThreadEntryRadius(const ThreadGroove &groove, double pitch, bool internal) {
    return internal ? groove.outerRadius + 0.02 * pitch : groove.innerRadius - 0.02 * pitch;
}

MCGStatus validateAdvancedThreadOptions(MCGThreadOptions options) {
    if (!(options.advanced == 1 && (options.leftHand == 0 || options.leftHand == 1))) {
        return status(MCG_INVALID_INPUT, "Choose a right-hand or left-hand thread.");
    }
    if (!(options.nominalDiameter >= 1 && options.nominalDiameter <= 200)
        || !(options.catalogPilotDiameter >= 0 && options.catalogPilotDiameter < options.nominalDiameter)) {
        return status(MCG_INVALID_INPUT, "Enter a thread diameter from 1 to 200 mm and a matching catalog pilot.",
                      MCG_INPUT_THREAD_DIAMETER);
    }
    if (!(options.pitch >= 0.2 && options.pitch <= 10)
        || options.nominalDiameter / 2 - 0.613434661 * options.pitch <= tolerance) {
        return status(MCG_INVALID_INPUT, "Enter a pitch from 0.2 to 10 mm that leaves a positive root radius.", MCG_INPUT_THREAD_PITCH);
    }
    const double minimumLength = std::nextafter(options.pitch, 0.0);
    const double maximumLength = std::nextafter(12 * options.pitch, std::numeric_limits<double>::infinity());
    if (!(options.length >= minimumLength && options.length <= maximumLength)) {
        return status(MCG_INVALID_INPUT, "Thread length must cover one to 12 pitches.", MCG_INPUT_THREAD_LENGTH);
    }
    if (!(options.startOffset >= 0 && options.startOffset <= kEnvelopeLimit)) {
        return status(MCG_INVALID_INPUT, "Enter a thread start offset from 0 to 100,000 mm.", MCG_INPUT_THREAD_START_OFFSET);
    }
    return status();
}

bool advancedThreadFitsWall(MCGThreadOptions options, const ThreadWall &wall) {
    return options.length + options.startOffset + 2 * metricThreadRunout * options.pitch <= wall.length + tolerance;
}

bool threadInspectionFitsWall(MCGThreadOptions options, const ThreadWall &wall) {
    return options.advanced ? advancedThreadFitsWall(options, wall) : options.length <= wall.length + tolerance;
}

std::unique_ptr<MCGShape> makeThreadCutter(const ThreadGroove &groove, double pitch, double length,
                                         const TopLoc_Location &placement, const char *seed) {
    const double lead = pitch / kTwoPi;
    const double firstCenter = -pitch, lastCenter = length + pitch;
    const auto cylinder = new Geom_CylindricalSurface(gp_Ax3(), groove.guideRadius);
    const auto helix = new Geom2d_Line(gp_Pnt2d(groove.phase, firstCenter), gp_Dir2d(1, lead));
    auto spine = BRepBuilderAPI_MakeEdge(helix, cylinder, 0, std::hypot(1.0, lead) * (lastCenter - firstCenter) / lead);
    if (!spine.IsDone() || !BRepLib::BuildCurve3d(spine.Edge(), 1e-8, GeomAbs_C2, 12, 256)) { return nullptr; }
    const auto point = [&](double radius, double axial) {
        return gp_Pnt(radius * std::cos(groove.phase), radius * std::sin(groove.phase), firstCenter + axial);
    };
    BRepBuilderAPI_MakePolygon profile;
    profile.Add(point(groove.outerRadius, -groove.outerHalfWidth));
    profile.Add(point(groove.innerRadius, -groove.innerHalfWidth));
    profile.Add(point(groove.innerRadius, groove.innerHalfWidth));
    profile.Add(point(groove.outerRadius, groove.outerHalfWidth));
    profile.Close();
    if (!profile.IsDone()) { return nullptr; }

    BRepOffsetAPI_MakePipeShell pipe(BRepBuilderAPI_MakeWire(spine.Edge()).Wire());
    // The Frenet frame of a circular helix rotates about the cylinder axis.
    // Keeping the section’s authored tilt preserves its radial/axial flank angle.
    pipe.SetMode(true);
    pipe.SetTolerance(1e-6, 1e-6, 1e-5);
    pipe.SetMaxSegments(256);
    pipe.Add(profile.Wire(), false, false);
    pipe.Build();
    if (!pipe.IsDone() || pipe.ErrorOnSurface() > tolerance || !pipe.MakeSolid()) { return nullptr; }

    BRepAlgoAPI_Common clip;
    const auto stop = BRepPrimAPI_MakeCylinder(groove.outerRadius + pitch, length).Shape();
    if (!runBoolean(clip, pipe.Shape(), stop, true)) { return nullptr; }
    MCGProperties properties{};
    if (oneValidSolid(clip.Shape(), properties, 800000).code != MCG_OK) { return nullptr; }
    auto result = makeResultShape(soleSolid(clip.Shape()), {});
    const auto faces = mapShapes(result->solid, TopAbs_FACE);
    const auto profileEdges = mapShapes(profile.Wire(), TopAbs_EDGE);
    constexpr std::array roles{"first-flank", "inner-root", "second-flank", "outer-root"};
    if (profileEdges.Extent() == static_cast<int>(roles.size())) {
        for (int i = 1; i <= profileEdges.Extent(); ++i) {
            std::set<int> ordinals;
            for (const auto &generated : pipe.Generated(profileEdges(i))) {
                if (const auto ordinal = faces.FindIndex(generated)) { ordinals.insert(ordinal); }
                for (const auto &trimmed : clip.Modified(generated)) {
                    if (const auto ordinal = faces.FindIndex(trimmed)) { ordinals.insert(ordinal); }
                }
            }
            if (ordinals.size() == 1) {
                const auto ordinal = *ordinals.begin();
                result->tags.push_back({faces(ordinal), subshapeKey("thread", roles[i - 1], seed), static_cast<uint32_t>(ordinal)});
            }
        }
    }
    relocateBooleanGeometry(*result, placement);
    return result;
}

bool threadStockContains(const MCGShape &target, bool internal, double stockRadius, const ThreadGroove &groove,
                         double length, const TopLoc_Location &placement) {
    // Verify that stock surrounds the cut through its full depth. In particular,
    // a thin hollow shaft or internal wall must not be cut through at a root.
    const double margin = 2 * tolerance;
    const double inner = internal ? stockRadius + margin : groove.innerRadius - margin;
    const double outer = internal ? groove.outerRadius + margin : stockRadius - margin;
    if (inner <= 0 || outer <= inner) { return false; }
    const auto large = BRepPrimAPI_MakeCylinder(outer, length).Shape();
    const auto small = BRepPrimAPI_MakeCylinder(inner, length).Shape();
    const auto sleeve = evalBoolean<BRepAlgoAPI_Cut>(large, small, false);
    const auto missing = sleeve ? evalBoolean<BRepAlgoAPI_Cut>(sleeve->Moved(placement), target.solid, false) : std::nullopt;
    if (!missing) { return false; }
    GProp_GProps outside;
    BRepGProp::VolumeProperties(*missing, outside);
    return std::abs(outside.Mass()) <= std::max(1e-6, kPi * (outer * outer - inner * inner) * length * 1e-8);
}

double threadRemovalVolume(const ThreadGroove &groove, bool internal, double stockRadius, double pitch, double length) {
    // Over one revolution the axial profile width / pitch is also the
    // removed fraction of each concentric layer at any axial station.
    const double lo = internal ? stockRadius : groove.innerRadius;
    const double hi = internal ? groove.outerRadius : stockRadius;
    const double middle = (hi + lo) / 2, span = hi - lo;
    const double slope = (groove.outerHalfWidth - groove.innerHalfWidth) / (groove.outerRadius - groove.innerRadius);
    const double middleHalfWidth = groove.innerHalfWidth + (middle - groove.innerRadius) * slope;
    return length * 4 * kPi * span * (middle * middleHalfWidth + slope * span * span / 12) / pitch;
}

std::unique_ptr<MCGShape> openBoreThreadCutter(const MCGShape &target, const MCGShape &groove, double stockRadius,
                                            double pitch, double length, const TopLoc_Location &placement) {
    // OCCT can discard a full-length helical cut when both axial rims meet
    // the groove. Extend a coaxial pilot through the opening to disambiguate
    // the void. Only use it when it meets no stock, including beyond the ends.
    const gp_Ax2 pilotFrame(gp_Pnt(0, 0, -pitch), gp_Dir(0, 0, 1));
    const auto cylinder = BRepPrimAPI_MakeCylinder(pilotFrame, stockRadius, length + 2 * pitch).Shape().Moved(placement);
    const auto overlap = evalBoolean<BRepAlgoAPI_Common>(cylinder, target.solid, false);
    if (!overlap || mapShapes(*overlap, TopAbs_SOLID).Extent() > 0) { return nullptr; }
    BRepAlgoAPI_Fuse join;
    if (!runBoolean(join, groove.solid, cylinder, true)) { return nullptr; }
    MCGProperties measured{};
    if (oneValidSolid(join.Shape(), measured, 800000).code != MCG_OK) { return nullptr; }
    auto result = makeResultShape(soleSolid(join.Shape()), {});
    const auto pilot = makeResultShape(cylinder, {});
    mapHistory(*result, join, {&groove, pilot.get()});
    return result;
}

MCGStatus cutThread(const MCGShape &target, const MCGShape &tool, const MCGProperties &before,
                    double expectedRemoval, MCGShape **out) {
    MCGShape *raw = nullptr;
    const auto *cutter = &tool;
    MCGProperties after{};
    const auto cut = booleanResult<BRepAlgoAPI_Cut, BooleanPolicy::targetedSweep>(&target, &cutter, 1, &raw,
                                                                                  nullptr, &before, &after);
    std::unique_ptr<MCGShape> result(raw);
    if (cut.code != MCG_OK) { return cut; }
    const double allowedError = std::max({1e-5, expectedRemoval * 2e-4, before.volume * 1e-10});
    if (std::abs(before.volume - after.volume - expectedRemoval) > allowedError) {
        return status(MCG_INVALID_SHAPE, "OCCT could not preserve the full thread profile and end limits.",
                      MCG_INPUT_THREAD_LENGTH);
    }
    *out = result.release();
    return status();
}

bool threadRegionDifferenceIsNegligible(const TopoDS_Shape &a, const TopoDS_Shape &b, double volumeLimit) {
    const auto difference = evalBoolean<BRepAlgoAPI_Cut>(a, b);
    if (!difference) { return false; }
    double volume = 0;
    for (const auto &component : mapShapes(*difference, TopAbs_SOLID)) {
        MCGProperties measured{};
        if (oneValidSolid(component, measured).code != MCG_OK) { return false; }
        volume += measured.volume;
        if (volume > volumeLimit) { return false; }
    }
    return true;
}

bool orientedThreadFaceMatches(const TopoDS_Face &a, const TopoDS_Face &b) {
    if (!a.IsPartner(b) || a.Orientation() != b.Orientation()) { return false; }
    const auto &first = a.Location().Transformation();
    const auto &second = b.Location().Transformation();
    for (int row = 1; row <= 3; ++row) {
        for (int column = 1; column <= 4; ++column) {
            const double limit = column == 4 ? Precision::Confusion() : Precision::Angular();
            if (!(std::abs(first.Value(row, column) - second.Value(row, column)) <= limit)) { return false; }
        }
    }
    return true;
}

std::pair<double, double> threadOrientedRange(const TopoDS_Edge &edge, const BRepAdaptor_Curve &curve) {
    const double first = curve.FirstParameter(), last = curve.LastParameter();
    return edge.Orientation() == TopAbs_REVERSED ? std::pair{last, first} : std::pair{first, last};
}

bool threadBoundaryEdgesMatch(const TopoDS_Edge &a, const TopoDS_Edge &b) {
    if (a.IsEqual(b)) { return true; }
    const BRepAdaptor_Curve first(a), second(b);
    if (first.GetType() != second.GetType()) { return false; }
    const auto [a0, a1] = threadOrientedRange(a, first);
    const auto [b0, b1] = threadOrientedRange(b, second);
    if (first.GetType() == GeomAbs_Circle) {
        const auto ca = first.Circle(), cb = second.Circle();
        const auto axisA = ca.Axis().Direction(), axisB = cb.Axis().Direction();
        if (ca.Location().Distance(cb.Location()) > Precision::Confusion()
            || std::abs(ca.Radius() - cb.Radius()) > Precision::Confusion()
            || !axisA.IsParallel(axisB, Precision::Angular())
            || std::abs(std::abs(a1 - a0) - std::abs(b1 - b0)) > Precision::Angular()) { return false; }
        const auto orientedA = a0 <= a1 ? axisA : axisA.Reversed(), orientedB = b0 <= b1 ? axisB : axisB.Reversed();
        if (!orientedA.IsEqual(orientedB, Precision::Angular())) { return false; }
        if (std::abs(std::abs(a1 - a0) - kTwoPi) <= Precision::Angular()) {
            // The seam of an analytic complete circle can move with trimming.
            return BRep_Tool::IsClosed(a) && BRep_Tool::IsClosed(b);
        }
    }
    if (first.GetType() == GeomAbs_Line || first.GetType() == GeomAbs_Circle) {
        return first.Value(a0).Distance(second.Value(b0)) <= Precision::Confusion()
            && first.Value(a1).Distance(second.Value(b1)) <= Precision::Confusion();
    }
    // For complex edges, require the identical native geometric curve in the
    // same placement and with the same full directed trim, never just samples.
    double low, high;
    TopLoc_Location locA, locB;
    const auto &curveA = BRep_Tool::Curve(a, locA, low, high), &curveB = BRep_Tool::Curve(b, locB, low, high);
    return !curveA.IsNull() && curveA == curveB && locA == locB
        && std::abs(a0 - b0) <= Precision::PConfusion() && std::abs(a1 - b1) <= Precision::PConfusion();
}

struct ThreadCylinderLoop { bool outer; std::vector<TopoDS_Edge> edges; };

std::optional<std::vector<ThreadCylinderLoop>> threadCylinderLoops(const TopoDS_Shape &shape) {
    std::vector<ThreadCylinderLoop> loops;
    for (const auto &member : mapShapes(shape, TopAbs_FACE)) {
        const auto face = TopoDS::Face(member);
        const auto outer = BRepTools::OuterWire(face);
        if (outer.IsNull()) { return std::nullopt; }
        for (TopoDS_Iterator wires(face); wires.More(); wires.Next()) {
            if (wires.Value().ShapeType() != TopAbs_WIRE) { return std::nullopt; }
            const auto wire = TopoDS::Wire(wires.Value());
            if (!BRep_Tool::IsClosed(wire)) { return std::nullopt; }
            const auto boundary = [&](const TopoDS_Edge &edge) {
                if (BRep_Tool::Degenerated(edge)) { return false; }
                if (!BRep_Tool::IsClosed(edge, face)) { return true; }
                // Clipping can leave two cached pcurves on an edge used only
                // once. Only paired, oppositely oriented uses are a seam.
                int forward = 0, reversed = 0;
                for (TopoDS_Iterator uses(wire); uses.More(); uses.Next()) {
                    const auto &use = uses.Value();
                    if (!use.IsSame(edge)) { continue; }
                    if (use.Orientation() == TopAbs_FORWARD) { ++forward; }
                    else if (use.Orientation() == TopAbs_REVERSED) { ++reversed; }
                    else { return true; }
                }
                return forward != 1 || reversed != 1;
            };
            size_t count = 0;
            for (TopoDS_Iterator edges(wire); edges.More(); edges.Next()) {
                if (edges.Value().ShapeType() != TopAbs_EDGE) { return std::nullopt; }
                if (boundary(TopoDS::Edge(edges.Value()))) { ++count; }
            }
            auto &loop = loops.emplace_back(ThreadCylinderLoop{wire.IsSame(outer), {}});
            for (BRepTools_WireExplorer edges(wire, face); edges.More(); edges.Next()) {
                const auto edge = edges.Current();
                if (!boundary(edge)) { continue; }
                if (!isOriented(edge)) { return std::nullopt; }
                loop.edges.push_back(edge);
            }
            if (count == 0 || loop.edges.size() != count) { return std::nullopt; }
        }
    }
    return loops;
}

bool threadCylinderRegionsMatch(const TopoDS_Shape &a, const TopoDS_Shape &b) {
    const auto first = threadCylinderLoops(a), second = threadCylinderLoops(b);
    if (!first || !second || first->size() != second->size()) { return false; }
    std::vector<bool> used(second->size());
    for (const auto &loop : *first) {
        bool matched = false;
        for (size_t i = 0; i < second->size() && !matched; ++i) {
            const auto &candidate = (*second)[i];
            if (used[i] || loop.outer != candidate.outer || loop.edges.size() != candidate.edges.size()) { continue; }
            for (size_t start = 0; start < loop.edges.size() && !matched; ++start) {
                matched = true;
                for (size_t edge = 0; edge < loop.edges.size(); ++edge) {
                    if (!threadBoundaryEdgesMatch(loop.edges[edge], candidate.edges[(start + edge) % loop.edges.size()])) {
                        matched = false;
                        break;
                    }
                }
            }
            if (matched) { used[i] = true; }
        }
        if (!matched) { return false; }
    }
    return true;
}

bool threadAnalyticFacesUnchanged(const std::vector<TopoDS_Face> &before, const std::vector<TopoDS_Face> &after,
                                  const Bnd_Box &region, bool allowCylinder) {
    struct CylinderSide { gp_Cylinder cylinder; bool internal; };
    using Support = std::variant<gp_Pln, CylinderSide>;
    struct SupportFaces { Support support; std::array<NCollection_List<TopoDS_Shape>, 2> sides; };
    std::vector<SupportFaces> groups;
    const auto faceSupport = [&](const TopoDS_Face &face) -> std::optional<Support> {
        if (!isOriented(face)) { return std::nullopt; }
        gp_Pln plane;
        if (supportPlane(face, plane)) { return plane; }
        if (!allowCylinder) { return std::nullopt; }
        const BRepAdaptor_Surface surface(face);
        if (surface.GetType() != GeomAbs_Cylinder) { return std::nullopt; }
        const auto cylinder = surface.Cylinder();
        return CylinderSide{cylinder, cylinder.Direct() != (face.Orientation() == TopAbs_FORWARD)};
    };
    const auto sameSupport = [](const Support &a, const Support &b) {
        if (a.index() != b.index()) { return false; }
        if (const auto *first = std::get_if<gp_Pln>(&a)) {
            const auto &second = std::get<gp_Pln>(b);
            return first->Axis().Direction().IsEqual(second.Axis().Direction(), Precision::Angular())
                && first->Distance(second.Location()) <= Precision::Confusion();
        }
        const auto &first = std::get<CylinderSide>(a), &second = std::get<CylinderSide>(b);
        const auto axis = first.cylinder.Axis(), other = second.cylinder.Axis();
        return first.internal == second.internal && axis.IsParallel(other, Precision::Angular())
            && gp_Lin(axis).Distance(other.Location()) <= Precision::Confusion()
            && std::abs(first.cylinder.Radius() - second.cylinder.Radius()) <= Precision::Confusion();
    };
    const auto groupFaces = [&](const std::vector<TopoDS_Face> &faces, size_t side) {
        for (const auto &face : faces) {
            const auto support = faceSupport(face);
            if (!support) { return false; }
            auto match = std::find_if(groups.begin(), groups.end(), [&](const auto &group) {
                return sameSupport(group.support, *support);
            });
            if (match == groups.end()) { groups.push_back({*support, {}}); match = groups.end() - 1; }
            match->sides[side].Append(face);
        }
        return true;
    };
    if (!groupFaces(before, 0) || !groupFaces(after, 1)) { return false; }

    double xMin, yMin, zMin, xMax, yMax, zMax;
    region.Get(xMin, yMin, zMin, xMax, yMax, zMax);
    NCollection_List<TopoDS_Shape> tools;
    tools.Append(BRepPrimAPI_MakeBox(gp_Pnt(xMin, yMin, zMin), gp_Pnt(xMax, yMax, zMax)).Shape());
    const auto negligibleArea = [](const TopoDS_Shape &shape) {
        if (shape.IsNull()) { return true; }
        GProp_GProps measured;
        BRepGProp::SurfaceProperties(shape, measured);
        return std::isfinite(measured.Mass()) && std::abs(measured.Mass()) <= tolerance * tolerance;
    };
    for (const auto &group : groups) {
        std::array<TopoDS_Shape, 2> clipped;
        for (size_t side = 0; side < clipped.size(); ++side) {
            if (group.sides[side].IsEmpty()) { continue; }
            BRepAlgoAPI_Common common;
            if (!runBoolean(common, group.sides[side], tools, false) || common.HasWarnings() || common.Shape().IsNull()) { return false; }
            clipped[side] = common.Shape();
        }
        const bool emptyA = negligibleArea(clipped[0]), emptyB = negligibleArea(clipped[1]);
        if (emptyA != emptyB) { return false; }
        if (emptyA) { continue; }
        if (std::holds_alternative<CylinderSide>(group.support)) {
            // The box clips have verified actual bounded faces; check their
            // full oriented boundary loops on the matched cylindrical side.
            if (!threadCylinderRegionsMatch(clipped[0], clipped[1])) { return false; }
            continue;
        }
        for (size_t side = 0; side < clipped.size(); ++side) {
            const auto difference = evalBoolean<BRepAlgoAPI_Cut>(clipped[side], clipped[1 - side]);
            if (!difference || !negligibleArea(*difference)) { return false; }
        }
    }
    return true;
}

bool threadRegionBoundaryUnchanged(const TopoDS_Shape &original, const TopoDS_Shape &final,
                                   const Bnd_Box &region, const Bnd_Box &inside, bool allowCylinder) {
    const auto regionalFaces = [&](const TopoDS_Shape &solid) {
        std::vector<TopoDS_Face> faces;
        for (TopExp_Explorer explorer(solid, TopAbs_FACE); explorer.More(); explorer.Next()) {
            const auto face = TopoDS::Face(explorer.Current());
            Bnd_Box bounds;
            BRepBndLib::Add(face, bounds, false);
            if (bounds.IsVoid() || bounds.IsOpen() || !region.IsOut(bounds)) { faces.push_back(face); }
        }
        return faces;
    };
    const auto before = regionalFaces(original), after = regionalFaces(final);
    if (before.empty() || after.empty()) { return false; }
    std::vector<bool> matched(after.size(), false);
    std::vector<TopoDS_Face> unmatchedBefore, unmatchedAfter;
    bool witnessed = false;
    for (const auto &face : before) {
        size_t index = 0;
        for (; index < after.size(); ++index) {
            if (!matched[index] && orientedThreadFaceMatches(face, after[index])) { break; }
        }
        if (index == after.size()) { unmatchedBefore.push_back(face); continue; }
        matched[index] = true;
        if (witnessed || !isOriented(face)) { continue; }
        // Conservative bounds alone can overlap the region even if the face
        // misses it. Require a shared boundary point inside the region.
        for (TopExp_Explorer explorer(face, TopAbs_VERTEX); explorer.More(); explorer.Next()) {
            if (!inside.IsOut(BRep_Tool::Pnt(TopoDS::Vertex(explorer.Current())))) {
                witnessed = true;
                break;
            }
        }
    }
    if (!witnessed) { return false; }
    for (size_t index = 0; index < after.size(); ++index) {
        if (!matched[index]) { unmatchedAfter.push_back(after[index]); }
    }
    // A remote cut or a joined tile can change the topological identity of a
    // surrounding stock without changing its local coverage around the thread.
    // Verify those analytic trims separately from complex helical surfaces.
    return (unmatchedBefore.empty() && unmatchedAfter.empty())
        || threadAnalyticFacesUnchanged(unmatchedBefore, unmatchedAfter, region, allowCylinder);
}

bool validThreadInspection(const MCGShape *stock, const char *wallKey, const char *startKey,
                           MCGThreadOptions options) {
    return stock && wallKey && startKey && options.nominalDiameter > 0 && options.pitch > 0 && options.length > 0
        && std::isfinite(options.nominalDiameter) && std::isfinite(options.pitch) && std::isfinite(options.length)
        && (!options.advanced || validateAdvancedThreadOptions(options).code == MCG_OK);
}

struct ThreadInspectionEnvelope { double inner, outer, depth, endMargin; };

std::optional<ThreadInspectionEnvelope> threadInspectionEnvelope(const ThreadWall &wall, MCGThreadOptions options, double scale) {
    const double stockRadius = wall.cylinder.Radius();
    const auto groove = metricGroove(wall.internal, options.nominalDiameter / 2, options.pitch, stockRadius);
    double innerRadius = std::min(groove.innerRadius, stockRadius);
    double outerRadius = std::max(groove.outerRadius, stockRadius);
    double depth = std::min(options.length, wall.length);
    if (options.advanced) {
        if (!advancedThreadFitsWall(options, wall)) { return std::nullopt; }
        const double first = metricThreadFirstCenter(options);
        depth = std::max(first + options.length + std::max(groove.innerHalfWidth, groove.outerHalfWidth),
                         first + metricThreadLeadInBeyondStart * options.pitch);
        const double entryRadius = metricThreadEntryRadius(groove, options.pitch, wall.internal);
        // Include the interior of a relieved bore so an added pin cannot pass
        // continuity verification merely by avoiding the helical surface.
        if (wall.internal) { innerRadius = 0; outerRadius = std::max(outerRadius, entryRadius); }
        else { innerRadius = std::min(innerRadius, entryRadius); }
    }
    // Keep the sleeve clear of the end faces at the current scale, including
    // when the thread was shrunk below the original modeling tolerance.
    const double endMargin = 2 * tolerance * std::max(1.0, scale);
    const double radialMargin = std::max(endMargin, 0.01 * options.pitch * scale);
    const double inner = innerRadius * scale - radialMargin, outer = outerRadius * scale + radialMargin;
    depth *= scale;
    if (!std::isfinite(depth) || !std::isfinite(inner) || !std::isfinite(outer) || outer <= tolerance) { return std::nullopt; }
    return ThreadInspectionEnvelope{inner, outer, depth, endMargin};
}

bool threadJoinOperandsClear(const MCGShape *const *bodies, size_t count, const TopLoc_Location &localization,
                             const Bnd_Box &region, const gp_Ax2 &probeFrame, double radius, double depth) {
    TopoDS_Shape cylinder;
    for (size_t index = 0; index < count; ++index) {
        const auto operand = bodies[index]->solid.Moved(localization);
        Bnd_Box bounds;
        BRepBndLib::AddOptimal(operand, bounds, false, true);
        if (!bounds.IsVoid() && !bounds.IsOpen() && region.IsOut(bounds)) { continue; }
        if (cylinder.IsNull()) { cylinder = BRepPrimAPI_MakeCylinder(probeFrame, radius, depth).Shape(); }
        const auto overlap = evalBoolean<BRepAlgoAPI_Common>(operand, cylinder);
        if (!overlap || TopExp_Explorer(*overlap, TopAbs_SOLID).More()) { return false; }
    }
    return count != 0;
}

bool threadRegionUnchanged(const MCGShape &threaded, const MCGShape &current, const ThreadWall &wall,
                           MCGThreadOptions options, double scale, const gp_Trsf &toLocal,
                           const MCGShape *const *addedBodies = nullptr, size_t addedBodyCount = 0) {
    const auto envelope = threadInspectionEnvelope(wall, options, scale);
    if (!envelope) { return false; }
    const auto [inner, outer, depth, endMargin] = *envelope;
    const TopLoc_Location localization(toLocal);
    const auto original = threaded.solid.Moved(localization);
    const auto final = current.solid.Moved(localization);

    Bnd_Box region, inside;
    const double positionTolerance = Precision::Confusion();
    region.Update(-outer, -outer, -endMargin, outer, outer, depth + endMargin);
    region.Enlarge(positionTolerance);
    inside.Update(-outer + positionTolerance, -outer + positionTolerance, -endMargin + positionTolerance,
                  outer - positionTolerance, outer - positionTolerance, depth + endMargin - positionTolerance);
    const gp_Ax2 probeFrame(gp_Pnt(0, 0, -endMargin), gp_Dir(0, 0, 1));
    const double probeDepth = depth + 2 * endMargin;
    // In a union of exact operands, a member keeps its thread when no other
    // member contributes material to the inspection cylinder. Cap merging
    // can change the topology even when that local material stays the same.
    if (threadJoinOperandsClear(addedBodies, addedBodyCount, localization, region, probeFrame, outer, probeDepth)) { return true; }
    if (threadRegionBoundaryUnchanged(original, final, region, inside, options.advanced != 0)) { return true; }

    auto probe = BRepPrimAPI_MakeCylinder(probeFrame, outer, probeDepth).Shape();
    if (inner > tolerance) {
        const auto sleeve = evalBoolean<BRepAlgoAPI_Cut>(probe, BRepPrimAPI_MakeCylinder(probeFrame, inner, probeDepth).Shape());
        if (!sleeve) { return false; }
        probe = *sleeve;
    }
    const auto originalRegion = evalBoolean<BRepAlgoAPI_Common>(original, probe), finalRegion = evalBoolean<BRepAlgoAPI_Common>(final, probe);
    if (!originalRegion || !TopExp_Explorer(*originalRegion, TopAbs_SOLID).More()
        || !finalRegion || !TopExp_Explorer(*finalRegion, TopAbs_SOLID).More()) { return false; }

    const double innerRadius = std::max(0.0, inner);
    const double scaledFloor = 1e-6 * scale * scale * scale;
    const double volumeLimit = std::max(scaledFloor, kPi * (outer * outer - innerRadius * innerRadius) * probeDepth * 1e-9);
    // A fill and a trim can cancel in an ordinary volume comparison. Test
    // both directional differences so each type of change is visible.
    return threadRegionDifferenceIsNegligible(*originalRegion, *finalRegion, volumeLimit)
        && threadRegionDifferenceIsNegligible(*finalRegion, *originalRegion, volumeLimit);
}

template <typename Fn>
MCGStatus runThreadInspection(const MCGShape *stock, const char *wallKey, const char *startKey,
                              MCGThreadOptions options, Fn &&fn) {
    return guarded([&] {
        ThreadWall wall;
        size_t start = 0;
        if (const auto result = resolveThreadSupport(stock, wallKey, startKey, wall, start); result.code != MCG_OK) { return result; }
        if (!threadInspectionFitsWall(options, wall)) { return status(); }
        return fn(wall, start);
    });
}
}

MCGStatus mcg_authored_hole_shafts_proven(const MCGShape *stock, const MCGShape *drilled, const MCGShape *current,
                                         const MCGPoint *centers, MCGPoint outward, const MCGPoint *currentCenters,
                                         MCGPoint currentOutward, size_t count, double diameter, double seatDepth,
                                         double shaftLength, uint8_t *proven) {
    if (!stock || !drilled || !current || !centers || !currentCenters || !proven || count == 0 || count > 100) {
        return status(MCG_INVALID_INPUT, "The stock, drilled and current solids and matching Hole positions are required.");
    }
    std::fill_n(proven, count, uint8_t{});
    gp_Pnt origin;
    gp_Dir normal, currentNormal;
    if (!dimension(diameter) || !std::isfinite(seatDepth) || seatDepth < 0 || !std::isfinite(shaftLength) || shaftLength < 0
        || !parseOriginNormal({0, 0, 0}, outward, origin, normal)
        || !parseOriginNormal({0, 0, 0}, currentOutward, origin, currentNormal)) {
        return status(MCG_INVALID_INPUT, "The shaft dimensions or Hole axis are invalid.");
    }
    if (stock->solid.IsSame(drilled->solid)) { return status(); }
    return guarded([&] {
        const auto drilledFaces = mapShapes(drilled->solid, TopAbs_FACE), currentFaces = mapShapes(current->solid, TopAbs_FACE);
        const auto drilledEdges = edgeFaceMap(drilled->solid), currentEdges = edgeFaceMap(current->solid);
        const auto inward = normal.Reversed(), currentInward = currentNormal.Reversed();
        const double radius = diameter / 2;
        const bool through = shaftLength == 0;
        for (size_t i = 0; i < count; ++i) {
            if (!isFinite(centers[i]) || !isFinite(currentCenters[i])) { continue; }
            const auto mouth = toPnt(centers[i]), currentMouth = toPnt(currentCenters[i]);
            const auto bore = presetShaft(drilledFaces, drilledEdges, mouth, inward, radius, seatDepth, shaftLength, through);
            if (!bore) { continue; }
            const auto remainder = presetShaft(currentFaces, currentEdges, currentMouth, currentInward, radius, seatDepth,
                                                bore->length, through);
            if (!remainder) { continue; }
            const double expected = kPi * radius * radius * bore->length, volumeTolerance = std::max(1e-10, expected * 1e-9);
            const auto before = shaftMaterialVolume(stock->solid, mouth, inward, radius, seatDepth, bore->length);
            if (!before || std::abs(*before - expected) > volumeTolerance) { continue; }
            const auto after = shaftMaterialVolume(drilled->solid, mouth, inward, radius, seatDepth, bore->length);
            if (!after || *after > volumeTolerance) { continue; }
            const bool samePose = drilled->solid.IsSame(current->solid) && mouth.IsEqual(currentMouth, Precision::Confusion())
                && inward.IsEqual(currentInward, Precision::Angular());
            const auto live = samePose ? after
                : shaftMaterialVolume(current->solid, currentMouth, currentInward, radius, seatDepth, remainder->length);
            if (live && *live <= volumeTolerance) { proven[i] = 1; }
        }
        return status();
    });
}

MCGStatus mcg_thread_rims(const MCGShape *target, const char *wallKey,
                          uint32_t *ordinals, size_t capacity, size_t *count) {
    if (const auto r = initOrdinalOutput(ordinals, capacity, count, "An edge count and valid ordinal buffer are required."); r.code != MCG_OK) { return r; }
    return guarded([&] {
        ThreadWall wall;
        if (auto result = resolveThreadWall(target, wallKey, wall); result.code != MCG_OK) { return result; }
        const auto edges = mapShapes(target->solid, TopAbs_EDGE);
        std::vector<uint32_t> matches;
        for (const auto &rim : wall.rims) {
            const auto ordinal = static_cast<uint32_t>(edges.FindIndex(rim));
            if (ordinal && mcg_subshape_key(target, MCG_EDGE, ordinal)) { matches.push_back(ordinal); }
        }
        return writeBuffer(matches, ordinals, capacity, count, "The rim ordinal buffer is too small.");
    });
}

MCGStatus mcg_thread_support(const MCGShape *target, const char *wallKey, const char *startKey, MCGThreadSupport *out) {
    if (const auto r = initOut(out, "A thread support output is required."); r.code != MCG_OK) { return r; }
    return guarded([&] {
        ThreadWall wall;
        size_t start = 0;
        if (auto result = resolveThreadSupport(target, wallKey, startKey, wall, start); result.code != MCG_OK) { return result; }
        const auto frame = threadFrame(wall, start);
        *out = {wall.internal ? 1 : 0, 2 * wall.cylinder.Radius(), wall.length,
                toPoint(frame.Location()), toPoint(gp_Vec(frame.Direction()))};
        return status();
    });
}

MCGStatus mcg_thread_region_unchanged_with_options(const MCGShape *stock, const MCGShape *threaded, const MCGShape *current,
                                      const char *wallKey, const char *startKey, MCGThreadOptions options, MCGQuaternion rotation, MCGPoint translation, int32_t *unchanged) {
    if (!unchanged) { return status(MCG_INVALID_INPUT, "A thread inspection result is required."); }
    *unchanged = 0;
    gp_Trsf move;
    if (!threaded || !current || !validThreadInspection(stock, wallKey, startKey, options)
        || !parseQuaternionTransform(rotation, translation, move)) {
        return status(MCG_INVALID_INPUT, "A valid thread and finite placement are required.");
    }
    return runThreadInspection(stock, wallKey, startKey, options, [&](const ThreadWall &wall, size_t start) {
        gp_Trsf toLocal;
        toLocal.SetDisplacement(threadFrame(wall, start), gp_Ax3());
        *unchanged = threadRegionUnchanged(*threaded, *current, wall, options, 1, toLocal * move.Inverted());
        return status();
    });
}

MCGStatus mcg_thread_region_unchanged_at_pose_with_options(const MCGShape *stock, const MCGShape *threaded, const MCGShape *current,
                                             const char *wallKey, const char *startKey, MCGThreadOptions options, MCGPoint startCenter, MCGPoint inward, double lengthScale,
                                             const MCGShape *const *addedBodies, size_t addedBodyCount, int32_t *unchanged) {
    if (!unchanged) { return status(MCG_INVALID_INPUT, "A thread inspection result is required."); }
    *unchanged = 0;
    gp_Pnt origin;
    gp_Dir axis;
    if (!threaded || !current || !validThreadInspection(stock, wallKey, startKey, options)
        || !parseOriginNormal(startCenter, inward, origin, axis) || !(lengthScale > 0) || !std::isfinite(lengthScale)
        || (addedBodyCount && !addedBodies)) {
        return status(MCG_INVALID_INPUT, "A valid thread and finite placement are required.");
    }
    for (size_t index = 0; index < addedBodyCount; ++index) {
        if (!addedBodies[index]) { return status(MCG_INVALID_INPUT, "An added body is missing."); }
    }
    return runThreadInspection(stock, wallKey, startKey, options, [&](const ThreadWall &wall, size_t) {
        // The sleeve is coaxial and independent of the roll angle. A proper
        // transform localizes both actual solids without reflecting them again.
        gp_Trsf toLocal;
        toLocal.SetDisplacement(gp_Ax3(origin, axis), gp_Ax3());
        *unchanged = threadRegionUnchanged(*threaded, *current, wall, options, lengthScale, toLocal,
                                          addedBodies, addedBodyCount);
        return status();
    });
}

MCGStatus mcg_thread_intersection_relation_with_options(const MCGShape *stock, const MCGShape *current,
                                          const char *wallKey, const char *startKey, MCGThreadOptions options, MCGPoint startCenter, MCGPoint inward, double lengthScale,
                                          const MCGShape *const *otherOperands, size_t otherOperandCount,
                                          MCGThreadIntersectionRelation *relation) {
    if (!relation) { return status(MCG_INVALID_INPUT, "A thread intersection relation output is required."); }
    *relation = MCG_THREAD_INTERSECTION_INTERSECTS;
    gp_Pnt origin;
    gp_Dir axis;
    if (!current || current->solid.IsNull() || !validThreadInspection(stock, wallKey, startKey, options)
        || !parseOriginNormal(startCenter, inward, origin, axis) || !(lengthScale > 0) || !std::isfinite(lengthScale)) {
        return status(MCG_INVALID_INPUT, "A valid thread and finite placement are required.");
    }
    if (!otherOperands || !otherOperandCount) { return status(MCG_INVALID_INPUT, "The other intersection operands are required."); }
    for (size_t index = 0; index < otherOperandCount; ++index) {
        if (!otherOperands[index] || otherOperands[index]->solid.IsNull()) {
            return status(MCG_INVALID_INPUT, "An intersection operand is missing.");
        }
    }
    return runThreadInspection(stock, wallKey, startKey, options, [&](const ThreadWall &wall, size_t) {
        const auto envelope = threadInspectionEnvelope(wall, options, lengthScale);
        if (!envelope) { return status(); }
        const double probeDepth = envelope->depth + 2 * envelope->endMargin;
        if (!std::isfinite(probeDepth) || probeDepth <= tolerance) { return status(); }

        gp_Trsf toLocal;
        toLocal.SetDisplacement(gp_Ax3(origin, axis), gp_Ax3());
        const TopLoc_Location localization(toLocal);
        const auto retained = current->solid.Moved(localization);
        const auto retainedBounds = boundedBox(retained, true);
        if (!retainedBounds) { return status(); }

        const gp_Ax2 frame(gp_Pnt(0, 0, -envelope->endMargin), gp_Dir(0, 0, 1));
        const auto probe = BRepPrimAPI_MakeCylinder(frame, envelope->outer, probeDepth).Shape();
        if (inspectionGuardClearsIntersection(probe, retained, *retainedBounds)) {
            *relation = MCG_THREAD_INTERSECTION_DISCARDED;
            return status();
        }

        const auto probeBounds = boundedBox(probe, true);
        if (!probeBounds) { return status(); }
        const auto probeMin = probeBounds->CornerMin(), probeMax = probeBounds->CornerMax();
        // Intersect preserves the incoming thread only where every other operand covers it.
        for (size_t index = 0; index < otherOperandCount; ++index) {
            const auto operand = otherOperands[index]->solid.Moved(localization);
            const auto bounds = boundedBox(operand, true);
            if (!bounds || bounds->IsOut(probeMin) || bounds->IsOut(probeMax)) { return status(); }
            const auto uncovered = evalBoolean<BRepAlgoAPI_Cut>(probe, operand);
            if (!uncovered || uncovered->ShapeType() != TopAbs_COMPOUND || TopoDS_Iterator(*uncovered).More()) { return status(); }
        }
        *relation = MCG_THREAD_INTERSECTION_RETAINED;
        return status();
    });
}

MCGStatus mcg_thread_split_relation_with_options(const MCGShape *stock, const char *wallKey, const char *startKey,
                                    MCGThreadOptions options,
                                    MCGPoint startCenter, MCGPoint inward, double lengthScale,
                                    MCGPoint planeOrigin, MCGPoint retainedNormal, MCGThreadSplitRelation *relation) {
    if (!relation) { return status(MCG_INVALID_INPUT, "A thread split relation output is required."); }
    *relation = MCG_THREAD_SPLIT_INTERSECTS;
    gp_Pnt origin, splitOrigin;
    gp_Dir axis, splitNormal;
    if (!validThreadInspection(stock, wallKey, startKey, options)
        || !parseOriginNormal(startCenter, inward, origin, axis) || !(lengthScale > 0) || !std::isfinite(lengthScale)
        || !parseOriginNormal(planeOrigin, retainedNormal, splitOrigin, splitNormal)) {
        return status(MCG_INVALID_INPUT, "A valid thread placement and split plane are required.");
    }
    return runThreadInspection(stock, wallKey, startKey, options, [&](const ThreadWall &wall, size_t) {
        const auto envelope = threadInspectionEnvelope(wall, options, lengthScale);
        if (!envelope) { return status(); }

        const gp_Vec normal(splitNormal), threadAxis(axis);
        const double atStart = gp_Vec(splitOrigin, origin).Dot(normal);
        const double axialProjection = threadAxis.Dot(normal);
        const double radialReach = envelope->outer * threadAxis.Crossed(normal).Magnitude();
        const double atFirstEnd = atStart - envelope->endMargin * axialProjection;
        const double atLastEnd = atStart + (envelope->depth + envelope->endMargin) * axialProjection;
        const double nearest = std::min(atFirstEnd, atLastEnd) - radialReach;
        const double farthest = std::max(atFirstEnd, atLastEnd) + radialReach;
        if (!std::isfinite(nearest) || !std::isfinite(farthest)) { return status(); }
        // Keep contact and near-contact in material verification, using the split's linear tolerance.
        if (nearest > tolerance) { *relation = MCG_THREAD_SPLIT_RETAINED; }
        else if (farthest < -tolerance) { *relation = MCG_THREAD_SPLIT_DISCARDED; }
        return status();
    });
}

MCGStatus mcg_thread(const MCGShape *target, const char *wallKey, const char *startKey, double nominalDiameter,
                     double pitch, double length, const char *seed, MCGShape **out) {
    if (!out || !seed || !*seed) { return status(MCG_INVALID_INPUT, "A shape output and feature seed are required."); }
    *out = nullptr;
    if (!(nominalDiameter >= 1 && nominalDiameter <= 200)) {
        return status(MCG_INVALID_INPUT, "Enter a thread diameter from 1 to 200 mm.", MCG_INPUT_THREAD_DIAMETER);
    }
    if (!(pitch >= 0.2 && pitch <= 10) || nominalDiameter / 2 - 0.613434661 * pitch <= tolerance) {
        return status(MCG_INVALID_INPUT, "Enter a pitch from 0.2 to 10 mm that leaves a positive root radius.", MCG_INPUT_THREAD_PITCH);
    }
    if (!(length >= pitch && length <= 32 * pitch)) {
        return status(MCG_INVALID_INPUT, "Thread length must cover one to 32 pitches.", MCG_INPUT_THREAD_LENGTH);
    }
    return guarded([&] {
        ThreadWall wall;
        size_t start = 0;
        if (auto result = resolveThreadSupport(target, wallKey, startKey, wall, start); result.code != MCG_OK) { return result; }
        if (length > wall.length + tolerance) {
            return status(MCG_INVALID_INPUT, "Thread length exceeds the selected cylindrical wall.", MCG_INPUT_THREAD_LENGTH);
        }
        const double radius = wall.cylinder.Radius(), nominalRadius = nominalDiameter / 2;
        const double inset = nominalRadius - radius;
        if (wall.internal && !(inset >= 0.2 * pitch - tolerance && inset <= 0.575 * pitch + tolerance)) {
            return status(MCG_INVALID_INPUT, "Use a matching pilot bore. A diameter equal to the thread diameter minus the pitch is suitable.",
                          MCG_INPUT_THREAD_DIAMETER);
        }
        if (!wall.internal && !(inset >= -tolerance && inset <= 0.125 * pitch + tolerance)) {
            return status(MCG_INVALID_INPUT, "Use a shaft at or just below the thread diameter.", MCG_INPUT_THREAD_DIAMETER);
        }
        gp_Trsf place;
        place.SetDisplacement(gp_Ax3(), threadFrame(wall, start));
        const TopLoc_Location placement(place);
        const double depth = std::min(length, wall.length);
        const auto groove = metricGroove(wall.internal, nominalRadius, pitch, radius);
        if (!threadStockContains(*target, wall.internal, radius, groove, depth, placement)) {
            return status(MCG_INVALID_INPUT, "There is insufficient continuous material around the thread root.", MCG_INPUT_FACES);
        }
        const auto tool = makeThreadCutter(groove, pitch, depth, placement, seed);
        if (!tool) { return status(MCG_INVALID_SHAPE, "OCCT could not build a bounded thread cutter.", MCG_INPUT_THREAD_LENGTH); }
        MCGProperties before{};
        if (const auto valid = oneValidSolid(*target, before); valid.code != MCG_OK) { return valid; }
        const auto expected = threadRemovalVolume(groove, wall.internal, radius, pitch, depth);
        const auto result = cutThread(*target, *tool, before, expected, out);
        if (result.code == MCG_OK || !wall.internal) { return result; }
        if (const auto alternate = openBoreThreadCutter(*target, *tool, radius, pitch, depth, placement)) {
            const auto retry = cutThread(*target, *alternate, before, expected, out);
            if (retry.code == MCG_OK) { return retry; }
        }
        return status(MCG_INVALID_SHAPE, "OCCT could not cut this internal thread within its end limits. Try a shorter thread.",
                      MCG_INPUT_THREAD_LENGTH);
    });
}

namespace {
MCGStatus cancelledLeadPart() { return status(MCG_CANCELLED, "Lead screw or nut generation was canceled."); }

struct LeadShapeDimensions {
    double major, pitch, screwLength, nutLength, clearance, slope;
    int32_t starts, hand;

    double lead() const { return pitch * starts; }
    double minor() const { return major - pitch / 2; }
    double bore() const { return minor() + clearance; }
    double nutOuter() const { return major + pitch; }
    double firstCenter() const { return 0.65 * pitch; }
    double lastCenter(double length) const { return length - 0.85 * pitch; }
    double nutOpening(double radius) const {
        return pitch / 4 + slope * (major - radius) + clearance * (1 + slope);
    }
    double screwRidge(double radius) const { return pitch / 4 + slope * (major - radius); }
    double ridgePhase(double z, int32_t start) const {
        return start * kTwoPi / starts + hand * kTwoPi * (z - firstCenter()) / lead();
    }
};

MCGStatus leadDimensions(double diameter, double pitch, double screwLength, double nutLength, double clearance,
                         int32_t starts, int32_t leftHand, int32_t acme, bool nut, LeadShapeDimensions &result) {
    constexpr double inputTolerance = 1e-8;
    if (!(starts >= 1 && starts <= 4 && (leftHand == 0 || leftHand == 1) && (acme == 0 || acme == 1))) {
        return status(MCG_INVALID_INPUT, "Choose a lead screw form, a hand, and one to four starts.");
    }
    if (!(pitch >= 0.5 && pitch <= 6)) {
        return status(MCG_INVALID_INPUT, "Enter a lead screw pitch from 0.5 to 6 mm.", MCG_INPUT_THREAD_PITCH);
    }
    if (!(diameter >= 3 * pitch - inputTolerance && diameter <= 50)) {
        return status(MCG_INVALID_INPUT, "Enter a diameter at least three times the pitch and at most 50 mm.",
                      MCG_INPUT_THREAD_DIAMETER);
    }
    const double maxScrewLength = (starts >= 3 ? 10 : 14) * pitch;
    const double maxNutLength = (starts >= 3 ? 6 : 8) * pitch;
    if (nut && !(nutLength >= 4.75 * pitch - inputTolerance && nutLength <= maxNutLength + inputTolerance)) {
        return status(MCG_INVALID_INPUT, "Enter a nut length of 4.75 to 8 pitches for one or two starts, or 4.75 to 6 for three or four.",
                      MCG_INPUT_THREAD_LENGTH);
    }
    const double minScrewLength = nut ? nutLength + pitch : 5 * pitch;
    if (!(screwLength >= minScrewLength - inputTolerance && screwLength <= maxScrewLength + inputTolerance)) {
        return status(MCG_INVALID_INPUT, nut
            ? "Use a screw at least one pitch longer than the nut and within the length limit for its starts."
            : "Enter a screw length of 5 to 14 pitches for one or two starts, or 5 to 10 for three or four.",
            MCG_INPUT_THREAD_LENGTH);
    }
    if (nut && !(clearance >= 0.025 * pitch - inputTolerance && clearance <= 0.10 * pitch + inputTolerance)) {
        return status(MCG_INVALID_INPUT, "Enter a radial clearance between 2.5% and 10% of the pitch.", MCG_INPUT_AMOUNT);
    }
    result = {diameter / 2, pitch, screwLength, nutLength, clearance, std::tan((acme ? 14.5 : 15) * kPi / 180),
              starts, leftHand ? -1 : 1};
    return status();
}

std::unique_ptr<MCGShape> makeLeadCylinder(double radius, double length, double z, const char *seed,
                                          const char *group, double seam) {
    const gp_Ax2 frame(gp_Pnt(0, 0, z), gp_Dir(0, 0, 1), gp_Dir(std::cos(seam), std::sin(seam), 0));
    auto result = makeResultShape(BRepPrimAPI_MakeCylinder(frame, radius, length).Shape(), std::string(group) + "/" + seed);
    const auto faces = mapShapes(result->solid, TopAbs_FACE);
    for (int i = 1; i <= faces.Extent(); ++i) {
        const auto surface = BRepAdaptor_Surface(TopoDS::Face(faces(i)));
        const char *role = "wall";
        if (surface.GetType() == GeomAbs_Plane) {
            role = std::abs(surface.Plane().Location().Z() - z) <= tolerance ? "near-end" : "far-end";
        }
        result->tags.push_back({faces(i), subshapeKey(group, role, seed), static_cast<uint32_t>(i)});
    }
    return result;
}

std::optional<gp_Circ> completeCircle(const TopoDS_Edge &edge);
bool sameCircle(const gp_Circ &first, const gp_Circ &second);

void publishLeadStockRims(MCGShape &part, const char *group, const char *seed, double length,
                          double nearRadius, double farRadius) {
    struct EndRim { const char *cap, *rim; double z, radius; };
    const std::array ends{EndRim{"near-end", "near-rim", 0, nearRadius}, EndRim{"far-end", "far-rim", length, farRadius}};
    const auto edges = mapShapes(part.solid, TopAbs_EDGE);
    for (const auto &end : ends) {
        // Follow the authored cap through exact cut history and name its actual outer boundary.
        const auto capKey = subshapeKey(group, end.cap, seed);
        const auto *cap = resolve(&part, TopAbs_FACE, capKey.c_str());
        if (!cap) { continue; }
        const auto wireEdges = mapShapes(BRepTools::OuterWire(TopoDS::Face(*cap)), TopAbs_EDGE);
        if (wireEdges.Extent() != 1) { continue; }
        const auto &edge = wireEdges(1);
        const auto circle = completeCircle(TopoDS::Edge(edge));
        const gp_Circ nominal(gp_Ax2(gp_Pnt(0, 0, end.z), gp_Dir(0, 0, 1)), end.radius);
        const auto ordinal = static_cast<uint32_t>(edges.FindIndex(edge));
        if (!ordinal || !circle || !sameCircle(*circle, nominal)) { continue; }

        publishTagKey(part, edge, ordinal, subshapeKey(group, end.rim, seed), true, true);
    }
}

std::unique_ptr<MCGShape> makeFiniteHelicalCutter(const ThreadGroove &groove, double z, double lead,
                                                double length, int32_t hand, const char *kind, const Strings &sources,
                                                const occ::handle<CancelProgress> &progress) {
    const gp_Dir axis(0, 0, 1), radial(std::cos(groove.phase), std::sin(groove.phase), 0);
    const double rise = lead / kTwoPi;
    const auto cylinder = new Geom_CylindricalSurface(gp_Ax3(gp_Pnt(0, 0, z), axis, radial), groove.guideRadius);
    const auto helix = new Geom2d_Line(gp_Pnt2d(0, 0), gp_Dir2d(hand, rise));
    auto path = BRepBuilderAPI_MakeEdge(helix, cylinder, 0, std::hypot(1.0, rise) * length / rise);
    if (!path.IsDone() || !BRepLib::BuildCurve3d(path.Edge(), 1e-8, GeomAbs_C1, 14, 0)) { return nullptr; }
    const auto point = [&](double radius, double offset) {
        return gp_Pnt(radius * radial.X(), radius * radial.Y(), z + offset);
    };
    BRepBuilderAPI_MakePolygon profile;
    profile.Add(point(groove.innerRadius, -groove.innerHalfWidth));
    profile.Add(point(groove.outerRadius, -groove.outerHalfWidth));
    profile.Add(point(groove.outerRadius, groove.outerHalfWidth));
    profile.Add(point(groove.innerRadius, groove.innerHalfWidth));
    profile.Close();
    if (!profile.IsDone()) { return nullptr; }

    BRepOffsetAPI_MakePipeShell pipe(BRepBuilderAPI_MakeWire(path.Edge()).Wire());
    // A fixed axial binormal keeps the straight flanks in the radial/axial plane throughout a turn.
    pipe.SetMode(axis);
    pipe.SetTolerance(1e-8, 1e-8, 1e-8);
    pipe.SetMaxDegree(14);
    pipe.SetMaxSegments(128);
    pipe.Add(profile.Wire(), false, false);
    pipe.Build(Message_ProgressIndicator::Start(progress));
    if (isCancelled(progress) || !pipe.IsDone() || !pipe.MakeSolid()) { return nullptr; }
    MCGProperties measured{};
    if (oneValidSolid(pipe.Shape(), measured).code != MCG_OK) { return nullptr; }
    auto result = makeResultShape(soleSolid(pipe.Shape()), {});
    result->remember(measured);
    const auto faces = mapShapes(result->solid, TopAbs_FACE);
    const auto edges = mapShapes(profile.Wire(), TopAbs_EDGE);
    constexpr std::array roles{"first-flank", "outer-root", "second-flank", "inner-root"};
    for (int edge = 1; edge <= edges.Extent() && edge <= static_cast<int>(roles.size()); ++edge) {
        int ordinal = 0;
        for (const auto &generated : pipe.Generated(edges(edge))) {
            const int current = faces.FindIndex(generated);
            if (!current) { continue; }
            if (ordinal && ordinal != current) { ordinal = 0; break; }
            ordinal = current;
        }
        if (ordinal) {
            result->tags.push_back({faces(ordinal), subshapeKey(kind, roles[edge - 1], sources),
                                    static_cast<uint32_t>(ordinal)});
        }
    }
    return result;
}

std::unique_ptr<MCGShape> makeLeadCutter(const ThreadGroove &groove, const LeadShapeDimensions &dimensions,
                                       double length, int32_t start, const char *seed,
                                       const occ::handle<CancelProgress> &progress) {
    return makeFiniteHelicalCutter(groove, dimensions.firstCenter(), dimensions.lead(), length, dimensions.hand,
                                  "lead-groove", {seed, std::to_string(start)}, progress);
}

void retainLeadFaceKeys(MCGShape &result, BRepAlgoAPI_Cut &cut, const MCGShape &stock, const MCGShape &tool) {
    const auto faces = mapShapes(result.solid, TopAbs_FACE);
    std::map<uint32_t, std::optional<std::string>> uniqueKeys;
    for (const MCGShape *input : {&stock, &tool}) {
        for (const auto &tag : input->tags) {
            if (tag.shape.ShapeType() != TopAbs_FACE) { continue; }
            std::set<int> descendants;
            if (const int retained = faces.FindIndex(tag.shape)) { descendants.insert(retained); }
            for (const auto &modified : cut.Modified(tag.shape)) {
                if (const int ordinal = faces.FindIndex(modified)) { descendants.insert(ordinal); }
            }
            if (descendants.size() != 1) { continue; }
            const auto [entry, inserted] = uniqueKeys.emplace(*descendants.begin(), tag.key);
            if (!inserted) { entry->second.reset(); }
        }
    }
    for (const auto &[ordinal, key] : uniqueKeys) {
        if (!key) { continue; }
        const auto &face = faces(static_cast<int>(ordinal));
        const auto found = std::find_if(result.tags.begin(), result.tags.end(), [&face](const auto &tag) {
            return tag.shape.IsSame(face);
        });
        if (found == result.tags.end()) { result.tags.push_back({face, *key, ordinal}); }
        else if (found->key != *key) { result.referenceAliases.push_back(*found); found->key = *key; }
    }
    result.invalidateLookupCache();
}

MCGStatus cutLeadStock(std::unique_ptr<MCGShape> &stock, const MCGShape &tool, MCGProperties &before,
                      const char *failure, const occ::handle<CancelProgress> &progress, double expected = 0) {
    if (isCancelled(progress)) { return cancelledLeadPart(); }
    BRepAlgoAPI_Cut cut;
    const bool ok = runBoolean(cut, stock->solid, tool.solid, true, Message_ProgressIndicator::Start(progress));
    if (isCancelled(progress)) { return cancelledLeadPart(); }
    MCGProperties after{};
    if (!ok || oneValidSolid(cut.Shape(), after).code != MCG_OK) {
        return status(MCG_INVALID_SHAPE, failure, MCG_INPUT_THREAD_LENGTH);
    }
    const double removed = before.volume - after.volume;
    const double minimum = std::max(1e-6, before.volume * 1e-9);
    if (removed <= minimum || (expected && std::abs(removed - expected) > std::max(1e-6, expected * 0.015))) {
        return status(MCG_INVALID_SHAPE, failure, MCG_INPUT_THREAD_LENGTH);
    }
    auto result = makeResultShape(soleSolid(cut.Shape()), stock->bodyKey);
    result->remember(after);
    if (hasZeroThickness(result->solid)) { return status(MCG_INVALID_SHAPE, failure, MCG_INPUT_THREAD_LENGTH); }
    mapHistory(*result, cut, {stock.get(), &tool});
    retainLeadFaceKeys(*result, cut, *stock, tool);
    stock = std::move(result);
    before = after;
    return status();
}

bool leadSample(BRepClass3d_SolidClassifier &part, double radius, double z, double angle, TopAbs_State expected) {
    part.Perform(gp_Pnt(radius * std::cos(angle), radius * std::sin(angle), z), Precision::Confusion());
    return part.State() == expected;
}

bool verifyLeadPhases(const TopoDS_Shape &shape, const LeadShapeDimensions &d, bool nut, double length,
                      double rearStart) {
    BRepClass3d_SolidClassifier part(shape);
    const double radius = (d.bore() + d.major) / 2;
    for (double z : {length / 2, rearStart - 0.1 * d.pitch}) {
        for (int32_t start = 0; start < d.starts; ++start) {
            const double ridge = d.ridgePhase(z, start);
            if (!leadSample(part, radius, z, ridge, nut ? TopAbs_OUT : TopAbs_IN)
                || !leadSample(part, radius, z, ridge + kPi / d.starts, nut ? TopAbs_IN : TopAbs_OUT)) { return false; }
        }
    }
    for (int quarter = 0; quarter < 4; ++quarter) {
        const double angle = quarter * kPi / 2;
        if (nut) {
            if (!leadSample(part, d.major, 0.02 * d.pitch, angle, TopAbs_OUT)
                || !leadSample(part, d.major, length - 0.02 * d.pitch, angle, TopAbs_OUT)) { return false; }
        } else if (!leadSample(part, d.minor(), 0.02 * d.pitch, angle, TopAbs_OUT)) { return false; }
    }
    return true;
}

bool verifyLeadFit(const MCGShape &screw, const MCGShape &nut, const LeadShapeDimensions &d) {
    BRepClass3d_SolidClassifier shaft(screw.solid), sleeve(nut.solid);
    for (double fraction : {1.0 / 3, 2.0 / 3}) {
        const double z = d.firstCenter() + (d.lastCenter(d.nutLength) - d.firstCenter()) * fraction;
        const double radius = d.bore() + (d.major - d.bore()) * fraction;
        const double opening = d.nutOpening(radius), ridgeWidth = d.screwRidge(radius), gap = opening - ridgeWidth;
        if (!(gap > 0 && opening < d.pitch / 2)) { return false; }
        for (int32_t start = 0; start < d.starts; ++start) {
            const double ridge = d.ridgePhase(z, start);
            const auto fits = [&](double offset, TopAbs_State shaftState, TopAbs_State sleeveState) {
                const double angle = ridge + offset * kTwoPi / d.lead();
                return leadSample(shaft, radius, z, angle, shaftState) && leadSample(sleeve, radius, z, angle, sleeveState);
            };
            if (!fits(0, TopAbs_IN, TopAbs_OUT) || !fits(d.pitch / 2, TopAbs_OUT, TopAbs_IN)) { return false; }
            // Sample halfway through the specified radial room at both diameters.
            const double crestGap = d.major + d.clearance / 2, rootGap = d.minor() + d.clearance / 2;
            const double valley = ridge + kPi / d.starts;
            if (!leadSample(shaft, crestGap, z, ridge, TopAbs_OUT) || !leadSample(sleeve, crestGap, z, ridge, TopAbs_OUT)
                || !leadSample(shaft, rootGap, z, valley, TopAbs_OUT) || !leadSample(sleeve, rootGap, z, valley, TopAbs_OUT)) {
                return false;
            }
            for (int sign : {-1, 1}) {
                if (!fits(sign * (ridgeWidth - gap / 2), TopAbs_IN, TopAbs_OUT)
                    || !fits(sign * (ridgeWidth + gap / 2), TopAbs_OUT, TopAbs_OUT)
                    || !fits(sign * (opening + d.pitch / 2) / 2, TopAbs_OUT, TopAbs_IN)) { return false; }
            }
        }
    }
    return true;
}

MCGStatus constructLeadPart(const LeadShapeDimensions &d, const MCGShape *screw, const char *seed, double seam,
                           const occ::handle<CancelProgress> &progress, MCGShape **out) {
    if (isCancelled(progress)) { return cancelledLeadPart(); }
    const bool nut = screw != nullptr;
    const double length = nut ? d.nutLength : d.screwLength;
    const double stockRadius = nut ? d.nutOuter() : d.major;
    const char *stockGroup = nut ? "matching-nut" : "lead-screw";
    const auto cylinder = [&](double radius, double depth, double z, const char *group) {
        return makeLeadCylinder(radius, depth, z, seed, group, seam);
    };
    auto part = cylinder(stockRadius, length, 0, stockGroup);
    MCGProperties measured{};
    const auto stockFailure = status(MCG_INVALID_SHAPE, "The lead screw or nut blank failed dimensional validation.");
    if (oneValidSolid(*part, measured).code != MCG_OK) { return stockFailure; }
    const double lip = 0.025 * d.pitch;
    if (nut) {
        const auto bore = cylinder(d.bore(), length + 2 * lip, -lip, "lead-nut-bore");
        if (auto result = cutLeadStock(part, *bore, measured, stockFailure.message, progress); result.code != MCG_OK) { return result; }
    }
    const double nominal = kPi * length * (stockRadius * stockRadius - (nut ? d.bore() * d.bore() : 0));
    if (std::abs(measured.volume - nominal) > std::max(1e-6, nominal * 1e-8)) { return stockFailure; }

    const double inner = nut ? d.bore() : d.minor(), outer = nut ? d.major + d.clearance : d.major;
    const double overlap = 0.05 * d.pitch;
    const double cutterInner = inner - (nut ? overlap : 0), cutterOuter = outer + (nut ? 0 : overlap);
    const auto halfWidth = [&](double radius) {
        return nut ? d.nutOpening(radius) : d.pitch / 4 + d.slope * (radius - d.major);
    };
    ThreadGroove groove{(cutterInner + cutterOuter) / 2, cutterOuter, cutterInner,
                        halfWidth(cutterOuter), halfWidth(cutterInner), 0};
    const double threadLength = d.lastCenter(length) - d.firstCenter();
    const double expected = threadRemovalVolume(groove, nut, nut ? inner : outer, d.lead(), threadLength);
    for (int32_t start = 0; start < d.starts; ++start) {
        if (isCancelled(progress)) { return cancelledLeadPart(); }
        groove.phase = (start + (nut ? 0 : 0.5)) * kTwoPi / d.starts;
        const auto tool = makeLeadCutter(groove, d, threadLength, start, seed, progress);
        if (isCancelled(progress)) { return cancelledLeadPart(); }
        if (!tool) {
            return status(MCG_INVALID_SHAPE, "OCCT could not build the lead groove. Try reducing the length or starts.",
                          MCG_INPUT_THREAD_LENGTH);
        }
        if (auto result = cutLeadStock(part, *tool, measured,
                "The lead groove did not remove the expected material. Try reducing the length or starts.", progress, expected);
            result.code != MCG_OK) { return result; }
    }

    // Overlap the finite groove ends so no helical cap blocks the entry or the far nut opening.
    const double margin = std::max(groove.innerHalfWidth, groove.outerHalfWidth) + 0.01 * d.pitch;
    const double frontEnd = d.firstCenter() + margin, rearStart = d.lastCenter(length) - margin;
    const double reliefRadius = nut ? outer + lip : inner - lip;
    constexpr auto reliefFailure = "OCCT could not open the lead screw entry or both nut ends.";
    if (nut) {
        const auto front = cylinder(reliefRadius, frontEnd + lip, -lip, "lead-front-relief");
        const auto rear = cylinder(reliefRadius, length - rearStart + lip, rearStart, "lead-rear-relief");
        if (auto result = cutLeadStock(part, *front, measured, reliefFailure, progress); result.code != MCG_OK) { return result; }
        if (auto result = cutLeadStock(part, *rear, measured, reliefFailure, progress); result.code != MCG_OK) { return result; }
    } else {
        auto annulus = cylinder(cutterOuter, frontEnd + 2 * lip, -2 * lip, "lead-tip");
        const auto extended = cylinder(reliefRadius, frontEnd + 3 * lip, -3 * lip, "lead-tip-core");
        MCGProperties annulusProperties{};
        if (oneValidSolid(*annulus, annulusProperties).code != MCG_OK) { return stockFailure; }
        if (auto result = cutLeadStock(annulus, *extended, annulusProperties, reliefFailure, progress); result.code != MCG_OK) { return result; }
        if (auto result = cutLeadStock(part, *annulus, measured, reliefFailure, progress); result.code != MCG_OK) { return result; }
    }
    if (!verifyLeadPhases(part->solid, d, nut, length, rearStart)) {
        return status(MCG_INVALID_SHAPE, "The solid failed the lead groove phase or entry check.");
    }
    if (screw && !verifyLeadFit(*screw, *part, d)) {
        return status(MCG_INVALID_SHAPE, "The nut flanks do not match the source screw at the selected clearance.", MCG_INPUT_AMOUNT);
    }
    if (isCancelled(progress)) { return cancelledLeadPart(); }
    publishLeadStockRims(*part, stockGroup, seed, length, nut ? stockRadius : reliefRadius, stockRadius);
    part->remember(measured);
    *out = part.release();
    return status();
}

MCGStatus makeLeadPart(const LeadShapeDimensions &dimensions, const MCGShape *screw, const char *seed,
                      MCGShouldCancel callback, const void *context, MCGShape **out) {
    const auto progress = makeProgress(callback, context);
    const auto attempt = [&](double seam) {
        const auto result = guarded([&] { return constructLeadPart(dimensions, screw, seed, seam, progress, out); });
        return result.code != MCG_OK && isCancelled(progress) ? cancelledLeadPart() : result;
    };
    const auto initial = attempt(0);
    if ((initial.code != MCG_INVALID_SHAPE && initial.code != MCG_KERNEL_ERROR) || initial.input == MCG_INPUT_AMOUNT) {
        return initial;
    }
    // Reclock the analytic stock's periodic seam when OCCT mis-trims a fine helix at a seam crossing.
    // The dimensions, helical phase and validation are identical for both attempts.
    const auto retry = attempt(kPi / 8);
    return retry.code == MCG_OK || retry.code == MCG_CANCELLED ? retry : initial;
}

MCGStatus cancelledModeledThread() { return status(MCG_CANCELLED, "Modeled Thread generation was canceled."); }

struct MetricThreadBand {
    ThreadGroove groove;
    double first, last, endOfEntry, entryRadius, radialReach, halfWidth;
};

MetricThreadBand metricThreadBand(bool internal, double stockRadius, MCGThreadOptions options) {
    const auto groove = metricGroove(internal, options.nominalDiameter / 2, options.pitch, stockRadius);
    const double first = metricThreadFirstCenter(options), entry = metricThreadEntryRadius(groove, options.pitch, internal);
    return {groove, first, first + options.length, first + metricThreadLeadInBeyondStart * options.pitch, entry,
            internal ? entry : groove.outerRadius + 0.08 * options.pitch, std::max(groove.innerHalfWidth, groove.outerHalfWidth)};
}

MCGStatus checkAdvancedMetricThreadFit(const ThreadWall &wall, MCGThreadOptions options) {
    if (!advancedThreadFitsWall(options, wall)) {
        const bool offsetNeedsRoom = options.length + 2 * metricThreadRunout * options.pitch <= wall.length + tolerance;
        return status(MCG_INVALID_INPUT, "Thread length and start offset must leave 0.55 pitch of runout at each end.",
                      offsetNeedsRoom ? MCG_INPUT_THREAD_START_OFFSET : MCG_INPUT_THREAD_LENGTH);
    }
    const double diameter = 2 * wall.cylinder.Radius();
    if (options.catalogPilotDiameter > 0) {
        const double expected = wall.internal ? options.catalogPilotDiameter : options.nominalDiameter;
        if (std::abs(diameter - expected) > tolerance) {
            return status(MCG_INVALID_INPUT, wall.internal
                ? "Choose a complete pilot bore with the catalog tap-drill diameter."
                : "Choose a complete shaft with the nominal catalog diameter.", MCG_INPUT_THREAD_DIAMETER);
        }
        return status();
    }
    const double inset = (options.nominalDiameter - diameter) / 2;
    if (wall.internal && !(inset >= 0.2 * options.pitch - tolerance && inset <= 0.575 * options.pitch + tolerance)) {
        return status(MCG_INVALID_INPUT, "Use a matching pilot bore. A diameter equal to the thread diameter minus the pitch is suitable.",
                      MCG_INPUT_THREAD_DIAMETER);
    }
    if (!wall.internal && !(inset >= -tolerance && inset <= 0.125 * options.pitch + tolerance)) {
        return status(MCG_INVALID_INPUT, "Use a shaft at or just below the nominal thread diameter.", MCG_INPUT_THREAD_DIAMETER);
    }
    return status();
}

TopoDS_Shape metricThreadCylinder(double radius, double first, double last) {
    return BRepPrimAPI_MakeCylinder(gp_Ax2(gp_Pnt(0, 0, first), gp_Dir(0, 0, 1)), radius, last - first).Shape();
}

TopoDS_Shape metricThreadAnnulus(double inner, double outer, double first, double last,
                                 const occ::handle<CancelProgress> &progress) {
    if (isCancelled(progress)) { return {}; }
    BRepAlgoAPI_Cut ring;
    if (!runBoolean(ring, metricThreadCylinder(outer, first, last), metricThreadCylinder(inner, first, last),
                    false, Message_ProgressIndicator::Start(progress))
        || isCancelled(progress) || ring.HasWarnings() || ring.Shape().IsNull()) { return {}; }
    MCGProperties measured{};
    return oneValidSolid(ring.Shape(), measured).code == MCG_OK ? soleSolid(ring.Shape()) : TopoDS_Shape{};
}

std::optional<double> metricThreadOverlapVolume(const TopoDS_Shape &part, const TopoDS_Shape &tool,
                                                 const occ::handle<CancelProgress> &progress) {
    if (isCancelled(progress)) { return std::nullopt; }
    BRepAlgoAPI_Common operation;
    if (!runBoolean(operation, part, tool, false, Message_ProgressIndicator::Start(progress))
        || isCancelled(progress) || operation.HasWarnings() || operation.Shape().IsNull()) { return std::nullopt; }
    double volume = 0;
    return commonSolidVolume(operation.Shape(), MCG_INPUT_NONE, 0, volume).code == MCG_OK ? std::optional(volume) : std::nullopt;
}

std::unique_ptr<MCGShape> metricThreadEntryTool(bool internal, const MetricThreadBand &band, double pitch,
                                               const char *seed, const occ::handle<CancelProgress> &progress) {
    const double start = -0.1 * pitch;
    auto shape = internal ? metricThreadCylinder(band.entryRadius, start, band.endOfEntry)
                          : metricThreadAnnulus(band.entryRadius, band.radialReach, start, band.endOfEntry, progress);
    if (shape.IsNull()) { return {}; }
    auto result = makeResultShape(std::move(shape), {});
    const auto faces = mapShapes(result->solid, TopAbs_FACE);
    for (int ordinal = 1; ordinal <= faces.Extent(); ++ordinal) {
        const BRepAdaptor_Surface surface(TopoDS::Face(faces(ordinal)));
        const char *role = nullptr;
        if (surface.GetType() == GeomAbs_Cylinder && std::abs(surface.Cylinder().Radius() - band.entryRadius) <= tolerance) {
            role = "entry-wall";
        } else if (surface.GetType() == GeomAbs_Plane && std::abs(surface.Plane().Location().Z() - band.endOfEntry) <= tolerance) {
            role = "entry-shoulder";
        }
        if (role) {
            result->tags.push_back({faces(ordinal), subshapeKey("thread", role, seed), static_cast<uint32_t>(ordinal)});
        }
    }
    return result;
}

double metricThreadTotalRemoval(bool internal, double stockRadius, MCGThreadOptions options, const MetricThreadBand &band) {
    const auto &groove = band.groove;
    const double pitch = options.pitch, delta = band.endOfEntry - band.first;
    const double lo = internal ? stockRadius : groove.innerRadius, hi = internal ? groove.outerRadius : stockRadius;
    const double slope = (groove.outerHalfWidth - groove.innerHalfWidth) / (groove.outerRadius - groove.innerRadius);
    const double transition = std::clamp(groove.innerRadius + (delta - groove.innerHalfWidth) / slope, lo, hi);
    const auto integrand = [&](double radius) {
        const double width = groove.innerHalfWidth + (radius - groove.innerRadius) * slope;
        // Integrate the profile's axial width below the relief end over
        // the unwrapped helical path. The relief ends within the first turn.
        const double section = width <= delta ? 2 * width * delta : (delta + width) * (delta + width) / 2;
        return radius * section;
    };
    const auto integrate = [&](double a, double b) {
        const double middle = (a + b) / 2, half = (b - a) / 2, sampleOffset = half / std::sqrt(3.0);
        // Two-point Gauss integration is exact for each cubic segment.
        return half * (integrand(middle - sampleOffset) + integrand(middle + sampleOffset));
    };
    const double alreadyGrooved = kTwoPi / pitch * (integrate(lo, transition) + integrate(transition, hi));
    return threadRemovalVolume(groove, internal, stockRadius, pitch, options.length)
        + kPi * std::abs(band.entryRadius * band.entryRadius - stockRadius * stockRadius) * band.endOfEntry - alreadyGrooved;
}

int metricThreadMouthOrdinal(const ShapeMap &edges, const gp_Circ &nominal) {
    int match = 0;
    for (int ordinal = 1; ordinal <= edges.Extent(); ++ordinal) {
        const auto circle = completeCircle(TopoDS::Edge(edges(ordinal)));
        if (!circle || !sameCircle(*circle, nominal)) { continue; }
        if (match) { return 0; }
        match = ordinal;
    }
    return match;
}

bool tagMetricThreadMouth(MCGShape &shape, double radius, const char *seed) {
    const auto edges = mapShapes(shape.solid, TopAbs_EDGE);
    const auto ordinal = metricThreadMouthOrdinal(edges, gp_Circ(gp_Ax2(gp_Pnt(), gp_Dir(0, 0, 1)), radius));
    if (!ordinal) { return false; }
    publishTagKey(shape, edges(ordinal), static_cast<uint32_t>(ordinal), subshapeKey("thread", "entry-rim", seed), true, true);
    return true;
}

bool verifyMetricThreadPhase(const TopoDS_Shape &source, const TopoDS_Shape &finished, bool internal, double stockRadius,
                             const MetricThreadBand &band, MCGThreadOptions options) {
    BRepClass3d_SolidClassifier stock(source), result(finished);
    const double radius = internal ? (stockRadius + band.groove.outerRadius) / 2 : (band.groove.innerRadius + stockRadius) / 2;
    for (const double turn : {0.25, options.length / options.pitch - 0.25}) {
        const double z = band.first + turn * options.pitch;
        const double angle = band.groove.phase + (options.leftHand ? -1 : 1) * kTwoPi * turn;
        if (!leadSample(stock, radius, z, angle, TopAbs_IN) || !leadSample(result, radius, z, angle, TopAbs_OUT)
            || !leadSample(result, radius, z, angle + kPi, TopAbs_IN)) { return false; }
    }
    const double after = band.last + band.halfWidth + 0.02 * options.pitch;
    for (int sample = 0; sample < 8; ++sample) {
        if (!leadSample(result, radius, after, sample * kTwoPi / 8, TopAbs_IN)) { return false; }
    }
    return true;
}

MCGStatus buildAdvancedMetricThread(const MCGShape &target, const ThreadWall &wall, size_t start,
                                    MCGThreadOptions options, const char *seed,
                                    const occ::handle<CancelProgress> &progress, MCGShape **out) {
    if (isCancelled(progress)) { return cancelledModeledThread(); }
    const auto stockRadius = wall.cylinder.Radius();
    const auto band = metricThreadBand(wall.internal, stockRadius, options);
    const auto pitch = options.pitch;
    const auto inner = band.entryRadius + (wall.internal ? 0.002 : -0.015) * pitch;
    const auto outer = band.entryRadius + (wall.internal ? 0.01 : -0.01) * pitch;
    if (inner <= tolerance || outer <= inner || (wall.internal ? band.entryRadius <= stockRadius : band.entryRadius >= stockRadius)) {
        return status(MCG_INVALID_INPUT, "The pitch leaves insufficient material for a lead-in.", MCG_INPUT_THREAD_PITCH);
    }
    gp_Trsf fromLocal;
    fromLocal.SetDisplacement(gp_Ax3(), threadFrame(wall, start));
    const TopLoc_Location placement(fromLocal);
    const auto stock = copyRelocated(target, placement.Inverted());
    const auto approach = metricThreadOverlapVolume(stock.solid, metricThreadCylinder(band.radialReach, -0.1 * pitch, 0), progress);
    if (isCancelled(progress)) { return cancelledModeledThread(); }
    if (!approach || *approach > 1e-9) {
        return status(MCG_INVALID_INPUT, "The selected rim is obstructed. Choose an exposed shaft tip or bore mouth.",
                      MCG_INPUT_EDGES);
    }
    const auto axialStart = translationLocation(gp_Vec(0, 0, band.first - band.halfWidth));
    if (!threadStockContains(stock, wall.internal, stockRadius, band.groove, options.length + 2 * band.halfWidth, axialStart)) {
        return status(MCG_INVALID_SHAPE, "The stock cannot retain a continuous wall around this thread.", MCG_INPUT_THREAD_PITCH);
    }
    const auto groove = makeFiniteHelicalCutter(band.groove, band.first, pitch, options.length, options.leftHand ? -1 : 1,
                                                "thread-groove", {seed}, progress);
    if (isCancelled(progress)) { return cancelledModeledThread(); }
    const auto entry = metricThreadEntryTool(wall.internal, band, pitch, seed, progress);
    if (isCancelled(progress)) { return cancelledModeledThread(); }
    if (!groove || !entry) {
        return status(MCG_INVALID_SHAPE, "OCCT could not construct the finite groove or lead-in.", MCG_INPUT_THREAD_LENGTH);
    }
    MCGProperties before{}, after{};
    if (const auto check = oneValidSolid(stock.solid, before, 2 * kEnvelopeLimit); check.code != MCG_OK) { return check; }
    BRepAlgoAPI_Cut cut;
    NCollection_List<TopoDS_Shape> arguments, tools;
    arguments.Append(stock.solid); tools.Append(groove->solid); tools.Append(entry->solid);
    const bool cutOK = !isCancelled(progress)
        && runBoolean(cut, arguments, tools, true, Message_ProgressIndicator::Start(progress))
        && !cut.HasWarnings() && !cut.Shape().IsNull();
    if (isCancelled(progress)) { return cancelledModeledThread(); }
    if (!cutOK || oneValidSolid(cut.Shape(), after, 2 * kEnvelopeLimit).code != MCG_OK) {
        return status(MCG_INVALID_SHAPE, "OCCT could not cut the finite groove and lead-in without topology warnings.",
                      MCG_INPUT_THREAD_LENGTH);
    }
    const double expected = metricThreadTotalRemoval(wall.internal, stockRadius, options, band);
    if (!(expected > 0) || std::abs(before.volume - after.volume - expected) > std::max(1e-5, expected * 2e-4)) {
        return status(MCG_INVALID_SHAPE, "The modeled thread did not remove the expected groove and lead-in volume.",
                      MCG_INPUT_THREAD_LENGTH);
    }
    auto result = makeResultShape(soleSolid(cut.Shape()), target.bodyKey);
    if (hasZeroThickness(result->solid)) {
        return status(MCG_INVALID_SHAPE, "The thread leaves a zero-thickness wall or edge.", MCG_INPUT_THREAD_PITCH);
    }
    const double guardMargin = 0.002 * pitch;
    const auto guard = metricThreadAnnulus(inner, outer, guardMargin, band.endOfEntry - guardMargin, progress);
    const auto retained = guard.IsNull() ? std::nullopt : metricThreadOverlapVolume(result->solid, guard, progress);
    const double guardVolume = kPi * (outer * outer - inner * inner) * (band.endOfEntry - 2 * guardMargin);
    if (isCancelled(progress)) { return cancelledModeledThread(); }
    if (!retained || std::abs(*retained - guardVolume) > std::max(1e-8, guardVolume * 0.001)) {
        return status(MCG_INVALID_SHAPE, "The lead-in needs retained material around the entire opening.", MCG_INPUT_THREAD_PITCH);
    }
    const auto remaining = metricThreadOverlapVolume(result->solid, entry->solid, progress);
    if (isCancelled(progress)) { return cancelledModeledThread(); }
    if (!remaining || *remaining > 1e-9 || !verifyMetricThreadPhase(stock.solid, result->solid, wall.internal, stockRadius, band, options)) {
        return status(MCG_INVALID_SHAPE, "The native solid did not retain a clear lead-in and the requested pitch and hand.",
                      MCG_INPUT_THREAD_LENGTH);
    }
    mapHistory(*result, cut, {&stock, groove.get(), entry.get()});
    aliasBooleanSource(*result, cut, stock);
    if (!tagMetricThreadMouth(*result, band.entryRadius, seed)) {
        return status(MCG_INVALID_SHAPE, "The lead-in could not establish a unique circular entry rim.", MCG_INPUT_EDGES);
    }
    if (isCancelled(progress)) { return cancelledModeledThread(); }
    relocateBooleanGeometry(*result, placement);
    if (placement.IsIdentity()) { result->remember(after); }
    *out = result.release();
    return status();
}
}

MCGStatus mcg_thread_with_options(const MCGShape *target, const char *wallKey, const char *startKey, MCGThreadOptions options,
                                  const char *seed, MCGShouldCancel shouldCancel, const void *context, MCGShape **out) {
    if (!out || !seed || !*seed) { return status(MCG_INVALID_INPUT, "A shape output and feature seed are required."); }
    *out = nullptr;
    if (!options.advanced) {
        return mcg_thread(target, wallKey, startKey, options.nominalDiameter, options.pitch, options.length, seed, out);
    }
    if (const auto check = validateAdvancedThreadOptions(options); check.code != MCG_OK) { return check; }
    return guarded([&] {
        const auto progress = makeProgress(shouldCancel, context);
        if (isCancelled(progress)) { return cancelledModeledThread(); }
        ThreadWall wall;
        size_t start = 0;
        if (const auto check = resolveThreadSupport(target, wallKey, startKey, wall, start); check.code != MCG_OK) { return check; }
        if (const auto check = checkAdvancedMetricThreadFit(wall, options); check.code != MCG_OK) { return check; }
        const auto result = guarded([&] { return buildAdvancedMetricThread(*target, wall, start, options, seed, progress, out); });
        return result.code != MCG_OK && isCancelled(progress) ? cancelledModeledThread() : result;
    });
}

MCGStatus mcg_thread_entry_radius(const MCGShape *threaded, MCGPoint startCenter, MCGPoint inward, int32_t isInternal,
                                  double stockDiameter, MCGThreadOptions options, double *radius) {
    if (!radius) { return status(MCG_INVALID_INPUT, "A thread entry radius output is required."); }
    *radius = 0;
    gp_Pnt origin;
    gp_Dir axis;
    if (!threaded || !parseOriginNormal(startCenter, inward, origin, axis) || !dimension(stockDiameter)
        || (isInternal != 0 && isInternal != 1)) {
        return status(MCG_INVALID_INPUT, "A valid thread and entry placement are required.");
    }
    if (!options.advanced) { *radius = stockDiameter / 2; return status(); }
    if (const auto check = validateAdvancedThreadOptions(options); check.code != MCG_OK) { return check; }
    return guarded([&] {
        const auto band = metricThreadBand(isInternal != 0, stockDiameter / 2, options);
        if (!(band.entryRadius > tolerance)) { return status(); }
        const gp_Circ nominal(gp_Ax2(origin, axis), band.entryRadius);
        const auto edges = mapShapes(threaded->solid, TopAbs_EDGE);
        if (const auto ordinal = metricThreadMouthOrdinal(edges, nominal)) {
            *radius = BRepAdaptor_Curve(TopoDS::Edge(edges(ordinal))).Circle().Radius();
        }
        return status();
    });
}

namespace {
// A radial X and Y = tangent cross X give an affine image of the cylindrical
// spine for each section pole. This transports straight and rational sections
// in the same longitudinal basis without approximating a rotating pipe frame.
struct CylindricalCoil {
    double radius, rise, hand, phase, speed;

    gp_Ax2 frame(double t) const {
        const double a = phase + hand * t, x = std::cos(a), y = std::sin(a);
        const gp_Dir tangent(-hand * radius * y, hand * radius * x, rise);
        return gp_Ax2(gp_Pnt(radius * x, radius * y, rise * t), tangent, gp_Dir(x, y, 0));
    }

    bool fit(double angle, occ::handle<Geom_BSplineCurve> &spine, double &start, double &end) const {
        const auto cylinder = new Geom_CylindricalSurface(gp_Ax3(gp_Pnt(), gp_Dir(0, 0, 1), frame(0).XDirection()), radius);
        const auto helix = new Geom2d_Line(gp_Pnt2d(0, 0), gp_Dir2d(hand, rise));
        auto path = BRepBuilderAPI_MakeEdge(helix, cylinder, 0, std::hypot(1.0, rise) * angle);
        if (!path.IsDone() || !BRepLib::BuildCurve3d(path.Edge(), 1e-9, GeomAbs_C2, 14, 512)) { return false; }
        spine = occ::down_cast<Geom_BSplineCurve>(BRep_Tool::Curve(path.Edge(), start, end));
        return !spine.IsNull() && !spine->IsPeriodic() && !spine->IsRational();
    }

    gp_Pnt transport(const gp_Pnt &p, double x, double y) const {
        const double along = 1 + x / radius, across = y * rise / (speed * radius);
        return gp_Pnt(along * p.X() - across * p.Y(), along * p.Y() + across * p.X(), p.Z() - hand * radius * y / speed);
    }
};

// Radius and local axial advance vary linearly in unsigned turn angle t.
// X is horizontal and perpendicular to the XY projection of the tangent.
// Y is T cross X, so the frame stays normal for either hand.
class VariableCoilFrame final : public AdvApprox_EvaluatorFunction {
public:
    VariableCoilFrame(double initial, double slope, double rise, double riseSlope, double hand, double phase,
                      MCGShouldCancel shouldCancel, const void *context)
        : initial(initial), slope(slope), rise(rise), riseSlope(riseSlope), hand(hand), phase(phase),
          shouldCancel(shouldCancel), context(context) {}

    gp_Ax2 frame(double t) const {
        const auto basis = evaluate(t, false);
        return gp_Ax2(gp_Pnt(basis[0].XYZ()), gp_Dir(basis[1].Crossed(basis[2])), gp_Dir(basis[1]));
    }

    // Fit the center and both unit axes in the same longitudinal basis.
    // Each pole of the rational circle then uses a linear combination of
    // these three curves. The bore shares all knots and the angular seam.
    bool fit(double angle, occ::handle<Geom_BSplineCurve> &center,
             occ::handle<Geom_BSplineCurve> &x, occ::handle<Geom_BSplineCurve> &y) {
        const occ::handle<NCollection_HArray1<double>> tolerances = new NCollection_HArray1<double>(1, 3, 1e-10);
        tolerances->SetValue(1, 1e-9);
        AdvApprox_ApproxAFunction approximation(0, 0, 3, {}, {}, tolerances, 0, angle, GeomAbs_C1, 14, 512, *this);
        if (!approximation.IsDone()) { return false; }
        NCollection_Array1<gp_Pnt> poles(1, approximation.NbPoles());
        int index = 0;
        for (auto curve : {&center, &x, &y}) {
            ++index;
            if (!(approximation.MaxError(3, index) <= tolerances->Value(index))) { return false; }
            approximation.Poles(index, poles);
            *curve = new Geom_BSplineCurve(poles, approximation.Knots()->Array1(),
                                           approximation.Multiplicities()->Array1(), approximation.Degree());
        }
        return true;
    }

    void Evaluate(int *dimension, double[2], double *t, int *derivative, double *result, int *error) override {
        *error = 1;
        if (*dimension != 9 || (*derivative != 0 && *derivative != 1)) { return; }
        // Each candidate span requests its endpoint derivatives first.
        if (*derivative == 1 && shouldCancel && shouldCancel(context)) { interrupted = true; return; }
        const auto vectors = evaluate(*t, *derivative == 1);
        for (int i = 0; i < 3; ++i) { vectors[i].Coord(result[3 * i], result[3 * i + 1], result[3 * i + 2]); }
        *error = 0;
    }

    bool interrupted = false;

private:
    double initial, slope, rise, riseSlope, hand, phase;
    MCGShouldCancel shouldCancel;
    const void *context;

    std::array<gp_Vec, 3> evaluate(double t, bool derivative) const {
        const double r = initial + slope * t, a = phase + hand * t;
        const gp_Vec radial(std::cos(a), std::sin(a), 0), azimuth(-radial.Y(), radial.X(), 0);
        const gp_Vec velocity = radial * slope + azimuth * (hand * r) + gp_Vec(0, 0, rise + riseSlope * t);
        const gp_Vec transverse = radial * r - azimuth * (hand * slope);
        const auto tangent = velocity.Normalized(), x = transverse.Normalized();
        if (!derivative) {
            return {radial * r + gp_Vec(0, 0, (rise + 0.5 * riseSlope * t) * t), x, tangent.Crossed(x)};
        }
        const auto unitDerivative = [](const gp_Vec &unit, double length, const gp_Vec &change) {
            return (change - unit * unit.Dot(change)) / length;
        };
        const auto acceleration = azimuth * (2 * hand * slope) - radial * r + gp_Vec(0, 0, riseSlope);
        const auto dt = unitDerivative(tangent, velocity.Magnitude(), acceleration);
        const auto dx = unitDerivative(x, transverse.Magnitude(), radial * (2 * slope) + azimuth * (hand * r));
        return {velocity, dx, dt.Crossed(x) + tangent.Crossed(dx)};
    }
};

// Integrate sqrt(p(t)^2 + q^2) for a linear p. Retain the original change
// rather than subtracting the nearly equal projected endpoints.
double coilLengthIntegral(double first, double last, double delta, double angle, double q) {
    const double sum = std::hypot(first, q) + std::hypot(last, q);
    const double projection = first + last;
    return angle * (0.25 * (sum + projection * projection / sum) + q * q * std::atanh(delta / sum) / delta);
}

// Speed is the norm of (radius, radial slope, axial advance). Project
// onto its direction of change and integrate with constant offset q.
double progressiveCoilLength(double first, double last, double slope, double rise, double change, double angle) {
    const double distance = std::hypot(last - first, change);
    const double u = (last - first) / distance, w = change / distance;
    const double p0 = first * u + rise * w, p1 = last * u + (rise + change) * w;
    const double q = std::hypot(slope, first * w - rise * u);
    return coilLengthIntegral(p0, p1, distance, angle, q);
}

MCGStatus finishHelicalCoil(const std::vector<AnalyticBoundaryFace> &faces, double volume, const char *seed,
                            MCGShouldCancel shouldCancel, const void *context, MCGShape **out,
                            const std::optional<MCGShape::CoilGrid> &grid = std::nullopt) {
    MCGShape *built = nullptr;
    const auto check = finishAnalyticBody(faces, volume, "helical-coil", seed, &built, tolerance, 1e-6,
                                          false, std::nullopt, false, true);
    std::unique_ptr<MCGShape> result(built);
    if (shouldCancel && shouldCancel(context)) { return status(MCG_CANCELLED, "Helical coil generation was canceled."); }
    if (check.code == MCG_OK) {
        if (grid) {
            auto mapped = *grid;
            for (size_t i = 0; i < faces.size(); ++i) { mapped.faces[i] = result->tags[i].ordinal; }
            result->coilGrid = mapped;
        }
        *out = result.release();
    }
    return check;
}
}

MCGStatus mcg_make_helical_coil_cancellable(double meanDiameter, double wireDiameter, double pitch, double turns,
                                           int32_t leftHand, double phase, double wallThickness, const char *seed,
                                           MCGShouldCancel shouldCancel, const void *context, MCGShape **out) {
    return mcg_make_conical_coil_cancellable(meanDiameter, meanDiameter, wireDiameter, pitch, turns, leftHand,
                                            phase, wallThickness, seed, shouldCancel, context, out);
}

MCGStatus mcg_make_strip_coil_cancellable(double meanDiameter, double stripWidth, double stripThickness,
                                         double pitch, double turns, int32_t leftHand, double phase, const char *seed,
                                         MCGShouldCancel shouldCancel, const void *context, MCGShape **out) {
    if (const auto r = initOut(out, "A shape output is required."); r.code != MCG_OK) { return r; }
    if (!seed || !*seed) { return status(MCG_INVALID_INPUT, "A helical coil feature seed is required."); }
    const double radius = meanDiameter / 2;
    if (!(meanDiameter >= 2 && meanDiameter <= 500
          && stripWidth >= 0.2 && stripWidth <= 50 && stripWidth <= radius
          && stripThickness >= 0.2 && stripThickness <= 50 && stripThickness <= radius
          && pitch >= 0.25 && pitch <= 500 && turns >= 0.25 && turns <= 40 && pitch * turns <= 10000
          && std::abs(phase) <= kTwoPi && (leftHand == 0 || leftHand == 1))) {
        return status(MCG_INVALID_INPUT, "The strip coil dimensions, hand or phase are invalid.", MCG_INPUT_AMOUNT);
    }
    // A section corner projects ahead of the centerline in azimuth. The
    // innermost pair of corners consumes the most advance between turns.
    const double circumference = kPi * meanDiameter, length = std::hypot(circumference, pitch);
    const double sinAlpha = pitch / length, cosAlpha = circumference / length;
    const double offset = std::atan2(stripThickness * sinAlpha, meanDiameter - stripWidth);
    if (pitch * (1 - offset / kPi) < stripThickness * cosAlpha + 0.001) {
        return status(MCG_INVALID_INPUT, "Increase the pitch or reduce strip thickness to separate adjacent turns.", MCG_INPUT_AMOUNT);
    }
    const auto cancelled = [&] { return shouldCancel && shouldCancel(context); };
    const auto stopped = status(MCG_CANCELLED, "Helical coil generation was canceled.");
    return guarded([&] {
        if (cancelled()) { return stopped; }
        const double angle = turns * kTwoPi, rise = pitch / kTwoPi;
        const CylindricalCoil coil{radius, rise, leftHand ? -1.0 : 1.0, phase, std::hypot(radius, rise)};
        occ::handle<Geom_BSplineCurve> spine;
        double start, end;
        if (!coil.fit(angle, spine, start, end)) {
            return status(MCG_INVALID_SHAPE, "OCCT could not construct the helical centerline.");
        }
        const double x = stripWidth / 2, y = stripThickness / 2;
        const auto cap = [&](double t) {
            return BRepBuilderAPI_MakeFace(gp_Pln(gp_Ax3(coil.frame(t))), -x, x, -y, y).Face();
        };
        auto near = cap(0);
        near.Reverse();
        std::vector<AnalyticBoundaryFace> faces{
            {near, subshapeKey("helical-coil", "start-cap", seed), 0},
            {cap(angle), subshapeKey("helical-coil", "end-cap", seed), 1}
        };
        // Each side is linear across the strip and follows the same fitted
        // spine along its length. Walk counterclockwise around the section.
        const std::array<gp_Pnt2d, 4> corners{{{-x, -y}, {x, -y}, {x, y}, {-x, y}}};
        const std::array<const char *, 4> roles{
            leftHand ? "strip-bottom" : "strip-top", "strip-outer",
            leftHand ? "strip-top" : "strip-bottom", "strip-inner"
        };
        NCollection_Array1<double> knots(1, 2);
        knots(1) = 0; knots(2) = 1;
        NCollection_Array1<int> multiplicities(1, 2);
        multiplicities(1) = multiplicities(2) = 2;
        NCollection_Array2<gp_Pnt> poles(1, 2, 1, spine->NbPoles());
        for (size_t i = 0; i < corners.size(); ++i) {
            if (cancelled()) { return stopped; }
            for (int u = 1; u <= 2; ++u) {
                const auto &corner = corners[(i + u - 1) % corners.size()];
                for (int v = 1; v <= spine->NbPoles(); ++v) {
                    poles(u, v) = coil.transport(spine->Pole(v), corner.X(), corner.Y());
                }
            }
            const occ::handle<Geom_Surface> surface = new Geom_BSplineSurface(
                poles, knots, spine->Knots(), multiplicities, spine->Multiplicities(), 1, spine->Degree());
            BRepBuilderAPI_MakeFace wall(surface, 0, 1, start, end, Precision::Confusion());
            if (!wall.IsDone()) { return status(MCG_INVALID_SHAPE, "OCCT could not construct the helical strip walls."); }
            faces.push_back({wall.Face(), subshapeKey("helical-coil", roles[i], seed)});
        }
        return finishHelicalCoil(faces, stripWidth * stripThickness * length * turns, seed, shouldCancel, context, out);
    });
}

MCGStatus mcg_make_conical_coil_cancellable(double meanDiameter, double endMeanDiameter, double wireDiameter,
                                           double pitch, double turns, int32_t leftHand, double phase,
                                           double wallThickness, const char *seed, MCGShouldCancel shouldCancel,
                                           const void *context, MCGShape **out) {
    return mcg_make_progressive_coil_cancellable(meanDiameter, endMeanDiameter, wireDiameter, pitch, pitch, turns,
                                                leftHand, phase, wallThickness, seed, shouldCancel, context, out);
}

MCGStatus mcg_make_progressive_coil_cancellable(double meanDiameter, double endMeanDiameter, double wireDiameter,
                                               double pitch, double endPitch, double turns, int32_t leftHand,
                                               double phase, double wallThickness, const char *seed,
                                               MCGShouldCancel shouldCancel, const void *context, MCGShape **out) {
    if (const auto r = initOut(out, "A shape output is required."); r.code != MCG_OK) { return r; }
    if (!seed || !*seed) { return status(MCG_INVALID_INPUT, "A helical coil feature seed is required."); }
    const double minimumDiameter = std::min(meanDiameter, endMeanDiameter);
    if (!(meanDiameter >= 2 && meanDiameter <= 500 && endMeanDiameter >= 2 && endMeanDiameter <= 500
          && wireDiameter >= 0.2 && wireDiameter <= 50 && wireDiameter <= minimumDiameter / 2
          && pitch >= 0.25 && pitch <= 500 && endPitch >= 0.25 && endPitch <= 500 && turns >= 0.25 && turns <= 40
          && (pitch + endPitch) / 2 * turns <= 10000 && std::abs(phase) <= kTwoPi && (leftHand == 0 || leftHand == 1))) {
        return status(MCG_INVALID_INPUT, "The helical coil dimensions, hand or phase are invalid.", MCG_INPUT_AMOUNT);
    }
    const double radius = meanDiameter / 2, wire = wireDiameter / 2, rise = pitch / kTwoPi;
    if (wallThickness != 0 && !(wallThickness >= 0.01 && wallThickness <= wire - 0.01)) {
        return status(MCG_INVALID_INPUT, "Use at least 0.01 mm of wall and leave a bore diameter of at least 0.02 mm.", MCG_INPUT_AMOUNT);
    }
    const double bore = wallThickness == 0 ? 0 : wire - wallThickness;
    const double angle = turns * kTwoPi, hand = leftHand ? -1 : 1, speed = std::hypot(radius, rise);
    const double endRadius = endMeanDiameter / 2, slope = (endRadius - radius) / angle;
    const double riseChange = (endPitch - pitch) / kTwoPi, riseSlope = riseChange / angle;
    if (std::abs(riseSlope) > minimumDiameter / 2) {
        return status(MCG_INVALID_INPUT, "Reduce the pitch change or add turns to keep the winding curvature within range.",
                      MCG_INPUT_AMOUNT);
    }
    const double effectivePitch = std::hypot(std::min(pitch, endPitch), (endRadius - radius) / turns);
    const double advance = effectivePitch / kTwoPi;
    const bool variable = meanDiameter != endMeanDiameter || pitch != endPitch;
    if (turns > 0.75 && effectivePitch < 2 * wireDiameter) {
        // The axial and radial advances are orthogonal. Using minimum
        // pitch and radius bounds the actual separation from below.
        const double minimumRadius = minimumDiameter / 2;
        // The minimum separation can occur just before a full turn. Locate
        // the stationary point of squared distance, clipped to the actual arc.
        double low = 1.5 * kPi, high = std::min(angle, kTwoPi);
        for (int i = 0; i < 48; ++i) {
            const double t = (low + high) / 2;
            if (minimumRadius * minimumRadius * std::sin(t) + advance * advance * t < 0) { low = t; } else { high = t; }
        }
        if (std::hypot(minimumDiameter * std::sin(high / 2), advance * high) < wireDiameter + 0.001) {
            return status(MCG_INVALID_INPUT, "Increase the pitch or reduce the wire diameter to separate adjacent turns.", MCG_INPUT_AMOUNT);
        }
    }
    const auto cancelled = [&] { return shouldCancel && shouldCancel(context); };
    const auto stopped = status(MCG_CANCELLED, "Helical coil generation was canceled.");
    return guarded([&] {
        if (cancelled()) { return stopped; }
        VariableCoilFrame winding(radius, slope, rise, riseSlope, hand, phase, shouldCancel, context);
        const CylindricalCoil cylinder{radius, rise, hand, phase, speed};
        const auto frame = [&](double t) { return variable ? winding.frame(t) : cylinder.frame(t); };
        const auto first = frame(0), last = frame(angle);
        const auto invalid = status(MCG_INVALID_SHAPE, "OCCT could not construct the helical centerline.");
        double start = 0, end = angle;
        occ::handle<Geom_BSplineCurve> spine, xAxis, yAxis;
        if (variable) {
            if (!winding.fit(angle, spine, xAxis, yAxis)) { return winding.interrupted ? stopped : invalid; }
        } else if (!cylinder.fit(angle, spine, start, end)) { return invalid; }
        const int checks = static_cast<int>(std::ceil(turns * 16));
        for (int i = 0; i <= checks; ++i) {
            if (cancelled()) { return stopped; }
            const double t = double(i) / checks, parameter = start + (end - start) * t;
            const auto expected = frame(angle * t);
            if (spine->Value(parameter).Distance(expected.Location()) > Precision::Confusion()) { return invalid; }
            if (variable && (wire * xAxis->Value(parameter).Distance(gp_Pnt(expected.XDirection().XYZ())) > Precision::Confusion()
                            || wire * yAxis->Value(parameter).Distance(gp_Pnt(expected.YDirection().XYZ())) > Precision::Confusion())) {
                return invalid;
            }
        }

        const occ::handle<Geom_Circle> section = new Geom_Circle(gp_Circ(gp_Ax2(gp_Pnt(), gp_Dir(0, 0, 1),
                                                                                 gp_Dir(1, 0, 0)), wire));
        const auto rim = GeomConvert::CurveToBSplineCurve(section, Convert_QuasiAngular);
        auto near = roundSectionCap(first, wire, bore);
        near.Reverse();
        std::vector<AnalyticBoundaryFace> faces{
            {near, subshapeKey("helical-coil", "start-cap", seed), 0},
            {roundSectionCap(last, wire, bore), subshapeKey("helical-coil", "end-cap", seed), 1}
        };
        // Scale the section poles about the same centerline for the open bore.
        // Both walls meet the planar annuli in a single continuous shell.
        NCollection_Array2<gp_Pnt> poles(1, rim->NbPoles(), 1, spine->NbPoles());
        NCollection_Array2<double> weights(1, rim->NbPoles(), 1, spine->NbPoles());
        for (const double sectionRadius : {wire, bore}) {
            if (sectionRadius == 0) { continue; }
            const double scale = sectionRadius / wire;
            for (int u = 1; u <= rim->NbPoles(); ++u) {
                if (cancelled()) { return stopped; }
                const auto &point = rim->Pole(u);
                const double x = scale * point.X(), y = scale * point.Y();
                for (int v = 1; v <= spine->NbPoles(); ++v) {
                    const auto &p = spine->Pole(v);
                    if (variable) {
                        poles(u, v) = gp_Pnt(p.XYZ() + xAxis->Pole(v).XYZ() * x + yAxis->Pole(v).XYZ() * y);
                    } else {
                        poles(u, v) = cylinder.transport(p, x, y);
                    }
                    weights(u, v) = rim->Weight(u);
                }
            }
            const occ::handle<Geom_Surface> surface = new Geom_BSplineSurface(
                poles, weights, rim->Knots(), spine->Knots(), rim->Multiplicities(), spine->Multiplicities(),
                rim->Degree(), spine->Degree(), rim->IsPeriodic(), false);
            auto wall = circularRimWall(surface, new Geom_Circle(gp_Circ(first, sectionRadius)),
                                        new Geom_Circle(gp_Circ(last, sectionRadius)));
            if (cancelled()) { return stopped; }
            if (wall.IsNull()) { return status(MCG_INVALID_SHAPE, "OCCT could not close the helical wire rims."); }
            if (sectionRadius == bore) { wall.Reverse(); }
            faces.push_back({wall, subshapeKey("helical-coil", sectionRadius == bore ? "bore" : "wire", seed)});
        }
        const double area = kPi * (wire + bore) * (bore > 0 ? wallThickness : wire);
        double volume = area * speed * angle;
        if (pitch != endPitch) {
            volume = area * progressiveCoilLength(radius, endRadius, slope, rise, riseChange, angle);
        } else if (radius != endRadius) {
            volume = area * coilLengthIntegral(radius, endRadius, endRadius - radius, angle, advance);
        }
        const auto bend = std::hypot(std::max(radius, endRadius), 2 * slope, riseSlope);
        return finishHelicalCoil(faces, volume, seed, shouldCancel, context, out, MCGShape::CoilGrid{angle, wire, bend + wire, {}});
    });
}

MCGStatus mcg_make_lead_screw_cancellable(double diameter, double pitch, double length, int32_t starts, int32_t leftHand,
                                         int32_t acme, const char *seed, MCGShouldCancel shouldCancel,
                                         const void *context, MCGShape **out) {
    if (const auto r = initOut(out); r.code != MCG_OK) { return r; }
    if (!seed || !*seed) { return status(MCG_INVALID_INPUT, "A lead screw feature seed is required."); }
    LeadShapeDimensions dimensions{};
    if (auto result = leadDimensions(diameter, pitch, length, 0, 0.05 * pitch, starts, leftHand, acme, false, dimensions);
        result.code != MCG_OK) { return result; }
    return guarded([&] { return makeLeadPart(dimensions, nullptr, seed, shouldCancel, context, out); });
}

MCGStatus mcg_make_matching_nut_cancellable(const MCGShape *screw, double diameter, double pitch, double screwLength,
                                           double nutLength, double radialClearance, int32_t starts, int32_t leftHand,
                                           int32_t acme, const char *seed, MCGShouldCancel shouldCancel,
                                           const void *context, MCGShape **out) {
    if (const auto r = initOut(out); r.code != MCG_OK) { return r; }
    if (!screw) { return status(MCG_MISSING_INPUT, "Choose a lead screw to match.", MCG_INPUT_TARGET); }
    if (!seed || !*seed) { return status(MCG_INVALID_INPUT, "A matching nut feature seed is required."); }
    LeadShapeDimensions dimensions{};
    if (auto result = leadDimensions(diameter, pitch, screwLength, nutLength, radialClearance, starts, leftHand, acme, true,
                                     dimensions); result.code != MCG_OK) { return result; }
    return guarded([&] { return makeLeadPart(dimensions, screw, seed, shouldCancel, context, out); });
}

MCGStatus mcg_make_socket_head_fastener(double diameter, double length, double headDiameter, double headHeight,
                                        double acrossFlats, double socketDepth, const char *seed, MCGShape **out) {
    if (const auto r = initOut(out, "A fastener shape output is required."); r.code != MCG_OK) { return r; }
    const double radius = diameter / 2, head = headDiameter / 2, corner = acrossFlats / std::sqrt(3.0);
    if (!seed || !*seed || !dimension(diameter) || !dimension(headDiameter) || !dimension(headHeight)
        || !dimension(acrossFlats) || !dimension(socketDepth) || !(length >= 0.1 && length <= 1000)
        || !(head > radius && head > corner && headHeight > socketDepth)) {
        return status(MCG_INVALID_INPUT, "The socket-head fastener dimensions are invalid.", MCG_INPUT_AMOUNT);
    }
    return guarded([&] {
        const auto segment = [](gp_Pnt2d a, gp_Pnt2d b, std::string key) {
            return ProfileCurve{GC_MakeSegment2d(a, b).Value(), a, b, std::move(key), std::nullopt};
        };
        const gp_Pln profilePlane(gp_Ax3(gp_Pnt(), gp_Dir(0, -1, 0), gp_Dir(1, 0, 0)));
        const gp_Ax1 axis(gp_Pnt(), gp_Dir(0, 0, 1));
        const std::array outline{gp_Pnt2d(0, -length), gp_Pnt2d(radius, -length), gp_Pnt2d(radius, 0),
                                 gp_Pnt2d(head, 0), gp_Pnt2d(head, headHeight), gp_Pnt2d(0, headHeight)};
        constexpr std::array roles{"tip", "shaft", "under-head", "head-wall", "head-top", "axis"};
        std::vector<ProfileCurve> profile;
        for (size_t i = 0; i < outline.size(); ++i) {
            profile.push_back(segment(outline[i], outline[(i + 1) % outline.size()], subshapeKey("fastener", roles[i], seed)));
        }
        const auto blank = sweepBody(connect(profile, profilePlane), 0, profilePlane, [&](const TopoDS_Face &face) {
            return BRepPrimAPI_MakeRevol(face, axis, kTwoPi, true);
        }, false, true);

        const gp_Pln socketPlane(gp_Pnt(0, 0, headHeight - socketDepth), gp_Dir(0, 0, 1));
        std::array<gp_Pnt2d, 6> vertices;
        for (size_t i = 0; i < vertices.size(); ++i) {
            const auto angle = static_cast<double>(i) * kTwoPi / vertices.size();
            vertices[i].SetCoord(corner * std::cos(angle), corner * std::sin(angle));
        }
        std::vector<ProfileCurve> socket;
        for (size_t i = 0; i < vertices.size(); ++i) {
            socket.push_back(segment(vertices[i], vertices[(i + 1) % vertices.size()],
                                     subshapeKey("fastener", "socket-side", {seed, std::to_string(i)})));
        }
        const auto tool = sweepBody(connect(socket, socketPlane), 0, socketPlane, [&](const TopoDS_Face &face) {
            // The cutter starts at the exact recess floor and clears the top.
            return BRepPrimAPI_MakePrism(face, gp_Vec(0, 0, socketDepth + 0.1), true);
        }, true);
        const auto *cutter = tool.get();
        MCGShape *raw = nullptr;
        MCGProperties measured{};
        const auto cut = booleanResult<BRepAlgoAPI_Cut, BooleanPolicy::targetedSweep>(blank.get(), &cutter, 1, &raw,
                                                                                    nullptr, nullptr, &measured);
        std::unique_ptr<MCGShape> finished(raw);
        if (cut.code != MCG_OK) { return cut; }
        const auto socketArea = std::sqrt(3.0) * acrossFlats * acrossFlats / 2;
        const auto expected = kPi * (radius * radius * length + head * head * headHeight) - socketArea * socketDepth;
        if (std::abs(measured.volume - expected) > std::max(1e-7, expected * 1e-8)
            || std::abs(measured.minimum.z + length) > tolerance || std::abs(measured.maximum.z - headHeight) > tolerance) {
            return status(MCG_INVALID_SHAPE, "OCCT could not preserve the nominal fastener dimensions and socket volume.");
        }
        *out = finished.release();
        return status();
    });
}

MCGStatus mcg_apply_sweep(const MCGShape *target, const MCGShape *tool, MCGSweepMode mode, MCGShape **out) {
    if (mode == MCG_SWEEP_JOIN) { return booleanResult<BRepAlgoAPI_Fuse, BooleanPolicy::targetedSweep>(target, &tool, 1, out); }
    if (mode == MCG_SWEEP_CUT) { return booleanResult<BRepAlgoAPI_Cut, BooleanPolicy::targetedSweep>(target, &tool, 1, out); }
    if (out) { *out = nullptr; }
    return status(MCG_INVALID_INPUT, "Choose Join or Cut for a sweep with a target.");
}
MCGStatus mcg_intersect_many(const MCGShape *target, const MCGShape *const *tools, size_t count, MCGShape **out) {
    return count <= 1 ? booleanResult<BRepAlgoAPI_Common>(target, tools, count, out)
                      : booleanResult<BOPAlgo_CellsBuilder>(target, tools, count, out);
}

namespace {
std::optional<MCGStatus> analyticOpenShell(const MCGShape &stock, const NCollection_List<TopoDS_Shape> &openings,
                                      double distance, const char *seed, MCGShape **out);

struct ShellSide { gp_Pnt2d first, last; std::string source; };
struct ShellRound { gp_Pnt2d first, last, middle, center; double radius, span; bool closed; std::string source; };
struct ShellBoundary { std::vector<ShellSide> lines; std::vector<ShellRound> rounds; Strings walls; bool prismatic = true; };

struct RadialShellOutline {
    gp_Pnt2d first, last;
    double radius, length;
    std::array<std::string, 2> sides, rounds;
    double area(double inset = 0) const { const double r = radius - inset; return kPi * r * r + 2 * r * length; }
};

struct ShellOutline {
    struct Corner { gp_Pnt2d center, horizontalTangent, verticalTangent; double radius; gp_Vec2d outward; };
    double left, right, bottom, top;
    std::array<std::string, 4> sides;
    std::array<double, 4> radii{}; // Counterclockwise from lower-left; zero radii for a rectangle.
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
            if (radius > 0) { area -= (1 - kPi / 4) * std::pow(radius - inset, 2); }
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
        middleArea -= (1 - kPi / 4) * radius * radius;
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
    return kPi * depth * (firstRadius * firstRadius + firstRadius * lastRadius + lastRadius * lastRadius) / 3;
}

struct ConicalShellOutline {
    gp_Pnt2d center;
    double openingRadius, oppositeRadius;
    std::string wall;

    double area() const { return kPi * openingRadius * openingRadius; }
    double slope(double depth) const { return (oppositeRadius - openingRadius) / depth; }
};

struct ShellTopology {
    ShapeMap faces;
    EdgeFaces incident;
    explicit ShellTopology(const TopoDS_Shape &solid) : faces(mapShapes(solid, TopAbs_FACE)), incident(edgeFaceMap(solid)) {}
    TopoDS_Face otherFace(const TopoDS_Shape &edge, const TopoDS_Shape &face) const {
        const auto *pair = incident.Seek(edge);
        if (!pair || pair->Size() != 2) { return {}; }
        const auto &other = pair->First().IsSame(face) ? pair->Last() : pair->First();
        return !other.IsSame(face) && other.ShapeType() == TopAbs_FACE ? TopoDS::Face(other) : TopoDS_Face{};
    }
};

std::optional<ShellBoundary> shellBoundary(const MCGShape &target, const ShellTopology &topology,
                                           const TopoDS_Face &cap, const gp_Ax3 &basis) {
    if (shapeCount(cap, TopAbs_WIRE) != 1) { return std::nullopt; }
    const auto edges = mapShapes(BRepTools::OuterWire(cap), TopAbs_EDGE);
    if (edges.Extent() != 1 && (edges.Extent() < 3 || edges.Extent() > 16)) { return std::nullopt; }
    const auto local = [&](const gp_Pnt &point) {
        const gp_Vec relative(basis.Location(), point);
        return gp_Pnt2d(relative.Dot(gp_Vec(basis.XDirection())), relative.Dot(gp_Vec(basis.YDirection())));
    };
    ShellBoundary boundary;
    for (int index = 1; index <= edges.Extent(); ++index) {
        const auto edge = TopoDS::Edge(edges(index));
        const auto side = isGeometricEdge(edge) ? topology.otherFace(edge, cap) : TopoDS_Face{};
        if (side.IsNull()) { return std::nullopt; }
        const auto *key = mcg_subshape_key(&target, MCG_FACE, static_cast<uint32_t>(topology.faces.FindIndex(side)));
        if (!key) { return std::nullopt; }
        boundary.walls.insert(key);
        const BRepAdaptor_Surface wall(side);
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
            const bool closed = std::abs(last - first - kTwoPi) <= 1e-8 && BRep_Tool::IsClosed(edge);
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
    return endsMatch(a, b, p, q, Precision::Confusion());
}

std::optional<RadialShellOutline> radialShellOutline(const ShellBoundary &boundary) {
    const auto &rounds = boundary.rounds;
    if (boundary.lines.empty() && rounds.size() == 1 && rounds.front().closed) {
        const auto &c = rounds.front();
        return RadialShellOutline{c.center, c.center, c.radius, 0, {}, {c.source, {}}};
    }
    if (boundary.lines.size() != 2 || rounds.size() != 2) { return std::nullopt; }
    const auto &first = rounds[0], &last = rounds[1];
    const double match = Precision::Confusion();
    const gp_Vec2d axis(first.center, last.center);
    const double length = axis.Magnitude(), radius = first.radius;
    if (length <= match || std::abs(radius - last.radius) > match) { return std::nullopt; }
    const gp_Vec2d longitudinal = axis / length, normal(-longitudinal.Y(), longitudinal.X());
    const auto lowerFirst = first.center.Translated(-normal * radius), lowerLast = last.center.Translated(-normal * radius);
    const auto upperFirst = first.center.Translated(normal * radius), upperLast = last.center.Translated(normal * radius);
    // Tangent endpoints alone cannot tell a convex end cap from an inward arc.
    if (std::abs(first.span - kPi) > 1e-8 || std::abs(last.span - kPi) > 1e-8
        || first.middle.Distance(first.center.Translated(-longitudinal * radius)) > match
        || last.middle.Distance(last.center.Translated(longitudinal * radius)) > match
        || !shellEndsMatch(first.first, first.last, lowerFirst, upperFirst)
        || !shellEndsMatch(last.first, last.last, lowerLast, upperLast)) { return std::nullopt; }
    const auto &sides = boundary.lines;
    const auto isLower = [&](const ShellSide &s) { return shellEndsMatch(s.first, s.last, lowerFirst, lowerLast); };
    const size_t lower = isLower(sides[0]) ? 0 : 1, upper = 1 - lower;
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
    if (horizontal.size() != 2 || vertical.size() != 2 || (rounds.size() != 0 && rounds.size() != 4)) { return std::nullopt; }
    if (horizontal[0].first.Y() > horizontal[1].first.Y()) { std::swap(horizontal[0], horizontal[1]); }
    if (vertical[0].first.X() > vertical[1].first.X()) { std::swap(vertical[0], vertical[1]); }
    const std::array<ShellSide, 4> sides{horizontal[0], vertical[1], horizontal[1], vertical[0]};
    ShellOutline outline{vertical[0].first.X(), vertical[1].first.X(), horizontal[0].first.Y(), horizontal[1].first.Y(),
                         {sides[0].source, sides[1].source, sides[2].source, sides[3].source}};
    for (const auto &round : rounds) {
        // An inward offset of a convex quarter circle stays concentric.
        // Reject arcs that only have the right endpoints but bulge elsewhere.
        if (std::abs(round.span - kPi / 2) > 1e-8) { return std::nullopt; }
        size_t matched = 4;
        for (size_t i = 0; i < 4; ++i) {
            auto candidate = outline; candidate.radii[i] = round.radius;
            const auto corner = candidate.corner(i);
            if (corner.center.Distance(round.center) <= match
                && corner.center.Translated(corner.outward * (round.radius / std::sqrt(2.0))).Distance(round.middle) <= match
                && shellEndsMatch(round.first, round.last, corner.horizontalTangent, corner.verticalTangent)) {
                if (matched != 4 || outline.radii[i] != 0) { return std::nullopt; }
                matched = i;
            }
        }
        if (matched == 4) { return std::nullopt; }
        outline.radii[matched] = round.radius; outline.rounds[matched] = round.source;
    }
    for (size_t i = 0; i < 4; ++i) {
        const auto expected = outline.side(i);
        const gp_Vec2d delta(expected[0], expected[1]);
        const std::array<double, 4> lengths{delta.X(), delta.Y(), -delta.X(), -delta.Y()};
        if (lengths[i] <= match || !shellEndsMatch(sides[i].first, sides[i].last, expected[0], expected[1])) { return std::nullopt; }
    }
    return outline;
}

std::string shellWallKey(const std::string &feature, const std::string &source) {
    return subshapeKey("history", "shell-wall", {feature, source});
}

ProfileCurve shellWallCurve(const MCGCurve &curve, const std::string &source, const std::string &feature) {
    auto edge = profileCurve(curve);
    edge.key = shellWallKey(feature, source);
    return edge;
}

MCGCurve lineCurve(const gp_Pnt2d &a, const gp_Pnt2d &b) {
    MCGCurve c{}; c.kind = MCG_LINE; c.start = {a.X(), a.Y()}; c.end = {b.X(), b.Y()}; return c;
}
MCGCurve roundCurve(MCGCurveKind kind, const gp_Pnt2d &center, double radius, double startAngle = 0, double sweep = 0) {
    MCGCurve c{}; c.kind = kind; c.center = {center.X(), center.Y()}; c.radius = radius;
    c.startAngle = startAngle; c.sweep = sweep; return c;
}

std::vector<ProfileCurve> shellCavityProfile(const ShellOutline &outline, double thickness, const std::string &feature) {
    std::vector<ProfileCurve> profile;
    profile.reserve(8);
    constexpr double quarterTurn = kPi / 2;
    for (size_t index = 0; index < 4; ++index) {
        const auto side = outline.side(index, thickness);
        profile.push_back(shellWallCurve(lineCurve(side[0], side[1]), outline.sides[index], feature));
        const auto next = (index + 1) % 4;
        if (outline.radii[next] == 0) { continue; }
        const auto corner = outline.corner(next, thickness);
        profile.push_back(shellWallCurve(
            roundCurve(MCG_ARC, corner.center, corner.radius, (static_cast<double>(next) - 2) * quarterTurn, quarterTurn),
            outline.rounds[next], feature));
    }
    return profile;
}

std::vector<ProfileCurve> shellCavityProfile(const RadialShellOutline &outline, double thickness, const std::string &feature) {
    const double radius = outline.radius - thickness;
    if (outline.length == 0) {
        return {shellWallCurve(roundCurve(MCG_CIRCLE, outline.first, radius), outline.rounds[0], feature)};
    }
    const gp_Vec2d axis(outline.first, outline.last);
    const gp_Vec2d offset = gp_Vec2d(-axis.Y(), axis.X()) * (radius / outline.length);
    const double lower = std::atan2(axis.Y(), axis.X()) - kPi / 2;
    return {
        shellWallCurve(lineCurve(outline.first.Translated(-offset), outline.last.Translated(-offset)), outline.sides[0], feature),
        shellWallCurve(roundCurve(MCG_ARC, outline.last, radius, lower, kPi), outline.rounds[1], feature),
        shellWallCurve(lineCurve(outline.last.Translated(offset), outline.first.Translated(offset)), outline.sides[1], feature),
        shellWallCurve(roundCurve(MCG_ARC, outline.first, radius, lower + kPi, kPi), outline.rounds[0], feature),
    };
}

TopoDS_Shape shellRelatedFace(const MCGShape &result, const std::string &inputKey) {
    TopoDS_Shape face;
    for (const char *role : {"retained", "modified", "generated"}) {
        const auto key = subshapeKey("history", role, inputKey);
        const auto *match = resolve(&result, TopAbs_FACE, key.c_str());
        if (!match) { continue; }
        if (!face.IsNull() && !face.IsSame(*match)) { return {}; }
        face = *match;
    }
    return face;
}

void publishSemanticFaceKey(MCGShape &result, const TopoDS_Shape &face, const std::string &key) {
    // Keep the history-derived aliases while publishing the semantic name.
    publishTagKey(result, face, 0, key, true, false);
}

bool shellCapMatches(const TopoDS_Shape &face, const gp_Pnt &location, const gp_Dir &normal, int wires) {
    gp_Pln plane;
    return !face.IsNull() && shapeCount(face, TopAbs_WIRE) == wires && supportPlane(TopoDS::Face(face), plane)
        && plane.Axis().Direction().IsEqual(normal, 1e-8) && plane.Distance(location) <= tolerance;
}

struct PolygonShell {
    ConvexOutline outline;
    std::vector<std::string> sides;
    double slope = 0;
    double area(double inset = 0) const { return outline.areaAt(inset); }
    double volume(double start, double end, double depth) const {
        return depth * (area(start) + 4 * area((start + end) / 2) + area(end)) / 6;
    }
};

std::optional<PolygonShell> polygonShell(const ShellBoundary &boundary) {
    if (!boundary.rounds.empty()) { return std::nullopt; }
    std::vector<MCGCurve> edges;
    for (const auto &side : boundary.lines) { edges.push_back(lineCurve(side.first, side.last)); }
    auto outline = convexOutline(edges.data(), edges.size());
    if (!outline) { return std::nullopt; }
    std::vector<std::string> sources;
    for (size_t i = 0; i < edges.size(); ++i) {
        const auto &a = outline->vertices[i].point, &b = outline->vertices[(i + 1) % edges.size()].point;
        const auto side = std::find_if(boundary.lines.begin(), boundary.lines.end(), [&](const auto &s) {
            return shellEndsMatch(s.first, s.last, a, b);
        });
        if (side == boundary.lines.end()) { return std::nullopt; }
        sources.push_back(side->source);
    }
    return PolygonShell{std::move(*outline), std::move(sources)};
}

using ShellSection = std::variant<ShellOutline, RadialShellOutline, TaperedShellOutline, ConicalShellOutline, PolygonShell>;

struct ShellOpeningPlan { gp_Ax3 basis; gp_Dir outward; TopoDS_Face cap; std::string key; double depth; ShellSection section; };

MCGStatus unsupportedAuthoredShell() {
    return status(MCG_UNSUPPORTED_TOPOLOGY,
        "Use a convex polygon, rounded rectangle, circle or obround extrusion without holes for an enclosure.", MCG_INPUT_TARGET);
}
gp_Pnt shellCapOrigin(const gp_Pln &plane) {
    const gp_Vec normal(plane.Axis().Direction());
    return gp_Pnt().Translated(normal * gp_Vec(gp_Pnt(), plane.Location()).Dot(normal));
}
std::optional<double> shellPrismDepth(const gp_Pln &opening, const gp_Pln &opposite) {
    const auto &outward = opening.Axis().Direction();
    const double depth = gp_Vec(opposite.Location(), opening.Location()).Dot(gp_Vec(outward));
    return depth > 0 && opposite.Axis().Direction().IsOpposite(outward, 1e-8) ? std::optional(depth) : std::nullopt;
}
std::optional<ShellSection> shellSection(const ShellBoundary &boundary) {
    if (const auto radial = radialShellOutline(boundary)) { return *radial; }
    if (const auto rectilinear = shellOutline(boundary)) { return *rectilinear; }
    if (const auto polygon = polygonShell(boundary)) { return *polygon; }
    return std::nullopt;
}
bool sameShellWalls(const ShellBoundary &boundary, const std::optional<ShellBoundary> &opposite) {
    return boundary.prismatic && opposite && opposite->prismatic && boundary.walls == opposite->walls;
}
bool shellCapAreaMatches(const TopoDS_Face &cap, double area) {
    const double capArea = surfaceArea(cap);
    return std::abs(capArea - area) <= std::max(1e-8, capArea * 1e-8);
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

// A uniformly drafted polygon has one signed parallel offset between
// caps. Match both ends of every wall before applying that offset inside.
std::optional<PolygonShell> draftedPolygonShell(const MCGShape &stock, const ShellTopology &topology,
                                               const ShellSection &section, const TopoDS_Face &opposite,
                                               const std::optional<ShellBoundary> &other, double depth) {
    const auto *polygon = std::get_if<PolygonShell>(&section);
    if (!polygon || !other || !other->rounds.empty()) { return std::nullopt; }
    const auto &vertices = polygon->outline.vertices;
    const size_t count = vertices.size();
    if (other->lines.size() != count || other->walls.size() != count ||
        topology.faces.Extent() != static_cast<int>(count + 2)) { return std::nullopt; }
    double inset = 0;
    for (size_t i = 0; i < count; ++i) {
        const auto &key = polygon->sides[i];
        const auto wall = resolve(&stock, TopAbs_FACE, key.c_str());
        const auto edge = std::find_if(other->lines.begin(), other->lines.end(), [&](const auto &s) { return s.source == key; });
        if (!wall || edge == other->lines.end() || shapeCount(*wall, TopAbs_WIRE) != 1 ||
            BRepAdaptor_Surface(TopoDS::Face(*wall)).GetType() != GeomAbs_Plane) { return std::nullopt; }
        if (i == 0) {
            const gp_Vec2d side(vertices[0].point, vertices[1].point);
            const auto normal = gp_Vec2d(-side.Y(), side.X()).Normalized();
            inset = normal.Dot(gp_Vec2d(vertices[0].point, edge->first)) / normal.Dot(vertices[0].inset);
            if (!std::isfinite(inset) || inset > polygon->outline.maxInset + 1e-9) { return std::nullopt; }
        }
        if (!shellEndsMatch(edge->first, edge->last, polygon->outline.vertex(i, inset),
                            polygon->outline.vertex((i + 1) % count, inset))) { return std::nullopt; }
    }
    if (!shellCapAreaMatches(opposite, polygon->area(inset))) { return std::nullopt; }
    auto result = *polygon;
    result.slope = inset / depth;
    return result;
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
        if (!face || shapeCount(*face, TopAbs_WIRE) != 1
            || BRepAdaptor_Surface(TopoDS::Face(*face)).GetType() != GeomAbs_Plane) {
            return std::nullopt;
        }
    }
    if (rounded) {
        for (size_t index = 0; index < opening->rounds.size(); ++index) {
            const auto corner = opening->corner(index);
            const auto farCorner = other->corner(index);
            if (corner.center.Distance(farCorner.center) > Precision::Confusion()) { return std::nullopt; }
            const auto *face = resolve(&stock, TopAbs_FACE, opening->rounds[index].c_str());
            if (!face || shapeCount(*face, TopAbs_WIRE) != 1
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
    if (!wall || shapeCount(*wall, TopAbs_WIRE) != 1) { return std::nullopt; }
    if (!shellRoundWallMatches(BRepAdaptor_Surface(TopoDS::Face(*wall)), shellPoint(basis, opening->first),
                               basis.Direction(), depth, opening->radius, other->radius, false)) { return std::nullopt; }
    return ConicalShellOutline{opening->first, opening->radius, other->radius, opening->rounds[0]};
}

std::optional<ShellOpeningPlan> existingShellOpening(const MCGShape &stock, const ShellTopology &topology,
                                                     uint32_t ordinal, double volume);

MCGStatus authoredShellOpening(const MCGShape &stock, const ShellTopology &topology, const char *openingKey,
                               MCGFrame sourceFrame, double volume, ShellOpeningPlan &plan) {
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
    if (!supportPlane(cap, openingPlane) || !supportPlane(opposite, oppositePlane) || shapeCount(opposite, TopAbs_WIRE) != 1) {
        return unsupported;
    }
    const auto depth = shellPrismDepth(openingPlane, oppositePlane);
    if (!depth) { return unsupported; }

    const auto &outward = openingPlane.Axis().Direction();
    const gp_Vec x = toVec(sourceFrame.x), y = toVec(sourceFrame.y);
    const auto normal = x.Crossed(y);
    if (normal.SquareMagnitude() < 0.5 || !gp_Dir(normal).IsParallel(outward, 1e-8)) { return unsupported; }
    const auto profileNormal = normal.Dot(gp_Vec(outward)) > 0 ? outward : outward.Reversed();
    const gp_Ax3 basis(shellCapOrigin(openingPlane), profileNormal, gp_Dir(x));
    const auto boundary = shellBoundary(stock, topology, cap, basis);
    if (!boundary) { return unsupported; }
    if (!boundary->prismatic) {
        const auto tapered = existingShellOpening(stock, topology, topology.faces.FindIndex(cap), volume);
        if (!tapered || (!std::holds_alternative<TaperedShellOutline>(tapered->section)
                         && !std::holds_alternative<ConicalShellOutline>(tapered->section)
                         && !std::holds_alternative<PolygonShell>(tapered->section))) { return unsupported; }
        plan = *tapered;
        return status();
    }
    const auto section = shellSection(*boundary);
    if (!section || ((std::holds_alternative<RadialShellOutline>(*section) || std::holds_alternative<PolygonShell>(*section))
        && !sameShellWalls(*boundary, shellBoundary(stock, topology, opposite, basis)))) { return unsupported; }

    plan = {basis, outward, cap, opensStart ? caps.start : caps.end, *depth, *section};
    return status();
}

std::optional<ShellOpeningPlan> existingShellOpening(const MCGShape &stock, const ShellTopology &topology,
                                                      uint32_t ordinal, double volume) {
    const auto *key = mcg_subshape_key(&stock, MCG_FACE, ordinal);
    const auto cap = TopoDS::Face(topology.faces(static_cast<int>(ordinal)));
    gp_Pln opening;
    if (!key || !isOriented(cap) || !supportPlane(cap, opening) || shapeCount(cap, TopAbs_WIRE) != 1) { return std::nullopt; }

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
            } else if (const auto polygon = draftedPolygonShell(stock, topology, *section, opposite, oppositeBoundary, *depth)) {
                expectedVolume = polygon->volume(0, polygon->slope * *depth, *depth);
                result = *polygon;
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

MCGStatus finishShellCutter(const TopoDS_Face &floorFace, const TopoDS_Face &endFace,
                            std::vector<AnalyticBoundaryFace> &faces, double volume, const std::string &feature,
                            const char *failure, MCGShape **out, double sewingTol = tolerance, bool preserveRims = false) {
    if (floorFace.IsNull() || endFace.IsNull()) { return status(MCG_INVALID_SHAPE, failure, MCG_INPUT_AMOUNT); }
    faces.insert(faces.begin(), {{floorFace, subshapeKey("history", "shell-tool-floor", feature), 0},
                                 {endFace, subshapeKey("history", "shell-tool-end", feature), 1}});
    auto result = finishAnalyticBody(faces, volume, "shell-tool", feature.c_str(), out, sewingTol, 1e-6, preserveRims);
    if (result.code != MCG_OK) { result.input = MCG_INPUT_AMOUNT; }
    return result;
}

MCGStatus taperedShellCutter(const ShellOpeningPlan &opening, const ShellOutline &floor, const ShellOutline &overrun,
                             double cavityDepth, double extra, const std::string &feature, MCGShape **out) {
    const auto &basis = opening.basis;
    const gp_Vec outward(opening.outward);
    const auto first = basis.Translated(-outward * cavityDepth), last = basis.Translated(outward * extra);
    const auto cap = [&](const ShellOutline &section, const gp_Ax3 &frame) -> TopoDS_Face {
        const auto loops = connect(shellCavityProfile(section, 0, feature), gp_Pln(frame));
        return loops.size() == 1 ? loops.front().region : TopoDS_Face{};
    };
    constexpr auto failure = "OCCT could not close the tapered cavity.";
    std::vector<AnalyticBoundaryFace> faces;
    const double height = cavityDepth + extra;
    constexpr double quarter = kPi / 2;
    for (size_t side = 0; side < floor.sides.size(); ++side) {
        const auto low = floor.side(side), high = overrun.side(side);
        const auto wall = loftQuadrilateral({shellPoint(first, low[0]), shellPoint(first, low[1]),
                                             shellPoint(last, high[1]), shellPoint(last, high[0])});
        if (wall.IsNull()) { return status(MCG_INVALID_SHAPE, failure, MCG_INPUT_AMOUNT); }
        faces.push_back({wall, shellWallKey(feature, floor.sides[side])});
        if (floor.isRounded()) {
            const size_t index = (side + 1) % floor.radii.size();
            const gp_Ax2 corner(shellPoint(first, floor.corner(index).center), opening.outward, basis.XDirection());
            const double start = ((index + 2) % 4) * quarter;
            const auto curve = loftRoundWall(corner, floor.radii[index], overrun.radii[index], height, start, start + quarter);
            if (curve.IsNull()) { return status(MCG_INVALID_SHAPE, failure, MCG_INPUT_AMOUNT); }
            faces.push_back({curve, shellWallKey(feature, floor.rounds[index])});
        }
    }
    return finishShellCutter(cap(floor, first), cap(overrun, last), faces, taperedShellVolume(floor, overrun, height),
                             feature, failure, out, Precision::Confusion(), floor.isRounded());
}

MCGStatus polygonShellCutter(const ShellOpeningPlan &opening, const PolygonShell &polygon, double bottom, double top,
                             double cavityDepth, double extra, const std::string &feature, MCGShape **out) {
    constexpr auto failure = "OCCT could not close the polygonal cavity.";
    const gp_Vec outward(opening.outward);
    const auto first = opening.basis.Translated(-outward * cavityDepth), last = opening.basis.Translated(outward * extra);
    const size_t count = polygon.sides.size();
    PolygonLoftRing low, high;
    for (size_t i = 0; i < count; ++i) {
        low.corners.push_back(shellPoint(first, polygon.outline.vertex(i, bottom)));
        high.corners.push_back(shellPoint(last, polygon.outline.vertex(i, top)));
    }
    std::vector<AnalyticBoundaryFace> faces;
    for (size_t i = 0; i < count; ++i) {
        const auto j = (i + 1) % count;
        const auto wall = loftQuadrilateral({low.corners[i], low.corners[j], high.corners[j], high.corners[i]});
        if (wall.IsNull()) { return status(MCG_INVALID_SHAPE, failure, MCG_INPUT_AMOUNT); }
        faces.push_back({wall, shellWallKey(feature, polygon.sides[i])});
    }
    return finishShellCutter(loftLoopCap<PolygonLoftRing>(gp_Pln(first), low, nullptr),
                             loftLoopCap<PolygonLoftRing>(gp_Pln(last), high, nullptr),
                             faces, polygon.volume(bottom, top, cavityDepth + extra), feature, failure, out);
}

MCGStatus conicalShellCutter(const ShellOpeningPlan &opening, const gp_Pnt &floorCenter,
                             double floorRadius, double endRadius, double travel, const std::string &wallKey,
                             const std::string &feature, MCGShape **out) {
    constexpr auto failure = "OCCT could not close the conical cavity.";
    const gp_Ax2 first(floorCenter, opening.outward, opening.basis.XDirection());
    const auto wall = loftRoundWall(first, floorRadius, endRadius, travel);
    if (wall.IsNull()) { return status(MCG_INVALID_SHAPE, failure, MCG_INPUT_AMOUNT); }
    std::vector<AnalyticBoundaryFace> faces{{wall, wallKey}};
    return finishShellCutter(roundSectionCap(first, floorRadius),
                             roundSectionCap(first.Translated(gp_Vec(opening.outward) * travel), endRadius),
                             faces, circularFrustumVolume(floorRadius, endRadius, travel), feature, failure, out);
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
    IsolatedLocalStock local;
    if (const auto check = IsolatedLocalStock::prepare(target, false, local); check.code != MCG_OK) { return check; }
    const auto &before = local.before;
    const auto &center = local.center;
    const auto &toLocal = local.toLocal;
    auto &stock = local.stock;
    const ShellTopology topology(stock.solid);
    ShellOpeningPlan opening{};
    if (sourceFrame) {
        if (const auto authored = authoredShellOpening(stock, topology, openingKey, *sourceFrame, before.volume, opening);
            authored.code != MCG_OK) { return authored; }
    } else {
        const auto *selected = resolve(&stock, TopAbs_FACE, openingKey);
        const int ordinal = selected ? topology.faces.FindIndex(*selected) : 0;
        if (!ordinal) {
            return status(MCG_REFERENCE_ERROR, "The opening face is missing or ambiguous.", MCG_INPUT_SUPPORT);
        }
        const auto existing = existingShellOpening(stock, topology, static_cast<uint32_t>(ordinal), before.volume);
        if (!existing) {
            return status(MCG_UNSUPPORTED_TOPOLOGY,
                "Choose an end cap of a supported prism or a tapered polygonal, rounded rectangular or round solid.",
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
    const auto checkRemoval = [&](double removed) {
        if (!std::isfinite(removed)) { return collapsed; }
        if (removed <= minimumRemoval) { return collapsedFloor; }
        expectedRemoval = removed;
        return status();
    };
    const auto finishCutter = [&](auto build) {
        MCGShape *cutter = nullptr;
        const auto built = build(&cutter);
        if (built.code == MCG_OK) { tool.reset(cutter); }
        return built;
    };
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
        if (const auto r = checkRemoval(taperedShellVolume(mouth, cavityFloor, cavityDepth)); r.code != MCG_OK) { return r; }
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
        if (const auto built = finishCutter([&](MCGShape **c) {
                return taperedShellCutter(opening, cavityFloor, overrun, cavityDepth, extra, feature, c); });
            built.code != MCG_OK) { return built; }
    } else if (const auto *polygon = std::get_if<PolygonShell>(&opening.section); polygon && polygon->slope != 0) {
        // Use the perpendicular distance to the sloped plane, not the
        // amount the rim moves in the sketch plane.
        const double mouth = wallThickness * std::hypot(1.0, polygon->slope);
        const double bottom = mouth + cavityDepth * polygon->slope;
        const double limit = polygon->outline.maxInset;
        if (mouth > limit + 1e-9) { return collapsed; }
        if (cavityDepth <= precision) { return collapsedFloor; }
        if (bottom > limit + 1e-9) { return collapsed; }
        double extra = std::min(1.0, wallThickness);
        if (polygon->slope < 0) { extra = std::min(extra, (limit - mouth) / (-2 * polygon->slope)); }
        if (extra <= precision) { return collapsed; }
        if (const auto r = checkRemoval(polygon->volume(mouth, bottom, cavityDepth)); r.code != MCG_OK) { return r; }
        for (const auto &side : polygon->sides) {
            const auto key = shellWallKey(feature, side);
            wallTags.emplace_back(key, key);
        }
        if (const auto built = finishCutter([&](MCGShape **c) {
                return polygonShellCutter(opening, *polygon, bottom, mouth - extra * polygon->slope, cavityDepth, extra, feature, c); });
            built.code != MCG_OK) { return built; }
    } else if (const auto *cone = std::get_if<ConicalShellOutline>(&opening.section)) {
        const double slope = cone->slope(depth);
        // Project the normal wall offset onto the plane of a circular section.
        const double mouth = cone->openingRadius - wallThickness * std::hypot(1.0, slope);
        if (mouth <= precision) { return collapsed; }
        if (cavityDepth <= precision) { return collapsedFloor; }
        const double cavityFloor = mouth + slope * cavityDepth;
        if (cavityFloor <= precision) { return collapsed; }
        if (const auto r = checkRemoval(circularFrustumVolume(mouth, cavityFloor, cavityDepth)); r.code != MCG_OK) { return r; }

        double extra = std::min(1.0, wallThickness);
        // The extension past the opening must stop before a converging wall reaches its apex.
        if (slope > 0) { extra = std::min(extra, mouth / (2 * slope)); }
        const double beyondMouth = mouth - slope * extra;
        if (extra <= precision || beyondMouth <= precision) { return collapsed; }
        const auto center = floor.Translated(gp_Vec(opening.basis.XDirection()) * cone->center.X()
                                             + gp_Vec(opening.basis.YDirection()) * cone->center.Y());
        const auto key = shellWallKey(feature, cone->wall);
        if (const auto built = finishCutter([&](MCGShape **c) {
                return conicalShellCutter(opening, center, cavityFloor, beyondMouth, cavityDepth + extra, key, feature, c); });
            built.code != MCG_OK) { return built; }
        wallTags.emplace_back(key, key);
    } else {
        std::vector<ProfileCurve> profile;
        double innerArea;
        if (const auto *polygon = std::get_if<PolygonShell>(&opening.section)) {
            if (wallThickness > polygon->outline.maxInset + 1e-9) { return collapsed; }
            innerArea = polygon->area(wallThickness);
            for (size_t i = 0; i < polygon->sides.size(); ++i) {
                const auto a = polygon->outline.vertex(i, wallThickness);
                const auto b = polygon->outline.vertex((i + 1) % polygon->sides.size(), wallThickness);
                profile.push_back(shellWallCurve(lineCurve(a, b), polygon->sides[i], feature));
            }
        } else if (const auto *radial = std::get_if<RadialShellOutline>(&opening.section)) {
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
            wallTags.emplace_back(subshapeKey("profile", "lateral", curve.key), curve.key);
        }
    }
    const auto toolCaps = mcg_sweep_cap_keys(tool.get());
    if (!toolCaps.start) { return wrongResult; }
    MCGProperties localBefore = before, localAfter{};
    localBefore.minimum = shiftPoint(before.minimum, -center);
    localBefore.maximum = shiftPoint(before.maximum, -center);
    const MCGShape *tools[]{tool.get()};
    MCGShape *raw = nullptr;
    auto cut = booleanResult<BRepAlgoAPI_Cut>(&stock, tools, 1, &raw, nullptr, &localBefore, &localAfter);
    if (cut.code != MCG_OK) { cut.input = MCG_INPUT_AMOUNT; return cut; }
    std::unique_ptr<MCGShape> result(raw);

    const auto rim = shellRelatedFace(*result, opening.key), floorFace = shellRelatedFace(*result, toolCaps.start);
    if (shapeCount(result->solid, TopAbs_SHELL) != 1 || !shellCapMatches(rim, capOrigin, outward, 2)
        || !shellCapMatches(floorFace, floor, outward, 1)) { return wrongResult; }
    publishSemanticFaceKey(*result, floorFace, subshapeKey("history", "shell-floor", feature));
    for (const auto &[from, to] : wallTags) {
        const auto side = shellRelatedFace(*result, from);
        if (side.IsNull()) { return wrongResult; }
        publishSemanticFaceKey(*result, side, to);
    }

    relocateBooleanGeometry(*result, toLocal.Inverted());
    const auto worldMin = shiftPoint(localAfter.minimum, center), worldMax = shiftPoint(localAfter.maximum, center);
    if (!inEnvelope(worldMin) || !inEnvelope(worldMax)) {
        return status(MCG_INVALID_SHAPE, "The shape exceeds the modeling envelope.");
    }
    const auto samePoint = [](MCGPoint a, MCGPoint b) {
        return std::max({std::abs(a.x - b.x), std::abs(a.y - b.y), std::abs(a.z - b.z)}) <= tolerance;
    };
    if (!samePoint(before.minimum, worldMin) || !samePoint(before.maximum, worldMax)
        || std::abs((before.volume - localAfter.volume) - expectedRemoval) > std::max(1e-6, before.volume * 1e-8)) {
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
    if (!dimension(wallThickness)) {
        return status(MCG_INVALID_INPUT, "Enter a wall thickness between 0.001 and 100,000 mm.", MCG_INPUT_AMOUNT);
    }
    if (!dimension(floorThickness)) {
        return status(MCG_INVALID_INPUT, "Enter a floor thickness between 0.001 and 100,000 mm.", floorInput);
    }
    if (sourceFrame && (!isFinite(sourceFrame->x) || !isFinite(sourceFrame->y))) {
        return status(MCG_INVALID_INPUT, "The extrusion has an invalid sketch frame.", MCG_INPUT_TARGET);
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

MCGStatus mcg_shell(const MCGShape *target, const char *openingKey, MCGFrame sourceFrame, double thickness, const char *seed, MCGShape **out) {
    return shellWithFloor(target, openingKey, &sourceFrame, thickness, thickness, MCG_INPUT_AMOUNT, seed, out);
}
MCGStatus mcg_shell_with_floor(const MCGShape *target, const char *openingKey, MCGFrame sourceFrame,
                               double wallThickness, double floorThickness, const char *seed, MCGShape **out) {
    return shellWithFloor(target, openingKey, &sourceFrame, wallThickness, floorThickness, MCG_INPUT_FLOOR_THICKNESS, seed, out);
}
MCGStatus mcg_shell_face_options(const MCGShape *target, MCGShellOpening *openings, size_t capacity, size_t *count) {
    if (!count || (!openings && capacity)) { return status(MCG_INVALID_INPUT, "A face count and a valid opening buffer are required."); }
    *count = 0;
    if (!target) { return status(MCG_MISSING_INPUT, "Select a body to shell.", MCG_INPUT_TARGET); }
    return guarded([&] {
        if (const int faceCount = shapeCount(target->solid, TopAbs_FACE); faceCount != 3 && (faceCount < 5 || faceCount > 18)) { return status(); }
        MCGProperties before{};
        if (oneValidSolid(*target, before).code != MCG_OK) { return status(); }
        const auto stock = copyRelocated(*target, localCenterLocation(before));
        const ShellTopology topology(stock.solid);
        std::vector<MCGShellOpening> matches;
        for (int index = 1; index <= topology.faces.Extent(); ++index) {
            const auto ordinal = static_cast<uint32_t>(index);
            if (const auto plan = existingShellOpening(stock, topology, ordinal, before.volume)) {
                matches.push_back({ordinal, toPoint(plan->outward),
                                   std::visit([](const auto &o) { return o.area(); }, plan->section), plan->depth});
            }
        }
        return writeBuffer(matches, openings, capacity, count, "The opening buffer is too small.");
    });
}
MCGStatus mcg_shell_offset_faces(const MCGShape *target, const char *const *openingKeys, size_t count,
                                 double thickness, int32_t outward, const char *seed, MCGShape **out) {
    return mcg_shell_with_join(target, openingKeys, count, thickness, outward, 0, seed, out);
}

namespace {
// A normal offset folds when a principal radius on the growing side is
// reached. Sample each smooth span, including short spans on imported splines.
// This is a preflight for local folds, separate from checking the finished solid.
MCGStatus checkFreeformOffset(const TopoDS_Face &face, const BRepAdaptor_Surface &surface, double distance) {
    const int nu = surface.NbUIntervals(GeomAbs_C2), nv = surface.NbVIntervals(GeomAbs_C2);
    constexpr int maxPatches = 1024;
    if (nu < 1 || nv < 1 || nu > maxPatches / nv) {
        return status(MCG_INVALID_INPUT, "Choose a simpler surface with at most 1,024 smooth patches.", MCG_INPUT_SUPPORT);
    }
    NCollection_Array1<double> us(1, nu + 1), vs(1, nv + 1);
    surface.UIntervals(us, GeomAbs_C2);
    surface.VIntervals(vs, GeomAbs_C2);
    const auto parameter = [](const NCollection_Array1<double> &knots, int index, int steps) {
        const int span = std::min(index / steps + 1, knots.Upper() - 1);
        const double t = double(index - (span - 1) * steps) / steps;
        return (1 - t) * knots(span) + t * knots(span + 1);
    };
    const int du = std::max(4, 16 / nu), dv = std::max(4, 16 / nv);
    for (int i = 0; i <= nu * du; ++i) {
        for (int j = 0; j <= nv * dv; ++j) {
            const double u = parameter(us, i, du), v = parameter(vs, j, dv);
            gp_Pnt point;
            gp_Vec a, b, aa, bb, ab;
            surface.D2(u, v, point, a, b, aa, bb, ab);
            const auto normal = a.Crossed(b);
            const double area = normal.Magnitude();
            if (area > gp::Resolution()) {
                // The first fundamental form minus the signed offset times
                // the second must remain positive definite in both directions.
                const gp_Vec offsetNormal = normal * (distance / area);
                const double e = a.SquareMagnitude() - offsetNormal.Dot(aa);
                const double f = a.Dot(b) - offsetNormal.Dot(ab);
                const double g = b.SquareMagnitude() - offsetNormal.Dot(bb);
                if (e > 0 && e * g - f * f > 1e-10 * area * area) { continue; }
            }
            if (BRepClass_FaceClassifier(face, gp_Pnt2d(u, v), Precision::PConfusion()).State() != TopAbs_OUT) {
                return status(MCG_INVALID_SHAPE, "The offset cannot follow this surface. Reduce the thickness or choose a smoother face.", MCG_INPUT_AMOUNT);
            }
        }
    }
    return status();
}
}

MCGStatus mcg_thicken_face(const MCGShape *target, const char *faceKey, double thickness,
                           MCGThickenDirection direction, double outwardThickness, const char *seed, MCGShape **out) {
    if (const auto r = initOut(out, "Thicken Face requires an output."); r.code != MCG_OK) { return r; }
    if (!target || !seed || !*seed || !faceKey || !*faceKey) {
        return status(MCG_INVALID_INPUT, "Select one face to thicken.", MCG_INPUT_SUPPORT);
    }
    if (!dimension(thickness)) { return status(MCG_INVALID_INPUT, "Enter a positive thickness.", MCG_INPUT_AMOUNT); }
    const bool symmetric = direction == MCG_THICKEN_SYMMETRIC;
    const bool independent = direction == MCG_THICKEN_TWO_SIDED;
    const bool bothSides = symmetric || independent;
    if (!bothSides && direction != MCG_THICKEN_INWARD && direction != MCG_THICKEN_OUTWARD) {
        return status(MCG_INVALID_INPUT, "Choose a thickening direction.", MCG_INPUT_SUPPORT);
    }
    if (independent ? !dimension(outwardThickness) : outwardThickness != 0) {
        return status(MCG_INVALID_INPUT, "Specify an outward thickness only for Two Sides.", MCG_INPUT_OUTWARD_THICKNESS);
    }
    return guarded([&] {
        IsolatedLocalStock local;
        if (const auto valid = IsolatedLocalStock::prepare(*target, false, local); valid.code != MCG_OK) { return valid; }
        MCGProperties after{};
        const auto *selected = resolve(&local.stock, TopAbs_FACE, faceKey);
        if (!selected) { return status(MCG_REFERENCE_ERROR, "Choose an existing face to thicken.", MCG_INPUT_SUPPORT); }
        const auto publishThickened = [&](std::unique_ptr<MCGShape> result) {
            local.finishToWorld(*result, after);
            if (!local.toLocal.IsIdentity()) {
                if (const auto valid = oneValidSolid(*result, after); valid.code != MCG_OK) { return valid; }
            }
            *out = result.release();
            return status();
        };
        BRepBuilderAPI_Copy copy(*selected, true, false);
        const auto face = TopoDS::Face(copy.Shape());
        const BRepAdaptor_Surface surface(face);
        const double inward = symmetric ? thickness / 2 : (direction == MCG_THICKEN_OUTWARD ? 0 : thickness);
        const double outward = symmetric ? thickness / 2 : (direction == MCG_THICKEN_OUTWARD ? thickness : outwardThickness);
        const double distance = outward > 0 ? inward + outward : -inward;
        const auto invalid = status(MCG_INVALID_SHAPE, "The surface offset failed. Reduce thickness or choose another face.", MCG_INPUT_AMOUNT);
        const auto type = surface.GetType();
        const bool freeform = type == GeomAbs_BezierSurface || type == GeomAbs_BSplineSurface;
        const bool spherical = type == GeomAbs_Sphere;
        if (!spherical && !freeform && type != GeomAbs_Plane && type != GeomAbs_Cylinder && type != GeomAbs_Cone && type != GeomAbs_Torus) {
            return status(MCG_INVALID_INPUT, "Select a plane, cylinder, cone, sphere, torus, Bézier or B-spline face.", MCG_INPUT_SUPPORT);
        }
        const bool direct = spherical ? surface.Sphere().Direct()
                          : type == GeomAbs_Cylinder ? surface.Cylinder().Direct()
                          : type == GeomAbs_Cone ? surface.Cone().Direct()
                          : type == GeomAbs_Torus ? surface.Torus().Direct() : true;
        const auto checkOffset = [&](double step) {
            const double oriented = face.Orientation() == TopAbs_REVERSED ? -step : step;
            if (freeform) { return checkFreeformOffset(face, surface, oriented); }
            const double radial = direct ? oriented : -oriented;
            if (spherical && surface.Sphere().Radius() + radial <= tolerance) { return invalid; }
            if (type == GeomAbs_Cylinder && surface.Cylinder().Radius() + radial <= tolerance) { return invalid; }
            if (type == GeomAbs_Torus) {
                const auto torus = surface.Torus();
                const double tube = torus.MinorRadius() + radial;
                if (tube <= tolerance || tube >= torus.MajorRadius() - tolerance) { return invalid; }
                const double turn = surface.LastUParameter() - surface.FirstUParameter();
                if (radial > 0 && turn < kTwoPi - Precision::Angular()
                    && std::abs(surface.LastVParameter() - surface.FirstVParameter() - kTwoPi) <= Precision::Angular()
                    && sweepRimsTooClose(turn, torus.MajorRadius() - tube)) { return invalid; }
            }
            if (type == GeomAbs_Cone) {
                const auto cone = surface.Cone();
                const double slope = std::sin(cone.SemiAngle());
                const double r = cone.RefRadius() + std::min(surface.FirstVParameter() * slope, surface.LastVParameter() * slope);
                if (r <= tolerance || r + radial * std::cos(cone.SemiAngle()) <= tolerance) { return invalid; }
            }
            return status();
        };
        if (inward > 0) {
            if (const auto check = checkOffset(-inward); check.code != MCG_OK) { return check; }
        }
        if (outward > 0) {
            if (auto check = checkOffset(outward); check.code != MCG_OK) {
                if (independent && check.input == MCG_INPUT_AMOUNT) { check.input = MCG_INPUT_OUTWARD_THICKNESS; }
                return check;
            }
        }
        // A sphere without trim boundaries needs two disjoint shells. A seam
        // and the degenerate edges at the poles cannot form connecting walls.
        double sectorVolume = 0;
        if (spherical) {
            const auto sphere = surface.Sphere();
            const bool convex = direct == (face.Orientation() == TopAbs_FORWARD);
            const double radius = sphere.Radius();
            const double inner = radius - (convex ? inward : outward);
            const double outer = radius + (convex ? outward : inward);
            const double angle = surfaceArea(face, 1e-10) / (radius * radius);
            sectorVolume = angle * (outer - inner) * (outer * outer + outer * inner + inner * inner) / 3;
            bool closed = std::abs(angle - 4 * kPi) < 1e-8;
            for (TopExp_Explorer it(face, TopAbs_EDGE); closed && it.More(); it.Next()) {
                const auto edge = TopoDS::Edge(it.Current());
                closed = BRep_Tool::Degenerated(edge) || BRep_Tool::IsClosed(edge, face);
            }
            if (closed) {
                const auto frame = sphere.Position().Ax2();
                const auto outside = BRepPrimAPI_MakeSphere(frame, outer).Shell();
                const auto inside = BRepPrimAPI_MakeSphere(frame, inner).Shell();
                auto solid = BRepBuilderAPI_MakeSolid(outside, TopoDS::Shell(inside.Reversed())).Solid();
                if (oneValidSolid(solid, after).code != MCG_OK || mapShapes(solid, TopAbs_SHELL).Extent() != 2 ||
                    std::abs(after.volume - sectorVolume) > std::max(1e-6, sectorVolume * 1e-8)) { return invalid; }
                auto result = makeResultShape(solid, target->bodyKey);
                const auto skins = mapShapes(solid, TopAbs_FACE);
                if (skins.Extent() != 2) { return invalid; }
                const bool retainOuter = convex == (outward == 0);
                for (int i = 1; i <= skins.Extent(); ++i) {
                    const auto skin = BRepAdaptor_Surface(TopoDS::Face(skins(i))).Sphere();
                    const bool isOuter = skin.Radius() > (inner + outer) / 2;
                    const auto key = (isOuter == retainOuter) ? std::string(faceKey) : subshapeKey("history", "thicken", {seed, faceKey});
                    result->tags.push_back({skins(i), key, static_cast<uint32_t>(i)});
                }
                return publishThickened(std::move(result));
            }
        }
        // OCCT's analytic cone offset uses the sign of the radius change even
        // for a left-handed axis system. Generic offset surfaces use the normal.
        const bool indirectCone = type == GeomAbs_Cone && !direct &&
            BRep_Tool::Surface(face)->DynamicType() == STANDARD_TYPE(Geom_ConicalSurface);
        // Start at the inner skin and span the full wall in one operation.
        // This leaves no internal face or extra seam along the reference surface.
        TopoDS_Face start = face;
        BRepOffsetAPI_MakeOffsetShape inset;
        if (bothSides) {
            inset.PerformBySimple(face, indirectCone ? inward : -inward);
            if (!inset.IsDone() || inset.Shape().IsNull() || inset.Shape().ShapeType() != TopAbs_FACE) { return invalid; }
            start = TopoDS::Face(inset.Shape().Oriented(face.Orientation()));
        }
        MCGShape source;
        source.solid = start;
        const auto members = maps(*selected);
        const auto startMembers = maps(start);
        for (const auto &tag : preferredTags(local.stock)) {
            const auto slot = shapeSlot(tag.shape.ShapeType());
            if (slot < 0 || !members[slot].Contains(tag.shape)) { continue; }
            auto member = copy.ModifiedShape(tag.shape);
            if (bothSides) {
                const auto &images = inset.Generated(member);
                if (images.Extent() != 1) { continue; }
                member = images.First();
            }
            if (const auto ordinal = startMembers[slot].FindIndex(member)) {
                source.tags.push_back({member, tag.key, static_cast<uint32_t>(ordinal)});
            }
        }
        BRepOffsetAPI_MakeThickSolid operation;
        operation.MakeThickSolidBySimple(start, indirectCone ? -distance : distance);
        if (!operation.IsDone() || operation.Shape().IsNull() || shapeCount(operation.Shape(), TopAbs_SOLID) != 1) { return invalid; }
        auto solid = TopoDS::Solid(soleSolid(operation.Shape()));
        if (!BRepLib::OrientClosedSolid(solid) || oneValidSolid(solid, after).code != MCG_OK
            || mapShapes(solid, TopAbs_SHELL).Extent() != 1) { return invalid; }
        if (spherical && std::abs(after.volume - sectorVolume) > std::max(1e-6, sectorVolume * 1e-7)) { return invalid; }
        if (freeform && !BRepAlgoAPI_Check(solid, false, true).IsValid()) { return invalid; }
        auto result = makeResultShape(solid, target->bodyKey);
        mapHistory(*result, operation, {&source});
        const auto faces = mapShapes(solid, TopAbs_FACE);
        if (faces.Contains(start)) { publishSemanticFaceKey(*result, start, faceKey); }
        const auto &offset = (bothSides || spherical) ? operation.Generated(start) : operation.Modified(start);
        if (offset.Extent() == 1 && faces.Contains(offset.First()) && !offset.First().IsSame(start)) {
            publishSemanticFaceKey(*result, offset.First(), subshapeKey("history", "thicken", {seed, faceKey}));
        }
        return publishThickened(std::move(result));
    });
}

MCGStatus mcg_shell_with_join(const MCGShape *target, const char *const *openingKeys, size_t count,
                              double thickness, int32_t outward, int32_t rounded, const char *seed, MCGShape **out) {
    if (!out || !seed || !*seed) { return status(MCG_INVALID_INPUT, "Shell requires an output and feature ID."); }
    *out = nullptr;
    return mcg_shell_with_walls(target, openingKeys, count, thickness, outward, rounded, nullptr, nullptr, 0, seed, out);
}

// Check each image against the signed offset of the original supporting
// surface. A valid solid alone doesn't prove that a wall override survived.
static bool matchesWallOffset(const TopoDS_Face &source, const TopoDS_Face &image, double distance) {
    const auto matches = [](double a, double b) { return std::abs(a - b) <= tolerance; };
    const auto parallel = [](const gp_Ax1 &a, const gp_Ax1 &b) {
        return a.Direction().IsParallel(b.Direction(), Precision::Angular());
    };
    gp_Pln plane, offset;
    if (supportPlane(source, plane)) {
        return supportPlane(image, offset) && parallel(plane.Axis(), offset.Axis())
            && matches(gp_Vec(plane.Location(), offset.Location()).Dot(gp_Vec(plane.Axis().Direction())), distance);
    }
    const BRepAdaptor_Surface from(source), to(image);
    if (from.GetType() != to.GetType()) { return false; }
    const auto coaxial = [&](const gp_Ax1 &a, const gp_Ax1 &b) {
        return parallel(a, b) && gp_Lin(a).Distance(b.Location()) <= tolerance;
    };
    // The outward normal reverses on a bore or an indirect parameter frame.
    const auto delta = [&](const gp_Ax3 &axes) {
        return (source.Orientation() == TopAbs_FORWARD) == axes.Direct() ? distance : -distance;
    };
    switch (from.GetType()) {
        case GeomAbs_Cylinder: {
            const auto a = from.Cylinder(), b = to.Cylinder();
            return coaxial(a.Axis(), b.Axis()) && matches(a.Radius() + delta(a.Position()), b.Radius());
        }
        case GeomAbs_Cone: {
            const auto a = from.Cone(), b = to.Cone();
            const auto axis = gp_Vec(a.Axis().Direction());
            const auto angle = axis.Dot(gp_Vec(b.Axis().Direction())) < 0 ? -b.SemiAngle() : b.SemiAngle();
            // Compare both radii in the same axial plane, then project onto the normal.
            const double z = gp_Vec(a.Location(), b.Location()).Dot(axis);
            return coaxial(a.Axis(), b.Axis()) && std::abs(angle - a.SemiAngle()) <= Precision::Angular()
                && matches((b.RefRadius() - a.RefRadius()) * std::cos(angle) - z * std::sin(angle), delta(a.Position()));
        }
        case GeomAbs_Torus: {
            const auto a = from.Torus(), b = to.Torus();
            return parallel(a.Axis(), b.Axis()) && a.Location().Distance(b.Location()) <= tolerance
                && matches(a.MajorRadius(), b.MajorRadius()) && matches(a.MinorRadius() + delta(a.Position()), b.MinorRadius());
        }
        default: return false;
    }
}

MCGStatus mcg_shell_with_walls(const MCGShape *target, const char *const *openingKeys, size_t count,
                               double thickness, int32_t outward, int32_t rounded, const char *const *walls,
                               const double *wallThicknesses, size_t wallCount, const char *seed, MCGShape **out) {
    if (!out || !seed || !*seed) { return status(MCG_INVALID_INPUT, "Shell requires an output and feature ID."); }
    *out = nullptr;
    if (wallCount && (!walls || !wallThicknesses || wallCount > 16 || rounded)) {
        return status(MCG_INVALID_INPUT, "Use up to sixteen independent walls on a shell with sharp joins.", MCG_INPUT_SUPPORT);
    }
    if (rounded && (!outward || !count)) {
        return status(MCG_INVALID_INPUT, "Round joins require an outward shell with openings.", MCG_INPUT_SUPPORT);
    }
    if (!target) { return status(MCG_MISSING_INPUT, "Choose a solid to shell.", MCG_INPUT_TARGET); }
    if ((!openingKeys && count) || count > 16) {
        return status(MCG_INVALID_INPUT, "Pick up to sixteen planes, cylinders or cones, or one torus on an elbow.", MCG_INPUT_SUPPORT);
    }
    if (!dimension(thickness)) { return status(MCG_INVALID_INPUT, "Enter a positive wall thickness.", MCG_INPUT_AMOUNT); }
    return guarded([&] {
        IsolatedLocalStock local;
        if (const auto valid = IsolatedLocalStock::prepare(*target, true, local); valid.code != MCG_OK) { return valid; }
        const auto &before = local.before;
        auto &stock = local.stock;
        MCGProperties after{};
        NCollection_List<TopoDS_Shape> remove;
        for (size_t i = 0; i < count; ++i) {
            const char *key = openingKeys[i];
            const auto *opening = key && *key ? resolve(&stock, TopAbs_FACE, key) : nullptr;
            gp_Pln plane;
            const auto supported = [&] {
                if (!opening) { return false; }
                const auto face = TopoDS::Face(*opening);
                if (supportPlane(face, plane)) { return true; }
                const auto type = BRepAdaptor_Surface(face).GetType();
                return type == GeomAbs_Cylinder || type == GeomAbs_Cone || (count == 1 && type == GeomAbs_Torus);
            };
            if (!supported()) {
                return status(MCG_REFERENCE_ERROR, "Choose persistent planes, cylinders or cones, or one torus on an elbow.", MCG_INPUT_SUPPORT);
            }
            for (const auto &prior : remove) {
                if (opening->IsSame(prior)) {
                    return status(MCG_INVALID_INPUT, "Choose each opening face only once.", MCG_INPUT_SUPPORT);
                }
            }
            remove.Append(*opening);
        }
        if (count >= size_t(mapShapes(stock.solid, TopAbs_FACE).Extent())) {
            return status(MCG_INVALID_INPUT, "Leave at least one wall on the shell.", MCG_INPUT_SUPPORT);
        }
        // Keep MakeThickSolid's normal history mapping for the independently
        // offset faces. Its public convenience API accepts only one distance.
        struct WallOffset : BRepOffsetAPI_MakeThickSolid {
            void build(const TopoDS_Shape &shape, const NCollection_List<TopoDS_Shape> &openings,
                       double distance, const std::vector<TopoDS_Face> &faces, const double *amounts) {
                NotDone();
                myLastUsedAlgo = OffsetAlgo_JOIN;
                myOffsetShape.Initialize(shape, distance, tolerance, BRepOffset_Skin, false, false,
                                         GeomAbs_Intersection, false, true);
                for (const auto &face : openings) { myOffsetShape.AddFace(TopoDS::Face(face)); }
                for (size_t i = 0; i < faces.size(); ++i) {
                    myOffsetShape.SetOffsetOnFace(faces[i], std::copysign(amounts[i], distance));
                }
                if (openings.IsEmpty()) { myOffsetShape.MakeOffsetShape(); }
                else { myOffsetShape.MakeThickSolid(); }
                if (!myOffsetShape.IsDone()) { return; }
                myShape = myOffsetShape.Shape();
                Done();
            }
        } operation;
        const auto invalid = status(MCG_INVALID_SHAPE, "The offset could not form one closed shell. Reduce the thickness or choose another face.", MCG_INPUT_AMOUNT);
        // With no openings, offset the complete boundary and subtract the
        // smaller volume. A valid sealed part has exactly two disjoint skins.
        const auto distance = outward ? thickness : -thickness;
        if (!rounded && !wallCount && (count == 1 || count == 2)) {
            MCGShape *analytic = nullptr;
            if (const auto built = analyticOpenShell(stock, remove, distance, seed, &analytic)) {
                if (built->code != MCG_OK) { return *built; }
                std::unique_ptr<MCGShape> result(analytic);
                relocateBooleanGeometry(*result, local.toLocal.Inverted());
                if (const auto valid = oneValidSolid(*result, after); valid.code != MCG_OK) { return valid; }
                *out = result.release();
                return status();
            }
        }
        if (!count && mapShapes(stock.solid, TopAbs_SHELL).Extent() != 1) {
            return status(MCG_INVALID_INPUT, "Choose a solid without existing sealed cavities.", MCG_INPUT_TARGET);
        }
        if (!count && !wallCount) {
            operation.PerformByJoin(stock.solid, distance, tolerance, BRepOffset_Skin, false, false, GeomAbs_Intersection, true);
        } else if (wallCount) {
            std::vector<TopoDS_Face> chosen;
            const auto stockFaces = mapShapes(stock.solid, TopAbs_FACE);
            for (size_t i = 0; i < wallCount; ++i) {
                const auto *face = walls[i] && *walls[i] ? resolve(&stock, TopAbs_FACE, walls[i]) : nullptr;
                gp_Pln plane;
                const auto type = face ? BRepAdaptor_Surface(TopoDS::Face(*face)).GetType() : GeomAbs_OtherSurface;
                if (!face || (!supportPlane(TopoDS::Face(*face), plane) && type != GeomAbs_Cylinder
                              && type != GeomAbs_Cone && type != GeomAbs_Torus)) {
                    return status(MCG_REFERENCE_ERROR, "Select a retained plane, cylinder, cone or torus for each independent wall.", MCG_INPUT_SUPPORT);
                }
                if (!dimension(wallThicknesses[i]) || remove.Contains(*face)
                    || std::any_of(chosen.begin(), chosen.end(), [&](const auto &other){ return other.IsSame(*face); })) {
                    return status(MCG_INVALID_INPUT, "Use distinct retained walls and positive thicknesses.", MCG_INPUT_SUPPORT);
                }
                const int index = stockFaces.FindIndex(*face);
                if (!index) { return invalid; }
                chosen.push_back(TopoDS::Face(stockFaces(index)));
            }
            operation.build(stock.solid, remove, distance, chosen, wallThicknesses);
            if (!operation.IsDone()) { return invalid; }
            // The offset algorithm may drop a face when a narrow wall collapses.
            // Never return a successful preview with a missing or shifted override.
            for (size_t i = 0; i < chosen.size(); ++i) {
                const auto &images = operation.Generated(chosen[i]);
                if (images.IsEmpty()) { return invalid; }
                for (const auto &image : images) {
                    if (image.ShapeType() != TopAbs_FACE ||
                        !matchesWallOffset(chosen[i], TopoDS::Face(image), std::copysign(wallThicknesses[i], distance))) {
                        return status(MCG_INVALID_SHAPE, "An independent wall lost its requested offset. Reduce its thickness or move it away from a tangent join.", MCG_INPUT_SUPPORT, i + 1);
                    }
                }
            }
        } else {
            operation.MakeThickSolidByJoin(stock.solid, remove, distance, tolerance, BRepOffset_Skin,
                                           false, false, rounded ? GeomAbs_Arc : GeomAbs_Intersection, true);
        }
        if (!operation.IsDone() || operation.Shape().IsNull()) { return invalid; }
        if (const auto measured = oneValidSolid(operation.Shape(), after); measured.code != MCG_OK) {
            return count ? invalid : measured;
        }
        auto solid = soleSolid(operation.Shape());
        if (!count) {
            const double expected = outward ? after.volume - before.volume : before.volume - after.volume;
            if (!(expected > 0)) { return status(MCG_INVALID_SHAPE, "The offset would invert the cavity.", MCG_INPUT_AMOUNT); }
            const auto hollow = evalBoolean<BRepAlgoAPI_Cut>(outward ? solid : stock.solid, outward ? stock.solid : solid);
            if (!hollow) { return status(MCG_INVALID_SHAPE, "Could not subtract the enclosed cavity.", MCG_INPUT_AMOUNT); }
            MCGProperties wall{};
            if (const auto cut = oneValidSolid(*hollow, wall); cut.code != MCG_OK) { return cut; }
            if (std::abs(wall.volume - expected) > std::max(1e-6, expected * 1e-7)) {
                return status(MCG_INVALID_SHAPE, "The offset would leave part of the cavity exposed.", MCG_INPUT_AMOUNT);
            }
            after = wall;
            solid = soleSolid(*hollow);
        } else if (outward) {
            // A thick outer wall can exceed the stock volume. Instead check that
            // none of the new material intrudes into the specified cavity.
            const auto overlap = evalBoolean<BRepAlgoAPI_Common>(stock.solid, operation.Shape());
            if (!overlap || TopExp_Explorer(*overlap, TopAbs_SOLID).More()) { return invalid; }
        } else if (!(after.volume < before.volume)) { return invalid; }
        auto result = makeResultShape(solid, target->bodyKey);
        const auto shells = mapShapes(result->solid, TopAbs_SHELL);
        if (shells.Extent() != (count ? 1 : 2) || !BRep_Tool::IsClosed(shells(1))) { return invalid; }
        if (!count) {
            if (!BRep_Tool::IsClosed(shells(2))) { return status(MCG_INVALID_SHAPE, "The inner shell is open.", MCG_INPUT_AMOUNT); }
            // Offsetting past a narrow section can produce an inverted but
            // otherwise valid inner solid. Reject a collapsed wall.
            BRepExtrema_DistShapeShape gap(shells(1), shells(2), Precision::Confusion());
            double minimumGap = thickness;
            for (size_t i = 0; i < wallCount; ++i) { minimumGap = std::min(minimumGap, wallThicknesses[i]); }
            if (!gap.IsDone() || !(gap.Value() >= minimumGap - tolerance)) {
                return status(MCG_INVALID_SHAPE, "The sealed shell has a thin spot. Reduce wall thickness.", MCG_INPUT_AMOUNT);
            }
        }
        // The disjoint cut retains both skins. Use the offset history to
        // identify generated faces on the wall opposite each stock face.
        mapHistory(*result, operation, {&stock});
        const auto faces = mapShapes(result->solid, TopAbs_FACE);
        for (const auto &source : preferredTags(stock)) {
            if (source.shape.ShapeType() != TopAbs_FACE) { continue; }
            if (faces.Contains(source.shape)) { publishSemanticFaceKey(*result, source.shape, source.key); }
            const auto &images = operation.Generated(source.shape);
            if (images.Extent() == 1 && images.First().ShapeType() == TopAbs_FACE && faces.Contains(images.First())
                && !images.First().IsSame(source.shape)) {
                publishSemanticFaceKey(*result, images.First(), subshapeKey("history", "shell-offset", {seed, source.key}));
            }
        }
        if (!local.inWorldEnvelope(after)) { return invalid; }
        local.finishToWorld(*result, after);
        *out = result.release();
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
    if (!isOriented(neutral) || !supportPlane(neutral, plane)) {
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
        if (face.IsSame(neutral) || !isOriented(face)) { continue; }
        const BRepAdaptor_Surface surface(face);
        const auto type = surface.GetType();
        const bool eligible = (type == GeomAbs_Plane && surface.Plane().Axis().Direction().IsNormal(normal, 1e-8))
            || (type == GeomAbs_Cylinder && surface.Cylinder().Axis().Direction().IsParallel(normal, 1e-8));
        if (!eligible) { continue; }
        for (TopExp_Explorer edge(face, TopAbs_EDGE); edge.More(); edge.Next()) {
            if (boundary.Contains(edge.Current())) { result.push_back(static_cast<uint32_t>(ordinal)); break; }
        }
    }
    return result;
}

bool fixedDraftNeutral(const TopoDS_Face &before, const TopoDS_Face &after, const gp_Pln &fixed) {
    gp_Pln plane;
    if (!supportPlane(after, plane) || !plane.Axis().Direction().IsEqual(fixed.Axis().Direction(), 1e-9)
        || fixed.Distance(plane.Location()) > Precision::Confusion()
        || shapeCount(before, TopAbs_WIRE) != shapeCount(after, TopAbs_WIRE)) {
        return false;
    }
    if (before.IsSame(after)) { return true; }

    // Confirm the trimmed regions coincide, including any interior boundaries.
    const double area = surfaceArea(before);
    const double threshold = std::max(Precision::SquareConfusion(), area * 1e-9);
    if (!std::isfinite(area) || area <= 0 || !(std::abs(surfaceArea(after) - area) <= threshold)) { return false; }
    const auto intersection = evalBoolean<BRepAlgoAPI_Common>(before, after, false);
    return intersection && std::abs(surfaceArea(*intersection) - area) <= threshold;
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

enum class TaperedOutline { circle, roundedRectangle, polygon };

struct TaperedProfile {
    TaperedOutline outline;
    double halfWidth, halfDepth;
    double cornerRadius = 0;
    ConvexOutline polygon{};

    bool fits(double inset) const {
        if (outline == TaperedOutline::polygon) { return inset <= polygon.maxInset + 1e-9; }
        const double remaining = std::min(halfWidth, halfDepth) - inset;
        return loftOpeningFits(outline == TaperedOutline::circle ? remaining : 2 * remaining);
    }

    double areaAt(double inset) const {
        if (outline == TaperedOutline::polygon) {
            return polygon.areaAt(inset);
        }
        if (outline == TaperedOutline::circle) { return kPi * (halfWidth - inset) * (halfWidth - inset); }
        const double area = 4 * (halfWidth - inset) * (halfDepth - inset);
        const double radius = cornerRadius - inset;
        return area - (4 - kPi) * radius * radius;
    }

    size_t wallCount() const {
        switch (outline) {
            case TaperedOutline::circle: return 1;
            case TaperedOutline::roundedRectangle: return 8;
            case TaperedOutline::polygon: return polygon.vertices.size();
        }
    }
};

std::optional<TaperedProfile> taperedProfile(const MCGCurve *curves, size_t count) {
    if (count == 1 && curves[0].kind == MCG_CIRCLE && localProfilePoint(curves[0].center)
        && dimension(curves[0].radius)) {
        return TaperedProfile{TaperedOutline::circle, curves[0].radius, curves[0].radius};
    }
    if (count != 8 || std::all_of(curves, curves + count, [](const auto &c) { return c.kind == MCG_LINE; })) {
        const auto polygon = convexOutline(curves, count);
        if (!polygon) { return std::nullopt; }
        return TaperedProfile{TaperedOutline::polygon, 0, 0, 0, *polygon};
    }
    const LoftSection section{{gp_Pnt(), gp_Vec(1, 0, 0), gp_Vec(0, 1, 0), gp_Vec(0, 0, 1)}, "", curves, count};
    const auto basis = loftLineBasis(section, false);
    if (!basis) { return std::nullopt; }
    const auto rounded = roundedLoftProfile(section, *basis);
    if (!rounded) { return std::nullopt; }
    const auto &loop = rounded->outer;
    return TaperedProfile{TaperedOutline::roundedRectangle, loop.width / 2, loop.depth / 2, loop.radius};
}

bool allShellsClosed(const TopoDS_Shape &solid) {
    for (TopExp_Explorer shell(solid, TopAbs_SHELL); shell.More(); shell.Next()) {
        if (!BRep_Tool::IsClosed(shell.Current())) { return false; }
    }
    return true;
}

MCGStatus taperExtrudedSolid(MCGShape &prism, const TaperedProfile &profile, double depth, double inset,
                            double angle, double coordinateLimit) {
    const auto invalid = status(MCG_INVALID_SHAPE, "This draft angle could not produce the requested taper. Try a smaller angle.",
                                MCG_INPUT_EXTRUDE_DRAFT_ANGLE);
    const auto [start, end] = prism.sweepCapTags;
    if (!start || !end) { return invalid; }

    MCGProperties stock{};
    if (const auto valid = oneValidSolid(prism.solid, stock, coordinateLimit); valid.code != MCG_OK) { return valid; }
    const auto center = roundedCenter(stock.minimum, stock.maximum);
    const auto local = localCenterLocation(center);
    // The prism is a fresh tool with independent topology. Keeping its tag
    // slots also keeps the cap overrides used by the undrafted extrusion.
    relocateBooleanGeometry(prism, local);
    const auto neutral = TopoDS::Face(prism.tags[start - 1].shape);
    const auto endCap = TopoDS::Face(prism.tags[end - 1].shape);
    gp_Pln plane, endPlane;
    if (!supportPlane(neutral, plane) || !supportPlane(endCap, endPlane)) { return invalid; }
    const auto pull = plane.Axis().Direction().Reversed();
    const auto faces = mapShapes(prism.solid, TopAbs_FACE);
    DraftOperation operation(prism.solid);
    const auto walls = draftCandidates(faces, neutral, plane);
    if (walls.size() != profile.wallCount()) { return invalid; }
    ShapeMap affected;
    for (const auto ordinal : walls) {
        const auto &wall = TopoDS::Face(faces(static_cast<int>(ordinal)));
        // OCCT drafts connected tangent walls together.
        if (affected.Contains(wall)) { continue; }
        if (!operation.addWall(wall, pull, angle, plane)) { return invalid; }
        for (const auto &face : operation.ModifiedFaces()) { affected.Add(face); }
    }
    operation.Build();
    if (!operation.IsDone()) { return invalid; }
    MCGProperties measured{};
    if (oneValidSolid(operation.Shape(), measured, coordinateLimit * 2).code != MCG_OK) { return invalid; }
    if (!inEnvelope(shiftPoint(measured.minimum, center), coordinateLimit)
        || !inEnvelope(shiftPoint(measured.maximum, center), coordinateLimit)) {
        return status(MCG_INVALID_SHAPE, "The tapered extrusion exceeds the modeling envelope.", MCG_INPUT_EXTRUDE_DRAFT_ANGLE);
    }
    const auto finish = soleSolid(operation.Shape());
    if (!allShellsClosed(finish)) { return invalid; }

    const auto topology = maps(finish);
    if (topology[MCG_FACE].Extent() != faces.Extent()) { return invalid; }
    ShapeMap descendants;
    for (int i = 1; i <= faces.Extent(); ++i) {
        const auto &source = TopoDS::Face(faces(i));
        const int ordinal = topology[MCG_FACE].FindIndex(operation.ModifiedShape(source));
        if (!ordinal || descendants.Add(topology[MCG_FACE](ordinal)) != i) { return invalid; }
        const auto &face = TopoDS::Face(descendants(i));
        if (source.IsSame(neutral)) {
            if (!fixedDraftNeutral(neutral, face, plane)) { return invalid; }
        } else if (source.IsSame(endCap)) {
            gp_Pln resultingPlane;
            const double expected = profile.areaAt(inset);
            if (!supportPlane(face, resultingPlane)
                || !resultingPlane.Axis().Direction().IsEqual(endPlane.Axis().Direction(), 1e-9)
                || endPlane.Distance(resultingPlane.Location()) > Precision::Confusion()
                || std::abs(surfaceArea(face) - expected) > std::max(1e-9, expected * 1e-8)) { return invalid; }
        } else if (!matchesDraftWall(source, face, pull, angle)) { return invalid; }
    }
    // Area varies quadratically along the taper. Simpson's rule
    // integrates it exactly and detects a fold.
    const double expectedVolume = depth * (profile.areaAt(0) + 4 * profile.areaAt(inset / 2) + profile.areaAt(inset)) / 6;
    if (std::abs(measured.volume - expectedVolume) > std::max(1e-9, expectedVolume * 1e-8)) { return invalid; }

    for (auto &side : prism.cutSideFaces) {
        side = static_cast<uint32_t>(topology[MCG_FACE].FindIndex(descendants(static_cast<int>(side))));
    }
    std::sort(prism.cutSideFaces.begin(), prism.cutSideFaces.end());
    bool hasAllTags = true;
    forEachMutableTag(prism, [&](ShapeTag &tag) {
        const auto &siblings = topology[shapeSlot(tag.shape.ShapeType())];
        const int ordinal = siblings.FindIndex(operation.ModifiedShape(tag.shape));
        if (!ordinal) { hasAllTags = false; return; }
        tag.shape = siblings(ordinal);
        tag.ordinal = static_cast<uint32_t>(ordinal);
    });
    if (!hasAllTags) { return invalid; }
    prism.taperWallFaceKeys.reserve(walls.size());
    for (const auto ordinal : walls) {
        const auto image = topology[MCG_FACE].FindIndex(descendants(static_cast<int>(ordinal)));
        prism.taperWallFaceKeys.push_back(static_cast<uint32_t>(image));
    }
    std::sort(prism.taperWallFaceKeys.begin(), prism.taperWallFaceKeys.end());
    prism.solid = finish;
    relocateBooleanGeometry(prism, local.Inverted());
    return status();
}

struct TiltHinge {
    double heading, offset;
    std::optional<gp_Pln> replacement = std::nullopt;
};

MCGStatus draftBody(const MCGShape &target, const char *neutralKey, const char *const *wallKeys,
                    size_t count, double angle, const std::string &feature, MCGShape **out,
                    std::optional<TiltHinge> tilt = std::nullopt) {
    IsolatedLocalStock local;
    auto valid = IsolatedLocalStock::prepare(target, true, local, MCG_INPUT_TARGET);
    if (valid.code != MCG_OK) { return valid; }
    const auto &before = local.before;
    auto &stock = local.stock;

    const auto faces = mapShapes(stock.solid, TopAbs_FACE);
    TopoDS_Face neutral; gp_Pln plane;
    std::vector<uint32_t> candidates;
    if (tilt) {
        TopoDS_Face face;
        gp_Pln source;
        if (auto support = resolvePlanarFace(&stock, wallKeys[0], face, source, true); support.code != MCG_OK) { return support; }
        // Define the heading in the face plane independently of STEP UV axes.
        const gp_Dir normal = source.Axis().Direction();
        const gp_Dir zero = std::abs(normal.X()) > 0.999 ? gp_Dir(0, 1, 0) : gp_Dir(1, 0, 0);
        GProp_GProps area;
        BRepGProp::SurfaceProperties(face, area, 1e-12);
        const gp_Ax2 basis(area.CentreOfMass(), normal, zero);
        if (tilt->replacement) {
            // The intersection line is the neutral hinge. Derive its transverse
            // direction and signed distance directly in the localized stock.
            tilt->replacement->Transform(local.toLocal.Transformation());
            auto destination = tilt->replacement->Axis().Direction();
            if (normal.Dot(destination) < 0) { destination.Reverse(); }
            const auto transverse = gp_Vec(destination) - gp_Vec(normal) * normal.Dot(destination);
            const auto heading = transverse.Normalized();
            const auto offset = gp_Vec(basis.Location(), tilt->replacement->Location()).Dot(gp_Vec(destination))
                              / transverse.Magnitude();
            plane = gp_Pln(basis.Location().Translated(heading * offset), gp_Dir(-heading));
        } else {
            const auto heading = gp_Vec(basis.XDirection()) * std::cos(tilt->heading)
                               + gp_Vec(basis.YDirection()) * std::sin(tilt->heading);
            plane = gp_Pln(basis.Location().Translated(heading * tilt->offset), gp_Dir(-heading));
        }
        candidates.push_back(static_cast<uint32_t>(faces.FindIndex(face)));
    } else {
        if (const auto support = draftNeutral(&stock, neutralKey, faces, neutral, plane); support.code != MCG_OK) { return support; }
        candidates = draftCandidates(faces, neutral, plane);
    }
    ShapeMap selected;
    for (size_t i = 0; i < count; ++i) {
        const auto *wall = resolve(&stock, TopAbs_FACE, wallKeys[i]);
        const auto ordinal = wall ? static_cast<uint32_t>(faces.FindIndex(*wall)) : 0;
        if (!ordinal) { return status(MCG_REFERENCE_ERROR, "A selected wall face is missing or ambiguous.", MCG_INPUT_FACES, i + 1); }
        if (!std::binary_search(candidates.begin(), candidates.end(), ordinal)) {
            const auto message = "Draft wall " + std::to_string(i + 1)
                + " must be a perpendicular planar wall or an axial cylindrical wall sharing an edge with the neutral face.";
            return status(MCG_REFERENCE_ERROR, message.c_str(), MCG_INPUT_FACES, i + 1);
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
    auto result = makeResultShape(soleSolid(operation.Shape()), target.bodyKey);
    const auto invalid = status(MCG_INVALID_SHAPE, tilt ? "Tilt must keep every boundary intact. Try a smaller angle."
                                                       : "Draft must leave one closed solid with the neutral face fixed.", MCG_INPUT_AMOUNT);
    if (!allShellsClosed(result->solid)) { return invalid; }
    const double removal = before.volume - after.volume;
    if (!tilt && !(angle > 0 ? removal > 0 : removal < 0)) {
        return status(MCG_NO_MATERIAL_EFFECT, "This angle does not taper material in the specified direction.", MCG_INPUT_AMOUNT);
    }

    const auto finished = mapShapes(result->solid, TopAbs_FACE);
    ShapeMap descendants;
    if (finished.Extent() != faces.Extent()) { return invalid; }
    for (int i = 1; i <= faces.Extent(); ++i) {
        const auto &source = faces(i);
        const auto ordinal = finished.FindIndex(operation.ModifiedShape(source));
        if (!ordinal || descendants.Add(finished(ordinal)) != i) { return invalid; }
        const auto &face = TopoDS::Face(descendants(i));
        if (!tilt && source.IsSame(neutral) && !fixedDraftNeutral(neutral, face, plane)) { return invalid; }
        if (tilt && selected.Contains(source)) {
            gp_Pln end;
            if (!supportPlane(face, end) || end.Distance(plane.Location()) > tolerance) { return invalid; }
            if (tilt->replacement && !end.Contains(tilt->replacement->Location(), tolerance)) { return invalid; }
        }
        if (selected.Contains(source) && !matchesDraftWall(TopoDS::Face(source), face, pull, angle)) {
            return status(MCG_INVALID_SHAPE, "A selected wall collapsed or could not retain this angle.", MCG_INPUT_AMOUNT);
        }
    }

    mapHistory(*result, operation, {&stock});
    for (int i = 1; i <= faces.Extent(); ++i) {
        const char *source = mcg_subshape_key(&stock, MCG_FACE, static_cast<uint32_t>(i));
        if (!source) { continue; }
        const auto &face = descendants(i);
        if (tilt && tilt->replacement && selected.Contains(faces(i))) {
            publishTagKey(*result, face, static_cast<uint32_t>(finished.FindIndex(face)),
                          subshapeKey("history", "local-plane", feature), false, true);
        } else {
            publishSemanticFaceKey(*result, face,
                selected.Contains(faces(i)) ? subshapeKey("history", tilt ? "tilted-face" : "draft-wall", {feature, source}) : std::string(source));
        }
        result->referenceAliases.push_back({face, source, static_cast<uint32_t>(finished.FindIndex(face))});
    }

    if (!local.inWorldEnvelope(after)) {
        return status(MCG_INVALID_SHAPE, "The shape exceeds the modeling envelope.", MCG_INPUT_AMOUNT);
    }
    local.finishToWorld(*result, after);
    *out = result.release();
    return status();
}
}

MCGStatus mcg_draft_wall_faces(const MCGShape *target, const char *neutralKey,
                               uint32_t *ordinals, size_t capacity, size_t *count) {
    if (const auto r = initOrdinalOutput(ordinals, capacity, count, "A face count and a valid ordinal buffer are required."); r.code != MCG_OK) { return r; }
    if (!target) { return status(MCG_MISSING_INPUT, "Select a body to draft.", MCG_INPUT_TARGET); }
    return guarded([&] {
        const auto faces = mapShapes(target->solid, TopAbs_FACE);
        TopoDS_Face neutral; gp_Pln plane;
        if (const auto support = draftNeutral(target, neutralKey, faces, neutral, plane); support.code != MCG_OK) { return support; }
        auto matches = draftCandidates(faces, neutral, plane);
        matches.erase(std::remove_if(matches.begin(), matches.end(), [&](uint32_t o) { return !mcg_subshape_key(target, MCG_FACE, o); }), matches.end());
        return writeBuffer(matches, ordinals, capacity, count, "The face ordinal buffer is too small.");
    });
}

MCGStatus mcg_draft_faces(const MCGShape *target, const char *neutralKey, const char *const *wallKeys,
                         size_t count, double angle, const char *seed, MCGShape **out) {
    if (!out || !seed || !*seed) { return status(MCG_INVALID_INPUT, "A shape output and feature seed are required."); }
    *out = nullptr;
    if (!target) { return status(MCG_MISSING_INPUT, "Select a body to draft.", MCG_INPUT_TARGET); }
    if (!neutralKey || !*neutralKey) { return status(MCG_MISSING_INPUT, "Select a planar neutral face.", MCG_INPUT_SUPPORT); }
    if (!wallKeys || !count) { return status(MCG_MISSING_INPUT, "Select one or more wall faces.", MCG_INPUT_FACES); }
    if (!std::isfinite(angle) || std::abs(angle) < 1e-6 || std::abs(angle) > kPi / 6) {
        return status(MCG_INVALID_INPUT, "Enter a nonzero draft angle up to 30°.", MCG_INPUT_AMOUNT);
    }
    return guarded([&] { return draftBody(*target, neutralKey, wallKeys, count, angle, seed, out); });
}

MCGStatus mcg_extrude_tapered(const MCGCurve *curves, size_t count, MCGFrame frame, double start,
                              double distance, double draftAngle, MCGSweepMode mode, MCGSolids **out) {
    if (const auto r = initOut(out, "A solid output is required."); r.code != MCG_OK) { return r; }
    if (!curves || !count) { return status(MCG_MISSING_INPUT, "Select a profile to extrude.", MCG_INPUT_PROFILE); }
    if (!std::isfinite(draftAngle) || std::abs(draftAngle) > kPi / 6) {
        return status(MCG_INVALID_INPUT, "Enter a draft angle from −30° to 30°.", MCG_INPUT_EXTRUDE_DRAFT_ANGLE);
    }
    if (draftAngle == 0) { return extrudeProfile(curves, count, frame, start, distance, mode, out); }
    if (mode == MCG_SWEEP_THROUGH_CUT) {
        return status(MCG_INVALID_INPUT, "Draft Angle requires Fixed Depth.", MCG_INPUT_EXTRUDE_DRAFT_ANGLE);
    }
    if (!std::isfinite(distance) || std::abs(distance) < 0.001 || std::abs(distance) > kEnvelopeLimit) {
        return status(MCG_INVALID_INPUT, "Enter a valid extrusion distance.", MCG_INPUT_AMOUNT);
    }
    return guarded([&] {
        const auto profile = taperedProfile(curves, count);
        if (!profile) {
            return status(MCG_UNSUPPORTED_TOPOLOGY,
                          "Draft Angle requires one circle, rounded rectangle or convex polygon with 3 to 16 sides.", MCG_INPUT_PROFILE);
        }
        const double depth = std::abs(distance), inset = depth * std::tan(draftAngle);
        if (profile->outline == TaperedOutline::roundedRectangle && !loftOpeningFits(profile->cornerRadius - inset)) {
            return status(MCG_INVALID_SHAPE, "The draft angle collapses the end corner radius. Reduce the angle or depth.",
                          MCG_INPUT_EXTRUDE_DRAFT_ANGLE);
        }
        if (!profile->fits(inset)) {
            return status(MCG_INVALID_SHAPE, "The draft angle collapses the end profile. Reduce the angle or depth.",
                          MCG_INPUT_EXTRUDE_DRAFT_ANGLE);
        }
        MCGSolids *straight = nullptr;
        const auto result = extrudeProfile(curves, count, frame, start, distance, mode, &straight);
        std::unique_ptr<MCGSolids> solids(straight);
        if (result.code != MCG_OK) { return result; }
        // Wall displacement below OCCT's linear resolution has no observable taper.
        if (std::abs(inset) > Precision::Confusion()) {
            auto &tool = *solids->shapes.front();
            const auto tapered = taperExtrudedSolid(tool, *profile, depth, inset, draftAngle,
                                                     sweepCoordinateLimit(mode));
            if (tapered.code != MCG_OK) { return tapered; }
            tool.isTaperedSweepTool = mode != MCG_SWEEP_NEW_BODY;
        }
        *out = solids.release();
        return status();
    });
}

namespace {
constexpr uint32_t maximumPatternPositions = 100;
constexpr size_t maximumPatternTools = 256;
std::string circularPositionKey(uint32_t position) { return "circular:" + std::to_string(position); }
struct ProfilePlacement { TopLoc_Location location; std::string key; };

bool sameSketchFrame(const MCGFrame &frame, const MCGFrame &other) {
    const auto samePoint = [](MCGPoint a, MCGPoint b) { return a.x == b.x && a.y == b.y && a.z == b.z; };
    return samePoint(frame.origin, other.origin) && samePoint(frame.x, other.x) && samePoint(frame.y, other.y);
}

bool isCoincidentRoundCopy(const MCGShape &source, const MCGCutCircle *circle) {
    const auto &round = source.roundExtrusion;
    return circle && round && sameSketchFrame(round->frame, circle->sketchFrame)
        && round->center.x == circle->sketchCenter.x && round->center.y == circle->sketchCenter.y;
}

std::string patternPositionKey(const std::string &source, const std::string &position) {
    return subshapeKey("pattern", "position", {source, position});
}

std::string joinedCopyScope(std::string_view key, bool pattern) {
    return std::string(pattern ? "joined-pattern/" : "mirror/").append(key);
}

MCGShape placePatternProfile(const MCGShape &source, const TopLoc_Location &location, const std::string &key) {
    MCGShape copy{source.solid.Moved(location)};
    copy.cutSideFaces = source.cutSideFaces;
    copy.taperWallFaceKeys = source.taperWallFaceKeys;
    copy.isTaperedSweepTool = source.isTaperedSweepTool;
    const auto placeTags = [&](const std::vector<ShapeTag> &tags, std::vector<ShapeTag> &result) {
        result.reserve(tags.size());
        for (const auto &tag : tags) {
            auto name = key.empty() ? tag.key : patternPositionKey(tag.key, key);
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
    const auto coverage = std::abs(circle.sweep) == kTwoPi
        ? circle.sweep * (circle.positions - 1) / circle.positions : circle.sweep;
    // A shared seam oblique to the chord avoids placing the periodic boundaries
    // at the intersection of nearly coincident round faces.
    const auto angle = radialAngle + coverage / 2 + std::copysign(3 * kPi / 4, circle.sweep) + seamOffset;
    gp_Trsf orientation;
    orientation.SetRotation(gp_Ax1(center, normal), angle);
    return {center, orientation};
}

RoundCutterSeam roundExtrusionSeam(const MCGShape::RoundExtrusion &round, const MCGCutCircle &circle) {
    const auto &[center, frame] = round;
    const gp_Ax3 basis = frameAx3(frame);
    const auto worldCenter = basis.Location().Translated(gp_Vec(basis.XDirection()) * center.x
                                                        + gp_Vec(basis.YDirection()) * center.y);
    const auto radialAngle = std::atan2(center.y - circle.sketchCenter.y, center.x - circle.sketchCenter.x);
    return reorientRoundCutter(worldCenter, basis.Direction(), radialAngle, circle);
}

std::optional<RoundCutterSeam> roundHoleSeam(const MCGFrame &frame, const MCGCutCircle &circle, double seamOffset = 0) {
    const gp_Vec x = toVec(frame.x), y = toVec(frame.y);
    const gp_Dir patternNormal(circle.normal.x, circle.normal.y, circle.normal.z);
    if (!gp_Dir(x.Crossed(y)).IsParallel(patternNormal, Precision::Angular())) { return std::nullopt; }
    // The Hole tool frame starts at its center and can use the opposite normal
    // from its layout frame. Measure the angle in the pattern's rotation sense.
    const gp_Ax3 basis(toPnt(frame.origin), patternNormal, gp_Dir(x));
    const gp_Vec radial(toPnt(circle.center), basis.Location());
    const auto radialAngle = std::atan2(radial.Dot(gp_Vec(basis.YDirection())), radial.Dot(gp_Vec(basis.XDirection())));
    return reorientRoundCutter(basis.Location(), patternNormal, radialAngle, circle, seamOffset);
}

bool holeCopiesNearIntersectionTolerance(const RoundCutterSeam &seam, const MCGCutCircle &circle) {
    const gp_Vec radial(toPnt(circle.center), seam.center);
    const gp_Dir axis(circle.normal.x, circle.normal.y, circle.normal.z);
    const double radius = radial.Crossed(gp_Vec(axis)).Magnitude();
    const double sweep = std::abs(circle.sweep);
    const double pitch = sweep == kTwoPi ? sweep / circle.positions
        : std::min(sweep / (circle.positions - 1), kTwoPi - sweep);
    const double spacing = 2 * radius * std::sin(pitch / 2);
    // The face intersector can merge periodic boundaries within 10 times the
    // linear confusion tolerance. Include roundoff from calculating the pitch.
    const double limit = 10 * Precision::Confusion() + scaledRoundoff(8, radius);
    return spacing > 0 && spacing <= limit;
}

Strings coincidentPatternSources(const std::string &sourceKey, uint32_t positions) {
    Strings sources{sourceKey};
    for (uint32_t position = 1; position < positions; ++position) {
        sources.insert(subshapeKey("pattern", "position", {sourceKey, circularPositionKey(position)}));
    }
    return sources;
}

void markCoincidentDiagnostics(MCGShape &shape, uint32_t positions) {
    shape.cutPatternDiagnostics.assign(positions, MCG_CUT_POSITION_COINCIDENT);
    shape.cutPatternDiagnostics.front() = MCG_CUT_POSITION_UNCLASSIFIED;
}

void aliasCoincidentCutCaps(MCGShape &result, const std::vector<const MCGShape *> &tools, uint32_t positions) {
    const auto faces = mapShapes(result.solid, TopAbs_FACE);
    std::vector<ShapeTag> additions;
    for (const auto *tool : tools) {
        for (const auto cap : tool->sweepCapTags) {
            if (!cap) { continue; }
            const auto &sourceKey = tool->tags[cap - 1].key;
            const auto *retained = resolve(&result, TopAbs_FACE, subshapeKey("history", "retained", sourceKey).c_str());
            const auto *modified = resolve(&result, TopAbs_FACE, subshapeKey("history", "modified", sourceKey).c_str());
            if (retained && modified && !retained->IsSame(*modified)) { continue; }
            const auto *face = retained ? retained : modified;
            const auto ordinal = face ? faces.FindIndex(*face) : 0;
            if (!ordinal) { continue; }
            // The old Boolean split the periodic wall at each copied seam, but
            // shared the intact circular cap between the coincident cutters.
            additions.push_back({*face, subshapeKey("history", "modified", coincidentPatternSources(sourceKey, positions)),
                                 static_cast<uint32_t>(ordinal)});
        }
    }
    appendAliases(result, additions);
}

bool sameCircle(const gp_Circ &first, const gp_Circ &second) {
    const double roundoff = scaledRoundoff(64,
        std::max({1.0, first.Radius(), second.Radius(), first.Location().XYZ().Modulus(), second.Location().XYZ().Modulus()}));
    return first.Location().Distance(second.Location()) <= roundoff && std::abs(first.Radius() - second.Radius()) <= roundoff
        && first.Axis().IsParallel(second.Axis(), Precision::Angular());
}

std::optional<gp_Circ> completeCircle(const TopoDS_Edge &edge) {
    if (!BRep_Tool::IsClosed(edge) || !isGeometricEdge(edge)) { return std::nullopt; }
    const BRepAdaptor_Curve curve(edge);
    if (curve.GetType() != GeomAbs_Circle
        || std::abs(curve.LastParameter() - curve.FirstParameter() - kTwoPi) > Precision::Angular()) {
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
    const auto wires = mapShapes(face, TopAbs_WIRE);
    if (wires.Extent() != 1 || !BRep_Tool::IsClosed(wires(1))) { return std::nullopt; }
    const auto edges = mapShapes(wires(1), TopAbs_EDGE);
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
    const auto inputShapes = mapShapes(target.solid, type), originalShapes = mapShapes(original.solid, type),
               filteredShapes = mapShapes(filtered.solid, type);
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
    std::vector<ShapeTag> additions;
    std::unordered_set<std::string_view> addedKeys;
    forEachTag(original, [&](const ShapeTag &tag) {
        if (tag.shape.ShapeType() != type || tag.ordinal >= equivalent.size() || !equivalent[tag.ordinal]
            || addedKeys.count(tag.key) || resolve(&filtered, type, tag.key.c_str())) { return; }
        const auto *prior = resolve(&original, type, tag.key.c_str());
        if (!prior || !prior->IsSame(tag.shape)) { return; }
        const auto ordinal = equivalent[tag.ordinal];
        addedKeys.insert(tag.key);
        additions.push_back({filteredShapes(static_cast<int>(ordinal)), tag.key, ordinal});
    }, type == TopAbs_FACE);
    appendAliases(filtered, additions);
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
                const int slot = shapeSlot(tag.shape.ShapeType());
                if (slot < 0) { continue; }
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
        cutter.invalidateLookupCache();
        cutter.cutSideFaces.clear();
        collectCutSideFaces(cutter);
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
    MCGProperties before{};
    if (const auto check = oneValidSolid(*target, before); check.code != MCG_OK) { return check; }
    const auto attempt = [&](const std::vector<std::optional<RoundCutterSeam>> &seams, MCGShape **result) {
        std::vector<MCGShape> placed; placed.reserve(positions * count);
        std::vector<const MCGShape *> cutterPointers; cutterPointers.reserve(positions * count);
        std::vector<uint32_t> cutterPositions; cutterPositions.reserve(positions * count);
        for (uint32_t position = 0; position < positions; ++position) {
            if (omitted[position]) { continue; }
            const auto placement = position == 0 && !keyedPlacement ? ProfilePlacement{} : place(position);
            for (size_t seed = 0; seed < count; ++seed) {
                if (position != 0 && coincides[seed]) { continue; }
                cutterPositions.push_back(coincides[seed] ? positions : position);
                const auto *seam = !seams.empty() && seams[seed] ? &*seams[seed] : nullptr;
                if (position == 0 && !keyedPlacement && !seam && !termination) {
                    cutterPointers.push_back(tools[seed]); continue;
                }
                const auto location = seam ? seam->placedAt(placement.location) : placement.location;
                placed.push_back(placePatternProfile(*tools[seed], location, placement.key));
                if (termination) {
                    if (const auto check = trimHoleTool(placed.back(), *termination, position + 1); check.code != MCG_OK) { return check; }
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
                                                          coincident.size() == count ? nullptr : &evidence, &before);
        std::unique_ptr<MCGShape> proposed(initial);
        if (report.code != MCG_OK) { return report; }
        if (!redundant.empty()) {
            // A cutter that removes no stock can still appear in OCCT's shape
            // history for existing faces. Repeat without it to keep those stock
            // references and periodic seams independent of the missed copy.
            std::vector<const MCGShape *> effectiveCutters;
            std::vector<uint32_t> effectivePositions;
            for (size_t i = 0; i < cutterPointers.size(); ++i) {
                if (std::find(redundant.begin(), redundant.end(), i) == redundant.end()) {
                    effectiveCutters.push_back(cutterPointers[i]); effectivePositions.push_back(cutterPositions[i]);
                }
            }
            if (!effectiveCutters.empty()) {
                MCGShape *filtered = nullptr;
                StockDescendants filteredHistory;
                const CutPositionInputs filteredEvidence{positions, effectivePositions, nullptr, &filteredHistory};
                const auto filteredReport = booleanResult<BRepAlgoAPI_Cut>(target, effectiveCutters.data(), effectiveCutters.size(),
                                                                           &filtered, &filteredEvidence, &before);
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
            if (!coincides[seed] && tool.roundExtrusion && sameSketchFrame(tool.roundExtrusion->frame, circle->sketchFrame)) {
                sharedSeams[seed] = roundExtrusionSeam(*tool.roundExtrusion, *circle);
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
    if (report.code != MCG_OK && std::any_of(sharedSeams.begin(), sharedSeams.end(), [](const auto &s) { return s.has_value(); })) {
        if (const auto recovered = attempt(preferSharedSeams ? originalSeams : sharedSeams, &cut);
            recovered.code == MCG_OK || preferSharedSeams) { report = recovered; }
    }
    if (report.code != MCG_OK && preferSharedSeams) {
        // Near the intersection tolerance, move the common seams away from the
        // first oblique direction if both previous placements failed.
        for (size_t seed = 0; seed < count; ++seed) {
            const auto &frame = tools[seed]->holeAxisFrame;
            auto &seam = sharedSeams[seed];
            if (frame && seam && holeCopiesNearIntersectionTolerance(*seam, *circle)) {
                seam = roundHoleSeam(*frame, *circle, std::copysign(kTwoPi / 16, -circle->sweep));
            }
        }
        if (const auto recovered = attempt(sharedSeams, &cut); recovered.code == MCG_OK) { report = recovered; }
    }
    if (report.code == MCG_OK) {
        std::unique_ptr<MCGShape> result(cut);
        if (!coincident.empty()) { aliasCoincidentCutCaps(*result, coincident, positions); }
        if (coincident.size() == count) { markCoincidentDiagnostics(*result, positions); }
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
        const auto step = current ? booleanResult<BRepAlgoAPI_Fuse, BooleanPolicy::continuingPattern>(current.get(), &profile, 1, &joined)
                                  : booleanResult<BRepAlgoAPI_Fuse>(target, &profile, 1, &joined);
        if (step.code != MCG_OK) { return step; }
        current.reset(joined);
    }
    MCGProperties before{}, after{};
    if (const auto check = oneValidSolid(*target, before); check.code != MCG_OK) { return check; }
    if (const auto check = oneValidSolid(*current, after); check.code != MCG_OK) { return check; }
    if (const auto addition = checkPatternAddition(before, after); addition.code != MCG_OK) { return addition; }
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
        std::vector<MCGShape> placed; placed.reserve(positions * count);
        std::vector<const MCGShape *> profiles; profiles.reserve(positions * count);
        for (uint32_t position = 0; position < positions; ++position) {
            const auto placement = position == 0 ? ProfilePlacement{} : place(position);
            for (size_t seed = 0; seed < count; ++seed) {
                if (position != 0 && coincides[seed]) { continue; }
                const auto *seam = shiftSeams && seams[seed] ? &*seams[seed] : nullptr;
                if (position == 0 && !seam) { profiles.push_back(tools[seed]); }
                else {
                    placed.push_back(placePatternProfile(*tools[seed], seam ? seam->placedAt(placement.location) : placement.location, placement.key));
                    profiles.push_back(&placed.back());
                }
            }
        }
        return sequential ? joinPatternInOrder(target, profiles, out)
            : booleanResult<BRepAlgoAPI_Fuse, BooleanPolicy::addingPattern>(target, profiles.data(), profiles.size(), out);
    };
    const auto report = fuse(false);
    if (report.code != MCG_OK && canShiftSeams) {
        if (const auto r = fuse(true); r.code == MCG_OK) { return r; }
        if (const auto r = fuse(false, true); r.code == MCG_OK) { return r; }
        if (const auto r = fuse(true, true); r.code == MCG_OK) { return r; }
    }
    return report;
}

template <typename Apply>
MCGStatus gridPositions(MCGCutGrid grid, Apply apply) {
    if (grid.columns == 0 || grid.rows == 0 || grid.columns > maximumPatternPositions || grid.rows > maximumPatternPositions) {
        return status(MCG_INVALID_INPUT, "Enter valid row and column counts.");
    }
    return guarded([&] {
        const gp_Vec column = toVec(grid.columnStep), row = toVec(grid.rowStep);
        const auto validStep = [](double len, uint32_t copies) {
            return copies == 1 ? len == 0 : len >= 0.001 - 1e-12 && len <= kEnvelopeLimit + 1e-8;
        };
        if (!validStep(column.Magnitude(), grid.columns) || !validStep(row.Magnitude(), grid.rows)) {
            return status(MCG_INVALID_INPUT, "Enter a valid pattern spacing on each repeated axis.");
        }
        const auto place = [&](uint32_t position) {
            const uint32_t x = position % grid.columns, y = position / grid.columns;
            return ProfilePlacement{translationLocation(column * x + row * y), std::to_string(x) + ":" + std::to_string(y)};
        };
        return apply(grid.columns * grid.rows, place);
    });
}

template <typename Apply>
MCGStatus circularPositions(MCGCutCircle circle, Apply apply) {
    if (circle.positions < 2 || circle.positions > maximumPatternPositions) {
        return status(MCG_INVALID_INPUT, "Enter between 2 and 100 circular pattern positions.");
    }
    const double sweepMagnitude = std::abs(circle.sweep);
    if (!std::isfinite(sweepMagnitude) || sweepMagnitude < 1e-6 || sweepMagnitude > kTwoPi || !isFinite(circle.center)) {
        return status(MCG_INVALID_INPUT, "Enter a valid center and sweep for the circular pattern.");
    }
    const bool fullTurn = sweepMagnitude == kTwoPi;
    const double step = circle.sweep / (fullTurn ? circle.positions : circle.positions - 1);
    return guarded([&] {
        const gp_Vec normal = toVec(circle.normal);
        if (!std::isfinite(normal.Magnitude()) || normal.Magnitude() < 1e-8) {
            return status(MCG_INVALID_INPUT, "The sketch does not define a pattern axis.");
        }
        const gp_Ax1 axis(toPnt(circle.center), gp_Dir(normal));
        const auto place = [&](uint32_t position) {
            gp_Trsf transform;
            transform.SetRotation(axis, !fullTurn && position == circle.positions - 1 ? circle.sweep : step * position);
            return ProfilePlacement{TopLoc_Location(transform), circularPositionKey(position)};
        };
        return apply(circle.positions, place);
    });
}

template <typename Apply>
MCGStatus holeLayoutPositions(const MCGHolePlacement *positions, size_t count, MCGFrame frame, Apply apply,
                              bool allowsCoincident = false) {
    if (!positions || count < 1 || count > maximumPatternPositions) {
        return status(MCG_INVALID_INPUT, "Select from 1 to 100 sketch centers.", MCG_INPUT_PROFILE);
    }
    return guarded([&] {
        SketchPlaneGeometry section;
        if (!readSketchPlane(section, frame)) { return status(MCG_INVALID_INPUT, "Choose a valid hole entry face.", MCG_INPUT_SUPPORT); }
        std::vector<ProfilePlacement> placements; placements.reserve(count);
        Strings keys;
        for (size_t i = 0; i < count; ++i) {
            const auto &position = positions[i];
            if (!position.key || !*position.key || !keys.insert(position.key).second) {
                return status(MCG_INVALID_INPUT, "Choose a distinct sketch curve for each center.", MCG_INPUT_PROFILE, i + 1);
            }
            const gp_Vec shift = toVec(position.offset);
            if (!isFinite(position.offset) || !inEnvelope(position.offset, 200000 + tolerance)
                || (!i && shift.SquareMagnitude() != 0) || std::abs(shift.Dot(section.normal)) > tolerance) {
                return status(MCG_INVALID_INPUT, "Place each sketch center in the hole entry plane.", MCG_INPUT_PROFILE, i + 1);
            }
            if (std::any_of(placements.cbegin(), placements.cend(), [&](const ProfilePlacement &other) {
                const auto distance = (shift - gp_Vec(other.location.Transformation().TranslationPart())).SquareMagnitude();
                return distance <= tolerance * tolerance && (!allowsCoincident || distance != 0);
            })) { return status(MCG_INVALID_INPUT, "Select centers at different locations.", MCG_INPUT_PROFILE, i + 1); }
            placements.push_back({translationLocation(shift), "sketch-center:" + std::string(position.key)});
        }
        return apply(static_cast<uint32_t>(count), [&](uint32_t index) { return placements[index]; });
    });
}

template <bool joining>
MCGStatus sweepGrid(const MCGShape *target, const MCGShape *const *tools, size_t count, MCGCutGrid grid,
                    MCGShape **out, const uint32_t *omissions = nullptr, size_t omissionCount = 0) {
    if (const auto r = initOut(out); r.code != MCG_OK) { return r; }
    return gridPositions(grid, [&](uint32_t positions, auto place) {
        if constexpr (joining) { return joinPattern(target, tools, count, positions, place, out); }
        else { return cutPattern(target, tools, count, positions, place, out, nullptr, omissions, omissionCount); }
    });
}

template <bool joining>
MCGStatus sweepCircle(const MCGShape *target, const MCGShape *const *tools, size_t count, MCGCutCircle circle,
                      MCGShape **out, const uint32_t *omissions = nullptr, size_t omissionCount = 0) {
    if (const auto r = initOut(out); r.code != MCG_OK) { return r; }
    return circularPositions(circle, [&](uint32_t positions, auto place) {
        if constexpr (joining) { return joinPattern(target, tools, count, positions, place, out, &circle); }
        else { return cutPattern(target, tools, count, positions, place, out, &circle, omissions, omissionCount); }
    });
}

struct TerminatedExtrusion { const MCGCurve *curves; size_t count; MCGFrame frame; MCGPlane end; double direction; MCGSweepMode mode; };

MCGFrame placeSketchFrame(const MCGFrame &frame, const TopLoc_Location &location) {
    const auto &transform = location.Transformation();
    return {toPoint(toPnt(frame.origin).Transformed(transform)),
            toPoint(toVec(frame.x).Transformed(transform)), toPoint(toVec(frame.y).Transformed(transform))};
}

void prefixStatusMessage(MCGStatus &report, const std::string &prefix) {
    const auto detail = prefix + ": " + report.message;
    std::snprintf(report.message, sizeof(report.message), "%s", detail.c_str());
}

template <bool keyedPlacement = false, typename Place, typename Label>
MCGStatus cutHoleToPlane(const MCGShape *target, MCGFrame frame, MCGHoleTool hole, MCGPlane end,
                         const char *seed, uint32_t positions, Place place, Label label, MCGShape **out,
                         const MCGCutCircle *circle = nullptr, bool coincident = false,
                         const uint32_t *omissions = nullptr, size_t omissionCount = 0) {
    if (const auto r = initOut(out, "A shape output is required."); r.code != MCG_OK) { return r; }
    if (!target) { return status(MCG_MISSING_INPUT, "Select a target body.", MCG_INPUT_TARGET); }
    if (positions < 1 || positions > maximumPatternPositions) { return status(MCG_INVALID_INPUT, "Use at most 100 hole positions."); }
    PatternOmissions omitted{};
    if (const auto omit = readPatternOmissions(positions, omissions, omissionCount, omitted); omit.code != MCG_OK) { return omit; }
    gp_Pnt endOrigin; gp_Dir endNormal;
    if (!parseOriginNormal(end.origin, end.normal, endOrigin, endNormal)) {
        return status(MCG_INVALID_INPUT, "Choose a valid planar end face.", MCG_INPUT_HOLE_END_FACE);
    }
    const auto annotate = [&](MCGStatus report) {
        if ((positions > 1 || keyedPlacement) && report.input == MCG_INPUT_HOLE_END_FACE
            && report.inputNumber > 0 && report.inputNumber <= positions) {
            prefixStatusMessage(report, label(static_cast<uint32_t>(report.inputNumber - 1)));
        }
        return report;
    };
    return guarded([&] {
        SketchPlaneGeometry section;
        if (!readSketchPlane(section, frame)) { return status(MCG_INVALID_INPUT, "Choose a valid hole placement face.", MCG_INPUT_SUPPORT); }
        const auto mouth = section.pointAt(hole.center);
        const gp_Vec inward = -section.normal;
        const gp_Pln plane(endOrigin, endNormal);
        const gp_Vec planeNormal(plane.Axis().Direction());
        const double incidence = inward.Dot(planeNormal);
        if (std::abs(incidence) <= 1e-9) {
            return status(MCG_INVALID_INPUT, "Choose a face that the hole direction reaches.", MCG_INPUT_HOLE_END_FACE);
        }
        const double gradient = inward.CrossMagnitude(planeNormal) / std::abs(incidence);
        const bool parallel = gradient <= 1e-12, standard = hole.entrance == MCG_HOLE_STANDARD;
        const bool counterbore = hole.entrance == MCG_HOLE_COUNTERBORE;
        const auto shaft = hole.diameter / 2, entrance = standard ? shaft : hole.entranceDiameter / 2;
        const auto seedDepth = gp_Vec(mouth, plane.Location()).Dot(planeNormal) / incidence;
        double farthest = 0;
        for (uint32_t position = 0; position < positions; ++position) {
            if (omitted[position] || (position && coincident)) { continue; }
            const auto center = position ? mouth.Transformed(place(position).location.Transformation()) : mouth;
            const auto depth = gp_Vec(center, plane.Location()).Dot(planeNormal) / incidence;
            if (depth - entrance * gradient < 0.001) {
                return annotate(status(MCG_INVALID_INPUT, "The end face must lie ahead of the entire hole opening.", MCG_INPUT_HOLE_END_FACE, position + 1));
            }
            // Preserve the entire annular shoulder, then measure shaft depth
            // at the shaft radius where that material actually exists.
            if (counterbore && depth - entrance * gradient < hole.entranceDepth) {
                return annotate(status(MCG_INVALID_INPUT, "The end face would clip the counterbore shoulder.", MCG_INPUT_HOLE_END_FACE, position + 1));
            }
            if (!standard && depth - shaft * gradient < hole.entranceDepth + 0.001) {
                return annotate(status(MCG_INVALID_INPUT, "The end face must leave at least 0.001 mm of shaft past the entrance.", MCG_INPUT_HOLE_END_FACE, position + 1));
            }
            const auto maxTravel = depth + shaft * gradient;
            if (maxTravel > kEnvelopeLimit) {
                return annotate(status(MCG_INVALID_INPUT, "The end face exceeds 100,000 mm of hole travel.", MCG_INPUT_HOLE_END_FACE, position + 1));
            }
            farthest = std::max(farthest, maxTravel);
        }
        hole.length = parallel ? seedDepth : farthest + 0.01;
        MCGShape *raw = nullptr;
        const auto check = mcg_make_hole_tool(frame, hole, seed, &raw);
        std::unique_ptr<MCGShape> tool(raw);
        if (check.code != MCG_OK) { return check; }
        const HoleTermination termination{plane, mouth, inward, hole.length};
        const auto *cutter = tool.get();
        if ((positions == 1 && !keyedPlacement) || coincident) {
            if (!parallel) {
                if (const auto trim = trimHoleTool(*tool, termination, 1); trim.code != MCG_OK) { return annotate(trim); }
            }
            return coincident ? mcg_cut_coincident_hole(target, cutter, positions, out) : mcg_cut(target, &cutter, 1, out);
        }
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
        if (report.input == MCG_INPUT_SUPPORT) { prefixStatusMessage(report, label(position)); }
        return report;
    };

    std::unique_ptr<MCGSolids> seeds;
    if (const auto seedReport = sweepAt({}, 0, seeds); seedReport.code != MCG_OK) { return seedReport; }
    const size_t count = seeds->shapes.size();
    if (count > maximumPatternTools / positions) { return budget; }

    std::vector<bool> coincides(count);
    std::vector<const MCGShape *> coincident;
    for (size_t seed = 0; seed < count; ++seed) {
        if (const auto *tool = seeds->shapes[seed].get(); isCoincidentRoundCopy(*tool, circle)) {
            coincides[seed] = true; coincident.push_back(tool);
        }
    }
    const bool joining = sweep.mode == MCG_SWEEP_JOIN;
    if (coincident.size() == count) {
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
            if (const auto r = sweepAt(seam->placedAt({}), 0, shiftedSeed); r.code != MCG_OK) { return r; }
            start = shiftedSeed.get();
        }
        std::vector<MCGShape> placed; placed.reserve(positions * count);
        std::vector<const MCGShape *> tools; tools.reserve(positions * count);
        std::vector<uint32_t> cutterPositions; cutterPositions.reserve(positions * count);
        for (size_t seed = 0; seed < count; ++seed) {
            tools.push_back(start->shapes[seed].get());
            cutterPositions.push_back(coincides[seed] ? positions : 0);
        }
        for (uint32_t position = 1; position < positions; ++position) {
            const auto pose = place(position);
            std::unique_ptr<MCGSolids> group;
            if (const auto r = sweepAt(shiftSeam ? seam->placedAt(pose.location) : pose.location, position, group);
                r.code != MCG_OK) { return r; }
            if (group->shapes.size() != count) {
                return status(MCG_INVALID_SHAPE, "OCCT returned different profiles at a pattern position.", MCG_INPUT_PROFILE);
            }
            for (size_t seed = 0; seed < count; ++seed) {
                if (coincides[seed]) { continue; }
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
        if (const auto recovered = combine(true); recovered.code == MCG_OK) { return recovered; }
    }
    return report;
}
std::string gridPositionLabel(uint32_t columns, uint32_t position) {
    return "Column " + std::to_string(position % columns + 1) + ", Row " + std::to_string(position / columns + 1);
}
std::string instancePositionLabel(uint32_t position) { return "Instance " + std::to_string(position + 1); }

struct CutProofTool {
    TopoDS_Shape solid;
    Bnd_Box bounds;
};

template <typename Place>
MCGStatus profileCutOverlapVolumes(const MCGShape *const *targets, size_t targetCount,
                                   const MCGShape *const *tools, size_t toolCount,
                                   uint32_t positions, Place place, const MCGCutCircle *circle,
                                   const occ::handle<CancelProgress> &progress, double *volumes) {
    constexpr ScopedBooleanPolicy policy{"Capture Intersecting Targets was canceled.", false};
    if (positions > 1 && (positions > maximumPatternPositions || toolCount > maximumPatternTools / positions)) {
        return status(MCG_INVALID_INPUT, "Reduce the pattern to at most 100 positions and 256 cut profiles.");
    }

    const double toolEnvelope = sweepCoordinateLimit(MCG_SWEEP_THROUGH_CUT);
    std::vector<bool> coincides(toolCount);
    for (size_t seed = 0; seed < toolCount; ++seed) {
        if (isCancelled(progress)) { return status(MCG_CANCELLED, policy.canceled); }
        if (!tools[seed]) { return status(MCG_MISSING_INPUT, "A cutter profile is missing.", MCG_INPUT_PROFILE, seed + 1); }
        MCGProperties measured{};
        if (const auto check = oneValidSolid(tools[seed]->solid, measured, toolEnvelope); check.code != MCG_OK) {
            return status(check.code, check.message, MCG_INPUT_PROFILE, seed + 1);
        }
        coincides[seed] = isCoincidentRoundCopy(*tools[seed], circle);
    }

    ShapeMap uniqueTools;
    std::vector<CutProofTool> placed;
    for (uint32_t position = 0; position < positions; ++position) {
        const auto placement = position == 0 ? ProfilePlacement{} : place(position);
        for (size_t seed = 0; seed < toolCount; ++seed) {
            if (isCancelled(progress)) { return status(MCG_CANCELLED, policy.canceled); }
            if (position && coincides[seed]) { continue; }
            const auto solid = tools[seed]->solid.Moved(placement.location);
            if (uniqueTools.Contains(solid)) { continue; }
            uniqueTools.Add(solid);
            const auto bounds = boundedBox(solid);
            if (!bounds || !inEnvelope(toPoint(bounds->CornerMin()), toolEnvelope)
                || !inEnvelope(toPoint(bounds->CornerMax()), toolEnvelope)) {
                return status(MCG_INVALID_SHAPE, "A placed cutter exceeds the transient geometry envelope.", MCG_INPUT_PROFILE, seed + 1);
            }
            placed.push_back({solid, *bounds});
        }
    }

    std::vector<double> proved(targetCount, 0);
    for (size_t index = 0; index < targetCount; ++index) {
        if (isCancelled(progress)) { return status(MCG_CANCELLED, policy.canceled); }
        const auto *target = targets[index];
        if (!target) { return status(MCG_MISSING_INPUT, "A candidate target body is missing.", MCG_INPUT_TARGET, index + 1); }
        MCGProperties stock{};
        if (const auto check = oneValidSolid(*target, stock); check.code != MCG_OK) {
            return status(check.code, check.message, MCG_INPUT_TARGET, index + 1);
        }
        const auto stockBounds = boxFromProperties(stock);
        const auto local = localCenterLocation(stock);
        NCollection_List<TopoDS_Shape> arguments, profiles;
        for (const auto &tool : placed) {
            if (isCancelled(progress)) { return status(MCG_CANCELLED, policy.canceled); }
            if (!stockBounds.IsOut(tool.bounds)) { profiles.Append(placeLocalCopy(tool.solid, local)); }
        }
        if (profiles.IsEmpty()) { continue; }
        arguments.Append(placeLocalCopy(target->solid, local));
        // Common intersects the two operand groups. Tools in the same group
        // contribute their union, so intersecting cutter copies count only once.
        double sharedVolume = 0;
        if (const auto check = measureScopedOverlap(arguments, profiles, progress, MCG_INPUT_TARGET, index + 1,
                                                    "OCCT could not prove the cutter overlap.", policy, sharedVolume);
            check.code != MCG_OK) { return check; }
        const double minimum = std::max(1e-6, stock.volume * 1e-9);
        if (sharedVolume - stock.volume > std::max(minimum, stock.volume * 1e-7)) {
            return status(MCG_INVALID_SHAPE, "The proved overlap exceeds the target volume.", MCG_INPUT_TARGET, index + 1);
        }
        if (sharedVolume > minimum) { proved[index] = sharedVolume; }
    }
    if (isCancelled(progress)) { return status(MCG_CANCELLED, policy.canceled); }
    std::copy(proved.begin(), proved.end(), volumes);
    return status();
}

void aliasGroupedJoinFaces(MCGShape &output, BRepAlgoAPI_Fuse &operation, const std::vector<const MCGShape *> &inputs) {
    const auto result = maps(output.solid);
    const auto &faces = result[MCG_FACE];
    const auto current = uniqueKeyOrdinals(output, result);
    std::vector<size_t> sourceCount(static_cast<size_t>(faces.Extent()) + 1);
    std::map<std::string, int> destinations;
    for (const auto *input : inputs) {
        const auto original = maps(input->solid);
        const auto &source = original[MCG_FACE];
        const auto names = uniqueKeyOrdinals(*input, original);
        std::vector<int> faceDestinations(static_cast<size_t>(source.Extent()) + 1);
        for (int ordinal = 1; ordinal <= source.Extent(); ++ordinal) {
            const auto &face = source(ordinal);
            std::set<int> images;
            if (const auto kept = faces.FindIndex(face)) { images.insert(kept); }
            for (const auto &image : operation.Modified(face)) {
                if (const auto changed = faces.FindIndex(image)) { images.insert(changed); }
            }
            if (images.size() == 1) { faceDestinations[ordinal] = *images.begin(); }
            for (const auto &image : operation.Generated(face)) {
                if (const auto generated = faces.FindIndex(image)) { images.insert(generated); }
            }
            for (const auto image : images) { ++sourceCount[image]; }
        }
        for (const auto &[key, ordinal] : names[MCG_FACE]) {
            // Never pick an owner for a key present on more than one original solid.
            const auto [entry, inserted] = destinations.try_emplace(key, faceDestinations[ordinal]);
            if (!inserted) { entry->second = 0; }
        }
    }
    AliasPublisher aliases(output, true, TopAbs_FACE);
    for (const auto &[key, destination] : destinations) {
        if (destination && sourceCount[destination] == 1 && !current[MCG_FACE].count(key)) {
            aliases.publish(faces(destination), destination, key);
        }
    }
    output.invalidateLookupCache();
}

constexpr ScopedBooleanPolicy profileJoinBoolean{"Join was canceled.", false};
constexpr ScopedBooleanPolicy groupedHoleBoolean{"Hole was canceled.", true};
constexpr ScopedBooleanPolicy featureRepeatBoolean{"Repeat Feature was canceled.", false};

bool localBoundsInWorldEnvelope(MCGProperties &measured, const TopLoc_Location &toWorld) {
    const auto worldPoint = [&](MCGPoint p) { return toPoint(toPnt(p).Transformed(toWorld.Transformation())); };
    measured.minimum = worldPoint(measured.minimum);
    measured.maximum = worldPoint(measured.maximum);
    return inEnvelope(measured.minimum) && inEnvelope(measured.maximum);
}

void finishLocalBooleanPlacement(MCGShape &result, const MCGProperties &after, const TopLoc_Location &toWorld) {
    if (!toWorld.IsIdentity()) { relocateBooleanGeometry(result, toWorld); }
    else { result.remember(after); }
}

MCGStatus joinProfileStocks(const MCGShape *const *stocks, size_t stockCount,
                            const std::vector<const MCGShape *> &profiles,
                            const occ::handle<CancelProgress> &progress, MCGShape **out, double *addedVolume) {
    Bnd_Box bounds;
    double stockVolume = 0, largestStockVolume = 0, toolVolume = 0, largestToolVolume = 0;
    std::vector<const MCGShape *> ordered(stocks, stocks + stockCount);
    ordered.insert(ordered.end(), profiles.begin(), profiles.end());
    for (size_t index = 0; index < ordered.size(); ++index) {
        if (isCancelled(progress)) { return status(MCG_CANCELLED, profileJoinBoolean.canceled); }
        const auto *input = ordered[index];
        const bool isStock = index < stockCount;
        const auto role = isStock ? MCG_INPUT_TARGET : MCG_INPUT_PROFILE;
        const auto number = isStock ? index + 1 : index - stockCount + 1;
        if (!input) {
            return status(MCG_MISSING_INPUT, isStock ? "Select the target stock." : "Select the swept profile.", role, number);
        }
        MCGProperties measured{};
        if (const auto check = oneValidSolid(*input, measured); check.code != MCG_OK) {
            return status(check.code, check.message, role, number);
        }
        bounds.Update(measured.minimum.x, measured.minimum.y, measured.minimum.z,
                      measured.maximum.x, measured.maximum.y, measured.maximum.z);
        (isStock ? stockVolume : toolVolume) += measured.volume;
        auto &largest = isStock ? largestStockVolume : largestToolVolume;
        largest = std::max(largest, measured.volume);
    }
    if (!std::isfinite(stockVolume) || !std::isfinite(toolVolume)) {
        return status(MCG_INVALID_SHAPE, "The Join inputs exceed the measurable volume range.");
    }
    const auto toLocal = localCenterLocation(bounds);
    std::vector<MCGShape> placed;
    std::vector<const MCGShape *> localInputs;
    placed.reserve(ordered.size());
    localInputs.reserve(ordered.size());
    NCollection_List<TopoDS_Shape> stockSolids, sweepSolids;
    for (size_t index = 0; index < ordered.size(); ++index) {
        if (isCancelled(progress)) { return status(MCG_CANCELLED, profileJoinBoolean.canceled); }
        placed.push_back(copyRelocated(*ordered[index], toLocal));
        localInputs.push_back(&placed.back());
        (index < stockCount ? stockSolids : sweepSolids).Append(placed.back().solid);
    }
    double baselineVolume = stockVolume;
    if (stockCount > 1) {
        // These stocks may overlap or be disconnected before the sweep bridges them.
        NCollection_List<TopoDS_Shape> firstStock, otherStocks;
        firstStock.Append(placed.front().solid);
        for (size_t index = 1; index < stockCount; ++index) { otherStocks.Append(placed[index].solid); }
        BRepAlgoAPI_Fuse operation;
        if (const auto check = buildScopedBoolean(operation, firstStock, otherStocks, false, progress, MCG_INPUT_TARGET, 0,
                                                  "OCCT could not prove the union of the target stocks.", profileJoinBoolean);
            check.code != MCG_OK) { return check; }
        MCGProperties baseline{};
        if (const auto check = properties(operation.Shape(), baseline, 2 * kEnvelopeLimit); check.code != MCG_OK) {
            return status(check.code, check.message, MCG_INPUT_TARGET);
        }
        baselineVolume = baseline.volume;
    }
    const double minimum = std::max(1e-6, baselineVolume * 1e-9);
    const double stockMargin = std::max(minimum, stockVolume * 1e-7);
    if (baselineVolume < largestStockVolume - stockMargin || baselineVolume > stockVolume + stockMargin) {
        return status(MCG_INVALID_SHAPE, "The target union has inconsistent volume.", MCG_INPUT_TARGET);
    }
    // Run the final Fuse on the original stocks so OCCT can report ancestry
    // for each stock and sweep directly instead of through the baseline union.
    BRepAlgoAPI_Fuse operation;
    if (const auto check = buildScopedBoolean(operation, stockSolids, sweepSolids, true, progress, MCG_INPUT_TARGET, 0,
                                              "OCCT could not prove the joined solid.", profileJoinBoolean);
        check.code != MCG_OK) { return check; }
    const auto toWorld = toLocal.Inverted();
    MCGProperties joined{};
    const auto check = oneValidSolid(operation.Shape(), joined, 2 * kEnvelopeLimit);
    if (check.code == MCG_MULTIPLE_RESULTS || check.code == MCG_EMPTY_RESULT) {
        return status(MCG_MULTIPLE_RESULTS, "The selected stocks and swept profiles must form one connected solid.", MCG_INPUT_TARGET);
    }
    if (check.code != MCG_OK) { return status(check.code, check.message, MCG_INPUT_TARGET); }
    if (!localBoundsInWorldEnvelope(joined, toWorld)) {
        return status(MCG_INVALID_SHAPE, "The joined solid exceeds the modeling envelope.", MCG_INPUT_TARGET);
    }
    const double added = joined.volume - baselineVolume;
    const double margin = std::max(minimum, std::max(baselineVolume, toolVolume) * 1e-7);
    if (!std::isfinite(added) || added < -margin || added > toolVolume + margin
        || joined.volume < largestToolVolume - margin) {
        return status(MCG_INVALID_SHAPE, "The joined solid has inconsistent volume.", MCG_INPUT_TARGET);
    }
    if (added <= minimum) {
        return status(MCG_NO_MATERIAL_EFFECT, "The swept profiles must add measurable material beyond the target union.", MCG_INPUT_TARGET);
    }
    auto result = makeResultShape(soleSolid(operation.Shape()), stocks[0]->bodyKey);
    if (hasZeroThickness(result->solid)) {
        return status(MCG_INVALID_SHAPE, "The Join creates a zero-thickness edge or point.", MCG_INPUT_TARGET);
    }
    if (isCancelled(progress)) { return status(MCG_CANCELLED, profileJoinBoolean.canceled); }
    mapHistory(*result, operation, localInputs);
    mapTaperWalls(*result, operation, localInputs, false);
    aliasGroupedJoinFaces(*result, operation, localInputs);
    finishLocalBooleanPlacement(*result, joined, toWorld);
    if (isCancelled(progress)) { return status(MCG_CANCELLED, profileJoinBoolean.canceled); }
    *addedVolume = added;
    *out = result.release();
    return status();
}

struct GroupedHoleTool {
    MCGShape shape;
    Bnd_Box bounds;
    gp_XYZ offset;
    size_t position;
};

struct GroupedHoleStock {
    MCGProperties properties{};
    TopLoc_Location toLocal;
    std::vector<size_t> effectiveTools;
    double overlapUpperBound = 0;
};

bool complementaryGroupedHoleVolumes(double before, double removed, double common) {
    const double minimum = std::max(1e-6, before * 1e-9);
    const double tolerance = std::max({1e-7, removed * 1e-8, before * 1e-12});
    return removed > minimum && common > minimum && std::abs(removed - common) <= tolerance;
}

MCGStatus groupedHoleOverlap(const NCollection_List<TopoDS_Shape> &stock, const GroupedHoleStock &proof,
                             const GroupedHoleTool &tool, double toolVolume, const occ::handle<CancelProgress> &progress,
                             double &overlap) {
    const NCollection_List<TopoDS_Shape> tools{placeLocalCopy(tool.shape.solid, proof.toLocal)};
    double common = 0;
    bool warned = false;
    if (const auto check = measureScopedOverlap(stock, tools, progress, MCG_INPUT_PROFILE, tool.position + 1,
                                                "OCCT could not prove material overlap at this hole position.",
                                                groupedHoleBoolean, common, 2 * kEnvelopeLimit, &warned);
        check.code != MCG_OK) { return check; }
    if (warned) {
        constexpr auto message = "OCCT could not confirm the volume at this hole position.";
        BRepAlgoAPI_Cut complement;
        if (const auto check = buildScopedBoolean(complement, stock, tools, false, progress, MCG_INPUT_PROFILE,
                                                  tool.position + 1, message, groupedHoleBoolean);
            check.code != MCG_OK) { return check; }
        MCGProperties remaining{};
        if (properties(complement.Shape(), remaining, 2 * kEnvelopeLimit).code != MCG_OK
            || !complementaryGroupedHoleVolumes(proof.properties.volume, proof.properties.volume - remaining.volume, common)) {
            return status(MCG_KERNEL_ERROR, message, MCG_INPUT_PROFILE, tool.position + 1);
        }
    }
    const double upper = std::min(proof.properties.volume, toolVolume);
    const double allowance = std::max(1e-6, upper * 1e-7);
    if (common > upper + allowance) {
        return status(MCG_INVALID_SHAPE, "The measured hole overlap exceeds the stock or cutter.", MCG_INPUT_PROFILE, tool.position + 1);
    }
    if (common > std::max(1e-6, proof.properties.volume * 1e-9)) { overlap = common; }
    return status();
}

struct LocalBooleanWorkspace {
    MCGShape stock;
    std::vector<MCGShape> placed;
    std::vector<const MCGShape *> inputs;
    NCollection_List<TopoDS_Shape> arguments, tools;
};

template <typename GetTool>
bool relocateLocalBoolean(const MCGShape &stock, size_t toolCount, GetTool &&getTool, const TopLoc_Location &toLocal,
                          const occ::handle<CancelProgress> &progress, LocalBooleanWorkspace &ws) {
    ws.stock = copyRelocated(stock, toLocal);
    ws.arguments.Append(ws.stock.solid);
    ws.placed.reserve(toolCount);
    ws.inputs.reserve(toolCount + 1);
    ws.inputs.push_back(&ws.stock);
    for (size_t i = 0; i < toolCount; ++i) {
        if (isCancelled(progress)) { return false; }
        ws.placed.push_back(copyRelocated(getTool(i), toLocal));
        ws.inputs.push_back(&ws.placed.back());
        ws.tools.Append(ws.placed.back().solid);
    }
    return true;
}

struct LocalStockBooleanConfig {
    ScopedBooleanPolicy policy;
    MCGInputRole role;
    size_t number;
    const char *failed;
    const char *disconnected;
    const char *envelope;
    const char *noEffect;
    const char *zeroThickness;
    bool mapTapers = false;
};

template <typename Operation, typename GetTool, typename Verify>
MCGStatus applyLocalStockBoolean(const MCGShape &stock, double beforeVolume, const TopLoc_Location &toLocal,
                                 size_t toolCount, GetTool &&getTool, const occ::handle<CancelProgress> &progress,
                                 const LocalStockBooleanConfig &cfg, Verify &&verifyChange,
                                 std::unique_ptr<MCGShape> &out, MCGProperties &after) {
    constexpr bool joining = std::is_same_v<Operation, BRepAlgoAPI_Fuse>;
    if (isCancelled(progress)) { return status(MCG_CANCELLED, cfg.policy.canceled); }
    LocalBooleanWorkspace ws;
    if (!relocateLocalBoolean(stock, toolCount, std::forward<GetTool>(getTool), toLocal, progress, ws)) {
        return status(MCG_CANCELLED, cfg.policy.canceled);
    }
    Operation operation;
    if (const auto check = buildScopedBoolean(operation, ws.arguments, ws.tools, true, progress, cfg.role, cfg.number,
                                              cfg.failed, cfg.policy); check.code != MCG_OK) { return check; }
    const auto toWorld = toLocal.Inverted();
    if (const auto check = oneValidSolid(operation.Shape(), after, 2 * kEnvelopeLimit); check.code != MCG_OK) {
        if (joining && cfg.disconnected && (check.code == MCG_MULTIPLE_RESULTS || check.code == MCG_EMPTY_RESULT)) {
            return status(MCG_MULTIPLE_RESULTS, cfg.disconnected, cfg.role, cfg.number);
        }
        return status(check.code, check.message, cfg.role, cfg.number);
    }
    if (!localBoundsInWorldEnvelope(after, toWorld)) { return status(MCG_INVALID_SHAPE, cfg.envelope, cfg.role, cfg.number); }
    const double change = joining ? after.volume - beforeVolume : beforeVolume - after.volume;
    const double minimum = std::max(1e-6, beforeVolume * 1e-9);
    if (change <= minimum) { return status(MCG_NO_MATERIAL_EFFECT, cfg.noEffect, cfg.role, cfg.number); }
    auto result = makeResultShape(soleSolid(operation.Shape()), stock.bodyKey);
    if (const auto check = verifyChange(operation, ws, change, minimum, *result); check.code != MCG_OK) { return check; }
    if (isCancelled(progress)) { return status(MCG_CANCELLED, cfg.policy.canceled); }
    mapHistory(*result, operation, ws.inputs);
    if (cfg.mapTapers) { mapTaperWalls(*result, operation, ws.inputs, true); }
    aliasBooleanSource(*result, operation, ws.stock);
    finishLocalBooleanPlacement(*result, after, toWorld);
    if constexpr (std::is_same_v<Operation, BRepAlgoAPI_Cut>) {
        result->prismEnvelope = stock.prismEnvelope;
        placeGear(stock, gp_Trsf(), *result);
    }
    out = std::move(result);
    return status();
}

MCGStatus buildGroupedHoleStock(const MCGShape &stock, const GroupedHoleStock &proof, const std::vector<GroupedHoleTool> &tools,
                                const occ::handle<CancelProgress> &progress, size_t number, std::unique_ptr<MCGShape> &out) {
    MCGProperties after{};
    const LocalStockBooleanConfig cfg{groupedHoleBoolean, MCG_INPUT_TARGET, number,
        "OCCT could not cut the hole layout into this body.", nullptr,
        "The drilled solid exceeds the modeling envelope.",
        "The hole must remove measurable material from this body.",
        "The hole creates a zero-thickness edge or point.", false};
    return applyLocalStockBoolean<BRepAlgoAPI_Cut>(stock, proof.properties.volume, proof.toLocal, proof.effectiveTools.size(),
        [&](size_t i) -> const MCGShape & { return tools[proof.effectiveTools[i]].shape; }, progress, cfg,
        [&](BRepAlgoAPI_Cut &operation, const LocalBooleanWorkspace &ws, double removed, double minimum, MCGShape &result) {
            if (removed > proof.overlapUpperBound + std::max(minimum, removed * 1e-7)) {
                return status(MCG_INVALID_SHAPE, "The removed volume exceeds the measured hole overlaps.", MCG_INPUT_TARGET, number);
            }
            if (hasZeroThickness(result.solid)) { return status(MCG_INVALID_SHAPE, cfg.zeroThickness, MCG_INPUT_TARGET, number); }
            if (operation.HasWarnings()) {
                constexpr auto message = "OCCT could not verify the removed volume on this body.";
                double common = 0;
                if (const auto check = measureScopedOverlap(ws.arguments, ws.tools, progress, MCG_INPUT_TARGET, number,
                                                            message, groupedHoleBoolean, common); check.code != MCG_OK) { return check; }
                if (!complementaryGroupedHoleVolumes(proof.properties.volume, removed, common)) {
                    return status(MCG_KERNEL_ERROR, message, MCG_INPUT_TARGET, number);
                }
            }
            return status();
        }, out, after);
}

template <typename Place>
MCGStatus evaluateGroupedHole(const MCGShape *const *targets, size_t targetCount, const MCGShape &seed, uint32_t placementCount,
                              Place place, bool preserveSeedKey, const occ::handle<CancelProgress> &progress,
                              MCGShape **outputs, uint8_t *hits, uint8_t *captured = nullptr) {
    constexpr double toolEnvelope = 800000;
    if (isCancelled(progress)) { return status(MCG_CANCELLED, groupedHoleBoolean.canceled); }
    MCGProperties toolProperties{};
    if (const auto check = oneValidSolid(seed.solid, toolProperties, toolEnvelope); check.code != MCG_OK) {
        return status(check.code, check.message, MCG_INPUT_PROFILE);
    }
    std::vector<GroupedHoleTool> tools;
    tools.reserve(placementCount);
    std::vector<size_t> toolByPosition;
    toolByPosition.reserve(placementCount);
    for (uint32_t position = 0; position < placementCount; ++position) {
        if (isCancelled(progress)) { return status(MCG_CANCELLED, groupedHoleBoolean.canceled); }
        const auto placement = place(position);
        const auto offset = placement.location.Transformation().TranslationPart();
        const auto previous = std::find_if(tools.cbegin(), tools.cend(), [&](const GroupedHoleTool &other) {
            return (other.offset - offset).SquareModulus() == 0;
        });
        if (previous != tools.cend()) {
            toolByPosition.push_back(static_cast<size_t>(previous - tools.cbegin()));
            continue;
        }
        toolByPosition.push_back(tools.size());
        auto placed = position == 0 && preserveSeedKey ? seed : placePatternProfile(seed, placement.location, placement.key);
        const auto bounds = boundedBox(placed.solid);
        if (!bounds || !inEnvelope(toPoint(bounds->CornerMin()), toolEnvelope)
            || !inEnvelope(toPoint(bounds->CornerMax()), toolEnvelope)) {
            return status(MCG_INVALID_SHAPE, "A placed hole exceeds the transient geometry envelope.", MCG_INPUT_PROFILE, position + 1);
        }
        tools.push_back({std::move(placed), *bounds, offset, position});
    }

    std::vector<GroupedHoleStock> stocks(targetCount);
    std::vector<bool> effectiveAnywhere(tools.size());
    for (size_t target = 0; target < targetCount; ++target) {
        if (isCancelled(progress)) { return status(MCG_CANCELLED, groupedHoleBoolean.canceled); }
        if (!targets[target]) { return status(MCG_MISSING_INPUT, "A target body is unavailable.", MCG_INPUT_TARGET, target + 1); }
        auto &proof = stocks[target];
        if (const auto check = oneValidSolid(*targets[target], proof.properties); check.code != MCG_OK) {
            return status(check.code, check.message, MCG_INPUT_TARGET, target + 1);
        }
        const auto &minimum = proof.properties.minimum, &maximum = proof.properties.maximum;
        proof.toLocal = localCenterLocation(roundedCenter(minimum, maximum));
        const auto bounds = boxFromProperties(proof.properties);
        const NCollection_List<TopoDS_Shape> stock{placeLocalCopy(targets[target]->solid, proof.toLocal)};
        for (size_t index = 0; index < tools.size(); ++index) {
            if (isCancelled(progress)) { return status(MCG_CANCELLED, groupedHoleBoolean.canceled); }
            const auto &tool = tools[index];
            if (bounds.IsOut(tool.bounds)) { continue; }
            double shared = 0;
            if (const auto check = groupedHoleOverlap(stock, proof, tool, toolProperties.volume, progress, shared);
                check.code != MCG_OK) { return check; }
            if (shared > 0) {
                proof.effectiveTools.push_back(index);
                proof.overlapUpperBound += shared;
                effectiveAnywhere[index] = true;
            }
        }
        if (!captured && proof.effectiveTools.empty()) {
            return status(MCG_NO_MATERIAL_EFFECT, "The hole layout does not cut this body.", MCG_INPUT_TARGET, target + 1);
        }
    }

    if (captured) {
        if (isCancelled(progress)) { return status(MCG_CANCELLED, groupedHoleBoolean.canceled); }
        for (size_t target = 0; target < targetCount; ++target) {
            captured[target] = !stocks[target].effectiveTools.empty();
        }
        return status();
    }

    for (size_t position = 0; position < placementCount; ++position) {
        if (!effectiveAnywhere[toolByPosition[position]]) {
            return status(MCG_NO_MATERIAL_EFFECT, "This hole position does not cut any selected body.", MCG_INPUT_PROFILE, position + 1);
        }
    }
    std::vector<std::unique_ptr<MCGShape>> proposed(targetCount);
    for (size_t target = 0; target < targetCount; ++target) {
        if (const auto check = buildGroupedHoleStock(*targets[target], stocks[target], tools, progress, target + 1, proposed[target]);
            check.code != MCG_OK) { return check; }
    }
    if (isCancelled(progress)) { return status(MCG_CANCELLED, groupedHoleBoolean.canceled); }

    for (size_t target = 0; target < targetCount; ++target) {
        const auto &effective = stocks[target].effectiveTools;
        for (size_t position = 0; position < placementCount; ++position) {
            hits[target * placementCount + position] = std::binary_search(effective.cbegin(), effective.cend(), toolByPosition[position]);
        }
        outputs[target] = proposed[target].release();
    }
    return status();
}

struct FeatureRepeatTool {
    MCGShape shape;
    Bnd_Box bounds;
};

// A box with zero shared thickness cannot contain a positive common volume.
bool repeatBoundsCanOverlap(const Bnd_Box &a, const Bnd_Box &b) {
    const auto al = a.CornerMin(), ah = a.CornerMax(), bl = b.CornerMin(), bh = b.CornerMax();
    for (int axis = 1; axis <= 3; ++axis) {
        if (std::min(ah.Coord(axis), bh.Coord(axis)) <= std::max(al.Coord(axis), bl.Coord(axis))) { return false; }
    }
    return true;
}

MCGStatus featureRepeatCommon(const TopoDS_Shape &stock, const TopoDS_Shape &tool, const TopLoc_Location &local,
                              double upper, double envelope, const occ::handle<CancelProgress> &progress,
                              size_t position, double &volume) {
    if (const auto check = measureScopedOverlap({placeLocalCopy(stock, local)}, {placeLocalCopy(tool, local)},
                                                progress, MCG_INPUT_PROFILE, position,
                                                "OCCT could not prove overlap at this Repeat position.",
                                                featureRepeatBoolean, volume, envelope); check.code != MCG_OK) { return check; }
    if (volume > upper + std::max(1e-7, upper * 1e-7)) {
        return status(MCG_INVALID_SHAPE, "The measured overlap exceeds its Repeat operands.", MCG_INPUT_PROFILE, position);
    }
    return status();
}

template <typename Operation>
MCGStatus updateFeatureRepeatStock(const MCGShape &stock, const MCGProperties &before, const std::vector<const MCGShape *> &tools,
                                   double expected, const occ::handle<CancelProgress> &progress, size_t number,
                                   std::unique_ptr<MCGShape> &out, MCGProperties &after) {
    constexpr bool joining = std::is_same_v<Operation, BRepAlgoAPI_Fuse>;
    const auto role = joining ? MCG_INPUT_PROFILE : MCG_INPUT_TARGET;
    const LocalStockBooleanConfig cfg{featureRepeatBoolean, role, number,
        "OCCT could not apply this Repeat operation.",
        "This Repeat copy must connect to the current target as one solid.",
        "The Repeat result exceeds the modeling envelope.",
        joining ? "This Repeat copy adds no measurable material." : "The Repeat copies remove no measurable material from this body.",
        "The Repeat copies create a zero-thickness edge or point.", true};
    return applyLocalStockBoolean<Operation>(stock, before.volume, localCenterLocation(before), tools.size(),
        [&](size_t i) -> const MCGShape & { return *tools[i]; }, progress, cfg,
        [&](Operation &, const LocalBooleanWorkspace &, double change, double minimum, MCGShape &result) {
            const double tol = std::max(minimum, expected * 1e-7);
            if (change > expected + tol || (!joining && change < expected - tol)) {
                return status(MCG_INVALID_SHAPE, "The changed volume is inconsistent with the Repeat tools.", role, number);
            }
            return hasZeroThickness(result.solid) ? status(MCG_INVALID_SHAPE, cfg.zeroThickness, role, number) : status();
        }, out, after);
}

MCGStatus applyFeatureRepeatCuts(const MCGShape *const *stocks, size_t stockCount, const std::vector<FeatureRepeatTool> &tools,
                                 double toolVolume, const occ::handle<CancelProgress> &progress,
                                 std::vector<std::unique_ptr<MCGShape>> &results, std::vector<uint8_t> &proved) {
    std::vector<bool> hitsAnywhere(tools.size());
    std::vector<MCGProperties> measures(stockCount);
    std::vector<double> removed(stockCount);
    std::vector<std::vector<const MCGShape *>> effective(stockCount);
    for (size_t row = 0; row < stockCount; ++row) {
        if (isCancelled(progress)) { return status(MCG_CANCELLED, featureRepeatBoolean.canceled); }
        auto &stock = measures[row];
        if (const auto check = oneValidSolid(*stocks[row], stock); check.code != MCG_OK) {
            return status(check.code, check.message, MCG_INPUT_TARGET, row + 1);
        }
        const auto bounds = boxFromProperties(stock);
        const auto local = localCenterLocation(stock);
        for (size_t position = 1; position < tools.size(); ++position) {
            if (!repeatBoundsCanOverlap(bounds, tools[position].bounds)) { continue; }
            double common = 0;
            if (const auto check = featureRepeatCommon(stocks[row]->solid, tools[position].shape.solid, local,
                                                       std::min(stock.volume, toolVolume), 2 * kEnvelopeLimit, progress,
                                                       position + 1, common);
                check.code != MCG_OK) { return check; }
            if (common > std::max(1e-6, stock.volume * 1e-9)) {
                effective[row].push_back(&tools[position].shape);
                removed[row] += common;
                proved[row * tools.size() + position] = 1;
                hitsAnywhere[position] = true;
            }
        }
        if (effective[row].empty()) {
            return status(MCG_NO_MATERIAL_EFFECT, "No Repeat copy removes material from this target body.", MCG_INPUT_TARGET, row + 1);
        }
    }
    for (size_t position = 1; position < tools.size(); ++position) {
        if (!hitsAnywhere[position]) {
            return status(MCG_NO_MATERIAL_EFFECT, "This Repeat copy does not remove material from any target.", MCG_INPUT_PROFILE, position + 1);
        }
    }
    for (size_t row = 0; row < stockCount; ++row) {
        MCGProperties after{};
        if (const auto check = updateFeatureRepeatStock<BRepAlgoAPI_Cut>(*stocks[row], measures[row], effective[row], removed[row],
                                                                       progress, row + 1, results[row], after);
            check.code != MCG_OK) { return check; }
    }
    return status();
}

MCGStatus applyFeatureRepeatJoins(const MCGShape &stock, const std::vector<FeatureRepeatTool> &tools,
                                  double toolVolume, const occ::handle<CancelProgress> &progress,
                                  std::unique_ptr<MCGShape> &result, std::vector<uint8_t> &proved) {
    MCGProperties before{};
    if (const auto check = oneValidSolid(stock, before); check.code != MCG_OK) {
        return status(check.code, check.message, MCG_INPUT_TARGET, 1);
    }
    for (size_t position = 1; position < tools.size(); ++position) {
        std::unique_ptr<MCGShape> joined;
        MCGProperties after{};
        const auto &current = result ? *result : stock;
        if (const auto check = updateFeatureRepeatStock<BRepAlgoAPI_Fuse>(current, before, {&tools[position].shape},
                                                                        toolVolume, progress, position + 1, joined, after);
            check.code != MCG_OK) { return check; }
        result = std::move(joined);
        before = after;
        proved[position] = 1;
    }
    return status();
}

MCGStatus placeFeatureRepeatTools(const MCGShape &seed, const MCGFeatureRepeatPlacement *placements, size_t count,
                                  const char *featureKey, double envelope, double toolVolume,
                                  const occ::handle<CancelProgress> &progress, std::vector<FeatureRepeatTool> &tools) {
    tools.reserve(count);
    for (size_t index = 0; index < count; ++index) {
        if (isCancelled(progress)) { return status(MCG_CANCELLED, featureRepeatBoolean.canceled); }
        const auto &placement = placements[index];
        gp_Trsf transform;
        if (!parseQuaternionTransform(placement.rotation, placement.translation, transform)) {
            return status(MCG_INVALID_INPUT, "This Repeat position needs a finite rigid placement.", MCG_INPUT_PROFILE, index + 1);
        }
        const auto q = placement.rotation;
        if (index == 0 && (q.x != 0 || q.y != 0 || q.z != 0 || toVec(placement.translation).SquareMagnitude() != 0)) {
            return status(MCG_INVALID_INPUT, "Position 1 must retain the original tool.", MCG_INPUT_PROFILE, 1);
        }
        const auto key = "repeat/" + std::string(featureKey) + "/" + std::to_string(index + 1);
        auto placed = index == 0 ? seed : placePatternProfile(seed, TopLoc_Location(transform), key);
        const auto bounds = boundedBox(placed.solid);
        if (!bounds || !inEnvelope(toPoint(bounds->CornerMin()), envelope)
            || !inEnvelope(toPoint(bounds->CornerMax()), envelope)) {
            return status(MCG_INVALID_SHAPE, "This Repeat position exceeds the geometry envelope.", MCG_INPUT_PROFILE, index + 1);
        }
        const auto local = localCenterLocation(*bounds);
        for (size_t earlier = 0; earlier < tools.size(); ++earlier) {
            if (isCancelled(progress)) { return status(MCG_CANCELLED, featureRepeatBoolean.canceled); }
            if (!repeatBoundsCanOverlap(*bounds, tools[earlier].bounds)) { continue; }
            double common = 0;
            if (const auto check = featureRepeatCommon(placed.solid, tools[earlier].shape.solid, local, toolVolume, 2 * envelope,
                                                       progress, index + 1, common);
                check.code != MCG_OK) { return check; }
            if (common > std::max(1e-12, toolVolume * 1e-12)) {
                const auto message = "Repeat position " + std::to_string(index + 1)
                    + " overlaps position " + std::to_string(earlier + 1) + ".";
                return status(MCG_NO_MATERIAL_EFFECT, message.c_str(), MCG_INPUT_PROFILE, index + 1);
            }
        }
        tools.push_back({std::move(placed), *bounds});
    }
    return status();
}

template <typename Apply>
MCGStatus dispatchOptionalPattern(const MCGCutGrid *grid, const MCGCutCircle *circle, const char *tooFewGrid,
                                  MCGInputRole gridRole, Apply &&apply) {
    if (grid) {
        return gridPositions(*grid, [&](uint32_t positions, auto place) {
            if (positions < 2) { return status(MCG_INVALID_INPUT, tooFewGrid, gridRole); }
            return apply(positions, place);
        });
    }
    if (circle) { return circularPositions(*circle, apply); }
    return apply(1, [](uint32_t) { return ProfilePlacement{}; });
}
}

MCGStatus mcg_profile_cut_overlap_volumes(const MCGShape *const *targets, size_t targetCount,
                                         const MCGShape *const *tools, size_t toolCount,
                                         const MCGCutGrid *grid, const MCGCutCircle *circle,
                                         MCGShouldCancel shouldCancel, const void *context, double *volumes) {
    if (!targets || !targetCount || !volumes) { return status(MCG_INVALID_INPUT, "Target bodies and a volume output are required."); }
    std::fill_n(volumes, targetCount, 0);
    if (!tools || !toolCount) { return status(MCG_MISSING_INPUT, "Select a cutter profile.", MCG_INPUT_PROFILE); }
    if (grid && circle) { return status(MCG_INVALID_INPUT, "Choose one cutter pattern."); }
    return guarded([&] {
        const auto progress = makeProgress(shouldCancel, context);
        return dispatchOptionalPattern(grid, circle, "Choose at least two cutter positions.", MCG_INPUT_NONE,
            [&](uint32_t positions, auto place) {
                return profileCutOverlapVolumes(targets, targetCount, tools, toolCount, positions, place, circle, progress, volumes);
            });
    });
}

MCGStatus mcg_join_profile_stocks(const MCGShape *const *stocks, size_t stockCount,
                                 const MCGShape *const *tools, size_t toolCount,
                                 const MCGCutGrid *grid, const MCGCutCircle *circle,
                                 MCGShouldCancel shouldCancel, const void *context,
                                 MCGShape **out, double *addedVolume) {
    if (out) { *out = nullptr; }
    if (addedVolume) { *addedVolume = 0; }
    if (!out || !addedVolume) { return status(MCG_INVALID_INPUT, "A shape and volume output are required."); }
    if (!stocks || stockCount == 0 || stockCount > 64) {
        return status(MCG_INVALID_INPUT, "Choose between 1 and 64 target bodies.", MCG_INPUT_TARGET);
    }
    if (!tools || !toolCount) { return status(MCG_MISSING_INPUT, "Select a swept profile.", MCG_INPUT_PROFILE); }
    if (grid && circle) { return status(MCG_INVALID_INPUT, "Choose one Join pattern.", MCG_INPUT_PROFILE); }
    return guarded([&] {
        const auto progress = makeProgress(shouldCancel, context);
        return dispatchOptionalPattern(grid, circle, "Choose at least two Join positions.", MCG_INPUT_PROFILE,
            [&](uint32_t positions, auto place) {
                if (toolCount > maximumPatternTools / positions) {
                    return status(MCG_INVALID_INPUT, "Reduce the Join to at most 256 swept profiles across its positions.", MCG_INPUT_PROFILE);
                }
                std::vector<bool> coincides(toolCount);
                for (size_t seed = 0; seed < toolCount; ++seed) {
                    if (isCancelled(progress)) { return status(MCG_CANCELLED, profileJoinBoolean.canceled); }
                    if (!tools[seed]) { return status(MCG_MISSING_INPUT, "Select the swept profile.", MCG_INPUT_PROFILE, seed + 1); }
                    coincides[seed] = isCoincidentRoundCopy(*tools[seed], circle);
                }
                std::vector<MCGShape> instances;
                std::vector<const MCGShape *> profiles;
                instances.reserve((positions - 1) * toolCount);
                profiles.reserve(positions * toolCount);
                profiles.insert(profiles.end(), tools, tools + toolCount);
                for (uint32_t position = 1; position < positions; ++position) {
                    const auto placement = place(position);
                    for (size_t seed = 0; seed < toolCount; ++seed) {
                        if (isCancelled(progress)) { return status(MCG_CANCELLED, profileJoinBoolean.canceled); }
                        if (coincides[seed]) { continue; }
                        instances.push_back(placePatternProfile(*tools[seed], placement.location, placement.key));
                        profiles.push_back(&instances.back());
                    }
                }
                return joinProfileStocks(stocks, stockCount, profiles, progress, out, addedVolume);
            });
    });
}

MCGStatus mcg_repeat_feature(const MCGShape *const *stocks, size_t stockCount, const MCGShape *seed,
                             const MCGFeatureRepeatPlacement *placements, size_t placementCount, MCGSweepMode mode,
                             const char *featureKey, MCGShouldCancel shouldCancel, const void *context,
                             MCGShape **outputs, uint8_t *hits) {
    if (stockCount < 1 || stockCount > 64 || placementCount < 2 || placementCount > 32 || !outputs || !hits) {
        return status(MCG_INVALID_INPUT, "Repeat Feature needs 1 to 64 targets and 2 to 32 positions.");
    }
    std::fill_n(outputs, stockCount, nullptr);
    std::fill_n(hits, stockCount * placementCount, 0);
    if (mode != MCG_SWEEP_CUT && mode != MCG_SWEEP_JOIN) {
        return status(MCG_INVALID_INPUT, "Repeat Feature requires a Cut or Join source.");
    }
    if (!stocks || (mode == MCG_SWEEP_JOIN && stockCount != 1)) {
        return status(MCG_INVALID_INPUT, "Repeat Join requires one target body.", MCG_INPUT_TARGET);
    }
    for (size_t row = 0; row < stockCount; ++row) {
        if (!stocks[row]) { return status(MCG_MISSING_INPUT, "A Repeat target body is missing.", MCG_INPUT_TARGET, row + 1); }
    }
    if (!seed || !placements || !featureKey || !*featureKey) {
        return status(MCG_INVALID_INPUT, "Repeat Feature requires its source tool, placements, and feature identity.", MCG_INPUT_PROFILE);
    }
    return guarded([&] {
        const auto progress = makeProgress(shouldCancel, context);
        if (isCancelled(progress)) { return status(MCG_CANCELLED, featureRepeatBoolean.canceled); }
        const double envelope = sweepCoordinateLimit(mode);
        MCGProperties tool{};
        if (const auto check = oneValidSolid(seed->solid, tool, envelope); check.code != MCG_OK) {
            return status(check.code, check.message, MCG_INPUT_PROFILE, 1);
        }
        std::vector<FeatureRepeatTool> tools;
        if (const auto check = placeFeatureRepeatTools(*seed, placements, placementCount, featureKey, envelope, tool.volume,
                                                      progress, tools);
            check.code != MCG_OK) { return check; }
        std::vector<uint8_t> proved(stockCount * placementCount);
        std::vector<std::unique_ptr<MCGShape>> results(stockCount);
        const auto check = mode == MCG_SWEEP_JOIN
            ? applyFeatureRepeatJoins(*stocks[0], tools, tool.volume, progress, results[0], proved)
            : applyFeatureRepeatCuts(stocks, stockCount, tools, tool.volume, progress, results, proved);
        if (check.code != MCG_OK) { return check; }
        if (isCancelled(progress)) { return status(MCG_CANCELLED, featureRepeatBoolean.canceled); }
        std::copy(proved.cbegin(), proved.cend(), hits);
        for (size_t row = 0; row < stockCount; ++row) { outputs[row] = results[row].release(); }
        return status();
    });
}

MCGStatus mcg_cut_grid(const MCGShape *target, const MCGShape *const *tools, size_t count, MCGCutGrid grid, MCGShape **out) {
    return sweepGrid<false>(target, tools, count, grid, out);
}
MCGStatus mcg_cut_grid_omitting(const MCGShape *target, const MCGShape *const *tools, size_t count,
                                MCGCutGrid grid, const uint32_t *omissions, size_t omissionCount, MCGShape **out) {
    return sweepGrid<false>(target, tools, count, grid, out, omissions, omissionCount);
}
MCGStatus mcg_join_grid(const MCGShape *target, const MCGShape *const *tools, size_t count, MCGCutGrid grid, MCGShape **out) {
    return sweepGrid<true>(target, tools, count, grid, out);
}
MCGStatus mcg_cut_circle(const MCGShape *target, const MCGShape *const *tools, size_t count, MCGCutCircle circle, MCGShape **out) {
    return sweepCircle<false>(target, tools, count, circle, out);
}
MCGStatus mcg_cut_circle_omitting(const MCGShape *target, const MCGShape *const *tools, size_t count,
                                  MCGCutCircle circle, const uint32_t *omissions, size_t omissionCount, MCGShape **out) {
    return sweepCircle<false>(target, tools, count, circle, out, omissions, omissionCount);
}
MCGStatus mcg_join_circle(const MCGShape *target, const MCGShape *const *tools, size_t count, MCGCutCircle circle, MCGShape **out) {
    return sweepCircle<true>(target, tools, count, circle, out);
}
MCGStatus mcg_extrude_grid_to_plane(const MCGShape *target, const MCGCurve *curves, size_t count, MCGFrame frame,
                                    MCGPlane end, double direction, MCGSweepMode mode, MCGCutGrid grid, MCGShape **out) {
    if (const auto r = initOut(out); r.code != MCG_OK) { return r; }
    return gridPositions(grid, [&](uint32_t positions, auto place) {
        return sweepPatternToPlane(target, {curves, count, frame, end, direction, mode}, positions, place,
                                   [&](uint32_t p) { return gridPositionLabel(grid.columns, p); }, out);
    });
}
MCGStatus mcg_extrude_circle_to_plane(const MCGShape *target, const MCGCurve *curves, size_t count, MCGFrame frame,
                                      MCGPlane end, double direction, MCGSweepMode mode, MCGCutCircle circle, MCGShape **out) {
    if (const auto r = initOut(out); r.code != MCG_OK) { return r; }
    return circularPositions(circle, [&](uint32_t positions, auto place) {
        return sweepPatternToPlane(target, {curves, count, frame, end, direction, mode}, positions, place,
                                   instancePositionLabel, out, &circle);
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
    if (const auto r = initOut(out); r.code != MCG_OK) { return r; }
    return gridPositions(grid, [&](uint32_t positions, auto place) {
        return cutHoleToPlane(target, frame, hole, end, seed, positions, place,
                              [&](uint32_t p) { return gridPositionLabel(grid.columns, p); }, out,
                              nullptr, false, omissions, omissionCount);
    });
}
MCGStatus mcg_cut_hole_circle_to_plane(const MCGShape *target, MCGFrame frame, MCGHoleTool hole, MCGPlane end,
                                       const char *seed, MCGCutCircle circle, int32_t coincident,
                                       const uint32_t *omissions, size_t omissionCount, MCGShape **out) {
    if (const auto r = initOut(out); r.code != MCG_OK) { return r; }
    return circularPositions(circle, [&](uint32_t positions, auto place) {
        return cutHoleToPlane(target, frame, hole, end, seed, positions, place, instancePositionLabel, out,
                              &circle, coincident != 0, omissions, omissionCount);
    });
}
MCGStatus mcg_cut_hole_layout(const MCGShape *target, const MCGShape *tool,
                             const MCGHolePlacement *placements, size_t count, MCGShape **out) {
    if (const auto r = initOut(out); r.code != MCG_OK) { return r; }
    if (!tool || !tool->holeAxisFrame) { return status(MCG_INVALID_INPUT, "Build a hole cutter for the sketch centers."); }
    return holeLayoutPositions(placements, count, *tool->holeAxisFrame, [&](uint32_t positions, auto place) {
        return cutPattern<true>(target, &tool, 1, positions, place, out);
    });
}

MCGStatus mcg_cut_grouped_hole(const MCGShape *const *targets, size_t targetCount, const MCGShape *tool,
                              const MCGHolePlacement *placements, size_t placementCount,
                              int32_t preserveSeedKey, MCGShouldCancel shouldCancel, const void *context,
                              MCGShape **outputs, uint8_t *hits) {
    if (targetCount < 1 || targetCount > 64 || placementCount < 1 || placementCount > maximumPatternPositions
        || !outputs || !hits) {
        return status(MCG_INVALID_INPUT, "Choose 1 to 64 target bodies and 1 to 100 hole positions.");
    }
    std::fill_n(outputs, targetCount, nullptr);
    std::fill_n(hits, targetCount * placementCount, 0);
    if (!targets) { return status(MCG_MISSING_INPUT, "Choose target bodies for the hole.", MCG_INPUT_TARGET); }
    if (!tool || !tool->holeAxisFrame) {
        return status(MCG_INVALID_INPUT, "Build a valid hole cutter for the layout.", MCG_INPUT_PROFILE);
    }
    return holeLayoutPositions(placements, placementCount, *tool->holeAxisFrame, [&](uint32_t positions, auto place) {
        return evaluateGroupedHole(targets, targetCount, *tool, positions, place, preserveSeedKey != 0,
                                   makeProgress(shouldCancel, context), outputs, hits);
    }, true);
}

MCGStatus mcg_capture_grouped_hole_targets(const MCGShape *const *targets, size_t targetCount, const MCGShape *tool,
                                          const MCGHolePlacement *placements, size_t placementCount,
                                          MCGShouldCancel shouldCancel, const void *context, uint8_t *captured) {
    if (!targets || !targetCount || !captured) {
        return status(MCG_INVALID_INPUT, "Candidate stock and an overlap output are required.", MCG_INPUT_TARGET);
    }
    std::fill_n(captured, targetCount, 0);
    if (!tool || !tool->holeAxisFrame) {
        return status(MCG_INVALID_INPUT, "Build a valid hole cutter for the layout.", MCG_INPUT_PROFILE);
    }
    return holeLayoutPositions(placements, placementCount, *tool->holeAxisFrame, [&](uint32_t positions, auto place) {
        return evaluateGroupedHole(targets, targetCount, *tool, positions, place, false,
                                   makeProgress(shouldCancel, context), nullptr, nullptr, captured);
    });
}

MCGStatus mcg_cut_hole_layout_to_plane(const MCGShape *target, MCGFrame frame, MCGHoleTool hole, MCGPlane end,
                                      const char *seed, const MCGHolePlacement *placements, size_t count, MCGShape **out) {
    if (const auto r = initOut(out); r.code != MCG_OK) { return r; }
    return holeLayoutPositions(placements, count, frame, [&](uint32_t positions, auto place) {
        return cutHoleToPlane<true>(target, frame, hole, end, seed, positions, place,
                                    [](uint32_t p) { return "Center " + std::to_string(p + 1); }, out);
    });
}

MCGStatus mcg_cut_coincident_hole(const MCGShape *target, const MCGShape *tool,
                                 uint32_t positions, MCGShape **out) {
    if (const auto r = initOut(out, "A shape output is required."); r.code != MCG_OK) { return r; }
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
            for (const auto *role : {"retained", "modified"}) {
                const auto key = subshapeKey("history", role, face.key);
                if (!resolve(result.get(), TopAbs_FACE, key.c_str())) { continue; }
                auto *existing = findTag(result->tags, [&](const ShapeTag &item) {
                    return item.shape.ShapeType() == TopAbs_FACE && item.key == key;
                });
                if (!existing) { continue; }
                if (result->stableTags.empty()) { result->stableTags = result->tags; }
                existing->key = subshapeKey("history", "modified", coincidentPatternSources(face.key, positions));
                result->invalidateLookupCache();
            }
        }
        markCoincidentDiagnostics(*result, positions);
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
    if (const auto r = initOut(out, "A shape output is required."); r.code != MCG_OK) { return r; }
    if (!source) { return status(MCG_MISSING_INPUT, "Select a source body to pattern.", MCG_INPUT_TARGET); }
    if (!copies || count == 0 || count >= maximumPatternPositions) {
        return status(MCG_INVALID_INPUT, "A joined body pattern requires 2 to 100 positions including the source.");
    }
    return guarded([&] {
        Strings keys;
        std::vector<MCGShape> placed; placed.reserve(count);
        std::vector<const MCGShape *> tools; tools.reserve(count);
        for (size_t i = 0; i < count; ++i) {
            const auto &copy = copies[i];
            if (!copy.shape) { return status(MCG_MISSING_INPUT, "A pattern copy is missing."); }
            if (!copy.key || !*copy.key || !keys.emplace(copy.key).second) {
                return status(MCG_INVALID_INPUT, "Each pattern copy requires a distinct position identifier.");
            }
            placed.push_back(placePatternProfile(*copy.shape, {}, joinedCopyScope(copy.key, true)));
            tools.push_back(&placed.back());
        }
        return booleanResult<BRepAlgoAPI_Fuse, BooleanPolicy::bodyPatternJoin>(source, tools.data(), tools.size(), out);
    });
}

MCGStatus mcg_follow_joined_copy_face(const MCGShape *joined, const MCGShape *copy, const char *previousKey,
                                      const char *featureKey, const char *patternPosition, const char **out) {
    if (!joined || !copy || !previousKey || !featureKey || !*featureKey || !out) {
        return status(MCG_INVALID_INPUT, "The joined result, its exact copied operand, and the prior face key are required.");
    }
    *out = nullptr;
    return guarded([&] {
        const char *copiedKey = nullptr;
        const auto check = mcg_follow_face(copy, previousKey, &copiedKey);
        if (check.code != MCG_OK || !copiedKey) { return check; }
        const auto *face = resolve(copy, TopAbs_FACE, copiedKey);
        if (!face) { return status(); }
        // The merge qualifies the operand's preferred tag. A published
        // lineage key or a rigid alias is not itself part of that namespace.
        const auto &tags = preferredTags(*copy);
        const auto tag = std::find_if(tags.begin(), tags.end(), [&](const ShapeTag &entry) {
            return entry.shape.IsSame(*face);
        });
        if (tag == tags.end() || !resolve(copy, TopAbs_FACE, tag->key.c_str())) { return status(); }
        const auto key = patternPosition ? std::string(featureKey) + '/' + patternPosition : std::string(featureKey);
        const auto qualified = patternPositionKey(tag->key, joinedCopyScope(key, patternPosition != nullptr));
        const auto direct = subshapeKey("history", "direct", qualified);
        // Joined copy operands have qualified tags and no prior lineage. A
        // direct record proves the Boolean left just one descendant of this
        // face and did not merge it with another input's face.
        for (const auto &lineage : joined->faceLineage) {
            if (lineage.tag.key == direct) {
                *out = mcg_subshape_key(joined, MCG_FACE, lineage.tag.ordinal);
                break;
            }
        }
        return status();
    });
}

namespace {
MCGStatus validateFinishCavities(const TopoDS_Shape &solid) {
    if (shapeCount(solid, TopAbs_SHELL) < 2) { return status(); }
    // Fillet and chamfer can reuse the old cavity topology even when the new
    // exterior crosses it. Check on a private copy because OCCT marks topology.
    const auto copy = TopoDS::Solid(BRepBuilderAPI_Copy(solid, false, false).Shape());
    const auto shells = mapShapes(copy, TopAbs_SHELL);
    const auto exterior = BRepClass3d::OuterShell(copy);
    if (exterior.IsNull()) { return status(MCG_INVALID_SHAPE, "The finished solid has no valid exterior shell.", MCG_INPUT_AMOUNT); }
    BRepClass3d_SolidClassifier contains(BRepBuilderAPI_MakeSolid(exterior).Solid());
    std::vector<Bnd_Box> bounds(static_cast<size_t>(shells.Extent()) + 1);
    for (int i = 1; i <= shells.Extent(); ++i) {
        BRepBndLib::Add(shells(i), bounds[i], false);
        for (int prior = 1; prior < i; ++prior) {
            if (bounds[i].IsOut(bounds[prior])) { continue; }
            BRepAlgoAPI_Section section;
            if (!runBoolean(section, shells(i), shells(prior), false)) {
                return status(MCG_KERNEL_ERROR, "OCCT could not verify the finished cavity boundaries.", MCG_INPUT_AMOUNT);
            }
            if (TopExp_Explorer(section.Shape(), TopAbs_VERTEX).More()) {
                return status(MCG_INVALID_SHAPE, "This radius or distance makes a cavity touch or cross another boundary.", MCG_INPUT_AMOUNT);
            }
        }
        if (shells(i).IsSame(exterior)) { continue; }
        if (const TopExp_Explorer vertex(shells(i), TopAbs_VERTEX); vertex.More()) {
            // A connected boundary with no intersections is wholly in or out.
            contains.Perform(BRep_Tool::Pnt(TopoDS::Vertex(vertex.Current())), Precision::Confusion());
            if (contains.State() != TopAbs_IN) {
                return status(MCG_INVALID_SHAPE, "This radius or distance leaves a cavity outside the finished solid.", MCG_INPUT_AMOUNT);
            }
        }
    }
    return status();
}

std::unique_ptr<MCGBytes> contourEdgeKeys(const MCGShape *target, const ShapeMap &missing) {
    const auto targetEdges = mapShapes(target->solid, TopAbs_EDGE);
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

const NCollection_List<TopoDS_Shape> *finishNeighbors(const EdgeFaces &incident, const TopoDS_Edge &edge) {
    const auto *faces = incident.Seek(edge);
    return faces && faces->Size() == 2 && !BRep_Tool::Degenerated(edge) ? faces : nullptr;
}

bool bordersFinishFace(const EdgeFaces &incident, const TopoDS_Edge &edge, const TopoDS_Shape &face) {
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
    if (const auto check = oneValidSolid(finish.Shape(), measured); check.code != MCG_OK) { return check; }
    auto result = makeResultShape(soleSolid(finish.Shape()), target->bodyKey);
    result->remember(measured);
    if (const auto cavities = validateFinishCavities(result->solid); cavities.code != MCG_OK) { return cavities; }
    mapHistory(*result, finish, {target});
    const auto faces = mapShapes(result->solid, TopAbs_FACE);
    std::set<uint32_t> generated;
    if constexpr (std::is_same_v<Algorithm, BRepFilletAPI_MakeFillet>) {
        for (int surface = 1; surface <= finish.NbSurfaces(); ++surface) {
            for (const auto &face : finish.NewFaces(surface)) {
                if (const int ordinal = faces.FindIndex(face);
                    ordinal > 0 && BRepAdaptor_Surface(TopoDS::Face(face)).GetType() != GeomAbs_Plane) {
                    generated.insert(static_cast<uint32_t>(ordinal));
                }
            }
        }
        result->filletFaceKeys.assign(generated.begin(), generated.end());
    } else if constexpr (std::is_same_v<Algorithm, BRepFilletAPI_MakeChamfer>) {
        for (int contour = 1; contour <= finish.NbContours(); ++contour) {
            for (int member = 1; member <= finish.NbEdges(contour); ++member) {
                for (const auto &face : finish.Generated(finish.Edge(contour, member))) {
                    if (const int ordinal = faces.FindIndex(face); ordinal > 0) { generated.insert(static_cast<uint32_t>(ordinal)); }
                }
            }
        }
        result->chamferFaceKeys.assign(generated.begin(), generated.end());
    }
    *out = result.release();
    return status();
}

template <typename Algorithm>
MCGStatus finishEdges(const MCGShape *target, const char *const *edges, size_t count, double radius,
                      bool explicitTangentEdges, MCGShape **out, MCGBytes **missingKeys,
                      std::optional<ReferencedChamfer> chamfer = std::nullopt) {
    if (missingKeys) { *missingKeys = nullptr; }
    if (const auto r = initOut(out, "A shape output is required."); r.code != MCG_OK) { return r; }
    if (!target) { return status(MCG_MISSING_INPUT, "Select a target body.", MCG_INPUT_TARGET); }
    if (!edges || !count) { return status(MCG_MISSING_INPUT, "Select one or more edges.", MCG_INPUT_EDGES); }
    if (!dimension(radius)) {
        return status(MCG_INVALID_INPUT, "Enter a radius or distance between 0.001 and 100,000 mm.", MCG_INPUT_AMOUNT);
    }
    if (chamfer) {
        const auto value = chamfer->otherValue;
        if (chamfer->method == ReferencedChamfer::Method::twoDistances) {
            if (!dimension(value)) { return status(MCG_INVALID_INPUT, "Enter the other distance between 0.001 and 100,000 mm.", MCG_INPUT_AMOUNT); }
        } else if (!std::isfinite(value) || value < 0.000001 || value > kPi - 0.000001) {
            return status(MCG_INVALID_INPUT, "Enter an angle greater than 0° and less than 180°.", MCG_INPUT_CHAMFER_ANGLE);
        }
    }
    return guarded([&] {
        TopoDS_Face reference;
        EdgeFaces incident;
        if (chamfer) {
            const auto *face = chamfer->faceKey && *chamfer->faceKey ? resolve(target, TopAbs_FACE, chamfer->faceKey) : nullptr;
            if (!face) { return status(MCG_REFERENCE_ERROR, "Choose a persistent reference face on the chamfer body.", MCG_INPUT_SUPPORT); }
            gp_Pln plane;
            reference = TopoDS::Face(*face);
            if (!supportPlane(reference, plane)) {
                return status(MCG_REFERENCE_ERROR, "The chamfer reference face must be planar.", MCG_INPUT_SUPPORT);
            }
            incident = edgeFaceMap(target->solid);
        }
        Algorithm fillet(target->solid);
        ShapeMap selection;
        std::vector<int> contours;
        contours.reserve(count);
        for (size_t i = 0; i < count; ++i) {
            const auto *edge = resolve(target, TopAbs_EDGE, edges[i]);
            if (!edge) { return status(MCG_REFERENCE_ERROR, "A selected edge is missing or ambiguous.", MCG_INPUT_EDGES, i + 1); }
            const auto &selected = TopoDS::Edge(*edge);
            if constexpr (std::is_same_v<Algorithm, BRepFilletAPI_MakeChamfer>) {
                if (chamfer) {
                    if (!bordersFinishFace(incident, selected, reference)) {
                        return status(MCG_REFERENCE_ERROR, "The reference face must border every selected edge.", MCG_INPUT_SUPPORT);
                    }
                    if (chamfer->method == ReferencedChamfer::Method::distanceAngle) {
                        fillet.AddDA(radius, chamfer->otherValue, selected, reference);
                    } else {
                        fillet.Add(radius, chamfer->otherValue, selected, reference);
                    }
                } else { fillet.Add(radius, selected); }
            } else { fillet.Add(radius, selected); }
            const int contour = fillet.Contour(selected);
            if (contour == 0) {
                return status(MCG_UNSUPPORTED_TOPOLOGY, "The marked edge cannot be rounded or beveled.", MCG_INPUT_EDGES, i + 1);
            }
            if (explicitTangentEdges) { selection.Add(selected); contours.push_back(contour); }
        }
        // Only build contours whose tangent members were all explicitly selected.
        std::set<int> checkedContours;
        ShapeMap missing;
        size_t firstIncomplete = 0;
        for (size_t i = 0; i < contours.size(); ++i) {
            const int contour = contours[i];
            if (!checkedContours.insert(contour).second) { continue; }
            for (int member = 1; member <= fillet.NbEdges(contour); ++member) {
                const auto &edge = fillet.Edge(contour, member);
                if (chamfer && !bordersFinishFace(incident, edge, reference)) {
                    return status(MCG_REFERENCE_ERROR, "The reference face must border the entire tangent contour.", MCG_INPUT_SUPPORT);
                }
                if (!selection.Contains(edge)) {
                    if (!firstIncomplete) { firstIncomplete = i + 1; }
                    missing.Add(edge);
                }
            }
        }
        if (firstIncomplete) {
            if (missingKeys) { *missingKeys = contourEdgeKeys(target, missing).release(); }
            return status(MCG_UNSUPPORTED_TOPOLOGY, "Select all tangent edges in this contour.", MCG_INPUT_EDGES, firstIncomplete);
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
    if (!shape) { return status(MCG_REFERENCE_ERROR, "The fillet edge is missing or ambiguous.", MCG_INPUT_EDGES, 1); }
    const auto &edge = TopoDS::Edge(*shape);
    if (!isGeometricEdge(edge)) { return status(MCG_UNSUPPORTED_TOPOLOGY, "Choose a regular edge for a variable radius.", MCG_INPUT_EDGES, 1); }
    fillet.Add(edge);
    contour.index = fillet.Contour(edge);
    if (!contour.index || fillet.NbEdges(contour.index) < 1) {
        return status(MCG_UNSUPPORTED_TOPOLOGY, "This edge does not bound two faces that can be rounded.", MCG_INPUT_EDGES, 1);
    }
    contour.endpoints = {fillet.FirstVertex(contour.index), fillet.LastVertex(contour.index)};
    if (contour.endpoints[0].IsNull() || contour.endpoints[1].IsNull()) {
        return status(MCG_REFERENCE_ERROR, "The tangent chain needs two identifiable ends.", MCG_INPUT_SUPPORT);
    }
    if (contour.endpoints[0].IsSame(contour.endpoints[1])) {
        return status(MCG_UNSUPPORTED_TOPOLOGY, "Variable Radius needs an open tangent chain with two distinct ends.", MCG_INPUT_EDGES, 1);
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
            return status(MCG_UNSUPPORTED_TOPOLOGY, "Choose a tangent chain with distinct, nondegenerate spans.", MCG_INPUT_EDGES, 1);
        }
        if (!isGeometricEdge(span)) {
            return status(MCG_UNSUPPORTED_TOPOLOGY, "Choose a tangent chain with regular edges.", MCG_INPUT_EDGES, 1);
        }
        if (const auto type = BRepAdaptor_Curve(span).GetType(); type != GeomAbs_Line && type != GeomAbs_Circle) {
            return status(MCG_UNSUPPORTED_TOPOLOGY, "Variable Radius supports tangent chains of straight and circular edges.", MCG_INPUT_EDGES, 1);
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
MCGStatus mcg_face_blend(const MCGShape *target, const char *first, const char *second, double radius, MCGShape **out) {
    if (!out) { return status(MCG_INVALID_INPUT, "A face blend requires an output."); }
    *out = nullptr;
    if (!target || !first || !second || !dimension(radius)) {
        return status(MCG_INVALID_INPUT, "Choose two adjacent faces and a positive radius.", MCG_INPUT_AMOUNT);
    }
    return guarded([&] {
        const auto *a = resolve(target, TopAbs_FACE, first), *b = resolve(target, TopAbs_FACE, second);
        if (!a || !b || a->IsSame(*b)) {
            return status(MCG_REFERENCE_ERROR, "Choose two distinct persistent faces.", MCG_INPUT_SUPPORT);
        }
        // Rediscover the whole shared boundary at rebuild, even after an upstream
        // pocket splits it. A tangent continuation onto an unrelated face needs
        // explicit edge selection and should never become part of this blend.
        const auto left = mapShapes(*a, TopAbs_EDGE), right = mapShapes(*b, TopAbs_EDGE);
        BRepFilletAPI_MakeFillet blend(target->solid);
        for (int i = 1; i <= left.Extent(); ++i) {
            if (!right.Contains(left(i))) { continue; }
            const auto &edge = TopoDS::Edge(left(i));
            if (!blend.Contour(edge)) { blend.Add(radius, edge); }
            const int contour = blend.Contour(edge);
            if (!contour) { return status(MCG_UNSUPPORTED_TOPOLOGY, "These faces have no sharp corner to blend.", MCG_INPUT_SUPPORT); }
            for (int j = 1; j <= blend.NbEdges(contour); ++j) {
                const auto &member = blend.Edge(contour, j);
                if (!left.Contains(member) || !right.Contains(member)) {
                    return status(MCG_UNSUPPORTED_TOPOLOGY, "The blend continues beyond this face pair. Use Fillet for the whole tangent chain.", MCG_INPUT_SUPPORT);
                }
            }
        }
        if (!blend.NbContours()) { return status(MCG_UNSUPPORTED_TOPOLOGY, "Choose two faces sharing an edge.", MCG_INPUT_SUPPORT); }
        return buildEdgeFinish(target, blend, "Reduce the radius or choose a different pair of faces.", out);
    });
}

MCGStatus mcg_variable_fillet_contour(const MCGShape *target, const char *edge,
                                     MCGFilletEndpoint *start, MCGFilletEndpoint *end, size_t *edgeCount) {
    if (edgeCount) { *edgeCount = 0; }
    if (!start || !end || start == end) { return status(MCG_INVALID_INPUT, "Two endpoint outputs are required."); }
    *start = {}; *end = {};
    if (!target) { return status(MCG_MISSING_INPUT, "Select a target body.", MCG_INPUT_TARGET); }
    return guarded([&] {
        BRepFilletAPI_MakeFillet fillet(target->solid);
        VariableFilletContour contour;
        if (const auto selection = prepareVariableFillet(target, edge, fillet, contour); selection.code != MCG_OK) { return selection; }
        const auto vertices = mapShapes(target->solid, TopAbs_VERTEX);
        std::array<MCGFilletEndpoint, 2> resolved;
        for (size_t i = 0; i < 2; ++i) {
            const auto &endpoint = contour.endpoints[i];
            const auto ordinal = static_cast<uint32_t>(vertices.FindIndex(endpoint));
            const auto *key = ordinal ? mcg_subshape_key(target, MCG_VERTEX, ordinal) : nullptr;
            const auto *vertex = resolve(target, TopAbs_VERTEX, key);
            if (!vertex || !vertex->IsSame(endpoint)) {
                return status(MCG_REFERENCE_ERROR, "Choose a tangent chain with two persistent ends.", MCG_INPUT_SUPPORT);
            }
            resolved[i] = {key, toPoint(BRep_Tool::Pnt(endpoint))};
        }
        *start = resolved[0]; *end = resolved[1];
        if (edgeCount) { *edgeCount = contour.spanEnds.size(); }
        return status();
    });
}

MCGStatus mcg_corner_fillet(const MCGShape *target, const char *const *edges, size_t count, double radius,
                            const MCGCornerArm *arms, MCGShape **out) {
    if (const auto r = initOut(out, "A shape output is required."); r.code != MCG_OK) { return r; }
    if (!target || !edges || count != 3 || !arms || !dimension(radius)) {
        return status(MCG_INVALID_INPUT, "Choose three edges meeting at a vertex and a corner radius.", MCG_INPUT_EDGES);
    }
    return guarded([&] {
        BRepFilletAPI_MakeFillet fillet(target->solid);
        std::array<VariableFilletContour, 3> paths;
        std::set<int> seen;
        for (size_t i = 0; i < paths.size(); ++i) {
            auto &path = paths[i];
            if (!edges[i]) { return status(MCG_MISSING_INPUT, "Choose three edges.", MCG_INPUT_EDGES, i + 1); }
            if (const auto r = prepareVariableFillet(target, edges[i], fillet, path); r.code != MCG_OK) { return r; }
            if (!seen.insert(path.index).second || path.spanEnds.size() != 1) {
                return status(MCG_UNSUPPORTED_TOPOLOGY, "Choose three distinct edges without tangent extensions.", MCG_INPUT_EDGES, i + 1);
            }
            if (!dimension(arms[i].radius) || !dimension(arms[i].setback) ||
                arms[i].setback <= radius || arms[i].setback > fillet.Length(path.index) + Precision::Confusion()) {
                return status(MCG_INVALID_INPUT, "Set each setback above the corner radius and within the edge length.", MCG_INPUT_EDGES, i + 1);
            }
        }
        TopoDS_Vertex vertex;
        for (const auto &v : paths[0].endpoints) {
            if (std::all_of(paths.begin() + 1, paths.end(), [&](const auto &p) {
                return v.IsSame(p.endpoints[0]) || v.IsSame(p.endpoints[1]);
            })) {
                if (!vertex.IsNull()) { return status(MCG_INVALID_INPUT, "Choose edges sharing just one vertex.", MCG_INPUT_EDGES); }
                vertex = v;
            }
        }
        if (vertex.IsNull()) { return status(MCG_INVALID_INPUT, "The three fillet edges must meet at one corner.", MCG_INPUT_EDGES); }

        // Solve all three contours together. Hold the shared radius for the
        // corner patch, then ease to each arm radius at its own setback.
        for (size_t i = 0; i < paths.size(); ++i) {
            const auto &path = paths[i];
            const auto &arm = arms[i];
            if (arm.radius == radius) { fillet.SetRadius(radius, path.index, 1); continue; }
            const double length = fillet.Length(path.index);
            const bool reversed = path.endpoints[1].IsSame(vertex);
            const auto end = std::min(length, arm.setback);
            std::vector<gp_Pnt2d> samples;
            const auto append = [&](double x, double r) {
                samples.emplace_back(reversed ? 1 - x / length : x / length, r);
            };
            if (end - radius < 0.001) {
                return status(MCG_INVALID_INPUT, "Leave at least 0.001 mm between corner radius and setback.", MCG_INPUT_EDGES, i + 1);
            }
            // Resolve the flat spans near each endpoint too. A very long
            // final span can otherwise overshoot the requested arm radius.
            const auto step = (end - radius) / 32;
            for (double dx = radius; dx > step; dx *= 0.5) { append(radius - dx, radius); }
            if (samples.empty()) { append(0, radius); }
            for (int j = 0; j <= 32; ++j) {
                const double t = j / 32.;
                append(radius + t * (end - radius), radius + (arm.radius - radius) * t * t * (3 - 2 * t));
            }
            if (length - end > Precision::Confusion()) {
                for (double dx = step; dx < (length - end) * 0.75; dx *= 2) { append(end + dx, arm.radius); }
                append(length, arm.radius);
            }
            if (reversed) { std::reverse(samples.begin(), samples.end()); }
            NCollection_Array1<gp_Pnt2d> law(1, int(samples.size()));
            for (int j = 1; j <= law.Length(); ++j) { law.SetValue(j, samples[j-1]); }
            fillet.SetRadius(law, path.index, 1);
        }
        return buildEdgeFinish(target, fillet, "The three blends cannot meet. Increase the setbacks or reduce the radii.", out);
    });
}

MCGStatus mcg_variable_fillet_with_stations(const MCGShape *target, const char *edge,
                                          const char *startVertex, const char *endVertex,
                                          double startRadius, double endRadius,
                                          const MCGFilletStation *stations, size_t count, MCGShape **out) {
    if (const auto r = initOut(out, "A shape output is required."); r.code != MCG_OK) { return r; }
    if (!target) { return status(MCG_MISSING_INPUT, "Select a target body.", MCG_INPUT_TARGET); }
    if (!dimension(startRadius)) {
        return status(MCG_INVALID_INPUT, "Enter a start radius between 0.001 and 100,000 mm.", MCG_INPUT_AMOUNT);
    }
    if (!dimension(endRadius)) {
        return status(MCG_INVALID_INPUT, "Enter an end radius between 0.001 and 100,000 mm.", MCG_INPUT_FILLET_END_RADIUS);
    }
    if (count > 8 || (count && !stations)) {
        return status(MCG_INVALID_INPUT, "Supply up to eight interior fillet radii.", MCG_INPUT_FILLET_MIDDLE_RADIUS);
    }
    for (size_t i = 0; i < count; ++i) {
        if (!dimension(stations[i].radius)) {
            return status(MCG_INVALID_INPUT, "Enter a station radius between 0.001 and 100,000 mm.",
                          MCG_INPUT_FILLET_MIDDLE_RADIUS, i + 1);
        }
        const double percent = stations[i].percent;
        if (!(percent >= 1.0 && percent <= 99.0) || (i && percent <= stations[i - 1].percent)) {
            return status(MCG_INVALID_INPUT, "Place the stations in increasing order from 1% to 99% along the path.",
                          MCG_INPUT_FILLET_MIDDLE_PERCENT, i + 1);
        }
    }
    return guarded([&] {
        BRepFilletAPI_MakeFillet fillet(target->solid);
        VariableFilletContour contour;
        if (const auto selection = prepareVariableFillet(target, edge, fillet, contour); selection.code != MCG_OK) { return selection; }
        const auto *start = resolve(target, TopAbs_VERTEX, startVertex), *end = resolve(target, TopAbs_VERTEX, endVertex);
        const bool forward = start && end && contour.endpoints[0].IsSame(*start) && contour.endpoints[1].IsSame(*end);
        const bool backward = start && end && contour.endpoints[0].IsSame(*end) && contour.endpoints[1].IsSame(*start);
        if (!forward && !backward) {
            return status(MCG_REFERENCE_ERROR, "The saved endpoints no longer bound this tangent chain. Choose its current ends.", MCG_INPUT_SUPPORT);
        }
        const auto first = forward ? startRadius : endRadius, last = forward ? endRadius : startRadius;
        // Work in OCCT contour order, keeping each radius paired with its position.
        struct Knot { double position, radius; };
        std::vector<Knot> profile{{0.0, first}};
        bool constant = first == last;
        for (size_t i = 0; i < count; ++i) {
            const auto &station = stations[forward ? i : count - 1 - i];
            const double position = (forward ? station.percent : 100.0 - station.percent) / 100.0;
            if (position <= profile.back().position) {
                return status(MCG_UNSUPPORTED_TOPOLOGY, "Move the fillet stations farther apart.", MCG_INPUT_FILLET_MIDDLE_PERCENT);
            }
            profile.push_back({position, station.radius});
            constant = constant && station.radius == first;
        }
        profile.push_back({1.0, last});
        // Each cubic stays between its two radii and has zero slope at both
        // stations. With no interior stations retain the original linear law.
        const auto radiusAt = [&](double t) {
            if (!count) { return (1.0 - t) * first + t * last; }
            size_t i = 1;
            while (i <= count && profile[i].position <= t) { ++i; }
            const auto &a = profile[i - 1], &b = profile[i];
            const double u = (t - a.position) / (b.position - a.position);
            const double blend = u * u * (3.0 - 2.0 * u);
            return a.radius + (b.radius - a.radius) * blend;
        };
        for (size_t span = 0; span < contour.spanEnds.size(); ++span) {
            const int index = static_cast<int>(span) + 1;
            if (constant) {
                fillet.SetRadius(first, contour.index, index);
                continue;
            }
            // Split at every station inside this edge. A station at a tangent
            // join is already sampled at the endpoints of its adjacent edges.
            const double spanStart = span ? contour.spanEnds[span - 1] : 0.0;
            const double spanEnd = contour.spanEnds[span];
            const double width = spanEnd - spanStart;
            std::vector<double> cuts{spanStart};
            for (size_t i = 1; i <= count; ++i) {
                const double local = (profile[i].position - spanStart) / width;
                if (local > 1e-6 && local < 1.0 - 1e-6) { cuts.push_back(profile[i].position); }
            }
            cuts.push_back(spanEnd);
            const auto steps = [&](size_t i) {
                return std::max(cuts.size() > 2 ? 8 : 2, static_cast<int>(std::ceil(64 * (cuts[i] - cuts[i - 1]))));
            };
            int samples = 1;
            for (size_t i = 1; i < cuts.size(); ++i) { samples += steps(i); }
            NCollection_Array1<gp_Pnt2d> radii(1, samples);
            int sample = 1;
            radii.SetValue(sample, gp_Pnt2d(0.0, radiusAt(spanStart)));
            for (size_t i = 1; i < cuts.size(); ++i) {
                const double from = (cuts[i - 1] - spanStart) / width, to = (cuts[i] - spanStart) / width;
                const int intervals = steps(i);
                for (int j = 1; j <= intervals; ++j) {
                    const double local = j == intervals ? to : from + (to - from) * j / intervals;
                    if (local <= radii.Value(sample).X()) {
                        return status(MCG_UNSUPPORTED_TOPOLOGY, "Move the fillet stations farther apart.", MCG_INPUT_FILLET_MIDDLE_PERCENT);
                    }
                    const double t = j == intervals ? cuts[i] : (1.0 - local) * spanStart + local * spanEnd;
                    radii.SetValue(++sample, gp_Pnt2d(local, radiusAt(t)));
                }
            }
            fillet.SetRadius(radii, contour.index, index);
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
    if (const auto r = initOrdinalOutput(ordinals, capacity, count, "A face count and a valid ordinal buffer are required."); r.code != MCG_OK) { return r; }
    if (!target) { return status(MCG_MISSING_INPUT, "Select a target body.", MCG_INPUT_TARGET); }
    if (!edges || !edgeCount) { return status(MCG_MISSING_INPUT, "Select one or more edges.", MCG_INPUT_EDGES); }
    return guarded([&] {
        const auto incident = edgeFaceMap(target->solid);
        ShapeMap common;
        for (size_t i = 0; i < edgeCount; ++i) {
            const auto *edge = resolve(target, TopAbs_EDGE, edges[i]);
            if (!edge) { return status(MCG_REFERENCE_ERROR, "A selected edge is missing or ambiguous.", MCG_INPUT_EDGES, i + 1); }
            ShapeMap next;
            if (const auto *faces = finishNeighbors(incident, TopoDS::Edge(*edge))) {
                for (const auto &face : *faces) { if (i == 0 || common.Contains(face)) { next.Add(face); } }
            }
            common = std::move(next);
        }
        const auto faces = mapShapes(target->solid, TopAbs_FACE);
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
        return writeBuffer(matches, ordinals, capacity, count, "The face ordinal buffer is too small.");
    });
}
MCGStatus mcg_chamfer_two_distances(const MCGShape *target, const char *const *edges, size_t count,
                                    const char *referenceFace, double distance, double otherDistance,
                                    MCGShape **out, MCGBytes **missingKeys) {
    return finishEdges<BRepFilletAPI_MakeChamfer>(target, edges, count, distance, true, out, missingKeys,
                                                 ReferencedChamfer{referenceFace, ReferencedChamfer::Method::twoDistances, otherDistance});
}
MCGStatus mcg_chamfer_distance_angle(const MCGShape *target, const char *const *edges, size_t count,
                                    const char *referenceFace, double distance, double angle,
                                    MCGShape **out, MCGBytes **missingKeys) {
    return finishEdges<BRepFilletAPI_MakeChamfer>(target, edges, count, distance, true, out, missingKeys,
                                                 ReferencedChamfer{referenceFace, ReferencedChamfer::Method::distanceAngle, angle});
}

namespace {
gp_Trsf worldAxisRotation(size_t axis, double angle) {
    constexpr double quarterTurn = kPi / 2;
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
    const auto cosine = halfTurn ? -1.0 : 0.0, sine = halfTurn ? 0.0 : std::copysign(1.0, reduced);
    const auto first = (axis + 1) % 3, second = (axis + 2) % 3;
    std::array<std::array<double, 3>, 3> m{};
    m[axis][axis] = 1; m[first][first] = m[second][second] = cosine;
    m[first][second] = -sine; m[second][first] = sine;
    rotation.SetValues(m[0][0], m[0][1], m[0][2], 0, m[1][0], m[1][1], m[1][2], 0, m[2][0], m[2][1], m[2][2], 0);
    rotation.SetForm(gp_Rotation);
    return rotation;
}

gp_Trsf worldAxesTransform(MCGPoint rotation, MCGPoint translation, MCGPoint pivot) {
    auto transform = worldAxisRotation(2, rotation.z) * worldAxisRotation(1, rotation.y) * worldAxisRotation(0, rotation.x);
    auto offset = toVec(translation);
    if (pivot.x != 0 || pivot.y != 0 || pivot.z != 0) {
        const auto center = toPnt(pivot);
        offset += gp_Vec(center.Transformed(transform), center);
    }
    transform.SetTranslationPart(offset);
    return transform;
}

bool aliasRigidSubshapes(MCGShape &output, const MCGShape &input, const BRepBuilderAPI_Transform &operation) {
    const auto originals = maps(input.solid), transformed = maps(output.solid);
    const auto inputOwners = uniqueKeyOrdinals(input, originals), outputOwners = uniqueKeyOrdinals(output, transformed);
    bool added = false, sameOrdinals = true;
    for (size_t slot = 0; slot < selectable.size(); ++slot) {
        const auto &source = originals[slot], &destination = transformed[slot];
        if (source.Extent() != destination.Extent()) { sameOrdinals = false; continue; }
        // Require a bijection from OCCT's exact history for this subshape type.
        std::vector<int> counterpart(source.Extent() + 1);
        std::vector<bool> assigned(destination.Extent() + 1);
        bool bijective = true;
        for (int index = 1; index <= source.Extent(); ++index) {
            const auto mapped = destination.FindIndex(operation.ModifiedShape(source(index)));
            if (mapped != index) { sameOrdinals = false; }
            if (!mapped || assigned[mapped]) { bijective = false; break; }
            counterpart[index] = mapped; assigned[mapped] = true;
        }
        if (!bijective) { continue; }
        const size_t before = output.rigidReferenceAliases.size();
        for (const auto &[key, original] : inputOwners[slot]) {
            if (!original || outputOwners[slot].count(key)) { continue; }
            const auto mapped = counterpart[original];
            output.rigidReferenceAliases.push_back({destination(mapped), key, static_cast<uint32_t>(mapped)});
            added = true;
        }
        std::sort(output.rigidReferenceAliases.begin() + static_cast<ptrdiff_t>(before), output.rigidReferenceAliases.end(),
                  [](const auto &a, const auto &b) { return a.key < b.key; });
    }
    if (added) { output.invalidateLookupCache(); }
    return sameOrdinals;
}

MCGStatus publishTransformedSolid(const MCGShape &target, const gp_Trsf &transform,
                                 const char *failure, MCGShape **out, MCGRigidInstance *instance = nullptr) {
    // A direct, unit rigid transform preserves the source solid's volume.
    // Integrating reoriented trimmed splines can otherwise vary with the
    // world-space quadrature plane. Revalidate topology and bounds in world space.
    std::optional<double> rigidVolume;
    const bool rigid = transform.ScaleFactor() == 1 && !transform.IsNegative();
    bool nearBoundary = false;
    if (rigid) {
        MCGProperties source{};
        if (const auto check = oneValidSolid(target, source); check.code != MCG_OK) { return check; }
        rigidVolume = source.volume;
        const auto &tr = transform.TranslationPart();
        const double maxRadius = std::sqrt(
            std::max(source.minimum.x * source.minimum.x, source.maximum.x * source.maximum.x) +
            std::max(source.minimum.y * source.minimum.y, source.maximum.y * source.maximum.y) +
            std::max(source.minimum.z * source.minimum.z, source.maximum.z * source.maximum.z));
        const double maxMove = std::max({std::abs(tr.X()), std::abs(tr.Y()), std::abs(tr.Z())});
        nearBoundary = maxRadius + maxMove >= kEnvelopeLimit - 1.0;
    }
    const bool fastRigid = rigid && !nearBoundary && transform.Form() != gp_Identity && target.solid.ShapeType() == TopAbs_SOLID;
    BRepBuilderAPI_Transform operation(target.solid, transform, !fastRigid);
    if (!operation.IsDone()) { return status(MCG_KERNEL_ERROR, failure); }
    const TopLoc_Location location = fastRigid
        ? operation.Shape().Location() * target.solid.Location().Inverted() : TopLoc_Location(transform);
    MCGProperties measured{};
    std::unique_ptr<MCGShape> result;
    if (fastRigid) {
        result = makeResultShape(TopoDS_Shape{}, target.bodyKey);
        if (const auto check = locateVerifiedSolid(target, location, *result, measured, true); check.code != MCG_OK) { return check; }
    } else {
        if (const auto check = oneValidSolid(operation.Shape(), measured, kEnvelopeLimit, rigidVolume); check.code != MCG_OK) { return check; }
        result = makeResultShape(soleSolid(operation.Shape()), target.bodyKey);
        result->rigidVolume = rigidVolume;
        result->remember(measured);
    }
    if (rigidVolume) { placeGear(target, transform, *result); }
    if (rigidVolume && target.prismEnvelope) {
        guarded([&] {
            const auto &original = *target.prismEnvelope;
            result->prismEnvelope = MCGShape::PrismEnvelope{original.startCap.Moved(location), original.depth};
            return status();
        });
    }
    mapHistory(*result, operation, {&target});
    const bool preservesOrdinals = !transform.IsNegative() && aliasRigidSubshapes(*result, target, operation);
    if (fastRigid) {
        result->coilGrid = target.coilGrid;
        result->filletFaceKeys = target.filletFaceKeys;
        result->chamferFaceKeys = target.chamferFaceKeys;
    } else if (target.coilGrid || !target.filletFaceKeys.empty() || !target.chamferFaceKeys.empty()) {
        const auto originalFaces = mapShapes(target.solid, TopAbs_FACE),
                   transformedFaces = mapShapes(result->solid, TopAbs_FACE);
        if (target.coilGrid) {
            auto grid = *target.coilGrid;
            const auto scale = std::abs(transform.ScaleFactor());
            grid.wireRadius *= scale;
            grid.bendScale *= scale;
            for (auto &key : grid.faces) {
                if (!key) { continue; }
                key = transformedFaces.FindIndex(operation.ModifiedShape(originalFaces(static_cast<int>(key))));
                if (!key) { return status(MCG_KERNEL_ERROR, "Could not map a transformed coil face."); }
            }
            result->coilGrid = grid;
        }
        const auto mapFaces = [&](const std::vector<uint32_t> &source, std::vector<uint32_t> &destination) {
            for (const auto face : source) {
                const auto mapped = transformedFaces.FindIndex(operation.ModifiedShape(originalFaces(static_cast<int>(face))));
                if (mapped) { destination.push_back(static_cast<uint32_t>(mapped)); }
            }
        };
        mapFaces(target.filletFaceKeys, result->filletFaceKeys);
        mapFaces(target.chamferFaceKeys, result->chamferFaceKeys);
    }
    if (instance) {
        const auto &basis = transform.VectorialPart();
        *instance = {measured, toPoint(basis.Column(1)), toPoint(basis.Column(2)), toPoint(basis.Column(3)),
                     toPoint(transform.TranslationPart()), preservesOrdinals && rigidVolume.has_value()};
    }
    *out = result.release();
    return status();
}
MCGStatus initTransformTarget(const MCGShape *target, const char *missingTarget, MCGShape **out) {
    if (const auto r = initOut(out); r.code != MCG_OK) { return r; }
    return target ? status() : status(MCG_MISSING_INPUT, missingTarget, MCG_INPUT_TARGET);
}
}

MCGStatus mcg_transform(const MCGShape *target, MCGPoint rotation, MCGPoint translation, MCGShape **out) {
    return mcg_transform_instance(target, rotation, translation, nullptr, out);
}

MCGStatus mcg_transform_instance(const MCGShape *target, MCGPoint rotation, MCGPoint translation,
                                 MCGRigidInstance *instance, MCGShape **out) {
    if (const auto r = initTransformTarget(target, "Select a body to move.", out); r.code != MCG_OK) { return r; }
    if (!isFinite(rotation) || !isFinite(translation)) {
        return status(MCG_INVALID_INPUT, "Enter finite rotation and translation values.");
    }
    return guarded([&] {
        return publishTransformedSolid(*target, worldAxesTransform(rotation, translation, {}),
                                       "OCCT could not move the body.", out, instance);
    });
}

MCGStatus mcg_scale_body(const MCGShape *target, double factor, MCGPoint pivot, MCGShape **out) {
    if (const auto r = initTransformTarget(target, "Select a body to scale.", out); r.code != MCG_OK) { return r; }
    if (!std::isfinite(factor) || factor <= 0 || factor == 1) {
        return status(MCG_INVALID_INPUT, "Enter a finite, positive scale factor other than 1.", MCG_INPUT_AMOUNT);
    }
    if (!inEnvelope(pivot)) { return status(MCG_INVALID_INPUT, "The scale pivot exceeds the modeling envelope."); }
    auto scaled = guarded([&] {
        gp_Trsf transform;
        transform.SetScale(toPnt(pivot), factor);
        if (!isFinite(toPoint(transform.TranslationPart()))) {
            return status(MCG_INVALID_INPUT, "The factor and pivot produce an out-of-range scale.");
        }
        return publishTransformedSolid(*target, transform, "OCCT could not scale the body.", out);
    });
    if (scaled.code != MCG_OK) { scaled.input = MCG_INPUT_AMOUNT; }
    return scaled;
}

MCGStatus mcg_interference_pose(const MCGShape *target, MCGPoint rotation, MCGPoint translation, MCGPoint pivot,
                                MCGProperties *measured, MCGShape **out) {
    if (out) { *out = nullptr; }
    if (!out || !measured || !target || !isFinite(rotation) || !isFinite(translation) || !isFinite(pivot)) {
        return status(MCG_INVALID_INPUT, "Choose a body and finite interference pose.");
    }
    *measured = {};
    return guarded([&] {
        MCGProperties stock{};
        if (const auto check = oneValidSolid(*target, stock); check.code != MCG_OK) { return check; }
        const auto transform = worldAxesTransform(rotation, translation, pivot);
        if (!isFinite(toPoint(transform.TranslationPart())) || transform.IsNegative() || transform.ScaleFactor() != 1) {
            return status(MCG_INVALID_INPUT, "Use a finite rigid pose.");
        }
        // Interference never edits the input. A location can share the
        // immutable topology and skip duplicating curves or mapping history.
        auto placed = std::make_unique<MCGShape>();
        const TopLoc_Location location(transform);
        if (const auto check = locateVerifiedSolid(*target, location, *placed, *measured); check.code != MCG_OK) { return check; }
        placeGear(*target, transform, *placed);
        if (target->prismEnvelope) {
            const auto &cap = *target->prismEnvelope;
            placed->prismEnvelope = MCGShape::PrismEnvelope{cap.startCap.Moved(location), cap.depth};
        }
        *out = placed.release();
        return status();
    });
}

MCGStatus mcg_transform_with_pivot(const MCGShape *target, MCGPoint rotation, MCGPoint translation, MCGPoint pivot,
                                   MCGQuaternion *resolvedRotation, MCGPoint *resolvedTranslation, MCGShape **out) {
    if (const auto r = initTransformTarget(target, "Select a body to move.", out); r.code != MCG_OK) { return r; }
    if (!resolvedRotation || !resolvedTranslation || !isFinite(rotation) || !isFinite(translation) || !isFinite(pivot)) {
        return status(MCG_INVALID_INPUT, "Enter finite rotation, translation, and pivot values.");
    }
    return guarded([&] {
        const auto transform = worldAxesTransform(rotation, translation, pivot);
        const auto offset = toPoint(transform.TranslationPart());
        if (!isFinite(offset)) { return status(MCG_INVALID_INPUT, "The pivot and translation produce an out-of-range move."); }
        const auto quaternion = transform.GetRotation();
        const auto published = publishTransformedSolid(*target, transform, "OCCT could not move the body.", out);
        if (published.code == MCG_OK) {
            *resolvedRotation = {quaternion.X(), quaternion.Y(), quaternion.Z(), quaternion.W()};
            *resolvedTranslation = offset;
        }
        return published;
    });
}

MCGStatus mcg_transform_quaternion(const MCGShape *target, MCGQuaternion rotation, MCGPoint translation, MCGShape **out) {
    return mcg_transform_quaternion_instance(target, rotation, translation, nullptr, out);
}

MCGStatus mcg_transform_quaternion_instance(const MCGShape *target, MCGQuaternion rotation, MCGPoint translation,
                                            MCGRigidInstance *instance, MCGShape **out) {
    if (const auto r = initTransformTarget(target, "Select a body to move.", out); r.code != MCG_OK) { return r; }
    gp_Trsf transform;
    if (!parseQuaternionTransform(rotation, translation, transform)) {
        return status(MCG_INVALID_INPUT, "The face placement requires a finite translation and a nonzero rotation quaternion.");
    }
    return guarded([&] { return publishTransformedSolid(*target, transform, "OCCT could not align the body.", out, instance); });
}

MCGStatus mcg_rotate_about(const MCGShape *target, MCGPoint origin, MCGPoint normal, double angle, MCGShape **out) {
    return mcg_rotate_about_instance(target, origin, normal, angle, nullptr, out);
}

MCGStatus mcg_rotate_about_instance(const MCGShape *target, MCGPoint origin, MCGPoint normal, double angle,
                                    MCGRigidInstance *instance, MCGShape **out) {
    if (const auto r = initTransformTarget(target, "Select a body to rotate.", out); r.code != MCG_OK) { return r; }
    gp_Pnt pivot; gp_Dir direction;
    if (!parseOriginNormal(origin, normal, pivot, direction)) {
        return status(MCG_INVALID_INPUT, "Select a finite rotation axis with a nonzero direction.", MCG_INPUT_SUPPORT);
    }
    if (!std::isfinite(angle)) { return status(MCG_INVALID_INPUT, "Enter a finite rotation angle.", MCG_INPUT_AMOUNT); }
    return guarded([&] {
        const std::array<double, 3> components{normal.x, normal.y, normal.z};
        const double sweep = std::remainder(angle, kTwoPi);
        gp_Trsf transform;
        if (std::count(components.begin(), components.end(), 0.0) == 2) {
            // Preserve exact cardinal quarter turns even when the pivot is displaced.
            const auto axis = std::find_if(components.begin(), components.end(), [](double v) { return v != 0; });
            transform = worldAxisRotation(static_cast<size_t>(axis - components.begin()), *axis < 0 ? -sweep : sweep);
            transform.SetTranslationPart(gp_Vec(pivot.Transformed(transform), pivot));
        } else {
            transform.SetRotation(gp_Ax1(pivot, direction), sweep);
        }
        if (!isFinite(toPoint(transform.TranslationPart()))) {
            return status(MCG_INVALID_SHAPE, "The rotated shape exceeds the modeling envelope.");
        }
        return publishTransformedSolid(*target, transform, "OCCT could not rotate the body.", out, instance);
    });
}

MCGStatus mcg_reflect(const MCGShape *target, MCGPoint origin, MCGPoint normal, MCGShape **out) {
    if (const auto r = initTransformTarget(target, "Select a body to mirror.", out); r.code != MCG_OK) { return r; }
    gp_Pnt pivot; gp_Dir direction;
    if (!parseOriginNormal(origin, normal, pivot, direction)) {
        return status(MCG_INVALID_INPUT, "Select a finite mirror plane with a nonzero normal.", MCG_INPUT_SUPPORT);
    }
    return guarded([&] {
        gp_Trsf transform;
        transform.SetMirror(gp_Ax2(pivot, direction));
        if (!isFinite(toPoint(transform.TranslationPart()))) {
            return status(MCG_INVALID_SHAPE, "The reflected shape exceeds the modeling envelope.");
        }
        return publishTransformedSolid(*target, transform, "OCCT could not mirror the body.", out);
    });
}

MCGStatus mcg_reflect_join_with_copy(const MCGShape *target, MCGPoint origin, MCGPoint normal, const char *seed,
                                    MCGShape **out, MCGShape **reflectedCopy) {
    if (reflectedCopy) { *reflectedCopy = nullptr; }
    if (const auto r = initOut(out, "A shape output is required."); r.code != MCG_OK) { return r; }
    if (out == reflectedCopy) { return status(MCG_INVALID_INPUT, "The mirror outputs must be distinct."); }
    if (!seed || !*seed) { return status(MCG_INVALID_INPUT, "A valid mirror feature identifier is required."); }
    return guarded([&] {
        MCGShape *reflected = nullptr;
        const auto check = mcg_reflect(target, origin, normal, &reflected);
        std::unique_ptr<MCGShape> copy(reflected);
        if (check.code != MCG_OK) { return check; }
        // Qualify the copy before both halves contribute to Boolean history.
        // The original and reflected topology must have independent ancestry.
        const auto mirrored = placePatternProfile(*copy, {}, joinedCopyScope(seed, false));
        const auto *tool = &mirrored;
        const auto joined = booleanResult<BRepAlgoAPI_Fuse, BooleanPolicy::mirrorJoin>(target, &tool, 1, out);
        if (joined.code == MCG_OK && reflectedCopy) { *reflectedCopy = copy.release(); }
        return joined;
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
    publishTagKey(result, faces(index), static_cast<uint32_t>(index), key, false, true);
}

MCGStatus splitSolid(const MCGShape &target, const gp_Pnt &origin, const gp_Dir &normal, const char *seed,
                     MCGShape **negative, MCGShape **positive) {
    const auto miss = status(MCG_NO_MATERIAL_EFFECT, "The plane must cut through the interior of the body.", MCG_INPUT_AMOUNT);
    const auto disconnected = status(MCG_MULTIPLE_RESULTS, "The plane creates more than one solid on a side. "
                                     "Move the plane to leave one connected solid on each side.", MCG_INPUT_AMOUNT);
    const auto invalid = status(MCG_INVALID_SHAPE, "OCCT did not produce a valid solid on each side of the plane.", MCG_INPUT_AMOUNT);

    MCGProperties before{};
    if (const auto check = oneValidSolid(target, before); check.code != MCG_OK) { return check; }
    const gp_Pnt minimum = toPnt(before.minimum), maximum = toPnt(before.maximum);
    const gp_Vec diagonal(minimum, maximum);
    const gp_Pnt center = minimum.Translated(diagonal * 0.5);
    const double height = gp_Vec(origin, center).Dot(gp_Vec(normal));
    if (!std::isfinite(height) || std::abs(height) > diagonal.Magnitude() * 0.5 + tolerance) { return miss; }

    // Work around the projected body center. A datum picked far along the same
    // plane must still produce a finite tool face that fully covers the body.
    const gp_Pln plane(center.Translated(gp_Vec(normal) * -height), normal);
    gp_Trsf transform; transform.SetTransformation(plane.Position());
    const TopLoc_Location worldToPlane(transform);
    const auto extent = inPlaneCoordinates(target.solid, worldToPlane);
    if (extent.IsVoid() || extent.IsOpen()) { return invalid; }
    const auto lower = extent.CornerMin(), upper = extent.CornerMax();
    if (lower.Z() >= -tolerance || upper.Z() <= tolerance) { return miss; }
    BRepBuilderAPI_MakeFace tool(plane, lower.X() - 1, upper.X() + 1, lower.Y() - 1, upper.Y() + 1);
    if (!tool.IsDone()) { return status(MCG_KERNEL_ERROR, "OCCT could not build the split plane.", MCG_INPUT_SUPPORT); }

    BRepAlgoAPI_Splitter operation;
    if (!runBoolean(operation, target.solid, tool.Face(), true)) {
        return status(MCG_KERNEL_ERROR, "OCCT could not split the body.", MCG_INPUT_AMOUNT);
    }
    const auto solids = mapShapes(operation.Shape(), TopAbs_SOLID);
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
        const bool below = lo < -tolerance && hi <= tolerance, above = hi > tolerance && lo >= -tolerance;
        if (!below && !above) { return invalid; }
        auto &half = halves[above ? 1 : 0];
        if (half) { return disconnected; }
        MCGProperties after{};
        if (const auto check = oneValidSolid(solid, after); check.code != MCG_OK) { return check; }
        volume += after.volume;
        half = makeResultShape(solid, target.bodyKey);
        half->remember(after);
        mapHistory(*half, operation, {&target});
    }
    if (std::abs(volume - before.volume) > std::max(1e-6, before.volume * 1e-8)) { return invalid; }

    // The two result solids have identical interface faces with opposite
    // orientation. This separates newly cut faces from coplanar stock faces.
    const auto negativeFaces = mapShapes(halves[0]->solid, TopAbs_FACE), positiveFaces = mapShapes(halves[1]->solid, TopAbs_FACE);
    ShapeMap caps;
    for (int i = 1; i <= negativeFaces.Extent(); ++i) {
        if (positiveFaces.Contains(negativeFaces(i))) { caps.Add(negativeFaces(i)); }
    }
    if (caps.IsEmpty()) { return invalid; }
    if (caps.Extent() == 1) {
        tagSplitCap(*halves[0], negativeFaces, caps(1), subshapeKey("history", "split-negative-cap", seed));
        tagSplitCap(*halves[1], positiveFaces, caps(1), subshapeKey("history", "split-positive-cap", seed));
    }
    *negative = halves[0].release(); *positive = halves[1].release();
    return status();
}
}

MCGStatus mcg_parting_draft(const MCGShape *target, const char *neutralKey, const char *const *wallKeys,
                           size_t count, double angle, double partingDepth, const char *seed, MCGShape **out) {
    if (const auto r = initOut(out, "A shape output is required."); r.code != MCG_OK) { return r; }
    if (!target || !seed || !*seed) { return status(MCG_MISSING_INPUT, "Choose a body to draft.", MCG_INPUT_TARGET); }
    if (!wallKeys || !count) { return status(MCG_MISSING_INPUT, "Select one or more wall faces.", MCG_INPUT_FACES); }
    if (!std::isfinite(angle) || std::abs(angle) < 1e-6 || std::abs(angle) > kPi / 6
        || !std::isfinite(partingDepth) || partingDepth < 0.001 || partingDepth > kEnvelopeLimit) {
        return status(MCG_INVALID_INPUT, "Enter a positive depth and a nonzero draft angle up to 30°.", MCG_INPUT_AMOUNT);
    }
    return guarded([&] {
        const auto faces = mapShapes(target->solid, TopAbs_FACE);
        TopoDS_Face neutral; gp_Pln plane;
        auto check = draftNeutral(target, neutralKey, faces, neutral, plane);
        if (check.code != MCG_OK) { return check; }
        const auto candidates = draftCandidates(faces, neutral, plane);
        // The splitter tags each unique trimmed descendant as modified, including
        // when a saved input was resolved through an older name for the face.
        std::vector<std::string> keys;
        for (size_t i = 0; i < count; ++i) {
            const auto *wall = wallKeys[i] ? resolve(target, TopAbs_FACE, wallKeys[i]) : nullptr;
            const auto ordinal = wall ? static_cast<uint32_t>(faces.FindIndex(*wall)) : 0;
            const auto key = ordinal ? mcg_subshape_key(target, MCG_FACE, ordinal) : nullptr;
            if (!key || !std::binary_search(candidates.begin(), candidates.end(), ordinal)) {
                return status(MCG_REFERENCE_ERROR, "Select a wall meeting the depth reference face.", MCG_INPUT_FACES, i + 1);
            }
            keys.push_back(subshapeKey("history", "modified", key));
        }
        std::vector<const char *> walls;
        for (const auto &key : keys) { walls.push_back(key.c_str()); }
        const auto inward = plane.Axis().Direction().Reversed();
        const auto origin = plane.Location().Translated(gp_Vec(inward) * partingDepth);
        MCGShape *nearPart = nullptr, *farPart = nullptr;
        check = splitSolid(*target, origin, inward, seed, &nearPart, &farPart);
        if (check.code != MCG_OK) { return check; }
        const std::unique_ptr<MCGShape> halves[] = {std::unique_ptr<MCGShape>(nearPart), std::unique_ptr<MCGShape>(farPart)};
        std::unique_ptr<MCGShape> drafts[2];
        for (int i = 0; i < 2; ++i) {
            const auto cap = subshapeKey("history", i ? "split-positive-cap" : "split-negative-cap", seed);
            if (!resolve(halves[i].get(), TopAbs_FACE, cap.c_str())) {
                return status(MCG_UNSUPPORTED_TOPOLOGY, "Choose a depth that cuts a single connected section.", MCG_INPUT_AMOUNT);
            }
            MCGShape *result = nullptr;
            check = draftBody(*halves[i], cap.c_str(), walls.data(), count, angle,
                              std::string(seed) + (i ? "-far" : "-near"), &result);
            if (check.code != MCG_OK) { return check; }
            drafts[i].reset(result);
        }
        BRepAlgoAPI_Fuse join;
        const auto invalid = status(MCG_INVALID_SHAPE, "Both draft halves must meet at the fixed section.", MCG_INPUT_AMOUNT);
        if (!runBoolean(join, drafts[0]->solid, drafts[1]->solid, true)) { return invalid; }
        join.SimplifyResult();
        MCGProperties after{};
        check = oneValidSolid(join.Shape(), after);
        if (check.code != MCG_OK) { return check; }
        auto result = makeResultShape(soleSolid(join.Shape()), target->bodyKey);
        if (!allShellsClosed(result->solid)) { return invalid; }
        mapHistory(*result, join, {drafts[0].get(), drafts[1].get()});
        result->remember(after);
        *out = result.release();
        return status();
    });
}

MCGStatus mcg_split_body(const MCGShape *target, MCGPoint origin, MCGPoint normal, const char *seed,
                         MCGShape **negative, MCGShape **positive) {
    if (negative) { *negative = nullptr; }
    if (positive) { *positive = nullptr; }
    if (!negative || !positive || negative == positive) { return status(MCG_INVALID_INPUT, "Two distinct shape outputs are required."); }
    if (!seed || !*seed || seed[std::strspn(seed, "abcdefghijklmnopqrstuvwxyz0123456789-")]) {
        return status(MCG_INVALID_INPUT, "A valid split feature identifier is required.");
    }
    if (!target) { return status(MCG_MISSING_INPUT, "Select a body to split.", MCG_INPUT_TARGET); }
    gp_Pnt planeOrigin; gp_Dir planeNormal;
    if (!parseOriginNormal(origin, normal, planeOrigin, planeNormal)) {
        return status(MCG_INVALID_INPUT, "Select a finite split plane with a nonzero normal.", MCG_INPUT_SUPPORT);
    }
    return guarded([&] { return splitSolid(*target, planeOrigin, planeNormal, seed, negative, positive); });
}

namespace {
// OCCT's common operation can warn on coincident lines of contact.
// Require either solid stock or one complete coaxial through bore, with
// two flat caps. Steps, extra holes and eccentric bores use general checks.
struct RoundStock {
    gp_Pnt start;
    gp_Dir axis;
    double length, radius;
    double bore = 0;
};

std::optional<RoundStock> rightCylinderStock(const TopoDS_Shape &shape) {
    std::optional<RoundStock> stock;
    gp_Dir normals[2];
    int caps = 0, loops = 0;
    for (TopExp_Explorer it(shape, TopAbs_FACE); it.More(); it.Next()) {
        const auto &face = TopoDS::Face(it.Current());
        const BRepAdaptor_Surface surface(face);
        if (surface.GetType() == GeomAbs_Plane && caps < 2) {
            if (!caps) { loops = shapeCount(face, TopAbs_WIRE); }
            if ((loops != 1 && loops != 2) || shapeCount(face, TopAbs_WIRE) != loops
                || shapeCount(face, TopAbs_EDGE) != loops) { return std::nullopt; }
            normals[caps++] = surface.Plane().Axis().Direction();
        } else if (surface.GetType() == GeomAbs_Cylinder && (!stock || !stock->bore)) {
            if (std::abs(surface.LastUParameter() - surface.FirstUParameter() - 2 * kPi) > 1e-12) { return std::nullopt; }
            const auto cylinder = surface.Cylinder();
            const auto axis = cylinder.Axis().Direction();
            const auto start = cylinder.Location().Translated(gp_Vec(axis) * surface.FirstVParameter());
            const double length = surface.LastVParameter() - surface.FirstVParameter();
            if (!stock) {
                stock = RoundStock{start, axis, length, cylinder.Radius()};
            } else {
                if (!axis.IsParallel(stock->axis, 1e-14)) { return std::nullopt; }
                const double scale = std::max({stock->length, length, start.XYZ().Modulus(), stock->start.XYZ().Modulus()});
                const double noise = 32 * std::numeric_limits<double>::epsilon() * scale;
                const auto base = axis.Dot(stock->axis) < 0 ? start.Translated(gp_Vec(axis) * length) : start;
                if (base.Distance(stock->start) > noise || std::abs(length - stock->length) > noise) { return std::nullopt; }
                stock->bore = std::min(stock->radius, cylinder.Radius());
                stock->radius = std::max(stock->radius, cylinder.Radius());
            }
        } else { return std::nullopt; }
    }
    if (!stock || caps != 2 || loops != (stock->bore ? 2 : 1) || !(stock->length > 0) || !normals[0].IsParallel(stock->axis, 1e-14)
        || !normals[1].IsParallel(stock->axis, 1e-14)) { return std::nullopt; }
    return stock;
}

// Offset joins at a round opening can leave coincident seams. For two
// complete coaxial walls, build all eight analytic faces on a common seam.
struct SpoolWall {
    gp_Pnt base;
    gp_Dir axis, x;
    double length, radius, slope;

    double at(double z) const { return radius + z * slope; }
};

std::optional<SpoolWall> spoolWall(const TopoDS_Face &face) {
    const BRepAdaptor_Surface surface(face);
    const bool cone = surface.GetType() == GeomAbs_Cone;
    if ((!cone && surface.GetType() != GeomAbs_Cylinder)
        || std::abs(surface.LastUParameter() - surface.FirstUParameter() - kTwoPi) > 1e-12) { return std::nullopt; }
    const auto position = cone ? surface.Cone().Position() : surface.Cylinder().Position();
    const double initial = cone ? surface.Cone().RefRadius() : surface.Cylinder().Radius();
    const double angle = cone ? surface.Cone().SemiAngle() : 0;
    const double start = surface.FirstVParameter(), end = surface.LastVParameter();
    const double first = initial + start * std::sin(angle), last = initial + end * std::sin(angle);
    const double length = (end - start) * std::cos(angle);
    if (first * last <= 0 || length <= tolerance) { return std::nullopt; }
    const gp_Dir axis = position.Direction();
    const auto base = position.Location().Translated(gp_Vec(axis) * (start * std::cos(angle)));
    return SpoolWall{base, axis, position.XDirection(), length, std::abs(first), (std::abs(last) - std::abs(first)) / length};
}

// A hollow circular bend has two concentric tori and two radial caps.
// Offsetting their periodic seams together can inflate edge tolerances.
// Instead build the shifted annulus, clip it at both offset cap planes,
// then subtract the smaller volume from the larger one.
MCGStatus elbowShell(const MCGShape &stock, const TopoDS_Face &opening, double distance,
                     const char *seed, MCGShape **out) {
    const auto unsupported = status(MCG_UNSUPPORTED_TOPOLOGY, "Choose a hollow circular bend with two radial end faces and a turn under 180 degrees.", MCG_INPUT_SUPPORT);
    const auto invalid = status(MCG_INVALID_SHAPE, "Reduce the wall thickness to leave the elbow open between both collars.", MCG_INPUT_AMOUNT);
    const auto original = mapShapes(stock.solid, TopAbs_FACE);
    if (original.Extent() != 4) { return unsupported; }
    const BRepAdaptor_Surface wall(opening);
    // The two half-space clips below only describe a minor bend. Cap normals
    // alone cannot distinguish a major arc from its complementary minor arc.
    if (wall.LastUParameter() - wall.FirstUParameter() >= kPi) { return unsupported; }
    const auto torus = wall.Torus();
    const auto center = torus.Location();
    const auto axis = torus.Axis().Direction();
    const double major = torus.MajorRadius(), mouth = torus.MinorRadius();
    double retained = 0;
    std::string tubeKey;
    std::vector<std::pair<gp_Dir, std::string>> ends;
    for (const auto &tag : preferredTags(stock)) {
        if (tag.shape.ShapeType() != TopAbs_FACE || opening.IsSame(tag.shape)) { continue; }
        // Persistent references need not carry the solid's outward orientation.
        const auto index = original.FindIndex(tag.shape);
        if (!index) { return unsupported; }
        const auto face = TopoDS::Face(original(index));
        const BRepAdaptor_Surface surface(face);
        gp_Pln plane;
        if (supportPlane(face, plane)) {
            const auto n = plane.Axis().Direction();
            if (std::abs(n.Dot(axis)) > 1e-10 || plane.Distance(center) > tolerance
                || shapeCount(face, TopAbs_WIRE) != 2) { return unsupported; }
            ends.emplace_back(n, tag.key);
        } else if (surface.GetType() == GeomAbs_Torus) {
            const auto other = surface.Torus();
            if (other.Location().Distance(center) > tolerance || !other.Axis().Direction().IsParallel(axis, 1e-10)
                || std::abs(other.MajorRadius() - major) > tolerance) { return unsupported; }
            retained = other.MinorRadius();
            tubeKey = tag.key;
        } else { return unsupported; }
    }
    if (!retained || ends.size() != 2) { return unsupported; }
    const double turn = kPi - ends[0].first.Angle(ends[1].first);
    const gp_Vec bisector = gp_Vec(ends[0].first) + gp_Vec(ends[1].first);
    MCGProperties before{};
    const double volume = kPi * std::abs(mouth * mouth - retained * retained) * major * turn;
    if (turn <= 1e-8 || turn >= kPi - 1e-8 || oneValidSolid(stock, before).code != MCG_OK
        || std::abs(before.volume - volume) > std::max(1e-6, volume * 1e-7)) { return unsupported; }
    const double moved = retained + (retained > mouth ? distance : -distance);
    const auto low = std::min(mouth, moved), high = std::max(mouth, moved);
    if (low <= tolerance || (mouth - moved) * (mouth - retained) <= 0
        || (major - high) * std::sin(turn / 2) <= std::abs(distance) + tolerance) { return invalid; }

    const gp_Ax2 frame(center, axis, gp_Dir(bisector));
    const auto ring = evalBoolean<BRepAlgoAPI_Cut>(BRepPrimAPI_MakeTorus(frame, major, high).Shape(),
                                                   BRepPrimAPI_MakeTorus(frame, major, low).Shape());
    if (!ring) { return invalid; }
    auto offset = *ring;
    const double size = 3 * major;
    for (const auto &end : ends) {
        const auto &normal = end.first;
        const gp_Ax2 basis(center, normal, axis);
        const auto corner = center.Translated(gp_Vec(normal) * distance
            - (gp_Vec(basis.XDirection()) + gp_Vec(basis.YDirection())) * size);
        const auto tool = BRepPrimAPI_MakeBox(gp_Ax2(corner, normal, axis), 2 * size, 2 * size, size).Shape();
        const auto clip = evalBoolean<BRepAlgoAPI_Cut>(offset, tool);
        if (!clip) { return invalid; }
        offset = *clip;
    }
    MCGProperties shifted{}, after{};
    if (oneValidSolid(offset, shifted).code != MCG_OK) { return invalid; }
    const bool outward = distance > 0;
    const auto hollow = evalBoolean<BRepAlgoAPI_Cut>(outward ? offset : stock.solid, outward ? stock.solid : offset);
    if (!hollow || oneValidSolid(*hollow, after).code != MCG_OK) { return invalid; }
    const double expected = outward ? shifted.volume - before.volume : before.volume - shifted.volume;
    if (expected <= 0 || std::abs(after.volume - expected) > std::max(1e-5, expected * 1e-6)) { return invalid; }
    auto result = makeResultShape(soleSolid(*hollow), stock.bodyKey);
    result->remember(after);
    const auto topology = maps(result->solid);
    const auto &faces = topology[MCG_FACE];
    if (shapeCount(result->solid, TopAbs_SHELL) != 1 || faces.Extent() != 8) { return invalid; }
    for (TopExp_Explorer it(result->solid, TopAbs_EDGE); it.More(); it.Next()) {
        if (BRep_Tool::Tolerance(TopoDS::Edge(it.Current())) > tolerance) { return invalid; }
    }
    const auto opposite = [&](const std::string &key) { return subshapeKey("history", "shell-offset", {seed, key}); };
    Strings used;
    for (int i = 1; i <= faces.Extent(); ++i) {
        const auto face = TopoDS::Face(faces(i));
        const BRepAdaptor_Surface surface(face);
        std::string label;
        gp_Pln plane;
        if (supportPlane(face, plane)) {
            for (const auto &[n, key] : ends) {
                if (plane.Axis().Direction().IsParallel(n, 1e-10)) {
                    label = plane.Distance(center) < tolerance ? key : opposite(key);
                }
            }
        } else if (surface.GetType() == GeomAbs_Torus) {
            const auto radius = surface.Torus().MinorRadius();
            if (std::abs(radius - retained) < tolerance) { label = tubeKey; }
            else if (std::abs(radius - moved) < tolerance) { label = opposite(tubeKey); }
            else if (std::abs(radius - mouth) < tolerance) {
                // The original opening leaves a narrow band at each end.
                for (const auto &[n, key] : ends) {
                    const gp_Pln cap(center, n);
                    for (TopExp_Explorer it(face, TopAbs_VERTEX); it.More(); it.Next()) {
                        if (cap.Distance(BRep_Tool::Pnt(TopoDS::Vertex(it.Current()))) <= tolerance) {
                            label = subshapeKey("history", "shell-flange", {seed, key});
                        }
                    }
                }
            }
        }
        if (label.empty() || !used.insert(label).second) { return invalid; }
        result->tags.push_back({face, label, static_cast<uint32_t>(i)});
    }
    finishAnalyticIncidences(*result, topology, "shell", 8);
    *out = result.release();
    return status();
}

// Keep the original opening planes on a dome or a spherical band.
// A concentric cutter crosses each rim and shares the meridian seam.
// Choose the axis in topology order so reversing the picks keeps the seam.
std::optional<MCGStatus> sphericalShell(const MCGShape &stock, const NCollection_List<TopoDS_Shape> &openings,
                                         double distance, const char *seed, MCGShape **out) {
    const auto original = mapShapes(stock.solid, TopAbs_FACE);
    const bool band = openings.Extent() == 2;
    if (original.Extent() != (band ? 3 : 2)) { return std::nullopt; }
    auto first = original.FindIndex(openings.First()), last = original.FindIndex(openings.Last());
    if (!first || !last) { return std::nullopt; }
    if (first > last) { std::swap(first, last); }
    const auto side = band ? 6 - first - last : 3 - first;
    const BRepAdaptor_Surface surface(TopoDS::Face(original(side)));
    if (surface.GetType() != GeomAbs_Sphere) { return std::nullopt; }
    gp_Pln base, end;
    if (!supportPlane(TopoDS::Face(original(first)), base)) { return std::nullopt; }
    const auto sphere = surface.Sphere();
    const auto center = sphere.Location();
    const auto axis = base.Axis().Direction().Reversed();
    const double level = gp_Vec(center, base.Location()).Dot(gp_Vec(axis));
    double upper = 0;
    if (band) {
        if (!supportPlane(TopoDS::Face(original(last)), end) || !axis.IsEqual(end.Axis().Direction(), 1e-10)) {
            return std::nullopt;
        }
        upper = gp_Vec(center, end.Location()).Dot(gp_Vec(axis));
        if (upper <= level + tolerance) { return std::nullopt; }
    }
    const double radius = sphere.Radius(), other = radius + distance;
    const double inner = std::min(radius, other), outer = std::max(radius, other);
    const auto invalid = status(MCG_INVALID_SHAPE, "Reduce the thickness so both spherical walls cross every opening plane.", MCG_INPUT_AMOUNT);
    if (inner <= std::max(std::abs(level), std::abs(upper)) + tolerance) { return invalid; }
    const auto volume = [&](double r) {
        if (band) { return kPi * (upper - level) * (r * r - (upper * upper + upper * level + level * level) / 3); }
        return kPi / 3 * (r - level) * (r - level) * (2 * r + level);
    };
    MCGProperties before{}, after{};
    if (oneValidSolid(stock, before).code != MCG_OK
        || std::abs(before.volume - volume(radius)) > std::max(1e-6, before.volume * 1e-7)) { return invalid; }
    std::string skin, rim, secondRim;
    for (const auto &tag : preferredTags(stock)) {
        if (tag.shape.IsSame(original(first))) { rim = tag.key; }
        if (band && tag.shape.IsSame(original(last))) { secondRim = tag.key; }
        if (tag.shape.IsSame(original(side))) { skin = tag.key; }
    }
    if (skin.empty() || rim.empty() || (band && secondRim.empty())) { return std::nullopt; }
    const gp_Ax2 frame(center, axis);
    const auto cap = BRepPrimAPI_MakeSphere(frame, outer, std::asin(level / outer),
                                           band ? std::asin(upper / outer) : kPi / 2).Shape();
    const auto hollow = evalBoolean<BRepAlgoAPI_Cut>(cap, BRepPrimAPI_MakeSphere(frame, inner).Shape());
    if (!hollow || oneValidSolid(*hollow, after).code != MCG_OK) { return invalid; }
    const double expected = volume(outer) - volume(inner);
    if (std::abs(after.volume - expected) > std::max(1e-6, expected * 1e-7)) { return invalid; }
    auto result = makeResultShape(soleSolid(*hollow), stock.bodyKey);
    result->remember(after);
    const auto topology = maps(result->solid);
    const auto &faces = topology[MCG_FACE];
    if (faces.Extent() != (band ? 4 : 3) || shapeCount(result->solid, TopAbs_SHELL) != 1) { return invalid; }
    Strings used;
    for (int i = 1; i <= faces.Extent(); ++i) {
        const auto face = TopoDS::Face(faces(i));
        const BRepAdaptor_Surface wall(face);
        std::string key;
        if (wall.GetType() == GeomAbs_Plane && shapeCount(face, TopAbs_WIRE) == 2) {
            const auto origin = wall.Plane().Location();
            if (base.Distance(origin) <= tolerance) { key = rim; }
            else if (band && end.Distance(origin) <= tolerance) { key = secondRim; }
        }
        if (wall.GetType() == GeomAbs_Sphere) {
            const auto r = wall.Sphere().Radius();
            if (std::abs(r - radius) < tolerance) { key = skin; }
            else if (std::abs(r - other) < tolerance) { key = subshapeKey("history", "shell-offset", {seed, skin}); }
        }
        if (key.empty() || !used.insert(key).second) { return invalid; }
        result->tags.push_back({face, key, static_cast<uint32_t>(i)});
    }
    finishAnalyticIncidences(*result, topology, "shell", faces.Extent());
    *out = result.release();
    return status();
}

std::optional<MCGStatus> analyticOpenShell(const MCGShape &stock, const NCollection_List<TopoDS_Shape> &openings,
                                      double distance, const char *seed, MCGShape **out) {
    const auto opening = TopoDS::Face(openings.First());
    if (BRepAdaptor_Surface(opening).GetType() == GeomAbs_Plane) {
        return sphericalShell(stock, openings, distance, seed, out);
    }
    if (openings.Extent() != 1) { return std::nullopt; }
    if (BRepAdaptor_Surface(opening).GetType() == GeomAbs_Torus) {
        return elbowShell(stock, opening, distance, seed, out);
    }
    const auto open = spoolWall(opening);
    if (!open) { return std::nullopt; }
    const int count = shapeCount(stock.solid, TopAbs_FACE);
    if (count != 3 && count != 4) { return std::nullopt; }
    const double length = open->length, span = length + 2 * distance;
    const auto end = open->base.Translated(gp_Vec(open->axis) * length);
    const double noise = 64 * std::numeric_limits<double>::epsilon() *
        std::max({length, open->base.XYZ().Modulus(), end.XYZ().Modulus(), 1.0});
    std::string capKeys[2], wallKey;
    std::optional<SpoolWall> retained;
    for (const auto &tag : preferredTags(stock)) {
        if (tag.shape.ShapeType() != TopAbs_FACE || opening.IsSame(tag.shape)) { continue; }
        const auto &face = TopoDS::Face(tag.shape);
        const BRepAdaptor_Surface surface(face);
        if (surface.GetType() == GeomAbs_Plane) {
            const auto plane = surface.Plane();
            if (shapeCount(face, TopAbs_WIRE) != count - 2 || shapeCount(face, TopAbs_EDGE) != count - 2
                || !plane.Axis().Direction().IsParallel(open->axis, 1e-12)) { return std::nullopt; }
            if (plane.Distance(open->base) <= noise) { capKeys[0] = tag.key; }
            else if (plane.Distance(end) <= noise) { capKeys[1] = tag.key; }
            else { return std::nullopt; }
        } else {
            retained = spoolWall(face);
            if (!retained || !retained->axis.IsParallel(open->axis, 1e-12)) { return std::nullopt; }
            if (retained->axis.Dot(open->axis) < 0) {
                retained->base.Translate(gp_Vec(retained->axis) * retained->length);
                retained->radius = retained->at(retained->length);
                retained->slope *= -1;
            }
            if (retained->base.Distance(open->base) > noise || std::abs(retained->length - length) > noise) { return std::nullopt; }
            wallKey = tag.key;
        }
    }
    if (capKeys[0].empty() || capKeys[1].empty()) { return std::nullopt; }
    if (count == 3) {
        return status(MCG_INVALID_INPUT, "Opening the entire round wall would disconnect its ends. Choose a cap or add a bore.", MCG_INPUT_SUPPORT);
    }
    if (!retained || wallKey.empty()) { return std::nullopt; }
    const bool outside = open->radius > retained->radius;
    // A parallel line in the axial section moves radially by t / cos(angle).
    const double radial = (outside ? -distance : distance) * std::hypot(1.0, retained->slope);
    const auto offset = [&](double z) { return retained->at(z) + radial; };
    const auto clear = [&](double z) {
        const double a = open->at(z), b = offset(z);
        return std::min(a, b) > tolerance && (outside ? a - b : b - a) > tolerance;
    };
    if (span <= tolerance || !clear(-distance) || !clear(length + distance)) {
        return status(MCG_INVALID_INPUT, "Reduce thickness to leave a passage between the flanges and an open bore.", MCG_INPUT_AMOUNT);
    }
    const auto frame = [&](double z) {
        return gp_Ax2(open->base.Translated(gp_Vec(open->axis) * z), open->axis, open->x);
    };
    const auto shifted = [&](const std::string &source) { return subshapeKey("history", "shell-offset", {seed, source}); };
    std::vector<AnalyticBoundaryFace> faces;
    faces.push_back({loftRoundWall(frame(0), retained->radius, retained->at(length), length), wallKey});
    faces.push_back({loftRoundWall(frame(-distance), offset(-distance), offset(length + distance), span), shifted(wallKey)});
    const auto cap = [&](double z, double r) {
        return roundSectionCap(frame(z), std::max(r, open->at(z)), std::min(r, open->at(z)));
    };
    for (int i = 0; i < 2; ++i) {
        const double z = i ? length : 0, other = z + (i ? distance : -distance);
        faces.push_back({cap(z, retained->at(z)), capKeys[i]});
        faces.push_back({cap(other, offset(other)), shifted(capKeys[i])});
        const auto lo = std::min(z, other), hi = std::max(z, other);
        faces.push_back({loftRoundWall(frame(lo), open->at(lo), open->at(hi), std::abs(distance)),
                         subshapeKey("history", "shell-flange", {seed, capKeys[i]})});
    }
    const auto annulus = [&](double a, double b, double r0, double r1) {
        return circularFrustumVolume(open->at(a), open->at(b), b - a) - circularFrustumVolume(r0, r1, b - a);
    };
    const double expected = std::abs(annulus(0, length, retained->radius, retained->at(length))
                                   - annulus(-distance, length + distance, offset(-distance), offset(length + distance)));
    auto check = finishAnalyticBody(faces, expected, "shell", seed, out);
    if (check.code == MCG_OK) { (*out)->bodyKey = stock.bodyKey; }
    return check;
}

std::optional<MCGClearance> externalCylinderGap(const TopoDS_Shape &first, const TopoDS_Shape &second) {
    const auto a = rightCylinderStock(first);
    if (!a) { return std::nullopt; }
    const auto b = rightCylinderStock(second);
    if (!b || !a->axis.IsParallel(b->axis, 1e-14)) { return std::nullopt; }
    const gp_Vec axis(a->axis), delta(a->start, b->start);
    const double start = delta.Dot(axis), end = start + b->length * a->axis.Dot(b->axis);
    const auto radial = delta - axis * start;
    const double separation = radial.Magnitude(), radii = a->radius + b->radius;
    // Allow arithmetic roundoff from rotating an exactly tangent pattern.
    // Any resolvable radial penetration still needs the solid intersection.
    const double roundoff = 16 * std::numeric_limits<double>::epsilon()
        * std::max({radii, a->start.XYZ().Modulus(), b->start.XYZ().Modulus()});
    double firstRadius = a->radius, secondRadius = -b->radius;
    if (a->bore > 0 && separation + b->radius <= a->bore + roundoff) {
        firstRadius = a->bore;
        secondRadius = b->radius;
    } else if (b->bore > 0 && separation + a->radius <= b->bore + roundoff) {
        firstRadius = -a->radius;
        secondRadius = -b->bore;
    } else if (separation < radii - roundoff) {
        return std::nullopt;
    }
    const auto direction = separation > 0 ? radial / separation : gp_Vec(gp_Ax2(a->start, a->axis).XDirection());
    const double low = std::min(start, end), high = std::max(start, end);
    const double z = std::clamp(low, 0.0, a->length);
    const auto p = a->start.Translated(axis * z + direction * firstRadius);
    const auto q = b->start.Translated(axis * (std::clamp(z, low, high) - start) + direction * secondRadius);
    const double gap = p.Distance(q);
    return MCGClearance{gap <= Precision::Confusion() ? 0 : gap, 0, toPoint(p), toPoint(q)};
}

bool closestExtremaPair(const TopoDS_Shape &left, const TopoDS_Shape &right, double &distance, gp_Pnt &a, gp_Pnt &b,
                        bool parallel = false) {
    BRepExtrema_DistShapeShape extrema;
    extrema.SetMultiThread(parallel);
    extrema.SetDeflection(Precision::Confusion());
    extrema.LoadS1(left);
    extrema.LoadS2(right);
    extrema.Perform();
    if (!extrema.IsDone() || extrema.InnerSolution() || extrema.NbSolution() < 1) { return false; }
    distance = std::numeric_limits<double>::infinity();
    for (int index = 1; index <= extrema.NbSolution(); ++index) {
        const auto &p = extrema.PointOnShape1(index), &q = extrema.PointOnShape2(index);
        if (const double candidate = p.Distance(q); candidate < distance) { distance = candidate; a = p; b = q; }
    }
    return std::isfinite(distance);
}

// Boundary distance alone cannot detect containment or overlapping material
// around a bore. Test the complete profiles, including every inner wire.
bool disjointProfiles(const TopoDS_Shape &a, const TopoDS_Shape &b, const gp_Vec &offsetA, const gp_Vec &offsetB,
                      TopoDS_Shape &left, TopoDS_Shape &right) {
    const auto section = [](const TopoDS_Shape &face, const gp_Vec &offset) {
        const auto local = face.Oriented(TopAbs_FORWARD).Moved(translationLocation(offset));
        return BRepBuilderAPI_Copy(local, false, false).Shape();
    };
    left = section(a, offsetA);
    right = section(b, offsetB);
    const auto common = evalBoolean<BRepAlgoAPI_Common>(left, right);
    return common && mapShapes(*common, TopAbs_FACE).IsEmpty();
}

struct AxialPrism {
    TopoDS_Face trailing;
    double depth;
};

// Parallel walls and exactly two opposed caps exclude steps, tapers
// and cross holes. A through opening contributes its own cap wire.
std::optional<AxialPrism> axialPrism(const TopoDS_Shape &shape, const gp_Dir &axis, double angular) {
    const auto faces = mapShapes(shape, TopAbs_FACE);
    if (faces.Extent() > 64 || mapShapes(shape, TopAbs_EDGE).Extent() > 256) { return std::nullopt; }
    TopoDS_Face trailing, leading;
    gp_Pnt start, end;
    for (int i = 1; i <= faces.Extent(); ++i) {
        const auto &face = TopoDS::Face(faces(i));
        if (!isOriented(face)) { return std::nullopt; }
        const BRepAdaptor_Surface surface(face);
        if (surface.GetType() == GeomAbs_Cylinder) {
            if (!surface.Cylinder().Axis().Direction().IsParallel(axis, angular)) { return std::nullopt; }
            continue;
        }
        if (surface.GetType() != GeomAbs_Plane) { return std::nullopt; }
        const auto plane = surface.Plane();
        auto normal = plane.Axis().Direction();
        if (face.Orientation() == TopAbs_REVERSED) { normal.Reverse(); }
        if (std::abs(normal.Dot(axis)) <= angular) { continue; }
        if (!normal.IsParallel(axis, angular)) { return std::nullopt; }
        if (normal.Dot(axis) > 0) {
            if (!leading.IsNull()) { return std::nullopt; }
            leading = face;
            end = plane.Location();
        } else {
            if (!trailing.IsNull()) { return std::nullopt; }
            trailing = face;
            start = plane.Location();
        }
    }
    if (leading.IsNull() || trailing.IsNull()) { return std::nullopt; }
    const double depth = gp_Vec(start, end).Dot(gp_Vec(axis));
    if (!(depth > Precision::Confusion())) { return std::nullopt; }
    return AxialPrism{trailing, depth};
}

// Keep the depth signed along the underlying plane normal, which
// can oppose the outward normal of the trailing face.
std::optional<MCGShape::PrismEnvelope> parallelPrism(const MCGShape &shape, const TopoDS_Shape &reference, double angular = 1e-14) {
    if (shape.prismEnvelope) { return shape.prismEnvelope; }
    const auto axis = BRepAdaptor_Surface(TopoDS::Face(reference)).Plane().Axis().Direction();
    const auto prism = axialPrism(shape.solid, axis, angular);
    if (!prism) { return std::nullopt; }
    const auto normal = BRepAdaptor_Surface(prism->trailing).Plane().Axis().Direction();
    return MCGShape::PrismEnvelope{prism->trailing, prism->depth * normal.Dot(axis)};
}

// Parallel extrusions have independent planar and axial gaps. The original
// profiles still give a lower bound after cuts, exact only if both witness
// points survive on the final solids.
std::optional<MCGClearance> prismEnvelopeGap(const MCGShape &first, const MCGShape &second, const gp_Vec &center) {
    if (!first.prismEnvelope && !second.prismEnvelope) { return std::nullopt; }
    try {
        const auto &cap = (first.prismEnvelope ? first : second).prismEnvelope->startCap;
        const auto leftStock = parallelPrism(first, cap), rightStock = parallelPrism(second, cap);
        if (!leftStock || !rightStock) { return std::nullopt; }
        const auto &a = *leftStock, &b = *rightStock;
        const auto planeA = BRepAdaptor_Surface(TopoDS::Face(a.startCap)).Plane();
        const auto planeB = BRepAdaptor_Surface(TopoDS::Face(b.startCap)).Plane();
        const auto axis = planeA.Axis().Direction(), other = planeB.Axis().Direction();
        if (!axis.IsParallel(other, 1e-14)) { return std::nullopt; }
        const gp_Vec normal(axis);
        const double start = gp_Vec(planeA.Location(), planeB.Location()).Dot(normal);
        const double end = start + b.depth * axis.Dot(other);
        const double low = std::max(std::min(0.0, a.depth), std::min(start, end));
        const double high = std::min(std::max(0.0, a.depth), std::max(start, end));
        const double tolerance = 100 * Precision::Confusion();
        const auto onBoundary = [](const TopoDS_Shape &solid, const gp_Pnt &point) {
            BRepClass3d_SolidClassifier classifier(solid);
            classifier.Perform(point, Precision::Confusion());
            return classifier.State() == TopAbs_ON;
        };
        if (std::abs(high - low) <= tolerance) { return std::nullopt; }
        const double middle = (low + high) / 2;
        const double zA = std::clamp(middle, std::min(0.0, a.depth), std::max(0.0, a.depth));
        const double zB = std::clamp(middle, std::min(start, end), std::max(start, end));
        if (high < low) {
            // A single pair of aligned cap points attains the axial bound.
            // Try a few profile vertices before intersecting complex outlines.
            for (const auto *face : {&a.startCap, &b.startCap}) {
                const auto vertices = mapShapes(*face, TopAbs_VERTEX);
                const int stride = std::max(1, vertices.Extent() / 12);
                for (int i = 1; i <= vertices.Extent(); i += stride) {
                    const auto point = BRep_Tool::Pnt(TopoDS::Vertex(vertices(i)));
                    const auto z = gp_Vec(planeA.Location(), point).Dot(normal);
                    const auto p = point.Translated(normal * (zA - z));
                    const auto q = point.Translated(normal * (zB - z));
                    if (onBoundary(first.solid, p) && onBoundary(second.solid, q)) {
                        return MCGClearance{p.Distance(q), 0, toPoint(p), toPoint(q)};
                    }
                }
            }
        }
        // For a simple carrier plate, only shortcut an attained axial gap.
        if (!first.prismEnvelope || !second.prismEnvelope) { return std::nullopt; }
        TopoDS_Shape left, right;
        if (!disjointProfiles(a.startCap, b.startCap, normal * middle - center,
                              normal * (middle - start) - center, left, right)) { return std::nullopt; }
        double distance = 0;
        gp_Pnt p, q;
        if (!closestExtremaPair(makeCompound(mapShapes(left, TopAbs_WIRE)), makeCompound(mapShapes(right, TopAbs_WIRE)),
                                distance, p, q) || distance <= tolerance) { return std::nullopt; }
        p.Translate(center + normal * (zA - middle));
        q.Translate(center + normal * (zB - middle));
        if (!onBoundary(first.solid, p) || !onBoundary(second.solid, q)) { return std::nullopt; }
        return MCGClearance{p.Distance(q), 0, toPoint(p), toPoint(q)};
    } catch (...) {
        // Any uncertainty in this optional proof leaves the full solid check in charge.
        return std::nullopt;
    }
}
}

MCGStatus mcg_material_difference(const MCGShape *source, const MCGShape *other, MCGProperties *out, MCGShape **region) {
    if (out) { *out = {}; }
    if (region) { *region = nullptr; }
    if (!out || !region) { return status(MCG_INVALID_INPUT, "Difference geometry and measurements are required."); }
    if (!source || !other) { return status(MCG_MISSING_INPUT, "Choose two versions of a body."); }
    return guarded([&] {
        MCGProperties a{}, b{};
        if (const auto check = oneValidSolid(*source, a); check.code != MCG_OK) { return check; }
        if (const auto check = oneValidSolid(*other, b); check.code != MCG_OK) { return check; }
        const auto local = localCenterLocation(a);
        BRepAlgoAPI_Cut cut;
        if (!runBoolean(cut, placeLocalCopy(source->solid, local), placeLocalCopy(other->solid, local), false) || cut.Shape().IsNull()) {
            return status(MCG_KERNEL_ERROR, "OCCT could not isolate the changed material.");
        }
        const auto result = solidsShape(cut.Shape());
        if (result.IsNull()) {
            return cut.HasWarnings() ? status(MCG_KERNEL_ERROR, "OCCT could not confirm an empty difference.") : status();
        }
        auto handle = std::make_unique<MCGShape>();
        handle->solid = result.Moved(local.Inverted());
        if (const auto check = properties(handle->solid, *out); check.code != MCG_OK) { return check; }
        handle->remember(*out);
        *region = handle.release();
        return status();
    });
}

MCGStatus mcg_clearance(const MCGShape *first, const MCGShape *second, MCGClearance *out, MCGShape **overlap) {
    if (out) { *out = {}; }
    if (overlap) { *overlap = nullptr; }
    if (!out || !overlap) { return status(MCG_INVALID_INPUT, "Clearance and overlap outputs are required."); }
    if (!first || !second) { return status(MCG_MISSING_INPUT, "Select two solid bodies to measure clearance."); }
    return guarded([&] {
        MCGProperties a{}, b{};
        if (const auto check = oneValidSolid(*first, a); check.code != MCG_OK) { return check; }
        if (const auto check = oneValidSolid(*second, b); check.code != MCG_OK) { return check; }
        if (const auto gap = externalCylinderGap(first->solid, second->solid)) { *out = *gap; return status(); }
        const auto center = pairCenter(a, b);
        if (const auto gap = prismEnvelopeGap(*first, *second, center)) { *out = *gap; return status(); }
        const auto local = localCenterLocation(center);
        const auto left = placeLocalCopy(first->solid, local), right = placeLocalCopy(second->solid, local);
        const bool mayOverlap = boxesOverlap(a, b, false);
        bool disjointInteriors = !mayOverlap;
        if (mayOverlap) {
            BRepAlgoAPI_Common common;
            if (!runBoolean(common, left, right, false)) { return status(MCG_KERNEL_ERROR, "OCCT could not compute the shared volume."); }
            disjointInteriors = !common.HasWarnings() && !common.Shape().IsNull();
            if (const auto region = solidsShape(common.Shape()); !region.IsNull()) {
                MCGProperties shared{};
                if (const auto check = properties(region, shared, 200000); check.code != MCG_OK) { return check; }
                auto result = std::make_unique<MCGShape>();
                result->solid = region.Moved(local.Inverted());
                if (local.IsIdentity()) { result->remember(shared); }
                out->overlapVolume = shared.volume;
                *overlap = result.release();
                return status();
            }
        }
        // Bounds or the common-volume check above already excluded containment.
        // For disjoint solids the minimum is on their boundaries. Pass every
        // shell, including cavities, so OCCT needn't classify each vertex
        // against the entire opposite solid again.
        const auto boundary = [disjointInteriors](const TopoDS_Shape &part) -> TopoDS_Shape {
            if (!disjointInteriors) { return part; }
            const auto shells = mapShapes(part, TopAbs_SHELL);
            if (shells.IsEmpty()) { return part; }
            if (shells.Extent() == 1) { return shells(1); }
            return makeCompound(shells);
        };
        double distance = 0; gp_Pnt firstPoint, secondPoint;
        // Reserve the kernel worker pool for high face-pair counts.
        const bool parallel = disjointInteriors && size_t(mapShapes(left, TopAbs_FACE).Extent())
            * size_t(mapShapes(right, TopAbs_FACE).Extent()) >= 16384;
        if (!closestExtremaPair(boundary(left), boundary(right), distance, firstPoint, secondPoint, parallel)) {
            return status(MCG_KERNEL_ERROR, "OCCT could not compute the shortest clearance between the bodies.");
        }
        const auto aPoint = toPoint(firstPoint.Translated(center)), bPoint = toPoint(secondPoint.Translated(center));
        if (!isFinite(aPoint) || !isFinite(bPoint)) { return status(MCG_KERNEL_ERROR, "OCCT returned a nonfinite clearance point."); }
        *out = {distance <= Precision::Confusion() ? 0 : distance, 0, aPoint, bPoint};
        return status();
    });
}

namespace {
// Two straight extrusions cannot share volume if their projections have
// no common area. Removed stock can only shrink the original footprint.
// A shared projection is inconclusive and still requires a solid boolean.
bool disjointPrismFootprints(const MCGShape &first, const MCGShape &second, const gp_Vec &center) {
    if (!first.prismEnvelope && !second.prismEnvelope) { return false; }
    try {
        const auto &a = first.prismEnvelope ? first : second;
        const auto &b = first.prismEnvelope ? second : first;
        const auto &cap = a.prismEnvelope->startCap;
        const auto plane = BRepAdaptor_Surface(TopoDS::Face(cap)).Plane();
        const auto axis = plane.Axis().Direction();
        const auto prism = parallelPrism(b, cap, 0);
        if (!prism) { return false; }
        const auto &other = prism->startCap;
        const auto opposite = BRepAdaptor_Surface(TopoDS::Face(other)).Plane();
        if (!axis.IsParallel(opposite.Axis().Direction(), 1e-14)) { return false; }
        const gp_Vec normal(axis);
        const double shift = gp_Vec(opposite.Location(), plane.Location()).Dot(normal);
        // Tight end planes avoid expensive coplanar Booleans on toothed
        // profiles. Only use exact axis alignment and never round a small
        // penetration to zero. Both envelopes survive subtraction.
        const auto direction = opposite.Axis().Direction();
        if (axis.X() == 0 && axis.Y() == 0 && direction.X() == 0 && direction.Y() == 0) {
            const double a0 = plane.Location().Z(), a1 = a0 + axis.Z() * a.prismEnvelope->depth;
            const double b0 = opposite.Location().Z(), b1 = b0 + direction.Z() * prism->depth;
            if (std::max(a0, a1) <= std::min(b0, b1) || std::max(b0, b1) <= std::min(a0, a1)) { return true; }
        }
        TopoDS_Shape left, right;
        return disjointProfiles(cap, other, -center, normal * shift - center, left, right);
    } catch (...) {
        return false;
    }
}

double directedOrbitAngle(double angle, double sweep) {
    angle = std::remainder(angle, 2 * kPi);
    if (std::abs(angle) <= 1e-14) { return 0; }
    if ((angle > 0) != (sweep > 0)) { angle += std::copysign(2 * kPi, sweep); }
    return std::abs(angle);
}

// Axial separation is constant. Minimize the planar distance between
// the center path of a solid pin and the complete boundary of the cap.
// Entering the cap crosses a boundary, and a center that stays within
// material for the whole sweep already realizes zero planar gap at start.
double pinPrismStation(const RoundStock &pin, const TopoDS_Shape &stop, const gp_Pnt &base,
                         const gp_Dir &axis, double sweep, gp_Vec slide = {}) {
    if (pin.bore || !pin.axis.IsParallel(axis, 1e-14)) { return -1; }
    const auto prism = axialPrism(stop, axis, 1e-14);
    if (!prism) { return -1; }
    const gp_Vec u(axis);
    const auto planar = [&](const gp_Pnt &point) {
        const gp_Vec offset(base, point);
        return offset - u * offset.Dot(u);
    };
    const bool linear = sweep == 0;
    const auto p = planar(pin.start);
    const double radius = p.Magnitude(), stroke = slide.Magnitude();
    if (linear) {
        if (stroke <= Precision::Confusion() || std::abs(slide.Dot(u)) > 1e-14 * stroke) { return -1; }
        slide /= stroke;
    } else if (radius <= Precision::Confusion()) { return -1; }
    const auto q = u.Crossed(p);
    const auto end = linear ? slide * stroke : p * std::cos(sweep) + q * std::sin(sweep);
    double minimum = std::numeric_limits<double>::infinity(), fraction = 0;
    for (TopExp_Explorer it(prism->trailing, TopAbs_EDGE); it.More(); it.Next()) {
        const BRepAdaptor_Curve curve(TopoDS::Edge(it.Current()));
        if (curve.GetType() != GeomAbs_Line && curve.GetType() != GeomAbs_Circle) { return -1; }
        const auto a = planar(curve.Value(curve.FirstParameter()));
        const auto b = planar(curve.Value(curve.LastParameter()));
        // A nearest trimmed endpoint supplies a radial line for an
        // orbit, or a projection onto the stroke for a transverse slide.
        std::array<gp_Vec, 6> rays{a, b};
        size_t count = 2;
        const auto examine = [&](const auto &squareDistance) {
            const auto measure = [&](const gp_Vec &center, double station) {
                const double distance = squareDistance(center);
                if (distance < minimum) {
                    minimum = distance;
                    fraction = station;
                }
            };
            measure(p, 0);
            measure(end, 0);
            for (size_t index = 0; index < count; ++index) {
                const auto &ray = rays[index];
                if (linear) {
                    const double distance = ray.Dot(slide);
                    if (distance > 1e-14 * stroke && distance < (1 - 1e-14) * stroke) {
                        measure(slide * distance, distance / stroke);
                    }
                    continue;
                }
                if (ray.SquareMagnitude() == 0) { continue; }
                const double turn = directedOrbitAngle(std::atan2(q.Dot(ray), p.Dot(ray)), sweep);
                if (turn <= 0 || turn >= std::abs(sweep) - 1e-14) { continue; }
                const double angle = std::copysign(turn, sweep);
                measure(p * std::cos(angle) + q * std::sin(angle), turn / std::abs(sweep));
            }
        };
        if (curve.GetType() == GeomAbs_Circle) {
            const auto circle = curve.Circle();
            if (!circle.Axis().Direction().IsParallel(axis, 1e-14)) { return -1; }
            const auto c = planar(circle.Location());
            const double d = c.Magnitude(), r = circle.Radius();
            if (!(r > Precision::Confusion())) { return -1; }
            // The arc interior is closest on the line of centers or at
            // an intersection. Check both alignments for internal bores.
            if (linear) {
                // Foot of the perpendicular and both circle crossings.
                // The local origin is the pin center at the start pose.
                const double foot = c.Dot(slide);
                const double offset = c.Crossed(slide).Magnitude();
                rays[count++] = c;
                if (offset <= r) {
                    const double chord = std::sqrt((r - offset) * (r + offset));
                    rays[count++] = slide * (foot - chord);
                    rays[count++] = slide * (foot + chord);
                }
            } else if (d > 0) {
                const auto radial = c / d;
                rays[count++] = radial;
                rays[count++] = -radial;
                if (std::abs(radius - r) <= d && d <= radius + r) {
                    const double x = (d + (radius - r) * (radius + r) / d) / 2;
                    const auto y = u.Crossed(radial) * std::sqrt(std::max(0.0, (radius - x) * (radius + x)));
                    rays[count++] = radial * x + y;
                    rays[count++] = radial * x - y;
                }
            }
            const auto start = a - c;
            const double span = curve.LastParameter() - curve.FirstParameter();
            const auto direction = gp_Vec(circle.Axis().Direction());
            examine([&](const gp_Vec &center) {
                const auto ray = center - c;
                const double angle = std::atan2(direction.Dot(start.Crossed(ray)), start.Dot(ray));
                if (directedOrbitAngle(angle, 1) <= span) {
                    const double gap = ray.Magnitude() - r;
                    return gap * gap;
                }
                return std::min((center - a).SquareMagnitude(), (center - b).SquareMagnitude());
            });
            continue;
        }
        const double length = (b - a).Magnitude();
        if (!(length > Precision::Confusion())) { return -1; }
        const auto tangent = (b - a) / length;
        const auto normal = u.Crossed(tangent);
        const double offset = a.Dot(normal);
        if (linear) {
            const double rate = slide.Dot(normal);
            if (rate != 0 && std::abs(offset) <= std::abs(rate) * stroke) {
                rays[count++] = slide * (offset / rate);
            }
        } else {
            rays[count++] = normal;
            rays[count++] = -normal;
        }
        if (!linear && std::abs(offset) <= radius) {
            const double chord = std::sqrt((radius - offset) * (radius + offset));
            rays[count++] = normal * offset + tangent * chord;
            rays[count++] = normal * offset - tangent * chord;
        }
        examine([&](const gp_Vec &center) {
            const auto from = center - a;
            return (from - tangent * std::clamp(from.Dot(tangent), 0.0, length)).SquareMagnitude();
        });
    }
    return std::isfinite(minimum) ? fraction : -1;
}

// The difference of the two parallel annuli is itself a disk or annulus.
// Its product with the cap interval contains exactly the translations at
// which the stocks touch or overlap. Minimize distance to that product.
double obliqueCylinderStation(const RoundStock &a, const RoundStock &b, const gp_Vec &travel) {
    const gp_Vec axis(a.axis), offset(a.start, b.start);
    const double rise = travel.Dot(axis), z = offset.Dot(axis);
    const double end = z + b.length * a.axis.Dot(b.axis);
    const double low = std::min(z, end) - a.length, high = std::max(z, end);
    const double inner = std::max(a.bore - b.radius, b.bore - a.radius);
    const double outer = a.radius + b.radius;
    const auto slide = travel - axis * rise;
    const double run = slide.Magnitude();
    if (run <= 1e-14 * travel.Magnitude()) { return -1; }
    const auto direction = slide / run;
    const auto radial = offset - axis * z;
    const double along = radial.Dot(direction), height = radial.Crossed(direction).Magnitude();
    const auto radius = [&](double t) { return std::hypot(run * t - along, height); };
    const auto axialGap = [&](double t) { return t * rise - std::clamp(t * rise, low, high); };
    const auto gap = [&](double t) {
        const double r = radius(t);
        return std::hypot(r - std::clamp(r, inner, outer), axialGap(t));
    };
    std::vector<double> cuts{0, 1};
    const auto split = [&](double t) { if (t > 0 && t < 1) { cuts.push_back(t); } };
    split(low / rise);
    split(high / rise);
    split(along / run);
    // Split at each change in contact type. Outside the outer cylinder
    // squared gap is convex. Inside the bore its second derivative, divided
    // by two, is run² (1 - inner * height² / r³) plus rise² when the caps
    // are apart. Split at its zero too, making the derivative monotone.
    const double turn = std::cbrt(inner * height * height * run * run / travel.SquareMagnitude());
    for (double r : {inner, outer, turn}) {
        if (r <= height) { continue; }
        const double chord = std::sqrt((r - height) * (r + height));
        split((along - chord) / run);
        split((along + chord) / run);
    }
    std::sort(cuts.begin(), cuts.end());
    double minimum = std::min(gap(0), gap(1)), station = 0;
    const auto consider = [&](double t) {
        const double value = gap(t);
        if (value < minimum) { minimum = value; station = t; }
    };
    for (size_t i = 1; i < cuts.size(); ++i) {
        double left = cuts[i - 1], right = cuts[i];
        if (left == right) { continue; }
        consider(left);
        consider(right);
        const double middle = (left + right) / 2, r = radius(middle);
        // Prefer an interior overlap to a zero-distance grazing contact.
        if (low < middle * rise && middle * rise < high && inner < r && r < outer) { return middle; }
        if (r >= inner && r <= outer) { continue; }
        const double boundary = r < inner ? inner : outer;
        // On a concave interval the endpoints already cover the minimum.
        // On a convex one, bisect the derivative to locate its minimum.
        for (int j = 0; j < 60; ++j) {
            const double t = (left + right) / 2;
            if (t == left || t == right) { break; }
            const double d = radius(t);
            if (d == 0) { break; }
            const double slope = rise * axialGap(t) + run * (run * t - along) * ((d - boundary) / d);
            if (slope < 0) { left = t; } else { right = t; }
        }
        consider((left + right) / 2);
    }
    // Re-evaluating either half of a split can put the same minimum
    // a few ulps inside it. Do not spend another split on that pose.
    const double shift = std::min(station, 1 - station) * travel.Magnitude();
    return shift > 1e-12 ? station : 0;
}
}

MCGStatus mcg_pin_slide_station(const MCGShape *moving, const MCGShape *fixed, MCGPoint travel, double *fraction) {
    if (!moving || !fixed || !fraction || !isFinite(travel)) {
        return status(MCG_INVALID_INPUT, "Choose two solids and a finite translation.");
    }
    *fraction = -1;
    return guarded([&] {
        const auto pin = rightCylinderStock(moving->solid);
        const gp_Vec translation = toVec(travel);
        if (pin && std::abs(translation.Dot(gp_Vec(pin->axis))) > 1e-14 * translation.Magnitude()) {
            const auto post = rightCylinderStock(fixed->solid);
            if (post && pin->axis.IsParallel(post->axis, 1e-14)) {
                *fraction = obliqueCylinderStation(*pin, *post, translation);
            }
            return status();
        }
        if (pin && !pin->bore) {
            *fraction = pinPrismStation(*pin, fixed->solid, pin->start, pin->axis, 0, toVec(travel));
        } else if (const auto post = rightCylinderStock(fixed->solid)) {
            if (!pin || !post->bore) {
                *fraction = pinPrismStation(*post, moving->solid, post->start, post->axis, 0, -toVec(travel));
                return status();
            }
            // Parallel tubes translating sideways have a constant axial gap.
            // Center distance along the stroke is convex, so the largest
            // distance occurs at an endpoint and the smallest at the projection.
            const gp_Vec normal(pin->axis), delta = toVec(travel);
            const double length = delta.Magnitude();
            if (!pin->axis.IsParallel(post->axis, 1e-14) || length <= Precision::Confusion()
                || std::abs(normal.Dot(delta)) > 1e-14 * length) { return status(); }
            const gp_Vec offset(pin->start, post->start);
            const auto p = offset - normal * offset.Dot(normal);
            const auto direction = delta / length;
            const double along = p.Dot(direction);
            const double inner = std::max(pin->bore - post->radius, post->bore - pin->radius);
            double station = along;
            if (inner > 0) {
                // If one tube fits through the other, the projection can
                // be empty. Seek the middle of the overlap band instead.
                const double middle = (inner + pin->radius + post->radius) / 2;
                const double height = p.Crossed(direction).Magnitude();
                if (height < middle) {
                    const double half = std::sqrt((middle - height) * (middle + height));
                    station = along - half;
                    if (station <= 0) { station = along + half; }
                }
            }
            *fraction = station > 0 && station < length ? station / length : 0;
        }
        return status();
    });
}

// For pins and annular races parallel to the hinge the axial gap is
// constant. The planar gap is the distance from the current center
// separation to the interval where their radial sections intersect.
MCGStatus mcg_pin_orbit_station(const MCGShape *moving, const MCGShape *fixed, MCGPoint origin, MCGPoint direction,
                                double radians, double *fraction) {
    if (!moving || !fixed || !fraction || !std::isfinite(radians) || radians == 0) {
        return status(MCG_INVALID_INPUT, "Choose two solids and a finite turn.");
    }
    *fraction = -1;
    gp_Pnt base;
    gp_Dir axis;
    if (!parseOriginNormal(origin, direction, base, axis)) { return status(); }
    return guarded([&] {
        const auto a = rightCylinderStock(moving->solid);
        const auto b = rightCylinderStock(fixed->solid);
        if (!a || !b) {
            if (a) { *fraction = pinPrismStation(*a, fixed->solid, base, axis, radians); }
            // In the moving stop's frame the fixed pin turns in reverse.
            if (b) { *fraction = pinPrismStation(*b, moving->solid, base, axis, -radians); }
            return status();
        }
        if (!a->axis.IsParallel(axis, 1e-14) || !b->axis.IsParallel(axis, 1e-14)) { return status(); }
        const gp_Vec u(axis);
        const auto p = u.Crossed(gp_Vec(base, a->start));
        const auto q = u.Crossed(gp_Vec(base, b->start));
        if (p.Magnitude() <= Precision::Confusion() || q.Magnitude() <= Precision::Confusion()) { return status(); }
        const double alignment = std::atan2(u.Dot(p.Crossed(q)), p.Dot(q));
        constexpr double angular = 1e-14;
        const auto travel = [&](double turn) { return directedOrbitAngle(turn, radians); };
        double candidate = travel(alignment);
        const double inner = std::max(a->bore - b->radius, b->bore - a->radius);
        if (inner > 0) {
            // A small part can traverse the entire wall between sampled
            // poses. Probe the middle of the overlap band if reachable.
            // Otherwise the gap is monotone on the occupied side: seek
            // maximum separation in the bore, minimum outside the race.
            const double middle = (inner + a->radius + b->radius) / 2;
            const double r = p.Magnitude(), s = q.Magnitude();
            const double near = std::abs(r - s);
            if ((p - q).Magnitude() < middle) { candidate = travel(alignment + kPi); }
            if (middle >= near && middle <= r + s) {
                const double halfChord = (middle - near) * (middle + near) / (4 * r * s);
                const double angle = 2 * std::asin(std::sqrt(std::clamp(halfChord, 0.0, 1.0)));
                const double crossing = std::min(travel(alignment - angle), travel(alignment + angle));
                if (crossing <= std::abs(radians)) { candidate = crossing; }
            }
        }
        *fraction = candidate < std::abs(radians) - angular ? candidate / std::abs(radians) : 0;
        return status();
    });
}

MCGStatus mcg_prism_axial_gap(const MCGShape *first, const MCGShape *second, MCGPoint direction, double *gap) {
    if (!first || !second || !gap) { return status(MCG_INVALID_INPUT, "Choose two solids and a rotation axis."); }
    *gap = -std::numeric_limits<double>::infinity();
    gp_Pnt base;
    gp_Dir axis;
    if (!parseOriginNormal({}, direction, base, axis)) { return status(); }
    return guarded([&] {
        const auto a = axialPrism(first->solid, axis, 1e-14);
        if (!a) { return status(); }
        const auto b = axialPrism(second->solid, axis, 1e-14);
        if (!b) { return status(); }
        // Rotation about this axis cannot move material through either cap.
        // Subtract points before projecting to keep the calculation local.
        const auto start = BRepAdaptor_Surface(a->trailing).Plane().Location();
        const auto end = BRepAdaptor_Surface(b->trailing).Plane().Location();
        const double offset = gp_Vec(start, end).Dot(gp_Vec(axis));
        *gap = std::max(offset - a->depth, -offset - b->depth);
        return status();
    });
}

// A closed solid bounded entirely by surfaces of revolution about the
// joint axis is unchanged by rotation. An eccentric hole or radial cut
// introduces at least one non-invariant wall, regardless of its size.
MCGStatus mcg_rotation_invariant(const MCGShape *shape, MCGPoint origin, MCGPoint direction, int32_t *invariant) {
    if (!shape || !invariant) { return status(MCG_INVALID_INPUT, "Choose a solid and rotation axis."); }
    *invariant = 0;
    gp_Pnt base;
    gp_Dir axis;
    if (!parseOriginNormal(origin, direction, base, axis)) { return status(); }
    return guarded([&] {
        constexpr double angular = 1e-13;
        const auto coaxial = [&](const gp_Ax1 &other) {
            return axis.IsParallel(other.Direction(), angular)
                && gp_Vec(base, other.Location()).Crossed(gp_Vec(axis)).Magnitude() <= 1e-9;
        };
        int count = 0;
        for (TopExp_Explorer it(shape->solid, TopAbs_FACE); it.More(); it.Next()) {
            if (++count > 128) { return status(); }
            const BRepAdaptor_Surface surface(TopoDS::Face(it.Current()));
            switch (surface.GetType()) {
            case GeomAbs_Plane:
                if (!axis.IsParallel(surface.Plane().Axis().Direction(), angular)) { return status(); }
                break;
            case GeomAbs_Cylinder:
                if (!coaxial(surface.Cylinder().Axis())) { return status(); }
                break;
            case GeomAbs_Cone:
                if (!coaxial(surface.Cone().Axis())) { return status(); }
                break;
            case GeomAbs_Torus:
                if (!coaxial(surface.Torus().Axis())) { return status(); }
                break;
            default:
                return status();
            }
        }
        *invariant = count > 0;
        return status();
    });
}

// Recover a meridian of an analytic turning, independent of tessellation
// and of which seams survived STEP import. The caller revolves this wire
// again and checks the result against the original in both directions.
MCGStatus mcg_turning_section(const MCGShape *shape, MCGFrame *frame, MCGPoint2 *points, size_t capacity, size_t *count) {
    if (!shape || !frame || !points || !count) { return status(MCG_INVALID_INPUT, "Select a turned solid."); }
    *count = 0;
    return guarded([&] {
        MCGProperties props{};
        if (const auto check = oneValidSolid(*shape, props); check.code != MCG_OK) { return check; }
        std::optional<gp_Ax1> spindle;
        for (TopExp_Explorer it(shape->solid, TopAbs_FACE); it.More(); it.Next()) {
            const BRepAdaptor_Surface surface(TopoDS::Face(it.Current()));
            if (surface.GetType() == GeomAbs_Cylinder) { spindle = surface.Cylinder().Axis(); break; }
            if (surface.GetType() == GeomAbs_Cone) { spindle = surface.Cone().Axis(); break; }
        }
        if (!spindle) { return status(MCG_INVALID_INPUT, "Select a turning with cylindrical or conical faces."); }

        gp_Dir axis = spindle->Direction();
        int major = 1;
        for (int i = 2; i <= 3; ++i) {
            if (std::abs(axis.Coord(i)) > std::abs(axis.Coord(major))) { major = i; }
        }
        if (axis.Coord(major) < 0) { axis.Reverse(); }
        const auto base = spindle->Location();
        const auto center = toPnt(props.minimum).Translated(gp_Vec(toPnt(props.minimum), toPnt(props.maximum)) * 0.5);
        const auto origin = base.Translated(gp_Vec(axis) * gp_Vec(base, center).Dot(gp_Vec(axis)));
        int32_t invariant = 0;
        const MCGPoint direction{axis.X(), axis.Y(), axis.Z()};
        const auto check = mcg_rotation_invariant(shape, toPoint(origin), direction, &invariant);
        if (check.code != MCG_OK) { return check; }
        if (!invariant) {
            return status(MCG_INVALID_INPUT, "The body has non-coaxial or unsupported faces. Choose a plain turning without flats, slots or cross holes.");
        }
        const auto radial = gp_Ax2(origin, axis).XDirection().Rotated(gp_Ax1(origin, axis), 0.437);
        const gp_Pln plane(gp_Ax3(origin, axis.Crossed(radial), axis));
        const double span = 1 + toPnt(props.minimum).Distance(toPnt(props.maximum));
        BRepBuilderAPI_MakeFace sheet(plane, -span, span, 0, span);
        const auto common = sheet.IsDone()
            ? evalBoolean<BRepAlgoAPI_Common>(BRepBuilderAPI_Copy(shape->solid, false, false).Shape(), sheet.Face(), false)
            : std::nullopt;
        if (!common) {
            return status(MCG_KERNEL_ERROR, "Could not intersect the solid with a radial plane.");
        }
        const auto faces = mapShapes(*common, TopAbs_FACE);
        const auto wires = mapShapes(*common, TopAbs_WIRE);
        if (faces.Extent() != 1 || wires.Extent() != 1) {
            return status(MCG_INVALID_INPUT, "The axial profile must have a single closed boundary.");
        }
        const auto face = TopoDS::Face(faces(1));
        const auto wire = TopoDS::Wire(wires(1));
        std::vector<MCGPoint2> outline;
        for (BRepTools_WireExplorer edge(wire, face); edge.More(); edge.Next()) {
            if (BRepAdaptor_Curve(edge.Current()).GetType() != GeomAbs_Line) {
                return status(MCG_INVALID_INPUT, "This profile includes a curved edge. Choose straight shoulders, tapers and bores.");
            }
            const gp_Vec p(origin, BRep_Tool::Pnt(edge.CurrentVertex()));
            const double r = p.Dot(gp_Vec(radial));
            if (r < -1e-7 || !std::isfinite(r)) { return status(MCG_INVALID_SHAPE, "Invalid radial section."); }
            outline.push_back({p.Dot(gp_Vec(axis)), std::abs(r) < 1e-9 ? 0.0 : r});
        }
        if (outline.size() < 3 || outline.size() > capacity ||
            outline.size() != static_cast<size_t>(mapShapes(wire, TopAbs_EDGE).Extent())) {
            return status(MCG_INVALID_INPUT, "Choose a simple turning with 3–64 profile segments.");
        }
        const auto start = std::min_element(outline.begin(), outline.end(), [](auto a, auto b) { return a.x < b.x; })->x;
        *frame = {toPoint(origin.Translated(gp_Vec(axis) * start)), direction, {radial.X(), radial.Y(), radial.Z()}};
        for (auto p : outline) { points[(*count)++] = {p.x - start, p.y}; }
        return status();
    });
}

// Rotation preserves each point's distance to the hinge. Bound that
// distance on the solid itself, including any off-center bosses. A cap
// with an open center can also prove a positive inner radius.
MCGStatus mcg_hinge_radii(const MCGShape *shape, MCGPoint origin, MCGPoint direction,
                          double *minimum, double *maximum) {
    if (!shape || !minimum || !maximum) { return status(MCG_INVALID_INPUT, "Choose a solid and hinge axis."); }
    *minimum = 0;
    *maximum = -1;
    gp_Pnt base;
    gp_Dir axis;
    if (!parseOriginNormal(origin, direction, base, axis)) { return status(); }
    return guarded([&] {
        const gp_Vec u(axis);
        const auto planar = [&](const gp_Pnt &point) {
            const gp_Vec v(base, point);
            return v - u * v.Dot(u);
        };
        // The tooth section twists about the local Z axis. Project its
        // padded annulus onto the requested parallel line by triangle inequality.
        if (shape->gear && shape->gear->source.IsEqual(shape->solid)) {
            const auto &t = shape->gear->placement;
            const gp_Vec z(t.Value(1,3), t.Value(2,3), t.Value(3,3));
            if (u.Crossed(z).SquareMagnitude() == 0) {
                const auto &profile = *shape->gear->profile;
                const double d = planar(gp_Pnt(0,0,0).Transformed(t)).Magnitude();
                *minimum = std::max({0., profile.innerBound()-d, d-profile.outerBound()});
                *maximum = d+profile.outerBound();
                return status();
            }
        }
        // A planar face reaches its largest radius on its boundary.
        // A wall parallel to the axis projects to a line or circular arc.
        int faces = 0, edges = 0;
        double outer = 0;
        for (TopExp_Explorer it(shape->solid, TopAbs_FACE); it.More(); it.Next()) {
            if (++faces > 128) { return status(); }
            const BRepAdaptor_Surface surface(TopoDS::Face(it.Current()));
            if (surface.GetType() == GeomAbs_Plane) { continue; }
            if (surface.GetType() != GeomAbs_Cylinder) { return status(); }
            const auto cylinder = surface.Cylinder();
            if (!axis.IsParallel(cylinder.Axis().Direction(), 1e-14)) { return status(); }
            outer = std::max(outer, planar(cylinder.Location()).Magnitude() + cylinder.Radius());
        }
        double nearestEdge = std::numeric_limits<double>::infinity();
        for (TopExp_Explorer it(shape->solid, TopAbs_EDGE); it.More(); it.Next()) {
            if (++edges > 768) { return status(); }
            const BRepAdaptor_Curve curve(TopoDS::Edge(it.Current()));
            if (curve.GetType() == GeomAbs_Circle) {
                const auto circle = curve.Circle();
                if (!axis.IsParallel(circle.Axis().Direction(), 1e-14)) { return status(); }
                // The full supporting circle safely encloses a trimmed arc.
                const double center = planar(circle.Location()).Magnitude();
                outer = std::max(outer, center + circle.Radius());
                nearestEdge = std::min(nearestEdge, std::abs(center - circle.Radius()));
            } else if (curve.GetType() == GeomAbs_Line) {
                const auto a = planar(curve.Value(curve.FirstParameter()));
                const auto b = planar(curve.Value(curve.LastParameter()));
                outer = std::max({outer, a.Magnitude(), b.Magnitude()});
                const auto edge = b - a;
                const double length2 = edge.SquareMagnitude();
                const double t = length2 > 0 ? std::clamp(-a.Dot(edge) / length2, 0.0, 1.0) : 0;
                nearestEdge = std::min(nearestEdge, (a + edge * t).Magnitude());
            } else { return status(); }
        }
        if (!edges || !faces || !std::isfinite(outer) || !std::isfinite(nearestEdge)) { return status(); }
        double inner = 0;
        if (const auto prism = axialPrism(shape->solid, axis, 1e-14)) {
            const auto cap = BRepAdaptor_Surface(prism->trailing).Plane();
            const auto center = base.Translated(u * gp_Vec(base, cap.Location()).Dot(u));
            if (BRepClass_FaceClassifier(prism->trailing, center, Precision::Confusion()).State() == TopAbs_OUT) {
                inner = nearestEdge;
            }
        }
        const double pad = Precision::Confusion() + 64 * std::numeric_limits<double>::epsilon()
            * std::max(outer, base.XYZ().Modulus());
        *minimum = std::max(0.0, inner - pad);
        *maximum = outer + pad;
        return status();
    });
}

namespace {
// A convex profile translated along a segment fills the convex hull of
// its two end positions. Use the direction of travel as local X so each
// Y slice grows by exactly the stroke, including at oblique rail angles.
TopoDS_Face sweptPolygonCap(const TopoDS_Face &cap, const gp_Ax3 &basis, double stroke, int sides) {
    const auto edges = mapShapes(cap, TopAbs_EDGE);
    if (edges.Extent() != sides || mapShapes(cap, TopAbs_WIRE).Extent() != 1) { return {}; }
    const gp_Pln plane(basis);
    const auto project = [&](const gp_Pnt &p) {
        const gp_Vec v(basis.Location(), p);
        return gp_Pnt2d(v.Dot(gp_Vec(basis.XDirection())), v.Dot(gp_Vec(basis.YDirection())));
    };
    std::vector<MCGCurve> lines;
    for (int i = 1; i <= sides; ++i) {
        const auto ends = straightEdgeEndpoints(TopoDS::Edge(edges(i)), &plane);
        if (!ends) { return {}; }
        lines.push_back(lineCurve(project((*ends)[0]), project((*ends)[1])));
    }
    const auto profile = convexOutline(lines.data(), lines.size());
    if (!profile || !shellCapAreaMatches(cap, profile->area)) { return {}; }
    std::vector<gp_Pnt2d> points;
    for (const auto &vertex : profile->vertices) {
        points.push_back(vertex.point);
        points.push_back(vertex.point.Translated(gp_Vec2d(stroke, 0)));
    }
    std::sort(points.begin(), points.end(), [](const auto &a, const auto &b) {
        return a.X() == b.X() ? a.Y() < b.Y() : a.X() < b.X();
    });
    PolygonLoftRing rim;
    const auto chain = [&](auto first, auto last) {
        std::vector<gp_Pnt2d> half;
        for (; first != last; ++first) {
            while (half.size() >= 2) {
                const auto &a = half[half.size() - 2], &b = half.back();
                if (gp_Vec2d(a, b).Crossed(gp_Vec2d(b, *first)) > 0) { break; }
                half.pop_back();
            }
            half.push_back(*first);
        }
        half.pop_back(); // shared with the other half
        for (const auto &point : half) { rim.corners.push_back(shellPoint(basis, point)); }
    };
    chain(points.begin(), points.end());
    chain(points.rbegin(), points.rend());
    const auto face = loftLoopCap<PolygonLoftRing>(plane, rim, nullptr);
    const auto range = std::minmax_element(points.begin(), points.end(),
        [](const auto &a, const auto &b) { return a.Y() < b.Y(); });
    const double area = profile->area + stroke * (range.second->Y() - range.first->Y());
    return !face.IsNull() && shellCapAreaMatches(face, area) ? face : TopoDS_Face{};
}

// A transverse cylinder sweeps a stadium. For an annular section,
// a point remains empty only if it stays in the bore for the entire
// stroke. Squared distance to the moving center is convex in time,
// so it suffices to intersect the two endpoint bore disks.
TopoDS_Face sweptRoundCap(const RoundStock &stock, const gp_Vec &delta) {
    const gp_Ax2 plane(gp_Pnt(), stock.axis, gp_Dir(delta));
    const auto x = gp_Vec(plane.XDirection()), y = gp_Vec(plane.YDirection());
    const double length = delta.Magnitude(), radius = stock.radius, bore = stock.bore;
    const auto far = plane.Translated(x * length);
    const auto arc = [&](const gp_Ax2 &frame, double r, double center, double half) {
        return BRepBuilderAPI_MakeEdge(gp_Circ(frame, r), center - half, center + half).Edge();
    };
    BRepBuilderAPI_MakeWire outer;
    outer.Add(arc(far, radius, 0, kPi / 2));
    outer.Add(BRepBuilderAPI_MakeEdge(far.Location().Translated(y * radius), plane.Location().Translated(y * radius)).Edge());
    outer.Add(arc(plane, radius, kPi, kPi / 2));
    outer.Add(BRepBuilderAPI_MakeEdge(plane.Location().Translated(-y * radius), far.Location().Translated(-y * radius)).Edge());
    if (!outer.IsDone()) { return {}; }
    BRepBuilderAPI_MakeFace cap(gp_Pln(plane), outer.Wire(), true);
    double area = kPi * radius * radius + 2 * radius * length;
    if (length < 2 * bore) {
        // Reject a near-degenerate lens rather than report a false contact.
        if (2 * bore - length <= tolerance || length <= tolerance) { return {}; }
        const double half = std::acos(length / (2 * bore));
        BRepBuilderAPI_MakeWire hole;
        hole.Add(arc(plane, bore, 0, half));
        hole.Add(arc(far, bore, kPi, half));
        if (!hole.IsDone()) { return {}; }
        cap.Add(TopoDS::Wire(hole.Wire().Reversed()));
        area -= 2 * bore * bore * half - length * bore * std::sin(half);
    }
    if (!cap.IsDone() || !shellCapAreaMatches(cap.Face(), area)) { return {}; }
    return TopoDS::Face(cap.Face().Moved(translationLocation(gp_Vec(stock.start.XYZ()))));
}

struct SliderSweep { TopoDS_Face cap; gp_Vec length; };
std::optional<SliderSweep> sliderSweep(const TopoDS_Shape &shape, const gp_Vec &delta) {
    const gp_Dir axis(delta);
    constexpr double angular = 1e-12;
    // Axial motion preserves the entire trailing profile, including holes.
    if (const auto prism = axialPrism(shape, axis, angular)) {
        return SliderSweep{prism->trailing, delta + gp_Vec(axis) * prism->depth};
    }
    const auto faces = mapShapes(shape, TopAbs_FACE);
    if (faces.Extent() == 3 || faces.Extent() == 4) {
        if (const auto stock = rightCylinderStock(shape); stock && std::abs(stock->axis.Dot(axis)) <= 1e-14) {
            const auto cap = sweptRoundCap(*stock, delta);
            if (!cap.IsNull()) { return SliderSweep{cap, gp_Vec(stock->axis) * stock->length}; }
        }
        return std::nullopt;
    }
    if (faces.Extent() < 5 || faces.Extent() > 18) { return std::nullopt; }
    for (int i = 1; i <= faces.Extent(); ++i) {
        const BRepAdaptor_Surface surface(TopoDS::Face(faces(i)));
        if (surface.GetType() != GeomAbs_Plane) { return std::nullopt; }
        const auto normal = surface.Plane().Axis().Direction();
        if (std::abs(normal.Dot(axis)) > angular) { continue; }
        const auto prism = axialPrism(shape, normal, angular);
        if (!prism) { continue; }
        const gp_Ax3 basis(BRepAdaptor_Surface(prism->trailing).Plane().Location(), normal, axis);
        auto cap = sweptPolygonCap(prism->trailing, basis, delta.Magnitude(), faces.Extent() - 2);
        if (!cap.IsNull()) { return SliderSweep{cap, gp_Vec(normal) * prism->depth}; }
    }
    return std::nullopt;
}
// For a convex polyhedron the forward-facing facets move to the end
// pose. The others remain at the start. Each edge separating these sets
// traces one planar side of the swept solid, even for a skew translation.
bool polyhedralSlide(const TopoDS_Shape &input, const gp_Vec &delta, MCGShape **out) {
    const int count = mapShapes(input, TopAbs_FACE).Extent();
    if (count < 4 || count > 32 || mapShapes(input, TopAbs_EDGE).Extent() > 90) { return false; }
    for (TopExp_Explorer it(input, TopAbs_FACE); it.More(); it.Next()) {
        if (BRepAdaptor_Surface(TopoDS::Face(it.Current())).GetType() != GeomAbs_Plane) { return false; }
    }
    // Isolate sewing from the model, including edge tolerances and p-curves.
    BRepBuilderAPI_Copy copy(input, true, false);
    const auto &shape = copy.Shape();
    const auto vertices = mapShapes(shape, TopAbs_VERTEX);
    const auto edges = mapShapes(shape, TopAbs_EDGE);
    std::vector<int> incidence(edges.Extent() + 1), forward(edges.Extent() + 1);
    std::vector<AnalyticBoundaryFace> skin;
    MCGProperties stock{};
    if (oneValidSolid(shape, stock).code != MCG_OK) { return false; }
    double volume = stock.volume;
    const auto shift = translationLocation(delta);
    for (TopExp_Explorer it(shape, TopAbs_FACE); it.More(); it.Next()) {
        const auto face = TopoDS::Face(it.Current());
        if (!isOriented(face) || mapShapes(face, TopAbs_WIRE).Extent() != 1) { return false; }
        const auto plane = BRepAdaptor_Surface(face).Plane();
        auto normal = gp_Vec(plane.XAxis().Direction()).Crossed(gp_Vec(plane.YAxis().Direction()));
        if (face.Orientation() == TopAbs_REVERSED) { normal.Reverse(); }
        // With straight edges, these supporting half-spaces certify
        // convexity. A notch or pocket fails at least one of them.
        for (int i = 1; i <= vertices.Extent(); ++i) {
            const auto vertex = BRep_Tool::Pnt(TopoDS::Vertex(vertices(i)));
            if (gp_Vec(plane.Location(), vertex).Dot(normal) > Precision::Confusion()) { return false; }
        }
        const double advance = delta.Dot(normal);
        if (std::abs(advance) > 1e-10 && std::abs(advance) <= Precision::Confusion()) { return false; }
        const bool moves = advance > Precision::Confusion();
        const auto boundary = mapShapes(face, TopAbs_EDGE);
        for (int j = 1; j <= boundary.Extent(); ++j) {
            const int edge = edges.FindIndex(boundary(j));
            if (!edge || !straightEdgeEndpoints(TopoDS::Edge(boundary(j)), &plane)) { return false; }
            ++incidence[edge];
            if (moves) { ++forward[edge]; }
        }
        // The volume increase is the projected area times stroke.
        if (moves) { volume += surfaceArea(face) * advance; }
        skin.push_back({moves ? TopoDS::Face(face.Moved(shift)) : face, std::to_string(skin.size())});
    }
    for (int i = 1; i <= edges.Extent(); ++i) {
        if (incidence[i] != 2) { return false; }
        if (forward[i] != 1) { continue; }
        const auto endpoints = straightEdgeEndpoints(TopoDS::Edge(edges(i)));
        if (!endpoints) { return false; }
        const auto &a = (*endpoints)[0], &b = (*endpoints)[1];
        const auto wall = loftQuadrilateral({a, b, b.Translated(delta), a.Translated(delta)});
        if (wall.IsNull()) { return false; }
        skin.push_back({wall, std::to_string(skin.size())});
    }
    return finishAnalyticBody(skin, volume, "slider", "envelope", out).code == MCG_OK;
}
}

MCGStatus mcg_slider_envelope(const MCGShape *moving, MCGPoint travel, MCGShape **out) {
    if (const auto r = initOut(out, "Missing slider envelope output."); r.code != MCG_OK) { return r; }
    if (!moving || !isFinite(travel) || toVec(travel).Magnitude() < Precision::Confusion()) {
        return status(MCG_INVALID_INPUT, "Choose a body and a nonzero translation.");
    }
    return guarded([&] {
        const auto unsupported = status(MCG_UNSUPPORTED_TOPOLOGY, "No certified envelope for this travel direction.");
        const auto delta = toVec(travel);
        const auto prism = sliderSweep(moving->solid, delta);
        if (!prism) { return polyhedralSlide(moving->solid, delta, out) ? status() : unsupported; }
        BRepPrimAPI_MakePrism sweep(prism->cap, prism->length, true);
        if (!sweep.IsDone() || sweep.Shape().ShapeType() != TopAbs_SOLID) { return unsupported; }
        auto result = std::make_unique<MCGShape>();
        result->solid = sweep.Shape();
        *out = result.release();
        return status();
    });
}

namespace {
// One slice is a rotation of the base section to within gearRotationPoles'
// interpolation error (< 1e-12 of the radius). At the modeling envelope
// this and the sewing tolerance fit inside the additional padding below.
struct GearSection {
    const ToothProfile &profile;
    gp_XY origin;
    double base, phase, speed;

    explicit GearSection(const MCGShape::Gear &gear)
        : profile(*gear.profile), origin(gear.placement.Value(1,4), gear.placement.Value(2,4)),
          base(gear.placement.Value(3,4)), phase(std::atan2(gear.placement.Value(2,1), gear.placement.Value(1,1))),
          speed((profile.returning ? 2 : 1) * profile.twist / profile.width) {}

    struct Rotation {
        gp_XY origin;
        double c, s;
        gp_XY apply(const gp_XY &p) const {
            return origin + gp_XY(p.X()*c - p.Y()*s, p.X()*s + p.Y()*c);
        }
    };
    Rotation at(double z) const {
        const double h = z - base;
        const double angle = phase + speed * (profile.returning ? std::min(h, profile.width - h) : h);
        return {origin, std::cos(angle), std::sin(angle)};
    }
};

bool disjointGearWalls(const MCGShape &first, const MCGShape &second) {
    const auto supported = [](const MCGShape &s) {
        if (!s.gear || !s.gear->source.IsEqual(s.solid)) { return false; }
        const auto &t = s.gear->placement;
        return t.Value(3,1) == 0 && t.Value(3,2) == 0 && t.Value(3,3) == 1
            && !t.IsNegative() && t.ScaleFactor() == 1;
    };
    if (!supported(first) || !supported(second)) { return false; }
    const bool swap = first.gear->profile->ring;
    const GearSection a(*(swap ? second : first).gear), b(*(swap ? first : second).gear);
    const double low = std::max(a.base, b.base), high = std::min(a.base+a.profile.width, b.base+b.profile.width);
    if (a.profile.ring || !(low < high)) { return false; }
    constexpr double pad = ToothProfile::padding;
    // A's axis is in its filled tooth outline (ignore any bore). B's
    // axis must lie outside A. For a ring, A's axis must lie in its void.
    // This rules out containment even when the walls never intersect.
    const double distance = (a.origin - b.origin).Modulus();
    if (!(a.profile.inner > pad && b.profile.inner > pad && distance > a.profile.outer + pad &&
          (b.profile.ring ? distance < b.profile.inner - pad : distance > b.profile.outer + pad))) { return false; }

    using Segment = ToothProfile::Segment;
    struct Box { double x0, x1, y0, y1; };
    const auto bounds = [](const Segment &edge, const GearSection::Rotation &r, double margin) {
        const auto p = r.apply(edge.a), q = r.apply(edge.b);
        return Box{std::min(p.X(),q.X())-margin, std::max(p.X(),q.X())+margin,
                   std::min(p.Y(),q.Y())-margin, std::max(p.Y(),q.Y())+margin};
    };
    // Every point stays within radius * |delta angle| of its mid-slice
    // position, including across a herringbone reversal. Subdivide only
    // ambiguous intervals. Exhaustion always falls through to OCCT.
    const double va = std::abs(a.speed) * (a.profile.outer + pad);
    const double vb = std::abs(b.speed) * (b.profile.outer + pad);
    const double mid = (low + high) * .5, half = (high - low) * .5;
    const auto ra = a.at(mid), rb = b.at(mid);
    std::vector<Box> boxes;
    boxes.reserve(b.profile.boundary.size());
    for (const auto &e : b.profile.boundary) { boxes.push_back(bounds(e, rb, pad + vb*half)); }
    int budget = 150000;
    for (const auto &e : a.profile.boundary) {
        const auto box = bounds(e, ra, pad + va*half);
        const double dx = std::max({0., box.x0-b.origin.X(), b.origin.X()-box.x1});
        const double dy = std::max({0., box.y0-b.origin.Y(), b.origin.Y()-box.y1});
        if (dx*dx+dy*dy > (b.profile.outer+pad)*(b.profile.outer+pad)) { continue; }
        for (size_t i = 0; i < boxes.size(); ++i) {
            const auto &other = boxes[i];
            if (box.x1 < other.x0 || other.x1 < box.x0 || box.y1 < other.y0 || other.y1 < box.y0) { continue; }
            const auto &f = b.profile.boundary[i];
            const auto clear = [&](auto &&self, double z, double reach, int depth) -> bool {
                if (--budget < 0) { return false; }
                const auto l = a.at(z), r = b.at(z);
                const auto p = l.apply(e.a), q = l.apply(e.b), u = r.apply(f.a), v = r.apply(f.b);
                const double margin = 2*pad + (va + vb)*reach;
                const auto separated = [&](const gp_XY &axis) {
                    const double pl = p.Dot(axis), ql = q.Dot(axis), ur = u.Dot(axis), vr = v.Dot(axis);
                    const double gap = std::max(std::min(pl,ql)-std::max(ur,vr), std::min(ur,vr)-std::max(pl,ql));
                    return gap > margin * axis.Modulus();
                };
                const auto x = q-p, y = v-u;
                if (separated(gp_XY(-x.Y(),x.X())) || separated(gp_XY(-y.Y(),y.X())) ||
                    separated(x) || separated(y) || separated(p-u) || separated(q-v) || separated(p-v) || separated(q-u)) {
                    return true;
                }
                if (!depth || (va+vb)*reach < 1e-6) { return false; }
                reach *= .5;
                return self(self, z-reach, reach, depth-1) && self(self, z+reach, reach, depth-1);
            };
            if (!clear(clear, mid, half, 16)) { return false; }
        }
    }
    return true;
}

struct Intersection {
    TopoDS_Shape left, right;
};

MCGStatus screenIntersection(const MCGShape *first, const MCGShape *second, gp_Vec &center, bool &needsIntersect) {
    needsIntersect = false;
    if (!first || !second) { return status(MCG_MISSING_INPUT, "Select two solid bodies to check interference."); }
    return guarded([&] {
        MCGProperties a{}, b{};
        if (const auto check = oneValidSolid(*first, a); check.code != MCG_OK) { return check; }
        if (const auto check = oneValidSolid(*second, b); check.code != MCG_OK) { return check; }
        if (!boxesOverlap(a, b, true)) { return status(); }
        if (first->gear || second->gear) {
            // Try both axes. The tight separator can be either the shaft
            // inside the gear bore or the housing around an orbiting gear.
            for (const auto &box : {a, b}) {
                const MCGPoint axis{0,0,1}, centerPt{(box.minimum.x+box.maximum.x)*.5, (box.minimum.y+box.maximum.y)*.5, 0};
                double r0, r1, s0, s1;
                if (mcg_hinge_radii(first, centerPt, axis, &r0, &r1).code == MCG_OK && r1 >= r0 &&
                    mcg_hinge_radii(second, centerPt, axis, &s0, &s1).code == MCG_OK && s1 >= s0 &&
                    (r1 < s0 || s1 < r0)) { return status(); }
            }
            if (disjointGearWalls(*first, *second)) { return status(); }
        }
        if (externalCylinderGap(first->solid, second->solid)) { return status(); }

        center = pairCenter(a, b);
        if (disjointPrismFootprints(*first, *second, center)) { return status(); }
        needsIntersect = true;
        return status();
    });
}

MCGStatus intersect(const Intersection &job, double &volume) {
    return guarded([&] {
        BRepAlgoAPI_Common common;
        if (!runBoolean(common, job.left, job.right, false) || common.Shape().IsNull()) {
            return status(MCG_KERNEL_ERROR, "OCCT could not compute the shared volume.");
        }
        if (common.HasWarnings()) {
            return status(MCG_KERNEL_ERROR, "OCCT reported warnings while computing the shared volume.");
        }
        return commonSolidVolume(common.Shape(), MCG_INPUT_NONE, 0, volume);
    });
}
}

MCGStatus mcg_overlap_volume(const MCGShape *first, const MCGShape *second, double *volume) {
    if (!volume) { return status(MCG_INVALID_INPUT, "An overlap volume output is required."); }
    *volume = 0;
    const MCGShape *pair[]{first, second};
    MCGOverlapResult measured{};
    const auto check = mcg_overlap_batch(pair, 1, &measured, nullptr, nullptr);
    if (check.code != MCG_OK) { return check; }
    *volume = measured.volume;
    return measured.status;
}

MCGStatus mcg_overlap_batch(const MCGShape *const *pairs, size_t count, MCGOverlapResult *results,
                            MCGShouldCancel cancel, const void *context) {
    if (!pairs || !results || !count || count > 4096) { return status(MCG_INVALID_INPUT, "Invalid overlap batch."); }
    return guarded([&] {
        // Perform screening and read the verification caches serially. Only shapes
        // referenced by multiple surviving pairs need isolated geometry copies.
        std::vector<size_t> pending;
        std::vector<gp_Vec> centers;
        pending.reserve(count);
        centers.reserve(count);
        std::unordered_map<const MCGShape *, size_t> uses;
        uses.reserve(count * 2);
        for (size_t i = 0; i < count; ++i) {
            if (cancel && cancel(context)) { return status(MCG_CANCELLED); }
            results[i].volume = 0;
            gp_Vec center;
            bool needsIntersect = false;
            results[i].status = screenIntersection(pairs[2*i], pairs[2*i+1], center, needsIntersect);
            if (results[i].status.code == MCG_OK && needsIntersect) {
                pending.push_back(i);
                centers.push_back(center);
                ++uses[pairs[2*i]];
                ++uses[pairs[2*i+1]];
            }
        }
        const size_t n = pending.size();
        if (n) {
            std::vector<Intersection> jobs(n);
            for (size_t k = 0; k < n; ++k) {
                if (cancel && cancel(context)) { return status(MCG_CANCELLED); }
                const size_t i = pending[k];
                const auto *first = pairs[2*i], *second = pairs[2*i+1];
                const auto local = localCenterLocation(centers[k]);
                const bool isolateLeft = n > 1 && uses[first] > 1;
                const bool isolateRight = n > 1 && uses[second] > 1;
                jobs[k].left = placeLocalCopy(first->solid, local, isolateLeft);
                jobs[k].right = placeLocalCopy(second->solid, local, isolateRight);
            }
            // A threaded part may take much longer than a simple prism.
            // Let each lane pick up another pair as soon as it becomes free.
            std::atomic<size_t> next{0};
            parallelLanes(std::min<size_t>(12, n), [&](size_t) {
                while (true) {
                    const size_t k = next.fetch_add(1, std::memory_order_relaxed);
                    if (k >= n || (cancel && cancel(context))) { break; }
                    const size_t i = pending[k];
                    results[i].status = intersect(jobs[k], results[i].volume);
                }
            });
        }
        return cancel && cancel(context) ? status(MCG_CANCELLED) : status();
    });
}

namespace {
constexpr ScopedBooleanPolicy stlBoolean{"STL preparation was canceled.", false};
}

MCGStatus mcg_stl_shell_relation(const MCGShape *first, const MCGShape *second, MCGShouldCancel shouldCancel,
                                 const void *context, double *distance, double *volume) {
    if (!first || !second || !distance || !volume) {
        return status(MCG_INVALID_INPUT, "An STL shell check requires two bodies and measurement outputs.");
    }
    *distance = *volume = 0;
    return guarded([&] {
        const auto progress = makeProgress(shouldCancel, context);
        if (isCancelled(progress)) { return status(MCG_CANCELLED, stlBoolean.canceled); }
        MCGProperties a{}, b{};
        if (const auto check = properties(*first, a, MCG_INVALID_SHAPE); check.code != MCG_OK) { return check; }
        if (const auto check = properties(*second, b, MCG_INVALID_SHAPE); check.code != MCG_OK) { return check; }
        const auto toLocal = localCenterLocation(pairCenter(a, b));
        const auto lhs = placeLocalCopy(first->solid, toLocal), rhs = placeLocalCopy(second->solid, toLocal);
        if (boxesOverlap(a, b, true)) {
            if (const auto check = measureScopedOverlap({lhs}, {rhs}, progress, MCG_INPUT_NONE, 0,
                                                        "OCCT could not prove the shells' shared volume.", stlBoolean, *volume);
                check.code != MCG_OK) { return check; }
            if (*volume > 0) { return status(); }
        }
        BRepExtrema_DistShapeShape extrema;
        extrema.LoadS1(lhs);
        extrema.LoadS2(rhs);
        extrema.SetDeflection(Precision::Confusion());
        const auto done = extrema.Perform(Message_ProgressIndicator::Start(progress));
        if (isCancelled(progress)) { return status(MCG_CANCELLED, stlBoolean.canceled); }
        if (!done || extrema.InnerSolution() || extrema.NbSolution() < 1 || !std::isfinite(extrema.Value())) {
            return status(MCG_KERNEL_ERROR, "OCCT could not prove the clearance between the STL shells.");
        }
        *distance = extrema.Value();
        return status();
    });
}

MCGStatus mcg_union_for_stl(const MCGShape *const *bodies, size_t count, MCGShouldCancel shouldCancel,
                            const void *context, MCGShape **out) {
    if (out) { *out = nullptr; }
    if (!out || !bodies || count < 2 || count > 64) {
        return status(MCG_INVALID_INPUT, "Select 2 to 64 bodies for a native STL union.");
    }
    return guarded([&] {
        const auto progress = makeProgress(shouldCancel, context);
        std::vector<MCGProperties> sourceProperties(count);
        Bnd_Box bounds;
        double sum = 0;
        for (size_t i = 0; i < count; ++i) {
            if (isCancelled(progress)) { return status(MCG_CANCELLED, stlBoolean.canceled); }
            if (!bodies[i]) { return status(MCG_MISSING_INPUT, "An STL union body is unavailable."); }
            auto &source = sourceProperties[i];
            if (const auto check = oneValidSolid(*bodies[i], source); check.code != MCG_OK) { return check; }
            sum += source.volume;
            bounds.Add(toPnt(source.minimum));
            bounds.Add(toPnt(source.maximum));
        }
        const auto toLocal = localCenterLocation(bounds);
        NCollection_List<TopoDS_Shape> primary, tools;
        std::vector<TopoDS_Shape> inputs;
        inputs.reserve(count);
        for (size_t i = 0; i < count; ++i) {
            if (isCancelled(progress)) { return status(MCG_CANCELLED, stlBoolean.canceled); }
            inputs.push_back(placeLocalCopy(bodies[i]->solid, toLocal));
            (i == 0 ? primary : tools).Append(inputs.back());
        }
        BRepAlgoAPI_Fuse fuse;
        if (const auto check = buildScopedBoolean(fuse, primary, tools, false, progress, MCG_INPUT_NONE, 0,
                                                  "OCCT could not produce a native STL union. Try exporting the bodies separately.",
                                                  stlBoolean);
            check.code != MCG_OK) { return check; }
        const auto merged = solidsShape(fuse.Shape());
        if (merged.IsNull()) { return status(MCG_EMPTY_RESULT, "The native STL union contains no solids."); }
        if (isCancelled(progress)) { return status(MCG_CANCELLED, stlBoolean.canceled); }
        const auto world = merged.Moved(toLocal.Inverted());
        MCGProperties result{};
        if (const auto check = properties(world, result); check.code != MCG_OK) { return check; }
        const double boundsTolerance = std::max(2e-6, 1e-10 * bounds.CornerMax().Distance(bounds.CornerMin()));
        if (result.volume > sum + std::max(1e-7, sum * 1e-8)
            || toPnt(result.minimum).Distance(bounds.CornerMin()) > boundsTolerance
            || toPnt(result.maximum).Distance(bounds.CornerMax()) > boundsTolerance) {
            return status(MCG_INVALID_SHAPE, "The native STL union changed the source bounds or added unexpected volume.");
        }
        for (size_t i = 0; i < count; ++i) {
            double shared = 0;
            if (const auto check = measureScopedOverlap({inputs[i]}, {merged}, progress, MCG_INPUT_NONE, 0,
                                                        "OCCT could not prove that the STL union contains every selected body.",
                                                        stlBoolean, shared); check.code != MCG_OK) { return check; }
            const auto expected = sourceProperties[i].volume;
            if (std::abs(shared - expected) > std::max(1e-7, expected * 1e-8)) {
                return status(MCG_INVALID_SHAPE, "The native STL union did not retain all source material.");
            }
        }
        if (isCancelled(progress)) { return status(MCG_CANCELLED, stlBoolean.canceled); }
        auto output = makeResultShape(world, "stl-union");
        output->remember(result);
        *out = output.release();
        return status();
    });
}

namespace {
std::optional<gp_Circ> analyticEdgeCircle(const TopoDS_Edge &edge) {
    if (!isGeometricEdge(edge)) { return std::nullopt; }
    const BRepAdaptor_Curve curve(edge);
    return curve.GetType() == GeomAbs_Circle ? std::optional(curve.Circle()) : std::nullopt;
}

template <typename Eval>
class LambdaIntegrand final : public math_Function {
    Eval eval;
public:
    explicit LambdaIntegrand(Eval eval) : eval(std::move(eval)) {}
    bool Value(double parameter, double &value) override {
        value = eval(parameter);
        return std::isfinite(value);
    }
};

template <typename Eval>
std::optional<double> integrateEdge(double first, double last, Eval eval) {
    constexpr double relativeError = 1e-12;
    LambdaIntegrand<Eval> integrand(std::move(eval));
    const math_KronrodSingleIntegration result(integrand, first, last, 15, relativeError, 64);
    return result.IsDone() && std::isfinite(result.Value()) && result.ErrorReached() <= relativeError
        ? std::optional(result.Value()) : std::nullopt;
}

MCGStatus measureEllipticArc(const TopoDS_Edge &edge, const BRepAdaptor_Curve &curve, double &value, MCGPoint *position) {
    const auto ellipse = curve.Ellipse();
    const double major = ellipse.MajorRadius(), minor = ellipse.MinorRadius();
    const double first = curve.FirstParameter(), last = curve.LastParameter();
    // Shift unit moments by +2 so relative quadrature error stays meaningful near the axes.
    const auto integrate = [&](int mode) {
        return integrateEdge(first, last, [=](double t) {
            const double s = std::sin(t), c = std::cos(t), speed = std::hypot(major * s, minor * c);
            return mode == 1 ? speed * (2 + c) : mode == 2 ? speed * (2 + s) : speed;
        });
    };
    const auto length = integrate(0);
    if (!length || *length <= 0) { return status(MCG_INVALID_SHAPE, "The elliptical edge length could not be measured."); }
    if (position) {
        auto centroid = ellipse.Location();
        if (!BRep_Tool::IsClosed(edge) || std::abs(last - first - kTwoPi) > Precision::Angular()) {
            const auto x = integrate(1), y = integrate(2);
            if (!x || !y) { return status(MCG_INVALID_SHAPE, "The elliptical edge centroid could not be measured."); }
            centroid.Translate(gp_Vec(ellipse.XAxis().Direction()) * (major * (*x / *length - 2))
                               + gp_Vec(ellipse.YAxis().Direction()) * (minor * (*y / *length - 2)));
        }
        *position = toPoint(centroid);
    }
    value = *length;
    return status();
}

MCGStatus measureCurveArc(const BRepAdaptor_Curve &curve, double &value, MCGPoint *position) {
    // Integrate before applying the placement so a remote translation cannot cancel first-moment digits.
    const Adaptor3d_Curve &local = curve.Is3DCurve()
        ? static_cast<const Adaptor3d_Curve &>(curve.Curve())
        : static_cast<const Adaptor3d_Curve &>(curve.CurveOnSurface());
    const double first = local.FirstParameter(), last = local.LastParameter();
    NCollection_Array1<double> spanBounds(1, local.NbIntervals(GeomAbs_CN) + 1);
    local.Intervals(spanBounds, GeomAbs_CN);
    const auto integrate = [&](auto eval) -> std::optional<double> {
        double total = 0;
        for (int i = spanBounds.Lower(); i < spanBounds.Upper(); ++i) {
            const auto lo = std::max(spanBounds(i), first), hi = std::min(spanBounds(i + 1), last);
            if (hi <= lo) { continue; }
            const auto part = integrateEdge(lo, hi, eval);
            if (!part) { return std::nullopt; }
            total += *part;
        }
        return std::isfinite(total) ? std::optional(total) : std::nullopt;
    };
    const auto localLength = integrate([&](double t) {
        gp_Pnt p; gp_Vec v; local.D1(t, p, v); return v.Magnitude();
    });
    const double length = localLength.value_or(0) * std::abs(curve.Trsf().ScaleFactor());
    if (!std::isfinite(length) || length <= 0) { return status(MCG_INVALID_SHAPE, "The curved edge length could not be measured."); }
    if (position) {
        const auto origin = local.Value(first + (last - first) * 0.5);
        auto centroid = origin;
        for (int coord = 1; coord <= 3; ++coord) {
            const double base = origin.Coord(coord);
            const auto result = integrate([&, coord, base](double t) {
                gp_Pnt p; gp_Vec v; local.D1(t, p, v);
                return v.Magnitude() * (2 + (p.Coord(coord) - base) / *localLength);
            });
            if (!result) { return status(MCG_INVALID_SHAPE, "The curved edge centroid could not be measured."); }
            centroid.SetCoord(coord, base + (*result - 2 * *localLength));
        }
        *position = toPoint(centroid.Transformed(curve.Trsf()));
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
            *position = toPoint(BRep_Tool::Pnt(TopoDS::Vertex(subshape)));
        } else {
            if (!value) { return status(MCG_INVALID_INPUT, "A value output is required."); }
            if (type == TopAbs_EDGE) {
                const auto edge = TopoDS::Edge(subshape);
                if (isGeometricEdge(edge)) {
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
            if (position) { *position = toPoint(properties.CentreOfMass()); }
        }
        return status();
    });
}

MCGStatus mcg_tilt_face(const MCGShape *target, const char *key, double angle, double heading, double pivotOffset,
                        const char *seed, MCGShape **out) {
    if (!out || !target || !key || !seed) { return status(MCG_INVALID_INPUT, "Choose a planar face to tilt."); }
    *out = nullptr;
    if (!std::isfinite(angle) || std::abs(angle) < 1e-6 || std::abs(angle) > kPi / 3
        || !std::isfinite(heading) || !std::isfinite(pivotOffset) || std::abs(pivotOffset) > kEnvelopeLimit) {
        return status(MCG_INVALID_INPUT, "Enter a nonzero tilt up to 60° and a valid hinge position.", MCG_INPUT_AMOUNT);
    }
    return guarded([&] {
        return draftBody(*target, nullptr, &key, 1, angle, seed, out, TiltHinge{heading, pivotOffset});
    });
}

namespace {
template <typename Verify>
MCGStatus applyDirectEditBoolean(bool addMaterial, const MCGShape *target, const TopoDS_Shape &tool,
                                 double beforeVolume, double expectedDelta, double relativeTol, double minTol,
                                 bool simplify, bool rejectWarnings, const MCGStatus &failure,
                                 Verify &&verify, MCGShape **out) {
    const auto run = [&](auto op) {
        if (!runBoolean(op, target->solid, tool, true) || (rejectWarnings && op.HasWarnings())) { return failure; }
        if (simplify) { op.SimplifyResult(); }
        MCGProperties after{};
        if (oneValidSolid(op.Shape(), after).code != MCG_OK || !std::isfinite(expectedDelta)
            || std::abs(after.volume - beforeVolume - expectedDelta) > std::max(minTol, std::abs(expectedDelta) * relativeTol)) {
            return failure;
        }
        auto result = makeResultShape(soleSolid(op.Shape()), target->bodyKey);
        result->remember(after);
        if (!verify(*result, op, after)) { return failure; }
        *out = result.release();
        return status();
    };
    return addMaterial ? run(BRepAlgoAPI_Fuse{}) : run(BRepAlgoAPI_Cut{});
}

template <typename Op, typename OnRetained>
bool collectUniqueRetainedFaces(const ShapeMap &sourceFaces, const ShapeMap &resultFaces, const TopoDS_Shape &skip,
                                Op &op, ShapeMap &retained, OnRetained &&onRetained) {
    for (int i = 1; i <= sourceFaces.Extent(); ++i) {
        const auto &source = sourceFaces(i);
        if (!skip.IsNull() && source.IsSame(skip)) { continue; }
        const auto &images = op.Modified(source);
        const auto &image = images.IsEmpty() ? source : images.First();
        if (images.Size() > 1 || !resultFaces.Contains(image) || retained.Contains(image)) { return false; }
        retained.Add(image);
        onRetained(i, image);
    }
    return true;
}
}

namespace {
struct PlanarCorner {
    TopoDS_Face floor, wall;
    gp_Dir up, across;
    gp_Pnt a;
    gp_Vec axis;
    double length;
};

std::optional<PlanarCorner> planarCorner(const MCGShape &target, const char *baseKey, const char *wallKey, bool square = true) {
    const auto faces = mapShapes(target.solid, TopAbs_FACE);
    const auto *base = resolve(&target, TopAbs_FACE, baseKey), *wall = resolve(&target, TopAbs_FACE, wallKey);
    if (!base || !wall || !faces.Contains(*base) || !faces.Contains(*wall)) { return std::nullopt; }
    const auto first = TopoDS::Face(faces(faces.FindIndex(*base)));
    const auto second = TopoDS::Face(faces(faces.FindIndex(*wall)));
    gp_Pln floor, side;
    if (!supportPlane(first, floor) || !supportPlane(second, side)) { return std::nullopt; }
    const gp_Dir up = floor.Axis().Direction(), across = side.Axis().Direction();
    if (square ? !up.IsNormal(across, 1e-10) : std::abs(up.Dot(across)) > 0.999) { return std::nullopt; }
    const auto wallEdges = mapShapes(second, TopAbs_EDGE);
    TopoDS_Edge common;
    for (const auto &edge : mapShapes(first, TopAbs_EDGE)) {
        if (!wallEdges.Contains(edge)) { continue; }
        if (!common.IsNull()) { return std::nullopt; }
        common = TopoDS::Edge(edge);
    }
    if (common.IsNull()) { return std::nullopt; }
    const BRepAdaptor_Curve line(common);
    if (line.GetType() != GeomAbs_Line) { return std::nullopt; }
    const gp_Vec axis(up.Crossed(across));
    auto a = line.Value(line.FirstParameter()), b = line.Value(line.LastParameter());
    if (gp_Vec(a, b).Dot(axis) < 0) { std::swap(a, b); }
    return PlanarCorner{first, second, up, across, a, axis, a.Distance(b)};
}
}

MCGStatus mcg_curvature_blend(const MCGShape *target, const char *first, const char *second,
                              double setback, double secondSetback, double endScale, const char *seed, MCGShape **out) {
    if (!out || !target || !first || !second || !seed || !dimension(setback) || !dimension(secondSetback)
        || !dimension(setback * endScale) || !dimension(secondSetback * endScale)) {
        return status(MCG_INVALID_INPUT, "Choose two faces and a positive blend setback.", MCG_INPUT_AMOUNT);
    }
    *out = nullptr;
    return guarded([&] {
        const auto corner = planarCorner(*target, first, second, false);
        if (!corner) { return status(MCG_UNSUPPORTED_TOPOLOGY, "Choose two non-parallel planes meeting along one straight edge.", MCG_INPUT_SUPPORT); }
        const auto &c = *corner;
        const auto failure = status(MCG_UNSUPPORTED_TOPOLOGY, "Leave room for the entire blend on both faces, with square end cuts.", MCG_INPUT_AMOUNT);
        const auto mid = c.a.Translated(c.axis * (c.length / 2));
        const auto xDir = c.axis.Crossed(gp_Vec(c.up)), yDir = gp_Vec(c.across).Crossed(c.axis);
        const double midScale = (1 + endScale) / 2;
        const double sign = pointOnPlanarFace(c.floor, mid.Translated(xDir * (setback * midScale / 2))) ? 1 : -1;
        const gp_Vec x = xDir * (sign * setback), y = yDir * (sign * secondSetback);
        if (!pointOnPlanarFace(c.floor, mid.Translated(x * midScale))
            || !pointOnPlanarFace(c.wall, mid.Translated(y * midScale))) { return failure; }
        // The first and last three poles are collinear in each support.
        // Ruled interpolation keeps the curvature zero along both joins.
        const auto section = [&](const gp_Pnt &origin, double scale) {
            NCollection_Array1<gp_Pnt> poles(1,6);
            constexpr double weight[] = {1, 0.7, 0.5};
            for (int i = 0; i < 3; ++i) {
                poles.SetValue(i + 1, origin.Translated(x * (weight[i] * scale)));
                poles.SetValue(6 - i, origin.Translated(y * (weight[i] * scale)));
            }
            const occ::handle<Geom_BezierCurve> arc = new Geom_BezierCurve(poles);
            BRepBuilderAPI_MakeWire boundary;
            boundary.Add(BRepBuilderAPI_MakeEdge(origin, poles(1)).Edge());
            boundary.Add(BRepBuilderAPI_MakeEdge(arc).Edge());
            boundary.Add(BRepBuilderAPI_MakeEdge(poles(6), origin).Edge());
            return boundary.Wire();
        };
        const auto start = section(c.a, 1);
        TopoDS_Shape tool;
        if (endScale == 1) {
            BRepBuilderAPI_MakeFace profile(gp_Pln(c.a, gp_Dir(c.axis)), start, true);
            if (!profile.IsDone()) { return failure; }
            tool = BRepPrimAPI_MakePrism(profile.Face(), c.axis * c.length).Shape();
        } else {
            BRepOffsetAPI_ThruSections loft(true, true, tolerance);
            loft.CheckCompatibility(false);
            loft.AddWire(start);
            loft.AddWire(section(c.a.Translated(c.axis * c.length), endScale));
            loft.Build();
            if (!loft.IsDone()) { return failure; }
            tool = loft.Shape();
        }
        MCGProperties before{};
        if (const auto check = oneValidSolid(*target, before); check.code != MCG_OK) { return check; }
        // Integral of the normalized quintic profile times the integral
        // of the squared linear scale law, accounting for dihedral angle.
        const double delta = sign * (151.0/720) * x.Crossed(y).Magnitude() * c.length
                             * (1 + endScale + endScale * endScale) / 3;
        return applyDirectEditBoolean(sign > 0, target, tool, before.volume, delta, 1e-6, 1e-7, true, false, failure,
            [&](MCGShape &result, auto &op, const MCGProperties &after) {
                if ((after.volume - before.volume)*sign <= 0) { return false; }
                const auto faces = mapShapes(target->solid, TopAbs_FACE), output = mapShapes(result.solid, TopAbs_FACE);
                if (output.Extent() != faces.Extent() + 1) { return false; }
                ShapeMap retained;
                mapHistory(result, op, {target});
                if (!collectUniqueRetainedFaces(faces, output, {}, op, retained, [&](int i, const TopoDS_Shape &image) {
                    if (const char *name = mcg_subshape_key(target, MCG_FACE, static_cast<uint32_t>(i))) {
                        publishSemanticFaceKey(result, image, name);
                    }
                })) { return false; }
                for (const auto &face : output) {
                    if (retained.Contains(face)) { continue; }
                    tagSplitCap(result, output, face, subshapeKey("history", "curvature-blend", {seed, first, second}));
                    return true;
                }
                return false;
            }, out);
    });
}

MCGStatus mcg_corner_ribs(const MCGShape *target, const char *baseKey, const char *wallKey, double reach,
                          double rise, double thickness, uint32_t count, const char *seed, MCGShape **out) {
    if (!out || !target || !baseKey || !wallKey || !seed) { return status(MCG_INVALID_INPUT, "Choose two rib supports."); }
    *out = nullptr;
    if (!dimension(reach) || !dimension(rise) || !dimension(thickness) || !count || count > 64) {
        return status(MCG_INVALID_INPUT, "Use 1–64 ribs with positive thickness, reach and rise.", MCG_INPUT_AMOUNT);
    }
    return guarded([&] {
        const auto faces = mapShapes(target->solid, TopAbs_FACE);
        const auto corner = planarCorner(*target, baseKey, wallKey);
        if (!corner) { return status(MCG_UNSUPPORTED_TOPOLOGY, "Pick two perpendicular planes along one straight inside corner, base first.", MCG_INPUT_SUPPORT); }
        const auto &c = *corner;
        const double pitch = c.length / count;
        if (pitch - thickness < 0.001) {
            return status(MCG_INVALID_INPUT, "Reduce rib thickness or count to leave space between the ribs.", MCG_INPUT_AMOUNT);
        }
        const auto failure = status(MCG_INVALID_SHAPE, "Ribs need full contact on both faces. Check the inside corner, openings and rib size.", MCG_INPUT_SUPPORT);
        ShapeMap tools;
        for (uint32_t i = 0; i < count; ++i) {
            const auto p = c.a.Translated(c.axis * ((i + 0.5) * pitch - thickness / 2));
            BRepBuilderAPI_MakePolygon triangle(p, p.Translated(gp_Vec(c.across) * reach), p.Translated(gp_Vec(c.up) * rise), true);
            if (!triangle.IsDone()) { return failure; }
            BRepBuilderAPI_MakeFace profile(triangle.Wire(), true);
            if (!profile.IsDone()) { return failure; }
            BRepPrimAPI_MakePrism tool(profile.Face(), c.axis * thickness);
            if (!tool.IsDone()) { return failure; }
            tools.Add(tool.Shape());
        }
        MCGProperties before{};
        if (const auto check = oneValidSolid(*target, before); check.code != MCG_OK) { return check; }
        const double delta = 0.5 * reach * rise * thickness * count;
        return applyDirectEditBoolean(true, target, makeCompound(tools), before.volume, delta, 1e-7, 1e-7, false, true, failure,
            [&](MCGShape &result, auto &op, const MCGProperties &after) {
                const auto output = mapShapes(result.solid, TopAbs_FACE);
                if (after.volume <= before.volume || output.Extent() != faces.Extent() + 3 * int(count)) { return false; }
                ShapeMap retained;
                mapHistory(result, op, {target});
                const auto area = [](const TopoDS_Shape &face) {
                    GProp_GProps props;
                    BRepGProp::SurfaceProperties(face, props, 1e-12);
                    return props.Mass();
                };
                bool seated = true;
                if (!collectUniqueRetainedFaces(faces, output, {}, op, retained, [&](int i, const TopoDS_Shape &image) {
                    if (faces(i).IsSame(c.floor) || faces(i).IsSame(c.wall)) {
                        const double contact = (faces(i).IsSame(c.floor) ? reach : rise) * thickness * count;
                        if (std::abs(area(faces(i)) - area(image) - contact) > std::max(1e-7, contact*1e-7)) { seated = false; }
                    }
                    if (const char *name = mcg_subshape_key(target, MCG_FACE, static_cast<uint32_t>(i))) {
                        publishSemanticFaceKey(result, image, name);
                    }
                }) || !seated) { return false; }
                // Identify each new side by position along the oriented corner,
                // independent of the order returned by the Boolean operation.
                std::set<std::pair<int,int>> seen;
                for (const auto &face : output) {
                    if (retained.Contains(face)) { continue; }
                    GProp_GProps props;
                    BRepGProp::SurfaceProperties(face, props, 1e-12);
                    const double d = gp_Vec(c.a, props.CentreOfMass()).Dot(c.axis);
                    const int index = int(std::floor(d / pitch));
                    const int slot = int(std::round((d - (index + 0.5) * pitch) * 2 / thickness));
                    if (index < 0 || index >= int(count) || std::abs(slot) > 1 || !seen.emplace(index, slot).second) { return false; }
                    tagSplitCap(result, output, face, subshapeKey("history", "rib", {seed, std::to_string(index), std::to_string(slot)}));
                }
                return true;
            }, out);
    });
}

// A single semicircular cutter replaces the end. Two edge fillets would
// terminate at a zero-width sliver and commonly fail at exactly half-width.
MCGStatus mcg_full_round(const MCGShape *target, const char *cap, const char *side, const char *seed, MCGShape **out) {
    if (!out || !target || !cap || !side || !seed) { return status(MCG_INVALID_INPUT, "Choose an end and a tangent wall."); }
    *out = nullptr;
    return guarded([&] {
        const ShellTopology topology(target->solid);
        const auto *selected = resolve(target, TopAbs_FACE, cap);
        const auto *wall = resolve(target, TopAbs_FACE, side);
        if (!selected || !wall || !topology.faces.Contains(*selected) || !topology.faces.Contains(*wall)) {
            return status(MCG_REFERENCE_ERROR, "Restore the end and tangent wall of the full round.", MCG_INPUT_SUPPORT);
        }
        const auto unsupported = status(MCG_UNSUPPORTED_TOPOLOGY,
            "Full Round needs a rectangular end and an adjacent perpendicular planar side. Use an uninterrupted end with straight walls.",
            MCG_INPUT_SUPPORT);
        const auto face = TopoDS::Face(topology.faces(topology.faces.FindIndex(*selected)));
        gp_Pln endPlane, sidePlane;
        if (!supportPlane(face, endPlane) || !supportPlane(TopoDS::Face(*wall), sidePlane)
            || shapeCount(face, TopAbs_WIRE) != 1) { return unsupported; }
        const auto edges = mapShapes(face, TopAbs_EDGE);
        const gp_Dir normal = endPlane.Axis().Direction(), across = sidePlane.Axis().Direction();
        if (edges.Extent() != 4 || !across.IsNormal(normal, 1e-9)) { return unsupported; }
        const gp_Dir axis = across.Crossed(normal);
        GProp_GProps area;
        BRepGProp::SurfaceProperties(face, area, 1e-12);
        const auto middle = area.CentreOfMass();
        const double radius = sidePlane.Distance(middle);
        if (radius < 0.001) { return unsupported; }
        const double length = area.Mass() / (2 * radius);
        bool adjacent = false;
        int seen = 0;
        for (const auto &edge : edges) {
            if (BRepAdaptor_Curve(TopoDS::Edge(edge)).GetType() != GeomAbs_Line) { return unsupported; }
            const auto other = topology.otherFace(edge, face);
            gp_Pln plane;
            if (other.IsNull() || !supportPlane(other, plane)) { return unsupported; }
            adjacent |= other.IsSame(*wall);
            const auto dir = plane.Axis().Direction();
            const bool tangent = dir.IsParallel(across, 1e-9);
            if (!tangent && !dir.IsParallel(axis, 1e-9)) { return unsupported; }
            const double extent = gp_Vec(middle, plane.Location()).Dot(gp_Vec(dir));
            if (std::abs(extent - (tangent ? radius : length/2)) > 1e-6) { return unsupported; }
            seen |= tangent ? (dir.Dot(across)>0 ? 1 : 2) : (dir.Dot(axis)>0 ? 4 : 8);
        }
        if (!adjacent || seen != 15 || length < 0.001) { return unsupported; }
        const auto failure = status(MCG_UNSUPPORTED_TOPOLOGY,
            "The full round would consume a side or intersect another feature. Keep the first half-width clear.",
            MCG_INPUT_SUPPORT);
        const double margin = 0.001;
        const auto base = middle.Translated(-gp_Vec(normal)*radius - gp_Vec(axis)*(length/2 + margin));
        const auto x = gp_Vec(across), y = gp_Vec(normal);
        const double d = radius + margin;
        BRepBuilderAPI_MakeWire outline;
        outline.Add(BRepBuilderAPI_MakeEdge(gp_Circ(gp_Ax2(base,axis,across),radius), 0, kPi).Edge());
        const std::array<gp_Pnt,6> corners = {
            base.Translated(-x*radius), base.Translated(-x*d), base.Translated((-x+y)*d),
            base.Translated((x+y)*d), base.Translated(x*d), base.Translated(x*radius)};
        for (size_t i = 1; i < corners.size(); ++i) {
            outline.Add(BRepBuilderAPI_MakeEdge(corners[i-1], corners[i]).Edge());
        }
        if (!outline.IsDone()) { return failure; }
        BRepBuilderAPI_MakeFace profile(gp_Pln(base, axis), outline.Wire(), true);
        if (!profile.IsDone()) { return failure; }
        BRepPrimAPI_MakePrism tool(profile.Face(), gp_Vec(axis)*(length + 2*margin));
        if (!tool.IsDone()) { return failure; }
        MCGProperties before{};
        if (auto valid = oneValidSolid(*target, before); valid.code != MCG_OK) { return valid; }
        const double delta = (kPi/2 - 2)*radius*radius*length;
        return applyDirectEditBoolean(false, target, tool.Shape(), before.volume, delta, 1e-7, 1e-7, true, false, failure,
            [&](MCGShape &result, auto &op, const MCGProperties &after) {
                const auto faces = mapShapes(result.solid, TopAbs_FACE);
                if (after.volume >= before.volume || faces.Extent() != topology.faces.Extent()) { return false; }
                ShapeMap retained;
                mapHistory(result, op, {target});
                if (!collectUniqueRetainedFaces(topology.faces, faces, face, op, retained, [&](int i, const TopoDS_Shape &image) {
                    if (const char *name = mcg_subshape_key(target, MCG_FACE, static_cast<uint32_t>(i))) {
                        publishSemanticFaceKey(result, image, name);
                    }
                })) { return false; }
                for (const auto &candidate : faces) {
                    if (retained.Contains(candidate)) { continue; }
                    const BRepAdaptor_Surface surface(TopoDS::Face(candidate));
                    if (surface.GetType() != GeomAbs_Cylinder || std::abs(surface.Cylinder().Radius()-radius) > tolerance) { return false; }
                    GProp_GProps skin;
                    BRepGProp::SurfaceProperties(candidate, skin, 1e-12);
                    if (std::abs(skin.Mass()-kPi*radius*length) > std::max(1e-7, skin.Mass()*1e-7)) { return false; }
                    const auto name = subshapeKey("history", "full-round", {seed,cap,side});
                    tagSplitCap(result, faces, candidate, name);
                    result.filletFaceKeys.push_back(static_cast<uint32_t>(faces.FindIndex(candidate)));
                    return true;
                }
                return false;
            }, out);
    });
}

MCGStatus mcg_size_cylinder(const MCGShape *target, const char *key, double diameter, const char *seed, MCGShape **out) {
    if (!out || !target || !key || !seed) { return status(MCG_INVALID_INPUT, "Select a bore or boss."); }
    *out = nullptr;
    if (!std::isfinite(diameter) || diameter < 0.001 || diameter > kEnvelopeLimit) {
        return status(MCG_INVALID_INPUT, "Enter a positive diameter in the modeling range.", MCG_INPUT_AMOUNT);
    }
    return guarded([&] {
        ThreadWall wall;
        const auto *original = resolve(target, TopAbs_FACE, key);
        if (!original) { return status(MCG_REFERENCE_ERROR, "The cylinder is missing or ambiguous.", MCG_INPUT_SUPPORT); }
        const auto unsupported = status(MCG_UNSUPPORTED_TOPOLOGY,
            "Select one complete cylindrical wall with circular rims and flat shoulders. Split walls and blends cannot be resized.",
            MCG_INPUT_SUPPORT);
        const ShellTopology topology(target->solid);
        const int index = topology.faces.FindIndex(*original);
        if (!index || inspectThreadWall(TopoDS::Face(topology.faces(index)), wall).code != MCG_OK) { return unsupported; }
        const double oldRadius = wall.cylinder.Radius(), radius = diameter / 2;
        if (std::abs(radius - oldRadius) < tolerance) {
            return status(MCG_NO_MATERIAL_EFFECT, "Enter a diameter different from the current size.", MCG_INPUT_AMOUNT);
        }
        const gp_Dir axis(gp_Vec(wall.centers[0], wall.centers[1]));
        for (const auto &rim : wall.rims) {
            const auto cap = topology.otherFace(rim, *original);
            gp_Pln shoulder;
            if (cap.IsNull() || !supportPlane(cap, shoulder)
                || !axis.IsParallel(shoulder.Axis().Direction(), 1e-8)) { return unsupported; }
        }
        const auto failure = status(MCG_UNSUPPORTED_TOPOLOGY,
            "The diameter would cross another feature or remove a shoulder. Try a smaller change.", MCG_INPUT_AMOUNT);
        const gp_Ax2 frame(wall.centers[0], axis, wall.cylinder.XAxis().Direction());
        auto wire = [&](double r) { return BRepBuilderAPI_MakeWire(BRepBuilderAPI_MakeEdge(gp_Circ(frame, r)).Edge()).Wire(); };
        BRepBuilderAPI_MakeFace section(gp_Pln(gp_Ax3(frame)), wire(std::max(radius, oldRadius)), true);
        auto inner = wire(std::min(radius, oldRadius));
        inner.Reverse();
        section.Add(inner);
        if (!section.IsDone()) { return failure; }
        BRepPrimAPI_MakePrism prism(section.Face(), gp_Vec(axis) * wall.length);
        if (!prism.IsDone()) { return failure; }
        const double delta = (wall.internal ? -1 : 1) * kPi * wall.length * (radius - oldRadius) * (radius + oldRadius);
        MCGProperties before{};
        if (oneValidSolid(*target, before).code != MCG_OK) { return failure; }
        return applyDirectEditBoolean(delta > 0, target, prism.Shape(), before.volume, delta, 1e-7, 1e-7, true, true, failure,
            [&](MCGShape &result, auto &op, const MCGProperties &) {
                const auto faces = mapShapes(result.solid, TopAbs_FACE);
                if (faces.Extent() != topology.faces.Extent()) { return false; }
                ShapeMap retained;
                mapHistory(result, op, {target});
                if (!collectUniqueRetainedFaces(topology.faces, faces, *original, op, retained, [&](int i, const TopoDS_Shape &image) {
                    if (const char *name = mcg_subshape_key(target, MCG_FACE, static_cast<uint32_t>(i))) {
                        publishSemanticFaceKey(result, image, name);
                    }
                })) { return false; }
                for (const auto &candidate : faces) {
                    if (retained.Contains(candidate)) { continue; }
                    ThreadWall changed;
                    if (inspectThreadWall(TopoDS::Face(candidate), changed).code != MCG_OK || wall.internal != changed.internal
                        || std::abs(changed.cylinder.Radius() - radius) > tolerance) { return false; }
                    for (const auto &center : wall.centers) {
                        if (std::min(center.Distance(changed.centers[0]), center.Distance(changed.centers[1])) > tolerance) { return false; }
                    }
                    tagSplitCap(result, faces, candidate, subshapeKey("history", "cylinder-wall", {seed, key}));
                    result.referenceAliases.push_back({candidate, key, static_cast<uint32_t>(faces.FindIndex(candidate))});
                    return true;
                }
                return false;
            }, out);
    });
}

namespace {
// A terminal flare may end on an inner loop of a planar mouth or at
// the drill apex. Never follow a partial cone, an external chamfer, a
// concentric boss, or a cone with additional openings.
struct BoreCone {
    TopoDS_Edge small, large;
    double radius, volume;
};

std::optional<BoreCone> inspectBoreCone(const TopoDS_Face &face) {
    const BRepAdaptor_Surface surface(face);
    if (surface.GetType() != GeomAbs_Cone || !isOriented(face)
        || std::abs(surface.LastUParameter() - surface.FirstUParameter() - kTwoPi) > 1e-6) { return std::nullopt; }
    const auto cone = surface.Cone();
    const auto axis = cone.Axis();
    gp_Pnt point;
    gp_Vec du, dv;
    surface.D1((surface.FirstUParameter() + surface.LastUParameter()) / 2,
               (surface.FirstVParameter() + surface.LastVParameter()) / 2, point, du, dv);
    auto normal = du.Crossed(dv);
    if (face.Orientation() == TopAbs_REVERSED) { normal.Reverse(); }
    if (normal.Dot(radialFrom(axis, point)) >= 0) { return std::nullopt; }
    struct Rim { TopoDS_Edge edge; gp_Pnt center; double radius; };
    std::vector<Rim> rims;
    for (const auto &shape : mapShapes(face, TopAbs_EDGE)) {
        const auto edge = TopoDS::Edge(shape);
        if (BRep_Tool::Degenerated(edge)) {
            rims.push_back({{}, cone.Apex(), 0});
            continue;
        }
        if (BRep_Tool::IsClosed(edge, face)) { continue; }
        const BRepAdaptor_Curve curve(edge);
        if (curve.GetType() != GeomAbs_Circle ||
            std::abs(curve.LastParameter() - curve.FirstParameter() - kTwoPi) > 1e-6) { return std::nullopt; }
        const auto circle = curve.Circle();
        if (!circle.Axis().Direction().IsParallel(axis.Direction(), 1e-8)
            || gp_Lin(axis).Distance(circle.Location()) > tolerance) { return std::nullopt; }
        rims.push_back({edge, circle.Location(), circle.Radius()});
    }
    if (rims.size() != 2) { return std::nullopt; }
    if (rims.front().radius > rims.back().radius) { std::swap(rims.front(), rims.back()); }
    const auto &a = rims.front(), &b = rims.back();
    const double length = a.center.Distance(b.center);
    if (length <= tolerance || b.radius <= a.radius + tolerance) { return std::nullopt; }
    return BoreCone{a.edge, b.edge, b.radius, circularFrustumVolume(a.radius, b.radius, length)};
}
}

// Walk complete internal cylinders and their end treatments. Leave the
// planar mouth in place and follow an annulus only to another coaxial bore.
MCGStatus mcg_connected_bore_faces(const MCGShape *target, const char *key,
                                   uint32_t *ordinals, size_t capacity, size_t *count) {
    if (!target || !key || !count || (!ordinals && capacity)) { return status(MCG_INVALID_INPUT, "Select a bore wall."); }
    *count = 0;
    return guarded([&] {
        const ShellTopology topology(target->solid);
        const auto *seed = resolve(target, TopAbs_FACE, key);
        if (!seed || !topology.faces.Contains(*seed)) {
            return status(MCG_REFERENCE_ERROR, "The selected bore is missing or ambiguous.", MCG_INPUT_SUPPORT);
        }
        const auto unsupported = status(MCG_UNSUPPORTED_TOPOLOGY,
            "Select one complete bore with flat steps, a countersink or a drill point. Select intersections and blends manually.",
            MCG_INPUT_SUPPORT);
        ShapeMap selected;
        selected.Add(*seed);
        std::vector<TopoDS_Face> pending{TopoDS::Face(topology.faces(topology.faces.FindIndex(*seed)))};
        int mouths = 0;
        while (!pending.empty()) {
            const auto face = pending.back();
            pending.pop_back();
            ThreadWall wall;
            if (inspectThreadWall(face, wall).code != MCG_OK || !wall.internal) { return unsupported; }
            for (const auto &rim : wall.rims) {
                const auto cap = topology.otherFace(rim, face);
                if (cap.IsNull()) { return unsupported; }
                if (selected.Contains(cap)) { continue; }
                gp_Pln plane;
                if (const auto cone = inspectBoreCone(cap)) {
                    if (!cone->small.IsNull()) {
                        if (!cone->small.IsSame(rim)) { return unsupported; }
                        const auto mouth = topology.otherFace(cone->large, cap);
                        if (mouth.IsNull() || !supportPlane(mouth, plane)
                            || !plane.Axis().Direction().IsParallel(wall.cylinder.Axis().Direction(), 1e-8)
                            || mapShapes(BRepTools::OuterWire(mouth), TopAbs_EDGE).Contains(cone->large)) { return unsupported; }
                        ++mouths;
                    } else if (!cone->large.IsSame(rim)) { return unsupported; }
                    selected.Add(cap);
                    continue;
                }
                if (!supportPlane(cap, plane)
                    || !plane.Axis().Direction().IsParallel(wall.cylinder.Axis().Direction(), 1e-8)) { return unsupported; }
                const bool outer = mapShapes(BRepTools::OuterWire(cap), TopAbs_EDGE).Contains(rim);
                const auto edges = mapShapes(cap, TopAbs_EDGE);
                if (outer && edges.Extent() == 1) {
                    selected.Add(cap);
                    continue;
                }
                if (edges.Extent() == 2 && shapeCount(cap, TopAbs_WIRE) == 2) {
                    const auto next = topology.otherFace(edges(1).IsSame(rim) ? edges(2) : edges(1), cap);
                    ThreadWall neighbor;
                    if (!next.IsNull() && inspectThreadWall(next, neighbor).code == MCG_OK && neighbor.internal
                        && neighbor.cylinder.Axis().Direction().IsParallel(wall.cylinder.Axis().Direction(), 1e-8)
                        && gp_Lin(wall.cylinder.Axis()).Distance(neighbor.centers[0]) <= tolerance) {
                        selected.Add(cap);
                        if (!selected.Contains(next)) { selected.Add(next); pending.push_back(next); }
                        continue;
                    }
                }
                if (outer) { return unsupported; }
                ++mouths;
            }
            if (selected.Extent() > 32) { return status(MCG_INVALID_INPUT, "The bore exceeds 32 faces.", MCG_INPUT_SUPPORT); }
        }
        if (mouths < 1 || mouths > 2) { return unsupported; }
        std::vector<uint32_t> result;
        for (const auto &face : selected) { result.push_back(static_cast<uint32_t>(topology.faces.FindIndex(face))); }
        return writeBuffer(result, ordinals, capacity, count, "The bore face buffer is too small.");
    });
}

MCGStatus mcg_remove_faces(const MCGShape *target, const char *const *keys, size_t count, MCGShape **out) {
    if (!out || !target || !keys || !count || count > 32) {
        return status(MCG_INVALID_INPUT, "Select 1–32 faces to remove.", MCG_INPUT_SUPPORT);
    }
    *out = nullptr;
    return guarded([&] {
        const auto faces = mapShapes(target->solid, TopAbs_FACE);
        if (count >= static_cast<size_t>(faces.Extent())) {
            return status(MCG_INVALID_INPUT, "Leave surrounding faces to extend into the gap.", MCG_INPUT_SUPPORT);
        }
        ShapeMap chosen;
        BRepAlgoAPI_Defeaturing edit;
        edit.SetShape(target->solid);
        edit.SetRunParallel(false);
        edit.SetToFillHistory(true);
        for (size_t i = 0; i < count; ++i) {
            const auto *selection = keys[i] ? resolve(target, TopAbs_FACE, keys[i]) : nullptr;
            if (!selection || !faces.Contains(*selection) || chosen.Contains(*selection)) {
                return status(MCG_REFERENCE_ERROR, "Choose distinct persistent faces on the same solid.", MCG_INPUT_SUPPORT);
            }
            chosen.Add(*selection);
            edit.AddFaceToRemove(*selection);
        }
        const auto failure = status(MCG_UNSUPPORTED_TOPOLOGY,
            "The neighboring faces cannot close the gap. Include all walls and the floor of a pocket or the full blend.", MCG_INPUT_SUPPORT);
        edit.Build();
        // Defeaturing may succeed for only a subset and still report IsDone.
        if (!edit.IsDone() || edit.HasErrors() || edit.HasWarnings()) { return failure; }
        MCGProperties after{};
        if (oneValidSolid(edit.Shape(), after).code != MCG_OK) { return failure; }
        auto result = makeResultShape(soleSolid(edit.Shape()), target->bodyKey);
        result->remember(after);
        const auto retained = mapShapes(result->solid, TopAbs_FACE);
        for (const auto &selection : chosen) {
            if (retained.Contains(selection) || !edit.IsDeleted(selection)) { return failure; }
        }
        mapHistory(*result, edit, {target});
        *out = result.release();
        return status();
    });
}

// Recover the exact negative of a connected bore by subtracting the original
// solid from the healed one. Keep the original cylindrical seams and shoulder
// depths, including blind floors, without inferring drill lengths from bounds.
MCGStatus mcg_bore_layout(const MCGShape *target, const char *const *keys, size_t count,
                          MCGPoint offset, uint32_t copies, MCGPoint pitch, MCGPoint pivot, double sweep,
                          const char *seed, MCGShape **out) {
    if (!target || !out || !keys || !count || count > 32 || !seed || !copies || copies > 32
        || !inEnvelope(offset) || !inEnvelope(pitch) || !inEnvelope(pivot) || !std::isfinite(sweep)
        || std::abs(sweep) > kTwoPi || (copies == 1 && (sweep || toVec(pitch).Magnitude() > tolerance))
        || (sweep && toVec(pitch).Magnitude() > tolerance)) {
        return status(MCG_INVALID_INPUT, "Choose one bore and a valid layout of up to 32 positions.", MCG_INPUT_AMOUNT);
    }
    *out = nullptr;
    return guarded([&] {
        std::array<uint32_t, 32> ordinals{};
        size_t size = 0;
        if (auto check = mcg_connected_bore_faces(target, keys[0], ordinals.data(), ordinals.size(), &size);
            check.code != MCG_OK) { return check; }
        const auto source = mapShapes(target->solid, TopAbs_FACE);
        ShapeMap chosen;
        double radius = 0, volume = 0;
        const auto stale = status(MCG_REFERENCE_ERROR, "The connected bore changed. Reselect one of its cylindrical walls.", MCG_INPUT_SUPPORT);
        if (count != size) { return stale; }
        for (size_t i = 0; i < count; ++i) {
            const auto *face = keys[i] ? resolve(target, TopAbs_FACE, keys[i]) : nullptr;
            if (!face || !source.Contains(*face) || chosen.Contains(*face)) { return stale; }
            const auto original = TopoDS::Face(source(source.FindIndex(*face)));
            chosen.Add(original);
            ThreadWall step;
            if (const auto cone = inspectBoreCone(original)) {
                radius = std::max(radius, cone->radius);
                volume += cone->volume;
            } else if (inspectThreadWall(original, step).code == MCG_OK) {
                const auto r = step.cylinder.Radius();
                volume += kPi * r * r * step.length;
                radius = std::max(radius, r);
            }
        }
        for (size_t i = 0; i < size; ++i) { if (!chosen.Contains(source(static_cast<int>(ordinals[i])))) { return stale; } }
        ThreadWall wall;
        if (inspectThreadWall(TopoDS::Face(chosen(1)), wall).code != MCG_OK) { return stale; }
        // STEP may reverse the underlying cylinder parameterization. Choose a
        // consistent positive direction even when the user picks a different step.
        gp_Dir axis = wall.cylinder.Axis().Direction();
        int dominant = 1;
        for (int i : {2, 3}) { if (std::abs(axis.Coord(i)) > std::abs(axis.Coord(dominant)) + 1e-10) { dominant = i; } }
        if (axis.Coord(dominant) < 0) { axis.Reverse(); }
        if (std::abs(toVec(offset).Dot(axis)) > 1e-8 || std::abs(toVec(pitch).Dot(axis)) > 1e-8) {
            return status(MCG_INVALID_INPUT, "Keep offset and pitch perpendicular to the bore axis.", MCG_INPUT_AMOUNT);
        }
        if (copies == 1 && toVec(offset).Magnitude() < 0.001) {
            return status(MCG_NO_MATERIAL_EFFECT, "Move the bore at least 0.001 mm.", MCG_INPUT_AMOUNT);
        }
        const auto failure = status(MCG_UNSUPPORTED_TOPOLOGY,
            "Keep each bore clear of edges and other features, on the original flat support.", MCG_INPUT_AMOUNT);
        std::vector<gp_Vec> shifts;
        const auto center = wall.centers[0];
        const auto start = center.Translated(toVec(offset));
        const bool full = std::abs(std::abs(sweep) - kTwoPi) <= 1e-10;
        for (uint32_t i = 0; i < copies; ++i) {
            const auto point = sweep
                ? start.Rotated(gp_Ax1(toPnt(pivot), axis), i * sweep / (full ? copies : copies - 1))
                : start.Translated(toVec(pitch) * i);
            const gp_Vec shift(center, point);
            for (const auto &prior : shifts) {
                if ((shift - prior).Magnitude() <= radius * 2 + tolerance) {
                    return status(MCG_INVALID_INPUT, "The bore positions overlap. Increase pitch or reduce the number of positions.", MCG_INPUT_AMOUNT);
                }
            }
            if (!inEnvelope(toPoint(point))) { return failure; }
            shifts.push_back(shift);
        }

        MCGShape *filled = nullptr;
        if (auto check = mcg_remove_faces(target, keys, count, &filled); check.code != MCG_OK) { return check; }
        std::unique_ptr<MCGShape> healed(filled);
        const auto recover = evalBoolean<BRepAlgoAPI_Cut>(healed->solid, target->solid);
        if (!recover) { return failure; }
        MCGProperties cavity{}, before{}, after{};
        const auto matches = [&](double delta, uint32_t instances) {
            return std::abs(delta - instances * volume) <= std::max(1e-7, 1e-7 * volume);
        };
        if (oneValidSolid(*recover, cavity).code != MCG_OK || !matches(cavity.volume, 1)
            || oneValidSolid(*target, before).code != MCG_OK) { return failure; }
        const auto tool = soleSolid(*recover);
        NCollection_List<TopoDS_Shape> stock, tools;
        stock.Append(healed->solid);
        for (const auto &shift : shifts) {
            gp_Trsf transform;
            transform.SetTranslation(shift);
            tools.Append(tool.Moved(TopLoc_Location(transform)));
        }
        BRepAlgoAPI_Cut cut;
        if (!runBoolean(cut, stock, tools, true) || cut.HasWarnings()
            || oneValidSolid(cut.Shape(), after).code != MCG_OK
            || !matches(before.volume - after.volume, copies - 1)) { return failure; }
        auto result = makeResultShape(soleSolid(cut.Shape()), target->bodyKey);
        result->remember(after);
        const auto faces = mapShapes(result->solid, TopAbs_FACE);
        if (faces.Extent() != source.Extent() + static_cast<int>((copies - 1) * count)) { return failure; }
        mapHistory(*result, cut, {healed.get()});
        ShapeMap retained;
        if (!collectUniqueRetainedFaces(mapShapes(healed->solid, TopAbs_FACE), faces, {}, cut, retained,
                                        [](int, const TopoDS_Shape &) {})) { return failure; }

        // Match each translated wall, shoulder and floor by area and centroid.
        // Independent keys per position let a later edit follow just that copy.
        struct Patch { TopoDS_Shape face; gp_Pnt center; double area; };
        auto patch = [](const TopoDS_Shape &face) {
            GProp_GProps data;
            BRepGProp::SurfaceProperties(face, data, 1e-12);
            return Patch{face, data.CentreOfMass(), data.Mass()};
        };
        std::vector<Patch> candidates;
        for (const auto &face : faces) { if (!retained.Contains(face)) { candidates.push_back(patch(face)); } }
        for (size_t f = 0; f < size; ++f) {
            const auto original = patch(chosen(static_cast<int>(f) + 1));
            for (uint32_t i = 0; i < copies; ++i) {
                const auto expected = original.center.Translated(shifts[i]);
                const auto found = std::find_if(candidates.begin(), candidates.end(), [&](const auto &p) {
                    return p.center.Distance(expected) <= tolerance && std::abs(p.area - original.area) <= 1e-7 * original.area;
                });
                if (found == candidates.end()) { return failure; }
                const auto name = subshapeKey("history", "bore-layout", {seed, keys[f], std::to_string(i)});
                tagSplitCap(*result, faces, found->face, name);
                if (!i) { result->referenceAliases.push_back({found->face, keys[f], static_cast<uint32_t>(faces.FindIndex(found->face))}); }
                candidates.erase(found);
            }
        }
        *out = result.release();
        return status();
    });
}

namespace {
// Sweep only the selected footprint, including its inner wires. The cutter
// or addition must fit in full, so an interrupted move cannot silently cut a
// second pocket or absorb another feature partway along its travel.
MCGStatus pushPlanarFace(const MCGShape *target, const TopoDS_Face &face, const gp_Pln &start,
                         const gp_Pln &stop, const char *seed, MCGShape **out, const char *replacementKey = nullptr) {
    const gp_Dir normal = start.Axis().Direction();
    const double slope = normal.Dot(stop.Axis().Direction());
    if (std::abs(slope) < 1e-5) {
        return status(MCG_INVALID_INPUT, "The replacement plane is perpendicular to the selected face.", MCG_INPUT_SUPPORT);
    }
    gp_Trsf local;
    local.SetTransformation(stop.Position());
    const auto bounds = inPlaneCoordinates(face, TopLoc_Location(local));
    const auto failure = status(MCG_UNSUPPORTED_TOPOLOGY,
        "The face cannot reach that plane without crossing another feature. Try a smaller move.", MCG_INPUT_SUPPORT);
    if (bounds.IsVoid() || bounds.IsOpen()) { return failure; }
    const double a = -bounds.CornerMin().Z() / slope, b = -bounds.CornerMax().Z() / slope;
    if (a * b <= 0 || std::min(std::abs(a), std::abs(b)) < tolerance) {
        const auto angle = normal.Angle(stop.Axis().Direction());
        const auto acute = std::min(angle, kPi - angle);
        if (replacementKey && acute >= 1e-6 && acute <= kPi / 3 + 1e-12) {
            return draftBody(*target, nullptr, &replacementKey, 1, acute, seed, out, TiltHinge{0, 0, stop});
        }
        return status(MCG_INVALID_INPUT, "Use distinct planes. A replacement that crosses the face can tilt it up to 60°.", MCG_INPUT_SUPPORT);
    }
    const bool tilted = !normal.IsParallel(stop.Axis().Direction(), 1e-9);
    const double travel = tilted ? std::copysign(std::max(std::abs(a), std::abs(b)) + 1, a) : (a + b) / 2;
    if (std::abs(travel) > kEnvelopeLimit) { return failure; }
    BRepPrimAPI_MakePrism prism(face, gp_Vec(normal) * travel, true);
    if (!prism.IsDone()) { return failure; }
    auto tool = prism.Shape(), end = prism.LastShape();
    if (tilted) {
        BRepAlgoAPI_Splitter split;
        try { std::tie(tool, end) = trimSweep(split, tool, prism.FirstShape(), stop); }
        catch (const ProfileError &error) { return error.diagnostic(); }
    }
    MCGProperties before{}, toolProps{};
    if (oneValidSolid(*target, before).code != MCG_OK || oneValidSolid(tool, toolProps).code != MCG_OK) { return failure; }
    return applyDirectEditBoolean(travel > 0, target, tool, before.volume, std::copysign(toolProps.volume, travel),
        1e-7, 1e-7, true, true, failure,
        [&](MCGShape &result, auto &op, const MCGProperties &) {
            const auto faces = mapShapes(result.solid, TopAbs_FACE);
            const auto &images = op.Modified(end);
            const auto &cap = images.IsEmpty() ? end : images.First();
            if (images.Size() > 1 || !faces.Contains(cap)) { return false; }
            mapHistory(result, op, {target});
            tagSplitCap(result, faces, cap, subshapeKey("history", "local-plane", seed));
            return true;
        }, out);
}
}

MCGStatus mcg_replace_face(const MCGShape *target, const char *key, const MCGShape *reference, const char *planeKey,
                           double offset, const char *seed, MCGShape **out) {
    if (!out || !target || !key || !reference || !planeKey || !seed || !std::isfinite(offset) || std::abs(offset) > kEnvelopeLimit) {
        return status(MCG_INVALID_INPUT, "Select a target face, a replacement face and a valid offset.");
    }
    *out = nullptr;
    return guarded([&] {
        // A cylindrical guide transfers radius, not position or axial extent.
        // Positive distance follows the guide's material normal, so selecting
        // an inside wall reverses the sign of the radial allowance.
        const auto *selected = resolve(target, TopAbs_FACE, key);
        if (selected && BRepAdaptor_Surface(TopoDS::Face(*selected)).GetType() == GeomAbs_Cylinder) {
            const auto *guide = resolve(reference, TopAbs_FACE, planeKey);
            if (!guide || guide->IsSame(*selected)) {
                return status(MCG_REFERENCE_ERROR, "Choose another cylindrical guide.", MCG_INPUT_SUPPORT);
            }
            const auto faces = mapShapes(reference->solid, TopAbs_FACE);
            ThreadWall from, to;
            if (!faces.Contains(*guide) || inspectThreadWall(TopoDS::Face(*selected), from).code != MCG_OK ||
                inspectThreadWall(TopoDS::Face(faces(faces.FindIndex(*guide))), to).code != MCG_OK) {
                return status(MCG_UNSUPPORTED_TOPOLOGY, "Choose two complete cylindrical walls with circular rims.", MCG_INPUT_SUPPORT);
            }
            const gp_Lin axis(from.cylinder.Axis());
            if (!axis.Direction().IsParallel(to.cylinder.Axis().Direction(), Precision::Angular()) ||
                axis.Distance(to.centers[0]) > tolerance || axis.Distance(to.centers[1]) > tolerance) {
                return status(MCG_INVALID_INPUT, "The replacement cylinders must share an axis in authored coordinates.", MCG_INPUT_SUPPORT);
            }
            const double radial = to.cylinder.Radius() + (to.internal ? -offset : offset);
            return mcg_size_cylinder(target, key, 2 * radial, seed, out);
        }
        TopoDS_Face face, guide;
        gp_Pln start, stop;
        if (auto check = resolvePlanarFace(target, key, face, start, true); check.code != MCG_OK) { return check; }
        if (auto check = resolvePlanarFace(reference, planeKey, guide, stop, true); check.code != MCG_OK) { return check; }
        if (face.IsSame(guide)) { return status(MCG_INVALID_INPUT, "Select a different replacement face.", MCG_INPUT_SUPPORT); }
        stop.Translate(gp_Vec(stop.Axis().Direction()) * offset);
        return pushPlanarFace(target, face, start, stop, seed, out, key);
    });
}

MCGStatus mcg_local_face(const MCGShape *target, const char *key, double distance, int heal,
                         const char *seed, MCGShape **out) {
    if (!out || !target || !key || !seed) { return status(MCG_INVALID_INPUT, "Select a face on a solid."); }
    *out = nullptr;
    return guarded([&] {
        const ShellTopology topology(target->solid);
        const auto *selected = resolve(target, TopAbs_FACE, key);
        const int ordinal = selected ? topology.faces.FindIndex(*selected) : 0;
        if (!ordinal) { return status(MCG_REFERENCE_ERROR, "The selected face is missing or ambiguous.", MCG_INPUT_SUPPORT); }
        const auto face = TopoDS::Face(topology.faces(ordinal));
        MCGProperties before{};
        if (auto valid = oneValidSolid(*target, before); valid.code != MCG_OK) { return valid; }
        TopoDS_Shape tool;
        double expected;
        gp_Pln plane;
        if (heal) {
            const auto unsupported = status(MCG_UNSUPPORTED_TOPOLOGY,
                "Select one straight through-hole with complete circular rims on two flat faces. Blind, stepped and split bores cannot be healed.",
                MCG_INPUT_SUPPORT);
            ThreadWall wall;
            if (inspectThreadWall(face, wall).code != MCG_OK || !wall.internal) { return unsupported; }
            const gp_Dir axis(gp_Vec(wall.centers[0], wall.centers[1]));
            // An annular counterbore shoulder also surrounds an empty center.
            // Require the two mouth planes to span the entire stock.
            gp_Trsf toBore;
            toBore.SetTransformation(gp_Ax3(wall.centers[0], axis));
            const auto extent = boundedBox(target->solid.Moved(TopLoc_Location(toBore)));
            if (!extent || extent->CornerMin().Z() < -tolerance
                || extent->CornerMax().Z() > wall.length + tolerance) { return unsupported; }
            for (size_t i = 0; i < 2; ++i) {
                const auto cap = topology.otherFace(wall.rims[i], face);
                gp_Pln mouth;
                if (cap.IsNull() || !supportPlane(cap, mouth)
                    || !mouth.Axis().Direction().IsEqual(i ? axis : axis.Reversed(), 1e-8)
                    || mapShapes(BRepTools::OuterWire(cap), TopAbs_EDGE).Contains(wall.rims[i])
                    || BRepClass_FaceClassifier(cap, wall.centers[i], tolerance).State() != TopAbs_OUT) { return unsupported; }
            }
            const double r = wall.cylinder.Radius();
            tool = BRepPrimAPI_MakeCylinder(gp_Ax2(wall.centers[0], axis), r, wall.length).Shape();
            expected = kPi * r * r * wall.length;
        } else {
            if (!std::isfinite(distance) || std::abs(distance) < 0.001 || std::abs(distance) > kEnvelopeLimit) {
                return status(MCG_INVALID_INPUT, "Enter a nonzero face offset in the modeling range.", MCG_INPUT_AMOUNT);
            }
            if (!supportPlane(face, plane)) { return status(MCG_UNSUPPORTED_TOPOLOGY, "Select a planar end.", MCG_INPUT_SUPPORT); }
            const auto normal = plane.Axis().Direction();
            const auto prism = axialPrism(target->solid, normal, 1e-9);
            const auto unsupported = status(MCG_UNSUPPORTED_TOPOLOGY,
                "Move Face needs a straight prism with two parallel ends and uninterrupted sides. Drafts, steps, cross holes and blends are unsupported.",
                MCG_INPUT_SUPPORT);
            if (!prism) {
                auto stop = plane;
                stop.Translate(gp_Vec(normal) * distance);
                return pushPlanarFace(target, face, plane, stop, seed, out);
            }
            const double depth = prism->depth + distance;
            if (depth < 0.001) { return status(MCG_INVALID_INPUT, "The move would consume the solid. Reduce the inward distance.", MCG_INPUT_AMOUNT); }

            // Re-sweep the opposite cap. Fusing an extension can leave a second
            // cylindrical face at every periodic STEP seam, breaking later picks.
            BRepPrimAPI_MakePrism sweep(prism->trailing, gp_Vec(normal) * depth, true);
            MCGProperties after{};
            if (!sweep.IsDone() || oneValidSolid(sweep.Shape(), after).code != MCG_OK) { return unsupported; }
            GProp_GProps area;
            BRepGProp::SurfaceProperties(face, area, 1e-12);
            const double section = area.Mass();
            if (!std::isfinite(section) || section <= 0
                || std::abs(section * prism->depth - before.volume) > std::max(1e-7, before.volume * 1e-8)
                || std::abs(section * depth - after.volume) > std::max(1e-7, after.volume * 1e-8)) { return unsupported; }

            auto result = makeResultShape(soleSolid(sweep.Shape()), target->bodyKey);
            result->remember(after);
            const auto final = maps(result->solid);
            const auto &faces = final[MCG_FACE];
            const auto count = topology.faces.Extent();
            if (faces.Extent() != count) { return unsupported; }
            ShapeMap sources, descendants;
            auto bind = [&](const TopoDS_Shape &from, const TopoDS_Shape &to) {
                const int i = topology.faces.FindIndex(from), j = faces.FindIndex(to);
                if (!i || !j || sources.Contains(from) || descendants.Contains(to)) { return false; }
                const char *source = mcg_subshape_key(target, MCG_FACE, static_cast<uint32_t>(i));
                if (!source) { return false; }
                sources.Add(from);
                descendants.Add(to);
                const std::string name = from.IsSame(face) ? subshapeKey("history", "move-face", {seed, source}) : std::string(source);
                result->tags.push_back({faces(j), name, static_cast<uint32_t>(j)});
                return true;
            };
            if (!bind(prism->trailing, sweep.FirstShape()) || !bind(face, sweep.LastShape())) { return unsupported; }
            for (TopExp_Explorer e(prism->trailing, TopAbs_EDGE); e.More(); e.Next()) {
                const auto side = topology.otherFace(e.Current(), prism->trailing);
                const auto &images = sweep.Generated(e.Current());
                if (side.IsNull() || images.Size() != 1 || !bind(side, images.First())) { return unsupported; }
            }
            if (sources.Extent() != count) { return unsupported; }
            finishAnalyticIncidences(*result, final, "move", count);
            *out = result.release();
            return status();
        }

        const auto failed = status(MCG_UNSUPPORTED_TOPOLOGY,
            "Healing would split or merge neighboring features. Select a simpler through-hole.", MCG_INPUT_SUPPORT);
        return applyDirectEditBoolean(true, target, tool, before.volume, expected, 1e-7, 1e-7, true, true, failed,
            [&](MCGShape &result, auto &operation, const MCGProperties &after) {
                const auto finished = mapShapes(result.solid, TopAbs_FACE);
                ShapeMap retained;
                if (after.volume <= before.volume || finished.Extent() != topology.faces.Extent() - 1
                    || !collectUniqueRetainedFaces(topology.faces, finished, face, operation, retained,
                                                   [](int, const TopoDS_Shape &) {})) { return false; }
                mapHistory(result, operation, {target});
                return true;
            }, out);
    });
}

MCGStatus mcg_wrap(const MCGShape *target, const char *key, const MCGPoint2 *points, size_t pointCount,
                   const uint32_t *lengths, size_t loopCount, double angle, double offset, double rotation,
                   double depth, MCGWrapLayout layout, const char *seed, MCGShape **out) {
    if (!out || !target || !key || !seed) { return status(MCG_INVALID_INPUT, "Select a face on a solid."); }
    *out = nullptr;
    return guarded([&] {
        const auto *source = resolve(target, TopAbs_FACE, key);
        const auto faces = mapShapes(target->solid, TopAbs_FACE);
        const auto index = source ? faces.FindIndex(*source) : 0;
        if (!index) {
            return status(MCG_REFERENCE_ERROR, "Reselect the cylindrical or conical wall for Wrap.", MCG_INPUT_SUPPORT);
        }
        ShapeMap tools;
        double delta = 0;
        if (auto check = wrapTools(TopoDS::Face(faces(index)), points, pointCount, lengths, loopCount,
                                   angle, offset, rotation, depth, layout, tools, delta); check.code != MCG_OK) { return check; }
        MCGProperties before{};
        if (auto check = oneValidSolid(*target, before); check.code != MCG_OK) { return check; }
        const auto failed = status(MCG_INVALID_SHAPE,
            "Wrap could not keep the full relief on the wall. Reduce depth or move the outline away from openings.");
        return applyDirectEditBoolean(depth > 0, target, makeCompound(tools), before.volume, delta, 1e-4, 1e-6, false, false, failed,
            [&](MCGShape &result, auto &op, const MCGProperties &after) {
                if ((after.volume - before.volume) * depth <= 0) { return false; }
                mapHistory(result, op, {target});
                return true;
            }, out);
    });
}

MCGStatus mcg_planar_face_centroid(const MCGShape *shape, const char *key, MCGPlane *out) {
    if (const auto r = initOut(out, "A plane output is required."); r.code != MCG_OK) { return r; }
    return guarded([&] {
        TopoDS_Face face; gp_Pln plane;
        if (const auto support = resolvePlanarFace(shape, key, face, plane, true); support.code != MCG_OK) { return support; }
        GProp_GProps props(plane.Location());
        BRepGProp::SurfaceProperties(face, props, 1e-12);
        const double area = props.Mass();
        if (!std::isfinite(area) || area <= 0) {
            return status(MCG_REFERENCE_ERROR, "The selected face has no usable centroid.", MCG_INPUT_SUPPORT);
        }
        const auto normal = plane.Axis().Direction();
        const gp_Vec perpendicular(normal);
        const auto center = props.CentreOfMass();
        const auto anchor = center.Translated(-gp_Vec(plane.Location(), center).Dot(perpendicular) * perpendicular);
        if (!isFinite(toPoint(anchor))) {
            return status(MCG_REFERENCE_ERROR, "The selected face has no usable centroid.", MCG_INPUT_SUPPORT);
        }
        *out = {toPoint(anchor), toPoint(normal)};
        return status();
    });
}

MCGStatus mcg_laser_cap_evidence(const MCGShape *solid, const char *firstCap, const char *secondCap, MCGPoint axis,
                                 MCGShouldCancel shouldCancel, const void *context, MCGLaserCapProof *proof) {
    if (!proof) { return status(MCG_INVALID_INPUT, "A laser cap evidence output is required."); }
    *proof = {};
    gp_Pnt unused;
    gp_Dir stockAxis;
    if (!solid || !firstCap || !secondCap || !*firstCap || !*secondCap || !parseOriginNormal({}, axis, unused, stockAxis)) {
        return status(MCG_INVALID_INPUT, "Laser cap evidence requires a solid, two cap references and an extrusion axis.");
    }
    const auto cancelled = status(MCG_CANCELLED, "Laser cap verification was canceled.");
    if (shouldCancel && shouldCancel(context)) { return cancelled; }
    const auto check = guarded([&] {
        const auto progress = makeProgress(shouldCancel, context);
        const auto reject = [&](MCGLaserCapOutcome outcome) {
            proof->outcome = outcome;
            return status();
        };
        // Limit the exact face Boolean and whole-body measurement to tractable
        // extrusion geometry. An exhausted proof is an unsupported check.
        if (mapShapes(solid->solid, TopAbs_FACE).Extent() > 256 || mapShapes(solid->solid, TopAbs_EDGE).Extent() > 1024) {
            return reject(MCG_LASER_CAP_UNAVAILABLE);
        }
        MCGProperties measured{};
        if (oneValidSolid(*solid, measured).code != MCG_OK) { return reject(MCG_LASER_CAP_UNAVAILABLE); }
        if (isCancelled(progress)) { return cancelled; }

        TopoDS_Face first, second;
        gp_Pln firstPlane, secondPlane;
        if (resolvePlanarFace(solid, firstCap, first, firstPlane, true).code != MCG_OK
            || resolvePlanarFace(solid, secondCap, second, secondPlane, true).code != MCG_OK
            || !isOriented(first) || !isOriented(second) || first.IsSame(second)) {
            return reject(MCG_LASER_CAP_REFERENCE);
        }
        const auto closedTrim = [](const TopoDS_Face &face) {
            if (BRepTools::OuterWire(face).IsNull()) { return false; }
            for (TopoDS_Iterator it(face); it.More(); it.Next()) {
                const auto &wire = it.Value();
                if (wire.ShapeType() != TopAbs_WIRE || !isOriented(wire) || !BRep_Tool::IsClosed(wire)) { return false; }
            }
            return true;
        };
        if (!closedTrim(first) || !closedTrim(second)) { return reject(MCG_LASER_CAP_REFERENCE); }
        constexpr double angularTolerance = 1e-9;
        const auto normal = firstPlane.Axis().Direction();
        const auto inward = normal.Reversed(), opposite = secondPlane.Axis().Direction();
        if (!normal.IsParallel(stockAxis, angularTolerance) || !normal.IsOpposite(opposite, angularTolerance)) {
            return reject(MCG_LASER_CAP_AXIS);
        }
        const double thickness = gp_Vec(firstPlane.Location(), secondPlane.Location()).Dot(gp_Vec(inward));
        if (!(thickness > Precision::Confusion()) || !std::isfinite(thickness)) { return reject(MCG_LASER_CAP_AXIS); }

        gp_Trsf transform;
        transform.SetDisplacement(gp_Ax3(firstPlane.Location(), inward), gp_Ax3());
        const TopLoc_Location local(transform);
        const auto bounds = boundedBox(solid->solid.Moved(local));
        const double boundsTolerance = std::max(Precision::Confusion(), thickness * 1e-9);
        if (!bounds || std::abs(bounds->CornerMin().Z()) > boundsTolerance
            || std::abs(bounds->CornerMax().Z() - thickness) > boundsTolerance) {
            return reject(MCG_LASER_CAP_STOCK_BOUNDS);
        }
        if (isCancelled(progress)) { return cancelled; }

        // Preserve complete planar trims, including every opening. Move only
        // along the thickness axis, so a shifted opening cannot be registered away.
        const auto shift = translationLocation(gp_Vec(0, 0, -thickness));
        const auto bottom = BRepBuilderAPI_Copy(first.Moved(local).Oriented(TopAbs_FORWARD), false, false).Shape();
        const auto top = BRepBuilderAPI_Copy(second.Moved(shift * local).Oriented(TopAbs_FORWARD), false, false).Shape();
        BRepAlgoAPI_Common common;
        const bool ok = runBoolean(common, bottom, top, false, Message_ProgressIndicator::Start(progress));
        if (isCancelled(progress)) { return cancelled; }
        if (!ok || common.HasWarnings() || common.Shape().IsNull()) { return reject(MCG_LASER_CAP_UNAVAILABLE); }
        const double firstArea = surfaceArea(bottom, 1e-10), secondArea = surfaceArea(top, 1e-10);
        const double occupied = surfaceArea(common.Shape(), 1e-10);
        const double areaTolerance = std::max(1e-8, std::max(firstArea, secondArea) * 1e-9);
        if (!(std::isfinite(firstArea) && std::isfinite(secondArea) && std::isfinite(occupied)
            && firstArea > 0 && secondArea > 0 && occupied > 0 && std::abs(firstArea - occupied) <= areaTolerance
            && std::abs(secondArea - occupied) <= areaTolerance)) {
            return reject(MCG_LASER_CAP_REGION);
        }
        const double sheetVolume = occupied * thickness;
        if (!(std::isfinite(sheetVolume)
            && std::abs(measured.volume - sheetVolume) <= std::max(1e-7, sheetVolume * 1e-8))) {
            return reject(MCG_LASER_CAP_VOLUME);
        }
        if (isCancelled(progress)) { return cancelled; }
        *proof = {MCG_LASER_CAP_VERIFIED, thickness, occupied};
        return status();
    });
    if (shouldCancel && shouldCancel(context)) { *proof = {}; return cancelled; }
    return check;
}

namespace {
MCGStatus trimmedDistance(TopAbs_ShapeEnum firstType, const MCGShape *first, const char *firstKey, uint32_t firstOrdinal,
                          TopAbs_ShapeEnum secondType, const MCGShape *second, const char *secondKey, uint32_t secondOrdinal,
                          bool distinctOccurrences, MCGFaceDistance *out) {
    struct Labels { const char *missingOut, *bounds, *section, *measure, *nonfinite; };
    static constexpr Labels kLabels[] = {
        {"A face distance output is required.", "The selected faces need finite bounds.",
         "OCCT could not verify whether the faces intersect.", "OCCT could not measure the shortest distance between the faces.",
         "OCCT returned a nonfinite face distance point."},
        {"An edge distance output is required.", "The selected edges need finite bounds.",
         "OCCT could not verify whether the edges intersect.", "OCCT could not measure the shortest distance between the edges.",
         "OCCT returned a nonfinite edge distance point."},
        {"An edge-to-face distance output is required.", "The selected edge and face need finite bounds.",
         "OCCT could not verify whether the edge and face intersect.", "OCCT could not measure the shortest distance between the edge and face.",
         "OCCT returned a nonfinite edge-to-face distance point."},
        {"A vertex-to-face distance output is required.", "The selected vertex and face need finite bounds.",
         "", "OCCT could not measure the shortest distance between the vertex and face.",
         "OCCT returned a nonfinite vertex-to-face distance point."},
        {"A vertex-to-edge distance output is required.", "The selected vertex and edge need finite bounds.",
         "", "OCCT could not measure the shortest distance between the vertex and edge.",
         "OCCT returned a nonfinite vertex-to-edge distance point."},
    };
    const bool mixed = firstType != secondType, edges = firstType == TopAbs_EDGE, vertex = firstType == TopAbs_VERTEX;
    const auto &msg = kLabels[vertex ? (secondType == TopAbs_EDGE ? 4 : 3) : mixed ? 2 : edges ? 1 : 0];
    if (const auto r = initOut(out, msg.missingOut); r.code != MCG_OK) { return r; }
    return guarded([&] {
        const auto a = inspectionSubshape(first, firstType, firstKey, firstOrdinal);
        const auto b = inspectionSubshape(second, secondType, secondKey, secondOrdinal);
        if (a.IsNull() || b.IsNull()) {
            if (vertex && a.IsNull()) { return status(MCG_REFERENCE_ERROR, "The selected vertex is missing or ambiguous."); }
            if (mixed) {
                return a.IsNull() || (vertex && secondType == TopAbs_EDGE)
                    ? status(MCG_REFERENCE_ERROR, "The selected edge is missing or ambiguous.", MCG_INPUT_EDGES)
                    : status(MCG_REFERENCE_ERROR, "The selected face is missing or ambiguous.", MCG_INPUT_FACES);
            }
            return status(MCG_REFERENCE_ERROR, edges ? "A selected edge is missing or ambiguous." : "A selected face is missing or ambiguous.");
        }
        if (!distinctOccurrences && first == second && a.IsSame(b)) {
            return status(MCG_INVALID_INPUT, edges ? "Select two different edges." : "Select two different faces.");
        }
        if ((firstType == TopAbs_EDGE && !isGeometricEdge(TopoDS::Edge(a))) ||
            (secondType == TopAbs_EDGE && !isGeometricEdge(TopoDS::Edge(b)))) {
            return mixed ? status(MCG_INVALID_SHAPE, "The selected edge needs a measurable curve.", MCG_INPUT_EDGES)
                         : status(MCG_INVALID_SHAPE, "Both edges need measurable curves.");
        }
        const auto aBounds = boundedBox(a, true), bBounds = boundedBox(b, true);
        if (!aBounds || !bBounds) { return status(MCG_INVALID_SHAPE, msg.bounds); }
        auto combined = *aBounds;
        combined.Add(*bBounds);
        const auto origin = roundedCenter(toPoint(combined.CornerMin()), toPoint(combined.CornerMax()));
        const auto local = localCenterLocation(origin);
        const auto left = placeLocalCopy(a, local), right = placeLocalCopy(b, local);
        double distance = std::numeric_limits<double>::infinity();
        gp_Pnt firstPoint, secondPoint;
        closestExtremaPair(left, right, distance, firstPoint, secondPoint);
        if (!vertex && distance > Precision::Confusion() && !aBounds->IsOut(*bBounds)) {
            BRepAlgoAPI_Section section;
            if (!runBoolean(section, left, right, false)) { return status(MCG_KERNEL_ERROR, msg.section); }
            if (const TopExp_Explorer v(section.Shape(), TopAbs_VERTEX); v.More()) {
                distance = 0;
                firstPoint = secondPoint = BRep_Tool::Pnt(TopoDS::Vertex(v.Current()));
            }
        }
        if (!std::isfinite(distance)) { return status(MCG_KERNEL_ERROR, msg.measure); }
        const auto firstWorld = toPoint(firstPoint.Translated(origin)), secondWorld = toPoint(secondPoint.Translated(origin));
        if (!isFinite(firstWorld) || !isFinite(secondWorld)) { return status(MCG_KERNEL_ERROR, msg.nonfinite); }
        *out = {distance <= Precision::Confusion() ? 0 : distance, firstWorld, secondWorld};
        return status();
    });
}
}

MCGStatus mcg_face_distance(const MCGShape *first, const char *firstKey, uint32_t firstOrdinal,
                            const MCGShape *second, const char *secondKey, uint32_t secondOrdinal,
                            int32_t distinctOccurrences, MCGFaceDistance *out) {
    return trimmedDistance(TopAbs_FACE, first, firstKey, firstOrdinal, TopAbs_FACE, second, secondKey, secondOrdinal,
                           distinctOccurrences != 0, out);
}

MCGStatus mcg_edge_distance(const MCGShape *first, const char *firstKey, uint32_t firstOrdinal,
                            const MCGShape *second, const char *secondKey, uint32_t secondOrdinal,
                            int32_t distinctOccurrences, MCGFaceDistance *out) {
    return trimmedDistance(TopAbs_EDGE, first, firstKey, firstOrdinal, TopAbs_EDGE, second, secondKey, secondOrdinal,
                           distinctOccurrences != 0, out);
}

MCGStatus mcg_edge_face_distance(const MCGShape *edgeBody, const char *edgeKey, uint32_t edgeOrdinal,
                                 const MCGShape *faceBody, const char *faceKey, uint32_t faceOrdinal,
                                 MCGFaceDistance *out) {
    return trimmedDistance(TopAbs_EDGE, edgeBody, edgeKey, edgeOrdinal, TopAbs_FACE, faceBody, faceKey, faceOrdinal, false, out);
}

MCGStatus mcg_vertex_face_distance(const MCGShape *vertexBody, const char *vertexKey, uint32_t vertexOrdinal,
                                   const MCGShape *faceBody, const char *faceKey, uint32_t faceOrdinal,
                                   MCGFaceDistance *out) {
    return trimmedDistance(TopAbs_VERTEX, vertexBody, vertexKey, vertexOrdinal, TopAbs_FACE, faceBody, faceKey, faceOrdinal, false, out);
}

MCGStatus mcg_vertex_edge_distance(const MCGShape *vertexBody, const char *vertexKey, uint32_t vertexOrdinal,
                                   const MCGShape *edgeBody, const char *edgeKey, uint32_t edgeOrdinal,
                                   MCGFaceDistance *out) {
    return trimmedDistance(TopAbs_VERTEX, vertexBody, vertexKey, vertexOrdinal, TopAbs_EDGE, edgeBody, edgeKey, edgeOrdinal, false, out);
}

MCGStatus mcg_segment_clearance(const MCGShape *shape, MCGPoint start, MCGPoint end, MCGFaceDistance *out) {
    if (!shape || !out || !isFinite(start) || !isFinite(end) || !inEnvelope(start, 1e7) || !inEnvelope(end, 1e7)) {
        return status(MCG_INVALID_INPUT, "Provide a finite segment and a solid.");
    }
    return guarded([&] {
        const auto offset = toVec(start);
        const auto vector = toVec(end) - offset;
        if (vector.Magnitude() < 0.001) { return status(MCG_INVALID_INPUT, "Choose points at least 0.001 mm apart."); }
        const auto local = shape->solid.Moved(localCenterLocation(offset));
        const auto edge = BRepBuilderAPI_MakeEdge(gp_Pnt(), gp_Pnt().Translated(vector)).Edge();
        BRepExtrema_DistShapeShape gap;
        gap.SetMultiThread(false);
        gap.SetDeflection(Precision::Confusion());
        gap.LoadS1(edge);
        gap.LoadS2(local);
        if (!gap.Perform() || !gap.IsDone() || gap.NbSolution() < 1 || !std::isfinite(gap.Value())) {
            return status(MCG_KERNEL_ERROR, "Could not measure the distance from the segment to the body.");
        }
        const auto &first = gap.PointOnShape1(1);
        const auto &second = gap.PointOnShape2(1);
        const auto distance = gap.InnerSolution() ? 0 : gap.Value();
        if (!std::isfinite(first.Distance(second)) || std::abs(first.Distance(second) - distance) > tolerance) {
            return status(MCG_KERNEL_ERROR, "The segment clearance has inconsistent witness points.");
        }
        *out = {distance, toPoint(first.Translated(offset)), toPoint(second.Translated(offset))};
        return status();
    });
}

MCGStatus mcg_line_spans(const MCGShape *shape, MCGPoint start, MCGPoint end,
                         MCGLineSpan *spans, size_t capacity, size_t *count) {
    if (!shape || !spans || !count || !capacity || !isFinite(start) || !isFinite(end)
        || !inEnvelope(start, 1e7) || !inEnvelope(end, 1e7)) {
        return status(MCG_INVALID_INPUT, "Provide a finite line through a solid.");
    }
    *count = 0;
    return guarded([&] {
        const auto offset = toVec(start);
        const auto vector = toVec(end) - offset;
        const auto length = vector.Magnitude();
        if (length < 0.001) { return status(MCG_INVALID_INPUT, "Choose points at least 0.001 mm apart."); }
        const auto local = shape->solid.Moved(localCenterLocation(offset));
        const gp_Lin line{gp_Pnt(), gp_Dir(vector)};
        std::vector<MCGLineSpan> material;
        // An imported body can have several disconnected solids. Classify
        // each separately, then take the union along the segment.
        const auto solids = mapShapes(local, TopAbs_SOLID);
        if (!solids.Extent()) { return status(MCG_INVALID_SHAPE, "Choose a closed solid for the line probe."); }
        for (int index = 1; index <= solids.Extent(); ++index) {
            const auto &solid = solids(index);
            IntCurvesFace_ShapeIntersector hit;
            hit.Load(solid, Precision::Confusion());
            hit.Perform(line, 0, length);
            if (!hit.IsDone()) { return status(MCG_KERNEL_ERROR, "Could not intersect the line with this body."); }
            if (hit.NbPnt() > 4096) { return status(MCG_INVALID_INPUT, "Shorten the line to reduce crossings."); }
            std::vector<double> cuts{0, length};
            for (int i = 1; i <= hit.NbPnt(); ++i) {
                const double t = hit.WParameter(i);
                if (!std::isfinite(t)) { return status(MCG_KERNEL_ERROR, "Nonfinite crossing along the line."); }
                cuts.push_back(std::clamp(t, 0.0, length));
            }
            std::sort(cuts.begin(), cuts.end());
            // Two faces meeting on a seam can contribute the same crossing.
            // A tangent need not switch sides. Never infer occupancy by parity.
            BRepClass3d_SolidClassifier classifier(solid);
            double a = 0;
            for (double b : cuts) {
                if (b - a <= Precision::Confusion()) { continue; }
                classifier.Perform(gp_Pnt().Translated((0.5 * (a+b)) * gp_Vec(line.Direction())), Precision::Confusion());
                if (classifier.State() == TopAbs_IN) { material.push_back({a,b}); }
                else if (classifier.State() != TopAbs_OUT) {
                    return status(MCG_UNSUPPORTED_TOPOLOGY, "Line lies along a boundary. Move the probe slightly.");
                }
                a = b;
            }
        }
        std::sort(material.begin(), material.end(), [](const auto &a, const auto &b) { return a.entry < b.entry; });
        for (const auto &span : material) {
            if (*count && span.entry <= spans[*count - 1].exit + Precision::Confusion()) {
                spans[*count - 1].exit = std::max(spans[*count - 1].exit, span.exit);
            } else {
                if (*count >= capacity) { return status(MCG_INVALID_INPUT, "Too many material intervals. Shorten the line."); }
                spans[(*count)++] = span;
            }
        }
        return status();
    });
}

static MCGStatus wallExit(IntCurvesFace_ShapeIntersector &intersection, BRepClass3d_SolidClassifier &classifier,
                          const gp_Pnt &entry, const gp_Dir &inward, double limit, const gp_Vec &origin, MCGFaceDistance *out) {
    intersection.Perform(gp_Lin(entry, inward), 0, limit);
    if (!intersection.IsDone()) { return status(MCG_KERNEL_ERROR, "OCCT could not intersect the wall normal with the body."); }

    std::vector<double> cuts{0};
    for (int i = 1; i <= intersection.NbPnt(); ++i) {
        const auto distance = intersection.WParameter(i);
        if (!std::isfinite(distance)) { return status(MCG_KERNEL_ERROR, "The wall normal returned a nonfinite intersection."); }
        if (distance - cuts.back() > Precision::Confusion()) { cuts.push_back(distance); }
    }
    cuts.push_back(limit);

    // Classify open intervals instead of trusting individual face intersections.
    // A seam may be hit twice, and a tangent contact may leave material on both sides.
    const gp_Vec direction(inward);
    for (size_t i = 1; i < cuts.size(); ++i) {
        const auto before = cuts[i - 1], span = cuts[i] - before;
        if (span <= 2 * tolerance) { break; }
        classifier.Perform(entry.Translated((before + span / 2) * direction), tolerance);
        if (classifier.State() == TopAbs_IN) { continue; }
        if (classifier.State() == TopAbs_OUT && i > 1) {
            const auto world = entry.Translated(origin);
            *out = {before, toPoint(world), toPoint(world.Translated(before * direction))};
            return status();
        }
        break;
    }
    return status(MCG_UNSUPPORTED_TOPOLOGY, "The wall normal has no clear material exit. Pick another point.", MCG_INPUT_SUPPORT);
}

MCGStatus mcg_wall_thickness(const MCGShape *shape, const char *key, uint32_t meshOrdinal,
                             MCGPoint pickedPoint, MCGFaceDistance *out) {
    if (const auto r = initOut(out, "A wall thickness output is required."); r.code != MCG_OK) { return r; }
    if (!isFinite(pickedPoint) || !inEnvelope(pickedPoint, kEnvelopeLimit + tolerance)) {
        return status(MCG_INVALID_INPUT, "Pick a finite point on a visible face.", MCG_INPUT_SUPPORT);
    }
    return guarded([&] {
        const auto match = inspectionSubshape(shape, TopAbs_FACE, key, meshOrdinal);
        if (match.IsNull()) { return status(MCG_REFERENCE_ERROR, "The selected face is missing or ambiguous.", MCG_INPUT_SUPPORT); }
        const auto faces = mapShapes(shape->solid, TopAbs_FACE);
        const auto ordinal = faces.FindIndex(match);
        if (!ordinal) { return status(MCG_REFERENCE_ERROR, "The selected face does not belong to the solid.", MCG_INPUT_SUPPORT); }

        // A persistent reference identifies a face, but the solid supplies its orientation.
        // Work around the picked point to keep a far placement out of the ray calculation.
        const auto origin = toVec(pickedPoint);
        const auto local = localCenterLocation(origin);
        const auto solid = shape->solid.Moved(local);
        const auto face = TopoDS::Face(faces(ordinal).Moved(local));
        if (!isOriented(face)) { return status(MCG_UNSUPPORTED_TOPOLOGY, "Choose a face on the solid boundary.", MCG_INPUT_SUPPORT); }

        gp_Pnt entry; gp_Dir inward; gp_Pln plane;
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
                inward = gp_Dir((cylinder.Direct() == (face.Orientation() == TopAbs_FORWARD)) ? -unitRadial : unitRadial);
            } else if (surface.GetType() == GeomAbs_Sphere) {
                // A radial normal stays defined at a pole where dU vanishes.
                const auto sphere = surface.Sphere();
                const gp_Vec radial(sphere.Location(), gp_Pnt());
                if (radial.Magnitude() <= Precision::Confusion()) {
                    return status(MCG_INVALID_INPUT, "Pick a point away from the sphere center.", MCG_INPUT_SUPPORT);
                }
                const auto unit = radial.Normalized();
                entry = sphere.Location().Translated(sphere.Radius() * unit);
                inward = gp_Dir((sphere.Direct() == (face.Orientation() == TopAbs_FORWARD)) ? -unit : unit);
            } else if (surface.GetType() == GeomAbs_Cone || surface.GetType() == GeomAbs_Torus) {
                const bool toroidal = surface.GetType() == GeomAbs_Torus;
                const auto axis = toroidal ? surface.Torus().Axis() : surface.Cone().Axis();
                const double radial = gp_Lin(axis).Distance(gp_Pnt());
                if (radial <= Precision::Confusion()) {
                    return status(MCG_INVALID_INPUT, "Pick a point away from the axis of revolution.", MCG_INPUT_SUPPORT);
                }
                if (toroidal && std::abs(radial - surface.Torus().MajorRadius()) <= Precision::Confusion()
                    && std::abs(gp_Vec(axis.Location(), gp_Pnt()).Dot(gp_Vec(axis.Direction()))) <= Precision::Confusion()) {
                    return status(MCG_INVALID_INPUT, "Pick a point away from the tube centerline.", MCG_INPUT_SUPPORT);
                }
                const auto picked = BRepBuilderAPI_MakeVertex(gp_Pnt()).Vertex();
                const BRepExtrema_DistShapeShape closest(picked, face, Precision::Confusion());
                if (!closest.IsDone() || closest.NbSolution() == 0) {
                    return status(MCG_KERNEL_ERROR, "OCCT could not project the point to the curved face.", MCG_INPUT_SUPPORT);
                }
                entry = closest.PointOnShape2(1);
                for (int index = 2; index <= closest.NbSolution(); ++index) {
                    if (entry.Distance(closest.PointOnShape2(index)) > Precision::Confusion()) {
                        return status(MCG_INVALID_INPUT, "Pick a point with a unique projection onto the curved wall.", MCG_INPUT_SUPPORT);
                    }
                }
                // Evaluate both surface derivatives at the projected entry.
                // The inward direction reverses between tube and bore.
                double u, v;
                if (toroidal) { ElSLib::Parameters(surface.Torus(), entry, u, v); }
                else { ElSLib::Parameters(surface.Cone(), entry, u, v); }
                gp_Pnt surfacePoint;
                gp_Vec du, dv;
                surface.D1(u, v, surfacePoint, du, dv);
                const auto normal = du.Crossed(dv);
                if (normal.Magnitude() <= Precision::Confusion() || surfacePoint.Distance(entry) > tolerance) {
                    return status(MCG_INVALID_INPUT, "Pick a smooth point on the curved wall.", MCG_INPUT_SUPPORT);
                }
                inward = gp_Dir(face.Orientation() == TopAbs_FORWARD ? -normal : normal);
            } else {
                return status(MCG_UNSUPPORTED_TOPOLOGY, "Choose a planar, cylindrical, spherical, conical, or toroidal face.", MCG_INPUT_SUPPORT);
            }
        }

        const auto inFace = [](const TopoDS_Face &wall, const gp_Pnt &point) {
            const BRepClass_FaceClassifier test(wall, point, tolerance);
            if (test.State() != TopAbs_ON) { return test.State() == TopAbs_IN; }
            const auto edge = test.Edge().Edge();
            if (edge.IsNull()) { return false; }
            if (BRepAdaptor_Surface(wall).GetType() != GeomAbs_Sphere) { return BRep_Tool::IsClosed(edge, wall); }
            // A full spherical pole is a collapsed parameter edge. At a
            // partial pole or a seam endpoint, a real trim also meets it.
            if (!BRep_Tool::Degenerated(edge) && !BRep_Tool::IsClosed(edge, wall)) { return false; }
            const auto vertex = BRepBuilderAPI_MakeVertex(point).Vertex();
            for (TopExp_Explorer it(wall, TopAbs_EDGE); it.More(); it.Next()) {
                const auto boundary = TopoDS::Edge(it.Current());
                if (BRep_Tool::Degenerated(boundary) || BRep_Tool::IsClosed(boundary, wall)) { continue; }
                const BRepExtrema_DistShapeShape gap(vertex, boundary, Precision::Confusion());
                if (!gap.IsDone() || gap.Value() <= tolerance) { return false; }
            }
            return true;
        };
        if (!inFace(face, entry)) {
            return status(MCG_INVALID_INPUT, "Pick inside the face, away from a trim edge.", MCG_INPUT_SUPPORT);
        }

        const auto bounds = boundedBox(solid, true);
        const double limit = bounds ? std::sqrt(bounds->SquareExtent()) + 8 * tolerance : -1;
        if (!std::isfinite(limit) || limit <= 0) { return status(MCG_INVALID_SHAPE, "The selected body needs finite bounds."); }
        IntCurvesFace_ShapeIntersector intersection;
        intersection.Load(solid, Precision::Confusion());
        BRepClass3d_SolidClassifier classifier(solid);
        return wallExit(intersection, classifier, entry, inward, limit, origin, out);
    });
}

MCGStatus mcg_wall_grid(const MCGShape *shape, const char *key, uint32_t meshOrdinal, uint32_t resolution,
                        MCGShouldCancel cancel, const void *context, MCGWallGrid *grid, MCGFaceDistance *cells, size_t capacity) {
    if (!grid || !cells || resolution < 8 || resolution > 96 || capacity < resolution * resolution) {
        return status(MCG_INVALID_INPUT, "Choose a wall map resolution from 8 to 96.");
    }
    return guarded([&] {
        const auto match = inspectionSubshape(shape, TopAbs_FACE, key, meshOrdinal);
        if (match.IsNull()) { return status(MCG_REFERENCE_ERROR, "The selected face is missing or ambiguous.", MCG_INPUT_SUPPORT); }
        const auto faces = mapShapes(shape->solid, TopAbs_FACE);
        const auto ordinal = faces.FindIndex(match);
        const auto bounds = boundedBox(shape->solid, true);
        if (!ordinal || !bounds) { return status(MCG_INVALID_SHAPE, "Choose a face on a bounded solid."); }
        const auto local = localCenterLocation(*bounds);
        const auto origin = -gp_Vec(local.Transformation().TranslationPart());
        const auto solid = shape->solid.Moved(local);
        const auto face = TopoDS::Face(faces(ordinal).Moved(local));
        const BRepAdaptor_Surface surface(face);
        const bool cylinder = surface.GetType() == GeomAbs_Cylinder;
        if (!isOriented(face) || (!cylinder && surface.GetType() != GeomAbs_Plane)) {
            return status(MCG_UNSUPPORTED_TOPOLOGY, "Choose a planar or cylindrical face for the wall map.", MCG_INPUT_SUPPORT);
        }
        double u0, u1, v0, v1;
        BRepTools::UVBounds(face, u0, u1, v0, v1);
        const double width = (u1 - u0) * (cylinder ? surface.Cylinder().Radius() : 1.0), height = v1 - v0;
        const double limit = std::sqrt(bounds->SquareExtent()) + 8 * tolerance;
        if (!std::isfinite(width + height + limit) || std::min(width, height) <= tolerance) {
            return status(MCG_INVALID_SHAPE, "Choose a face with finite, measurable extents.");
        }
        const auto count = [&](double length) {
            return uint32_t(std::max(1.0, std::round(resolution * length / std::max(width, height))));
        };
        *grid = {count(width), count(height), uint32_t(cylinder), width, height};
        // Reuse both OCCT acceleration structures across the full grid. The
        // face's own UV frame gives constant physical pitch on either surface.
        IntCurvesFace_ShapeIntersector intersection;
        intersection.Load(solid, Precision::Confusion());
        BRepClass3d_SolidClassifier classifier(solid);
        const bool reversed = face.Orientation() == TopAbs_REVERSED;
        for (uint32_t row = 0; row < grid->rows; ++row) {
            const double t = (row + 0.5) / grid->rows;
            const double v = v0 + (v1 - v0) * (reversed ? 1 - t : t);
            for (uint32_t column = 0; column < grid->columns; ++column) {
                if (cancel && cancel(context)) { return status(MCG_CANCELLED, "Wall map canceled."); }
                const double u = u0 + (u1 - u0) * ((column + 0.5) / grid->columns);
                auto &cell = cells[row * grid->columns + column];
                cell = {};
                gp_Pnt entry;
                gp_Vec du, dv;
                surface.D1(u, v, entry, du, dv);
                cell.first = toPoint(entry.Translated(origin));
                BRepClass_FaceClassifier trim(face, gp_Pnt2d(u, v), tolerance);
                if (trim.State() == TopAbs_OUT) { cell.distance = -1; continue; }
                if (trim.State() != TopAbs_IN && !(trim.State() == TopAbs_ON && !trim.Edge().Edge().IsNull()
                        && BRep_Tool::IsClosed(trim.Edge().Edge(), face))) { continue; }
                const auto normal = du.Crossed(dv);
                const gp_Dir inward(reversed ? normal : -normal);
                const auto r = wallExit(intersection, classifier, entry, inward, limit, origin, &cell);
                if (r.code != MCG_OK && r.code != MCG_UNSUPPORTED_TOPOLOGY) { return r; }
            }
        }
        return status();
    });
}

MCGStatus mcg_measure_diameter(const MCGShape *shape, MCGSubshape kind, const char *key, uint32_t meshOrdinal, double *value) {
    return guarded([&] {
        if (!shape || !value || (kind != MCG_EDGE && kind != MCG_FACE)) {
            return status(MCG_INVALID_INPUT, "Diameter requires an edge or face and a value output.");
        }
        const auto subshape = inspectionSubshape(shape, selectable[kind], key, meshOrdinal);
        if (subshape.IsNull()) { return status(MCG_REFERENCE_ERROR, "The selection is missing or ambiguous."); }
        double radius = 0;
        if (kind == MCG_EDGE) {
            const auto circle = analyticEdgeCircle(TopoDS::Edge(subshape));
            if (!circle) { return status(MCG_INVALID_INPUT, "Select a circular edge to measure its diameter."); }
            radius = circle->Radius();
        } else {
            const BRepAdaptor_Surface surface(TopoDS::Face(subshape));
            if (surface.GetType() == GeomAbs_Cylinder) { radius = surface.Cylinder().Radius(); }
            else if (surface.GetType() == GeomAbs_Sphere) { radius = surface.Sphere().Radius(); }
            else { return status(MCG_INVALID_INPUT, "Select a cylindrical or spherical face to measure its diameter."); }
        }
        const double diameter = 2 * radius;
        if (!std::isfinite(diameter) || diameter <= 0) { return status(MCG_INVALID_SHAPE, "The diameter could not be measured."); }
        *value = diameter;
        return status();
    });
}

MCGStatus mcg_edge_circle_center(const MCGShape *shape, const char *key, uint32_t meshOrdinal, MCGPoint *out) {
    if (!shape || !out) { return status(MCG_INVALID_INPUT, "A solid and a circle center output are required."); }
    MCGPlane plane{};
    const auto result = mcg_edge_circle_plane(shape, key, meshOrdinal, &plane);
    *out = plane.origin;
    return result;
}

MCGStatus mcg_edge_circle_plane(const MCGShape *shape, const char *key, uint32_t meshOrdinal, MCGPlane *out) {
    if (!shape || !out) { return status(MCG_INVALID_INPUT, "A solid and a circle plane output are required."); }
    *out = {};
    return guarded([&] {
        const auto subshape = inspectionSubshape(shape, TopAbs_EDGE, key, meshOrdinal);
        if (subshape.IsNull()) { return status(MCG_REFERENCE_ERROR, "The edge is missing or ambiguous.", MCG_INPUT_EDGES); }
        const auto circle = analyticEdgeCircle(TopoDS::Edge(subshape));
        if (!circle) { return status(MCG_INVALID_INPUT, "Select a circular edge to measure its center.", MCG_INPUT_EDGES); }
        const auto center = toPoint(circle->Location()), normal = toPoint(circle->Axis().Direction());
        if (!isFinite(center) || !isFinite(normal) || !std::isfinite(circle->Radius()) || circle->Radius() <= 0) {
            return status(MCG_INVALID_SHAPE, "The circle center could not be measured.", MCG_INPUT_EDGES);
        }
        *out = {center, normal};
        return status();
    });
}

MCGStatus mcg_fastener_seat(const MCGShape *shape, const char *key, MCGPlane *out) {
    if (!shape || !out) { return status(MCG_INVALID_INPUT, "A solid and a fastener seat output are required."); }
    *out = {};
    return guarded([&] {
        const auto selected = inspectionSubshape(shape, TopAbs_EDGE, key, 0);
        if (selected.IsNull()) {
            return status(MCG_REFERENCE_ERROR, "The fastener rim is missing or ambiguous.", MCG_INPUT_SUPPORT);
        }
        const auto edge = TopoDS::Edge(selected);
        const auto circle = completeCircle(edge);
        if (!circle) {
            return status(MCG_REFERENCE_ERROR, "Choose one complete circular edge for the fastener.", MCG_INPUT_SUPPORT);
        }
        // The curve axis may point either way. Read the material side from the
        // oriented face in the solid, including for a recessed or inverted seat.
        const auto owners = edgeFaceMap(shape->solid);
        const auto *faces = owners.Seek(edge);
        std::optional<gp_Dir> outward;
        if (faces && faces->Size() == 2) {
            for (const auto &owner : *faces) {
                gp_Pln plane;
                if (!isOriented(owner) || !supportPlane(TopoDS::Face(owner), plane)) { continue; }
                const auto normal = plane.Axis().Direction();
                if (!normal.IsParallel(circle->Axis().Direction(), Precision::Angular())) { continue; }
                if (outward) {
                    return status(MCG_REFERENCE_ERROR, "Choose a rim with a single flat seat.", MCG_INPUT_SUPPORT);
                }
                outward = normal;
            }
        }
        if (!outward || !isFinite(toPoint(circle->Location()))) {
            return status(MCG_REFERENCE_ERROR, "Choose a circular rim bordering a flat seat.", MCG_INPUT_SUPPORT);
        }
        *out = {toPoint(circle->Location()), toPoint(*outward)};
        return status();
    });
}

MCGStatus mcg_edge_line_direction(const MCGShape *shape, const char *key, uint32_t meshOrdinal, MCGPoint *out) {
    if (!shape || !out) { return status(MCG_INVALID_INPUT, "A solid and a direction output are required."); }
    return guarded([&] {
        const auto subshape = inspectionSubshape(shape, TopAbs_EDGE, key, meshOrdinal);
        if (subshape.IsNull()) { return status(MCG_REFERENCE_ERROR, "The edge selection is missing or ambiguous."); }
        const auto edge = TopoDS::Edge(subshape);
        if (!isGeometricEdge(edge)) { return status(MCG_INVALID_SHAPE, "The selected edge has no measurable direction."); }
        const BRepAdaptor_Curve curve(edge);
        if (curve.GetType() != GeomAbs_Line) { return status(MCG_UNSUPPORTED_TOPOLOGY, "Select two straight edges to measure their angle."); }
        const double span = curve.LastParameter() - curve.FirstParameter();
        if (!std::isfinite(span) || span <= 0) { return status(MCG_INVALID_SHAPE, "The selected edge has no measurable direction."); }
        *out = toPoint(curve.Line().Direction());
        return status();
    });
}

MCGStatus mcg_edge_line_endpoints(const MCGShape *shape, const char *key, uint32_t meshOrdinal, MCGPoint *start, MCGPoint *end) {
    if (!shape || !start || !end) { return status(MCG_INVALID_INPUT, "A solid and two endpoint outputs are required."); }
    return guarded([&] {
        const auto subshape = inspectionSubshape(shape, TopAbs_EDGE, key, meshOrdinal);
        if (subshape.IsNull()) { return status(MCG_REFERENCE_ERROR, "The edge is missing or ambiguous.", MCG_INPUT_EDGES); }
        const auto endpoints = straightEdgeEndpoints(TopoDS::Edge(subshape));
        if (!endpoints) { return status(MCG_UNSUPPORTED_TOPOLOGY, "Choose a straight edge with two distinct endpoints.", MCG_INPUT_EDGES); }
        *start = toPoint((*endpoints)[0]); *end = toPoint((*endpoints)[1]);
        return status();
    });
}

MCGStatus mcg_edge_projection_geometry(const MCGShape *shape, const char *key, uint32_t meshOrdinal, MCGProjectedEdge *out) {
    if (!shape || !out) { return status(MCG_INVALID_INPUT, "A solid and an edge geometry output are required."); }
    *out = {};
    return guarded([&] {
        const auto subshape = inspectionSubshape(shape, TopAbs_EDGE, key, meshOrdinal);
        if (subshape.IsNull()) { return status(MCG_REFERENCE_ERROR, "The edge is missing or ambiguous.", MCG_INPUT_EDGES); }
        const auto unsupported = [] {
            return status(MCG_UNSUPPORTED_TOPOLOGY,
                          "Choose a straight or circular edge, or a single polynomial spline span.", MCG_INPUT_EDGES);
        };
        const auto edge = TopoDS::Edge(subshape);
        if (!isOriented(edge) || !isGeometricEdge(edge)) { return unsupported(); }
        const BRepAdaptor_Curve curve(edge);
        if (curve.GetType() == GeomAbs_Line) {
            const auto endpoints = straightEdgeEndpoints(edge);
            if (!endpoints) { return unsupported(); }
            out->kind = MCG_LINE; out->start = toPoint((*endpoints)[0]); out->end = toPoint((*endpoints)[1]);
            return status();
        }
        if (curve.GetType() != GeomAbs_Circle) {
            const auto poles = splineEdgePoles(curve);
            if (!poles) { return unsupported(); }
            out->kind = MCG_SPLINE; out->start = (*poles)[0]; out->control1 = (*poles)[1];
            out->control2 = (*poles)[2]; out->end = (*poles)[3];
            return status();
        }
        const double first = curve.FirstParameter(), last = curve.LastParameter(), span = last - first;
        // A trim just short of one revolution is still an arc, even if the
        // edge's vertices happen to coincide within OCCT's linear tolerance.
        const bool closed = last == first + kTwoPi && BRep_Tool::IsClosed(edge);
        if (!std::isfinite(span) || span <= 0 || (!closed && span >= kTwoPi)) { return unsupported(); }
        const auto circle = curve.Circle();
        const auto &axes = circle.Position();
        const auto &center = circle.Location(); const auto &normal = axes.Direction();
        const auto radius = circle.Radius();
        if (!isFinite(toPoint(center)) || !isFinite(toPoint(normal)) || !std::isfinite(radius) || radius <= 0) { return unsupported(); }
        const auto radial = [&](double u) { return gp_Vec(axes.XDirection()) * std::cos(u) + gp_Vec(axes.YDirection()) * std::sin(u); };
        const double roundoff = scaledRoundoff(64, std::max({1.0, radius, std::abs(center.X()), std::abs(center.Y()), std::abs(center.Z())}));
        for (const auto u : {first, first + 0.5 * span, last}) {
            const double error = center.Translated(radial(u) * radius).Distance(curve.Value(u));
            if (!std::isfinite(error) || error > roundoff) { return unsupported(); }
        }
        const bool reverse = edge.Orientation() == TopAbs_REVERSED;
        out->kind = closed ? MCG_CIRCLE : MCG_ARC;
        out->center = toPoint(center); out->normal = toPoint(normal);
        out->startDirection = toPoint(radial(reverse ? last : first));
        out->radius = radius; out->sweep = (reverse ? -1 : 1) * (closed ? kTwoPi : span);
        return status();
    });
}
