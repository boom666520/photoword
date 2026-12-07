import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:tflite_flutter/tflite_flutter.dart';

class WordGuess {
  WordGuess(this.word, this.zh, this.prob);
  final String word;
  final String? zh;
  final double prob;
}

/// 端上识别：MobileNet V1（ImageNet 1000 类）。词表里没有电脑鼠标、保温杯这些，
/// 所以结果常常只是"最像的那个"，产品里一定要允许用户改。
class Classifier {
  Interpreter? _it;
  List<String> _labels = [];
  Map<String, String> _zh = {};

  late final List<List<List<List<int>>>> _input = List.generate(
      1, (_) => List.generate(224, (_) => List.generate(224, (_) => List.filled(3, 0))));
  late final List<List<int>> _output = List.generate(1, (_) => List.filled(1001, 0));

  double _scale = 1 / 256;
  int _zero = 0;
  bool _inputUint8 = true;

  Future<void> load() async {
    _it = await Interpreter.fromAsset('assets/mobilenet.tflite');
    final raw = await rootBundle.loadString('assets/labels.txt');
    _labels = raw
        .split('\n')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty && !e.startsWith('-----'))
        .toList();
    final zhRaw = await rootBundle.loadString('assets/zh.json');
    _zh = (jsonDecode(zhRaw) as Map).map((k, v) => MapEntry(k as String, v as String));

    final outTensor = _it!.getOutputTensor(0);
    _scale = outTensor.params.scale;
    _zero = outTensor.params.zeroPoint;
    _inputUint8 = _it!.getInputTensor(0).type == TensorType.uint8;
  }

  void close() {
    _it?.close();
    _it = null;
  }

  List<WordGuess> classify(img.Image image, {int topK = 5}) {
    final it = _it;
    if (it == null) return [];
    final resized = img.copyResize(image, width: 224, height: 224);
    final bytes = resized.getBytes(order: img.ChannelOrder.rgb);
    for (var y = 0; y < 224; y++) {
      for (var x = 0; x < 224; x++) {
        final p = (y * 224 + x) * 3;
        if (_inputUint8) {
          _input[0][y][x][0] = bytes[p];
          _input[0][y][x][1] = bytes[p + 1];
          _input[0][y][x][2] = bytes[p + 2];
        } else {
          _input[0][y][x][0] = ((bytes[p] - 127.5) / 127.5).round();
          _input[0][y][x][1] = ((bytes[p + 1] - 127.5) / 127.5).round();
          _input[0][y][x][2] = ((bytes[p + 2] - 127.5) / 127.5).round();
        }
      }
    }
    it.run(_input, _output);

    final scored = <MapEntry<int, double>>[];
    for (var i = 1; i < _output[0].length; i++) {
      scored.add(MapEntry(i, (_output[0][i] - _zero) * _scale));
    }
    scored.sort((a, b) => b.value.compareTo(a.value));

    final out = <WordGuess>[];
    for (final e in scored) {
      if (out.length >= topK || e.value < 0.01) break;
      final label = e.key < _labels.length ? _labels[e.key] : 'unknown';
      final word = label.split(',').first.trim();
      out.add(WordGuess(word, _zh[word], e.value));
    }
    return out;
  }
}
