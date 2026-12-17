#include "GeometryInternal.h"
#include <BRepBuilderAPI_MakeFace.hxx>
#include <BRepBuilderAPI_MakeSolid.hxx>
#include <BRepBuilderAPI_Sewing.hxx>
#include <BRepLib.hxx>
#include <Geom_BezierSurface.hxx>
#include <TopoDS.hxx>
#include <TopoDS_Solid.hxx>

using namespace maccad;

// Two exact bicubic skins joined by ruled skirts only at the outside edges.
// Both control nets use the same row-major patch order, U varying fastest.
MCGStatus mcg_surface_design(const MCGPoint *net, const MCGPoint *rear, size_t count, size_t columns, const char *seed, MCGShape **result) {
    if (!result) { return status(MCG_INVALID_INPUT, "Missing surface output."); }
    *result = nullptr;
    if (!net || !rear || !seed || !*seed || columns < 1 || columns > 8 || count < 16 ||
        count > 128 * columns || count % (16 * columns) != 0) {
        return status(MCG_INVALID_INPUT, "Supply a 4 by 4 net for each side of each patch.");
    }
    return guarded([&] {
        for (size_t i = 0; i < count; ++i) {
            if (!isFinite(net[i]) || !inEnvelope(net[i]) || !isFinite(rear[i]) || !inEnvelope(rear[i])) {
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
            for (auto side : {net, rear}) {
                NCollection_Array2<gp_Pnt> poles(1,4,1,4);
                for (int i = 0; i < 4; ++i) {
                    for (int j = 0; j < 4; ++j) {
                        poles(i+1,j+1) = toPnt(side[base+4*i+j]);
                    }
                }
                add(poles);
            }
            auto skirt = [&](size_t first, size_t stride) {
                NCollection_Array2<gp_Pnt> poles(1,4,1,2);
                for (int i = 0; i < 4; ++i) {
                    poles(i+1,1) = toPnt(net[base+first+i*stride]);
                    poles(i+1,2) = toPnt(rear[base+first+i*stride]);
                }
                add(poles);
            };
            const size_t stride = columns * 16;
            if (base < stride) { skirt(0,4); }
            if (base >= count - stride) { skirt(3,4); }
            if (base % stride == 0) { skirt(0,1); }
            if ((base + 16) % stride == 0) { skirt(12,1); }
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
        auto key = std::string("surface/") + seed + "/" + std::to_string(count);
        if (count != 16 * columns) { key += "/" + std::to_string(columns); }
        tagImportedShape(*shape, reinterpret_cast<const uint8_t *>(key.data()), key.size());
        *result = shape.release();
        return status();
    });
}
