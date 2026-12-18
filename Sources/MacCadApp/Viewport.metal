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
    // Start shadow and reflection rays on the covered part of an edge
    // pixel. Its center may be outside the triangle, inside another face.
    float3 cameraRelative [[centroid_perspective]];
    float grainCoordinate;
    uint body [[flat]];
};

struct SurfaceStyle {
    float4 tint;
    float4 response;
    float4 decalU, decalV;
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

static float studioSoftbox(float3 ray, float3 light, float2 extent, float2 directionRZ, float feather) {
    // Keep the card at the light's azimuth. Lift rotates its center
    // and vertical basis together, preserving the projected aspect ratio.
    const float2 heading = normalize(light.xy);
    const float3 center = float3(heading * directionRZ.x, directionRZ.y);
    const float3 horizontal = float3(-heading.y, heading.x, 0.0);
    const float3 vertical = cross(center, horizontal);
    const float forward = dot(ray, center);
    const float2 edge = abs(float2(dot(ray, horizontal), dot(ray, vertical))) - extent * forward;
    const float2 coverage = 1.0 - smoothstep(-feather, feather, edge);
    return smoothstep(0.0, 0.35, forward) * coverage.x * coverage.y;
}

// The reflected room is evaluated in world space, including on a traced
// secondary surface. The unlit gap between the ceiling and floor gives
// curved metal a dark horizon. Broader finishes blur both transitions.
static float3 studioMetalRoom(float3 ray, float roughness, constant StudioLighting &lighting) {
    const float blur = roughness * roughness;
    const float ceiling = smoothstep(0.04 - blur, 0.72 + blur, ray.z);
    const float floor = smoothstep(0.18 - blur, 0.95 + blur, -ray.z);
    const float3 bounce = (lighting.keyTint.rgb + lighting.fillTint.rgb) * (0.30 * ceiling + 0.095 * floor);
    // A slim upright rim reflector breaks up broad highlights on turned parts.
    const float rim = studioSoftbox(ray, lighting.rimDirection.xyz, float2(0.135, 1.30),
                                    float2(1, 0), 0.035 + 0.70 * blur);
    return bounce + lighting.rimTint.rgb * (rim * 3.8 * (1.0 - roughness));
}

// Gallery's overhead diffusion panel travels with the fill light. Project
// the reflected ray from the actual surface onto a nearby rectangular panel.
// Even an orthographic view of a flat part sees a changing reflection.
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

// Clear lacquer reflects the studio lights independently of the pigment.
// Keep its sharp reflections neutral and let them dominate at glancing angles.
static float3 clearcoat(float3 paint, float3 ray, float grazing, float3 local,
                         constant StudioLighting &lighting, float4 visibility, float4 scene) {
    const float key = studioSoftbox(ray, lighting.keyDirection.xyz, lighting.softboxExtents.xy,
                                    lighting.softboxDirection, 0.045);
    const float fill = studioSoftbox(ray, lighting.fillDirection.xyz, lighting.softboxExtents.zw,
                                     lighting.softboxDirection, 0.045);
    float3 coat = studioMetalRoom(ray, 0.10, lighting) * visibility.w;
    coat += 6.0 * (key * lighting.keyTint.rgb * visibility.x + fill * lighting.fillTint.rgb * visibility.y);
    if (lighting.gallery.w > 0.0) {
        coat += 9.0 * galleryPanel(local, ray, lighting.fillDirection.xyz, 0.10) * lighting.fillTint.rgb * visibility.y;
    }
    const float fresnel = 0.045 + 0.955 * powr(grazing, 5.0);
    return mix(paint, mix(coat, scene.rgb, scene.a), lighting.reflections * fresnel);
}

static float3 domeLight(float3 normal, float3 eye, float3 base, float2 surface, float4 dome,
                        float reflectionWeight, texture2d<half> probe);

static float3 studioRadiance(float3 color, float3 normal, float3 eye, float4 response,
                             constant StudioLighting &lighting, float4 visibility, float4 reflectedScene,
                             float3 cameraRelative, texture2d<half> probe, float3 indirect = float3(0)) {
    const float2 surface = response.xy;
    float3 base = linearFromSRGB(saturate(color));
    if (response.w == 29.0 || response.w == 27.0) {
        // Interference color varies with the viewing angle. The broad lobe
        // keeps the tint stable across small changes of camera direction.
        const float rim = smoothstep(0.06, 0.93, 1.0 - saturate(dot(normal, eye)));
        const float3 shift = response.w == 29.0 ? float3(0.32, 0.025, 0.48) : float3(0.22, 0.48, 0.51);
        base = mix(base, shift * max(0.15, max3(base.r, base.g, base.b)) * 2.1, rim * 0.88);
    }
    if (response.w == 5.0) {
        // Face-on flakes return more light than those seen edge-on.
        // Pearl mica shifts from warm to cool through the shoulder.
        const float side = 1.0 - saturate(dot(normal, eye));
        const float pearl = 1.0 - smoothstep(0.35, 0.60, surface.x);
        const float3 edge = mix(float3(0.47), float3(0.60, 0.79, 1.07), pearl);
        base *= mix(float3(1.0), edge, smoothstep(0.10, 0.85, side));
    }
    const float3 reflectedColor = mix(float3(0.04), base, surface.x);
    float3 shaded = base * (lighting.ambient * visibility.w + indirect * (1.0 - 0.5 * surface.x));
    const bool gallery = lighting.gallery.w > 0;
    const float3 local = (cameraRelative - lighting.gallery.xyz) * lighting.gallery.w;
    // Keep the virtual key a fixed distance from the part in model diagonals.
    // Bound inverse-square falloff by the projected size of the diffuser.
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
        const float grazing = 1.0 - saturate(dot(normal, eye));
        const float3 fresnel = mix(reflectedColor, float3(1.0), powr(grazing, 5.0));
        float3 cards = key * lighting.keyTint.rgb + 1.45 * fill * lighting.fillTint.rgb;
        if (gallery) {
            const float panel = galleryPanel(local, ray, lighting.fillDirection.xyz, surface.y);
            cards += panel * lighting.fillTint.rgb * 1.8 * visibility.y;
        }
        const float gloss = (1.0 - surface.y) * (1.0 - surface.y);
        const float polish = surface.x * (1.0 - surface.y * surface.y);
        const float metalFill = surface.x * mix(0.66, 0.12, smoothstep(-0.45, 0.45, ray.z));
        float3 environment = 2.0 * (1.0 - 0.56 * surface.y) * fresnel * cards - shaded * metalFill;
        if (polish > 0.0) {
            // Redistribute the diffuse pedestal into reflected light. Keep
            // the room occluded in recesses and preserve traced hit coverage.
            const float3 room = studioMetalRoom(ray, surface.y, lighting);
            environment += polish * (fresnel * room * visibility.w - shaded * (0.94 - metalFill));
        }
        shaded += lighting.reflections * mix(environment, reflectedScene.rgb * fresnel - shaded, reflectedScene.a * gloss);
        if (response.w == 5.0 || response.w == 29.0 || response.w == 37.0 || floor(response.w) == 24.0) {
            shaded = clearcoat(shaded, ray, grazing, local, lighting, visibility, reflectedScene);
        }
    }
    // Keep environment lighting in scene-linear space through both reflected
    // hits. The direct view and reflected materials see the same rotated dome.
    if (lighting.environment.w > 0 && lighting.environment.z > 0) {
        shaded += visibility.w * domeLight(normal, eye, base, surface, lighting.environment,
                                             lighting.reflections * (1 - reflectedScene.a), probe);
    }
    return shaded;
}

static float3 studioDisplayColor(float3 shaded, float film) {
    // Compress the toe while keeping the midtones close to the original
    // exposure. A gradual shoulder bleaches only very bright specular lights.
    float3 print = 0;
    if (film > 0) {
        const float3 x = max(shaded, float3(0));
        print = (x * (2.1 * x + 0.08)) / (x * (2.1 * x + 0.80) + 0.16);
        const float peak = max3(x.r, x.g, x.b);
        print = mix(print, float3(1), 0.33 * smoothstep(1.8, 8.0, peak));
    }
    // Compress highlights without independently clipping the color channels.
    const float peak = max(shaded.r, max(shaded.g, shaded.b));
    const float knee = 0.75;
    if (peak > knee) {
        const float excess = peak - knee;
        const float compressed = knee + (1.0 - knee) * excess / (excess + 1.0 - knee);
        shaded *= compressed / peak;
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
// Each instance shares one indexed grid. Only four support points and
// camber travel from the CPU. The local corner keeps far-away assemblies
// precise after camera-relative rebasing with the other origin batches.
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
    // Secant of t(1-t) over the two neighbors. At the perimeter one
    // neighbor is the vertex itself, as in the CPU triangle grid.
    const float2 slope = 1.0 - max(uv - 1.0/n, 0.0) - min(uv + 1.0/n, 1.0);
    const float3 du = p.across.xyz + p.twist.xyz * uv.y + p.lift.xyz * (16.0 * slope.x * bell.y);
    const float3 dv = p.along.xyz + p.twist.xyz * uv.x + p.lift.xyz * (16.0 * slope.y * bell.x);
    const float3 normal = normalize(cross(du, dv));
    const float3 relative = origins[originStart + panel].xyz + local;
    const float3 grain = p.originAndDivisions.xyz + local;
    return {camera * float4(relative, 1), 7.0, normal, float4(grain, 0.82), relative,
            dot(grain, float3(0.018, 1, 0.78)), 0};
}

// Each occurrence writes disjoint slices. Its surface comes first, followed
// by the wire range shared by the second draw. Preserve triangle order.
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

// One draw for all full-detail opaque occurrences. The high word names the
// occurrence, the low word retains its 64 mm grid cell for precise positioning.
struct AssemblyTransform {
    float4 rotation;
    uint4 origin;
};

static Varying assemblyPosition(Vertex v, constant float4x4 &camera, const device float4 *origins,
                                const device AssemblyTransform *transforms, uint instance) {
    // Packed meshes use the upper 16 bits and instance zero. Instanced
    // meshes keep the original local grid index and use baseInstance.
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
    // Packed wires and original instanced wires have the same position bits.
    const Vertex line = {positions[index * stride], float4(0), float4(0, 0, 0, 1)};
    return assemblyPosition(line, camera, origins, transforms, instance);
}

// Signed lattice values are deterministic in body space. Fade each scale as
// its detail approaches one pixel, including at oblique viewing angles.
static float finishValue(uint cell) {
    cell = (cell ^ (cell >> 16)) * 0x7feb352du;
    cell = (cell ^ (cell >> 15)) * 0x846ca68bu;
    return float(cell >> 8) * (2.0 / 16777216.0) - 1.0;
}

static float brushedGrain(float coordinate, float footprint) {
    const uint i = as_type<uint>(int(floor(coordinate)));
    const float blend = smoothstep(0.0, 1.0, fract(coordinate));
    return mix(finishValue(i), finishValue(i + 1u), blend) * (1.0 - smoothstep(0.32, 0.95, footprint));
}

// In the spindle's local frame a lathe cuts around Z. The half
// vector can tilt across the grooves much more readily than along them.
// The opposed highlights follow the lamps, while the cut stays on the part.
// Detail 4, 6 and 7 describe Z, X and Y spindles respectively.
static float3 latheFrame(float3 v, float detail) {
    return detail == 6.0 ? v.yzx : (detail == 7.0 ? v.zxy : v);
}

static float turnedLight(float3 normal, float3 eye, float2 tangent, float width, float4 light, float detail) {
    light.xyz = latheFrame(light.xyz, detail);
    const float3 halfVector = eye + light.xyz;
    // A nearly head-on lamp has no preferred azimuth. Let its ordinary
    // specular reflection carry the center instead of washing out the face.
    const float projected = length(halfVector.xy);
    const float across = dot(halfVector.xy, tangent) / (max(projected, 0.001) * (width + 0.12 * light.w));
    return exp(-across * across) * saturate(dot(normal, light.xyz) * 1.6) * smoothstep(0.02, 0.28, projected);
}

static float3 turnedReflection(float3 radiance, float3 color, float3 point, float3 normal, float3 eye,
                                float roughness, constant StudioLighting &lighting, float4 visibility, float coverage, float detail) {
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

static float volumeGrain(float3 coordinate) {
    const float3 footprint = fwidth(coordinate);
    const float fade = 1.0 - smoothstep(0.32, 0.95, max3(footprint.x, footprint.y, footprint.z));
    if (fade == 0.0) { return 0.0; }
    const uint3 cell = as_type<uint3>(int3(floor(coordinate)));
    const float3 t = smoothstep(0.0, 1.0, fract(coordinate));
    const uint dy = 0x9e3779b9u, dz = 0x85ebca6bu;
    const uint key = cell.x + cell.y * dy + cell.z * dz;
    const float4 corners = float4(finishValue(key), finishValue(key + dy), finishValue(key + dz), finishValue(key + dy + dz));
    const uint next = key + 1u;
    const float4 adjacent = float4(finishValue(next), finishValue(next + dy), finishValue(next + dz), finishValue(next + dy + dz));
    const float4 alongX = mix(corners, adjacent, t.x);
    const float2 alongY = mix(alongX.xz, alongX.yw, t.y);
    return fade * mix(alongY.x, alongY.y, t.z);
}

// Sample a striped environment with the reflected view direction. The
// projection spans [-1, 1], with one light and one dark band per period.
static float3 zebraColor(float3 normal, float3 towardEye, float4 zebra) {
    const float phase = dot(reflect(-towardEye, normal), zebra.xyz) * (0.25 * zebra.w);
    const float footprint = max(fwidth(phase), 1e-5);
    const float distance = abs(fract(phase + 0.5) - 0.5);
    const float edge = smoothstep(0.25 - 0.5 * footprint, 0.25 + 0.5 * footprint, distance);
    // Fade unresolved pairs at silhouettes and at high stripe densities.
    const float ink = mix(edge, 0.5, smoothstep(0.35, 0.75, footprint));
    return mix(float3(0.985, 0.966, 0.91), float3(0.045, 0.069, 0.10), ink);
}

static float3 draftColor(float3 normal, float4 draft) {
    // The dot product is the sine of the signed angle from the pull wall.
    // Keep exact equality on a planar face. On curved faces estimate the
    // coverage of each class across one pixel, even for a narrow amber band.
    const float slope = dot(normal, draft.xyz);
    const float width = fwidth(slope);
    const float2 excess = float2(slope, -slope) - draft.w;
    const float2 coverage = width > 1e-6 ? saturate(0.5 + excess / width) : step(float2(0), excess);
    // Nominal sRGB swatches match the Studio legend. A fixed world-space
    // fill reveals curved faces without changing their color on camera orbit.
    const float3 teal = float3(32, 181, 159), amber = float3(247, 182, 67), coral = float3(241, 107, 96);
    const float3 tint = amber + coverage.x * (teal - amber) + coverage.y * (coral - amber);
    const float tone = 0.93 + 0.10 * dot(normal, normalize(float3(-0.35, -0.55, 1.0)));
    return tint * (tone / 255.0);
}

// Linear incident radiance. The built-in skies have window and sun
// luminances well above diffuse white. The same response takes a half-float
// equirectangular panorama and samples wider mip levels as the lobe spreads.
static float3 incidentLight(float3 direction, float blur, float4 dome, texture2d<half> probe) {
    const float3 d = float3(dot(direction.xy, dome.xy), dot(direction.xy, float2(-dome.y, dome.x)), direction.z);
    if (dome.w == 4.0) {
        if (is_null_texture(probe)) return 0;
        constexpr sampler linearHDR(s_address::repeat, t_address::clamp_to_edge, filter::linear, mip_filter::linear);
        const float2 uv = float2(atan2(d.y, d.x) * (0.5 / M_PI_F) + 0.5, asin(clamp(d.z,-1.f,1.f)) / M_PI_F + 0.5);
        return float3(probe.sample(linearHDR, uv, level(blur * 5.2)).rgb);
    }
    if (dome.w == 5.0) {
        // Atelier. A blue cyclorama, warm light through three tall slits,
        // and a suspended silk. Broaden the narrow lamps with roughness
        // while conserving their integrated energy across the band.
        const float3 floor = float3(0.027, 0.033, 0.055);
        const float3 sweep = mix(floor, float3(0.21, 0.32, 0.52), smoothstep(-0.3, 0.9, d.z));
        const float w = 0.029 + 0.30 * blur;
        const float3 slit = (d.x - float3(-0.52, -0.32, -0.12)) / w;
        const float warm = dot(exp(-slit * slit), float3(6.0, 14.0, 4.0)) * (0.029 / w)
                         * saturate(-2.0 * d.y) * exp(-2.8 * (d.z - 0.16) * (d.z - 0.16));
        const float cool = saturate(dot(d, normalize(float3(0.72, 0.96, 0.26))));
        const float p = 1.0 / (0.013 + blur * 0.45);
        const float silk = saturate(dot(d, normalize(float3(-0.3, 0.2, 1.0))));
        const float q = 1.0 / (0.07 + blur * 0.5);
        return sweep + warm * float3(1.0, 0.64, 0.29)
            + float3(0.40, 0.68, 1.00) * (0.16 * p * powr(cool, p))
            + float3(1.00, 0.95, 0.88) * (0.24 * q * powr(silk, q));
    }
    const float width = 0.01 + 0.36 * blur;
    const float sky = smoothstep(-width, width, d.z);
    if (dome.w == 3.0) {
        const float sun = saturate(dot(d, normalize(float3(-1, -0.28, 0.32))));
        const float exponent = 9.0 + 1.0 / (0.0008 + 0.10 * blur * blur);
        return mix(float3(0.10, 0.16, 0.20), mix(float3(1.35, 1.15, 1.0), float3(0.24, 0.53, 1.0), saturate(d.z)), sky)
             + float3(1, 0.72, 0.39) * (0.046 * exponent * powr(sun, exponent));
    }
    const bool warm = dome.w == 2.0;
    const float window = smoothstep(0.32 - width, 0.32 + width, abs(d.y)) *
        (1.0 - smoothstep(0.32 - width, 0.32 + width, abs(d.z - 0.31)));
    const float mullion = smoothstep(0.012 - width, 0.046 + width, abs(fract(d.x * 3.0) - 0.5));
    const float ceiling = smoothstep(0.89 - width, 0.89 + width, d.z);
    const float3 lamp = warm ? float3(6.5, 2.1, 0.50) : float3(2.6, 3.3, 4.5);
    const float3 roof = warm ? float3(0.42, 0.6, 1.0) : float3(3.2, 3.0, 2.8);
    return mix(float3(0.035), float3(0.17), sky) + roof * ceiling +
           lamp * window * mix(mullion, 0.86, blur) * (d.y < 0 ? 1.0 : 0.32);
}

// Low-order cosine-weighted quadrature. Use a continuous orthogonal basis
// away from the south pole so a moving part does not switch sampling axes.
static float3 domeLight(float3 n, float3 eye, float3 base, float2 surface, float4 dome,
                        float reflectionWeight, texture2d<half> probe) {
    float3 illumination = 0;
    if (surface.x < 1) {
        const float a = 1.0 / max(1.e-6, 1.0 + n.z);
        const float3 u = n.z < -0.99999 ? float3(1,0,0) : float3(1 - n.x*n.x*a, -n.x*n.y*a, -n.x);
        const float3 v = cross(n, u);
        float3 diffuse = 2.0 * incidentLight(n, 0.84, dome, probe);
        for (uint i = 0; i < 6; ++i) {
            const float angle = float(i) * (M_PI_F / 3.0);
            const float3 direction = 0.6 * n + 0.8 * (cos(angle) * u + sin(angle) * v);
            diffuse += incidentLight(direction, 0.84, dome, probe);
        }
        illumination = (0.26 / 8.0) * diffuse * base * (1.0 - surface.x);
    }
    if (reflectionWeight > 0) {
        const float3 specular = incidentLight(reflect(-eye, n), surface.y * surface.y, dome, probe);
        const float grazing = 1 - saturate(dot(n, eye));
        const float3 fresnel = mix(mix(float3(0.04), base, surface.x), float3(1), powr(grazing, 5.f));
        illumination += 0.52 * reflectionWeight * specular * fresnel;
    }
    return dome.z * illumination;
}

// Height derivatives in millimeters perturb the shading normal without changing
// the part silhouette, picks, dimensions, or the triangle mesh sent to export.
static float3 relief(float3 p, float3 n, float height) {
    const float3 u = cross(dfdy(p), n), v = cross(n, dfdx(p));
    const float det = dot(dfdx(p), u);
    const float3 grad = (dfdx(height) * u + dfdy(height) * v) * (sign(det) / max(1e-10, abs(det)));
    return normalize(n - grad);
}

// Average over the projected footprint to keep small type from sparkling
// when a marked face tilts in a turntable shot.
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

static float4 viewportColor(Varying v, constant SurfaceStyle &style, constant float4 &section,
                            constant float4 &eye, constant StudioLighting &lighting,
                            float4 visibility, float4 reflectedScene, texture2d<half> probe, texture2d<half> logo, float3 indirect = float3(0)) {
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
    // Two-sided cloth sheets carry a -2 tint marker; illuminate either face.
    if (overrideColor.a == -2.0 && dot(normal, eye.xyz - v.cameraRelative * eye.w) < 0) normal = -normal;
    if (lighting.draft.w > 0.0) { return float4(draftColor(normal, lighting.draft), v.color.a); }
    if (lighting.zebra.w > 0.0) {
        const float3 towardEye = normalize(eye.xyz - v.cameraRelative * eye.w);
        return float4(zebraColor(normal, towardEye, lighting.zebra), v.color.a);
    }
    float2 surface = style.response.xy;
    // Use local millimetres so the finish follows its part during motion.
    const float frequency = style.response.z > 0 ? 1.0 / style.response.z : 1.0;
    const float3 grainPoint = v.color.rgb * frequency;
    if (style.response.w == 1.0) {
        // Parallel polishing marks in model space. Filter away unresolved bands at a distance.
        const float across = v.grainCoordinate * frequency;
        const float footprint = fwidth(across);
        const float grain = sin(19.0 * across) * (1.0 - smoothstep(0.06, 0.17, footprint))
                          + 0.6 * sin(47.0 * across + 1.3) * (1.0 - smoothstep(0.025, 0.067, footprint));
        color *= 1.0 + 0.055 * grain;
    } else if (style.response.w == 2.0) {
        const float across = v.grainCoordinate * frequency, footprint = fwidth(across);
        const float grain = 0.70 * brushedGrain(across * 6.0, footprint * 6.0)
                          + 0.65 * brushedGrain(across * 15.0 + 37.0, footprint * 15.0)
                          + 0.75 * brushedGrain(across * 43.0 + 101.0, footprint * 43.0);
        color *= 1.0 + 0.048 * grain;
        surface.y -= 0.052 * grain;
    } else if (style.response.w == 3.0) {
        // Solid vertices carry local millimeters in RGB. A volume texture
        // crosses face boundaries without UV seams or a preferred direction.
        // Rotate the coarser lattice away from the principal axes and layer a
        // finer stipple over it to avoid regular rows on a flat molded face.
        const float3x3 rotation = float3x3(float3(1, 2, 2), float3(2, 1, -2), float3(-2, 2, -1));
        const float grain = 0.70 * volumeGrain(rotation * grainPoint * (7.5 / 3.0))
                          + 0.78 * volumeGrain(grainPoint * 22.0);
        color *= 1.0 + 0.11 * grain;
        surface.y -= 0.075 * grain;
    } else if (style.response.w == 4.0 || style.response.w == 6.0 || style.response.w == 7.0) {
        // Face cuts are concentric, side cuts wrap at constant height.
        const float3 position = latheFrame(grainPoint, style.response.w);
        const float across = abs(latheFrame(normal, style.response.w).z) > 0.5 ? length(position.xy) : position.z;
        const float footprint = fwidth(across);
        const float grain = 0.62 * brushedGrain(across * 2.4, footprint * 2.4)
                          + 0.86 * brushedGrain(across * 8.0, footprint * 8.0)
                          + 0.55 * sin(52.0 * across) * (1.0 - smoothstep(0.02, 0.06, footprint));
        color *= 1.0 + 0.098 * grain;
        surface.y -= 0.043 * grain;
    } else if (style.response.w == 5.0 || style.response.w == 29.0) {
        // Irregular flakes beneath the smooth coat. Fade them at distance
        // without broadening the distinct outer reflection.
        const float flake = 0.42 * volumeGrain(grainPoint * 4.0)
                          + 0.88 * volumeGrain(grainPoint * 11.0);
        color *= 1.0 + 0.16 * flake;
        surface.y -= 0.10 * flake;
    }
    if (floor(style.response.w) == 24.0 || floor(style.response.w) == 30.0) {
        const float3 axis = abs(cross(dfdx(grainPoint), dfdy(grainPoint)));
        const float2 panel = axis.z >= max(axis.x, axis.y) ? grainPoint.xy
                           : axis.x >= axis.y ? grainPoint.yz : grainPoint.xz;
        const float angle = fract(style.response.w) * M_PI_F;
        const float2 dir = float2(cos(angle), sin(angle));
        const float2 uv = float2(dot(panel, dir), dot(panel, float2(-dir.y, dir.x)));
        if (style.response.w < 25.0) {
            // Two over, two under. The ridge crosses one tow on each row.
            // Filter at the yarn and fibre scales separately.
            const float2 texel = uv / 3.15;
            const float footprint = max(fwidth(texel.x), fwidth(texel.y));
            const float weight = 1.0 - smoothstep(0.25, 0.94, footprint);
            const float2 cell = floor(texel);
            const bool warp = fract((cell.x - cell.y) * 0.25) < 0.5;
            const float crosswise = warp ? texel.x : texel.y;
            const float crown = sin(M_PI_F * fract(crosswise));
            const float filament = cos(crosswise * 44.0) * (1.0 - smoothstep(0.04, 0.16, footprint));
            const float sheen = (warp ? 0.26 : -0.20) + 0.38 * (crown - 0.65) + 0.09 * filament;
            color *= 1.0 + weight * sheen;
            surface.y -= 0.12 * weight * sheen;
            normal = relief(v.color.rgb, normal, 0.043 * weight * crown);
        } else {
            // Parallel, subtly scalloped cutter tracks in local millimetres.
            const float t = uv.y * 1.7 + 0.032 * sin(uv.x * 0.6);
            const float cut = cos(2.0 * M_PI_F * t) * (1.0 - smoothstep(0.2, 0.58, fwidth(t)));
            surface.y += 0.077 * cut;
            normal = relief(v.color.rgb, normal, 0.011 * cut);
        }
    } else if (style.response.w == 26.0) {
        const float scuff = volumeGrain(grainPoint * float3(0.62, 0.11, 0.11));
        const float fleck = volumeGrain(grainPoint * 2.2);
        color *= 1.0 + 0.17 * scuff + 0.09 * fleck;
        surface.y += 0.09 * scuff;
        normal = relief(v.color.rgb, normal, 0.021 * fleck);
    } else if (style.response.w == 28.0) {
        const float forging = volumeGrain(grainPoint * 1.8) + 0.56 * volumeGrain(grainPoint * 6.1);
        surface.y += 0.09 * forging;
        normal = relief(v.color.rgb, normal, 0.016 * forging);
    }
    if (style.response.w == 31.0 || style.response.w == 32.0 || style.response.w == 36.0 || style.response.w == 37.0) {
        // Growth rings cut through a gently wandering log. Filter the two
        // frequencies independently so the grain settles on a wide view.
        const float3 p = style.response.z == -2 ? grainPoint.zxy
                       : style.response.z == -1 ? grainPoint.yzx : grainPoint;
        const float wander = volumeGrain(p * float3(0.007, 0.023, 0.021));
        const float r = length(p.yz + float2(12.0, 39.0)) + 4.2 * wander;
        const float t = r * (style.response.w == 31.0 ? 1.65 : 2.5);
        const float ring = sin(t) * (1 - smoothstep(0.8, 3.0, fwidth(t)));
        const float pore = volumeGrain(p * float3(0.08, 1.2, 1.2));
        color *= 1 + 0.15 * ring + 0.19 * pore + 0.24 * wander;
        if (style.response.w >= 36.0) {
            const float ribbon = volumeGrain(p * float3(0.005, 0.14, 0.20));
            color *= 1 + float3(0.28, 0.48, 0.52) * ribbon;
        }
        surface.y += (style.response.w == 37.0 ? 0.009 : 0.04) * pore;
    } else if (style.response.w == 33.0) {
        const float oxide = smoothstep(0.06, 0.47, volumeGrain(grainPoint * 0.080)
                                     + 0.37 * volumeGrain(grainPoint * 1.1));
        color = mix(color, float3(0.18, 0.33, 0.26), oxide * 0.72);
        surface = mix(surface, float2(0.26, 0.75), oxide);
    } else if (style.response.w == 34.0 || style.response.w == 38.0) {
        const float pores = volumeGrain(grainPoint * 1.3);
        color *= 1 + 0.22 * pores + 0.16 * volumeGrain(grainPoint * 0.09);
        normal = relief(v.color.rgb, normal, 0.085 * pores);
        if (style.response.w == 38.0) {
            // Twin rows of saddle stitching. Fade the thread below pixel scale.
            const float2 uv = abs(normal.z) > abs(normal.x) ? grainPoint.xy : grainPoint.yz;
            const float seam = abs(fract(uv.x / 24.0) - 0.5) * 24.0;
            const float stitch = length(float2(abs(seam - 1.5), max(abs(fract(uv.y / 4.2) - 0.5)*4.2 - 1.1, 0.0)));
            const float visible = 1.0 - smoothstep(0.35, 1.9, max(fwidth(uv.x), fwidth(uv.y)));
            color *= 1.0 - visible * (0.36 * exp(-seam*seam) + 0.44 * (1.0 - smoothstep(0.18, 0.53, stitch)));
        }
    } else if (style.response.w == 35.0) {
        const float3 t = grainPoint * 8.5;
        const float3 weave = sin(t) * (1 - smoothstep(0.7, 3.0, fwidth(t)));
        const float weaveHeight = dot(weave, weave.yzx);
        normal = relief(v.color.rgb, normal, 0.014 * weaveHeight);
        color *= 1 + 0.078 * weaveHeight + 0.07 * volumeGrain(grainPoint * 0.61);
    }
    if (style.response.w == 14.0) {
        // A weathered oxide layer interrupts the conductive substrate.
        const float fine = volumeGrain(grainPoint * 3.7);
        const float mottling = volumeGrain(grainPoint * 0.38) + 0.56 * volumeGrain(grainPoint * 1.1) + 0.32 * fine;
        const float film = smoothstep(-0.35, 0.35, mottling);
        color *= mix(float3(1.04, 1.0, 0.91), float3(0.43, 0.61, 0.62), film);
        surface.x *= 1.0 - 0.84 * film;
        surface.y = mix(surface.y, 0.84, film);
        normal = relief(v.color.rgb, normal, 0.026 * fine * film);
    } else if (style.response.w == 15.0) {
        const float grain = volumeGrain(grainPoint * 6.1);
        color *= 0.91 + 0.09 * grain;
        surface = mix(surface, float2(0.56, 0.36 + 0.12 * grain), 0.42);
    } else if (style.response.w == 16.0) {
        const float across = v.grainCoordinate * frequency * 12.0;
        surface.y *= 0.30 + 0.045 * brushedGrain(across, fwidth(across));
    }
    if (style.response.w == 17.0) {
        // Overlapping passes of a fine grinding wheel, filtered at distance.
        const float t = v.grainCoordinate + 0.012 * volumeGrain(grainPoint * 0.75);
        const float grain = brushedGrain(27 * t, fwidth(t) * 27)
                          + 0.54 * brushedGrain(65 * t, fwidth(t) * 65);
        normal = relief(v.color.rgb, normal, 0.0018 * grain);
        surface.y += 0.045 * grain;
        color *= 1 + 0.065 * grain;
    } else if (style.response.w == 18.0) {
        // A wet film with longer, irregular ripples and a smooth surface.
        const float wave = volumeGrain(grainPoint * float3(0.34, 0.61, 1.70));
        normal = relief(v.color.rgb, normal, 0.065 * wave);
        color *= 1.0 + 0.15 * wave;
    } else if (style.response.w == 19.0) {
        const float frost = volumeGrain(grainPoint * 9.2);
        normal = relief(v.color.rgb, normal, 0.007 * frost);
        color *= 1 + 0.08 * frost;
    } else if (style.response.w == 20.0) {
        // Thin-film interference on steel. Refract through n=1.47 oil and
        // vary optical thickness in nanometres with the local pooling.
        const float3 view = normalize(eye.xyz - v.cameraRelative * eye.w);
        const float wave = volumeGrain(grainPoint * 0.095) + 0.22 * volumeGrain(grainPoint * 0.4);
        const float facing = saturate(dot(normal, view));
        const float optical = 2 * (380 + 154 * wave) * sqrt(1.47 * 1.47 - 1 + facing * facing);
        color *= 1.0 + 0.18 * cos((2 * M_PI_F * optical) / float3(650, 530, 460));
        normal = relief(v.color.rgb, normal, 0.024 * wave);
    } else if (style.response.w == 21.0) {
        // Keep a satin substrate at assembly scale. Long wiped spots and
        // isolated pinholes appear only as their grain becomes resolvable.
        const float patina = volumeGrain(grainPoint * float3(0.055, 0.85, 0.43));
        const float pits = smoothstep(0.52, 0.85, volumeGrain(grainPoint * 4.2) - patina * 0.18);
        const float t = v.grainCoordinate * 7 + patina * 0.35;
        const float polish = 0.54 * patina + 0.8 * brushedGrain(t, fwidth(t));
        color *= float3(1.035, 1.055, 1.08) + 0.082 * polish - 0.16 * pits;
        surface.y = 0.385 - 0.055 * polish + 0.125 * pits;
        normal = relief(v.color.rgb, normal, -0.005 * pits + 0.0018 * polish);
    } else if (style.response.w == 22.0 || style.response.w == 23.0) {
        // Project onto the dominant local face, including the side walls.
        const float3 axis = abs(cross(dfdx(grainPoint), dfdy(grainPoint)));
        const float2 p = axis.z >= max(axis.x, axis.y) ? grainPoint.xy
                       : axis.x >= axis.y ? grainPoint.yz : grainPoint.xz;
        if (style.response.w == 22.0) {
            const float sweep = (p.x + 0.014 * p.y * p.y) / 0.58;
            const float cut = cos(sweep * (2 * M_PI_F)) * (1 - smoothstep(0.24, 0.55, fwidth(sweep)));
            surface.y += 0.042 * cut;
            normal = relief(v.color.rgb, normal, 0.007 * cut);
        } else {
            const float2 lines = float2(p.x + p.y, p.x - p.y) / 2.35;
            const float2 aa = max(fwidth(lines) * 0.5, 0.012);
            const float2 grooves = smoothstep(0.06 - aa, 0.06 + aa, abs(fract(lines) - 0.5));
            const float etched = (1 - grooves.x * grooves.y) * (1 - smoothstep(0.2, 0.48, max(aa.x, aa.y)));
            color *= 1.0 - 0.58 * etched;
            surface.y += 0.18 * etched;
            normal = relief(v.color.rgb, normal, -0.052 * etched);
        }
    }
    if (style.response.w != 0 && style.response.z > 0) surface.y = clamp(surface.y, 0.01, 1.0);
    if (style.response.w == 8.0) {
        const float3 p = v.color.rgb;
        const float sand = volumeGrain(p * 3.7) + 0.65 * volumeGrain(p * 11.0 + 17.0);
        const float pits = smoothstep(0.44, 0.90, volumeGrain(p * 1.8));
        color *= 1.0 + 0.16 * sand - 0.23 * pits;
        normal = relief(p, normal, 0.025 * sand - 0.048 * pits);
        surface.y = clamp(surface.y + 0.1 * sand, 0.54, 0.94);
    } else if (style.response.w >= 9.0 && style.response.w <= 11.0) {
        const float axis = style.response.w == 9.0 ? 4.0 : style.response.w - 4.0;
        const float3 p = latheFrame(v.color.rgb, axis);
        const float pitch = 1.85;
        const float turns = style.response.z;
        const float angle = atan2(p.y, p.x) * (0.5 / M_PI_F) * turns;
        const float2 grooves = abs(fract(angle + float2(1, -1) * p.z / pitch) - 0.5);
        const float crest = min(grooves.x, grooves.y);
        const float footprint = max3(fwidth(p.x), fwidth(p.y), fwidth(p.z));
        const float side = (1.0 - smoothstep(0.26, 0.64, abs(latheFrame(normal, axis).z)))
                         * (1.0 - smoothstep(0.19, 0.75, footprint));
        color *= mix(1.0, 0.71 + 0.32 * smoothstep(0.0, 0.19, crest), side);
        normal = relief(v.color.rgb, normal, side * 0.38 * min(0.40, crest));
    }
    const float4 ink = decalInk(v.color.rgb, style, logo, lighting.printResponse.y);
    if (lighting.printResponse.z == 0) color = ink.rgb + color * (1 - ink.a);
    if (lighting.enabled != 0.0 && surface.y > 0.0) {
        float3 towardEye = normalize(eye.xyz - v.cameraRelative * eye.w);
        if (lighting.enabled == 2.0) {
            // Illustrated plates use a restrained pigment palette, inked
            // silhouettes and diagonal screen-space hatching in the shade.
            const float3 pen = float3(0.07, 0.14, 0.22);
            const float key = dot(normal, lighting.keyDirection.xyz) * visibility.x;
            const float band = 0.42 * smoothstep(-0.25, -0.20, key) + 0.58 * smoothstep(0.45, 0.5, key);
            const float hatch = 1.0 - smoothstep(0.02, 0.19, abs(fract((v.position.x+v.position.y) / 9.0)-0.5));
            const float3 paper = float3(0.98, 0.975, 0.95);
            const float3 wash = mix(mix(pen, color, 0.45), mix(color, paper, 0.68), band);
            const float facing = abs(dot(normal, towardEye));
            float3 plate = mix(pen, wash, smoothstep(0.035, 0.09, facing) * (1.0 - 0.58 * hatch * (1.0 - band)));
            if (lighting.printResponse.z > 0) plate = ink.rgb + plate * (1 - ink.a);
            return float4(saturate(plate * sqrt(lighting.exposure)), v.color.a);
        }
        float3 radiance = studioRadiance(color, normal, towardEye, float4(surface, style.response.zw),
                                         lighting, visibility, reflectedScene, v.cameraRelative, probe, indirect);
        if (style.response.w == 4.0 || style.response.w == 6.0 || style.response.w == 7.0) {
            radiance = turnedReflection(radiance, color, v.color.rgb, normal, towardEye, surface.y,
                                        lighting, visibility, reflectedScene.a, style.response.w);
        }
        const float grazing = 1.0 - saturate(dot(normal, towardEye));
        const float finish = lighting.printResponse.z;
        if (ink.a > 0 && finish > 0) {
            // Premultiplied artwork masks a second BRDF. Mix radiances,
            // keeping the parent metal out of matte lettering and edge texels.
            const float4 response = finish == 1 ? float4(0, 0.86, 0, 0)
                                  : finish == 2 ? float4(0.05, 0.24, 0, 0)
                                                : float4(0.97, 0.18, 0, 0);
            const float3 pigment = studioRadiance(ink.rgb / ink.a, normal, towardEye, response, lighting,
                                                   visibility, reflectedScene, v.cameraRelative, probe, indirect);
            radiance = mix(radiance, pigment, ink.a);
        }
        float alpha = v.color.a;
        if (style.response.w == 12.0 || style.response.w == 13.0 || style.response.w == 18.0 || style.response.w == 19.0) {
            if (dot(normal, towardEye) <= 0) discard_fragment();
            const bool grease = style.response.w == 18.0;
            const float density = grease ? 0.48 : style.response.w == 19.0 ? 0.68 : style.response.w == 13.0 ? 0.36 : 0.14;
            const float edge = powr(grazing, 3.0);
            const float glint = saturate(max3(radiance.x, radiance.y, radiance.z) - 0.72);
            alpha = saturate(density + 0.86 * edge + (style.response.w == 19.0 ? 0.08 : 0.5) * glint);
            const float coverage = finish > 0 ? ink.a : 0;
            alpha = mix(alpha, 1.0, coverage);
            radiance += (grease ? float3(1.0, 0.60, 0.09) : float3(0.76, 0.92, 1.0)) * (edge * (1.0 - coverage));
        }
        return float4(studioDisplayColor(radiance * lighting.exposure, lighting.printResponse.x), alpha);
    }
    float3 lightDirection = normalize(float3(-0.35, -0.55, 1.0));
    float diffuse = saturate(dot(normal, lightDirection));
    float metallic = surface.x, roughness = surface.y;
    if (roughness == 0.0) { return float4(color * (0.38 + 0.62 * diffuse), v.color.a); }

    float3 towardEye = normalize(eye.xyz - v.cameraRelative * eye.w);
    float3 halfDirection = lightDirection + towardEye;
    halfDirection *= rsqrt(max(1e-6, dot(halfDirection, halfDirection)));
    float highlight = powr(saturate(dot(normal, halfDirection)), mix(100.0, 7.0, roughness));
    float grazing = 1.0 - saturate(dot(normal, towardEye));
    float3 reflectance = mix(float3(0.055), color, metallic);
    float3 shaded = color * (0.42 + mix(0.55, 0.34, metallic) * diffuse)
        + reflectance * (0.55 * highlight + 0.20 * grazing * grazing);
    // Broad reflected strips make curved, finished surfaces readable while orbiting.
    // Use the view direction and the existing BRDF inputs, without a Studio pass.
    const float3 reflected = reflect(-towardEye, normal);
    const float softness = 0.05 + 0.32 * roughness;
    const float keyStrip = 1.0 - smoothstep(0.04, 0.04 + softness, abs(reflected.z - 0.56));
    const float rimStrip = 1.0 - smoothstep(0.015, 0.015 + softness, abs(reflected.z + 0.23));
    const float softFill = 0.10 + 0.07 * saturate(normal.z);
    const float sheen = (keyStrip * 0.42 + rimStrip * 0.28) * (1.0 - roughness);
    shaded += color * softFill + mix(float3(0.42), color, metallic * 0.65) * sheen;
    // Presentation captures add a broad camera-facing fill to the fixed viewport key light.
    if (style.response.w == 0.0) shaded += style.response.z * color * (0.35 + 0.65 * saturate(dot(normal, towardEye)));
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
    return viewportColor(v, styles[v.body], section, eye, lighting, float4(1), float4(0), probe, logo);
}

// One expanded triangle list for the acceleration structure and barycentric hit shading.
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
    const float3 p = rotatePreview(as_type<float3>(v.positionAndOrigin.xyz), rotation)
                   + origins[v.positionAndOrigin.w].xyz;
    const float3 normal = rotatePreview(v.normal.xyz, rotation);
    output[bodyAndStart.y + i] = {float4(p, 1), float4(normal, float(bodyAndStart.x))};
}

// Clip secondary rays at the same cut plane used to discard rasterized fragments.
static raytracing::ray studioRay(float3 origin, float3 direction, float4 plane, float epsilon, float reach = INFINITY) {
    const float rate = dot(plane.xyz, direction);
    const float limit = rate < 0 ? max(epsilon, -plane.w / rate) : INFINITY;
    return raytracing::ray(origin, direction, epsilon, min(limit, reach));
}

static float3 studioHitNormal(const device StudioTraceVertex *tri, float2 uv) {
    return normalize(tri[0].normalAndBody.xyz * (1 - uv.x - uv.y)
                   + tri[1].normalAndBody.xyz * uv.x + tri[2].normalAndBody.xyz * uv.y);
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
    for (uint i = 0; i < 3; ++i) {
        const float3 light = lights[i].xyz;
        if (!any(tints[i] > 0) || dot(light, n) <= 0) { continue; }
        const float3 horizontal = normalize(float3(-light.y, light.x, 0));
        const float3 vertical = cross(light, horizontal);
        float blocked = 0, total = 0;
        for (uint j = 0; j < samples; ++j) {
            const float angle = phase + float(j) * 2.3999632;
            const float offset = lighting.printResponse.w > 0 ? fract(phase * 0.15915494 + lighting.printResponse.w * 0.137) : 0.5;
            const float radius = 0.58 * lighting.shadowSpread * lights[i].w * sqrt((float(j) + offset) / float(samples));
            const float3 sample = normalize(light + radius * (cos(angle) * horizontal + sin(angle) * vertical));
            // At grazing angles part of the source can fall below the horizon.
            // Those rays would intersect the receiver itself.
            const float cosine = dot(n, sample);
            if (cosine <= 0) { continue; }
            total += cosine;
            const auto hit = tracer.intersect(studioRay(origin, sample, plane, epsilon), scene);
            if (hit.type == raytracing::intersection_type::triangle) { blocked += cosine; }
        }
        visibility[i] = 1.0 - blocked / max(total, 1e-6);
    }
    return visibility;
}

fragment float4 studioTraceFragment(Varying v [[stage_in]], constant SurfaceStyle &style [[buffer(0)]],
                                    constant float4 &section [[buffer(1)]], constant float4 &eye [[buffer(2)]],
                                    constant StudioLighting &lighting [[buffer(3)]],
                                    raytracing::primitive_acceleration_structure scene [[buffer(4)]],
                                    const device StudioTraceVertex *vertices [[buffer(5)]],
                                    const device SurfaceStyle *materials [[buffer(6)]],
                                    constant float4 &relativeOrigin [[buffer(7)]], texture2d<half> probe [[texture(1)]], texture2d<half> logo [[texture(2)]]) {
    if (dot(section, float4(v.cameraRelative, 1)) < 0) { discard_fragment(); }
    const float3 n = normalize(v.normal);
    const float3 towardEye = normalize(eye.xyz - v.cameraRelative * eye.w);
    const float3 point = v.cameraRelative + relativeOrigin.xyz;
    const float epsilon = max(0.0001, max3(abs(point.x), abs(point.y), abs(point.z)) * 2e-6);
    const float3 origin = point + n * epsilon;
    const float4 plane = float4(section.xyz, dot(section, float4(v.cameraRelative + n * epsilon, 1)));
    raytracing::intersector<raytracing::triangle_data> tracer;
    tracer.assume_geometry_type(raytracing::geometry_type::triangle);
    // Rotate a low-discrepancy disk per pixel to soften penumbrae without
    // temporal accumulation. Its angular radius follows each Studio source.
    const float3 tints[] = {lighting.keyTint.rgb, lighting.fillTint.rgb, lighting.rimTint.rgb};
    const float4 lights[] = {lighting.keyDirection, lighting.fillDirection, lighting.rimDirection};
    const float pass = lighting.printResponse.w;
    const float noise = fract(52.9829189 * fract(dot(v.position.xy, float2(0.06711056, 0.00583715))));
    const float phase = 6.2831853 * fract(noise + pass * 0.61803399);
    float4 visibility = studioLightVisibility(scene, lighting, n, origin, plane, epsilon, phase, lighting.shadowSamples);
    // Cosine-weighted hemisphere samples also integrate diffuse transfer:
    // the sampling density cancels the receiver's cosine and 1/pi.
    float3 indirect = 0;
    if (pass > 0) {
        // One cosine-weighted path per pass. Combine explicit area-light
        // visibility at each vertex with the next diffuse bounce. Update
        // both the clip plane and bias in each new ray's coordinate frame.
        float3 throughput = 1;
        float3 start = origin, normal = n;
        float4 clip = plane;
        float bias = epsilon;
        float2 random = fract(v.position.xy * float2(0.75487766, 0.56984029) + noise);
        tracer.accept_any_intersection(false);
        for (uint depth = 0; depth < 3; ++depth) {
            const float2 step = depth == 0 ? float2(0.75487766, 0.56984029)
                              : depth == 1 ? float2(0.41421356, 0.73205081) : float2(0.23606798, 0.64575131);
            random = fract(random.yx + step * pass);
            const float3 u = normalize(cross(normal, abs(normal.z) < 0.95 ? float3(0,0,1) : float3(0,1,0)));
            const float angle = random.x * (2 * M_PI_F);
            const float3 direction = sqrt(random.y) * (cos(angle) * u + sin(angle) * cross(normal, u))
                                   + sqrt(1.0 - random.y) * normal;
            const auto hit = tracer.intersect(studioRay(start, direction, clip, bias), scene);
            if (hit.type != raytracing::intersection_type::triangle) {
                // The primary miss already receives the analytic environment.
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
            const device StudioTraceVertex *tri = vertices + 3 * hit.primitive_id;
            normal = studioHitNormal(tri, hit.triangle_barycentric_coord);
            if (dot(normal, direction) >= 0) { break; }
            const SurfaceStyle other = materials[uint(tri[0].normalAndBody.w)];
            throughput *= linearFromSRGB(saturate(other.tint.rgb)) * (1 - 0.78 * other.response.x);
            if (max3(throughput.r, throughput.g, throughput.b) < 0.002) { break; }
            const float3 point2 = start + hit.distance * direction;
            bias = max(0.0001, max3(abs(point2.x), abs(point2.y), abs(point2.z)) * 2e-6);
            const float3 next = point2 + normal * bias;
            clip.w += dot(clip.xyz, next - start);
            start = next;
            const float4 visible = studioLightVisibility(scene, lighting, normal, start, clip, bias, phase + angle, 1);
            for (uint k = 0; k < 3; ++k) {
                indirect += throughput * tints[k] * visible[k] * saturate(dot(lights[k].xyz, normal));
            }
        }
        if (lighting.occlusionRadius > 0) { indirect *= lighting.colorBounce; }
    } else if (lighting.occlusionRadius > epsilon) {
        tracer.accept_any_intersection(false);
        const float3 u = normalize(cross(n, abs(n.z) < 0.95 ? float3(0, 0, 1) : float3(0, 1, 0)));
        const float3 w = cross(n, u);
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
                const device StudioTraceVertex *tri = vertices + 3 * hit.primitive_id;
                const float3 normal = studioHitNormal(tri, hit.triangle_barycentric_coord);
                if (dot(normal, direction) >= 0) { continue; }
                const SurfaceStyle other = materials[uint(tri[0].normalAndBody.w)];
                const float3 albedo = linearFromSRGB(saturate(other.tint.rgb)) * (1.0 - 0.5 * other.response.x);
                const float3 point2 = origin + hit.distance * direction;
                const float bias = max(0.0001, max3(abs(point2.x), abs(point2.y), abs(point2.z)) * 2e-6);
                const float3 origin2 = point2 + normal * bias;
                const float4 plane2 = float4(plane.xyz, plane.w + dot(plane.xyz, origin2 - origin));
                // Only diffuse light returns from the first hit. Test each
                // light center so unlit recesses do not glow through walls.
                float3 incoming = lighting.ambient;
                for (uint k = 0; k < 3; ++k) {
                    const float cosine = dot(lights[k].xyz, normal);
                    if (!any(tints[k] > 0) || cosine <= 0) { continue; }
                    const auto shadow = tracer.intersect(studioRay(origin2, lights[k].xyz, plane2, bias), scene);
                    if (shadow.type == raytracing::intersection_type::none) { incoming += cosine * tints[k]; }
                }
                indirect += weight * albedo * incoming;
            }
        }
        visibility.w = saturate(1.0 - occlusion / float(count));
        indirect *= lighting.colorBounce / float(count);
    }
    float4 bounce = 0;
    const float glossInk = lighting.printResponse.z >= 2
        ? decalInk(v.color.rgb, style, logo, lighting.printResponse.y).a : 0;
    if (lighting.reflections > 0 && (style.response.x > 0 || glossInk > 0)) {
        tracer.accept_any_intersection(false);
        const float3 axis = reflect(-towardEye, n);
        const float3 u = normalize(cross(axis, abs(axis.z) < 0.95 ? float3(0, 0, 1) : float3(0, 1, 0)));
        const float3 w = cross(axis, u);
        const uint count = lighting.reflectionSamples;
        // Trace the outer interface of coated paint.
        const float roughness = mix(style.response.w == 5.0 ? 0.10 : style.response.y,
                                    lighting.printResponse.z == 2 ? 0.24 : 0.18, glossInk);
        const float spread = roughness * roughness;
        float valid = 0;
        for (uint j = 0; j < count; ++j) {
            float3 direction = axis;
            if (count > 1 || pass > 0) {
                const float angle = phase + float(j) * 2.3999632;
                const float offset = pass > 0 ? fract(noise + pass * 0.41421356) : 0.5;
                const float radius = spread * sqrt((float(j) + offset) / float(count));
                direction = normalize(axis + radius * (cos(angle) * u + sin(angle) * w));
                if (dot(direction, n) <= 0) { continue; }
            }
            valid += 1;
            const auto hit = tracer.intersect(studioRay(origin, direction, plane, epsilon), scene);
            if (hit.type == raytracing::intersection_type::triangle) {
                const device StudioTraceVertex *tri = vertices + 3 * hit.primitive_id;
                const float3 normal = studioHitNormal(tri, hit.triangle_barycentric_coord);
                const SurfaceStyle other = materials[uint(tri[0].normalAndBody.w)];
                // Rebase the clip distance and the self-hit bias at the intermediate reflector.
                const float3 point2 = origin + hit.distance * direction;
                const float bias = max(0.0001, max3(abs(point2.x), abs(point2.y), abs(point2.z)) * 2e-6);
                const float3 origin2 = point2 + normal * bias;
                const float4 plane2 = float4(plane.xyz, plane.w + dot(plane.xyz, origin2 - origin));
                // Spread the shadow budget over the rough reflection lobe.
                // Vary disk orientation between rays even for one shadow sample.
                const float shadowPhase = phase + float(j) * 2.3999632;
                const float4 visible2 = studioLightVisibility(scene, lighting, normal, origin2, plane2,
                                                              bias, shadowPhase, lighting.reflectedShadowSamples);
                float4 nested = 0;
                if (lighting.reflectionDepth == 2 && other.response.x > 0 && other.response.y < 1
                    && dot(direction, normal) < 0) {
                    const float3 direction2 = reflect(direction, normal);
                    const auto hit2 = tracer.intersect(studioRay(origin2, direction2, plane2, bias), scene);
                    if (hit2.type == raytracing::intersection_type::triangle) {
                        const device StudioTraceVertex *tri2 = vertices + 3 * hit2.primitive_id;
                        const float3 normal2 = studioHitNormal(tri2, hit2.triangle_barycentric_coord);
                        const SurfaceStyle last = materials[uint(tri2[0].normalAndBody.w)];
                        const float3 point3 = origin2 + hit2.distance * direction2;
                        const float bias3 = max(0.0001, max3(abs(point3.x), abs(point3.y), abs(point3.z)) * 2e-6);
                        const float3 origin3 = point3 + normal2 * bias3;
                        const float4 plane3 = float4(plane.xyz, plane.w + dot(plane.xyz, origin3 - origin));
                        const float4 visible3 = studioLightVisibility(scene, lighting, normal2, origin3, plane3,
                                                                      bias3, shadowPhase + 1.618, lighting.reflectedShadowSamples);
                        nested = float4(studioRadiance(last.tint.rgb, normal2, -direction2, last.response,
                                                      lighting, visible3, float4(0), point3 - relativeOrigin.xyz, probe), 1);
                    }
                }
                // Each surface applies its own tint, Fresnel and roughness in scene-linear light.
                // Exposure and display mapping happen only at the camera.
                bounce += float4(studioRadiance(other.tint.rgb, normal, -direction, other.response, lighting,
                                               visible2, nested, point2 - relativeOrigin.xyz, probe), 1);
            }
        }
        // Only hits contribute scene radiance. Misses retain the analytic
        // softboxes and environment via the coverage term in studioRadiance.
        bounce.rgb /= max(bounce.a, 1.0);
        bounce.a /= max(valid, 1.0);
    }
    return viewportColor(v, style, section, eye, lighting, visibility, bounce, probe, logo, indirect);
}

vertex float4 blueprintContourVertex(uint index [[vertex_id]]) {
    const float2 triangle[] = {float2(-1, -1), float2(3, -1), float2(-1, 3)};
    return float4(triangle[index], 0, 1);
}

// Convert Metal depth to signed millimeters from the camera target. The
// perspective row accounts for magnification at each point in front of the lens.
static float studioDefocus(float depth, float4 projection, float4 lens) {
    if (depth >= 1.0) return 0;
    const float z = (depth - projection.y) / (projection.x - depth * projection.z);
    return min(lens.z, abs(z - lens.x) * lens.y / max(0.01, 1.0 + z * projection.z));
}

fragment float4 studioFocusFragment(float4 position [[position]], texture2d<float> image [[texture(0)]],
                                    depth2d<float> depth [[texture(1)]],
                                    constant float4 &projection [[buffer(0)]], constant float4 &lens [[buffer(1)]]) {
    const uint2 size(image.get_width(), image.get_height());
    const uint2 pixel = uint2(position.xy);
    const float center = depth.read(pixel);
    const float radius = studioDefocus(center, projection, lens);
    float4 accumulated = image.read(pixel);
    float total = 1.0;
    // Sample a disk rather than a square kernel. The depth test stops sharp
    // near silhouettes from bleeding into an out-of-focus rear surface.
    // Preserve small bright highlights with a luminance-weighted disk.
    // Keep the near-focus pass inexpensive and concentrate taps at wide apertures.
    const int taps = radius > 4.0 ? 60 : 36;
    for (int i = 0; i < taps; ++i) {
        const float angle = i * 2.39996323;
        const float distance = max(radius, lens.z * 0.25) * sqrt((i + 0.5) / float(taps));
        const uint2 p = uint2(clamp(position.xy + distance * float2(cos(angle), sin(angle)),
                                    float2(0), float2(size) - 1.0));
        const float d = depth.read(p);
        const float other = studioDefocus(d, projection, lens);
        float reach = d < center - 0.0001 ? other : radius;
        const float weight = smoothstep(distance - 0.6, distance + 0.6, reach) * smoothstep(0.25, 1.0, reach);
        const float4 sampleColor = image.read(p);
        const float luma = dot(sampleColor.rgb, float3(0.2126, 0.7152, 0.0722));
        const float highlight = smoothstep(0.74, 1.0, luma) * smoothstep(1.0, 5.0, reach);
        const float contribution = weight * (1.0 + 1.25 * highlight);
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
    // Stable sub-pixel dithering avoids bands on the 8-bit color target.
    const float noise = fract(52.9829189 * fract(dot(position.xy, float2(0.06711056, 0.00583715))));
    return float4(mix(start.rgb, end.rgb, amount) + (noise - 0.5) / 255.0, 1);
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
    const float fringe = viewportAndRadius.w;
    const float radius = viewportAndRadius.z + fringe;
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
            float3(length, radius, fringe), depths, start, end};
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
    if (dot(fromCenter, fromCenter) > stroke.lengthRadiusFringe.y * stroke.lengthRadiusFringe.y) { discard_fragment(); }

    const float fraction = along / stroke.lengthRadiusFringe.x;
    const float3 world = mix(stroke.start, stroke.end, fraction);
    if (dot(section, float4(world, 1)) < 0) { discard_fragment(); }
    const float depth = mix(stroke.depths.x, stroke.depths.y, fraction);
    if (depth < 0 || depth > 1) { discard_fragment(); }
    // MSAA resolves each sample independently. Without multisampling, integrate
    // a one-pixel filter around the same centerline, including the round caps.
    float coverage = 1;
    if (stroke.lengthRadiusFringe.z > 0) {
        const float outer = stroke.lengthRadiusFringe.y;
        const float distance = length(fromCenter);
        coverage = saturate(outer - distance) - saturate(1 - outer - distance);
    }
    return {float4(tint.rgb, tint.a * coverage), depth};
}

static float blueprintDepth(depth2d<float, access::read> depth, uint2 pixel, uint) {
    return depth.read(pixel);
}

static float blueprintDepth(depth2d_ms<float, access::read> depth, uint2 pixel, uint sampleIndex) {
    return depth.read(pixel, sampleIndex);
}

// Use one contour kernel for both the live view and large single-sample PNGs.
template<typename Depth>
static float4 blueprintContour(float4 position, uint sampleIndex, Depth depth, float4 ink, float4 dividerScaleAndWeight) {
    const int2 pixel = int2(position.xy);
    if (blueprintDepth(depth, uint2(pixel), sampleIndex) == 1) { discard_fragment(); }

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

fragment float4 blueprintContourFragment(float4 position [[position]],
                                         depth2d<float, access::read> depth [[texture(0)]],
                                         constant float4 &ink [[buffer(0)]],
                                         constant float4 &dividerScaleAndWeight [[buffer(1)]]) {
    return blueprintContour(position, 0, depth, ink, dividerScaleAndWeight);
}

fragment float4 blueprintAntialiasedContourFragment(float4 position [[position]],
                                                   uint sampleIndex [[sample_id]],
                                                   depth2d_ms<float, access::read> depth [[texture(0)]],
                                                   constant float4 &ink [[buffer(0)]],
                                                   constant float4 &dividerScaleAndWeight [[buffer(1)]]) {
    return blueprintContour(position, sampleIndex, depth, ink, dividerScaleAndWeight);
}

fragment float4 blueprintCompositeFragment(float4 position [[position]],
                                           texture2d<float, access::read> resolved [[texture(0)]]) {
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
    const float2 projected = original.xy + footprint.zw * original.z;
    return {float4(projected * footprint.xy, 0, 1), original, original.z * footprint.x * 0.5};
}

fragment float4 studioShadowCasterFragment(StudioShadowCaster v [[stage_in]], constant float4 &section [[buffer(0)]]) {
    if (dot(section, float4(v.original, 1)) < 0.0) { discard_fragment(); }
    // Store nested footprints for contact, nearby surfaces and the full
    // silhouette. Raised parts shed their tight shadow first.
    const float2 proximity = exp2(-max(v.height, 0.0) * float2(105.0, 14.0));
    return float4(proximity, 1, 1);
}

fragment float4 studioShadowBlurFragment(float4 position [[position]], texture2d<float> source [[texture(0)]],
                                         constant float2 &direction [[buffer(0)]]) {
    constexpr sampler linearClamp(min_filter::linear, mag_filter::linear, address::clamp_to_edge);
    const float2 texel = 1.0 / float2(source.get_width(), source.get_height());
    const float2 pixel = position.xy * texel;
    const float3 sigma = float3(1.6, 4.5, 11.0);
    float3 mask = source.sample(linearClamp, pixel).rgb;
    float3 total = 1.0;
    // Each bilinear tap covers two neighboring texels. All three widths
    // share the same samples in both passes, only when the mask changes.
    for (int i = 1; i < 30; i += 2) {
        const float distance = float(i) + 0.5;
        const float2 delta = direction * texel * distance;
        const float3 weight = 2.0 * exp(-0.5 * distance * distance / (sigma * sigma));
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
    const float3 point = center.xyz + float3(xy * size, 0);
    return {projection * float4(point, 1), float2(xy.x + 0.5, 0.5 - xy.y)};
}

fragment float4 studioShadowReceiverFragment(StudioShadowReceiver v [[stage_in]], texture2d<float> shadow [[texture(0)]]) {
    constexpr sampler linearClamp(min_filter::linear, mag_filter::linear, address::clamp_to_edge);
    const float3 layers = shadow.sample(linearClamp, v.uv).rgb;
    return float4(0, 0, 0, dot(layers, float3(0.44, 0.24, 0.19)));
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

fragment float4 studioAOSampleFragment(float4 position [[position]],
                                       texture2d<float, access::read> normals [[texture(0)]],
                                       depth2d<float, access::read> depths [[texture(1)]],
                                       constant float4x4 &inverse [[buffer(0)]], constant float &radius [[buffer(1)]]) {
    const int2 pixel = int2(position.xy);
    const int2 size = int2(normals.get_width(), normals.get_height());
    const float4 normalSample = normals.read(uint2(pixel));
    if (normalSample.a < 0.5) { return float4(0); }
    const float centerDepth = depths.read(uint2(pixel));
    if (centerDepth >= 1.0) { return float4(0); }
    const float2 texel = 1.0 / float2(size);
    const float2 uv = (float2(pixel) + 0.5) * texel;
    const float3 center = studioAOPosition(uv, centerDepth, inverse);
    const float3 normal = normalize(normalSample.xyz * 2.0 - 1.0);
    const float spacing = max(1e-6, length(studioAOPosition(uv + float2(texel.x, 0), centerDepth, inverse) - center));
    const float reach = clamp(radius / spacing, 2.0, 22.0);
    const float phase = float((pixel.x + 2 * pixel.y) & 3) * 0.18;
    float occlusion = 0.0;
    for (int i = 0; i < 12; ++i) {
        const float angle = i < 4 ? float(i) * (M_PI_F * 0.5) + phase : float(i) * 2.399963 + phase;
        // Reserve the inner ring for contact shadows at a broad AO radius.
        const float distanceInPixels = i < 4 ? min(reach, 3.5) * (0.35 + 0.19 * i)
                                             : reach * sqrt((float(i) - 3.5) / 8.0);
        const int2 neighbor = int2(floor(float2(pixel) + 0.5 + float2(cos(angle), sin(angle)) * distanceInPixels));
        if (any(neighbor < 0) || any(neighbor >= size) || normals.read(uint2(neighbor)).a < 0.5) { continue; }
        const float depth = depths.read(uint2(neighbor));
        if (depth >= 1.0) { continue; }
        const float3 offset = studioAOPosition((float2(neighbor) + 0.5) * texel, depth, inverse) - center;
        const float distance = length(offset);
        if (distance <= 1e-6 || distance >= radius) { continue; }
        const float horizon = dot(normal, offset) / distance;
        occlusion += max(0.0, horizon - 0.12) * (1.0 - smoothstep(radius * 0.12, radius, distance));
    }
    return float4(min(occlusion * 0.105, 0.30), 0, 0, 1);
}

fragment float4 studioAOCompositeFragment(float4 position [[position]],
                                          texture2d<float, access::read> normals [[texture(0)]],
                                          depth2d<float, access::read> depths [[texture(1)]],
                                          texture2d<float, access::read> occlusion [[texture(2)]],
                                          depth2d<float, access::read> solidDepth [[texture(3)]],
                                          constant float4x4 &inverse [[buffer(0)]], constant float &radius [[buffer(1)]]) {
    const float depth = solidDepth.read(uint2(position.xy));
    // Neither the backdrop nor the ground shadow writes solid depth.
    if (depth >= 1.0) { discard_fragment(); }
    const float2 uv = position.xy / float2(solidDepth.get_width(), solidDepth.get_height());
    const float3 center = studioAOPosition(uv, depth, inverse);
    const int2 size = int2(normals.get_width(), normals.get_height());
    const float2 low = uv * float2(size) - 0.5;
    const int2 base = int2(floor(low));
    const float2 part = fract(low);
    float total = 0.0;
    float coverage = 0.0;
    for (int j = 0; j <= 1; ++j) {
        for (int i = 0; i <= 1; ++i) {
            const int2 point = base + int2(i, j);
            if (any(point < 0) || any(point >= size)) { continue; }
            const float4 normal = normals.read(uint2(point));
            if (normal.a < 0.5) { continue; }
            const float sampleDepth = depths.read(uint2(point));
            if (sampleDepth >= 1.0) { continue; }
            const float3 surface = studioAOPosition((float2(point) + 0.5) / float2(size), sampleDepth, inverse);
            const float separation = abs(dot(normalize(normal.xyz * 2.0 - 1.0), center - surface));
            const float proximity = 1.0 - smoothstep(0.0, max(1e-4, radius * 0.10), separation);
            const float weight = (i == 0 ? 1.0 - part.x : part.x) * (j == 0 ? 1.0 - part.y : part.y) * proximity;
            total += weight * occlusion.read(uint2(point)).r;
            coverage += weight;
        }
    }
    const float opacity = total / max(coverage, 0.5);
    return float4(0, 0, 0, opacity);
}

// Three adjacent pixels of the same body give a reliable leader target.
// Only the rightmost interior and boundary of each run can win. This avoids
// contending on a single atomic for every pixel of a large face.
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
    // 4096 px maximum. Prefer interiors, larger x, smaller distance to
    // center, then the earlier scanline. Bit 25 distinguishes (0,0) from nil.
    const int dy = int(p.y) - int(owners.get_height() / 2);
    const uint rank = 2u * abs(dy) - uint(dy < 0);
    const uint key = (1u << 25) | (uint(inside) << 24) | (p.x << 12) | (4095u - rank);
    atomic_fetch_max_explicit(&winners[id - 1], key, memory_order_relaxed);
}


// Maintain a linear-light running mean of complete composited passes.
// Keep alpha separate so a transparent PNG has the same matte as the preview.
kernel void accumulateStudioPass(texture2d<float, access::read> source [[texture(0)]],
                                 texture2d<half, access::read_write> average [[texture(1)]],
                                 texture2d<float, access::write> destination [[texture(2)]],
                                 constant uint2 &progress [[buffer(0)]],
                                 uint2 pixel [[thread_position_in_grid]]) {
    const float4 sample = source.read(pixel);
    const float4 value = float4(linearFromSRGB(sample.rgb), sample.a);
    const float4 previous = progress.x == 1 ? value : float4(average.read(pixel));
    const float4 mean = mix(previous, value, 1.0 / float(progress.x));
    average.write(half4(mean), pixel);
    if (progress.x == progress.y) {
        destination.write(float4(srgbFromLinear(mean.rgb), mean.a), pixel);
    }
}

// Exactly one 32-wide SIMD group per word, including the padded last word.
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
