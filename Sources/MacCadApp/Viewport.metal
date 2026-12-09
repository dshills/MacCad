#include <metal_stdlib>
using namespace metal;

struct Vertex {
    uint4 positionAndOrigin;
    float4 normal;
    float4 color;
};

struct Varying {
    float4 position [[position]];
    float pointSize [[point_size]];
    float3 normal;
    float4 color;
    float3 cameraRelative;
};

vertex Varying viewportVertex(const device Vertex *vertices [[buffer(0)]],
                              constant float4x4 &camera [[buffer(1)]],
                              const device float4 *origins [[buffer(2)]],
                              constant uint &originStart [[buffer(3)]],
                              constant float &lineDepthOffset [[buffer(4)]],
                              uint index [[vertex_id]]) {
    Vertex v = vertices[index];
    float3 relative = as_type<float3>(v.positionAndOrigin.xyz) + origins[originStart + v.positionAndOrigin.w].xyz;
    float4 position = camera * float4(relative, 1.0);
    position.z -= lineDepthOffset * position.w;
    return {position, 7.0, v.normal.xyz, v.color, relative};
}

fragment float4 viewportFragment(Varying v [[stage_in]], constant float4 &overrideColor [[buffer(0)]],
                                 constant float4 &section [[buffer(1)]]) {
    if (dot(section, float4(v.cameraRelative, 1.0)) < 0.0) {
        discard_fragment();
    }
    if (overrideColor.a == 2.0) {
        float stripe = fract((v.position.x + v.position.y) / 10.0);
        return float4(overrideColor.rgb * mix(0.68, 1.0, smoothstep(0.09, 0.22, stripe)), 1.0);
    }
    if (overrideColor.a > 0.0) {
        return overrideColor;
    }
    float light = 1.0;
    if (dot(v.normal, v.normal) > 0.0) {
        float3 direction = normalize(float3(-0.35, -0.55, 1.0));
        light = 0.38 + 0.62 * saturate(dot(normalize(v.normal), direction));
    }
    // A negative alpha blends a tint into the shaded material. The positive
    // overrides above are reserved for the flat Blueprint and section colors.
    float3 color = overrideColor.a < 0.0 ? mix(v.color.rgb, overrideColor.rgb, -overrideColor.a) : v.color.rgb;
    return float4(color * light, v.color.a);
}

vertex float4 blueprintContourVertex(uint index [[vertex_id]]) {
    const float2 triangle[] = {float2(-1, -1), float2(3, -1), float2(-1, 3)};
    return float4(triangle[index], 0, 1);
}

fragment float4 blueprintContourFragment(float4 position [[position]],
                                         depth2d<float, access::read> depth [[texture(0)]],
                                         constant float4 &ink [[buffer(0)]],
                                         constant int2 &dividerAndWidth [[buffer(1)]]) {
    const int2 pixel = int2(position.xy);
    if (depth.read(uint2(pixel)) == 1) { discard_fragment(); }

    // Follow the inside of the visible silhouette. A viewport border or
    // comparison divider is a crop, so never treat it as part background.
    const int radius = dividerAndWidth.y;
    const int2 neighbors[] = {int2(-radius, 0), int2(radius, 0), int2(0, -radius), int2(0, radius)};
    const int2 limit = int2(depth.get_width(), depth.get_height());
    for (const int2 delta : neighbors) {
        const int2 sample = pixel + delta;
        if (sample.x >= dividerAndWidth.x && sample.y >= 0 && all(sample < limit)
            && depth.read(uint2(sample)) == 1) {
            return ink;
        }
    }
    discard_fragment();
    return float4(0);
}
