import 'package:flutter/material.dart';
import 'key_pool.dart';

class MultiKeySection extends StatefulWidget {
  final String provider;
  const MultiKeySection({super.key, this.provider = 'gemini'});

  @override
  State<MultiKeySection> createState() => _MultiKeySectionState();
}

class _MultiKeySectionState extends State<MultiKeySection> {
  late final KeyPool _pool;
  final List<TextEditingController> _c = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _pool = KeyPool(widget.provider);
    _init();
  }

  Future<void> _init() async {
    await _pool.load();
    for (final k in _pool.keys) {
      _c.add(TextEditingController(text: k));
    }
    if (_c.isEmpty) _c.add(TextEditingController());
    if (mounted) setState(() => _loading = false);
  }

  @override
  void dispose() {
    for (final x in _c) {
      x.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    await _pool.save(_c.map((e) => e.text).toList());
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('${_pool.count} / ${KeyPool.maxKeys} کلیل پاشەکەوت کرا')),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < _c.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: TextField(
              controller: _c[i],
              obscureText: true,
              decoration: InputDecoration(
                labelText: 'API Key ${i + 1}',
                border: const OutlineInputBorder(),
                suffixIcon: _c.length > 1
                    ? IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: () => setState(() {
                          _c[i].dispose();
                          _c.removeAt(i);
                        }),
                      )
                    : null,
              ),
            ),
          ),
        OutlinedButton.icon(
          icon: const Icon(Icons.add),
          label: const Text('شوێنێکی نوێ بۆ کلیلی نوێ'),
          onPressed: _c.length < KeyPool.maxKeys
              ? () => setState(() => _c.add(TextEditingController()))
              : null,
        ),
        const SizedBox(height: 8),
        ElevatedButton(onPressed: _save, child: const Text('پاشەکەوتکردن')),
        const SizedBox(height: 4),
        Text('${_c.length} / ${KeyPool.maxKeys}', textAlign: TextAlign.center),
      ],
    );
  }
}
