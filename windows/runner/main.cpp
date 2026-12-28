#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>
#include <shobjidl.h>  // SetCurrentProcessExplicitAppUserModelID
#pragma comment(lib, "shell32.lib")

#include <cstdio>
#include <iostream>
#include <string>
#include <vector>

#include "flutter_window.h"
#include "utils.h"

// 原生未處理例外過濾器：把例外碼與位址寫進 exe 旁的 native_crash.log
// 後立即終止。不裝這個的話，Windows 錯誤報告（WerFault／AeDebug 啟動
// 流程）會把行程吊住約 10 秒才讓它死——「按 X 關不掉」就是這來的。
static LONG WINAPI LogAndExitOnNativeException(EXCEPTION_POINTERS* ep) {
  FILE* f = nullptr;
  fopen_s(&f, "native_crash.log", "a");
  if (f) {
    fprintf(f, "[%llu] code=0x%08lX addr=0x%p\n",
            static_cast<unsigned long long>(::GetTickCount64()),
            ep && ep->ExceptionRecord ? ep->ExceptionRecord->ExceptionCode
                                      : 0,
            ep && ep->ExceptionRecord ? ep->ExceptionRecord->ExceptionAddress
                                      : nullptr);
    fclose(f);
  }
  return EXCEPTION_EXECUTE_HANDLER;  // 立即終止，不走 WER 等待。
}

// 壓掉 native plugin 的註冊 banner（package:media_kit... registered.）：
// media_kit 系 C++ plugin 在 engine 註冊階段（Dart main 之前）以 std::cout
// 印一行訊息，會污染 --help 的 usage 與 --json 的單行輸出。這裡只逐行
// 過濾「package: 開頭且含 registered.」的行，其餘輸出一律透傳，
// 因此 Dart 端 print 的通道不受影響。
class PluginBannerFilterBuf : public std::streambuf {
 public:
  explicit PluginBannerFilterBuf(std::streambuf* inner) : inner_(inner) {}

 protected:
  std::streamsize xsputn(const char* s, std::streamsize count) override {
    pending_.append(s, static_cast<size_t>(count));
    DrainCompletedLines();
    return count;
  }

  int overflow(int ch) override {
    if (ch != EOF) {
      pending_.push_back(static_cast<char>(ch));
      if (static_cast<char>(ch) == '\n') {
        DrainCompletedLines();
      }
    }
    return ch;
  }

  int sync() override {
    DrainCompletedLines();
    if (!pending_.empty()) {
      // 沒有換行尾巴的內容一定不是 banner，直接放行。
      inner_->sputn(pending_.data(), pending_.size());
      pending_.clear();
    }
    return inner_->pubsync();
  }

 private:
  void DrainCompletedLines() {
    size_t start = 0;
    while (true) {
      const size_t nl = pending_.find('\n', start);
      if (nl == std::string::npos) break;  // 未完成行留著等下一次
      const std::string line = pending_.substr(start, nl - start);
      const bool banner = line.rfind("package:", 0) == 0 &&
                          line.find(" registered.") != std::string::npos;
      if (!banner) {
        inner_->sputn(line.data(), line.size());
      }
      inner_->sputc('\n');
      start = nl + 1;
    }
    pending_.erase(0, start);
  }

  std::streambuf* inner_;
  std::string pending_;
};

// 純輸出 CLI（usage／唯讀 --json）才壓 banner：其餘參數組合（含 GUI 與
// `play help` 這類把 help 當一般關鍵字的呼叫）一律不動——既有行為逐字不變。
static bool ShouldSuppressPluginBanner() {
  static const char kEnvName[] = "PA_CLI_ARGS";
  const DWORD len = ::GetEnvironmentVariableA(kEnvName, nullptr, 0);
  if (len == 0) {
    return false;  // 無 PA_CLI_ARGS = GUI 模式
  }
  std::string s(len, '\0');
  ::GetEnvironmentVariableA(kEnvName, s.data(), len);
  s.resize(len - 1);  // 去掉結尾 null
  return s.find("--json") != std::string::npos ||
         s.find("\"--help\"") != std::string::npos ||
         s.find("\"-h\"") != std::string::npos ||
         s.rfind("[\"help\"", 0) == 0;
}

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins. 只在成功時配對 CoUninitialize；失敗直接結束（WinRT SMTC 需要 COM）。
  const HRESULT comHr = ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  if (FAILED(comHr)) {
    return EXIT_FAILURE;
  }

  // SMTC 卡片的應用程式名稱：無 AUMID 的 Win32 app 從非安裝路徑執行時
  // Windows 顯示「未知的應用程式」。給固定 AUMID 統一顯示 playlist-admin。
  ::SetCurrentProcessExplicitAppUserModelID(L"thumb2086.playlist-admin");

  // 原生崩潰：本地落檔＋立即終止，不讓 WER 把結束流程卡住。
  ::SetUnhandledExceptionFilter(LogAndExitOnNativeException);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  // 純輸出 CLI 模式：在 engine 啟動（plugin 註冊）之前裝好 banner 過濾。
  std::streambuf* originalCout = nullptr;
  PluginBannerFilterBuf* bannerFilter = nullptr;
  if (ShouldSuppressPluginBanner()) {
    originalCout = std::cout.rdbuf();
    bannerFilter = new PluginBannerFilterBuf(originalCout);
    std::cout.rdbuf(bannerFilter);
  }

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"playlist-admin", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  if (bannerFilter != nullptr) {
    std::cout.rdbuf(originalCout);
    delete bannerFilter;
  }
  ::CoUninitialize();
  return EXIT_SUCCESS;
}
