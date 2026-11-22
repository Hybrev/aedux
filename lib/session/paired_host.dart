import 'package:flutter/widgets.dart' show StringCharacters;

import 'local_link.dart';

class PairedHost {
  PairedHost(this.host, this.name, this.token, {this.alternate, this.nickname});

  static const maxNicknameLength = 80;

  factory PairedHost.fromJson(Json data) {
    final pin = field(data, 'pin');
    final transport = data['transport'] == 'usb'
        ? LinkTransport.usb
        : LinkTransport.lan;
    final alternate = data['alternateAddress'];
    final nickname = data['nickname'];
    return PairedHost(
      HostAddress(field(data, 'address'), pin, transport: transport),
      field(data, 'name'),
      field(data, 'token'),
      nickname: nickname is String && nickname.trim().isNotEmpty
          ? nickname.trim()
          : null,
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
  final String? nickname;

  String get displayName => nickname ?? name;

  HostAddress? addressFor(LinkTransport transport) =>
      host.transport == transport ? host : alternate;

  PairedHost withAddress(HostAddress address, {bool prefer = false}) {
    if (host.transport == address.transport) {
      return PairedHost(
        address,
        name,
        token,
        alternate: alternate,
        nickname: nickname,
      );
    }
    return prefer
        ? PairedHost(address, name, token, alternate: host, nickname: nickname)
        : PairedHost(host, name, token, alternate: address, nickname: nickname);
  }

  PairedHost withNickname(String? value) {
    final trimmed = value?.trim() ?? '';
    if (trimmed.characters.length > maxNicknameLength) {
      throw const LinkException('Use up to $maxNicknameLength characters.');
    }
    return PairedHost(
      host,
      name,
      token,
      alternate: alternate,
      nickname: trimmed.isEmpty ? null : trimmed,
    );
  }

  Json toJson() => {
    'address': host.address,
    'pin': host.pin,
    'name': name,
    'token': token,
    'nickname': ?nickname,
    if (host.transport == LinkTransport.usb) 'transport': 'usb',
    if (alternate case final endpoint?) 'alternateAddress': endpoint.address,
  };
}
