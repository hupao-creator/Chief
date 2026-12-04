#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

static constant ushort bayer4[16] = {
    0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5
};

static float threshold(float2 cell) {
    uint2 i = uint2(max(cell, 0.0));
    uint rank = 4 * bayer4[(i.y % 4) * 4 + i.x % 4]
              + bayer4[((i.y / 4) % 4) * 4 + (i.x / 4) % 4] / 4;
    return (float(rank) + 0.5) / 64.0;
}

static float bell(float x) { return exp(-x * x); }

// Positive ahead of the crest (old text), negative behind it (new text).
// Both glyph layers and the dither field use the same front in capsule coordinates.
static float bandAt(float2 p, float2 size, float progress) {
    float2 delta = p - float2(-0.015 * size.x, 0.5 * size.y);
    float width = size.x * 0.108;
    float distance = length(delta * float2(1.0, 1.32)) + 0.23 * delta.y;
    float travel = smoothstep(0.0, 0.88, progress);
    return (distance - mix(-2.8 * width, size.x * 1.015 + 2.8 * width, travel)) / width;
}

static float square(float2 p, float pitch, float side) {
    float2 xy = abs(fract(p / pitch) - 0.5);
    return 1.0 - smoothstep(side - 0.055, side + 0.055, max(xy.x, xy.y));
}

[[ stitchable ]] half4 dispatchField(float2 p, float2 size, float progress, float radius, half4 accent) {
    if (progress <= 0.0 || progress >= 1.0) return half4(0);
    float pitch = 3.15;
    float2 cell = floor(p / pitch);
    float2 center = (cell + 0.5) * pitch;
    float band = bandAt(center, size, progress);
    float crest = bell(band * 1.32);
    float wake = bell((band + 1.05) * 0.95);
    float2 q = abs(center - size * 0.5) - (size * 0.5 - radius);
    float inset = radius - length(max(q, 0.0)) - min(max(q.x, q.y), 0.0);
    float passed = 1.0 - smoothstep(-0.85, 0.15, band);
    // Each rim cell fades as the crest moves away from it.
    float rimFade = 1.0 - smoothstep(1.05, 2.6, -band);
    float edge = exp(-max(inset, 0.0) / 3.1) * passed * rimFade
               * (1.0 - smoothstep(0.57, 1.0, progress));
    float density = saturate(0.90 * crest + 0.37 * wake + edge);
    float admitted = smoothstep(-0.028, 0.028, density - threshold(cell));

    float variety = fract(sin(dot(center, float2(0.1657, 0.3173))) * 413.39);
    half3 color = mix(accent.rgb, half3(1), half(0.14 * crest * variety))
                * half(0.83 + 0.17 * crest);
    float alpha = admitted * square(p, pitch, mix(0.26, 0.39, density))
                * saturate(0.72 * crest + 0.30 * wake + 0.75 * edge);
    return half4(color, 1) * half(alpha);
}

[[ stitchable ]] half4 dispatchInk(float2 p, SwiftUI::Layer layer, float2 size,
                                  float progress, float incoming, half4 accent) {
    if (progress <= 0.0) return incoming > 0.5 ? half4(0) : layer.sample(p);
    if (progress >= 1.0) return incoming > 0.5 ? layer.sample(p) : half4(0);
    // Outside the passing wave keep native antialiasing and the exact fitted line breaks.
    float band = bandAt(p, size, progress);
    if (band > 2.5) return incoming > 0.5 ? half4(0) : layer.sample(p);
    if (band < -2.5) return incoming > 0.5 ? layer.sample(p) : half4(0);

    float pitch = 2.1;
    float2 cell = floor(p / pitch);
    float grain = threshold(cell);
    float next = 1.0 - smoothstep(-0.22, 0.22, band + (grain - 0.5) * 0.82);
    float visibility = incoming > 0.5 ? next : 1.0 - next;
    if (visibility <= 0.0) return half4(0);

    float energy = bell(band * 1.28);
    float direction = incoming > 0.5 ? -1.0 : 1.0;
    float2 center = (cell + 0.5) * pitch;
    float2 displacement = float2(direction * (4.2 + 3.1 * grain), (grain - 0.5) * 4.8 - direction * 1.2);
    float2 sampleAt = mix(p, center, energy * 0.94) - displacement * energy;
    float2 split = float2(2.8, 0.65) * energy;
    half4 ink = layer.sample(sampleAt);
    half halo = max(layer.sample(sampleAt - split).a, layer.sample(sampleAt + split).a);
    half rim = max(0.h, halo - ink.a) * half(0.86 * energy);
    half3 litInk = mix(ink.rgb, accent.rgb * ink.a, half(0.38 * energy));
    float glyphDots = mix(1.0, square(p, pitch, 0.38), energy * 0.83);
    return half4(litInk + accent.rgb * rim, ink.a + rim) * half(visibility * glyphDots);
}
