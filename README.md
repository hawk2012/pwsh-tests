# Run-Tests — автотестирование C# и Java с HTML-отчётом

Набор PowerShell-скриптов для запуска сборки и автотестов любого проекта
с автоматической генерацией **HTML-отчёта корпоративного формата** —
и при успехе, и при провале (сборки, тестов или таймаута).

| Файл | Стек | Системы сборки |
|---|---|---|
| `Run-Tests.ps1` | C# | .NET SDK (`dotnet`), автоопределение `.sln` / `.csproj` |
| `Run-Tests-Java.ps1` | Java | Maven и Gradle, автоопределение, приоритет wrapper'ам (`mvnw` / `gradlew`) |

Требуется **PowerShell 5.1+** (работает и в PowerShell 7+). Java-скрипт дополнительно требует установленной JVM; C#-скрипт — .NET SDK.

---

## Содержание

- [Быстрый старт](#быстрый-старт)
- [Формат отчёта](#формат-отчёта)
- [Параметры C#-скрипта](#параметры-c-скрипта)
- [Параметры Java-скрипта](#параметры-java-скрипта)
- [Выходные файлы](#выходные-файлы)
- [Интеграция с CI/CD](#интеграция-с-cicd)
- [Как это работает](#как-это-работает)
- [Ограничения и типовые проблемы](#ограничения-и-типовые-проблемы)
- [FAQ](#faq)

---

## Быстрый старт

```powershell
# C#-проект: достаточно указать путь (sln или csproj найдутся сами)
.\Run-Tests.ps1 -ProjectPath "C:\src\MyApp" -Configuration Release

# Java-проект: Maven или Gradle определяется автоматически
.\Run-Tests-Java.ps1 -ProjectPath "C:\src\my-java-app"

# Если скрипты лежат рядом с проектом — путь можно не указывать
.\Run-Tests.ps1
```

После завершения скрипт напечатает путь к отчёту:

```
[22:41:03] Итог: PARTIAL. Отчёт: C:\src\MyApp\TestReports\report_2026-12-10_22-35-10.html
```

Откройте файл в браузере — отчёт полностью самодостаточный: без внешних
библиотек и запросов в интернет, работает офлайн и в просмотрщике артефактов CI.

Код выхода скрипта:

| Код | Значение |
|---|---|
| `0` | Сборка и все тесты прошли |
| `1` | Провал сборки, провал тестов, отсутствие тестов или таймаут |

---

## Формат отчёта

Структура повторяет общепринятый вид корпоративной отчётности по тестам
(Allure, Jenkins Test Trend, Azure DevOps Test Runs):

1. **Шапка** — проект, статус-бейдж (`SUCCESS` / `PARTIAL` / `FAILED` / `BUILD FAILED`), время запуска и длительность.
2. **KPI-плитки** — всего / passed / failed / skipped / pass rate.
3. **Кольцевая диаграмма** распределения результатов (чистый CSS `conic-gradient`, без скриптов).
4. **Таблица по раннерам** — счётчики по каждому TRX-файлу (C#) или JUnit XML / suite'у (Java).
5. **Проваленные тесты** — раскрывающиеся карточки `<details>` со стектрейсом и временем выполнения.
6. **Environment** — ОС, хост, пользователь, версия .NET SDK / Java, Git-ветка и коммит, переменные CI (Azure DevOps, Jenkins, TeamCity).
7. **Артефакты** — пути к логам и файлам результатов прогона.
8. **История запусков** — последние 10 прогонов со статусами (накапливается в `history.json`).
9. **Лог сборки** — включается в отчёт при провале, чтобы причина была видна сразу.

---

## Параметры C#-скрипта

`Run-Tests.ps1`

| Параметр | По умолчанию | Описание |
|---|---|---|
| `-ProjectPath` | текущая папка | Корень проекта: папка с `.sln` или `.csproj`. Ищется сначала `.sln`, затем рекурсивно `.csproj` |
| `-Configuration` | `Debug` | Конфигурация сборки (`Debug` / `Release`) |
| `-OutputDir` | `.\TestReports` | Папка для отчётов, логов и истории |
| `-ExtraArgs` | пусто | Дополнительные аргументы `dotnet test`, например `"--filter Category!=Slow"` |
| `-BuildTimeoutSec` | `600` | Таймаут сборки в секундах |
| `-TestTimeoutSec` | `1800` | Таймаут прогона тестов в секундах |

Примеры:

```powershell
# Только быстрые тесты
.\Run-Tests.ps1 -ExtraArgs "--filter Category!=Slow" -Configuration Release

# Своя папка отчётов
.\Run-Tests.ps1 -OutputDir "D:\CI\Reports\MyApp"
```

## Параметры Java-скрипта

`Run-Tests-Java.ps1`

| Параметр | По умолчанию | Описание |
|---|---|---|
| `-ProjectPath` | текущая папка | Корень проекта (наличие `pom.xml` или `build.gradle(.kts)`) |
| `-MavenOpts` | пусто | Доп. аргументы Maven, например `"-DskipITs"` |
| `-GradleOpts` | пусто | Доп. аргументы Gradle, например `"--tests '*Service*'"` |
| `-SkipBuild` | выкл. | Отключает `clean` у Maven (Gradle пересобирает инкрементально сам) |
| `-BuildTimeoutSec` | `900` | Таймаут сборки |
| `-TestTimeoutSec` | `3600` | Таймаут полного прогона |
| `-OutputDir` | `.\TestReports` | Папка отчётов |

Примеры:

```powershell
# Запустить только один тест-класс (Gradle)
.\Run-Tests-Java.ps1 -GradleOpts "--tests 'com.example.OrderServiceTest'"

# Интеграционные тесты без чистой пересборки
.\Run-Tests-Java.ps1 -SkipBuild -MavenOpts "-DskipITs=false"
```

---

## Выходные файлы

Все артефакты складываются в `-OutputDir` (по умолчанию `TestReports`):

| Файл | Назначение |
|---|---|
| `report_<метка>.html` | HTML-отчёт прогона |
| `summary_<метка>.json` | Машиночитаемая сводка — для CI-дашбордов и парсеров |
| `history.json` / `history_java.json` | История запусков (тренд) |
| `build_<метка>.log`, `test_<метка>.log` | Полные логи сборки и тестов |
| `trx_<метка>\*.trx` | Сырые TRX-файлы (C#) |
| — | JUnit XML остаются в штатных местах проекта: `target/surefire-reports`, `target/failsafe-reports` (Maven), `build/test-results/test` (Gradle) |

---

## Интеграция с CI/CD

Скрипт возвращает код выхода и пишет `summary.json`, поэтому встраивается в любой пайплайн.

**Azure DevOps** (`azure-pipelines.yml`):

```yaml
steps:
- powershell: |
    .\Run-Tests.ps1 -ProjectPath "$(Build.SourcesDirectory)\src"
  displayName: 'Build and test'
- task: PublishTestResults@2
  condition: always()
  inputs:
    testResultsFormat: VSTest
    testResultsFiles: '$(Build.SourcesDirectory)\src\TestReports\trx_*\*.trx'
- powershell: Copy-Item src\TestReports\report_*.html $(Build.ArtifactStagingDirectory)\ -ErrorAction SilentlyContinue
  condition: always()
- task: PublishBuildArtifacts@1
  condition: always()
  inputs:
    PathtoPublish: $(Build.ArtifactStagingDirectory)
```

**Jenkins** (`Jenkinsfile`):

```groovy
pipeline {
  agent any
  stages {
    stage('Tests') {
      steps {
        powershell '.\\Run-Tests.ps1 -ProjectPath \"src\"'
      }
    }
  }
  post {
    always {
      publishTestResults testResultsPattern: 'src/TestReports/trx_*/results.trx'
      archiveArtifacts artifacts: 'src/TestReports/report_*.html, src/TestReports/summary_*.json', allowEmptyArchive: true
    }
  }
}
```

**GitLab CI** (`.gitlab-ci.yml`):

```yaml
test:
  script:
    - powershell -File Run-Tests.ps1 -ProjectPath . -Configuration Release
  after_script:
    - Copy-Item TestReports\summary_*.json TestReports\summary.json
  artifacts:
    when: always
    paths:
      - TestReports/report_*.html
      - TestReports/summary.json
  rules:
    - when: always
```

**Важное про историю в CI.** На «чистом» агенте история запусков не накапливается,
потому что агент уничтожается после прогона. Если нужен тренд — публикуйте
`summary_*.json` как артефакт и складывайте их из прошлых запусков в `-OutputDir`
перед вызовом скрипта: тогда график истории соберётся автоматически.

---

## Как это работает

### C#

1. Автоопределение цели: `.sln` в корне, иначе рекурсивный поиск первого `.csproj`.
2. `dotnet build` (restore входит в build) с таймаутом и логом в файл.
3. `dotnet test --no-build --logger trx` — счётчики и стектрейсы берутся не из консоли, а из TRX (надёжно для xUnit, NUnit, MSTest).
4. Если TRX не создан и тесты упали (типично для проектов на **Microsoft.Testing.Platform**, например xUnit v3) — повторный запуск без VSTest-логгера и поиск свежих TRX в папке проекта.
5. Парсинг TRX, генерация отчёта, запись истории.

### Java

1. Автоопределение системы сборки: `pom.xml` — Maven, `build.gradle(.kts)` — Gradle.
2. Приоритет wrapper'ам (`mvnw.cmd`, `gradlew.bat`); при их отсутствии — системные `mvn` / `gradle` (для Gradle добавляется `--no-daemon`).
3. Maven: `clean test -B`; Gradle: `test --continue` — флаг `--continue` позволяет собрать результаты всех модулей, даже если один из них упал.
4. Парсинг JUnit XML: у Maven — `surefire-reports` и `failsafe-reports`, у Gradle — `build/test-results/test`. Поддерживаются JUnit 4/5 и TestNG (совместимый формат XML).
5. Генерация отчёта, запись истории.

Ключевая гарантия обоих скриптов: **отчёт создаётся всегда** — он генерируется
в блоке `finally`, независимо от того, упала сборка, зависли тесты по таймауту
или не создалось ни одного файла результатов. В последнем случае в отчёт
попадает хвост лога с ошибкой, чтобы «тихо пропавшие» тесты не выглядели как успех.

---

## Ограничения и типовые проблемы

- **PowerShell запрещает запуск скриптов** (`running scripts is disabled`). Разово: `powershell -ExecutionPolicy Bypass -File .\Run-Tests.ps1 ...`. Постоянно: `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`.
- **C#, .NET Framework-проекты**: скрипт рассчитан на `dotnet build` (SDK-style проекты). Для legacy-проектов под `.NET Framework` замените вызовы на `msbuild` + `vstest.console`.
- **C#, xUnit v3 / MTP**: основной путь уже покрыт фолбэком, но фильтры в `-ExtraArgs` для MTP имеют иной синтаксис (`--filter` VSTest-формата не принимается — используйте `--treenode-filter`).
- **Java, ошибка «mvn не найден»**: либо добавьте Maven/Gradle в `PATH`, либо положите wrapper'ы в репозиторий — скрипт предпочтёт именно их.
- **Gradle, тесты не запускаются**: убедитесь, что в `build.gradle` подключен плагин `java` и настроена задача `test` (стандартно есть). Для Android-проектов используйте `-GradleOpts "connectedAndroidTest"` при необходимости.
- **Длинные пути Windows**: если проект лежит глубже 260 символов, включите поддержку длинных путей в реестре или перенесите проект ближе к корню диска.
- **Кириллица в логах**: при проблемах с кодировкой запустите `[Console]::OutputEncoding = [Text.Encoding]::UTF8` перед скриптом.

---

## FAQ

**Скрипты упали с ошибкой сборки — где отчёт?**
Он всё равно создан: блок `finally` гарантирует генерацию. Ищите в `TestReports` самый свежий `report_*.html`, внутри будет лог сборки с ошибкой.

**Можно ли запускать из задачи планировщика или как службу?**
Да, полный путь к `powershell.exe` и параметр `-ExecutionPolicy Bypass` обязательны; укажите `-ProjectPath` явно, т.к. рабочая папка службы может отличаться.

**Как исключить медленные интеграционные тесты?**
C#: `-ExtraArgs "--filter Category!=Slow"`. Maven: `-MavenOpts "-DexcludedGroups=slow"`; Gradle: `-GradleOpts "-DexcludeTags=slow"` (зависит от настроек проекта).

**Хранить отчёты в git?**
Не рекомендуется — только `summary_*.json` и `history*.json` при желании. Логи и HTML стоит добавить в `.gitignore` или публиковать как артефакты CI.

---

*Скрипты автономны и не требуют установки модулей — используются только штатные командлеты PowerShell 5.1 и `System.Web` для HTML-кодирования.*
