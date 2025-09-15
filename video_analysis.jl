# video_analysis.jl

# 並列処理と効率化を図った動画解析システム（最適化・早期終了対応版）

# --- パッケージのインポート ---
using Images
using ImageContrastAdjustment
using ImageFiltering
using FFMPEG
using Logging
using ObjectDetector
using FileIO
using Statistics
using Base.Threads
using Distributed
using SharedArrays

# --- 外部ファイルの読み込み ---
include("config.jl")  # 改善版設定ファイル

# --- グローバル変数の定義 ---
global yolo_models = Dict{Int,Any}() # スレッドごとのYOLOモデル
global yolo_batches = Dict{Int,Any}() # スレッドごとのバッチ

# GPU警告抑制用の環境変数設定
ENV["MLDATADEVICES_SILENCE_WARN_NO_GPU"] = "1"

# --- 関数: 並列対応YOLOモデル初期化 ---
function initialize_yolo_models_parallel()
    @info "YOLOv3-tinyモデルを並列初期化中..."
    
    # モデル作成ロック
    model_lock = ReentrantLock()
    
    # 各スレッドでモデルを初期化（修正：安全な初期化とキャッチを追加）
    @threads for i in 1:nthreads()
        tid = threadid()
        try
            # ロックして安全に初期化
            lock(model_lock) do
                if !haskey(yolo_models, tid)
                    # YOLOモデル初期化
                    local model = YOLO.v3_tiny_416_COCO(batch=1, silent=true)
                    local batch = emptybatch(model)
                    
                    # 辞書に保存
                    yolo_models[tid] = model
                    yolo_batches[tid] = batch
                    @debug "スレッド $tid でYOLOモデル初期化完了"
                end
            end
        catch e
            # 初期化エラーをログに記録し、nilを設定
            @error "スレッド $tid でYOLOモデル初期化失敗: $e"
            
            # ロックして安全に例外処理
            lock(model_lock) do
                yolo_models[tid] = nothing
                yolo_batches[tid] = nothing
            end
        end
    end
    
    # 初期化に失敗したスレッドがあるか確認
    failed_threads = 0
    for tid in 1:nthreads()
        if !haskey(yolo_models, tid) || yolo_models[tid] === nothing
            failed_threads += 1
        end
    end
    
    if failed_threads > 0
        @warn "YOLOモデル初期化に失敗したスレッド数: $failed_threads"
    end
    
    @info "YOLOモデルの並列初期化が完了しました"
end

# --- 関数: 最適化されたフレーム前処理 ---
function preprocess_frame_optimized(frame)
    try
        # より効率的な前処理パイプライン
        gray = Gray.(frame)
        
        # メモリ効率を考慮したフィルタリング
        blurred = imfilter(gray, Kernel.gaussian(0.8)) # 軽量化
        stretched = adjust_histogram(blurred, LinearStretching())
        
        # メディアンフィルタサイズを奇数に修正（2,2→3,3）
        denoised = mapwindow(median, stretched, (3,3))
        
        return RGB.(denoised)
    catch e
        @debug "フレーム前処理エラー: $e"
        return frame # 前処理失敗時は元フレームを返す
    end
end

# --- 関数: 効率化された動き検出 ---
function detect_motion_efficient(prev_frame_gray::AbstractMatrix{<:Gray},
                                current_frame_gray::AbstractMatrix{<:Gray})
    try
        # 最適化された差分計算
        diff_frame = abs.(Float64.(prev_frame_gray) .- Float64.(current_frame_gray))
        
        # 複数閾値での効率的な判定
        thresh_low = 0.015 # 微調整
        thresh_med = 0.04 # 微調整
        thresh_high = 0.08 # 微調整
        
        # ベクトル化された計算
        total_pixels = length(diff_frame)
        
        # より安全な計算方法
        motion_low = count(x -> x > thresh_low, diff_frame) / max(total_pixels, 1)
        motion_med = count(x -> x > thresh_med, diff_frame) / max(total_pixels, 1)
        motion_high = count(x -> x > thresh_high, diff_frame) / max(total_pixels, 1)
        
        # 判定ロジック
        is_subtle = motion_low > 0.0008
        is_moderate = motion_med > 0.004
        is_strong = motion_high > 0.015
        is_global = motion_low > 0.65 # 調整
        
        return is_subtle, is_moderate, is_strong, is_global, motion_low, motion_med, motion_high
    catch e
        @error "動き検出エラー: $e"
        # エラー時のフォールバック値
        return true, false, false, false, 0.01, 0.0, 0.0
    end
end

# --- 関数: スレッド対応物体検出（安全性向上） ---
function detect_objects_threaded(frame)
    tid = threadid()
    
    # スレッド専用モデルを取得
    if !haskey(yolo_models, tid) || yolo_models[tid] === nothing
        @warn "スレッド $tid のYOLOモデルが初期化されていません"
        return nothing
    end
    
    # ローカル変数に保存して安全に使用
    local yolo_model = yolo_models[tid]
    local yolo_batch = yolo_batches[tid]
    
    # 安全な検出処理
    try
        # フレームが有効か確認
        if frame === nothing || size(frame, 1) < 10 || size(frame, 2) < 10
            @debug "無効なフレーム: サイズ不足またはnilフレーム"
            return nothing
        end
        
        # フレーム前処理
        processed = preprocess_frame_optimized(frame)
        
        # バッチ準備
        GC.gc(false) # 軽量ガベージコレクション
        yolo_batch[:,:,:,1], _ = prepare_image(processed, yolo_model)
        
        # より効率的な検出設定
        detection_results = yolo_model(yolo_batch, 
                                       detect_thresh=EARLY_TERMINATION_CONFIDENCE_THRESHOLD, 
                                       overlap_thresh=0.45)
        
        return detection_results
    catch e
        @debug "物体検出エラー (スレッド $tid): $e"
        return nothing
    end
end

# --- 関数: バッチ動画解析（並列対応） ---
function analyze_videos_batch(video_paths::Vector{String};
                              max_parallel::Int = min(nthreads(), 4))
    @info "バッチ動画解析開始: $(length(video_paths))本の動画を最大 $max_parallel 並列で処理"
    
    results = Vector{Symbol}(undef, length(video_paths))
    
    # 並列処理でバッチ解析
    @threads for i in 1:length(video_paths)
        try
            results[i] = analyze_video_optimized(video_paths[i])
            @debug "動画 $i/$(length(video_paths)) 解析完了: $(basename(video_paths[i]))"
        catch e
            @error "動画解析エラー: $(basename(video_paths[i])) - $e"
            results[i] = :error
        end
        
        # 定期的なガベージコレクション
        if i % AGGRESSIVE_GC_INTERVAL == 0
            GC.gc()
        end
    end
    
    return results
end

# --- 関数: 最適化されたメイン動画解析（早期終了対応） ---
function analyze_video_optimized(video_path::AbstractString)
    normalized_path = abspath(video_path)
    
    try
        temp_dir = ""
        frames = []
        
        # --- 効率化されたフレーム抽出 ---
        try
            temp_dir = mktempdir()
            frame_path_pattern = joinpath(temp_dir, "frame_%d.jpg")
            
            # より効率的なFFMPEGコマンド（CPUスレッド数を指定）
            threads_option = min(2, nthreads()) # FFMPEGスレッド数制限を2に下げる
            cmd_extract = `$(FFMPEG.ffmpeg) -threads $threads_option -i $normalized_path -vf "select=not(mod(n\\,3))" -vsync vfr -q:v 3 $frame_path_pattern`
            
            stderr_capture_file = tempname()
            
            try
                run(pipeline(cmd_extract, stdout=devnull, stderr=stderr_capture_file))
            catch e
                if e isa ProcessFailedException
                    if isfile(stderr_capture_file)
                        ffmpeg_stderr_output = read(stderr_capture_file, String)
                        rm(stderr_capture_file, force=true)
                        error_type = classify_ffmpeg_error(ffmpeg_stderr_output)
                        if error_type == :moov_atom_missing
                            @error "FFMPEGエラー (moov atom not found) ($normalized_path)"
                        else
                            @error "FFMPEGエラー ($normalized_path): $e"
                        end
                    end
                    rethrow(e)
                else
                    @error "フレーム抽出エラー ($normalized_path): $e"
                    rethrow(e)
                end
            finally
                if isfile(stderr_capture_file)
                    rm(stderr_capture_file, force=true)
                end
            end
            
            frame_files = sort(filter(f -> startswith(f, "frame_") && endswith(f, ".jpg"),
                                    readdir(temp_dir)))
            
            # フレーム読み込みを効率化（メモリ制限）
            max_frames = min(MAX_FRAMES_IN_MEMORY, length(frame_files)) # メモリに保持するフレーム数を制限
            
            for (idx, f_name) in enumerate(frame_files[1:max_frames])
                try
                    frame = load(joinpath(temp_dir, f_name))
                    push!(frames, frame)
                catch e
                    @debug "フレーム読み込みエラー ($f_name): $e"
                end
                
                # 定期的にGC
                if idx % AGGRESSIVE_GC_INTERVAL == 0
                    GC.gc(false)
                end
            end
            
        catch ex_ffmpeg
            @error "FFMPEGフレーム抽出エラー ($normalized_path): $ex_ffmpeg"
            return :error
        finally
            if !isempty(temp_dir) && isdir(temp_dir)
                try
                    rm(temp_dir, recursive=true, force=true)
                catch e
                    @debug "一時ディレクトリ削除失敗: $temp_dir"
                end
            end
        end
        
        # --- フレーム数チェック ---
        if isempty(frames)
            @debug "フレームが読み込めませんでした: $normalized_path"
            return :error
        end
        
        if length(frames) < 2
            @debug "フレーム数が不足: $normalized_path"
            return :no_motion
        end
        
        # --- 効率化された動き検出と物体検出 ---
        prev_frame_gray = Gray.(frames[1])
        motion_detections = []
        object_detections = Dict{Int,Int}()
        
        # フレーム処理範囲を最適化
        frame_step = max(1, min(2, length(frames) ÷ 6)) # ステップを小さくする
        
        # サンプリング範囲を制限
        frame_indices = 1:frame_step:min(length(frames), MAX_FRAMES_IN_MEMORY)
        
        # 人物検出カウンター（早期終了用）
        person_detection_count = 0
        
        for i in frame_indices[2:end]
            try
                # NaNチェック
                if any(isnan, frames[i])
                    @debug "NaN値を含むフレームをスキップ: フレーム $i"
                    continue
                end
                
                # フレーム前処理
                proc_frame = preprocess_frame_optimized(frames[i])
                current_frame_gray = Gray.(proc_frame)
                
                # 効率化された動き検出
                is_subtle, is_moderate, is_strong, is_global, ratio_low, ratio_med, ratio_high = 
                    detect_motion_efficient(prev_frame_gray, current_frame_gray)
                
                push!(motion_detections, (
                    subtle=is_subtle,
                    moderate=is_moderate,
                    strong=is_strong,
                    global_change=is_global,
                    ratio_low=ratio_low,
                    ratio_med=ratio_med,
                    ratio_high=ratio_high
                ))
                
                # 条件付き物体検出（効率化）
                if is_moderate || is_strong || (is_subtle && ratio_low > 0.005)
                    detection_results = detect_objects_threaded(frames[i])
                    
                    if detection_results !== nothing && size(detection_results, 2) > 0
                        for j in 1:size(detection_results, 2)
                            # 安全な添字アクセス
                            if size(detection_results, 1) >= 2
                                class_id = Int(detection_results[end-1, j])
                                object_detections[class_id] = get(object_detections, class_id, 0) + 1
                                
                                # 人物検出の場合（クラスID = 1）カウンター増加
                                if class_id == 1
                                    person_detection_count += 1
                                    
                                    # 【新機能】早期終了の実装
                                    if ENABLE_EARLY_TERMINATION && 
                                       person_detection_count >= EARLY_TERMINATION_PERSON_THRESHOLD
                                        @debug "早期終了: 人物検出閾値($EARLY_TERMINATION_PERSON_THRESHOLD)に到達 - $normalized_path"
                                        # メモリを解放して結果を返す
                                        frames = nothing
                                        GC.gc()
                                        return :person
                                    end
                                end
                            end
                        end
                    end
                end
                
                prev_frame_gray = current_frame_gray
            catch e
                @debug "フレーム処理エラー (フレーム $i): $e"
                continue
            end
            
            # フレーム処理ごとにGC実行（メモリ使用量を抑制）
            if i % AGGRESSIVE_GC_INTERVAL == 0
                GC.gc(false)
            end
        end
        
        # --- 結果判定（最適化） ---
        if isempty(motion_detections)
            @debug "動き検出不可: $normalized_path"
            return :error
        end
        
        # 各種カウント
        subtle_count = count(d -> d.subtle, motion_detections)
        moderate_count = count(d -> d.moderate, motion_detections)
        strong_count = count(d -> d.strong, motion_detections)
        global_change_count = count(d -> d.global_change, motion_detections)
        
        # NaNチェック付き最大値取得
        max_ratios = (
            low = isempty(motion_detections) ? 0.0 : maximum(d -> isnan(d.ratio_low) ? 0.0 : d.ratio_low, motion_detections),
            med = isempty(motion_detections) ? 0.0 : maximum(d -> isnan(d.ratio_med) ? 0.0 : d.ratio_med, motion_detections),
            high = isempty(motion_detections) ? 0.0 : maximum(d -> isnan(d.ratio_high) ? 0.0 : d.ratio_high, motion_detections)
        )
        
        # 全体変化判定（改善）
        global_change_ratio = global_change_count / max(length(motion_detections), 1)
        if global_change_ratio > 0.4
            @debug "全体明度変化検出: $normalized_path"
            return :subtle_change
        end
        
        # 物体検出結果集計
        person_count = get(object_detections, 1, 0)
        vehicle_count = sum(get(object_detections, id, 0) for id in [2,3,4,6,8])
        
        # 安全な配列定義（小さくする）
        other_object_ids = [9,10,11,13,15,16,17,18,19,20]
        other_object_count = sum(get(object_detections, id, 0) for id in other_object_ids)
        
        # --- 改善された分類ロジック ---
        if person_count > 0
            @debug "$normalized_path: 人物検出 ($person_count フレーム)"
            return :person
        elseif vehicle_count > 0
            @debug "$normalized_path: 車両検出 ($vehicle_count フレーム)"
            return :other_motion
        elseif other_object_count > 0
            @debug "$normalized_path: その他物体検出 ($other_object_count フレーム)"
            return :other_motion
        end
        
        # 動きベース判定
        if strong_count > 0
            @debug "$normalized_path: 強い動き検出"
            return :other_motion
        elseif moderate_count >= 2
            @debug "$normalized_path: 中程度動き検出"
            return :other_motion
        elseif subtle_count >= 3
            @debug "$normalized_path: 微細動き検出"
            return :other_motion
        end
        
        # 最終判定
        if subtle_count <= 1 && moderate_count == 0 && strong_count == 0
            @debug "$normalized_path: 動きなし"
            return :no_motion
        else
            @debug "$normalized_path: 微妙な変化"
            return :subtle_change
        end
        
    catch e
        @error "動画解析エラー ($normalized_path): $e"
        return :error
    finally
        # メモリクリーンアップ
        GC.gc(false) # 軽量ガベージコレクション
    end
end

# --- 関数: システム最適化関数 ---
function optimize_system_settings()
    @info "システム設定を最適化中..."
    
    # スレッド数の表示
    @info "利用可能スレッド数: $(nthreads())"
    
    # ガベージコレクションの調整
    if haskey(ENV, "JULIA_GC_HEURISTICS")
        @info "GCヒューリスティクス設定済み: $(ENV["JULIA_GC_HEURISTICS"])"
    else
        @info "GCヒューリスティクスはデフォルト設定"
    end
    
    # メモリ設定の表示
    memory_info = Sys.total_memory() / 1024^3 # GB
    @info "システムメモリ: $(round(memory_info, digits=1)) GB"
    
    # GPU警告抑制
    ENV["MLDATADEVICES_SILENCE_WARN_NO_GPU"] = "1"
    
    return true
end

# --- 関数: パフォーマンス測定用ラッパー ---
function analyze_video_with_timing(video_path::AbstractString)
    start_time = time()
    result = analyze_video_optimized(video_path)
    end_time = time()
    
    processing_time = end_time - start_time
    @debug "動画処理時間: $(round(processing_time, digits=2))秒 - $(basename(video_path))"
    
    return result, processing_time
end

# --- エラー分類関数 ---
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

# --- 初期化関数 ---
function initialize_optimized_system()
    @info "最適化された動画解析システムを初期化中..."
    
    # システム設定最適化
    optimize_system_settings()
    
    # 並列YOLOモデル初期化
    initialize_yolo_models_parallel()
    
    @info "システム初期化完了"
    return true
end