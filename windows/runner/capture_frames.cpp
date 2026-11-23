#include "capture_frames.h"

#include <d3d11.h>
#include <windows.graphics.capture.interop.h>
#include <windows.graphics.directx.direct3d11.interop.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Graphics.Capture.h>
#include <winrt/Windows.Graphics.DirectX.Direct3D11.h>

#include <algorithm>
#include <array>
#include <chrono>
#include <condition_variable>
#include <mutex>
#include <thread>
#include <utility>
#include <vector>

#include "capture_diagnostics.h"
#include "capture_pixels.h"
#include "frame_repeat_cadence.h"
#include "rtc_video_frame.h"

namespace aedux {
using namespace winrt;
using namespace winrt::Windows::Graphics::Capture;
using namespace winrt::Windows::Graphics::DirectX;
using namespace winrt::Windows::Graphics::DirectX::Direct3D11;
using namespace libwebrtc;

namespace {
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

}  // namespace

class CaptureFrames::Impl {
 public:
  Impl(scoped_refptr<RTCVideoSource> source, const GraphicsCaptureItem& item,
              int resolution, int frame_rate, bool diagnostics)
      : source_(std::move(source)), resolution_(resolution), diagnostics_(diagnostics),
        frame_interval_(std::chrono::microseconds(1000000 / frame_rate)),
        repeat_cadence_(frame_interval_), item_(item), size_(item.Size()) {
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

    if (resolution == AEDUX_NATIVE_RESOLUTION &&
        (!AeduxValidMonitorSize(size_.Width, size_.Height) || !ApplyResolution(resolution))) {
      winrt::throw_hresult(E_FAIL);
    }

    try {
      pool_ = Direct3D11CaptureFramePool::CreateFreeThreaded(
          direct_device_, kCaptureFormat, kCaptureBuffers, size_);
      arrival_ = pool_.FrameArrived(auto_revoke,
          [signal = signal_](const auto&, const auto&) {
            std::lock_guard lock(signal->mutex);
            signal->frame_arrived = true;
            signal->changed.notify_one();
          });
      closed_ = item_.Closed(auto_revoke, [signal = signal_](const auto&, const auto&) {
        std::lock_guard lock(signal->mutex);
        signal->stopping = true;
        signal->changed.notify_one();
      });
      session_ = pool_.CreateCaptureSession(item_);
      session_.StartCapture();
      worker_ = std::thread([this] { Run(); });
    } catch (...) {
      Stop();
      throw;
    }
  }

  ~Impl() { Stop(); }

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
    closed_.revoke();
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
        if (ReadingBack()) {
          signal_->changed.wait_for(lock, std::chrono::milliseconds(1), wake);
        } else if (pending_) {
          signal_->changed.wait_until(lock, next_submission_, wake);
        } else if (const auto deadline = repeat_cadence_.deadline()) {
          signal_->changed.wait_until(lock, *deadline, wake);
        } else {
          signal_->changed.wait(lock, wake);
        }
        if (signal_->stopping) {
          if (resolution_update_) resolution_result_ = false;
          break;
        }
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
        RepeatIfDue();
        diagnostics_.LogInterval(output_);
      } catch (...) {
        // An interrupted capture can leave queued frames tied to a lost surface.
        InvalidateFrames();
      }
      if (resolution) {
        std::lock_guard lock(signal_->mutex);
        resolution_result_ = resolution_applied && !signal_->stopping;
      }
    }

    InvalidateFrames();
    uninit_apartment();
  }

  bool ReadingBack() const { return slots_[0].sequence || slots_[1].sequence; }

  void ClearRepeat() {
    repeat_cadence_.Reset();
    last_frame_ = nullptr;
  }

  void InvalidateFrames() {
    ClearRepeat();
    pending_ = nullptr;
    slots_ = {};
    scaler_.reset();
    layout_ready_ = false;
    next_submission_ = {};
  }

  void RepeatIfDue() {
    const auto& deadline = repeat_cadence_.deadline();
    const auto now = Clock::now();
    if (!deadline || now < *deadline || pending_ || ReadingBack()) return;
    {
      std::lock_guard lock(signal_->mutex);
      if (signal_->stopping || signal_->frame_arrived || resolution_update_) return;
    }
    // The custom source stamps each submission. The owned I420 pixels can be reused.
    source_->OnCapturedFrame(last_frame_);
    repeat_cadence_.RepeatedAt(Clock::now());
    diagnostics_.Repeated();
  }

  void DrainCapture() {
    for (int i = 0; i < kCaptureBuffers; ++i) {
      auto frame = pool_.TryGetNextFrame();
      if (!frame) return;
      const auto size = frame.ContentSize();
      if (size.Width < 2 || size.Height < 2) {
        InvalidateFrames();
        continue;
      }
      if (size.Width != size_.Width || size.Height != size_.Height) {
        frame.Close();
        InvalidateFrames();
        pool_.Recreate(direct_device_, kCaptureFormat, kCaptureBuffers, size);
        size_ = size;
        return;
      }
      diagnostics_.Captured(static_cast<bool>(pending_));
      pending_ = std::move(frame);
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
        diagnostics_.LogCpuFallback();
      }
    }

    std::array<StagingSlot, 2> slots;
    for (auto& slot : slots) AllocateReadback(slot, scaler ? output : input);
    const auto pixels = static_cast<size_t>(output.width) * output.height;
    i420_.reserve(pixels * 3 / 2);
    cpu_scaler_.Configure(output, scaling && !scaler);
    slots_ = std::move(slots);
    scaler_ = std::move(scaler);
    input_ = input;
    output_ = output;
    layout_ready_ = true;
    ClearRepeat();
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
        diagnostics_.LogCpuFallback();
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
        diagnostics_.Skipped();
        continue;
      }

      const auto ready = Clock::now();
      auto conversion_start = ready;
      try {
        const auto size = slot->size;
        const auto* data = static_cast<const uint8_t*>(pixels.pData);
        size_t stride = pixels.RowPitch;
        if (size.width != output_.width || size.height != output_.height) {
          data = cpu_scaler_.Scale(data, stride, size, output_);
          stride = static_cast<size_t>(output_.width) * sizeof(uint32_t);
          conversion_start = Clock::now();
        }
        ToI420(data, stride, output_.width, output_.height, i420_);
      } catch (...) {
        context_->Unmap(slot->texture.get(), 0);
        throw;
      }
      context_->Unmap(slot->texture.get(), 0);
      const auto converted = Clock::now();
      last_frame_ = RTCVideoFrame::Create(
          output_.width, output_.height, i420_.data(), static_cast<int>(i420_.size()));
      source_->OnCapturedFrame(last_frame_);
      repeat_cadence_.FreshFrameAt(Clock::now());
      delivered_sequence_ = sequence;
      diagnostics_.Delivered(ready - slot->submitted, conversion_start - ready,
                             converted - conversion_start);
    }
  }

  scoped_refptr<RTCVideoSource> source_;
  int resolution_;
  CaptureDiagnostics diagnostics_;
  const std::chrono::microseconds frame_interval_;
  FrameRepeatCadence repeat_cadence_;
  GraphicsCaptureItem item_{nullptr};
  winrt::Windows::Graphics::SizeInt32 size_;
  com_ptr<ID3D11Device> device_;
  com_ptr<ID3D11DeviceContext> context_;
  IDirect3DDevice direct_device_{nullptr};
  Direct3D11CaptureFramePool pool_{nullptr};
  GraphicsCaptureSession session_{nullptr};
  Direct3D11CaptureFramePool::FrameArrived_revoker arrival_;
  GraphicsCaptureItem::Closed_revoker closed_;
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
  BgraScaler cpu_scaler_;
  std::vector<uint8_t> i420_;
  scoped_refptr<RTCVideoFrame> last_frame_;
  Clock::time_point next_submission_{};
  uint64_t sequence_ = 0;
  uint64_t delivered_sequence_ = 0;
};

CaptureFrames::CaptureFrames(scoped_refptr<RTCVideoSource> source, HMONITOR monitor,
                             int resolution, int frame_rate, bool diagnostics) {
  const auto interop = get_activation_factory<GraphicsCaptureItem, IGraphicsCaptureItemInterop>();
  GraphicsCaptureItem item{nullptr};
  check_hresult(interop->CreateForMonitor(monitor, guid_of<GraphicsCaptureItem>(), put_abi(item)));
  impl_ = std::make_unique<Impl>(std::move(source), item, resolution, frame_rate, diagnostics);
}

CaptureFrames::~CaptureFrames() = default;

bool CaptureFrames::IsSupported() {
  try {
    return GraphicsCaptureSession::IsSupported();
  } catch (...) {
    return false;
  }
}

bool CaptureFrames::BeginResolutionUpdate(int resolution) {
  return impl_->BeginResolutionUpdate(resolution);
}

std::optional<bool> CaptureFrames::PollResolutionUpdate() {
  return impl_->PollResolutionUpdate();
}
}  // namespace aedux
