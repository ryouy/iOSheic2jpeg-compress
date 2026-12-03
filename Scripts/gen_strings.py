#!/usr/bin/env python3
"""Sources/PhotoSlimUI/Resources/Localizable.xcstrings を生成する(ja=原文, en=英訳)。
使い方: python3 Scripts/gen_strings.py   ※ loc("...") で使うキーが全て定義されているか検査する。
"""
import json, re, pathlib, sys

T = {
# タブ・共通
"tab.library": ("ライブラリ", "Library"), "tab.history": ("履歴", "History"), "tab.settings": ("設定", "Settings"),
"action.cancel": ("キャンセル", "Cancel"), "action.close": ("閉じる", "Close"), "action.done": ("完了", "Done"),
"action.select": ("選択", "Select"), "action.selectMenu": ("選択メニュー", "Selection"),
"action.selectAllVisible": ("表示中の%lld件をすべて選択", "Select all %lld shown"),
"action.clearSelection": ("選択を解除", "Deselect all"),
"action.processSelected": ("選択した項目を処理（%lld件）", "Process selected (%lld)"),
"action.processAll": ("対象をすべて処理（%lld件）", "Process all (%lld)"),
"action.scopeNote": ("現在のフィルター・アルバムに一致するアクセス可能な項目のみが対象です", "Only accessible items matching the current filter/album are included"),
"action.cancelJob": ("処理を中断", "Stop processing"), "action.resume": ("再開", "Resume"), "action.retry": ("失敗・未達の項目を再試行", "Retry failed / unreached items"),
"action.deleteOriginals": ("元の項目を削除（%lld件）…", "Delete originals (%lld)…"), "action.deleteOriginalsShort": ("元の項目を削除", "Delete originals"),
"a11y.loading": ("読み込み中", "Loading"),
# ライブラリ
"library.type": ("種別", "Type"), "type.all": ("すべて", "All"), "type.photos": ("写真", "Photos"), "type.videos": ("動画", "Videos"),
"library.empty": ("表示できる項目がありません", "No items to show"), "library.indexing": ("項目を確認中です…", "Checking items…"),
"summary.count": ("アクセス可能 %lld件", "%lld accessible items"),
"summary.allMeasured": ("容量 計測済み合計 %@", "Measured total %@"),
"summary.partial": ("容量 確認済み %@（%lld件確認済み・%lld件は未計測）", "Confirmed %@ (%lld measured, %lld not yet measured)"),
"summary.indexing": ("計測中: 形式を確認しています %lld/%lld", "Scanning formats %lld/%lld"),
"summary.filter": ("絞り込み: %@", "Filter: %@"),
"menu.options": ("アルバム・並び替え・絞り込み", "Album, sort & filter"), "menu.album": ("アルバム", "Album"), "menu.sort": ("並び替え", "Sort"), "menu.filter": ("絞り込み", "Filter"),
"album.all": ("すべての項目", "All items"), "sort.newest": ("新しい順", "Newest first"), "sort.oldest": ("古い順", "Oldest first"), "sort.size": ("容量順（未計測は末尾）", "By size (unmeasured last)"),
"filter.minSizeMenu": ("指定容量以上", "Minimum size"), "filter.minSize": ("%.0f MB以上", "≥ %.0f MB"), "filter.none": ("指定なし", "None"),
"filter.unprocessed": ("未処理のみ", "Unprocessed only"), "filter.reset": ("絞り込みを解除", "Clear filters"),
"measure.visible": ("表示中の容量を計測（端末内の原本のみ）", "Measure sizes of shown items (on-device originals)"), "measure.cancel": ("計測を中止", "Stop measuring"),
"limited.banner": ("一部の写真のみアクセスが許可されています。", "Access is limited to selected photos."), "limited.add": ("追加で選択", "Select more"),
"permission.denied": ("写真ライブラリへのアクセスが許可されていません。設定アプリで許可してください。", "Photo library access is not allowed. Please allow it in Settings."),
"permission.restricted": ("この端末では写真ライブラリへのアクセスが制限されています。", "Photo library access is restricted on this device."),
"permission.openSettings": ("設定を開く", "Open Settings"), "permission.request": ("アクセスを許可…", "Allow access…"),
# 詳細
"detail.title": ("詳細", "Details"), "detail.preview": ("プレビュー", "Preview"), "detail.info": ("情報", "Info"), "detail.kind": ("種別", "Kind"),
"detail.format": ("形式", "Format"), "detail.codec": ("コーデック", "Codec"), "detail.size": ("容量", "Size"), "detail.dimensions": ("寸法", "Dimensions"),
"detail.duration": ("長さ", "Duration"), "detail.fps": ("フレームレート", "Frame rate"), "detail.date": ("撮影日時", "Date taken"), "detail.location": ("位置情報", "Location"),
"detail.yes": ("あり", "Yes"), "detail.no": ("なし", "No"), "detail.afterFetch": ("原本取得後に判明", "Known after fetching original"),
"detail.excluded": ("処理対象外", "Not processed"), "detail.measure": ("容量を計測", "Measure size"),
"detail.measureNote": ("端末内の原本から実測します。iCloudのみの項目はダウンロードしません。", "Measured from the on-device original. iCloud-only items are not downloaded."),
# 処理設定
"sheet.title": ("処理設定", "Compression settings"), "sheet.run": ("処理（%lld件）", "Run (%lld)"), "sheet.summary": ("実行前の確認", "Before you run"),
"sheet.count": ("対象", "Targets"), "sheet.countValue": ("写真 %lld件 / 動画 %lld件", "%lld photos / %lld videos"),
"sheet.excluded": ("対象外 %lld件（理由を表示）", "%lld excluded (reasons)"),
"sheet.estimate": ("推定削減量（写真・容量確認済み分のみ）", "Estimated savings (photos with known size only)"),
"sheet.estimateNote": ("推定値です。実測値は処理後に結果画面で表示されます。", "This is an estimate. Measured values appear in the results."),
"sheet.noEstimate": ("容量が未計測のため削減量は見積もれません。処理後に実測値を表示します。", "Sizes are not measured yet, so savings can't be estimated. Measured values appear afterwards."),
"sheet.quality": ("圧縮すると画質が低下します（可逆ではありません）。", "Compression reduces quality and is not lossless."),
"sheet.icloudOn": ("iCloud上の原本は必要に応じてダウンロードします。", "Originals stored only in iCloud will be downloaded as needed."),
"sheet.icloudOff": ("iCloudのみの項目は取得せずスキップします。", "Items stored only in iCloud are skipped (not downloaded)."),
"sheet.keepOriginals": ("元の写真・動画は残し、新しい項目として保存します。", "Originals are kept; results are saved as new items."),
"section.photo": ("写真", "Photos"), "section.video": ("動画", "Videos"), "section.common": ("共通", "Common"),
"photo.mode": ("処理方法", "Method"), "photo.mode.convertOnly": ("形式変換のみ", "Convert only"), "photo.mode.compressOnly": ("圧縮のみ", "Compress only"), "photo.mode.both": ("変換＋圧縮", "Convert + compress"),
"photo.format": ("出力形式", "Output format"), "photo.format.keep": ("元の形式", "Keep original"),
"photo.target": ("1ファイルの上限容量", "Max size per file"), "photo.resolution": ("解像度", "Resolution"), "res.original": ("元の解像度を優先", "Keep original"),
"photo.dropGainMap": ("HDRゲインマップを破棄してSDRで出力", "Drop HDR gain map (output SDR)"),
"photo.footer": ("容量指定は1ファイル当たりの上限です（合計ではありません）。MB=1,000,000バイト。上限を満たせない場合は未達とし保存しません。", "The size limit applies per file, not in total. MB = 1,000,000 bytes. If the limit can't be met the item is marked unreached and not saved. Photos with an HDR gain map are output as SDR (turn off to exclude them)."),
"preset.custom": ("任意…", "Custom…"), "validation.positive": ("正の数値を入力してください", "Enter a positive number"),
"validation.tooSmall": ("極端に小さい値は品質制約により達成できない場合があります", "Very small values may be unreachable due to quality limits"),
"video.mode": ("圧縮モード", "Mode"), "video.mode.size": ("容量指定", "Target size"), "video.mode.reduction": ("削減率指定", "Reduction"), "video.mode.preset": ("画質プリセット", "Quality preset"),
"video.target": ("出力の上限容量", "Max output size"), "video.reduction": ("削減率", "Reduction"), "video.preset": ("画質", "Quality"),
"preset.high": ("高画質（最大2160p）", "High (up to 2160p)"), "preset.standard": ("標準（最大1080p）", "Standard (up to 1080p)"), "preset.light": ("軽量（最大720p）", "Light (up to 720p)"),
"video.container": ("コンテナ", "Container"), "video.codec": ("コーデック", "Codec"), "video.resolution": ("解像度（上限）", "Resolution (max)"),
"video.fps": ("フレームレート", "Frame rate"), "fps.original": ("元のFPSを優先", "Keep original"), "fps.max30": ("最大30fps", "Up to 30 fps"), "fps.max60": ("最大60fps", "Up to 60 fps"),
"video.keepAudio": ("音声を維持", "Keep audio"), "video.autoDownscale": ("目標に届かないとき解像度を段階的に下げる", "Lower resolution step by step if needed"),
"video.allowFpsReduction": ("必要なら60fps等を30fpsに下げる", "Allow reducing high frame rates to 30 fps if needed"),
"video.footer": ("動画は元の解像度・FPSを優先し、目標に届かない場合のみ許可された範囲で下げます。尺の短縮や音声の削除は行いません。再エンコードはアップスケールしません。", "Original resolution and frame rate are preferred; they are lowered only within what you allow. Videos are never trimmed and audio is never removed. No upscaling."),
"common.keepLocation": ("位置情報を保持", "Keep location"), "common.keepDate": ("撮影日時を保持", "Keep date taken"), "common.icloud": ("iCloudからの原本取得を許可", "Allow downloading originals from iCloud"),
"common.footer": ("位置情報・撮影日時を保持しない場合、新しい項目からそれらを除去します（保存日時はシステムが付与します）。iCloud取得を許可すると原本をAppleのサービスからダウンロードします。", "If you turn these off, location/date are removed from the new item (the system still assigns a save date). Allowing iCloud downloads fetches originals from Apple's service."),
# 進捗・結果
"progress.title": ("処理中", "Processing"), "progress.count": ("%lld / %lld 件完了", "%lld of %lld done"), "progress.remaining": ("残り約%lld秒", "About %lld s left"),
"progress.current": ("現在の項目", "Current item"), "progress.stage": ("段階", "Stage"), "progress.attempt": ("試行 %lld 回目", "Attempt %lld"),
"progress.foregroundNote": ("処理は画面を開いている間に行われます。アプリを離れると安全に中断し、戻ってから再開できます。", "Processing runs while the app is in the foreground. Leaving the app pauses safely; you can resume later."),
"count.succeeded": ("成功", "Succeeded"), "count.skipped": ("スキップ", "Skipped"), "count.unreached": ("未達", "Unreached"), "count.failed": ("失敗", "Failed"), "count.cancelled": ("キャンセル", "Cancelled"),
"stage.fetching": ("原本を取得中", "Fetching original"), "stage.encoding": ("圧縮中", "Compressing"), "stage.validating": ("検証中", "Verifying"), "stage.saving": ("保存中", "Saving"),
"state.pending": ("待機中", "Pending"), "state.fetching": ("取得中", "Fetching"), "state.encoding": ("圧縮中", "Compressing"), "state.validating": ("検証中", "Verifying"), "state.saving": ("保存中", "Saving"),
"state.savedUnverified": ("保存済み・未検証", "Saved, unverified"), "state.succeeded": ("成功", "Succeeded"), "state.skipped": ("スキップ", "Skipped"),
"state.targetUnreachable": ("未達", "Target not reached"), "state.failed": ("失敗", "Failed"), "state.cancelled": ("キャンセル", "Cancelled"),
"result.title": ("結果", "Results"), "result.summary": ("件数", "Counts"), "result.measured": ("実測容量（保存済みの項目）", "Measured sizes (saved items)"),
"result.original": ("元", "Original"), "result.output": ("出力", "Output"), "result.potential": ("潜在削減量", "Potential savings"),
"result.originalsKeptNote": ("元の項目が残っている間、端末の空き容量は減っていません。潜在削減量は元の項目を削除して初めて反映されます（「最近削除した項目」からも削除すると空き容量が増えます）。", "While originals remain, no space has been freed. Potential savings apply only after deleting the originals (and emptying Recently Deleted)."),
"result.deletedNote": ("元の項目は削除済みです。「最近削除した項目」が空になるまで空き容量は増えない場合があります。", "Originals were deleted. Free space may not increase until Recently Deleted is emptied."),
"result.items": ("項目", "Items"), "result.interrupted": ("処理が中断されました。完了分は保存されています。", "Processing was interrupted. Completed items are saved."),
"result.manualReview": ("保存結果が不明です。写真アプリで重複がないか確認してください（自動再試行しません）。", "The save result is unknown. Check Photos for a duplicate (not retried automatically)."),
"result.unreachedHint": ("品質の下限でも指定容量に届きませんでした。上限を緩めて再試行できます。", "Could not meet the limit even at minimum quality. Relax the limit and retry."),
"result.deleteNote": ("元の項目は、保存・検証が完了したものだけが削除対象です。削除は写真アプリの確認後に行われ、iCloud同期により他の端末からも削除されます。", "Only originals whose copies were saved and verified can be deleted. Photos asks for confirmation, and iCloud sync removes them from other devices too."),
"delete.confirmTitle": ("%lld件の元の項目を削除しますか？", "Delete %lld originals?"),
"delete.confirmMessage": ("新しく保存した項目は残ります。iCloud写真を使っている場合、他の端末の元の項目も削除されます。「最近削除した項目」は自動では空にしません。", "The newly saved items are kept. With iCloud Photos, the originals are removed on your other devices too. Recently Deleted is not emptied automatically."),
# 履歴
"history.empty": ("履歴はまだありません", "No history yet"), "history.conditions": ("処理条件", "Conditions"),
"history.counts": ("%lld件中 成功%lld・未達/失敗%lld", "%lld items: %lld succeeded, %lld unreached/failed"), "history.savings": ("潜在削減量 %@", "Potential savings %@"),
"history.originalsKept": ("元の項目: 残っています", "Originals: kept"), "history.originalsDeleted": ("元の項目: %lld件削除済み", "Originals: %lld deleted"),
"history.photoCond": ("写真: %@ / 上限 %@", "Photos: %@ / limit %@"), "history.videoCondSize": ("動画: 容量指定 %@ / %@", "Videos: target %@ / %@"),
"history.videoCondReduction": ("動画: %lld%%削減 / %@", "Videos: %lld%% reduction / %@"), "history.videoCondPreset": ("動画: プリセット %@ / %@", "Videos: preset %@ / %@"),
"history.metaCond": ("位置情報保持: %@ / 撮影日時保持: %@", "Keep location: %@ / Keep date: %@"),
"jobstatus.running": ("実行中", "Running"), "jobstatus.completed": ("完了", "Completed"), "jobstatus.cancelled": ("キャンセル", "Cancelled"), "jobstatus.interrupted": ("中断", "Interrupted"),
# 設定
"settings.photosAccess": ("写真へのアクセス", "Photos access"), "settings.permission": ("現在の許可", "Current permission"),
"auth.notDetermined": ("未選択", "Not determined"), "auth.denied": ("拒否", "Denied"), "auth.restricted": ("制限あり", "Restricted"), "auth.limited": ("一部の写真のみ", "Limited"), "auth.authorized": ("すべての写真", "Full access"),
"settings.language": ("言語", "Language"), "settings.languageHeader": ("表示言語", "Display language"), "language.system": ("端末の設定に従う", "Follow device"),
"summary.compact": ("%lld件 · %@", "%lld items · %@"), "summary.compactPartial": ("%lld件 · %@以上", "%lld items · ≥ %@"),
"action.compress": ("圧縮", "Compress"), "select.none": ("項目を選択してください", "Select items"), "select.count": ("%lld件を選択中", "%lld selected"),
"detail.infoButton": ("情報", "Info"), "detail.unavailable": ("端末内に表示できるデータがありません（iCloudのみ）", "Not available on this device (iCloud only)"),
"sheet.target": ("対象", "Items"), "sheet.excludedShort": ("対象外 %lld件", "%lld excluded"),
"progress.counts": ("成功 %lld · スキップ %lld · 未達 %lld · 失敗 %lld", "Done %lld · Skipped %lld · Unreached %lld · Failed %lld"),
"result.headline": ("%lld件を圧縮しました", "%lld compressed"), "result.headlineNone": ("圧縮された項目はありません", "Nothing was compressed"),
"result.saved": ("%@ 削減", "%@ saved"), "result.others": ("スキップ %lld · 未達 %lld · 失敗 %lld", "Skipped %lld · Unreached %lld · Failed %lld"),
"sort.date": ("日付順（新しいものが下）", "By date (newest at bottom)"),
"select.title": ("項目を選択", "Select Items"), "action.selectAllShort": ("すべて選択", "Select All"), "action.clearSelectionShort": ("選択解除", "Deselect All"),
"settings.keepAwake": ("処理中は画面をスリープさせない", "Keep screen awake while processing"), "settings.keepAwakeNote": ("処理中のみ有効です。", "Applies only while processing."),
"settings.privacy": ("プライバシー", "Privacy"),
"privacy.body": ("写真・動画の処理は端末内で完結します。アカウント登録、広告、解析、外部サーバーへの送信は一切ありません。iCloud写真から原本を取得する場合のみ、Appleのサービスからダウンロードします。履歴には識別子と結果のみを保存し、画像や位置座標は保存しません。", "Everything happens on your device. There are no accounts, ads, analytics or uploads. Originals are downloaded from iCloud only if you allow it. History stores only identifiers and results — never images or coordinates."),
"settings.data": ("データ", "Data"), "settings.clearHistory": ("履歴を削除", "Delete history"), "settings.clearHistoryConfirm": ("履歴をすべて削除しますか？", "Delete all history?"),
"settings.clearCache": ("容量キャッシュと一時ファイルを削除", "Clear size cache & temp files"), "settings.dataNote": ("元の写真・動画や保存済みの項目には影響しません。", "Your photos and saved items are not affected."),
# 動的キー
"error.unsupportedFormat": ("未対応の形式", "Unsupported format"), "error.specialAsset": ("特殊素材のため対象外", "Special media excluded"), "error.iCloudNotAllowed": ("iCloudのみの項目（取得が許可されていません）", "iCloud-only item (download not allowed)"),
"error.networkUnavailable": ("通信エラー（再試行できます）", "Network error (can retry)"), "error.fetchFailed": ("原本の取得に失敗", "Failed to fetch original"), "error.encodeFailed": ("圧縮に失敗", "Compression failed"),
"error.validationFailed": ("出力の検証に失敗", "Output verification failed"), "error.saveFailed": ("保存に失敗", "Save failed"), "error.deleteFailed": ("削除に失敗", "Delete failed"),
"error.insufficientStorage": ("空き容量不足", "Not enough free space"), "error.permissionLost": ("写真へのアクセス権限が変更されました", "Photo access changed"), "error.targetUnreachable": ("指定容量に届きませんでした", "Could not reach the size limit"),
"error.notSmaller": ("結果が元より小さくないため保存しませんでした", "Result was not smaller, so it was not saved"), "error.alreadySmallEnough": ("すでに指定容量以下のため処理不要", "Already within the limit"),
"error.cancelled": ("キャンセルされました", "Cancelled"), "error.metadataMismatch": ("撮影日時/位置情報の保持を確認できませんでした", "Could not confirm date/location were kept"),
"error.originalChanged": ("処理中に元の項目が変更されました", "Original changed during processing"), "error.unknown": ("不明なエラー", "Unknown error"),
"special.livePhoto": ("Live Photoは初期版では対象外", "Live Photos are not supported yet"), "special.raw": ("RAW/ProRAWは初期版では対象外", "RAW/ProRAW is not supported yet"), "special.animated": ("アニメーション画像は対象外", "Animated images are excluded"),
"special.depthOrHDR": ("深度データ付き（ポートレート等）の写真は対象外", "Photos with depth data (e.g. Portrait) are excluded"), "special.edited": ("編集済みの項目は初期版では対象外", "Edited items are not supported yet"),
"special.hdrVideo": ("HDR動画は初期版では対象外", "HDR video is not supported yet"), "special.cinematic": ("シネマティック動画は対象外", "Cinematic video is excluded"), "special.slowMotion": ("スローモーション動画は対象外", "Slow-motion video is excluded"),
"special.spatial": ("空間ビデオは対象外", "Spatial video is excluded"), "special.multiTrack": ("複数の映像/音声トラックを持つ動画は対象外", "Videos with multiple tracks are excluded"),
"special.png": ("透明部分を含むPNGは対象外です（JPEG/HEICにすると透明が失われるため）", "PNG with transparency is excluded (JPEG/HEIC cannot keep transparency)"), "special.unknown": ("形式を判別できないため対象外（安全のため）", "Format unknown — excluded for safety"),
"deletion.notRequested": ("未削除", "Kept"), "deletion.eligible": ("削除可能", "Eligible"), "deletion.requested": ("削除要求中", "Delete requested"), "deletion.deleted": ("削除済み", "Deleted"),
"deletion.denied": ("削除が拒否されました", "Delete declined"), "deletion.failed": ("削除に失敗", "Delete failed"), "deletion.ineligible": ("削除対象外", "Not eligible"),
# --- v0.2 追加 ---
"mode.title": ("処理方法", "Method"), "mode.targetSize": ("指定容量以下に圧縮", "Compress to a size"), "mode.reduction": ("指定割合を削減", "Reduce by a percentage"),
"mode.auto": ("画質優先の自動圧縮", "Automatic (quality first)"), "mode.convertOnly": ("形式のみ変換", "Convert format only"),
"mode.autoNote": ("画質を優先して自動で圧縮します。容量は保証せず、元より小さくならない場合は保存しません。", "Compresses automatically, prioritizing quality. Size isn't guaranteed; results that aren't smaller are not saved."),
"mode.convertNote": ("画質・解像度は変えず形式だけ変換します（動画は可能なら再エンコードなし）。容量は増える場合があります。", "Only the format changes (videos are remuxed without re-encoding when possible). Size may increase."),
"section.method": ("処理方法", "Method"), "method.footer": ("すでに指定容量以下の項目は、形式変換が必要でない限りスキップします。容量削減を目的とした処理で元より大きくなった場合は保存しません。", "Items already within the limit are skipped unless a format conversion is needed. If a size-reducing result is not smaller than the original, it is not saved."),
"hdr.toggle": ("HDR写真を処理する", "Process HDR photos"),
"hdr.noticeOn": ("HDR写真はSDRに変換されHDR情報が失われます。HDR動画は対象外です。", "HDR photos are converted to SDR and lose HDR information. HDR videos are not processed."),
"hdr.noticeOff": ("HDR写真は処理対象外になります。HDR動画も対象外です。", "HDR photos are excluded. HDR videos are excluded too."),
"hdr.none": ("なし（元もSDR）", "None (original is SDR)"), "hdr.dropped": ("HDR情報が失われました（SDR出力）", "HDR information lost (SDR output)"), "hdr.kept": ("HDRを保持", "HDR kept"),
"save.toLibrary": ("写真ライブラリに保存", "Save to Photos library"), "save.noteLibrary": ("新しい項目として保存し、元は残します。", "Saved as new items; originals are kept."),
"save.noteShareOnly": ("ライブラリは変更せず、圧縮後ファイルを共有します（原本削除はできません）。", "Photos library is not changed; share the compressed files (originals can't be deleted)."),
"sheet.advanced": ("詳細設定", "Advanced"), "preset.auto": ("自動", "Auto"), "common.skipProcessed": ("処理済みの項目をスキップ", "Skip items already processed"),
"wait.thermal.serious": ("端末の温度が高いため、冷めるまで待機しています…", "The device is hot; waiting for it to cool down…"),
"wait.memory.warning": ("メモリ不足のため、回復を待機しています…", "Low memory; waiting for recovery…"),
"action.share": ("共有", "Share"), "action.shareAll": ("圧縮後のファイルを共有…", "Share compressed files…"),
"result.shareOnlyNote": ("共有のみ: 写真ライブラリは変更していません。元の項目は削除できません。共有用ファイルは履歴を削除するまで保持されます。", "Share only: your library was not changed and originals can't be deleted. Files are kept until you delete the history."),
"result.shareOnlyItem": ("共有用に保持（ライブラリ未保存）", "Kept for sharing (not saved to library)"),
"compare.title": ("圧縮前後の比較", "Before / After"), "compare.loading": ("ファイルを読み込み中…", "Loading files…"), "compare.toggle": ("表示", "Show"),
"compare.original": ("元", "Original"), "compare.processed": ("圧縮後", "Processed"), "compare.details": ("比較", "Comparison"),
"compare.zoomIn": ("拡大", "Zoom in"), "compare.zoomOut": ("縮小", "Zoom out"), "compare.reset": ("リセット", "Reset"),
"compare.noOutput": ("圧縮後のファイルが見つかりません。", "The processed file could not be found."), "compare.readFailed": ("ファイルを読み込めませんでした。", "Could not read the files."),
"compare.icloud": ("元の原本はiCloudにのみあります。設定でiCloudからの取得を許可すると比較できます。", "The original is only in iCloud. Allow iCloud downloads in settings to compare."),
"compare.audio": ("音声", "Audio"), "compare.reduction": ("削減率", "Reduction"), "compare.date": ("撮影日時（ファイル）", "Date taken (file)"), "compare.location": ("位置情報（ファイル）", "Location (file)"),
"compare.timezone": ("タイムゾーン", "Time zone"), "compare.altitude": ("標高", "Altitude"), "compare.camera": ("カメラ・レンズ・露出情報", "Camera, lens & exposure"),
"compare.assetDate": ("撮影日時（写真ライブラリ）", "Date taken (library)"), "compare.assetLocation": ("位置情報（写真ライブラリ）", "Location (library)"),
"compare.favorite": ("お気に入り", "Favorite"), "compare.albums": ("アルバム", "Albums"), "compare.hdr": ("HDR情報", "HDR"),
"pres.kept": ("保持", "Kept"), "pres.notPresent": ("元になし（付与していません）", "Not in original (none added)"), "pres.removedByUser": ("設定により除去", "Removed by setting"),
"pres.lost": ("失われました", "Lost"), "pres.unverified": ("未検証", "Unverified"),
"history.videoCondAuto": ("動画: 画質優先の自動 / %@", "Videos: automatic / %@"), "history.videoCondConvert": ("動画: 形式変換のみ → %@", "Videos: convert only → %@"),
"error.alreadyProcessed": ("処理済みのためスキップ", "Already processed"), "error.noConversionNeeded": ("変換先が元と同じ形式のため処理不要", "Already in the target format"),
"error.thermalStop": ("端末の温度/メモリ状態のため一時停止しました（再開できます）", "Paused because of device temperature/memory (you can resume)"),
"special.hdrPhoto": ("HDR写真は設定により対象外", "HDR photos are excluded by your setting"),
}

# 処理設定まわりは短く・括弧書きなし(v0.2.3)
T.update({
"sheet.title": ("処理設定", "Settings"), "sheet.countValue": ("写真 %lld ・ 動画 %lld", "%lld photos · %lld videos"),
"sheet.target": ("対象", "Items"), "sheet.excludedShort": ("対象外 %lld件", "%lld excluded"),
"sheet.estimate": ("推定削減量", "Estimated savings"), "sheet.advanced": ("詳細", "Advanced"),
"mode.title": ("方法", "Method"), "mode.targetSize": ("容量を指定", "Target size"), "mode.reduction": ("削減率を指定", "Reduction"),
"mode.auto": ("おまかせ", "Automatic"), "mode.convertOnly": ("形式のみ変換", "Convert only"),
"mode.autoNote": ("画質を優先して自動で圧縮します。", "Compresses automatically, quality first."),
"mode.convertNote": ("画質は変えず、形式だけ変換します。", "Changes only the format."),
"photo.target": ("写真の上限", "Photo limit"), "video.target": ("動画の上限", "Video limit"), "video.reduction": ("削減率", "Reduction"),
"photo.format": ("形式", "Format"), "photo.format.keep": ("そのまま", "Keep"), "photo.resolution": ("解像度", "Resolution"),
"res.original": ("そのまま", "Original"), "fps.original": ("そのまま", "Original"),
"video.resolution": ("解像度上限", "Max resolution"), "video.fps": ("フレームレート", "Frame rate"),
"video.container": ("形式", "Format"), "video.codec": ("コーデック", "Codec"), "video.preset": ("画質", "Quality"),
"preset.high": ("高画質", "High"), "preset.standard": ("標準", "Standard"), "preset.light": ("軽量", "Light"), "preset.auto": ("自動", "Auto"),
"fps.max30": ("30fps以下", "≤ 30 fps"), "fps.max60": ("60fps以下", "≤ 60 fps"),
"video.autoDownscale": ("必要なら解像度を下げる", "Lower resolution if needed"),
"video.allowFpsReduction": ("必要なら30fpsに下げる", "Lower to 30 fps if needed"),
"video.keepAudio": ("音声を残す", "Keep audio"),
"common.keepLocation": ("位置情報を残す", "Keep location"), "common.keepDate": ("撮影日時を残す", "Keep date"),
"common.icloud": ("iCloudから取得", "Download from iCloud"), "common.skipProcessed": ("処理済みはスキップ", "Skip processed"),
"hdr.toggle": ("HDR写真も処理", "Process HDR photos"),
"hdr.noticeOn": ("SDRに変換されます", "Converted to SDR"), "hdr.noticeOff": ("HDR写真は対象外です", "HDR photos are excluded"),
"save.toLibrary": ("ライブラリに保存", "Save to library"), "save.noteShareOnly": ("保存せず、共有のみ行います。", "Not saved; share only."),
"section.method": ("", ""), "section.photo": ("写真", "Photos"), "section.video": ("動画", "Videos"), "section.common": ("共通", "Common"),
"select.count": ("%lld件", "%lld"), "select.title": ("項目を選択", "Select"),
"action.selectAllShort": ("すべて選択", "Select All"), "action.clearSelectionShort": ("選択解除", "Deselect All"),
"filter.typeMenu": ("表示", "Show"),
})

root = pathlib.Path(__file__).resolve().parent.parent
src = root / "Sources/PhotoSlimUI"
used = set()
for f in src.rglob("*.swift"):
    used |= set(re.findall(r'loc\("([^"\\]+)"', f.read_text()))
missing = sorted(k for k in used if k not in T)
if missing:
    print("MISSING:", missing); sys.exit(1)
DYN = r"(error|special|deletion|auth|jobstatus|wait|pres|mode|hdr)\."
unused = sorted(k for k in T if k not in used and not re.match(DYN, k))
for k in unused: del T[k]           # 使われなくなったキーはカタログから除く
if unused: print("pruned unused keys:", len(unused))

spec = lambda t: re.findall(r"%(?:\.\d+)?(?:lld|@|f)|%%", t)
bad = [k for k, (ja, en) in T.items() if spec(ja) != spec(en)]
if bad: print("FORMAT MISMATCH:", bad); sys.exit(1)

out = {"sourceLanguage": "ja", "version": "1.0", "strings": {}}
for k, (ja, en) in sorted(T.items()):
    out["strings"][k] = {"extractionState": "manual", "localizations": {
        "ja": {"stringUnit": {"state": "translated", "value": ja}},
        "en": {"stringUnit": {"state": "translated", "value": en}}}}
(src / "Resources/Localizable.xcstrings").write_text(json.dumps(out, ensure_ascii=False, indent=2) + "\n")
print(f"wrote {len(T)} keys")
