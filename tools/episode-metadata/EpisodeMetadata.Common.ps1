$headers = @{}
$apiKeyQuery = ''
if ($env:TMDB_ACCESS_TOKEN) { $headers.Authorization = "Bearer $env:TMDB_ACCESS_TOKEN" }
elseif ($env:TMDB_API_KEY) { $apiKeyQuery = "&api_key=$env:TMDB_API_KEY" }
else { throw 'No TMDb credential found. Set TMDB_API_KEY or TMDB_ACCESS_TOKEN in the environment first.' }

function Get-Tmdb([string] $Request) {
    try { Invoke-RestMethod -Uri "https://api.themoviedb.org/3${Request}?language=en-US$apiKeyQuery" -Headers $headers }
    catch { throw "TMDb request failed for ${Request}: $($_.Exception.Message)" }
}

function Get-LocalEpisode([IO.FileInfo] $File) {
    if ($File.BaseName -match '(?:^|[ ._-])S(\d+)E(\d+)[ ._-]+(.+)$') {
        [pscustomobject]@{
            Season  = [int]$Matches[1]
            Episode = [int]$Matches[2]
            Title   = $Matches[3].Replace('_', ' ').Trim()
        }
    }
}
