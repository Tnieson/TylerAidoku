#include <metal_stdlib>
using namespace metal;

struct CurlUniforms {
    float4 progress; // x: progress, y: direction, z: aspect
    float4 geometry; // x: curl radius, y: grid columns, z: grid rows
};

struct CurlVertexOut {
    float4 position [[position]];
    float2 uv;
};

vertex CurlVertexOut pageCurlVertex(uint vertexID [[vertex_id]],
                                    constant CurlUniforms& uniforms [[buffer(0)]]) {
    uint columns = uint(uniforms.geometry.y);
    uint rows = uint(uniforms.geometry.z);
    uint triangleVertex = vertexID % 6;
    uint cell = vertexID / 6;
    uint column = cell % columns;
    uint row = cell / columns;

    float2 corners[6] = {
        float2(0, 0), float2(1, 0), float2(0, 1),
        float2(0, 1), float2(1, 0), float2(1, 1)
    };
    float2 local = corners[triangleVertex];
    float2 uv = (float2(column, row) + local) / float2(columns, rows);
    float x = uv.x * 2.0 - 1.0;
    float y = 1.0 - uv.y * 2.0;

    float progress = clamp(uniforms.progress.x, 0.0, 1.0);
    float direction = uniforms.progress.y;
    float radius = max(uniforms.geometry.x, 0.025);
    float edge = direction > 0.0 ? 1.0 - 2.0 * progress : -1.0 + 2.0 * progress;
    float distanceFromFold = max((x - edge) * direction, 0.0);

    float theta = min(distanceFromFold / radius, M_PI_F);
    float curledX = edge + direction * radius * sin(theta);
    float depth = radius * (1.0 - cos(theta));

    float beyondCurl = max(distanceFromFold - M_PI_F * radius, 0.0);
    if (distanceFromFold > M_PI_F * radius) {
        // After wrapping halfway around the cylinder, the sheet continues
        // flat on its reverse side, travelling back across the fold.
        curledX = edge - direction * beyondCurl;
        depth = 0.0;
    }

    float2 finalPosition = float2(mix(x, curledX, step(0.0001, distanceFromFold)), y);
    CurlVertexOut out;
    out.position = float4(finalPosition.x, finalPosition.y, depth * 0.18, 1.0);
    out.uv = uv;
    return out;
}

fragment float4 pageCurlFragment(CurlVertexOut in [[stage_in]],
                                 bool frontFacing [[ front_facing ]],
                                 texture2d<float> frontTexture [[texture(0)]],
                                 texture2d<float> backTexture [[texture(1)]]) {
    constexpr sampler pageSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = in.uv;
    if (!frontFacing) {
        uv.x = 1.0 - uv.x;
        return backTexture.sample(pageSampler, uv);
    }
    return frontTexture.sample(pageSampler, uv);
}
