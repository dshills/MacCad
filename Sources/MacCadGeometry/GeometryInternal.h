#pragma once

#include "MacCadGeometry.h"

#include <BRepGProp.hxx>
#include <BRep_Builder.hxx>
#include <BRep_Tool.hxx>
#include <GProp_GProps.hxx>
#include <NCollection_IndexedDataMap.hxx>
#include <NCollection_IndexedMap.hxx>
#include <NCollection_List.hxx>
#include <Standard_Failure.hxx>
#include <TopExp.hxx>
#include <TopLoc_Location.hxx>
#include <TopTools_ShapeMapHasher.hxx>
#include <TopoDS_Compound.hxx>
#include <TopoDS_Edge.hxx>
#include <TopoDS_Shape.hxx>
#include <gp_Ax3.hxx>
#include <gp_Dir.hxx>
#include <gp_Pnt.hxx>
#include <gp_Trsf.hxx>
#include <gp_Vec.hxx>

#include <dispatch/dispatch.h>
#include <algorithm>
#include <array>
#include <cmath>
#include <limits>
#include <memory>
#include <optional>
#include <streambuf>
#include <string>
#include <string_view>
#include <type_traits>
#include <unordered_map>
#include <utility>
#include <vector>

class BRepAdaptor_Curve;
class gp_Pln;
class TopoDS_Face;

struct ShapeTag {
    TopoDS_Shape shape;
    std::string key;
    uint32_t ordinal = 0;
};

struct ShapeLookupCache {
    std::array<std::unordered_map<std::string_view, const TopoDS_Shape *>, 3> byKey;
    std::array<std::vector<const ShapeTag *>, 3> preferred, raw;
    std::vector<const ShapeTag *> lineage;
};

struct MCGShape {
    struct RoundExtrusion { MCGPoint2 center; MCGFrame frame; };
    struct PrismEnvelope { TopoDS_Shape startCap; double depth; };
    struct FaceLineage { ShapeTag tag; bool published; };

    TopoDS_Shape solid;
    std::vector<ShapeTag> tags;
    std::string bodyKey;
    std::array<size_t, 2> sweepCapTags{}; // One-based positions in tags for start and end faces.
    std::vector<uint32_t> filletFaceKeys;  // Final-solid face ordinals from the most recent edge finish.
    std::vector<uint32_t> chamferFaceKeys;
    std::vector<uint32_t> taperWallFaceKeys; // Faces contributed by this tapered sweep.
    bool isTaperedSweepTool = false;       // Only a transient Cut or Join tool supplies these walls to a Boolean.
    std::vector<uint32_t> cutSideFaces;    // Cylindrical side faces of an Extrude Cut tool.
    std::optional<RoundExtrusion> roundExtrusion;
    std::optional<MCGFrame> holeAxisFrame;
    std::vector<MCGCutPositionEffect> cutPatternDiagnostics;
    std::vector<ShapeTag> stableTags;            // Alternate history with cut openings named by stock/cutter faces.
    std::vector<ShapeTag> referenceAliases;      // Equivalent lookup keys for retained/modified Boolean subshapes.
    std::vector<ShapeTag> rigidReferenceAliases; // Exact source keys carried through rigid motion, kept out of history naming.
    std::vector<FaceLineage> faceLineage;        // One unchanged key per face with unique direct ancestry.
    std::optional<double> rigidVolume;          // Verified source volume preserved by a direct unit rigid transform.
    std::optional<PrismEnvelope> prismEnvelope; // The finished solid is contained in this original straight extrusion.
    // Only intact native helical gears retain this conservative tooth envelope.
    struct ToothProfile {
        struct Segment { gp_XY a, b; };
        std::vector<Segment> boundary;
        double width, twist, inner, outer, circularRadius;
        bool ring, returning;
        static constexpr double chordError = 0.002;
        // Includes the interpolated helix error and profile sewing tolerance.
        static constexpr double padding = chordError + 0.0001;
        double outerBound() const { return (ring ? circularRadius : outer) + padding; }
        double innerBound() const { return std::max(0., (ring ? inner : circularRadius) - padding); }
    };
    struct Gear {
        std::shared_ptr<const ToothProfile> profile;
        gp_Trsf placement;
        TopoDS_Shape source;
    };
    std::optional<Gear> gear;
    // Only intact coils have two complete circular end sections and untrimmed walls.
    struct CoilGrid {
        double angle, wireRadius, bendScale;
        std::array<uint32_t, 4> faces; // Start, end, outside, optional bore (one-based).
    };
    std::optional<CoilGrid> coilGrid;
    // Only the serial geometry worker accesses a published handle. Reuse a
    // successful full-envelope check only for the identical topology, location
    // and orientation. Moving a temporary Boolean operand changes its location.
    struct Verified { TopoDS_Shape shape; MCGProperties value; };
    mutable std::optional<Verified> verified;
    void remember(const MCGProperties &value) const { verified = Verified{solid, value}; }

    struct CachePtr {
        mutable std::unique_ptr<ShapeLookupCache> ptr;
        CachePtr() = default;
        CachePtr(const CachePtr &) {}
        CachePtr &operator=(const CachePtr &) { ptr.reset(); return *this; }
        CachePtr(CachePtr &&o) noexcept { o.ptr.reset(); }
        CachePtr &operator=(CachePtr &&o) noexcept { ptr.reset(); o.ptr.reset(); return *this; }
    } lookupCache{};

    void invalidateLookupCache() const noexcept { lookupCache.ptr.reset(); }
};

struct MCGSolids { std::vector<std::unique_ptr<MCGShape>> shapes; };
struct MCGBytes { std::string data; };

namespace maccad {
using ShapeMap = NCollection_IndexedMap<TopoDS_Shape, TopTools_ShapeMapHasher>;
using EdgeFaces = NCollection_IndexedDataMap<TopoDS_Shape, NCollection_List<TopoDS_Shape>, TopTools_ShapeMapHasher>;

inline constexpr double kPi = 3.141592653589793238462643383279502884;
inline constexpr double kTwoPi = 2.0 * kPi;
inline constexpr double kEnvelopeLimit = 100000.0;

MCGStatus status(MCGCode code = MCG_OK, const char *message = "", MCGInputRole input = MCG_INPUT_NONE,
                 size_t inputNumber = 0);
// The geometry queue owns all published shapes. Only run independent work
// on private geometry here, joining before returning control to the queue.
template <class Work>
void parallelLanes(size_t count, Work work) {
    if (count == 1) { work(0); return; }
    dispatch_apply_f(count, DISPATCH_APPLY_AUTO, &work, [](void *context, size_t lane) {
        (*static_cast<Work *>(context))(lane);
    });
}

MCGStatus locateVerifiedSolid(const MCGShape &source, const TopLoc_Location &location,
                              MCGShape &placed, MCGProperties &result);
MCGStatus wrapTools(const TopoDS_Face &face, const MCGPoint2 *points, size_t count,
                    const uint32_t *lengths, size_t loopCount, double angle, double offset, double rotation,
                    double depth, MCGWrapLayout layout, ShapeMap &solids, double &volume);
bool dimension(double value);
MCGStatus properties(const TopoDS_Shape &shape, MCGProperties &result, double coordinateLimit = kEnvelopeLimit,
                     MCGCode emptyCode = MCG_INVALID_SHAPE, std::optional<double> rigidVolume = std::nullopt);
MCGStatus properties(const MCGShape &shape, MCGProperties &result, MCGCode emptyCode);
std::optional<std::array<MCGPoint, 4>> splineEdgePoles(const BRepAdaptor_Curve &curve);
bool supportPlane(const TopoDS_Face &face, gp_Pln &plane);
void tagImportedShape(MCGShape &shape, const uint8_t *data, size_t count);

inline std::array<double, 2> cubicStationaryParameters(const std::array<double, 4> &poles) {
    const auto first = poles[1] - poles[0], middle = poles[2] - poles[1], last = poles[3] - poles[2];
    const double a = (last - middle) - (middle - first), b = 2 * (middle - first), c = first;
    if (a == 0) { return {b == 0 ? 0 : -c / b, 0}; }
    const double discriminant = std::fma(b, b, -4 * a * c);
    if (discriminant < 0) { return {0, 0}; }
    const double q = -0.5 * (b + std::copysign(std::sqrt(discriminant), b));
    return q == 0 ? std::array<double, 2>{-b / (2 * a), 0} : std::array<double, 2>{q / a, c / q};
}

inline double cubicValue(const std::array<double, 4> &poles, double t) {
    const auto mix = [t](double a, double b) { return std::fma(t, b - a, a); };
    const auto a = mix(poles[0], poles[1]), b = mix(poles[1], poles[2]), c = mix(poles[2], poles[3]);
    return mix(mix(a, b), mix(b, c));
}

inline gp_Pnt toPnt(MCGPoint p) { return {p.x, p.y, p.z}; }
inline gp_Vec toVec(MCGPoint p) { return {p.x, p.y, p.z}; }
inline MCGPoint toPoint(const gp_XYZ &v) { return {v.X(), v.Y(), v.Z()}; }
inline MCGPoint toPoint(const gp_Pnt &v) { return toPoint(v.XYZ()); }
inline MCGPoint toPoint(const gp_Dir &v) { return toPoint(v.XYZ()); }
inline MCGPoint toPoint(const gp_Vec &v) { return toPoint(v.XYZ()); }
inline bool isFinite(MCGPoint p) { return std::isfinite(p.x) && std::isfinite(p.y) && std::isfinite(p.z); }
inline bool inEnvelope(MCGPoint p, double limit = kEnvelopeLimit) {
    return std::abs(p.x) <= limit && std::abs(p.y) <= limit && std::abs(p.z) <= limit;
}
inline bool isGeometricEdge(const TopoDS_Edge &edge) {
    return !BRep_Tool::Degenerated(edge) && BRep_Tool::IsGeometric(edge);
}
inline bool isOriented(const TopoDS_Shape &shape) {
    return shape.Orientation() == TopAbs_FORWARD || shape.Orientation() == TopAbs_REVERSED;
}
inline double scaledRoundoff(double factor, double scale) {
    return factor * std::numeric_limits<double>::epsilon() * scale;
}

inline bool parseOriginNormal(MCGPoint origin, MCGPoint normal, gp_Pnt &outOrigin, gp_Dir &outNormal) {
    if (!isFinite(origin) || !isFinite(normal)) { return false; }
    const double scale = std::max({std::abs(normal.x), std::abs(normal.y), std::abs(normal.z)});
    if (scale == 0) { return false; }
    outOrigin = toPnt(origin);
    outNormal = gp_Dir(normal.x / scale, normal.y / scale, normal.z / scale);
    return true;
}

inline gp_Ax3 frameAx3(MCGFrame frame, double offset = 0) {
    const gp_Vec x = toVec(frame.x), y = toVec(frame.y);
    const gp_Dir normal(x.Crossed(y));
    auto origin = toPnt(frame.origin);
    if (offset != 0) { origin.Translate(gp_Vec(normal) * offset); }
    return gp_Ax3(origin, normal, gp_Dir(x));
}

inline gp_Vec roundedCenter(MCGPoint lo, MCGPoint hi) {
    return gp_Vec(std::round((lo.x + hi.x) / 2), std::round((lo.y + hi.y) / 2), std::round((lo.z + hi.z) / 2));
}

inline TopLoc_Location translationLocation(const gp_Vec &delta) {
    gp_Trsf shift; shift.SetTranslation(delta); return TopLoc_Location(shift);
}
inline TopLoc_Location localCenterLocation(const gp_Vec &center) { return translationLocation(-center); }

template <typename Map, typename Key>
auto &upsertMap(Map &map, const Key &key) {
    if (auto *existing = map.ChangeSeek(key)) { return *existing; }
    return *map.Bound(key, std::remove_pointer_t<decltype(map.ChangeSeek(key))>{});
}

inline ShapeMap mapShapes(const TopoDS_Shape &shape, TopAbs_ShapeEnum type) {
    ShapeMap map;
    TopExp::MapShapes(shape, type, map);
    return map;
}

inline EdgeFaces edgeFaceMap(const TopoDS_Shape &shape) {
    EdgeFaces map;
    TopExp::MapShapesAndUniqueAncestors(shape, TopAbs_EDGE, TopAbs_FACE, map);
    return map;
}

inline int shapeCount(const TopoDS_Shape &shape, TopAbs_ShapeEnum type) { return mapShapes(shape, type).Extent(); }

inline TopoDS_Compound makeCompound(const ShapeMap &shapes) {
    BRep_Builder builder;
    TopoDS_Compound compound;
    builder.MakeCompound(compound);
    for (int index = 1; index <= shapes.Extent(); ++index) { builder.Add(compound, shapes(index)); }
    return compound;
}

inline double surfaceArea(const TopoDS_Shape &shape, double eps = 0) {
    GProp_GProps props;
    if (eps > 0) { BRepGProp::SurfaceProperties(shape, props, eps); } else { BRepGProp::SurfaceProperties(shape, props); }
    return props.Mass();
}

template <typename Op>
bool runBoolean(Op &op, const NCollection_List<TopoDS_Shape> &arguments,
                const NCollection_List<TopoDS_Shape> &tools, bool fillHistory = false) {
    op.SetArguments(arguments); op.SetTools(tools); op.SetNonDestructive(true); op.SetRunParallel(false);
    if (fillHistory) { op.SetToFillHistory(true); }
    op.Build();
    return op.IsDone() && !op.HasErrors();
}

template <typename Op>
bool runBoolean(Op &op, const TopoDS_Shape &argument, const TopoDS_Shape &tool, bool fillHistory = false) {
    NCollection_List<TopoDS_Shape> arguments, tools;
    arguments.Append(argument); tools.Append(tool);
    return runBoolean(op, arguments, tools, fillHistory);
}

class MemoryStreamBuf final : public std::streambuf {
public:
    MemoryStreamBuf(const uint8_t *data, size_t count) {
        auto *begin = const_cast<char *>(reinterpret_cast<const char *>(data));
        setg(begin, begin, begin + count);
    }
protected:
    pos_type seekoff(off_type off, std::ios_base::seekdir dir, std::ios_base::openmode which) override {
        if (!(which & std::ios_base::in)) { return pos_type(off_type(-1)); }
        char *base = dir == std::ios_base::beg ? eback() : (dir == std::ios_base::cur ? gptr() : egptr());
        const auto target = static_cast<off_type>(base - eback()) + off;
        if (target < 0 || target > static_cast<off_type>(egptr() - eback())) { return pos_type(off_type(-1)); }
        setg(eback(), eback() + target, egptr());
        return pos_type(target);
    }
    pos_type seekpos(pos_type pos, std::ios_base::openmode which) override {
        return seekoff(off_type(pos), std::ios_base::beg, which);
    }
};

template <typename Action>
MCGStatus guarded(Action action) noexcept {
    try { return action(); }
    catch (const Standard_Failure &error) { return status(MCG_KERNEL_ERROR, error.what()); }
    catch (const std::exception &error) { return status(MCG_KERNEL_ERROR, error.what()); }
    catch (...) { return status(MCG_KERNEL_ERROR, "Unknown geometry failure"); }
}
}
