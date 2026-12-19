; Installs a 7z archive with the bundled nsis7z plug-in and records whether the
; NSIS stack and error flag survived each call.
; makensis -DARCHIVE=<path> -DOUTFILE=<exe> [-DANSI] smoke.nsi
!ifdef ANSI
Unicode false
!else
Unicode true
!endif
Name "nsis7z smoke"
OutFile "${OUTFILE}"
RequestExecutionLevel user
SilentInstall silent
InstallDir "$TEMP\nsis7z-smoke"

Function ProgressCallback
  Pop $R8 ; completed
  Pop $R9 ; total
  IntOp $R7 $R7 + 1
FunctionEnd

Section
  InitPluginsDir
  File "/oname=$PLUGINSDIR\payload.7z" "${ARCHIVE}"
  FileOpen $9 "$INSTDIR.result.txt" w

  ; Extract: the stack must still hold the sentinel and the error flag stays clear.
  SetOutPath "$INSTDIR\extract"
  Push "sentinel-1"
  ClearErrors
  Nsis7z::Extract "$PLUGINSDIR\payload.7z"
  IfErrors 0 +2
    FileWrite $9 "extract-error-flag-set$\r$\n"
  Pop $0
  FileWrite $9 "extract-stack=$0$\r$\n"

  SetOutPath "$INSTDIR\details"
  Push "sentinel-2"
  Nsis7z::ExtractWithDetails "$PLUGINSDIR\payload.7z" "Installing %s..."
  Pop $0
  FileWrite $9 "details-stack=$0$\r$\n"

  SetOutPath "$INSTDIR\callback"
  StrCpy $R7 0
  GetFunctionAddress $1 ProgressCallback
  Push "sentinel-3"
  Nsis7z::ExtractWithCallback "$PLUGINSDIR\payload.7z" $1
  Pop $0
  FileWrite $9 "callback-stack=$0$\r$\n"
  FileWrite $9 "callback-calls=$R7$\r$\n"
  FileClose $9
SectionEnd
