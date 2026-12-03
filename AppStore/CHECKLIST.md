# App Store Connect へアップロードするまでの手順

✅ = リポジトリ側で準備済み / ☐ = あなたの作業が必要

## A. この Mac / Apple Developer 側(☐)
1. ☐ Apple Developer Program に加入済みか確認(年額)。
2. ☐ Xcode(最新の安定版)をインストール。
3. ☐ `brew install xcodegen && xcodegen generate` → `PhotoSlim.xcodeproj` を開く。
4. ☐ ターゲット PhotoSlim → Signing & Capabilities → **Team を設定**(`project.yml` の `DEVELOPMENT_TEAM` にチームIDを書いても可)。「Automatically manage signing」ON。
5. ☐ [developer.apple.com](https://developer.apple.com/account) の Identifiers で Bundle ID `com.ryouy.photoslim` を登録(自動署名なら Xcode が作成)。使えない場合は別のIDに変更。
6. ☐ App Store Connect →「マイ App」→ 新規 App(プラットフォーム iOS、名前、主言語 日本語、Bundle ID、SKU)。名前が重複なら変更。

## B. ビルド前の確認(✅/☐)
- ✅ アプリアイコン 1024×1024(`App/Assets.xcassets/AppIcon.appiconset`。差し替える場合は同名PNG、**透過なし**)。再生成: `swift Scripts/make_icon.swift <出力先>`
- ✅ `ITSAppUsesNonExemptEncryption = NO`、利用目的文言(読み取り/追加、日本語・英語)、プライバシーマニフェスト、iPhone専用、iOS 17+、バージョン 1.0.0 (1)
- ☐ **実機で `README.md` の「実機で確認すべき項目」を一通り確認**(特にiOSビルドが通ること、写真アクセス許可、圧縮→保存、元の削除、動画、iCloud、言語切替、ピンチ)。審査前に未検証のまま出さないこと。
- ☐ Xcode で iOS ビルドエラーがないこと(Swift Package は macOS でしか検証していません)。
- ☐ 実機でクラッシュしないこと(特に長い動画、大量選択、バックグラウンド移行)。

## C. アーカイブとアップロード(☐)
1. 実行先を「Any iOS Device (arm64)」にして Product → **Archive**。
2. Organizer → Distribute App → **App Store Connect** → Upload。(Validate App を先に実行すると事前に問題がわかります)
3. 処理後、App Store Connect の TestFlight にビルドが現れる(数分〜)。輸出コンプライアンスの質問は「Info.plist設定済み」なので出ないはず。
4. TestFlight で内部テスト(実機)。

## D. ストア情報の入力(☐)
- `AppStore/metadata.md` の文言をコピー(日本語・英語)。
- プライバシーポリシーURL・サポートURLを設定(`docs/privacy.md`。連絡先欄の TODO を埋めてから公開。GitHub なら Settings → Pages → Branch main / `/docs`)。
- App のプライバシー: 「データを収集しません」。年齢レーティング: 質問票にすべて「なし」。
- スクリーンショット(6.9インチ必須)、価格(無料)、提供地域。
- 審査メモ: `metadata.md` の「App Review 用メモ」を貼る。
- ビルドを選択 →「審査に提出」。

## E. 既知のリスク(審査・品質)
- ⚠︎ **容量表示に `PHAssetResource` の KVC キー `fileSize`(非公開キー)を使用**(`PhotoKitLibrary.resourceFileSize`)。広く使われている方法ですが、公開APIではありません。懸念する場合は、その関数が `nil` を返すようにすれば従来どおり手動計測になります(機能はそのまま動作)。
- ⚠︎ 動画の画質下限(bpp)は暫定値。実機の実動画で確認してください。
- ⚠︎ バックグラウンドでの長時間処理は保証していません(前面で実行する前提と画面に明記)。
- ⚠︎ アプリ名・アイコンは暫定デザインです。
