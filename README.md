# Julia 動画解析・結合システム v2.2

CPU 並列処理対応／FFMPEG 統合の高性能動画解析・分類・結合パイプライン

***

## 概要

※ 個人利用前提で作っているため、元動画のファイル名ルールは少し独特です。あらかじめご了承ください。
（## データ形式　の項をご覧ください）


このリポジトリは、Julia 言語と FFmpeg を活用し、複数フォルダ内の動画ファイルを

1) 動体検出・人物検出などによる自動分類
2) 指定秒数以内の映像を時系列で結合
3) 日別・時間別レポート生成
まで一括で行うワークフローを提供します。

主な特徴：

- **CPU 並列処理** で高速化（最大スレッド数に応じた並列解析）
- **リアルタイム移動** \& **早期終了** 機能
- **人物フォルダ優先** の強化版結合ロジック
- 詳細な **ログ／レポート** 自動生成

***

## 必要環境

- Julia 1.11.x
- FFmpeg（コマンドラインで `ffmpeg -version` が実行できること）
- Windows／Linux 両対応
- 以下の Julia パッケージ
    - FFMPEG, VideoIO, Images, ImageFiltering, ImageContrastAdjustment, ObjectDetector, ProgressMeter, LoggingExtras など

`Project.toml`／`Manifest.toml` に記載の依存関係をそのまま利用してください。

※ ffmpegは自分の環境にインストールした後、環境変数を設定してください。


***

## インストール手順

1. 本リポジトリをクローン

```bash
git clone https://github.com/fk009/Julia_motion_analyze_video_merge.git
cd Julia_motion_analyze_video_merge
```

2. Julia プロジェクト環境をアクティベート

```bash
julia --project=.
```

3. パッケージをインストール

```julia
using Pkg; Pkg.instantiate()
```


***

## 設定

`config.jl` 内で次の項目を変更してください：

- `MOVIE_SOURCE_DIR`：解析対象の動画フォルダパス
- `OUTPUT_BASE_DIR`：分類・結合後動画の出力先
- `LOG_BASE_DIR`：ログファイル出力先
- `MERGE_THRESHOLD_SECONDS`：結合の閾値秒数
- 並列スレッド数やバッチサイズなどのチューニングパラメータ

***

## 実行方法

### 通常起動

シーケンシャルまたは標準並列（自動スレッド数制御）で処理を実行します。

```bash
julia --project=. main_improved.jl
```

または

```bash
julia --project=. -t 4 main_improved.jl
```

- `-t N`：Julia のスレッド数を指定（例：`-t 4` で 4 スレッド）


### 明示的に並列処理を行う起動

より積極的に並列バッチ処理を行いたい場合は、以下のように環境変数でスレッド数を設定してから起動します。

```powershell
# PowerShell の例
$Env:JULIA_NUM_THREADS = "16"
$Env:JULIA_GC_INTERVAL = "5"
julia --project=. -t 16 main_improved.jl
```

```bash
# Bash の例
export JULIA_NUM_THREADS=16
export JULIA_GC_INTERVAL=5
julia --project=. -t 16 main_improved.jl
```

- `JULIA_NUM_THREADS`：Julia が利用する最大スレッド数
- `JULIA_GC_INTERVAL`：GC の頻度（秒）

***

## ディレクトリ構成

```
.
├── config.jl
├── main_improved.jl
├── video_analysis.jl
├── video_processing.jl
├── report_generator-fixed.jl
├── utils-fixed.jl
├── logging-fixed.jl
├── Project.toml
└── Manifest.toml
```

- `config.jl`：グローバル設定
- `video_analysis.jl`：動画解析ロジック
- `video_processing.jl`：分類後のファイル移動・結合処理
- `report_generator-fixed.jl`：日別レポート生成
- `utils-fixed.jl`：共通ユーティリティ
- `logging-fixed.jl`：スレッド対応ロギング

***

## ログ \& レポート

- 実行中はコンソールに Info レベル以上のログを出力
- `LOG_BASE_DIR` に詳細ログファイルを出力
- 各日ごとに `分離詳細_YYYYMMDD.txt` レポートを生成

***


## データ形式

このセクションでは、本システムが出力・保存する各種データの形式と内容をまとめます。

### 1. 動画ファイル

- 元動画
    - 拡張子：`.mp4`
    - ファイル名パターン：`<デバイス名>_YYYY-MM-DD-HH_MM_SS-<連番>.mp4`
        - 例：`CAM1_2025-09-16-08_30_15-0001.mp4`
    - 各フォルダ（人物フォルダ／その他フォルダ／誤検知フォルダ／エラーフォルダ）に振り分けられます。
- 結合後動画
    - 拡張子：`.mp4`
    - ファイル名パターン：
`<デバイス名>_YYYY-MM-DD-HH_MM_SS-<連番>_merged_<連結インデックス>.mp4`
    - 出力先：各日付ディレクトリ配下の “人物フォルダ” “その他フォルダ” “誤検知フォルダ” 内


### 2. ログファイル

- コンソールログ
    - Info レベル以上をターミナルに出力
    - 絵文字とタイムスタンプ付きで実行状況を可視化
- ファイルログ
    - 出力先：`LOG_BASE_DIR`（`config.jl` で設定）
    - ファイル名：`analysis_cpu_parallel_YYYY-MM-DD_HH-MM-SS.log`
    - 記録内容：全ログレベル（Debug/Info/Warn/Error）
        - スレッドID
        - 絵文字アイコン
        - カテゴリ別アイコン（人物／車両／微細変化／無動作／エラー）
        - 詳細なスタックトレースは Debug レベルで記録


### 3. レポートファイル

- テキストレポート
    - 拡張子：`.txt`
    - ファイル名：`分離詳細_YYYYMMDD.txt`
    - 保存場所：各日付ディレクトリ直下
    - 構成：

1. 1時間ごとの撮影統計
2. 1日合計の撮影時間
3. エラー詳細統計（moov atom, invalid data, file not found, permission denied, その他）
4. 各分類フォルダの最終ファイル数・合計時間
5. 備考


### 4. ディレクトリ構造例

```
join_movie/
└─ CAM1/
   └─ 2025/
      └─ 09/
         └─ 16/
            ├─ 人物フォルダ/
            │  ├─ CAM1_2025-09-16-08_30_15-0001.mp4
            │  └─ CAM1_2025-09-16-08_30_15-0001_merged_1.mp4
            ├─ その他フォルダ/
            │  └─ ...
            ├─ 誤検知フォルダ/
            │  └─ ...
            ├─ エラーフォルダ/
            │  └─ ...
            └─ 分離詳細_20250916.txt
```


### 5. 設定ファイル

- `config.jl`
    - 動画ソースディレクトリ（MOVIE_SOURCE_DIR）
    - 出力ベースディレクトリ（OUTPUT_BASE_DIR）
    - ログディレクトリ（LOG_BASE_DIR）
    - フレームレート、結合閾値、並列数、バッチサイズ、GC間隔、早期終了条件 など



# メモ

こちらもほとんどをAIによって作成しました。
最初にGeminiを使って骨組みを作成し、perprexityのラボで複数ファイルに機能を分割しつつ、それぞれ機能を追加しました。
最終的にCursorを使って細かなバグなどを修正しました。
初めてほぼすべてをAIを使って作成してみたものなので、いろんなAIツールを使ってみました。
perprexityのラボは時間を使いますが、思ったよりも性能がよかったです。
ただ修正したファイルを上げなおしたりするのは手間がかかるので、全体はCLINEやCursorで修正し、それでは解決できない、または小規模な機能についてはこちらを使うといいかもしれません。



