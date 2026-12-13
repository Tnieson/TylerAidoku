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
    float curlAngle;
};

vertex CenterSpineVertexOut centerSpineVertex(
    CenterSpineVertexIn in [[stage_in]],
    constant CenterSpineUniforms& uniforms [[buffer(1)]]
) {
    CenterSpineVertexOut out;
    float u = in.position.x;
    float v = in.position.y;
    float progress = clamp(uniforms.progress, 0.0, 1.0);

    // Measure from the leaf's outside edge. The page remains flat until the
    // moving curl reaches that point, then wraps around a virtual cylinder.
    float edgeDistance = uniforms.curlFromLeft > 0.5 ? (1.0 - u) : u;
    float curlStart = 1.0 - progress;
    float curlT = progress > 0.0001
        ? clamp((edgeDistance - curlStart) / max(progress, 0.0001), 0.0, 1.0)
        : 0.0;
    float angle = curlT * M_PI_F;

    float radius = max(progress / M_PI_F, 0.0001);
    float mappedDistance = curlStart + radius * sin(angle);
    float curledEdgeDistance = edgeDistance <= curlStart ? edgeDistance : mappedDistance;
    float localU = uniforms.curlFromLeft > 0.5
        ? (1.0 - curledEdgeDistance)
        : curledEdgeDistance;

    // The cylinder's depth creates the raised page edge and a changing
    // highlight. Drag direction controls which way the leaf rolls.
    float depth = curlT > 0.0 ? radius * (1.0 - cos(angle)) : 0.0;
    float x = uniforms.pageOrigin + localU * uniforms.pageWidth;
    float y = (1.0 - (v * 2.0)) * uniforms.pageHeight;
    x += uniforms.direction * depth * 0.10;

    out.position = float4(x, y, depth, 1.0);
    out.textureCoordinate = in.textureCoordinate;
    out.depth = depth;
    out.curlAngle = angle;
    return out;
}

fragment float4 centerSpineFragment(
    CenterSpineVertexOut in [[stage_in]],
    texture2d<float> pageTexture [[texture(0)]],
    texture2d<float> backTexture [[texture(1)]]
) {
    constexpr sampler pageSampler(address::clamp_to_edge, filter::linear);
    float4 printedSide = pageTexture.sample(pageSampler, in.textureCoordinate);

    // Reverse artwork is mirrored horizontally because it is seen from the
    // opposite side of the same physical sheet.
    float2 reverseUV = float2(1.0 - in.textureCoordinate.x, in.textureCoordinate.y);
    float4 reverseSide = backTexture.sample(pageSampler, reverseUV);

    float isBack = step(M_PI_F * 0.5, in.curlAngle);
    float3 paper = float3(0.94, 0.92, 0.87);
    float3 reverseColor = mix(paper, reverseSide.rgb, step(0.001, reverseSide.a));
    float3 surface = mix(printedSide.rgb, reverseColor, isBack);

    float cylinderLight = 0.90 + 0.10 * cos(in.curlAngle);
    float edgeShade = 1.0 - clamp(in.depth * 2.0, 0.0, 0.30);
    float alpha = mix(printedSide.a, reverseSide.a, isBack);
    return float4(surface * cylinderLight * edgeShade, alpha);
}
