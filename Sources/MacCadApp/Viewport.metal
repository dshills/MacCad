#include <metal_stdlib>
#include <metal_raytracing>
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
    // Start shadow and reflection rays on the covered part of an edge pixel.
    float3 cameraRelative [[centroid_perspective]];
    float grainCoordinate;
    uint body [[flat]];
};

struct SurfaceStyle {
    float4 tint;
    float4 response;
    float4 decalU, decalV;
    float2 optical;
};

struct StudioLighting {
    float4 keyDirection;
    float4 fillDirection;
    float4 rimDirection;
    float4 keyTint;
    float4 fillTint;
    float4 rimTint;
    float exposure;
    float ambient;
    float enabled;
    float reflections;
    uint reflectionDepth;
    float shadowSpread;
    uint shadowSamples;
    uint reflectionSamples;
    float occlusionRadius;
    float colorBounce;
    uint reflectedShadowSamples;
    float4 softboxExtents;
    float2 softboxDirection;
    float4 zebra;
    float4 draft;
    float4 gallery;
    float4 environment; // azimuth cosine/sine, radiance multiplier, dome
    float4 printResponse; // film curve, decal density, ink finish, progressive sample index (0 = preview)
};

static float3 linearFromSRGB(float3 c) { return select(c / 12.92, powr((c + 0.055) / 1.055, float3(2.4)), c > 0.04045); }
static float3 srgbFromLinear(float3 c) { return select(c * 12.92, powr(c, float3(1.0 / 2.4)) * 1.055 - 0.055, c > 0.0031308); }
static float interleavedNoise(float2 p) { return fract(52.9829189 * fract(dot(p, float2(0.06711056, 0.00583715)))); }
static float3 tangentAxis(float3 n) { return normalize(cross(n, abs(n.z) < 0.95 ? float3(0, 0, 1) : float3(0, 1, 0))); }
static float traceBias(float3 p) { return max(0.0001, max3(abs(p.x), abs(p.y), abs(p.z)) * 2e-6); }
static float2 dominantPlane(float3 p) {
    const float3 axis = abs(cross(dfdx(p), dfdy(p)));
    return axis.z >= max(axis.x, axis.y) ? p.xy : (axis.x >= axis.y ? p.yz : p.xz);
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

static float studioSoftbox(float3 ray, float3 light, float2 extent, float2 directionRZ, float feather) {
    const float2 heading = normalize(light.xy);
    const float3 center = float3(heading * directionRZ.x, directionRZ.y);
    const float3 horizontal = float3(-heading.y, heading.x, 0.0);
    const float3 vertical = cross(center, horizontal);
    const float forward = dot(ray, center);
    const float2 edge = abs(float2(dot(ray, horizontal), dot(ray, vertical))) - extent * forward;
    const float2 coverage = 1.0 - smoothstep(-feather, feather, edge);
    return smoothstep(0.0, 0.35, forward) * coverage.x * coverage.y;
}

static float3 studioMetalRoom(float3 ray, float roughness, constant StudioLighting &lighting) {
    const float blur = roughness * roughness;
    const float ceiling = smoothstep(0.04 - blur, 0.72 + blur, ray.z);
    const float floor = smoothstep(0.18 - blur, 0.95 + blur, -ray.z);
    const float3 bounce = (lighting.keyTint.rgb + lighting.fillTint.rgb) * (0.30 * ceiling + 0.095 * floor);
    const float rim = studioSoftbox(ray, lighting.rimDirection.xyz, float2(0.135, 1.30), float2(1, 0), 0.035 + 0.70 * blur);
    return bounce + lighting.rimTint.rgb * (rim * 3.8 * (1.0 - roughness));
}

static float galleryPanel(float3 point, float3 ray, float3 axis, float roughness) {
    const float forward = dot(ray, axis);
    if (forward < 0.05) { return 0; }
    const float3 across = normalize(float3(-axis.y, axis.x, 0));
    const float3 along = cross(axis, across);
    const float3 hit = point + ray * ((0.72 - dot(point, axis)) / forward);
    const float2 uv = float2(dot(hit, across), dot(hit, along));
    const float width = 0.11 + roughness * roughness * 0.46;
    const float band = (uv.x + uv.y * 0.32 - 0.10) / width;
    return exp(-0.5 * band * band - 3.0 * uv.y * uv.y) * (0.11 / width);
}

static float3 clearcoat(float3 paint, float3 ray, float grazing, float3 local,
                        constant StudioLighting &lighting, float4 visibility, float4 scene) {
    const float key = studioSoftbox(ray, lighting.keyDirection.xyz, lighting.softboxExtents.xy, lighting.softboxDirection, 0.045);
    const float fill = studioSoftbox(ray, lighting.fillDirection.xyz, lighting.softboxExtents.zw, lighting.softboxDirection, 0.045);
    float3 coat = studioMetalRoom(ray, 0.10, lighting) * visibility.w
                + 6.0 * (key * lighting.keyTint.rgb * visibility.x + fill * lighting.fillTint.rgb * visibility.y);
    if (lighting.gallery.w > 0.0) {
        coat += 9.0 * galleryPanel(local, ray, lighting.fillDirection.xyz, 0.10) * lighting.fillTint.rgb * visibility.y;
    }
    const float fresnel = 0.045 + 0.955 * powr(grazing, 5.0);
    return mix(paint, mix(coat, scene.rgb, scene.a), lighting.reflections * fresnel);
}

static float3 domeLight(float3 normal, float3 eye, float3 base, float2 surface, float4 dome,
                        float reflectionWeight, texture2d<half> probe, bool detailed = true);

static float3 studioRadiance(float3 color, float3 normal, float3 eye, float4 response,
                             constant StudioLighting &lighting, float4 visibility, float4 reflectedScene,
                             float3 cameraRelative, texture2d<half> probe, float3 indirect = float3(0),
                             bool detailedDome = true, float reflectivity = 1) {
    const float2 surface = response.xy;
    const uint detail = uint(response.w);
    const float grazing = 1.0 - saturate(dot(normal, eye));
    float3 base = linearFromSRGB(saturate(color));
    if (detail == 46u) {
        // A double transit through pigmented enamel, calibrated at
        // normal incidence. The longer paths attenuate more at grazing.
        const float viewCos = saturate(dot(normal, eye));
        const float keyCos = saturate(dot(normal, lighting.keyDirection.xyz));
        const float path = 0.5 * (rsqrt(0.56 + 0.44 * viewCos * viewCos)
                                + rsqrt(0.56 + 0.44 * keyCos * keyCos));
        base = powr(base, float3(path));
    } else if (detail == 29u || detail == 27u) {
        const float rim = smoothstep(0.06, 0.93, grazing);
        const float3 shift = detail == 29u ? float3(0.32, 0.025, 0.48) : float3(0.22, 0.48, 0.51);
        base = mix(base, shift * max(0.15, max3(base.r, base.g, base.b)) * 2.1, rim * 0.88);
    } else if (detail == 5u) {
        const float pearl = 1.0 - smoothstep(0.35, 0.60, surface.x);
        const float3 edge = mix(float3(0.47), float3(0.60, 0.79, 1.07), pearl);
        base *= mix(float3(1.0), edge, smoothstep(0.10, 0.85, grazing));
    }
    const float3 reflectedColor = reflectivity * mix(float3(0.04), base, surface.x);
    float3 shaded = base * (lighting.ambient * visibility.w + indirect * (1.0 - 0.5 * surface.x));
    const bool gallery = lighting.gallery.w > 0;
    const float3 local = (cameraRelative - lighting.gallery.xyz) * lighting.gallery.w;
    const float3 toKey = lighting.keyDirection.xyz - local;
    const float keyGain = gallery ? 1.18 / (0.18 + dot(toKey, toKey)) : 1.0;
    shaded += keyGain * visibility.x * studioLight(normal, eye, base, reflectedColor, surface, lighting.keyDirection, lighting.keyTint.rgb);
    shaded += visibility.y * studioLight(normal, eye, base, reflectedColor, surface, lighting.fillDirection, lighting.fillTint.rgb);
    shaded += visibility.z * studioLight(normal, eye, base, reflectedColor, surface, lighting.rimDirection, lighting.rimTint.rgb);
    if (lighting.reflections > 0.0) {
        const float3 ray = reflect(-eye, normal);
        const float feather = mix(0.04, 0.39, surface.y);
        const float key = studioSoftbox(ray, lighting.keyDirection.xyz, lighting.softboxExtents.xy, lighting.softboxDirection, feather);
        const float fill = studioSoftbox(ray, lighting.fillDirection.xyz, lighting.softboxExtents.zw, lighting.softboxDirection, feather);
        const float3 fresnel = mix(reflectedColor, float3(1.0), powr(grazing, 5.0));
        float3 cards = key * lighting.keyTint.rgb + 1.45 * fill * lighting.fillTint.rgb;
        if (gallery) {
            cards += galleryPanel(local, ray, lighting.fillDirection.xyz, surface.y) * lighting.fillTint.rgb * 1.8 * visibility.y;
        }
        const float gloss = (1.0 - surface.y) * (1.0 - surface.y);
        const float polish = surface.x * (1.0 - surface.y * surface.y);
        const float metalFill = surface.x * mix(0.66, 0.12, smoothstep(-0.45, 0.45, ray.z));
        float3 environment = 2.0 * (1.0 - 0.56 * surface.y) * fresnel * cards - shaded * metalFill;
        if (polish > 0.0) {
            environment += polish * (fresnel * studioMetalRoom(ray, surface.y, lighting) * visibility.w - shaded * (0.94 - metalFill));
        }
        shaded += reflectivity * lighting.reflections * mix(environment, reflectedScene.rgb * fresnel - shaded, reflectedScene.a * gloss);
        if (detail == 5u || detail == 29u || detail == 37u || detail == 24u || detail == 41u) {
            shaded = clearcoat(shaded, ray, grazing, local, lighting, visibility, reflectedScene);
        }
    }
    if (lighting.environment.w > 0 && lighting.environment.z > 0) {
        shaded += visibility.w * domeLight(normal, eye, base, surface, lighting.environment,
                                           lighting.reflections * (1 - reflectedScene.a), probe, detailedDome);
    }
    return shaded;
}

static float3 studioDisplayColor(float3 shaded, float film) {
    float3 print = 0;
    if (film > 0) {
        const float3 x = max(shaded, float3(0));
        print = (x * (2.1 * x + 0.08)) / (x * (2.1 * x + 0.80) + 0.16);
        print = mix(print, float3(1), 0.33 * smoothstep(1.8, 8.0, max3(x.r, x.g, x.b)));
    }
    const float peak = max3(shaded.r, shaded.g, shaded.b);
    if (peak > 0.75) {
        const float excess = peak - 0.75;
        shaded *= (0.75 + 0.25 * excess / (excess + 0.25)) / peak;
    }
    return srgbFromLinear(mix(saturate(shaded), print, film));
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
    return {position, 7.0, rotatePreview(v.normal.xyz, rotation), v.color, relative, v.normal.w, 0};
}

struct MembranePatch {
    float4 originAndDivisions;
    float4 across, along, twist, lift;
};

vertex Varying membraneVertex(constant MembranePatch *patches [[buffer(0)]],
                              constant float4x4 &camera [[buffer(1)]],
                              const device float4 *origins [[buffer(2)]],
                              constant uint &originStart [[buffer(3)]],
                              uint vertexID [[vertex_id]], uint panel [[instance_id]]) {
    const MembranePatch p = patches[panel];
    const float n = p.originAndDivisions.w;
    const uint pitch = uint(n) + 1;
    const float2 uv = float2(vertexID % pitch, vertexID / pitch) / n;
    const float2 bell = uv * (1.0 - uv);
    const float3 local = p.across.xyz * uv.x + p.along.xyz * uv.y
        + p.twist.xyz * (uv.x * uv.y) + p.lift.xyz * (16.0 * bell.x * bell.y);
    const float2 slope = 1.0 - max(uv - 1.0 / n, 0.0) - min(uv + 1.0 / n, 1.0);
    const float3 du = p.across.xyz + p.twist.xyz * uv.y + p.lift.xyz * (16.0 * slope.x * bell.y);
    const float3 dv = p.along.xyz + p.twist.xyz * uv.x + p.lift.xyz * (16.0 * slope.y * bell.x);
    const float3 relative = origins[originStart + panel].xyz + local;
    const float3 grain = p.originAndDivisions.xyz + local;
    return {camera * float4(relative, 1), 7.0, normalize(cross(du, dv)), float4(grain, 0.82), relative,
            dot(grain, float3(0.018, 1, 0.78)), 0};
}

kernel void packAssembly(const device Vertex *surface [[buffer(0)]],
                         const device Vertex *wire [[buffer(1)]],
                         const device uint *source [[buffer(2)]],
                         device Vertex *vertices [[buffer(3)]],
                         device uint *indices [[buffer(4)]],
                         constant uint4 &start [[buffer(5)]],
                         constant uint4 &count [[buffer(6)]],
                         uint i [[thread_position_in_grid]]) {
    if (i < count.x) {
        Vertex v = surface[i];
        v.positionAndOrigin.w |= start.w;
        vertices[start.x + i] = v;
    }
    if (i < count.y) {
        uint4 position = wire[i].positionAndOrigin;
        position.w |= start.w;
        reinterpret_cast<device uint4 *>(vertices)[start.y + i] = position;
    }
    if (i < count.z) indices[start.z + i] = source[i] + start.x;
}

struct AssemblyTransform {
    float4 rotation;
    uint4 origin;
};

static Varying assemblyPosition(Vertex v, constant float4x4 &camera, const device float4 *origins,
                                const device AssemblyTransform *transforms, uint instance) {
    const uint body = (v.positionAndOrigin.w >> 16) + instance;
    const AssemblyTransform pose = transforms[body];
    const float3 relative = rotatePreview(as_type<float3>(v.positionAndOrigin.xyz), pose.rotation)
        + origins[pose.origin.x + (v.positionAndOrigin.w & 65535u)].xyz;
    return {camera * float4(relative, 1), 7.0, rotatePreview(v.normal.xyz, pose.rotation), v.color,
            relative, v.normal.w, body};
}

vertex Varying assemblyVertex(const device Vertex *vertices [[buffer(0)]],
                              constant float4x4 &camera [[buffer(1)]],
                              const device float4 *origins [[buffer(2)]],
                              const device AssemblyTransform *transforms [[buffer(7)]],
                              uint index [[vertex_id]], uint instance [[instance_id]]) {
    return assemblyPosition(vertices[index], camera, origins, transforms, instance);
}

vertex Varying assemblyWireVertex(const device uint4 *positions [[buffer(0)]],
                                  constant float4x4 &camera [[buffer(1)]],
                                  const device float4 *origins [[buffer(2)]],
                                  const device AssemblyTransform *transforms [[buffer(7)]],
                                  constant uint &stride [[buffer(8)]],
                                  uint index [[vertex_id]], uint instance [[instance_id]]) {
    const Vertex line = {positions[index * stride], float4(0), float4(0, 0, 0, 1)};
    return assemblyPosition(line, camera, origins, transforms, instance);
}

static float finishValue(uint cell) {
    cell = (cell ^ (cell >> 16)) * 0x7feb352du;
    cell = (cell ^ (cell >> 15)) * 0x846ca68bu;
    return float(cell >> 8) * (2.0 / 16777216.0) - 1.0;
}

static float brushedGrain(float coordinate, float footprint) {
    const uint i = as_type<uint>(int(floor(coordinate)));
    return mix(finishValue(i), finishValue(i + 1u), smoothstep(0.0, 1.0, fract(coordinate)))
         * (1.0 - smoothstep(0.32, 0.95, footprint));
}

// Detail 4, 6 and 7 describe Z, X and Y spindles respectively.
static float3 latheFrame(float3 v, uint detail) {
    return detail == 6u ? v.yzx : (detail == 7u ? v.zxy : v);
}

static float turnedLight(float3 normal, float3 eye, float2 tangent, float width, float4 light, uint detail) {
    light.xyz = latheFrame(light.xyz, detail);
    const float3 halfVector = eye + light.xyz;
    const float projected = length(halfVector.xy);
    const float across = dot(halfVector.xy, tangent) / (max(projected, 0.001) * (width + 0.12 * light.w));
    return exp(-across * across) * saturate(dot(normal, light.xyz) * 1.6) * smoothstep(0.02, 0.28, projected);
}

static float3 turnedReflection(float3 radiance, float3 color, float3 point, float3 normal, float3 eye,
                               float roughness, constant StudioLighting &lighting, float4 visibility, float coverage, uint detail) {
    point = latheFrame(point, detail);
    normal = latheFrame(normal, detail);
    eye = latheFrame(eye, detail);
    const float radius = length(point.xy);
    const float2 tangent = float2(-point.y, point.x) / max(radius, 1e-5);
    const float footprint = max(fwidth(radius), 1e-5);
    const float width = 0.045 + 0.45 * roughness;
    const float3 lobes =
        lighting.keyTint.rgb * visibility.x * turnedLight(normal, eye, tangent, width, lighting.keyDirection, detail)
        + lighting.fillTint.rgb * visibility.y * turnedLight(normal, eye, tangent, width, lighting.fillDirection, detail)
        + lighting.rimTint.rgb * visibility.z * turnedLight(normal, eye, tangent, width, lighting.rimDirection, detail);
    const float weight = smoothstep(0.45, 0.98, abs(normal.z)) * smoothstep(footprint, 6.0 * footprint, radius);
    const float3 turned = radiance * 0.31 + linearFromSRGB(saturate(color)) * lobes * (0.29 / width);
    return mix(radiance, turned, weight * lighting.reflections * (1.0 - coverage));
}

// MOD-82. A groove spreads the highlight across the tool marks, rather
// than uniformly around the reflection vector. Reconstruct its tangent in
// the same space as the lights from the two screenspace differentials.
static float precisionLobe(float3 halfway, float3 n, float3 t, float width, float4 lamp) {
    const float along = dot(halfway, t) / width;
    const float across = dot(halfway, cross(n, t)) / (width + 0.45);
    return exp(-along * along - across * across) * saturate(dot(n, lamp.xyz) * 1.45);
}

static float3 satinReflection(float3 p, float coordinate, float3 n, float3 eye, float roughness,
                              constant StudioLighting &lighting, float4 visibility) {
    float3 t = dfdx(p) * dfdy(coordinate) - dfdy(p) * dfdx(coordinate);
    t -= n * dot(t, n);
    t *= rsqrt(max(1.0e-25, dot(t, t)));
    const float width = 0.047 + roughness * 0.24;
    const float3 k = eye + lighting.keyDirection.xyz;
    const float3 f = eye + lighting.fillDirection.xyz;
    const float3 r = eye + lighting.rimDirection.xyz;
    return (0.19 / width) * (
          visibility.x * lighting.keyTint.rgb * precisionLobe(k, n, t, width, lighting.keyDirection)
        + visibility.y * lighting.fillTint.rgb * precisionLobe(f, n, t, width, lighting.fillDirection)
        + visibility.z * lighting.rimTint.rgb * precisionLobe(r, n, t, width, lighting.rimDirection));
}

// Varnish and kiln-fired enamel catch a second, neutral reflection.
// Use the smooth outer normal for this layer, even on an engraved base.
static float3 precisionCoat(float3 undercoat, float3 n, float3 eye, float reflectivity, float mmPerPixel,
                            constant StudioLighting &lighting, float4 visibility, float4 scene) {
    const float3 ray = reflect(-eye, n);
    const float grazing = 1.0 - saturate(dot(n, eye));
    const float edge = 0.044 + 0.956 * powr(grazing, 5.0);
    const float closeUp = 1.0 - smoothstep(0.03, 0.22, mmPerPixel);
    const float feather = mix(0.07, 0.018, closeUp);
    const float key = studioSoftbox(ray, lighting.keyDirection.xyz, lighting.softboxExtents.xy, lighting.softboxDirection, feather);
    const float fill = studioSoftbox(ray, lighting.fillDirection.xyz, lighting.softboxExtents.zw, lighting.softboxDirection, feather);
    const float strip = studioSoftbox(ray, lighting.rimDirection.xyz, float2(0.045, 1.1), lighting.softboxDirection, 0.028);
    float3 specular = visibility.w * studioMetalRoom(ray, 0.09, lighting)
                    + 4.0 * key * visibility.x * lighting.keyTint.rgb
                    + 3.2 * fill * visibility.y * lighting.fillTint.rgb
                    + 6.0 * strip * closeUp * visibility.z * lighting.rimTint.rgb;
    return mix(undercoat, mix(specular, scene.rgb, scene.a), reflectivity * lighting.reflections * edge);
}

static float volumeGrain(float3 coordinate) {
    const float3 footprint = fwidth(coordinate);
    const float fade = 1.0 - smoothstep(0.32, 0.95, max3(footprint.x, footprint.y, footprint.z));
    if (fade == 0.0) { return 0.0; }
    const uint3 cell = as_type<uint3>(int3(floor(coordinate)));
    const float3 t = smoothstep(0.0, 1.0, fract(coordinate));
    const uint dy = 0x9e3779b9u, dz = 0x85ebca6bu;
    const uint key = cell.x + cell.y * dy + cell.z * dz, next = key + 1u;
    const float4 c0 = float4(finishValue(key), finishValue(key + dy), finishValue(key + dz), finishValue(key + dy + dz));
    const float4 c1 = float4(finishValue(next), finishValue(next + dy), finishValue(next + dz), finishValue(next + dy + dz));
    const float4 alongX = mix(c0, c1, t.x);
    const float2 alongY = mix(alongX.xz, alongX.yw, t.y);
    return fade * mix(alongY.x, alongY.y, t.z);
}

static float3 zebraColor(float3 normal, float3 towardEye, float4 zebra) {
    const float phase = dot(reflect(-towardEye, normal), zebra.xyz) * (0.25 * zebra.w);
    const float footprint = max(fwidth(phase), 1e-5);
    const float edge = smoothstep(0.25 - 0.5 * footprint, 0.25 + 0.5 * footprint, abs(fract(phase + 0.5) - 0.5));
    return mix(float3(0.985, 0.966, 0.91), float3(0.045, 0.069, 0.10), mix(edge, 0.5, smoothstep(0.35, 0.75, footprint)));
}

static float3 draftColor(float3 normal, float4 draft) {
    const float slope = dot(normal, draft.xyz), width = fwidth(slope);
    const float2 excess = float2(slope, -slope) - draft.w;
    const float2 coverage = width > 1e-6 ? saturate(0.5 + excess / width) : step(float2(0), excess);
    const float3 amber = float3(247, 182, 67);
    const float3 tint = amber + coverage.x * (float3(32, 181, 159) - amber) + coverage.y * (float3(241, 107, 96) - amber);
    return tint * ((0.93 + 0.10 * dot(normal, float3(-0.2931977, -0.4607393, 0.8377078))) / 255.0);
}

static float3 incidentLight(float3 direction, float blur, float4 dome, texture2d<half> probe) {
    const float3 d = float3(dot(direction.xy, dome.xy), dot(direction.xy, float2(-dome.y, dome.x)), direction.z);
    if (dome.w == 4.0) {
        if (is_null_texture(probe)) return 0;
        constexpr sampler linearHDR(s_address::repeat, t_address::clamp_to_edge, filter::linear, mip_filter::linear);
        const float2 uv = float2(atan2(d.y, d.x) * (0.5 / M_PI_F) + 0.5, asin(clamp(d.z, -1.f, 1.f)) / M_PI_F + 0.5);
        return float3(probe.sample(linearHDR, uv, level(blur * 5.2)).rgb);
    }
    if (dome.w == 5.0) {
        const float3 sweep = mix(float3(0.027, 0.033, 0.055), float3(0.21, 0.32, 0.52), smoothstep(-0.3, 0.9, d.z));
        const float w = 0.029 + 0.30 * blur;
        const float3 slit = (d.x - float3(-0.52, -0.32, -0.12)) / w;
        const float warm = dot(exp(-slit * slit), float3(6.0, 14.0, 4.0)) * (0.029 / w)
                         * saturate(-2.0 * d.y) * exp(-2.8 * (d.z - 0.16) * (d.z - 0.16));
        const float cool = saturate(dot(d, float3(0.5863939, 0.7818585, 0.2117533)));
        const float p = 1.0 / (0.013 + blur * 0.45);
        const float silk = saturate(dot(d, float3(-0.2822163, 0.1881442, 0.9407209)));
        const float q = 1.0 / (0.07 + blur * 0.5);
        return sweep + warm * float3(1.0, 0.64, 0.29)
            + float3(0.40, 0.68, 1.00) * (0.16 * p * powr(cool, p))
            + float3(1.00, 0.95, 0.88) * (0.24 * q * powr(silk, q));
    }
    const float width = 0.01 + 0.36 * blur;
    const float sky = smoothstep(-width, width, d.z);
    if (dome.w == 3.0) {
        const float sun = saturate(dot(d, float3(-0.9202627, -0.2576736, 0.2944841)));
        const float exponent = 9.0 + 1.0 / (0.0008 + 0.10 * blur * blur);
        return mix(float3(0.10, 0.16, 0.20), mix(float3(1.35, 1.15, 1.0), float3(0.24, 0.53, 1.0), saturate(d.z)), sky)
             + float3(1, 0.72, 0.39) * (0.046 * exponent * powr(sun, exponent));
    }
    const bool warm = dome.w == 2.0;
    const float window = smoothstep(0.32 - width, 0.32 + width, abs(d.y))
                       * (1.0 - smoothstep(0.32 - width, 0.32 + width, abs(d.z - 0.31)));
    const float mullion = smoothstep(0.012 - width, 0.046 + width, abs(fract(d.x * 3.0) - 0.5));
    const float ceiling = smoothstep(0.89 - width, 0.89 + width, d.z);
    return mix(float3(0.035), float3(0.17), sky)
         + (warm ? float3(0.42, 0.6, 1.0) : float3(3.2, 3.0, 2.8)) * ceiling
         + (warm ? float3(6.5, 2.1, 0.50) : float3(2.6, 3.3, 4.5)) * window * mix(mullion, 0.86, blur) * (d.y < 0 ? 1.0 : 0.32);
}

// Trig-free cosine-weighted quadrature with continuous basis away from the south pole.
// Secondary traced bounces use a single pre-blurred hemisphere lookup.
static float3 domeLight(float3 n, float3 eye, float3 base, float2 surface, float4 dome,
                        float reflectionWeight, texture2d<half> probe, bool detailed) {
    float3 illumination = 0;
    if (surface.x < 1) {
        float3 diffuse;
        if (detailed) {
            const float a = 1.0 / max(1.e-6, 1.0 + n.z);
            const float3 u = n.z < -0.99999 ? float3(1, 0, 0) : float3(1 - n.x * n.x * a, -n.x * n.y * a, -n.x);
            const float3 v = cross(n, u);
            const float3 ring = 0.6 * n;
            const float3 diag = 0.69282032 * v; // 0.8 * sin(2*pi/3)
            diffuse = 0.25 * (incidentLight(n, 0.84, dome, probe)
                            + incidentLight(ring + 0.8 * u, 0.84, dome, probe)
                            + incidentLight(ring - 0.4 * u + diag, 0.84, dome, probe)
                            + incidentLight(ring - 0.4 * u - diag, 0.84, dome, probe));
        } else {
            diffuse = incidentLight(n, 0.95, dome, probe);
        }
        illumination = 0.26 * diffuse * base * (1.0 - surface.x);
    }
    if (reflectionWeight > 0) {
        const float3 specular = incidentLight(reflect(-eye, n), surface.y * surface.y, dome, probe);
        const float grazing = 1 - saturate(dot(n, eye));
        const float3 fresnel = mix(mix(float3(0.04), base, surface.x), float3(1), powr(grazing, 5.f));
        illumination += 0.52 * reflectionWeight * specular * fresnel;
    }
    return dome.z * illumination;
}

static float3 relief(float3 p, float3 n, float height) {
    const float3 u = cross(dfdy(p), n), v = cross(n, dfdx(p));
    const float det = dot(dfdx(p), u);
    const float3 grad = (dfdx(height) * u + dfdy(height) * v) * (sign(det) / max(1e-10, abs(det)));
    return normalize(n - grad);
}

static float4 decalInk(float3 local, constant SurfaceStyle &style, texture2d<half> logo, float opacity) {
    if (opacity == 0 || all(style.decalU.xyz == 0) || is_null_texture(logo)) return 0;
    const float2 uv = float2(dot(float4(local, 1), style.decalU), dot(float4(local, 1), style.decalV));
    const float2 dx = dfdx(uv), dy = dfdy(uv);
    constexpr sampler inkSampler(filter::linear, address::clamp_to_edge);
    if (any((abs(dx) + abs(dy)) * float2(logo.get_width(), logo.get_height()) > 1.2)) {
        const float2 a = 0.25 * (dx + dy), b = 0.25 * (dx - dy);
        return (0.25 * opacity) * float4(logo.sample(inkSampler, uv - a) + logo.sample(inkSampler, uv + a)
                                       + logo.sample(inkSampler, uv - b) + logo.sample(inkSampler, uv + b));
    }
    return float4(logo.sample(inkSampler, uv)) * opacity;
}

enum class SurfacePath { full, assembly, smoothAssembly };

static float4 viewportColor(Varying v, constant SurfaceStyle &style, constant float4 &section,
                            constant float4 &eye, constant StudioLighting &lighting,
                            float4 visibility, float4 reflectedScene, texture2d<half> probe, texture2d<half> logo,
                            float3 indirect = float3(0), SurfacePath path = SurfacePath::full) {
    if (dot(section, float4(v.cameraRelative, 1.0)) < 0.0) { discard_fragment(); }
    float4 overrideColor = style.tint;
    if (overrideColor.a == 2.0) {
        float stripe = fract((v.position.x + v.position.y) / 10.0);
        return float4(overrideColor.rgb * mix(0.68, 1.0, smoothstep(0.09, 0.22, stripe)), 1.0);
    }
    if (overrideColor.a > 0.0) { return overrideColor; }
    float3 color = overrideColor.a <= -1.0 ? overrideColor.rgb
        : (overrideColor.a < 0.0 ? mix(v.color.rgb, overrideColor.rgb, -overrideColor.a) : v.color.rgb);
    if (dot(v.normal, v.normal) == 0.0) { return float4(color, v.color.a); }

    float3 normal = normalize(v.normal);
    if (overrideColor.a == -2.0 && dot(normal, eye.xyz - v.cameraRelative * eye.w) < 0) normal = -normal;
    if (lighting.draft.w > 0.0) { return float4(draftColor(normal, lighting.draft), v.color.a); }
    if (lighting.zebra.w > 0.0) {
        return float4(zebraColor(normal, normalize(eye.xyz - v.cameraRelative * eye.w), lighting.zebra), v.color.a);
    }

    const float3 substrateNormal = normal;
    float groove = 0;
    float2 surface = style.response.xy;
    const float finishCode = path == SurfacePath::smoothAssembly ? 0.0 : style.response.w;
    const uint detail = uint(finishCode);
    if (detail != 0u) {
        const float frequency = style.response.z > 0 ? 1.0 / style.response.z : 1.0;
        const float3 grainPoint = v.color.rgb * frequency;
        switch (detail) {
        case 1u: {
            const float across = v.grainCoordinate * frequency, footprint = fwidth(across);
            const float grain = sin(19.0 * across) * (1.0 - smoothstep(0.06, 0.17, footprint))
                              + 0.6 * sin(47.0 * across + 1.3) * (1.0 - smoothstep(0.025, 0.067, footprint));
            color *= 1.0 + 0.055 * grain;
            break;
        }
        case 2u: {
            const float across = v.grainCoordinate * frequency, footprint = fwidth(across);
            const float grain = 0.70 * brushedGrain(across * 6.0, footprint * 6.0)
                              + 0.65 * brushedGrain(across * 15.0 + 37.0, footprint * 15.0)
                              + 0.75 * brushedGrain(across * 43.0 + 101.0, footprint * 43.0);
            color *= 1.0 + 0.048 * grain; surface.y -= 0.052 * grain;
            break;
        }
        case 3u: {
            const float3x3 rotation = float3x3(float3(1, 2, 2), float3(2, 1, -2), float3(-2, 2, -1));
            const float grain = 0.70 * volumeGrain(rotation * grainPoint * (7.5 / 3.0)) + 0.78 * volumeGrain(grainPoint * 22.0);
            color *= 1.0 + 0.11 * grain; surface.y -= 0.075 * grain;
            break;
        }
        case 4u: case 6u: case 7u: {
            const float3 position = latheFrame(grainPoint, detail);
            const float across = abs(latheFrame(normal, detail).z) > 0.5 ? length(position.xy) : position.z;
            const float footprint = fwidth(across);
            const float grain = 0.62 * brushedGrain(across * 2.4, footprint * 2.4)
                              + 0.86 * brushedGrain(across * 8.0, footprint * 8.0)
                              + 0.55 * sin(52.0 * across) * (1.0 - smoothstep(0.02, 0.06, footprint));
            color *= 1.0 + 0.098 * grain; surface.y -= 0.043 * grain;
            break;
        }
        case 5u: case 29u: {
            const float flake = 0.42 * volumeGrain(grainPoint * 4.0) + 0.88 * volumeGrain(grainPoint * 11.0);
            color *= 1.0 + 0.16 * flake; surface.y -= 0.10 * flake;
            break;
        }
        case 8u: {
            const float3 p = v.color.rgb;
            const float sand = volumeGrain(p * 3.7) + 0.65 * volumeGrain(p * 11.0 + 17.0);
            const float pits = smoothstep(0.44, 0.90, volumeGrain(p * 1.8));
            color *= 1.0 + 0.16 * sand - 0.23 * pits;
            normal = relief(p, normal, 0.025 * sand - 0.048 * pits);
            surface.y = clamp(surface.y + 0.1 * sand, 0.54, 0.94);
            break;
        }
        case 9u: case 10u: case 11u: {
            const uint axis = detail == 9u ? 4u : detail - 4u;
            const float3 p = latheFrame(v.color.rgb, axis);
            const float angle = atan2(p.y, p.x) * (0.5 / M_PI_F) * style.response.z;
            const float2 grooves = abs(fract(angle + float2(1, -1) * p.z / 1.85) - 0.5);
            const float crest = min(grooves.x, grooves.y);
            const float footprint = max3(fwidth(p.x), fwidth(p.y), fwidth(p.z));
            const float side = (1.0 - smoothstep(0.26, 0.64, abs(latheFrame(normal, axis).z)))
                             * (1.0 - smoothstep(0.19, 0.75, footprint));
            color *= mix(1.0, 0.71 + 0.32 * smoothstep(0.0, 0.19, crest), side);
            normal = relief(v.color.rgb, normal, side * 0.38 * min(0.40, crest));
            break;
        }
        case 14u: {
            const float fine = volumeGrain(grainPoint * 3.7);
            const float film = smoothstep(-0.35, 0.35, volumeGrain(grainPoint * 0.38) + 0.56 * volumeGrain(grainPoint * 1.1) + 0.32 * fine);
            color *= mix(float3(1.04, 1.0, 0.91), float3(0.43, 0.61, 0.62), film);
            surface.x *= 1.0 - 0.84 * film; surface.y = mix(surface.y, 0.84, film);
            normal = relief(v.color.rgb, normal, 0.026 * fine * film);
            break;
        }
        case 15u: {
            const float grain = volumeGrain(grainPoint * 6.1);
            color *= 0.91 + 0.09 * grain; surface = mix(surface, float2(0.56, 0.36 + 0.12 * grain), 0.42);
            break;
        }
        case 16u: {
            const float across = v.grainCoordinate * frequency * 12.0;
            surface.y *= 0.30 + 0.045 * brushedGrain(across, fwidth(across));
            break;
        }
        case 17u: {
            const float t = v.grainCoordinate + 0.012 * volumeGrain(grainPoint * 0.75);
            const float grain = brushedGrain(27 * t, fwidth(t) * 27) + 0.54 * brushedGrain(65 * t, fwidth(t) * 65);
            normal = relief(v.color.rgb, normal, 0.0018 * grain);
            surface.y += 0.045 * grain; color *= 1 + 0.065 * grain;
            break;
        }
        case 18u: {
            const float wave = volumeGrain(grainPoint * float3(0.34, 0.61, 1.70));
            normal = relief(v.color.rgb, normal, 0.065 * wave); color *= 1.0 + 0.15 * wave;
            break;
        }
        case 19u: {
            const float frost = volumeGrain(grainPoint * 9.2);
            normal = relief(v.color.rgb, normal, 0.007 * frost); color *= 1 + 0.08 * frost;
            break;
        }
        case 20u: {
            const float3 view = normalize(eye.xyz - v.cameraRelative * eye.w);
            const float wave = volumeGrain(grainPoint * 0.095) + 0.22 * volumeGrain(grainPoint * 0.4);
            const float facing = saturate(dot(normal, view));
            const float optical = 2 * (380 + 154 * wave) * sqrt(1.47 * 1.47 - 1 + facing * facing);
            color *= 1.0 + 0.18 * cos((2 * M_PI_F * optical) / float3(650, 530, 460));
            normal = relief(v.color.rgb, normal, 0.024 * wave);
            break;
        }
        case 21u: {
            const float patina = volumeGrain(grainPoint * float3(0.055, 0.85, 0.43));
            const float pits = smoothstep(0.52, 0.85, volumeGrain(grainPoint * 4.2) - patina * 0.18);
            const float t = v.grainCoordinate * 7 + patina * 0.35;
            const float polish = 0.54 * patina + 0.8 * brushedGrain(t, fwidth(t));
            color *= float3(1.035, 1.055, 1.08) + 0.082 * polish - 0.16 * pits;
            surface.y = 0.385 - 0.055 * polish + 0.125 * pits;
            normal = relief(v.color.rgb, normal, -0.005 * pits + 0.0018 * polish);
            break;
        }
        case 22u: case 23u: {
            const float2 p = dominantPlane(grainPoint);
            if (detail == 22u) {
                const float sweep = (p.x + 0.014 * p.y * p.y) / 0.58;
                const float cut = cos(sweep * (2 * M_PI_F)) * (1 - smoothstep(0.24, 0.55, fwidth(sweep)));
                surface.y += 0.042 * cut; normal = relief(v.color.rgb, normal, 0.007 * cut);
            } else {
                const float2 lines = float2(p.x + p.y, p.x - p.y) / 2.35;
                const float2 aa = max(fwidth(lines) * 0.5, 0.012);
                const float2 grooves = smoothstep(0.06 - aa, 0.06 + aa, abs(fract(lines) - 0.5));
                const float etched = (1 - grooves.x * grooves.y) * (1 - smoothstep(0.2, 0.48, max(aa.x, aa.y)));
                color *= 1.0 - 0.58 * etched; surface.y += 0.18 * etched;
                normal = relief(v.color.rgb, normal, -0.052 * etched);
            }
            break;
        }
        case 24u: case 30u: {
            const float2 panel = dominantPlane(grainPoint);
            const float angle = fract(style.response.w) * M_PI_F;
            const float2 dir = float2(cos(angle), sin(angle));
            const float2 uv = float2(dot(panel, dir), dot(panel, float2(-dir.y, dir.x)));
            if (detail == 24u) {
                const float2 texel = uv / 3.15;
                const float footprint = max(fwidth(texel.x), fwidth(texel.y));
                const float weight = 1.0 - smoothstep(0.25, 0.94, footprint);
                const float2 cell = floor(texel);
                const bool warp = fract((cell.x - cell.y) * 0.25) < 0.5;
                const float crosswise = warp ? texel.x : texel.y;
                const float crown = sin(M_PI_F * fract(crosswise));
                const float filament = cos(crosswise * 44.0) * (1.0 - smoothstep(0.04, 0.16, footprint));
                const float sheen = (warp ? 0.26 : -0.20) + 0.38 * (crown - 0.65) + 0.09 * filament;
                color *= 1.0 + weight * sheen; surface.y -= 0.12 * weight * sheen;
                normal = relief(v.color.rgb, normal, 0.043 * weight * crown);
            } else {
                const float t = uv.y * 1.7 + 0.032 * sin(uv.x * 0.6);
                const float cut = cos(2.0 * M_PI_F * t) * (1.0 - smoothstep(0.2, 0.58, fwidth(t)));
                surface.y += 0.077 * cut; normal = relief(v.color.rgb, normal, 0.011 * cut);
            }
            break;
        }
        case 26u: {
            const float scuff = volumeGrain(grainPoint * float3(0.62, 0.11, 0.11));
            const float fleck = volumeGrain(grainPoint * 2.2);
            color *= 1.0 + 0.17 * scuff + 0.09 * fleck; surface.y += 0.09 * scuff;
            normal = relief(v.color.rgb, normal, 0.021 * fleck);
            break;
        }
        case 28u: {
            const float forging = volumeGrain(grainPoint * 1.8) + 0.56 * volumeGrain(grainPoint * 6.1);
            surface.y += 0.09 * forging; normal = relief(v.color.rgb, normal, 0.016 * forging);
            break;
        }
        case 41u: case 42u: {
            const float fine = volumeGrain(grainPoint * 3.5);
            normal = relief(v.color.rgb, normal, (detail == 41u ? 0.004 : 0.010) * fine);
            surface.y = saturate(surface.y + 0.022 * fine);
            color *= 1 + (detail == 41u ? 0.012 : 0.043) * fine;
            break;
        }
        case 40u: case 31u: case 32u: case 36u: case 37u: {
            float3 p = style.response.z == -2 ? grainPoint.zxy : (style.response.z == -1 ? grainPoint.yzx : grainPoint);
            if (detail == 40u) {
                const float a = fract(style.response.w) * M_PI_F;
                p.xy = float2(p.x * cos(a) - p.y * sin(a), p.y * cos(a) + p.x * sin(a));
            }
            const float wander = volumeGrain(p * float3(0.007, 0.023, 0.021));
            const float t = (length(p.yz + float2(12.0, 39.0)) + 4.2 * wander) * (detail == 31u ? 1.65 : 2.5);
            const float ring = sin(t) * (1 - smoothstep(0.8, 3.0, fwidth(t)));
            const float pore = volumeGrain(p * float3(0.08, 1.2, 1.2));
            color *= 1 + 0.15 * ring + 0.19 * pore + 0.24 * wander;
            if (detail >= 36u) { color *= 1 + float3(0.28, 0.48, 0.52) * volumeGrain(p * float3(0.005, 0.14, 0.20)); }
            surface.y += (detail == 37u ? 0.009 : 0.04) * pore;
            break;
        }
        case 33u: {
            const float oxide = smoothstep(0.06, 0.47, volumeGrain(grainPoint * 0.080) + 0.37 * volumeGrain(grainPoint * 1.1));
            color = mix(color, float3(0.18, 0.33, 0.26), oxide * 0.72);
            surface = mix(surface, float2(0.26, 0.75), oxide);
            break;
        }
        case 39u: {
            // Pebbled leather with fine broken creases in object space.
            const float grain = volumeGrain(grainPoint * 1.95);
            const float pore = volumeGrain(grainPoint * 7.1);
            const float creases = exp(-38.0 * grain * grain);
            const float visible = 1 - smoothstep(0.20, 1.3, length(fwidth(grainPoint)));
            color *= 1 + visible * (0.25 * grain - 0.33 * creases + 0.14 * pore);
            surface.y = saturate(surface.y + visible * (0.15 * creases + 0.06 * pore));
            normal = relief(v.color.rgb, normal, visible * (0.057 * grain - 0.022 * creases + 0.007 * pore));
            break;
        }
        case 34u: case 38u: {
            const float pores = volumeGrain(grainPoint * 1.3);
            color *= 1 + 0.22 * pores + 0.16 * volumeGrain(grainPoint * 0.09);
            normal = relief(v.color.rgb, normal, 0.085 * pores);
            if (detail == 38u) {
                const float2 uv = abs(normal.z) > abs(normal.x) ? grainPoint.xy : grainPoint.yz;
                const float seam = abs(fract(uv.x / 24.0) - 0.5) * 24.0;
                const float stitch = length(float2(abs(seam - 1.5), max(abs(fract(uv.y / 4.2) - 0.5) * 4.2 - 1.1, 0.0)));
                const float visible = 1.0 - smoothstep(0.35, 1.9, max(fwidth(uv.x), fwidth(uv.y)));
                color *= 1.0 - visible * (0.36 * exp(-seam * seam) + 0.44 * (1.0 - smoothstep(0.18, 0.53, stitch)));
            }
            break;
        }
        case 35u: {
            const float3 t = grainPoint * 8.5;
            const float3 weave = sin(t) * (1 - smoothstep(0.7, 3.0, fwidth(t)));
            const float weaveHeight = dot(weave, weave.yzx);
            normal = relief(v.color.rgb, normal, 0.014 * weaveHeight);
            color *= 1 + 0.078 * weaveHeight + 0.07 * volumeGrain(grainPoint * 0.61);
            break;
        }
        case 43u: case 44u: {
            const float a = fract(style.response.w) * M_PI_F;
            const float2 p = dominantPlane(grainPoint);
            const float2 axis = float2(cos(a), sin(a));
            const float along = dot(p, axis);
            groove = dot(p, float2(-axis.y, axis.x));
            const float spacing = detail == 43u ? 9.0 : 17.0;
            const float across = groove * spacing;
            const float pixel = fwidth(across);
            const float striae = brushedGrain(across, pixel) + 0.54 * brushedGrain(2.7 * across, 2.7 * pixel);
            // Sparse hairlines break up into short runs. Suppress them before
            // the individual edges become narrower than the pixel footprint.
            const float s = across + 0.18 * along;
            const float width = fwidth(s);
            const float cut = 1.0 - smoothstep(0.02, 0.10 + width, abs(fract(s) - 0.5));
            const float stop = smoothstep(0.32, 0.7, brushedGrain(along * 0.39 + 61 * floor(s), 0.05));
            const float scratch = cut * stop * (1 - smoothstep(0.09, 0.32, width));
            normal = relief(v.cameraRelative, normal, (0.0010 * striae - 0.0036 * scratch) / frequency);
            color *= 1 + 0.052 * striae - 0.12 * scratch;
            surface.y += 0.04 * striae + 0.16 * scratch;
            break;
        }
        case 46u: {
            // Crosscut foil under glass. Separate its normal from the glaze
            // reflection, fade the cut spacing at distance, avoid radial rings
            // on tiny insets and use continuous object coordinates on bezels.
            const float3 p = grainPoint;
            const float2 phase = float2(16.0 * p.x + 11.0 * p.y + 8.5 * p.z + 1.6 * sin(2.1 * p.y),
                                        16.0 * p.y - 11.0 * p.x + 9.5 * p.z + 1.6 * sin(2.1 * p.x));
            const float2 waves = sin(phase) * (1.0 - smoothstep(0.65, 2.7, fwidth(phase)));
            const float foil = waves.x + waves.y;
            normal = relief(v.cameraRelative, normal, 0.003 * foil / frequency);
            surface.y += 0.015 * foil;
            color *= 1.0 + 0.025 * foil;
            break;
        }
        case 45u: {
            // Interleaved sinusoidal rings on a dial.
            const float2 p = dominantPlane(grainPoint);
            const float r = length(p);
            const float pixel = length(fwidth(p));
            const float fade = smoothstep(pixel, 7.0 * pixel + 1e-5, r);
            const float phi = atan2(p.y, p.x + 1e-6);
            const float wave = sin(12.0 * phi) * min(1.0, 0.22 * r);
            const float2 phase = r * 10.5 + float2(4.2, -4.2) * wave;
            const float2 waves = sin(phase) * (1.0 - smoothstep(0.6, 2.8, fwidth(phase)));
            const float corrugation = fade * (waves.x + waves.y);
            normal = relief(v.cameraRelative, normal, 0.011 * corrugation / frequency);
            surface.y += 0.026 * corrugation;
            color *= 1.0 + 0.054 * corrugation;
            break;
        }
        case 47u: {
            const float a = fract(style.response.w) * M_PI_F;
            float3 p = grainPoint;
            p.xy = float2(dot(p.xy, float2(cos(a), sin(a))), dot(p.xy, float2(-sin(a), cos(a))));
            const float figure = volumeGrain(p * float3(0.023, 0.067, 0.089));
            const float curl = volumeGrain(p * float3(0.075, 0.27, 0.33));
            const float ring = length(p.yz + float2(72, 31)) * 2.5 + 7.1 * figure + 0.55 * curl;
            const float grain = sin(ring) * (1 - smoothstep(0.6, 2.7, fwidth(ring)));
            const float pore = volumeGrain(p * float3(0.25, 4.8, 4.8))
                             * (1 - smoothstep(0.08, 0.28, length(fwidth(p))));
            const float fiber = volumeGrain(p * float3(0.067, 1.85, 1.8))
                              * (1 - smoothstep(0.22, 0.66, length(fwidth(p))));
            color *= 0.96 + float3(0.26, 0.36, 0.41) * figure
                   + 0.075 * grain + 0.105 * curl + 0.18 * pore + 0.135 * fiber;
            normal = relief(v.cameraRelative, normal, 0.004 * (fiber + pore) / frequency);
            surface.y += 0.04 * pore;
            break;
        }
        default: break;
        }
        if (detail >= 43u) surface.y = clamp(surface.y, 0.01, 1.0);
        else if (style.response.z > 0) surface.y = clamp(surface.y, 0.01, 1.0);
    }

    const bool decals = path == SurfacePath::full;
    const float4 ink = decals ? decalInk(v.color.rgb, style, logo, lighting.printResponse.y) : float4(0);
    if (lighting.printResponse.z == 0) color = ink.rgb + color * (1 - ink.a);
    if (lighting.enabled != 0.0 && surface.y > 0.0) {
        const float3 towardEye = normalize(eye.xyz - v.cameraRelative * eye.w);
        if (lighting.enabled == 2.0) {
            const float3 pen = float3(0.07, 0.14, 0.22);
            const float key = dot(normal, lighting.keyDirection.xyz) * visibility.x;
            const float band = 0.42 * smoothstep(-0.25, -0.20, key) + 0.58 * smoothstep(0.45, 0.5, key);
            const float hatch = 1.0 - smoothstep(0.02, 0.19, abs(fract((v.position.x + v.position.y) / 9.0) - 0.5));
            const float3 wash = mix(mix(pen, color, 0.45), mix(color, float3(0.98, 0.975, 0.95), 0.68), band);
            float3 plate = mix(pen, wash, smoothstep(0.035, 0.09, abs(dot(normal, towardEye))) * (1.0 - 0.58 * hatch * (1.0 - band)));
            if (lighting.printResponse.z > 0) plate = ink.rgb + plate * (1 - ink.a);
            return float4(saturate(plate * sqrt(lighting.exposure)), v.color.a);
        }
        float3 radiance = studioRadiance(color, normal, towardEye, float4(surface, style.response.z, finishCode),
                                         lighting, visibility, reflectedScene, v.cameraRelative, probe, indirect, true, style.optical.y);
        if (detail == 4u || detail == 6u || detail == 7u) {
            radiance = turnedReflection(radiance, color, v.color.rgb, normal, towardEye, surface.y,
                                        lighting, visibility, reflectedScene.a, detail);
        }
        if (detail == 43u || detail == 44u) {
            const float3 shimmer = satinReflection(v.cameraRelative, groove, normal, towardEye, surface.y, lighting, visibility);
            const float k = style.optical.y * lighting.reflections * surface.x * (1 - reflectedScene.a);
            radiance = mix(radiance, 0.57 * radiance + linearFromSRGB(saturate(color)) * shimmer, k);
        } else if (detail == 46u || detail == 47u) {
            radiance = precisionCoat(radiance, substrateNormal, towardEye, style.optical.y,
                                     length(fwidth(v.cameraRelative)), lighting, visibility, reflectedScene);
        }
        const float finish = lighting.printResponse.z;
        if (decals && ink.a > 0 && finish > 0) {
            const float4 response = finish == 1 ? float4(0, 0.86, 0, 0) : (finish == 2 ? float4(0.05, 0.24, 0, 0) : float4(0.97, 0.18, 0, 0));
            radiance = mix(radiance, studioRadiance(ink.rgb / ink.a, normal, towardEye, response, lighting,
                                                    visibility, reflectedScene, v.cameraRelative, probe, indirect), ink.a);
        }
        float alpha = v.color.a;
        if (style.optical.x < 1) {
            const float cosine = dot(normal, towardEye);
            if (cosine <= 0) discard_fragment();
            alpha *= mix(style.optical.x, 1.0, powr(1.0 - saturate(cosine), 4.0));
        }
        if (detail == 12u || detail == 13u || detail == 18u || detail == 19u) {
            const float facing = dot(normal, towardEye);
            if (facing <= 0) discard_fragment();
            const bool grease = detail == 18u;
            const float density = grease ? 0.48 : (detail == 19u ? 0.68 : (detail == 13u ? 0.36 : 0.14));
            const float edge = powr(1.0 - saturate(facing), 3.0);
            const float glint = saturate(max3(radiance.x, radiance.y, radiance.z) - 0.72);
            const float coverage = finish > 0 ? ink.a : 0;
            alpha = mix(saturate(density + 0.86 * edge + (detail == 19u ? 0.08 : 0.5) * glint), 1.0, coverage);
            radiance += (grease ? float3(1.0, 0.60, 0.09) : float3(0.76, 0.92, 1.0)) * (edge * (1.0 - coverage));
        }
        return float4(studioDisplayColor(radiance * lighting.exposure, lighting.printResponse.x), alpha);
    }

    const float3 lightDirection = float3(-0.2931977, -0.4607393, 0.8377078);
    const float diffuse = saturate(dot(normal, lightDirection));
    const float metallic = surface.x, roughness = surface.y;
    if (roughness == 0.0) { return float4(color * (0.38 + 0.62 * diffuse), v.color.a); }
    const float3 towardEye = normalize(eye.xyz - v.cameraRelative * eye.w);
    float3 halfDirection = lightDirection + towardEye;
    halfDirection *= rsqrt(max(1e-6, dot(halfDirection, halfDirection)));
    const float highlight = powr(saturate(dot(normal, halfDirection)), mix(100.0, 7.0, roughness));
    const float grazing = 1.0 - saturate(dot(normal, towardEye));
    float3 shaded = color * (0.42 + mix(0.55, 0.34, metallic) * diffuse)
                  + mix(float3(0.055), color, metallic) * (0.55 * highlight + 0.20 * grazing * grazing);
    const float3 reflected = reflect(-towardEye, normal);
    const float softness = 0.05 + 0.32 * roughness;
    const float keyStrip = 1.0 - smoothstep(0.04, 0.04 + softness, abs(reflected.z - 0.56));
    const float rimStrip = 1.0 - smoothstep(0.015, 0.015 + softness, abs(reflected.z + 0.23));
    shaded += color * (0.10 + 0.07 * saturate(normal.z))
            + mix(float3(0.42), color, metallic * 0.65) * ((keyStrip * 0.42 + rimStrip * 0.28) * (1.0 - roughness));
    if (detail == 0u) shaded += style.response.z * color * (0.35 + 0.65 * saturate(dot(normal, towardEye)));
    return float4(saturate(shaded), v.color.a);
}

fragment float4 viewportFragment(Varying v [[stage_in]], constant SurfaceStyle &style [[buffer(0)]],
                                 constant float4 &section [[buffer(1)]], constant float4 &eye [[buffer(2)]],
                                 constant StudioLighting &lighting [[buffer(3)]], texture2d<half> probe [[texture(1)]], texture2d<half> logo [[texture(2)]]) {
    return viewportColor(v, style, section, eye, lighting, float4(1), float4(0), probe, logo);
}

fragment float4 assemblyFragment(Varying v [[stage_in]], constant SurfaceStyle *styles [[buffer(0)]],
                                 constant float4 &section [[buffer(1)]], constant float4 &eye [[buffer(2)]],
                                 constant StudioLighting &lighting [[buffer(3)]], texture2d<half> probe [[texture(1)]], texture2d<half> logo [[texture(2)]]) {
    // Assembly batches exclude decals. Specialize smooth finishes so their
    // fragments can bypass the procedural texture and relief code.
    if (styles[v.body].response.w == 0) {
        return viewportColor(v, styles[v.body], section, eye, lighting, float4(1), float4(0), probe, logo, float3(0), SurfacePath::smoothAssembly);
    }
    return viewportColor(v, styles[v.body], section, eye, lighting, float4(1), float4(0), probe, logo, float3(0), SurfacePath::assembly);
}

struct StudioTraceVertex {
    float4 position;
    float4 normalAndBody;
};

kernel void studioTraceVertices(const device Vertex *vertices [[buffer(0)]],
                                const device uint *indices [[buffer(1)]],
                                const device float4 *origins [[buffer(2)]],
                                device StudioTraceVertex *output [[buffer(3)]],
                                constant float4 &rotation [[buffer(4)]],
                                constant uint2 &bodyAndStart [[buffer(5)]],
                                uint i [[thread_position_in_grid]]) {
    const Vertex v = vertices[indices[i]];
    const float3 p = rotatePreview(as_type<float3>(v.positionAndOrigin.xyz), rotation) + origins[v.positionAndOrigin.w].xyz;
    output[bodyAndStart.y + i] = {float4(p, 1), float4(rotatePreview(v.normal.xyz, rotation), float(bodyAndStart.x))};
}

static raytracing::ray studioRay(float3 origin, float3 direction, float4 plane, float epsilon, float reach = INFINITY) {
    const float rate = dot(plane.xyz, direction);
    const float limit = rate < 0 ? max(epsilon, -plane.w / rate) : INFINITY;
    return raytracing::ray(origin, direction, epsilon, min(limit, reach));
}

static float3 studioHitNormal(const device StudioTraceVertex *tri, float2 uv) {
    return normalize(tri[0].normalAndBody.xyz * (1 - uv.x - uv.y)
                   + tri[1].normalAndBody.xyz * uv.x + tri[2].normalAndBody.xyz * uv.y);
}

struct TraceSurface {
    float3 point, normal, origin;
    float4 plane;
    float bias;
    SurfaceStyle material;
};

static TraceSurface studioHitSurface(const device StudioTraceVertex *vertices, const device SurfaceStyle *materials,
                                     uint primitiveID, float2 uv, float distance, float3 rayOrigin, float3 rayDir, float4 plane) {
    const device StudioTraceVertex *tri = vertices + 3 * primitiveID;
    const float3 normal = studioHitNormal(tri, uv);
    const float3 point = rayOrigin + distance * rayDir;
    const float bias = traceBias(point);
    const float3 origin = point + normal * bias;
    return {point, normal, origin, float4(plane.xyz, plane.w + dot(plane.xyz, origin - rayOrigin)), bias,
            materials[uint(tri[0].normalAndBody.w)]};
}

static float4 studioLightVisibility(raytracing::primitive_acceleration_structure scene,
                                    constant StudioLighting &lighting, float3 n, float3 origin,
                                    float4 plane, float epsilon, float phase, uint samples) {
    if (samples == 0) { return float4(1); }
    raytracing::intersector<raytracing::triangle_data> tracer;
    tracer.assume_geometry_type(raytracing::geometry_type::triangle);
    tracer.accept_any_intersection(true);
    float4 visibility = 1;
    const float3 tints[] = {lighting.keyTint.rgb, lighting.fillTint.rgb, lighting.rimTint.rgb};
    const float4 lights[] = {lighting.keyDirection, lighting.fillDirection, lighting.rimDirection};
    const float pass = lighting.printResponse.w;
    const float offset = pass > 0 ? fract(phase * 0.15915494 + pass * 0.137) : 0.5;
    const float invSamples = 1.0 / float(samples);
    const bool crisp = samples == 1 && lighting.shadowSpread == 0;
    for (uint i = 0; i < 3; ++i) {
        const float3 light = lights[i].xyz;
        if (!any(tints[i] > 0) || dot(light, n) <= 0) { continue; }
        if (crisp) {
            const auto hit = tracer.intersect(studioRay(origin, light, plane, epsilon), scene);
            visibility[i] = hit.type == raytracing::intersection_type::triangle ? 0.0 : 1.0;
            continue;
        }
        const float3 horizontal = normalize(float3(-light.y, light.x, 0));
        const float3 vertical = cross(light, horizontal);
        const float spreadScale = 0.58 * lighting.shadowSpread * lights[i].w;
        float blocked = 0, total = 0;
        for (uint j = 0; j < samples; ++j) {
            const float angle = phase + float(j) * 2.3999632;
            const float radius = spreadScale * sqrt((float(j) + offset) * invSamples);
            const float3 sample = normalize(light + radius * (cos(angle) * horizontal + sin(angle) * vertical));
            const float cosine = dot(n, sample);
            if (cosine <= 0) { continue; }
            total += cosine;
            if (tracer.intersect(studioRay(origin, sample, plane, epsilon), scene).type == raytracing::intersection_type::triangle) {
                blocked += cosine;
            }
        }
        visibility[i] = 1.0 - blocked / max(total, 1e-6);
    }
    return visibility;
}

// Cheap visibility pass for dense opaque assemblies. Keep the section boundary
// identical to the shaded pass and exclude transmitting bodies.
fragment void studioDepthFragment(Varying v [[stage_in]], constant float4 &section [[buffer(1)]]) {
    if (dot(section, float4(v.cameraRelative, 1)) < 0) discard_fragment();
}

fragment float4 studioTraceFragment(Varying v [[stage_in]], constant SurfaceStyle &style [[buffer(0)]],
                                    constant float4 &section [[buffer(1)]], constant float4 &eye [[buffer(2)]],
                                    constant StudioLighting &lighting [[buffer(3)]],
                                    raytracing::primitive_acceleration_structure scene [[buffer(4)]],
                                    const device StudioTraceVertex *vertices [[buffer(5)]],
                                    const device SurfaceStyle *materials [[buffer(6)]],
                                    constant float4 &relativeOrigin [[buffer(7)]],
                                    texture2d<half> probe [[texture(1)]], texture2d<half> logo [[texture(2)]]) {
    if (dot(section, float4(v.cameraRelative, 1)) < 0) { discard_fragment(); }
    const float3 n = normalize(v.normal);
    const float3 towardEye = normalize(eye.xyz - v.cameraRelative * eye.w);
    const float3 point = v.cameraRelative + relativeOrigin.xyz;
    const float epsilon = traceBias(point);
    const float3 origin = point + n * epsilon;
    const float4 plane = float4(section.xyz, dot(section, float4(v.cameraRelative + n * epsilon, 1)));
    raytracing::intersector<raytracing::triangle_data> tracer;
    tracer.assume_geometry_type(raytracing::geometry_type::triangle);
    tracer.accept_any_intersection(false);
    const float3 tints[] = {lighting.keyTint.rgb, lighting.fillTint.rgb, lighting.rimTint.rgb};
    const float4 lights[] = {lighting.keyDirection, lighting.fillDirection, lighting.rimDirection};
    // Follow the transmitted path through closed, air-spaced optical elements.
    // Each intersection uses the original surface normal, including on exit.
    if (style.response.w == 12 || style.response.w == 13) {
        const float facing = dot(n, towardEye);
        if (facing <= 0) discard_fragment();
        const float4 coating = viewportColor(v, style, section, eye, lighting, float4(1), float4(0), probe, logo);
        float3 dir = -towardEye, location = point, normal = n, filter = 1;
        float index = 1, weight = 1;
        SurfaceStyle medium = style;
        for (uint step = 0; step < 14; ++step) {
            const bool entering = dot(normal, dir) < 0;
            const float3 outward = entering ? normal : -normal;
            const float next = entering ? (medium.response.w == 13 ? 1.49 : 1.52) : 1;
            const float3 bent = refract(dir, outward, index / next);
            if (dot(bent, bent) < 0.001) {
                dir = reflect(dir, outward);
            } else {
                const float ratio = (index - next) / (index + next);
                weight *= (1 - ratio * ratio) * (1 - powr(1 - saturate(-dot(dir, outward)), 5.0));
                dir = bent;
                index = next;
            }
            const float bias = traceBias(location);
            const float3 start = location + dir * bias;
            const float4 clip = float4(section.xyz, dot(section, float4(start - relativeOrigin.xyz, 1)));
            const auto hit = tracer.intersect(studioRay(start, dir, clip, bias), scene);
            if (hit.type != raytracing::intersection_type::triangle) return coating;
            if (index > 1) filter *= exp(-0.026 * hit.distance * (1 - saturate(medium.tint.rgb)));
            const TraceSurface part = studioHitSurface(vertices, materials, hit.primitive_id, hit.triangle_barycentric_coord,
                                                        hit.distance, start, dir, clip);
            medium = part.material;
            if (medium.response.w != 12 && medium.response.w != 13) {
                const float3 transmitted = studioRadiance(medium.tint.rgb, part.normal, -dir, medium.response,
                    lighting, float4(1), float4(0), part.point - relativeOrigin.xyz, probe, float3(0), false);
                const float3 outer = lighting.environment.w > 0 ?
                    incidentLight(reflect(-towardEye, n), style.response.y, lighting.environment, probe) * lighting.environment.z :
                    linearFromSRGB(coating.rgb);
                const float3 result = mix(outer, transmitted * filter, weight);
                return float4(studioDisplayColor(result * lighting.exposure, lighting.printResponse.x), 1);
            }
            location = part.point;
            normal = part.normal;
        }
        return coating;
    }
    if (style.response.w == 18 || style.response.w == 19)
        return viewportColor(v, style, section, eye, lighting, float4(1), float4(0), probe, logo);
    const float pass = lighting.printResponse.w;
    const float noise = interleavedNoise(v.position.xy);
    const float phase = 6.2831853 * fract(noise + pass * 0.61803399);
    float4 visibility = studioLightVisibility(scene, lighting, n, origin, plane, epsilon, phase, lighting.shadowSamples);

    float3 indirect = 0;
    if (pass > 0) {
        float3 throughput = 1, start = origin, normal = n;
        float4 clip = plane;
        float bias = epsilon;
        float2 random = fract(v.position.xy * float2(0.75487766, 0.56984029) + noise);
        for (uint depth = 0; depth < 3; ++depth) {
            const float2 step = depth == 0 ? float2(0.75487766, 0.56984029)
                              : (depth == 1 ? float2(0.41421356, 0.73205081) : float2(0.23606798, 0.64575131));
            random = fract(random.yx + step * pass);
            const float3 u = tangentAxis(normal);
            const float angle = random.x * (2 * M_PI_F);
            const float3 direction = sqrt(random.y) * (cos(angle) * u + sin(angle) * cross(normal, u))
                                   + sqrt(1.0 - random.y) * normal;
            const auto hit = tracer.intersect(studioRay(start, direction, clip, bias), scene);
            if (hit.type != raytracing::intersection_type::triangle) {
                if (depth > 0) {
                    float3 incoming = lighting.ambient;
                    if (lighting.environment.w > 0) {
                        incoming += 0.26 * lighting.environment.z * incidentLight(direction, 0.84, lighting.environment, probe);
                    }
                    indirect += throughput * incoming;
                }
                break;
            }
            if (depth == 0 && lighting.occlusionRadius >= 0) {
                visibility.w = lighting.occlusionRadius > epsilon ? smoothstep(0.0, lighting.occlusionRadius, hit.distance) : 0;
            }
            const TraceSurface surf = studioHitSurface(vertices, materials, hit.primitive_id, hit.triangle_barycentric_coord,
                                                       hit.distance, start, direction, clip);
            if (dot(surf.normal, direction) >= 0) { break; }
            throughput *= linearFromSRGB(saturate(surf.material.tint.rgb)) * (1 - 0.78 * surf.material.response.x);
            if (max3(throughput.r, throughput.g, throughput.b) < 0.002) { break; }
            start = surf.origin; normal = surf.normal; clip = surf.plane; bias = surf.bias;
            const float4 visible = studioLightVisibility(scene, lighting, normal, start, clip, bias, phase + angle, 1);
            for (uint k = 0; k < 3; ++k) {
                indirect += throughput * tints[k] * visible[k] * saturate(dot(lights[k].xyz, normal));
            }
        }
        if (lighting.occlusionRadius > 0) { indirect *= lighting.colorBounce; }
    } else if (lighting.occlusionRadius > epsilon) {
        raytracing::intersector<raytracing::triangle_data> shadowTracer;
        shadowTracer.assume_geometry_type(raytracing::geometry_type::triangle);
        shadowTracer.accept_any_intersection(true);
        const float3 u = tangentAxis(n), w = cross(n, u);
        float occlusion = 0;
        constexpr uint count = 32;
        for (uint i = 0; i < count; ++i) {
            const float angle = phase + float(i) * 2.3999632;
            const float t = (float(i) + 0.5) / float(count);
            const float3 direction = sqrt(t) * (cos(angle) * u + sin(angle) * w) + sqrt(1.0 - t) * n;
            const auto hit = tracer.intersect(studioRay(origin, direction, plane, epsilon, lighting.occlusionRadius), scene);
            if (hit.type == raytracing::intersection_type::triangle) {
                const float weight = 1.0 - smoothstep(0.0, lighting.occlusionRadius, hit.distance);
                occlusion += weight;
                if (lighting.colorBounce <= 0) { continue; }
                const TraceSurface surf = studioHitSurface(vertices, materials, hit.primitive_id, hit.triangle_barycentric_coord,
                                                           hit.distance, origin, direction, plane);
                if (dot(surf.normal, direction) >= 0) { continue; }
                const float3 albedo = linearFromSRGB(saturate(surf.material.tint.rgb)) * (1.0 - 0.5 * surf.material.response.x);
                float3 incoming = lighting.ambient;
                for (uint k = 0; k < 3; ++k) {
                    const float cosine = dot(lights[k].xyz, surf.normal);
                    if (!any(tints[k] > 0) || cosine <= 0) { continue; }
                    if (shadowTracer.intersect(studioRay(surf.origin, lights[k].xyz, surf.plane, surf.bias), scene).type == raytracing::intersection_type::none) {
                        incoming += cosine * tints[k];
                    }
                }
                indirect += weight * albedo * incoming;
            }
        }
        visibility.w = saturate(1.0 - occlusion / float(count));
        indirect *= lighting.colorBounce / float(count);
    }

    float4 bounce = 0;
    const float glossInk = lighting.printResponse.z >= 2 ? decalInk(v.color.rgb, style, logo, lighting.printResponse.y).a : 0;
    if (lighting.reflections > 0 && (style.response.x > 0 || glossInk > 0)) {
        const float3 axis = reflect(-towardEye, n);
        const float3 u = tangentAxis(axis), w = cross(axis, u);
        const uint count = lighting.reflectionSamples;
        const float invCount = 1.0 / float(count);
        const float offset = pass > 0 ? fract(noise + pass * 0.41421356) : 0.5;
        const float roughness = mix(style.response.w == 5.0 ? 0.10 : style.response.y,
                                    lighting.printResponse.z == 2 ? 0.24 : 0.18, glossInk);
        const float spread = roughness * roughness;
        float valid = 0;
        for (uint j = 0; j < count; ++j) {
            float3 direction = axis;
            if (count > 1 || pass > 0) {
                const float angle = phase + float(j) * 2.3999632;
                const float radius = spread * sqrt((float(j) + offset) * invCount);
                direction = normalize(axis + radius * (cos(angle) * u + sin(angle) * w));
                if (dot(direction, n) <= 0) { continue; }
            }
            valid += 1;
            const auto hit = tracer.intersect(studioRay(origin, direction, plane, epsilon), scene);
            if (hit.type == raytracing::intersection_type::triangle) {
                const TraceSurface s1 = studioHitSurface(vertices, materials, hit.primitive_id, hit.triangle_barycentric_coord,
                                                         hit.distance, origin, direction, plane);
                const float shadowPhase = phase + float(j) * 2.3999632;
                const float4 visible2 = studioLightVisibility(scene, lighting, s1.normal, s1.origin, s1.plane,
                                                              s1.bias, shadowPhase, lighting.reflectedShadowSamples);
                float4 nested = 0;
                if (lighting.reflectionDepth == 2 && s1.material.response.x > 0 && s1.material.response.y < 1
                    && dot(direction, s1.normal) < 0) {
                    const float3 direction2 = reflect(direction, s1.normal);
                    const auto hit2 = tracer.intersect(studioRay(s1.origin, direction2, s1.plane, s1.bias), scene);
                    if (hit2.type == raytracing::intersection_type::triangle) {
                        const TraceSurface s2 = studioHitSurface(vertices, materials, hit2.primitive_id, hit2.triangle_barycentric_coord,
                                                                 hit2.distance, s1.origin, direction2, s1.plane);
                        const float4 visible3 = studioLightVisibility(scene, lighting, s2.normal, s2.origin, s2.plane,
                                                                      s2.bias, shadowPhase + 1.618, lighting.reflectedShadowSamples);
                        nested = float4(studioRadiance(s2.material.tint.rgb, s2.normal, -direction2, s2.material.response,
                                                       lighting, visible3, float4(0), s2.point - relativeOrigin.xyz, probe, float3(0), false), 1);
                    }
                }
                bounce += float4(studioRadiance(s1.material.tint.rgb, s1.normal, -direction, s1.material.response, lighting,
                                                visible2, nested, s1.point - relativeOrigin.xyz, probe, float3(0), false), 1);
            }
        }
        bounce.rgb /= max(bounce.a, 1.0);
        bounce.a /= max(valid, 1.0);
    }
    return viewportColor(v, style, section, eye, lighting, visibility, bounce, probe, logo, indirect);
}

vertex float4 blueprintContourVertex(uint index [[vertex_id]]) {
    const float2 triangle[] = {float2(-1, -1), float2(3, -1), float2(-1, 3)};
    return float4(triangle[index], 0, 1);
}

static float studioDefocus(float depth, float4 projection, float4 lens) {
    if (depth >= 1.0) return 0;
    const float z = (depth - projection.y) / (projection.x - depth * projection.z);
    return min(lens.z, abs(z - lens.x) * lens.y / max(0.01, 1.0 + z * projection.z));
}

fragment float4 studioFocusFragment(float4 position [[position]], texture2d<float> image [[texture(0)]],
                                    depth2d<float> depth [[texture(1)]],
                                    constant float4 &projection [[buffer(0)]], constant float4 &lens [[buffer(1)]]) {
    const float2 maxPixel = float2(image.get_width(), image.get_height()) - 1.0;
    const uint2 pixel = uint2(position.xy);
    const float center = depth.read(pixel);
    const float radius = studioDefocus(center, projection, lens);
    float4 accumulated = image.read(pixel);
    const float search = max(radius, lens.z * 0.25);
    // Early-out for background and in-focus pixels with no nearby out-of-focus foreground bleed.
    if (radius <= 0.25) {
        const float r1 = max(1.0, 0.35 * search), r2 = max(1.0, 0.85 * search) * 0.70710678;
        const float2 probes[8] = {
            float2(r1, 0), float2(-r1, 0), float2(0, r1), float2(0, -r1),
            float2(r2, r2), float2(-r2, r2), float2(r2, -r2), float2(-r2, -r2)
        };
        bool bleed = false;
        for (int i = 0; i < 8; ++i) {
            const float d = depth.read(uint2(clamp(position.xy + probes[i], float2(0), maxPixel)));
            if (d < center - 0.0001 && studioDefocus(d, projection, lens) > 0.25) { bleed = true; break; }
        }
        if (!bleed) return accumulated;
    }
    float total = 1.0;
    const int taps = radius > 4.0 ? 60 : 36;
    const float invTaps = 1.0 / float(taps);
    for (int i = 0; i < taps; ++i) {
        const float angle = i * 2.39996323;
        const float distance = search * sqrt((i + 0.5) * invTaps);
        const uint2 p = uint2(clamp(position.xy + distance * float2(cos(angle), sin(angle)), float2(0), maxPixel));
        const float d = depth.read(p);
        const float reach = d < center - 0.0001 ? studioDefocus(d, projection, lens) : radius;
        if (reach <= 0.25 || reach <= distance - 0.6) { continue; }
        const float weight = smoothstep(distance - 0.6, distance + 0.6, reach) * smoothstep(0.25, 1.0, reach);
        const float4 sampleColor = image.read(p);
        const float luma = dot(sampleColor.rgb, float3(0.2126, 0.7152, 0.0722));
        const float contribution = weight * (1.0 + 1.25 * smoothstep(0.74, 1.0, luma) * smoothstep(1.0, 5.0, reach));
        accumulated += sampleColor * contribution;
        total += contribution;
    }
    return accumulated / total;
}

fragment float4 studioBackdropFragment(float4 position [[position]],
                                       constant float4 &start [[buffer(0)]],
                                       constant float4 &end [[buffer(1)]],
                                       constant float &bias [[buffer(2)]]) {
    const float amount = saturate(dot(position.xy, float2(start.w, end.w)) + bias);
    return float4(mix(start.rgb, end.rgb, amount) + (interleavedNoise(position.xy) - 0.5) / 255.0, 1);
}

struct BlueprintStroke {
    float4 position [[position]];
    float2 strokePosition [[sample_no_perspective]];
    float3 lengthRadiusFringe [[flat]];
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
                                             constant float4 &rotation [[buffer(6)]],
                                             uint corner [[vertex_id]], uint segment [[instance_id]]) {
    const uint4 a = vertices[2 * segment].positionAndOrigin, b = vertices[2 * segment + 1].positionAndOrigin;
    const float3 start = rotatePreview(as_type<float3>(a.xyz), rotation) + origins[originStart + a.w].xyz;
    const float3 end = rotatePreview(as_type<float3>(b.xyz), rotation) + origins[originStart + b.w].xyz;
    const float4 firstClip = camera * float4(start, 1), lastClip = camera * float4(end, 1);
    const float2 pixelsPerClip = viewportAndRadius.xy * 0.5;
    const float2 delta = (lastClip.xy - firstClip.xy) * pixelsPerClip;
    const float segLength = metal::length(delta);
    const float fringe = viewportAndRadius.w, radius = viewportAndRadius.z + fringe;
    if (segLength <= 1e-4) { return {float4(2, 2, 2, 1), {}, {}, {}, {}, {}}; }
    const float2 direction = delta / segLength, normal = float2(-direction.y, direction.x);
    const bool farEnd = corner == 1 || corner == 4 || corner == 5;
    const float across = (corner == 0 || corner == 1 || corner == 4) ? -radius : radius;
    const float along = farEnd ? radius : -radius;
    const float2 clipXY = (farEnd ? lastClip.xy : firstClip.xy) + (direction * along + normal * across) / pixelsPerClip;
    const float2 depths = float2(firstClip.z, lastClip.z) - lineDepthOffset;
    return {float4(clipXY, clamp(min(depths.x, depths.y), 0.0, 1.0), 1),
            float2(along + (farEnd ? segLength : 0), across), float3(segLength, radius, fringe), depths, start, end};
}

struct BlueprintStrokePixel {
    float4 color [[color(0)]];
    float depth [[depth(greater)]];
};

fragment BlueprintStrokePixel blueprintStrokeFragment(BlueprintStroke stroke [[stage_in]],
                                                      constant float4 &tint [[buffer(0)]],
                                                      constant float4 &section [[buffer(1)]]) {
    const float along = clamp(stroke.strokePosition.x, 0.0, stroke.lengthRadiusFringe.x);
    const float2 fromCenter = stroke.strokePosition - float2(along, 0);
    const float outer = stroke.lengthRadiusFringe.y;
    if (dot(fromCenter, fromCenter) > outer * outer) { discard_fragment(); }
    const float fraction = along / stroke.lengthRadiusFringe.x;
    if (dot(section, float4(mix(stroke.start, stroke.end, fraction), 1)) < 0) { discard_fragment(); }
    const float depth = mix(stroke.depths.x, stroke.depths.y, fraction);
    if (depth < 0 || depth > 1) { discard_fragment(); }
    float coverage = 1;
    if (stroke.lengthRadiusFringe.z > 0) {
        const float distance = length(fromCenter);
        coverage = saturate(outer - distance) - saturate(1 - outer - distance);
    }
    return {float4(tint.rgb, tint.a * coverage), depth};
}

static float blueprintDepth(depth2d<float, access::read> depth, uint2 pixel, uint) { return depth.read(pixel); }
static float blueprintDepth(depth2d_ms<float, access::read> depth, uint2 pixel, uint sampleIndex) { return depth.read(pixel, sampleIndex); }

template<typename Depth>
static float4 blueprintContour(float4 position, uint sampleIndex, Depth depth, float4 ink, float4 dividerScaleAndWeight) {
    const int2 pixel = int2(position.xy);
    if (blueprintDepth(depth, uint2(pixel), sampleIndex) == 1) { discard_fragment(); }
    const int2 first = int2(dividerScaleAndWeight.x, 0), end = int2(depth.get_width(), depth.get_height());
    const float width = dividerScaleAndWeight.y * dividerScaleAndWeight.z, reach = width + 1;
    float nearestSquared = reach * reach;
    const int radius = int(ceil(reach)) - 1;
    for (int y = -radius; y <= radius; ++y) {
        for (int x = -radius; x <= radius; ++x) {
            const float squared = float(x * x + y * y);
            if (squared == 0 || squared >= nearestSquared) { continue; }
            const int2 neighbor = pixel + int2(x, y);
            if (any(neighbor < first) || any(neighbor >= end)) { continue; }
            if (blueprintDepth(depth, uint2(neighbor), sampleIndex) == 1) {
                if (squared <= width * width) { return ink; }
                nearestSquared = squared;
            }
        }
    }
    const float coverage = saturate(reach - sqrt(nearestSquared));
    if (coverage <= 0) { discard_fragment(); }
    return float4(ink.rgb, ink.a * coverage);
}

fragment float4 blueprintContourFragment(float4 position [[position]], depth2d<float, access::read> depth [[texture(0)]],
                                         constant float4 &ink [[buffer(0)]], constant float4 &dividerScaleAndWeight [[buffer(1)]]) {
    return blueprintContour(position, 0, depth, ink, dividerScaleAndWeight);
}

fragment float4 blueprintAntialiasedContourFragment(float4 position [[position]], uint sampleIndex [[sample_id]],
                                                    depth2d_ms<float, access::read> depth [[texture(0)]],
                                                    constant float4 &ink [[buffer(0)]], constant float4 &dividerScaleAndWeight [[buffer(1)]]) {
    return blueprintContour(position, sampleIndex, depth, ink, dividerScaleAndWeight);
}

// A real shaded material sample. Use the exact lighting and texture functions
// used for the document on a sphere of radius 14 mm.
fragment float4 studioSwatchFragment(float4 position [[position]], constant SurfaceStyle &style [[buffer(0)]],
                                      constant float4 &section [[buffer(1)]], constant float4 &eye [[buffer(2)]],
                                      constant StudioLighting &lighting [[buffer(3)]],
                                      texture2d<half> probe [[texture(1)]], texture2d<half> logo [[texture(2)]]) {
    float2 xy = (position.xy - 64.0) / 62.0;
    xy.y = -xy.y;
    float radius = length(xy);
    if (radius >= 1.0) return 0;
    Varying v = {};
    v.position = position;
    v.normal = normalize(float3(xy.x, -sqrt(max(0.0, 1.0 - dot(xy, xy))), xy.y));
    v.cameraRelative = 14 * v.normal;
    v.color = float4(v.cameraRelative, 1);
    v.grainCoordinate = v.cameraRelative.z;
    float4 value = viewportColor(v, style, section, eye, lighting, float4(1), float4(0), probe, logo);
    value.a *= 1.0 - smoothstep(0.98, 1.0, radius);
    return float4(value.rgb * value.a, value.a);
}

fragment float4 blueprintCompositeFragment(float4 position [[position]], texture2d<float, access::read> resolved [[texture(0)]]) {
    return resolved.read(uint2(position.xy));
}

struct StudioShadowCaster {
    float4 position [[position]];
    float3 original;
    float height;
};

vertex StudioShadowCaster studioShadowCasterVertex(const device Vertex *vertices [[buffer(0)]],
                                                   const device float4 *origins [[buffer(1)]],
                                                   constant float4 &footprint [[buffer(2)]],
                                                   constant uint &originStart [[buffer(3)]],
                                                   constant float4 &rotation [[buffer(4)]],
                                                   uint index [[vertex_id]]) {
    const Vertex v = vertices[index];
    const float3 original = rotatePreview(as_type<float3>(v.positionAndOrigin.xyz), rotation)
                          + origins[originStart + v.positionAndOrigin.w].xyz;
    return {float4((original.xy + footprint.zw * original.z) * footprint.xy, 0, 1), original, original.z * footprint.x * 0.5};
}

vertex StudioShadowCaster assemblyShadowVertex(const device Vertex *vertices [[buffer(0)]],
                                                 const device float4 *origins [[buffer(1)]],
                                                 constant float4 &footprint [[buffer(2)]],
                                                 const device AssemblyTransform *transforms [[buffer(7)]],
                                                 uint index [[vertex_id]], uint instance [[instance_id]]) {
    const Vertex v = vertices[index];
    const AssemblyTransform pose = transforms[(v.positionAndOrigin.w >> 16) + instance];
    const float3 original = rotatePreview(as_type<float3>(v.positionAndOrigin.xyz), pose.rotation)
                          + origins[pose.origin.x + (v.positionAndOrigin.w & 65535u)].xyz;
    return {float4((original.xy + footprint.zw * original.z) * footprint.xy, 0, 1), original, original.z * footprint.x * 0.5};
}

fragment float4 studioShadowCasterFragment(StudioShadowCaster v [[stage_in]], constant float4 &section [[buffer(0)]]) {
    if (dot(section, float4(v.original, 1)) < 0.0) { discard_fragment(); }
    return float4(exp2(-max(v.height, 0.0) * float2(105.0, 14.0)), 1, 1);
}

fragment float4 studioShadowBlurFragment(float4 position [[position]], texture2d<float> source [[texture(0)]],
                                         constant float2 &direction [[buffer(0)]]) {
    constexpr sampler linearClamp(min_filter::linear, mag_filter::linear, address::clamp_to_edge);
    const float2 texel = 1.0 / float2(source.get_width(), source.get_height());
    const float2 pixel = position.xy * texel;
    const float3 invTwoSigmaSq = -0.5 / (float3(1.6, 4.5, 11.0) * float3(1.6, 4.5, 11.0));
    float3 mask = source.sample(linearClamp, pixel).rgb, total = 1.0;
    for (int i = 1; i < 30; i += 2) {
        const float distance = float(i) + 0.5;
        const float2 delta = direction * texel * distance;
        const float3 weight = 2.0 * exp(distance * distance * invTwoSigmaSq);
        mask += weight * (source.sample(linearClamp, pixel + delta).rgb + source.sample(linearClamp, pixel - delta).rgb);
        total += 2.0 * weight;
    }
    return float4(mask / total, 1);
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
    return {projection * float4(center.xyz + float3(xy * size, 0), 1), float2(xy.x + 0.5, 0.5 - xy.y)};
}

fragment float4 studioShadowReceiverFragment(StudioShadowReceiver v [[stage_in]], texture2d<float> shadow [[texture(0)]]) {
    constexpr sampler linearClamp(min_filter::linear, mag_filter::linear, address::clamp_to_edge);
    return float4(0, 0, 0, dot(shadow.sample(linearClamp, v.uv).rgb, float3(0.44, 0.24, 0.19)));
}

fragment float4 studioAONormalsFragment(Varying v [[stage_in]], constant float4 &section [[buffer(0)]],
                                        constant float4 &capNormal [[buffer(1)]]) {
    if (dot(section, float4(v.cameraRelative, 1)) < 0.0) { discard_fragment(); }
    const float3 normal = capNormal.w > 0.0 ? capNormal.xyz : v.normal;
    if (dot(normal, normal) < 1e-8) { discard_fragment(); }
    return float4(normalize(normal) * 0.5 + 0.5, 1.0);
}

static float3 studioAOPosition(float2 uv, float depth, constant float4x4 &inverse) {
    const float4 point = inverse * float4(2.0 * uv.x - 1.0, 1.0 - 2.0 * uv.y, depth, 1.0);
    return point.xyz / point.w;
}

fragment float4 studioAOSampleFragment(float4 position [[position]], texture2d<float, access::read> normals [[texture(0)]],
                                       depth2d<float, access::read> depths [[texture(1)]],
                                       constant float4x4 &inverse [[buffer(0)]], constant float &radius [[buffer(1)]]) {
    const int2 pixel = int2(position.xy), size = int2(normals.get_width(), normals.get_height());
    const float4 normalSample = normals.read(uint2(pixel));
    const float centerDepth = depths.read(uint2(pixel));
    if (normalSample.a < 0.5 || centerDepth >= 1.0) { return float4(0); }
    const float2 texel = 1.0 / float2(size), uv = (float2(pixel) + 0.5) * texel;
    const float3 center = studioAOPosition(uv, centerDepth, inverse);
    const float3 normal = normalize(normalSample.xyz * 2.0 - 1.0);
    const float spacing = max(1e-6, length(studioAOPosition(uv + float2(texel.x, 0), centerDepth, inverse) - center));
    const float reach = clamp(radius / spacing, 2.0, 22.0);
    const float phase = float((pixel.x + 2 * pixel.y) & 3) * 0.18;
    float occlusion = 0.0;
    for (int i = 0; i < 12; ++i) {
        const float angle = (i < 4 ? float(i) * (M_PI_F * 0.5) : float(i) * 2.399963) + phase;
        const float distPx = i < 4 ? min(reach, 3.5) * (0.35 + 0.19 * i) : reach * sqrt((float(i) - 3.5) / 8.0);
        const int2 neighbor = int2(floor(float2(pixel) + 0.5 + float2(cos(angle), sin(angle)) * distPx));
        // The normal pass clears depth to 1 and writes depth and normal together.
        // Only the center needs a normal. Neighbors contribute position alone.
        if (any(neighbor < 0) || any(neighbor >= size)) { continue; }
        const float depth = depths.read(uint2(neighbor));
        if (depth >= 1.0) { continue; }
        const float3 offset = studioAOPosition((float2(neighbor) + 0.5) * texel, depth, inverse) - center;
        const float distance = length(offset);
        if (distance <= 1e-6 || distance >= radius) { continue; }
        occlusion += max(0.0, dot(normal, offset) / distance - 0.12) * (1.0 - smoothstep(radius * 0.12, radius, distance));
    }
    return float4(min(occlusion * 0.105, 0.30), 0, 0, 1);
}

fragment float4 studioAOCompositeFragment(float4 position [[position]], texture2d<float, access::read> normals [[texture(0)]],
                                          depth2d<float, access::read> depths [[texture(1)]],
                                          texture2d<float, access::read> occlusion [[texture(2)]],
                                          depth2d<float, access::read> solidDepth [[texture(3)]],
                                          constant float4x4 &inverse [[buffer(0)]], constant float &radius [[buffer(1)]]) {
    const float depth = solidDepth.read(uint2(position.xy));
    if (depth >= 1.0) { discard_fragment(); }
    const float2 uv = position.xy / float2(solidDepth.get_width(), solidDepth.get_height());
    const float3 center = studioAOPosition(uv, depth, inverse);
    const int2 size = int2(normals.get_width(), normals.get_height());
    const float2 low = uv * float2(size) - 0.5, part = fract(low);
    const int2 base = int2(floor(low));
    const float maxSep = max(1e-4, radius * 0.10);
    float total = 0.0, coverage = 0.0;
    for (int j = 0; j <= 1; ++j) {
        for (int i = 0; i <= 1; ++i) {
            const int2 point = base + int2(i, j);
            if (any(point < 0) || any(point >= size)) { continue; }
            const float4 normal = normals.read(uint2(point));
            if (normal.a < 0.5) { continue; }
            const float sampleDepth = depths.read(uint2(point));
            if (sampleDepth >= 1.0) { continue; }
            const float3 surface = studioAOPosition((float2(point) + 0.5) / float2(size), sampleDepth, inverse);
            const float proximity = 1.0 - smoothstep(0.0, maxSep, abs(dot(normalize(normal.xyz * 2.0 - 1.0), center - surface)));
            const float weight = (i == 0 ? 1.0 - part.x : part.x) * (j == 0 ? 1.0 - part.y : part.y) * proximity;
            total += weight * occlusion.read(uint2(point)).r;
            coverage += weight;
        }
    }
    return float4(0, 0, 0, total / max(coverage, 0.5));
}

kernel void presentationAnchors(texture2d<float, access::read> owners [[texture(0)]],
                                device atomic_uint *winners [[buffer(0)]],
                                constant uint &count [[buffer(1)]],
                                uint2 p [[thread_position_in_grid]]) {
    const float2 owner = owners.read(p).rg;
    const uint2 channels = uint2(round(owner * 255.0f));
    const uint id = channels.x + (channels.y << 8);
    if (!id || id > count) return;
    const uint width = owners.get_width();
    const bool right = p.x + 1 < width && all(owners.read(p + uint2(1, 0)).rg == owner);
    if (right && p.x + 2 < width && all(owners.read(p + uint2(2, 0)).rg == owner)) return;
    const bool inside = right && p.x > 0 && all(owners.read(p - uint2(1, 0)).rg == owner);
    const int dy = int(p.y) - int(owners.get_height() / 2);
    const uint rank = 2u * abs(dy) - uint(dy < 0);
    const uint key = (1u << 25) | (uint(inside) << 24) | (p.x << 12) | (4095u - rank);
    atomic_fetch_max_explicit(&winners[id - 1], key, memory_order_relaxed);
}

kernel void refineStudioPass(texture2d<float, access::read> source [[texture(0)]],
                             texture2d<half, access::read_write> mean [[texture(1)]],
                             constant uint &pass [[buffer(0)]], uint2 p [[thread_position_in_grid]]) {
    const float4 encoded = source.read(p);
    const float4 value = float4(linearFromSRGB(encoded.rgb), encoded.a);
    mean.write(half4(pass == 1 ? value : mix(float4(mean.read(p)), value, 1.0 / float(pass))), p);
}

fragment float4 studioMeanFragment(float4 position [[position]], texture2d<half, access::read> mean [[texture(0)]]) {
    const float4 value = float4(mean.read(uint2(position.xy)));
    return float4(srgbFromLinear(value.rgb), value.a);
}

kernel void accumulateStudioPass(texture2d<float, access::read> source [[texture(0)]],
                                 texture2d<half, access::read_write> average [[texture(1)]],
                                 texture2d<float, access::write> destination [[texture(2)]],
                                 constant uint2 &progress [[buffer(0)]],
                                 uint2 pixel [[thread_position_in_grid]]) {
    const float4 sample = source.read(pixel);
    const float4 value = float4(linearFromSRGB(sample.rgb), sample.a);
    const float4 mean = progress.x == 1 ? value : mix(float4(average.read(pixel)), value, 1.0 / float(progress.x));
    average.write(half4(mean), pixel);
    if (progress.x == progress.y) {
        destination.write(float4(srgbFromLinear(mean.rgb), mean.a), pixel);
    }
}

kernel void assemblyBroadPhase(const device float4 *bounds [[buffer(0)]],
                               device uint *candidates [[buffer(1)]],
                               uint2 index [[thread_position_in_grid]],
                               uint2 groups [[threadgroups_per_grid]],
                               uint lane [[thread_index_in_simdgroup]]) {
    const uint a = index.y, b = min(index.x, groups.y - 1);
    const bool intersects = index.x < groups.y
        && all(bounds[a * 2].xyz <= bounds[b * 2 + 1].xyz)
        && all(bounds[b * 2].xyz <= bounds[a * 2 + 1].xyz);
    const uint word = simd_sum(intersects ? (1u << lane) : 0u);
    if (lane == 0) { candidates[groups.x * a + index.x / 32] = word; }
}
