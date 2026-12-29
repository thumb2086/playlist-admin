import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:playlist_admin/services/update_service.dart';
import 'package:playlist_admin/services/version_checker.dart';
import 'package:playlist_admin/widgets/update_dialog.dart';

/// UpdateDialog 四態狀態機測試（R48 widget 測試債回填）。
///
/// 測資造法（零 I/O）：
/// - UpdateService.state／progress 是 public 可變欄位——直接設態驗證
///   各狀態的渲染分支；不點任何會觸發真下載／寫盤的按鈕
///   （前景/背景下載＝HTTP、稍後提醒＝markSkipped 寫 config）。
/// - tearDown 還原單例狀態（idle），避免跨測試殘留。
/// - spotify_login_dialog（WebView2 platform view）與 onboarding_dialog
///   （initState 跑外部程序）在測試 VM 不可控，本輪誠實不測。
void main() {
  final info = VersionInfo(
    latestVersion: 'v9.9.9',
    htmlUrl: 'https://example.com/rel',
    downloadUrl: 'https://example.com/rel.exe',
    releaseNotes: '第一項\n第二項',
    hasUpdate: true,
  );

  tearDown(() {
    final svc = UpdateService.instance;
    svc.state = UpdateState.idle;
    svc.progress = 0;
  });

  Widget wrap() => MaterialApp(
        home: Scaffold(body: Builder(
          builder: (context) => Center(
            child: UpdateDialog(info: info),
          ),
        )),
      );

  testWidgets('idle：新版本標題＋版本兩列＋releaseNotes＋三顆按鈕', (tester) async {
    UpdateService.instance.state = UpdateState.idle;
    await tester.pumpWidget(wrap());
    expect(find.text('🎉 新版本可用！'), findsOneWidget);
    expect(find.text('目前版本: '), findsOneWidget);
    expect(find.text('最新版本: '), findsOneWidget);
    expect(find.text('v9.9.9'), findsOneWidget);
    // releaseNotes 兩行 join 成單一 Text（'• 第一項\n• 第二項'）→ 用包含匹配
    expect(find.textContaining('• 第一項'), findsOneWidget);
    expect(find.textContaining('• 第二項'), findsOneWidget);
    // idle 三顆動作按鈕
    expect(find.text('稍後提醒'), findsOneWidget);
    expect(find.text('背景下載'), findsOneWidget);
    expect(find.text('前景下載'), findsOneWidget);
    // 非 downloading：無進度條
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  testWidgets('downloading：進度條＋取消下載／背景繼續', (tester) async {
    UpdateService.instance.state = UpdateState.downloading;
    UpdateService.instance.progress = 0.5;
    await tester.pumpWidget(wrap());
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.text('取消下載'), findsOneWidget);
    expect(find.text('背景繼續'), findsOneWidget);
    // downloading 分支不顯示 idle 的三顆按鈕
    expect(find.text('前景下載'), findsNothing);
  });

  testWidgets('ready：下載完成＋執行安裝／稍後再裝', (tester) async {
    UpdateService.instance.state = UpdateState.ready;
    await tester.pumpWidget(wrap());
    expect(find.text('下載完成！'), findsOneWidget);
    expect(find.byIcon(Icons.check_circle), findsOneWidget);
    expect(find.text('執行安裝'), findsOneWidget);
    expect(find.text('稍後再裝'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  testWidgets('error：下載失敗＋重試下載／關閉', (tester) async {
    UpdateService.instance.state = UpdateState.error;
    await tester.pumpWidget(wrap());
    expect(find.text('下載失敗'), findsOneWidget);
    expect(find.byIcon(Icons.error), findsOneWidget);
    expect(find.text('重試下載'), findsOneWidget);
    expect(find.text('關閉'), findsOneWidget);
  });

  testWidgets('releaseNotes 空 → 不渲染更新內容區塊', (tester) async {
    final bareInfo = VersionInfo(
      latestVersion: 'v9.9.9',
      htmlUrl: 'https://example.com/rel',
      releaseNotes: null,
      hasUpdate: true,
    );
    UpdateService.instance.state = UpdateState.idle;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: Center(child: UpdateDialog(info: bareInfo))),
    ));
    expect(find.text('更新內容'), findsNothing);
    expect(find.textContaining('第一項'), findsNothing);
    // 版本列仍在
    expect(find.text('v9.9.9'), findsOneWidget);
  });
}
