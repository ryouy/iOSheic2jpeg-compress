# App Store Connect 入力用メタデータ(下書き)

> 名前「PhotoSlim」は仮称です。App Store で重複していると登録できないため、App Store Connect の「新規 App」で使えるか確認してください(使えない場合は `project.yml` の `PRODUCT_NAME` と、ここの名称を変更)。

## 基本情報
| 項目 | 値 |
|---|---|
| Bundle ID | `com.ryouy.photoslim`(App Store Connect で同じIDを登録) |
| SKU | `photoslim-001`(任意) |
| 主言語 | 日本語 |
| カテゴリ | プライマリ: 写真/ビデオ、セカンダリ: ユーティリティ |
| 価格 | 無料 |
| 対応デバイス | iPhone(iOS 17.0以上) |
| バージョン | 1.0.0 (ビルド 1) |

## 日本語
- **名前(30字)**: PhotoSlim
- **サブタイトル(30字)**: 写真と動画をかんたん圧縮
- **プロモーション用テキスト(170字)**: HEIC→JPEG変換、容量指定の圧縮、動画の軽量化。撮影日時や位置情報を保ったまま、端末内だけで処理します。元の写真は残すので安心です。
- **キーワード(100字)**: 圧縮,写真,動画,容量,HEIC,JPEG,PNG,軽量化,画像,縮小,変換,ストレージ,iCloud
- **説明文**:

  PhotoSlimは、iPhoneの写真と動画の容量を減らすためのシンプルなアプリです。

  【できること】
  ・容量を指定して圧縮（例: 1枚あたり1MB以下）
  ・削減率を指定して圧縮（例: 50%削減）
  ・おまかせ（画質優先）の自動圧縮
  ・形式だけを変換（HEIC ⇄ JPEG、PNG → JPEG/HEIC、動画のMP4/MOV）
  ・写真アプリのような見やすい一覧と、ピンチで変えられる表示サイズ
  ・圧縮前後の比較表示、結果の共有

  【安心の設計】
  ・撮影日時・位置情報・向きを保持（設定でオフにもできます）
  ・元の写真・動画は、あなたが確認して許可するまで削除しません
  ・出力は検証してから保存します。元より小さくならない場合は保存しません
  ・すべて端末内で処理。アカウント登録・広告・解析・外部送信はありません

  【ご注意】
  ・Live Photo、RAW、編集済み、透明部分のあるPNG、HDR動画などは対象外です
  ・iCloudにのみある原本は、設定で許可したときだけダウンロードします
  ・処理中はアプリを前面に表示してください
- **このバージョンの新機能**: 初回リリース

## English
- **Name**: PhotoSlim
- **Subtitle**: Shrink photos & videos easily
- **Promotional text**: Convert HEIC to JPEG, compress to a target size, and slim down videos — keeping date and location, entirely on your device. Originals stay safe.
- **Keywords**: compress,photo,video,size,HEIC,JPEG,PNG,shrink,image,convert,storage,iCloud,reduce
- **Description**:

  PhotoSlim is a simple app that reduces the size of your photos and videos.

  WHAT IT DOES
  • Compress to a target size (e.g. under 1 MB per photo)
  • Reduce by a percentage (e.g. 50% smaller)
  • Automatic, quality-first compression
  • Convert format only (HEIC ⇄ JPEG, PNG → JPEG/HEIC, MP4/MOV for video)
  • A familiar Photos-style grid with pinch to resize, before/after comparison, and sharing

  BUILT FOR SAFETY
  • Keeps date taken, location and orientation (you can turn this off)
  • Never deletes originals until you confirm
  • Verifies every result before saving; results that aren't smaller are not saved
  • Everything happens on your device — no accounts, ads, analytics or uploads

  NOTES
  • Live Photos, RAW, edited items, PNGs with transparency, and HDR video are not supported
  • Originals stored only in iCloud are downloaded only if you allow it
  • Keep the app in the foreground while processing

## URL
- サポートURL: <!-- TODO: 必須。GitHubリポジトリURLでも可 https://github.com/ryouy/iOSheic2jpeg-compress -->
- プライバシーポリシーURL: <!-- TODO: 必須。docs/privacy.md を公開したURL(例: GitHub Pagesを /docs で有効化 → https://ryouy.github.io/iOSheic2jpeg-compress/privacy) -->
- マーケティングURL: 任意

## App のプライバシー(栄養ラベル)
**「データを収集しません」** を選択。理由: 外部送信・解析・広告・アカウントが一切ない。`App/PrivacyInfo.xcprivacy` も同内容(トラッキングなし、収集データなし、UserDefaults CA92.1 / DiskSpace E174.1 を申告)。

## 輸出コンプライアンス
`ITSAppUsesNonExemptEncryption = NO` を Info.plist に設定済み(独自暗号化なし)。

## 年齢レーティング質問票
すべて「なし」/「いいえ」(ユーザー生成コンテンツの共有機能・Web閲覧・課金・ギャンブル等なし)。想定: 4+。

## App Review 用メモ(審査メモ欄)
This app compresses/converts photos and videos in the user's photo library, entirely on device. No account or login is required. To test: grant photo access, tap "Select", pick items, tap "Compress", choose a method, and tap "Compress". Results are saved as NEW library items; originals are deleted only after an explicit confirmation on the result screen (iOS shows its own deletion prompt). The app uses PHAssetResource.fileSize (via KVC) only to display file sizes in the grid.
(日本語での連絡: 設定はすべて端末内。ログイン不要。)

## スクリーンショット(必須)
6.9インチ(1320×2868)を最低3〜10枚。推奨: ①一覧 ②選択モード ③処理設定 ④処理中 ⑤結果 ⑥比較 ⑦設定。シミュレータではなく、実際の写真が入った実機/シミュレータで撮影し、個人情報が写らないようにする。
