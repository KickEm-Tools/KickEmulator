# ASIO on Windows (planned)

Status: not implemented. Fast mode on Windows plays through JUCE's default device type, Windows'
shared-mode audio (WASAPI). That needs no driver or SDK and shares the output with other programs.
Its cost is latency; ASIO would be for playing the pads live.

## What it needs

1. **The Steinberg ASIO SDK** at build time (`iasiodrv.h`), for `JUCE_ASIO=1`. It must not be
   committed here before its licence terms are checked against this repository's AGPL-3.0. Until
   then: a path given by the user, for example `KICKEM_ASIO_SDK`.
2. **A firmware build switch.** `Kick/apps/kick/CMakeLists.txt` sets `JUCE_ASIO=0`. A patch in
   `patches/firmware` would make it an option, off by default, that also adds the SDK's `common`
   directory to the include path.
3. **Choosing the device.** `AudIO/AudIO_juce/source/mt_AudioDevice.cpp` opens the default device of
   the default type. An opt-in variable read there (for example `KICK_AUDIO_DEVICE_TYPE=ASIO`, and
   one for the device's name) would call `setCurrentAudioDeviceType()` first; unset, nothing
   changes.
4. **`kickem`**: `--audio wasapi|asio` (default `wasapi`) and `--audio-device NAME`, passed on as
   those variables, with an error that lists the devices when the name is unknown.

## To check

- Sample rate and buffer size: the engine asks for fixed values, and an ASIO driver may refuse
  them.
- An ASIO driver may be exclusive: fast mode then fails while a DAW holds it, and must say so.
- `--probe` and the audio checks do not depend on the device type, so `checks/smoke` should pass
  unchanged.
