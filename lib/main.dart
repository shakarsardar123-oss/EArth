/// main.dart
/// AURA Assistant – P1 Fix: Gemini-First App Entry
///
/// UPDATED: Gemini is now the primary AI provider.
/// - Instantiates both GeminiProvider and OpenAIProvider.
/// - Overrides both geminiProviderProvider and openaiProviderProvider.
/// - Gemini is the default (user can switch in settings).
import 'core/log/app_log.dart';
import 'core/media/clipboard_link_prompt.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'l10n/app_localizations.dart';
import 'bridge/texo_ui_host.dart';
import 'core/localization/locale_provider.dart';
import 'core/theme/app_theme.dart';
import 'core/ai/ai_connection_storage.dart';
import 'core/ai/openai_provider.dart' show OpenAIProvider;
import 'core/ai/gemini_provider.dart' show GeminiProvider;
import 'presentation/providers/app_providers.dart';
import 'services/notifications/alarm_notification_service.dart';
import 'presentation/providers/alarm_providers.dart';
import 'core/alarm/wake_verification_service.dart';
import 'presentation/screens/wake_alarm_screen.dart';

/// Global navigator key for alarm notification tap navigation.
final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

const MethodChannel _crashLog = MethodChannel('com.texo.texo/crashlog');
final Set<String> _reportedErrors = <String>{};

/// Dart errors are saved to Download/texo_logs (readable from Termux).
void _reportError(Object error, StackTrace? stack) {
  try {
    final String text = '$error\n${stack ?? ''}';
    final String key = text.length > 200 ? text.substring(0, 200) : text;
    if (!_reportedErrors.add(key)) return;
    _crashLog.invokeMethod<void>('log', text);
  } catch (_) {}
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Keep a copy of the app's own messages and errors in texo.log.
  final DebugPrintCallback console = debugPrint;
  debugPrint = (String? message, {int? wrapWidth}) {
    console(message, wrapWidth: wrapWidth);
    if (message != null &&
        (message.startsWith('TEXO') || message.toLowerCase().contains('error'))) {
      AppLog.write(message);
    }
  };
  AppLog.write('app started');

  final void Function(FlutterErrorDetails)? previousOnError = FlutterError.onError;
  FlutterError.onError = (FlutterErrorDetails details) {
    previousOnError?.call(details);
    _reportError(details.exception, details.stack);
  };
  WidgetsBinding.instance.platformDispatcher.onError = (Object error, StackTrace stack) {
    _reportError(error, stack);
    return true;
  };

  // In release builds a widget that throws is drawn as a plain grey box and
  // the reason is lost. Show the error text instead so it can be read.
  ErrorWidget.builder = (FlutterErrorDetails details) {
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Container(
        color: const Color(0xFFFFE9E9),
        padding: const EdgeInsets.all(6),
        child: Text(
          'ERR: ${details.exceptionAsString()}',
          maxLines: 8,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: 10,
            color: Color(0xFF8A0000),
            decoration: TextDecoration.none,
          ),
        ),
      ),
    );
  };

  final prefs = await SharedPreferences.getInstance();
  final secureStorage = const FlutterSecureStorage();

  final connectionStorage = AIConnectionStorage(
    secureStorage: secureStorage,
    sharedPreferences: prefs,
  );

  // One-time, idempotent migration of the legacy Gemini chat default
  // (gemini-1.5-flash) to the current default (gemini-3.6-flash).
  // No-op for OpenAI connections and user-chosen custom Gemini models.
  await connectionStorage.migrateLegacyGeminiDefaultModel();

  // ── Gemini (primary/default) ─────────────────────────────
  final geminiProvider = GeminiProvider(
    secureStorage: secureStorage,
    connectionStorage: connectionStorage,
  );

  // ── OpenAI (secondary) ───────────────────────────────────
  final openaiProvider = OpenAIProvider(
    secureStorage: secureStorage,
    connectionStorage: connectionStorage,
  );

  // Wire notification tap callback for alarm navigation.
  AlarmNotificationService.onActionCallback = (String payload) {
    if (payload.isNotEmpty) {
      final alarmListNotifier = _globalRef?.read(alarmListProvider.notifier);
      if (alarmListNotifier != null) {
        // Find alarm by ID from payload
        final alarms = _globalRef!.read(alarmListProvider);
        final alarm = alarms.where((a) => a.id == payload).firstOrNull;
        if (alarm != null) {
          navigatorKey.currentState?.push(
            MaterialPageRoute(
              builder: (_) => WakeAlarmScreen(alarm: alarm),
            ),
          );
        }
      }
    }
  };

  runApp(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        flutterSecureStorageProvider.overrideWithValue(secureStorage),
        aiConnectionStorageProvider.overrideWithValue(connectionStorage),
        geminiProviderProvider.overrideWithValue(geminiProvider),
        openaiProviderProvider.overrideWithValue(openaiProvider),
      ],
      child: const AuraApp(),
    ),
  );
}

/// Stored WidgetRef for alarm notification callback access.
WidgetRef? _globalRef;

/// AuraApp converted to StatefulWidget + WidgetsBindingObserver
/// to handle isolate bridge (pending_alarm_id) on app resume.
class AuraApp extends ConsumerStatefulWidget {
  const AuraApp({super.key});

  @override
  ConsumerState<AuraApp> createState() => _AuraAppState();
}

class _AuraAppState extends ConsumerState<AuraApp>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _globalRef = ref;

    // Start the Step 24 platform-trigger runtime consumer.
    ref.read(triggerRuntimeServiceProvider).start();
  }

  @override
  void dispose() {
    ref.read(triggerRuntimeServiceProvider).stop();
    WidgetsBinding.instance.removeObserver(this);
    _globalRef = null;
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) async {
    if (state == AppLifecycleState.resumed) {
      ClipboardLinkPrompt.check(navigatorKey);
      // Isolate bridge: check if a pending alarm ID was written
      // by the static _alarmCallback running in a separate isolate.
      final prefs = await SharedPreferences.getInstance();
      final pendingId = prefs.getString('pending_alarm_id');
      if (pendingId != null && pendingId.isNotEmpty) {
        // Clear the pending flag immediately.
        await prefs.remove('pending_alarm_id');

        // Find the alarm and trigger verification.
        final alarms = ref.read(alarmListProvider);
        final alarm = alarms.where((a) => a.id == pendingId).firstOrNull;
        if (alarm != null) {
          final wakeService = ref.read(wakeVerificationProvider);
          await wakeService.triggerAlarm(alarm);

          // Navigate to alarm screen.
          navigatorKey.currentState?.push(
            MaterialPageRoute(
              builder: (_) => WakeAlarmScreen(alarm: alarm),
            ),
          );
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final themeMode = ref.watch(overriddenThemeProvider);
    final locale = ref.watch(overriddenLocaleProvider);

    return TexoUiHost(
      navigatorKey: navigatorKey,
      initialLang: locale.code,
      onLangChanged: (String lang) => ref
          .read(overriddenLocaleProvider.notifier)
          .setLocale(lang == 'en' ? AuraLocale.en : AuraLocale.ku),
    );
  }
}
