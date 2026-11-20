#ifndef RUNNER_WINDOWS_CAPTURE_H_
#define RUNNER_WINDOWS_CAPTURE_H_

#include <windows.h>

#include <memory>
#include <optional>
#include <string>

class WindowsCapture {
 public:
  explicit WindowsCapture(HMONITOR monitor);
  ~WindowsCapture();

  static bool IsSupported();
  int Answer(const std::string& offer);
  std::optional<std::string> PollAnswer(int id);
  void ClosePeer(int id);

 private:
  class Impl;
  std::unique_ptr<Impl> impl_;
};

#endif
