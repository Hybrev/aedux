#include "windows_capture.h"

#include <d3d11.h>
#include <windows.graphics.capture.interop.h>
#include <windows.graphics.directx.direct3d11.interop.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Graphics.Capture.h>
#include <winrt/Windows.Graphics.DirectX.Direct3D11.h>

#include <algorithm>
#include <atomic>
#include <map>
#include <mutex>
#include <stdexcept>
#include <vector>

#include "libwebrtc.h"
#include "rtc_video_frame.h"

namespace {
using namespace winrt;
using namespace winrt::Windows::Graphics::Capture;
using namespace winrt::Windows::Graphics::DirectX;
using namespace winrt::Windows::Graphics::DirectX::Direct3D11;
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

class Peer : public RTCPeerConnectionObserver {
 public:
  Peer(scoped_refptr<RTCPeerConnectionFactory> factory,
       scoped_refptr<RTCVideoTrack> track, const std::string& offer)
      : factory_(std::move(factory)), state_(std::make_shared<AnswerState>()) {
    RTCConfiguration config;
    config.offer_to_receive_audio = false;
    config.offer_to_receive_video = false;
    peer_ = factory_->Create(config, RTCMediaConstraints::Create());
    if (!peer_) throw std::runtime_error("Could not create WebRTC peer");
    peer_->RegisterRTCPeerConnectionObserver(this);
    const auto state = state_;
    const auto peer = peer_;
    const auto fail = [state](const char*) { state->Set(""); };
    peer_->SetRemoteDescription(offer.c_str(), "offer", [peer, track, state] {
      vector<string> streams;
      streams.push_back("aevro-desktop");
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
};

void ToI420(const D3D11_MAPPED_SUBRESOURCE& pixels, int width, int height,
            std::vector<uint8_t>& i420) {
  const auto size = static_cast<size_t>(width) * static_cast<size_t>(height);
  i420.resize(size * 3 / 2);
  auto* y_plane = i420.data();
  auto* u_plane = y_plane + size;
  auto* v_plane = u_plane + size / 4;
  const auto* data = static_cast<const uint8_t*>(pixels.pData);
  const auto luma = [](int b, int g, int r) {
    return static_cast<uint8_t>(((25 * b + 129 * g + 66 * r + 128) >> 8) + 16);
  };
  for (int row = 0; row < height; row += 2) {
    const auto* top = data + static_cast<size_t>(row) * pixels.RowPitch;
    const auto* bottom = top + pixels.RowPitch;
    auto* top_y = y_plane + static_cast<size_t>(row) * static_cast<size_t>(width);
    auto* bottom_y = top_y + width;
    for (int x = 0; x < width; x += 2, top += 8, bottom += 8) {
      top_y[x] = luma(top[0], top[1], top[2]);
      top_y[x + 1] = luma(top[4], top[5], top[6]);
      bottom_y[x] = luma(bottom[0], bottom[1], bottom[2]);
      bottom_y[x + 1] = luma(bottom[4], bottom[5], bottom[6]);
      const int b = (top[0] + top[4] + bottom[0] + bottom[4] + 2) / 4;
      const int g = (top[1] + top[5] + bottom[1] + bottom[5] + 2) / 4;
      const int r = (top[2] + top[6] + bottom[2] + bottom[6] + 2) / 4;
      *u_plane++ = static_cast<uint8_t>(((112 * b - 74 * g - 38 * r + 128) >> 8) + 128);
      *v_plane++ = static_cast<uint8_t>(((-18 * b - 94 * g + 112 * r + 128) >> 8) + 128);
    }
  }
}

class FrameSource {
 public:
  explicit FrameSource(scoped_refptr<RTCVideoSource> source)
      : source_(std::move(source)) {
    check_hresult(D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr,
        D3D11_CREATE_DEVICE_BGRA_SUPPORT, nullptr, 0, D3D11_SDK_VERSION,
        device_.put(), nullptr, context_.put()));
    com_ptr<::IInspectable> inspectable;
    const auto dxgi = device_.as<IDXGIDevice>();
    check_hresult(CreateDirect3D11DeviceFromDXGIDevice(dxgi.get(), inspectable.put()));
    direct_device_ = inspectable.as<IDirect3DDevice>();
  }

  IDirect3DDevice Device() const { return direct_device_; }

  void Push(const Direct3D11CaptureFrame& frame) {
    const auto surface = frame.Surface().as<::Windows::Graphics::DirectX::Direct3D11::IDirect3DDxgiInterfaceAccess>();
    com_ptr<ID3D11Texture2D> captured;
    check_hresult(surface->GetInterface(__uuidof(ID3D11Texture2D), captured.put_void()));
    D3D11_TEXTURE2D_DESC desc{};
    captured->GetDesc(&desc);
    const auto size = frame.ContentSize();
    const int width = (std::min(size.Width, static_cast<int>(desc.Width))) & ~1;
    const int height = (std::min(size.Height, static_cast<int>(desc.Height))) & ~1;
    if (width < 2 || height < 2) return;

    if (!staging_ || staging_width_ != desc.Width || staging_height_ != desc.Height) {
      staging_ = nullptr;
      desc.Usage = D3D11_USAGE_STAGING;
      desc.BindFlags = 0;
      desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
      desc.MiscFlags = 0;
      check_hresult(device_->CreateTexture2D(&desc, nullptr, staging_.put()));
      staging_width_ = desc.Width;
      staging_height_ = desc.Height;
    }
    context_->CopyResource(staging_.get(), captured.get());
    D3D11_MAPPED_SUBRESOURCE pixels{};
    check_hresult(context_->Map(staging_.get(), 0, D3D11_MAP_READ, 0, &pixels));
    try {
      ToI420(pixels, width, height, i420_);
    } catch (...) {
      context_->Unmap(staging_.get(), 0);
      throw;
    }
    context_->Unmap(staging_.get(), 0);

    source_->OnCapturedFrame(RTCVideoFrame::Create(
        width, height, i420_.data(), static_cast<int>(i420_.size())));
  }

 private:
  scoped_refptr<RTCVideoSource> source_;
  com_ptr<ID3D11Device> device_;
  com_ptr<ID3D11DeviceContext> context_;
  com_ptr<ID3D11Texture2D> staging_;
  IDirect3DDevice direct_device_{nullptr};
  UINT staging_width_ = 0;
  UINT staging_height_ = 0;
  std::vector<uint8_t> i420_;
};
}  // namespace

class WindowsCapture::Impl {
 public:
  explicit Impl(HMONITOR monitor) {
    const auto interop = get_activation_factory<GraphicsCaptureItem, IGraphicsCaptureItemInterop>();
    GraphicsCaptureItem item{nullptr};
    check_hresult(interop->CreateForMonitor(monitor, guid_of<GraphicsCaptureItem>(), put_abi(item)));

    static std::once_flag lib_initialized;
    std::call_once(lib_initialized, [] { LibWebRTC::Initialize(); });
    factory = LibWebRTC::CreateRTCPeerConnectionFactory();
    if (!factory || !factory->Initialize()) {
      throw std::runtime_error("Could not initialize WebRTC");
    }
    const auto source = factory->CreateCustomVideoSource("aevro-wgc", RTCMediaConstraints::Create());
    if (!source) throw std::runtime_error("Could not create a native WebRTC video source");
    track = factory->CreateVideoTrack(source, "aevro-desktop-video");
    if (!track) throw std::runtime_error("Could not create a desktop video track");
    frames_ = std::make_shared<FrameSource>(source);

    auto size = item.Size();
    const auto device = frames_->Device();
    constexpr auto format = DirectXPixelFormat::B8G8R8A8UIntNormalized;
    pool_ = Direct3D11CaptureFramePool::CreateFreeThreaded(device, format, 2, size);
    token_ = pool_.FrameArrived([weak = std::weak_ptr<FrameSource>(frames_), size](
        const Direct3D11CaptureFramePool& sender, const winrt::Windows::Foundation::IInspectable&) mutable {
      const auto frames = weak.lock();
      if (!frames) return;
      try {
        const auto frame = sender.TryGetNextFrame();
        if (!frame) return;
        const auto latest = frame.ContentSize();
        if (latest.Width < 2 || latest.Height < 2) return;
        if (size.Width != latest.Width || size.Height != latest.Height) {
          frame.Close();
          sender.Recreate(frames->Device(), format, 2, latest);
          size = latest;
        } else {
          frames->Push(frame);
        }
      } catch (...) {
        // Capture can lose access when the user removes a monitor or locks Windows.
      }
    });
    session_ = pool_.CreateCaptureSession(item);
    session_.StartCapture();
  }

  ~Impl() {
    try {
      if (pool_) pool_.FrameArrived(token_);
      if (session_) session_.Close();
      if (pool_) pool_.Close();
    } catch (...) {
      // Windows may already have closed capture for this monitor.
    }
    peers.clear();
    frames_.reset();
    track = nullptr;
    if (factory) factory->Terminate();
  }

  scoped_refptr<RTCPeerConnectionFactory> factory;
  scoped_refptr<RTCVideoTrack> track;
  std::map<int, std::unique_ptr<Peer>> peers;
  int next_id = 1;

 private:
  std::shared_ptr<FrameSource> frames_;
  Direct3D11CaptureFramePool pool_{nullptr};
  GraphicsCaptureSession session_{nullptr};
  event_token token_{};
};

WindowsCapture::WindowsCapture(HMONITOR monitor)
    : impl_(std::make_unique<Impl>(monitor)) {}
WindowsCapture::~WindowsCapture() = default;

bool WindowsCapture::IsSupported() {
  try {
    return GraphicsCaptureSession::IsSupported();
  } catch (...) {
    return false;
  }
}

int WindowsCapture::Answer(const std::string& offer) {
  const int id = impl_->next_id++;
  impl_->peers.emplace(id, std::make_unique<Peer>(impl_->factory, impl_->track, offer));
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
