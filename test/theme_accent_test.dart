import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:playlist_admin/models/config_model.dart';
import 'package:playlist_admin/widgets/dark_theme.dart';

void main() {
  group('R43 主燈色自選', () {
    test('config round-trip：theme_accent 讀寫一致', () {
      final cfg = AppConfig.fromJson(<String, dynamic>{'theme_accent': 'purple'});
      expect(cfg.themeAccent, 'purple');
      expect(cfg.toJson()['theme_accent'], 'purple');
    });

    test('預設 green（缺欄位回退）', () {
      expect(AppConfig.fromJson(<String, dynamic>{}).themeAccent, 'green');
      final cfg = AppConfig(basePath: '', language: 'zh-TW');
      expect(cfg.themeAccent, 'green');
    });

    test('切換 accentName 改變 accent 全家族', () {
      AppColors.accentName = 'purple';
      expect(AppColors.accent, const Color(0xFFA78BFA));
      expect(AppColors.accentHover, const Color(0xFFC4B0FF));
      expect(AppColors.accentPress, const Color(0xFF8B5CF6));
      expect(AppColors.accentInk, const Color(0xFF14102B));
      // 主燈色當文字色時（深色模式直接用主色）
      AppColors.brightness = Brightness.dark;
      expect(AppColors.accentText, const Color(0xFFA78BFA));
      // 淺色模式用各配色的加深版
      AppColors.brightness = Brightness.light;
      expect(AppColors.accentText, const Color(0xFF6D28D9));
      AppColors.brightness = Brightness.dark;
      // success 沿用主燈
      expect(AppColors.success, const Color(0xFFA78BFA));
      AppColors.accentName = 'green';
      expect(AppColors.accent, const Color(0xFF1DB954));
    });

    test('未知名稱回退 green（不把垃圾當色票）', () {
      AppColors.accentName = 'nonexistent';
      expect(AppColors.accent, const Color(0xFF1DB954));
      expect(AppColors.accentHover, const Color(0xFF1ED760));
      AppColors.accentName = 'green';
    });

    test('五個選項與標籤一一對應', () {
      expect(AppColors.accentOptions.keys.toSet(),
          {'green', 'cyan', 'ice', 'purple', 'gold'});
      for (final k in AppColors.accentOptions.keys) {
        expect(AppColors.accentLabels.containsKey(k), isTrue, reason: k);
      }
      // 圖表色序第一色跟隨主燈
      AppColors.accentName = 'gold';
      expect(AppColors.chartSeries.first, const Color(0xFFF0C35A));
      AppColors.accentName = 'green';
    });
  });
}
