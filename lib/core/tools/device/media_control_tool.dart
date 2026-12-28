import 'package:flutter/services.dart';
import '../tool.dart';
import '../tool_definition.dart';
import '../tool_arguments.dart';
import '../tool_result.dart';

class MediaControlTool extends Tool {
  static const _channel = MethodChannel('texo/media');
  static const _commands = [
    'volume_up', 'volume_down', 'play', 'pause', 'next', 'previous',
  ];

  @override
  ToolDefinition get definition => const ToolDefinition(
        name: 'media_control',
        description: 'Control phone media and volume, including a car '
            'connected by Bluetooth. کۆنتڕۆڵی دەنگ و گۆرانی، وەک لە سەیارە.',
        category: 'device',
        parameters: [
          ToolArgumentDef(
            name: 'command',
            type: 'string',
            description: 'Media command',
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
      await _channel.invokeMethod(command);
      return ToolResult.success({'sent': command});
    } catch (e) {
      return ToolResult.failure('هەڵەی میدیا: $e', errorCode: 'internalError');
    }
  }
}
