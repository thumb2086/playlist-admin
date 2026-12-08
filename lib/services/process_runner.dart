import 'dart:async';
import 'dart:io';

/// 統一 process 執行入口（後端 Phase 2 第一步）：參數陣列直呼、逾時強制結束。
///
/// 為什麼不用 `Process.run(...).timeout`：那種逾時只放棄等待的 future，
/// 底層 ffmpeg 行程不會被殺，會變殭屍繼續吃 CPU。這裡用 Process.start +
/// exitCode.timeout 實作，到期直接 kill，回傳值與 ProcessResult 相容，
/// 呼叫端原本的 `result.exitCode / stdout / stderr` 不用改。
class ProcessRunner {
  ProcessRunner._();

  static Future<ProcessResult> run(
    String exe,
    List<String> args, {
    Duration timeout = const Duration(minutes: 10),
    String? workingDirectory,
    Map<String, String>? environment,
    bool includeParentEnvironment = true,
  }) async {
    final proc = await Process.start(
      exe,
      args,
      workingDirectory: workingDirectory,
      environment: environment ?? const {},
      includeParentEnvironment: includeParentEnvironment,
    );
    // stdout/stderr 以系統編碼解碼（與 Process.run 預設行為一致，給 ffmpeg/ffprobe 等文字輸出用）。
    final outF = proc.stdout.transform(const SystemEncoding().decoder).join();
    final errF = proc.stderr.transform(const SystemEncoding().decoder).join();
    try {
      final code = await proc.exitCode.timeout(timeout);
      return ProcessResult(proc.pid, code, await outF, await errF);
    } on TimeoutException {
      proc.kill(ProcessSignal.sigkill);
      rethrow;
    }
  }
}
