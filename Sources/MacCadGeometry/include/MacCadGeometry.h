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

typedef enum {
    MCG_OK = 0,
    MCG_INVALID_INPUT = 1,
    MCG_INVALID_SHAPE = 2,
    MCG_FILE_ERROR = 3,
    MCG_KERNEL_ERROR = 4
} MCGCode;

typedef struct {
    MCGCode code;
    char message[256];
} MCGStatus;

typedef struct { double x, y, z; } MCGPoint;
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
void mcg_release_shape(MCGShape *shape);

#ifdef __cplusplus
}
#endif
#endif
