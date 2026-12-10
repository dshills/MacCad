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

struct SurfaceStyle {
    float4 tint;
    float4 response;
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

fragment float4 viewportFragment(Varying v [[stage_in]], constant SurfaceStyle &style [[buffer(0)]],
                                 constant float4 &section [[buffer(1)]], constant float4 &eye [[buffer(2)]]) {
    if (dot(section, float4(v.cameraRelative, 1.0)) < 0.0) { discard_fragment(); }
    float4 overrideColor = style.tint;
    if (overrideColor.a == 2.0) {
        float stripe = fract((v.position.x + v.position.y) / 10.0);
        return float4(overrideColor.rgb * mix(0.68, 1.0, smoothstep(0.09, 0.22, stripe)), 1.0);
    }
    if (overrideColor.a > 0.0) { return overrideColor; }
    // Negative alpha <= -1 replaces with shaded overrideColor.rgb; (-1, 0) blends into v.color.rgb.
    float3 color = overrideColor.a <= -1.0 ? overrideColor.rgb
        : (overrideColor.a < 0.0 ? mix(v.color.rgb, overrideColor.rgb, -overrideColor.a) : v.color.rgb);
    if (dot(v.normal, v.normal) == 0.0) { return float4(color, v.color.a); }

    float3 normal = normalize(v.normal);
    float3 lightDirection = normalize(float3(-0.35, -0.55, 1.0));
    float diffuse = saturate(dot(normal, lightDirection));
    float metallic = style.response.x, roughness = style.response.y;
    if (roughness == 0.0) { return float4(color * (0.38 + 0.62 * diffuse), v.color.a); }

    float3 towardEye = normalize(eye.xyz - v.cameraRelative * eye.w);
    float3 halfDirection = lightDirection + towardEye;
    halfDirection *= rsqrt(max(1e-6, dot(halfDirection, halfDirection)));
    float highlight = powr(saturate(dot(normal, halfDirection)), mix(100.0, 7.0, roughness));
    float grazing = 1.0 - saturate(dot(normal, towardEye));
    float3 reflectance = mix(float3(0.055), color, metallic);
    float3 shaded = color * (0.42 + mix(0.55, 0.34, metallic) * diffuse)
        + reflectance * (0.55 * highlight + 0.20 * grazing * grazing);
    return float4(saturate(shaded), v.color.a);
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
    // Follow the inside of the visible silhouette without treating a viewport border or divider as background.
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
