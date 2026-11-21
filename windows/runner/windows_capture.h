#ifndef RUNNER_WINDOWS_CAPTURE_H_
#define RUNNER_WINDOWS_CAPTURE_H_

#include <windows.h>

#include <memory>
#include <optional>
#include <string>
#include <utility>
#include <vector>

class WindowsCapture {
 public:
  WindowsCapture(HMONITOR monitor, bool mirror, int frame_rate, bool diagnostics);
  ~WindowsCapture();

  struct SenderStats {
    std::string id;
    double timestamp;
    std::vector<std::pair<std::string, double>> values;
  };

  static bool IsSupported();
  int Answer(const std::string& offer);
  std::optional<std::string> PollAnswer(int id);
  void ClosePeer(int id);
  std::vector<SenderStats> SampleSenderStats(int id);

 private:
  class Impl;
  std::unique_ptr<Impl> impl_;
};

#endif
