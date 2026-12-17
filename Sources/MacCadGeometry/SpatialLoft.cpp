#include "GeometryInternal.h"
#include <BRepAlgoAPI_Cut.hxx>
#include <BRepBuilderAPI_MakeEdge.hxx>
#include <BRepBuilderAPI_MakePolygon.hxx>
#include <BRepBuilderAPI_MakeWire.hxx>
#include <BRepLib.hxx>
#include <BRepOffsetAPI_ThruSections.hxx>
#include <TopoDS.hxx>
#include <TopoDS_Solid.hxx>
#include <TopoDS_Wire.hxx>
#include <gp_Circ.hxx>

using namespace maccad;

// Sections use the authored vertex order as correspondence. Never auto-rotate
// the seam: a rotation between consecutive profiles is intentional.
MCGStatus mcg_spatial_loft(const MCGPoint *points, size_t count, size_t stride, int32_t circular,
                           double boreWall, int32_t ruled, const char *seed, MCGShape **out) {
    if (!out) return status(MCG_INVALID_INPUT, "Missing loft output.");
    *out = nullptr;
    if (!points || !seed || !*seed || stride < 3 || stride > 64 || count < 2 || count > 224 ||
        (circular && stride != 3) || !std::isfinite(boreWall) || boreWall < 0 || (boreWall && !circular)) {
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
                if (circular) {
                    const gp_Vec x(at(0),at(1)), y(at(0),at(2));
                    const double radius = x.Magnitude()-inset;
                    if (radius <= 1.e-5 || x.Crossed(y).Magnitude() <= 1.e-12)
                        throw std::invalid_argument("The wall consumes a round section.");
                    gp_Circ circle(gp_Ax2(at(0),gp_Dir(x.Crossed(y)),gp_Dir(x)),radius);
                    loft.AddWire(BRepBuilderAPI_MakeWire(BRepBuilderAPI_MakeEdge(circle).Edge()).Wire());
                } else {
                    BRepBuilderAPI_MakePolygon poly;
                    for (size_t j=0; j<stride; ++j) poly.Add(at(j));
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
        TopoDS_Shape result = build(0);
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
        auto body=std::make_unique<MCGShape>();
        body->solid=solid;
        body->remember(props);
        const std::string key=std::string("spatial/")+seed+"/"+std::to_string(stride)+"/"+
            std::to_string(circular)+"/"+std::to_string(boreWall>0)+"/"+std::to_string(ruled?count:0);
        tagImportedShape(*body,reinterpret_cast<const uint8_t *>(key.data()),key.size());
        *out=body.release();
        return status();
    });
}
