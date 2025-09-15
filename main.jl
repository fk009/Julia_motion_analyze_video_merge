# main_improved.jl

# CPU並列処理と即時ファイル移動・動画結合を実装した改善版
# 主な機能追加：
# 1. 即時ファイル移動処理
# 2. 動画結合処理の実装
# 3. 早期判定による処理高速化
# 4. メモリ管理の最適化

using Logging, LoggingExtras
using Dates
using ProgressMeter
using Printf
using Base.Threads
using FFMPEG

# GPU警告を抑制
ENV["MLDATADEVICES_SILENCE_WARN_NO_GPU"] = "1"

# --- 設定ファイルと依存関係の読み込み ---
include("config.jl")  # 改善版設定ファイル
include("logging-fixed.jl")
include("utils-fixed.jl")
include("video_analysis.jl")  # 改善版動画解析
include("video_processing.jl")  # 改善版動画処理
include("report_generator-fixed.jl")

# --- グローバル関数定義（トップレベルに移動） ---
function get_video_duration(video_path::AbstractString)
    try
        normalized_path = abspath(video_path)
        isfile(normalized_path) || return 0.0
        
        ffmpeg_exe_path = FFMPEG.ffmpeg
        cmd = `$ffmpeg_exe_path -i $normalized_path -f null -`
        stderr_capture_file = tempname()
        
        try
            run(pipeline(cmd, stdout=devnull, stderr=stderr_capture_file))
        catch e
            e isa ProcessFailedException || return 0.0
        end
        
        if isfile(stderr_capture_file)
            ffmpeg_stderr_output = read(stderr_capture_file, String)
            rm(stderr_capture_file, force=true)
            
            for line in split(ffmpeg_stderr_output, '\n')
                occursin("Duration", line) || continue
                m = match(r"Duration: (\d{2}):(\d{2}):(\d{2})\.(\d{2,3})", line)
                m === nothing && continue
                
                hours = parse(Int, m[1])
                minutes = parse(Int, m[2])
                seconds = parse(Int, m[3])
                frac_str = m[4]
                frac_val = parse(Int, frac_str)
                
                actual_seconds_fraction = length(frac_str) == 2 ? frac_val / 100.0 : frac_val / 1000.0
                return hours * 3600 + minutes * 60 + seconds + actual_seconds_fraction
            end
        end
        
        0.0
    catch e
        @error "動画長取得エラー" exception=(e, catch_backtrace())
        0.0
    end
end

# --- 関数: video_processing.jlの安全な修正 ---
function fix_video_processing()
    original_path = "video_processing.jl"
    isfile(original_path) || return false
    
    try
        content = read(original_path, String)
        fixed_content = replace(content, "include(\"utils.jl\")" => "include(\"utils-fixed.jl\")")
        
        if fixed_content == content
            @info "既に修正済み"
            return true
        end
        
        backup_path = original_path * ".backup"
        !isfile(backup_path) && cp(original_path, backup_path)
        
        write(original_path, fixed_content)
        @info "修正完了"
        true
    catch e
        @error "修正失敗" exception=(e, catch_backtrace())
        false
    end
end

# --- 関数: 即時ファイル移動処理 ---
function move_video_file(video_path::AbstractString, category::Symbol, daily_original_video_data, daily_error_statistics)
    try
        filename = basename(video_path)
        parsed_info = parse_video_filename(filename)
        
        if parsed_info === nothing
            # 解析失敗
            push!(daily_original_video_data,
                (path=video_path, category=:error,
                 duration_seconds=0.0, datetime=nothing))
            daily_error_statistics[:parse_error] =
                get(daily_error_statistics, :parse_error, 0) + 1
            return false
        end
        
        device_name, year, month, day, hour_val, min_val, sec_val, _ = parsed_info
        year_str = @sprintf("%04d", year)
        month_str = @sprintf("%02d", month)
        day_str = @sprintf("%02d", day)
        
        # 出力先ディレクトリパス
        base_output_for_this_day_device =
            joinpath(OUTPUT_BASE_DIR, device_name, year_str, month_str, day_str)
        
        # ディレクトリ作成
        ensure_dir_exists(base_output_for_this_day_device)
        ensure_dir_exists(joinpath(base_output_for_this_day_device, "人物フォルダ"))
        ensure_dir_exists(joinpath(base_output_for_this_day_device, "その他フォルダ"))
        ensure_dir_exists(joinpath(base_output_for_this_day_device, "誤検知フォルダ"))
        ensure_dir_exists(joinpath(base_output_for_this_day_device, "エラーフォルダ"))
        
        # 各分類用フォルダパス
        person_folder = joinpath(base_output_for_this_day_device, "人物フォルダ")
        other_folder = joinpath(base_output_for_this_day_device, "その他フォルダ")
        misdetect_folder = joinpath(base_output_for_this_day_device, "誤検知フォルダ")
        error_folder = joinpath(base_output_for_this_day_device, "エラーフォルダ")
        
        # エラー統計の更新
        if category == :error
            daily_error_statistics[:analysis_error] =
                get(daily_error_statistics, :analysis_error, 0) + 1
        end
        
        # 日時とファイル長情報の追加
        video_dt = get_video_datetime(year, month, day, hour_val, min_val, sec_val)
        video_dur_seconds = get_video_duration(video_path)
        
        push!(daily_original_video_data,
            (path=video_path, category=category,
             duration_seconds=video_dur_seconds, datetime=video_dt))
        
        # 分類に基づくファイル移動先の決定
        dest_path = ""
        if category == :person
            dest_path = joinpath(person_folder, filename)
        elseif category == :other_motion || category == :no_motion
            dest_path = joinpath(other_folder, filename)
        elseif category == :subtle_change
            dest_path = joinpath(misdetect_folder, filename)
        elseif category == :error
            dest_path = joinpath(error_folder, filename)
        else
            dest_path = joinpath(error_folder, filename)
            daily_error_statistics[:unknown_category] =
                get(daily_error_statistics, :unknown_category, 0) + 1
        end
        
        # ファイル移動
        if !isempty(dest_path) && video_path != dest_path
            try
                mv(video_path, dest_path; force=true)
                @debug "ファイル移動完了: $(basename(video_path)) -> $(basename(dest_path))"
                return true
            catch e_mv
                daily_error_statistics[:file_move_error] =
                    get(daily_error_statistics, :file_move_error, 0) + 1
                @debug "ファイル移動エラー: $video_path -> $dest_path"
                return false
            end
        end
        
        return true
    catch e
        @error "ファイル移動処理エラー: $video_path - $e"
        return false
    end
end

# --- メイン関数: 改善版最適化処理 ---
function main_optimized_improved()
    setup_logging()
    
    @info "🚀 システム起動：スレッド数$(nthreads())"
    
    fix_video_processing()
    
    # 安全なinclude処理
    if isfile("video_processing.jl")
        try
            include("video_processing.jl")
        catch e
            @error "video_processing.jlの読み込みに失敗" exception=(e, catch_backtrace())
        end
    end
    
    # システム初期化
    initialize_optimized_system()
    
    all_video_files = String[]
    
    @debug "動画ファイルを検索中: $MOVIE_SOURCE_DIR"
    
    if !isdir(MOVIE_SOURCE_DIR)
        @error "ソースディレクトリが存在しません: $MOVIE_SOURCE_DIR"
        return
    end
    
    # 動画ファイルのみを再帰的に探索
    for (root, _, files) in walkdir(MOVIE_SOURCE_DIR)
        for file in files
            if endswith(lowercase(file), ".mp4")
                push!(all_video_files, joinpath(root, file))
            end
        end
    end
    
    if isempty(all_video_files)
        @info "処理対象の動画ファイルが見つかりませんでした。"
        @info "検索ディレクトリ: $MOVIE_SOURCE_DIR"
        return
    end
    
    total_files_to_process = length(all_video_files)
    
    @info "📹 合計 $total_files_to_process 本の動画ファイルを検出しました。"
    @info "⚡ 並列処理設定: 最大 $(min(nthreads(), 4)) 同時実行"
    
    # 日付別グループ化
    daily_tasks = Dict{String, Vector{String}}()
    
    for video_path in all_video_files
        filename = basename(video_path)
        parsed_info = parse_video_filename(filename)
        
        if parsed_info !== nothing
            _, year, month, day, _, _, _, _ = parsed_info
            date_str = @sprintf("%04d-%02d-%02d", year, month, day)
            push!(get!(daily_tasks, date_str, String[]), video_path)
        else
            @debug "ファイル名を解析できませんでした: $video_path"
        end
    end
    
    processed_files_count = 0
    total_script_start_time = time()
    
    sorted_dates = sort(collect(keys(daily_tasks)))
    
    @info "📅 処理対象日数: $(length(sorted_dates)) 日"
    
    # 日付ごとに処理
    for date_str in sorted_dates
        video_paths_for_day = daily_tasks[date_str]
        num_videos_for_day = length(video_paths_for_day)
        
        @info "📆 処理開始日: $date_str ($num_videos_for_day 本の動画) - 並列処理"
        
        daily_original_video_data = []
        daily_error_statistics = Dict{Symbol, Int}()
        day_output_dir_for_this_date = ""
        
        day_processing_start_time = time()
        
        # --- リアルタイム処理（改善版）---
        try
            @info "🔄 リアルタイム並列解析を開始: $date_str"
            
            # 動画解析の進捗表示
            prog = Progress(num_videos_for_day;
                          desc="🔍 解析＆移動中 ($date_str): ",
                          barglyphs=BarGlyphs("[=> ]"),
                          color=:blue,
                          showspeed=true)
            
            # 共有変数用のロック
            data_lock = ReentrantLock()
            
            # 並列処理: 小さなバッチに分割してメモリ使用量を制御
            batch_size = min(4, num_videos_for_day)
            
            for batch_start in 1:batch_size:num_videos_for_day
                batch_end = min(batch_start + batch_size - 1, num_videos_for_day)
                batch_indices = batch_start:batch_end
                batch_paths = video_paths_for_day[batch_indices]
                
                # 各バッチの動画を解析する
                @threads for i in 1:length(batch_paths)
                    idx = batch_start + i - 1
                    video_path = batch_paths[i]
                    
                    try
                        # 【改善】リアルタイム判定と即時ファイル移動
                        category = analyze_video_optimized(video_path)
                        
                        # 解析完了したら即座にファイル移動
                        if ENABLE_REALTIME_MOVE
                            lock(data_lock) do
                                # ファイル移動処理
                                move_video_file(video_path, category, 
                                              daily_original_video_data, 
                                              daily_error_statistics)
                                
                                # 進捗更新
                                processed_files_count += 1
                                next!(prog)
                            end
                        else
                            # 従来方式：解析結果のみ保存
                            lock(data_lock) do
                                processed_files_count += 1
                                next!(prog)
                            end
                        end
                    catch e
                        # エラー処理
                        lock(data_lock) do
                            @error "動画処理エラー: $(basename(video_path)) - $e"
                            push!(daily_original_video_data,
                                (path=video_path, category=:error,
                                 duration_seconds=0.0, datetime=nothing))
                            daily_error_statistics[:processing_error] =
                                get(daily_error_statistics, :processing_error, 0) + 1
                            next!(prog)
                        end
                    end
                end
                
                # バッチ処理完了後のメモリ解放
                GC.gc()
            end
            
            finish!(prog)
            
        catch e_batch
            @error "バッチ解析エラー ($date_str): $e_batch"
            @warn "⚠️ 並列処理失敗、シーケンシャル処理にフォールバック"
            
            # シーケンシャル処理によるフォールバック
            prog = Progress(num_videos_for_day;
                          desc="🔄 フォールバック処理中 ($date_str): ",
                          barglyphs=BarGlyphs("[=> ]"),
                          color=:yellow)
            
            for (idx, video_path) in enumerate(video_paths_for_day)
                try
                    category = analyze_video_optimized(video_path)
                    
                    # ファイル移動処理
                    move_video_file(video_path, category, 
                                  daily_original_video_data, 
                                  daily_error_statistics)
                    
                    next!(prog)
                catch e_seq
                    @error "シーケンシャル処理エラー: $(basename(video_path))"
                    next!(prog)
                end
                
                # 5ファイルごとにメモリ解放
                if idx % 5 == 0
                    GC.gc()
                end
            end
            
            finish!(prog)
        end
        
        @info "✅ 動画解析・移動完了 ($date_str). 所要時間: $(round((time() - day_processing_start_time)/60, digits=2)) 分."
        
        # --- 【新機能】動画結合処理の実行 ---
        if ENABLE_VIDEO_MERGE && !isempty(video_paths_for_day)
            first_video_path_for_day = video_paths_for_day[1]
            first_video_parsed_info = parse_video_filename(basename(first_video_path_for_day))
            
            if first_video_parsed_info !== nothing
                dev_name_rpt = first_video_parsed_info[1]
                yr_str_rpt = @sprintf("%04d", first_video_parsed_info[2])
                m_str_rpt = @sprintf("%02d", first_video_parsed_info[3])
                d_str_rpt = @sprintf("%02d", first_video_parsed_info[4])
                
                # 各分類フォルダごとのパス
                day_output_dir = joinpath(OUTPUT_BASE_DIR, dev_name_rpt, yr_str_rpt, m_str_rpt, d_str_rpt)
                person_folder = joinpath(day_output_dir, "人物フォルダ")
                other_folder = joinpath(day_output_dir, "その他フォルダ")
                misdetect_folder = joinpath(day_output_dir, "誤検知フォルダ")
                
                # 人物フォルダ優先の強化版結合処理を実行
                enhanced_merge_videos_with_person_priority(
                    person_folder,
                    other_folder,
                    misdetect_folder,
                    date_str
                )
                
                # 結合後のレポート作成
                day_output_dir_for_merge_report = day_output_dir
                
                @info "📊 レポート作成中..."
                try
                    create_detailed_report(day_output_dir_for_merge_report,
                                         date_str, daily_original_video_data, daily_error_statistics)
                catch e_report
                    @error "レポート作成エラー ($date_str): $e_report"
                end
            end
        else
            # 結合しない場合も、レポートは作成
            if !isempty(video_paths_for_day)
                first_video_path_for_day = video_paths_for_day[1]
                first_video_parsed_info = parse_video_filename(basename(first_video_path_for_day))
                
                if first_video_parsed_info !== nothing
                    dev_name_rpt = first_video_parsed_info[1]
                    yr_str_rpt = @sprintf("%04d", first_video_parsed_info[2])
                    m_str_rpt = @sprintf("%02d", first_video_parsed_info[3])
                    d_str_rpt = @sprintf("%02d", first_video_parsed_info[4])
                    
                    day_output_dir_for_merge_report =
                        joinpath(OUTPUT_BASE_DIR, dev_name_rpt, yr_str_rpt, m_str_rpt, d_str_rpt)
                    
                    @info "📊 レポート作成中..."
                    try
                        create_detailed_report(day_output_dir_for_merge_report,
                                             date_str, daily_original_video_data, daily_error_statistics)
                    catch e_report
                        @error "レポート作成エラー ($date_str): $e_report"
                    end
                end
            end
        end
        
        # 日付処理完了後のメモリ解放
        GC.gc()
    end
    
    total_time_elapsed_script = time() - total_script_start_time
    
    @info "🎉 全ての処理が完了しました。"
    @info "⏱️ 総所要時間: $(round(total_time_elapsed_script/60, digits=2)) 分"
    @info "🚀 平均処理速度: $(round(total_files_to_process / total_time_elapsed_script, digits=2)) ファイル/秒"
    @info "💻 並列処理による効率化完了 (使用スレッド数: $(nthreads()))"
end

# --- メイン実行関数 ---
function main()
    println("🎬 CPU並列処理システム v2.2（改善版）")
    println("="^60)
    
    try
        # FFMPEG確認
        run(`$(FFMPEG.ffmpeg) -version`)
        @info "FFMPEG確認済み"
        
        # 改善版の最適化処理を実行
        main_optimized_improved()
    catch e
        @error "致命的エラー" exception=(e, catch_backtrace())
    end
end

# スクリプトとして実行された場合のみメイン関数を実行
if abspath(PROGRAM_FILE) == @__FILE__
    main()
end