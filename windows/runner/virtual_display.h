#ifndef RUNNER_VIRTUAL_DISPLAY_H_
#define RUNNER_VIRTUAL_DISPLAY_H_

#include <windows.h>
#include <string>

#include "../../native/stream_size.h"

namespace aedux {
class VirtualDisplay {
 public:
  enum class CreateResult { kCreated, kBusy, kDriverMissing, kDriverUpgrade, kUnavailable };

  VirtualDisplay() = default;
  ~VirtualDisplay();
  VirtualDisplay(const VirtualDisplay&) = delete;
  VirtualDisplay& operator=(const VirtualDisplay&) = delete;

  static bool DriverAvailable();
  CreateResult Create(AeduxFrameSize requested);
  HMONITOR FindMonitor() const;
  void Remove();

 private:
  HANDLE lease_ = INVALID_HANDLE_VALUE;
  std::wstring instance_id_;
  AeduxFrameSize size_ = {};
};
}  // namespace aedux

#endif
