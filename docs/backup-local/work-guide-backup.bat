@echo off
rem Work Guide FV - topiko antigrafo: fernei ston ypologisti o,ti neo antigrafo exei grapsei to GitHub
rem kai, an yparxei Google Drive, vazei ena antigrafo ton backups kai ekei.
rem Douleuei sto fakelo opou vriskete to idio to .bat (dipla ston fakelo work-guide-data).
rem To trexei o Xronoprogrammatistis ton Windows kathe mera. Den allazei tipota sto GitHub, mono katevazei.
chcp 65001 >nul
set "W=%~dp0"
set "W=%W:~0,-1%"
echo ==== %DATE% %TIME% >> "%W%\last-update.log"
if not exist "%W%\work-guide-data\.git" (
  echo Den vrethike o fakelos work-guide-data dipla sto .bat. Kane prota to git clone. >> "%W%\last-update.log"
  exit /b 1
)
cd /d "%W%\work-guide-data"
git pull --ff-only >> "%W%\last-update.log" 2>&1
if exist "%USERPROFILE%\My Drive" robocopy "%W%\work-guide-data\backups" "%USERPROFILE%\My Drive\Work Guide backups" /E /XO /R:1 /W:5 /NP /NFL /NDL >> "%W%\last-update.log" 2>&1
exit /b 0
