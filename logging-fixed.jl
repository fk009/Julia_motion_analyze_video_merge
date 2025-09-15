# logging-fixed.jl

# CPU並列処理対応ログシステム（修正版）

using Logging, LoggingExtras, Dates

include("config.jl")

# 絵文字アイコンマッピング
const LOG_ICONS = Dict(
    Logging.Info => "ℹ️",
    Logging.Warn => "⚠️",
    Logging.Error => "❌",
    Logging.Debug => "🔧"
)

# カテゴリ別アイコン
const CATEGORY_ICONS = Dict(
    :person => "👤",
    :other_motion => "🚗",
    :subtle_change => "🌤️",
    :no_motion => "😴",
    :error => "❌"
)

function setup_logging()
    # ログディレクトリ作成
    if !isdir(LOG_BASE_DIR)
        try
            mkpath(LOG_BASE_DIR)
            @debug "ログディレクトリ作成: $LOG_BASE_DIR"
        catch e
            @error "ログディレクトリ作成失敗: $e"
            # ディレクトリ作成に失敗した場合は一時ディレクトリを使用
            global LOG_BASE_DIR = tempdir()
            @warn "代替ログディレクトリを使用: $LOG_BASE_DIR"
        end
    end

    # ログファイル設定
    current_time = Dates.format(now(), "yyyy-mm-dd_HH-MM-SS")
    log_file_path = joinpath(LOG_BASE_DIR, "analysis_cpu_parallel_$current_time.log")

    # ファイルロガー（全レベル記録）
    file_logger = FormatLogger(log_file_path) do io, args
        timestamp = Dates.format(Dates.now(), "yyyy-mm-dd HH:MM:SS.sss")
        thread_id = Threads.threadid()
        icon = get(LOG_ICONS, args.level, "")
        println(io, "[$timestamp][Thread-$thread_id]$icon [$(args.level)] $(args.message)")
    end

    # コンソールロガー（Info以上、絵文字付き）
    console_logger = FormatLogger() do io, args
        timestamp = Dates.format(Dates.now(), "HH:MM:SS")
        icon = get(LOG_ICONS, args.level, "")
        println(io, "[$timestamp]$icon $(args.message)")
    end

    global_logger(TeeLogger(
        file_logger,
        MinLevelLogger(console_logger, Logging.Info)
    ))

    # システム情報ロギング
    @info "🚀 CPU並列処理ログシステム初期化完了"
    @info "├─ ログファイル: $log_file_path"
    @info "├─ システムスレッド数: $(Threads.nthreads())"
    @info "├─ 最大並列動画数: $MAX_PARALLEL_VIDEOS"
    @info "└─ ログレベル: Info以上をコンソールに表示"

    return log_file_path
end

# カテゴリ用ログ関数
function log_category_result(video_path::String, category::Symbol, processing_time::Float64)
    icon = get(CATEGORY_ICONS, category, "📹")
    filename = basename(video_path)
    @info "$icon $(filename) => $category ($(round(processing_time, digits=2))秒)"
end

# エラーログを強化する関数
function log_error_with_details(error_msg::String, exception, video_path::Union{String,Nothing}=nothing)
    error_type = typeof(exception)
    error_str = string(exception)
    
    # 基本エラーメッセージ
    base_msg = "$error_msg: $error_type - $error_str"
    
    # 動画パスが指定されている場合は追加
    if video_path !== nothing
        base_msg = "$base_msg [ファイル: $(basename(video_path))]"
    end
    
    # スタックトレースがある場合は詳細をデバッグログに出力
    if exception isa Exception && isdefined(exception, :stack)
        stack_str = string(exception.stack)
        @debug "詳細スタックトレース: $stack_str"
    end
    
    @error base_msg
    return base_msg
end