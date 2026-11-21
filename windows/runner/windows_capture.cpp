#include "windows_capture.h"

#include <d3d11.h>
#include <windows.graphics.capture.interop.h>
#include <windows.graphics.directx.direct3d11.interop.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Graphics.Capture.h>
#include <winrt/Windows.Graphics.DirectX.Direct3D11.h>

#include <algorithm>
#include <array>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstring>
#include <map>
#include <mutex>
#include <sstream>
#include <stdexcept>
#include <thread>
#include <utility>
#include <vector>

#include "../../native/stream_size.h"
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

struct SenderStatsState {
  std::mutex mutex;
  bool sampling = false;
  std::vector<WindowsCapture::SenderStats> reports;
};

std::vector<WindowsCapture::SenderStats> VideoSenderStats(
    const vector<scoped_refptr<MediaRTCStats>>& reports) {
  std::vector<WindowsCapture::SenderStats> result;
  const auto count = reports.size();
  for (decltype(reports.size()) i = 0; i < count; ++i) {
    const auto report = reports[i];
    if (report->type().std_string() != "outbound-rtp") continue;
    WindowsCapture::SenderStats stats{
        report->id().std_string(), static_cast<double>(report->timestamp_us()), {}};
    const auto members = report->Members();
    const auto member_count = members.size();
    for (decltype(members.size()) j = 0; j < member_count; ++j) {
      const auto member = members[j];
      if (!member->IsDefined()) continue;
      const auto name = member->GetName().std_string();
      if (name != "framesPerSecond" && name != "framesEncoded" &&
          name != "totalEncodeTime" && name != "frameWidth" && name != "frameHeight") {
        continue;
      }
      switch (member->GetType()) {
        case RTCStatsMember::Type::kDouble:
          stats.values.emplace_back(name, member->ValueDouble());
          break;
        case RTCStatsMember::Type::kUint32:
          stats.values.emplace_back(name, member->ValueUint32());
          break;
        case RTCStatsMember::Type::kUint64:
          stats.values.emplace_back(name, static_cast<double>(member->ValueUint64()));
          break;
        default:
          break;
      }
    }
    if (!stats.values.empty()) result.push_back(std::move(stats));
  }
  return result;
}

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
          auto parsed = VideoSenderStats(reports);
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

constexpr auto kCaptureFormat = DirectXPixelFormat::B8G8R8A8UIntNormalized;
constexpr int kCaptureBuffers = 2;
using Clock = std::chrono::steady_clock;

D3D11_TEXTURE2D_DESC BgraTexture(AeduxFrameSize size, D3D11_USAGE usage) {
  D3D11_TEXTURE2D_DESC desc{};
  desc.Width = static_cast<UINT>(size.width);
  desc.Height = static_cast<UINT>(size.height);
  desc.MipLevels = 1;
  desc.ArraySize = 1;
  desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
  desc.SampleDesc.Count = 1;
  desc.Usage = usage;
  return desc;
}

class VideoScaler {
 public:
  VideoScaler(ID3D11Device* device, ID3D11DeviceContext* context,
              AeduxFrameSize input, AeduxFrameSize output)
      : input_size_(input) {
    check_hresult(device->QueryInterface(IID_PPV_ARGS(video_device_.put())));
    check_hresult(context->QueryInterface(IID_PPV_ARGS(context_.put())));
    D3D11_VIDEO_PROCESSOR_CONTENT_DESC content{};
    content.InputFrameFormat = D3D11_VIDEO_FRAME_FORMAT_PROGRESSIVE;
    content.InputFrameRate = content.OutputFrameRate = {60, 1};
    content.InputWidth = input.width;
    content.InputHeight = input.height;
    content.OutputWidth = output.width;
    content.OutputHeight = output.height;
    content.Usage = D3D11_VIDEO_USAGE_PLAYBACK_NORMAL;
    check_hresult(video_device_->CreateVideoProcessorEnumerator(&content, enumerator_.put()));
    UINT support = 0;
    check_hresult(enumerator_->CheckVideoProcessorFormat(DXGI_FORMAT_B8G8R8A8_UNORM, &support));
    constexpr UINT required = D3D11_VIDEO_PROCESSOR_FORMAT_SUPPORT_INPUT |
                              D3D11_VIDEO_PROCESSOR_FORMAT_SUPPORT_OUTPUT;
    if ((support & required) != required) throw hresult_error(E_NOTIMPL);

    check_hresult(video_device_->CreateVideoProcessor(enumerator_.get(), 0, processor_.put()));
    auto desc = BgraTexture(output, D3D11_USAGE_DEFAULT);
    desc.BindFlags = D3D11_BIND_RENDER_TARGET;
    check_hresult(device->CreateTexture2D(&desc, nullptr, texture_.put()));
    D3D11_VIDEO_PROCESSOR_OUTPUT_VIEW_DESC view{};
    view.ViewDimension = D3D11_VPOV_DIMENSION_TEXTURE2D;
    check_hresult(video_device_->CreateVideoProcessorOutputView(
        texture_.get(), enumerator_.get(), &view, output_.put()));

    const RECT source{0, 0, input.width, input.height};
    const RECT target{0, 0, output.width, output.height};
    context_->VideoProcessorSetStreamFrameFormat(
        processor_.get(), 0, D3D11_VIDEO_FRAME_FORMAT_PROGRESSIVE);
    context_->VideoProcessorSetStreamAutoProcessingMode(processor_.get(), 0, FALSE);
    context_->VideoProcessorSetStreamSourceRect(processor_.get(), 0, TRUE, &source);
    context_->VideoProcessorSetStreamDestRect(processor_.get(), 0, TRUE, &target);
    context_->VideoProcessorSetOutputTargetRect(processor_.get(), TRUE, &target);
  }

  ID3D11Texture2D* Scale(ID3D11Texture2D* texture) {
    D3D11_VIDEO_PROCESSOR_INPUT_VIEW_DESC view{};
    view.ViewDimension = D3D11_VPIV_DIMENSION_TEXTURE2D;
    com_ptr<ID3D11VideoProcessorInputView> input;
    if (!input_copy_ && FAILED(video_device_->CreateVideoProcessorInputView(
                            texture, enumerator_.get(), &view, input.put()))) {
      auto device = video_device_.as<ID3D11Device>();
      const auto desc = BgraTexture(input_size_, D3D11_USAGE_DEFAULT);
      check_hresult(device->CreateTexture2D(&desc, nullptr, input_copy_.put()));
      check_hresult(video_device_->CreateVideoProcessorInputView(
          input_copy_.get(), enumerator_.get(), &view, copied_input_view_.put()));
    }
    if (input_copy_) {
      const D3D11_BOX region{0, 0, 0, static_cast<UINT>(input_size_.width),
                             static_cast<UINT>(input_size_.height), 1};
      auto context = context_.as<ID3D11DeviceContext>();
      context->CopySubresourceRegion(input_copy_.get(), 0, 0, 0, 0, texture, 0, &region);
      input = copied_input_view_;
    }
    D3D11_VIDEO_PROCESSOR_STREAM stream{};
    stream.Enable = TRUE;
    stream.pInputSurface = input.get();
    check_hresult(context_->VideoProcessorBlt(processor_.get(), output_.get(), 0, 1, &stream));
    return texture_.get();
  }

 private:
  const AeduxFrameSize input_size_;
  com_ptr<ID3D11Texture2D> input_copy_;
  com_ptr<ID3D11VideoProcessorInputView> copied_input_view_;
  com_ptr<ID3D11VideoDevice> video_device_;
  com_ptr<ID3D11VideoContext> context_;
  com_ptr<ID3D11VideoProcessorEnumerator> enumerator_;
  com_ptr<ID3D11VideoProcessor> processor_;
  com_ptr<ID3D11Texture2D> texture_;
  com_ptr<ID3D11VideoProcessorOutputView> output_;
};

struct CaptureSignal {
  std::mutex mutex;
  std::condition_variable changed;
  bool frame_arrived = false;
  bool stopping = false;
};

class FrameSource {
 public:
  FrameSource(scoped_refptr<RTCVideoSource> source, const GraphicsCaptureItem& item,
              int resolution, int frame_rate, bool diagnostics)
      : source_(std::move(source)), resolution_(resolution), diagnostics_(diagnostics),
        frame_interval_(std::chrono::microseconds(1000000 / frame_rate)),
        size_(item.Size()) {
    constexpr UINT flags = D3D11_CREATE_DEVICE_BGRA_SUPPORT;
    if (FAILED(CreateDevice(flags | D3D11_CREATE_DEVICE_VIDEO_SUPPORT))) {
      device_ = nullptr;
      context_ = nullptr;
      check_hresult(CreateDevice(flags));
    }
    com_ptr<::IInspectable> inspectable;
    const auto dxgi = device_.as<IDXGIDevice>();
    check_hresult(CreateDirect3D11DeviceFromDXGIDevice(dxgi.get(), inspectable.put()));
    direct_device_ = inspectable.as<IDirect3DDevice>();

    try {
      pool_ = Direct3D11CaptureFramePool::CreateFreeThreaded(
          direct_device_, kCaptureFormat, kCaptureBuffers, size_);
      arrival_ = pool_.FrameArrived(auto_revoke,
          [signal = signal_](const auto&, const auto&) {
            std::lock_guard lock(signal->mutex);
            signal->frame_arrived = true;
            signal->changed.notify_one();
          });
      session_ = pool_.CreateCaptureSession(item);
      session_.StartCapture();
      worker_ = std::thread([this] { Run(); });
    } catch (...) {
      Stop();
      throw;
    }
  }

  ~FrameSource() { Stop(); }

  bool BeginResolutionUpdate(int resolution) {
    std::lock_guard lock(signal_->mutex);
    if (signal_->stopping) return false;
    resolution_update_ = resolution;
    resolution_result_.reset();
    signal_->changed.notify_one();
    return true;
  }

  std::optional<bool> PollResolutionUpdate() {
    std::lock_guard lock(signal_->mutex);
    return resolution_result_;
  }

 private:
  struct StagingSlot {
    com_ptr<ID3D11Texture2D> texture;
    uint64_t sequence = 0;
    Clock::time_point submitted;
    AeduxFrameSize size{};
  };

  HRESULT CreateDevice(UINT flags) {
    return D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr, flags,
        nullptr, 0, D3D11_SDK_VERSION, device_.put(), nullptr, context_.put());
  }

  void Stop() {
    {
      std::lock_guard lock(signal_->mutex);
      signal_->stopping = true;
      signal_->changed.notify_one();
    }
    if (worker_.joinable()) worker_.join();
    arrival_.revoke();
    try { if (session_) session_.Close(); } catch (const hresult_error&) {}
    try { if (pool_) pool_.Close(); } catch (const hresult_error&) {}
  }

  void Run() {
    try {
      init_apartment(apartment_type::multi_threaded);
    } catch (const hresult_error&) {
      OutputDebugStringA("Aedux: Windows capture worker could not initialize COM\n");
      std::lock_guard lock(signal_->mutex);
      signal_->stopping = true;
      resolution_result_ = false;
      return;
    }

    while (true) {
      bool arrived;
      std::optional<int> resolution;
      {
        std::unique_lock lock(signal_->mutex);
        const auto wake = [this] {
          return signal_->stopping || signal_->frame_arrived || resolution_update_.has_value();
        };
        if (slots_[0].sequence || slots_[1].sequence) {
          signal_->changed.wait_for(lock, std::chrono::milliseconds(1), wake);
        } else if (pending_) {
          signal_->changed.wait_until(lock, next_submission_, wake);
        } else {
          signal_->changed.wait(lock, wake);
        }
        if (signal_->stopping) break;
        arrived = std::exchange(signal_->frame_arrived, false);
        resolution = std::exchange(resolution_update_, std::nullopt);
      }

      bool resolution_applied = false;
      try {
        if (arrived) DrainCapture();
        if (resolution) resolution_applied = ApplyResolution(*resolution);
        DeliverReady();
        if (pending_ && Clock::now() >= next_submission_) {
          for (auto& slot : slots_) {
            if (slot.sequence == 0) {
              Submit(slot);
              break;
            }
          }
        }
        LogInterval();
      } catch (...) {
        // An interrupted capture can leave queued frames tied to a lost surface.
        pending_ = nullptr;
        slots_ = {};
        scaler_.reset();
        layout_ready_ = false;
      }
      if (resolution) {
        std::lock_guard lock(signal_->mutex);
        resolution_result_ = resolution_applied;
      }
    }

    pending_ = nullptr;
    slots_ = {};
    scaler_.reset();
    uninit_apartment();
  }

  void DrainCapture() {
    for (int i = 0; i < kCaptureBuffers; ++i) {
      auto frame = pool_.TryGetNextFrame();
      if (!frame) return;
      const auto size = frame.ContentSize();
      if (size.Width < 2 || size.Height < 2) continue;
      if (size.Width != size_.Width || size.Height != size_.Height) {
        frame.Close();
        pending_ = nullptr;
        slots_ = {};
        scaler_.reset();
        layout_ready_ = false;
        pool_.Recreate(direct_device_, kCaptureFormat, kCaptureBuffers, size);
        size_ = size;
        next_submission_ = {};
        return;
      }
      ++captured_;
      if (pending_) ++skipped_;
      pending_ = std::move(frame);
    }
  }

  void LogCpuFallback() {
    if (diagnostics_ && !fallback_logged_) {
      OutputDebugStringA("Aedux Windows capture: using CPU scaling\n");
      fallback_logged_ = true;
    }
  }

  void AllocateReadback(StagingSlot& slot, AeduxFrameSize size) {
    auto staging = BgraTexture(size, D3D11_USAGE_STAGING);
    staging.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    com_ptr<ID3D11Texture2D> texture;
    check_hresult(device_->CreateTexture2D(&staging, nullptr, texture.put()));
    slot.texture = std::move(texture);
    slot.size = size;
  }

  void ConfigureLayout(AeduxFrameSize input, AeduxFrameSize output) {
    std::unique_ptr<VideoScaler> scaler;
    const bool scaling = input.width != output.width || input.height != output.height;
    if (scaling) {
      try {
        scaler = std::make_unique<VideoScaler>(device_.get(), context_.get(), input, output);
      } catch (const hresult_error&) {
        LogCpuFallback();
      }
    }

    std::array<StagingSlot, 2> slots;
    for (auto& slot : slots) AllocateReadback(slot, scaler ? output : input);
    const auto pixels = static_cast<size_t>(output.width) * output.height;
    i420_.reserve(pixels * 3 / 2);
    if (scaling && !scaler) {
      scaled_bgra_.reserve(pixels);
      source_columns_.reserve(output.width);
    }
    slots_ = std::move(slots);
    scaler_ = std::move(scaler);
    source_columns_.clear();
    input_ = input;
    output_ = output;
    layout_ready_ = true;
  }

  bool ApplyResolution(int resolution) {
    const auto input = layout_ready_ ? input_ : AeduxFrameSize{size_.Width, size_.Height};
    const auto output = AeduxStreamSize(input.width, input.height, resolution);
    if (!output.width || !output.height) return false;
    try {
      if (!layout_ready_ || output.width != output_.width || output.height != output_.height) {
        ConfigureLayout(input, output);
      }
      resolution_ = resolution;
      return true;
    } catch (...) {
      return false;
    }
  }

  void Submit(StagingSlot& slot) {
    auto frame = std::exchange(pending_, Direct3D11CaptureFrame{nullptr});
    const auto surface = frame.Surface().as<::Windows::Graphics::DirectX::Direct3D11::IDirect3DDxgiInterfaceAccess>();
    com_ptr<ID3D11Texture2D> captured;
    check_hresult(surface->GetInterface(__uuidof(ID3D11Texture2D), captured.put_void()));
    D3D11_TEXTURE2D_DESC desc{};
    captured->GetDesc(&desc);
    const AeduxFrameSize input{
        std::min(size_.Width, static_cast<int>(desc.Width)),
        std::min(size_.Height, static_cast<int>(desc.Height))};
    const auto output = AeduxStreamSize(input.width, input.height, resolution_);
    if (output.width < 2 || output.height < 2) return;
    if (!layout_ready_ || input.width != input_.width || input.height != input_.height) {
      ConfigureLayout(input, output);
    }

    ID3D11Texture2D* texture = captured.get();
    bool gpu_scaled = false;
    if (scaler_) {
      try {
        texture = scaler_->Scale(texture);
        gpu_scaled = true;
      } catch (const hresult_error&) {
        scaler_.reset();
        LogCpuFallback();
      }
    }
    const auto read_size = gpu_scaled ? output_ : input_;
    if (slot.size.width != read_size.width || slot.size.height != read_size.height) {
      AllocateReadback(slot, read_size);
    }
    const D3D11_BOX region{0, 0, 0, static_cast<UINT>(read_size.width),
                           static_cast<UINT>(read_size.height), 1};
    const auto now = Clock::now();
    context_->CopySubresourceRegion(slot.texture.get(), 0, 0, 0, 0, texture, 0, &region);
    // Submit even if WGC sends no further frames. A nonblocking Map cannot flush for us.
    context_->Flush();
    slot.sequence = ++sequence_;
    slot.submitted = now;
    const auto due = next_submission_ + frame_interval_;
    next_submission_ = std::max(due, now + frame_interval_ - std::chrono::milliseconds(1));
  }

  void DeliverReady() {
    auto* newest = &slots_[0];
    auto* older = &slots_[1];
    if (newest->sequence < older->sequence) std::swap(newest, older);
    for (auto* slot : {newest, older}) {
      if (!slot->sequence) continue;
      D3D11_MAPPED_SUBRESOURCE pixels{};
      const auto mapped = context_->Map(slot->texture.get(), 0, D3D11_MAP_READ,
                                        D3D11_MAP_FLAG_DO_NOT_WAIT, &pixels);
      if (mapped == DXGI_ERROR_WAS_STILL_DRAWING) continue;
      check_hresult(mapped);
      const auto sequence = std::exchange(slot->sequence, 0);
      if (sequence <= delivered_sequence_) {
        context_->Unmap(slot->texture.get(), 0);
        ++skipped_;
        continue;
      }

      const auto ready = Clock::now();
      auto conversion_start = ready;
      try {
        const auto size = slot->size;
        if (size.width != output_.width || size.height != output_.height) {
          pixels = ScaleBgra(pixels, size);
          conversion_start = Clock::now();
        }
        ToI420(pixels, output_.width, output_.height, i420_);
      } catch (...) {
        context_->Unmap(slot->texture.get(), 0);
        throw;
      }
      context_->Unmap(slot->texture.get(), 0);
      const auto converted = Clock::now();
      source_->OnCapturedFrame(RTCVideoFrame::Create(
          output_.width, output_.height, i420_.data(), static_cast<int>(i420_.size())));
      delivered_sequence_ = sequence;
      ++delivered_;
      if (diagnostics_) {
        readback_ += ready - slot->submitted;
        cpu_scaling_ += conversion_start - ready;
        conversion_ += converted - conversion_start;
      }
    }
  }

  D3D11_MAPPED_SUBRESOURCE ScaleBgra(const D3D11_MAPPED_SUBRESOURCE& pixels, AeduxFrameSize input) {
    const auto width = static_cast<size_t>(output_.width);
    const auto height = static_cast<size_t>(output_.height);
    scaled_bgra_.resize(width * height);
    if (source_columns_.empty()) {
      source_columns_.resize(width);
      for (size_t x = 0; x < width; ++x) {
        source_columns_[x] = ((2 * x + 1) * input.width / (2 * width)) * sizeof(uint32_t);
      }
    }
    const auto* source = static_cast<const uint8_t*>(pixels.pData);
    for (size_t y = 0; y < height; ++y) {
      const auto* row = source + ((2 * y + 1) * input.height / (2 * height)) * pixels.RowPitch;
      for (size_t x = 0; x < width; ++x) {
        std::memcpy(&scaled_bgra_[y * width + x], row + source_columns_[x], sizeof(uint32_t));
      }
    }
    return {scaled_bgra_.data(), static_cast<UINT>(width * sizeof(uint32_t)), 0};
  }

  void LogInterval() {
    if (!diagnostics_) return;
    const auto now = Clock::now();
    const std::chrono::duration<double> elapsed = now - interval_start_;
    if (elapsed < std::chrono::seconds(6)) return;
    std::ostringstream log;
    log << "Aedux Windows capture " << output_.width << 'x' << output_.height
        << " capture_fps=" << captured_ / elapsed.count()
        << " delivered_fps=" << delivered_ / elapsed.count()
        << " skipped=" << skipped_;
    if (delivered_) {
      using Milliseconds = std::chrono::duration<double, std::milli>;
      log << " readback_wait_ms=" << Milliseconds(readback_).count() / delivered_
          << " cpu_scale_ms=" << Milliseconds(cpu_scaling_).count() / delivered_
          << " i420_ms=" << Milliseconds(conversion_).count() / delivered_;
    }
    log << '\n';
    OutputDebugStringA(log.str().c_str());
    interval_start_ = now;
    captured_ = delivered_ = skipped_ = 0;
    readback_ = cpu_scaling_ = conversion_ = {};
  }

  scoped_refptr<RTCVideoSource> source_;
  int resolution_;
  const bool diagnostics_;
  const std::chrono::microseconds frame_interval_;
  winrt::Windows::Graphics::SizeInt32 size_;
  com_ptr<ID3D11Device> device_;
  com_ptr<ID3D11DeviceContext> context_;
  IDirect3DDevice direct_device_{nullptr};
  Direct3D11CaptureFramePool pool_{nullptr};
  GraphicsCaptureSession session_{nullptr};
  Direct3D11CaptureFramePool::FrameArrived_revoker arrival_;
  std::shared_ptr<CaptureSignal> signal_ = std::make_shared<CaptureSignal>();
  std::thread worker_;
  std::optional<int> resolution_update_;
  std::optional<bool> resolution_result_;
  Direct3D11CaptureFrame pending_{nullptr};
  std::array<StagingSlot, 2> slots_;
  std::unique_ptr<VideoScaler> scaler_;
  AeduxFrameSize input_{};
  AeduxFrameSize output_{};
  bool layout_ready_ = false;
  std::vector<size_t> source_columns_;
  std::vector<uint32_t> scaled_bgra_;
  std::vector<uint8_t> i420_;
  Clock::time_point next_submission_{};
  uint64_t sequence_ = 0;
  uint64_t delivered_sequence_ = 0;
  Clock::time_point interval_start_ = Clock::now();
  Clock::duration readback_{};
  Clock::duration cpu_scaling_{};
  Clock::duration conversion_{};
  int captured_ = 0;
  int delivered_ = 0;
  int skipped_ = 0;
  bool fallback_logged_ = false;
};
}  // namespace

class WindowsCapture::Impl {
 public:
  Impl(HMONITOR monitor, int resolution, int frame_rate, bool diagnostics) {
    const auto interop = get_activation_factory<GraphicsCaptureItem, IGraphicsCaptureItemInterop>();
    GraphicsCaptureItem item{nullptr};
    check_hresult(interop->CreateForMonitor(monitor, guid_of<GraphicsCaptureItem>(), put_abi(item)));

    static std::once_flag lib_initialized;
    std::call_once(lib_initialized, [] { LibWebRTC::Initialize(); });
    factory = LibWebRTC::CreateRTCPeerConnectionFactory();
    if (!factory || !factory->Initialize()) {
      throw std::runtime_error("Could not initialize WebRTC");
    }
    const auto source = factory->CreateCustomVideoSource("aedux-wgc", RTCMediaConstraints::Create());
    if (!source) throw std::runtime_error("Could not create a native WebRTC video source");
    track = factory->CreateVideoTrack(source, "aedux-desktop-video");
    if (!track) throw std::runtime_error("Could not create a desktop video track");
    frames_ = std::make_unique<FrameSource>(source, item, resolution, frame_rate, diagnostics);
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
  std::unique_ptr<FrameSource> frames_;
};

WindowsCapture::WindowsCapture(HMONITOR monitor, int resolution, int frame_rate, bool diagnostics)
    : impl_(std::make_unique<Impl>(monitor, resolution, frame_rate, diagnostics)) {}
WindowsCapture::~WindowsCapture() = default;

bool WindowsCapture::IsSupported() {
  try {
    return GraphicsCaptureSession::IsSupported();
  } catch (...) {
    return false;
  }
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
