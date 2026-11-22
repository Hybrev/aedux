import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show StringCharacters;

const _channel = MethodChannel('aedux/device_info');
const _fallbackName = 'Android phone';
const _maxNameLength = 80;

Future<String> readReceiverDeviceName() async {
  final String? name;
  try {
    name = await _channel.invokeMethod<String>('deviceName');
  } on PlatformException {
    return _fallbackName;
  } on MissingPluginException {
    return _fallbackName;
  }

  final trimmed = name?.trim() ?? '';
  if (trimmed.isEmpty) return _fallbackName;
  if (trimmed.length <= _maxNameLength) return trimmed;

  final prefix = StringBuffer();
  for (final character in trimmed.characters) {
    if (prefix.length + character.length > _maxNameLength) break;
    prefix.write(character);
  }
  final shortened = prefix.toString().trimRight();
  return shortened.isEmpty ? _fallbackName : shortened;
}
