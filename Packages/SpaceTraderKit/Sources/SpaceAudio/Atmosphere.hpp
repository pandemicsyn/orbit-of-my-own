#pragma once

#include "Cues.hpp"
#include <algorithm>
#include <cmath>

namespace space_audio {
// Wavetable interpolation keeps the real-time cost independent of pitch.
// Unsigned phase wraps are integral cycles, including on very long voyages.
struct Wave {
    static constexpr int size = 4096;
    float sine[size + 1];
    Wave() {
        for (int i = 0; i <= size; ++i) sine[i] = float(std::sin(tau * i / size));
    }
};

struct Oscillator {
    uint32_t phase = 0;
    float step(const Wave& table, float hz) {
        phase += uint32_t(hz * (4294967296. / rate));
        const uint32_t cell = phase >> 20;
        const float alpha = float(phase & 0xfffff) / 1048576.f;
        return table.sine[cell] + alpha * (table.sine[cell + 1] - table.sine[cell]);
    }
};

// All fades are measured in audio frames, including pause and mute.
struct Level {
    float value = 0;
    float to(float target, float speed = .0014f) {
        const float delta = target - value;
        if (std::abs(delta) < .00004f) value = target;
        else value += delta * speed;
        return value;
    }
};

// One noise stream split into overlapping octave bands. Cut the DC and
// subsonic component before adding back a little high-frequency air.
struct Air {
    Noise noise;
    float sub = 0, bass = 0, low = 0, middle = 0, high = 0;
    float step(float body, float air, float brightness) {
        const float x = noise.next();
        sub += .0036f * (x - sub);
        bass += .015f * (x - bass);
        low += .056f * (x - low);
        middle += .206f * (x - middle);
        high += .549f * (x - high);
        return body * (.326f * (bass - sub) + .083f * (low - bass))
             + air * (.043f * (middle - low) + brightness * .013f * (high - middle));
    }
};

// A broad low-mid band for the air handler. Attenuate both the lowest
// frequencies (kept in the center) and the high hiss of an open intake.
struct Vent {
    float intake = 0, duct = 0, grille = 0;
    float step(Noise& noise, float brightness) {
        intake += .034f * (noise.next() - intake);
        duct += .018f * (intake - duct);
        grille += (.119f * brightness) * (intake - duct - grille);
        return grille;
    }
};

struct Environment {
    float hz, motor, pressure, air, brightness, machinery;
};

// Warm low fundamentals have partials in the small-speaker range. A liner
// uses a more isolated motor and broader air vents than a merchant ship.
constexpr Environment spaces[STSpaceCount] = {
    //  Hz    motor   body   air    top   work rate
    {    0,      0,     0,    0,     0,     0 },
    { 73.42f, 1.02f,  .90f, .62f,  .75f, 2.21f }, // Ceres, conveyors
    { 82.41f,  .94f,  .75f, .74f,  .93f, 3.18f }, // Arcadia, generators
    { 98.00f,  .63f,  .67f, .71f,  .87f,  .53f }, // Gateway, passenger hall
    { 65.41f,  .56f,  .85f, .92f,  .72f,  .12f }, // Aerostat, circulation
    { 61.74f, 1.08f,  .96f, .75f,  .86f, 1.62f }, // Helios, heat pumps
    { 48.99f, 1.04f, 1.04f, .59f,  .67f,  .84f }, // Freeport, ice works
    { 87.31f,  .58f,  .71f, .51f,  .61f,  .36f }, // Quiet Works, isolated spindles
    { 51.91f,  .92f, 1.04f, .68f,  .64f,  .27f }, // Stillwater, reciprocating lake pumps
    { 69.30f,  .60f,  .84f, .82f,  .56f,  .72f }, // Far Sound, separator cycle
    { 55.00f,  .95f, 1.07f, .97f,  .70f,     0 }, // Cicada, original packet drive
    { 49.00f, 1.02f, 1.13f, .92f,  .67f,     0 }, // Meridian
    { 41.20f, 1.12f, 1.23f, .89f,  .59f,     0 }, // Caldera
    { 46.25f,  .88f, 1.18f, .92f,  .64f,     0 }, // Pelagic
    { 65.41f,  .62f,  .98f, .99f,  .70f,     0 }, // Starliner
    { 73.42f,  .82f,  .98f, .99f,  .76f,     0 }, // Swift, high spool speed
    { 58.27f,  .69f, 1.05f, 1.04f, .68f,     0 }, // Skiff, refrigeration
    { 46.25f, 1.06f, 1.16f, .93f,  .65f,     0 }, // Caravel, heavier than Mule
    { 43.65f, 1.11f, 1.19f, .94f,  .62f,     0 }, // Gantry, industrial carrier
    { 61.74f,  .91f, 1.04f, .95f,  .70f,     0 }, // Pipit, close coupled twins
    { 51.91f,  .70f, 1.09f, 1.02f, .62f,     0 }, // Petrel, insulated observation lounge
    { 38.89f, 1.05f, 1.20f, .87f,  .60f,     0 }, // Yoke, suspended frame
    { 58.27f,  .74f, 1.09f,  .96f,  .61f,     0 }, // Tern, compact passenger cabin
    { 43.65f,  .77f, 1.14f, 1.01f,  .57f,     0 }, // Manta, insulated observation deck
    { 44.94f,  .91f, 1.15f, .94f,  .55f,     0 }, // Narwhal, isolated vacuum lines
    { 36.71f, 1.08f, 1.21f, .91f,  .49f,     0 }, // Leviathan, deep drive bank
    { 69.30f,  .84f, 1.05f, .92f,  .71f,     0 }, // Shrike, paired spindles behind the mail vault
    { 40.04f, 1.01f, 1.22f, .86f,  .54f,     0 }, // Bastion, deck girders carry the low drive note
    { 48.99f,  .61f, 1.10f, .88f,  .51f,     0 }, // Albatross, isolated passenger gallery
};

struct Atmosphere {
    Oscillator fundamental, harmonic, fifth, turbine, blade, drift, breath, sway;
    Air core{{0x67213a89u}}, left{{0x124fc518u}}, right{{0xdd477fb1u}};
    Vent ventL, ventR;
    float brown = 0, dc = 0, hull = 0, sub = 0;
    Level fade;
    void seed(uint32_t id) {
        core.noise.state ^= id * 736117u;
        left.noise.state ^= id * 919109u;
        right.noise.state ^= id * 614311u;
        drift.phase = 0x17329ff1u * id;
        sway.phase = 0xa78371b1u * id;
    }

    Stereo cruise(const Wave& table, const Environment& room, float airMix,
                  float wander, float swell, float width) {
        // The structure conducts the low drive note in the center. The same
        // motion carries into higher harmonics that small speakers can play.
        const float speed = room.hz * (1.f + .0023f * wander + .0012f * swell);
        const float drive = room.motor * (1.36f - .85f * airMix);
        const float hum = drive * ((.030f + .002f * swell) * fundamental.step(table, speed)
                        + (.021f + .0015f * width) * harmonic.step(table, 2.001f * speed)
                        + (.014f - .001f * swell) * fifth.step(table, 2.998f * speed)
                        + .009f * turbine.step(table, 4.003f * speed + .19f * wander));

        // A leaky integrator gives brown noise its 6 dB/octave falloff.
        // Remove subsonic wander, then roll off above the hull resonance.
        brown += .0055f * (core.noise.next() - brown);
        dc += .0051f * (brown - dc);
        hull += .027f * (brown - dc - hull);
        sub += .0037f * (hull - sub);
        const float pressure = room.pressure * (1.09f - .22f * airMix) * (1 + .035f * swell);

        // Independently driven vents. The fan turns at its own speed and
        // the air mix changes circulation without raising the treble cutoff.
        const float fan = blade.step(table, 116 + 39 * room.brightness + .75f * width + .41f * swell);
        const float circulation = room.air * (.35f + 1.10f * airMix) * (1 + .043f * wander);
        const float center = hum + (hull - sub) * pressure + .0058f * fan * circulation;
        const float l = ventL.step(left.noise, room.brightness) * (1 + .065f * width);
        const float r = ventR.step(right.noise, room.brightness) * (1 - .065f * width);
        const float common = center + .025f * circulation * (l + r);
        return { common + .154f * circulation * l, common + .154f * circulation * r };
    }

    Stereo next(const Wave& table, const Environment& room, float airMix, float work) {
        const float wander = drift.step(table, .0191f);
        const float swell = breath.step(table, .0447f + wander * .004f);
        const float width = sway.step(table, .0307f - .0021f * swell);
        if (room.machinery == 0) return cruise(table, room, airMix, wander, swell, width);
        const float speed = room.hz * (1.f + .0015f * wander + .00064f * swell);
        const float load = work * blade.step(table, room.machinery);
        const float drive = room.motor * (.76f + .24f * work);
        const float tone = drive * (1.f + .052f * load + .039f * width)
                         * (.021f * fundamental.step(table, speed)
                          + .0125f * harmonic.step(table, 2.0013f * speed)
                          + .006f * fifth.step(table, 2.995f * speed)
                          + .002f * turbine.step(table, 5.008f * speed + wander * .18f));
        const float pressure = room.pressure * (1.f + .031f * swell + .07f * load);
        const float air = room.air * (1.f + .052f * wander + .024f * swell + .09f * load);
        const float center = tone + core.step(pressure, .87f * air, room.brightness);
        const float sideL = left.step(.28f * pressure, .63f * air, room.brightness);
        const float sideR = right.step(.28f * pressure, .63f * air, room.brightness);
        // Trim the continuous station motor and ventilation by 9 dB before
        // the crossfade. Dock equipment and cabin audio keep their own levels.
        constexpr float stationGain = .355f;
        return { stationGain * (center + sideL * (1 + .085f * width)),
                 stationGain * (center + sideR * (1 - .085f * width)) };
    }
};

// Optional slow, overlapping swells. Each partial takes its own path through
// an open ninth chord. The harmonic motion never follows game acceleration.
struct Score {
    Oscillator note[7], swell[7];
    Stereo next(const Wave& table) {
        constexpr float hz[] = {110, 164.814f, 220.12f, 277.183f, 329.628f, 493.883f, 369.994f};
        constexpr float pan[] = {0, -.28f, .31f, .41f, -.37f, -.18f, .24f};
        Stereo s{};
        for (int n = 0; n < 7; ++n) {
            const float motion = swell[n].step(table, .0081f + .00137f * n);
            const float env = std::max(0.f, .34f + .66f * motion);
            const float v = (.028f / (1 + n * .2f)) * env * env
                          * note[n].step(table, hz[n] + .062f * motion);
            s.l += v * (1 - pan[n]);
            s.r += v * (1 + pan[n]);
        }
        return s;
    }
};
} // namespace space_audio
