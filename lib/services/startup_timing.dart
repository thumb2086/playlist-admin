import 'log_manager.dart';

/// R17 啟動計時：量各啟動階段／鉤子耗時，寫一行 DEBUG 級 session log
/// （[LogManager.debug]：設定頁 debug 模式關閉時靜默＝release 預設不落盤；
/// 使用者開 debug 模式時可見，`tools/bench.ps1` 也靠這幾行抓數字）。
///
/// 行格式固定：`[啟動計時] <名稱> <毫秒>ms`；里程碑另加「(累計)」尾綴
/// 表示「距 main() 進入」而不是「該步本身耗時」。
class StartupTiming {
  /// main() 進入錨點（首次存取類別時啟動；main 第一行就先碰它）。
  static final Stopwatch _sinceBoot = Stopwatch()..start();

  /// 里程碑：記「距 main() 進入」的累計毫秒。
  static void mark(String name) {
    LogManager.instance
        .debug('[啟動計時] $name ${_sinceBoot.elapsedMilliseconds}ms(累計)');
  }

  /// 包住同步呼叫量耗時（不改變呼叫時機與例外行為）。
  static T run<T>(String name, T Function() fn) {
    final sw = Stopwatch()..start();
    try {
      return fn();
    } finally {
      LogManager.instance.debug('[啟動計時] $name ${sw.elapsedMilliseconds}ms');
    }
  }

  /// 包住 Future 量耗時（await 語意與錯誤傳播完全不變）。
  static Future<T> runAsync<T>(String name, Future<T> Function() fn) async {
    final sw = Stopwatch()..start();
    try {
      return await fn();
    } finally {
      LogManager.instance.debug('[啟動計時] $name ${sw.elapsedMilliseconds}ms');
    }
  }

  /// 給 fire-and-forget 鏈用：回傳原 Future，完成時補記一行；
  /// 不 await、不吞錯（whenComplete 會把原錯誤原樣重丟）。
  static Future<T> track<T>(String name, Future<T> f) {
    final sw = Stopwatch()..start();
    return f.whenComplete(() {
      LogManager.instance.debug('[啟動計時] $name ${sw.elapsedMilliseconds}ms');
    });
  }
}
