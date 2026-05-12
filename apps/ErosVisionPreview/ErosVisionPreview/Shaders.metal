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

    return stereoFrame.sample(textureSampler, packedUV);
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
