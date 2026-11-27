#include "virtual_display.h"

#include <cfgmgr32.h>
#include <setupapi.h>

#include <algorithm>
#include <utility>
#include <vector>

#include "../virtual_display_driver/AevroDisplayIo.h"

namespace aedux {
namespace {
struct DriverInterface {
  std::wstring path;
  std::wstring instance_id;
};

DriverInterface ReadDeviceInterface(HDEVINFO devices,
                                    SP_DEVICE_INTERFACE_DATA& interface_data) {
  DWORD bytes = 0;
  SetupDiGetDeviceInterfaceDetailW(devices, &interface_data, nullptr, 0,
                                   &bytes, nullptr);
  if (bytes < sizeof(SP_DEVICE_INTERFACE_DETAIL_DATA_W)) return {};
  std::vector<BYTE> buffer(bytes);
  auto* detail = reinterpret_cast<SP_DEVICE_INTERFACE_DETAIL_DATA_W*>(buffer.data());
  detail->cbSize = sizeof(*detail);
  SP_DEVINFO_DATA device = {};
  device.cbSize = sizeof(device);
  if (!SetupDiGetDeviceInterfaceDetailW(devices, &interface_data, detail, bytes,
                                        nullptr, &device)) {
    return {};
  }
  wchar_t instance_id[MAX_DEVICE_ID_LEN] = {};
  if (!SetupDiGetDeviceInstanceIdW(devices, &device, instance_id,
                                   MAX_DEVICE_ID_LEN, nullptr)) {
    return {};
  }
  return {detail->DevicePath, instance_id};
}

struct DriverConnection {
  HANDLE handle = INVALID_HANDLE_VALUE;
  std::wstring instance_id;
  VirtualDisplay::CreateResult failure = VirtualDisplay::CreateResult::kDriverMissing;
};

DriverConnection OpenSizedDriver() {
  const HDEVINFO devices = SetupDiGetClassDevsW(
      &kAeduxDisplayInterface, nullptr, nullptr, DIGCF_DEVICEINTERFACE | DIGCF_PRESENT);
  using CreateResult = VirtualDisplay::CreateResult;
  if (devices == INVALID_HANDLE_VALUE) {
    return {INVALID_HANDLE_VALUE, {}, CreateResult::kUnavailable};
  }
  SP_DEVICE_INTERFACE_DATA data = {};
  data.cbSize = sizeof(data);
  DriverConnection connection;
  for (DWORD index = 0;
       SetupDiEnumDeviceInterfaces(devices, nullptr, &kAeduxDisplayInterface, index, &data);
       ++index) {
    auto driver = ReadDeviceInterface(devices, data);
    if (driver.path.empty()) continue;
    const HANDLE handle = CreateFileW(driver.path.c_str(), GENERIC_WRITE,
        FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr, OPEN_EXISTING,
        FILE_ATTRIBUTE_NORMAL, nullptr);
    if (handle == INVALID_HANDLE_VALUE) {
      if (connection.failure == CreateResult::kDriverMissing) {
        connection.failure = CreateResult::kUnavailable;
      }
      continue;
    }

    // Sized-capable drivers reject zero dimensions before attaching a monitor.
    AeduxDisplayRequest probe{kAeduxDisplayRequestVersion, 0, 0};
    DWORD returned = 0;
    const BOOL accepted = DeviceIoControl(handle, kAeduxAttachSizedDisplay,
        &probe, sizeof(probe), nullptr, 0, &returned, nullptr);
    const DWORD error = accepted ? ERROR_SUCCESS : GetLastError();
    if (error == ERROR_INVALID_PARAMETER) {
      connection = {handle, std::move(driver.instance_id), CreateResult::kCreated};
      break;
    }
    CloseHandle(handle);
    if (error == ERROR_INVALID_FUNCTION || error == ERROR_NOT_SUPPORTED) {
      connection.failure = CreateResult::kDriverUpgrade;
    } else if (connection.failure == CreateResult::kDriverMissing) {
      connection.failure = CreateResult::kUnavailable;
    }
  }
  SetupDiDestroyDeviceInfoList(devices);
  return connection;
}

std::wstring InstanceIdForInterface(const wchar_t* path) {
  const HDEVINFO devices = SetupDiCreateDeviceInfoList(nullptr, nullptr);
  if (devices == INVALID_HANDLE_VALUE) return {};
  SP_DEVICE_INTERFACE_DATA data = {};
  data.cbSize = sizeof(data);
  std::wstring instance_id;
  if (SetupDiOpenDeviceInterfaceW(devices, path, 0, &data)) {
    instance_id = ReadDeviceInterface(devices, data).instance_id;
  }
  SetupDiDestroyDeviceInfoList(devices);
  return instance_id;
}

struct MonitorLookup {
  const wchar_t* gdi_name;
  HMONITOR result;
};

BOOL CALLBACK FindGdiMonitor(HMONITOR monitor, HDC, LPRECT, LPARAM context) {
  auto* lookup = reinterpret_cast<MonitorLookup*>(context);
  MONITORINFOEXW info = {};
  info.cbSize = sizeof(info);
  if (GetMonitorInfoW(monitor, reinterpret_cast<MONITORINFO*>(&info)) &&
      _wcsicmp(info.szDevice, lookup->gdi_name) == 0) {
    lookup->result = monitor;
    return FALSE;
  }
  return TRUE;
}
}  // namespace

VirtualDisplay::~VirtualDisplay() { Remove(); }

bool VirtualDisplay::DriverAvailable() {
  const auto connection = OpenSizedDriver();
  if (connection.handle == INVALID_HANDLE_VALUE) return false;
  CloseHandle(connection.handle);
  return true;
}

VirtualDisplay::CreateResult VirtualDisplay::Create(AeduxFrameSize requested) {
  if (lease_ != INVALID_HANDLE_VALUE) return CreateResult::kBusy;
  auto driver = OpenSizedDriver();
  if (driver.handle == INVALID_HANDLE_VALUE) return driver.failure;
  lease_ = driver.handle;
  AeduxDisplayRequest request{kAeduxDisplayRequestVersion, requested.width, requested.height};
  DWORD returned = 0;
  if (!DeviceIoControl(lease_, kAeduxAttachSizedDisplay, &request, sizeof(request),
                       nullptr, 0, &returned, nullptr)) {
    const auto error = GetLastError();
    Remove();
    return (error == ERROR_INVALID_FUNCTION || error == ERROR_NOT_SUPPORTED)
        ? CreateResult::kDriverUpgrade : CreateResult::kUnavailable;
  }
  instance_id_ = std::move(driver.instance_id);
  size_ = requested;
  return CreateResult::kCreated;
}

HMONITOR VirtualDisplay::FindMonitor() const {
  if (lease_ == INVALID_HANDLE_VALUE) return nullptr;
  constexpr UINT32 flags = QDC_ONLY_ACTIVE_PATHS;
  UINT32 path_count = 0;
  UINT32 mode_count = 0;
  if (GetDisplayConfigBufferSizes(flags, &path_count, &mode_count) != ERROR_SUCCESS) {
    return nullptr;
  }

  std::vector<DISPLAYCONFIG_PATH_INFO> paths(path_count);
  std::vector<DISPLAYCONFIG_MODE_INFO> modes(mode_count);
  if (QueryDisplayConfig(flags, &path_count, paths.data(), &mode_count, modes.data(),
                         nullptr) != ERROR_SUCCESS) {
    return nullptr;
  }
  for (UINT32 index = 0; index < path_count; ++index) {
    const auto& path = paths[index];
    DISPLAYCONFIG_ADAPTER_NAME adapter = {};
    adapter.header.type = DISPLAYCONFIG_DEVICE_INFO_GET_ADAPTER_NAME;
    adapter.header.size = sizeof(adapter);
    adapter.header.adapterId = path.targetInfo.adapterId;
    if (DisplayConfigGetDeviceInfo(&adapter.header) != ERROR_SUCCESS ||
        _wcsicmp(InstanceIdForInterface(adapter.adapterDevicePath).c_str(),
                  instance_id_.c_str()) != 0) {
      continue;
    }

    // A cloned path shares its source HMONITOR with another display. It
    // cannot be used for Extend because it would capture the other desktop.
    const auto clone = std::find_if(paths.begin(), paths.begin() + path_count,
        [&path](const auto& other) {
          return &other != &path &&
              other.sourceInfo.id == path.sourceInfo.id &&
              other.sourceInfo.adapterId.HighPart == path.sourceInfo.adapterId.HighPart &&
              other.sourceInfo.adapterId.LowPart == path.sourceInfo.adapterId.LowPart;
        });
    if (clone != paths.begin() + path_count) return nullptr;

    DISPLAYCONFIG_SOURCE_DEVICE_NAME source = {};
    source.header.type = DISPLAYCONFIG_DEVICE_INFO_GET_SOURCE_NAME;
    source.header.size = sizeof(source);
    source.header.adapterId = path.sourceInfo.adapterId;
    source.header.id = path.sourceInfo.id;
    if (DisplayConfigGetDeviceInfo(&source.header) == ERROR_SUCCESS) {
      DEVMODEW active_mode = {};
      active_mode.dmSize = sizeof(active_mode);
      if (!EnumDisplaySettingsW(source.viewGdiDeviceName, ENUM_CURRENT_SETTINGS, &active_mode) ||
          active_mode.dmPelsWidth != static_cast<DWORD>(size_.width) ||
          active_mode.dmPelsHeight != static_cast<DWORD>(size_.height)) {
        return nullptr;
      }
      MonitorLookup lookup{source.viewGdiDeviceName, nullptr};
      EnumDisplayMonitors(nullptr, nullptr, FindGdiMonitor,
                          reinterpret_cast<LPARAM>(&lookup));
      return lookup.result;
    }
  }
  return nullptr;
}

void VirtualDisplay::Remove() {
  if (lease_ != INVALID_HANDLE_VALUE) {
    CloseHandle(lease_);
    lease_ = INVALID_HANDLE_VALUE;
  }
  instance_id_.clear();
}
}  // namespace aedux
