#ifndef RUNNER_DISPLAY_BRIDGE_H_
#define RUNNER_DISPLAY_BRIDGE_H_

#include <cstdint>
#include <future>

#include <flutter/binary_messenger.h>
#include <flutter/method_channel.h>
#include <windows.h>

#include <string>

#include "virtual_display.h"
#include "windows_capture.h"

class DisplayBridge {
 public:
  DisplayBridge(flutter::BinaryMessenger* messenger, HWND window);
  ~DisplayBridge();
  bool HandleTimer(WPARAM timer);

 private:
  using Value = flutter::EncodableValue;
  using Result = flutter::MethodResult<Value>;
  enum class ExtendStatus { kReady, kSetupRequired, kRestartRequired, kUnavailable };
  void Handle(const flutter::MethodCall<Value>& call, std::unique_ptr<Result> reply);
  ExtendStatus DriverStatus() const;
  bool RestartPending() const;
  void StartDriverSetup(std::unique_ptr<Result> reply);
  void Remove();

  HWND window_;
  flutter::MethodChannel<Value> channel_;
  std::unique_ptr<WindowsCapture> capture_;
  aedux::VirtualDisplay display_;
  std::unique_ptr<Result> setup_reply_;
  std::future<DWORD> setup_outcome_;
  ULONGLONG driver_ready_deadline_ = 0;
  bool restart_pending_ = false;
};

#endif
