#requires -Version 5.1
<#
.SYNOPSIS
    Автотестирование C#-проекта с HTML-отчётом корпоративного формата.
.EXAMPLE
    .\Run-Tests.ps1 -ProjectPath "C:\src\MyApp" -Configuration Release
#>

param(
    [string]$ProjectPath = (Get-Location).Path,
    [string]$Configuration = "Debug",
    [string]$OutputDir = (Join-Path (Get-Location).Path "TestReports"),
    [string]$ExtraArgs = "",
    [int]$BuildTimeoutSec = 600,
    [int]$TestTimeoutSec = 1800
)

$ErrorActionPreference = "Stop"
$stamp       = Get-Date -Format "yyyy-MM-dd_HH-mm-ss"
$reportPath  = Join-Path $OutputDir ("report_" + $stamp + ".html")
$summaryPath = Join-Path $OutputDir ("summary_" + $stamp + ".json")
$historyFile = Join-Path $OutputDir "history.json"
$trxDir      = Join-Path $OutputDir ("trx_" + $stamp)
$exitCode    = 0

function Write-Step($msg, $color = "Cyan") {
    Write-Host ("[" + (Get-Date -Format "HH:mm:ss") + "] " + $msg) -ForegroundColor $color
}

function Invoke-Logged {
    param([string]$FilePath, [string]$Arguments, [string]$LogFile, [string]$WorkDir = $ProjectPath)
    return Start-Process -FilePath $FilePath -ArgumentList $Arguments -WorkingDirectory $WorkDir `
        -NoNewWindow -PassThru -RedirectStandardOutput $LogFile -RedirectStandardError ($LogFile + ".err")
}

function Get-LogText($LogFile) {
    $out = Get-Content $LogFile -Raw -ErrorAction SilentlyContinue
    if (-not $out) { $out = Get-Content ($LogFile + ".err") -Raw -ErrorAction SilentlyContinue }
    return [string]$out
}

function Find-Target {
    param([string]$Root)
    $sln = Get-ChildItem -Path $Root -Filter *.sln -File -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($sln) { return $sln.FullName }
    $csproj = Get-ChildItem -Path $Root -Filter *.csproj -File -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($csproj) { return $csproj.FullName }
    return $null
}

function Parse-Trx {
    param([string]$TrxFile)
    try {
        [xml]$xml = Get-Content $TrxFile -Raw
        $c = $xml.TestRun.ResultSummary.Counters
        return [PSCustomObject]@{
            Total   = [int]$c.total
            Passed  = [int]$c.passed
            Failed  = [int]([int]$c.failed + [int]$c.aborted)
            Skipped = [int]([int]$c.skipped + [int]$c.notExecuted)
            File    = (Split-Path $TrxFile -Leaf)
        }
    } catch { return $null }
}

function Get-FailedTests {
    param([string]$TrxFile)
    $failed = @()
    try {
        Add-Type -AssemblyName System.Web | Out-Null
        [xml]$xml = Get-Content $TrxFile -Raw
        foreach ($ut in $xml.TestRun.Results.UnitTestResult) {
            if ($ut.outcome -eq "Failed") {
                $msg = ""
                if ($ut.Output -and $ut.Output.ErrorInfo -and $ut.Output.ErrorInfo.Message) {
                    $msg = [System.Web.HttpUtility]::HtmlEncode(($ut.Output.ErrorInfo.Message | Out-String).Trim())
                    if ($msg.Length -gt 4000) { $msg = $msg.Substring(0, 4000) + "`n... (обрезано)" }
                }
                $failed += [PSCustomObject]@{ Name = $ut.testName; Message = $msg; Duration = $ut.duration }
            }
        }
    } catch {}
    return $failed
}

function Get-EnvRows {
    param([string]$Root, [string]$ToolVersion)
    $rows = @()
    $rows += "Операционная система|" + [System.Environment]::OSVersion.VersionString
    $rows += "Хост|" + $env:COMPUTERNAME
    $rows += "Пользователь|" + $env:USERNAME
    if ($ToolVersion) { $rows += ".NET SDK|" + $ToolVersion }
    try {
        $branch = (git -C $Root rev-parse --abbrev-ref HEAD 2>$null)
        $hash   = (git -C $Root rev-parse --short HEAD 2>$null)
        if ($LASTEXITCODE -eq 0 -and $branch) { $rows += "Git|$branch @ $hash" }
    } catch {}
    # Переменные CI (Azure DevOps / Jenkins / TeamCity), если запущено там
    if ($env:BUILD_SOURCEBRANCH)      { $rows += "CI ветка|" + $env:BUILD_SOURCEBRANCH }
    if ($env:BUILD_BUILDNUMBER)       { $rows += "CI сборка|" + $env:BUILD_BUILDNUMBER }
    if ($env:GIT_BRANCH)              { $rows += "CI ветка (Jenkins)|" + $env:GIT_BRANCH }
    if ($env:BUILD_NUMBER)            { $rows += "CI сборка (Jenkins)|" + $env:BUILD_NUMBER }
    return $rows
}

function New-HtmlReport {
    param(
        [string]$Path, [string]$Tool, [string]$OverallStatus, [string]$BuildStatus,
        [hashtable]$Totals, [System.Collections.ArrayList]$FailedList,
        [System.Collections.ArrayList]$RunResults, [string]$Duration,
        [string[]]$EnvRows, [string]$BuildLog, [string[]]$Artifacts, [string]$HistoryFile
    )
    Add-Type -AssemblyName System.Web | Out-Null

    # --- история запусков ---
    $history = @()
    if ($HistoryFile -and (Test-Path $HistoryFile)) {
        try { $history = @(Get-Content $HistoryFile -Raw | ConvertFrom-Json) } catch { $history = @() }
    }
    $current = [PSCustomObject]@{
        date = (Get-Date -Format "yyyy-MM-dd HH:mm:ss"); status = $OverallStatus
        total = $Totals.total; passed = $Totals.passed; failed = $Totals.failed
        skipped = $Totals.skipped; duration = $Duration
    }

    # --- процент прохождения и кольцевая диаграмма ---
    $passPct = if ($Totals.total -gt 0) { [Math]::Round($Totals.passed * 100.0 / $Totals.total, 1) } else { 0 }
    $seg = @()
    $acc = 0
    foreach ($pair in @(@("#28a745", $Totals.passed), @("#dc3545", $Totals.failed), @("#adb5bd", $Totals.skipped))) {
        $v = if ($Totals.total -gt 0) { [Math]::Round($pair[1] * 100.0 / $Totals.total) } else { 0 }
        $end = [Math]::Min($acc + $v, 100)
        if ($end -gt $acc) { $seg += "$($pair[0]) $acc% $end%" }
        $acc = $end
    }
    if ($acc -lt 100 -and $seg.Count -gt 0) { $seg[$seg.Count - 1] = ($seg[$seg.Count - 1] -replace " \d+%$", " 100%") }
    $donut = if ($seg.Count -gt 0) { "conic-gradient(" + ($seg -join ",") + ")" } else { "conic-gradient(#e9ecef 0 100%)" }

    # --- история: таблица последних запусков ---
    $histRows = ""
    $histHtml = ""
    $prev = @($history | Select-Object -Last 9)
    foreach ($h in (@($current) + $prev)) {
        $cls = switch -Wildcard ($h.status) { "SUCCESS*" { "success" } "PARTIAL" { "warn" } default { "failed" } }
        $histRows += "<tr><td>$($h.date)</td><td><span class='dot $cls'></span>$($h.status)</td><td>$($h.total)</td><td>$($h.passed)</td><td>$($h.failed)</td><td>$($h.skipped)</td><td>$($h.duration)</td></tr>`n"
    }
    if ($histRows) { $histHtml = "<h2>История запусков</h2><table><tr><th>Дата</th><th>Статус</th><th>Всего</th><th>Passed</th><th>Failed</th><th>Skipped</th><th>Время</th></tr>$histRows</table>" }

    # --- таблица по раннерам ---
    $runsRows = ""
    foreach ($r in $RunResults) {
        $runsRows += "<tr><td>$($r.File)</td><td>$($r.Total)</td><td class='ok'>$($r.Passed)</td><td class='bad'>$($r.Failed)</td><td class='sk'>$($r.Skipped)</td></tr>`n"
    }
    $runsHtml = if ($RunResults.Count -gt 0) {
        "<h2>Результаты по раннерам</h2><table><tr><th>Файл</th><th>Всего</th><th>Passed</th><th>Failed</th><th>Skipped</th></tr>$runsRows</table>"
    } else { "" }

    # --- проваленные тесты ---
    $failedHtml = ""
    if ($FailedList.Count -gt 0) {
        $cards = ""
        foreach ($f in $FailedList) {
            $dur = ""
            if ($f.PSObject.Properties["Duration"] -and $f.Duration) { $dur = " · $([double]$f.Duration)s" }
            $cards += "<details class='fail-card'><summary><span class='dot failed'></span>$([System.Web.HttpUtility]::HtmlEncode([string]$f.Name))$dur</summary><pre>$($f.Message)</pre></details>`n"
        }
        $failedHtml = "<h2>Проваленные тесты ($($FailedList.Count))</h2>$cards"
    } elseif ($OverallStatus -eq "SUCCESS") {
        $failedHtml = "<h2>Проваленные тесты</h2><p>Все тесты прошли успешно.</p>"
    }

    # --- environment и артефакты ---
    $envRows = ""
    foreach ($e in $EnvRows) {
        $k, $v = $e -split "\|", 2
        $envRows += "<tr><td class='env-key'>$([System.Web.HttpUtility]::HtmlEncode($k))</td><td>$([System.Web.HttpUtility]::HtmlEncode($v))</td></tr>`n"
    }
    $envHtml = "<h2>Environment</h2><table class='env'>$envRows</table>"

    $artHtml = ""
    if ($Artifacts) {
        $items = ($Artifacts | ForEach-Object { "<li><code>$([System.Web.HttpUtility]::HtmlEncode($_))</code></li>" }) -join ""
        $artHtml = "<h2>Артефакты</h2><ul class='arts'>$items</ul>"
    }

    $buildHtml = if ($BuildStatus -ne "SUCCESS") {
        "<h2>Лог сборки</h2><pre class='log'>$( [System.Web.HttpUtility]::HtmlEncode($BuildLog) )</pre>"
    } else { "" }

    $badgeClass = switch -Wildcard ($OverallStatus) { "SUCCESS*" { "success" } "PARTIAL" { "warn" } default { "failed" } }

    $html = @"
<!DOCTYPE html><html lang="ru"><head><meta charset="utf-8">
<title>$Tool — отчёт тестов — $OverallStatus</title>
<style>
*{box-sizing:border-box}
body{font-family:'Segoe UI',Roboto,Arial,sans-serif;margin:0;background:#f0f2f5;color:#24292f}
.container{max-width:1150px;margin:0 auto;padding:24px}
header{background:#1f2937;color:#fff;padding:20px 28px;border-radius:10px;display:flex;justify-content:space-between;align-items:center;flex-wrap:wrap;gap:10px}
header h1{font-size:20px;margin:0;font-weight:600}
header .meta{font-size:12px;color:#9ca3af;text-align:right}
.badge{display:inline-block;padding:6px 20px;border-radius:20px;color:#fff;font-weight:700;font-size:13px;letter-spacing:.5px}
.badge-success{background:#22c55e}.badge-failed{background:#ef4444}.badge-warn{background:#f59e0b;color:#111}
.tiles{display:flex;gap:14px;margin:18px 0;flex-wrap:wrap}
.tile{flex:1;min-width:150px;background:#fff;border-radius:10px;padding:16px 20px;box-shadow:0 1px 3px rgba(0,0,0,.08);text-align:center}
.tile .num{font-size:30px;font-weight:700}
.tile .lbl{font-size:12px;color:#6b7280;text-transform:uppercase;letter-spacing:.5px}
.tile.pass .num{color:#22c55e}.tile.fail .num{color:#ef4444}.tile.sk .num{color:#9ca3af}
.donut-wrap{display:flex;gap:24px;background:#fff;border-radius:10px;padding:20px;box-shadow:0 1px 3px rgba(0,0,0,.08);align-items:center;margin:18px 0}
.donut{width:120px;height:120px;border-radius:50%;position:relative;flex-shrink:0}
.donut::after{content:'';position:absolute;inset:18px;background:#fff;border-radius:50%}
.donut .pct{position:absolute;inset:0;display:flex;align-items:center;justify-content:center;font-weight:700;font-size:20px;z-index:1}
.legend{font-size:13px;line-height:1.9}
.legend .dot{margin-right:8px}
.dot{display:inline-block;width:10px;height:10px;border-radius:50%;margin-right:4px}
.dot.success{background:#22c55e}.dot.failed{background:#ef4444}.dot.warn{background:#f59e0b}.dot.sk{background:#adb5bd}
table{border-collapse:collapse;width:100%;background:#fff;margin:12px 0;border-radius:10px;overflow:hidden;box-shadow:0 1px 3px rgba(0,0,0,.08)}
th,td{padding:9px 14px;border-bottom:1px solid #e5e7eb;text-align:left;font-size:13px}
th{background:#374151;color:#fff;font-weight:600}
tr:hover td{background:#f9fafb}
.ok{color:#22c55e;font-weight:600}.bad{color:#ef4444;font-weight:600}.sk{color:#9ca3af}
details.fail-card{background:#fff;border-radius:8px;margin:8px 0;box-shadow:0 1px 3px rgba(0,0,0,.08)}
details.fail-card summary{padding:11px 16px;cursor:pointer;font-size:14px;font-weight:600;list-style:none}
details.fail-card summary::-webkit-details-marker{display:none}
details.fail-card pre{margin:0;padding:4px 16px 14px;font-size:12px;background:#111827;color:#fca5a5;border-radius:0 0 8px 8px;overflow:auto;max-height:400px;white-space:pre-wrap}
h2{font-size:16px;margin:26px 0 8px;border-bottom:2px solid #e5e7eb;padding-bottom:6px}
pre.log{background:#111827;color:#d1d5db;padding:16px;border-radius:8px;overflow:auto;font-size:12px;max-height:450px;white-space:pre-wrap}
table.env td.env-key{font-weight:600;width:220px;color:#374151;background:#f9fafb}
ul.arts{font-size:13px}
footer{margin-top:30px;color:#9ca3af;font-size:12px;text-align:center}
</style></head><body><div class="container">
<header>
  <h1>$Tool — отчёт автотестирования <span class="badge badge-$badgeClass">$OverallStatus</span></h1>
  <div class="meta">Запуск: $(Get-Date -Format "yyyy-MM-dd HH:mm:ss")<br>Длительность: $Duration</div>
</header>
<div class="tiles">
  <div class="tile"><div class="num">$($Totals.total)</div><div class="lbl">Всего</div></div>
  <div class="tile pass"><div class="num">$($Totals.passed)</div><div class="lbl">Passed</div></div>
  <div class="tile fail"><div class="num">$($Totals.failed)</div><div class="lbl">Failed</div></div>
  <div class="tile sk"><div class="num">$($Totals.skipped)</div><div class="lbl">Skipped</div></div>
  <div class="tile"><div class="num">$passPct%</div><div class="lbl">Pass rate</div></div>
</div>
<div class="donut-wrap">
  <div class="donut" style="background:$donut"><div class="pct">$passPct%</div></div>
  <div class="legend">
    <div><span class="dot success"></span>Passed — $($Totals.passed)</div>
    <div><span class="dot failed"></span>Failed — $($Totals.failed)</div>
    <div><span class="dot sk"></span>Skipped — $($Totals.skipped)</div>
    <div><span class="dot warn"></span>Статус сборки — $BuildStatus</div>
  </div>
</div>
$runsHtml $failedHtml $envHtml $artHtml $histHtml $buildHtml
<footer>Сгенерировано Run-Tests.ps1 · $(Get-Date -Format "yyyy-MM-dd HH:mm:ss")</footer>
</div></body></html>
"@
    [System.IO.File]::WriteAllText($Path, $html, [System.Text.Encoding]::UTF8)

    # машиночитаемая сводка и история
    $current | ConvertTo-Json -Compress | Set-Content $Path.Replace("report_", "summary_").Replace(".html", ".json") -Encoding UTF8
    $history = @($history) + $current
    $history | ConvertTo-Json -Compress | Set-Content $HistoryFile -Encoding UTF8
}

# ---------- основной сценарий ----------

if (-not (Test-Path $ProjectPath)) { throw "Путь не найден: $ProjectPath" }
if (-not (Get-Command dotnet -ErrorAction SilentlyContinue)) { throw "dotnet не найден в PATH." }

$target = Find-Target -Root $ProjectPath
if (-not $target) { throw "Не найден .sln или .csproj в $ProjectPath" }
Write-Step "Цель сборки: $target"

New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null
New-Item -ItemType Directory -Force -Path $trxDir | Out-Null

$dotnetVer = (dotnet --version 2>$null)
$envRows   = Get-EnvRows -Root $ProjectPath -ToolVersion $dotnetVer

$buildStatus = "SKIPPED"; $buildLog = ""
$totals      = @{ total = 0; passed = 0; failed = 0; skipped = 0 }
$failedList  = New-Object System.Collections.ArrayList
$runResults  = New-Object System.Collections.ArrayList
$artifacts   = @()
$sw          = [System.Diagnostics.Stopwatch]::StartNew()

try {
    Write-Step "Restore и сборка..."
    $buildLogFile = Join-Path $OutputDir "build_$stamp.log"
    $artifacts += $buildLogFile
    $p = Invoke-Logged -FilePath "dotnet" -Arguments "build `"$target`" -c $Configuration --nologo" -LogFile $buildLogFile
    if (-not $p.WaitFor($BuildTimeoutSec * 1000)) {
        try { $p.Kill() } catch {}
        throw "Сборка превысила таймаут $BuildTimeoutSec сек."
    }
    if ($p.ExitCode -ne 0) {
        $buildStatus = "FAILED"
        $buildLog = Get-LogText $buildLogFile
        throw "Сборка завершилась с ошибкой (код $($p.ExitCode))."
    }
    $buildStatus = "SUCCESS"
    Write-Step "Сборка успешна." "Green"

    Write-Step "Запуск тестов..."
    $testLogFile = Join-Path $OutputDir "test_$stamp.log"
    $artifacts += $testLogFile
    $argsVstest = "test `"$target`" -c $Configuration --no-build --nologo --logger `"trx;LogFileName=results.trx`" --results-directory `"$trxDir`""
    if ($ExtraArgs) { $argsVstest += " " + $ExtraArgs }

    $p = Invoke-Logged -FilePath "dotnet" -Arguments $argsVstest -LogFile $testLogFile
    if (-not $p.WaitFor($TestTimeoutSec * 1000)) {
        try { $p.Kill() } catch {}
        Write-Step "Тесты превысили таймаут — собираю результат по имеющимся файлам." "Yellow"
    }

    $foundTrx = @(Get-ChildItem -Path $trxDir -Filter *.trx -ErrorAction SilentlyContinue)
    if ($foundTrx.Count -eq 0 -and $p.HasExited -and $p.ExitCode -ne 0) {
        Write-Step "TRX не создан, повтор без VSTest-логгера (режим MTP)..." "Yellow"
        $argsPlain = "test `"$target`" -c $Configuration --no-build --nologo"
        if ($ExtraArgs) { $argsPlain += " " + $ExtraArgs }
        $p = Invoke-Logged -FilePath "dotnet" -Arguments $argsPlain -LogFile ($testLogFile + ".retry")
        $p.WaitFor($TestTimeoutSec * 1000) | Out-Null
        $foundTrx = @(Get-ChildItem -Path (Split-Path $target -Parent) -Filter *.trx -Recurse -ErrorAction SilentlyContinue |
                      Where-Object { $_.LastWriteTime -gt (Get-Date).AddMinutes(-30) })
    }
    $artifacts += @($foundTrx | ForEach-Object { $_.FullName })

    $testOutput = Get-LogText ($testLogFile + ".retry")
    if (-not $testOutput) { $testOutput = Get-LogText $testLogFile }
    if ($testOutput) { Write-Host $testOutput }

    if ($foundTrx.Count -gt 0) {
        foreach ($trx in $foundTrx) {
            $s = Parse-Trx -TrxFile $trx.FullName
            if ($s) {
                $totals.total   += $s.Total
                $totals.passed  += $s.Passed
                $totals.failed  += $s.Failed
                $totals.skipped += $s.Skipped
                [void]$runResults.Add($s)
                foreach ($f in (Get-FailedTests -TrxFile $trx.FullName)) { [void]$failedList.Add($f) }
            }
        }
    } elseif ($testOutput) {
        [void]$failedList.Add([PSCustomObject]@{
            Name = "(запуск тестов)"
            Message = [System.Web.HttpUtility]::HtmlEncode($testOutput.Substring(0, [Math]::Min(3000, $testOutput.Length)))
        })
    }

    if ($totals.failed -gt 0 -or $totals.total -eq 0) { $exitCode = 1 }

} catch {
    Write-Step ("ОШИБКА: " + $_.Exception.Message) "Red"
    $exitCode = 1
} finally {
    $sw.Stop()
    $duration = ("{0:hh\:mm\:ss}" -f $sw.Elapsed)

    $overall = if ($buildStatus -eq "FAILED") { "BUILD FAILED" }
               elseif ($totals.failed -gt 0 -and $totals.passed -gt 0) { "PARTIAL" }
               elseif ($totals.failed -gt 0 -or $totals.total -eq 0) { "FAILED" }
               else { "SUCCESS" }

    New-HtmlReport -Path $reportPath -Tool "C# / dotnet" -OverallStatus $overall -BuildStatus $buildStatus `
        -Totals $totals -FailedList $failedList -RunResults $runResults -Duration $duration `
        -EnvRows $envRows -BuildLog ([string]$buildLog) -Artifacts $artifacts -HistoryFile $historyFile

    Write-Host ""
    Write-Step "Итог: $overall. Отчёт: $reportPath" $(if ($overall -eq "SUCCESS") { "Green" } else { "Red" })
}

exit $exitCode
