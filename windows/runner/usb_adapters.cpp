#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <iphlpapi.h>
#include <ipifcons.h>
#include <cfgmgr32.h>
#include <setupapi.h>

#include <cwctype>
#include <set>
#include <string>
#include <vector>

#include "usb_adapters.h"
#include "utils.h"

namespace {
constexpr GUID kNetworkClass = {0x4d36e972, 0xe325, 0x11ce,
                                {0xbf, 0xc1, 0x08, 0x00, 0x2b, 0xe1, 0x03, 0x18}};

bool HasUsbParent(DEVINST device) {
  do {
    wchar_t id[MAX_DEVICE_ID_LEN]{};
    if (CM_Get_Device_IDW(device, id, MAX_DEVICE_ID_LEN, 0) == CR_SUCCESS &&
        _wcsnicmp(id, L"USB\\", 4) == 0) return true;
  } while (CM_Get_Parent(&device, device, 0) == CR_SUCCESS);
  return false;
}

std::set<std::wstring> UsbAdapterIds() {
  const auto devices = SetupDiGetClassDevsW(&kNetworkClass, nullptr, nullptr, DIGCF_PRESENT);
  std::set<std::wstring> result;
  if (devices == INVALID_HANDLE_VALUE) return result;
  for (DWORD i = 0;; ++i) {
    SP_DEVINFO_DATA info{};
    info.cbSize = sizeof(info);
    if (!SetupDiEnumDeviceInfo(devices, i, &info)) break;
    if (!HasUsbParent(info.DevInst)) continue;
    const auto key = SetupDiOpenDevRegKey(
        devices, &info, DICS_FLAG_GLOBAL, 0, DIREG_DRV, KEY_READ);
    if (key == INVALID_HANDLE_VALUE) continue;
    wchar_t id[128]{};
    DWORD length = sizeof(id);
    if (RegGetValueW(key, nullptr, L"NetCfgInstanceId", RRF_RT_REG_SZ,
                     nullptr, id, &length) == ERROR_SUCCESS) {
      std::wstring guid(id);
      for (auto& character : guid) character = static_cast<wchar_t>(std::towlower(character));
      result.insert(std::move(guid));
    }
    RegCloseKey(key);
  }
  SetupDiDestroyDeviceInfoList(devices);
  return result;
}

bool UsesStrongHostRouting() {
  PMIB_IPINTERFACE_TABLE table = nullptr;
  if (GetIpInterfaceTable(AF_INET, &table) != NO_ERROR) return false;
  bool strong = true;
  for (ULONG i = 0; i < table->NumEntries; ++i) {
    const auto& entry = table->Table[i];
    if (entry.WeakHostReceive || entry.WeakHostSend) {
      strong = false;
      break;
    }
  }
  FreeMibTable(table);
  return strong;
}

bool IsTetherAddress(const IN_ADDR& address) {
  const auto ip = ntohl(address.S_un.S_addr);
  return (ip & 0xff000000) == 0x0a000000 ||
         (ip & 0xfff00000) == 0xac100000 ||
         (ip & 0xffff0000) == 0xc0a80000 ||
         (ip & 0xffff0000) == 0xa9fe0000;
}
}  // namespace

flutter::EncodableList UsbAdapters() {
  using Value = flutter::EncodableValue;
  flutter::EncodableList result;
  if (!UsesStrongHostRouting()) return result;
  const auto ids = UsbAdapterIds();
  if (ids.empty()) return result;
  ULONG length = 15000;
  std::vector<unsigned char> buffer(length);
  constexpr ULONG flags = GAA_FLAG_SKIP_ANYCAST | GAA_FLAG_SKIP_MULTICAST |
                          GAA_FLAG_SKIP_DNS_SERVER;
  const auto adapters = [&] {
    return reinterpret_cast<PIP_ADAPTER_ADDRESSES>(buffer.data());
  };
  auto status = GetAdaptersAddresses(AF_INET, flags, nullptr, adapters(), &length);
  if (status == ERROR_BUFFER_OVERFLOW) {
    buffer.resize(length);
    status = GetAdaptersAddresses(AF_INET, flags, nullptr, adapters(), &length);
  }
  if (status != NO_ERROR) return result;
  for (auto adapter = adapters(); adapter; adapter = adapter->Next) {
    if (adapter->IfType != IF_TYPE_ETHERNET_CSMACD ||
        adapter->OperStatus != IfOperStatusUp || !adapter->IfIndex) continue;
    const std::string id(adapter->AdapterName);
    std::wstring guid(id.begin(), id.end());
    for (auto& character : guid) character = static_cast<wchar_t>(std::towlower(character));
    if (ids.find(guid) == ids.end()) continue;
    for (auto entry = adapter->FirstUnicastAddress; entry; entry = entry->Next) {
      if (entry->DadState != IpDadStatePreferred || !entry->Address.lpSockaddr) continue;
      const auto* address = reinterpret_cast<const sockaddr_in*>(entry->Address.lpSockaddr);
      if (address->sin_family != AF_INET || !IsTetherAddress(address->sin_addr)) continue;
      char ip[INET_ADDRSTRLEN]{};
      if (!inet_ntop(AF_INET, &address->sin_addr, ip, sizeof(ip))) continue;
      result.emplace_back(flutter::EncodableMap{
          {Value("id"), Value(id)},
          {Value("name"), Value(Utf8FromUtf16(adapter->FriendlyName))},
          {Value("address"), Value(ip)},
          {Value("index"), Value(static_cast<int32_t>(adapter->IfIndex))},
      });
      break;
    }
  }
  return result;
}
