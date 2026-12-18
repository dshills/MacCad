#include "GeometryInternal.h"
#include <BRepBuilderAPI_MakeFace.hxx>
#include <BRepBuilderAPI_MakeSolid.hxx>
#include <BRepBuilderAPI_Sewing.hxx>
#include <BRepLib.hxx>
#include <BRepBndLib.hxx>
#include <BRepBuilderAPI_Copy.hxx>
#include <BRepCheck_Analyzer.hxx>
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

#include <BRepAdaptor_Curve.hxx>
#include <BRepAlgoAPI_Check.hxx>
#include <BRepAlgoAPI_Splitter.hxx>
#include <BRepClass_FaceClassifier.hxx>
#include <BRepBuilderAPI_MakeVertex.hxx>
#include <BRepExtrema_DistShapeShape.hxx>
#include <ShapeAnalysis_Surface.hxx>
#include <BRepAlgoAPI_Section.hxx>
#include <BRepOffsetAPI_MakeThickSolid.hxx>
#include <Geom_BSplineSurface.hxx>
#include <GeomAPI_ProjectPointOnSurf.hxx>
#include <GeomAPI_ProjectPointOnCurve.hxx>

namespace {
struct KnotSequence {
    NCollection_Array1<double> values;
    NCollection_Array1<int> counts;
    KnotSequence(const double *knots, int degree, int size) {
        int n = size + degree + 1;
        if (!knots || knots[0] != 0 || knots[n-1] != 1) throw Standard_Failure("Invalid knot interval.");
        int distinct = 1;
        for (int i = 1; i < n; ++i) {
            if (!(knots[i] >= knots[i-1])) throw Standard_Failure("Knots are out of order.");
            if (knots[i] > knots[i-1]) ++distinct;
        }
        values.Resize(1,distinct,false);
        counts.Resize(1,distinct,false);
        int k = 0;
        for (int i = 0; i < n;) {
            int j = i + 1;
            while (j < n && knots[j] == knots[i]) ++j;
            values(++k) = knots[i];
            counts(k) = j-i;
            i = j;
        }
    }
};

occ::handle<Geom_BSplineSurface> nurbs(const MCGNurbs &c) {
    if (!c.xyzw || c.degreeU < 1 || c.degreeU > 7 || c.degreeV < 1 || c.degreeV > 7 ||
        c.columns <= c.degreeU || c.columns > 32 || c.rows <= c.degreeV || c.rows > 32 ||
        !(0 <= c.u0 && c.u0 < c.u1 && c.u1 <= 1 && 0 <= c.v0 && c.v0 < c.v1 && c.v1 <= 1)) {
        throw Standard_Failure("Invalid NURBS cage or trim bounds.");
    }
    KnotSequence u(c.knotsU,c.degreeU,c.columns), v(c.knotsV,c.degreeV,c.rows);
    NCollection_Array2<gp_Pnt> poles(1,c.columns,1,c.rows);
    NCollection_Array2<double> weights(1,c.columns,1,c.rows);
    for (int i = 1; i <= c.columns; ++i) {
        for (int j = 1; j <= c.rows; ++j) {
            const auto p = c.xyzw + 4*((i-1)*c.rows+j-1);
            MCGPoint xyz{p[0],p[1],p[2]};
            if (!isFinite(xyz) || !inEnvelope(xyz) || !(p[3] > 0 && p[3] <= 10000)) {
                throw Standard_Failure("Invalid NURBS control point.");
            }
            poles(i,j) = toPnt(xyz);
            weights(i,j) = p[3];
        }
    }
    return new Geom_BSplineSurface(poles,weights,u.values,v.values,u.counts,v.counts,c.degreeU,c.degreeV);
}

TopoDS_Face skin(const MCGNurbs &c) {
    BRepBuilderAPI_MakeFace face(nurbs(c),c.u0,c.u1,c.v0,c.v1,Precision::Confusion());
    if (!face.IsDone()) throw Standard_Failure("Cannot trim the NURBS face.");
    return face.Face();
}

// Split bounded faces, not the sampled display polylines. OCCT retains
// the argument surface and its UV coordinates, including inner wires.
TopoDS_Face region(const MCGTrimmedNurbs &spec, int *index = nullptr) {
    auto source = skin(spec.base);
    if (!spec.cutter) return source;
    auto cutter = skin(*spec.cutter);
    NCollection_List<TopoDS_Shape> arguments, tools;
    arguments.Append(source);
    tools.Append(cutter);
    BRepAlgoAPI_Splitter split;
    split.SetArguments(arguments);
    split.SetTools(tools);
    split.SetNonDestructive(true);
    split.SetRunParallel(false);
    split.Build();
    if (!split.IsDone() || split.HasErrors() || split.Shape().IsNull()) {
        throw Standard_Failure("The two surfaces did not split. Check for tangency or overlapping rims.");
    }
    auto faces = mapShapes(split.Shape(),TopAbs_FACE);
    if (faces.Extent() < 2) {
        throw Standard_Failure("Extend the cutter across the entire surface or form a closed intersection.");
    }
    const gp_Pnt2d uv(spec.keepU, spec.keepV);
    int selected = 0;
    for (int i = 1; i <= faces.Extent(); ++i) {
        const auto &face = TopoDS::Face(faces(i));
        auto state = BRepClass_FaceClassifier(face,uv,Precision::Confusion()).State();
        if (state == TopAbs_ON || (state == TopAbs_IN && selected)) {
            throw Standard_Failure("Move the keep point away from the intersection or rim.");
        }
        if (state == TopAbs_IN) selected = i;
    }
    if (!selected) throw Standard_Failure("Pick a point inside the region to keep.");
    if (index) *index = selected;
    return TopoDS::Face(faces(selected));
}
}

MCGStatus mcg_sew_faces(const MCGShape *const *faces, size_t count, const char *seed, MCGShape **result) {
    if (!result || !seed || !*seed || !faces || count < 2 || count > 128) {
        return status(MCG_INVALID_INPUT, "Select 2–128 distinct surface bodies.");
    }
    *result = nullptr;
    return guarded([&] {
        BRepBuilderAPI_Sewing sew(1e-6);
        for (size_t i=0;i<count;++i) {
            if (!faces[i] || faces[i]->solid.IsNull() || faces[i]->solid.ShapeType() != TopAbs_FACE)
                return status(MCG_INVALID_INPUT,"Sew accepts only zero-thickness NURBS sheets.");
            // Sewing may update edge tolerances. Keep the source faces immutable.
            sew.Add(BRepBuilderAPI_Copy(faces[i]->solid,true,false).Shape());
        }
        sew.Perform();
        const auto &shell=sew.SewedShape();
        if (shell.IsNull() || shell.ShapeType()!=TopAbs_SHELL || sew.NbFreeEdges() ||
            sew.NbMultipleEdges() || sew.NbDeletedFaces() ||
            mapShapes(shell,TopAbs_FACE).Extent()!=static_cast<int>(count)) {
            return status(MCG_INVALID_SHAPE, ("Sew requires one closed shell. Free edges: " +
                std::to_string(sew.NbFreeEdges()) + ", non-manifold edges: " + std::to_string(sew.NbMultipleEdges()) + ".").c_str());
        }
        auto solid = BRepBuilderAPI_MakeSolid(TopoDS::Shell(shell)).Solid();
        if (!BRepLib::OrientClosedSolid(solid) || !BRepAlgoAPI_Check(solid,false,true).IsValid()) {
            return status(MCG_INVALID_SHAPE,"The sewn shell folds through itself.");
        }
        MCGProperties props{};
        const auto checked = properties(solid,props);
        if (checked.code != MCG_OK) return checked;
        auto shape = std::make_unique<MCGShape>();
        shape->solid = solid;
        shape->remember(props);
        auto key = std::string("sewn/") + seed;
        tagImportedShape(*shape,reinterpret_cast<const uint8_t *>(key.data()),key.size());
        *result = shape.release();
        return status();
    });
}

MCGStatus mcg_nurbs_solid(MCGTrimmedNurbs cage, double distance, const char *seed, MCGShape **result) {
    if (!result || !seed || !*seed || !(distance == 0 || (distance >= 0.05 && distance <= 10000))) {
        return status(MCG_INVALID_INPUT,"Choose a normal depth of 0.05 to 10,000 mm.");
    }
    *result = nullptr;
    return guarded([&] {
        BRepOffsetAPI_MakeThickSolid offset;
        int selected = 0;
        auto face=region(cage,&selected);
        if (distance == 0) {
            Bnd_Box bounds;
            BRepBndLib::AddOptimal(face, bounds, false, false);
            if (!BRepCheck_Analyzer(face).IsValid() || bounds.IsVoid() || bounds.IsOpen() ||
                !inEnvelope(toPoint(bounds.CornerMin())) || !inEnvelope(toPoint(bounds.CornerMax()))) {
                return status(MCG_INVALID_SHAPE,"Surface sheet is invalid or outside the modeling envelope.");
            }
            auto shape = std::make_unique<MCGShape>();
            shape->solid = face;
            shape->remember({0,0,toPoint(bounds.CornerMin()),toPoint(bounds.CornerMax())});
            auto key = std::string("sheet/") + seed + "/" + std::to_string(selected);
            tagImportedShape(*shape,reinterpret_cast<const uint8_t *>(key.data()),key.size());
            *result = shape.release();
            return status();
        }
        offset.MakeThickSolidBySimple(face, -distance);
        if (!offset.IsDone() || offset.Shape().IsNull()) {
            return status(MCG_INVALID_SHAPE,"Cannot offset the NURBS face. Reduce the depth or soften the bend.");
        }
        auto solids = mapShapes(offset.Shape(),TopAbs_SOLID);
        if (solids.Extent() != 1) return status(MCG_INVALID_SHAPE,"The offset must produce a single solid.");
        auto solid = TopoDS::Solid(solids(1));
        if (!BRepLib::OrientClosedSolid(solid) || !BRepAlgoAPI_Check(solid,false,true).IsValid()) {
            return status(MCG_INVALID_SHAPE,"The thickened surface crosses itself. Check the cage and depth.");
        }
        MCGProperties props{};
        const auto checked = properties(solid,props);
        if (checked.code != MCG_OK) return checked;
        auto shape = std::make_unique<MCGShape>();
        shape->solid = solid;
        shape->remember(props);
        auto key = std::string("nurbs/") + seed;
        if (selected) key += "/region/" + std::to_string(selected) + "/" + std::to_string(mapShapes(solid,TopAbs_EDGE).Extent());
        tagImportedShape(*shape,reinterpret_cast<const uint8_t *>(key.data()),key.size());
        *result = shape.release();
        return status();
    });
}

MCGStatus mcg_nurbs_sample(MCGNurbs cage, const double *uv, size_t count, MCGDifferential *samples) {
    if (!uv || !samples || count > 65536) return status(MCG_INVALID_INPUT,"Invalid NURBS sample buffer.");
    return guarded([&] {
        const auto s = nurbs(cage);
        for (size_t i = 0; i < count; ++i) {
            gp_Pnt p;
            gp_Vec u,v,uu,uv2,vv;
            s->D2(uv[2*i],uv[2*i+1],p,u,v,uu,vv,uv2);
            if (!(u.Crossed(v).Magnitude() > 1e-10 * std::max(1.,u.Magnitude()*v.Magnitude()))) {
                return status(MCG_INVALID_INPUT,"A NURBS control row collapses or is tangent to another. Separate the poles.");
            }
            samples[i] = {toPoint(p),toPoint(u),toPoint(v),toPoint(uu),toPoint(uv2),toPoint(vv)};
        }
        return status();
    });
}

MCGStatus mcg_nurbs_project(MCGTrimmedNurbs spec, const MCGPoint *points, size_t count, double *uv) {
    if (!points || !uv || count > 1024) return status(MCG_INVALID_INPUT,"Invalid NURBS projection.");
    return guarded([&] {
        const auto &cage = spec.base;
        const auto s = nurbs(cage);
        if (spec.cutter) {
            auto face = region(spec);
            ShapeAnalysis_Surface analysis(s);
            for (size_t i = 0; i < count; ++i) {
                BRepExtrema_DistShapeShape dist(BRepBuilderAPI_MakeVertex(toPnt(points[i])).Vertex(), face);
                if (!dist.IsDone() || dist.NbSolution() < 1) {
                    return status(MCG_INVALID_SHAPE,"Could not project onto the retained surface.");
                }
                auto point = dist.PointOnShape2(1);
                auto param = analysis.ValueOfUV(point,Precision::Confusion());
                if (s->Value(param.X(),param.Y()).Distance(point) > 1e-5 ||
                    BRepClass_FaceClassifier(face,param,1e-6).State() == TopAbs_OUT) {
                    return status(MCG_INVALID_SHAPE,"Ambiguous projection on the intersection rim.");
                }
                uv[2*i] = std::clamp(param.X(),cage.u0,cage.u1);
                uv[2*i+1] = std::clamp(param.Y(),cage.v0,cage.v1);
            }
            return status();
        }
        for (size_t i = 0; i < count; ++i) {
            const auto p = toPnt(points[i]);
            // The closest point may lie on a trim edge, or even a corner.
            double distance = RealLast();
            auto test = [&](double u, double v) {
                double d = s->Value(u,v).SquareDistance(p);
                if (d < distance) { distance=d; uv[2*i]=u; uv[2*i+1]=v; }
            };
            GeomAPI_ProjectPointOnSurf proj(p,s,cage.u0,cage.u1,cage.v0,cage.v1,1e-8);
            if (proj.NbPoints()) {
                double u,v;
                proj.LowerDistanceParameters(u,v);
                test(u,v);
            }
            for (double u:{cage.u0,cage.u1}) {
                GeomAPI_ProjectPointOnCurve edge(p,s->UIso(u),cage.v0,cage.v1);
                if (edge.NbPoints()) test(u,edge.LowerDistanceParameter());
                for (double v:{cage.v0,cage.v1}) test(u,v);
            }
            for (double v:{cage.v0,cage.v1}) {
                GeomAPI_ProjectPointOnCurve edge(p,s->VIso(v),cage.u0,cage.u1);
                if (edge.NbPoints()) test(edge.LowerDistanceParameter(),v);
            }
        }
        return status();
    });
}

MCGStatus mcg_nurbs_section(MCGTrimmedNurbs first, MCGTrimmedNurbs second, int32_t steps, MCGPoint *points, int32_t capacity, int32_t *count) {
    if (!points || !count || steps < 2 || steps > 128 || capacity < 1 || capacity > 256) {
        return status(MCG_INVALID_INPUT,"Invalid NURBS section limits.");
    }
    return guarded([&] {
        BRepAlgoAPI_Section section(region(first),region(second));
        if (!section.IsDone()) return status(MCG_INVALID_SHAPE,"Cannot intersect these two NURBS faces.");
        auto edges = mapShapes(section.Shape(),TopAbs_EDGE);
        if (edges.Extent() > capacity) return status(MCG_INVALID_INPUT,"Too many intersection edges. Tighten the trims.");
        *count = edges.Extent();
        for (int i = 1; i <= *count; ++i) {
            BRepAdaptor_Curve edge(TopoDS::Edge(edges(i)));
            for (int j = 0; j <= steps; ++j) {
                double t = edge.FirstParameter() + (edge.LastParameter()-edge.FirstParameter())*j/steps;
                points[(i-1)*(steps+1)+j] = toPoint(edge.Value(t));
            }
        }
        return status();
    });
}
