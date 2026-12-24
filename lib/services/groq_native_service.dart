import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:logger/logger.dart';
import 'config_service.dart';
import 'upload_budget.dart';
import 'process_runner.dart';

final _log = Logger(printer: PrettyPrinter(methodCount: 0));

/// 不可重試的 Groq HTTP 錯誤（400/401/413 等）：直接 rethrow，不進重試。
/// （舊寫法用字串比對 status code，'0' 對任何含 0 的訊息恆真，
/// 會把 400 也當 transient 空轉好幾分鐘。）
class _GroqFatalException implements Exception {
  final int status;
  final String body;
  _GroqFatalException(this.status, this.body);
  @override
  String toString() => 'Groq 失敗 $status: $body';
}

/// 分段轉錄**部分**失敗（整集不算成功）。
///
/// 單獨一個型別，是為了讓呼叫端能區分「永久性失敗」與「下輪重試就好」：
/// 整集要留到下一輪，**不能把半截內容寫進檔案**。
/// 上游整體故障（429/5xx/連線中止/逾時）—— 全部 key 與重試耗盡後拋出。
/// status == 0 代表沒收到 HTTP 回應（SocketException/ClientException/TimeoutException）。
class _GroqUpstreamException implements Exception {
  final int status;
  final String body;
  _GroqUpstreamException(this.status, this.body);
  @override
  String toString() => 'Groq 上游故障 (HTTP $status): $body';
}

class _PartialChunkFailure implements Exception {
  final String message;
  _PartialChunkFailure(this.message);
  @override
  String toString() => message;
}

/// 音檔本身損毀（MP3 檔頭宣稱的時長大於實際可解碼的資料）。
///
/// 呼叫端應該**刪掉這個音檔重新下載**，而不是留著反覆重試。
/// 2026-10-15 實測：科技浪 EP27 檔頭寫 49.1 分鐘、實際只有 2.9 分鐘
/// （下載中斷留下無效位元組），結果只轉出 923 字卻被當成成功。
class CorruptAudioException implements Exception {
  final String message;
  CorruptAudioException(this.message);
  @override
  String toString() => message;
}

/// Groq REST API 原生 Dart 客戶端（取代 Python bridge）。
/// 直接呼叫 api.groq.com，不需要 Python/yt-dlp。
///
/// 支援多 API Key 輪替、429/5xx 自動重試、音檔自動分段、代理、錯誤日誌。
class GroqNativeService {
  GroqNativeService._();
  static final instance = GroqNativeService._();

  // ── API Key 管理 ──────────────────────────────────────
  List<String> _keys = [];
  int _keyIndex = 0;

  /// 設定 API Key（可傳入 CSV 格式的多 key）。
  void setApiKey(String keysCsv) {
    _keys = keysCsv.split(',').map((k) => k.trim()).where((k) => k.isNotEmpty).toList();
    _keyIndex = 0;
  }

  String get apiKey => _keys.isNotEmpty ? _keys.first : '';
  bool get hasApiKey => _keys.isNotEmpty;
  int get keyCount => _keys.length;

  /// 取得目前輪替中的 key，並推進到下一個。
  String _nextKey() {
    if (_keys.isEmpty) throw Exception('未設定 Groq API Key');
    final key = _keys[_keyIndex % _keys.length];
    _keyIndex++;
    return key;
  }

  Future<void> loadFromEnv() async {
    // String.fromEnvironment 讀的是編譯期 --dart-define，不是 OS 環境變數：
    // 兩個都查，OS env 優先。
    final osKey = Platform.environment['GROQ_API_KEY'] ?? '';
    if (osKey.isNotEmpty) {
      _keys = [osKey];
      return;
    }
    const defineKey = String.fromEnvironment('GROQ_API_KEY', defaultValue: '');
    if (defineKey.isNotEmpty) _keys = [defineKey];
  }

  /// 啟動時 async 查 proxy（不阻塞第一次請求）。
  Future<void> preloadProxy() async {
    if (_proxyResolved) return;
    // 只從環境變數讀 proxy（不讀 Windows Registry，因為不可靠）
    for (final name in ['HTTPS_PROXY', 'https_proxy', 'HTTP_PROXY', 'http_proxy']) {
      final v = Platform.environment[name];
      if (v != null && v.isNotEmpty) {
        _cachedProxy = v;
        _proxyResolved = true;
        return;
      }
    }
    _proxyResolved = true;
  }

  // ── 常量 ──────────────────────────────────────────────
  /// 每段音訊的大小上限。
  ///
  /// 實測 `stt.twonline.dpdns.org` 的單請求上限就是 20MB：20.2MB / 20.5MB
  /// 直傳成功，34MB 明確回 413，110MB / 130MB 是連線被中途切斷
  /// （SocketException "Write failed"）。所以分段是必須的，沒法靠直傳省。
  ///
  /// 環境變數 `PA_TRANSCRIBE_MAX_MB` 可覆寫。
  static int get _maxFileSize {
    final mb = int.tryParse(
            Platform.environment['PA_TRANSCRIBE_MAX_MB'] ?? '') ??
        0;
    if (mb > 0) return mb * 1024 * 1024;
    return _defaultMaxFileSize;
  }

  static const int _defaultMaxFileSize = 20 * 1024 * 1024; // 20 MB
  /// 目前生效的分段大小（診斷/測試用）。
  static int get maxFileSizeBytes => _maxFileSize;
  /// 分段秒數（5 分鐘）。
  ///
  /// 刻意維持「短段」而不是「塞滿 20MB」：上游 Groq 限流是
  /// **20 RPM/key × 24 把 = 480 RPM**（2026-10-15 實測額度）。
  /// 限流算請求數不算流量，所以在 RPM 固定的前提下，**段越短吞吐越高**
  ///（每請求固定佔用一個 slot 的時間，段長決定 slot 週期）。
  /// 32kbps 下 5 分鐘段 = 1.14MB，只用掉端點 20MB 上限的 6%，
  /// 但換到的是 4 倍的請求並發密度——這才是瓶頸所在。
  ///
  /// 用環境變數 `PA_TRANSCRIBE_CHUNK_SEC` 可覆寫。
  static int get _chunkDurationSec {
    final v = int.tryParse(
            Platform.environment['PA_TRANSCRIBE_CHUNK_SEC'] ?? '') ??
        0;
    return v > 0 ? v : _defaultChunkDurationSec;
  }

  static const int _defaultChunkDurationSec = 300; // 5 分鐘

  /// 二次分段秒數（處理主分段仍過大的情況）。
  static const int _subChunkDurationSec = 60;

  /// 分段音訊的編碼參數（Whisper 官方建議的輸入格式：16kHz mono）。
  ///
  /// 這裡用 MP3 而不是 FLAC 是量測後的決定——舊版轉 FLAC
  /// (`-compression_level 0`) 會讓檔案**變大**：本機音檔平均 127kbps
  /// （YouTube 音訊），轉出來反而是原檔的 158%~234%（20.5MB → 48MB）。
  /// FLAC level0 是「快而不壓」，對語音等於沒壓縮力。
  ///
  /// 改成 `libmp3lame 32k` 後實測壓到原檔的 16.7%~25.3%：
  /// 130.1MB → 21.7MB、34MB → 8.6MB、20.5MB → 5.2MB。
  /// 逐字稿重抓的總上傳量因此從 19.68GB 降到約 2.4GB（-88%）。
  ///
  /// 32kbps 是取捨點：Whisper 對 16kHz mono 語音轉錄綽綽有餘，再往下
  /// （24k/16k）能再省 1GB，但會犧牲準確率，不划算。
  /// 可用環境變數 `PA_TRANSCRIBE_KBPS` 覆寫。
  static List<String> get _encodeArgs {
    final kbps = int.tryParse(
            Platform.environment['PA_TRANSCRIBE_KBPS'] ?? '') ??
        _defaultTranscribeKbps;
    return [
      '-ar', '16000',
      '-ac', '1',
      '-c:a', 'libmp3lame',
      '-b:a', '${kbps > 0 ? kbps : _defaultTranscribeKbps}k',
    ];
  }

  static const int _defaultTranscribeKbps = 32;

  /// 每集的分段併發（環境變數 `PA_CHUNK_CONCURRENCY` 可覆寫）。
  static const int _defaultChunkConcurrency = 4;
  /// 最大重試次數（每個 key 嘗試一次，外加 2 次額外重試）
  static const int _maxRetries = 2;

  // ── 客戶端限流（token bucket）────────────────────────
  //
  // 為什麼需要：上游 STT 服務的實際天花板實測約 100 RPM
  // （併發 16 → 100 RPM 零錯；併發 32 → 3 次 429）。
  // 超過就回 429，而 429 會觸發重試 → 請求數暴增 → 限流更嚴重，
  // 形成死亡螺旋：2026-10-15 實測 34 集成功 / 49 集「0 字」失敗。
  //
  // 與其事後重試，不如**事前限流**卡在天花板之下，讓 429 根本不發生。
  // 預設 85 RPM（約 15% 安全餘裕），可用 PA_STT_RPM 覆寫。
  static int get _rpmLimit {
    final v = int.tryParse(Platform.environment['PA_STT_RPM'] ?? '') ?? 0;
    return v > 0 ? v : _defaultRpmLimit;
  }

  static const int _defaultRpmLimit = 85;

  static final List<DateTime> _rpmWindow = <DateTime>[];
  static Completer<void>? _rpmGate;
  static Timer? _rpmTimer;

  /// 取得一個請求配額；速率已滿就等到有筆滑出 60 秒窗口為止。
  ///
  /// Dart 是單執行緒，同步區段天然序列化，所以不需要額外鎖。
  /// 所有等待者共用一個 gate，喚醒後各自重新搶配額（誰先到誰拿）。
  static Future<void> _acquireSlot() async {
    final limit = _rpmLimit;
    if (limit <= 0) return; // 0 = 不限流
    while (true) {
      final now = DateTime.now();
      while (_rpmWindow.isNotEmpty &&
          now.difference(_rpmWindow.first) >=
              const Duration(seconds: 60)) {
        _rpmWindow.removeAt(0);
      }
      if (_rpmWindow.length < limit) {
        _rpmWindow.add(now);
        return;
      }
      final waitMs = _rpmWindow.first
              .add(const Duration(seconds: 61))
              .difference(now)
              .inMilliseconds
          .clamp(20, 61000);
      final gate = _rpmGate ??= Completer<void>();
      _rpmTimer?.cancel();
      _rpmTimer = Timer(Duration(milliseconds: waitMs), () {
        _rpmGate = null;
        if (!gate.isCompleted) gate.complete();
      });
      await gate.future;
    }
  }

  /// 429 專用的指數退避（含 jitter）。
  /// 舊版固定 3+3n 秒，對限流而言退太快 → 重試立刻又撞回去。
  static Future<void> _rateLimitBackoff(int attempt) async {
    final base = 5 * (1 << attempt.clamp(0, 4)); // 5,10,20,40,80 秒
    final jitter = (base * 0.3 * (DateTime.now().millisecond % 100) / 100.0)
        .round();
    final wait = Duration(seconds: base + jitter);
    _log.w('[Groq] 429 限流，退避 ${wait.inSeconds}s（第 ${attempt + 1} 次）');
    await Future<void>.delayed(wait);
  }

  // ── HTTP 狀態碼分類 ──────────────────────────────────
  static const _retryableStatuses = {0, 429, 500, 502, 503};
  /// 413 = 上游（多半是中轉）拒收 body 太大：提示改小 PA_TRANSCRIBE_MAX_MB
  static const _payloadTooLarge = 413;

  // ── 代理 (Proxy) 支援 ────────────────────────────────
  String? _cachedProxy;
  bool _proxyResolved = false;
  http.Client? _cachedClient;
  static bool _proxyCertWarned = false;

  /// 從環境變數或 Windows Registry 讀取代理設定（只查一次，結果快取）。
  String? _resolveProxy() {
    if (_proxyResolved) return _cachedProxy;
    // 1. 嘗試環境變數
    for (final name in ['HTTPS_PROXY', 'https_proxy', 'HTTP_PROXY', 'http_proxy']) {
      final v = Platform.environment[name];
      if (v != null && v.isNotEmpty) {
        _cachedProxy = v;
        _proxyResolved = true;
        return _cachedProxy;
      }
    }
    // 2. 嘗試 Windows Registry（async，不堵塞 event loop）
    _proxyResolved = true;
    _cachedProxy = null;
    return _cachedProxy;
  }

  /// 設定代理 URL（從外部 async 查好後傳入）。
  void setProxy(String? proxy) {
    _cachedProxy = proxy;
    _proxyResolved = true;
  }

  /// 建立支援代理的 HTTP Client（快取，不重複建立）。
  http.Client _createClient() {
    if (_cachedClient != null) return _cachedClient!;
    final proxy = _resolveProxy();
    if (proxy == null) {
      _cachedClient = http.Client();
      return _cachedClient!;
    }

    try {
      final proxyUri = Uri.parse(proxy);
      final proxyHost = proxyUri.host;
      final proxyPort = proxyUri.port;
      final httpClient = HttpClient();
      httpClient.findProxy = (uri) {
        return 'PROXY $proxyHost:$proxyPort';
      };
      // 忽略 SSL 憑證錯誤（代理常見問題）。注意：代理可見明文流量
      // （含 API key），僅在信任的網路使用代理。
      if (!_proxyCertWarned) {
        _proxyCertWarned = true;
        _log.w('[Groq] 代理模式略過 TLS 憑證驗證，僅信任的網路可使用代理');
      }
      httpClient.badCertificateCallback = (cert, host, port) => true;
      _cachedClient = IOClient(httpClient);
    } catch (e) {
      _log.w('[Groq] 代理設定解析失敗: $e，使用直接連線');
      _cachedClient = http.Client();
    }
    return _cachedClient!;
  }

  // ── 錯誤日誌 ─────────────────────────────────────────
  /// 將轉錄錯誤寫入 stt_errors.log。
  static Future<void> _logError({
    required String audioPath,
    required int statusCode,
    required String responseBody,
    Exception? error,
    required int keysTried,
  }) async {
    try {
      final logDir = Directory('${Directory.current.path}\\logs');
      if (!await logDir.exists()) await logDir.create(recursive: true);
      final logFile = File('${logDir.path}\\stt_errors.log');
      final now = DateTime.now();
      final ts = '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')} '
          '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}';
      final fileSize = await File(audioPath).exists() ? await File(audioPath).length() : 0;
      final sb = StringBuffer()
        ..writeln('\n--- $ts ---')
        ..writeln('File: $audioPath')
        ..writeln('Size: ${fileSize ~/ 1024}KB')
        ..writeln('Status: $statusCode')
        ..writeln('Body: ${responseBody.length > 500 ? responseBody.substring(0, 500) : responseBody}')
        ..writeln('Error: ${error != null ? error.toString().substring(0, error.toString().length.clamp(0, 300)) : "none"}')
        ..writeln('Keys tried: $keysTried');
      await logFile.writeAsString(sb.toString(), mode: FileMode.append, flush: true);
    } catch (_) {}
  }

  /// STT 端點（語音轉文字）。
  ///
  /// 目前統一打 STT 專用端點：認證 header 是 `X-API-Key`（不是 Bearer）。
  /// 模型名、multipart 格式、回應格式、計費皆與原本相同。
  /// 覆寫方式：環境變數 `PA_STT_BASE_URL`（優先於 config）。
  // 預設走自家 CF 中轉（config 的 stt_base_url，預設 groq.zixilive.dpdns.org）；
  // 清空 stt_base_url（存空字串）＝直連 api.groq.com（gsk_ key）。
  // 背景：自架 STT（stt.twonline.dpdns.org）是繞過 Vercel 4.3MB body 限制
  // 而架設的 byte 代理（lease/report 計費）。全面改 CF 後該限制不存在了，
  // 而且 2026-11-15 該服務整體掛掉（530/1033），整批轉錄失敗。
  static String sttBaseUrl() {
    final env = Platform.environment['PA_STT_BASE_URL']?.trim() ?? '';
    if (env.isNotEmpty) return env.replaceAll(RegExp(r'/+$'), '');
    // 預設走 CF 中轉（config 可改；空字串 = 直連 api.groq.com）
    final cfg = ConfigService.instance.config.sttBaseUrl.trim();
    return cfg.replaceAll(RegExp(r'/+$'), '');
  }

  /// 自架中轉（groq.zixilive.dpdns.org）的 STT 認證 token。
  /// 中轉的 /v1/audio/transcriptions 只吃 ak_ 或 ROUTER_TOKEN，
  /// 不吃 Groq 原生 gsk_ key，所以走中轉時必須另外給這支。
  /// 未設 → 沿用 Groq 原生 key（直連 api.groq.com 時的正確行為）。
  static String? sttToken() {
    final env = Platform.environment['PA_STT_TOKEN']?.trim() ?? '';
    if (env.isNotEmpty) return env;
    final cfg = ConfigService.instance.config.sttToken.trim();
    return cfg.isEmpty ? null : cfg;
  }

  /// 走中轉但沒 token 時，中轉只吃 ak_/ROUTER_TOKEN，gsk_ 會被 401。
  /// 這種情況退回直連 api.groq.com（用原生 key），不要讓 STT 整條死掉。
  static bool sttNeedsDirectFallback() =>
      sttBaseUrl().isNotEmpty && sttToken() == null;

  /// 轉錄端點：端點有值 → 中轉／自架 STT；清空 → 直連 api.groq.com。
static String transcribeUrl() {
  final b = sttBaseUrl();
  if (b.isEmpty || sttNeedsDirectFallback()) return directSttUrl;
  return '$b/v1/audio/transcriptions';
}

  /// 直連 api.groq.com 的音訊轉錄端點（STT 服務整體掛掉時的回退）。
  static const directSttUrl = 'https://api.groq.com/openai/v1/audio/transcriptions';

  // ── STT 斷路器 ─────────────────────────────────────────────
  /// STT 服務整體故障（連線中止/5xx）時，10 分鐘內全部分段直接走
  /// api.groq.com 直連，不再把時間浪費在連線中止的端點上。
  /// （2026-11-15 事故：STT 整體掛掉，整批分段轉錄 0 成功。）
  /// 設 `PA_TRANSCRIBE_FALLBACK_GROQ=0` 可關閉此回退。
  static DateTime? _sttDownUntil;
  static const Duration _sttCooldown = Duration(minutes: 10);
  static bool get _sttFallbackEnabled => (Platform.environment['PA_TRANSCRIBE_FALLBACK_GROQ'] ?? '1').trim() != '0';
  static bool _sttUnavailable() =>
      _sttDownUntil != null && DateTime.now().isBefore(_sttDownUntil!);
  static void _markSttDown() =>
      _sttDownUntil = DateTime.now().add(_sttCooldown);

  /// Groq 端點：groqBaseUrl 有值 → 自建 router（OpenAI 相容 /v1/*，
  /// 上游 key 由 router 輪替、本端 key 退居驗證）；留空 → 官方。
  /// 註：STT 轉錄已改走 [transcribeUrl]，這支保留給其他 OpenAI 相容呼叫。
  static String apiUrl(String path, String baseUrl) {
    final b = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    if (b.isNotEmpty) return '$b/v1$path';
    return 'https://api.groq.com/openai/v1$path';
  }

  // ── 單檔轉錄（含重試 + key 輪替） ───────────────────
  /// Whisper 語音轉文字。遇到 429/5xx 時自動換 key 重試。
  /// STT 端點整體故障時自動回退直連 api.groq.com（`PA_TRANSCRIBE_FALLBACK_GROQ=0` 關閉）。
  Future<String> transcribe(
    String filePath, {
    String model = 'whisper-large-v3-turbo',
    String? language,
  }) async {
    if (_keys.isEmpty) throw Exception('未設定 Groq API Key');
    // 預設模式（未設 PA_STT_BASE_URL）：直接 api.groq.com，沒有 STT 這一層可救
    final sttConfigured = sttBaseUrl().isNotEmpty;
    if (!sttConfigured || (_sttFallbackEnabled && _sttUnavailable())) {
      return _transcribeAgainst(directSttUrl,
          filePath: filePath, model: model, language: language);
    }
    try {
      return await _transcribeAgainst(transcribeUrl(),
          filePath: filePath, model: model, language: language);
    } on _GroqFatalException {
      rethrow; // 決定性錯誤（4xx）——直連也會失敗，不回退
    } catch (e) {
      final infra =
          e is _GroqUpstreamException && (e.status == 0 || e.status >= 500);
      if (!_sttFallbackEnabled || !infra) rethrow;
      _log.w('[Groq] STT 端點整體故障 ($e)，改走 api.groq.com 直連');
      try {
        final text = await _transcribeAgainst(directSttUrl,
            filePath: filePath, model: model, language: language);
        _markSttDown();
        return text;
      } catch (_) {
        rethrow;
      }
    }
  }

  /// 實際對某個端點 POST multipart（key 輪替 + 重試）。
  /// [endpointUrl] 可以是 STT（X-API-Key）或直連 api.groq.com（Bearer）——
  /// 表單欄位與回應格式都是 OpenAI 相容，兩個 header 都送即可。
  Future<String> _transcribeAgainst(
    String endpointUrl, {
    required String filePath,
    required String model,
    String? language,
  }) async {
    final totalAttempts = _keys.length + _maxRetries;
    Exception? lastError;
    String lastBody = '';
    int lastStatus = 0;

    for (int attempt = 0; attempt < totalAttempts; attempt++) {
      final key = _nextKey();
      http.Client? client;
      try {
        // 客戶端限流：卡在天花板之下，讓 429 根本不發生（見 _rpmLimit 說明）。
        await _acquireSlot();
        client = _createClient();
        final file = await http.MultipartFile.fromPath('file', filePath);
        // STT 端點認證：自架中轉（groq.zixilive.dpdns.org）只吃 ak_/ROUTER_TOKEN，
        // 不吃 Groq 原生 gsk_ key → 有 PA_STT_TOKEN 時改用它。
        final sttTok = sttToken();
        final authKey = (sttTok != null && endpointUrl != directSttUrl) ? sttTok : key;
        final request = http.MultipartRequest(
          'POST',
          Uri.parse(endpointUrl),
        )
          ..headers['X-API-Key'] = authKey
          ..headers['Authorization'] = 'Bearer $authKey'
          ..fields['model'] = model
          ..fields['response_format'] = 'verbose_json'
          ..files.add(file);
        // 上傳流量預算守門：預算用盡直接擋下（呼叫端當「跳過」而非失敗）。
        // 放在真正送出前，重試也會再記一次（瞞報等於沒上限）。
        UploadBudget.charge(file.length);

        // 逾時要跟著分段長度放大：5 分鐘段 300 秒剛好，20 分鐘段就得
        // 等更久（Whisper 轉錄時間約略隨音訊長度成長）。用 60 秒 +
        // 每分段秒數 ×1.5，5 分鐘段→765秒、20 分鐘段→1860秒。
        final timeoutSec = 60 + (_chunkDurationSec * 1.5).round();
        final streamedResponse =
            await client.send(request).timeout(Duration(seconds: timeoutSec));
        final body = await streamedResponse.stream.bytesToString();
        final sc = streamedResponse.statusCode;
        lastBody = body;
        lastStatus = sc;

        if (sc == 200) {
          final data = jsonDecode(body);
          return data['text'] as String? ?? '';
        }

        // 429 單獨處理：指數退避 + jitter。舊版固定 3+3n 秒，
        // 對限流而言退太快 → 重試立刻又撞回去，惡化成死亡螺旋
        // （2026-10-15：34 集成功 / 49 集 0 字失敗）。
        if (sc == 429) {
          lastError = Exception('Groq 429 限流: $body');
          if (attempt + 1 >= totalAttempts) break;
          await _rateLimitBackoff(attempt);
          continue;
        }

        // 可重試的錯誤：5xx (Server Error), 0 (無回應)
        if (_retryableStatuses.contains(sc)) {
          final delay = Duration(seconds: 3 + attempt * 3);
          _log.w('[Groq] HTTP $sc，第 ${attempt + 1}/$totalAttempts 次重試，等待 ${delay.inSeconds}s');
          await Future<void>.delayed(delay);
          lastError = Exception('Groq 轉錄失敗 $sc: $body');
          continue;
        }

        // 不可重試的錯誤（400, 401, 413 等）：typed exception，
        // catch 端直接 rethrow，不做字串比對。
        // 413 特別註明是「段太大」——舊版回空字串被當成
        // 「逐字稿過短」而無聲跳過，浪費整份音檔的流量。
        throw _GroqFatalException(
          sc,
          sc == _payloadTooLarge
              ? '上游拒收（413 段太大）：請調小 PA_TRANSCRIBE_MAX_MB'
              : body,
        );
      } on TimeoutException {
        final delay = Duration(seconds: 3 + attempt * 3);
        _log.w('[Groq] 逾時，第 ${attempt + 1}/$totalAttempts 次重試');
        await Future<void>.delayed(delay);
        lastError = Exception('Groq 轉錄逾時 (${filePath.split('\\').last})');
      } on SocketException catch (e) {
        final delay = Duration(seconds: 3 + attempt * 3);
        _log.w('[Groq] 網路錯誤: ${e.message}，第 ${attempt + 1}/$totalAttempts 次重試');
        await Future<void>.delayed(delay);
        lastError = Exception('Groq 網路錯誤: ${e.message}');
      } on _GroqFatalException {
        // 不可重試：直接 rethrow，不做 status code 字串比對
        //（舊寫法 '0' 恆真，會把 400 也當 transient 空轉）。
        rethrow;
      } on UploadBudgetExceeded {
        // 流量預算用盡是「永久停止」不是暫時錯誤：
        // 不可重試，且要往上拋讓整個檔案的所有段都停（否則每一段都
        // 各自重試，白燒流量——實測 1.97GB 就是這樣跑掉的）。
        rethrow;
      } finally {
        // cached client stays alive; do not close
      }
    }

    // 所有重試用盡，記錄錯誤到檔案
    await _logError(
      audioPath: filePath,
      statusCode: lastStatus,
      responseBody: lastBody,
      error: lastError,
      keysTried: totalAttempts,
    );

    if (lastStatus == 429) {
      // 429 代表額度／RPM 上限，直連也會一樣失敗 → 不該觸發回退
      throw _GroqUpstreamException(429, lastError?.toString() ?? lastBody);
    }
    throw _GroqUpstreamException(lastStatus, lastError?.toString() ?? lastBody);
  }

  // ── 自動分段轉錄 ────────────────────────────────────
  /// 自動判斷檔案大小，超過 20MB 時以 ffmpeg 分段後逐段轉錄。
  /// [onChunk] 回報進度 (訊息, 0.0~1.0)。
  Future<String> transcribeAutoChunk(
    String filePath, {
    String model = 'whisper-large-v3-turbo',
    String? language,
    void Function(String message, double percent)? onChunk,
  }) async {
    final fileSize = await File(filePath).length();
    if (fileSize <= _maxFileSize) {
      // 小檔案：直接轉錄
      onChunk?.call('上傳音檔中…', 0.1);
      final text = await transcribe(filePath, model: model, language: language);
      onChunk?.call('轉錄完成', 1.0);
      return text;
    }

    // 大檔案：分段轉錄
    onChunk?.call('音檔過大，開始分段…', 0.05);
    final chunks = await _splitAudio(filePath);
    if (chunks.isEmpty) throw Exception('音檔分段失敗：無法產生任何分段');

    onChunk?.call('共 ${chunks.length} 段，分段併行轉錄中…', 0.1);

    final texts = List<String>.filled(chunks.length, '');
    final errors = <String>[];
    final failedChunks = <int>[];
    int done = 0;
    // 流量預算用盡 → 整個檔案立刻停，不再送後續分段
    var budgetHit = false;

    Future<void> transcribeOne(int i) async {
      if (budgetHit) return;
      _log.i('  [chunk ${i + 1}/${chunks.length}] ${chunks[i]}');
      // 分段失敗重試：transcribe() 內部已有 key 輪替 + 指數退避，
      // 但那是「整包嘗試」都失敗才回來；瞬時性的連線中斷再給一次機會。
      Exception? last;
      for (var round = 0; round < 2; round++) {
        try {
          final text = await transcribe(chunks[i], model: model, language: language);
          if (text.trim().isNotEmpty) {
            texts[i] = text;
            return;
          }
          last = Exception('回傳空字串');
          break; // 空字串重試沒意義
        } on UploadBudgetExceeded catch (e) {
          // 預算用盡：不記為分段錯誤，直接中止整個檔案（否則每段都白燒）
          budgetHit = true;
          _log.w('  流量預算用盡，中止剩餘分段: $e');
          return;
        } catch (e) {
          last = e is Exception ? e : Exception('$e');
          if (round == 0) {
            _log.w('  [chunk ${i + 1}] 第 1 次失敗，重試中: $e');
            await Future<void>.delayed(const Duration(seconds: 5));
          }
        }
      }
      // 記錄失敗（原本只寫進 _log，CLI 完全看不到，導致「部分逐字稿」
      // 被當成成功寫入而無人察覺）
      _log.w('  [chunk ${i + 1}] 轉錄失敗: $last');
      if (errors.length < 5) errors.add('${i + 1}: $last');
      failedChunks.add(i);
      done++;
      final pct = 0.1 + (0.9 * (done / chunks.length));
      onChunk?.call('轉錄中 $done/${chunks.length} 段…', pct);
    }

    // 真 worker pool：固定並發數，共用 index queue。
    // 原本 strided batching 第一批就 ceil(n/4) 全開，
    // 60s sub-chunk 下可達數十個並發上傳 → 429 風暴 + 記憶體爆。
    //
    // 並發數用環境變數調（PA_CHUNK_CONCURRENCY），因為總併發 =
    // 集數並行(groq_concurrency) × 這個值，兩者一起調很容易撞到
    // STT 端點的承受度——要改不用重新編譯。
    final workers = (int.tryParse(
                Platform.environment['PA_CHUNK_CONCURRENCY'] ?? '') ??
            _defaultChunkConcurrency)
        .clamp(1, 16);
    _log.i('  [groq] 分段併發 $workers（總併發 ${ConfigService.instance.config.groqConcurrency.clamp(1, 8)} × $workers）');
    int next = 0;
    Future<void> worker() async {
      while (true) {
        final i = next++;
        if (i >= chunks.length) return;
        await transcribeOne(i);
      }
    }
    await Future.wait(List.generate(workers, (_) => worker()));

    // 清理暫存分段：只刪 temp dir 裡的 chunk。fallback 回傳原檔時
    // chunks==[filePath]，那個是使用者原檔，絕對不可刪。
    for (final c in chunks) {
      if (!c.contains('groq_chunk_')) continue;
      try { await File(c).delete(); } catch (_) {}
    }
    try {
      final d = File(chunks.first).parent;
      if (d.path.contains('groq_chunk_')) d.deleteSync(recursive: true);
    } catch (_) {}

    // 全段失敗 → 拋出真因（以前回空字串，上層誤判「逐字稿過短」）
    final nonEmpty = texts.where((t) => t.trim().isNotEmpty).length;
    if (errors.isNotEmpty && nonEmpty == 0) {
      throw Exception('分段轉錄全部失敗（${errors.length}/${chunks.length} 段）：'
          '${errors.join(' / ')}');
    }
    // **部分分段失敗 → 也視為整集失敗**。
    //
    // 舊版只 warn 就回傳剩餘的段落，上層會把「只有第 1 段」的半截逐字稿
    // 當成成功寫入（2026-10-15 實測：59 分鐘的集數只轉出 923 字，
    // 開頭是「科技浪Hello大家好歡迎收聽」——只拿到第一段，後面全沒）。
    // 半截逐字稿進 RAG 比沒有更糟：會讓人以為整集都談過那些內容。
    // 寧可這集標記失敗、下一輪重試，也不要寫入不完整的內容。
    if (failedChunks.isNotEmpty) {
      throw _PartialChunkFailure(
        '${failedChunks.length}/${chunks.length} 段轉錄失敗'
        '（第 ${failedChunks.take(5).map((i) => i + 1).join('、')} 段）：'
        '${errors.take(2).join(' / ')}',
      );
    }

    onChunk?.call('轉錄完成', 1.0);
    return texts.where((t) => t.isNotEmpty).join('\n');
  }

  // ── ffmpeg 分段邏輯 ─────────────────────────────────
  /// 取得 ffmpeg 路徑
  String get _ffmpeg => ConfigService.instance.config.resolvedFfmpegPath;

  /// 取得 ffprobe 路徑（嘗試 ffmpeg 同目錄下的 ffprobe，否則 fallback 到 ffmpeg）
  String get _ffprobe {
    final ffmpegDir = _ffmpeg;
    // 嘗試把 ffmpeg.exe 換成 ffprobe.exe
    if (ffmpegDir.toLowerCase().endsWith('ffmpeg.exe')) {
      return '${ffmpegDir.substring(0, ffmpegDir.length - 10)}ffprobe.exe';
    }
    return 'ffprobe';
  }

  /// 用 ffprobe 取得音檔秒數
  Future<double> _getDuration(String filePath) async {
    try {
      final result = await ProcessRunner.run(_ffprobe, [
        '-v', 'error',
        '-show_entries', 'format=duration',
        '-of', 'default=noprint_wrappers=1:nokey=1',
        filePath,
      ]);
      if (result.exitCode == 0) {
        return double.tryParse(result.stdout.toString().trim()) ?? 0;
      }
    } catch (_) {}
    return 0;
  }

  /// 以 ffmpeg 切割音檔為多個 MP3 分段（16kHz mono / libmp3lame，見 [_encodeArgs]）。
  /// 回傳分段檔案路徑列表。
  Future<List<String>> _splitAudio(String filePath) async {
    final duration = await _getDuration(filePath);
    if (duration <= 0) {
      _log.w('ffprobe 取得時長失敗，嘗試直接上傳整檔');
      return [filePath]; // fallback: 直接傳原檔
    }

    final baseName = File(filePath).uri.pathSegments.last;
    final prefix = baseName.replaceAll(RegExp(r'\.[^.]+$'), '');
    final tempDir = Directory.systemTemp.createTempSync('groq_chunk_');

    final chunks = <String>[];
    int unreadableSegments = 0;

    for (int s = 0; s < duration.ceil(); s += _chunkDurationSec) {
      // 檔名索引用獨立的 segIdx，不能用 chunks.length：
      // 某段 ffmpeg 失敗時 `continue` 不會讓 chunks.length 增加，
      // 下一段就會寫進**同一個檔名**把前一段覆蓋掉，最後整份音訊
      // 只剩最後一段的內容（2026-10-15 實測：45 分鐘的集數只轉出
      // 「最後祝大家有個愉快的一週 拜拜」這種結尾語，150 bytes）。
      final segIdx = s ~/ _chunkDurationSec;
      final outPath = '${tempDir.path}\\chunk_${prefix}_$segIdx.mp3';
      final result = await ProcessRunner.run(_ffmpeg, [
        '-y', '-i', filePath,
        '-ss', '$s',
        '-t', '$_chunkDurationSec',
        ..._encodeArgs,
        outPath,
      ]);

      if (result.exitCode != 0 || !await File(outPath).exists()) {
        _log.w('ffmpeg 分段失敗 (ss=$s): ${result.stderr}');
        unreadableSegments++;
        continue;
      }
      final size0 = await File(outPath).length();
      if (size0 < 1024) {
        // ffmpeg 成功但產出空檔 → 這個位置已經沒有可解碼的音訊。
        // 通常代表音檔本身損毀：MP3 檔頭宣稱的時長大於實際資料
        // （下載中斷會留下大量無效位元組）。
        // 2026-10-15 實測：科技浪 EP27 檔頭寫 49.1 分，實際只有 2.9 分，
        // 結果只轉出 923 字卻被當成成功。
        _log.w('  ss=$s 產出空檔（${size0}B），音檔很可能已損毀');
        try { await File(outPath).delete(); } catch (_) {}
        unreadableSegments++;
        continue;
      }

      final chunkSize = await File(outPath).length();

      // 如果分段仍 > 20MB，二次切為 60 秒段
      if (chunkSize > _maxFileSize) {
        _log.i('  分段 ${chunks.length} 仍 ${chunkSize ~/ 1024 ~/ 1024}MB，二次切分');
        try { await File(outPath).delete(); } catch (_) {}
        final subChunks = await _subSplit(filePath, s, _chunkDurationSec, prefix, tempDir.path);
        chunks.addAll(subChunks);
      } else {
        chunks.add(outPath);
      }
    }

    // 如果完全沒有分段（極短音檔），直接用原檔
    if (chunks.isEmpty) {
      try { tempDir.deleteSync(recursive: true); } catch (_) {}
      return [filePath];
    }

    // 音檔本身損毀 → 直接拋出，不要拿「剩下的幾段」去轉錄。
    // 判斷依據是 ffmpeg 產不出有效音訊：MP3 檔頭的時長只是頭部宣告，
    // 下載中斷的檔案會留下大量無效位元組，解碼到那裡就沒東西了。
    // 2026-10-15 實測：科技浪 EP27 檔頭寫 49.1 分鐘、實際只有 2.9 分鐘，
    // 只轉出 923 字卻被當成成功寫入。全庫掃描發現 83 個這種檔。
    if (unreadableSegments > 0) {
      try { tempDir.deleteSync(recursive: true); } catch (_) {}
      throw CorruptAudioException(
        '音檔損毀：宣稱 ${(duration / 60).round()} 分鐘，'
        '但 ${chunks.length} 段中有 $unreadableSegments 段無法解碼'
        '（ffmpeg 產出空檔，通常是下載中斷留下的無效資料）',
      );
    }

    return chunks;
  }

  /// 二次分段：將某段再切成 60 秒的小段
  Future<List<String>> _subSplit(
    String filePath, int startSec, int totalSec, String prefix, String tempDir,
  ) async {
    final subChunks = <String>[];
    for (int ss = 0; ss < totalSec; ss += _subChunkDurationSec) {
      final outPath = '$tempDir\\chunk_${prefix}_${subChunks.length}.mp3';
      final result = await ProcessRunner.run(_ffmpeg, [
        '-y', '-i', filePath,
        '-ss', '${startSec + ss}',
        '-t', '$_subChunkDurationSec',
        ..._encodeArgs,
        outPath,
      ]);

      if (result.exitCode == 0 && await File(outPath).exists()) {
        final size = await File(outPath).length();
        if (size > 0 && size <= _maxFileSize) {
          subChunks.add(outPath);
        } else if (size > _maxFileSize) {
          _log.w('  60s 分段仍過大 (${size ~/ 1024}KB)，跳過');
          try { await File(outPath).delete(); } catch (_) {}
        }
      }
    }
    return subChunks;
  }

  /// Chat completion（用於 RAG 問答）。
  Future<String> chat(List<Map<String, String>> messages, {String model = 'llama-3.1-8b-instant', int maxTokens = 2048}) async {
    if (_keys.isEmpty) throw Exception('未設定 Groq API Key');

    final totalAttempts = _keys.length + _maxRetries;
    Exception? lastError;
    String lastBody = '';
    int lastStatus = 0;

    for (int attempt = 0; attempt < totalAttempts; attempt++) {
      final key = _nextKey();
      http.Client? client;
      try {
        client = _createClient();
        final resp = await client.post(
          Uri.parse(apiUrl(
              '/chat/completions', ConfigService.instance.config.groqBaseUrl)),
          headers: {
            'Authorization': 'Bearer $key',
            'Content-Type': 'application/json',
          },
          body: jsonEncode({
            'model': model,
            'messages': messages,
            'max_tokens': maxTokens,
          }),
        ).timeout(const Duration(seconds: 120));

        lastBody = resp.body;
        lastStatus = resp.statusCode;

        if (resp.statusCode == 200) {
          final data = jsonDecode(resp.body);
          return data['choices'][0]['message']['content'] as String? ?? '';
        }

        if (_retryableStatuses.contains(resp.statusCode)) {
          final delay = Duration(seconds: 3 + attempt * 3);
          _log.w('[Groq chat] HTTP ${resp.statusCode}，第 ${attempt + 1}/$totalAttempts 次重試');
          await Future<void>.delayed(delay);
          lastError = Exception('Groq chat 失敗 ${resp.statusCode}: ${resp.body}');
          continue;
        }

        throw _GroqFatalException(resp.statusCode, resp.body);
      } on TimeoutException {
        final delay = Duration(seconds: 3 + attempt * 3);
        _log.w('[Groq chat] 逾時，第 ${attempt + 1}/$totalAttempts 次重試');
        await Future<void>.delayed(delay);
        lastError = Exception('Groq chat 逾時');
      } on SocketException catch (e) {
        final delay = Duration(seconds: 3 + attempt * 3);
        _log.w('[Groq chat] 網路錯誤: ${e.message}，第 ${attempt + 1}/$totalAttempts 次重試');
        await Future<void>.delayed(delay);
        lastError = Exception('Groq chat 網路錯誤: ${e.message}');
      } on _GroqFatalException {
        rethrow;
      } finally {
        // cached client stays alive; do not close
      }
    }

    // 所有重試用盡，記錄錯誤
    await _logError(
      audioPath: '[chat-completion]',
      statusCode: lastStatus,
      responseBody: lastBody,
      error: lastError,
      keysTried: totalAttempts,
    );

    throw lastError ?? Exception('Groq chat 失敗：所有 key 和重試已用盡');
  }
}

