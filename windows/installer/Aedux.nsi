Unicode true
RequestExecutionLevel user

!include "LogicLib.nsh"
!include "WinVer.nsh"
!include "x64.nsh"

!define UNINSTALL_KEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\Aedux"

Name "Aedux"
OutFile "${AEDUX_PACKAGE}"
InstallDir "$LOCALAPPDATA\Programs\Aedux"
!ifndef AEDUX_INSTALLER_ICON
  !define AEDUX_INSTALLER_ICON "..\runner\resources\app_icon.ico"
!endif
Icon "${AEDUX_INSTALLER_ICON}"
UninstallIcon "${AEDUX_INSTALLER_ICON}"
VIProductVersion "${AEDUX_FILE_VERSION}"
VIAddVersionKey "ProductName" "Aedux"
VIAddVersionKey "FileDescription" "Aedux Setup"
VIAddVersionKey "CompanyName" "Aedux"
VIAddVersionKey "FileVersion" "${AEDUX_FILE_VERSION}"
VIAddVersionKey "ProductVersion" "${AEDUX_DISPLAY_VERSION}"
VIAddVersionKey "LegalCopyright" "Aedux"

Page instfiles
UninstPage uninstConfirm
UninstPage instfiles

!macro UseCurrentUser
  SetShellVarContext current
  SetRegView 64
  StrCpy $INSTDIR "$LOCALAPPDATA\Programs\Aedux"
!macroend

!macro EnsureAppClosed
  FindWindow $0 "FLUTTER_RUNNER_WIN32_WINDOW" "Aedux"
  ${If} $0 != 0
    SetErrorLevel 1
    MessageBox MB_OK|MB_ICONEXCLAMATION "Close Aedux and run setup again." /SD IDOK
    Abort
  ${EndIf}
!macroend

!macro EnsureInstallerExclusive
  System::Call 'kernel32::SetLastError(i 0)'
  System::Call 'kernel32::CreateMutexW(p 0, i 0, w "Local\AeduxInstaller") p .r0 ?e'
  Pop $1
  ${If} $0 == 0
  ${OrIf} $1 == 183
    SetErrorLevel 1
    MessageBox MB_OK|MB_ICONEXCLAMATION "Close the other Aedux installer and try again." /SD IDOK
    Abort
  ${EndIf}
!macroend

Function .onInit
  ${IfNot} ${AtLeastBuild} 22000
  ${OrIfNot} ${IsNativeAMD64}
  ${OrIf} ${IsServerOS}
    SetErrorLevel 1
    MessageBox MB_OK|MB_ICONSTOP "Aedux requires Windows 11 on an x64 PC." /SD IDOK
    Abort
  ${EndIf}
  !insertmacro UseCurrentUser
  !insertmacro EnsureInstallerExclusive
FunctionEnd

Function un.onInit
  !insertmacro UseCurrentUser
  !insertmacro EnsureInstallerExclusive
FunctionEnd

Section "Aedux"
  !insertmacro EnsureAppClosed
  SetOutPath "$INSTDIR"

  ${If} ${FileExists} "$INSTDIR\app-previous\*.*"
    ${IfNot} ${FileExists} "$INSTDIR\app\*.*"
      ClearErrors
      Rename "$INSTDIR\app-previous" "$INSTDIR\app"
      IfErrors cannotInstall
    ${EndIf}
    RMDir /r "$INSTDIR\app-previous"
  ${EndIf}

  RMDir /r "$INSTDIR\app-new"
  ClearErrors
  SetOutPath "$INSTDIR\app-new"
  SetOverwrite on
  File /r "${AEDUX_PAYLOAD}\*"
  WriteUninstaller "$INSTDIR\app-new\Uninstall.exe"
  IfErrors cannotInstall
  SetOutPath "$INSTDIR"

  !insertmacro EnsureAppClosed
  ${If} ${FileExists} "$INSTDIR\app\*.*"
    ClearErrors
    Rename "$INSTDIR\app" "$INSTDIR\app-previous"
    IfErrors cannotInstall
  ${EndIf}

  ClearErrors
  Rename "$INSTDIR\app-new" "$INSTDIR\app"
  ${If} ${Errors}
    ${If} ${FileExists} "$INSTDIR\app-previous\*.*"
      Rename "$INSTDIR\app-previous" "$INSTDIR\app"
    ${EndIf}
    Goto cannotInstall
  ${EndIf}

  RMDir /r "$INSTDIR\app-previous"
  SetOutPath "$INSTDIR\app"
  CreateShortCut "$SMPROGRAMS\Aedux.lnk" "$INSTDIR\app\aedux.exe"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayName" "Aedux"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayVersion" "${AEDUX_DISPLAY_VERSION}"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "Publisher" "Aedux"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "InstallLocation" "$INSTDIR\app"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayIcon" "$INSTDIR\app\aedux.exe"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "UninstallString" '"$INSTDIR\app\Uninstall.exe"'
  WriteRegDWORD HKCU "${UNINSTALL_KEY}" "NoModify" 1
  WriteRegDWORD HKCU "${UNINSTALL_KEY}" "NoRepair" 1
  Goto finish

cannotInstall:
  SetOutPath "$INSTDIR"
  RMDir /r "$INSTDIR\app-new"
  SetErrorLevel 1
  MessageBox MB_OK|MB_ICONSTOP "Aedux could not be installed. Close the app, check available disk space, and try again." /SD IDOK
  Abort
finish:
SectionEnd

Section "Uninstall"
  !insertmacro EnsureAppClosed
  SetOutPath "$LOCALAPPDATA\Programs"
  ClearErrors
  RMDir /r "$INSTDIR\app"
  IfErrors cannotUninstall
  RMDir /r "$INSTDIR\app-new"
  RMDir /r "$INSTDIR\app-previous"
  RMDir "$INSTDIR"
  Delete "$SMPROGRAMS\Aedux.lnk"
  DeleteRegKey HKCU "${UNINSTALL_KEY}"
  Goto finish

cannotUninstall:
  SetErrorLevel 1
  MessageBox MB_OK|MB_ICONSTOP "Aedux could not be removed. Close the app and try again." /SD IDOK
  Abort
finish:
SectionEnd
