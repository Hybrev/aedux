#ifndef RUNNER_DISPLAY_BRIDGE_H_
#define RUNNER_DISPLAY_BRIDGE_H_

#include <flutter/binary_messenger.h>
#include <flutter/method_channel.h>
#include <windows.h>

#include <string>

#include "windows_capture.h"

class DisplayBridge {
 public:
  explicit DisplayBridge(flutter::BinaryMessenger* messenger);
  ~DisplayBridge();

 private:
  using Value = flutter::EncodableValue;
  using Result = flutter::MethodResult<Value>;
  void Handle(const flutter::MethodCall<Value>& call, Result& result);
  HMONITOR FindVirtualMonitor() const;
  void Remove();

  flutter::MethodChannel<Value> channel_;
  std::unique_ptr<WindowsCapture> capture_;
  HANDLE lease_ = INVALID_HANDLE_VALUE;
  std::wstring instance_id_;
};

#endif
