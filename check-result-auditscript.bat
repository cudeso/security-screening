@ECHO OFF

:: check-result-auditscript.bat v1
::
:: Checks the audit ZIP files created by auditscript.bat before they are handed
:: over.
::
::   Check 1   One audit ZIP per asset, opens without errors, larger than 5 MB,
::             one top-level folder named after the host, no other ZIP inside.
::             An audit ZIP may be packed in another ZIP that only adds the hunt
::             and Scripts folders. It is then checked like the others.
::   Check 2   The hostname in systeminfo.csv matches the ZIP name
::   Check 3   The script version is current (v16)
::   Check 4   The script ran with git_safe=0
::   Check 5   The script ran with administrator rights
::   Check 6   The core evidence files are present and not empty
::   Check 7   The Windows event logs are present
::   Check 8   The data comes from the current collection
::   Check 9   The hunt output is present. No hunt output found is a warning,
::             not a blocking issue: check by hand where it is.
::
:: Usage
::   check-result-auditscript.bat [folder] [deadline]
::
::   folder    Folder with the audit_*.zip files.
::             Default: the folder that holds this script.
::   deadline  Delivery deadline, as YYYY-MM-DD.
::             The collection window starts two months before the deadline.
::             Default: today.
::
::   Example:  check-result-auditscript.bat "D:\screening\Brussels" 2026-10-15
::
:: Requirements
::   - supporttools\7za.exe (shipped with auditscript.bat), or 7za.exe next to this script
::   - Windows PowerShell (for the date checks)
::
:: Result
::   Shown on screen and written to check-result_<date>-<time>.txt in the folder.
::   Exit code 0: no blocking issues. 1: at least one blocking issue. 2: could not run.

setlocal EnableExtensions EnableDelayedExpansion

set "script_dir=%~dp0"

:: ---------------------------------------------------------------------------
:: Arguments
set "zip_dir=%~1"
if "!zip_dir!"=="" set "zip_dir=%~dp0"
if "!zip_dir:~-1!"=="\" set "zip_dir=!zip_dir:~0,-1!"
if not exist "!zip_dir!\" (
    echo Folder not found: !zip_dir!
    set "rc=2"
    goto :end
)

set "deadline_arg=%~2"
set "deadline=%~2"
if defined deadline set "deadline=!deadline:-=!"

:: ---------------------------------------------------------------------------
:: Tools
set "seven=!script_dir!supporttools\7za.exe"
if not exist "!seven!" set "seven=!script_dir!7za.exe"
if not exist "!seven!" (
    echo 7za.exe not found. Place it in supporttools\ next to this script.
    set "rc=2"
    goto :end
)

where powershell.exe >nul 2>&1
if errorlevel 1 (
    echo Windows PowerShell not found. It is needed for the date checks.
    set "rc=2"
    goto :end
)

:: Deadline, start of the collection window and a time stamp for the report file.
:: PowerShell is used so the result does not depend on the regional date format.
set "CK_DEADLINE=!deadline!"
set "deadline_out="
set "window_start="
set "stamp="
for /f "usebackq tokens=1-3 delims=;" %%a in (`powershell.exe -NoProfile -Command "$n=Get-Date; $d=$env:CK_DEADLINE; if([string]::IsNullOrEmpty($d)){$d=$n.ToString('yyyyMMdd')}; try{$dl=[datetime]::ParseExact($d,'yyyyMMdd',$null); $dl.ToString('yyyy-MM-dd')+';'+$dl.AddMonths(-2).ToString('yyyy-MM-dd')+';'+$n.ToString('yyyyMMdd-HHmm')}catch{'ERROR;ERROR;ERROR'}"`) do (
    set "deadline_out=%%a"
    set "window_start=%%b"
    set "stamp=%%c"
)
if not defined stamp (
    echo Could not run PowerShell.
    set "rc=2"
    goto :end
)
if "!stamp!"=="ERROR" (
    echo The deadline must be written as YYYY-MM-DD, for example 2026-10-15. Received: !deadline_arg!
    echo Usage: check-result-auditscript.bat [folder] [deadline]
    set "rc=2"
    goto :end
)

set "report=!zip_dir!\check-result_!stamp!.txt"
set "tmp_root=%TEMP%\check-result-auditscript"
if exist "!tmp_root!" rmdir /s /q "!tmp_root!"
mkdir "!tmp_root!"
type nul > "!tmp_root!\hosts.txt"
type nul > "!tmp_root!\outer.txt"
type nul > "!tmp_root!\summary.txt"
type nul > "!report!"

set /a n_assets=0
set /a n_blocking=0
set /a n_warned=0
set /a n_outer_bad=0

set "msg=Security screening - check of the audit ZIP files"
call :out
set "msg=Folder:            !zip_dir!"
call :out
set "msg=Deadline:          !deadline_out!"
call :out
set "msg=Collection window: from !window_start!"
call :out
set "msg=Checks done:       1 to 9. The site-level data must be checked by hand."
call :out

:: ---------------------------------------------------------------------------
:: First pass: the hosts of all audit ZIPs, also those packed in another ZIP,
:: for the duplicate check (check 1). The other ZIPs are noted in outer.txt.
for %%Z in ("!zip_dir!\*.zip") do call :first_pass "%%~fZ"

:: Second pass: check every audit ZIP.
set "outer_list="
for %%Z in ("!zip_dir!\audit_*.zip") do call :check_asset "%%~fZ"

:: Third pass: the other ZIPs and the audit ZIPs inside them.
for /f "usebackq delims=" %%Z in ("!tmp_root!\outer.txt") do call :check_outer "%%Z"

if !n_assets!==0 if !n_outer_bad!==0 (
    set "msg="
    call :out
    set "msg=No audit_*.zip files found in !zip_dir!"
    call :out
    set "rc=2"
    goto :cleanup
)

set "msg="
call :out
set "msg=================================================================="
call :out
set "msg=Summary: !n_assets! audit ZIP files checked, !n_blocking! with blocking issues, !n_warned! with warnings only."
call :out
if !n_outer_bad! GTR 0 (
    set "msg=         !n_outer_bad! other ZIP files are not packaged correctly."
    call :out
)
set "msg=================================================================="
call :out
for /f "usebackq delims=" %%s in ("!tmp_root!\summary.txt") do (
    set "msg=%%s"
    call :out
)
set "msg="
call :out
set "msg=Report written to !report!"
call :out

set "rc=0"
if !n_blocking! GTR 0 set "rc=1"
if !n_outer_bad! GTR 0 set "rc=1"

:cleanup
if exist "!tmp_root!" rmdir /s /q "!tmp_root!"

:end
echo.
pause
endlocal & exit /b %rc%


:: ===========================================================================
:: SUBROUTINES
:: ===========================================================================

:: ---------------------------------------------------------------------------
:: First pass for one ZIP. %1 = full path of the ZIP.
:: hunt_HOST.zip is a separate hunt delivery (procedure 5.2) and is skipped.
:first_pass
set "oname=%~nx1"
set "ozip=%~1"
if /i "!oname:~0,5!"=="hunt_" exit /b
if /i "!oname:~0,6!"=="audit_" (
    call :short_host "%~n1"
    >>"!tmp_root!\hosts.txt" echo(!short!
    exit /b
)
>>"!tmp_root!\outer.txt" echo(!ozip!
call :scan_outer "%~1"
for /f "usebackq delims=" %%l in ("!tmp_root!\inner.txt") do (
    call :short_host "%%~nl"
    >>"!tmp_root!\hosts.txt" echo(!short!
)
exit /b

:: ---------------------------------------------------------------------------
:: Short hostname from an audit ZIP name: audit_HOST and audit_HOST.domain.local
:: both give HOST. %1 = ZIP name without .zip. Sets short.
:short_host
set "short=%~1"
set "short=!short:~6!"
for /f "tokens=1 delims=." %%h in ("!short!") do set "short=%%h"
exit /b

:: ---------------------------------------------------------------------------
:: Check one audit ZIP. %1 = full path of the ZIP.
:: %2 = name to show, for an audit ZIP taken out of another ZIP.
:check_asset
set "zip=%~1"
set "zname=%~nx1"
if not "%~2"=="" set "zname=%~2"
set "zbase=%~n1"
set "zsize=%~z1"
call :short_host "%~n1"
set /a n_assets+=1
set /a fails=0
set /a warns=0
set "work=!tmp_root!\asset"
if exist "!work!" rmdir /s /q "!work!"
mkdir "!work!"

set "msg=!zname!"
call :header

:: --- Check 1. One audit ZIP per asset ---------------------------------------
set /a before=fails

set "dups=0"
for /f %%c in ('findstr /i /x /c:"!short!" "!tmp_root!\hosts.txt" ^| find /c /v ""') do set "dups=%%c"
if !dups! GTR 1 (
    set "msg=Check 1:  there are !dups! audit ZIPs for host !short!. Keep only the one from this collection."
    call :fail
)

:: Sizes are handled in kB (1000 bytes) because set /a stops at 2 GB.
set "zkb=!zsize:~0,-3!"
if not defined zkb set "zkb=0"
set /a zmb=zkb/1000
if !zkb! LEQ 5000 (
    set "msg=Check 1:  the ZIP is only !zmb! MB. A ZIP of 5 MB or less does not contain the event logs."
    call :fail
)

"!seven!" t -bd "!zip!" >nul 2>&1
if errorlevel 2 (
    set "msg=Check 1:  the ZIP cannot be opened or is damaged."
    call :fail
)

:: Extract everything except the event logs (they are only listed, see check 7).
:: The exclude pattern is passed in a file: the ! of -x!*.evtx is lost to delayed expansion.
>"!work!\exclude.txt" echo(*.evtx
"!seven!" x -y -bd "-o!work!\x" "-xr@!work!\exclude.txt" "!zip!" >nul 2>&1
set "x_err=!errorlevel!"
"!seven!" l -bd "!zip!" >"!work!\list.txt" 2>nul

if !x_err! GEQ 2 (
    set "msg=Check 1:  the ZIP cannot be extracted. Checks 2 to 9 were skipped."
    call :fail
    goto :asset_done
)

set /a ndirs=0
set /a nfiles=0
set "topdir="
for /f "delims=" %%d in ('dir /b /a:d "!work!\x" 2^>nul') do (
    set /a ndirs+=1
    set "topdir=%%d"
)
for /f "delims=" %%f in ('dir /b /a:-d "!work!\x" 2^>nul') do set /a nfiles+=1

set "adir=!work!\x"
if !ndirs!==1 set "adir=!work!\x\!topdir!"
set "top_ok=1"
if not !ndirs!==1 set "top_ok=0"
if not !nfiles!==0 set "top_ok=0"
if /i not "!topdir!"=="!zbase!" set "top_ok=0"
if "!top_ok!"=="0" (
    set "msg=Check 1:  the ZIP must hold one top-level folder named !zbase! with the evidence inside. It looks repackaged."
    call :fail
)

set "nested="
for /f "delims=" %%q in ('dir /s /b /a:-d "!work!\x\*.zip" 2^>nul') do (
    if /i not "%%~nxq"=="output-hunt-archive-files.zip" set "nested=%%~nxq"
)
if defined nested (
    set "msg=Check 1:  the ZIP contains another ZIP file: !nested!. Only the hunt output-hunt-archive-files.zip is allowed."
    call :fail
)

if !fails!==!before! (
    set "msg=Check 1:  one ZIP for this host, !zmb! MB, opens without errors, folder layout as expected."
    call :pass
)

:: --- Check 2. The hostname matches -------------------------------------------
:: Files are read through type, which also handles UTF-16. findstr does not.
set /a before=fails
set "si_host="
if exist "!adir!\systeminfo.csv" (
    type "!adir!\systeminfo.csv" >"!work!\si.txt" 2>nul
    set /a ln=0
    for /f "usebackq tokens=1 delims=," %%a in ("!work!\si.txt") do (
        set /a ln+=1
        if !ln!==2 set "si_host=%%~a"
    )
)
if not defined si_host (
    set "msg=Check 2:  no hostname found in systeminfo.csv."
    call :fail
) else (
    if /i not "!si_host!"=="!short!" (
        set "msg=Check 2:  systeminfo.csv belongs to !si_host!, the ZIP name says !short!."
        call :fail
    )
)
if !fails!==!before! (
    set "msg=Check 2:  hostname !si_host! matches the ZIP name."
    call :pass
)

:: --- Check 3. The script version is current ----------------------------------
set /a before=fails
if not exist "!adir!\security_status_check.txt" (
    set "msg=Check 3:  security_status_check.txt is missing. The script is older than v15."
    call :fail
)
if not exist "!adir!\reg_os_currentversion.txt" (
    set "msg=Check 3:  reg_os_currentversion.txt is missing. The script is older than v16."
    call :fail
)
if !fails!==!before! (
    set "msg=Check 3:  script version v16 or later."
    call :pass
)

:: --- Check 4. The script ran with git_safe=0 ----------------------------------
set /a before=fails
set "naob=0"
if exist "!adir!\netstat_naob.txt" set "naob=1"
if "!naob!"=="0" (
    set "msg=Check 4:  netstat_naob.txt is missing. The script ran with git_safe=1."
    call :fail
)
:: si.txt is the copy of systeminfo.csv made in check 2.
if exist "!work!\si.txt" (
    findstr /r /c:"%%[stuvwx],%%[stuvwx]" "!work!\si.txt" >nul 2>&1
    if not errorlevel 1 (
        set "msg=Check 4:  systeminfo.csv ends in unexpanded placeholders. It was shortened by a git_safe=1 run."
        call :fail
    )
)
for %%S in (process_list_wmic_safe.csv service_list_wmic_safe.csv) do (
    if exist "!adir!\%%S" (
        set "msg=Check 4:  %%S is present. Only a git_safe=1 run creates it."
        call :fail
    )
)
if !fails! GTR !before! if "!naob!"=="1" (
    set "msg=Check 4:  netstat_naob.txt is present as well, so the ZIP mixes output of different runs."
    call :info
)
if !fails!==!before! (
    set "msg=Check 4:  the script ran with git_safe=0."
    call :pass
)

:: --- Check 5. The script ran with administrator rights -------------------------
set /a before=fails
set "high=0"
if exist "!adir!\whoami_groups.csv" (
    type "!adir!\whoami_groups.csv" >"!work!\groups.txt" 2>nul
    findstr /c:"S-1-16-12288" "!work!\groups.txt" >nul 2>&1
    if not errorlevel 1 set "high=1"
)
if "!high!"=="0" (
    set "msg=Check 5:  whoami_groups.csv does not show the high integrity level. The script did not run as administrator."
    call :fail
)
if not exist "!adir!\secedit_config.txt" (
    set "msg=Check 5:  secedit_config.txt is missing. The security policy export needs administrator rights."
    call :fail
)
if !fails!==!before! (
    set "msg=Check 5:  the script ran with administrator rights."
    call :pass
)

:: --- Check 6. The core evidence files are present and not empty ----------------
set /a before=fails
for %%F in (
    systeminfo.csv systeminfo.txt systeminfo_inventory.csv date_of_execution.txt
    ipconfig_all.txt arp.txt route_print.txt
    software_list.txt software_list_programfiles.txt
    netstat.txt netstat_naob.txt tasklist.csv tasklist_svc.csv
    schtasks.csv sysinternals_autoruns.csv fw_config.txt fwadv_config.txt
    driverquery.csv drivers_etc_hosts.txt security_status_check.txt
    reg_enum_usb.txt setupapi.dev.log
    net_user.txt users_detail.txt net_localgroup_detail.txt net_accounts.txt
    sysinternals_psinfo.csv
) do call :need_file "%%F"
if !fails!==!before! (
    set "msg=Check 6:  all core evidence files are present and contain data."
    call :pass
)

:: --- Check 7. The Windows event logs are present -------------------------------
set /a before=fails
:: The pattern must not end in a backslash: findstr reads \" as a literal quote.
findstr /i /r /c:"\\logs\\." "!work!\list.txt" >nul 2>&1
if errorlevel 1 (
    set "msg=Check 7:  the ZIP has no files in a logs folder. The event logs were not collected or were removed."
    call :fail
) else (
    for %%L in ("Security" "System" "Application" "Windows PowerShell") do (
        findstr /i /r /c:"\\logs\\%%~L[.]evtx$" "!work!\list.txt" >nul 2>&1
        if errorlevel 1 (
            set "msg=Check 7:  logs\%%~L.evtx is missing."
            call :fail
        )
    )
)
if !fails!==!before! (
    set "msg=Check 7:  Security, System, Application and Windows PowerShell event logs are present."
    call :pass
)

:: --- Check 8. The data comes from the current collection -----------------------
:: Uses the last-write time of the files the script writes itself. 7-Zip restores
:: these times on extraction. Copied files (event logs, hosts file, setupapi.dev.log)
:: keep their own older dates and are not used.
set /a before=fails
set "CK_DIR=!adir!"
set "CK_START=!window_start!"
powershell.exe -NoProfile -Command "$d=$env:CK_DIR; $start=[datetime]::ParseExact($env:CK_START,'yyyy-MM-dd',$null); $now=Get-Date; $t=@(); foreach($n in @('date_of_execution.txt','systeminfo.csv','netstat_naob.txt','tasklist.csv','security_status_check.txt')){ $p=Join-Path $d $n; if(Test-Path -LiteralPath $p){ $w=(Get-Item -LiteralPath $p).LastWriteTime; $t+=$w; if($w -lt $start){ 'FAIL '+$n+' was written on '+$w.ToString('yyyy-MM-dd')+', before the collection window that starts on '+$start.ToString('yyyy-MM-dd')+'.' } elseif($w -gt $now.AddDays(1)){ 'FAIL '+$n+' has a date in the future: '+$w.ToString('yyyy-MM-dd')+'.' } } }; if($t.Count -eq 0){ 'FAIL no script output found to date the collection.' } else { $s=@($t | Sort-Object); $h=($s[-1]-$s[0]).TotalHours; if($h -gt 6){ 'FAIL the script output files are '+[math]::Round($h)+' hours apart. The ZIP mixes output of different runs.' }; 'INFO collected on '+$s[-1].ToString('yyyy-MM-dd HH:mm')+'.' }; $e=Join-Path $d 'date_of_execution.txt'; if(Test-Path -LiteralPath $e){ 'INFO date_of_execution.txt says: '+((Get-Content -LiteralPath $e) -join ' ').Trim() }" <nul >"!work!\dates.txt" 2>&1
set "dated=0"
for /f "usebackq tokens=1,* delims= " %%a in ("!work!\dates.txt") do (
    if "%%a"=="FAIL" (
        set "dated=1"
        set "msg=Check 8:  %%b"
        call :fail
    )
    if "%%a"=="INFO" (
        set "dated=1"
        set "msg=Check 8:  %%b"
        call :info
    )
)
if "!dated!"=="0" (
    set "msg=Check 8:  the date check could not run. Check the dates of the files by hand."
    call :fail
)
if !fails!==!before! (
    set "msg=Check 8:  the data comes from the current collection window."
    call :pass
)

:: --- Check 9. The hunt output is present ------------------------------------
:: The hunt output can be in the audit ZIP, next to it in an outer ZIP, or in a
:: separate hunt_HOST.zip (procedure 5.2).
set /a before=fails
set "hunt_src="
findstr /i /r /c:"hunt\\output-hunt-" "!work!\list.txt" >"!work!\hunt.txt" 2>nul
if not errorlevel 1 set "hunt_src=the audit ZIP"
if not defined hunt_src if defined outer_list (
    findstr /i /r /c:"hunt\\output-hunt-" "!outer_list!" >"!work!\hunt.txt" 2>nul
    if not errorlevel 1 set "hunt_src=!oname!"
)
if not defined hunt_src (
    for %%H in ("!zip_dir!\hunt_!short!.zip" "!zip_dir!\hunt_!short!.*.zip") do (
        if not defined hunt_src if exist "%%~H" (
            "!seven!" l -bd "%%~H" >"!work!\hunt.txt" 2>nul
            set "hunt_src=%%~nxH"
        )
    )
)
if not defined hunt_src (
    set "msg=Check 9:  no hunt output found in the audit ZIP, next to it or in hunt_!short!.zip. Check by hand where it is."
    call :warn
) else (
    for %%N in (Process SchTasks registry lnk-files archive-files) do (
        findstr /i /r /c:"output-hunt-%%N[.]csv$" "!work!\hunt.txt" >nul 2>&1
        if errorlevel 1 (
            set "msg=Check 9:  output-hunt-%%N.csv is missing from the hunt output in !hunt_src!."
            call :fail
        )
    )
    if !fails!==!before! (
        set "msg=Check 9:  the hunt output is present in !hunt_src!."
        call :pass
    )
)

:asset_done
set "msg="
call :out
if !fails! GTR 0 (
    set /a n_blocking+=1
    set "msg=RESULT:   BLOCKING - !fails! problems. Correct them and collect this asset again."
    call :out
    >>"!tmp_root!\summary.txt" echo(  BLOCKING  !zname!  [!fails! problems]
) else if !warns! GTR 0 (
    set /a n_warned+=1
    set "msg=RESULT:   WARNING - no blocking problems, !warns! warnings to check by hand."
    call :out
    >>"!tmp_root!\summary.txt" echo(  WARNING   !zname!  [!warns! warnings]
) else (
    set "msg=RESULT:   OK - checks 1 to 9 passed."
    call :out
    >>"!tmp_root!\summary.txt" echo(  OK        !zname!
)
if exist "!work!" rmdir /s /q "!work!"
exit /b

:: ---------------------------------------------------------------------------
:: Check a ZIP that is not an audit ZIP, then the audit ZIPs inside it.
:: %1 = full path of the ZIP.
:check_outer
set "oname=%~nx1"
set /a fails=0
call :scan_outer "%~1"

set "msg=!oname! - not an audit ZIP"
call :header

if !o_err! GEQ 2 (
    set "msg=Check 1:  the ZIP cannot be opened or is damaged."
    call :fail
) else if !o_inner!==0 (
    if "!o_si!"=="1" (
        set "msg=Check 1:  it holds audit evidence outside an audit ZIP. Deliver audit_HOST.zip as the script created it."
        call :fail
    ) else (
        set "msg=No audit ZIP inside. Not checked."
        call :info
    )
) else if !o_bad! GTR 0 (
    set "msg=Check 1:  next to the audit ZIP it holds !o_bad! other files, such as !o_bad_list:~2!. Only the hunt and Scripts folders are allowed."
    call :fail
) else (
    set "msg=Check 1:  holds only audit ZIPs and the hunt and Scripts folders."
    call :pass
)
if !fails! GTR 0 (
    set /a n_outer_bad+=1
    >>"!tmp_root!\summary.txt" echo(  BLOCKING  !oname!  [not packaged correctly]
)

set "inner_dir=!tmp_root!\inner"
set "outer_list=!tmp_root!\outer_list.txt"
for /f "usebackq delims=" %%l in ("!tmp_root!\inner.txt") do (
    if exist "!inner_dir!" rmdir /s /q "!inner_dir!"
    "!seven!" e -y -bd "-o!inner_dir!" "%~1" "%%l" >nul 2>&1
    if exist "!inner_dir!\%%~nxl" (
        call :check_asset "!inner_dir!\%%~nxl" "%%~nxl in !oname!"
    ) else (
        set /a n_assets+=1
        set /a n_blocking+=1
        set "msg=Check 1:  %%l cannot be taken out of !oname!."
        call :fail
        >>"!tmp_root!\summary.txt" echo(  BLOCKING  %%~nxl in !oname!  [cannot be extracted]
    )
)
if exist "!inner_dir!" rmdir /s /q "!inner_dir!"
exit /b

:: ---------------------------------------------------------------------------
:: List a ZIP that is not an audit ZIP. %1 = full path of the ZIP. Sets:
::   o_err       exit code of 7za
::   o_inner     number of audit ZIPs inside, their paths in inner.txt
::   o_bad       files outside the audit ZIPs and the hunt and Scripts folders
::   o_bad_list  the first five of those, comma separated
::   o_si        1 when one of those is a systeminfo.csv
:scan_outer
set /a o_inner=0, o_bad=0
set "o_bad_list="
set "o_si=0"
type nul >"!tmp_root!\inner.txt"
"!seven!" l -slt -bd "%~1" >"!tmp_root!\outer_list.txt" 2>nul
set "o_err=!errorlevel!"
:: After the ---------- line, each entry is a block of "Key = value" lines.
set "o_body=0"
for /f "usebackq tokens=1,* delims== " %%a in ("!tmp_root!\outer_list.txt") do (
    if "%%a"=="----------" set "o_body=1"
    if "!o_body!"=="1" (
        if "%%a"=="Path" set "o_path=%%b"
        if "%%a"=="Folder" if "%%b"=="-" call :classify_entry
    )
)
exit /b

:classify_entry
for %%P in ("!o_path!") do set "fn=%%~nxP"
if /i "!fn:~0,6!"=="audit_" if /i "!fn:~-4!"==".zip" (
    set /a o_inner+=1
    >>"!tmp_root!\inner.txt" echo(!o_path!
    exit /b
)
set "p=\!o_path!"
if not "!p:\hunt\=!"=="!p!" exit /b
if not "!p:\scripts\=!"=="!p!" exit /b
if /i "!fn!"=="systeminfo.csv" set "o_si=1"
set /a o_bad+=1
if !o_bad! LEQ 5 set "o_bad_list=!o_bad_list!, !o_path!"
exit /b

:: ---------------------------------------------------------------------------
:: Check 6 helper. %1 = file name inside the asset folder.
:need_file
set "nf=%~1"
if not exist "!adir!\!nf!" (
    set "msg=Check 6:  !nf! is missing."
    call :fail
    exit /b
)
set "nfsize=0"
for %%S in ("!adir!\!nf!") do set "nfsize=%%~zS"
if "!nfsize!"=="0" (
    set "msg=Check 6:  !nf! is empty."
    call :fail
)
exit /b

:: ---------------------------------------------------------------------------
:: Output helpers. The text is passed in the variable msg.
:fail
set /a fails+=1
set "msg=  [FAIL] !msg!"
call :out
exit /b

:pass
set "msg=  [ OK ] !msg!"
call :out
exit /b

:info
set "msg=  [INFO] !msg!"
call :out
exit /b

:warn
set /a warns+=1
set "msg=  [WARN] !msg!"
call :out
exit /b

:header
set "title=!msg!"
set "msg="
call :out
set "msg=------------------------------------------------------------------"
call :out
set "msg=!title!"
call :out
set "msg=------------------------------------------------------------------"
call :out
exit /b

:out
if defined msg (
    echo(!msg!
    >>"!report!" echo(!msg!
) else (
    echo.
    >>"!report!" echo.
)
exit /b
