import 'local_link.dart';

class PairedHost {
  PairedHost(this.host, this.name, this.token, {this.alternate});

  factory PairedHost.fromJson(Json data) {
    final pin = field(data, 'pin');
    final transport = data['transport'] == 'usb'
        ? LinkTransport.usb
        : LinkTransport.lan;
    final alternate = data['alternateAddress'];
    return PairedHost(
      HostAddress(field(data, 'address'), pin, transport: transport),
      field(data, 'name'),
      field(data, 'token'),
      alternate: alternate is String
          ? HostAddress(
              alternate,
              pin,
              transport: transport == LinkTransport.usb
                  ? LinkTransport.lan
                  : LinkTransport.usb,
            )
          : null,
    );
  }

  final HostAddress host;
  final HostAddress? alternate;
  final String name;
  final String token;

  HostAddress? addressFor(LinkTransport transport) =>
      host.transport == transport ? host : alternate;

  PairedHost withAddress(HostAddress address, {bool prefer = false}) {
    if (host.transport == address.transport) {
      return PairedHost(address, name, token, alternate: alternate);
    }
    return prefer
        ? PairedHost(address, name, token, alternate: host)
        : PairedHost(host, name, token, alternate: address);
  }

  Json toJson() => {
    'address': host.address,
    'pin': host.pin,
    'name': name,
    'token': token,
    if (host.transport == LinkTransport.usb) 'transport': 'usb',
    if (alternate case final endpoint?) 'alternateAddress': endpoint.address,
  };
}
