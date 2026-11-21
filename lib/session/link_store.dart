import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:basic_utils/basic_utils.dart';
import 'package:path_provider/path_provider.dart';

import 'link_protocol.dart';

class LocalStore {
  LocalStore(this.directory);

  final Directory directory;

  static Future<LocalStore> open() async {
    final appDirectory = await getApplicationSupportDirectory();
    final directory = Directory(
      '${appDirectory.path}${Platform.pathSeparator}local-link',
    );
    await directory.create(recursive: true);
    return LocalStore(directory);
  }

  File _file(String name) =>
      File('${directory.path}${Platform.pathSeparator}$name.json');

  Future<Json> read(String name) async {
    final file = _file(name);
    if (!await file.exists()) return {};
    return jsonDecode(await file.readAsString()) as Json;
  }

  Future<void> write(String name, Json json) async {
    final file = _file(name);
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsString(jsonEncode(json), flush: true);
    await temporary.rename(file.path);
  }
}

class HostIdentity {
  HostIdentity._(this.pin, this.context);

  final String pin;
  final SecurityContext context;

  static Future<HostIdentity> load(LocalStore store) async {
    var data = await store.read('identity');
    if (data.isEmpty) {
      data = await Isolate.run(() {
        final keys = CryptoUtils.generateRSAKeyPair(keySize: 2048);
        final privateKey = keys.privateKey as RSAPrivateKey;
        final csr = X509Utils.generateRsaCsrPem(
          {'CN': 'Aedux local host'},
          privateKey,
          keys.publicKey as RSAPublicKey,
        );
        return {
          'key': CryptoUtils.encodeRSAPrivateKeyToPem(privateKey),
          'certificate': X509Utils.generateSelfSignedCertificate(
            privateKey,
            csr,
            3650,
          ),
        };
      });
      await store.write('identity', data);
    }

    final certificate = field(data, 'certificate', maxLength: 8192);
    final key = field(data, 'key', maxLength: 8192);
    final der = base64.decode(
      certificate.replaceAll(RegExp(r'-----[^-]+-----|\s+'), ''),
    );
    return HostIdentity._(
      digest(der),
      SecurityContext()
        ..minimumTlsProtocolVersion = TlsProtocolVersion.tls1_2
        ..useCertificateChainBytes(utf8.encode(certificate))
        ..usePrivateKeyBytes(utf8.encode(key)),
    );
  }
}
