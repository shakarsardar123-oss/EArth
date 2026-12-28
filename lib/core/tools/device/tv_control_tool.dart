import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import '../tool.dart';
import '../tool_definition.dart';
import '../tool_arguments.dart';
import '../tool_result.dart';

/// هەر جۆرە تیڤییەک ئەمە جێبەجێ دەکات
abstract class TvDriver {
  String get type;
  Future<void> send(Map<String, dynamic> device, String command);
}

/// زانیاری پەیوەستبوون یەکجار هەڵدەگرێت
class TvStore {
  static const _key = 'texo_tv';
  final _storage = const FlutterSecureStorage();

  Future<void> save(Map<String, dynamic> d) =>
      _storage.write(key: _key, value: jsonEncode(d));

  Future<Map<String, dynamic>?> load() async {
    final s = await _storage.read(key: _key);
    return s == null ? null : jsonDecode(s) as Map<String, dynamic>;
  }
}

class TvControlTool extends Tool {
  TvControlTool(this._store, this._drivers);
  final TvStore _store;
  final List<TvDriver> _drivers;

  static const _commands = [
    'power', 'volume_up', 'volume_down', 'mute',
    'up', 'down', 'left', 'right', 'ok', 'back', 'home',
  ];

  @override
  ToolDefinition get definition => const ToolDefinition(
        name: 'tv_control',
        description: 'Control the paired TV. کۆنتڕۆڵی تیڤی.',
        category: 'device',
        parameters: [
          ToolArgumentDef(
            name: 'command',
            type: 'string',
            description: 'Remote command',
            isRequired: true,
            enumValues: _commands,
          ),
        ],
      );

  @override
  Future<ToolResult> execute(ToolArguments arguments) async {
    final command = arguments.getString('command');
    if (command == null || !_commands.contains(command)) {
      return ToolResult.failure('فەرمانی نەناسراو', errorCode: 'invalidArguments');
    }
    try {
      final device = await _store.load();
      if (device == null) {
        return ToolResult.failure('هیچ تیڤییەک پەیوەست نەکراوە', errorCode: 'notPaired');
      }
      final driver = _drivers.where((d) => d.type == device['type']).firstOrNull;
      if (driver == null) {
        return ToolResult.failure('ئەم جۆرە تیڤییە پشتگیری نەکراوە', errorCode: 'unsupported');
      }
      await driver.send(device, command);
      return ToolResult.success({'sent': command});
    } catch (e) {
      return ToolResult.failure('هەڵەی تیڤی: $e', errorCode: 'internalError');
    }
  }
}
