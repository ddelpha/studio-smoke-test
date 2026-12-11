# Bonita smoke test

Automates the manual release check "launch a Tomcat, a Studio, check it starts correctly":
Studio on Linux, Windows and macOS, and the Tomcat bundle. No one needs a Mac or a
Windows PC to validate a release.

## What it checks: Studio

For each OS, starting from a clean machine:

| Check | Passes when |
|---|---|
| `install` | The installer runs unattended and the Studio launcher exists |
| `installer-exit-code` (Windows only) | The installer returns 0. See *Known issues* |
| `gatekeeper` (macOS only) | The app is signed and notarized (no "unidentified developer" warning) |
| `startup` | Studio's built-in health endpoint `GET /api/workspace/status/` answers `Studio is alive` before the timeout (default 300 s) |
| `stability` | It still answers 30 s later (catches crash-after-startup) |
| `no-log-errors` | The Eclipse workspace log has no `ERROR` entries |

Studio writes the health endpoint's port to its workspace log
(`Studio Healthcheck server started on port N`). The script reads it from there.

Each run writes to `results/<os>/`: `summary.json`, `junit.xml`, `screenshot.png`, the
workspace log, the console output and the install log.

## What it checks: Tomcat bundle

The bundle `.zip` in a clean Linux container, with the exact Java version the bundle
requires (11 for 2023.x, 17 for later versions; read from `start-bonita.sh`). It runs
twice:

- **H2**: the default configuration, as a user trying Bonita out gets it.
- **PostgreSQL**: closer to production. A PostgreSQL container (version 15 by default,
  `PG_VERSION` to change it) runs next to the test, with one database for the engine and
  one for business data (BDM), and prepared transactions enabled, as Bonita requires.
  The test writes the connection settings into `setup/database.properties`.

| Check | Passes when |
|---|---|
| `unpack` | The zip is valid and contains `start-bonita.sh` |
| `database` (PostgreSQL only) | Before start: both databases are reachable and allow prepared transactions. After start: the engine created its tables and tenant in PostgreSQL, and no H2 files exist (no silent fallback to H2) |
| `start` | `start-bonita.sh` succeeds and `/bonita/` answers 200 before the timeout (default 300 s) |
| `login` | The technical user (`install`/`install` by default) can log in |
| `version` | The bundle reports the version in its file name (e.g. `BonitaCommunity-2023.2-u0.zip` → `2023.2-u0`): catches a mislabelled binary |
| `rest-api` | The tenant is running and the default applications are installed |
| `stability` | It still answers 30 s later |
| `no-log-errors` | `bonita.log` has no `ERROR`/`SEVERE` entries and `incidents.log` is empty |
| `shutdown` | `stop-bonita.sh` stops Tomcat within 60 s |

Results go to `results/tomcat-h2/` and `results/tomcat-postgres/`: `summary.json`,
`junit.xml`, Tomcat's logs, the output of `start-bonita.sh` / `stop-bonita.sh`, and for
PostgreSQL the `database.properties` used and the PostgreSQL server log.

## Known issues

A check can end in `PASS`, `FAIL` or `KNOWN`. `KNOWN` means a known product bug with a
ticket: it is shown in the report (⚠️ in the GitHub summary, *skipped* in JUnit) but does
not fail the run. Any other failure still turns the run red.

| Check | Issue | Ticket |
|---|---|---|
| `installer-exit-code` | The Windows unattended installer returns 1 although the install succeeded. Only exit code 1 is tolerated | BPA-1106 |

The Windows and macOS installers also ignore `--prefix` (won't fix: unattended install is
not part of the product specification). The scripts find Studio where the installer put it,
and report that location in the `install` check.

When a ticket is fixed, remove its exception (`$KnownIssue` in `smoke-windows.ps1`).


## Layout

```
scripts/
  smoke-linux.sh       Linux test (any machine with Xvfb + GTK3 + WebKitGTK)
  smoke-windows.ps1    Windows test (needs an interactive desktop session)
  smoke-macos.sh       macOS test (needs a logged-in GUI session)
  smoke-tomcat.sh      Tomcat bundle test (any Linux machine with the right Java)
  lib/report.sh        summary.json / junit.xml for the bash scripts
run-linux.sh           Linux test locally, in a clean Docker container
run-windows.sh         Windows test locally, in a Windows 11 VM (dockur/windows)
run-tomcat.sh          Tomcat bundle test locally, in a clean Docker container
docker/linux/          image used by run-linux.sh (also used in CI)
docker/tomcat/         image used by run-tomcat.sh (also used in CI), PostgreSQL init script
docker/windows/oem/    first-boot setup + logon agent for the Windows VM
.github/workflows/     the same scripts on GitHub-hosted runners
```

The test logic is only in `scripts/`. CI and local runs call the same scripts.

## Run locally

Put installers in `binaries/` (the last public Community release works for development):

```bash
gh release download 2023.2-u0 -R bonitasoft/bonita-platform-releases \
  -p '*x86_64.run' -p '*x86_64.exe' -p 'BonitaCommunity-*.zip' -D binaries
```

**Tomcat bundle** (~1 min):

```bash
./run-tomcat.sh                      # H2, or ./run-tomcat.sh path/to/BonitaCommunity-<version>.zip
DB=postgres ./run-tomcat.sh          # PostgreSQL 15 (PG_VERSION=16 ... to change it)
```

**Linux** (~1 min):

```bash
./run-linux.sh                       # or ./run-linux.sh path/to/installer.run
```

**Windows** (needs `/dev/kvm`). The first run installs Windows 11 once into
`docker/windows/golden` (~20–30 min, ~8 GB download). Each later run boots a fresh
copy of that disk and takes a few minutes. Watch it live at http://localhost:8006.

```bash
./run-windows.sh                     # or ./run-windows.sh path/to/installer.exe
```

**macOS** can't run locally: Apple's licence only allows macOS on Apple hardware.
It runs on GitHub's `macos-15` runners, or on any Mac (`./scripts/smoke-macos.sh <dmg> <out>`).

## Run on GitHub

*Actions → Bonita smoke test → Run workflow*. Give the installer and bundle URLs. The job summary
shows a table of every check on every OS. Screenshots and logs are kept as run artifacts.

## Container workarounds (Linux, CI only)

These are needed in a bare container. A real desktop already has them:

- **Ubuntu 22.04, not 24.04.** Studio 2023.2 (Eclipse 2022) uses WebKitGTK 4.0, which 24.04 no longer ships.
- **WebKit sandbox disabled** and a D-Bus session started. Without them the embedded browser fails.
- **A fake `firefox`** (`docker/linux/fake-browser.sh`) that records the URLs Studio opens.
  Without a browser, Studio shows a blocking "no web browser has been defined" dialog.

## Next steps

- Point the inputs at pre-release binaries instead of the public 2023.2 build.
- Subscription edition (needs a licence on the test machine), for Studio and Tomcat.
- Tomcat on the other supported databases (MySQL, SQL Server, Oracle) if needed.
- Hook it into the release process: run it automatically after each release build.
- Optionally: open a sample project and deploy it, to check the runtime starts too.
