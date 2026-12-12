import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../core/media/media_player_service.dart';

class LocalFilesScreen extends StatefulWidget {
  const LocalFilesScreen({super.key});

  @override
  State<LocalFilesScreen> createState() => _LocalFilesScreenState();
}

class _LocalFilesScreenState extends State<LocalFilesScreen> {
  List<PlatformFile> _files = <PlatformFile>[];
  String _playing = '';

  Future<void> _pick() async {
    final FilePickerResult? r = await FilePicker.platform.pickFiles(
      type: FileType.audio,
      allowMultiple: true,
    );
    if (r == null || mounted == false) return;
    setState(() => _files = r.files);
  }

  Future<void> _play(PlatformFile f) async {
    final String? path = f.path;
    if (path == null) return;
    final bool ok = await MediaPlayerService.instance.playFile(path, f.name);
    if (mounted == false) return;
    setState(() => _playing = ok ? f.name : '');
  }

  Future<void> _stop() async {
    await MediaPlayerService.instance.stop();
    if (mounted == false) return;
    setState(() => _playing = '');
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('فایلە دەنگییەکان'),
          actions: <Widget>[
            IconButton(icon: const Icon(Icons.stop), tooltip: 'وەستان', onPressed: _stop),
          ],
        ),
        floatingActionButton: FloatingActionButton.extended(
          onPressed: _pick,
          icon: const Icon(Icons.folder_open),
          label: const Text('هەڵبژاردن'),
        ),
        body: _files.isEmpty
            ? const Center(child: Text('هیچ فایلێک هەڵنەبژێردراوە'))
            : ListView.builder(
                padding: const EdgeInsets.only(bottom: 90),
                itemCount: _files.length,
                itemBuilder: (BuildContext c, int i) {
                  final PlatformFile f = _files[i];
                  return ListTile(
                    leading: Icon(f.name == _playing ? Icons.graphic_eq : Icons.music_note),
                    title: Text(f.name),
                    onTap: () => _play(f),
                  );
                },
              ),
      ),
    );
  }
}
