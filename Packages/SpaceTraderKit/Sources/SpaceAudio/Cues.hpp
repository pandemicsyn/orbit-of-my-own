#pragma once

#include "SpaceAudio.h"
#include <array>
#include <vector>

namespace space_audio {
constexpr double tau = 6.283185307179586;
constexpr int rate = STSampleRate;

struct Stereo { float l, r; };
using Clip = std::vector<Stereo>;
using Bank = std::array<Clip, STCueCount>;

const Bank& sounds();

// Cabin instruments have a separate voice and never take an alert slot.
using CabinBank = std::array<Clip, 6>;
const CabinBank& cabinSounds();

struct Noise {
    uint32_t state;
    uint32_t bits() {
        state ^= state << 13;
        state ^= state >> 17;
        state ^= state << 5;
        return state;
    }
    // Zero mean, unit variance. Period just under 2^32 draws per seed.
    float next() {
        return (float(bits()) * (1.f / 2147483648.f) - 1.f) * 1.73205081f;
    }
};
} // namespace space_audio
