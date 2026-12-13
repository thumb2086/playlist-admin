import 'package:flutter_test/flutter_test.dart';
import 'package:playlist_admin/services/lufs_service.dart';

void main() {
  group('normalizationGainDb', () {
    test('boost 受 peak 天花板限制', () {
      expect(LufsService.normalizationGainDb(-20, -3, -14), closeTo(2.0, 1e-9));
    });
    test('cut 不受 peak 限制', () {
      expect(LufsService.normalizationGainDb(-8, -0.5, -14), closeTo(-6.0, 1e-9));
    });
    test('boost clamp +12', () {
      expect(LufsService.normalizationGainDb(-40, -20, -14), closeTo(12.0, 1e-9));
    });
    test('cut clamp -24', () {
      expect(LufsService.normalizationGainDb(10, -1, -23), closeTo(-24.0, 1e-9));
    });
    test('peak 未知不 boost', () {
      expect(LufsService.normalizationGainDb(-20, null, -14), 0);
    });
    test('integrated null 回 0', () {
      expect(LufsService.normalizationGainDb(null, -3, -14), 0);
    });
  });
  group('fallbackGainDb', () {
    test('無資料用 -9 補齊只減不增', () {
      expect(LufsService.fallbackGainDb(const [], -14), closeTo(-5.0, 1e-9));
    });
    test('中位數已在目標回 0', () {
      expect(
          LufsService.fallbackGainDb(const [-14, -14, -14, -14, -14], -14),
          closeTo(0.0, 1e-9));
    });
    test('目標比中位數大聲也只減不增', () {
      expect(
          LufsService.fallbackGainDb(const [-14, -14, -14, -14, -14], -11),
          closeTo(0.0, 1e-9));
    });
  });
  test('targetLufsForMode 對照', () {
    expect(LufsService.targetLufsForMode('off'), isNull);
    expect(LufsService.targetLufsForMode('quiet'), -23.0);
    expect(LufsService.targetLufsForMode('loud'), -11.0);
    expect(LufsService.targetLufsForMode('normal'), -14.0);
    expect(LufsService.targetLufsForMode('unknown'), -14.0);
  });
  test('dbToGain', () {
    expect(LufsService.dbToGain(0), closeTo(1.0, 1e-9));
    expect(LufsService.dbToGain(20), closeTo(10.0, 1e-9));
  });
}
