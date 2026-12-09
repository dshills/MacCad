#include "GeometryInternal.h"

#include <BRepAdaptor_Curve.hxx>
#include <BRepAdaptor_Surface.hxx>
#include <BRepAlgoAPI_Cut.hxx>
#include <BRepAlgoAPI_Fuse.hxx>
#include <BRepAlgoAPI_Common.hxx>
#include <BRepAlgoAPI_Section.hxx>
#include <BRepBndLib.hxx>
#include <BRepBuilderAPI_Copy.hxx>
#include <BRepBuilderAPI_Transform.hxx>
#include <BRepGProp.hxx>
#include <GProp_GProps.hxx>
#include <BRepBuilderAPI_MakeEdge.hxx>
#include <BRepBuilderAPI_MakeFace.hxx>
#include <BRepBuilderAPI_MakeSolid.hxx>
#include <BRepBuilderAPI_MakeVertex.hxx>
#include <BRepBuilderAPI_MakeWire.hxx>
#include <BRepClass_FaceClassifier.hxx>
#include <BRepClass3d.hxx>
#include <BRepClass3d_SolidClassifier.hxx>
#include <BRepExtrema_DistShapeShape.hxx>
#include <BRepFilletAPI_MakeFillet.hxx>
#include <BRepFilletAPI_MakeChamfer.hxx>
#include <BRepPrimAPI_MakePrism.hxx>
#include <BRepPrimAPI_MakeRevol.hxx>
#include <BRepTools.hxx>
#include <BRep_Builder.hxx>
#include <BRep_Tool.hxx>
#include <GC_MakeSegment2d.hxx>
#include <Geom2dAPI_InterCurveCurve.hxx>
#include <Geom2d_Circle.hxx>
#include <Geom2d_TrimmedCurve.hxx>
#include <GeomAPI.hxx>
#include <IntAna2d_AnaIntersection.hxx>
#include <NCollection_DataMap.hxx>
#include <Precision.hxx>
#include <TopExp.hxx>
#include <TopExp_Explorer.hxx>
#include <TopoDS.hxx>
#include <TopoDS_Edge.hxx>
#include <TopoDS_Face.hxx>
#include <TopoDS_Shell.hxx>
#include <TopoDS_Wire.hxx>
#include <TopLoc_Location.hxx>
#include <gp_Circ2d.hxx>
#include <gp_Elips.hxx>
#include <gp_Pln.hxx>
#include <math_Function.hxx>
#include <math_KronrodSingleIntegration.hxx>
#include <CommonCrypto/CommonDigest.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>
#include <iterator>
#include <limits>
#include <map>
#include <optional>
#include <set>
#include <stdexcept>
#include <tuple>
#include <type_traits>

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

    bool isFullCircle() const { return circular && circular->span == fullCircle; }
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
    }
    if (curve.IsNull()) { throw std::invalid_argument("Unsupported sketch curve."); }
    return {curve, curve->Value(curve->FirstParameter()), curve->Value(curve->LastParameter()),
            std::string(input.entity, strnlen(input.entity, sizeof(input.entity))), circular};
}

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
            if (neighbors && left.circular.has_value() != right.circular.has_value()) {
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

template <typename Sweep>
std::unique_ptr<MCGShape> sweepBody(const std::vector<Loop> &loops, size_t index, const gp_Pln &plane,
                                    Sweep makeSweep, bool caps, bool recoverRevolveFaces = false,
                                    TopoDS_Face *section = nullptr) {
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
    output->solid = prism.Shape();
    const auto shapes = maps(output->solid);
    auto all = emptyContributions(shapes);
    Strings faceKeys, outerKeys;
    for (const auto &item : outer.edges) { outerKeys.insert(item.key); }
    output->bodyKey = "profile/" + digest(joined(outerKeys, false));
    std::vector<TaggedVertex> vertices;
    for (const auto &item : edges) {
        faceKeys.insert(item.key);
        const Strings source{item.key};
        if (caps) { contribute(all, shapes, prism.FirstShape(item.edge), source, &Contributions::retained); }
        if (caps) { contribute(all, shapes, prism.LastShape(item.edge), source, &Contributions::modified); }
        const auto &generated = prism.Generated(item.edge);
        for (const auto &result : generated) {
            contribute(all, shapes, result, source, &Contributions::generated);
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
    const auto startFace = caps ? prism.FirstShape() : TopoDS_Shape{};
    const auto endFace = caps ? prism.LastShape() : TopoDS_Shape{};
    contribute(all, shapes, startFace, faceKeys, &Contributions::retained);
    contribute(all, shapes, endFace, faceKeys, &Contributions::modified);
    const auto nameVertices = [&](ContributionsByShape &names, Strings TaggedVertex::*sources) {
        for (const auto &source : vertices) {
            const auto &keys = source.*sources;
            if (caps) { contribute(names, shapes, prism.FirstShape(source.vertex), keys, &Contributions::retained); }
            if (caps) { contribute(names, shapes, prism.LastShape(source.vertex), keys, &Contributions::modified); }
            for (const auto &result : prism.Generated(source.vertex)) {
                contribute(names, shapes, result, keys, &Contributions::generated);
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
    return match;
}

const std::vector<ShapeTag> &preferredTags(const MCGShape &shape) {
    return shape.stableTags.empty() ? shape.tags : shape.stableTags;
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
    constexpr bool isBoolean = std::is_same_v<Operation, BRepAlgoAPI_Cut> || std::is_same_v<Operation, BRepAlgoAPI_Fuse>;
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

template <typename SweepForPlane, typename CheckLoop>
MCGStatus sweepProfile(const MCGCurve *curves, size_t count, MCGFrame frame, double start,
                       SweepForPlane sweepForPlane, CheckLoop checkLoop, bool caps, MCGSolids **out,
                       double coordinateLimit = 100000, bool recoverRevolveFaces = false,
                       const std::optional<gp_Ax2d> &overlapAxis = std::nullopt,
                       bool trackCutSides = false) {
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
                auto body = sweepBody(loops, i, plane, makeSweep, caps, recoverRevolveFaces, reflection ? &section : nullptr);
                MCGProperties measured{};
                const auto check = oneValidSolid(body->solid, measured, coordinateLimit);
                if (check.code != MCG_OK) { return check; }
                if (trackCutSides) {
                    if (const auto center = concentricCenter(loops, i, analytic)) {
                        body->roundExtrusion = MCGShape::RoundExtrusion{*center, frame};
                    }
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

// Signed distances to the directed axis attain extrema at endpoints and
// at the two points where a circle's radial direction is normal to the axis.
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
        mode == MCG_SWEEP_CUT || mode == MCG_SWEEP_THROUGH_CUT);
}

MCGStatus mcg_revolve(const MCGCurve *curves, size_t count, MCGFrame frame, MCGPoint2 a, MCGPoint2 b,
                      double angle, MCGSweepMode mode, MCGSolids **out) {
    if (!out) { return status(MCG_INVALID_INPUT, "A solid output is required."); }
    *out = nullptr;
    const double turn = 2 * std::acos(-1.0);
    const auto dx = b.x - a.x, dy = b.y - a.y;
    if (!curves || !count) { return status(MCG_MISSING_INPUT, "Select a profile to revolve.", MCG_INPUT_PROFILE); }
    const double span = std::hypot(dx, dy);
    const auto spacing = [](double first, double last) {
        const double endpoint = std::max(std::abs(first), std::abs(last));
        return std::nextafter(endpoint, std::numeric_limits<double>::infinity()) - endpoint;
    };
    // The shortest authored line may round down when its endpoints are stored
    // far from the sketch origin. Match the sketch validator at that boundary.
    if (!std::isfinite(span) || span <= 0 ||
        (span < 0.001 && span + 2 * (std::abs(dx / span) * spacing(a.x, b.x)
                                   + std::abs(dy / span) * spacing(a.y, b.y)) < 0.001)) {
        return status(MCG_INVALID_INPUT, "Select a valid construction line for the axis.", MCG_INPUT_AXIS);
    }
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

MCGStatus mcg_make_hole_tool(MCGFrame frame, MCGHoleTool hole, const char *seed, MCGShape **out) {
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
        profile.push_back({{radius, hole.length}, "bottom"});
        profile.push_back({{0, hole.length}, "axis"});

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
    return shape ? shape->referenceAliases.size() : 0;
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
        return status();
    });
}

MCGStatus mcg_face_plane(const MCGShape *shape, const char *key, MCGPlane *out) {
    if (!out) { return status(MCG_INVALID_INPUT, "A plane output is required."); }
    return guarded([&] {
        const auto *match = resolve(shape, TopAbs_FACE, key);
        if (!match) { return status(MCG_REFERENCE_ERROR, "The support face is missing or ambiguous.", MCG_INPUT_SUPPORT); }
        gp_Pln plane;
        if (!supportPlane(TopoDS::Face(*match), plane)) {
            return status(MCG_REFERENCE_ERROR, "The support face must be planar.", MCG_INPUT_SUPPORT);
        }
        const auto &direction = plane.Axis().Direction();
        *out = {point(plane.Location()), {direction.X(), direction.Y(), direction.Z()}};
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
    for (auto *tags : {&shape.tags, &shape.stableTags, &shape.referenceAliases}) {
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

template <typename Algorithm>
MCGStatus booleanResult(const MCGShape *target, const MCGShape *const *tools, size_t count, bool join, MCGShape **out,
                        const CutPositionInputs *pattern = nullptr) {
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
        const double minimum = std::max(0.000001, before.volume * 1e-9);
        const auto attempt = [&](const std::vector<const MCGShape *> &placedInputs, const TopLoc_Location &toWorld) {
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
                if (join) {
                    BRepAlgoAPI_Common common;
                    if (!build(common)) { return status(MCG_KERNEL_ERROR, "OCCT could not compute the overlap."); }
                    GProp_GProps overlap;
                    BRepGProp::VolumeProperties(common.Shape(), overlap);
                    if (!std::isfinite(overlap.Mass()) || overlap.Mass() <= minimum) {
                        return status(MCG_NO_MATERIAL_EFFECT, "Join requires a measurable overlap with the target.");
                    }
                }
                Algorithm operation;
                if (!build(operation)) { return status(MCG_KERNEL_ERROR, "OCCT could not combine the solids."); }
                MCGProperties after{};
                const auto resultCheck = oneValidSolid(operation.Shape().Moved(toWorld), after);
                if (resultCheck.code != MCG_OK) { return resultCheck; }
                if (!join) {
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
                if constexpr (std::is_same_v<Algorithm, BRepAlgoAPI_Cut>) {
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

        const auto worldResult = attempt(inputs, {});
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
        const auto localResult = attempt(localInputs, toLocal.Inverted());
        return localResult.code == MCG_OK ? localResult : worldResult;
    });
}

}

MCGStatus mcg_cut(const MCGShape *target, const MCGShape *const *tools, size_t count, MCGShape **out) {
    return booleanResult<BRepAlgoAPI_Cut>(target, tools, count, false, out);
}

namespace {
constexpr uint32_t maximumPatternPositions = 100;
constexpr size_t maximumPatternTools = 256;

std::string circularPositionKey(uint32_t position) { return "circular:" + std::to_string(position); }

struct CutterPlacement {
    TopLoc_Location location;
    std::string key;
};

bool sameSketchFrame(const MCGFrame &frame, const MCGFrame &other) {
    const auto samePoint = [](MCGPoint a, MCGPoint b) { return a.x == b.x && a.y == b.y && a.z == b.z; };
    return samePoint(frame.origin, other.origin) && samePoint(frame.x, other.x) && samePoint(frame.y, other.y);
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

template <typename Place>
MCGStatus cutPattern(const MCGShape *target, const MCGShape *const *tools, size_t count,
                     uint32_t positions, Place place, MCGShape **out, const MCGCutCircle *circle = nullptr) {
    if (!target) { return status(MCG_MISSING_INPUT, "Select a target body.", MCG_INPUT_TARGET); }
    if (!tools || !count) { return status(MCG_MISSING_INPUT, "Select a profile for the cut.", MCG_INPUT_PROFILE); }
    if (positions < 2 || positions > maximumPatternPositions || count > maximumPatternTools / positions) {
        return status(MCG_INVALID_INPUT, "Reduce the pattern to at most 100 positions and 256 cut profiles.");
    }

    std::vector<bool> coincides(count);
    std::vector<const MCGShape *> coincident;
    for (size_t seed = 0; seed < count; ++seed) {
        if (!tools[seed]) { return status(MCG_MISSING_INPUT, "A seed profile is missing.", MCG_INPUT_PROFILE); }
        const auto &round = tools[seed]->roundExtrusion;
        if (circle && round && sameSketchFrame(round->frame, circle->sketchFrame)
            && round->center.x == circle->sketchCenter.x && round->center.y == circle->sketchCenter.y) {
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
            const auto placement = position == 0 ? CutterPlacement{} : place(position);
            for (size_t seed = 0; seed < count; ++seed) {
                if (position != 0 && coincides[seed]) { continue; }
                cutterPositions.push_back(coincides[seed] ? positions : position);
                const auto *seam = !seams.empty() && seams[seed] ? &*seams[seed] : nullptr;
                if (position == 0 && !seam) {
                    cutterPointers.push_back(tools[seed]);
                    continue;
                }
                const auto &source = *tools[seed];
                const auto location = seam ? seam->placedAt(placement.location) : placement.location;
                MCGShape copy{source.solid.Moved(location)};
                copy.cutSideFaces = source.cutSideFaces;
                const auto placeTags = [&](const std::vector<ShapeTag> &tags, std::vector<ShapeTag> &result) {
                    result.reserve(tags.size());
                    for (const auto &tag : tags) {
                        auto key = position == 0 ? tag.key : subshapeKey("pattern", "position", {tag.key, placement.key});
                        result.push_back({tag.shape.Moved(location), std::move(key), tag.ordinal});
                    }
                };
                // Keep legacy ancestry and endpoint-specific ancestry separate for every copy.
                placeTags(source.tags, copy.tags);
                placeTags(source.stableTags, copy.stableTags);
                placed.push_back(std::move(copy));
                cutterPointers.push_back(&placed.back());
            }
        }
        std::vector<size_t> redundant;
        StockDescendants originalHistory;
        const bool holePattern = count == 1 && tools[0]->holeAxisFrame.has_value();
        const CutPositionInputs evidence{positions, cutterPositions, holePattern ? &redundant : nullptr,
                                         holePattern ? &originalHistory : nullptr};
        MCGShape *initial = nullptr;
        const auto report = booleanResult<BRepAlgoAPI_Cut>(target, cutterPointers.data(), cutterPointers.size(), false, &initial,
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
            const auto filteredReport = booleanResult<BRepAlgoAPI_Cut>(target, effectiveCutters.data(), effectiveCutters.size(), false,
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
        *out = result.release();
    }
    return report;
}
}

MCGStatus mcg_cut_grid(const MCGShape *target, const MCGShape *const *tools,
                       size_t count, MCGCutGrid grid, MCGShape **out) {
    if (!out) { return status(MCG_INVALID_INPUT, "A shape output is required."); }
    *out = nullptr;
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
        return cutPattern(target, tools, count, grid.columns * grid.rows, [&](uint32_t position) {
            const uint32_t x = position % grid.columns;
            const uint32_t y = position / grid.columns;
            gp_Trsf transform;
            transform.SetTranslation(column * x + row * y);
            return CutterPlacement{TopLoc_Location(transform), std::to_string(x) + ":" + std::to_string(y)};
        }, out);
    });
}

MCGStatus mcg_cut_circle(const MCGShape *target, const MCGShape *const *tools,
                         size_t count, MCGCutCircle circle, MCGShape **out) {
    if (!out) { return status(MCG_INVALID_INPUT, "A shape output is required."); }
    *out = nullptr;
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
        return cutPattern(target, tools, count, circle.positions, [&](uint32_t position) {
            gp_Trsf transform;
            const double angle = !fullTurn && position == circle.positions - 1 ? circle.sweep : step * position;
            transform.SetRotation(axis, angle);
            return CutterPlacement{TopLoc_Location(transform), circularPositionKey(position)};
        }, out, &circle);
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
    return booleanResult<BRepAlgoAPI_Fuse>(target, tools, count, true, out);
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

template <typename Algorithm>
MCGStatus finishEdges(const MCGShape *target, const char *const *edges, size_t count, double radius,
                      bool explicitTangentEdges, MCGShape **out) {
    if (!out) { return status(MCG_INVALID_INPUT, "A shape output is required."); }
    *out = nullptr;
    if (!target) { return status(MCG_MISSING_INPUT, "Select a target body.", MCG_INPUT_TARGET); }
    if (!edges || !count) { return status(MCG_MISSING_INPUT, "Select one or more edges.", MCG_INPUT_EDGES); }
    if (!std::isfinite(radius) || radius < 0.001 || radius > 100000) {
        return status(MCG_INVALID_INPUT, "Enter a radius or distance between 0.001 and 100,000 mm.", MCG_INPUT_AMOUNT);
    }
    return guarded([&] {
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
            fillet.Add(radius, selected);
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
        for (size_t i = 0; i < contours.size(); ++i) {
            const int contour = contours[i];
            if (!checkedContours.insert(contour).second) { continue; }
            for (int member = 1; member <= fillet.NbEdges(contour); ++member) {
                if (!selection.Contains(fillet.Edge(contour, member))) {
                    return status(MCG_UNSUPPORTED_TOPOLOGY, "Select all tangent edges in this contour.", MCG_INPUT_EDGES, i + 1);
                }
            }
        }
        fillet.Build();
        if (!fillet.IsDone()) {
            return status(MCG_INVALID_SHAPE, "The selected edges cannot use this radius or distance.", MCG_INPUT_AMOUNT);
        }
        MCGProperties measured{};
        const auto check = oneValidSolid(fillet.Shape(), measured);
        if (check.code != MCG_OK) { return check; }
        auto result = std::make_unique<MCGShape>();
        result->solid = soleSolid(fillet.Shape());
        const auto cavities = validateFinishCavities(result->solid);
        if (cavities.code != MCG_OK) { return cavities; }
        result->bodyKey = target->bodyKey;
        mapHistory(*result, fillet, {target});
        if constexpr (std::is_same_v<Algorithm, BRepFilletAPI_MakeFillet>) {
            ShapeMap faces;
            TopExp::MapShapes(result->solid, TopAbs_FACE, faces);
            std::set<uint32_t> blends;
            for (int surface = 1; surface <= fillet.NbSurfaces(); ++surface) {
                for (const auto &face : fillet.NewFaces(surface)) {
                    const int ordinal = faces.FindIndex(face);
                    if (ordinal > 0 && BRepAdaptor_Surface(TopoDS::Face(face)).GetType() != GeomAbs_Plane) {
                        blends.insert(static_cast<uint32_t>(ordinal));
                    }
                }
            }
            result->filletFaceKeys.assign(blends.begin(), blends.end());
        }
        *out = result.release();
        return status();
    });
}
}

MCGStatus mcg_fillet(const MCGShape *target, const char *const *edges, size_t count, double radius,
                     int32_t explicitTangentEdges, MCGShape **out) {
    return finishEdges<BRepFilletAPI_MakeFillet>(target, edges, count, radius, explicitTangentEdges != 0, out);
}

MCGStatus mcg_chamfer(const MCGShape *target, const char *const *edges, size_t count, double distance,
                      int32_t explicitTangentEdges, MCGShape **out) {
    return finishEdges<BRepFilletAPI_MakeChamfer>(target, edges, count, distance, explicitTangentEdges != 0, out);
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
        BRepBuilderAPI_Transform operation(target->solid, transform, true);
        if (!operation.IsDone()) { return status(MCG_KERNEL_ERROR, "OCCT could not move the body."); }
        MCGProperties measured{};
        const auto check = oneValidSolid(operation.Shape(), measured);
        if (check.code != MCG_OK) { return check; }
        auto result = std::make_unique<MCGShape>();
        result->solid = soleSolid(operation.Shape());
        result->bodyKey = target->bodyKey;
        mapHistory(*result, operation, {target});
        if (!target->filletFaceKeys.empty()) {
            ShapeMap originalFaces, movedFaces;
            TopExp::MapShapes(target->solid, TopAbs_FACE, originalFaces);
            TopExp::MapShapes(result->solid, TopAbs_FACE, movedFaces);
            for (const auto face : target->filletFaceKeys) {
                const auto mapped = movedFaces.FindIndex(operation.ModifiedShape(originalFaces(static_cast<int>(face))));
                if (mapped) { result->filletFaceKeys.push_back(static_cast<uint32_t>(mapped)); }
            }
        }
        *out = result.release();
        return status();
    });
}

namespace {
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
        const TopoDS_Shape *subshape = nullptr;
        ShapeMap shapes;
        if (key && *key) {
            subshape = resolve(shape, type, key);
        } else if (meshOrdinal > 0) {
            TopExp::MapShapes(shape->solid, type, shapes);
            if (meshOrdinal <= static_cast<uint32_t>(shapes.Extent())) {
                subshape = &shapes(static_cast<int>(meshOrdinal));
            }
        }
        if (!subshape) { return status(MCG_REFERENCE_ERROR, "The selection is missing or ambiguous."); }
        if (type == TopAbs_VERTEX) {
            if (!position) { return status(MCG_INVALID_INPUT, "A point output is required."); }
            const auto point = BRep_Tool::Pnt(TopoDS::Vertex(*subshape));
            *position = {point.X(), point.Y(), point.Z()};
        } else {
            if (!value) { return status(MCG_INVALID_INPUT, "A value output is required."); }
            if (type == TopAbs_EDGE) {
                const auto edge = TopoDS::Edge(*subshape);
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
            if (type == TopAbs_FACE) { BRepGProp::SurfaceProperties(*subshape, properties, 1e-12); }
            else { BRepGProp::LinearProperties(*subshape, properties); }
            *value = properties.Mass();
            if (!std::isfinite(*value)) { return status(MCG_INVALID_SHAPE, "The measurement is not finite."); }
            if (position) { *position = point(properties.CentreOfMass()); }
        }
        return status();
    });
}
