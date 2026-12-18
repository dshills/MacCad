#include "GeometryInternal.h"
#include <BRepBuilderAPI_MakeEdge.hxx>
#include <BRepBuilderAPI_MakeFace.hxx>
#include <BRepBuilderAPI_MakePolygon.hxx>
#include <BRepBuilderAPI_MakeSolid.hxx>
#include <BRepBuilderAPI_Sewing.hxx>
#include <BRepLib.hxx>
#include <Geom_BezierSurface.hxx>
#include <TopoDS.hxx>
#include <TopoDS_Shell.hxx>
#include <TopoDS_Solid.hxx>
#include <TopoDS_Vertex.hxx>
#include <TopoDS_Wire.hxx>
#include <gp_Pln.hxx>

using namespace maccad;

namespace {
struct PointKeyHash {
    size_t operator()(const std::array<double, 3> &p) const {
        size_t h = 0;
        for (double v : p) { h ^= std::hash<double>{}(v) + 0x9e3779b9 + (h << 6) + (h >> 2); }
        return h;
    }
};

// Build a watertight triangle solid directly with shared vertices and edges
// when corners match exactly, avoiding O(N^2) sewing on 4,096-face cages.
bool buildSharedTriangleSolid(const MCGPoint *net, size_t count, TopoDS_Solid &out) {
    const size_t triCount = count / 3;
    std::unordered_map<std::array<double, 3>, uint32_t, PointKeyHash> vertexMap;
    std::vector<TopoDS_Vertex> vertices;
    vertexMap.reserve(triCount / 2 + 16); vertices.reserve(triCount / 2 + 16);
    BRep_Builder builder;
    const auto vertexID = [&](const MCGPoint &p) {
        const std::array<double, 3> key{p.x == 0 ? 0.0 : p.x, p.y == 0 ? 0.0 : p.y, p.z == 0 ? 0.0 : p.z};
        const auto [it, inserted] = vertexMap.try_emplace(key, static_cast<uint32_t>(vertices.size()));
        if (inserted) { TopoDS_Vertex v; builder.MakeVertex(v, gp_Pnt(key[0], key[1], key[2]), Precision::Confusion()); vertices.push_back(std::move(v)); }
        return it->second;
    };
    struct EdgeUse { TopoDS_Edge edge; uint32_t count = 0, face[2]{}; bool forward[2]{}; };
    std::unordered_map<uint64_t, EdgeUse> edges;
    edges.reserve(triCount * 3 / 2 + 16);
    std::vector<std::array<uint32_t, 3>> tris(triCount);
    std::vector<std::array<EdgeUse *, 3>> triEdges(triCount);
    for (size_t t = 0; t < triCount; ++t) {
        const std::array<uint32_t, 3> ids{vertexID(net[3 * t]), vertexID(net[3 * t + 1]), vertexID(net[3 * t + 2])};
        if (ids[0] == ids[1] || ids[1] == ids[2] || ids[0] == ids[2]) { return false; }
        tris[t] = ids;
        for (size_t k = 0; k < 3; ++k) {
            const uint32_t a = ids[k], b = ids[(k + 1) % 3], lo = std::min(a, b), hi = std::max(a, b);
            auto &use = edges[(uint64_t(lo) << 32) | hi];
            if (use.count == 0) {
                BRepBuilderAPI_MakeEdge edge(vertices[lo], vertices[hi]);
                if (!edge.IsDone()) { return false; }
                use.edge = edge.Edge();
            }
            if (use.count >= 2) { return false; }
            use.face[use.count] = static_cast<uint32_t>(t);
            use.forward[use.count++] = (a < b);
            triEdges[t][k] = &use;
        }
    }
    for (const auto &[_, use] : edges) { if (use.count != 2) { return false; } }
    std::vector<int8_t> orient(triCount, 0);
    std::vector<uint32_t> stack{0}; stack.reserve(triCount); orient[0] = 1;
    size_t visited = 0;
    while (!stack.empty()) {
        const uint32_t f = stack.back(); stack.pop_back(); ++visited;
        for (const auto *use : triEdges[f]) {
            const int me = use->face[0] == f ? 0 : 1, other = 1 - me;
            const uint32_t g = use->face[other];
            const int8_t need = (use->forward[other] == (use->forward[me] == (orient[f] == 1))) ? -1 : 1;
            if (orient[g] == 0) { orient[g] = need; stack.push_back(g); } else if (orient[g] != need) { return false; }
        }
    }
    if (visited != triCount) { return false; }
    TopoDS_Shell shell; builder.MakeShell(shell);
    for (size_t t = 0; t < triCount; ++t) {
        const auto &ids = tris[t]; const bool flip = orient[t] < 0;
        const auto &p0 = BRep_Tool::Pnt(vertices[ids[0]]);
        const gp_Vec normal = gp_Vec(p0, BRep_Tool::Pnt(vertices[ids[flip ? 2 : 1]])).Crossed(gp_Vec(p0, BRep_Tool::Pnt(vertices[ids[flip ? 1 : 2]])));
        if (normal.SquareMagnitude() <= gp::Resolution() * gp::Resolution()) { return false; }
        TopoDS_Wire wire; builder.MakeWire(wire);
        for (int i = 0; i < 3; ++i) {
            const size_t k = flip ? (2 - i) : i;
            builder.Add(wire, triEdges[t][k]->edge.Oriented(((ids[k] < ids[(k + 1) % 3]) != flip) ? TopAbs_FORWARD : TopAbs_REVERSED));
        }
        wire.Closed(true);
        BRepBuilderAPI_MakeFace face(gp_Pln(p0, gp_Dir(normal)), wire, true);
        if (!face.IsDone()) { return false; }
        builder.Add(shell, face.Face());
    }
    shell.Closed(true);
    out = BRepBuilderAPI_MakeSolid(shell).Solid();
    return true;
}
}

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
        TopoDS_Solid solid;
        if (stride != 3 || !buildSharedTriangleSolid(net, count, solid)) {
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
            if (!sewClosedSolid(sewing, solid, false)) {
                return status(MCG_INVALID_SHAPE, "The deformed faces did not close into one shell. Reduce the displacement.");
            }
        }
        if (!BRepLib::OrientClosedSolid(solid)) { return status(MCG_INVALID_SHAPE, "The cage has no consistent inside."); }
        const auto key=std::string("sculpt/")+seed+"/"+std::to_string(count)+"/"+std::to_string(stride);
        return publishTaggedSolid(solid, key, result);
    });
}
