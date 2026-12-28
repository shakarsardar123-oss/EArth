import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'tv_control_tool.dart';

class _Msg {
  _Msg(this.topic, this.body);
  final String topic;
  final String body;
}

class _Mqtt {
  _Mqtt(this._s) {
    _s.listen(_onData, onDone: _msgs.close, onError: (_) => _msgs.close());
  }
  final SecureSocket _s;
  final _buf = <int>[];
  final _msgs = StreamController<_Msg>.broadcast();
  final _ack = Completer<int>();

  List<int> _str(String v) {
    final b = utf8.encode(v);
    return [b.length >> 8, b.length & 255, ...b];
  }

  void _packet(int head, List<int> body) {
    final len = <int>[];
    var n = body.length;
    do {
      len.add(n % 128 | (n > 127 ? 128 : 0));
      n ~/= 128;
    } while (n > 0);
    _s.add([head, ...len, ...body]);
  }

  void _onData(List<int> data) {
    _buf.addAll(data);
    while (_buf.length >= 2) {
      var len = 0, mul = 1, i = 1;
      while (true) {
        if (i >= _buf.length) return;
        final b = _buf[i++];
        len += (b & 127) * mul;
        mul *= 128;
        if (b < 128) break;
      }
      if (_buf.length < i + len) return;
      final type = _buf[0] >> 4;
      final qos = (_buf[0] >> 1) & 3;
      final body = _buf.sublist(i, i + len);
      _buf.removeRange(0, i + len);
      if (type == 2 && !_ack.isCompleted) _ack.complete(body[1]);
      if (type == 3) {
        final t = (body[0] << 8) | body[1];
        final start = 2 + t + (qos > 0 ? 2 : 0);
        _msgs.add(_Msg(utf8.decode(body.sublist(2, 2 + t)),
            utf8.decode(body.sublist(start), allowMalformed: true)));
      }
    }
  }

  Future<int> connect(String id, String user, String pass) {
    _packet(0x10, [..._str('MQTT'), 4, 0xC2, 0, 60,
      ..._str(id), ..._str(user), ..._str(pass)]);
    return _ack.future.timeout(const Duration(seconds: 8));
  }

  void subscribe(String topic) =>
      _packet(0x82, [0, 1, ..._str(topic), 0]);

  void publish(String topic, String body) =>
      _packet(0x30, [..._str(topic), ...utf8.encode(body)]);

  Future<_Msg> next(String suffix) => _msgs.stream
      .firstWhere((m) => m.topic.endsWith(suffix))
      .timeout(const Duration(seconds: 10));

  Future<void> close() async {
    await _s.flush();
    _s.destroy();
  }
}

class VidaaDriver implements TvDriver {
  VidaaDriver(this._store);
  final TvStore _store;

  @override
  String get type => 'vidaa';

  static const _keys = {
    'power': 'KEY_POWER', 'volume_up': 'KEY_VOLUMEUP',
    'volume_down': 'KEY_VOLUMEDOWN', 'mute': 'KEY_MUTE',
    'up': 'KEY_UP', 'down': 'KEY_DOWN', 'left': 'KEY_LEFT',
    'right': 'KEY_RIGHT', 'ok': 'KEY_OK', 'back': 'KEY_BACK',
    'home': 'KEY_HOME',
  };

  String _md5(String v) =>
      md5.convert(utf8.encode(v)).toString().toUpperCase();

  Future<int> _protocol(String ip) async {
    final http = HttpClient()..connectionTimeout = const Duration(seconds: 3);
    for (final port in [18400, 38400]) {
      try {
        final req = await http.getUrl(Uri.parse(
            'http://$ip:$port/MediaServer/rendererdevicedesc.xml'));
        final xml = await (await req.close()).transform(utf8.decoder).join();
        final m = RegExp(r'transport_protocol=(\d+)').firstMatch(xml);
        if (m != null) return int.parse(m[1]!);
      } catch (_) {}
    }
    return 3290;
  }

  Future<_Mqtt> _open(String ip, String id, String user, String pass) async {
    const s = FlutterSecureStorage();
    final cert = await s.read(key: 'vidaa_cert');
    final key = await s.read(key: 'vidaa_key');
    if (cert == null || key == null) throw Exception('بڕوانامە نییە');
    final ctx = SecurityContext()
      ..useCertificateChainBytes(utf8.encode(cert))
      ..usePrivateKeyBytes(utf8.encode(key));
    final socket = await SecureSocket.connect(ip, 36669,
        context: ctx,
        onBadCertificate: (_) => true,
        timeout: const Duration(seconds: 5));
    final mqtt = _Mqtt(socket);
    final code = await mqtt.connect(id, user, pass);
    if (code != 0) {
      socket.destroy();
      throw Exception('تیڤییەکە ڕەتی کردەوە ($code)');
    }
    mqtt.subscribe('/remoteapp/mobile/$id/#');
    return mqtt;
  }

  /// askPin پەنجەرەی نووسینی کۆدی سەر شاشەکە دەکاتەوە
  Future<void> pair(String ip, Future<String?> Function() askPin) async {
    final r = Random.secure();
    final uuid = [
      '02',
      for (var i = 0; i < 5; i++)
        r.nextInt(256).toRadixString(16).padLeft(2, '0')
    ].join(':').toUpperCase();
    final pv = await _protocol(ip);
    final t = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final race =
        _md5('38D65DC30F45109A369A86FCE866A85B\$$uuid').substring(0, 6);
    final id = '$uuid\$his\$${race}_vidaacommon_001';
    final user = 'his\$${pv < 3000 ? t : t ^ 0x569814772b03a968}';
    final suffix = pv >= 3290 ? r'h!i@s#$v%i^d&a*a' : r'h*i&s%e!r^v0i1c9';
    final digits = '$t'.split('').map(int.parse).reduce((a, b) => a + b);
    final value = _md5('his${digits % 10}$suffix').substring(0, 6);

    final mqtt = await _open(ip, id, user, _md5('$t\$$value'));
    try {
      final ui = '/remoteapp/tv/ui_service/$id/actions';
      mqtt.publish('$ui/vidaa_app_connect', jsonEncode(
          {'app_version': 2, 'connect_result': 0, 'device_type': 'Mobile App'}));
      final pin = int.tryParse((await askPin())?.trim() ?? '');
      if (pin == null) throw Exception('کۆد نەنووسرا');
      final answer = mqtt.next('/data/authenticationcode');
      mqtt.publish('$ui/authenticationcode', jsonEncode({'authNum': pin}));
      final result = jsonDecode((await answer).body)['result'];
      if (result != null && result != 1) throw Exception('کۆدەکە هەڵەیە');
      final token = mqtt.next('/tokenissuance');
      mqtt.publish('/remoteapp/tv/platform_service/$id/data/gettoken',
          jsonEncode({'refreshtoken': ''}));
      mqtt.publish('$ui/authenticationcodeclose', '');
      final data = jsonDecode((await token).body);
      await _store.save({
        'type': type, 'ip': ip, 'id': id, 'user': user,
        'access': data['accesstoken'], 'refresh': data['refreshtoken'],
        'time': t,
      });
    } finally {
      await mqtt.close();
    }
  }

  @override
  Future<void> send(Map<String, dynamic> d, String command) async {
    final key = _keys[command];
    if (key == null) throw Exception('فەرمانی نەناسراو');
    final ip = d['ip'] as String;
    final id = d['id'] as String;
    final user = d['user'] as String;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    if (now - (d['time'] as int) > 6 * 86400) {
      final m = await _open(ip, id, user, d['refresh'] as String);
      try {
        final token = m.next('/tokenissuance');
        m.publish('/remoteapp/tv/platform_service/$id/data/gettoken',
            jsonEncode({'refreshtoken': d['refresh']}));
        final data = jsonDecode((await token).body);
        d = {...d, 'access': data['accesstoken'],
          'refresh': data['refreshtoken'], 'time': now};
        await _store.save(d);
      } finally {
        await m.close();
      }
    }

    final mqtt = await _open(ip, id, user, d['access'] as String);
    try {
      mqtt.publish('/remoteapp/tv/remote_service/$id/actions/sendkey', key);
    } finally {
      await mqtt.close();
    }
  }
}
