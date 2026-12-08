#include "MacCadGeometry.h"

#include <BRepAdaptor_Curve.hxx>
#include <BRepBndLib.hxx>
#include <BRepBuilderAPI_Copy.hxx>
#include <BRepCheck_Analyzer.hxx>
#include <BRepGProp.hxx>
#include <BRepLib_ToolTriangulatedShape.hxx>
#include <BRepMesh_IncrementalMesh.hxx>
#include <BRepPrimAPI_MakeBox.hxx>
#include <BRepTools.hxx>
#include <BRep_Builder.hxx>
#include <BRep_Tool.hxx>
#include <Bnd_Box.hxx>
#include <DESTEP_Parameters.hxx>
#include <GCPnts_QuasiUniformDeflection.hxx>
#include <GProp_GProps.hxx>
#include <Message.hxx>
#include <Message_Messenger.hxx>
#include <NCollection_IndexedMap.hxx>
#include <Poly_Triangulation.hxx>
#include <STEPCAFControl_Reader.hxx>
#include <STEPCAFControl_Writer.hxx>
#include <STEPConstruct_ExternRefs.hxx>
#include <Standard_Failure.hxx>
#include <Standard_Version.hxx>
#include <TDataStd_Name.hxx>
#include <TDF_Label.hxx>
#include <TDocStd_Document.hxx>
#include <TopExp.hxx>
#include <TopTools_ShapeMapHasher.hxx>
#include <TopoDS.hxx>
#include <TopoDS_Compound.hxx>
#include <XCAFDoc_DocumentTool.hxx>
#include <XCAFDoc_ShapeTool.hxx>

#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <exception>
#include <fstream>
#include <limits>
#include <memory>
#include <sstream>
#include <string>
#include <utility>
#include <vector>

struct MCGShape { TopoDS_Shape solid; };
struct MCGMesh {
    std::vector<MCGVertex> vertices;
    std::vector<uint32_t> indices;
    std::vector<uint32_t> faceKeys;
    std::vector<MCGPoint> edgePoints;
    std::vector<MCGEdge> edges;
};
struct MCGBytes { std::string data; };

namespace {
using ShapeMap = NCollection_IndexedMap<TopoDS_Shape, TopTools_ShapeMapHasher>;

MCGStatus status(MCGCode code = MCG_OK, const char *message = "") {
    MCGStatus result{};
    result.code = code;
    std::snprintf(result.message, sizeof(result.message), "%s", message ? message : "Kernel failure");
    return result;
}

template <typename Action>
MCGStatus guarded(Action action) noexcept {
    try {
        return action();
    } catch (const Standard_Failure &error) {
        return status(MCG_KERNEL_ERROR, error.what());
    } catch (const std::exception &error) {
        return status(MCG_KERNEL_ERROR, error.what());
    } catch (...) {
        return status(MCG_KERNEL_ERROR, "Unknown geometry failure");
    }
}

bool dimension(double value) {
    return std::isfinite(value) && value >= 0.001 && value <= 100000.0;
}

bool inEnvelope(MCGPoint point) {
    return std::abs(point.x) <= 100000.0 && std::abs(point.y) <= 100000.0
        && std::abs(point.z) <= 100000.0;
}

MCGPoint point(const gp_Pnt &value) {
    return { value.X(), value.Y(), value.Z() };
}

MCGStatus properties(const TopoDS_Shape &shape, MCGProperties &result) {
    if (shape.IsNull() || !BRepCheck_Analyzer(shape).IsValid()) {
        return status(MCG_INVALID_SHAPE, "The shape failed OCCT topology validation.");
    }
    ShapeMap solids;
    TopExp::MapShapes(shape, TopAbs_SOLID, solids);
    if (solids.IsEmpty()) {
        return status(MCG_INVALID_SHAPE, "The shape contains no closed solid.");
    }
    Bnd_Box bounds;
    for (int index = 1; index <= solids.Extent(); ++index) {
        GProp_GProps volume;
        BRepGProp::VolumeProperties(solids(index), volume, true);
        if (!std::isfinite(volume.Mass()) || volume.Mass() <= 0) {
            return status(MCG_INVALID_SHAPE, "A solid has no finite positive volume.");
        }
        result.volume += volume.Mass();
        BRepBndLib::AddOptimal(solids(index), bounds, false, false);
    }
    if (!std::isfinite(result.volume) || bounds.IsVoid() || bounds.IsOpen()) {
        return status(MCG_INVALID_SHAPE, "The shape has unbounded properties.");
    }
    result.solidCount = static_cast<size_t>(solids.Extent());
    result.minimum = point(bounds.CornerMin());
    result.maximum = point(bounds.CornerMax());
    return inEnvelope(result.minimum) && inEnvelope(result.maximum)
        ? status() : status(MCG_INVALID_SHAPE, "The shape exceeds the modeling envelope.");
}

MCGStatus publish(TopoDS_Shape shape, MCGShape **out) {
    MCGProperties result{};
    auto check = properties(shape, result);
    if (check.code == MCG_OK) {
        *out = new MCGShape{std::move(shape)};
    }
    return check;
}

bool appendFace(MCGMesh &mesh, const TopoDS_Face &face, uint32_t key) {
    TopLoc_Location location;
    const auto &triangles = BRep_Tool::Triangulation(face, location);
    if (triangles.IsNull() || triangles->NbTriangles() == 0) {
        return false;
    }
    BRepLib_ToolTriangulatedShape::ComputeNormals(face, triangles);
    const auto firstVertex = mesh.vertices.size();
    if (static_cast<size_t>(triangles->NbNodes()) > std::numeric_limits<uint32_t>::max() - firstVertex) {
        return false;
    }
    const gp_Trsf transform = location.Transformation();
    const bool reversed = face.Orientation() == TopAbs_REVERSED;
    for (int index = 1; index <= triangles->NbNodes(); ++index) {
        const gp_Pnt p = triangles->Node(index).Transformed(transform);
        gp_Dir n = triangles->Normal(index).Transformed(transform);
        if (reversed) {
            n.Reverse();
        }
        if (!inEnvelope(point(p))) {
            return false;
        }
        mesh.vertices.push_back({
            static_cast<float>(p.X()), static_cast<float>(p.Y()), static_cast<float>(p.Z()),
            static_cast<float>(n.X()), static_cast<float>(n.Y()), static_cast<float>(n.Z())
        });
    }
    for (int index = 1; index <= triangles->NbTriangles(); ++index) {
        int a, b, c;
        triangles->Triangle(index).Get(a, b, c);
        if (reversed != transform.IsNegative()) {
            std::swap(b, c);
        }
        for (int vertex : {a, b, c}) {
            mesh.indices.push_back(static_cast<uint32_t>(firstVertex + vertex - 1));
        }
        mesh.faceKeys.push_back(key);
    }
    return true;
}

bool appendEdge(MCGMesh &mesh, const TopoDS_Edge &edge, uint32_t key, double linear) {
    if (BRep_Tool::Degenerated(edge)) {
        return true;
    }
    BRepAdaptor_Curve curve(edge);
    GCPnts_QuasiUniformDeflection samples(curve, linear);
    if (!samples.IsDone() || samples.NbPoints() < 2) {
        return false;
    }
    const size_t first = mesh.edgePoints.size();
    for (int index = 1; index <= samples.NbPoints(); ++index) {
        auto vertex = point(samples.Value(index));
        if (!inEnvelope(vertex)) {
            return false;
        }
        mesh.edgePoints.push_back(vertex);
    }
    mesh.edges.push_back({first, mesh.edgePoints.size() - first, key});
    return true;
}

occ::handle<TDocStd_Document> exchangeDocument() {
    occ::handle<TDocStd_Document> document = new TDocStd_Document("BinXCAF");
    XCAFDoc_DocumentTool::Set(document->Main());
    return document;
}
}

MCGStatus mcg_configure_resources(const char *directory) {
    if (!directory || !*directory) {
        return status(MCG_INVALID_INPUT, "The bundled OCCT resources could not be configured.");
    }
    return guarded([&] {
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
    if (!out) { return status(MCG_INVALID_INPUT, "A shape output is required."); }
    *out = nullptr;
    if (!dimension(width) || !dimension(depth) || !dimension(height)) {
        return status(MCG_INVALID_INPUT, "Box dimensions must be between 0.001 and 100,000 mm.");
    }
    return guarded([&] { return publish(BRepPrimAPI_MakeBox(width, depth, height).Shape(), out); });
}

MCGStatus mcg_properties(const MCGShape *shape, MCGProperties *out) {
    if (!shape || !out) { return status(MCG_INVALID_INPUT, "A shape and property output are required."); }
    return guarded([&] {
        MCGProperties result{};
        const auto check = properties(shape->solid, result);
        if (check.code == MCG_OK) { *out = result; }
        return check;
    });
}

MCGStatus mcg_tessellate(const MCGShape *shape, double linear, double angular, MCGMesh **out) {
    if (!out) { return status(MCG_INVALID_INPUT, "A mesh output is required."); }
    *out = nullptr;
    if (!shape || !std::isfinite(linear) || linear <= 0 || !std::isfinite(angular) || angular <= 0) {
        return status(MCG_INVALID_INPUT, "A shape and positive meshing tolerances are required.");
    }
    return guarded([&] {
        // OCCT stores triangulations on the shape. Mesh a private topological copy.
        BRepBuilderAPI_Copy copy(shape->solid, true, false);
        BRepMesh_IncrementalMesh mesher(copy.Shape(), linear, false, angular, false);
        if (!mesher.IsDone()) { return status(MCG_KERNEL_ERROR, "OCCT could not tessellate the shape."); }
        auto mesh = std::make_unique<MCGMesh>();
        ShapeMap faces;
        TopExp::MapShapes(shape->solid, TopAbs_FACE, faces);
        for (int index = 1; index <= faces.Extent(); ++index) {
            if (!appendFace(*mesh, TopoDS::Face(copy.ModifiedShape(faces(index))), static_cast<uint32_t>(index))) {
                return status(MCG_KERNEL_ERROR, "A face could not be converted to display triangles.");
            }
        }
        ShapeMap edges;
        TopExp::MapShapes(shape->solid, TopAbs_EDGE, edges);
        for (int index = 1; index <= edges.Extent(); ++index) {
            if (!appendEdge(*mesh, TopoDS::Edge(edges(index)), static_cast<uint32_t>(index), linear)) {
                return status(MCG_KERNEL_ERROR, "An edge could not be sampled.");
            }
        }
        *out = mesh.release();
        return status();
    });
}

MCGMeshView mcg_mesh_view(const MCGMesh *mesh) {
    return mesh ? MCGMeshView{
        mesh->vertices.data(), mesh->vertices.size(), mesh->indices.data(), mesh->indices.size(),
        mesh->faceKeys.data(), mesh->edgePoints.data(), mesh->edgePoints.size(),
        mesh->edges.data(), mesh->edges.size()
    } : MCGMeshView{};
}

void mcg_release_mesh(MCGMesh *mesh) { delete mesh; }

MCGStatus mcg_encode_brep(const MCGShape *shape, MCGBytes **out) {
    if (!out) { return status(MCG_INVALID_INPUT, "A byte output is required."); }
    *out = nullptr;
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

MCGStatus mcg_decode_brep(const uint8_t *data, size_t count, MCGShape **out) {
    if (!out) { return status(MCG_INVALID_INPUT, "A shape output is required."); }
    *out = nullptr;
    if (!data || count == 0 || count > 256 * 1024 * 1024) {
        return status(MCG_INVALID_INPUT, "B-rep payload must be between 1 byte and 256 MiB.");
    }
    return guarded([&] {
        std::istringstream stream(std::string(reinterpret_cast<const char *>(data), count));
        TopoDS_Shape shape;
        BRep_Builder builder;
        BRepTools::Read(shape, stream, builder);
        return publish(std::move(shape), out);
    });
}

MCGStatus mcg_write_step(const MCGShape *shape, const char *path) {
    if (!shape || !path || !*path) { return status(MCG_INVALID_INPUT, "A shape and STEP path are required."); }
    return guarded([&] {
        const auto document = exchangeDocument();
        const auto tool = XCAFDoc_DocumentTool::ShapeTool(document->Main());
        TDataStd_Name::Set(tool->AddShape(shape->solid, false), "MacCad solid");
        XCAFDoc_DocumentTool::SetLengthUnit(document, 0.001);
        DESTEP_Parameters parameters;
        parameters.WriteSchema = DESTEP_Parameters::WriteMode_StepSchema_AP242DIS;
        STEPCAFControl_Writer writer;
        if (!writer.Transfer(document, parameters)) {
            return status(MCG_FILE_ERROR, "OCCT could not transfer the solid to STEP.");
        }
        std::ofstream output(path, std::ios::binary);
        if (!output || writer.WriteStream(output) != IFSelect_RetDone) {
            return status(MCG_FILE_ERROR, "OCCT could not write the STEP file.");
        }
        output.close();
        return output ? status() : status(MCG_FILE_ERROR, "The STEP file could not be closed.");
    });
}

MCGStatus mcg_read_step(const uint8_t *data, size_t count, MCGShape **out) {
    if (!out) { return status(MCG_INVALID_INPUT, "A shape output is required."); }
    *out = nullptr;
    if (!data || count == 0 || count > 250 * 1024 * 1024) {
        return status(MCG_INVALID_INPUT, "STEP input must be between 1 byte and 250 MiB.");
    }
    return guarded([&] {
        std::istringstream stream(std::string(reinterpret_cast<const char *>(data), count));
        STEPCAFControl_Reader reader;
        if (reader.ReadStream("input.step", stream) != IFSelect_RetDone) {
            return status(MCG_FILE_ERROR, "OCCT could not read the STEP file.");
        }
        // This first exchange path opens one self-contained document.
        STEPConstruct_ExternRefs references(reader.Reader().WS());
        references.LoadExternRefs();
        if (references.NbExternRefs() != 0) {
            return status(MCG_FILE_ERROR, "This build requires a self-contained STEP file.");
        }
        const auto document = exchangeDocument();
        XCAFDoc_DocumentTool::SetLengthUnit(document, 0.001);
        if (!reader.Transfer(document)) {
            return status(MCG_FILE_ERROR, "OCCT could not transfer the STEP geometry.");
        }
        NCollection_Sequence<TDF_Label> roots;
        XCAFDoc_DocumentTool::ShapeTool(document->Main())->GetFreeShapes(roots);
        if (roots.Length() == 1) {
            return publish(XCAFDoc_ShapeTool::GetShape(roots.Value(1)), out);
        }
        TopoDS_Compound combined;
        BRep_Builder builder;
        builder.MakeCompound(combined);
        for (int index = 1; index <= roots.Length(); ++index) {
            auto shape = XCAFDoc_ShapeTool::GetShape(roots.Value(index));
            if (!shape.IsNull()) { builder.Add(combined, shape); }
        }
        return publish(std::move(combined), out);
    });
}

void mcg_release_shape(MCGShape *shape) { delete shape; }
