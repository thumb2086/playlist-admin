import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:playlist_admin/widgets/dark_theme.dart';

/// 方向 C「一屋三燈」主題對齊測試：
/// playlist-admin 的產品主燈＝音樂綠（Spotify 綠系），
/// 不是子熙萊姆 `#c8ff5a`、也不是中轉青 `#3dd6f5`。
void main() {
  tearDown(() => AppColors.brightness = Brightness.dark);

  group('AppColors · 方向 C 色票', () {
    test('共用夜色三階與文字', () {
      AppColors.brightness = Brightness.dark;
      expect(AppColors.darkBg, const Color(0xFF0A0B0E));
      expect(AppColors.darkSurface, const Color(0xFF14161D));
      expect(AppColors.darkSurface2, const Color(0xFF1B1E28));
      expect(AppColors.darkLine, const Color(0xFF2A2D3A));
      expect(AppColors.darkText, const Color(0xFFF3F1EC));
      expect(AppColors.darkDim, const Color(0xFFA6A3B3));

      expect(AppColors.bg, AppColors.darkBg);
      expect(AppColors.surface, AppColors.darkSurface);
      expect(AppColors.surfaceLight, AppColors.darkSurface2);
      expect(AppColors.border, AppColors.darkLine);
      expect(AppColors.text, AppColors.darkText);
      expect(AppColors.textSecondary, AppColors.darkDim);
    });

    test('金色是共用品牌／有價值元素色', () {
      expect(AppColors.gold, const Color(0xFFF0C35A));
      expect(AppColors.warning, AppColors.gold);
    });

    test('音樂綠是產品主燈，不是子熙萊姆或中轉青', () {
      const lime = Color(0xFFC8FF5A);
      const cyan = Color(0xFF3DD6F5);
      expect(AppColors.accent, const Color(0xFF1DB954));
      expect(AppColors.accentHover, const Color(0xFF1ED760));
      expect(AppColors.accent, isNot(lime));
      expect(AppColors.accent, isNot(cyan));
      expect(AppColors.accentHover, isNot(lime));
      expect(AppColors.accentHover, isNot(cyan));
      expect(AppColors.gold, isNot(lime));
      expect(AppColors.gold, isNot(cyan));
    });

    test('語意色：錯誤紅與成功音樂綠', () {
      expect(AppColors.error, const Color(0xFFFB7185));
      expect(AppColors.danger, const Color(0xFFFB7185));
      expect(AppColors.success, AppColors.accent);
    });

    test('主燈填色上的文字色為深墨色且對比 ≥ 4.5:1', () {
      expect(AppColors.accentInk, const Color(0xFF06121F));
      final contrast = _contrastRatio(AppColors.accent, AppColors.accentInk);
      expect(contrast, greaterThanOrEqualTo(4.5));
    });

    test('淺色變體是淺色，不是方向 C 深色', () {
      AppColors.brightness = Brightness.light;
      expect(AppColors.bg, const Color(0xFFF6F7F9));
      expect(AppColors.surface, const Color(0xFFFFFFFF));
      expect(AppColors.text, const Color(0xFF14161D));
      expect(AppColors.border, const Color(0xFFE3E6EC));
      expect(AppColors.bg, isNot(AppColors.darkBg));
      expect(AppColors.text, isNot(AppColors.darkText));
      // 主燈跨模式共用。
      expect(AppColors.accent, const Color(0xFF1DB954));
    });
  });

  group('buildDarkTheme · 方向 C 外殼', () {
    late ThemeData theme;
    setUp(() {
      AppColors.brightness = Brightness.dark;
      theme = buildDarkTheme();
    });

    test('基本色與產品主燈', () {
      expect(theme.brightness, Brightness.dark);
      expect(theme.scaffoldBackgroundColor, const Color(0xFF0A0B0E));
      expect(theme.colorScheme.primary, const Color(0xFF1DB954));
      expect(theme.colorScheme.onPrimary, const Color(0xFF06121F));
      expect(theme.colorScheme.secondary, const Color(0xFFF0C35A));
      expect(theme.colorScheme.surface, const Color(0xFF14161D));
      expect(theme.colorScheme.error, const Color(0xFFFB7185));
      expect(theme.colorScheme.primary, isNot(const Color(0xFFC8FF5A)));
      expect(theme.colorScheme.primary, isNot(const Color(0xFF3DD6F5)));
    });

    test('圓角：卡片 14、輸入框 10、按鈕 10', () {
      final cardShape = theme.cardTheme.shape as RoundedRectangleBorder;
      expect(cardShape.borderRadius, BorderRadius.circular(14));

      final enabled =
          theme.inputDecorationTheme.enabledBorder as OutlineInputBorder;
      expect(enabled.borderRadius, BorderRadius.circular(10));
      final border = theme.inputDecorationTheme.border as OutlineInputBorder;
      expect(border.borderRadius, BorderRadius.circular(10));

      final buttonShape =
          theme.elevatedButtonTheme.style!.shape!.resolve(<WidgetState>{})
              as RoundedRectangleBorder;
      expect(buttonShape.borderRadius, BorderRadius.circular(10));

      final textButtonShape =
          theme.textButtonTheme.style!.shape!.resolve(<WidgetState>{})
              as RoundedRectangleBorder;
      expect(textButtonShape.borderRadius, BorderRadius.circular(8));
    });

    test('focus ring 與主按鈕使用產品主燈', () {
      final focused =
          theme.inputDecorationTheme.focusedBorder as OutlineInputBorder;
      expect(focused.borderSide.color, const Color(0xFF1DB954));
      expect(focused.borderSide.width, 1.5);
      expect(theme.focusColor, const Color(0xFF1DB954).withValues(alpha: 0.24));

      final bg = theme.elevatedButtonTheme.style!.backgroundColor!
          .resolve(<WidgetState>{});
      expect(bg, const Color(0xFF1DB954));
      final fg = theme.elevatedButtonTheme.style!.foregroundColor!
          .resolve(<WidgetState>{});
      expect(fg, const Color(0xFF06121F));
    });

    test('髮絲線分隔與 Dialog／SnackBar 圓角', () {
      expect(theme.dividerTheme.thickness, 1);
      expect(theme.dividerTheme.color, const Color(0xFF2A2D3A));
      expect(theme.dialogTheme.shape, isA<RoundedRectangleBorder>());
      expect(
        (theme.dialogTheme.shape as RoundedRectangleBorder).borderRadius,
        BorderRadius.circular(14),
      );
      expect(
        (theme.snackBarTheme.shape as RoundedRectangleBorder).borderRadius,
        BorderRadius.circular(10),
      );
      expect(theme.dialogTheme.backgroundColor, const Color(0xFF14161D));
    });

    test('字級階與字重對齊規範', () {
      final tt = theme.textTheme;
      expect(tt.displayLarge!.fontSize, 40);
      expect(tt.displayLarge!.fontWeight, FontWeight.w800);
      expect(tt.headlineLarge!.fontSize, 32);
      expect(tt.headlineLarge!.fontWeight, FontWeight.w800);
      expect(tt.headlineMedium!.fontSize, 24);
      expect(tt.headlineMedium!.fontWeight, FontWeight.w700);
      expect(tt.headlineSmall!.fontSize, 20);
      expect(tt.titleLarge!.fontSize, 16);
      expect(tt.titleLarge!.fontWeight, FontWeight.w700);
      expect(tt.bodyLarge!.fontSize, 14);
      expect(tt.bodyLarge!.fontWeight, FontWeight.w400);
      expect(tt.bodyMedium!.fontSize, 13);
      expect(tt.bodySmall!.fontSize, 12);
      expect(tt.labelMedium!.fontSize, 12);
      expect(tt.labelMedium!.fontWeight, FontWeight.w600);
      expect(tt.labelSmall!.fontSize, 11);
      expect(tt.labelSmall!.fontWeight, FontWeight.w600);
    });
  });

  group('buildLightTheme · 淺色變體', () {
    test('仍為淺色並可正常建構', () {
      AppColors.brightness = Brightness.light;
      final theme = buildLightTheme();
      expect(theme.brightness, Brightness.light);
      expect(theme.scaffoldBackgroundColor, const Color(0xFFF6F7F9));
      expect(theme.colorScheme.primary, const Color(0xFF1DB954));
      expect(theme.colorScheme.surface, const Color(0xFFFFFFFF));
      expect(theme.cardTheme.color, const Color(0xFFFFFFFF));
      expect(theme.colorScheme.error, const Color(0xFFFB7185));
      final cardShape = theme.cardTheme.shape as RoundedRectangleBorder;
      expect(cardShape.borderRadius, BorderRadius.circular(14));
      final enabled =
          theme.inputDecorationTheme.enabledBorder as OutlineInputBorder;
      expect(enabled.borderRadius, BorderRadius.circular(10));
    });
  });

  group('圓角 token', () {
    test('三級＋pill：14／10／8／999', () {
      expect(AppRadius.lg, 14);
      expect(AppRadius.md, 10);
      expect(AppRadius.sm, 8);
      expect(AppRadius.pill, 999);
    });
  });
}

/// WCAG 相對亮度與對比度（只用於驗證規範「accent 填色上深墨字」）。
double _contrastRatio(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final hi = la > lb ? la : lb;
  final lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}
