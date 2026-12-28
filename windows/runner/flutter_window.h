#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>

#include <memory>

#include "smtc_controller.h"
#include "win32_window.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // System Media Transport Controls (Windows media overlay / media keys).
  std::unique_ptr<SmtcController> smtc_controller_;

  // 引擎拆除已開始：拆除中引擎內部會銷毀 child view 視窗，屆時訊息會
  // 經 WndProc 回呼進來——若再把訊息轉發回垂死中的引擎
  // （HandleTopLevelWindowProc），引擎會丟未處理例外並觸發
  // Windows 錯誤報告（WerFault），把關閉卡住約 10 秒。
  // 一旦拆除開始，訊息一律交給 DefWindowProc。
  bool teardown_started_ = false;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
