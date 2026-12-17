#include "RarBridge.h"

#include <clocale>
#include <cstdlib>
#include <cstring>
#include <cwchar>
#include <memory>
#include <string>
#include <sys/sysctl.h>

#ifndef _UNIX
#define _UNIX
#endif
#include "../vendor/unrar/dll.hpp"

namespace {

struct Context {
  std::wstring password;
  bool hasPassword = false;
  bool askedPassword = false;
  bool cancelled = false;
  bool extracting = false;
  std::string missingVolume;
  uint64_t done = 0;
  uint64_t total = 0;
  rx_progress progress = nullptr;
  void *progressCtx = nullptr;
};

std::wstring widen(const char *s) {
  size_t n = mbstowcs(nullptr, s, 0);
  if (n == (size_t)-1) return L"";
  std::wstring w(n, L'\0');
  mbstowcs(&w[0], s, n);
  return w;
}

std::string narrow(const wchar_t *w) {
  size_t n = wcstombs(nullptr, w, 0);
  if (n == (size_t)-1) return "";
  std::string s(n, '\0');
  wcstombs(&s[0], w, n);
  return s;
}

uint64_t physicalMemory() {
  uint64_t size = 0;
  size_t len = sizeof size;
  return sysctlbyname("hw.memsize", &size, &len, nullptr, 0) == 0 ? size : 0;
}

int CALLBACK callback(UINT msg, LPARAM user, LPARAM p1, LPARAM p2) {
  Context &c = *reinterpret_cast<Context *>(user);
  switch (msg) {
    case UCM_NEEDPASSWORDW: {
      c.askedPassword = true;
      if (!c.hasPassword || p2 <= 0) return -1;
      wcsncpy(reinterpret_cast<wchar_t *>(p1), c.password.c_str(), (size_t)p2 - 1);
      reinterpret_cast<wchar_t *>(p1)[p2 - 1] = 0;
      return 1;
    }
    case UCM_CHANGEVOLUMEW:
      if (p2 == RAR_VOL_ASK) {
        c.missingVolume = narrow(reinterpret_cast<const wchar_t *>(p1));
        return -1;
      }
      return 1;
    case UCM_PROCESSDATA:
      if (c.extracting) {
        c.done += (uint64_t)p2;
        if (c.progress && !c.progress(c.done, c.total, c.progressCtx)) {
          c.cancelled = true;
          return -1;
        }
      }
      return 1;
    case UCM_LARGEDICT:  // p1 = dictionary size in KB
      return (uint64_t)p1 * 1024 < physicalMemory() ? 1 : 0;
  }
  return 0;
}

struct Pass {
  Context &c;
  std::string lastFile;
  bool lastEncrypted = false;
  bool lastIsOldFormat = false;

  explicit Pass(Context &ctx) : c(ctx) {}

  rx_status status(int code) const {
    if (c.cancelled) return RX_CANCELLED;
    if (!c.missingVolume.empty()) return RX_MISSING_VOLUME;
    if (c.askedPassword && !c.hasPassword) return RX_NEED_PASSWORD;
    switch (code) {
      case ERAR_SUCCESS:
      case ERAR_END_ARCHIVE: return RX_OK;
      case ERAR_MISSING_PASSWORD: return RX_NEED_PASSWORD;
      case ERAR_BAD_PASSWORD: return RX_WRONG_PASSWORD;
      case ERAR_BAD_DATA:
        // RAR 4 and older has no password check value: a wrong password shows up as bad data.
        return c.askedPassword && (lastFile.empty() || (lastEncrypted && lastIsOldFormat))
                   ? RX_WRONG_PASSWORD : RX_CORRUPT;
      case ERAR_BAD_ARCHIVE:
      case ERAR_UNKNOWN_FORMAT: return RX_NOT_RAR;
      case ERAR_EOPEN:
      case ERAR_EREAD: return RX_CANNOT_READ;
      case ERAR_ECREATE:
      case ERAR_EWRITE:
      case ERAR_ECLOSE: return RX_CANNOT_WRITE;
      case ERAR_NO_MEMORY:
      case ERAR_LARGE_DICT: return RX_NO_MEMORY;
      default: return RX_UNKNOWN;
    }
  }

  // With `dest` == nullptr only walks the headers, to learn the total size and
  // to find a missing volume or password before anything is written.
  rx_status run(const char *archive, const wchar_t *dest) {
    c.extracting = dest != nullptr;
    RAROpenArchiveDataEx open{};
    open.ArcName = const_cast<char *>(archive);
    open.OpenMode = dest ? RAR_OM_EXTRACT : RAR_OM_LIST;
    open.Callback = callback;
    open.UserData = reinterpret_cast<LPARAM>(&c);
    HANDLE h = RAROpenArchiveEx(&open);
    if (!h || open.OpenResult != ERAR_SUCCESS) {
      if (h) RARCloseArchive(h);
      return status(open.OpenResult ? open.OpenResult : ERAR_UNKNOWN);
    }

    rx_status result = RX_OK;
    auto header = std::make_unique<RARHeaderDataEx>();
    for (;;) {
      memset(header.get(), 0, sizeof *header);
      int code = RARReadHeaderEx(h, header.get());
      if (code == ERAR_END_ARCHIVE) break;
      if (code != ERAR_SUCCESS) { result = status(code); break; }

      lastFile = narrow(header->FileNameW);
      lastEncrypted = header->Flags & RHDF_ENCRYPTED;
      lastIsOldFormat = header->UnpVer < 50;
      if (!dest) {
        c.total += (uint64_t)header->UnpSizeHigh << 32 | header->UnpSize;
        if (lastEncrypted && !c.hasPassword) { result = RX_NEED_PASSWORD; break; }
      }
      code = RARProcessFileW(h, dest ? RAR_EXTRACT : RAR_SKIP, const_cast<wchar_t *>(dest), nullptr);
      if (code != ERAR_SUCCESS) { result = status(code); break; }
      // Directories and empty files unpack no data, so give cancel a chance here too.
      if (dest && c.progress && !c.progress(c.done, c.total, c.progressCtx)) {
        result = RX_CANCELLED;
        break;
      }
    }
    RARCloseArchive(h);
    return result;
  }
};

}  // namespace

extern "C" rx_status rx_extract(const char *archive, const char *dest, const char *password,
                                rx_progress progress, void *ctx, char *detail, size_t detail_size) {
  setlocale(LC_CTYPE, "UTF-8");  // file names are converted with mbstowcs/wcstombs

  Context c;
  c.progress = progress;
  c.progressCtx = ctx;
  if (password) {
    c.password = widen(password);
    c.hasPassword = true;
  }

  Pass list(c);
  rx_status result = list.run(archive, nullptr);
  std::string info = list.lastFile;
  if (result == RX_OK) {
    c.askedPassword = false;
    Pass extract(c);
    result = extract.run(archive, widen(dest).c_str());
    info = extract.lastFile;
  }
  if (result == RX_MISSING_VOLUME) info = c.missingVolume;
  if (detail && detail_size) strlcpy(detail, info.c_str(), detail_size);
  return result;
}
