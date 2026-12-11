import 'dart:io';

import 'package:flutter/material.dart';
import 'package:cached_network_image/cached_network_image.dart';

class AppColors {
  // 目前亮暗：由 app.dart 在建 MaterialApp 前依設定寫入（預設深色）。
  // 全 App 的畫面都讀這組語意色票，淺色模式因此整套一起切換，
  // 不會出現白底配深色卡片的半套畫面。強調色兩種模式共用。
  static Brightness brightness = Brightness.dark;
  static bool get _light => brightness == Brightness.light;

  static Color get bg => _light ? bgLight : const Color(0xFF0D0D0D);
  static Color get surface => _light ? surfaceLightBg : const Color(0xFF1A1A1A);
  static Color get surfaceLight =>
      _light ? surfaceElementLight : const Color(0xFF242424);
  static Color get card => _light ? cardLight : const Color(0xFF1E1E1E);
  static Color get cardHover =>
      _light ? surfaceElementLight : const Color(0xFF2A2A2A);
  static Color get border =>
      _light ? borderLightBg : const Color(0xFF2E2E2E);
  static Color get borderLight =>
      _light ? const Color(0xFFD9D9D9) : const Color(0xFF3A3A3A);
  static const accent = Color(0xFF1DB954);
  static const accentHover = Color(0xFF1ED760);
  static Color get accentDim =>
      const Color(0xFF1DB954).withValues(alpha: _light ? 0.12 : 0.15);
  static Color get text => _light ? textLight : const Color(0xFFFFFFFF);
  static Color get textSecondary =>
      _light ? textSecondaryLight : const Color(0xFFB3B3B3);
  static Color get textMuted =>
      _light ? textMutedLight : const Color(0xFF6A6A6A);
  static const error = Color(0xFFE22134);
  static const warning = Color(0xFFF59B23);
  static const success = Color(0xFF1DB954);

  // Light theme colors
  static const bgLight = Color(0xFFF5F5F5);
  static const surfaceLightBg = Color(0xFFFFFFFF);
  static const cardLight = Color(0xFFFFFFFF);
  static const borderLightBg = Color(0xFFE0E0E0);
  static const textLight = Color(0xFF212121);
  static const textSecondaryLight = Color(0xFF616161);
  static const textMutedLight = Color(0xFF9E9E9E);
  static const surfaceElementLight = Color(0xFFEEEEEE);
}

ThemeData buildDarkTheme() {
  return ThemeData(
    brightness: Brightness.dark,
    scaffoldBackgroundColor: AppColors.bg,
    primaryColor: AppColors.accent,
    colorScheme: ColorScheme.dark(
      primary: AppColors.accent,
      secondary: AppColors.accent,
      surface: AppColors.surface,
      error: AppColors.error,
    ),
    fontFamily: 'Segoe UI',
    appBarTheme: AppBarTheme(
      backgroundColor: AppColors.bg,
      elevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
        color: AppColors.text,
        fontSize: 20,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.3,
      ),
    ),
    cardTheme: CardThemeData(
      color: AppColors.card,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: AppColors.border, width: 1),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: AppColors.surfaceLight,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: AppColors.border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: AppColors.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: AppColors.accent, width: 1.5),
      ),
      hintStyle: TextStyle(color: AppColors.textMuted, fontSize: 13),
      labelStyle: TextStyle(color: AppColors.textSecondary, fontSize: 13),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: AppColors.accent,
        foregroundColor: Colors.black,
        disabledBackgroundColor: AppColors.surfaceLight,
        disabledForegroundColor: AppColors.textMuted,
        elevation: 0,
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: AppColors.accent,
      ),
    ),
    dividerTheme: DividerThemeData(
      color: AppColors.border,
      thickness: 1,
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: AppColors.surfaceLight,
      contentTextStyle: TextStyle(color: AppColors.text),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      behavior: SnackBarBehavior.floating,
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: AppColors.accent,
      linearTrackColor: AppColors.border,
    ),
    textTheme: TextTheme(
      headlineLarge: TextStyle(color: AppColors.text, fontSize: 28, fontWeight: FontWeight.bold, letterSpacing: -0.5),
      headlineMedium: TextStyle(color: AppColors.text, fontSize: 22, fontWeight: FontWeight.w600),
      titleLarge: TextStyle(color: AppColors.text, fontSize: 18, fontWeight: FontWeight.w600),
      titleMedium: TextStyle(color: AppColors.text, fontSize: 15, fontWeight: FontWeight.w500),
      bodyLarge: TextStyle(color: AppColors.text, fontSize: 14),
      bodyMedium: TextStyle(color: AppColors.textSecondary, fontSize: 13),
      bodySmall: TextStyle(color: AppColors.textMuted, fontSize: 12),
      labelMedium: TextStyle(color: AppColors.textSecondary, fontSize: 12, fontWeight: FontWeight.w500),
    ),
  );
}

ThemeData buildLightTheme() {
  return ThemeData(
    brightness: Brightness.light,
    scaffoldBackgroundColor: AppColors.bgLight,
    primaryColor: AppColors.accent,
    colorScheme: const ColorScheme.light(
      primary: AppColors.accent,
      secondary: AppColors.accent,
      surface: AppColors.surfaceLightBg,
      error: AppColors.error,
    ),
    fontFamily: 'Segoe UI',
    appBarTheme: const AppBarTheme(
      backgroundColor: AppColors.bgLight,
      elevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
        color: AppColors.textLight,
        fontSize: 20,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.3,
      ),
    ),
    cardTheme: CardThemeData(
      color: AppColors.cardLight,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: AppColors.borderLightBg, width: 1),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: AppColors.surfaceElementLight,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: AppColors.borderLightBg),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: AppColors.borderLightBg),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: AppColors.accent, width: 1.5),
      ),
      hintStyle: const TextStyle(color: AppColors.textMutedLight, fontSize: 13),
      labelStyle: const TextStyle(color: AppColors.textSecondaryLight, fontSize: 13),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: AppColors.accent,
        foregroundColor: Colors.white,
        disabledBackgroundColor: AppColors.surfaceElementLight,
        disabledForegroundColor: AppColors.textMutedLight,
        elevation: 0,
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: AppColors.accent,
      ),
    ),
    dividerTheme: const DividerThemeData(
      color: AppColors.borderLightBg,
      thickness: 1,
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: AppColors.surfaceElementLight,
      contentTextStyle: const TextStyle(color: AppColors.textLight),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      behavior: SnackBarBehavior.floating,
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(
      color: AppColors.accent,
      linearTrackColor: AppColors.borderLightBg,
    ),
    textTheme: const TextTheme(
      headlineLarge: TextStyle(color: AppColors.textLight, fontSize: 28, fontWeight: FontWeight.bold, letterSpacing: -0.5),
      headlineMedium: TextStyle(color: AppColors.textLight, fontSize: 22, fontWeight: FontWeight.w600),
      titleLarge: TextStyle(color: AppColors.textLight, fontSize: 18, fontWeight: FontWeight.w600),
      titleMedium: TextStyle(color: AppColors.textLight, fontSize: 15, fontWeight: FontWeight.w500),
      bodyLarge: TextStyle(color: AppColors.textLight, fontSize: 14),
      bodyMedium: TextStyle(color: AppColors.textSecondaryLight, fontSize: 13),
      bodySmall: TextStyle(color: AppColors.textMutedLight, fontSize: 12),
      labelMedium: TextStyle(color: AppColors.textSecondaryLight, fontSize: 12, fontWeight: FontWeight.w500),
    ),
  );
}

/// 間距與圓角 token（primitive → semantic → component 三層中的第一層）。
class AppSpacing {
  static const xs = 4.0;
  static const sm = 8.0;
  static const md = 12.0;
  static const lg = 16.0;
  static const xl = 24.0;
  static const xxl = 32.0;
}

class AppRadius {
  static const sm = 6.0;
  static const md = 10.0;
  static const lg = 14.0;
  static const xl = 20.0;
  static BorderRadius get thumb => BorderRadius.circular(md);
  static BorderRadius get card => BorderRadius.circular(lg);
}

/// 無封面時的視覺佔位：依標題雜湊選漸層 + 首字 + 小圖示。
/// 以前只有灰底音樂符號，整排看起來全一樣、很醜。
class CoverPlaceholder extends StatelessWidget {
  final String label;
  final String? subtitle;
  final double? width;
  final double? height;
  final IconData icon;
  final double? radius;

  const CoverPlaceholder({
    super.key,
    this.label = '',
    this.subtitle,
    this.width,
    this.height,
    this.icon = Icons.music_note_rounded,
    this.radius,
  });

  static const _palettes = <List<Color>>[
    [Color(0xFF1DB954), Color(0xFF0F5C2E)],
    [Color(0xFF7C5CFF), Color(0xFF34257A)],
    [Color(0xFFFF7A59), Color(0xFF8A2E18)],
    [Color(0xFF2EC4B6), Color(0xFF0B5C54)],
    [Color(0xFFF2B134), Color(0xFF7A5510)],
    [Color(0xFF4DA3FF), Color(0xFF1D4E89)],
    [Color(0xFFFF4D8D), Color(0xFF7A1D44)],
    [Color(0xFF9BE15D), Color(0xFF3E6B1A)],
  ];

  @override
  Widget build(BuildContext context) {
    final seed = (label + (subtitle ?? '')).hashCode;
    final c = _palettes[seed.abs() % _palettes.length];
    final text = label.trim();
    final initial = text.isEmpty ? '' : text.characters.first;
    final w = width;
    final h = height ?? width;
    final fontSize = (w != null && w < 48)
        ? 13.0
        : (w != null && w < 90 ? 20.0 : 34.0);
    final content = Container(
      width: w,
      height: h,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: c,
        ),
        borderRadius:
            radius != null ? BorderRadius.circular(radius!) : null,
      ),
      child: Stack(
        children: [
          Positioned(
            right: 2,
            bottom: 2,
            child: Icon(icon,
                size: ((w ?? 40) * 0.42).clamp(10.0, 44.0),
                color: Colors.white.withValues(alpha: 0.22)),
          ),
          Center(
            child: initial.isEmpty
                ? Icon(icon, color: Colors.white.withValues(alpha: 0.85), size: 18)
                : Text(initial,
                    style: TextStyle(
                        color: Colors.white,
                        fontSize: fontSize,
                        fontWeight: FontWeight.w800,
                        shadows: const [
                          Shadow(color: Colors.black38, blurRadius: 6)
                        ])),
          ),
        ],
      ),
    );
    return content;
  }
}

/// Cached network image with fallback — replaces all Image.network calls.
/// 無圖／載入中／失敗時一律用 [CoverPlaceholder]，不再出現空灰方塊。
class CachedCover extends StatelessWidget {
  final String? url;
  /// 本機已同步的封面檔（例如手機從電腦同步來的歌單封面）；有檔案時優先於 [url]。
  final String? filePath;
  final double? width;
  final double? height;
  final BoxFit fit;
  final IconData icon;
  final double iconSize;
  /// 佔位圖用的標題／歌手（舊呼叫端沒傳時自動退回空字）。
  final String label;
  final String? subtitle;
  final double? radius;

  const CachedCover({
    super.key,
    this.url,
    this.filePath,
    this.width,
    this.height,
    this.fit = BoxFit.cover,
    this.icon = Icons.music_note_rounded,
    this.iconSize = 24,
    this.label = '',
    this.subtitle,
    this.radius,
  });

  // 不顯示代替圖：無圖／載入中／失敗一律空白（保留圓角裁切），
  // 真圖載入完成才出現；縮圖慢的主因是下載原圖再全尺寸解碼，
  // memCacheWidth 直接在解碼時縮到顯示尺寸。
  Widget get _blank => ClipRRect(
        borderRadius:
            radius != null ? BorderRadius.circular(radius!) : BorderRadius.zero,
        child: const SizedBox.shrink(),
      );

  @override
  Widget build(BuildContext context) {
    // 本機同步來的封面優先（離線也看得到；不存在就退回網路圖）
    if (filePath != null && filePath!.isNotEmpty) {
      final f = File(filePath!);
      if (f.existsSync()) {
        final px = ((width != null && width!.isFinite ? width! : 0) *
            MediaQuery.devicePixelRatioOf(context))
            .round();
        return ClipRRect(
          borderRadius: radius != null
              ? BorderRadius.circular(radius!)
              : BorderRadius.zero,
          child: Image.file(
            f,
            width: width,
            height: height,
            fit: fit,
            cacheWidth: px > 0 ? px : null,
            errorBuilder: (_, __, ___) => _blank,
          ),
        );
      }
    }
    if (url == null || url!.isEmpty) return _blank;
    final px = ((width != null && width!.isFinite ? width! : 0) *
        MediaQuery.devicePixelRatioOf(context))
        .round();
    return CachedNetworkImage(
      imageUrl: url!,
      width: width,
      height: height,
      fit: fit,
      memCacheWidth: px > 0 ? px : null,
      placeholder: (_, __) => _blank,
      errorWidget: (_, __, ___) => _blank,
      fadeInDuration: const Duration(milliseconds: 120),
    );
  }
}
