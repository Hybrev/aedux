#include "display_bridge.h"
#include "usb_adapters.h"

#include <flutter/standard_method_codec.h>

#include <charconv>
#include <cstdint>
#include <string>
#include <utility>
#include <vector>

#include "../../native/stream_size.h"

namespace {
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
    result.Success(Value(WindowsCapture::IsSupported() && aedux::VirtualDisplay::DriverAvailable()));
    return;
  }
  if (call.method_name() == "create") {
    using CreateResult = aedux::VirtualDisplay::CreateResult;
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    if (!args) {
      result.Error("display_size", "A client screen size is required for Extend.");
      return;
    }
    const auto width = args->find(Value("width"));
    const auto height = args->find(Value("height"));
    const auto* w = width == args->end() ? nullptr : std::get_if<int32_t>(&width->second);
    const auto* h = height == args->end() ? nullptr : std::get_if<int32_t>(&height->second);
    if (!w || !h || !AeduxValidMonitorSize(*w, *h)) {
      result.Error("display_size", "Unsupported monitor size.");
      return;
    }
    switch (display_.Create({*w, *h})) {
      case CreateResult::kCreated:
        result.Success(Value(std::string("driver-display")));
        break;
      case CreateResult::kBusy:
        result.Error("display_busy", "A virtual display is already active.");
        break;
      case CreateResult::kDriverMissing:
        result.Error("driver_missing", "Install the Aedux virtual display driver or use Mirror.");
        break;
      case CreateResult::kDriverUpgrade:
        result.Error("driver_upgrade", "Update the Aevro virtual display driver to use this monitor size.");
        break;
      case CreateResult::kUnavailable:
        Remove();
        result.Error("display_unavailable", "Windows could not attach the virtual display.");
        break;
    }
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
    const auto* extend = std::get_if<bool>(field("extend"));
    const auto* resolution = std::get_if<int32_t>(field("resolution"));
    const auto* diagnostics = std::get_if<bool>(field("diagnostics"));
    const auto* frame_rate = std::get_if<int32_t>(field("frameRate"));
    uintptr_t handle = 0;
    if (source == nullptr || resolution == nullptr ||
        (*resolution != AEDUX_NATIVE_RESOLUTION && !AeduxValidResolution(*resolution)) ||
        std::from_chars(source->data(), source->data() + source->size(),
                                             handle).ptr != source->data() + source->size() ||
        handle == 0 || capture_) {
      result.Error("capture_source", "The selected display is unavailable.");
      return;
    }
    const auto monitor = reinterpret_cast<HMONITOR>(handle);
    if (((extend && *extend) || *resolution == AEDUX_NATIVE_RESOLUTION) &&
        display_.FindMonitor() != monitor) {
      result.Error("display_size", "Windows did not apply the requested monitor size.");
      return;
    }
    try {
      capture_ = std::make_unique<WindowsCapture>(
          monitor, *resolution,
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
    const auto monitor = display_.FindMonitor();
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

void DisplayBridge::Remove() {
  resolution_update_ = 0;
  capture_.reset();
  display_.Remove();
}
