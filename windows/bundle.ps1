# Builds build/disk-speed-test-windows-x86_64.zip. Needs the tools listed in README.md.
. "$PSScriptRoot\setup.ps1"
Push-Location $root
try {
    $name = 'disk-speed-test-windows-x86_64'
    $exe = "$root\build\$name\Disk Speed Test.exe"
    New-Item -ItemType Directory -Force (Split-Path $exe) | Out-Null
    if (-not (Test-Path .blood)) { blood pkg fetch; if ($LASTEXITCODE) { throw 'blood pkg fetch failed' } }
    blood build -o $exe
    if ($LASTEXITCODE) { throw 'blood build failed' }

    # Blood's manifest has no place for an icon or for "no console window", so both go in afterwards.
    Add-Type -AssemblyName System.Drawing
    Add-Type -Namespace Win -Name Res -MemberDefinition @"
[DllImport("kernel32", CharSet = CharSet.Unicode, SetLastError = true)]
public static extern IntPtr BeginUpdateResource(string file, bool clear);
[DllImport("kernel32", CharSet = CharSet.Unicode, SetLastError = true)]
public static extern bool UpdateResource(IntPtr h, IntPtr type, IntPtr id, ushort lang, byte[] data, int size);
[DllImport("kernel32", SetLastError = true)]
public static extern bool EndUpdateResource(IntPtr h, bool discard);
"@
    $sizes = 256, 64, 48, 40, 32, 24, 20, 16
    $art = [Drawing.Image]::FromFile("$root\linux\icon.png")
    $group = [IO.BinaryWriter]::new([IO.MemoryStream]::new())
    foreach ($n in 0, 1, $sizes.Count) { $group.Write([uint16]$n) }
    $res = [Win.Res]::BeginUpdateResource($exe, $false)
    $ok = $true
    for ($i = 0; $i -lt $sizes.Count; $i++) {
        $small = [Drawing.Bitmap]::new($sizes[$i], $sizes[$i])
        $pen = [Drawing.Graphics]::FromImage($small)
        $pen.InterpolationMode = 'HighQualityBicubic'
        $pen.PixelOffsetMode = 'HighQuality'
        $pen.DrawImage($art, 0, 0, $sizes[$i], $sizes[$i])
        $png = [IO.MemoryStream]::new()
        $small.Save($png, [Drawing.Imaging.ImageFormat]::Png)
        $side = [byte]($sizes[$i] % 256)  # 0 means 256
        $group.Write([byte[]]($side, $side, 0, 0))
        $group.Write([uint16]1); $group.Write([uint16]32); $group.Write([uint32]$png.Length); $group.Write([uint16]($i + 1))
        $ok = $ok -and [Win.Res]::UpdateResource($res, 3, $i + 1, 0, $png.ToArray(), $png.Length)
    }
    $bytes = $group.BaseStream.ToArray()
    $ok = $ok -and [Win.Res]::UpdateResource($res, 14, 1, 0, $bytes, $bytes.Length)
    if (-not [Win.Res]::EndUpdateResource($res, $false) -or -not $ok) { throw 'could not add the icon' }
    editbin /nologo /SUBSYSTEM:WINDOWS $exe
    if ($LASTEXITCODE) { throw 'editbin failed' }

    Compress-Archive -Force "$root\build\$name" "$root\build\$name.zip"
    "$root\build\$name.zip"
} finally { Pop-Location }