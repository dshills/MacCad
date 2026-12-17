#include "GeometryInternal.h"

#include <BRepBuilderAPI_MakeEdge.hxx>
#include <BRepBuilderAPI_MakeFace.hxx>
#include <BRepBuilderAPI_MakeSolid.hxx>
#include <BRepBuilderAPI_MakeWire.hxx>
#include <BRepBuilderAPI_Sewing.hxx>
#include <BRepFill.hxx>
#include <BRepLib.hxx>
#include <GC_MakeSegment2d.hxx>
#include <Geom_CylindricalSurface.hxx>
#include <TopoDS.hxx>
#include <TopoDS_Face.hxx>
#include <TopoDS_Wire.hxx>

namespace maccad {
namespace {
struct Contour {
    std::vector<gp_Pnt2d> uv;
    double area = 0;
    int level = 0;
    bool contains(const gp_Pnt2d &p) const {
        bool inside = false;
        auto a = uv.back();
        for (const auto &b : uv) {
            if ((a.Y() > p.Y()) != (b.Y() > p.Y())
                && p.X() < a.X() + (b.X() - a.X()) * (p.Y() - a.Y()) / (b.Y() - a.Y())) { inside = !inside; }
            a = b;
        }
        return inside;
    }
};

// Keep both caps on exact cylinders. Straight developed lines become axial
// segments, circular arcs or helices. The ruled flanks join matching edges.
TopoDS_Shape island(const gp_Ax3 &frame, double r, double depth,
                    const std::vector<const Contour *> &rings) {
    BRepBuilderAPI_Sewing sewing(1e-6);
    const double low = std::min(r, r + depth), high = std::max(r, r + depth);
    std::vector<TopoDS_Edge> first;
    for (int layer = 0; layer < 2; ++layer) {
        const auto surface = new Geom_CylindricalSurface(frame, layer ? high : low);
        BRepBuilderAPI_MakeFace cap;
        cap.Init(surface, false, 1e-7);
        size_t index = 0;
        for (const auto *ring : rings) {
            BRepBuilderAPI_MakeWire wire;
            auto a = ring->uv.back();
            for (const auto &b : ring->uv) {
                BRepBuilderAPI_MakeEdge segment(GC_MakeSegment2d(a, b).Value(), surface);
                if (!segment.IsDone() || !BRepLib::BuildCurve3d(segment.Edge(), 1e-8, GeomAbs_C2, 12, 256)) { return {}; }
                wire.Add(segment.Edge());
                if (!wire.IsDone()) { return {}; }
                if (layer) { sewing.Add(BRepFill::Face(first[index++], segment.Edge())); }
                else { first.push_back(segment.Edge()); }
                a = b;
            }
            cap.Add(wire.Wire());
        }
        if (!cap.IsDone()) { return {}; }
        if (layer) { sewing.Add(cap.Face()); }
        else { sewing.Add(cap.Face().Reversed()); }
    }
    sewing.Perform();
    if (sewing.SewedShape().IsNull() || sewing.NbFreeEdges() || sewing.NbMultipleEdges() || sewing.NbDeletedFaces()) { return {}; }
    const auto shells = mapShapes(sewing.SewedShape(), TopAbs_SHELL);
    if (shells.Extent() != 1) { return {}; }
    auto solid = BRepBuilderAPI_MakeSolid(TopoDS::Shell(shells(1))).Solid();
    if (!BRepLib::OrientClosedSolid(solid)) { return {}; }
    return solid;
}
}

MCGStatus wrapTools(gp_Ax3 frame, double radius, double length, const MCGPoint2 *points, size_t count,
                    const uint32_t *lengths, size_t loopCount, double angle, double offset, double rotation,
                    double depth, ShapeMap &solids, double &volume) {
    const auto invalid = status(MCG_INVALID_INPUT, "Use simple closed outlines with distinct corners and no touching or crossing edges.");
    if (!points || !lengths || count > 1024 || !loopCount || loopCount > 128
        || !(std::abs(angle) <= 360 && std::abs(rotation) <= 360 && std::abs(offset) <= kEnvelopeLimit
             && std::abs(depth) >= 0.001 && std::abs(depth) <= 1000 && radius + depth > 0.001)) { return invalid; }
    const double c = std::cos(rotation * kPi / 180), s = std::sin(rotation * kPi / 180);
    frame.Rotate(frame.Axis(), angle * kPi / 180);
    double left = INFINITY, right = -INFINITY;
    std::vector<Contour> loops(loopCount);
    size_t cursor = 0;
    for (size_t i = 0; i < loopCount; ++i) {
        auto &ring = loops[i];
        if (lengths[i] < 3 || lengths[i] > count - cursor) { return invalid; }
        // Long, thin helical flanks can dominate OCCT's solid checks. Bisect
        // those edges in developed space so both caps retain the same helix.
        const auto splitIfSlender = [&](double u, double v) {
            const auto &a = ring.uv.back();
            if (std::abs(v - a.Y()) > 8 * std::abs(depth) && std::abs(u - a.X()) * radius > 1e-5) {
                ring.uv.emplace_back(0.5 * (a.X() + u), 0.5 * (a.Y() + v));
            }
        };
        for (size_t j = 0; j < lengths[i]; ++j) {
            const auto p = points[cursor++];
            const double u = (c * p.x - s * p.y) / radius, v = offset + s * p.x + c * p.y;
            if (!(std::abs(p.x) <= kEnvelopeLimit && std::abs(p.y) <= kEnvelopeLimit)) { return invalid; }
            if (std::abs(v) + 1e-5 >= length * 0.5) {
                return status(MCG_INVALID_INPUT, "Keep the complete outline between the cylinder rims. Reduce height or adjust the axial offset.");
            }
            left = std::min(left, u);
            right = std::max(right, u);
            if (j) { splitIfSlender(u, v); }
            ring.uv.emplace_back(u, v);
        }
        splitIfSlender(ring.uv.front().X(), ring.uv.front().Y());
        auto a = ring.uv.back();
        for (const auto &b : ring.uv) {
            if (std::hypot((b.X() - a.X()) * radius, b.Y() - a.Y()) < 1e-5) { return invalid; }
            ring.area += 0.5 * (a.X() * b.Y() - b.X() * a.Y());
            a = b;
        }
        if (std::abs(ring.area) * radius < 1e-7) { return invalid; }
    }
    if (cursor != count) { return invalid; }
    if (right - left >= kTwoPi - 1e-6) { return status(MCG_INVALID_INPUT, "The outline must be narrower than one full circumference."); }
    // Position the UV seam away from the inscription while preserving its angle.
    frame.Rotate(frame.Axis(), left - 0.5 * (kTwoPi - right + left));
    const double shift = 0.5 * (kTwoPi - right - left);
    for (auto &ring : loops) { for (auto &p : ring.uv) { p.SetX(p.X() + shift); } }
    volume = 0;
    for (auto &ring : loops) {
        for (const auto &other : loops) { if (&ring != &other && other.contains(ring.uv.front())) { ++ring.level; } }
        if ((ring.area < 0) != (ring.level % 2 == 1)) {
            std::reverse(ring.uv.begin(), ring.uv.end());
            ring.area = -ring.area;
        }
        volume += ring.area * depth * (radius + 0.5 * depth);
    }
    for (const auto &outer : loops) {
        if (outer.level % 2) { continue; }
        std::vector<const Contour *> rings{&outer};
        for (const auto &hole : loops) {
            if (hole.level == outer.level + 1 && outer.contains(hole.uv.front())) { rings.push_back(&hole); }
        }
        const auto solid = island(frame, radius, depth, rings);
        if (solid.IsNull()) { return invalid; }
        solids.Add(solid);
    }
    return solids.IsEmpty() ? invalid : status();
}
}
