import 'package:flutter/material.dart';

import 'backend.dart';
import 'colors.dart';
import 'scope.dart';
import 'widgets.dart';

/// Lists what TEXO remembers, with search and delete.
class MemoryScreen extends StatefulWidget {
  const MemoryScreen({super.key, required this.extras});

  final TexoMemoryExtras extras;

  @override
  State<MemoryScreen> createState() => _MemoryScreenState();
}

class _MemoryScreenState extends State<MemoryScreen> {
  List<UiMemory>? _items;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    List<UiMemory> items = <UiMemory>[];
    try {
      items = await widget.extras.memories();
    } catch (_) {}
    if (mounted) setState(() => _items = items);
  }

  Future<void> _forget(String id) async {
    await widget.extras.forgetMemory(id);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final bool ku = UiScope.of(context).s.isKu;
    final List<UiMemory> shown = (_items ?? <UiMemory>[])
        .where((UiMemory m) => m.text.contains(_query))
        .toList();
    return Scaffold(
      body: UiBackground(
        kind: 1,
        child: SafeArea(
          child: Column(
            children: <Widget>[
              HudHeader(
                title: 'TEXO // MEMORY',
                subtitle: ku ? 'بیرەوەریی تێکسۆ' : 'What TEXO remembers',
                backLabel: ku ? 'گەڕانەوە' : 'Back',
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 0),
                child: HudPanel(
                  child: TextField(
                    onChanged: (String v) => setState(() => _query = v),
                    style: const TextStyle(color: UiColors.ink),
                    decoration: InputDecoration(
                      isDense: true,
                      border: InputBorder.none,
                      hintText: ku ? 'گەڕان لە بیرەوەری...' : 'Search',
                      hintStyle: const TextStyle(color: UiColors.inkFaint),
                    ),
                  ),
                ),
              ),
              Expanded(
                child: _items == null
                    ? const Center(child: CircularProgressIndicator())
                    : shown.isEmpty
                        ? Center(
                            child: Text(
                              ku ? 'هیچ بیرەوەرییەک نییە' : 'Nothing remembered yet',
                              style: const TextStyle(color: UiColors.inkSoft),
                            ),
                          )
                        : ListView(
                            padding: const EdgeInsets.all(14),
                            children: <Widget>[
                              for (final UiMemory m in shown)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 8),
                                  child: HudPanel(
                                    child: Row(
                                      children: <Widget>[
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: <Widget>[
                                              Text(
                                                m.text,
                                                style: const TextStyle(color: UiColors.ink, height: 1.7),
                                              ),
                                              Text(
                                                '${m.date.year}-${m.date.month}-${m.date.day}',
                                                textDirection: TextDirection.ltr,
                                                style: const TextStyle(fontSize: 10, color: UiColors.inkFaint),
                                              ),
                                            ],
                                          ),
                                        ),
                                        const SizedBox(width: 10),
                                        GlassCircle(
                                          icon: Icons.delete_outline,
                                          label: ku ? 'سڕینەوە' : 'Delete',
                                          size: 36,
                                          color: const Color(0xFFFF6B6B),
                                          onTap: () => _forget(m.id),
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
