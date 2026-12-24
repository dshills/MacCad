#pragma once

#include "GeometryInternal.h"
#include <BOPAlgo_PaveFiller.hxx>
#include <BOPDS_DS.hxx>
#include <BOPDS_Iterator.hxx>
#include <BOPDS_Tools.hxx>
#include <BRep_Tool.hxx>
#include <BRepAdaptor_Curve.hxx>
#include <BRepAdaptor_Surface.hxx>
#include <Geom_BSplineSurface.hxx>
#include <IntTools_Context.hxx>
#include <TopExp_Explorer.hxx>
#include <TopoDS.hxx>
#include <limits>
#include <memory>
#include <unordered_map>
#include <vector>

namespace maccad::overlap {

using Hull = std::vector<gp_Pnt>;

inline bool straight(const BRepAdaptor_Curve &curve) {
    return curve.GetType() == GeomAbs_Line ||
           (curve.GetType() == GeomAbs_BezierCurve && curve.Degree() == 1 && !curve.IsRational());
}

// A line is bounded by its ends. A circular arc lies inside the triangle
// formed by its ends and the intersection of the two endpoint tangents.
// On a plane or cylinder, every interior point lies between boundary points
// on a straight generator, so the same convex hull encloses the whole face.
inline Hull trimHull(const TopoDS_Shape &shape) {
    if (shape.ShapeType() == TopAbs_VERTEX) {
        const auto &vertex = TopoDS::Vertex(shape);
        return BRep_Tool::Tolerance(vertex) <= 0.0001 ? Hull{BRep_Tool::Pnt(vertex)} : Hull{};
    }
    if (shape.ShapeType() == TopAbs_FACE) {
        const auto &face = TopoDS::Face(shape);
        if (BRep_Tool::Tolerance(face) > 0.0001) { return {}; }
        const auto type = BRepAdaptor_Surface(face).GetType();
        if (type != GeomAbs_Plane && type != GeomAbs_Cylinder) { return {}; }
    } else if (shape.ShapeType() != TopAbs_EDGE) { return {}; }
    Hull result;
    for (TopExp_Explorer it(shape, TopAbs_EDGE); it.More(); it.Next()) {
        const auto edge = TopoDS::Edge(it.Current());
        if (BRep_Tool::Degenerated(edge) || BRep_Tool::Tolerance(edge) > 0.0001 || result.size() > 256) { return {}; }
        const BRepAdaptor_Curve curve(edge);
        const double a = curve.FirstParameter(), b = curve.LastParameter();
        if (curve.GetType() == GeomAbs_Circle) {
            if (!(b > a && b - a < 7)) { return {}; }
            const auto center = curve.Circle().Location();
            const int count = std::max(1, int(std::ceil((b - a) / 0.20)));
            const double step = (b - a) / count;
            for (int n = 0; n < count; ++n) {
                const auto mid = curve.Value(a + (n + 0.5) * step);
                result.push_back(center.Translated(gp_Vec(center, mid) / std::cos(step * 0.5)));
            }
        } else if (!straight(curve)) { return {}; }
        result.push_back(curve.Value(a));
        result.push_back(curve.Value(b));
    }
    return result;
}

// A single bounding box for a curved skin can cover most of an assembly.
// Refine a private copy of its support surface, preserving the original
// face for OCCT. Each knot span lies inside the convex hull of its active
// poles, including rational splines with positive weights. Cover the whole
// support, even regions removed by trimming. An empty cover disables pruning.
struct Patch {
    Bnd_Box box;
    gp_Vec normal;
    double low = std::numeric_limits<double>::infinity();
    double high = -std::numeric_limits<double>::infinity();

    bool separated(const Hull &points) const {
        if (points.empty()) { return false; }
        bool below = true, above = true;
        for (const auto &p : points) {
            const double d = normal.XYZ().Dot(p.XYZ());
            below &= d < low;
            above &= d > high;
            if (!below && !above) { return false; }
        }
        return true;
    }
};
using Cover = std::vector<Patch>;

inline bool eligible(const occ::handle<Geom_BSplineSurface> &surface) {
    return !surface.IsNull() && surface->UDegree() * surface->VDegree() <= 96 &&
           surface->NbUPoles() <= 80 && surface->NbVPoles() <= 80;
}

inline bool hasSpline(const TopoDS_Shape &shape) {
    for (TopExp_Explorer it(shape, TopAbs_FACE); it.More(); it.Next()) {
        TopLoc_Location location;
        const auto &support = BRep_Tool::Surface(TopoDS::Face(it.Current()), location);
        if (eligible(occ::down_cast<Geom_BSplineSurface>(support))) { return true; }
    }
    return false;
}

inline Cover coverFace(const TopoDS_Face &face) {
    TopLoc_Location location;
    const auto support = occ::down_cast<Geom_BSplineSurface>(BRep_Tool::Surface(face, location));
    if (!eligible(support)) { return {}; }
    const auto spline = occ::down_cast<Geom_BSplineSurface>(support->Copy());
    if (spline->IsUPeriodic()) { spline->SetUNotPeriodic(); }
    if (spline->IsVPeriodic()) { spline->SetVNotPeriodic(); }
    double u0, u1, v0, v1;
    spline->Bounds(u0, u1, v0, v1);
    // The division count affects rejection rate only. Existing knots remain.
    constexpr int divisions = 48;
    NCollection_Array1<double> knots(1, divisions - 1);
    NCollection_Array1<int> multiplicities(1, divisions - 1);
    const int du = spline->UDegree(), dv = spline->VDegree();
    for (int i = 1; i < divisions; ++i) { knots(i) = u0 + (u1 - u0) * i / divisions; }
    multiplicities.Init(du);
    spline->InsertUKnots(knots, multiplicities, 0, false);
    for (int i = 1; i < divisions; ++i) { knots(i) = v0 + (v1 - v0) * i / divisions; }
    multiplicities.Init(dv);
    spline->InsertVKnots(knots, multiplicities, 0, false);

    const auto &ku = spline->UKnotSequence(), &kv = spline->VKnotSequence();
    const auto &transform = location.Transformation();
    const double padding = 0.001 + BRep_Tool::Tolerance(face);
    Cover cover;
    cover.reserve(divisions * divisions);
    for (int i = du + 1; i <= spline->NbUPoles(); ++i) {
        if (ku(i) == ku(i + 1)) { continue; }
        for (int j = dv + 1; j <= spline->NbVPoles(); ++j) {
            if (kv(j) == kv(j + 1)) { continue; }
            Patch patch;
            // The chord normal only selects the projection axis. All poles
            // contribute to the interval, even on a twisted patch.
            const auto origin = spline->Pole(i - du, j - dv);
            auto normal = gp_Vec(origin, spline->Pole(i, j - dv)).Crossed(gp_Vec(origin, spline->Pole(i - du, j)));
            normal.Transform(transform);
            if (normal.Magnitude() > 1e-12) { normal.Normalize(); } else { normal = gp_Vec(0, 0, 1); }
            patch.normal = normal;
            for (int u = i - du; u <= i; ++u) {
                for (int v = j - dv; v <= j; ++v) {
                    const auto p = spline->Pole(u, v).Transformed(transform);
                    patch.box.Add(p);
                    const double d = normal.XYZ().Dot(p.XYZ());
                    patch.low = std::min(patch.low, d);
                    patch.high = std::max(patch.high, d);
                }
            }
            patch.box.Enlarge(padding);
            patch.low -= padding;
            patch.high += padding;
            cover.push_back(patch);
        }
    }
    return cover;
}

// Keep OCCT's pair order and indices. Only remove a vertex, edge or face
// candidate if its box or projected hull clears every opposite patch.
// Leave edge/edge events and solid containment to the stock solver.
class SurveyIterator final : public BOPDS_Iterator {
public:
    using BOPDS_Iterator::BOPDS_Iterator;

    void refine() {
        std::unordered_map<int, Cover> covers;
        size_t remaining = 4; // Bound temporary control grids per worker and pair.
        const auto misses = [&](int i, int j) {
            const auto &info = myDS->ShapeInfo(i);
            if (info.ShapeType() != TopAbs_FACE) { return false; }
            auto [it, inserted] = covers.try_emplace(i);
            if (inserted && remaining) {
                it->second = coverFace(TopoDS::Face(info.Shape()));
                if (!it->second.empty()) { --remaining; }
            }
            const auto &other = myDS->ShapeInfo(j).Box();
            if (it->second.empty() || other.IsVoid() || other.IsOpen()) { return false; }
            const auto points = trimHull(myDS->ShapeInfo(j).Shape());
            for (const auto &patch : it->second) {
                if (!patch.box.IsOut(other) && !patch.separated(points)) { return false; }
            }
            return true;
        };
        for (const auto type : {TopAbs_EDGE, TopAbs_FACE, TopAbs_VERTEX}) {
            auto &pairs = myLists(BOPDS_Tools::TypeToInteger(type, TopAbs_FACE));
            NCollection_DynamicArray<BOPDS_Pair> kept;
            for (const auto &pair : pairs) {
                int i, j;
                pair.Indices(i, j);
                if (!misses(i, j) && !misses(j, i)) { kept.Append(pair); }
            }
            pairs = std::move(kept);
        }
    }
};

class SurveyFiller final : public BOPAlgo_PaveFiller {
    void Init(const Message_ProgressRange &range) override {
        BOPAlgo_PaveFiller::Init(range);
        if (HasErrors() || !myIterator) { return; }
        // Keep the original iterator until the conservative replacement
        // is complete. The base class owns the installed iterator.
        try {
            auto refined = std::make_unique<SurveyIterator>(myAllocator);
            refined->SetDS(myDS);
            refined->Prepare(myContext, myUseOBB, myFuzzyValue);
            refined->refine();
            delete myIterator;
            myIterator = refined.release();
        } catch (const Standard_Failure &) {
            // A spline that cannot be refined still gets the ordinary check.
        }
    }
};

} // namespace maccad::overlap
