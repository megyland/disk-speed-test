# Disk Speed Test

How fast is this drive, and what is that good for? A modern remake of the classic disk speed test for Mac,
Windows and Linux, written in [Blood](https://blood-lang.org).

<p align="center"><img src="docs/video.webp" width="640" alt="Two dials showing 5425 MB/s write and 4624 MB/s read, above a table of video formats the drive can keep up with"></p>

- **Honest numbers.** Reads and writes go straight to the drive, past the cache in memory, and the app says so when a drive won't allow that.
- **Alive.** Needles, glow and tables move at your display's own pace, and the accents go past white on an HDR screen (Mac and Windows).
- **Three views.** *Video* shows which formats the drive keeps up with, *Everyday* how long copies take, *Drive* how steady and how quick it is.
- **Easy on the drive.** Repeating stops by itself after 3 minutes, and the test file removes itself even after a crash, wherever the file system allows it.

| Everyday | Drive |
|---|---|
| <img src="docs/everyday.webp" alt="Copy times for this drive next to a SATA SSD and a hard drive"> | <img src="docs/drive.webp" alt="A graph of write and read speed across the test file, and random access figures"> |

## Get it

[Download the latest version](https://github.com/megyland/disk-speed-test/releases/latest) for Mac (Apple silicon),
Windows or Linux (Ubuntu 24.04, Debian 13 or newer). The page says how to open it the first time.

## Use it

Press the button, or Space, to start and stop. The gear holds the rest: folder, file size, repeat or once,
the dial's range and the accent color. On Windows, click the drive's name to pick another drive.

| Keys | |
|---|---|
| Space | Start and stop |
| Cmd+1, 2, 3 | Video, Everyday, Drive |
| Cmd+, | Settings |
| Cmd+S | Save a picture |

It is Ctrl instead of Cmd on Windows and Linux.

## Build it

All three need Blood 0.0.22. `.github/workflows/build.yml` lists every step, and runs them on each push. It
builds the Mac app only when started by hand or for a version tag, because Mac minutes cost more.

**Mac**

    ./bundle.sh      # builds "build/Disk Speed Test.app"
    blood test

**Windows 10 or 11**, in PowerShell 7

    ./windows/bundle.ps1                    # builds build/disk-speed-test-windows-x86_64.zip
    . ./windows/setup.ps1; blood test

That needs LLVM 19 or later, the Visual Studio C++ tools with any Windows SDK, and
`cargo install naga-cli --version 23.0.0 --locked`, which turns the WGSL shaders into HLSL. The first run
also downloads an older SDK from nuget.org into `windows/gen`; `windows/setup.ps1` says why. The program is
not signed, so Windows asks before the first run.

**Linux**, on Wayland or X11 with a Vulkan driver

    ./linux/bundle.sh                       # builds build/disk-speed-test-linux-<arch>.tar.gz
    BLOOD_CC="$PWD/linux/cc" blood test

Folder and save pickers come from `zenity` or `kdialog`. There is no HDR on Linux.

**A new release:** change `version` in `package.blood`, commit, then

    git tag v0.2.0 && git push origin main v0.2.0

GitHub builds and tests all three, and publishes them only if every one passes.

## What the numbers mean

- Codec rates are estimates: Blackmagic RAW at 5:1, ProRes 422 HQ at Apple's published target rate, H.265 at 200 Mb/s for UHD60.
- Everyday compares with typical large-file speeds: 520/550 MB/s for a SATA SSD, 180 MB/s for a hard drive.
- Copy times assume the measured speed holds. Many SSDs slow down once their fast cache is full; a 50 GB test shows whether yours does.
- Random figures are one access at a time (queue depth 1), so they are lower than the numbers on a box.
- "Cached: speeds may be too high" means the drive's file system would not let the test skip the cache in memory.

## What is where

| File | What it does |
|---|---|
| `main.blood` | Window, text, settings |
| `engine.blood` | Uncached writes and reads, on their own thread |
| `formats.blood` | Codec data rates behind the video tables, and the dial scale |
| `tables.blood` | The Everyday and Drive tables |
| `stage.blood` | Needle springs, glow and table cascade, stepped on every display refresh |
| `stage.m`, `stage.metal` | The HDR layer that draws them on a Mac |
| `linux/stage.c`, `stage.wgsl` | The same picture on Linux, drawn under Blood's text |
| `windows/stage.c`, `windows/stage.wgsl` | The Linux shaders on Windows, in HDR, and its uncached files |
| `stage.h` | What they share |
| `show.blood`, `show.metal`, `show.wgsl` | Nothing to see here |
| `icon.m`, `icon.sh` | Redraws `AppIcon.icns` from the same dial shader |
