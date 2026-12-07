<#
.SYNOPSIS
  Unpacks a password-protected report package (.rkenc) from Azure Rapportkit.
.DESCRIPTION
  Asks for the password, checks that the file is intact and unpacks the report in a folder next to the file.
  Works in both Windows PowerShell 5.1 and PowerShell 7. Nothing is sent anywhere.

  Governance Visualizer names its files after the policies, so a large environment gives paths longer than the 260
  characters Windows PowerShell 5.1 can unpack (PowerShell 7 can). Such a package is unpacked with tar.exe, which comes
  with Windows. If the unpacking still fails, the decrypted zip is kept next to the destination folder so that nothing
  has to be decrypted again.
.PARAMETER Path
  The encrypted file, for example rapportkit_00000000_2026-10.zip.rkenc.
.PARAMETER Destination
  Folder to unpack into. Default: a folder named after the file, next to the file.
.PARAMETER KeepZip
  Also keep the decrypted zip file.
.EXAMPLE
  .\Unprotect-Rapportkit.ps1 -Path C:\Temp\rapportkit_00000000_2026-10.zip.rkenc
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)][string]$Path,
    [string]$Destination,
    [System.Security.SecureString]$Password,
    [switch]$KeepZip
)
$ErrorActionPreference = 'Stop'
. (Join-Path (Split-Path -Parent $PSCommandPath) 'lib\Crypto.ps1')

# The longest path the zip would give under $Destination. Windows PowerShell 5.1 (.NET Framework) cannot create a file
# whose path is 260 characters or longer, or a folder of 248 or longer, unless long paths are turned on in Windows.
function Get-LongestZipPath([string]$Zip, [string]$Destination) {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $z = [System.IO.Compression.ZipFile]::OpenRead($Zip)
    try { $max = 0; foreach ($e in $z.Entries) { $max = [math]::Max($max, $e.FullName.Length) } }
    finally { $z.Dispose() }
    $Destination.TrimEnd('\').Length + 1 + $max
}

# Unpacks $Zip into $Destination. Expand-Archive when it can; tar.exe (bsdtar, in Windows 10 1803 and later) when the
# paths are too long for Windows PowerShell 5.1, because Expand-Archive then fails halfway and removes what it unpacked.
function Expand-ResultZip([string]$Zip, [string]$Destination) {
    $tar = Join-Path $env:SystemRoot 'System32\tar.exe'
    $tooLong = $PSVersionTable.PSEdition -ne 'Core' -and (Get-LongestZipPath $Zip $Destination) -ge 248
    if ($tooLong -and (Test-Path -LiteralPath $tar)) {
        Write-Host 'The package has paths longer than Windows PowerShell 5.1 can unpack; unpacking with tar.exe.'
        $out = & $tar -xf $Zip -C $Destination 2>&1
        if ($LASTEXITCODE -ne 0) { throw "tar.exe could not unpack the package (exit code $LASTEXITCODE): $(($out | Select-Object -First 3) -join ' ')" }
        return
    }
    Expand-Archive -LiteralPath $Zip -DestinationPath $Destination -Force
}

try {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "Cannot find the file: $Path" }
    $Path = (Resolve-Path -LiteralPath $Path).Path
    $sha = Join-Path (Split-Path $Path -Parent) ((Split-Path $Path -Leaf) + '.sha256')
    if (Test-Path -LiteralPath $sha) {
        $expected = ((Get-Content -LiteralPath $sha -Raw).Trim() -split '\s+')[0]
        $actual = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
        if ($expected -ne $actual) { throw 'The checksum (SHA256) does not match the .sha256 file: the file has been modified or damaged in transfer.' }
        Write-Host 'The checksum matches.' -ForegroundColor Green
    }
    if (-not $Password) { $Password = Read-Host 'Password' -AsSecureString }
    if (-not $Destination) { $Destination = Join-Path (Split-Path $Path -Parent) ((Split-Path $Path -Leaf) -replace '\.zip\.rkenc$|\.rkenc$', '') }
    # Full path: the length check needs it, and tar.exe resolves a relative path against the process folder, not PowerShell's.
    $Destination = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Destination)
    if ((Test-Path -LiteralPath $Destination) -and (Get-ChildItem -LiteralPath $Destination -Force | Select-Object -First 1)) { throw "The destination folder already exists and is not empty: $Destination (choose another with -Destination)." }

    $zip = Join-Path ([System.IO.Path]::GetTempPath()) ('rapportkit-' + [guid]::NewGuid().ToString('N') + '.zip')
    $keptZip = $Destination.TrimEnd('\') + '.zip'
    try {
        Unprotect-RapportkitFile -Path $Path -Destination $zip -Password $Password
        try {
            New-Item -ItemType Directory -Force $Destination | Out-Null
            Expand-ResultZip $zip $Destination
        }
        catch {
            # The password was right and the file intact: keep the decrypted zip so that it can be unpacked another way.
            Copy-Item -LiteralPath $zip -Destination $keptZip -Force
            throw "The package was decrypted but could not be unpacked: $($_.Exception.Message) The decrypted zip is kept in $keptZip; unpack it with 7-Zip or with PowerShell 7 (pwsh)."
        }
        if ($KeepZip) { Copy-Item -LiteralPath $zip -Destination $keptZip -Force }
    }
    finally { Remove-Item -LiteralPath $zip -Force -ErrorAction SilentlyContinue }

    Write-Host "Unpacked in: $Destination" -ForegroundColor Green
    Write-Host 'Open rapport.html in the folder.'
}
catch {
    Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
