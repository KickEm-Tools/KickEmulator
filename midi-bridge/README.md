# KickEmulator MIDI bridge (macOS)

Uses Apple's CoreMIDI and Swift; no package installation is required. From the repository root:

```sh
./midi-bridge/launch.sh
```

From zsh, you can also run `./midi-bridge/launch.zsh`.

The `kickem-midi` zsh command works from any directory. It checks the configured run directory and starts `kickem run --detach --screen embedded` if Kick and the panel are not already running. If the bridge is already running, the command exits without starting another copy. Stop the emulator separately with `kickem stop`.

The launcher uses the Xcode toolchain and the saved mapping file. Put the Maschine in MIDI mode and load the matching template in Controller Editor before starting the bridge. Stop it with Ctrl-C.

The bridge prints available MIDI source names and connects to all sources unless `device` is set to an exact name. Set `KICKEM_RUN_DIR` if the running emulator uses a non-default run directory. Diagnostics go to stdout/stderr.

Edit `mapping.json`: `noteBase` is the MIDI note for Pad 1; the next 15 notes map in order. `channel` is 1–16. `padNames` can reorder or rename targets. `buttonCC` maps CC numbers to panel buttons. `buttonModes` selects `press`, `hold`, or `toggle`; `toggle` sends a click for every incoming CC event. `modifierMappings` maps a CC to `[normal target, Follow-held target]`; an empty target is ignored, `shifted:BUTTON` clicks that button's shifted function, `screen-tap:X:Y` taps a pixel in the 1024×600 screen via TestControl, and `menu-screen-tap:X:Y` opens Menu when its Kick LED is off, waits 350 ms, then taps that pixel. CCs in `modifierToggleCCs` dispatch each incoming event as a click for non-hold targets, while hold targets still use down/up. `encoders` maps simulated controls P1–P4 or JOG to CC numbers. CCs listed in `relativeCC` use signed two's-complement deltas (-63..64); other CCs are treated as absolute positions and successive changes are sent as signed detents. `sliderCC` maps an absolute 0–127 CC position to the panel slider's 0–100 range. The running bridge watches the mapping file and reloads valid edits automatically, within about 250 ms; an invalid or partially written JSON file leaves the last good mapping active.

CC46 is configured as a toggle input. Each CC46 transition clicks Note Repeat when Follow is not held, or Latch when Follow is held. In KickEmulator, Latch keeps each pad hit latched until Latch is disabled.

While Latch is active, the bridge keeps each pressed pad down after its MIDI note-off. Toggling Latch off releases all pads the bridge latched.

When Kick's app log reports the TC dialog open, pressing another CC22–29 menu button queues a Cancel screen click first, then sends the requested button after a short delay.

Incoming note-on velocity is preserved (1–127); note-off and note-on velocity zero release the pad. MIDI callbacks only enqueue events. A persistent timer batches ordered commands to the panel control file, avoiding one process per event. The panel itself polls that file every 20 ms, so end-to-end latency is bounded by its existing poll cadence and is not suitable for strict sub-10 ms timing. The current file protocol is serialized but not acknowledged here; simultaneous inputs are retained in order.

For button LEDs, the bridge reads the panel log's LED state updates and sends matching CC feedback to the Maschine output destination for the `ledFeedback` IDs in `mapping.json`. `screenFeedbackCCs` maps named screen targets to LEDs and clears them when another mapped screen or panel mode is selected. Set those Controller Editor button LEDs to MIDI/Remote feedback; button mappings can remain Toggle.

For hardware verification: put the Maschine in MIDI mode, run the command, confirm its source name appears, optionally set that exact name in `device`, then tap each pad at different strengths and turn encoders. Watch the Kick sample response and the bridge output. This implementation has not been tested against physical Maschine hardware.
