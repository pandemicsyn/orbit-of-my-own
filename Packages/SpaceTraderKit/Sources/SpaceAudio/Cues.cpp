#include "Cues.hpp"
#include <algorithm>
#include <cmath>
#include <initializer_list>
#include <string_view>
#include <utility>

// Original short sounds composed before the output device opens. The console
// is direct. Only acoustic events use damped metal modes and room reflections.
namespace space_audio {
namespace {
double sine(double cycles) { return std::sin(tau * cycles); }
double ease(double x) {
    x = std::clamp(x, 0., 1.);
    return x * x * (3 - 2 * x);
}

struct Patch {
    Clip clip;
    Noise noise;
    explicit Patch(unsigned seed) : noise{seed} {}

    template <class F> void layer(double start, double duration, double pan, F wave) {
        const int first = int(start * rate), count = int(duration * rate);
        const float l = std::sqrt(1 - pan), r = std::sqrt(1 + pan);
        if (clip.size() < size_t(first + count)) clip.resize(first + count);
        for (int n = 0; n < count; ++n) {
            const float sample = float(wave(double(n) / rate) * ease((count - n) / 192.));
            clip[first + n].l += l * sample;
            clip[first + n].r += r * sample;
        }
    }

    void ring(double start, double hz, double amplitude, double decay, double pan,
              double attack = .002, double bend = 0) {
        layer(start, decay * 6, pan, [&](double t) {
            const double phase = t * hz + bend * (1 - std::exp(-t / .026));
            return amplitude * ease(t / attack) * std::exp(-t / decay) * sine(phase);
        });
    }

    void air(double start, double hz, double width, double amplitude, double decay, double pan,
             double attack = .002, double pulse = 0) {
        // Normalized two-pole resonator. Width and position can change without
        // making a sharper resonance noticeably louder.
        const double c = std::exp(-tau * .5 * width / rate);
        const double a = 2 * c * std::cos(tau * hz / rate), b = -c * c;
        const double g = std::sqrt((1 + b) * ((1 - b) * (1 - b) - a * a) / (1 - b));
        double last = 0, prior = 0;
        layer(start, decay * 5, pan, [&](double t) {
            const double y = g * noise.next() + a * last + b * prior;
            prior = last;
            last = y;
            return amplitude * y * ease(t / attack) * std::exp(-t / decay)
                 * (1 + .31 * sine(pulse * t));
        });
    }

    void latch(double t, double gain, double key, double pan) {
        air(t, 2300 * key, 3300 * key, .064 * gain, .013, pan);
        air(t + .008, 345 * key, 480 * key, .085 * gain, .046, pan);
        ring(t, 76 * key, .17 * gain, .095, pan, .003, 1.12);
        int n = 0;
        for (double f : {168., 291., 713., 997., 1806., 2974.}) {
            ring(t + .002, f * key, gain * .047 / (1 + .51 * n),
                 .085 + .04 * sine(.65 * n), pan, .0008, .12);
            ++n;
        }
        air(t + .047, 1463 * key, 910 * key, .04 * gain, .014, pan);
        ring(t + .052, 326 * key, gain * .05, .06, pan, .002, .21);
    }

    void valve(double t, double gain, double pan) {
        air(t, 3200, 2700, gain * .021, .024, pan);
        air(t + .01, 2410, 2450, .013 * gain, .24, pan, .045);
        air(t + .01, 6500, 4700, .0042 * gain, .19, pan + .12, .029);
        air(t + .02, 595, 810, .021 * gain, .26, pan - .15, .037);
    }

    void servo(double t, double d, double base, double gain, double pan) {
        double phase = 0;
        layer(t, d, pan, [&](double x) {
            const double spin = ease(x / (.17 * d)) * ease((d - x) / (.32 * d));
            phase += base * (.56 + .44 * spin) * (1 + .014 * sine(7.3 * x)) / rate;
            return gain * spin * (.055 * sine(phase) + .016 * sine(phase * 2.008)
                                   + .012 * sine(phase * .5)) * (1 + .12 * sine(phase / 17));
        });
        air(t, 645, 823, .041 * gain, d * .47, pan, .09, 12.1);
    }

    // Dry, gated console electronics. Every sweep uses one phase accumulator.
    // A clocked bit pattern switches the carrier between mark and space
    // without discontinuities. Otherwise the pitch slews into a short hold.
    void pulse(double start, double duration, double from, double to, double gain,
               double pan = 0, std::string_view bits = {}, double glide = .012) {
        double phase = 0;
        layer(start, duration, pan, [&](double t) {
            const double u = t / duration;
            const double control = bits.empty() ? ease(t / glide)
                                  : double(bits[size_t(u * bits.size())] == '1');
            phase += (from + (to - from) * control) / rate;
            // Rounded pulse wave with a narrower leading edge. Limit the
            // harmonics explicitly so even a fast data burst stays smooth.
            const double signal = sine(phase) + (.37 - .16 * ease(3 * u)) * sine(2 * phase)
                                + .30 * sine(3 * phase) + .13 * sine(5 * phase)
                                + .061 * sine(7 * phase);
            const double gate = ease(t / .0016) * ease((duration - t) / .006);
            return gain * .098 * signal * gate * (1 - .31 * u);
        });
    }

    // Short tactile downstroke under an input, ending within 26 ms.
    void contact(double gain) {
        air(0, 3170, 3060, .059 * gain, .003, 0, .00035);
        air(.006, 1280, 2360, .044 * gain, .0039, 0, .001);
        air(.011, 4890, 1960, .019 * gain, .0026, 0, .0006);
        layer(0, .019, 0, [&](double t) {
            const double phase = 135 * t + 1.85 * (1 - std::exp(-t / .004));
            return .129 * gain * ease(t / .0008) * ease(1 - t / .019) * sine(phase);
        });
    }

    // Radio squelch, a station-specific data word, then receiver cutoff.
    void signature(double carrier, double shift, std::string_view bits) {
        air(0, 1350, 1240, .027, .027, -.08);
        pulse(.018, .046, carrier * .64, carrier, .69, -.09);
        pulse(.079, .013 * bits.size(), carrier, shift, .61, .08, bits);
        const double end = .079 + .013 * bits.size();
        pulse(end + .030, .061, carrier, carrier * .58, .65, .07);
        air(end + .085, 1090, 1360, .022, .019, .07);
    }

    void launch() {
        latch(0, .56, 1.13, -.32);
        latch(.115, .48, .83, .26);
        valve(.16, .71, -.1);
        double high = 0, low = 0;
        layer(.17, 3.37, 0, [&](double t) {
            const double thrust = ease(t / 1.64);
            high += (90 + 164 * thrust + 1.3 * sine(t * .71)) / rate;
            low += (39.5 + 15.5 * thrust) / rate;
            return ease(t / .89) * ease((3.37 - t) / 2.25)
                 * (.073 * sine(low) + .038 * sine(low * 1.998) + .028 * sine(high)
                    + .011 * sine(high * 2.006) + .006 * sine(high * 3.005));
        });
        air(.26, 70, 65, .129, 1.02, 0, 1.39);
        air(.46, 169, 160, .077, .78, -.54, 1.08);
        air(.49, 480, 650, .067, .79, .54, 1.04);
        ring(1.23, 53, .096, .33, 0, .048, 2.7);
    }

    void make(STCue cue) {
        switch (cue) {
        case STKey:
            contact(.90);
            pulse(.003, .023, 1140, 742, .54, 0, "01011");
            break;
        case STSelect:
            contact(.68);
            pulse(.003, .034, 474, 1023, .68, -.05, "011011");
            pulse(.043, .012, 1550, 1610, .45, .08);
            break;
        case STOpen:
            contact(.80);
            pulse(.004, .023, 304, 432, .81, -.14);
            pulse(.035, .059, 619, 1034, .78, .13, "10010111");
            break;
        case STClose:
            contact(.72);
            pulse(.003, .062, 823, 418, .81, .12, "010101111");
            pulse(.072, .020, 340, 192, .81, -.08);
            break;
        case STPause:
            pulse(0, .053, 684, 388, .78);
            pulse(.082, .063, 388, 255, .81);
            break;
        case STResume:
            pulse(0, .030, 296, 472, .80);
            pulse(.043, .081, 472, 808, .72);
            break;
        case STTrade:
            contact(.98);
            pulse(.003, .049, 494, 834, .77, -.11, "0010110");
            pulse(.063, .021, 1372, 1319, .54, .10);
            pulse(.090, .049, 613, 762, .92, .04, "0110111");
            break;
        case STConfirm:
            contact(.74);
            pulse(.005, .030, 515, 693, .73, -.05);
            pulse(.049, .064, 728, 949, .76, .05);
            break;
        case STReject:
            contact(.91);
            pulse(.003, .062, 360, 198, .89);
            pulse(.078, .083, 290, 180, .92, 0, "010111111");
            break;
        case STTransmit:
            pulse(0, .042, 381, 727, .76, -.17);
            pulse(.053, .091, 713, 1160, .61, .03, "1011001011011");
            pulse(.156, .055, 878, 1416, .56, .18);
            break;
        case STDeparture: launch(); break;
        case STDocking:
            latch(0, .84, .67, -.12);
            air(.003, 89, 129, .08, .165, 0);
            ring(.007, 51.6, .126, .27, 0, .014, 1.14);
            latch(.27, .56, 1.07, .39);
            latch(.399, .43, 1.2, -.43);
            valve(.44, 1.12, .08);
            break;
        case STPrice:
            for (double t : {0., .131}) {
                pulse(t, .029, 705, 1123, .73, -.08);
                pulse(t + .034, .046, 1123, 1041, .69, .09);
            }
            break;
        case STStopped:
            for (double t : {0., .204}) {
                pulse(t, .041, 535, 297, .91);
                pulse(t + .041, .105, 231, 295, 1.05, 0, "101010100");
            }
            break;
        case STMessage:
            pulse(0, .041, 967, 703, .68, -.12);
            pulse(.058, .044, 967, 703, .65, .07);
            pulse(.116, .071, 521, 573, .79, .11);
            break;
        case STWire:
            air(0, 1247, 1670, .018, .034, -.06);
            pulse(.009, .093, 954, 619, .58, -.12, "01011101");
            pulse(.126, .081, 619, 382, .68, .09);
            break;
        case STSummary:
            pulse(0, .106, 297, 599, .74, -.14);
            pulse(.134, .072, 591, 885, .61, .12, "101101");
            pulse(.242, .099, 667, 749, .71);
            break;
        case STCeresCall:    signature(445, 698, "011010001"); break;
        case STArcadiaCall:  signature(802, 586, "1101011"); break;
        case STGatewayCall:  signature(914, 644, "10010100011"); break;
        case STAerostatCall: signature(574, 981, "0010010101"); break;
        case STHeliosCall:   signature(738, 1072, "101110010001"); break;
        case STFreeportCall: signature(376, 535, "11001101"); break;
        case STStillwaterCall: signature(471, 322, "11010011"); break;
        case STFarSoundCall: signature(341, 607, "10100111"); break;
        case STQuietWorksCall: signature(629, 457, "10011001"); break;
        case STHoist: servo(0, 1.47, 347, .78, .09); break;
        case STLatch: latch(0, .58, 1.09, 0); latch(.167, .38, .87, 0); break;
        case STOre:
            for (int i = 0; i < 32; ++i) {
                double t = .024 * i;
                air(t, 618 + noise.next() * 261, 921, .036, .031, .13 * noise.next());
            }
            air(0, 101, 118, .057, .53, 0, .164);
            break;
        case STPump: valve(0, 1.25, 0); servo(.164, 1.35, 146, .71, .05); break;
        case STFit: servo(0, .63, 395, .62, 0); latch(.52, .51, 1.41, 0); break;
        case STRail:
            for (int j = 0; j < 8; ++j) {
                double p = j * .17 - .6, t = j * .34, w = .53 + .47 * sine(j / 14.);
                latch(t, .20 * w, .86 + .04 * noise.next(), p);
                latch(t + .11, .145 * w, .91, p);
                ring(t, 347 + noise.next(), .013 * w, .16, p);
            }
            air(.01, 136, 139, .053, 1.01, .07, .81, 5.87);
            break;
        case STWeld:
            for (double t : {0., .217, .354}) {
                air(t, 2187, 1916, .032, .053, 0, .004, 118);
                air(t, 570, 633, .024, .067, 0, .007, 117);
            }
            break;
        case STFan:
            air(0, 267, 301, .067, 1.1, -.15, .81, 5.2);
            servo(0, 2.62, 163, .41, .2);
            break;
        case STCoolant: valve(0, 1, .08); ring(.015, 133, .057, .18, 0, .021, .88); break;
        case STGantry: servo(0, .93, 191, .64, -.12); latch(.85, .32, .92, .13); break;
        case STCueCount: break;
        }
    }

    Clip finish(bool distant) {
        if (!distant) return std::move(clip);
        constexpr size_t first = 1697, second = 2593;
        constexpr float reflection = .24f;
        clip.resize(clip.size() + second * 4);
        for (size_t i = first; i < clip.size(); ++i) {
            clip[i].l += clip[i - first].r * reflection;
            if (i >= second) clip[i].r += clip[i - second].l * reflection;
        }
        return std::move(clip);
    }
};
} // namespace

const Bank& sounds() {
    static const Bank bank = [] {
        Bank b;
        for (int i = 0; i < STCueCount; ++i) {
            Patch p(0x790d812u + 131 * i);
            p.make(static_cast<STCue>(i));
            b[i] = p.finish(i >= STHoist || i == STDocking || i == STDeparture);
        }
        return b;
    }();
    return bank;
}
const CabinBank& cabinSounds() {
    // Off-axis, softer instruments, well below the foreground controls.
    // Take the edge off the pulse train before it reaches the live mixer.
    struct Pip { double start, duration, from, to, gain; };
    auto panel = [](double pan, std::initializer_list<Pip> pips) {
        Patch p(1);
        for (auto pip : pips) {
            p.pulse(pip.start, pip.duration, pip.from, pip.to, pip.gain * 1.2, pan, {}, .65 * pip.duration);
        }
        Stereo low{};
        for (auto& s : p.clip) {
            low.l += .103f * (s.l - low.l);
            low.r += .103f * (s.r - low.r);
            s = low;
        }
        return std::move(p.clip);
    };
    static const CabinBank bank = {
        panel(-.32, {{0, .091, 477, 402, .42}}),
        panel( .38, {{0, .056, 510, 595, .38}, {.128, .075, 565, 507, .35}}),
        panel(-.24, {{0, .108, 395, 493, .44}}),
        panel( .29, {{0, .068, 663, 580, .38}, {.102, .097, 465, 391, .43}}),
        panel( .34, {{0, .074, 559, 601, .37}}),
        panel(-.39, {{0, .112, 437, 381, .42}, {.194, .044, 636, 588, .31}})
    };
    return bank;
}
} // namespace space_audio
