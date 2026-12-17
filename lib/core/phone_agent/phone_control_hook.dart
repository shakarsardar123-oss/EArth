/// Global hook so every screen (chat, voice, dashboard, live mode) that calls
/// AgentEngine.run() can route phone-control tasks to the PhoneAgent.
library;

import '../agent/agent_context.dart';
import '../agent/agent_result.dart';

typedef PhoneControlHook = Future<AgentResult?> Function(
  String userInput,
  AgentContext context,
);

/// Set once from agentEngineProvider. Returns null when the message is not a
/// phone-control task (normal chat continues as before).
PhoneControlHook? phoneControlHook;

/// Asks the model whether a short utterance tells the assistant to end the
/// Live session. Set once from agentEngineProvider. Any doubt means false.
Future<bool> Function(String text)? endIntentJudge;

/// Translates news headlines into Sorani Kurdish (null on any failure). Set once
/// from agentEngineProvider.
Future<List<String>?> Function(List<String> titles)? newsTranslator;

/// Runs a phone task chosen by the chat model. Set once from agentEngineProvider.
Future<String> Function(String text, String modelId)? phoneTaskRunner;

/// Set while Live Mode is active: the phone agent then works in the background
/// and this speaks its final report when it finishes.
void Function(String message)? backgroundReport;

/// Lets Live Mode ask whether the phone agent is busy and stop it.
bool Function()? phoneAgentRunning;
void Function()? stopPhoneAgent;

/// Voice reminders: returns what to say, or null when the text is not a reminder.
Future<String?> Function(String text)? reminderHandler;
