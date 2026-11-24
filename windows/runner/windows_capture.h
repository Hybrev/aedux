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
  WindowsCapture(HMONITOR monitor, int frame_rate, bool diagnostics);
  ~WindowsCapture();

  struct SenderStats {
    std::string id;
    double timestamp;
    std::vector<std::pair<std::string, double>> values;
  };

  static bool IsSupported();
  struct RelayCredentials {
    std::string url;
    std::string username;
    std::string password;
  };

  int Answer(const std::string& offer, const std::optional<RelayCredentials>& relay);
  std::optional<std::string> PollAnswer(int id);
  void ClosePeer(int id);
  std::vector<SenderStats> SampleSenderStats(int id);

 private:
  class Impl;
  std::unique_ptr<Impl> impl_;
};

#endif
