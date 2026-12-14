package com.thumb.playlistadmin

import com.ryanheise.audioservice.AudioServiceActivity

// 必須繼承 AudioServiceActivity（不是 FlutterActivity）：
// audio_service 靠它把前景 Activity 與背景共用 FlutterEngine 接起來，
// 繼承錯基類會讓 AudioService.init 永遠拋 wrong-engine 例外、
// 系統媒體面板永遠不會出現（2.17.61 之所以一直沒面板的原因）。
class MainActivity : AudioServiceActivity()
