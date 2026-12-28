import 'dart:io';
import 'package:flutter/material.dart';

class FoundDevice {
  FoundDevice(this.ip, this.type);
  final String ip;
  final String type;
}

const _ports = {36669: 'vidaa', 6466: 'androidtv', 8001: 'samsung'};

Future<List<FoundDevice>> discoverDevices() async {
  final found = <FoundDevice>[];
  final nets = await NetworkInterface.list(type: InternetAddressType.IPv4);
  for (final net in nets.where((n) => n.name.startsWith('wlan'))) {
    final base = net.addresses.first.address.split('.').take(3).join('.');
    for (final port in _ports.entries) {
      for (var start = 1; start < 255; start += 50) {
        await Future.wait([
          for (var i = start; i < start + 50 && i < 255; i++)
            Socket.connect('$base.$i', port.key,
                    timeout: const Duration(seconds: 1))
                .then((s) {
              found.add(FoundDevice('$base.$i', port.value));
              s.destroy();
            }).catchError((_) {}),
        ]);
      }
    }
  }
  return found;
}

Future<String?> askPin(BuildContext context) {
  var pin = '';
  return showDialog<String>(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('کۆدی سەر شاشەکە بنووسە'),
      content: TextField(
        autofocus: true,
        keyboardType: TextInputType.number,
        onChanged: (v) => pin = v,
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('پاشگەزبوونەوە')),
        TextButton(
            onPressed: () => Navigator.pop(c, pin),
            child: const Text('پەیوەستکردن')),
      ],
    ),
  );
}
