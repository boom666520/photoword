import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// 一张贴纸 + 它的复习状态（简版 SM-2）。
class WordEntry {
  WordEntry({
    required this.word,
    this.zh,
    required this.photoPath,
    required this.stickerPath,
    required this.createdAt,
    this.dueAt,
    this.interval = 0,
    this.reps = 0,
    this.ease = 2.5,
  });

  String word;
  String? zh;
  String photoPath;
  String stickerPath;
  int createdAt;
  int? dueAt;
  int interval;
  int reps;
  double ease;

  bool get hasSticker => stickerPath.isNotEmpty;
  bool get due => (dueAt ?? 0) <= DateTime.now().millisecondsSinceEpoch;

  Map<String, dynamic> toJson() => {
        'word': word,
        'zh': zh,
        'photo': photoPath,
        'sticker': stickerPath,
        'created': createdAt,
        'due': dueAt,
        'interval': interval,
        'reps': reps,
        'ease': ease,
      };

  factory WordEntry.fromJson(Map<String, dynamic> j) => WordEntry(
        word: j['word'] as String,
        zh: j['zh'] as String?,
        photoPath: j['photo'] as String,
        stickerPath: j['sticker'] as String? ?? '',
        createdAt: j['created'] as int? ?? 0,
        dueAt: j['due'] as int?,
        interval: j['interval'] as int? ?? 0,
        reps: j['reps'] as int? ?? 0,
        ease: (j['ease'] as num?)?.toDouble() ?? 2.5,
      );
}

/// 词库落在 App 自己的目录里，不上传任何东西。
class Store {
  Store._();
  static final Store instance = Store._();

  final List<WordEntry> words = [];
  late Directory root;
  late Directory media;

  Future<void> init() async {
    final docs = await getApplicationDocumentsDirectory();
    root = docs;
    media = Directory('${docs.path}/media');
    if (!await media.exists()) await media.create(recursive: true);
    final f = File('${docs.path}/words.json');
    if (await f.exists()) {
      try {
        final raw = jsonDecode(await f.readAsString());
        for (final e in (raw as List)) {
          words.add(WordEntry.fromJson(Map<String, dynamic>.from(e as Map)));
        }
      } catch (_) {}
    }
  }

  Future<void> save() async {
    final f = File('${root.path}/words.json');
    await f.writeAsString(jsonEncode(words.map((e) => e.toJson()).toList()));
  }

  /// 收下一张新贴纸。
  Future<WordEntry> add({
    required String word,
    String? zh,
    required List<int> photoJpg,
    List<int>? stickerPng,
  }) async {
    final ts = DateTime.now().millisecondsSinceEpoch;
    final photo = File('${media.path}/s_$ts.jpg');
    await photo.writeAsBytes(photoJpg);
    var stickerPath = '';
    if (stickerPng != null) {
      final st = File('${media.path}/k_$ts.png');
      await st.writeAsBytes(stickerPng);
      stickerPath = st.path;
    }
    final entry = WordEntry(
      word: word,
      zh: zh,
      photoPath: photo.path,
      stickerPath: stickerPath,
      createdAt: ts,
      dueAt: ts,
    );
    words.insert(0, entry);
    await save();
    return entry;
  }

  Future<void> remove(WordEntry e) async {
    words.remove(e);
    await save();
  }

  Future<void> updateWord(WordEntry e, String word, String? zh) async {
    e.word = word;
    e.zh = zh;
    await save();
  }

  /// 复习结果：忘了 / 再看看 / 记住了。
  Future<void> grade(WordEntry e, int quality) async {
    // quality: 0 = 忘了, 1 = 再看看, 2 = 记住了
    if (quality == 0) {
      e.interval = 0;
      e.reps = 0;
      e.ease = (e.ease - 0.2).clamp(1.3, 2.8);
      e.dueAt = DateTime.now().add(const Duration(minutes: 10)).millisecondsSinceEpoch;
    } else {
      e.reps += 1;
      if (quality == 1) {
        e.ease = (e.ease - 0.05).clamp(1.3, 2.8);
        e.interval = e.interval == 0 ? 1 : (e.interval * 1.2).round();
      } else {
        e.ease = (e.ease + 0.08).clamp(1.3, 2.8);
        e.interval = e.interval == 0 ? 2 : (e.interval * e.ease).round();
      }
      e.dueAt = DateTime.now().add(Duration(days: e.interval.clamp(1, 365))).millisecondsSinceEpoch;
    }
    await save();
  }

  List<WordEntry> get dueList => words.where((e) => e.due).toList();

  int get streak {
    if (words.isEmpty) return 0;
    final days = words.map((e) {
      final d = DateTime.fromMillisecondsSinceEpoch(e.createdAt);
      return DateTime(d.year, d.month, d.day);
    }).toSet();
    var n = 0;
    var day = DateTime.now();
    day = DateTime(day.year, day.month, day.day);
    while (days.contains(day)) {
      n++;
      day = day.subtract(const Duration(days: 1));
    }
    return n;
  }
}
