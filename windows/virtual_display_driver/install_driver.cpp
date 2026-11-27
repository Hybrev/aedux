#include <windows.h>
#include <cfgmgr32.h>
#include <newdev.h>
#include <setupapi.h>

#include <cstdio>
#include <string>
#include <vector>

#include "extend_setup_resources.h"

#ifdef AEDUX_EMBEDDED_DRIVER
#include <objbase.h>
#include <sddl.h>
#endif

namespace {
constexpr wchar_t kHardwareId[] = L"Root\\AeduxVirtualDisplay\0";

bool Exists(HDEVINFO devices) {
  SP_DEVINFO_DATA entry = {};
  entry.cbSize = sizeof(entry);
  for (DWORD index = 0; SetupDiEnumDeviceInfo(devices, index, &entry); ++index) {
    DWORD bytes = 0;
    SetupDiGetDeviceRegistryPropertyW(devices, &entry, SPDRP_HARDWAREID,
                                     nullptr, nullptr, 0, &bytes);
    if (bytes < sizeof(wchar_t)) continue;
    std::vector<wchar_t> hardware_ids(bytes / sizeof(wchar_t) + 1);
    if (!SetupDiGetDeviceRegistryPropertyW(devices, &entry, SPDRP_HARDWAREID,
        nullptr, reinterpret_cast<PBYTE>(hardware_ids.data()), bytes, nullptr)) continue;
    for (const wchar_t* id = hardware_ids.data(); *id != L'\0'; id += wcslen(id) + 1) {
      if (_wcsicmp(id, kHardwareId) == 0) return true;
    }
  }
  return false;
}

DWORD Install(const wchar_t* path, BOOL* reboot) {
  wchar_t full_path[MAX_PATH] = {};
  const DWORD length = GetFullPathNameW(path, MAX_PATH, full_path, nullptr);
  if (length == 0 || length >= MAX_PATH) return ERROR_INVALID_NAME;

  GUID display_class = {};
  wchar_t class_name[MAX_CLASS_NAME_LEN] = {};
  if (!SetupDiGetINFClassW(full_path, &display_class, class_name, MAX_CLASS_NAME_LEN, nullptr)) {
    return GetLastError();
  }
  // The signed package must enter the Driver Store before creating the device.
  if (!DiInstallDriverW(nullptr, full_path, 0, reboot)) return GetLastError();

  const HDEVINFO devices = SetupDiGetClassDevsW(&display_class, nullptr, nullptr, 0);
  if (devices == INVALID_HANDLE_VALUE) return GetLastError();
  SP_DEVINFO_DATA created_device = {};
  created_device.cbSize = sizeof(created_device);
  const bool present = Exists(devices);
  bool registered = false;
  DWORD error = ERROR_SUCCESS;
  if (!present) {
    if (SetupDiCreateDeviceInfoW(devices, class_name, &display_class,
        L"Aedux Virtual Display", nullptr, DICD_GENERATE_ID, &created_device) &&
        SetupDiSetDeviceRegistryPropertyW(devices, &created_device, SPDRP_HARDWAREID,
            reinterpret_cast<const BYTE*>(kHardwareId), sizeof(kHardwareId)) &&
        SetupDiCallClassInstaller(DIF_REGISTERDEVICE, devices, &created_device)) {
      registered = true;
    } else {
      error = GetLastError();
    }
  }
  if (error == ERROR_SUCCESS) {
    BOOL update_reboot = FALSE;
    if (!UpdateDriverForPlugAndPlayDevicesW(nullptr, kHardwareId, full_path,
                                           INSTALLFLAG_NONINTERACTIVE, &update_reboot)) {
      const DWORD update_error = GetLastError();
      if (!(present && update_error == ERROR_NO_MORE_ITEMS)) {
        error = update_error;
        if (registered) SetupDiCallClassInstaller(DIF_REMOVE, devices, &created_device);
      }
    }
    *reboot = *reboot || update_reboot;
  }
  SetupDiDestroyDeviceInfoList(devices);
  return error;
}

#ifdef AEDUX_EMBEDDED_DRIVER
struct DriverResource {
  WORD id;
  const wchar_t* file_name;
};

constexpr DriverResource kDriverResources[] = {
    {AEDUX_DRIVER_INF_RESOURCE, L"IddSampleDriver.inf"},
    {AEDUX_DRIVER_CAT_RESOURCE, L"IddSampleDriver.cat"},
    {AEDUX_DRIVER_DLL_RESOURCE, L"IddSampleDriver.dll"},
};

class DriverStaging {
 public:
  DriverStaging() = default;
  DriverStaging(const DriverStaging&) = delete;
  DriverStaging& operator=(const DriverStaging&) = delete;

  ~DriverStaging() {
    if (created_) {
      for (const auto& resource : kDriverResources) {
        DeleteFileW(FilePath(resource.file_name).c_str());
      }
      RemoveDirectoryW(directory_.c_str());
    }
    if (lock_ != INVALID_HANDLE_VALUE) CloseHandle(lock_);
  }

  DWORD Extract(HINSTANCE module) {
    wchar_t windows_dir[MAX_PATH] = {};
    const UINT length = GetSystemWindowsDirectoryW(windows_dir, MAX_PATH);
    if (length == 0) return GetLastError();
    if (length >= MAX_PATH) return ERROR_FILENAME_EXCED_RANGE;
    const std::wstring base(windows_dir, length);

    // Serialize registration of the root device across users and app instances.
    const auto lock_path = base + L"\\AeduxExtendSetup.lock";
    lock_ = CreateFileW(lock_path.c_str(), GENERIC_WRITE | DELETE, 0, nullptr,
                        OPEN_ALWAYS, FILE_ATTRIBUTE_TEMPORARY | FILE_FLAG_DELETE_ON_CLOSE,
                        nullptr);
    if (lock_ == INVALID_HANDLE_VALUE) return GetLastError();

    GUID id = {};
    wchar_t directory_suffix[40] = {};
    if (FAILED(CoCreateGuid(&id)) ||
        StringFromGUID2(id, directory_suffix, ARRAYSIZE(directory_suffix)) == 0) {
      return ERROR_GEN_FAILURE;
    }
    directory_ = base + L"\\AeduxExtend-" + directory_suffix;

    PSECURITY_DESCRIPTOR acl = nullptr;
    if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(
            L"D:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)", SDDL_REVISION_1, &acl,
            nullptr)) {
      return GetLastError();
    }
    SECURITY_ATTRIBUTES security = {sizeof(security), acl, FALSE};
    created_ = CreateDirectoryW(directory_.c_str(), &security) != FALSE;
    const DWORD create_error = created_ ? ERROR_SUCCESS : GetLastError();
    LocalFree(acl);
    if (!created_) return create_error;

    for (const auto& resource : kDriverResources) {
      const DWORD error = ExtractFile(module, resource);
      if (error != ERROR_SUCCESS) return error;
    }
    return ERROR_SUCCESS;
  }

  std::wstring InfPath() const { return FilePath(kDriverResources[0].file_name); }

 private:
  std::wstring FilePath(const wchar_t* file_name) const {
    return directory_ + L"\\" + file_name;
  }

  DWORD ExtractFile(HINSTANCE module, const DriverResource& resource) const {
    const auto found = FindResourceW(module, MAKEINTRESOURCEW(resource.id), RT_RCDATA);
    if (!found) return GetLastError();
    const DWORD size = SizeofResource(module, found);
    const auto loaded = LoadResource(module, found);
    const auto* bytes = loaded ? LockResource(loaded) : nullptr;
    if (!bytes || size == 0) return ERROR_INVALID_DATA;

    const auto path = FilePath(resource.file_name);
    const HANDLE output = CreateFileW(path.c_str(), GENERIC_WRITE, 0, nullptr,
                                      CREATE_NEW, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (output == INVALID_HANDLE_VALUE) return GetLastError();
    DWORD written = 0;
    const BOOL wrote = WriteFile(output, bytes, size, &written, nullptr);
    const DWORD error = !wrote ? GetLastError()
                               : written == size ? ERROR_SUCCESS : ERROR_WRITE_FAULT;
    CloseHandle(output);
    return error;
  }

  std::wstring directory_;
  HANDLE lock_ = INVALID_HANDLE_VALUE;
  bool created_ = false;
};

void MarkRestartRequired() {
  HKEY device = nullptr;
  if (RegCreateKeyExW(HKEY_LOCAL_MACHINE, kAeduxSetupRegistryKey, 0, nullptr,
          REG_OPTION_NON_VOLATILE, KEY_CREATE_SUB_KEY | KEY_WOW64_64KEY, nullptr,
          &device, nullptr) != ERROR_SUCCESS) {
    return;
  }
  HKEY marker = nullptr;
  // A machine-wide volatile key survives app relaunch and clears on Windows restart.
  if (RegCreateKeyExW(device, kAeduxRestartMarker, 0, nullptr, REG_OPTION_VOLATILE,
          KEY_QUERY_VALUE | KEY_WOW64_64KEY, nullptr, &marker, nullptr) == ERROR_SUCCESS) {
    RegCloseKey(marker);
  }
  RegCloseKey(device);
}
#endif
}  // namespace

#ifdef AEDUX_EMBEDDED_DRIVER
int WINAPI wWinMain(HINSTANCE module, HINSTANCE, PWSTR arguments, int) {
  if (*arguments != L'\0') return ERROR_INVALID_PARAMETER;

  DriverStaging staging;
  const DWORD extract_error = staging.Extract(module);
  if (extract_error != ERROR_SUCCESS) return static_cast<int>(extract_error);
  BOOL reboot = FALSE;
  const DWORD result = Install(staging.InfPath().c_str(), &reboot);
  if (result != ERROR_SUCCESS) return static_cast<int>(result);
  if (reboot) {
    MarkRestartRequired();
    return ERROR_SUCCESS_REBOOT_REQUIRED;
  }
  return ERROR_SUCCESS;
}
#else
int wmain(int argc, wchar_t** argv) {
  if (argc != 2) {
    fwprintf(stderr, L"Usage from an elevated command prompt: install_aedux_display <signed driver INF>\n");
    return ERROR_INVALID_PARAMETER;
  }

  BOOL reboot = FALSE;
  const DWORD result = Install(argv[1], &reboot);
  if (result != ERROR_SUCCESS) {
    fwprintf(stderr, L"Could not install the Aedux virtual display driver (error %lu).\n", result);
    return static_cast<int>(result);
  }
  wprintf(L"Aedux virtual display driver installed.\n");
  return reboot ? ERROR_SUCCESS_REBOOT_REQUIRED : ERROR_SUCCESS;
}
#endif
