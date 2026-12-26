#pragma once

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// The synthesis clock is independent of the orbital clock. The device mixer
// converts this fixed stereo format to the current hardware sample rate.
enum { STSampleRate = 48000, STRecordingRate = 24000 };

typedef enum {
    STSilence, STCeres, STArcadia, STGateway, STAerostat, STHelios, STFreeport, STQuietWorks, STStillwater, STFarSound,
    STPacket, STFreight, STHeavy, STTanker, STLiner,
    STCourier, STColdChain, STMedium, STCarrier, STTwoSeat, STTouring, STOpenFrame,
    STShuttle, STJumper, STGasCarrier, STGasDepot,
    STExpress, STLineFreight, STDiplomatic, STSpaceCount
} STSpace;

typedef enum {
    STKey, STSelect, STOpen, STClose, STPause, STResume, STTrade, STConfirm,
    STReject, STTransmit, STDeparture, STDocking,
    STPrice, STStopped, STMessage, STWire, STSummary,
    STCeresCall, STArcadiaCall, STGatewayCall, STAerostatCall, STHeliosCall, STFreeportCall, STQuietWorksCall,
    STStillwaterCall, STFarSoundCall,
    STHoist, STLatch, STOre, STPump, STFit, STRail, STWeld, STFan, STCoolant, STGantry,
    STCueCount
} STCue;

typedef struct {
    STSpace space;
    float master, ambience, effects, signals, music;
    float airflow; // 0 = drive rumble, 1 = air circulation
    bool machinery;
    bool cabinTones; // Occasional idle instruments during cruise
    float voices, chatter, narration;
} STMix;

typedef enum { STAnnouncement, STTraffic, STFixture, STNarration } STRecordingBus;

// One span of an immutable mono bank, in source frames. All timing is
// measured on the audio clock, including the gap before a radio reply.
typedef struct {
    uint32_t first, count;
    STRecordingBus bus;
    float gain, pan, delaySeconds;
    bool distant;
} STRecording;

typedef struct STMixer STMixer;

// Create off the audio thread. Sounds are synthesized once into a shared,
// immutable bank. Each mixer has its own oscillators, noise and playback.
STMixer *STCreate(void);
// Copies samples once, before the device callback can run.
STMixer *STCreateWithRecordings(const int16_t *samples, uint32_t count);
void STDestroy(STMixer *mixer);

// One control thread and one render thread. Cues are bounded, never blocking.
// Volume, pan and layer changes are applied without restarting the soundscape.
void STSetMix(STMixer *mixer, STMix mix);
bool STPlay(STMixer *mixer, STCue cue, float gain, float pan);
bool STPlayRecording(STMixer *mixer, STRecording recording);
void STStopRecordings(STMixer *mixer);
void STClearCues(STMixer *mixer);

// Non-interleaved stereo. Single render consumer, arbitrary buffer sizes.
void STRender(STMixer *mixer, float *left, float *right, uint32_t frames);

#ifdef __cplusplus
}
#endif
