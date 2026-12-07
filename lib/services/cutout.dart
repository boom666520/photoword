import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:tflite_flutter/tflite_flutter.dart';

/// 端上抠图：U2Netp（4.4MB，320×320）+ 两遍精修 + 模切贴纸合成。
/// 和安卓版同一套算法，只是换了语言。
class CutoutResult {
  CutoutResult(this.stickerPng, this.box, this.solidRatio);
  final Uint8List stickerPng;

  /// 主体框，归一化 0–1（正方形），给识别做前置裁切。
  final List<double>? box;
  final double solidRatio;
}

class Cutout {
  static const int S = 320;
  static const int maxOut = 1000;

  Interpreter? _it;
  late final List<List<List<List<double>>>> _input;
  late final List<List<List<List<double>>>> _output;

  Cutout() {
    _input = List.generate(
        1, (_) => List.generate(S, (_) => List.generate(S, (_) => List.filled(3, 0.0))));
    _output = List.generate(
        1, (_) => List.generate(1, (_) => List.generate(S, (_) => List.filled(S, 0.0))));
  }

  Future<void> load() async {
    final options = InterpreterOptions()..threads = 4;
    _it = await Interpreter.fromAsset('assets/u2netp.tflite', options: options);
  }

  void close() {
    _it?.close();
    _it = null;
  }

  /// 返回模切贴纸；认不出主体返回 null（调用方退回方形贴纸）。
  CutoutResult? apply(img.Image source) {
    final it = _it;
    if (it == null) return null;
    try {
      final coarse = _softMask(it, source);
      if (coarse == null) return null;

      final rawBox = _boxPixels(coarse);
      final box = _squareBox(rawBox);
      Uint8List? refine;
      if (box != null) {
        final crop = _cropOf(source, box);
        if (crop != null) refine = _softMask(it, crop);
      }

      final sw = source.width, sh = source.height;
      final k = math.min(1.0, maxOut / math.max(sw, sh));
      final ow = math.max(1, (sw * k).round());
      final oh = math.max(1, (sh * k).round());

      final alpha = Uint8List(ow * oh);
      _pasteScaled(coarse, S, S, alpha, ow, oh, 0, 0, ow, oh, minMode: false);
      if (refine != null && box != null) {
        final x0 = (box[0] * ow / S).round();
        final y0 = (box[1] * oh / S).round();
        final x1 = (box[2] * ow / S).round();
        final y1 = (box[3] * oh / S).round();
        _pasteScaled(refine, S, S, alpha, ow, oh, x0, y0, x1, y1, minMode: true);
      }

      var solid = 0;
      for (final v in alpha) {
        if (v > 128) solid++;
      }
      final ratio = solid / alpha.length;
      if (ratio < 0.02 || ratio > 0.97) return null;

      final r = math.max(7, (math.min(ow, oh) * 0.016).round());
      final outline = _maxFilter(alpha, ow, oh, r);
      final png = _compose(source, alpha, outline, ow, oh);
      return CutoutResult(png, _boxOf(alpha, ow, oh), ratio);
    } catch (_) {
      return null;
    }
  }

  // ------------------------------------------------------------------ 蒙版

  Uint8List? _softMask(Interpreter it, img.Image image) {
    final small = img.copyResize(image,
        width: S, height: S, interpolation: img.Interpolation.linear);
    final bytes = small.getBytes(order: img.ChannelOrder.rgb);
    for (var y = 0; y < S; y++) {
      for (var x = 0; x < S; x++) {
        final p = (y * S + x) * 3;
        _input[0][y][x][0] = (bytes[p] / 255 - 0.485) / 0.229;
        _input[0][y][x][1] = (bytes[p + 1] / 255 - 0.456) / 0.224;
        _input[0][y][x][2] = (bytes[p + 2] / 255 - 0.406) / 0.225;
      }
    }
    it.runForMultipleInputs([_input], {0: _output});

    var lo = double.infinity, hi = -double.infinity;
    for (var y = 0; y < S; y++) {
      for (var x = 0; x < S; x++) {
        final v = _output[0][0][y][x];
        if (v < lo) lo = v;
        if (v > hi) hi = v;
      }
    }
    if (hi - lo < 0.10) return null;

    final t0 = lo + (hi - lo) * 0.32;
    final t1 = lo + (hi - lo) * 0.66;
    var alpha = Uint8List(S * S);
    for (var y = 0; y < S; y++) {
      for (var x = 0; x < S; x++) {
        var t = (_output[0][0][y][x] - t0) / (t1 - t0);
        if (t < 0) t = 0;
        if (t > 1) t = 1;
        alpha[y * S + x] = (t * 255).round();
      }
    }
    _edgeFade(alpha, math.max(2, S * 3 ~/ 200));

    final keep = _largestParts(alpha, 0.10);
    for (var i = 0; i < alpha.length; i++) {
      if (keep[i] == 0) alpha[i] = 0;
    }
    alpha = _maxFilter(_minFilter(alpha, S, S, 2), S, S, 2);
    return alpha;
  }

  static void _edgeFade(Uint8List alpha, int f) {
    for (var y = 0; y < S; y++) {
      for (var x = 0; x < S; x++) {
        final d = math.min(math.min(x, S - 1 - x), math.min(y, S - 1 - y));
        if (d < f) {
          final i = y * S + x;
          alpha[i] = (alpha[i] * d / f).round();
        }
      }
    }
  }

  /// 只留最大的一块主体 + 体量 ≥ 它 ratio 倍的部分。
  static Uint8List _largestParts(Uint8List alpha, double ratio) {
    final n = S * S;
    final label = Int32List(n);
    final stack = Int32List(n);
    final sizes = <int>[];
    var count = 0;
    for (var i = 0; i < n; i++) {
      if (label[i] != 0 || alpha[i] < 128) continue;
      count++;
      var sp = 0;
      stack[sp++] = i;
      label[i] = count;
      var size = 0;
      while (sp > 0) {
        final p = stack[--sp];
        size++;
        final px = p % S, py = p ~/ S;
        for (var dy = -1; dy <= 1; dy++) {
          for (var dx = -1; dx <= 1; dx++) {
            if (dx == 0 && dy == 0) continue;
            final nx = px + dx, ny = py + dy;
            if (nx < 0 || ny < 0 || nx >= S || ny >= S) continue;
            final q = ny * S + nx;
            if (label[q] != 0 || alpha[q] < 128) continue;
            label[q] = count;
            stack[sp++] = q;
          }
        }
      }
      sizes.add(size);
    }
    final keep = Uint8List(n);
    if (count == 0) return keep;
    var best = 0;
    for (final s in sizes) {
      if (s > best) best = s;
    }
    final minSize = math.max(24, (best * ratio).round());
    for (var i = 0; i < n; i++) {
      final l = label[i];
      if (l != 0 && sizes[l - 1] >= minSize) keep[i] = 255;
    }
    return _maxFilter(keep, S, S, 3);
  }

  static List<int>? _boxPixels(Uint8List alpha) {
    var x0 = S, y0 = S, x1 = -1, y1 = -1;
    for (var y = 0; y < S; y++) {
      for (var x = 0; x < S; x++) {
        if (alpha[y * S + x] < 128) continue;
        if (x < x0) x0 = x;
        if (x > x1) x1 = x;
        if (y < y0) y0 = y;
        if (y > y1) y1 = y;
      }
    }
    if (x1 < 0 || x1 - x0 < 4 || y1 - y0 < 4) return null;
    return [x0, y0, x1 + 1, y1 + 1];
  }

  static List<int>? _squareBox(List<int>? b) {
    if (b == null) return null;
    final cx = (b[0] + b[2]) / 2, cy = (b[1] + b[3]) / 2;
    final side = math.max(b[2] - b[0], b[3] - b[1]) * 1.18;
    final size = math.min(S, side).round();
    final x0 = (cx - side / 2).clamp(0, S - size).round();
    final y0 = (cy - side / 2).clamp(0, S - size).round();
    return [x0, y0, x0 + size, y0 + size];
  }

  static img.Image? _cropOf(img.Image source, List<int> box) {
    final x = (box[0] * source.width / S).round().clamp(0, source.width - 1);
    final y = (box[1] * source.height / S).round().clamp(0, source.height - 1);
    final r = (box[2] * source.width / S).round().clamp(0, source.width);
    final b = (box[3] * source.height / S).round().clamp(0, source.height);
    if (r - x < 16 || b - y < 16) return null;
    return img.copyCrop(source, x: x, y: y, width: r - x, height: b - y);
  }

  static List<double>? _boxOf(Uint8List alpha, int w, int h) {
    var x0 = w, y0 = h, x1 = -1, y1 = -1;
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        if (alpha[y * w + x] < 60) continue;
        if (x < x0) x0 = x;
        if (x > x1) x1 = x;
        if (y < y0) y0 = y;
        if (y > y1) y1 = y;
      }
    }
    if (x1 < 0) return null;
    final cx = (x0 + x1) / 2 / w, cy = (y0 + y1) / 2 / h;
    final side = math.min(
        1.0, math.max(x1 - x0, y1 - y0) / math.max(w, h) * 1.10);
    return [cx - side / 2, cy - side / 2, cx + side / 2, cy + side / 2];
  }

  // ------------------------------------------------------------ 形态学 / 缩放

  static Uint8List _maxFilter(Uint8List src, int w, int h, int r) {
    final tmp = Uint8List(w * h);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        var best = 0;
        final from = math.max(0, x - r), to = math.min(w - 1, x + r);
        for (var k = from; k <= to; k++) {
          final v = src[y * w + k];
          if (v > best) best = v;
        }
        tmp[y * w + x] = best;
      }
    }
    final out = Uint8List(w * h);
    for (var x = 0; x < w; x++) {
      for (var y = 0; y < h; y++) {
        var best = 0;
        final from = math.max(0, y - r), to = math.min(h - 1, y + r);
        for (var k = from; k <= to; k++) {
          final v = tmp[k * w + x];
          if (v > best) best = v;
        }
        out[y * w + x] = best;
      }
    }
    return out;
  }

  static Uint8List _minFilter(Uint8List src, int w, int h, int r) {
    final tmp = Uint8List(w * h);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        var best = 255;
        final from = math.max(0, x - r), to = math.min(w - 1, x + r);
        for (var k = from; k <= to; k++) {
          final v = src[y * w + k];
          if (v < best) best = v;
        }
        tmp[y * w + x] = best;
      }
    }
    final out = Uint8List(w * h);
    for (var x = 0; x < w; x++) {
      for (var y = 0; y < h; y++) {
        var best = 255;
        final from = math.max(0, y - r), to = math.min(h - 1, y + r);
        for (var k = from; k <= to; k++) {
          final v = tmp[k * w + x];
          if (v < best) best = v;
        }
        out[y * w + x] = best;
      }
    }
    return out;
  }

  static void _pasteScaled(Uint8List src, int sw, int sh, Uint8List dst, int dw,
      int dh, int dx0, int dy0, int dx1, int dy1,
      {required bool minMode}) {
    if (dx1 <= dx0 || dy1 <= dy0) return;
    final fx = sw / (dx1 - dx0), fy = sh / (dy1 - dy0);
    for (var y = math.max(0, dy0); y < math.min(dh, dy1); y++) {
      final sy = (y - dy0 + 0.5) * fy - 0.5;
      final y0 = math.max(0, sy.floor()), y1 = math.min(sh - 1, y0 + 1);
      final wy = (sy - y0).clamp(0.0, 1.0);
      for (var x = math.max(0, dx0); x < math.min(dw, dx1); x++) {
        final sx = (x - dx0 + 0.5) * fx - 0.5;
        final x0 = math.max(0, sx.floor()), x1 = math.min(sw - 1, x0 + 1);
        final wx = (sx - x0).clamp(0.0, 1.0);
        final a = src[y0 * sw + x0] * (1 - wx) + src[y0 * sw + x1] * wx;
        final b = src[y1 * sw + x0] * (1 - wx) + src[y1 * sw + x1] * wx;
        final v = (a * (1 - wy) + b * wy).round();
        final i = y * dw + x;
        if (minMode) {
          if (v < dst[i]) dst[i] = v;
        } else {
          dst[i] = v;
        }
      }
    }
  }

  // ------------------------------------------------------------------ 合成

  static Uint8List _compose(
      img.Image source, Uint8List alpha, Uint8List outline, int ow, int oh) {
    final photo = img.copyResize(source,
        width: ow, height: oh, interpolation: img.Interpolation.average);
    final rgb = photo.getBytes(order: img.ChannelOrder.rgb);

    final pad = math.max(12, (math.min(ow, oh) * 0.06).round());
    final outW = ow + pad * 2, outH = oh + pad * 2;

    // 投影：轮廓压低透明度 → 三遍盒式模糊近似高斯
    final shadowBase = Uint8List(ow * oh);
    for (var i = 0; i < shadowBase.length; i++) {
      shadowBase[i] = (outline[i] * 0.235).round();
    }
    final shadow = _boxBlur3(shadowBase, ow, oh, math.max(1, (pad * 0.42).round()));

    final out = Uint8List(outW * outH * 4);
    final shift = (pad * 0.35).round();

    for (var y = 0; y < outH; y++) {
      for (var x = 0; x < outW; x++) {
        final o = (y * outW + x) * 4;
        var ar = 0.0, ag = 0.0, ab = 0.0, aa = 0.0;

        void over(int r, int g, int b, double a) {
          if (a <= 0) return;
          final na = a + aa * (1 - a);
          if (na <= 0) return;
          ar = (r * a + ar * aa * (1 - a)) / na;
          ag = (g * a + ag * aa * (1 - a)) / na;
          ab = (b * a + ab * aa * (1 - a)) / na;
          aa = na;
        }

        // 投影
        final sy = y - shift;
        if (sy >= 0 && sy < oh && x < ow) {
          over(40, 34, 28, shadow[sy * ow + x] / 255);
        }
        // 白边
        final ix = x - pad, iy = y - pad;
        if (ix >= 0 && ix < ow && iy >= 0 && iy < oh) {
          final a = outline[iy * ow + ix];
          if (a > 0) over(255, 255, 255, a / 255);
          final pa = alpha[iy * ow + ix];
          if (pa > 0) {
            final p = (iy * ow + ix) * 3;
            over(rgb[p], rgb[p + 1], rgb[p + 2], pa / 255);
          }
        }

        if (aa > 0) {
          out[o] = ar.round().clamp(0, 255);
          out[o + 1] = ag.round().clamp(0, 255);
          out[o + 2] = ab.round().clamp(0, 255);
          out[o + 3] = (aa * 255).round().clamp(0, 255);
        }
      }
    }

    final image = img.Image.fromBytes(
        width: outW, height: outH, bytes: out.buffer, numChannels: 4);
    return img.encodePng(image, level: 6);
  }

  // 三遍盒式模糊（可分离），近似高斯，半径 r
  static Uint8List _boxBlur3(Uint8List src, int w, int h, int r) {
    var cur = src;
    for (var pass = 0; pass < 3; pass++) {
      cur = _boxBlur(cur, w, h, r);
    }
    return cur;
  }

  static Uint8List _boxBlur(Uint8List src, int w, int h, int r) {
    final tmp = Uint8List(w * h);
    final dst = Uint8List(w * h);
    final span = 2 * r + 1;
    for (var y = 0; y < h; y++) {
      final row = y * w;
      var sum = 0;
      for (var k = -r; k <= r; k++) {
        sum += src[row + k.clamp(0, w - 1)];
      }
      for (var x = 0; x < w; x++) {
        tmp[row + x] = sum ~/ span;
        sum -= src[row + (x - r).clamp(0, w - 1)];
        sum += src[row + (x + r + 1).clamp(0, w - 1)];
      }
    }
    for (var x = 0; x < w; x++) {
      var sum = 0;
      for (var k = -r; k <= r; k++) {
        sum += tmp[k.clamp(0, h - 1) * w + x];
      }
      for (var y = 0; y < h; y++) {
        dst[y * w + x] = sum ~/ span;
        sum -= tmp[(y - r).clamp(0, h - 1) * w + x];
        sum += tmp[(y + r + 1).clamp(0, h - 1) * w + x];
      }
    }
    return dst;
  }
}
