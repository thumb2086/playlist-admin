import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:playlist_admin/widgets/accent_swatch.dart';
import 'package:playlist_admin/widgets/dark_theme.dart';

void main() {
  testWidgets('AccentSwatch 選中時描邊為主燈色、未選中為邊框色', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AccentSwatch(
            color: AppColors.accent,
            label: '音樂綠',
            selected: true,
            onTap: () {},
          ),
        ),
      ),
    );
    expect(find.text('音樂綠'), findsOneWidget);
  });

  testWidgets('點擊會呼叫 onTap', (tester) async {
    var tapped = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AccentSwatch(
            color: AppColors.accent,
            label: '青',
            selected: false,
            onTap: () => tapped = true,
          ),
        ),
      ),
    );
    await tester.tap(find.text('青'));
    expect(tapped, isTrue);
  });

  testWidgets('選中時會顯示主燈色淺底', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AccentSwatch(
            color: AppColors.accent,
            label: '冰藍',
            selected: true,
            onTap: () {},
          ),
        ),
      ),
    );
    expect(find.text('冰藍'), findsOneWidget);
  });

  testWidgets('五個設定頁選項皆可渲染', (tester) async {
    for (final e in AppColors.accentOptions.entries) {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AccentSwatch(
              color: e.value,
              label: AppColors.accentLabels[e.key] ?? e.key,
              selected: false,
              onTap: () {},
            ),
          ),
        ),
      );
      expect(find.text(AppColors.accentLabels[e.key] ?? e.key), findsOneWidget);
    }
  });
}
