#include <windows.h>
#include <cfgmgr32.h>
#include <newdev.h>
#include <setupapi.h>

#include <cstdio>
#include <string>
#include <vector>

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
}  // namespace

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
