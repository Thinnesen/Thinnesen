<#
  Renders assets/events.svg: your recent public GitHub activity, styled as
  `kubectl get events --watch`. Runs in the profile repo's GitHub Action (pwsh)
  and locally on Windows PowerShell 5.1 with -Sample.

  ./render-events.ps1 -User <github-user> [-Out assets/events.svg] [-Sample | -Placeholder]
#>
param(
  [string]$User = $env:GITHUB_REPOSITORY_OWNER,
  [string]$Out = 'assets/events.svg',
  [int]$MaxRows = 7,
  [switch]$Sample,
  [switch]$Placeholder
)
$ErrorActionPreference = 'Stop'

function ConvertTo-Xml([string]$s) {
  $s.Replace('&', '&amp;').Replace('<', '&lt;').Replace('>', '&gt;').Replace('"', '&quot;')
}
function Limit-Text([string]$s, [int]$n) {
  if ($s.Length -le $n) { return $s }
  return $s.Substring(0, $n - 1) + [char]0x2026
}
function Format-Age([datetime]$t) {
  $d = (Get-Date).ToUniversalTime() - $t.ToUniversalTime()
  if ($d.TotalMinutes -lt 60) { return '{0}m' -f [math]::Max(1, [int]$d.TotalMinutes) }
  if ($d.TotalHours -lt 24) { return '{0}h' -f [int]$d.TotalHours }
  return '{0}d' -f [int]$d.TotalDays
}

# ---- collect events ---------------------------------------------------------
# Note: the public events API trims payloads (push events carry no commit
# count, PR events may lack the title), so messages only use fields that are
# reliably present and fall back gracefully.
$rows = @()
if ($Placeholder) {
  $rows = @(@{ Age = (Get-Date).ToUniversalTime(); Type = 'Normal'; Reason = 'Pending'; Obj = 'events/github'; Msg = 'waiting for first sync' })
} elseif ($Sample) {
  $now = (Get-Date).ToUniversalTime()
  $rows = @(
    @{ Age = $now.AddMinutes(-14); Type = 'Normal';  Reason = 'Pushed';      Obj = 'repo/example-a';     Msg = '3 pushes to main' }
    @{ Age = $now.AddHours(-5);    Type = 'Normal';  Reason = 'Merged';      Obj = 'pr/example-a#42';    Msg = 'pull request #42' }
    @{ Age = $now.AddDays(-1);     Type = 'Normal';  Reason = 'Released';    Obj = 'release/example-b';  Msg = 'v0.4.0' }
    @{ Age = $now.AddDays(-2);     Type = 'Normal';  Reason = 'Created';     Obj = 'repo/example-b';     Msg = 'new repository' }
    @{ Age = $now.AddDays(-3);     Type = 'Warning'; Reason = 'IssueOpened'; Obj = 'issue/example-c#7';  Msg = 'issue #7' }
    @{ Age = $now.AddDays(-4);     Type = 'Normal';  Reason = 'Starred';     Obj = 'repo/org/example-d'; Msg = 'watching' }
  )
} else {
  if (-not $User) { throw 'Pass -User or set GITHUB_REPOSITORY_OWNER' }
  $headers = @{ 'User-Agent' = 'profile-events-renderer'; 'Accept' = 'application/vnd.github+json' }
  if ($env:GITHUB_TOKEN) { $headers['Authorization'] = "Bearer $($env:GITHUB_TOKEN)" }
  $resp = Invoke-RestMethod -Headers $headers -Uri "https://api.github.com/users/$User/events/public?per_page=100"
  $events = @($resp | ForEach-Object { $_ } | Sort-Object { [datetime]$_.created_at } -Descending)

  $pushes = @{}   # one row per repo+branch, counting pushes
  foreach ($e in $events) {
    $repo = $e.repo.name
    $short = if ($repo.StartsWith("$User/")) { $repo.Substring($User.Length + 1) } else { $repo }
    $r = $null
    switch ($e.type) {
      'PushEvent' {
        $branch = ($e.payload.ref -replace '^refs/heads/', '')
        $key = "$repo|$branch"
        if ($pushes.ContainsKey($key)) { $pushes[$key].N++ ; break }
        $r = @{ Type = 'Normal'; Reason = 'Pushed'; Obj = "repo/$short"; Branch = $branch; N = 1 }
        $pushes[$key] = $r
      }
      'PullRequestEvent' {
        $pr = $e.payload.pull_request
        $num = if ($e.payload.number) { $e.payload.number } else { $pr.number }
        $title = if ($pr.title) { $pr.title } else { "pull request #$num" }
        $reason = switch ($e.payload.action) {
          'opened' { 'PROpened' }
          'closed' { if ($pr.merged -or $pr.merged_at) { 'Merged' } else { $null } }
          default  { $null }
        }
        if ($reason) {
          # one row per repo+reason, counting PRs
          $key = "pr|$repo|$reason"
          if ($pushes.ContainsKey($key)) { $pushes[$key].N++ ; break }
          $r = @{ Type = 'Normal'; Reason = $reason; Obj = "pr/$short#$num"; Repo = $short; Msg = $title; N = 1 }
          $pushes[$key] = $r
        }
      }
      'ReleaseEvent' {
        if ($e.payload.action -eq 'published') {
          $tag = if ($e.payload.release.tag_name) { $e.payload.release.tag_name } else { 'new release' }
          $r = @{ Type = 'Normal'; Reason = 'Released'; Obj = "release/$short"; Msg = $tag }
        }
      }
      'CreateEvent' {
        if ($e.payload.ref_type -eq 'repository') { $r = @{ Type = 'Normal'; Reason = 'Created'; Obj = "repo/$short"; Msg = 'new repository' } }
        elseif ($e.payload.ref_type -eq 'tag') { $r = @{ Type = 'Normal'; Reason = 'Tagged'; Obj = "repo/$short"; Msg = $e.payload.ref } }
      }
      'IssuesEvent' {
        if ($e.payload.action -eq 'opened') {
          $num = $e.payload.issue.number
          $title = if ($e.payload.issue.title) { $e.payload.issue.title } else { "issue #$num" }
          $r = @{ Type = 'Warning'; Reason = 'IssueOpened'; Obj = "issue/$short#$num"; Msg = $title }
        }
      }
      'WatchEvent'  { $r = @{ Type = 'Normal'; Reason = 'Starred'; Obj = "repo/$repo"; Msg = 'watching' } }
      'ForkEvent'   { $r = @{ Type = 'Normal'; Reason = 'Forked';  Obj = "repo/$repo"; Msg = 'forked' } }
    }
    if ($r) { $r.Age = [datetime]$e.created_at; $rows += $r }
  }
  foreach ($r in $rows) {
    if ($r.Reason -eq 'Pushed') { $r.Msg = '{0} push{1} to {2}' -f $r.N, $(if ($r.N -eq 1) { '' } else { 'es' }), $r.Branch }
    elseif ($r.Repo -and $r.N -gt 1) {
      $r.Obj = "pr/$($r.Repo)"
      $r.Msg = '{0} pull requests {1}' -f $r.N, $(if ($r.Reason -eq 'Merged') { 'merged' } else { 'opened' })
    }
  }
  $rows = @($rows | Select-Object -First $MaxRows)
}
if (-not $rows.Count) {
  $rows = @(@{ Age = (Get-Date).ToUniversalTime(); Type = 'Normal'; Reason = 'Idle'; Obj = "user/$User"; Msg = 'no public events (yet)' })
}

# ---- render -----------------------------------------------------------------
$cmd = 'kubectl get events -n github.com --watch'
$charW = 9.1
$top = 96; $lineH = 28
$h = $top + 14 + ($rows.Count * $lineH) + 36
$typeDur = 1.6
$cols = @(20, 112, 202, 330, 620)

$sb = New-Object System.Text.StringBuilder
[void]$sb.AppendLine(@"
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1000 $h" width="1000" height="$h" role="img" aria-label="Recent public GitHub activity shown as Kubernetes events">
  <defs>
    <clipPath id="typed"><rect x="40" y="40" height="24" width="0">
      <animate attributeName="width" from="0" to="$([math]::Ceiling($cmd.Length * $charW) + 4)" begin="0.3s" dur="${typeDur}s" fill="freeze"/>
    </rect></clipPath>
    <style>
      .mono { font-family: ui-monospace, SFMono-Regular, Consolas, 'Liberation Mono', monospace; font-size: 15px; }
      .hd { fill: #5b6b82; } .v { fill: #c9d1d9; } .age { fill: #8b9bb0; }
      .Normal { fill: #7ee787; } .Warning { fill: #e3b341; } .reason { fill: #7aa2d6; } .msg { fill: #9aa7b8; }
      .cursor { animation: blink 1.1s steps(1) infinite; }
      @keyframes blink { 50% { opacity: 0; } }
    </style>
  </defs>
  <rect width="1000" height="$h" rx="14" fill="#0a0f1a" stroke="#263652"/>
  <circle cx="22" cy="20" r="5" fill="#ff5f56"/><circle cx="40" cy="20" r="5" fill="#ffbd2e"/><circle cx="58" cy="20" r="5" fill="#27c93f"/>
  <text x="980" y="25" text-anchor="end" class="mono hd" font-size="12">updated $((Get-Date).ToUniversalTime().ToString('yyyy-MM-dd HH:mm')) UTC</text>
  <g class="mono">
    <text x="20" y="58" fill="#7ee787">`$</text>
    <text x="40" y="58" class="v" clip-path="url(#typed)">$(ConvertTo-Xml $cmd)</text>
"@)

$t0 = 0.3 + $typeDur + 0.3
$hdrY = $top - 14
[void]$sb.AppendLine("    <g opacity=`"0`"><animate attributeName=`"opacity`" to=`"1`" begin=`"$($t0)s`" dur=`"0.15s`" fill=`"freeze`"/>")
$hdr = @('LAST SEEN', 'TYPE', 'REASON', 'OBJECT', 'MESSAGE')
for ($c = 0; $c -lt 5; $c++) { [void]$sb.AppendLine("      <text x=`"$($cols[$c])`" y=`"$hdrY`" class=`"hd`">$($hdr[$c])</text>") }
[void]$sb.AppendLine('    </g>')

for ($i = 0; $i -lt $rows.Count; $i++) {
  $r = $rows[$i]
  $y = $hdrY + ($i + 1) * $lineH
  $begin = [math]::Round($t0 + 0.35 + $i * 0.35, 2)
  [void]$sb.AppendLine("    <g opacity=`"0`"><animate attributeName=`"opacity`" to=`"1`" begin=`"$($begin)s`" dur=`"0.15s`" fill=`"freeze`"/>")
  [void]$sb.AppendLine("      <text x=`"$($cols[0])`" y=`"$y`" class=`"age`">$(Format-Age $r.Age)</text>")
  [void]$sb.AppendLine("      <text x=`"$($cols[1])`" y=`"$y`" class=`"$($r.Type)`">$($r.Type)</text>")
  [void]$sb.AppendLine("      <text x=`"$($cols[2])`" y=`"$y`" class=`"reason`">$(ConvertTo-Xml $r.Reason)</text>")
  [void]$sb.AppendLine("      <text x=`"$($cols[3])`" y=`"$y`" class=`"v`">$(ConvertTo-Xml (Limit-Text $r.Obj 30))</text>")
  [void]$sb.AppendLine("      <text x=`"$($cols[4])`" y=`"$y`" class=`"msg`">$(ConvertTo-Xml (Limit-Text $r.Msg 38))</text>")
  [void]$sb.AppendLine('    </g>')
}
$cy = $hdrY + ($rows.Count + 1) * $lineH - 10
[void]$sb.AppendLine("    <rect x=`"20`" y=`"$cy`" width=`"9`" height=`"3`" fill=`"#e6edf3`" class=`"cursor`"/>")
[void]$sb.AppendLine('  </g>')
[void]$sb.AppendLine('</svg>')

$dir = Split-Path -Parent $Out
if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir | Out-Null }
[IO.File]::WriteAllText($Out, $sb.ToString(), (New-Object System.Text.UTF8Encoding($false)))
Write-Host "Wrote $Out with $($rows.Count) events"