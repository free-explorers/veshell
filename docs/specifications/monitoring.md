# Monitoring

## Description

The Monitoring cards are the system-activity group of the [Overview](overview.md)
Helm. They report whole-machine load — CPU, memory, disk and, when hardware
exposes it, GPU — plus a per-process breakdown for the expandable cards.

Each card is an [`ExpandableCard`](../src/shell/lib/shared/widget/expandable_card.dart):
collapsed it shows the current value as a badge over a rolling line chart;
expanded it also lists the processes contributing to it, sorted by share.

The cards live in
`src/shell/lib/overview/helm/monitoring_panel/`, grouped by metric:

```
cpu_monitoring/
  model/       value and snapshot models
  provider/    aggregate sampler, per-process sampler, graph history
  widget/      the card
memory_monitoring/  ...
disk_monitoring/    ...
gpu_monitoring/     ... (AMD/amdgpu; see "GPU")
sampling/      shared /proc parsers, file helpers, the poller and the
               background sampler
widget/        MonitoringCard, MonitoringChart, ProcessMetricList
```

## Data sources

Everything is read directly from `/proc` and `/sys` on the shell side; no
privileged helper is involved.

| Metric | Source | Notes |
|---|---|---|
| CPU | `/proc/stat` | Aggregate `cpu` line for the badge; per-process `utime + stime` from `/proc/<pid>/stat` |
| Memory | `/proc/meminfo` | Used prefers `MemAvailable`; fallback is the `htop` formula |
| Per-process RSS | `/proc/<pid>/statm` | Resident pages × system page size |
| Disk activity | `/proc/diskstats` | Summed over the disks with a `device` in `/sys/block`; what is stacked on them (LUKS, LVM, RAID) is not counted twice |
| Volumes | `/proc/self/mountinfo`, `statvfs`, UDisks | See "Volumes" below |
| What takes a volume's space | A walk of its directories (`statx`) | See "What takes the space" below |
| GPU | `/sys/class/drm/card*/device/*` | Vendor-dependent, see below |

## Battery

The battery card is the exception to the `/proc` rule: it reads the system
UPower daemon over D-Bus (`upower` package, `power_management/`). It shows the
battery powering the machine, and is omitted without one: its charge, what it
is doing (the time left or until full, charging, fully charged) and the power
it gives or takes. What UPower does not know yet is left out.

UPower reports the same `Type` (`battery`) for the system battery and for a
peripheral whose driver it cannot classify, so the discriminator is the
`PowerSupply` flag: only the device powering the machine has it set. With
several such batteries, the card shows UPower's composite `DisplayDevice`.

### Power profile

Under the charge, the card has the active power profile's name and a button
per profile the daemon offers; nothing without a daemon, or with a single
profile. The Power and Idle settings have the same choice (`idle.powerProfile`)
on every machine, with or without a battery, and say when there is no daemon.

The profiles are those of power-profiles-daemon, or a service with its
interface (tuned-ppd), under `org.freedesktop.UPower.PowerProfiles` or else its
former name, `net.hadess.PowerProfiles`. The daemon owns the choice, which is
not written to Veshell's settings: both places follow a change made elsewhere.
Activating a profile releases what applications asked for, and may ask for
authorization; one that is refused leaves the active profile, and says so.

A line says why the performance profile is held back (on a lap, too hot), or
which application asked for the active one.

### Peripherals

Every other battery belongs to a device of the [Devices](devices.md) card. It
can only show what UPower exposes, which in turn is what the kernel (or BlueZ)
reports. A peripheral whose kernel driver reports no battery (some wireless
receivers do not implement the Logitech DJ/HID++ interface) has nothing to
read; this is a kernel limitation, not the card's.

## Sampling lifecycle

The cards answer "was there a spike just now, or is this climbing?", so the
history has to be recent and continuous. The aggregate samplers therefore run
for the whole session.

- **Aggregate samplers are keep-alive and primed.** `CpuStatsState`,
  `MemoryStatsState` and `GpuStatsState` take their readings of `/proc/stat`,
  `/proc/meminfo` and the GPU sysfs from startup (`main.dart` primes them), so
  the graph is already populated the first time the overview opens.
- **Full rate on screen, idle rate otherwise.** Readings are taken every
  500 ms while a monitoring card is mounted (`monitoringSection` watches
  `monitoringOnScreenProvider`; the overview unmounts its content when it
  closes) and every 2 s otherwise. Coming on screen takes a reading at once,
  unless the last one is under 500 ms old: rates computed over a few
  milliseconds (the CPU load counts 10 ms ticks) would chart as 0 or 100 %.
  A reading carries the number of 500 ms slots it covers, and the charts
  append it once per slot, so their time axis stays exact: what happened
  while the overview was closed shows at 2 s resolution.
- **Aggregate readings are taken off the UI isolate.** One background isolate
  (`sampling/provider/machine_sampler.dart`) reads those files with blocking
  calls and posts one `MachineSample` per tick, which the three providers
  consume. An asynchronous `dart:io` read costs several round trips (open,
  length, reads, close), each waking the UI isolate and an IO thread: reading
  a dozen files that way every tick kept an idle desktop waking over a hundred
  times per second. A `/proc` or `/sys` file is generated by the kernel without
  disk I/O, so blocking on it is cheap off the UI isolate. On Intel the sampler
  also walks the GPU clients' `fdinfo`: their engine times, when they report
  any, replace the frequency proxy as the card's load.
- **Per-process samplers are bounded by the card.** The `/proc/<pid>` walk is
  the expensive part (hundreds of files); those providers are auto-disposed and
  run only while their card is expanded.
- **Graphs are ring buffers.** The CPU, memory and GPU charts keep the newest
  120 slots — a minute at 500 ms. A sampler appends through `add()`, so
  the chart always ends at *now* and a recent spike or a rising curve is visible
  the moment the overview opens.
- **Graphs step by default.** With `theme.optimizedOverview` on (the default),
  every new sample moves the chart window in one step, from the first sample:
  while the buffer fills and when it first overflows too. Off, the window
  slides by one sample over the 500 ms interval instead; since the slide lasts
  until the next sample arrives, the shell then renders at 60 fps for as long
  as the panel is visible. Either way the chart repaints inside its own
  `RepaintBoundary`.
- **Volumes are polled slower.** `Volumes` reads the mounts and their space
  every 5 s while the panel is open, and as soon as UDisks says that something
  changed. `statvfs` runs on an isolate of its own: a filesystem may not answer
  at once. The last reading lives in the keep-alive `VolumesCache`, so a
  reopened card shows it on the first frame while the next one runs.

The per-process samplers and the volumes use the poller
(`sampling/proc_files.dart`) on the UI isolate. It samples once immediately, so
a freshly opened card is populated before the first interval elapses, then
schedules the
next tick only after the current sample completes — a slow scan never overlaps
the following one, and a transient read failure is logged and skipped instead
of killing the loop. Sampling stops for good once the returned cancel callback
runs, which the providers wire to `ref.onDispose`.

Per-process lists are sampled only while their card is expanded; the aggregate
badge and chart keep refreshing while collapsed.

## Per-process semantics

- **CPU** is the process's share of *whole-machine* CPU, matching the badge:
  `Δ(utime + stime) / Δ(total CPU ticks)`, so all processes together stay under
  100 % and a process pegged on every core approaches it.
- **Memory** is resident set size as a fraction of `MemTotal`. Pages shared
  between processes count for each of them, so the percentages may add up to
  more than 100 %; the list is a ranking, not a partition.

`/proc/<pid>/stat` is parsed by locating the fields after the *last* `)` of the
parenthesised command name, which may itself contain spaces and parentheses;
splitting the whole line by whitespace would shift `utime`/`stime`.

The lists drop kernel threads (no executable behind `/proc/<pid>/exe`) and rows
below 0.01 %, which keeps them focused on applications. Kernel threads can
still consume CPU, so a softirq or workqueue bottleneck is not visible in the
list; the aggregate trend is.

## Volumes

Under its chart (reads filled, writes as a line, 1 MiB/s floor), the disks card
lists volumes: the filesystems the user can keep files on, neither disks nor
partitions. A filesystem mounted several times (bind mounts, btrfs subvolumes)
or spread over several devices is one volume, at its shortest mount path.
The system's (`/`) comes first, then the other mounted ones by path, then
those that are not, dimmed.

Left out: what UDisks hints to ignore (EFI, recovery), `/boot` and `/efi`,
loop devices (images, snaps), network and virtual filesystems, and locked
encrypted partitions, which need a passphrase.

A volume is named after its label, else where it is mounted (but under
`/run/media` and `/media`), else its drive's model; `/` is the system. Its
tooltip has the mount path, the drive, the filesystem and the device.

The space reads "X free of Y", free being what a user may write. The bar is as
full as `df` says, of what a user may use (without what is reserved for root),
amber from 85 % and red from 95 %.

A tap opens a mounted volume on what takes its space, and its folder button
shows it in the overview's Files. The other actions go through UDisks, which
may ask for authorization:

| Volume | Action |
| --- | --- |
| Not mounted | Mount |
| On a removable drive | Eject: everything on the drive is unmounted, its unlocked encrypted partitions locked, then its medium ejected, or the drive turned off |
| Mounted under `/run/media` or `/media` | Unmount |

Nothing on the drive the system runs from can be ejected. A failure is named
under the row until the next request. Without UDisks, only what is mounted
shows, without actions. An instance isolated by the [probe](veshell_probe.md)
reads them but may not act.

### What takes the space

A mounted volume opens, as a card over its row, on what takes its space, the
greediest first, each item over its share of what is listed.

Rather than the top directories, the list has the items that tell where the
space goes (`model/usage_summary.dart`). A big item takes at least 1 % of what
is listed. From the top:

- a directory is replaced by its big items when they make up 75 % of it or
  more, and so on; under that, its space is spread over many small ones, and
  the directory is the row;
- several rows of a directory are grouped as it, unless it takes more than half
  of what is listed. In a directory's own list, they are grouped by its root
  folders, even when one has a single row.

What remains of a replaced directory is a "Rest of" row when it is big too, and
otherwise goes to "Smaller items": everything counts, once. An item's path
shows under its name.

A directory opens on the same list for itself, or on its plain contents when
it has no big items. "Rest of" opens on what that rest is made of. A directory
can be shown in the Files; a file is shown in the Files where it is.

Opening measures the volume, unless it was in the last 10 minutes; Measure
again does it anyway. Reading a whole disk may take minutes, so:

- the first measure fills the list as it goes; a later one replaces the
  previous list once complete;
- it goes on when the card or the overview closes, and its result is kept for
  the session;
- unmounting or ejecting the volume from the card stops it first, as a
  directory being read keeps the volume busy.

The walk (`reader/usage_scan.dart`) runs on an isolate of its own. Like `du`,
it counts allocated blocks, a file with several names once, follows no symbolic
link and stays on the filesystem; mount points are told from
`/proc/self/mountinfo`, as asking a network mount what it is may block. What
is mounted twice is counted once, while the other mounted subvolumes of a btrfs
volume are counted with it. Those that are not mounted (snapshots) are not.

What takes less than 1/10000 of the used space (and than 1 MiB) is not listed,
but added up as "Smaller items". Once the measure is complete, what the
filesystem uses beyond what was measured shows as "Not accessible": mostly what
the user may not read, but also deleted files still open, snapshots, and the
filesystem's own structures.

## Adding a metric

A new metric is a `cpu_monitoring/`-shaped folder plus a card contributed to
`monitoringSection` in `widget/monitoring_panel.dart`. Reuse
`sampling/proc_files.dart` (`startPolling`, `readProcFile`, `listProcessIds`)
and the pure parsers in `sampling/proc_parsing.dart`, and build the card from
the shared `MonitoringCard` / `MonitoringChart` / `ProcessMetricList`. A card
whose hardware is absent should be omitted from the section entirely, the way
the battery card is gated on `systemBatteryProvider`.

### GPU

`reader/gpu_device.dart` detects the card and picks a vendor reader; the card
is omitted when no supported GPU is found, like the battery card. Each sample
reads what the vendor exposes:

| Vendor | Source | Notes |
|---|---|---|
| AMD (amdgpu) | `device/gpu_busy_percent`, `mem_info_vram_*`, `mem_info_gtt_*`, hwmon | True utilisation, VRAM and GTT |
| Intel (i915/xe) | `gt*_freq_mhz` / `device/tile0/gt0/freq0/*`, hwmon | No root-free busy counter: the load is the RPS frequency relative to min/max, a **proxy**, not engine utilisation. No dedicated VRAM |
| NVIDIA | NVML (`libnvidia-ml`) | Utilisation, VRAM, temperature, power and clocks; a missing library or symbol means no card |

`reader/gpu_parsing.dart` holds the vendor-neutral unit conversions and
`reader/intel.dart` the frequency proxy; both are unit-tested. `reader/nvidia.dart`
binds the NVML subset through `dart:ffi` and is the only native binding.

The choice of card mirrors the compositor's own in `drm_backend.rs`: an explicit
`DRM_DEVICE` override wins (a `cardN` or `renderDN` path), otherwise the boot
VGA (`device/boot_vga`), otherwise the lowest-numbered card. For NVIDIA, NVML
device `0` is used (multi-NVIDIA selection is not yet wired). The selected
card's PCI address then filters per-process clients, so another GPU's clients
are never attributed to it.

The GPU chart overlays device load and VRAM usage on the same `0..100` axis and
over the same window (load as the filled area, VRAM as the stroked line). There
is no legend; instead the VRAM value in the expanded details is drawn in the
line's color. The VRAM series and row are omitted for cards without dedicated
memory (Intel), so only the load line remains. `MonitoringChart` takes a list of
`MonitoringSeries`, so the CPU and memory cards keep their single filled line
and only the GPU card can draw a second.

Expanding the card lists the processes using the GPU (`reader/process_gpu.dart`):
`/proc/<pid>/fd` is scanned for descriptors pointing at `/dev/dri/` before
their `fdinfo` is read, and fds sharing a `drm-client-id` are counted once. The
per-process figure is the change in total `drm-engine-*` nanoseconds over the
interval, so a process using several engines at once can exceed 100%. The
`drm-memory-*` regions are parsed but only the device totals are displayed.

Not yet covered:

- **Per-process GPU memory** is parsed from `fdinfo` but not yet shown; the
  card lists engine usage only.
- Intel load is a frequency proxy — a softirq or blitter-only workload may not
  move it.
- Multi-NVIDIA selection; NVML device `0` is hard-coded.

## Testing

The parsers, the percentage math, the history ring buffer and the poller are
covered by unit tests (`test/monitoring_proc_test.dart`,
`test/monitoring_chart_test.dart`, `test/monitoring_sampling_test.dart`) with
`/proc` fixtures, so no live system state is needed.
