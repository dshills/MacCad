#pragma once

#include "GeometryInternal.h"
#include <BOPAlgo_PaveFiller.hxx>
#include <BOPDS_DS.hxx>
#include <BOPDS_Iterator.hxx>
#include <BOPDS_Tools.hxx>
#include <BRep_Tool.hxx>
#include <Geom_BSplineSurface.hxx>
#include <IntTools_Context.hxx>
#include <TopExp_Explorer.hxx>
#include <TopoDS.hxx>
#include <memory>
#include <unordered_map>
#include <vector>

namespace maccad::overlap {

// A single bounding box for a curved skin can cover most of an assembly.
// Refine a private copy of its support surface, preserving the original
// face for OCCT. Each knot span lies inside the convex hull of its active
// poles, including rational splines with positive weights. Cover the whole
// support, even regions removed by trimming. An empty cover disables pruning.
using Cover = std::vector<Bnd_Box>;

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
            Bnd_Box box;
            for (int u = i - du; u <= i; ++u) {
                for (int v = j - dv; v <= j; ++v) {
                    box.Add(spline->Pole(u, v).Transformed(transform));
                }
            }
            box.Enlarge(padding);
            cover.push_back(box);
        }
    }
    return cover;
}

// Keep OCCT's pair order and indices. Only remove an edge/face or face/face
// candidate if its kernel box misses every patch on the opposite surface.
// Leave vertices, edge/edge events and solid containment to the stock solver.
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
            for (const auto &patch : it->second) {
                if (!patch.IsOut(other)) { return false; }
            }
            return true;
        };
        for (const auto type : {TopAbs_EDGE, TopAbs_FACE}) {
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
