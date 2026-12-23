import 'package:flutter/material.dart';

import 'backend.dart';
import 'colors.dart';
import 'scope.dart';
import 'widgets.dart';

/// Manage up to 100 extra Gemini keys.
class KeysScreen extends StatefulWidget {
  const KeysScreen({super.key, required this.extras});

  final TexoKeysExtras extras;

  @override
  State<KeysScreen> createState() => _KeysScreenState();
}

class _KeysScreenState extends State<KeysScreen> {
  static const int _max = 100;
  final TextEditingController _input = TextEditingController();
  List<String> _keys = <String>[];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final List<String> keys = await widget.extras.extraKeys();
    if (mounted) setState(() => _keys = keys);
  }

  Future<void> _save(List<String> keys) async {
    await widget.extras.setExtraKeys(keys);
    await _load();
  }

  Future<void> _add() async {
    final List<String> fresh = _input.text
        .split(RegExp(r'[\s,]+'))
        .where((String k) => k.isNotEmpty)
        .toList();
    if (fresh.isEmpty) return;
    _input.clear();
    await _save(<String>[..._keys, ...fresh]);
  }

  String _mask(String k) =>
      k.length <= 8 ? '••••' : '${k.substring(0, 4)}••••••••${k.substring(k.length - 4)}';

  @override
  Widget build(BuildContext context) {
    final bool ku = UiScope.of(context).s.isKu;
    return Scaffold(
      body: UiBackground(
        kind: 1,
        child: SafeArea(
          child: Column(
            children: <Widget>[
              HudHeader(
                title: 'TEXO // API KEYS',
                subtitle: ku ? 'کاتێک کلیلێک تەواو بوو، دواتر کار دەکات' : 'The next key takes over',
                backLabel: ku ? 'گەڕانەوە' : 'Back',
                trailing: <Widget>[
                  Text(
                    '${_keys.length} / $_max',
                    textDirection: TextDirection.ltr,
                    style: const TextStyle(color: UiColors.violetText, fontWeight: FontWeight.w700),
                  ),
                ],
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.all(14),
                  children: <Widget>[
                    HudPanel(
                      child: Column(
                        children: <Widget>[
                          TextField(
                            controller: _input,
                            minLines: 2,
                            maxLines: 5,
                            textDirection: TextDirection.ltr,
                            style: const TextStyle(color: UiColors.ink, fontSize: 13),
                            decoration: InputDecoration(
                              hintText: ku ? 'کلیلەکان لێرە دابنێ، هەر دێڕێک یەک' : 'One key per line',
                              hintStyle: const TextStyle(color: UiColors.inkFaint),
                              border: InputBorder.none,
                            ),
                          ),
                          Align(
                            alignment: AlignmentDirectional.centerEnd,
                            child: GlassCircle(
                              icon: Icons.add,
                              label: ku ? 'زیادکردن' : 'Add',
                              size: 46,
                              active: true,
                              onTap: _add,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    for (int i = 0; i < _keys.length; i++)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: HudPanel(
                          child: Row(
                            children: <Widget>[
                              Text('${i + 2}', style: const TextStyle(color: UiColors.inkFaint)),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text(
                                  _mask(_keys[i]),
                                  textDirection: TextDirection.ltr,
                                  style: const TextStyle(color: UiColors.ink),
                                ),
                              ),
                              GlassCircle(
                                icon: Icons.delete_outline,
                                label: ku ? 'سڕینەوە' : 'Delete',
                                size: 36,
                                color: const Color(0xFFFF6B6B),
                                onTap: () => _save(<String>[..._keys]..removeAt(i)),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
