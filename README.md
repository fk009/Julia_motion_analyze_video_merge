# Julia 動画解析・結合システム v2.2

CPU 並列処理対応／FFMPEG 統合の高性能動画解析・分類・結合パイプライン

***

## 概要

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

# メモ

こちらもほとんどをAIによって作成しました。
最初にGeminiを使って骨組みを作成し、perprexityのラボで複数ファイルに機能を分割しつつ、それぞれ機能を追加しました。
最終的にCursorを使って細かなバグなどを修正しました。
初めてほぼすべてをAIを使って作成してみたものなので、いろんなAIツールを使ってみました。
perprexityのラボは時間を使いますが、思ったよりも性能がよかったです。
ただ修正したファイルを上げなおしたりするのは手間がかかるので、全体はCLINEやCursorで修正し、それでは解決できない、または小規模な機能についてはこちらを使うといいかもしれません。



