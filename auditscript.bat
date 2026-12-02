@ECHO OFF

:: Audit script v16
::
::  v1 : Start
::  v2 : Fixed fetching all users ; include localgroups
::           Removed bugs with jumping to wrong subs from v1
::  v3 : Included scheduled task and startup items
::  v4 : Fix spaces (line wrapping) for systeminfo_inventory.csv
::       Add whoami and gpresult data
::  v5 : Add copy etc/drivers/* files
::  v6 : Add wmic for software list
::  v7 : Add directory listing program file for software list, list of hotfixes, list of logicaldisks, fw dump
::  v8 : Add wmic for process and service list
::       Add tasklist for loaded modules
::  v9 : Add copy browser info
::  v10: Add date of exection (to step 2)
::	     Handle user and group names with space (step 4)
::       Export Application, Security event log (step 9)
::		 Copy all (non-open) logs (step 9)
::		 Use msinfo32 to gather systeminfo (IRQs etc) (step 2)
::       Use sysinternal tools to query psinfo, autostart items and logged-on sessions (step 20)
:: 		 Query active directory for users, groups, orgunits, sites, domains (step 21)
::		 Delete audit directory and create a ZIP archive (step 99)
::  v11: Exclude files that make 'git diff' impossible
::       git_safe: set git_safe to a non-zero value to skip creating files with a lot of "variants"
::          also create a .gitattributes with "*.csv   diff" so git doesn't consider csv as binary
::       create_zip: option to configure to create a ZIP file 
::       run_ad_query_logs
::       run_sysinternals
::  v12: Use the registry as a 'backup' for the domain name
::       Use the FQDN as folder to store the output (use_fqdn_instead_of_computername)
::  v13: (ThomasD) Add check for domain_name when setting aud_dir and when use_fqdn_instead_of_computername==1
::  v14: Add '.exe' to avoid name confusions
::       Add defender data
::  v15: Add consolidated security status check (security_status_check.txt):
::       SMBv1, NetBIOS, RDP, AutoLogon, Network Shares/Null Sessions,
::       WDigest, UAC, Print Spooler, LSA Protection, NTP, Windows Update,
::       Stored Credentials - each with risk description and expected values
::  v16: OS build + UBR
::       Update query "service list wmic"

set debug=1
set create_zip=1
set run_ad_query_logs=1
set run_sysinternals=1
set git_safe=0
set use_fqdn_instead_of_computername=1

:: Step 1
:: Get the computer name
:: Needed to create the output directory
if %debug%==1 echo "Fetching system name"
for /f "tokens=2,* delims= " %%a in ('IPCONFIG ^/ALL ^| FINDSTR "Primary Dns"') do set tempsuffix=%%b
for /f "tokens=1,2 delims=:" %%a in ('echo %tempsuffix%') do set dnssuffix=%%b
set FQDN=%COMPUTERNAME%.%DNSSUFFIX:~1%

:: Get the domain name via the registry
for /f "tokens=2*" %%A in ('reg query "HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters" /v Domain ^| find.exe "Domain"') do (
    set "domain_name=%%B"
)
if defined domain_name (
    set FQDN=%COMPUTERNAME%.%domain_name%
)

echo Server FQDN: %FQDN%
::set aud_dir=audit_%COMPUTERNAME%
set script_dir=%~dp0
set aud_dir=%script_dir%audit_%COMPUTERNAME%
if %use_fqdn_instead_of_computername%==1 (
    if defined domain_name (
        set aud_dir=%script_dir%audit_%FQDN%
    )
)
mkdir "%aud_dir%"
cd "%aud_dir%"


:: Step 2
:: Operating system version and system information
if %git_safe%==0 (
date /T > date_of_execution.txt
time /T >> date_of_execution.txt
)

if %debug%==1 echo "ver"
ver.exe > ver.txt

if %debug%==1 echo "systeminfo"
if %git_safe%==0 (
    systeminfo > systeminfo.txt
    systeminfo /fo CSV > systeminfo.csv
    msinfo32 /categories +all /report systeminfo_msinfo.xls
) else (
    systeminfo > systeminfo-full.txt
    setlocal enabledelayedexpansion
    (for /f "usebackq tokens=*" %%a in (systeminfo-full.txt) do (
        set "line=%%a"
        echo !line! | findstr /i /c:"Available Physical Memory" > nul
        if !errorlevel! neq 0 (
            echo !line! | findstr /i /c:"System Boot Time" > nul
            if !errorlevel! neq 0 (
                echo !line! | findstr /i /c:"Virtual Memory" > nul
                if !errorlevel! neq 0 (
                    echo !line!
                )
            )
        )
    )) > systeminfo.txt
    endlocal
    del systeminfo-full.txt

    systeminfo /fo CSV > systeminfo-full.csv
    (for /f "usebackq tokens=1-9,14-22,24-32 delims=," %%a in (systeminfo-full.csv) do (
        echo %%a,%%b,%%c,%%d,%%e,%%f,%%g,%%h,%%i,%%j,%%k,%%l,%%m,%%n,%%o,%%p,%%q,%%r,%%s,%%t,%%u,%%v,%%w,%%x
    )) > systeminfo.csv
    del systeminfo-full.csv
)

:: OS build + UBR (update build revision) - the exact patch level, used by the
:: patch/CVE checks. systeminfo only reports the build, not the .UBR revision.
if %debug%==1 echo "os build / UBR"
reg query "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion" /v CurrentBuild > reg_os_currentversion.txt 2>&1
reg query "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion" /v CurrentBuildNumber >> reg_os_currentversion.txt 2>&1
reg query "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion" /v UBR >> reg_os_currentversion.txt 2>&1
reg query "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion" /v DisplayVersion >> reg_os_currentversion.txt 2>&1
reg query "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion" /v ReleaseId >> reg_os_currentversion.txt 2>&1


:: Step 3
:: Grap info from systeminfo for inventory template
set inventory_hostname=
set inventory_osname=
set inventory_osversion=
set inventory_installdate=
set inventory_boottime=
set inventory_system_manufacturer=
set inventory_timezone=
set inventory_productid=

for /f "usebackq tokens=2 delims=:" %%s in (`type systeminfo.txt ^| findstr /B /C:"Host Name:"`) do (
set inventory_hostname=%%s
)
for /f "usebackq tokens=2 delims=:" %%s in (`type systeminfo.txt ^| findstr /B /C:"OS Name:"`) do (
set inventory_osname=%%s
)
for /f "usebackq tokens=2 delims=:" %%s in (`type systeminfo.txt ^| findstr /B /C:"OS Version:"`) do (
set inventory_osversion=%%s
)
for /f "usebackq tokens=2,3,4 delims=:" %%s in (`type systeminfo.txt ^| findstr /C:"Original Install Date:"`) do (
set inventory_installdate=%%s:%%t:%%u
)
for /f "usebackq tokens=2,3,4 delims=:" %%s in (`type systeminfo.txt ^| findstr /C:"System Boot Time:"`) do (
set inventory_boottime=%%s:%%t:%%u
)
for /f "usebackq tokens=2 delims=:" %%s in (`type systeminfo.txt ^| findstr /B /C:"System Manufacturer:"`) do (
set inventory_system_manufacturer=%%s
)
for /f "usebackq tokens=2,* delims=:" %%s in (`type systeminfo.txt ^| findstr /B /C:"Time Zone:"`) do (
set inventory_timezone=%%s:%%t
)
for /f "usebackq tokens=2 delims=:" %%s in (`type systeminfo.txt ^| findstr /B /C:"Product ID:"`) do (
set inventory_productid=%%s
)

for /f "tokens=* delims= " %%G in ("%inventory_hostname%") do set inventory_hostname=%%G
for /f "tokens=* delims= " %%G in ("%inventory_osname%") do set inventory_osname=%%G
for /f "tokens=* delims= " %%G in ("%inventory_osversion%") do set inventory_osversion=%%G
for /f "tokens=* delims= " %%G in ("%inventory_installdate%") do set inventory_installdate=%%G
for /f "tokens=* delims= " %%G in ("%inventory_boottime%") do set inventory_boottime=%%G
for /f "tokens=* delims= " %%G in ("%inventory_system_manufacturer%") do set inventory_system_manufacturer=%%G
for /f "tokens=* delims= " %%G in ("%inventory_timezone%") do set inventory_timezone=%%G
for /f "tokens=* delims= " %%G in ("%inventory_productid%") do set inventory_productid=%%G

echo %inventory_hostname% ; %FQDN% ; %inventory_osname% ; %inventory_osversion% ; %inventory_installdate% ; %inventory_boottime% ; %inventory_system_manufacturer% ; %inventory_timezone% ; %inventory_productid%  > systeminfo_inventory.csv


:: Step 4
:: User and account information
:: Service information
if %debug%==1 echo "net start"
net start > net_start.txt


if %debug%==1 echo "net user"
net user > net_user.txt
if %debug%==1 echo "net account"
net accounts > net_accounts.txt
if %debug%==1 echo "net use"
net use > net_use.txt
if %debug%==1 echo "net view"
net view > net_view.txt
if %git_safe%==0 (
    if %debug%==1 echo "net config server"
    net config server >> net_config.txt
    if %debug%==1 echo "net config workstation"
    net config workstation >> net_config.txt
)
if %debug%==1 echo "net localgroup"
net localgroup >> net_localgroup.txt
echo > net_localgroup_detail.txt

for /F "tokens=* eol=- skip=2" %%a in (net_localgroup.txt) do call :processlocalgroup %%a

if %debug%==1 echo "users"
echo > users_detail.txt

for /F "tokens=* delims=  eol=- skip=2" %%a in (net_user.txt) do call :processuser %%a

wmic /output:users_detail_wmic.csv 		UserAccount where "LocalAccount=True" get AccountType, Caption, Description, Disabled, Domain, FullName, LocalAccount, Lockout, Name, PasswordChangeable, PasswordExpires, PasswordRequired, SID /format:csv:"datatype=text":"sortby=FullName"


:: Step 5
:: Network information

if %git_safe%==0 (
    if %debug%==1 echo "ipconfig dns"
    ipconfig.exe /displaydns > ipconfig_dnscache.txt
)

if %debug%==1 echo "ipconfig"
ipconfig.exe /all > ipconfig_all.txt
if %debug%==1 echo "route"
route.exe print > route_print.txt
if %debug%==1 echo "fw"
netsh.exe firewall show state >> fw_config.txt
netsh.exe firewall show config >> fw_config.txt
netsh.exe advfirewall firewall show rule name=all > fwadv_config.txt
netsh.exe dump > fw_dump.txt

if %debug%==1 echo "rpc"
netsh.exe rpc show >> rpc_config.txt

if %debug%==1 echo "netstat"
if %git_safe%==0 (
    netstat.exe -nao > netstat.txt
    netstat.exe -naob > netstat_naob.txt

    if %debug%==1 echo "netstat stats"
    netstat.exe -s > netstat_stats.txt
) else (
    netstat.exe -na | findstr "LISTENING" > netstat.txt
)

if %debug%==1 echo "arp"
arp.exe -a > arp.txt
arp.exe -a -v > arp_verbose.txt

if %git_safe%==0 (
    if %debug%==1 echo "nbtstat"
    nbtstat.exe -n > nbtstat_n.txt
    nbtstat.exe -c > nbtstat_c.txt
    nbtstat.exe -s > nbtstat_s.txt
)


:: Step 6
:: Running procecess
if %git_safe%==0 (
    if %debug%==1 echo "ps"
    tasklist > tasklist.txt
    tasklist /v > tasklist_verbose.txt
    tasklist /SVC > tasklist_svc.txt
    tasklist /v /FO CSV > tasklist.csv
    tasklist /SVC /FO CSV > tasklist_svc.csv
    tasklist /M /FO CSV > tasklist_loaded_modules.csv
)


:: Step 7
:: Installed software
:: Installed services

if %debug%==1 echo "installed"

echo ================= >>software_list.txt
reg export HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall temp1.txt
find.exe "DisplayName" temp1.txt| find.exe /V "ParentDisplayName" > temp2.txt
for /f "tokens=2,3 delims==" %%a in (temp2.txt) do (echo %%a >> software_list.txt)
del temp1.txt
del temp2.txt

for /f "usebackq tokens=1,2,3 delims=:" %%i in (`sc query state=all`) do (
  rem echo %%i %%j %%k
  if "%%i"=="SERVICE_NAME" call :%%i %%j %%k
)

if %debug%==1 echo "installed - wmic"
:: wmic  /output:software_list_wmic.csv  product get * /format:"%WINDIR%\System32\wbem\en-US\csv"
wmic  /output:software_list_wmic.csv  product get * /format:csv

dir /a "C:\Program Files" > software_list_programfiles.txt
dir /a "C:\Program Files (x86)" > software_list_programfiles_x86.txt

wmic /output:software_list_hotfixes.csv qfe list full /format:csv


:: Step 8
:: Policies
::if %debug%==1 echo "policies"
::gpresult /r > gpresult.txt
::gpresult /x gpresult.xml
::gpresult /h gpresult.html
auditpol /get /category:* > auditpol_categories.txt

secedit /export /cfg secedit_config.txt


:: Step 9
:: Log configuration setup
:: Limit use of webtutil; we do an xcopy of all the logs
if %debug%==1 echo "log files"
:: "gl"= get log
::wevtutil gl Application > log_config_application.txt
::wevtutil gl Security > log_config_security.txt
::wevtutil gl Setup > log_config_setup.txt
::wevtutil gl System > log_config_system.txt

:: "gli" = get log information
wevtutil gli Application >> log_status_application.txt
wevtutil gli Security >> log_status_security.txt    
wevtutil gli Setup >> log_status_setup.txt
wevtutil gli System >> log_status_system.txt

:: "qe" = query events
::wevtutil qe Application > log_export_application.txt
::wevtutil qe Security > log_export_security.txt
::wevtutil qe System > log_export_system.txt
::wevtutil qe "Windows PowerShell" > log_export_powershell.txt

:: "epl" = export log
::wevtutil epl Application application.evtx
::wevtutil epl System system.evtx
::wevtutil epl Security security.evtx
::wevtutil epl Microsoft-Windows-RemoteDesktopServices-RdpCoreTS/Operational rdpcore.evtx
::wevtutil epl "Windows PowerShell" powershell.evtx

::wevtutil epl "Microsoft-Windows-Windows Firewall With Advanced Security/ConnectionSecurity" firewall_ConnectionSecurity.evtx
::wevtutil epl "Microsoft-Windows-Windows Firewall With Advanced Security/ConnectionSecurityVerbose" firewall_ConnectionSecurityVerbose.evtx
::wevtutil epl "Microsoft-Windows-Windows Firewall With Advanced Security/Firewall" firewall_Firewall.evtx
::wevtutil epl "Microsoft-Windows-Windows Firewall With Advanced Security/FirewallVerbose" firewall_FirewallVerbose.evtx

::wevtutil epl "Microsoft-Windows-Terminal-Services-RemoteConnectionManager/Operational" rdp_RemoteConnectionManager.evtx
::#wevtutil epl "Microsoft-Windows-TerminalServices-LocalSessionManager/Operational" rdp_LocalSessionManager.evtx

echo "Attempt to copy all log files"
xcopy.exe /E/H/C/I "%SystemRoot%\System32\Winevt\Logs" logs


:: Step 10
:: USB Information
if %debug%==1 echo "USB"
reg export "HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Enum\USB" reg_enum_usb.txt
copy %SYSTEMROOT%\inf\setupapi.app.log .
copy %SYSTEMROOT%\inf\setupapi.dev.log .
:: dos2unix reg_enum_usb.txt ; | grep HKEY | grep -E '^[^\\]*(\\[^\\]*){5}$'


:: Step 11
:: Driver Information
if %debug%==1 echo "drivers"
driverquery > driverquery.txt
driverquery /v /FO CSV > driverquery.csv


:: Step 12
:: Get scheduled tasks 
if %debug%==1 echo "scheduled tasks"
schtasks /query /FO CSV /V >schtasks.csv


:: Step 13
:: Get startup items 
if %debug%==1 echo "startup items"
::wmic /output:wmic_startup.csv startup list full /format:"%WINDIR%\System32\wbem\en-us\csv"
wmic /output:wmic_startup.csv startup get Caption, Command, Description, Location, Name, User /format:csv:"datatype=text":"sortby=Name"


:: Step 14
:: Get whoami information
if %debug%==1 echo "whoami"
whoami.exe /user /fo csv > whoami_user.csv
whoami.exe /groups /fo csv > whoami_groups.csv
whoami.exe /priv /fo csv > whoami_priv.csv


:: Step 15
:: Get group policy results
:: Already fetched in a previous setup


:: Step 16
:: Copy files from drivers/drivers_etc_networks
if %debug%==1 echo "network drivers"
copy %windir%\system32\drivers\etc\networks drivers_etc_networks.txt
copy %windir%\system32\drivers\etc\hosts drivers_etc_hosts.txt


:: Step 17
:: List of logical disks 
if %debug%==1 echo "logical disks"
wmic /output:logicaldisk.csv logicaldisk get caption, description, providername, filesystem,volumeserialnumber /format:csv


:: Step 18
:: ProcessList via wmic
if %debug%==1 echo "process list wmic"
if %git_safe%==0 (
    wmic /output:process_list_wmic.csv  process get ProcessID, Caption, ExecutablePath, CreationDate, ParentProcessID, SessionId,CommandLine /format:csv:"datatype=text":"sortby=Name"
) else (
    wmic /output:process_list_wmic_safe.csv process where "not (Name like 'svchost.exe' or CommandLine like 'svchost.exe')"  get Description, CommandLine, ExecutablePath, Name, CSName /format:csv:"datatype=text":"sortby=Name"
)

:: Service list
if %debug%==1 echo "service list wmic"
if %git_safe%==0 (
    wmic /output:service_list_wmic.csv service get name, displayname, pathname, processid, startmode, startname, state /format:csv:"datatype=text":"sortby=Name"
) else (
    wmic /output:service_list_wmic_safe.csv service get Caption, Description, DisplayName, Name, PathName, ServiceType, Started, StartMode, StartName, State, Status, SystemName /format:csv:"datatype=text":"sortby=Name"
)

:: Logon list
if %git_safe%==0 (
    if %debug%==1 echo "logon list wmic"
    wmic /output:logon_wmic.csv logon list full /format:csv
)


:: Step 19 
:: Browser data
if %debug%==1 echo "browser data"
xcopy.exe "C:\Documents and Settings\%username%\Application Data\Mozilla\Firefox\Profiles\" browser_firefox_profiles_user /E /H /C /I
xcopy.exe "C:\Users\%username%\AppData\Roaming\Mozilla\Firefox\Profiles\" browser_firefox_profiles /E /H /C /I
xcopy.exe "C:\Users\%username%\AppData\Local\Google\Chrome\User Data\" browser_chrome_userdata /E /H /C /I
xcopy.exe "C:\Documents and Settings\%username%\Local Settings\Application Data\Google\Chrome\User Data\" browser_chrome_userdata_user /E /H /C /I


:: Step 20
:: Sysinternal tools
if %run_sysinternals%==1 (
    if %debug%==1 echo "sysinternals"
    "%script_dir%supporttools\psinfo64.exe" /accepteula -h -d -s -c  > sysinternals_psinfo.csv
    "%script_dir%supporttools\autorunsc64.exe" /accepteula -a * -c -h -s -nobanner > sysinternals_autoruns.csv
    "%script_dir%supporttools\PsLoggedon64.exe" /accepteula > sysinternals_psloggedon.txt
)


:: Step 21 
:: AD-data
if %run_ad_query_logs%==1 (
    mkdir adquery_logs
    "%script_dir%supporttools\csvde.exe" -v -r "(objectClass=user)" -n -j adquery_logs\ -f adquery_users.csv
    "%script_dir%supporttools\csvde.exe" -v -r "(objectClass=group)" -n -j adquery_logs\ -f adquery_group.csv
    "%script_dir%supporttools\csvde.exe" -v -r "(objectClass=organizationalUnit)" -n -j adquery_logs\ -f adquery_orgunits.csv
    "%script_dir%supporttools\csvde.exe" -v -r "(objectClass=domain)" -n -j adquery_logs\ -f adquery_domain.csv
    "%script_dir%supporttools\csvde.exe" -v -r "(objectClass=site)" -n -j adquery_logs\ -f adquery_site.csv
)


:: Step 22
:: Defender data
if %debug%==1 echo "defender data"

powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Get-MpComputerStatus | Select-Object AMServiceEnabled, AntispywareEnabled, AntivirusEnabled, RealTimeProtectionEnabled, LastFullScanTime | Export-Csv -Path 'defender-MpComputerStatus.csv' -NoTypeInformation"

powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Get-MpPreference | Select-Object -ExpandProperty ExclusionPath | ForEach-Object { [PSCustomObject]@{ ExclusionPath = $_ } } | Export-Csv -Path 'defenfder-ExclusionPaths.csv' -NoTypeInformation"


:: Step 23
:: Security and compliance status checks
if %debug%==1 echo "security status checks"
set ssc=security_status_check.txt

echo ============================================================ > %ssc%
echo  SECURITY STATUS CHECK >> %ssc%
echo  Host: %COMPUTERNAME% / %FQDN% >> %ssc%
echo ============================================================ >> %ssc%
echo. >> %ssc%

echo ** SMBv1 ** >> %ssc%
echo Risk: RCE via EternalBlue/MS17-010, used by WannaCry and NotPetya. >> %ssc%
echo Secure: SMB1 = 0x0. mrxsmb10 driver stopped or absent. >> %ssc%
echo Note: if SMB1 value is not found, SMBv1 is ENABLED (default). >> %ssc%
echo ------------------------------------------------------------ >> %ssc%
echo --- Secure: SMB1 should be REG_DWORD 0x0 >> %ssc%
echo --- Current: >> %ssc%
reg query "HKLM\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters" /v SMB1 >> %ssc% 2>&1
echo. >> %ssc%
echo --- Secure: mrxsmb10 should be STOPPED or not found >> %ssc%
echo --- Current: >> %ssc%
sc query mrxsmb10 >> %ssc% 2>&1
echo. >> %ssc%
echo --- Secure: LanmanWorkstation should NOT depend on mrxsmb10 >> %ssc%
echo --- Current: >> %ssc%
sc qc lanmanworkstation >> %ssc% 2>&1
echo. >> %ssc%

echo ** NetBIOS ** >> %ssc%
echo Risk: NBNS poisoning and relay attacks on ports 137-139. >> %ssc%
echo Secure: TcpipNetbiosOptions = 2 (disabled) on all adapters. >> %ssc%
echo ------------------------------------------------------------ >> %ssc%
echo --- Secure: all adapters should show 2 >> %ssc%
echo --- Current: >> %ssc%
wmic nicconfig get Description,TcpipNetbiosOptions > "%TEMP%\ssc_netbios.tmp" 2>&1
type "%TEMP%\ssc_netbios.tmp" >> %ssc%
del "%TEMP%\ssc_netbios.tmp" >nul 2>&1
echo. >> %ssc%
echo --- Secure: NetbiosOptions should be 0x2 per interface >> %ssc%
echo --- Current: >> %ssc%
reg query "HKLM\SYSTEM\CurrentControlSet\Services\NetBT\Parameters\Interfaces" /s /v NetbiosOptions >> %ssc% 2>&1
echo. >> %ssc%

echo ** RDP ** >> %ssc%
echo Risk: brute-force, BlueKeep (CVE-2019-0708) when NLA is not enforced. >> %ssc%
echo Secure: fDenyTSConnections=1 if RDP not needed. >> %ssc%
echo         If RDP needed: UserAuthentication=1, SecurityLayer=2. >> %ssc%
echo ------------------------------------------------------------ >> %ssc%
echo --- Secure: 0x1 (RDP disabled), 0x0 means RDP is enabled >> %ssc%
echo --- Current fDenyTSConnections: >> %ssc%
reg query "HKLM\SYSTEM\CurrentControlSet\Control\Terminal Server" /v fDenyTSConnections >> %ssc% 2>&1
echo. >> %ssc%
echo --- Secure: 0x1 (NLA required) >> %ssc%
echo --- Current UserAuthentication: >> %ssc%
reg query "HKLM\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp" /v UserAuthentication >> %ssc% 2>&1
echo. >> %ssc%
echo --- Current PortNumber: >> %ssc%
reg query "HKLM\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp" /v PortNumber >> %ssc% 2>&1
echo. >> %ssc%
echo --- Secure: 0x2 (SSL/TLS). 0x0=RDP native, 0x1=negotiate >> %ssc%
echo --- Current SecurityLayer: >> %ssc%
reg query "HKLM\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp" /v SecurityLayer >> %ssc% 2>&1
echo. >> %ssc%

echo ** AutoLogon ** >> %ssc%
echo Risk: cleartext password stored in registry, readable by any local user. >> %ssc%
echo Secure: AutoAdminLogon=0 or not found. DefaultPassword not found. >> %ssc%
echo Note: values not found = not configured = safe for this check. >> %ssc%
echo ------------------------------------------------------------ >> %ssc%
echo --- Secure: should be 0 or not found >> %ssc%
echo --- Current AutoAdminLogon: >> %ssc%
reg query "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon" /v AutoAdminLogon >> %ssc% 2>&1
echo. >> %ssc%
echo --- Current DefaultUserName: >> %ssc%
reg query "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon" /v DefaultUserName >> %ssc% 2>&1
echo. >> %ssc%
echo --- Secure: should NOT be found (cleartext password!) >> %ssc%
echo --- Current DefaultPassword: >> %ssc%
reg query "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon" /v DefaultPassword >> %ssc% 2>&1
echo. >> %ssc%
echo --- Current DefaultDomainName: >> %ssc%
reg query "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon" /v DefaultDomainName >> %ssc% 2>&1
echo. >> %ssc%

echo ** Network Shares / Null Sessions ** >> %ssc%
echo Risk: open shares and null sessions enable lateral movement and recon. >> %ssc%
echo Secure: RestrictAnonymous=1 or 2, RestrictAnonymousSAM=1, >> %ssc%
echo         EveryoneIncludesAnonymous=0. >> %ssc%
echo ------------------------------------------------------------ >> %ssc%
echo --- Current shares: >> %ssc%
net share >> %ssc% 2>&1
echo. >> %ssc%
echo --- Secure: 0x1 (use 0x1 on DCs, 0x2 can break domain trusts) >> %ssc%
echo --- Current RestrictAnonymous: >> %ssc%
reg query "HKLM\SYSTEM\CurrentControlSet\Control\Lsa" /v RestrictAnonymous >> %ssc% 2>&1
echo. >> %ssc%
echo --- Secure: 0x1 >> %ssc%
echo --- Current RestrictAnonymousSAM: >> %ssc%
reg query "HKLM\SYSTEM\CurrentControlSet\Control\Lsa" /v RestrictAnonymousSAM >> %ssc% 2>&1
echo. >> %ssc%
echo --- Secure: 0x0 >> %ssc%
echo --- Current EveryoneIncludesAnonymous: >> %ssc%
reg query "HKLM\SYSTEM\CurrentControlSet\Control\Lsa" /v EveryoneIncludesAnonymous >> %ssc% 2>&1
echo. >> %ssc%

echo ** WDigest ** >> %ssc%
echo Risk: passwords stored in cleartext in LSASS, extractable with Mimikatz. >> %ssc%
echo Secure: UseLogonCredential=0 or not found. >> %ssc%
echo Note: on pre-8.1/2012R2, not found means ENABLED (insecure). >> %ssc%
echo       on 8.1/2012R2+, not found means DISABLED (secure). >> %ssc%
echo       Compare with OS version from systeminfo.txt. >> %ssc%
echo ------------------------------------------------------------ >> %ssc%
echo --- Secure: 0x0 or not found (on 8.1/2012R2 and newer) >> %ssc%
echo --- Current UseLogonCredential: >> %ssc%
reg query "HKLM\SYSTEM\CurrentControlSet\Control\SecurityProviders\WDigest" /v UseLogonCredential >> %ssc% 2>&1
echo. >> %ssc%

echo ** UAC ** >> %ssc%
echo Risk: without UAC all processes run fully elevated, no prompt for malware. >> %ssc%
echo Secure: EnableLUA=1, ConsentPromptBehaviorAdmin=2 or higher. >> %ssc%
echo ------------------------------------------------------------ >> %ssc%
echo --- Secure: 0x1 >> %ssc%
echo --- Current EnableLUA: >> %ssc%
reg query "HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System" /v EnableLUA >> %ssc% 2>&1
echo. >> %ssc%
echo --- Secure: 0x2 or higher (0x0=no prompt, 0x5=default) >> %ssc%
echo --- Current ConsentPromptBehaviorAdmin: >> %ssc%
reg query "HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System" /v ConsentPromptBehaviorAdmin >> %ssc% 2>&1
echo. >> %ssc%

echo ** Print Spooler ** >> %ssc%
echo Risk: PrintNightmare (CVE-2021-34527) allows RCE as SYSTEM. >> %ssc%
echo Secure: spooler STOPPED and DISABLED unless printing is needed. >> %ssc%
echo ------------------------------------------------------------ >> %ssc%
echo --- Secure: STATE should be STOPPED >> %ssc%
echo --- Current: >> %ssc%
sc query spooler >> %ssc% 2>&1
echo. >> %ssc%
echo --- Secure: START_TYPE should be DISABLED >> %ssc%
echo --- Current: >> %ssc%
sc qc spooler >> %ssc% 2>&1
echo. >> %ssc%

echo ** LSA Protection / Credential Guard ** >> %ssc%
echo Risk: without RunAsPPL, Mimikatz reads passwords from LSASS memory. >> %ssc%
echo Secure: RunAsPPL=1, EnableVirtualizationBasedSecurity=1. >> %ssc%
echo Note: not found = not configured = unprotected. >> %ssc%
echo ------------------------------------------------------------ >> %ssc%
echo --- Secure: 0x1. Not found = unprotected >> %ssc%
echo --- Current RunAsPPL: >> %ssc%
reg query "HKLM\SYSTEM\CurrentControlSet\Control\Lsa" /v RunAsPPL >> %ssc% 2>&1
echo. >> %ssc%
echo --- Secure: 0x1. Not found = not enabled >> %ssc%
echo --- Current EnableVirtualizationBasedSecurity: >> %ssc%
reg query "HKLM\SYSTEM\CurrentControlSet\Control\DeviceGuard" /v EnableVirtualizationBasedSecurity >> %ssc% 2>&1
echo. >> %ssc%

echo ** NTP / Time Sync ** >> %ssc%
echo Risk: clock drift breaks log correlation, forensics and Kerberos. >> %ssc%
echo Secure: W32Time running, synced to DC or reliable NTP source. >> %ssc%
echo ------------------------------------------------------------ >> %ssc%
echo --- Secure: STATE should be RUNNING >> %ssc%
echo --- Current: >> %ssc%
sc query w32time >> %ssc% 2>&1
echo. >> %ssc%
echo --- Time configuration: >> %ssc%
w32tm /query /configuration >> %ssc% 2>&1
echo. >> %ssc%
echo --- Time source: >> %ssc%
w32tm /query /source >> %ssc% 2>&1
echo. >> %ssc%
echo --- Time sync status: >> %ssc%
w32tm /query /status >> %ssc% 2>&1
echo. >> %ssc%

echo ** Windows Update / WSUS ** >> %ssc%
echo Risk: unpatched systems exposed to known CVEs. >> %ssc%
echo Secure: AUOptions=3 (auto download) or 4 (auto install). >> %ssc%
echo Note: not found = managed via GPO or not configured. >> %ssc%
echo       Check both local and policy paths below. >> %ssc%
echo ------------------------------------------------------------ >> %ssc%
echo --- Secure: 0x3 or 0x4. Not found = check policy path >> %ssc%
echo --- Current AUOptions (local): >> %ssc%
reg query "HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update" /v AUOptions >> %ssc% 2>&1
echo. >> %ssc%
echo --- Current AUOptions (policy): >> %ssc%
reg query "HKLM\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU" /v AUOptions >> %ssc% 2>&1
echo. >> %ssc%
echo --- Current WSUS server: >> %ssc%
reg query "HKLM\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate" /v WUServer >> %ssc% 2>&1
echo. >> %ssc%
echo --- Current UseWUServer (1=WSUS active): >> %ssc%
reg query "HKLM\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU" /v UseWUServer >> %ssc% 2>&1
echo. >> %ssc%

echo ** Stored Credentials ** >> %ssc%
echo Risk: cached credentials extractable with local access. >> %ssc%
echo Secure: minimal entries, no stored passwords for privileged accounts. >> %ssc%
echo ------------------------------------------------------------ >> %ssc%
echo --- Current: >> %ssc%
cmdkey /list >> %ssc% 2>&1
echo. >> %ssc%
echo ============================================================ >> %ssc%


:: Step 99
:: Make a ZIP archive
::cd ..
if %create_zip%==1 (
    "%script_dir%supporttools\7za.exe" a -bd -tzip "%aud_dir%.zip" "%aud_dir%"
    cd "%script_dir%"
    rmdir /S /Q "%aud_dir%"
) else (
    cd "%script_dir%"
)

: END
pause 

exit /b

:: -------------------------------------------------------------------------------------------
:: SUBROUTINES

:processlocalgroup 
set mygroup=%*
set prefix_group=%mygroup:~0,1%
if %prefix_group% == * (
	set mygroup2=%mygroup:~1,200%
	echo %mygroup2% >> net_localgroup_detail.txt
	echo ------------- >>  net_localgroup_detail.txt
	net localgroup "%mygroup2%" >> net_localgroup_detail.txt
	echo >> net_localgroup_detail.txt
)
exit /b 

:processuser
if {%1}=={} goto :end_user
net user "%1" >> users_detail.txt

shift
goto :processuser 

:end_user


:SERVICE_NAME
::  echo %0 %1 %2
  set a=%1
  set a=%a:(=_%
  set a=%a:)=_%
  if     "%2"==""   call :process-service %a%
  if not "%2"=="" call :process-service %a%$%2


:process-service
::if %debug%==1 echo service "%1"

  set service_display_name=
  set service_name=
  set service_pid=
  set service_properties=
  set service_state=
  set service_type=
:: `sc query` and `sc queryex` will only show DISPLAY_NAME when no SERVICE_NAME is specified
:: so we have to perform `sc query` for ALL services, then grab the DISPLAY_NAME for the matching SERVICE_NAME
  for /f "usebackq tokens=1,* delims=:, " %%s in (`sc query state^= all`) do (
    rem if "%%s"=="STATE" if not !%1!==!! echo %%v state of %1 is %%v
    if "%%s"=="SERVICE_NAME" set service_name=%%t
    if "%%s"=="DISPLAY_NAME" if "!service_name!"=="%1" set service_display_name=%%t
    set first_char=%%s
    set first_char=!first_char:~0,1!
    if "!first_char!"=="(" if "!service_name!"=="%1" set service_properties=%%s, %%t
    rem echo "!first_char!", !service_properties!, %%s, %%t
  )
  set service_name=
:: find all services by SERVICE_NAME, then list STATE, TYPE, DISPLAY_NAME, and "" (this is on the line below STATE)
  for /f "usebackq tokens=1,2,3,4 delims=:, " %%s in (`sc queryex "%1"`) do (
    rem if "%%s"=="STATE" if not !%1!==!! echo %%v state of %1 is %%v
    if "%%s"=="PID" set service_pid=%%t
    if "%%s"=="SERVICE_NAME" set service_name=%%t
    if "%%s"=="STATE" set service_state=%%u
    if "%%s"=="STATE" set service_state=%%u
    if "%%s"=="TYPE" set service_type=%%u
    if "%%s"=="STATE" set service_state=%%u
    rem echo "%%s", "%%t", "%%u", "%%v"
  )
  echo %service_pid%, %service_state%, %service_type%, %service_name%, %service_properties%, %service_display_name% >> SERVICE_list.txt
  