# SimWatch

A macOS menu bar monitor for iOS simulators running without a window.

## Current scope

The dependency-free Swift core targets macOS 14 or later. Device discovery,
menu bar UI and device controls are not implemented yet.

`SimWatchCore` accepts snapshots of running iOS simulators and returns device
identities that need a reminder after 300 continuous awake seconds without a
window. Each identity includes the device UUID, process ID and process start
time. Devices with the same name are tracked independently.

- A returning window or a reliably observed process exit ends an episode.
- Sleep, an unknown window state or an incomplete observation missing a device
  breaks a pending countdown, but never rearms an already delivered reminder.
- Known devices remain usable even when unrelated observation issues exist.
- State is held only in memory; a new monitor starts counting again.

Pass monotonic awake time in seconds to `Monitor.update`, and set `resumed` on
the first observation after waking. An empty `Snapshot.issues` means that the
running-device list is complete; otherwise missing devices cannot be assumed
terminated. The caller supplies iOS-only observations and schedules updates.
The core performs no system observation, commands, disk access or telemetry.

The GitHub Actions workflow runs on macOS:

```sh
swift test --filter MonitorTests
```
