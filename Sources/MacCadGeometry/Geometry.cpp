#include "GeometryInternal.h"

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
#include <StepBasic_DocumentFile.hxx>
#include <Standard_Failure.hxx>
#include <Standard_Version.hxx>
#include <TDataStd_Name.hxx>
#include <TDF_Label.hxx>
#include <TDF_Tool.hxx>
#include <TopoDS_Iterator.hxx>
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

struct MCGMesh {
    std::vector<MCGVertex> vertices;
    std::vector<uint32_t> indices;
    std::vector<uint32_t> faceKeys;
    std::vector<MCGPoint> edgePoints;
    std::vector<MCGEdge> edges;
    std::vector<MCGPoint> corners;
};
struct MCGBytes { std::string data; };

struct MCGImport {
    struct Item {
        std::unique_ptr<MCGShape> shape;
        std::string name, partKey, path;
        std::optional<Quantity_ColorRGBA> color;
        size_t slot;
    };
    std::vector<Item> items;
    std::vector<std::string> skipped;
    std::string unit = "mm";
    double scale = 1;
};

namespace maccad {
MCGStatus status(MCGCode code, const char *message) {
    MCGStatus result{};
    result.code = code;
    std::snprintf(result.message, sizeof(result.message), "%s", message ? message : "Kernel failure");
    return result;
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

using namespace maccad;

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
            // The copy history identifies each face but can normalize its orientation.
            // Winding comes from the face as it occurs in the original solid's shell.
            const auto &source = faces(index);
            const auto face = TopoDS::Face(copy.ModifiedShape(source).Oriented(source.Orientation()));
            if (!appendFace(*mesh, face, static_cast<uint32_t>(index))) {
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
        ShapeMap corners;
        TopExp::MapShapes(shape->solid, TopAbs_VERTEX, corners);
        for (int index = 1; index <= corners.Extent(); ++index) {
            const auto corner = point(BRep_Tool::Pnt(TopoDS::Vertex(corners(index))));
            if (!inEnvelope(corner)) { return status(MCG_INVALID_SHAPE, "A vertex exceeds the modeling envelope."); }
            mesh->corners.push_back(corner);
        }
        *out = mesh.release();
        return status();
    });
}

MCGMeshView mcg_mesh_view(const MCGMesh *mesh) {
    return mesh ? MCGMeshView{
        mesh->vertices.data(), mesh->vertices.size(), mesh->indices.data(), mesh->indices.size(),
        mesh->faceKeys.data(), mesh->edgePoints.data(), mesh->edgePoints.size(),
        mesh->edges.data(), mesh->edges.size(), mesh->corners.data(), mesh->corners.size()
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
        MCGShape *decoded = nullptr;
        const auto result = publish(std::move(shape), &decoded);
        if (result.code != MCG_OK) { return result; }
        std::unique_ptr<MCGShape> owned(decoded);
        tagImportedShape(*owned, data, count);
        *out = owned.release();
        return status();
    });
}

MCGStatus mcg_write_step(const MCGShape *shape, const char *path) {
    const MCGExportItem item{shape, "MacCad solid", 0, 0, 0, 1, 0};
    return mcg_export_step(&item, 1, path);
}

MCGStatus mcg_export_step(const MCGExportItem *items, size_t count, const char *path) {
    if (!items || !count || !path || !*path) { return status(MCG_INVALID_INPUT, "Select at least one solid and a STEP path."); }
    return guarded([&] {
        const auto document = exchangeDocument();
        const auto tool = XCAFDoc_DocumentTool::ShapeTool(document->Main());
        const auto colors = XCAFDoc_DocumentTool::ColorTool(document->Main());
        for (size_t index = 0; index < count; ++index) {
            const auto &item = items[index];
            if (!item.shape || !item.name) { return status(MCG_INVALID_INPUT, "An export body is missing."); }
            const auto label = tool->NewShape();
            tool->SetShape(label, item.shape->solid);
            TDataStd_Name::Set(label, TCollection_ExtendedString(item.name, true));
            if (item.hasColor) {
                colors->SetColor(label, Quantity_ColorRGBA(static_cast<float>(item.r), static_cast<float>(item.g),
                                                          static_cast<float>(item.b), static_cast<float>(item.a)),
                                 XCAFDoc_ColorSurf);
            }
        }
        XCAFDoc_DocumentTool::SetLengthUnit(document, 0.001);
        DESTEP_Parameters parameters;
        parameters.WriteSchema = DESTEP_Parameters::WriteMode_StepSchema_AP242DIS;
        STEPCAFControl_Writer writer;
        if (!writer.Transfer(document, parameters)) {
            return status(MCG_FILE_ERROR, "OCCT could not transfer the solids to STEP.");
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

namespace {
std::string labelEntry(const TDF_Label &label) {
    TCollection_AsciiString entry;
    TDF_Tool::Entry(label, entry);
    return entry.ToCString();
}

std::string labelName(const TDF_Label &label) {
    occ::handle<TDataStd_Name> attribute;
    if (!label.FindAttribute(TDataStd_Name::GetID(), attribute)) { return {}; }
    const auto &name = attribute->Get();
    std::string result(name.LengthOfCString() + 1, '\0');
    char *buffer = result.data();
    result.resize(name.ToUTF8CString(buffer));
    if (result.rfind("=>", 0) == 0) { return {}; }
    return result;
}

using Color = std::optional<Quantity_ColorRGBA>;
Color labelColor(const occ::handle<XCAFDoc_ColorTool> &tool, const TDF_Label &label) {
    Quantity_ColorRGBA color;
    for (const auto kind : {XCAFDoc_ColorSurf, XCAFDoc_ColorGen}) {
        if (tool->GetColor(label, kind, color)) { return color; }
    }
    return std::nullopt;
}

void collectSolids(const TopoDS_Shape &shape, const std::string &name, const std::string &partKey,
                   const std::string &path, const Color &color, size_t &slot, MCGImport &result, int depth) {
    if (depth > 64 || result.items.size() + result.skipped.size() >= 10000) {
        throw std::runtime_error("The STEP assembly exceeds the supported import limits.");
    }
    if (shape.IsNull()) {
        result.skipped.push_back(name + " (missing geometry)");
    } else if (shape.ShapeType() == TopAbs_SOLID) {
        const size_t current = slot++;
        MCGProperties measured{};
        try {
            if (properties(shape, measured).code == MCG_OK) {
                result.items.push_back({std::make_unique<MCGShape>(MCGShape{shape}), name, partKey, path, color, current});
                return;
            }
        } catch (const Standard_Failure &) {
            // A single invalid component should not prevent a partial import.
        }
        result.skipped.push_back(name + " (invalid solid)");
    } else if (shape.ShapeType() == TopAbs_COMPOUND || shape.ShapeType() == TopAbs_COMPSOLID) {
        TopoDS_Iterator child(shape);
        if (!child.More()) { result.skipped.push_back(name + " (empty shape)"); }
        for (; child.More(); child.Next()) {
            collectSolids(child.Value(), name, partKey, path, color, slot, result, depth + 1);
        }
    } else {
        result.skipped.push_back(name + " (unsupported geometry)");
    }
}

void walkAssembly(const TDF_Label &instance, const TopLoc_Location &parentLocation, const std::string &parentPath,
                  const Color &inherited, const occ::handle<XCAFDoc_ColorTool> &colors, MCGImport &result, int depth) {
    if (depth > 64 || result.items.size() + result.skipped.size() >= 10000) {
        throw std::runtime_error("The STEP assembly exceeds the supported import limits.");
    }
    const auto entry = labelEntry(instance);
    const auto path = parentPath.empty() ? entry : parentPath + "/" + entry;
    TDF_Label definition;
    const bool reference = XCAFDoc_ShapeTool::GetReferredShape(instance, definition);
    if (!reference) { definition = instance; }
    auto name = labelName(instance);
    if (name.empty()) { name = labelName(definition); }
    const auto local = XCAFDoc_ShapeTool::GetLocation(instance);
    const auto location = parentLocation * local;
    const auto transform = location.Transformation();
    for (int row = 1; row <= 3; ++row) {
        for (int col = 1; col <= 4; ++col) {
            if (!std::isfinite(transform.Value(row, col))) {
                result.skipped.push_back(name + " (nonfinite placement)");
                return;
            }
        }
    }
    auto color = labelColor(colors, instance);
    if (!color) { color = labelColor(colors, definition); }
    if (!color) { color = inherited; }
    NCollection_Sequence<TDF_Label> members;
    if (XCAFDoc_ShapeTool::GetComponents(definition, members) && !members.IsEmpty()) {
        for (const auto &member : members) { walkAssembly(member, location, path, color, colors, result, depth + 1); }
        return;
    }
    auto shape = XCAFDoc_ShapeTool::GetShape(instance);
    if (!shape.IsNull()) {
        shape.Move(parentLocation);
        Quantity_ColorRGBA placedColor;
        if (colors->GetInstanceColor(shape, XCAFDoc_ColorSurf, placedColor)
            || colors->GetInstanceColor(shape, XCAFDoc_ColorGen, placedColor)) {
            color = placedColor;
        }
    }
    size_t slot = 0;
    collectSolids(shape, name, labelEntry(definition), path, color, slot, result, 0);
}

void readSourceUnit(STEPControl_Reader &reader, MCGImport &result) {
    NCollection_Sequence<TCollection_AsciiString> lengths, angles, solidAngles;
    reader.FileUnits(lengths, angles, solidAngles);
    if (lengths.IsEmpty()) { throw std::runtime_error("STEP source length units could not be resolved."); }
    auto unit = std::string(lengths.First().ToCString());
    std::transform(unit.begin(), unit.end(), unit.begin(), [](unsigned char c) { return std::tolower(c); });
    if (unit == "inch" || unit == "inches") { result.unit = "in"; result.scale = 25.4; }
    else if (unit == "foot" || unit == "feet") { result.unit = "ft"; result.scale = 304.8; }
    else if (unit.find("centimet") == 0) { result.unit = "cm"; result.scale = 10; }
    else if (unit.find("micromet") == 0) { result.unit = "µm"; result.scale = 0.001; }
    else if (unit == "metre" || unit == "meter") { result.unit = "m"; result.scale = 1000; }
    else if (unit != "mm" && unit.find("millimet") != 0) {
        throw std::runtime_error("The STEP source length unit is not supported.");
    }
}
}

MCGStatus mcg_import_step(const uint8_t *data, size_t count, MCGImport **out) {
    if (!out) { return status(MCG_INVALID_INPUT, "An import output is required."); }
    *out = nullptr;
    if (!data || !count || count > 250 * 1024 * 1024) {
        return status(MCG_INVALID_INPUT, "STEP input must be between 1 byte and 250 MiB.");
    }
    return guarded([&] {
        std::istringstream stream(std::string(reinterpret_cast<const char *>(data), count));
        STEPCAFControl_Reader reader;
        if (reader.ReadStream("input.step", stream) != IFSelect_RetDone) {
            return status(MCG_FILE_ERROR, "OCCT could not read the STEP file.");
        }
        auto result = std::make_unique<MCGImport>();
        STEPConstruct_ExternRefs references(reader.Reader().WS());
        references.LoadExternRefs();
        for (int index = 1; index <= references.NbExternRefs(); ++index) {
            const char *name = references.FileName(index);
            result->skipped.push_back(std::string(name && *name ? name : "External reference") + " (external reference)");
            // OCCT follows external filenames during XDE transfer. Clear those
            // fields before transfer so only embedded geometry is considered.
            const auto file = references.DocFile(index);
            if (!file.IsNull()) {
                const auto id = file->Id();
                const auto alias = file->Name();
                if (!id.IsNull()) { id->Clear(); }
                if (!alias.IsNull()) { alias->Clear(); }
            }
        }
        STEPConstruct_ExternRefs remaining(reader.Reader().WS());
        remaining.LoadExternRefs();
        for (int index = 1; index <= remaining.NbExternRefs(); ++index) {
            const char *name = remaining.FileName(index);
            if (name && *name) { return status(MCG_FILE_ERROR, "The STEP input contains external files that cannot be isolated."); }
        }
        readSourceUnit(reader.ChangeReader(), *result);
        const auto document = exchangeDocument();
        XCAFDoc_DocumentTool::SetLengthUnit(document, 0.001);
        if (!reader.Transfer(document)) {
            return status(MCG_FILE_ERROR, "OCCT could not transfer the STEP geometry.");
        }
        NCollection_Sequence<TDF_Label> roots;
        const auto colors = XCAFDoc_DocumentTool::ColorTool(document->Main());
        XCAFDoc_DocumentTool::ShapeTool(document->Main())->GetFreeShapes(roots);
        for (const auto &root : roots) { walkAssembly(root, {}, {}, {}, colors, *result, 0); }
        if (result->items.empty()) { return status(MCG_INVALID_SHAPE, "The STEP file contains no supported closed solids."); }
        *out = result.release();
        return status();
    });
}

size_t mcg_import_count(const MCGImport *result) { return result ? result->items.size() : 0; }
size_t mcg_import_skip_count(const MCGImport *result) { return result ? result->skipped.size() : 0; }
const char *mcg_import_skip(const MCGImport *result, size_t index) {
    return result && index < result->skipped.size() ? result->skipped[index].c_str() : nullptr;
}
MCGImportInfo mcg_import_info(const MCGImport *result, size_t index) {
    if (!result || index >= result->items.size()) { return {}; }
    const auto &item = result->items[index];
    MCGImportInfo info{item.name.c_str(), item.partKey.c_str(), item.path.c_str(), result->unit.c_str(),
                       item.slot, result->scale};
    if (item.color) {
        const auto &rgb = item.color->GetRGB();
        info.r = rgb.Red();
        info.g = rgb.Green();
        info.b = rgb.Blue();
        info.a = 1; // XCHG-02 normalizes imported uniform colors to opaque.
        info.hasColor = 1;
    }
    return info;
}
MCGShape *mcg_import_take(MCGImport *result, size_t index) {
    return result && index < result->items.size() ? result->items[index].shape.release() : nullptr;
}
void mcg_release_import(MCGImport *result) { delete result; }

void mcg_release_shape(MCGShape *shape) { delete shape; }
