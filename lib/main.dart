import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';

import 'services/classifier.dart';
import 'services/cutout.dart';
import 'services/store.dart';

const kBg = Color(0xFFFAF7F2);
const kCard = Color(0xFFFEFCF7);
const kInk = Color(0xFF26241F);
const kSub = Color(0xFF948D82);
const kAccent = Color(0xFF5E7F6B);
const kLine = Color(0xFFE8E2D7);
const kChip = Color(0xFFF1EDE4);
const kBody = Color(0xFF6E675C);

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Store.instance.init();
  runApp(const PhotoWordApp());
}

class PhotoWordApp extends StatelessWidget {
  const PhotoWordApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '拍词',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        scaffoldBackgroundColor: kBg,
        colorScheme: ColorScheme.fromSeed(seedColor: kAccent, surface: kBg),
      ),
      home: const HomeShell(),
    );
  }
}

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});
  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _tab = 0;
  final _cutout = Cutout();
  final _classifier = Classifier();
  final _tts = FlutterTts();
  final _picker = ImagePicker();
  bool _busy = false;
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    _boot();
  }

  Future<void> _boot() async {
    await _cutout.load();
    await _classifier.load();
    await _tts.setLanguage('en-US');
    await _tts.setSpeechRate(0.45);
    if (mounted) setState(() => _ready = true);
  }

  @override
  void dispose() {
    _cutout.close();
    _classifier.close();
    super.dispose();
  }

  Future<void> _shoot() async {
    if (!_ready) return;
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        margin: const EdgeInsets.all(14),
        padding: const EdgeInsets.symmetric(vertical: 8),
        decoration: BoxDecoration(color: kCard, borderRadius: BorderRadius.circular(22)),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          _sheetItem('拍一张', Icons.photo_camera_outlined,
              () => Navigator.pop(ctx, ImageSource.camera)),
          _sheetItem('从相册选', Icons.photo_library_outlined,
              () => Navigator.pop(ctx, ImageSource.gallery)),
          const SizedBox(height: 4),
          _sheetItem('取消', Icons.close, () => Navigator.pop(ctx), muted: true),
        ]),
      ),
    );
    if (source == null) return;
    await _runPipeline(source);
  }

  Widget _sheetItem(String text, IconData icon, VoidCallback onTap, {bool muted = false}) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
        child: Row(children: [
          Icon(icon, size: 20, color: muted ? kSub : kInk),
          const SizedBox(width: 14),
          Text(text, style: TextStyle(fontSize: 16, color: muted ? kSub : kInk)),
        ]),
      ),
    );
  }

  Future<void> _runPipeline(ImageSource source) async {
    final picked = await _picker.pickImage(
        source: source, maxWidth: 1600, maxHeight: 1600, imageQuality: 90);
    if (picked == null) return;
    setState(() => _busy = true);
    await Future.delayed(const Duration(milliseconds: 80));

    final bytes = await File(picked.path).readAsBytes();
    var decoded = img.decodeImage(bytes);
    if (decoded == null) {
      if (mounted) setState(() => _busy = false);
      return;
    }
    decoded = img.bakeOrientation(decoded);

    final cut = _cutout.apply(decoded);
    img.Image? subject;
    if (cut?.box != null) {
      final b = cut!.box!;
      final x = (b[0] * decoded.width).round().clamp(0, decoded.width - 1);
      final y = (b[1] * decoded.height).round().clamp(0, decoded.height - 1);
      final w = ((b[2] - b[0]) * decoded.width).round().clamp(1, decoded.width - x);
      final h = ((b[3] - b[1]) * decoded.height).round().clamp(1, decoded.height - y);
      subject = img.copyCrop(decoded, x: x, y: y, width: w, height: h);
    }
    final guesses = _classifier.classify(subject ?? decoded, topK: 5);
    final photoJpg = Uint8List.fromList(img.encodeJpg(decoded, quality: 88));

    if (mounted) setState(() => _busy = false);
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => ResultPage(
        photoJpg: photoJpg,
        stickerPng: cut?.stickerPng,
        guesses: guesses,
      ),
    ));
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: kBg,
      body: Stack(children: [
        IndexedStack(index: _tab, children: [
          WallPage(onShoot: _shoot),
          const ReviewPage(),
        ]),
        if (_busy)
          Positioned.fill(
            child: Container(
              color: kBg,
              alignment: Alignment.center,
              child: const Column(mainAxisSize: MainAxisSize.min, children: [
                SizedBox(
                    width: 26,
                    height: 26,
                    child: CircularProgressIndicator(strokeWidth: 2.2, color: kAccent)),
                SizedBox(height: 16),
                Text('正在把它撕下来…', style: TextStyle(fontSize: 13, color: kSub)),
              ]),
            ),
          ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: Container(
            padding: EdgeInsets.only(
                bottom: MediaQuery.of(context).padding.bottom + 6, top: 10),
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.bottomCenter,
                end: Alignment.topCenter,
                colors: [kBg, Color(0x00FAF7F2)],
              ),
            ),
            child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
              _tabButton('词墙', 0),
              _shutter(),
              _tabButton('复习', 1),
            ]),
          ),
        ),
      ]),
    );
  }

  Widget _tabButton(String text, int index) {
    final active = _tab == index;
    return TextButton(
      onPressed: () => setState(() => _tab = index),
      child: Text(text,
          style: TextStyle(
              fontSize: 14,
              color: active ? kInk : kSub,
              fontWeight: active ? FontWeight.w600 : FontWeight.w400)),
    );
  }

  Widget _shutter() {
    return GestureDetector(
      onTap: _shoot,
      child: Container(
        width: 64,
        height: 64,
        decoration: BoxDecoration(
          color: kAccent,
          shape: BoxShape.circle,
          boxShadow: [
            BoxShadow(
                color: kAccent.withOpacity(0.28),
                blurRadius: 16,
                offset: const Offset(0, 6))
          ],
        ),
        child: const Icon(Icons.photo_camera_rounded, color: Colors.white, size: 26),
      ),
    );
  }
}

// --------------------------------------------------------------------- 词墙

class WallPage extends StatefulWidget {
  const WallPage({super.key, required this.onShoot});
  final VoidCallback onShoot;
  @override
  State<WallPage> createState() => _WallPageState();
}

class _WallPageState extends State<WallPage> {
  Future<void> _speak(String word) async {
    final tts = FlutterTts();
    await tts.setLanguage('en-US');
    await tts.setSpeechRate(0.45);
    await tts.speak(word);
  }

  @override
  Widget build(BuildContext context) {
    final words = Store.instance.words;
    return SafeArea(
      bottom: false,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(22, 16, 22, 4),
          child: Row(children: [
            const Text('拍词',
                style: TextStyle(fontSize: 24, fontWeight: FontWeight.w600, color: kInk)),
            const Spacer(),
            Text('已撕下 ${words.length} 张 · 连续 ${Store.instance.streak} 天',
                style: const TextStyle(fontSize: 12, color: kSub)),
          ]),
        ),
        Expanded(
          child: words.isEmpty
              ? const Center(
                  child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Text('墙上还空着', style: TextStyle(fontSize: 17, color: kInk)),
                  SizedBox(height: 8),
                  Text('点下面的绿圆钮，把眼前的东西撕下来',
                      style: TextStyle(fontSize: 13, color: kSub)),
                ]))
              : RefreshIndicator(
                  onRefresh: () async => setState(() {}),
                  child: GridView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 130),
                    gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: 2,
                        mainAxisSpacing: 4,
                        crossAxisSpacing: 4,
                        childAspectRatio: 0.86),
                    itemCount: words.length,
                    itemBuilder: (ctx, i) => _cell(ctx, words[i], i),
                  ),
                ),
        ),
      ]),
    );
  }

  Widget _cell(BuildContext context, WordEntry e, int i) {
    final file = File(e.hasSticker ? e.stickerPath : e.photoPath);
    final angle = ((i * 37) % 9 - 4) * 0.012;
    return GestureDetector(
      onTap: () => _speak(e.word),
      onLongPress: () => _menu(context, e),
      child: Transform.rotate(
        angle: angle,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Expanded(
            child: file.existsSync()
                ? Image.file(file, fit: BoxFit.contain)
                : const SizedBox.shrink(),
          ),
          Text(e.word,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12, color: kInk)),
        ]),
      ),
    );
  }

  void _menu(BuildContext context, WordEntry e) {
    showModalBottomSheet(
      context: context,
      backgroundColor: kCard,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            title: Text(e.word, style: const TextStyle(fontWeight: FontWeight.w600)),
            subtitle: Text(e.zh ?? '（还没有中文对照）'),
          ),
          ListTile(
            leading: const Icon(Icons.volume_up_outlined),
            title: const Text('听发音'),
            onTap: () {
              Navigator.pop(ctx);
              _speak(e.word);
            },
          ),
          ListTile(
            leading: const Icon(Icons.delete_outline),
            title: const Text('删掉这张'),
            onTap: () async {
              Navigator.pop(ctx);
              await Store.instance.remove(e);
              if (mounted) setState(() {});
            },
          ),
        ]),
      ),
    );
  }
}

// --------------------------------------------------------------------- 复习

class ReviewPage extends StatefulWidget {
  const ReviewPage({super.key});
  @override
  State<ReviewPage> createState() => _ReviewPageState();
}

class _ReviewPageState extends State<ReviewPage> {
  int _index = 0;
  bool _flipped = false;

  @override
  Widget build(BuildContext context) {
    final due = Store.instance.dueList;
    if (due.isEmpty) {
      return const SafeArea(
        child: Center(
            child: Text('今天没有要复习的，去撕几张新的吧',
                style: TextStyle(fontSize: 14, color: kSub))),
      );
    }
    final e = due[math.min(_index, due.length - 1)];
    return SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(22, 16, 22, 130),
        child: Column(children: [
          Row(children: [
            const Text('复习',
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600, color: kInk)),
            const Spacer(),
            Text('还剩 ${math.max(0, due.length - _index)} 张',
                style: const TextStyle(fontSize: 12, color: kSub)),
          ]),
          const SizedBox(height: 14),
          Expanded(
            child: GestureDetector(
              onTap: () => setState(() => _flipped = !_flipped),
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 200),
                child: _flipped ? _back(e) : _front(e),
              ),
            ),
          ),
          const SizedBox(height: 14),
          Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
            _gradeBtn('忘了', 0, e),
            _gradeBtn('再看看', 1, e),
            _gradeBtn('记住了', 2, e),
          ]),
        ]),
      ),
    );
  }

  Widget _front(WordEntry e) {
    final f = File(e.hasSticker ? e.stickerPath : e.photoPath);
    return Column(
        key: const ValueKey('f'),
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Expanded(child: f.existsSync() ? Image.file(f, fit: BoxFit.contain) : const SizedBox()),
          const SizedBox(height: 12),
          const Text('点一下翻面', style: TextStyle(fontSize: 12, color: kSub)),
        ]);
  }

  Widget _back(WordEntry e) {
    return Column(
        key: const ValueKey('b'),
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
            decoration: BoxDecoration(
                color: kCard, borderRadius: BorderRadius.circular(18), border: Border.all(color: kLine)),
            child: Text(e.word,
                style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w600, color: kInk)),
          ),
          const SizedBox(height: 10),
          Text(e.zh ?? '', style: const TextStyle(fontSize: 15, color: kSub)),
          const SizedBox(height: 16),
          Text('Look at this ${e.word}!',
              style: const TextStyle(fontSize: 14, color: kBody)),
        ]);
  }

  Widget _gradeBtn(String text, int quality, WordEntry e) {
    return GestureDetector(
      onTap: () async {
        await Store.instance.grade(e, quality);
        if (!mounted) return;
        setState(() {
          _flipped = false;
          _index = _index + 1;
        });
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        decoration: BoxDecoration(
            color: kCard, borderRadius: BorderRadius.circular(20), border: Border.all(color: kLine)),
        child: Text(text, style: const TextStyle(fontSize: 13, color: kInk)),
      ),
    );
  }
}

// --------------------------------------------------------------------- 结果页

class ResultPage extends StatefulWidget {
  const ResultPage({super.key, required this.photoJpg, this.stickerPng, required this.guesses});
  final Uint8List photoJpg;
  final Uint8List? stickerPng;
  final List<WordGuess> guesses;

  @override
  State<ResultPage> createState() => _ResultPageState();
}

class _ResultPageState extends State<ResultPage> {
  late String _word;
  String? _zh;
  final _tts = FlutterTts();

  @override
  void initState() {
    super.initState();
    _word = widget.guesses.isNotEmpty ? widget.guesses.first.word : 'unknown';
    _zh = widget.guesses.isNotEmpty ? widget.guesses.first.zh : null;
    _tts.setLanguage('en-US');
    _tts.setSpeechRate(0.45);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: kBg,
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(22, 8, 22, 24),
          child: Column(children: [
            Row(children: [
              const Text('新贴纸', style: TextStyle(fontSize: 12, color: kSub, letterSpacing: 1.4)),
              const Spacer(),
              IconButton(
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.close, size: 20, color: kSub),
              ),
            ]),
            SizedBox(
              height: 300,
              child: Center(
                child: TweenAnimationBuilder<double>(
                  tween: Tween(begin: 0, end: 1),
                  duration: const Duration(milliseconds: 380),
                  curve: Curves.easeOutBack,
                  builder: (_, v, child) => Transform.scale(
                    scale: 0.78 + 0.22 * v,
                    child: Transform.rotate(angle: (-9 + 6 * v) * math.pi / 180, child: child),
                  ),
                  child: widget.stickerPng != null
                      ? Image.memory(widget.stickerPng!, fit: BoxFit.contain)
                      : ClipRRect(
                          borderRadius: BorderRadius.circular(10),
                          child: Image.memory(widget.photoJpg, fit: BoxFit.contain)),
                ),
              ),
            ),
            const SizedBox(height: 4),
            Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              Flexible(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
                  decoration: BoxDecoration(
                      color: kCard,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: kLine)),
                  child: Text(_word,
                      maxLines: 2,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                          fontSize: 26, fontWeight: FontWeight.w600, color: kInk)),
                ),
              ),
              const SizedBox(width: 8),
              _circle(icon: Icons.volume_up_outlined, size: 44, onTap: () => _tts.speak(_word)),
            ]),
            const SizedBox(height: 10),
            Text(_zh ?? '（还没有中文对照）', style: const TextStyle(fontSize: 14, color: kSub)),
            const SizedBox(height: 16),
            SizedBox(
              height: 34,
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: widget.guesses
                    .map((g) => Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: GestureDetector(
                            onTap: () => setState(() {
                              _word = g.word;
                              _zh = g.zh;
                            }),
                            child: Container(
                              alignment: Alignment.center,
                              padding: const EdgeInsets.symmetric(horizontal: 14),
                              decoration: BoxDecoration(
                                  color: kChip, borderRadius: BorderRadius.circular(17)),
                              child: Text(g.zh == null ? g.word : '${g.word} · ${g.zh}',
                                  style: const TextStyle(fontSize: 12, color: Color(0xFF5C564C))),
                            ),
                          ),
                        ))
                    .toList(),
              ),
            ),
            const SizedBox(height: 14),
            Text('Look at this $_word! · Can you say "$_word"?',
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 14, color: kBody, height: 1.45)),
            const SizedBox(height: 22),
            Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              _circle(label: '重来', size: 58, onTap: () => Navigator.pop(context)),
              const SizedBox(width: 24),
              _circle(
                  icon: Icons.check,
                  size: 72,
                  filled: true,
                  onTap: () async {
                    await Store.instance.add(
                      word: _word,
                      zh: _zh,
                      photoJpg: widget.photoJpg,
                      stickerPng: widget.stickerPng,
                    );
                    if (context.mounted) Navigator.pop(context);
                  }),
              const SizedBox(width: 24),
              _circle(icon: Icons.close, size: 58, onTap: () => Navigator.pop(context)),
            ]),
            const SizedBox(height: 18),
            GestureDetector(
              onTap: _editWord,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                decoration: BoxDecoration(color: kChip, borderRadius: BorderRadius.circular(22)),
                child: const Text('和你认识的名称不一样？点这里改一下',
                    style: TextStyle(fontSize: 13, color: kSub)),
              ),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _circle(
      {String? label,
      IconData? icon,
      required double size,
      bool filled = false,
      VoidCallback? onTap}) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: filled ? kAccent : kCard,
          shape: BoxShape.circle,
          border: Border.all(color: filled ? kAccent : kLine),
          boxShadow: [
            BoxShadow(
                color: Colors.black.withOpacity(0.05), blurRadius: 10, offset: const Offset(0, 4))
          ],
        ),
        alignment: Alignment.center,
        child: icon != null
            ? Icon(icon, size: size * 0.44, color: filled ? Colors.white : kInk)
            : Text(label ?? '',
                style: TextStyle(fontSize: 12, color: filled ? Colors.white : kInk)),
      ),
    );
  }

  Future<void> _editWord() async {
    final wc = TextEditingController(text: _word);
    final zc = TextEditingController(text: _zh ?? '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: kCard,
        title: const Text('改一下', style: TextStyle(fontSize: 17)),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: wc, decoration: const InputDecoration(labelText: '英语单词')),
          TextField(controller: zc, decoration: const InputDecoration(labelText: '中文（可不填）')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('算了')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('就这个')),
        ],
      ),
    );
    if (ok == true) {
      setState(() {
        _word = wc.text.trim().isEmpty ? _word : wc.text.trim();
        _zh = zc.text.trim().isEmpty ? null : zc.text.trim();
      });
    }
  }
}
