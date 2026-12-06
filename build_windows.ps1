#Requires -Version 5.1
<#
.SYNOPSIS
    Baut ein eigenständiges Windows-Installationspaket (Setup.exe + Portable.zip)
    für Arena DJ Soundboard – inklusive nativer Windows-System-Tray-App,
    eingebettetem Python 3.12, NumPy und FFmpeg/FFprobe/FFplay (win64).
.EXAMPLE
    .\build_windows.ps1 -Version 1.0.0
#>
param(
    [string]$Version = "1.0.0",
    [string]$PythonVersion = "3.12.10",
    [switch]$SkipVerify
)

$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$RepoRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $RepoRoot

$DistDir  = Join-Path $RepoRoot "dist"
$CacheDir = Join-Path $RepoRoot ".build_cache\win64"
$TempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("arena_dj_win_build_" + [Guid]::NewGuid().ToString("N").Substring(0, 8))
$StageDir = Join-Path $TempRoot "ArenaDJSoundboard"

New-Item -ItemType Directory -Force -Path $DistDir, $CacheDir, $StageDir | Out-Null

function Invoke-DownloadCached {
    param(
        [string[]]$Urls,
        [string]$OutFile,
        [string]$Label
    )
    if (Test-Path $OutFile) {
        Write-Host "   (Cache) $Label"
        return
    }
    $tmp = "$OutFile.part"
    foreach ($url in $Urls) {
        try {
            Write-Host "   Lade $Label herunter ($url) ..."
            Invoke-WebRequest -Uri $url -OutFile $tmp -UseBasicParsing -MaximumRedirection 10
            if ((Test-Path $tmp) -and ((Get-Item $tmp).Length -gt 102400)) {
                Move-Item -Force $tmp $OutFile
                return
            }
        } catch {
            Write-Warning "Download von $url fehlgeschlagen: $($_.Exception.Message)"
            Remove-Item -Force -ErrorAction SilentlyContinue $tmp
        }
    }
    throw "Konnte $Label von keiner Quelle herunterladen."
}

function New-MultiResIcoFromPng {
    param(
        [string]$PngPath,
        [string]$IcoPath
    )
    Add-Type -AssemblyName System.Drawing
    $sizes = @(16, 24, 32, 48, 64, 128, 256)
    $src = [System.Drawing.Image]::FromFile($PngPath)
    try {
        $pngBytesList = New-Object System.Collections.Generic.List[byte[]]
        foreach ($sz in $sizes) {
            $bmp = New-Object System.Drawing.Bitmap($sz, $sz, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
            $g = [System.Drawing.Graphics]::FromImage($bmp)
            try {
                $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
                $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality
                $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
                $g.Clear([System.Drawing.Color]::Transparent)
                $g.DrawImage($src, 0, 0, $sz, $sz)
            } finally {
                $g.Dispose()
            }
            $ms = New-Object System.IO.MemoryStream
            $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
            $pngBytesList.Add($ms.ToArray())
            $ms.Dispose()
            $bmp.Dispose()
        }

        $fs = [System.IO.File]::Open($IcoPath, [System.IO.FileMode]::Create)
        $bw = New-Object System.IO.BinaryWriter($fs)
        try {
            $bw.Write([UInt16]0)                    # reserved
            $bw.Write([UInt16]1)                    # type = ICO
            $bw.Write([UInt16]$sizes.Count)         # image count

            $offset = [UInt32](6 + 16 * $sizes.Count)
            for ($i = 0; $i -lt $sizes.Count; $i++) {
                $sz = $sizes[$i]
                $bytes = $pngBytesList[$i]
                $dim = if ($sz -ge 256) { [byte]0 } else { [byte]$sz }
                $bw.Write($dim)                     # width
                $bw.Write($dim)                     # height
                $bw.Write([byte]0)                  # color count
                $bw.Write([byte]0)                  # reserved
                $bw.Write([UInt16]1)                # planes
                $bw.Write([UInt16]32)               # bpp
                $bw.Write([UInt32]$bytes.Length)    # image size
                $bw.Write([UInt32]$offset)          # offset
                $offset += [UInt32]$bytes.Length
            }
            foreach ($bytes in $pngBytesList) {
                $bw.Write($bytes)
            }
        } finally {
            $bw.Dispose()
            $fs.Dispose()
        }
    } finally {
        $src.Dispose()
    }
}

try {
    Write-Host "Baue Arena DJ Soundboard v$Version (win64) als Standalone-Paket ..."

    # 1. Verzeichnisstruktur anlegen
    $AppDir    = Join-Path $StageDir "app"
    $BinDir    = Join-Path $StageDir "bin"
    $PythonDir = Join-Path $StageDir "python"
    $SiteDir   = Join-Path $PythonDir "Lib\site-packages"
    New-Item -ItemType Directory -Force -Path $AppDir, (Join-Path $AppDir "static"), $BinDir, $PythonDir, $SiteDir | Out-Null

    # 2. Hochauflösendes Windows-Icon (.ico) aus static/icon-512.png erzeugen
    Write-Host "Erzeuge Windows AppIcon.ico ..."
    $IcoPath = Join-Path $TempRoot "AppIcon.ico"
    New-MultiResIcoFromPng -PngPath (Join-Path $RepoRoot "static\icon-512.png") -IcoPath $IcoPath

    # 3. Native Windows-System-Tray-App mit .NET Framework csc.exe kompilieren
    Write-Host "Kompiliere native Windows-System-Tray-App (ArenaDJSoundboard.exe) ..."
    $CscPath = Join-Path $env:WINDIR "Microsoft.NET\Framework64\v4.0.30319\csc.exe"
    if (-not (Test-Path $CscPath)) {
        throw "Konnte csc.exe nicht finden unter $CscPath"
    }
    $LauncherSrc = Join-Path $RepoRoot "packaging\windows\ArenaDJSoundboardLauncher.cs"
    $LauncherExe = Join-Path $StageDir "ArenaDJSoundboard.exe"
    & $CscPath /nologo /target:winexe /optimize+ /platform:x64 `
        /r:System.dll /r:System.Drawing.dll /r:System.Windows.Forms.dll `
        "/win32icon:$IcoPath" `
        "/out:$LauncherExe" `
        "$LauncherSrc"
    if ($LASTEXITCODE -ne 0) {
        throw "csc.exe fehlgeschlagen mit Exit-Code $LASTEXITCODE"
    }

    # 4. Arena DJ Soundboard Programmdateien kopieren (ohne data/, ohne MP3s!)
    Write-Host "Kopiere Arena DJ Soundboard Programmdateien ..."
    foreach ($f in @("server.py", "server_audio.py", "qr_svg.py", "README.md")) {
        Copy-Item -Force (Join-Path $RepoRoot $f) (Join-Path $AppDir $f)
    }
    Copy-Item -Recurse -Force (Join-Path $RepoRoot "static\*") (Join-Path $AppDir "static")

    # BUILD_INFO.json für integrierten GitHub-Updater erzeugen
    $buildInfo = [ordered]@{
        version = $Version
        branch  = "main"
        commit  = ""
        short   = $Version
        subject = "Arena DJ Soundboard v$Version"
        date    = ""
    }
    try {
        $gitOut = (& git log -1 --format="%H|%h|%s|%ci" HEAD 2>$null)
        if ($LASTEXITCODE -eq 0 -and $gitOut -and $gitOut.Contains("|")) {
            $parts = $gitOut.Trim().Split("|", 4)
            $buildInfo.commit  = $parts[0]
            $buildInfo.short   = $parts[1]
            $buildInfo.subject = $parts[2]
            $buildInfo.date    = $parts[3].Substring(0, [Math]::Min(16, $parts[3].Length))
        }
    } catch {}
    $buildInfoJson = $buildInfo | ConvertTo-Json -Depth 4
    [System.IO.File]::WriteAllText((Join-Path $AppDir "BUILD_INFO.json"), $buildInfoJson, (New-Object System.Text.UTF8Encoding($false)))

    # 5. Eigenständiges Python Embeddable (win64) herunterladen & entpacken
    Write-Host "Bündele eigenständiges Python $PythonVersion (win64) ..."
    $PyZip = Join-Path $CacheDir "python-$PythonVersion-embed-amd64.zip"
    Invoke-DownloadCached `
        -Urls @("https://www.python.org/ftp/python/$PythonVersion/python-$PythonVersion-embed-amd64.zip") `
        -OutFile $PyZip `
        -Label "Python $PythonVersion Embeddable (win64)"
    Expand-Archive -Path $PyZip -DestinationPath $PythonDir -Force

    # python312._pth anpassen, damit Lib\site-packages geladen wird
    $PyMajorMinor = ($PythonVersion.Split(".")[0..1] -join "")
    $PthFile = Join-Path $PythonDir "python$PyMajorMinor._pth"
    $PthContent = @(
        "python$PyMajorMinor.zip"
        "."
        "Lib\site-packages"
        "import site"
    ) -join "`r`n"
    [System.IO.File]::WriteAllText($PthFile, $PthContent + "`r`n", (New-Object System.Text.UTF8Encoding($false)))

    # 6. NumPy (win_amd64 Wheel für Python 3.12) in Lib\site-packages installieren
    Write-Host "Installiere NumPy (win_amd64) in eingebettetes Python ..."
    $HostPython = (Get-Command python -ErrorAction SilentlyContinue)
    if (-not $HostPython) {
        $HostPython = (Get-Command py -ErrorAction SilentlyContinue)
    }
    if (-not $HostPython) {
        throw "Host-Python (mit pip) wird zum Auflösen des NumPy-Wheels benötigt."
    }
    $PyMajorMinorDot = ($PythonVersion.Split(".")[0..1] -join ".")
    & $HostPython.Source -m pip install `
        --only-binary=:all: `
        --platform win_amd64 `
        --python-version $PyMajorMinorDot `
        --implementation cp `
        --target $SiteDir `
        --no-deps `
        --no-compile `
        --quiet `
        numpy
    if ($LASTEXITCODE -ne 0) {
        throw "pip install numpy fehlgeschlagen (Exit-Code $LASTEXITCODE)"
    }
    # __pycache__ entfernen, um Paket schlank zu halten
    Get-ChildItem -Path $SiteDir -Recurse -Directory -Filter "__pycache__" -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force

    # 7. FFmpeg / FFprobe / FFplay (win64) herunterladen & bündeln
    Write-Host "Bündele FFmpeg, FFprobe & FFplay (win64) ..."
    $FfmpegZip = Join-Path $CacheDir "ffmpeg-release-essentials-win64.zip"
    Invoke-DownloadCached `
        -Urls @(
            "https://www.gyan.dev/ffmpeg/builds/ffmpeg-release-essentials.zip",
            "https://github.com/BtbN/FFmpeg-Builds/releases/download/latest/ffmpeg-master-latest-win64-gpl.zip"
        ) `
        -OutFile $FfmpegZip `
        -Label "FFmpeg Essentials (win64)"

    $FfmpegExtract = Join-Path $TempRoot "ffmpeg_extract"
    Expand-Archive -Path $FfmpegZip -DestinationPath $FfmpegExtract -Force
    foreach ($exeName in @("ffmpeg.exe", "ffprobe.exe", "ffplay.exe")) {
        $found = Get-ChildItem -Path $FfmpegExtract -Recurse -Filter $exeName | Select-Object -First 1
        if (-not $found) {
            throw "Konnte $exeName im FFmpeg-Archiv nicht finden."
        }
        Copy-Item -Force $found.FullName (Join-Path $BinDir $exeName)
        Get-ChildItem -Path $found.DirectoryName -Filter "*.dll" -ErrorAction SilentlyContinue | ForEach-Object {
            Copy-Item -Force $_.FullName (Join-Path $BinDir $_.Name)
        }
    }

    # 8. End-to-End Funktionstest des fertigen Standalone-Bundles
    if (-not $SkipVerify) {
        Write-Host "Prüfe eigenständiges Bundle (Python + NumPy + FFmpeg/FFplay + Server-Start) ..."
        $PyExe = Join-Path $PythonDir "python.exe"
        $TestData = Join-Path $TempRoot "test_data"
        New-Item -ItemType Directory -Force -Path $TestData | Out-Null

        $prevPath = $env:PATH
        $prevData = $env:ARENA_DJ_DATA_DIR
        $prevPort = $env:PORT
        $prevUtf8 = $env:PYTHONUTF8
        try {
            $env:PATH = "$BinDir;$env:WINDIR\System32;$env:WINDIR"
            $env:ARENA_DJ_DATA_DIR = $TestData
            $env:PORT = "18091"
            $env:PYTHONUTF8 = "1"

            & $PyExe -c "import sys, numpy, sqlite3, ssl, shutil; print('  Python:', sys.version.split()[0], '| NumPy:', numpy.__version__, '| SQLite:', sqlite3.sqlite_version); assert shutil.which('ffmpeg') and shutil.which('ffprobe') and shutil.which('ffplay')"
            if ($LASTEXITCODE -ne 0) { throw "Python/NumPy/FFmpeg Selbsttest fehlgeschlagen." }

            & (Join-Path $BinDir "ffmpeg.exe") -version | Select-Object -First 1
            & (Join-Path $BinDir "ffplay.exe") -version | Select-Object -First 1

            $srvLog = Join-Path $TestData "srv.log"
            $srvErr = Join-Path $TestData "srv.err.log"
            $srvProc = Start-Process -FilePath $PyExe -ArgumentList "`"$(Join-Path $AppDir 'server.py')`"" -NoNewWindow -PassThru -RedirectStandardOutput $srvLog -RedirectStandardError $srvErr
            try {
                $ready = $false
                for ($i = 0; $i -lt 60; $i++) {
                    if ($srvProc.HasExited) { break }
                    try {
                        $resp = Invoke-RestMethod -Uri "http://127.0.0.1:18091/api/state" -TimeoutSec 2
                        if ($resp.player_status.audio_available -eq $true -and $resp.system_version.git_available -eq $true) {
                            Write-Host "  /api/state OK | audio_available: True | Demo-Tracks: $($resp.tracks.Count)"
                            $ready = $true
                            break
                        }
                    } catch {}
                    Start-Sleep -Milliseconds 150
                }
                if (-not $ready) {
                    if (Test-Path $srvLog) { Get-Content $srvLog | Write-Host }
                    if (Test-Path $srvErr) { Get-Content $srvErr | Write-Host }
                    throw "Server-Selbsttest auf Port 18091 fehlgeschlagen."
                }
                Invoke-RestMethod -Method Post -Uri "http://127.0.0.1:18091/api/system/shutdown" -TimeoutSec 3 | Out-Null
                if (-not $srvProc.WaitForExit(5000)) {
                    Stop-Process -Id $srvProc.Id -Force -ErrorAction SilentlyContinue
                }
                Write-Host "  Sauberes Herunterfahren OK."
            } finally {
                if ($srvProc -and -not $srvProc.HasExited) {
                    Stop-Process -Id $srvProc.Id -Force -ErrorAction SilentlyContinue
                }
            }
        } finally {
            $env:PATH = $prevPath
            $env:ARENA_DJ_DATA_DIR = $prevData
            $env:PORT = $prevPort
            $env:PYTHONUTF8 = $prevUtf8
        }
    }

    # 9. Portable ZIP erzeugen
    $PortableZip = Join-Path $DistDir "Arena-DJ-Soundboard-$Version-win64-Portable.zip"
    if (Test-Path $PortableZip) { Remove-Item -Force $PortableZip }
    Write-Host "Erzeuge Portable ZIP ($PortableZip) ..."
    Compress-Archive -Path "$StageDir\*" -DestinationPath $PortableZip -CompressionLevel Optimal

    # 10. Inno Setup Installer (.exe) erzeugen
    $IsccCandidates = @(
        (Get-Command ISCC.exe -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source -ErrorAction SilentlyContinue),
        "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe",
        "$env:ProgramFiles\Inno Setup 6\ISCC.exe",
        "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe"
    ) | Where-Object { $_ -and (Test-Path $_) }
    $IsccPath = $IsccCandidates | Select-Object -First 1

    if ($IsccPath) {
        Write-Host "Erzeuge Windows-Installer (.exe) mit Inno Setup ($IsccPath) ..."
        $IssFile = Join-Path $RepoRoot "packaging\windows\installer.iss"
        & $IsccPath `
            "/DAppVersion=$Version" `
            "/DStageDir=$StageDir" `
            "/DOutputDir=$DistDir" `
            "/DIconFile=$IcoPath" `
            "$IssFile"
        if ($LASTEXITCODE -ne 0) {
            throw "Inno Setup (ISCC.exe) fehlgeschlagen mit Exit-Code $LASTEXITCODE"
        }
        $SetupExe = Join-Path $DistDir "Arena-DJ-Soundboard-$Version-win64-Setup.exe"
        $SetupSize = [Math]::Round((Get-Item $SetupExe).Length / 1MB, 1)
        Write-Host "Erfolgreich erstellt: $SetupExe ($SetupSize MB)"
    } else {
        Write-Warning "Inno Setup 6 (ISCC.exe) nicht gefunden – es wurde nur das Portable-ZIP erstellt."
    }

    $ZipSize = [Math]::Round((Get-Item $PortableZip).Length / 1MB, 1)
    Write-Host "Erfolgreich erstellt: $PortableZip ($ZipSize MB)"
} finally {
    Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $TempRoot
}
