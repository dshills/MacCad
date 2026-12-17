#include "GeometryInternal.h"

#include <BRepAdaptor_Curve.hxx>
#include <BRepAdaptor_Surface.hxx>
#include <BRepBuilderAPI_MakeEdge.hxx>
#include <BRepBuilderAPI_MakeFace.hxx>
#include <BRepBuilderAPI_MakeSolid.hxx>
#include <BRepBuilderAPI_MakeWire.hxx>
#include <BRepBuilderAPI_Sewing.hxx>
#include <BRepFill.hxx>
#include <BRepLib.hxx>
#include <GC_MakeSegment2d.hxx>
#include <Geom_ConicalSurface.hxx>
#include <Geom_CylindricalSurface.hxx>
#include <TopoDS.hxx>
#include <TopoDS_Face.hxx>
#include <TopoDS_Wire.hxx>

namespace maccad {
namespace {
struct Contour {
    std::vector<gp_Pnt2d> uv;
    double area = 0, moment = 0;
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

// At surface coordinate (u, v), the radius is r + v sin(taper) and
// the axial position is v cos(taper). Offset each cap by the same signed
// radial and axial distances, then join corresponding edges by ruled faces.
TopoDS_Shape island(gp_Ax3 frame, double r, double taper, double radial, double axial,
                    const std::vector<const Contour *> &rings) {
    BRepBuilderAPI_Sewing sewing(1e-6);
    std::vector<TopoDS_Edge> first;
    for (int layer = 0; layer < 2; ++layer) {
        const bool shifted = layer == (radial > 0);
        const double radius = r + (shifted ? radial : 0);
        const auto origin = frame.Translated(gp_Vec(frame.Direction()) * (shifted ? axial : 0));
        Handle(Geom_Surface) surface;
        if (taper != 0) { surface = new Geom_ConicalSurface(origin, taper, radius); }
        else { surface = new Geom_CylindricalSurface(origin, radius); }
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

MCGStatus wrapTools(const TopoDS_Face &face, const MCGPoint2 *points, size_t count,
                    const uint32_t *lengths, size_t loopCount, double angle, double offset, double rotation,
                    double depth, MCGWrapLayout layout, ShapeMap &solids, double &volume) {
    const auto invalid = status(MCG_INVALID_INPUT, "Use simple closed outlines with distinct corners and no touching or crossing edges.");
    if (!points || !lengths || count > 1024 || !loopCount || loopCount > 128
        || !(std::abs(angle) <= 360 && std::abs(rotation) <= 360 && std::abs(offset) <= kEnvelopeLimit
             && std::abs(depth) >= 0.001 && std::abs(depth) <= 1000)
        || layout.copies < 1 || layout.copies > 120 || layout.zeroReference < 0 || layout.zeroReference > 3) { return invalid; }
    if (count * layout.copies > 2048) {
        return status(MCG_INVALID_INPUT, "Reduce the copies or simplify the outline to at most 2,048 total pattern vertices.");
    }
    const auto unsupported = status(MCG_UNSUPPORTED_TOPOLOGY,
        "Select an uninterrupted outside cylinder, cone or frustum with complete circular rims.", MCG_INPUT_SUPPORT);
    BRepAdaptor_Surface wall(face);
    const bool cone = wall.GetType() == GeomAbs_Cone;
    if ((!cone && wall.GetType() != GeomAbs_Cylinder)
        || std::abs(wall.LastUParameter() - wall.FirstUParameter() - kTwoPi) > 1e-6) { return unsupported; }
    int rims = 0;
    const auto edges = mapShapes(face, TopAbs_EDGE);
    for (const auto &shape : edges) {
        const auto edge = TopoDS::Edge(shape);
        if (BRep_Tool::IsClosed(edge, face)) { continue; }
        ++rims;
        if (BRep_Tool::Degenerated(edge) && cone) { continue; }
        const BRepAdaptor_Curve curve(edge);
        if (curve.GetType() != GeomAbs_Circle
            || std::abs(curve.LastParameter() - curve.FirstParameter() - kTwoPi) > 1e-6) { return unsupported; }
    }
    if (rims != 2) { return unsupported; }
    const auto axis = cone ? wall.Cone().Axis() : wall.Cylinder().Axis();
    const auto mid = (wall.FirstVParameter() + wall.LastVParameter()) * 0.5;
    gp_Pnt sample;
    gp_Vec du, dv;
    wall.D1(wall.FirstUParameter(), mid, sample, du, dv);
    const auto center = axis.Location().Translated(gp_Vec(axis.Direction()) * gp_Vec(axis.Location(), sample).Dot(axis.Direction()));
    const gp_Vec outward(center, sample);
    if ((du.Crossed(dv).Dot(outward) > 0) != (face.Orientation() == TopAbs_FORWARD)) { return unsupported; }
    gp_Dir direction = axis.Direction();
    const double leading = std::abs(direction.Z()) > 1e-8 ? direction.Z() : std::abs(direction.Y()) > 1e-8 ? direction.Y() : direction.X();
    if ((leading < 0) != (layout.reverseAxis != 0)) { direction.Reverse(); }
    const bool useY = layout.zeroReference == 2 || (!layout.zeroReference && std::abs(direction.X()) > 0.999);
    const gp_Dir zero = layout.zeroReference == 3 ? gp_Dir(0, 0, 1) : useY ? gp_Dir(0, 1, 0) : gp_Dir(1, 0, 0);
    if (zero.IsParallel(direction, 1e-6)) {
        return status(MCG_INVALID_INPUT, "The zero direction is parallel to the wall axis. Pick another direction or Automatic.");
    }
    gp_Ax3 frame(center, direction, zero);
    const double radius = outward.Magnitude();
    const double taper = cone ? std::atan2(dv.Dot(outward) / radius, std::abs(dv.Dot(gp_Vec(direction))))
                                 * (dv.Dot(gp_Vec(direction)) > 0 ? 1 : -1) : 0;
    const double rise = std::sin(taper), run = std::cos(taper);
    const double halfHeight = 0.5 * (wall.LastVParameter() - wall.FirstVParameter()) * run;
    const double anchor = radius + offset * std::tan(taper);
    const double radial = layout.normalDepth ? depth * run : depth;
    const double axial = layout.normalDepth ? -depth * rise : 0;
    if (!(anchor > 0.001 && std::abs(offset) < halfHeight && radius + radial > 0.001)) {
        return status(MCG_INVALID_INPUT, "Keep the anchor between the rims. Reduce the relief depth or move away from the apex.");
    }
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
            const double u = (c * p.x - s * p.y) / anchor, v = offset / run + s * p.x + c * p.y;
            if (!(std::abs(p.x) <= kEnvelopeLimit && std::abs(p.y) <= kEnvelopeLimit)) { return invalid; }
            if (radius + v * rise + std::min(0.0, radial) <= 0.001) {
                return status(MCG_INVALID_INPUT, "The relief reaches the axis. Reduce the depth or move away from the apex.");
            }
            if (std::max(std::abs(v * run), std::abs(v * run + axial)) + 1e-5 >= halfHeight) {
                return status(MCG_INVALID_INPUT, "Keep the complete outline between the wall rims. Reduce height or adjust the axial offset.");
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
            const double cross = a.X() * b.Y() - b.X() * a.Y();
            ring.area += 0.5 * cross;
            ring.moment += (a.Y() + b.Y()) * cross / 6;
            a = b;
        }
        if (std::abs(ring.area) * radius < 1e-7) { return invalid; }
    }
    if (cursor != count) { return invalid; }
    if (right - left >= kTwoPi - 1e-6) { return status(MCG_INVALID_INPUT, "The outline must be narrower than one full circumference."); }
    if (right - left >= kTwoPi / layout.copies - 1e-6) {
        return status(MCG_INVALID_INPUT, "Repeated outlines overlap. Reduce the count or scale.");
    }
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
            ring.moment = -ring.moment;
        }
        // Integrate the swept annular sector over the contour, including its
        // first moment along the cone. Holes subtract their signed volumes.
        volume += layout.copies * (radial * run - axial * rise)
            * (ring.area * (radius + 0.5 * radial) + rise * ring.moment);
    }
    for (const auto &outer : loops) {
        if (outer.level % 2) { continue; }
        std::vector<const Contour *> rings{&outer};
        for (const auto &hole : loops) {
            if (hole.level == outer.level + 1 && outer.contains(hole.uv.front())) { rings.push_back(&hole); }
        }
        const auto solid = island(frame, radius, taper, radial, axial, rings);
        if (solid.IsNull()) { return invalid; }
        solids.Add(solid);
        for (int i = 1; i < layout.copies; ++i) {
            gp_Trsf turn;
            turn.SetRotation(frame.Axis(), kTwoPi * i / layout.copies);
            solids.Add(solid.Moved(TopLoc_Location(turn)));
        }
    }
    return solids.IsEmpty() ? invalid : status();
}
}
