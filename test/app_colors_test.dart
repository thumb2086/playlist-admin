import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:playlist_admin/widgets/dark_theme.dart';

/// AppColors 依亮暗切換：深色維持原色票，淺色整套換淺色票，強調色不變。
void main() {
  tearDown(() => AppColors.brightness = Brightness.dark);

  test('深色模式維持原色票', () {
    AppColors.brightness = Brightness.dark;
    expect(AppColors.bg, const Color(0xFF0D0D0D));
    expect(AppColors.card, const Color(0xFF1E1E1E));
    expect(AppColors.surface, const Color(0xFF1A1A1A));
    expect(AppColors.border, const Color(0xFF2E2E2E));
    expect(AppColors.text, const Color(0xFFFFFFFF));
    expect(AppColors.textMuted, const Color(0xFF6A6A6A));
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
    // 強調色兩種模式共用。
    expect(AppColors.accent, const Color(0xFF1DB954));
  });
}
