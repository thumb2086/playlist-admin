import 'dart:io';

import 'package:flutter/material.dart';
import 'package:cached_network_image/cached_network_image.dart';

/// 設計系統：方向 C「一屋三燈（One House, Three Lamps）」
/// 共用夜色與金色溫度；playlist-admin 的產品主燈是「音樂綠」。
/// 規範原文：design-demo/direction-c-spec.md
class AppColors {
  // 目前亮暗：由 app.dart 在建 MaterialApp 前依設定寫入（預設深色）。
  // 全 App 的畫面都讀這組語意色票，淺色模式因此整套一起切換，
  // 不會出現白底配深色卡片的半套畫面。
  static Brightness brightness = Brightness.dark;
  static bool get _light => brightness == Brightness.light;

  // ── 共用夜色（方向 C 三階，深色預設）──
  /// 頁面底色 #0a0b0e
  static const darkBg = Color(0xFF0A0B0E);
  /// 卡片／面板 #14161d
  static const darkSurface = Color(0xFF14161D);
  /// 抬升面、hover、表頭 #1b1e28（對應 --surface-2）
  static const darkSurface2 = Color(0xFF1B1E28);
  /// 髮絲線邊框 #2a2d3a（對應 --line）
  static const darkLine = Color(0xFF2A2D3A);
  /// 較亮的髮絲線（次要分隔、hover 邊框）
  static const darkLineStrong = Color(0xFF3A3E4F);
  /// 主文字 #f3f1ec
  static const darkText = Color(0xFFF3F1EC);
  /// 次要文字 #a6a3b3（對應 --dim）
  static const darkDim = Color(0xFFA6A3B3);
  /// 淡化文字（提示、弱化說明）
  static const darkMuted = Color(0xFF6E6B7B);

  // ── 共用品牌／有價值元素色（金）──
  /// 金 #f0c35a：品牌標記、獎勵、重要 CTA；不是主燈，不要大面積使用。
  static const gold = Color(0xFFF0C35A);

  // ── 產品主燈：可自選配色（預設音樂綠，Spotify 綠系）──
  // R43 配色調整：accentName 由 app.dart 在建 MaterialApp 前依設定寫入
  // （與 brightness 同款機制），切換後 MainShell 以 ValueKey 重掛、全色票重套。
  static String accentName = 'green';
  static const Map<String, ({Color accent, Color hover, Color press, Color ink, Color textLight})> _accentPresets = {
    'green': (accent: Color(0xFF1DB954), hover: Color(0xFF1ED760), press: Color(0xFF169C46), ink: Color(0xFF06121F), textLight: Color(0xFF0F7A36)),
    'cyan': (accent: Color(0xFF3DD6F5), hover: Color(0xFF5FE0FF), press: Color(0xFF2BC0DE), ink: Color(0xFF051420), textLight: Color(0xFF0E7490)),
    'ice': (accent: Color(0xFF7CB2FF), hover: Color(0xFF9CC8FF), press: Color(0xFF5E93E8), ink: Color(0xFF0B1730), textLight: Color(0xFF1D4ED8)),
    'purple': (accent: Color(0xFFA78BFA), hover: Color(0xFFC4B0FF), press: Color(0xFF8B5CF6), ink: Color(0xFF14102B), textLight: Color(0xFF6D28D9)),
    'gold': (accent: Color(0xFFF0C35A), hover: Color(0xFFFFD97A), press: Color(0xFFD9A83C), ink: Color(0xFF241A05), textLight: Color(0xFFB45309)),
  };
  static ({Color accent, Color hover, Color press, Color ink, Color textLight}) get _accentPreset =>
      _accentPresets[accentName] ?? _accentPresets['green']!;
  /// 設定頁用：主燈色選項（key → 主色）。
  static Map<String, Color> get accentOptions => {
        for (final e in _accentPresets.entries) e.key: e.value.accent,
      };
  /// 主燈色顯示名（設定頁）。
  static const Map<String, String> accentLabels = {
    'green': '音樂綠',
    'cyan': '青',
    'ice': '冰藍',
    'purple': '紫',
    'gold': '金',
  };
  /// 產品主燈（預設 #1db954，隨使用者自選配色切換）
  static Color get accent => _accentPreset.accent;
  /// 主燈 hover／強調
  static Color get accentHover => _accentPreset.hover;
  /// 主燈深階（漸層末端、pressed）
  static Color get accentPress => _accentPreset.press;
  /// 主燈填色上的深墨色文字／圖示（規範對比規則）
  static Color get accentInk => _accentPreset.ink;
  /// 主燈淡底
  static Color get accentDim =>
      accent.withValues(alpha: _light ? 0.12 : 0.15);
  /// 主燈當文字色時用（淺色底用各配色的加深版以維持 4.5:1 對比）
  static Color get accentText => _light ? _accentPreset.textLight : accent;

  static Color get bg => _light ? bgLight : darkBg;
  static Color get surface => _light ? surfaceLightBg : darkSurface;
  /// 表面抬升第二階（--surface-2）
  static Color get surfaceLight =>
      _light ? surfaceElementLight : darkSurface2;
  /// 與 surfaceLight 同義，方便對照規範 token 名稱
  static Color get surface2 => surfaceLight;
  static Color get card => _light ? cardLight : darkSurface;
  static Color get cardHover =>
      _light ? surfaceElementLight : darkSurface2;
  static Color get border => _light ? borderLightBg : darkLine;
  /// 與 border 同義，對應規範 --line
  static Color get line => border;
  static Color get borderLight =>
      _light ? const Color(0xFFCED3DD) : darkLineStrong;
  static Color get text => _light ? textLight : darkText;
  static Color get textSecondary =>
      _light ? textSecondaryLight : darkDim;
  /// 與 textSecondary 同義，對應規範 --dim
  static Color get dim => textSecondary;
  static Color get textMuted =>
      _light ? textMutedLight : darkMuted;

  /// 錯誤／危險 #fb7185（對應規範 --danger）
  static const error = Color(0xFFFB7185);
  /// 與 error 同義，對應規範 --danger
  static const danger = error;
  /// 警示（沿用共用金色溫度）
  static const warning = gold;
  /// 成功／進行中（沿用產品主燈；避免第二盞綠燈）
  static Color get success => accent;

  // ── 圖表資料分類色（方向 C 風格、降低彩度；只做資料編碼，不當 UI 主燈）──
  static const chartMp3 = Color(0xFF7FB3D9);
  static const chartFlac = Color(0xFFC9A6D9);
  static const chartTxt = Color(0xFF8FC7A8);
  static const chartCoral = Color(0xFFE58B6B);
  /// 多序列圖表固定色序（第一色是產品主燈）
  static List<Color> get chartSeries => <Color>[
        accent,
        chartMp3,
        gold,
        chartFlac,
        chartTxt,
        chartCoral,
      ];

  // Light theme colors（規範第 6 節淺色變體）
  static const bgLight = Color(0xFFF6F7F9);
  static const surfaceLightBg = Color(0xFFFFFFFF);
  static const cardLight = Color(0xFFFFFFFF);
  static const borderLightBg = Color(0xFFE3E6EC);
  static const textLight = Color(0xFF14161D);
  static const textSecondaryLight = Color(0xFF5C6470);
  static const textMutedLight = Color(0xFF8A919C);
  static const surfaceElementLight = Color(0xFFEEF0F4);
}

/// 字體層級（規範第 3 節）。
/// 目前專案沒有 Bricolage Grotesque／Inter／JetBrains Mono 字型資產，
/// 因此先保留系統字（Windows Segoe UI、其他平台由 Flutter fallback）
/// 與等寬 fallback（Consolas → monospace）。
class AppFonts {
  static const display = 'Segoe UI';
  static const ui = 'Segoe UI';
  static const mono = 'Consolas';
  /// 中文正黑 fallback（規範第 3 節：Microsoft JhengHei／Noto Sans TC／PingFang TC）。
  static const fallback = <String>[
    'Microsoft JhengHei',
    'Noto Sans TC',
    'PingFang TC',
    'Noto Sans CJK TC',
  ];
}

/// 方向 C 字級階（固定九級）：40／32／24／20／16／14／13／12／11。
/// 標題 700、顯示 800、內文 400、標籤／按鈕 600；標題行高 1.25、內文 1.5。
/// 每個明寫的 TextStyle 都帶上字族與中文 fallback，避免按鈕／輸入框
/// 覆寫樣式後掉回系統預設字。
TextStyle _font(TextStyle style) =>
    style.copyWith(fontFamily: AppFonts.ui, fontFamilyFallback: AppFonts.fallback);

TextTheme _directionCTextTheme({
  required Color text,
  required Color secondary,
  required Color muted,
}) {
  return TextTheme(
    // 40 · fs-4xl · 英雄數字
    displayLarge: TextStyle(
      color: text,
      fontSize: 40,
      fontWeight: FontWeight.w800,
      height: 1.15,
      letterSpacing: -0.8,
    ),
    // 32 · fs-3xl · 大標
    headlineLarge: TextStyle(
      color: text,
      fontSize: 32,
      fontWeight: FontWeight.w800,
      height: 1.25,
      letterSpacing: -0.64,
    ),
    // 24 · fs-2xl · 頁面小標
    headlineMedium: TextStyle(
      color: text,
      fontSize: 24,
      fontWeight: FontWeight.w700,
      height: 1.25,
      letterSpacing: -0.48,
    ),
    // 20 · fs-xl · 區塊標題
    headlineSmall: TextStyle(
      color: text,
      fontSize: 20,
      fontWeight: FontWeight.w700,
      height: 1.25,
      letterSpacing: -0.4,
    ),
    // 16 · fs-lg · 卡片標題
    titleLarge: TextStyle(
      color: text,
      fontSize: 16,
      fontWeight: FontWeight.w700,
      height: 1.3,
      letterSpacing: -0.32,
    ),
    // 14 · fs-md · 強調內文
    titleMedium: TextStyle(
      color: text,
      fontSize: 14,
      fontWeight: FontWeight.w600,
      height: 1.5,
    ),
    // 14 · fs-md · 內文基準
    bodyLarge: TextStyle(
      color: text,
      fontSize: 14,
      fontWeight: FontWeight.w400,
      height: 1.5,
    ),
    // 13 · fs-sm · 表格、次要內文
    bodyMedium: TextStyle(
      color: secondary,
      fontSize: 13,
      fontWeight: FontWeight.w400,
      height: 1.5,
    ),
    // 12 · fs-xs · 輔助說明
    bodySmall: TextStyle(
      color: muted,
      fontSize: 12,
      fontWeight: FontWeight.w400,
      height: 1.5,
    ),
    // 14 · fs-md · 按鈕
    labelLarge: TextStyle(
      color: text,
      fontSize: 14,
      fontWeight: FontWeight.w600,
      height: 1.4,
    ),
    // 12 · fs-xs · 標籤
    labelMedium: TextStyle(
      color: secondary,
      fontSize: 12,
      fontWeight: FontWeight.w600,
      height: 1.4,
      letterSpacing: 0.24,
    ),
    // 11 · fs-2xs · 全大寫標籤（+0.08em）
    labelSmall: TextStyle(
      color: muted,
      fontSize: 11,
      fontWeight: FontWeight.w600,
      height: 1.4,
      letterSpacing: 0.88,
    ),
  ).apply(fontFamily: AppFonts.ui, fontFamilyFallback: AppFonts.fallback);
}

/// 方向 C 主題外殼共用建構：圓角 14／10／8＋pill、1px 髮絲線、
/// focus ring 用產品主燈、主按鈕用音樂綠配深墨字。
ThemeData _buildDirectionCTheme({
  required Brightness brightness,
  required Color background,
  required Color surface,
  required Color inputFill,
  required Color cardColor,
  required Color line,
  required Color text,
  required Color secondary,
  required Color muted,
  required Color link,
  required Color disabledBg,
  required Color disabledFg,
}) {
  final textTheme = _directionCTextTheme(
    text: text,
    secondary: secondary,
    muted: muted,
  );
  return ThemeData(
    brightness: brightness,
    scaffoldBackgroundColor: background,
    primaryColor: AppColors.accent,
    focusColor: AppColors.accent.withValues(alpha: 0.24),
    colorScheme: ColorScheme(
      brightness: brightness,
      primary: AppColors.accent,
      onPrimary: AppColors.accentInk,
      secondary: AppColors.gold,
      onSecondary: AppColors.accentInk,
      surface: surface,
      onSurface: text,
      error: AppColors.error,
      onError: AppColors.accentInk,
    ),
    fontFamily: AppFonts.ui,
    fontFamilyFallback: AppFonts.fallback,
    appBarTheme: AppBarTheme(
      backgroundColor: background,
      elevation: 0,
      centerTitle: false,
      titleTextStyle: _font(TextStyle(
        color: text,
        fontSize: 20,
        fontWeight: FontWeight.w700,
        height: 1.25,
        letterSpacing: -0.4,
      )),
    ),
    cardTheme: CardThemeData(
      color: cardColor,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.lg), // 14
        side: BorderSide(color: line, width: 1),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: inputFill,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(AppRadius.md), // 10
        borderSide: BorderSide(color: line),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(AppRadius.md), // 10
        borderSide: BorderSide(color: line),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(AppRadius.md), // 10
        borderSide: BorderSide(color: AppColors.accent, width: 1.5),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
        borderSide: const BorderSide(color: AppColors.error),
      ),
      focusedErrorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
        borderSide: const BorderSide(color: AppColors.error, width: 1.5),
      ),
      hintStyle: _font(TextStyle(color: muted, fontSize: 13)),
      labelStyle: _font(TextStyle(
        color: secondary,
        fontSize: 12,
        fontWeight: FontWeight.w600,
      )),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: AppColors.accent,
        foregroundColor: AppColors.accentInk,
        disabledBackgroundColor: disabledBg,
        disabledForegroundColor: disabledFg,
        elevation: 0,
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.md), // 10
        ),
        textStyle: _font(const TextStyle(
          fontWeight: FontWeight.w600,
          fontSize: 14,
          height: 1.4,
        )),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: link,
        textStyle: _font(const TextStyle(
          fontWeight: FontWeight.w600,
          fontSize: 14,
          height: 1.4,
        )),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.sm), // 8
        ),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: text,
        side: BorderSide(color: line),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.md), // 10
        ),
        textStyle: _font(const TextStyle(
          fontWeight: FontWeight.w600,
          fontSize: 14,
          height: 1.4,
        )),
      ),
    ),
    dividerTheme: DividerThemeData(
      color: line,
      thickness: 1,
      space: 1,
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: cardColor,
      contentTextStyle: _font(TextStyle(
        color: text,
        fontSize: 14,
        fontWeight: FontWeight.w400,
        height: 1.5,
      )),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.md), // 10
      ),
      behavior: SnackBarBehavior.floating,
      insetPadding: const EdgeInsets.all(20),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: surface,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.lg), // 14
        side: BorderSide(color: line, width: 1),
      ),
      titleTextStyle: _font(TextStyle(
        color: text,
        fontSize: 20,
        fontWeight: FontWeight.w700,
        height: 1.25,
        letterSpacing: -0.4,
      )),
      contentTextStyle: _font(TextStyle(
        color: secondary,
        fontSize: 14,
        fontWeight: FontWeight.w400,
        height: 1.5,
      )),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: AppColors.accent,
      linearTrackColor: line,
    ),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: AppColors.accent,
      selectionColor: Color(0x401DB954),
      selectionHandleColor: AppColors.accent,
    ),
    textTheme: textTheme,
  );
}

ThemeData buildDarkTheme() {
  return _buildDirectionCTheme(
    brightness: Brightness.dark,
    background: AppColors.darkBg,
    surface: AppColors.darkSurface,
    inputFill: AppColors.darkSurface2,
    cardColor: AppColors.darkSurface,
    line: AppColors.darkLine,
    text: AppColors.darkText,
    secondary: AppColors.darkDim,
    muted: AppColors.darkMuted,
    link: AppColors.accent,
    disabledBg: AppColors.darkSurface2,
    disabledFg: AppColors.darkMuted,
  );
}

ThemeData buildLightTheme() {
  return _buildDirectionCTheme(
    brightness: Brightness.light,
    background: AppColors.bgLight,
    surface: AppColors.surfaceLightBg,
    inputFill: AppColors.surfaceElementLight,
    cardColor: AppColors.cardLight,
    line: AppColors.borderLightBg,
    text: AppColors.textLight,
    secondary: AppColors.textSecondaryLight,
    muted: AppColors.textMutedLight,
    link: const Color(0xFF0F7A36), // 淺色底上的音樂綠文字（4.5:1）
    disabledBg: AppColors.surfaceElementLight,
    disabledFg: AppColors.textMutedLight,
  );
}

/// 間距與圓角 token（primitive → semantic → component 三層中的第一層）。
/// 方向 C：4px 節奏、20px 為預設呼吸單位。
class AppSpacing {
  static const xs = 4.0;
  static const sm = 8.0;
  static const md = 12.0;
  static const lg = 16.0;
  /// 呼吸單位（卡片內距、卡與卡、區塊間隔）
  static const breath = 20.0;
  static const xl = 24.0;
  static const xxl = 32.0;
  static const xxxl = 48.0;
  static const hero = 64.0;
}

/// 方向 C 圓角：三級＋pill（14／10／8／999）。
class AppRadius {
  /// 徽章、chip、工具列小按鈕
  static const sm = 8.0;
  /// 輸入框、按鈕、表格容器
  static const md = 10.0;
  /// 卡片、面板、modal、大容器
  static const lg = 14.0;
  /// 與 lg 合併（規範只有三級＋pill，不再新增 20px）
  static const xl = lg;
  /// 狀態膠囊、籌碼、頭像
  static const pill = 999.0;
  static BorderRadius get thumb => BorderRadius.circular(md);
  static BorderRadius get card => BorderRadius.circular(lg);
  static BorderRadius get chip => BorderRadius.circular(sm);
  static BorderRadius get pillRadius => BorderRadius.circular(pill);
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
