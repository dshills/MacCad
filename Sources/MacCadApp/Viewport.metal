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

struct StudioLighting {
    float4 keyDirection;
    float4 fillDirection;
    float4 rimDirection;
    float4 keyTint;
    float4 fillTint;
    float4 rimTint;
    float4 exposureAmbientEnabled;
};

static float3 linearFromSRGB(float3 color) {
    return select(color / 12.92, powr((color + 0.055) / 1.055, float3(2.4)), color > 0.04045);
}

static float3 srgbFromLinear(float3 color) {
    return select(color * 12.92, powr(color, float3(1.0 / 2.4)) * 1.055 - 0.055, color > 0.0031308);
}

static float3 studioLight(float3 normal, float3 eye, float3 base, float3 reflectedColor, float2 surface,
                          float4 direction, float3 tint) {
    const float diffuse = saturate(dot(normal, direction.xyz));
    float3 halfway = direction.xyz + eye;
    halfway *= rsqrt(max(1e-6, dot(halfway, halfway)));
    const float width = saturate(surface.y * 0.85 + direction.w * 0.6);
    const float highlight = powr(saturate(dot(normal, halfway)), mix(95.0, 4.0, width)) * saturate(3.0 * diffuse);
    return tint * (base * diffuse * (1.0 - 0.50 * surface.x) + reflectedColor * (0.9 - 0.45 * surface.y) * highlight);
}

static float3 shadedStudioColor(float3 color, float3 normal, float3 eye, float2 surface,
                                constant StudioLighting &lighting) {
    const float3 base = linearFromSRGB(saturate(color));
    const float3 reflectedColor = mix(float3(0.04), base, surface.x);
    float3 shaded = base * lighting.exposureAmbientEnabled.y;
    shaded += studioLight(normal, eye, base, reflectedColor, surface, lighting.keyDirection, lighting.keyTint.rgb);
    shaded += studioLight(normal, eye, base, reflectedColor, surface, lighting.fillDirection, lighting.fillTint.rgb);
    shaded += studioLight(normal, eye, base, reflectedColor, surface, lighting.rimDirection, lighting.rimTint.rgb);
    shaded *= lighting.exposureAmbientEnabled.x;
    // Compress highlights without independently clipping the color channels.
    const float peak = max(shaded.r, max(shaded.g, shaded.b));
    const float knee = 0.75;
    if (peak > knee) {
        const float excess = peak - knee;
        const float compressed = knee + (1.0 - knee) * excess / (excess + 1.0 - knee);
        shaded *= compressed / peak;
    }
    return srgbFromLinear(saturate(shaded));
}

static float3 rotatePreview(float3 vector, float4 rotation) {
    if (all(rotation.xyz == 0.0)) { return vector; }
    float3 tangent = 2.0 * cross(rotation.xyz, vector);
    return vector + rotation.w * tangent + cross(rotation.xyz, tangent);
}

vertex Varying viewportVertex(const device Vertex *vertices [[buffer(0)]],
                              constant float4x4 &camera [[buffer(1)]],
                              const device float4 *origins [[buffer(2)]],
                              constant uint &originStart [[buffer(3)]],
                              constant float &lineDepthOffset [[buffer(4)]],
                              constant float4 &rotation [[buffer(6)]],
                              uint index [[vertex_id]]) {
    Vertex v = vertices[index];
    float3 relative = rotatePreview(as_type<float3>(v.positionAndOrigin.xyz), rotation)
        + origins[originStart + v.positionAndOrigin.w].xyz;
    float4 position = camera * float4(relative, 1.0);
    position.z -= lineDepthOffset * position.w;
    return {position, 7.0, rotatePreview(v.normal.xyz, rotation), v.color, relative};
}

fragment float4 viewportFragment(Varying v [[stage_in]], constant SurfaceStyle &style [[buffer(0)]],
                                 constant float4 &section [[buffer(1)]], constant float4 &eye [[buffer(2)]],
                                 constant StudioLighting &lighting [[buffer(3)]]) {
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
    if (lighting.exposureAmbientEnabled.z != 0.0 && style.response.y > 0.0) {
        float3 towardEye = normalize(eye.xyz - v.cameraRelative * eye.w);
        return float4(shadedStudioColor(color, normal, towardEye, style.response.xy, lighting), v.color.a);
    }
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
    // Presentation captures add a broad camera-facing fill to the fixed viewport key light.
    shaded += style.response.z * color * (0.35 + 0.65 * saturate(dot(normal, towardEye)));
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

struct BlueprintStroke {
    float4 position [[position]];
    float2 strokePosition [[sample_no_perspective]];
    float2 lengthAndRadius [[flat]];
    float2 depths [[flat]];
    float3 start [[flat]];
    float3 end [[flat]];
};

vertex BlueprintStroke blueprintStrokeVertex(const device Vertex *vertices [[buffer(0)]],
                                              constant float4x4 &camera [[buffer(1)]],
                                              const device float4 *origins [[buffer(2)]],
                                              constant uint &originStart [[buffer(3)]],
                                              constant float &lineDepthOffset [[buffer(4)]],
                                              constant float4 &viewportAndRadius [[buffer(5)]],
                                              uint corner [[vertex_id]],
                                              uint segment [[instance_id]]) {
    const uint4 a = vertices[2 * segment].positionAndOrigin;
    const uint4 b = vertices[2 * segment + 1].positionAndOrigin;
    const float3 start = as_type<float3>(a.xyz) + origins[originStart + a.w].xyz;
    const float3 end = as_type<float3>(b.xyz) + origins[originStart + b.w].xyz;
    const float4 firstClip = camera * float4(start, 1);
    const float4 lastClip = camera * float4(end, 1);

    // Blueprint's projection is orthographic. Work in pixels so equal widths
    // survive camera zoom and viewport aspect changes.
    const float2 pixelsPerClip = viewportAndRadius.xy * 0.5;
    const float2 delta = (lastClip.xy - firstClip.xy) * pixelsPerClip;
    const float length = metal::length(delta);
    const float radius = viewportAndRadius.z;
    if (length <= 1e-4) { return {float4(2, 2, 2, 1), {}, {}, {}, {}, {}}; }

    const float2 direction = delta / length;
    const float2 normal = float2(-direction.y, direction.x);
    const bool farEnd = corner == 1 || corner == 4 || corner == 5;
    const float across = (corner == 0 || corner == 1 || corner == 4) ? -radius : radius;
    const float along = farEnd ? radius : -radius;
    const float2 center = farEnd ? lastClip.xy : firstClip.xy;
    const float2 clipXY = center + (direction * along + normal * across) / pixelsPerClip;
    const float2 depths = float2(firstClip.z, lastClip.z) - lineDepthOffset;
    // The fragment supplies the depth at the nearest point on the original
    // segment. A cap must not extrapolate past the endpoint's depth.
    const float nearDepth = clamp(min(depths.x, depths.y), 0.0, 1.0);
    return {float4(clipXY, nearDepth, 1), float2(along + (farEnd ? length : 0), across),
            float2(length, radius), depths, start, end};
}

struct BlueprintStrokePixel {
    float4 color [[color(0)]];
    float depth [[depth(greater)]];
};

fragment BlueprintStrokePixel blueprintStrokeFragment(BlueprintStroke stroke [[stage_in]],
                                                       constant float4 &tint [[buffer(0)]],
                                                       constant float4 &section [[buffer(1)]]) {
    const float along = clamp(stroke.strokePosition.x, 0.0, stroke.lengthAndRadius.x);
    const float2 fromCenter = stroke.strokePosition - float2(along, 0);
    if (dot(fromCenter, fromCenter) > stroke.lengthAndRadius.y * stroke.lengthAndRadius.y) { discard_fragment(); }

    const float fraction = along / stroke.lengthAndRadius.x;
    const float3 world = mix(stroke.start, stroke.end, fraction);
    if (dot(section, float4(world, 1)) < 0) { discard_fragment(); }
    const float depth = mix(stroke.depths.x, stroke.depths.y, fraction);
    if (depth < 0 || depth > 1) { discard_fragment(); }
    return {tint, depth};
}

fragment float4 blueprintAntialiasedContourFragment(float4 position [[position]],
                                                   uint sampleIndex [[sample_id]],
                                                   depth2d_ms<float, access::read> depth [[texture(0)]],
                                                   constant float4 &ink [[buffer(0)]],
                                                   constant float4 &dividerScaleAndWeight [[buffer(1)]]) {
    const int2 pixel = int2(position.xy);
    if (depth.read(uint2(pixel), sampleIndex) == 1) { discard_fragment(); }

    // Measure inward from uncovered samples of the same sample index. Weigh
    // radial distance rather than favoring the horizontal and vertical axes.
    const int2 first = int2(dividerScaleAndWeight.x, 0);
    const int2 end = int2(depth.get_width(), depth.get_height());
    const float width = dividerScaleAndWeight.y * dividerScaleAndWeight.z;
    const float reach = width + 1;
    float nearestSquared = reach * reach;
    const int radius = int(ceil(reach)) - 1;
    for (int y = -radius; y <= radius; ++y) {
        for (int x = -radius; x <= radius; ++x) {
            const int2 offset = int2(x, y);
            const float squared = float(x * x + y * y);
            if (squared == 0 || squared >= nearestSquared) { continue; }
            const int2 neighbor = pixel + offset;
            if (any(neighbor < first) || any(neighbor >= end)) { continue; }
            if (depth.read(uint2(neighbor), sampleIndex) == 1) {
                if (squared <= width * width) { return ink; }
                nearestSquared = squared;
            }
        }
    }
    const float coverage = saturate(reach - sqrt(nearestSquared));
    if (coverage <= 0) { discard_fragment(); }
    return float4(ink.rgb, ink.a * coverage);
}

fragment float4 blueprintCompositeFragment(float4 position [[position]],
                                           texture2d<float, access::read> resolved [[texture(0)]]) {
    return resolved.read(uint2(position.xy));
}

struct StudioShadowCaster {
    float4 position [[position]];
    float3 original;
};

vertex StudioShadowCaster studioShadowCasterVertex(const device Vertex *vertices [[buffer(0)]],
                                                    const device float4 *origins [[buffer(1)]],
                                                    constant float4 &footprint [[buffer(2)]],
                                                    constant uint &originStart [[buffer(3)]],
                                                    uint index [[vertex_id]]) {
    const Vertex v = vertices[index];
    const float3 original = as_type<float3>(v.positionAndOrigin.xyz) + origins[originStart + v.positionAndOrigin.w].xyz;
    const float2 projected = original.xy + footprint.zw * original.z;
    return {float4(projected * footprint.xy, 0, 1), original};
}

fragment float4 studioShadowCasterFragment(StudioShadowCaster v [[stage_in]], constant float4 &section [[buffer(0)]]) {
    if (dot(section, float4(v.original, 1)) < 0.0) { discard_fragment(); }
    return float4(1, 0, 0, 1);
}

fragment float4 studioShadowBlurFragment(float4 position [[position]], texture2d<float> source [[texture(0)]],
                                         constant float2 &direction [[buffer(0)]]) {
    constexpr sampler linearClamp(min_filter::linear, mag_filter::linear, address::clamp_to_edge);
    const float2 pixel = position.xy / float2(source.get_width(), source.get_height());
    float mask = 0.0;
    for (int i = -2; i <= 2; ++i) {
        mask += source.sample(linearClamp, pixel + float(i) * direction).r * float(3 - abs(i));
    }
    return float4(mask / 9.0, 0, 0, 1);
}

struct StudioShadowReceiver {
    float4 position [[position]];
    float2 uv;
};

vertex StudioShadowReceiver studioShadowReceiverVertex(constant float4 &center [[buffer(0)]],
                                                        constant float2 &size [[buffer(1)]],
                                                        constant float4x4 &projection [[buffer(2)]], uint index [[vertex_id]]) {
    const float2 quad[] = {float2(-0.5, -0.5), float2(0.5, -0.5), float2(-0.5, 0.5), float2(0.5, 0.5)};
    const float2 xy = quad[index];
    const float3 point = center.xyz + float3(xy * size, 0);
    return {projection * float4(point, 1), float2(xy.x + 0.5, 0.5 - xy.y)};
}

fragment float4 studioShadowReceiverFragment(StudioShadowReceiver v [[stage_in]], texture2d<float> shadow [[texture(0)]]) {
    constexpr sampler linearClamp(min_filter::linear, mag_filter::linear, address::clamp_to_edge);
    return float4(0, 0, 0, shadow.sample(linearClamp, v.uv).r * 0.22);
}
