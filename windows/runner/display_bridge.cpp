#include "display_bridge.h"
#include "usb_adapters.h"

#include <flutter/standard_method_codec.h>
#include <cfgmgr32.h>
#include <setupapi.h>

#include <algorithm>
#include <charconv>
#include <cstdint>
#include <string>
#include <utility>
#include <vector>

#include "../../native/stream_size.h"
#include "../virtual_display_driver/AeduxDisplayIo.h"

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

DriverInterface FindDriver() {
  const HDEVINFO devices = SetupDiGetClassDevsW(
      &kAeduxDisplayInterface, nullptr, nullptr, DIGCF_DEVICEINTERFACE | DIGCF_PRESENT);
  if (devices == INVALID_HANDLE_VALUE) return {};
  SP_DEVICE_INTERFACE_DATA data = {};
  data.cbSize = sizeof(data);
  DriverInterface driver;
  if (SetupDiEnumDeviceInterfaces(devices, nullptr, &kAeduxDisplayInterface, 0, &data)) {
    driver = ReadDeviceInterface(devices, data);
  }
  SetupDiDestroyDeviceInfoList(devices);
  return driver;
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

BOOL CALLBACK FindMonitor(HMONITOR monitor, HDC, LPRECT, LPARAM context) {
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
BOOL CALLBACK AddMonitor(HMONITOR monitor, HDC, LPRECT, LPARAM context) {
  auto* screens = reinterpret_cast<flutter::EncodableList*>(context);
  MONITORINFO info = {};
  info.cbSize = sizeof(info);
  if (!GetMonitorInfoW(monitor, &info)) return TRUE;
  flutter::EncodableValue data(flutter::EncodableMap{
      {flutter::EncodableValue("id"),
       flutter::EncodableValue(std::to_string(reinterpret_cast<uintptr_t>(monitor)))},
      {flutter::EncodableValue("name"),
       flutter::EncodableValue(std::string(info.dwFlags & MONITORINFOF_PRIMARY
           ? "Primary display" : "Display " + std::to_string(screens->size() + 1)))},
  });
  if (info.dwFlags & MONITORINFOF_PRIMARY) {
    screens->insert(screens->begin(), std::move(data));
  } else {
    screens->push_back(std::move(data));
  }
  return TRUE;
}
}  // namespace

DisplayBridge::DisplayBridge(flutter::BinaryMessenger* messenger)
    : channel_(messenger, "aedux/display",
               &flutter::StandardMethodCodec::GetInstance()) {
  channel_.SetMethodCallHandler(
      [this](const auto& call, auto result) { Handle(call, *result); });
}

DisplayBridge::~DisplayBridge() {
  channel_.SetMethodCallHandler(nullptr);
  Remove();
}

void DisplayBridge::Handle(const flutter::MethodCall<Value>& call, Result& result) {
  if (call.method_name() == "usbAdapters") {
    result.Success(Value(UsbAdapters()));
    return;
  }
  if (call.method_name() == "canExtend") {
    result.Success(Value(WindowsCapture::IsSupported() && !FindDriver().path.empty()));
    return;
  }
  if (call.method_name() == "create") {
    if (lease_ != INVALID_HANDLE_VALUE) {
      result.Error("display_busy", "A virtual display is already active.");
      return;
    }
    const auto driver = FindDriver();
    if (driver.path.empty()) {
      result.Error("driver_missing", "Install the Aedux virtual display driver or use Mirror.");
      return;
    }
    lease_ = CreateFileW(driver.path.c_str(), GENERIC_WRITE,
                         FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr, OPEN_EXISTING,
                         FILE_ATTRIBUTE_NORMAL, nullptr);
    DWORD returned = 0;
    if (lease_ == INVALID_HANDLE_VALUE ||
        !DeviceIoControl(lease_, kAeduxAttachDisplay, nullptr, 0, nullptr, 0,
                         &returned, nullptr)) {
      Remove();
      result.Error("display_unavailable", "Windows could not attach the virtual display.");
      return;
    }
    instance_id_ = driver.instance_id;
    result.Success(Value(std::string("driver-display")));
    return;
  }
  if (call.method_name() == "screens") {
    flutter::EncodableList screens;
    EnumDisplayMonitors(nullptr, nullptr, AddMonitor, reinterpret_cast<LPARAM>(&screens));
    result.Success(Value(std::move(screens)));
    return;
  }
  if (call.method_name() == "startCapture") {
    const auto* args = call.arguments() ? std::get_if<flutter::EncodableMap>(call.arguments()) : nullptr;
    const auto field = [args](const char* key) -> const Value* {
      if (!args) return nullptr;
      const auto it = args->find(Value(key));
      return it == args->end() ? nullptr : &it->second;
    };
    const auto* source = std::get_if<std::string>(field("display"));
    const auto* resolution = std::get_if<int32_t>(field("resolution"));
    const auto* diagnostics = std::get_if<bool>(field("diagnostics"));
    const auto* frame_rate = std::get_if<int32_t>(field("frameRate"));
    uintptr_t handle = 0;
    if (source == nullptr || resolution == nullptr || !AeduxValidResolution(*resolution) ||
        std::from_chars(source->data(), source->data() + source->size(),
                                             handle).ptr != source->data() + source->size() ||
        handle == 0 || capture_) {
      result.Error("capture_source", "The selected display is unavailable.");
      return;
    }
    try {
      capture_ = std::make_unique<WindowsCapture>(
          reinterpret_cast<HMONITOR>(handle), *resolution,
          frame_rate && *frame_rate == 30 ? 30 : 60, diagnostics && *diagnostics);
      result.Success();
    } catch (...) {
      result.Error("capture_failed", "Windows Graphics Capture could not start.");
    }
    return;
  }
  if (call.method_name() == "beginResolutionUpdate") {
    const auto* resolution = std::get_if<int32_t>(call.arguments());
    if (!capture_ || !resolution || resolution_update_ ||
        !AeduxValidResolution(*resolution) || !capture_->BeginResolutionUpdate(*resolution)) {
      result.Error("capture_resolution", "The stream resolution could not be changed.");
      return;
    }
    resolution_update_ = next_resolution_update_;
    next_resolution_update_ = next_resolution_update_ == INT32_MAX
                                  ? 1 : next_resolution_update_ + 1;
    result.Success(Value(resolution_update_));
    return;
  }
  if (call.method_name() == "pollResolutionUpdate") {
    const auto* id = std::get_if<int32_t>(call.arguments());
    if (!capture_ || !id || !resolution_update_ || *id != resolution_update_) {
      result.Success(Value(false));
      return;
    }
    const auto applied = capture_->PollResolutionUpdate();
    if (applied.has_value()) {
      resolution_update_ = 0;
      result.Success(Value(*applied));
    } else {
      result.Success();
    }
    return;
  }
  if (call.method_name() == "stopCapture") {
    resolution_update_ = 0;
    capture_.reset();
    result.Success();
    return;
  }
  if (call.method_name() == "answer") {
    const auto* offer = std::get_if<std::string>(call.arguments());
    std::optional<WindowsCapture::RelayCredentials> relay;
    if (const auto* args = std::get_if<flutter::EncodableMap>(call.arguments())) {
      const auto value = [](const flutter::EncodableMap& map, const char* key) -> const Value* {
        const auto it = map.find(Value(key));
        return it == map.end() ? nullptr : &it->second;
      };
      offer = std::get_if<std::string>(value(*args, "offer"));
      const auto* ice = std::get_if<flutter::EncodableMap>(value(*args, "relay"));
      const auto* url = ice ? std::get_if<std::string>(value(*ice, "url")) : nullptr;
      const auto* username = ice ? std::get_if<std::string>(value(*ice, "username")) : nullptr;
      const auto* password = ice ? std::get_if<std::string>(value(*ice, "password")) : nullptr;
      if (!url || !username || !password) {
        result.Error("offer_invalid", "USB relay credentials are required.");
        return;
      }
      relay = WindowsCapture::RelayCredentials{*url, *username, *password};
    }
    if (!capture_ || offer == nullptr) {
      result.Error("offer_invalid", "A display and offer are required.");
      return;
    }
    try {
      result.Success(Value(capture_->Answer(*offer, relay)));
    } catch (...) {
      result.Error("answer_failed", "Windows could not start WebRTC.");
    }
    return;
  }
  if (call.method_name() == "sampleSenderStats") {
    const auto* id = call.arguments() ? std::get_if<int32_t>(call.arguments()) : nullptr;
    flutter::EncodableList reports;
    if (capture_ && id) {
      for (const auto& stats : capture_->SampleSenderStats(*id)) {
        flutter::EncodableMap report{
            {Value("id"), Value(stats.id)},
            {Value("timestamp"), Value(stats.timestamp)},
        };
        for (const auto& [name, value] : stats.values) report.emplace(Value(name), Value(value));
        reports.emplace_back(std::move(report));
      }
    }
    result.Success(Value(std::move(reports)));
    return;
  }
  if (call.method_name() == "pollAnswer" || call.method_name() == "closePeer") {
    const auto* id = call.arguments() ? std::get_if<int32_t>(call.arguments()) : nullptr;
    if (!capture_ || id == nullptr) {
      result.Success(Value(std::string()));
      return;
    }
    if (call.method_name() == "closePeer") {
      capture_->ClosePeer(*id);
      result.Success();
    } else {
      const auto answer = capture_->PollAnswer(*id);
      if (answer) result.Success(Value(*answer));
      else result.Success();
    }
    return;
  }
  if (call.method_name() == "virtualScreen") {
    const auto monitor = FindVirtualMonitor();
    if (monitor == nullptr) {
      result.Success();
    } else {
      result.Success(Value(std::to_string(reinterpret_cast<uintptr_t>(monitor))));
    }
    return;
  }
  if (call.method_name() == "remove") {
    Remove();
    result.Success();
    return;
  }
  result.NotImplemented();
}

HMONITOR DisplayBridge::FindVirtualMonitor() const {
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
      MonitorLookup lookup{source.viewGdiDeviceName, nullptr};
      EnumDisplayMonitors(nullptr, nullptr, FindMonitor,
                          reinterpret_cast<LPARAM>(&lookup));
      return lookup.result;
    }
  }
  return nullptr;
}

void DisplayBridge::Remove() {
  resolution_update_ = 0;
  capture_.reset();
  if (lease_ != INVALID_HANDLE_VALUE) {
    CloseHandle(lease_);
    lease_ = INVALID_HANDLE_VALUE;
  }
  instance_id_.clear();
}
