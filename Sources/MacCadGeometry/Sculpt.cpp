#include "GeometryInternal.h"
#include <BRepBuilderAPI_MakeFace.hxx>
#include <BRepBuilderAPI_MakePolygon.hxx>
#include <BRepBuilderAPI_MakeSolid.hxx>
#include <BRepBuilderAPI_Sewing.hxx>
#include <BRepLib.hxx>
#include <Geom_BezierSurface.hxx>
#include <TopoDS.hxx>
#include <TopoDS_Solid.hxx>

using namespace maccad;

MCGStatus mcg_sculpt(const MCGPoint *net, size_t count, int stride, const char *seed, MCGShape **result) {
    if (!result) { return status(MCG_INVALID_INPUT, "Missing sculpt output."); }
    *result = nullptr;
    if (!net || !seed || !*seed || (stride != 16 && stride != 3) || count % stride || count / stride < 4 ||
        count / stride > (stride == 16 ? 512 : 4096)) {
        return status(MCG_INVALID_INPUT, "Supply a closed cage within the sculpt face budget.");
    }
    return guarded([&] {
        for (size_t i = 0; i < count; ++i) {
            if (!isFinite(net[i]) || !inEnvelope(net[i])) {
                return status(MCG_INVALID_INPUT, "A sculpt point exceeds the modeling envelope.");
            }
        }
        BRepBuilderAPI_Sewing sewing(Precision::Confusion());
        for (size_t n = 0; n < count; n += stride) {
            if (stride == 3) {
                BRepBuilderAPI_MakePolygon wire(toPnt(net[n]),toPnt(net[n+1]),toPnt(net[n+2]),true);
                if (!wire.IsDone()) { return status(MCG_INVALID_SHAPE, "A deformed triangle collapsed."); }
                BRepBuilderAPI_MakeFace face(wire.Wire(),true);
                if (!face.IsDone()) { return status(MCG_INVALID_SHAPE, "A deformed face collapsed."); }
                sewing.Add(face.Face());
            } else {
                NCollection_Array2<gp_Pnt> poles(1,4,1,4);
                for(int i=0;i<16;++i) { poles(i/4+1,i%4+1)=toPnt(net[n+i]); }
                BRepBuilderAPI_MakeFace face(new Geom_BezierSurface(poles),0,1,0,1,Precision::Confusion());
                if (!face.IsDone()) { return status(MCG_INVALID_SHAPE, "Could not create a sculpt patch."); }
                sewing.Add(face.Face());
            }
        }
        sewing.Perform();
        const auto &shell=sewing.SewedShape();
        if(shell.IsNull() || shell.ShapeType()!=TopAbs_SHELL || sewing.NbFreeEdges() ||
           sewing.NbMultipleEdges() || sewing.NbDeletedFaces()) {
            return status(MCG_INVALID_SHAPE, "The deformed faces did not close into one shell. Reduce the displacement.");
        }
        auto solid=BRepBuilderAPI_MakeSolid(TopoDS::Shell(shell)).Solid();
        if (!BRepLib::OrientClosedSolid(solid)) { return status(MCG_INVALID_SHAPE, "The cage has no consistent inside."); }
        MCGProperties props{};
        auto checked=properties(solid,props);
        if (checked.code!=MCG_OK) { return checked; }
        auto shape=std::make_unique<MCGShape>();
        shape->solid=solid;
        shape->remember(props);
        const auto key=std::string("sculpt/")+seed+"/"+std::to_string(count)+"/"+std::to_string(stride);
        tagImportedShape(*shape,reinterpret_cast<const uint8_t *>(key.data()), key.size());
        *result=shape.release();
        return status();
    });
}
