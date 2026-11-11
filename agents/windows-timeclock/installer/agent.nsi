; ICT Asyst Agent: one setup .exe (NSIS, zlib licence, https://nsis.sourceforge.io).
; Build with build.sh (Linux or Windows with makensis). Values come from build.sh as /D defines.
Unicode true
!ifndef VERSION
  !error "VERSION not defined"
!endif
!define APPNAME "ICT Asyst Agent"
; Up to 1.1.0 it installed to ...\ICTAsyst\Timeclock (shown as "ICT Asyst Timeclock" up to 1.0.2).
; Install-Agent.ps1 removes the old tasks, uninstall entry and files; this script leaves a hand-over
; Timeclock.ps1 there so a running older tray app restarts into the new one.
!define OLDNAME "ICT Asyst Timeclock"
!define OLDDIR "$PROGRAMFILES64\ICTAsyst\Timeclock"
!define UNINSTKEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\ICTAsystAgent"
!define PS '"$WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass'
!define TARGET '--headless "$WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File "$INSTDIR\Agent.ps1" -Watch'

Name "${APPNAME}"
OutFile "${OUTFILE}"
InstallDir "$PROGRAMFILES64\ICTAsyst\Agent"
RequestExecutionLevel admin
SetCompressor /SOLID lzma
VIProductVersion "${VERSION}.0"
VIAddVersionKey "ProductName" "${APPNAME}"
VIAddVersionKey "CompanyName" "ICT Asyst (Pvt) Ltd"
VIAddVersionKey "FileDescription" "${APPNAME} setup"
VIAddVersionKey "FileVersion" "${VERSION}"
VIAddVersionKey "ProductVersion" "${VERSION}"
VIAddVersionKey "LegalCopyright" "ICT Asyst (Pvt) Ltd"

!include MUI2.nsh
!include x64.nsh
!include LogicLib.nsh

!define MUI_ABORTWARNING
!define MUI_ICON "agent.ico"
!define MUI_UNICON "agent.ico"
!define MUI_WELCOMEPAGE_TITLE "${APPNAME} ${VERSION}"
!define MUI_WELCOMEPAGE_TEXT "This installs the ICT Asyst Agent. After setup, sign in from the tray icon with your work Microsoft account and use Clock in / Clock out.$\r$\n$\r$\nNothing is recorded while you are clocked out. The next page says exactly what is recorded."
!insertmacro MUI_PAGE_WELCOME
!define MUI_LICENSEPAGE_TEXT_TOP "Please read what the ICT Asyst Agent records."
!define MUI_LICENSEPAGE_CHECKBOX
!define MUI_LICENSEPAGE_CHECKBOX_TEXT "I have read this notice and agree to the ICT Asyst Agent being installed on my computer"
!insertmacro MUI_PAGE_LICENSE "${NOTICE}"
!insertmacro MUI_PAGE_INSTFILES
!define MUI_FINISHPAGE_RUN
!define MUI_FINISHPAGE_RUN_TEXT "Start ICT Asyst Agent now"
!define MUI_FINISHPAGE_RUN_FUNCTION StartTray
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "English"

Function .onInit
  ${IfNot} ${RunningX64}
    MessageBox MB_ICONSTOP "${APPNAME} needs 64-bit Windows 10 or 11."
    Abort
  ${EndIf}
  SetRegView 64
FunctionEnd

Function un.onInit
  SetRegView 64
FunctionEnd

Function StartTray
  ; explorer.exe opens the shortcut as the signed-in user, not as administrator.
  Exec '"$WINDIR\explorer.exe" "$INSTDIR\ICT Asyst Agent.lnk"'
FunctionEnd

Section "Install"
  ${DisableX64FSRedirection}
  SetOutPath "$INSTDIR"
  File "..\Agent.ps1"
  File "..\Install-Agent.ps1"
  File "..\Uninstall-Agent.ps1"
  File "agent.ico"
  File /oname=STAFF-NOTICE.txt "${NOTICE}"
!ifdef AWSETUP
  File /oname=activitywatch-setup.exe "${AWSETUP}"
  !define AWARG ' -ActivityWatchSetup "$INSTDIR\activitywatch-setup.exe"'
!else
  !define AWARG ''
!endif

  DetailPrint "Setting up scheduled tasks and settings..."
  nsExec::ExecToLog '${PS} -File "$INSTDIR\Install-Agent.ps1" -Server "${SERVER}" -TenantId "${TENANT}" -ClientId "${CLIENTID}" -TrackUsage${AWARG}'
  Pop $0
  ${If} $0 != 0
    DetailPrint "Set-up script failed ($0)."
    MessageBox MB_ICONSTOP "ICT Asyst Agent could not be set up (code $0). Please send a screenshot of this window to IT." /SD IDOK
    SetErrorLevel 2
    Abort
  ${EndIf}
  Delete "$INSTDIR\activitywatch-setup.exe"

  ; version.txt last: a running tray app restarts itself when it sees the new version.
  FileOpen $1 "$INSTDIR\version.txt" w
  FileWrite $1 "${VERSION}"
  FileClose $1

  CreateShortCut "$INSTDIR\ICT Asyst Agent.lnk" "$WINDIR\System32\conhost.exe" '${TARGET}' "$INSTDIR\agent.ico"
  SetShellVarContext all
  Delete "$SMPROGRAMS\${OLDNAME}.lnk"
  CreateShortCut "$SMPROGRAMS\${APPNAME}.lnk" "$WINDIR\System32\conhost.exe" '${TARGET}' "$INSTDIR\agent.ico"

  ; A tray app from 1.1.0 or older may still be running from the old folder. Its Timeclock.ps1 becomes
  ; a hand-over to Agent.ps1, and the version change there makes that tray app restart through it.
  ${If} ${FileExists} "${OLDDIR}\Timeclock.ps1"
    SetOutPath "${OLDDIR}"
    File /oname=Timeclock.ps1 "handover.ps1"
    FileOpen $1 "${OLDDIR}\version.txt" w
    FileWrite $1 "${VERSION}"
    FileClose $1
    SetOutPath "$INSTDIR"
  ${EndIf}

  WriteUninstaller "$INSTDIR\Uninstall.exe"
  WriteRegStr HKLM "${UNINSTKEY}" "DisplayName" "${APPNAME}"
  WriteRegStr HKLM "${UNINSTKEY}" "DisplayVersion" "${VERSION}"
  WriteRegStr HKLM "${UNINSTKEY}" "Publisher" "ICT Asyst (Pvt) Ltd"
  WriteRegStr HKLM "${UNINSTKEY}" "DisplayIcon" "$INSTDIR\agent.ico"
  WriteRegStr HKLM "${UNINSTKEY}" "InstallLocation" "$INSTDIR"
  WriteRegStr HKLM "${UNINSTKEY}" "UninstallString" '"$INSTDIR\Uninstall.exe"'
  WriteRegStr HKLM "${UNINSTKEY}" "QuietUninstallString" '"$INSTDIR\Uninstall.exe" /S'
  WriteRegDWORD HKLM "${UNINSTKEY}" "NoModify" 1
  WriteRegDWORD HKLM "${UNINSTKEY}" "NoRepair" 1
  ${EnableX64FSRedirection}
SectionEnd

Section "Uninstall"
  ${DisableX64FSRedirection}
  nsExec::ExecToLog '${PS} -File "$INSTDIR\Uninstall-Agent.ps1"'
  Pop $0
  Delete "$INSTDIR\Agent.ps1"
  Delete "$INSTDIR\Install-Agent.ps1"
  Delete "$INSTDIR\Uninstall-Agent.ps1"
  Delete "$INSTDIR\STAFF-NOTICE.txt"
  Delete "$INSTDIR\version.txt"
  Delete "$INSTDIR\agent.ico"
  Delete "$INSTDIR\ICT Asyst Agent.lnk"
  Delete "$INSTDIR\Uninstall.exe"
  RMDir "$INSTDIR"
  RMDir /r "${OLDDIR}"
  RMDir "$PROGRAMFILES64\ICTAsyst"
  SetShellVarContext all
  Delete "$SMPROGRAMS\${APPNAME}.lnk"
  Delete "$SMPROGRAMS\${OLDNAME}.lnk"
  DeleteRegKey HKLM "${UNINSTKEY}"
  ${EnableX64FSRedirection}
SectionEnd
