// Standalone listening copies from the exact renderer used by the app.
// Writes 48 kHz, stereo 16-bit WAV files into the current directory.
#include "SpaceAudio.h"
#include <algorithm>
#include <cassert>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <initializer_list>

namespace {
constexpr int hz = STSampleRate;

struct Take {
    STMixer* mixer = STCreate();
    STMix mix{STSilence, 1, .60f, .52f, .64f, 0, .56f, true, true};
    FILE* file;
    int position = 0;

    explicit Take(const char* path) : file(std::fopen(path, "wb")) {
        if (!file) { std::perror(path); std::exit(1); }
        std::fseek(file, 44, SEEK_SET);
    }
    void word(uint32_t value, int bytes = 4) {
        for (int i = 0; i < bytes; ++i) std::fputc((value >> (8 * i)) & 255, file);
    }
    void until(double time) {
        STSetMix(mixer, mix);
        const int end = int(std::round(time * hz));
        assert(position <= end);
        while (position < end) {
            const int n = std::min(512, end - position);
            float left[512], right[512];
            STRender(mixer, left, right, n);
            for (int i = 0; i < n; ++i) {
                word(uint16_t(std::lround(left[i] * 32767)), 2);
                word(uint16_t(std::lround(right[i] * 32767)), 2);
            }
            position += n;
        }
    }
    void cue(double time, STCue sound, float gain = 1, float pan = 0) {
        until(time);
        if (!STPlay(mixer, sound, gain, pan)) std::abort();
    }
    ~Take() {
        mix.space = STSilence;
        mix.machinery = false;
        const double end = double(position) / hz + .25;
        until(end - .10);
        mix.master = 0;
        until(end);
        std::rewind(file);
        std::fwrite("RIFF", 1, 4, file); word(36 + position * 4);
        std::fwrite("WAVEfmt ", 1, 8, file); word(16); word(1, 2); word(2, 2);
        word(hz); word(hz * 4); word(4, 2); word(16, 2);
        std::fwrite("data", 1, 4, file); word(position * 4);
        if (std::ferror(file) || std::fclose(file)) std::abort();
        STDestroy(mixer);
    }
};
} // namespace

int main() {
    {
        Take t("Cruise.wav");
        t.mix.space = STPacket;
        t.until(44.75);
    }
    {
        Take t("Engine-and-Air.wav");
        t.mix.space = STPacket;
        t.mix.cabinTones = false;
        t.until(44.75);
    }
    {
        // Eight seconds per cabin, with the same airflow and volume.
        Take t("Cabins.wav");
        t.mix.cabinTones = false;
        int end = 0;
        for (auto space : {STPacket, STCourier, STColdChain, STFreight, STMedium,
                           STCarrier, STHeavy, STTanker, STTwoSeat, STTouring, STOpenFrame, STShuttle, STJumper,
                           STGasCarrier, STGasDepot, STExpress, STLineFreight, STDiplomatic, STLiner}) {
            t.mix.space = space;
            end += 8;
            t.until(space == STLiner ? end - 0.25 : end);
        }
    }
    {
        Take t("Console.wav");
        // The first two seconds simulate typing and navigating at speed.
        t.cue(.17, STOpen);
        for (double t0 : {.51, .63, .74, .92}) t.cue(t0, STKey);
        t.cue(1.21, STSelect);
        t.cue(1.49, STSelect);
        t.cue(1.83, STClose);
        t.cue(2.35, STTrade);
        t.cue(2.94, STConfirm);
        t.cue(3.49, STReject);
        t.cue(4.09, STPause);
        t.cue(4.56, STResume);
        t.cue(5.16, STPrice);
        t.cue(6.09, STStopped);
        t.cue(7.11, STMessage);
        t.cue(7.86, STTransmit);
        t.cue(8.57, STWire);
        t.cue(9.30, STSummary);
        t.cue(9.75, STArcadiaCall);
        t.cue(10.61, STCeresCall);
        t.until(11.75);
    }
    {
        Take t("Ceres-to-Mars.wav");
        t.mix.space = STCeres;
        t.cue(1.28, STSelect);
        t.cue(1.91, STTrade);
        t.cue(2.00, STHoist, .60f, .21f);
        t.cue(2.95, STLatch, .40f, .40f);
        t.cue(3.78, STRail, .32f);
        t.cue(5.51, STWeld, .34f, .24f);
        t.cue(6.03, STLatch, .66f, .04f);
        t.cue(7.33, STOpen);
        t.until(8.24);
        t.mix.space = STPacket;
        t.mix.machinery = false;
        t.cue(8.24, STDeparture);
        t.cue(15.17, STPrice);
        t.until(23.4);
        t.mix.space = STArcadia;
        t.mix.machinery = true;
        t.cue(23.4, STDocking);
        t.cue(23.4, STArcadiaCall);
        t.cue(25.34, STRail, .32f);
        t.cue(25.84, STWeld, .36f, -.48f);
        t.cue(30.84, STWeld, .36f, .48f);
        t.until(31.75);
    }
}
