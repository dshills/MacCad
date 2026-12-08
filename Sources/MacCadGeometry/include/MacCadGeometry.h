#ifndef MACCAD_GEOMETRY_H
#define MACCAD_GEOMETRY_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct MCGShape MCGShape;
typedef struct MCGMesh MCGMesh;
typedef struct MCGBytes MCGBytes;
typedef struct MCGSolids MCGSolids;
typedef struct MCGImport MCGImport;

typedef enum {
    MCG_OK = 0,
    MCG_INVALID_INPUT = 1,
    MCG_INVALID_SHAPE = 2,
    MCG_FILE_ERROR = 3,
    MCG_KERNEL_ERROR = 4,
    MCG_REFERENCE_ERROR = 5
} MCGCode;

typedef struct {
    MCGCode code;
    char message[256];
} MCGStatus;

typedef struct { double x, y, z; } MCGPoint;
typedef struct { MCGPoint origin, x, y; } MCGFrame;
typedef struct { MCGPoint origin, normal; } MCGPlane;
typedef struct { double x, y; } MCGPoint2;
typedef enum { MCG_LINE, MCG_CIRCLE, MCG_ARC } MCGCurveKind;
typedef struct {
    char entity[37];
    MCGCurveKind kind;
    MCGPoint2 start, end, center;
    double radius, startAngle, sweep;
} MCGCurve;
typedef enum { MCG_FACE, MCG_EDGE, MCG_VERTEX } MCGSubshape;
typedef struct {
    size_t solidCount;
    double volume;
    MCGPoint minimum, maximum;
} MCGProperties;

typedef struct { float x, y, z, nx, ny, nz; } MCGVertex;
typedef struct {
    size_t first, count;
    uint32_t key;
} MCGEdge;
typedef struct {
    const MCGVertex *vertices;
    size_t vertexCount;
    const uint32_t *indices;
    size_t indexCount;
    const uint32_t *faceKeys;
    const MCGPoint *edgePoints;
    size_t edgePointCount;
    const MCGEdge *edges;
    size_t edgeCount;
    const MCGPoint *corners;
    size_t cornerCount;
} MCGMeshView;
typedef struct {
    const uint8_t *data;
    size_t count;
} MCGByteView;

/* All calls, including release, use the same serial geometry worker.
 * Passing a handle borrows it for that call. Successful output handles
 * transfer one ownership to the caller. Views borrow from their owner. */
MCGStatus mcg_configure_resources(const char *directory);
const char *mcg_version(void);
MCGStatus mcg_make_box(double width, double depth, double height, MCGShape **out);
MCGStatus mcg_extrude(const MCGCurve *curves, size_t count, MCGFrame frame, double start,
                      double distance, MCGSolids **out);
MCGStatus mcg_revolve(const MCGCurve *curves, size_t count, MCGFrame frame, MCGPoint2 a, MCGPoint2 b,
                     double angle, MCGSolids **out);
size_t mcg_solid_count(const MCGSolids *solids);
MCGShape *mcg_take_solid(MCGSolids *solids, size_t index);
void mcg_release_solids(MCGSolids *solids);
const char *mcg_body_key(const MCGShape *shape);
const char *mcg_subshape_key(const MCGShape *shape, MCGSubshape type, uint32_t ordinal);
MCGStatus mcg_face_plane(const MCGShape *shape, const char *key, MCGPlane *out);
MCGStatus mcg_cut(const MCGShape *target, const MCGShape *const *tools, size_t count, MCGShape **out);
MCGStatus mcg_fillet(const MCGShape *target, const char *const *edges, size_t count, double radius, MCGShape **out);
MCGStatus mcg_join(const MCGShape *target, const MCGShape *const *tools, size_t count, MCGShape **out);
MCGStatus mcg_chamfer(const MCGShape *target, const char *const *edges, size_t count, double distance, MCGShape **out);
MCGStatus mcg_transform(const MCGShape *target, MCGPoint rotation, MCGPoint translation, MCGShape **out);
MCGStatus mcg_measure(const MCGShape *shape, MCGSubshape kind, const char *key, double *value, MCGPoint *position);
MCGStatus mcg_properties(const MCGShape *shape, MCGProperties *out);
MCGStatus mcg_tessellate(const MCGShape *shape, double linear, double angular, MCGMesh **out);
MCGMeshView mcg_mesh_view(const MCGMesh *mesh);
void mcg_release_mesh(MCGMesh *mesh);
MCGStatus mcg_encode_brep(const MCGShape *shape, MCGBytes **out);
MCGByteView mcg_byte_view(const MCGBytes *bytes);
void mcg_release_bytes(MCGBytes *bytes);
MCGStatus mcg_decode_brep(const uint8_t *data, size_t count, MCGShape **out);
MCGStatus mcg_write_step(const MCGShape *shape, const char *path);
MCGStatus mcg_read_step(const uint8_t *data, size_t count, MCGShape **out);
typedef struct {
    const char *name, *partKey, *instancePath, *unit;
    size_t slot;
    double scale, r, g, b, a;
    int hasColor;
} MCGImportInfo;
typedef struct {
    const MCGShape *shape;
    const char *name;
    double r, g, b, a;
    int hasColor;
} MCGExportItem;
MCGStatus mcg_import_step(const uint8_t *data, size_t count, MCGImport **out);
size_t mcg_import_count(const MCGImport *result);
size_t mcg_import_skip_count(const MCGImport *result);
const char *mcg_import_skip(const MCGImport *result, size_t index);
MCGImportInfo mcg_import_info(const MCGImport *result, size_t index);
MCGShape *mcg_import_take(MCGImport *result, size_t index);
void mcg_release_import(MCGImport *result);
MCGStatus mcg_export_step(const MCGExportItem *items, size_t count, const char *path);
void mcg_release_shape(MCGShape *shape);

#ifdef __cplusplus
}
#endif
#endif
