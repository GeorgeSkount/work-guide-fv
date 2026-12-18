@echo off
rem Work Guide ΦΒ · τοπικό αντίγραφο: φέρνει στον υπολογιστή ό,τι νέο αντίγραφο έχει γράψει το GitHub
rem και, αν υπάρχει Google Drive, βάζει ένα αντίγραφο των backups και εκεί.
rem Το τρέχει ο Χρονοπρογραμματιστής των Windows κάθε μέρα. Δεν αλλάζει τίποτα στο GitHub, μόνο κατεβάζει.
chcp 65001 >nul
set "W=%USERPROFILE%\Documents\Work Guide backups"
cd /d "%W%\work-guide-data" || exit /b 1
echo ==== %DATE% %TIME% >> "%W%\last-update.log"
git pull --ff-only >> "%W%\last-update.log" 2>&1
if exist "%USERPROFILE%\My Drive" robocopy "%W%\work-guide-data\backups" "%USERPROFILE%\My Drive\Work Guide backups" /E /XO /R:1 /W:5 /NP /NFL /NDL >> "%W%\last-update.log" 2>&1
exit /b 0
