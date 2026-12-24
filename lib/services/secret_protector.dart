import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';

/// 敏感欄位靜態保護（SECURITY_PERF_REVIEW P1）：Windows 上用 DPAPI
/// （CryptProtectData，綁使用者帳戶＋機器）加密 config.json 裡的金鑰欄位，
/// 其他平台／Web 維持明文（單機本地檔的威脅模型本來就在帳戶內）。
///
/// 儲存格式：`dpapi:<base64(CryptProtectData(utf8(plain)))>`；
/// 沒有前綴＝舊明文（讀取照用，下次存檔自動升級成加密）。
/// 解密失敗（換機器／帳戶／毀損）回空字串＝視同未設定，
/// 不把解不開的垃圾當金鑰送出去。
class SecretProtector {
  SecretProtector._();

  static const String prefix = 'dpapi:';

  static bool get isSupported => !kIsWeb && Platform.isWindows;

  /// 加密（僅 Windows）：回 `dpapi:` 前綴值；其他平台或失敗回 null
  /// ＝呼叫端維持原值（明文照存，行為與舊版一致）。
  static String? protect(String plain) {
    if (!isSupported || plain.isEmpty) return null;
    try {
      final cipher = _callCrypt(utf8.encode(plain), protect: true);
      if (cipher == null) return null;
      return '$prefix${base64Encode(cipher)}';
    } catch (_) {
      return null;
    }
  }

  /// 解密：`dpapi:` 前綴走 DPAPI；無前綴＝舊明文原樣回（遷移相容）。
  static String unprotect(String stored) {
    if (!stored.startsWith(prefix)) return stored;
    if (!isSupported) return '';
    try {
      final plain =
          _callCrypt(base64Decode(stored.substring(prefix.length)),
              protect: false);
      if (plain == null) return '';
      return utf8.decode(plain);
    } catch (_) {
      return '';
    }
  }

  // ── FFI：crypt32.dll 的 CryptProtectData / CryptUnprotectData ──
  // win32 套件（5.15）沒有這兩個綁定，這裡自己綁；struct 與 Windows SDK
  // 的 DATA_BLOB 對齊。

  static const int _cryptVerifyProtect = 0x40; // CRYPTPROTECT_UI_FORBIDDEN

  static final DynamicLibrary? _crypt32 = isSupported
      ? DynamicLibrary.open('crypt32.dll')
      : null;
  static final DynamicLibrary? _kernel32 = isSupported
      ? DynamicLibrary.open('kernel32.dll')
      : null;

  static List<int>? _callCrypt(List<int> data, {required bool protect}) {
    final crypt32 = _crypt32;
    final kernel32 = _kernel32;
    if (crypt32 == null || kernel32 == null) return null;

    final inBlob = calloc<DataBlob>()
      ..ref.cbData = data.length
      ..ref.pbData = calloc<Uint8>(data.length == 0 ? 1 : data.length);
    final outBlob = calloc<DataBlob>();
    try {
      for (var i = 0; i < data.length; i++) {
        inBlob.ref.pbData[i] = data[i];
      }
      final fnName = protect ? 'CryptProtectData' : 'CryptUnprotectData';
      final ok = crypt32
          .lookupFunction<
              Int32 Function(
                  Pointer<DataBlob>, Pointer<Utf16>, Pointer<DataBlob>,
                  Pointer<Void>, Pointer<Void>, Uint32, Pointer<DataBlob>),
              int Function(
                  Pointer<DataBlob>, Pointer<Utf16>, Pointer<DataBlob>,
                  Pointer<Void>, Pointer<Void>, int, Pointer<DataBlob>)>(fnName)(
          inBlob,
          nullptr,
          nullptr,
          nullptr,
          nullptr,
          _cryptVerifyProtect,
          outBlob);
      if (ok == 0) return null;
      final n = outBlob.ref.cbData;
      final out = List<int>.generate(n, (i) => outBlob.ref.pbData[i]);
      // 釋放 Crypt* 配置的 outBlob.pbData（規範用 LocalFree）。
      final freed = kernel32
          .lookupFunction<
              Pointer Function(Pointer),
              Pointer Function(Pointer)>('LocalFree')(
              outBlob.ref.pbData.cast());
      assert(freed.address == 0, 'LocalFree 應回 NULL');
      return out;
    } finally {
      calloc.free(inBlob.ref.pbData);
      calloc.free(inBlob);
      calloc.free(outBlob);
    }
  }
}

/// Windows SDK 的 DATA_BLOB（wincrypt.h）：
/// ```c
/// typedef struct _CRYPTOAPI_BLOB { DWORD cbData; BYTE* pbData; } DATA_BLOB;
/// ```
final class DataBlob extends Struct {
  @UnsignedLong()
  external int cbData;

  external Pointer<Uint8> pbData;
}
