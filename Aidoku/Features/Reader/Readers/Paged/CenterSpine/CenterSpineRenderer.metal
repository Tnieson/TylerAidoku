#include <metal_stdlib>
using namespace metal;

struct CenterSpineUniforms {
    float pageOrigin;
    float pageWidth;
    float pageHeight;
    float progress;
    float direction;
    float gutter;
    float curlFromLeft;
    float padding;
};

struct CenterSpineVertexIn {
    float2 position [[attribute(0)]];
    float2 textureCoordinate [[attribute(1)]];
};

struct CenterSpineVertexOut {
    float4 position [[position]];
    float2 textureCoordinate;
    float depth;
};

vertex CenterSpineVertexOut centerSpineVertex(
    CenterSpineVertexIn in [[stage_in]],
    constant CenterSpineUniforms& uniforms [[buffer(1)]]
) {
    CenterSpineVertexOut out;
    float u = in.position.x;
    float v = in.position.y;

    float progress = clamp(uniforms.progress, 0.0, 1.0);
    float edgeU = uniforms.curlFromLeft > 0.5 ? (1.0 - u) : u;
    float curlStart = 1.0 - progress;
    float curlT = progress > 0.0001
        ? clamp((edgeU - curlStart) / max(progress, 0.0001), 0.0, 1.0)
        : 0.0;
    float angle = curlT * M_PI_F;

    // A lightweight cylindrical approximation. The two meshes deform
    // independently; their origins leave the center gutter untouched.
    float displacement = (1.0 - cos(angle)) * progress * 0.20;
    float depth = sin(angle) * progress * 0.18;
    float curledU = u + uniforms.direction * displacement;

    float x = uniforms.pageOrigin + curledU * uniforms.pageWidth;
    float y = (1.0 - (v * 2.0)) * uniforms.pageHeight;
    out.position = float4(x, y, depth, 1.0);
    out.textureCoordinate = in.textureCoordinate;
    out.depth = depth;
    return out;
}

fragment float4 centerSpineFragment(
    CenterSpineVertexOut in [[stage_in]],
    texture2d<float> pageTexture [[texture(0)]]
) {
    constexpr sampler pageSampler(address::clamp_to_edge, filter::linear);
    float4 color = pageTexture.sample(pageSampler, in.textureCoordinate);
    float shade = 1.0 - clamp(in.depth * 1.6, 0.0, 0.28);
    color.rgb *= shade;
    return color;
}
