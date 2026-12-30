# LOG YI WAY iOS 版（SwiftUI）

這是將 `banchero goat.py` 移植到 iPhone 的原生 SwiftUI 起始專案。手機相機使用 AVFoundation，人體關鍵點使用 Apple Vision，不再使用桌面版 OpenCV 視窗、Tkinter 與 MediaPipe Python 套件。

## 已移植的功能骨架
- 註冊／登入、本機帳號資料保存
- 三種運動切換：伏地挺身、二頭肌彎舉、仰臥捲腹
- 前／後鏡頭切換
- 即時人體姿態角度估計
- START／END 訓練控制
- 各運動次數、總次數、XP、等級與成就資料結構
- 深色科技風格介面

## 如何在 Xcode 開啟
1. 在 Mac 安裝最新版 Xcode。
2. 建立新專案：iOS > App，Product Name 設為 `LogYiWay`，Interface 選 SwiftUI，Language 選 Swift。
3. 將 `LogYiWayApp.swift` 加入專案，刪除 Xcode 自動產生的同名 `@main` 範本檔，避免重複入口。
4. 在 Target > Info 加入 `Privacy - Camera Usage Description`，值填「用於即時辨識運動姿勢與計算次數」。
5. 在 Signing & Capabilities 選擇自己的 Apple Developer Team，選 iPhone 模擬器或實機執行。

## 重要說明：目前仍是移植骨架，不能宣稱已完成可用版本
- 目前畫面、帳號、資料結構、相機預覽、相機切換及 Vision 姿態角度模組已建立；仍需在真機逐一校正 Vision 左右側關節選擇、鏡頭方向與各動作角度門檻。
- 本版程式的 `RepCounter` 已保留原始程式「起始角度 → 完成角度 → 穩定影格」的狀態機概念，但尚未完成完整的動作品質／有效幅度檢查與左右側自動選優。
- iOS 不支援直接把原本的 Tkinter + OpenCV 桌面程式打包成一般 iPhone App。這次改為 SwiftUI + AVFoundation + Vision，因此辨識底層不同，必須實機測試。
- 原始 Python 使用 SHA-256 密碼雜湊；此範例沿用以便理解與測試。正式上線應改為 Keychain／更強的密碼雜湊與帳號安全設計。
- 這個工作環境沒有 Xcode／iOS SDK／Apple 簽章憑證，因此無法在此直接編譯或產生可安裝的 IPA。需要 Mac Xcode 與 Apple 簽章流程。

## 與原始 Python 版的差異
原始程式的資料預設存在 `users.json`；此 iOS 範例目前用 `UserDefaults` 儲存本機資料。若要匯入舊版 `users.json`，下一階段需加入 JSON 匯入功能，並確認舊帳號欄位相容。
