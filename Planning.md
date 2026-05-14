# Eros Planning

版本：0.3

日期：2026-05-12

## 1. 核心方向

Eros 的目標是開發一個面向 Apple Vision Pro 與沉浸式設備的 3D 視頻播放器，用於改善 SBS、TB、L/R、U/D 等常見立體視頻在觀看不同深度內容時出現的重影、融合困難與視覺疲勞問題。

這個播放器不應被理解為「自動調 IPD」工具。真正需要動態調節的是視頻渲染中的 convergence / zero-parallax plane / stereo offset，使使用者當前主要觀看區域的視差落入更容易融合的範圍。

最重要的產品假設是：

> 播放器不應尋找全畫面的平均最佳 offset，而應尋找使用者當前視野中心附近的最佳 offset。

這個方向可稱為：

> Realtime Stereo Autofocus

即時立體自動對焦。

## 2. 問題背景

在現實世界中，眼睛看近處與遠處時會同時發生兩件事：

- 輻輳：雙眼向內或向外轉動，使目標落在雙眼視網膜對應位置。
- 調節：晶狀體改變形狀，使目標在視網膜上成像清晰。

在目前主流 VR / MR 頭顯中，顯示器的物理焦平面基本固定，但 3D 內容通過左右眼視差模擬不同深度。這導致輻輳與調節之間出現衝突，也就是 Vergence-Accommodation Conflict。

在傳統 SBS / TB 立體視頻中，還會額外存在以下問題：

- 拍攝時雙攝 baseline 不一致。
- 後期處理導致左右眼裁切、縮放、對齊不穩定。
- 不同場景的主體深度差異很大。
- 前景、人物、背景、字幕可能落在完全不同的視差層。
- 播放器通常只能提供一個全局水平 offset。

因此使用者常常會遇到：

- 按遠處調整時，近處重影。
- 按近處調整時，遠處不舒服。
- 同一部影片在不同鏡頭中需要不同 offset。
- VR180 / 360 內容在轉頭觀看不同區域時需要不同的局部調節。

## 3. 重要結論

### 3.0 長期目標是 Depth Video

Eros 的最終目標不是把 SBS / TB 視頻簡單重新封裝成 Apple Spatial Video，而是逐步把傳統 stereo video 升級為 depth-aware、view-dependent、comfort-controlled 的 dynamic spatial media。

更徹底的方向可稱為：

> Depth Video / Dynamic Spatial Scene Video

這一路線希望把左右眼視頻轉換為每幀帶有穩定 depth / disparity / mesh / layered depth image / gaussian representation 的時間連續 3D 場景，再由播放器根據當前雙眼視角重新渲染。

目前 Apple 已經提供了幾個相關能力，但還沒有完整的通用 depth-video 路線：

- MV-HEVC / Spatial Video：原生支持，但本質仍是 stereo video + metadata。
- Spatial Scene：更接近 depth / geometry presentation，但目前主要面向 image。
- Video Contour Map Metadata：能描述每幀局部 parallax，主要用於字幕與 UI 避免深度衝突。
- APMP / projected media：支持 180 / 360 / wide-FOV 投影媒體，但不是通用 depth video。

因此 Eros 需要分兩條路推進：

- Track A：Realtime Stereo Autofocus。短期可落地，先用中心 ROI 的 local disparity 動態調節 offset。
- Track B：Depth Video Renderer。長期方向，逐步將 stereo video 轉成可重渲染的 depth-aware dynamic scene。

### 3.1 不以預分析作為第一方案

預先對整個視頻進行深度分析可以提升品質，但不適合作為第一版核心路線。原因是：

- 使用者希望即開即播。
- 大量本地視頻不適合等待預處理。
- 現代深度模型與局部匹配足夠快，可以低頻即時運行。
- 本問題不需要每幀完整重建深度，只需要穩定估計當前觀看區域的最佳 offset。

因此第一版應採用：

> 實時播放 + 低頻抽樣分析 + 平滑插值控制。

### 3.2 不做全局畫面分析作為主信號

全局深度或全局視差平均值不能代表使用者真正看的地方。這個問題的出發點是：

> 使用者看近處時不舒服，看遠處時又需要另一套調節。

所以播放器必須感知使用者「大概率正在看哪個區域」。

普通 visionOS App 不能依賴精確眼動數據，因為 Apple 對 eye input 有嚴格隱私限制。但播放器仍然知道：

- 使用者頭部朝向。
- 當前 camera / viewport 中心。
- 視頻平面、球面或半球面的幾何位置。
- 使用者在 VR180 / 360 中正在面向哪個方向。

因此第一級信號應是：

> viewport center / head-forward ray。

也就是用視野中心作為 gaze proxy。

### 3.3 AI 是控制器，不是主渲染管線

AI 模型不應阻塞主播放幀率。主視頻可以穩定保持 60 / 90 fps 播放，AI 或 stereo matching 只在低頻後台產生控制信號。

渲染端每幀只需要使用當前平滑後的 offset / depth scale / crop window。

這類設計更接近相機中的自動曝光或自動對焦：

- 主畫面連續穩定。
- 分析模塊低頻運行。
- 控制量平滑更新。
- 低信心時保持上一個穩定狀態。

### 3.4 真機主觀調試必須走 per-eye renderer

普通 SwiftUI / AVPlayer 窗口即使能播放 SBS / TB 文件，也不能用來判斷 Eros 的核心效果，因為窗口內容通常會作為同一張 2D 表面呈現給雙眼。要主觀判斷 offset 是否讓融合更舒服，預覽 App 必須讓左右眼看到不同內容。

第一個 visionOS preview MVP 因此採用：

- CompositorServices 管理 immersive layer。
- Metal vertex amplification 對左右 eye view 分別渲染。
- 單張 staged SBS still frame 作為輸入。
- shader 內根據 eye index 採樣左 / 右半幅。
- UI 控制原始 / 調整後模式與 offset slider。

這不是最終播放器，但它是必要的主觀驗證工具。只有先在真機確認「同一幀在特定 offset 下確實更容易融合」，再推進 AVPlayerItemVideoOutput 或 AVAssetReader 連續幀接入才有意義。

## 4. 產品目標

第一階段產品目標：

- 支持 SBS / TB / L-R / U-D 立體視頻播放。
- 支持平面影院模式與 VR180 / 360 模式的基礎播放。
- 提供手動 stereo offset 調節。
- 提供基於視野中心 ROI 的自動 offset 調節。
- 不要求預先分析視頻。
- 不依賴精確眼動數據。
- 在自動模式失敗時可以自然回退到手動或固定 offset。

非第一階段目標：

- 不承諾完全消除 VAC。
- 不承諾生成真正的光場或變焦顯示效果。
- 不做完整視頻重建。
- 不要求每幀都跑深度模型。
- 不以 Enterprise eye tracking API 作為基礎依賴。

## 5. 核心體驗設計

使用者打開一個 SBS / TB 視頻後，可以選擇：

- 手動模式：與傳統播放器類似，手動調整 stereo offset。
- 自動模式：播放器根據視野中心區域自動估計最佳 offset。
- 保守 / 標準 / 強化三檔：控制 offset 自動調節幅度與速度。

自動模式下，播放器持續根據使用者視野中心附近的內容更新 offset。

理想體驗是：

- 使用者看近處人物時，近處更容易融合。
- 使用者轉向遠處場景時，offset 緩慢移向遠處舒適值。
- offset 變化不突然、不抖動、不造成畫面呼吸感。
- 當分析結果不可靠時，播放器保持現狀，而不是頻繁誤調。

## 6. 系統架構

### 6.1 高層管線

```text
Video Decode
    |
    +--> Main Render Loop
    |       |
    |       +--> Apply smoothed stereo offset
    |       +--> Present left/right views
    |
    +--> Low Frequency Analyzer
            |
            +--> Get viewport center UV
            +--> Extract left/right ROI
            +--> Estimate local disparity/depth
            +--> Compute target offset
            +--> Confidence gate
            +--> Temporal smoothing
            +--> Update render control state
```

### 6.2 低頻分析頻率

初始建議：

- 分析頻率：3-10 Hz。
- ROI 尺寸：中心 15-30 度視角，或視頻畫面寬高的 20-35%。
- 分析解析度：256-512px 寬。
- 主渲染頻率：跟隨系統與視頻播放刷新率，不被分析頻率限制。

### 6.3 信號優先級

第一級信號：

- viewport center / head-forward ray。

第二級信號：

- ROI 內 L/R stereo disparity。
- ROI 內低頻 depth estimate。

第三級信號：

- 人臉 / 人體 / 主體檢測。
- 運動區域。
- 顯著性區域。
- 高對比與高紋理區域。
- 字幕區降權。

人工控制信號：

- 手動 offset override。
- 用戶點選 / 拖動對焦區域。
- 自動調節強度。
- 最大調節速度。
- 舒適偏置。

## 7. 視野中心到視頻 ROI 的映射

### 7.1 平面影院模式

對於虛擬銀幕：

1. 取得使用者當前 head-forward ray。
2. 與視頻平面求交。
3. 將交點轉換為視頻 UV。
4. 以該 UV 為中心提取 ROI。
5. 將 ROI 分別映射到左眼與右眼子畫面。

### 7.2 VR180 模式

對於 VR180：

1. 取得 head-forward ray。
2. 與半球投影模型對應。
3. 將方向向量轉換到 equirectangular 或 fisheye 視頻 UV。
4. 根據當前投影模型提取局部 ROI。

### 7.3 VR360 模式

對於 VR360：

1. 取得 head-forward ray。
2. 將方向轉成經緯度。
3. 映射到 equirectangular UV。
4. 注意跨越 U 邊界時的 ROI wrap。

### 7.4 注意事項

VR180 / 360 不應簡單使用全局水平像素平移作為最終解。早期 MVP 可以先用近似 offset，但長期應考慮在投影方向空間中做局部視差調整，避免邊緣與大角度區域產生幾何錯誤。

## 8. Offset 估計方法

### 8.1 Fast Path：局部 L/R Patch Matching

第一版應優先嘗試不依賴大型 AI 模型的快速方法。因為 SBS / TB 視頻本身已經包含左右眼畫面，所以可以直接估計左右眼 ROI 之間的位移。

可選方法：

- Normalized cross-correlation。
- Phase correlation。
- Sparse feature matching。
- Optical flow。
- 簡化 stereo block matching。

輸出：

```text
measuredDisparity
confidence
```

基礎控制：

```text
targetOffset = -measuredDisparity + comfortBias
```

這一路徑的優點：

- 很快。
- 不依賴模型下載。
- 不依賴語義理解。
- 直接測量視頻中真實雙目視差。

主要風險：

- 低紋理區域不穩。
- 暗場不穩。
- ROI 內存在多個深度層時可能被背景或前景拉偏。
- 字幕、邊緣、高對比背景可能干擾。

### 8.2 AI Assist Path：低頻深度模型

當 Fast Path 信心不足時，可以使用輕量深度模型提供輔助。

候選模型：

- Depth Anything V2 Small。
- Video Depth Anything Small。
- Depth Anything 3 Small / Base。

AI 深度模型用途不是每幀重建，而是：

- 幫助判斷 ROI 內主要深度層。
- 協助過濾前景 / 背景干擾。
- 在低紋理區域給出相對深度排序。
- 與 stereo disparity 一起計算更穩定的 target offset。

### 8.3 ROI 權重

ROI 內不應使用普通平均值，而應使用加權中位數或魯棒統計。

建議權重：

```text
weight =
    centerGaussianWeight
    * textureConfidence
    * stereoMatchConfidence
    * saliencyWeight
    * semanticWeight
```

焦點視差：

```text
focusDisparity = weightedMedian(disparity, weight)
```

weighted median 比 average 更穩，能避免少量極端前景或背景把 offset 拉偏。

### 8.4 Feature Align Playback Path

新的播放實驗路線不先估計深度，而是直接對齊用戶視野中心的左右眼內容：

1. 將 head-forward ray 映射到 SBS180 equirectangular UV，作為視線中心近似。
2. 從當前 SBS frame 提取左眼中心 ROI。
3. 在右眼同一 ROI 附近做水平搜索。
4. 使用局部特徵描述和 normalized correlation 找到最佳 shift。
5. 將 shift 轉成 `feature_align_offset_px`，經 confidence gate 和 low-pass 後疊加到手動 trim。

這條路線的核心假設是：用戶不舒服時真正需要對齊的是當前看的物體，而不是全局畫面或整段影片的平均深度。第一版使用亮度 + x/y 梯度的輕量特徵描述，後續可替換為 Vision/CoreML feature embedding 或 saliency-assisted ROI segmentation。

測試時應能關閉 `Dynamic Depth`，只打開 `Feature Align`，觀察 HUD 中 `f` 與 `fc` 是否穩定跟隨視野中心內容。

同一個 live viewport-center UV 也應用到 depth-track 路線。固定 `(0.5, 0.5)` 只代表影片正前方，不代表用戶頭部轉向後真正看的物體；在 VR180 場景裡，如果人物偏左或偏右，固定中心會讓 depth 長期讀到背景桌面或床，而不是用戶注視的主體。

### 8.5 Stereo-grounded Disparity Controller

最新方向不再把 monocular depth 的 `relative_nearness` 假裝成真實米制距離。更可靠的做法是用特徵匹配得到當前視野中心的實測左右眼視差，再用 depth track 作為可泛化的控制信號：

```text
d_pred = slope * focus_nearness + bias
d_focus = blend(observed_disparity_px, d_pred)
d_target = clamp(
    d_focus * stereo_retention,
    -comfort_limit_px,
    comfort_limit_px
)
comfort_limit_px = comfort_limit_deg * eye_width_px / 180
controller_offset = (d_focus - d_target) * correction_gain
```

這個模型有三個關鍵約束：

- `observed_disparity_px` 不是要被歸零，而是作為當前 ROI 的真實立體視差信號。
- `stereo_retention` 保留一部分視差，避免把畫面壓成 2D。
- `comfort_limit_deg` 用視角上限限制殘餘視差，避免超出融合舒適區。

`Depth Blend` 控制在線校準後的 depth prediction 參與比例；校準樣本只在 feature confidence 足夠高時加入。`Near Percentile` 在視野中心附近取較高 percentile，避免貼臉前景被局部背景 median 稀釋。

## 9. 控制系統

直接把 raw target offset 應用到畫面會造成跳動、呼吸感與疲勞。因此必須加入控制層。

控制流程：

```text
rawOffset
    -> confidence gate
    -> deadband
    -> temporal median
    -> low-pass filter
    -> velocity clamp
    -> acceleration clamp
    -> smoothedOffset
```

### 9.1 Confidence Gate

低信心時不更新 offset。

低信心例子：

- ROI 內紋理不足。
- 左右眼匹配不一致。
- 多個深度峰值競爭。
- scene cut 後尚未穩定。
- 分析結果相對歷史值突變過大。

### 9.2 Deadband

如果 offset 變化小於人眼可感知或舒適閾值，保持不變。

這可以避免控制量一直微小抖動。

### 9.3 Low-pass Filter

可使用 EMA：

```text
smoothedOffset =
    alpha * targetOffset + (1 - alpha) * previousOffset
```

其中 alpha 可以根據 confidence 自適應調整。

### 9.4 Rate Limit

每秒最大 offset 變化量需要限制，避免在鏡頭切換或快速轉頭時突然跳變。

## 10. 渲染策略

### 10.1 MVP 渲染

第一版可以先使用全局 horizontal offset：

- 對左 / 右眼採樣 UV 加上相反方向偏移。
- 必要時加入裁切或 floating window，避免邊緣露黑。
- 支持手動 offset 疊加自動 offset。

### 10.2 進階渲染

後續可以增加：

- disparity range compression。
- 局部 warp。
- depth-image-based rendering。
- 邊緣 hole filling。
- VR180 / 360 投影空間中的方向性 offset。

但這些不應進入第一版核心，因為它們會引入 artifact 與性能風險。

## 11. Apple Vision Pro 平台限制

### 11.1 眼動數據限制

普通 visionOS app 不能依賴精確 gaze 坐標。Apple 對 eye input 有明確隱私限制，不應把連續眼動資料作為基礎能力。

因此第一版設計必須基於：

- viewport center。
- head pose。
- interaction focus。
- user-selected focus region。

Enterprise API 或特殊權限可以作為未來分支，但不能作為產品基線。

### 11.2 解碼與渲染

播放器需要自定義渲染管線，而不是只依賴系統播放器 UI。

可考慮：

- AVFoundation / VideoToolbox 解碼。
- Metal shader 做左右眼紋理採樣。
- RealityKit / Compositor Services 管理沉浸式顯示。
- CoreML / Metal Performance Shaders 執行低頻分析。

### 11.3 性能原則

主播放路徑必須優先於分析路徑。

如果 AI / matching 負載過高：

- 降低分析頻率。
- 降低 ROI 分辨率。
- 暫停 AI assist。
- 保持上一個穩定 offset。
- 回退到手動或固定模式。

## 12. MVP 階段計劃

### Phase 0：桌面原型

目標：

- 在 macOS 上讀取 SBS / TB 視頻。
- 顯示左右眼 ROI。
- 根據模擬 viewport center 提取 ROI。
- 使用 patch matching 估計 local disparity。
- 輸出 target offset 曲線。

驗證：

- 在不同影片片段中，估計 offset 是否符合手動舒適調節方向。
- 低頻抽樣是否足夠穩定。
- 控制系統是否能避免跳動。

### Phase 1：基礎播放器

目標：

- 實作可播放 SBS / TB 的播放器。
- 支持手動 horizontal offset。
- 支持 smoothing、deadband、rate limit。
- 支持平面影院模式。
- 支持播放進度條與 seek，用於反覆比較同一段深度變化。
- 在沉浸畫面可視範圍上方顯示 debug HUD，動態輸出中心深度、
  manual trim、dynamic offset、effective VAC offset 與播放時間。

驗證：

- 手動 offset 可用。
- 自動控制關閉時行為等同普通播放器。
- offset 調節不造成明顯卡頓。
- 進度拖動後，depth track 取樣與 offset 控制能跟隨新的播放時間。
- 真機主觀比較時，不需要退出沉浸畫面也能看到當前控制參數。

### Phase 2：視野中心自動 offset

目標：

- 接入 head pose / viewport center。
- 將視野中心映射到視頻 UV。
- 低頻提取中心 ROI。
- 根據 ROI stereo matching 更新 target offset。

驗證：

- 看向不同區域時 offset 能跟隨內容深度變化。
- 鏡頭切換時不突跳。
- 低信心時能保持穩定。

### Phase 3：AI 輔助

目標：

- 接入 Depth Anything V2 Small CoreML。
- 在低頻 ROI 上運行深度估計。
- 將深度結果作為 stereo matching 的輔助權重。

驗證：

- 暗場、低紋理、多深度層場景是否比 Fast Path 更穩。
- AI 負載不影響播放。

### Phase 4：VR180 / 360 支持

目標：

- 支持 equirectangular / fisheye 投影。
- head-forward ray 到視頻 UV 映射。
- ROI wrap 與投影邊界處理。

驗證：

- 轉頭時 ROI 正確跟隨。
- 中心區域自動 offset 可用。
- 邊緣區域沒有明顯幾何錯誤。

### Phase 5：進階舒適度優化

目標：

- disparity range compression。
- 局部 warp。
- scene-aware offset profile。
- 手動 focus tap。
- 個人化 comfort calibration。

驗證：

- 相比單純全局 offset 是否明顯降低重影。
- artifact 是否可接受。
- 用戶是否更偏好保守模式還是強化模式。

## 13. 評估方法

### 13.1 工程指標

- 主播放幀率。
- 分析頻率。
- 每次 ROI 分析耗時。
- offset 更新延遲。
- AI / GPU / ANE 使用率。
- 電池與熱量影響。

### 13.2 視覺穩定性指標

- offset 速度。
- offset 加速度。
- offset 抖動幅度。
- 低信心保持次數。
- scene cut 後穩定時間。

### 13.3 主觀體驗指標

- 重影減少程度。
- 眼睛疲勞程度。
- 近景舒適度。
- 遠景舒適度。
- offset 變化是否可感知。
- 自動模式是否比手動固定 offset 更省心。

## 14. 主要風險

### 14.1 視野中心不等於眼動

使用者可能只轉眼不轉頭，尤其在虛擬大銀幕模式中。因此 viewport center 只是 gaze proxy，不是真正 gaze。

緩解：

- ROI 範圍不要太小。
- 中心權重使用平滑 Gaussian，而不是硬中心點。
- 提供手動點選 focus region。
- 使用 saliency / face / motion 作為輔助。

### 14.2 單一 offset 無法同時修復多深度層

如果前景和背景視差都很大，單一 offset 只能優化其中一層。

緩解：

- 優先優化視野中心附近的主深度層。
- 使用保守模式避免過度補償。
- 後續加入 disparity compression。

### 14.3 低頻分析可能跟不上快速鏡頭

快速剪輯、快速轉頭、動作場景中，target offset 可能滯後。

緩解：

- scene cut detection。
- 快速轉頭時降低更新權重。
- 暫時保持上一個 offset。
- 提高短時間分析頻率。

### 14.4 AI 深度不一定等於雙目舒適視差

單目深度模型給的是相對場景深度，不直接等於左右眼視差。

緩解：

- stereo matching 作為主信號。
- AI depth 只作輔助。
- offset 最終仍由左右眼局部視差校準。

## 15. 參考方向

### 模型與項目

- Depth Anything V2：輕量單目深度模型，已有 CoreML 方向的實作與轉換探索。
- Video Depth Anything：針對視頻深度一致性，適合作為低頻輔助。
- Depth Anything 3：更前沿的多視角與 metric depth 研究方向。
- RAFT-Stereo：成熟 stereo matching baseline。
- FoundationStereo：高品質 stereo matching 方向，可用於離線或高品質比較。
- VisionDepth3D / 類似 2D-to-3D 工具：可參考 depth-driven stereo generation 與視差強度控制。

### 論文方向

- Vergence-Accommodation Conflict。
- Zone of Comfort for stereoscopic displays。
- Stereo video disparity remapping。
- Saliency-adaptive disparity mapping。
- Depth-image-based rendering。
- Temporally coherent video depth estimation。

## 16. 當前決策

目前採納的設計決策：

- 最終技術願景是 Depth Video / Dynamic Spatial Scene Video。
- Apple Spatial Video 轉碼是兼容路線，不是最終完整解法。
- MVP 先做 Track A，不等待完整 depth-video 標準或 Apple 原生支持。
- 第一版不做全片預分析。
- 第一版不依賴精確眼動。
- 第一版以 viewport center 作為 gaze proxy。
- 第一版以中心 ROI local stereo disparity 作為主信號。
- AI depth model 作為輔助，不作為主渲染依賴。
- 主播放路徑必須與分析路徑解耦。
- 所有自動 offset 必須經過 confidence gate 與 temporal smoothing。
- 自動模式必須可以回退到手動固定 offset。

## 17. 下一步

第一個 MVP 從桌面原型開始，目標是驗證 Track A 的核心控制信號，而不是直接做完整 visionOS 播放器：

1. 準備幾段典型 SBS / TB 測試視頻。
2. 實作 ROI extraction。
3. 實作 local L/R patch matching。
4. 輸出 raw offset 曲線。
5. 加入 smoothing / deadband / rate limit。
6. 做一個簡單播放器或可視化工具，對比固定 offset 與自動 offset。

一旦桌面原型證明 offset 曲線符合主觀舒適方向，再進入 Apple Vision Pro 播放器渲染管線實作。

Phase 0 MVP 的最小交付物：

- 一個命令行工具，讀取 SBS / TB 視頻。
- 支持設定 layout、sample interval、viewport center、ROI 大小與 max disparity。
- 對抽樣幀輸出 `disparity_px`、`target_offset_px`、`smoothed_offset_px`、`confidence`。
- 提供合成測試，確保對已知位移的 stereo pair 能估計出正確方向與近似數值。

Phase 0.1 的最小交付物：

- 一個 synthetic video generator，生成已知 disparity schedule 的 SBS / TB 測試視頻。
- 一個可視化工具，將 analyzer JSONL / CSV 轉為獨立 HTML 曲線報告。
- 曲線至少包含 measured disparity、target offset、smoothed offset、confidence。
- 用合成視頻做端到端檢查，證明變化的 disparity 能產生方向正確且平滑的 offset 曲線。

Phase 0.2 的最小交付物：

- 將單一中心 ROI 擴展為視野中心附近的多 ROI sample grid。
- 使用 Gaussian center weighting，使視野中心仍然是主信號。
- 使用 confidence-weighted median 聚合 disparity，避免單一窗口失效或被局部 artifact 拉偏。
- 在輸出中提供 `sample_count`、`accepted_samples` 與每個 ROI sample 的 confidence / weight diagnostics。

Phase 0.3 的最小交付物：

- HTML 報告顯示每個抽樣幀的 ROI diagnostics grid，便於用真視頻定位低信心、錯配與局部 artifact。
- 對命中 disparity search boundary 的 sample 做顯式標記，默認從聚合中排除。
- 控制器首次 snap 需要更高 confidence，避免真視頻中的中等信心大跳變直接改變 offset。
- CLI 保留 `--keep-boundary-samples` 調試入口，用於觀察邊界命中是否是搜尋範圍不足造成的。
- 本地真視頻分析報告輸出到 `reports/`，但生成的 HTML / JSONL / CSV 不納入 git。

Phase 0.4 的最小交付物：

- 將 local matcher 擴展為 coarse-to-fine / pyramid search。
- 低分辨率先搜索大範圍 disparity，再回到原 ROI 做小窗口精修。
- CLI 暴露 `--matcher-scale` 與 `--refine-radius`，保留 `--matcher-scale 1.0` 作為 full-res baseline。
- ROI diagnostics 中顯示 matcher mode、coarse disparity 與 full-res refine window。
- 用 `test_video/test_01.mp4` 產生 Phase 0.4 報告，和 Phase 0.3 比較邊界命中、confidence 與是否更新 offset。

Phase 0.5 的目標：

Phase 0.4 的真視頻結果顯示，coarse-to-fine 降低了部分邊界命中，但沒有明顯提升 confidence。這說明主要瓶頸不是搜索範圍，而是當前 NCC 特徵在真實 8K VR / SBS 局部內容上不夠穩。下一階段應聚焦 matcher quality，而不是播放器 UI。

最小交付物：

- 將 matcher 做成可插拔模式，至少保留 `ncc` 作為 baseline。
- 增加 gradient NCC matcher，用邊緣 / 梯度特徵降低亮度與曝光差異影響。
- 評估 phase correlation 或 Census transform matcher，作為抗亮度差、抗低頻紋理的候選。
- 在 JSONL 與 HTML diagnostics 中輸出 matcher kind、peak margin、accepted weight ratio、boundary ratio。
- 對同一段 `test_video/test_01.mp4` 生成 matcher 對照報告，直接比較 confidence、boundary frames、更新次數與 disparity 穩定性。

Phase 0.5 的成功標準：

- 不以「強行更新 offset」作為成功標準。
- 成功標準是能更可靠地區分可信匹配與錯配，並讓報告清楚說明為什麼某一幀不更新。
- 如果某個 matcher 能在真視頻上提升 accepted confidence 且降低明顯跳變，再進入 preview renderer。

Phase 0.5 實測結論：

在 `test_video/test_01.mp4` 的 20 個抽樣點上，`gradient-ncc` 明顯優於 intensity `ncc`：

- `ncc`：avg confidence 0.0364，updated 0 / 20，boundary frames 9 / 20。
- `gradient-ncc`：avg confidence 0.3909，updated 15 / 20，boundary frames 5 / 20。
- `gradient-ncc` 的 smoothed offset range 為 -46.77px 到 0px，控制器沒有對第一個中等信心大 disparity 直接 snap，符合保守控制策略。

Phase 0.6 的目標：

下一階段可以進入 preview renderer。先不要做 visionOS 播放器，而是在桌面生成短片段對照輸出：

- 讀取原始 SBS / TB 視頻與分析 JSONL。
- 將 `smoothed_offset_px` 按時間插值到視頻幀。
- 輸出一段 preview 視頻：左側是原始 SBS，右側是套用 offset / crop 後的 SBS 或 anaglyph / difference preview。
- 限制輸出片段長度與解析度，優先做 10-20 秒低分辨率預覽。
- 用 preview 判斷 offset 曲線是否符合主觀視覺改善，再決定是否進入播放器渲染管線。

Phase 0.6 的最小交付物：

- 一個 `eros.preview` 命令行工具。
- 支持讀取 analyzer JSONL，按時間插值 `smoothed_offset_px`。
- 支持 SBS / TB，輸出低分辨率 MP4。
- 預覽畫面上方為原始 stereo packing，下方為套用 offset 後的 stereo packing。
- 第一版只平移右眼畫面並用黑邊填充，不做 crop / floating window / warp。

Phase 0.7 的目標：

桌面 preview 視頻不能可靠評估 stereo fusion，下一步需要直接在 Vision Pro 真機上主觀比較。Phase 0.7 先做 still-frame preview app，而不是一次接入完整視頻解碼。

最小交付物：

- 在 `apps/ErosVisionPreview` 生成 visionOS App。
- 使用 CompositorServices + Metal 實作真正 per-eye stereo render path。
- 支持從本地 SBS / TB 視頻抽取一張測試幀到 ignored `PreviewAssets`。
- 支持根據 analyzer JSONL 讀取該時間點的 `smoothed_offset_px`。
- 支持真機上打開 immersive preview、切換 original / adjusted、手動微調 offset。

目前限制：

- 只預覽 still frame，不做視頻連續解碼。
- 還沒有把 viewport center / head-forward ray 回饋給 analyzer。
- 真機安裝仍需要本地 Apple Developer signing team。
- 如果本機缺少 Xcode Metal Toolchain，需要先執行 `xcodebuild -downloadComponent MetalToolchain`。

下一步：

- 把 staged still frame 換成 AVPlayerItemVideoOutput / CVMetalTextureCache 連續輸入。
- 讓 renderer 每幀讀取 smoothed offset 曲線或 live analyzer 控制量。
- 在真機上記錄 original vs adjusted 的主觀可融合區間，回饋到控制器的 smoothing、max-speed、confidence gate 參數。

Phase 0.7.1：HTTP SBS 180 真機播放器 MVP

Phase 0.7.1 把 Phase 0.7 的主觀驗證工具從 still-frame preview 推進到真正可播放的 SBS 180 投影播放器。這一步不再把測試視頻打包進 app，而是讓 Mac 暫時啟動 HTTP server 提供視頻文件，方便快速替換片段與轉碼參數。

已落地內容：

- `ErosVisionPreview` 不再依賴 bundled test video；窗口中可輸入 HTTP video URL。
- app 預設讀取 `http://192.168.1.83:8765/reports/test_01_sbs_180_8k_5m_audio.mp4`。
- 新增 `scripts/serve_test_media.py`，用於本地測試時提供 AVPlayer 需要的 HTTP byte-range。
- `Info.plist` 加入本地 HTTP 測試需要的 ATS 與 local network 說明。
- renderer 使用 `AVPlayerItemVideoOutput` 取得視頻幀，使用 `CVMetalTextureCache` 轉成 Metal texture。
- Metal geometry 從平面 quad 換成 180 度 spherical projection mesh。
- shader 仍然保持 per-eye SBS sampling：左眼讀左半，右眼讀右半，右眼可套用 `rightOffsetUV`。
- UI 保留 `Adjusted`、offset slider、projection radius slider，便於真機主觀比較。
- streaming 版本不再讀舊的 still-frame `PreviewAssets/Config.json`；初始 offset 固定為 `0px`，當前 offset 完全由 slider 手動控制。
- 生成 5 分鐘 8K 有聲測試片：
  - `reports/test_01_sbs_180_8k_5m_audio.mp4`
  - 8192x4096，59.94fps，300s，HEVC `hvc1`，目標約 90Mbps，AAC stereo。
- 生成 AVKit projected / immersive 對照版本：
  - `reports/test_01_apmp_half_equirect_5m_max_audio.mov`
  - APMP/MV-HEVC，HalfEquirectangular + SideBySide，AAC stereo。
- 當前 MVP 放棄 `--multiPass`；5 分鐘 8K multipass 多次在 CoreMedia
  處理階段被系統 kill。質量目標保持 8K MV-HEVC preset，而不是回退解析度。

目前限制：

- 這還不是完整播放器：仍沒有文件選擇器、錯誤狀態與完整播放統計。
- offset 仍是手動控制，還沒有把 analyzer / realtime ROI 控制接回播放器。
- `AVPlayerItemVideoOutput` 能否穩定解 8K 60fps 取決於 Vision Pro 實機硬解與 HTTP throughput，需要真機長時間觀察。
- 目前以 equirectangular SBS 180 假設做投影；如果素材是 fisheye / dome master，需要增加投影模式。

下一步：

- 在 Vision Pro 真機播放 5 分鐘 8K HTTP SBS 180 版本，確認不是平面小窗。
- 加入簡單 playback telemetry：幀尺寸、是否拿到新 pixel buffer、播放時間、stalled 狀態。
- 如果 8K 直接播放卡頓，生成 6K / 4K 對照文件，先把 projection 與 offset 主觀效果驗證清楚。
- 把 analyzer 的 `smoothed_offset_px` 做成時間曲線，先離線讀 JSONL 按播放時間插值，再進一步做 live ROI。

Phase 0.8 side track：Apple MV-HEVC / Spatial Video 對照組

Apple 官方的 side-by-side to multiview HEVC 路線值得保留為對照組。它不能表達我們真正想要的「根據觀看區域動態調節局部 offset」，但它能回答另一個問題：如果同一段 SBS 內容被轉成 visionOS 原生理解的 MV-HEVC + spatial metadata，Apple 的原生 presentation treatment 能減少多少不適。

已落地內容：

- 新增 `tools/SBSMVHEVCConverter` Swift CLI。
- 支持 SBS / TB / OU frame packing。
- 支持 `--start` / `--duration` 只轉短片段。
- 支持寫出 MV-HEVC left/right view layers。
- 支持可選 spatial metadata：baseline、horizontal FOV、horizontal disparity adjustment、rectilinear projection。
- 用合成 SBS 樣片驗證成功：ffprobe 能看到 `multilayer=1`、`view_ids_available=0,1`、baseline/FOV/disparity side data。
- 對 `test_video/test_01.mp4` 原始 8192x4096 libx265 HEVC 直接走 AVAssetReader 失敗，錯誤為 `Cannot Decode`。
- 用 ffmpeg 從同一秒真實素材縮小為 `reports/test_01_sbs_1s_2048x1024.mp4` 後，成功產生三個 MV-HEVC 對照版本：
  - `reports/test_01_mvhevc_spatial_1s_m002.mov`
  - `reports/test_01_mvhevc_spatial_1s.mov`
  - `reports/test_01_mvhevc_spatial_1s_p002.mov`

下一步實驗：

- 把三個 `.mov` 傳到 Apple Vision Pro，用系統 Photos / Files / 原生播放器路線主觀看差異。
- 如果 native spatial video 明顯舒服，保留「離線轉 MV-HEVC + metadata」作為高兼容輸出模式。
- 如果 native spatial video 仍然不舒服，證明問題主要在內容局部深度/注視點，不在容器，主線繼續推進 dynamic-offset renderer。
- 後續可以把 analyzer 的安全 offset 映射成 `horizontalDisparityAdjustment`，自動生成幾個候選 native spatial video 版本。

Phase 0.9：離線深度軌道與視野中心動態 offset

結論更新：Apple APMP / MV-HEVC projected playback 的主觀效果更好，主要因為它走系統級 projected media pipeline，左右眼 layer 語義、投影幾何、frame timing、late reprojection 和 compositor 校正都更完整。但 VAC 仍然存在；Apple 這條路線在第三方播放器內可調控制面很少，不能直接實現「根據用戶當前看向的深度動態調 offset」。

Phase 0.9 回到自研 SBS renderer。先不做實時模型推理，而是把 5 分鐘測試片每 5 秒抽樣一次，生成類似字幕軌的 JSONL depth track。播放時根據當前視野中心在深度網格上取樣，做時間插值與平滑，再映射到 right-eye offset。

模型選型：

- 首選 `depth-anything/Depth-Anything-V2-Small-hf`。
- 理由：Transformers 原生 `AutoModelForDepthEstimation`，Apache-2.0，約 24.8M 參數，Hugging Face 下載量最高，macOS 上可用 PyTorch MPS，且 Apple 發布過 `apple/coreml-depth-anything-v2-small`，方便未來轉 CoreML / ANE 路線。
- 暫不把 DA3 作為 MVP 首選：DA3 更新且可能更強，但主要依賴 `depth-anything-3` 生態；第一版先選更穩定、跨平台和 Apple 生態更成熟的 V2 Small。

已落地內容：

- 新增 `eros.depth_track` / `eros-depth-track` CLI。
- 支持 SBS / TB / OU frame packing，默認抽左眼。
- 支持按秒抽樣、限制 sample 數、選模型、選 torch device、調整 grid size。
- 輸出 JSONL：
  - 第一行為 metadata。
  - 後續每行為 `depth_sample`。
  - 每筆保存 64x32 `relative_nearness_grid`，按每幀 2%-98% percentile robust normalization，量化到 0-1000。
  - 每筆同時保存中心 ROI 的 mean / median / p10 / p90，方便初期不接完整 UV sampling 也能做 center-based 試驗。
- 生成測試軌道：
  - `reports/test_01_sbs_180_8k_5m_depth_v2_small_5s.jsonl`
  - 61 samples，0s 到 300s，每 5s 一筆，64x32 grid，約 594KB。
- `ErosVisionPreview` 已接入 depth-track 播放：
  - 新增 Depth Track URL 輸入與載入狀態。
  - 新增 `Dynamic Depth` toggle。
  - 新增 `Disparity Ctrl` toggle，把 depth signal 和 live stereo feature
    probe 結合成 stereo-grounded controller。
  - `Manual Trim` 保留原本 offset slider 的能力。
  - `Manual Trim` 是固定加法基線，不是自動深度係數。
  - `Depth Scale` 和 `Neutral` 用於把 relative-nearness 映射到 offset。
  - `Auto Gain` 作為自動深度 offset 的運行時倍率，只影響動態部分。
  - `Near Pullback` 在中心 nearness 超過 `Pullback Start` 後，用 smoothstep
    和低通濾波增加 projection radius，最多增加 `Pullback Max` 米，用於
    近物體貼臉時主動拉遠渲染距離。它只依賴 depth track，可以在
    `Dynamic Depth` offset 關閉時單獨測試。
  - renderer 每幀讀 AVPlayer time，對相鄰 depth samples 做時間插值。
  - renderer 使用 headset pose 推出的 live viewport-center UV，不再固定
    讀 grid 中心 `(0.5, 0.5)`。
  - 動態 offset 經過低通濾波後與 manual trim 相加。
  - 播放控制支持 progress seek 與 pause/resume。暫停後 AVPlayer time 停在
    當前畫面，但 renderer / HUD / dynamic depth controller 仍持續刷新，
    方便在同一個畫面上研究係數效果。
  - `Disparity Ctrl` HUD 顯示 observed / predicted / target / residual
    disparity，方便直接判斷補償是否保留合理 3D 視差。

下一步：

- 在真機上比較四種模式：
  - fixed manual offset。
  - center-depth dynamic offset。
  - Disparity Ctrl + manual trim。
  - Disparity Ctrl + Near Pullback。
- 觀察 HUD 中 `obs / pred / tgt / res` 是否符合主觀融合效果。如果
  `pred` 長期偏離 `obs`，下一步需要改進 depth-track normalization 或增加
  更強的 stereo calibration window。

Phase 0 MVP 暫不處理：

- AVP 原生播放。
- CoreML 深度模型。
- 每像素 warp。
- Depth Video 生成。
