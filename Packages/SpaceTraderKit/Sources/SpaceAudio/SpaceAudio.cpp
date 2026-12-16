#include "Atmosphere.hpp"
#include <atomic>
#include <cstdint>
#include <vector>

using namespace space_audio;

namespace {
static_assert(std::atomic<unsigned>::is_always_lock_free);

// Producer and consumer each own one slot. Only the third slot crosses
// threads. This permits coalescing a slider drag without waiting or spinning.
struct MixMailbox {
    static constexpr unsigned dirty = 4;
    STMix slots[3]{};
    unsigned writer = 0, reader = 1;
    std::atomic<unsigned> shared{2};

    void publish(STMix value) {
        slots[writer] = value;
        writer = shared.exchange(writer | dirty, std::memory_order_acq_rel) & ~dirty;
    }

    STMix read() {
        if (shared.load(std::memory_order_acquire) & dirty)
            reader = shared.exchange(reader, std::memory_order_acq_rel) & ~dirty;
        return slots[reader];
    }
};

struct Request {
    STCue cue;
    float gain, pan;
    unsigned generation;
    STRecording recording{};
    unsigned recordingGeneration = 0;
};

// Speech and physical details can coincide. Two spare slots allow an
// interrupted call and its fixture to fade while a new pair starts.
struct RecordingVoice {
    const int16_t *data = nullptr;
    STRecordingBus bus = STAnnouncement;
    uint32_t frames = 0, cursor = 0, wait = 0;
    float l = 0, r = 0, release = 1, low = 0;
    bool distant = false, retiring = false;

    void start(const int16_t *bank, STRecording clip) {
        data = bank + clip.first;
        frames = clip.count;
        cursor = 0;
        wait = uint32_t(clip.delaySeconds * rate);
        bus = clip.bus;
        distant = clip.distant;
        l = clip.gain * std::sqrt(1 - clip.pan);
        r = clip.gain * std::sqrt(1 + clip.pan);
        low = 0;
        release = 1;
        retiring = false;
    }

    void mix(Stereo& out, float speech, float traffic, float guide, float bed) {
        static_assert(rate == STRecordingRate * 2);
        if (retiring) {
            release -= 1.f / 480;
            if (wait || release <= 0) { data = nullptr; return; }
        }
        if (wait) { --wait; return; }
        const auto pos = cursor / 2;
        float s = data[pos];
        if ((cursor & 1) && pos + 1 < frames) s = .5f * (s + data[pos + 1]);
        if (distant) {
            // Soften the carrier while keeping consonants above the fan.
            low += .32f * (s - low);
            s = low;
        }
        const float volume = bus == STFixture ? bed : bus == STTraffic ? traffic :
                             bus == STNarration ? guide : speech;
        const float sample = (s / 32768.f) * volume * release;
        out.l += sample * l;
        out.r += sample * r;
        if (++cursor / 2 >= frames) data = nullptr;
    }
};

struct Voice {
    const Clip *clip = nullptr;
    STCue cue = STKey;
    size_t index = 0;
    float l = 0, r = 0, release = 1;
    int wait = 0;
    bool retiring = false;

    void start(const Bank& sounds, Request event) {
        cue = event.cue;
        clip = &sounds[cue];
        index = 0;
        l = event.gain * std::sqrt(1 - event.pan);
        r = event.gain * std::sqrt(1 + event.pan);
        release = 1;
        retiring = false;
        wait = (cue >= STCeresCall && cue < STHoist) ? int(.64 * rate) : 0;
    }

    void mix(Stereo& out, float bed, float keys, float signals, float machinery) {
        if (retiring) {
            release -= 1.f / 480;
            if (release <= 0) { clip = nullptr; return; }
        }
        if (wait > 0) { --wait; return; }
        // Give very short gestures more presence than long acoustic events.
        const float bus = cue >= STHoist ? bed * machinery * 1.24f
                        : cue >= STPrice ? signals * 1.42f
                        : cue >= STDeparture ? keys : keys * 1.52f;
        const auto& v = (*clip)[index++];
        out.l += v.l * l * bus * release;
        out.r += v.r * r * bus * release;
        if (index >= clip->size()) clip = nullptr;
    }
};

// Count rendered frames, never accelerated game ticks. Real controls and
// alerts get a clear window even when a cabin instrument was about to play.
struct CabinConsole {
    const CabinBank& bank = cabinSounds();
    Noise random{0x3bc31455u};
    STSpace space = STSilence;
    uint32_t wait = 0;
    const Clip *clip = nullptr;
    size_t last = 0, index = 0;
    int release = 0;
    static constexpr int fade = rate / 200;

    void interrupt() {
        if (clip && !release) release = fade;
        wait = std::max(wait, 3u * rate);
    }

    void update(const STMix& target, bool cleared) {
        const bool enabled = target.cabinTones && target.space >= STPacket
                          && target.master > 0 && target.ambience > 0 && target.effects > 0;
        const auto cabin = enabled ? target.space : STSilence;
        if (space == cabin && !cleared) return;
        interrupt();
        space = cabin;
        if (enabled) wait = 7 * rate + random.bits() % (8 * rate);
    }

    void mix(Stereo& out, float ambience, float effects) {
        if (space != STSilence && --wait == 0) {
            last = (last + 1 + random.bits() % (bank.size() - 1)) % bank.size();
            clip = &bank[last];
            index = 0;
            release = 0;
            wait = 21 * rate + random.bits() % (25 * rate);
        }
        if (!clip) return;
        const auto& pip = (*clip)[index++];
        const float gain = ambience * effects * (release ? float(release) / fade : 1.f);
        out.l += pip.l * gain;
        out.r += pip.r * gain;
        if (index == clip->size() || (release && --release == 0)) clip = nullptr;
    }
};

float unit(float v) { return std::isfinite(v) ? std::clamp(v, 0.f, 1.f) : 0; }

// Unity gain in the useful range. Smoothly bound exceptional peaks if
// several activities coincide while all the sliders are at maximum.
float limit(float v) {
    const float over = std::abs(v) - .62f;
    return over <= 0 ? v : std::copysign(.62f + .26f * over / (.26f + over), v);
}
} // namespace

struct STMixer {
    const Bank& bank = sounds();
    const Wave wave;
    MixMailbox mix;
    static constexpr unsigned capacity = 32;
    Request queue[capacity]{};
    std::atomic<unsigned> head{0}, tail{0}, generation{0};
    std::atomic<unsigned> recordingGeneration{0};
    unsigned lastGeneration = 0, lastRecordingGeneration = 0;
    std::vector<int16_t> recordings;
    RecordingVoice playback[4]{};
    Voice voices[16]{};
    Atmosphere rooms[STSpaceCount]{};
    Level master, bed, effects, signals, music, airflow, work, speech, traffic, narration;
    Score score;
    CabinConsole console;

    STMixer() {
        for (int i = 0; i < STSpaceCount; ++i) rooms[i].seed(i + 1);
        for (int i = 0; i < 7; ++i) score.swell[i].phase = 0x372b841du * (i + 1);
    }

    void drain(const STMix& target) {
        const unsigned stamp = generation.load(std::memory_order_acquire);
        const unsigned current = recordingGeneration.load(std::memory_order_acquire);
        for (auto& v : playback) {
            if (!v.data) continue;
            if (lastGeneration != stamp || lastRecordingGeneration != current || !target.master ||
                (v.bus == STAnnouncement && !target.voices) ||
                (v.bus == STNarration && !target.narration) ||
                (v.bus == STTraffic && !target.chatter) || (v.bus == STFixture && !target.ambience))
                v.retiring = true;
        }
        lastRecordingGeneration = current;
        console.update(target, stamp != lastGeneration);
        for (auto& voice : voices) {
            if (!voice.clip) continue;
            if (lastGeneration != stamp || target.master == 0 ||
                (voice.cue >= STHoist && !target.machinery) ||
                (voice.cue == STDeparture && target.space < STPacket))
                voice.retiring = true;
        }
        lastGeneration = stamp;
        unsigned next = tail.load(std::memory_order_relaxed);
        const unsigned end = head.load(std::memory_order_acquire);
        while (next != end) {
            const auto& request = queue[next];
            if (request.generation == stamp && target.master > 0) {
                if (request.cue == STCueCount) {
                    if (request.recordingGeneration == current) {
                        for (auto& v : playback) {
                            if (v.data) continue;
                            v.start(recordings.data(), request.recording);
                            if (v.bus != STFixture) {
                                console.interrupt();
                                console.wait = std::max(console.wait, v.wait + v.frames * 2 + rate);
                            }
                            break;
                        }
                    }
                } else {
                    if (request.cue < STHoist) console.interrupt();
                    for (auto& voice : voices) {
                        if (!voice.clip) { voice.start(bank, request); break; }
                    }
                }
            }
            next = (next + 1) % capacity;
        }
        tail.store(next, std::memory_order_release);
    }

    void render(float *left, float *right, uint32_t frames) {
        const auto target = mix.read();
        drain(target);
        // Only the present space and fading tails consume synthesis time.
        int active[STSpaceCount], count = 0;
        for (int i = 1; i < STSpaceCount; ++i)
            if (i == int(target.space) || rooms[i].fade.value > 0) active[count++] = i;
        const bool silent = target.space == STSilence;
        for (uint32_t i = 0; i < frames; ++i) {
            auto gain = master.to(target.master);
            auto roomGain = bed.to(target.ambience);
            auto fx = effects.to(target.effects);
            auto call = signals.to(target.signals);
            auto spoken = speech.to(target.voices);
            auto radio = traffic.to(target.chatter);
            auto guide = narration.to(target.narration);
            auto pad = music.to(silent ? 0.f : target.music, silent ? .00065f : .00018f);
            auto colour = airflow.to(target.airflow, .00047f);
            auto tools = work.to(target.machinery ? 1.f : 0.f, .00078f);
            Stereo out{};
            for (int j = 0; j < count; ++j) {
                const int id = active[j];
                auto& room = rooms[id];
                const bool on = id == int(target.space);
                float& level = room.fade.value;
                const float delta = silent ? .00018f : .0000165f;
                level = std::clamp(level + (on ? delta : -delta), 0.f, 1.f);
                if (level > 0 && roomGain > 0) {
                    auto v = room.next(wave, spaces[id], colour, tools);
                    const float f = roomGain * level * (2 - level);
                    out.l += v.l * f;
                    out.r += v.r * f;
                }
            }
            if (pad > 0) {
                auto v = score.next(wave);
                out.l += v.l * pad;
                out.r += v.r * pad;
            }
            console.mix(out, roomGain, fx);
            for (auto& voice : voices)
                if (voice.clip) voice.mix(out, roomGain, fx, call, tools);
            for (auto& v : playback)
                if (v.data) v.mix(out, spoken, radio, guide, roomGain);
            left[i] = limit(out.l * gain * 1.72f);
            right[i] = limit(out.r * gain * 1.72f);
        }
    }
};

STMixer *STCreate() { return new STMixer; }
STMixer *STCreateWithRecordings(const int16_t *samples, uint32_t count) {
    auto *mixer = STCreate();
    if (samples && count) mixer->recordings.assign(samples, samples + count);
    return mixer;
}
void STDestroy(STMixer *mixer) { delete mixer; }

void STSetMix(STMixer *mixer, STMix mix) {
    if (unsigned(mix.space) >= STSpaceCount) mix.space = STSilence;
    mix.master = unit(mix.master);
    mix.ambience = unit(mix.ambience);
    mix.effects = unit(mix.effects);
    mix.signals = unit(mix.signals);
    mix.music = unit(mix.music);
    mix.airflow = unit(mix.airflow);
    mix.voices = unit(mix.voices);
    mix.chatter = unit(mix.chatter);
    mix.narration = unit(mix.narration);
    mixer->mix.publish(mix);
}

static bool enqueue(STMixer *mixer, Request request) {
    const auto slot = mixer->head.load(std::memory_order_relaxed);
    const auto next = (slot + 1) % STMixer::capacity;
    if (next == mixer->tail.load(std::memory_order_acquire)) return false;
    request.generation = mixer->generation.load(std::memory_order_relaxed);
    mixer->queue[slot] = request;
    mixer->head.store(next, std::memory_order_release);
    return true;
}

bool STPlay(STMixer *mixer, STCue cue, float gain, float pan) {
    if (unsigned(cue) >= STCueCount || !std::isfinite(pan) || !std::isfinite(gain) || gain <= 0) return false;
    return enqueue(mixer, {cue, unit(gain), std::clamp(pan, -1.f, 1.f), 0});
}

bool STPlayRecording(STMixer *mixer, STRecording clip) {
    if (!clip.count || clip.count > STRecordingRate * 30u ||
        uint64_t(clip.first) + clip.count > mixer->recordings.size() ||
        unsigned(clip.bus) > STNarration || !std::isfinite(clip.pan) ||
        !std::isfinite(clip.delaySeconds) || clip.delaySeconds < 0 || clip.delaySeconds > 10) return false;
    clip.gain = unit(clip.gain);
    clip.pan = std::clamp(clip.pan, -1.f, 1.f);
    if (!clip.gain) return false;
    return enqueue(mixer, {STCueCount, 0, 0, 0, clip,
                            mixer->recordingGeneration.load(std::memory_order_relaxed)});
}

void STStopRecordings(STMixer *mixer) {
    mixer->recordingGeneration.fetch_add(1, std::memory_order_release);
}

void STClearCues(STMixer *mixer) {
    mixer->generation.fetch_add(1, std::memory_order_release);
}

void STRender(STMixer *mixer, float *left, float *right, uint32_t frames) {
    mixer->render(left, right, frames);
}
