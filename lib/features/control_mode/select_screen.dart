import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../ui/src/backend.dart';

class SelectScreen extends StatefulWidget {
  const SelectScreen({super.key, required this.shot, required this.backend});
  final Uint8List shot;
  final TexoBackend backend;
  @override
  State<SelectScreen> createState() => _SelectScreenState();
}

class _SelectScreenState extends State<SelectScreen> {
  ui.Image? image;
  Rect? box;
  Offset start = Offset.zero;
  Rect fit = Rect.zero;
  String overlay = '';
  bool busy = false;

  @override
  void initState() {
    super.initState();
    ui.instantiateImageCodec(widget.shot).then((c) => c.getNextFrame()).then((f) {
      if (mounted) setState(() => image = f.image);
    });
  }

  Future<Uint8List> crop() async {
    final double k = image!.width / fit.width;
    final Rect b = box!.shift(-fit.topLeft);
    final Rect src = Rect.fromLTWH(b.left * k, b.top * k, b.width * k, b.height * k);
    final ui.PictureRecorder rec = ui.PictureRecorder();
    Canvas(rec).drawImageRect(image!, src, Offset.zero & src.size, Paint());
    final ui.Image out = await rec.endRecording().toImage(src.width.round(), src.height.round());
    final ByteData? data = await out.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  }

  void note(String t) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t)));
  }

  Future<void> act(int i) async {
    if (i == 5) {
      setState(() {
        box = null;
        overlay = '';
      });
      return;
    }
    if (busy || box == null) return;
    setState(() => busy = true);
    try {
      final String data = base64Encode(await crop());
      if (i == 4) {
        final bool? ok = await const MethodChannel('hand/action').invokeMethod<bool>('run', 'save:$data');
        if (mounted) note(ok == true ? 'لە گەلەری هەڵگیرا' : 'هەڵنەگیرا');
      } else {
        const List<String> prompts = <String>[
          'دەقی ناو ئەم وێنەیە وەک خۆی بنووسەوە، تەنها دەقەکە.',
          'دەقی ناو ئەم وێنەیە بە کوردیی سۆرانی بڵێ. ئەگەر دەقی نەبوو، بە کورتی وەسفی بکە. تەنها ئەنجامەکە.',
          'دەقی ناو ئەم وێنەیە وەربگێڕە بۆ کوردیی سۆرانی. تەنها وەرگێڕانەکە.',
          'ئەم وێنەیە چییە؟ تەنها وشەکانی گەڕان بۆ گووگڵ بنووسە.',
        ];
        final String a = await widget.backend.askVision(data, prompts[i]);
        if (!mounted) return;
        if (i == 0) {
          await Clipboard.setData(ClipboardData(text: a));
          if (mounted) note('کۆپی کرا');
        } else if (i == 1) {
          await widget.backend.speak(a);
        } else if (i == 2) {
          setState(() => overlay = a);
        } else {
          await const MethodChannel('hand/action').invokeMethod<bool>(
              'run', 'https://www.google.com/search?q=${Uri.encodeQueryComponent(a.trim())}');
        }
      }
    } catch (e) {
      if (mounted) note('نەکرا: $e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  List<Widget> arc(Size size) {
    const List<IconData> icons = <IconData>[
      Icons.copy_rounded,
      Icons.volume_up_outlined,
      Icons.translate_rounded,
      Icons.search_rounded,
      Icons.download_rounded,
      Icons.delete_outline_rounded,
    ];
    const List<String> names = <String>['کۆپی', 'خوێندنەوە', 'وەرگێڕان', 'گەڕان', 'هەڵگرتن', 'سڕینەوە'];
    final Rect b = box!;
    final bool above = b.top > 130;
    final double w = size.width / 6;
    return <Widget>[
      for (int i = 0; i < 6; i++)
        Positioned(
          left: w * i,
          width: w,
          top: (above
                  ? b.top - 80 - 30 * (1 - ((i - 2.5) / 2.5) * ((i - 2.5) / 2.5))
                  : b.bottom + 12 + 30 * (1 - ((i - 2.5) / 2.5) * ((i - 2.5) / 2.5)))
              .clamp(0.0, size.height - 70),
          child: GestureDetector(
            onTap: () => act(i),
            child: Column(
              children: <Widget>[
                Container(
                  width: 46,
                  height: 46,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: const Color(0x5538D9F5),
                    border: Border.all(color: const Color(0xCCA5EEFB)),
                  ),
                  child: Icon(icons[i], color: Colors.white, size: 22),
                ),
                Text(names[i],
                    style: const TextStyle(fontSize: 10, color: Colors.white, backgroundColor: Color(0x99000000))),
              ],
            ),
          ),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: LayoutBuilder(builder: (BuildContext c, BoxConstraints cons) {
          final Size size = cons.biggest;
          final ui.Image? im = image;
          if (im == null) return const Center(child: CircularProgressIndicator());
          final FittedSizes f = applyBoxFit(
              BoxFit.contain, Size(im.width.toDouble(), im.height.toDouble()), size);
          fit = Alignment.center.inscribe(f.destination, Offset.zero & size);
          Offset inside(Offset p) =>
              Offset(p.dx.clamp(fit.left, fit.right), p.dy.clamp(fit.top, fit.bottom));
          final Rect? b = box;
          return Stack(children: <Widget>[
            Positioned.fill(
              child: GestureDetector(
                onPanStart: (DragStartDetails d) => setState(() {
                  start = inside(d.localPosition);
                  box = null;
                  overlay = '';
                }),
                onPanUpdate: (DragUpdateDetails d) =>
                    setState(() => box = Rect.fromPoints(start, inside(d.localPosition))),
                onPanEnd: (DragEndDetails d) {
                  if (box != null && (box!.width < 20 || box!.height < 20)) setState(() => box = null);
                },
                child: Image.memory(widget.shot, fit: BoxFit.contain),
              ),
            ),
            if (b != null)
              Positioned.fromRect(
                rect: b,
                child: IgnorePointer(
                  child: Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: overlay.isEmpty ? const Color(0x2238B6FF) : const Color(0xF2F4F7F8),
                      border: Border.all(color: const Color(0xFF38D9F5), width: 2),
                    ),
                    child: overlay.isEmpty
                        ? null
                        : FittedBox(
                            fit: BoxFit.scaleDown,
                            child: SizedBox(
                              width: b.width,
                              child: Text(overlay,
                                  textAlign: TextAlign.center,
                                  textDirection: TextDirection.rtl,
                                  style: const TextStyle(color: Color(0xFF0A3D5F), fontSize: 16)),
                            ),
                          ),
                  ),
                ),
              ),
            if (b != null) ...arc(size),
            if (busy) const Center(child: CircularProgressIndicator()),
          ]);
        }),
      ),
    );
  }
}
