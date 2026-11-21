#ifndef RUNNER_VIRTUAL_DISPLAY_H_
#define RUNNER_VIRTUAL_DISPLAY_H_

#include <windows.h>
#include <string>

namespace aedux {
class VirtualDisplay {
 public:
  enum class CreateResult { kCreated, kBusy, kDriverMissing, kUnavailable };

  VirtualDisplay() = default;
  ~VirtualDisplay();
  VirtualDisplay(const VirtualDisplay&) = delete;
  VirtualDisplay& operator=(const VirtualDisplay&) = delete;

  static bool DriverAvailable();
  CreateResult Create();
  HMONITOR FindMonitor() const;
  void Remove();

 private:
  HANDLE lease_ = INVALID_HANDLE_VALUE;
  std::wstring instance_id_;
};
}  // namespace aedux

#endif
