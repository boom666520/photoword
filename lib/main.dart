import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';

import 'services/classifier.dart';
import 'services/cutout.dart';
import 'services/store.dart';

// iOS 系统色 + 品牌米白
const kBg = Color(0xFFF7F4EE);
const kCard = Color(0xFFFFFFFF);
const kInk = Color(0xFF1C1C1E);
const kSub = Color(0xFF8A8A8E);
const kAccent = Color(0xFF4F7A62);
const kLine = Color(0xFFE8E3D9);
const kBody = Color(0xFF6C6C70);

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Store.instance.init();
  runApp(const PhotoWordApp());
}

class PhotoWordApp extends StatelessWidget {
  const PhotoWordApp({super.key});

  @override
  Widget build(BuildContext context) {
    return CupertinoApp(
      title: '拍词',
      debugShowCheckedModeBanner: false,
      theme: const CupertinoThemeData(
        brightness: Brightness.light,
        primaryColor: kAccent,
        scaffoldBackgroundColor: kBg,
        barBackgroundColor: kBg,
        textTheme: CupertinoTextThemeData(
          primaryColor: kInk,
          textStyle: TextStyle(fontSize: 17, color: kInk, letterSpacing: -0.2),
        ),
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
    HapticFeedback.lightImpact();
    final source = await showCupertinoModalPopup<ImageSource>(
      context: context,
      builder: (ctx) => CupertinoActionSheet(
        title: const Text('把眼前的东西撕下来'),
        message: const Text('拍下来，它就变成一张贴纸单词卡'),
        actions: [
          CupertinoActionSheetAction(
            onPressed: () => Navigator.pop(ctx, ImageSource.camera),
            child: const Text('拍一张'),
          ),
          CupertinoActionSheetAction(
            onPressed: () => Navigator.pop(ctx, ImageSource.gallery),
            child: const Text('从相册选'),
          ),
        ],
        cancelButton: CupertinoActionSheetAction(
          isDefaultAction: true,
          onPressed: () => Navigator.pop(ctx),
          child: const Text('取消'),
        ),
      ),
    );
    if (source == null) return;
    await _runPipeline(source);
  }

  Future<void> _runPipeline(ImageSource source) async {
    final picked = await _picker.pickImage(
        source: source, maxWidth: 1600, maxHeight: 1600, imageQuality: 90);
    if (picked == null) return;
    setState(() => _busy = true);
    await Future.delayed(const Duration(milliseconds: 60));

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
    HapticFeedback.mediumImpact();
    await Navigator.of(context).push(CupertinoPageRoute(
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
    return ColoredBox(
      color: kBg,
      child: Stack(children: [
        IndexedStack(index: _tab, children: [
          WallPage(onShoot: _shoot),
          const ReviewPage(),
        ]),
        if (_busy)
          Positioned.fill(
            child: ColoredBox(
              color: kBg,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const CupertinoActivityIndicator(radius: 13, color: kAccent),
                  const SizedBox(height: 18),
                  Text('正在把它撕下来…',
                      style: TextStyle(fontSize: 14, color: kSub, letterSpacing: -0.1)),
                ],
              ),
            ),
          ),
        _bottomBar(context),
      ]),
    );
  }

  Widget _bottomBar(BuildContext context) {
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: Container(
        padding: EdgeInsets.only(
            top: 10, bottom: MediaQuery.of(context).padding.bottom + 8),
        decoration: BoxDecoration(
          color: kBg.withOpacity(0.94),
          border: const Border(top: BorderSide(color: kLine, width: 0.5)),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            _tabItem(CupertinoIcons.square_grid_2x2, '词墙', 0),
            _shutter(),
            _tabItem(CupertinoIcons.rectangle_on_rectangle_angled, '复习', 1),
          ],
        ),
      ),
    );
  }

  Widget _tabItem(IconData icon, String label, int index) {
    final active = _tab == index;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        HapticFeedback.selectionClick();
        setState(() => _tab = index);
      },
      child: SizedBox(
        width: 84,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 24, color: active ? kAccent : const Color(0xFFB0ADA6)),
          const SizedBox(height: 3),
          Text(label,
              style: TextStyle(
                  fontSize: 10,
                  height: 1.1,
                  color: active ? kAccent : const Color(0xFFB0ADA6))),
        ]),
      ),
    );
  }

  Widget _shutter() {
    return GestureDetector(
      onTap: _shoot,
      child: Container(
        width: 70,
        height: 70,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: kAccent.withOpacity(0.22), width: 3.5),
        ),
        child: Center(
          child: Container(
            width: 57,
            height: 57,
            decoration: BoxDecoration(
              color: _ready ? kAccent : const Color(0xFFBFC7C1),
              shape: BoxShape.circle,
            ),
            child: const Icon(CupertinoIcons.camera_fill,
                color: CupertinoColors.white, size: 24),
          ),
        ),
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
    return CupertinoPageScaffold(
      backgroundColor: kBg,
      child: CustomScrollView(
        physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
        slivers: [
          CupertinoSliverNavigationBar(
            largeTitle: const Text('拍词',
                style: TextStyle(
                    fontSize: 34, fontWeight: FontWeight.w700, letterSpacing: -0.6)),
            backgroundColor: kBg.withOpacity(0.92),
            border: const Border(bottom: BorderSide(color: Color(0x11000000), width: 0.5)),
            trailing: Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Text('${words.length} 张 · ${Store.instance.streak} 天',
                  style: const TextStyle(fontSize: 12, color: kSub)),
            ),
          ),
          if (words.isEmpty)
            const SliverFillRemaining(
              hasScrollBody: false,
              child: Padding(
                padding: EdgeInsets.only(bottom: 120),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text('墙上还空着',
                        style: TextStyle(
                            fontSize: 19,
                            fontWeight: FontWeight.w600,
                            color: kInk,
                            letterSpacing: -0.3)),
                    SizedBox(height: 8),
                    Text('点下面的绿圆钮，把眼前的东西撕下来',
                        style: TextStyle(fontSize: 14, color: kSub)),
                  ],
                ),
              ),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(14, 6, 14, 130),
              sliver: SliverGrid(
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 2,
                  mainAxisSpacing: 6,
                  crossAxisSpacing: 6,
                  childAspectRatio: 0.82,
                ),
                delegate: SliverChildBuilderDelegate(
                  (ctx, i) => _cell(context, words[i], i),
                  childCount: words.length,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _cell(BuildContext context, WordEntry e, int i) {
    final file = File(e.hasSticker ? e.stickerPath : e.photoPath);
    final angle = ((i * 37) % 9 - 4) * 0.010;
    return GestureDetector(
      onTap: () {
        HapticFeedback.selectionClick();
        _speak(e.word);
      },
      onLongPress: () {
        HapticFeedback.mediumImpact();
        _menu(context, e);
      },
      child: Transform.rotate(
        angle: angle,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Expanded(
            child: Center(
              child: file.existsSync()
                  ? Image.file(file, fit: BoxFit.contain)
                  : const SizedBox.shrink(),
            ),
          ),
          const SizedBox(height: 2),
          Text(e.word,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12.5, color: kInk, letterSpacing: -0.2)),
        ]),
      ),
    );
  }

  void _menu(BuildContext context, WordEntry e) {
    showCupertinoModalPopup(
      context: context,
      builder: (ctx) => CupertinoActionSheet(
        title: Text(e.word, style: const TextStyle(fontWeight: FontWeight.w600)),
        message: Text(e.zh ?? '（还没有中文对照）'),
        actions: [
          CupertinoActionSheetAction(
            onPressed: () {
              Navigator.pop(ctx);
              _speak(e.word);
            },
            child: const Text('听发音'),
          ),
          CupertinoActionSheetAction(
            isDestructiveAction: true,
            onPressed: () async {
              Navigator.pop(ctx);
              await Store.instance.remove(e);
              if (mounted) setState(() {});
            },
            child: const Text('删掉这张'),
          ),
        ],
        cancelButton: CupertinoActionSheetAction(
          isDefaultAction: true,
          onPressed: () => Navigator.pop(ctx),
          child: const Text('取消'),
        ),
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
    return CupertinoPageScaffold(
      backgroundColor: kBg,
      child: CustomScrollView(
        physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
        slivers: [
          CupertinoSliverNavigationBar(
            largeTitle: const Text('复习',
                style: TextStyle(
                    fontSize: 34, fontWeight: FontWeight.w700, letterSpacing: -0.6)),
            backgroundColor: kBg.withOpacity(0.92),
            border: const Border(bottom: BorderSide(color: Color(0x11000000), width: 0.5)),
            trailing: due.isEmpty
                ? null
                : Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: Text('还剩 ${math.max(0, due.length - _index)} 张',
                        style: const TextStyle(fontSize: 12, color: kSub)),
                  ),
          ),
          SliverFillRemaining(
            hasScrollBody: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 130),
              child: due.isEmpty ? _empty() : _card(due[math.min(_index, due.length - 1)]),
            ),
          ),
        ],
      ),
    );
  }

  Widget _empty() {
    return const Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text('今天没有要复习的',
            style: TextStyle(
                fontSize: 19,
                fontWeight: FontWeight.w600,
                color: kInk,
                letterSpacing: -0.3)),
        SizedBox(height: 8),
        Text('去撕几张新的吧', style: TextStyle(fontSize: 14, color: kSub)),
      ],
    );
  }

  Widget _card(WordEntry e) {
    return Column(children: [
      Expanded(
        child: GestureDetector(
          onTap: () {
            HapticFeedback.selectionClick();
            setState(() => _flipped = !_flipped);
          },
          behavior: HitTestBehavior.opaque,
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 220),
            child: _flipped ? _back(e) : _front(e),
          ),
        ),
      ),
      const SizedBox(height: 12),
      Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
        _gradeBtn('忘了', 0, e, const Color(0xFFD9695F)),
        _gradeBtn('再看看', 1, e, const Color(0xFFC79A4A)),
        _gradeBtn('记住了', 2, e, kAccent),
      ]),
    ]);
  }

  Widget _front(WordEntry e) {
    final f = File(e.hasSticker ? e.stickerPath : e.photoPath);
    return Column(
        key: const ValueKey('f'),
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Expanded(
              child: Center(
                  child:
                      f.existsSync() ? Image.file(f, fit: BoxFit.contain) : const SizedBox())),
          const SizedBox(height: 10),
          const Text('轻点翻面', style: TextStyle(fontSize: 12, color: kSub)),
        ]);
  }

  Widget _back(WordEntry e) {
    return Column(
        key: const ValueKey('b'),
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 10),
            decoration: BoxDecoration(
                color: kCard,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: kLine, width: 0.5)),
            child: Text(e.word,
                style: const TextStyle(
                    fontSize: 32,
                    fontWeight: FontWeight.w600,
                    color: kInk,
                    letterSpacing: -0.5)),
          ),
          const SizedBox(height: 12),
          Text(e.zh ?? '', style: const TextStyle(fontSize: 16, color: kSub)),
          const SizedBox(height: 18),
          Text('Look at this ${e.word}!',
              style: const TextStyle(fontSize: 15, color: kBody, letterSpacing: -0.1)),
        ]);
  }

  Widget _gradeBtn(String text, int quality, WordEntry e, Color tint) {
    return GestureDetector(
      onTap: () async {
        HapticFeedback.mediumImpact();
        await Store.instance.grade(e, quality);
        if (!mounted) return;
        setState(() {
          _flipped = false;
          _index = _index + 1;
        });
      },
      child: Container(
        width: 96,
        padding: const EdgeInsets.symmetric(vertical: 13),
        decoration: BoxDecoration(
            color: kCard,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: tint.withOpacity(0.35), width: 1)),
        child: Text(text,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 14, color: tint, fontWeight: FontWeight.w500)),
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
    return CupertinoPageScaffold(
      backgroundColor: kBg,
      navigationBar: CupertinoNavigationBar(
        middle:
            const Text('新贴纸', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
        backgroundColor: kBg.withOpacity(0.94),
        border: const Border(bottom: BorderSide(color: Color(0x11000000), width: 0.5)),
        leading: CupertinoButton(
          padding: EdgeInsets.zero,
          onPressed: () => Navigator.pop(context),
          child: const Icon(CupertinoIcons.xmark, size: 20, color: kInk),
        ),
      ),
      child: SafeArea(
        child: SingleChildScrollView(
          physics: const BouncingScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
          child: Column(children: [
            SizedBox(
              height: 300,
              child: Center(
                child: TweenAnimationBuilder<double>(
                  tween: Tween(begin: 0, end: 1),
                  duration: const Duration(milliseconds: 420),
                  curve: Curves.easeOutBack,
                  builder: (_, v, child) => Transform.scale(
                    scale: 0.76 + 0.24 * v,
                    child: Transform.rotate(
                        angle: (-10 + 7 * v) * math.pi / 180, child: child),
                  ),
                  child: widget.stickerPng != null
                      ? Image.memory(widget.stickerPng!, fit: BoxFit.contain)
                      : ClipRRect(
                          borderRadius: BorderRadius.circular(12),
                          child: Image.memory(widget.photoJpg, fit: BoxFit.contain)),
                ),
              ),
            ),
            const SizedBox(height: 2),
            Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              Flexible(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 9),
                  decoration: BoxDecoration(
                      color: kCard,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: kLine, width: 0.5)),
                  child: Text(_word,
                      maxLines: 2,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                          fontSize: 27,
                          fontWeight: FontWeight.w600,
                          color: kInk,
                          letterSpacing: -0.5)),
                ),
              ),
              const SizedBox(width: 8),
              _round(
                  icon: CupertinoIcons.speaker_2_fill,
                  size: 44,
                  onTap: () {
                    HapticFeedback.selectionClick();
                    _tts.speak(_word);
                  }),
            ]),
            const SizedBox(height: 12),
            Text(_zh ?? '（还没有中文对照）',
                style: const TextStyle(fontSize: 15, color: kSub)),
            const SizedBox(height: 18),
            SizedBox(
              height: 34,
              child: ListView(
                scrollDirection: Axis.horizontal,
                physics: const BouncingScrollPhysics(),
                children: widget.guesses
                    .map((g) => Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: GestureDetector(
                            onTap: () {
                              HapticFeedback.selectionClick();
                              setState(() {
                                _word = g.word;
                                _zh = g.zh;
                              });
                            },
                            child: Container(
                              alignment: Alignment.center,
                              padding: const EdgeInsets.symmetric(horizontal: 15),
                              decoration: BoxDecoration(
                                  color: kCard,
                                  borderRadius: BorderRadius.circular(17),
                                  border: Border.all(color: kLine, width: 0.5)),
                              child: Text(
                                  g.zh == null ? g.word : '${g.word} · ${g.zh}',
                                  style: const TextStyle(fontSize: 12.5, color: kBody)),
                            ),
                          ),
                        ))
                    .toList(),
              ),
            ),
            const SizedBox(height: 16),
            Text('Look at this $_word! · Can you say "$_word"?',
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 15, color: kBody, height: 1.45)),
            const SizedBox(height: 26),
            Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              _round(
                  icon: CupertinoIcons.arrow_counterclockwise,
                  size: 58,
                  onTap: () => Navigator.pop(context)),
              const SizedBox(width: 26),
              _round(
                  icon: CupertinoIcons.checkmark_alt,
                  size: 72,
                  filled: true,
                  onTap: () async {
                    HapticFeedback.mediumImpact();
                    await Store.instance.add(
                      word: _word,
                      zh: _zh,
                      photoJpg: widget.photoJpg,
                      stickerPng: widget.stickerPng,
                    );
                    if (context.mounted) Navigator.pop(context);
                  }),
              const SizedBox(width: 26),
              _round(
                  icon: CupertinoIcons.xmark,
                  size: 58,
                  onTap: () => Navigator.pop(context)),
            ]),
            const SizedBox(height: 20),
            CupertinoButton(
              padding: EdgeInsets.zero,
              onPressed: _editWord,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 11),
                decoration: BoxDecoration(
                    color: kCard,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: kLine, width: 0.5)),
                child: const Text('和你认识的名称不一样？点这里改一下',
                    style: TextStyle(fontSize: 13, color: kSub)),
              ),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _round(
      {IconData? icon, required double size, bool filled = false, VoidCallback? onTap}) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: filled ? kAccent : kCard,
          shape: BoxShape.circle,
          border: Border.all(color: filled ? kAccent : kLine, width: filled ? 0 : 0.5),
          boxShadow: filled
              ? [
                  BoxShadow(
                      color: kAccent.withOpacity(0.22),
                      blurRadius: 14,
                      offset: const Offset(0, 5))
                ]
              : null,
        ),
        alignment: Alignment.center,
        child: Icon(icon, size: size * 0.42, color: filled ? CupertinoColors.white : kInk),
      ),
    );
  }

  Future<void> _editWord() async {
    final wc = TextEditingController(text: _word);
    final zc = TextEditingController(text: _zh ?? '');
    final ok = await showCupertinoDialog<bool>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: const Text('改一下'),
        content: Padding(
          padding: const EdgeInsets.only(top: 14),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            CupertinoTextField(
              controller: wc,
              placeholder: '英语单词',
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                  color: const Color(0xFFF2F2F7), borderRadius: BorderRadius.circular(8)),
            ),
            const SizedBox(height: 8),
            CupertinoTextField(
              controller: zc,
              placeholder: '中文（可不填）',
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                  color: const Color(0xFFF2F2F7), borderRadius: BorderRadius.circular(8)),
            ),
          ]),
        ),
        actions: [
          CupertinoDialogAction(
              isDefaultAction: true,
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('算了')),
          CupertinoDialogAction(
              isDefaultAction: true,
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('就这个')),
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
