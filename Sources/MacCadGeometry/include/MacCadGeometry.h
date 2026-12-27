#ifndef MACCAD_GEOMETRY_H
#define MACCAD_GEOMETRY_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct MCGShape MCGShape;
typedef struct MCGMesh MCGMesh;
typedef struct MCGDrawing MCGDrawing;
typedef struct MCGDrawingMesh MCGDrawingMesh;
typedef struct MCGSTLMesh MCGSTLMesh;
typedef struct MCGBytes MCGBytes;
typedef struct MCGSolids MCGSolids;
typedef struct MCGImport MCGImport;
typedef int32_t (*MCGShouldCancel)(const void *context);

typedef enum {
    MCG_OK = 0,
    MCG_INVALID_INPUT = 1,
    MCG_INVALID_SHAPE = 2,
    MCG_FILE_ERROR = 3,
    MCG_KERNEL_ERROR = 4,
    MCG_REFERENCE_ERROR = 5,
    MCG_MISSING_INPUT = 6,
    MCG_UNSUPPORTED_TOPOLOGY = 7,
    MCG_EMPTY_RESULT = 8,
    MCG_MULTIPLE_RESULTS = 9,
    MCG_NO_MATERIAL_EFFECT = 10,
    MCG_MESH_BUDGET_EXCEEDED = 11,
    MCG_CANCELLED = 12
} MCGCode;

typedef enum {
    MCG_INPUT_NONE, MCG_INPUT_PROFILE, MCG_INPUT_AXIS, MCG_INPUT_TARGET,
    MCG_INPUT_TOOL, MCG_INPUT_EDGES, MCG_INPUT_SUPPORT, MCG_INPUT_AMOUNT, MCG_INPUT_PATH, MCG_INPUT_FACES,
    MCG_INPUT_FLOOR_THICKNESS, MCG_INPUT_CHAMFER_ANGLE, MCG_INPUT_FILLET_END_RADIUS, MCG_INPUT_DRILL_POINT_ANGLE,
    MCG_INPUT_HOLE_END_FACE, MCG_INPUT_THREAD_DIAMETER, MCG_INPUT_THREAD_PITCH, MCG_INPUT_THREAD_LENGTH,
    MCG_INPUT_EXTRUDE_DRAFT_ANGLE, MCG_INPUT_THREAD_START_OFFSET,
    MCG_INPUT_FILLET_MIDDLE_RADIUS, MCG_INPUT_FILLET_MIDDLE_PERCENT, MCG_INPUT_OUTWARD_THICKNESS
} MCGInputRole;

typedef struct {
    MCGCode code;
    MCGInputRole input;
    size_t inputNumber; /* One-based position within the input role, or zero if unspecified. */
    char message[256];
    char sketchEntities[4][37];
} MCGStatus;

typedef struct { double x, y, z; } MCGPoint;
typedef struct { double x, y, z, w; } MCGQuaternion;
typedef struct { MCGPoint origin, x, y; } MCGFrame;
typedef struct { MCGPoint origin, normal; } MCGPlane;
typedef struct { double x, y; } MCGPoint2;
typedef enum { MCG_LINE, MCG_CIRCLE, MCG_ARC, MCG_SPLINE } MCGCurveKind;
typedef struct {
    char entity[37];
    MCGCurveKind kind;
    MCGPoint2 start, end, center;
    double radius, startAngle, sweep;
    MCGPoint2 control1, control2;
} MCGCurve;
typedef enum { MCG_FACE, MCG_EDGE, MCG_VERTEX } MCGSubshape;
typedef struct {
    size_t solidCount;
    double volume;
    MCGPoint minimum, maximum;
} MCGProperties;

typedef struct {
    double volume, surfaceArea;
    MCGPoint centroid;
    // Centroidal moments along world axes and signed tensor entries XY, XZ, YZ.
    MCGPoint inertiaDiagonal, inertiaOffDiagonal;
} MCGMassProperties;

typedef struct {
    double x, y, z;
    float nx, ny, nz;
} MCGVertex;
// Display classification only. The edge key and polyline remain available in every role.
typedef enum { MCG_EDGE_FEATURE = 0, MCG_EDGE_TANGENT, MCG_EDGE_SEAM } MCGEdgeRole;
typedef struct {
    size_t first, count;
    uint32_t key;
    MCGEdgeRole role;
    size_t firstDisplayIndex, displayIndexCount;
    int32_t isStraight, isCircular, isSpline;
} MCGEdge;
typedef struct {
    uint32_t key;
    MCGPoint center, normal;
    double radius;
} MCGCircularEdge;
typedef struct {
    MCGPoint origin;
    // Vertex positions, edge points, and corners are relative to origin.
    const MCGVertex *vertices;
    size_t vertexCount;
    const uint32_t *indices;
    size_t indexCount;
    const uint32_t *faceKeys;
    const uint32_t *planarFaceKeys;
    size_t planarFaceCount;
    const uint32_t *cylindricalFaceKeys;
    size_t cylindricalFaceCount;
    const uint32_t *conicalFaceKeys;
    size_t conicalFaceCount;
    const uint32_t *toroidalFaceKeys;
    size_t toroidalFaceCount;
    const uint32_t *sphericalFaceKeys;
    size_t sphericalFaceCount;
    const uint32_t *freeformFaceKeys;
    size_t freeformFaceCount;
    const uint32_t *filletFaceKeys;
    size_t filletFaceCount;
    const uint32_t *chamferFaceKeys;
    size_t chamferFaceCount;
    const uint32_t *taperWallFaceKeys;
    size_t taperWallFaceCount;
    const MCGPoint *edgePoints;
    size_t edgePointCount;
    const MCGEdge *edges;
    size_t edgeCount;
    const MCGPoint *corners;
    size_t cornerCount;
    // Circular edge centers are relative to the same mesh origin.
    const MCGCircularEdge *circularEdges;
    size_t circularEdgeCount;
    // One role per corner, or NULL if all corners are feature corners.
    const MCGEdgeRole *cornerRoles;
    // Display polylines index into vertices. Edge points remain the pick approximation.
    const uint32_t *edgeDisplayIndices;
    size_t edgeDisplayIndexCount;
} MCGMeshView;
typedef struct {
    const uint8_t *data;
    size_t count;
} MCGByteView;

/* Configuration, published shapes and release use the serial geometry worker.
 * A joined batch may construct and mesh independent new solids on private
 * lanes. No lane borrows any input handle or shares its unpublished output.
 * Passing a handle borrows it for that call. Successful output handles
 * transfer one ownership to the caller. Views borrow from their owner. */
MCGStatus mcg_configure_resources(const char *directory);
const char *mcg_version(void);
MCGStatus mcg_make_box(double width, double depth, double height, MCGShape **out);
// A temporary cutter may extend past the modeling envelope. Publish only the Boolean result.
typedef enum { MCG_SWEEP_NEW_BODY, MCG_SWEEP_JOIN, MCG_SWEEP_CUT, MCG_SWEEP_THROUGH_CUT } MCGSweepMode;
MCGStatus mcg_extrude(const MCGCurve *curves, size_t count, MCGFrame frame, double start,
                      double distance, MCGSweepMode mode, MCGSolids **out);
// Tooth profile in XY with an optional concentric bore or outer rim.
// Signed turn about +Z in radians to the far end or, for a herringbone
// gear, to the midpoint before returning to zero.
MCGStatus mcg_helical_gear(const MCGCurve *curves, size_t count, double width, double twist, int herringbone,
                           const char *startKey, const char *endKey, MCGShape **out);
// End scale below one cuts a pitch cone. One sweeps a multi-turn worm.
MCGStatus mcg_cross_axis_gear(const MCGCurve *curves, size_t count, double width, double twist, double endScale,
                              const char *startKey, const char *endKey, MCGShape **out);
// Ordered XY rack outline starting with the bottom and right end. Teeth
// shift in X to the far end or the herringbone midpoint. The backing is fixed.
MCGStatus mcg_helical_rack(const MCGCurve *curves, size_t count, double width, double shift, int herringbone,
                           const char *startKey, const char *endKey, MCGShape **out);
MCGStatus mcg_extrude_tapered(const MCGCurve *curves, size_t count, MCGFrame frame, double start,
                              double distance, double draftAngle, MCGSweepMode mode, MCGSolids **out);
MCGStatus mcg_extrude_to_plane(const MCGCurve *curves, size_t count, MCGFrame frame, MCGPlane end,
                               double direction, MCGSweepMode mode, MCGSolids **out);
// Proves the analytic profile's footprint lies within the original trimmed planar face.
// The projection follows the sweep axis independently of the signed travel or end offset.
MCGStatus mcg_verify_extrusion_face_coverage(const MCGCurve *curves, size_t count, MCGFrame frame,
                                             const MCGShape *endShape, const char *faceKey, double direction);
typedef struct { MCGFrame frame; const char *id; size_t count; } MCGLoftSection;
// One signed turn per span, in radians about the first section's normal.
// Aligned spans return zero. An ambiguous match returns exactly +/-pi/sides.
MCGStatus mcg_regular_loft_turns(const MCGCurve *curves, size_t curveCount, const MCGLoftSection *sections,
                                 size_t sectionCount, double *turns, size_t turnCount);
// The common side count for aligned regular polygon and circle transitions, otherwise zero.
size_t mcg_polygon_circle_loft_sides(const MCGCurve *curves, size_t curveCount, const MCGLoftSection *sections,
                                     size_t sectionCount);
MCGStatus mcg_loft(const MCGCurve *curves, size_t curveCount, const MCGLoftSection *sections,
                   size_t sectionCount, const char *seed, MCGShape **out);
MCGStatus mcg_loft_guides(const MCGCurve *curves, size_t curveCount, const MCGLoftSection *sections,
                          size_t sectionCount, const MCGCurve *guides, size_t guideCount, MCGFrame frame,
                          double thickness, const char *seed, MCGShape **out);
MCGStatus mcg_loft_hollow(const MCGCurve *curves, size_t curveCount, const MCGLoftSection *sections,
                          size_t sectionCount, double wallThickness, const char *seed, MCGShape **out);
// Both thicknesses are in mm. Use zeros for a solid sweep. For a hollow sweep,
// outwardThickness is the portion of wallThickness outside the sketched section.
MCGStatus mcg_sweep(MCGCurve section, MCGFrame sectionFrame, MCGFrame pathFrame, const MCGCurve *path,
                    size_t pathCount, double wallThickness, double outwardThickness, const char *seed, MCGShape **out);
MCGStatus mcg_sweep_polygon(const MCGCurve *section, size_t sectionCount, MCGFrame sectionFrame, MCGFrame pathFrame,
                            const MCGCurve *path, size_t pathCount, double wallThickness, double outwardThickness,
                            const char *seed, MCGShape **out);
MCGStatus mcg_sweep_rectangle(const MCGCurve *section, size_t sectionCount, MCGFrame sectionFrame, MCGFrame pathFrame,
                              const MCGCurve *path, size_t pathCount, double wallThickness, double outwardThickness,
                              const char *seed, MCGShape **out);
MCGStatus mcg_sweep_rounded_rectangle(const MCGCurve *section, size_t sectionCount, MCGFrame sectionFrame, MCGFrame pathFrame,
                                      const MCGCurve *path, size_t pathCount, double wallThickness, double outwardThickness,
                                      const char *seed, MCGShape **out);
// Apply a swept tool to stock while preserving its uniquely determined subshape references.
MCGStatus mcg_apply_sweep(const MCGShape *target, const MCGShape *tool, MCGSweepMode mode, MCGShape **out);
MCGStatus mcg_revolve(const MCGCurve *curves, size_t count, MCGFrame frame, MCGPoint2 a, MCGPoint2 b,
                      double angle, MCGSweepMode mode, MCGSolids **out);
typedef enum { MCG_HOLE_STANDARD, MCG_HOLE_COUNTERBORE, MCG_HOLE_COUNTERSINK } MCGHoleEntrance;
typedef struct {
    MCGPoint2 center;
    double diameter, length, entranceDiameter, entranceDepth;
    MCGHoleEntrance entrance;
} MCGHoleTool;
MCGStatus mcg_make_hole_tool(MCGFrame frame, MCGHoleTool hole, const char *seed, MCGShape **out);
/* Point depth extends past the full-diameter cylinder length. */
MCGStatus mcg_make_pointed_hole_tool(MCGFrame frame, MCGHoleTool hole, double pointDepth,
                                    const char *seed, MCGShape **out);
/* Z=0 is the underside of the head. Length is measured to the shaft tip along -Z. */
MCGStatus mcg_make_socket_head_fastener(double diameter, double length, double headDiameter, double headHeight,
                                        double acrossFlats, double socketDepth, const char *seed, MCGShape **out);
typedef struct {
    int32_t isInternal;
    double stockDiameter, availableLength;
    MCGPoint startCenter, inward;
} MCGThreadSupport;
/* Advanced threads use the finite groove and lead-in. A zero pilot diameter selects custom stock fitting. */
typedef struct {
    double nominalDiameter, pitch, length, startOffset, catalogPilotDiameter;
    int32_t leftHand, advanced;
} MCGThreadOptions;
MCGStatus mcg_thread_rims(const MCGShape *target, const char *wall, uint32_t *ordinals, size_t capacity, size_t *count);
MCGStatus mcg_thread_support(const MCGShape *target, const char *wall, const char *start, MCGThreadSupport *out);
MCGStatus mcg_thread(const MCGShape *target, const char *wall, const char *start, double nominalDiameter, double pitch,
                     double length, const char *seed, MCGShape **out);
MCGStatus mcg_thread_with_options(const MCGShape *target, const char *wall, const char *start, MCGThreadOptions options,
                                  const char *seed, MCGShouldCancel shouldCancel, const void *context, MCGShape **out);
/* Returns zero if no unique complete native rim matches the expected advanced entry. */
MCGStatus mcg_thread_entry_radius(const MCGShape *threaded, MCGPoint startCenter, MCGPoint inward, int32_t isInternal,
                                  double stockDiameter, MCGThreadOptions options, double *radius);
/* Construct hardware on +Z with its near end at Z=0. Matching nuts expect the canonical screw shape. */
/* The optional cancellation callback and its context are borrowed only for the call. */
/* wireDiameter is the section OD. Use zero wallThickness for solid wire. */
MCGStatus mcg_make_helical_coil_cancellable(double meanDiameter, double wireDiameter, double pitch, double turns,
                                           int32_t leftHand, double phase, double wallThickness, const char *seed,
                                           MCGShouldCancel shouldCancel, const void *context, MCGShape **out);
/* Rectangular section normal to a cylindrical helix. Width is radial. */
MCGStatus mcg_make_strip_coil_cancellable(double meanDiameter, double stripWidth, double stripThickness,
                                         double pitch, double turns, int32_t leftHand, double phase, const char *seed,
                                         MCGShouldCancel shouldCancel, const void *context, MCGShape **out);
/* The mean diameter varies linearly along the helix, preserving normal circular sections. */
MCGStatus mcg_make_conical_coil_cancellable(double meanDiameter, double endMeanDiameter, double wireDiameter,
                                           double pitch, double turns, int32_t leftHand, double phase,
                                           double wallThickness, const char *seed, MCGShouldCancel shouldCancel,
                                           const void *context, MCGShape **out);
/* Pitch is local axial advance per turn, interpolated independently of the mean diameter. */
MCGStatus mcg_make_progressive_coil_cancellable(double meanDiameter, double endMeanDiameter, double wireDiameter,
                                               double pitch, double endPitch, double turns, int32_t leftHand,
                                               double phase, double wallThickness, const char *seed,
                                               MCGShouldCancel shouldCancel, const void *context, MCGShape **out);
MCGStatus mcg_make_lead_screw_cancellable(double diameter, double pitch, double length, int32_t starts, int32_t leftHand,
                                         int32_t acme, const char *seed, MCGShouldCancel shouldCancel,
                                         const void *context, MCGShape **out);
MCGStatus mcg_make_matching_nut_cancellable(const MCGShape *screw, double diameter, double pitch, double screwLength,
                                           double nutLength, double radialClearance, int32_t starts, int32_t leftHand,
                                           int32_t acme, const char *seed, MCGShouldCancel shouldCancel,
                                           const void *context, MCGShape **out);
MCGStatus mcg_thread_region_unchanged_with_options(const MCGShape *stock, const MCGShape *threaded, const MCGShape *current,
                                                   const char *wall, const char *start, MCGThreadOptions options,
                                                   MCGQuaternion rotation, MCGPoint translation, int32_t *unchanged);
/* Compare actual solids in the same pose around the transformed start and axis of the authored thread. */
MCGStatus mcg_thread_region_unchanged_at_pose_with_options(const MCGShape *stock, const MCGShape *threaded, const MCGShape *current,
                                                           const char *wall, const char *start, MCGThreadOptions options,
                                                           MCGPoint startCenter, MCGPoint inward, double lengthScale,
                                                           const MCGShape *const *addedBodies, size_t addedBodyCount, int32_t *unchanged);
typedef enum {
    MCG_THREAD_INTERSECTION_INTERSECTS, MCG_THREAD_INTERSECTION_RETAINED, MCG_THREAD_INTERSECTION_DISCARDED
} MCGThreadIntersectionRelation;
/* Check coverage by every other operand or positive separation from the exact intersection result. */
MCGStatus mcg_thread_intersection_relation_with_options(const MCGShape *stock, const MCGShape *current,
                                                        const char *wall, const char *start, MCGThreadOptions options,
                                                        MCGPoint startCenter, MCGPoint inward, double lengthScale,
                                                        const MCGShape *const *otherOperands, size_t otherOperandCount,
                                                        MCGThreadIntersectionRelation *relation);
typedef enum { MCG_THREAD_SPLIT_INTERSECTS, MCG_THREAD_SPLIT_RETAINED, MCG_THREAD_SPLIT_DISCARDED } MCGThreadSplitRelation;
/* Classify the full verification envelope against the half-space pointed to by retainedNormal. */
MCGStatus mcg_thread_split_relation_with_options(const MCGShape *stock, const char *wall, const char *start,
                                                 MCGThreadOptions options, MCGPoint startCenter, MCGPoint inward,
                                                 double lengthScale, MCGPoint planeOrigin, MCGPoint retainedNormal,
                                                 MCGThreadSplitRelation *relation);
typedef struct { const char *start, *end; } MCGSweepCapKeys;
size_t mcg_solid_count(const MCGSolids *solids);
const char *mcg_profile_key(const MCGSolids *solids, size_t index);
MCGStatus mcg_take_solid(MCGSolids *solids, size_t index, MCGSweepCapKeys capKeys, MCGShape **out);
typedef struct {
    MCGPoint start, end, midpoint, exitPoint;
    int32_t hasBend;
} MCGRouteEdge;
MCGStatus mcg_routed_pipe(const MCGRouteEdge *legs, size_t count, double radius, double wall,
                          double length, const char *seed, MCGShape **out);
MCGSweepCapKeys mcg_sweep_cap_keys(const MCGShape *shape);
void mcg_release_solids(MCGSolids *solids);
const char *mcg_subshape_key(const MCGShape *shape, MCGSubshape type, uint32_t ordinal);
const char *mcg_face_lineage_key(const MCGShape *shape, const char *key);
const char *mcg_legacy_face_key(const MCGShape *shape, uint32_t ordinal, const char *current);
MCGStatus mcg_follow_face(const MCGShape *shape, const char *previousKey, const char **out);
/* Pass the unqualified copy position for a Body Pattern, or null for Mirror. */
MCGStatus mcg_follow_joined_copy_face(const MCGShape *joined, const MCGShape *copy, const char *previousKey,
                                      const char *featureKey, const char *patternPosition, const char **out);
typedef enum { MCG_HOLE_FACE_TRIM, MCG_HOLE_FACE_MOVE, MCG_HOLE_FACE_JOIN,
               MCG_HOLE_FACE_SCALE, MCG_HOLE_FACE_REFLECT, MCG_HOLE_FACE_SPLIT,
               MCG_HOLE_FACE_INTERSECTION, MCG_HOLE_FACE_UNION } MCGHoleFaceStepKind;
typedef struct {
    const MCGShape *solid;
    MCGHoleFaceStepKind kind;
    MCGQuaternion rotation;
    MCGPoint translation;
    double scale;
    MCGPoint pivot;
    MCGPlane mirror;
    MCGPlane split; /* Normal points into the retained side. */
} MCGHoleFaceStep;
/* Requires the same trimmed cavity faces, or exact face history after a move, uniform scale, or reflection.
 * Boolean Intersect and Union can also prove unmodified trims on their unique face descendants.
 * For joins, the authored tool checks whether new material enters the cavity.
 * An end plane trims that tool at every hole position. A zero tool length with
 * no end plane bounds the inspection by the original stock. */
MCGStatus mcg_hole_faces_unchanged(const MCGShape *stock, const MCGShape *drilled,
                                   const MCGPoint *centers, size_t centerCount, MCGPoint outward,
                                   MCGHoleTool tool, double pointDepth, const MCGPlane *endPlane, const MCGHoleFaceStep *steps,
                                   size_t count, int32_t *unchanged);
/* Verifies cavity witnesses associated with the selected positions of an authored pattern. */
MCGStatus mcg_hole_selected_faces_unchanged(const MCGShape *stock, const MCGShape *drilled,
                                            const MCGPoint *centers, size_t centerCount, MCGPoint outward,
                                            MCGHoleTool tool, double pointDepth, const MCGPlane *endPlane,
                                            const MCGHoleFaceStep *steps, size_t count, int32_t *unchanged);
/* One flag per center. Zero shaftLength requires a complete through shaft. */
MCGStatus mcg_authored_hole_shafts_proven(const MCGShape *stock, const MCGShape *drilled, const MCGShape *current,
                                         const MCGPoint *centers, MCGPoint outward, const MCGPoint *currentCenters,
                                         MCGPoint currentOutward, size_t count, double diameter, double seatDepth,
                                         double shaftLength, uint8_t *proven);
/* Writes centerCount flags for positions proved wholly outside a split or intersection result. */
MCGStatus mcg_hole_positions_discarded_by_clipping(const MCGShape *stock, const MCGPoint *centers, size_t centerCount,
                                                  MCGPoint outward, MCGHoleTool tool, double pointDepth,
                                                  const MCGPlane *endPlane, const MCGHoleFaceStep *steps,
                                                  size_t count, uint8_t *discarded);
const char *mcg_stable_subshape_key(const MCGShape *shape, MCGSubshape type, const char *key);
/* Returns an earlier unambiguous name for the same edge, when it differs. */
const char *mcg_legacy_edge_key(const MCGShape *shape, uint32_t ordinal, const char *current);
/* The alias names remain valid for the lifetime of the shape. */
typedef struct { const char *key; uint32_t ordinal; } MCGEdgeAlias;
size_t mcg_edge_alias_capacity(const MCGShape *shape);
MCGStatus mcg_edge_aliases(const MCGShape *shape, MCGEdgeAlias *aliases, size_t capacity, size_t *count);
/* Exact earlier face keys carried through rigid moves. Keys remain valid for the lifetime of the shape. */
typedef struct { const char *key; uint32_t ordinal; } MCGFaceAlias;
size_t mcg_rigid_face_alias_capacity(const MCGShape *shape);
MCGStatus mcg_rigid_face_aliases(const MCGShape *shape, MCGFaceAlias *aliases, size_t capacity, size_t *count);
MCGStatus mcg_face_plane(const MCGShape *shape, const char *key, uint32_t meshOrdinal, MCGPlane *out);
typedef enum {
    MCG_LASER_CAP_UNAVAILABLE, MCG_LASER_CAP_VERIFIED, MCG_LASER_CAP_REFERENCE,
    MCG_LASER_CAP_AXIS, MCG_LASER_CAP_STOCK_BOUNDS, MCG_LASER_CAP_REGION, MCG_LASER_CAP_VOLUME
} MCGLaserCapOutcome;
typedef struct { MCGLaserCapOutcome outcome; double thickness, occupiedArea; } MCGLaserCapProof;
/* Prove the current solid's opposing trim regions and nominal sheet volume along the given axis. */
MCGStatus mcg_laser_cap_evidence(const MCGShape *solid, const char *firstCap, const char *secondCap, MCGPoint axis,
                                 MCGShouldCancel shouldCancel, const void *context, MCGLaserCapProof *proof);
// Lists persistent straight boundary edges by their one-based mesh ordinals.
// Pass NULL and zero capacity to query the count before allocating the buffer.
MCGStatus mcg_face_hinge_edges(const MCGShape *shape, const char *faceKey,
                               uint32_t *ordinals, size_t capacity, size_t *count);
// Lists persistent edges of the planar face's closed outer wire, optionally including inner wires.
// Returns one-based mesh ordinals in order. Pass NULL and zero capacity to query the count.
MCGStatus mcg_face_boundary_edges(const MCGShape *shape, const char *faceKey, int32_t outerOnly,
                                  uint32_t *ordinals, size_t capacity, size_t *count);
// Lists every edge of the planar face's closed outer and inner wires in mesh order.
// Requires a persistent reference for every edge. Pass NULL and zero capacity to query the count.
MCGStatus mcg_projection_boundary_edges(const MCGShape *shape, const char *faceKey,
                                        uint32_t *ordinals, size_t capacity, size_t *count);
// Endpoints follow the edge's traversal on the oriented face.
MCGStatus mcg_face_hinge(const MCGShape *shape, const char *faceKey, const char *edgeKey,
                         MCGPoint *start, MCGPoint *end, MCGPoint *normal);
MCGStatus mcg_planar_face_contains(const MCGShape *shape, const char *key, uint32_t meshOrdinal,
                                   MCGPoint location, int32_t *contains);
MCGStatus mcg_closest_point_on_planar_face(const MCGShape *shape, const char *key, MCGPoint location, MCGPoint *out);
MCGStatus mcg_shell(const MCGShape *target, const char *openingKey, MCGFrame sourceFrame,
                    double thickness, const char *seed, MCGShape **out);
MCGStatus mcg_shell_with_floor(const MCGShape *target, const char *openingKey, MCGFrame sourceFrame,
                               double wallThickness, double floorThickness, const char *seed, MCGShape **out);
typedef struct {
    uint32_t ordinal; /* One-based mesh face ordinal with a persistent face key. */
    MCGPoint normal; /* Outward unit normal in model coordinates. */
    double area; /* Square millimeters. */
    double depth; /* Perpendicular distance to the opposite cap, in millimeters. */
} MCGShellOpening;
// Pass NULL and zero capacity to query the number of eligible openings.
MCGStatus mcg_shell_face_options(const MCGShape *target, MCGShellOpening *openings, size_t capacity, size_t *count);
// Zero openings explicitly requests a sealed shell with one interior cavity.
MCGStatus mcg_shell_offset_faces(const MCGShape *target, const char *const *openingKeys, size_t count,
                                 double thickness, int32_t outward, const char *seed, MCGShape **out);
// Wall keys select retained planes, cylinders, cones or tori with independent normal offsets.
MCGStatus mcg_shell_with_walls(const MCGShape *target, const char *const *openingKeys, size_t count,
                               double thickness, int32_t outward, int32_t rounded, const char *const *walls,
                               const double *wallThicknesses, size_t wallCount, const char *seed, MCGShape **out);
// With rounded joins, convex outer corners follow an arc of radius thickness.
MCGStatus mcg_shell_with_join(const MCGShape *target, const char *const *openingKeys, size_t count,
                              double thickness, int32_t outward, int32_t rounded, const char *seed, MCGShape **out);
typedef enum { MCG_THICKEN_INWARD, MCG_THICKEN_OUTWARD, MCG_THICKEN_SYMMETRIC, MCG_THICKEN_TWO_SIDED } MCGThickenDirection;
// In two-sided mode thickness measures inward, outwardThickness measures outward.
// Otherwise thickness is the total wall thickness and outwardThickness is zero.
MCGStatus mcg_thicken_face(const MCGShape *target, const char *faceKey, double thickness,
                           MCGThickenDirection direction, double outwardThickness, const char *seed, MCGShape **out);
MCGStatus mcg_shell_from_face(const MCGShape *target, const char *openingKey, double wallThickness,
                              double floorThickness, int32_t independentFloor, const char *seed, MCGShape **out);
// Pass NULL and zero capacity to query the number of selectable wall ordinals.
MCGStatus mcg_draft_wall_faces(const MCGShape *target, const char *neutralKey,
                               uint32_t *ordinals, size_t capacity, size_t *count);
MCGStatus mcg_size_cylinder(const MCGShape *target, const char *key, double diameter, const char *seed, MCGShape **out);
MCGStatus mcg_curvature_blend(const MCGShape *target, const char *first, const char *second,
                              double setback, double secondSetback, double endScale, const char *seed, MCGShape **out);
MCGStatus mcg_corner_ribs(const MCGShape *target, const char *baseKey, const char *wallKey, double reach,
                          double rise, double thickness, uint32_t count, const char *seed, MCGShape **out);
MCGStatus mcg_face_blend(const MCGShape *target, const char *first, const char *second, double radius, MCGShape **out);
MCGStatus mcg_full_round(const MCGShape *target, const char *cap, const char *side, const char *seed, MCGShape **out);
MCGStatus mcg_tilt_face(const MCGShape *target, const char *key, double angle, double heading, double pivotOffset,
                        const char *seed, MCGShape **out);
MCGStatus mcg_connected_bore_faces(const MCGShape *target, const char *key,
                                   uint32_t *ordinals, size_t capacity, size_t *count);
// Copies includes the seed position. A nonzero sweep in radians selects a polar array.
MCGStatus mcg_bore_layout(const MCGShape *target, const char *const *keys, size_t count,
                          MCGPoint offset, uint32_t copies, MCGPoint pitch, MCGPoint pivot, double sweep,
                          const char *seed, MCGShape **out);
MCGStatus mcg_remove_faces(const MCGShape *target, const char *const *keys, size_t count, MCGShape **out);
MCGStatus mcg_replace_face(const MCGShape *target, const char *key, const MCGShape *reference, const char *planeKey,
                           double offset, const char *seed, MCGShape **out);
MCGStatus mcg_local_face(const MCGShape *target, const char *key, double distance, int heal,
                         const char *seed, MCGShape **out);
MCGStatus mcg_spatial_loft(const MCGPoint *points, size_t count, size_t stride, int32_t circular,
                           double boreWall, int32_t ruled, const char *seed, MCGShape **out);
// Nonperiodic NURBS in component millimeters. U columns of V controls.
// Coordinates and positive weights are interleaved x,y,z,w. Knots are expanded.
typedef struct {
    int32_t columns, rows, degreeU, degreeV;
    const double *xyzw, *knotsU, *knotsV;
    double u0,u1,v0,v1;
} MCGNurbs;
typedef struct { MCGPoint position, u, v, uu, uv, vv; } MCGDifferential;
// Optional bounded cutter splits the supporting face. Keep the connected region
// containing the interior (keepU,keepV) point. Pointers are borrowed for one call.
typedef struct {
    MCGNurbs base;
    const MCGNurbs *cutter;
    double keepU, keepV;
} MCGTrimmedNurbs;
#include "Sculpt.h"
MCGStatus mcg_sew_faces(const MCGShape *const *faces, size_t count, const char *seed, MCGShape **result);
MCGStatus mcg_nurbs_solid(MCGTrimmedNurbs cage, double distance, const char *seed, MCGShape **result);
MCGStatus mcg_nurbs_sample(MCGNurbs cage, const double *uv, size_t count, MCGDifferential *samples);
MCGStatus mcg_nurbs_project(MCGTrimmedNurbs cage, const MCGPoint *points, size_t count, double *uv);
MCGStatus mcg_nurbs_section(MCGTrimmedNurbs first, MCGTrimmedNurbs second, int32_t steps, MCGPoint *points, int32_t capacity, int32_t *count);
MCGStatus mcg_surface_design(const MCGPoint *net, const MCGPoint *rear, size_t count, size_t columns, const char *seed, MCGShape **result);
// Placement on a round or tapered wall. Zero reference projects automatic,
// +X, +Y or +Z into its normal plane. Angles in degrees.
typedef struct {
    int32_t zeroReference, reverseAxis, normalDepth, copies;
    int32_t rows, stagger;
    double rowStep, rowPhase, rowRotation, pitchDegrees;
    uint64_t omitted[2]; // Bit i suppresses cell i+1, in row-major order.
    int32_t majorEvery; // Zero for an ordinary pattern.
    double minorRatio;
} MCGWrapLayout;
MCGStatus mcg_wrap(const MCGShape *target, const char *key, const MCGPoint2 *points, size_t pointCount,
                   const uint32_t *lengths, size_t loopCount, double angle, double offset, double rotation,
                   double depth, MCGWrapLayout layout, const char *seed, MCGShape **out);
MCGStatus mcg_parting_draft(const MCGShape *target, const char *neutralKey, const char *const *wallKeys,
                           size_t count, double angle, double partingDepth, const char *seed, MCGShape **out);
MCGStatus mcg_draft_faces(const MCGShape *target, const char *neutralKey, const char *const *wallKeys,
                         size_t count, double angle, const char *seed, MCGShape **out);
MCGStatus mcg_cut(const MCGShape *target, const MCGShape *const *tools, size_t count, MCGShape **out);
// Keeps every solid left by the cut, unlike mcg_cut.
MCGStatus mcg_cut_lumps(const MCGShape *target, const MCGShape *tool, MCGSolids **out);
// Exact split into cells followed by material selection and internal seam removal.
typedef enum { MCG_CELL_UNION, MCG_CELL_CUT, MCG_CELL_INTERSECT } MCGCellOperation;
MCGStatus mcg_boolean_cells(const MCGShape *target, const MCGShape *const *tools,
                            size_t count, MCGCellOperation operation, MCGShape **out);
MCGStatus mcg_intersect_many(const MCGShape *target, const MCGShape *const *tools, size_t count, MCGShape **out);
typedef struct {
    uint32_t columns, rows;
    MCGPoint columnStep, rowStep;
} MCGCutGrid;
MCGStatus mcg_cut_grid(const MCGShape *target, const MCGShape *const *tools,
                       size_t count, MCGCutGrid grid, MCGShape **out);
// Omitted positions are zero-based grid addresses in row-major order. The seed remains active.
MCGStatus mcg_cut_grid_omitting(const MCGShape *target, const MCGShape *const *tools, size_t count,
                                MCGCutGrid grid, const uint32_t *omissions, size_t omissionCount, MCGShape **out);
MCGStatus mcg_join_grid(const MCGShape *target, const MCGShape *const *tools,
                       size_t count, MCGCutGrid grid, MCGShape **out);
typedef struct {
    uint32_t positions;
    MCGPoint center, normal;
    double sweep;
    MCGPoint2 sketchCenter;
    MCGFrame sketchFrame;
} MCGCutCircle;
// Measures each stock against the union of the cutters, in stock order.
// A contact or volume below Cut's material-removal tolerance returns zero.
// Pass at most one pattern. A failed or canceled proof publishes no volumes.
MCGStatus mcg_profile_cut_overlap_volumes(const MCGShape *const *targets, size_t targetCount,
                                         const MCGShape *const *tools, size_t toolCount,
                                         const MCGCutGrid *grid, const MCGCutCircle *circle,
                                         MCGShouldCancel shouldCancel, const void *context, double *volumes);
// Joins 1 to 64 ordered stocks and the swept profiles into one valid solid.
// The first stock supplies the body key. Inputs are borrowed. The measured
// addition is relative to the exact stock union and both outputs are atomic.
MCGStatus mcg_join_profile_stocks(const MCGShape *const *stocks, size_t stockCount,
                                 const MCGShape *const *tools, size_t toolCount,
                                 const MCGCutGrid *grid, const MCGCutCircle *circle,
                                 MCGShouldCancel shouldCancel, const void *context,
                                 MCGShape **out, double *addedVolume);
typedef struct { MCGQuaternion rotation; MCGPoint translation; } MCGFeatureRepeatPlacement;
// Repeats one resolved sweep or Hole tool on ordered stock. Position zero is
// the identity and participates only in overlap checks. On success outputs
// contains one owned solid per stock and hits contains stockCount ×
// placementCount row-major flags. Failure or cancellation publishes neither.
MCGStatus mcg_repeat_feature(const MCGShape *const *stocks, size_t stockCount, const MCGShape *seed,
                             const MCGFeatureRepeatPlacement *placements, size_t placementCount, MCGSweepMode mode,
                             const char *featureKey, MCGShouldCancel shouldCancel, const void *context,
                             MCGShape **outputs, uint8_t *hits);
MCGStatus mcg_cut_circle(const MCGShape *target, const MCGShape *const *tools,
                         size_t count, MCGCutCircle circle, MCGShape **out);
// Omitted positions are zero-based positions in sweep order. The seed remains active.
MCGStatus mcg_cut_circle_omitting(const MCGShape *target, const MCGShape *const *tools, size_t count,
                                  MCGCutCircle circle, const uint32_t *omissions, size_t omissionCount, MCGShape **out);
MCGStatus mcg_join_circle(const MCGShape *target, const MCGShape *const *tools,
                         size_t count, MCGCutCircle circle, MCGShape **out);
MCGStatus mcg_extrude_grid_to_plane(const MCGShape *target, const MCGCurve *curves, size_t count, MCGFrame frame,
                                    MCGPlane end, double direction, MCGSweepMode mode, MCGCutGrid grid, MCGShape **out);
MCGStatus mcg_extrude_circle_to_plane(const MCGShape *target, const MCGCurve *curves, size_t count, MCGFrame frame,
                                      MCGPlane end, double direction, MCGSweepMode mode, MCGCutCircle circle, MCGShape **out);
// Hole tools travel along the inward frame normal. Length is supplied by the end plane.
MCGStatus mcg_cut_hole_to_plane(const MCGShape *target, MCGFrame frame, MCGHoleTool hole, MCGPlane end,
                                const char *seed, MCGShape **out);
MCGStatus mcg_cut_hole_grid_to_plane(const MCGShape *target, MCGFrame frame, MCGHoleTool hole, MCGPlane end,
                                     const char *seed, MCGCutGrid grid, const uint32_t *omissions,
                                     size_t omissionCount, MCGShape **out);
MCGStatus mcg_cut_hole_circle_to_plane(const MCGShape *target, MCGFrame frame, MCGHoleTool hole, MCGPlane end,
                                       const char *seed, MCGCutCircle circle, int32_t coincident,
                                       const uint32_t *omissions, size_t omissionCount, MCGShape **out);
typedef struct {
    MCGPoint offset;
    const char *key;
} MCGHolePlacement;
// Offsets are relative to the cutter origin and parallel to the entry plane. The
// first offset is zero. Each position has a distinct, persistent sketch-curve key.
MCGStatus mcg_cut_hole_layout(const MCGShape *target, const MCGShape *tool,
                             const MCGHolePlacement *placements, size_t count, MCGShape **out);
// Cuts 1 to 64 ordered stocks with a common Hole layout. Each distinct center
// must overlap some original stock; each stock must lose measurable material.
// On success, outputs has one owned solid per stock and hits is a row-major
// targetCount × placementCount array of 0/1 flags. Failure publishes neither.
MCGStatus mcg_cut_grouped_hole(const MCGShape *const *targets, size_t targetCount, const MCGShape *tool,
                              const MCGHolePlacement *placements, size_t placementCount,
                              int32_t preserveSeedKey, MCGShouldCancel shouldCancel, const void *context,
                              MCGShape **outputs, uint8_t *hits);
// Writes one flag per candidate stock with proved measurable Hole overlap.
MCGStatus mcg_capture_grouped_hole_targets(const MCGShape *const *targets, size_t targetCount, const MCGShape *tool,
                                          const MCGHolePlacement *placements, size_t placementCount,
                                          MCGShouldCancel shouldCancel, const void *context, uint8_t *captured);
MCGStatus mcg_cut_hole_layout_to_plane(const MCGShape *target, MCGFrame frame, MCGHoleTool hole, MCGPlane end,
                                      const char *seed, const MCGHolePlacement *placements, size_t count, MCGShape **out);
// The caller has established that the Hole's rotation axis is exactly its shaft axis.
MCGStatus mcg_cut_coincident_hole(const MCGShape *target, const MCGShape *tool,
                                  uint32_t positions, MCGShape **out);
typedef enum {
    MCG_CUT_POSITION_UNCLASSIFIED, MCG_CUT_POSITION_NO_STOCK, MCG_CUT_POSITION_COINCIDENT, MCG_CUT_POSITION_OMITTED
} MCGCutPositionEffect;
typedef struct {
    const MCGCutPositionEffect *positions;
    size_t count;
} MCGCutPatternDiagnostics;
// Position order includes the seed. The view is valid for the lifetime of the shape.
MCGCutPatternDiagnostics mcg_cut_pattern_diagnostics(const MCGShape *shape);
// On an incomplete explicit contour, missingKeys may receive owned, nul-separated provenance
// keys. A missing or ambiguous member leaves the output null. Release the bytes with mcg_release_bytes.
MCGStatus mcg_fillet(const MCGShape *target, const char *const *edges, size_t count, double radius,
                     int32_t explicitTangentEdges, MCGShape **out, MCGBytes **missingKeys);
typedef struct { const char *key; MCGPoint point; } MCGFilletEndpoint;
// Endpoint keys borrow storage from the input shape.
// Endpoints bound the full open tangent chain. The edge count output is optional.
MCGStatus mcg_variable_fillet_contour(const MCGShape *target, const char *edge,
                                     MCGFilletEndpoint *start, MCGFilletEndpoint *end, size_t *edgeCount);
// Setback is arc length from the common vertex to the full arm radius.
typedef struct { double radius, setback; } MCGCornerArm;
MCGStatus mcg_corner_fillet(const MCGShape *target, const char *const *edges, size_t count, double radius,
                            const MCGCornerArm *arms, MCGShape **out);
typedef struct { double radius; double percent; } MCGFilletStation;
// Zero to eight interior radii at strictly increasing percentages (1...99)
// of the full tangent chain from startVertex. Zero stations gives a linear taper.
MCGStatus mcg_variable_fillet_with_stations(const MCGShape *target, const char *edge,
                                          const char *startVertex, const char *endVertex,
                                          double startRadius, double endRadius,
                                          const MCGFilletStation *stations, size_t count, MCGShape **out);
MCGStatus mcg_join(const MCGShape *target, const MCGShape *const *tools, size_t count, MCGShape **out);
typedef struct { const MCGShape *shape; const char *key; } MCGBodyCopy;
// Join 1 to 99 keyed copies and their source as one solid, including face contact.
MCGStatus mcg_join_body_copies(const MCGShape *source, const MCGBodyCopy *copies, size_t count, MCGShape **out);
MCGStatus mcg_chamfer(const MCGShape *target, const char *const *edges, size_t count, double distance,
                      int32_t explicitTangentEdges, MCGShape **out, MCGBytes **missingKeys);
// Pass NULL and zero capacity to query how many persistent planar faces
// border every selected edge.
MCGStatus mcg_chamfer_reference_faces(const MCGShape *target, const char *const *edges, size_t edgeCount,
                                      uint32_t *ordinals, size_t capacity, size_t *count);
// distance is measured on referenceFace. Every member of a tangent contour
// must be explicitly selected and border the same reference face.
MCGStatus mcg_chamfer_two_distances(const MCGShape *target, const char *const *edges, size_t count,
                                    const char *referenceFace, double distance, double otherDistance,
                                    MCGShape **out, MCGBytes **missingKeys);
// The setback is measured on referenceFace. The bevel angle to that face is in radians.
MCGStatus mcg_chamfer_distance_angle(const MCGShape *target, const char *const *edges, size_t count,
                                    const char *referenceFace, double distance, double angle,
                                    MCGShape **out, MCGBytes **missingKeys);
MCGStatus mcg_transform(const MCGShape *target, MCGPoint rotation, MCGPoint translation, MCGShape **out);
// Only reuse display topology when every face, edge and vertex retained its ordinal.
// Columns are the exact world-space basis used for the solid, including cardinal turns.
typedef struct {
    MCGProperties properties;
    MCGPoint x, y, z, translation;
    int32_t sameOrdinals;
} MCGRigidInstance;
MCGStatus mcg_transform_instance(const MCGShape *target, MCGPoint rotation, MCGPoint translation,
                                 MCGRigidInstance *instance, MCGShape **out);
MCGStatus mcg_transform_quaternion_instance(const MCGShape *target, MCGQuaternion rotation, MCGPoint translation,
                                            MCGRigidInstance *instance, MCGShape **out);
MCGStatus mcg_rotate_about_instance(const MCGShape *target, MCGPoint origin, MCGPoint normal, double angle,
                                    MCGRigidInstance *instance, MCGShape **out);
// Temporary location for solid interference queries. No feature history or display mesh.
MCGStatus mcg_interference_pose(const MCGShape *target, MCGPoint rotation, MCGPoint translation, MCGPoint pivot,
                                MCGProperties *measured, MCGShape **out);
// Applies world X/Y/Z rotations about pivot, then translation. Returns the actual affine placement.
MCGStatus mcg_transform_with_pivot(const MCGShape *target, MCGPoint rotation, MCGPoint translation, MCGPoint pivot,
                                   MCGQuaternion *resolvedRotation, MCGPoint *resolvedTranslation, MCGShape **out);
MCGStatus mcg_transform_quaternion(const MCGShape *target, MCGQuaternion rotation, MCGPoint translation, MCGShape **out);
// Scale uniformly about a world point and retain exact mapped subshapes.
MCGStatus mcg_scale_body(const MCGShape *target, double factor, MCGPoint pivot, MCGShape **out);
// Rotate by a signed angle in radians around the directed world axis through origin.
MCGStatus mcg_rotate_about(const MCGShape *target, MCGPoint origin, MCGPoint normal, double angle, MCGShape **out);
MCGStatus mcg_reflect(const MCGShape *target, MCGPoint origin, MCGPoint normal, MCGShape **out);
// Fuse the reflection to the source at a shared face or through solid overlap.
// The feature seed distinguishes mirrored subshape ancestry from the source.
// Optionally return the reflection used in the fuse, with its original motion history.
// Both outputs are caller-owned on success and null on failure.
MCGStatus mcg_reflect_join_with_copy(const MCGShape *target, MCGPoint origin, MCGPoint normal, const char *seed,
                                    MCGShape **out, MCGShape **reflectedCopy);
// Split one solid by a plane, with the outputs ordered along the supplied normal.
// The feature seed distinguishes new face references in successive splits.
// Both output handles are owned by the caller on success and null on failure.
MCGStatus mcg_split_body(const MCGShape *target, MCGPoint origin, MCGPoint normal, const char *seed,
                         MCGShape **negative, MCGShape **positive);
typedef struct {
    double distance, overlapVolume;
    MCGPoint first, second;
} MCGClearance;
// Distances are in millimeters and volumes are in cubic millimeters. Witness points
// are returned in operand order for a gap or contact. Release a returned overlap shape.
MCGStatus mcg_clearance(const MCGShape *first, const MCGShape *second,
                        MCGClearance *out, MCGShape **overlap);
// Material present in source and absent from other. Zero, one or many solids.
// Release the returned region if non-null. No editable topology is produced.
MCGStatus mcg_material_difference(const MCGShape *source, const MCGShape *other,
                                  MCGProperties *out, MCGShape **region);
// One pair of minimum/maximum points per disconnected solid in a difference.
// pointCount must equal twice the reported solid count.
MCGStatus mcg_material_region_bounds(const MCGShape *region, MCGPoint *points, size_t pointCount);
// A fraction of zero means the closest approach is already covered by an endpoint.
// A negative fraction indicates an unsupported pair.
MCGStatus mcg_pin_slide_station(const MCGShape *moving, const MCGShape *fixed, MCGPoint travel, double *fraction);
MCGStatus mcg_pin_orbit_station(const MCGShape *moving, const MCGShape *fixed, MCGPoint origin, MCGPoint direction,
                                double radians, double *fraction);
// Signed separation of two extrusions along a common axis. Negative means
// their axial spans intersect. Unsupported shapes leave the output at -infinity.
MCGStatus mcg_prism_axial_gap(const MCGShape *first, const MCGShape *second, MCGPoint direction, double *gap);
// Returns (axial distance, radius) vertices in the spindle frame.
MCGStatus mcg_turning_section(const MCGShape *shape, MCGFrame *frame, MCGPoint2 *points, size_t capacity, size_t *count);
MCGStatus mcg_rotation_invariant(const MCGShape *shape, MCGPoint origin, MCGPoint direction, int32_t *invariant);
// Conservative distances to the hinge axis. A negative maximum means unsupported geometry.
MCGStatus mcg_hinge_radii(const MCGShape *shape, MCGPoint origin, MCGPoint direction,
                          double *minimum, double *maximum);
MCGStatus mcg_slider_envelope(const MCGShape *moving, MCGPoint travel, MCGShape **out);
// Predicate for swept-volume blocking. No volume or intersection mesh is produced.
MCGStatus mcg_has_overlap(const MCGShape *first, const MCGShape *second, int32_t *overlaps);
// Returns shared solid volume in cubic millimeters. A warning or failed proof is an error.
MCGStatus mcg_overlap_volume(const MCGShape *first, const MCGShape *second, double *volume);
typedef struct { MCGStatus status; double volume; } MCGOverlapResult;
// Consecutive pairs of solids, one result per pair in input order.
MCGStatus mcg_overlap_batch(const MCGShape *const *pairs, size_t count, MCGOverlapResult *results,
                            MCGShouldCancel cancel, const void *context);
// Printing checks use exact native shared volume and clearance without creating display geometry.
MCGStatus mcg_stl_shell_relation(const MCGShape *first, const MCGShape *second, MCGShouldCancel shouldCancel,
                                 const void *context, double *distance, double *volume);
// Export-only union. Disconnected output solids remain separate within the result.
MCGStatus mcg_union_for_stl(const MCGShape *const *bodies, size_t count, MCGShouldCancel shouldCancel,
                            const void *context, MCGShape **out);
// A mesh ordinal addresses the subshape in the mesh of this exact shape handle.
// Persistent feature references use provenance keys.
MCGStatus mcg_measure(const MCGShape *shape, MCGSubshape kind, const char *key, uint32_t meshOrdinal,
                      double *value, MCGPoint *position);
// Returns the trimmed area centroid and the planar face's solid-oriented normal.
MCGStatus mcg_planar_face_centroid(const MCGShape *shape, const char *key, MCGPlane *out);
typedef struct {
    double distance;
    MCGPoint first, second;
} MCGFaceDistance;
// Measures the trimmed faces. The witnesses are world points in operand order.
// Distinct occurrences can share the same face when they have the same placement.
MCGStatus mcg_face_distance(const MCGShape *first, const char *firstKey, uint32_t firstOrdinal,
                            const MCGShape *second, const char *secondKey, uint32_t secondOrdinal,
                            int32_t distinctOccurrences, MCGFaceDistance *out);
// Measures the finite edge trims. The witnesses are world points in operand order.
// Distinct occurrences can share the same edge when they have the same placement.
MCGStatus mcg_edge_distance(const MCGShape *first, const char *firstKey, uint32_t firstOrdinal,
                            const MCGShape *second, const char *secondKey, uint32_t secondOrdinal,
                            int32_t distinctOccurrences, MCGFaceDistance *out);
// Measures a finite edge trim against a trimmed face. World witnesses are edge then face.
MCGStatus mcg_edge_face_distance(const MCGShape *edgeBody, const char *edgeKey, uint32_t edgeOrdinal,
                                 const MCGShape *faceBody, const char *faceKey, uint32_t faceOrdinal,
                                 MCGFaceDistance *out);
// Measures a vertex against a trimmed face. World witnesses are vertex then face.
MCGStatus mcg_vertex_face_distance(const MCGShape *vertexBody, const char *vertexKey, uint32_t vertexOrdinal,
                                   const MCGShape *faceBody, const char *faceKey, uint32_t faceOrdinal,
                                   MCGFaceDistance *out);
// Measures a vertex against a finite edge trim. World witnesses are vertex then edge.
MCGStatus mcg_vertex_edge_distance(const MCGShape *vertexBody, const char *vertexKey, uint32_t vertexOrdinal,
                                   const MCGShape *edgeBody, const char *edgeKey, uint32_t edgeOrdinal,
                                   MCGFaceDistance *out);
// Measures the material from a point on a planar, cylindrical, conical, or toroidal face along the inward normal.
// The witnesses are the exact entry and first material exit, in world coordinates.
// Distance to the finite segment, including both endpoints.
MCGStatus mcg_segment_clearance(const MCGShape *shape, MCGPoint start, MCGPoint end, MCGFaceDistance *out);
// Material intervals along a finite line, measured in mm from start.
typedef struct { double entry, exit; } MCGLineSpan;
MCGStatus mcg_line_spans(const MCGShape *shape, MCGPoint start, MCGPoint end,
                         MCGLineSpan *spans, size_t capacity, size_t *count);
MCGStatus mcg_wall_thickness(const MCGShape *shape, const char *key, uint32_t meshOrdinal,
                             MCGPoint pickedPoint, MCGFaceDistance *out);
// Cell centers in surface parameters, u fastest. Negative = trimmed away, zero = unresolved.
typedef struct {
    uint32_t columns, rows, cylindrical;
    double width, height;
} MCGWallGrid;
MCGStatus mcg_wall_grid(const MCGShape *shape, const char *key, uint32_t meshOrdinal, uint32_t resolution,
                        MCGShouldCancel cancel, const void *context, MCGWallGrid *grid, MCGFaceDistance *cells, size_t capacity);
// Measures the supporting circle of an edge or the supporting cylinder of a face.
MCGStatus mcg_measure_diameter(const MCGShape *shape, MCGSubshape kind, const char *key, uint32_t meshOrdinal,
                               double *value);
// Returns the world-space center of the edge's supporting circle, including trimmed arcs.
MCGStatus mcg_edge_circle_center(const MCGShape *shape, const char *key, uint32_t meshOrdinal, MCGPoint *out);
// Returns the world-space center and supporting circle axis of a circular edge.
MCGStatus mcg_edge_circle_plane(const MCGShape *shape, const char *key, uint32_t meshOrdinal, MCGPlane *out);
/// Locates a complete circular rim and orients the seat using its adjoining planar stock face.
MCGStatus mcg_fastener_seat(const MCGShape *shape, const char *key, MCGPlane *out);
// Returns a unit vector along an analytic straight edge in world coordinates.
MCGStatus mcg_edge_line_direction(const MCGShape *shape, const char *key, uint32_t meshOrdinal, MCGPoint *out);
// Returns the exact trim endpoints in the edge's oriented traversal, in world coordinates.
MCGStatus mcg_edge_line_endpoints(const MCGShape *shape, const char *key, uint32_t meshOrdinal,
                                  MCGPoint *start, MCGPoint *end);
typedef struct {
    MCGCurveKind kind;
    MCGPoint start, end;
    MCGPoint center, normal, startDirection;
    double radius, sweep;
    MCGPoint control1, control2;
} MCGProjectedEdge;
// Reads world geometry for a straight edge, circular edge, or one polynomial spline span.
// Circle sweep and cubic spline poles follow the edge traversal.
MCGStatus mcg_edge_projection_geometry(const MCGShape *shape, const char *key, uint32_t meshOrdinal,
                                       MCGProjectedEdge *out);
MCGStatus mcg_rotated_bounds(const MCGShape *shape, MCGPoint pivot, MCGPoint axis, double radians,
                             MCGPoint *minimum, MCGPoint *maximum);
MCGStatus mcg_rotation_samples(const MCGShape *shape, MCGPoint pivot, MCGPoint axis, const double *angles,
                               size_t count, MCGPoint *minima, MCGPoint *maxima, MCGShouldCancel cancel, const void *context);
MCGStatus mcg_properties(const MCGShape *shape, MCGProperties *out);
/* Analytic candidates: 1 bore, 2 boss, 3 round, 4 taper, 5 recessed floor. */
typedef struct { uint32_t ordinal, kind; MCGPoint center, axis; double radius, depth, angle; } MCGRecognizedFace;
MCGStatus mcg_recognize_features(const MCGShape *shape, MCGRecognizedFace *out, size_t capacity, size_t *count);

MCGStatus mcg_surface_area(const MCGShape *shape, double *area);
MCGStatus mcg_mass_properties(const MCGShape *shape, MCGMassProperties *out);
MCGStatus mcg_study_moments(const MCGShape *shape, MCGMassProperties *out);
MCGStatus mcg_tessellate(const MCGShape *shape, double linear, double angular, MCGMesh **out);
// A positive triangle budget caps the packed display mesh. The optional thread-safe cancellation
// callback and its context are borrowed only for this call. Budget refusal or cancellation returns no output.
MCGStatus mcg_tessellate_with_budget(const MCGShape *shape, double linear, double angular,
                                     size_t maximumTriangleCount, MCGShouldCancel shouldCancel,
                                     const void *context, MCGMesh **out);
// Area moments about perpendicular centroidal axes u and v in mm^4.
// The signed off-diagonal tensor entry uv is -integral(x*y dA) in this frame.
typedef struct {
    MCGPoint u, v;
    double uu, vv, uv;
} MCGSectionMoments;

// Returns only planar intersection faces. A miss has zero area, zero perimeter and no mesh.
// Perimeter includes holes in mm. A negative perimeter indicates an unavailable boundary length.
// Centroid is the area-weighted center of material in world coordinates (mm) for a nonempty cut.
MCGStatus mcg_section_mesh(const MCGShape *shape, MCGPlane plane, double *area, double *perimeter, MCGPoint *centroid, MCGSectionMoments *moments, MCGMesh **out);
// Only the display mesh depends on linear deflection. Section measurements use the exact cut.
MCGStatus mcg_section_mesh_detailed(const MCGShape *shape, MCGPlane plane, double linear, double *area, double *perimeter, MCGPoint *centroid, MCGSectionMoments *moments, MCGMesh **out);
MCGMeshView mcg_mesh_view(const MCGMesh *mesh);
void mcg_release_mesh(MCGMesh *mesh);
typedef struct { size_t first, count; } MCGDrawingSpan;
typedef struct {
    MCGPoint center, normal, point;
    double radius;
} MCGDrawingCircularArc;
typedef struct {
    const MCGPoint2 *points;
    size_t pointCount;
    const MCGDrawingSpan *spans;
    size_t spanCount;
    const MCGDrawingCircularArc *visibleCircularArcs;
    size_t visibleCircularArcCount;
    const MCGPoint2 *hiddenPoints;
    size_t hiddenPointCount;
    const MCGDrawingSpan *hiddenSpans;
    size_t hiddenSpanCount;
    int32_t usesFacetedVisibility;
} MCGDrawingView;
typedef struct {
    MCGPoint start, end;
    int32_t visibleEndOn;
} MCGPocketFloorEdge;
typedef struct {
    MCGPoint entryCenter, floorCenter;
    MCGPocketFloorEdge floorEdges[4];
    int32_t found, intactEntry;
} MCGRectangularPocketWitness;
// Corners are four corresponding points in consecutive boundary order. A missing floor sets found to zero.
// Entry center is verified only when intactEntry is set. Edge visibility looks from the entry toward the floor.
MCGStatus mcg_rectangular_pocket_witness(const MCGShape *shape, const MCGPoint entryCorners[4],
                                        const MCGPoint floorCorners[4], MCGRectangularPocketWitness *out);
// Visible orthographic linework in millimeters relative to origin. Up is towardViewer crossed with right.
// Circular sharp-edge fragments carry their world-space circle and one point inside the visible arc.
// If requested, hidden sharp edges and outlines use separate projected spans.
// Faceted visibility is selected for complex spline surfaces or on request.
// The view borrows the drawing handle.
MCGStatus mcg_drawing_lines(const MCGShape *shape, MCGPoint origin, MCGPoint right,
                            MCGPoint towardViewer, int32_t includesHiddenEdges, int32_t usesFacetedVisibility, MCGDrawing **out);
#define MCG_MAX_ASSEMBLY_BODIES 2048

// Exact occlusion across all already placed bodies. No sampled fallback.
MCGStatus mcg_exact_assembly_lines(const MCGShape *const *shapes, size_t count, MCGPoint origin,
                                   MCGPoint right, MCGPoint towardViewer, MCGDrawing **out);
// One private drawing mesh per batch. Release after projecting the last view.
MCGStatus mcg_prepare_assembly_drawing(const MCGShape *const *shapes, const MCGPoint *offsets, size_t count,
                                       MCGDrawingMesh **out);
void mcg_release_drawing_mesh(MCGDrawingMesh *mesh);
// Sampled assembly linework with visibility resolved across all translated bodies. Each visible
// anchor lies on its body's linework; an unrepresented body's anchor is set to NaN.
MCGStatus mcg_assembly_drawing_lines(const MCGDrawingMesh *mesh, size_t count,
                                     MCGPoint origin, MCGPoint right, MCGPoint towardViewer,
                                     MCGPoint2 *visibleAnchors, MCGDrawing **out);
MCGDrawingView mcg_drawing_view(const MCGDrawing *drawing);
void mcg_release_drawing(MCGDrawing *drawing);
typedef struct { float x, y, z; } MCGSTLPoint;
typedef struct { MCGSTLPoint normal, a, b, c; } MCGSTLFacet;
typedef struct { const MCGSTLFacet *facets; size_t count; } MCGSTLView;
typedef struct { MCGPoint minimum, maximum; double volume; } MCGSTLProof;
// Linear deflection in mm and angular deflection in radians, on edges and interiors.
typedef enum {
    MCG_STL_STANDARD = 0,
    MCG_STL_FINE = 1
} MCGSTLQuality;
// Both return zero for an unknown quality.
double mcg_stl_linear_deflection(MCGSTLQuality quality);
double mcg_stl_angular_deflection(MCGSTLQuality quality);
MCGStatus mcg_tessellate_stl(const MCGShape *shape, MCGSTLQuality quality, MCGSTLMesh **out);
/* Verify the exact Float32 surface returned for fabrication. */
MCGStatus mcg_tessellate_stl_verified(const MCGShape *shape, MCGSTLQuality quality, double expectedVolume,
                                     MCGShouldCancel shouldCancel, const void *context, MCGSTLMesh **out, MCGSTLProof *proof);
MCGSTLView mcg_stl_view(const MCGSTLMesh *mesh);
void mcg_release_stl_mesh(MCGSTLMesh *mesh);
MCGStatus mcg_encode_brep(const MCGShape *shape, MCGBytes **out);
MCGByteView mcg_byte_view(const MCGBytes *bytes);
void mcg_release_bytes(MCGBytes *bytes);
MCGStatus mcg_decode_brep(const uint8_t *data, size_t count, MCGShape **out);
MCGStatus mcg_decode_imported_brep(const uint8_t *data, size_t count, MCGShape **out);
MCGStatus mcg_write_step(const MCGShape *shape, const char *path);
MCGStatus mcg_read_step(const uint8_t *data, size_t count, MCGShape **out);
typedef struct {
    const char *name, *partKey, *instancePath, *unit;
    size_t slot;
    double scale, r, g, b, a;
    int hasColor;
} MCGImportInfo;
typedef struct { size_t number; const char *name; } MCGSTEPGroup;
// Ordinals are transient OCCT handles. Positive means edge, negative means face.
typedef struct {
    int32_t rim, datums[3];
    uint32_t control, mmc;
    double diameter, lower, upper, tolerance;
    const char *descriptor;
} MCGSTEPAnnotation;
size_t mcg_import_pmi_count(const MCGImport *result, size_t body);
MCGSTEPAnnotation mcg_import_pmi(const MCGImport *result, size_t body, size_t index);
typedef struct {
    const MCGShape *shape;
    const char *name;
    double r, g, b, a;
    int hasColor;
    const MCGSTEPGroup *groups;
    size_t groupCount;
    const MCGSTEPAnnotation *annotations;
    size_t annotationCount;
} MCGExportItem;
typedef struct {
    MCGPoint minimum, maximum;
    size_t solidCount;
    double sourceVolume, importedVolume, sourceArea, importedArea;
} MCGSTEPProof;
MCGStatus mcg_import_iges(const uint8_t *data, size_t count, MCGImport **out);
MCGStatus mcg_export_iges_verified(const MCGExportItem *items, size_t count, size_t maximumBytes,
                                   MCGShouldCancel shouldCancel, const void *context,
                                   MCGBytes **out, MCGSTEPProof *proofs);
MCGStatus mcg_import_step(const uint8_t *data, size_t count, MCGImport **out);
size_t mcg_import_count(const MCGImport *result);
size_t mcg_import_skip_count(const MCGImport *result);
const char *mcg_import_skip(const MCGImport *result, size_t index);
// The name is optional and is borrowed for the lifetime of the import.
const char *mcg_import_instance_name(const MCGImport *result, const char *instanceKey);
MCGImportInfo mcg_import_info(const MCGImport *result, size_t index);
MCGShape *mcg_import_take(MCGImport *result, size_t index);
void mcg_release_import(MCGImport *result);
MCGStatus mcg_export_step(const MCGExportItem *items, size_t count, const char *path);
/* Items require distinct ASCII occurrence names. proofs has count entries in input order. */
MCGStatus mcg_export_step_verified(const MCGExportItem *items, size_t count, size_t maximumBytes,
                                   MCGShouldCancel shouldCancel, const void *context,
                                   MCGBytes **out, MCGSTEPProof *proofs);
MCGStatus mcg_export_step_exchange_verified(const MCGExportItem *items, size_t count, size_t maximumBytes,
                                   MCGShouldCancel shouldCancel, const void *context,
                                   MCGBytes **out, MCGSTEPProof *proofs);
void mcg_release_shape(MCGShape *shape);

#ifdef __cplusplus
}
#endif
#endif
