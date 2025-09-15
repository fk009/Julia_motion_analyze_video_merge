# utils-fixed.jl

# CPU並列処理対応ユーティリティ（完全修正版）

using Dates, Logging, Images, ImageContrastAdjustment, ImageFiltering, Statistics

# アトミック統計管理構造体（条件付き定義）
if !@isdefined ProcessingStats
    mutable struct ProcessingStats
        lock::Threads.SpinLock
        total_processed::Int
        total_time::Float64
        category_counts::Dict{Symbol, Int}
        ProcessingStats() = new(Threads.SpinLock(), 0, 0.0, Dict{Symbol, Int}())
    end
end

# グローバル統計変数（条件付き定義）
if !@isdefined GLOBAL_STATS
    const GLOBAL_STATS = ProcessingStats()
end

# 統計情報の更新（スレッドセーフ）
function update_stats!(stats::ProcessingStats, category::Symbol, time::Float64)
    lock(stats.lock) do
        stats.total_processed += 1
        stats.total_time += time
        stats.category_counts[category] = get(stats.category_counts, category, 0) + 1
    end
end

# 統計情報のサマリー取得（スレッドセーフ）
function get_stats_summary(stats::ProcessingStats)
    lock(stats.lock) do
        avg_time = stats.total_processed > 0 ? stats.total_time / stats.total_processed : 0.0
        return (
            total=stats.total_processed,
            avg_time=avg_time,
            categories=copy(stats.category_counts)
        )
    end
end

# 動画ファイル名から情報を抽出
function parse_video_filename(filename::AbstractString)
    try
        m = match(r"^(.*?)_(\d{4})-(\d{2})-(\d{2})-(\d{2})_(\d{2})_(\d{2})-(\d+)\.mp4$", filename)
        m === nothing && return nothing
        
        return (
            m[1], parse(Int, m[2]), parse(Int, m[3]), parse(Int, m[4]),
            parse(Int, m[5]), parse(Int, m[6]), parse(Int, m[7]), m[8]
        )
    catch e
        @error "ファイル名解析エラー" exception=(e, catch_backtrace())
        nothing
    end
end

# ディレクトリ作成（再帰的）
function ensure_dir_exists(path::AbstractString)
    if !isdir(path)
        try
            mkpath(path)
            @debug "フォルダを作成しました: $path"
        catch e
            @error "フォルダ作成に失敗しました: $path, エラー: $e"
            rethrow(e)
        end
    end
end

# 日時オブジェクトの生成
function get_video_datetime(year::Int, month::Int, day::Int, hour::Int, minute::Int, second::Int)
    try
        return DateTime(year, month, day, hour, minute, second)
    catch e
        @warn "日付時刻の変換に失敗: $year-$month-$day $hour:$minute:$second. エラー: $e"
        # 無効な日付時刻の場合、現在時刻をフォールバックとして使用
        @debug "代わりに現在時刻を使用します"
        return now()
    end
end

# FFMPEGエラーの分類
function classify_ffmpeg_error(error_output::String)
    if occursin("moov atom not found", error_output)
        return :moov_atom_missing
    elseif occursin("Invalid data found", error_output)
        return :invalid_data
    elseif occursin("No such file or directory", error_output)
        return :file_not_found
    elseif occursin("Permission denied", error_output)
        return :permission_denied
    else
        return :unknown_error
    end
end

# フレーム前処理（CPU最適化版）- 修正：ウィンドウサイズを奇数(3,3)に変更
function preprocess_frame_cpu_optimized(frame)
    try
        # グレースケール変換
        gray = Gray.(frame)
        
        # ヒストグラム平坦化でコントラストを改善
        stretched = adjust_histogram(gray, LinearStretching())
        
        # メディアンフィルタ（奇数ウィンドウサイズに修正）
        denoised = mapwindow(median, stretched, (3,3))
        
        return RGB.(denoised)
    catch e
        @debug "フレーム前処理エラー: $e"
        return frame # 前処理失敗時は元フレームを返す
    end
end

# 動き検出（CPU最適化版）
function detect_motion_cpu_optimized(prev_frame_gray::AbstractMatrix{<:Gray}, current_frame_gray::AbstractMatrix{<:Gray})
    try
        # 無効なフレームチェック
        if isempty(prev_frame_gray) || isempty(current_frame_gray)
            @debug "空のフレームが渡されました"
            return false, false, false, false, 0.0, 0.0, 0.0
        end
        
        # サイズチェック
        if size(prev_frame_gray) != size(current_frame_gray)
            @debug "フレームサイズが一致しません: $(size(prev_frame_gray)) vs $(size(current_frame_gray))"
            return false, false, false, false, 0.0, 0.0, 0.0
        end
        
        # NaN値チェック
        if any(isnan, prev_frame_gray) || any(isnan, current_frame_gray)
            @debug "フレームにNaN値が含まれています"
            return false, false, false, false, 0.0, 0.0, 0.0
        end
        
        # 基本的な差分計算
        diff_frame = abs.(Float64.(prev_frame_gray) .- Float64.(current_frame_gray))
        
        # 複数の閾値で動きを検出
        thresh_low = 0.015  # より感度を上げる
        thresh_med = 0.04
        thresh_high = 0.08
        
        # 各閾値での二値化
        binary_low = diff_frame .> thresh_low
        binary_med = diff_frame .> thresh_med
        binary_high = diff_frame .> thresh_high
        
        # 動きのあるピクセル数を計算
        motion_pixels_low = sum(binary_low)
        motion_pixels_med = sum(binary_med)
        motion_pixels_high = sum(binary_high)
        
        total_pixels = length(diff_frame)
        
        # 動きの割合を計算（ゼロ除算対策）
        motion_ratio_low = motion_pixels_low / max(total_pixels, 1)
        motion_ratio_med = motion_pixels_med / max(total_pixels, 1)
        motion_ratio_high = motion_pixels_high / max(total_pixels, 1)
        
        # 動きの種類を判定
        is_subtle_motion = motion_ratio_low > 0.001
        is_moderate_motion = motion_ratio_med > 0.005
        is_strong_motion = motion_ratio_high > 0.015  # 閾値を下げる
        
        # 全体的な明るさ変化かどうかを判定
        is_global_change = motion_ratio_low > 0.6  # より厳格に
        
        return is_subtle_motion, is_moderate_motion, is_strong_motion, is_global_change, motion_ratio_low, motion_ratio_med, motion_ratio_high
    catch e
        @error "動き検出中にエラーが発生: $e"
        return false, false, false, false, 0.0, 0.0, 0.0
    end
end

# 安全なファイル操作関数
function safe_file_operation(operation::Function, args...; max_retries=3, error_msg="ファイル操作エラー")
    retries = 0
    while retries < max_retries
        try
            return operation(args...)
        catch e
            retries += 1
            if retries >= max_retries
                @error "$error_msg: $e, リトライ回数 $retries/$max_retries"
                rethrow(e)
            else
                @warn "$error_msg, リトライ中 ($retries/$max_retries): $e"
                sleep(0.5)  # 短い待機時間
            end
        end
    end
end