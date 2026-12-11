#pragma once

#include "GeometryInternal.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <limits>
#include <numeric>
#include <unordered_map>

namespace maccad::stl {

inline constexpr size_t maximumTriangles = 100000;
inline constexpr size_t maximumIntersectionPairs = 2000000;
inline constexpr size_t maximumBoundsTests = 32000000;

struct Cancellation {
    MCGShouldCancel check;
    const void *context;

    bool cancelled() const { return check && check(context); }
};

inline MCGStatus cancelledProof() { return status(MCG_CANCELLED, "The configuration STL proof was canceled."); }

using Vertex = std::array<float, 3>;
using Vector = std::array<double, 3>;

template <typename T, size_t N>
struct ArrayHash {
    size_t operator()(const std::array<T, N> &values) const {
        size_t hash = 0;
        for (T value : values) { hash ^= std::hash<T>{}(value) + 0x9e3779b9 + (hash << 6) + (hash >> 2); }
        return hash;
    }
};

inline Vertex vertex(MCGSTLPoint point) { return {point.x, point.y, point.z}; }
inline Vector vector(MCGPoint point) { return {point.x, point.y, point.z}; }
inline Vector vector(const Vertex &point) { return {point[0], point[1], point[2]}; }
inline Vector subtract(const Vector &a, const Vector &b) { return {a[0] - b[0], a[1] - b[1], a[2] - b[2]}; }
inline Vector cross(const Vector &a, const Vector &b) {
    return {a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]};
}
inline double dot(const Vector &a, const Vector &b) { return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]; }

struct Bounds {
    Vector min{INFINITY, INFINITY, INFINITY}, max{-INFINITY, -INFINITY, -INFINITY};

    void add(const Vector &p) {
        for (size_t axis = 0; axis < p.size(); ++axis) {
            min[axis] = std::min(min[axis], p[axis]);
            max[axis] = std::max(max[axis], p[axis]);
        }
    }
    void add(const Bounds &other) { add(other.min); add(other.max); }
    bool overlaps(const Bounds &other) const {
        for (size_t axis = 0; axis < min.size(); ++axis) {
            if (max[axis] < other.min[axis] || other.max[axis] < min[axis]) { return false; }
        }
        return true;
    }
    Vector span() const { return subtract(max, min); }
};

class Coordinates {
    using Cell = std::array<int64_t, 3>;
    // OCCT can emit seam or shared-edge nodes that differ by roundoff. Snap
    // those nodes in the bytes themselves so the proof uses exact incidences.
    static constexpr double weldTolerance = 1e-7;
    std::unordered_map<Cell, std::vector<Vertex>, ArrayHash<int64_t, 3>> grid;
    Bounds unrounded, written;
    Vector displacement{};

public:
    MCGSTLPoint weld(MCGSTLPoint point) {
        const auto initial = vertex(point);
        const auto position = vector(initial);
        const Cell cell{static_cast<int64_t>(std::floor(position[0] / weldTolerance)),
                        static_cast<int64_t>(std::floor(position[1] / weldTolerance)),
                        static_cast<int64_t>(std::floor(position[2] / weldTolerance))};
        const auto same = [&](const Vertex &candidate) {
            const auto delta = subtract(vector(candidate), position);
            return dot(delta, delta) <= weldTolerance * weldTolerance;
        };
        for (int dx : {-1, 0, 1}) {
            for (int dy : {-1, 0, 1}) {
                for (int dz : {-1, 0, 1}) {
                    const auto found = grid.find({cell[0] + dx, cell[1] + dy, cell[2] + dz});
                    if (found == grid.end()) { continue; }
                    const auto match = std::find_if(found->second.begin(), found->second.end(), same);
                    if (match != found->second.end()) { return {(*match)[0], (*match)[1], (*match)[2]}; }
                }
            }
        }
        grid[cell].push_back(initial);
        return point;
    }

    void measure(MCGPoint world, MCGSTLPoint rounded) {
        const auto source = vector(world), target = vector(vertex(rounded));
        unrounded.add(source);
        written.add(target);
        for (size_t axis = 0; axis < source.size(); ++axis) {
            displacement[axis] = std::max(displacement[axis], std::abs(target[axis] - source[axis]));
        }
    }

    MCGStatus verify() const {
        const auto sourceSpan = unrounded.span(), targetSpan = written.span();
        for (size_t axis = 0; axis < sourceSpan.size(); ++axis) {
            const double tolerance = std::clamp(sourceSpan[axis] * 0.0001, 0.000001, 0.01);
            if (!(displacement[axis] <= tolerance && std::abs(targetSpan[axis] - sourceSpan[axis]) <= tolerance)) {
                return status(MCG_INVALID_SHAPE, "Binary STL cannot preserve the world position and dimensions of this part. "
                              "Move it closer to the origin and compare again, or export STEP.");
            }
        }
        return status();
    }

    MCGPoint minimum() const { return {written.min[0], written.min[1], written.min[2]}; }
    MCGPoint maximum() const { return {written.max[0], written.max[1], written.max[2]}; }
};

using Ids = std::array<uint32_t, 3>;

struct Triangle {
    Ids vertices;
    Bounds bounds;
};

class DisjointSets {
    std::vector<uint32_t> parents;
    std::vector<uint8_t> ranks;

public:
    explicit DisjointSets(size_t size) : parents(size), ranks(size) {
        std::iota(parents.begin(), parents.end(), uint32_t{});
    }

    uint32_t root(uint32_t i) {
        while (i != parents[i]) { i = parents[i] = parents[parents[i]]; }
        return i;
    }

    void join(uint32_t a, uint32_t b) {
        a = root(a);
        b = root(b);
        if (a == b) { return; }
        if (ranks[a] < ranks[b]) { std::swap(a, b); }
        parents[b] = a;
        if (ranks[a] == ranks[b]) { ++ranks[a]; }
    }
};

// This broad phase partitions the triangle indices without altering the facets
// or their native shell labels. Exact Float32 boxes safely exclude whole nodes.
class BoundsTree {
    struct Node {
        Bounds bounds;
        size_t first, last;
        size_t left = 0, right = 0;
    };
    const std::vector<Triangle> &triangles;
    std::vector<size_t> order;
    std::vector<Node> nodes;

    size_t build(size_t first, size_t last) {
        Bounds bounds;
        for (size_t i = first; i < last; ++i) { bounds.add(triangles[order[i]].bounds); }
        const size_t index = nodes.size();
        nodes.push_back({bounds, first, last});
        if (last - first <= 8) { return index; }
        const auto span = bounds.span();
        const auto axis = std::distance(span.begin(), std::max_element(span.begin(), span.end()));
        const size_t middle = first + (last - first) / 2;
        std::nth_element(order.begin() + first, order.begin() + middle, order.begin() + last, [&](size_t a, size_t b) {
            const auto &x = triangles[a].bounds, &y = triangles[b].bounds;
            return x.min[axis] + x.max[axis] < y.min[axis] + y.max[axis];
        });
        const auto left = build(first, middle), right = build(middle, last);
        nodes[index].left = left;
        nodes[index].right = right;
        return index;
    }

    template <typename VisitBounds, typename Visitor>
    bool visit(size_t index, size_t triangle, const VisitBounds &countBounds, const Visitor &visitor) const {
        if (!countBounds()) { return false; }
        const auto &node = nodes[index];
        if (!node.bounds.overlaps(triangles[triangle].bounds)) { return true; }
        if (node.left) {
            return visit(node.left, triangle, countBounds, visitor) && visit(node.right, triangle, countBounds, visitor);
        }
        for (size_t i = node.first; i < node.last; ++i) {
            const auto candidate = order[i];
            if (candidate <= triangle) { continue; }
            if (!countBounds() || (triangles[candidate].bounds.overlaps(triangles[triangle].bounds) && !visitor(candidate))) {
                return false;
            }
        }
        return true;
    }

public:
    explicit BoundsTree(const std::vector<Triangle> &input) : triangles(input), order(input.size()) {
        std::iota(order.begin(), order.end(), size_t{});
        nodes.reserve(input.size());
        build(0, order.size());
    }

    template <typename VisitBounds, typename Visitor>
    bool visit(size_t triangle, const VisitBounds &countBounds, const Visitor &visitor) const {
        return visit(0, triangle, countBounds, visitor);
    }
};

using TrianglePoints = std::array<Vector, 3>;

inline bool separates(const TrianglePoints &a, const TrianglePoints &b, const Vector &axis) {
    const auto project = [&](const TrianglePoints &points) {
        double low = INFINITY, high = -INFINITY;
        for (const auto &point : points) {
            const auto relative = subtract(point, a[0]);
            const double coordinate = dot(relative, axis);
            const double scale = std::abs(relative[0] * axis[0]) + std::abs(relative[1] * axis[1])
                + std::abs(relative[2] * axis[2]);
            // A computed axis can be approximate. Projections on that actual
            // axis must still be strictly disjoint after accounting for rounding.
            const double error = scaledRoundoff(32, scale);
            low = std::min(low, coordinate - error);
            high = std::max(high, coordinate + error);
        }
        return std::pair{low, high};
    };
    const auto [amin, amax] = project(a);
    const auto [bmin, bmax] = project(b);
    return amax < bmin || bmax < amin;
}

inline bool provenDisjoint(const TrianglePoints &a, const TrianglePoints &b) {
    const TrianglePoints av{subtract(a[1], a[0]), subtract(a[2], a[1]), subtract(a[0], a[2])};
    const TrianglePoints bv{subtract(b[1], b[0]), subtract(b[2], b[1]), subtract(b[0], b[2])};
    const auto an = cross(av[0], av[1]), bn = cross(bv[0], bv[1]);
    if (separates(a, b, an) || separates(a, b, bn)) { return true; }
    for (const auto &u : av) {
        for (const auto &v : bv) {
            if (separates(a, b, cross(u, v))) { return true; }
        }
    }
    // Coplanar triangles also need the in-plane edge-normal axes.
    for (size_t i = 0; i < av.size(); ++i) {
        if (separates(a, b, cross(an, av[i])) || separates(a, b, cross(bn, bv[i]))) { return true; }
    }
    return false;
}

inline TrianglePoints points(const Triangle &triangle, const std::vector<Vector> &vertices) {
    return {vertices[triangle.vertices[0]], vertices[triangle.vertices[1]], vertices[triangle.vertices[2]]};
}

inline bool sharesVertex(const Triangle &a, const Triangle &b) {
    for (const auto vertex : a.vertices) {
        if (std::find(b.vertices.begin(), b.vertices.end(), vertex) != b.vertices.end()) { return true; }
    }
    return false;
}

inline MCGStatus screenIntersections(const std::vector<Triangle> &triangles, const std::vector<Vector> &vertices,
                                     Cancellation cancel) {
    const BoundsTree tree(triangles);
    size_t boundsTests = 0, pairs = 0;
    const auto countBounds = [&] {
        return ++boundsTests <= maximumBoundsTests && (boundsTests % 256 != 0 || !cancel.cancelled());
    };
    for (size_t index = 0; index < triangles.size(); ++index) {
        if (index % 256 == 0 && cancel.cancelled()) { return cancelledProof(); }
        const auto &triangle = triangles[index];
        const auto coordinates = points(triangle, vertices);
        const bool finished = tree.visit(index, countBounds, [&](size_t candidate) {
            // Count every overlapping candidate, including adjacent pairs, so
            // heavily overlapping boxes cannot escape the work budget.
            if (++pairs > maximumIntersectionPairs || (pairs % 256 == 0 && cancel.cancelled())) { return false; }
            return sharesVertex(triangle, triangles[candidate]) || provenDisjoint(coordinates, points(triangles[candidate], vertices));
        });
        if (!finished) {
            if (cancel.cancelled()) { return cancelledProof(); }
            if (pairs > maximumIntersectionPairs || boundsTests > maximumBoundsTests) {
                return status(MCG_MESH_BUDGET_EXCEEDED, "Configuration STL intersection validation is incomplete because it "
                              "exceeds the geometry check budget. Simplify the part and retry.");
            }
            return status(MCG_INVALID_SHAPE, "Configuration STL has intersecting or numerically inseparable non-adjacent facets.");
        }
    }
    return status();
}

inline bool matchesVolume(double measured, double expected) {
    return std::isfinite(measured) && std::isfinite(expected) && measured * expected > 0
        && std::abs(measured - expected) <= std::abs(expected) * 0.02;
}

inline MCGStatus verifySurface(const std::vector<MCGSTLFacet> &facets, const std::vector<uint32_t> &sourceShells,
                               const std::vector<double> &nativeShellVolumes, double expectedVolume,
                               Cancellation cancel, double &volume) {
    constexpr uint32_t missing = std::numeric_limits<uint32_t>::max();
    struct Incidence { uint32_t corner; bool forward, paired = false; };
    using Edge = std::array<uint32_t, 2>;
    std::unordered_map<Edge, Incidence, ArrayHash<uint32_t, 2>> edges;
    std::unordered_map<Vertex, uint32_t, ArrayHash<float, 3>> vertexIDs;
    std::vector<Vector> vertices;
    std::vector<Triangle> triangles;
    const auto count = static_cast<uint32_t>(facets.size());
    DisjointSets fans(3 * count), shells(count);
    size_t unpairedEdges = 0;
    for (uint32_t face = 0; face < count; ++face) {
        if (face % 256 == 0 && cancel.cancelled()) { return cancelledProof(); }
        const auto &facet = facets[face];
        Triangle triangle{};
        const std::array positions{facet.a, facet.b, facet.c};
        for (size_t corner = 0; corner < positions.size(); ++corner) {
            const auto point = vertex(positions[corner]);
            const auto [entry, inserted] = vertexIDs.try_emplace(point, static_cast<uint32_t>(vertices.size()));
            if (inserted) { vertices.push_back(vector(point)); }
            triangle.vertices[corner] = entry->second;
            triangle.bounds.add(vertices[entry->second]);
        }
        const auto &ids = triangle.vertices;
        if (ids[0] == ids[1] || ids[1] == ids[2] || ids[0] == ids[2]) {
            return status(MCG_INVALID_SHAPE, "Configuration STL has a degenerate facet.");
        }
        triangles.push_back(triangle);
        for (uint32_t corner = 0; corner < ids.size(); ++corner) {
            const uint32_t next = (corner + 1) % 3, a = ids[corner], b = ids[next];
            const Edge edge{std::min(a, b), std::max(a, b)};
            const auto [entry, inserted] = edges.try_emplace(edge, Incidence{3 * face + corner, a < b});
            if (inserted) { ++unpairedEdges; continue; }
            auto &other = entry->second;
            if (other.paired || other.forward == (a < b)) {
                return status(MCG_INVALID_SHAPE, "Configuration STL has a non-manifold edge or inconsistent facet winding.");
            }
            const uint32_t otherFace = other.corner / 3, otherNext = (other.corner % 3 + 1) % 3;
            if (sourceShells[face] != sourceShells[otherFace]) {
                return status(MCG_INVALID_SHAPE, "Configuration STL merges separate native shells.");
            }
            fans.join(3 * face + corner, 3 * otherFace + otherNext);
            fans.join(3 * face + next, other.corner);
            shells.join(face, otherFace);
            other.paired = true;
            --unpairedEdges;
        }
    }
    if (unpairedEdges) { return status(MCG_INVALID_SHAPE, "Configuration STL has an open mesh boundary."); }

    std::vector<uint32_t> firstFan(vertices.size(), missing);
    std::vector<uint32_t> firstShell(nativeShellVolumes.size(), missing);
    std::vector<double> volumes(nativeShellVolumes.size());
    for (uint32_t face = 0; face < count; ++face) {
        if (face % 256 == 0 && cancel.cancelled()) { return cancelledProof(); }
        for (uint32_t corner = 0; corner < 3; ++corner) {
            const auto fan = fans.root(3 * face + corner);
            auto &prior = firstFan[triangles[face].vertices[corner]];
            if (prior == missing) { prior = fan; }
            if (prior != fan) {
                return status(MCG_INVALID_SHAPE, "Configuration STL has disconnected triangle fans at a vertex.");
            }
        }
        const auto nativeShell = sourceShells[face];
        auto &first = firstShell[nativeShell];
        if (first == missing) { first = shells.root(face); }
        if (first != shells.root(face)) {
            return status(MCG_INVALID_SHAPE, "Configuration STL separates a native shell into disconnected components.");
        }
        const auto &[a, b, c] = points(triangles[face], vertices);
        const auto &origin = vertices[triangles[first].vertices[0]];
        volumes[nativeShell] += dot(subtract(a, origin), cross(subtract(b, origin), subtract(c, origin))) / 6;
    }
    volume = std::accumulate(volumes.begin(), volumes.end(), 0.0);
    for (size_t i = 0; i < volumes.size(); ++i) {
        if (!matchesVolume(volumes[i], nativeShellVolumes[i])) {
            return status(MCG_INVALID_SHAPE, "Configuration STL shell winding or signed volume differs from the native solid by more than 2%.");
        }
    }
    if (!matchesVolume(volume, expectedVolume)) {
        return status(MCG_INVALID_SHAPE, "Configuration STL volume differs from the native solid by more than 2%.");
    }
    return screenIntersections(triangles, vertices, cancel);
}

}
