// flutter_js（QuickJS）低階測試：DLL 載入、求值、JS→Dart 同步橋、沙盒隔離面。
// Promise 幫浦與非同步橋的完整覆蓋在 js_plugin_host_test.dart。
// 掛死防護（while(true)）由 isolate 看門狗提供——QuickJsRuntime2(timeout:) 對此無效（實測）。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_js/flutter_js.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // 測試環境（FLUTTER_TEST=true）會 DynamicLibrary.open('quickjs_c_bridge.dll')；
  // DLL 在 flutter_js 套件 windows/shared/ 底下，複製到套件根目錄讓 LoadLibrary 找得到。
  // 幂等：已存在且大小相同就跳過（兩個測試檔並行跑時不互搶）。
  setUpAll(() async {
    final home = Platform.environment['LOCALAPPDATA']!;
    final candidates = <String>[
      '$home\\Pub\\Cache\\hosted\\pub.dev',
      'C:\\Users\\CPXru\\pub-cache-data\\hosted\\pub.dev',
    ];
    for (final dir in candidates) {
      final d = Directory(dir);
      if (!d.existsSync()) continue;
      final pkgs = d
          .listSync()
          .whereType<Directory>()
          .where((x) => x.path.contains('flutter_js-'))
          .toList();
      if (pkgs.isEmpty) continue;
      final dll = File('${pkgs.first.path}\\windows\\shared\\quickjs_c_bridge.dll');
      if (dll.existsSync()) {
        final dst = File('quickjs_c_bridge.dll');
        if (!dst.existsSync() || dst.lengthSync() != dll.lengthSync()) {
          try {
            dll.copySync('quickjs_c_bridge.dll');
          } catch (_) {}
        }
        break;
      }
    }
  });

  test('1. QuickJS 載入與基本求值', () {
    final rt = getJavascriptRuntime(xhr: false);
    final r = rt.evaluate('1 + 2');
    expect(r.stringResult, '3');
    final f = rt.evaluate('(function(a,b){ return a*b; })');
    expect(f.isError, false);
  });

  test('2. JS→Dart 同步橋（sendMessage／onMessage）', () {
    final rt = getJavascriptRuntime(xhr: false);
    String? received;
    rt.onMessage('PA_PING', (args) {
      received = args.toString();
      return {'pong': true, 'echo': args};
    });
    rt.evaluate('''
      var __res = sendMessage('PA_PING', JSON.stringify({hello: 'world'}));
    ''');
    expect(received, isNotNull);
    expect(received, contains('world'));
  });

  test('3. 沙盒隔離面：無 dart:io／process／require／未封裝 fetch', () {
    final rt = getJavascriptRuntime(xhr: false);
    final caps = rt.evaluate(
        'typeof dartIO + "|" + typeof process + "|" + typeof require + "|" + typeof fetch + "|" + typeof XMLHttpRequest');
    expect(caps.stringResult, 'undefined|undefined|undefined|undefined|undefined');
  });
}
