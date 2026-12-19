// Nsis7zExtract.cpp - 7z extraction for the NSIS plug-in, built on the 7-Zip
// archive handler interface (see CPP/7zip/UI/Client7z/Client7z.cpp).

#include "StdAfx.h"

#include "../../../Common/MyWindows.h"
#include "../../../Common/MyInitGuid.h"
#include "../../../Common/MyString.h"

#include "../../../Windows/FileDir.h"
#include "../../../Windows/FileFind.h"
#include "../../../Windows/FileName.h"
#include "../../../Windows/PropVariant.h"

#include "../../Common/FileStreams.h"
// This file instantiates the interface GUIDs (MyInitGuid.h above), so it
// includes every interface header the linked 7-Zip code uses.
#include "../../ICoder.h"
#include "../../IPassword.h"
#include "../../Archive/IArchive.h"

#include "Nsis7zExtract.h"

using namespace NWindows;
using namespace NFile;
using namespace NDir;

// ArchiveExports.cpp matches archive class ids against this base id
// (defined in DllExports2.cpp, which the plug-in does not link).
Z7_DEFINE_GUID(CLSID_CArchiveHandler,
    k_7zip_GUID_Data1,
    k_7zip_GUID_Data2,
    k_7zip_GUID_Data3_Common,
    0x10, 0x00, 0x00, 0x01, 0x10, 0x00, 0x00, 0x00);

Z7_DEFINE_GUID(CLSID_Format7z,
    0x23170F69, 0x40C1, 0x278A, 0x10, 0x00, 0x00, 0x01, 0x10, 0x07, 0x00, 0x00);

STDAPI CreateArchiver(const GUID *clsid, const GUID *iid, void **outObject);

// Attributes that are safe to restore on extracted files. Directory,
// reparse-point and POSIX mode bits stored in the archive are ignored, so an
// archive can never make the plug-in create a link or a special file.
static const DWORD kRestorableAttrib =
    FILE_ATTRIBUTE_READONLY | FILE_ATTRIBUTE_HIDDEN | FILE_ATTRIBUTE_SYSTEM |
    FILE_ATTRIBUTE_ARCHIVE | FILE_ATTRIBUTE_NOT_CONTENT_INDEXED;

// Turns an item path into a relative Windows path. Rejects absolute paths,
// drive or stream names (':') and '..' components, so every item stays
// inside the output directory.
static bool MakeSafeRelativePath(const UString &src, UString &dest)
{
  dest.Empty();
  UString part;
  for (unsigned i = 0;; i++)
  {
    const wchar_t c = (i < src.Len()) ? src[i] : 0;
    if (c == 0 || c == L'/' || c == L'\\')
    {
      if (part.IsEqualTo("..") || part.Find(L':') >= 0)
        return false;
      if (!part.IsEmpty() && !part.IsEqualTo("."))
      {
        if (!dest.IsEmpty())
          dest.Add_Char(WCHAR_PATH_SEPARATOR);
        dest += part;
      }
      part.Empty();
      if (c == 0)
        break;
    }
    else
      part += c;
  }
  return !dest.IsEmpty();
}

class COpenCallback Z7_final:
  public IArchiveOpenCallback,
  public CMyUnknownImp
{
  Z7_IFACES_IMP_UNK_1(IArchiveOpenCallback)
};

Z7_COM7F_IMF(COpenCallback::SetTotal(const UInt64 *, const UInt64 *)) { return S_OK; }
Z7_COM7F_IMF(COpenCallback::SetCompleted(const UInt64 *, const UInt64 *)) { return S_OK; }

class CExtractCallback Z7_final:
  public IArchiveExtractCallback,
  public CMyUnknownImp
{
  Z7_IFACES_IMP_UNK_1(IArchiveExtractCallback)
  Z7_IFACE_COM7_IMP(IProgress)

  CMyComPtr<IInArchive> _archive;
  FString _outDir;
  Nsis7zProgress _progress;
  UInt64 _total;

  FString _diskPath;
  bool _isDir;
  bool _extracting;
  UInt32 _attrib;
  bool _attribDefined;
  FILETIME _mtime;
  bool _mtimeDefined;
  COutFileStream *_outStreamSpec;
  CMyComPtr<ISequentialOutStream> _outStream;

  HRESULT ReadItem(UInt32 index, UString &path);

public:
  int NumErrors;

  CExtractCallback(IInArchive *archive, const FString &outDir, Nsis7zProgress progress):
      _archive(archive), _outDir(outDir), _progress(progress), _total(0),
      _isDir(false), _extracting(false), _attrib(0), _attribDefined(false),
      _mtimeDefined(false), _outStreamSpec(NULL), NumErrors(0)
  {
    NName::NormalizeDirPathPrefix(_outDir);
  }
};

Z7_COM7F_IMF(CExtractCallback::SetTotal(UInt64 size))
{
  _total = size;
  if (_progress)
    _progress(0, _total);
  return S_OK;
}

Z7_COM7F_IMF(CExtractCallback::SetCompleted(const UInt64 *completeValue))
{
  if (_progress && completeValue)
    _progress(*completeValue, _total);
  return S_OK;
}

HRESULT CExtractCallback::ReadItem(UInt32 index, UString &path)
{
  {
    NCOM::CPropVariant prop;
    RINOK(_archive->GetProperty(index, kpidPath, &prop))
    if (prop.vt != VT_BSTR)
      return E_FAIL;
    path = prop.bstrVal;
  }
  {
    NCOM::CPropVariant prop;
    RINOK(_archive->GetProperty(index, kpidIsDir, &prop))
    _isDir = (prop.vt == VT_BOOL && prop.boolVal != VARIANT_FALSE);
  }
  {
    NCOM::CPropVariant prop;
    RINOK(_archive->GetProperty(index, kpidAttrib, &prop))
    _attribDefined = (prop.vt == VT_UI4);
    _attrib = _attribDefined ? prop.ulVal : 0;
    if (_attribDefined && (_attrib & FILE_ATTRIBUTE_DIRECTORY))
      _isDir = true;
  }
  {
    NCOM::CPropVariant prop;
    RINOK(_archive->GetProperty(index, kpidMTime, &prop))
    _mtimeDefined = (prop.vt == VT_FILETIME);
    if (_mtimeDefined)
      _mtime = prop.filetime;
  }
  return S_OK;
}

Z7_COM7F_IMF(CExtractCallback::GetStream(UInt32 index, ISequentialOutStream **outStream, Int32 askExtractMode))
{
  *outStream = NULL;
  _outStream.Release();
  _outStreamSpec = NULL;
  _diskPath.Empty();
  _extracting = false;

  if (askExtractMode != NArchive::NExtract::NAskMode::kExtract)
    return S_OK;

  UString itemPath;
  RINOK(ReadItem(index, itemPath))

  UString relPath;
  if (!MakeSafeRelativePath(itemPath, relPath))
  {
    // Unsafe or empty name: the item is skipped (its data is discarded).
    NumErrors++;
    return S_OK;
  }

  const FString fullPath = _outDir + us2fs(relPath);
  if (_isDir)
  {
    if (!CreateComplexDir(fullPath))
      NumErrors++;
    return S_OK;
  }

  const int slashPos = relPath.ReverseFind_PathSepar();
  if (slashPos >= 0)
    CreateComplexDir(_outDir + us2fs(relPath.Left((unsigned)slashPos)));

  NFind::CFileInfo fi;
  if (fi.Find(fullPath))
  {
    if (fi.IsDir() || !DeleteFileAlways(fullPath))
    {
      NumErrors++;
      return S_OK;
    }
  }

  COutFileStream *spec = new COutFileStream;
  CMyComPtr<ISequentialOutStream> streamLoc(spec);
  if (!spec->Create_ALWAYS(fullPath))
  {
    NumErrors++;
    return S_OK;
  }
  _outStreamSpec = spec;
  _outStream = streamLoc;
  _diskPath = fullPath;
  _extracting = true;
  *outStream = streamLoc.Detach();
  return S_OK;
}

Z7_COM7F_IMF(CExtractCallback::PrepareOperation(Int32))
{
  return S_OK;
}

Z7_COM7F_IMF(CExtractCallback::SetOperationResult(Int32 opRes))
{
  if (opRes != NArchive::NExtract::NOperationResult::kOK)
    NumErrors++;
  if (_outStream)
  {
    if (_mtimeDefined)
      _outStreamSpec->SetMTime(&_mtime);
    const HRESULT res = _outStreamSpec->Close();
    _outStream.Release();
    _outStreamSpec = NULL;
    if (res != S_OK)
      NumErrors++;
  }
  if (_extracting && _attribDefined && (_attrib & kRestorableAttrib) != 0)
    SetFileAttrib(_diskPath, _attrib & kRestorableAttrib);
  _extracting = false;
  return S_OK;
}

int Nsis7z_Extract(const wchar_t *archivePath, const wchar_t *outDir, Nsis7zProgress progress)
{
  try
  {
    CInFileStream *fileSpec = new CInFileStream;
    CMyComPtr<IInStream> file(fileSpec);
    if (!fileSpec->Open(us2fs(archivePath)))
      return -1;

    CMyComPtr<IInArchive> archive;
    if (CreateArchiver(&CLSID_Format7z, &IID_IInArchive, (void **)&archive) != S_OK || !archive)
      return -1;

    const UInt64 maxCheckStartPosition = 0;
    CMyComPtr<IArchiveOpenCallback> openCallback(new COpenCallback);
    if (archive->Open(file, &maxCheckStartPosition, openCallback) != S_OK)
      return -1;

    CExtractCallback *callbackSpec = new CExtractCallback(archive, us2fs(outDir), progress);
    CMyComPtr<IArchiveExtractCallback> callback(callbackSpec);
    const HRESULT res = archive->Extract(NULL, (UInt32)(Int32)-1, 0, callback);
    archive->Close();
    if (res != S_OK)
      return callbackSpec->NumErrors + 1;
    return callbackSpec->NumErrors;
  }
  catch (...)
  {
    return -1;
  }
}
