#include <metal_stdlib>
#include <simd/simd.h>

#import "ShaderTypes.h"

using namespace metal;

struct VertexOut {
    float4 position [[position]];
    float2 texCoord;
    uint eyeIndex [[flat]];
};

struct HUDVertexOut {
    float4 position [[position]];
    float2 texCoord;
};

static float lineBandMask(float distance, float halfWidth) {
    float antiAlias = max(fwidth(distance), 0.00018);
    return 1.0 - smoothstep(halfWidth, halfWidth + antiAlias, distance);
}

static float segmentRangeMask(float distance, float start, float end) {
    float antiAlias = max(fwidth(distance), 0.00018);
    float afterStart = smoothstep(start - antiAlias, start, distance);
    float beforeEnd = 1.0 - smoothstep(end, end + antiAlias, distance);
    return saturate(afterStart * beforeEnd);
}

static float reticleMask(float2 uv, float2 center, float halfWidth) {
    float2 delta = abs(uv - center);
    float gap = 0.012;
    float length = 0.062;
    float horizontal = lineBandMask(delta.y, halfWidth) *
        segmentRangeMask(delta.x, gap, length);
    float vertical = lineBandMask(delta.x, halfWidth) *
        segmentRangeMask(delta.y, gap, length);
    return saturate(max(horizontal, vertical));
}

static float luma(float3 color) {
    return dot(color, float3(0.299, 0.587, 0.114));
}

static float centerWindowMask(float2 uv, float2 center) {
    float2 delta = abs(uv - center);
    float2 halfExtent = float2(0.085, 0.06);
    float fade = 0.018;
    float horizontal =
        1.0 - smoothstep(halfExtent.x, halfExtent.x + fade, delta.x);
    float vertical =
        1.0 - smoothstep(halfExtent.y, halfExtent.y + fade, delta.y);
    return saturate(horizontal * vertical);
}

static float originDotMask(float2 uv, float2 center) {
    float distance = length((uv - center) * float2(1.0, 1.35));
    float dotMask = lineBandMask(distance, 0.0018);
    return saturate(dotMask);
}

static float originRingMask(float2 uv, float2 center) {
    float distance = length((uv - center) * float2(1.0, 1.35));
    float ringMask =
        lineBandMask(abs(distance - 0.014), 0.00075);
    return saturate(ringMask);
}

static float videoContourMask(
    texture2d<float> stereoFrame,
    sampler textureSampler,
    float2 packedUV,
    float2 eyeUV,
    float2 center
) {
    float window = centerWindowMask(eyeUV, center);
    if (window <= 0.0) {
        return 0.0;
    }

    float2 texel = float2(
        1.0 / float(stereoFrame.get_width()),
        1.0 / float(stereoFrame.get_height())
    );
    float left = luma(
        stereoFrame.sample(textureSampler, packedUV - float2(texel.x, 0.0)).rgb
    );
    float right = luma(
        stereoFrame.sample(textureSampler, packedUV + float2(texel.x, 0.0)).rgb
    );
    float up = luma(
        stereoFrame.sample(textureSampler, packedUV - float2(0.0, texel.y)).rgb
    );
    float down = luma(
        stereoFrame.sample(textureSampler, packedUV + float2(0.0, texel.y)).rgb
    );
    float edge = abs(right - left) + abs(down - up);
    return smoothstep(0.06, 0.19, edge) * window;
}

vertex VertexOut stereoVertexShader(
    uint vertexID [[vertex_id]],
    ushort ampID [[amplification_id]],
    constant StereoVertex *vertices [[buffer(BufferIndexVertices)]],
    constant Uniforms &uniforms [[buffer(BufferIndexUniforms)]],
    constant ViewProjectionArray &viewProjectionArray
        [[buffer(BufferIndexViewProjection)]]
) {
    StereoVertex meshVertex = vertices[vertexID];

    VertexOut out;
    float4 position = float4(meshVertex.position, 1.0);
    out.position = viewProjectionArray.viewProjectionMatrix[ampID] *
        uniforms.modelMatrix * position;
    out.texCoord = meshVertex.texCoord;
    out.eyeIndex = ampID;
    return out;
}

fragment float4 stereoFragmentShader(
    VertexOut in [[stage_in]],
    constant Uniforms &uniforms [[buffer(BufferIndexUniforms)]],
    texture2d<float> stereoFrame [[texture(TextureIndexStereoFrame)]]
) {
    constexpr sampler textureSampler(
        mip_filter::linear,
        mag_filter::linear,
        min_filter::linear,
        address::clamp_to_zero
    );

    float2 eyeUV = in.texCoord;
    if (in.eyeIndex == 1 && uniforms.showAdjusted > 0.5) {
        eyeUV.x += uniforms.rightOffsetUV;
    }

    if (eyeUV.x < 0.0 || eyeUV.x > 1.0 ||
        eyeUV.y < 0.0 || eyeUV.y > 1.0) {
        return float4(0.0, 0.0, 0.0, 1.0);
    }

    float2 packedUV = eyeUV;
    packedUV.x = (in.eyeIndex == 0) ?
        eyeUV.x * 0.5 : 0.5 + eyeUV.x * 0.5;

    float4 color = stereoFrame.sample(textureSampler, packedUV);
    if (uniforms.showCrosshair > 0.5) {
        float contour = videoContourMask(
            stereoFrame,
            textureSampler,
            packedUV,
            in.texCoord,
            uniforms.viewportCenter
        );
        float mask = reticleMask(
            eyeUV,
            uniforms.viewportCenter,
            0.00055
        );
        float outline = reticleMask(
            eyeUV,
            uniforms.viewportCenter,
            0.00125
        );
        float3 crossColor = in.eyeIndex == 0 ?
            float3(0.0, 1.0, 1.0) : float3(1.0, 0.82, 0.0);
        float3 contourColor = in.eyeIndex == 0 ?
            float3(0.1, 0.95, 1.0) : float3(1.0, 0.72, 0.12);
        float originDot = originDotMask(in.texCoord, uniforms.viewportCenter);
        float originRing = originRingMask(in.texCoord, uniforms.viewportCenter);
        float origin = saturate(max(originDot, originRing));
        color.rgb = mix(color.rgb, float3(0.0), outline * 0.35);
        color.rgb = mix(color.rgb, contourColor, contour * 0.72);
        color.rgb = mix(color.rgb, crossColor, mask * 0.95);
        color.rgb = mix(color.rgb, float3(0.0), origin * 0.3);
        color.rgb = mix(color.rgb, float3(1.0), origin);
    }
    return color;
}

vertex HUDVertexOut hudVertexShader(
    uint vertexID [[vertex_id]],
    ushort ampID [[amplification_id]],
    constant HUDVertex *vertices [[buffer(BufferIndexHUDVertices)]],
    constant ViewProjectionArray &viewProjectionArray
        [[buffer(BufferIndexViewProjection)]]
) {
    HUDVertex hudVertex = vertices[vertexID];

    HUDVertexOut out;
    out.position = viewProjectionArray.viewProjectionMatrix[ampID] *
        float4(hudVertex.position, 1.0);
    out.texCoord = hudVertex.texCoord;
    return out;
}

fragment float4 hudFragmentShader(
    HUDVertexOut in [[stage_in]],
    texture2d<float> hudTexture [[texture(TextureIndexHUD)]]
) {
    constexpr sampler textureSampler(
        mip_filter::linear,
        mag_filter::linear,
        min_filter::linear,
        address::clamp_to_zero
    );

    return hudTexture.sample(textureSampler, in.texCoord);
}
