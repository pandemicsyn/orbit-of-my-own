# Sound for An Orbit of My Own

The Cicada’s drive has a low 55 Hz hum. Its upper harmonics carry the same motion on smaller speakers. Filtered brown noise supplies the rumble through the hull, with a separate fan and soft circulation from the left and right vents. The cabin drifts in real time even at ×100. Each ship has its own drive speed, pressure and airflow.

A few instruments on the flight deck bleep quietly during long stretches of cruise. Turn off **Idle bleeps** to keep the continuous cabin, keys and alerts. Choose **Quiet mode** for just the engine and ventilation.

Open **Sound mix** from the speaker on the license or the clock strip, or press **⌘,**. **Preview cabin** plays the ship while docked, while paused or before signing. Closing the panel returns to the game. During a flight the fader adjusts the live cabin directly. A captain waiting for a Starliner hears the terminal until departure.

| Control | What you hear |
| --- | --- |
| Ambience | Cabin or port, including working equipment, mooring gear, cargo and aisle sounds |
| Voices | Port control, the Starliner PA, passengers and personal messages |
| Narrator | The first voyage and short lessons in the flight guide, including manual replay |
| Chatter | Overheard crews and spoken System Wire reports |
| Radio traffic | Off, Sparse, Normal or Busy. Changes the frequency of chatter. Direct calls still use Voices |
| Captions | Off, Calls for direct speech, or All to include background radio |
| Engine ↔ Airflow | A continuous change from drive resonance to broad, softer ventilation in the cabin |
| Idle bleeps | Occasional short sounds from the cabin instruments. Both Ambience and Interface affect their level |
| Interface | Short digital key presses, panel changes, transactions, launch and docking |
| Alerts | Prices, stopped plans, mail, relevant Wire reports, a return summary and each port's radio signature |
| Music | Slow, overlapping notes with independent swells. Off by default |
| Quiet mode | Just the continuous room or cabin. Discrete sounds, speech and music drop out |
| Mute all | All audio fades out. The levels and quiet preference are retained |

The renderer attenuates the steady motor and ventilation at each port by 9 dB before the crossfade. Cranes, cargo handling and ship cabins keep their own levels. At the default Ambience setting, the steady port sound should measure between −44 and −36 dBFS RMS once the fade ends.

Levels persist on this device independently of the captain's save. No sound changes the outcome of a trade. Arrival messages remain readable in the flight statement or the Starliner concourse. Each port sends a distinct radio data burst paired with written dialogue.

## Radio and cabin voices

Choose **Control**, **Traffic** or **Liner** in **Sound mix** to hear a short sample. Press the same button to stop it. The waveform beside a message in the captain’s log plays the matching recording. Previews and replays leave the flight, purchases and call rotation alone.

The [performance list](Performances.json) has 230 different lines from 20 voices and six physical sounds. ElevenLabs generated the speech and effects during production. The game bundles the processed clips and captions and plays them locally. No account, microphone, model, online generation or API key is involved in play.

| Channel | Lines | When you can hear them |
| --- | ---: | --- |
| Port control | 114 | Five outbound and five inbound calls at each of nine stations, plus 12 shared in each direction. Each of the first 44 ordinary calls on a repeating two-port run has different wording |
| Open channel | 48 | Exchanges and fragments from nearby crews, selected by route and position. A response follows its partner only if there is still room |
| Starliner | 12 | A captain at departure, an occasional cabin announcement on longer trips and a connection or approach message. The captain's voice stays consistent for the leg |
| System Wire | 19 | Local active reports, including four flare strengths. One broadcast per event, after the wave reaches the relevant station |
| Passengers | 14 | A named guest actually on board. At most one guest per leg and one aside per person per career |
| Personal | 14 | Six origins and eight story callbacks, including the first kept ore and a repair the captain helped finish |
| Captain’s notes | 9 | Finding work, loading, planning, time, arrival, trading margins, refits, routes and the Wire |

Open **?** to turn automatic narration and its subtitles on or off per captain. Play any recorded topic with the triangle beside its duration. A stop key silences the current lesson. The **Narrator** slider in **Sound mix** sets playback volume across captains. **Quiet mode** and **Mute all** also silence lessons. Automatic playback yields to VoiceOver.

Bill’s recordings use a wider frequency range than port calls, with no radio squelch. Each lesson introduces a decision. The changing quantities, prices and deadlines remain in the game’s interface. The game tracks first listens independently of dismissed text hints and drops any delayed lesson when its screen closes.

Normal traffic waits 14–24 seconds before the first opportunity. Further contacts are 38–65 seconds apart and the interval expands by 75% in deep space. Sparse uses 32–55 seconds then 90–145. Busy uses 7–13 seconds then 16–32. Timing follows a real clock. An accelerated trip may have time for only the data burst. Returning from offline play never produces a queue of missed calls. Each captain keeps a separate local history. Deleting the save removes that history.

The short receiver clicks and hiss belong to each transmission. The liner has a wider speaker sound and short cabin reflections. A small ship releases a latch, a heavy hull releases a jaw, loaded freight settles against its tie-downs and cryogenic cargo ticks as it cools. The liner has aisle wheels and a distant passenger murmur.

## Adding content

A ship can inherit a maker’s cabin sound or select another preset in its design. See [Audio for authored ships and missions](CONTENT.md) for the current IDs, the proposed JSON exchange and examples of sounds that would need new work.

## Listening copies

Run from the repository root using Xcode's command-line tools. The first command uses the game's radio loader, bus gains and stereo renderer to write four WAVs. The remaining commands render the original synthesis in isolation. They write files without acquiring the audio device.

```sh
ArtSource/Audio/render-flights.sh
src=Packages/SpaceTraderKit/Sources/SpaceAudio
xcrun clang++ -std=c++17 -O3 -I"$src/include" \
  ArtSource/Audio/Listen.cpp "$src"/*.cpp -o build/Sound/listen
(cd build/Sound && ./listen)
```

| Recording | Listening guide |
| --- | --- |
| `Mining-One-to-Arcadia.wav` | 98 seconds. Departure at 3 s, the tug exchange at 19 s, a distant fragment at 63 s and docking at 89 s |
| `Starliner.wav` | 46 seconds. Aisle wheels, the captain, a quiet cabin, approach and the terminal |
| `Captains-Notes.wav` | All nine lessons in order, with the sounds of Ceres, a packet in transit and Arcadia underneath |
| `Radio-Sampler.wav` | 40 seconds. A compressed comparison of a gas carrier, overheard crew, flare bulletin, passenger, liner PA and repair crew |
| `Cruise.wav` | 45 seconds aboard the Cicada at the default mix. Listen for a pair of bleeps near 9 seconds and a single bleep near 40 seconds |
| `Engine-and-Air.wav` | The same flight with Idle bleeps off |
| `Console.wav` | 12 seconds of typing and navigation, transactions, pause and resume, alerts, mail, Wire, summary and the Arcadia and Ceres radio calls |
| `Ceres-to-Mars.wav` | A condensed 32-second mix. Load at Ceres, depart at 8.24 s, receive a price alert at 15.17 s and dock at Arcadia at 23.4 s |
| `Cabins.wav` | 112 seconds. Eight seconds each for Cicada, Swift, Skiff, Mule, Caravel, Gantry, Massif, Sounding, Pipit, Petrel, Yoke, Tern, Manta and Starliner at identical settings |

These are scripted listening examples rendered through the same mixer as the game. The condensed journey brings the cues closer together for review.

## Rebuilding the recordings

The packaged [index and AAC file](../../SpaceTrader/Audio/Radio) are ready to use from a clean checkout. Only the audio editor needs the clean takes. Keep them outside the repository, named `<id>-<take>.mp3` using [Performances.json](Performances.json). For example, the first Ceres departure is `depart.ceres.1-1.mp3`. The chosen take numbers include pickups. The effects use their production prompts in place of spoken text.

```sh
uv run ArtSource/Audio/assemble.py /path/to/takes
ArtSource/Audio/render-flights.sh
```

[assemble.py](assemble.py) resamples to mono at 24 kHz, filters each channel, adds keyed receiver noise or PA reflections, levels voices to −21 LUFS and limits peaks. Silent guards separate the frame ranges in a single AAC stream. Commit both generated files together. Rebuilding from existing takes uses no generation credits.

## Implementation

- [SpaceAudio](../../Packages/SpaceTraderKit/Sources/SpaceAudio) is an isolated C++17 SwiftPM target. A fixed 48 kHz stereo generator separates real time from the trade clock. [Atmosphere.hpp](../../Packages/SpaceTraderKit/Sources/SpaceAudio/Atmosphere.hpp) contains the timbres. [Cues.cpp](../../Packages/SpaceTraderKit/Sources/SpaceAudio/Cues.cpp) synthesizes the reusable one-shots once per process. Volume changes and crossfades are applied per sample.
- The console uses short, gated pulse waves and frequency-shift keying. Only ship and dock machinery have room reflections. The cabin has a separate instrument voice, with six sounds and no immediate repeats. It first plays after 7–15 seconds and then at intervals of 21–46 seconds. A foreground action or alert fades it out in 5 ms and keeps the next three seconds clear. Changing location or silencing the cabin restarts the wait.
- [RadioProgram.swift](../../SpaceTrader/Audio/RadioProgram.swift) selects eligible lines. [RadioDirector.swift](../../SpaceTrader/Audio/RadioDirector.swift) follows committed transitions, budgets time before arrival and yields to alerts. Captions come from the same indexed clip as the speech.
- [SoundOutput.swift](../../SpaceTrader/Audio/SoundOutput.swift) prepares the sound bank off the main thread. [RadioLibrary.swift](../../SpaceTrader/Audio/RadioLibrary.swift) decodes one immutable 16-bit recording bank. AVAudioEngine adapts the source to the output device. The render callback has one consumer and no locks, allocation, file access or simulation calls. iPad uses an ambient audio session and releases it after fading out.
- [SoundScene.swift](../../SpaceTrader/Audio/SoundScene.swift) follows the captain, with a profile for each of the fifteen hulls plus the liner. A new hull inherits its builder's sound unless it has its own tuning. [GameSound.swift](../../SpaceTrader/Audio/GameSound.swift) chooses one foreground window and coalesces repeated input. A changed offline checkpoint can play one summary at most.
- [DockSound.swift](../../SpaceTrader/Audio/DockSound.swift) follows the visible crane, pump, rail and industrial cycles. Reduced motion suppresses those animation cues. Quotes, registry backdrops and dealer previews cannot operate the real berth.

See the [verification steps](../../BUILDING.md#sound-checks) for automated and listening tests.
