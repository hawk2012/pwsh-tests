#requires -Version 5.1
<#
.SYNOPSIS
    Автотестирование Java-проекта (Maven/Gradle) с HTML-отчётом корпоративного формата.
.EXAMPLE
    .\Run-Tests-Java.ps1 -ProjectPath "C:\src\my-java-app"
#>

param(
    [string]$ProjectPath = (Get-Location).Path,
    [string]$MavenOpts  = "",
    [string]$GradleOpts = "",
    [switch]$SkipBuild,
    [int]$BuildTimeoutSec = 900,
    [int]$TestTimeoutSec = 3600,
    [string]$OutputDir = (Join-Path (Get-Location).Path "TestReports")
)

$ErrorActionPreference = "Stop"
$stamp       = Get-Date -Format "yyyy-MM-dd_HH-mm-ss"
$reportPath  = Join-Path $OutputDir ("report_java_" + $stamp + ".html")
$historyFile = Join-Path $OutputDir "history_java.json"
$exitCode    = 0

function Write-Step($msg, $color = "Cyan") {
    Write-Host ("[" + (Get-Date -Format "HH:mm:ss") + "] " + $msg) -ForegroundColor $color
}

function Invoke-Logged {
    param([string]$FilePath, [string]$Arguments, [string]$LogFile, [string]$WorkDir)
    return Start-Process -FilePath $FilePath -ArgumentList $Arguments -WorkingDirectory $WorkDir `
        -NoNewWindow -PassThru -RedirectStandardOutput $LogFile -RedirectStandardError ($LogFile + ".err")
}

function Get-LogText($LogFile) {
    $out = Get-Content $LogFile -Raw -ErrorAction SilentlyContinue
    if (-not $out) { $out = Get-Content ($LogFile + ".err") -Raw -ErrorAction SilentlyContinue }
    return [string]$out
}

function Select-BuildTool {
    param([string]$Root)
    if (Test-Path (Join-Path $Root "pom.xml")) {
        $w = Join-Path $Root "mvnw.cmd"
        if (Test-Path $w) { return @{ Cmd = (Resolve-Path $w).Path; IsMaven = $true; IsWrapper = $true } }
        if (Get-Command mvn -ErrorAction SilentlyContinue) { return @{ Cmd = "mvn"; IsMaven = $true; IsWrapper = $false } }
        throw "Найден pom.xml, но нет ни mvnw.cmd, ни mvn в PATH."
    }
    $g = @("build.gradle", "build.gradle.kts") | Where-Object { Test-Path (Join-Path $Root $_) } | Select-Object -First 1
    if ($g) {
        $w = Join-Path $Root "gradlew.bat"
        if (Test-Path $w) { return @{ Cmd = (Resolve-Path $w).Path; IsMaven = $false; IsWrapper = $true } }
        if (Get-Command gradle -ErrorAction SilentlyContinue) { return @{ Cmd = "gradle"; IsMaven = $false; IsWrapper = $false } }
        throw "Найден $g, но нет ни gradlew.bat, ни gradle в PATH."
    }
    throw "Не найден pom.xml, build.gradle или build.gradle.kts в $ProjectPath"
}

function Parse-JUnitXml {
    param([System.IO.FileInfo[]]$Files)
    $results = New-Object System.Collections.ArrayList
    foreach ($f in $Files) {
        try {
            [xml]$xml = Get-Content $f.FullName -Raw
            $suites = @($xml.SelectNodes("//testsuite"))
            $t = 0; $fl = 0; $sk = 0
            foreach ($s in $suites) {
                $t  += [int]$s.tests
                $fl += [int]$s.failures + [int]$s.errors
                $sk += [int]$s.skipped
            }
            if ($t -gt 0 -or $suites.Count -gt 0) {
                [void]$results.Add([PSCustomObject]@{
                    File = $f.Name; Total = $t; Passed = ($t - $fl - $sk); Failed = $fl; Skipped = $sk
                })
            }
        } catch { Write-Step ("Не удалось разобрать " + $f.Name + ": " + $_.Exception.Message) "Yellow" }
    }
    return $results
}

function Get-FailedTests {
    param([System.IO.FileInfo[]]$Files)
    Add-Type -AssemblyName System.Web | Out-Null
    $failed = @()
    foreach ($f in $Files) {
        try {
            [xml]$xml = Get-Content $f.FullName -Raw
            foreach ($tc in $xml.SelectNodes("//testcase")) {
                $fn = $tc.SelectSingleNode("failure")
                if (-not $fn) { $fn = $tc.SelectSingleNode("error") }
                if ($fn) {
                    $msg = ($fn.message + "`n" + ($fn.'#text' | Out-String)).Trim()
                    $msg = [System.Web.HttpUtility]::HtmlEncode($msg)
                    if ($msg.Length -gt 4000) { $msg = $msg.Substring(0, 4000) + "`n... (обрезано)" }
                    $failed += [PSCustomObject]@{
                        Name = ($(if ($tc.classname) { $tc.classname + "." }) + $tc.name)
                        Message = $msg
                        Duration = [Math]::Round([double]$tc.time, 3)
                    }
                }
            }
        } catch {}
    }
    return $failed
}

# New-HtmlReport — та же функция, что в C#-скрипте выше (скопируйте её сюда без изменений,
# только замените в footer «Run-Tests.ps1» на «Run-Tests-Java.ps1» и в пути summary ничего менять не нужно).
function New-HtmlReport {
    # ... (полностью повторяет функцию из C#-скрипта)
}

# ---------- основной сценарий ----------

if (-not (Test-Path $ProjectPath)) { throw "Путь не найден: $ProjectPath" }

$tool = Select-BuildTool -Root $ProjectPath
$toolName = if ($tool.IsMaven) { "Java / Maven$(if ($tool.IsWrapper) { ' (mvnw)' })" } else { "Java / Gradle$(if ($tool.IsWrapper) { ' (gradlew)' })" }
Write-Step "Система сборки: $toolName"

New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null

# --- Environment ---
$envRows = @()
$envRows += "Операционная система|" + [System.Environment]::OSVersion.VersionString
$envRows += "Хост|" + $env:COMPUTERNAME
$envRows += "Пользователь|" + $env:USERNAME
$javaVer = (java -version 2>&1 | Select-Object -First 1)
$envRows += "Java|" + $javaVer
try {
    $btv = if ($tool.IsMaven) { (mvn -v 2>$null | Select-Object -First 1) } else { (gradle -v 2>$null | Select-String "Gradle" | Select-Object -First 1) }
    if ($btv) { $envRows += "Build tool|" + $btv }
} catch {}
try {
    $branch = (git -C $ProjectPath rev-parse --abbrev-ref HEAD 2>$null)
    $hash   = (git -C $ProjectPath rev-parse --short HEAD 2>$null)
    if ($LASTEXITCODE -eq 0 -and $branch) { $envRows += "Git|$branch @ $hash" }
} catch {}
if ($env:BUILD_SOURCEBRANCH) { $envRows += "CI ветка|" + $env:BUILD_SOURCEBRANCH }
if ($env:BUILD_BUILDNUMBER)  { $envRows += "CI сборка|" + $env:BUILD_BUILDNUMBER }
if ($env:GIT_BRANCH)         { $envRows += "CI ветка (Jenkins)|" + $env:GIT_BRANCH }
if ($env:BUILD_NUMBER)       { $envRows += "CI сборка (Jenkins)|" + $env:BUILD_NUMBER }

$buildStatus = "STARTED"; $buildLog = ""
$totals      = @{ total = 0; passed = 0; failed = 0; skipped = 0 }
$failedList  = New-Object System.Collections.ArrayList
$runResults  = New-Object System.Collections.ArrayList
$artifacts   = @()
$sw          = [System.Diagnostics.Stopwatch]::StartNew()

try {
    $cmdArgs = if ($tool.IsMaven) {
        ($(if (-not $SkipBuild) { "clean " }) + "test $MavenOpts -B").Trim()
    } else {
        "test --continue $GradleOpts".Trim()
    }
    if (-not $tool.IsMaven -and -not $tool.IsWrapper) { $cmdArgs += " --no-daemon" }

    Write-Step "Запуск: $cmdArgs"
    $logFile = Join-Path $OutputDir "run_$stamp.log"
    $artifacts += $logFile
    $p = Invoke-Logged -FilePath $tool.Cmd -Arguments $cmdArgs -LogFile $logFile -WorkDir $ProjectPath
    if (-not $p.WaitFor($TestTimeoutSec * 1000)) {
        try { $p.Kill() } catch {}
        Write-Step "Сборка/тесты превысили таймаут — собираю результат по имеющимся файлам." "Yellow"
    }

    $buildLog = Get-LogText $logFile

    $candidates = if ($tool.IsMaven) {
        @(Get-ChildItem -Path $ProjectPath -Recurse -Include "surefire-reports\*.xml","failsafe-reports\*.xml" -File -ErrorAction SilentlyContinue)
    } else {
        @(Get-ChildItem -Path $ProjectPath -Recurse -Filter "*.xml" -File -ErrorAction SilentlyContinue |
          Where-Object { $_.FullName -match "[\\/]build[\\/]test-results[\\/]" })
    }
    $xmlFiles = @($candidates | Where-Object { $_.Length -gt 0 })
    $artifacts += @($xmlFiles | ForEach-Object { $_.FullName })

    if ($xmlFiles.Count -gt 0) {
        $runResults = Parse-JUnitXml -Files $xmlFiles
        foreach ($r in $runResults) {
            $totals.total   += $r.Total
            $totals.passed  += $r.Passed
            $totals.failed  += $r.Failed
            $totals.skipped += $r.Skipped
        }
        foreach ($f in (Get-FailedTests -Files $xmlFiles)) { [void]$failedList.Add($f) }
        Write-Step ("Найдено XML-отчётов: " + $xmlFiles.Count + ". Тестов: " + $totals.total) "Green"
    } else {
        Write-Step "XML-отчёты не найдены." "Yellow"
        if ($buildLog) {
            [void]$failedList.Add([PSCustomObject]@{
                Name = "(запуск тестов)"
                Message = [System.Web.HttpUtility]::HtmlEncode($buildLog.Substring(0, [Math]::Min(3000, $buildLog.Length)))
            })
        }
    }

    if ($totals.failed -gt 0 -or $totals.total -eq 0) { $exitCode = 1 }

} catch {
    Write-Step ("ОШИБКА: " + $_.Exception.Message) "Red"
    $exitCode = 1
} finally {
    $sw.Stop()
    $duration = ("{0:hh\:mm\:ss}" -f $sw.Elapsed)

    $overall = if ($buildStatus -eq "STARTED" -and -not $buildLog) { "BUILD FAILED" }
               elseif ($totals.failed -gt 0 -and $totals.passed -gt 0) { "PARTIAL" }
               elseif ($totals.failed -gt 0 -or $totals.total -eq 0) { "FAILED" }
               else { "SUCCESS" }
    if ($exitCode -eq 1 -and $totals.total -eq 0 -and $buildStatus -eq "STARTED") { $overall = "BUILD FAILED" }

    New-HtmlReport -Path $reportPath -Tool $toolName -OverallStatus $overall -BuildStatus $buildStatus `
        -Totals $totals -FailedList $failedList -RunResults $runResults -Duration $duration `
        -EnvRows $envRows -BuildLog ([string]$buildLog) -Artifacts $artifacts -HistoryFile $historyFile

    Write-Host ""
    Write-Step "Итог: $overall. Отчёт: $reportPath" $(if ($overall -eq "SUCCESS") { "Green" } else { "Red" })
}

exit $exitCode
