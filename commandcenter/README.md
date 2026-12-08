# JemLab Command Center (read-only)

A read-only dashboard for the lab that opens as a web page inside `WIN11-01`. It shows collected data only. Every panel shows when its data was collected and says "Unavailable" with a reason when a source cannot be read.

## How it works
```
HOST (has the vault)                                         WIN11-01 (no credentials)
Update-CCData.ps1  collectors  ->  data\*.json
Publish-CCData.ps1 merge into data.js, then push over PowerShell Direct  ->  C:\ProgramData\JemLab\CommandCenter\
Start-CommandCenter.ps1 runs both on a schedule                              index.html, app.css, app.js, data.js
                                                                             opened in Edge from the file system
```
There is no web server. Access is controlled by the folder permissions on `WIN11-01`: SYSTEM and local Administrators (which includes Domain Admins) have full control, and `JEMLABAD\RG-Helpdesk` has read and execute. Access to the dashboard is restricted through NTFS folder permissions. `Publish-CCData.ps1` stops if the folder grants anyone else.

## Run it (host, PowerShell 7, no elevation)
```powershell
pwsh -NoProfile -File C:\JemLab\commandcenter\Start-CommandCenter.ps1          # keeps running; Ctrl+C stops it
pwsh -NoProfile -File C:\JemLab\commandcenter\Start-CommandCenter.ps1 -Once    # one round, then publish
pwsh -NoProfile -File C:\JemLab\commandcenter\Publish-CCData.ps1               # publish the current data only
```
Open `file:///C:/ProgramData/JemLab/CommandCenter/index.html` in Edge inside `WIN11-01` (as `adm-mwebb`). Collection intervals are in `config\intervals.json`.

## Files
| File | Role |
|---|---|
| `Update-CCData.ps1` | The five collectors (infra, guests, ad, security, ops). Each writes one JSON file with a status of ok, partial or unavailable |
| `Publish-CCData.ps1` | Joins the collector files into `data.js` and copies the page and data to `WIN11-01`, setting the folder permissions |
| `Start-CommandCenter.ps1` | Runs due collectors one at a time, then publishes |
| `web\index.html`, `web\app.css`, `web\app.js` | The page. `app.js` reads `window.CC_DATA` and builds the panels with text nodes only |
| `config\` | `intervals.json`, `baseline.json`, `maintenance.json`, `incidents.json` |
| `tests\render-smoke.test.js` | Renders the page with a minimal DOM stand-in, using the synthetic sample in `tests\fixtures` (`node tests\render-smoke.test.js`), or a published folder if one is given |

## Freshness rule
A source is green when younger than 2.5 collection intervals, amber up to 10 intervals, red beyond (or never collected). If the host stops publishing for more than five minutes the page says so.

The overall status at the top reflects current conditions. The 24-hour event counts are colored on their own tiles and do not change it.

## Known limits
- Security counts come from the domain controllers' local Security logs.
- The collectors use the vault's Domain Admin credential on the host for read-only queries. A narrower identity is not set up.
- Metered max memory comes from `Measure-VM`. In this lab it matched each VM's startup memory, so read the demand figure for what a VM needs.
- Security events from the two domain controllers are merged by time, event ID, user and member, so counts are approximate.
- "Domain Admins (recursive)" lists accounts (`adm-jrivera` through `RG-Tier0-Admins`). The health check and tests look at direct members, so they expect the group itself.
- `config\maintenance.json` and `config\incidents.json` are hand-written records from the project, not live data.
- No history, alerting or vulnerability data.
