#ifndef ShaderTypes_h
#define ShaderTypes_h

#ifdef __METAL_VERSION__
#define NS_ENUM(_type, _name) enum _name : _type _name; enum _name : _type
typedef metal::int32_t EnumBackingType;
#else
#import <Foundation/Foundation.h>
typedef NSInteger EnumBackingType;
#endif

#include <simd/simd.h>

typedef NS_ENUM(EnumBackingType, BufferIndex)
{
    BufferIndexVertices       = 0,
    BufferIndexUniforms       = 1,
    BufferIndexViewProjection = 2,
    BufferIndexHUDVertices    = 3,
};

typedef NS_ENUM(EnumBackingType, TextureIndex)
{
    TextureIndexStereoFrame   = 0,
    TextureIndexHUD           = 1,
};

typedef struct
{
    vector_float3 position;
    vector_float2 texCoord;
} StereoVertex;

typedef struct
{
    vector_float3 position;
    vector_float2 texCoord;
} HUDVertex;

typedef struct
{
    matrix_float4x4 viewProjectionMatrix[2];
} ViewProjectionArray;

typedef struct
{
    matrix_float4x4 modelMatrix;
    vector_float2 viewportCenter;
    float rightOffsetUV;
    float showAdjusted;
    float showCrosshair;
    float _padding0;
    vector_float2 _padding1;
} Uniforms;

#endif
