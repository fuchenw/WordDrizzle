param(
  [string]$Repo = "fuchenw/WordDrizzle",
  [string]$HeadBranch = "feat/worddrizzle-ios9-marathon",
  [string]$BaseBranch = "ipad-ios9",
  [int]$PollSeconds = 15,
  [switch]$Watch
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$BoardDir = Join-Path $RepoRoot "runtime\marathon_board"
$TicketsDir = Join-Path $BoardDir "tickets"
$StatusPath = Join-Path $BoardDir "STATUS.md"
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Ensure-BoardInitialized {
  if (-not (Test-Path $TicketsDir)) {
    $null = New-Item -ItemType Directory -Path $TicketsDir -Force
  }
  if (-not (Test-Path $StatusPath)) {
    Write-StatusFile -State "IDLE" -Reason "NONE" -Milestone "M1" -ActiveTicket "NONE" -LastCommentId "0"
  }
}

function Read-StatusMap {
  $map = @{}
  if (-not (Test-Path $StatusPath)) {
    return $map
  }
  $lines = [System.IO.File]::ReadAllLines($StatusPath, $Utf8NoBom)
  foreach ($line in $lines) {
    if ($line -match '^\s*([A-Z0-9_]+)\s*:\s*(.*)$') {
      $map[$Matches[1].Trim()] = $Matches[2].Trim()
    }
  }
  return $map
}

function Write-StatusFile {
  param(
    [string]$State,
    [string]$Reason,
    [string]$Milestone,
    [string]$ActiveTicket,
    [string]$LastCommentId
  )
  $now = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
  $lines = @(
    "STATE: $State",
    "REASON: $Reason",
    "TRACK: CLOUD_PR",
    "MILESTONE: $Milestone",
    "ACTIVE_TICKET: $ActiveTicket",
    "CODEX_BUDGET_LEFT: calls=0, tokens=0 (disabled)",
    "LAST_COMMENT_ID: $LastCommentId",
    "UPDATED_AT: $now"
  )
  [System.IO.File]::WriteAllLines($StatusPath, $lines, $Utf8NoBom)
}

function Get-GitHubToken {
  $psi = New-Object System.Diagnostics.ProcessStartInfo
  $psi.FileName = "git"
  $psi.Arguments = "credential fill"
  $psi.WorkingDirectory = $RepoRoot
  $psi.RedirectStandardInput = $true
  $psi.RedirectStandardOutput = $true
  $psi.RedirectStandardError = $true
  $psi.UseShellExecute = $false
  $psi.CreateNoWindow = $true

  $proc = [System.Diagnostics.Process]::Start($psi)
  $proc.StandardInput.Write("protocol=https`nhost=github.com`n`n")
  $proc.StandardInput.Close()
  $out = $proc.StandardOutput.ReadToEnd()
  $null = $proc.WaitForExit(10000)

  foreach ($line in ($out -split "`r?`n")) {
    if ($line -match '^password=(.+)$') {
      return $Matches[1].Trim()
    }
  }
  return $null
}

function Invoke-GitHubApi {
  param(
    [string]$Method,
    [string]$Path,
    [string]$Token,
    [object]$Body = $null
  )
  $uri = "https://api.github.com$Path"
  $headers = @{
    "User-Agent"    = "WordDrizzle-Marathon-Watcher"
    "Authorization" = "Bearer $Token"
    "Accept"        = "application/vnd.github+json"
  }
  if ($Method -eq "GET") {
    return Invoke-RestMethod -Method Get -Uri $uri -Headers $headers
  }
  $json = ($Body | ConvertTo-Json -Depth 6)
  $bytes = $Utf8NoBom.GetBytes($json)
  return Invoke-RestMethod -Method $Method -Uri $uri -Headers $headers -ContentType "application/json; charset=utf-8" -Body $bytes
}

function Find-ActivePr {
  param([string]$Token)
  $owner = ($Repo.Split('/')[0])
  $prs = @(Invoke-GitHubApi -Method "GET" -Path "/repos/$Repo/pulls?state=open&head=${owner}:${HeadBranch}&base=${BaseBranch}&per_page=5" -Token $Token)
  if ($prs.Count -gt 0) {
    return $prs[0]
  }
  $allOpen = @(Invoke-GitHubApi -Method "GET" -Path "/repos/$Repo/pulls?state=open&per_page=10" -Token $Token)
  foreach ($pr in $allOpen) {
    if ($pr.head.ref -eq $HeadBranch) {
      return $pr
    }
  }
  return $null
}

function Parse-TicketVerdict {
  param([string]$TicketRelPath)
  $fullPath = Join-Path $RepoRoot ($TicketRelPath -replace '/', '\')
  if (-not (Test-Path $fullPath)) {
    throw "Ticket file not found: $fullPath"
  }
  $content = [System.IO.File]::ReadAllText($fullPath, $Utf8NoBom)
  $marker = "## 2."
  $idx = $content.IndexOf($marker)
  if ($idx -lt 0) {
    return $null
  }
  $verdictSection = $content.Substring($idx)
  $decision = ""
  if ($verdictSection -match '(?m)^DECISION:\s*([A-Z_]+)\s*$') {
    $decision = $Matches[1].Trim()
  }
  $targetMilestone = ""
  if ($verdictSection -match '(?m)^TARGET_MILESTONE:\s*([A-Za-z0-9_-]+)\s*$') {
    $targetMilestone = $Matches[1].Trim()
  }
  return @{
    Decision        = $decision
    TargetMilestone = $targetMilestone
    SectionText     = $verdictSection.Trim()
  }
}

function New-TicketFile {
  param(
    [string]$Milestone,
    [string]$Reason,
    [object]$Pr,
    [object]$Comment
  )
  $stamp = (Get-Date).ToString("yyyyMMdd_HHmm")
  $safeMilestone = ($Milestone -replace '[^A-Za-z0-9_-]', '')
  if (-not $safeMilestone) { $safeMilestone = "TASK" }
  $fileName = "${stamp}_${safeMilestone}_${Reason}.md"
  $relPath = "runtime/marathon_board/tickets/$fileName"
  $fullPath = Join-Path $TicketsDir $fileName
  $now = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
  $shortSha = $Pr.head.sha.Substring(0, [Math]::Min(7, $Pr.head.sha.Length))

  $titleLabel = [string]::Concat([char]0x7559, [char]0x8A00, [char]0x5361)
  $createdLabel = [string]::Concat([char]0x521B, [char]0x5EFA, [char]0x65F6, [char]0x95F4)
  $trackLabel = [string]::Concat([char]0x5F53, [char]0x524D, [char]0x8F68, [char]0x9053)
  $baseLabel = [string]::Concat([char]0x5206, [char]0x652F, [char]0x4E0E, [char]0x63D0, [char]0x4EA4)
  $sec1Label = [string]::Concat("## 1. ", [char]0x7CFB, [char]0x7EDF, [char]0x73B0, [char]0x573A, [char]0x6458, [char]0x8981)
  $sec2Label = [string]::Concat("## 2. Gemini ", [char]0x88C1, [char]0x51B3)
  $hintText = [string]::Concat(
    [char]0x8BF7, [char]0x4E3B, [char]0x7B56, [char]0x5212, [char]0x5728, [char]0x6B64,
    [char]0x8FFD, [char]0x52A0, " DECISION (APPROVE_GATE / RESUME_CLOUD / STOP_FOR_OWNER) ",
    [char]0x4E0E, [char]0x5177, [char]0x4F53, [char]0x6307, [char]0x4EE4, [char]0x3002
  )

  $content = @(
    "# ${titleLabel}: $safeMilestone ($Reason)",
    "",
    "- **${createdLabel}**: $now",
    "- **${trackLabel}**: CLOUD_PR (PR #$($Pr.number))",
    "- **${baseLabel}**: ``$($Pr.head.ref)`` (``$shortSha``)",
    "- **PR URL**: $($Pr.html_url)",
    "- **Comment ID**: $($Comment.id)",
    "",
    "$sec1Label",
    "",
    $Comment.body,
    "",
    "---",
    "",
    "$sec2Label",
    "",
    "DECISION: ",
    "TARGET_MILESTONE: $safeMilestone",
    "",
    "### Verdict Notes",
    "- $hintText"
  )
  [System.IO.File]::WriteAllLines($fullPath, $content, $Utf8NoBom)
  return $relPath
}

function Enable-KeepAwake {
  $sig = @"
[DllImport("kernel32.dll", CharSet = CharSet.Auto, SetLastError = true)]
public static extern uint SetThreadExecutionState(uint esFlags);
"@
  try {
    $type = Add-Type -MemberDefinition $sig -Name "Win32Power" -Namespace "WordDrizzle" -PassThru -ErrorAction SilentlyContinue
    $null = $type::SetThreadExecutionState([uint32]2147483649)
  } catch {
    Write-Host "[watcher] Keep-awake registration skipped."
  }
}

function Sync-Once {
  $status = Read-StatusMap
  $state = if ($status.ContainsKey("STATE")) { $status["STATE"] } else { "IDLE" }
  $reason = if ($status.ContainsKey("REASON")) { $status["REASON"] } else { "NONE" }
  $milestone = if ($status.ContainsKey("MILESTONE")) { $status["MILESTONE"] } else { "M1" }
  $activeTicket = if ($status.ContainsKey("ACTIVE_TICKET")) { $status["ACTIVE_TICKET"] } else { "NONE" }
  $lastCommentId = if ($status.ContainsKey("LAST_COMMENT_ID")) { [int64]$status["LAST_COMMENT_ID"] } else { [int64]0 }

  $token = Get-GitHubToken
  if (-not $token) {
    Write-Host "[watcher] No GitHub token found in git credential manager."
    return
  }

  $pr = Find-ActivePr -Token $token
  if ($null -eq $pr) {
    Write-Host "[watcher] No open PR found for head=$HeadBranch (STATE=$state)."
    return
  }

  if ($state -eq "GEMINI_REPLIED" -and $activeTicket -and $activeTicket -ne "NONE") {
    $verdict = Parse-TicketVerdict -TicketRelPath $activeTicket
    if ($null -eq $verdict -or -not $verdict.Decision) {
      Write-Host "[watcher] GEMINI_REPLIED without DECISION in $activeTicket; waiting."
      return
    }
    $goudan = [string]::Concat("@", [char]0x72D7, [char]0x86CB)
    $handoffText = [string]::Concat([char]0x4EA4, [char]0x63A5, [char]0x653E, [char]0x884C)
    $stoppedTitle = [string]::Concat([char]0x5DF2, [char]0x505C, [char]0x5DE5, [char]0xFF0C, [char]0x7B49, [char]0x5F85, [char]0x4EBA, [char]0x5DE5, [char]0x786E, [char]0x8BA4)

    if ($verdict.Decision -eq "APPROVE_GATE" -or $verdict.Decision -eq "RESUME_CLOUD") {
      $commentBody = "$goudan $handoffText`n`n> Decision: ``$($verdict.Decision)`` (Ticket: ``$activeTicket``)`n`n$($verdict.SectionText)"
      $null = Invoke-GitHubApi -Method "POST" -Path "/repos/$Repo/issues/$($pr.number)/comments" -Token $token -Body @{ body = $commentBody }
      $nextMs = if ($verdict.TargetMilestone) { $verdict.TargetMilestone } else { $milestone }
      Write-StatusFile -State "RUNNING_CLOUD" -Reason "NONE" -Milestone $nextMs -ActiveTicket $activeTicket -LastCommentId "$lastCommentId"
      Write-Host "[watcher] Posted handoff to PR #$($pr.number) ($($verdict.Decision))."
      return
    }

    if ($verdict.Decision -eq "STOP_FOR_OWNER") {
      $warnBody = "> [!WARNING]`n> ### [GPT Dot / Gemini] $stoppedTitle`n> **Ticket**: ``$activeTicket```n`n$($verdict.SectionText)"
      $null = Invoke-GitHubApi -Method "POST" -Path "/repos/$Repo/issues/$($pr.number)/comments" -Token $token -Body @{ body = $warnBody }
      Write-StatusFile -State "STOPPED" -Reason "STOP_FOR_OWNER" -Milestone $milestone -ActiveTicket $activeTicket -LastCommentId "$lastCommentId"
      Write-Host "[watcher] Posted STOP_FOR_OWNER warning to PR #$($pr.number)."
      return
    }
  }

  $comments = @(Invoke-GitHubApi -Method "GET" -Path "/repos/$Repo/issues/$($pr.number)/comments?per_page=30" -Token $token)
  if ($comments.Count -eq 0) {
    Write-Host "[watcher] PR #$($pr.number) has no comments yet (STATE=$state)."
    return
  }

  $latest = $comments[$comments.Count - 1]
  $latestId = [int64]$latest.id
  if ($latestId -le $lastCommentId) {
    Write-Host "[watcher] PR #$($pr.number) up-to-date (last_comment=$latestId, STATE=$state)."
    return
  }

  $body = [string]$latest.body
  if ($body -match '<!--\s*GATE_GEMINI_PENDING:([A-Za-z0-9_-]+)\s*-->') {
    $gateId = $Matches[1]
    $ticketPath = New-TicketFile -Milestone $gateId -Reason "PLANNED_GATE" -Pr $pr -Comment $latest
    Write-StatusFile -State "WAITING_GEMINI" -Reason "PLANNED_GATE" -Milestone $gateId -ActiveTicket $ticketPath -LastCommentId "$latestId"
    Write-Host "[watcher] Created PLANNED_GATE ticket: $ticketPath"
    return
  }

  if ($body -match '<!--\s*GEMINI_RESCUE_NEEDED\s*-->') {
    $ticketPath = New-TicketFile -Milestone $milestone -Reason "CLOUD_STUCK" -Pr $pr -Comment $latest
    Write-StatusFile -State "WAITING_GEMINI" -Reason "CLOUD_STUCK" -Milestone $milestone -ActiveTicket $ticketPath -LastCommentId "$latestId"
    Write-Host "[watcher] Created CLOUD_STUCK rescue ticket: $ticketPath"
    return
  }

  if ($body -match '<!--\s*OWNER_GATE_REACHED\s*-->') {
    Write-StatusFile -State "STOPPED" -Reason "OWNER_GATE_REACHED" -Milestone "M6" -ActiveTicket "NONE" -LastCommentId "$latestId"
    Write-Host "[watcher] Reached OWNER_GATE_REACHED. STATE=STOPPED."
    return
  }

  $nextState = if ($state -eq "IDLE") { "RUNNING_CLOUD" } else { $state }
  Write-StatusFile -State $nextState -Reason $reason -Milestone $milestone -ActiveTicket $activeTicket -LastCommentId "$latestId"
  Write-Host "[watcher] Synced PR #$($pr.number) latest comment $latestId (STATE=$nextState)."
}

Ensure-BoardInitialized
if ($Watch) {
  Enable-KeepAwake
  Write-Host "[watcher] Watching $Repo (head=$HeadBranch -> base=$BaseBranch) every ${PollSeconds}s. Press Ctrl+C to stop."
  while ($true) {
    try {
      Sync-Once
    } catch {
      Write-Host "[watcher] Error: $($_.Exception.Message)"
    }
    Start-Sleep -Seconds $PollSeconds
  }
} else {
  Sync-Once
}
