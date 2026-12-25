/// R15 睡眠定時種類（PlayerController 的睡眠邏輯以此分派）。
///
/// - [off]：未設定（預設）。
/// - [minutes]：既有固定分鐘制（[Duration] 計時到點暫停，行為零改動）。
/// - [endOfTrack]：「曲末停止」——這首自然播完就停（重複模式的播放端
///   權威點觸發，與自動推進共用同一處）。
/// - [endOfQueue]：「本輪播完停止」——佇列播到盡頭就停；只在
///   repeat=off 有意義，設定時 PlayerController 會自動把重複切 off。
enum SleepTimerKind { off, minutes, endOfTrack, endOfQueue }

/// R15：睡眠狀態的固定顯示文字（純函式，可單測）。
/// 分鐘制不走這（[PlayerController.sleepRemainingText] 另算剩餘時分）；
/// off 回空字串（UI 顯示未設定）。
String sleepKindLabel(SleepTimerKind kind) => switch (kind) {
      SleepTimerKind.off => '',
      SleepTimerKind.minutes => '',
      SleepTimerKind.endOfTrack => '曲末',
      SleepTimerKind.endOfQueue => '本輪結束',
    };
