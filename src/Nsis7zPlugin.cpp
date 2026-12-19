// Nsis7zPlugin.cpp - NSIS entry points of the nsis7z plug-in.
//
// Exports Extract, ExtractWithDetails and ExtractWithCallback with the calling
// convention and stack behaviour of the original Nsis7z plug-in: the archive
// path (and the details format or callback address) are popped from the NSIS
// stack, items are extracted into $OUTDIR, nothing is pushed back and the
// NSIS error flag is left untouched.
//
// The structures below mirror the NSIS plug-in ABI (Contrib/ExDLL/api.h and
// pluginapi.h, NSIS 3.13, zlib licence). The x86-ansi variant is built with
// NSIS7Z_ANSI defined; all other variants use UTF-16 strings.

#include "StdAfx.h"

#include "../../../Common/MyWindows.h"
#include "../../../Common/MyString.h"

#include <commctrl.h>

#include "Nsis7zExtract.h"

#ifdef NSIS7Z_ANSI
typedef char NsisChar;
#else
typedef wchar_t NsisChar;
#endif

struct NsisStackItem
{
  NsisStackItem *next;
  NsisChar text[1];
};

struct NsisExtraParameters
{
  void *execFlags;
  int (__stdcall *ExecuteCodeSegment)(int, HWND);
  void *validateFilename;
  void *registerPluginCallback;
};

static const int kNsisVarOutDir = 22;      // INST_OUTDIR
static const int kIdProgress = 1004;       // progress bar of the instfiles page
static const int kIdIntroText = 1006;      // status text of the instfiles page
static const int kNsisProgressMax = 30000; // range NSIS sets on that progress bar

static unsigned g_stringSize;
static NsisStackItem **g_stackTop;
static NsisExtraParameters *g_extra;
static HWND g_progressBar;
static HWND g_introText;
static int g_lastPos;
static int g_callbackSegment;
static UString g_detailsFormat;

static UString ToUnicode(const NsisChar *s)
{
#ifdef NSIS7Z_ANSI
  UString res;
  const int len = MultiByteToWideChar(CP_ACP, 0, s, -1, NULL, 0);
  if (len > 1)
  {
    wchar_t *buf = res.GetBuf((unsigned)len);
    MultiByteToWideChar(CP_ACP, 0, s, -1, buf, len);
    res.ReleaseBuf_CalcLen((unsigned)len);
  }
  return res;
#else
  return UString(s);
#endif
}

static bool PopString(UString &dest)
{
  NsisStackItem *item = *g_stackTop;
  if (!item)
    return false;
  dest = ToUnicode(item->text);
  *g_stackTop = item->next;
  GlobalFree((HGLOBAL)item);
  return true;
}

static void PushDecimal(UInt64 value)
{
  char digits[24];
  unsigned n = 0;
  do
  {
    digits[n++] = (char)('0' + (unsigned)(value % 10));
    value /= 10;
  }
  while (value != 0);

  NsisStackItem *item = (NsisStackItem *)GlobalAlloc(GPTR,
      sizeof(NsisStackItem) + g_stringSize * sizeof(NsisChar));
  if (!item)
    return;
  unsigned i = 0;
  while (n != 0 && i + 1 < g_stringSize)
    item->text[i++] = (NsisChar)digits[--n];
  item->text[i] = 0;
  item->next = *g_stackTop;
  *g_stackTop = item;
}

static int ParseInt(const UString &s)
{
  unsigned i = 0;
  bool negative = false;
  if (i < s.Len() && (s[i] == L'-' || s[i] == L'+'))
    negative = (s[i++] == L'-');
  int value = 0;
  for (; i < s.Len() && s[i] >= L'0' && s[i] <= L'9'; i++)
    value = value * 10 + (int)(s[i] - L'0');
  return negative ? -value : value;
}

static int ProgressPos(UInt64 completed, UInt64 total)
{
  if (total == 0)
    return 0;
  if (completed >= total)
    return kNsisProgressMax;
  return (int)((completed * kNsisProgressMax) / total);
}

static void SetProgressBar(int pos)
{
  if (pos != g_lastPos)
  {
    g_lastPos = pos;
    if (g_progressBar)
      SendMessage(g_progressBar, PBM_SETPOS, (WPARAM)pos, 0);
  }
}

static void SimpleProgress(UInt64 completed, UInt64 total)
{
  SetProgressBar(ProgressPos(completed, total));
}

static void CallbackProgress(UInt64 completed, UInt64 total)
{
  if (total != 0 && g_extra && g_callbackSegment > 0)
  {
    PushDecimal(total);
    PushDecimal(completed);
    g_extra->ExecuteCodeSegment(g_callbackSegment - 1, 0);
  }
  SetProgressBar(ProgressPos(completed, total));
}

static void DetailsProgress(UInt64 completed, UInt64 total)
{
  const int pos = ProgressPos(completed, total);
  if (total != 0 && g_introText)
  {
    wchar_t progressText[64];
    wsprintfW(progressText, L"%d%% (%d / %d MB)", pos / 300,
        (int)(completed / (1024 * 1024)), (int)(total / (1024 * 1024)));
    wchar_t *line = new wchar_t[g_detailsFormat.Len() + 64 + 1024];
    wsprintfW(line, g_detailsFormat.Ptr(), progressText);
    SetWindowTextW(g_introText, line);
    delete []line;
  }
  SetProgressBar(pos);
}

// Common prologue: records the NSIS context, finds the progress controls of
// the instfiles page, pops the archive path and reads $OUTDIR.
static bool Begin(HWND hwndParent, int stringSize, NsisChar *variables,
    NsisStackItem **stackTop, NsisExtraParameters *extra,
    UString &archive, UString &outDir)
{
  g_stringSize = (unsigned)stringSize;
  g_stackTop = stackTop;
  g_extra = extra;
  g_lastPos = -1;
  const HWND page = FindWindowEx(hwndParent, NULL, TEXT("#32770"), NULL);
  g_progressBar = page ? GetDlgItem(page, kIdProgress) : NULL;
  g_introText = page ? GetDlgItem(page, kIdIntroText) : NULL;
  outDir = ToUnicode(variables + (size_t)kNsisVarOutDir * g_stringSize);
  return PopString(archive);
}

extern "C" void __cdecl Extract(HWND hwndParent, int stringSize, NsisChar *variables,
    NsisStackItem **stackTop, NsisExtraParameters *extra)
{
  UString archive, outDir;
  if (Begin(hwndParent, stringSize, variables, stackTop, extra, archive, outDir))
    Nsis7z_Extract(archive, outDir, SimpleProgress);
}

extern "C" void __cdecl ExtractWithDetails(HWND hwndParent, int stringSize, NsisChar *variables,
    NsisStackItem **stackTop, NsisExtraParameters *extra)
{
  UString archive, outDir;
  if (!Begin(hwndParent, stringSize, variables, stackTop, extra, archive, outDir))
    return;
  if (!PopString(g_detailsFormat))
    return;
  Nsis7z_Extract(archive, outDir, DetailsProgress);
  g_detailsFormat.Empty();
}

extern "C" void __cdecl ExtractWithCallback(HWND hwndParent, int stringSize, NsisChar *variables,
    NsisStackItem **stackTop, NsisExtraParameters *extra)
{
  UString archive, outDir;
  if (!Begin(hwndParent, stringSize, variables, stackTop, extra, archive, outDir))
    return;
  UString callback;
  if (!PopString(callback))
    return;
  g_callbackSegment = ParseInt(callback);
  Nsis7z_Extract(archive, outDir, CallbackProgress);
  g_callbackSegment = 0;
}

extern "C" BOOL WINAPI DllMain(HINSTANCE, DWORD, LPVOID)
{
  return TRUE;
}
