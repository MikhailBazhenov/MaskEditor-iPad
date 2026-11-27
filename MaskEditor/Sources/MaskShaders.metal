#include <metal_stdlib>
using namespace metal;

struct QuadVertex {
    float4 position [[position]];
    float2 uv;
};

struct ViewParams {
    float2 viewSize;
    float2 imageSize;
    float2 imageOrigin;
    float scale;
    float opacity;
    uint mode;
    uint showGrid;
};

struct StrokeParams {
    float2 start;
    float2 end;
    float radius;
    uint pixelValue;
    uint2 origin;
};

vertex QuadVertex maskQuad(uint vertexID [[vertex_id]]) {
    const float2 points[4] = {
        float2(-1, -1), float2(1, -1), float2(-1, 1), float2(1, 1)
    };
    const float2 p = points[vertexID];
    QuadVertex output;
    output.position = float4(p, 0, 1);
    output.uv = float2((p.x + 1) * 0.5, 1 - (p.y + 1) * 0.5);
    return output;
}

fragment float4 maskComposite(QuadVertex input [[stage_in]],
                               texture2d<float, access::sample> photo [[texture(0)]],
                               texture2d<uint, access::read> mask [[texture(1)]],
                               constant ViewParams& params [[buffer(0)]]) {
    float2 screen = input.uv * params.viewSize;
    float2 p = (screen - params.imageOrigin) / params.scale;
    if (p.x < 0 || p.y < 0 || p.x >= params.imageSize.x || p.y >= params.imageSize.y) {
        return float4(0.07, 0.085, 0.10, 1);
    }
    uint2 at = uint2(floor(p));
    float m = float(mask.read(at).r) / 255.0;
    float3 color;
    if (params.mode == 2) { // original grayscale mask (no resampling)
        color = float3(m);
    } else {
        constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
        constexpr sampler nearestSampler(coord::normalized, address::clamp_to_edge, filter::nearest);
        float2 uv = (p + 0.5) / params.imageSize;
        float3 rgb = params.scale >= 3.0 ? photo.sample(nearestSampler, uv).rgb : photo.sample(linearSampler, uv).rgb;
        color = params.mode == 1 ? rgb : mix(rgb, float3(1.0, 0.22, 0.52), m * params.opacity);
    }
    if (params.showGrid != 0 && params.scale >= 12.0) {
        float edge = min(fract(p.x), fract(p.y));
        float gridAlpha = edge < (0.65 / params.scale) ? 0.22 : 0.0;
        color = mix(color, float3(1.0), gridAlpha);
    }
    return float4(color, 1);
}

// One GPU invocation per pixel IN THE SMALL STROKE RECTANGLE, never per full mask.
kernel void maskPaint(texture2d<uint, access::read_write> mask [[texture(0)]],
                       constant StrokeParams& params [[buffer(0)]],
                       uint2 local [[thread_position_in_grid]]) {
    uint2 pixel = params.origin + local;
    if (pixel.x >= mask.get_width() || pixel.y >= mask.get_height()) return;
    float2 center = float2(pixel) + 0.5;
    float2 direction = params.end - params.start;
    float lengthSquared = dot(direction, direction);
    float t = lengthSquared > 0 ? clamp(dot(center - params.start, direction) / lengthSquared, 0.0, 1.0) : 0.0;
    float2 closest = params.start + direction * t;
    float2 delta = center - closest;
    if (dot(delta, delta) <= params.radius * params.radius) {
        mask.write(uint4(params.pixelValue, 0, 0, 1), pixel);
    }
}
