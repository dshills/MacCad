#include <metal_stdlib>
using namespace metal;

struct Vertex {
    float4 position;
    float4 normal;
    float4 color;
};

struct Varying {
    float4 position [[position]];
    float3 normal;
    float3 color;
};

vertex Varying viewportVertex(const device Vertex *vertices [[buffer(0)]],
                              constant float4x4 &camera [[buffer(1)]],
                              uint index [[vertex_id]]) {
    Vertex v = vertices[index];
    return {camera * v.position, v.normal.xyz, v.color.xyz};
}

fragment float4 viewportFragment(Varying v [[stage_in]]) {
    float light = 1.0;
    if (dot(v.normal, v.normal) > 0.0) {
        float3 direction = normalize(float3(-0.35, -0.55, 1.0));
        light = 0.38 + 0.62 * saturate(dot(normalize(v.normal), direction));
    }
    return float4(v.color * light, 1.0);
}
