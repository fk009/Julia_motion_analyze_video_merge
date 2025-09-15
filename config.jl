# グローバル設定と定数の管理（CPU並列処理最適化版 + リアルタイム処理対応）

# # 1) 環境変数設定（PowerShellセッション内のみ有効）[2]
# $Env:JULIA_NUM_THREADS   = "16"
# $Env:JULIA_GC_INTERVAL   = "5"
# $Env:JULIA_GC_ALLOC_POOL = "1600"
# $Env:FFMPEG_THREADS      = "2"

# # 2) 仮想環境を指定してスクリプト実行[3]
# julia --project=. -t 16 Julia_movie_Analuze/main.jl


# === 基本設定 ===
# 動画のソースディレクトリ（変更時は絶対パス推奨）
const MOVIE_SOURCE_DIR = raw".\movie_test"

# const MOVIE_SOURCE_DIR = raw"I:\movie"


# 結果出力のベースディレクトリ（相対パス指定時は実行ディレクトリ基準）
const OUTPUT_BASE_DIR = "join_movie"

# const OUTPUT_BASE_DIR = raw"I:\Classified_Videos"



# ログファイルの出力ディレクトリ（空文字設定でログ出力無効化）
const LOG_BASE_DIR = "ログデータ"

# フレームレート（FPS）（動画の実際のFPSと一致させる必要あり）
const FPS = 24

# === 動画結合設定 ===
# 動画結合の閾値（秒）（40秒以内の動画を結合、0で結合無効）
const MERGE_THRESHOLD_SECONDS = 40  # 増加→結合動画が長くなる 減少→結合頻度上昇

# === CPU並列処理設定 ===
# 最大並列動画数（物理コア数×2程度が目安）
# const MAX_PARALLEL_VIDEOS = min(Threads.nthreads(), 8)  # 8以上でメモリ使用量急増
const MAX_PARALLEL_VIDEOS = 16  # 物理コア数×2（Ryzen 7 2700X: 8コア×2=16）


# フレーム処理バッチサイズ（メモリ使用量と処理速度のトレードオフ）
# const FRAME_PROCESSING_BATCH_SIZE = 10  # 増加→処理速度↑ メモリ使用量↑
const FRAME_PROCESSING_BATCH_SIZE = 16  # メモリと速度のバランス最適化


# メモリクリーンアップ間隔（低い値でメモリ節約、高い値で処理速度優先）
const MEMORY_CLEANUP_INTERVAL = 30  # 推奨範囲5-50

# === 早期終了設定 ===
# 人物検出時の早期終了機能（falseで全フレーム処理）
const ENABLE_EARLY_TERMINATION = true  # 無効化で精度↑ 処理時間↑

# 人物検出閾値（信頼度0.5以上の検出をカウント）
const EARLY_TERMINATION_PERSON_THRESHOLD = 3  # 減少→早期終了しやすい 過少→誤検知増加
const EARLY_TERMINATION_CONFIDENCE_THRESHOLD = 0.5  # 0.7以上で検出精度↑ 見逃し率↑

# === リアルタイム処理設定 ===
# 即時ファイル移動（falseでバッチ処理後移動）
const ENABLE_REALTIME_MOVE = true  # 無効化でクラッシュ耐性↑ ディスクI/O負荷↓

# 動画結合処理（falseで結合スキップ）
const ENABLE_VIDEO_MERGE = true  # 無効化で処理時間↓ ファイル数↑

# === メモリ管理設定 ===
# 積極的GC間隔（低い値でメモリ使用量↓ 高い値でGC負荷↓）
const AGGRESSIVE_GC_INTERVAL = 5  # 推奨値3-10（低スペ機では3推奨）

# メモリ保持フレーム数（高い値で処理速度↑ 低い値でメモリ使用量↓）
const MAX_FRAMES_IN_MEMORY = 20  # 1080p動画で1フレーム約8MB
