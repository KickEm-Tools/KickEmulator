# patches/firmware/

Changes to `KickEm-Tools/0700-AAM` that fast mode needs on Windows. `kickem` applies every `*.patch`
here, in name order, to its cached checkout of the ref, as one local commit; on macOS and Linux it
applies none. A ref whose `juce_serialport.h` already mentions `JUCE_SERIALPORT_WINDOWS` is left
alone.

| Patch | What |
|---|---|
| `0001-windows-serial-port-and-screen-mirror.patch` | `juce_serialport` for COM ports and named pipes; the screen mirror (`KICK_SCREEN_MIRROR`) over Winsock's unix sockets; the app's log on stderr when it is redirected |

Made against `6dd85eae` (`main`, 2026-12-24). To change one, edit a checkout with the patches
applied and write the difference to the fetched commit, with LF line endings:

```sh
git diff --output=0001-windows-serial-port-and-screen-mirror.patch <fetched commit>
```
