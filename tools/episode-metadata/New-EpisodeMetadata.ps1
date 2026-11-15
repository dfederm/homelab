<#
.SYNOPSIS
Creates Jellyfin episode NFOs and thumbnails from an episode mapping CSV.

.PARAMETER Path
The show folder.

.PARAMETER MappingPath
CSV created by New-EpisodeMapping.ps1.

.PARAMETER Apply
Write NFOs and thumbnails. Without this, only shows what would happen.

.PARAMETER Force
Replace existing NFOs and thumbnails instead of keeping them.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateScript({ Test-Path -LiteralPath $_ -PathType Container })]
    [string] $Path,

    [Parameter(Mandatory)]
    [ValidateScript({ Test-Path -LiteralPath $_ -PathType Leaf })]
    [string] $MappingPath,

    [switch] $Apply,

    [switch] $Force
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

. (Join-Path $PSScriptRoot 'EpisodeMetadata.Common.ps1')

function Format-Element([string] $Tag, $Value, [string] $Indent = '  ') {
    if ("$Value") { "$Indent<$Tag>$([Security.SecurityElement]::Escape("$Value"))</$Tag>" }
}

function Format-Actor($Person, [string] $Type) {
    '  <actor>'
    Format-Element name $Person.name '    '
    Format-Element role $Person.character '    '
    Format-Element type $Type '    '
    '  </actor>'
}

function Write-Sidecar([string] $FilePath, [byte[]] $Bytes) {
    $mode = if ($Force) { [IO.FileMode]::Create } else { [IO.FileMode]::CreateNew }
    $stream = [IO.File]::Open($FilePath, $mode, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try { $stream.Write($Bytes, 0, $Bytes.Length) }
    finally { $stream.Dispose() }
}

function New-Nfo($Local, $Episode, $Credits) {
    $directors = $Credits.crew | Where-Object job -eq 'Director' | ForEach-Object name | Select-Object -Unique
    $writers = $Credits.crew | Where-Object job -in 'Writer', 'Screenplay', 'Story' | ForEach-Object name | Select-Object -Unique
    $people = @(
        foreach ($name in $directors) { Format-Element director $name }
        foreach ($name in $writers) { Format-Element writer $name }
        foreach ($person in $Credits.cast | Where-Object name) { Format-Actor $person Actor }
        foreach ($person in $Credits.guest_stars | Where-Object name) { Format-Actor $person GuestStar }
    )

    $rating = if ($Episode.vote_count -gt 0) {
        '  <ratings>'
        '    <rating name="themoviedb" max="10" default="true">'
        Format-Element value $Episode.vote_average '      '
        Format-Element votes $Episode.vote_count '      '
        '    </rating>'
        '  </ratings>'
    }

    $lines = @(
        '<?xml version="1.0" encoding="utf-8" standalone="yes"?>'
        '<episodedetails>'
        Format-Element title $Local.Title
        Format-Element season $Local.Season
        Format-Element episode $Local.Episode
        Format-Element plot $Episode.overview
        Format-Element aired $Episode.air_date
        if ($Episode.runtime) { Format-Element runtime $Episode.runtime }
        $rating
        $people
        '</episodedetails>'
    )
    ($lines | Where-Object { $_ }) -join "`n"
}

$rows = @(Import-Csv -LiteralPath $MappingPath)
$seasonCache = @{}
$unresolved = 0
$root = [IO.Path]::GetFullPath((Resolve-Path -LiteralPath $Path).ProviderPath)
$comparison = if ([IO.Path]::DirectorySeparatorChar -eq '\') { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }

$episodes = @(
    foreach ($row in $rows) {
        $filePath = [IO.Path]::GetFullPath((Join-Path $root $row.FilePath))
        if (-not $filePath.StartsWith($root + [IO.Path]::DirectorySeparatorChar, $comparison)) {
            Write-Warning "$($row.FilePath): file path is outside the show folder"
            $unresolved++
            continue
        }
        if (-not (Test-Path -LiteralPath $filePath -PathType Leaf)) {
            Write-Warning "$($row.FilePath): file not found"
            $unresolved++
            continue
        }

        $file = Get-Item -LiteralPath $filePath
        $local = Get-LocalEpisode $file
        if (-not $local) {
            Write-Warning "$($row.FilePath): filename has no SxxEyy and title"
            $unresolved++
            continue
        }
        [pscustomobject]@{
            File = $file
            Season = $local.Season
            Episode = $local.Episode
            Title = $local.Title
            Mapping = $row
        }
    }
)
$duplicates = @(
    $episodes | Group-Object { "$($_.Season)/$($_.Episode)" } |
        Where-Object Count -gt 1 | ForEach-Object Name
)

foreach ($local in $episodes) {
    $row = $local.Mapping
    $file = $local.File
    if ("$($local.Season)/$($local.Episode)" -in $duplicates) {
        Write-Warning "$($row.FilePath): duplicate local episode number"
        $unresolved++
        continue
    }
    if (-not $row.TMDbSeriesId -or -not $row.TMDbSeason -or -not $row.TMDbEpisode) {
        Write-Warning "$($row.FilePath): no TMDb episode selected"
        $unresolved++
        continue
    }

    $key = "$($row.TMDbSeriesId)/$($row.TMDbSeason)"
    if (-not $seasonCache.ContainsKey($key)) {
        $seasonCache[$key] = Get-Tmdb "/tv/$($row.TMDbSeriesId)/season/$($row.TMDbSeason)"
    }
    $episode = $seasonCache[$key].episodes | Where-Object episode_number -eq $row.TMDbEpisode
    if (@($episode).Count -ne 1) {
        Write-Warning "$($row.FilePath): TMDb episode $($row.TMDbSeriesId)/$($row.TMDbSeason)/$($row.TMDbEpisode) is missing or ambiguous"
        $unresolved++
        continue
    }
    $episode = @($episode)[0]

    $folder = $file.DirectoryName
    $nfoPath = Join-Path $folder "$($file.BaseName).nfo"
    $thumbs = @(Get-ChildItem -LiteralPath $folder -Filter "$($file.BaseName)-thumb.*")
    $nfoStatus = if (-not (Test-Path -LiteralPath $nfoPath)) { 'create' } elseif ($Force) { 'replace' } else { 'exists, keeping' }
    $thumbStatus = if (-not $episode.still_path) { 'none on TMDb' }
        elseif (-not $thumbs) { 'create' }
        elseif ($Force) { 'replace' }
        else { 'exists, keeping' }
    "$($local.Title) -> TMDb $($row.TMDbSeriesId)/$($row.TMDbSeason)/$($row.TMDbEpisode): $($episode.name)"
    "  NFO: $nfoStatus; thumbnail: $thumbStatus"

    if ($nfoStatus -in 'create', 'replace') {
        $credits = Get-Tmdb "/tv/$($row.TMDbSeriesId)/season/$($row.TMDbSeason)/episode/$($row.TMDbEpisode)/credits"
        $nfo = New-Nfo $local $episode $credits
        Write-Verbose $nfo
        if ($Apply) { Write-Sidecar $nfoPath ([Text.Encoding]::UTF8.GetBytes($nfo)) }
    }

    if ($Apply -and $thumbStatus -in 'create', 'replace') {
        $tempPath = [IO.Path]::GetTempFileName()
        try {
            Invoke-WebRequest -Uri "https://image.tmdb.org/t/p/original$($episode.still_path)" -UseBasicParsing -OutFile $tempPath
            $thumbPath = Join-Path $folder ($file.BaseName + '-thumb' + [IO.Path]::GetExtension($episode.still_path))
            # Rewrite instead of moving: on Linux/macOS the temp file is owner-only (0600), and a move keeps that mode.
            Write-Sidecar $thumbPath ([IO.File]::ReadAllBytes($tempPath))
            # A replaced thumbnail with a different extension would otherwise compete with the new one.
            $thumbs | Where-Object FullName -ne $thumbPath | Remove-Item
        }
        finally { [IO.File]::Delete($tempPath) }
    }
}

"{0} {1} mapping rows; {2} unresolved." -f $(if ($Apply) { 'Applied' } else { 'Previewed' }), $rows.Count, $unresolved
if ($unresolved) { exit 1 }
