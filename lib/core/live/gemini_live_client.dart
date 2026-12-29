import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../ai/gemini_key_pool.dart';

/// A function the model asks the app to run.
class LiveToolCall {
  const LiveToolCall(this.id, this.name, this.args);
  final String id;
  final String name;
  final Map<String, dynamic> args;
}

/// Gemini Live (BidiGenerateContent) over WebSocket: audio in, audio out.
class GeminiLiveClient {
  GeminiLiveClient({
    required this.apiKey,
    required this.systemInstruction,
    this.functions = const <Map<String, dynamic>>[],
    this.language = 'ckb',
  });

  /// BCP-47 hint for what the user speaks.
  final String language;

  final String apiKey;
  final String systemInstruction;
  final List<Map<String, dynamic>> functions;

  static const List<String> _models = <String>[
    'models/gemini-3.8-live',
    'models/gemini-2.5-flash-native-audio-preview-12-2025',
  ];

  WebSocket? _ws;
  StreamSubscription<dynamic>? _sub;

  final StreamController<Uint8List> _audio = StreamController<Uint8List>.broadcast();
  final StreamController<void> _turnDone = StreamController<void>.broadcast();
  final StreamController<void> _interrupted = StreamController<void>.broadcast();
  final StreamController<String> _heard = StreamController<String>.broadcast();
  final StreamController<String> _said = StreamController<String>.broadcast();
  final StreamController<LiveToolCall> _tools = StreamController<LiveToolCall>.broadcast();
  final StreamController<void> _lost = StreamController<void>.broadcast();

  /// PCM 16-bit mono, 24 kHz chunks of the spoken reply.
  Stream<Uint8List> get audioChunks => _audio.stream;
  Stream<void> get turnComplete => _turnDone.stream;
  Stream<void> get interrupted => _interrupted.stream;
  Stream<String> get heard => _heard.stream;
  Stream<String> get said => _said.stream;
  Stream<LiveToolCall> get toolCalls => _tools.stream;

  /// Fires if the server drops an established session.
  Stream<void> get lost => _lost.stream;

  Future<void> connect() async {
    final GeminiKeyManager keys = GeminiKeyManager.instance;
    await keys.prepare(apiKey);
    Object? lastError;
    for (final String model in _models) {
      final int tries = keys.keyCount < 2 ? 1 : keys.keyCount;
      for (int i = 0; i < tries; i++) {
        final String key = keys.pick(model, apiKey);
        try {
          try {
            await _open(key, model, language);
          } on TimeoutException {
            rethrow;
          } catch (_) {
            // Some models refuse the language hint: connect without it.
            _drop();
            await _open(key, model, null);
          }
          return;
        } catch (e) {
          lastError = e;
          _drop();
          if (keys.keyCount < 2 || !keys.handleLiveFailure(key, model, e.toString())) break;
        }
      }
    }
    throw lastError ?? StateError('Live connect failed');
  }

  Future<void> _open(String key, String model, String? hint) async {
    final WebSocket ws = await WebSocket.connect(
      'wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent?key=$key',
    ).timeout(const Duration(seconds: 8));
    _ws = ws;
    final Completer<void> setup = Completer<void>();
    _sub = ws.listen(
      (dynamic raw) => _onMessage(raw, setup),
      onError: (Object e) {
        if (!setup.isCompleted) setup.completeError(e);
      },
      onDone: () {
        if (!setup.isCompleted) {
          setup.completeError(WebSocketException('closed ${ws.closeCode} ${ws.closeReason ?? ''}'));
        } else if (identical(_ws, ws)) {
          _ws = null;
          _lost.add(null);
        }
      },
    );
    _send(<String, dynamic>{
      'setup': <String, dynamic>{
        'model': model,
        'generationConfig': <String, dynamic>{
          'responseModalities': <String>['AUDIO'],
          'speechConfig': <String, dynamic>{
            'voiceConfig': <String, dynamic>{
              'prebuiltVoiceConfig': <String, dynamic>{'voiceName': 'Orus'},
            },
          },
        },
        'systemInstruction': <String, dynamic>{
          'parts': <Map<String, String>>[
            <String, String>{'text': systemInstruction},
          ],
        },
        'tools': <Map<String, dynamic>>[
          <String, dynamic>{'googleSearch': <String, dynamic>{}},
          if (functions.isNotEmpty) <String, dynamic>{'functionDeclarations': functions},
        ],
        'inputAudioTranscription': <String, dynamic>{
          if (hint != null) 'languageCodes': <String>[hint],
        },
        'outputAudioTranscription': <String, dynamic>{},
      },
    });
    await setup.future.timeout(const Duration(seconds: 8));
  }

  void _send(Map<String, dynamic> message) => _ws?.add(jsonEncode(message));

  /// One chunk of microphone audio: PCM 16-bit mono, 16 kHz.
  void sendAudio(Uint8List pcm16k) => _send(<String, dynamic>{
        'realtimeInput': <String, dynamic>{
          'audio': <String, String>{
            'mimeType': 'audio/pcm;rate=16000',
            'data': base64Encode(pcm16k),
          },
        },
      });

  /// One camera frame, so the model can see.
  void sendImage(Uint8List jpeg) => _send(<String, dynamic>{
        'realtimeInput': <String, dynamic>{
          'video': <String, String>{'mimeType': 'image/jpeg', 'data': base64Encode(jpeg)},
        },
      });

  void sendText(String text) => _send(<String, dynamic>{
        'realtimeInput': <String, String>{'text': text},
      });

  void sendToolResult(LiveToolCall call, String result) => _send(<String, dynamic>{
        'toolResponse': <String, dynamic>{
          'functionResponses': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': call.id,
              'name': call.name,
              'response': <String, String>{'result': result},
            },
          ],
        },
      });

  void _onMessage(dynamic raw, Completer<void> setup) {
    final Map<String, dynamic> d = jsonDecode(raw is String ? raw : utf8.decode(raw as List<int>))
        as Map<String, dynamic>;
    if (d.containsKey('setupComplete')) {
      if (!setup.isCompleted) setup.complete();
      return;
    }
    final Map<String, dynamic>? tool = d['toolCall'] as Map<String, dynamic>?;
    for (final dynamic f in (tool?['functionCalls'] as List<dynamic>?) ?? <dynamic>[]) {
      final Map<String, dynamic> call = f as Map<String, dynamic>;
      _tools.add(LiveToolCall(
        '${call['id']}',
        '${call['name']}',
        (call['args'] as Map<String, dynamic>?) ?? <String, dynamic>{},
      ));
    }
    final Map<String, dynamic>? sc = d['serverContent'] as Map<String, dynamic>?;
    if (sc == null) return;
    if (sc['interrupted'] == true) _interrupted.add(null);
    final String? heard = (sc['inputTranscription'] as Map<String, dynamic>?)?['text'] as String?;
    if (heard != null && heard.isNotEmpty) _heard.add(heard);
    final String? said = (sc['outputTranscription'] as Map<String, dynamic>?)?['text'] as String?;
    if (said != null && said.isNotEmpty) _said.add(said);
    final Map<String, dynamic>? turn = sc['modelTurn'] as Map<String, dynamic>?;
    for (final dynamic p in (turn?['parts'] as List<dynamic>?) ?? <dynamic>[]) {
      final String? data =
          ((p as Map<String, dynamic>)['inlineData'] as Map<String, dynamic>?)?['data'] as String?;
      if (data != null && data.isNotEmpty) _audio.add(base64Decode(data));
    }
    if (sc['turnComplete'] == true) _turnDone.add(null);
  }

  void _drop() {
    final WebSocket? ws = _ws;
    _ws = null;
    _sub?.cancel();
    _sub = null;
    ws?.close();
  }

  Future<void> close() async => _drop();
}
