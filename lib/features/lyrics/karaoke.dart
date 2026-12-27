import 'dart:math' as math;

import 'package:flutter/material.dart';

/// 卡拉 OK 逐字填充（R35，對標 Spotube v6.3.0 的 Animated word-synced lyrics）。
///
/// 資料來源（WordLyricsService 的 MxWord）只有 startMs——字的「時長」
/// 由下一字起點（或行終點）推得。填色策略：
/// - 短字（間距 < maxFillMs）：按實際演唱節奏填（progress 線性走完）
/// - 長間隙（停頓/行尾）：最多填 [maxFillMs]，避免一個字拖 2 秒才亮完
/// - 已唱過 → 1.0；未到 → 0.0
double wordProgress({
  required int wordStartMs,
  required int wordEndMs,
  required int positionMs,
  int maxFillMs = 400,
  int minFillMs = 60,
}) {
  if (positionMs <= wordStartMs) return 0.0;
  if (positionMs >= wordEndMs) return 1.0;
  final span = (wordEndMs - wordStartMs).clamp(minFillMs, maxFillMs);
  return ((positionMs - wordStartMs) / span).clamp(0.0, 1.0);
}

/// 單字的漸進填色 widget：
/// - 底層 = 未填色文字；上層 = 填色文字，用 ClipRect 依 [progress] 從左裁到右
/// - [progress] 每個 tick（150ms）步進一次；TweenAnimationBuilder 把步進
///   補間成連續動畫——不需要提高 tick 頻率就能平滑。
/// - 進行中（0 < p < 1）的字帶 [bounceScale] 微彈（1.0 → 1.06 → 1.0）。
class KaraokeWord extends StatelessWidget {
  final String text;
  final double progress;
  final TextStyle baseStyle;
  final TextStyle fillStyle;
  final double bounceScale;

  const KaraokeWord({
    super.key,
    required this.text,
    required this.progress,
    required this.baseStyle,
    required this.fillStyle,
    this.bounceScale = 1.06,
  });

  @override
  Widget build(BuildContext context) {
    final p = progress.clamp(0.0, 1.0);
    return TweenAnimationBuilder<double>(
      tween: Tween(end: p),
      duration: const Duration(milliseconds: 150),
      curve: Curves.linear,
      builder: (context, value, _) {
        // 微彈：進行中的字（0 < value < 1）在中段最大。
        final bump = (value > 0.0 && value < 1.0)
            ? math.sin(value * math.pi) * (bounceScale - 1.0)
            : 0.0;
        return Transform.scale(
          alignment: Alignment.bottomCenter,
          scale: 1.0 + bump,
          child: Stack(
            children: [
              Text(text, style: baseStyle),
              if (value > 0.0)
                ClipRect(
                  clipper: _ProgressClip(value),
                  child: Text(text, style: fillStyle),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _ProgressClip extends CustomClipper<Rect> {
  final double progress;
  const _ProgressClip(this.progress);

  @override
  Rect getClip(Size size) {
    final w = size.width * progress.clamp(0.0, 1.0);
    return Rect.fromLTWH(0, 0, w, size.height);
  }

  @override
  bool shouldReclip(_ProgressClip old) => old.progress != progress;
}
