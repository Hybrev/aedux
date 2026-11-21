#ifndef RUNNER_DISPLAY_BRIDGE_H_
#define RUNNER_DISPLAY_BRIDGE_H_

#include <cstdint>

#include <flutter/binary_messenger.h>
#include <flutter/method_channel.h>
#include <windows.h>

#include <string>

#include "virtual_display.h"
#include "windows_capture.h"

class DisplayBridge {
 public:
  explicit DisplayBridge(flutter::BinaryMessenger* messenger);
  ~DisplayBridge();

 private:
  using Value = flutter::EncodableValue;
  using Result = flutter::MethodResult<Value>;
  void Handle(const flutter::MethodCall<Value>& call, Result& result);
  void Remove();

  flutter::MethodChannel<Value> channel_;
  std::unique_ptr<WindowsCapture> capture_;
  int32_t next_resolution_update_ = 1;
  int32_t resolution_update_ = 0;
  aedux::VirtualDisplay display_;
};

#endif
