// Copyright (c) Microsoft Corporation

#include "DriverContexts.h"

using namespace std;
using namespace Microsoft::IndirectDisp;

namespace {
constexpr GUID kMonitorContainer = {
    0x23cedd41, 0x74ea, 0x4be3, {0x8e, 0x52, 0x27, 0x44, 0x99, 0xc4, 0xec, 0x10}};
}

#pragma region IndirectDeviceContext

IndirectDeviceContext::IndirectDeviceContext(_In_ WDFDEVICE WdfDevice) :
    m_WdfDevice(WdfDevice)
{
    m_Adapter = {};
}

IndirectDeviceContext::~IndirectDeviceContext()
{
}

void IndirectDeviceContext::InitAdapter()
{
    // ==============================
    // TODO: Update the below diagnostic information in accordance with the target hardware. The strings and version
    // numbers are used for telemetry and may be displayed to the user in some situations.
    //
    // This is also where static per-adapter capabilities are determined.
    // ==============================

    IDDCX_ADAPTER_CAPS AdapterCaps = {};
    AdapterCaps.Size = sizeof(AdapterCaps);

    // Declare basic feature support for the adapter (required)
    AdapterCaps.MaxMonitorsSupported = 1;
    AdapterCaps.EndPointDiagnostics.Size = sizeof(AdapterCaps.EndPointDiagnostics);
    AdapterCaps.EndPointDiagnostics.GammaSupport = IDDCX_FEATURE_IMPLEMENTATION_NONE;
    AdapterCaps.EndPointDiagnostics.TransmissionType = IDDCX_TRANSMISSION_TYPE_WIRED_OTHER;

    // Declare your device strings for telemetry (required)
    AdapterCaps.EndPointDiagnostics.pEndPointFriendlyName = L"Aedux Virtual Display";
    AdapterCaps.EndPointDiagnostics.pEndPointManufacturerName = L"Aedux";
    AdapterCaps.EndPointDiagnostics.pEndPointModelName = L"Aedux virtual monitor";

    // Declare your hardware and firmware versions (required)
    IDDCX_ENDPOINT_VERSION Version = {};
    Version.Size = sizeof(Version);
    Version.MajorVer = 1;
    AdapterCaps.EndPointDiagnostics.pFirmwareVersion = &Version;
    AdapterCaps.EndPointDiagnostics.pHardwareVersion = &Version;

    // Initialize a WDF context that can store a pointer to the device context object
    WDF_OBJECT_ATTRIBUTES Attr;
    WDF_OBJECT_ATTRIBUTES_INIT_CONTEXT_TYPE(&Attr, IndirectDeviceContextWrapper);

    IDARG_IN_ADAPTER_INIT AdapterInit = {};
    AdapterInit.WdfDevice = m_WdfDevice;
    AdapterInit.pCaps = &AdapterCaps;
    AdapterInit.ObjectAttributes = &Attr;

    // Start the initialization of the adapter, which will trigger the AdapterFinishInit callback later
    IDARG_OUT_ADAPTER_INIT AdapterInitOut;
    NTSTATUS Status = IddCxAdapterInitAsync(&AdapterInit, &AdapterInitOut);

    if (NT_SUCCESS(Status))
    {
        // Store a reference to the WDF adapter handle
        m_Adapter = AdapterInitOut.AdapterObject;

        // Store the device context object into the WDF object context
        auto* pContext = WdfObjectGet_IndirectDeviceContextWrapper(AdapterInitOut.AdapterObject);
        pContext->pContext = this;
    }
}

void IndirectDeviceContext::FinishInit()
{
    std::lock_guard<std::mutex> guard(m_sessionMutex);
    m_adapterReady = true;
}

NTSTATUS IndirectDeviceContext::Attach(WDFFILEOBJECT owner, AeduxFrameSize size)
{
    std::lock_guard<std::mutex> guard(m_sessionMutex);
    if (owner == nullptr || !m_adapterReady)
    {
        return STATUS_DEVICE_NOT_READY;
    }
    if (m_owner != nullptr)
    {
        return m_owner == owner ? STATUS_SUCCESS : STATUS_DEVICE_BUSY;
    }
    if (m_monitor != nullptr)
    {
        const auto status = IddCxMonitorDeparture(m_monitor);
        if (!NT_SUCCESS(status))
        {
            return status;
        }
        m_monitor = nullptr;
    }

    WDF_OBJECT_ATTRIBUTES attributes;
    WDF_OBJECT_ATTRIBUTES_INIT_CONTEXT_TYPE(&attributes, IndirectMonitorContextWrapper);
    attributes.EvtCleanupCallback = [](WDFOBJECT object)
    {
        WdfObjectGet_IndirectMonitorContextWrapper(object)->Cleanup();
    };
    IDDCX_MONITOR_INFO info = {};
    info.Size = sizeof(info);
    info.MonitorType = DISPLAYCONFIG_OUTPUT_TECHNOLOGY_INDIRECT_VIRTUAL;
    info.MonitorDescription.Size = sizeof(info.MonitorDescription);
    info.MonitorDescription.Type = IDDCX_MONITOR_DESCRIPTION_TYPE_EDID;
    info.MonitorContainerId = kMonitorContainer;

    IDARG_IN_MONITORCREATE request = {&attributes, &info};
    IDARG_OUT_MONITORCREATE result = {};
    const auto created = IddCxMonitorCreate(m_Adapter, &request, &result);
    if (!NT_SUCCESS(created))
    {
        return created;
    }

    auto* context = WdfObjectGet_IndirectMonitorContextWrapper(result.MonitorObject);
    context->size = size;
    context->pContext = new IndirectMonitorContext(result.MonitorObject);
    IDARG_OUT_MONITORARRIVAL arrival = {};
    const auto status = IddCxMonitorArrival(result.MonitorObject, &arrival);
    if (NT_SUCCESS(status))
    {
        m_monitor = result.MonitorObject;
        m_owner = owner;
    }
    else
    {
        WdfObjectDelete(result.MonitorObject);
    }
    return status;
}

void IndirectDeviceContext::Release(WDFFILEOBJECT owner)
{
    std::lock_guard<std::mutex> guard(m_sessionMutex);
    if (m_owner == owner && m_monitor != nullptr)
    {
        m_owner = nullptr;
        if (NT_SUCCESS(IddCxMonitorDeparture(m_monitor)))
        {
            m_monitor = nullptr;
        }
    }
}

IndirectMonitorContext::IndirectMonitorContext(_In_ IDDCX_MONITOR Monitor) :
    m_Monitor(Monitor)
{
}

IndirectMonitorContext::~IndirectMonitorContext()
{
    m_ProcessingThread.reset();
}

void IndirectMonitorContext::AssignSwapChain(IDDCX_SWAPCHAIN SwapChain, LUID RenderAdapter, HANDLE NewFrameEvent)
{
    m_ProcessingThread.reset();

    auto Device = make_shared<Direct3DDevice>(RenderAdapter);
    if (FAILED(Device->Init()))
    {
        // It's important to delete the swap-chain if D3D initialization fails, so that the OS knows to generate a new
        // swap-chain and try again.
        WdfObjectDelete(SwapChain);
    }
    else
    {
        // Create a new swap-chain processing thread
        m_ProcessingThread.reset(new SwapChainProcessor(SwapChain, Device, NewFrameEvent));
    }
}

void IndirectMonitorContext::UnassignSwapChain()
{
    // Stop processing the last swap-chain
    m_ProcessingThread.reset();
}

#pragma endregion
