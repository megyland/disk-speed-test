# Disk Speed Test

A remake of the classic disk speed test, written in [Blood](https://blood-lang.org).

    ./bundle.sh      # builds "build/Disk Speed Test.app"
    blood test

On Linux (Wayland or X11, with a Vulkan driver):

    ./linux/bundle.sh                       # builds build/disk-speed-test-linux-<arch>.tar.gz
    BLOOD_CC="$PWD/linux/cc" blood test

`.github/workflows/build.yml` lists what that needs, and builds it on every push. It builds the Mac app
only when started by hand or for a version tag, because Mac minutes cost more. Folder and save
pickers come from `zenity` or `kdialog`. There is no HDR on Linux, and pieces of anything that breaks
stay inside the window.

On Windows 10 or 11, in PowerShell 7:

    ./windows/bundle.ps1                    # builds build/disk-speed-test-windows-x86_64.zip
    . ./windows/setup.ps1; blood test

That needs Blood, LLVM 19 or later, the Visual Studio C++ tools with any Windows SDK, and
`cargo install naga-cli --version 23.0.0 --locked`, which turns the WGSL shaders into HLSL. The first run
also downloads an older SDK from nuget.org into `windows/gen`; `windows/setup.ps1` says why. It uses HDR when
the display has it on. The program is not signed, so Windows asks before the first run.
Click the drive's name to pick another drive.

Space starts and stops, Cmd+1 to 3 pick a table, Cmd+, opens settings, Cmd+S saves a picture (Ctrl on Linux and Windows).

| File | What it does |
|---|---|
| `engine.blood` | Uncached writes and reads, on their own thread |
| `formats.blood` | Codec data rates behind both tables, and the dial scale |
| `stage.blood` | Needle springs, glow and table cascade, stepped on every display refresh |
| `stage.m`, `stage.metal` | The HDR layer that draws them on a Mac |
| `linux/stage.c`, `stage.wgsl` | The same picture on Linux, drawn under Blood's text |
| `windows/stage.c`, `windows/stage.wgsl` | The Linux shaders on Windows, in HDR, and its uncached files |
| `stage.h` | What they share |
| `tables.blood` | The Everyday and Drive tables |
| `main.blood` | Window, text, settings |
| `show.blood`, `show.metal`, `show.wgsl` | Nothing to see here |
| `icon.m`, `icon.sh` | Redraws `AppIcon.icns` from the same dial shader |

Codec rates are estimates: Blackmagic RAW at 5:1, ProRes 422 HQ at Apple's published target rate,
H.265 at 200 Mb/s for UHD60.

Everyday compares with typical large-file speeds: 520/550 MB/s for a SATA SSD, 180 MB/s for a hard drive.
Copy times assume the measured speed holds; run a 50 GB test to see whether it does.
"Cached: speeds may be too high" means the drive's file system would not let the test skip the cache in memory.
Random figures are one access at a time (queue depth 1), so they are lower than the numbers on a box.
