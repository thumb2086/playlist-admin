import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:playlist_admin/widgets/dark_theme.dart';

/// AppColors 依亮暗切換：深色是方向 C 共用夜色（一屋三燈），
/// 淺色整套換成規範第 6 節淺色變體，產品主燈（音樂綠）不變。
void main() {
  tearDown(() => AppColors.brightness = Brightness.dark);

  test('深色模式使用方向 C 共用夜色', () {
    AppColors.brightness = Brightness.dark;
    expect(AppColors.bg, const Color(0xFF0A0B0E));
    expect(AppColors.surface, const Color(0xFF14161D));
    expect(AppColors.surfaceLight, const Color(0xFF1B1E28));
    expect(AppColors.surface2, const Color(0xFF1B1E28));
    expect(AppColors.card, const Color(0xFF14161D));
    expect(AppColors.cardHover, const Color(0xFF1B1E28));
    expect(AppColors.border, const Color(0xFF2A2D3A));
    expect(AppColors.line, const Color(0xFF2A2D3A));
    expect(AppColors.text, const Color(0xFFF3F1EC));
    expect(AppColors.textSecondary, const Color(0xFFA6A3B3));
    expect(AppColors.dim, const Color(0xFFA6A3B3));
    expect(AppColors.gold, const Color(0xFFF0C35A));
    expect(AppColors.error, const Color(0xFFFB7185));
    expect(AppColors.danger, const Color(0xFFFB7185));
  });

  test('淺色模式整套切換到淺色票', () {
    AppColors.brightness = Brightness.light;
    expect(AppColors.bg, AppColors.bgLight);
    expect(AppColors.card, AppColors.cardLight);
    expect(AppColors.surface, AppColors.surfaceLightBg);
    expect(AppColors.surfaceLight, AppColors.surfaceElementLight);
    expect(AppColors.border, AppColors.borderLightBg);
    expect(AppColors.text, AppColors.textLight);
    expect(AppColors.textSecondary, AppColors.textSecondaryLight);
    expect(AppColors.textMuted, AppColors.textMutedLight);
    // 產品主燈（音樂綠）兩種模式共用。
    expect(AppColors.accent, const Color(0xFF1DB954));
  });
}
