#include <metal_stdlib>
using namespace metal;

// Inverse-map the original filament texture on a circular surface. The edge stays fixed,
// while the interior has a slower travelling current and a faster voice-driven wave.
[[ stitchable ]] float2 meekerCurrent(float2 position, float side, float time, float energy) {
    float2 center = float2(0.5f, 0.49f) * side;
    float radius = side * 0.45f;
    float2 p = (position - center) / radius;
    float r = length(p);
    // Sample a little beyond the alpha edge so the turn never tears the rim.
    if (r >= 1.12f) return position;

    float depth = sqrt(max(0.0f, 1.0f - r * r));
    float envelope = 1.0f - smoothstep(0.55f, 0.995f, r);
    float wave = sin(r * 9.0f - time * 3.4f);
    float turn = time * 0.14f
        + depth * (0.24f * sin(time * 0.72f) + 0.30f * energy * wave);
    // A full turn every ~45 seconds, with a stationary silhouette and no seam.
    float s = sin(turn), c = cos(turn);
    float2 flow = float2(c * p.x + s * p.y, c * p.y - s * p.x);
    float pulse = 0.023f * sin(time * 1.65f) + energy * (0.11f + 0.055f * wave);
    flow *= 1.0f - pulse * envelope;
    flow += envelope * (0.017f + energy * 0.037f)
        * float2(sin(4.0f * p.y + time), cos(4.0f * p.x - time * 0.9f));
    return center + radius * flow;
}
