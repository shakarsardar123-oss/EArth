import 'dart:convert';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import '../../core/tools/device/device_discovery.dart';
import '../../core/tools/device/tv_control_tool.dart';
import '../../core/tools/device/vidaa_driver.dart';

class TvPairScreen extends StatefulWidget {
  const TvPairScreen({super.key});
  @override
  State<TvPairScreen> createState() => _TvPairScreenState();
}

class _TvPairScreenState extends State<TvPairScreen> {
  String _status = '';
  bool _busy = false;

  Future<void> _pick(String name) async {
    final r = await FilePicker.platform.pickFiles(withData: true);
    final bytes = r?.files.single.bytes;
    if (bytes == null) return;
    await const FlutterSecureStorage()
        .write(key: name, value: utf8.decode(bytes));
    if (mounted) setState(() => _status = 'هەڵگیرا: $name');
  }

  Future<void> _pair() async {
    setState(() {
      _busy = true;
      _status = 'دەگەڕێم...';
    });
    try {
      final tv = (await discoverDevices())
          .where((d) => d.type == 'vidaa')
          .firstOrNull;
      if (tv == null) throw Exception('تیڤی نەدۆزرایەوە');
      await VidaaDriver(TvStore()).pair(tv.ip, () async {
        if (!mounted) return null;
        return askPin(context);
      });
      _status = 'پەیوەست بوو';
    } catch (e) {
      _status = '$e';
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('پەیوەستکردنی تیڤی')),
        body: Column(children: [
          TextButton(
              onPressed: () => _pick('vidaa_cert'),
              child: const Text('١. بڕوانامە (.pem)')),
          TextButton(
              onPressed: () => _pick('vidaa_key'),
              child: const Text('٢. کلیل (.key)')),
          FilledButton(
              onPressed: _busy ? null : _pair,
              child: const Text('٣. پەیوەستکردن')),
          Padding(padding: const EdgeInsets.all(16), child: Text(_status)),
        ]),
      );
}
