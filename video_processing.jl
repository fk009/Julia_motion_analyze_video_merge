# video_processing.jl

# 動画ファイルの長さ取得や、複数動画ファイルの結合処理など、
# 動画ファイルそのものの操作・加工に特化した関数群をまとめたファイル。
# フォルダ内の動画を時系列で自動的に結合するロジックもここに含まれます。
# （改善版：人物フォルダ優先結合処理・隣接ファイル吸収機能を強化）

# --- パッケージのインポート ---

using Dates # 日付と時刻の操作機能を提供
using Logging # ログ出力機能を提供
using FFMPEG # FFMPEGコマンドを実行するために使用
using Printf # 書式付き文字列（sprintf）の機能を提供
using ProgressMeter # 進捗表示用

# --- 外部ファイルのインクルード ---

include("utils-fixed.jl")
include("config.jl") # 改善版設定ファイル

"""
動画の長さを取得する（秒単位, 取得できなければ0.0を返す）

引数:
    video_path (AbstractString): 動画ファイルのパス

戻り値:
    Float64: 動画の長さ（秒）。失敗した場合は 0.0。
"""
function get_video_duration(video_path::AbstractString)
    try
        # ファイルパスを絶対パスに正規化
        normalized_path = abspath(video_path)
        
        # ファイルが存在しない場合はエラーログを出力して 0.0 を返す
        if !isfile(normalized_path)
            @error "ファイルが存在しません: $normalized_path"
            return 0.0
        end
        
        # FFMPEGの実行ファイルパスを取得
        ffmpeg_exe_path = FFMPEG.ffmpeg
        
        # FFMPEGコマンドを構築: -i で入力を指定し、-f null - で出力をせず情報だけを取得する
        cmd = `$(ffmpeg_exe_path) -i $normalized_path -f null -`
        
        # FFMPEGの標準エラー出力（情報が含まれる）をキャプチャするための一時ファイル名を取得
        stderr_capture_file = tempname()
        
        ffmpeg_stderr_output = "" # 標準エラー出力の内容を格納する変数
        proc_success = false # FFMPEGプロセスが成功したかどうかのフラグ
        
        # FFMPEGコマンドを実行
        try
            # FFMPEGを実行し、標準出力は捨て、標準エラーは一時ファイルに書き込む
            run(pipeline(cmd, stdout=devnull, stderr=stderr_capture_file))
            proc_success = true # 成功フラグを立てる
        catch e
            # プロセス実行に失敗した場合
            if e isa ProcessFailedException
                proc_success = false # 失敗フラグ (ProcessFailedExceptionは正常な場合もあるため、ここではフラグのみ)
            else
                # その他の予期せぬエラーの場合
                @error "ffmpeg実行時の予期せぬエラー ($normalized_path): $e"
                # 一時ファイルが残っていれば削除
                if isfile(stderr_capture_file) rm(stderr_capture_file, force=true) end
                return 0.0 # 0.0 を返す
            end
        end
        
        # 標準エラー出力ファイルが存在するか確認
        if isfile(stderr_capture_file)
            # ファイルが存在すれば内容を読み込み、ファイルを削除
            ffmpeg_stderr_output = read(stderr_capture_file, String)
            rm(stderr_capture_file, force=true)
        else
            # ファイルが見つからない場合 (警告)
            @warn "ffmpegの標準エラー出力ファイルが見つかりませんでした: $stderr_capture_file ($normalized_path)"
            # プロセス自体も失敗していた場合はエラーとして 0.0 を返す
            if !proc_success
                @error "ffmpegコマンドの実行に失敗し、エラー出力ファイルもありませんでした ($normalized_path)。"
                return 0.0
            end
        end
        
        # FFMPEGの標準エラー出力を1行ずつ解析し、"Duration"情報を探す
        for line in split(ffmpeg_stderr_output, '\n')
            if occursin("Duration", line) # "Duration"を含む行が見つかったら
                # 正規表現で 時間:分:秒.ミリ秒 の形式をマッチさせる
                duration_str_match = match(r"Duration: (\d{2}):(\d{2}):(\d{2})\.(\d{2,3})", line)
                if duration_str_match !== nothing # マッチしたら
                    # 各部分をパースして数値に変換
                    hours = parse(Int, duration_str_match[1])
                    minutes = parse(Int, duration_str_match[2])
                    seconds = parse(Int, duration_str_match[3])
                    frac_str = duration_str_match[4] # 小数点以下の文字列
                    frac_val = parse(Int, frac_str)
                    
                    # 小数点以下の桁数に応じて秒に変換 (例: 12 -> 0.12, 123 -> 0.123)
                    actual_seconds_fraction = length(frac_str) == 2 ? frac_val / 100.0 : frac_val / 1000.0
                    
                    # 合計秒数を計算して返す
                    duration = Float64(hours * 3600 + minutes * 60 + seconds) + actual_seconds_fraction
                    return duration
                end
            end
        end
        
        # "Duration"情報が見つからなかった場合はデバッグログを出力して 0.0 を返す
        @debug "動画の長さ情報 (Duration行) をFFMPEG出力から見つけられませんでした ($normalized_path)。"
        return 0.0
        
    catch e
        # この関数全体で予期せぬエラーが発生した場合
        @error "動画の長さ取得処理の予期せぬ上位エラー ($video_path): $e"
        return 0.0 # 0.0 を返す
    end
end

"""
ファイル情報構造体（時系列処理用）
"""
struct VideoFileInfo
    start_time::DateTime
    end_time::DateTime
    path::String
    name::String
    duration::Float64
end

"""
フォルダ内の全動画ファイル情報を取得
"""
function get_all_video_files_info(folder::String)
    if !isdir(folder)
        return VideoFileInfo[]
    end
    
    files = filter(f -> endswith(lowercase(f), ".mp4") && !occursin("_merged_", f), 
                  readdir(folder))
    
    result = VideoFileInfo[]
    
    for fname in files
        try
            info = parse_video_filename(fname)
            if info === nothing
                continue
            end
            
            dt = get_video_datetime(info[2], info[3], info[4], info[5], info[6], info[7])
            if dt === nothing
                continue
            end
            
            fpath = joinpath(folder, fname)
            dur = get_video_duration(fpath)
            if dur <= 0.0
                continue
            end
            
            end_time = dt + Millisecond(round(Int, dur * 1000))
            
            push!(result, VideoFileInfo(dt, end_time, fpath, fname, dur))
        catch e
            @debug "ファイル情報取得エラー: $fname - $e"
            continue
        end
    end
    
    return result
end

"""
時間範囲が重複・隣接している動画を検出
"""
function find_adjacent_videos(target_video::VideoFileInfo, candidate_videos::Vector{VideoFileInfo}, threshold_seconds::Int)
    adjacent = VideoFileInfo[]
    
    for candidate in candidate_videos
        # target_video の時間範囲を threshold_seconds 分拡張
        expanded_start = target_video.start_time - Second(threshold_seconds)
        expanded_end = target_video.end_time + Second(threshold_seconds)
        
        # candidate が拡張された範囲内にあるかチェック
        is_overlapping = !(candidate.end_time < expanded_start || candidate.start_time > expanded_end)
        
        if is_overlapping
            push!(adjacent, candidate)
        end
    end
    
    return adjacent
end

"""
人物フォルダに隣接ファイルを再帰的に吸収する処理
"""
function absorb_adjacent_files_into_person_folder!(
    person_folder::String,
    other_folder::String, 
    misdetect_folder::String,
    threshold_seconds::Int
)
    @info "🧑 人物フォルダへの隣接ファイル吸収処理を開始..."
    
    total_moved = 0
    iteration = 0
    
    while true
        iteration += 1
        @info "  📍 吸収処理 第$(iteration)回目..."
        
        # 現在の人物フォルダの動画情報を取得
        person_videos = get_all_video_files_info(person_folder)
        if isempty(person_videos)
            @info "  ❌ 人物フォルダに動画がないため、吸収処理を終了します"
            break
        end
        
        # その他・誤検知フォルダの動画情報を取得
        other_videos = get_all_video_files_info(other_folder)
        misdetect_videos = get_all_video_files_info(misdetect_folder)
        candidate_videos = vcat(other_videos, misdetect_videos)
        
        if isempty(candidate_videos)
            @info "  ✅ 吸収対象となる動画がないため、処理を終了します"
            break
        end
        
        # この回で移動するファイルを検出
        files_to_move = VideoFileInfo[]
        
        for person_video in person_videos
            adjacent = find_adjacent_videos(person_video, candidate_videos, threshold_seconds)
            for adj_video in adjacent
                # 重複追加を防ぐ
                if !any(f -> f.path == adj_video.path, files_to_move)
                    push!(files_to_move, adj_video)
                end
            end
        end
        
        if isempty(files_to_move)
            @info "  ✅ 第$(iteration)回目: 新たに吸収するファイルなし。処理完了"
            break
        end
        
        # ファイル移動の実行
        moved_this_iteration = 0
        @info "  📦 第$(iteration)回目: $(length(files_to_move))本のファイルを人物フォルダに移動中..."
        
        for file_info in files_to_move
            try
                dest_path = joinpath(person_folder, file_info.name)
                mv(file_info.path, dest_path; force=true)
                moved_this_iteration += 1
                @debug "    ✅ 移動完了: $(file_info.name)"
            catch e
                @error "    ❌ 移動失敗: $(file_info.name) - $e"
            end
        end
        
        total_moved += moved_this_iteration
        @info "  📊 第$(iteration)回目完了: $(moved_this_iteration)本移動 (累計: $(total_moved)本)"
        
        # 無限ループ防止（安全装置）
        if iteration > 50
            @warn "  ⚠️ 吸収処理が50回を超えました。安全のため処理を終了します"
            break
        end
    end
    
    @info "🎉 隣接ファイル吸収処理完了: 合計$(total_moved)本のファイルを人物フォルダに移動しました"
    return total_moved
end

"""
指定フォルダ内の動画を指定時間内に再撮影された場合に結合する（改善版）

引数:
    folder_path (AbstractString): 動画ファイルが含まれるフォルダのパス
    date_str (String): 対象となる日付の文字列
"""
function merge_videos_in_folder(folder_path::AbstractString, date_str::String)
    videos = []
    
    # フォルダが存在しない場合はスキップ
    if !isdir(folder_path)
        @warn "対象フォルダが存在しません: $folder_path"
        return
    end
    
    @info "🔍 動画結合処理を開始: $folder_path ($date_str)"
    
    # 対象フォルダから動画ファイルのみを抽出して解析
    video_files = filter(f -> isfile(joinpath(folder_path, f)) &&
                            endswith(lowercase(f), ".mp4") &&
                            !occursin("_merged_", f),
                        readdir(folder_path))
    
    if isempty(video_files)
        @info "結合対象の動画がありません: $folder_path"
        return
    end
    
    @info "📹 動画ファイル解析中 (合計 $(length(video_files)) 本)..."
    
    # 進捗表示付き解析
    p = Progress(length(video_files); desc="📊 解析中: ", barglyphs=BarGlyphs("[=> ]"), color=:blue)
    
    for f_name in video_files
        next!(p)
        f_path = joinpath(folder_path, f_name)
        info = parse_video_filename(f_name)
        
        if info === nothing
            @debug "ファイル名のパースに失敗: $f_name"
            continue
        end
        
        dt = get_video_datetime(info[2], info[3], info[4], info[5], info[6], info[7])
        if dt === nothing
            @debug "日時の解析に失敗: $f_name"
            continue
        end
        
        push!(videos, (path=f_path, datetime=dt, parsed_info=info, name=f_name))
    end
    
    finish!(p)
    
    # 結合対象の動画が2つ未満の場合は処理をスキップ
    if length(videos) < 2
        @info "結合対象の動画が1つ以下です。スキップします: $folder_path"
        return
    end
    
    # 動画を撮影日時順にソート
    sort!(videos, by = x -> x.datetime)
    
    @info "⏱️ 時系列順に並べ替え完了、結合処理を開始します..."
    
    merged_files_in_session_count = 0 # このセッションで作成した結合済みファイルの数
    total_merged_videos = 0 # 結合処理した動画の合計数
    
    i = 1 # 現在注目している動画のインデックス
    
    # 結合処理の進捗表示用
    merge_prog = Progress(length(videos); 
                         desc="🔄 結合処理: ", 
                         barglyphs=BarGlyphs("[=> ]"), 
                         color=:green)
    
    while i <= length(videos)
        update!(merge_prog, i)
        
        # 現在の動画の長さを取得
        duration_i = get_video_duration(videos[i].path)
        
        # 長さが0秒の場合はスキップ
        if duration_i == 0.0
            @debug "動画の長さが0秒のため結合処理をスキップ (ベース動画): $(videos[i].path)"
            i += 1
            continue
        end
        
        # 現在の動画の終了時刻を計算
        current_end_time = videos[i].datetime + Millisecond(round(Int, duration_i * 1000))
        
        # 結合する動画のパスリスト (最初の動画を追加)
        videos_to_merge_paths = [videos[i].path]
        videos_to_merge_names = [videos[i].name]
        
        j = i + 1 # 次の動画のインデックス
        
        # 次の動画以降をチェック
        while j <= length(videos)
            # 次の動画の開始時刻と、現在の動画グループの終了時刻との差を計算 (秒単位)
            time_diff_seconds = Dates.value(videos[j].datetime - current_end_time) / 1000.0
            
            @debug "時間差 time_diff_seconds: $time_diff_seconds between $(videos[i].name) and $(videos[j].name)"
            
            # 時間差が MERGE_THRESHOLD_SECONDS (config.jl で定義された閾値) 以下で、かつ 0 以上 (時系列が正しい) なら
            if time_diff_seconds <= MERGE_THRESHOLD_SECONDS && time_diff_seconds >= 0
                # 結合対象の動画の長さを取得
                duration_j = get_video_duration(videos[j].path)
                
                # 長さが0秒ならスキップ
                if duration_j == 0.0
                    @debug "動画の長さが0秒のため結合対象から除外: $(videos[j].path)"
                    j += 1
                    continue
                end
                
                # 結合リストに追加
                push!(videos_to_merge_paths, videos[j].path)
                push!(videos_to_merge_names, videos[j].name)
                
                # 現在の動画グループの終了時刻を更新
                current_end_time = videos[j].datetime + Millisecond(round(Int, duration_j * 1000))
                j += 1 # 次の動画へ
            else
                # 時間差が閾値を超えるか、時系列が逆転している場合
                if time_diff_seconds < 0
                    # 時系列が逆転している場合はデバッグログを出力
                    @debug "動画の時刻順が想定外です。 $(videos[j].name) は $(basename(videos_to_merge_paths[end])) の終了時刻より前に開始しています。結合処理を中断します。"
                end
                break # 内部ループを抜けて、現在のグループの結合処理へ
            end
        end
        
        # 結合対象が2つ以上ある場合のみ結合処理を実行
        if length(videos_to_merge_paths) > 1
            merged_files_in_session_count += 1 # 結合ファイル数をインクリメント
            total_merged_videos += length(videos_to_merge_paths) # 合計結合動画数を更新
            
            base_info = videos[i].parsed_info # 最初の動画の情報を取得
            
            # 結合後のファイル名を生成 (例: CAM1_2025-05-29-13_04_59-TYPE_merged_1.mp4)
            merged_filename = @sprintf("%s_%04d-%02d-%02d-%02d_%02d_%02d-%s_merged_%d.mp4",
                                     base_info[1], base_info[2], base_info[3], base_info[4],
                                     base_info[5], base_info[6], base_info[7], base_info[8], merged_files_in_session_count)
            
            output_path = joinpath(folder_path, merged_filename) # 出力パスを作成
            
            @info "🔗 動画を結合します ($(length(videos_to_merge_paths))本): $(join(videos_to_merge_names, ", ")) -> $merged_filename"
            
            input_list_file = "" # FFMPEG用の入力リストファイルパス
            
            try
                # 一時ファイルを作成
                input_list_file = tempname()
                
                # 一時ファイルに結合対象の動画パスを 'file' 形式で書き込む
                open(input_list_file, "w") do io
                    for v_path in videos_to_merge_paths
                        write(io, "file '$(abspath(v_path))'\n") # 必ず絶対パスで書き込む
                    end
                end
                
                # FFMPEGの結合コマンドを構築
                # -y: 出力ファイルを上書き
                # -f concat: concat demuxer を使用
                # -safe 0: 安全でないファイルパス (絶対パスなど) を許可
                # -i $input_list_file: 入力リストファイルを指定
                # -c copy: ストリームを再エンコードせずにコピー (高速)
                # -fflags +genpts: PTS (Presentation Timestamp) を再生成 (結合時のズレを防ぐ)
                cmd_merge = `$(FFMPEG.ffmpeg) -y -f concat -safe 0 -i $input_list_file -c copy -fflags +genpts $output_path`
                
                # FFMPEGコマンドを実行
                run(cmd_merge)
                
                @info "✅ 結合成功: $merged_filename"
                
                # 結合に成功したら、元の動画ファイルを削除
                for old_video_path in videos_to_merge_paths
                    try
                        rm(old_video_path; force=true)
                        @debug "削除しました (結合元): $(basename(old_video_path))"
                    catch e_rm
                        @debug "結合元ファイルの削除に失敗: $(basename(old_video_path)), エラー: $e_rm"
                    end
                end
                
            catch e_merge
                # 結合処理でエラーが発生した場合
                @error "動画結合エラー ($output_path): $e_merge. 元のファイルは保持されます。"
                
                # 結合に失敗した場合、不完全な出力ファイルが残っていれば削除
                if isfile(output_path)
                    try
                        rm(output_path, force=true)
                        @debug "不完全な結合ファイルを削除しました: $output_path"
                    catch e_cleanup
                        @debug "不完全な結合ファイルの削除に失敗: $output_path, エラー: $e_cleanup"
                    end
                end
                
            finally
                # 成功・失敗に関わらず、一時ファイルが残っていれば削除
                if !isempty(input_list_file) && isfile(input_list_file)
                    try
                        rm(input_list_file; force=true)
                    catch e_temp_cleanup
                        @debug "一時ファイルの削除に失敗: $input_list_file, エラー: $e_temp_cleanup"
                    end
                end
            end
            
            # 次の処理開始インデックスを、現在のグループの次の動画にする
            i = j
        else
            # 結合対象が1つだけだった場合は、次の動画に進む
            i += 1
        end
    end
    
    finish!(merge_prog)
    
    if merged_files_in_session_count > 0
        @info "🎉 動画結合処理完了: $merged_files_in_session_count 個の結合ファイルを作成、合計 $total_merged_videos 本の動画を結合しました。"
    else
        @info "📝 結合条件を満たす動画がなかったため、結合処理は実行されませんでした。"
    end
end

"""
人物フォルダ優先の強化版動画結合処理（メイン関数）

この関数が main.jl から呼び出される新しいエントリーポイント
従来の merge_videos_in_folder の代わりに使用する

引数:
    person_folder (String): 人物フォルダのパス
    other_folder (String): その他フォルダのパス
    misdetect_folder (String): 誤検知フォルダのパス
    date_str (String): 処理対象日の文字列
"""
function enhanced_merge_videos_with_person_priority(
    person_folder::String,
    other_folder::String, 
    misdetect_folder::String,
    date_str::String
)
    @info "🚀 人物フォルダ優先結合処理を開始: $date_str"
    
    # ステップ1: 人物フォルダに隣接ファイルを再帰的に吸収
    @info "📍 ステップ1: 隣接ファイルの吸収処理"
    moved_count = absorb_adjacent_files_into_person_folder!(
        person_folder, other_folder, misdetect_folder, MERGE_THRESHOLD_SECONDS
    )
    
    # ステップ2: 各フォルダで動画結合処理を実行（人物フォルダが最優先）
    @info "📍 ステップ2: 各フォルダでの動画結合処理"
    
    # 2-1: 人物フォルダの結合（最優先）
    if isdir(person_folder)
        @info "🧑 人物フォルダの動画結合を開始..."
        merge_videos_in_folder(person_folder, date_str)
    end
    
    # 2-2: その他フォルダの結合
    if isdir(other_folder)
        @info "🚗 その他フォルダの動画結合を開始..."
        merge_videos_in_folder(other_folder, date_str)
    end
    
    # 2-3: 誤検知フォルダの結合
    if isdir(misdetect_folder)
        @info "🔍 誤検知フォルダの動画結合を開始..."
        merge_videos_in_folder(misdetect_folder, date_str)
    end
    
    @info "🎉 人物フォルダ優先結合処理完了: $(moved_count)本のファイルを事前移動、全フォルダの結合処理完了"
end