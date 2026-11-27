#include "extend_setup.h"

#include <objbase.h>
#include <shellapi.h>
#include <softpub.h>
#include <wincrypt.h>
#include <wintrust.h>

#include <array>
#include <cstring>
#include <memory>
#include <string>
#include <string_view>

#include "../virtual_display_driver/extend_setup_resources.h"

namespace aedux {
namespace {
#ifdef AEDUX_EXTEND_SIGNER_SHA256
constexpr std::string_view kPublisherHash = AEDUX_EXTEND_SIGNER_SHA256;
static_assert(kPublisherHash.size() == 64);
#else
constexpr std::string_view kPublisherHash;
#endif

using ScopedHandle = std::unique_ptr<void, decltype(&CloseHandle)>;

std::wstring HelperPath() {
  if (kPublisherHash.empty()) return {};
  std::wstring path(32768, L'\0');
  const DWORD length = GetModuleFileNameW(nullptr, path.data(),
                                           static_cast<DWORD>(path.size()));
  if (length == 0 || length >= path.size()) return {};
  path.resize(length);
  const auto directory_end = path.find_last_of(L'\\');
  if (directory_end == std::wstring::npos) return {};
  path.resize(directory_end + 1);
  path.append(L"install_aedux_display.exe");
  return path;
}

template <typename Function>
Function TrustFunction(HMODULE module, const char* name) {
  const auto address = GetProcAddress(module, name);
  Function function = nullptr;
  static_assert(sizeof(function) == sizeof(address));
  std::memcpy(&function, &address, sizeof(function));
  return function;
}

bool MatchesPublisher(HANDLE trust_state) {
  const HMODULE module = GetModuleHandleW(L"wintrust.dll");
  if (!module || !trust_state) return false;
  const auto provider_from_state = TrustFunction<decltype(&WTHelperProvDataFromStateData)>(
      module, "WTHelperProvDataFromStateData");
  const auto signer_from_chain = TrustFunction<decltype(&WTHelperGetProvSignerFromChain)>(
      module, "WTHelperGetProvSignerFromChain");
  auto* provider = provider_from_state ? provider_from_state(trust_state) : nullptr;
  const auto* signer = provider && signer_from_chain
      ? signer_from_chain(provider, 0, FALSE, 0)
      : nullptr;
  if (!signer || signer->csCertChain == 0 || !signer->pasCertChain[0].pCert) {
    return false;
  }

  std::array<BYTE, 32> fingerprint{};
  DWORD bytes = static_cast<DWORD>(fingerprint.size());
  if (!CertGetCertificateContextProperty(signer->pasCertChain[0].pCert,
          CERT_SHA256_HASH_PROP_ID, fingerprint.data(), &bytes) ||
      bytes != fingerprint.size()) {
    return false;
  }
  constexpr char kHex[] = "0123456789ABCDEF";
  for (size_t i = 0; i < fingerprint.size(); ++i) {
    if (kPublisherHash[2 * i] != kHex[fingerprint[i] >> 4] ||
        kPublisherHash[2 * i + 1] != kHex[fingerprint[i] & 0x0f]) {
      return false;
    }
  }
  return true;
}

bool HasDriverResources(const std::wstring& path) {
  const HMODULE module = LoadLibraryExW(path.c_str(), nullptr, LOAD_LIBRARY_AS_DATAFILE);
  if (!module) return false;
  const bool embedded = FindResourceW(module, MAKEINTRESOURCEW(AEDUX_DRIVER_INF_RESOURCE), RT_RCDATA) &&
                        FindResourceW(module, MAKEINTRESOURCEW(AEDUX_DRIVER_CAT_RESOURCE), RT_RCDATA) &&
                        FindResourceW(module, MAKEINTRESOURCEW(AEDUX_DRIVER_DLL_RESOURCE), RT_RCDATA);
  FreeLibrary(module);
  return embedded;
}

bool IsTrustedHelper(const std::wstring& path, HANDLE helper) {
  WINTRUST_FILE_INFO file = {};
  file.cbStruct = sizeof(file);
  file.pcwszFilePath = path.c_str();
  file.hFile = helper;

  WINTRUST_DATA trust = {};
  trust.cbStruct = sizeof(trust);
  trust.dwUIChoice = WTD_UI_NONE;
  trust.fdwRevocationChecks = WTD_REVOKE_NONE;
  trust.dwUnionChoice = WTD_CHOICE_FILE;
  trust.pFile = &file;
  trust.dwStateAction = WTD_STATEACTION_VERIFY;
  trust.dwProvFlags = WTD_CACHE_ONLY_URL_RETRIEVAL | WTD_DISABLE_MD2_MD4;
  trust.dwUIContext = WTD_UICONTEXT_EXECUTE;

  GUID policy = WINTRUST_ACTION_GENERIC_VERIFY_V2;
  const LONG status = WinVerifyTrust(nullptr, &policy, &trust);
  const bool trusted = status == ERROR_SUCCESS && MatchesPublisher(trust.hWVTStateData);
  trust.dwStateAction = WTD_STATEACTION_CLOSE;
  WinVerifyTrust(nullptr, &policy, &trust);
  return trusted && HasDriverResources(path);
}
}  // namespace

bool ExtendSetupHelperPresent() {
  const auto path = HelperPath();
  if (path.empty()) return false;
  const DWORD attributes = GetFileAttributesW(path.c_str());
  return attributes != INVALID_FILE_ATTRIBUTES && !(attributes & FILE_ATTRIBUTE_DIRECTORY);
}

bool ExtendSetupRestartPending() {
  const auto path = std::wstring(kAeduxSetupRegistryKey) + L"\\" + kAeduxRestartMarker;
  HKEY marker = nullptr;
  if (RegOpenKeyExW(HKEY_LOCAL_MACHINE, path.c_str(), 0, KEY_READ | KEY_WOW64_64KEY,
                    &marker) != ERROR_SUCCESS) {
    return false;
  }
  RegCloseKey(marker);
  return true;
}

DWORD RunExtendSetup(HWND owner) {
  const auto path = HelperPath();
  if (path.empty()) return ERROR_FILE_NOT_FOUND;

  // Disallow modification or replacement while validating and launching the helper.
  const HANDLE file = CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ,
      nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (file == INVALID_HANDLE_VALUE) return GetLastError();
  const ScopedHandle helper(file, CloseHandle);
  if (!IsTrustedHelper(path, helper.get())) return ERROR_INVALID_IMAGE_HASH;

  const HRESULT initialized = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED |
                                                       COINIT_DISABLE_OLE1DDE);
  if (FAILED(initialized)) return ERROR_GEN_FAILURE;
  SHELLEXECUTEINFOW request = {};
  request.cbSize = sizeof(request);
  request.fMask = SEE_MASK_NOASYNC | SEE_MASK_NOCLOSEPROCESS | SEE_MASK_FLAG_NO_UI;
  request.hwnd = owner;
  request.lpVerb = L"runas";
  request.lpFile = path.c_str();
  request.nShow = SW_HIDE;
  const BOOL launched = ShellExecuteExW(&request);
  const DWORD launch_error = launched ? ERROR_SUCCESS : GetLastError();
  CoUninitialize();
  if (!launched) return launch_error;
  if (!request.hProcess) return ERROR_GEN_FAILURE;

  const ScopedHandle process(request.hProcess, CloseHandle);
  if (WaitForSingleObject(process.get(), INFINITE) != WAIT_OBJECT_0) return GetLastError();
  DWORD exit_code = 0;
  return GetExitCodeProcess(process.get(), &exit_code) ? exit_code : GetLastError();
}
}  // namespace aedux
