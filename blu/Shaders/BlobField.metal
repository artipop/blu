#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// One shader draws the whole space: background, every blob, their glows, rings and highlights.
// With `transparent` = 1 (floating blob windows) no background is drawn: the output is premultiplied
// color + alpha, so only the blob, its glow and rings are visible over the desktop.
//
// `values` holds BLOB_STRIDE floats per blob (see BlobAnimator.swift, keep in sync):
//  0 x, 1 y            center in points
//  2 radius            base radius in points (breathing / swell already applied)
//  3..5 rgb            body color
//  6 wobble            contour wobble amplitude (fraction of radius)
//  7 phase             integrated wobble phase (radians)
//  8 seed              per-blob random seed
//  9 glow              outer glow strength
//  10..12 ring rgb     state ring color
//  13 ring amount      0…1 (pulse already applied)
//  14 ring softness    0 = crisp ring, 1 = wide soft halo
//  15 spike ring       expanding "addressed" ring progress 0…1 (>= 1 means none)
//  16 spike            addressed swell intensity 0…1
//  17 shimmer          rotating shimmer + orbiting droplet amount 0…1 (working)
//  18 shimmer phase    rotation angle (radians)
//  19 hover            0…1 hover highlight

constant int BLOB_STRIDE = 20;
constant int MAX_BLOBS = 12;

static float hash12(float2 p) {
    float3 p3 = fract(float3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

static float smin(float a, float b, float k) {
    float h = clamp(0.5 + 0.5 * (b - a) / k, 0.0, 1.0);
    return mix(b, a, h) - k * h * (1.0 - h);
}

/// Periodic, layered contour offset in about -1…1. Integer angular frequencies keep it seamless.
static float contour(float a, float ph, float seed) {
    float w = 0.0;
    w += 0.42 * sin(2.0 * a + ph * 0.90 + seed);
    w += 0.30 * sin(3.0 * a - ph * 1.27 + seed * 1.7);
    w += 0.18 * sin(5.0 * a + ph * 1.93 + seed * 2.3);
    w += 0.09 * sin(7.0 * a - ph * 2.71 + seed * 3.1);
    // Slow amplitude modulation so the shape never repeats exactly.
    w *= 0.75 + 0.25 * sin(ph * 0.37 + seed * 4.0);
    w += 0.22 * sin(a + ph * 0.53 + seed * 0.7) * sin(ph * 0.29 + seed);
    return w;
}

struct BlobSample {
    float sd;      // signed distance to the wobbly contour (points)
    float2 dir;    // direction from center
    float ang;
};

static BlobSample sampleBlob(float2 p, device const float *b) {
    float2 c = float2(b[0], b[1]);
    float r = b[2];
    float2 v = p - c;
    float dist = length(v);
    float ang = atan2(v.y, v.x);
    float R = r * (1.0 + b[6] * contour(ang, b[7], b[8]));
    float sd = dist - R;

    // Gooey droplets orbiting while working; merged with the body via a smooth union.
    float amount = b[17];
    if (amount > 0.01) {
        float k = r * 0.28;
        for (int i = 0; i < 2; i++) {
            float a = b[18] * (i == 0 ? 0.55 : -0.42) + b[8] * 3.0 + float(i) * 2.6;
            float orbit = r * (0.35 + 0.80 * amount) * (1.0 + 0.08 * sin(b[7] * 1.3 + float(i)));
            float2 dc = c + float2(cos(a), sin(a)) * orbit;
            float rd = r * (i == 0 ? 0.20 : 0.14) * amount;
            sd = smin(sd, length(p - dc) - rd, k);
        }
    }
    BlobSample s;
    s.sd = sd;
    s.dir = dist > 0.0001 ? v / dist : float2(0.0, -1.0);
    s.ang = ang;
    return s;
}

[[ stitchable ]] half4 blobField(float2 position, half4 color, float2 size, float time,
                                 float motion, float transparent, device const float *values, int count) {
    int n = min(count / BLOB_STRIDE, MAX_BLOBS);
    float2 uv = position / max(size, float2(1.0));
    bool clear = transparent > 0.5;
    float alpha = 1.0;

    // --- Background: deep, calm, slowly breathing nebula.
    float3 top = float3(0.050, 0.058, 0.098);
    float3 bottom = float3(0.012, 0.013, 0.024);
    float3 col = mix(top, bottom, smoothstep(0.0, 1.0, uv.y));
    float vignette = smoothstep(1.25, 0.25, length((uv - float2(0.5, 0.42)) * float2(1.15, 1.0)));
    col *= 0.55 + 0.45 * vignette;
    float t = time * 0.03 * motion;
    float neb = 0.5 + 0.5 * sin(uv.x * 3.1 + t + sin(uv.y * 2.3 - t * 1.3) * 1.7);
    col += float3(0.020, 0.018, 0.045) * neb * vignette;
    if (clear) { col = float3(0.0); alpha = 0.0; }

    BlobSample samples[MAX_BLOBS];

    // --- Pass 1: contact shadows and colored glow onto the background.
    for (int i = 0; i < n; i++) {
        device const float *b = values + i * BLOB_STRIDE;
        float r = b[2];
        if (r <= 0.5) { samples[i].sd = 1e6; continue; }
        BlobSample s = sampleBlob(position, b);
        samples[i] = s;
        float3 base = float3(b[3], b[4], b[5]);

        float2 sc = float2(b[0], b[1] + r * 0.55);
        float sh = length((position - sc) * float2(1.0, 2.2)) - r * 0.85;
        float shade = 0.45 * exp(-max(sh, 0.0) / (r * 0.35));
        if (clear) {
            alpha += (1.0 - alpha) * shade * 0.35; // faint contact shadow over the desktop
        } else {
            col *= 1.0 - shade;
        }

        float out = max(s.sd, 0.0);
        float glow = b[9] * (exp(-out / (r * 0.42)) * 0.55 + exp(-out / (r * 1.6)) * 0.18);
        col += base * glow * (0.8 + 0.4 * b[19]);
        if (clear) alpha += (1.0 - alpha) * min(glow * 0.9, 1.0);
    }

    // --- Pass 2: bodies (alpha over) and rings (additive).
    float3 L = normalize(float3(-0.42, -0.62, 0.66));
    float3 H = normalize(L + float3(0.0, 0.0, 1.0));
    for (int i = 0; i < n; i++) {
        device const float *b = values + i * BLOB_STRIDE;
        float r = b[2];
        if (r <= 0.5) continue;
        BlobSample s = samples[i];
        float3 base = float3(b[3], b[4], b[5]);
        float sd = s.sd;

        if (sd < 2.0) {
            // Pseudo-sphere: 0 in the middle, 1 at the contour.
            float q = clamp(1.0 + sd / r, 0.0, 1.0);
            float z = sqrt(max(1.0 - q * q, 0.0));
            float3 nrm = normalize(float3(s.dir * q, z + 0.0001));
            float diff = max(dot(nrm, L), 0.0);

            float3 deep = base * float3(0.32, 0.30, 0.42);
            float3 lit = mix(base, float3(1.0), 0.18);
            float3 body = mix(deep, lit, smoothstep(0.0, 1.0, diff));
            // Subsurface core and a bit of hue shift towards the rim.
            body += base * 0.22 * pow(1.0 - q, 2.0);
            body = mix(body, body.gbr * 0.5 + body * 0.5, 0.10 * q * q);
            // Back rim light (bottom-right), fresnel-ish.
            float rim = pow(q, 6.0) * max(dot(s.dir, normalize(float2(0.65, 0.75))), 0.0);
            body += mix(base, float3(1.0), 0.35) * rim * 0.55;
            // Rotating shimmer bands while working.
            float band = pow(0.5 + 0.5 * cos(s.ang - b[18] * 1.6), 14.0)
                       + 0.6 * pow(0.5 + 0.5 * cos(s.ang - b[18] * 1.6 + 2.6), 18.0);
            body += mix(base, float3(1.0), 0.6) * band * b[17] * 0.55 * smoothstep(0.2, 0.95, q);
            // Glossy highlights.
            float nh = max(dot(nrm, H), 0.0);
            body += float3(1.0) * (pow(nh, 60.0) * 0.85 + pow(nh, 9.0) * 0.12);
            // Addressed flash and hover lift.
            body += mix(base, float3(1.0), 0.5) * (b[16] * 0.35 + b[19] * 0.06);

            float aa = 1.0 - smoothstep(-1.4, 1.4, sd);
            col = mix(col, body, aa);
            alpha = mix(alpha, 1.0, aa);
        }

        // State ring following the contour.
        float ringAmount = b[13];
        if (ringAmount > 0.002) {
            float soft = b[14];
            float offset = r * mix(0.17, 0.10, soft);
            float width = r * mix(0.028, 0.20, soft);
            float d = (sd - offset) / width;
            float ring = exp(-d * d) * ringAmount;
            if (soft > 0.5) ring *= smoothstep(-r * 0.05, r * 0.05, sd); // halo stays outside the body
            col += float3(b[10], b[11], b[12]) * ring * mix(1.0, 0.85, soft);
        }

        // Expanding ring when addressed.
        float p = b[15];
        if (p < 1.0) {
            float offset = r * (0.04 + 1.05 * p);
            float width = r * (0.018 + 0.07 * p);
            float d = (sd - offset) / width;
            float ring = exp(-d * d) * pow(1.0 - p, 1.6);
            col += mix(base, float3(1.0), 0.55) * ring * 1.1;
        }
    }

    // Gentle soft clip and dithering against banding.
    col = col / (1.0 + max(col - 0.85, 0.0) * 0.9);
    if (clear) {
        // Premultiplied output: additive rings and glow raise alpha as well. Fade out at the edges of
        // the window so the glow is never cut off by a hard border.
        alpha = clamp(max(alpha, max(col.r, max(col.g, col.b))), 0.0, 1.0);
        float2 edge = min(position, size - position);
        float fade = smoothstep(0.0, 26.0, min(edge.x, edge.y));
        col = clamp(col, 0.0, 1.0) * fade;
        return half4(half3(min(col, float3(alpha * fade))), half(alpha * fade));
    }
    col += (hash12(position) - 0.5) / 255.0 * 1.5;
    return half4(half3(clamp(col, 0.0, 1.0)), 1.0h);
}

// --- Liquid sheet: the blob spreading into a rounded rectangle around the preview (D37).
//
// A rounded box whose half size equals its corner radius is a circle, so animating the half size from (r, r)
// to the window's and the corner from r down to a small radius morphs the blob into a liquid frame without a seam.
// `v` holds SHEET_STRIDE floats (see BlobStageView.swift, keep in sync):
//  0 x, 1 y     center in points       2, 3 half size       4 corner radius
//  5 rim        thickness of the rounded edge used for shading (points)
//  6..8 rgb     body color             9 wobble amplitude (points)
//  10 phase     integrated wobble phase                     11 seed
//  12 glow      outer glow strength

static float sdRoundBox(float2 p, float2 b, float r) {
    float2 q = abs(p) - b + r;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

static float sheetSD(float2 p, device const float *v) {
    float2 d = p - float2(v[0], v[1]);
    float corner = min(v[4], min(v[2], v[3]));
    float ang = atan2(d.y, d.x);
    return sdRoundBox(d, float2(v[2], v[3]), corner) - v[9] * contour(ang, v[10], v[11]);
}

[[ stitchable ]] half4 blobSheet(float2 position, half4 color, float2 size, float time,
                                 device const float *v, int count) {
    if (count < 13) return half4(0.0h);
    float sd = sheetSD(position, v);
    float rim = max(v[5], 1.0);
    float3 base = float3(v[6], v[7], v[8]);
    float3 col = float3(0.0);
    float alpha = 0.0;

    // Glow around the sheet.
    float out = max(sd, 0.0);
    float glow = v[12] * (exp(-out / (rim * 0.5)) * 0.55 + exp(-out / (rim * 2.2)) * 0.2);
    col += base * glow;
    alpha += min(glow * 0.9, 1.0);

    if (sd < 2.0) {
        float e = 1.0;
        float2 g = float2(sheetSD(position + float2(e, 0.0), v) - sheetSD(position - float2(e, 0.0), v),
                          sheetSD(position + float2(0.0, e), v) - sheetSD(position - float2(0.0, e), v));
        float2 dir = length(g) > 0.0001 ? normalize(g) : float2(0.0, -1.0);
        float q = clamp(1.0 + sd / rim, 0.0, 1.0);
        float z = sqrt(max(1.0 - q * q, 0.0));
        float3 nrm = normalize(float3(dir * q, z + 0.0001));
        float3 L = normalize(float3(-0.42, -0.62, 0.66));
        float3 H = normalize(L + float3(0.0, 0.0, 1.0));
        float diff = max(dot(nrm, L), 0.0);

        float3 deep = base * float3(0.32, 0.30, 0.42);
        float3 lit = mix(base, float3(1.0), 0.18);
        float3 body = mix(deep, lit, smoothstep(0.0, 1.0, diff));
        body += base * 0.22 * pow(1.0 - q, 2.0);
        float rimLight = pow(q, 6.0) * max(dot(dir, normalize(float2(0.65, 0.75))), 0.0);
        body += mix(base, float3(1.0), 0.35) * rimLight * 0.55;
        // A slow sheen travelling along the edge.
        float sheen = pow(0.5 + 0.5 * sin(atan2(dir.y, dir.x) * 2.0 - time * 0.6 + v[11]), 18.0);
        body += mix(base, float3(1.0), 0.6) * sheen * 0.25 * smoothstep(0.3, 0.95, q);
        float nh = max(dot(nrm, H), 0.0);
        body += float3(1.0) * (pow(nh, 60.0) * 0.85 + pow(nh, 9.0) * 0.12);

        float aa = 1.0 - smoothstep(-1.4, 1.4, sd);
        col = mix(col, body, aa);
        alpha = mix(alpha, 1.0, aa);
    }

    col = col / (1.0 + max(col - 0.85, 0.0) * 0.9);
    alpha = clamp(max(alpha, max(col.r, max(col.g, col.b))), 0.0, 1.0);
    float2 edge = min(position, size - position);
    float fade = smoothstep(0.0, 26.0, min(edge.x, edge.y));
    col = clamp(col, 0.0, 1.0) * fade;
    return half4(half3(min(col, float3(alpha * fade))), half(alpha * fade));
}
