#include <metal_stdlib>
using namespace metal;

struct CurlUniforms {
    float4 progress; // x: progress, y: direction, z: aspect
    float4 geometry; // x: curl radius, y: grid columns, z: grid rows
};

struct CurlVertexOut {
    float4 position [[position]];
    float2 uv;
    float curlAngle;
    float depth;
    float sheetX;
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

    // A cylindrical bend gives the sheet a real curved surface. Once the
    // sheet passes the halfway point, the reverse texture becomes visible.
    float theta = min(distanceFromFold / radius, M_PI_F);
    float curledX = edge + direction * radius * sin(theta);
    float depth = radius * (1.0 - cos(theta));

    float beyondCurl = max(distanceFromFold - M_PI_F * radius, 0.0);
    if (distanceFromFold > M_PI_F * radius) {
        curledX = edge - direction * beyondCurl;
        depth = 0.0;
    }

    float2 finalPosition = float2(mix(x, curledX, step(0.0001, distanceFromFold)), y);
    CurlVertexOut out;
    out.position = float4(finalPosition.x, finalPosition.y, depth * 0.22, 1.0);
    out.uv = uv;
    out.curlAngle = theta;
    out.depth = depth;
    out.sheetX = finalPosition.x;
    return out;
}

fragment float4 pageCurlFragment(CurlVertexOut in [[stage_in]],
                                 constant CurlUniforms& uniforms [[buffer(0)]],
                                 texture2d<float> frontTexture [[texture(0)]],
                                 texture2d<float> backTexture [[texture(1)]]) {
    constexpr sampler pageSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    bool showingBack = in.curlAngle > (M_PI_F * 0.5);
    float2 uv = in.uv;
    if (showingBack) {
        uv.x = 1.0 - uv.x;
    }

    float4 color = showingBack
        ? backTexture.sample(pageSampler, uv)
        : frontTexture.sample(pageSampler, uv);

    // Softly shade the curved paper and add a narrow contact shadow at the fold.
    float radius = max(uniforms.geometry.x, 0.025);
    float curveShade = 1.0 - 0.24 * smoothstep(0.0, radius, in.depth);
    float foldDistance = abs(in.sheetX - (uniforms.progress.y > 0.0
        ? 1.0 - 2.0 * uniforms.progress.x
        : -1.0 + 2.0 * uniforms.progress.x));
    float foldShadow = 1.0 - 0.18 * (1.0 - smoothstep(0.0, radius * 1.6, foldDistance));
    color.rgb *= curveShade * foldShadow;
    return color;
}


struct BackgroundVertexOut {
    float4 position [[position]];
    float2 uv;
};

vertex BackgroundVertexOut pageBackgroundVertex(uint vertexID [[vertex_id]]) {
    float2 positions[6] = {
        float2(-1, 1), float2(1, 1), float2(-1, -1),
        float2(-1, -1), float2(1, 1), float2(1, -1)
    };
    float2 uvs[6] = {
        float2(0, 0), float2(1, 0), float2(0, 1),
        float2(0, 1), float2(1, 0), float2(1, 1)
    };
    BackgroundVertexOut out;
    out.position = float4(positions[vertexID], 0, 1);
    out.uv = uvs[vertexID];
    return out;
}

fragment float4 pageBackgroundFragment(BackgroundVertexOut in [[stage_in]],
                                       texture2d<float> underTexture [[texture(0)]]) {
    constexpr sampler pageSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    return underTexture.sample(pageSampler, in.uv);
}
