#include "windows_capture.h"

#include <atomic>
#include <map>
#include <mutex>
#include <stdexcept>

#include "capture_diagnostics.h"
#include "capture_frames.h"
#include "libwebrtc.h"

namespace {
using namespace libwebrtc;

struct AnswerState {
  std::atomic<bool> gathering_complete{false};
  std::atomic<bool> local_set{false};
  std::mutex mutex;
  std::optional<std::string> answer;

  void Set(std::string value) {
    const std::lock_guard lock(mutex);
    answer = std::move(value);
  }

  std::optional<std::string> Get() {
    const std::lock_guard lock(mutex);
    return answer;
  }
};

struct SenderStatsState {
  std::mutex mutex;
  bool sampling = false;
  std::vector<WindowsCapture::SenderStats> reports;
};

class Peer : public RTCPeerConnectionObserver {
 public:
  Peer(scoped_refptr<RTCPeerConnectionFactory> factory,
       scoped_refptr<RTCVideoTrack> track, const std::string& offer,
       const std::optional<WindowsCapture::RelayCredentials>& relay)
      : factory_(std::move(factory)), state_(std::make_shared<AnswerState>()) {
    RTCConfiguration config;
    config.offer_to_receive_audio = false;
    config.offer_to_receive_video = false;
    if (relay) {
      config.type = IceTransportsType::kRelay;
      config.ice_servers[0].uri = relay->url.c_str();
      config.ice_servers[0].username = relay->username.c_str();
      config.ice_servers[0].password = relay->password.c_str();
    }
    peer_ = factory_->Create(config, RTCMediaConstraints::Create());
    if (!peer_) throw std::runtime_error("Could not create WebRTC peer");
    peer_->RegisterRTCPeerConnectionObserver(this);
    const auto state = state_;
    const auto peer = peer_;
    const auto fail = [state](const char*) { state->Set(""); };
    peer_->SetRemoteDescription(offer.c_str(), "offer", [peer, track, state] {
      vector<string> streams;
      streams.push_back("aedux-desktop");
      if (!peer->AddTrack(track, streams)) {
        state->Set("");
        return;
      }
      const auto error = [state](const char*) { state->Set(""); };
      peer->CreateAnswer([peer, state](const string sdp, const string type) {
        peer->SetLocalDescription(sdp, type,
            [state] { state->local_set = true; },
            [state](const char*) { state->Set(""); });
      }, error, RTCMediaConstraints::Create());
    }, fail);
  }

  ~Peer() override {
    peer_->DeRegisterRTCPeerConnectionObserver();
    peer_->Close();
    factory_->Delete(peer_);
  }

  std::optional<std::string> Poll() {
    if (state_->local_set && state_->gathering_complete && !requested_) {
      requested_ = true;
      const auto state = state_;
      peer_->GetLocalDescription(
          [state](const char* sdp, const char*) { state->Set(sdp); },
          [state](const char*) { state->Set(""); });
    }
    return state_->Get();
  }

  std::vector<WindowsCapture::SenderStats> SampleSenderStats() {
    const auto state = stats_;
    std::vector<WindowsCapture::SenderStats> latest;
    {
      const std::lock_guard lock(state->mutex);
      if (state->sampling) return latest;
      latest.swap(state->reports);
      state->sampling = true;
    }
    peer_->GetStats(
        [state](const vector<scoped_refptr<MediaRTCStats>> reports) {
          auto parsed = aedux::VideoSenderStats(reports);
          const std::lock_guard lock(state->mutex);
          state->reports = std::move(parsed);
          state->sampling = false;
        },
        [state](const char*) {
          const std::lock_guard lock(state->mutex);
          state->sampling = false;
        });
    return latest;
  }

  void OnIceGatheringState(RTCIceGatheringState state) override {
    if (state == RTCIceGatheringStateComplete) state_->gathering_complete = true;
  }
  void OnSignalingState(RTCSignalingState) override {}
  void OnPeerConnectionState(RTCPeerConnectionState) override {}
  void OnIceConnectionState(RTCIceConnectionState) override {}
  void OnIceCandidate(scoped_refptr<RTCIceCandidate>) override {}
  void OnAddStream(scoped_refptr<RTCMediaStream>) override {}
  void OnRemoveStream(scoped_refptr<RTCMediaStream>) override {}
  void OnDataChannel(scoped_refptr<RTCDataChannel>) override {}
  void OnRenegotiationNeeded() override {}
  void OnTrack(scoped_refptr<RTCRtpTransceiver>) override {}
  void OnAddTrack(vector<scoped_refptr<RTCMediaStream>>, scoped_refptr<RTCRtpReceiver>) override {}
  void OnRemoveTrack(scoped_refptr<RTCRtpReceiver>) override {}

 private:
  scoped_refptr<RTCPeerConnectionFactory> factory_;
  scoped_refptr<RTCPeerConnection> peer_;
  std::shared_ptr<AnswerState> state_;
  bool requested_ = false;
  std::shared_ptr<SenderStatsState> stats_ = std::make_shared<SenderStatsState>();
};
}  // namespace

class WindowsCapture::Impl {
 public:
  Impl(HMONITOR monitor, int resolution, int frame_rate, bool diagnostics) {
    static std::once_flag lib_initialized;
    std::call_once(lib_initialized, [] { LibWebRTC::Initialize(); });
    factory = LibWebRTC::CreateRTCPeerConnectionFactory();
    if (!factory || !factory->Initialize()) {
      throw std::runtime_error("Could not initialize WebRTC");
    }
    try {
      const auto source = factory->CreateCustomVideoSource("aedux-wgc", RTCMediaConstraints::Create());
      if (!source) throw std::runtime_error("Could not create a native WebRTC video source");
      track = factory->CreateVideoTrack(source, "aedux-desktop-video");
      if (!track) throw std::runtime_error("Could not create a desktop video track");
      frames_ = std::make_unique<aedux::CaptureFrames>(
          source, monitor, resolution, frame_rate, diagnostics);
    } catch (...) {
      track = nullptr;
      factory->Terminate();
      throw;
    }
  }

  ~Impl() {
    frames_.reset();
    peers.clear();
    track = nullptr;
    if (factory) factory->Terminate();
  }

  scoped_refptr<RTCPeerConnectionFactory> factory;
  scoped_refptr<RTCVideoTrack> track;
  std::map<int, std::unique_ptr<Peer>> peers;
  int next_id = 1;

  bool BeginResolutionUpdate(int resolution) {
    return frames_->BeginResolutionUpdate(resolution);
  }

  std::optional<bool> PollResolutionUpdate() {
    return frames_->PollResolutionUpdate();
  }

 private:
  std::unique_ptr<aedux::CaptureFrames> frames_;
};

WindowsCapture::WindowsCapture(HMONITOR monitor, int resolution, int frame_rate, bool diagnostics)
    : impl_(std::make_unique<Impl>(monitor, resolution, frame_rate, diagnostics)) {}
WindowsCapture::~WindowsCapture() = default;

bool WindowsCapture::IsSupported() {
  return aedux::CaptureFrames::IsSupported();
}

bool WindowsCapture::BeginResolutionUpdate(int resolution) {
  return impl_->BeginResolutionUpdate(resolution);
}

std::optional<bool> WindowsCapture::PollResolutionUpdate() {
  return impl_->PollResolutionUpdate();
}

int WindowsCapture::Answer(const std::string& offer,
                           const std::optional<RelayCredentials>& relay) {
  const int id = impl_->next_id++;
  impl_->peers.emplace(id, std::make_unique<Peer>(impl_->factory, impl_->track, offer, relay));
  return id;
}

std::optional<std::string> WindowsCapture::PollAnswer(int id) {
  const auto peer = impl_->peers.find(id);
  if (peer == impl_->peers.end()) return std::string();
  return peer->second->Poll();
}

void WindowsCapture::ClosePeer(int id) {
  impl_->peers.erase(id);
}

std::vector<WindowsCapture::SenderStats> WindowsCapture::SampleSenderStats(int id) {
  const auto peer = impl_->peers.find(id);
  if (peer == impl_->peers.end()) return {};
  return peer->second->SampleSenderStats();
}
