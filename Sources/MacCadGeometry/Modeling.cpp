#include "GeometryInternal.h"

#include <BRepAdaptor_Surface.hxx>
#include <BRepAlgoAPI_Cut.hxx>
#include <BRepAlgoAPI_Fuse.hxx>
#include <BRepAlgoAPI_Common.hxx>
#include <BRepBuilderAPI_Transform.hxx>
#include <BRepGProp.hxx>
#include <GProp_GProps.hxx>
#include <BRepBuilderAPI_MakeEdge.hxx>
#include <BRepBuilderAPI_MakeFace.hxx>
#include <BRepBuilderAPI_MakeWire.hxx>
#include <BRepClass_FaceClassifier.hxx>
#include <BRepFilletAPI_MakeFillet.hxx>
#include <BRepFilletAPI_MakeChamfer.hxx>
#include <BRepPrimAPI_MakePrism.hxx>
#include <BRepPrimAPI_MakeRevol.hxx>
#include <BRepTools.hxx>
#include <BRep_Builder.hxx>
#include <BRep_Tool.hxx>
// OCCT 8 exposes the 2D constructors under GC; the GCE2d names are deprecated aliases.
#include <GC_MakeArcOfCircle2d.hxx>
#include <GC_MakeSegment2d.hxx>
#include <Geom2dAPI_InterCurveCurve.hxx>
#include <Geom2d_Circle.hxx>
#include <GeomAPI.hxx>
#include <TopExp.hxx>
#include <TopoDS.hxx>
#include <TopoDS_Edge.hxx>
#include <TopoDS_Face.hxx>
#include <TopoDS_Wire.hxx>
#include <gp_Pln.hxx>
#include <CommonCrypto/CommonDigest.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <iterator>
#include <map>
#include <set>
#include <stdexcept>

using namespace maccad;

namespace {
constexpr double tolerance = 0.00001;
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

struct ProfileCurve {
    occ::handle<Geom2d_Curve> curve;
    gp_Pnt2d first, last;
    std::string key;
    bool circle;
};

struct TaggedEdge { TopoDS_Edge edge; std::string key; };
struct Loop {
    TopoDS_Face region;
    TopoDS_Wire wire;
    std::vector<TaggedEdge> edges;
    std::vector<size_t> curveIndices;
    gp_Pnt2d testPoint;
    std::vector<size_t> containers;
};

bool near(const gp_Pnt2d &left, const gp_Pnt2d &right) { return left.Distance(right) <= tolerance; }

ProfileCurve profileCurve(const MCGCurve &input) {
    occ::handle<Geom2d_Curve> curve;
    switch (input.kind) {
    case MCG_LINE:
        curve = GC_MakeSegment2d(gp_Pnt2d(input.start.x, input.start.y), gp_Pnt2d(input.end.x, input.end.y)).Value();
        break;
    case MCG_CIRCLE:
        curve = new Geom2d_Circle(gp_Ax2d(gp_Pnt2d(input.center.x, input.center.y), gp_Dir2d(1, 0)), input.radius);
        break;
    case MCG_ARC: {
        const auto at = [&](double offset) {
            return gp_Pnt2d(input.center.x + input.radius * std::cos(input.startAngle + offset),
                            input.center.y + input.radius * std::sin(input.startAngle + offset));
        };
        curve = GC_MakeArcOfCircle2d(at(0), at(input.sweep * 0.5), at(input.sweep)).Value();
        break;
    }
    }
    if (curve.IsNull()) { throw std::invalid_argument("Unsupported sketch curve."); }
    return {curve, curve->Value(curve->FirstParameter()), curve->Value(curve->LastParameter()),
            std::string(input.entity, strnlen(input.entity, sizeof(input.entity))), input.kind == MCG_CIRCLE};
}

class ProfileError : public std::runtime_error { using std::runtime_error::runtime_error; };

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
        do {
            const auto &item = curves[current];
            auto edge = BRepBuilderAPI_MakeEdge(GeomAPI::To3d(item.curve, plane)).Edge();
            if (reverse) { edge.Reverse(); }
            TopoDS_Vertex first, last;
            TopExp::Vertices(edge, first, last);
            const BRep_Builder topology;
            if (!first.IsNull()) { topology.UpdateVertex(first, tolerance); }
            if (!last.IsNull() && !last.IsSame(first)) { topology.UpdateVertex(last, tolerance); }
            builder.Add(edge);
            if (!builder.IsDone()) { throw ProfileError("The sketch edges could not be joined into a wire."); }
            loop.edges.push_back({builder.Edge(), item.key});
            loop.curveIndices.push_back(current);
            used[current] = true;
            const auto end = reverse ? item.first : item.last;
            if (item.circle || near(end, loop.testPoint)) { break; }
            size_t next = curves.size();
            for (size_t index = 0; index < curves.size(); ++index) {
                if (used[index] || curves[index].circle) { continue; }
                const bool start = near(end, curves[index].first);
                const bool finish = near(end, curves[index].last);
                if (!start && !finish) { continue; }
                if (next != curves.size()) { throw ProfileError("The sketch profile branches at a joint."); }
                next = index;
                reverse = finish && !start;
            }
            if (next == curves.size()) { throw ProfileError("Close the profile before extruding."); }
            current = next;
        } while (true);
        BRepBuilderAPI_MakeFace face(plane, builder.Wire(), true);
        if (!face.IsDone()) { throw ProfileError("The sketch does not enclose a face."); }
        loop.region = face.Face();
        loop.wire = BRepTools::OuterWire(loop.region);
        loops.push_back(std::move(loop));
    }
    return loops;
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
            Geom2dAPI_InterCurveCurve hit(left.curve, right.curve, tolerance);
            if (hit.NbSegments() > 0) { throw ProfileError("Sketch profile edges overlap."); }
            for (int i = 1; i <= hit.NbPoints(); ++i) {
                const auto p = hit.Point(i);
                const bool atLeft = near(p, left.first) || near(p, left.last);
                const bool atRight = near(p, right.first) || near(p, right.last);
                if (!atLeft || !atRight || !adjacent.count({a, b})) {
                    throw ProfileError("Sketch profile loops cross or touch.");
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

void tag(MCGShape &output, const std::array<ShapeMap, 3> &shapes, const ContributionsByShape &all, bool prism) {
    for (size_t i = 0; i < shapes.size(); ++i) {
        for (int index = 1; index <= shapes[i].Extent(); ++index) {
            const auto &entry = all[i][index];
            const Strings *keys = &entry.generated;
            const char *role = prism ? "lateral" : "generated";
            if (!entry.retained.empty()) {
                keys = &entry.retained;
                role = prism ? "start" : "retained";
            } else if (!entry.modified.empty()) {
                keys = &entry.modified;
                role = prism ? "end" : "modified";
            }
            if (!keys->empty()) {
                output.tags.push_back({shapes[i](index), subshapeKey(prism ? "profile" : "history", role, *keys),
                                       static_cast<uint32_t>(index)});
            }
        }
    }
}

template <typename Sweep>
std::unique_ptr<MCGShape> sweepBody(const std::vector<Loop> &loops, size_t index, const gp_Pln &plane,
                                    Sweep makeSweep, bool caps) {
    const auto &outer = loops[index];
    BRepBuilderAPI_MakeFace builder(plane, outer.wire, true);
    std::vector<TaggedEdge> edges = outer.edges;
    for (const auto &loop : loops) {
        if (loop.containers.size() == outer.containers.size() + 1
            && std::find(loop.containers.begin(), loop.containers.end(), index) != loop.containers.end()) {
            builder.Add(TopoDS::Wire(loop.wire.Reversed()));
            edges.insert(edges.end(), loop.edges.begin(), loop.edges.end());
        }
    }
    auto prism = makeSweep(builder.Face());
    if (!prism.IsDone()) { throw ProfileError("OCCT could not sweep the profile."); }
    auto output = std::make_unique<MCGShape>();
    output->solid = prism.Shape();
    const auto shapes = maps(output->solid);
    auto all = emptyContributions(shapes);
    Strings faceKeys, outerKeys;
    for (const auto &item : outer.edges) { outerKeys.insert(item.key); }
    output->bodyKey = "profile/" + digest(joined(outerKeys, false));
    std::vector<std::pair<TopoDS_Shape, Strings>> vertices;
    for (const auto &item : edges) {
        faceKeys.insert(item.key);
        const Strings source{item.key};
        if (caps) { contribute(all, shapes, prism.FirstShape(item.edge), source, &Contributions::retained); }
        if (caps) { contribute(all, shapes, prism.LastShape(item.edge), source, &Contributions::modified); }
        for (const auto &result : prism.Generated(item.edge)) {
            contribute(all, shapes, result, source, &Contributions::generated);
        }
        TopoDS_Vertex a, b;
        TopExp::Vertices(item.edge, a, b);
        for (const auto &vertex : {a, b}) {
            auto found = std::find_if(vertices.begin(), vertices.end(), [&](const auto &v) { return v.first.IsSame(vertex); });
            if (found == vertices.end()) { vertices.push_back({vertex, source}); }
            else { found->second.insert(item.key); }
        }
    }
    if (caps) { contribute(all, shapes, prism.FirstShape(), faceKeys, &Contributions::retained); }
    if (caps) { contribute(all, shapes, prism.LastShape(), faceKeys, &Contributions::modified); }
    for (const auto &[vertex, keys] : vertices) {
        if (caps) { contribute(all, shapes, prism.FirstShape(vertex), keys, &Contributions::retained); }
        if (caps) { contribute(all, shapes, prism.LastShape(vertex), keys, &Contributions::modified); }
        for (const auto &result : prism.Generated(vertex)) {
            contribute(all, shapes, result, keys, &Contributions::generated);
        }
    }
    tag(*output, shapes, all, true);
    return output;
}

template <typename Operation>
void mapHistory(MCGShape &output, Operation &operation, const std::vector<const MCGShape *> &inputs) {
    const auto shapes = maps(output.solid);
    auto all = emptyContributions(shapes);
    for (const auto *input : inputs) {
        for (const auto &record : input->tags) {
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
    tag(output, shapes, all, false);
}

const TopoDS_Shape *resolve(const MCGShape *shape, TopAbs_ShapeEnum type, const char *key) {
    if (!shape || !key) { return nullptr; }
    const TopoDS_Shape *match = nullptr;
    for (const auto &item : shape->tags) {
        if (item.shape.ShapeType() == type && item.key == key) {
            if (match) { return nullptr; }
            match = &item.shape;
        }
    }
    return match;
}

MCGStatus oneValidSolid(const TopoDS_Shape &shape, MCGProperties &result) {
    const auto check = properties(shape, result);
    if (check.code != MCG_OK) { return check; }
    return result.solidCount == 1 ? status() : status(MCG_INVALID_SHAPE, "The operation must leave one solid.");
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
template <typename SweepForPlane, typename CheckLoop>
MCGStatus sweepProfile(const MCGCurve *curves, size_t count, MCGFrame frame, double start,
                       SweepForPlane sweepForPlane, CheckLoop checkLoop, bool caps, MCGSolids **out) {
    return guarded([&] {
        try {
            const gp_Vec x(frame.x.x, frame.x.y, frame.x.z), y(frame.y.x, frame.y.y, frame.y.z);
            const gp_Dir normal(x.Crossed(y));
            const auto origin = gp_Pnt(frame.origin.x, frame.origin.y, frame.origin.z).Translated(gp_Vec(normal) * start);
            const gp_Pln plane(gp_Ax3(origin, normal, gp_Dir(x)));
            const auto makeSweep = sweepForPlane(plane);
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
            for (size_t i = 0; i < loops.size(); ++i) {
                if (loops[i].containers.size() % 2 != 0) { continue; }
                checkLoop(loops[i]);
                auto body = sweepBody(loops, i, plane, makeSweep, caps);
                MCGProperties measured{};
                const auto check = oneValidSolid(body->solid, measured);
                if (check.code != MCG_OK) { return check; }
                result->shapes.push_back(std::move(body));
            }
            if (result->shapes.empty()) { return status(MCG_INVALID_SHAPE, "The profile did not create any solids."); }
            *out = result.release();
            return status();
        } catch (const ProfileError &error) {
            return status(MCG_INVALID_INPUT, error.what());
        }
    });
}

// Signed distances to the directed axis attain extrema at endpoints and
// at the two points where a circle's radial direction is normal to the axis.
void checkRevolutionLoop(const Loop &loop, const MCGCurve *curves, MCGPoint2 a, gp_Dir2d normal) {
    double low = INFINITY, high = -INFINITY;
    const auto add = [&](double x, double y) {
        const double value = (x - a.x) * normal.X() + (y - a.y) * normal.Y();
        low = std::min(low, value);
        high = std::max(high, value);
    };
    const double normalAngle = std::atan2(normal.Y(), normal.X());
    const double turn = 2 * std::acos(-1.0);
    for (const auto index : loop.curveIndices) {
        const auto &curve = curves[index];
        if (curve.kind == MCG_LINE) {
            add(curve.start.x, curve.start.y);
            add(curve.end.x, curve.end.y);
            continue;
        }
        const auto point = [&](double angle) {
            add(curve.center.x + curve.radius * std::cos(angle),
                curve.center.y + curve.radius * std::sin(angle));
        };
        if (curve.kind == MCG_ARC) {
            point(curve.startAngle);
            point(curve.startAngle + curve.sweep);
        }
        for (double angle : {normalAngle, normalAngle + turn / 2}) {
            const double delta = curve.sweep >= 0 ? angle - curve.startAngle : curve.startAngle - angle;
            const double offset = std::fmod(std::fmod(delta, turn) + turn, turn);
            if (curve.kind == MCG_CIRCLE || offset <= std::abs(curve.sweep)) { point(angle); }
        }
    }
    if (low < -tolerance && high > tolerance) { throw ProfileError("The profile crosses its construction axis."); }
}
}

MCGStatus mcg_extrude(const MCGCurve *curves, size_t count, MCGFrame frame, double start,
                      double distance, MCGSolids **out) {
    if (!out) { return status(MCG_INVALID_INPUT, "A solid output is required."); }
    *out = nullptr;
    if (!curves || count == 0 || !std::isfinite(start) || !std::isfinite(distance)
        || std::abs(distance) < 0.001 || std::abs(distance) > 100000) {
        return status(MCG_INVALID_INPUT, "Extrude needs a closed profile and a valid distance.");
    }
    return sweepProfile(curves, count, frame, start, [distance](const gp_Pln &plane) {
        const auto vector = gp_Vec(plane.Axis().Direction()) * distance;
        return [vector](const TopoDS_Face &face) { return BRepPrimAPI_MakePrism(face, vector); };
    }, [](const Loop &) {}, true, out);
}

MCGStatus mcg_revolve(const MCGCurve *curves, size_t count, MCGFrame frame, MCGPoint2 a, MCGPoint2 b,
                      double angle, MCGSolids **out) {
    if (!out) { return status(MCG_INVALID_INPUT, "A solid output is required."); }
    *out = nullptr;
    const double turn = 2 * std::acos(-1.0);
    const auto dx = b.x - a.x, dy = b.y - a.y;
    if (!curves || count == 0 || !std::isfinite(angle) || std::abs(angle) < 1e-6 || std::abs(angle) > turn
        || !std::isfinite(std::hypot(dx, dy)) || std::hypot(dx, dy) < 0.001) {
        return status(MCG_INVALID_INPUT, "Revolve needs a closed profile, a construction line and a nonzero angle up to 360°.");
    }
    const gp_Dir2d normal(-dy, dx);
    return sweepProfile(curves, count, frame, 0, [=](const gp_Pln &plane) {
        const gp_Vec x(plane.XAxis().Direction()), y(plane.YAxis().Direction());
        const auto origin = plane.Location().Translated(x * a.x + y * a.y);
        const gp_Dir dir((x * dx + y * dy) * (angle < 0 ? -1 : 1));
        const gp_Ax1 axis(origin, dir);
        return [axis, angle](const TopoDS_Face &face) {
            return BRepPrimAPI_MakeRevol(face, axis, std::abs(angle));
        };
    }, [&](const Loop &loop) { checkRevolutionLoop(loop, curves, a, normal); }, std::abs(angle) < turn, out);
}

size_t mcg_solid_count(const MCGSolids *solids) { return solids ? solids->shapes.size() : 0; }
MCGShape *mcg_take_solid(MCGSolids *solids, size_t index) {
    return solids && index < solids->shapes.size() ? solids->shapes[index].release() : nullptr;
}
void mcg_release_solids(MCGSolids *solids) { delete solids; }
const char *mcg_body_key(const MCGShape *shape) { return shape ? shape->bodyKey.c_str() : ""; }

const char *mcg_subshape_key(const MCGShape *shape, MCGSubshape type, uint32_t ordinal) {
    if (!shape || type < MCG_FACE || type > MCG_VERTEX) { return nullptr; }
    const auto shapeType = selectable[type];
    const auto item = std::find_if(shape->tags.begin(), shape->tags.end(), [&](const auto &record) {
        return record.ordinal == ordinal && record.shape.ShapeType() == shapeType;
    });
    return item != shape->tags.end() && resolve(shape, shapeType, item->key.c_str()) ? item->key.c_str() : nullptr;
}

MCGStatus mcg_face_plane(const MCGShape *shape, const char *key, MCGPlane *out) {
    if (!out) { return status(MCG_INVALID_INPUT, "A plane output is required."); }
    return guarded([&] {
        const auto *match = resolve(shape, TopAbs_FACE, key);
        if (!match) { return status(MCG_REFERENCE_ERROR, "The support face is missing or ambiguous."); }
        const auto face = TopoDS::Face(*match);
        const BRepAdaptor_Surface surface(face);
        if (surface.GetType() != GeomAbs_Plane) { return status(MCG_REFERENCE_ERROR, "Sketch support must be planar."); }
        const auto plane = surface.Plane();
        auto direction = plane.Axis().Direction();
        if (face.Orientation() == TopAbs_REVERSED) { direction.Reverse(); }
        *out = {point(plane.Location()), {direction.X(), direction.Y(), direction.Z()}};
        return status();
    });
}

namespace {
template <typename Algorithm>
MCGStatus booleanResult(const MCGShape *target, const MCGShape *const *tools, size_t count, bool join, MCGShape **out) {
    if (!out) { return status(MCG_INVALID_INPUT, "A shape output is required."); }
    *out = nullptr;
    if (!target || !tools || count == 0) { return status(MCG_INVALID_INPUT, "Select a target and a tool."); }
    return guarded([&] {
        NCollection_List<TopoDS_Shape> arguments, profiles;
        arguments.Append(target->solid);
        std::vector<const MCGShape *> inputs{target};
        for (size_t i = 0; i < count; ++i) {
            if (!tools[i]) { return status(MCG_INVALID_INPUT, "The tool is missing."); }
            profiles.Append(tools[i]->solid);
            inputs.push_back(tools[i]);
        }
        const auto build = [&](auto &operation) {
            operation.SetArguments(arguments);
            operation.SetTools(profiles);
            operation.SetNonDestructive(true);
            operation.SetRunParallel(false);
            operation.Build();
            return operation.IsDone() && !operation.HasErrors();
        };
        MCGProperties before{}, after{};
        auto check = oneValidSolid(target->solid, before);
        if (check.code != MCG_OK) { return check; }
        const double minimum = std::max(0.000001, before.volume * 1e-9);
        if (join) {
            BRepAlgoAPI_Common common;
            if (!build(common)) { return status(MCG_KERNEL_ERROR, "OCCT could not compute the overlap."); }
            GProp_GProps overlap;
            BRepGProp::VolumeProperties(common.Shape(), overlap);
            if (!std::isfinite(overlap.Mass()) || overlap.Mass() <= minimum) {
                return status(MCG_INVALID_SHAPE, "Join requires a measurable overlap with the target.");
            }
        }
        Algorithm operation;
        if (!build(operation)) { return status(MCG_KERNEL_ERROR, "OCCT could not combine the solids."); }
        check = oneValidSolid(operation.Shape(), after);
        if (check.code != MCG_OK) { return check; }
        if (!join && before.volume - after.volume <= minimum) {
            return status(MCG_INVALID_SHAPE, "The cut does not remove a measurable volume.");
        }
        auto result = std::make_unique<MCGShape>();
        result->solid = soleSolid(operation.Shape());
        result->bodyKey = target->bodyKey;
        mapHistory(*result, operation, inputs);
        *out = result.release();
        return status();
    });
}

}

MCGStatus mcg_cut(const MCGShape *target, const MCGShape *const *tools, size_t count, MCGShape **out) {
    return booleanResult<BRepAlgoAPI_Cut>(target, tools, count, false, out);
}

MCGStatus mcg_join(const MCGShape *target, const MCGShape *const *tools, size_t count, MCGShape **out) {
    return booleanResult<BRepAlgoAPI_Fuse>(target, tools, count, true, out);
}

namespace {
template <typename Algorithm>
MCGStatus finishEdges(const MCGShape *target, const char *const *edges, size_t count, double radius, MCGShape **out) {
    if (!out) { return status(MCG_INVALID_INPUT, "A shape output is required."); }
    *out = nullptr;
    if (!target || !edges || count == 0 || !std::isfinite(radius) || radius < 0.001 || radius > 100000) {
        return status(MCG_INVALID_INPUT, "Select edges and enter a positive radius or distance.");
    }
    return guarded([&] {
        Algorithm fillet(target->solid);
        for (size_t i = 0; i < count; ++i) {
            const auto *edge = resolve(target, TopAbs_EDGE, edges[i]);
            if (!edge) { return status(MCG_REFERENCE_ERROR, "A selected edge is missing or ambiguous."); }
            fillet.Add(radius, TopoDS::Edge(*edge));
        }
        fillet.Build();
        if (!fillet.IsDone()) { return status(MCG_INVALID_SHAPE, "The selected edges cannot use this radius or distance."); }
        MCGProperties measured{};
        const auto check = oneValidSolid(fillet.Shape(), measured);
        if (check.code != MCG_OK) { return check; }
        auto result = std::make_unique<MCGShape>();
        result->solid = soleSolid(fillet.Shape());
        result->bodyKey = target->bodyKey;
        mapHistory(*result, fillet, {target});
        *out = result.release();
        return status();
    });
}
}

MCGStatus mcg_fillet(const MCGShape *target, const char *const *edges, size_t count, double radius, MCGShape **out) {
    return finishEdges<BRepFilletAPI_MakeFillet>(target, edges, count, radius, out);
}

MCGStatus mcg_chamfer(const MCGShape *target, const char *const *edges, size_t count, double distance, MCGShape **out) {
    return finishEdges<BRepFilletAPI_MakeChamfer>(target, edges, count, distance, out);
}

MCGStatus mcg_transform(const MCGShape *target, MCGPoint rotation, MCGPoint translation, MCGShape **out) {
    if (!out) { return status(MCG_INVALID_INPUT, "A shape output is required."); }
    *out = nullptr;
    const std::array<double, 6> values{rotation.x, rotation.y, rotation.z, translation.x, translation.y, translation.z};
    if (!target || !std::all_of(values.begin(), values.end(), [](double value) { return std::isfinite(value); })) {
        return status(MCG_INVALID_INPUT, "Select a body and enter finite rotation and translation values.");
    }
    return guarded([&] {
        gp_Trsf x, y, z;
        x.SetRotation(gp_Ax1(gp_Pnt(), gp_Dir(1, 0, 0)), rotation.x);
        y.SetRotation(gp_Ax1(gp_Pnt(), gp_Dir(0, 1, 0)), rotation.y);
        z.SetRotation(gp_Ax1(gp_Pnt(), gp_Dir(0, 0, 1)), rotation.z);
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
        *out = result.release();
        return status();
    });
}

MCGStatus mcg_measure(const MCGShape *shape, MCGSubshape kind, const char *key, double *value, MCGPoint *position) {
    return guarded([&] {
        const TopAbs_ShapeEnum type = kind == MCG_FACE ? TopAbs_FACE : kind == MCG_EDGE ? TopAbs_EDGE : TopAbs_VERTEX;
        const auto *subshape = resolve(shape, type, key);
        if (!subshape) { return status(MCG_REFERENCE_ERROR, "The selection is missing or ambiguous."); }
        if (type == TopAbs_VERTEX) {
            if (!position) { return status(MCG_INVALID_INPUT, "A point output is required."); }
            const auto point = BRep_Tool::Pnt(TopoDS::Vertex(*subshape));
            *position = {point.X(), point.Y(), point.Z()};
        } else {
            if (!value) { return status(MCG_INVALID_INPUT, "A value output is required."); }
            GProp_GProps properties;
            if (type == TopAbs_FACE) { BRepGProp::SurfaceProperties(*subshape, properties); }
            else { BRepGProp::LinearProperties(*subshape, properties); }
            *value = properties.Mass();
            if (!std::isfinite(*value)) { return status(MCG_INVALID_SHAPE, "The measurement is not finite."); }
        }
        return status();
    });
}
