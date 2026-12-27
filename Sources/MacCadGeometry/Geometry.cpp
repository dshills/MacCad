#include "GeometryInternal.h"
#include "STLVerification.h"
#include <IGESControl_Reader.hxx>
#include <IGESControl_Writer.hxx>
#include <IGESData_IGESModel.hxx>

#include <BRepAdaptor_Curve.hxx>
#include <BRepAdaptor_Surface.hxx>
#include <BRepAlgoAPI_Common.hxx>
#include <BRepBuilderAPI_Copy.hxx>
#include <BRepBuilderAPI_MakeFace.hxx>
#include <BRepBuilderAPI_MakePolygon.hxx>
#include <BRepBuilderAPI_MakeSolid.hxx>
#include <BRepBuilderAPI_Sewing.hxx>
#include <BRepBuilderAPI_Transform.hxx>
#include <BRepCheck_Analyzer.hxx>
#include <BRepCheck_Shell.hxx>
#include <BRepLib.hxx>
#include <BRepLib_ToolTriangulatedShape.hxx>
#include <BRepMesh_Context.hxx>
#include <BRepMesh_DefaultRangeSplitter.hxx>
#include <BRepMesh_DelaunayBaseMeshAlgo.hxx>
#include <BRepMesh_DelaunayNodeInsertionMeshAlgo.hxx>
#include <BRepMesh_FaceDiscret.hxx>
#include <BRepMesh_IncrementalMesh.hxx>
#include <BRepMesh_MeshAlgoFactory.hxx>
#include <BRepPrimAPI_MakeBox.hxx>
#include <BRepTools.hxx>
#include <DESTEP_Parameters.hxx>
#include <ElCLib.hxx>
#include <GCPnts_AbscissaPoint.hxx>
#include <GCPnts_TangentialDeflection.hxx>
#include <Geom2dAdaptor_Curve.hxx>
#include <Geom2d_BSplineCurve.hxx>
#include <Geom2d_Curve.hxx>
#include <GeomConvert.hxx>
#include <Geom_BSplineCurve.hxx>
#include <Geom_BezierCurve.hxx>
#include <Geom_BezierSurface.hxx>
#include <Geom_BSplineSurface.hxx>
#include <Geom_OffsetSurface.hxx>
#include <Geom_Circle.hxx>
#include <Geom_Plane.hxx>
#include <Geom_RectangularTrimmedSurface.hxx>
#include <GProp_GProps.hxx>
#include <HLRAlgo_EdgeIterator.hxx>
#include <HLRAlgo_EdgeStatus.hxx>
#include <HLRAlgo_Projector.hxx>
#include <HLRBRep_Algo.hxx>
#include <HLRBRep_HLRToShape.hxx>
#include <HLRBRep_PolyAlgo.hxx>
#include <IMeshData_Status.hxx>
#include <IntCurvesFace_ShapeIntersector.hxx>
#include <Interface_EntityIterator.hxx>
#include <Interface_Graph.hxx>
#include <Message.hxx>
#include <Message_Messenger.hxx>
#include <NCollection_DataMap.hxx>
#include <NCollection_IndexedMap.hxx>
#include <NCollection_IndexedDataMap.hxx>
#include <NCollection_List.hxx>
#include <NCollection_Map.hxx>
#include <Poly_PolygonOnTriangulation.hxx>
#include <Poly_Triangulation.hxx>
#include <Precision.hxx>
#include <STEPCAFControl_Reader.hxx>
#include <STEPCAFControl_Writer.hxx>
#include <STEPConstruct_ExternRefs.hxx>
#include <STEPConstruct_Tool.hxx>
#include <STEPConstruct_UnitContext.hxx>
#include <StepAP214_AppliedExternalIdentificationAssignment.hxx>
#include <StepBasic_ConversionBasedUnitAndLengthUnit.hxx>
#include <StepBasic_DocumentFile.hxx>
#include <StepBasic_ExternalSource.hxx>
#include <StepBasic_Product.hxx>
#include <StepBasic_ProductDefinitionFormation.hxx>
#include <StepBasic_ProductDefinitionWithAssociatedDocuments.hxx>
#include <StepBasic_SiUnitAndLengthUnit.hxx>
#include <StepData_Protocol.hxx>
#include <StepData_SelectNamed.hxx>
#include <StepData_StepModel.hxx>
#include <StepData_StepWriter.hxx>
#include <StepGeom_Axis2Placement3d.hxx>
#include <StepGeom_CartesianPoint.hxx>
#include <StepGeom_CartesianTransformationOperator3d.hxx>
#include <StepGeom_GeomRepContextAndGlobUnitAssCtxAndGlobUncertaintyAssCtx.hxx>
#include <StepGeom_GeometricRepresentationContextAndGlobalUnitAssignedContext.hxx>
#include <StepRepr_GlobalUnitAssignedContext.hxx>
#include <StepRepr_ItemDefinedTransformation.hxx>
#include <StepRepr_MappedItem.hxx>
#include <StepRepr_NextAssemblyUsageOccurrence.hxx>
#include <StepRepr_ProductDefinitionShape.hxx>
#include <StepRepr_RepresentationRelationshipWithTransformation.hxx>
#include <StepRepr_SpecifiedHigherUsageOccurrence.hxx>
#include <StepShape_ContextDependentShapeRepresentation.hxx>
#include <StepShape_Face.hxx>
#include <StepShape_ShapeRepresentation.hxx>
#include <StepShape_SolidModel.hxx>
#include <StepVisual_StyledItem.hxx>
#include <Standard_Failure.hxx>
#include <Standard_Version.hxx>
#include <TDataStd_Name.hxx>
#include <TDF_Label.hxx>
#include <TDF_Tool.hxx>
#include <TopExp_Explorer.hxx>
#include <TopoDS_Iterator.hxx>
#include <TransferBRep.hxx>
#include <Transfer_TransientProcess.hxx>
#include <XCAFDoc_ColorTool.hxx>
#include <Quantity_ColorRGBA.hxx>
#include <optional>
#include <algorithm>
#include <cctype>
#include <TDocStd_Document.hxx>
#include <TopExp.hxx>
#include <TopTools_ShapeMapHasher.hxx>
#include <TopoDS.hxx>
#include <TopoDS_Compound.hxx>
#include <TopoDS_Shell.hxx>
#include <TopoDS_Wire.hxx>
#include <XCAFDoc_DocumentTool.hxx>
#include <XCAFDoc_Dimension.hxx>
#include <XCAFDoc_GeomTolerance.hxx>
#include <XCAFDoc_Datum.hxx>
#include <XCAFDoc_DimTolTool.hxx>
#include <XCAFDimTolObjects_DimensionObject.hxx>
#include <XCAFDimTolObjects_GeomToleranceObject.hxx>
#include <XCAFDimTolObjects_DatumObject.hxx>
#include <XCAFDoc_GraphNode.hxx>
#include <XCAFDoc_ShapeTool.hxx>
#include <XSControl_TransferReader.hxx>
#include <XSControl_WorkSession.hxx>
#include <gp_Ax1.hxx>
#include <gp_Trsf.hxx>
#include <gp_Circ.hxx>
#include <gp_Cylinder.hxx>
#include <gp_Cone.hxx>
#include <gp_Lin.hxx>
#include <gp_Pln.hxx>
#include <gp_Vec.hxx>

#include <array>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <deque>
#include <exception>
#include <fstream>
#include <iterator>
#include <limits>
#include <set>
#include <map>
#include <memory>
#include <sstream>
#include <stdexcept>
#include <string>
#include <string_view>
#include <unordered_map>
#include <utility>
#include <vector>

struct MCGMesh {
    MCGPoint origin{};
    std::vector<MCGVertex> vertices;
    std::vector<uint32_t> indices, faceKeys, planarFaceKeys, cylindricalFaceKeys, conicalFaceKeys, toroidalFaceKeys, sphericalFaceKeys, freeformFaceKeys;
    std::vector<uint32_t> filletFaceKeys, chamferFaceKeys, edgeDisplayIndices;
    std::vector<uint32_t> taperWallFaceKeys;
    std::vector<MCGPoint> edgePoints, corners;
    std::vector<MCGEdge> edges;
    std::vector<MCGCircularEdge> circularEdges;
    std::vector<MCGEdgeRole> cornerRoles;
};
struct MCGSTLMesh { std::vector<MCGSTLFacet> facets; };
struct MCGDrawingMesh {
    TopoDS_Shape input;
    NCollection_DataMap<TopoDS_Shape, size_t, TopTools_ShapeMapHasher> owners;
    size_t bodyCount = 0;
    double diagonal = 0, deflection = 0;
};
struct MCGDrawing {
    std::vector<MCGPoint2> points, hiddenPoints;
    std::vector<MCGDrawingSpan> spans, hiddenSpans;
    std::vector<MCGDrawingCircularArc> visibleCircularArcs;
    bool usesFacetedVisibility = false;
};

struct MCGImport {
    struct LengthUnit { std::string name; double millimeters; };
    struct Item {
        std::unique_ptr<MCGShape> shape;
        std::string name, partKey, path;
        std::optional<Quantity_ColorRGBA> color;
        size_t slot;
        LengthUnit unit;
        std::vector<std::pair<MCGSTEPAnnotation, std::string>> annotations;
    };
    std::vector<Item> items;
    std::vector<std::string> skipped;
    std::map<std::string, std::string> instanceNames;
};

namespace maccad {
MCGStatus status(MCGCode code, const char *message, MCGInputRole input, size_t inputNumber) {
    MCGStatus result{};
    result.code = code; result.input = input; result.inputNumber = inputNumber;
    std::snprintf(result.message, sizeof(result.message), "%s", message ? message : "Kernel failure");
    return result;
}

bool dimension(double value) { return std::isfinite(value) && value >= 0.001 && value <= kEnvelopeLimit; }

std::optional<std::array<MCGPoint, 4>> splineEdgePoles(const BRepAdaptor_Curve &curve) {
    try {
        const auto orientation = curve.Edge().Orientation();
        const auto type = curve.GetType();
        if ((type != GeomAbs_BezierCurve && type != GeomAbs_BSplineCurve)
            || !isOriented(curve.Edge())
            || !curve.Is3DCurve() || curve.IsRational() || curve.Degree() < 2 || curve.Degree() > 3) {
            return std::nullopt;
        }
        const double first = curve.FirstParameter(), last = curve.LastParameter();
        const double span = last - first;
        if (!(span > 0) || !std::isfinite(span)) { return std::nullopt; }

        gp_Pnt start, end;
        gp_Vec firstTangent, lastTangent;
        const auto &basis = curve.Curve();
        if (type == GeomAbs_BSplineCurve) {
            const auto spline = basis.BSpline();
            int knot = 0, next = 0;
            spline->LocateU(first, 0, knot, next);
            if (knot < spline->FirstUKnotIndex() || knot >= spline->LastUKnotIndex()
                || first < spline->Knot(knot) || last > spline->Knot(knot + 1)) { return std::nullopt; }
            // At a shared knot, use the derivative from inside this span.
            spline->LocalD1(first, knot, knot + 1, start, firstTangent);
            spline->LocalD1(last, knot, knot + 1, end, lastTangent);
        } else {
            const auto bezier = basis.Bezier();
            const auto firstJet = bezier->EvalD1(first), lastJet = bezier->EvalD1(last);
            start = firstJet.Point; firstTangent = firstJet.D1;
            end = lastJet.Point; lastTangent = lastJet.D1;
        }

        // Endpoint Hermite data uniquely determines a polynomial cubic.
        // This also elevates a quadratic and accounts for a partial trim.
        std::array<gp_Pnt, 4> poles{start, start.Translated(firstTangent * (span / 3)),
                                   end.Translated(lastTangent * (-span / 3)), end};
        std::array<MCGPoint, 4> world{};
        for (size_t index = 0; index < poles.size(); ++index) {
            poles[index].Transform(curve.Trsf());
            const auto p = toPoint(poles[index]);
            if (!isFinite(p)) { return std::nullopt; }
            world[index] = p;
        }
        if (poles.front().SquareDistance(poles.back()) == 0) { return std::nullopt; }
        if (orientation == TopAbs_REVERSED) { std::reverse(world.begin(), world.end()); }
        return world;
    } catch (const Standard_Failure &) {
        // Keep edges with unsupported curve data available for ordinary display.
        return std::nullopt;
    }
}

namespace {
template <typename Spline>
bool polesOnPlane(const Spline &spline, const gp_Pln &plane) {
    double scale = 1.0;
    double deviation = 0.0;
    for (int u = 1; u <= spline.NbUPoles(); ++u) {
        for (int v = 1; v <= spline.NbVPoles(); ++v) {
            const auto &pole = spline.Pole(u, v);
            scale = std::max({scale, std::abs(pole.X()), std::abs(pole.Y()), std::abs(pole.Z())});
            const double distance = plane.Distance(pole);
            if (!std::isfinite(distance)) { return false; }
            deviation = std::max(deviation, distance);
        }
    }
    // A spline with coplanar control poles is planar. Allow coordinate roundoff,
    // up to OCCT's linear precision, without flattening small real curvature.
    return deviation <= std::min(scaledRoundoff(64, scale), 1e-7);
}

std::optional<gp_Pln> splinePlane(const BRepAdaptor_Surface &surface, GeomAbs_SurfaceType type) {
    const double firstU = surface.FirstUParameter(), lastU = surface.LastUParameter();
    const double firstV = surface.FirstVParameter(), lastV = surface.LastVParameter();
    for (const double fraction : {0.5, 0.25, 0.75}) {
        try {
            gp_Pnt origin;
            gp_Vec du, dv;
            surface.D1(firstU + fraction * (lastU - firstU), firstV + fraction * (lastV - firstV), origin, du, dv);
            if (du.Magnitude() <= gp::Resolution() || dv.Magnitude() <= gp::Resolution()) { continue; }
            const gp_Vec normal = du.Normalized().Crossed(dv.Normalized());
            if (normal.Magnitude() <= 1e-12) { continue; }
            const gp_Pln candidate(origin, gp_Dir(normal));
            const bool planar = type == GeomAbs_BSplineSurface ? polesOnPlane(*surface.BSpline(), candidate)
                                                               : polesOnPlane(*surface.Bezier(), candidate);
            if (planar) { return candidate; }
        } catch (const Standard_Failure &) {
            // Try another parameter away from a singularity or knot.
        }
    }
    return std::nullopt;
}
}

namespace {
bool supportPlaneFromAdaptor(const TopoDS_Face &face, const BRepAdaptor_Surface &surface, GeomAbs_SurfaceType type, gp_Pln &plane) {
    if (type == GeomAbs_Plane) {
        plane = surface.Plane();
    } else if (type == GeomAbs_BSplineSurface || type == GeomAbs_BezierSurface) {
        const auto candidate = splinePlane(surface, type);
        if (!candidate) { return false; }
        plane = *candidate;
    } else {
        return false;
    }
    // Analytic planes may have an indirect parameter frame. Use the UV normal
    // before orienting it by the enclosing solid.
    const auto &axes = plane.Position();
    auto normal = axes.XDirection().Crossed(axes.YDirection());
    if (face.Orientation() == TopAbs_REVERSED) { normal.Reverse(); }
    plane = gp_Pln(plane.Location(), normal);
    return true;
}
}

bool supportPlane(const TopoDS_Face &face, gp_Pln &plane) {
    const BRepAdaptor_Surface surface(face);
    return supportPlaneFromAdaptor(face, surface, surface.GetType(), plane);
}

MCGPoint relativePoint(MCGPoint world, MCGPoint origin) {
    return {world.x - origin.x, world.y - origin.y, world.z - origin.z};
}

std::optional<gp_Circ> fullCircleEdge(const BRepAdaptor_Curve &curve, double parameterTolerance) {
    return curve.GetType() == GeomAbs_Circle
        && std::abs(curve.LastParameter() - curve.FirstParameter() - kTwoPi) <= parameterTolerance
        ? std::optional(curve.Circle()) : std::nullopt;
}

std::optional<gp_Circ> fullCircleEdge(const TopoDS_Edge &edge, double parameterTolerance, bool requireClosed = false) {
    return isGeometricEdge(edge) && (!requireClosed || BRep_Tool::IsClosed(edge))
        ? fullCircleEdge(BRepAdaptor_Curve(edge), parameterTolerance) : std::nullopt;
}

namespace {
occ::handle<Geom_BSplineSurface> ruledBSplineSurface(const TopoDS_Face &face, TopLoc_Location &location) {
    const auto surface = occ::down_cast<Geom_BSplineSurface>(BRep_Tool::Surface(face, location));
    return !surface.IsNull() && surface->IsUClosed() && surface->VDegree() == 1 && surface->NbVKnots() == 2
        ? surface : occ::handle<Geom_BSplineSurface>{};
}

bool matchesRationalCircle(const Geom_BSplineCurve &rim, const gp_Circ &circle, double serializationRoundoff = 0) {
    const auto exact = GeomConvert::CurveToBSplineCurve(new Geom_Circle(circle), Convert_QuasiAngular);
    if (rim.Degree() != exact->Degree() || rim.NbPoles() != exact->NbPoles()
        || rim.NbKnots() != exact->NbKnots() || rim.IsPeriodic() != exact->IsPeriodic()) {
        return false;
    }
    for (int index = 1; index <= rim.NbKnots(); ++index) {
        const double knot = exact->Knot(index);
        if (std::abs(rim.Knot(index) - knot) > serializationRoundoff * std::max(1.0, std::abs(knot))
            || rim.Multiplicity(index) != exact->Multiplicity(index)) {
            return false;
        }
    }
    const auto weightScale = rim.Weight(1) / exact->Weight(1);
    for (int index = 1; index <= rim.NbPoles(); ++index) {
        const auto &pole = exact->Pole(index);
        const double scale = std::max({1.0, std::abs(pole.X()), std::abs(pole.Y()), std::abs(pole.Z())});
        const double roundoff = std::max(scaledRoundoff(32, 1.0), serializationRoundoff);
        if (rim.Pole(index).Distance(pole) > std::min(roundoff * scale, Precision::Confusion())
            || std::abs(rim.Weight(index) - weightScale * exact->Weight(index)) > roundoff * weightScale) {
            return false;
        }
    }
    return true;
}

std::optional<Bnd_Box> exactRuledCircleBounds(const TopoDS_Face &face) {
    TopLoc_Location location;
    const auto surface = ruledBSplineSurface(face, location);
    if (surface.IsNull()) { return std::nullopt; }
    const std::array rims{
        occ::down_cast<Geom_BSplineCurve>(surface->VIso(surface->VKnot(1))),
        occ::down_cast<Geom_BSplineCurve>(surface->VIso(surface->VKnot(2)))
    };
    if (rims[0].IsNull() || rims[1].IsNull()) { return std::nullopt; }
    const auto toLocal = location.Transformation().Inverted();
    std::array<bool, 2> found{};
    Bnd_Box result;
    for (TopExp_Explorer edges(face, TopAbs_EDGE); edges.More(); edges.Next()) {
        const auto edge = TopoDS::Edge(edges.Current());
        const auto rimCircle = fullCircleEdge(edge, Precision::PConfusion());
        if (!rimCircle) { continue; }
        const auto circle = rimCircle->Transformed(toLocal);
        for (size_t index = 0; index < rims.size(); ++index) {
            if (!found[index] && matchesRationalCircle(*rims[index], circle)) {
                found[index] = true;
                BRepBndLib::AddOptimal(edge, result, false, false);
                break;
            }
        }
    }
    // Each generator is a straight segment. Its extrema lie on the two
    // verified complete circular trims, even when there are other trims.
    return found[0] && found[1] ? std::optional(result) : std::nullopt;
}

std::optional<Bnd_Box> guidedCircleBounds(const TopoDS_Face &face);

// AddOptimal pads the spline walls of a guided loft by Confusion(). That
// can turn flush contact at a cap into an apparent overlap. If two planar
// caps bound every Bezier control point, the convex hull property proves
// the exact axial limits. Keep the numerical bounds on the other axes.
Bnd_Box tightenBezierCapBounds(const TopoDS_Shape &solid, const Bnd_Box &bounds) {
    if (bounds.IsVoid() || bounds.IsOpen()) { return bounds; }
    int axis = 0, count = 0;
    std::array<double, 2> caps{};
    Bnd_Box hull;
    for (TopExp_Explorer faces(solid, TopAbs_FACE); faces.More(); faces.Next()) {
        TopLoc_Location location;
        const auto &support = BRep_Tool::Surface(TopoDS::Face(faces.Current()), location);
        if (const auto plane = occ::down_cast<Geom_Plane>(support); !plane.IsNull()) {
            if (count == 2) { return bounds; }
            const auto cap = plane->Pln().Transformed(location.Transformation());
            const auto normal = cap.Axis().Direction();
            if (!axis) { axis = normal.X() != 0 ? 1 : normal.Y() != 0 ? 2 : 3; }
            if (normal.Coord(axis % 3 + 1) != 0 || normal.Coord((axis + 1) % 3 + 1) != 0) { return bounds; }
            caps[count++] = cap.Location().Coord(axis);
        } else if (const auto wall = occ::down_cast<Geom_BezierSurface>(support); !wall.IsNull()) {
            for (int u = 1; u <= wall->NbUPoles(); ++u) {
                for (int v = 1; v <= wall->NbVPoles(); ++v) {
                    hull.Add(wall->Pole(u, v).Transformed(location.Transformation()));
                }
            }
        } else { return bounds; }
    }
    if (count != 2 || hull.IsVoid()) { return bounds; }
    const auto [low, high] = std::minmax(caps[0], caps[1]);
    if (hull.CornerMin().Coord(axis) < low || hull.CornerMax().Coord(axis) > high) { return bounds; }
    auto a = bounds.CornerMin(), b = bounds.CornerMax();
    a.SetCoord(axis, low);
    b.SetCoord(axis, high);
    return Bnd_Box(a, b);
}

Bnd_Box solidGeometryBounds(const TopoDS_Shape &solid) {
    Bnd_Box bounds;
    ShapeMap exactFaces;
    bool bezier = false;
    for (TopExp_Explorer faces(solid, TopAbs_FACE); faces.More(); faces.Next()) {
        const auto &face = TopoDS::Face(faces.Current());
        TopLoc_Location location;
        const auto &support = BRep_Tool::Surface(face, location);
        if (!occ::down_cast<Geom_BezierSurface>(support).IsNull()) {
            bezier = true;
        } else if (!occ::down_cast<Geom_BSplineSurface>(support).IsNull()) {
            auto exact = exactRuledCircleBounds(face);
            if (!exact) { exact = guidedCircleBounds(face); }
            if (exact) {
                bounds.Add(*exact);
                exactFaces.Add(face);
            }
        }
    }
    if (exactFaces.IsEmpty()) {
        BRepBndLib::AddOptimal(solid, bounds, false, false);
    } else {
        for (TopExp_Explorer faces(solid, TopAbs_FACE); faces.More(); faces.Next()) {
            if (!exactFaces.Contains(faces.Current())) { BRepBndLib::AddOptimal(faces.Current(), bounds, false, false); }
        }
    }
    return bezier ? tightenBezierCapBounds(solid, bounds) : bounds;
}

bool monotoneIsoTrim(const Geom2dAdaptor_Curve &trim, bool variesU, bool increasing,
                     const gp_Pnt2d &start, double constantTolerance) {
    if (trim.GetType() == GeomAbs_Line) { return true; }
    if (trim.GetType() != GeomAbs_BSplineCurve) { return false; }
    const auto spline = trim.BSpline();
    if (spline->IsPeriodic()) { return false; }
    for (int index = 1; index <= spline->NbPoles(); ++index) {
        const auto &pole = spline->Pole(index);
        const double constantOffset = variesU ? pole.Y() - start.Y() : pole.X() - start.X();
        if (!std::isfinite(constantOffset) || std::abs(constantOffset) > constantTolerance) { return false; }
        if (index == 1) { continue; }
        const auto &previous = spline->Pole(index - 1);
        const double step = variesU ? pole.X() - previous.X() : pole.Y() - previous.Y();
        if (!std::isfinite(step) || (increasing ? step < 0 : step > 0)) { return false; }
    }
    return true;
}

struct RuledSectionRim { gp_Circ circle; TopoDS_Edge edge; };
using RuledSectionRims = std::array<RuledSectionRim, 2>;

bool coversNaturalRuledDomain(const TopoDS_Face &face, const Geom_BSplineSurface &surface, RuledSectionRims &rims) {
    if (face.NbChildren() != 1) { return false; }
    const TopoDS_Iterator wires(face);
    const auto &wire = wires.Value();
    if (wire.ShapeType() != TopAbs_WIRE || wire.NbChildren() != 4) { return false; }
    double u0, u1, v0, v1;
    surface.Bounds(u0, u1, v0, v1);
    if (!std::isfinite(u0) || !std::isfinite(u1) || !std::isfinite(v0) || !std::isfinite(v1) || u1 <= u0 || v1 <= v0) { return false; }
    const std::array<gp_Pnt2d, 4> corners{{{u0, v0}, {u1, v0}, {u1, v1}, {u0, v1}}};
    // SameParameter and STEP decimal I/O can perturb the UV values of an iso curve.
    constexpr double relativeParameterRoundoff = 8e-12;
    const double uTolerance = (u1 - u0) * relativeParameterRoundoff, vTolerance = (v1 - v0) * relativeParameterRoundoff;
    const auto close = [&](const gp_Pnt2d &a, const gp_Pnt2d &b) {
        return std::abs(a.X() - b.X()) <= uTolerance && std::abs(a.Y() - b.Y()) <= vTolerance;
    };
    std::array<bool, 4> covered{};
    TopoDS_Edge seam;
    for (TopoDS_Iterator edges(wire); edges.More(); edges.Next()) {
        if (edges.Value().ShapeType() != TopAbs_EDGE) { return false; }
        const auto &edge = TopoDS::Edge(edges.Value());
        const bool reversed = edge.Orientation() == TopAbs_REVERSED;
        if (!isOriented(edge) || !isGeometricEdge(edge)) { return false; }
        double first, last;
        const auto curve = BRep_Tool::CurveOnSurface(edge, face, first, last);
        if (curve.IsNull() || !std::isfinite(first) || !std::isfinite(last) || first >= last) { return false; }
        const auto start = curve->Value(reversed ? last : first), end = curve->Value(reversed ? first : last);
        size_t side = 0;
        while (side < corners.size() && !close(start, corners[side])) { ++side; }
        if (side == corners.size() || covered[side] || !close(end, corners[(side + 1) % corners.size()])) { return false; }
        covered[side] = true;
        const bool variesU = side % 2 == 0;
        if (variesU) {
            const auto rimCircle = fullCircleEdge(edge, Precision::PConfusion());
            if (!rimCircle) { return false; }
            rims[side / 2] = {*rimCircle, edge};
        } else {
            if (!BRep_Tool::IsClosed(edge, face) || (!seam.IsNull() && !seam.IsSame(edge))) { return false; }
            seam = edge;
        }
        if (!monotoneIsoTrim(Geom2dAdaptor_Curve(curve, first, last), variesU, (side < 2) != reversed, start,
                             variesU ? vTolerance : uTolerance)) { return false; }
    }
    return true;
}

occ::handle<Geom_BSplineSurface> naturalRoundLoftSurface(const TopoDS_Face &face, TopLoc_Location &location,
                                                        RuledSectionRims &rims, bool allowGuide = false) try {
    auto surface = ruledBSplineSurface(face, location);
    // A guided loft has a cubic span. Its full circular rims permit exact
    // natural-domain integration, avoiding adaptive integration of the
    // SameParameter trim splines. Never use the ruled bounds or moments
    // shortcuts for this surface because it can bow outside both rims.
    if (allowGuide && surface.IsNull()) {
        const auto cubic = occ::down_cast<Geom_BSplineSurface>(BRep_Tool::Surface(face, location));
        if (!cubic.IsNull() && cubic->VDegree() == 3 && cubic->NbVPoles() == 4 && cubic->IsUClosed()) {
            surface = cubic;
        }
    }
    if (!surface.IsNull() && coversNaturalRuledDomain(TopoDS::Face(face.Oriented(TopAbs_FORWARD)), *surface, rims)) {
        return surface;
    }
    return {};
} catch (const Standard_Failure &) {
    return {};
}

// OCCT's numerical surface bounds can miss a shallow extremum on a guided
// wall. Each world-axis support value for a complete circular section is
// center(t) +/- projectedRadius(t), a cubic with known stationary parameters.
std::optional<Bnd_Box> guidedCircleBounds(const TopoDS_Face &face) try {
    TopLoc_Location location;
    const auto wall = occ::down_cast<Geom_BSplineSurface>(BRep_Tool::Surface(face, location));
    if (wall.IsNull() || wall->VDegree() != 3 || wall->NbVPoles() != 4 || wall->NbVKnots() != 2
        || wall->IsVPeriodic() || !wall->IsUClosed()) { return std::nullopt; }
    RuledSectionRims rims;
    if (!coversNaturalRuledDomain(TopoDS::Face(face.Oriented(TopAbs_FORWARD)), *wall, rims)) { return std::nullopt; }

    // Recognize the exact rational circle and verify that every row is a
    // translation and uniform scaling of it, with weights constant down V.
    const auto &circle = rims[0].circle;
    const auto localCircle = circle.Transformed(location.Transformation().Inverted());
    const auto rim = occ::down_cast<Geom_BSplineCurve>(wall->VIso(wall->VKnot(1)));
    if (rim.IsNull() || !matchesRationalCircle(*rim, localCircle, 8e-13)) { return std::nullopt; }
    const int across = 1 + wall->NbUPoles() / 2;
    const gp_Vec chord(wall->Pole(1, 1), wall->Pole(across, 1));
    if (chord.Magnitude() < circle.Radius()) { return std::nullopt; }
    const gp_Vec toCenter(wall->Pole(1, 1), localCircle.Location());
    std::array<gp_Pnt, 4> centers;
    std::array<double, 4> radii;
    for (int j = 1; j <= 4; ++j) {
        const gp_Vec current(wall->Pole(1, j), wall->Pole(across, j));
        const double scale = current.Dot(chord) / chord.SquareMagnitude();
        if (!std::isfinite(scale)) { return std::nullopt; }
        for (int i = 1; i <= wall->NbUPoles(); ++i) {
            const auto pole = wall->Pole(1, j).Translated(gp_Vec(wall->Pole(1, 1), wall->Pole(i, 1)) * scale);
            if (pole.Distance(wall->Pole(i, j)) > Precision::Confusion()
                || wall->Weight(i, j) != wall->Weight(i, 1)) { return std::nullopt; }
        }
        centers[j - 1] = wall->Pole(1, j).Translated(toCenter * scale).Transformed(location.Transformation());
        radii[j - 1] = scale * circle.Radius();
    }

    const auto normal = circle.Axis().Direction();
    std::array<double, 3> low, high;
    for (int axis = 0; axis < 3; ++axis) {
        const double project = std::hypot(normal.Coord(1 + (axis + 1) % 3), normal.Coord(1 + (axis + 2) % 3));
        low[axis] = std::numeric_limits<double>::infinity();
        high[axis] = -low[axis];
        for (double sign : {-1.0, 1.0}) {
            std::array<double, 4> poles;
            for (int j = 0; j < 4; ++j) { poles[j] = centers[j].Coord(axis + 1) + sign * project * radii[j]; }
            const auto include = [&](double x) {
                low[axis] = std::min(low[axis], x);
                high[axis] = std::max(high[axis], x);
            };
            include(poles.front());
            include(poles.back());
            for (double t : cubicStationaryParameters(poles)) {
                if (t > 0 && t < 1) { include(cubicValue(poles, t)); }
            }
        }
    }
    Bnd_Box bounds;
    bounds.Update(low[0], low[1], low[2], high[0], high[1], high[2]);
    bounds.Enlarge(Precision::Confusion());
    return bounds;
} catch (const Standard_Failure &) {
    return std::nullopt;
}

bool hasCircularCap(const TopoDS_Shape &cap, const TopoDS_Edge &rim, const gp_Dir &outward) {
    gp_Pln plane;
    if (cap.NbChildren() != 1 || !supportPlane(TopoDS::Face(cap), plane)
        || !plane.Axis().Direction().IsEqual(outward, Precision::Angular())) {
        return false;
    }
    const auto wire = TopoDS_Iterator(cap).Value();
    return wire.ShapeType() == TopAbs_WIRE && wire.NbChildren() == 1 && TopoDS_Iterator(wire).Value().IsSame(rim);
}

struct CircularRuledSections {
    gp_Circ first, last;
    double height;
    double innerFirst = 0, innerLast = 0;
    // Integrate (outer - inner) * (outer + inner) directly, avoiding the
    // subtraction of two nearly equal volumes on thin-walled stock.
    double sectionWeight(double t) const {
        const double width = (1 - t) * (first.Radius() - innerFirst) + t * (last.Radius() - innerLast);
        const double sum = (1 - t) * (first.Radius() + innerFirst) + t * (last.Radius() + innerLast);
        return width * sum;
    }
    double volume() const {
        return kPi * height * (sectionWeight(0) + 4 * sectionWeight(0.5) + sectionWeight(1)) / 6;
    }
};

// Through-sections lofts can encode straight seams and trims as degree-one
// Bézier or B-spline curves. Require a single affine segment.
template <typename Curve>
bool isStraightSegment(const Curve &curve) {
    return curve.GetType() == GeomAbs_Line ||
           ((curve.GetType() == GeomAbs_BezierCurve || curve.GetType() == GeomAbs_BSplineCurve) &&
            curve.Degree() == 1 && curve.NbPoles() == 2 && !curve.IsRational() && !curve.IsPeriodic());
}

bool fullRoundWallRims(const TopoDS_Face &face, const BRepAdaptor_Surface &surface, ShapeMap &rims) {
    // STEP stores the p-curve coordinates at decimal precision. A closed seam
    // and the two full circular 3D rims below still establish complete coverage.
    if (std::abs(surface.LastUParameter() - surface.FirstUParameter() - kTwoPi) > Precision::Angular()) { return false; }
    const auto edges = mapShapes(face, TopAbs_EDGE);
    if (shapeCount(face, TopAbs_WIRE) != 1 || edges.Extent() != 3) { return false; }
    for (const auto &item : edges) {
        const auto edge = TopoDS::Edge(item);
        if (!isGeometricEdge(edge)) { return false; }
        const BRepAdaptor_Curve curve(edge);
        if (BRep_Tool::IsClosed(edge) && fullCircleEdge(curve, 1e-13)) { rims.Add(edge); }
        else if (!BRep_Tool::IsClosed(edge, face) || !isStraightSegment(curve)) { return false; }
    }
    return rims.Extent() == 2;
}

// Complete cylindrical and conical walls have affine circular sections too.
// Prove this from the trimmed solid, independent of feature history or placement.
// A partial turn, extra cut, eccentric bore or intermediate step must fall back.
std::optional<CircularRuledSections> roundStockSections(const TopoDS_Shape &solid) try {
    if (solid.NbChildren() != 1) { return std::nullopt; }
    const auto shell = TopoDS_Iterator(solid).Value();
    if (shell.ShapeType() != TopAbs_SHELL || (shell.NbChildren() != 3 && shell.NbChildren() != 4)) {
        return std::nullopt;
    }
    std::array<TopoDS_Face, 2> caps;
    std::array<ShapeMap, 2> rims;
    size_t capCount = 0, wallCount = 0;
    for (TopoDS_Iterator faces(shell); faces.More(); faces.Next()) {
        const auto face = TopoDS::Face(faces.Value());
        if (!isOriented(face)) { return std::nullopt; }
        const BRepAdaptor_Surface surface(face);
        const auto type = surface.GetType();
        if (type == GeomAbs_Plane && capCount < caps.size()) {
            caps[capCount++] = face;
            continue;
        }
        if ((type != GeomAbs_Cylinder && type != GeomAbs_Cone) || wallCount == rims.size()) { return std::nullopt; }
        auto &edges = rims[wallCount++];
        if (!fullRoundWallRims(face, surface, edges)) { return std::nullopt; }
        if (type == GeomAbs_Cone) {
            // A cone crossing its apex does not have an affine positive radius.
            const auto cone = surface.Cone();
            const auto slope = std::sin(cone.SemiAngle());
            if (cone.RefRadius() + slope * surface.FirstVParameter() <= 0 ||
                cone.RefRadius() + slope * surface.LastVParameter() <= 0) { return std::nullopt; }
        }
        const auto axis = type == GeomAbs_Cylinder ? surface.Cylinder().Axis() : surface.Cone().Axis();
        // Match each 3D rim to a distinct end of the unbroken support.
        bool matched[2] = {};
        for (const auto &edge : edges) {
            const auto ring = BRepAdaptor_Curve(TopoDS::Edge(edge)).Circle();
            const double tol = scaledRoundoff(64, std::max({1.0, ring.Radius(), ring.Location().XYZ().Modulus(),
                                                          axis.Location().XYZ().Modulus()}));
            if (!ring.Axis().IsParallel(axis, 1e-13) || gp_Lin(axis).Distance(ring.Location()) > tol) { return std::nullopt; }
            for (int j = 0; j < 2; ++j) {
                const auto point = surface.Value(0, j ? surface.LastVParameter() : surface.FirstVParameter());
                if (ring.Distance(point) <= tol && !matched[j]) { matched[j] = true; break; }
            }
        }
        if (!matched[0] || !matched[1]) { return std::nullopt; }
    }
    if (capCount != 2 || BRepCheck_Shell(TopoDS::Shell(shell)).Closed(false) != BRepCheck_NoError) {
        return std::nullopt;
    }
    std::array<std::array<gp_Circ, 2>, 2> rings;
    std::array<gp_Dir, 2> normals;
    for (size_t i = 0; i < 2; ++i) {
        gp_Pln plane;
        if (!supportPlane(caps[i], plane) || caps[i].NbChildren() != int(wallCount)) { return std::nullopt; }
        normals[i] = plane.Axis().Direction();
        bool seen[2] = {};
        for (TopoDS_Iterator wires(caps[i]); wires.More(); wires.Next()) {
            const auto &wire = wires.Value();
            if (wire.ShapeType() != TopAbs_WIRE || wire.NbChildren() != 1) { return std::nullopt; }
            const auto edge = TopoDS_Iterator(wire).Value();
            const size_t w = rims[0].Contains(edge) ? 0 : 1;
            if (w >= wallCount || seen[w] || !rims[w].Contains(edge)) { return std::nullopt; }
            seen[w] = true;
            const auto ring = BRepAdaptor_Curve(TopoDS::Edge(edge)).Circle();
            if (!ring.Axis().IsParallel(plane.Axis(), 1e-13)
                || plane.Distance(ring.Location()) > scaledRoundoff(64, std::max(1.0, ring.Location().XYZ().Modulus()))) {
                return std::nullopt;
            }
            rings[w][i] = ring;
        }
    }
    const size_t outer = wallCount == 2 && rings[1][0].Radius() > rings[0][0].Radius() ? 1 : 0;
    const auto &ends = rings[outer];
    const gp_Vec span(ends[0].Location(), ends[1].Location());
    const double height = span.Dot(gp_Vec(normals[1]));
    if (height <= 0 || !normals[0].IsOpposite(normals[1], 1e-13)) { return std::nullopt; }
    CircularRuledSections result{ends[0], ends[1], height};
    if (wallCount == 2) {
        const auto &inner = rings[1 - outer];
        for (size_t i = 0; i < 2; ++i) {
            const double tol = scaledRoundoff(64, std::max(1.0, ends[i].Location().XYZ().Modulus()));
            if (inner[i].Location().Distance(ends[i].Location()) > tol
                || inner[i].Radius() >= ends[i].Radius()) { return std::nullopt; }
        }
        result.innerFirst = inner[0].Radius();
        result.innerLast = inner[1].Radius();
    }
    return result;
} catch (const Standard_Failure &) {
    return std::nullopt;
}

std::optional<CircularRuledSections> circularRuledSections(const TopoDS_Shape &solid) try {
    if (solid.NbChildren() != 1) { return std::nullopt; }
    const auto shell = TopoDS_Iterator(solid).Value();
    if (shell.ShapeType() != TopAbs_SHELL || shell.NbChildren() != 3) { return std::nullopt; }
    TopLoc_Location location;
    RuledSectionRims rims;
    occ::handle<Geom_BSplineSurface> wall;
    std::array<TopoDS_Shape, 2> caps;
    size_t capCount = 0;
    for (TopoDS_Iterator faces(shell); faces.More(); faces.Next()) {
        if (faces.Value().ShapeType() != TopAbs_FACE) { return std::nullopt; }
        if (wall.IsNull()) {
            wall = naturalRoundLoftSurface(TopoDS::Face(faces.Value()), location, rims);
            if (!wall.IsNull()) { continue; }
        }
        if (capCount == caps.size()) { return std::nullopt; }
        caps[capCount++] = faces.Value();
    }
    if (wall.IsNull() || wall->NbVPoles() != 2 || capCount != caps.size()
        || BRepCheck_Shell(TopoDS::Shell(shell)).Closed(false) != BRepCheck_NoError) {
        return std::nullopt;
    }
    const double weightScale = wall->Weight(1, 2) / wall->Weight(1, 1);
    for (int index = 1; index <= wall->NbUPoles(); ++index) {
        if (std::abs(wall->Weight(index, 2) - weightScale * wall->Weight(index, 1))
                > scaledRoundoff(32, weightScale)) {
            return std::nullopt;
        }
    }
    const auto &start = rims[0].circle, &end = rims[1].circle;
    const auto &first = start.Position(), &last = end.Position();
    if (!first.Direction().IsEqual(last.Direction(), Precision::Angular())
        || !first.XDirection().IsEqual(last.XDirection(), Precision::Angular())) { return std::nullopt; }
    const auto toLocal = location.Transformation().Inverted();
    for (size_t index = 0; index < rims.size(); ++index) {
        const auto iso = occ::down_cast<Geom_BSplineCurve>(wall->VIso(wall->VKnot(static_cast<int>(index + 1))));
        // Recognize the same rational circles after the STEP writer rounds
        // their knots, weights, and poles to decimal notation.
        constexpr double decimalRoundoff = 8e-13;
        if (iso.IsNull() || !matchesRationalCircle(*iso, rims[index].circle.Transformed(toLocal), decimalRoundoff)) {
            return std::nullopt;
        }
    }
    const auto &normal = first.Direction();
    const gp_Vec between(first.Location(), last.Location());
    const double height = std::fma(between.X(), normal.X(), std::fma(between.Y(), normal.Y(), between.Z() * normal.Z()));
    if (!std::isfinite(height) || height == 0) { return std::nullopt; }
    const auto direction = height > 0 ? normal : normal.Reversed();
    const auto startOutward = direction.Reversed();
    if (!(hasCircularCap(caps[0], rims[0].edge, startOutward) && hasCircularCap(caps[1], rims[1].edge, direction))
        && !(hasCircularCap(caps[1], rims[0].edge, startOutward) && hasCircularCap(caps[0], rims[1].edge, direction))) {
        return std::nullopt;
    }
    // Matched circular parameters and degree one along the span give circular
    // sections with linearly changing radius, regardless of their center shift.
    return CircularRuledSections{start, end, std::abs(height)};
} catch (const Standard_Failure &) {
    return std::nullopt;
}

// Helical tooth walls have a single Bernstein span in each direction. The
// projected volume flux about mid-height is antisymmetric, so integrating
// each wall to a relative tolerance with Kronrod can chase a zero result.
// Recognize the same clamped patch after STEP converts it to a B-spline.
template <typename Surface>
bool gearRotationPatch(const Surface &surface) {
    const int n = surface.VDegree();
    // Bevel walls are linear (elevated to degree six) or log spirals.
    // Straight bevel end tangents are parallel, so use the curved section
    // itself for the axis.
    const bool bevel = n == 6 || n == 20;
    if (surface.UDegree() > 3 || (!bevel && (n < 5 || n > 13 || n % 2 == 0)) || surface.NbVPoles() != n + 1
        || surface.NbUPoles() != surface.UDegree() + 1) { return false; }
    const auto tangent = gp_Vec(surface.Pole(1, 1), surface.Pole(2, 1));
    const auto end = gp_Vec(surface.Pole(1, n + 1), surface.Pole(2, n + 1));
    if (bevel && end.SquareMagnitude() >= tangent.SquareMagnitude()) { return false; }
    const auto axis = bevel && surface.UDegree() >= 2
        ? tangent.Crossed(gp_Vec(surface.Pole(1, 1), surface.Pole(3, 1))) : tangent.Crossed(end);
    if (axis.Magnitude() < 1e-14) { return false; }
    const auto normal = axis.Normalized();
    const auto &base = surface.Pole(1, 1);
    const double width = gp_Vec(base, surface.Pole(1, n + 1)).Dot(normal);
    // A herringbone flank spans half the face width, down to 0.05 mm.
    if (std::abs(width) < 0.05 - Precision::Confusion() || std::abs(width) > 1000 + Precision::Confusion()) { return false; }
    for (int u = 1; u <= surface.NbUPoles(); ++u) {
        for (int v = 1; v <= n + 1; ++v) {
            const double z = gp_Vec(base, surface.Pole(u, v)).Dot(normal);
            if (std::abs(z - width * (v - 1) / n) > Precision::Confusion()
                || std::abs(surface.Weight(u, v) - surface.Weight(u, 1)) > 1e-12) { return false; }
        }
    }
    return true;
}

// Guided walls are a single longitudinal cubic, or a quartic when the
// section blend multiplies a cubic span. The rational weights describe
// the cross section only. STEP may store the patch as a clamped spline.
template <typename Surface>
bool guidedLoftPatch(const Surface &surface) {
    const int degree = surface.VDegree();
    if (surface.UDegree() > 2 || surface.NbUPoles() != surface.UDegree() + 1
        || surface.NbVPoles() != degree + 1) { return false; }
    if (degree == 3) { return true; }
    if (degree != 4 || surface.UDegree() != 2) { return false; }
    for (int u = 1; u <= surface.NbUPoles(); ++u) {
        for (int v = 2; v <= surface.NbVPoles(); ++v) {
            if (std::abs(surface.Weight(u, v) - surface.Weight(u, 1)) > 1e-12) { return false; }
        }
    }
    return true;
}

// A translated spline wall parallel to the integration axis has zero
// projected flux on both offset skins. Kronrod can spend minutes refining
// relative error on round-off there. Use OCCT's adaptive 2D Gauss integral
// only when one complete pole direction follows that axis.
bool axialOffset(const Geom_OffsetSurface &offset, const gp_Dir &axis) {
    auto surface = occ::down_cast<Geom_BSplineSurface>(offset.BasisSurface());
    if (surface.IsNull() || surface->IsURational() || surface->IsVRational()) return false;
    const gp_Vec normal(axis);
    for (bool alongU : {true, false}) {
        bool parallel = true;
        const int outer = alongU ? surface->NbVPoles() : surface->NbUPoles();
        const int inner = alongU ? surface->NbUPoles() : surface->NbVPoles();
        for (int i = 1; i <= outer && parallel; ++i) {
            auto pole = [&](int j) { return alongU ? surface->Pole(j,i) : surface->Pole(i,j); };
            const auto anchor = pole(1);
            for (int j = 2; j <= inner; ++j) {
                if (gp_Vec(anchor,pole(j)).Crossed(normal).SquareMagnitude() > 1e-20) {
                    parallel = false;
                    break;
                }
            }
        }
        if (parallel) return true;
    }
    return false;
}

TopoDS_Shape volumeIntegrationShape(const TopoDS_Shape &solid, gp_Pln &reference, gp_Trsf *toIntegration = nullptr,
                                     bool *preferGauss = nullptr) {
    struct RuledFace { occ::handle<Geom_BSplineSurface> surface; TopLoc_Location location; double tolerance; };
    NCollection_DataMap<TopoDS_Shape, RuledFace, TopTools_ShapeMapHasher> replacements;
    RuledSectionRims sectionRims;
    bool useGauss = false;
    for (TopExp_Explorer faces(solid, TopAbs_FACE); faces.More(); faces.Next()) {
        const auto &face = TopoDS::Face(faces.Current());
        if (replacements.IsBound(face)) { continue; }
        TopLoc_Location location;
        const auto &support = BRep_Tool::Surface(face, location);
        if (const auto spline = occ::down_cast<Geom_BSplineSurface>(support); !spline.IsNull()) {
            RuledSectionRims rims;
            TopLoc_Location naturalLocation;
            if (const auto surface = naturalRoundLoftSurface(face, naturalLocation, rims, true); !surface.IsNull()) {
                useGauss |= surface->VDegree() == 3;
                if (replacements.IsEmpty()) { sectionRims = rims; }
                replacements.Bind(face, {surface, naturalLocation, BRep_Tool::Tolerance(face)});
            } else if (!useGauss) {
                useGauss = guidedLoftPatch(*spline) || gearRotationPatch(*spline);
            }
        } else if (!useGauss) {
            // Straight and quarter-rim guide patches can have zero projected flux
            // along an entire side. Relative Kronrod refinement may never
            // converge there. Use the same 2D Gauss path as circular guides,
            // retaining the original trims, including on STEP reimport.
            if (const auto bezier = occ::down_cast<Geom_BezierSurface>(support); !bezier.IsNull()) {
                useGauss = guidedLoftPatch(*bezier) || gearRotationPatch(*bezier);
            } else if (const auto offset = occ::down_cast<Geom_OffsetSurface>(support); !offset.IsNull()) {
                useGauss = axialOffset(*offset, reference.Axis().Direction().Transformed(location.Transformation().Inverted()));
            }
        }
    }
    if (replacements.IsEmpty()) {
        if (preferGauss) { *preferGauss = useGauss; }
        return solid;
    }
    // The compound below has no shells. Keep the closed-shell requirement of
    // OCCT's solid integrator before making the face-only integration copy.
    for (TopExp_Explorer shells(solid, TopAbs_SHELL); shells.More(); shells.Next()) {
        if (BRepCheck_Shell(TopoDS::Shell(shells.Current())).Closed(false) != BRepCheck_NoError) { return solid; }
    }
    // Align the integral with the section planes. A world-axis projection of a
    // rotated shallow loft can subtract fluxes far larger than the volume.
    gp_Trsf worldToRim;
    worldToRim.SetTransformation(gp_Ax3(sectionRims[0].circle.Position()));
    const TopLoc_Location alignment(worldToRim);
    BRep_Builder builder;
    TopoDS_Compound integrated;
    builder.MakeCompound(integrated);
    try {
        for (TopExp_Explorer faces(solid, TopAbs_FACE); faces.More(); faces.Next()) {
            const auto &face = faces.Current();
            if (const auto *entry = replacements.Seek(face)) {
                const auto local = occ::down_cast<Geom_Surface>(
                    entry->surface->Transformed(worldToRim * entry->location.Transformation()));
                TopoDS_Face integration;
                builder.MakeFace(integration, local, entry->tolerance);
                integration.Orientation(face.Orientation());
                builder.Add(integrated, integration);
            } else {
                builder.Add(integrated, face.Moved(alignment));
            }
        }
    } catch (const Standard_Failure &) { return solid; }
    const auto between = gp_Vec(sectionRims[0].circle.Location(), sectionRims[1].circle.Location());
    reference = gp_Pln(gp_Pnt(0, 0, between.Dot(gp_Vec(sectionRims[0].circle.Axis().Direction())) / 2), gp_Dir(0, 0, 1));
    if (toIntegration) { *toIntegration = worldToRim; }
    if (preferGauss) { *preferGauss = useGauss; }
    return integrated;
}

struct SolidMoments {
    double volume;
    gp_Pnt centroid;
    gp_Mat inertia;
};

// Parallel-axis tensor per unit mass. Summing the other two squares
// avoids cancellation for long stock almost aligned to a coordinate axis.
double parallelAxisTerm(const gp_Vec &offset, int i, int j) {
    if (i != j) { return -offset.Coord(i) * offset.Coord(j); }
    const double a = offset.Coord(i % 3 + 1), b = offset.Coord((i + 1) % 3 + 1);
    return a * a + b * b;
}

SolidMoments circularRuledMoments(const CircularRuledSections &sections) {
    const double a = sections.first.Radius(), b = sections.last.Radius();
    // Simpson is exact for both the area and its first moment.
    const double mid = sections.sectionWeight(0.5), end = sections.sectionWeight(1);
    const double mean = (2 * mid + end) / (sections.sectionWeight(0) + 4 * mid + end);
    const gp_Vec span(sections.first.Location(), sections.last.Location());
    const gp_XYZ normal = sections.first.Axis().Direction().XYZ();
    const double offset = std::sqrt(3.0 / 5) / 2;
    const std::array<double, 3> stations{0.5 - offset, 0.5, 0.5 + offset};
    constexpr std::array<double, 3> weights{5.0 / 18, 4.0 / 9, 5.0 / 18};
    gp_Mat inertia(0, 0, 0, 0, 0, 0, 0, 0, 0);
    // Radius and center are affine in station; each tensor term has degree <= 4.
    for (size_t s = 0; s < stations.size(); ++s) {
        const double t = stations[s], radius = a + (b - a) * t;
        const double inner = sections.innerFirst + (sections.innerLast - sections.innerFirst) * t;
        const double mass = kPi * sections.sectionWeight(t) * sections.height * weights[s];
        const double disc = mass * (radius * radius + inner * inner) / 4;
        const gp_Vec delta = span * (t - mean);
        for (int i = 1; i <= 3; ++i) {
            for (int j = i; j <= 3; ++j) {
                const double k = i == j ? 1 : 0;
                const double total = inertia.Value(i, j) + disc * (k + normal.Coord(i) * normal.Coord(j))
                    + mass * parallelAxisTerm(delta, i, j);
                inertia.SetValue(i, j, total);
                inertia.SetValue(j, i, total);
            }
        }
    }
    return {sections.volume(), sections.first.Location().Translated(span * mean), inertia};
}

bool validSolidMoments(const SolidMoments &moments, const Bnd_Box &bounds) {
    if (!std::isfinite(moments.volume) || moments.volume <= 0 || !isFinite(toPoint(moments.centroid))
        || bounds.IsOut(moments.centroid)) { return false; }
    for (int i = 1; i <= 3; ++i) {
        if (moments.inertia.Value(i, i) <= 0) { return false; }
        for (int j = 1; j <= 3; ++j) {
            if (!std::isfinite(moments.inertia.Value(i, j))) { return false; }
        }
    }
    return true;
}

SolidMoments worldMoments(const GProp_GProps &props, const gp_Trsf &toWorld) {
    const gp_Mat rotation = toWorld.VectorialPart();
    return {props.Mass(), props.CentreOfMass().Transformed(toWorld),
            rotation * props.MatrixOfInertia() * rotation.Transposed()};
}

// OCCT integrates trims in surface coordinates. Require straight pcurves
// as well as planar supports before using fixed-order Gaussian quadrature.
bool hasPlanarPolygonFaces(const TopoDS_Shape &solid) try {
    for (TopExp_Explorer faces(solid, TopAbs_FACE); faces.More(); faces.Next()) {
        const auto &face = TopoDS::Face(faces.Current());
        if (BRepAdaptor_Surface(face, false).GetType() != GeomAbs_Plane) { return false; }
        for (TopExp_Explorer edges(face, TopAbs_EDGE); edges.More(); edges.Next()) {
            const auto &edge = TopoDS::Edge(edges.Current());
            double first, last;
            const auto curve = BRep_Tool::CurveOnSurface(edge, face, first, last);
            if (curve.IsNull() || !std::isfinite(first) || !std::isfinite(last) || first >= last ||
                !isStraightSegment(Geom2dAdaptor_Curve(curve, first, last))) { return false; }
        }
    }
    return true;
} catch (const Standard_Failure &) {
    return false;
}

// A through-bored casting or spur gear can have hundreds of faces but a
// constant cross-section. Require two opposite plane caps and every other
// support parallel to the same direction. Steps, pockets, helixes, tapers
// and cross-drilling must use the general integrator.
std::optional<SolidMoments> prismMoments(const TopoDS_Shape &solid, const Bnd_Box &bounds,
                                         double verifiedVolume, double &area) try {
    if (solid.NbChildren() != 1) { return std::nullopt; }
    const auto shell = TopoDS_Iterator(solid).Value();
    if (shell.ShapeType() != TopAbs_SHELL || !BRep_Tool::IsClosed(shell)) { return std::nullopt; }
    std::optional<gp_Dir> axis;
    for (TopExp_Explorer it(solid, TopAbs_FACE); it.More(); it.Next()) {
        if (!isOriented(it.Current())) { return std::nullopt; }
        const BRepAdaptor_Surface surface(TopoDS::Face(it.Current()), false);
        const auto type = surface.GetType();
        if (type == GeomAbs_Plane) { continue; }
        if (type != GeomAbs_Cylinder && type != GeomAbs_SurfaceOfExtrusion) { return std::nullopt; }
        const auto direction = type == GeomAbs_Cylinder ? surface.Cylinder().Axis().Direction() : surface.Direction();
        if (axis && !axis->IsParallel(direction, 1e-14)) { return std::nullopt; }
        axis = direction;
    }
    if (!axis) { return std::nullopt; }
    TopoDS_Face caps[2];
    gp_Pnt ends[2];
    for (TopExp_Explorer it(solid, TopAbs_FACE); it.More(); it.Next()) {
        const auto &face = TopoDS::Face(it.Current());
        const BRepAdaptor_Surface surface(face, false);
        if (surface.GetType() != GeomAbs_Plane) { continue; }
        gp_Pln plane;
        if (!supportPlaneFromAdaptor(face, surface, GeomAbs_Plane, plane)) { return std::nullopt; }
        const auto normal = plane.Axis().Direction();
        const double dot = normal.Dot(*axis);
        if (std::abs(dot) <= 1e-14) { continue; }
        const int side = dot > 0 ? 1 : 0;
        if (!caps[side].IsNull() || !normal.IsParallel(*axis, 1e-14)) { return std::nullopt; }
        caps[side] = face;
        ends[side] = plane.Location();
    }
    if (caps[0].IsNull() || caps[1].IsNull()) { return std::nullopt; }
    const gp_Vec direction(*axis);
    const double depth = gp_Vec(ends[0], ends[1]).Dot(direction);
    if (!(depth > Precision::Confusion())) { return std::nullopt; }
    double perimeter = 0;
    for (TopExp_Explorer it(caps[0], TopAbs_EDGE); it.More(); it.Next()) {
        const BRepAdaptor_Curve curve(TopoDS::Edge(it.Current()));
        if (!isStraightSegment(curve) && curve.GetType() != GeomAbs_Circle &&
            !(curve.GetType() == GeomAbs_BezierCurve && curve.Degree() <= 3 && !curve.IsRational())) {
            return std::nullopt;
        }
        perimeter += GCPnts_AbscissaPoint::Length(curve, 1e-10);
    }
    const auto local = localCenterLocation(gp_Vec((bounds.CornerMin().XYZ() + bounds.CornerMax().XYZ()) * 0.5));
    GProp_GProps cap;
    const double error = BRepGProp::SurfaceProperties(caps[0].Moved(local), cap, 1e-12, true);
    const double volume = cap.Mass() * depth;
    if (!(error >= 0 && error <= 1e-10 && std::abs(volume - verifiedVolume) <= 1e-10 * verifiedVolume)) {
        return std::nullopt;
    }
    // Integrate the centroidal tensor along the extrusion direction.
    auto inertia = cap.MatrixOfInertia() * depth;
    const double axial = volume * depth * depth / 12;
    for (int i = 1; i <= 3; ++i) {
        for (int j = 1; j <= 3; ++j) {
            inertia.SetValue(i, j, inertia.Value(i, j) + axial * parallelAxisTerm(direction, i, j));
        }
    }
    const auto start = cap.CentreOfMass().Transformed(local.Transformation().Inverted());
    const SolidMoments result{volume, start.Translated(direction * (depth / 2)), inertia};
    if (!validSolidMoments(result, bounds) || !std::isfinite(perimeter) || perimeter <= 0) { return std::nullopt; }
    area = 2 * cap.Mass() + depth * perimeter;
    return result;
} catch (const Standard_Failure &) {
    return std::nullopt;
}

std::optional<SolidMoments> integrateSolidMoments(const TopoDS_Shape &solid, const Bnd_Box &bounds, bool polygonal, double studyVolume) {
    const auto minimum = bounds.CornerMin(), maximum = bounds.CornerMax();
    const auto toLocal = localCenterLocation(gp_Vec((minimum.XYZ() + maximum.XYZ()) * 0.5));
    // Keep OCCT's inertia accumulator root location at the local origin.
    TopoDS_Compound local;
    const BRep_Builder builder;
    builder.MakeCompound(local);
    builder.Add(local, solid.Moved(toLocal));
    const auto toWorld = toLocal.Transformation().Inverted();
    if (polygonal) {
        // The four Gauss nodes per direction used on planes integrate the
        // polynomial moments exactly. Relative Kronrod refinement can stall
        // on nearly zero projected flux after a quarter-turn placement.
        GProp_GProps exact;
        BRepGProp::VolumeProperties(local, exact, true);
        const auto result = worldMoments(exact, toWorld);
        if (validSolidMoments(result, bounds)) { return result; }
    }
    // MOD-156. Near-zero flux through a trimmed face can keep Kronrod
    // subdividing long after convergence. For sampled dynamics, try adaptive
    // Gaussian integration near the solid and check against the volume from
    // the model evaluator. Retain the normal metrology path on disagreement.
    if (studyVolume > 0) {
        GProp_GProps estimate;
        const double error = BRepGProp::VolumeProperties(local, estimate, 1e-9, true);
        const auto result = worldMoments(estimate, toWorld);
        if (std::isfinite(error) && error >= 0 && error <= 1e-7 &&
            std::abs(result.volume - studyVolume) <= studyVolume * 1e-7 &&
            validSolidMoments(result, bounds)) { return result; }
    }
    // Project perpendicular to the shortest dimension to avoid cancellation on thin stock.
    const auto span = maximum.XYZ() - minimum.XYZ();
    const gp_Dir axis = span.X() < span.Z() && span.X() <= span.Y() ? gp_Dir(1, 0, 0)
        : span.Y() < span.Z() ? gp_Dir(0, 1, 0) : gp_Dir(0, 0, 1);
    gp_Pln plane(gp_Pnt(0, 0, 0), axis);
    gp_Trsf toIntegration;
    bool useGauss = false;
    const auto integration = volumeIntegrationShape(local, plane, &toIntegration, &useGauss);
    GProp_GProps props;
    const double error = useGauss ? BRepGProp::VolumeProperties(integration, props, 1e-10, integration.IsSame(local))
                                : BRepGProp::VolumePropertiesGK(integration, props, plane,
                                                        1e-10, integration.IsSame(local), true, true, true);
    if (std::isfinite(error) && error >= 0) {
        const auto result = worldMoments(props, toWorld * toIntegration.Inverted());
        if (validSolidMoments(result, bounds)) { return result; }
    }
    BRepGProp::VolumeProperties(local, props, 1e-10, true);
    const auto result = worldMoments(props, toWorld);
    return validSolidMoments(result, bounds) ? std::optional<SolidMoments>(result) : std::nullopt;
}
}

MCGStatus properties(const TopoDS_Shape &shape, MCGProperties &result, double coordinateLimit, MCGCode emptyCode,
                     std::optional<double> rigidVolume) {
    if (shape.IsNull()) { return status(emptyCode, "The shape contains no closed solid."); }
    if (!BRepCheck_Analyzer(shape).IsValid()) { return status(MCG_INVALID_SHAPE, "The shape failed OCCT topology validation."); }
    const auto solids = mapShapes(shape, TopAbs_SOLID);
    if (solids.IsEmpty()) { return status(emptyCode, "The shape contains no closed solid."); }
    Bnd_Box bounds;
    for (int index = 1; index <= solids.Extent(); ++index) {
        const auto &solid = solids(index);
        const auto solidBounds = solidGeometryBounds(solid);
        if (solidBounds.IsVoid() || solidBounds.IsOpen()) { return status(MCG_INVALID_SHAPE, "The shape has unbounded properties."); }
        std::optional<double> mass = solids.Extent() == 1 ? rigidVolume : std::nullopt;
        if (!mass) {
            if (const auto sections = circularRuledSections(solid)) { mass = sections->volume(); }
        }
        if (!mass) {
            const auto first = solidBounds.CornerMin(), last = solidBounds.CornerMax();
            // Integrate about a local plane. OCCT's point-based integral can lose
            // a small cut's volume on trimmed periodic surfaces.
            const gp_Pln reference(first.Translated(gp_Vec(first, last) * 0.5), gp_Dir(0, 0, 1));
            GProp_GProps volume;
            auto integrationReference = reference;
            bool useGauss = false;
            const auto integration = volumeIntegrationShape(solid, integrationReference, nullptr, &useGauss);
            const bool usesNaturalDomain = !integration.IsSame(solid);
            // On symmetric walls the projected flux can vanish and
            // relative-error refinement in the Kronrod integrator stalls.
            // Integrate the verified natural domain using 2D Gauss instead.
            double error = useGauss ? BRepGProp::VolumeProperties(integration, volume, 1e-10, !usesNaturalDomain)
                                  : BRepGProp::VolumePropertiesGK(integration, volume, integrationReference, 1e-12, !usesNaturalDomain, true);
            if (usesNaturalDomain && (!std::isfinite(error) || error < 0 || !std::isfinite(volume.Mass()) || volume.Mass() <= 0)) {
                error = BRepGProp::VolumePropertiesGK(solid, volume, reference, 1e-12, true, true);
            }
            if (!std::isfinite(error) || error < 0 || !std::isfinite(volume.Mass())) {
                BRepGProp::VolumeProperties(solid, volume, true);
            }
            mass = volume.Mass();
        }
        if (!std::isfinite(*mass) || *mass <= 0) { return status(MCG_INVALID_SHAPE, "A solid has no finite positive volume."); }
        result.volume += *mass;
        bounds.Add(solidBounds);
    }
    if (!std::isfinite(result.volume) || bounds.IsVoid() || bounds.IsOpen()) {
        return status(MCG_INVALID_SHAPE, "The shape has unbounded properties.");
    }
    result.solidCount = static_cast<size_t>(solids.Extent());
    result.minimum = toPoint(bounds.CornerMin());
    result.maximum = toPoint(bounds.CornerMax());
    return inEnvelope(result.minimum, coordinateLimit) && inEnvelope(result.maximum, coordinateLimit)
        ? status() : status(MCG_INVALID_SHAPE, "The shape exceeds the modeling envelope.");
}

// Only a direct rigid location on the very same verified topology can
// inherit validation. Recompute the exact world bounds and enforce the
// modeling envelope even for translations. A rebuilt shape needs properties().
MCGStatus locateVerifiedSolid(const MCGShape &source, const TopLoc_Location &location,
                              MCGShape &placed, MCGProperties &result, bool exactBounds) {
    const auto &transform = location.Transformation();
    if (!source.verified || !source.verified->shape.IsEqual(source.solid) || source.verified->value.solidCount != 1
        || transform.IsNegative() || transform.ScaleFactor() != 1) {
        return status(MCG_INVALID_INPUT, "A verified solid and rigid placement are required.");
    }
    placed.solid = source.solid.Moved(location);
    // A probe never publishes dimensions. For an upright helical gear use
    // the conservative tooth cylinder instead of solving extrema on hundreds
    // of Bezier walls at every angle. Keep the exact axial extent, and use
    // the normal bounds near the modeling limit to avoid false rejections.
    if (!exactBounds && source.gear && source.gear->source.IsEqual(source.solid) &&
        transform.Value(3,1) == 0 && transform.Value(3,2) == 0 && transform.Value(3,3) == 1) {
        const auto t = transform * source.gear->placement;
        if (t.Value(3,1) == 0 && t.Value(3,2) == 0 && t.Value(3,3) == 1) {
            const double x = t.Value(1,4), y = t.Value(2,4), r = source.gear->profile->outerBound();
            result = source.verified->value;
            result.minimum = {x-r, y-r, result.minimum.z + transform.Value(3,4)};
            result.maximum = {x+r, y+r, result.maximum.z + transform.Value(3,4)};
            if (inEnvelope(result.minimum, kEnvelopeLimit) && inEnvelope(result.maximum, kEnvelopeLimit)) {
                placed.rigidVolume = result.volume;
                placed.remember(result);
                return status();
            }
        }
    }
    const auto solid = placed.solid.ShapeType() == TopAbs_SOLID ? placed.solid : mapShapes(placed.solid, TopAbs_SOLID)(1);
    const auto bounds = solidGeometryBounds(solid);
    if (bounds.IsVoid() || bounds.IsOpen()) { return status(MCG_INVALID_SHAPE, "The shape has unbounded properties."); }
    result = source.verified->value;
    result.minimum = toPoint(bounds.CornerMin());
    result.maximum = toPoint(bounds.CornerMax());
    if (!inEnvelope(result.minimum, kEnvelopeLimit) || !inEnvelope(result.maximum, kEnvelopeLimit)) {
        return status(MCG_INVALID_SHAPE, "The shape exceeds the modeling envelope.");
    }
    placed.rigidVolume = result.volume;
    placed.remember(result);
    return status();
}

MCGStatus properties(const MCGShape &shape, MCGProperties &result, MCGCode emptyCode) {
    if (shape.verified && shape.verified->shape.IsEqual(shape.solid)) {
        result = shape.verified->value;
        return status();
    }
    MCGProperties measured{};
    const auto check = properties(shape.solid, measured, kEnvelopeLimit, emptyCode, shape.rigidVolume);
    if (check.code == MCG_OK) {
        shape.remember(measured);
        result = measured;
    }
    return check;
}

MCGStatus publish(TopoDS_Shape shape, MCGShape **out) {
    MCGProperties result{};
    const auto check = properties(shape, result);
    if (check.code == MCG_OK) {
        *out = new MCGShape{std::move(shape)};
        (*out)->remember(result);
    }
    return check;
}

bool sewClosedSolid(BRepBuilderAPI_Sewing &sewing, TopoDS_Solid &solid, bool orient, int expectedFaceCount,
                    bool requireShellRoot) {
    sewing.Perform();
    const auto &sewed = sewing.SewedShape();
    if (sewed.IsNull() || sewing.NbFreeEdges() || sewing.NbMultipleEdges() || sewing.NbDeletedFaces()) { return false; }
    const auto shells = requireShellRoot ? ShapeMap{} : mapShapes(sewed, TopAbs_SHELL);
    if (requireShellRoot ? sewed.ShapeType() != TopAbs_SHELL : shells.Extent() != 1) { return false; }
    const auto shell = TopoDS::Shell(requireShellRoot ? sewed : shells(1));
    if (expectedFaceCount > 0 && mapShapes(shell, TopAbs_FACE).Extent() != expectedFaceCount) { return false; }
    solid = BRepBuilderAPI_MakeSolid(shell).Solid();
    return !orient || BRepLib::OrientClosedSolid(solid);
}

MCGStatus publishTaggedSolid(const TopoDS_Shape &solid, std::string_view tagSeed, MCGShape **out,
                             const MCGProperties *known) {
    MCGProperties props = known ? *known : MCGProperties{};
    if (!known) { if (const auto checked = properties(solid, props); checked.code != MCG_OK) { return checked; } }
    auto shape = std::make_unique<MCGShape>();
    shape->solid = solid; shape->remember(props);
    tagImportedShape(*shape, reinterpret_cast<const uint8_t *>(tagSeed.data()), tagSeed.size());
    *out = shape.release();
    return status();
}

std::array<int, 3> facetNodes(const Poly_Triangle &triangle, bool reverse) {
    std::array<int, 3> nodes;
    triangle.Get(nodes[0], nodes[1], nodes[2]);
    if (reverse) { std::swap(nodes[1], nodes[2]); }
    return nodes;
}

class PlanarRangeSplitter : public BRepMesh_DefaultRangeSplitter {
protected:
    void computeTolerance(double lengthU, double lengthV) override {
        BRepMesh_DefaultRangeSplitter::computeTolerance(lengthU, lengthV);
        // OCCT's range-scaled tolerance can merge the vertices of a small
        // opening on a large face. Planar UV coordinates are in millimeters.
        constexpr double maximumWeld = 0.00001;
        myTolerance.first = std::min(myTolerance.first, maximumWeld);
        myTolerance.second = std::min(myTolerance.second, maximumWeld);
    }
};

class PlanarMeshFactory : public BRepMesh_MeshAlgoFactory {
public:
    occ::handle<IMeshTools_MeshAlgo> GetAlgo(GeomAbs_SurfaceType type,
                                           const IMeshTools_Parameters &parameters) const override {
        if (type == GeomAbs_Plane) {
            return new BRepMesh_DelaunayNodeInsertionMeshAlgo<PlanarRangeSplitter, BRepMesh_DelaunayBaseMeshAlgo>();
        }
        return BRepMesh_MeshAlgoFactory::GetAlgo(type, parameters);
    }
};

bool appendFace(MCGMesh &mesh, const TopoDS_Face &face, uint32_t key) {
    TopLoc_Location location;
    const auto &triangles = BRep_Tool::Triangulation(face, location);
    if (triangles.IsNull() || triangles->NbTriangles() == 0) { return false; }
    BRepLib_ToolTriangulatedShape::ComputeNormals(face, triangles);
    const auto firstVertex = mesh.vertices.size();
    if (static_cast<size_t>(triangles->NbNodes()) > std::numeric_limits<uint32_t>::max() - firstVertex) { return false; }
    const gp_Trsf transform = location.Transformation();
    const bool reversed = face.Orientation() == TopAbs_REVERSED;
    mesh.vertices.reserve(firstVertex + static_cast<size_t>(triangles->NbNodes()));
    for (int index = 1; index <= triangles->NbNodes(); ++index) {
        const auto world = toPoint(triangles->Node(index).Transformed(transform));
        if (!inEnvelope(world)) { return false; }
        const auto local = relativePoint(world, mesh.origin);
        gp_Dir n = triangles->Normal(index).Transformed(transform);
        if (reversed) { n.Reverse(); }
        mesh.vertices.push_back({local.x, local.y, local.z,
                                 static_cast<float>(n.X()), static_cast<float>(n.Y()), static_cast<float>(n.Z())});
    }
    const bool reverseWinding = reversed != transform.IsNegative();
    const auto triangleCount = static_cast<size_t>(triangles->NbTriangles());
    mesh.indices.reserve(mesh.indices.size() + triangleCount * 3);
    mesh.faceKeys.reserve(mesh.faceKeys.size() + triangleCount);
    for (int index = 1; index <= triangles->NbTriangles(); ++index) {
        for (int vertex : facetNodes(triangles->Triangle(index), reverseWinding)) {
            mesh.indices.push_back(static_cast<uint32_t>(firstVertex + vertex - 1));
        }
        mesh.faceKeys.push_back(key);
    }
    return true;
}

struct STLNode { MCGPoint world; MCGSTLPoint rounded; };
using STLVertex = std::array<float, 3>;
using STLEdge = std::pair<STLVertex, STLVertex>;

struct STLEdgeHash {
    size_t operator()(const STLEdge &edge) const {
        size_t hash = 0;
        for (const auto *end : {&edge.first, &edge.second}) {
            for (const float coordinate : *end) {
                hash ^= std::hash<float>{}(coordinate) + 0x9e3779b9 + (hash << 6) + (hash >> 2);
            }
        }
        return hash;
    }
};

class STLBoundaries {
    struct Incidence { MCGPoint sourceStart, sourceEnd; unsigned count = 1; bool merged = false; };
    std::unordered_map<STLEdge, Incidence, STLEdgeHash> edges;
    static bool sameSourcePoint(MCGPoint a, MCGPoint b) {
        return std::max({std::abs(a.x - b.x), std::abs(a.y - b.y), std::abs(a.z - b.z)}) <= Precision::Confusion();
    }
public:
    bool merges(const STLNode &a, const STLNode &b) {
        const STLVertex first{a.rounded.x, a.rounded.y, a.rounded.z}, second{b.rounded.x, b.rounded.y, b.rounded.z};
        const bool ordered = first < second;
        const auto start = ordered ? a.world : b.world, end = ordered ? b.world : a.world;
        const auto [record, added] = edges.try_emplace(std::minmax(first, second), Incidence{start, end});
        if (added) { return false; }
        auto &edge = record->second;
        edge.merged |= !sameSourcePoint(start, edge.sourceStart) || !sameSourcePoint(end, edge.sourceEnd);
        return ++edge.count > 2 && edge.merged;
    }
};

MCGStatus appendSTLFace(MCGSTLMesh &mesh, STLBoundaries &boundaries, const TopoDS_Face &face,
                        stl::Coordinates *precision = nullptr, stl::Cancellation cancel = {}) {
    TopLoc_Location location;
    const auto &triangles = BRep_Tool::Triangulation(face, location);
    if (triangles.IsNull() || triangles->NbTriangles() == 0) {
        return status(MCG_KERNEL_ERROR, "A face could not be tessellated for STL.");
    }
    const auto transform = location.Transformation();
    const bool reverseWinding = (face.Orientation() == TopAbs_REVERSED) != transform.IsNegative();
    std::vector<STLNode> worldNodes;
    worldNodes.reserve(static_cast<size_t>(triangles->NbNodes()));
    for (int index = 1; index <= triangles->NbNodes(); ++index) {
        if (precision && index % 256 == 0 && cancel.cancelled()) { return stl::cancelledProof(); }
        const auto world = toPoint(triangles->Node(index).Transformed(transform));
        if (!inEnvelope(world)) { return status(MCG_INVALID_SHAPE, "An STL vertex exceeds the modeling envelope."); }
        const MCGSTLPoint rounded{static_cast<float>(world.x), static_cast<float>(world.y), static_cast<float>(world.z)};
        worldNodes.push_back({world, precision ? precision->weld(rounded) : rounded});
    }

    if (!precision) { mesh.facets.reserve(mesh.facets.size() + static_cast<size_t>(triangles->NbTriangles())); }
    for (int index = 1; index <= triangles->NbTriangles(); ++index) {
        if (precision && index % 256 == 0 && cancel.cancelled()) { return stl::cancelledProof(); }
        const auto [i, j, k] = facetNodes(triangles->Triangle(index), reverseWinding);
        const auto a = triangles->Node(i), b = triangles->Node(j), c = triangles->Node(k);
        const gp_Vec ab(a, b), ac(a, c);
        const double longestEdge = std::max({ab.Magnitude(), ac.Magnitude(), b.Distance(c)});
        const double scale = std::max({1.0, a.XYZ().Modulus(), b.XYZ().Modulus(), c.XYZ().Modulus()});
        const double roundoff = scaledRoundoff(64, scale);
        // Pole and seam nodes in the source triangulation can coincide within
        // double-precision roundoff. Their zero-area facets carry no surface.
        if (ab.Crossed(ac).Magnitude() <= roundoff * longestEdge) { continue; }

        const auto &na = worldNodes[i - 1], &nb = worldNodes[j - 1], &nc = worldNodes[k - 1];
        const auto &qa = na.rounded, &qb = nb.rounded, &qc = nc.rounded;
        const gp_Pnt wa(qa.x, qa.y, qa.z), wb(qb.x, qb.y, qb.z), wc(qc.x, qc.y, qc.z);
        const auto roundedNormal = gp_Vec(wa, wb).Crossed(gp_Vec(wa, wc));
        const auto sourceNormal = ab.Transformed(transform).Crossed(ac.Transformed(transform));
        if (roundedNormal.Dot(sourceNormal) <= 0) {
            return status(MCG_INVALID_SHAPE, "STL precision would collapse or reverse triangles. Export as STEP to preserve the geometry.");
        }
        // Separate walls can share rounded edges while every individual face
        // still has positive area and its original winding.
        if (boundaries.merges(na, nb) || boundaries.merges(nb, nc) || boundaries.merges(nc, na)) {
            return status(MCG_INVALID_SHAPE, "STL precision would merge solid boundaries. Export as STEP to preserve the geometry.");
        }
        if (precision) {
            for (const auto *node : {&na, &nb, &nc}) { precision->measure(node->world, node->rounded); }
        }
        const auto norm = roundedNormal.Magnitude();
        mesh.facets.push_back({{static_cast<float>(roundedNormal.X() / norm), static_cast<float>(roundedNormal.Y() / norm),
                                static_cast<float>(roundedNormal.Z() / norm)}, qa, qb, qc});
    }
    return status();
}

struct STLDeflections { double linear, angular; };

STLDeflections stlDeflections(MCGSTLQuality quality) {
    switch (quality) {
    case MCG_STL_STANDARD: return {0.1, 0.25};
    case MCG_STL_FINE: return {0.025, 0.125};
    default: return {};
    }
}

MCGStatus stlMeshingParameters(MCGSTLQuality quality, IMeshTools_Parameters &parameters) {
    const auto [linear, angular] = stlDeflections(quality);
    if (linear <= 0 || angular <= 0) { return status(MCG_INVALID_INPUT, "Choose Standard or Fine STL quality."); }
    parameters.Deflection = parameters.DeflectionInterior = linear;
    parameters.Angle = parameters.AngleInterior = angular;
    return status();
}

MCGStatus stlNativeShellVolumes(const ShapeMap &shells, double expectedVolume, stl::Cancellation cancel,
                              std::vector<double> &volumes) {
    if (shells.Extent() == 1) { volumes.push_back(expectedVolume); return status(); }
    for (const auto &shell : shells) {
        if (cancel.cancelled()) { return stl::cancelledProof(); }
        const auto bounds = solidGeometryBounds(shell);
        if (bounds.IsVoid() || bounds.IsOpen() || BRepCheck_Shell(TopoDS::Shell(shell)).Closed(false) != BRepCheck_NoError) {
            return status(MCG_INVALID_SHAPE, "A STL needs the native solid's closed shells.");
        }
        const auto low = bounds.CornerMin(), high = bounds.CornerMax();
        const gp_Pln plane(low.Translated(gp_Vec(low, high) * 0.5), gp_Dir(0, 0, 1));
        GProp_GProps measured;
        const double error = BRepGProp::VolumePropertiesGK(shell, measured, plane, 1e-10, false, true);
        if (!std::isfinite(error) || error < 0) { BRepGProp::VolumeProperties(shell, measured, 1e-10, false); }
        if (!std::isfinite(measured.Mass()) || measured.Mass() == 0) {
            return status(MCG_INVALID_SHAPE, "A STL needs a measurable signed volume for each native shell.");
        }
        volumes.push_back(measured.Mass());
    }
    return status();
}

bool hasCurvedEdgeBelowDeflection(const TopoDS_Shape &shape, double deflection) {
    const double thresholdSq = deflection * deflection;
    const auto edges = mapShapes(shape, TopAbs_EDGE);
    for (int index = 1; index <= edges.Extent(); ++index) {
        const auto edge = TopoDS::Edge(edges(index));
        if (!isGeometricEdge(edge)) { continue; }
        const BRepAdaptor_Curve curve(edge);
        if (curve.GetType() == GeomAbs_Line) { continue; }
        const double first = curve.FirstParameter(), last = curve.LastParameter();
        if (std::isfinite(first) && std::isfinite(last)) {
            const auto a = curve.Value(first), m = curve.Value(0.5 * (first + last)), b = curve.Value(last);
            if (a.SquareDistance(b) > thresholdSq || a.SquareDistance(m) > thresholdSq || m.SquareDistance(b) > thresholdSq) {
                continue;
            }
        }
        Bnd_Box bounds;
        BRepBndLib::AddOptimal(edge, bounds, false, false);
        if (!bounds.IsVoid() && !bounds.IsOpen() && bounds.SquareExtent() <= thresholdSq) { return true; }
    }
    return false;
}

struct DisplayMeshLimit {
    size_t maximumTriangleCount = 0;
    occ::handle<CancelProgress> progress;

    bool cancelled() const { return isCancelled(progress); }
};

MCGStatus cancelledTessellation() { return status(MCG_CANCELLED, "The display tessellation was canceled."); }

// A coil wall is one closed-U spline spanning many turns. Unstructured UV
// triangulation can bridge the bore or an entire bend. Join neighboring rings
// instead, with identical subdivisions for the two walls and their end caps.
MCGStatus meshCoil(const MCGShape::CoilGrid &grid, const ShapeMap &faces, const BRepBuilderAPI_Copy &copy,
                   const IMeshTools_Parameters &parameters, const DisplayMeshLimit &limit) {
    const bool hollow = grid.faces[3] != 0;
    // Reserve half the linear error for each direction (sagitta <= R * step^2 / 8).
    // Also limit the change of normal along a chord, even on very small sections.
    const auto step = [&](double scale) {
        return std::min({0.5 * parameters.Angle, 2 * std::sqrt(parameters.Deflection / scale), kPi / 12});
    };
    const double sides = std::ceil(kTwoPi / step(grid.wireRadius));
    const double spans = std::ceil(grid.angle / step(grid.bendScale));
    const double count = (hollow ? 4 : 2) * sides * (spans + 1);
    if (count > std::numeric_limits<int>::max() || (limit.maximumTriangleCount && count > limit.maximumTriangleCount)) {
        return status(MCG_MESH_BUDGET_EXCEEDED, "The coil exceeds its triangle budget.");
    }
    const int n = static_cast<int>(sides), rows = static_cast<int>(spans);
    const auto faceAt = [&](int i) { return TopoDS::Face(copy.ModifiedShape(faces(static_cast<int>(grid.faces[i])))); };
    BRep_Builder builder;
    std::array<std::vector<gp_Pnt>, 2> rims;
    for (int wall = 0; wall < (hollow ? 2 : 1); ++wall) {
        const auto face = faceAt(2 + wall);
        TopLoc_Location location;
        const auto &surface = BRep_Tool::Surface(face, location);
        double u0, u1, v0, v1;
        surface->Bounds(u0, u1, v0, v1);
        const occ::handle<Poly_Triangulation> mesh = new Poly_Triangulation(n * (rows + 1), 2 * n * rows, true);
        int triangle = 0;
        for (int j = 0; j <= rows; ++j) {
            if (limit.cancelled()) { return cancelledTessellation(); }
            const double v = v0 + (v1 - v0) * j / rows;
            for (int i = 0; i < n; ++i) {
                const double u = u0 + (u1 - u0) * i / n;
                const auto point = surface->Value(u, v);
                const int a = j * n + i + 1, b = j * n + (i + 1) % n + 1;
                mesh->SetNode(a, point);
                mesh->SetUVNode(a, gp_Pnt2d(u, v));
                if (j == 0 || j == rows) {
                    rims[j == rows].push_back(point.Transformed(location.Transformation()));
                }
                if (j == rows) { continue; }
                mesh->SetTriangle(++triangle, Poly_Triangle(a, b, b + n));
                mesh->SetTriangle(++triangle, Poly_Triangle(a, b + n, a + n));
            }
        }
        builder.UpdateFace(face, mesh);
    }
    // Reuse the actual end nodes, including at the wrap. Independent circle
    // sampling would leave cracks when facets are rounded to Float32 for STL.
    for (int end = 0; end < 2; ++end) {
        if (limit.cancelled()) { return cancelledTessellation(); }
        const auto face = faceAt(end);
        const auto &points = rims[end];
        const auto local = face.Location().Transformation().Inverted();
        // A mirrored cap has an indirect frame, so take the UV normal.
        const auto axes = BRepAdaptor_Surface(face).Plane().Position();
        const auto normal = axes.XDirection().Crossed(axes.YDirection());
        const occ::handle<Poly_Triangulation> cap =
            new Poly_Triangulation(hollow ? 2 * n : n + 1, hollow ? 2 * n : n, false, true);
        for (int i = 0; i < static_cast<int>(points.size()); ++i) { cap->SetNode(i + 1, points[i].Transformed(local)); }
        for (int i = 1; i <= cap->NbNodes(); ++i) { cap->SetNormal(i, normal.Transformed(local)); }
        const bool flip = gp_Vec(points[0], points[1]).Crossed(gp_Vec(points[0], points[n / 2])).Dot(normal) < 0;
        int triangle = 0;
        const auto add = [&](int a, int b, int c) {
            cap->SetTriangle(++triangle, flip ? Poly_Triangle(a, c, b) : Poly_Triangle(a, b, c));
        };
        for (int i = 0; i < n; ++i) {
            const int a = i + 1, b = (i + 1) % n + 1;
            if (hollow) {
                add(a, b, b + n);
                add(a, b + n, a + n);
            } else { add(a, b, n + 1); }
        }
        builder.UpdateFace(face, cap);
        for (TopExp_Explorer edges(face, TopAbs_EDGE); edges.More(); edges.Next()) {
            const auto edge = TopoDS::Edge(edges.Current());
            const auto circle = BRepAdaptor_Curve(edge).Circle();
            if (!hollow) { cap->SetNode(n + 1, circle.Location().Transformed(local)); }
            const int offset = hollow && circle.Radius() < grid.wireRadius - Precision::Confusion() ? n : 0;
            const occ::handle<Poly_PolygonOnTriangulation> polygon = new Poly_PolygonOnTriangulation(n + 1, false);
            for (int i = 0; i <= n; ++i) { polygon->SetNode(i + 1, offset + i % n + 1); }
            builder.UpdateEdge(edge, polygon, cap, face.Location());
        }
    }
    return status();
}

MCGStatus meshFaces(const MCGShape &shape, BRepBuilderAPI_Copy &copy, const IMeshTools_Parameters &parameters,
                    const DisplayMeshLimit &limit) {
    BRepMesh_IncrementalMesh mesher;
    mesher.SetShape(copy.Shape());
    auto &meshParameters = mesher.ChangeParameters();
    meshParameters = parameters;
    meshParameters.InParallel = true;
    if (meshParameters.MinSize < Precision::Confusion()) {
        const double interior = parameters.DeflectionInterior < Precision::Confusion()
            ? parameters.Deflection : parameters.DeflectionInterior;
        meshParameters.MinSize = std::max(Precision::Confusion(),
            IMeshTools_Parameters::RelMinSize() * std::min(parameters.Deflection, interior));
    }
    // A short curved edge relies on angular sampling for its contour. Lower
    // OCCT's size floor where it could mask a feature at the 0.001 mm scale.
    constexpr double fineMinimumEdge = 0.0001;
    if (meshParameters.MinSize > fineMinimumEdge && hasCurvedEdgeBelowDeflection(shape.solid, parameters.Deflection)) {
        meshParameters.MinSize = fineMinimumEdge;
    }
    const occ::handle<BRepMesh_Context> context = new BRepMesh_Context();
    context->SetFaceDiscret(new BRepMesh_FaceDiscret(new PlanarMeshFactory()));
    if (limit.progress.IsNull()) { mesher.Perform(context); }
    else { mesher.Perform(context, limit.progress->Start()); }
    if (limit.cancelled() || (mesher.GetStatusFlags() & IMeshData_UserBreak)) { return cancelledTessellation(); }
    if (!mesher.IsDone()) { return status(MCG_KERNEL_ERROR, "OCCT could not tessellate the shape."); }
    return status();
}

template <typename Append>
MCGStatus tessellateFaces(const MCGShape &shape, const IMeshTools_Parameters &parameters, Append append,
                          const DisplayMeshLimit &limit = {}) {
    if (limit.cancelled()) { return cancelledTessellation(); }
    // OCCT stores triangulations on the shape. Mesh a private topological copy
    // sharing immutable geometry handles so NURBS/curves are not deep-cloned.
    BRepBuilderAPI_Copy copy(shape.solid, false, false);
    const auto faces = mapShapes(shape.solid, TopAbs_FACE);
    const auto result = shape.coilGrid ? meshCoil(*shape.coilGrid, faces, copy, parameters, limit)
                                       : meshFaces(shape, copy, parameters, limit);
    if (result.code != MCG_OK) { return result; }
    if (limit.maximumTriangleCount != 0) {
        // Count before packing positions, normals, and boundary polylines.
        size_t remaining = limit.maximumTriangleCount;
        for (int index = 1; index <= faces.Extent(); ++index) {
            if (limit.cancelled()) { return cancelledTessellation(); }
            TopLoc_Location location;
            const auto face = TopoDS::Face(copy.ModifiedShape(faces(index)));
            const auto &triangles = BRep_Tool::Triangulation(face, location);
            if (triangles.IsNull() || triangles->NbTriangles() == 0) {
                return status(MCG_KERNEL_ERROR, "A face could not be converted to display triangles.");
            }
            const auto count = static_cast<size_t>(triangles->NbTriangles());
            if (count > remaining) {
                return status(MCG_MESH_BUDGET_EXCEEDED, "The display mesh exceeds its triangle budget.");
            }
            remaining -= count;
        }
    }
    for (int index = 1; index <= faces.Extent(); ++index) {
        if (limit.cancelled()) { return cancelledTessellation(); }
        // The copy history identifies each face but can normalize its orientation.
        // Winding comes from the face as it occurs in the original solid's shell.
        const auto &source = faces(index);
        const auto face = TopoDS::Face(copy.ModifiedShape(source).Oriented(source.Orientation()));
        const auto check = append(source, face, copy, static_cast<uint32_t>(index));
        if (check.code != MCG_OK) { return check; }
    }
    return status();
}

using maccad::EdgeFaces;

std::optional<gp_Dir> displayFaceNormal(const BRepAdaptor_Surface &surface, const TopoDS_Face &face,
                                        const TopoDS_Edge &edge, double fraction) {
    gp_Vec normal;
    if (surface.GetType() == GeomAbs_Plane) {
        const auto axes = surface.Plane().Position();
        normal = gp_Vec(axes.XDirection()).Crossed(gp_Vec(axes.YDirection()));
    } else {
        double first = 0, last = 0;
        const auto pcurve = BRep_Tool::CurveOnSurface(edge, face, first, last);
        if (pcurve.IsNull() || !(last > first) || !std::isfinite(last - first)) { return std::nullopt; }
        const auto uv = pcurve->Value(first + fraction * (last - first));
        gp_Pnt point;
        gp_Vec du, dv;
        surface.D1(uv.X(), uv.Y(), point, du, dv);
        if (du.Magnitude() <= gp::Resolution() || dv.Magnitude() <= gp::Resolution()) { return std::nullopt; }
        normal = du.Normalized().Crossed(dv.Normalized());
    }
    if (!(normal.SquareMagnitude() > 1e-24)) { return std::nullopt; }
    if (face.Orientation() == TopAbs_REVERSED) { normal.Reverse(); }
    return gp_Dir(normal);
}

constexpr double displayNormalTolerance = 1e-7;

bool displayNormalsAlign(const std::optional<gp_Dir> &first, const std::optional<gp_Dir> &second) {
    return first && second && first->Dot(*second) > 0
        && first->XYZ().CrossSquareMagnitude(second->XYZ()) <= displayNormalTolerance * displayNormalTolerance;
}

class FaceSurfaceCache {
public:
    const BRepAdaptor_Surface &get(const TopoDS_Face &face) {
        if (const auto *cached = byFace.Seek(face)) { return **cached; }
        const auto &surface = storage.emplace_back(face);
        byFace.Bind(face, &surface);
        return surface;
    }

private:
    std::deque<BRepAdaptor_Surface> storage;
    NCollection_DataMap<TopoDS_Shape, const BRepAdaptor_Surface *, TopTools_ShapeMapHasher> byFace;
};

MCGEdgeRole displayEdgeRole(const TopoDS_Edge &edge, const EdgeFaces &incidence, FaceSurfaceCache &surfaces) {
    const auto *faces = incidence.Seek(edge);
    if (!faces || faces->IsEmpty() || BRep_Tool::Degenerated(edge)) { return MCG_EDGE_FEATURE; }
    try {
        const auto first = TopoDS::Face(faces->First());
        if (faces->Size() == 1 && BRep_Tool::IsClosed(edge, first)) {
            const auto &surface = surfaces.get(first);
            if (surface.IsUPeriodic() || surface.IsVPeriodic()) { return MCG_EDGE_SEAM; }
            // A closed rational loft can store its smooth wrap as two
            // nonperiodic boundaries of the same face. Keep a genuine crease
            // visible if the two sides of the seam have different normals.
            const auto opposite = TopoDS::Edge(edge.Reversed());
            if (displayNormalsAlign(displayFaceNormal(surface, first, edge, 0.5),
                                    displayFaceNormal(surface, first, opposite, 0.5))
                && BRepLib::ContinuityOfFaces(edge, first, first, displayNormalTolerance) >= GeomAbs_G1) {
                return MCG_EDGE_SEAM;
            }
        }
        if (faces->Size() != 2) { return MCG_EDGE_FEATURE; }
        const auto second = TopoDS::Face(faces->Last());
        if (BRep_Tool::IsClosed(edge, first) || BRep_Tool::IsClosed(edge, second)) { return MCG_EDGE_FEATURE; }
        const auto &a = surfaces.get(first), &b = surfaces.get(second);
        // Keep shallow creases visible, and compare outward normals before using
        // regularity metadata or OCCT's more expensive continuity computation.
        const auto aligned = [&](double fraction) {
            return displayNormalsAlign(displayFaceNormal(a, first, edge, fraction),
                                       displayFaceNormal(b, second, edge, fraction));
        };
        if (!aligned(0.5)) { return MCG_EDGE_FEATURE; }
        if (a.GetType() == GeomAbs_Plane && b.GetType() == GeomAbs_Plane) { return MCG_EDGE_TANGENT; }
        if (BRep_Tool::HasContinuity(edge, first, second)
            && BRep_Tool::Continuity(edge, first, second) >= GeomAbs_G1) {
            return aligned(0.25) && aligned(0.75) ? MCG_EDGE_TANGENT : MCG_EDGE_FEATURE;
        }
        // Sewn analytic faces, such as a cylinder and torus in a sweep, may
        // share a smooth boundary without an encoded regularity attribute.
        return BRepLib::ContinuityOfFaces(edge, first, second, displayNormalTolerance) >= GeomAbs_G1
            ? MCG_EDGE_TANGENT : MCG_EDGE_FEATURE;
    } catch (const Standard_Failure &) {
        // Classification is optional display data. Keep the edge visible when
        // an imported or singular surface cannot certify continuity.
        return MCG_EDGE_FEATURE;
    }
}

struct EdgeDisplayRange { size_t first = 0, count = 0; };

void appendDisplayPolygons(MCGMesh &mesh, const TopoDS_Shape &source, const TopoDS_Face &face,
                           const BRepBuilderAPI_Copy &copy, size_t firstVertex, const ShapeMap &edges,
                           const std::vector<MCGEdgeRole> &roles, std::vector<EdgeDisplayRange> &ranges) {
    TopLoc_Location location;
    const auto &triangles = BRep_Tool::Triangulation(face, location);
    if (triangles.IsNull()) { return; }
    for (TopExp_Explorer explorer(source, TopAbs_EDGE); explorer.More(); explorer.Next()) {
        const auto &sourceEdge = explorer.Current();
        const auto ordinal = edges.FindIndex(sourceEdge);
        if (ordinal == 0 || roles[ordinal - 1] == MCG_EDGE_SEAM) { continue; }
        auto &range = ranges[ordinal - 1];
        if (range.count != 0) { continue; }
        const auto first = mesh.edgeDisplayIndices.size();
        try {
            const auto mapped = copy.ModifiedShape(sourceEdge);
            if (mapped.IsNull() || mapped.ShapeType() != TopAbs_EDGE) { continue; }
            const auto &polygon = BRep_Tool::PolygonOnTriangulation(TopoDS::Edge(mapped), triangles, location);
            if (polygon.IsNull() || polygon->NbNodes() < 2) { continue; }
            mesh.edgeDisplayIndices.reserve(first + static_cast<size_t>(polygon->NbNodes()));
            for (int index = 1; index <= polygon->NbNodes(); ++index) {
                const auto vertex = polygon->Node(index);
                if (vertex < 1 || vertex > triangles->NbNodes()) { break; }
                mesh.edgeDisplayIndices.push_back(static_cast<uint32_t>(firstVertex + vertex - 1));
            }
            if (mesh.edgeDisplayIndices.size() - first == static_cast<size_t>(polygon->NbNodes())) {
                range = {first, static_cast<size_t>(polygon->NbNodes())};
                continue;
            }
        } catch (const Standard_Failure &) {
            // If a copied polygon cannot be resolved, keep the analytic fallback.
        }
        mesh.edgeDisplayIndices.resize(first);
    }
}

bool appendEdge(MCGMesh &mesh, const TopoDS_Edge &edge, uint32_t key, MCGEdgeRole role, EdgeDisplayRange display,
                const IMeshTools_Parameters &parameters, bool classifyEdges) {
    if (BRep_Tool::Degenerated(edge)) { return true; }
    BRepAdaptor_Curve curve(edge);
    const auto type = curve.GetType();
    const size_t first = mesh.edgePoints.size();
    if (type == GeomAbs_Line) {
        const double u0 = curve.FirstParameter(), u1 = curve.LastParameter();
        if (!std::isfinite(u0) || !std::isfinite(u1)) { return false; }
        const auto start = toPoint(curve.Value(u0)), end = toPoint(curve.Value(u1));
        if (!inEnvelope(start) || !inEnvelope(end)) { return false; }
        mesh.edgePoints.push_back(relativePoint(start, mesh.origin));
        mesh.edgePoints.push_back(relativePoint(end, mesh.origin));
    } else {
        // Keep the outline and its pick segments accurate as the user zooms into
        // a curved edge whose entire diameter can fit within the linear tolerance.
        GCPnts_TangentialDeflection samples(curve, std::max(parameters.Angle, Precision::Angular()),
                                           std::max(parameters.Deflection, Precision::Confusion()));
        if (samples.NbPoints() < 2) { return false; }
        mesh.edgePoints.reserve(first + static_cast<size_t>(samples.NbPoints()));
        for (int index = 1; index <= samples.NbPoints(); ++index) {
            const auto vertex = toPoint(samples.Value(index));
            if (!inEnvelope(vertex)) { return false; }
            mesh.edgePoints.push_back(relativePoint(vertex, mesh.origin));
        }
    }
    mesh.edges.push_back({first, mesh.edgePoints.size() - first, key, role, display.first, display.count,
                          classifyEdges && type == GeomAbs_Line, classifyEdges && type == GeomAbs_Circle,
                          classifyEdges && splineEdgePoles(curve).has_value()});
    if (type == GeomAbs_Circle) {
        const auto circle = curve.Circle();
        mesh.circularEdges.push_back({key, relativePoint(toPoint(circle.Location()), mesh.origin),
                                      toPoint(circle.Axis().Direction()), circle.Radius()});
    }
    return true;
}

occ::handle<TDocStd_Document> exchangeDocument(bool millimeters = false) {
    occ::handle<TDocStd_Document> document = new TDocStd_Document("BinXCAF");
    XCAFDoc_DocumentTool::Set(document->Main());
    if (millimeters) { XCAFDoc_DocumentTool::SetLengthUnit(document, 0.001); }
    return document;
}
}

using namespace maccad;

MCGStatus mcg_configure_resources(const char *directory) {
    if (!directory || !*directory) {
        return status(MCG_INVALID_INPUT, "The bundled OCCT resources could not be configured.");
    }
    return guarded([&] {
        // Other OCCT algorithms also dispatch on these descriptors. Catch
        // process-wide aliasing before an operation reaches an unchecked cast.
        const auto &plane = STANDARD_TYPE(Geom_Plane);
        const auto &trimmed = STANDARD_TYPE(Geom_RectangularTrimmedSurface);
        if (!plane || !trimmed || plane == trimmed) {
            return status(MCG_KERNEL_ERROR, "OCCT could not distinguish plane and trimmed surface types. "
                          "Restart MacCad to retry.");
        }
        static std::string configured;
        if (configured != directory) {
            if (setenv("CSF_OCCTResourcePath", directory, 1) != 0) {
                return status(MCG_KERNEL_ERROR, "The bundled OCCT resources could not be configured.");
            }
            // The app surfaces typed failures instead of kernel messages containing file paths.
            Message::DefaultMessenger()->ChangePrinters().Clear();
            configured = directory;
        }
        return status();
    });
}

const char *mcg_version(void) { return OCC_VERSION_COMPLETE; }

MCGStatus mcg_make_box(double width, double depth, double height, MCGShape **out) {
    if (const auto r = initOut(out); r.code != MCG_OK) { return r; }
    if (!dimension(width) || !dimension(depth) || !dimension(height)) {
        return status(MCG_INVALID_INPUT, "Box dimensions must be between 0.001 and 100,000 mm.");
    }
    return guarded([&] { return publish(BRepPrimAPI_MakeBox(width, depth, height).Shape(), out); });
}

// Relocate the B-rep without copying topology, meshing or integrating mass
// for every position. Never use display triangulation to size a guard.
MCGStatus mcg_rotated_bounds(const MCGShape *shape, MCGPoint pivot, MCGPoint axis, double radians,
                             MCGPoint *minimum, MCGPoint *maximum) {
    if (!shape || !minimum || !maximum || !isFinite(pivot) || !isFinite(axis) || !std::isfinite(radians)
        || std::abs(toVec(axis).Magnitude() - 1.0) > 1e-9) {
        return status(MCG_INVALID_INPUT, "Choose a solid and a finite rotation about a unit axis.");
    }
    return guarded([&] {
        gp_Trsf rotation;
        rotation.SetRotation(gp_Ax1(toPnt(pivot), gp_Dir(toVec(axis))), radians);
        const auto box = boundedBox(shape->solid.Moved(TopLoc_Location(rotation)));
        if (!box) { return status(MCG_INVALID_SHAPE, "Unbounded motion geometry."); }
        *minimum = toPoint(box->CornerMin());
        *maximum = toPoint(box->CornerMax());
        if (!isFinite(*minimum) || !isFinite(*maximum)) { return status(MCG_INVALID_SHAPE, "Invalid motion bounds."); }
        return status();
    });
}

MCGStatus mcg_rotation_samples(const MCGShape *shape, MCGPoint pivot, MCGPoint axis, const double *angles,
                               size_t count, MCGPoint *minima, MCGPoint *maxima, MCGShouldCancel cancel, const void *context) {
    if (!shape || !angles || !minima || !maxima || count == 0 || count > 130) {
        return status(MCG_INVALID_INPUT, "Choose between one and 130 rotations.");
    }
    return guarded([&] {
        // Use the first required sample to estimate the remaining work. For
        // simple parts, cloning the B-rep costs more than finishing in place.
        if (cancel && cancel(context)) { return status(MCG_CANCELLED); }
        const auto start = std::chrono::steady_clock::now();
        const auto first = mcg_rotated_bounds(shape, pivot, axis, angles[0], minima, maxima);
        if (first.code != MCG_OK || count == 1) { return first; }
        const auto estimate = (std::chrono::steady_clock::now() - start) * (count - 1);
        const size_t lanes = std::min<size_t>({8, 1 + (count - 2) / 5, 1 + estimate / std::chrono::milliseconds(4)});
        std::vector<MCGShape> copies(lanes - 1);
        for (auto &copy : copies) {
            if (cancel && cancel(context)) { return status(MCG_CANCELLED); }
            copy.solid = BRepBuilderAPI_Copy(shape->solid, true, false).Shape();
        }
        std::vector<MCGStatus> results(count);
        parallelLanes(lanes, [&](size_t lane) {
            const auto *body = lane ? &copies[lane - 1] : shape;
            for (size_t i = lane + 1; i < count; i += lanes) {
                if (cancel && cancel(context)) { results[i] = status(MCG_CANCELLED); break; }
                results[i] = mcg_rotated_bounds(body, pivot, axis, angles[i], &minima[i], &maxima[i]);
                if (results[i].code != MCG_OK) { break; }
            }
        });
        for (const auto &check : results) { if (check.code != MCG_OK) { return check; } }
        return status();
    });
}

MCGStatus mcg_material_region_bounds(const MCGShape *region, MCGPoint *points, size_t pointCount) {
    if (!region || !points || !pointCount) { return status(MCG_INVALID_INPUT, "Missing difference or bounds buffer."); }
    return guarded([&] {
        const auto solids = mapShapes(region->solid, TopAbs_SOLID);
        if (pointCount != 2 * static_cast<size_t>(solids.Extent())) {
            return status(MCG_INVALID_INPUT, "Unexpected material region count.");
        }
        for (int i = 1; i <= solids.Extent(); ++i) {
            const auto box = solidGeometryBounds(solids(i));
            if (box.IsVoid() || box.IsOpen()) { return status(MCG_INVALID_SHAPE, "Unbounded material region."); }
            const auto low = toPoint(box.CornerMin()), high = toPoint(box.CornerMax());
            if (!inEnvelope(low, kEnvelopeLimit) || !inEnvelope(high, kEnvelopeLimit)) {
                return status(MCG_INVALID_SHAPE, "Invalid material region bounds.");
            }
            const auto offset = 2 * static_cast<size_t>(i - 1);
            points[offset] = low;
            points[offset + 1] = high;
        }
        return status();
    });
}

MCGStatus mcg_properties(const MCGShape *shape, MCGProperties *out) {
    if (!shape || !out) { return status(MCG_INVALID_INPUT, "A shape and property output are required."); }
    return guarded([&] { return properties(*shape, *out, MCG_INVALID_SHAPE); });
}

// Shape studies already have the validated volume from the solid builder.
// Avoid integrating the full inertia tensor for every candidate.
// Candidate recognition works on the trimmed solid, independently of saved history.
// Ordinals refer to the same map as inspectionSubshape and tessellateFaces.
MCGStatus mcg_recognize_features(const MCGShape *shape, MCGRecognizedFace *out, size_t capacity, size_t *count) {
    if (!shape || !count || (!out && capacity)) { return status(MCG_INVALID_INPUT, "Select a solid."); }
    return guarded([&] {
        const auto faces = mapShapes(shape->solid, TopAbs_FACE);
        *count = 0;
        if (faces.Extent() > 32000) { return status(MCG_INVALID_INPUT, "Choose a solid with at most 32,000 faces."); }
        NCollection_IndexedDataMap<TopoDS_Shape, NCollection_List<TopoDS_Shape>, TopTools_ShapeMapHasher> adjacent;
        TopExp::MapShapesAndAncestors(shape->solid, TopAbs_EDGE, TopAbs_FACE, adjacent);
        for (int i = 1; i <= faces.Extent(); ++i) {
            const auto face = TopoDS::Face(faces(i));
            const BRepAdaptor_Surface s(face);
            MCGRecognizedFace f{};
            f.ordinal = static_cast<uint32_t>(i);
            const bool reversed = face.Orientation() == TopAbs_REVERSED;
            const double lo = s.FirstVParameter(), hi = s.LastVParameter();
            const double span = s.LastUParameter() - s.FirstUParameter();
            if (s.GetType() == GeomAbs_Cylinder) {
                const auto cylinder = s.Cylinder();
                const auto axis = cylinder.Axis();
                f.axis = toPoint(axis.Direction());
                f.center = toPoint(axis.Location().Translated(gp_Vec(axis.Direction()) * ((lo+hi)/2)));
                f.radius = cylinder.Radius();
                f.depth = hi - lo;
                if (span >= 2*kPi - 1e-6) {
                    f.kind = (reversed == cylinder.Direct()) ? 1 : 2;
                } else if (span < kPi - 1e-6) {
                    f.kind = 3; // possible edge round, not a claim about design history
                }
            } else if (s.GetType() == GeomAbs_Cone) {
                const auto cone = s.Cone();
                const auto axis = cone.Axis();
                f.axis = toPoint(axis.Direction());
                const auto mid = (lo+hi)*0.5;
                f.center = toPoint(axis.Location().Translated(gp_Vec(axis.Direction())*(mid*std::cos(cone.SemiAngle()))));
                f.radius = std::abs(cone.RefRadius() + mid*std::sin(cone.SemiAngle()));
                f.depth = (hi-lo)*std::cos(cone.SemiAngle());
                f.angle = std::abs(cone.SemiAngle())*180/kPi;
                f.kind = 4;
            } else if (s.GetType() == GeomAbs_Torus) {
                const auto torus = s.Torus();
                f.kind = 3; f.radius = torus.MinorRadius();
                f.center = toPoint(torus.Location()); f.axis = toPoint(torus.Axis().Direction());
            } else if (s.GetType() == GeomAbs_Plane) {
                const auto pl = s.Plane();
                const auto normal = reversed == pl.Direct() ? pl.Axis().Direction().Reversed() : pl.Axis().Direction();
                const auto outer = BRepTools::OuterWire(face);
                if (outer.IsNull()) { continue; }
                // A floor has material-side walls extending above every outer edge.
                // Reject through openings and shelves with even one descending side.
                int sides = 0;
                double depth = 1e100;
                bool enclosed = true;
                for (TopExp_Explorer e(outer, TopAbs_EDGE); e.More() && enclosed; e.Next()) {
                    double rise = 0;
                    for (const auto &wall : adjacent.FindFromKey(e.Current())) {
                        if (wall.IsSame(face)) { continue; }
                        for (TopExp_Explorer v(wall, TopAbs_VERTEX); v.More(); v.Next()) {
                            const auto p = BRep_Tool::Pnt(TopoDS::Vertex(v.Current()));
                            const double distance = gp_Vec(pl.Location(),p).Dot(gp_Vec(normal));
                            if (distance < -1e-6) { enclosed = false; break; }
                            rise = std::max(rise,distance);
                        }
                    }
                    if (rise < 1e-6) { enclosed = false; }
                    depth = std::min(depth,rise); ++sides;
                }
                if (!enclosed || !sides) { continue; }
                GProp_GProps area;
                BRepGProp::SurfaceProperties(face,area);
                f.axis = toPoint(normal); f.center = toPoint(area.CentreOfMass());
                f.depth = depth; f.kind = 5;
            }
            if (!f.kind || !isFinite(f.center) || !isFinite(f.axis) || !std::isfinite(f.radius)
                || !std::isfinite(f.depth) || !std::isfinite(f.angle)) { continue; }
            if (*count >= capacity) { return status(MCG_INVALID_INPUT, "More features than the recognition budget."); }
            out[(*count)++] = f;
        }
        return status();
    });
}

MCGStatus mcg_surface_area(const MCGShape *shape, double *area) {
    if (!area || !shape || shape->solid.IsNull()) { return status(MCG_INVALID_INPUT, "Select a shape to measure."); }
    *area = 0;
    return guarded([&] {
        GProp_GProps props;
        BRepGProp::SurfaceProperties(shape->solid, props, 1e-10, true);
        if (!std::isfinite(props.Mass()) || props.Mass() <= 0) {
            return status(MCG_INVALID_SHAPE, "The surface area could not be measured.");
        }
        *area = props.Mass();
        return status();
    });
}

static MCGStatus measureSolid(const MCGShape *shape, MCGMassProperties *out, bool study) {
    if (const auto r = initOut(out, "A mass property output is required."); r.code != MCG_OK) { return r; }
    if (!shape) { return status(MCG_MISSING_INPUT, "Select a solid body."); }
    return guarded([&] {
        const auto solids = shape->solid.IsNull() ? ShapeMap{} : mapShapes(shape->solid, TopAbs_SOLID);
        if (solids.Extent() != 1) { return status(MCG_INVALID_INPUT, "Select one closed solid body."); }
        const auto &solid = solids(1);
        const auto *verified = shape->verified && shape->verified->shape.IsEqual(shape->solid)
            && shape->verified->value.solidCount == 1 ? &shape->verified->value : nullptr;
        Bnd_Box bounds;
        if (verified) {
            const auto &lo = verified->minimum, &hi = verified->maximum;
            bounds.Update(lo.x, lo.y, lo.z, hi.x, hi.y, hi.z);
        } else { bounds = solidGeometryBounds(solid); }
        if (bounds.IsVoid() || bounds.IsOpen()) {
            return status(MCG_INVALID_SHAPE, "The body's mass properties could not be measured.");
        }
        bounds.Enlarge(Precision::Confusion());
        double area = 0;
        std::optional<SolidMoments> moments;
        // Near-zero projected flux on an inclined wall can keep relative
        // Kronrod refinement running for seconds per face. Recognize complete
        // analytic solids first without changing the general error tolerance.
        if (const auto stock = roundStockSections(solid)) {
            moments = circularRuledMoments(*stock);
            const double a = stock->first.Radius(), b = stock->last.Radius();
            const double c = stock->innerFirst, d = stock->innerLast;
            area = kPi * (stock->sectionWeight(0) + stock->sectionWeight(1)
                + (a + b) * std::hypot(stock->height, a - b) + (c + d) * std::hypot(stock->height, c - d));
        } else {
            const auto sections = circularRuledSections(solid);
            const bool polygonal = !sections && hasPlanarPolygonFaces(solid);
            if (sections) { moments = circularRuledMoments(*sections); }
            else if (!polygonal && verified) { moments = prismMoments(solid, bounds, verified->volume, area); }
            if (!moments) {
                moments = integrateSolidMoments(solid, bounds, polygonal, study && verified ? verified->volume : 0);
            }
            if (area == 0) {
                GProp_GProps props;
                if (polygonal) { BRepGProp::SurfaceProperties(solid, props, true); }
                else { BRepGProp::SurfaceProperties(solid, props, 1e-10, true); }
                area = props.Mass();
            }
        }
        if (!moments || !validSolidMoments(*moments, bounds) || !std::isfinite(area) || area <= 0) {
            return status(MCG_INVALID_SHAPE, "The body's mass properties could not be measured.");
        }
        const auto &t = moments->inertia;
        *out = {shape->rigidVolume.value_or(moments->volume), area, toPoint(moments->centroid),
                {t.Value(1, 1), t.Value(2, 2), t.Value(3, 3)}, {t.Value(1, 2), t.Value(1, 3), t.Value(2, 3)}};
        return status();
    });
}

MCGStatus mcg_mass_properties(const MCGShape *shape, MCGMassProperties *out) {
    return measureSolid(shape, out, false);
}

MCGStatus mcg_study_moments(const MCGShape *shape, MCGMassProperties *out) {
    return measureSolid(shape, out, true);
}

static MCGStatus tessellateDisplay(const MCGShape &shape, const IMeshTools_Parameters &parameters, MCGMesh **out,
                                   bool classifyEdges = true, const DisplayMeshLimit &limit = {}) {
    return guarded([&] {
        if (limit.cancelled()) { return cancelledTessellation(); }
        auto mesh = std::make_unique<MCGMesh>();
        if (shape.verified && shape.verified->shape.IsEqual(shape.solid)) {
            const auto &lo = shape.verified->value.minimum, &hi = shape.verified->value.maximum;
            mesh->origin = {(lo.x + hi.x) * 0.5, (lo.y + hi.y) * 0.5, (lo.z + hi.z) * 0.5};
        } else {
            Bnd_Box bounds;
            BRepBndLib::AddOptimal(shape.solid, bounds, false, false);
            if (!bounds.IsVoid()) {
                if (bounds.IsOpen()) { return status(MCG_INVALID_SHAPE, "The display geometry is unbounded."); }
                const auto minimum = bounds.CornerMin(), maximum = bounds.CornerMax();
                mesh->origin = toPoint(gp_Pnt((minimum.XYZ() + maximum.XYZ()) * 0.5));
            }
        }
        const auto edges = mapShapes(shape.solid, TopAbs_EDGE);
        const auto corners = mapShapes(shape.solid, TopAbs_VERTEX);
        std::vector<MCGEdgeRole> roles(edges.Extent(), MCG_EDGE_FEATURE);
        std::vector<EdgeDisplayRange> displayRanges(edges.Extent());
        std::vector<std::optional<MCGEdgeRole>> cornerRoles;
        FaceSurfaceCache surfaces;
        if (classifyEdges) {
            const auto incidence = edgeFaceMap(shape.solid);
            for (int index = 1; index <= edges.Extent(); ++index) {
                if (limit.cancelled()) { return cancelledTessellation(); }
                roles[index - 1] = displayEdgeRole(TopoDS::Edge(edges(index)), incidence, surfaces);
            }
            cornerRoles.resize(corners.Extent());
        }
        const auto tessellation = tessellateFaces(shape, parameters, [&](const TopoDS_Shape &source, const TopoDS_Face &face,
                                                                         const BRepBuilderAPI_Copy &copy, uint32_t key) {
            const auto firstVertex = mesh->vertices.size();
            if (!appendFace(*mesh, face, key)) {
                return status(MCG_KERNEL_ERROR, "A face could not be converted to display triangles.");
            }
            // The renderer and faces must use the same chords to avoid dotted
            // outlines when an analytic pick polyline passes behind the facets.
            if (classifyEdges) { appendDisplayPolygons(*mesh, source, face, copy, firstVertex, edges, roles, displayRanges); }
            const auto &sourceFace = TopoDS::Face(source);
            const auto &surface = surfaces.get(sourceFace);
            const auto type = surface.GetType();
            gp_Pln plane;
            if (type == GeomAbs_Cylinder) { mesh->cylindricalFaceKeys.push_back(key); }
            else if (type == GeomAbs_Cone) { mesh->conicalFaceKeys.push_back(key); }
            else if (type == GeomAbs_Torus) { mesh->toroidalFaceKeys.push_back(key); }
            else if (type == GeomAbs_Sphere) { mesh->sphericalFaceKeys.push_back(key); }
            else if (supportPlaneFromAdaptor(sourceFace, surface, type, plane)) { mesh->planarFaceKeys.push_back(key); }
            else if (type == GeomAbs_BezierSurface || type == GeomAbs_BSplineSurface) { mesh->freeformFaceKeys.push_back(key); }
            return status();
        }, limit);
        if (tessellation.code != MCG_OK) { return tessellation; }
        mesh->filletFaceKeys = shape.filletFaceKeys;
        mesh->chamferFaceKeys = shape.chamferFaceKeys;
        mesh->taperWallFaceKeys = shape.taperWallFaceKeys;
        mesh->edges.reserve(static_cast<size_t>(edges.Extent()));
        for (int index = 1; index <= edges.Extent(); ++index) {
            if (limit.cancelled()) { return cancelledTessellation(); }
            const auto &edge = TopoDS::Edge(edges(index));
            const auto role = roles[index - 1];
            if (!appendEdge(*mesh, edge, static_cast<uint32_t>(index), role, displayRanges[index - 1],
                            parameters, classifyEdges)) {
                return status(MCG_KERNEL_ERROR, "An edge could not be sampled.");
            }
            if (!classifyEdges || BRep_Tool::Degenerated(edge)) { continue; }
            for (TopoDS_Iterator children(edge); children.More(); children.Next()) {
                const auto &vertex = children.Value();
                if (vertex.ShapeType() != TopAbs_VERTEX) { continue; }
                const auto ordinal = corners.FindIndex(vertex);
                if (ordinal == 0) { continue; }
                auto &cornerRole = cornerRoles[ordinal - 1];
                if (!cornerRole || role < *cornerRole) { cornerRole = role; }
            }
        }
        mesh->corners.reserve(static_cast<size_t>(corners.Extent()));
        if (classifyEdges) { mesh->cornerRoles.reserve(static_cast<size_t>(corners.Extent())); }
        for (int index = 1; index <= corners.Extent(); ++index) {
            if (limit.cancelled()) { return cancelledTessellation(); }
            const auto corner = toPoint(BRep_Tool::Pnt(TopoDS::Vertex(corners(index))));
            if (!inEnvelope(corner)) { return status(MCG_INVALID_SHAPE, "A vertex exceeds the modeling envelope."); }
            mesh->corners.push_back(relativePoint(corner, mesh->origin));
            if (classifyEdges) { mesh->cornerRoles.push_back(cornerRoles[index - 1].value_or(MCG_EDGE_FEATURE)); }
        }
        if (limit.cancelled()) { return cancelledTessellation(); }
        *out = mesh.release();
        return status();
    });
}

static MCGStatus tessellateDisplayWithTolerances(const MCGShape *shape, double linear, double angular,
                                                 const DisplayMeshLimit &limit, MCGMesh **out) {
    if (const auto r = initOut(out, "A mesh output is required."); r.code != MCG_OK) { return r; }
    if (!shape || !std::isfinite(linear) || linear <= 0 || !std::isfinite(angular) || angular <= 0) {
        return status(MCG_INVALID_INPUT, "A shape and positive meshing tolerances are required.");
    }
    IMeshTools_Parameters parameters;
    parameters.Deflection = linear; parameters.Angle = angular;
    return tessellateDisplay(*shape, parameters, out, true, limit);
}

MCGStatus mcg_tessellate(const MCGShape *shape, double linear, double angular, MCGMesh **out) {
    return tessellateDisplayWithTolerances(shape, linear, angular, {}, out);
}

MCGStatus mcg_tessellate_with_budget(const MCGShape *shape, double linear, double angular,
                                     size_t maximumTriangleCount, MCGShouldCancel shouldCancel,
                                     const void *context, MCGMesh **out) {
    if (const auto r = initOut(out, "A mesh output is required."); r.code != MCG_OK) { return r; }
    if (maximumTriangleCount == 0) { return status(MCG_INVALID_INPUT, "The display mesh requires a positive triangle budget."); }
    return guarded([&] {
        return tessellateDisplayWithTolerances(shape, linear, angular, {maximumTriangleCount, makeProgress(shouldCancel, context)}, out);
    });
}

double mcg_stl_linear_deflection(MCGSTLQuality quality) { return stlDeflections(quality).linear; }
double mcg_stl_angular_deflection(MCGSTLQuality quality) { return stlDeflections(quality).angular; }

MCGStatus mcg_tessellate_stl(const MCGShape *shape, MCGSTLQuality quality, MCGSTLMesh **out) {
    if (const auto r = initOut(out, "An STL mesh output is required."); r.code != MCG_OK) { return r; }
    if (!shape) { return status(MCG_MISSING_INPUT, "An STL export requires a solid."); }
    return guarded([&] {
        IMeshTools_Parameters parameters;
        if (const auto check = stlMeshingParameters(quality, parameters); check.code != MCG_OK) { return check; }
        auto mesh = std::make_unique<MCGSTLMesh>();
        STLBoundaries boundaries;
        if (const auto check = tessellateFaces(*shape, parameters, [&](const TopoDS_Shape &, const TopoDS_Face &face,
                                                                     const BRepBuilderAPI_Copy &, uint32_t) {
                return appendSTLFace(*mesh, boundaries, face);
            }); check.code != MCG_OK) { return check; }
        if (mesh->facets.empty()) { return status(MCG_INVALID_SHAPE, "There are no valid triangles to export."); }
        *out = mesh.release();
        return status();
    });
}

MCGStatus mcg_tessellate_stl_verified(const MCGShape *shape, MCGSTLQuality quality, double expectedVolume,
                                     MCGShouldCancel shouldCancel, const void *context, MCGSTLMesh **out, MCGSTLProof *proof) {
    if (out) { *out = nullptr; }
    if (proof) { *proof = {}; }
    if (!out || !proof || !(expectedVolume > 0) || !std::isfinite(expectedVolume)) {
        return status(MCG_INVALID_INPUT, "STL verification requires mesh and proof outputs and a positive native volume.");
    }
    if (!shape) { return status(MCG_MISSING_INPUT, "A STL export requires a solid."); }
    const stl::Cancellation cancel{shouldCancel, context};
    return guarded([&] {
        IMeshTools_Parameters parameters;
        if (const auto check = stlMeshingParameters(quality, parameters); check.code != MCG_OK) { return check; }
        if (cancel.cancelled()) { return stl::cancelledProof(); }
        const auto shells = mapShapes(shape->solid, TopAbs_SHELL);
        if (shells.IsEmpty()) { return status(MCG_INVALID_SHAPE, "A STL requires at least one native shell."); }
        NCollection_IndexedDataMap<TopoDS_Shape, NCollection_List<TopoDS_Shape>, TopTools_ShapeMapHasher> faceShells;
        TopExp::MapShapesAndAncestors(shape->solid, TopAbs_FACE, TopAbs_SHELL, faceShells);
        std::vector<double> nativeVolumes;
        if (const auto check = stlNativeShellVolumes(shells, expectedVolume, cancel, nativeVolumes); check.code != MCG_OK) {
            return check;
        }

        auto mesh = std::make_unique<MCGSTLMesh>();
        STLBoundaries boundaries;
        stl::Coordinates coordinates;
        std::vector<uint32_t> facetShells;
        DisplayMeshLimit limit{stl::maximumTriangles, makeProgress(shouldCancel, context)};
        const auto meshed = tessellateFaces(*shape, parameters, [&](const TopoDS_Shape &source, const TopoDS_Face &face,
                                                                  const BRepBuilderAPI_Copy &, uint32_t) {
            const auto &ancestors = faceShells.FindFromKey(source);
            const auto shell = ancestors.Extent() == 1 ? shells.FindIndex(ancestors.First()) : 0;
            if (!shell) { return status(MCG_INVALID_SHAPE, "A tessellated face has no unique native shell."); }
            const auto check = appendSTLFace(*mesh, boundaries, face, &coordinates, cancel);
            facetShells.resize(mesh->facets.size(), static_cast<uint32_t>(shell - 1));
            return check;
        }, limit);
        if (meshed.code == MCG_CANCELLED) { return stl::cancelledProof(); }
        if (meshed.code == MCG_MESH_BUDGET_EXCEEDED) {
            return status(MCG_MESH_BUDGET_EXCEEDED, "The part exceeds the 100,000-triangle limit for STL verification.");
        }
        if (meshed.code != MCG_OK) { return meshed; }
        if (mesh->facets.empty()) { return status(MCG_INVALID_SHAPE, "There are no valid triangles to export."); }
        if (const auto check = coordinates.verify(); check.code != MCG_OK) { return check; }
        double volume = 0;
        if (const auto check = stl::verifySurface(mesh->facets, facetShells, nativeVolumes, expectedVolume, cancel, volume);
            check.code != MCG_OK) { return check; }
        if (cancel.cancelled()) { return stl::cancelledProof(); }
        *proof = {coordinates.minimum(), coordinates.maximum(), volume};
        *out = mesh.release();
        return status();
    });
}

MCGSTLView mcg_stl_view(const MCGSTLMesh *mesh) {
    return mesh ? MCGSTLView{mesh->facets.data(), mesh->facets.size()} : MCGSTLView{};
}

void mcg_release_stl_mesh(MCGSTLMesh *mesh) { delete mesh; }

MCGMeshView mcg_mesh_view(const MCGMesh *mesh) {
    return mesh ? MCGMeshView{
        mesh->origin,
        mesh->vertices.data(), mesh->vertices.size(), mesh->indices.data(), mesh->indices.size(),
        mesh->faceKeys.data(), mesh->planarFaceKeys.data(), mesh->planarFaceKeys.size(),
        mesh->cylindricalFaceKeys.data(), mesh->cylindricalFaceKeys.size(),
        mesh->conicalFaceKeys.data(), mesh->conicalFaceKeys.size(),
        mesh->toroidalFaceKeys.data(), mesh->toroidalFaceKeys.size(),
        mesh->sphericalFaceKeys.data(), mesh->sphericalFaceKeys.size(),
        mesh->freeformFaceKeys.data(), mesh->freeformFaceKeys.size(),
        mesh->filletFaceKeys.data(), mesh->filletFaceKeys.size(),
        mesh->chamferFaceKeys.data(), mesh->chamferFaceKeys.size(),
        mesh->taperWallFaceKeys.data(), mesh->taperWallFaceKeys.size(),
        mesh->edgePoints.data(), mesh->edgePoints.size(),
        mesh->edges.data(), mesh->edges.size(), mesh->corners.data(), mesh->corners.size(),
        mesh->circularEdges.data(), mesh->circularEdges.size(),
        mesh->cornerRoles.empty() ? nullptr : mesh->cornerRoles.data(),
        mesh->edgeDisplayIndices.data(), mesh->edgeDisplayIndices.size()
    } : MCGMeshView{};
}

namespace {
int coordinateAxis(const gp_Dir &direction) {
    for (int axis = 1; axis <= 3; ++axis) {
        if (std::abs(direction.Coord(axis)) == 1 && direction.Coord(axis % 3 + 1) == 0
            && direction.Coord((axis + 1) % 3 + 1) == 0) { return axis; }
    }
    return 0;
}

std::pair<int, int> sectionAxes(int axis) { return {axis % 3 + 1, (axis + 1) % 3 + 1}; }

bool singleClosedShellFaces(const TopoDS_Shape &shape, int expectedFaceCount, ShapeMap &faces) {
    if (shape.ShapeType() != TopAbs_SOLID) { return false; }
    TopExp::MapShapes(shape, TopAbs_FACE, faces);
    if (faces.Extent() != expectedFaceCount) { return false; }
    const auto shells = mapShapes(shape, TopAbs_SHELL);
    return shells.Extent() == 1 && BRep_Tool::IsClosed(shells(1));
}

bool isTiltedConvexBox(const TopoDS_Shape &shape, int axis, ShapeMap &vertices, ShapeMap &edges) {
    ShapeMap faces;
    if (!singleClosedShellFaces(shape, 6, faces)) { return false; }
    TopExp::MapShapes(shape, TopAbs_VERTEX, vertices);
    TopExp::MapShapes(shape, TopAbs_EDGE, edges);
    if (vertices.Extent() != 8 || edges.Extent() != 12) { return false; }

    double scale = 1;
    for (const auto &vertex : vertices) {
        const auto p = BRep_Tool::Pnt(TopoDS::Vertex(vertex));
        scale = std::max({scale, std::abs(p.X()), std::abs(p.Y()), std::abs(p.Z())});
    }
    const double roundoff = scaledRoundoff(16, scale);
    bool tilted = false;
    for (const auto &item : faces) {
        const auto face = TopoDS::Face(item);
        gp_Pln support;
        if (BRepAdaptor_Surface(face).GetType() != GeomAbs_Plane || !supportPlane(face, support)) { return false; }
        const auto normal = support.Axis().Direction();
        tilted |= coordinateAxis(normal) != axis && normal.Coord(axis) != 0;
        const auto faceVertices = mapShapes(face, TopAbs_VERTEX);
        if (shapeCount(face, TopAbs_WIRE) != 1 || shapeCount(face, TopAbs_EDGE) != 4
            || faceVertices.Extent() != 4) { return false; }
        // Each of the six supporting planes must contain its four face vertices
        // and leave the other four strictly on the material side.
        for (const auto &vertex : vertices) {
            const auto offset = gp_Vec(support.Location(), BRep_Tool::Pnt(TopoDS::Vertex(vertex))).Dot(gp_Vec(normal));
            if (faceVertices.Contains(vertex) ? std::abs(offset) > roundoff : offset >= -roundoff) { return false; }
        }
    }
    if (!tilted) { return false; }
    for (const auto &item : edges) {
        const auto edge = TopoDS::Edge(item);
        if (!isGeometricEdge(edge)) { return false; }
        const BRepAdaptor_Curve curve(edge);
        TopoDS_Vertex first, last;
        TopExp::Vertices(edge, first, last);
        if (curve.GetType() != GeomAbs_Line || first.IsNull() || last.IsNull() || first.IsSame(last)
            || curve.Value(curve.FirstParameter()).Distance(BRep_Tool::Pnt(first)) > roundoff
            || curve.Value(curve.LastParameter()).Distance(BRep_Tool::Pnt(last)) > roundoff) { return false; }
    }
    return true;
}

double sectionTurn(MCGPoint2 a, MCGPoint2 b, MCGPoint2 c) {
    return std::fma(b.x - a.x, c.y - a.y, -(b.y - a.y) * (c.x - a.x));
}

std::vector<MCGPoint2> sectionOutline(std::vector<MCGPoint2> points) {
    std::sort(points.begin(), points.end(), [](auto a, auto b) { return a.x < b.x || (a.x == b.x && a.y < b.y); });
    points.erase(std::unique(points.begin(), points.end(), [](auto a, auto b) { return a.x == b.x && a.y == b.y; }), points.end());
    if (points.size() < 3) { return {}; }
    std::vector<MCGPoint2> outline;
    const auto append = [&](MCGPoint2 p, size_t floor) {
        while (outline.size() > floor && sectionTurn(outline[outline.size() - 2], outline.back(), p) <= 0) {
            outline.pop_back();
        }
        outline.push_back(p);
    };
    for (const auto p : points) { append(p, 1); }
    const auto lower = outline.size();
    for (auto it = points.rbegin() + 1; it != points.rend(); ++it) { append(*it, lower); }
    outline.pop_back();
    return outline;
}

void appendSectionCap(MCGMesh &mesh, const std::vector<MCGPoint2> &outline, int axis, const gp_Dir &normal,
                      std::optional<double> radius = std::nullopt) {
    const auto [u, v] = sectionAxes(axis);
    const auto first = static_cast<uint32_t>(mesh.vertices.size());
    const auto face = static_cast<uint32_t>(mesh.planarFaceKeys.size() + 1);
    std::vector<MCGPoint> boundary;
    boundary.reserve(outline.size());
    mesh.vertices.reserve(mesh.vertices.size() + outline.size());
    for (const auto p : outline) {
        gp_Pnt local;
        local.SetCoord(u, p.x);
        local.SetCoord(v, p.y);
        mesh.vertices.push_back({local.X(), local.Y(), local.Z(),
                                 static_cast<float>(normal.X()), static_cast<float>(normal.Y()), static_cast<float>(normal.Z())});
        boundary.push_back(toPoint(local));
    }
    const bool reverse = normal.Coord(axis) < 0;
    if (outline.size() >= 2) {
        mesh.indices.reserve(mesh.indices.size() + (outline.size() - 2) * 3);
        mesh.faceKeys.reserve(mesh.faceKeys.size() + (outline.size() - 2));
    }
    for (uint32_t i = 2; i < outline.size(); ++i) {
        mesh.indices.insert(mesh.indices.end(), {first, first + (reverse ? i : i - 1), first + (reverse ? i - 1 : i)});
        mesh.faceKeys.push_back(face);
    }
    mesh.planarFaceKeys.push_back(face);
    const auto nextEdge = [&] { return static_cast<uint32_t>(mesh.edges.size() + 1); };
    if (radius) {
        const auto rim = nextEdge();
        mesh.edges.push_back({mesh.edgePoints.size(), boundary.size() + 1, rim, MCG_EDGE_FEATURE, 0, 0, false, false});
        mesh.corners.push_back(boundary.front());
        mesh.edgePoints.insert(mesh.edgePoints.end(), boundary.begin(), boundary.end());
        mesh.edgePoints.push_back(boundary.front());
        mesh.circularEdges.push_back({rim, {}, toPoint(normal), *radius});
    } else {
        for (uint32_t i = 0; i < boundary.size(); ++i) {
            mesh.edges.push_back({mesh.edgePoints.size(), 2, nextEdge(), MCG_EDGE_FEATURE, 0, 0, false, false});
            mesh.edgePoints.push_back(boundary[i]);
            mesh.edgePoints.push_back(boundary[(i + 1) % boundary.size()]);
        }
        mesh.corners.insert(mesh.corners.end(), boundary.begin(), boundary.end());
    }
}

std::unique_ptr<MCGMesh> makeSectionCap(const std::vector<MCGPoint2> &outline, const gp_Pnt &anchor,
                                      int axis, const gp_Dir &normal, std::optional<double> radius = std::nullopt) {
    auto mesh = std::make_unique<MCGMesh>();
    mesh->origin = toPoint(anchor);
    appendSectionCap(*mesh, outline, axis, normal, radius);
    return mesh;
}

std::optional<MCGStatus> tiltedBoxSectionMesh(const TopoDS_Shape &shape, const gp_Pln &plane, double &area, double &perimeter, MCGPoint &centroid, MCGSectionMoments &moments, MCGMesh *&out) {
    const auto normal = plane.Axis().Direction();
    const int axis = coordinateAxis(normal);
    ShapeMap vertices, edges;
    if (!axis || !isTiltedConvexBox(shape, axis, vertices, edges)) { return std::nullopt; }

    const double offset = plane.Location().Coord(axis);
    const auto axes = sectionAxes(axis);
    const int u = axes.first, v = axes.second;
    auto anchor = BRep_Tool::Pnt(TopoDS::Vertex(vertices(1)));
    for (const auto &vertex : vertices) {
        const auto p = BRep_Tool::Pnt(TopoDS::Vertex(vertex));
        if (std::abs(p.Coord(axis) - offset) < std::abs(anchor.Coord(axis) - offset)) { anchor = p; }
    }
    anchor.SetCoord(axis, offset);

    std::vector<MCGPoint2> points;
    for (const auto &vertex : vertices) {
        const auto p = BRep_Tool::Pnt(TopoDS::Vertex(vertex));
        if (p.Coord(axis) == offset) { points.push_back({p.Coord(u) - anchor.Coord(u), p.Coord(v) - anchor.Coord(v)}); }
    }
    for (const auto &item : edges) {
        TopoDS_Vertex first, last;
        TopExp::Vertices(TopoDS::Edge(item), first, last);
        auto a = BRep_Tool::Pnt(first), b = BRep_Tool::Pnt(last);
        double sa = a.Coord(axis) - offset, sb = b.Coord(axis) - offset;
        if (!((sa < 0 && sb > 0) || (sa > 0 && sb < 0))) { continue; }
        // Start interpolation at the nearer endpoint and keep the cap in
        // section-local coordinates, including at a distant world placement.
        if (std::abs(sb) < std::abs(sa)) { std::swap(a, b); std::swap(sa, sb); }
        const auto t = sa / (sa - sb);
        points.push_back({std::fma(t, b.Coord(u) - a.Coord(u), a.Coord(u) - anchor.Coord(u)),
                          std::fma(t, b.Coord(v) - a.Coord(v), a.Coord(v) - anchor.Coord(v))});
    }
    const auto outline = sectionOutline(std::move(points));
    if (outline.size() < 3) { return status(); }

    // Integrate the same triangle fan in local coordinates for tiny and remote cuts.
    double twiceArea = 0, firstU = 0, firstV = 0;
    const auto &a = outline.front();
    for (size_t i = 2; i < outline.size(); ++i) {
        const auto &b = outline[i - 1], &c = outline[i];
        const double weight = sectionTurn(a, b, c);
        twiceArea += weight;
        firstU += weight * (a.x + b.x + c.x);
        firstV += weight * (a.y + b.y + c.y);
    }
    if (twiceArea <= 0) { return status(); }
    auto center = anchor;
    center.SetCoord(u, anchor.Coord(u) + firstU / (3 * twiceArea));
    center.SetCoord(v, anchor.Coord(v) + firstV / (3 * twiceArea));
    centroid = toPoint(center);
    // Three edge midpoints integrate quadratic moments exactly on each triangle.
    // Subtract the local centroid before accumulating to preserve tiny remote cuts.
    const double cu = firstU / (3 * twiceArea), cv = firstV / (3 * twiceArea);
    const auto &x = plane.Position().XDirection(), &y = plane.Position().YDirection();
    const auto midpoint = [&](const MCGPoint2 &p, const MCGPoint2 &q, double weight) {
        const double du = (p.x + q.x) / 2 - cu, dv = (p.y + q.y) / 2 - cv;
        const double dx = du * x.Coord(u) + dv * x.Coord(v);
        const double dy = du * y.Coord(u) + dv * y.Coord(v);
        moments.uu += weight * dy * dy;
        moments.vv += weight * dx * dx;
        moments.uv -= weight * dx * dy;
    };
    for (size_t i = 2; i < outline.size(); ++i) {
        const auto &b = outline[i - 1], &c = outline[i];
        const double weight = sectionTurn(a, b, c) / 6;
        midpoint(a, b, weight);
        midpoint(b, c, weight);
        midpoint(c, a, weight);
    }
    auto mesh = makeSectionCap(outline, anchor, axis, normal);
    area = twiceArea / 2;
    for (size_t i = 0; i < outline.size(); ++i) {
        const auto &a = outline[i], &b = outline[(i + 1) % outline.size()];
        perimeter += std::hypot(a.x - b.x, a.y - b.y);
    }
    out = mesh.release();
    return status();
}

std::optional<MCGStatus> sphereSectionMesh(const TopoDS_Shape &shape, const gp_Pln &plane, double linear, double &area, double &perimeter, MCGPoint &centroid, MCGSectionMoments &moments, MCGMesh *&out) {
    const auto normal = plane.Axis().Direction();
    const int axis = coordinateAxis(normal);
    ShapeMap faces;
    if (!axis || !singleClosedShellFaces(shape, 1, faces)) { return std::nullopt; }
    const auto face = TopoDS::Face(faces(1));
    const BRepAdaptor_Surface surface(face);
    if (surface.GetType() != GeomAbs_Sphere) { return std::nullopt; }

    const double roundoff = scaledRoundoff(64, kPi);
    if (std::abs(surface.LastUParameter() - surface.FirstUParameter() - kTwoPi) > roundoff
        || std::abs(surface.FirstVParameter() + kPi / 2) > roundoff
        || std::abs(surface.LastVParameter() - kPi / 2) > roundoff) { return std::nullopt; }
    const auto edges = mapShapes(face, TopAbs_EDGE);
    if (shapeCount(face, TopAbs_WIRE) != 1 || edges.Extent() != 3) { return std::nullopt; }
    int poles = 0, seams = 0;
    for (const auto &item : edges) {
        const auto edge = TopoDS::Edge(item);
        if (BRep_Tool::Degenerated(edge)) { ++poles; }
        else if (BRep_Tool::IsClosed(edge, face)) { ++seams; }
    }
    if (poles != 2 || seams != 1) { return std::nullopt; }

    const auto sphere = surface.Sphere();
    auto center = sphere.Location();
    const double offset = plane.Location().Coord(axis);
    const double distance = std::abs(offset - center.Coord(axis));
    const double radius = sphere.Radius();
    if (distance >= radius) { return status(); }
    // Factoring the circle equation preserves the small positive disk at a
    // near-pole cut. Sampling is only for display, never for the reported area.
    const double squareRadius = (radius - distance) * (radius + distance);
    const double sectionRadius = std::sqrt(squareRadius);
    const auto step = GCPnts_TangentialDeflection::ArcAngularStep(sectionRadius, linear, 0.25, 0);
    const auto count = static_cast<uint32_t>(std::ceil(kTwoPi / step));
    std::vector<MCGPoint2> outline;
    outline.reserve(count);
    for (uint32_t i = 0; i < count; ++i) {
        const double angle = i * (kTwoPi / count);
        outline.push_back({sectionRadius * std::cos(angle), sectionRadius * std::sin(angle)});
    }
    center.SetCoord(axis, offset);
    auto mesh = makeSectionCap(outline, center, axis, normal, sectionRadius);
    area = kPi * squareRadius;
    moments.uu = moments.vv = area * squareRadius / 4;
    centroid = toPoint(center);
    perimeter = kTwoPi * sectionRadius;
    out = mesh.release();
    return status();
}

struct CylindricalTubeWall { gp_Cylinder surface; ShapeMap rims; double length = 0; };

bool collectTubeWall(const TopoDS_Face &face, const BRepAdaptor_Surface &surface, CylindricalTubeWall &wall) {
    if (!fullRoundWallRims(face, surface, wall.rims)) { return false; }
    wall.surface = surface.Cylinder();
    wall.length = surface.LastVParameter() - surface.FirstVParameter();
    return true;
}

std::optional<gp_Pnt> tubeEndCenter(const TopoDS_Face &cap, const CylindricalTubeWall &outer,
                                   const CylindricalTubeWall &inner, double roundoff) {
    const auto axis = outer.surface.Axis();
    const auto support = BRepAdaptor_Surface(cap).Plane();
    if (!support.Axis().IsParallel(axis, 1e-13)) { return std::nullopt; }
    const auto wires = mapShapes(cap, TopAbs_WIRE);
    if (wires.Extent() != 2) { return std::nullopt; }
    std::optional<gp_Pnt> center;
    bool hasInnerRim = false;
    for (const auto &wire : wires) {
        const auto edges = mapShapes(wire, TopAbs_EDGE);
        if (edges.Extent() != 1) { return std::nullopt; }
        const auto &edge = edges(1);
        const bool isOuter = outer.rims.Contains(edge), isInner = inner.rims.Contains(edge);
        if (isOuter == isInner || (isOuter && center) || (isInner && hasInnerRim)) { return std::nullopt; }
        const auto ring = BRepAdaptor_Curve(TopoDS::Edge(edge)).Circle();
        const double radius = isOuter ? outer.surface.Radius() : inner.surface.Radius();
        if (std::abs(ring.Radius() - radius) > roundoff || !ring.Axis().IsParallel(axis, 1e-13)
            || gp_Lin(axis).Distance(ring.Location()) > roundoff || support.Distance(ring.Location()) > roundoff) {
            return std::nullopt;
        }
        if (isOuter) { center = ring.Location(); }
        else { hasInnerRim = true; }
    }
    return center;
}

std::optional<MCGStatus> parallelTubeSectionMesh(const TopoDS_Shape &shape, const gp_Pln &plane, double &area, double &perimeter, MCGPoint &centroid, MCGSectionMoments &moments, MCGMesh *&out) {
    const auto normal = plane.Axis().Direction();
    const int axis = coordinateAxis(normal);
    ShapeMap faces;
    if (!axis || !singleClosedShellFaces(shape, 4, faces)) { return std::nullopt; }

    std::array<CylindricalTubeWall, 2> walls;
    std::array<TopoDS_Face, 2> caps;
    size_t wallCount = 0, capCount = 0;
    for (const auto &item : faces) {
        const auto face = TopoDS::Face(item);
        const BRepAdaptor_Surface surface(face);
        if (surface.GetType() == GeomAbs_Cylinder && wallCount < walls.size()) {
            if (!collectTubeWall(face, surface, walls[wallCount++])) { return std::nullopt; }
        } else if (surface.GetType() == GeomAbs_Plane && capCount < caps.size()) {
            caps[capCount++] = face;
        } else { return std::nullopt; }
    }
    const bool outerFirst = walls[0].surface.Radius() > walls[1].surface.Radius();
    const auto &outer = walls[outerFirst ? 0 : 1], &inner = walls[outerFirst ? 1 : 0];
    const auto tubeAxis = outer.surface.Axis();
    const double outerRadius = outer.surface.Radius(), innerRadius = inner.surface.Radius();
    const double roundoff = scaledRoundoff(32,
        std::max({1.0, outerRadius, tubeAxis.Location().XYZ().Modulus(), inner.surface.Location().XYZ().Modulus(),
                  BRepAdaptor_Surface(caps[0]).Plane().Location().XYZ().Modulus(),
                  BRepAdaptor_Surface(caps[1]).Plane().Location().XYZ().Modulus()}));
    if (tubeAxis.Direction().Dot(normal) != 0 || outerRadius - innerRadius <= roundoff
        || !tubeAxis.IsParallel(inner.surface.Axis(), 1e-13)
        || gp_Lin(tubeAxis).Distance(inner.surface.Location()) > roundoff) { return std::nullopt; }
    const auto first = tubeEndCenter(caps[0], outer, inner, roundoff);
    const auto last = tubeEndCenter(caps[1], outer, inner, roundoff);
    if (!first || !last) { return std::nullopt; }
    const auto endSpan = gp_Vec(*first, *last).Dot(gp_Vec(tubeAxis.Direction()));
    if (outer.length <= roundoff || std::abs(std::abs(endSpan) - outer.length) > roundoff
        || std::abs(inner.length - outer.length) > roundoff) { return std::nullopt; }
    const double span = std::copysign(outer.length, endSpan);
    const double distance = std::abs(plane.Location().Coord(axis) - first->Coord(axis));
    if (distance >= outerRadius) { return status(); }

    // A plane parallel to both walls cuts one rectangle or two disjoint
    // rectangles. Work in this plane's coordinates even at a distant placement.
    const double outerChord = std::sqrt((outerRadius - distance) * (outerRadius + distance));
    const double innerChord = distance >= innerRadius ? 0 : std::sqrt((innerRadius - distance) * (innerRadius + distance));
    const gp_Vec across(normal.Crossed(tubeAxis.Direction()));
    const gp_Vec along = gp_Vec(tubeAxis.Direction()) * span;
    const auto axes = sectionAxes(axis);
    auto anchor = *first;
    anchor.SetCoord(axis, plane.Location().Coord(axis));
    auto mesh = std::make_unique<MCGMesh>();
    mesh->origin = toPoint(anchor);
    const auto appendStrip = [&](double left, double right) {
        const auto corner = [&](double side, const gp_Vec &end) {
            return MCGPoint2{std::fma(side, across.Coord(axes.first), end.Coord(axes.first)),
                             std::fma(side, across.Coord(axes.second), end.Coord(axes.second))};
        };
        const gp_Vec start;
        std::vector<MCGPoint2> outline{corner(left, start), corner(right, start), corner(right, along), corner(left, along)};
        if (sectionTurn(outline[0], outline[1], outline[2]) < 0) { std::swap(outline[1], outline[3]); }
        appendSectionCap(*mesh, outline, axis, normal);
    };
    double width = 2 * outerChord;
    if (innerChord == 0) { appendStrip(-outerChord, outerChord); }
    else {
        appendStrip(-outerChord, -innerChord);
        appendStrip(innerChord, outerChord);
        width = 2 * (outerRadius - innerRadius) * (outerRadius + innerRadius) / (outerChord + innerChord);
    }
    centroid = toPoint(anchor.Translated(along * 0.5));
    area = std::abs(span) * width;
    // The two strips are symmetric about the bore. Factor the difference
    // of cubes to keep thin stock accurate near the inner wall.
    const double second = (outerChord * outerChord + outerChord * innerChord + innerChord * innerChord) / 3;
    const auto product = [&](const gp_Dir &a, const gp_Dir &b) {
        return area * (along.Dot(gp_Vec(a)) * along.Dot(gp_Vec(b)) / 12
                       + second * across.Dot(gp_Vec(a)) * across.Dot(gp_Vec(b)));
    };
    const auto &x = plane.Position().XDirection(), &y = plane.Position().YDirection();
    moments.uu = product(y, y);
    moments.vv = product(x, x);
    moments.uv = -product(x, y);
    perimeter = 2 * (width + (innerChord == 0 ? 1 : 2) * std::abs(span));
    out = mesh.release();
    return status();
}

TopoDS_Face sectionRectangle(const gp_Pln &plane, const std::array<gp_Pnt, 4> &corners) {
    BRepBuilderAPI_MakePolygon border(corners[0], corners[1], corners[2], corners[3], true);
    if (!border.IsDone()) { throw std::runtime_error("OCCT could not construct the section outline."); }
    const BRepBuilderAPI_MakeFace face(plane, border.Wire());
    if (!face.IsDone()) { throw std::runtime_error("OCCT could not construct the section face."); }
    return face.Face();
}

std::optional<TopoDS_Shape> cartesianBoxSection(const ShapeMap &faces, const gp_Pln &plane) {
    const int axis = coordinateAxis(plane.Axis().Direction());
    if (!axis) { return std::nullopt; }
    std::array<std::array<double, 2>, 3> bounds{};
    std::array<size_t, 3> counts{};
    for (const auto &face : faces) {
        const BRepAdaptor_Surface surface(TopoDS::Face(face));
        if (surface.GetType() != GeomAbs_Plane) { return std::nullopt; }
        const auto support = surface.Plane();
        const int match = coordinateAxis(support.Axis().Direction());
        if (!match || counts[match - 1] == 2) { return std::nullopt; }
        bounds[match - 1][counts[match - 1]++] = support.Location().Coord(match);
    }
    for (auto &extent : bounds) {
        if (extent[0] == extent[1]) { return std::nullopt; }
        if (extent[0] > extent[1]) { std::swap(extent[0], extent[1]); }
    }
    const double offset = plane.Location().Coord(axis);
    if (offset < bounds[axis - 1][0] || offset > bounds[axis - 1][1]) { return TopoDS_Shape{}; }
    const auto axes = sectionAxes(axis);
    const auto corner = [&](size_t i, size_t j) {
        gp_Pnt p = plane.Location();
        p.SetCoord(axes.first, bounds[axes.first - 1][i]);
        p.SetCoord(axes.second, bounds[axes.second - 1][j]);
        return p;
    };
    return sectionRectangle(plane, {corner(0, 0), corner(1, 0), corner(1, 1), corner(0, 1)});
}

std::optional<TopoDS_Shape> parallelCylinderSection(const ShapeMap &faces, const gp_Pln &plane) {
    std::optional<gp_Cylinder> cylinder;
    std::vector<gp_Circ> caps;
    for (const auto &face : faces) {
        const BRepAdaptor_Surface surface(TopoDS::Face(face));
        if (surface.GetType() == GeomAbs_Cylinder && !cylinder) { cylinder = surface.Cylinder(); continue; }
        if (surface.GetType() != GeomAbs_Plane) { return std::nullopt; }
        const auto edges = mapShapes(face, TopAbs_EDGE);
        const auto circle = edges.Extent() == 1 ? fullCircleEdge(TopoDS::Edge(edges(1)), 1e-13, true) : std::nullopt;
        if (!circle) { return std::nullopt; }
        caps.push_back(*circle);
    }
    if (!cylinder || caps.size() != 2) { return std::nullopt; }
    const auto axis = cylinder->Axis();
    const auto normal = plane.Axis().Direction();
    if (axis.Direction().Dot(normal) != 0) { return std::nullopt; }
    const double radius = cylinder->Radius();
    for (const auto &cap : caps) {
        const double roundoff = scaledRoundoff(64,
            std::max({1.0, radius, cap.Location().XYZ().Modulus(), axis.Location().XYZ().Modulus()}));
        if (std::abs(radius - cap.Radius()) > roundoff || gp_Lin(axis).Distance(cap.Location()) > roundoff
            || !axis.IsParallel(cap.Axis(), 1e-13)) { return std::nullopt; }
    }
    const auto fromFirstCap = gp_Vec(caps[0].Location(), plane.Location());
    const double offset = fromFirstCap.Dot(gp_Vec(normal));
    if (std::abs(offset) >= radius) { return TopoDS_Shape{}; }
    // Factor the chord equation to retain its precision at tangency.
    const double halfChord = std::sqrt((radius - std::abs(offset)) * (radius + std::abs(offset)));
    const auto chord = gp_Vec(normal.Crossed(axis.Direction())) * halfChord;
    const auto first = caps[0].Location().Translated(gp_Vec(normal) * offset);
    const auto length = gp_Vec(caps[0].Location(), caps[1].Location()).Dot(gp_Vec(axis.Direction()));
    const auto last = first.Translated(gp_Vec(axis.Direction()) * length);
    return sectionRectangle(plane, {first.Translated(-chord), first.Translated(chord),
                                    last.Translated(chord), last.Translated(-chord)});
}

TopoDS_Shape booleanSection(const TopoDS_Shape &shape, const gp_Pln &plane) {
    const BRepBuilderAPI_MakeFace face(plane);
    // At tangency OCCT can clear a shared solid's Free flag even when
    // the Boolean is non-destructive. Keep section topology private.
    BRepBuilderAPI_Copy input(shape, false, false);
    BRepAlgoAPI_Common intersection;
    if (!runBoolean(intersection, input.Shape(), face.Face(), false)) {
        throw std::runtime_error("OCCT could not compute the section.");
    }
    return intersection.Shape();
}

std::optional<TopoDS_Shape> prismaticSection(const TopoDS_Shape &shape, const ShapeMap &faces, const gp_Pln &plane) {
    const int axis = coordinateAxis(plane.Axis().Direction());
    if (!axis) { return std::nullopt; }
    const auto parallelToPlaneNormal = [&](const gp_Dir &direction) {
        return coordinateAxis(direction) == axis;
    };
    std::vector<double> levels;
    double tolerance = Precision::Confusion();
    for (const auto &item : faces) {
        const auto face = TopoDS::Face(item);
        const BRepAdaptor_Surface surface(face);
        if (surface.GetType() == GeomAbs_Plane) {
            const auto support = surface.Plane();
            const auto direction = support.Axis().Direction();
            if (parallelToPlaneNormal(direction)) {
                levels.push_back(support.Location().Coord(axis));
            } else if (direction.Coord(axis) != 0) {
                return std::nullopt;
            }
        } else if (surface.GetType() != GeomAbs_Cylinder
                   || !parallelToPlaneNormal(surface.Cylinder().Axis().Direction())) {
            return std::nullopt;
        }
        tolerance = std::max(tolerance, BRep_Tool::Tolerance(face));
    }
    if (levels.size() < 2) { return std::nullopt; }
    std::sort(levels.begin(), levels.end());
    if (levels.front() == levels.back()) { return std::nullopt; }
    const double offset = plane.Location().Coord(axis);
    if (offset < levels.front() || offset > levels.back()) { return TopoDS_Shape{}; }
    const auto upper = std::lower_bound(levels.begin(), levels.end(), offset);
    // An exact boundary plane intersects the closed solid itself.
    if (*upper == offset) { return std::nullopt; }
    const double low = *std::prev(upper);
    const double high = *upper;
    tolerance = 2 * std::max({tolerance, BRep_Tool::MaxTolerance(shape, TopAbs_EDGE),
                              BRep_Tool::MaxTolerance(shape, TopAbs_VERTEX)});
    if (std::min(offset - low, high - offset) > tolerance || high - low <= 2 * tolerance) {
        return std::nullopt;
    }

    // Every side surface is parallel to the section axis. Between these two
    // transverse faces the footprint is constant, including any inner wires.
    // Sample away from the Boolean coincidence tolerance and put it on the requested plane.
    const double midpoint = low + (high - low) * 0.5;
    auto sample = plane.Location();
    sample.SetCoord(axis, midpoint);
    const auto result = booleanSection(shape, gp_Pln(sample, plane.Axis().Direction()));
    return result.IsNull() ? TopoDS_Shape{} : result.Moved(translationLocation(gp_Vec(sample, plane.Location())));
}

TopoDS_Shape sectionIntersection(const TopoDS_Shape &shape, const gp_Pln &plane) {
    const auto faces = mapShapes(shape, TopAbs_FACE);
    if ((faces.Extent() == 3 || faces.Extent() == 6) && shapeCount(shape, TopAbs_SHELL) == 1) {
        // Exact analytic sections avoid OCCT's Boolean coincidence tolerance.
        if (const auto exact = faces.Extent() == 6 ? cartesianBoxSection(faces, plane)
                                                   : parallelCylinderSection(faces, plane)) { return *exact; }
    }
    if (const auto section = prismaticSection(shape, faces, plane)) { return *section; }
    return booleanSection(shape, plane);
}

// Count exposed edges of all planar regions, including hole boundaries. Shared
// edges between adjacent faces and seams occur twice and add no cut length.
double sectionPerimeter(const TopoDS_Shape &regions) {
    try {
        const auto edges = mapShapes(regions, TopAbs_EDGE);
        std::vector<int> uses(edges.Extent() + 1, 0);
        for (TopExp_Explorer it(regions, TopAbs_EDGE); it.More(); it.Next()) {
            ++uses[edges.FindIndex(it.Current())];
        }
        double length = 0;
        for (int i = 1; i <= edges.Extent(); ++i) {
            const auto edge = TopoDS::Edge(edges(i));
            if (uses[i] != 1 || BRep_Tool::Degenerated(edge)) { continue; }
            const double segment = GCPnts_AbscissaPoint::Length(BRepAdaptor_Curve(edge), 1e-10);
            if (!std::isfinite(segment) || segment <= 0) { return -1; }
            length += segment;
        }
        return std::isfinite(length) && length > 0 ? length : -1;
    } catch (const Standard_Failure &) {
        // Preserve the cap and its area even if an imported edge cannot be integrated.
        return -1;
    }
}
}

MCGStatus mcg_section_mesh(const MCGShape *shape, MCGPlane plane, double *area, double *perimeter, MCGPoint *centroid, MCGSectionMoments *moments, MCGMesh **out) {
    return mcg_section_mesh_detailed(shape, plane, 0.1, area, perimeter, centroid, moments, out);
}

MCGStatus mcg_section_mesh_detailed(const MCGShape *shape, MCGPlane plane, double linear, double *area, double *perimeter, MCGPoint *centroid, MCGSectionMoments *moments, MCGMesh **out) {
    if (!area || !perimeter || !centroid || !moments || !out) { return status(MCG_INVALID_INPUT, "Section outputs are required."); }
    *area = 0; *perimeter = 0; *centroid = {}; *moments = {}; *out = nullptr;
    if (!std::isfinite(linear) || linear < 1e-5 || linear > 0.1) {
        return status(MCG_INVALID_INPUT, "Section mesh deflection must be between 0.00001 and 0.1 mm.");
    }
    const auto &n = plane.normal;
    if (!shape || !inEnvelope(plane.origin) || !isFinite(n) || std::abs(std::hypot(n.x, n.y, n.z) - 1) > 1e-8) {
        return status(MCG_INVALID_INPUT, "A solid and a valid section plane are required.");
    }
    return guarded([&] {
        const gp_Pln section(toPnt(plane.origin), gp_Dir(n.x, n.y, n.z));
        moments->u = toPoint(section.Position().XDirection());
        moments->v = toPoint(section.Position().YDirection());
        if (const auto exact = sphereSectionMesh(shape->solid, section, linear, *area, *perimeter, *centroid, *moments, *out)) { return *exact; }
        if (const auto exact = tiltedBoxSectionMesh(shape->solid, section, *area, *perimeter, *centroid, *moments, *out)) { return *exact; }
        if (const auto exact = parallelTubeSectionMesh(shape->solid, section, *area, *perimeter, *centroid, *moments, *out)) { return *exact; }
        const auto intersection = sectionIntersection(shape->solid, section);
        if (intersection.IsNull()) { return status(); }
        const auto faces = mapShapes(intersection, TopAbs_FACE);
        if (faces.IsEmpty()) { return status(); }
        // The Boolean can include lower-dimensional contact at the plane. Only the
        // planar regions represent cut material. Keep their inner wires for voids.
        const auto regions = makeCompound(faces);
        // Nonadaptive quadrature can miss the curvature of trimmed spline
        // boundaries, with different errors after a rigid rotation.
        // Anchor the integration near the cut even when the plane origin is distant.
        TopExp_Explorer vertices(regions, TopAbs_VERTEX);
        GProp_GProps properties(vertices.More() ? BRep_Tool::Pnt(TopoDS::Vertex(vertices.Current())) : section.Location());
        BRepGProp::SurfaceProperties(regions, properties, 1e-10);
        const double sectionArea = properties.Mass();
        const auto center = toPoint(properties.CentreOfMass());
        if (!std::isfinite(sectionArea) || sectionArea <= 0 || !isFinite(center)) {
            return status(MCG_INVALID_SHAPE, "The section could not be measured.");
        }
        // A near-tangent cut can be much smaller than the body's features.
        IMeshTools_Parameters parameters;
        parameters.Deflection = linear; parameters.Angle = 0.25; parameters.MinSize = Precision::Confusion();
        const DisplayMeshLimit limit{linear < 0.1 ? size_t(500000) : size_t(0), {}};
        const auto result = tessellateDisplay(MCGShape{regions}, parameters, out, false, limit);
        if (result.code == MCG_OK) {
            *area = sectionArea;
            *centroid = center;
            *perimeter = sectionPerimeter(regions);
            const auto tensor = properties.MatrixOfInertia();
            const auto u = section.Position().XDirection().XYZ(), v = section.Position().YDirection().XYZ();
            moments->uu = u.Dot(tensor * u);
            moments->vv = v.Dot(tensor * v);
            moments->uv = u.Dot(tensor * v);
        }
        return result;
    });
}

void mcg_release_mesh(MCGMesh *mesh) { delete mesh; }

namespace {
constexpr size_t maxDrawingSpans = 30000;
constexpr size_t maxDrawingPoints = 400000;

bool hasComplexDrawingSurfaces(const ShapeMap &faces) {
    // OCCT's exact hider intersects edge curves with each candidate surface.
    // Long or dense spline patches make those intersections costly even on
    // bodies with few faces. STEP preserves this geometry without its history.
    constexpr int maxSplineSpans = 8;
    constexpr size_t maxSplinePoles = 128;
    for (const auto &item : faces) {
        const BRepAdaptor_Surface surface(TopoDS::Face(item));
        if (surface.GetType() != GeomAbs_BSplineSurface) { continue; }
        if (surface.NbUKnots() - 1 > maxSplineSpans || surface.NbVKnots() - 1 > maxSplineSpans ||
            static_cast<size_t>(surface.NbUPoles()) * surface.NbVPoles() > maxSplinePoles) {
            return true;
        }
    }
    return false;
}

MCGStatus drawingDetailLimit() {
    return status(MCG_UNSUPPORTED_TOPOLOGY, "This drawing view exceeds the vector detail limit.");
}

MCGStatus appendFacetedSpan(const gp_XY &start, const gp_XY &end, std::vector<MCGPoint2> &points,
                            std::vector<MCGDrawingSpan> &spans, size_t spanLimit = maxDrawingSpans) {
    if (!std::isfinite(start.X()) || !std::isfinite(start.Y()) || !std::isfinite(end.X()) || !std::isfinite(end.Y())) {
        return status(MCG_INVALID_SHAPE, "A drawing curve produced nonfinite coordinates.");
    }
    if ((end - start).SquareModulus() <= 1e-20) { return status(); }
    if (spans.size() >= spanLimit || points.size() > maxDrawingPoints - 2) { return drawingDetailLimit(); }
    spans.push_back({points.size(), 2});
    points.push_back({start.X(), start.Y()});
    points.push_back({end.X(), end.Y()});
    return status();
}

std::optional<MCGDrawingCircularArc> proveFacetedRim(const TopoDS_Edge &edge, const BRepAdaptor_Curve &curve,
                                                   const gp_Circ &circle, const gp_Pnt &midpoint, const gp_Dir &normal,
                                                   const EdgeFaces &incidence, IntCurvesFace_ShapeIntersector &intersector,
                                                   double reach, double chordTolerance) {
    const auto radius = circle.Radius();
    const auto first = curve.FirstParameter(), last = curve.LastParameter();
    if (!std::isfinite(first) || !std::isfinite(last) || !std::isfinite(radius)
        || radius <= Precision::Confusion() || (last - first) * radius <= Precision::Confusion()) { return std::nullopt; }
    // The candidate comes from a visible interval of this very edge. Put it
    // back on the analytic curve before checking its depth against the B-rep.
    const auto parameter = ElCLib::InPeriod(ElCLib::Parameter(circle, midpoint), first, first + kTwoPi);
    if (!(parameter > first && parameter < last)) { return std::nullopt; }
    const auto point = curve.Value(parameter);
    if (point.Distance(midpoint) > chordTolerance) { return std::nullopt; }
    const auto *incident = incidence.Seek(edge);
    if (!incident) { return std::nullopt; }
    const double selfTolerance = 2 * std::max(Precision::Confusion(), BRep_Tool::Tolerance(edge));
    intersector.Perform(gp_Lin(point, normal), -selfTolerance, reach);
    if (!intersector.IsDone()) { return std::nullopt; }
    for (int index = 1; index <= intersector.NbPnt(); ++index) {
        const auto distance = intersector.WParameter(index);
        const auto &hitFace = intersector.Face(index);
        if (!std::isfinite(distance) || distance > selfTolerance
            || std::none_of(incident->begin(), incident->end(), [&](const auto &face) { return face.IsSame(hitFace); })) {
            return std::nullopt;
        }
    }
    const auto center = toPoint(circle.Location()), axis = toPoint(circle.Axis().Direction()), anchor = toPoint(point);
    if (!isFinite(center) || !isFinite(axis) || !isFinite(anchor)) { return std::nullopt; }
    return MCGDrawingCircularArc{center, axis, anchor, radius};
}

using PocketCorners = std::array<gp_Pnt, 4>;

struct PocketSide {
    TopoDS_Edge edge;
    gp_Pnt start, end;
};

using PocketSides = std::array<PocketSide, 4>;

gp_Pnt pocketMidpoint(const gp_Pnt &first, const gp_Pnt &last) {
    return first.Translated(gp_Vec(first, last) * 0.5);
}

bool isRectangularPocketProfile(const PocketCorners &points, double tolerance) {
    const gp_Vec first(points[0], points[1]), second(points[1], points[2]);
    const auto firstLength = first.Magnitude(), secondLength = second.Magnitude();
    return firstLength > 8 * tolerance && secondLength > 8 * tolerance
        && std::abs(first.Dot(second)) <= tolerance * std::min(firstLength, secondLength)
        && points[0].Translated(second).Distance(points[3]) <= tolerance;
}

std::optional<PocketSide> straightPocketSide(const TopoDS_Edge &edge, double tolerance) {
    if (!isGeometricEdge(edge) || !isOriented(edge)) { return std::nullopt; }
    const BRepAdaptor_Curve curve(edge);
    const auto low = curve.FirstParameter(), high = curve.LastParameter();
    if (curve.GetType() != GeomAbs_Line || !std::isfinite(low) || !std::isfinite(high) || high - low <= tolerance) {
        return std::nullopt;
    }
    TopoDS_Vertex first, last;
    TopExp::Vertices(edge, first, last);
    if (first.IsNull() || last.IsNull() || first.IsSame(last)) { return std::nullopt; }
    const auto start = BRep_Tool::Pnt(first), end = BRep_Tool::Pnt(last);
    if (curve.Value(low).Distance(start) > tolerance || curve.Value(high).Distance(end) > tolerance) {
        return std::nullopt;
    }
    return PocketSide{edge, start, end};
}

std::optional<PocketSides> pocketWireSides(const TopoDS_Wire &wire, const PocketCorners &corners, double tolerance) {
    if (wire.IsNull() || !BRep_Tool::IsClosed(wire) || shapeCount(wire, TopAbs_VERTEX) != 4) { return std::nullopt; }
    PocketSides sides;
    size_t matched = 0;
    for (TopoDS_Iterator iterator(wire); iterator.More(); iterator.Next()) {
        if (++matched > sides.size() || iterator.Value().ShapeType() != TopAbs_EDGE) { return std::nullopt; }
        auto side = straightPocketSide(TopoDS::Edge(iterator.Value()), tolerance);
        if (!side) { return std::nullopt; }
        bool found = false;
        for (size_t index = 0; index < corners.size(); ++index) {
            const auto &start = corners[index], &end = corners[(index + 1) % corners.size()];
            const auto forward = start.Distance(side->start) <= tolerance && end.Distance(side->end) <= tolerance;
            const auto reverse = start.Distance(side->end) <= tolerance && end.Distance(side->start) <= tolerance;
            if (!forward && !reverse) { continue; }
            if (!sides[index].edge.IsNull()) { return std::nullopt; }
            if (reverse) { std::swap(side->start, side->end); }
            sides[index] = *side;
            found = true;
            break;
        }
        if (!found) { return std::nullopt; }
    }
    return matched == sides.size() ? std::optional(sides) : std::nullopt;
}

bool facingPocketPlane(const TopoDS_Face &face, const gp_Pnt &origin, const gp_Dir &direction, double tolerance) {
    gp_Pln plane;
    return isOriented(face) && BRepAdaptor_Surface(face).GetType() == GeomAbs_Plane && supportPlane(face, plane)
        && plane.Axis().Direction().Dot(direction) > 1 - 1e-10 && plane.Distance(origin) <= tolerance;
}

TopoDS_Face adjacentPocketFace(const EdgeFaces &incidence, const TopoDS_Edge &edge, const TopoDS_Face &face) {
    const auto *adjacent = incidence.Seek(edge);
    if (!adjacent || adjacent->Size() != 2) { return {}; }
    TopoDS_Face other;
    bool found = false;
    for (const auto &neighbor : *adjacent) {
        if (neighbor.IsSame(face)) { found = true; }
        else { other = TopoDS::Face(neighbor); }
    }
    return found ? other : TopoDS_Face();
}

bool pocketWallBoundaryAt(const TopoDS_Face &wall, const TopoDS_Face &hit, const gp_Pnt &point,
                          const EdgeFaces &incidence, double tolerance) {
    for (TopExp_Explorer edges(wall, TopAbs_EDGE); edges.More(); edges.Next()) {
        const auto edge = TopoDS::Edge(edges.Current());
        const auto neighbor = adjacentPocketFace(incidence, edge, wall);
        if (neighbor.IsNull() || !neighbor.IsSame(hit)) { continue; }
        const auto side = straightPocketSide(edge, tolerance);
        if (!side) { continue; }
        const gp_Vec offset(side->start, point), segment(side->start, side->end);
        const auto length = segment.Magnitude(), along = offset.Dot(segment) / length;
        if (along >= -tolerance && along <= length + tolerance && offset.Crossed(segment).Magnitude() <= tolerance * length) {
            return true;
        }
    }
    return false;
}

bool visiblePocketSide(const PocketSide &side, const TopoDS_Face &floor, const TopoDS_Face &wall, const gp_Dir &direction,
                       const gp_Pnt &center, const EdgeFaces &incidence, IntCurvesFace_ShapeIntersector &intersector,
                       double reach, double tolerance) {
    const gp_Vec span(side.start, side.end);
    const auto middle = pocketMidpoint(side.start, side.end);
    const gp_Dir inward(gp_Vec(middle, center));
    const auto offset = std::min(32 * tolerance, middle.Distance(center) * 0.25);
    for (const auto fraction : {0.5, 0.25, 0.75, 0.125, 0.375, 0.625, 0.875, 0.0625, 0.9375}) {
        const auto point = side.start.Translated(span * fraction);
        // In an end-on view the floor side can coincide with its own mouth rim. Only
        // a boundary shared by that specific pocket wall can account for such a hit.
        intersector.Perform(gp_Lin(point, direction), tolerance, reach);
        if (!intersector.IsDone()) { continue; }
        bool blocked = false;
        for (int index = 1; index <= intersector.NbPnt(); ++index) {
            const auto &hit = intersector.Face(index);
            if (hit.IsSame(wall)) { continue; }
            if (intersector.State(index) != TopAbs_ON
                || !pocketWallBoundaryAt(wall, hit, intersector.Pnt(index), incidence, tolerance)) {
                blocked = true;
                break;
            }
        }
        if (blocked) { continue; }
        // Confirm the immediately adjacent trimmed floor is the first visible face,
        // so a coincident edge on another face cannot substitute for the floor.
        intersector.Perform(gp_Lin(point.Translated(gp_Vec(inward) * offset), direction), -tolerance, reach);
        if (!intersector.IsDone()) { continue; }
        bool seesFloor = false;
        for (int index = 1; index <= intersector.NbPnt(); ++index) {
            if (!intersector.Face(index).IsSame(floor) || std::abs(intersector.WParameter(index)) > tolerance) {
                blocked = true;
                break;
            }
            seesFloor |= intersector.State(index) == TopAbs_IN;
        }
        if (seesFloor && !blocked) { return true; }
    }
    return false;
}

MCGStatus prepareDrawingMesh(const TopoDS_Shape &shape, double diagonal, MCGDrawingMesh &drawingMesh,
                             const std::vector<TopoDS_Shape> *assembly = nullptr) {
    if (!std::isfinite(diagonal) || diagonal <= Precision::Confusion()) {
        return status(MCG_INVALID_SHAPE, "The drawing body needs finite bounds.");
    }
    // Work on a private triangulation sharing immutable geometry handles.
    // The drawing neither replaces the display mesh nor changes the exact B-rep.
    BRepBuilderAPI_Copy copy(shape, false, false);
    drawingMesh.input = copy.Shape();
    drawingMesh.diagonal = diagonal;
    auto &input = drawingMesh.input;
    auto &owners = drawingMesh.owners;
    if (assembly) {
        drawingMesh.bodyCount = assembly->size();
        for (size_t index = 0; index < assembly->size(); ++index) {
            const auto body = copy.ModifiedShape((*assembly)[index]);
            for (const auto kind : {TopAbs_EDGE, TopAbs_FACE}) {
                for (const auto &primitive : mapShapes(body, kind)) {
                    if (auto existing = owners.ChangeSeek(primitive)) {
                        if (*existing != index) { *existing = assembly->size(); }
                    } else { owners.Bind(primitive, index); }
                }
            }
        }
    }
    // Keep a bounded occlusion pass even for assemblies with many small curved
    // parts. Retry only their private drawing mesh at a coarser angular tolerance.
    // Neither model dimensions nor the kernel's section surfaces use this mesh.
    auto &deflection = drawingMesh.deflection;
    deflection = std::max(0.005, diagonal * 0.00005);
    double angle = 0.18;
    const auto faces = mapShapes(input, TopAbs_FACE);
    for (int attempt = 0; ; ++attempt) {
        BRepMesh_IncrementalMesh mesh(input, deflection, false, angle, faces.Extent() >= 16);
        if (!mesh.IsDone()) { return status(MCG_KERNEL_ERROR, "OCCT could not tessellate the drawing body."); }
        // Preserve the existing detail choices for assemblies that already fit.
        // Only the final mesh can use the reserve for dense assemblies (Maranello
        // needs about 411k triangles). Never relax the vector output limits.
        constexpr int lastAttempt = 2;
        size_t remainingTriangles = !assembly ? 150000 : (attempt == lastAttempt ? 500000 : 300000);
        bool fits = true;
        for (const auto &item : faces) {
            TopLoc_Location location;
            const auto &triangulation = BRep_Tool::Triangulation(TopoDS::Face(item), location);
            if (triangulation.IsNull() || triangulation->NbTriangles() <= 0) {
                return status(MCG_INVALID_SHAPE, "A face has no drawing triangulation.");
            }
            const auto count = static_cast<size_t>(triangulation->NbTriangles());
            if (count > remainingTriangles) { fits = false; break; }
            remainingTriangles -= count;
        }
        if (fits) { break; }
        if (!assembly) { return drawingDetailLimit(); }
        if (attempt == lastAttempt) {
            return status(MCG_UNSUPPORTED_TOPOLOGY, "The assembly drawing mesh is too detailed. Hide some bodies or simplify their geometry.");
        }
        BRepTools::Clean(input);
        angle *= 1.5;
        deflection *= 2;
    }
    return status();
}

MCGStatus projectDrawingMesh(const MCGDrawingMesh &mesh, const gp_Ax2 &frame, bool includesHiddenEdges,
                             MCGDrawing **out, MCGPoint2 *anchors = nullptr) {
    const auto &input = mesh.input;
    const auto &owners = mesh.owners;
    const auto diagonal = mesh.diagonal, deflection = mesh.deflection;
    const bool assembly = mesh.bodyCount != 0;
    HLRBRep_PolyAlgo algorithm;
    algorithm.Projector(HLRAlgo_Projector(frame));
    algorithm.Load(input);
    algorithm.Update();
    const auto origin = frame.Location().XYZ();
    const auto right = frame.XDirection().XYZ(), up = frame.YDirection().XYZ();
    auto drawing = std::make_unique<MCGDrawing>();
    drawing->usesFacetedVisibility = true;
    const auto sourceEdges = assembly ? ShapeMap{} : mapShapes(input, TopAbs_EDGE);
    const auto incidence = assembly ? EdgeFaces{} : edgeFaceMap(input);
    struct RimSamples { unsigned char tried = 0, deferred = 0; };
    struct ObliqueCandidate { int index; TopoDS_Edge edge; gp_Pnt midpoint; };
    std::vector<RimSamples> attempts(sourceEdges.Extent() + 1);
    constexpr unsigned char maxSamplesPerRim = 6;
    constexpr size_t maxRimRays = 192;
    std::vector<ObliqueCandidate> obliqueCandidates;
    IntCurvesFace_ShapeIntersector intersector;
    bool hasIntersector = false;
    size_t remainingRays = assembly ? 0 : maxRimRays;
    const auto verifyRim = [&](int index, const TopoDS_Edge &edge, const BRepAdaptor_Curve &curve,
                               const gp_Circ &circle, const gp_Pnt &point) {
        if (!hasIntersector) {
            intersector.Load(input, Precision::Confusion());
            hasIntersector = true;
        }
        ++attempts[index].tried;
        --remainingRays;
        if (const auto rim = proveFacetedRim(edge, curve, circle, point, frame.Direction(), incidence, intersector,
                                            diagonal + 1, 1.5 * deflection)) {
            drawing->visibleCircularArcs.push_back(*rim);
            attempts[index].tried = maxSamplesPerRim;
        }
    };
    HLRAlgo_EdgeIterator iterator;
    HLRAlgo_EdgeStatus edgeStatus;
    for (algorithm.InitHide(); algorithm.MoreHide(); algorithm.NextHide()) {
        TopoDS_Shape source;
        bool smooth, sewn, outline, internalOutline;
        const auto &vertices = algorithm.Hide(edgeStatus, source, smooth, sewn, outline, internalOutline);
        if (!internalOutline && smooth && !outline) { continue; }
        const auto owner = assembly && !source.IsNull() ? owners.Seek(source) : nullptr;
        // The polygon HLR projector may normalize away the view translation.
        // Project the original segment in the requested drawing frame.
        const auto point = vertices.Pnt1 - origin;
        const auto vector = vertices.Pnt2 - vertices.Pnt1;
        const gp_XY start(point.Dot(right), point.Dot(up)), delta(vector.Dot(right), vector.Dot(up));
        for (iterator.InitVisible(edgeStatus); iterator.MoreVisible(); iterator.NextVisible()) {
            double first, last;
            float firstTolerance, lastTolerance;
            iterator.Visible(first, firstTolerance, last, lastTolerance);
            // Assembly HLR emits two-point segments, including the many short
            // segments on circular rims. Keep the same total point ceiling.
            auto result = appendFacetedSpan(start + first * delta, start + last * delta, drawing->points, drawing->spans,
                                            assembly ? maxDrawingPoints / 2 : maxDrawingSpans);
            if (result.code != MCG_OK) { return result; }
            if (owner && *owner < mesh.bodyCount && std::abs(last - first) * delta.Modulus() > Precision::Confusion()) {
                const double rightmost = delta.X() >= 0 ? last : first;
                const auto point = start + rightmost * delta;
                auto &anchor = anchors[*owner];
                if (!std::isfinite(anchor.x) || point.X() > anchor.x) { anchor = {point.X(), point.Y()}; }
            }
            if (!remainingRays || smooth || internalOutline || source.IsNull() || source.ShapeType() != TopAbs_EDGE
                || std::abs(last - first) * delta.Modulus() <= Precision::Confusion()) { continue; }
            const auto index = sourceEdges.FindIndex(source);
            if (index == 0 || attempts[index].tried >= maxSamplesPerRim) { continue; }
            const auto edge = TopoDS::Edge(source);
            if (BRep_Tool::Degenerated(edge)) { continue; }
            const BRepAdaptor_Curve curve(edge);
            if (curve.GetType() != GeomAbs_Circle) { continue; }
            const auto circle = curve.Circle();
            const auto facing = std::abs(circle.Axis().Direction().Dot(frame.Direction()));
            const double middle = (first + last) * 0.5;
            const gp_Pnt point(vertices.Pnt1 + middle * (vertices.Pnt2 - vertices.Pnt1));
            if (facing >= 0.65) {
                verifyRim(index, edge, curve, circle, point);
            } else if (facing > 1e-6 && obliqueCandidates.size() < maxRimRays
                       && attempts[index].deferred < maxSamplesPerRim) {
                ++attempts[index].deferred;
                obliqueCandidates.push_back({index, edge, point});
            }
        }
        if (!includesHiddenEdges) { continue; }
        for (iterator.InitHidden(edgeStatus); iterator.MoreHidden(); iterator.NextHidden()) {
            double first, last;
            float firstTolerance, lastTolerance;
            iterator.Hidden(first, firstTolerance, last, lastTolerance);
            const auto result = appendFacetedSpan(start + first * delta, start + last * delta,
                                                  drawing->hiddenPoints, drawing->hiddenSpans);
            if (result.code != MCG_OK) { return result; }
        }
    }
    // Give the more directly facing rims their original ray budget before considering oblique candidates.
    for (const auto &candidate : obliqueCandidates) {
        if (!remainingRays) { break; }
        if (attempts[candidate.index].tried >= maxSamplesPerRim) { continue; }
        const BRepAdaptor_Curve curve(candidate.edge);
        verifyRim(candidate.index, candidate.edge, curve, curve.Circle(), candidate.midpoint);
    }
    if (drawing->spans.empty()) { return status(MCG_EMPTY_RESULT, "The drawing view has no visible outlines."); }
    *out = drawing.release();
    return status();
}
MCGStatus parseDrawingFrame(MCGPoint origin, MCGPoint right, MCGPoint towardViewer, double envelope,
                            const char *invalidMessage, gp_Ax2 &frame) {
    const auto rl = std::hypot(right.x, right.y, right.z), nl = std::hypot(towardViewer.x, towardViewer.y, towardViewer.z);
    if (!inEnvelope(origin, envelope) || !std::isfinite(rl) || !std::isfinite(nl)
        || rl <= Precision::Confusion() || nl <= Precision::Confusion()) { return status(MCG_INVALID_INPUT, invalidMessage); }
    const gp_Dir x(right.x / rl, right.y / rl, right.z / rl), n(towardViewer.x / nl, towardViewer.y / nl, towardViewer.z / nl);
    if (std::abs(x.Dot(n)) > 1e-8) { return status(MCG_INVALID_INPUT, "A drawing view requires perpendicular right and viewing directions."); }
    frame = gp_Ax2(toPnt(origin), n, x);
    return status();
}
}

MCGStatus mcg_rectangular_pocket_witness(const MCGShape *shape, const MCGPoint entryCorners[4],
                                        const MCGPoint floorCorners[4], MCGRectangularPocketWitness *out) {
    if (!shape || !entryCorners || !floorCorners || !out) {
        return status(MCG_INVALID_INPUT, "A pocket witness needs a solid, two rectangles, and an output.");
    }
    *out = {};
    return guarded([&] {
        if (shape->solid.IsNull() || shapeCount(shape->solid, TopAbs_SOLID) != 1) { return status(); }
        PocketCorners entry, lower;
        const auto tolerance = 8 * Precision::Confusion();
        for (size_t index = 0; index < entry.size(); ++index) {
            if (!inEnvelope(entryCorners[index], 2 * kEnvelopeLimit) || !inEnvelope(floorCorners[index], 2 * kEnvelopeLimit)) {
                return status();
            }
            entry[index] = toPnt(entryCorners[index]);
            lower[index] = toPnt(floorCorners[index]);
        }
        const gp_Vec rise(lower[0], entry[0]);
        const auto depth = rise.Magnitude();
        if (depth <= 8 * tolerance || !isRectangularPocketProfile(lower, tolerance)
            || !isRectangularPocketProfile(entry, tolerance)) { return status(); }
        const gp_Dir direction(rise);
        const auto lowerPlane = gp_Pln(lower[0], direction);
        for (size_t index = 0; index < lower.size(); ++index) {
            if (lowerPlane.Distance(lower[index]) > tolerance
                || lower[index].Translated(rise).Distance(entry[index]) > tolerance) { return status(); }
        }

        const auto faces = mapShapes(shape->solid, TopAbs_FACE);
        // Visibility below uses bounded rays on trimmed native faces. Treat a model
        // beyond the inspection limit as unverifiable rather than using its mesh.
        constexpr int maximumPocketFaces = 4096;
        if (faces.Extent() > maximumPocketFaces) { return status(); }
        TopoDS_Face floor;
        PocketSides sides;
        std::vector<TopoDS_Face> entryCandidates;
        for (const auto &item : faces) {
            const auto face = TopoDS::Face(item);
            if (facingPocketPlane(face, entry[0], direction, tolerance)) { entryCandidates.push_back(face); }
            if (!facingPocketPlane(face, lower[0], direction, tolerance) || shapeCount(face, TopAbs_WIRE) != 1) { continue; }
            const auto match = pocketWireSides(BRepTools::OuterWire(face), lower, tolerance);
            if (!match) { continue; }
            if (!floor.IsNull()) { return status(); }
            floor = face;
            sides = *match;
        }
        if (floor.IsNull()) { return status(); }
        const auto center = pocketMidpoint(sides[0].start, sides[2].start);
        const auto incidence = edgeFaceMap(shape->solid);
        std::array<TopoDS_Face, 4> walls;
        for (size_t index = 0; index < walls.size(); ++index) {
            const auto &side = sides[index];
            const auto middle = pocketMidpoint(side.start, side.end);
            const auto &wall = walls[index] = adjacentPocketFace(incidence, side.edge, floor);
            // Pocket walls face into the void. A raised rectangle with the same
            // coordinates would have walls facing away from its center.
            if (wall.IsNull() || !facingPocketPlane(wall, middle, gp_Dir(gp_Vec(middle, center)), tolerance)) {
                return status();
            }
        }

        int intactEntries = 0;
        auto entryCenter = pocketMidpoint(entry[0], entry[2]);
        for (const auto &candidate : entryCandidates) {
            const auto outer = BRepTools::OuterWire(candidate);
            for (TopExp_Explorer wires(candidate, TopAbs_WIRE); wires.More(); wires.Next()) {
                const auto wire = TopoDS::Wire(wires.Current());
                if (wire.IsSame(outer)) { continue; }
                const auto mouth = pocketWireSides(wire, entry, tolerance);
                if (!mouth) { continue; }
                bool connected = true;
                for (size_t index = 0; index < walls.size(); ++index) {
                    const auto wall = adjacentPocketFace(incidence, (*mouth)[index].edge, candidate);
                    connected &= !wall.IsNull() && wall.IsSame(walls[index]);
                }
                if (connected) {
                    ++intactEntries;
                    entryCenter = pocketMidpoint((*mouth)[0].start, (*mouth)[2].start);
                }
            }
        }

        IntCurvesFace_ShapeIntersector intersector;
        intersector.Load(shape->solid, tolerance);
        constexpr double reach = 8 * kEnvelopeLimit;
        MCGRectangularPocketWitness witness{};
        witness.found = 1;
        witness.intactEntry = intactEntries == 1;
        witness.entryCenter = toPoint(entryCenter);
        witness.floorCenter = toPoint(center);
        for (size_t index = 0; index < walls.size(); ++index) {
            const auto &side = sides[index];
            witness.floorEdges[index] = {toPoint(side.start), toPoint(side.end),
                visiblePocketSide(side, floor, walls[index], direction, center, incidence, intersector, reach, tolerance)};
        }
        *out = witness;
        return status();
    });
}

static MCGStatus drawingLines(const MCGShape *shape, MCGPoint origin, MCGPoint right, MCGPoint towardViewer,
                              bool includesHiddenEdges, bool usesFacetedVisibility, bool assembly, MCGDrawing **out) {
    if (const auto r = initOut(out, "A drawing output is required."); r.code != MCG_OK) { return r; }
    if (!shape || shape->solid.IsNull()) { return status(MCG_INVALID_INPUT, "A solid and a valid drawing view are required."); }
    return guarded([&] {
        gp_Ax2 frame;
        if (const auto view = parseDrawingFrame(origin, right, towardViewer, kEnvelopeLimit,
                                                "A solid and a valid drawing view are required.", frame);
            view.code != MCG_OK) { return view; }

        // Exact hidden-line removal compares edges with faces. Bound that work
        // before constructing visibility data on the shared geometry worker.
        constexpr size_t maxFaceEdgePairs = 2000000;
        const auto faces = mapShapes(shape->solid, TopAbs_FACE);
        const auto faceCount = static_cast<size_t>(faces.Extent());
        const auto edgeCount = static_cast<size_t>(shapeCount(shape->solid, TopAbs_EDGE));
        if (edgeCount == 0 || faceCount == 0 || faceCount > maxFaceEdgePairs / edgeCount) {
            return status(MCG_UNSUPPORTED_TOPOLOGY, assembly ?
                "This assembly exceeds the exact visibility budget. Hide detailed components or choose Sampled." :
                "This body has too much geometry for an exact drawing view.");
        }

        Bnd_Box bounds;
        BRepBndLib::Add(shape->solid, bounds);
        const auto span = bounds.CornerMin().Distance(bounds.CornerMax());
        const auto deflection = std::max(Precision::Confusion(), span * 0.00005);
        if (usesFacetedVisibility || hasComplexDrawingSurfaces(faces)) {
            if (assembly) {
                return status(MCG_UNSUPPORTED_TOPOLOGY, "Exact visibility cannot resolve dense splines. Hide them or choose Sampled.");
            }
            MCGDrawingMesh mesh;
            const auto prepared = prepareDrawingMesh(shape->solid, span, mesh);
            if (prepared.code != MCG_OK) { return prepared; }
            return projectDrawingMesh(mesh, frame, includesHiddenEdges != 0, out);
        }

        occ::handle<HLRBRep_Algo> algorithm = new HLRBRep_Algo();
        algorithm->Projector(HLRAlgo_Projector(frame));
        algorithm->Add(shape->solid);
        algorithm->Update();
        algorithm->Hide();
        HLRBRep_HLRToShape linework(algorithm);
        auto drawing = std::make_unique<MCGDrawing>();
        const auto append = [&](const TopoDS_Shape &compound, std::vector<MCGPoint2> &points,
                                std::vector<MCGDrawingSpan> &spans) -> MCGStatus {
            for (TopExp_Explorer edges(compound, TopAbs_EDGE); edges.More(); edges.Next()) {
                const auto edge = TopoDS::Edge(edges.Current());
                if (BRep_Tool::Degenerated(edge)) { continue; }
                occ::handle<Geom2d_Curve> curve;
                occ::handle<Geom_Surface> surface;
                TopLoc_Location location;
                double firstParameter, lastParameter;
                BRep_Tool::CurveOnSurface(edge, curve, surface, location, firstParameter, lastParameter);
                if (curve.IsNull() || !std::isfinite(firstParameter) || !std::isfinite(lastParameter)) {
                    return status(MCG_INVALID_SHAPE, "A drawing curve could not be read.");
                }
                // HLR's projected edges carry their exact p-curves on the XY plane.
                const Geom2dAdaptor_Curve adaptor(curve, firstParameter, lastParameter);
                const GCPnts_TangentialDeflection samples(adaptor, 0.08, deflection);
                const auto first = points.size();
                const auto count = static_cast<size_t>(samples.NbPoints());
                if (spans.size() >= maxDrawingSpans || count > maxDrawingPoints - first) {
                    return status(MCG_UNSUPPORTED_TOPOLOGY, "This drawing view exceeds the vector detail limit.");
                }
                for (int index = 1; index <= samples.NbPoints(); ++index) {
                    const auto point = samples.Value(index);
                    if (!std::isfinite(point.X()) || !std::isfinite(point.Y())) {
                        return status(MCG_INVALID_SHAPE, "A drawing curve produced nonfinite coordinates.");
                    }
                    points.push_back({point.X(), point.Y()});
                }
                if (count >= 2) { spans.push_back({first, count}); }
                else { points.resize(first); }
            }
            return status();
        };
        for (const auto &compound : {linework.VCompound(), linework.OutLineVCompound()}) {
            const auto result = append(compound, drawing->points, drawing->spans);
            if (result.code != MCG_OK) { return result; }
        }
        if (drawing->spans.empty()) { return status(MCG_EMPTY_RESULT, "The drawing view has no visible outlines."); }
        if (includesHiddenEdges) {
            // HLR keeps smooth transitions and periodic seams in separate categories.
            for (const auto &compound : {linework.HCompound(), linework.OutLineHCompound()}) {
                const auto result = append(compound, drawing->hiddenPoints, drawing->hiddenSpans);
                if (result.code != MCG_OK) { return result; }
            }
        }

        if (assembly) {
            *out = drawing.release();
            return status();
        }

        // Use the same visibility result before projection so coincident circles at different
        // depths do not make a hidden opening appear visible.
        const auto visibleEdges = linework.CompoundOfEdges(HLRBRep_Sharp, true, true);
        for (TopExp_Explorer edges(visibleEdges, TopAbs_EDGE); edges.More(); edges.Next()) {
            const auto edge = TopoDS::Edge(edges.Current());
            if (BRep_Tool::Degenerated(edge)) { continue; }
            const BRepAdaptor_Curve curve(edge);
            if (curve.GetType() != GeomAbs_Circle) { continue; }
            const auto first = curve.FirstParameter(), last = curve.LastParameter();
            const auto circle = curve.Circle();
            const auto radius = circle.Radius();
            if (!std::isfinite(first) || !std::isfinite(last) || !std::isfinite(radius)
                || radius <= Precision::Confusion() || (last - first) * radius <= Precision::Confusion()) { continue; }
            const auto center = toPoint(circle.Location());
            const auto normal = toPoint(circle.Axis().Direction());
            const auto point = toPoint(curve.Value(first + (last - first) / 2));
            if (!isFinite(center) || !isFinite(normal) || !isFinite(point)) { continue; }
            if (drawing->visibleCircularArcs.size() >= maxDrawingSpans) {
                return status(MCG_UNSUPPORTED_TOPOLOGY, "This drawing view exceeds the vector detail limit.");
            }
            drawing->visibleCircularArcs.push_back({center, normal, point, radius});
        }
        *out = drawing.release();
        return status();
    });
}

MCGStatus mcg_drawing_lines(const MCGShape *shape, MCGPoint origin, MCGPoint right,
                            MCGPoint towardViewer, int32_t includesHiddenEdges, int32_t usesFacetedVisibility, MCGDrawing **out) {
    return drawingLines(shape, origin, right, towardViewer, includesHiddenEdges, usesFacetedVisibility, false, out);
}

MCGStatus mcg_exact_assembly_lines(const MCGShape *const *shapes, size_t count, MCGPoint origin,
                                   MCGPoint right, MCGPoint towardViewer, MCGDrawing **out) {
    if (const auto r = initOut(out, "A drawing output is required."); r.code != MCG_OK) { return r; }
    if (!shapes || !count || count > MCG_MAX_ASSEMBLY_BODIES) {
        return status(MCG_INVALID_INPUT, "Select a supported number of visible assembly bodies.");
    }
    return guarded([&] {
        // One HLR operation so a foreground component hides edges of every component behind it.
        TopoDS_Compound compound;
        BRep_Builder builder;
        builder.MakeCompound(compound);
        for (size_t i = 0; i < count; ++i) {
            if (!shapes[i] || shapes[i]->solid.IsNull()) {
                return status(MCG_INVALID_INPUT, "An exact assembly body is unavailable.");
            }
            builder.Add(compound, shapes[i]->solid);
        }
        MCGShape assembly;
        assembly.solid = compound;
        return drawingLines(&assembly, origin, right, towardViewer, true, false, true, out);
    });
}

MCGDrawingView mcg_drawing_view(const MCGDrawing *drawing) {
    return drawing ? MCGDrawingView{drawing->points.data(), drawing->points.size(),
                                    drawing->spans.data(), drawing->spans.size(),
                                    drawing->visibleCircularArcs.data(), drawing->visibleCircularArcs.size(),
                                    drawing->hiddenPoints.data(), drawing->hiddenPoints.size(),
                                    drawing->hiddenSpans.data(), drawing->hiddenSpans.size(),
                                    drawing->usesFacetedVisibility ? 1 : 0} : MCGDrawingView{};
}

MCGStatus mcg_prepare_assembly_drawing(const MCGShape *const *shapes, const MCGPoint *offsets, size_t count,
                                       MCGDrawingMesh **out) {
    if (const auto r = initOut(out, "A mesh output is required."); r.code != MCG_OK) { return r; }
    if (!shapes || !offsets || count == 0) { return status(MCG_INVALID_INPUT, "Visible solids are required."); }
    if (count > MCG_MAX_ASSEMBLY_BODIES) {
        const auto message = "An assembly drawing can show up to " + std::to_string(MCG_MAX_ASSEMBLY_BODIES) + " visible bodies.";
        return status(MCG_UNSUPPORTED_TOPOLOGY, message.c_str());
    }
    return guarded([&] {
        BRep_Builder builder;
        TopoDS_Compound compound;
        builder.MakeCompound(compound);
        std::vector<TopoDS_Shape> placed;
        placed.reserve(count);
        for (size_t index = 0; index < count; ++index) {
            if (!shapes[index] || shapes[index]->solid.IsNull() || !inEnvelope(offsets[index])) {
                return status(MCG_INVALID_INPUT, "An assembly drawing body or its offset is unavailable.");
            }
            placed.push_back(shapes[index]->solid.Moved(translationLocation(toVec(offsets[index]))));
            builder.Add(compound, placed.back());
        }
        Bnd_Box bounds;
        BRepBndLib::Add(compound, bounds);
        const auto diagonal = bounds.CornerMin().Distance(bounds.CornerMax());
        auto mesh = std::make_unique<MCGDrawingMesh>();
        const auto result = prepareDrawingMesh(compound, diagonal, *mesh, &placed);
        if (result.code == MCG_OK) { *out = mesh.release(); }
        return result;
    });
}

void mcg_release_drawing_mesh(MCGDrawingMesh *mesh) { delete mesh; }

MCGStatus mcg_assembly_drawing_lines(const MCGDrawingMesh *mesh, size_t count,
                                     MCGPoint origin, MCGPoint right, MCGPoint towardViewer,
                                     MCGPoint2 *visibleAnchors, MCGDrawing **out) {
    if (const auto r = initOut(out, "A drawing output is required."); r.code != MCG_OK) { return r; }
    if (!mesh || mesh->bodyCount != count || !visibleAnchors || count == 0) {
        return status(MCG_INVALID_INPUT, "Visible solids and a valid assembly drawing view are required.");
    }
    return guarded([&] {
        gp_Ax2 frame;
        if (const auto view = parseDrawingFrame(origin, right, towardViewer, 2 * kEnvelopeLimit,
                                                "Visible solids and a valid assembly drawing view are required.", frame);
            view.code != MCG_OK) { return view; }
        const auto missingAnchor = std::numeric_limits<double>::quiet_NaN();
        std::fill_n(visibleAnchors, count, MCGPoint2{missingAnchor, missingAnchor});
        return projectDrawingMesh(*mesh, frame, false, out, visibleAnchors);
    });
}

void mcg_release_drawing(MCGDrawing *drawing) { delete drawing; }

MCGStatus mcg_encode_brep(const MCGShape *shape, MCGBytes **out) {
    if (const auto r = initOut(out, "A byte output is required."); r.code != MCG_OK) { return r; }
    if (!shape) { return status(MCG_INVALID_INPUT, "A shape is required."); }
    return guarded([&] {
        std::ostringstream stream;
        BRepTools::Write(shape->solid, stream, false, false, TopTools_FormatVersion_CURRENT);
        if (!stream) { return status(MCG_FILE_ERROR, "The B-rep could not be encoded."); }
        *out = new MCGBytes{stream.str()};
        return status();
    });
}

MCGByteView mcg_byte_view(const MCGBytes *bytes) {
    return bytes ? MCGByteView{reinterpret_cast<const uint8_t *>(bytes->data.data()), bytes->data.size()}
                 : MCGByteView{};
}

void mcg_release_bytes(MCGBytes *bytes) { delete bytes; }

// Older files can wrap one solid in compounds. Keep cumulative locations and
// orientation, and require every wrapper to contain only the same body.
static TopoDS_Shape singlePayloadSolid(TopoDS_Shape shape) {
    while (!shape.IsNull() && (shape.ShapeType() == TopAbs_COMPOUND || shape.ShapeType() == TopAbs_COMPSOLID)) {
        TopoDS_Iterator members(shape);
        if (!members.More()) { return {}; }
        const auto member = members.Value();
        members.Next();
        if (members.More()) { return {}; }
        shape = member;
    }
    return !shape.IsNull() && shape.ShapeType() == TopAbs_SOLID ? shape : TopoDS_Shape{};
}

static MCGStatus decodeBRep(const uint8_t *data, size_t count, MCGShape **out, bool requiringSingleSolid) {
    if (const auto r = initOut(out); r.code != MCG_OK) { return r; }
    if (!data || count == 0 || count > 256 * 1024 * 1024) {
        return status(MCG_INVALID_INPUT, "B-rep payload must be between 1 byte and 256 MiB.");
    }
    return guarded([&] {
        MemoryStreamBuf buffer(data, count);
        std::istream stream(&buffer);
        TopoDS_Shape shape;
        BRep_Builder builder;
        BRepTools::Read(shape, stream, builder);
        if (requiringSingleSolid && !shape.IsNull()) {
            shape = singlePayloadSolid(std::move(shape));
            if (shape.IsNull()) { return status(MCG_INVALID_SHAPE, "An imported body payload must contain exactly one solid."); }
        }
        MCGShape *decoded = nullptr;
        const auto result = publish(std::move(shape), &decoded);
        if (result.code != MCG_OK) { return result; }
        std::unique_ptr<MCGShape> owned(decoded);
        tagImportedShape(*owned, data, count);
        *out = owned.release();
        return status();
    });
}

MCGStatus mcg_decode_brep(const uint8_t *data, size_t count, MCGShape **out) {
    return decodeBRep(data, count, out, false);
}

MCGStatus mcg_decode_imported_brep(const uint8_t *data, size_t count, MCGShape **out) {
    return decodeBRep(data, count, out, true);
}

namespace {
constexpr std::string_view stepBodyLabel = "MacCad-Body-";

std::string stepNameLiteral(const char *name) {
    constexpr char hex[] = "0123456789ABCDEF";
    std::string quoted = "'";
    for (const unsigned char byte : std::string_view(name)) {
        if (byte < 0x20 || byte == 0x7F) {
            quoted += "\\X\\";
            quoted += hex[byte >> 4];
            quoted += hex[byte & 15];
        } else {
            const auto character = static_cast<char>(byte);
            if (character == '\'' || character == '\\') { quoted += character; }
            quoted += character;
        }
    }
    return quoted + "'";
}

struct STEPBodyName { std::string quoted; size_t occurrence; bool written = false; };
using STEPBodyNames = std::map<std::string, STEPBodyName, std::less<>>;
using STEPProductOccurrences = std::map<int, size_t>;

class STEPVerificationProgress final : public Message_ProgressIndicator {
    using Clock = std::chrono::steady_clock;
    const Clock::time_point deadline;
    const MCGShouldCancel cancel;
    const void *const context;

    void Show(const Message_ProgressScope &, bool) override {}

public:
    STEPVerificationProgress(MCGShouldCancel cancel, const void *context, int timeoutSeconds)
        : deadline(Clock::now() + std::chrono::seconds(timeoutSeconds)), cancel(cancel), context(context) {}
    bool cancelled() const { return cancel && cancel(context); }
    bool expired() const { return Clock::now() >= deadline; }
    bool UserBreak() override { return cancelled() || expired(); }
    MCGStatus result() const {
        if (cancelled()) { return status(MCG_CANCELLED, "STEP verification was canceled."); }
        if (expired()) {
            return status(MCG_MESH_BUDGET_EXCEEDED, "STEP verification exceeded its time limit. "
                          "Select fewer bodies or simplify the part.");
        }
        return status();
    }
};

bool requiresSTEPBoundaryPrecision(const TopoDS_Shape &shape) {
    const auto bounds = boundedBox(shape);
    if (!bounds) { return false; }
    const auto innerLimit = kEnvelopeLimit - Precision::Confusion();
    return !inEnvelope(toPoint(bounds->CornerMin()), innerLimit) || !inEnvelope(toPoint(bounds->CornerMax()), innerLimit);
}

bool writeSTEPWithBodyNames(STEPCAFControl_Writer &writer, std::ostream &output, STEPBodyNames &names,
                            bool boundaryPrecision, STEPVerificationProgress *progress = nullptr,
                            STEPProductOccurrences *products = nullptr) {
    const auto model = writer.ChangeWriter().Model();
    if (!model) { return false; }
    const auto protocol = occ::down_cast<StepData_Protocol>(model->Protocol());
    if (!protocol) { return false; }
    StepData_StepWriter step(model);
    step.LabelMode() = 0; // STEP instance identifiers are the writer's entity numbers.
    if (products) {
        for (int index = 1; index <= model->NbEntities(); ++index) {
            if (progress && index % 128 == 1 && progress->UserBreak()) { return false; }
            const auto product = occ::down_cast<StepBasic_Product>(model->Value(index));
            if (!product || !product->Name()) { continue; }
            const auto key = "'" + std::string(product->Name()->ToCString()) + "'";
            if (const auto body = names.find(key); body != names.end()) {
                products->emplace(index, body->second.occurrence);
            }
        }
        if (products->size() != names.size()) { return false; }
    }
    // A legal body near the envelope can cross it when the default STEP
    // decimal format rounds its translated coordinates or rotated axes.
    // Verified exchange also needs full precision away from the envelope.
    // Default rounding can shift the trims on a curved loft (e.g. Leonardo's
    // coolant hose) enough to fail the independent volume comparison.
    if (products) {
        step.FloatWriter().SetFormat("%.16E", true);
    } else if (boundaryPrecision) { step.FloatWriter().SetFormat("%.15E", true); }
    step.SendModel(protocol);
    size_t remaining = names.size();
    const auto prefix = "'" + std::string(stepBodyLabel);
    // Keep complete string tokens intact. OCCT recognizes directives in raw
    // labels and can wrap a long label through a multibyte character or escape.
    for (int lineIndex = 1; lineIndex <= step.NbLines() && output; ++lineIndex) {
        if (progress && lineIndex % 128 == 1 && progress->UserBreak()) { return false; }
        const auto source = step.Line(lineIndex);
        std::string_view line(source->ToCString(), source->Length());
        for (size_t start; (start = line.find(prefix)) != std::string_view::npos;) {
            const auto end = line.find('\'', start + 1);
            if (end == std::string_view::npos) { return false; }
            const auto name = names.find(line.substr(start, end - start + 1));
            if (name == names.end()) { return false; }
            output << line.substr(0, start) << name->second.quoted;
            if (!name->second.written) {
                name->second.written = true;
                --remaining;
            }
            line.remove_prefix(end + 1);
        }
        output << line << '\n';
    }
    return output.good() && remaining == 0;
}

// AP242 shape aspects refer to the actual boundary edge or planar face. The
// small descriptor supplies display name, Ra and MMC role only. All limits,
// controls and datums are read from the STEP entities, never from metadata.
constexpr const char *pmiDescriptor = "MacCad.PMI/1";
constexpr XCAFDimTolObjects_GeomToleranceType pmiControls[] = {
    XCAFDimTolObjects_GeomToleranceType_Position, XCAFDimTolObjects_GeomToleranceType_Perpendicularity,
    XCAFDimTolObjects_GeomToleranceType_CircularRunout, XCAFDimTolObjects_GeomToleranceType_Parallelism
};
struct PMIReferences {
    ShapeMap edges, faces;
    explicit PMIReferences(const TopoDS_Shape &shape) {
        TopExp::MapShapes(shape, TopAbs_EDGE, edges);
        TopExp::MapShapes(shape, TopAbs_FACE, faces);
    }
    const TopoDS_Shape &at(int key) const {
        return key > 0 ? edges(key) : faces(-key);
    }
    int index(const TopoDS_Shape &shape) const {
        const bool edge = shape.ShapeType() == TopAbs_EDGE;
        const auto &map = edge ? edges : faces;
        int i = map.FindIndex(shape);
        if (!i) { // A component instance carries its own assembly location.
            for (int j = 1; j <= map.Extent(); ++j) {
                if (map(j).IsPartner(shape)) {
                    if (i) { return 0; }
                    i = j;
                }
            }
        }
        return edge ? i : -i;
    }
};

MCGStatus attachPMI(const occ::handle<TDocStd_Document> &document, const TDF_Label &product,
                    const TopoDS_Shape &shape, const MCGExportItem &item) {
    const PMIReferences refs(shape);
    const auto tool = XCAFDoc_DocumentTool::DimTolTool(document->Main());
    const auto shapes = XCAFDoc_DocumentTool::ShapeTool(document->Main());
    std::set<int> used;
    for (size_t i = 0; i < item.annotationCount; ++i) {
        const auto &a = item.annotations[i];
        if (a.rim <= 0 || a.rim > refs.edges.Extent() || !a.descriptor || a.control >= std::size(pmiControls)
            || !(a.tolerance > 0 && a.lower <= 0 && a.upper >= 0 && a.lower < a.upper)) {
            return status(MCG_INVALID_INPUT, "Review the AP242 diameter and control values.");
        }
        if (!used.insert(a.rim).second) {
            return status(MCG_INVALID_INPUT, "Use one AP242 definition per circular edge to avoid ambiguous associations.");
        }
        const auto circle = fullCircleEdge(TopoDS::Edge(refs.at(a.rim)), Precision::PConfusion(), true);
        if (!circle || !(std::abs(2 * circle->Radius() - a.diameter) <= 1e-7)) {
            return status(MCG_INVALID_INPUT, "The AP242 target no longer matches its diameter.");
        }
        const auto target = shapes->AddSubShape(product, refs.at(a.rim));
        if (target.IsNull()) { return status(MCG_INVALID_INPUT, "The AP242 target is missing."); }
        const auto dl = tool->AddDimension();
        occ::handle<XCAFDimTolObjects_DimensionObject> d = new XCAFDimTolObjects_DimensionObject;
        d->SetType(XCAFDimTolObjects_DimensionType_Size_Diameter);
        d->SetValue(a.diameter);
        // OCCT stores the magnitude of a negative lower deviation.
        d->SetLowerTolValue(-a.lower);
        d->SetUpperTolValue(a.upper);
        d->AddDescription(new TCollection_HAsciiString(a.descriptor), new TCollection_HAsciiString(pmiDescriptor));
        XCAFDoc_Dimension::Set(dl)->SetObject(d);
        tool->SetDimension(target, dl);
        const auto gl = tool->AddGeomTolerance();
        occ::handle<XCAFDimTolObjects_GeomToleranceObject> g = new XCAFDimTolObjects_GeomToleranceObject;
        g->SetType(pmiControls[a.control]);
        g->SetValue(a.tolerance);
        if (a.control < 2) { g->SetTypeOfValue(XCAFDimTolObjects_GeomToleranceTypeValue_Diameter); }
        if (a.mmc) { g->SetMaterialRequirementModifier(XCAFDimTolObjects_GeomToleranceMatReqModif_M); }
        XCAFDoc_GeomTolerance::Set(gl)->SetObject(g);
        tool->SetGeomTolerance(target, gl);
        for (int j = 0; j < 3; ++j) {
            const int key = a.datums[j];
            if (!key) { continue; }
            if (key < -refs.faces.Extent() || key > refs.edges.Extent()) {
                return status(MCG_INVALID_INPUT, "The AP242 datum is missing.");
            }
            const auto face = shapes->AddSubShape(product, refs.at(key));
            if (face.IsNull()) { return status(MCG_INVALID_INPUT, "The AP242 datum is unavailable."); }
            const auto label = tool->AddDatum();
            occ::handle<XCAFDimTolObjects_DatumObject> datum = new XCAFDimTolObjects_DatumObject;
            datum->SetName(new TCollection_HAsciiString(std::string(1, 'A' + j).c_str()));
            datum->SetPosition(j + 1);
            XCAFDoc_Datum::Set(label)->SetObject(datum);
            NCollection_Sequence<TDF_Label> sequence;
            sequence.Append(face);
            tool->SetDatum(sequence, label);
            tool->SetDatumToGeomTol(label, gl);
        }
    }
    return status();
}

struct ReadPMI {
    TopoDS_Shape rim, datums[3];
    std::string descriptor;
    MCGSTEPAnnotation data{};
};
TopoDS_Shape pmiShape(const TDF_Label &label) {
    NCollection_Sequence<TDF_Label> first, second;
    XCAFDoc_DimTolTool::GetRefShapeLabel(label, first, second);
    if (first.Length() != 1 || second.Length()) { return {}; }
    return XCAFDoc_ShapeTool::GetShape(first.First());
}

bool readPMI(const occ::handle<TDocStd_Document> &document, std::vector<ReadPMI> &out) {
    const auto tool = XCAFDoc_DocumentTool::DimTolTool(document->Main());
    NCollection_Sequence<TDF_Label> dimensions, controls;
    tool->GetDimensionLabels(dimensions);
    tool->GetGeomToleranceLabels(controls);
    if (dimensions.IsEmpty() || dimensions.Length() > 4096 || controls.Length() > 4096) { return dimensions.IsEmpty(); }
    for (const auto &label : dimensions) {
        const auto d = XCAFDoc_Dimension::Set(label)->GetObject();
        if (!d) { continue; }
        for (int i = 0; i < d->NbDescriptions(); ++i) {
            auto name = d->GetDescriptionName(i);
            if (!name || std::string_view(name->ToCString()) != pmiDescriptor) { continue; }
            if (!d->GetDescription(i) || d->GetDescription(i)->Length() > 1024 || out.size() >= 256
                || d->GetType() != XCAFDimTolObjects_DimensionType_Size_Diameter || !d->IsDimWithPlusMinusTolerance()) { return false; }
            ReadPMI result;
            result.rim = pmiShape(label);
            if (result.rim.IsNull() || result.rim.ShapeType() != TopAbs_EDGE) { return false; }
            result.descriptor = d->GetDescription(i)->ToCString();
            auto &a = result.data;
            a.diameter = d->GetValue();
            a.lower = -d->GetLowerTolValue();
            a.upper = d->GetUpperTolValue();
            const auto circle = fullCircleEdge(TopoDS::Edge(result.rim), Precision::PConfusion(), true);
            if (!circle || !(std::abs(2 * circle->Radius() - a.diameter) <= 1e-7)) { return false; }
            TDF_Label match;
            for (const auto &candidate : controls) {
                if (result.rim.IsSame(pmiShape(candidate))) {
                    if (!match.IsNull()) { return false; }
                    match = candidate;
                }
            }
            if (match.IsNull()) { return false; }
            const auto g = XCAFDoc_GeomTolerance::Set(match)->GetObject();
            if (!g) { return false; }
            const auto type = std::find(std::begin(pmiControls), std::end(pmiControls), g->GetType());
            if (type == std::end(pmiControls)) { return false; }
            a.control = static_cast<unsigned>(type - std::begin(pmiControls));
            a.tolerance = g->GetValue();
            a.mmc = g->GetMaterialRequirementModifier() == XCAFDimTolObjects_GeomToleranceMatReqModif_M;
            if ((!a.mmc && g->GetMaterialRequirementModifier() != XCAFDimTolObjects_GeomToleranceMatReqModif_None)
                || g->GetTypeOfValue() != (a.control < 2 ? XCAFDimTolObjects_GeomToleranceTypeValue_Diameter
                                                        : XCAFDimTolObjects_GeomToleranceTypeValue_None)) { return false; }
            NCollection_Sequence<TDF_Label> datums;
            XCAFDoc_DimTolTool::GetDatumOfTolerLabels(match, datums);
            if (datums.Length() && datums.Length() != 3) { return false; }
            for (const auto &ref : datums) {
                const auto datum = XCAFDoc_Datum::Set(ref)->GetObject();
                if (!datum || !datum->GetName()) { return false; }
                const int j = datum->GetPosition() - 1;
                if (j < 0 || j > 2 || !result.datums[j].IsNull() || datum->GetName()->Length() != 1
                    || datum->GetName()->ToCString()[0] != 'A' + j) { return false; }
                result.datums[j] = pmiShape(ref);
                if (result.datums[j].IsNull()) { return false; }
            }
            out.push_back(std::move(result));
        }
    }
    return true;
}

bool samePMIReference(const TopoDS_Shape &a, const TopoDS_Shape &b) {
    if (a.ShapeType() != b.ShapeType()) { return false; }
    if (a.ShapeType() == TopAbs_EDGE) {
        const auto x = fullCircleEdge(TopoDS::Edge(a), Precision::PConfusion(), true);
        const auto y = fullCircleEdge(TopoDS::Edge(b), Precision::PConfusion(), true);
        return x && y && x->Location().Distance(y->Location()) < 1e-7 && std::abs(x->Radius() - y->Radius()) < 1e-7
            && x->Axis().Direction().IsParallel(y->Axis().Direction(), 1e-7);
    }
    const BRepAdaptor_Surface x(TopoDS::Face(a)), y(TopoDS::Face(b));
    if (x.GetType() != GeomAbs_Plane || y.GetType() != GeomAbs_Plane
        || !x.Plane().Axis().Direction().IsParallel(y.Plane().Axis().Direction(), 1e-7)) { return false; }
    GProp_GProps u, v;
    BRepGProp::SurfaceProperties(a, u);
    BRepGProp::SurfaceProperties(b, v);
    return u.CentreOfMass().Distance(v.CentreOfMass()) < 1e-6 && std::abs(u.Mass() - v.Mass()) < 1e-6 * u.Mass();
}

bool provePMI(const MCGExportItem &item, const TopoDS_Shape &shape, const std::vector<ReadPMI> &annotations) {
    const PMIReferences source(item.shape->solid), restored(shape);
    for (size_t i = 0; i < item.annotationCount; ++i) {
        const auto &a = item.annotations[i];
        const auto found = std::find_if(annotations.begin(), annotations.end(), [&](const auto &record) {
            return record.descriptor == a.descriptor && restored.index(record.rim);
        });
        if (found == annotations.end() || !samePMIReference(source.at(a.rim), found->rim)) { return false; }
        const auto &b = found->data;
        if (!(a.control == b.control && a.mmc == b.mmc && std::abs(a.diameter - b.diameter) < 1e-8
              && std::abs(a.lower - b.lower) < 1e-9 && std::abs(a.upper - b.upper) < 1e-9
              && std::abs(a.tolerance - b.tolerance) < 1e-9)) { return false; }
        for (int j = 0; j < 3; ++j) {
            if ((a.datums[j] == 0) != found->datums[j].IsNull()) { return false; }
            if (a.datums[j] && (!restored.index(found->datums[j])
                || !samePMIReference(source.at(a.datums[j]), found->datums[j]))) { return false; }
        }
    }
    return true;
}

MCGStatus transferSTEPBodies(const MCGExportItem *items, size_t count, STEPCAFControl_Writer &writer,
                            STEPBodyNames &names, bool &boundaryPrecision, STEPVerificationProgress *progress = nullptr) {
    const auto document = exchangeDocument();
    const auto tool = XCAFDoc_DocumentTool::ShapeTool(document->Main());
    const auto colors = XCAFDoc_DocumentTool::ColorTool(document->Main());
    ShapeMap exportedShapes;
    struct Branch { TDF_Label label, parent; std::string name; };
    std::map<size_t, Branch> branches;
    // Solids already use assembled coordinates. Use identity occurrences and
    // label both product and occurrence so readers can surface either name.
    auto attach = [&](const TDF_Label &label, const TDF_Label &parent, const char *name, size_t key) {
        const auto placeholder = std::string(stepBodyLabel) + std::to_string(key + 1);
        names.emplace("'" + placeholder + "'", STEPBodyName{stepNameLiteral(name), key});
        TCollection_ExtendedString text(placeholder.c_str());
        TDataStd_Name::Set(label, text);
        if (!parent.IsNull()) {
            const auto occurrence = tool->AddComponent(parent, label, TopLoc_Location());
            if (occurrence.IsNull()) { return false; }
            TDataStd_Name::Set(occurrence, text);
        }
        return true;
    };
    for (size_t index = 0; index < count; ++index) {
        if (progress && progress->UserBreak()) { return progress->result(); }
        const auto &item = items[index];
        if (!item.shape || !item.name) { return status(MCG_INVALID_INPUT, "An export body is missing."); }
        auto shape = item.shape->solid;
        if (item.groupCount) {
            // XDE uses a component's placement in preference to the root
            // location of its definition. Bake that location once, keeping
            // grouped occurrences independent even for repeated components.
            shape = singlePayloadSolid(shape);
            if (shape.IsNull()) { return status(MCG_INVALID_INPUT,"A STEP component must be a single solid."); }
            if (!shape.Location().IsIdentity()) {
                const auto world = shape.Location().Transformation();
                shape = BRepBuilderAPI_Transform(shape.Located(TopLoc_Location()),world,true,false).Shape();
            }
        }
        boundaryPrecision = boundaryPrecision || requiresSTEPBoundaryPrecision(shape);
        if (exportedShapes.Contains(shape)) {
            // XDE collapses equal shape keys into one product. Keep each
            // selected body distinct with its own topology for export.
            shape = BRepBuilderAPI_Copy(shape, false, false).Shape();
            if (shape.IsNull()) { return status(MCG_FILE_ERROR, "A coincident body could not be prepared for STEP export."); }
        }
        exportedShapes.Add(shape);
        const auto label = tool->NewShape();
        tool->SetShape(label, shape);
        if (item.annotationCount) {
            if (!item.annotations || item.annotationCount > 256) { return status(MCG_INVALID_INPUT, "Invalid PMI count."); }
            writer.SetDimTolMode(true);
            if (const auto check = attachPMI(document, label, shape, item); check.code != MCG_OK) { return check; }
        }
        if (item.groupCount > 64 || (item.groupCount && !item.groups)) {
            return status(MCG_INVALID_INPUT, "Invalid STEP assembly path.");
        }
        TDF_Label parent;
        for (size_t n = 0; n < item.groupCount; ++n) {
            const auto &g = item.groups[n];
            if (!g.name || !*g.name || g.number >= 64 * count) { return status(MCG_INVALID_INPUT, "Invalid STEP branch."); }
            const auto known = branches.find(g.number);
            if (known == branches.end()) {
                const auto group = tool->NewShape();
                if (!attach(group, parent, g.name, count + g.number)) { return status(MCG_FILE_ERROR, "Could not add a STEP branch."); }
                branches.emplace(g.number, Branch{group, parent, g.name});
                parent = group;
            } else {
                if (known->second.name != g.name || known->second.parent != parent) {
                    return status(MCG_INVALID_INPUT, "A STEP branch has conflicting names or parents.");
                }
                parent = known->second.label;
            }
        }
        if (!attach(label, parent, item.name, index)) { return status(MCG_FILE_ERROR, "Could not add a STEP body occurrence."); }
        if (item.hasColor) {
            colors->SetColor(label, Quantity_ColorRGBA(static_cast<float>(item.r), static_cast<float>(item.g),
                                                      static_cast<float>(item.b), static_cast<float>(item.a)),
                             XCAFDoc_ColorSurf);
        }
    }
    if (!branches.empty()) { tool->UpdateAssemblies(); }
    XCAFDoc_DocumentTool::SetLengthUnit(document, 0.001);
    DESTEP_Parameters parameters;
    parameters.WriteSchema = DESTEP_Parameters::WriteMode_StepSchema_AP242DIS;
    const auto range = progress ? progress->Start() : Message_ProgressRange();
    const bool transferred = writer.Transfer(document, parameters, STEPControl_AsIs, nullptr, range);
    if (progress && progress->UserBreak()) { return progress->result(); }
    return transferred ? status() : status(MCG_FILE_ERROR, "OCCT could not transfer the solids to STEP.");
}

MCGStatus readSTEPSource(const uint8_t *data, size_t count, STEPCAFControl_Reader &reader) {
    if (!data || !count || count > 250 * 1024 * 1024) {
        return status(MCG_INVALID_INPUT, "STEP input must be between 1 byte and 250 MiB.");
    }
    MemoryStreamBuf buffer(data, count);
    std::istream stream(&buffer);
    return reader.ReadStream("input.step", stream) == IFSelect_RetDone
        ? status() : status(MCG_FILE_ERROR, "OCCT could not read the STEP file.");
}
}

MCGStatus mcg_write_step(const MCGShape *shape, const char *path) {
    const MCGExportItem item{shape, "MacCad solid", 0, 0, 0, 1, 0, nullptr, 0};
    return mcg_export_step(&item, 1, path);
}

MCGStatus mcg_export_step(const MCGExportItem *items, size_t count, const char *path) {
    if (!items || !count || !path || !*path) { return status(MCG_INVALID_INPUT, "Select at least one solid and a STEP path."); }
    return guarded([&] {
        STEPBodyNames names;
        bool boundaryPrecision = false;
        STEPCAFControl_Writer writer;
        if (const auto check = transferSTEPBodies(items, count, writer, names, boundaryPrecision); check.code != MCG_OK) {
            return check;
        }
        std::ofstream output(path, std::ios::binary);
        if (!output || !writeSTEPWithBodyNames(writer, output, names, boundaryPrecision)) {
            return status(MCG_FILE_ERROR, "OCCT could not write the STEP file.");
        }
        output.close();
        return output ? status() : status(MCG_FILE_ERROR, "The STEP file could not be closed.");
    });
}

MCGStatus mcg_read_step(const uint8_t *data, size_t count, MCGShape **out) {
    if (const auto r = initOut(out); r.code != MCG_OK) { return r; }
    return guarded([&] {
        STEPCAFControl_Reader reader;
        if (const auto check = readSTEPSource(data, count, reader); check.code != MCG_OK) { return check; }
        // This first exchange path opens one self-contained document.
        STEPConstruct_ExternRefs references(reader.Reader().WS());
        references.LoadExternRefs();
        if (references.NbExternRefs() != 0) { return status(MCG_FILE_ERROR, "This build requires a self-contained STEP file."); }
        const auto document = exchangeDocument(true);
        if (!reader.Transfer(document)) { return status(MCG_FILE_ERROR, "OCCT could not transfer the STEP geometry."); }
        NCollection_Sequence<TDF_Label> roots;
        XCAFDoc_DocumentTool::ShapeTool(document->Main())->GetFreeShapes(roots);
        if (roots.Length() == 1) { return publish(XCAFDoc_ShapeTool::GetShape(roots.Value(1)), out); }
        TopoDS_Compound combined;
        BRep_Builder builder;
        builder.MakeCompound(combined);
        for (int index = 1; index <= roots.Length(); ++index) {
            if (auto shape = XCAFDoc_ShapeTool::GetShape(roots.Value(index)); !shape.IsNull()) { builder.Add(combined, shape); }
        }
        return publish(std::move(combined), out);
    });
}

namespace {
constexpr int maximumSTEPAssemblyDepth = 64;
constexpr size_t maximumSTEPItems = 10000;

void checkImportLimits(int depth, size_t total = 0, size_t adding = 0) {
    if (depth > maximumSTEPAssemblyDepth || total > maximumSTEPItems || adding > maximumSTEPItems - total) {
        throw std::runtime_error("The STEP assembly exceeds the supported import limits.");
    }
}

std::string labelEntry(const TDF_Label &label) {
    TCollection_AsciiString entry;
    TDF_Tool::Entry(label, entry);
    return entry.ToCString();
}

std::string utf8Name(const TCollection_ExtendedString &name) {
    std::string result(name.LengthOfCString() + 1, '\0');
    char *buffer = result.data();
    result.resize(name.ToUTF8CString(buffer));
    return result;
}

std::string sourceName(const occ::handle<TCollection_HAsciiString> &source,
                       const occ::handle<StepData_StepModel> &model) {
    if (!source || source->UsefullLength() == 0) { return {}; }
    return utf8Name(TCollection_ExtendedString(source->String(), model->SourceCodePage() != Resource_FormatType_NoConversion));
}

std::string labelName(const TDF_Label &label) {
    occ::handle<TDataStd_Name> attribute;
    return label.FindAttribute(TDataStd_Name::GetID(), attribute) ? utf8Name(attribute->Get()) : std::string{};
}

bool transferSTEPWithSourceNames(STEPCAFControl_Reader &reader, const occ::handle<TDocStd_Document> &document,
                                 const Message_ProgressRange &progress = {}) {
    // The STEP reader fills product and occurrence names. Suppress the fallback
    // labels XDE generates before that happens, so source names need no filtering.
    struct ScopedAutoNaming {
        const bool previous = XCAFDoc_ShapeTool::AutoNaming();
        ScopedAutoNaming() { XCAFDoc_ShapeTool::SetAutoNaming(false); }
        ~ScopedAutoNaming() { XCAFDoc_ShapeTool::SetAutoNaming(previous); }
    } autoNaming;
    return reader.Transfer(document, progress);
}

using Color = std::optional<Quantity_ColorRGBA>;
Color labelColor(const occ::handle<XCAFDoc_ColorTool> &tool, const TDF_Label &label) {
    Quantity_ColorRGBA color;
    for (const auto kind : {XCAFDoc_ColorSurf, XCAFDoc_ColorGen}) {
        if (tool->GetColor(label, kind, color)) { return color; }
    }
    return std::nullopt;
}

Color occurrenceStyle(const occ::handle<XCAFDoc_ColorTool> &colors, const TDF_Label &instance,
                      const NCollection_Sequence<TDF_Label> &occurrences) {
    // A shape and pose can identify several siblings. Use the actual usage
    // labels and prefer a style specific to a longer occurrence path.
    auto color = labelColor(colors, instance);
    if (occurrences.Length() < 2) { return color; }
    NCollection_Sequence<TDF_Label> usage;
    usage.Append(occurrences.Last());
    for (int index = occurrences.Length() - 1; index > 0; --index) {
        usage.Prepend(occurrences.Value(index));
        occ::handle<XCAFDoc_GraphNode> style;
        if (XCAFDoc_ShapeTool::FindSHUO(usage, style)) {
            if (const auto specified = labelColor(colors, style->Label())) { color = specified; }
        }
    }
    return color;
}

std::optional<bool> prepareSTEPStyles(const occ::handle<StepData_StepModel> &model) {
    if (!model) { return false; }
    bool hasStyles = false;
    for (int index = 1; index <= model->NbEntities(); ++index) {
        const auto entity = model->Value(index);
        if (const auto style = occ::down_cast<StepVisual_StyledItem>(entity);
            style && occ::down_cast<StepShape_Face>(style->ItemAP242().Value())) {
            // This importer preserves uniform body colors. XDE may promote a
            // contextual face style to the whole occurrence during transfer.
            style->SetStyles({});
        }
        auto usage = occ::down_cast<StepRepr_SpecifiedHigherUsageOccurrence>(entity);
        if (!usage) { continue; }
        hasStyles = true;
        // OCCT reads higher usages recursively. Bound the chain before transfer
        // with the same depth limit as the assembly it describes.
        for (int depth = 0; usage; ++depth) {
            if (depth >= maximumSTEPAssemblyDepth) { return std::nullopt; }
            usage = occ::down_cast<StepRepr_SpecifiedHigherUsageOccurrence>(usage->UpperUsage());
        }
    }
    return hasStyles;
}

using LengthUnit = MCGImport::LengthUnit;
using ShapeUnits = NCollection_DataMap<TopoDS_Shape, std::optional<LengthUnit>, TopTools_ShapeMapHasher>;

struct UnresolvedSTEPUnit : std::runtime_error { using std::runtime_error::runtime_error; };

std::optional<LengthUnit> supportedLengthUnit(const occ::handle<StepBasic_NamedUnit> &unit) {
    if (const auto si = occ::down_cast<StepBasic_SiUnitAndLengthUnit>(unit)) {
        if (si->Name() != StepBasic_sunMetre) { return std::nullopt; }
        if (!si->HasPrefix()) { return LengthUnit{"m", 1000}; }
        static constexpr struct { StepBasic_SiPrefix prefix; const char *symbol; double mm; } kSi[] = {
            {StepBasic_spExa, "Em", 1e21}, {StepBasic_spPeta, "Pm", 1e18}, {StepBasic_spTera, "Tm", 1e15},
            {StepBasic_spGiga, "Gm", 1e12}, {StepBasic_spMega, "Mm", 1e9}, {StepBasic_spKilo, "km", 1e6},
            {StepBasic_spHecto, "hm", 1e5}, {StepBasic_spDeca, "dam", 1e4}, {StepBasic_spDeci, "dm", 100},
            {StepBasic_spCenti, "cm", 10}, {StepBasic_spMilli, "mm", 1}, {StepBasic_spMicro, "µm", 0.001},
            {StepBasic_spNano, "nm", 1e-6}, {StepBasic_spPico, "pm", 1e-9}, {StepBasic_spFemto, "fm", 1e-12},
            {StepBasic_spAtto, "am", 1e-15},
        };
        const auto prefix = si->Prefix();
        for (const auto &r : kSi) { if (r.prefix == prefix) { return LengthUnit{r.symbol, r.mm}; } }
        return std::nullopt;
    }
    const auto conversion = occ::down_cast<StepBasic_ConversionBasedUnitAndLengthUnit>(unit);
    if (!conversion || !conversion->Name() || !conversion->ConversionFactor()) { return std::nullopt; }
    auto name = std::string(conversion->Name()->ToCString());
    std::transform(name.begin(), name.end(), name.begin(), [](unsigned char c) { return std::tolower(c); });
    static constexpr struct { std::string_view token; bool prefix; const char *symbol; double mm; } kConv[] = {
        {"in", false, "in", 25.4}, {"inch", false, "in", 25.4}, {"inches", false, "in", 25.4},
        {"ft", false, "ft", 304.8}, {"foot", false, "ft", 304.8}, {"feet", false, "ft", 304.8},
        {"yd", false, "yd", 914.4}, {"yard", false, "yd", 914.4}, {"yards", false, "yd", 914.4},
        {"mil", false, "mil", 0.0254}, {"mils", false, "mil", 0.0254}, {"thou", false, "mil", 0.0254},
        {"centimet", true, "cm", 10}, {"micromet", true, "µm", 0.001},
        {"metre", false, "m", 1000}, {"meter", false, "m", 1000}, {"mm", false, "mm", 1}, {"millimet", true, "mm", 1},
    };
    for (const auto &r : kConv) {
        if (r.prefix ? (name.rfind(r.token, 0) == 0) : (name == r.token)) { return LengthUnit{r.symbol, r.mm}; }
    }
    return std::nullopt;
}

using ContextUnitCache = NCollection_DataMap<occ::handle<StepRepr_RepresentationContext>, std::optional<LengthUnit>>;

std::optional<LengthUnit> contextLengthUnit(const occ::handle<StepRepr_RepresentationContext> &context) {
    auto units = occ::down_cast<StepRepr_GlobalUnitAssignedContext>(context);
    if (const auto geometric = occ::down_cast<StepGeom_GeometricRepresentationContextAndGlobalUnitAssignedContext>(context)) {
        units = geometric->GlobalUnitAssignedContext();
    } else if (const auto withUncertainty = occ::down_cast<StepGeom_GeomRepContextAndGlobUnitAssCtxAndGlobUncertaintyAssCtx>(context)) {
        units = withUncertainty->GlobalUnitAssignedContext();
    }
    if (!units || !units->Units()) { return std::nullopt; }
    std::optional<LengthUnit> result;
    for (int index = 1; index <= units->NbUnits(); ++index) {
        const auto unit = units->UnitsValue(index);
        if (!unit || (!unit->IsKind(STANDARD_TYPE(StepBasic_SiUnitAndLengthUnit)) &&
                      !unit->IsKind(STANDARD_TYPE(StepBasic_ConversionBasedUnitAndLengthUnit)))) { continue; }
        const auto normalized = supportedLengthUnit(unit);
        if (!normalized || (result && result->name != normalized->name)) { return std::nullopt; }
        STEPConstruct_UnitContext calculator;
        // A standard unit name must agree with the conversion OCCT actually uses.
        if (calculator.ComputeFactors(unit) != 0 || !calculator.LengthDone() ||
            !std::isfinite(calculator.LengthFactor()) ||
            std::abs(calculator.LengthFactor() - normalized->millimeters) > normalized->millimeters * 1e-9) {
            return std::nullopt;
        }
        result = normalized;
    }
    return result;
}

std::optional<LengthUnit> cachedContextLengthUnit(const occ::handle<StepRepr_RepresentationContext> &context,
                                                  ContextUnitCache &cache) {
    if (!context) { return std::nullopt; }
    if (const auto *cached = cache.Seek(context)) { return *cached; }
    const auto resolved = contextLengthUnit(context);
    cache.Bind(context, resolved);
    return resolved;
}

struct STEPSourceData {
    ShapeUnits solidUnits, definitionUnits;
    NCollection_Map<TDF_Label> unresolvedPlacements;
    NCollection_DataMap<TDF_Label, std::string> mappedNames;
    NCollection_DataMap<TDF_Label, std::vector<std::string>> missingSolids;
};
struct STEPExternalFile { occ::handle<StepBasic_ProductDefinition> product; std::string name; bool reported = false; };
struct UntransferredComponent { std::string issue; std::optional<size_t> externalFile; };
using UntransferredOccurrences = NCollection_DataMap<TDF_Label, std::vector<UntransferredComponent>>;

void recordSourceUnit(ShapeUnits &map, const TopoDS_Shape &shape, const std::optional<LengthUnit> &unit) {
    const auto unplaced = shape.Located(TopLoc_Location());
    if (auto previous = map.ChangeSeek(unplaced)) {
        if (!unit || (*previous && (*previous)->name != unit->name)) { previous->reset(); }
    } else {
        map.Bind(unplaced, unit);
    }
}

TopoDS_Shape transferredShape(const occ::handle<Transfer_TransientProcess> &process,
                              const occ::handle<Standard_Transient> &entity) {
    if (!process || !entity) { return {}; }
    const int index = process->MapIndex(entity);
    return index > 0 ? TransferBRep::ShapeResult(process->MapItem(index)) : TopoDS_Shape();
}

bool placementNeedsLength(const occ::handle<StepGeom_CartesianPoint> &origin) {
    if (!origin) { return false; }
    for (int coordinate = 1; coordinate <= origin->NbCoordinates(); ++coordinate) {
        if (origin->CoordinatesValue(coordinate) != 0) { return true; }
    }
    return false;
}

bool hasUnresolvedPlacementUnit(const StepShape_ContextDependentShapeRepresentation &placement,
                                ContextUnitCache &unitCache) {
    const auto relationship = occ::down_cast<StepRepr_RepresentationRelationshipWithTransformation>(
        placement.RepresentationRelation());
    if (!relationship || !relationship->Rep1() || !relationship->Rep2()) { return false; }
    const auto transformation = relationship->TransformationOperator();
    const auto missingUnit = [&](const occ::handle<StepRepr_Representation> &representation,
                                 const occ::handle<StepGeom_CartesianPoint> &origin) {
        return placementNeedsLength(origin) && !cachedContextLengthUnit(representation->ContextOfItems(), unitCache);
    };
    if (const auto cartesian = occ::down_cast<StepGeom_CartesianTransformationOperator3d>(transformation.Value())) {
        return missingUnit(relationship->Rep2(), cartesian->LocalOrigin());
    }
    const auto frame = transformation.ItemDefinedTransformation();
    if (!frame) { return false; }
    auto first = occ::down_cast<StepGeom_Axis2Placement3d>(frame->TransformItem1());
    auto second = occ::down_cast<StepGeom_Axis2Placement3d>(frame->TransformItem2());
    if (!first || !second) { return false; }
    const auto contains = [](const occ::handle<StepRepr_Representation> &representation,
                             const occ::handle<StepGeom_Axis2Placement3d> &axis) {
        for (int index = 1; index <= representation->NbItems(); ++index) {
            if (representation->ItemsValue(index) == axis) { return true; }
        }
        return false;
    };
    // Mirror OCCT's correction when the two frames clearly belong to the
    // opposite representations. Otherwise each consumes its own context.
    const auto source = relationship->Rep1(), target = relationship->Rep2();
    if ((!contains(source, first) || !contains(target, second)) && contains(source, second) && contains(target, first)) {
        std::swap(first, second);
    }
    return missingUnit(source, first->Location()) || missingUnit(target, second->Location());
}

STEPSourceData readSTEPSourceData(const STEPCAFControl_Reader &reader,
                                  const occ::handle<XCAFDoc_ShapeTool> &shapes) {
    STEPSourceData result;
    const auto model = reader.Reader().StepModel();
    const auto session = reader.Reader().WS();
    const auto process = session->TransferReader()->TransientProcess();
    if (!model || !process) { return result; }
    const auto &labels = reader.GetShapeLabelMap();
    const STEPConstruct_Tool tool(session);
    ContextUnitCache unitCache;
    NCollection_DataMap<TDF_Label, NCollection_Map<occ::handle<StepShape_SolidModel>>> seenMissingSolids;
    size_t omittedSolidCount = 0;
    for (int index = 1; index <= model->NbEntities(); ++index) {
        const auto entity = model->Value(index);
        if (const auto placement = occ::down_cast<StepShape_ContextDependentShapeRepresentation>(entity)) {
            if (const auto association = placement->RepresentedProductRelation()) {
                const auto usage = occ::down_cast<StepRepr_NextAssemblyUsageOccurrence>(
                    association->Definition().ProductDefinitionRelationship());
                if (usage && hasUnresolvedPlacementUnit(*placement, unitCache)) {
                    const auto label = STEPCAFControl_Reader::FindInstance(usage, shapes, tool, labels);
                    if (!label.IsNull()) { result.unresolvedPlacements.Add(label); }
                }
            }
        }
        if (const auto mapped = occ::down_cast<StepRepr_MappedItem>(entity)) {
            if (const auto shape = transferredShape(process, mapped); !shape.IsNull()) {
                // XDE leaves geometric mapping labels unnamed. Keep the location
                // in the lookup so differently placed uses of one shape stay distinct.
                if (const auto label = labels.Seek(shape)) {
                    const auto name = sourceName(mapped->Name(), model);
                    if (auto previous = result.mappedNames.ChangeSeek(*label)) {
                        if (*previous != name) { previous->clear(); }
                    } else { result.mappedNames.Bind(*label, name); }
                }
            }
        }
        const auto representation = occ::down_cast<StepShape_ShapeRepresentation>(entity);
        if (!representation) { continue; }
        const auto unit = cachedContextLengthUnit(representation->ContextOfItems(), unitCache);
        const auto shapeOfDefinition = transferredShape(process, representation);
        const auto definition = shapeOfDefinition.IsNull() ? nullptr : labels.Seek(shapeOfDefinition.Located(TopLoc_Location()));
        const bool isPart = definition && !XCAFDoc_ShapeTool::IsAssembly(*definition);
        for (int item = 1; item <= representation->NbItems(); ++item) {
            const auto solid = occ::down_cast<StepShape_SolidModel>(representation->ItemsValue(item));
            if (!solid) { continue; }
            const auto shape = transferredShape(process, solid);
            if (!shape.IsNull()) {
                if (shape.ShapeType() == TopAbs_SOLID) { recordSourceUnit(result.solidUnits, shape, unit); }
            } else if (isPart && upsertMap(seenMissingSolids, *definition).Add(solid)) {
                // OCCT can omit a failed solid from an otherwise transferred part representation.
                checkImportLimits(0, omittedSolidCount++, 1);
                auto name = sourceName(solid->Name(), model);
                if (name.empty()) { name = "STEP solid #" + std::to_string(model->IdentLabel(solid)); }
                upsertMap(result.missingSolids, *definition).push_back(std::move(name));
            }
        }
        if (isPart) { recordSourceUnit(result.definitionUnits, shapeOfDefinition, unit); }
    }
    return result;
}

struct STEPSolidColors {
    const occ::handle<XCAFDoc_ColorTool> &tool;
    const TDF_Label &definition;
    TopLoc_Location toDefinition;
    Color occurrence;
    Color fallback;

    Color forSolid(const TopoDS_Shape &solid) const {
        if (occurrence) { return occurrence; }
        // Only consult styles attached to the whole solid. A face's style cannot
        // determine a uniform body color.
        TDF_Label label;
        if (tool->ShapeTool()->FindSubShape(definition, solid.Moved(toDefinition), label)) {
            if (const auto color = labelColor(tool, label)) { return color; }
        }
        return fallback;
    }
};

struct STEPAssemblyColors { Color occurrence, definition; };
struct STEPPlacement { TopLoc_Location location; std::optional<std::string> unresolvedUnit; };

void skipSTEPItem(MCGImport &result, const std::string &name, const char *reason) {
    const auto label = name.empty() ? "STEP item " + std::to_string(result.items.size() + result.skipped.size() + 1) : name;
    result.skipped.push_back(label + " (" + reason + ")");
}

void collectSolids(const TopoDS_Shape &shape, const std::string &name, const std::string &partKey,
                   const std::string &path, const STEPSolidColors &colors, const ShapeUnits &solidUnits,
                   const std::optional<LengthUnit> *definitionUnit, const std::optional<std::string> &placement,
                   size_t &slot, MCGImport &result, int depth) {
    checkImportLimits(depth, result.items.size() + result.skipped.size(), 1);
    if (shape.IsNull()) {
        skipSTEPItem(result, name, "missing geometry");
    } else if (shape.ShapeType() == TopAbs_SOLID) {
        const size_t current = slot++;
        MCGProperties measured{};
        try {
            auto evaluated = shape;
            const auto &transform = shape.Location().Transformation();
            // STEP mapped items can carry a scale in the location. Bake it into
            // the B-rep so exact bounds and subsequent modeling use the same size.
            if (transform.IsNegative() || std::abs(transform.ScaleFactor() - 1.0) > TopLoc_Location::ScalePrec()) {
                evaluated = BRepBuilderAPI_Transform(shape.Located(TopLoc_Location()), transform).Shape();
            }
            if (properties(evaluated, measured).code == MCG_OK) {
                if (placement) {
                    throw UnresolvedSTEPUnit("Could not resolve the STEP source length unit for assembly placement" +
                                             (placement->empty() ? "." : " " + *placement + "."));
                }
                // Prefer the representation of the solid itself over its enclosing product definition.
                const auto source = solidUnits.Seek(shape.Located(TopLoc_Location()));
                const auto unit = source ? source : definitionUnit;
                if (!unit || !*unit) {
                    throw UnresolvedSTEPUnit("Could not resolve the STEP source length unit for " +
                                             (name.empty() ? "an imported solid." : name + "."));
                }
                auto imported = std::make_unique<MCGShape>(MCGShape{evaluated});
                imported->remember(measured);
                result.items.push_back({std::move(imported), name, partKey, path,
                                        colors.forSolid(shape), current, **unit});
                return;
            }
        } catch (const Standard_Failure &) {
            // A single invalid component should not prevent a partial import.
        }
        skipSTEPItem(result, name, "invalid solid");
    } else if (shape.ShapeType() == TopAbs_COMPOUND || shape.ShapeType() == TopAbs_COMPSOLID) {
        TopoDS_Iterator child(shape);
        if (!child.More()) { skipSTEPItem(result, name, "empty shape"); }
        for (; child.More(); child.Next()) {
            collectSolids(child.Value(), name, partKey, path, colors, solidUnits, definitionUnit, placement,
                          slot, result, depth + 1);
        }
    } else {
        skipSTEPItem(result, name, "unsupported geometry");
    }
}

bool hasEmbeddedSTEPGeometry(const TopoDS_Shape &shape, int depth = 0);

void walkAssembly(const TDF_Label &instance, const STEPPlacement &parent, const std::string &parentPath,
                  const STEPAssemblyColors &inherited, NCollection_Sequence<TDF_Label> &occurrences,
                  const occ::handle<XCAFDoc_ColorTool> &colors,
                  const STEPSourceData &sourceData, const NCollection_Map<TDF_Label> &externalDefinitions,
                  const UntransferredOccurrences &untransferred, std::vector<STEPExternalFile> &externalFiles,
                  MCGImport &result, int depth) {
    checkImportLimits(depth, result.items.size() + result.skipped.size(), 1);
    const auto entry = labelEntry(instance);
    const auto path = parentPath.empty() ? entry : parentPath + "/" + entry;
    TDF_Label definition;
    const bool reference = XCAFDoc_ShapeTool::GetReferredShape(instance, definition);
    if (!reference) { definition = instance; }
    auto name = labelName(instance);
    if (name.empty()) {
        if (const auto mapped = sourceData.mappedNames.Seek(instance)) { name = *mapped; }
    }
    if (name.empty()) { name = labelName(definition); }
    if (!name.empty()) { result.instanceNames.try_emplace(entry, name); }
    const auto local = XCAFDoc_ShapeTool::GetLocation(instance);
    STEPPlacement placement{parent.location * local, parent.unresolvedUnit};
    if (!placement.unresolvedUnit && sourceData.unresolvedPlacements.Contains(instance)) { placement.unresolvedUnit = name; }
    const auto transform = placement.location.Transformation();
    for (int row = 1; row <= 3; ++row) {
        for (int col = 1; col <= 4; ++col) {
            if (!std::isfinite(transform.Value(row, col))) {
                skipSTEPItem(result, name, "nonfinite placement");
                return;
            }
        }
    }
    STEPAssemblyColors style{reference ? occurrenceStyle(colors, instance, occurrences) : Color{},
                             labelColor(colors, definition)};
    // A uniform occurrence override remains an override on its descendants.
    // A closer occurrence style takes precedence over an inherited one.
    if (!style.occurrence) { style.occurrence = inherited.occurrence; }
    if (!style.definition) { style.definition = inherited.definition; }
    if (const auto missing = untransferred.Seek(definition)) {
        checkImportLimits(0, result.items.size() + result.skipped.size(), missing->size());
        for (const auto &child : *missing) {
            result.skipped.push_back(reference && !name.empty() ? name + " / " + child.issue : child.issue);
            if (child.externalFile) { externalFiles[*child.externalFile].reported = true; }
        }
    }
    NCollection_Sequence<TDF_Label> members;
    if (XCAFDoc_ShapeTool::GetComponents(definition, members) && !members.IsEmpty()) {
        for (const auto &member : members) {
            occurrences.Append(member);
            walkAssembly(member, placement, path, style, occurrences, colors, sourceData, externalDefinitions,
                         untransferred, externalFiles, result, depth + 1);
            occurrences.Remove(occurrences.Length());
        }
        return;
    }
    // An external-only definition can have an empty transferred label.
    if (externalDefinitions.Contains(definition)) { return; }
    auto shape = XCAFDoc_ShapeTool::GetShape(instance);
    if (const auto missing = sourceData.missingSolids.Seek(definition)) {
        checkImportLimits(0, result.items.size() + result.skipped.size(), missing->size());
        std::string prefix;
        if (occurrences.IsEmpty() && !name.empty()) { prefix = name + " / "; }
        for (const auto &occurrence : occurrences) {
            const auto component = result.instanceNames.find(labelEntry(occurrence));
            if (component != result.instanceNames.end()) { prefix += component->second + " / "; }
        }
        for (const auto &solid : *missing) { skipSTEPItem(result, prefix + solid, "unresolved geometry"); }
        // The lost solid already accounts for a failed-only part's empty XDE placeholder.
        if (!hasEmbeddedSTEPGeometry(shape)) { return; }
    }
    if (!shape.IsNull()) { shape.Move(parent.location); }
    size_t slot = 0;
    const auto definitionShape = XCAFDoc_ShapeTool::GetShape(definition);
    const auto source = definitionShape.IsNull() ? nullptr : sourceData.definitionUnits.Seek(definitionShape.Located(TopLoc_Location()));
    TopLoc_Location toDefinition;
    if (!shape.IsNull() && !definitionShape.IsNull()) {
        toDefinition = definitionShape.Location() * shape.Location().Inverted();
    }
    const STEPSolidColors solidColors{colors, definition, toDefinition, style.occurrence, style.definition};
    collectSolids(shape, name, labelEntry(definition), path, solidColors, sourceData.solidUnits, source, placement.unresolvedUnit,
                  slot, result, 0);
}

std::string isolateExternalReference(const STEPConstruct_ExternRefs &references, int index) {
    std::string name;
    const auto remember = [&](const char *value) {
        if (name.empty() && value && *value) { name = value; }
    };
    const auto clearName = [&](const occ::handle<TCollection_HAsciiString> &field) {
        if (!field) { return; }
        remember(field->ToCString());
        field->Clear();
    };
    // Read identifiers directly. FileName() probes the filesystem and XDE Transfer can follow them.
    if (const auto file = references.DocFile(index)) {
        auto associations = references.Graph().Sharings(file);
        for (associations.Start(); associations.More(); associations.Next()) {
            const auto assignment = occ::down_cast<StepAP214_AppliedExternalIdentificationAssignment>(associations.Value());
            if (!assignment) { continue; }
            if (const auto identity = assignment->AssignedId()) {
                const char *value = identity->ToCString();
                if (value && value[0] != '#') { remember(value); }
                identity->Clear();
            }
            if (const auto source = assignment->Source()) {
                const auto token = occ::down_cast<StepData_SelectNamed>(source->SourceId().Value());
                if (token && token->Kind() == 6) {
                    remember(token->String());
                    token->SetString("");
                }
            }
        }
        clearName(file->Id());
        clearName(file->Name());
    } else if (const auto definition = occ::down_cast<StepBasic_ProductDefinitionWithAssociatedDocuments>(references.ProdDef(index));
               definition && definition->DocIds()) {
        for (int i = 1; i <= definition->NbDocIds(); ++i) {
            if (const auto document = definition->DocIdsValue(i)) { clearName(document->Name()); }
        }
    }
    return name.empty() ? "External reference" : name;
}

struct STEPExternalDefinitions {
    NCollection_DataMap<occ::handle<StepBasic_ProductDefinition>, size_t> byProduct;
    NCollection_Map<TDF_Label> labels;
};

bool hasEmbeddedSTEPGeometry(const TopoDS_Shape &shape, int depth) {
    if (shape.IsNull()) { return false; }
    if (shape.ShapeType() != TopAbs_COMPOUND && shape.ShapeType() != TopAbs_COMPSOLID) { return true; }
    checkImportLimits(depth);
    for (TopoDS_Iterator child(shape); child.More(); child.Next()) {
        if (hasEmbeddedSTEPGeometry(child.Value(), depth + 1)) { return true; }
    }
    return false;
}

STEPExternalDefinitions externalOnlySTEPDefinitions(const STEPCAFControl_Reader &reader,
                                                   const std::vector<STEPExternalFile> &files) {
    STEPExternalDefinitions result;
    const auto process = reader.Reader().WS()->TransferReader()->TransientProcess();
    const auto &shapes = reader.GetShapeLabelMap();
    for (size_t index = 0; index < files.size(); ++index) {
        const auto &product = files[index].product;
        if (!product || result.byProduct.IsBound(product)) { continue; }
        const auto shape = transferredShape(process, product);
        // Associated documents can accompany a complete embedded product.
        if (hasEmbeddedSTEPGeometry(shape)) { continue; }
        result.byProduct.Bind(product, index);
        if (!shape.IsNull()) {
            if (const auto label = shapes.Seek(shape.Located(TopLoc_Location()))) { result.labels.Add(*label); }
        }
    }
    return result;
}

std::string productName(const occ::handle<StepBasic_ProductDefinition> &definition,
                       const occ::handle<StepData_StepModel> &model) {
    const auto formation = definition ? definition->Formation() : nullptr;
    const auto product = formation ? formation->OfProduct() : nullptr;
    if (!product) { return {}; }
    auto name = sourceName(product->Name(), model);
    return name.empty() ? sourceName(product->Id(), model) : name;
}

UntransferredOccurrences reportUntransferredProducts(STEPCAFControl_Reader &reader,
                                                     const STEPExternalDefinitions &external,
                                                     const std::vector<STEPExternalFile> &files, MCGImport &result) {
    auto &step = reader.ChangeReader();
    const auto model = step.StepModel();
    const auto process = step.WS()->TransferReader()->TransientProcess();
    // Products with no transferred geometry cannot appear among XDE roots.
    const int roots = step.NbRootsForTransfer();
    for (int index = 1; index <= roots; ++index) {
        const auto definition = occ::down_cast<StepBasic_ProductDefinition>(step.RootForTransfer(index));
        if (!definition || external.byProduct.IsBound(definition) || !transferredShape(process, definition).IsNull()) { continue; }
        checkImportLimits(0, result.skipped.size(), 1);
        auto name = productName(definition, model);
        if (name.empty()) { name = "STEP product #" + std::to_string(model->IdentLabel(definition)); }
        result.skipped.push_back(name + " (unresolved geometry)");
    }

    // Missing geometry and external-only components can leave no label at
    // all. Group them by definition for expansion at every placed parent.
    UntransferredOccurrences missing;
    const auto &labels = reader.GetShapeLabelMap();
    size_t count = result.skipped.size();
    for (int index = 1; index <= model->NbEntities(); ++index) {
        const auto occurrence = occ::down_cast<StepRepr_NextAssemblyUsageOccurrence>(model->Value(index));
        if (!occurrence) { continue; }
        const auto child = occurrence->RelatedProductDefinition();
        const auto file = child ? external.byProduct.Seek(child) : nullptr;
        if (!file && !transferredShape(process, occurrence).IsNull()) { continue; }
        const auto parent = transferredShape(process, occurrence->RelatingProductDefinition());
        if (parent.IsNull()) { continue; }
        const auto label = labels.Seek(parent.Located(TopLoc_Location()));
        if (!label) { continue; }
        checkImportLimits(0, ++count);
        auto name = sourceName(occurrence->Description(), model);
        if (name.empty()) { name = sourceName(occurrence->Name(), model); }
        if (name.empty()) { name = productName(child, model); }
        if (name.empty()) { name = "STEP occurrence #" + std::to_string(model->IdentLabel(occurrence)); }
        UntransferredComponent component = file
            ? UntransferredComponent{name + " [" + files[*file].name + "] (external reference)", *file}
            : UntransferredComponent{name + " (unresolved geometry)", std::nullopt};
        upsertMap(missing, *label).push_back(std::move(component));
    }
    return missing;
}

MCGStatus stepImportFailure(MCGCode code, const char *message, std::string_view issue, size_t count) {
    if (issue.empty()) { return status(code, message); }
    std::string details = std::string(message) + " Skipped ";
    const auto categoryStart = issue.rfind(" (");
    const auto category = categoryStart == std::string_view::npos ? std::string_view{} : issue.substr(categoryStart);
    auto name = issue.substr(0, categoryStart);
    if (name.empty()) { name = "an item"; }
    std::string ending(category);
    if (count > 1) { ending += " and " + std::to_string(count - 1) + " more"; }
    ending += '.';
    // Preserve the reason and cut a long source label at a UTF-8 boundary.
    constexpr size_t capacity = sizeof(MCGStatus{}.message) - 1;
    constexpr std::string_view ellipsis = "…";
    if (details.size() + ending.size() + ellipsis.size() > capacity) { return status(code, message); }
    const auto room = capacity - details.size() - ending.size();
    if (name.size() > room) {
        size_t length = room - ellipsis.size();
        while (length > 0 && (static_cast<unsigned char>(name[length]) & 0xC0) == 0x80) { --length; }
        details += name.substr(0, length); details += ellipsis;
    } else { details += name; }
    details += ending;
    return status(code, details.c_str());
}
}

MCGStatus mcg_import_step(const uint8_t *data, size_t count, MCGImport **out) {
    if (const auto r = initOut(out, "An import output is required."); r.code != MCG_OK) { return r; }
    return guarded([&] {
        STEPCAFControl_Reader reader;
        if (const auto check = readSTEPSource(data, count, reader); check.code != MCG_OK) { return check; }
        const auto occurrenceStyles = prepareSTEPStyles(reader.Reader().StepModel());
        if (!occurrenceStyles) {
            return status(MCG_FILE_ERROR, "The STEP occurrence style hierarchy exceeds the supported assembly depth.");
        }
        reader.SetSHUOMode(*occurrenceStyles);
        reader.SetGDTMode(true);
        auto result = std::make_unique<MCGImport>();
        STEPConstruct_ExternRefs references(reader.Reader().WS());
        references.LoadExternRefs();
        std::vector<STEPExternalFile> files;
        for (int index = 1; index <= references.NbExternRefs(); ++index) {
            files.push_back({references.ProdDef(index), isolateExternalReference(references, index)});
        }
        STEPConstruct_ExternRefs remaining(reader.Reader().WS());
        remaining.LoadExternRefs();
        for (int index = 1; index <= remaining.NbExternRefs(); ++index) {
            const char *name = remaining.FileName(index);
            if (name && *name) { return status(MCG_FILE_ERROR, "The STEP input contains external files that cannot be isolated."); }
        }
        const auto document = exchangeDocument(true);
        if (!transferSTEPWithSourceNames(reader, document)) {
            const auto issue = files.empty() ? std::string{} : files.front().name + " (external reference)";
            return stepImportFailure(MCG_FILE_ERROR, "OCCT could not transfer the STEP geometry.", issue, files.size());
        }
        const auto external = externalOnlySTEPDefinitions(reader, files);
        const auto untransferred = reportUntransferredProducts(reader, external, files, *result);
        NCollection_Sequence<TDF_Label> roots;
        const auto colors = XCAFDoc_DocumentTool::ColorTool(document->Main());
        const auto shapes = XCAFDoc_DocumentTool::ShapeTool(document->Main());
        shapes->GetFreeShapes(roots);
        const auto sourceData = readSTEPSourceData(reader, shapes);
        try {
            NCollection_Sequence<TDF_Label> occurrences;
            for (const auto &root : roots) {
                walkAssembly(root, {}, {}, {}, occurrences, colors, sourceData, external.labels, untransferred,
                             files, *result, 0);
            }
        } catch (const UnresolvedSTEPUnit &error) {
            return status(MCG_FILE_ERROR, error.what());
        }
        for (size_t index = 0; index < files.size(); ++index) {
            const auto &file = files[index];
            const auto externalOnly = file.product ? external.byProduct.Seek(file.product) : nullptr;
            if (!file.reported && (!file.product || (externalOnly && *externalOnly == index))) {
                if (result->items.size() + result->skipped.size() >= maximumSTEPItems) {
                    return status(MCG_FILE_ERROR, "The STEP assembly exceeds the supported import limits.");
                }
                result->skipped.push_back(file.name + " (external reference)");
            }
        }
        if (result->items.empty()) {
            const auto issue = result->skipped.empty() ? std::string_view{} : std::string_view(result->skipped.front());
            return stepImportFailure(MCG_INVALID_SHAPE, "The STEP file contains no supported closed solids.", issue,
                                     result->skipped.size());
        }
        std::vector<ReadPMI> annotations;
        bool valid = readPMI(document, annotations);
        if (!annotations.empty() && valid) {
            std::set<const ReadPMI *> matched;
            for (auto &item : result->items) {
                const PMIReferences refs(item.shape->solid);
                for (const auto &record : annotations) {
                    auto a = record.data;
                    a.rim = refs.index(record.rim);
                    if (!a.rim) { continue; }
                    for (int j = 0; j < 3; ++j) {
                        if (record.datums[j].IsNull()) { continue; }
                        a.datums[j] = refs.index(record.datums[j]);
                        if (!a.datums[j]) { valid = false; }
                    }
                    item.annotations.emplace_back(a, record.descriptor);
                    matched.insert(&record);
                }
            }
            valid = valid && matched.size() == annotations.size();
        }
        if (!valid) {
            for (auto &item : result->items) { item.annotations.clear(); }
            result->skipped.emplace_back("AP242 PMI (unresolved dimensions, controls or datum associations)");
        }
        *out = result.release();
        return status();
    });
}

size_t mcg_import_pmi_count(const MCGImport *result, size_t body) {
    return result && body < result->items.size() ? result->items[body].annotations.size() : 0;
}

MCGSTEPAnnotation mcg_import_pmi(const MCGImport *result, size_t body, size_t index) {
    if (index >= mcg_import_pmi_count(result, body)) { return {}; }
    const auto &record = result->items[body].annotations[index];
    auto data = record.first;
    data.descriptor = record.second.c_str();
    return data;
}

size_t mcg_import_count(const MCGImport *result) { return result ? result->items.size() : 0; }
size_t mcg_import_skip_count(const MCGImport *result) { return result ? result->skipped.size() : 0; }
const char *mcg_import_skip(const MCGImport *result, size_t index) {
    return result && index < result->skipped.size() ? result->skipped[index].c_str() : nullptr;
}
const char *mcg_import_instance_name(const MCGImport *result, const char *instanceKey) {
    if (!result || !instanceKey) { return nullptr; }
    const auto name = result->instanceNames.find(instanceKey);
    return name == result->instanceNames.end() ? nullptr : name->second.c_str();
}
MCGImportInfo mcg_import_info(const MCGImport *result, size_t index) {
    if (!result || index >= result->items.size()) { return {}; }
    const auto &item = result->items[index];
    MCGImportInfo info{item.name.c_str(), item.partKey.c_str(), item.path.c_str(), item.unit.name.c_str(),
                       item.slot, item.unit.millimeters};
    if (item.color) {
        const auto &rgb = item.color->GetRGB();
        info.r = rgb.Red(); info.g = rgb.Green(); info.b = rgb.Blue();
        info.a = 1; info.hasColor = 1; // XCHG-02 normalizes imported uniform colors to opaque.
    }
    return info;
}
MCGShape *mcg_import_take(MCGImport *result, size_t index) {
    return result && index < result->items.size() ? result->items[index].shape.release() : nullptr;
}
void mcg_release_import(MCGImport *result) { delete result; }

namespace {
constexpr size_t maximumFabricationSTEPBytes = 32 * 1024 * 1024;
constexpr size_t maximumExchangeSTEPBytes = 192 * 1024 * 1024;
constexpr size_t maximumVerifiedSTEPBodies = MCG_MAX_ASSEMBLY_BODIES;

class BoundedSTEPOutput final : public std::streambuf {
    const size_t limit;
    bool exceeded = false;
    std::string storage;

protected:
    std::streamsize xsputn(const char *bytes, std::streamsize count) override {
        if (count < 0 || static_cast<size_t>(count) > limit - storage.size()) {
            exceeded = true;
            return 0;
        }
        storage.append(bytes, static_cast<size_t>(count));
        return count;
    }
    int_type overflow(int_type value) override {
        if (traits_type::eq_int_type(value, traits_type::eof())) { return traits_type::not_eof(value); }
        const char byte = traits_type::to_char_type(value);
        return xsputn(&byte, 1) == 1 ? value : traits_type::eof();
    }

public:
    explicit BoundedSTEPOutput(size_t maximum) : limit(maximum) {}
    bool limitExceeded() const { return exceeded; }
    std::string take() { return std::move(storage); }
};

class CancellableSTEPInput final : public std::streambuf {
    std::string &bytes;
    size_t offset = 0;
    STEPVerificationProgress &progress;

protected:
    int_type underflow() override {
        if (progress.UserBreak() || offset == bytes.size()) { return traits_type::eof(); }
        const auto length = std::min<size_t>(16384, bytes.size() - offset);
        auto *next = bytes.data() + offset;
        setg(next, next, next + length);
        offset += length;
        return traits_type::to_int_type(*gptr());
    }

public:
    CancellableSTEPInput(std::string &data, STEPVerificationProgress &progress) : bytes(data), progress(progress) {}
};

bool stepOccurrenceName(std::string_view name) {
    return !name.empty() && name.size() <= 128 && std::all_of(name.begin(), name.end(), [](unsigned char ch) {
        return (ch >= 'A' && ch <= 'Z') || (ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9')
            || ch == '-' || ch == '_' || ch == ' ';
    });
}

bool stepUsesMillimeters(const STEPCAFControl_Reader &reader) {
    const auto model = reader.Reader().StepModel();
    if (!model) { return false; }
    bool hasMillimeters = false;
    for (int index = 1; index <= model->NbEntities(); ++index) {
        const auto entity = model->Value(index);
        if (const auto unit = occ::down_cast<StepBasic_SiUnitAndLengthUnit>(entity)) {
            if (!(unit->Name() == StepBasic_sunMetre && unit->HasPrefix() && unit->Prefix() == StepBasic_spMilli)) {
                return false;
            }
            hasMillimeters = true;
        } else if (occ::down_cast<StepBasic_ConversionBasedUnitAndLengthUnit>(entity)) {
            return false;
        }
    }
    return hasMillimeters;
}

MCGStatus stepProofFailure(const char *name, const char *detail) {
    const auto message = std::string("STEP occurrence ") + name + ": " + detail;
    return status(MCG_INVALID_SHAPE, message.c_str());
}

bool stepMatchingPoint(MCGPoint a, MCGPoint b) {
    const auto matches = [](double source, double imported) {
        return std::isfinite(imported) && std::abs(source - imported) <= std::max(2e-6, std::abs(source) * 1e-10);
    };
    return matches(a.x, b.x) && matches(a.y, b.y) && matches(a.z, b.z);
}

MCGStatus proveSTEPOccurrence(const MCGExportItem &item, const TopoDS_Shape &shape,
                             STEPVerificationProgress &progress, MCGSTEPProof &proof, bool checkCommon) {
    const auto authored = singlePayloadSolid(item.shape->solid), restored = singlePayloadSolid(shape);
    MCGProperties original{}, imported{};
    const auto originalCheck = !authored.IsNull() && authored.IsEqual(item.shape->solid)
        ? properties(*item.shape, original, MCG_INVALID_SHAPE) : properties(authored, original);
    if (authored.IsNull() || restored.IsNull() || originalCheck.code != MCG_OK
        || properties(restored, imported).code != MCG_OK || original.solidCount != 1 || imported.solidCount != 1) {
        return stepProofFailure(item.name, "round trip did not preserve one valid closed solid.");
    }
    if (progress.UserBreak()) { return progress.result(); }
    if (!stepMatchingPoint(original.minimum, imported.minimum) || !stepMatchingPoint(original.maximum, imported.maximum)) {
        return stepProofFailure(item.name, "round trip changed world bounds.");
    }
    const auto volumeTolerance = std::max(1e-7, original.volume * 1e-8);
    if (std::abs(imported.volume - original.volume) > volumeTolerance) {
        // A trimmed helical surface can lose a little axial flux when STEP
        // regenerates its trimming curves. For a marginal discrepancy only,
        // require all four independent transverse measurements to agree
        // within the original tolerance. Keep fabrication proof unchanged.
        if (checkCommon || std::abs(imported.volume - original.volume) > 10 * volumeTolerance) {
            return stepProofFailure(item.name, "round trip changed native solid volume.");
        }
        const gp_Pnt center(roundedCenter(original.minimum, original.maximum).XYZ());
        double low = std::numeric_limits<double>::infinity(), high = 0;
        double sums[2]{};
        for (const auto &axis : {gp_Dir(1, 0, 0), gp_Dir(0, 1, 0)}) {
            for (size_t i = 0; i < 2; ++i) {
                if (progress.UserBreak()) { return progress.result(); }
                GProp_GProps props;
                const double error = BRepGProp::VolumePropertiesGK(i ? restored : authored, props,
                                                                   gp_Pln(center, axis), 1e-10, true, true);
                const double mass = props.Mass();
                if (!std::isfinite(error) || error < 0 || !std::isfinite(mass) || mass <= 0
                    || std::abs(mass - (i ? imported.volume : original.volume)) > 10 * volumeTolerance) {
                    return stepProofFailure(item.name, "unable to confirm native solid volume.");
                }
                low = std::min(low, mass);
                high = std::max(high, mass);
                sums[i] += mass;
            }
        }
        if (high - low > volumeTolerance) { return stepProofFailure(item.name, "round trip changed native solid volume."); }
        original.volume = sums[0] / 2;
        imported.volume = sums[1] / 2;
    }
    const double originalArea = surfaceArea(authored, 1e-8), importedArea = surfaceArea(restored, 1e-8);
    if (!(std::isfinite(originalArea) && originalArea > 0 && std::isfinite(importedArea) && importedArea > 0
        && std::abs(importedArea - originalArea) <= std::max(1e-6, originalArea * 1e-7))) {
        return stepProofFailure(item.name, "round trip changed native surface area.");
    }
    if (progress.UserBreak()) { return progress.result(); }
    proof = {imported.minimum, imported.maximum, imported.solidCount, original.volume, imported.volume,
             originalArea, importedArea};
    if (!checkCommon) { return status(); }

    // Equal bounds, area and volume can hide a misplaced cavity. Measure the
    // actual intersection in a common nearby frame, and require both operands
    // to occupy that entire volume. Native Boolean warnings cannot certify it.
    const auto recenter = localCenterLocation(roundedCenter(original.minimum, original.maximum));
    BRepAlgoAPI_Common common;
    const bool ok = runBoolean(common, BRepBuilderAPI_Copy(authored.Moved(recenter), false, false).Shape(),
                               BRepBuilderAPI_Copy(restored.Moved(recenter), false, false).Shape(),
                               false, progress.Start());
    if (progress.UserBreak()) { return progress.result(); }
    MCGProperties shared{};
    if (!ok || common.HasWarnings() || common.Shape().IsNull()
        || properties(common.Shape(), shared, 2 * kEnvelopeLimit).code != MCG_OK || shared.solidCount != 1
        || std::abs(original.volume - shared.volume) > volumeTolerance
        || std::abs(imported.volume - shared.volume) > volumeTolerance) {
        return stepProofFailure(item.name, "OCCT could not establish matching material after the round trip. "
                                           "Simplify the part or export ordinary STEP separately.");
    }
    if (progress.UserBreak()) { return progress.result(); }
    return status();
}

MCGStatus proveSTEPExchangeRoots(const MCGExportItem *items, size_t count, STEPProductOccurrences &products,
                                STEPCAFControl_Reader &reader, const occ::handle<TDocStd_Document> &document,
                                const NCollection_Sequence<TDF_Label> &roots, STEPVerificationProgress &progress,
                                std::vector<MCGSTEPProof> &proofs) {
    const auto model = reader.Reader().StepModel();
    const auto process = reader.Reader().WS()->TransferReader()->TransientProcess();
    const auto &labels = reader.GetShapeLabelMap();
    const auto colors = XCAFDoc_DocumentTool::ColorTool(document->Main());
    std::vector<ReadPMI> annotations;
    size_t expectedPMI = 0;
    for (size_t i = 0; i < count; ++i) { expectedPMI += items[i].annotationCount; }
    if (expectedPMI && (!readPMI(document, annotations) || annotations.size() != expectedPMI)) {
        return status(MCG_INVALID_SHAPE, "STEP failed to restore the expected PMI, diameter limits or datum references.");
    }
    const bool assembly = products.size() > count;
    const size_t top = std::numeric_limits<size_t>::max();
    struct Member { size_t parent; const char *name; };
    std::map<size_t, Member> expected;
    for (size_t i = 0; i < count; ++i) {
        size_t parent = top;
        for (size_t j = 0; j < items[i].groupCount; ++j) {
            const auto &group = items[i].groups[j];
            expected.emplace(count + group.number, Member{parent, group.name});
            parent = count + group.number;
        }
        expected.emplace(i, Member{parent, items[i].name});
    }
    // Use the generated PRODUCT numbers as identities. Duplicate labels,
    // including same-named sibling branches, must never collapse into one.
    std::map<std::string, size_t> byDefinition;
    const int limit = assembly ? model->NbEntities() : static_cast<int>(count);
    for (int index = 1; index <= limit; ++index) {
        if (progress.UserBreak()) { return progress.result(); }
        const auto definition = assembly ? occ::down_cast<StepBasic_ProductDefinition>(model->Value(index))
            : occ::down_cast<StepBasic_ProductDefinition>(reader.ChangeReader().RootForTransfer(index));
        if (assembly && !definition) { continue; }
        const auto formation = definition ? definition->Formation() : nullptr;
        const auto product = formation ? formation->OfProduct() : nullptr;
        const auto occurrence = product ? products.find(model->IdentLabel(product)) : products.end();
        const auto shape = transferredShape(process, definition);
        const auto label = shape.IsNull() ? nullptr : labels.Seek(shape);
        if (occurrence == products.end() || !label || !byDefinition.emplace(labelEntry(*label),occurrence->second).second) {
            return status(MCG_INVALID_SHAPE, "STEP did not preserve distinct product definitions.");
        }
        const size_t position = occurrence->second;
        products.erase(occurrence);
        if (expected.find(position) == expected.end() || (position >= count) != XCAFDoc_ShapeTool::IsAssembly(*label)) {
            return status(MCG_INVALID_SHAPE, "STEP changed the assembly structure.");
        }
        const auto name = expected.at(position).name;
        if (labelName(*label) != name) { return stepProofFailure(name, "round trip changed its product name."); }
        if (position >= count) { continue; }
        const auto &item = items[position];
        if (item.annotationCount && !provePMI(item, XCAFDoc_ShapeTool::GetShape(*label), annotations)) {
            return stepProofFailure(item.name, "round trip changed PMI values or attached geometry.");
        }
        const auto color = labelColor(colors, *label);
        if (item.hasColor) {
            if (!color) { return stepProofFailure(item.name, "round trip lost its uniform color."); }
            const auto &rgb = color->GetRGB();
            constexpr double tolerance = 2e-6;
            if (std::abs(rgb.Red() - item.r) > tolerance || std::abs(rgb.Green() - item.g) > tolerance
                || std::abs(rgb.Blue() - item.b) > tolerance) {
                return stepProofFailure(item.name, "round trip changed its uniform color.");
            }
        }
        if (const auto check = proveSTEPOccurrence(item, shape, progress, proofs[position], false);
            check.code != MCG_OK) { return check; }
    }
    auto verifyTree = [&](auto &&visit, const TDF_Label &instance, size_t parent) -> bool {
        if (progress.UserBreak()) { return false; }
        TDF_Label definition;
        if (!XCAFDoc_ShapeTool::GetReferredShape(instance,definition)) { definition = instance; }
        const auto it = byDefinition.find(labelEntry(definition));
        if (it == byDefinition.end()) { return false; }
        const auto key = it->second;
        byDefinition.erase(it);
        const auto &branch = expected.at(key);
        if (branch.parent != parent) { return false; }
        if (parent != top) {
            const auto occurrenceName = labelName(instance);
            if (!occurrenceName.empty() && occurrenceName != branch.name) { return false; }
            const auto t = XCAFDoc_ShapeTool::GetLocation(instance).Transformation();
            for (int i = 1; i <= 3; ++i) for (int j = 1; j <= 4; ++j) {
                if (!(std::abs(t.Value(i,j) - (i == j ? 1.0 : 0.0)) < 1e-10)) { return false; }
            }
        }
        NCollection_Sequence<TDF_Label> children;
        XCAFDoc_ShapeTool::GetComponents(definition, children);
        for (const auto &child : children) {
            if (!visit(visit,child,key)) { return false; }
        }
        return true;
    };
    for (const auto &root : roots) {
        if (!verifyTree(verifyTree,root,top)) {
            if (progress.UserBreak()) { return progress.result(); }
            return status(MCG_INVALID_SHAPE,"STEP changed a parent, name or placement in the product tree.");
        }
    }
    if (!products.empty() || !byDefinition.empty()) { return status(MCG_INVALID_SHAPE,"STEP lost product occurrences."); }
    return status();
}

MCGStatus verifiedSTEP(const MCGExportItem *items, size_t count, size_t maximumBytes, MCGShouldCancel shouldCancel,
                        const void *context, MCGBytes **out, MCGSTEPProof *proofs, bool fabrication) {
    if (out) { *out = nullptr; }
    if (!items || !count || count > (fabrication ? 64 : maximumVerifiedSTEPBodies) || !maximumBytes || !out || !proofs) {
        return status(MCG_INVALID_INPUT, fabrication ? "Fabrication STEP requires 1–64 named bodies and a byte limit."
                                                    : "Verified STEP requires 1–2048 bodies and a byte limit.");
    }
    std::fill_n(proofs, count, MCGSTEPProof{});
    return guarded([&] {
        const occ::handle<STEPVerificationProgress> progress = new STEPVerificationProgress(shouldCancel, context, fabrication ? 45 : 180);
        if (progress->UserBreak()) { return progress->result(); }
        std::map<std::string_view, size_t> indices;
        for (size_t index = 0; fabrication && index < count; ++index) {
            const auto &item = items[index];
            if (item.groupCount || !item.shape || !item.name || !stepOccurrenceName(item.name) || !indices.emplace(item.name, index).second) {
                return status(MCG_INVALID_INPUT, "Verified STEP requires unique ASCII body occurrence names.");
            }
        }
        STEPCAFControl_Writer writer;
        STEPBodyNames names;
        bool boundaryPrecision = false;
        if (const auto check = transferSTEPBodies(items, count, writer, names, boundaryPrecision, progress.get()); check.code != MCG_OK) {
            return check;
        }
        BoundedSTEPOutput buffer(std::min(maximumBytes, fabrication ? maximumFabricationSTEPBytes : maximumExchangeSTEPBytes));
        std::ostream output(&buffer);
        STEPProductOccurrences products;
        const bool written = writeSTEPWithBodyNames(writer, output, names, boundaryPrecision, progress.get(),
                                                   fabrication ? nullptr : &products);
        if (progress->UserBreak()) { return progress->result(); }
        if (buffer.limitExceeded()) { return status(MCG_FILE_ERROR, "Verified STEP exceeds the export byte limit."); }
        if (!written) { return status(MCG_FILE_ERROR, "OCCT could not write the verified STEP stream."); }
        auto bytes = buffer.take();
        const std::string_view header = "ISO-10303-21;", footer = "END-ISO-10303-21;";
        const auto last = bytes.find_last_not_of(" \t\r\n");
        if (bytes.compare(0, header.size(), header) != 0 || last == std::string::npos || last + 1 < footer.size()
            || bytes.compare(last + 1 - footer.size(), footer.size(), footer) != 0) {
            return status(MCG_FILE_ERROR, "The verified STEP stream is incomplete.");
        }
        STEPCAFControl_Reader reader;
        reader.SetGDTMode(true);
        CancellableSTEPInput generated(bytes, *progress);
        std::istream input(&generated);
        const auto read = reader.ReadStream("verified.step", input);
        if (progress->UserBreak()) { return progress->result(); }
        std::set<size_t> branchRoots;
        int rootCount = 0;
        for (size_t i = 0; i < count; ++i) {
            if (!items[i].groupCount || branchRoots.insert(items[i].groups[0].number).second) { ++rootCount; }
        }
        if (read != IFSelect_RetDone || reader.NbRootsForTransfer() != rootCount || !stepUsesMillimeters(reader)) {
            return status(MCG_FILE_ERROR, "Verified STEP could not read the expected millimeter occurrence roots.");
        }
        STEPConstruct_ExternRefs references(reader.Reader().WS());
        references.LoadExternRefs();
        if (references.NbExternRefs() != 0) { return status(MCG_FILE_ERROR, "Verified STEP must be self-contained."); }
        const auto document = exchangeDocument(true);
        const bool transferred = transferSTEPWithSourceNames(reader, document, progress->Start());
        if (progress->UserBreak()) { return progress->result(); }
        if (!transferred) { return status(MCG_FILE_ERROR, "OCCT could not restore the verified STEP geometry."); }
        NCollection_Sequence<TDF_Label> roots;
        XCAFDoc_DocumentTool::ShapeTool(document->Main())->GetFreeShapes(roots);
        if (roots.Length() != rootCount) {
            return status(MCG_INVALID_SHAPE, "Verified STEP lost or merged physical occurrences.");
        }
        std::vector<MCGSTEPProof> verified(count);
        if (!fabrication) {
            if (const auto check = proveSTEPExchangeRoots(items, count, products, reader, document, roots, *progress, verified);
                check.code != MCG_OK) { return check; }
        } else for (const auto &root : roots) {
            if (progress->UserBreak()) { return progress->result(); }
            const auto name = labelName(root);
            const auto occurrence = indices.find(name);
            if (occurrence == indices.end() || XCAFDoc_ShapeTool::IsAssembly(root)) {
                return status(MCG_INVALID_SHAPE, "Fabrication STEP did not preserve the unique named solid occurrences.");
            }
            const size_t index = occurrence->second;
            indices.erase(occurrence);
            if (const auto check = proveSTEPOccurrence(items[index], XCAFDoc_ShapeTool::GetShape(root), *progress, verified[index], true);
                check.code != MCG_OK) { return check; }
        }
        if (progress->UserBreak()) { return progress->result(); }
        auto finished = std::make_unique<MCGBytes>(MCGBytes{std::move(bytes)});
        std::copy(verified.begin(), verified.end(), proofs);
        *out = finished.release();
        return status();
    });
}
}

MCGStatus mcg_export_step_verified(const MCGExportItem *items, size_t count, size_t maximumBytes,
                                   MCGShouldCancel shouldCancel, const void *context,
                                   MCGBytes **out, MCGSTEPProof *proofs) {
    return verifiedSTEP(items, count, maximumBytes, shouldCancel, context, out, proofs, true);
}

MCGStatus mcg_export_step_exchange_verified(const MCGExportItem *items, size_t count, size_t maximumBytes,
                                            MCGShouldCancel shouldCancel, const void *context,
                                            MCGBytes **out, MCGSTEPProof *proofs) {
    return verifiedSTEP(items, count, maximumBytes, shouldCancel, context, out, proofs, false);
}

void mcg_release_shape(MCGShape *shape) { delete shape; }

// The IGES solid path is deliberately flat. Read from the immutable byte
// snapshot, never ask a translator to reopen a customer-controlled filename.
namespace {
MCGStatus decodeIGES(const uint8_t *data, size_t count, MCGImport &result) {
    if (!data || count < 80 || count > 64 * 1024 * 1024) {
        return status(MCG_INVALID_INPUT, "Choose an IGES file between 80 bytes and 64 MiB.");
    }
    // The translator can salvage a prefix of a truncated file. Never publish
    // the recovered subset as a complete model without a terminate record.
    const std::string_view content(reinterpret_cast<const char *>(data), count);
    const auto last = content.find_last_not_of(" \r\n\t");
    if (last == std::string_view::npos || last < 73) {
        return status(MCG_FILE_ERROR, "The IGES data is incomplete.");
    }
    const auto line = content.find_last_of("\r\n", last);
    const auto length = last - line;
    if (line == std::string_view::npos || length < 74 || length > 80 || content[line + 73] != 'T') {
        return status(MCG_FILE_ERROR, "The IGES file is missing its final terminate record.");
    }
    // OCCT's IGES driver implements ReadFile only. Darwin's descriptor path
    // lets it consume an anonymous snapshot without a user-visible filename.
    std::unique_ptr<std::FILE, decltype(&std::fclose)> file(std::tmpfile(), std::fclose);
    if (!file || std::fwrite(data, 1, count, file.get()) != count || std::fseek(file.get(), 0, SEEK_SET) != 0) {
        return status(MCG_FILE_ERROR, "Could not stage the IGES snapshot.");
    }
    const auto fdPath = "/dev/fd/" + std::to_string(fileno(file.get()));
    IGESControl_Reader reader;
    if (reader.ReadFile(fdPath.c_str()) != IFSelect_RetDone || reader.IGESModel().IsNull()) {
        return status(MCG_FILE_ERROR, "Unable to read the IGES model.");
    }
    const auto &global = reader.IGESModel()->GlobalSection();
    const double scale = global.UnitValue();
    if (!(scale > 0 && std::isfinite(scale)) || global.UnitFlag() == 3 || global.UnitName().IsNull()) {
        return status(MCG_FILE_ERROR, "Missing or unsupported IGES length unit.");
    }
    const MCGImport::LengthUnit unit{global.UnitName()->ToCString(), scale};
    const int roots = reader.NbRootsForTransfer();
    if (roots <= 0 || roots > 50000) { return status(MCG_FILE_ERROR, "Expected 1–50000 IGES root entities."); }
    const auto transferred = reader.TransferRoots();
    if (transferred != roots) {
        return status(MCG_FILE_ERROR, "Could not transfer every IGES root. Export just the closed parts.");
    }
    auto append = [&](const TopoDS_Shape &solid, bool sewn) {
        MCGShape *published = nullptr;
        const auto valid = publish(solid, &published);
        if (valid.code != MCG_OK) { return valid; }
        const auto index = result.items.size();
        const auto name = std::string(sewn ? "IGES sewn solid " : "IGES solid ") + std::to_string(index + 1);
        result.items.push_back({std::unique_ptr<MCGShape>(published), name, "iges-" + std::to_string(index + 1),
                                "", std::nullopt, 0, unit});
        return status();
    };
    BRepBuilderAPI_Sewing sewing(1e-5);
    int faces = 0;
    for (int root = 1; root <= reader.NbShapes(); ++root) {
        const auto &shape = reader.Shape(root);
        if (shape.IsNull()) { return status(MCG_INVALID_SHAPE, "IGES root has no geometry."); }
        for (TopExp_Explorer it(shape, TopAbs_SOLID); it.More(); it.Next()) {
            if (result.items.size() >= 2048) { return status(MCG_INVALID_INPUT, "IGES import exceeds 2048 solids."); }
            if (const auto valid = append(it.Current(), false); valid.code != MCG_OK) { return valid; }
        }
        for (TopExp_Explorer it(shape, TopAbs_FACE, TopAbs_SOLID); it.More(); it.Next()) {
            sewing.Add(it.Current());
            ++faces;
        }
        if (TopExp_Explorer(shape, TopAbs_EDGE, TopAbs_FACE).More()
            || TopExp_Explorer(shape, TopAbs_VERTEX, TopAbs_EDGE).More()) {
            return status(MCG_INVALID_SHAPE, "The IGES model contains standalone wire or point geometry. Export only solids.");
        }
    }
    if (faces > 0) {
        // A multi-shell soup could describe a void. Never guess which side is material.
        TopoDS_Solid solid;
        if (!result.items.empty() || !sewClosedSolid(sewing, solid, true, faces, true)) {
            return status(MCG_INVALID_SHAPE, "IGES surfaces must sew to a single closed shell without lost faces. Try solid-mode IGES or STEP.");
        }
        return append(solid, true);
    }
    return result.items.empty() ? status(MCG_INVALID_SHAPE, "The IGES file contains no closed solid.") : status();
}
}

MCGStatus mcg_import_iges(const uint8_t *data, size_t count, MCGImport **out) {
    if (const auto check = initOut(out, "An import output is required."); check.code != MCG_OK) { return check; }
    return guarded([&] {
        auto result = std::make_unique<MCGImport>();
        const auto check = decodeIGES(data, count, *result);
        if (check.code == MCG_OK) { *out = result.release(); }
        return check;
    });
}

MCGStatus mcg_export_iges_verified(const MCGExportItem *items, size_t count, size_t maximumBytes,
                                    MCGShouldCancel shouldCancel, const void *context, MCGBytes **out, MCGSTEPProof *proofs) {
    if (out) { *out = nullptr; }
    if (!items || !count || count > 256 || !maximumBytes || !out || !proofs) {
        return status(MCG_INVALID_INPUT, "Verified IGES requires 1–256 solids.");
    }
    return guarded([&] {
        const occ::handle<STEPVerificationProgress> progress = new STEPVerificationProgress(shouldCancel, context, 60);
        IGESControl_Writer writer("MM", 1);
        for (size_t i = 0; i < count; ++i) {
            if (progress->UserBreak()) { return progress->result(); }
            if (!items[i].shape || !items[i].name || items[i].groupCount || !writer.AddShape(items[i].shape->solid)) {
                return status(MCG_INVALID_SHAPE, "IGES expected independent transferable solids.");
            }
        }
        BoundedSTEPOutput buffer(std::min(maximumBytes, size_t(64 * 1024 * 1024)));
        std::ostream stream(&buffer);
        if (!writer.Write(stream) || !stream || buffer.limitExceeded()) {
            return status(MCG_FILE_ERROR, "IGES writing failed or exceeded the 64 MiB limit.");
        }
        if (progress->UserBreak()) { return progress->result(); }
        auto bytes = buffer.take();
        MCGImport restored;
        const auto read = decodeIGES(reinterpret_cast<const uint8_t *>(bytes.data()), bytes.size(), restored);
        if (read.code != MCG_OK) { return read; }
        if (restored.items.size() != count) { return status(MCG_INVALID_SHAPE, "IGES verification changed the number of solids."); }
        for (size_t i = 0; i < count; ++i) {
            if (progress->UserBreak()) { return progress->result(); }
            const bool millimeters = restored.items[i].unit.millimeters == 1;
            const auto check = millimeters
                ? proveSTEPOccurrence(items[i], restored.items[i].shape->solid, *progress, proofs[i], false) : status();
            if (check.code == MCG_CANCELLED || check.code == MCG_MESH_BUDGET_EXCEEDED) { return check; }
            if (!millimeters || check.code != MCG_OK) {
                return status(MCG_INVALID_SHAPE, "IGES readback changed solid properties or placement. Try STEP.");
            }
        }
        if (progress->UserBreak()) { return progress->result(); }
        *out = new MCGBytes{std::move(bytes)};
        return status();
    });
}
