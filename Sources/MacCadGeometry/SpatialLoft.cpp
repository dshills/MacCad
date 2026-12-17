#include "GeometryInternal.h"
#include <BRepAlgoAPI_Cut.hxx>
#include <BRepBuilderAPI_MakeEdge.hxx>
#include <BRepBuilderAPI_MakePolygon.hxx>
#include <BRepBuilderAPI_MakeWire.hxx>
#include <BRepLib.hxx>
#include <Geom_BezierSurface.hxx>
#include <BRepBuilderAPI_Sewing.hxx>
#include <BRepAlgoAPI_Check.hxx>
#include <BRepBuilderAPI_MakeFace.hxx>
#include <BRepBuilderAPI_MakeSolid.hxx>
#include <TopoDS_Shell.hxx>
#include <BRepOffsetAPI_MakePipe.hxx>
#include <GC_MakeArcOfCircle.hxx>
#include <Geom_TrimmedCurve.hxx>
#include <TopoDS_Face.hxx>
#include <BRepOffsetAPI_ThruSections.hxx>
#include <TopoDS.hxx>
#include <TopoDS_Solid.hxx>
#include <TopoDS_Wire.hxx>
#include <gp_Circ.hxx>
#include <gp_Elips.hxx>

using namespace maccad;

// Each group of four rings contains cubic Bezier poles in the loft
// direction. Adjacent groups share their end ring. Ruling between each
// pair of trajectories preserves the polygon edges and the actual rails.
static TopoDS_Shape cubicSkin(const MCGPoint *points, size_t count, size_t stride) {
    BRepBuilderAPI_Sewing sewing(Precision::Confusion());
    for (size_t k = 0; k + 3 < count; k += 3) {
        for (size_t j = 0; j < stride; ++j) {
            // Match guidedLoftPatch in Geometry.cpp. Along V the integrator
            // recognizes cubic spans and avoids chasing near-zero wall flux.
            NCollection_Array2<gp_Pnt> poles(1,2,1,4);
            for (size_t i = 0; i < 4; ++i) {
                const auto row = points + (k+i)*stride;
                poles(1,static_cast<int>(i)+1) = toPnt(row[j]);
                poles(2,static_cast<int>(i)+1) = toPnt(row[(j+1)%stride]);
            }
            BRepBuilderAPI_MakeFace side(new Geom_BezierSurface(poles), 0,1,0,1,Precision::Confusion());
            if (!side.IsDone()) throw std::invalid_argument("Cannot build this cubic loft span.");
            sewing.Add(side.Face());
        }
    }
    for (auto row : {points, points + (count-1)*stride}) {
        BRepBuilderAPI_MakePolygon polygon;
        for (size_t i = 0; i < stride; ++i) polygon.Add(toPnt(row[i]));
        polygon.Close();
        if (!polygon.IsDone() || shapeCount(polygon.Wire(),TopAbs_EDGE) != int(stride))
            throw std::invalid_argument("Check the loft end corners.");
        BRepBuilderAPI_MakeFace cap(polygon.Wire(),true);
        if (!cap.IsDone()) throw std::invalid_argument("The loft needs planar end caps.");
        sewing.Add(cap.Face());
    }
    sewing.Perform();
    const auto &shell = sewing.SewedShape();
    if (shell.IsNull() || shell.ShapeType() != TopAbs_SHELL || sewing.NbFreeEdges() ||
        sewing.NbMultipleEdges() || sewing.NbDeletedFaces())
        throw std::invalid_argument("Cubic loft did not close. Check the sections and rails.");
    return BRepBuilderAPI_MakeSolid(TopoDS::Shell(shell)).Solid();
}

// Sections use the authored vertex order as correspondence. Never auto-rotate
// the seam: a rotation between consecutive profiles is intentional.
MCGStatus mcg_spatial_loft(const MCGPoint *points, size_t count, size_t stride, int32_t profile,
                           double boreWall, int32_t ruled, const char *seed, MCGShape **out) {
    if (!out) return status(MCG_INVALID_INPUT, "Missing loft output.");
    *out = nullptr;
    if (!points || !seed || !*seed || stride < 3 || stride > 64 || count < 2 || count > 280 ||
        profile < 0 || profile > 4 || (profile == 4 && (ruled || count > 34 || (count-1)%3 != 0)) || ((profile == 1 || profile == 2) && stride != 3) ||
        (profile == 3 && stride != 4) || !std::isfinite(boreWall) || boreWall < 0 ||
        (boreWall && profile != 1 && profile != 3)) {
        return status(MCG_INVALID_INPUT, "Invalid loft stations or wall.");
    }
    for (size_t i = 0; i < count * stride; ++i) {
        if (!isFinite(points[i]) || !inEnvelope(points[i])) return status(MCG_INVALID_INPUT, "Check the section coordinates.");
    }
    return guarded([&] {
        auto build = [&](double inset) {
            BRepOffsetAPI_ThruSections loft(true, ruled != 0, 1.e-6);
            loft.CheckCompatibility(false);
            loft.SetMaxDegree(6);
            for (size_t i=0; i<count; ++i) {
                auto at = [&](size_t j) {
                    const auto p = points[i*stride+j];
                    return gp_Pnt(p.x,p.y,p.z);
                };
                if (profile == 1 || profile == 2) {
                    const gp_Vec x(at(0),at(1)), y(at(0),at(2));
                    const double radius = x.Magnitude()-inset;
                    if (radius <= 1.e-5 || x.Crossed(y).Magnitude() <= 1.e-12)
                        throw std::invalid_argument("The wall consumes a round section.");
                    gp_Ax2 frame(at(0),gp_Dir(x.Crossed(y)),gp_Dir(x));
                    auto edge = profile == 1 ? BRepBuilderAPI_MakeEdge(gp_Circ(frame,radius)).Edge()
                                             : BRepBuilderAPI_MakeEdge(gp_Elips(frame,radius,y.Magnitude())).Edge();
                    loft.AddWire(BRepBuilderAPI_MakeWire(edge).Wire());
                } else {
                    BRepBuilderAPI_MakePolygon poly;
                    for (size_t j=0; j<stride; ++j) {
                        auto point = at(j);
                        if (profile == 3 && inset > 0) {
                            const gp_Vec u(point,at((j+1)%4)), v(point,at((j+3)%4));
                            if (std::min(u.Magnitude(),v.Magnitude()) <= inset*2)
                                throw std::invalid_argument("The wall closes a rectangular section.");
                            point.Translate((u.Normalized()+v.Normalized()) * inset);
                        }
                        poly.Add(point);
                    }
                    poly.Close();
                    if (!poly.IsDone() || shapeCount(poly.Wire(),TopAbs_EDGE)!=int(stride))
                        throw std::invalid_argument("The profile contains a collapsed edge.");
                    loft.AddWire(poly.Wire());
                }
            }
            loft.Build();
            if (!loft.IsDone()) throw std::invalid_argument("Could not connect these sections. Check their order and spacing.");
            return loft.Shape();
        };
        TopoDS_Shape result = profile == 4 ? cubicSkin(points,count,stride) : build(0);
        if (boreWall > 0) {
            BRepAlgoAPI_Cut cut;
            if (!runBoolean(cut,result,build(boreWall))) return status(MCG_INVALID_SHAPE,"The bore could not be cut.");
            result = cut.Shape();
        }
        const auto solids = mapShapes(result,TopAbs_SOLID);
        if (solids.Extent() != 1) return status(MCG_INVALID_SHAPE,"The sections must form a single solid.");
        auto solid = TopoDS::Solid(solids(1));
        if (!BRepLib::OrientClosedSolid(solid)) return status(MCG_INVALID_SHAPE,"The loft did not close.");
        MCGProperties props{};
        auto check=properties(solid,props);
        if (check.code != MCG_OK) return check;
        if (profile == 4 && !BRepAlgoAPI_Check(solid,false,true).IsValid())
            return status(MCG_INVALID_SHAPE,"The cubic skin intersects itself. Reduce the handles or align the sections.");
        auto body=std::make_unique<MCGShape>();
        body->solid=solid;
        body->remember(props);
        const std::string key=std::string("spatial/")+seed+"/"+std::to_string(stride)+"/"+
            std::to_string(profile)+"/"+std::to_string(boreWall>0)+"/"+std::to_string(ruled || profile == 4 ? count:0);
        tagImportedShape(*body,reinterpret_cast<const uint8_t *>(key.data()),key.size());
        *out=body.release();
        return status();
    });
}

// A routed tube has a G1 wire of exact straight and circular edges. Sweep an
// annular face in one operation to avoid coincident caps in a boolean cut.
MCGStatus mcg_routed_pipe(const MCGRouteEdge *legs, size_t count, double radius, double wall,
                          double length, const char *seed, MCGShape **out) {
    if (!out) return status(MCG_INVALID_INPUT, "Missing pipe output.");
    *out = nullptr;
    if (!legs || count == 0 || count > 64 || !(radius > 0 && radius < 1e5 && wall >= 0 && wall < radius) ||
        !std::isfinite(length) || length <= 0 || !seed || !*seed)
        return status(MCG_INVALID_INPUT, "Check the pipe radius, wall and route.");
    return guarded([&] {
        auto point = [](const MCGPoint &p) {
            if (!isFinite(p) || !inEnvelope(p)) throw std::invalid_argument("Pipe exceeds the workspace.");
            return gp_Pnt(p.x,p.y,p.z);
        };
        BRepBuilderAPI_MakeWire wire;
        for (size_t i=0; i<count; ++i) {
            const auto &leg = legs[i];
            const auto end = point(leg.end);
            wire.Add(BRepBuilderAPI_MakeEdge(point(leg.start),end).Edge());
            if (leg.hasBend) {
                GC_MakeArcOfCircle arc(end,point(leg.midpoint),point(leg.exitPoint));
                if (!arc.IsDone()) return status(MCG_INVALID_INPUT,"Check the centerline bend.");
                wire.Add(BRepBuilderAPI_MakeEdge(arc.Value()).Edge());
            }
            if (!wire.IsDone()) return status(MCG_INVALID_SHAPE,"Disconnected tube path.");
        }
        const auto origin = point(legs[0].start);
        gp_Ax2 axes(origin,gp_Dir(gp_Vec(origin,point(legs[0].end))));
        auto rim = [&](double r) {
            return BRepBuilderAPI_MakeWire(BRepBuilderAPI_MakeEdge(gp_Circ(axes,r)).Edge()).Wire();
        };
        TopoDS_Solid solid;
        if (wire.Wire().Closed()) {
            // No caps join the two sides of a closed tube. They have to be
            // separate oriented shells, with the inner shell a cavity.
            auto shell = [&](double r) {
                BRepOffsetAPI_MakePipe swept(wire.Wire(),rim(r));
                return TopoDS::Shell(swept.Shape());
            };
            BRepBuilderAPI_MakeSolid builder(shell(radius));
            if (wall > 0) builder.Add(TopoDS::Shell(shell(radius-wall).Reversed()));
            solid = builder.Solid();
        } else {
            BRepBuilderAPI_MakeFace face(rim(radius),true);
            if (wall > 0) face.Add(TopoDS::Wire(rim(radius-wall).Reversed()));
            BRepOffsetAPI_MakePipe pipe(wire.Wire(),face.Face());
            if (!pipe.IsDone()) return status(MCG_INVALID_SHAPE,"The pipe could not follow this route.");
            auto solids = mapShapes(pipe.Shape(),TopAbs_SOLID);
            if (solids.Extent()!=1) return status(MCG_INVALID_SHAPE,"The pipe needs a single continuous path.");
            solid = TopoDS::Solid(solids(1));
        }
        if (!BRepLib::OrientClosedSolid(solid)) return status(MCG_INVALID_SHAPE,"The pipe did not close.");
        MCGProperties props{};
        auto check = properties(solid,props);
        if (check.code!=MCG_OK) return check;
        const double area = M_PI * (wall > 0 ? wall*(2*radius-wall) : radius*radius);
        if (std::abs(props.volume-area*length) > 1.e-5*area*length ||
            !BRepAlgoAPI_Check(solid,false,true).IsValid())
            return status(MCG_INVALID_SHAPE,"The pipe overlaps itself or loses material. Widen the bends or separate the runs.");
        auto body=std::make_unique<MCGShape>();
        body->solid=solid;
        body->remember(props);
        const std::string key=std::string("tube/")+seed+"/"+std::to_string(count)+"/"+
            std::to_string(wall>0)+"/"+std::to_string(wire.Wire().Closed());
        tagImportedShape(*body,reinterpret_cast<const uint8_t *>(key.data()),key.size());
        *out=body.release();
        return status();
    });
}
