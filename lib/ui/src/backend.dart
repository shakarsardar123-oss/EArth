import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show IconData, Widget, WidgetBuilder;

enum LiveMode { listening, thinking, speaking }

class UiMessage {
  const UiMessage({required this.isUser, required this.text});

  final bool isUser;
  final String text;
}

/// A file the user attaches to a message (audio, image, PDF, text...).
class UiAttachment {
  const UiAttachment({required this.name, required this.mime, required this.bytes});

  final String name;
  final String mime;
  final Uint8List bytes;
}

/// An extra screen the app keeps (for example the Vision screen) that the
/// drawer lists below Settings.
class UiExtraEntry {
  const UiExtraEntry({
    required this.titleKu,
    required this.titleEn,
    required this.icon,
    required this.builder,
  });

  final String titleKu;
  final String titleEn;
  final IconData icon;
  final WidgetBuilder builder;
}

class UiConversation {
  const UiConversation({
    required this.id,
    required this.title,
    required this.snippet,
    required this.time,
  });

  final String id;
  final String title;
  final String snippet;
  final DateTime time;
}

/// What the Live visual reads every frame. The real app updates these
/// notifiers from the microphone level, the TTS level and the live-mode state.
class LiveVoiceSource {
  LiveVoiceSource({LiveMode initial = LiveMode.listening})
      : mode = ValueNotifier<LiveMode>(initial),
        level = ValueNotifier<double>(0.0),
        content = ValueNotifier<ui.Image?>(null),
        caption = ValueNotifier<String>(''),
        active = ValueNotifier<bool>(true);

  /// listening / thinking / speaking.
  final ValueNotifier<LiveMode> mode;

  /// Voice level 0..1 (microphone while listening, TTS while speaking).
  final ValueNotifier<double> level;

  /// Image shown inside the water orb while the answer is spoken (map, photo).
  final ValueNotifier<ui.Image?> content;

  /// Question while listening, answer text while speaking.
  final ValueNotifier<String> caption;

  /// Becomes false when the session was ended from outside the Live screen
  /// (for example by the floating overlay's close button).
  final ValueNotifier<bool> active;

  void dispose() {
    mode.dispose();
    level.dispose();
    content.dispose();
    caption.dispose();
    active.dispose();
  }
}

/// Everything the new UI needs from the app logic. The UI package has no
/// dependency on providers: the app supplies one implementation of this.
abstract class TexoBackend {
  String get userName;

  /// Extra screens listed in the drawer (may be empty).
  List<UiExtraEntry> get extraEntries;

  LiveVoiceSource get liveSource;

  /// Called when a chat screen opens: [conversationId] null = brand new chat.
  void beginChat(String? conversationId);

  Future<void> startLive();
  Future<void> stopLive();
  Future<void> toggleMic();

  /// Live camera: true while the camera is on. The app attaches the current
  /// frame to what the user says, so the assistant can "see".
  ValueListenable<bool> get cameraActive;
  Future<void> setCamera(bool on);
  Future<void> switchCamera();

  /// The live camera preview, or null when the camera is off. Fills its parent.
  Widget? buildCameraPreview();

  /// Opens the system file picker. Returns null if the user cancels.
  Future<UiAttachment?> pickAttachment();

  Future<String> ask(
    String text, {
    String? conversationId,
    List<UiAttachment> attachments = const <UiAttachment>[],
  });
  Future<void> speak(String text);
  /// Sends a JPEG/PNG (base64) and a question to Gemini; returns the answer text.
  Future<String> askVision(String imageBase64, String question);

  Future<List<UiConversation>> conversations();
  Future<List<UiMessage>> messages(String conversationId);

  Future<Map<String, bool>> toggles();
  Future<void> setToggle(String key, bool value);

  Future<Map<String, bool>> permissionStates();
  Future<void> openPermission(String key);

  Future<bool> hasApiKey();
  Future<void> setApiKey(String key);
}

/// Optional camera extras (flash, front/back). The real app implements this
/// next to [TexoBackend]; the demo backend does not have to.
abstract class TexoCameraExtras {
  /// True while the flash (torch, or the screen fill light on the front
  /// camera) is on.
  ValueListenable<bool> get torchOn;

  /// True while the front camera is the active one.
  ValueListenable<bool> get cameraIsFront;

  Future<void> toggleTorch();
}

/// One permission shown by the first-run flow.
class UiPermissionItem {
  const UiPermissionItem({
    required this.id,
    required this.icon,
    required this.titleKu,
    required this.titleEn,
    required this.bodyKu,
    required this.bodyEn,
  });

  final String id;
  final IconData icon;
  final String titleKu;
  final String titleEn;
  final String bodyKu;
  final String bodyEn;
}

/// Optional: the first-run permissions flow. The real app implements this
/// next to [TexoBackend]; the demo backend does not have to.
abstract class TexoPermissionsExtras {
  List<UiPermissionItem> get permissionItems;

  Future<bool> permissionGranted(String id);

  /// Shows the system dialog, or opens the right settings page.
  Future<void> requestPermission(String id);

  Future<bool> needsOnboarding();

  Future<void> finishOnboarding();
}

/// Optional: pick an attachment of a given kind
/// ('image', 'camera', 'video', 'pdf', 'audio', 'file').
abstract class TexoPickExtras {
  Future<UiAttachment?> pickKind(String kind);
}

/// Optional: a live description of what the assistant is doing ("opening
/// TikTok...", "reading the screen...") to show instead of a plain "working...".
abstract class TexoStatusExtras {
  ValueListenable<String> get status;
}

/// Optional: a backend that can stream the answer. [onPartial] receives the
/// whole answer so far (to show it growing), [onSentence] every finished
/// sentence (to speak it at once instead of waiting for the end).
abstract class TexoStreamExtras {
  Future<void> cancelCurrent();
  int get liveStartMs;
  void prefetchSpeech(String text);
  Future<String> askStreaming(
    String text, {
    String? conversationId,
    List<UiAttachment> attachments = const <UiAttachment>[],
    required void Function(String soFar) onPartial,
    required void Function(String sentence) onSentence,
  });
}

/// Extra Gemini API keys; the app moves to the next one when a key runs out.
abstract class TexoKeysExtras {
  Future<List<String>> extraKeys();
  Future<void> setExtraKeys(List<String> keys);
}

/// One remembered fact.
class UiMemory {
  const UiMemory({required this.id, required this.text, required this.date});
  final String id;
  final String text;
  final DateTime date;
}

/// What the assistant remembers about the user.
abstract class TexoMemoryExtras {
  Future<List<UiMemory>> memories();
  Future<void> forgetMemory(String id);
}

/// The language the user speaks in Live.
abstract class TexoLangExtras {
  Future<String> liveLanguage();
  Future<void> setLiveLanguage(String code);
}
