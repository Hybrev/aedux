#import "UsbAdapters.h"

#import <IOKit/IOBSD.h>
#import <IOKit/IOKitLib.h>
#include <arpa/inet.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <net/if_dl.h>
#include <net/if_types.h>

static NSString *UsbHardwarePath(const char *name) {
  io_service_t service = IOServiceGetMatchingService(
      kIOMainPortDefault, IOBSDNameMatching(kIOMainPortDefault, 0, name));
  while (service != IO_OBJECT_NULL) {
    if (IOObjectConformsTo(service, "IOUSBHostDevice") ||
        IOObjectConformsTo(service, "IOUSBDevice")) {
      io_string_t path;
      kern_return_t status = IORegistryEntryGetPath(service, kIOServicePlane, path);
      IOObjectRelease(service);
      return status == KERN_SUCCESS ? [NSString stringWithUTF8String:path] : nil;
    }
    io_registry_entry_t parent = IO_OBJECT_NULL;
    IORegistryEntryGetParentEntry(service, kIOServicePlane, &parent);
    IOObjectRelease(service);
    service = parent;
  }
  return nil;
}

static BOOL IsTetherAddress(struct in_addr address) {
  uint32_t ip = ntohl(address.s_addr);
  return (ip & 0xff000000) == 0x0a000000 ||
         (ip & 0xfff00000) == 0xac100000 ||
         (ip & 0xffff0000) == 0xc0a80000 ||
         (ip & 0xffff0000) == 0xa9fe0000;
}

NSArray<NSDictionary *> *AeduxUsbAdapters(void) {
  struct ifaddrs *interfaces = NULL;
  if (getifaddrs(&interfaces) != 0) return @[];
  NSMutableSet *ethernet = [NSMutableSet set];
  for (struct ifaddrs *item = interfaces; item != NULL; item = item->ifa_next) {
    if (item->ifa_addr != NULL && item->ifa_addr->sa_family == AF_LINK &&
        ((struct sockaddr_dl *)item->ifa_addr)->sdl_type == IFT_ETHER) {
      NSString *name = @(item->ifa_name);
      if (name != nil) [ethernet addObject:name];
    }
  }
  NSMutableArray *adapters = [NSMutableArray array];
  for (struct ifaddrs *item = interfaces; item != NULL; item = item->ifa_next) {
    if (item->ifa_addr == NULL || item->ifa_addr->sa_family != AF_INET ||
        (item->ifa_flags & (IFF_UP | IFF_RUNNING)) != (IFF_UP | IFF_RUNNING)) continue;
    NSString *name = @(item->ifa_name);
    if (![ethernet containsObject:name]) continue;
    struct in_addr address = ((struct sockaddr_in *)item->ifa_addr)->sin_addr;
    if (!IsTetherAddress(address)) continue;
    NSString *path = UsbHardwarePath(item->ifa_name);
    unsigned int index = if_nametoindex(item->ifa_name);
    char ip[INET_ADDRSTRLEN];
    if (path == nil || index == 0 || inet_ntop(AF_INET, &address, ip, sizeof(ip)) == NULL) continue;
    NSString *addressString = @(ip);
    if (addressString == nil) continue;
    [adapters addObject:@{
      @"id": [NSString stringWithFormat:@"%@#%@", path, name],
      @"name": [NSString stringWithFormat:@"USB network (%@)", name],
      @"address": addressString,
      @"index": @(index),
    }];
    [ethernet removeObject:name];
  }
  freeifaddrs(interfaces);
  return adapters;
}
