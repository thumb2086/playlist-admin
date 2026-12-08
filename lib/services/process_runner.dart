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
    bool runInShell = false,
    bool rawBytes = false,
  }) async {
    final proc = await Process.start(
      exe,
      args,
      workingDirectory: workingDirectory,
      environment: environment ?? const {},
      includeParentEnvironment: includeParentEnvironment,
      runInShell: runInShell,
    );
    // 預設以系統編碼解碼文字（與 Process.run 預設行為一致）；
    // rawBytes=true 時回傳 List<int> 原始位元組（給 metadata_reader 讀 JSON/封面 bytes 用）。
    final Future<dynamic> outF = rawBytes
        ? proc.stdout.fold<List<int>>(<int>[], (acc, c) => acc..addAll(c))
        : proc.stdout.transform(const SystemEncoding().decoder).join();
    final Future<dynamic> errF = rawBytes
        ? proc.stderr.fold<List<int>>(<int>[], (acc, c) => acc..addAll(c))
        : proc.stderr.transform(const SystemEncoding().decoder).join();
    try {
      final code = await proc.exitCode.timeout(timeout);
      return ProcessResult(proc.pid, code, await outF, await errF);
    } on TimeoutException {
      proc.kill(ProcessSignal.sigkill);
      rethrow;
    }
  }
}
