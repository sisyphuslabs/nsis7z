// Nsis7zExtract.h - archive extraction used by the NSIS entry points.

#ifndef NSIS7Z_EXTRACT_H
#define NSIS7Z_EXTRACT_H

#include "../../../Common/MyTypes.h"

typedef void (*Nsis7zProgress)(UInt64 completed, UInt64 total);

/* Extracts every item of the 7z archive at archivePath into outDir, keeping
   the stored relative paths and overwriting existing files. Returns the
   number of items that failed, or -1 when the archive cannot be read. */
int Nsis7z_Extract(const wchar_t *archivePath, const wchar_t *outDir, Nsis7zProgress progress);

#endif
