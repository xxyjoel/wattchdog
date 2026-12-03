# Phase 1 spike results

Machine: MacBook Pro Mac16,8 (M4 Pro, 14 CPUs), macOS 26.6.2 (25G83), on battery.
Date: 2026-10-28. Tool: `wattchdog probe` (Packages/WattchdogCore), no root, not sandboxed.

## Verdicts

| Question | Result | Evidence |
|---|---|---|
| `coalition_info_resource_usage` resolves via dlsym | **Pass** | Exported by libsystem_kernel (listed in the SDK's `libsystem_kernel.tbd`) |
| Coalition usage readable for root-owned processes | **Pass** | WindowServer read fine. Every coalition read across runs: 374/374, 400/400, 405/405 |
| IOReport "Energy Model" readable without root | **Pass** | Loaded with dlopen from `/usr/lib/libIOReport.dylib`, about 170 channels |
| Coalition energy within ±25% of SoC compute (CPU+GPU+ANE) | **Pass** | Ratios 1.07, 1.05, 1.06, 1.00, 1.06 |
| `ri_energy_nj` populated for own processes | **Pass** | Non-zero for every readable process (388/388, 400/400) |
| `gpu_time` units (ns) match AGX `accumulatedGPUTime` | **Pass** | 1.06 at 30 s and 1.16 at 5 s. At 5 s with the GPU under 2% busy the ratio is noisy (0.42 once). A tick/ns unit mismatch would show as about 41×, which never happened. |
| Widget loads with ad-hoc signing (no Apple ID, no App Group) | **Partial** | `pluginkit` registers `io.bluearch.wattchdog.widget`. Whether it renders and can read the snapshot through its home-relative read-only sandbox exception is still to be confirmed on the desktop. |
| Ad-hoc-signed LSUIElement app can post notifications | **Pass** | Authorization granted; a test notification was posted (2026-10-29 04:23Z) |
| Unit tests | **Pass** | 8/8 with Xcode 27.1 (`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`) |

## Learnings that change the design

1. **Battery instant fields refresh slowly.** Over a 5 s window, `InstantAmperage` and `SystemLoad` gave identical readings in back-to-back runs while SoC power moved from 8.2 W to 1.6 W.
   - Use `PowerTelemetryData.AccumulatedSystemLoad / SystemLoadAccumulatorCount` deltas for window averages. These are implemented in `BatterySample.averageSystemWatts`.
   - Accumulator windows need 30 s or more.
2. **IOReport's "CPU Energy" already includes the cluster and core subchannels.**
   - Don't add `EACC_*`, `PACC*_*` or `*DTL*` on top of it.
   - The `GPU` channel duplicates `GPU Energy`.
   - Fabric (`DCS`, `AMCC`), display engine (`DISP`), `ISP`, `AVE` and `MSR` are separate and can total 1–2.5 W.
3. **What SoC sensors don't see can be the biggest power line.** At a 9.0 W window average, the SoC measured 4.46 W, leaving 4.54 W "outside": backlight, SSD, Wi-Fi, USB and conversion loss.
   - The ledger needs a "display & platform" line, or per-app shares will look too small.
4. **Terminal's coalition held 53 processes and 7.5 GB** (Claude sessions, `mc`, `macpow`).
   - Splitting CLI processes out by command signature is required.
   - rusage covers all of them, since they're same-user with energy populated.
5. **`proc_name` fails for other users' processes; `proc_pidpath` works.** Names fall back to the path.
6. **Notable one-offs seen while probing:**
   - `installd` used about 2 cores (the Xcode install).
   - `launchd` ran at 2,000–3,700 wakeups/s. That's worth a baseline once the detectors exist.
   - `SourceKitService` drew about 1.5 W while files were being edited.

## Not yet verified

- swift-testing tests build but **don't run** under Command Line Tools (`swift test` exits 0 with no tests executed). They should run once Xcode is installed.
- `ane_energy_nj` read 0 in every run. That's expected with no ANE workload, so it remains unconfirmed.
