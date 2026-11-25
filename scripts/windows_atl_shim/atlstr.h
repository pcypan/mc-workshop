// Minimal ATL-compatible CA2W / CW2A shim for flutter_secure_storage_windows.
//
// The plugin only uses these two conversion helpers (see its .cpp):
//   CA2W(utf8_or_ansi.c_str()).m_psz   -> wchar_t* for CredReadW / CredEnumerateW
//   CW2A(wchar_t*) implicitly -> std::string
// The stock versions live in <atlstr.h> (Visual Studio ATL component), which is
// missing from the minimal VS BuildTools install on this machine. This header
// implements the exact subset with Win32 APIs so no ATL component is required.
//
// Note: this is a build-environment shim, not a fork of the plugin. It is
// applied by scripts/patch_secure_storage_atl.py and does not touch app code.

#ifndef MCWORKSHOP_ATLSTR_SHIM_H_
#define MCWORKSHOP_ATLSTR_SHIM_H_

#include <windows.h>

#include <cstddef>
#include <string>
#include <vector>

namespace mc_atl_shim_detail {

inline std::wstring AtoW(const char* src, UINT codepage) {
  if (src == nullptr) return std::wstring();
  const int n = MultiByteToWideChar(codepage, 0, src, -1, nullptr, 0);
  if (n <= 0) return std::wstring();
  std::wstring out(static_cast<std::size_t>(n), L'\0');
  MultiByteToWideChar(codepage, 0, src, -1, &out[0], n);
  out.resize(static_cast<std::size_t>(n - 1));
  return out;
}

inline std::string WtoA(const wchar_t* src, UINT codepage) {
  if (src == nullptr) return std::string();
  const int n = WideCharToMultiByte(codepage, 0, src, -1, nullptr, 0, nullptr, nullptr);
  if (n <= 0) return std::string();
  std::string out(static_cast<std::size_t>(n), '\0');
  WideCharToMultiByte(codepage, 0, src, -1, &out[0], n, nullptr, nullptr);
  out.resize(static_cast<std::size_t>(n - 1));
  return out;
}

}  // namespace mc_atl_shim_detail

// UTF-8 -> UTF-16. The plugin only feeds ASCII/UTF-8 strings, so CP_UTF8 is
// the correct codepage (ATL's CA2W defaults to the process ANSI codepage, but
// our inputs are all ASCII literals / keys, where the two coincide).
class CA2W {
 public:
  explicit CA2W(const char* s)
      : m_psz(nullptr), buf_(mc_atl_shim_detail::AtoW(s, CP_UTF8)) {
    // buf_ is declared after m_psz, so members initialize in this order too.
    // Assign in the body (not the init list) to avoid reading an unbuilt buf_.
    m_psz = const_cast<wchar_t*>(buf_.c_str());
  }
  CA2W(const CA2W&) = delete;
  CA2W& operator=(const CA2W&) = delete;
  wchar_t* m_psz;

 private:
  std::wstring buf_;
};

// UTF-16 -> UTF-8. Implicit conversion to std::string mirrors ATL's CW2A so
// `std::string s = CW2A(w);` compiles unchanged.
class CW2A {
 public:
  explicit CW2A(const wchar_t* s) : buf_(mc_atl_shim_detail::WtoA(s, CP_UTF8)) {}
  operator std::string() const { return buf_; }
  const char* m_psz() const { return buf_.c_str(); }

 private:
  std::string buf_;
};

#endif  // MCWORKSHOP_ATLSTR_SHIM_H_
