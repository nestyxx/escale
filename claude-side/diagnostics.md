# Bibliothèque de diagnostics Windows 11 — LECTURE SEULE

Toutes ces commandes ne modifient rien. À lancer via `ssh support-xxxx "powershell -NoProfile -Command \"<commande>\""`
(ou dans une session PowerShell interactive). Ne dépasse pas ce périmètre sans accord d'Alexandre. Évite de lire du contenu personnel.

## 1. Système
```powershell
Get-CimInstance Win32_OperatingSystem | Select Caption,Version,BuildNumber,OSArchitecture,InstallDate,LastBootUpTime
Get-ComputerInfo -Property CsName,CsDomain,CsPartOfDomain,CsManufacturer,CsModel,BiosSMBIOSBIOSVersion,OsUptime,WindowsProductName,WindowsVersion
Get-CimInstance Win32_ComputerSystem | Select Name,Domain,PartOfDomain,TotalPhysicalMemory
dsregcmd /status | Select-String 'AzureAdJoined|DomainJoined|TenantName|MDMUrl'    # géré Entra/Intune ?
Get-CimInstance Win32_Processor | Select Name,NumberOfCores,MaxClockSpeed
```
## 2. Disques, SMART, espace
```powershell
Get-PhysicalDisk | Select FriendlyName,MediaType,HealthStatus,OperationalStatus,Size
Get-PhysicalDisk | Get-StorageReliabilityCounter | Select DeviceId,Temperature,Wear,ReadErrorsTotal,WriteErrorsTotal,PowerOnHours
Get-Disk | Select Number,FriendlyName,PartitionStyle,HealthStatus,OperationalStatus
Get-Volume | Where DriveLetter | Select DriveLetter,FileSystemLabel,FileSystem,HealthStatus,@{n='Libre_Go';e={[math]::Round($_.SizeRemaining/1GB,1)}},@{n='Total_Go';e={[math]::Round($_.Size/1GB,1)}}
Get-CimInstance Win32_DiskDrive | Select Model,Status,InterfaceType
manage-bde -status          # BitLocker (lecture)
```
## 3. Journaux d'événements récents (codes/sources seulement)
```powershell
$d=(Get-Date).AddDays(-3)
Get-WinEvent -FilterHashtable @{LogName='System';Level=1,2;StartTime=$d} -MaxEvents 50 | Select TimeCreated,Id,ProviderName,@{n='Msg';e={$_.Message.Split("`n")[0]}}
Get-WinEvent -FilterHashtable @{LogName='Application';Level=1,2;StartTime=$d} -MaxEvents 50 | Select TimeCreated,Id,ProviderName,@{n='Msg';e={$_.Message.Split("`n")[0]}}
Get-WinEvent -FilterHashtable @{LogName='System';Id=41,6008,1001;StartTime=(Get-Date).AddDays(-30)} -MaxEvents 20 | Select TimeCreated,Id,ProviderName   # arrêts brutaux / bugchecks
Get-WinEvent -FilterHashtable @{LogName='System';ProviderName='disk','Ntfs','volmgr';Level=1,2,3;StartTime=(Get-Date).AddDays(-30)} -MaxEvents 30 | Select TimeCreated,Id,ProviderName
```
## 4. Services
```powershell
Get-Service | Where {$_.StartType -eq 'Automatic' -and $_.Status -ne 'Running'} | Select Name,DisplayName,Status
Get-Service WinDefend,wuauserv,BITS,EventLog,Dnscache,mpssvc,W32Time,Spooler | Select Name,Status,StartType
```
## 5. Mises à jour
```powershell
Get-HotFix | Sort InstalledOn -Desc | Select -First 15 HotFixID,Description,InstalledOn
Get-WinEvent -FilterHashtable @{LogName='Microsoft-Windows-WindowsUpdateClient/Operational';Level=2,3;StartTime=(Get-Date).AddDays(-30)} -MaxEvents 20 | Select TimeCreated,Id,@{n='Msg';e={$_.Message.Split("`n")[0]}}
Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired' -ErrorAction SilentlyContinue
Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending'
```
## 6. Antivirus / Defender
```powershell
Get-MpComputerStatus | Select AMServiceEnabled,AntivirusEnabled,RealTimeProtectionEnabled,AntivirusSignatureLastUpdated,AntivirusSignatureAge,QuickScanEndTime,FullScanEndTime
Get-MpThreatDetection | Select -First 10 InitialDetectionTime,ThreatID,ActionSuccess,Resources    # peut citer des chemins : ne pas détailler
Get-CimInstance -Namespace root/SecurityCenter2 -ClassName AntiVirusProduct | Select displayName,productState
```
## 7. Pare-feu
```powershell
Get-NetFirewallProfile | Select Name,Enabled,DefaultInboundAction,DefaultOutboundAction
Get-NetFirewallRule -Enabled True -Direction Inbound -Action Allow | Select -First 40 DisplayName,Profile
```
## 8. Réseau / DNS
```powershell
Get-NetAdapter | Select Name,InterfaceDescription,Status,LinkSpeed,MacAddress
Get-NetIPConfiguration | Select InterfaceAlias,IPv4Address,IPv4DefaultGateway,DnsServer
Get-DnsClientServerAddress -AddressFamily IPv4 | Select InterfaceAlias,ServerAddresses
Test-NetConnection 1.1.1.1 -InformationLevel Quiet
Resolve-DnsName microsoft.com -Type A | Select Name,IPAddress
Test-NetConnection windowsupdate.microsoft.com -Port 443 | Select ComputerName,TcpTestSucceeded
netsh winhttp show proxy
Get-NetConnectionProfile | Select Name,InterfaceAlias,NetworkCategory
```
## 9. Pilotes
```powershell
Get-CimInstance Win32_PnPEntity | Where {$_.ConfigManagerErrorCode -ne 0} | Select Name,ConfigManagerErrorCode,DeviceID
Get-CimInstance Win32_PnPSignedDriver | Sort DriverDate | Select -First 25 DeviceName,DriverVersion,DriverDate,Manufacturer
```
## 10. Processus / charge
```powershell
Get-Process | Sort CPU -Desc | Select -First 10 Name,Id,@{n='CPU_s';e={[int]$_.CPU}},@{n='RAM_Mo';e={[int]($_.WorkingSet64/1MB)}}
Get-Process | Sort WorkingSet64 -Desc | Select -First 10 Name,Id,@{n='RAM_Mo';e={[int]($_.WorkingSet64/1MB)}}
Get-CimInstance Win32_OperatingSystem | Select @{n='RAM_libre_Mo';e={[int]($_.FreePhysicalMemory/1KB)}},@{n='RAM_totale_Mo';e={[int]($_.TotalVisibleMemorySize/1KB)}}
Get-Counter '\Processor(_Total)\% Processor Time','\PhysicalDisk(_Total)\% Disk Time' -SampleInterval 2 -MaxSamples 3
Get-CimInstance Win32_StartupCommand | Select Name,Command,Location
```
## 11. Plantages
```powershell
Get-WinEvent -FilterHashtable @{LogName='Application';Id=1000,1001,1002;StartTime=(Get-Date).AddDays(-14)} -MaxEvents 30 | Select TimeCreated,Id,ProviderName,@{n='Msg';e={$_.Message.Split("`n")[0..2] -join ' '}}
Get-ChildItem C:\Windows\Minidump -ErrorAction SilentlyContinue | Select Name,Length,LastWriteTime
Test-Path C:\Windows\MEMORY.DMP
Get-WinEvent -FilterHashtable @{LogName='System';Id=1001;ProviderName='Microsoft-Windows-WER-SystemErrorReporting'} -MaxEvents 5 | Select TimeCreated,@{n='Msg';e={$_.Message.Split("`n")[0]}}
Get-WinEvent -LogName 'Microsoft-Windows-Diagnostics-Performance/Operational' -MaxEvents 10 -ErrorAction SilentlyContinue | Where Id -eq 100 | Select TimeCreated,@{n='Msg';e={$_.Message.Split("`n")[0]}}   # temps de démarrage
```
## 12. Santé du système de fichiers Windows (lecture)
```powershell
dism /Online /Cleanup-Image /CheckHealth      # lecture seule (PAS /ScanHealth ni /RestoreHealth sans accord : long, charge disque)
Get-ComputerRestorePoint | Select -Last 5 CreationTime,Description
powercfg /a                                   # états de veille disponibles (lecture)
```
