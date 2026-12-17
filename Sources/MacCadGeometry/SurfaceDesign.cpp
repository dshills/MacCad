#include "GeometryInternal.h"
#include <BRepBuilderAPI_MakeFace.hxx>
#include <BRepBuilderAPI_MakeSolid.hxx>
#include <BRepBuilderAPI_Sewing.hxx>
#include <BRepLib.hxx>
#include <Geom_BezierSurface.hxx>
#include <TopoDS.hxx>
#include <TopoDS_Solid.hxx>

using namespace maccad;

// Each span contributes two unapproximated Bézier faces and two ruled
// skirts. Only the outside ends get caps. No hidden partitions or coincident
// interior walls are left between adjacent patches.
MCGStatus mcg_surface_design(const MCGPoint *net, size_t count, MCGPoint back, const char *seed, MCGShape **result) {
    if (!net || !seed || !result || count < 16 || count > 128 || count % 16 != 0) {
        return status(MCG_INVALID_INPUT, "Supply one 4 by 4 net for each span.");
    }
    *result = nullptr;
    return guarded([&] {
        const gp_Vec offset(back.x,back.y,back.z);
        if (!std::isfinite(offset.Magnitude()) || offset.Magnitude() < Precision::Confusion()) {
            return status(MCG_INVALID_INPUT, "Choose a positive surface depth.");
        }
        for (size_t i = 0; i < count; ++i) {
            if (!(std::abs(net[i].x) <= kEnvelopeLimit && std::abs(net[i].y) <= kEnvelopeLimit &&
                  std::abs(net[i].z) <= kEnvelopeLimit)) {
                return status(MCG_INVALID_INPUT, "A surface pole exceeds the modeling envelope.");
            }
        }
        BRepBuilderAPI_Sewing sewing(Precision::Confusion());
        auto add = [&](const NCollection_Array2<gp_Pnt> &poles) {
            BRepBuilderAPI_MakeFace face(new Geom_BezierSurface(poles), 0, 1, 0, 1, Precision::Confusion());
            if (!face.IsDone()) { throw Standard_Failure("Could not close a surface patch."); }
            sewing.Add(face.Face());
        };
        for (size_t base = 0; base < count; base += 16) {
            for (int side = 0; side < 2; ++side) {
                NCollection_Array2<gp_Pnt> poles(1,4,1,4);
                for (int i = 0; i < 4; ++i) {
                    for (int j = 0; j < 4; ++j) {
                        poles(i+1,j+1) = toPnt(net[base+4*i+j]).Translated(offset * side);
                    }
                }
                add(poles);
            }
            auto skirt = [&](size_t first, size_t stride) {
                NCollection_Array2<gp_Pnt> poles(1,4,1,2);
                for (int i = 0; i < 4; ++i) {
                    poles(i+1,1) = toPnt(net[base+first+i*stride]);
                    poles(i+1,2) = poles(i+1,1).Translated(offset);
                }
                add(poles);
            };
            skirt(0,4);
            skirt(3,4);
            if (base == 0) { skirt(0,1); }
            if (base+16 == count) { skirt(12,1); }
        }
        sewing.Perform();
        const auto &shell = sewing.SewedShape();
        if (shell.IsNull() || shell.ShapeType() != TopAbs_SHELL || sewing.NbFreeEdges() != 0 ||
            sewing.NbMultipleEdges() != 0 || sewing.NbDeletedFaces() != 0) {
            return status(MCG_INVALID_SHAPE, "The trimmed spans did not stitch into one closed shell.");
        }
        auto solid = BRepBuilderAPI_MakeSolid(TopoDS::Shell(shell)).Solid();
        if (!BRepLib::OrientClosedSolid(solid)) {
            return status(MCG_INVALID_SHAPE, "Cannot orient the stitched surface.");
        }
        MCGProperties props{};
        const auto checked = properties(solid, props);
        if (checked.code != MCG_OK) { return checked; }
        auto shape = std::make_unique<MCGShape>();
        shape->solid = solid;
        shape->remember(props);
        // Changing span count changes topology. Do not reuse old face IDs.
        const auto key = std::string("surface/") + seed + "/" + std::to_string(count);
        tagImportedShape(*shape, reinterpret_cast<const uint8_t *>(key.data()), key.size());
        *result = shape.release();
        return status();
    });
}
